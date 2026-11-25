// Improvements tab: Wine modules, Game Mode, AWDL, Fans, and Shaders.
//
// Part of MacGameFix -- https://github.com/MathiasKowoll/MacGameFix
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import SwiftUI

struct EngineView: View {
    @ObservedObject var model: Model
    @State private var choosingFanGames = false
    @State private var excludingGameModeGames = false

    var body: some View {
        Form {
            if !model.appManagementBlocked.isEmpty {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("macOS does not let MacGameFix change "
                              + ListFormatter.localizedString(byJoining: model.appManagementBlocked) + ".",
                              systemImage: "lock.shield")
                        Text("Turn MacGameFix on in System Settings › Privacy & Security › App Management, then check again. "
                             + "Releases signed with MacGameFix's Developer ID are expected to keep this permission across updates; the first update from a release made before the Developer ID, or a build not signed with it, may need it turned on again.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        HStack {
                            Spacer()
                            Button("Check Again") { Task { await model.checkAppManagement() } }
                            Button("Open App Management…") { model.openAppManagement() }
                                .keyboardShortcut(.defaultAction)
                        }
                    }
                }
            }

            ForEach(EnginePart.allCases) { part in ImprovementSection(part: part, model: model) }

            Section {
                LabeledContent("Enable Game Mode integration") {
                    HStack(spacing: 12) {
                        Button("Exclude Games…") { excludingGameModeGames = true }
                            .buttonStyle(.bordered)
                            .disabled(model.busy || !model.settings.gameMode)
                        Toggle("Enable Game Mode integration", isOn: Binding(
                            get: { model.settings.gameMode }, set: { model.setGameMode($0) }))
                            .labelsHidden().toggleStyle(.switch).disabled(model.busy)
                    }
                }
                .help("Makes recognized CrossOver games eligible for automatic Game Mode. All are included unless excluded. This does not change the system-wide Game Mode policy.")
                if model.settings.gameMode && !model.gameModeLine.isEmpty {
                    Text(model.gameModeLine).font(.caption).foregroundStyle(.secondary)
                }
                LabeledContent("Current status") {
                    Text(model.gameModeStatus.activity.rawValue)
                        .help("System-wide Game Mode activity reported by macOS; not the CrossOver setup switch.")
                }
                LabeledContent("Enablement policy") {
                    Text(model.gameModeStatus.policy)
                        .help("Automatic lets macOS decide. Forced On and Forced Off are system-wide policy overrides.")
                }
                if let detail = model.gameModeStatus.detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
            } header: {
                ImprovementHeader(symbol: "speedometer", title: "Game Mode",
                                  summary: "macOS gives a full-screen game the CPU, the GPU and twice the Bluetooth bandwidth.")
            } footer: {
                Text("All recognized games are included unless excluded. Play in macOS full screen. Exclusions remove only MacGameFix’s eligibility setup, not system-wide Game Mode. Status refreshes every 5 seconds; switching to this app can make it report Off.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                LabeledContent("Suppress AWDL") {
                    Toggle("Suppress AWDL", isOn: Binding(
                        get: { model.settings.suppressAWDL }, set: { model.setAWDL($0) }))
                        .labelsHidden().toggleStyle(.switch).disabled(model.busy)
                }
                LabeledContent("Helper status") {
                    Button(AWDL.helperInstalled ? "Repair Helper…" : "Install Helper…") { model.repairAWDL() }
                        .disabled(model.busy)
                }
                Text(model.awdlStatus).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if !model.awdlError.isEmpty {
                    Text(model.awdlError).font(.caption).foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } header: {
                ImprovementHeader(symbol: "antenna.radiowaves.left.and.right.slash", title: "AWDL",
                                  summary: "Reduces interference from Apple’s peer-to-peer wireless interface.")
            } footer: {
                Text(AWDL.explanation(enabled: model.settings.suppressAWDL, gameMode: model.settings.gameMode))
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                LabeledContent("Enable game fan control") {
                    HStack(spacing: 12) {
                        Button("Select Games…") { choosingFanGames = true }
                            .buttonStyle(.bordered)
                            .disabled(model.busy || model.fansState == .absent)
                            .help("Only selected game executables override macOS fan control. Choices are saved for future launches.")
                        Toggle("Enable game fan control", isOn: Binding(
                            get: { model.fansState != .absent }, set: { model.setFans($0) }))
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .disabled(model.busy)
                    }
                }
                .help("Installs a helper that ramps the fans to maximum over 10 seconds while an opted-in game "
                      + "executable runs, then restores macOS automatic control. Select Games works with CrossOver "
                      + "and identified NotProton executables; MGF_FANS=max also works with NotProton. "
                      + "macOS asks for administrator authorization to install the helper.")
                if model.fansState == .outdated {
                    LabeledContent("This MacGameFix carries a newer helper") {
                        Button("Update…") { model.setFans(true) }.disabled(model.busy)
                    }
                    .foregroundStyle(.orange)
                }
                if model.fansState != .absent && !model.fansLine.isEmpty {
                    Text("Last helper report: " + Fans.reportSummary(model.fansLine))
                        .font(.caption).foregroundStyle(.secondary)
                        .help("Last logged event, not a live heartbeat.\n" + model.fansLine)
                }
                if !model.fansError.isEmpty {
                    Text(model.fansError).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
            } header: {
                ImprovementHeader(symbol: "fan", title: "Fans",
                                  summary: "Ramps the fans to 100% over 10 seconds for selected games once run, restores macOS automatic control on quit.")
            } footer: {
                Text("Only selected games override automatic fan control. With no games selected, macOS controls the fans unless a NotProton launch explicitly uses MGF_FANS=max. Selections are saved for future launches.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Toggle("Keep each game's compiled shaders whole", isOn: Binding(get: { model.settings.shaderCache },
                                                                              set: { model.setShaderCache($0) }))
                    .help("macOS keeps the shaders a game compiled in one of four files, and hands the game whichever is "
                          + "free at its next start: sometimes an empty one, and the game compiles them all again. With "
                          + "this on, once a game is closed its fullest file is copied over the other three, so every "
                          + "start finds them. The copies take no space of their own.")
                if model.settings.shaderCache && !model.shaderLine.isEmpty {
                    Text(model.shaderLine).font(.caption).foregroundStyle(.secondary)
                }
            } header: {
                ImprovementHeader(symbol: "square.stack.3d.up", title: "Shaders",
                                  summary: "A game compiles each shader the first time it draws with it, and should not have to do it twice.")
            } footer: {
                Text("For the games NotProton runs. Done from the menu bar while a game is closed; nothing is compiled, and nothing of CrossOver's own cache is touched.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Toggle("Also into runners for new CrossOver builds", isOn: Binding(
                    get: { model.settings.modulesNewBuilds },
                    set: { on in model.mutateSettings { $0.modulesNewBuilds = on }; model.objectWillChange.send() }))
                    .help("With updates on Automatic: when NotProton adds a runner for a new CrossOver build and "
                          + "there are modules for it, each improvement goes there too, once a runner that is on has it.")
                HStack {
                    let behind = model.engineRows.filter { model.engineBehind($0) }
                    if !behind.isEmpty {
                        Button("Update All (\(behind.count))") { model.engineBatch(behind, install: true) }
                            .help("Brings every improvement that is on and behind up to date.")
                    }
                    Spacer()
                    Button("Look Again") { model.scanEngine() }
                }
                .disabled(model.busy)
            } header: {
                Text("Runners")
            } footer: {
                Text("New Wine modules come with MacGameFix's updates, in Settings. This MacGameFix has modules for: "
                     + model.engineBuilds.map(\.crossover).joined(separator: ", ") + ".")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            if model.engineRows.isEmpty { model.scanEngine() }
            model.refreshFans()
            model.refreshShaders(keep: model.settings.shaderCache)
        }
        .task {
            while !Task.isCancelled {
                model.fansLine = Fans.lastLine()
                model.awdlStatus = AWDL.status
                do { try await Task.sleep(for: .seconds(2)) } catch { break }
            }
        }
        .task {
            while !Task.isCancelled {
                let status = await Task.detached(priority: .utility) { GameMode.readPolicyStatus() }.value
                model.gameModeStatus = status
                do { try await Task.sleep(for: .seconds(5)) } catch { break }
            }
        }
        .sheet(isPresented: $choosingFanGames) {
            FansGamesSheet(games: model.libraryEntries, helperReady: model.fansState != .absent)
        }
        .sheet(isPresented: $excludingGameModeGames) {
            GameModeExclusionsSheet(games: model.libraryEntries)
        }
    }
}

