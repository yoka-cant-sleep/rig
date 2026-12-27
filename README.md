# rig

Zero-bloat, open-source **Unified Linux Peripheral Hub** written in pure **Zig** (zero third-party runtime dependencies).

## Highlights

- **Direct Linux kernel interfaces:** Uses `/sys/bus/hid/devices`, `/sys/class/leds`, `/sys/class/power_supply`, `/dev/hidraw*`, and `AF_NETLINK` (`NETLINK_KOBJECT_UEVENT`) — no `libudev`, `libusb`, DBus, or background daemon required.
- **User-extensible custom JSON drivers (no recompile needed!):** Drop a JSON driver in `~/.config/rig/drivers/*.json` (or run `rig driver init <vid:pid>` to auto-generate one directly from your device's USB HID descriptor!), or contribute native Zig drivers in `src/drivers/`.
- **Community Driver Suggestion Box:** Don't see your peripheral yet? Open a **Driver Request** issue on GitHub with your `rig inspect <vid:pid>` output, or submit your own driver via PR!
- **Live hotplug TUI:** Plugging or unplugging USB/Bluetooth peripherals refreshes the TUI immediately via netlink events with zero busy-polling.
- **Built-in USB HID Report Descriptor parser & live packet monitor:** Inspect report IDs, vendor usage pages, and live hex HID reports (`rig monitor /dev/hidrawN`).
- **Built-in drivers:** ASUS AURA USB Gen2 (`0b05:19af` and family), `/sys/class/leds/*`, and wireless `/sys/class/power_supply/*` batteries.
- **NixOS & Distro udev rule generator:** Emits deduplicated `TAG+="uaccess"` rules in raw `.rules` or NixOS `services.udev.extraRules` format.

## Building

### Nix Flake (Native, Static Musl, and Portable AppImage)
```bash
nix build               # Native Nix package (./result/bin/rig)
nix build .#static      # Static x86_64-linux-musl binary
nix build .#appimage    # Portable Type 2 AppImage (./result/rig-x86_64.AppImage)
nix develop             # Dev shell with Zig + squashfsTools
```

### Direct Zig Build & Tests
```bash
zig build -Doptimize=ReleaseSafe
zig build test
./scripts/build-appimage.sh
```

## Quick Start

```bash
# Launch interactive TUI with live hotplug
rig

# List connected HID peripherals, sysfs LEDs, and batteries
rig list

# Decode any peripheral's USB HID report descriptor (no root needed)
rig inspect 0b05:19af

# Scaffold a custom JSON driver for an unsupported peripheral automatically!
rig driver init 2e3c:c365
rig driver list

# Generate udev rules to grant non-root uaccess to /dev/hidraw*
rig udev-rules --nixos

# Set RGB lighting (works with built-in or user custom drivers)
rig rgb 0b05:19af --color 38BDF8 --mode static
```

## Adding Your Own Driver

See [CONTRIBUTING.md](CONTRIBUTING.md) and [`drivers/examples/example-custom-rgb.json`](drivers/examples/example-custom-rgb.json) to add a peripheral in minutes without recompiling, or open a **Driver Request** on GitHub!
