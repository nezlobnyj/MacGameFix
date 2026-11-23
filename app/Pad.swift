// The DualSense options, per game: the Game Feel tab's side of the Wine modules.
//
// The modules (engine/) read their options from two plain files this writes, so
// what reads them never needs more than key=value lines: pad.conf for every game,
// and pad.d/<Steam app id>.conf for one game, whose lines win. What the user chose
// is kept in pad.json, beside the presets the app ships (pad-presets.json, options
// measured on a title) and what the modules saw each game do, which they write to
// their log and this reads back. A game's options are its own over its preset over
// every game's.
//
// Part of MacGameFix -- https://github.com/MathiasKowoll/MacGameFix
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// One set of options. nil leaves an option to what comes under it.
struct PadOptions: Codable, Equatable, Hashable {
    /// A DualSense on Bluetooth shown to games as the same pad on a cable.
    var bluetoothAsCable: Bool?
    /// The Edge's motor power claimed at full, as Sony's library claims it for a
    /// standard DualSense and never for an Edge.
    var fullMotorPower: Bool?
    /// The Edge shown to the game as a standard DualSense.
    var edgeAsDualSense: Bool?
    /// The DualSense or Edge shown to the game as a USB DualShock 4, its reports
    /// translated both ways, for a game whose Sony code knows only the PS4 pad.
    /// A game's own alone: a game whose library knows the DualSense would lose its
    /// haptics and adaptive triggers, so it is never every game's.
    var asDualShock4: Bool?
    /// Shown as a DualShock 4, XInput's rumble on the motors as well: for a game
    /// that shows PlayStation buttons through the DualShock 4 but rumbles only
    /// through XInput. The game's own too: every game's xinput=rumble does not
    /// reach a pad shown as a DualShock 4, which the modules then keep a single
    /// device, as Mortal Kombat 11 was measured.
    var ds4XInputRumble: Bool?
    /// The haptics multiplied, with a soft limit, per pad and per connection: a
    /// pad does not feel the same stream alike on a cable and over Bluetooth.
    var hapticsGainCable: Double?
    var edgeHapticsGainCable: Double?
    var hapticsGainBluetooth: Double?
    var edgeHapticsGainBluetooth: Double?
    /// What XInput gets of the pad: "off"; "rumble", its motors for a game that
    /// reads the pad itself but rumbles through XInput; "pad", the pad itself as
    /// an XInput controller, for a game that reads nothing else.
    var xinput: String?
    /// Over Bluetooth, the game's motor values played on the haptic actuators,
    /// for a game that rumbles and plays no haptics of its own.
    var rumbleHaptics: Bool?
    /// A trigger effect for a game that sets none of its own: "off", or an
    /// effect with an optional strength, "weapon@6" (PadTrigger).
    var triggerR2: String?
    var triggerL2: String?
    /// A second effect for while the other trigger is pressed; "off" keeps the first.
    var triggerR2WithL2: String?
    var triggerL2WithR2: String?
    /// The chosen effect in place of the game's own, on the game's timing: on
    /// while the game's is on, off while it is off. A game that sets none of its
    /// own keeps the chosen one throughout, as without this.
    var triggerR2Replace: Bool?
    var triggerL2Replace: Bool?

    /// What the user starts with: everything the modules do turned on, and the
    /// haptics at the game's own strength on both pads. A game that wants more gets
    /// it from its suggested settings (Spider-Man 2 doubles the Edge's).
    static let firstRun = PadOptions(bluetoothAsCable: true, fullMotorPower: true, edgeAsDualSense: false,
                                     hapticsGainCable: 1, edgeHapticsGainCable: 1,
                                     hapticsGainBluetooth: 1, edgeHapticsGainBluetooth: 1,
                                     xinput: "rumble", rumbleHaptics: false, triggerR2: "off", triggerL2: "off",
                                     triggerR2WithL2: "off", triggerL2WithR2: "off",
                                     triggerR2Replace: false, triggerL2Replace: false)

    /// These over `base`: each option this one sets, else base's.
    func over(_ base: PadOptions) -> PadOptions {
        PadOptions(bluetoothAsCable: bluetoothAsCable ?? base.bluetoothAsCable,
                   fullMotorPower: fullMotorPower ?? base.fullMotorPower,
                   edgeAsDualSense: edgeAsDualSense ?? base.edgeAsDualSense,
                   asDualShock4: asDualShock4 ?? base.asDualShock4,
                   ds4XInputRumble: ds4XInputRumble ?? base.ds4XInputRumble,
                   hapticsGainCable: hapticsGainCable ?? base.hapticsGainCable,
                   edgeHapticsGainCable: edgeHapticsGainCable ?? base.edgeHapticsGainCable,
                   hapticsGainBluetooth: hapticsGainBluetooth ?? base.hapticsGainBluetooth,
                   edgeHapticsGainBluetooth: edgeHapticsGainBluetooth ?? base.edgeHapticsGainBluetooth,
                   xinput: xinput ?? base.xinput,
                   rumbleHaptics: rumbleHaptics ?? base.rumbleHaptics,
                   triggerR2: triggerR2 ?? base.triggerR2,
                   triggerL2: triggerL2 ?? base.triggerL2,
                   triggerR2WithL2: triggerR2WithL2 ?? base.triggerR2WithL2,
                   triggerL2WithR2: triggerL2WithR2 ?? base.triggerL2WithR2,
                   triggerR2Replace: triggerR2Replace ?? base.triggerR2Replace,
                   triggerL2Replace: triggerL2Replace ?? base.triggerL2Replace)
    }

    var isEmpty: Bool { self == PadOptions() }

    /// The options of these that differ from `base`.
    func differences(from base: PadOptions) -> PadOptions {
        PadOptions(bluetoothAsCable: bluetoothAsCable == base.bluetoothAsCable ? nil : bluetoothAsCable,
                   fullMotorPower: fullMotorPower == base.fullMotorPower ? nil : fullMotorPower,
                   edgeAsDualSense: edgeAsDualSense == base.edgeAsDualSense ? nil : edgeAsDualSense,
                   asDualShock4: asDualShock4 == base.asDualShock4 ? nil : asDualShock4,
                   ds4XInputRumble: ds4XInputRumble == base.ds4XInputRumble ? nil : ds4XInputRumble,
                   hapticsGainCable: hapticsGainCable == base.hapticsGainCable ? nil : hapticsGainCable,
                   edgeHapticsGainCable: edgeHapticsGainCable == base.edgeHapticsGainCable ? nil : edgeHapticsGainCable,
                   hapticsGainBluetooth: hapticsGainBluetooth == base.hapticsGainBluetooth ? nil : hapticsGainBluetooth,
                   edgeHapticsGainBluetooth: edgeHapticsGainBluetooth == base.edgeHapticsGainBluetooth
                       ? nil : edgeHapticsGainBluetooth,
                   xinput: xinput == base.xinput ? nil : xinput,
                   rumbleHaptics: rumbleHaptics == base.rumbleHaptics ? nil : rumbleHaptics,
                   triggerR2: triggerR2 == base.triggerR2 ? nil : triggerR2,
                   triggerL2: triggerL2 == base.triggerL2 ? nil : triggerL2,
                   triggerR2WithL2: triggerR2WithL2 == base.triggerR2WithL2 ? nil : triggerR2WithL2,
                   triggerL2WithR2: triggerL2WithR2 == base.triggerL2WithR2 ? nil : triggerL2WithR2,
                   triggerR2Replace: triggerR2Replace == base.triggerR2Replace ? nil : triggerR2Replace,
                   triggerL2Replace: triggerL2Replace == base.triggerL2Replace ? nil : triggerL2Replace)
    }

