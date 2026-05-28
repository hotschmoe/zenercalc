//! ZenerCalc TEAK app: wood beam calculator (MVP).
//!
//! Composes 5 TextField(16) inputs (span, width, depth, dead, live)
//! with AppLevel state (focus + last_outputs + last_error). The
//! Compute Msg parses each field, calls wood_beam.compute, and
//! stashes the Outputs in the Model for the next view pass.
//!
//! MVP scope:
//!   - Hard-coded material: DF-L No.2 sawn lumber
//!   - Hard-coded NDS factor inputs: dry / normal temp / no incising /
//!     single member / compression edge braced / L/360 LL / L/240 TL
//!   - No point loads, no diagram rendering, no material picker
//!
//! Phase 2 will add the material picker; Phase 3 the factor inputs;
//! Phase 4 the diagram (needs a TEAK canvas/line-chart widget — see
//! TEAK issue tracker).

const std = @import("std");
const teak = @import("teak");
const zenercalc = @import("zenercalc");

const wood_beam = zenercalc.wood_beam;

const TF = teak.TextField(16);

pub const FocusField = enum { span, width, depth, dead, live };

/// UI-side parse / validation error. Distinct from wood_beam.ComputeError
/// so we can attribute parse failures to the specific input field.
pub const UiError = enum {
    none,
    invalid_span,
    invalid_width,
    invalid_depth,
    invalid_dead,
    invalid_live,
    no_loads,
    invalid_section,
    material_not_found,
};

const AppLevel = struct {
    focused: ?FocusField = null,
    last_outputs: ?wood_beam.Outputs = null,
    last_error: UiError = .none,

    pub const Msg = union(enum) {
        focus_set: FocusField,
        focus_clear,
        compute,
    };

    pub fn update(model: anytype, msg: @This().Msg) void {
        switch (msg) {
            .focus_set => |f| model.focused = f,
            .focus_clear => model.focused = null,
            .compute => doCompute(model),
        }
    }
};

const Composed = teak.Components(.{
    .span = TF,
    .width = TF,
    .depth = TF,
    .dead = TF,
    .live = TF,
}, AppLevel);

pub const Model = Composed.Model;
pub const Msg = Composed.Msg;
pub const update = Composed.update;

// ── Defaults ──────────────────────────────────────────────────────
//
// 2x10 DF-L No.2 floor joist fixture (tests/conformance/wood_beam_enercalc.json
// case 1). Pre-fills the form so the user can click Compute immediately
// and see a known-good result.

pub fn initialModel() Model {
    var m: Model = .{};
    seedField(&m.span, "12");
    seedField(&m.width, "1.5");
    seedField(&m.depth, "9.25");
    seedField(&m.dead, "15");
    seedField(&m.live, "40");
    return m;
}

fn seedField(f: *TF.Model, s: []const u8) void {
    @memcpy(f.buffer[0..s.len], s);
    f.len = s.len;
    f.cursor = s.len;
}

// ── Compute pipeline ──────────────────────────────────────────────

fn parseF64(buf: []const u8) ?f64 {
    if (buf.len == 0) return null;
    return std.fmt.parseFloat(f64, buf) catch null;
}

fn doCompute(model: anytype) void {
    const span = parseF64(model.span.content()) orelse return setErr(model, .invalid_span);
    const width = parseF64(model.width.content()) orelse return setErr(model, .invalid_width);
    const depth = parseF64(model.depth.content()) orelse return setErr(model, .invalid_depth);
    const dead = parseF64(model.dead.content()) orelse return setErr(model, .invalid_dead);
    const live = parseF64(model.live.content()) orelse return setErr(model, .invalid_live);

    const inputs = wood_beam.Inputs{
        .span_ft = span,
        .width_in = width,
        .depth_in = depth,
        .material = .{ .sawn_lumber = .{ .species = .douglas_fir_larch, .grade = .no2 } },
        .dead_load_plf = dead,
        .live_load_plf = live,
        // All other fields take their defaults (see wood_beam.Inputs).
    };

    const out = wood_beam.compute(inputs) catch |err| {
        return setErr(model, switch (err) {
            error.InvalidSpan => .invalid_span,
            error.InvalidSection => .invalid_section,
            error.MaterialNotFound => .material_not_found,
            error.NoLoads => .no_loads,
        });
    };
    model.last_outputs = out;
    model.last_error = .none;
}

fn setErr(model: anytype, err: UiError) void {
    model.last_outputs = null;
    model.last_error = err;
}

// ── View ──────────────────────────────────────────────────────────

