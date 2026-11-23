// Games tab and its table cells / supported patches sheet.
//
// Part of MacGameFix -- https://github.com/MathiasKowoll/MacGameFix
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import SwiftUI

struct GamesView: View {
    @ObservedObject var model: Model
    @State private var search = ""
    @State private var filter = "All"
    @State private var selection = Set<String>()
    @State private var supported = false
    @State private var instructionsFor: Game?

    private func hit(_ entry: LibraryEntry) -> Hit? { entry.hitID.flatMap { model.hitsByID[$0] } }
    private var rows: [LibraryEntry] {
        model.libraryEntries.filter { entry in
            let patch = hit(entry)
            if model.onlyReview && patch.map({ model.keptLine($0)?.needsUser == true }) != true { return false }
            if filter == "Patch available" && patch == nil { return false }
            if filter == "Needs attention" && patch.map({ [.outdated, .half, .broken, .blocked, .noRecipe, .noCarrier].contains($0.state) }) != true { return false }
            return search.isEmpty || entry.profile.name.localizedCaseInsensitiveContains(search)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                TextField("Search games", text: $search).textFieldStyle(.roundedBorder).frame(maxWidth: 260)
                Picker("Show", selection: $filter) {
                    ForEach(["All", "Patch available", "Needs attention"], id: \.self) { Text($0) }
                }.labelsHidden().fixedSize()
                if !model.toReview.isEmpty {
                    Toggle("Only marked games to review", isOn: $model.onlyReview).font(.caption)
                }
                Spacer()
                if model.busy {
                    if let progress = model.progress {
                        ProgressView(value: progress).frame(width: 160).accessibilityLabel("Patch progress")
                    } else {
                        ProgressView().controlSize(.small).accessibilityLabel("Working")
                    }
                }
                Button("Scan") { model.scan() }.disabled(model.busy)
                Button("Add Folder…") { model.addFolder() }.disabled(model.busy)
            }
            Table(rows, selection: $selection) {
                TableColumn("") { entry in
                    HStack {
                        Spacer(minLength: 0)
                        if entry.profile.launchScript != nil || entry.steamBottles.isEmpty {
                            Button { model.launch(entry) } label: { Image(systemName: "play.circle") }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Launch \(entry.profile.name)")
                                .help("Launch \(entry.profile.name)")
                                .disabled(model.busy)
                        } else {
                            Menu {
                                if entry.nativeSteam { Button("Mac Steam") { model.launch(entry) } }
                                ForEach(entry.steamBottles, id: \.path) { bottle in
                                    Button("\(bottle.lastPathComponent) — \(bottle.deletingLastPathComponent().path)") { model.launch(entry, bottle: bottle) }
                                }
                            } label: { Image(systemName: "play.fill") }
                            .menuStyle(.borderlessButton).menuIndicator(.hidden)
                            .accessibilityLabel("Launch \(entry.profile.name)")
                            .help("Choose where to launch \(entry.profile.name)")
                            .disabled(model.busy)
                        }
                        Spacer(minLength: 0)
                    }
                }.width(36)
                TableColumn("Game") { entry in
                    VStack(alignment: .leading, spacing: 3) {
                        GameNameCell(game: entry.profile)
                        if let patch = hit(entry), patch.game.testing != nil || patch.game.supportStatus == "WIP" {
                            Text(patch.game.supportStatus == "WIP" ? "WIP" : "Testing").font(.caption).foregroundStyle(.orange)
                        }
                    }.padding(.vertical, 4).help(entry.folder.path)
                }.width(min: 140, ideal: 200)
                TableColumn("Source") { entry in
                    Text(entry.profile.isSteam ? "Steam" : "Local").foregroundStyle(.secondary)
                }.width(65)
                TableColumn("Patch") { entry in
                    if let patch = hit(entry) { GameStatusCell(hit: patch, model: model) }
                    else { Text("Not available").foregroundStyle(.secondary) }
                }.width(min: 110, ideal: 145)
                TableColumn("Requires") { entry in
                    if let patch = hit(entry) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(patch.game.requirementNote ?? "—").font(.caption).foregroundStyle(.secondary)
                            if patch.game.instructions != nil {
                                Button("Instructions…") { instructionsFor = patch.game }.buttonStyle(.link).font(.caption)
                            }
                            ForEach(model.missingImprovements(patch.game)) { part in
                                Button("Install \(part.title)…") { model.setAllEngine(part, true) }
                                    .font(.caption).disabled(model.busy)
                            }
                        }.help(patch.game.why)
                    }
                }.width(min: 100, ideal: 140)
                TableColumn("Keep applied") { entry in
                    if let patch = hit(entry) {
                        Toggle("Keep applied", isOn: Binding(get: { model.isKept(patch) }, set: { model.setKept(patch, $0) }))
                            .labelsHidden().toggleStyle(.checkbox)
                            .disabled(model.busy || (!patch.keepable && !model.isKept(patch)))
                            .help(patch.game.byHand.map { "Installed from here only. " + $0 }
                                  ?? "Maintain this patch in the background after game updates and accepted patch-catalog updates.")
                    }
                }.width(82)
                TableColumn("Actions") { entry in
                    if let patch = hit(entry) { PatchActionsCell(hit: patch, model: model) }
                }.width(min: 95, ideal: 120)
                TableColumn("Goes into") { entry in
                    if let patch = hit(entry) { GamePrefixCell(hit: patch, model: model) }
                }.width(min: 95, ideal: 125)
            }
            .frame(minHeight: 280)
            .onChange(of: selection) { _, selected in
                let hitIDs = Set(model.libraryEntries.filter { selected.contains($0.id) }.compactMap(\.hitID))
                for i in model.hits.indices { model.hits[i].selected = hitIDs.contains(model.hits[i].id) && model.hits[i].selectable }
            }
            HStack {
                Button("Supported Patches…") { supported = true }
                Text("Quit a game before installing or removing its patch.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                if model.selected.count == 1, model.selected.first?.game.exe.lowercased() == "forzahorizon6.exe" {
                    Menu("Diagnostics") {
                        Button("Enable HUD and counters") { model.setFH6Diagnostics(true) }
                        Button("Disable HUD and counters") { model.setFH6Diagnostics(false) }
                    }.disabled(model.busy)
                }
                Button("It Works…") { model.fixReport(.works) }.disabled(model.busy || model.fixReportHit(.works) == nil)
                Button("Works Without the Fix…") { model.fixReport(.without) }.disabled(model.busy || model.fixReportHit(.without) == nil)
            }
            if !model.programsFolderExists {
                Text("CrossOver’s configured Programs folder is unavailable. Check System Integration in CrossOver preferences.")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
        .sheet(isPresented: $supported) { SupportedPatchesSheet(games: model.games) }
        .sheet(item: $instructionsFor) { InstructionsSheet(game: $0) }
    }
}

