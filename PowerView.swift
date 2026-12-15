// The popover: header, live power flow (FlowView.swift), chip and battery facts,
// the four mode buttons and the menu bar style switch.
//
// Nothing here animates on a timer: SwiftUI redraws a few labels once a second,
// the diagram's motion runs in Core Animation.

import AppKit
import SwiftUI

func durationText(_ minutes: Int) -> String {
    String(format: "%d:%02d", minutes / 60, minutes % 60)
}

/// Plain-language reading of a sample for the header.
struct PowerStory {
    let headline: String
    let detail: String

    init(_ s: PowerSample) {
        let info = s.info
        if !s.plugged {
            headline = "On battery"
            detail = info.minutesToEmpty.map { "\(durationText($0)) left" } ?? "Estimating…"
        } else if s.battery < -0.3 {
            let fromBattery = max(s.system - min(s.adapterIn, s.system), 0)
            if let limit = info.chargeLimit, info.limitDrains, (info.percent ?? 0) > limit {
                headline = "Charging on hold · draining to \(limit)%"
                detail = info.optimizedHold ? "Optimized charging" : "macOS limit"
            } else if s.adapterIn < 0.5 {
                headline = "Charger gives ~0 W · battery runs the Mac"
                detail = "Draining"
            } else {
                headline = "Charger too weak · battery adds \(flowText(fromBattery, step: flowStep(forSystem: s.system)))"
                detail = "Draining"
            }
        } else if s.battery > 0.3 {
            headline = "Charging battery +\(flowText(s.battery, step: flowStep(forSystem: s.system)))"
            detail = info.minutesToFull.map { "\(durationText($0)) to full" } ?? "Charging"
        } else {
            headline = "Charger covers everything · battery rests"
            if info.isCharged || (info.percent ?? 0) >= 100 {
                detail = "Charged"
            } else if let limit = info.chargeLimit {
                detail = "Held at \(limit)%"
            } else {
                detail = "On hold"
            }
        }
    }
}

struct PowerPopoverLive: View {
    @ObservedObject var power: PowerMonitor
    @ObservedObject var controls: Controls

    var body: some View {
        PowerPopover(sample: power.sample, controls: controls)
    }
}

struct PowerPopover: View {
    let sample: PowerSample
    @ObservedObject var controls: Controls

    static let width: CGFloat = 384
    static let padding: CGFloat = 16          // content width 352 = diagram width
    private static let rowInset: CGFloat = 12 // chip line and facts share their left/right edges

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            FlowDiagram(sample: sample)
                .frame(width: FlowDiagram.size.width, height: FlowDiagram.size.height)
            chipLine
                .padding(.top, -2)
            facts
            Divider().padding(.vertical, 2)
            modeTiles
            Divider().padding(.vertical, 2)
            footer
        }
        .padding(PowerPopover.padding)
        .frame(width: PowerPopover.width)
    }

    // Two rows; the status line and the time on the right share one baseline.
    private var header: some View {
        let story = PowerStory(sample)
        return VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(wattsNumber(sample.system))
                        .font(.system(size: 32, weight: .semibold, design: .rounded).monospacedDigit())
                    Text("W")
                        .font(.system(size: 17, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 12)
                HStack(alignment: .center, spacing: 5) {
                    Text(sample.info.percent.map { "\($0)%" } ?? "—")
                        .font(.system(size: 17, weight: .semibold, design: .rounded).monospacedDigit())
                    Image(systemName: batterySymbol(percent: sample.info.percent, charging: sample.battery > 0.3 && sample.plugged))
                        .font(.system(size: 18))
                        .foregroundStyle(.secondary)
                }
            }
            HStack(alignment: .firstTextBaseline) {
                Text(story.headline)
                    .lineLimit(1)
                Spacer(minLength: 12)
                Text(story.detail)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(.secondary)
        }
    }

    /// Items spread edge to edge: equal side insets, equal gaps.
    private func spread<V: View>(_ items: [V]) -> some View {
        HStack(spacing: 0) {
            ForEach(items.indices, id: \.self) { i in
                if i > 0 { Spacer(minLength: 4) }
                items[i].layoutPriority(1)
            }
        }
        .padding(.horizontal, PowerPopover.rowInset)
    }

    @ViewBuilder private var chipLine: some View {
        if let chip = sample.chip {
            spread([
                chipStat("CPU", chip.cpu, help: "Processor cores"),
                chipStat("GPU", chip.gpu, help: "Graphics"),
                chipStat("AI", chip.ane, help: "Neural Engine (AI cores)"),
                chipStat("RAM", chip.dram, help: "Unified memory", last: true),
            ])
        }
    }

    private func chipStat(_ name: String, _ watts: Double, help: String, last: Bool = false) -> some View {
        HStack(spacing: last ? 2 : 7) {
            Text(name)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.secondary)
            // Fixed box, number right after its name, so nothing shifts between 9.9 and 10;
            // the last one hugs the right edge to line up with the facts box below.
            Text(wattsNumber(watts))
                .font(.system(size: 12.5, weight: .semibold, design: .rounded).monospacedDigit())
                .lineLimit(1)
                .fixedSize()
                .frame(minWidth: 26, alignment: last ? .trailing : .leading)
        }
        .fixedSize()
        .help("\(help): \(wattsExact(watts))")
    }

    private var facts: some View {
        let info = sample.info
        var cells: [(icon: String, text: String, help: String)] = []
        // Always two cells, charger left and CPU right, so the row stays balanced.
        if sample.plugged, let rated = info.adapterWatts {
            cells.append(("powerplug", "\(rated) W max", (info.adapterName ?? "Charger") + " · can deliver up to \(rated) W"))
        } else {
            cells.append(("powerplug", sample.plugged ? "Charger" : "No charger", "No charger connected"))
        }
        if let cpu = sample.cpuTemperature {
            cells.append(("thermometer.medium", String(format: "CPU %.0f °C", cpu.average),
                          String(format: "CPU cores: average %.0f °C, hottest %.0f °C", cpu.average, cpu.hottest)))
        }
        return spread(cells.map { cell in
            HStack(spacing: 5) {
                Image(systemName: cell.icon).font(.system(size: 13, weight: .medium))
                Text(cell.text).font(.system(size: 12, weight: .medium).monospacedDigit())
            }
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.8) // never wider than the popover: shrink a touch instead
            .help(cell.help)
        })
        .frame(maxWidth: .infinity)
        .frame(height: 32)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.055)))
    }

    private var modeTiles: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                ForEach(AwakeMode.allCases) { mode in
                    ModeTile(mode: mode, selected: controls.mode == mode) { controls.selectMode(mode) }
                }
            }
            Text(controls.mode.status)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Text("Menu bar")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.secondary)
            StyleSwitch(selection: controls.style) { controls.selectStyle($0) }
            Spacer()
            QuitButton { controls.quit() }
        }
    }
}

