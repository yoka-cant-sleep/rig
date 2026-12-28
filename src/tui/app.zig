const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const model = @import("../model.zig");
const vendors = @import("../vendors.zig");
const sysfs = @import("../sysfs.zig");
const hid_desc = @import("../hid_desc.zig");
const hotplug = @import("../hotplug.zig");
const udev = @import("../udev.zig");
const asus_aura = @import("../drivers/asus_aura.zig");
const custom_drv = @import("../drivers/custom.zig");
const term_mod = @import("term.zig");

const Tab = enum(u8) {
    overview = 0,
    descriptor = 1,
    leds_power = 2,
    udev_rules = 3,
};

const ColorPreset = struct {
    name: []const u8,
    hex: []const u8,
    color: model.RgbColor,
};

const color_presets = [_]ColorPreset{
    .{ .name = "Cyan", .hex = "38BDF8", .color = .{ .r = 0x38, .g = 0xBD, .b = 0xF8 } },
    .{ .name = "Crimson", .hex = "EF4444", .color = .{ .r = 0xEF, .g = 0x44, .b = 0x44 } },
    .{ .name = "Emerald", .hex = "22C55E", .color = .{ .r = 0x22, .g = 0xC5, .b = 0x5E } },
    .{ .name = "Violet", .hex = "A855F7", .color = .{ .r = 0xA8, .g = 0x55, .b = 0xF7 } },
    .{ .name = "Amber", .hex = "F59E0B", .color = .{ .r = 0xF5, .g = 0x9E, .b = 0x0B } },
    .{ .name = "White", .hex = "FFFFFF", .color = .{ .r = 0xFF, .g = 0xFF, .b = 0xFF } },
};

const modes = [_]model.RgbMode{ .static, .breathing, .rainbow, .off };

