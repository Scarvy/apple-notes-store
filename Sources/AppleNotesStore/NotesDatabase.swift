import Foundation
import Gzip
import SQLite3

public enum NotesDatabaseError: LocalizedError, CustomStringConvertible, Equatable {
    /// macOS blocked reading Notes' data folder.
    case accessDenied
    case noteNotFound(String)
    /// The note is locked with a password, so its content is encrypted.
    case noteLocked(String)
    case exportFolderNotEmpty(String)
    case sqlite(String)

    public var description: String {
        switch self {
        case .accessDenied:
            "Reading Notes needs Full Disk Access. Turn it on for this app in System Settings → Privacy & "
                + "Security → Full Disk Access, then try again."
        case .noteNotFound(let id): "Note \(id) wasn't found in the Notes database."
        case .noteLocked(let id): "Note \(id) is locked with a password."
        case .exportFolderNotEmpty(let path): "\(path) isn't empty. Export into a new or empty folder."
        case .sqlite(let message): "Couldn't read the Notes database: \(message)"
        }
    }

    public var errorDescription: String? { description }
}

/// A read-only snapshot of Apple Notes' database (`NoteStore.sqlite` and its -wal/-shm files), copied
/// once when opened so Notes can keep writing to the original. Open a new one to see later changes.
public final class NotesDatabase {
    /// Where Notes keeps its database and attachments.
    public static let defaultFolder = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Group Containers/group.com.apple.notes")

    let folder: URL
    private let snapshot: URL
    let connection: OpaquePointer
    /// Core Data entity numbers (ICNote, ICMedia, ICAccount…) from Z_PRIMARYKEY.
    let entities: [String: Int32]
    /// The store's UUID, which Notes scripting IDs (`x-coredata://<UUID>/ICNote/p123`) start with.
    let storeUUID: String?
    /// Columns of ZICCLOUDSYNCINGOBJECT; their numbered names change between Notes versions.
    let columns: Set<String>

