// Main window scene, app lifetime coordination, and top-level tab container.
//
// Part of MacGameFix -- https://github.com/MathiasKowoll/MacGameFix
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import SwiftUI

enum SidebarSection: String, CaseIterable, Identifiable, Hashable {
    case games
    case recomp
    case graphics
    case systemPower
    case controllers
    case runners
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .games: return "Games"
        case .recomp: return "Recomp"
        case .graphics: return "FSR 4"
        case .systemPower: return "System & Power"
        case .controllers: return "Controllers"
        case .runners: return "Runners & Patches"
        case .settings: return "Settings & Logs"
        }
    }

    var symbol: String {
        switch self {
        case .games: return "square.grid.2x2"
        case .recomp: return "cpu"
        case .graphics: return "sparkles"
        case .systemPower: return "gauge.with.dots.needle.67percent"
        case .controllers: return "gamecontroller"
        case .runners: return "shippingbox"
        case .settings: return "gearshape"
        }
    }
}

struct ContentView: View {
    @StateObject private var model = Model()
    @State private var selection: SidebarSection? = .games
    @State private var windowSize = CGSize.zero

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Section("Library") {
                    sidebarRow(.games, badge: model.libraryEntries.isEmpty ? nil : "\(model.libraryEntries.count)")
                    sidebarRow(.recomp)
                }
                Section("Performance") {
                    sidebarRow(.graphics, activeDot: model.fsr4LiveActive ? .green : (model.settings.fsr4 ? .accentColor : nil))
                    sidebarRow(.systemPower, activeDot: (model.settings.gameMode || model.settings.suppressAWDL || model.fansState != .absent || model.settings.backgroundLimit) ? .accentColor : nil)
                    sidebarRow(.controllers)
                }
                Section("Runtime") {
                    let behind = model.engineRows.filter { model.engineBehind($0) }.count
                    sidebarRow(.runners, badge: behind > 0 ? "\(behind)" : nil)
                }
                Section("App") {
                    sidebarRow(.settings, badge: model.hasBanner ? "!" : nil)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 180, ideal: 205, max: 240)
        } detail: {
            VStack(alignment: .leading, spacing: 0) {
                if model.hasBanner || !model.behind.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        if model.hasBanner { UpdateBanner(model: model) }
                        if !model.behind.isEmpty { FixesBanner(model: model) }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .padding(.bottom, 6)
                }
                detailView
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 900, minHeight: 540)
        .onGeometryChange(for: CGSize.self, of: { $0.size }) { windowSize = $0 }
        .environment(\.windowSize, windowSize)
        .environment(\.liquidGlass, model.settings.liquidGlass)
        .disabled(!model.settingsReady)
        .task {
            while !Task.isCancelled {
                if model.settingsReady {
                    let fans = Fans.lastLine()
                    if model.fansLine != fans { model.fansLine = fans }
                    let awdl = AWDL.status
                    if model.awdlStatus != awdl { model.awdlStatus = awdl }
                    if model.settings.fsr4 || model.fsr4ObservedPID > 0 {
                        model.refreshFSR4LiveStatus()
                    }
                }
                do { try await Task.sleep(for: .seconds(2)) } catch { break }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .mgfOpenSettings)) { _ in
            selection = .settings
        }
        .onReceive(NotificationCenter.default.publisher(for: .mgfOpenReview)) { _ in
            selection = .games
            model.onlyReview = true
        }
        .alert("Settings Error", isPresented: Binding(
            get: { model.settingsError != nil },
            set: { if !$0 { model.settingsError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.settingsError ?? "")
        }
    }

    @ViewBuilder
    private func sidebarRow(_ section: SidebarSection, badge: String? = nil, activeDot: Color? = nil) -> some View {
        HStack {
            Label(section.title, systemImage: section.symbol)
            Spacer()
            if let activeDot {
                Circle().fill(activeDot).frame(width: 7, height: 7)
                    .accessibilityLabel(activeDot == .green ? "Active live" : "Enabled")
            }
            if let badge {
                Text(badge)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(.quaternary, in: Capsule())
            }
        }
        .tag(section)
    }

    @ViewBuilder
    private var detailView: some View {
        switch selection ?? .games {
        case .games:
            GamesView(model: model)
        case .recomp:
            RecompView(model: model)
        case .graphics:
            GraphicsView(model: model)
        case .systemPower:
            SystemPowerView(model: model)
        case .controllers:
            ControllersView(model: model)
        case .runners:
            RunnersView(model: model)
        case .settings:
            SettingsView(model: model)
        }
    }
}

