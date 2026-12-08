// Part of MacGameFix -- https://github.com/MathiasKowoll/MacGameFix
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

/// The port's section in the Recomp tab: where the game and the sources are, the build, and Play.
struct NativePortSection: View {
    @ObservedObject var port: NativePort
    let extra: [URL]

    var body: some View {
        Section {
            LabeledContent("Game") {
                Text(port.game?.deletingLastPathComponent().path ?? "Not found in a Steam library. Install the Mac version from Steam.")
                    .foregroundStyle(port.game == nil ? .secondary : .primary)
                    .lineLimit(1).truncationMode(.middle)
            }
            LabeledContent("Sources") {
                HStack {
                    Text(port.sources?.path ?? "Not found")
                        .foregroundStyle(port.sources == nil ? .secondary : .primary)
                        .lineLimit(1).truncationMode(.middle)
                    MGFGlassGroup(spacing: 8) {
                        HStack(spacing: 8) {
                            // Sources the user keeps elsewhere are theirs to update: the button is for the downloaded
                            // ones, and only while it could bring something.
                            if port.sources == nil || (port.usesDownloads && port.updateBrings) {
                                Button(port.sources == nil ? "Get Sources" : "Update") { port.getSources() }
                                    .mgfGlassButton()
                                    .controlSize(.small).disabled(port.building)
                                    .help("Downloads the port's sources from GitHub, or brings the downloaded ones up to date, in MacGameFix's own folder in Application Support.")
                            }
                            Button("Choose…") { port.chooseSources() }
                                .mgfGlassButton()
                                .controlSize(.small).disabled(port.building)
                        }
                    }
                }
            }
            if port.building {
                HStack {
                    ProgressView(value: port.progress ?? 0).frame(width: 160)
                    Text(port.step).font(.caption).foregroundStyle(.secondary)
                }
            }
            if !port.note.isEmpty && port.failure.isEmpty {
                Text(port.note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if !port.failure.isEmpty {
                Label(port.failure, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            HStack {
                if port.built {
                    // The build leaves a launcher in the place of the game's program, so Steam
                    // needs nothing set. A launch option left from another runner breaks it:
                    // Steam for Mac runs its first word as the program (OS Error 260).
                    Text(port.config.launcherNote)
                        .font(.caption).foregroundStyle(.secondary)
                        .help("The build puts a small launcher where the game's program was and keeps the original beside it. Verify Integrity in Steam puts the original back: build again after it.")
                }
                Spacer()
                MGFGlassGroup(spacing: 8) {
                    HStack(spacing: 8) {
                        Button(port.built ? "Build Again" : "Build") { port.build() }
                            .mgfGlassButton(prominent: !port.built)
                            .help("Translates the game's own program and compiles it on this Mac. The first time takes several minutes; after an update of the sources, only what changed.")
                            .disabled(port.building || port.game == nil || port.sources == nil)
                        if port.built && port.config.playScript == nil && !port.inSteam {
                            Button("Add to Steam") { port.addToSteam() }
                                .mgfGlassButton()
                                .disabled(port.building)
                                .help("Adds the built app to Steam's library as a non-Steam game, so Steam starts it, counts the "
                                      + "time and shows its overlay. Quit Steam first.")
                        }
                        Button("Play") { port.play() }
                            .mgfGlassButton(prominent: port.built)
                            .keyboardShortcut(port.built ? .defaultAction : nil)
                            .disabled(port.building || !port.built)
                            .help(port.inSteam ? "Starts the port through Steam, where it is a non-Steam game." : "Starts the port.")
                    }
                }
            }
        } header: {
            HStack(alignment: .firstTextBaseline) {
                ImprovementHeader(symbol: "cpu", title: port.config.title, summary: port.config.summary)
                Text(port.state).font(.caption).foregroundStyle(.secondary).textCase(nil)
            }
        } footer: {
            Text(port.config.footer)
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { if !port.building { port.look(extra: extra) } }
    }
}

/// Native: the games MacGameFix builds for this Mac from the owner's own copy, one section each.
/// They need no CrossOver, which is why they are not in Improvements.
struct NativeBuildsView: View {
    @ObservedObject var model: Model
    @StateObject private var installers = NativeInstallersModel()

    var body: some View {
        Form {
            Section {
                HStack {
                    Text("Games built for Apple silicon on this Mac, from the copy you own. They run without CrossOver. "
                         + "MacGameFix carries nothing of any game: it gets the port's sources, builds, and starts what it built.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    // The tab looked when it appeared; what was built or installed since shows with this.
                    Button("Look Again") {
                        for port in [NativePort.batman, NativePort.bioshock] where !port.building { port.look(extra: model.extraFolders) }
                        installers.refresh(extra: model.extraFolders)
                    }
                    .mgfGlassButton()
                    .help("Looks again for each game, its sources and what was built or installed.")
                }
                .padding(10)
                .mgfGlassSurface()
            }
            NativePortSection(port: NativePort.batman, extra: model.extraFolders)
            NativePortSection(port: NativePort.bioshock, extra: model.extraFolders)
            NativeInstallersView(model: installers, extra: model.extraFolders)
        }
        .formStyle(.grouped)
        .onAppear { installers.refresh(extra: model.extraFolders) }
    }
}

struct NativeInstallerSection: View {
    let port: NativeInstallers.Port
    @ObservedObject var model: NativeInstallersModel
    let extra: [URL]

    private var state: NativeInstallers.State { model.states[port.id] ?? .notInstalled }

    private var count: String {
        switch state {
        case .installing: return "Installing…"
        case .notInstalled: return "Not installed"
        case .installed(let version): return version.map { "Installed \($0)" } ?? "Installed"
        case .update(_, let to): return "\(to) to install"
        }
    }

    private var action: String {
        switch state {
        case .installing: return "Installing…"
        case .notInstalled: return "Install \(port.version)…"
        case .installed(let version): return version == nil ? "Install \(port.version)…" : "Install Again…"
        case .update(_, let to): return "Update to \(to)…"
        }
    }

    var body: some View {
        Section {
            LabeledContent("Your copy") {
                Text(model.games[port.id]?.path ?? "Not in a Steam library; its installer also looks in CrossOver's and GOG's folders")
                    .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            HStack {
                if let url = URL(string: port.page) { Link("By \(port.by)", destination: url).font(.caption) }
                Spacer()
                MGFGlassGroup(spacing: 8) {
                    HStack(spacing: 8) {
                        Button(action) { model.install(port, extra: extra) }
                            .mgfGlassButton(prominent: state == .notInstalled)
                            .disabled(model.busy != nil || state == .installing)
                            .help("Downloads the installer of this port's latest release, checks it is the file that release lists, "
                                  + "and opens it. The installer is \(port.by)'s.")
                        if state != .notInstalled && state != .installing {
                            if !model.inSteam.contains(port.id) {
                                Button("Add to Steam") { model.addToSteam(port, extra: extra) }
                                    .mgfGlassButton()
                                    .help("Adds the port to Steam's library as a non-Steam game, so Steam starts it, counts the time "
                                          + "and shows its overlay. Quit Steam first.")
                            }
                            Button("Play") { NativeInstallers.play(port) }
                                .mgfGlassButton(prominent: true)
                                .help(model.inSteam.contains(port.id) ? "Starts the port through Steam, where it is a non-Steam game."
                                      : "Opens the port's app.")
                        }
                    }
                }
            }
            if let line = model.lines[port.id] {
                Text(line).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            HStack(alignment: .firstTextBaseline) {
                ImprovementHeader(symbol: "shippingbox", title: port.title, summary: port.summary)
                Text(count).font(.caption).foregroundStyle(.secondary).textCase(nil)
            }
        }
    }
}

/// The ports with their own installer, under the ones MacGameFix builds. The tab that holds this
/// owns the model and reads the catalog when it appears: while there is no port to show, this view
/// is empty, and SwiftUI never tells an empty view that it appeared, so a refresh asked for here
/// never ran and the five ports never showed (found in the running app on 2026-11-28).
struct NativeInstallersView: View {
    @ObservedObject var model: NativeInstallersModel
    let extra: [URL]

    var body: some View {
        Group {
            if !model.ports.isEmpty {
                Section {
                    HStack {
                        Text("Ports that come with their own installer. MacGameFix downloads the one in the port's latest "
                             + "release on GitHub, checks it is the file that release lists, and opens it; the installer finds "
                             + "your Windows copy of the game and builds the port on this Mac.")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .mgfGlassSurface()
                }
                ForEach(model.ports) { port in
                    NativeInstallerSection(port: port, model: model, extra: extra)
                }
            }
        }
    }
}

/// Top-level Recomp sidebar view hosting static recompilation ports and their installers.
struct RecompView: View {
    @ObservedObject var model: Model
    @StateObject private var installers = NativeInstallersModel()

    private var extraFolders: [URL] {
        (UserDefaults.standard.stringArray(forKey: model.extraKey) ?? []).map { URL(fileURLWithPath: $0) }
    }

    var body: some View {
        Form {
            NativePortSection(port: NativePort.batman, extra: extraFolders)
            NativePortSection(port: NativePort.bioshock, extra: extraFolders)
            NativeInstallersView(model: installers, extra: extraFolders)
        }
        .formStyle(.grouped)
        .onAppear {
            installers.refresh(extra: extraFolders)
        }
    }
}
