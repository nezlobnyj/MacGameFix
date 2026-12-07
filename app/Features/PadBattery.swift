// Controller battery readings for the menu bar agent: direct IOHID sampling
// for Sony DualSense and DualSense Edge pads (fixing macOS GameController's
// 95% / charging misreporting when full), with GameController fallback for
// all other controllers.
//
// Part of MacGameFix -- https://github.com/MathiasKowoll/MacGameFix
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import GameController
import IOKit.hid

/// The batteries of the connected controllers. DualSense and DualSense Edge
/// pads are read from their raw HID input reports because macOS's
/// GameController translates a full-charge status (0x29) as 95% charging;
/// other controllers (and DualSense pads before a HID sample lands) come from
/// GameController.
@MainActor
enum PadBattery {
    struct Reading: Equatable {
        let name: String
        let level: Int
        /// "charging" or "charged"; empty while it runs on its battery.
        let state: String
        let symbol: String

        static func make(name: String, level: Int, state: String) -> Reading {
            let clamped = min(max(level, 0), 100)
            let step = clamped >= 88 ? "100" : clamped >= 63 ? "75" : clamped >= 38 ? "50" : clamped >= 13 ? "25" : "0"
            return Reading(name: name, level: clamped, state: state,
                           symbol: state == "charging" ? "battery.100percent.bolt" : "battery.\(step)percent")
        }
    }

    enum DualSenseReportParse: Equatable {
        /// Unrelated or short report (e.g. Bluetooth basic 10-byte 0x01 report).
        case ignore
        /// Full DualSense report carrying a battery error or unknown status nibble.
        case unknown
        /// Valid DualSense battery level (0...100) and state ("", "charging", or "charged").
        case reading(level: Int, state: String)
    }

    private static var started = false
    private static var gcObservers: [NSObjectProtocol] = []
    private static var hidMonitor: DualSenseHIDMonitor?

    static func start(onChange: @escaping @Sendable () -> Void) {
        guard !started else { return }
        started = true
        // Without it a process with no window in front sees no controller at all.
        GCController.shouldMonitorBackgroundEvents = true
        gcObservers = [Notification.Name.GCControllerDidConnect, .GCControllerDidDisconnect].map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in onChange() }
        }
        let monitor = DualSenseHIDMonitor(onChange: onChange)
        monitor.start()
        hidMonitor = monitor
    }

    static func stop() {
        guard started else { return }
        started = false
        for observer in gcObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        gcObservers.removeAll()
        hidMonitor?.stop()
        hidMonitor = nil
    }

    /// Triggers a brief one-shot HID sample on every connected DualSense pad.
    static func refresh() {
        hidMonitor?.refresh()
    }

    static func readings() -> [Reading] {
        let gcReadings: [Reading] = GCController.controllers().compactMap { pad in
            guard let battery = pad.battery, battery.batteryState != .unknown else { return nil }
            let level = Int((battery.batteryLevel * 100).rounded())
            let name = (pad.vendorName ?? pad.productCategory).replacingOccurrences(of: " Wireless Controller", with: "")
            let state = battery.batteryState == .charging ? "charging" : battery.batteryState == .full ? "charged" : ""
            return Reading.make(name: name, level: level, state: state)
        }
        return merge(gcReadings: gcReadings, hidReadings: hidMonitor?.readings ?? [])
    }

    /// Decodes the DualSense / DualSense Edge battery byte from a raw USB
    /// (report 0x01, byte 53) or Bluetooth full (report 0x31, byte 54) report,
    /// matching Linux `hid-playstation`'s `dualsense_parse_report`.
    nonisolated static func parseDualSenseReport(reportID: UInt32, report: UnsafeBufferPointer<UInt8>) -> DualSenseReportParse {
        let offset: Int
        switch reportID {
        case 0x01 where report.count >= 54:
            offset = 53
        case 0x31 where report.count >= 55:
            offset = 54
        default:
            return .ignore
        }
        let byte = report[offset]
        let status = byte >> 4
        let rawLevel = Int(byte & 0x0f)
        switch status {
        case 0x0:
            return .reading(level: min(rawLevel * 10 + 5, 100), state: "")
        case 0x1:
            return .reading(level: min(rawLevel * 10 + 5, 100), state: "charging")
        case 0x2:
            return .reading(level: 100, state: "charged")
        default:
            return .unknown
        }
    }

    nonisolated static func parseDualSenseReport(reportID: UInt32, bytes: [UInt8]) -> DualSenseReportParse {
        bytes.withUnsafeBufferPointer { parseDualSenseReport(reportID: reportID, report: $0) }
    }

    /// Replaces matching `GCController` entries with authoritative HID readings
    /// while preserving non-Sony controllers and unmatched fallbacks.
    nonisolated static func merge(gcReadings: [Reading], hidReadings: [Reading]) -> [Reading] {
        guard !hidReadings.isEmpty else { return gcReadings }
        guard !gcReadings.isEmpty else { return hidReadings }

        var candidates: [(score: Int, gcIndex: Int, hidIndex: Int)] = []
        for (gi, gc) in gcReadings.enumerated() {
            for (hi, hid) in hidReadings.enumerated() {
                let score = matchScore(gc: gc, hid: hid)
                if score > 0 {
                    candidates.append((score, gi, hi))
                }
            }
        }
        candidates.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.gcIndex != $1.gcIndex { return $0.gcIndex < $1.gcIndex }
            return $0.hidIndex < $1.hidIndex
        }

        var result = gcReadings
        var usedGC = Set<Int>()
        var usedHID = Set<Int>()
        for candidate in candidates {
            guard !usedGC.contains(candidate.gcIndex), !usedHID.contains(candidate.hidIndex) else { continue }
            result[candidate.gcIndex] = hidReadings[candidate.hidIndex]
            usedGC.insert(candidate.gcIndex)
            usedHID.insert(candidate.hidIndex)
        }
        for (hi, hid) in hidReadings.enumerated() where !usedHID.contains(hi) {
            result.append(hid)
        }
        return result
    }

    private nonisolated static func matchScore(gc: Reading, hid: Reading) -> Int {
        let base: Int
        if gc.name == hid.name {
            base = 10
        } else if gc.name.hasPrefix("DualSense") && hid.name.hasPrefix("DualSense") {
            base = 1
        } else {
            return 0
        }
        if gc.level == hid.level && gc.state == hid.state {
            return base + 4
        }
        if hid.state == "charged" && (gc.state == "charging" || gc.state == "charged") && gc.level >= 85 {
            return base + 3
        }
        if gc.state == hid.state && abs(gc.level - hid.level) <= 10 {
            return base + 2
        }
        return base
    }
}

