// Game Feel tab: per-game and global controller options, trigger effects, and haptics.
//
// Part of MacGameFix -- https://github.com/MathiasKowoll/MacGameFix
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

struct ControllersView: View {
    @ObservedObject var model: Model
    @State private var search = ""
    @State private var page = 0
    @State private var selection: InstalledGame.ID?
    @State private var editing: InstalledGame?
    @State private var global = false
    @AppStorage("gameFeelPerPage") private var perPage = 15

    private var filtered: [InstalledGame] {
        guard !search.isEmpty else { return model.padGames }
        return model.padGames.filter { $0.name.localizedCaseInsensitiveContains(search) || $0.appid == search }
    }
    private var pages: Int { max(1, (filtered.count + perPage - 1) / perPage) }
    private var shown: [InstalledGame] { Array(filtered.dropFirst(min(page, pages - 1) * perPage).prefix(perPage)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !model.padAvailable {
                Text("Install the DualSense controllers module in Runners & Patches to apply these settings to CrossOver games.")
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .mgfGlassSurface(tint: .orange)
            }
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Every game").font(.headline)
                    Text(model.pad.defaults.summary.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer()
                Button("Default Settings…") { global = true }
                    .mgfGlassButton(prominent: true)
                    .help("Default DualSense settings, haptics strength, and trigger effects with 30-second live test.")
            }
            .padding(12)
            .mgfGlassSurface()
            .padding(.top, 8)
            Divider()

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Per-game overrides").font(.headline)
                    TextField("Search", text: $search).textFieldStyle(.roundedBorder).frame(maxWidth: 240)
                    Spacer()
                    MGFGlassGroup(spacing: 8) {
                        HStack(spacing: 8) {
                            Button("Rescan") { model.scanPad() }
                                .mgfGlassButton()
                            Button("Export…") { model.exportPad() }
                                .mgfGlassButton()
                                .help("Export controller profiles without paths or account details.")
                            Button("Configure…") {
                                if let id = selection, let game = model.padGames.first(where: { $0.id == id }) {
                                    editing = game
                                }
                            }
                            .mgfGlassButton(prominent: true)
                            .disabled(selection == nil)
                        }
                    }
                }
                .padding(10)
                .mgfGlassSurface()
                Table(shown, selection: $selection) {
                    TableColumn("Game") { game in
                        GameNameCell(game: game, customized: !ownOptions(game).isEmpty)
                            .padding(.vertical, 2)
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) { editing = game }
                    }
                    TableColumn("Settings") { game in
                        VStack(alignment: .leading) {
                            Text(settings(game))
                            if let note = model.localProfileNotes[game.appid] { Text(note).font(.caption) }
                        }.foregroundStyle(.secondary)
                    }
                    TableColumn("Seen") { game in Text(seen(game)).foregroundStyle(.secondary) }
                }
                PaginatedListFooter(
                    totalCount: model.padGames.count,
                    filteredCount: filtered.count,
                    emptyLabel: "No game found. Add a CrossOver shortcut in ~/Applications/CrossOver.",
                    noMatchLabel: "No game matches.",
                    page: $page,
                    perPage: $perPage,
                    pages: pages,
                    perPageHelp: "How many games a page shows."
                )
            }
            .padding(.bottom, 8)
        }
        .padding(.horizontal, 16)
        .sheet(item: $editing, onDismiss: { selection = nil; model.refreshPerGameStates() }) { game in PadGameSheet(game: game, model: model) }
        .sheet(isPresented: $global) { PadGlobalSheet(model: model) }
        .onChange(of: search) { _, _ in page = 0 }
        .onChange(of: perPage) { _, _ in page = 0 }
        .onAppear { if model.padGames.isEmpty { model.scanPad() } }
    }

    private func ownOptions(_ game: InstalledGame) -> PadOptions { model.pad.games[game.appid]?.options ?? PadOptions() }

    private func settings(_ game: InstalledGame) -> String {
        let changes = model.pad.effective(game.appid, presets: model.padPresets).differences(from: model.pad.defaults)
        guard !changes.isEmpty else { return "As every game" }
        return changes.summary.joined(separator: ", ") + (ownOptions(game).isEmpty ? " (suggested)" : "")
    }

    private func seen(_ game: InstalledGame) -> String {
        (model.pad.games[game.appid]?.seen.keys.sorted() ?? []).map(\.label).joined(separator: ", ")
    }
}

