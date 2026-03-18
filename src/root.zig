//! By convention, root.zig is the root source file when making a package.
const std = @import("std");

pub const ParseError = error{
    DanglingArgument,
    InvalidArgument,
    AmbiguousArgument,
    InvalidValue,
};

pub const ParseErrorContext = struct {
    err: ParseError,
    arg: []const u8,

    pub fn init(err: ParseError, arg: []const u8) ParseErrorContext {
        return .{
            .err = err,
            .arg = arg,
        };
    }
};

pub fn ParseResult(comptime T: type) type {
    return union(enum) {
        success: T,
        failure: ParseErrorContext,

        pub fn withSuccess(val: T) ParseResult(T) {
            return .{ .success = val };
        }

        pub fn withFailure(err: ParseError, arg: []const u8) ParseResult(T) {
            return .{ .failure = ParseErrorContext.init(err, arg) };
        }
    };
}

const Sentinel = std.math.maxInt(usize);

fn getArgMap(comptime T: type) std.StaticStringMap(usize) {
    const fields = std.meta.fields(T);
    const Entry = struct { []const u8, usize };

    const final_entries = comptime blk: {
        var entries: [fields.len * 2]Entry = undefined;
        var count: usize = 0;

        for (fields, 0..) |field, i| {
            // 1. Long flags are always unique
            entries[count] = .{ "--" ++ field.name, i };
            count += 1;

            // 2. Short flags need checking against existing entries
            const short_key = "-" ++ [_]u8{field.name[0]};
            var found_idx: ?usize = null;

            // Only scan for short key collisions
            for (0..count) |j| {
                if (std.mem.eql(u8, entries[j][0], short_key)) {
                    found_idx = j;
                    break;
                }
            }

            if (found_idx) |idx| {
                // Collision found: mark as ambiguous
                entries[idx][1] = Sentinel;
            } else {
                // Unique short key: add to entries
                entries[count] = .{ short_key, i };
                count += 1;
            }
        }
        break :blk entries[0..count].*;
    };

    return std.StaticStringMap(usize).initComptime(final_entries);
}

pub fn parse(comptime T: type, args: []const []const u8) ParseResult(T) {
    // Initialize result type
    const ResultType = ParseResult(T);
    // Map of valid args to field indices
    const map = comptime getArgMap(T);
    // Fields
    const fields = std.meta.fields(T);
    // Initialize the struct with zeroes/empty state
    var config: T = undefined;

    // 1. First, set all fields to their default values (if any exist)
    inline for (fields) |field| {
        if (field.default_value_ptr) |ptr| {
            // Cast the opaque pointer to a pointer of the field's type
            const default_val: *const field.type = @ptrCast(@alignCast(ptr));
            @field(config, field.name) = default_val.*;
        }
    }

    // 2. Then, override with CLI arguments
    var arg_idx: usize = 0;
    while (arg_idx < args.len) : (arg_idx += 1) {
        const arg = args[arg_idx];

        if (map.get(arg)) |field_idx| {
            if (field_idx == Sentinel) {
                return ResultType.withFailure(ParseError.AmbiguousArgument, arg);
            }

            // Inline for to satisfy the compiler that field_idx is a valid field index.
            inline for (fields, 0..) |field, i| {
                if (field_idx == i) {
                    const field_info = @typeInfo(field.type);
                    switch (field_info) {
                        .bool => {
                            @field(config, field.name) = true;
                        },
                        .@"enum" => {
                            if (arg_idx + 1 >= args.len) return ResultType.withFailure(ParseError.DanglingArgument, arg);
                            const val_str = args[arg_idx + 1];
                            // Convert string to enum value
                            if (std.meta.stringToEnum(field.type, val_str)) |val| {
                                @field(config, field.name) = val;
                                arg_idx += 1;
                            } else {
                                return ResultType.withFailure(ParseError.InvalidValue, val_str);
                            }
                        },
                        .pointer => |ptr_info| {
                            // Handle []const u8
                            if (ptr_info.size == .slice and ptr_info.child == u8) {
                                if (arg_idx + 1 >= args.len) return ResultType.withFailure(ParseError.DanglingArgument, arg);
                                @field(config, field.name) = args[arg_idx + 1];
                                arg_idx += 1;
                            } else {
                                @compileError("Unsupported pointer type: " ++ @typeName(field.type));
                            }
                        },
                        .int => {
                            if (arg_idx + 1 >= args.len) return ResultType.withFailure(ParseError.DanglingArgument, arg);
                            const val_str = args[arg_idx + 1];
                            if (std.fmt.parseInt(field.type, val_str, 10)) |val| {
                                @field(config, field.name) = val;
                                arg_idx += 1;
                            } else |_| {
                                return ResultType.withFailure(ParseError.InvalidValue, val_str);
                            }
                        },
                        .float => {
                            if (arg_idx + 1 >= args.len) return ResultType.withFailure(ParseError.DanglingArgument, arg);
                            const val_str = args[arg_idx + 1];
                            if (std.fmt.parseFloat(field.type, val_str)) |val| {
                                @field(config, field.name) = val;
                                arg_idx += 1;
                            } else |_| {
                                return ResultType.withFailure(ParseError.InvalidValue, val_str);
                            }
                        },
                        else => {
                            @compileError("Unsupported field type: " ++ @typeName(field.type));
                        },
                    }
                }
            }
        } else {
            return ResultType.withFailure(ParseError.InvalidArgument, arg);
        }
    }
    return ResultType.withSuccess(config);
}