pub fn view(m: *const Model, cb: anytype) void {
    cb.pushGroup(.{ .direction = .vertical, .padding = 16, .gap = 12 });

    cb.heading("ZenerCalc - Wood Beam");
    cb.textMuted("DF-L No.2 sawn lumber, simple span, NDS 2018 ASD. Defaults: dry / normal / single member / L/360 LL / L/240 TL.");
    cb.divider();

    // Two-column: inputs left, results right.
    cb.pushGroup(.{ .direction = .horizontal, .padding = 0, .gap = 24 });

    // ── Inputs column ──
    cb.pushGroup(.{ .direction = .vertical, .padding = 0, .gap = 8, .flex = 1 });
    cb.heading("Inputs");
    fieldRow(cb, &m.span, Msg{ .focus_set = .span }, "Span", "ft");
    fieldRow(cb, &m.width, Msg{ .focus_set = .width }, "Width", "in");
    fieldRow(cb, &m.depth, Msg{ .focus_set = .depth }, "Depth", "in");
    fieldRow(cb, &m.dead, Msg{ .focus_set = .dead }, "Dead load", "plf");
    fieldRow(cb, &m.live, Msg{ .focus_set = .live }, "Live load", "plf");
    cb.button(Msg{ .compute = {} }, "Compute");
    cb.popGroup();

    // ── Results column ──
    cb.pushGroup(.{ .direction = .vertical, .padding = 12, .gap = 6, .flex = 1, .bg = cb.theme.panel_bg });
    cb.heading("Results");
    if (m.last_error != .none) {
        cb.text(errorMessage(m.last_error));
    } else if (m.last_outputs) |*out| {
        renderResults(cb, out);
    } else {
        cb.textMuted("Enter values and click Compute.");
    }
    cb.popGroup();

    cb.popGroup(); // h-split
    cb.popGroup(); // root
}

fn fieldRow(cb: anytype, field: *const TF.Model, focus_msg: Msg, label: []const u8, units: []const u8) void {
    cb.pushFormRow(.{ .label = label, .units = units });
    cb.textInputSelected(focus_msg, field.content(), field.cursor, field.selection_anchor, cb.theme.text_input);
    cb.popFormRow();
}

fn renderResults(cb: anytype, out: *const wood_beam.Outputs) void {
    const a = cb.arena.allocator();

    const status_text = if (out.overall_status == .pass) "PASS" else "FAIL";
    cb.heading(status_text);

    cb.text(fmt(a, "Governing combo: {s}  ({d:.1} plf, duration {s})", .{
        out.governingComboName(),
        out.governing_total_plf,
        @tagName(out.governing_load_duration),
    }));

    cb.divider();

    cb.text(fmt(a, "Section: A={d:.2} in^2  S={d:.2} in^3  I={d:.2} in^4", .{
        out.area_in2, out.section_modulus_in3, out.moment_of_inertia_in4,
    }));
    cb.text(fmt(a, "Self weight: {d:.2} plf", .{out.self_weight_plf}));

    cb.divider();

    cb.text(fmt(a, "Fb' = {d:.0} psi   Fv' = {d:.0} psi   E' = {d:.0} psi", .{
        out.adjusted.fb_prime, out.adjusted.fv_prime, out.adjusted.e_prime,
    }));
    cb.text(fmt(a, "C_D={d:.2}  C_F={d:.2}  C_r={d:.2}  C_L={d:.2}", .{
        out.adjusted.c_d, out.adjusted.c_f, out.adjusted.c_r, out.adjusted.c_l,
    }));

    cb.divider();

    cb.text(fmt(a, "Max moment: {d:.0} ft-lb", .{out.max_moment_ft_lb}));
    cb.text(fmt(a, "Max shear:  {d:.0} lb", .{out.max_shear_lb}));
    cb.text(fmt(a, "Reactions:  {d:.0} / {d:.0} lb", .{ out.reaction_left_lb, out.reaction_right_lb }));
    cb.text(fmt(a, "Deflection: LL {d:.3} in   TL {d:.3} in", .{ out.max_deflection_ll_in, out.max_deflection_total_in }));
    cb.text(fmt(a, "Stress:     fb {d:.0} psi   fv {d:.1} psi", .{ out.fb_actual, out.fv_actual }));

    cb.divider();

    cb.text(fmt(a, "Bending DCR:   {d:.3}  [{s}]", .{ out.dcr_bending, statusStr(out.bending_status) }));
    cb.text(fmt(a, "Shear DCR:     {d:.3}  [{s}]", .{ out.dcr_shear, statusStr(out.shear_status) }));
    cb.text(fmt(a, "Defl LL DCR:   {d:.3}  [{s}]", .{ out.dcr_deflection_ll, statusStr(out.deflection_ll_status) }));
    cb.text(fmt(a, "Defl TL DCR:   {d:.3}  [{s}]", .{ out.dcr_deflection_tl, statusStr(out.deflection_tl_status) }));
}

