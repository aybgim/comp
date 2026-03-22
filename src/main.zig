const std = @import("std");
const comp = @import("root.zig");

/// A meaningful use case: A backup utility configuration
pub const Config = struct {
    job_name: []const u8 = "default_backup",
    compression: i32 = 5,
    mode: enum { dev, prod, staging } = .dev,
    include_paths: std.ArrayList([]const u8),
    monitor_ports: std.ArrayList(i32),
};

const options: comp.ParseOptions = .{
    .arg_options = &.{
        .{
            .name = "job_name",
            .help = "The name of the backup job"
        },
        .{
            .name = "compression",
            .help = "Compression level (1-9)"
        },
        .{
            .name = "mode",
            .help = "Target environment"
        },
        .{
            .name = "include_paths",
            .help = "File paths to include in the backup"
        },
        .{
            .name = "monitor_ports",
            .help = "Specific port numbers to monitor"
        },
    }
};

// Example CLI:
//  --job_name "Monthly_Docs" --compression 9 --mode prod --include_paths /var/log --include_paths /home/user --monitor_ports 80 --monitor_ports 443
pub fn main(init: std.process.Init) !void {
    const arena: std.mem.Allocator = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    const result = comp.parse(Config, args[1..], options, arena);
    switch (result) {
        .success => |cfg| {
            printConfig(cfg);
        },
        .help => |h| {
            // Pass the function itself as a parameter!
            h.print(std.debug.print);
        },
        .failure => |fail| {
            std.debug.print("Parse Error: {s} for flag/value '{s}'\n", .{ @errorName(fail.err), fail.arg });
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