/// Passive, one-shot IOHID monitor for DualSense (0x0ce6) and DualSense Edge
/// (0x0df2). Samples a single input report on connect and on each periodic
/// refresh, then immediately unregisters the input callback so idle CPU usage
/// stays at zero between polls.
@MainActor
private final class DualSenseHIDMonitor {
    private static let sonyVendorID = 0x054c
    private static let dualSenseProductIDs = [0x0ce6, 0x0df2]
    private static let sampleTimeout: TimeInterval = 0.5

    private final class Entry {
        let device: IOHIDDevice
        let name: String
        let order: Int
        let buffer: UnsafeMutablePointer<UInt8>
        let bufferSize = 128
        var sampling = false
        var callbackRegistered = false
        var timeout: DispatchWorkItem?
        var reading: PadBattery.Reading?
        weak var monitor: DualSenseHIDMonitor?

        init(device: IOHIDDevice, name: String, order: Int, monitor: DualSenseHIDMonitor) {
            self.device = device
            self.name = name
            self.order = order
            self.buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
            self.monitor = monitor
        }

        deinit {
            timeout?.cancel()
            buffer.deallocate()
        }
    }

    private let onChange: @Sendable () -> Void
    private var manager: IOHIDManager?
    private var devices: [UnsafeMutableRawPointer: Entry] = [:]
    private var nextOrder = 0

    init(onChange: @escaping @Sendable () -> Void) {
        self.onChange = onChange
    }

    var readings: [PadBattery.Reading] {
        devices.values
            .sorted { $0.order < $1.order }
            .compactMap(\.reading)
    }

