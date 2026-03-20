//! By convention, root.zig is the root source file when making a package.
const std = @import("std");

pub const ParseOptions = struct {
    allocator: std.mem.Allocator,
    list_initial_capacity: usize = 0,
};

pub const ParseError = error{ DanglingArgument, InvalidArgument, AmbiguousArgument, InvalidValue, InternalError };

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

pub fn parse(comptime T: type, args: []const []const u8, options: ParseOptions) ParseResult(T) {

    // Initialize result type
    const ResultType = ParseResult(T);
    // Map of valid args to field indices
    const map = comptime getArgMap(T);
    // Fields
    const fields = std.meta.fields(T);
    // Initialize the struct with zeroes/empty state
    var config: T = undefined;
    // Clean up on an error
    errdefer cleanup(config, options.allocator);

    // 1. First, set all fields to their default values (if any exist)
    inline for (fields) |field| {
        if (comptime isArrayList(field.type)) {
            @field(config, field.name) = field.type.initCapacity(options.allocator, options.list_initial_capacity) catch {
                return ResultType.withFailure(ParseError.InternalError, "Allocation failed");
            };
        } else if (field.default_value_ptr) |ptr| {
            const default_val: *const field.type = @ptrCast(@alignCast(ptr));
            @field(config, field.name) = default_val.*;
        } else {
            @field(config, field.name) = undefined;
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
                    if (comptime isArrayList(field.type)) {
                        if (arg_idx + 1 >= args.len) {
                            return ResultType.withFailure(ParseError.DanglingArgument, arg);
                        }
                        arg_idx += 1;
                        const val_str = args[arg_idx];
                        const ChildType = @typeInfo(@TypeOf(@as(field.type, undefined).items)).pointer.child;
                        const value = parseValue(ChildType, val_str) catch {
                            return ResultType.withFailure(ParseError.InvalidValue, val_str);
                        };
                        @field(config, field.name).append(options.allocator, value) catch {
                            return ResultType.withFailure(ParseError.InternalError, "Allocation failed");
                        };
                    } else if (field_info == .bool) {
                        @field(config, field.name) = true;
                    } else {
                        if (arg_idx + 1 >= args.len) {
                            return ResultType.withFailure(ParseError.DanglingArgument, arg);
                        }
                        arg_idx += 1;
                        const val_str = args[arg_idx];
                        @field(config, field.name) = parseValue(field.type, val_str) catch {
                            return ResultType.withFailure(ParseError.InvalidValue, val_str);
                        };
                    }
                }
            }
        } else {
            return ResultType.withFailure(ParseError.InvalidArgument, arg);
        }
    }
    return ResultType.withSuccess(config);
}

fn cleanup(config: anytype, allocator: std.mem.Allocator) void {
    const T = @TypeOf(config.*);
    inline for (std.meta.fields(T)) |field| {
        if (comptime isArrayList(field.type)) {
            @field(config, field.name).deinit(allocator);
            @field(config, field.name) = .{};
        }
    }
}

fn isArrayList(comptime T: type) bool {
    const info = @typeInfo(T);
    if (info != .@"struct") return false;

    var has_items = false;
    var has_capacity = false;
    inline for (info.@"struct".fields) |field| {
        if (std.mem.eql(u8, field.name, "items")) has_items = true;
        if (std.mem.eql(u8, field.name, "capacity")) has_capacity = true;
    }
    return has_items and has_capacity; // and has_allocator;
}

fn parseValue(comptime T: type, val_str: []const u8) !T {
    const info = @typeInfo(T);
    return switch (info) {
        .pointer => |ptr| if (ptr.size == .slice and ptr.child == u8) {
            return val_str;
        } else {
            @compileError("Unsupported pointer type: " ++ @typeName(T));
        },
        .@"enum" => std.meta.stringToEnum(T, val_str) orelse error.InvalidValue,
        .int => try std.fmt.parseInt(T, val_str, 10),
        .float => try std.fmt.parseFloat(T, val_str),
        else => @compileError("Unsupported type: " ++ @typeName(T)),
    };
}

/////////////////////////////////////////////////////////////////////////////////////////////////
// TESTS //
const builtin = @import("builtin");

pub const test_options = if (builtin.is_test)
    ParseOptions{ .allocator = std.testing.allocator }
else
    @compileError("test_options is only available in test builds");