struct ModeGlyph: View {
    let mode: AwakeMode

    var body: some View {
        switch mode {
        case .closedLid:
            // The plus hangs off the bolt's corner; shift the pair so the bolt + plus
            // block, not the bolt alone, sits on the tile's centre line.
            Image(systemName: "bolt.fill")
                .overlay(alignment: .topTrailing) {
                    Image(systemName: "plus")
                        .font(.system(size: 9.5, weight: .black))
                        .offset(x: 8, y: -2)
                }
                .offset(x: -4)
        case .display:
            Image(systemName: "bolt.fill")
        case .system:
            Image(systemName: "cup.and.saucer.fill")
        case .off:
            Image(systemName: "moon.zzz.fill")
        }
    }
}

struct ModeTile: View {
    let mode: AwakeMode
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        Button(action: action) {
            VStack(spacing: 6) {
                ModeGlyph(mode: mode)
                    .font(.system(size: 19, weight: .semibold))
                    .frame(height: 22) // same optical slot for every glyph
                Text(mode.caption)
                    .font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(selected ? Color(nsColor: .windowBackgroundColor) : Color.primary.opacity(hovering ? 0.9 : 0.6))
            .frame(maxWidth: .infinity)
            .frame(height: 64)
            .background(shape.fill(Color.primary.opacity(selected ? 0.88 : (hovering ? 0.10 : 0.05))))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(mode.help)
    }
}

struct StyleSwitch: View {
    let selection: MenuBarStyle
    let select: (MenuBarStyle) -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(MenuBarStyle.allCases) { style in
                Button { select(style) } label: {
                    Text(style.title)
                        .font(.system(size: 12.5, weight: selection == style ? .semibold : .medium))
                        .foregroundStyle(selection == style ? Color.primary : Color.secondary)
                        .padding(.horizontal, 12)
                        .frame(height: 24)
                        .background(Capsule().fill(selection == style ? Color.primary.opacity(0.15) : .clear))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(style.help)
            }
        }
        .padding(2) // 28 pt track, same height as the quit button
        .background(Capsule().fill(Color.primary.opacity(0.06)))
    }
}

struct QuitButton: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "power")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(hovering ? Color.primary : Color.secondary)
                .frame(width: 28, height: 28)
                .background(Circle().fill(Color.primary.opacity(hovering ? 0.16 : 0.07)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut("q", modifiers: .command)
        .onHover { hovering = $0 }
        .help("Quit aldente-thing \(appVersion) (⌘Q)")
    }
}

