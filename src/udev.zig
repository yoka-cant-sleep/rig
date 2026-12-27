const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const model = @import("model.zig");

const VidPid = struct {
    vid: u16,
    pid: u16,
    name: []const u8,
};

/// Generates deduplicated TAG+="uaccess" udev rules for connected HID peripherals.
pub fn writeUdevRules(
    allocator: Allocator,
    writer: *Io.Writer,
    peripherals: []const model.Peripheral,
    nixos_format: bool,
) !void {
    var unique: std.ArrayList(VidPid) = .empty;
    defer unique.deinit(allocator);

    for (peripherals) |p| {
        if (p.vendor_id == 0 and p.product_id == 0) continue;
        var seen = false;
        for (unique.items) |u| {
            if (u.vid == p.vendor_id and u.pid == p.product_id) {
                seen = true;
                break;
            }
        }
        if (!seen) {
            try unique.append(allocator, .{
                .vid = p.vendor_id,
                .pid = p.product_id,
                .name = p.name,
            });
        }
    }

    if (nixos_format) {
        try writer.writeAll("# Add to your NixOS configuration (e.g. configuration.nix):\n");
        try writer.writeAll("services.udev.extraRules = ''\n");
    } else {
        try writer.writeAll("# Save to /etc/udev/rules.d/70-rig-peripherals.rules and run:\n");
        try writer.writeAll("#   sudo udevadm control --reload-rules && sudo udevadm trigger\n");
    }

    for (unique.items) |item| {
        const indent = if (nixos_format) "  " else "";
        try writer.print("{s}# {s}\n", .{ indent, item.name });
        try writer.print(
            "{s}KERNEL==\"hidraw*\", SUBSYSTEM==\"hidraw\", ATTRS{{idVendor}}==\"{x:0>4}\", ATTRS{{idProduct}}==\"{x:0>4}\", TAG+=\"uaccess\"\n",
            .{ indent, item.vid, item.pid },
        );
    }

    if (nixos_format) {
        try writer.writeAll("'';\n");
    }
}

test "udev generator deduplicates multi-interface HID devices and formats NixOS snippet" {
    const gpa = std.testing.allocator;

    const fake = [_]model.Peripheral{
        .{
            .id = @constCast("0003:2E3C:C365.0001"),
            .name = @constCast("WIN 60 HE"),
            .vendor_id = 0x2E3C,
            .product_id = 0xC365,
            .bus = .usb,
            .kind = .keyboard,
            .sysfs_path = @constCast("/sys/bus/hid/devices/1"),
            .hidraw_path = null,
            .hidraw_accessible = false,
            .kernel_driver = @constCast("hid-generic"),
            .rig_driver = "generic-hidraw",
            .supports_rgb = false,
            .descriptor = .{},
        },
        .{
            .id = @constCast("0003:2E3C:C365.0002"),
            .name = @constCast("WIN 60 HE"),
            .vendor_id = 0x2E3C,
            .product_id = 0xC365,
            .bus = .usb,
            .kind = .keyboard,
            .sysfs_path = @constCast("/sys/bus/hid/devices/2"),
            .hidraw_path = null,
            .hidraw_accessible = false,
            .kernel_driver = @constCast("hid-generic"),
            .rig_driver = "generic-hidraw",
            .supports_rgb = false,
            .descriptor = .{},
        },
    };

    var out: Io.Writer.Allocating = .init(gpa);
    defer out.deinit();

    try writeUdevRules(gpa, &out.writer, &fake, true);
    const text = out.written();
    try std.testing.expect(std.mem.find(u8, text, "services.udev.extraRules") != null);
    try std.testing.expect(std.mem.find(u8, text, "ATTRS{idVendor}==\"2e3c\", ATTRS{idProduct}==\"c365\", TAG+=\"uaccess\"") != null);
    // Ensure deduplicated (only 1 occurrence of 2e3c)
    const first = std.mem.find(u8, text, "2e3c").?;
    try std.testing.expect(std.mem.findPos(u8, text, first + 4, "2e3c") == null);
}
