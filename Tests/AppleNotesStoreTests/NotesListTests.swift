import Gzip
import SQLite3
import XCTest

@testable import AppleNotesStore

/// Listing and exporting against a small database with the columns Notes uses on macOS 26–27.
final class NotesListTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("notes-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(folder.appendingPathComponent("NoteStore.sqlite").path, &handle), SQLITE_OK)
        defer { sqlite3_close(handle) }
        // Accounts 1–2, folders 10–13 (13 is Recently Deleted), notes 20–25.
        sqlite3_exec(handle, """
            CREATE TABLE Z_PRIMARYKEY (Z_ENT INTEGER, Z_NAME TEXT);
            INSERT INTO Z_PRIMARYKEY VALUES (12, 'ICNote'), (14, 'ICAccount'), (15, 'ICFolder');
            CREATE TABLE Z_METADATA (Z_VERSION INTEGER, Z_UUID TEXT);
            INSERT INTO Z_METADATA VALUES (1, 'STORE-UUID');
            CREATE TABLE ZICNOTEDATA (ZNOTE INTEGER, ZDATA BLOB);
            CREATE TABLE ZICCLOUDSYNCINGOBJECT (
                Z_PK INTEGER, Z_ENT INTEGER, ZIDENTIFIER TEXT, ZMEDIA INTEGER, ZNAME TEXT, ZTITLE1 TEXT,
                ZTITLE2 TEXT, ZFOLDER INTEGER, ZPARENT INTEGER, ZOWNER INTEGER, ZFOLDERTYPE INTEGER,
                ZCREATIONDATE3 REAL, ZMODIFICATIONDATE1 REAL, ZISPASSWORDPROTECTED INTEGER,
                ZMARKEDFORDELETION INTEGER);
            INSERT INTO ZICCLOUDSYNCINGOBJECT (Z_PK, Z_ENT, ZNAME) VALUES (1, 14, 'iCloud'), (2, 14, 'On My Mac');
            INSERT INTO ZICCLOUDSYNCINGOBJECT (Z_PK, Z_ENT, ZTITLE2, ZPARENT, ZOWNER, ZFOLDERTYPE) VALUES
                (10, 15, 'Books', NULL, 1, 0), (11, 15, 'Fiction', 10, 1, 0), (12, 15, 'Notes', NULL, 2, 0),
                (13, 15, 'Recently Deleted', NULL, 1, 1);
            INSERT INTO ZICCLOUDSYNCINGOBJECT (Z_PK, Z_ENT, ZTITLE1, ZFOLDER, ZCREATIONDATE3, ZMODIFICATIONDATE1,
                ZISPASSWORDPROTECTED, ZMARKEDFORDELETION) VALUES
                (20, 12, 'Dune', 11, 0, 86400, 0, 0),
                (21, 12, 'Dune', 11, 0, 86400, 0, 0),
                (22, 12, 'Diary', 12, 0, 0, 1, 0),
                (23, 12, 'Old', 13, 0, 0, 0, 0),
                (24, 12, 'Gone', 12, 0, 0, 0, 1),
                (25, 12, 'Reading: list', 10, 0, 0, 0, 0);
            """, nil, nil, nil)
        for primaryKey in [20, 21, 23, 25] {
            var store = NoteStoreProto()
            store.document.note.noteText = "Note \(primaryKey)\nBody\n"
            var run = AttributeRun()
            run.length = Int32(store.document.note.noteText.utf16.count)
            store.document.note.attributeRun = [run]
            let blob = try store.serializedData(partial: true).gzipped()
            var insert: OpaquePointer?
            sqlite3_prepare_v2(handle, "INSERT INTO ZICNOTEDATA VALUES (?, ?)", -1, &insert, nil)
            sqlite3_bind_int(insert, 1, Int32(primaryKey))
            _ = blob.withUnsafeBytes { sqlite3_bind_blob(insert, 2, $0.baseAddress, Int32(blob.count), nil) }
            XCTAssertEqual(sqlite3_step(insert), SQLITE_DONE)
            sqlite3_finalize(insert)
        }
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    func testListsNotesWithFolderPathsAccountsAndScriptingIDs() throws {
        let notes = try NotesDatabase(folder: folder).notes()
        XCTAssertEqual(notes.map(\.title), ["Reading: list", "Dune", "Dune", "Diary"])
        XCTAssertEqual(notes.map(\.folder), ["Books", "Books/Fiction", "Books/Fiction", "Notes"])
        XCTAssertEqual(notes.map(\.account), ["iCloud", "iCloud", "iCloud", "On My Mac"])
        XCTAssertEqual(notes[0].id, "x-coredata://STORE-UUID/ICNote/p25")
        XCTAssertEqual(notes[1].modified, Date(timeIntervalSinceReferenceDate: 86400))
        XCTAssertEqual(notes.map(\.isLocked), [false, false, false, true])
    }

    func testRecentlyDeletedIsLeftOutUnlessAsked() throws {
        let database = try NotesDatabase(folder: folder)
        let all = try database.notes(includingDeleted: true)
        XCTAssertEqual(all.filter(\.isDeleted).map(\.title), ["Old"])
        XCTAssertFalse(all.contains { $0.title == "Gone" }, "Notes marked for deletion are never listed")
        XCTAssertEqual(try database.summary(forNoteID: "p23").title, "Old")
    }

    func testLockedNoteIsReportedNotDecoded() throws {
        XCTAssertThrowsError(try NotesDatabase(folder: folder).markdown(forNoteID: "p22")) {
            XCTAssertEqual($0 as? NotesDatabaseError, .noteLocked("p22"))
        }
    }

    func testExportWritesOneFilePerNoteAndSkipsLockedOnes() throws {
        let output = folder.appendingPathComponent("export")
        let export = try NotesDatabase(folder: folder).export(to: output)
        XCTAssertEqual(export.files.map(\.path), [
            "iCloud/Books/Reading- list.md", "iCloud/Books/Fiction/Dune.md", "iCloud/Books/Fiction/Dune 2.md"
        ])
        XCTAssertEqual(export.skipped.map(\.note.title), ["Diary"])
        let dune = output.appendingPathComponent("iCloud/Books/Fiction/Dune.md")
        XCTAssertEqual(try String(contentsOf: dune, encoding: .utf8), "Note 20\nBody\n")
        let modified = try FileManager.default.attributesOfItem(atPath: dune.path)[.modificationDate] as? Date
        XCTAssertEqual(modified, Date(timeIntervalSinceReferenceDate: 86400))
    }

    func testExportRefusesAFolderWithFilesInIt() throws {
        let output = folder.appendingPathComponent("export")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: output.appendingPathComponent("mine.md"))
        XCTAssertThrowsError(try NotesDatabase(folder: folder).export(to: output)) {
            XCTAssertEqual($0 as? NotesDatabaseError, .exportFolderNotEmpty(output.path))
        }
    }

    func testFileNamesAreSafePathComponents() {
        XCTAssertEqual(NotesDatabase.fileName("a/b: c"), "a-b- c")
        XCTAssertEqual(NotesDatabase.fileName(" .hidden "), "hidden")
        XCTAssertEqual(NotesDatabase.fileName(""), "Untitled")
        var used: Set<String> = []
        XCTAssertEqual(NotesDatabase.uniquePath(folders: ["A"], title: "x", used: &used), "A/x.md")
        XCTAssertEqual(NotesDatabase.uniquePath(folders: ["a"], title: "X", used: &used), "a/X 2.md")
    }
}