    /// The lines the modules read, as engine/README.md lists them. Numbers with a
    /// point whatever the language: the modules read them that way. A pad shown as
    /// a DualShock 4 is written with bluetooth=wired whatever the Bluetooth row says:
    /// the modules show the DualShock 4 only for a pad on a cable or shown as wired,
    /// and a Bluetooth pad left as it is would stay a DualSense. Its XInput line is
    /// always written, rumble or off (ds4XInputRumble): the modules take XInput's
    /// rumble for such a pad only from the game's own file, and never make it an
    /// XInput controller. Its edge line is always edge=edge: winebus.so lets pad_as
    /// win over edge=dualsense, but winecoreaudio.so reads edge alone (0012), and
    /// every game's edge=dualsense would name the audio device of a pad shown as a
    /// DualShock 4 a DualSense's. The game's own file is read first, and its first
    /// line with a key wins.
    var lines: [String] {
        var out: [String] = []
        if asDualShock4 == true {
            out.append("bluetooth=wired")
        } else if let v = bluetoothAsCable {
            out.append("bluetooth=" + (v ? "wired" : "off"))
        }
        if let v = fullMotorPower { out.append("motor_power=" + (v ? "full" : "game")) }
        if asDualShock4 == true {
            out.append("edge=edge")
        } else if let v = edgeAsDualSense {
            out.append("edge=" + (v ? "dualsense" : "edge"))
        }
        if let v = asDualShock4 { out.append("pad_as=" + (v ? "dualshock4" : "self")) }
        if let v = hapticsGainCable { out.append("haptics_gain_cable=" + PadOptions.number(v)) }
        if let v = edgeHapticsGainCable { out.append("edge_haptics_gain_cable=" + PadOptions.number(v)) }
        if let v = hapticsGainBluetooth { out.append("haptics_gain_bluetooth=" + PadOptions.number(v)) }
        if let v = edgeHapticsGainBluetooth { out.append("edge_haptics_gain_bluetooth=" + PadOptions.number(v)) }
        if asDualShock4 == true {
            out.append("xinput=" + (ds4XInputRumble == true ? "rumble" : "off"))
        } else if let v = xinput, PadOptions.xinputModes.contains(v) {
            out.append("xinput=" + v)
        }
        if let v = rumbleHaptics { out.append("rumble=" + (v ? "haptics" : "motors")) }
        if let v = triggerR2, PadTrigger(v) != nil { out.append("trigger_r2=" + v) }
        if let v = triggerL2, PadTrigger(v) != nil { out.append("trigger_l2=" + v) }
        if let v = triggerR2WithL2, PadTrigger(v) != nil { out.append("trigger_r2_with_l2=" + v) }
        if let v = triggerL2WithR2, PadTrigger(v) != nil { out.append("trigger_l2_with_r2=" + v) }
        if let v = triggerR2Replace { out.append("trigger_r2_replace=" + (v ? "on" : "off")) }
        if let v = triggerL2Replace { out.append("trigger_l2_replace=" + (v ? "on" : "off")) }
        return out
    }

    static let xinputModes = ["off", "rumble", "pad"]

    static func number(_ v: Double) -> String { String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), v) }

    /// In words, for the list: what these options change.
    var summary: [String] {
        var out: [String] = []
        // Shown as a DualShock 4, Bluetooth is a cable and the Edge's identity does not apply: the words would say
        // otherwise.
        let ds4 = asDualShock4 == true
        if let v = bluetoothAsCable, !ds4 { out.append(v ? "Bluetooth as a cable" : "Bluetooth as it is") }
        if let v = fullMotorPower { out.append(v ? "full motor power" : "the game's motor power") }
        if ds4 { out.append("shown as a DualShock 4") } else if asDualShock4 == false { out.append("shown as itself") }
        if let v = edgeAsDualSense, !ds4 { out.append(v ? "Edge shown as a DualSense" : "Edge shown as an Edge") }
        if let v = hapticsGainCable { out.append("DualSense haptics \(PadOptions.times(v)) on a cable") }
        if let v = edgeHapticsGainCable { out.append("Edge haptics \(PadOptions.times(v)) on a cable") }
        if let v = hapticsGainBluetooth { out.append("DualSense haptics \(PadOptions.times(v)) over Bluetooth") }
        if let v = edgeHapticsGainBluetooth { out.append("Edge haptics \(PadOptions.times(v)) over Bluetooth") }
        // Shown as a DualShock 4, XInput carries the game's rumble or nothing (ds4XInputRumble).
        if ds4 {
            out.append(ds4XInputRumble == true ? "XInput's rumble" : "no XInput")
        } else if let v = xinput {
            out.append(v == "pad" ? "an XInput controller" : v == "rumble" ? "XInput's rumble" : "no XInput")
        }
        if let v = rumbleHaptics { out.append(v ? "rumble on the actuators" : "rumble on the motors") }
        if let v = triggerR2, let t = PadTrigger(v) { out.append("R2 \(t.words)") }
        if let v = triggerL2, let t = PadTrigger(v) { out.append("L2 \(t.words)") }
        if let v = triggerR2WithL2, let t = PadTrigger(v), t.effect != "off" { out.append("R2 \(t.words) while L2 is pressed") }
        if let v = triggerL2WithR2, let t = PadTrigger(v), t.effect != "off" { out.append("L2 \(t.words) while R2 is pressed") }
        if let v = triggerR2Replace { out.append(v ? "R2's effect in place of the game's" : "R2's effect only where the game sets none") }
        if let v = triggerL2Replace { out.append(v ? "L2's effect in place of the game's" : "L2's effect only where the game sets none") }
        return out
    }

    static func times(_ v: Double) -> String {
        (v.rounded() == v ? String(Int(v)) : String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), v)) + "×"
    }
}

extension PadOptions {
    private enum CodingKeys: String, CodingKey {
        case bluetoothAsCable, fullMotorPower, edgeAsDualSense, asDualShock4, ds4XInputRumble
        case hapticsGainCable, edgeHapticsGainCable, hapticsGainBluetooth, edgeHapticsGainBluetooth
        case xinput, rumbleHaptics, triggerR2, triggerL2, triggerR2WithL2, triggerL2WithR2
        case triggerR2Replace, triggerL2Replace
        /// Before the three modes: XInput's rumble on or off.
        case xinputRumble
        /// Before the two connections had their own: one gain per pad, for both.
        case hapticsGain, edgeHapticsGain
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let gain = try c.decodeIfPresent(Double.self, forKey: .hapticsGain)
        let edgeGain = try c.decodeIfPresent(Double.self, forKey: .edgeHapticsGain)
        self.init(bluetoothAsCable: try c.decodeIfPresent(Bool.self, forKey: .bluetoothAsCable),
                  fullMotorPower: try c.decodeIfPresent(Bool.self, forKey: .fullMotorPower),
                  edgeAsDualSense: try c.decodeIfPresent(Bool.self, forKey: .edgeAsDualSense),
                  asDualShock4: try c.decodeIfPresent(Bool.self, forKey: .asDualShock4),
                  ds4XInputRumble: try c.decodeIfPresent(Bool.self, forKey: .ds4XInputRumble),
                  hapticsGainCable: try c.decodeIfPresent(Double.self, forKey: .hapticsGainCable) ?? gain,
                  edgeHapticsGainCable: try c.decodeIfPresent(Double.self, forKey: .edgeHapticsGainCable) ?? edgeGain,
                  hapticsGainBluetooth: try c.decodeIfPresent(Double.self, forKey: .hapticsGainBluetooth) ?? gain,
                  edgeHapticsGainBluetooth: try c.decodeIfPresent(Double.self, forKey: .edgeHapticsGainBluetooth)
                      ?? edgeGain,
                  xinput: try c.decodeIfPresent(String.self, forKey: .xinput)
                      ?? (try c.decodeIfPresent(Bool.self, forKey: .xinputRumble)).map { $0 ? "rumble" : "off" },
                  rumbleHaptics: try c.decodeIfPresent(Bool.self, forKey: .rumbleHaptics),
                  triggerR2: try c.decodeIfPresent(String.self, forKey: .triggerR2),
                  triggerL2: try c.decodeIfPresent(String.self, forKey: .triggerL2),
                  triggerR2WithL2: try c.decodeIfPresent(String.self, forKey: .triggerR2WithL2),
                  triggerL2WithR2: try c.decodeIfPresent(String.self, forKey: .triggerL2WithR2),
                  triggerR2Replace: try c.decodeIfPresent(Bool.self, forKey: .triggerR2Replace),
                  triggerL2Replace: try c.decodeIfPresent(Bool.self, forKey: .triggerL2Replace))
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(bluetoothAsCable, forKey: .bluetoothAsCable)
        try c.encodeIfPresent(fullMotorPower, forKey: .fullMotorPower)
        try c.encodeIfPresent(edgeAsDualSense, forKey: .edgeAsDualSense)
        try c.encodeIfPresent(asDualShock4, forKey: .asDualShock4)
        try c.encodeIfPresent(ds4XInputRumble, forKey: .ds4XInputRumble)
        try c.encodeIfPresent(hapticsGainCable, forKey: .hapticsGainCable)
        try c.encodeIfPresent(edgeHapticsGainCable, forKey: .edgeHapticsGainCable)
        try c.encodeIfPresent(hapticsGainBluetooth, forKey: .hapticsGainBluetooth)
        try c.encodeIfPresent(edgeHapticsGainBluetooth, forKey: .edgeHapticsGainBluetooth)
        try c.encodeIfPresent(xinput, forKey: .xinput)
        try c.encodeIfPresent(rumbleHaptics, forKey: .rumbleHaptics)
        try c.encodeIfPresent(triggerR2, forKey: .triggerR2)
        try c.encodeIfPresent(triggerL2, forKey: .triggerL2)
        try c.encodeIfPresent(triggerR2WithL2, forKey: .triggerR2WithL2)
        try c.encodeIfPresent(triggerL2WithR2, forKey: .triggerL2WithR2)
        try c.encodeIfPresent(triggerR2Replace, forKey: .triggerR2Replace)
        try c.encodeIfPresent(triggerL2Replace, forKey: .triggerL2Replace)
    }
}

