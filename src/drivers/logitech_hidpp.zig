const std = @import("std");
const model = @import("../model.zig");

pub const logitech_vendor_id: u16 = 0x046D;

/// Known Logitech G LIGHTSYNC / HID++ 2.0 gaming mouse & keyboard product IDs.
pub const supported_pids = [_]u16{
    0xC08B, // G502 HERO
    0xC088, // G Pro Wireless (wired)
    0xC092, // G203 LIGHTSYNC
    0xC093, // G502 HERO K/DA
    0xC094, // G Pro X Superlight (wired)
    0xC33F, // G815 RGB Mechanical
    0xC342, // G512 RGB
    0xC539, // LIGHTSPEED Receiver
    0xC547, // LIGHTSPEED Superlight Receiver
};

pub fn matches(vendor_id: u16, product_id: u16) bool {
    if (vendor_id != logitech_vendor_id) return false;
    for (supported_pids) |pid| {
        if (pid == product_id) return true;
    }
    return false;
}

/// Builds a 20-byte HID++ 2.0 Long Report ping request (`0x11 <dev_idx> 0x00 0x1A ...`).
pub fn buildPingPacket(device_index: u8, ping_byte: u8) [20]u8 {
    var pkt: [20]u8 = @splat(0);
    pkt[0] = 0x11; // HID++ 2.0 Long Report ID
    pkt[1] = device_index; // 0xFF for direct USB wired, 0x01..0x06 for wireless receiver slot
    pkt[2] = 0x00; // Root feature index (IRoot)
    pkt[3] = 0x1A; // Function 1 (GetProtocolVersion / Ping) | SW ID 0xA
    pkt[6] = ping_byte;
    return pkt;
}

/// Builds a 20-byte HID++ 2.0 RGB LED Effect packet (Feature `0x8070` / `0x8071` RGB Effects).
pub fn buildRgbZonePacket(device_index: u8, feature_index: u8, zone: u8, mode: model.RgbMode, color: model.RgbColor) [20]u8 {
    var pkt: [20]u8 = @splat(0);
    pkt[0] = 0x11; // HID++ 2.0 Long Report
    pkt[1] = device_index;
    pkt[2] = feature_index;
    pkt[3] = 0x3A; // SetLedEffect (func 3 | sw_id 0xA)
    pkt[4] = zone;
    pkt[5] = switch (mode) {
        .off => 0x00,
        .static => 0x01,
        .rainbow => 0x02,
        .breathing => 0x03,
    };
    pkt[6] = color.r;
    pkt[7] = color.g;
    pkt[8] = color.b;
    pkt[9] = 0x00; // Speed / period high
    pkt[10] = 0x64; // Brightness 100%
    return pkt;
}

test "logitech hid++ 2.0 packet builders produce valid 20-byte frames" {
    try std.testing.expect(matches(0x046D, 0xC08B));
    try std.testing.expect(!matches(0x0B05, 0xC08B));

    const ping = buildPingPacket(0xFF, 0x5A);
    try std.testing.expectEqual(@as(u8, 0x11), ping[0]);
    try std.testing.expectEqual(@as(u8, 0xFF), ping[1]);
    try std.testing.expectEqual(@as(u8, 0x5A), ping[6]);

    const rgb = buildRgbZonePacket(0xFF, 0x0B, 0x00, .static, .{ .r = 0x38, .g = 0xBD, .b = 0xF8 });
    try std.testing.expectEqual(@as(u8, 0x01), rgb[5]);
    try std.testing.expectEqual(@as(u8, 0x38), rgb[6]);
    try std.testing.expectEqual(@as(u8, 0xBD), rgb[7]);
    try std.testing.expectEqual(@as(u8, 0xF8), rgb[8]);
}
