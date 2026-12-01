import Gzip
import SQLite3
import XCTest

@testable import AppleNotesStore

final class AppleNotesStoreTests: XCTestCase {
    /// One attribute run: text with an optional paragraph style, font weight and link.
    private struct Run {
        let text: String
        var style: Int32?
        var weight: Int32 = 0
        var link = ""
    }

    private func note(_ runs: [Run]) -> Note {
        var note = Note()
        note.noteText = runs.map(\.text).joined()
        note.attributeRun = runs.map { spec in
            var run = AttributeRun()
            run.length = Int32((spec.text as NSString).length)
            if let style = spec.style {
                var paragraph = ParagraphStyle()
                paragraph.styleType = style
                run.paragraphStyle = paragraph
            }
            run.fontWeight = spec.weight
            run.link = spec.link
            return run
        }
        return note
    }

    func testConvertsHeadingsStylesLinksAndLists() {
        let markdown = NoteConverter(note: note([
            Run(text: "Book title\n", style: 0),
            Run(text: "Highlights\n", style: 1),
            Run(text: "Bold", weight: 1), Run(text: " and "), Run(text: "italic", weight: 2), Run(text: "\n"),
            Run(text: "Readwise", link: "https://readwise.io"), Run(text: "\n"),
            Run(text: "First\n", style: 100), Run(text: "Second\n", style: 102), Run(text: "Third\n", style: 102)
        ])).markdown()
        XCTAssertEqual(markdown, """
            # Book title
            ## Highlights
            **Bold** and *italic*
            [Readwise](https://readwise.io)
            - First
            1. Second
            2. Third
            """)
    }

    func testCodeBlocksAndChecklists() {
        var checked = note([Run(text: "Done\n", style: 103), Run(text: "let x = 1\n", style: 4), Run(text: "After\n")])
        checked.attributeRun[0].paragraphStyle.checklist.done = 1
        // A code block opens after a blank line.
        XCTAssertEqual(NoteConverter(note: checked).markdown(), "- [x] Done\n\n```\nlet x = 1\n```\nAfter")
    }

    func testSplitKeepsLineBreaksAndOuterSpaceAsPieces() {
        XCTAssertEqual(NoteConverter.split(" Bold\nNext "), [" ", "Bold", "\n", "Next", " "])
        XCTAssertEqual(NoteConverter.split("Plain"), ["Plain"])
    }

    func testPrimaryKeyFromNoteID() {
        XCTAssertEqual(NotesDatabase.primaryKey(fromNoteID: "x-coredata://E5AB/ICNote/p235619"), 235_619)
        XCTAssertNil(NotesDatabase.primaryKey(fromNoteID: "not-a-note"))
    }

    func testReadsNoteFromDatabaseSnapshot() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("notes-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var store = NoteStoreProto()
        store.document.note = note([Run(text: "Title\n", style: 0), Run(text: "A highlight\n")])
        // Only the fields the reader needs are set, so serialize without the required-field check.
        let blob = try store.serializedData(partial: true).gzipped()
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(folder.appendingPathComponent("NoteStore.sqlite").path, &handle), SQLITE_OK)
        sqlite3_exec(handle, """
            CREATE TABLE Z_PRIMARYKEY (Z_ENT INTEGER, Z_NAME TEXT);
            INSERT INTO Z_PRIMARYKEY VALUES (12, 'ICNote');
            CREATE TABLE ZICNOTEDATA (ZNOTE INTEGER, ZDATA BLOB);
            CREATE TABLE ZICCLOUDSYNCINGOBJECT (Z_PK INTEGER, Z_ENT INTEGER, ZIDENTIFIER TEXT, ZMEDIA INTEGER);
            """, nil, nil, nil)
        var insert: OpaquePointer?
        sqlite3_prepare_v2(handle, "INSERT INTO ZICNOTEDATA VALUES (42, ?)", -1, &insert, nil)
        _ = blob.withUnsafeBytes { sqlite3_bind_blob(insert, 1, $0.baseAddress, Int32(blob.count), nil) }
        XCTAssertEqual(sqlite3_step(insert), SQLITE_DONE)
        sqlite3_finalize(insert)
        sqlite3_close(handle)

        let database = try NotesDatabase(folder: folder)
        XCTAssertEqual(database.entities["ICNote"], 12)
        XCTAssertEqual(try database.markdown(forNoteID: "x-coredata://ABC/ICNote/p42"), "# Title\nA highlight")
        XCTAssertThrowsError(try database.markdown(forNoteID: "x-coredata://ABC/ICNote/p7"))
    }

    func testUnreadableNotesFolderAsksForFullDiskAccess() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("locked-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: folder.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
            try? FileManager.default.removeItem(at: folder)
        }
        XCTAssertFalse(NotesDatabase.canRead(folder: folder))
        XCTAssertThrowsError(try NotesDatabase(folder: folder)) {
            XCTAssertEqual($0 as? NotesDatabaseError, .accessDenied)
            XCTAssertTrue(String(describing: $0).contains("Full Disk Access"))
        }
    }

    func testMissingNotesFolderIsReported() {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("none-" + UUID().uuidString)
        XCTAssertThrowsError(try NotesDatabase(folder: missing))
    }
}
