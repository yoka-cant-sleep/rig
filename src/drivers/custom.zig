const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Dir = std.Io.Dir;
const model = @import("../model.zig");
const hidraw = @import("hidraw.zig");

/// Declarative community/user peripheral driver stored as JSON in:
///   - `$RIG_DRIVERS_DIR/*.json` (if set)
///   - `~/.config/rig/drivers/*.json`
///   - `/etc/rig/drivers/*.json`
///
/// Packet templates are space-separated hex bytes supporting `{r}`, `{g}`, `{b}` placeholders,
/// e.g. "ec 36 00 00 ff ff {r} {g} {b}". Each packet is zero-padded to `report_size`.
pub const CustomDriverSpec = struct {
    id: []const u8,
    name: []const u8,
    author: []const u8 = "community",
    vendor_id: []const u8, // 4-digit hex e.g. "0b05"
    product_id: []const u8, // 4-digit hex e.g. "19af"
    /// Optional 4-digit hex HID Usage Page filter (e.g. "ff1b") for multi-interface USB devices.
    usage_page: ?[]const u8 = null,
    device_kind: []const u8 = "hid_other",
    report_size: usize = 65,
    supports_rgb: bool = false,
    static_packets: []const []const u8 = &.{},
    breathing_packets: []const []const u8 = &.{},
    rainbow_packets: []const []const u8 = &.{},
    off_packets: []const []const u8 = &.{},
    notes: []const u8 = "",

    pub fn parsedVid(self: CustomDriverSpec) !u16 {
        return parseHex16(self.vendor_id);
    }

    pub fn parsedPid(self: CustomDriverSpec) !u16 {
        return parseHex16(self.product_id);
    }

    pub fn parsedUsagePage(self: CustomDriverSpec) ?u16 {
        const up = self.usage_page orelse return null;
        return parseHex16(up) catch null;
    }

    pub fn parsedKind(self: CustomDriverSpec) ?model.DeviceKind {
        if (std.ascii.eqlIgnoreCase(self.device_kind, "keyboard")) return .keyboard;
        if (std.ascii.eqlIgnoreCase(self.device_kind, "mouse")) return .mouse;
        if (std.ascii.eqlIgnoreCase(self.device_kind, "headset")) return .headset;
        if (std.ascii.eqlIgnoreCase(self.device_kind, "rgb_controller")) return .rgb_controller;
        if (std.ascii.eqlIgnoreCase(self.device_kind, "gamepad")) return .gamepad;
        return null;
    }
};

