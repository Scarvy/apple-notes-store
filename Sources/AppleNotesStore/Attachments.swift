import Foundation
import Gzip
import SQLite3

/// What a converter needs from outside the note: what its attachments are, and where links point.
struct ConversionContext {
    /// Looks up an attachment in the database.
    var attachment: (AttachmentInfo) -> NoteAttachment = { _ in .unavailable }
    /// The Markdown link target for an attachment's file.
    var fileLink: (URL) -> String = { $0.absoluteString }
    /// The link target for another note, given its `applenotes:note/…` link; nil keeps only the text.
    var noteLink: (String) -> String? = { $0 }
}

/// An attachment, as Notes types it (`AttachmentInfo.typeUti`).
enum NoteAttachment: Equatable {
    /// A hashtag or mention, shown as its text.
    case text(String)
    /// A link to another note: its `applenotes:note/…` link and title.
    case noteLink(String, title: String)
    /// A web link shown as a card.
    case urlCard(title: String, url: String)
    case table(MergableDataProto)
    /// Images, PDFs and other files: a photo, a drawing's image, each page of a scan.
    case files([URL])
    case unavailable
}

/// Attachment type identifiers, as in Obsidian Importer's `ANAttachment`.
enum AttachmentType {
    static let drawing = "com.apple.paper"
    static let drawingLegacy = "com.apple.drawing"
    static let drawingLegacy2 = "com.apple.drawing.2"
    static let hashtag = "com.apple.notes.inlinetextattachment.hashtag"
    static let mention = "com.apple.notes.inlinetextattachment.mention"
    static let noteLink = "com.apple.notes.inlinetextattachment.link"
    static let modifiedScan = "com.apple.paper.doc.scan"
    static let scan = "com.apple.notes.gallery"
    static let table = "com.apple.notes.table"
    static let urlCard = "public.url"
}

extension NotesDatabase {
    /// A converter context that reads attachments from this database; files link to where Notes keeps them.
    func context() -> ConversionContext {
        ConversionContext(attachment: { [self] in (try? attachment($0)) ?? .unavailable })
    }

    func attachment(_ info: AttachmentInfo) throws -> NoteAttachment {
        guard let row = try attachmentRow(identifier: info.attachmentIdentifier) else { return .unavailable }
        switch info.typeUti {
        case AttachmentType.hashtag, AttachmentType.mention:
            return row.altText.map(NoteAttachment.text) ?? .unavailable
        case AttachmentType.noteLink:
            guard let link = row.tokenContent else { return .unavailable }
            let title = try noteTitle(link: link) ?? row.altText ?? "Untitled"
            return .noteLink(link, title: title)
        case AttachmentType.urlCard:
            guard let url = row.url else { return .unavailable }
            return .urlCard(title: row.title ?? url, url: url)
        case AttachmentType.table:
            return try row.mergeableData.map { .table(try Self.mergeable($0)) } ?? .unavailable
        default:
            return .files(try files(info.typeUti, row: row))
        }
    }

    /// The files behind an attachment: a scan's pages, a drawing's image, or a media file.
    private func files(_ type: String, row: AttachmentRow) throws -> [URL] {
        let file: URL?
        switch type {
        case AttachmentType.scan:
            guard let data = row.mergeableData else { return [] }
            return try scanPages(try Self.mergeable(data), note: row.note)
        case AttachmentType.modifiedScan:
            // Notes makes a PDF only once a scan is edited.
            let path = ["FallbackPDFs", row.identifier, row.fallbackPDFGeneration ?? "", "FallbackPDF.pdf"]
            file = existingFile(path, note: row.note)
        case AttachmentType.drawing, AttachmentType.drawingLegacy, AttachmentType.drawingLegacy2:
            // macOS 14 and later keep a PNG per generation; earlier versions a JPEG.
            let path = row.fallbackImageGeneration.map {
                ["FallbackImages", row.identifier, $0, "FallbackImage.png"]
            } ?? ["FallbackImages", "\(row.identifier).jpg"]
            file = existingFile(path, note: row.note)
        default:
            file = try row.media.flatMap { try mediaFile(primaryKey: $0, note: row.note) }
        }
        return file.map { [$0] } ?? []
    }