struct PatchActionsCell: View {
    let hit: Hit
    @ObservedObject var model: Model
    private var title: String {
        switch hit.state {
        case .installed: return "Reinstall"
        case .outdated: return "Update"
        case .half, .broken: return "Repair"
        default: return "Install"
        }
    }
    var body: some View {
        HStack(spacing: 2) {
            Button(title) { model.patchAction(hit, install: true, reinstall: true) }
                .disabled(model.busy || hit.blocker != nil)
            Menu {
                Button("Install once") { model.patchAction(hit, install: true, reinstall: true) }.disabled(hit.blocker != nil)
                Button("Install & Keep Applied") { model.patchAction(hit, install: true, reinstall: true, keep: true) }.disabled(hit.blocker != nil || !hit.keepable)
                Button("Remove and stop keeping applied") { model.patchAction(hit, install: false) }
                    .disabled(!hit.selectable || hit.state == .absent)
            } label: { Image(systemName: "ellipsis").help("More patch actions") }
            .menuIndicator(.hidden).menuStyle(.borderlessButton).fixedSize().disabled(model.busy)
        }
    }
}

struct SupportedPatchesSheet: View {
    let games: [Game]
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var instructionsFor: Game?
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Supported Patches").font(.title2.bold())
            TextField("Search patches", text: $search).textFieldStyle(.roundedBorder)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    ForEach(games.filter { search.isEmpty || ($0.name + " " + $0.why).localizedCaseInsensitiveContains(search) }) { game in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(game.name).font(.headline)
                            Text(game.symptom).foregroundStyle(.secondary)
                            Text(game.why)
                            Text("Requires: " + (game.requirementNote ?? "No additional requirements listed.")).font(.caption)
                            if !game.aboutTesting.isEmpty { Text(game.aboutTesting.trimmingCharacters(in: .whitespacesAndNewlines)).font(.caption).foregroundStyle(.secondary) }
                            if game.instructions != nil { Button("Special instructions…") { instructionsFor = game } }
                        }
                        Divider()
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) }
        }.padding(20).frame(width: 720, height: 560)
        .sheet(item: $instructionsFor) { InstructionsSheet(game: $0) }
    }
}