struct ImprovementHeader: View {
    let symbol: String
    let title: String
    let summary: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(.tint).frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline).foregroundStyle(.primary)
                Text(summary).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
        }
        .textCase(nil)
        .padding(.bottom, 2)
    }
}

struct ImprovementSection: View {
    let part: EnginePart
    @ObservedObject var model: Model

    var body: some View {
        let rows = model.engineRows(part)
        let available = rows.filter { model.engineSelectable($0) }
        Section {
            if rows.isEmpty {
                Text(model.busy ? "Looking…" : "No CrossOver or NotProton runner found.").foregroundStyle(.secondary)
            }
            ForEach(rows) { row in EngineSwitch(row: row, model: model) }
        } header: {
            ImprovementHeader(symbol: part.symbol, title: part.title, summary: part.summary)
                .help(part.detail)
        } footer: {
            HStack(alignment: .firstTextBaseline) {
                Text(part.footer).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("All") { model.setAllEngine(part, true) }
                    .disabled(available.allSatisfy { model.engineKept($0) })
                Button("None") { model.setAllEngine(part, false) }
                    .disabled(!available.contains { model.engineKept($0) })
            }
            .controlSize(.small)
            .disabled(model.busy || available.isEmpty)
        }
    }
}

struct EngineSwitch: View {
    let row: EngineRow
    @ObservedObject var model: Model