    /// One row of ZICCLOUDSYNCINGOBJECT describing an attachment.
    struct AttachmentRow {
        let primaryKey: Int64
        let identifier: String
        let note: Int64?
        let media: Int64?
        let altText: String?
        let tokenContent: String?
        let title: String?
        let url: String?
        let mergeableData: Data?
        let fallbackImageGeneration: String?
        let fallbackPDFGeneration: String?
        let width: Double?
        let height: Double?
    }

    func attachmentRow(identifier: String) throws -> AttachmentRow? {
        var found: AttachmentRow?
        let sql = """
            SELECT Z_PK, ZIDENTIFIER, \(column("ZNOTE")), \(column("ZMEDIA")), \(column("ZALTTEXT")),
                \(column("ZTOKENCONTENTIDENTIFIER")), \(column("ZTITLE")), \(column("ZURLSTRING")),
                \(column("ZMERGEABLEDATA1")), \(column("ZFALLBACKIMAGEGENERATION")),
                \(column("ZFALLBACKPDFGENERATION")), \(column("ZSIZEWIDTH")), \(column("ZSIZEHEIGHT"))
            FROM ZICCLOUDSYNCINGOBJECT WHERE ZIDENTIFIER = ?
            """
        try Self.query(
            connection, sql, bind: { sqlite3_bind_text($0, 1, identifier, -1, Self.transient) },
            row: { row in
                found = AttachmentRow(
                    primaryKey: sqlite3_column_int64(row, 0), identifier: Self.text(row, 1) ?? identifier,
                    note: Self.integer(row, 2), media: Self.integer(row, 3), altText: Self.text(row, 4),
                    tokenContent: Self.text(row, 5), title: Self.text(row, 6), url: Self.text(row, 7),
                    mergeableData: Self.blob(row, 8), fallbackImageGeneration: Self.nonEmptyText(row, 9),
                    fallbackPDFGeneration: Self.nonEmptyText(row, 10), width: Self.double(row, 11),
                    height: Self.double(row, 12))
            })
        return found
    }

    /// Each page of a scan: Notes' cropped preview, or the original image if there's no preview.
    private func scanPages(_ scan: MergableDataProto, note: Int64?) throws -> [URL] {
        var pages: [URL] = []
        for entry in scan.mergableDataObject.mergeableDataObjectData.mergeableDataObjectEntry
        where entry.hasCustomMap {
            guard let identifier = entry.customMap.mapEntry.first?.value.stringValue,
                let page = try attachmentRow(identifier: identifier)
            else { continue }
            let size = [page.width, page.height].map { $0.map { String(Int($0)) } ?? "0" }
            let preview = existingFile(["Previews", "\(page.identifier)-1-\(size[0])x\(size[1])-0.jpeg"], note: note)
            if let file = try preview ?? page.media.flatMap({ try mediaFile(primaryKey: $0, note: note) }) {
                pages.append(file)
            }
        }
        return pages
    }

    /// The file of an ICMedia row: `Media/<id>/<generation>/<file name>`.
    private func mediaFile(primaryKey: Int64, note: Int64?) throws -> URL? {
        guard let mediaEntity = entities["ICMedia"] else { return nil }
        var path: [String]?
        try Self.query(
            connection,
            "SELECT ZIDENTIFIER, ZFILENAME, \(column("ZGENERATION1")) FROM ZICCLOUDSYNCINGOBJECT "
                + "WHERE Z_ENT = ? AND Z_PK = ?",
            bind: {
                sqlite3_bind_int($0, 1, mediaEntity)
                sqlite3_bind_int64($0, 2, primaryKey)
            },
            row: { row in
                guard let identifier = Self.text(row, 0), let name = Self.text(row, 1) else { return }
                path = ["Media", identifier, Self.nonEmptyText(row, 2) ?? "", name]
            })
        return path.flatMap { existingFile($0, note: note) }
    }

