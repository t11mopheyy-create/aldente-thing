import AppKit
import ServiceManagement

let args = CommandLine.arguments

// CLI: `aldente-thing --login on|off` registers/unregisters Launch at Login and exits.
if let i = args.firstIndex(of: "--login"), i + 1 < args.count {
    do {
        if args[i + 1] == "on" { try SMAppService.mainApp.register() }
        else { try SMAppService.mainApp.unregister() }
        print("Launch at Login status: \(SMAppService.mainApp.status.rawValue) (1 = enabled)")
        exit(0)
    } catch {
        print("Launch at Login failed: \(error.localizedDescription)")
        exit(1)
    }
}

// CLI: `aldente-thing --show` opens (or closes) the popover of the running copy.
if args.contains("--show") {
    DistributedNotificationCenter.default().postNotificationName(
        AppDelegate.showNotification, object: nil, userInfo: nil, deliverImmediately: true)
    exit(0)
}

// CLI: `aldente-thing --snapshot <dir>` renders the popover in demo states to PNGs.
if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
    let dir = args[i + 1]
    MainActor.assumeIsolated { renderSnapshots(to: dir) }
    exit(0)
}

// CLI: `aldente-thing --menubar <file.png>` renders every mode's menu bar glyph.
if let i = args.firstIndex(of: "--menubar"), i + 1 < args.count {
    let path = args[i + 1]
    MainActor.assumeIsolated { renderMenuBarGlyphs(to: path) }
    exit(0)
}

// CLI: `aldente-thing --record <dir> [seconds-between-frames] [minutes]` saves live popover frames.
if let i = args.firstIndex(of: "--record"), i + 1 < args.count {
    let dir = args[i + 1]
    let interval = i + 2 < args.count ? Double(args[i + 2]) ?? 10 : 10
    let minutes = i + 3 < args.count ? Double(args[i + 3]) ?? 30 : 30
    MainActor.assumeIsolated { recordLive(to: dir, interval: interval, minutes: minutes) }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