    var body: some View {
        let selectable = model.engineSelectable(row)
        HStack(alignment: .center, spacing: 10) {
            EngineTargetIcon(target: row.target)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.target.name).lineLimit(1).truncationMode(.middle)
                HStack(spacing: 5) {
                    Circle().fill(selectable ? row.state.color : Color.secondary.opacity(0.4)).frame(width: 6, height: 6)
                    Text(selectable ? "\(row.target.build) · \(row.state.label)" : "\(row.target.build) · \(EngineState.noModules.label)")
                        .foregroundStyle(selectable ? row.state.color : .secondary)
                    if let o = row.outcome { Text(o).foregroundStyle(.orange) }
                }
                .font(.caption)
                if model.engineOnlyKept(row.target.build) {
                    Text(Engine.keptNote).font(.caption).foregroundStyle(.orange).help(Engine.keptDetail)
                }
            }
            Spacer()
            if model.engineBehind(row) {
                Button(row.state == .outdated ? "Update" : "Install Again") { model.engineBatch([row], install: true) }
                    .controlSize(.small)
                    .disabled(model.busy)
            }
            Toggle("", isOn: Binding(get: { model.engineKept(row) }, set: { model.setEngineOn(row, $0) }))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(!selectable || model.busy)
        }
        .opacity(selectable ? 1 : 0.6)
        .help(row.target.root.path)
    }
}

struct EngineTargetIcon: View {
    let target: EngineTarget

    var body: some View {
        Group {
            if let icon = Self.icon(target) {
                Image(nsImage: icon).resizable().interpolation(.high)
            } else {
                Image(systemName: "shippingbox").foregroundStyle(.secondary)
            }
        }
        .frame(width: 20, height: 20)
        .help(target.app != nil ? "A CrossOver app" : "A NotProton runner")
    }

    static func icon(_ target: EngineTarget) -> NSImage? {
        if let app = target.app { return NSWorkspace.shared.icon(forFile: app.path) }
        let notproton = ["/Applications/NotProton.app", Paths.home.appendingPathComponent("Applications/NotProton.app").path]
            .first { FileManager.default.fileExists(atPath: $0) }
        return notproton.map { NSWorkspace.shared.icon(forFile: $0) }
    }
}
