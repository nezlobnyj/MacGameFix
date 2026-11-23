// Main window scene, app lifetime coordination, and top-level tab container.
//
// Part of MacGameFix -- https://github.com/MathiasKowoll/MacGameFix
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import SwiftUI

struct ContentView: View {
    @StateObject private var model = Model()
    @State private var windowSize = CGSize.zero

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.hasBanner { UpdateBanner(model: model) }
            if !model.behind.isEmpty { FixesBanner(model: model) }
            TabView {
                GamesView(model: model).padding(.top, 6)
                    .tabItem { Text("Games") }
                EngineView(model: model).padding(.top, 6)
                    .tabItem { Text("Improvements") }
                ControllersView(model: model).padding(.top, 6)
                    .tabItem { Text("Game Feel") }
                ReportView(model: model).padding(.top, 6)
                    .tabItem { Text("Report") }
                SettingsView(model: model).padding(.top, 6)
                    .tabItem { Text("Settings") }
            }
        }
        .padding(16)
        .frame(minWidth: 720, minHeight: 460)
        .onGeometryChange(for: CGSize.self, of: { $0.size }) { windowSize = $0 }
        .environment(\.windowSize, windowSize)
        .disabled(!model.settingsReady)
        .alert("Settings Error", isPresented: Binding(
            get: { model.settingsError != nil },
            set: { if !$0 { model.settingsError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.settingsError ?? "")
        }
    }
}

@MainActor
enum AppLifetime {
    static let quitNotification = Notification.Name("io.github.macgamefix.quit-all")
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
            if !busy && quitWaiting {
                quitWaiting = false
                if quitAllWhenDone && !AppLifetime.relaunching { AppLifetime.quitPeers() }
                NSApp.reply(toApplicationShouldTerminate: true)
            }
        }
    }
    private static var quitWaiting = false
    private static var closingLastWindow = false
    private static var quitAllWhenDone = false
    private let startedAt = Date()

    func applicationDidFinishLaunching(_ notification: Notification) {
        let start = startedAt
        DistributedNotificationCenter.default().addObserver(forName: AppLifetime.quitNotification, object: nil,
                                                            queue: .main) { note in
            MainActor.assumeIsolated {
                guard AppLifetime.shouldHonorQuitNotification(note, processStartedAt: start) else { return }
                AppLifetime.quitting = true
                NSApp.terminate(nil)
            }
        }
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

struct MacGameFixApp: App {
    @NSApplicationDelegateAdaptor(WindowApp.self) private var delegate

    var body: some Scene {
        WindowGroup("MacGameFix") { ContentView() }
            .defaultSize(width: 1080, height: 760)
            .windowResizability(.contentMinSize)
    }
}
