const std = @import("std");

pub const VendorEntry = struct {
    vid: u16,
    name: []const u8,
};

pub const known_vendors = [_]VendorEntry{
    .{ .vid = 0x001F, .name = "Generic / AB13X Audio" },
    .{ .vid = 0x03F0, .name = "HP / HyperX" },
    .{ .vid = 0x045E, .name = "Microsoft (Xbox)" },
    .{ .vid = 0x046D, .name = "Logitech" },
    .{ .vid = 0x04B4, .name = "Cypress / Glorious" },
    .{ .vid = 0x04D9, .name = "Holtek / Ducky / Keychron" },
    .{ .vid = 0x04F2, .name = "Chicony" },
    .{ .vid = 0x054C, .name = "Sony Interactive (PlayStation)" },
    .{ .vid = 0x057E, .name = "Nintendo" },
    .{ .vid = 0x05AC, .name = "Apple" },
    .{ .vid = 0x0951, .name = "Kingston / HyperX" },
    .{ .vid = 0x09DA, .name = "A4Tech / Bloody" },
    .{ .vid = 0x0B05, .name = "ASUS / ROG" },
    .{ .vid = 0x0C45, .name = "Microdia / Redragon" },
    .{ .vid = 0x0D8C, .name = "C-Media Audio" },
    .{ .vid = 0x0E6F, .name = "PDP Gaming" },
    .{ .vid = 0x0F0D, .name = "HORI" },
    .{ .vid = 0x1038, .name = "SteelSeries" },
    .{ .vid = 0x1050, .name = "Yubico" },
    .{ .vid = 0x1235, .name = "Focusrite" },
    .{ .vid = 0x145F, .name = "Trust" },
    .{ .vid = 0x1462, .name = "MSI" },
    .{ .vid = 0x1532, .name = "Razer" },
    .{ .vid = 0x17EF, .name = "Lenovo" },
    .{ .vid = 0x18F8, .name = "Maxxter / Gaming Mouse" },
    .{ .vid = 0x1B1C, .name = "Corsair" },
    .{ .vid = 0x1D50, .name = "OpenMoko / Open Hardware" },
    .{ .vid = 0x1E7D, .name = "ROCCAT / Turtle Beach" },
    .{ .vid = 0x20D6, .name = "PowerA" },
    .{ .vid = 0x248A, .name = "Maxxter" },
    .{ .vid = 0x2516, .name = "Cooler Master" },
    .{ .vid = 0x258A, .name = "Sino Wealth / Glorious" },
    .{ .vid = 0x260D, .name = "Dareu" },
    .{ .vid = 0x28DE, .name = "Valve (Steam Controller / Deck)" },
    .{ .vid = 0x2DC8, .name = "8BitDo" },
    .{ .vid = 0x2E3C, .name = "Aula / Hall-Effect OEM" },
    .{ .vid = 0x30FA, .name = "Instant Microelectronics" },
    .{ .vid = 0x3151, .name = "ROYUAN / Akko / MonsGeek" },
    .{ .vid = 0x31E3, .name = "Wooting" },
    .{ .vid = 0x320F, .name = "Evision / Redragon" },
    .{ .vid = 0x3434, .name = "Keychron" },
    .{ .vid = 0x3554, .name = "Compx / Wireless Gaming" },
    .{ .vid = 0x361D, .name = "Finalmouse" },
    .{ .vid = 0x373B, .name = "Pulsar / Lamzu" },
    .{ .vid = 0xFEED, .name = "QMK / VIA Custom Keyboard" },
};

pub fn lookup(vid: u16) []const u8 {
    for (known_vendors) |v| {
        if (v.vid == vid) return v.name;
    }
    return "Unknown Vendor";
}

test "vendor lookup resolves popular peripheral brands" {
    try std.testing.expectEqualStrings("ASUS / ROG", lookup(0x0B05));
    try std.testing.expectEqualStrings("Logitech", lookup(0x046D));
    try std.testing.expectEqualStrings("Wooting", lookup(0x31E3));
    try std.testing.expectEqualStrings("Instant Microelectronics", lookup(0x30FA));
    try std.testing.expectEqualStrings("Unknown Vendor", lookup(0x0000));
}
