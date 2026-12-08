// Games section: unified game library with per-game inspector for Launch, Patch,
// Game Mode, Background throttling, Fans, FSR 4 bottle, and Controller settings.
//
// Part of MacGameFix -- https://github.com/MathiasKowoll/MacGameFix
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import SwiftUI

struct GamesView: View {
    @ObservedObject var model: Model
    @State private var supported = false
    @State private var showSteamArtwork = false
    @State private var instructionsFor: Game?
    @State private var padGame: InstalledGame?
    @State private var reportGame: ProbeGame?
    @FocusState private var searchFocused: Bool

    private func hit(_ entry: LibraryEntry) -> Hit? { entry.hitID.flatMap { model.hitsByID[$0] } }

    private var rows: [LibraryEntry] {
        model.libraryEntries.filter { entry in
            let patch = hit(entry)
            if model.onlyReview && patch.map({ model.keptLine($0)?.needsUser == true }) != true { return false }
            if model.gamesFilter == "Patch available" && patch == nil { return false }
            if model.gamesFilter == "Needs attention" && patch.map({ [.outdated, .half, .broken, .blocked, .noRecipe, .noCarrier].contains($0.state) }) != true { return false }
            return model.gamesSearch.isEmpty || entry.profile.name.localizedCaseInsensitiveContains(model.gamesSearch)
        }
    }

