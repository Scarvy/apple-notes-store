# AppleNotesStore

Read Apple Notes' database on macOS: list notes, print one as Markdown, or export them all. A menu bar
app (Notes Export), an `apple-notes` command and the Swift library both use. It reads a snapshot of
`NoteStore.sqlite` and never changes your notes.

## Notes Export (menu bar app)

```sh
sh scripts/build-app.sh          # makes dist/Notes Export.app
open "dist/Notes Export.app"
```

- **Search** notes by title or folder and click one to copy it as Markdown.
- **Folders to export**: tick the Notes folders to include. New folders are included until you untick them.
- **Export**: choose a destination once; each export writes a new `Notes <date>` folder there, with
  attachments.

The app needs Full Disk Access (it shows a button to the setting). The build script signs with your
Developer ID or Apple Development identity when there is one, so the permission survives rebuilds.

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
empty folder, copies attachments, sets each file's modification date to the note's, and skips notes
locked with a password; it exits with 1 if any other note couldn't be read.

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
report.

## What converts

| In Notes | In Markdown |
| -- | -- |
| Title, headings, lists, checklists, quotes, code blocks | `#`, `-`, `1.`, `- [x]`, `>`, fenced code |
| Bold, italic, strikethrough, web links | `**`, `*`, `~~`, `[text](url)` |
| Highlights, underline, color, superscript, alignment | inline HTML (`<mark>`, `<u>`, `<span style>`…) |
| Tables | Markdown tables (first row as the header) |
| Hashtags and mentions | their text |
| Links to other notes | `applenotes:note/…` links; in an export, relative links to the exported file |
| Link cards | `[**title**](url)` |
| Photos, PDFs, documents, audio | the file: an image embed or a link |
| Drawings | the image Notes keeps of them |
| Scans | each page's image, or the PDF Notes makes once a scan is edited |

`show` links to attachments where Notes keeps them; `export` copies them into an `Attachments` folder
beside each note. Locked notes can't be read. Drawings that were never downloaded from iCloud, and other
missing files, show as **(attachment unavailable)**.

## How it works

Notes stores each note as gzipped protobuf in `ZICNOTEDATA`, and its title, folder and dates in
`ZICCLOUDSYNCINGOBJECT`, whose numbered column names change between macOS versions; the reader picks
whichever ones exist. `NotesDatabase` copies the database and its `-wal`/`-shm` files to a temporary
folder, so Notes can keep writing, and deletes the copy when released. `Notestore.pb.swift` is generated
from `proto/Notestore.proto` by `sh scripts/generate-proto.sh`; don't edit it. The schema is a copy of
apple_cloud_notes_parser's, pinned to the commit in its header; `sh scripts/generate-proto.sh --update` pulls
upstream's latest (or `--update <commit>`), and the diff shows what changed.

Tested with Notes on macOS 26 and 27. Ported from ReadwiseExportAppleNotes, whose converter follows
[Obsidian Importer's Apple Notes converter](https://github.com/obsidianmd/obsidian-importer); the protobuf
schema comes from [apple_cloud_notes_parser](https://github.com/threeplanetssoftware/apple_cloud_notes_parser).

## Development

```sh
swift test
swiftlint lint --strict   # SwiftLint 0.65
```

## License

MIT. See LICENSE, and THIRD_PARTY_NOTICES.md for the projects this ports from.