// const test_options = ParseOptions{ .allocator = std.testing.allocator };

test "empty config" {
    const TestConfig = struct {};
    const result = parse(TestConfig, &.{}, test_options);
    try std.testing.expect(std.meta.eql(result.success, TestConfig{}));
}

test "string field" {
    const TestConfig = struct { host: []const u8 };
    const result = parse(TestConfig, &.{ "--host", "aybgim.com" }, test_options);
    const expected: TestConfig = .{ .host = "aybgim.com" };
    try std.testing.expect(std.meta.eql(result.success, expected));
}

test "string default" {
    const TestConfig = struct { host: []const u8 = "localhost" };
    const result = parse(TestConfig, &.{}, test_options);
    const expected: TestConfig = .{ .host = "localhost" };
    try std.testing.expect(std.meta.eql(result.success, expected));
}

test "string default overwritten" {
    const TestConfig = struct { host: []const u8 = "localhost" };
    const result = parse(TestConfig, &.{ "--host", "aybgim.com" }, test_options);
    const expected: TestConfig = .{ .host = "aybgim.com" };
    try std.testing.expect(std.meta.eql(result.success, expected));
}

test "dangling argument" {
    const TestConfig = struct { host: []const u8 = "localhost" };
    const result = parse(TestConfig, &.{"--host"}, test_options);
    const expected: ParseErrorContext = ParseErrorContext.init(ParseError.DanglingArgument, "--host");
    try std.testing.expect(std.meta.eql(result.failure, expected));
}

test "invalid argument" {
    const TestConfig = struct {};
    const result = parse(TestConfig, &.{ "--invalid", "value" }, test_options);
    const expected: ParseErrorContext = ParseErrorContext.init(ParseError.InvalidArgument, "--invalid");
    try std.testing.expect(std.meta.eql(result.failure, expected));
}

test "short arg by default" {
    const TestConfig = struct { host: []const u8 };
    const result = parse(TestConfig, &.{ "-h", "aybgim.com" }, test_options);
    const expected: TestConfig = .{ .host = "aybgim.com" };
    try std.testing.expect(std.meta.eql(result.success, expected));
}

test "invalid short arg" {
    const TestConfig = struct {};
    const result = parse(TestConfig, &.{ "-i", "value" }, test_options);
    const expected: ParseErrorContext = ParseErrorContext.init(ParseError.InvalidArgument, "-i");
    try std.testing.expect(std.meta.eql(result.failure, expected));
}

test "short arg collision" {
    const TestConfig = struct { host: []const u8, home: []const u8 };
    const result = parse(TestConfig, &.{ "-h", "aybgim.com" }, test_options);
    const expected: ParseErrorContext = ParseErrorContext.init(ParseError.AmbiguousArgument, "-h");
    try std.testing.expect(std.meta.eql(result.failure, expected));
}

test "boolean arg" {
    const TestConfig = struct { verbose: bool };
    const result = parse(TestConfig, &.{"-v"}, test_options);
    const expected: TestConfig = .{ .verbose = true };
    try std.testing.expect(std.meta.eql(result.success, expected));
}

test "boolean default" {
    const TestConfig = struct { verbose: bool = false };
    const result = parse(TestConfig, &.{}, test_options);
    const expected: TestConfig = .{ .verbose = false };
    try std.testing.expect(std.meta.eql(result.success, expected));
}

test "enum default" {
    const Format = enum {
        long,
        short,
    };
    const TestConfig = struct { format: Format = .short };
    const result = parse(TestConfig, &.{}, test_options);
    const expected: TestConfig = .{ .format = .short };
    try std.testing.expect(std.meta.eql(result.success, expected));
}

test "enum arg" {
    const Format = enum {
        long,
        short,
    };
    const TestConfig = struct { format: Format = .short };
    const result = parse(TestConfig, &.{ "--format", "long" }, test_options);
    const expected: TestConfig = .{ .format = .long };
    try std.testing.expect(std.meta.eql(result.success, expected));
}

test "invalid enum arg" {
    const Format = enum {
        long,
        short,
    };
    const TestConfig = struct { format: Format = .short };
    const result = parse(TestConfig, &.{ "--format", "medium" }, test_options);
    const expected: ParseErrorContext = ParseErrorContext.init(ParseError.InvalidValue, "medium");
    try std.testing.expect(std.meta.eql(result.failure, expected));
}