/// A trigger effect as the modules read it: "off", or an effect with an
/// optional strength from 1 to 8, "weapon@6". The effects are the layouts
/// NotProton's controller bridge wrote (engine/patches 0006 says each).
struct PadTrigger: Equatable {
    static let effects = ["off", "resist", "weapon", "slope", "vibrate", "rumble", "recoil"]
    var effect: String
    /// 0 for the effect's own default.
    var strength: Int

    init(effect: String, strength: Int = 0) {
        self.effect = effect
        self.strength = effect == "off" ? 0 : strength
    }

    init?(_ spec: String) {
        let parts = spec.split(separator: "@", omittingEmptySubsequences: false).map(String.init)
        guard parts.count <= 2, PadTrigger.effects.contains(parts[0]) else { return nil }
        var strength = 0
        if parts.count == 2 {
            guard parts[0] != "off", let n = Int(parts[1]), (1...8).contains(n) else { return nil }
            strength = n
        }
        self.init(effect: parts[0], strength: strength)
    }

    var spec: String { strength > 0 ? "\(effect)@\(strength)" : effect }

    var words: String {
        switch effect {
        case "off": return "free"
        case "rumble": return "rumbles with the motor" + (strength > 0 ? " up to \(strength)" : "")
        case "recoil": return "kicks back with the motor" + (strength > 0 ? " up to \(strength)" : "")
        default: return effect + (strength > 0 ? " at \(strength)" : "")
        }
    }
}

/// What the modules saw a game do, from their log.
enum PadSeen: String, Codable, CaseIterable, Comparable {
    case haptics, motors, xinput, triggers, power, bluetooth

    var label: String {
        switch self {
        case .haptics: return "haptics as audio"
        case .motors: return "rumble motors"
        case .xinput: return "rumble through XInput"
        case .triggers: return "trigger effects"
        case .power: return "sets the motor power"
        case .bluetooth: return "played over Bluetooth"
        }
    }

    static func < (a: PadSeen, b: PadSeen) -> Bool {
        allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)!
    }

    /// The kind a log line says, if it says one.
    static func of(_ text: String) -> PadSeen? {
        if text.contains("observed: the game plays haptics on the Bluetooth") { return .haptics }
        if text.contains("observed: the game opens the wired") { return .haptics }
        if text.contains("observed: the game rumbles") && text.contains("through XInput") { return .xinput }
        if text.contains("observed: the game rumbles") { return .motors }
        if text.contains("observed: the game sets trigger effects") { return .triggers }
        if text.contains("observed: the game sets its own") { return .triggers }
        if text.contains("observed: the game claims the") { return .power }
        if text.contains("is shown as wired") { return .bluetooth }
        return nil
    }
}

/// A preset the app ships: options measured on a title.
struct PadPreset: Codable, Equatable {
    let title: String
    let options: PadOptions
    let measured: String
}

enum PadPresets {
    static func load(from bundle: URL? = Bundle.main.resourceURL) -> [String: PadPreset] {
        struct File: Codable { let games: [String: PadPreset] }
        guard let url = bundle?.appendingPathComponent("pad-presets.json"),
              let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(File.self, from: data) else { return [:] }
        return file.games
    }
}

/// One game the user has, or once had, options or observations for.
struct PadGame: Codable, Equatable {
    var name: String
    /// The user's own, over the preset.
    var options = PadOptions()
    /// When each thing was last seen.
    var seen: [PadSeen: Date] = [:]
    /// Whether Steam's store lists the game as supporting the DualSense
    /// (category 57); nil until asked. See PadStore.rule.
    var dualSense: Bool?
    /// The store was asked and knows no such app, so it is not asked again.
    var storeUnknown = false
    /// The modules' diagnostics for this game alone, for a report.
    var diagnose = false

    init(name: String) { self.name = name }

    var isEmpty: Bool { options.isEmpty && seen.isEmpty && dualSense == nil && !storeUnknown && !diagnose }

    private enum CodingKeys: String, CodingKey { case name, options, seen, dualSense, storeUnknown, diagnose }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        options = try c.decodeIfPresent(PadOptions.self, forKey: .options) ?? PadOptions()
        let raw = try c.decodeIfPresent([String: Date].self, forKey: .seen) ?? [:]
        seen = Dictionary(uniqueKeysWithValues: raw.compactMap { k, v in PadSeen(rawValue: k).map { ($0, v) } })
        dualSense = try c.decodeIfPresent(Bool.self, forKey: .dualSense)
        storeUnknown = try c.decodeIfPresent(Bool.self, forKey: .storeUnknown) ?? false
        diagnose = try c.decodeIfPresent(Bool.self, forKey: .diagnose) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        if !options.isEmpty { try c.encode(options, forKey: .options) }
        if !seen.isEmpty {
            try c.encode(Dictionary(uniqueKeysWithValues: seen.map { ($0.key.rawValue, $0.value) }), forKey: .seen)
        }
        try c.encodeIfPresent(dualSense, forKey: .dualSense)
        if storeUnknown { try c.encode(true, forKey: .storeUnknown) }
        if diagnose { try c.encode(true, forKey: .diagnose) }
    }
}

/// What Steam's store says of a game, from its public endpoint, or from a folder
/// of saved answers (<app id>.json) when MACGAMEFIX_STORE_DIR names one, for the
/// tests.
enum SteamStore {
    enum Answer { case yes, no, unknownApp }

    /// Whether the store lists the game as supporting the DualSense (category
    /// 57), or knows no such app; nil when it does not answer.
    static func dualSense(_ appid: String) async -> Answer? {
        guard appid.allSatisfy(\.isNumber) else { return .unknownApp }
        let data: Data
        if let dir = ProcessInfo.processInfo.environment["MACGAMEFIX_STORE_DIR"] {
            guard let d = try? Data(contentsOf: URL(fileURLWithPath: dir).appendingPathComponent("\(appid).json"))
            else { return .unknownApp }
            data = d
        } else {
            guard let url = URL(string: "https://store.steampowered.com/api/appdetails?appids=\(appid)&filters=categories")
            else { return nil }
            var request = URLRequest(url: url)
            request.timeoutInterval = 15
            guard let (d, response) = try? await URLSession.shared.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            data = d
        }
        guard let top = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let entry = top[appid] as? [String: Any] else { return nil }
        guard entry["success"] as? Bool == true else { return .unknownApp }
        let categories = ((entry["data"] as? [String: Any])?["categories"] as? [[String: Any]]) ?? []
        return categories.contains { ($0["id"] as? Int) == 57 } ? .yes : .no
    }
}

/// A Steam app, a non-store game added to Steam, or a CrossOver shortcut.
struct InstalledGame: Hashable, Identifiable, Sendable {
    let appid: String
    var name: String
    /// Steam's shortcut game ID is retained for profiles written by Wine.
    var nonSteam = false
    var executable: URL? = nil
    var launchScript: URL? = nil
    var bottle: URL? = nil
    var iconURL: URL? = nil
    var id: String { appid }
    var isSteam: Bool { !LocalGames.isLocalID(appid) }
}

/// Added folders are shared with the background agent through the app's defaults.
/// Local profiles use a reserved 19-digit numeric namespace understood by the
/// existing Wine modules, without sending invented app IDs to Steam services.
enum LocalGames {
    static var folders: [URL] {
        let added = (UserDefaults.standard.stringArray(forKey: "extraFolders") ?? []).map { URL(fileURLWithPath: $0) }
        var seen = Set<String>()
        return (added + Libraries.bottleRoots()).filter {
            seen.insert($0.resolvingSymlinksInPath().standardizedFileURL.path).inserted
        }
    }

