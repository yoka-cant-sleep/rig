const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const File = std.Io.File;
const model = @import("model.zig");
const vendors = @import("vendors.zig");
const sysfs = @import("sysfs.zig");
const hid_desc = @import("hid_desc.zig");
const input = @import("input.zig");
const doctor = @import("doctor.zig");
const udev = @import("udev.zig");
const profiles = @import("profiles.zig");
const asus_aura = @import("drivers/asus_aura.zig");
const custom_drv = @import("drivers/custom.zig");
const sysfs_led = @import("drivers/sysfs_led.zig");
const hidraw = @import("drivers/hidraw.zig");
const tui = @import("tui/app.zig");

pub const version = "0.3.0";

pub fn run(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;

    var stdout_buf: [8192]u8 = undefined;
    var stdout_writer = File.stdout().writer(io, &stdout_buf);
    const out = &stdout_writer.interface;
    defer out.flush() catch {};

    var stderr_buf: [4096]u8 = undefined;
    var stderr_writer = File.stderr().writer(io, &stderr_buf);
    const err_out = &stderr_writer.interface;
    defer err_out.flush() catch {};

    var args_list: std.ArrayList([]const u8) = .empty;
    defer args_list.deinit(gpa);

    var arg_it = try init.minimal.args.iterateAllocator(gpa);
    defer arg_it.deinit();
    _ = arg_it.next();

    var json_mode = false;
    while (arg_it.next()) |arg| {
        if (std.mem.eql(u8, arg, "--json")) {
            json_mode = true;
        } else {
            try args_list.append(gpa, arg);
        }
    }
    const args = args_list.items;

    var custom_reg = try custom_drv.CustomDriverRegistry.loadDefaultDirs(io, gpa, init.environ_map);
    defer custom_reg.deinit(gpa);

    if (args.len == 0) {
        try tui.run(io, gpa, &custom_reg);
        return;
    }

    const cmd = args[0];
    if (std.mem.eql(u8, cmd, "-h") or std.mem.eql(u8, cmd, "--help") or std.mem.eql(u8, cmd, "help")) {
        try printHelp(out);
        return;
    }
    if (std.mem.eql(u8, cmd, "-V") or std.mem.eql(u8, cmd, "--version")) {
        try out.print("rig {s}\n", .{version});
        return;
    }
    if (std.mem.eql(u8, cmd, "tui")) {
        try tui.run(io, gpa, &custom_reg);
        return;
    }

    if (std.mem.eql(u8, cmd, "list")) {
        try handleList(io, gpa, &custom_reg, json_mode, out);
    } else if (std.mem.eql(u8, cmd, "inspect")) {
        try handleInspect(io, gpa, &custom_reg, args[1..], json_mode, out, err_out);
    } else if (std.mem.eql(u8, cmd, "rgb")) {
        try handleRgb(io, gpa, &custom_reg, args[1..], out, err_out);
    } else if (std.mem.eql(u8, cmd, "driver")) {
        try handleDriver(io, gpa, init.environ_map, &custom_reg, args[1..], json_mode, out, err_out);
    } else if (std.mem.eql(u8, cmd, "led")) {
        try handleLed(io, gpa, args[1..], json_mode, out, err_out);
    } else if (std.mem.eql(u8, cmd, "profile")) {
        try handleProfile(io, gpa, init.environ_map, &custom_reg, args[1..], json_mode, out, err_out);
    } else if (std.mem.eql(u8, cmd, "monitor")) {
        try handleMonitor(args[1..], out, err_out);
    } else if (std.mem.eql(u8, cmd, "input")) {
        try handleInput(io, gpa, args[1..], json_mode, out, err_out);
    } else if (std.mem.eql(u8, cmd, "pollrate")) {
        try handlePollRate(gpa, args[1..], json_mode, out, err_out);
    } else if (std.mem.eql(u8, cmd, "doctor")) {
        try handleDoctor(io, gpa, init.environ_map, &custom_reg, json_mode, out);
    } else if (std.mem.eql(u8, cmd, "udev-rules")) {
        try handleUdevRules(io, gpa, &custom_reg, args[1..], out);
    } else {
        try err_out.print("error: unknown command '{s}' (run 'rig --help')\n", .{cmd});
        return error.InvalidArguments;
    }
}

