// Persistent fan opt-ins, using the shared game library and a native file panel.
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UniformTypeIdentifiers

struct FansGamesSheet: View {
    let games: [LibraryEntry]
    let helperReady: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var choices: [Choice] = []
    @State private var selected = Set<String>()
    @State private var added = Set<String>()
    @State private var original = ""
    @State private var loaded = false
    @State private var saving = false
    @State private var search = ""
    @State private var error = ""
    @State private var importing = false

    private struct Choice: Identifiable {
        let id: String
        let name: String
    }

    private var filtered: [Choice] {
        choices.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search)
            || $0.id.localizedCaseInsensitiveContains(search) }
    }

    private func rebuildChoices() {
        var names: [String: String] = [:]
        for game in games {
            guard let exe = game.profile.executable, exe.pathExtension.lowercased() == "exe" else { continue }
            let path = exe.canonicalPath
            if names[path] == nil { names[path] = game.profile.name }
        }
        for path in selected.union(added) where names[path] == nil {
            names[path] = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        }
        choices = names.map { Choice(id: $0.key, name: $0.value) }
            .sorted { ($0.name, $0.id) < ($1.name, $1.id) }
    }

    var body: some View {
        GameSelectionSheet(
            title: "Select Games for Fan Override",
            subtitle: helperReady ? nil : "Enable or update Fans in Improvements to apply these choices.",
            rows: filtered,
            rowTitle: \.name,
            rowDetail: \.id,
            isChecked: { selected.contains($0.id) },
            setChecked: { row, on in
                if on { selected.insert(row.id) } else { selected.remove(row.id) }
            },
            search: $search,
            emptyMessage: choices.isEmpty ? "No game executables identified. Add an executable below." : "No games match.",
            notes: [],
            error: error,
            disabled: !loaded || saving,
            saving: saving,
            frameSize: CGSize(width: 660, height: 520),
            onCancel: { dismiss() },
            onSave: { save() },
            footerLeading: {
                Button("Add Executable…") { importing = true }.disabled(!loaded || saving)
                Text("\(selected.count) selected").font(.caption).foregroundStyle(.secondary)
            }
        )
        .interactiveDismissDisabled(saving)
        .onAppear {
            do {
                original = try Fans.selectionText()
                selected = Fans.executablePaths(in: original)
                added = selected
                rebuildChoices()
                loaded = true
            } catch { self.error = error.localizedDescription }
        }
        .fileImporter(isPresented: $importing,
                      allowedContentTypes: [UTType(filenameExtension: "exe") ?? .data],
                      allowsMultipleSelection: true) { result in
            switch result {
            case .success(let files):
                for file in files {
                    let access = file.startAccessingSecurityScopedResource()
                    defer { if access { file.stopAccessingSecurityScopedResource() } }
                    let exe = file.canonicalURL
                    guard exe.pathExtension.lowercased() == "exe" else {
                        error = "Choose the actual Windows game executable (.exe)."; continue
                    }
                    added.insert(exe.path); selected.insert(exe.path)
                }
                rebuildChoices()
            case .failure(let failure): error = failure.localizedDescription
            }
        }
    }

    private func save() {
        let selection = selected, snapshot = original
        saving = true
        Task {
            do {
                try await Task.detached(priority: .utility) {
                    try Fans.saveSelection(selection, replacing: snapshot)
                }.value
                dismiss()
            } catch {
                self.error = error.localizedDescription
                saving = false
            }
        }
    }
}
