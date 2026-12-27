const std = @import("std");
const posix = std.posix;
const linux = std.os.linux;

pub const HidrawDevice = struct {
    fd: posix.fd_t,

    pub fn open(path: []const u8) !HidrawDevice {
        var zbuf: [std.fs.max_path_bytes]u8 = undefined;
        if (path.len >= zbuf.len) return error.NameTooLong;
        @memcpy(zbuf[0..path.len], path);
        zbuf[path.len] = 0;

        const rc = linux.open(
            @ptrCast(&zbuf),
            .{ .ACCMODE = .RDWR, .NONBLOCK = true, .CLOEXEC = true },
            0,
        );
        const signed: isize = @bitCast(rc);
        if (signed < 0) {
            return switch (@as(linux.E, @enumFromInt(-signed))) {
                .ACCES, .PERM => error.AccessDenied,
                .NOENT => error.FileNotFound,
                .BUSY => error.DeviceBusy,
                else => error.OpenFailed,
            };
        }
        return .{ .fd = @intCast(signed) };
    }

    pub fn close(self: *HidrawDevice) void {
        _ = linux.close(self.fd);
        self.fd = -1;
    }

    pub fn writeReport(self: HidrawDevice, report: []const u8) !usize {
        const rc = linux.write(self.fd, report.ptr, report.len);
        const signed: isize = @bitCast(rc);
        if (signed < 0) {
            return switch (@as(linux.E, @enumFromInt(-signed))) {
                .ACCES, .PERM => error.AccessDenied,
                .NODEV => error.DeviceDisconnected,
                .IO => error.InputOutput,
                else => error.WriteFailed,
            };
        }
        return @intCast(signed);
    }

    /// Reads one HID input report with timeout in milliseconds. Returns null on timeout.
    pub fn readReport(self: HidrawDevice, buf: []u8, timeout_ms: i32) !?[]u8 {
        var fds = [_]posix.pollfd{
            .{ .fd = self.fd, .events = posix.POLL.IN, .revents = 0 },
        };
        const ready = try posix.poll(&fds, timeout_ms);
        if (ready == 0) return null;

        const rc = linux.read(self.fd, buf.ptr, buf.len);
        const signed: isize = @bitCast(rc);
        if (signed < 0) {
            return switch (@as(linux.E, @enumFromInt(-signed))) {
                .AGAIN => null,
                .NODEV => error.DeviceDisconnected,
                else => error.ReadFailed,
            };
        }
        return buf[0..@intCast(signed)];
    }
};

pub fn isAccessibleRw(path: []const u8) bool {
    var zbuf: [std.fs.max_path_bytes]u8 = undefined;
    if (path.len >= zbuf.len) return false;
    @memcpy(zbuf[0..path.len], path);
    zbuf[path.len] = 0;

    // R_OK (4) | W_OK (2) = 6
    const rc = linux.access(@ptrCast(&zbuf), 6);
    const signed: isize = @bitCast(rc);
    return signed == 0;
}
