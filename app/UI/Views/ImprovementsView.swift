// Focused Performance & Runtime views split out of the former monolithic Improvements tab:
// - GraphicsView (FSR 4 & inline per-bottle ANR controls)
// - SystemPowerView (Game Mode, Background games, Fans, AWDL, Shaders)
// - RunnersView (Wine modules & Supported Patches)
//
// Part of MacGameFix -- https://github.com/MathiasKowoll/MacGameFix
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import SwiftUI

// MARK: - Graphics (FSR 4)

struct GraphicsView: View {
    @ObservedObject var model: Model
    @State private var configuringFSR4Bottles = false
    @State private var discoveredBottles: [URL] = []

    private var fsrRoot: URL? { model.fsr4ResolvedRoot }
    private var fsrReady: Bool { model.fsr4RuntimeReady }
    private var anrAvailable: Bool { model.fsr4ANRAvailable }

    private var bottleRows: [(name: String, path: String, entry: FSR4.BottleEntry?)] {
        var byPath: [String: (name: String, path: String, entry: FSR4.BottleEntry?)] = [:]
        for url in discoveredBottles {
            let p = url.canonicalPath
            byPath[p] = (url.lastPathComponent, p, model.perGame.fsr4Bottles[p])
        }
        for (p, entry) in model.perGame.fsr4Bottles where byPath[p] == nil {
            byPath[p] = (entry.name, p, entry)
        }
        return byPath.values.sorted { ($0.name.lowercased(), $0.path) < ($1.name.lowercased(), $1.path) }
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("Enable FSR 4") {
                    HStack(spacing: 10) {
                        if model.fsr4LiveActive {
                            FeaturePill(text: "Live", color: .green)
                        } else if model.settings.fsr4 && fsrReady {
                            FeaturePill(text: "Ready", color: .accentColor)
                        }
                        Toggle("Enable FSR 4", isOn: Binding(
                            get: { model.settings.fsr4 }, set: { model.setFSR4($0) }))
                            .labelsHidden().toggleStyle(.switch).disabled(model.busy)
                    }
                }
                LabeledContent("Local runtime") {
                    HStack(spacing: 8) {
                        Text(fsrRoot?.path ?? "Not found")
                            .font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                            .help(fsrRoot?.path ?? "Select your local fsr4-native-macos folder.")
                        MGFGlassGroup(spacing: 8) {
                            if fsrRoot != nil && !fsrReady {
                                Button("Build Hook…") { model.buildFSR4Hook() }.mgfGlassButton().disabled(model.busy)
                            }
                            Button("Choose…") { model.chooseFSR4Root() }.mgfGlassButton().disabled(model.busy)
                        }
                    }
                }
                if let info = model.fsr4BuildInfo {
                    LabeledContent("Runtime build") {
                        HStack(spacing: 8) {
                            Text(info.displayLabel)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .help("Commit \(info.commit)\nBuilt \(info.builtAt)\nCrossOver: \(info.crossOverApp)")
                            if let up = model.fsr4Upstream, up.behindCount > 0 {
                                FeaturePill(text: "\(up.behindCount) behind\(up.latestTag.map { " (\($0))" } ?? "")", color: .orange)
                            }
                            Button(model.fsr4Rebuilding ? "Rebuilding…" : "Update & Rebuild") {
                                model.rebuildFSR4FromSource()
                            }
                            .controlSize(.small)
                            .mgfGlassButton()
                            .disabled(model.busy || model.fsr4Rebuilding)
                        }
                    }
                } else {
                    LabeledContent("Upstream sync") {
                        Button(model.fsr4Rebuilding ? "Rebuilding…" : "Pull & Build FSR 4") {
                            model.rebuildFSR4FromSource()
                        }
                        .controlSize(.small)
                        .disabled(model.busy || model.fsr4Rebuilding)
                    }
                }
                let profiles = model.fsr4AvailableProfiles
                Picker("Model profile", selection: Binding(
                    get: { profiles.contains(where: { $0.rawValue == model.settings.fsr4Profile }) ? model.settings.fsr4Profile : FSR4.Profile.int8Lite.rawValue },
                    set: { model.setFSR4Profile($0) })) {
                    ForEach(profiles) { profile in
                        Text(profile.label).tag(profile.rawValue)
                    }
                }
                .disabled(model.busy || !model.settings.fsr4 || !fsrReady)
                Toggle("RCAS sharpening", isOn: Binding(
                    get: { model.settings.fsr4RCAS },
                    set: { model.setFSR4RCAS($0) }))
                    .disabled(model.busy || !model.settings.fsr4 || !fsrReady)
                LabeledContent(String(format: "Sharpness (%.2f)", model.settings.fsr4Sharpness)) {
                    Slider(value: Binding(
                        get: { model.settings.fsr4Sharpness },
                        set: { model.setFSR4Sharpness($0, commit: false) }),
                           in: 0...1, step: 0.05) { editing in
                        if !editing { model.setFSR4Sharpness(model.settings.fsr4Sharpness, commit: true) }
                    }
                    .frame(maxWidth: 220)
                }
                .disabled(model.busy || !model.settings.fsr4 || !fsrReady || !model.settings.fsr4RCAS)
            } header: {
                ImprovementHeader(symbol: "sparkles", title: "FSR 4 Super Resolution",
                                  summary: "Replaces MetalFX temporal upscaling in D3DMetal DLSS games via redirect mode (CrossOver.app stays unmodified).")
            } footer: {
                Text("Requires macOS 26+, D3DMetal, and DLSS enabled in-game. Profile, RCAS, and ANR changes apply live.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                if bottleRows.isEmpty {
                    Text("No CrossOver bottles found.").foregroundStyle(.secondary)
                } else {
                    ForEach(bottleRows, id: \.path) { row in
                        let isOn = row.entry?.enabled == true
                        let fg = row.entry?.fgMode ?? .metalfx
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(row.name)
                                Text(row.path)
                                    .font(.caption2).foregroundStyle(.secondary)
                                    .lineLimit(1).truncationMode(.middle)
                            }
                            Spacer()
                            Picker("Frame Gen", selection: Binding(
                                get: { fg },
                                set: { model.setFSR4ForBottle(bottlePath: row.path, frameGen: $0) }
                            )) {
                                ForEach(FSR4.FrameGen.allCases) { mode in
                                    Text(mode.label).tag(mode)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 128)
                            .disabled(model.busy || !model.settings.fsr4 || !fsrReady || !isOn || (!anrAvailable && fg == .metalfx))
                            .help(anrAvailable
                                  ? "Frame generation mode for this bottle. Off (MetalFX) keeps lowest latency."
                                  : "No valid ANR runtime found in fsr4-native-macos/build.")

                            Toggle("Enable FSR 4 for \(row.name)", isOn: Binding(
                                get: { isOn },
                                set: { model.setFSR4ForBottle(bottlePath: row.path, enabled: $0) }
                            ))
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .disabled(model.busy || !model.settings.fsr4 || !fsrReady)
                        }
                    }
                }
            } header: {
                HStack {
                    Text("CrossOver Bottles")
                    Spacer()
                    Button("Bulk Editor…") { configuringFSR4Bottles = true }
                        .controlSize(.small)
                        .disabled(model.busy || !model.settings.fsr4 || !fsrReady)
                }
            } footer: {
                Text("Relaunch a bottle’s game after enabling or disabling FSR 4; ANR mode switches apply live.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Runtime Status & Logs") {
                if !model.fsr4Line.isEmpty {
                    LabeledContent("Configuration") {
                        Text(model.fsr4Line).font(.caption).foregroundStyle(.secondary)
                    }
                }
                if !model.fsr4LiveLine.isEmpty {
                    LabeledContent(model.fsr4LiveActive ? "Live" : (model.fsr4LiveProcessAlive ? "Hook loaded" : "Last run")) {
                        Text(model.fsr4LiveLine)
                            .font(.caption)
                            .foregroundStyle(model.fsr4LiveActive ? .green : .secondary)
                            .multilineTextAlignment(.trailing)
                    }
                }
                if !model.fsr4HookLine.isEmpty {
                    Text(model.fsr4HookLine)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .textSelection(.enabled)
                }
                if !model.fsr4Error.isEmpty {
                    Text(model.fsr4Error).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Spacer()
                    Button("Open Hook Log") { model.openFSR4HookLog() }.disabled(fsrRoot == nil)
                    Button("Open FSR 4 Log") { model.openFSR4ActivityLog() }
                }
                .controlSize(.small)
            }
        }
        .formStyle(.grouped)
        .onAppear {
            discoveredBottles = Libraries.bottles()
            model.refreshPerGameStates()
            model.refreshFSR4()
        }
        .sheet(isPresented: $configuringFSR4Bottles) {
            FSR4BottlesSheet(root: fsrRoot) { entries, snapshot in
                let saved = try await model.saveFSR4Bottles(entries, replacing: snapshot)
                model.refreshPerGameStates()
                return saved
            }
        }
    }
}

