import AppKit
import AppleNotesStore
import Foundation

/// A Notes folder the user can include in exports.
struct NotesFolder: Hashable, Identifiable {
    let account: String?
    /// Nested folders joined with "/".
    let path: String
    let noteCount: Int

    /// Stable across launches: the account and path.
    var id: String { "\(account ?? "")\u{1F}\(path)" }
    var name: String { path.split(separator: "/").last.map(String.init) ?? path }
    var depth: Int { path.split(separator: "/").count - 1 }

    /// This folder or one inside it.
    func contains(_ note: NoteSummary) -> Bool {
        note.account == account && (note.folder == path || note.folder.hasPrefix(path + "/"))
    }
}

/// The menu bar app's state: the notes list, chosen folders and destination, and export progress.
@MainActor
final class ExportModel: ObservableObject {
    enum Status: Equatable {
        case idle
        case working(String)
        case exported(count: Int, skipped: Int, folder: URL)
        case copied(String)
        case failed(String)
    }

    @Published private(set) var notes: [NoteSummary] = []
    @Published private(set) var folders: [NotesFolder] = []
    @Published private(set) var needsFullDiskAccess = false
    @Published private(set) var status = Status.idle
    @Published var search = ""
    @Published var excludedFolders: Set<String> {
        didSet { defaults.set(Array(excludedFolders), forKey: "excludedFolders") }
    }
    @Published var destination: URL? {
        didSet { defaults.set(destination?.path, forKey: "destination") }
    }

    private let defaults: UserDefaults
    private let notesFolder: URL

    init(defaults: UserDefaults = .standard, notesFolder: URL = NotesDatabase.defaultFolder) {
        self.defaults = defaults
        self.notesFolder = notesFolder
        // Folders are remembered as excluded, so folders created later are exported by default.
        excludedFolders = Set(defaults.stringArray(forKey: "excludedFolders") ?? [])
        destination = defaults.string(forKey: "destination").map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    var isWorking: Bool {
        if case .working = status { return true }
        return false
    }

    /// Notes whose title or folder matches the search, most recently changed first.
    var searchResults: [NoteSummary] {
        let query = search.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return [] }
        return notes
            .filter {
                $0.title.localizedCaseInsensitiveContains(query) || $0.folder.localizedCaseInsensitiveContains(query)
            }
            .sorted { ($0.modified ?? .distantPast) > ($1.modified ?? .distantPast) }
    }

    var selectedNoteCount: Int {
        notes.filter(isIncluded).count
    }

    func isIncluded(_ note: NoteSummary) -> Bool {
        // A note belongs to its own folder only; parents are chosen separately.
        !excludedFolders.contains(NotesFolder(account: note.account, path: note.folder, noteCount: 0).id)
    }

    func setIncluded(_ folder: NotesFolder, _ included: Bool) {
        if included { excludedFolders.remove(folder.id) } else { excludedFolders.insert(folder.id) }
    }

    /// Reads the notes list again. Called when the menu opens.
    func refresh() {
        let notesFolder = notesFolder
        Task {
            let result = await Task.detached { () -> Result<[NoteSummary], Error> in
                Result { try NotesDatabase(folder: notesFolder).notes() }
            }.value
            switch result {
            case .success(let notes):
                needsFullDiskAccess = false
                self.notes = notes
                folders = Self.folders(in: notes)
            case .failure(NotesDatabaseError.accessDenied):
                needsFullDiskAccess = true
            case .failure(let error):
                status = .failed(String(describing: error))
            }
        }
    }

    /// Every folder that holds notes, with its parents, in account and path order.
    static func folders(in notes: [NoteSummary]) -> [NotesFolder] {
        var counts: [NotesFolder: Int] = [:]
        for note in notes {
            let parts = note.folder.split(separator: "/")
            for depth in parts.indices {
                let path = parts[...depth].joined(separator: "/")
                let folder = NotesFolder(account: note.account, path: path, noteCount: 0)
                counts[folder, default: 0] += depth == parts.count - 1 ? 1 : 0
            }
        }
        return counts
            .map { NotesFolder(account: $0.key.account, path: $0.key.path, noteCount: $0.value) }
            .sorted {
                let first = [$0.account ?? "", $0.path]
                let second = [$1.account ?? "", $1.path]
                return zip(first, second).lazy.map { $0.localizedStandardCompare($1) }
                    .first { $0 != .orderedSame } == .orderedAscending
            }
    }

    /// Copies a note's Markdown to the clipboard.
    func copy(_ note: NoteSummary) {
        let notesFolder = notesFolder
        status = .working("Copying “\(note.title)”…")
        Task {
            let result = await Task.detached {
                Result { try NotesDatabase(folder: notesFolder).markdown(forNoteID: note.id) }
            }.value
            switch result {
            case .success(let markdown):
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(markdown, forType: .string)
                status = .copied(note.title)
            case .failure(let error):
                status = .failed(String(describing: error))
            }
        }
    }

    func chooseDestination() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.message = "Choose where exports go. Each export makes a new folder here."
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK { destination = panel.url }
    }

    /// Exports the chosen folders' notes into a new dated folder inside the destination.
    func export() {
        guard let destination else { return chooseDestination() }
        let notes = notes.filter(isIncluded)
        let notesFolder = notesFolder
        let folder = Self.newExportFolder(in: destination)
        status = .working("Exporting \(notes.count) notes…")
        Task {
            let result = await Task.detached {
                Result { try NotesDatabase(folder: notesFolder).export(notes, to: folder) }
            }.value
            switch result {
            case .success(let export):
                status = .exported(count: export.files.count, skipped: export.skipped.count, folder: folder)
            case .failure(let error):
                status = .failed(String(describing: error))
            }
        }
    }

    /// `Notes 2026-12-01 14.05`, or with a number if that exists.
    static func newExportFolder(in destination: URL, now: Date = Date()) -> URL {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH.mm"
        let base = "Notes \(formatter.string(from: now))"
        var candidate = destination.appendingPathComponent(base, isDirectory: true)
        var number = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = destination.appendingPathComponent("\(base) \(number)", isDirectory: true)
            number += 1
        }
        return candidate
    }

    func showInFinder(_ folder: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([folder])
    }

    func openFullDiskAccessSettings() {
        let url = "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
        if let url = URL(string: url) { NSWorkspace.shared.open(url) }
    }
}
