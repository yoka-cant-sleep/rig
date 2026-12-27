pub const model = @import("model.zig");
pub const hid_desc = @import("hid_desc.zig");
pub const sysfs = @import("sysfs.zig");
pub const hotplug = @import("hotplug.zig");
pub const udev = @import("udev.zig");
pub const profiles = @import("profiles.zig");
pub const hidraw = @import("drivers/hidraw.zig");
pub const asus_aura = @import("drivers/asus_aura.zig");
pub const custom_drv = @import("drivers/custom.zig");
pub const sysfs_led = @import("drivers/sysfs_led.zig");
pub const tui = @import("tui/app.zig");
pub const cli = @import("cli.zig");

test {
    @import("std").testing.refAllDecls(@This());
}
