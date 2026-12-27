const std = @import("std");
const posix = std.posix;
const linux = std.os.linux;
const Io = std.Io;

pub const Size = struct {
    cols: u16,
    rows: u16,
};

pub const Event = union(enum) {
    key: Key,
    hotplug,
    timeout,
};

pub const Key = union(enum) {
    char: u8,
    up,
    down,
    left,
    right,
    enter,
    esc,
    backspace,
    tab,
    ctrl_c,
    unknown,
};

const Winsize = extern struct {
    ws_row: u16,
    ws_col: u16,
    ws_xpixel: u16,
    ws_ypixel: u16,
};

const TIOCGWINSZ: u32 = 0x5413;

pub const Terminal = struct {
    stdin_fd: posix.fd_t,
    stdout_fd: posix.fd_t,
    orig_termios: posix.termios,

    pub fn enterRaw() !Terminal {
        const stdin_fd = posix.STDIN_FILENO;
        const stdout_fd = posix.STDOUT_FILENO;

        const orig = try posix.tcgetattr(stdin_fd);
        var raw = orig;
        raw.iflag.IXON = false;
        raw.iflag.ICRNL = false;
        raw.iflag.BRKINT = false;
        raw.iflag.INPCK = false;
        raw.iflag.ISTRIP = false;
        raw.oflag.OPOST = false;
        raw.lflag.ECHO = false;
        raw.lflag.ICANON = false;
        raw.lflag.IEXTEN = false;
        raw.lflag.ISIG = false;
        raw.cc[@intFromEnum(posix.V.MIN)] = 0;
        raw.cc[@intFromEnum(posix.V.TIME)] = 0;

        try posix.tcsetattr(stdin_fd, .FLUSH, raw);
        writeAllRaw(stdout_fd, "\x1b[?1049h\x1b[?25l\x1b[2J\x1b[H");

        return .{
            .stdin_fd = stdin_fd,
            .stdout_fd = stdout_fd,
            .orig_termios = orig,
        };
    }

    pub fn deinit(self: *Terminal) void {
        writeAllRaw(self.stdout_fd, "\x1b[0m\x1b[?25h\x1b[?1049l");
        posix.tcsetattr(self.stdin_fd, .FLUSH, self.orig_termios) catch {};
    }

    pub fn getSize(self: Terminal) Size {
        var ws: Winsize = .{ .ws_row = 24, .ws_col = 80, .ws_xpixel = 0, .ws_ypixel = 0 };
        const rc = linux.ioctl(self.stdout_fd, TIOCGWINSZ, @intFromPtr(&ws));
        if (rc == 0 and ws.ws_col > 0 and ws.ws_row > 0) {
            return .{ .cols = ws.ws_col, .rows = ws.ws_row };
        }
        return .{ .cols = 80, .rows = 24 };
    }

    pub fn flush(self: Terminal, bytes: []const u8) void {
        writeAllRaw(self.stdout_fd, bytes);
    }

    /// Waits for either a key press on stdin OR a netlink hotplug event on `hotplug_fd`.
    pub fn waitEvent(self: Terminal, hotplug_fd: ?posix.fd_t, timeout_ms: i32) !Event {
        var fds: [2]posix.pollfd = undefined;
        fds[0] = .{ .fd = self.stdin_fd, .events = posix.POLL.IN, .revents = 0 };
        const nfds: usize = if (hotplug_fd) |hfd| blk: {
            fds[1] = .{ .fd = hfd, .events = posix.POLL.IN, .revents = 0 };
            break :blk 2;
        } else 1;

        const ready = try posix.poll(fds[0..nfds], timeout_ms);
        if (ready == 0) return .timeout;

        if (fds[0].revents & posix.POLL.IN != 0) {
            var buf: [8]u8 = undefined;
            const n = readFd(self.stdin_fd, &buf);
            if (n > 0) {
                return .{ .key = decodeKey(buf[0..n]) };
            }
        }
        if (nfds == 2 and (fds[1].revents & posix.POLL.IN != 0)) {
            return .hotplug;
        }
        return .timeout;
    }
};

fn decodeKey(buf: []const u8) Key {
    if (buf[0] == 3) return .ctrl_c;
    if (buf[0] == '\r' or buf[0] == '\n') return .enter;
    if (buf[0] == '\t') return .tab;
    if (buf[0] == 127 or buf[0] == 8) return .backspace;
    if (buf[0] == 0x1b) {
        if (buf.len >= 3 and buf[1] == '[') {
            return switch (buf[2]) {
                'A' => .up,
                'B' => .down,
                'C' => .right,
                'D' => .left,
                else => .unknown,
            };
        }
        return .esc;
    }
    if (buf[0] >= 32 and buf[0] <= 126) return .{ .char = buf[0] };
    return .unknown;
}

fn readFd(fd: posix.fd_t, buf: []u8) usize {
    const rc = linux.read(fd, buf.ptr, buf.len);
    const signed: isize = @bitCast(rc);
    if (signed <= 0) return 0;
    return @intCast(signed);
}

fn writeAllRaw(fd: posix.fd_t, data: []const u8) void {
    var written: usize = 0;
    while (written < data.len) {
        const rc = linux.write(fd, data[written..].ptr, data.len - written);
        const signed: isize = @bitCast(rc);
        if (signed <= 0) break;
        written += @intCast(signed);
    }
}

pub fn moveTo(writer: *Io.Writer, row: usize, col: usize) !void {
    try writer.print("\x1b[{d};{d}H", .{ row, col });
}

pub fn writeClipped(writer: *Io.Writer, text: []const u8, max_cols: usize) !void {
    if (max_cols == 0) return;
    if (text.len <= max_cols) {
        try writer.writeAll(text);
        if (text.len < max_cols) {
            try writer.splatByteAll(' ', max_cols - text.len);
        }
    } else if (max_cols >= 2) {
        try writer.writeAll(text[0 .. max_cols - 1]);
        try writer.writeByte('~');
    } else {
        try writer.writeAll(text[0..max_cols]);
    }
}
