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
                Text("Install the DualSense controllers improvement in Improvements to apply these settings to CrossOver games.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Every game").font(.headline)
                    Text(model.pad.defaults.summary.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer()
                Button("Every Game's Settings…") { global = true }
                    .help("What every game gets unless it has settings of its own: the connection, XInput, the "
                          + "haptics' strength and the trigger effects, each with a thirty-second try.")
            }
            .padding(.top, 14)
            Divider()

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Per game").font(.headline)
                    TextField("Search", text: $search).textFieldStyle(.roundedBorder).frame(maxWidth: 240)
                    Spacer()
                    Button("Look Again") { model.scanPad() }
                    Button("Export…") { model.exportPad() }
                        .help("The settings and what was seen of each game, to share. No paths or accounts.")
                }
                Table(shown, selection: $selection) {
                    TableColumn("Game") { game in
                        GameNameCell(game: game, customized: !ownOptions(game).isEmpty)
                            .padding(.vertical, 2)
                    }
                    TableColumn("Settings") { game in
                        VStack(alignment: .leading) {
                            Text(settings(game))
                            if let note = model.localProfileNotes[game.appid] { Text(note).font(.caption) }
                        }.foregroundStyle(.secondary)
                    }
                    TableColumn("Seen") { game in Text(seen(game)).foregroundStyle(.secondary) }
                }
                .onChange(of: selection) { _, id in
                    if let id, let game = model.padGames.first(where: { $0.id == id }) { editing = game }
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
        .sheet(item: $editing, onDismiss: { selection = nil }) { game in PadGameSheet(game: game, model: model) }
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
                ? "For a game that shows PlayStation buttons through the DualShock 4 but rumbles only through "
                  + "XInput: its rumble goes to the motors. No game played has vibrated through it: Crysis 2 "
                  + "Remastered, played with it on 2026-10-22, sent XInput no rumble."
                : "XInput gets nothing. A game that rumbles through the DualShock 4, as Mortal Kombat 11 does, "
                  + "needs nothing more."
        }
        switch choice(\.xinput).wrappedValue {
        case "rumble": return "The pad stays itself, and a game that rumbles through XInput, such as Beast of "
            + "Reincarnation, gets its rumble on the motors. For a game the Steam store lists for the DualSense."
        case "pad": return "The pad itself is the game's XInput controller, with Sony's ids so the game can show "
            + "PlayStation buttons; its rumble goes to the motors and the trigger effects below apply. For a game "
            + "that reads nothing else. Steam Input must be off for the game."
        default: return "XInput gets nothing of the pad."
        }
    }

    var body: some View {
        Toggle(isOn: asDualShock4 ? .constant(true) : flag(\.bluetoothAsCable)) {
            label("Bluetooth as a cable", \.bluetoothAsCable,
                  asDualShock4 ? "On while the pad is shown as a DualShock 4: the game sees a DualShock 4 on a cable."
                  : "A DualSense or DualSense Edge on Bluetooth is shown to games as the same pad on a cable, so they "
                  + "give it haptics and adaptive triggers as wired.")
        }
        .disabled(asDualShock4)
        Toggle(isOn: flag(\.fullMotorPower)) {
            label("Full motor power on the Edge", \.fullMotorPower,
                  asDualShock4 ? "Shown as a DualShock 4, the game cannot set the motor power: a DualShock 4 has "
                  + "none. This claims it at full for either pad."
                  : "Sony's library claims a standard DualSense's motor power at full and never an Edge's, which then "
                  + "keeps the reduction it stores; this claims it for the Edge too.")
        }
        Toggle(isOn: asDualShock4 ? .constant(false) : flag(\.edgeAsDualSense)) {
            label("Show the Edge as a standard DualSense", \.edgeAsDualSense,
                  asDualShock4 ? "Off while the pad is shown as a DualShock 4: the game sees a DualShock 4, whichever "
                  + "pad it is."
                  : "For a game whose Sony library does not know the Edge. The game loses the Edge's back buttons and Fn.")
        }
        .disabled(asDualShock4)
        if perGame {
            Toggle(isOn: flag(\.asDualShock4)) {
                label("Show the pad as a DualShock 4", \.asDualShock4,
                      "For a game whose controller code knows only the PS4 pad, such as Mortal Kombat 11, which "
                      + "vibrates through it (played on 2026-10-22). The pad is shown to the game as a DualShock 4 "
                      + "on a cable, over Bluetooth too.")
            }
        }
        Picker(selection: xinputChoice) {
            Text("Off").tag("off")
            Text("Its rumble on the motors").tag("rumble")
            if !asDualShock4 { Text("The pad as an XInput controller").tag("pad") }
        } label: { label("XInput", asDualShock4 ? \PadOptions.ds4XInputRumble : \PadOptions.xinput, xinputAbout) }
        Toggle(isOn: flag(\.rumbleHaptics)) {
            label("Rumble on the haptic actuators", \.rumbleHaptics,
                  "Over Bluetooth, a game's motor rumble played on the haptic actuators, as PlayStation games play theirs: the heavy "
                  + "motor a deep 65 Hz on the left, the light one a finer 160 Hz on the right, at the haptics' "
                  + "strength over Bluetooth below. Only while the game plays no haptics of its own; on a cable the "
                  + "pad's own rumble plays. For an XInput game.")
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
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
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

    private func flag(_ key: WritableKeyPath<PadOptions, Bool?>) -> Binding<Bool> {
        Binding(get: { effective[keyPath: key] ?? false },
                set: { v in model.setPadGame(game) { $0[keyPath: key] = v == (base[keyPath: key] ?? false) ? nil : v } })
    }

    private func gain(_ key: WritableKeyPath<PadOptions, Double?>) -> Binding<Double> {
        Binding(get: { effective[keyPath: key] ?? 1 },
                set: { v in model.setPadGame(game) { $0[keyPath: key] = v == (base[keyPath: key] ?? 1) ? nil : v } })
    }

    private func trigger(_ key: WritableKeyPath<PadOptions, String?>) -> Binding<String> {
        Binding(get: { effective[keyPath: key] ?? "off" },
                set: { v in model.setPadGame(game) { $0[keyPath: key] = v == (base[keyPath: key] ?? "off") ? nil : v } })
    }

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
                        PadCover(appid: game.appid, height: 96)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(game.name).font(.title3)
                            Text("In blue, or marked with a dot, what is this game's own; the rest follows "
                                 + (preset == nil ? "every game's." : "the suggested settings, then every game's."))
                                .font(.caption).foregroundStyle(.secondary)
                            Text(game.isSteam ? "They apply under NotProton, from the game's next start; the trigger effects while it "
                                 + "runs. A CrossOver bottle does not tell the modules which game runs, so there every "
                                 + "game's settings apply."
                                 : (model.localProfileNotes[game.appid] ?? "Set this game's options to enable its profile for normal CrossOver launches. One configured game per bottle; fully quit the bottle before restarting the game."))
                                .font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.bottom, 4)
                }
                PadHapticsSection(gain: gain, own: isOwn) {
                    PadTryRow(tester: model.padTester, kind: .haptics, options: effective)
                }
                PadTriggersSection(spec: trigger, flag: flag, own: isOwn) {
                    PadTryRow(tester: model.padTester, kind: .triggers, options: effective)
                }
                Section("About this game") {
                    HStack {
                        Toggle("Diagnose this game", isOn: Binding(get: { model.pad.games[game.appid]?.diagnose == true },
                                                                   set: { model.setPadDiagnose(game, $0) }))
                            .help("The Wine modules log what this game writes to the pad, the haptics' levels and delays, "
                                  + "for this game alone, from its next start.")
                        Spacer()
                        Button("It Vibrates…") { model.padVibrates(game) }
                        Button("Share These Settings…") { model.padShare(game) }
                        Button("Make a Report…") { model.padReport(game) }
                    }
                    Text("To report a problem: turn on Diagnose, play the moment that goes wrong, close the game, then "
                         + "make a report and attach it to the issue that opens. The report names this game alone, and "
                         + "your home folder is written ~.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Text("If these settings feel right, share them the same way: shared settings that a report backs "
                         + "become this game's suggested ones for everyone.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Text("If it vibrates, say so the same way, once for each controller and connection you played: "
                         + "a game's report that it vibrates adds it to the list of games played for vibration.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    VStack(alignment: .leading, spacing: 4) {
                        if let preset {
                            Text("Suggested: \(preset.options.summary.joined(separator: ", ")). \(preset.measured)")
                        }
                        switch model.pad.games[game.appid]?.dualSense {
                        case true?: Text("The Steam store lists it as supporting the DualSense.")
                        case false?: Text("The Steam store does not list it as supporting the DualSense, so it gets the pad as an XInput controller.")
                        case nil: Text(!game.isSteam ? "Local game; choose its controller options above."
                                       : game.nonSteam ? "A game outside Steam's store: it gets every game's options until you give it its own."
                                       : "Not asked of the Steam store yet.")
                        }
                        let seen = (model.pad.games[game.appid]?.seen.keys.sorted() ?? []).map(\.label)
                        if !seen.isEmpty { Text("Seen: " + seen.joined(separator: ", ") + ".") }
                        Text(game.executable?.path ?? LocalGames.identityLabel(game.appid))
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            .formStyle(.grouped)
            HStack {
                if !own.isEmpty {
                    Button(preset == nil ? "Use Every Game's" : "Use the Suggested") {
                        model.setPadGame(game) { $0 = PadOptions() }
                    }
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .padSheetSize(in: windowSize)
        .onDisappear { model.padTester.stop() }
    }
}