    /// The first of the note's account folder or (on older Notes versions) Notes' own folder that has the
    /// file at `path`.
    private func existingFile(_ path: [String], note: Int64?) -> URL? {
        let relative = path.filter { !$0.isEmpty }.joined(separator: "/")
        let accounts = (try? accountIdentifier(note: note)).map { [$0] } ?? []
        let candidates = accounts.map { folder.appendingPathComponent("Accounts/\($0)/\(relative)") }
            + [folder.appendingPathComponent(relative)]
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// The identifier of the account a note belongs to (its folder's owner), or the first account.
    private func accountIdentifier(note: Int64?) throws -> String? {
        var account: String?
        if let note {
            let sql = """
                SELECT account.ZIDENTIFIER FROM ZICCLOUDSYNCINGOBJECT AS note
                JOIN ZICCLOUDSYNCINGOBJECT AS folder ON folder.Z_PK = note.ZFOLDER
                JOIN ZICCLOUDSYNCINGOBJECT AS account ON account.Z_PK = folder.\(column("ZOWNER"))
                WHERE note.Z_PK = ?
                """
            try? Self.query(
                connection, sql, bind: { sqlite3_bind_int64($0, 1, note) }, row: { account = Self.text($0, 0) })
        }
        if account == nil, let accountEntity = entities["ICAccount"] {
            try Self.query(
                connection, "SELECT ZIDENTIFIER FROM ZICCLOUDSYNCINGOBJECT WHERE Z_ENT = ? LIMIT 1",
                bind: { sqlite3_bind_int($0, 1, accountEntity) },
                row: { account = Self.text($0, 0) })
        }
        return account
    }

    /// The primary key of the note an `applenotes:note/<identifier>` link points to.
    func primaryKey(noteLink link: String) throws -> Int64? {
        guard let identifier = link.firstMatch(of: #/applenotes:note/([-0-9a-fA-F]+)/#)?.1,
            let noteEntity = entities["ICNote"]
        else { return nil }
        var primaryKey: Int64?
        try Self.query(
            connection, "SELECT Z_PK FROM ZICCLOUDSYNCINGOBJECT WHERE Z_ENT = ? AND ZIDENTIFIER = ?",
            bind: {
                sqlite3_bind_int($0, 1, noteEntity)
                sqlite3_bind_text($0, 2, identifier.uppercased(), -1, Self.transient)
            },
            row: { primaryKey = sqlite3_column_int64($0, 0) })
        return primaryKey
    }

    private func noteTitle(link: String) throws -> String? {
        guard let primaryKey = try primaryKey(noteLink: link) else { return nil }
        var title: String?
        try Self.query(
            connection, "SELECT \(column("ZTITLE1")) FROM ZICCLOUDSYNCINGOBJECT WHERE Z_PK = ?",
            bind: { sqlite3_bind_int64($0, 1, primaryKey) },
            row: { title = Self.text($0, 0) })
        return title
    }

    /// Tables and scans store their content as gzipped `MergableDataProto`.
    static func mergeable(_ data: Data) throws -> MergableDataProto {
        try MergableDataProto(serializedBytes: data.isGzipped ? data.gunzipped() : data, partial: true)
    }

    static func integer(_ row: OpaquePointer, _ column: Int32) -> Int64? {
        sqlite3_column_type(row, column) == SQLITE_NULL ? nil : sqlite3_column_int64(row, column)
    }

    static func double(_ row: OpaquePointer, _ column: Int32) -> Double? {
        sqlite3_column_type(row, column) == SQLITE_NULL ? nil : sqlite3_column_double(row, column)
    }

    static func nonEmptyText(_ row: OpaquePointer, _ column: Int32) -> String? {
        text(row, column).flatMap { $0.isEmpty ? nil : $0 }
    }

    static func blob(_ row: OpaquePointer, _ column: Int32) -> Data? {
        guard let bytes = sqlite3_column_blob(row, column) else { return nil }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(row, column)))
    }
}

extension NoteConverter {
    func attachment(_ info: AttachmentInfo) -> String {
        switch context.attachment(info) {
        case .text(let text):
            return text
        case .noteLink(let link, let title):
            guard let href = href(for: link) else { return title }
            return "[\(title)](\(href))"
        case .urlCard(let title, let url):
            return "[**\(title)**](\(url))"
        case .table(let table):
            return TableConverter(table, context: context).markdown().map { "\n\($0)\n" } ?? ""
        case .files(let files) where !files.isEmpty:
            return files.map(fileLink).joined(separator: "\n")
        case .files, .unavailable:
            return " **(attachment unavailable)** "
        }
    }

