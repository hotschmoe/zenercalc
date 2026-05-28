//! ZenerCalc TEAK app: wood beam calculator (MVP + point loads).
//!
//! Composes 5 base TextField(16) inputs (span, width, depth, dead, live)
//! plus a fixed-capacity list of up to 8 point loads. Each point load
//! owns two TextField(16) (P, a) and a cycling load_type button.
//!
//! Why not teak.ComponentList for the point-load list? ComponentList
//! routes child msgs into Child.update, which can't reach AppLevel
//! state (focused, last_outputs). Focus on a row-internal input would
//! need to round-trip through Child.update and then somehow notify
//! AppLevel. Doing it manually here is straightforward: keep
//! [8]PointLoadModel on AppLevel, expose a single `.point_text` Msg
//! that carries {idx, field, TextField.Msg}, and fan out in
//! AppLevel.update.
//!
//! MVP-of-3d scope:
//!   - Hard-coded material: DF-L No.2 sawn lumber
//!   - Hard-coded NDS factor inputs: dry / normal / single member / L/360 / L/240
//!   - Distributed loads + up to 8 point loads
//!   - Load type per point load cycles via button (no dropdown in TEAK yet)
//!
//! Later phases: 3b material picker, 3c factor inputs, 3e diagrams.

const std = @import("std");
const teak = @import("teak");
const zenercalc = @import("zenercalc");

const wood_beam = zenercalc.wood_beam;
const loads_mod = zenercalc.loads;
const wood = zenercalc.wood;

const TF = teak.TextField(16);

pub const MaterialKind = enum { sawn_lumber, glulam };

pub const PointFieldKind = enum { p, a };

/// Where keyboard input is currently directed. Tagged union — the
/// indexed variants point into AppLevel.point_loads.
pub const FocusField = union(enum) {
    span,
    width,
    depth,
    dead,
    live,
    point_p: usize,
    point_a: usize,
};

pub const PointLoadModel = struct {
    p: TF.Model = .{},
    a: TF.Model = .{},
    load_type: loads_mod.LoadType = .live,
};

/// One generic Msg carries any text-edit op on any point-load field.
/// Saves the 16x4 explosion of per-field-per-op Msg variants we'd need
/// with the canonical Components(.{.point_p_0 = TF, ...}) approach.
pub const PointTextOp = struct {
    idx: usize,
    field: PointFieldKind,
    op: TF.Msg,
};

pub const UiError = enum {
    none,
    invalid_span,
    invalid_width,
    invalid_depth,
    invalid_dead,
    invalid_live,
    invalid_point_load_p,
    invalid_point_load_a,
    no_loads,
    invalid_section,
    material_not_found,
};