    static func profileID(_ executable: URL) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in executable.resolvingSymlinksInPath().standardizedFileURL.path.utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x100000001b3
        }
        let id = "9" + String(format: "%018llu", hash % 1_000_000_000_000_000_000)
        // Steam shortcuts also use 64-bit IDs; reserve their low-word marker.
        return SteamShortcuts.isGameID(id) ? String(UInt64(id)! + 1) : id
    }

    static func isLocalID(_ id: String) -> Bool {
        id.count == 19 && id.hasPrefix("9") && !SteamShortcuts.isGameID(id)
    }
    static func identityLabel(_ id: String) -> String {
        isLocalID(id) ? "Local profile \(id)" : SteamGames.label(id)
    }

    /// Local games come exclusively from CrossOver's named launchers.
    static func catalog(shortcuts: [InstalledGame]? = nil) -> [InstalledGame] {
        let shortcuts = shortcuts ?? CrossOverShortcuts.installed()
        return Dictionary(shortcuts.map { ($0.appid, $0) }, uniquingKeysWith: { a, _ in a })
            .values.sorted { ($0.name, $0.appid) < ($1.name, $1.appid) }
    }

}

enum SteamGames {
    /// Steamworks' redistributables and such, which are not games.
    static let notGames: Set<String> = ["228980"]

    /// Both tabs and the agent use the same Steam/shortcut identity merge.
    static func installed(extra: [URL] = LocalGames.folders) -> [InstalledGame] {
        GameLibrary.profiles(GameLibrary.assemble(steam: ProbeGames.steam(extra: extra),
                                                 shortcuts: CrossOverShortcuts.installed(), hits: []))
    }

    /// How a report or an issue names a game: its Steam app id, or what it is
    /// when it is a game outside Steam.
    static func label(_ appid: String) -> String {
        SteamShortcuts.isGameID(appid) ? "a non-Steam game added to Steam, game id \(appid)" : "Steam app \(appid)"
    }

    /// The top-level "key" "value" pairs of an appmanifest.
    static func manifest(_ text: String) -> [String: String] {
        var fields: [String: String] = [:]
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: "\"", omittingEmptySubsequences: false)
            guard parts.count >= 5 else { continue }
            let key = String(parts[1]).lowercased()
            if fields[key] == nil { fields[key] = String(parts[3]) }
        }
        return fields
    }
}

/// The games outside Steam the user added to Steam ("Add a Non-Steam Game"), from
/// each account's config/shortcuts.vdf. Steam starts one with SteamGameId set to
/// the shortcut's game id, (app id << 32) | 0x02000000, and that is the id the
/// modules log and read pad.d/<id>.conf by (measured 2026-11-13: FC 27, app id
/// 4227251710, logged as game=18155907846443630592).
enum SteamShortcuts {
    static func all() -> [InstalledGame] {
        let userdata = Paths.home.appendingPathComponent("Library/Application Support/Steam/userdata")
        var found: [String: InstalledGame] = [:]
        for user in ((try? FileManager.default.contentsOfDirectory(atPath: userdata.path)) ?? []).sorted() {
            let file = userdata.appendingPathComponent(user).appendingPathComponent("config/shortcuts.vdf")
            guard let data = try? Data(contentsOf: file) else { continue }
            for game in games(in: data) where found[game.appid] == nil { found[game.appid] = game }
        }
        return Array(found.values)
    }

    static func gameID(_ appid: UInt32) -> String { String((UInt64(appid) << 32) | 0x0200_0000) }

    /// Whether an id is a shortcut's game id rather than a Steam app id.
    static func isGameID(_ id: String) -> Bool {
        guard let n = UInt64(id), n > UInt64(UInt32.max) else { return false }
        return n & 0xFFFF_FFFF == 0x0200_0000
    }

    /// Each shortcut of a binary shortcuts.vdf with an app id and a name.
    static func games(in data: Data) -> [InstalledGame] {
        let bytes = [UInt8](data)
        var i = 0
        func cstring() -> String? {
            guard let end = bytes[i...].firstIndex(of: 0) else { return nil }
            let s = String(decoding: bytes[i..<end], as: UTF8.self)
            i = end + 1
            return s
        }
        // A map's fields, by key in lower case; a nested map's own fields are
        // gathered in maps, by its key, for the shortcuts under "shortcuts".
        func map(depth: Int) -> (fields: [String: Any], maps: [[String: Any]])? {
            var fields: [String: Any] = [:], maps: [[String: Any]] = []
            while i < bytes.count {
                let type = bytes[i]; i += 1
                if type == 0x08 { return (fields, maps) }
                guard let key = cstring()?.lowercased() else { return nil }
                switch type {
                case 0x00:
                    guard depth < 8, let inner = map(depth: depth + 1) else { return nil }
                    maps.append(inner.fields)
                    if key == "shortcuts" { return (fields, inner.maps) }
                case 0x01:
                    guard let value = cstring() else { return nil }
                    fields[key] = value
                case 0x02:
                    guard i + 4 <= bytes.count else { return nil }
                    fields[key] = UInt32(bytes[i]) | UInt32(bytes[i + 1]) << 8 | UInt32(bytes[i + 2]) << 16 | UInt32(bytes[i + 3]) << 24
                    i += 4
                default:
                    return nil
                }
            }
            return (fields, maps)
        }
        guard let top = map(depth: 0) else { return [] }
        return top.maps.compactMap { entry in
            guard let appid = entry["appid"] as? UInt32, appid != 0,
                  let name = (entry["appname"] as? String)?.trimmingCharacters(in: .whitespaces), !name.isEmpty
            else { return nil }
            return InstalledGame(appid: gameID(appid), name: name, nonSteam: true)
        }
    }
}

/// Everything the Game Feel tab keeps, in pad.json.
struct PadStore: Codable, Equatable {
    var defaults = PadOptions.firstRun
    /// The modules add what a game writes to the pad, and a level meter, to their log.
    var diagnostics = false
    var games: [String: PadGame] = [:]
    /// How far the modules' log has been read, and which log that was.
    var logRead: UInt64 = 0
    var logInode: UInt64 = 0

    static var file: URL { Paths.support.appendingPathComponent("pad.json") }
    static var config: URL { Paths.support.appendingPathComponent("pad.conf") }
    static var perGame: URL { Paths.support.appendingPathComponent("pad.d") }
    /// The modules' log, beside the pads' sockets.
    static var log: URL {
        if let path = ProcessInfo.processInfo.environment["MACGAMEFIX_PAD_LOG"] { return URL(fileURLWithPath: path) }
        return URL(fileURLWithPath: "/tmp/macgamefix-\(getuid())/pad.log")
    }