pub fn run(io: Io, allocator: Allocator, custom_reg: *const custom_drv.CustomDriverRegistry) !void {
    var watcher: ?hotplug.HotplugWatcher = hotplug.HotplugWatcher.open() catch null;
    defer if (watcher) |*w| w.close();

    var scan = try sysfs.scanAllWithCustomDrivers(io, allocator, .{}, custom_reg);
    defer scan.deinit(allocator);

    var term = try term_mod.Terminal.enterRaw();
    defer term.deinit();

    var selected: usize = 0;
    var active_tab: Tab = .overview;
    var color_idx: usize = 0;
    var mode_idx: usize = 0;
    var show_help = false;

    var status_buf: [256]u8 = undefined;
    var status_msg: []const u8 = if (watcher != null)
        "Live hotplug active (netlink). Press '?' for help, 'q' to quit."
    else
        "Press 'r' to rescan, '?' for help, 'q' to quit.";

    var frame: Io.Writer.Allocating = .init(allocator);
    defer frame.deinit();

    var udev_cache: Io.Writer.Allocating = .init(allocator);
    defer udev_cache.deinit();
    try udev.writeUdevRules(allocator, &udev_cache.writer, scan.peripherals, true);

    while (true) {
        if (scan.peripherals.len == 0) {
            selected = 0;
        } else if (selected >= scan.peripherals.len) {
            selected = scan.peripherals.len - 1;
        }

        frame.clearRetainingCapacity();
        try render(
            &frame.writer,
            term.getSize(),
            scan,
            selected,
            active_tab,
            color_presets[color_idx],
            modes[mode_idx],
            udev_cache.written(),
            watcher != null,
            show_help,
            status_msg,
        );
        term.flush(frame.written());

        const ev = try term.waitEvent(if (watcher) |w| w.fd else null, 500);
        switch (ev) {
            .timeout => continue,
            .hotplug => {
                if (watcher) |w| {
                    if (w.drainRelevantEvents()) {
                        scan.deinit(allocator);
                        scan = try sysfs.scanAllWithCustomDrivers(io, allocator, .{}, custom_reg);
                        udev_cache.clearRetainingCapacity();
                        try udev.writeUdevRules(allocator, &udev_cache.writer, scan.peripherals, true);
                        status_msg = "Hotplug event detected — rescanned peripherals.";
                    }
                }
            },
            .key => |key| {
                if (show_help) {
                    show_help = false;
                    continue;
                }
                switch (key) {
                    .ctrl_c => break,
                    .up => if (selected > 0) {
                        selected -= 1;
                    },
                    .down => if (selected + 1 < scan.peripherals.len) {
                        selected += 1;
                    },
                    .tab => active_tab = @enumFromInt((@intFromEnum(active_tab) + 1) % 4),
                    .enter => {
                        if (scan.peripherals.len > 0) {
                            const p = scan.peripherals[selected];
                            if (!p.supports_rgb) {
                                status_msg = "Selected device has no RGB driver yet (inspect HID descriptor on tab 2).";
                            } else if (p.hidraw_path) |hpath| {
                                const apply_res = if (custom_reg.findById(p.rig_driver)) |spec|
                                    custom_drv.applyRgb(spec, hpath, modes[mode_idx], color_presets[color_idx].color)
                                else
                                    asus_aura.applyRgb(hpath, modes[mode_idx], color_presets[color_idx].color);
                                apply_res catch |err| {
                                    status_msg = switch (err) {
                                        error.AccessDenied => "AccessDenied on hidraw — apply udev rules (see tab 4: 'rig udev-rules --nixos').",
                                        else => std.fmt.bufPrint(&status_buf, "RGB apply failed: {s}", .{@errorName(err)}) catch "RGB apply failed",
                                    };
                                    continue;
                                };
                                status_msg = std.fmt.bufPrint(&status_buf, "Applied {s} #{s} to {s}!", .{
                                    modes[mode_idx].label(), color_presets[color_idx].hex, p.name,
                                }) catch "Applied RGB.";
                            }
                        }
                    },
                    .char => |c| switch (c) {
                        'q' => break,
                        '?' => show_help = true,
                        'j' => if (selected + 1 < scan.peripherals.len) {
                            selected += 1;
                        },
                        'k' => if (selected > 0) {
                            selected -= 1;
                        },
                        '1' => active_tab = .overview,
                        '2' => active_tab = .descriptor,
                        '3' => active_tab = .leds_power,
                        '4' => active_tab = .udev_rules,
                        'c' => {
                            color_idx = (color_idx + 1) % color_presets.len;
                            status_msg = std.fmt.bufPrint(&status_buf, "RGB preset: {s} (#{s}) — press Enter on RGB device to apply.", .{
                                color_presets[color_idx].name, color_presets[color_idx].hex,
                            }) catch "Changed color preset.";
                        },
                        'm' => {
                            mode_idx = (mode_idx + 1) % modes.len;
                            status_msg = std.fmt.bufPrint(&status_buf, "RGB mode: {s} — press Enter on RGB device to apply.", .{
                                modes[mode_idx].label(),
                            }) catch "Changed RGB mode.";
                        },
                        'r' => {
                            scan.deinit(allocator);
                            scan = try sysfs.scanAllWithCustomDrivers(io, allocator, .{}, custom_reg);
                            udev_cache.clearRetainingCapacity();
                            try udev.writeUdevRules(allocator, &udev_cache.writer, scan.peripherals, true);
                            status_msg = "Rescanned sysfs peripherals, LEDs, and power supplies.";
                        },
                        else => {},
                    },
                    else => {},
                }
            },
        }
    }
}

