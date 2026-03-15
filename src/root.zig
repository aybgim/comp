//! By convention, root.zig is the root source file when making a package.
const std = @import("std");

pub fn parse(comptime T: type, args: []const []const u8) T {
    // Initialize the struct with zeroes/empty state
    var config: T = undefined;

    // // 1. First, set all fields to their default values (if any exist)
    // inline for (std.meta.fields(T)) |field| {
    //     if (field.default_value) |default_ptr| {
    //         const default_val: field.type = @ptrCast(@alignCast(default_ptr));
    //         @field(config, field.name) = default_val.*;
    //     }
    // }

    // 2. Then, override with CLI arguments
    inline for (std.meta.fields(T)) |field| {
        for (args, 0..) |arg, i| {
            if (std.mem.eql(u8, arg, "--" ++ field.name)) {
                if (i + 1 < args.len) {
                    @field(config, field.name) = args[i + 1];
                }
            }
        }
    }
    return config;
}

test "empty config" {
    const TestConfig = struct {};
    const actual = parse(TestConfig, &.{});
    try std.testing.expect(std.meta.eql(actual, TestConfig{}));
}

test "string field" {
    const TestConfig = struct { host: []const u8 };
    const actual = parse(TestConfig, &.{ "--host", "aybgim.com" });
    const expected: TestConfig = .{ .host = "aybgim.com" };
    try std.testing.expect(std.meta.eql(actual, expected));
}