@MainActor
enum AppLifetime {
    static var quitNotification: Notification.Name { Notification.Name("\(Paths.bundleID).quit-all") }
    static var openWindowNotification: Notification.Name { Notification.Name("\(Paths.bundleID).open-window") }
    static let instanceGeneration = UUID().uuidString
    static var quitting = false
    /// True during `AppUpdate.relaunch` so the exiting old window never broadcasts
    /// `quit-all` to a newly bootstrapped `MenuBarAgent`.
    static var relaunching = false

    static func quitPeers() {
        guard !quitting && !relaunching else { return }
        quitting = true
        DistributedNotificationCenter.default().postNotificationName(
            quitNotification,
            object: nil,
            userInfo: [
                "senderPID": Int(ProcessInfo.processInfo.processIdentifier),
                "generation": instanceGeneration,
                "sentAt": Date().timeIntervalSince1970,
                "version": Catalog.appVersion,
            ],
            deliverImmediately: true
        )
    }

    static func listenForPeerQuit(processStartedAt: Date) {
        DistributedNotificationCenter.default().addObserver(forName: quitNotification, object: nil, queue: .main) { note in
            MainActor.assumeIsolated {
                guard shouldHonorQuitNotification(note, processStartedAt: processStartedAt) else { return }
                quitting = true
                NSApp.terminate(nil)
            }
        }
    }

    static func shouldHonorQuitNotification(_ notification: Notification, processStartedAt: Date) -> Bool {
        guard !relaunching else { return false }
        let info = notification.userInfo
        if let senderPID = info?["senderPID"] as? Int,
           senderPID == Int(ProcessInfo.processInfo.processIdentifier) {
            return false
        }
        if let generation = info?["generation"] as? String,
           generation == instanceGeneration {
            return false
        }
        if let sentAt = info?["sentAt"] as? TimeInterval,
           sentAt < processStartedAt.timeIntervalSince1970 {
            return false
        }
        return true
    }
}

@MainActor
final class WindowApp: NSObject, NSApplicationDelegate {
    static var busy = false {
        didSet {
            if !busy {
                MenuBarAgent.shared?.notifyWindowIdle()
                if quitWaiting {
                    quitWaiting = false
                    if quitAllWhenDone { AppLifetime.quitPeers() }
                    NSApp.reply(toApplicationShouldTerminate: true)
                }
            }
        }
    }
    private static var quitWaiting = false
    private static var closingLastWindow = false
    private static var quitAllWhenDone = false
    private let startedAt = Date()

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppLifetime.listenForPeerQuit(processStartedAt: startedAt)
        BackgroundLimit.startFrontmostTracking()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        Self.closingLastWindow = true
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let windowClose = Self.closingLastWindow
        Self.closingLastWindow = false
        let notifyPeers = !windowClose && !AppLifetime.relaunching
        guard Self.busy else {
            if notifyPeers { AppLifetime.quitPeers() }
            return .terminateNow
        }
        Self.quitAllWhenDone = Self.quitAllWhenDone || notifyPeers
        Self.quitWaiting = true
        return .terminateLater
    }
}

extension Notification.Name {
    static let mgfOpenSettings = Notification.Name("io.github.macgamefix.open-settings")
    static let mgfOpenReview = Notification.Name("io.github.macgamefix.open-review")
}

struct MacGameFixApp: App {
    @NSApplicationDelegateAdaptor(WindowApp.self) private var delegate

    var body: some Scene {
        WindowGroup("MacGameFix") { ContentView() }
            .defaultSize(width: 1080, height: 760)
            .windowResizability(.contentMinSize)
            .commands {
                CommandGroup(replacing: .appSettings) {
                    Button("Settings…") {
                        NotificationCenter.default.post(name: .mgfOpenSettings, object: nil)
                    }
                    .keyboardShortcut(",", modifiers: .command)
                }
            }
    }
}
