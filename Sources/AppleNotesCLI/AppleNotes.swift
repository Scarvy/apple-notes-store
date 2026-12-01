import AppleNotesStore
import ArgumentParser
import Foundation

@main
struct AppleNotes: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "apple-notes",
        abstract: "Read Apple Notes' database: list notes, print one as Markdown, or export them all.",
        discussion: """
            Reads a snapshot of Notes' database and never changes your notes. The app running this command \
            (usually your terminal) needs Full Disk Access.
            """,
        subcommands: [List.self, Show.self, Export.self])
}

struct Options: ParsableArguments {
    @Flag(help: "Print JSON.")
    var json = false

    @Option(name: .customLong("notes-folder"), help: "Notes' data folder, if not the usual one.")
    var notesFolder: String?

    func open() throws -> NotesDatabase {
        try NotesDatabase(folder: notesFolder.map { URL(fileURLWithPath: $0) } ?? NotesDatabase.defaultFolder)
    }

    func printJSON(_ value: some Encodable) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        print(String(bytes: try encoder.encode(value), encoding: .utf8) ?? "")
    }
}

/// `show --json` output.
struct ShownNote: Encodable {
    let note: NoteSummary
    let markdown: String
}

extension AppleNotes {
    struct List: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "List notes with their folder and ID.")

        @OptionGroup var options: Options

        @Option(help: "Only notes in this folder (and the folders inside it).")
        var folder: String?

        @Flag(help: "Include notes in Recently Deleted.")
        var includeDeleted = false

        func run() throws {
            var notes = try options.open().notes(includingDeleted: includeDeleted)
            if let folder {
                notes = notes.filter { $0.folder == folder || $0.folder.hasPrefix(folder + "/") }
            }
            if options.json { return try options.printJSON(notes) }
            let date = Date.FormatStyle(date: .numeric, time: .omitted)
            for note in notes {
                let modified = note.modified?.formatted(date) ?? "-"
                let lock = note.isLocked ? " (locked)" : ""
                print("\(note.id)\t\(modified)\t\(note.folder)\t\(note.title)\(lock)")
            }
        }
    }

    struct Show: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Print one note as Markdown.")

        @OptionGroup var options: Options

        @Argument(help: "The note's ID from `list`, or just its last part, such as p123.")
        var id: String

        func run() throws {
            let database = try options.open()
            let markdown = try database.markdown(forNoteID: id)
            guard options.json else { return print(markdown) }
            try options.printJSON(ShownNote(note: try database.summary(forNoteID: id), markdown: markdown))
        }
    }

    struct Export: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Write every note as a Markdown file, one folder per Notes folder.")

        @OptionGroup var options: Options

        @Argument(help: "A new or empty folder to write into.")
        var directory: String

        @Flag(help: "Include notes in Recently Deleted.")
        var includeDeleted = false

        func run() throws {
            let url = URL(fileURLWithPath: directory)
            let export = try options.open().export(to: url, includingDeleted: includeDeleted)
            if options.json {
                try options.printJSON(export)
            } else {
                print("Exported \(export.files.count) notes to \(url.path).")
                for skipped in export.skipped {
                    FileHandle.standardError.write(Data("Skipped “\(skipped.note.title)”: \(skipped.reason)\n".utf8))
                }
            }
            // Locked notes are expected to be skipped; any other skip is a failure.
            if export.skipped.contains(where: { !$0.note.isLocked }) { throw ExitCode(1) }
        }
    }
}
