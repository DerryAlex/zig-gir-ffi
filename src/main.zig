const std = @import("std");
pub const options = @import("options");
const assert = std.debug.assert;
const fatal = std.process.fatal;
const Io = std.Io;
const CliOptions = @import("CliOptions.zig");
const gi = @import("gi.zig");
const fmt = @import("fmt.zig");

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    const arena = init.arena.allocator();
    const io = init.io;

    const args = try init.minimal.args.toSlice(arena);
    const cli_options: CliOptions = try .parse(io, arena, args);

    if (cli_options.help) {
        try CliOptions.printUsage(io, args[0]);
        return;
    }
    if (cli_options.version) {
        try CliOptions.printVersion(io, options.version);
        return;
    }
    const load_namespaces: []const CliOptions.Namespace = if (cli_options.namespaces.len == 0)
        &.{.{ .name = "Gtk" }}
    else
        cli_options.namespaces;

    var repository: gi.Repository = .init(allocator, .chain(.debug(.gir), .debug(.typelib)));
    defer repository.deinit();
    for (cli_options.include_dirs) |dir| {
        try repository.appendSearchPath(dir);
    }
    for (load_namespaces) |ns| {
        repository.load(io, ns.name, ns.version) catch |err| {
            std.log.err("{t}", .{err});
        };
    }
    if (repository.namespaces.count() == 0) fatal("no namespace loaded", .{});

    const cwd = Io.Dir.cwd();
    const output_dir = try openDirCreate(cwd, io, cli_options.output_dir, .{});
    defer output_dir.close(io);
    const binding_dir = try openDirCreate(output_dir, io, "binding", .{ .iterate = true });
    defer binding_dir.close(io);

    var buffer: [4096]u8 = undefined;
    const namespaces = repository.namespaces.values();
    for (namespaces) |*ns| {
        const file_name = try std.mem.concat(allocator, u8, &.{ ns.name, ".zig" });
        defer allocator.free(file_name);
        const file = try binding_dir.createFile(io, file_name, .{});
        defer file.close(io);
        std.log.info("[Start] {s}", .{file_name});
        var writer = file.writer(io, &buffer);
        try writer.interface.writeAll("const std = @import(\"std\");\n");
        try writer.interface.writeAll("const core = @import(\"core.zig\");\n");
        for (ns.dependencies.items) |dep| try writer.interface.print("const {s} = @import(\"{s}.zig\");\n", .{ dep, dep });
        if (cli_options.emit_abi) try writer.interface.writeAll("const c = @import(\"c\");\n");
        try writer.interface.print("const {s} = @This();\n", .{ns.name});
        for (ns.infos.items) |*info| try writer.interface.print("{f}", .{info});
        if (cli_options.emit_abi) {
            for (ns.infos.items) |*info| try writeAbiTests(&writer.interface, info);
        }
        try writer.interface.flush();
        std.log.info("[Done] {s}", .{file_name});
    }

    // copy manual files
    const manual_dir = try cwd.openDir(io, cli_options.manual_dir, .{ .iterate = true });
    defer manual_dir.close(io);
    try copyDir(manual_dir, output_dir, io);

    // gi.zig
    {
        const file = try output_dir.createFile(io, "gi.zig", .{});
        defer file.close(io);
        var writer = file.writer(io, &buffer);
        var binding_iter = binding_dir.iterate();
        while (binding_iter.next(io)) |_entry| {
            if (_entry == null) break;
            const entry = _entry.?;
            if (entry.kind == .file and std.mem.endsWith(u8, entry.name, ".zig")) {
                const name = entry.name[0 .. entry.name.len - 4];
                try writer.interface.print("pub const {s} = @import(\"binding/{s}.zig\");\n", .{ name, name });
            }
        } else |err| {
            return err;
        }
        try writer.interface.flush();
    }

    var fmt_argv: std.ArrayList([]const u8) = try .initCapacity(allocator, 2);
    fmt_argv.appendSliceAssumeCapacity(&.{ "zig", "fmt" });
    defer {
        for (fmt_argv.items[2..]) |arg| allocator.free(arg);
        fmt_argv.deinit(allocator);
    }
    for (namespaces) |ns| {
        const file_name = try std.mem.concat(allocator, u8, &.{ ns.name, ".zig" });
        try fmt_argv.append(allocator, file_name);
    }
    var fmt_process = try std.process.spawn(io, .{
        .argv = fmt_argv.items,
        .cwd = .{ .dir = binding_dir },
        .stdout = .ignore,
    });
    const term = try fmt_process.wait(io);
    assert(term.exited == 0);
}

