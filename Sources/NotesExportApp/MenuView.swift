import AppleNotesStore
import SwiftUI

@main
struct NotesExportApp: App {
    @StateObject private var model = ExportModel()

    var body: some Scene {
        MenuBarExtra("Notes Export", systemImage: "note.text") {
            MenuView()
                .environmentObject(model)
                .frame(width: 340)
                .onAppear { model.refresh() }
        }
        .menuBarExtraStyle(.window)
    }
}

/// The menu: search and copy a note, pick folders, export.
struct MenuView: View {
    @EnvironmentObject private var model: ExportModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.needsFullDiskAccess {
                FullDiskAccessView()
            } else {
                TextField("Search notes to copy as Markdown", text: $model.search)
                    .textFieldStyle(.roundedBorder)
                if model.search.isEmpty {
                    FoldersView()
                    Divider()
                    ExportView()
                } else {
                    SearchResultsView()
                }
            }
            StatusView()
            Divider()
            HStack {
                Text("\(model.notes.count) notes").foregroundStyle(.secondary)
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
                    .keyboardShortcut("q")
            }
            .font(.callout)
        }
        .padding(14)
    }
}

struct FullDiskAccessView: View {
    @EnvironmentObject private var model: ExportModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Full Disk Access needed", systemImage: "lock.fill").font(.headline)
            Text("Notes keeps its database in a protected folder. Turn on Full Disk Access for Notes Export, "
                 + "then reopen this menu.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Open Privacy Settings") { model.openFullDiskAccessSettings() }
                Button("Check Again") { model.refresh() }
            }
        }
    }
}

struct SearchResultsView: View {
    @EnvironmentObject private var model: ExportModel

    var body: some View {
        let results = model.searchResults
        if results.isEmpty {
            Text("No matching notes").foregroundStyle(.secondary).font(.callout)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(results.prefix(50), id: \.id) { note in
                        Button { model.copy(note) } label: {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(note.title.isEmpty ? "Untitled" : note.title).lineLimit(1)
                                Text(note.folder).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 4)
                            .padding(.horizontal, 6)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(note.isLocked)
                        .help(note.isLocked ? "Locked notes can't be copied" : "Copy as Markdown")
                    }
                }
            }
            .frame(maxHeight: 280)
        }
    }
}

struct FoldersView: View {
    @EnvironmentObject private var model: ExportModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Folders to export").font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(model.folders) { folder in
                        Toggle(isOn: Binding(
                            get: { !model.excludedFolders.contains(folder.id) },
                            set: { model.setIncluded(folder, $0) })
                        ) {
                            HStack {
                                Text(folder.name)
                                Spacer()
                                Text("\(folder.noteCount)").foregroundStyle(.secondary).monospacedDigit()
                            }
                        }
                        .padding(.leading, CGFloat(folder.depth) * 16)
                    }
                }
            }
            .frame(maxHeight: 220)
        }
    }
}

struct ExportView: View {
    @EnvironmentObject private var model: ExportModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Export to").foregroundStyle(.secondary)
                Text(model.destination?.lastPathComponent ?? "Not chosen")
                    .lineLimit(1).truncationMode(.middle)
                    .help(model.destination?.path ?? "")
                Spacer()
                Button("Choose…") { model.chooseDestination() }
            }
            Button {
                model.export()
            } label: {
                Text("Export \(model.selectedNoteCount) Notes").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.isWorking || model.selectedNoteCount == 0)
            Text("Markdown files with attachments, in a new folder each time.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct StatusView: View {
    @EnvironmentObject private var model: ExportModel

    var body: some View {
        switch model.status {
        case .idle:
            EmptyView()
        case .working(let message):
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(message)
            }
            .font(.callout)
        case .exported(let count, let skipped, let folder):
            HStack {
                Label(
                    "Exported \(count) notes" + (skipped > 0 ? " · \(skipped) skipped" : ""),
                    systemImage: "checkmark.circle.fill")
                Spacer()
                Button("Show in Finder") { model.showInFinder(folder) }
            }
            .font(.callout)
        case .copied(let title):
            Label("Copied “\(title)”", systemImage: "doc.on.clipboard").font(.callout)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.callout).foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
