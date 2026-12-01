import Foundation
import SQLite3

/// One note as Notes lists it: where it is and when it changed, without its content.
public struct NoteSummary: Codable, Equatable, Sendable {
    /// The Notes scripting ID, `x-coredata://<store UUID>/ICNote/p<number>`.
    public let id: String
    public let title: String
    /// The account's name, such as "iCloud" or "On My Mac".
    public let account: String?
    /// The folder path within the account, nested folders joined with "/".
    public let folder: String
    public let created: Date?
    public let modified: Date?
    /// Locked with a password: its content is encrypted and can't be read.
    public let isLocked: Bool
    /// In Recently Deleted.
    public let isDeleted: Bool
}

extension NotesDatabase {
    /// Every note, sorted by account, folder and title. Notes in Recently Deleted are left out unless
    /// `includingDeleted`.
    public func notes(includingDeleted: Bool = false) throws -> [NoteSummary] {
        guard let noteEntity = entities["ICNote"] else { return [] }
        let folders = try folders()
        let accounts = try accountNames()
        var notes: [NoteSummary] = []
        let sql = """
            SELECT Z_PK, \(column("ZTITLE1")), ZFOLDER, \(column("ZCREATIONDATE3", "ZCREATIONDATE1")),
                \(column("ZMODIFICATIONDATE1")), \(column("ZISPASSWORDPROTECTED"))
            FROM ZICCLOUDSYNCINGOBJECT
            WHERE Z_ENT = ? AND ZFOLDER IS NOT NULL AND COALESCE(\(column("ZMARKEDFORDELETION")), 0) = 0
            """
        try Self.query(connection, sql, bind: { sqlite3_bind_int($0, 1, noteEntity) }, row: { row in
            let primaryKey = sqlite3_column_int64(row, 0)
            let folder = folders[sqlite3_column_int64(row, 2)]
            notes.append(NoteSummary(
                id: noteID(primaryKey: primaryKey),
                title: Self.text(row, 1) ?? "",
                account: folder?.account.flatMap { accounts[$0] },
                folder: folder?.path ?? "",
                created: Self.date(row, 3),
                modified: Self.date(row, 4),
                isLocked: sqlite3_column_int(row, 5) == 1,
                isDeleted: folder?.isTrash ?? false))
        })
        return notes
            .filter { includingDeleted || !$0.isDeleted }
            .sorted { first, second in
                // Like Finder: case-insensitive, numbers in numeric order.
                let keys = { (note: NoteSummary) in [note.account ?? "", note.folder, note.title, note.id] }
                let order = zip(keys(first), keys(second)).lazy.map { $0.localizedStandardCompare($1) }
                return order.first { $0 != .orderedSame } == .orderedAscending
            }
    }

    /// The note with this scripting ID (or `p123`), including one in Recently Deleted.
    public func summary(forNoteID noteID: String) throws -> NoteSummary {
        guard let primaryKey = Self.primaryKey(fromNoteID: noteID),
            let summary = try notes(includingDeleted: true).first(where: {
                Self.primaryKey(fromNoteID: $0.id) == primaryKey
            })
        else { throw NotesDatabaseError.noteNotFound(noteID) }
        return summary
    }

    /// The scripting ID Notes gives this note, so IDs match what AppleScript and Shortcuts report.
    func noteID(primaryKey: Int64) -> String {
        "x-coredata://\(storeUUID ?? "")/ICNote/p\(primaryKey)"
    }

    private struct Folder {
        let path: String
        let account: Int64?
        let isTrash: Bool
    }

    private func folders() throws -> [Int64: Folder] {
        guard let folderEntity = entities["ICFolder"] else { return [:] }
        struct Row {
            let title: String
            let parent: Int64?
            let account: Int64?
            let type: Int32
        }
        var rows: [Int64: Row] = [:]
        let sql = """
            SELECT Z_PK, \(column("ZTITLE2")), \(column("ZPARENT")), \(column("ZOWNER")), \(column("ZFOLDERTYPE"))
            FROM ZICCLOUDSYNCINGOBJECT WHERE Z_ENT = ?
            """
        try Self.query(connection, sql, bind: { sqlite3_bind_int($0, 1, folderEntity) }, row: { row in
            func optionalInt(_ column: Int32) -> Int64? {
                sqlite3_column_type(row, column) == SQLITE_NULL ? nil : sqlite3_column_int64(row, column)
            }
            rows[sqlite3_column_int64(row, 0)] = Row(
                title: Self.text(row, 1) ?? "", parent: optionalInt(2), account: optionalInt(3),
                type: sqlite3_column_int(row, 4))
        })
        return rows.mapValues { row in
            var titles = [row.title]
            var isTrash = row.type == Self.trashFolderType
            var parent = row.parent
            var seen: Set<Int64> = []
            while let key = parent, let next = rows[key], seen.insert(key).inserted {
                titles.insert(next.title, at: 0)
                isTrash = isTrash || next.type == Self.trashFolderType
                parent = next.parent
            }
            return Folder(path: titles.joined(separator: "/"), account: row.account, isTrash: isTrash)
        }
    }

    /// ZFOLDERTYPE of Recently Deleted.
    private static let trashFolderType: Int32 = 1

    private func accountNames() throws -> [Int64: String] {
        guard let accountEntity = entities["ICAccount"] else { return [:] }
        var names: [Int64: String] = [:]
        try Self.query(
            connection, "SELECT Z_PK, \(column("ZNAME")) FROM ZICCLOUDSYNCINGOBJECT WHERE Z_ENT = ?",
            bind: { sqlite3_bind_int($0, 1, accountEntity) },
            row: { row in names[sqlite3_column_int64(row, 0)] = Self.text(row, 1) })
        return names
    }
}