fn openDirCreate(dir: Io.Dir, io: Io, sub_path: []const u8, open_options: Io.Dir.OpenOptions) !Io.Dir {
    return dir.openDir(io, sub_path, open_options) catch |err| switch (err) {
        error.FileNotFound => blk: {
            try dir.createDir(io, sub_path, .default_dir);
            break :blk try dir.openDir(io, sub_path, open_options);
        },
        else => return err,
    };
}

fn writeAbiTests(writer: *Io.Writer, info: *gi.Info) Io.Writer.Error!void {
    switch (info.*) {
        .function => |*function| try writeAbiTest(writer, function),
        .@"enum" => |*enum_info| {
            try writeMethodAbiTests(writer, enum_info.methods.items);
        },
        .flags => |*flags| {
            try writeMethodAbiTests(writer, flags.base.methods.items);
        },
        .interface => |*interface| {
            try writeMethodAbiTests(writer, interface.methods.items);
        },
        .object => |*object| {
            try writeMethodAbiTests(writer, object.methods.items);
        },
        .@"struct" => |*struct_info| {
            try writeMethodAbiTests(writer, struct_info.methods.items);
        },
        .@"union" => |*union_info| {
            try writeMethodAbiTests(writer, union_info.methods.items);
        },
        else => {},
    }
}

fn writeMethodAbiTests(
    writer: *Io.Writer,
    methods: []gi.Function,
) Io.Writer.Error!void {
    for (methods) |*method| try writeAbiTest(writer, method);
}

fn writeAbiTest(writer: *Io.Writer, function: *gi.Function) Io.Writer.Error!void {
    const callable = &function.callable;
    const symbol = callable.symbol orelse return;
    const is_method = callable.is_method;
    const has_va_args = callable.args.items.len > 0 and callable.args.items[callable.args.items.len - 1].type_info.?.tag == .va_args;
    const param_count = callable.args.items.len - @intFromBool(has_va_args) + @intFromBool(is_method) + @intFromBool(callable.can_throw_gerror);

    try writer.print(
        \\test "{s}" {{
        \\    if (comptime @hasDecl(c, "{s}")) {{
        \\        const cFn = @TypeOf(c.{s});
        \\        try core.expectAbiFunction(cFn, {}, {});
        \\        try core.expectAbiCompatible(
        \\            core.abiFunctionReturnType(cFn),
    , .{
        symbol,
        symbol,
        symbol,
        param_count,
        has_va_args,
    });

    try writer.print("            {f},\n", .{fmt.AbiTypeFormatter{
        .type = callable.return_type.?,
        .mutable = true,
        .nullable = callable.may_return_null or callable.return_type.?.tag == .glist or callable.return_type.?.tag == .gslist,
    }});
    try writer.writeAll("        );\n");

    var param_index: usize = 0;
    if (is_method) {
        try writer.print(
            "        try core.expectAbiCompatible(core.abiFunctionParamType(cFn, {d}), ?*anyopaque);\n",
            .{param_index},
        );
        param_index += 1;
    }
    for (callable.args.items) |*arg| {
        const arg_type = arg.type_info.?;
        if (arg_type.tag == .va_args) continue;

        try writer.print(
            "        try core.expectAbiCompatible(core.abiFunctionParamType(cFn, {d}), ",
            .{param_index},
        );
        try writer.print("{f}", .{fmt.AbiTypeFormatter{
            .type = arg_type,
            .mutable = arg.direction != .in,
            .nullable = arg.may_be_null,
        }});
        try writer.writeAll(");\n");
        param_index += 1;
    }
    if (callable.can_throw_gerror) {
        try writer.print(
            "        try core.expectAbiCompatible(core.abiFunctionParamType(cFn, {d}), ?*?*anyopaque);\n",
            .{param_index},
        );
        param_index += 1;
    }
    std.debug.assert(param_index == param_count);
    try writer.writeAll(
        \\    } else {
        \\        return error.SkipZigTest;
        \\    }
        \\}
        \\
    );
}

fn copyDir(source_dir: Io.Dir, dest_dir: Io.Dir, io: Io) !void {
    var iter = source_dir.iterate();
    while (iter.next(io)) |_entry| {
        if (_entry == null) break;
        const entry = _entry.?;
        switch (entry.kind) {
            .file => {
                try source_dir.copyFile(entry.name, dest_dir, entry.name, io, .{});
            },
            .directory => {
                dest_dir.createDir(io, entry.name, .default_dir) catch {};
                const sub_dest_dir = try dest_dir.openDir(io, entry.name, .{});
                const sub_source_dir = try source_dir.openDir(io, entry.name, .{ .iterate = true });
                try copyDir(sub_source_dir, sub_dest_dir, io);
            },
            else => {
                std.log.debug("copyDir: unhandled file {s} of type {}", .{ entry.name, entry.kind });
            },
        }
    } else |err| {
        return err;
    }
}
