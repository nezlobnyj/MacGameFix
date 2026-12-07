// Per-game opt-outs from MacGameFix's background FPS/CPU throttling, with
// inherited Game Mode exclusions shown checked and locked for CrossOver-only games.
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

struct BackgroundLimitExclusionsSheet: View {
    let games: [LibraryEntry]
    @Environment(\.dismiss) private var dismiss
    @State private var choices: [Row] = []
    /// Independent Background-limit exclusions saved in `background-limit-exclusions.json`.
    @State private var excluded = Set<String>()
    @State private var original = Data()
    @State private var search = ""
    @State private var error = ""
    @State private var loaded = false
    @State private var saving = false

    private struct Row: Identifiable {
        let game: BackgroundLimit.ExcludedGame
        let gameModeState: BackgroundLimit.GameModeExclusionState
        var id: String { game.id }
        var isLocked: Bool { gameModeState == .lockedByGameMode }
        var note: String? {
            switch gameModeState {
            case .none: return nil
            case .lockedByGameMode: return "Excluded via Game Mode"
            case .crossOverExcludedByGameMode: return "CrossOver launch excluded by Game Mode"
            }
        }
    }

    private var filtered: [Row] {
        choices.filter { search.isEmpty || $0.game.name.localizedCaseInsensitiveContains(search)
            || $0.game.folder.localizedCaseInsensitiveContains(search) }
    }

    private var lockedCount: Int { choices.filter(\.isLocked).count }
    private var independentVisibleCount: Int { choices.filter { !$0.isLocked && excluded.contains($0.id) }.count }

    private var countSummary: String {
        switch (independentVisibleCount, lockedCount) {
        case (0, 0): return "0 excluded"
        case (let ind, 0): return "\(ind) excluded"
        case (0, let inh): return "\(inh) excluded via Game Mode"
        case (let ind, let inh): return "\(ind) excluded (+\(inh) via Game Mode)"
        }
    }

    var body: some View {
        GameSelectionSheet(
            title: "Exclude Games from Background Throttling",
            subtitle: "All eligible games are throttled when unfocused by default. Check games to keep running at full speed in the background.",
            rows: filtered,
            rowTitle: { $0.game.name },
            rowDetail: { $0.game.executable ?? $0.game.folder },
            rowNote: { $0.note },
            isChecked: { $0.isLocked || excluded.contains($0.id) },
            isRowDisabled: { $0.isLocked },
            setChecked: { row, on in
                guard !row.isLocked else { return }
                if on { excluded.insert(row.id) } else { excluded.remove(row.id) }
            },
            search: $search,
            emptyMessage: choices.isEmpty ? "No Windows games found. Scan your library first." : "No games match.",
            notes: [
                "Independent exclusions apply live within 2 seconds for already-attached games.",
                "Games excluded from Game Mode cannot load the CrossOver limiter; changes in Game Mode exclusions apply on the next CrossOver launch."
            ],
            error: error,
            disabled: !loaded || saving,
            saving: saving,
            frameSize: CGSize(width: 680, height: 560),
            onCancel: { dismiss() },
            onSave: { save() },
            footerLeading: {
                Button("Clear Background Exclusions") { excluded.removeAll() }
                    .disabled(!loaded || saving || excluded.isEmpty)
                Text(countSummary).font(.caption).foregroundStyle(.secondary)
            }
        )
        .interactiveDismissDisabled(saving)
        .onAppear {
            do {
                original = try BackgroundLimit.exclusionData()
                let saved = try BackgroundLimit.excludedGames(in: original)
                excluded = Set(saved.map(\.id))

                let gmExcluded = (try? GameMode.excludedGames(in: GameMode.exclusionData())) ?? []
                let gmExcludedIDs = Set(gmExcluded.map(\.id))
                let gmBlockedNames = GameMode.blockedExecutableNames(exclusions: gmExcluded)
                let notProton = BackgroundLimit.notProtonAvailable
                let crossOverLibraries = Set(Libraries.bottleLibraries().map { $0.canonicalPath })

                var byID: [String: (game: BackgroundLimit.ExcludedGame, crossOverOnly: Bool)] = [:]
                for game in saved {
                    byID[game.id] = (game, !notProton)
                }
                for entry in games where entry.profile.executable?.pathExtension.lowercased() == "exe" {
                    let game = BackgroundLimit.ExcludedGame(entry)
                    let crossOverOnly = BackgroundLimit.isCrossOverOnly(
                        entry: entry, crossOverLibraries: crossOverLibraries, notProton: notProton
                    )
                    byID[game.id] = (game, crossOverOnly)
                }

                choices = byID.values.map { item in
                    let state = BackgroundLimit.gameModeExclusionState(
                        gameID: item.game.id,
                        executable: item.game.executable,
                        crossOverOnly: item.crossOverOnly,
                        gameModeExcludedIDs: gmExcludedIDs,
                        gameModeBlockedNames: gmBlockedNames
                    )
                    return Row(game: item.game, gameModeState: state)
                }.sorted { ($0.game.name, $0.id) < ($1.game.name, $1.id) }
                loaded = true
            } catch { self.error = error.localizedDescription }
        }
    }

    private func save() {
        let selection = choices.map(\.game).filter { excluded.contains($0.id) }, snapshot = original
        saving = true
        Task {
            do {
                try await Task.detached(priority: .utility) {
                    try BackgroundLimit.saveExclusionsAndWriteConfig(selection, replacing: snapshot)
                }.value
                dismiss()
            } catch {
                self.error = error.localizedDescription
                saving = false
            }
        }
    }
}
