import AppleNotesStore
import XCTest

@testable import NotesExportApp

@MainActor
final class ExportModelTests: XCTestCase {
    private func note(_ folder: String, account: String = "iCloud") throws -> NoteSummary {
        let json = """
            {"id": "x-coredata://S/ICNote/p\(Int.random(in: 1...999_999))", "title": "T", "account": "\(account)",
             "folder": "\(folder)", "isLocked": false, "isDeleted": false}
            """
        return try JSONDecoder().decode(NoteSummary.self, from: Data(json.utf8))
    }

    func testFoldersIncludeParentsAndCountOnlyTheirOwnNotes() throws {
        let folders = ExportModel.folders(in: [
            try note("Books/Fiction"), try note("Books/Fiction"), try note("Notes"), try note("Notes", account: "Work")
        ])
        XCTAssertEqual(folders.map(\.path), ["Books", "Books/Fiction", "Notes", "Notes"])
        XCTAssertEqual(folders.map(\.noteCount), [0, 2, 1, 1])
        XCTAssertEqual(folders.map(\.depth), [0, 1, 0, 0])
        XCTAssertEqual(folders.map(\.account), ["iCloud", "iCloud", "iCloud", "Work"])
    }

    func testExcludedFoldersAreRememberedAndLeaveOtherFoldersIn() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "ExportModelTests-\(UUID())"))
        let model = ExportModel(defaults: defaults)
        let fiction = NotesFolder(account: "iCloud", path: "Books/Fiction", noteCount: 2)
        model.setIncluded(fiction, false)
        XCTAssertFalse(model.isIncluded(try note("Books/Fiction")))
        XCTAssertTrue(model.isIncluded(try note("Books")))
        XCTAssertTrue(model.isIncluded(try note("Books/Fiction", account: "Work")))
        XCTAssertEqual(ExportModel(defaults: defaults).excludedFolders, [fiction.id])
    }

    func testEachExportGetsANewFolder() throws {
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent("dest-\(UUID())")
        defer { try? FileManager.default.removeItem(at: destination) }
        let now = Date(timeIntervalSince1970: 0)
        let first = ExportModel.newExportFolder(in: destination, now: now)
        XCTAssertTrue(first.lastPathComponent.hasPrefix("Notes 19"))
        try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
        XCTAssertEqual(
            ExportModel.newExportFolder(in: destination, now: now).lastPathComponent, first.lastPathComponent + " 2")
    }
}
