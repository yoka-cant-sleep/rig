const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const Dir = std.Io.Dir;
const model = @import("model.zig");

pub const ProfileStore = struct {
    io: Io,
    config_dir: []u8,

    pub fn resolve(io: Io, allocator: Allocator, environ: *const std.process.Environ.Map) !ProfileStore {
        const dir = if (environ.get("RIG_CONFIG_DIR")) |override|
            try allocator.dupe(u8, override)
        else if (environ.get("XDG_CONFIG_HOME")) |xdg|
            try std.fs.path.join(allocator, &.{ xdg, "rig" })
        else if (environ.get("HOME")) |home|
            try std.fs.path.join(allocator, &.{ home, ".config", "rig" })
        else
            try allocator.dupe(u8, ".rig-config");
        return .{ .io = io, .config_dir = dir };
    }

    pub fn deinit(self: *ProfileStore, allocator: Allocator) void {
        allocator.free(self.config_dir);
        self.* = undefined;
    }

    fn profilesDir(self: ProfileStore, allocator: Allocator) ![]u8 {
        return std.fs.path.join(allocator, &.{ self.config_dir, "profiles" });
    }

    fn profilePath(self: ProfileStore, allocator: Allocator, name: []const u8) ![]u8 {
        const fname = try std.fmt.allocPrint(allocator, "{s}.json", .{name});
        defer allocator.free(fname);
        return std.fs.path.join(allocator, &.{ self.config_dir, "profiles", fname });
    }

    pub fn save(self: ProfileStore, allocator: Allocator, profile: model.PeripheralProfile) !void {
        if (!isValidName(profile.name)) return error.InvalidProfileName;
        const pdir = try self.profilesDir(allocator);
        defer allocator.free(pdir);
        try ensureDirPath(self.io, pdir);

        var buf: Io.Writer.Allocating = .init(allocator);
        defer buf.deinit();
        try std.json.Stringify.value(profile, .{ .whitespace = .indent_2 }, &buf.writer);
        try buf.writer.writeByte('\n');

        const target = try self.profilePath(allocator, profile.name);
        defer allocator.free(target);
        const tmp = try std.fmt.allocPrint(allocator, "{s}.tmp", .{target});
        defer allocator.free(tmp);

        try writeFilePath(self.io, tmp, buf.written());
        try renamePath(self.io, tmp, target);
    }

    pub fn load(self: ProfileStore, allocator: Allocator, name: []const u8) !std.json.Parsed(model.PeripheralProfile) {
        if (!isValidName(name)) return error.InvalidProfileName;
        const target = try self.profilePath(allocator, name);
        defer allocator.free(target);
        const bytes = try readFilePathAlloc(self.io, allocator, target);
        defer allocator.free(bytes);
        return std.json.parseFromSlice(model.PeripheralProfile, allocator, bytes, .{
            .allocate = .alloc_always,
            .ignore_unknown_fields = true,
        });
    }

    pub fn list(self: ProfileStore, allocator: Allocator) ![][]u8 {
        const pdir = try self.profilesDir(allocator);
        defer allocator.free(pdir);

        var out: std.ArrayList([]u8) = .empty;
        errdefer {
            for (out.items) |s| allocator.free(s);
            out.deinit(allocator);
        }

        var dir = openDirPath(self.io, pdir, .{ .iterate = true }) catch |err| switch (err) {
            error.FileNotFound => return out.toOwnedSlice(allocator),
            else => return err,
        };
        defer dir.close(self.io);

        var it = dir.iterate();
        while (try it.next(self.io)) |entry| {
            if (entry.kind != .file) continue;
            if (!std.mem.endsWith(u8, entry.name, ".json")) continue;
            try out.append(allocator, try allocator.dupe(u8, entry.name[0 .. entry.name.len - ".json".len]));
        }
        std.mem.sort([]u8, out.items, {}, lessThanString);
        return out.toOwnedSlice(allocator);
    }
};

fn isValidName(name: []const u8) bool {
    if (name.len == 0 or name.len > 64) return false;
    for (name) |c| {
        if (!(std.ascii.isAlphanumeric(c) or c == '-' or c == '_')) return false;
    }
    return true;
}

fn ensureDirPath(io: Io, path: []const u8) !void {
    if (std.fs.path.isAbsolute(path)) {
        var root = try Dir.openDirAbsolute(io, "/", .{});
        defer root.close(io);
        const rel = std.mem.trimStart(u8, path, "/");
        if (rel.len > 0) try root.createDirPath(io, rel);
    } else {
        try Dir.cwd().createDirPath(io, path);
    }
}

fn openDirPath(io: Io, path: []const u8, opts: Dir.OpenOptions) !Dir {
    if (std.fs.path.isAbsolute(path)) return Dir.openDirAbsolute(io, path, opts);
    return Dir.cwd().openDir(io, path, opts);
}

fn readFilePathAlloc(io: Io, allocator: Allocator, path: []const u8) ![]u8 {
    if (std.fs.path.isAbsolute(path)) {
        var root = try Dir.openDirAbsolute(io, "/", .{});
        defer root.close(io);
        return root.readFileAlloc(io, std.mem.trimStart(u8, path, "/"), allocator, .limited(4 * 1024 * 1024));
    }
    return Dir.cwd().readFileAlloc(io, path, allocator, .limited(4 * 1024 * 1024));
}

fn writeFilePath(io: Io, path: []const u8, data: []const u8) !void {
    if (std.fs.path.isAbsolute(path)) {
        var f = try Dir.createFileAbsolute(io, path, .{ .truncate = true });
        defer f.close(io);
        try f.writeStreamingAll(io, data);
    } else {
        try Dir.cwd().writeFile(io, .{ .sub_path = path, .data = data });
    }
}

fn renamePath(io: Io, old_p: []const u8, new_p: []const u8) !void {
    if (std.fs.path.isAbsolute(old_p) and std.fs.path.isAbsolute(new_p)) {
        try Dir.renameAbsolute(old_p, new_p, io);
    } else {
        try Dir.cwd().rename(old_p, Dir.cwd(), new_p, io);
    }
}

fn lessThanString(_: void, a: []u8, b: []u8) bool {
    return std.mem.lessThan(u8, a, b);
}

test "profile store round-trip" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();

    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const base_len = try tmp.dir.realPath(io, &buf);

    var ps: ProfileStore = .{
        .io = io,
        .config_dir = try gpa.dupe(u8, buf[0..base_len]),
    };
    defer ps.deinit(gpa);

    try ps.save(gpa, .{
        .name = "night",
        .rgb = &.{
            .{ .vendor_id = 0x0B05, .product_id = 0x19AF, .mode = .static, .color_hex = "112244" },
        },
        .leds = &.{
            .{ .name = "input0::capslock", .brightness = 0 },
        },
    });

    const loaded = try ps.load(gpa, "night");
    defer loaded.deinit();
    try std.testing.expectEqualStrings("night", loaded.value.name);
    try std.testing.expectEqual(@as(usize, 1), loaded.value.rgb.len);
    try std.testing.expectEqualStrings("112244", loaded.value.rgb[0].color_hex);
}
