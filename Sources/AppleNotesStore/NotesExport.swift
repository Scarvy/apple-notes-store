import Foundation

/// The result of exporting notes to Markdown files.
public struct NotesExport: Codable, Equatable, Sendable {
    public struct File: Codable, Equatable, Sendable {
        public let note: NoteSummary
        /// Relative to the export folder.
        public let path: String
    }

    public struct Skipped: Codable, Equatable, Sendable {
        public let note: NoteSummary
        public let reason: String
    }

    public var files: [File] = []
    public var skipped: [Skipped] = []
}

extension NotesDatabase {
    /// Writes each note as `<folder path>/<title>.md` in `directory`, under a folder per account when
    /// there is more than one. Each file's modification date is the note's. `directory` must be empty or
    /// not exist yet, so nothing is overwritten. Locked notes and notes that can't be read are skipped.
    public func export(to directory: URL, includingDeleted: Bool = false) throws -> NotesExport {
        let files = FileManager.default
        if let existing = try? files.contentsOfDirectory(atPath: directory.path),
            existing.contains(where: { $0 != ".DS_Store" }) {
            throw NotesDatabaseError.exportFolderNotEmpty(directory.path)
        }
        let notes = try notes(includingDeleted: includingDeleted)
        let byAccount = Set(notes.map(\.account)).count > 1
        var result = NotesExport()
        var used: Set<String> = []
        for note in notes {
            if note.isLocked {
                result.skipped.append(.init(note: note, reason: "locked with a password"))
                continue
            }
            let markdown: String
            do {
                markdown = try self.markdown(forNoteID: note.id)
            } catch {
                result.skipped.append(.init(note: note, reason: String(describing: error)))
                continue
            }
            var folders = note.folder.split(separator: "/").map { Self.fileName(String($0)) }
            if byAccount { folders.insert(Self.fileName(note.account ?? "Notes"), at: 0) }
            let path = Self.uniquePath(folders: folders, title: Self.fileName(note.title), used: &used)
            let url = directory.appendingPathComponent(path)
            try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data((markdown + "\n").utf8).write(to: url, options: .withoutOverwriting)
            if let modified = note.modified {
                try? files.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
            }
            result.files.append(.init(note: note, path: path))
        }
        return result
    }

    /// A name that's safe as one path component: no slashes or colons, not hidden, not too long.
    static func fileName(_ name: String) -> String {
        let cleaned = name
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .components(separatedBy: .newlines).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: ".")))
        return cleaned.isEmpty ? "Untitled" : String(cleaned.prefix(120))
    }

    /// `folders/title.md`, or `title 2.md` and so on when notes in one folder share a title. Compared
    /// case-insensitively, as macOS file names are.
    static func uniquePath(folders: [String], title: String, used: inout Set<String>) -> String {
        var number = 1
        while true {
            let name = number == 1 ? "\(title).md" : "\(title) \(number).md"
            let path = (folders + [name]).joined(separator: "/")
            if used.insert(path.lowercased()).inserted { return path }
            number += 1
        }
    }
}
