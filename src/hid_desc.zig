const std = @import("std");
const Allocator = std.mem.Allocator;
const model = @import("model.zig");

/// Parses a raw USB HID Report Descriptor byte stream per USB HID 1.11 spec.
pub fn parseDescriptor(allocator: Allocator, bytes: []const u8) !model.HidDescriptorSummary {
    var summary: model.HidDescriptorSummary = .{
        .raw_len = bytes.len,
    };

    var reports: std.ArrayList(model.HidReportInfo) = .empty;
    errdefer reports.deinit(allocator);

    var usage_page: u16 = 0;
    var last_usage: u16 = 0;
    var collection_usage_page: u16 = 0;
    var collection_usage: u16 = 0;
    var collection_depth: usize = 0;
    var report_id: u8 = 0;
    var report_size: u32 = 0;
    var report_count: u32 = 0;

    var i: usize = 0;
    while (i < bytes.len) {
        const prefix = bytes[i];
        i += 1;

        // Long item (0xFE): 1 byte data_size, 1 byte long_item_tag, data_size bytes
        if (prefix == 0xFE) {
            if (i + 2 > bytes.len) break;
            const data_len = bytes[i];
            i += 2;
            if (i + data_len > bytes.len) break;
            i += data_len;
            continue;
        }

        const size_code: u2 = @truncate(prefix & 0x03);
        const item_len: usize = switch (size_code) {
            0 => 0,
            1 => 1,
            2 => 2,
            3 => 4,
        };
        const item_type: u2 = @truncate((prefix >> 2) & 0x03); // 0=Main, 1=Global, 2=Local
        const item_tag: u4 = @truncate((prefix >> 4) & 0x0F);

        if (i + item_len > bytes.len) break;
        const val = readUnsignedLe(bytes[i .. i + item_len]);
        i += item_len;

        switch (item_type) {
            1 => { // Global items
                switch (item_tag) {
                    0x0 => { // Usage Page
                        usage_page = @truncate(val);
                        if (usage_page >= 0xFF00) {
                            summary.has_vendor_page = true;
                            if (summary.vendor_usage_page == null) {
                                summary.vendor_usage_page = usage_page;
                            }
                        } else if (usage_page == 0x0C) {
                            summary.has_consumer_control = true;
                        }
                    },
                    0x7 => report_size = val, // Report Size
                    0x8 => report_id = @truncate(val), // Report ID
                    0x9 => report_count = val, // Report Count
                    else => {},
                }
            },
            2 => { // Local items
                switch (item_tag) {
                    0x0 => { // Usage
                        last_usage = @truncate(val);
                    },
                    else => {},
                }
            },
            0 => { // Main items
                const total_bits = report_size *| report_count;
                switch (item_tag) {
                    0xA => { // Collection
                        if (collection_depth == 0) {
                            collection_usage_page = usage_page;
                            collection_usage = last_usage;
                            if (usage_page == 0x01) {
                                if (last_usage == 0x06 or last_usage == 0x07) summary.has_keyboard = true;
                                if (last_usage == 0x02) summary.has_mouse = true;
                                if (last_usage == 0x04 or last_usage == 0x05) summary.has_gamepad = true;
                            } else if (usage_page == 0x0C) {
                                summary.has_consumer_control = true;
                            } else if (usage_page >= 0xFF00) {
                                summary.has_vendor_page = true;
                                if (summary.vendor_usage_page == null) summary.vendor_usage_page = usage_page;
                            }
                        }
                        collection_depth += 1;
                    },
                    0xC => { // End Collection
                        if (collection_depth > 0) collection_depth -= 1;
                    },
                    0x8 => { // Input
                        const rec = try getOrCreateReport(allocator, &reports, report_id, collection_usage_page, collection_usage);
                        rec.input_bits +|= total_bits;
                    },
                    0x9 => { // Output
                        const rec = try getOrCreateReport(allocator, &reports, report_id, collection_usage_page, collection_usage);
                        rec.output_bits +|= total_bits;
                    },
                    0xB => { // Feature
                        const rec = try getOrCreateReport(allocator, &reports, report_id, collection_usage_page, collection_usage);
                        rec.feature_bits +|= total_bits;
                    },
                    else => {},
                }
                last_usage = 0;
            },
            else => {},
        }
    }

    summary.reports = try reports.toOwnedSlice(allocator);
    return summary;
}

