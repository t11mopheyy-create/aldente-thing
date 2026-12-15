// Power telemetry: cheap SMC reads every second, chip energy (IOReport) and
// battery details only while the popover is open.
//
//   PSTR  whole-Mac power draw, W (float)          — menu bar + MacBook node
//   PDTR  power coming in through the DC port, W   — charger node
//   B0AC × B0AV  battery pack current × voltage    — + charging / − discharging
//   IOReport "Energy Model": CPU / GPU / ANE / DRAM energy deltas — Chip node
//   Tp** / Te**  CPU core die temperatures (performance / efficiency clusters)
//   DnJV × DnJI  voltage × current a USB-C port n gives to a device (iPhone etc.)
//   /Library/Preferences/com.apple.powerd.charging.plist — macOS charge-limit policy
//
// None of this needs root. One SMC read is ~0.2 ms; nothing runs while the
// menu bar shows only the mode icon and the popover is closed.

import Foundation
import IOKit
import IOKit.ps

struct ChipPower: Equatable {
    var cpu = 0.0, gpu = 0.0, ane = 0.0, dram = 0.0
    var total: Double { cpu + gpu + ane + dram }
}

struct BatteryInfo: Equatable {
    var percent: Int?
    var minutesToEmpty: Int?
    var minutesToFull: Int?
    var isCharging = false
    var isCharged = false
    var onAC = false
    var adapterWatts: Int?
    var adapterName: String?
    var chargeLimit: Int?        // macOS charge limit / optimized-charging hold, if active
    var limitDrains = false      // macOS lets the battery run the Mac down to that limit
    var optimizedHold = false    // the hold comes from Optimized Battery Charging
}

struct PortPower: Equatable {
    var port: Int
    var volts: Double
    var amps: Double
    var watts: Double { volts * amps }
}

struct CPUTemperature: Equatable {
    var average: Double
    var hottest: Double
}

struct PowerSample: Equatable {
    var system = 0.0      // W the whole Mac draws right now
    var adapterIn = 0.0   // W entering through the charging port
    var battery = 0.0     // W, + into the battery, − out of it
    var chip: ChipPower?
    var cpuTemperature: CPUTemperature?
    var ports: [PortPower] = []   // USB-C ports powering devices; already part of `system`
    var info = BatteryInfo()
    var plugged: Bool { info.onAC || adapterIn > 0.5 }
    var portsWatts: Double { ports.reduce(0) { $0 + $1.watts } }
}

// MARK: - SMC

final class SMC {
    private var connection: io_connect_t = 0
    private var keyInfo: [UInt32: SMCKeyInfo] = [:]
    private var missing: Set<UInt32> = []
    private static let floatType = code("flt ")