    static var exists: Bool { FileManager.default.fileExists(atPath: file.path) }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        defaults = try c.decodeIfPresent(PadOptions.self, forKey: .defaults)?.over(.firstRun) ?? .firstRun
        // A game's own alone (PadOptions.asDualShock4), even if pad.json was edited by hand.
        defaults.asDualShock4 = nil
        defaults.ds4XInputRumble = nil
        diagnostics = try c.decodeIfPresent(Bool.self, forKey: .diagnostics) ?? false
        games = try c.decodeIfPresent([String: PadGame].self, forKey: .games) ?? [:]
        logRead = try c.decodeIfPresent(UInt64.self, forKey: .logRead) ?? 0
        logInode = try c.decodeIfPresent(UInt64.self, forKey: .logInode) ?? 0
    }

    private static func loadUnlocked() throws -> PadStore {
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 {
            if errno == ENOENT { return PadStore() }
            throw FileLock.Failure.open(file.path, errno)
        }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0,
              (st.st_mode & S_IFMT) == S_IFREG,
              st.st_size >= 0,
              st.st_size <= 64 * 1024 * 1024 else {
            throw FileLock.Failure.io(file.path, errno != 0 ? errno : EFTYPE)
        }
        let total = Int(st.st_size)
        var data = Data(count: total)
        var offset = 0
        let ok = data.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return total == 0 }
            while offset < total {
                let n = read(fd, base.advanced(by: offset), total - offset)
                if n > 0 { offset += n }
                else if n == 0 { return false }
                else if errno == EINTR { continue }
                else { return false }
            }
            return true
        }
        guard ok else {
            throw FileLock.Failure.io(file.path, errno != 0 ? errno : EIO)
        }
        return try JSONDecoder().decode(PadStore.self, from: data)
    }

    static func load() throws -> PadStore {
        try FileLock.withExclusiveLock(for: file) {
            try loadUnlocked()
        }
    }

    private func saveUnlocked() throws {
        var st = stat()
        if lstat(PadStore.file.path, &st) == 0 || errno != ENOENT {
            _ = try PadStore.loadUnlocked()
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(self)
        try FileLock.atomicWrite(data, to: PadStore.file)
    }

    func save() throws {
        try FileLock.withExclusiveLock(for: PadStore.file) {
            try saveUnlocked()
        }
    }

    @discardableResult
    static func update(_ mutate: (inout PadStore) throws -> Void) throws -> PadStore {
        try FileLock.withExclusiveLock(for: file) {
            var current = try loadUnlocked()
            try mutate(&current)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(current)
            try FileLock.atomicWrite(data, to: file)
            return current
        }
    }

    @discardableResult
    static func updateAsync(_ mutate: @Sendable @escaping (inout PadStore) throws -> Void) async throws -> PadStore {
        try await FileLock.withExclusiveLockAsync(for: file) {
            var current = try loadUnlocked()
            try mutate(&current)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(current)
            try FileLock.atomicWrite(data, to: file)
            return current
        }
    }

    /// What a game gets without options of its own: its preset, over what the
    /// store says of it, over every game's. A game the store does not list as
    /// supporting the DualSense reads XInput, and gets the pad as an XInput
    /// controller; one it does list speaks Sony and keeps every game's (XInput's
    /// rumble on the motors). A preset is a measured exception.
    func base(_ appid: String, presets: [String: PadPreset]) -> PadOptions {
        (presets[appid]?.options ?? PadOptions()).over(PadStore.rule(games[appid]?.dualSense)).over(defaults)
    }

    static func rule(_ dualSense: Bool?) -> PadOptions {
        dualSense == false ? PadOptions(xinput: "pad") : PadOptions()
    }

    /// What a game gets: its own options over its base.
    func effective(_ appid: String, presets: [String: PadPreset]) -> PadOptions {
        (games[appid]?.options ?? PadOptions()).over(base(appid, presets: presets))
    }

    /// Asks the store about each installed game it has not answered for yet.
    /// HTTP requests run outside any file lock; learned entries are merged under lock.
    mutating func learnStore(_ installed: [InstalledGame]) async -> Bool {
        let candidates = installed.filter {
            $0.isSteam && !$0.nonSteam && games[$0.appid]?.dualSense == nil && games[$0.appid]?.storeUnknown != true
        }
        var updates: [(appid: String, name: String, answer: SteamStore.Answer)] = []
        // Neither Steam shortcuts nor local CrossOver games have store pages.
        for game in candidates {
            // No answer: the network is down or the store is busy; ask again next time.
            guard let answer = await SteamStore.dualSense(game.appid) else { break }
            updates.append((game.appid, game.name, answer))
        }
        guard !updates.isEmpty else { return false }
        for item in updates {
            var entry = games[item.appid] ?? PadGame(name: item.name)
            if item.answer == .unknownApp { entry.storeUnknown = true } else { entry.dualSense = item.answer == .yes }
            games[item.appid] = entry
        }
        if PadStore.exists {
            let pending = updates
            guard let merged = try? await PadStore.updateAsync({ current in
                for item in pending {
                    var entry = current.games[item.appid] ?? PadGame(name: item.name)
                    if item.answer == .unknownApp { entry.storeUnknown = true } else { entry.dualSense = item.answer == .yes }
                    current.games[item.appid] = entry
                }
            }) else { return false }
            self = merged
        }
        return true
    }

    /// pad.conf for every game, and pad.d/<app id>.conf for each game whose
    /// options differ from every game's; a file no game needs any more goes.
    func writeConfig(presets: [String: PadPreset]) {
        let fm = FileManager.default
        try? fm.createDirectory(at: PadStore.perGame, withIntermediateDirectories: true)
        let header = "# Written by MacGameFix (Game Feel); read by its Wine modules. Edit it there.\n"
        let common = defaults.lines + (diagnostics ? ["diagnostics=on"] : [])
        try? (header + common.joined(separator: "\n") + "\n").write(to: PadStore.config, atomically: true, encoding: .utf8)
        var wanted: Set<String> = []
        for appid in Set(games.keys).union(presets.keys) {
            let own = effective(appid, presets: presets).differences(from: defaults)
            let diagnose = games[appid]?.diagnose == true && !diagnostics
            guard !own.isEmpty || diagnose else { continue }
            let name = games[appid]?.name ?? presets[appid]?.title ?? appid
            let text = header + "# \(name)\n" + (own.lines + (diagnose ? ["diagnostics=on"] : [])).joined(separator: "\n") + "\n"
            try? text.write(to: PadStore.perGame.appendingPathComponent("\(appid).conf"), atomically: true, encoding: .utf8)
            wanted.insert("\(appid).conf")
        }
        for file in (try? fm.contentsOfDirectory(atPath: PadStore.perGame.path)) ?? []
        where file.hasSuffix(".conf") && !wanted.contains(file) {
            try? fm.removeItem(at: PadStore.perGame.appendingPathComponent(file))
        }
    }

    /// Reads what the modules logged since the last read: which game did what.
    /// Returns whether anything new was learned. Lines name the game as
    /// game=<app id>; a line without one says nothing about a game.
    @discardableResult
    mutating func absorbLog(names lookup: () -> [String: String] = { [:] }, now: Date = Date()) -> Bool {
        let path = PadStore.log.path
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              let handle = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? handle.close() }
        let inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
        let size = (attributes[.size] as? NSNumber)?.uint64Value ?? 0
        // A new log (after a restart, /tmp is emptied) or a shorter one starts over.
        if inode != logInode || size < logRead { logRead = 0; logInode = inode }
        guard size > logRead else { return false }
        try? handle.seek(toOffset: logRead)
        let data = handle.readDataToEndOfFile()
        // Only whole lines; the rest is read next time.
        guard let last = data.lastIndex(of: 0x0A) else { return false }
        logRead += UInt64(last + 1)
        var learned = false
        var names: [String: String]?
        for line in String(decoding: data[..<last], as: UTF8.self).split(separator: "\n") {
            guard let range = line.range(of: " game="), let kind = PadSeen.of(String(line)) else { continue }
            let appid = String(line[range.upperBound...].prefix { $0.isNumber })
            guard !appid.isEmpty else { continue }
            if games[appid] == nil || games[appid]?.name == appid, names == nil { names = lookup() }
            var game = games[appid] ?? PadGame(name: names?[appid] ?? appid)
            if game.name == appid, let name = names?[appid] { game.name = name }
            game.seen[kind] = now
            games[appid] = game
            learned = true
        }
        return learned
    }

    /// What can be shared: each game the user set apart or the modules saw, by
    /// app id and name, with the options it plays with and what it was seen to do.
    /// Nothing of this Mac's paths or accounts.
    func export(presets: [String: PadPreset], now: Date = Date()) -> Data {
        struct Entry: Codable {
            let appid: String
            let name: String
            let options: PadOptions
            let seen: [PadSeen]
            let preset: String?
        }
        struct File: Codable {
            let format: String
            let version: Int
            let exported: Date
            let every: PadOptions
            let games: [Entry]
        }
        let entries = games.keys.sorted().compactMap { appid -> Entry? in
            guard let game = games[appid] else { return nil }
            let own = effective(appid, presets: presets).differences(from: defaults)
            guard !own.isEmpty || !game.seen.isEmpty else { return nil }
            return Entry(appid: appid, name: game.name, options: own, seen: game.seen.keys.sorted(),
                         preset: presets[appid]?.measured)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return (try? encoder.encode(File(format: "macgamefix-pad", version: 1, exported: now, every: defaults,
                                         games: entries))) ?? Data()
    }
}

// MARK: - A report for an issue

