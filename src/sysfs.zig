const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Dir = std.Io.Dir;
const model = @import("model.zig");
const hid_desc = @import("hid_desc.zig");
const hidraw = @import("drivers/hidraw.zig");
const asus_aura = @import("drivers/asus_aura.zig");
const custom_drv = @import("drivers/custom.zig");

pub const SysfsRoots = struct {
    hid_devices: []const u8 = "/sys/bus/hid/devices",
    leds: []const u8 = "/sys/class/leds",
    power_supply: []const u8 = "/sys/class/power_supply",
    dev_dir: []const u8 = "/dev",
};

pub const ScanResult = struct {
    peripherals: []model.Peripheral,
    leds: []model.SysfsLed,
    batteries: []model.PowerBattery,

    pub fn deinit(self: *ScanResult, allocator: Allocator) void {
        for (self.peripherals) |*p| p.deinit(allocator);
        allocator.free(self.peripherals);
        for (self.leds) |*l| l.deinit(allocator);
        allocator.free(self.leds);
        for (self.batteries) |*b| b.deinit(allocator);
        allocator.free(self.batteries);
        self.* = undefined;
    }
};

pub fn scanAll(io: Io, allocator: Allocator, roots: SysfsRoots) !ScanResult {
    return scanAllWithCustomDrivers(io, allocator, roots, null);
}

pub fn scanAllWithCustomDrivers(
    io: Io,
    allocator: Allocator,
    roots: SysfsRoots,
    custom_reg: ?*const custom_drv.CustomDriverRegistry,
) !ScanResult {
    const peripherals = try scanHidDevicesWithCustomDrivers(io, allocator, roots, custom_reg);
    errdefer {
        for (peripherals) |*p| p.deinit(allocator);
        allocator.free(peripherals);
    }

    const leds = try scanLeds(io, allocator, roots.leds);
    errdefer {
        for (leds) |*l| l.deinit(allocator);
        allocator.free(leds);
    }

    const batteries = try scanBatteries(io, allocator, roots.power_supply);
    return .{
        .peripherals = peripherals,
        .leds = leds,
        .batteries = batteries,
    };
}

pub fn scanHidDevices(io: Io, allocator: Allocator, roots: SysfsRoots) ![]model.Peripheral {
    return scanHidDevicesWithCustomDrivers(io, allocator, roots, null);
}