fn handleList(
    io: Io,
    gpa: Allocator,
    custom_reg: *const custom_drv.CustomDriverRegistry,
    json_mode: bool,
    out: *Io.Writer,
) !void {
    var scan = try sysfs.scanAllWithCustomDrivers(io, gpa, .{}, custom_reg);
    defer scan.deinit(gpa);

    if (json_mode) {
        try std.json.Stringify.value(scan, .{ .whitespace = .indent_2 }, out);
        try out.writeByte('\n');
        return;
    }

    try out.print("HID Peripherals ({d}):\n", .{scan.peripherals.len});
    for (scan.peripherals) |p| {
        const perm = if (p.hidraw_path == null) "----" else if (p.hidraw_accessible) "[rw]" else "[ro]";
        const rgb_tag = if (p.supports_rgb) " [RGB]" else "";
        try out.print("  {s} {s:<22} {x:0>4}:{x:0>4} {s:<3} {s:<14} {s} ({s}) drv={s}{s}\n", .{
            perm,
            p.id,
            p.vendor_id,
            p.product_id,
            p.bus.label(),
            p.kind.label(),
            p.name,
            p.hidraw_path orelse "no-hidraw",
            p.rig_driver,
            rgb_tag,
        });
    }

    if (scan.leds.len > 0) {
        try out.print("\nSysfs LEDs ({d}):\n", .{scan.leds.len});
        for (scan.leds) |l| {
            try out.print("  {s:<24} brightness={d}/{d}  trigger=[{s}]\n", .{
                l.name, l.brightness, l.max_brightness, l.trigger,
            });
        }
    }

    if (scan.batteries.len > 0) {
        try out.print("\nWireless Batteries ({d}):\n", .{scan.batteries.len});
        for (scan.batteries) |b| {
            try out.print("  {s:<24} {d}% ({s})\n", .{ b.model_name, b.capacity orelse 0, b.status });
        }
    }
}

fn handleInspect(
    io: Io,
    gpa: Allocator,
    custom_reg: *const custom_drv.CustomDriverRegistry,
    args: []const []const u8,
    json_mode: bool,
    out: *Io.Writer,
    err_out: *Io.Writer,
) !void {
    if (args.len < 1) {
        try err_out.writeAll("usage: rig inspect <sysfs-id | vid:pid | substring>\n");
        return error.InvalidArguments;
    }
    const query = args[0];

    var scan = try sysfs.scanAllWithCustomDrivers(io, gpa, .{}, custom_reg);
    defer scan.deinit(gpa);

    var matched: usize = 0;
    for (scan.peripherals) |p| {
        if (!matchesQuery(gpa, p, query)) continue;
        matched += 1;

        if (json_mode) {
            try std.json.Stringify.value(p, .{ .whitespace = .indent_2 }, out);
            try out.writeByte('\n');
            continue;
        }

        try out.print("Device: {s}\n", .{p.name});
        try out.print("  Brand      : {s}\n", .{vendors.lookup(p.vendor_id)});
        try out.print("  Sysfs ID   : {s}\n", .{p.id});
        try out.print("  VID:PID    : {x:0>4}:{x:0>4} ({s})\n", .{ p.vendor_id, p.product_id, p.bus.label() });
        try out.print("  Kind       : {s}\n", .{p.kind.label()});
        try out.print("  Driver     : {s} (kernel: {s})\n", .{ p.rig_driver, p.kernel_driver });
        try out.print("  Hidraw     : {s} (rw={})\n", .{ p.hidraw_path orelse "none", p.hidraw_accessible });
        try out.print("  Descriptor : {d} bytes (kbd={}, mouse={}, pad={}, media={}, vendor={})\n", .{
            p.descriptor.raw_len,
            p.descriptor.has_keyboard,
            p.descriptor.has_mouse,
            p.descriptor.has_gamepad,
            p.descriptor.has_consumer_control,
            p.descriptor.has_vendor_page,
        });
        for (p.descriptor.reports) |rep| {
            try out.print("    Report ID=0x{x:0>2}  Page=0x{x:0>4} ({s})  IN={d}B  OUT={d}B  FEAT={d}B\n", .{
                rep.report_id,
                rep.usage_page,
                hid_desc.usagePageName(rep.usage_page),
                (rep.input_bits + 7) / 8,
                (rep.output_bits + 7) / 8,
                (rep.feature_bits + 7) / 8,
            });
        }
        try out.writeByte('\n');
    }

    if (matched == 0) {
        try err_out.print("error: no peripheral matching '{s}'\n", .{query});
        return error.DeviceNotFound;
    }
}

