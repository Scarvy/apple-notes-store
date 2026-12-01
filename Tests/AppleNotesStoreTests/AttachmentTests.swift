import Gzip
import SQLite3
import XCTest

@testable import AppleNotesStore

/// Hashtags, links to notes, URL cards, images, drawings, tables and highlights, in a small database laid
/// out like Notes' own.
final class AttachmentTests: XCTestCase {
    private var folder: URL!
    private let object = "\u{FFFC}"

    // swiftlint:disable:next function_body_length
    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("notes-" + UUID().uuidString)
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let account = folder.appendingPathComponent("Accounts/ACCT")
        try files.createDirectory(
            at: account.appendingPathComponent("Media/MEDIA1"), withIntermediateDirectories: true)
        try Data("png".utf8).write(to: account.appendingPathComponent("Media/MEDIA1/photo.png"))
        try files.createDirectory(
            at: account.appendingPathComponent("FallbackImages/DRAW/G1"), withIntermediateDirectories: true)
        try Data("drawing".utf8).write(to: account.appendingPathComponent("FallbackImages/DRAW/G1/FallbackImage.png"))

        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(folder.appendingPathComponent("NoteStore.sqlite").path, &handle), SQLITE_OK)
        defer { sqlite3_close(handle) }
        XCTAssertEqual(sqlite3_exec(handle, """
            CREATE TABLE Z_PRIMARYKEY (Z_ENT INTEGER, Z_NAME TEXT);
            INSERT INTO Z_PRIMARYKEY VALUES (5, 'ICAttachment'), (9, 'ICInlineAttachment'), (11, 'ICMedia'),
                (12, 'ICNote'), (14, 'ICAccount'), (15, 'ICFolder');
            CREATE TABLE Z_METADATA (Z_UUID TEXT);
            INSERT INTO Z_METADATA VALUES ('STORE');
            CREATE TABLE ZICNOTEDATA (ZNOTE INTEGER, ZDATA BLOB);
            CREATE TABLE ZICCLOUDSYNCINGOBJECT (
                Z_PK INTEGER, Z_ENT INTEGER, ZIDENTIFIER TEXT, ZNAME TEXT, ZTITLE1 TEXT, ZTITLE2 TEXT,
                ZFOLDER INTEGER, ZPARENT INTEGER, ZOWNER INTEGER, ZFOLDERTYPE INTEGER, ZMODIFICATIONDATE1 REAL,
                ZNOTE INTEGER, ZMEDIA INTEGER, ZTYPEUTI TEXT, ZALTTEXT TEXT, ZTOKENCONTENTIDENTIFIER TEXT,
                ZTITLE TEXT, ZURLSTRING TEXT, ZMERGEABLEDATA1 BLOB, ZFALLBACKIMAGEGENERATION TEXT,
                ZFILENAME TEXT, ZGENERATION1 TEXT);
            INSERT INTO ZICCLOUDSYNCINGOBJECT (Z_PK, Z_ENT, ZIDENTIFIER, ZNAME) VALUES (1, 14, 'ACCT', 'iCloud');
            INSERT INTO ZICCLOUDSYNCINGOBJECT (Z_PK, Z_ENT, ZTITLE2, ZOWNER, ZFOLDERTYPE) VALUES
                (10, 15, 'Notes', 1, 0), (11, 15, 'Books', 1, 0);
            INSERT INTO ZICCLOUDSYNCINGOBJECT (Z_PK, Z_ENT, ZIDENTIFIER, ZTITLE1, ZFOLDER) VALUES
                (20, 12, 'AAAA-1111', 'Main', 10), (21, 12, 'BBBB-2222', 'Other (draft)', 11);
            INSERT INTO ZICCLOUDSYNCINGOBJECT (Z_PK, Z_ENT, ZIDENTIFIER, ZNOTE, ZTYPEUTI, ZALTTEXT,
                ZTOKENCONTENTIDENTIFIER, ZTITLE, ZURLSTRING, ZMEDIA, ZFALLBACKIMAGEGENERATION) VALUES
                (40, 9, 'TAG', 20, 'com.apple.notes.inlinetextattachment.hashtag', '#books', NULL, NULL, NULL, NULL,
                    NULL),
                (41, 9, 'LINK', 20, 'com.apple.notes.inlinetextattachment.link', 'Other',
                    'applenotes:note/bbbb-2222?ownerIdentifier=x', NULL, NULL, NULL, NULL),
                (42, 5, 'CARD', 20, 'public.url', NULL, NULL, 'Readwise', 'https://readwise.io', NULL, NULL),
                (43, 5, 'IMG', 20, 'public.png', NULL, NULL, NULL, NULL, 30, NULL),
                (44, 5, 'DRAW', 20, 'com.apple.paper', NULL, NULL, NULL, NULL, NULL, 'G1'),
                (45, 5, 'TABLE', 20, 'com.apple.notes.table', NULL, NULL, NULL, NULL, NULL, NULL),
                (46, 5, 'GONE', 20, 'public.jpeg', NULL, NULL, NULL, NULL, 31, NULL);
            INSERT INTO ZICCLOUDSYNCINGOBJECT (Z_PK, Z_ENT, ZIDENTIFIER, ZFILENAME) VALUES
                (30, 11, 'MEDIA1', 'photo.png'), (31, 11, 'MEDIA2', 'missing.jpeg');
            """, nil, nil, nil), SQLITE_OK)
        let table = try Self.table([["Book", "Pages"], ["Dune | 1", "412"]]).serializedData(partial: true)
        try Self.execute(handle, "UPDATE ZICCLOUDSYNCINGOBJECT SET ZMERGEABLEDATA1 = ? WHERE Z_PK = 45",
                         try table.gzipped())

        let main = try Self.note([
            ("Main\n", { $0.paragraphStyle.styleType = 0 }),
            (object, { $0.attachmentInfo = Self.info("TAG", "com.apple.notes.inlinetextattachment.hashtag") }),
            (" ", { _ in }),
            (object, { $0.attachmentInfo = Self.info("LINK", "com.apple.notes.inlinetextattachment.link") }),
            ("\n", { _ in }),
            (object, { $0.attachmentInfo = Self.info("CARD", "public.url") }),
            ("\n", { _ in }),
            (object, { $0.attachmentInfo = Self.info("IMG", "public.png") }),
            ("\n", { _ in }),
            (object, { $0.attachmentInfo = Self.info("DRAW", "com.apple.paper") }),
            ("\n", { _ in }),
            (object, { $0.attachmentInfo = Self.info("TABLE", "com.apple.notes.table") }),
            ("\n", { _ in }),
            ("Highlighted", { $0.emphasisStyle = 1 }),
            (" see ", { _ in }),
            ("Other", { $0.link = "applenotes:note/bbbb-2222" }),
            ("\n", { _ in }),
            (object, { $0.attachmentInfo = Self.info("GONE", "public.jpeg") })
        ])
        try Self.execute(handle, "INSERT INTO ZICNOTEDATA VALUES (20, ?)", main)
        try Self.execute(handle, "INSERT INTO ZICNOTEDATA VALUES (21, ?)", try Self.note([("Other\n", { _ in })]))
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    func testConvertsEveryAttachmentKind() throws {
        let account = folder.appendingPathComponent("Accounts/ACCT").absoluteString
        XCTAssertEqual(try NotesDatabase(folder: folder).markdown(forNoteID: "p20"), """
            # Main
            #books [Other (draft)](applenotes:note/bbbb-2222?ownerIdentifier=x)
            [**Readwise**](https://readwise.io)
            ![](\(account)Media/MEDIA1/photo.png)
            ![](\(account)FallbackImages/DRAW/G1/FallbackImage.png)

            | Book | Pages |
            | -- | -- |
            | Dune \\| 1 | 412 |

            <mark>Highlighted</mark> see [Other](applenotes:note/bbbb-2222)
             **(attachment unavailable)**
            """)
    }

    func testExportCopiesAttachmentsAndLinksNotesToEachOther() throws {
        let output = folder.appendingPathComponent("export")
        let export = try NotesDatabase(folder: folder).export(to: output)
        XCTAssertEqual(export.files.map(\.path), ["Books/Other (draft).md", "Notes/Main.md"])
        XCTAssertEqual(
            export.files[1].attachments, ["Notes/Attachments/photo.png", "Notes/Attachments/FallbackImage.png"])
        let main = try String(contentsOf: output.appendingPathComponent("Notes/Main.md"), encoding: .utf8)
        XCTAssertTrue(main.contains("[Other (draft)](../Books/Other%20%28draft%29.md)"), main)
        XCTAssertTrue(main.contains("![](Attachments/photo.png)"), main)
        XCTAssertTrue(main.contains("![](Attachments/FallbackImage.png)"), main)
        XCTAssertEqual(
            try String(contentsOf: output.appendingPathComponent("Notes/Attachments/photo.png"), encoding: .utf8),
            "png")
    }

    func testRelativePaths() {
        XCTAssertEqual(NotesDatabase.relativePath(from: "A/B/n.md", to: "A/C/m.md"), "../C/m.md")
        XCTAssertEqual(NotesDatabase.relativePath(from: "n.md", to: "A/m.md"), "A/m.md")
        XCTAssertEqual(NotesDatabase.relativePath(from: "A/n.md", to: "A/Attachments/x.png"), "Attachments/x.png")
    }

    // MARK: Fixture helpers

    private static func info(_ identifier: String, _ type: String) -> AttachmentInfo {
        var info = AttachmentInfo()
        info.attachmentIdentifier = identifier
        info.typeUti = type
        return info
    }

    private static func note(_ runs: [(String, (inout AttributeRun) -> Void)]) throws -> Data {
        var store = NoteStoreProto()
        store.document.note = Self.noteContent(runs)
        return try store.serializedData(partial: true).gzipped()
    }

    private static func noteContent(_ runs: [(String, (inout AttributeRun) -> Void)]) -> Note {
        var note = Note()
        note.noteText = runs.map(\.0).joined()
        note.attributeRun = runs.map { text, configure in
            var run = AttributeRun()
            run.length = Int32((text as NSString).length)
            configure(&run)
            return run
        }
        return note
    }

    // A table as Notes stores it: a root map pointing at ordered row and column sets and at cells by
    // column, then row, all through references to UUIDs.
    // swiftlint:disable:next function_body_length
    private static func table(_ cells: [[String]]) -> MergableDataProto {
        var data = MergeableDataObjectData()
        data.mergeableDataObjectKeyItem = ["crRows", "crColumns", "cellColumns"]
        data.mergeableDataObjectTypeItem = ["com.apple.CRDT.NSUUID", "com.apple.notes.ICTable"]
        let rowCount = cells.count
        let columnCount = cells[0].count
        data.mergeableDataObjectUuidItem = (0..<(rowCount + columnCount)).map { Data([UInt8($0), 0xAB]) }
        var objects: [MergeableDataObjectEntry] = []
        func add(_ entry: MergeableDataObjectEntry) -> Int32 {
            objects.append(entry)
            return Int32(objects.count - 1)
        }
        func reference(_ index: Int32) -> ObjectID {
            var id = ObjectID()
            id.objectIndex = index
            return id
        }
        // Objects referring to each UUID: rows first, then columns.
        let uuidReferences = (0..<(rowCount + columnCount)).map { uuid -> Int32 in
            var entry = MergeableDataObjectEntry()
            var map = MergeableDataObjectMap()
            var mapEntry = MapEntry()
            mapEntry.value.unsignedIntegerValue = UInt64(uuid)
            map.mapEntry = [mapEntry]
            entry.customMap = map
            return add(entry)
        }
        func orderedSet(_ uuids: Range<Int>) -> Int32 {
            var entry = MergeableDataObjectEntry()
            entry.orderedSet.ordering.array.attachment = uuids.map {
                var attachment = OrderedSetOrderingArrayAttachment()
                attachment.uuid = data.mergeableDataObjectUuidItem[$0]
                return attachment
            }
            entry.orderedSet.ordering.contents.element = uuids.map {
                var element = DictionaryElement()
                element.key = reference(uuidReferences[$0])
                element.value = reference(uuidReferences[$0])
                return element
            }
            return add(entry)
        }
        let rows = orderedSet(0..<rowCount)
        let columns = orderedSet(rowCount..<(rowCount + columnCount))
        var cellColumns = MergeableDataObjectEntry()
        for column in 0..<columnCount {
            var columnEntry = MergeableDataObjectEntry()
            for row in 0..<rowCount {
                var cell = MergeableDataObjectEntry()
                cell.note = noteContent([(cells[row][column], { _ in })])
                var element = DictionaryElement()
                element.key = reference(uuidReferences[row])
                element.value = reference(add(cell))
                columnEntry.dictionary.element.append(element)
            }
            var element = DictionaryElement()
            element.key = reference(uuidReferences[rowCount + column])
            element.value = reference(add(columnEntry))
            cellColumns.dictionary.element.append(element)
        }
        let cellColumnsIndex = add(cellColumns)
        var root = MergeableDataObjectEntry()
        root.customMap.type = 1
        root.customMap.mapEntry = [(0, rows), (1, columns), (2, cellColumnsIndex)].map { key, index in
            var entry = MapEntry()
            entry.key = Int32(key)
            entry.value = reference(index)
            return entry
        }
        _ = add(root)
        data.mergeableDataObjectEntry = objects
        var table = MergableDataProto()
        table.mergableDataObject.mergeableDataObjectData = data
        return table
    }

    private static func execute(_ handle: OpaquePointer?, _ sql: String, _ blob: Data) throws {
        var statement: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(handle, sql, -1, &statement, nil), SQLITE_OK)
        _ = blob.withUnsafeBytes { sqlite3_bind_blob(statement, 1, $0.baseAddress, Int32(blob.count), nil) }
        XCTAssertEqual(sqlite3_step(statement), SQLITE_DONE)
        sqlite3_finalize(statement)
    }
}