/// Format with arena fallback. Allocation failure inside view should
/// not crash the UI; emit a placeholder so the frame still renders.
fn fmt(a: std.mem.Allocator, comptime f: []const u8, args: anytype) []const u8 {
    return std.fmt.allocPrint(a, f, args) catch "(fmt failed)";
}

fn statusStr(s: wood_beam.CheckStatus) []const u8 {
    return switch (s) {
        .pass => "OK",
        .fail => "OVERSTRESSED",
    };
}

fn errorMessage(e: UiError) []const u8 {
    return switch (e) {
        .none => "",
        .invalid_span => "Invalid span: enter a positive number (ft).",
        .invalid_width => "Invalid width: enter a positive number (in).",
        .invalid_depth => "Invalid depth: enter a positive number (in).",
        .invalid_dead => "Invalid dead load: enter a number (plf).",
        .invalid_live => "Invalid live load: enter a number (plf).",
        .no_loads => "No loads applied. Add a dead or live load.",
        .invalid_section => "Section dimensions must be positive.",
        .material_not_found => "Material lookup failed.",
    };
}

// ── Host-side key routing ─────────────────────────────────────────
//
// The host loop reads input.chars / input.keys each frame and asks
// the app where to send them based on Model.focused. None of this
// logic lives in update() — keeps the focus rules in one place.

pub fn keyCharMsg(m: *const Model, c: u8) ?Msg {
    const f = m.focused orelse return null;
    return switch (f) {
        .span => teak.textFieldChar(Msg, "span", c),
        .width => teak.textFieldChar(Msg, "width", c),
        .depth => teak.textFieldChar(Msg, "depth", c),
        .dead => teak.textFieldChar(Msg, "dead", c),
        .live => teak.textFieldChar(Msg, "live", c),
    };
}

pub fn keySpecialMsg(m: *const Model, key: teak.SpecialKey) ?Msg {
    const f = m.focused orelse return null;
    return switch (f) {
        .span => teak.textFieldSpecial(Msg, "span", key),
        .width => teak.textFieldSpecial(Msg, "width", key),
        .depth => teak.textFieldSpecial(Msg, "depth", key),
        .dead => teak.textFieldSpecial(Msg, "dead", key),
        .live => teak.textFieldSpecial(Msg, "live", key),
    };
}

pub fn keyNeedsClipboard(key: teak.SpecialKey) bool {
    return teak.keyNeedsClipboard(key);
}

pub fn focusedSelection(m: *const Model) []const u8 {
    const f = m.focused orelse return "";
    return switch (f) {
        .span => m.span.selectionText(),
        .width => m.width.selectionText(),
        .depth => m.depth.selectionText(),
        .dead => m.dead.selectionText(),
        .live => m.live.selectionText(),
    };
}

pub fn pasteMsg(m: *const Model, bytes: []const u8) ?Msg {
    const f = m.focused orelse return null;
    return switch (f) {
        .span => teak.textFieldReplaceSelection(Msg, "span", bytes),
        .width => teak.textFieldReplaceSelection(Msg, "width", bytes),
        .depth => teak.textFieldReplaceSelection(Msg, "depth", bytes),
        .dead => teak.textFieldReplaceSelection(Msg, "dead", bytes),
        .live => teak.textFieldReplaceSelection(Msg, "live", bytes),
    };
}

pub fn backspaceMsg(m: *const Model) ?Msg {
    const f = m.focused orelse return null;
    return switch (f) {
        .span => Msg{ .span = .backspace },
        .width => Msg{ .width = .backspace },
        .depth => Msg{ .depth = .backspace },
        .dead => Msg{ .dead = .backspace },
        .live => Msg{ .live = .backspace },
    };
}

// ── Tests ─────────────────────────────────────────────────────────

test "initialModel: defaults parse and compute to PASS" {
    var m = initialModel();
    doCompute(&m);
    try std.testing.expectEqual(UiError.none, m.last_error);
    try std.testing.expect(m.last_outputs != null);
    try std.testing.expectEqual(wood_beam.CheckStatus.pass, m.last_outputs.?.overall_status);
}

test "doCompute: invalid span sets error" {
    var m: Model = .{};
    // span is empty by default — parseF64 returns null.
    doCompute(&m);
    try std.testing.expectEqual(UiError.invalid_span, m.last_error);
    try std.testing.expect(m.last_outputs == null);
}

test "focus + char routing: typing into width field appends to width buffer" {
    var m: Model = .{};
    m.focused = .width;
    const msg = keyCharMsg(&m, '7') orelse return error.TestFailed;
    update(&m, msg);
    try std.testing.expectEqualStrings("7", m.width.content());
    try std.testing.expectEqualStrings("", m.span.content());
}
