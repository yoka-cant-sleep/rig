const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const sysfs = @import("sysfs.zig");
const hotplug = @import("hotplug.zig");
const input = @import("input.zig");
const custom_drv = @import("drivers/custom.zig");

pub const DoctorReport = struct {
    hid_devices_total: usize,
    hidraw_rw_count: usize,
    hidraw_locked_count: usize,
    sysfs_leds_count: usize,
    batteries_count: usize,
    input_devices_total: usize,
    input_readable_count: usize,
    netlink_hotplug_ok: bool,
    custom_drivers_loaded: usize,
    user_drivers_dir: []u8,

    pub fn deinit(self: *DoctorReport, allocator: Allocator) void {
        allocator.free(self.user_drivers_dir);
        self.* = undefined;
    }
};

pub fn runDiagnostics(
    io: Io,
    allocator: Allocator,
    environ: *const std.process.Environ.Map,
    custom_reg: *const custom_drv.CustomDriverRegistry,
) !DoctorReport {
    var scan = try sysfs.scanAllWithCustomDrivers(io, allocator, .{}, custom_reg);
    defer scan.deinit(allocator);

    var rw_count: usize = 0;
    var locked_count: usize = 0;
    for (scan.peripherals) |p| {
        if (p.hidraw_path != null) {
            if (p.hidraw_accessible) rw_count += 1 else locked_count += 1;
        }
    }

    const inputs = try input.listInputDevices(io, allocator);
    defer {
        for (inputs) |*d| d.deinit(allocator);
        allocator.free(inputs);
    }
    var in_read: usize = 0;
    for (inputs) |d| {
        if (d.readable) in_read += 1;
    }

    var netlink_ok = false;
    if (hotplug.HotplugWatcher.open()) |w| {
        var mutable_w = w;
        mutable_w.close();
        netlink_ok = true;
    } else |_| {}

    const drivers_dir = try custom_drv.resolveUserDriversDir(allocator, environ);

    return .{
        .hid_devices_total = scan.peripherals.len,
        .hidraw_rw_count = rw_count,
        .hidraw_locked_count = locked_count,
        .sysfs_leds_count = scan.leds.len,
        .batteries_count = scan.batteries.len,
        .input_devices_total = inputs.len,
        .input_readable_count = in_read,
        .netlink_hotplug_ok = netlink_ok,
        .custom_drivers_loaded = custom_reg.specs.items.len,
        .user_drivers_dir = drivers_dir,
    };
}