pub fn scanHidDevicesWithCustomDrivers(
    io: Io,
    allocator: Allocator,
    roots: SysfsRoots,
    custom_reg: ?*const custom_drv.CustomDriverRegistry,
) ![]model.Peripheral {
    var list: std.ArrayList(model.Peripheral) = .empty;
    errdefer {
        for (list.items) |*p| p.deinit(allocator);
        list.deinit(allocator);
    }

    var dir = openDirPath(io, roots.hid_devices, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound => return list.toOwnedSlice(allocator),
        else => return err,
    };
    defer dir.close(io);

    var it = dir.iterate();
    while (try it.next(io)) |entry| {
        if (entry.kind != .directory and entry.kind != .sym_link) continue;

        const dev_sysfs = try std.fs.path.join(allocator, &.{ roots.hid_devices, entry.name });
        errdefer allocator.free(dev_sysfs);

        const uevent_path = try std.fs.path.join(allocator, &.{ dev_sysfs, "uevent" });
        defer allocator.free(uevent_path);

        const uevent = readFileAllocOpt(io, allocator, uevent_path) catch {
            allocator.free(dev_sysfs);
            continue;
        };
        defer allocator.free(uevent);

        var hid_name: []const u8 = entry.name;
        var kernel_driver: []const u8 = "unknown";
        var bus_id: u16 = 0;
        var vendor_id: u16 = 0;
        var product_id: u16 = 0;

        var lines = std.mem.splitScalar(u8, uevent, '\n');
        while (lines.next()) |raw_line| {
            const line = std.mem.trim(u8, raw_line, " \t\r");
            if (std.mem.startsWith(u8, line, "HID_NAME=")) {
                hid_name = std.mem.trim(u8, line["HID_NAME=".len..], " ");
            } else if (std.mem.startsWith(u8, line, "DRIVER=")) {
                kernel_driver = line["DRIVER=".len..];
            } else if (std.mem.startsWith(u8, line, "HID_ID=")) {
                parseHidId(line["HID_ID=".len..], &bus_id, &vendor_id, &product_id);
            }
        }

        // Parse USB HID Report Descriptor if exposed in sysfs (readable without root!)
        const desc_path = try std.fs.path.join(allocator, &.{ dev_sysfs, "report_descriptor" });
        defer allocator.free(desc_path);
        var descriptor: model.HidDescriptorSummary = .{};
        if (readFileAllocOpt(io, allocator, desc_path)) |desc_bytes| {
            defer allocator.free(desc_bytes);
            descriptor = hid_desc.parseDescriptor(allocator, desc_bytes) catch .{};
        } else |_| {}
        errdefer descriptor.deinit(allocator);

        // Locate matching /dev/hidrawN node via <dev_sysfs>/hidraw/hidraw*
        const hidraw_path = try findHidrawNode(io, allocator, dev_sysfs, roots.dev_dir);
        errdefer if (hidraw_path) |p| allocator.free(p);
        const accessible = if (hidraw_path) |p| hidraw.isAccessibleRw(p) else false;

        const is_aura = asus_aura.matches(vendor_id, product_id);
        const custom_match = if (custom_reg) |reg| reg.findMatch(vendor_id, product_id, descriptor) else null;

        const rig_driver: []const u8 = if (custom_match) |cm|
            cm.id
        else if (is_aura)
            "asus-aura-gen2"
        else
            "generic-hidraw";
        const supports_rgb = if (custom_match) |cm| cm.supports_rgb else is_aura;
        const kind = if (custom_match) |cm|
            cm.parsedKind() orelse classifyDevice(hid_name, vendor_id, product_id, descriptor, is_aura)
        else
            classifyDevice(hid_name, vendor_id, product_id, descriptor, is_aura);

        try list.append(allocator, .{
            .id = try allocator.dupe(u8, entry.name),
            .name = try allocator.dupe(u8, hid_name),
            .vendor_id = vendor_id,
            .product_id = product_id,
            .bus = model.BusType.fromBusId(bus_id),
            .kind = kind,
            .sysfs_path = dev_sysfs,
            .hidraw_path = hidraw_path,
            .hidraw_accessible = accessible,
            .kernel_driver = try allocator.dupe(u8, kernel_driver),
            .rig_driver = rig_driver,
            .supports_rgb = supports_rgb,
            .descriptor = descriptor,
        });
    }

    std.mem.sort(model.Peripheral, list.items, {}, lessThanPeripheral);
    return list.toOwnedSlice(allocator);
}

pub fn scanLeds(io: Io, allocator: Allocator, leds_root: []const u8) ![]model.SysfsLed {
    var list: std.ArrayList(model.SysfsLed) = .empty;
    errdefer {
        for (list.items) |*l| l.deinit(allocator);
        list.deinit(allocator);
    }

    var dir = openDirPath(io, leds_root, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound => return list.toOwnedSlice(allocator),
        else => return err,
    };
    defer dir.close(io);

    var it = dir.iterate();
    while (try it.next(io)) |entry| {
        if (entry.kind != .directory and entry.kind != .sym_link) continue;

        const b_path = try std.fs.path.join(allocator, &.{ leds_root, entry.name, "brightness" });
        defer allocator.free(b_path);
        const m_path = try std.fs.path.join(allocator, &.{ leds_root, entry.name, "max_brightness" });
        defer allocator.free(m_path);
        const t_path = try std.fs.path.join(allocator, &.{ leds_root, entry.name, "trigger" });
        defer allocator.free(t_path);

        const b_val = readUintFile(io, allocator, b_path) orelse 0;
        const m_val = readUintFile(io, allocator, m_path) orelse 1;
        const active_trigger = blk: {
            if (readFileAllocOpt(io, allocator, t_path)) |t_bytes| {
                defer allocator.free(t_bytes);
                break :blk try extractBracketedTrigger(allocator, t_bytes);
            } else |_| {
                break :blk try allocator.dupe(u8, "none");
            }
        };

        try list.append(allocator, .{
            .name = try allocator.dupe(u8, entry.name),
            .brightness = b_val,
            .max_brightness = m_val,
            .trigger = active_trigger,
        });
    }

    std.mem.sort(model.SysfsLed, list.items, {}, lessThanLed);
    return list.toOwnedSlice(allocator);
}

