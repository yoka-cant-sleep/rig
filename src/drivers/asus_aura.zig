const std = @import("std");
const model = @import("../model.zig");
const hidraw = @import("hidraw.zig");

pub const asus_vendor_id: u16 = 0x0B05;

/// Known ASUS AURA USB Gen2 RGB controller product IDs.
pub const supported_pids = [_]u16{
    0x18F3, // Aura Motherboard Gen2
    0x1939, // Aura Motherboard Gen2
    0x19AF, // ASUS AURA LED Controller (Gen2)
    0x1A52, // Aura Addressable Controller
    0x1B11, // Aura Controller
};

pub fn matches(vendor_id: u16, product_id: u16) bool {
    if (vendor_id != asus_vendor_id) return false;
    for (supported_pids) |pid| {
        if (pid == product_id) return true;
    }
    return false;
}

/// Builds a 65-byte ASUS Aura USB Gen2 firmware version query packet.
pub fn buildFirmwareQueryPacket() [65]u8 {
    var pkt: [65]u8 = @splat(0);
    pkt[0] = 0xEC; // Report ID
    pkt[1] = 0x82; // Request firmware string
    return pkt;
}

/// Builds a 65-byte ASUS Aura USB Gen2 effect-mode packet (applies across all onboard channels).
/// Mode bytes: 0x00=Off, 0x01=Static, 0x02=Breathing, 0x06=Rainbow.
pub fn buildEffectModePacket(channel: u8, mode: model.RgbMode) [65]u8 {
    var pkt: [65]u8 = @splat(0);
    pkt[0] = 0xEC; // Report ID
    pkt[1] = 0x3B; // Effect mode command
    pkt[2] = channel;
    pkt[3] = 0x00;
    pkt[4] = switch (mode) {
        .off => 0x00,
        .static => 0x01,
        .breathing => 0x02,
        .rainbow => 0x06,
    };
    return pkt;
}

/// Builds a 65-byte ASUS Aura USB Gen2 effect-color packet setting 15 LED slots on `channel`.
pub fn buildEffectColorPacket(channel: u8, color: model.RgbColor) [65]u8 {
    var pkt: [65]u8 = @splat(0);
    pkt[0] = 0xEC; // Report ID
    pkt[1] = 0x36; // Set effect colors
    pkt[2] = channel;
    pkt[3] = 0x00;
    pkt[4] = 0xFF; // Channel LED mask low
    pkt[5] = 0xFF; // Channel LED mask high

    // Fill 15 RGB triplets starting at offset 6 (bytes 6..50)
    var slot: usize = 0;
    while (slot < 15) : (slot += 1) {
        const off = 6 + slot * 3;
        pkt[off] = color.r;
        pkt[off + 1] = color.g;
        pkt[off + 2] = color.b;
    }
    return pkt;
}

/// Builds a 65-byte commit/save packet so Aura applies the buffered effect cleanly.
pub fn buildCommitPacket() [65]u8 {
    var pkt: [65]u8 = @splat(0);
    pkt[0] = 0xEC;
    pkt[1] = 0x3F;
    pkt[2] = 0x55;
    return pkt;
}

/// Applies RGB mode & color directly to an ASUS Aura USB Gen2 hidraw device.
pub fn applyRgb(hidraw_path: []const u8, mode: model.RgbMode, color: model.RgbColor) !void {
    var dev = try hidraw.HidrawDevice.open(hidraw_path);
    defer dev.close();

    // Channel 0x00 controls main onboard RGB + synced headers
    const mode_pkt = buildEffectModePacket(0x00, mode);
    _ = try dev.writeReport(&mode_pkt);

    if (mode != .off and mode != .rainbow) {
        const color_pkt = buildEffectColorPacket(0x00, color);
        _ = try dev.writeReport(&color_pkt);
    }

    const commit_pkt = buildCommitPacket();
    _ = try dev.writeReport(&commit_pkt);
}

test "asus aura packet builders produce valid 65-byte reports" {
    try std.testing.expect(matches(0x0B05, 0x19AF));
    try std.testing.expect(!matches(0x046D, 0x19AF));

    const q = buildFirmwareQueryPacket();
    try std.testing.expectEqual(@as(u8, 0xEC), q[0]);
    try std.testing.expectEqual(@as(u8, 0x82), q[1]);

    const m = buildEffectModePacket(0x00, .static);
    try std.testing.expectEqual(@as(u8, 0xEC), m[0]);
    try std.testing.expectEqual(@as(u8, 0x3B), m[1]);
    try std.testing.expectEqual(@as(u8, 0x01), m[4]);

    const c = buildEffectColorPacket(0x00, .{ .r = 0x12, .g = 0x34, .b = 0x56 });
    try std.testing.expectEqual(@as(u8, 0xEC), c[0]);
    try std.testing.expectEqual(@as(u8, 0x36), c[1]);
    try std.testing.expectEqual(@as(u8, 0x12), c[6]);
    try std.testing.expectEqual(@as(u8, 0x34), c[7]);
    try std.testing.expectEqual(@as(u8, 0x56), c[8]);
}