    /// An image embed, or a plain link for other files (PDFs, documents, audio).
    private func fileLink(_ url: URL) -> String {
        let target = context.fileLink(url)
        let images: Set<String> = ["png", "jpg", "jpeg", "gif", "heic", "heif", "webp", "tiff", "tif", "bmp", "svg"]
        return images.contains(url.pathExtension.lowercased())
            ? "![](\(target))" : "[\(url.lastPathComponent)](\(target))"
    }
}

/// Converts a Notes table to a Markdown table, its first row as the header. Ported from Obsidian
/// Importer's TableConverter: Notes stores tables as CRDTs, so rows, columns and cells are found through
/// layers of references by index into the key, type and UUID lists.
struct TableConverter {
    private let data: MergeableDataObjectData
    private let uuids: [Data]
    private let context: ConversionContext

    init(_ table: MergableDataProto, context: ConversionContext) {
        data = table.mergableDataObject.mergeableDataObjectData
        uuids = data.mergeableDataObjectUuidItem
        self.context = context
    }

    func markdown() -> String? {
        guard let cells = cells(), let header = cells.first else { return nil }
        var lines = [Self.row(header), "|" + String(repeating: " -- |", count: header.count)]
        lines += cells.dropFirst().map(Self.row)
        return lines.joined(separator: "\n")
    }

    private static func row(_ cells: [String]) -> String {
        "| " + cells.joined(separator: " | ") + " |"
    }

    func cells() -> [[String]]? {
        let objects = data.mergeableDataObjectEntry
        let keys = data.mergeableDataObjectKeyItem
        let types = data.mergeableDataObjectTypeItem
        guard let root = objects.first(where: {
            $0.hasCustomMap && types[safe: Int($0.customMap.type)] == "com.apple.notes.ICTable"
        }) else { return nil }
        var rows: (locations: [Data: Int], size: Int) = ([:], 0)
        var columns: (locations: [Data: Int], size: Int) = ([:], 0)
        var cellColumns: MergeableDataObjectEntry?
        for entry in root.customMap.mapEntry {
            guard let object = objects[safe: Int(entry.value.objectIndex)] else { continue }
            switch keys[safe: Int(entry.key)] {
            case "crRows": rows = locations(object)
            case "crColumns": columns = locations(object)
            case "cellColumns": cellColumns = object
            default: break
            }
        }
        guard let cellColumns, rows.size >= 1, columns.size >= 1 else { return nil }
        return fill(cellColumns, rows: rows.locations, rowCount: rows.size, columns: columns.locations,
                    columnCount: columns.size)
    }

    /// Converts each cell into its place; cells are stored by column, then by row.
    private func fill(
        _ cellColumns: MergeableDataObjectEntry, rows: [Data: Int], rowCount: Int, columns: [Data: Int],
        columnCount: Int
    ) -> [[String]] {
        let objects = data.mergeableDataObjectEntry
        var table = Array(repeating: Array(repeating: "", count: columnCount), count: rowCount)
        for column in cellColumns.dictionary.element {
            guard let columnIndex = target(column.key).flatMap({ columns[$0] }),
                let rowData = objects[safe: Int(column.value.objectIndex)]
            else { continue }
            for row in rowData.dictionary.element {
                guard let rowIndex = target(row.key).flatMap({ rows[$0] }),
                    let content = objects[safe: Int(row.value.objectIndex)], content.hasNote
                else { continue }
                table[rowIndex][columnIndex] = NoteConverter(note: content.note, context: context, inTable: true)
                    .markdown()
            }
        }
        return table
    }

    /// Where each row or column is, by its UUID, and how many there are.
    private func locations(_ object: MergeableDataObjectEntry) -> ([Data: Int], Int) {
        let ordering = object.orderedSet.ordering.array.attachment.map(\.uuid)
        var indices: [Data: Int] = [:]
        for element in object.orderedSet.ordering.contents.element {
            if let key = target(element.key), let value = target(element.value),
                let index = ordering.firstIndex(of: key) {
                indices[value] = index
            }
        }
        return (indices, ordering.count)
    }

    /// The UUID an object reference points to, through the object's first map entry.
    private func target(_ reference: ObjectID) -> Data? {
        guard let object = data.mergeableDataObjectEntry[safe: Int(reference.objectIndex)],
            let index = object.customMap.mapEntry.first?.value.unsignedIntegerValue
        else { return nil }
        return uuids[safe: Int(index)]
    }
}

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