const AppLevel = struct {
    focused: ?FocusField = null,
    last_outputs: ?wood_beam.Outputs = null,
    last_error: UiError = .none,
    point_loads: [wood_beam.max_point_loads]PointLoadModel = [_]PointLoadModel{.{}} ** wood_beam.max_point_loads,
    point_load_count: u8 = 0,
    material_kind: MaterialKind = .sawn_lumber,
    species: wood.Species = .douglas_fir_larch,
    grade: wood.Grade = .no2,
    stress_class: wood.GlulamStressClass = .@"24F-1.8E",

    pub const Msg = union(enum) {
        focus_set: FocusField,
        focus_clear,
        compute,
        add_point_load,
        remove_point_load: usize,
        cycle_point_load_type: usize,
        point_text: PointTextOp,
        set_material_kind: MaterialKind,
        set_species: wood.Species,
        set_grade: wood.Grade,
        set_stress_class: wood.GlulamStressClass,
    };

    pub fn update(model: anytype, msg: @This().Msg) void {
        switch (msg) {
            .focus_set => |f| model.focused = f,
            .focus_clear => model.focused = null,
            .compute => doCompute(model),
            .set_material_kind => |k| model.material_kind = k,
            .set_species => |s| model.species = s,
            .set_grade => |g| model.grade = g,
            .set_stress_class => |sc| model.stress_class = sc,
            .add_point_load => {
                if (model.point_load_count >= wood_beam.max_point_loads) return;
                model.point_loads[model.point_load_count] = .{};
                model.point_load_count += 1;
            },
            .remove_point_load => |i| {
                if (i >= model.point_load_count) return;
                var j = i;
                while (j + 1 < model.point_load_count) : (j += 1) {
                    model.point_loads[j] = model.point_loads[j + 1];
                }
                model.point_load_count -= 1;
                // Drop focus if it pointed at a now-shifted/removed row.
                if (model.focused) |f| switch (f) {
                    .point_p => |fi| if (fi >= model.point_load_count) {
                        model.focused = null;
                    },
                    .point_a => |fi| if (fi >= model.point_load_count) {
                        model.focused = null;
                    },
                    else => {},
                };
            },
            .cycle_point_load_type => |i| {
                if (i >= model.point_load_count) return;
                model.point_loads[i].load_type = cycleLoadType(model.point_loads[i].load_type);
            },
            .point_text => |t| {
                if (t.idx >= model.point_load_count) return;
                const field_ptr: *TF.Model = switch (t.field) {
                    .p => &model.point_loads[t.idx].p,
                    .a => &model.point_loads[t.idx].a,
                };
                TF.update(field_ptr, t.op);
            },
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

fn cycleLoadType(t: loads_mod.LoadType) loads_mod.LoadType {
    return switch (t) {
        .dead => .live,
        .live => .live_roof,
        .live_roof => .snow,
        .snow => .rain,
        .rain => .wind,
        .wind => .seismic,
        .seismic => .dead,
    };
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

    const material: wood.WoodMaterial = switch (model.material_kind) {
        .sawn_lumber => .{ .sawn_lumber = .{ .species = model.species, .grade = model.grade } },
        .glulam => .{ .glulam = .{ .stress_class = model.stress_class } },
    };

    var inputs = wood_beam.Inputs{
        .span_ft = span,
        .width_in = width,
        .depth_in = depth,
        .material = material,
        .dead_load_plf = dead,
        .live_load_plf = live,
    };

    // Pack point loads. Parse failure on any row aborts the whole compute.
    for (model.point_loads[0..model.point_load_count], 0..) |row, i| {
        const p = parseF64(row.p.content()) orelse return setErr(model, .invalid_point_load_p);
        const a = parseF64(row.a.content()) orelse return setErr(model, .invalid_point_load_a);
        inputs.point_loads[i] = .{ .p_lb = p, .a_ft = a, .load_type = row.load_type };
    }
    inputs.point_load_count = model.point_load_count;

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
    cb.textMuted("Simple span, NDS 2018 ASD. Defaults: dry / normal / single member / L/360 LL / L/240 TL.");
    cb.divider();

    cb.pushGroup(.{ .direction = .horizontal, .padding = 0, .gap = 24 });

    // ── Inputs column ──
    cb.pushGroup(.{ .direction = .vertical, .padding = 0, .gap = 8, .flex = 1 });

    cb.heading("Inputs");

    renderMaterialSection(m, cb);
    cb.divider();

    fieldRow(cb, &m.span, Msg{ .focus_set = .span }, "Span", "ft");
    fieldRow(cb, &m.width, Msg{ .focus_set = .width }, "Width", "in");
    fieldRow(cb, &m.depth, Msg{ .focus_set = .depth }, "Depth", "in");
    fieldRow(cb, &m.dead, Msg{ .focus_set = .dead }, "Dead load", "plf");
    fieldRow(cb, &m.live, Msg{ .focus_set = .live }, "Live load", "plf");

    renderPointLoadSection(m, cb);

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

fn renderMaterialSection(m: *const Model, cb: anytype) void {
    // Kind toggle: sawn_lumber / glulam.
    cb.pushGroup(.{ .direction = .horizontal, .padding = 0, .gap = 6 });
    cb.text("Material:");
    cb.radio(Msg{ .set_material_kind = .sawn_lumber }, m.material_kind == .sawn_lumber, "Sawn lumber");
    cb.radio(Msg{ .set_material_kind = .glulam }, m.material_kind == .glulam, "Glulam");
    cb.popGroup();

    switch (m.material_kind) {
        .sawn_lumber => {
            // Species row.
            cb.pushGroup(.{ .direction = .horizontal, .padding = 0, .gap = 6 });
            cb.text("Species:");
            inline for (@typeInfo(wood.Species).@"enum".fields) |f| {
                const variant: wood.Species = @enumFromInt(f.value);
                cb.radio(Msg{ .set_species = variant }, m.species == variant, variant.code());
            }
            cb.popGroup();
            // Grade row.
            cb.pushGroup(.{ .direction = .horizontal, .padding = 0, .gap = 6 });
            cb.text("Grade:");
            inline for (@typeInfo(wood.Grade).@"enum".fields) |f| {
                const variant: wood.Grade = @enumFromInt(f.value);
                cb.radio(Msg{ .set_grade = variant }, m.grade == variant, variant.code());
            }
            cb.popGroup();
        },
        .glulam => {
            cb.pushGroup(.{ .direction = .horizontal, .padding = 0, .gap = 6 });
            cb.text("Stress class:");
            inline for (@typeInfo(wood.GlulamStressClass).@"enum".fields) |f| {
                const variant: wood.GlulamStressClass = @enumFromInt(f.value);
                cb.radio(Msg{ .set_stress_class = variant }, m.stress_class == variant, variant.code());
            }
            cb.popGroup();
        },
    }
}

fn renderPointLoadSection(m: *const Model, cb: anytype) void {
    const a = cb.arena.allocator();
    cb.divider();
    cb.heading(fmt(a, "Point loads ({d}/{d})", .{ m.point_load_count, wood_beam.max_point_loads }));

    for (m.point_loads[0..m.point_load_count], 0..) |*row, i| {
        cb.pushGroup(.{ .direction = .horizontal, .padding = 0, .gap = 6 });
        cb.text("P =");
        cb.textInputSelected(
            Msg{ .focus_set = .{ .point_p = i } },
            row.p.content(),
            row.p.cursor,
            row.p.selection_anchor,
            cb.theme.text_input,
        );
        cb.text("lb  at a =");
        cb.textInputSelected(
            Msg{ .focus_set = .{ .point_a = i } },
            row.a.content(),
            row.a.cursor,
            row.a.selection_anchor,
            cb.theme.text_input,
        );
        cb.text("ft  type:");
        cb.button(Msg{ .cycle_point_load_type = i }, @tagName(row.load_type));
        cb.button(Msg{ .remove_point_load = i }, "x");
        cb.popGroup();
    }

    if (m.point_load_count < wood_beam.max_point_loads) {
        cb.button(Msg{ .add_point_load = {} }, "+ Add point load");
    }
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
        .invalid_point_load_p => "Invalid point load: enter a number for P (lb).",
        .invalid_point_load_a => "Invalid point load: enter a number for a (ft from left).",
        .no_loads => "No loads applied. Add a dead/live load or a point load.",
        .invalid_section => "Section dimensions must be positive.",
        .material_not_found => "Material lookup failed.",
    };
}

// ── Host-side key routing ─────────────────────────────────────────

pub fn keyCharMsg(m: *const Model, c: u8) ?Msg {
    const f = m.focused orelse return null;
    return switch (f) {
        .span => teak.textFieldChar(Msg, "span", c),
        .width => teak.textFieldChar(Msg, "width", c),
        .depth => teak.textFieldChar(Msg, "depth", c),
        .dead => teak.textFieldChar(Msg, "dead", c),
        .live => teak.textFieldChar(Msg, "live", c),
        .point_p => |i| pointTextMsg(i, .p, .{ .char = c }),
        .point_a => |i| pointTextMsg(i, .a, .{ .char = c }),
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
        .point_p => |i| pointSpecial(i, .p, key),
        .point_a => |i| pointSpecial(i, .a, key),
    };
}

fn pointTextMsg(idx: usize, field: PointFieldKind, op: TF.Msg) Msg {
    return Msg{ .point_text = .{ .idx = idx, .field = field, .op = op } };
}

fn pointSpecial(idx: usize, field: PointFieldKind, key: teak.SpecialKey) ?Msg {
    const op: TF.Msg = switch (key) {
        .backspace => .backspace,
        .left => .cursor_left,
        .right => .cursor_right,
        .shift_left => .select_left,
        .shift_right => .select_right,
        .ctrl_a => .select_all,
        .escape => .select_none,
        else => return null,
    };
    return pointTextMsg(idx, field, op);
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
        .point_p => |i| if (i < m.point_load_count) m.point_loads[i].p.selectionText() else "",
        .point_a => |i| if (i < m.point_load_count) m.point_loads[i].a.selectionText() else "",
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
        .point_p => |i| pointTextMsg(i, .p, .{ .replace_selection = bytes }),
        .point_a => |i| pointTextMsg(i, .a, .{ .replace_selection = bytes }),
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
        .point_p => |i| pointTextMsg(i, .p, .backspace),
        .point_a => |i| pointTextMsg(i, .a, .backspace),
    };
}

/// Translate a focused field to the Nth text_input cmd in the current
/// frame. View emits inputs in declaration order: span, width, depth,
/// dead, live, then per-row (p, a) for each visible point load. So:
///   span=0 width=1 depth=2 dead=3 live=4
///   point_p[i] = 5 + 2*i
///   point_a[i] = 5 + 2*i + 1
pub fn focusedTextInputOrdinal(f: FocusField) usize {
    return switch (f) {
        .span => 0,
        .width => 1,
        .depth => 2,
        .dead => 3,
        .live => 4,
        .point_p => |i| 5 + 2 * i,
        .point_a => |i| 5 + 2 * i + 1,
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

test "add_point_load: increments count and zeroes the new slot" {
    var m: Model = .{};
    update(&m, .add_point_load);
    update(&m, .add_point_load);
    try std.testing.expectEqual(@as(u8, 2), m.point_load_count);
    try std.testing.expectEqualStrings("", m.point_loads[0].p.content());
    try std.testing.expectEqual(loads_mod.LoadType.live, m.point_loads[0].load_type);
}

test "add_point_load: respects capacity ceiling" {
    var m: Model = .{};
    for (0..wood_beam.max_point_loads + 3) |_| update(&m, .add_point_load);
    try std.testing.expectEqual(@as(u8, wood_beam.max_point_loads), m.point_load_count);
}

test "remove_point_load: shifts tail down + clears stale focus" {
    var m: Model = .{};
    update(&m, .add_point_load);
    update(&m, .add_point_load);
    update(&m, .add_point_load);
    // Type 'A' into point load 2's P field.
    m.focused = .{ .point_p = 2 };
    update(&m, keyCharMsg(&m, 'A').?);
    try std.testing.expectEqualStrings("A", m.point_loads[2].p.content());

    // Remove row 0 -> row 2's "A" shifts to row 1; focus on idx 2 is now stale.
    update(&m, .{ .remove_point_load = 0 });
    try std.testing.expectEqual(@as(u8, 2), m.point_load_count);
    try std.testing.expectEqualStrings("A", m.point_loads[1].p.content());
    try std.testing.expectEqual(@as(?FocusField, null), m.focused);
}

test "point_text routing: char goes to indexed field" {
    var m: Model = .{};
    update(&m, .add_point_load);
    m.focused = .{ .point_a = 0 };
    update(&m, keyCharMsg(&m, '5').?);
    update(&m, keyCharMsg(&m, '.').?);
    update(&m, keyCharMsg(&m, '5').?);
    try std.testing.expectEqualStrings("5.5", m.point_loads[0].a.content());
}

test "cycle_point_load_type: walks the enum" {
    var m: Model = .{};
    update(&m, .add_point_load);
    try std.testing.expectEqual(loads_mod.LoadType.live, m.point_loads[0].load_type);
    update(&m, .{ .cycle_point_load_type = 0 });
    try std.testing.expectEqual(loads_mod.LoadType.live_roof, m.point_loads[0].load_type);
    for (0..6) |_| update(&m, .{ .cycle_point_load_type = 0 });
    // 6 more cycles from live_roof => snow, rain, wind, seismic, dead, live
    try std.testing.expectEqual(loads_mod.LoadType.live, m.point_loads[0].load_type);
}

test "doCompute with point load: result differs from distributed-only" {
    var m_base = initialModel();
    doCompute(&m_base);
    const m_base_moment = m_base.last_outputs.?.max_moment_ft_lb;

    var m_pt = initialModel();
    update(&m_pt, .add_point_load);
    seedField(&m_pt.point_loads[0].p, "500");
    seedField(&m_pt.point_loads[0].a, "6");
    doCompute(&m_pt);

    try std.testing.expectEqual(UiError.none, m_pt.last_error);
    try std.testing.expect(m_pt.last_outputs != null);
    try std.testing.expect(m_pt.last_outputs.?.max_moment_ft_lb > m_base_moment);
}

test "doCompute with invalid point load: surfaces parse error" {
    var m = initialModel();
    update(&m, .add_point_load);
    // Leave point_loads[0].p empty -> parse fails.
    doCompute(&m);
    try std.testing.expectEqual(UiError.invalid_point_load_p, m.last_error);
}

test "default material: sawn_lumber DF-L No.2" {
    const m: Model = .{};
    try std.testing.expectEqual(MaterialKind.sawn_lumber, m.material_kind);
    try std.testing.expectEqual(wood.Species.douglas_fir_larch, m.species);
    try std.testing.expectEqual(wood.Grade.no2, m.grade);
}

test "set_material_kind: switches mode" {
    var m: Model = .{};
    update(&m, .{ .set_material_kind = .glulam });
    try std.testing.expectEqual(MaterialKind.glulam, m.material_kind);
}

test "set_species + set_grade: stick on AppLevel" {
    var m: Model = .{};
    update(&m, .{ .set_species = .southern_pine });
    update(&m, .{ .set_grade = .select_structural });
    try std.testing.expectEqual(wood.Species.southern_pine, m.species);
    try std.testing.expectEqual(wood.Grade.select_structural, m.grade);
}

test "doCompute glulam path: 24F-1.8E yields higher Fb' than DF-L No.2" {
    // Same geometry + loads as the default sawn case, but glulam.
    var m_sawn = initialModel();
    doCompute(&m_sawn);
    const sawn_fb = m_sawn.last_outputs.?.adjusted.fb_prime;

    var m_glu = initialModel();
    update(&m_glu, .{ .set_material_kind = .glulam });
    // Use a section that's valid for glulam (5.125 x 12.0).
    seedField(&m_glu.width, "5.125");
    // depth = "9.25" already; glulam SC sets Fb_pos at 2400 psi unadjusted,
    // sawn DF-L No2 = 900 psi -> after factors, glulam should clearly win.
    doCompute(&m_glu);
    try std.testing.expectEqual(UiError.none, m_glu.last_error);
    const glu_fb = m_glu.last_outputs.?.adjusted.fb_prime;
    try std.testing.expect(glu_fb > sawn_fb);
}
