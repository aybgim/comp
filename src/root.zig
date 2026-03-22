//! By convention, root.zig is the root source file when making a package.
const std = @import("std");

const ArgOptions = struct { name: []const u8, help: []const u8 };

pub const ParseOptions = struct {
    list_initial_capacity: usize = 0,
    help_flags: []const []const u8 = &.{ "--help", "-h" },
    help_description: ?[]const u8 = null,
    help_messages: std.StaticStringMap([]const u8) = .initComptime(.{}),
    short_args: std.StaticStringMap(u8) = .initComptime(.{}),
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

pub fn HelpContext(comptime T: type, comptime options: ParseOptions) type {
    return struct {
        pub fn print(self: @This(), comptime print_fn: anytype) void {
            _ = self;
            if (options.help_description) |desc| {
                print_fn("{s}\n\n", .{desc});
            }
            print_fn("Usage: [options]\n", .{});
            inline for (std.meta.fields(T)) |field| {
                const short_char = options.short_args.get(field.name) orelse field.name[0];
                const help_text = options.help_messages.get(field.name) orelse "(No description)";
                print_fn("  -{c}, --{s:<15} {s}\n", .{ short_char, field.name, help_text });
            }
        }
    };
}

pub fn ParseResult(comptime T: type, comptime options: ParseOptions) type {
    return union(enum) {
        success: T,
        failure: ParseErrorContext,
        help: HelpContext(T, options),

        pub fn withSuccess(val: T) ParseResult(T, options) {
            return .{ .success = val };
        }

        pub fn withFailure(err: ParseError, arg: []const u8) ParseResult(T, options) {
            return .{ .failure = ParseErrorContext.init(err, arg) };
        }
    };
}

const Sentinel = std.math.maxInt(usize);

fn getArgMap(comptime T: type, comptime options: ParseOptions) std.StaticStringMap(usize) {
    const fields = std.meta.fields(T);
    const Entry = struct { []const u8, usize };

    const final_entries = comptime blk: {
        var entries: [fields.len * 2]Entry = undefined;
        var count: usize = 0;

        for (fields, 0..) |field, i| {
            // Long flags are always unique
            entries[count] = .{ "--" ++ field.name, i };
            count += 1;

            // Short flags need checking against existing entries
            const short_char = options.short_args.get(field.name) orelse field.name[0];
            const short_key = "-" ++ [_]u8{short_char};

            // Scan for short key collisions
            var collision_idx: ?usize = null;
            for (0..count) |j| {
                if (std.mem.eql(u8, entries[j][0], short_key)) {
                    collision_idx = j;
                    break;
                }
            }

            if (collision_idx) |idx| {
                // Collision found: mark as ambiguous
                entries[idx][1] = Sentinel;
            } else {
                // Unique short key: add to entries
                entries[count] = .{ short_key, i };
                count += 1;
            }
        }
        break :blk entries[0..count];
    };

    return std.StaticStringMap(usize).initComptime(final_entries);
}

pub fn parse(
    comptime T: type,
    args: []const []const u8,
    comptime options: ParseOptions,
    allocator: std.mem.Allocator,
) ParseResult(T, options) {
    const ResultType = ParseResult(T, options);

    const map = comptime getArgMap(T, options);
    const fields = std.meta.fields(T);
    var config: T = undefined;

    inline for (fields) |field| {
        if (comptime isArrayList(field.type)) {
            @field(config, field.name) = .{};
        }
    }

    errdefer cleanup(&config, allocator);

    // Initialize defaults
    inline for (fields) |field| {
        if (comptime isArrayList(field.type)) {
            @field(config, field.name) = field.type.initCapacity(allocator, options.list_initial_capacity) catch {
                return ResultType.withFailure(ParseError.InternalError, "Allocation failed");
            };
        } else if (field.default_value_ptr) |ptr| {
            const default_val: *const field.type = @ptrCast(@alignCast(ptr));
            @field(config, field.name) = default_val.*;
        }
    }

    // Override with CLI arguments
    var arg_idx: usize = 0;
    while (arg_idx < args.len) : (arg_idx += 1) {
        const arg = args[arg_idx];

        // Help Flag Detection ---
        inline for (options.help_flags) |h_flag| {
            if (std.mem.eql(u8, arg, h_flag)) {
                // If we detect help, we clean up any partial allocations
                cleanup(&config, allocator);
                return .help;
            }
        }

        // Standard Flag Matching ---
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
                        @field(config, field.name).append(allocator, value) catch {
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
    ParseOptions{}
else
    @compileError("test_options is only available in test builds");

const test_allocator = if (builtin.is_test)
    std.testing.allocator
else
    @compileError("test_allocator is only available in test builds");

test "empty config" {
    const TestConfig = struct {};
    const result = parse(TestConfig, &.{}, test_options, test_allocator);
    try std.testing.expect(std.meta.eql(result.success, TestConfig{}));
}

test "string field" {
    const TestConfig = struct { host: []const u8 };
    const result = parse(TestConfig, &.{ "--host", "aybgim.com" }, test_options, test_allocator);
    const expected: TestConfig = .{ .host = "aybgim.com" };
    try std.testing.expect(std.meta.eql(result.success, expected));
}

test "string default" {
    const TestConfig = struct { host: []const u8 = "localhost" };
    const result = parse(TestConfig, &.{}, test_options, test_allocator);
    const expected: TestConfig = .{ .host = "localhost" };
    try std.testing.expect(std.meta.eql(result.success, expected));
}

test "string default overwritten" {
    const TestConfig = struct { host: []const u8 = "localhost" };
    const result = parse(TestConfig, &.{ "--host", "aybgim.com" }, test_options, test_allocator);
    const expected: TestConfig = .{ .host = "aybgim.com" };
    try std.testing.expect(std.meta.eql(result.success, expected));
}

test "dangling argument" {
    const TestConfig = struct { host: []const u8 = "localhost" };
    const result = parse(TestConfig, &.{"--host"}, test_options, test_allocator);
    const expected: ParseErrorContext = ParseErrorContext.init(ParseError.DanglingArgument, "--host");
    try std.testing.expect(std.meta.eql(result.failure, expected));
}

test "invalid argument" {
    const TestConfig = struct {};
    const result = parse(TestConfig, &.{ "--invalid", "value" }, test_options, test_allocator);
    const expected: ParseErrorContext = ParseErrorContext.init(ParseError.InvalidArgument, "--invalid");
    try std.testing.expect(std.meta.eql(result.failure, expected));
}

test "short arg by default" {
    const TestConfig = struct { path: []const u8 };
    const result = parse(TestConfig, &.{ "-p", "/home" }, test_options, test_allocator);
    const expected: TestConfig = .{ .path = "/home" };
    try std.testing.expect(std.meta.eql(result.success, expected));
}

test "invalid short arg" {
    const TestConfig = struct {};
    const result = parse(TestConfig, &.{ "-i", "value" }, test_options, test_allocator);
    const expected: ParseErrorContext = ParseErrorContext.init(ParseError.InvalidArgument, "-i");
    try std.testing.expect(std.meta.eql(result.failure, expected));
}

test "short arg collision" {
    const TestConfig = struct { path: []const u8, port: i32 };
    const result = parse(TestConfig, &.{ "-p", "/home" }, test_options, test_allocator);
    const expected: ParseErrorContext = ParseErrorContext.init(ParseError.AmbiguousArgument, "-p");
    try std.testing.expect(std.meta.eql(result.failure, expected));
}

test "short arg in options" {
    const TestConfig = struct { job_name: []const u8 };
    const options: ParseOptions = .{ .short_args = .initComptime(.{.{ "job_name", 'n' }}) };
    const result = parse(TestConfig, &.{ "-n", "job" }, options, test_allocator);
    const expected: TestConfig = .{ .job_name = "job" };
    try std.testing.expect(std.meta.eql(result.success, expected));
}

test "boolean arg" {
    const TestConfig = struct { verbose: bool };
    const result = parse(TestConfig, &.{"-v"}, test_options, test_allocator);
    const expected: TestConfig = .{ .verbose = true };
    try std.testing.expect(std.meta.eql(result.success, expected));
}

test "boolean default" {
    const TestConfig = struct { verbose: bool = false };
    const result = parse(TestConfig, &.{}, test_options, test_allocator);
    const expected: TestConfig = .{ .verbose = false };
    try std.testing.expect(std.meta.eql(result.success, expected));
}

test "enum default" {
    const Format = enum {
        long,
        short,
    };
    const TestConfig = struct { format: Format = .short };
    const result = parse(TestConfig, &.{}, test_options, test_allocator);
    const expected: TestConfig = .{ .format = .short };
    try std.testing.expect(std.meta.eql(result.success, expected));
}

test "enum arg" {
    const Format = enum {
        long,
        short,
    };
    const TestConfig = struct { format: Format = .short };
    const result = parse(TestConfig, &.{ "--format", "long" }, test_options, test_allocator);
    const expected: TestConfig = .{ .format = .long };
    try std.testing.expect(std.meta.eql(result.success, expected));
}

test "invalid enum arg" {
    const Format = enum {
        long,
        short,
    };
    const TestConfig = struct { format: Format = .short };
    const result = parse(TestConfig, &.{ "--format", "medium" }, test_options, test_allocator);
    const expected: ParseErrorContext = ParseErrorContext.init(ParseError.InvalidValue, "medium");
    try std.testing.expect(std.meta.eql(result.failure, expected));
}

test "default int" {
    const TestConfig = struct { num: i32 = 0 };
    const result = parse(TestConfig, &.{}, test_options, test_allocator);
    const expected: TestConfig = .{ .num = 0 };
    try std.testing.expect(std.meta.eql(result.success, expected));
}

test "default uint" {
    const TestConfig = struct { num: u16 = 10 };
    const result = parse(TestConfig, &.{}, test_options, test_allocator);
    const expected: TestConfig = .{ .num = 10 };
    try std.testing.expect(std.meta.eql(result.success, expected));
}

test "int arg" {
    const TestConfig = struct { num: i32 = 0 };
    const result = parse(TestConfig, &.{ "--num", "1" }, test_options, test_allocator);
    const expected: TestConfig = .{ .num = 1 };
    try std.testing.expect(std.meta.eql(result.success, expected));
}

test "invalid uint" {
    const TestConfig = struct { num: u32 = 0 };
    const result = parse(TestConfig, &.{ "--num", "-1" }, test_options, test_allocator);
    const expected: ParseErrorContext = ParseErrorContext.init(ParseError.InvalidValue, "-1");
    try std.testing.expect(std.meta.eql(result.failure, expected));
}

test "invalid int" {
    const TestConfig = struct { num: i32 = 0 };
    const result = parse(TestConfig, &.{ "--num", "2.1" }, test_options, test_allocator);
    const expected: ParseErrorContext = ParseErrorContext.init(ParseError.InvalidValue, "2.1");
    try std.testing.expect(std.meta.eql(result.failure, expected));
}

test "default float" {
    const TestConfig = struct { num: f16 = 0.0 };
    const result = parse(TestConfig, &.{}, test_options, test_allocator);
    const expected: TestConfig = .{ .num = 0 };
    try std.testing.expect(std.meta.eql(result.success, expected));
}

test "float arg" {
    const TestConfig = struct { num: f32 = 0 };
    const result = parse(TestConfig, &.{ "--num", "1.12" }, test_options, test_allocator);
    const expected: TestConfig = .{ .num = 1.12 };
    try std.testing.expect(std.meta.eql(result.success, expected));
}

test "sci notation" {
    const TestConfig = struct { num: f32 = 0 };
    const result = parse(TestConfig, &.{ "--num", "1e-2" }, test_options, test_allocator);
    const expected: TestConfig = .{ .num = 0.01 };
    try std.testing.expect(std.meta.eql(result.success, expected));
}

test "invalid float" {
    const TestConfig = struct { num: f32 = 0 };
    const result = parse(TestConfig, &.{ "--num", "2.1x" }, test_options, test_allocator);
    const expected: ParseErrorContext = ParseErrorContext.init(ParseError.InvalidValue, "2.1x");
    try std.testing.expect(std.meta.eql(result.failure, expected));
}

test "empty list" {
    const TestConfig = struct { names: std.ArrayList(i16) };

    var result = parse(TestConfig, &.{}, test_options, test_allocator);
    if (result != .success) return error.ParseFailed;
    defer result.success.names.deinit(test_allocator);

    try std.testing.expect(result == .success);
    try std.testing.expectEqual(@as(usize, 0), result.success.names.items.len);
    try std.testing.expect(result.success.names.capacity == 0);
}

test "string list args" {
    const TestConfig = struct { names: std.ArrayList([]const u8) };

    var result = parse(TestConfig, &.{ "--names", "a", "-n", "b" }, test_options, test_allocator);
    if (result != .success) return error.TestUnexpectedFailure;
    defer result.success.names.deinit(test_allocator);

    try std.testing.expectEqualSlices([]const u8, &.{ "a", "b" }, result.success.names.items);
}

test "int list args" {
    const TestConfig = struct { lines: std.ArrayList(i32) };

    var result = parse(TestConfig, &.{ "-l", "1", "-l", "2", "-l", "3" }, test_options, test_allocator);
    if (result != .success) return error.TestUnexpectedFailure;
    defer result.success.lines.deinit(test_allocator);

    try std.testing.expectEqualSlices(i32, &.{ 1, 2, 3 }, result.success.lines.items);
}

test "invalid list item" {
    const TestConfig = struct { lines: std.ArrayList(i32) };

    var result = parse(TestConfig, &.{ "-l", "1.0" }, test_options, test_allocator);

    const expected: ParseErrorContext = ParseErrorContext.init(ParseError.InvalidValue, "1.0");
    try std.testing.expect(std.meta.eql(result.failure, expected));
}

test "help" {
    const TestConfig = struct {};
    const result = parse(TestConfig, &.{"--help"}, test_options, test_allocator);
    try std.testing.expect(std.meta.activeTag(result) == .help);
}

test "help short" {
    const TestConfig = struct {};
    const result = parse(TestConfig, &.{"-h"}, test_options, test_allocator);
    try std.testing.expect(std.meta.activeTag(result) == .help);
}

test "aide" {
    const TestConfig = struct {};
    const options: ParseOptions = .{ .help_flags = &.{"--aide"} };
    const result = parse(TestConfig, &.{"--aide"}, options, test_allocator);
    try std.testing.expect(std.meta.activeTag(result) == .help);
}

test "help message" {
    const TestConfig = struct { port: i32 };
    const options: ParseOptions = .{ .help_messages = .initComptime(.{.{ "port", "port number" }}) };
    const result = parse(TestConfig, &.{"-h"}, options, test_allocator);
    try std.testing.expect(std.meta.activeTag(result) == .help);

    result.help.print(std.log.info);

    var help_str = try std.ArrayList(u8).initCapacity(test_allocator, 5);
    defer help_str.deinit(test_allocator);

    const StringBuilder = struct {
        // A static pointer to our runtime list
        var target_list: *std.ArrayList(u8) = undefined;

        pub fn append(comptime fmt: []const u8, args: anytype) void {
            const s = std.fmt.allocPrint(test_allocator, fmt, args) catch unreachable;
            defer test_allocator.free(s);
            target_list.appendSlice(test_allocator, s) catch unreachable;
        }
    };
    StringBuilder.target_list = &help_str;
    result.help.print(StringBuilder.append);

    try std.testing.expect(std.mem.indexOf(u8, help_str.items, "--port") != null);
    try std.testing.expect(std.mem.indexOf(u8, help_str.items, "port number") != null);
}