pub const CustomDriverRegistry = struct {
    parsed: std.ArrayList(std.json.Parsed(CustomDriverSpec)),
    specs: std.ArrayList(CustomDriverSpec),

    pub fn initEmpty() CustomDriverRegistry {
        return .{ .parsed = .empty, .specs = .empty };
    }

    pub fn deinit(self: *CustomDriverRegistry, allocator: Allocator) void {
        for (self.parsed.items) |p| p.deinit();
        self.parsed.deinit(allocator);
        self.specs.deinit(allocator);
        self.* = undefined;
    }

    pub fn loadDefaultDirs(
        io: Io,
        allocator: Allocator,
        environ: *const std.process.Environ.Map,
    ) !CustomDriverRegistry {
        var reg = initEmpty();
        errdefer reg.deinit(allocator);

        const user_dir = try resolveUserDriversDir(allocator, environ);
        defer allocator.free(user_dir);
        try reg.loadDir(io, allocator, user_dir);

        try reg.loadDir(io, allocator, "/etc/rig/drivers");
        return reg;
    }

    pub fn loadDir(self: *CustomDriverRegistry, io: Io, allocator: Allocator, dir_path: []const u8) !void {
        var dir = openDirPath(io, dir_path, .{ .iterate = true }) catch |err| switch (err) {
            error.FileNotFound, error.AccessDenied => return,
            else => return err,
        };
        defer dir.close(io);

        var it = dir.iterate();
        while (try it.next(io)) |entry| {
            if (entry.kind != .file) continue;
            if (!std.mem.endsWith(u8, entry.name, ".json")) continue;

            const full = try std.fs.path.join(allocator, &.{ dir_path, entry.name });
            defer allocator.free(full);

            const bytes = readFileAlloc(io, allocator, full) catch continue;
            defer allocator.free(bytes);

            const parsed = std.json.parseFromSlice(CustomDriverSpec, allocator, bytes, .{
                .allocate = .alloc_always,
                .ignore_unknown_fields = true,
            }) catch continue;

            // Validate VID/PID hex up-front
            _ = parsed.value.parsedVid() catch {
                parsed.deinit();
                continue;
            };
            _ = parsed.value.parsedPid() catch {
                parsed.deinit();
                continue;
            };

            try self.parsed.append(allocator, parsed);
            try self.specs.append(allocator, parsed.value);
        }
    }

    pub fn findMatch(
        self: CustomDriverRegistry,
        vid: u16,
        pid: u16,
        descriptor: model.HidDescriptorSummary,
    ) ?CustomDriverSpec {
        for (self.specs.items) |spec| {
            const sv = spec.parsedVid() catch continue;
            const sp = spec.parsedPid() catch continue;
            if (sv != vid or sp != pid) continue;

            if (spec.parsedUsagePage()) |want_page| {
                var page_found = false;
                if (descriptor.vendor_usage_page) |vp| {
                    if (vp == want_page) page_found = true;
                }
                for (descriptor.reports) |rep| {
                    if (rep.usage_page == want_page) {
                        page_found = true;
                        break;
                    }
                }
                if (!page_found) continue;
            }
            return spec;
        }
        return null;
    }

    pub fn findById(self: CustomDriverRegistry, id: []const u8) ?CustomDriverSpec {
        for (self.specs.items) |spec| {
            if (std.ascii.eqlIgnoreCase(spec.id, id)) return spec;
        }
        return null;
    }
};

pub fn resolveUserDriversDir(allocator: Allocator, environ: *const std.process.Environ.Map) ![]u8 {
    if (environ.get("RIG_DRIVERS_DIR")) |override| {
        return allocator.dupe(u8, override);
    }
    if (environ.get("RIG_CONFIG_DIR")) |cfg| {
        return std.fs.path.join(allocator, &.{ cfg, "drivers" });
    }
    if (environ.get("XDG_CONFIG_HOME")) |xdg| {
        return std.fs.path.join(allocator, &.{ xdg, "rig", "drivers" });
    }
    if (environ.get("HOME")) |home| {
        return std.fs.path.join(allocator, &.{ home, ".config", "rig", "drivers" });
    }
    return allocator.dupe(u8, ".rig-drivers");
}

/// Renders a single hex packet template (with `{r}`, `{g}`, `{b}` substitutions) into `out_buf`.
pub fn renderPacketTemplate(
    template: []const u8,
    report_size: usize,
    color: model.RgbColor,
    out_buf: []u8,
) ![]u8 {
    if (report_size == 0 or report_size > out_buf.len) return error.InvalidReportSize;
    @memset(out_buf[0..report_size], 0);

    var pos: usize = 0;
    var it = std.mem.tokenizeAny(u8, template, " \t,");
    while (it.next()) |tok| {
        if (pos >= report_size) return error.PacketExceedsReportSize;
        if (std.ascii.eqlIgnoreCase(tok, "{r}")) {
            out_buf[pos] = color.r;
        } else if (std.ascii.eqlIgnoreCase(tok, "{g}")) {
            out_buf[pos] = color.g;
        } else if (std.ascii.eqlIgnoreCase(tok, "{b}")) {
            out_buf[pos] = color.b;
        } else {
            const clean = if (std.mem.startsWith(u8, tok, "0x") or std.mem.startsWith(u8, tok, "0X"))
                tok[2..]
            else
                tok;
            out_buf[pos] = try std.fmt.parseInt(u8, clean, 16);
        }
        pos += 1;
    }
    return out_buf[0..report_size];
}