fn handleDriver(
    io: Io,
    gpa: Allocator,
    environ: *const std.process.Environ.Map,
    custom_reg: *const custom_drv.CustomDriverRegistry,
    args: []const []const u8,
    json_mode: bool,
    out: *Io.Writer,
    err_out: *Io.Writer,
) !void {
    if (args.len == 0 or std.mem.eql(u8, args[0], "list")) {
        const user_dir = try custom_drv.resolveUserDriversDir(gpa, environ);
        defer gpa.free(user_dir);

        if (json_mode) {
            try std.json.Stringify.value(custom_reg.specs.items, .{ .whitespace = .indent_2 }, out);
            try out.writeByte('\n');
            return;
        }

        try out.writeAll("Built-in Drivers:\n");
        try out.writeAll("  asus-aura-gen2        ASUS AURA USB Gen2 RGB (0b05:18f3,1939,19af,1a52,1b11)\n");
        try out.writeAll("  sysfs-led             Linux /sys/class/leds/* controller\n");
        try out.writeAll("  generic-hidraw        USB HID report descriptor & raw packet monitor\n\n");

        try out.print("User / Community JSON Drivers ({d}) [dir: {s}]:\n", .{ custom_reg.specs.items.len, user_dir });
        if (custom_reg.specs.items.len == 0) {
            try out.writeAll("  (none installed — run 'rig driver init <vid:pid>' to scaffold one!)\n");
        } else {
            for (custom_reg.specs.items) |spec| {
                try out.print("  {s:<22} {s}:{s}  page={s}  rgb={}  {s}\n", .{
                    spec.id,
                    spec.vendor_id,
                    spec.product_id,
                    spec.usage_page orelse "*",
                    spec.supports_rgb,
                    spec.name,
                });
            }
        }
    } else if (std.mem.eql(u8, args[0], "init")) {
        if (args.len < 2) {
            try err_out.writeAll("usage: rig driver init <vid:pid | sysfs-id | name> [--out <file.json>]\n");
            return error.InvalidArguments;
        }
        const query = args[1];
        var scan = try sysfs.scanAllWithCustomDrivers(io, gpa, .{}, custom_reg);
        defer scan.deinit(gpa);

        // Prefer a matching interface that exposes a Vendor-Defined usage page (config channel)
        var picked: ?model.Peripheral = null;
        for (scan.peripherals) |p| {
            if (!matchesQuery(gpa, p, query)) continue;
            if (picked == null or p.descriptor.has_vendor_page) {
                picked = p;
                if (p.descriptor.has_vendor_page) break;
            }
        }
        const dev = picked orelse {
            try err_out.print("error: no connected peripheral matching '{s}'\n", .{query});
            return error.DeviceNotFound;
        };

        const out_path_owned: ?[]u8 = if (findFlagValue(args[2..], "--out") == null) blk: {
            const udir = try custom_drv.resolveUserDriversDir(gpa, environ);
            defer gpa.free(udir);
            const fname = try std.fmt.allocPrint(gpa, "{x:0>4}-{x:0>4}.json", .{ dev.vendor_id, dev.product_id });
            defer gpa.free(fname);
            break :blk try std.fs.path.join(gpa, &.{ udir, fname });
        } else null;
        defer if (out_path_owned) |p| gpa.free(p);

        const dest = findFlagValue(args[2..], "--out") orelse out_path_owned.?;
        try custom_drv.writeStarterDriverTemplate(io, gpa, dest, dev);
        try out.print("Generated custom driver template for '{s}' ({x:0>4}:{x:0>4}) at:\n  {s}\n", .{
            dev.name, dev.vendor_id, dev.product_id, dest,
        });
        try out.writeAll("Edit the packet templates and set supports_rgb=true — or open a Driver Request / PR on GitHub!\n");
    } else {
        try err_out.print("error: unknown driver subcommand '{s}' (expected list|init)\n", .{args[0]});
        return error.InvalidArguments;
    }
}

