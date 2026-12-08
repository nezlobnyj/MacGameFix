// Settings tab: menu bar agent, updates, testing fixes, folders, and log.
//
// Part of MacGameFix -- https://github.com/MathiasKowoll/MacGameFix
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: Model
    @State private var showingReport = false
    @State private var reportTarget: ProbeGame?

    var body: some View {
        Form {
            Section("Appearance") {
                Toggle("Liquid Glass", isOn: Binding(
                    get: { model.settings.liquidGlass },
                    set: { on in model.mutateSettings { $0.liquidGlass = on } }))
                    .help("Uses macOS 27 Liquid Glass surfaces, pills, and controls across the window. Turn off for classic macOS controls.")
            }

            Section("Background") {
                Toggle("Run from the menu bar", isOn: Binding(get: { model.agentOn }, set: { model.setAgent($0) }))
                    .help("MacGameFix starts when you log in and stays in the menu bar. Every two minutes it puts "
                          + "back the fix of a game marked “Keep it applied” after Steam updates or verifies it, "
                          + "once the game is closed.")
                Toggle("Show the controller's battery", isOn: Binding(get: { model.settings.padBattery },
                                                                      set: { model.setPadBattery($0) }))
                    .disabled(!model.agentOn)
                    .help("Beside the raccoon in the menu bar: a gamepad and the battery left in a connected "
                          + "controller, the lowest if there are several. The menu lists each one.")
                Picker("Icon", selection: Binding(get: { model.settings.batteryIcon }, set: { model.setBatteryIcon($0) })) {
                    Text("Raccoon and gamepad").tag("raccoon")
                    Text("Gamepad").tag("gamepad")
                    Text("Battery only").tag("none")
                }
                .disabled(!model.agentOn || !model.settings.padBattery)
                .help("What stands beside the battery in the menu bar. With no controller connected, the gamepad "
                      + "stays if it is chosen; otherwise the raccoon shows.")
                ForEach(model.keptLines.filter { $0.word == "Folder not found" }, id: \.key) { line in
                    LabeledContent {
                        Button("Stop Keeping It") { model.forget(line) }
                    } label: {
                        Text("\(line.name): folder gone").foregroundStyle(.orange)
                    }
                }
            }

            Section {
                Picker("Updates", selection: Binding(get: { model.updateMode }, set: { model.setUpdateMode($0) })) {
                    ForEach(Model.UpdateMode.allCases) { Text($0.label).tag($0) }
                }
                .help("MacGameFix, its game fixes, its Wine modules and its NotProton plugins, looked for "
                      + "\(model.settings.updateWords). Automatic takes the fixes, the modules and the plugins as "
                      + "they come and downloads a new MacGameFix, which starts when you "
                      + "choose Relaunch. “Ask first” tells you, and takes nothing until you choose Update. Off does "
                      + "not look.")
                LabeledContent {
                    Button("Check Now") { model.updateNow() }.disabled(model.busy)
                        .help("Looks now, and takes what is new: the fixes, the Wine modules, the NotProton plugins and MacGameFix itself.")
                } label: {
                    Text(verbatim: "MacGameFix \(Catalog.appVersion)")
                    Text(verbatim: model.catalogLines)
                }
                .help("The MacGameFix that is running and the three catalogs in use. A catalog's version is the moment "
                      + "it was made: the number a release's notes and a report name it by.")
                if model.updateMode == .off {
                    LabeledContent("Looks for updates") { Text(verbatim: UpdateWords.raised(model.looksEvery)) }
                } else {
                    Picker("Looks for updates", selection: Binding(get: { max(10, model.settings.updateMinutes) },
                                                                   set: { model.setUpdateMinutes($0) })) {
                        ForEach(model.updateIntervals, id: \.self) { minutes in
                            Text(verbatim: UpdateWords.raised(AutoSettings.words(minutes))).tag(minutes)
                        }
                    }
                    .help("How often MacGameFix asks whether anything is new: the app, the fixes, the Wine modules and "
                          + "the NotProton plugins are asked about together. What is found is taken or told as the choice above says.")
                }
                LabeledContent("Last looked") { Text(verbatim: UpdateWords.looked(model.lastLook)) }
                    .help("When MacGameFix last asked whether anything is new, from the menu bar or from this window.")
                if model.hasBanner {
                    Text(verbatim: model.noticeLine).font(.caption).foregroundStyle(.orange)
                } else if !model.updateLine.isEmpty {
                    Text(model.updateLine).font(.caption).foregroundStyle(.secondary)
                }
            } header: {
                Text("Updates")
            } footer: {
                Text("One update brings everything: MacGameFix, the game fixes, the Wine modules and the NotProton plugins.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Toggle("Show fixes being tested", isOn: Binding(get: { model.settings.testingFixes },
                                                               set: { model.setTestingFixes($0) }))
                    .help("Games also lists the fixes nobody has validated yet, marked Testing. Install one only "
                          + "to try it, and say how it went with It Works… or Report.")
            } header: {
                Text("Testing")
            } footer: {
                Text("A fix being tested has not been played by MacGameFix yet. It joins the others once it has been.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            if !model.events.isEmpty {
                Section("Recent") {
                    ForEach(model.events.prefix(5)) { e in
                        HStack(alignment: .firstTextBaseline) {
                            Text(e.game.isEmpty ? e.message : "\(e.game): \(e.message)")
                                .foregroundStyle(e.failed ? .orange : .primary)
                                .lineLimit(2)
                            Spacer()
                            Text(e.date.formatted(date: .abbreviated, time: .omitted)).foregroundStyle(.secondary)
                            if let r = e.report, let url = URL(string: r) {
                                Button("Report…") { NSWorkspace.shared.open(url) }
                            }
                        }
                        .font(.caption)
                    }
                }
            }

            Section {
                DisclosureGroup("Folders searched (\(model.libraries.count))") {
                    ForEach(model.libraries, id: \.self) { lib in
                        HStack {
                            Text(lib.path).font(.caption).lineLimit(1).truncationMode(.middle).help(lib.path)
                            Spacer()
                            if model.extraFolders.contains(lib) {
                                Button("Remove") { model.removeExtra(lib) }.font(.caption).disabled(model.busy)
                            }
                        }
                    }
                }
                Button("Add Folder…") { model.addFolder() }.disabled(model.busy)
            } header: {
                Text("Games")
            }

            Section("CrossOver integration") {
                Text("Programs: " + model.programsFolderPath).font(.caption).textSelection(.enabled)
                ForEach(model.bottleRoots, id: \.path) { root in
                    Text("Bottles: " + root.path).font(.caption).textSelection(.enabled)
                }
                Text("Locations follow CrossOver’s System Integration preferences. Use Scan after changing them.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Diagnostics & Logs") {
                LabeledContent("Tools") {
                    HStack(spacing: 8) {
                        Button("Report a Game Issue…") { showingReport = true }
                        Button("FSR 4 Log") { model.openFSR4ActivityLog() }
                        Button("FSR 4 Hook Log") { model.openFSR4HookLog() }
                            .disabled(FSR4.resolvedRoot(configured: model.settings.fsr4Root) == nil)
                    }
                    .controlSize(.small)
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Activity Log (\(model.log.count))").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Button("Copy") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(model.log.joined(separator: "\n"), forType: .string)
                        }
                        .disabled(model.log.isEmpty)
                        Button("Clear") { model.log.removeAll() }
                            .disabled(model.log.isEmpty)
                    }
                    .controlSize(.small)
                    ScrollView {
                        if model.log.isEmpty {
                            Text("No log entries yet.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            Text(model.log.joined(separator: "\n"))
                                .font(.system(.caption, design: .monospaced))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                    }
                    .frame(height: 180)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            if model.engineRows.isEmpty { model.scanEngine() }
            model.refreshEvents()
        }
        .sheet(isPresented: $showingReport, onDismiss: { reportTarget = nil }) {
            if let target = reportTarget {
                VStack(spacing: 0) {
                    HStack {
                        Button {
                            reportTarget = nil
                        } label: {
                            Label("All Games", systemImage: "chevron.left")
                        }
                        .buttonStyle(.borderless)
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    ReportSheet(game: target, model: model)
                }
            } else {
                VStack(spacing: 0) {
                    ReportView(model: model) { selected in
                        reportTarget = selected
                    }
                    .padding(.horizontal, 16)
                    Divider()
                    HStack {
                        Spacer()
                        Button("Cancel") { showingReport = false }.keyboardShortcut(.cancelAction)
                    }
                    .padding(12)
                }
                .frame(width: 760, height: 560)
            }
        }
    }
}