fn render(
    writer: *Io.Writer,
    size: term_mod.Size,
    scan: sysfs.ScanResult,
    selected: usize,
    active_tab: Tab,
    preset: ColorPreset,
    mode: model.RgbMode,
    udev_text: []const u8,
    hotplug_active: bool,
    show_help: bool,
    status_msg: []const u8,
) !void {
    const cols: usize = @max(size.cols, 44);
    const rows: usize = @max(size.rows, 14);

    try writer.writeAll("\x1b[H");

    // Row 1: Header
    var hdr_buf: [256]u8 = undefined;
    const hdr = std.fmt.bufPrint(&hdr_buf, " rig | Peripherals: {d} | LEDs: {d} | Batteries: {d} | Hotplug: {s} ", .{
        scan.peripherals.len,
        scan.leds.len,
        scan.batteries.len,
        if (hotplug_active) "LIVE" else "MANUAL",
    }) catch " rig ";
    try writer.writeAll("\x1b[1;30;42m");
    try term_mod.writeClipped(writer, hdr, cols);
    try writer.writeAll("\x1b[0m");

    const left_w: usize = @max((cols * 44) / 100, 24);
    const right_w: usize = cols - left_w - 1;
    const body_rows: usize = rows - 3;

    // Row 2: Subheaders (high-contrast across all terminal themes)
    try term_mod.moveTo(writer, 2, 1);
    try writer.writeAll("\x1b[1;30;47m");
    try term_mod.writeClipped(writer, " Connected HID Peripherals", left_w);
    try writer.writeAll("\x1b[0m│");

    var rhdr_buf: [160]u8 = undefined;
    const rhdr = std.fmt.bufPrint(&rhdr_buf, " {s}1:Overview{s} {s}2:HID Desc{s} {s}3:LED/Pwr{s} {s}4:Udev{s}", .{
        if (active_tab == .overview) "[" else " ",
        if (active_tab == .overview) "]" else " ",
        if (active_tab == .descriptor) "[" else " ",
        if (active_tab == .descriptor) "]" else " ",
        if (active_tab == .leds_power) "[" else " ",
        if (active_tab == .leds_power) "]" else " ",
        if (active_tab == .udev_rules) "[" else " ",
        if (active_tab == .udev_rules) "]" else " ",
    }) catch " Details";
    try writer.writeAll("\x1b[1;30;47m");
    try term_mod.writeClipped(writer, rhdr, right_w);
    try writer.writeAll("\x1b[0m");

    const cur_p: ?model.Peripheral = if (scan.peripherals.len > 0) scan.peripherals[selected] else null;

    var r: usize = 0;
    while (r < body_rows) : (r += 1) {
        try term_mod.moveTo(writer, 3 + r, 1);

        // Left pane
        if (r < scan.peripherals.len) {
            const p = scan.peripherals[r];
            var lbuf: [256]u8 = undefined;
            const perm = if (p.hidraw_path == null) "----" else if (p.hidraw_accessible) "[rw]" else "[ro]";
            const line = std.fmt.bufPrint(&lbuf, " {s} {x:0>4}:{x:0>4} {s}", .{
                perm, p.vendor_id, p.product_id, p.name,
            }) catch p.name;

            if (r == selected) {
                try writer.writeAll("\x1b[1;30;47m");
                try term_mod.writeClipped(writer, line, left_w);
                try writer.writeAll("\x1b[0m");
            } else {
                try term_mod.writeClipped(writer, line, left_w);
            }
        } else if (r == 0 and scan.peripherals.len == 0) {
            try writer.writeAll("\x1b[2m");
            try term_mod.writeClipped(writer, " (no HID devices found)", left_w);
            try writer.writeAll("\x1b[0m");
        } else {
            try writer.splatByteAll(' ', left_w);
        }

        try writer.writeAll("│");

        // Right pane
        var rbuf: [256]u8 = undefined;
        var rline: []const u8 = "";
        var rstyle: []const u8 = "";

        if (show_help) {
            const help = [_][]const u8{
                " Keybindings:",
                "   j / k, Up / Down  Select peripheral",
                "   1 / 2 / 3 / 4     Switch details tab",
                "   Tab               Next details tab",
                "   c                 Cycle RGB preset color",
                "   m                 Cycle RGB lighting mode",
                "   Enter             Apply RGB to selected RGB controller",
                "   r                 Rescan sysfs devices",
                "   q                 Quit",
                "   (Press any key to close help)",
            };
            if (r < help.len) rline = help[r];
        } else {
            switch (active_tab) {
                .overview => {
                    if (cur_p) |p| {
                        rline = switch (r) {
                            0 => blk: {
                                rstyle = "\x1b[1;36m";
                                break :blk std.fmt.bufPrint(&rbuf, " {s}", .{p.name}) catch p.name;
                            },
                            1 => std.fmt.bufPrint(&rbuf, "  Brand    : {s}", .{vendors.lookup(p.vendor_id)}) catch "",
                            2 => std.fmt.bufPrint(&rbuf, "  Sysfs ID : {s}", .{p.id}) catch "",
                            3 => std.fmt.bufPrint(&rbuf, "  VID:PID  : {x:0>4}:{x:0>4} ({s})", .{ p.vendor_id, p.product_id, p.bus.label() }) catch "",
                            4 => std.fmt.bufPrint(&rbuf, "  Kind     : {s}", .{p.kind.label()}) catch "",
                            5 => std.fmt.bufPrint(&rbuf, "  Driver   : {s} (kernel: {s})", .{ p.rig_driver, p.kernel_driver }) catch "",
                            6 => std.fmt.bufPrint(&rbuf, "  Hidraw   : {s} ({s})", .{
                                p.hidraw_path orelse "none",
                                if (p.hidraw_accessible) "read/write OK" else "needs udev uaccess",
                            }) catch "",
                            8 => blk: {
                                if (p.supports_rgb) {
                                    rstyle = "\x1b[1;32m";
                                    break :blk std.fmt.bufPrint(&rbuf, "  RGB Control Ready — Mode: [{s}]  Color: {s} (#{s})", .{
                                        mode.label(), preset.name, preset.hex,
                                    }) catch "";
                                } else {
                                    rstyle = "\x1b[2m";
                                    break :blk "  Generic HID inspection mode (check tab 2 for vendor reports)";
                                }
                            },
                            9 => if (p.supports_rgb) "  Press 'c' color, 'm' mode, Enter to apply to hardware." else "",
                            else => "",
                        };
                    }
                },
                .descriptor => {
                    if (cur_p) |p| {
                        const d = p.descriptor;
                        if (r == 0) {
                            rstyle = "\x1b[1;36m";
                            rline = std.fmt.bufPrint(&rbuf, " HID Report Descriptor ({d} bytes, {d} report group(s))", .{ d.raw_len, d.reports.len }) catch "";
                        } else if (r == 1) {
                            rline = std.fmt.bufPrint(&rbuf, "  Capabilities: kbd={} mouse={} pad={} media={} vendor={}", .{
                                d.has_keyboard, d.has_mouse, d.has_gamepad, d.has_consumer_control, d.has_vendor_page,
                            }) catch "";
                        } else if (r >= 3 and r - 3 < d.reports.len) {
                            const rep = d.reports[r - 3];
                            rline = std.fmt.bufPrint(&rbuf, "  ID=0x{x:0>2} Page=0x{x:0>4} ({s}) IN={d}B OUT={d}B FEAT={d}B", .{
                                rep.report_id,
                                rep.usage_page,
                                hid_desc.usagePageName(rep.usage_page),
                                (rep.input_bits + 7) / 8,
                                (rep.output_bits + 7) / 8,
                                (rep.feature_bits + 7) / 8,
                            }) catch "";
                        }
                    }
                },
                .leds_power => {
                    if (r == 0) {
                        rstyle = "\x1b[1;36m";
                        rline = std.fmt.bufPrint(&rbuf, " Sysfs LEDs ({d}) & Wireless Batteries ({d})", .{ scan.leds.len, scan.batteries.len }) catch "";
                    } else if (r - 1 < scan.leds.len) {
                        const l = scan.leds[r - 1];
                        rline = std.fmt.bufPrint(&rbuf, "  LED  {s:<24} {d}/{d}  trigger=[{s}]", .{ l.name, l.brightness, l.max_brightness, l.trigger }) catch l.name;
                    } else {
                        const b_idx = r - 1 - scan.leds.len;
                        if (b_idx < scan.batteries.len) {
                            const b = scan.batteries[b_idx];
                            rline = std.fmt.bufPrint(&rbuf, "  BAT  {s:<24} {d}% ({s})", .{ b.model_name, b.capacity orelse 0, b.status }) catch b.name;
                        }
                    }
                },
                .udev_rules => {
                    var line_it = std.mem.splitScalar(u8, udev_text, '\n');
                    var idx: usize = 0;
                    while (line_it.next()) |ln| : (idx += 1) {
                        if (idx == r) {
                            rline = std.fmt.bufPrint(&rbuf, " {s}", .{ln}) catch ln;
                            break;
                        }
                    }
                },
            }
        }

        if (rstyle.len > 0) try writer.writeAll(rstyle);
        try term_mod.writeClipped(writer, rline, right_w);
        if (rstyle.len > 0) try writer.writeAll("\x1b[0m");
    }

    // Bottom status bar
    try term_mod.moveTo(writer, rows, 1);
    try writer.writeAll("\x1b[7m");
    try term_mod.writeClipped(writer, status_msg, cols);
    try writer.writeAll("\x1b[0m");
}