fn handleRgb(
    io: Io,
    gpa: Allocator,
    custom_reg: *const custom_drv.CustomDriverRegistry,
    args: []const []const u8,
    out: *Io.Writer,
    err_out: *Io.Writer,
) !void {
    if (args.len < 1) {
        try err_out.writeAll("usage: rig rgb <id|vid:pid> --color <RRGGBB> [--mode static|breathing|rainbow|off]\n");
        return error.InvalidArguments;
    }
    const query = args[0];
    const mode_str = findFlagValue(args[1..], "--mode") orelse "static";
    const mode = model.RgbMode.fromString(mode_str) orelse {
        try err_out.print("error: invalid mode '{s}'\n", .{mode_str});
        return error.InvalidArguments;
    };
    const color_str = findFlagValue(args[1..], "--color") orelse "38BDF8";
    const color = model.RgbColor.parseHex(color_str) catch {
        try err_out.print("error: invalid hex color '{s}' (expected RRGGBB)\n", .{color_str});
        return error.InvalidArguments;
    };

    var scan = try sysfs.scanAllWithCustomDrivers(io, gpa, .{}, custom_reg);
    defer scan.deinit(gpa);

    for (scan.peripherals) |p| {
        if (!matchesQuery(gpa, p, query)) continue;
        if (!p.supports_rgb) continue;
        const hpath = p.hidraw_path orelse return error.NoHidrawNode;

        applyRgbDispatch(custom_reg, p, hpath, mode, color) catch |err| {
            if (err == error.AccessDenied) {
                try err_out.print("error: permission denied opening {s}. Run 'rig udev-rules --nixos' to grant uaccess.\n", .{hpath});
            }
            return err;
        };
        try out.print("Applied RGB mode={s} color=#{s} via '{s}' to '{s}' ({s})\n", .{
            mode.label(), color_str, p.rig_driver, p.name, hpath,
        });
        return;
    }

    try err_out.print("error: no RGB-capable peripheral matching '{s}' (add a driver via 'rig driver init {s}')\n", .{ query, query });
    return error.DeviceNotFound;
}

pub fn applyRgbDispatch(
    custom_reg: *const custom_drv.CustomDriverRegistry,
    p: model.Peripheral,
    hpath: []const u8,
    mode: model.RgbMode,
    color: model.RgbColor,
) !void {
    if (custom_reg.findById(p.rig_driver)) |spec| {
        try custom_drv.applyRgb(spec, hpath, mode, color);
        return;
    }
    try asus_aura.applyRgb(hpath, mode, color);
}

fn handleLed(
    io: Io,
    gpa: Allocator,
    args: []const []const u8,
    json_mode: bool,
    out: *Io.Writer,
    err_out: *Io.Writer,
) !void {
    if (args.len == 0 or std.mem.eql(u8, args[0], "list")) {
        const leds = try sysfs.scanLeds(io, gpa, "/sys/class/leds");
        defer {
            for (leds) |*l| l.deinit(gpa);
            gpa.free(leds);
        }
        if (json_mode) {
            try std.json.Stringify.value(leds, .{ .whitespace = .indent_2 }, out);
            try out.writeByte('\n');
        } else {
            for (leds) |l| {
                try out.print("{s:<24} {d}/{d}  trigger=[{s}]\n", .{ l.name, l.brightness, l.max_brightness, l.trigger });
            }
        }
    } else if (std.mem.eql(u8, args[0], "set")) {
        if (args.len < 3) {
            try err_out.writeAll("usage: rig led set <led-name> <brightness>\n");
            return error.InvalidArguments;
        }
        const val = try std.fmt.parseInt(u32, args[2], 10);
        try sysfs_led.setBrightness(io, gpa, args[1], val);
        try out.print("Set LED '{s}' brightness to {d}.\n", .{ args[1], val });
    } else {
        try err_out.print("error: unknown led subcommand '{s}'\n", .{args[0]});
        return error.InvalidArguments;
    }
}