    public init(folder: URL = defaultFolder) throws {
        self.folder = folder
        let files = FileManager.default
        snapshot = files.temporaryDirectory.appendingPathComponent("apple-notes-" + UUID().uuidString)
        try files.createDirectory(at: snapshot, withIntermediateDirectories: true)
        let original = folder.appendingPathComponent("NoteStore.sqlite")
        // Notes' folder is protected by Full Disk Access, and macOS doesn't prompt for it. Check before
        // copying: a blocked copy reports the error against the destination, which is misleading.
        try Self.checkAccess(to: folder)
        do {
            try files.copyItem(at: original, to: snapshot.appendingPathComponent("NoteStore.sqlite"))
        } catch {
            throw NotesDatabaseError.sqlite("NoteStore.sqlite couldn't be copied (\(error.localizedDescription))")
        }
        for suffix in ["-wal", "-shm"] where files.fileExists(atPath: original.path + suffix) {
            try? files.copyItem(
                atPath: original.path + suffix,
                toPath: snapshot.appendingPathComponent("NoteStore.sqlite").path + suffix)
        }
        var handle: OpaquePointer?
        let path = snapshot.appendingPathComponent("NoteStore.sqlite").path
        guard sqlite3_open_v2(path, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK,
            let handle
        else {
            throw NotesDatabaseError.sqlite("NoteStore.sqlite couldn't be opened")
        }
        connection = handle
        var entities: [String: Int32] = [:]
        try Self.query(handle, "SELECT Z_ENT, Z_NAME FROM Z_PRIMARYKEY") { row in
            if let name = Self.text(row, 1) { entities[name] = sqlite3_column_int(row, 0) }
        }
        self.entities = entities
        var storeUUID: String?
        try? Self.query(handle, "SELECT Z_UUID FROM Z_METADATA LIMIT 1") { storeUUID = Self.text($0, 0) }
        self.storeUUID = storeUUID
        var columns: Set<String> = []
        try Self.query(handle, "PRAGMA table_info(ZICCLOUDSYNCINGOBJECT)") { row in
            if let name = Self.text(row, 1) { columns.insert(name) }
        }
        self.columns = columns
    }

    deinit {
        sqlite3_close(connection)
        try? FileManager.default.removeItem(at: snapshot)
    }

    /// True when the Notes folder can be read (Full Disk Access is granted, or not needed).
    public static func canRead(folder: URL = defaultFolder) -> Bool {
        (try? checkAccess(to: folder)) != nil
    }

    private static func checkAccess(to folder: URL) throws {
        do {
            _ = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        } catch let error as CocoaError where error.code == .fileReadNoPermission {
            throw NotesDatabaseError.accessDenied
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            throw NotesDatabaseError.sqlite("Notes data wasn't found. Open Notes once, then try again.")
        } catch {
            throw NotesDatabaseError.accessDenied
        }
    }

    /// The note's current content as Markdown, keeping formatting, links and attachments.
    /// `noteID` is the Notes scripting ID (`x-coredata://…/ICNote/p123`), or just `p123`.
    public func markdown(forNoteID noteID: String) throws -> String {
        guard let primaryKey = Self.primaryKey(fromNoteID: noteID) else {
            throw NotesDatabaseError.noteNotFound(noteID)
        }
        let note = try note(primaryKey: primaryKey)
        return NoteConverter(note: note) { [self] in try? attachmentURL(identifier: $0) }.markdown()
    }

    /// The Core Data primary key at the end of a Notes scripting ID, e.g. 235619 in `…/ICNote/p235619`.
    static func primaryKey(fromNoteID noteID: String) -> Int64? {
        noteID.firstMatch(of: #/p(\d+)$/#).flatMap { Int64($0.1) }
    }

    func note(primaryKey: Int64) throws -> Note {
        if try isLocked(primaryKey: primaryKey) { throw NotesDatabaseError.noteLocked("p\(primaryKey)") }
        var data: Data?
        try Self.query(
            connection, "SELECT ZDATA FROM ZICNOTEDATA WHERE ZNOTE = ?",
            bind: { sqlite3_bind_int64($0, 1, primaryKey) },
            row: { row in
                if let blob = sqlite3_column_blob(row, 0) {
                    data = Data(bytes: blob, count: Int(sqlite3_column_bytes(row, 0)))
                }
            })
        guard let data else { throw NotesDatabaseError.noteNotFound("p\(primaryKey)") }
        do {
            return try NoteStoreProto(serializedBytes: data.gunzipped(), partial: true).document.note
        } catch {
            throw NotesDatabaseError.sqlite("note p\(primaryKey) couldn't be decoded (\(error))")
        }
    }

    private func isLocked(primaryKey: Int64) throws -> Bool {
        guard columns.contains("ZISPASSWORDPROTECTED") else { return false }
        var locked = false
        try Self.query(
            connection, "SELECT ZISPASSWORDPROTECTED FROM ZICCLOUDSYNCINGOBJECT WHERE Z_PK = ?",
            bind: { sqlite3_bind_int64($0, 1, primaryKey) },
            row: { locked = sqlite3_column_int($0, 0) == 1 })
        return locked
    }

    /// Where an attachment's file lives, relative to the account's folder, or nil if it can't be resolved.
    func attachmentURL(identifier: String) throws -> URL? {
        var media: Int64?
        try Self.query(
            connection, "SELECT ZMEDIA FROM ZICCLOUDSYNCINGOBJECT WHERE ZIDENTIFIER = ?",
            bind: { sqlite3_bind_text($0, 1, identifier, -1, Self.transient) },
            row: { media = sqlite3_column_int64($0, 0) })
        guard let media, let mediaEntity = entities["ICMedia"], let accountEntity = entities["ICAccount"] else {
            return nil
        }
        var file: AttachmentFile?
        let sql = """
            SELECT ZIDENTIFIER, ZFILENAME, \(column("ZGENERATION1"))
            FROM ZICCLOUDSYNCINGOBJECT WHERE Z_ENT = ? AND Z_PK = ?
            """
        try Self.query(
            connection, sql,
            bind: {
                sqlite3_bind_int($0, 1, mediaEntity)
                sqlite3_bind_int64($0, 2, media)
            },
            row: { file = AttachmentFile(identifier: Self.text($0, 0) ?? "", name: Self.text($0, 1) ?? "",
                                         generation: Self.text($0, 2)) })
        var account: String?
        try Self.query(
            connection, "SELECT ZIDENTIFIER FROM ZICCLOUDSYNCINGOBJECT WHERE Z_ENT = ? LIMIT 1",
            bind: { sqlite3_bind_int($0, 1, accountEntity) },
            row: { account = Self.text($0, 0) })
        guard let file, let account else { return nil }
        // e.g. Accounts/<account>/Media/<media id>/<generation>/photo.jpeg
        var url = folder.appendingPathComponent("Accounts/\(account)/Media/\(file.identifier)")
        if let generation = file.generation, !generation.isEmpty { url.appendPathComponent(generation) }
        return url.appendingPathComponent(file.name)
    }

    // MARK: SQLite helpers

    /// The first of `names` that this Notes version's ZICCLOUDSYNCINGOBJECT has, or `NULL`.
    func column(_ names: String...) -> String {
        names.first(where: columns.contains) ?? "NULL"
    }

    static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    static func text(_ row: OpaquePointer, _ column: Int32) -> String? {
        sqlite3_column_text(row, column).map { String(cString: $0) }
    }

    /// A Core Data date (seconds since 2001-01-01), or nil when the column is NULL.
    static func date(_ row: OpaquePointer, _ column: Int32) -> Date? {
        sqlite3_column_type(row, column) == SQLITE_NULL
            ? nil : Date(timeIntervalSinceReferenceDate: sqlite3_column_double(row, column))
    }

    private struct AttachmentFile {
        let identifier: String
        let name: String
        let generation: String?
    }

    static func query(
        _ connection: OpaquePointer, _ sql: String, bind: (OpaquePointer) -> Void = { _ in },
        row: (OpaquePointer) -> Void
    ) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(connection, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw NotesDatabaseError.sqlite(String(cString: sqlite3_errmsg(connection)))
        }
        defer { sqlite3_finalize(statement) }
        bind(statement)
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_ROW {
                row(statement)
            } else if result == SQLITE_DONE {
                return
            } else {
                throw NotesDatabaseError.sqlite(String(cString: sqlite3_errmsg(connection)))
            }
        }
    }
}
