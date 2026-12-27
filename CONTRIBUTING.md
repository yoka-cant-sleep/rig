# Contributing to `rig`

Contributions are super welcome—especially **peripheral drivers**!

## Option 1: Add a Custom JSON Driver (No Zig / Recompile Required)

1. Plug in your peripheral and inspect its USB HID descriptor:
   ```bash
   rig list
   rig inspect <vid:pid>
   ```
2. Auto-generate a starter driver JSON straight from your hardware:
   ```bash
   rig driver init <vid:pid>
   ```
   This creates `~/.config/rig/drivers/<vid>-<pid>.json` pre-filled with your device's VID, PID, vendor usage page, and report size.
3. Fill in the verified HID report packet templates (`{r}`, `{g}`, `{b}` placeholders are replaced automatically and zero-padded to `report_size`), set `"supports_rgb": true`, and test it:
   ```bash
   rig driver list
   rig rgb <vid:pid> --color 38BDF8 --mode static
   ```
4. Share it with the community by opening a PR placing your JSON file under `drivers/examples/` (or open a **Driver Request** issue!).

## Option 2: Add a Native Zig Driver

For complex stateful protocols (DPI tables, actuation curves, checksums, multi-packet handshakes):
1. Add a module under `src/drivers/<vendor_device>.zig` with unit tests verifying the HID frames.
2. Register the matcher in `src/sysfs.zig` and dispatch in `src/cli.zig` / `src/tui/app.zig`.
3. Run `zig build test` before opening a PR.
