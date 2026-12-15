// aldente-thing — menu bar app with 4 keep-awake modes and a live power-flow popover.
//
//   Off (moon)          — Mac sleeps as usual
//   System (cup)        — Mac stays awake, display still sleeps/locks
//   Display (bolt)      — Display and Mac stay awake, lid close still sleeps
//   Closed Lid (bolt +) — Stays awake even with lid closed (uses pmset disablesleep)
//
// Click (left or right) — popover: power flow, battery, mode buttons, menu bar style, quit
// ⌥-click               — cycle Off -> System -> Display (or turn off Closed Lid), like v1's click
// Menu bar shows the mode icon, optionally with live watts in tiny dimmed digits under it.

import AppKit
import IOKit.pwr_mgt
import SwiftUI

/// Version from Info.plist (set by build.sh from the VERSION file).
let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"

enum AwakeMode: String, CaseIterable, Identifiable {
    case closedLid
    case display
    case system
    case off

    var id: String { rawValue }

    var nextSafe: AwakeMode {
        switch self {
        case .off: return .system
        case .system: return .display
        case .display, .closedLid: return .off
        }
    }

    var caption: String {
        switch self {
        case .closedLid: return "Lid Closed"
        case .display: return "Display"
        case .system: return "System"
        case .off: return "Off"
        }
    }

    var status: String {
        switch self {
        case .off: return "Off — Mac sleeps as usual"
        case .system: return "System Awake — screen still locks"
        case .display: return "Display Awake — sleeps if lid closed"
        case .closedLid: return "Lid-Closed Mode — stays awake in bag"
        }
    }

    var help: String {
        switch self {
        case .closedLid: return "Keep Awake with Lid Closed — stays awake even in a bag (asks for the admin password)"
        case .display: return "Keep Display & Mac Awake — still sleeps when the lid closes"
        case .system: return "Keep Mac Awake Only — display sleeps and the screen locks as usual"
        case .off: return "Off — Mac sleeps as usual"
        }
    }
}

enum MenuBarStyle: String, CaseIterable, Identifiable {
    case icon, watts
    var id: String { rawValue }

    /// v2.0 had a third, text-only style; it maps to watts.
    init?(stored: String) {
        self.init(rawValue: stored == "both" ? "watts" : stored)
    }

    var title: String {
        switch self {
        case .icon: return "Icon"
        case .watts: return "Icon + watts"
        }
    }

    var help: String {
        switch self {
        case .icon: return "Menu bar shows only the mode icon"
        case .watts: return "Live watts in small dimmed digits under the mode icon"
        }
    }
}

/// State and actions the SwiftUI popover reads.
final class Controls: ObservableObject {
    @Published var mode: AwakeMode = .off
    @Published var style: MenuBarStyle = .icon
    var selectMode: (AwakeMode) -> Void = { _ in }
    var selectStyle: (MenuBarStyle) -> Void = { _ in }
    var quit: () -> Void = {}
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var statusItem: NSStatusItem!
    private var assertionID: IOPMAssertionID = 0
    private var mode: AwakeMode = .off
    private var style: MenuBarStyle = .icon
    private let defaults = UserDefaults.standard
    private let modeKey = "awakeMode"
    private let styleKey = "menuBarStyle"

    private let power = PowerMonitor()
    private let controls = Controls()
    private var popover: NSPopover?
    private var popoverClosedAt = Date.distantPast
    private var lastWatts: Int?
    private var smoothedWatts: Double?