pub fn scanBatteries(io: Io, allocator: Allocator, power_root: []const u8) ![]model.PowerBattery {
    var list: std.ArrayList(model.PowerBattery) = .empty;
    errdefer {
        for (list.items) |*b| b.deinit(allocator);
        list.deinit(allocator);
    }

    var dir = openDirPath(io, power_root, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound => return list.toOwnedSlice(allocator),
        else => return err,
    };
    defer dir.close(io);

    var it = dir.iterate();
    while (try it.next(io)) |entry| {
        if (entry.kind != .directory and entry.kind != .sym_link) continue;

        const cap_path = try std.fs.path.join(allocator, &.{ power_root, entry.name, "capacity" });
        defer allocator.free(cap_path);
        const st_path = try std.fs.path.join(allocator, &.{ power_root, entry.name, "status" });
        defer allocator.free(st_path);
        const model_path = try std.fs.path.join(allocator, &.{ power_root, entry.name, "model_name" });
        defer allocator.free(model_path);

        const cap_u32 = readUintFile(io, allocator, cap_path);
        const cap: ?u8 = if (cap_u32) |v| @intCast(@min(v, 100)) else null;

        const status = blk: {
            if (readFileAllocOpt(io, allocator, st_path)) |s| {
                defer allocator.free(s);
                break :blk try allocator.dupe(u8, std.mem.trim(u8, s, " \t\r\n"));
            } else |_| break :blk try allocator.dupe(u8, "Unknown");
        };
        errdefer allocator.free(status);

        const model_name = blk: {
            if (readFileAllocOpt(io, allocator, model_path)) |s| {
                defer allocator.free(s);
                break :blk try allocator.dupe(u8, std.mem.trim(u8, s, " \t\r\n"));
            } else |_| break :blk try allocator.dupe(u8, entry.name);
        };

        try list.append(allocator, .{
            .name = try allocator.dupe(u8, entry.name),
            .model_name = model_name,
            .capacity = cap,
            .status = status,
        });
    }

    return list.toOwnedSlice(allocator);
}

fn findHidrawNode(io: Io, allocator: Allocator, dev_sysfs: []const u8, dev_dir: []const u8) !?[]u8 {
    const sub = try std.fs.path.join(allocator, &.{ dev_sysfs, "hidraw" });
    defer allocator.free(sub);

    var dir = openDirPath(io, sub, .{ .iterate = true }) catch return null;
    defer dir.close(io);

    var it = dir.iterate();
    while (try it.next(io)) |entry| {
        if (std.mem.startsWith(u8, entry.name, "hidraw")) {
            return try std.fs.path.join(allocator, &.{ dev_dir, entry.name });
        }
    }
    return null;
}

fn parseHidId(hid_id: []const u8, bus: *u16, vid: *u16, pid: *u16) void {
    // Format: "0003:00000B05:000019AF"
    var it = std.mem.splitScalar(u8, hid_id, ':');
    const b_str = it.next() orelse return;
    const v_str = it.next() orelse return;
    const p_str = it.next() orelse return;
    bus.* = @truncate(std.fmt.parseInt(u32, b_str, 16) catch 0);
    vid.* = @truncate(std.fmt.parseInt(u32, v_str, 16) catch 0);
    pid.* = @truncate(std.fmt.parseInt(u32, p_str, 16) catch 0);
}

fn classifyDevice(
    name: []const u8,
    vid: u16,
    pid: u16,
    desc: model.HidDescriptorSummary,
    is_aura: bool,
) model.DeviceKind {
    _ = vid;
    _ = pid;
    if (is_aura or containsIgnoreCase(name, "aura") or containsIgnoreCase(name, "rgb") or containsIgnoreCase(name, "led controller")) {
        return .rgb_controller;
    }
    if (containsIgnoreCase(name, "audio") or containsIgnoreCase(name, "headset") or containsIgnoreCase(name, "microphone")) {
        return .headset;
    }
    if (desc.has_gamepad or containsIgnoreCase(name, "controller") or containsIgnoreCase(name, "gamepad") or containsIgnoreCase(name, "dualsense") or containsIgnoreCase(name, "xbox")) {
        return .gamepad;
    }
    if (containsIgnoreCase(name, "mouse") or (desc.has_mouse and !desc.has_keyboard)) {
        return .mouse;
    }
    if (containsIgnoreCase(name, "keyboard") or containsIgnoreCase(name, " 60 ") or containsIgnoreCase(name, " he") or desc.has_keyboard) {
        return .keyboard;
    }
    return .hid_other;
}

fn extractBracketedTrigger(allocator: Allocator, text: []const u8) ![]u8 {
    if (std.mem.findScalar(u8, text, '[')) |start| {
        if (std.mem.findScalarPos(u8, text, start + 1, ']')) |end| {
            return allocator.dupe(u8, text[start + 1 .. end]);
        }
    }
    return allocator.dupe(u8, "none");
}