    func start() {
        guard manager == nil else { return }
        let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let matching: [[String: Any]] = Self.dualSenseProductIDs.map { pid in
            [
                kIOHIDVendorIDKey: Self.sonyVendorID,
                kIOHIDProductIDKey: pid,
                kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop,
                kIOHIDDeviceUsageKey: kHIDUsage_GD_GamePad,
            ]
        }
        IOHIDManagerSetDeviceMatchingMultiple(mgr, matching as CFArray)

        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(mgr, { context, _, _, device in
            guard let context else { return }
            MainActor.assumeIsolated {
                Unmanaged<DualSenseHIDMonitor>.fromOpaque(context).takeUnretainedValue().deviceMatched(device)
            }
        }, context)
        IOHIDManagerRegisterDeviceRemovalCallback(mgr, { context, _, _, device in
            guard let context else { return }
            MainActor.assumeIsolated {
                Unmanaged<DualSenseHIDMonitor>.fromOpaque(context).takeUnretainedValue().deviceRemoved(device)
            }
        }, context)

        IOHIDManagerScheduleWithRunLoop(mgr, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        let opened = IOHIDManagerOpen(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
        guard opened == kIOReturnSuccess else {
            IOHIDManagerRegisterDeviceMatchingCallback(mgr, nil, nil)
            IOHIDManagerRegisterDeviceRemovalCallback(mgr, nil, nil)
            IOHIDManagerUnscheduleFromRunLoop(mgr, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
            return
        }
        manager = mgr

        if let current = IOHIDManagerCopyDevices(mgr) as? Set<IOHIDDevice> {
            for device in current {
                deviceMatched(device)
            }
        }
    }

    func stop() {
        guard let mgr = manager else { return }
        manager = nil
        IOHIDManagerRegisterDeviceMatchingCallback(mgr, nil, nil)
        IOHIDManagerRegisterDeviceRemovalCallback(mgr, nil, nil)
        for entry in devices.values {
            entry.monitor = nil
            stopSampling(entry)
        }
        devices.removeAll()
        IOHIDManagerUnscheduleFromRunLoop(mgr, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        IOHIDManagerClose(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
    }

    func refresh() {
        for entry in devices.values {
            beginSample(entry)
        }
    }

    private func deviceMatched(_ device: IOHIDDevice) {
        let key = Unmanaged.passUnretained(device).toOpaque()
        guard devices[key] == nil else { return }
        let rawName = IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String
        let pid = (IOHIDDeviceGetProperty(device, kIOHIDProductIDKey as CFString) as? NSNumber)?.intValue ?? 0
        let fallback = pid == 0x0df2 ? "DualSense Edge" : "DualSense"
        let base = (rawName?.isEmpty == false ? rawName! : fallback)
        let name = base.replacingOccurrences(of: " Wireless Controller", with: "")
        let entry = Entry(device: device, name: name, order: nextOrder, monitor: self)
        nextOrder += 1
        devices[key] = entry
        beginSample(entry)
    }

    private func deviceRemoved(_ device: IOHIDDevice) {
        let key = Unmanaged.passUnretained(device).toOpaque()
        guard let entry = devices.removeValue(forKey: key) else { return }
        let hadReading = entry.reading != nil
        entry.monitor = nil
        stopSampling(entry)
        if hadReading {
            onChange()
        }
    }

    private func beginSample(_ entry: Entry) {
        guard entry.monitor === self else { return }
        entry.sampling = true
        if !entry.callbackRegistered {
            entry.callbackRegistered = true
            let ctx = Unmanaged.passUnretained(entry).toOpaque()
            IOHIDDeviceRegisterInputReportCallback(entry.device, entry.buffer, entry.bufferSize, { context, _, _, _, reportID, report, length in
                guard let context, length > 0 else { return }
                MainActor.assumeIsolated {
                    let entry = Unmanaged<Entry>.fromOpaque(context).takeUnretainedValue()
                    guard entry.sampling else { return }
                    let bytes = UnsafeBufferPointer(start: report, count: length)
                    let parsed = PadBattery.parseDualSenseReport(reportID: reportID, report: bytes)
                    let changed: Bool
                    switch parsed {
                    case .ignore:
                        return
                    case .unknown:
                        entry.sampling = false
                        changed = entry.reading != nil
                        entry.reading = nil
                    case .reading(let level, let state):
                        entry.sampling = false
                        let next = PadBattery.Reading.make(name: entry.name, level: level, state: state)
                        changed = entry.reading != next
                        entry.reading = next
                    }
                    // Unregister on the next run-loop turn so we never mutate
                    // IOHIDDevice's callback table re-entrantly inside delivery.
                    DispatchQueue.main.async { [weak entry] in
                        MainActor.assumeIsolated {
                            guard let entry, let monitor = entry.monitor else { return }
                            monitor.finishSample(entry, changed: changed)
                        }
                    }
                }
            }, ctx)
        }
        entry.timeout?.cancel()
        let timeout = DispatchWorkItem { [weak self, weak entry] in
            MainActor.assumeIsolated {
                guard let self, let entry, entry.monitor === self else { return }
                self.stopSampling(entry)
            }
        }
        entry.timeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.sampleTimeout, execute: timeout)
    }

    private func finishSample(_ entry: Entry, changed: Bool) {
        if !entry.sampling {
            stopSampling(entry)
        }
        if changed {
            onChange()
        }
    }

    private func stopSampling(_ entry: Entry) {
        entry.sampling = false
        entry.timeout?.cancel()
        entry.timeout = nil
        if entry.callbackRegistered {
            entry.callbackRegistered = false
            IOHIDDeviceRegisterInputReportCallback(entry.device, entry.buffer, entry.bufferSize, nil, nil)
        }
    }
}
