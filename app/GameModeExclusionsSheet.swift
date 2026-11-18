// Per-installation opt-outs from MacGameFix's automatic Game Mode eligibility.
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

struct GameModeExclusionsSheet: View {
    let games: [LibraryEntry]
    @Environment(\.dismiss) private var dismiss
    @State private var choices: [GameMode.ExcludedGame] = []
    @State private var excluded = Set<String>()
    @State private var original = Data()
    @State private var search = ""
    @State private var error = ""
    @State private var loaded = false
    @State private var saving = false

    private var filtered: [GameMode.ExcludedGame] {
        choices.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search)
            || $0.folder.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Exclude Games from Game Mode").font(.headline)
            Text("All recognized CrossOver games are included by default. Check only the games you want MacGameFix to exclude.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField("Search games", text: $search).textFieldStyle(.roundedBorder)
            List {
                ForEach(filtered) { game in
                    Toggle(isOn: Binding(get: { excluded.contains(game.id) }, set: { on in
                        if on { excluded.insert(game.id) } else { excluded.remove(game.id) }
                    })) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(game.name)
                            Text(game.executable ?? game.folder).font(.caption).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle).help(game.executable ?? game.folder)
                        }
                    }
                    .toggleStyle(.checkbox)
                    .padding(.vertical, 3)
                }
            }
            .listStyle(.inset)
            .disabled(!loaded || saving)
            .overlay {
                if filtered.isEmpty {
                    Text(choices.isEmpty ? "No CrossOver games found. Scan your library first." : "No games match.")
                        .foregroundStyle(.secondary).allowsHitTesting(false)
                }
            }
            Text("Checked = excluded. Changes apply on the next game launch. This only removes MacGameFix’s eligibility setup; it does not force Game Mode off or change system policy. Other launchers may still enable it.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text("CrossOver shares loader links by executable name. Excluding a game also excludes matching executable names in other bottles.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !error.isEmpty {
                Text(error).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Include All") { excluded.removeAll() }.disabled(!loaded || saving || excluded.isEmpty)
                Text("\(excluded.count) excluded").font(.caption).foregroundStyle(.secondary)
                Spacer()
                if saving { ProgressView().controlSize(.small) }
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(saving)
                Button("Save") { save() }.keyboardShortcut(.defaultAction).disabled(!loaded || saving)
            }
        }
        .padding(20)
        .frame(width: 680, height: 560)
        .interactiveDismissDisabled(saving)
        .onAppear {
            do {
                original = try GameMode.exclusionData()
                let saved = try GameMode.excludedGames(in: original)
                excluded = Set(saved.map(\.id))
                var byID = Dictionary(saved.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                let crossOverLibraries = Set(Libraries.bottleLibraries().map {
                    $0.resolvingSymlinksInPath().standardizedFileURL.path
                })
                for entry in games where entry.profile.bottle != nil || !entry.steamBottles.isEmpty || !entry.profile.isSteam
                    || crossOverLibraries.contains(entry.folder.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path) {
                    let game = GameMode.ExcludedGame(entry)
                    byID[game.id] = game
                }
                choices = byID.values.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
                loaded = true
            } catch { self.error = error.localizedDescription }
        }
    }

    private func save() {
        let selection = choices.filter { excluded.contains($0.id) }, snapshot = original
        saving = true
        Task {
            do {
                try await Task.detached(priority: .utility) {
                    try GameMode.saveExclusions(selection, replacing: snapshot)
                    if AutoSettings.load().gameMode { GameMode.keep() }
                }.value
                dismiss()
            } catch {
                self.error = error.localizedDescription
                saving = false
            }
        }
    }
}