struct GameStatusCell: View {
    let hit: Hit
    @ObservedObject var model: Model

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(hit.state.label).foregroundStyle(hit.state.color)
            if let o = hit.outcome {
                Text(o).font(.caption).foregroundStyle(.orange).lineLimit(2).help(o)
            }
            if let b = hit.blocker {
                Text(b).font(.caption).foregroundStyle(hit.state == .noRecipe ? Color.secondary : Color.red).lineLimit(2).help(b)
            }
            if let line = model.keptLine(hit), line.word == "Failed" {
                let detail = "In the background: \(line.detail ?? "the fix did not take.")"
                Text(detail).font(.caption).foregroundStyle(.orange).lineLimit(2).help(detail)
                if let r = line.report, let url = URL(string: r) {
                    Button("Report on GitHub…") { NSWorkspace.shared.open(url) }.font(.caption).buttonStyle(.link)
                }
            }
        }
        .padding(.vertical, 3)
    }
}

struct GamePrefixCell: View {
    let hit: Hit
    @ObservedObject var model: Model

    private func name(_ p: Prefix) -> String {
        guard hit.prefixes.filter({ $0.label == p.label }).count > 1 else { return p.label }
        let root = p.path.deletingLastPathComponent()
        return p.label + " (" + root.deletingLastPathComponent().lastPathComponent + "/" + root.lastPathComponent + ")"
    }

    var body: some View {
        if hit.game.inApp {
            Text("Its app").font(.caption).foregroundStyle(.secondary)
                .help("Changes the game's executable and signs it again ad hoc; the original is kept in MacGameFix's app-backup folder.")
        } else if !hit.game.needsPrefix {
            Text(hit.game.inPrefix ? "Its prefix" : "Its folder").font(.caption).foregroundStyle(.secondary)
        } else if hit.prefixes.count <= 1 {
            Text(hit.chosen.first.map(name) ?? "—").font(.caption).foregroundStyle(.secondary).lineLimit(2)
                .help(hit.game.prefixWhat + " " + (hit.chosen.first.map(name) ?? "no prefix found") + ".")
        } else {
            Menu {
                ForEach(hit.prefixes) { p in
                    Toggle(name(p), isOn: Binding(get: { hit.chosen.contains(p) },
                                                  set: { on in model.choosePrefix(hit, p, on) }))
                }
            } label: {
                Text(hit.chosen.isEmpty ? "Choose…"
                     : hit.chosen.count == 1 ? name(hit.chosen[0]) : "\(hit.chosen.count) places")
                    .font(.caption)
            }
            .disabled(model.busy)
            .help(hit.game.prefixWhat + ": " + (hit.chosen.isEmpty ? "none chosen" : hit.chosen.map(name).joined(separator: ", ")) + ".")
        }
    }
}
