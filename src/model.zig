const std = @import("std");
const Allocator = std.mem.Allocator;

pub const BusType = enum {
    usb,
    bluetooth,
    i2c,
    other,

    pub fn fromBusId(bus_id: u16) BusType {
        return switch (bus_id) {
            0x0003 => .usb,
            0x0005 => .bluetooth,
            0x0018 => .i2c,
            else => .other,
        };
    }

    pub fn label(self: BusType) []const u8 {
        return switch (self) {
            .usb => "USB",
            .bluetooth => "BT",
            .i2c => "I2C",
            .other => "HID",
        };
    }
};

pub const DeviceKind = enum {
    keyboard,
    mouse,
    headset,
    rgb_controller,
    gamepad,
    hid_other,

    pub fn label(self: DeviceKind) []const u8 {
        return switch (self) {
            .keyboard => "Keyboard",
            .mouse => "Mouse",
            .headset => "Audio/Headset",
            .rgb_controller => "RGB Controller",
            .gamepad => "Gamepad",
            .hid_other => "HID Device",
        };
    }
};

pub const RgbMode = enum {
    static,
    breathing,
    rainbow,
    off,

    pub fn fromString(s: []const u8) ?RgbMode {
        if (std.ascii.eqlIgnoreCase(s, "static")) return .static;
        if (std.ascii.eqlIgnoreCase(s, "breathing")) return .breathing;
        if (std.ascii.eqlIgnoreCase(s, "rainbow")) return .rainbow;
        if (std.ascii.eqlIgnoreCase(s, "off")) return .off;
        return null;
    }

    pub fn label(self: RgbMode) []const u8 {
        return switch (self) {
            .static => "static",
            .breathing => "breathing",
            .rainbow => "rainbow",
            .off => "off",
        };
    }
};

pub const RgbColor = struct {
    r: u8,
    g: u8,
    b: u8,

    pub fn parseHex(hex: []const u8) !RgbColor {
        const clean = if (hex.len > 0 and hex[0] == '#') hex[1..] else hex;
        if (clean.len != 6) return error.InvalidHexColor;
        return .{
            .r = try std.fmt.parseInt(u8, clean[0..2], 16),
            .g = try std.fmt.parseInt(u8, clean[2..4], 16),
            .b = try std.fmt.parseInt(u8, clean[4..6], 16),
        };
    }
};

pub const HidReportInfo = struct {
    report_id: u8,
    usage_page: u16,
    usage: u16,
    input_bits: u32 = 0,
    output_bits: u32 = 0,
    feature_bits: u32 = 0,
};

pub const HidDescriptorSummary = struct {
    raw_len: usize = 0,
    has_keyboard: bool = false,
    has_mouse: bool = false,
    has_gamepad: bool = false,
    has_consumer_control: bool = false,
    has_vendor_page: bool = false,
    vendor_usage_page: ?u16 = null,
    reports: []HidReportInfo = &.{},

    pub fn deinit(self: *HidDescriptorSummary, allocator: Allocator) void {
        if (self.reports.len > 0) allocator.free(self.reports);
        self.* = .{};
    }
};

pub const Peripheral = struct {
    /// Sysfs HID id, e.g. "0003:0B05:19AF.0007"
    id: []u8,
    name: []u8,
    vendor_id: u16,
    product_id: u16,
    bus: BusType,
    kind: DeviceKind,
    sysfs_path: []u8,
    hidraw_path: ?[]u8,
    hidraw_accessible: bool,
    kernel_driver: []u8,
    rig_driver: []const u8,
    supports_rgb: bool,
    descriptor: HidDescriptorSummary,

    pub fn deinit(self: *Peripheral, allocator: Allocator) void {
        allocator.free(self.id);
        allocator.free(self.name);
        allocator.free(self.sysfs_path);
        if (self.hidraw_path) |p| allocator.free(p);
        allocator.free(self.kernel_driver);
        self.descriptor.deinit(allocator);
        self.* = undefined;
    }

    pub fn vidPidAlloc(self: Peripheral, allocator: Allocator) ![]u8 {
        return std.fmt.allocPrint(allocator, "{x:0>4}:{x:0>4}", .{ self.vendor_id, self.product_id });
    }
};

pub const SysfsLed = struct {
    name: []u8,
    brightness: u32,
    max_brightness: u32,
    trigger: []u8,

    pub fn deinit(self: *SysfsLed, allocator: Allocator) void {
        allocator.free(self.name);
        allocator.free(self.trigger);
        self.* = undefined;
    }
};

pub const PowerBattery = struct {
    name: []u8,
    model_name: []u8,
    capacity: ?u8,
    status: []u8,

    pub fn deinit(self: *PowerBattery, allocator: Allocator) void {
        allocator.free(self.name);
        allocator.free(self.model_name);
        allocator.free(self.status);
        self.* = undefined;
    }
};

pub const ProfileRgbRule = struct {
    vendor_id: u16,
    product_id: u16,
    mode: RgbMode,
    color_hex: []const u8,
};

pub const ProfileLedRule = struct {
    name: []const u8,
    brightness: u32,
};

pub const PeripheralProfile = struct {
    name: []const u8,
    rgb: []const ProfileRgbRule = &.{},
    leds: []const ProfileLedRule = &.{},
};

test "RgbColor parses hex strings" {
    const c = try RgbColor.parseHex("#38bdf8");
    try std.testing.expectEqual(@as(u8, 0x38), c.r);
    try std.testing.expectEqual(@as(u8, 0xbd), c.g);
    try std.testing.expectEqual(@as(u8, 0xf8), c.b);

    const c2 = try RgbColor.parseHex("FF00AA");
    try std.testing.expectEqual(@as(u8, 0xFF), c2.r);
    try std.testing.expectEqual(@as(u8, 0x00), c2.g);
    try std.testing.expectEqual(@as(u8, 0xAA), c2.b);
}
