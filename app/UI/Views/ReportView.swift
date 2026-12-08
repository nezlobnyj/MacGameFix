// Report tab and per-game report sheet.
//
// Part of MacGameFix -- https://github.com/MathiasKowoll/MacGameFix
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

struct ReportView: View {
    @ObservedObject var model: Model
    var onSelect: ((ProbeGame) -> Void)? = nil
    @State private var search = ""
    @State private var page = 0
    @State private var selection: ProbeGame.ID?
    @State private var reporting: ProbeGame?
    @AppStorage("reportPerPage") private var perPage = 15

    private var filtered: [ProbeGame] {
        guard !search.isEmpty else { return model.probeGames }
        return model.probeGames.filter { $0.name.localizedCaseInsensitiveContains(search) || $0.appid == search }
    }
    private var pages: Int { max(1, (filtered.count + perPage - 1) / perPage) }
    private var shown: [ProbeGame] { Array(filtered.dropFirst(min(page, pages - 1) * perPage).prefix(perPage)) }

    private func openSelected(_ game: ProbeGame) {
        if let onSelect { onSelect(game) } else { reporting = game }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Report a Game Issue").font(.headline)
                Text("Select a game and click Continue. MacGameFix inspects its folder read-only and builds a GitHub issue report naming that game alone.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 14)
            Divider()

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    TextField("Search", text: $search).textFieldStyle(.roundedBorder).frame(maxWidth: 240)
                    Spacer()
                    MGFGlassGroup(spacing: 8) {
                        Button("Rescan") { model.scanProbe() }
                            .mgfGlassButton()
                        Button("Continue…") {
                            if let id = selection, let game = model.probeGames.first(where: { $0.id == id }) {
                                openSelected(game)
                            }
                        }
                        .mgfGlassButton(prominent: true)
                        .disabled(selection == nil)
                    }
                }
                Table(shown, selection: $selection) {
                    TableColumn("Game") { game in
                        GameNameCell(game: game.profile).padding(.vertical, 2)
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) { openSelected(game) }
                    }
                    TableColumn("Runs in") { game in
                        Text(game.places.isEmpty ? "—" : game.places.joined(separator: ", ")).foregroundStyle(.secondary)
                    }
                    TableColumn("MacGameFix") { game in
                        Text(model.probeFixes[game.id] == nil ? "—" : "Has a fix").foregroundStyle(.secondary)
                    }
                }
                PaginatedListFooter(
                    totalCount: model.probeGames.count,
                    filteredCount: filtered.count,
                    emptyLabel: "No games found. Check Steam libraries and CrossOver’s Programs folder.",
                    noMatchLabel: "No game matches.",
                    page: $page,
                    perPage: $perPage,
                    pages: pages
                )
            }
            .padding(.bottom, 8)
        }
        .sheet(item: $reporting, onDismiss: { selection = nil }) { game in ReportSheet(game: game, model: model) }
        .onChange(of: search) { _, _ in page = 0 }
        .onChange(of: perPage) { _, _ in page = 0 }
        .onAppear { if model.probeGames.isEmpty { model.scanProbe() } }
    }
}

struct ReportSheet: View {
    let game: ProbeGame
    @ObservedObject var model: Model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.windowSize) private var windowSize
    @State private var symptom = ProbeSymptom.start
    @State private var findings: ProbeFindings?

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    Picker("What goes wrong", selection: $symptom) {
                        ForEach(ProbeSymptom.allCases) { Text($0.rawValue).tag($0) }
                    }
                } header: {
                    HStack(alignment: .center, spacing: 14) {
                        PadCover(appid: game.appid, height: 64, iconURL: game.profile.iconURL)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(game.name).font(.title3)
                            Text((game.isSteam ? "Steam app \(game.appid). " : "Local game. ")
                                 + (game.places.isEmpty ? "No prefix or bottle found beside its library."
                                    : "Runs in: " + game.places.joined(separator: ", ") + "."))
                                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            Text(model.probeFixes[game.id].map { "MacGameFix has a fix for it in Games: \($0)." }
                                 ?? "MacGameFix has no fix for it yet.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.bottom, 4)
                }
                Section {
                    if let findings {
                        ForEach(Array(findings.summary.enumerated()), id: \.offset) { _, row in
                            LabeledContent(row.0) { Text(row.1).multilineTextAlignment(.trailing) }
                        }
                    } else {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Looking through the game's folder…").foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("1. What MacGameFix found in the game")
                } footer: {
                    Text("Read from the game's folder alone; nothing in it was changed.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("2. Before you make the report") {
                    ForEach(Array(symptom.steps.enumerated()), id: \.offset) { n, step in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("\(n + 1).").monospacedDigit().foregroundStyle(.secondary)
                            Text(step).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if symptom == .controller {
                        if model.padAvailable {
                            Toggle("Diagnose this game", isOn: Binding(
                                get: { model.pad.games[game.appid]?.diagnose == true },
                                set: { model.setPadDiagnose(game.profile, $0) }))
                                .help("The Wine modules log what this game writes to the pad, from its next start. "
                                      + "Turn it off again afterwards.")
                        } else {
                            Text("The DualSense controllers module is not installed in any CrossOver yet: enable it in Runners & Patches first.")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Section {
                    HStack {
                        Text("Saves the report and opens a new issue on GitHub. Attach the report there, with any "
                             + "screenshot, and say what happens in your own words.")
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("Save the Report and Open an Issue…") {
                            if let findings { model.probeReport(game, symptom: symptom, findings: findings) }
                        }
                        .mgfGlassButton(prominent: true)
                        .disabled(findings == nil)
                    }
                } header: {
                    Text("3. The report")
                } footer: {
                    Text("The report names this game alone, writes your home folder as ~ and leaves your Mac's name out. "
                         + "It adds the game's own log when the game writes one.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .mgfGlassButton(prominent: true)
            }
            .padding(16)
        }
        .padSheetSize(in: windowSize)
        .task {
            let game = game
            findings = await Task.detached { Probe.look(game) }.value
        }
    }
}
