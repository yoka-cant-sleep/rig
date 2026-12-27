const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Dir = std.Io.Dir;

pub fn setBrightness(io: Io, allocator: Allocator, led_name: []const u8, brightness: u32) !void {
    if (std.mem.findScalar(u8, led_name, '/') != null or std.mem.eql(u8, led_name, "..")) {
        return error.InvalidLedName;
    }

    const max_path = try std.fmt.allocPrint(allocator, "/sys/class/leds/{s}/max_brightness", .{led_name});
    defer allocator.free(max_path);

    const b_path = try std.fmt.allocPrint(allocator, "/sys/class/leds/{s}/brightness", .{led_name});
    defer allocator.free(b_path);

    var clamped = brightness;
    if (readSysfsText(io, allocator, max_path)) |max_str| {
        defer allocator.free(max_str);
        if (std.fmt.parseInt(u32, std.mem.trim(u8, max_str, " \t\r\n"), 10)) |max_v| {
            clamped = @min(brightness, max_v);
        } else |_| {}
    } else |_| {}

    var buf: [32]u8 = undefined;
    const payload = try std.fmt.bufPrint(&buf, "{d}\n", .{clamped});

    var file = try Dir.openFileAbsolute(io, b_path, .{ .mode = .write_only });
    defer file.close(io);
    try file.writeStreamingAll(io, payload);
}

fn readSysfsText(io: Io, allocator: Allocator, abs_path: []const u8) ![]u8 {
    var root = try Dir.openDirAbsolute(io, "/", .{});
    defer root.close(io);
    return root.readFileAlloc(io, std.mem.trimStart(u8, abs_path, "/"), allocator, .limited(4096));
}
