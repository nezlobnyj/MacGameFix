// Persistent fan opt-ins, using the shared game library and a native file panel.
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import UniformTypeIdentifiers

struct FansGamesSheet: View {
    let games: [LibraryEntry]
    let helperReady: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var selected = Set<String>()
    @State private var added = Set<String>()
    @State private var original = ""
    @State private var loaded = false
    @State private var search = ""
    @State private var error = ""
    @State private var importing = false

    private struct Choice: Identifiable {
        let id: String
        let name: String
    }

    private var choices: [Choice] {
        var names: [String: String] = [:]
        for game in games {
            guard let exe = game.profile.executable, exe.pathExtension.lowercased() == "exe" else { continue }
            let path = exe.resolvingSymlinksInPath().standardizedFileURL.path
            if names[path] == nil { names[path] = game.profile.name }
        }
        for path in selected.union(added) where names[path] == nil {
            names[path] = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        }
        return names.map { Choice(id: $0.key, name: $0.value) }
            .sorted { ($0.name, $0.id) < ($1.name, $1.id) }
    }

    private var filtered: [Choice] {
        choices.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search)
            || $0.id.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Select Games for Fan Override").font(.headline)
            if !helperReady {
                Text("Enable or update Fans in Improvements to apply these choices.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            TextField("Search games", text: $search).textFieldStyle(.roundedBorder)
            List {
                ForEach(filtered) { game in
                    Toggle(isOn: Binding(get: { selected.contains(game.id) }, set: { on in
                        if on { selected.insert(game.id) } else { selected.remove(game.id) }
                    })) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(game.name)
                            Text(game.id).font(.caption).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle).help(game.id)
                        }
                    }
                    .toggleStyle(.checkbox)
                    .padding(.vertical, 3)
                }
            }
            .listStyle(.inset)
            .overlay {
                if filtered.isEmpty {
                    Text(choices.isEmpty ? "No game executables identified. Add an executable below." : "No games match.")
                        .foregroundStyle(.secondary).allowsHitTesting(false)
                }
            }
            if !error.isEmpty {
                Text(error).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Add Executable…") { importing = true }.disabled(!loaded)
                Text("\(selected.count) selected").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    do {
                        try Fans.saveSelection(selected, replacing: original)
                        dismiss()
                    } catch { self.error = error.localizedDescription }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!loaded)
            }
        }
        .padding(20)
        .frame(width: 660, height: 520)
        .onAppear {
            do {
                original = try Fans.selectionText()
                selected = Fans.executablePaths(in: original)
                // Keep manually selected rows visible after they are unchecked.
                added = selected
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
                    let exe = file.resolvingSymlinksInPath().standardizedFileURL
                    guard exe.pathExtension.lowercased() == "exe" else {
                        error = "Choose the actual Windows game executable (.exe)."; continue
                    }
                    added.insert(exe.path); selected.insert(exe.path)
                }
            case .failure(let failure): error = failure.localizedDescription
            }
        }
    }
}
