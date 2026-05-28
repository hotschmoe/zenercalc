const std = @import("std");
const teak = @import("teak");

pub fn build(b: *std.Build) void {
    const target = blk: {
        var t = b.standardTargetOptions(.{});
        // Zig's native CPU detection on Windows ARM64 misses i8mm (FEAT_I8MM).
        // The Snapdragon X Elite (Oryon) supports it -- enable for native aarch64 builds.
        if (t.result.cpu.arch == .aarch64) {
            t.query.cpu_features_add.addFeature(@intFromEnum(std.Target.aarch64.Feature.i8mm));
            t.result.cpu.features.addFeature(@intFromEnum(std.Target.aarch64.Feature.i8mm));
        }
        break :blk t;
    };
    const optimize = b.standardOptimizeOption(.{});

    // --- Library module (importable as "zenercalc") ---

    const mod = b.addModule("zenercalc", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
    });

    // --- CLI executable ---

    const exe = b.addExecutable(.{
        .name = "zenercalc",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "zenercalc", .module = mod },
            },
        }),
    });
    b.installArtifact(exe);

    const run_step = b.step("run", "Run the CLI app");
    const run_cmd = b.addRunArtifact(exe);
    run_step.dependOn(&run_cmd.step);
    run_cmd.step.dependOn(b.getInstallStep());
    if (b.args) |args| run_cmd.addArgs(args);

    // --- Tests ---

    const mod_tests = b.addTest(.{ .root_module = mod });
    const exe_tests = b.addTest(.{ .root_module = exe.root_module });

    const test_step = b.step("test", "Run tests");
    test_step.dependOn(&b.addRunArtifact(mod_tests).step);
    test_step.dependOn(&b.addRunArtifact(exe_tests).step);

    // --- TEAK GUI executable (Win32 + wgpu) ---
    //
    // One helper call wires teak + platform + gpu modules, links
    // wgpu-native, and installs wgpu_native.dll alongside the binary.

    const ui_exe = b.addExecutable(.{
        .name = "zenercalc-ui",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/ui/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "zenercalc", .module = mod },
            },
        }),
    });
    teak.linkWin32Wgpu(b, ui_exe, .{});

    const install_ui = b.addInstallArtifact(ui_exe, .{});

    const ui_run = b.addRunArtifact(ui_exe);
    ui_run.step.dependOn(&install_ui.step);
    if (b.args) |args| ui_run.addArgs(args);

    const ui_step = b.step("ui", "Run ZenerCalc GUI (TEAK + wgpu + Win32)");
    ui_step.dependOn(&ui_run.step);
}