    static let showNotification = Notification.Name("studio.litvin.aldente-thing.showPopover")

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(handleClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        controls.selectMode = { [weak self] in self?.setMode($0) }
        controls.selectStyle = { [weak self] in self?.setStyle($0) }
        controls.quit = { [weak self] in self?.quit() }
        power.onSystemWatts = { [weak self] in self?.showWatts($0) }

        // One-time carry-over of settings from the app's first name (Awake, studio.litvin.awake).
        if defaults.object(forKey: modeKey) == nil, let old = UserDefaults(suiteName: "studio.litvin.awake") {
            for key in [modeKey, styleKey] {
                if let value = old.string(forKey: key) { defaults.set(value, forKey: key) }
            }
        }

        style = defaults.string(forKey: styleKey).flatMap(MenuBarStyle.init(stored:)) ?? .icon

        // Remembers last safe mode between launches (never auto-starts in closedLid).
        var saved = defaults.string(forKey: modeKey).flatMap(AwakeMode.init(rawValue:)) ?? .display
        if saved == .closedLid { saved = .display }
        setMode(saved)
        updateIcon()
        updatePowerDemand()

        // No sampling while the screens sleep.
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.power.setPaused(true)
        }
        workspace.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.power.setPaused(false)
        }
        // `aldente-thing --show` from a shell opens the popover (handy for screenshots).
        DistributedNotificationCenter.default().addObserver(forName: AppDelegate.showNotification, object: nil, queue: .main) { [weak self] _ in
            self?.togglePopover()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if mode == .closedLid {
            _ = setSystemSleepDisabled(false)
            mode = .off
        }
        releaseAssertion()
    }

    // MARK: - Power management

    private func setMode(_ newMode: AwakeMode) {
        if newMode == mode { return }

        // If leaving closed-lid mode, re-enable normal sleep first.
        if mode == .closedLid && newMode != .closedLid {
            if !setSystemSleepDisabled(false) {
                return
            }
        }

        // If entering closed-lid mode, disable system sleep.
        if newMode == .closedLid {
            if !setSystemSleepDisabled(true) {
                return
            }
        }

        releaseAssertion()
        mode = newMode

        switch newMode {
        case .off:
            break
        case .system:
            if !createAssertion(
                type: "PreventUserIdleSystemSleep",
                reason: "aldente-thing: keep system awake for long-running jobs"
            ) {
                mode = .off
            }
        case .display:
            if !createAssertion(
                type: "PreventUserIdleDisplaySleep",
                reason: "aldente-thing: keep display and system awake"
            ) {
                mode = .off
            }
        case .closedLid:
            _ = createAssertion(
                type: "PreventUserIdleDisplaySleep",
                reason: "aldente-thing: keep awake with lid closed"
            )
        }

        // Never persist .closedLid across restarts for battery safety.
        let toSave: AwakeMode = (mode == .closedLid) ? .display : mode
        defaults.set(toSave.rawValue, forKey: modeKey)
        updateIcon()
    }

    private func setSystemSleepDisabled(_ disabled: Bool) -> Bool {
        let val = disabled ? "1" : "0"

        // 1. Instant passwordless sudo (if a sudoers rule for /usr/bin/pmset is set up, see README)
        let sudoProc = Process()
        sudoProc.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        sudoProc.arguments = ["-n", "/usr/bin/pmset", "-a", "disablesleep", val]
        sudoProc.standardOutput = FileHandle.nullDevice
        sudoProc.standardError = FileHandle.nullDevice
        if (try? sudoProc.run()) != nil {
            sudoProc.waitUntilExit()
            if sudoProc.terminationStatus == 0 {
                return true
            }
        }

        // 2. Fallback: standard macOS administrator password dialog
        let script = "do shell script \"/usr/bin/pmset -a disablesleep \(val)\" with administrator privileges"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            NSLog("aldente-thing: osascript failed: \(error)")
            return false
        }
    }

    private func createAssertion(type: String, reason: String) -> Bool {
        var id: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithName(
            type as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason as CFString,
            &id
        )
        if result == kIOReturnSuccess {
            assertionID = id
            return true
        } else {
            NSLog("aldente-thing: IOPMAssertionCreateWithName(\(type)) failed: \(result)")
            return false
        }
    }

    private func releaseAssertion() {
        guard assertionID != 0 else { return }
        IOPMAssertionRelease(assertionID)
        assertionID = 0
    }

    // MARK: - Menu bar

    private static var glyphCache: [String: NSImage] = [:]

    /// The mode glyph as a template image; Lid Closed is a bolt with a small plus. Cached.
    static func modeGlyph(_ mode: AwakeMode, pointSize: CGFloat) -> NSImage? {
        let key = "\(mode.rawValue)@\(pointSize)"
        if let cached = glyphCache[key] { return cached }
        let image = makeModeGlyph(mode, pointSize: pointSize)
        glyphCache[key] = image
        return image
    }

    private static func makeModeGlyph(_ mode: AwakeMode, pointSize: CGFloat) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .regular)
        let name: String
        switch mode {
        case .off: name = "moon.zzz"
        case .system: name = "cup.and.saucer.fill"
        case .display, .closedLid: name = "bolt.fill"
        }
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: "aldente-thing: \(mode.caption)")?
            .withSymbolConfiguration(config) else { return nil }
        guard mode == .closedLid,
              let plus = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: pointSize * 0.6, weight: .black)) else {
            symbol.isTemplate = true
            return symbol
        }
        let size = NSSize(width: symbol.size.width + plus.size.width * 0.7, height: symbol.size.height)
        let image = NSImage(size: size, flipped: false) { _ in
            symbol.draw(in: NSRect(origin: .zero, size: symbol.size))
            plus.draw(in: NSRect(x: size.width - plus.size.width, y: size.height - plus.size.height,
                                 width: plus.size.width, height: plus.size.height))
            return true
        }
        image.accessibilityDescription = "aldente-thing: Lid Closed"
        image.isTemplate = true
        return image
    }

    private static let digitFont = NSFont.monospacedDigitSystemFont(ofSize: 7, weight: .medium)

    /// Mode glyph on top, watts in tiny half-transparent digits under it (no unit).
    static func glyphWithWatts(_ mode: AwakeMode, watts: Int?) -> NSImage? {
        guard let glyph = modeGlyph(mode, pointSize: 10) else { return nil }
        let text = watts.map(String.init) ?? "–"
        let attributes: [NSAttributedString.Key: Any] = [
            .font: digitFont,
            .foregroundColor: NSColor.black.withAlphaComponent(0.5), // template: alpha is what counts
        ]
        let textSize = (text as NSString).size(withAttributes: attributes)
        let digitsWidth = ("88" as NSString).size(withAttributes: attributes).width
        let width = ceil(max(glyph.size.width, digitsWidth, textSize.width)) + 2
        // The button centres the image; empty space on top drops the glyph + digits
        // block `lower` points below the menu bar's centre line, level with other icons.
        let lower: CGFloat = 2
        let content: CGFloat = 22
        let height = content + 2 * lower
        let image = NSImage(size: NSSize(width: width, height: height), flipped: false) { _ in
            glyph.draw(in: NSRect(x: (width - glyph.size.width) / 2, y: content - glyph.size.height - 0.5,
                                  width: glyph.size.width, height: glyph.size.height))
            (text as NSString).draw(at: NSPoint(x: (width - textSize.width) / 2, y: -0.5), withAttributes: attributes)
            return true
        }
        image.accessibilityDescription = "aldente-thing: \(mode.caption), \(text) watts"
        image.isTemplate = true
        return image
    }

    private func updateIcon() {
        guard let button = statusItem.button else { return }
        button.image = style == .watts
            ? AppDelegate.glyphWithWatts(mode, watts: lastWatts)
            : AppDelegate.modeGlyph(mode, pointSize: 12)
        button.title = ""
        button.imagePosition = .imageOnly
        button.toolTip = mode.status + "\nClick: power & modes · ⌥-click: next mode"

        controls.mode = mode
        controls.style = style
    }

    private func showWatts(_ watts: Double) {
        // ~3 s moving average: the digits follow the load without flickering every second.
        let smoothed = smoothedWatts.map { $0 * 0.6 + watts * 0.4 } ?? watts
        smoothedWatts = smoothed
        let rounded = Int(smoothed.rounded())
        guard rounded != lastWatts else { return }
        lastWatts = rounded
        if style == .watts { updateIcon() }
    }

    private func setStyle(_ newStyle: MenuBarStyle) {
        guard newStyle != style else { return }
        style = newStyle
        defaults.set(style.rawValue, forKey: styleKey)
        updateIcon()
        updatePowerDemand()
    }

    private func updatePowerDemand() {
        power.configure(menuBar: style != .icon, detail: popover?.isShown == true)
    }

    // MARK: - Clicks & popover

    @objc private func handleClick(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else { return }
        if event.type == .leftMouseUp && event.modifierFlags.contains(.option) {
            setMode(mode.nextSafe)
        } else {
            togglePopover()
        }
    }

    private func makePopover() -> NSPopover {
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        // No arrow: macOS 26 renders the popover glass in two halves split at the arrow
        // tip, leaving a faint vertical seam below it. (Private key, guarded.)
        if popover.responds(to: NSSelectorFromString("setShouldHideAnchor:")) {
            popover.setValue(true, forKey: "shouldHideAnchor")
        }
        let host = NSHostingController(rootView: PowerPopoverLive(power: power, controls: controls))
        host.sizingOptions = .preferredContentSize
        popover.contentViewController = host
        return popover
    }

    private func togglePopover() {
        if let popover, popover.isShown {
            popover.performClose(nil)
            return
        }
        // The click that closed a transient popover must not reopen it.
        if Date().timeIntervalSince(popoverClosedAt) < 0.3 { return }
        guard let button = statusItem.button else { return }
        let popover = self.popover ?? makePopover()
        self.popover = popover
        power.configure(menuBar: style != .icon, detail: true)
        NSApp.activate()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    func popoverDidClose(_ notification: Notification) {
        popoverClosedAt = Date()
        updatePowerDemand()
    }

    private func quit() {
        popover?.performClose(nil)
        if mode == .closedLid {
            if setSystemSleepDisabled(false) {
                mode = .off
            }
        }
        releaseAssertion()
        NSApp.terminate(nil)
    }
}