// MARK: - Snapshots (`aldente-thing --snapshot <dir>`)

/// Puts the popover content in demo states into a window behind all others
/// and captures each with screencapture (needs no screen-recording grant for own windows).
@MainActor
func renderSnapshots(to directory: String) {
    let folder = URL(fileURLWithPath: directory)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    NSApplication.shared.setActivationPolicy(.accessory)

    var battery = PowerSample(system: 24.6, adapterIn: 0, battery: -24.2,
                              chip: ChipPower(cpu: 4.1, gpu: 1.2, ane: 0, dram: 0.9),
                              cpuTemperature: CPUTemperature(average: 58, hottest: 71))
    battery.info = BatteryInfo(percent: 87, minutesToEmpty: 312)

    var charging = PowerSample(system: 19.3, adapterIn: 46, battery: 25.0,
                               chip: ChipPower(cpu: 4.6, gpu: 1.5, ane: 0, dram: 0.5),
                               cpuTemperature: CPUTemperature(average: 61, hottest: 74))
    charging.info = BatteryInfo(percent: 54, minutesToFull: 65, isCharging: true, onAC: true, adapterWatts: 96,
                                adapterName: "96W USB-C Power Adapter")

    var resting = PowerSample(system: 17.3, adapterIn: 18.4, battery: 0,
                              chip: ChipPower(cpu: 5.2, gpu: 0.6, ane: 0, dram: 0.4),
                              cpuTemperature: CPUTemperature(average: 55, hottest: 63))
    resting.info = BatteryInfo(percent: 100, isCharged: true, onAC: true, adapterWatts: 96,
                               )

    var weak = PowerSample(system: 38.0, adapterIn: 29.8, battery: -8.2,
                           chip: ChipPower(cpu: 14.5, gpu: 3.8, ane: 0.2, dram: 0.6),
                           cpuTemperature: CPUTemperature(average: 78, hottest: 92))
    weak.info = BatteryInfo(percent: 63, onAC: true, adapterWatts: 30)

    var usbBrick = PowerSample(system: 9.7, adapterIn: 0.03, battery: -8.6,
                               chip: ChipPower(cpu: 1.1, gpu: 0.4, ane: 0, dram: 0.3),
                               cpuTemperature: CPUTemperature(average: 52, hottest: 60))
    usbBrick.info = BatteryInfo(percent: 98, onAC: true, adapterWatts: 8, adapterName: "usb brick",
                                )

    var draining = PowerSample(system: 25.6, adapterIn: 0.11, battery: -25.6,
                               chip: ChipPower(cpu: 6.2, gpu: 1.4, ane: 0, dram: 0.9),
                               cpuTemperature: CPUTemperature(average: 63, hottest: 78),
                               ports: [PortPower(port: 1, volts: 5.19, amps: 2.03)])
    draining.info = BatteryInfo(percent: 93, onAC: true, adapterWatts: 100,
                                chargeLimit: 80, limitDrains: true, optimizedHold: true)

    var held = PowerSample(system: 21.4, adapterIn: 23.0, battery: 0,
                           chip: ChipPower(cpu: 3.9, gpu: 1.0, ane: 0, dram: 0.7),
                           cpuTemperature: CPUTemperature(average: 57, hottest: 66),
                           ports: [PortPower(port: 1, volts: 5.19, amps: 2.03)])
    held.info = BatteryInfo(percent: 80, onAC: true, adapterWatts: 100,
                            chargeLimit: 80, limitDrains: true)

    var heavy = PowerSample(system: 49.9, adapterIn: 0, battery: -49.5,
                            chip: ChipPower(cpu: 30.8, gpu: 0.9, ane: 0, dram: 1.2),
                            cpuTemperature: CPUTemperature(average: 90, hottest: 101))
    heavy.info = BatteryInfo(percent: 81, minutesToEmpty: 195)

    var idle = PowerSample(system: 7.36, adapterIn: 0, battery: -7.2,
                           chip: ChipPower(cpu: 0.6, gpu: 0.2, ane: 0, dram: 0.3),
                           cpuTemperature: CPUTemperature(average: 41, hottest: 46))
    idle.info = BatteryInfo(percent: 81, minutesToEmpty: 702)

    let states: [(String, PowerSample, AwakeMode, MenuBarStyle)] = [
        ("8_heavy", heavy, .display, .watts),
        ("9_idle", idle, .display, .watts),
        ("6_limit_drain_iphone", draining, .display, .watts),
        ("7_held_at_limit_iphone", held, .display, .watts),
        ("1_battery", battery, .system, .watts),
        ("2_charging", charging, .display, .watts),
        ("3_resting", resting, .off, .icon),
        ("4_weak_charger", weak, .closedLid, .watts),
        ("5_usb_brick", usbBrick, .display, .watts),
    ]
    for (name, sample, mode, style) in states {
        let controls = Controls()
        controls.mode = mode
        controls.style = style
        let host = NSHostingView(rootView: PowerPopover(sample: sample, controls: controls))
        let size = host.fittingSize
        let window = NSWindow(contentRect: NSRect(x: 60, y: 60, width: size.width, height: size.height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = NSColor(white: 0.13, alpha: 1)
        window.contentView = host
        window.orderBack(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        let path = folder.appendingPathComponent("\(name).png").path
        let capture = Process()
        capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        capture.arguments = ["-x", "-o", "-l", "\(window.windowNumber)", path]
        try? capture.run()
        capture.waitUntilExit()
        window.orderOut(nil)
        print(path)
    }
}

// MARK: - Live recording (`aldente-thing --record <dir> [seconds-between-frames] [minutes]`)

/// Renders the live popover content in a window kept behind all others and saves a
/// frame plus a log line every `interval` seconds. Doesn't touch the running copy.
@MainActor
func recordLive(to directory: String, interval: Double, minutes: Double) {
    final class Counter { var frame = 0 }
    let folder = URL(fileURLWithPath: directory)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated], reason: "Recording the power popover")

    let controls = Controls()
    controls.mode = UserDefaults.standard.string(forKey: "awakeMode").flatMap(AwakeMode.init(rawValue:)) ?? .off
    controls.style = UserDefaults.standard.string(forKey: "menuBarStyle").flatMap(MenuBarStyle.init(stored:)) ?? .icon
    let monitor = PowerMonitor()
    monitor.configure(menuBar: false, detail: true)
    let host = NSHostingView(rootView: PowerPopoverLive(power: monitor, controls: controls))
    let window = NSWindow(contentRect: NSRect(x: 60, y: 60, width: PowerPopover.width, height: 560),
                          styleMask: [.borderless], backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: .darkAqua)
    window.backgroundColor = NSColor(white: 0.13, alpha: 1)
    window.contentView = host
    window.orderBack(nil)

    let counter = Counter()
    let end = Date().addingTimeInterval(minutes * 60)
    let timer = Timer(timeInterval: interval, repeats: true) { _ in
        MainActor.assumeIsolated {
            window.setContentSize(host.fittingSize)
            let s = monitor.sample
            let path = folder.appendingPathComponent(String(format: "f%04d.png", counter.frame)).path
            let capture = Process()
            capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            capture.arguments = ["-x", "-o", "-l", "\(window.windowNumber)", path]
            try? capture.run()
            capture.waitUntilExit()
            let stamp = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
            print(String(format: "%@ f%04d  %d%%  mac %.1f W  in %.2f W  battery %+.1f W  usb-c %.1f W  chip %.1f W  limit %@  — %@",
                         stamp, counter.frame, s.info.percent ?? -1, s.system, s.adapterIn, s.battery, s.portsWatts,
                         s.chip?.total ?? 0, s.info.chargeLimit.map { "\($0)%" + (s.info.limitDrains ? " drain" : "") } ?? "none",
                         PowerStory(s).headline))
            fflush(stdout)
            counter.frame += 1
            if Date() >= end {
                ProcessInfo.processInfo.endActivity(activity)
                exit(0)
            }
        }
    }
    RunLoop.main.add(timer, forMode: .common)
    app.run()
}

/// `aldente-thing --menubar <file.png>`: the menu bar glyph of every mode, with and without watts, on a dark strip.
@MainActor
func renderMenuBarGlyphs(to path: String) {
    let images = AwakeMode.allCases.flatMap { mode in
        [AppDelegate.modeGlyph(mode, pointSize: 12), AppDelegate.glyphWithWatts(mode, watts: mode == .off ? 8 : 27)]
    }.compactMap { $0 }
    let scale: CGFloat = 4, pad: CGFloat = 10
    let width = images.reduce(pad) { $0 + $1.size.width + pad }
    let size = NSSize(width: width * scale, height: 30 * scale)
    let strip = NSImage(size: size, flipped: false) { rect in
        NSColor(white: 0.15, alpha: 1).setFill()
        rect.fill()
        var x = pad
        for image in images {
            let tinted = NSImage(size: image.size, flipped: false) { r in
                image.draw(in: r)
                NSColor(white: 0.92, alpha: 1).set()
                r.fill(using: .sourceAtop)
                return true
            }
            tinted.draw(in: NSRect(x: x * scale, y: (30 - image.size.height) / 2 * scale,
                                   width: image.size.width * scale, height: image.size.height * scale))
            x += image.size.width + pad
        }
        return true
    }
    guard let tiff = strip.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return }
    try? png.write(to: URL(fileURLWithPath: path))
}