fn handleProfile(
    io: Io,
    gpa: Allocator,
    environ: *const std.process.Environ.Map,
    custom_reg: *const custom_drv.CustomDriverRegistry,
    args: []const []const u8,
    json_mode: bool,
    out: *Io.Writer,
    err_out: *Io.Writer,
) !void {
    if (args.len == 0) {
        try err_out.writeAll("usage: rig profile <list|save|apply> [name]\n");
        return error.InvalidArguments;
    }
    var pstore = try profiles.ProfileStore.resolve(io, gpa, environ);
    defer pstore.deinit(gpa);

    const sub = args[0];
    if (std.mem.eql(u8, sub, "list")) {
        const names = try pstore.list(gpa);
        defer {
            for (names) |n| gpa.free(n);
            gpa.free(names);
        }
        if (json_mode) {
            try std.json.Stringify.value(names, .{ .whitespace = .indent_2 }, out);
            try out.writeByte('\n');
        } else if (names.len == 0) {
            try out.writeAll("No peripheral profiles saved yet.\n");
        } else {
            for (names) |n| try out.print("{s}\n", .{n});
        }
    } else if (std.mem.eql(u8, sub, "save")) {
        if (args.len < 2) {
            try err_out.writeAll("usage: rig profile save <name> [--color <RRGGBB>] [--mode <mode>]\n");
            return error.InvalidArguments;
        }
        const name = args[1];
        const color_hex = findFlagValue(args[2..], "--color") orelse "38BDF8";
        const mode = model.RgbMode.fromString(findFlagValue(args[2..], "--mode") orelse "static") orelse .static;

        var scan = try sysfs.scanAllWithCustomDrivers(io, gpa, .{}, custom_reg);
        defer scan.deinit(gpa);

        var rgb_rules: std.ArrayList(model.ProfileRgbRule) = .empty;
        defer rgb_rules.deinit(gpa);
        for (scan.peripherals) |p| {
            if (p.supports_rgb) {
                try rgb_rules.append(gpa, .{
                    .vendor_id = p.vendor_id,
                    .product_id = p.product_id,
                    .mode = mode,
                    .color_hex = color_hex,
                });
            }
        }

        var led_rules: std.ArrayList(model.ProfileLedRule) = .empty;
        defer led_rules.deinit(gpa);
        for (scan.leds) |l| {
            try led_rules.append(gpa, .{ .name = l.name, .brightness = l.brightness });
        }

        try pstore.save(gpa, .{
            .name = name,
            .rgb = rgb_rules.items,
            .leds = led_rules.items,
        });
        try out.print("Saved profile '{s}' ({d} RGB rules, {d} LED states).\n", .{ name, rgb_rules.items.len, led_rules.items.len });
    } else if (std.mem.eql(u8, sub, "apply")) {
        if (args.len < 2) {
            try err_out.writeAll("usage: rig profile apply <name>\n");
            return error.InvalidArguments;
        }
        const parsed = try pstore.load(gpa, args[1]);
        defer parsed.deinit();

        var scan = try sysfs.scanAllWithCustomDrivers(io, gpa, .{}, custom_reg);
        defer scan.deinit(gpa);

        var applied_rgb: usize = 0;
        for (parsed.value.rgb) |rule| {
            const color = try model.RgbColor.parseHex(rule.color_hex);
            for (scan.peripherals) |p| {
                if (p.vendor_id == rule.vendor_id and p.product_id == rule.product_id and p.supports_rgb) {
                    if (p.hidraw_path) |hpath| {
                        try applyRgbDispatch(custom_reg, p, hpath, rule.mode, color);
                        applied_rgb += 1;
                    }
                }
            }
        }
        try out.print("Applied profile '{s}' ({d} RGB device(s) updated).\n", .{ args[1], applied_rgb });
    } else {
        try err_out.print("error: unknown profile subcommand '{s}'\n", .{sub});
        return error.InvalidArguments;
    }
}

fn handleMonitor(args: []const []const u8, out: *Io.Writer, err_out: *Io.Writer) !void {
    if (args.len < 1) {
        try err_out.writeAll("usage: rig monitor </dev/hidrawN> [--count <N>]\n");
        return error.InvalidArguments;
    }
    const dev_path = args[0];
    const max_count: usize = if (findFlagValue(args[1..], "--count")) |c| try std.fmt.parseInt(usize, c, 10) else 20;

    var dev = hidraw.HidrawDevice.open(dev_path) catch |err| {
        if (err == error.AccessDenied) {
            try err_out.print("error: permission denied on {s}. Run 'rig udev-rules --nixos' to grant uaccess.\n", .{dev_path});
        }
        return err;
    };
    defer dev.close();

    try out.print("Monitoring HID reports on {s} (up to {d} packets)...\n", .{ dev_path, max_count });
    try out.flush();

    var seen: usize = 0;
    var buf: [256]u8 = undefined;
    while (seen < max_count) {
        if (try dev.readReport(&buf, 1000)) |pkt| {
            seen += 1;
            try out.print("[{d:0>3}] ({d:0>2}B):", .{ seen, pkt.len });
            for (pkt) |b| try out.print(" {x:0>2}", .{b});
            try out.writeByte('\n');
            try out.flush();
        }
    }
}