    init?() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        guard IOServiceOpen(service, mach_task_self_, 0, &connection) == KERN_SUCCESS else { return nil }
    }

    deinit { if connection != 0 { IOServiceClose(connection) } }

    private static func code(_ key: String) -> UInt32 {
        key.utf8.reduce(0) { $0 << 8 | UInt32($1) }
    }

    private func call(_ input: inout SMCParam) -> SMCParam? {
        var output = SMCParam()
        var outputSize = MemoryLayout<SMCParam>.stride
        let result = IOConnectCallStructMethod(connection, 2, &input, MemoryLayout<SMCParam>.stride, &output, &outputSize)
        guard result == KERN_SUCCESS, output.result == 0 else { return nil }
        return output
    }

    private func read(_ key: String) -> (type: UInt32, bytes: [UInt8])? {
        let k = SMC.code(key)
        if missing.contains(k) { return nil }
        if keyInfo[k] == nil {
            var request = SMCParam()
            request.key = k
            request.data8 = 9 // read key info
            guard let reply = call(&request) else { missing.insert(k); return nil }
            keyInfo[k] = reply.keyInfo
        }
        guard let info = keyInfo[k] else { return nil }
        var request = SMCParam()
        request.key = k
        request.keyInfo.dataSize = info.dataSize
        request.data8 = 5 // read bytes
        guard let reply = call(&request) else { return nil }
        let count = min(Int(info.dataSize), 32)
        let bytes = withUnsafeBytes(of: reply.bytes) { Array($0.prefix(count)) }
        return (info.dataType, bytes)
    }

    func float(_ key: String) -> Double? {
        guard let (type, bytes) = read(key), type == SMC.floatType, bytes.count == 4 else { return nil }
        let value = bytes.withUnsafeBytes { $0.loadUnaligned(as: Float32.self) }
        return value.isFinite ? Double(value) : nil
    }

    /// Every key with one of the prefixes whose float value lies in `range` right now.
    /// Walks the whole SMC key list (~2300 keys, ~0.3 s): call once.
    func floatKeys(prefixes: [String], range: ClosedRange<Double>) -> [String] {
        guard let (_, b) = read("#KEY"), b.count == 4 else { return [] }
        let count = Int(UInt32(b[0]) << 24 | UInt32(b[1]) << 16 | UInt32(b[2]) << 8 | UInt32(b[3]))
        var found: [String] = []
        for index in 0..<count {
            var request = SMCParam()
            request.data8 = 8 // key at index
            request.data32 = UInt32(index)
            guard let reply = call(&request) else { continue }
            let k = reply.key
            let bytes = [UInt8(k >> 24 & 0xff), UInt8(k >> 16 & 0xff), UInt8(k >> 8 & 0xff), UInt8(k & 0xff)]
            guard let name = String(bytes: bytes, encoding: .ascii),
                  prefixes.contains(where: { name.hasPrefix($0) }),
                  let value = float(name), range.contains(value) else { continue }
            found.append(name)
        }
        return found
    }

    /// Pack current × voltage. Apple-silicon SMC keeps these two little-endian;
    /// the voltage range decides the byte order so a firmware change can't flip the sign.
    func batteryWatts() -> Double? {
        guard let (_, a) = read("B0AC"), let (_, v) = read("B0AV"), a.count >= 2, v.count >= 2 else { return nil }
        let plausible = 5_000.0...20_000.0
        let littleEndian = plausible.contains(Double(UInt16(v[0]) | UInt16(v[1]) << 8))
        let millivolts = littleEndian ? Double(UInt16(v[0]) | UInt16(v[1]) << 8) : Double(UInt16(v[0]) << 8 | UInt16(v[1]))
        let rawCurrent = littleEndian ? UInt16(a[0]) | UInt16(a[1]) << 8 : UInt16(a[0]) << 8 | UInt16(a[1])
        guard plausible.contains(millivolts) else { return nil }
        return Double(Int16(bitPattern: rawCurrent)) * millivolts / 1_000_000
    }
}

// MARK: - Chip energy (IOReport)

final class ChipEnergy {
    private enum Part { case cpu, gpu, ane, dram }

    private let subscription: IOReportSubscriptionRef
    private let channels: CFMutableDictionary
    private var previous: CFDictionary?
    private var previousTime: UInt64 = 0

    init?() {
        guard let group = IOReportCopyChannelsInGroup("Energy Model" as CFString, nil, 0, 0, 0) else { return nil }
        let all = group as NSDictionary
        guard let list = all["IOReportChannels"] as? [NSDictionary] else { return nil }
        // Subscribe to the ~10 channels we sum instead of all ~200: sampling gets cheaper.
        let wanted = list.filter { ChipEnergy.part(of: $0 as CFDictionary) != nil }
        guard !wanted.isEmpty else { return nil }
        let desired = NSMutableDictionary(dictionary: all)
        desired["IOReportChannels"] = wanted
        var subscribed: Unmanaged<CFMutableDictionary>?
        guard let sub = IOReportCreateSubscription(nil, unsafeBitCast(desired, to: CFMutableDictionary.self), &subscribed, 0, nil),
              let subscribedChannels = subscribed?.takeRetainedValue() else { return nil }
        subscription = sub
        channels = subscribedChannels
    }

    private static func part(of channel: CFDictionary) -> Part? {
        guard let name = IOReportChannelGetChannelName(channel) as String? else { return nil }
        if name.hasSuffix("CPU Energy") { return .cpu }
        if name == "GPU Energy" { return .gpu }
        if name == "ANE" || name.hasPrefix("ANE") && !name.contains("SRAM") { return .ane }
        if name == "DRAM" { return .dram }
        return nil
    }

    private static func joules(_ value: Int64, unit: String) -> Double {
        switch unit.trimmingCharacters(in: .whitespaces) {
        case "mJ": return Double(value) / 1e3
        case "uJ": return Double(value) / 1e6
        case "nJ": return Double(value) / 1e9
        default: return Double(value)
        }
    }

    /// Forget the baseline so the next reading doesn't average over a long gap.
    func reset() { previous = nil }

