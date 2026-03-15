//! By convention, root.zig is the root source file when making a package.
const std = @import("std");

pub const CompError = error{
    DanglingArgument,
    InvalidArgument,
    InvalidValue,
};

pub fn parse(comptime T: type, args: []const []const u8) CompError!T {
    // Initialize the struct with zeroes/empty state
    var config: T = undefined;

    // 1. First, set all fields to their default values (if any exist)
    inline for (std.meta.fields(T)) |field| {
        if (field.default_value_ptr) |ptr| {
            // Cast the opaque pointer to a pointer of the field's type
            const default_val: *const field.type = @ptrCast(@alignCast(ptr));
            @field(config, field.name) = default_val.*;
        }
    }

    // 2. Then, override with CLI arguments
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg = args[i];

        // Skip values (if it's not a flag)
        if (!std.mem.startsWith(u8, arg, "--")) continue;

        var found = false;
        // 2. Iterate over fields to see if this matches any of them
        inline for (std.meta.fields(T)) |field| {
            if (std.mem.eql(u8, arg, "--" ++ field.name)) {
                found = true;
                if (i + 1 >= args.len) return CompError.DanglingArgument;
                @field(config, field.name) = args[i + 1];
                i += 1; // Skip the value in the next iteration
            }
        }

        // 3. If no field matched this flag, it's an error
        if (!found) return CompError.InvalidArgument;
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

test "string default" {
    const TestConfig = struct { host: []const u8 = "localhost" };
    const actual = parse(TestConfig, &.{});
    const expected: TestConfig = .{ .host = "localhost" };
    try std.testing.expect(std.meta.eql(actual, expected));
}

test "string default overwritten" {
    const TestConfig = struct { host: []const u8 = "localhost" };
    const actual = parse(TestConfig, &.{ "--host", "aybgim.com" });
    const expected: TestConfig = .{ .host = "aybgim.com" };
    try std.testing.expect(std.meta.eql(actual, expected));
}

test "dangling argument" {
    const TestConfig = struct { host: []const u8 = "localhost" };
    const actual = parse(TestConfig, &.{"--host"});
    try std.testing.expectError(CompError.DanglingArgument, actual);
}

test "invalid argument" {
    const TestConfig = struct {};
    const actual = parse(TestConfig, &.{"--invalid"});
    try std.testing.expectError(CompError.InvalidArgument, actual);
}