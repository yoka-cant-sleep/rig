const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Dir = std.Io.Dir;
const posix = std.posix;
const linux = std.os.linux;

pub const InputDevice = struct {
    event_name: []u8, // e.g. "event3"
    dev_path: []u8, // e.g. "/dev/input/event3"
    name: []u8,
    readable: bool,

    pub fn deinit(self: *InputDevice, allocator: Allocator) void {
        allocator.free(self.event_name);
        allocator.free(self.dev_path);
        allocator.free(self.name);
        self.* = undefined;
    }
};

pub const PollRateStats = struct {
    samples: usize,
    avg_hz: u32,
    peak_hz: u32,
    min_interval_us: u64,
    avg_interval_us: u64,
};

/// Linux x86_64 `struct input_event` (24 bytes).
const LinuxInputEvent = extern struct {
    tv_sec: i64,
    tv_usec: i64,
    type: u16,
    code: u16,
    value: i32,
};

const EV_SYN: u16 = 0x00;
const SYN_REPORT: u16 = 0x00;

/// Scans `/sys/class/input/event*` to list Linux evdev input devices and whether the current user can read them.
pub fn listInputDevices(io: Io, allocator: Allocator) ![]InputDevice {
    var out: std.ArrayList(InputDevice) = .empty;
    errdefer {
        for (out.items) |*d| d.deinit(allocator);
        out.deinit(allocator);
    }

    var dir = Dir.openDirAbsolute(io, "/sys/class/input", .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound => return out.toOwnedSlice(allocator),
        else => return err,
    };
    defer dir.close(io);

    var it = dir.iterate();
    while (try it.next(io)) |entry| {
        if (!std.mem.startsWith(u8, entry.name, "event")) continue;

        const name_path = try std.fmt.allocPrint(allocator, "/sys/class/input/{s}/device/name", .{entry.name});
        defer allocator.free(name_path);

        const dev_name = blk: {
            if (readSysfsSmall(io, allocator, name_path)) |bytes| {
                defer allocator.free(bytes);
                break :blk try allocator.dupe(u8, std.mem.trim(u8, bytes, " \t\r\n"));
            } else |_| break :blk try allocator.dupe(u8, entry.name);
        };
        errdefer allocator.free(dev_name);

        const dev_path = try std.fmt.allocPrint(allocator, "/dev/input/{s}", .{entry.name});
        errdefer allocator.free(dev_path);

        try out.append(allocator, .{
            .event_name = try allocator.dupe(u8, entry.name),
            .dev_path = dev_path,
            .name = dev_name,
            .readable = isReadable(dev_path),
        });
    }

    std.mem.sort(InputDevice, out.items, {}, lessThanInput);
    return out.toOwnedSlice(allocator);
}

/// Measures real kernel-timestamped polling rate (Hz) on `/dev/input/eventN` over `duration_secs` seconds.
/// Move your mouse in circles or tap keys while measuring!
pub fn measurePollRate(allocator: Allocator, dev_path: []const u8, duration_secs: u32) !PollRateStats {
    var zbuf: [std.fs.max_path_bytes]u8 = undefined;
    if (dev_path.len >= zbuf.len) return error.NameTooLong;
    @memcpy(zbuf[0..dev_path.len], dev_path);
    zbuf[dev_path.len] = 0;

    const rc = linux.open(@ptrCast(&zbuf), .{ .ACCMODE = .RDONLY, .NONBLOCK = true, .CLOEXEC = true }, 0);
    const signed: isize = @bitCast(rc);
    if (signed < 0) {
        return switch (@as(linux.E, @enumFromInt(-signed))) {
            .ACCES, .PERM => error.AccessDenied,
            .NOENT => error.FileNotFound,
            else => error.OpenFailed,
        };
    }
    const fd: posix.fd_t = @intCast(signed);
    defer _ = linux.close(fd);

    var timestamps_us: std.ArrayList(u64) = .empty;
    defer timestamps_us.deinit(allocator);

    const total_ms: i64 = @as(i64, @max(duration_secs, 1)) * 1000;
    var elapsed_ms: i64 = 0;
    const step_ms: i32 = 50;

    var ev_buf: [64]LinuxInputEvent = undefined;
    while (elapsed_ms < total_ms) {
        var fds = [_]posix.pollfd{
            .{ .fd = fd, .events = posix.POLL.IN, .revents = 0 },
        };
        const ready = try posix.poll(&fds, step_ms);
        elapsed_ms += step_ms;
        if (ready == 0) continue;

        while (true) {
            const rrc = linux.read(fd, @ptrCast(&ev_buf), @sizeOf(@TypeOf(ev_buf)));
            const rs: isize = @bitCast(rrc);
            if (rs <= 0) break;
            const count: usize = @intCast(@divTrunc(rs, @sizeOf(LinuxInputEvent)));
            for (ev_buf[0..count]) |ev| {
                if (ev.type == EV_SYN and ev.code == SYN_REPORT) {
                    const ts_us: u64 = @intCast(@max(ev.tv_sec, 0) * 1_000_000 + @max(ev.tv_usec, 0));
                    try timestamps_us.append(allocator, ts_us);
                }
            }
        }
    }

    return computePollStats(timestamps_us.items);
}