test "empty config" {
    const TestConfig = struct {};
    const result = parse(TestConfig, &.{});
    try std.testing.expect(std.meta.eql(result.success, TestConfig{}));
}

test "string field" {
    const TestConfig = struct { host: []const u8 };
    const result = parse(TestConfig, &.{ "--host", "aybgim.com" });
    const expected: TestConfig = .{ .host = "aybgim.com" };
    try std.testing.expect(std.meta.eql(result.success, expected));
}

test "string default" {
    const TestConfig = struct { host: []const u8 = "localhost" };
    const result = parse(TestConfig, &.{});
    const expected: TestConfig = .{ .host = "localhost" };
    try std.testing.expect(std.meta.eql(result.success, expected));
}

test "string default overwritten" {
    const TestConfig = struct { host: []const u8 = "localhost" };
    const result = parse(TestConfig, &.{ "--host", "aybgim.com" });
    const expected: TestConfig = .{ .host = "aybgim.com" };
    try std.testing.expect(std.meta.eql(result.success, expected));
}

test "dangling argument" {
    const TestConfig = struct { host: []const u8 = "localhost" };
    const result = parse(TestConfig, &.{"--host"});
    const expected: ParseErrorContext = ParseErrorContext.init(ParseError.DanglingArgument, "--host");
    try std.testing.expect(std.meta.eql(result.failure, expected));
}

test "invalid argument" {
    const TestConfig = struct {};
    const result = parse(TestConfig, &.{ "--invalid", "value" });
    const expected: ParseErrorContext = ParseErrorContext.init(ParseError.InvalidArgument, "--invalid");
    try std.testing.expect(std.meta.eql(result.failure, expected));
}

test "short arg by default" {
    const TestConfig = struct { host: []const u8 };
    const result = parse(TestConfig, &.{ "-h", "aybgim.com" });
    const expected: TestConfig = .{ .host = "aybgim.com" };
    try std.testing.expect(std.meta.eql(result.success, expected));
}

test "invalid short arg" {
    const TestConfig = struct {};
    const result = parse(TestConfig, &.{ "-i", "value" });
    const expected: ParseErrorContext = ParseErrorContext.init(ParseError.InvalidArgument, "-i");
    try std.testing.expect(std.meta.eql(result.failure, expected));
}

test "short arg collision" {
    const TestConfig = struct { host: []const u8, home: []const u8 };
    const result = parse(TestConfig, &.{ "-h", "aybgim.com" });
    const expected: ParseErrorContext = ParseErrorContext.init(ParseError.AmbiguousArgument, "-h");
    try std.testing.expect(std.meta.eql(result.failure, expected));
}

