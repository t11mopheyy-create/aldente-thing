# aldente-thing

A small macOS menu bar app that keeps your Mac awake and shows, live, where your MacBook's power goes: from the charger and the battery into the Mac, its chip, USB-C devices and everything else.

Strictly monochrome, native SwiftUI + Core Animation, about 0.2 % of one CPU core.

<p>
  <img src="docs/popover-charging.png" width="384" alt="Charging: the charger splits between the battery and the Mac">
  <img src="docs/popover-usb-c.png" width="384" alt="Charger runs the Mac, battery rests, an iPhone charges from USB-C">
</p>

<img src="docs/menubar.png" width="420" alt="Menu bar icons for the four modes, with and without live watts">

> Inspired by the Power Flow view in [AlDente](https://apphousekitchen.com). Not affiliated with AlDente or AppHouseKitchen, and it doesn't limit charging: for that use the Charge Limit in macOS (System Settings › Battery).

## What it does

**Keep-awake modes** (click the icon; ⌥-click cycles Off → System → Display):

| Mode | What stays awake |
|---|---|
| **Lid Closed** | Everything, even with the lid closed (`pmset disablesleep`, asks for the admin password) |
| **Display** | Screen and Mac; closing the lid still sleeps |
| **System** | Mac only; the screen sleeps and locks as usual |
| **Off** | Nothing, normal sleep |

**Power flow**, updated every second:

- what the Mac draws right now (also as small digits under the menu bar icon, if you want);
- where it comes from: charger, battery, or both when the charger is too weak;
- when the battery charges, the charger's power splits between the battery and the Mac;
- when macOS holds charging (Optimized Battery Charging, charge limit), it says so: macOS then runs the Mac from the battery even with the charger plugged in;
- where it goes: the chip (CPU, GPU, AI, RAM), devices charging from USB-C ports, and the rest (display, SSD, Wi-Fi…);
- CPU temperature and the charger's rated power.

Numbers are rounded the way you read them: whole watts from 10 W up, one decimal below. Hover a block for exact values.

## Install

1. Download `aldente-thing-x.y.zip` from [Releases](../../releases), unzip, move `aldente-thing.app` to Applications.
2. The app is ad-hoc signed, not notarized. On first launch macOS blocks it: open **System Settings › Privacy & Security**, scroll down, click **Open Anyway**. Or in Terminal:
   ```bash
   xattr -dr com.apple.quarantine /Applications/aldente-thing.app
   ```
3. Launch at login: **System Settings › General › Login Items**, or:
   ```bash
   /Applications/aldente-thing.app/Contents/MacOS/aldente-thing --login on
   ```

Needs an Apple Silicon Mac and macOS 14 or later (built and tested on macOS 26, M3 Pro). No root, no network: it reads the SMC power sensors, IOReport energy counters and the system's power-source info.

**Lid Closed without a password prompt** (optional): allow `pmset` for your user once.

```bash
sudo visudo -f /etc/sudoers.d/aldente-thing-pmset
```

Put this line in, with your short user name:

```
yourname ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep *
```

## Build from source

Needs the Xcode Command Line Tools (`xcode-select --install`).

```bash
./build.sh                # build, install to ~/Applications, relaunch
./build.sh --no-install   # build into ./build only
```

Debug flags of the binary: `--show` (toggle the popover of the running copy), `--snapshot <dir>` (render demo states), `--menubar <file.png>` (all menu bar glyphs), `--record <dir> [seconds] [minutes]` (save live popover frames).

## Releases

Versions live in `VERSION` and `CHANGELOG.md`. To publish 0.2:

1. Add a `## 0.2` section to `CHANGELOG.md` and commit everything.
2. Run `./release.sh 0.2`: it bumps `VERSION`, builds, zips, tags `v0.2`, pushes and creates the GitHub release with the zip.

## Code map

| File | What's in it |
|---|---|
| `AppDelegate.swift` | Modes and sleep assertions, menu bar icon, popover |
| `Power.swift` | Sensors: SMC, IOReport, battery and charger info, macOS charge policy |
| `FlowView.swift` | The power-flow diagram (Sankey layout + Core Animation layers) |
| `PowerView.swift` | The popover's SwiftUI layout, snapshot and recording tools |
| `Bridge.h` | C declarations for the SMC and IOReport calls |