    /// Average power since the previous call; nil on the first call.
    func sample() -> ChipPower? {
        guard let now = IOReportCreateSamples(subscription, channels, nil) else { return nil }
        let time = DispatchTime.now().uptimeNanoseconds
        defer { previous = now; previousTime = time }
        guard let before = previous,
              let delta = IOReportCreateSamplesDelta(before, now, nil),
              let list = (delta as NSDictionary)["IOReportChannels"] as? [NSDictionary] else { return nil }
        let seconds = Double(time - previousTime) / 1e9
        guard seconds > 0.05 else { return nil }
        var power = ChipPower()
        for item in list {
            let channel = item as CFDictionary
            guard let part = ChipEnergy.part(of: channel) else { continue }
            let unit = IOReportChannelGetUnitLabel(channel) as String? ?? ""
            let watts = ChipEnergy.joules(IOReportSimpleGetIntegerValue(channel, 0), unit: unit) / seconds
            switch part {
            case .cpu: power.cpu += watts
            case .gpu: power.gpu += watts
            case .ane: power.ane += watts
            case .dram: power.dram += watts
            }
        }
        return power
    }
}

// MARK: - Monitor

final class PowerMonitor: ObservableObject {
    /// Full sample, published only while the popover is open.
    @Published private(set) var sample = PowerSample()
    /// Whole-Mac watts, once a second while the menu bar shows watts.
    var onSystemWatts: ((Double) -> Void)?

    // Main-thread demand.
    private var wantMenuBar = false
    private var wantDetail = false
    private var paused = false

