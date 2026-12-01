import Foundation

/// The result of exporting notes to Markdown files.
public struct NotesExport: Codable, Equatable, Sendable {
    public struct File: Codable, Equatable, Sendable {
        public let note: NoteSummary
        /// Relative to the export folder.
        public let path: String
        /// Copied attachment files, relative to the export folder.
        public let attachments: [String]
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
    /// there is more than one, and copies its attachments into an `Attachments` folder beside it. Links
    /// between exported notes point at their files. Each file's modification date is the note's.
    /// `directory` must be empty or not exist yet, so nothing is overwritten. Locked notes and notes that
    /// can't be read are skipped.
    public func export(to directory: URL, includingDeleted: Bool = false) throws -> NotesExport {
        try export(try notes(includingDeleted: includingDeleted), to: directory)
    }

    /// Exports just these notes, as `export(to:includingDeleted:)` does.
    public func export(_ notes: [NoteSummary], to directory: URL) throws -> NotesExport {
        let files = FileManager.default
        if let existing = try? files.contentsOfDirectory(atPath: directory.path),
            existing.contains(where: { $0 != ".DS_Store" }) {
            throw NotesDatabaseError.exportFolderNotEmpty(directory.path)
        }
        var result = NotesExport()
        // Plan every path first, so links between notes can point at files not written yet.
        let (paths, used) = Self.plannedPaths(notes)
        var attachments = AttachmentCopier(directory: directory, used: used)
        for note in notes {
            guard !note.isLocked, let key = Self.primaryKey(fromNoteID: note.id), let path = paths[key] else {
                result.skipped.append(.init(note: note, reason: "locked with a password"))
                continue
            }
            var context = context()
            var copyError: Error?
            var copied: [String] = []
            context.fileLink = { source in
                do {
                    let (link, path) = try attachments.copy(source, besideNoteAt: path)
                    copied.append(path)
                    return link
                } catch {
                    copyError = error
                    return source.absoluteString
                }
            }
            context.noteLink = { [self] link in
                // A link to a note that isn't exported keeps opening it in Notes.
                guard let found = try? primaryKey(noteLink: link), let target = paths[found] else {
                    return link
                }
                return Self.linkTarget(Self.relativePath(from: path, to: target))
            }
            let markdown: String
            do {
                markdown = try self.markdown(primaryKey: key, context: context)
                if let copyError { throw copyError }
            } catch {
                result.skipped.append(.init(note: note, reason: String(describing: error)))
                continue
            }
            try Self.write(markdown, to: directory.appendingPathComponent(path), modified: note.modified)
            result.files.append(.init(note: note, path: path, attachments: copied))
        }
        return result
    }

    /// Each unlocked note's file path, by primary key, and every path taken (lowercased).
    private static func plannedPaths(_ notes: [NoteSummary]) -> (paths: [Int64: String], used: Set<String>) {
        let byAccount = Set(notes.map(\.account)).count > 1
        var used: Set<String> = []
        var paths: [Int64: String] = [:]
        for note in notes where !note.isLocked {
            var folders = note.folder.split(separator: "/").map { fileName(String($0)) }
            if byAccount { folders.insert(fileName(note.account ?? "Notes"), at: 0) }
            if let key = primaryKey(fromNoteID: note.id) {
                paths[key] = uniquePath(folders: folders, title: fileName(note.title), used: &used)
            }
        }
        return (paths, used)
    }

    private static func write(_ markdown: String, to url: URL, modified: Date?) throws {
        let files = FileManager.default
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((markdown + "\n").utf8).write(to: url, options: .withoutOverwriting)
        if let modified { try? files.setAttributes([.modificationDate: modified], ofItemAtPath: url.path) }
    }

    /// `target` relative to the folder holding `source`; both relative to the export folder.
    static func relativePath(from source: String, to target: String) -> String {
        let fromFolders = source.split(separator: "/").dropLast()
        let target = target.split(separator: "/")
        var common = 0
        while common < min(fromFolders.count, target.count - 1),
            fromFolders[fromFolders.startIndex + common] == target[common] {
            common += 1
        }
        let ups = Array(repeating: "..", count: fromFolders.count - common)
        return (ups + target[common...].map(String.init)).joined(separator: "/")
    }

    /// A relative path as a Markdown link target: percent-encoded, so spaces and parentheses work.
    static func linkTarget(_ path: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "()")
        return path.addingPercentEncoding(withAllowedCharacters: allowed) ?? path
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

/// Copies attachment files into an `Attachments` folder beside the notes that use them, once per folder.
struct AttachmentCopier {
    let directory: URL
    /// Paths already taken, lowercased.
    var used: Set<String>
    private var copied: [String: String] = [:]

    init(directory: URL, used: Set<String>) {
        self.directory = directory
        self.used = used
    }

    /// Copies `source` (unless already copied for this folder) and returns the link from the note at
    /// `notePath`, and the copy's path relative to the export folder.
    mutating func copy(_ source: URL, besideNoteAt notePath: String) throws -> (link: String, path: String) {
        let folder = notePath.split(separator: "/").dropLast().map(String.init) + ["Attachments"]
        let key = folder.joined(separator: "/") + "\u{0}" + source.path
        let path: String
        if let existing = copied[key] {
            path = existing
        } else {
            let name = NotesDatabase.fileName(source.deletingPathExtension().lastPathComponent)
            let ext = source.pathExtension
            var number = 1
            var candidate: String
            repeat {
                let base = number == 1 ? name : "\(name) \(number)"
                candidate = (folder + [ext.isEmpty ? base : "\(base).\(ext)"]).joined(separator: "/")
                number += 1
            } while !used.insert(candidate.lowercased()).inserted
            let destination = directory.appendingPathComponent(candidate)
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: source, to: destination)
            copied[key] = candidate
            path = candidate
        }
        return (NotesDatabase.linkTarget(NotesDatabase.relativePath(from: notePath, to: path)), path)
    }
}