pub fn applyRgb(
    spec: CustomDriverSpec,
    hidraw_path: []const u8,
    mode: model.RgbMode,
    color: model.RgbColor,
) !void {
    const packets = switch (mode) {
        .static => spec.static_packets,
        .breathing => if (spec.breathing_packets.len > 0) spec.breathing_packets else spec.static_packets,
        .rainbow => if (spec.rainbow_packets.len > 0) spec.rainbow_packets else spec.static_packets,
        .off => if (spec.off_packets.len > 0) spec.off_packets else spec.static_packets,
    };
    if (packets.len == 0) return error.DriverModeNotConfigured;

    const effective_color: model.RgbColor = if (mode == .off) .{ .r = 0, .g = 0, .b = 0 } else color;

    var dev = try hidraw.HidrawDevice.open(hidraw_path);
    defer dev.close();

    var pkt_buf: [512]u8 = undefined;
    for (packets) |tpl| {
        const frame = try renderPacketTemplate(tpl, spec.report_size, effective_color, &pkt_buf);
        _ = try dev.writeReport(frame);
    }
}

/// Generates a clean starter custom driver JSON file from a detected peripheral's real HID descriptor.
pub fn writeStarterDriverTemplate(
    io: Io,
    allocator: Allocator,
    dest_path: []const u8,
    p: model.Peripheral,
) !void {
    const vid_hex = try std.fmt.allocPrint(allocator, "{x:0>4}", .{p.vendor_id});
    defer allocator.free(vid_hex);
    const pid_hex = try std.fmt.allocPrint(allocator, "{x:0>4}", .{p.product_id});
    defer allocator.free(pid_hex);

    const up_hex: ?[]u8 = if (p.descriptor.vendor_usage_page) |vp|
        try std.fmt.allocPrint(allocator, "{x:0>4}", .{vp})
    else
        null;
    defer if (up_hex) |u| allocator.free(u);

    var report_size: usize = 65;
    var first_report_id: u8 = 0x00;
    for (p.descriptor.reports) |rep| {
        const out_bytes = (rep.output_bits + 7) / 8;
        if (out_bytes > 0) {
            first_report_id = rep.report_id;
            report_size = if (rep.report_id != 0) out_bytes + 1 else out_bytes;
            break;
        }
    }

    const id_str = try std.fmt.allocPrint(allocator, "custom-{s}-{s}", .{ vid_hex, pid_hex });
    defer allocator.free(id_str);

    const sample_pkt = try std.fmt.allocPrint(allocator, "{x:0>2} 00 {{r}} {{g}} {{b}}", .{first_report_id});
    defer allocator.free(sample_pkt);

    const spec: CustomDriverSpec = .{
        .id = id_str,
        .name = p.name,
        .author = "user",
        .vendor_id = vid_hex,
        .product_id = pid_hex,
        .usage_page = up_hex,
        .device_kind = @tagName(p.kind),
        .report_size = report_size,
        .supports_rgb = false,
        .static_packets = &.{sample_pkt},
        .off_packets = &.{sample_pkt},
        .notes = "Auto-generated from 'rig driver init'. Fill in verified HID packets, set supports_rgb=true, and consider opening a PR on GitHub!",
    };

    if (std.fs.path.dirname(dest_path)) |parent| {
        try ensureDirPath(io, parent);
    }

    var buf: Io.Writer.Allocating = .init(allocator);
    defer buf.deinit();
    try std.json.Stringify.value(spec, .{ .whitespace = .indent_2 }, &buf.writer);
    try buf.writer.writeByte('\n');

    var file = if (std.fs.path.isAbsolute(dest_path))
        try Dir.createFileAbsolute(io, dest_path, .{ .truncate = true })
    else
        try Dir.cwd().createFile(io, dest_path, .{ .truncate = true });
    defer file.close(io);
    try file.writeStreamingAll(io, buf.written());
}