pub fn usagePageName(page: u16) []const u8 {
    if (page >= 0xFF00) return "Vendor-Defined";
    return switch (page) {
        0x01 => "Generic Desktop",
        0x02 => "Simulation Controls",
        0x07 => "Keyboard/Keypad",
        0x08 => "LEDs",
        0x09 => "Button",
        0x0C => "Consumer",
        0x0D => "Digitizer",
        0x14 => "Alphanumeric Display",
        0x84 => "Power Device",
        0x85 => "Battery System",
        else => "Other",
    };
}

fn getOrCreateReport(
    allocator: Allocator,
    list: *std.ArrayList(model.HidReportInfo),
    report_id: u8,
    usage_page: u16,
    usage: u16,
) !*model.HidReportInfo {
    for (list.items) |*r| {
        if (r.report_id == report_id and r.usage_page == usage_page) return r;
    }
    try list.append(allocator, .{
        .report_id = report_id,
        .usage_page = usage_page,
        .usage = usage,
    });
    return &list.items[list.items.len - 1];
}

fn readUnsignedLe(slice: []const u8) u32 {
    var result: u32 = 0;
    for (slice, 0..) |b, idx| {
        result |= @as(u32, b) << @intCast(idx * 8);
    }
    return result;
}

test "parse standard HID mouse and vendor report descriptors" {
    const gpa = std.testing.allocator;

    // Minimal boot-style mouse descriptor (Usage Page: Generic Desktop, Usage: Mouse, 3 buttons + X/Y)
    const mouse_desc = [_]u8{
        0x05, 0x01, // Usage Page (Generic Desktop)
        0x09, 0x02, // Usage (Mouse)
        0xA1, 0x01, // Collection (Application)
        0x05, 0x09, //   Usage Page (Button)
        0x75, 0x01, //   Report Size (1)
        0x95, 0x03, //   Report Count (3)
        0x81, 0x02, //   Input (Data,Var,Abs)
        0x75, 0x05, //   Report Size (5)
        0x95, 0x01, //   Report Count (1)
        0x81, 0x01, //   Input (Const)
        0x75, 0x08, //   Report Size (8)
        0x95, 0x02, //   Report Count (2)
        0x81, 0x06, //   Input (Data,Var,Rel)
        0xC0, //       End Collection
    };

    var m = try parseDescriptor(gpa, &mouse_desc);
    defer m.deinit(gpa);
    try std.testing.expect(m.has_mouse);
    try std.testing.expect(!m.has_vendor_page);
    try std.testing.expectEqual(@as(usize, 1), m.reports.len);
    try std.testing.expectEqual(@as(u32, 24), m.reports[0].input_bits);

    // Vendor-defined 64-byte feature/output descriptor (Report ID 0xEC like RGB controllers)
    const vendor_desc = [_]u8{
        0x06, 0x72, 0xFF, // Usage Page (Vendor Defined 0xFF72)
        0x09, 0xA1, //       Usage (0xA1)
        0xA1, 0x01, //       Collection (Application)
        0x85, 0xEC, //         Report ID (0xEC)
        0x75, 0x08, //         Report Size (8)
        0x95, 0x40, //         Report Count (64)
        0x91, 0x02, //         Output (Data,Var,Abs)
        0xB1, 0x02, //         Feature (Data,Var,Abs)
        0xC0, //             End Collection
    };

    var v = try parseDescriptor(gpa, &vendor_desc);
    defer v.deinit(gpa);
    try std.testing.expect(v.has_vendor_page);
    try std.testing.expectEqual(@as(?u16, 0xFF72), v.vendor_usage_page);
    try std.testing.expectEqual(@as(usize, 1), v.reports.len);
    try std.testing.expectEqual(@as(u8, 0xEC), v.reports[0].report_id);
    try std.testing.expectEqual(@as(u32, 512), v.reports[0].output_bits);
    try std.testing.expectEqual(@as(u32, 512), v.reports[0].feature_bits);
}