private let padGains: [Double] = [1, 1.5, 2, 2.5, 3]

struct PadOptionRows: View {
    let flag: (WritableKeyPath<PadOptions, Bool?>) -> Binding<Bool>
    let choice: (WritableKeyPath<PadOptions, String?>) -> Binding<String>
    let own: (PartialKeyPath<PadOptions>) -> Bool
    var perGame = false

    private var asDualShock4: Bool { perGame && flag(\.asDualShock4).wrappedValue }

    private func title(_ text: String, _ key: PartialKeyPath<PadOptions>) -> Text {
        own(key) ? Text(text).foregroundColor(.accentColor) : Text(text)
    }

    private func label(_ text: String, _ key: PartialKeyPath<PadOptions>, _ about: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            title(text, key)
            Text(about).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var xinputChoice: Binding<String> {
        guard asDualShock4 else { return choice(\.xinput) }
        let rumble = flag(\.ds4XInputRumble)
        return Binding(get: { rumble.wrappedValue ? "rumble" : "off" },
                       set: { rumble.wrappedValue = $0 == "rumble" })
    }

    private var xinputAbout: String {
        if asDualShock4 {
            return xinputChoice.wrappedValue == "rumble"
                ? "Routes XInput rumble to motors while presenting a DualShock 4."
                : "XInput receives nothing; game uses native DualShock 4 rumble."
        }
        switch choice(\.xinput).wrappedValue {
        case "rumble": return "Routes XInput rumble to motors while keeping DualSense identity."
        case "pad": return "Exposes the pad as XInput with PlayStation prompts and triggers (turn Steam Input off)."
        default: return "XInput receives nothing from the pad."
        }
    }

    var body: some View {
        Toggle(isOn: asDualShock4 ? .constant(true) : flag(\.bluetoothAsCable)) {
            label("Bluetooth as a cable", \.bluetoothAsCable,
                  asDualShock4 ? "Always on while emulating a DualShock 4."
                  : "Enables wired haptics and adaptive triggers over Bluetooth.")
        }
        .disabled(asDualShock4)
        Toggle(isOn: flag(\.fullMotorPower)) {
            label("Full motor power on the Edge", \.fullMotorPower,
                  "Claims full motor power on DualSense Edge (matches standard DualSense).")
        }
        Toggle(isOn: asDualShock4 ? .constant(false) : flag(\.edgeAsDualSense)) {
            label("Show Edge as standard DualSense", \.edgeAsDualSense,
                  asDualShock4 ? "Off while emulating a DualShock 4."
                  : "For games whose Sony SDK does not recognize the DualSense Edge.")
        }
        .disabled(asDualShock4)
        if perGame {
            Toggle(isOn: flag(\.asDualShock4)) {
                label("Show pad as DualShock 4", \.asDualShock4,
                      "For games that only support a PS4 controller (wired over Bluetooth too).")
            }
        }
        Picker(selection: xinputChoice) {
            Text("Off").tag("off")
            Text("Rumble on motors").tag("rumble")
            if !asDualShock4 { Text("Pad as XInput controller").tag("pad") }
        } label: { label("XInput", asDualShock4 ? \PadOptions.ds4XInputRumble : \PadOptions.xinput, xinputAbout) }
        Toggle(isOn: flag(\.rumbleHaptics)) {
            label("Rumble on haptic actuators", \.rumbleHaptics,
                  "Plays XInput motor rumble on haptic actuators over Bluetooth (65 Hz / 160 Hz).")
        }
    }
}

private let padTriggerNames = ["off": "Off", "resist": "Resist", "weapon": "Weapon", "slope": "Slope",
                                "vibrate": "Vibrate", "rumble": "Rumble with the motor", "recoil": "Recoil with the motor"]

private let padTriggerAbout: [String: (feel: String, suits: String, strength: String)] = [
    "off": ("Free, as the game leaves it.", "", ""),
    "resist": ("Even resistance from about a third of the way down to the end, like a stiff spring.",
               "A brake, or anything held down.", "4"),
    "weapon": ("Builds up from a third of the way and gives way with a click past the middle, like a gun's trigger.",
               "Shooting on R2, aiming on L2.", "7"),
    "slope": ("Light at first and firmer the further it goes.", "An accelerator, drawing a bow.", "8, at the end"),
    "vibrate": ("Buzzes at 25 Hz once pressed past the first fifth, whatever the game does.",
                "An engine, a tool.", "3"),
    "rumble": ("Vibrates at 40 Hz with the game's own rumble, and is still when the game is: R2 with the light "
               + "motor, L2 with the heavy one.", "An XInput game, to feel hits in the fingers.", "8, a cap"),
    "recoil": ("Stiffens with the game's own rumble and frees when it stops, so each shot or hit kicks back; "
               + "with whichever motor is the stronger.", "Shooting in an XInput game.", "8, a cap"),
]

private struct PadTriggerGuide: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("What each effect does").font(.headline)
            Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 8) {
                GridRow {
                    Text("Effect"); Text("How it feels"); Text("Suits"); Text("Default strength")
                }
                .font(.caption).foregroundStyle(.secondary)
                Divider().gridCellUnsizedAxes(.horizontal)
                ForEach(PadTrigger.effects, id: \.self) { e in
                    GridRow {
                        Text(padTriggerNames[e] ?? e).fontWeight(.medium)
                        Text(padTriggerAbout[e]?.feel ?? "").frame(width: 300, alignment: .leading)
                        Text(padTriggerAbout[e]?.suits ?? "").frame(width: 200, alignment: .leading)
                        Text(padTriggerAbout[e]?.strength ?? "")
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            Text("While the other is pressed: a second effect that replaces a trigger's own while the other "
                 + "trigger is held, a weapon on R2 while L2 aims, say. The other counts as pressed from about a sixth "
                 + "of its travel.")
                .font(.caption).foregroundStyle(.secondary).frame(width: 640, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            Text("Strength runs from 1, light, to 8, the pad's strongest; Default is each effect's own. The pad "
                 + "keeps an effect until something else is written: the Wine modules release the triggers when the "
                 + "game's Wine stops, or when the next game starts.")
                .font(.caption).foregroundStyle(.secondary).frame(width: 640, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
    }
}

struct PadTriggersSection<Footer: View>: View {
    let spec: (WritableKeyPath<PadOptions, String?>) -> Binding<String>
    let flag: (WritableKeyPath<PadOptions, Bool?>) -> Binding<Bool>
    let own: (PartialKeyPath<PadOptions>) -> Bool
    @ViewBuilder let footer: () -> Footer
    @State private var guide = false

    private func effect(_ key: WritableKeyPath<PadOptions, String?>) -> Binding<String> {
        let b = spec(key)
        return Binding(get: { PadTrigger(b.wrappedValue)?.effect ?? "off" },
                       set: { e in b.wrappedValue = PadTrigger(effect: e, strength: PadTrigger(b.wrappedValue)?.strength ?? 0).spec })
    }

    private func strength(_ key: WritableKeyPath<PadOptions, String?>) -> Binding<Int> {
        let b = spec(key)
        return Binding(get: { PadTrigger(b.wrappedValue)?.strength ?? 0 },
                       set: { n in b.wrappedValue = PadTrigger(effect: PadTrigger(b.wrappedValue)?.effect ?? "off", strength: n).spec })
    }

    private func row(_ label: String, _ key: WritableKeyPath<PadOptions, String?>, second: String? = nil) -> some View {
        GridRow {
            Text(label).foregroundStyle(second == nil ? .primary : .secondary)
            HStack(spacing: 6) {
                Picker("", selection: effect(key)) {
                    ForEach(PadTrigger.effects, id: \.self) { e in
                        Text(e == "off" && second != nil ? "The same as \(second!)" : padTriggerNames[e] ?? e).tag(e)
                    }
                }
                .labelsHidden()
                .fixedSize()
                Image(systemName: "circle.fill").font(.system(size: 6)).foregroundStyle(Color.accentColor)
                    .opacity(own(key) ? 1 : 0)
            }
            Picker("", selection: strength(key)) {
                Text("Default").tag(0)
                ForEach(1...8, id: \.self) { Text("\($0)").tag($0) }
            }
            .labelsHidden()
            .fixedSize()
            .disabled(effect(key).wrappedValue == "off")
        }
    }

    var body: some View {
        Section {
            Grid(alignment: .leading, horizontalSpacing: 28, verticalSpacing: 10) {
                GridRow {
                    Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                    Text("Effect").foregroundStyle(.secondary)
                    Text("Strength").foregroundStyle(.secondary)
                }
                row("R2", \.triggerR2)
                row("  while L2 is pressed", \.triggerR2WithL2, second: "R2")
                row("L2", \.triggerL2)
                row("  while R2 is pressed", \.triggerL2WithR2, second: "L2")
            }
            ForEach([("R2", \PadOptions.triggerR2, \PadOptions.triggerR2Replace),
                     ("L2", \PadOptions.triggerL2, \PadOptions.triggerL2Replace)], id: \.0) { label, key, replace in
                Toggle(isOn: flag(replace)) {
                    HStack(spacing: 6) {
                        Text("\(label): replace the game's own effect")
                        Image(systemName: "circle.fill").font(.system(size: 6)).foregroundStyle(Color.accentColor)
                            .opacity(own(replace) ? 1 : 0)
                    }
                }
                .disabled(effect(key).wrappedValue == "off")
                .help("When the game sets an effect of its own on \(label), the pad gets the one chosen above instead: "
                      + "on while the game's is on, off while it is off. A game that sets none keeps the chosen one "
                      + "throughout, as with this off.")
            }
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach([("R2", \PadOptions.triggerR2), ("L2", \PadOptions.triggerL2)], id: \.0) { label, key in
                        let chosen = effect(key).wrappedValue
                        Text("\(label), \((padTriggerNames[chosen] ?? chosen).lowercased()): \(padTriggerAbout[chosen]?.feel ?? "")")
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("What Each Effect Does…") { guide = true }
                    .mgfGlassButton()
                    .popover(isPresented: $guide, arrowEdge: .trailing) { PadTriggerGuide() }
            }
        } header: {
            VStack(alignment: .leading, spacing: 2) {
                Text("Trigger effects")
                Text("For a game that sets none of its own, such as an XInput title. A game that sets one takes "
                     + "that trigger over, unless the trigger replaces the game's own effect. A change reaches a game "
                     + "that is running within a second.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } footer: {
            footer()
        }
    }
}

struct PadHapticsSection<Footer: View>: View {
    let gain: (WritableKeyPath<PadOptions, Double?>) -> Binding<Double>
    let own: (PartialKeyPath<PadOptions>) -> Bool
    @ViewBuilder let footer: () -> Footer

    private func cell(_ key: WritableKeyPath<PadOptions, Double?>, _ help: String) -> some View {
        HStack(spacing: 6) {
            Picker("", selection: gain(key)) {
                ForEach(padGains, id: \.self) { Text(PadOptions.times($0)).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
            Image(systemName: "circle.fill").font(.system(size: 6)).foregroundStyle(Color.accentColor)
                .opacity(own(key) ? 1 : 0)
        }
        .help(help)
    }

    var body: some View {
        Section {
            Grid(alignment: .leading, horizontalSpacing: 28, verticalSpacing: 10) {
                GridRow {
                    Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                    Text("DualSense").foregroundStyle(.secondary)
                    Text("DualSense Edge").foregroundStyle(.secondary)
                }
                GridRow {
                    Text("Cable")
                    cell(\.hapticsGainCable, "A standard DualSense on a cable.")
                    cell(\.edgeHapticsGainCable, "2× in Spider-Man 2, as over Bluetooth.")
                }
                GridRow {
                    Text("Bluetooth")
                    cell(\.hapticsGainBluetooth,
                         "Spider-Man 2 felt the same at 1× as on a cable; F1 23 needed 2× to feel as steady.")
                    cell(\.edgeHapticsGainBluetooth,
                         "2× made an Edge over Bluetooth feel like a standard DualSense in Spider-Man 2.")
                }
            }
        } header: {
            Text("Haptics strength")
        } footer: {
            footer()
        }
    }
}

struct PadTryRow: View {
    @ObservedObject var tester: PadTester
    let kind: PadTester.Kind
    let options: PadOptions

    var body: some View {
        HStack(spacing: 10) {
            Text(tester.running == kind || (tester.running == nil && !tester.status.isEmpty) ? tester.status
                 : kind == .haptics ? "Plays a rumble soft, medium and strong, then hits left and right, at the strength above for the pad connected and how it is connected."
                 : "Sets the effects above on the pad connected; rumble and recoil follow a stand-in for a game's rumble.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button(tester.running == kind ? "Stop" : "Try for \(PadTester.seconds) Seconds") {
                if tester.running == kind { tester.stop() } else { tester.start(kind, with: options) }
            }
            .mgfGlassButton()
            .help("Close any game first: the try writes to the pad as the Wine modules do.")
        }
        .padding(.top, 2)
    }
}

struct PadGlobalSheet: View {
    @ObservedObject var model: Model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.windowSize) private var windowSize

    private func flag(_ key: WritableKeyPath<PadOptions, Bool?>) -> Binding<Bool> {
        Binding(get: { model.pad.defaults[keyPath: key] ?? false }, set: { on in model.setPad { $0.defaults[keyPath: key] = on } })
    }
    private func text(_ key: WritableKeyPath<PadOptions, String?>) -> Binding<String> {
        Binding(get: { model.pad.defaults[keyPath: key] ?? "off" }, set: { v in model.setPad { $0.defaults[keyPath: key] = v } })
    }
    private func gain(_ key: WritableKeyPath<PadOptions, Double?>) -> Binding<Double> {
        Binding(get: { model.pad.defaults[keyPath: key] ?? 1 }, set: { v in model.setPad { $0.defaults[keyPath: key] = v } })
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    PadOptionRows(flag: flag, choice: text, own: { _ in false })
                    Toggle("Diagnostics in the modules' log", isOn: Binding(
                        get: { model.pad.diagnostics }, set: { on in model.setPad { $0.diagnostics = on } }))
                        .help("What a game writes to the pad and reads from it, and a level meter of its haptics, in "
                              + "/tmp/macgamefix-\(getuid())/pad.log.")
                } header: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Every game")
                        Text("The Wine modules read these when a game starts; in CrossOver, when Steam or the game "
                             + "opens the bottle, so make a change before you open it there, or quit and open it "
                             + "again. The haptics' strength is read each time a game starts its haptics. A game's "
                             + "own settings win, and so do its suggested ones.")
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .mgfGlassSurface()
                }
                PadHapticsSection(gain: gain, own: { _ in false }) {
                    PadTryRow(tester: model.padTester, kind: .haptics, options: model.pad.defaults)
                }
                PadTriggersSection(spec: text, flag: flag, own: { _ in false }) {
                    VStack(alignment: .leading, spacing: 6) {
                        PadTryRow(tester: model.padTester, kind: .triggers, options: model.pad.defaults)
                        Text("Measured with NOTPROTON_RAW_CONTROLLERS=1 in the game's launch options and Steam Input off.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .mgfGlassButton(prominent: true)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .padSheetSize(in: windowSize)
        .onDisappear { model.padTester.stop() }
    }
}

struct PadGameSheet: View {
    let game: InstalledGame
    @ObservedObject var model: Model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.windowSize) private var windowSize

    private var preset: PadPreset? { model.padPresets[game.appid] }
    private var own: PadOptions { model.pad.games[game.appid]?.options ?? PadOptions() }
    private var base: PadOptions { model.pad.base(game.appid, presets: model.padPresets) }
    private var effective: PadOptions { own.over(base) }

    private func option<Value: Equatable>(_ key: WritableKeyPath<PadOptions, Value?>, fallback: Value) -> Binding<Value> {
        Binding(get: { effective[keyPath: key] ?? fallback }, set: { value in
            model.setPadGame(game) { options in
                options[keyPath: key] = value == (base[keyPath: key] ?? fallback) ? nil : value
            }
        })
    }

    private func flag(_ key: WritableKeyPath<PadOptions, Bool?>) -> Binding<Bool> { option(key, fallback: false) }

    private func gain(_ key: WritableKeyPath<PadOptions, Double?>) -> Binding<Double> { option(key, fallback: 1) }

    private func trigger(_ key: WritableKeyPath<PadOptions, String?>) -> Binding<String> { option(key, fallback: "off") }

    private func isOwn(_ key: PartialKeyPath<PadOptions>) -> Bool {
        switch own[keyPath: key] {
        case let v as Bool?: return v != nil
        case let v as Double?: return v != nil
        case let v as String?: return v != nil
        default: return false
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    PadOptionRows(flag: flag, choice: trigger, own: isOwn, perGame: true)
                } header: {
                    HStack(alignment: .center, spacing: 14) {
                        PadCover(appid: game.appid, height: 64, iconURL: game.iconURL)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(game.name).font(.title3.weight(.semibold))
                            Text("Blue / dot = per-game override; everything else follows "
                                 + (preset == nil ? "default settings." : "suggested settings, then defaults."))
                                .font(.caption).foregroundStyle(.secondary)
                            Text(game.isSteam ? "Under NotProton, applies on next launch (trigger effects apply live). Normal CrossOver Steam launches use Default Settings."
                                 : (model.localProfileNotes[game.appid] ?? "One configured local game per bottle; fully quit the bottle before restarting."))
                                .font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .mgfGlassSurface()
                }
                PadHapticsSection(gain: gain, own: isOwn) {
                    PadTryRow(tester: model.padTester, kind: .haptics, options: effective)
                }
                PadTriggersSection(spec: trigger, flag: flag, own: isOwn) {
                    PadTryRow(tester: model.padTester, kind: .triggers, options: effective)
                }
                Section("Diagnostics & Info") {
                    HStack {
                        Toggle("Diagnose this game", isOn: Binding(get: { model.pad.games[game.appid]?.diagnose == true },
                                                                   set: { model.setPadDiagnose(game, $0) }))
                            .help("Logs what this game writes to the pad on next start.")
                        Spacer()
                        Menu("Report / Share…") {
                            Button("Make a Report…") { model.padReport(game) }
                            Button("Share These Settings…") { model.padShare(game) }
                            Button("It Vibrates…") { model.padVibrates(game) }
                        }
                        .fixedSize()
                    }
                    Text("To report an issue: enable Diagnose → play → quit the game → Report / Share → Make a Report…")
                        .font(.caption).foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 3) {
                        if let preset {
                            Text("Suggested: \(preset.options.summary.joined(separator: ", ")).")
                        }
                        let seen = (model.pad.games[game.appid]?.seen.keys.sorted() ?? []).map(\.label)
                        if !seen.isEmpty { Text("Seen: " + seen.joined(separator: ", ")) }
                        Text(game.executable?.path ?? LocalGames.identityLabel(game.appid))
                            .lineLimit(1).truncationMode(.middle)
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            MGFGlassGroup(spacing: 8) {
                HStack(spacing: 8) {
                    if !own.isEmpty {
                        Button(preset == nil ? "Use Every Game's" : "Use the Suggested") {
                            model.setPadGame(game) { $0 = PadOptions() }
                        }
                        .mgfGlassButton()
                    }
                    Spacer()
                    Button("Done") { dismiss() }
                        .mgfGlassButton(prominent: true)
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding(16)
        }
        .padSheetSize(in: windowSize)
        .onDisappear { model.padTester.stop() }
    }
}
