const std = @import("std");
const rig = @import("rig");

pub fn main(init: std.process.Init) !void {
    rig.cli.run(init) catch |err| switch (err) {
        error.InvalidArguments => std.process.exit(2),
        else => return err,
    };
}
