//! ZenerCalc GUI host loop — Win32 + wgpu via TEAK.
//!
//! Standard TEAK host pattern (adapted from teak/examples/counter_greeter/
//! src/ui_main.zig, stripped of secondary-window + frame-diff bits since
//! the MVP doesn't need them yet):
//!
//!   poll input -> hit-test last frame -> dispatch Msg -> rebuild ->
//!   layout -> hover/focus transient -> build vertices -> render
//!
//! No per-frame diff/skip: we rebuild + re-upload every frame. With ~50
//! cmds for the MVP that's ~free, and it sidesteps the cmdsEqual ladder
//! breaking every time a new Cmd variant lands in TEAK.

const std = @import("std");
const teak = @import("teak");
const platform = @import("teak-platform-win32");
const gpu_native = @import("teak-gpu-native");
const App = @import("app.zig");

const Host = platform.Host;
const Gpu = gpu_native.Gpu;

comptime {
    teak.validateHost(Host);
    teak.validateGpu(Gpu);
}

const WINDOW_TITLE = "ZenerCalc - Wood Beam";
const WINDOW_W: u32 = 1100;
const WINDOW_H: u32 = 700;
const MAX_RECTS: usize = 512;

pub fn main() !void {
    var gpa_impl: std.heap.DebugAllocator(.{}) = .init;
    defer _ = gpa_impl.deinit();
    const gpa = gpa_impl.allocator();

    var host = try Host.init(WINDOW_TITLE, WINDOW_W, WINDOW_H);
    defer host.deinit();

    var gpu = try Gpu.init(host.nativeHandle(), WINDOW_W, WINDOW_H);
    defer gpu.deinit();

    const measurer = host.textMeasurer();

    const CmdBufT = teak.CmdBuffer(App.Msg);

    var model = App.initialModel();

    // Double-buffered command + rect store. Last frame's buffer drives
    // hit-test against the cursor that arrived this frame.
    var bufs: [2]CmdBufT = .{ CmdBufT.init(gpa), CmdBufT.init(gpa) };
    defer for (&bufs) |*b| b.deinit();

    var rects_store: [2][MAX_RECTS]teak.Rect = undefined;
    var rects_len: [2]usize = .{ 0, 0 };
    var current: u1 = 0;

    var verts: std.ArrayList(teak.Vertex) = .empty;
    defer verts.deinit(gpa);
    var text_draws: std.ArrayList(teak.TextDraw) = .empty;
    defer text_draws.deinit(gpa);
    var image_draws: std.ArrayList(teak.ImageDraw) = .empty;
    defer image_draws.deinit(gpa);

    var transient_state: teak.TransientState = .{};

    // Press tracking: mousedown arms the press_target on whatever was
    // under the cursor; mouseup fires the Msg only if the cursor is
    // still over the same widget. Drag-off cancels silently.
    var press_target: ?usize = null;

    std.debug.print("ZenerCalc UI running.\n", .{});

    while (!host.shouldClose()) {
        const input = host.pollInputs();
        if (host.shouldClose()) break;

        if (input.resized) gpu.resize(input.width, input.height);

        // ── 1. Hit-test against last frame's layout ──
        const prev = current;
        const prev_cmds = bufs[prev].cmds.items;
        const prev_rects = rects_store[prev][0..rects_len[prev]];
        const hover_under_mouse: ?usize = if (prev_cmds.len > 0)
            teak.hoverTest(prev_cmds, prev_rects, input.mouse_x, input.mouse_y)
        else
            null;

        if (input.mouse_down) press_target = hover_under_mouse;

        if (input.mouse_up) {
            if (press_target != null and hover_under_mouse == press_target) {
                if (teak.hitTest(prev_cmds, prev_rects, input.mouse_x, input.mouse_y)) |hit| {
                    if (hit.msg) |m| App.update(&model, m);
                }
            }
            press_target = null;
        }

        if (press_target != null and hover_under_mouse != press_target) {
            press_target = null;
        }

        // ── 2. Keyboard routing via Model.focused ──
        for (input.chars) |ch| {
            if (App.keyCharMsg(&model, ch)) |m| App.update(&model, m);
        }
        for (input.keys) |k| {
            if (App.keyNeedsClipboard(k)) {
                const clip = host.clipboard();
                switch (k) {
                    .ctrl_c => {
                        const sel = App.focusedSelection(&model);
                        if (sel.len > 0) clip.write(sel);
                    },
                    .ctrl_x => {
                        const sel = App.focusedSelection(&model);
                        if (sel.len > 0) {
                            clip.write(sel);
                            if (App.backspaceMsg(&model)) |bm| App.update(&model, bm);
                        }
                    },
                    .ctrl_v => {
                        const bytes = clip.read();
                        if (bytes.len > 0) {
                            if (App.pasteMsg(&model, bytes)) |pm| App.update(&model, pm);
                        }
                    },
                    else => {},
                }
            } else if (App.keySpecialMsg(&model, k)) |m| {
                App.update(&model, m);
            }
        }

        // ── 3. Build this frame into the other buffer ──
        current ^= 1;
        const cur = current;
        bufs[cur].reset();
        bufs[cur].theme = teak.Theme.dark_default;
        App.view(&model, &bufs[cur]);

        const cur_cmds = bufs[cur].cmds.items;
        if (cur_cmds.len > MAX_RECTS) @panic("Command buffer exceeded MAX_RECTS; raise the constant.");

        // ── 4. Layout ──
        teak.LayoutEngine.doLayout(
            rects_store[cur][0..cur_cmds.len],
            cur_cmds,
            @floatFromInt(input.width),
            @floatFromInt(input.height),
            measurer,
        );
        rects_len[cur] = cur_cmds.len;

        // ── 5. Transient (hover / press / focus / IME) ──
        transient_state.hover_index = teak.hoverTest(cur_cmds, rects_store[cur][0..cur_cmds.len], input.mouse_x, input.mouse_y);
        transient_state.press_index = press_target;
        transient_state.focus_index = focusIndexFor(cur_cmds, model.focused);
        transient_state.mouse_x = input.mouse_x;
        transient_state.mouse_y = input.mouse_y;
        transient_state.frame_counter +%= 1;
        const ime = host.imeState();
        transient_state.ime_active = ime.active;
        transient_state.ime_text = ime.text;
        transient_state.ime_cursor = ime.cursor;

        // ── 6. Build vertices + render ──
        teak.buildVertices(&verts, &text_draws, &image_draws, gpa, cur_cmds, rects_store[cur][0..cur_cmds.len], transient_state, measurer);
        gpu.uploadVertices(verts.items);
        gpu.uploadText(text_draws.items);
        gpu.uploadImages(image_draws.items);

        gpu.renderFrame(.{ 0.08, 0.08, 0.1, 1.0 });
    }

    std.debug.print("ZenerCalc UI exiting.\n", .{});
}

/// Map the focused field enum to the cmd-index of its text_input in this
/// frame's buffer. The view emits inputs in declaration order (span,
/// width, depth, dead, live), so the Nth text_input is field N.
fn focusIndexFor(cmds: []const teak.Cmd(App.Msg), focused: ?App.FocusField) ?usize {
    const f = focused orelse return null;
    const target: u8 = switch (f) {
        .span => 0,
        .width => 1,
        .depth => 2,
        .dead => 3,
        .live => 4,
    };
    var n: u8 = 0;
    for (cmds, 0..) |c, i| {
        if (c == .text_input) {
            if (n == target) return i;
            n += 1;
        }
    }
    return null;
}