extension PadStore {
    /// One game's report, for an issue: MacGameFix and macOS, the game and what
    /// the store says of it, the Wine modules in each CrossOver by name, the
    /// settings it gets, and what the modules logged for it. The home folder is
    /// written ~, and nothing names another game.
    func report(appid: String, name: String, presets: [String: PadPreset],
                engines: [(name: String, build: String, state: String)], now: Date = Date()) -> String {
        func shell(_ args: [String]) -> String {
            let p = Process(), pipe = Pipe()
            p.executableURL = URL(fileURLWithPath: args[0])
            p.arguments = Array(args.dropFirst())
            p.standardOutput = pipe
            p.standardError = FileHandle.nullDevice
            guard (try? p.run()) != nil else { return "" }
            p.waitUntilExit()
            return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let stamp = ISO8601DateFormatter().string(from: now)
        var out = "# MacGameFix report: \(name)\n\n"
        out += "- Made: \(stamp)\n"
        out += "- MacGameFix \(Catalog.appVersion); macOS \(ProcessInfo.processInfo.operatingSystemVersionString); "
            + "\(shell(["/usr/sbin/sysctl", "-n", "hw.model"]))\n"
        out += "- Game: \(name), \(LocalGames.identityLabel(appid))\n"
        switch games[appid]?.dualSense {
        case true?: out += "- Steam store: lists the DualSense (category 57)\n"
        case false?: out += "- Steam store: does not list the DualSense\n"
        case nil: out += "- Steam store: not asked\n"
        }
        let seen = (games[appid]?.seen.keys.sorted() ?? []).map(\.label)
        if !seen.isEmpty { out += "- Seen: " + seen.joined(separator: ", ") + "\n" }
        out += "\n## Wine modules\n\n"
        out += engines.isEmpty ? "None found.\n" : engines.map { "- \($0.name) (\($0.build)): \($0.state)" }.joined(separator: "\n") + "\n"
        out += "\n## Settings\n\nEvery game:\n\n```\n" + defaults.lines.joined(separator: "\n") + "\n```\n\n"
        let own = effective(appid, presets: presets).differences(from: defaults).lines
        out += "This game's own, suggested or by the store's rule:\n\n```\n"
            + (own.isEmpty ? "(none)" : own.joined(separator: "\n")) + "\n```\n"
        let log = (try? String(contentsOf: PadStore.log, encoding: .utf8)) ?? ""
        var lines = log.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
            .filter { $0.contains(" game=\(appid) ") }
        var note = ""
        if lines.isEmpty {
            // A CrossOver bottle gives the modules no game id: the latest lines without one.
            lines = log.split(separator: "\n").map(String.init).filter { $0.contains(" game=- ") }
            note = "No line names this game (a CrossOver bottle gives none): the latest lines without a game.\n\n"
        }
        out += "\n## The modules' log\n\n" + note + "```\n" + lines.suffix(600).joined(separator: "\n") + "\n```\n"
        for home in [Paths.home.path, NSHomeDirectory()] where home.count > 1 {
            out = out.replacingOccurrences(of: home, with: "~")
        }
        return out
    }
}

// MARK: - A new issue, filled in

enum Issue {
    /// A new issue on GitHub with one of the repository's forms, the given fields
    /// filled in by their ids.
    static func new(template: String, _ fields: KeyValuePairs<String, String>) -> URL? {
        new(template: template, fields: fields.map { ($0.key, $0.value) })
    }

    /// The same, from fields gathered as they are known, so one left unset is not sent.
    static func new(template: String, fields: [(String, String)]) -> URL? {
        var issue = URLComponents(string: "https://github.com/MathiasKowoll/MacGameFix/issues/new")!
        issue.queryItems = [URLQueryItem(name: "template", value: template)]
            + fields.map { URLQueryItem(name: $0.0, value: $0.1) }
        // URLComponents leaves a plus as it is, and GitHub reads it as a space ("1.5+2.5").
        issue.percentEncodedQuery = issue.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return issue.url
    }
}

extension PadStore {
    /// The settings form for a game, with the game and every option it gets, as
    /// the modules read them.
    func shareIssue(appid: String, name: String, presets: [String: PadPreset]) -> URL? {
        Issue.new(template: "game-feel-settings.yml",
                  ["title": "[Settings] \(name)",
                   "game": "\(name) (\(LocalGames.identityLabel(appid)))",
                   "settings": effective(appid, presets: presets).lines.joined(separator: "\n")])
    }

    /// The form for a game that vibrates, one test of the list of games played for
    /// vibration: the game, the pad, the connection and the identity its latest session
    /// had, what the modules saw it do, the library its folder shows (padLibrary), and every
    /// option it gets.
    func vibratesIssue(appid: String, name: String, presets: [String: PadPreset], library: String?,
                       log: String) -> URL? {
        let session = PadSession(appid: appid, log: log)
        let seen = (games[appid]?.seen.keys.sorted() ?? []).map(\.label)
        let title = (["[Vibrates] \(name)"]
                     + [session.controller, session.connection, session.shownAs.map { "shown as a \($0)" }]
                        .compactMap { $0 })
            .joined(separator: " · ")
        return Issue.new(template: "vibration-works.yml",
                         ["title": title,
                          "game": "\(name) (\(LocalGames.identityLabel(appid)))",
                          "controller": session.controller ?? "",
                          "connection": session.connection ?? "",
                          "shown-as": session.shownAs ?? "",
                          "seen": seen.joined(separator: "\n"),
                          "library": library ?? "",
                          "settings": effective(appid, presets: presets).lines.joined(separator: "\n")])
    }
}

/// The pad, the connection and the identity a game's latest session had, from the
/// modules' log: the lines of the last process that named the game. Each is nil unless
/// that session saw exactly one, so a report with two pads or two connections leaves them
/// to the player.
struct PadSession {
    var controller: String?
    var connection: String?
    /// What the game was shown instead of the pad, as the list of games played for
    /// vibration names it: "DualShock 4" or "DualSense", from the modules' "DualSense Edge
    /// (shown as a DualShock 4)" (0013) or "... (shown as a DualSense)" (0004, 0005). It is
    /// one pad's, so nil with the controller too; nil for a pad shown as itself.
    var shownAs: String?

    init(appid: String, log: String) {
        let lines = log.split(separator: "\n").map(String.init).filter { $0.contains(" game=\(appid) ") }
        func pid(_ line: String) -> Substring? { line.split(separator: " ").dropFirst().first }
        guard let last = lines.last.flatMap(pid) else { return }
        var pads = Set<String>(), links = Set<String>(), shown = Set<String>()
        for line in lines where pid(line) == last {
            if line.contains("DualSense Edge") { pads.insert("DualSense Edge") } else if line.contains("DualSense") { pads.insert("DualSense") }
            if line.contains("the Bluetooth DualSense") { links.insert("Bluetooth") }
            if line.contains("the wired DualSense") { links.insert("Cable") }
            if line.contains("(shown as a DualShock 4)") { shown.insert("DualShock 4") }
            if line.contains("(shown as a DualSense)") { shown.insert("DualSense") }
        }
        if pads.count == 1 { controller = pads.first }
        if links.count == 1 { connection = links.first }
        if shown.count == 1, pads.count == 1 { shownAs = shown.first }
    }
}

// MARK: - Which game an exe is, in a CrossOver bottle

/// In a CrossOver bottle nothing tells a game's process its Steam app id: Wine
/// gives a process the Unix environment of its parent, and Steam's variables
/// stay in the Windows one. CrossOver runs each process as a link named after
/// its exe, though, so the modules look that name up here: "<exe in lower
/// case>=<profile id>" for Steam executables and CrossOver shortcut targets.
/// An exe name two profiles share (a crash reporter or an engine's launcher)
/// is left out; an explicit local launch supplies its exact profile instead.
enum PadExes {
    static var file: URL { Paths.support.appendingPathComponent("pad-exes.conf") }
    private static let header = "# Written by MacGameFix (shortcut profiles); read by its Wine modules in a CrossOver bottle.\n"

    /// Each game of these libraries, by its appmanifest: its app id and its folder.
    static func games(in libraries: [URL]) -> [(appid: String, folder: URL)] {
        let fm = FileManager.default
        var out: [(appid: String, folder: URL)] = []
        for common in libraries {
            let steamapps = common.deletingLastPathComponent()
            for file in (try? fm.contentsOfDirectory(at: steamapps, includingPropertiesForKeys: nil)) ?? []
            where file.lastPathComponent.hasPrefix("appmanifest_") && file.pathExtension == "acf" {
                guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
                let fields = SteamGames.manifest(text)
                guard let appid = fields["appid"], let dir = fields["installdir"], !dir.isEmpty,
                      !SteamGames.notGames.contains(appid) else { continue }
                let folder = common.appendingPathComponent(dir)
                if fm.fileExists(atPath: folder.path) { out.append((appid, folder)) }
            }
        }
        return out.sorted { ($0.appid, $0.folder.path) < ($1.appid, $1.folder.path) }
    }

