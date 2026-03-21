const std = @import("std");
const comp = @import("root.zig");

/// A meaningful use case: A backup utility configuration
pub const Config = struct {
    /// The name of the backup job
    job_name: []const u8 = "default_backup",

    /// Compression level (1-9)
    compression: i32 = 5,

    /// Target environment
    mode: enum { dev, prod, staging } = .dev,

    /// A list of file paths to include in the backup
    /// This uses the ArrayList reflection we built!
    include_paths: std.ArrayList([]const u8),

    /// A list of specific port numbers to monitor
    monitor_ports: std.ArrayList(i32),
};

// Example CLI:
//  --job_name "Monthly_Docs" --compression 9 --mode prod --include_paths /var/log --include_paths /home/user --monitor_ports 80 --monitor_ports 443
pub fn main(init: std.process.Init) !void {
    const arena: std.mem.Allocator = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    const result = comp.parse(Config, args[1..], .{ .allocator = arena });
    switch (result) {
        .success => |cfg| {
            printConfig(cfg);
        },
        .failure => |fail| {
            std.debug.print("Parse Error: {s} for flag/value '{s}'\n", .{
                @errorName(fail.err),
                fail.arg
            });
        },
    }
}

fn printConfig(cfg: Config) void {
    std.log.info("\n--- Backup Configuration ---", .{});
    std.log.info("Job Name:    {s}", .{cfg.job_name});
    std.log.info("Compression: {d}", .{cfg.compression});
    std.log.info("Mode:        {s}", .{@tagName(cfg.mode)});

    std.log.info("Paths ({d}):", .{cfg.include_paths.items.len});
    for (cfg.include_paths.items) |path| {
        std.log.info("  - {s}", .{path});
    }

    std.log.info("Ports ({d}):", .{cfg.monitor_ports.items.len});
    for (cfg.monitor_ports.items) |port| {
        std.log.info("  - {d}", .{port});
    }
    std.log.info("---------------------------", .{});
}
