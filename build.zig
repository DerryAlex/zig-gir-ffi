const std = @import("std");
const Translator = @import("translate_c").Translator;

pub fn getVersion() !std.SemanticVersion {
    const zon = @import("build.zig.zon");
    return try .parse(zon.version);
}

pub fn build(b: *std.Build) !void {
    const optimize = b.standardOptimizeOption(.{});
    const target = b.standardTargetOptions(.{});

    // Options
    const options = b.addOptions();
    options.addOption(std.SemanticVersion, "version", try getVersion());
    const has_gir_backend = b.option(bool, "gir", "Gir backend") orelse true;
    options.addOption(bool, "has_gir", has_gir_backend);
    const has_typelib_backend = b.option(bool, "typelib", "Typelib backend") orelse true;
    options.addOption(bool, "has_typelib", has_typelib_backend);

    // Check step
    const root_module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .optimize = optimize,
        .target = target,
    });
    const exe_check = b.addExecutable(.{
        .name = "main",
        .root_module = root_module,
    });
    exe_check.root_module.addOptions("options", options);

    const check = b.step("check", "Check if compiles");
    check.dependOn(&exe_check.step);

    // Install step
    const exe = b.addExecutable(.{
        .name = "main",
        .root_module = root_module,
    });
    exe.root_module.addOptions("options", options);
    if (has_typelib_backend) {
        exe.root_module.link_libc = true;
        exe.root_module.linkSystemLibrary("girepository-2.0", .{});
    }

    b.installArtifact(exe);

    // Run step
    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addArgs(&.{ "-I", "data/gir" });
    run_cmd.addArgs(&.{ "-I", "data/typelib" });
    run_cmd.addPassthruArgs();

    const run_step = b.step("run", "Run the app");
    run_step.dependOn(&run_cmd.step);

    // ABI check step
    const translate_c = b.dependency("translate_c", .{});
    const translated_c = Translator.init(translate_c, .{
        .name = "gtk_abi",
        .c_source_file = b.path("test/abi/c.h"),
        .target = target,
        .optimize = optimize,
        .link_system_libs = &.{
            .{ .name = "gtk4" },
        },
    });

    const abi_generate_cmd = b.addRunArtifact(exe);
    abi_generate_cmd.addArgs(&.{
        "-I",         "data/gir",
        "-I",         "data/typelib",
        "-o",         "test/abi/generated",
        "--emit-abi",
    });
    abi_generate_cmd.addPassthruArgs();

    const abi_test_module = b.createModule(.{
        .root_source_file = b.path("test/abi/root.zig"),
        .optimize = optimize,
        .target = target,
        .link_libc = true,
        .strip = true,
    });
    abi_test_module.addImport("c", translated_c.mod);
    const abi_filter = b.option([]const u8, "abi-filter", "Only run ABI tests containing this text");
    const abi_filters: []const []const u8 = if (abi_filter) |filter| &.{filter} else &.{};
    const abi_test = b.addTest(.{
        .name = "abi-check",
        .root_module = abi_test_module,
        .filters = abi_filters,
    });
    abi_test.step.dependOn(&abi_generate_cmd.step);
    const run_abi_test = b.addRunArtifact(abi_test);

    const abi_check_step = b.step("abi-check", "Check generated bindings against the C ABI");
    abi_check_step.dependOn(&run_abi_test.step);

    // Dist step
    const run_tar = b.addSystemCommand(&.{ "tar", "cahf" });
    run_tar.addArgs(&.{ "gi.tar.gz", "gi" });
    run_tar.step.dependOn(run_step);

    const dist_step = b.step("dist", "Generate release archive");
    dist_step.dependOn(&run_tar.step);
}