test "default int" {
    const TestConfig = struct { num: i32 = 0 };
    const result = parse(TestConfig, &.{}, test_options);
    const expected: TestConfig = .{ .num = 0 };
    try std.testing.expect(std.meta.eql(result.success, expected));
}

test "default uint" {
    const TestConfig = struct { num: u16 = 10 };
    const result = parse(TestConfig, &.{}, test_options);
    const expected: TestConfig = .{ .num = 10 };
    try std.testing.expect(std.meta.eql(result.success, expected));
}

test "int arg" {
    const TestConfig = struct { num: i32 = 0 };
    const result = parse(TestConfig, &.{ "--num", "1" }, test_options);
    const expected: TestConfig = .{ .num = 1 };
    try std.testing.expect(std.meta.eql(result.success, expected));
}

test "invalid uint" {
    const TestConfig = struct { num: u32 = 0 };
    const result = parse(TestConfig, &.{ "--num", "-1" }, test_options);
    const expected: ParseErrorContext = ParseErrorContext.init(ParseError.InvalidValue, "-1");
    try std.testing.expect(std.meta.eql(result.failure, expected));
}

test "invalid int" {
    const TestConfig = struct { num: i32 = 0 };
    const result = parse(TestConfig, &.{ "--num", "2.1" }, test_options);
    const expected: ParseErrorContext = ParseErrorContext.init(ParseError.InvalidValue, "2.1");
    try std.testing.expect(std.meta.eql(result.failure, expected));
}

test "default float" {
    const TestConfig = struct { num: f16 = 0.0 };
    const result = parse(TestConfig, &.{}, test_options);
    const expected: TestConfig = .{ .num = 0 };
    try std.testing.expect(std.meta.eql(result.success, expected));
}

test "float arg" {
    const TestConfig = struct { num: f32 = 0 };
    const result = parse(TestConfig, &.{ "--num", "1.12" }, test_options);
    const expected: TestConfig = .{ .num = 1.12 };
    try std.testing.expect(std.meta.eql(result.success, expected));
}

test "sci notation" {
    const TestConfig = struct { num: f32 = 0 };
    const result = parse(TestConfig, &.{ "--num", "1e-2" }, test_options);
    const expected: TestConfig = .{ .num = 0.01 };
    try std.testing.expect(std.meta.eql(result.success, expected));
}

test "invalid float" {
    const TestConfig = struct { num: f32 = 0 };
    const result = parse(TestConfig, &.{ "--num", "2.1x" }, test_options);
    const expected: ParseErrorContext = ParseErrorContext.init(ParseError.InvalidValue, "2.1x");
    try std.testing.expect(std.meta.eql(result.failure, expected));
}

test "empty list" {
    const TestConfig = struct { names: std.ArrayList(i16) };

    var result = parse(TestConfig, &.{}, test_options);
    if (result != .success) return error.ParseFailed;
    defer result.success.names.deinit(test_options.allocator);

    try std.testing.expect(result == .success);
    try std.testing.expectEqual(@as(usize, 0), result.success.names.items.len);
    try std.testing.expect(result.success.names.capacity == 0);
}

test "string list args" {
    const TestConfig = struct { names: std.ArrayList([]const u8) };

    var result = parse(TestConfig, &.{ "--names", "a", "-n", "b" }, test_options);
    if (result != .success) return error.TestUnexpectedFailure;
    defer result.success.names.deinit(test_options.allocator);

    try std.testing.expectEqualSlices([]const u8,&.{"a", "b"}, result.success.names.items);
}

test "int list args" {
    const TestConfig = struct { lines: std.ArrayList(i32) };

    var result = parse(TestConfig, &.{ "-l", "1", "-l", "2", "-l", "3" }, test_options);
    if (result != .success) return error.TestUnexpectedFailure;
    defer result.success.lines.deinit(test_options.allocator);

    try std.testing.expectEqualSlices(i32,&.{1, 2, 3}, result.success.lines.items);
}

test "invalid list item" {
    const TestConfig = struct { lines: std.ArrayList(i32) };

    var result = parse(TestConfig, &.{ "-l", "1.0" }, test_options);

    const expected: ParseErrorContext = ParseErrorContext.init(ParseError.InvalidValue, "1.0");
    try std.testing.expect(std.meta.eql(result.failure, expected));
}