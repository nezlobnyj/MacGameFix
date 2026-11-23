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
        GameSelectionSheet(
            title: "Exclude Games from Game Mode",
            subtitle: "All recognized CrossOver games are included by default. Check only the games you want MacGameFix to exclude.",
            rows: filtered,
            rowTitle: \.name,
            rowDetail: { $0.executable ?? $0.folder },
            isChecked: { excluded.contains($0.id) },
            setChecked: { game, on in
                if on { excluded.insert(game.id) } else { excluded.remove(game.id) }
            },
            search: $search,
            emptyMessage: choices.isEmpty ? "No CrossOver games found. Scan your library first." : "No games match.",
            notes: [
                "Checked = excluded. Changes apply on the next game launch. This only removes MacGameFix’s eligibility setup; it does not force Game Mode off or change system policy. Other launchers may still enable it.",
                "CrossOver shares loader links by executable name. Excluding a game also excludes matching executable names in other bottles."
            ],
            error: error,
            disabled: !loaded || saving,
            saving: saving,
            frameSize: CGSize(width: 680, height: 560),
            onCancel: { dismiss() },
            onSave: { save() },
            footerLeading: {
                Button("Include All") { excluded.removeAll() }.disabled(!loaded || saving || excluded.isEmpty)
                Text("\(excluded.count) excluded").font(.caption).foregroundStyle(.secondary)
            }
        )
        .interactiveDismissDisabled(saving)
        .onAppear {
            do {
                original = try GameMode.exclusionData()
                let saved = try GameMode.excludedGames(in: original)
                excluded = Set(saved.map(\.id))
                var byID = Dictionary(saved.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                let crossOverLibraries = Set(Libraries.bottleLibraries().map { $0.canonicalPath })
                for entry in games where entry.profile.bottle != nil || !entry.steamBottles.isEmpty || !entry.profile.isSteam
                    || crossOverLibraries.contains(entry.folder.deletingLastPathComponent().canonicalPath) {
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