test "boolean arg" {
    const TestConfig = struct { verbose: bool };
    const result = parse(TestConfig, &.{"-v"});
    const expected: TestConfig = .{ .verbose = true };
    try std.testing.expect(std.meta.eql(result.success, expected));
}

test "boolean default" {
    const TestConfig = struct { verbose: bool = false };
    const result = parse(TestConfig, &.{});
    const expected: TestConfig = .{ .verbose = false };
    try std.testing.expect(std.meta.eql(result.success, expected));
}

test "enum default" {
    const Format = enum {
        long,
        short,
    };
    const TestConfig = struct { format: Format = .short };
    const result = parse(TestConfig, &.{});
    const expected: TestConfig = .{ .format = .short };
    try std.testing.expect(std.meta.eql(result.success, expected));
}

test "enum arg" {
    const Format = enum {
        long,
        short,
    };
    const TestConfig = struct { format: Format = .short };
    const result = parse(TestConfig, &.{ "--format", "long" });
    const expected: TestConfig = .{ .format = .long };
    try std.testing.expect(std.meta.eql(result.success, expected));
}

test "invalid enum arg" {
    const Format = enum {
        long,
        short,
    };
    const TestConfig = struct { format: Format = .short };
    const result = parse(TestConfig, &.{ "--format", "medium" });
    const expected: ParseErrorContext = ParseErrorContext.init(ParseError.InvalidValue, "medium");
    try std.testing.expect(std.meta.eql(result.failure, expected));
}

test "default int" {
    const TestConfig = struct { num: i32 = 0 };
    const result = parse(TestConfig, &.{});
    const expected: TestConfig = .{ .num = 0 };
    try std.testing.expect(std.meta.eql(result.success, expected));
}

test "default uint" {
    const TestConfig = struct { num: u16 = 10 };
    const result = parse(TestConfig, &.{});
    const expected: TestConfig = .{ .num = 10 };
    try std.testing.expect(std.meta.eql(result.success, expected));
}

test "int arg" {
    const TestConfig = struct { num: i32 = 0 };
    const result = parse(TestConfig, &.{ "--num", "1" });
    const expected: TestConfig = .{ .num = 1 };
    try std.testing.expect(std.meta.eql(result.success, expected));
}

test "invalid uint" {
    const TestConfig = struct { num: u32 = 0 };
    const result = parse(TestConfig, &.{ "--num", "-1" });
    const expected: ParseErrorContext = ParseErrorContext.init(ParseError.InvalidValue, "-1");
    try std.testing.expect(std.meta.eql(result.failure, expected));
}

test "invalid int" {
    const TestConfig = struct { num: i32 = 0 };
    const result = parse(TestConfig, &.{ "--num", "2.1" });
    const expected: ParseErrorContext = ParseErrorContext.init(ParseError.InvalidValue, "2.1");
    try std.testing.expect(std.meta.eql(result.failure, expected));
}

test "default float" {
    const TestConfig = struct { num: f16 = 0.0 };
    const result = parse(TestConfig, &.{});
    const expected: TestConfig = .{ .num = 0 };
    try std.testing.expect(std.meta.eql(result.success, expected));
}

test "float arg" {
    const TestConfig = struct { num: f32 = 0 };
    const result = parse(TestConfig, &.{ "--num", "1.12" });
    const expected: TestConfig = .{ .num = 1.12 };
    try std.testing.expect(std.meta.eql(result.success, expected));
}

test "sci notation" {
    const TestConfig = struct { num: f32 = 0 };
    const result = parse(TestConfig, &.{ "--num", "1e-2" });
    const expected: TestConfig = .{ .num = 0.01 };
    try std.testing.expect(std.meta.eql(result.success, expected));
}

test "invalid float" {
    const TestConfig = struct { num: f32 = 0 };
    const result = parse(TestConfig, &.{ "--num", "2.1x" });
    const expected: ParseErrorContext = ParseErrorContext.init(ParseError.InvalidValue, "2.1x");
    try std.testing.expect(std.meta.eql(result.failure, expected));
}