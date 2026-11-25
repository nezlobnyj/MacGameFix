// Central window view model: shared state, settings serialization, and catalog loading.
//
// Part of MacGameFix -- https://github.com/MathiasKowoll/MacGameFix
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Foundation
import SwiftUI

@MainActor
final class Model: ObservableObject {
    @Published var hits: [Hit] = [] {
        didSet { hitsByID = Dictionary(hits.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }) }
    }
    private(set) var hitsByID: [String: Hit] = [:]
    @Published var libraryEntries: [LibraryEntry] = []
    @Published var libraries: [URL] = []
    @Published var log: [String] = []
    @Published var busy = false {
        didSet {
            WindowApp.busy = busy
            if !busy {
                if scanWaits {
                    scanWaits = false
                    Task { @MainActor in self.scan() }
                } else if scanEngineWaits {
                    scanEngineWaits = false
                    Task { @MainActor in self.scanEngine() }
                }
            }
        }
    }
    var scanWaits = false
    var scanEngineWaits = false
    @Published var status = ""
    @Published var progress: Double?
    static let longInstall: TimeInterval = 30

    @Published var games: [Game] = []
    @Published var catalogVersion = 0
    @Published var settings = AutoSettings()
    @Published private(set) var settingsReady = false
    @Published var gameModeLine = ""
    @Published var gameModeStatus = GameMode.PolicyStatus()
    @Published var shaderLine = ""
    @Published var fansState = Fans.state()
    @Published var fansLine = Fans.lastLine()
    @Published var fansError = ""
    @Published var awdlStatus = "Checking helper…"
    @Published var awdlError = ""
    @Published var agentOn = LaunchAgent.enabled
    @Published var events: [AgentEvent] = []
    @Published var updateLine = ""
    @Published var lastLook: Date?
    @Published var waitingCatalog: Int?
    @Published var waitingModules: Int?
    @Published var waitingNotes = ""
    @Published var waitingModulesNotes = ""
    @Published var appOffer: AppUpdate.Offer?
    @Published var appReady: AppUpdate.Ready?
    @Published var appLooking = false
    @Published var appWorking = false
    @Published var appError = ""
    let appCannot = AppUpdate.whyNot()
    private var updateTimer: Timer?
    @Published var keptLines: [KeptLine] = []
    @Published var onlyReview = CommandLine.arguments.contains("--review")
    @Published var engineRows: [EngineRow] = []
    @Published var appManagementBlocked: [String] = []
    @Published var engineBuilds: [EngineBuild] = []
    @Published var pad = PadStore()
    @Published var padGames: [InstalledGame] = []
    @Published var localProfileNotes: [String: String] = [:]
    @Published var probeGames: [ProbeGame] = []
    @Published var probeFixes: [String: String] = [:]
    @Published var programsFolderPath = Libraries.programsFolder().path
    @Published var programsFolderExists = true
    @Published var bottleRoots: [URL] = []
    var cachedBottles: [URL] = []
    let padPresets = PadPresets.load()
    let padTester = PadTester()
    var padWritten = false
    var appManagementChecked = false
    @Published var modulesVersion = 0
    var resources = URL(fileURLWithPath: ".")
    var modulesDir = URL(fileURLWithPath: ".")

    let extraKey = Libraries.extraKey

    static let seenNotification = Notification.Name("io.github.macgamefix.seen")
    static let settingsNotification = Notification.Name("io.github.macgamefix.settings")

    var settingsTask: Task<Void, Never>?
    var settingsGeneration = 0
    @Published var settingsError: String?

    @discardableResult
    func mutateSettings(_ change: @Sendable @escaping (inout AutoSettings) -> Void,
                        then apply: (@MainActor () async -> Void)? = nil) -> Task<Void, Never> {
        let previous = settingsTask
        settingsGeneration += 1
        let generation = settingsGeneration
        let task = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            defer {
                if self.settingsGeneration == generation { self.settingsTask = nil }
            }
            do {
                self.settings = try await AutoSettings.updateAsync(change)
                await apply?()
            } catch {
                let message = "Settings could not be saved: \(error.localizedDescription)"
                self.settingsError = message
                self.logEvent(message)
                self.objectWillChange.send()
            }
        }
        settingsTask = task
        return task
    }

    init(startServices: Bool = true) {
        guard startServices else { return }
        Task {
            do { settings = try await AutoSettings.loadAsync() }
            catch {
                let message = "Settings could not be read: \(error.localizedDescription)"
                settingsError = message
                logEvent(message)
            }
            pad = (try? await FileLock.performIO { try PadStore.load() }) ?? PadStore()
            await startWindowServices()
            settingsReady = true
            scan()
        }
    }

    private func startWindowServices() async {
        AWDL.start()
        loadCatalog()
        refreshEvents()
        mutateSettings({ $0.seen = Date() }) {
            DistributedNotificationCenter.default().postNotificationName(Self.seenNotification, object: nil,
                                                                         deliverImmediately: true)
        }
        if agentOn, let me = Bundle.main.executablePath {
            await Task.detached {
                if LaunchAgent.isCurrent(executable: me) { LaunchAgent.start() }
                else { try? LaunchAgent.enable(executable: me) }
            }.value
        }
        if !updateChoicesAgree { setUpdateMode(updateMode) }
        lookForApp()
        updateTimer = Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.lookForApp()
                self?.refreshEvents()
            }
        }
    }

    /// The catalog in use: the bundle's, or a newer verified download.
    func loadCatalog() {
        let (dir, manifest) = Catalog.active()
        resources = dir
        games = Catalog.games(in: dir, testing: settings.testingFixes)
        let modules = Catalog.active(.modules)
        modulesDir = modules.dir
        engineBuilds = Engine.builds(in: modules.dir)
        modulesVersion = modules.manifest?.version ?? 0
        catalogVersion = manifest?.version ?? 0
        logEvent("Loaded catalog v\(catalogVersion) (\(games.count) fixes), Wine modules v\(modulesVersion).")
    }

    var extraFolders: [URL] {
        get { (UserDefaults.standard.stringArray(forKey: extraKey) ?? []).map { URL(fileURLWithPath: $0) } }
        set { UserDefaults.standard.set(newValue.map(\.path), forKey: extraKey) }
    }

    var selected: [Hit] { hits.filter { $0.selected && $0.selectable } }

    var behind: [Hit] {
        let listed = Set(games.map(\.name))
        return hits.filter { $0.state == .outdated && $0.blocker == nil && listed.contains($0.game.name) }
    }

    private static let logTimestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    func note(_ s: String) {
        log.append(s)
        if log.count > 2000 {
            log.removeFirst(log.count - 2000)
        }
    }

    func logEvent(_ s: String) {
        let ts = Self.logTimestampFormatter.string(from: Date())
        note("[\(ts)] \(s)")
    }
}
