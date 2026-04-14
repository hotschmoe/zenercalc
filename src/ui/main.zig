const std = @import("std");
const win32 = @import("win32.zig");
const gpu = @import("wgpu_backend.zig");

pub fn main() !void {
    std.debug.print("ZenerCalc UI -- wgpu + Win32\n", .{});

    var window = try win32.Window.create(
        1280,
        720,
        &[_:0]u16{ 'Z', 'e', 'n', 'e', 'r', 'C', 'a', 'l', 'c' },
        &wndProc,
    );
    std.debug.print("  window: {d}x{d}\n", .{ window.width, window.height });

    var renderer = try gpu.Renderer.init(
        window.hwnd,
        window.hinstance,
        window.width,
        window.height,
    );
    defer renderer.deinit();

    std.debug.print("  ready -- entering render loop\n", .{});

    while (window.processMessages()) {
        renderer.resize(window.width, window.height);
        renderer.render();
    }

    std.debug.print("  shutdown\n", .{});
}

fn wndProc(hwnd: win32.HWND, msg: win32.UINT, wparam: win32.WPARAM, lparam: win32.LPARAM) callconv(.winapi) win32.LRESULT {
    return switch (msg) {
        win32.WM_DESTROY => blk: {
            win32.PostQuitMessage(0);
            break :blk 0;
        },
        else => win32.DefWindowProcW(hwnd, msg, wparam, lparam),
    };
}