fn handleInput(
    io: Io,
    gpa: Allocator,
    args: []const []const u8,
    json_mode: bool,
    out: *Io.Writer,
    err_out: *Io.Writer,
) !void {
    if (args.len > 0 and !std.mem.eql(u8, args[0], "list")) {
        try err_out.writeAll("usage: rig input list [--json]\n");
        return error.InvalidArguments;
    }
    const devs = try input.listInputDevices(io, gpa);
    defer {
        for (devs) |*d| d.deinit(gpa);
        gpa.free(devs);
    }
    if (json_mode) {
        try std.json.Stringify.value(devs, .{ .whitespace = .indent_2 }, out);
        try out.writeByte('\n');
    } else {
        try out.print("Linux Input Devices ({d}):\n", .{devs.len});
        for (devs) |d| {
            try out.print("  [{s}] {s:<22} {s}\n", .{
                if (d.readable) "r " else "--", d.dev_path, d.name,
            });
        }
        try out.writeAll("Tip: Run 'rig pollrate /dev/input/eventN' (requires 'input' group) to measure live Hz.\n");
    }
}

fn handlePollRate(
    gpa: Allocator,
    args: []const []const u8,
    json_mode: bool,
    out: *Io.Writer,
    err_out: *Io.Writer,
) !void {
    if (args.len < 1) {
        try err_out.writeAll("usage: rig pollrate </dev/input/eventN> [--seconds <N>]\n");
        return error.InvalidArguments;
    }
    const dev_path = args[0];
    const secs: u32 = if (findFlagValue(args[1..], "--seconds")) |s| try std.fmt.parseInt(u32, s, 10) else 3;

    if (!json_mode) {
        try out.print("Measuring polling rate on {s} for {d}s — move your mouse or tap keys continuously...\n", .{ dev_path, secs });
        try out.flush();
    }

    const stats = input.measurePollRate(gpa, dev_path, secs) catch |err| {
        if (err == error.AccessDenied) {
            try err_out.print("error: permission denied reading {s}. Add your user to the 'input' group (e.g. extraGroups = [ \"input\" ] on NixOS).\n", .{dev_path});
        }
        return err;
    };

    if (json_mode) {
        try std.json.Stringify.value(stats, .{ .whitespace = .indent_2 }, out);
        try out.writeByte('\n');
    } else if (stats.samples == 0) {
        try out.writeAll("No active events captured during the window — make sure you chose the right event node (run 'rig input list').\n");
    } else {
        try out.print("Polling Rate Results ({d} active intervals):\n", .{stats.samples});
        try out.print("  Average : {d} Hz  (avg interval: {d} us)\n", .{ stats.avg_hz, stats.avg_interval_us });
        try out.print("  Peak    : {d} Hz  (min interval: {d} us)\n", .{ stats.peak_hz, stats.min_interval_us });
    }
}

fn handleDoctor(
    io: Io,
    gpa: Allocator,
    environ: *const std.process.Environ.Map,
    custom_reg: *const custom_drv.CustomDriverRegistry,
    json_mode: bool,
    out: *Io.Writer,
) !void {
    var rep = try doctor.runDiagnostics(io, gpa, environ, custom_reg);
    defer rep.deinit(gpa);

    if (json_mode) {
        try std.json.Stringify.value(rep, .{ .whitespace = .indent_2 }, out);
        try out.writeByte('\n');
        return;
    }

    try out.writeAll("rig doctor — Linux Peripheral Health Check\n\n");
    try out.print("  [OK]  HID sysfs devices detected : {d}\n", .{rep.hid_devices_total});
    try out.print("  [{s}]  hidraw read/write access   : {d} rw, {d} locked\n", .{
        if (rep.hidraw_locked_count == 0) "OK" else "!!",
        rep.hidraw_rw_count,
        rep.hidraw_locked_count,
    });
    if (rep.hidraw_locked_count > 0) {
        try out.writeAll("        -> Fix: run 'rig udev-rules --nixos' (or 'rig udev-rules') to enable non-root uaccess.\n");
    }
    try out.print("  [{s}]  evdev input access (Hz)    : {d}/{d} readable\n", .{
        if (rep.input_readable_count > 0) "OK" else "!!",
        rep.input_readable_count,
        rep.input_devices_total,
    });
    if (rep.input_readable_count == 0 and rep.input_devices_total > 0) {
        try out.writeAll("        -> Tip: add your user to the 'input' group to use 'rig pollrate'.\n");
    }
    try out.print("  [{s}]  netlink live hotplug       : {s}\n", .{
        if (rep.netlink_hotplug_ok) "OK" else "!!",
        if (rep.netlink_hotplug_ok) "active" else "unavailable",
    });
    try out.print("  [OK]  Sysfs LEDs / Batteries     : {d} LEDs, {d} wireless batteries\n", .{ rep.sysfs_leds_count, rep.batteries_count });
    try out.print("  [OK]  Custom JSON drivers loaded : {d} (dir: {s})\n", .{ rep.custom_drivers_loaded, rep.user_drivers_dir });
}

