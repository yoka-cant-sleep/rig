const std = @import("std");
const posix = std.posix;
const linux = std.os.linux;

/// Non-blocking Linux NETLINK_KOBJECT_UEVENT socket for instant peripheral hotplug detection.
pub const HotplugWatcher = struct {
    fd: posix.fd_t,

    pub fn open() !HotplugWatcher {
        const rc = linux.socket(
            linux.AF.NETLINK,
            linux.SOCK.RAW | linux.SOCK.NONBLOCK | linux.SOCK.CLOEXEC,
            linux.NETLINK.KOBJECT_UEVENT,
        );
        const signed: isize = @bitCast(rc);
        if (signed < 0) return error.NetlinkOpenFailed;
        const fd: posix.fd_t = @intCast(signed);
        errdefer _ = linux.close(fd);

        var addr: linux.sockaddr.nl = .{
            .family = linux.AF.NETLINK,
            .pid = 0, // kernel assigns unique port ID
            .groups = 1, // kernel uevent multicast group
        };

        const bind_rc = linux.bind(fd, @ptrCast(&addr), @sizeOf(linux.sockaddr.nl));
        const bind_signed: isize = @bitCast(bind_rc);
        if (bind_signed < 0) return error.NetlinkBindFailed;

        return .{ .fd = fd };
    }

    pub fn close(self: *HotplugWatcher) void {
        if (self.fd >= 0) {
            _ = linux.close(self.fd);
            self.fd = -1;
        }
    }

    /// Drains pending uevent messages and returns true if any HID / USB / power / LED event occurred.
    pub fn drainRelevantEvents(self: HotplugWatcher) bool {
        var relevant = false;
        var buf: [4096]u8 = undefined;
        while (true) {
            const rc = linux.read(self.fd, &buf, buf.len);
            const signed: isize = @bitCast(rc);
            if (signed <= 0) break;

            const msg = buf[0..@intCast(signed)];
            if (std.mem.find(u8, msg, "SUBSYSTEM=hid") != null or
                std.mem.find(u8, msg, "SUBSYSTEM=hidraw") != null or
                std.mem.find(u8, msg, "SUBSYSTEM=usb") != null or
                std.mem.find(u8, msg, "SUBSYSTEM=power_supply") != null or
                std.mem.find(u8, msg, "SUBSYSTEM=leds") != null)
            {
                relevant = true;
            }
        }
        return relevant;
    }
};