fn readUintFile(io: Io, allocator: Allocator, path: []const u8) ?u32 {
    const bytes = readFileAllocOpt(io, allocator, path) catch return null;
    defer allocator.free(bytes);
    return std.fmt.parseInt(u32, std.mem.trim(u8, bytes, " \t\r\n"), 10) catch null;
}

fn readFileAllocOpt(io: Io, allocator: Allocator, path: []const u8) ![]u8 {
    if (std.fs.path.isAbsolute(path)) {
        var root = try Dir.openDirAbsolute(io, "/", .{});
        defer root.close(io);
        return root.readFileAlloc(io, std.mem.trimStart(u8, path, "/"), allocator, .limited(64 * 1024));
    }
    return Dir.cwd().readFileAlloc(io, path, allocator, .limited(64 * 1024));
}

fn openDirPath(io: Io, path: []const u8, opts: Dir.OpenOptions) !Dir {
    if (std.fs.path.isAbsolute(path)) {
        return Dir.openDirAbsolute(io, path, opts);
    }
    return Dir.cwd().openDir(io, path, opts);
}

fn containsIgnoreCase(haystack: []const u8, needle: []const u8) bool {
    if (needle.len == 0) return true;
    if (needle.len > haystack.len) return false;
    var i: usize = 0;
    while (i + needle.len <= haystack.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(haystack[i .. i + needle.len], needle)) return true;
    }
    return false;
}

fn lessThanPeripheral(_: void, a: model.Peripheral, b: model.Peripheral) bool {
    return std.mem.lessThan(u8, a.id, b.id);
}

fn lessThanLed(_: void, a: model.SysfsLed, b: model.SysfsLed) bool {
    return std.mem.lessThan(u8, a.name, b.name);
}

test "scanAll parses mock sysfs HID, LED, and power_supply tree" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    try tmp.dir.createDirPath(io, "hid/0003:0B05:19AF.0001/hidraw/hidraw3");
    try tmp.dir.writeFile(io, .{
        .sub_path = "hid/0003:0B05:19AF.0001/uevent",
        .data = "DRIVER=hid-generic\nHID_ID=0003:00000B05:000019AF\nHID_NAME=AsusTek Computer Inc. AURA LED Controller\n",
    });
    try tmp.dir.createDirPath(io, "leds/input0::capslock");
    try tmp.dir.writeFile(io, .{ .sub_path = "leds/input0::capslock/brightness", .data = "0\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "leds/input0::capslock/max_brightness", .data = "1\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "leds/input0::capslock/trigger", .data = "none [kbd-capslock] timer\n" });

    try tmp.dir.createDirPath(io, "power/hidpp_battery_0");
    try tmp.dir.writeFile(io, .{ .sub_path = "power/hidpp_battery_0/capacity", .data = "85\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "power/hidpp_battery_0/status", .data = "Discharging\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "power/hidpp_battery_0/model_name", .data = "Wireless Mouse\n" });

    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const base_len = try tmp.dir.realPath(io, &buf);
    const base = buf[0..base_len];

    const hid_root = try std.fs.path.join(gpa, &.{ base, "hid" });
    defer gpa.free(hid_root);
    const led_root = try std.fs.path.join(gpa, &.{ base, "leds" });
    defer gpa.free(led_root);
    const pwr_root = try std.fs.path.join(gpa, &.{ base, "power" });
    defer gpa.free(pwr_root);

    var scan = try scanAll(io, gpa, .{
        .hid_devices = hid_root,
        .leds = led_root,
        .power_supply = pwr_root,
        .dev_dir = "/dev",
    });
    defer scan.deinit(gpa);

    try std.testing.expectEqual(@as(usize, 1), scan.peripherals.len);
    try std.testing.expectEqual(model.DeviceKind.rgb_controller, scan.peripherals[0].kind);
    try std.testing.expect(scan.peripherals[0].supports_rgb);
    try std.testing.expectEqualStrings("/dev/hidraw3", scan.peripherals[0].hidraw_path.?);

    try std.testing.expectEqual(@as(usize, 1), scan.leds.len);
    try std.testing.expectEqualStrings("kbd-capslock", scan.leds[0].trigger);

    try std.testing.expectEqual(@as(usize, 1), scan.batteries.len);
    try std.testing.expectEqual(@as(?u8, 85), scan.batteries[0].capacity);
}
