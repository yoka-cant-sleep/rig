<div align="center">

<img src="assets/banner.svg" alt="rig — Zero-bloat Unified Linux Peripheral Hub" width="100%"/>

<br/><br/>

[![CI & AppImage](https://github.com/yoka-cant-sleep/rig/actions/workflows/ci.yml/badge.svg)](https://github.com/yoka-cant-sleep/rig/actions/workflows/ci.yml)
[![Language: Zig](https://img.shields.io/badge/Zig-0.17+-f7a41d?logo=zig&logoColor=white)](https://ziglang.org/)
[![Platform: Linux](https://img.shields.io/badge/Linux-x86__64-0f172a?logo=linux&logoColor=white)](#installation)
[![Packaging: Nix & AppImage](https://img.shields.io/badge/Package-Nix%20%7C%20AppImage-22c55e)](#installation)
[![Driver Suggestion Box](https://img.shields.io/badge/Hardware-Request%20a%20Driver-a855f7)](https://github.com/yoka-cant-sleep/rig/issues/new?template=driver-request.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-38bdf8.svg)](LICENSE)

**One tiny, zero-dependency hub for all your Linux peripherals — keyboards, mice, RGB controllers, headsets, LEDs, and wireless batteries.**

[Features](#why-rig) •
[Screenshots](#screenshots) •
[Custom Drivers](#add-your-own-driver-zero-recompile) •
[Driver Suggestion Box](https://github.com/yoka-cant-sleep/rig/issues/new?template=driver-request.yml) •
[Installation](#installation) •
[Quick Start](#quick-start)

</div>

---

## Why `rig`?

Managing hardware on Linux usually means installing a separate daemon and heavy GUI for every brand (OpenRGB + Solaar + Piper + OpenRazer + browser WebHID apps). **`rig`** speaks directly to Linux kernel interfaces (`/sys/bus/hid`, `/dev/hidraw*`, `/sys/class/leds`, `/sys/class/power_supply`, and `AF_NETLINK` hotplug) in **pure Zig** with **zero `libudev`, `libusb`, DBus, or background daemon overhead**:

- **Live Hotplug TUI:** Uses a non-blocking `NETLINK_KOBJECT_UEVENT` socket—plug/unplug any USB or Bluetooth device and the UI updates instantaneously with zero polling.
- **Built-in USB HID 1.11 Report Descriptor Parser:** Inspects Usage Pages, Report IDs, and IN/OUT/FEATURE report sizes straight from sysfs (**no root required**).
- **User-Extensible JSON Drivers:** Add support for any HID peripheral by dropping a JSON file into `~/.config/rig/drivers/`—or auto-generate one straight from your hardware with `rig driver init <vid:pid>`.
- **Built-in Hardware Support:** ASUS AURA USB Gen2 RGB (`0b05:19af` and compatible controllers), Linux `/sys/class/leds/*`, wireless `/sys/class/power_supply/*` batteries, and a live `hidraw` packet hex monitor (`rig monitor /dev/hidrawN`).
- **One-Command Udev / NixOS Rules:** Generates deduplicated `TAG+="uaccess"` rules (`rig udev-rules --nixos`) so you never have to run as root.

---

## Screenshots

> Add your screenshots to [`assets/screenshots/`](assets/screenshots/) (for example `tui-overview.png` and `tui-hid-desc.png`) and uncomment the lines below!

<!--
<p align="center">
  <img src="assets/screenshots/tui-overview.png" alt="rig TUI peripheral overview and RGB controls" width="90%"/>
</p>
<p align="center">
  <img src="assets/screenshots/tui-hid-desc.png" alt="rig decoded USB HID report descriptor inspector" width="90%"/>
</p>
-->

```text
 rig | Peripherals: 7 | LEDs: 6 | Batteries: 0 | Hotplug: LIVE
 Connected HID Peripherals            │ [1:Overview]  2:HID Desc  3:LED/Pwr  4:Udev
 [rw] 0b05:19af AURA LED Controller   │  AsusTek Computer Inc. AURA LED Controller
 [ro] 2e3c:c365 WIN 60 HE             │   Sysfs ID : 0003:0B05:19AF.0007
 [ro] 30fa:1040 INSTANT GAMING MOUSE  │   VID:PID  : 0b05:19af (USB)
 [ro] 001f:0b21 AB13X USB Audio       │   Driver   : asus-aura-gen2 (kernel: hid-generic)
                                      │   RGB Control Ready — Mode: [static] Color: Cyan (#38BDF8)
──────────────────────────────────────┴──────────────────────────────────────────────────
 Live hotplug active (netlink). Press 'c' color, 'm' mode, Enter apply, '?' help, 'q' quit
```

---

## Add Your Own Driver (Zero Recompile!)

Don't wait for a release—add your peripheral in 2 minutes:

```bash
# 1. Find your device's VID:PID and decode its USB HID interfaces
rig list
rig inspect 2e3c:c365

# 2. Auto-scaffold a custom driver JSON pre-filled with VID, PID, vendor usage page & report size!
rig driver init 2e3c:c365
```

This creates `~/.config/rig/drivers/<vid>-<pid>.json` (see [`drivers/examples/example-custom-rgb.json`](drivers/examples/example-custom-rgb.json)). Fill in verified HID packet templates with `{r}`, `{g}`, `{b}` placeholders, set `"supports_rgb": true`, and `rig` picks it up automatically on next run!

### Want Us to Add Your Hardware?
> **Drop it in the [Driver Request / Suggestion Box](https://github.com/yoka-cant-sleep/rig/issues/new?template=driver-request.yml)** with your `rig inspect <vid:pid>` output—or open a PR with your custom driver JSON or native Zig driver (see [CONTRIBUTING.md](CONTRIBUTING.md))!

---

## Installation

### Portable AppImage (Any Linux Distro — FUSE 2 / FUSE 3 / Extract-and-Run)
Download `rig-x86_64.AppImage` from [**Releases**](https://github.com/yoka-cant-sleep/rig/releases), then:
```bash
chmod +x rig-x86_64.AppImage
./rig-x86_64.AppImage
```

### Nix / NixOS (Flake)
```bash
# Run directly without installing
nix run github:yoka-cant-sleep/rig

# Build native package, static musl binary, or AppImage
nix build github:yoka-cant-sleep/rig
nix build github:yoka-cant-sleep/rig#static
nix build github:yoka-cant-sleep/rig#appimage
```

### Build from Source (Zig `0.17+`)
```bash
git clone https://github.com/yoka-cant-sleep/rig.git
cd rig
zig build -Doptimize=ReleaseSafe
zig build test
./scripts/build-appimage.sh   # Optional: build local AppImage
```

---

## Quick Start

```bash
# Launch interactive TUI with live netlink hotplug
rig

# List connected HID devices, sysfs LEDs, and wireless batteries
rig list
rig list --json

# Decode USB HID report descriptors (works without root)
rig inspect 0b05:19af

# Generate non-root udev rules (for NixOS or /etc/udev/rules.d/)
rig udev-rules --nixos

# Control RGB lighting (built-in or user JSON drivers)
rig rgb 0b05:19af --color 38BDF8 --mode static

# Save & apply peripheral profiles
rig profile save gaming --color 38BDF8 --mode static
rig profile apply gaming

# Live HID packet monitor (for debugging / reverse-engineering hardware)
rig monitor /dev/hidraw2 --count 25
```

---

<details>
<summary><b>TUI Keybindings & Full CLI Reference</b></summary>

### TUI Controls
| Key | Action |
|---|---|
| `j` / `k` or `Up` / `Down` | Select peripheral |
| `1` / `2` / `3` / `4` or `Tab` | Switch tabs (`Overview` / `HID Descriptor` / `LEDs & Power` / `NixOS Udev Rules`) |
| `c` | Cycle RGB color preset |
| `m` | Cycle RGB mode (`static`, `breathing`, `rainbow`, `off`) |
| `Enter` | Apply RGB color & mode to selected device |
| `r` | Manual sysfs rescan |
| `?` / `q` | Toggle help / quit |

### CLI Commands (all support `--json`)
- `rig` / `rig tui`
- `rig list` | `inspect <id|vid:pid|name>`
- `rig driver list` | `driver init <vid:pid> [--out <file.json>]`
- `rig rgb <id|vid:pid> --color <RRGGBB> [--mode static|breathing|rainbow|off]`
- `rig led list` | `led set <name> <brightness>`
- `rig profile list` | `save <name>` | `apply <name>`
- `rig monitor </dev/hidrawN> [--count N]`
- `rig udev-rules [--nixos]`

</details>

---

## Companion Project

Check out **[`graft`](https://github.com/yoka-cant-sleep/graft)** — a zero-bloat, pure-Zig Linux-native Mod Manager with game engine auto-detection and Nexus Mods / Thunderstore API support!

## License

MIT — see [LICENSE](LICENSE).