    /// Existing Steam runtime mapping, separate from local game discovery.
    private static func steamExecutables(in folders: [URL]) -> [URL] {
        let fm = FileManager.default
        var found = Set<URL>()
        for folder in folders {
            guard let walk = fm.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
                                           options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in walk {
                if walk.level > 4 { walk.skipDescendants(); continue }
                if url.lastPathComponent.lowercased() == "windows",
                   url.deletingLastPathComponent().lastPathComponent.lowercased() == "drive_c" {
                    walk.skipDescendants()
                    continue
                }
                guard url.pathExtension.lowercased() == "exe",
                      (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
                found.insert(url.resolvingSymlinksInPath().standardizedFileURL)
            }
        }
        return found.sorted { $0.path < $1.path }
    }

    static func map(_ games: [(appid: String, folder: URL)]) -> [String: String] {
        var owner: [String: String] = [:]
        var shared = Set<String>()
        for game in games {
            if game.folder.pathExtension.lowercased() == "exe" {
                let key = game.folder.lastPathComponent.lowercased()
                if let other = owner[key], other != game.appid { shared.insert(key) } else { owner[key] = game.appid }
                continue
            }
            for url in steamExecutables(in: [game.folder]) {
                let key = url.lastPathComponent.lowercased()
                if let other = owner[key], other != game.appid { shared.insert(key) } else { owner[key] = game.appid }
            }
        }
        for key in shared { owner[key] = nil }
        return owner
    }

    /// Writes the file when the games are not the ones it was written for, or
    /// after half an hour, since an update can bring a new exe; whether it changed.
    @discardableResult
    static func keep(libraries: [URL] = Libraries.all(extra: LocalGames.folders), now: Date = Date(), shortcuts: [InstalledGame]? = nil) -> Bool {
        let fm = FileManager.default
        var games = games(in: libraries)
        let steamRoots = games.map { $0.folder.resolvingSymlinksInPath().path + "/" }
        for local in LocalGames.catalog(shortcuts: shortcuts) {
            guard let executable = local.executable,
                  !steamRoots.contains(where: { executable.path.hasPrefix($0) }) else { continue }
            // Map only the selected executable, not its neighbours' helper programs.
            games.append((local.appid, executable))
        }
        // FNV-1a, which is the same in every launch (Swift's Hasher is not).
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in games.map({ "\($0.appid)\t\($0.folder.path)\n" }).joined().utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3
        }
        let stamp = "# games: \(games.count), \(String(hash, radix: 16))\n"
        let current = try? String(contentsOf: file, encoding: .utf8)
        let written = (try? fm.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
        if let current, current.hasPrefix(header + stamp), let written, now.timeIntervalSince(written) < 1800 {
            return false
        }
        let text = header + stamp + map(games).sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)\n" }.joined()
        if text == current {
            try? fm.setAttributes([.modificationDate: now], ofItemAtPath: file.path)
            return false
        }
        try? fm.createDirectory(at: Paths.support, withIntermediateDirectories: true)
        try? text.write(to: file, atomically: true, encoding: .utf8)
        return true
    }
}

/// Runs the originating CrossOver shortcut wrapper, preserving its engine,
/// Windows .lnk arguments and working-directory behavior.
enum LocalGameLaunch {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func environment(game: InstalledGame, inherited: [String: String]) throws -> [String: String] {
        guard let bottle = game.bottle else { throw Failure(message: "This shortcut has no originating bottle. Use Look Again to refresh it.") }
        var env = inherited
        env["WINEPREFIX"] = bottle.path
        env["CX_BOTTLE"] = bottle.lastPathComponent
        env["CX_BOTTLE_PATH"] = bottle.deletingLastPathComponent().path
        return env
    }

    static func start(game: InstalledGame) throws {
        guard let script = game.launchScript, let bottle = game.bottle,
              FileManager.default.fileExists(atPath: script.path),
              FileManager.default.fileExists(atPath: bottle.appendingPathComponent("cxbottle.conf").path) else {
            throw Failure(message: "The originating CrossOver shortcut or bottle is missing. Use Look Again to refresh it.")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [script.path]
        process.environment = try environment(game: game, inherited: ProcessInfo.processInfo.environment)
        try process.run()
    }
}

/// CrossOver's bin/wine reads [EnvironmentVariables] before starting Wine.
/// One configured game per bottle selects its profile for normal CrossOver launches.
enum LocalBottleProfiles {
    static let marker = "; MacGameFix local controller profile: "
    static let variable = "STEAM_COMPAT_APP_ID"

    static func bottle(containing executable: URL) -> URL? {
        var directory = executable.resolvingSymlinksInPath().deletingLastPathComponent()
        while directory.path != "/" {
            if directory.lastPathComponent.lowercased() == "drive_c" {
                let bottle = directory.deletingLastPathComponent()
                if FileManager.default.fileExists(atPath: bottle.appendingPathComponent("cxbottle.conf").path) {
                    return bottle
                }
            }
            directory.deleteLastPathComponent()
        }
        return nil
    }

    /// Removes only an intact owned pair, preserving all unrelated configuration.
    static func configuration(_ original: String, profile: String?) throws -> String {
        let hadCRLF = original.contains("\r\n")
        let newline = (hadCRLF && !original.replacingOccurrences(of: "\r\n", with: "").contains("\n")) ? "\r\n" : "\n"
        var lines = original.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var index = 0
        while index < lines.count {
            if lines[index].hasPrefix(marker) {
                let id = String(lines[index].dropFirst(marker.count))
                guard LocalGames.isLocalID(id), index + 1 < lines.count,
                      lines[index + 1] == "\"\(variable)\" = \"\(id)\"" else {
                    throw LocalGameLaunch.Failure(message: "The managed controller profile was edited outside MacGameFix; its bottle configuration was left unchanged.")
                }
                lines.removeSubrange(index...index + 1)
            } else { index += 1 }
        }
        guard let profile else { return lines.joined(separator: newline) }
        guard LocalGames.isLocalID(profile), profile.allSatisfy(\.isNumber) else {
            throw LocalGameLaunch.Failure(message: "Invalid local controller profile identity.")
        }
        var section = ""
        var envHeader: Int?
        for (i, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("["), trimmed.hasSuffix("]") {
                section = trimmed.lowercased()
                if section == "[environmentvariables]" {
                    guard envHeader == nil else { throw LocalGameLaunch.Failure(message: "Duplicate bottle environment sections; configuration was left unchanged.") }
                    envHeader = i
                }
            } else if section == "[environmentvariables]", !trimmed.hasPrefix(";"), !trimmed.hasPrefix("#") {
                let key = trimmed.components(separatedBy: "=").first?
                    .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\""))) ?? ""
                if ["SteamAppId", "SteamGameId", variable].contains(key) {
                    throw LocalGameLaunch.Failure(message: "This bottle already sets \(key). Remove that conflicting game identity in CrossOver before enabling a local controller profile.")
                }
            }
        }
        let pair = [marker + profile, "\"\(variable)\" = \"\(profile)\""]
        if let header = envHeader { lines.insert(contentsOf: pair, at: header + 1) }
        else {
            if lines.last == "" { lines.removeLast() }
            lines += ["", "[EnvironmentVariables]"] + pair + [""]
        }
        return lines.joined(separator: newline)
    }

    private static func hasSteamGames(in bottle: URL, games: [InstalledGame]) -> Bool {
        let bottlePath = bottle.resolvingSymlinksInPath().path
        for game in games where game.isSteam {
            if let assigned = (game.bottle ?? game.executable.flatMap { Self.bottle(containing: $0) })?.resolvingSymlinksInPath().path,
               assigned == bottlePath {
                return true
            }
        }
        let fm = FileManager.default
        func hasManifest(in steamapps: URL) -> Bool {
            ((try? fm.contentsOfDirectory(atPath: steamapps.path)) ?? [])
                .contains { $0.hasPrefix("appmanifest_") && $0.hasSuffix(".acf") }
        }
        for programFiles in ["Program Files (x86)", "Program Files"] {
            let steam = bottle.appendingPathComponent("drive_c/\(programFiles)/Steam")
            if hasManifest(in: steam.appendingPathComponent("steamapps")) { return true }
            let vdf = steam.appendingPathComponent("config/libraryfolders.vdf")
            if let text = try? String(contentsOf: vdf, encoding: .utf8) {
                for raw in Libraries.paths(in: text) {
                    if let library = Libraries.translate(raw, inBottle: bottle),
                       hasManifest(in: library.appendingPathComponent("steamapps")) {
                        return true
                    }
                }
            }
        }
        return false
    }

    /// Reconciles persisted identities too, so resetting/removing a profile undoes
    /// its owned environment entry. Existing Wine sessions pick it up after exit.
    static func sync(store: PadStore, games: [InstalledGame], bottles: [URL]) -> [String: String] {
        guard let lock = try? InstallLock.acquireSync() else { return [:] }
        defer { lock.release() }
        return syncUnlocked(store: store, games: games, bottles: bottles)
    }

    static func syncAsync(store: PadStore, games: [InstalledGame], bottles: [URL]) async -> [String: String] {
        guard let lock = try? await InstallLock.acquire() else { return [:] }
        defer { lock.release() }
        return syncUnlocked(store: store, games: games, bottles: bottles)
    }

    private static func syncUnlocked(store: PadStore, games: [InstalledGame], bottles: [URL]) -> [String: String] {
        var byBottle: [String: [InstalledGame]] = [:]
        var notes: [String: String] = [:]
        for game in games where !game.isSteam {
            guard let executable = game.executable, let bottle = game.bottle ?? bottle(containing: executable) else {
                notes[game.appid] = "No containing CrossOver bottle found. Use Launch to choose one."
                continue
            }
            byBottle[bottle.resolvingSymlinksInPath().path, default: []].append(game)
        }
        let roots = Set(bottles.map { $0.resolvingSymlinksInPath().path }).union(byBottle.keys)
        for path in roots {
            let bottle = URL(fileURLWithPath: path, isDirectory: true)
            let local = byBottle[path] ?? []
            let sharedWithSteam = hasSteamGames(in: bottle, games: games)
            let configured = local.filter { game in
                guard let entry = store.games[game.appid] else { return false }
                return !entry.options.isEmpty || entry.diagnose
            }
            let file = bottle.appendingPathComponent("cxbottle.conf")
            do {
                let original = try String(contentsOf: file, encoding: .utf8)
                let profile = (!sharedWithSteam && configured.count == 1) ? configured[0].appid : nil
                // Ambiguous or Steam-shared bottles have no persisted profile: never keep an old winner.
                let updated = try configuration(original, profile: profile)
                if updated != original {
                    guard (try String(contentsOf: file, encoding: .utf8)) == original else {
                        throw LocalGameLaunch.Failure(message: "CrossOver changed this bottle's settings; try again.")
                    }
                    try updated.write(to: file, atomically: true, encoding: .utf8)
                }
                for game in local {
                    if sharedWithSteam {
                        notes[game.appid] = "This bottle also contains Steam games. Normal launches keep Steam's per-game profiles; use a separate bottle for this local game."
                    } else if configured.count > 1 {
                        notes[game.appid] = "Multiple configured profiles share this bottle. Normal launches cannot choose between them; use separate bottles."
                    } else if profile == game.appid {
                        notes[game.appid] = "Profile enabled for normal CrossOver launches. Fully quit this bottle before the next launch."
                    } else if profile != nil {
                        notes[game.appid] = "This bottle uses another executable's configured profile (one game per bottle)."
                    } else {
                        notes[game.appid] = "Uses Every Game's Settings. Customize this game to enable its profile for normal CrossOver launches."
                    }
                }
            } catch {
                for game in local { notes[game.appid] = error.localizedDescription }
            }
        }
        return notes
    }
}