    // Owned by `queue`.
    private let queue = DispatchQueue(label: "studio.litvin.aldente-thing.power", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var smc: SMC?
    private var chip: ChipEnergy?
    private var chipTried = false
    private var cpuTemperatureKeys: [String]?
    private var detailed = false
    private var ticks = 0
    private var needInfo = true
    private var last = PowerSample()
    private var freshStart = true   // next detailed sample: take raw values, no smoothing
    /// Weight of a new reading in the popover's moving average (~3 s): flows glide, not jump.
    private static let smoothing = 0.35
    private var powerSourceLoop: CFRunLoopSource?

    init() {
        // Plug / unplug: refresh battery details at once instead of on the next 5 s pass.
        let context = Unmanaged.passUnretained(self).toOpaque()
        if let source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            Unmanaged<PowerMonitor>.fromOpaque(context).takeUnretainedValue().powerSourceChanged()
        }, context)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
            powerSourceLoop = source
        }
    }

    func configure(menuBar: Bool, detail: Bool) {
        wantMenuBar = menuBar
        wantDetail = detail
        apply()
    }

    func setPaused(_ value: Bool) {
        paused = value
        apply()
    }

    /// Serves a canned sample (snapshot rendering, no hardware access).
    func show(_ value: PowerSample) { sample = value }

    private func powerSourceChanged() {
        queue.async { [self] in
            needInfo = true
            if detailed { tick() }
        }
    }

    private func apply() {
        let run = !paused && (wantMenuBar || wantDetail)
        let detail = wantDetail && !paused
        queue.async { [self] in
            let opening = detail && !detailed
            detailed = detail
            if run && timer == nil {
                let t = DispatchSource.makeTimerSource(queue: queue)
                t.schedule(deadline: .now(), repeating: .seconds(1), leeway: .milliseconds(200))
                t.setEventHandler { [weak self] in self?.tick() }
                t.resume()
                timer = t
            } else if !run, let t = timer {
                t.cancel()
                timer = nil
            }
            if opening {
                // Baseline now, real chip numbers a quarter second later.
                needInfo = true
                freshStart = true
                chip?.reset()
                tick()
                queue.asyncAfter(deadline: .now() + 0.25) { [self] in if detailed { tick() } }
            }
        }
    }

    private func tick() {
        if smc == nil { smc = SMC() }
        var s = last
        let rawSystem = max(smc?.float("PSTR") ?? 0, 0)
        s.system = rawSystem
        if detailed {
            let fresh = freshStart
            freshStart = false
            let k = fresh ? 1 : PowerMonitor.smoothing
            func ease(_ old: Double, _ new: Double) -> Double { old + (new - old) * k }
            s.system = ease(last.system, rawSystem)
            s.adapterIn = ease(last.adapterIn, max(smc?.float("PDTR") ?? 0, 0))
            s.battery = ease(last.battery, smc?.batteryWatts() ?? 0)
            if !chipTried { chipTried = true; chip = ChipEnergy() }
            if let c = chip?.sample() {
                if let old = last.chip, !fresh {
                    s.chip = ChipPower(cpu: ease(old.cpu, c.cpu), gpu: ease(old.gpu, c.gpu),
                                       ane: ease(old.ane, c.ane), dram: ease(old.dram, c.dram))
                } else {
                    s.chip = c
                }
            }
            s.ports = readPorts().map { port in
                guard !fresh, let old = last.ports.first(where: { $0.port == port.port }) else { return port }
                return PortPower(port: port.port, volts: ease(old.volts, port.volts), amps: ease(old.amps, port.amps))
            }
            if needInfo || ticks % 2 == 0 {
                s.cpuTemperature = readCPUTemperature()
            }
            if needInfo || ticks % 5 == 0 {
                s.info = readBatteryInfo()
                needInfo = false
            }
        }
        ticks &+= 1
        last = s
        let publish = detailed
        DispatchQueue.main.async { [self] in
            onSystemWatts?(rawSystem) // the menu bar smooths on its own
            if publish && sample != s { sample = s }
        }
    }

    private func readCPUTemperature() -> CPUTemperature? {
        guard let smc else { return nil }
        if cpuTemperatureKeys == nil {
            // Apple-silicon CPU cluster die sensors: Tp = performance cores, Te = efficiency cores.
            cpuTemperatureKeys = smc.floatKeys(prefixes: ["Tp", "Te"], range: 5...130)
        }
        let values = (cpuTemperatureKeys ?? []).compactMap { smc.float($0) }.filter { (5...130).contains($0) }
        guard !values.isEmpty else { return nil }
        return CPUTemperature(average: values.reduce(0, +) / Double(values.count), hottest: values.max() ?? 0)
    }

    private func readPorts() -> [PortPower] {
        guard let smc else { return [] }
        return (1...4).compactMap { n in
            guard let volts = smc.float("D\(n)JV"), let amps = smc.float("D\(n)JI"),
                  volts > 0.5, amps > 0, volts * amps > 0.3 else { return nil }
            return PortPower(port: n, volts: volts, amps: amps)
        }
    }

    /// macOS's own charge policy (Battery › Charging limit, optimized charging hold).
    /// Private format, read best-effort: an NSKeyedArchiver blob of ChargeCtrlPolicy objects.
    private func readChargePolicy() -> (limit: Int, drains: Bool, optimized: Bool)? {
        let url = URL(fileURLWithPath: "/Library/Preferences/com.apple.powerd.charging.plist")
        guard let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let blob = plist["policies"] as? Data,
              let archive = try? PropertyListSerialization.propertyList(from: blob, format: nil) as? [String: Any],
              let objects = archive["$objects"] as? [Any] else { return nil }
        var size = 37
        var boot = [CChar](repeating: 0, count: size)
        if sysctlbyname("kern.bootsessionuuid", &boot, &size, nil, 0) == 0,
           let saved = plist["bootSessionUUID"] as? String,
           saved != String(cString: boot) { return nil } // left over from an earlier boot
        let policies = objects.compactMap { $0 as? [String: Any] }
            .filter { $0["soclimit"] != nil && ($0["terminated"] as? Bool) != true }
        guard let limit = policies.compactMap({ $0["soclimit"] as? Int }).filter({ $0 > 0 && $0 < 100 }).min() else { return nil }
        let drains = policies.contains { ($0["drain"] as? Bool) == true }
        let optimized = objects.contains { ($0 as? String) == "optimizedChargeLimit" }
        return (limit, drains, optimized)
    }

    private func readBatteryInfo() -> BatteryInfo {
        var info = BatteryInfo()
        if let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
           let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] {
            for source in list {
                guard let d = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any],
                      (d[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType else { continue }
                if let current = d[kIOPSCurrentCapacityKey] as? Int {
                    let max = (d[kIOPSMaxCapacityKey] as? Int).flatMap { $0 > 0 ? $0 : nil } ?? 100
                    info.percent = Int((Double(current) * 100 / Double(max)).rounded())
                }
                if let t = d[kIOPSTimeToEmptyKey] as? Int, t > 0 { info.minutesToEmpty = t }
                if let t = d[kIOPSTimeToFullChargeKey] as? Int, t > 0 { info.minutesToFull = t }
                info.isCharging = d[kIOPSIsChargingKey] as? Bool ?? false
                info.isCharged = d[kIOPSIsChargedKey] as? Bool ?? false
                info.onAC = (d[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue
            }
        }
        if info.onAC, let adapter = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any] {
            info.adapterWatts = adapter[kIOPSPowerAdapterWattsKey] as? Int
            info.adapterName = adapter["Name"] as? String
        }
        if let policy = readChargePolicy() {
            info.chargeLimit = policy.limit
            info.limitDrains = policy.drains
            info.optimizedHold = policy.optimized
        }
        return info
    }
}