fn handleUdevRules(
    io: Io,
    gpa: Allocator,
    custom_reg: *const custom_drv.CustomDriverRegistry,
    args: []const []const u8,
    out: *Io.Writer,
) !void {
    const nixos_fmt = hasFlag(args, "--nixos");
    var scan = try sysfs.scanAllWithCustomDrivers(io, gpa, .{}, custom_reg);
    defer scan.deinit(gpa);
    try udev.writeUdevRules(gpa, out, scan.peripherals, nixos_fmt);
}

fn matchesQuery(gpa: Allocator, p: model.Peripheral, query: []const u8) bool {
    if (std.ascii.eqlIgnoreCase(p.id, query)) return true;
    const vp = p.vidPidAlloc(gpa) catch return false;
    defer gpa.free(vp);
    if (std.ascii.eqlIgnoreCase(vp, query)) return true;
    if (p.hidraw_path) |hp| {
        if (std.mem.eql(u8, hp, query)) return true;
    }
    if (query.len > 0 and query.len <= p.name.len) {
        var i: usize = 0;
        while (i + query.len <= p.name.len) : (i += 1) {
            if (std.ascii.eqlIgnoreCase(p.name[i .. i + query.len], query)) return true;
        }
    }
    return false;
}

fn findFlagValue(args: []const []const u8, flag: []const u8) ?[]const u8 {
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], flag) and i + 1 < args.len) return args[i + 1];
    }
    return null;
}

fn hasFlag(args: []const []const u8, flag: []const u8) bool {
    for (args) |a| {
        if (std.mem.eql(u8, a, flag)) return true;
    }
    return false;
}

fn printHelp(out: *Io.Writer) !void {
    try out.writeAll(
        \\rig - Zero-bloat Unified Linux Peripheral Hub (Zig)
        \\
        \\USAGE:
        \\  rig                                           Launch interactive TUI (with live hotplug)
        \\  rig tui                                       Launch interactive TUI
        \\  rig list [--json]                             List HID devices, sysfs LEDs, & batteries
        \\  rig inspect <id|vid:pid|name> [--json]        Decode USB HID report descriptors
        \\  rig driver list [--json]                      List built-in & user JSON drivers
        \\  rig driver init <vid:pid> [--out <file>]      Scaffold a custom driver JSON from hardware
        \\  rig rgb <id|vid:pid> --color <RRGGBB>         Control RGB lighting (built-in or custom)
        \\          [--mode static|breathing|rainbow|off]
        \\  rig led list | set <name> <brightness>        Inspect or control /sys/class/leds
        \\  rig profile list | save <name> | apply <name> Manage peripheral profiles
        \\  rig monitor </dev/hidrawN> [--count N]        Live HID input report hex viewer
        \\  rig input list [--json]                       List Linux /dev/input/event* devices
        \\  rig pollrate </dev/input/eventN> [--seconds N] Measure live mouse/keyboard Hz rate
        \\  rig doctor [--json]                           Check hidraw, udev, input & hotplug health
        \\  rig udev-rules [--nixos]                      Generate uaccess udev rules for hardware
        \\
        \\GLOBAL FLAGS:
        \\  --json                                        Emit machine-readable JSON output
        \\  -h, --help                                    Show this help
        \\  -V, --version                                 Show version
        \\
    );
}