/// Reads CrossOver's launcher metadata; never executes a shortcut or its script.
enum CrossOverShortcuts {
    static func words(_ text: String) -> [String]? {
        var words: [String] = [], word = ""
        var quote: Character?, escaped = false, started = false
        for char in text {
            if escaped { word.append(char); escaped = false; started = true; continue }
            if char == "\\", quote != "'" { escaped = true; continue }
            if let current = quote {
                if char == current { quote = nil } else { word.append(char) }
                started = true
            } else if char == "\"" || char == "'" { quote = char; started = true }
            else if char.isWhitespace {
                if started { words.append(word); word = ""; started = false }
            } else { word.append(char); started = true }
        }
        guard quote == nil, !escaped else { return nil }
        if started { words.append(word) }
        return words
    }

    /// MS-SHLLINK LinkInfo local path, with bounds checks and Unicode support.
    /// https://learn.microsoft.com/en-us/openspecs/windows_protocols/ms-shllink/6813269d-0cc8-4be2-933f-e96e8e3412dc
    static func linkTarget(_ data: Data) -> String? {
        let bytes = Array(data)
        func integer(_ offset: Int, _ count: Int = 4) -> Int? {
            guard offset >= 0, offset <= bytes.count - count else { return nil }
            return (0..<count).reduce(0) { $0 | Int(bytes[offset + $1]) << ($1 * 8) }
        }
        guard bytes.count >= 76, integer(0) == 76,
              Array(bytes[4..<20]) == [1,20,2,0,0,0,0,0,192,0,0,0,0,0,0,70],
              let flags = integer(20), flags & 2 != 0 else { return nil }
        var start = 76
        if flags & 1 != 0 {
            guard let size = integer(start, 2) else { return nil }
            start += 2 + size
        }
        guard let size = integer(start), size >= 28, start <= bytes.count - size,
              let header = integer(start + 4), header >= 28, header <= size,
              let infoFlags = integer(start + 8), infoFlags & 1 != 0 else { return nil }
        func string(_ field: Int, unicode: Bool) -> String? {
            guard let offset = integer(start + field), offset >= header, offset < size else { return nil }
            let begin = start + offset, limit = start + size, step = unicode ? 2 : 1
            var end = begin
            while end + step <= limit {
                if bytes[end] == 0 && (!unicode || bytes[end + 1] == 0) {
                    let data = Data(bytes[begin..<end])
                    return String(data: data, encoding: unicode ? .utf16LittleEndian : .windowsCP1252)
                }
                end += step
            }
            return nil
        }
        if header >= 36, let path = string(28, unicode: true), !path.isEmpty { return path }
        return string(16, unicode: false)
    }

    static func installed(directory: URL = Libraries.programsFolder(),
                          bottles: [URL] = Libraries.bottles()) -> [InstalledGame] {
        let fm = FileManager.default
        guard let walk = fm.enumerator(at: directory, includingPropertiesForKeys: nil,
                                       options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var found: [String: InstalledGame] = [:]
        for case let app as URL in walk where app.pathExtension.lowercased() == "app" {
            guard let data = try? Data(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
                  let info = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
                  let command = info["CrossOverHelperCommand"] as? String,
                  let commandWords = words(command), let first = commandWords.first else { continue }
            var script = URL(fileURLWithPath: first)
            var bottle: URL?
            if let range = script.path.range(of: "/desktopdata/") {
                let candidate = URL(fileURLWithPath: String(script.path[..<range.lowerBound]), isDirectory: true)
                if fm.fileExists(atPath: candidate.appendingPathComponent("cxbottle.conf").path) { bottle = candidate }
                else if let name = info["CXHelperAppBottleName"] as? String {
                    let matches = bottles.filter { $0.lastPathComponent == name }
                    if matches.count == 1 {
                        bottle = matches[0]
                        script = matches[0].appendingPathComponent("desktopdata/" + String(script.path[range.upperBound...]))
                    }
                }
            }
            guard let bottle, let text = try? String(contentsOf: script, encoding: .utf8),
                  let exec = text.split(separator: "\n").first(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("exec ") }),
                  let args = words(String(exec)), let index = args.firstIndex(of: "--start"), index + 1 < args.count,
                  var target = Libraries.translate(args[index + 1], inBottle: bottle) else { continue }
            if target.pathExtension.lowercased() == "lnk" {
                guard let link = try? Data(contentsOf: target), let path = linkTarget(link),
                      let executable = Libraries.translate(path, inBottle: bottle) else { continue }
                target = executable
            }
            guard target.pathExtension.lowercased() == "exe", fm.fileExists(atPath: target.path) else { continue }
            target = target.resolvingSymlinksInPath().standardizedFileURL
            let id = LocalGames.profileID(target)
            // Finder's filename takes precedence over stale CFBundleName metadata.
            let name = app.deletingPathExtension().lastPathComponent
            let iconURL: URL? = (info["CFBundleIconFile"] as? String).flatMap { name in
                let filename = (name as NSString).pathExtension.isEmpty ? name + ".icns" : name
                let icon = app.appendingPathComponent("Contents/Resources").appendingPathComponent(filename)
                return fm.fileExists(atPath: icon.path) ? icon : nil
            }
            if found[id] == nil {
                found[id] = InstalledGame(appid: id, name: name, executable: target, launchScript: script,
                                          bottle: bottle.resolvingSymlinksInPath(), iconURL: iconURL)
            }
        }
        return found.values.sorted { ($0.name, $0.appid) < ($1.name, $1.appid) }
    }
}