/// Pure function computing Avg Hz, Peak Hz, and intervals from kernel microsecond timestamps.
pub fn computePollStats(timestamps_us: []const u64) PollRateStats {
    if (timestamps_us.len < 2) {
        return .{
            .samples = timestamps_us.len,
            .avg_hz = 0,
            .peak_hz = 0,
            .min_interval_us = 0,
            .avg_interval_us = 0,
        };
    }

    var sum_dt: u64 = 0;
    var valid_dts: usize = 0;
    var min_dt: u64 = std.math.maxInt(u64);

    var i: usize = 1;
    while (i < timestamps_us.len) : (i += 1) {
        if (timestamps_us[i] <= timestamps_us[i - 1]) continue;
        const dt = timestamps_us[i] - timestamps_us[i - 1];
        // Ignore idle pauses (> 50ms) so moving the mouse in bursts still reports true active polling Hz
        if (dt > 50_000 or dt < 50) continue;
        sum_dt += dt;
        valid_dts += 1;
        if (dt < min_dt) min_dt = dt;
    }

    if (valid_dts == 0) {
        return .{
            .samples = timestamps_us.len,
            .avg_hz = 0,
            .peak_hz = 0,
            .min_interval_us = 0,
            .avg_interval_us = 0,
        };
    }

    const avg_dt = sum_dt / valid_dts;
    const avg_hz: u32 = if (avg_dt > 0) @intCast(1_000_000 / avg_dt) else 0;
    const peak_hz: u32 = if (min_dt > 0) @intCast(1_000_000 / min_dt) else 0;

    return .{
        .samples = valid_dts,
        .avg_hz = avg_hz,
        .peak_hz = peak_hz,
        .min_interval_us = min_dt,
        .avg_interval_us = avg_dt,
    };
}

fn isReadable(path: []const u8) bool {
    var zbuf: [std.fs.max_path_bytes]u8 = undefined;
    if (path.len >= zbuf.len) return false;
    @memcpy(zbuf[0..path.len], path);
    zbuf[path.len] = 0;
    const rc = linux.access(@ptrCast(&zbuf), 4); // R_OK
    const signed: isize = @bitCast(rc);
    return signed == 0;
}

fn readSysfsSmall(io: Io, allocator: Allocator, abs_path: []const u8) ![]u8 {
    var root = try Dir.openDirAbsolute(io, "/", .{});
    defer root.close(io);
    return root.readFileAlloc(io, std.mem.trimStart(u8, abs_path, "/"), allocator, .limited(4096));
}

fn lessThanInput(_: void, a: InputDevice, b: InputDevice) bool {
    return std.mem.lessThan(u8, a.event_name, b.event_name);
}

test "computePollStats accurately calculates 1000 Hz polling rate and ignores idle gaps" {
    // Simulated 1000 Hz mouse (1000 us between reports) with an idle pause in the middle
    const ts = [_]u64{ 1000, 2000, 3000, 4000, 5000, 500_000, 501_000, 502_000 };
    const st = computePollStats(&ts);
    try std.testing.expectEqual(@as(usize, 6), st.samples);
    try std.testing.expectEqual(@as(u32, 1000), st.avg_hz);
    try std.testing.expectEqual(@as(u32, 1000), st.peak_hz);
    try std.testing.expectEqual(@as(u64, 1000), st.min_interval_us);
}