    private var selectedEntry: LibraryEntry? {
        guard let id = model.selectedGameID else { return nil }
        return rows.first { $0.id == id }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Top bar
            HStack(spacing: 8) {
                TextField("Search games", text: $model.gamesSearch)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 240)
                    .focused($searchFocused)
                Picker("Show", selection: $model.gamesFilter) {
                    ForEach(["All", "Patch available", "Needs attention"], id: \.self) { Text($0) }
                }
                .labelsHidden()
                .fixedSize()
                if !model.toReview.isEmpty {
                    Toggle("Needs review", isOn: $model.onlyReview).font(.caption)
                }
                Spacer()
                if model.busy {
                    if let progress = model.progress {
                        ProgressView(value: progress).frame(width: 110).accessibilityLabel("Patch progress")
                    } else {
                        ProgressView().controlSize(.small).accessibilityLabel("Working")
                    }
                }
                MGFGlassGroup(spacing: 8) {
                    HStack(spacing: 8) {
                        Button("Steam Artwork…") { showSteamArtwork = true }
                            .mgfGlassButton()
                        Button("Supported Patches…") { supported = true }
                            .mgfGlassButton()
                        Button("Add Folder…") { model.addFolder() }
                            .mgfGlassButton()
                            .disabled(model.busy)
                        Button("Scan") {
                            model.scan()
                            model.refreshPerGameStates()
                        }
                        .mgfGlassButton(prominent: true)
                        .disabled(model.busy)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .mgfGlassSurface()
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background {
                // Hidden Cmd+F shortcut to focus search field
                Button("") { searchFocused = true }
                    .keyboardShortcut("f", modifiers: .command)
                    .hidden()
            }

            Divider()

            if !model.programsFolderExists {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text("CrossOver’s configured Programs folder is unavailable. Check System Integration in CrossOver preferences.")
                        .font(.caption).foregroundStyle(.orange)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .mgfGlassSurface(tint: .orange)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                Divider()
            }

            HSplitView {
                // Left: Clean Game List
                List(rows, selection: $model.selectedGameID) { entry in
                    GameLibraryRow(entry: entry, hit: hit(entry), model: model)
                        .tag(entry.id)
                }
                .listStyle(.inset)
                // Fits icon (28) + spacing (10) + list insets (~32) + max 4 pills ("Update available" + "FSR 4·ANR" + "Fans" + "Pad" ≈ 240)
                .frame(minWidth: 320, idealWidth: 350)
                .overlay {
                    if rows.isEmpty {
                        VStack(spacing: 6) {
                            Text(model.libraryEntries.isEmpty ? "No games found" : "No games match")
                                .font(.headline).foregroundStyle(.secondary)
                            if model.libraryEntries.isEmpty {
                                Text("Click Scan or Add Folder… to discover Steam and CrossOver games.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                // Right: Unified Per-Game Inspector
                Group {
                    if let entry = selectedEntry {
                        GameInspectorView(
                            entry: entry,
                            hit: hit(entry),
                            model: model,
                            onShowInstructions: { instructionsFor = $0 },
                            onConfigurePad: { padGame = $0 },
                            onReport: { openReport(for: entry) }
                        )
                    } else {
                        VStack(spacing: 8) {
                            Image(systemName: "square.grid.2x2")
                                .font(.largeTitle).foregroundStyle(.tertiary)
                            Text(model.selectedGameID != nil && !rows.isEmpty
                                 ? "Selected game is hidden by filter"
                                 : "Select a game to configure")
                                .font(.headline).foregroundStyle(.secondary)
                            Text("Launch, patches, Game Mode, background throttling, fans, FSR 4, and controller settings appear here.")
                                .font(.caption).foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: 280)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .frame(minWidth: 340, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear {
            if model.settingsReady { model.refreshPerGameStates() }
            model.refreshSteamShortcuts()
            if model.selectedGameID == nil { model.selectedGameID = rows.first?.id }
        }
        .onChange(of: model.selectedGameID) { _, newID in
            let hitIDs = Set(model.libraryEntries.filter { $0.id == newID }.compactMap(\.hitID))
            for i in model.hits.indices { model.hits[i].selected = hitIDs.contains(model.hits[i].id) && model.hits[i].selectable }
        }
        .sheet(isPresented: $supported) { SupportedPatchesSheet(games: model.games) }
        .sheet(isPresented: $showSteamArtwork, onDismiss: { model.refreshSteamShortcuts() }) { SteamArtworkSheet() }
        .sheet(item: $instructionsFor) { InstructionsSheet(game: $0) }
        .sheet(item: $padGame, onDismiss: { model.refreshPerGameStates() }) { game in PadGameSheet(game: game, model: model) }
        .sheet(item: $reportGame) { game in ReportSheet(game: game, model: model) }
    }

    private func openReport(for entry: LibraryEntry) {
        if model.probeGames.isEmpty { model.scanProbe() }
        let targetFolder = entry.folder.canonicalPath
        if let existing = model.probeGames.first(where: {
            $0.profile.appid == entry.profile.appid && $0.folder.canonicalPath == targetFolder
        }) {
            reportGame = existing
        } else {
            let places = entry.profile.bottle.map { [$0.lastPathComponent] }
                ?? entry.steamBottles.map(\.lastPathComponent)
            reportGame = ProbeGame(
                appid: entry.profile.appid,
                name: entry.profile.name,
                folder: entry.folder,
                places: places,
                executable: entry.profile.executable,
                iconURL: entry.profile.iconURL,
                prefixes: Libraries.prefixes(for: entry.folder)
            )
        }
    }
}

// MARK: - Game List Row

private struct GameLibraryRow: View {
    let entry: LibraryEntry
    let hit: Hit?
    @ObservedObject var model: Model

    private var bottlePaths: [String] {
        if let b = entry.profile.bottle { return [b.canonicalPath] }
        return entry.steamBottles.map(\.canonicalPath)
    }

    private var activeFSR4Bottle: FSR4.BottleEntry? {
        guard model.settings.fsr4 else { return nil }
        return bottlePaths.compactMap { model.perGame.fsr4Bottles[$0] }.first { $0.enabled }
    }

    private var isFanActive: Bool {
        guard model.fansState != .absent, let exe = entry.profile.executable else { return false }
        return model.perGame.fanSelectedPaths.contains(exe.canonicalPath)
    }

    private var hasPadCustom: Bool {
        !(model.pad.games[entry.profile.appid]?.options ?? PadOptions()).isEmpty
    }

    private var hasPills: Bool {
        hit != nil || activeFSR4Bottle != nil || isFanActive || hasPadCustom
    }

    var body: some View {
        HStack(spacing: 10) {
            GameListIcon(game: entry.profile)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(entry.profile.name)
                        .fontWeight(.medium)
                        .lineLimit(1)
                    if let hit, hit.game.testing != nil || hit.game.supportStatus == "WIP" {
                        FeaturePill(text: hit.game.supportStatus == "WIP" ? "WIP" : "Testing", color: .orange)
                    }
                }
                Text(entry.profile.bottle?.lastPathComponent ?? (entry.profile.isSteam ? "Steam" : "Local"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if hasPills {
                    MGFGlassGroup(spacing: 5) {
                        HStack(spacing: 5) {
                            if let hit {
                                FeaturePill(text: hit.state.label, color: hit.state.color)
                            }
                            if let fsr4 = activeFSR4Bottle {
                                FeaturePill(text: fsr4.fgMode == .metalfx ? "FSR 4" : "FSR 4·ANR", color: .purple)
                            }
                            if isFanActive {
                                FeaturePill(text: "Fans", color: .orange)
                            }
                            if hasPadCustom {
                                FeaturePill(text: "Pad", color: .blue)
                            }
                        }
                    }
                    .padding(.top, 1)
                }
            }
            Spacer(minLength: 4)
        }
        .padding(.vertical, 4)
        .help(entry.folder.path)
    }
}

// MARK: - Unified Per-Game Inspector

private struct GameInspectorView: View {
    let entry: LibraryEntry
    let hit: Hit?
    @ObservedObject var model: Model
    let onShowInstructions: (Game) -> Void
    let onConfigurePad: (InstalledGame) -> Void
    let onReport: () -> Void

    private var gmGame: GameMode.ExcludedGame { GameMode.ExcludedGame(entry) }
    private var bgGame: BackgroundLimit.ExcludedGame { BackgroundLimit.ExcludedGame(entry) }

    private var candidateBottles: [URL] {
        if let b = entry.profile.bottle { return [b] }
        return entry.steamBottles
    }

    private var isDirectlyExcludedFromGameMode: Bool {
        model.perGame.gameModeExcludedIDs.contains(gmGame.id)
    }

    private var isVetoedByGameModeAlias: Bool {
        guard !isDirectlyExcludedFromGameMode, let exe = entry.profile.executable else { return false }
        return model.perGame.gameModeBlockedNames.contains(exe.lastPathComponent.lowercased())
    }

    private var isGameModeIncluded: Bool {
        !isDirectlyExcludedFromGameMode && !isVetoedByGameModeAlias
    }

    private var isCrossOverOnly: Bool {
        BackgroundLimit.isCrossOverOnly(
            entry: entry,
            crossOverLibraries: model.perGame.crossOverLibraries,
            notProton: model.perGame.notProtonAvailable
        )
    }

    private var bgGMState: BackgroundLimit.GameModeExclusionState {
        BackgroundLimit.gameModeExclusionState(
            gameID: bgGame.id,
            executable: bgGame.executable,
            crossOverOnly: isCrossOverOnly,
            gameModeExcludedIDs: model.perGame.gameModeExcludedIDs,
            gameModeBlockedNames: model.perGame.gameModeBlockedNames
        )
    }

    private var isBGIncluded: Bool {
        bgGMState != .lockedByGameMode && !model.perGame.bgExcludedIDs.contains(bgGame.id)
    }

    private var hasExe: Bool {
        entry.profile.executable?.pathExtension.lowercased() == "exe"
    }

    private var isFanSelected: Bool {
        guard let exe = entry.profile.executable else { return false }
        return model.perGame.fanSelectedPaths.contains(exe.canonicalPath)
    }

    private var padSummary: String {
        let changes = model.pad.effective(entry.profile.appid, presets: model.padPresets).differences(from: model.pad.defaults)
        guard !changes.isEmpty else { return "Uses Every Game’s defaults" }
        let own = model.pad.games[entry.profile.appid]?.options ?? PadOptions()
        return changes.summary.joined(separator: ", ") + (own.isEmpty ? " (suggested)" : "")
    }

    private var visibleError: String? {
        guard !model.perGameError.isEmpty else { return nil }
        if model.perGameErrorGameID == nil || model.perGameErrorGameID == entry.id {
            return model.perGameError
        }
        return nil
    }

    var body: some View {
        VStack(spacing: 0) {
            // Inspector Header
            HStack(spacing: 12) {
                PadCover(appid: entry.profile.appid, height: 48, iconURL: entry.profile.iconURL)
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.profile.name).font(.title3.weight(.semibold)).lineLimit(2)
                    Text(subtitleText)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                MGFGlassGroup(spacing: 8) {
                    HStack(spacing: 8) {
                        launchControl
                        moreActions
                    }
                }
            }
            .padding(12)
            .mgfGlassSurface()
            .padding(8)

            Divider()

            Form {
                if let err = visibleError {
                    Section {
                        Text(err).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                    }
                }

                // 1. Patch section (only shown if a catalog patch exists for this game)
                if let hit {
                    Section {
                        LabeledContent("Status") {
                            GameStatusCell(hit: hit, model: model)
                        }
                        LabeledContent("Action") {
                            PatchActionsCell(hit: hit, model: model)
                        }
                        Toggle("Keep patch applied automatically", isOn: Binding(
                            get: { model.isKept(hit) },
                            set: { model.setKept(hit, $0) }
                        ))
                        .disabled(model.busy || (!hit.keepable && !model.isKept(hit)))
                        LabeledContent("Target") {
                            GamePrefixCell(hit: hit, model: model)
                        }
                        if let req = hit.game.requirementNote {
                            LabeledContent("Requires") {
                                Text(req).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        if hit.game.instructions != nil {
                            Button("View Special Instructions…") { onShowInstructions(hit.game) }
                                .mgfGlassButton()
                        }
                        ForEach(model.missingImprovements(hit.game)) { part in
                            Button("Install \(part.title) module…") { model.setAllEngine(part, true) }
                                .mgfGlassButton()
                                .disabled(model.busy)
                        }
                    } header: {
                        Text("Game Patch")
                    } footer: {
                        Text("Quit the game before installing or removing its patch.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }

                // 2. System & Power per-game toggles
                Section("System & Power") {
                    VStack(alignment: .leading, spacing: 3) {
                        Toggle("Include in automatic Game Mode", isOn: Binding(
                            get: { model.settings.gameMode && isGameModeIncluded },
                            set: { model.setGameModeIncluded($0, for: entry) }
                        ))
                        .disabled(model.busy || !model.settings.gameMode || isVetoedByGameModeAlias)
                        if isVetoedByGameModeAlias {
                            Text("Excluded via another game sharing \(entry.profile.executable?.lastPathComponent ?? "this executable").")
                                .font(.caption).foregroundStyle(.secondary)
                        } else if !model.settings.gameMode {
                            Text("Enable Game Mode integration in System & Power first.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }

                    if hasExe {
                        let bgEffective = BackgroundLimit.effectiveEnabled(requested: model.settings.backgroundLimit,
                                                                           gameMode: model.settings.gameMode)
                        let bgRouteUnavailable = isCrossOverOnly && !model.settings.gameMode
                        VStack(alignment: .leading, spacing: 3) {
                            Toggle("Background throttling (\(model.settings.backgroundLimitFPS) FPS)", isOn: Binding(
                                get: { bgEffective && !bgRouteUnavailable && isBGIncluded },
                                set: { model.setBackgroundLimitIncluded($0, for: entry) }
                            ))
                            .disabled(model.busy || !bgEffective || bgRouteUnavailable || bgGMState == .lockedByGameMode)
                            if bgRouteUnavailable {
                                Text("Requires Game Mode integration for CrossOver games.")
                                    .font(.caption).foregroundStyle(.secondary)
                            } else if bgGMState == .lockedByGameMode {
                                Text("Excluded via Game Mode.").font(.caption).foregroundStyle(.secondary)
                            } else if bgGMState == .crossOverExcludedByGameMode {
                                Text("CrossOver launch excluded by Game Mode.").font(.caption).foregroundStyle(.secondary)
                            }
                        }

                        Toggle("Max fans while running", isOn: Binding(
                            get: { isFanSelected },
                            set: { model.setFansOverride($0, for: entry) }
                        ))
                        .disabled(model.busy || model.fansState == .absent)
                        .help(model.fansState == .absent
                              ? "Enable Fans in System & Power first."
                              : "Ramps fans to 100% while \(entry.profile.executable?.lastPathComponent ?? "this game") runs.")
                    }
                }

                // 3. Graphics (FSR 4) for this game's bottle(s)
                if !candidateBottles.isEmpty {
                    let fsrReady = model.fsr4RuntimeReady
                    let anrAvailable = model.fsr4ANRAvailable

                    Section {
                        let duplicateNames = Set(Dictionary(grouping: candidateBottles, by: \.lastPathComponent).filter { $0.value.count > 1 }.keys)
                        ForEach(candidateBottles, id: \.path) { bURL in
                            let bp = bURL.canonicalPath
                            let fsr4Entry = model.perGame.fsr4Bottles[bp]
                            let currentEnabled = fsr4Entry?.enabled == true
                            let currentFG = fsr4Entry?.fgMode ?? .metalfx
                            let bottleLabel = duplicateNames.contains(bURL.lastPathComponent)
                                ? "\(bURL.lastPathComponent) (\(bURL.deletingLastPathComponent().lastPathComponent))"
                                : bURL.lastPathComponent

                            Toggle("Enable FSR 4 for bottle “\(bottleLabel)”", isOn: Binding(
                                get: { model.settings.fsr4 && currentEnabled },
                                set: { model.setFSR4ForBottle(bottlePath: bp, enabled: $0, forGameID: entry.id) }
                            ))
                            .disabled(model.busy || !model.settings.fsr4 || !fsrReady)

                            Picker(candidateBottles.count > 1 ? "Frame Gen (\(bottleLabel))" : "Frame Generation", selection: Binding(
                                get: { currentFG },
                                set: { model.setFSR4ForBottle(bottlePath: bp, frameGen: $0, forGameID: entry.id) }
                            )) {
                                ForEach(FSR4.FrameGen.allCases) { mode in
                                    Text(mode.label).tag(mode)
                                }
                            }
                            .disabled(model.busy || !model.settings.fsr4 || !fsrReady || !currentEnabled || (!anrAvailable && currentFG == .metalfx))
                        }
                    } header: {
                        Text("Graphics (FSR 4)")
                    } footer: {
                        Text(model.settings.fsr4 && fsrReady
                             ? "Applies bottle-wide on next launch; ANR mode updates live."
                             : "Enable FSR 4 in the FSR 4 section first.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }

                // 4. Controller (Game Feel)
                Section("Controller (DualSense)") {
                    LabeledContent("Profile") {
                        HStack(spacing: 8) {
                            Text(padSummary)
                                .font(.caption).foregroundStyle(.secondary)
                                .lineLimit(2).multilineTextAlignment(.trailing)
                            Button("Configure…") { onConfigurePad(entry.profile) }
                                .mgfGlassButton()
                        }
                    }
                    if !model.padAvailable {
                        Text("Install the DualSense controllers module in Runners & Patches to apply to CrossOver games.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }

                // 5. Location
                Section("Location") {
                    Text(entry.profile.executable?.path ?? entry.folder.path)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .lineLimit(2)
                        .truncationMode(.middle)
                }
            }
            .formStyle(.grouped)
        }
    }

    private var subtitleText: String {
        var parts: [String] = [entry.profile.isSteam ? "Steam" : "Local"]
        if let bottle = candidateBottles.first {
            parts.append(candidateBottles.count > 1
                         ? "\(candidateBottles.count) CrossOver bottles"
                         : "Bottle: \(bottle.lastPathComponent)")
        }
        return parts.joined(separator: " · ")
    }

    private var moreActions: some View {
        Menu {
            Button("Reveal Folder in Finder") {
                NSWorkspace.shared.selectFile(entry.profile.executable?.path ?? entry.folder.path,
                                              inFileViewerRootedAtPath: entry.folder.path)
            }
            Divider()
            Button("Report an Issue…") { onReport() }
            if let hit {
                Button("It Works…") {
                    model.fixReport(.works, hit: hit)
                }.disabled(model.busy || model.fixReportHit(.works, for: hit) == nil)
                Button("Works Without the Fix…") {
                    model.fixReport(.without, hit: hit)
                }.disabled(model.busy || model.fixReportHit(.without, for: hit) == nil)
                if hit.game.exe.lowercased() == "forzahorizon6.exe" {
                    Divider()
                    Button("Enable FH6 HUD & Counters") { model.setFH6Diagnostics(true, hit: hit) }
                        .disabled(model.busy)
                    Button("Disable FH6 HUD & Counters") { model.setFH6Diagnostics(false, hit: hit) }
                        .disabled(model.busy)
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .accessibilityLabel("More actions for \(entry.profile.name)")
        }
        .menuIndicator(.hidden)
        .mgfGlassButton()
        .fixedSize()
        .help("More actions and diagnostics")
    }

    @ViewBuilder
    private var launchControl: some View {
        let nonSteamShortcut = model.matchingSteamShortcut(for: entry)
        if let shortcut = nonSteamShortcut {
            Menu {
                Button("Play via NotProton (Steam)") { model.launchViaNotProton(shortcut) }
                Divider()
                Button("Play via CrossOver") { model.launch(entry) }
                ForEach(entry.steamBottles, id: \.path) { bottle in
                    Button("\(bottle.lastPathComponent) — \(bottle.deletingLastPathComponent().path)") {
                        model.launch(entry, bottle: bottle)
                    }
                }
            } label: {
                Label("Play", systemImage: "play.fill")
            } primaryAction: {
                model.launchViaNotProton(shortcut)
            }
            .mgfGlassButton(prominent: true)
            .disabled(model.busy)
        } else if entry.profile.launchScript != nil || entry.steamBottles.isEmpty {
            Button { model.launch(entry) } label: {
                Label("Play", systemImage: "play.fill")
            }
            .mgfGlassButton(prominent: true)
            .disabled(model.busy)
        } else {
            Menu {
                if entry.nativeSteam { Button("Mac Steam (NotProton)") { model.launch(entry) } }
                ForEach(entry.steamBottles, id: \.path) { bottle in
                    Button("\(bottle.lastPathComponent) — \(bottle.deletingLastPathComponent().path)") {
                        model.launch(entry, bottle: bottle)
                    }
                }
            } label: {
                Label("Play", systemImage: "play.fill")
            }
            .mgfGlassButton(prominent: true)
            .disabled(model.busy)
        }
    }
}

// MARK: - Patch Subviews (reused by Inspector & Runners)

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
        MGFGlassGroup(spacing: 8) {
            HStack(spacing: 8) {
                Button(title) { model.patchAction(hit, install: true, reinstall: true) }
                    .mgfGlassButton()
                    .disabled(model.busy || hit.blocker != nil)
                Menu {
                    Button("Install once") { model.patchAction(hit, install: true, reinstall: true) }.disabled(hit.blocker != nil)
                    Button("Install & Keep Applied") { model.patchAction(hit, install: true, reinstall: true, keep: true) }.disabled(hit.blocker != nil || !hit.keepable)
                    Button("Remove and stop keeping applied") { model.patchAction(hit, install: false) }
                        .disabled(!hit.selectable || hit.state == .absent)
                } label: {
                    Image(systemName: "ellipsis")
                        .accessibilityLabel("More patch actions")
                        .help("More patch actions")
                }
                .menuIndicator(.hidden)
                .mgfGlassButton()
                .fixedSize()
                .disabled(model.busy)
            }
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
            VStack(alignment: .leading, spacing: 8) {
                Text("Supported Patches").font(.title2.bold())
                TextField("Search patches", text: $search).textFieldStyle(.roundedBorder)
            }
            .padding(12)
            .mgfGlassSurface()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    ForEach(games.filter { search.isEmpty || ($0.name + " " + $0.why).localizedCaseInsensitiveContains(search) }) { game in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(game.name).font(.headline)
                            Text(game.symptom).foregroundStyle(.secondary)
                            Text(game.why)
                            Text("Requires: " + (game.requirementNote ?? "No additional requirements listed.")).font(.caption)
                            if !game.aboutTesting.isEmpty { Text(game.aboutTesting.trimmingCharacters(in: .whitespacesAndNewlines)).font(.caption).foregroundStyle(.secondary) }
                            if game.instructions != nil {
                                Button("Special instructions…") { instructionsFor = game }
                                    .mgfGlassButton()
                            }
                        }
                        Divider()
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .mgfGlassButton(prominent: true)
                    .keyboardShortcut(.cancelAction)
            }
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