// MARK: - System & Power

struct SystemPowerView: View {
    @ObservedObject var model: Model
    @State private var choosingFanGames = false
    @State private var excludingGameModeGames = false
    @State private var excludingBackgroundGames = false

    var body: some View {
        Form {
            // Game Mode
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
                .help("Makes recognized CrossOver games eligible for automatic macOS Game Mode without changing system policy.")
                LabeledContent("macOS status") {
                    Text("\(model.gameModeStatus.activity.rawValue) · \(model.gameModeStatus.policy)")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if model.settings.gameMode && !model.gameModeLine.isEmpty {
                    Text(model.gameModeLine).font(.caption).foregroundStyle(.secondary)
                }
            } header: {
                ImprovementHeader(symbol: "speedometer", title: "Game Mode",
                                  summary: "Prioritizes CPU, GPU, and Bluetooth bandwidth for full-screen CrossOver games.")
            }

            // Background games
            Section {
                let bgAvailable = BackgroundLimit.available(gameMode: model.settings.gameMode)
                let bgEffective = BackgroundLimit.effectiveEnabled(requested: model.settings.backgroundLimit,
                                                                   gameMode: model.settings.gameMode)
                LabeledContent("Limit unfocused games") {
                    HStack(spacing: 12) {
                        Button("Exclude Games…") { excludingBackgroundGames = true }
                            .buttonStyle(.bordered)
                            .disabled(model.busy || !bgEffective)
                        Toggle("Limit unfocused games", isOn: Binding(
                            get: { bgEffective }, set: { model.setBackgroundLimit($0) }))
                            .labelsHidden().toggleStyle(.switch).disabled(model.busy || !bgAvailable)
                    }
                }
                if !bgAvailable {
                    Text("Enable Game Mode integration first.").font(.caption).foregroundStyle(.secondary)
                } else if !model.settings.gameMode {
                    Text("NotProton only. Enable Game Mode integration for CrossOver games.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Picker("Background FPS cap", selection: Binding(
                    get: { model.settings.backgroundLimitFPS },
                    set: { model.setBackgroundLimitFPS($0) })) {
                    ForEach(BackgroundLimit.fpsChoices, id: \.self) { fps in
                        Text("\(fps) FPS").tag(fps)
                    }
                }
                .disabled(model.busy || !bgEffective)
                Toggle("Move CPU to Efficiency cores", isOn: Binding(
                    get: { model.settings.backgroundLimitECores },
                    set: { model.setBackgroundLimitECores($0) }))
                    .disabled(model.busy || !bgEffective)
                    .help("Applies PRIO_DARWIN_BG while unfocused. Turn off if background audio crackles.")
                if !model.backgroundLimitLine.isEmpty {
                    Text(model.backgroundLimitLine)
                        .font(.caption)
                        .foregroundStyle(model.backgroundLimitLine.hasPrefix("Could not") ? .red : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } header: {
                ImprovementHeader(symbol: "tortoise", title: "Background Games",
                                  summary: "Caps Metal FPS and lowers CPU priority while a game is unfocused.")
            }

            // Fans
            Section {
                LabeledContent("Enable game fan control") {
                    HStack(spacing: 12) {
                        Button("Select Games…") { choosingFanGames = true }
                            .mgfGlassButton()
                            .disabled(model.busy || model.fansState == .absent)
                        Toggle("Enable game fan control", isOn: Binding(
                            get: { model.fansState != .absent }, set: { model.setFans($0) }))
                            .labelsHidden().toggleStyle(.switch).disabled(model.busy)
                    }
                }
                if model.fansState == .outdated {
                    LabeledContent("Newer helper available") {
                        Button("Update…") { model.setFans(true) }.disabled(model.busy)
                    }.foregroundStyle(.orange)
                }
                Toggle("Ease fans when game is in background", isOn: Binding(
                    get: { model.settings.fansBackgroundAuto },
                    set: { model.setFansBackgroundAuto($0) }))
                    .disabled(model.busy || model.fansState == .absent)
                    .help("Returns fans to automatic 5 seconds after losing focus.")
                if model.fansState != .absent && !model.fansLine.isEmpty {
                    Text("Last helper report: " + Fans.reportSummary(model.fansLine))
                        .font(.caption).foregroundStyle(.secondary)
                        .help(model.fansLine)
                }
                if !model.fansError.isEmpty {
                    Text(model.fansError).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
            } header: {
                ImprovementHeader(symbol: "fan", title: "Fans",
                                  summary: "Ramps fans to 100% for opted-in games and restores automatic control on quit.")
            }

            // AWDL
            Section {
                LabeledContent("Suppress AWDL") {
                    HStack(spacing: 12) {
                        Button(AWDL.helperInstalled ? "Repair Helper…" : "Install Helper…") { model.repairAWDL() }
                            .disabled(model.busy)
                        Toggle("Suppress AWDL", isOn: Binding(
                            get: { model.settings.suppressAWDL }, set: { model.setAWDL($0) }))
                            .labelsHidden().toggleStyle(.switch).disabled(model.busy)
                    }
                }
                Toggle("Auto-suppress while a game is running", isOn: Binding(
                    get: { model.settings.awdlOnGameProcess }, set: { model.setAWDLOnGameProcess($0) }))
                    .disabled(model.busy || !model.settings.suppressAWDL)
                    .help("Turns AWDL off when any CrossOver or NotProton game runs (including borderless windowed) and restores it when the game exits. Ignores idle Steam.")
                Text(model.awdlStatus).font(.caption).foregroundStyle(.secondary)
                if !model.awdlError.isEmpty {
                    Text(model.awdlError).font(.caption).foregroundStyle(.red)
                }
            } header: {
                ImprovementHeader(symbol: "antenna.radiowaves.left.and.right.slash", title: "AWDL",
                                  summary: "Reduces wireless latency spikes from Apple’s peer-to-peer interface.")
            }

            // Shaders
            Section {
                Toggle("Keep compiled shaders whole (NotProton)", isOn: Binding(
                    get: { model.settings.shaderCache }, set: { model.setShaderCache($0) }))
                    .help("Copies a NotProton game’s fullest shader cache across its four slots when closed.")
                if model.settings.shaderCache && !model.shaderLine.isEmpty {
                    Text(model.shaderLine).font(.caption).foregroundStyle(.secondary)
                }
            } header: {
                ImprovementHeader(symbol: "square.stack.3d.up", title: "Shaders",
                                  summary: "Prevents NotProton games from recompiling shaders on alternate cache slots.")
            }
        }
        .formStyle(.grouped)
        .onAppear {
            model.refreshFans()
            model.refreshBackgroundLimit()
            model.refreshShaders(keep: model.settings.shaderCache)
        }
        .task {
            while !Task.isCancelled {
                let status = await Task.detached(priority: .utility) { GameMode.readPolicyStatus() }.value
                model.gameModeStatus = status
                do { try await Task.sleep(for: .seconds(5)) } catch { break }
            }
        }
        .sheet(isPresented: $choosingFanGames, onDismiss: { model.refreshPerGameStates() }) {
            FansGamesSheet(games: model.libraryEntries, helperReady: model.fansState != .absent)
        }
        .sheet(isPresented: $excludingGameModeGames, onDismiss: { model.refreshPerGameStates() }) {
            GameModeExclusionsSheet(games: model.libraryEntries)
        }
        .sheet(isPresented: $excludingBackgroundGames, onDismiss: { model.refreshPerGameStates() }) {
            BackgroundLimitExclusionsSheet(games: model.libraryEntries)
        }
    }
}

// MARK: - Runners & Patches

struct RunnersView: View {
    @ObservedObject var model: Model
    @State private var supported = false

    var body: some View {
        Form {
            if !model.appManagementBlocked.isEmpty {
                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("macOS does not let MacGameFix change "
                              + ListFormatter.localizedString(byJoining: model.appManagementBlocked) + ".",
                              systemImage: "lock.shield")
                        Text("Turn MacGameFix on in System Settings › Privacy & Security › App Management, then check again.")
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

            // Runners summary placed at the TOP right above the Wine module switches it governs.
            Section {
                Toggle("Auto-install into new CrossOver builds", isOn: Binding(
                    get: { model.settings.modulesNewBuilds },
                    set: { on in model.mutateSettings { $0.modulesNewBuilds = on }; model.objectWillChange.send() }))
                    .help("When NotProton adds a runner for a new CrossOver build, carry enabled modules over automatically.")
                HStack {
                    MGFGlassGroup(spacing: 8) {
                        let behind = model.engineRows.filter { model.engineBehind($0) }
                        if !behind.isEmpty {
                            Button("Update All (\(behind.count))") { model.engineBatch(behind, install: true) }
                                .mgfGlassButton(prominent: true)
                        }
                        Button("Supported Patches…") { supported = true }
                            .mgfGlassButton()
                    }
                    Spacer()
                    Button("Rescan Runners") { model.scanEngine() }
                        .mgfGlassButton()
                }
                .disabled(model.busy)
            } header: {
                Text("Runners")
            } footer: {
                Text("Supported builds: " + model.engineBuilds.map(\.crossover).joined(separator: ", ") + ".")
                    .font(.caption).foregroundStyle(.secondary)
            }

            ForEach(EnginePart.allCases) { part in ImprovementSection(part: part, model: model) }

            CrossOverPluginsSection(model: model)

            // Optional NotProton Plugins (only shown when NotProton is installed)
            if !model.notProtonPlugins.isEmpty {
                Section {
                    if let ver = model.notProtonVersionLine {
                        Text(ver.text)
                            .font(.caption)
                            .foregroundStyle(ver.warns ? .orange : .secondary)
                    }
                    ForEach(model.notProtonPlugins, id: \.id) { item in
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.label)
                                Text(pluginStateLabel(item.state))
                                    .font(.caption)
                                    .foregroundStyle(pluginStateColor(item.state))
                            }
                            Spacer()
                            switch item.state {
                            case .notInstalled, .behind:
                                Button(item.state == .behind ? "Update" : "Install") {
                                    model.installNotProtonPlugins(only: item.id)
                                }
                                .controlSize(.small).disabled(model.busy)
                            case .inPlace:
                                Button("Remove") {
                                    model.removeNotProtonPlugin(item.id)
                                }
                                .controlSize(.small).disabled(model.busy)
                            case .unworkable, .foreign:
                                EmptyView()
                            }
                        }
                    }
                    HStack {
                        Button("Install / Update All") { model.installNotProtonPlugins() }
                            .buttonStyle(.bordered)
                            .disabled(model.busy)
                        Spacer()
                        Button("Refresh") { model.refreshNotProtonPlugins() }
                            .disabled(model.busy)
                    }
                    if !model.notProtonPluginsMessage.isEmpty {
                        Text(model.notProtonPluginsMessage)
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } header: {
                    ImprovementHeader(symbol: "puzzlepiece.extension", title: "NotProton Plugins",
                                      summary: "Optional plugin rows for Steam Play via NotProton.")
                } footer: {
                    Text("Quit Steam and NotProton before installing or removing plugins.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            if model.engineRows.isEmpty { model.scanEngine() }
            model.refreshCrossOverPlugins()
            model.refreshNotProtonPlugins()
        }
        .sheet(isPresented: $supported) { SupportedPatchesSheet(games: model.games) }
    }

    private func pluginStateLabel(_ state: NotProtonPlugins.State) -> String {
        switch state {
        case .inPlace: return "Installed"
        case .behind: return "Update available"
        case .notInstalled: return "Not installed"
        case .unworkable(let why): return why
        case .foreign: return "Managed outside MacGameFix"
        }
    }

    private func pluginStateColor(_ state: NotProtonPlugins.State) -> Color {
        switch state {
        case .inPlace: return .green
        case .behind: return .orange
        case .notInstalled, .foreign: return .secondary
        case .unworkable: return .orange
        }
    }
}

// MARK: - Shared Section Components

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

struct CrossOverPluginsSection: View {
    @ObservedObject var model: Model
    @State private var bottles: [URL] = []
    @State private var selectedBottlePath: String = "*"
    @State private var draft = CrossOverPlugins.BottleConfig()

    private var selectedBottle: URL? {
        guard selectedBottlePath != "*" else { return nil }
        return bottles.first { $0.canonicalPath == selectedBottlePath }
    }

    var body: some View {
        Section {
            if bottles.isEmpty {
                Text("No CrossOver bottles found.").font(.caption).foregroundStyle(.secondary)
            } else {
                Picker("Target bottle", selection: $selectedBottlePath) {
                    Text("All CrossOver bottles (\(bottles.count))").tag("*")
                    ForEach(bottles, id: \.canonicalPath) { bottle in
                        Text(bottle.lastPathComponent).tag(bottle.canonicalPath)
                    }
                }
                .onChange(of: selectedBottlePath) { _, newPath in
                    if newPath == "*" {
                        draft = bottles.first.map { CrossOverPlugins.config(for: $0, in: model.crossOverPluginStore) } ?? CrossOverPlugins.BottleConfig()
                    } else if let b = bottles.first(where: { $0.canonicalPath == newPath }) {
                        draft = CrossOverPlugins.config(for: b, in: model.crossOverPluginStore)
                    }
                }

                ForEach(CrossOverPlugins.Plugin.allCases) { plugin in
                    Toggle(isOn: Binding(
                        get: { draft.enabledPlugins.contains(plugin.id) },
                        set: { on in
                            if on {
                                if !draft.enabledPlugins.contains(plugin.id) { draft.enabledPlugins.append(plugin.id) }
                            } else {
                                draft.enabledPlugins.removeAll { $0 == plugin.id }
                            }
                        }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(plugin.title)
                            Text(plugin.summary).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .disabled(model.busy)
                }

                Toggle(isOn: $draft.gstCodecs) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Opus & VP8/VP9 video codecs")
                        Text("Points GStreamer (GST_PLUGIN_PATH) at bundled Opus & VP8/VP9 decoders for cutscenes.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .disabled(model.busy)

                Toggle("Ray tracing off (D3DM_SUPPORT_DXR=0)", isOn: $draft.rayTracingOff)
                    .disabled(model.busy)

                Picker("Frame rate cap (D3DM_MAX_FPS)", selection: $draft.frameRateCap) {
                    ForEach(CrossOverPlugins.fpsChoices, id: \.self) { fps in
                        Text(fps == 0 ? "Uncapped" : "\(fps) FPS").tag(fps)
                    }
                }
                .disabled(model.busy)

                Picker("CPU cores (WINENCPU)", selection: $draft.cpuCores) {
                    ForEach(CrossOverPlugins.cpuCoreChoices, id: \.self) { cores in
                        Text(cores == 0 ? "All cores" : "\(cores) cores").tag(cores)
                    }
                }
                .disabled(model.busy)

                HStack {
                    MGFGlassGroup(spacing: 8) {
                        Button(selectedBottle == nil ? "Apply to All Bottles" : "Apply to \(selectedBottle!.lastPathComponent)") {
                            model.applyCrossOverPlugins(bottle: selectedBottle, config: draft)
                        }
                        .mgfGlassButton(prominent: true)
                        .disabled(model.busy)
                        Button("Clear") {
                            draft = CrossOverPlugins.BottleConfig()
                            model.applyCrossOverPlugins(bottle: selectedBottle, config: draft)
                        }
                        .mgfGlassButton()
                        .disabled(model.busy)
                    }
                    Spacer()
                }
            }
            if !model.crossOverPluginsMessage.isEmpty {
                Text(model.crossOverPluginsMessage)
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            ImprovementHeader(symbol: "wand.and.stars", title: "CrossOver Bottle Plugins & Codecs",
                              summary: "Runs NotProton's macOS plugins, Opus/VP8/VP9 codecs, and D3DMetal options natively in CrossOver bottles — no NotProton or Steam required.")
        } footer: {
            Text("Written into each bottle's cxbottle.conf via libmgf-plugin-host.dylib. Works automatically whether you launch from Arcane, CrossOver, or MacGameFix.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onAppear {
            Task {
                let found = await Task.detached(priority: .utility) { Libraries.bottles() }.value
                bottles = found
                if selectedBottlePath == "*", let first = found.first {
                    draft = CrossOverPlugins.config(for: first, in: model.crossOverPluginStore)
                }
            }
        }
    }
}

struct ImprovementSection: View {
    let part: EnginePart
    @ObservedObject var model: Model

    var body: some View {
        let rows = model.engineRows(part).filter { !($0.target.app == nil && $0.state == .noModules) }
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