fn parseHex16(s: []const u8) !u16 {
    const clean = if (std.mem.startsWith(u8, s, "0x") or std.mem.startsWith(u8, s, "0X")) s[2..] else s;
    return std.fmt.parseInt(u16, clean, 16);
}

fn ensureDirPath(io: Io, path: []const u8) !void {
    if (std.fs.path.isAbsolute(path)) {
        var root = try Dir.openDirAbsolute(io, "/", .{});
        defer root.close(io);
        const rel = std.mem.trimStart(u8, path, "/");
        if (rel.len > 0) try root.createDirPath(io, rel);
    } else {
        try Dir.cwd().createDirPath(io, path);
    }
}

fn openDirPath(io: Io, path: []const u8, opts: Dir.OpenOptions) !Dir {
    if (std.fs.path.isAbsolute(path)) return Dir.openDirAbsolute(io, path, opts);
    return Dir.cwd().openDir(io, path, opts);
}

fn readFileAlloc(io: Io, allocator: Allocator, path: []const u8) ![]u8 {
    if (std.fs.path.isAbsolute(path)) {
        var root = try Dir.openDirAbsolute(io, "/", .{});
        defer root.close(io);
        return root.readFileAlloc(io, std.mem.trimStart(u8, path, "/"), allocator, .limited(256 * 1024));
    }
    return Dir.cwd().readFileAlloc(io, path, allocator, .limited(256 * 1024));
}

test "custom driver registry loads JSON plugin and renders RGB packet templates" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.writeFile(io, .{
        .sub_path = "my-kb.json",
        .data =
        \\{
        \\  "id": "demo-he-rgb",
        \\  "name": "Demo Hall-Effect Keyboard",
        \\  "vendor_id": "2e3c",
        \\  "product_id": "c365",
        \\  "usage_page": "ff1b",
        \\  "device_kind": "keyboard",
        \\  "report_size": 64,
        \\  "supports_rgb": true,
        \\  "static_packets": ["01 a0 {r} {g} {b} ff"]
        \\}
        ,
    });

    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const dir_len = try tmp.dir.realPath(io, &path_buf);

    var reg = CustomDriverRegistry.initEmpty();
    defer reg.deinit(gpa);
    try reg.loadDir(io, gpa, path_buf[0..dir_len]);

    try std.testing.expectEqual(@as(usize, 1), reg.specs.items.len);

    // Should match interface with vendor page 0xff1b, and NOT match boot keyboard interface (no vendor page)
    const boot_desc: model.HidDescriptorSummary = .{ .has_keyboard = true };
    try std.testing.expect(reg.findMatch(0x2E3C, 0xC365, boot_desc) == null);

    const vendor_desc: model.HidDescriptorSummary = .{ .has_vendor_page = true, .vendor_usage_page = 0xFF1B };
    const matched = reg.findMatch(0x2E3C, 0xC365, vendor_desc).?;
    try std.testing.expectEqualStrings("demo-he-rgb", matched.id);

    var pkt_buf: [128]u8 = undefined;
    const rendered = try renderPacketTemplate(
        matched.static_packets[0],
        matched.report_size,
        .{ .r = 0x38, .g = 0xBD, .b = 0xF8 },
        &pkt_buf,
    );
    try std.testing.expectEqual(@as(usize, 64), rendered.len);
    try std.testing.expectEqual(@as(u8, 0x01), rendered[0]);
    try std.testing.expectEqual(@as(u8, 0xA0), rendered[1]);
    try std.testing.expectEqual(@as(u8, 0x38), rendered[2]);
    try std.testing.expectEqual(@as(u8, 0xBD), rendered[3]);
    try std.testing.expectEqual(@as(u8, 0xF8), rendered[4]);
    try std.testing.expectEqual(@as(u8, 0xFF), rendered[5]);
    try std.testing.expectEqual(@as(u8, 0x00), rendered[63]);
}
