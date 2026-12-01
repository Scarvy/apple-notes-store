# AppleNotesStore

Read Apple Notes' database on macOS: list notes, print one as Markdown, or export them all. A Swift
library and an `apple-notes` command. It reads a snapshot of `NoteStore.sqlite` and never changes your
notes.

## Command

```sh
swift build -c release
.build/release/apple-notes list                    # ID, modified date, folder, title
.build/release/apple-notes list --folder Books --json
.build/release/apple-notes show p123               # one note as Markdown (full ID or its last part)
.build/release/apple-notes export ~/Desktop/Notes  # one .md file per note, one folder per Notes folder
```

Every command takes `--json` and `--notes-folder <path>` (to read a copy of Notes' data folder).
`list` and `export` take `--include-deleted` for Recently Deleted. `export` writes only into a new or
empty folder, sets each file's modification date to the note's, and skips notes locked with a
password; it exits with 1 if any other note couldn't be read.

The app running the command (usually your terminal) needs Full Disk Access: System Settings →
Privacy & Security → Full Disk Access. macOS doesn't prompt for it.

## Library

```swift
.package(url: "https://github.com/Scarvy/apple-notes-store", from: "0.1.0")
```

```swift
import AppleNotesStore

let database = try NotesDatabase()           // a snapshot, taken now
for note in try database.notes() {           // NoteSummary: id, title, account, folder, dates, isLocked
    let markdown = try database.markdown(forNoteID: note.id)
}
```

IDs are Notes scripting IDs (`x-coredata://<store>/ICNote/p123`), the same ones AppleScript and Shortcuts
report. Markdown keeps headings, lists, checklists, code blocks, links, inline styles and attachments
(linked to their files in Notes' folder); colors, underline, superscript and alignment become inline HTML.

## How it works

Notes stores each note as gzipped protobuf in `ZICNOTEDATA`, and its title, folder and dates in
`ZICCLOUDSYNCINGOBJECT`, whose numbered column names change between macOS versions; the reader picks
whichever ones exist. `NotesDatabase` copies the database and its `-wal`/`-shm` files to a temporary
folder, so Notes can keep writing, and deletes the copy when released. `Notestore.pb.swift` is generated
from `Notestore.proto`; don't edit it.

Tested with Notes on macOS 26 and 27. Ported from ReadwiseExportAppleNotes, whose converter follows
[Obsidian Importer's Apple Notes converter](https://github.com/obsidianmd/obsidian-importer); the protobuf
schema comes from [apple_cloud_notes_parser](https://github.com/threeplanetssoftware/apple_cloud_notes_parser).

## Development

```sh
swift test
swiftlint lint --strict   # SwiftLint 0.65
```
