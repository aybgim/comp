# Comp: The type-driven CLI Parser for Zig

**Comp** is a high-performance, `comptime`-driven argument parser for Zig. Unlike traditional parsers that require you to manually define a schema to produce a generic object, Comp works **backwards**: you provide the **Target Type** (your configuration struct), and Comp automatically derives the CLI interface from it at compile-time.

---

## The Comp Philosophy: "Type-First" Parsing

Most existing parsers (like `clap` or `argparse`) follow a "Forward" approach:
1.  **Define**: You write code to describe every flag, type, and help string.
2.  **Parse**: The library returns an anonymous or generic object.
3.  **Map**: You manually copy those values into your actual internal `Config` struct.

**Comp flips this workflow:**
1.  **Provide**: You give Comp an existing Zig `struct` (even one from a **3rd-party library**).
2.  **Derive**: Comp inspects the fields, types, and default values using comptime reflection.
3.  **Populate**: Comp maps CLI arguments directly into an instance of that struct.

> **Crucially**: Because Comp targets arbitrary structs, you can populate configuration objects defined in external dependencies without wrapping them or writing tedious "glue" code.

---

## Key Features

* **Zero-Glue Integration**: Populate 3rd-party structs directly by passing the type to `comp.parse`.
* **Decoupled & Localized Help**: Help messages are not hard-coded into your data structures. They are provided via a separate `StaticStringMap`, allowing for easy **Internationalization (i18n)** and dynamic help content.
* **Automatic Short-Flag Derivation**: Short flags (like `-p` for `--port`) are generated automatically from field names, featuring `comptime` collision detection and manual overrides.
* **Smart Defaults**: Comp respects the default values already defined in your Zig struct fields.
* **Static & Safe**: Uses "Perfect Hashing" via `StaticStringMap` for $O(1)$ flag lookups with zero heap allocations for the map itself.

---

## Quick Start

### 1. The Target Struct
Define your data exactly how your application needs it. No special decorators or library-specific types are required.

```zig
const std = @import("std");

pub const Config = struct {
    job_name: []const u8 = "default_backup",
    compression: i32 = 5,
    mode: enum { dev, prod, staging } = .dev,
    include_paths: std.ArrayList([]const u8),
    monitor_ports: std.ArrayList(i32),
};
```

### 2. Configurable Options
Separate your CLI metadata from your data logic. This makes localizing your CLI as simple as swapping a `comptime` map.

```zig
const options: comp.ParseOptions = .{
    .help_description = "Backup utility v1.0",
    .help_messages = .initComptime(.{
        .{ "job_name", "The name of the backup job" },
        .{ "compression", "Compression level (1-9)" },
        .{ "mode", "Target environment" },
        .{ "include_paths", "File paths to include in the backup" },
        .{ "monitor_ports", "Specific port numbers to monitor" },
    }),
    .short_args = .initComptime(.{
        .{ "job_name", 'n' } // Override default '-j' with '-n'
    }),
};
```

### 3. Direct parsing

```zig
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
```



## Why Comp?

The core advantage of **Comp** is its alignment with the "Data-First" philosophy of modern Zig development. By treating your configuration struct as the source of truth, you eliminate the mismatch between your CLI's interface and your application's internal state.

| Feature | Traditional Parsers (Clap/Argparse) | Comp |
| :--- | :--- | :--- |
| **Direction** | **Forward**: Define Schema → Get Data | **Reverse**: Define Type → Get Schema |
| **3rd-Party Types** | Requires manual mapping or wrapper structs | Supported natively (populate any struct) |
| **Help Messages** | Usually hard-coded in the definition | Decoupled/Localized via external maps |
| **Boilerplate** | High (Redefining every field in a schema) | Minimal (Uses reflection on existing types) |
| **Logic** | Logic is tied to the parser's DSL | Logic is tied to your own Data Model |
| **Validation** | Manual or limited to parser features | Type-driven (Enums, Ints, Lists) |


## License

This project is licensed under the **MIT License** - see the [LICENSE](LICENSE) file for details.