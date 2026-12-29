const std = @import("std");
const kit = @import("root.zig");
const ui = kit.ui;
const f = kit.chart.f;
const pt = kit.chart.pt;
const label = kit.chart.label;
const Str = []const u8;

/// Fraction is supplied by the book's adapter; the two sides should use a common scale.
pub fn depthRow(c: *ui.Context, t: kit.Theme, level: struct {
    side: enum { bid, ask },
    label: Str,
    price: Str,
    size: Str,
    fraction: f32,
    width: f32,
    height: f32 = 24,
}) bool {
    const color = if (level.side == .bid) t.up else t.down;
    const row = ui.div(c).w(level.width).h(level.height).control().clip();
    defer row.end();
    const hit = c.interact(row.index, .{ .focusable = true });
    if (hit.hovered) _ = row.bg(t.hover);
    const w = @max(0, level.width - 52) * std.math.clamp(level.fraction, 0, 1);
    ui.div(c).absolute().offset(level.width - w, 1).w(w).h(level.height - 2).bg(color.alpha(0.13)).end();
    const text = ui.div(c).absolute().offset(0, 0).sizeFull().row().itemsCenter().px(13).gap(10);
    defer text.end();
    ui.text(c, level.label, .{ .color = t.muted, .size = 12 });
    ui.text(c, level.price, .{ .color = color, .size = 13, .mono = true });
    ui.div(c).grow().end();
    ui.text(c, level.size, .{ .color = t.fg, .size = 12, .mono = true });
    if (hit.clicked) c.changed = true;
    return hit.clicked;
}

/// Aligned percentage series. Missing observations break the line and never
/// create a zero return. The host chooses the dates, benchmarks and colors.
pub const Curve = struct {
    cursor: ?usize = null,
    pinned: ?usize = null,

    pub const Series = struct {
        name: Str,
        color: ui.Color,
        values: []const ?f32,
    };

    pub fn panel(s: *Curve, c: *ui.Context, t: kit.Theme, r: ui.Rect, dates: []const Str, series: []const Series) void {
        s.cursor = null;
        if (dates.len == 0 or series.len == 0 or r.w < 230 or r.h < 135) {
            kit.placeholder(c, t, "暂无可显示的曲线", "", .muted);
            return;
        }
        var hi: f32 = 0;
        var lo: f32 = 0;
        var valid = false;
        for (series) |line| {
            std.debug.assert(line.values.len == dates.len);
            for (line.values) |value| {
                if (value) |v| {
                    if (!std.math.isFinite(v)) continue;
                    lo = @min(lo, v);
                    hi = @max(hi, v);
                    valid = true;
                }
            }
        }
        if (!valid) {
            kit.placeholder(c, t, "暂无有效观测", "", .muted);
            return;
        }
        c.wants_moves = true;
        const pad = @max(0.1, (hi - lo) * 0.07);
        hi += pad;
        lo -= pad;
        const left: f32 = 16;
        const top: f32 = 55;
        const right = r.w - 74;
        const bottom = r.h - 31;
        const dx = (right - left) / f(@max(1, dates.len - 1));
        const scale = (bottom - top) / (hi - lo);
        const m = pt(c.input.mouse.x - r.x, c.input.mouse.y - r.y);
        const plot = ui.Rect{ .x = left, .y = top, .w = right - left, .h = bottom - top };
        if (s.pinned != null and s.pinned.? >= dates.len) s.pinned = null;
        if (kit.chart.pointerInPlot(c, plot, m)) {
            s.cursor = @min(dates.len - 1, @as(usize, @intFromFloat(@round((m.x - left) / dx))));
            if (c.input.pressed and c.input.button == .left) s.pinned = if (s.cursor == s.pinned) null else s.cursor;
        }
        const focus = s.cursor orelse s.pinned orelse dates.len - 1;
        const cv = ui.canvas(c, .{ .width = .fill, .height = .fill });
        const zero = top + hi * scale;
        for (0..5) |k| {
            const value = hi - (hi - lo) * f(k) / 4;
            const y = top + (hi - value) * scale;
            if (@abs(zero - y) < 12) continue;
            cv.line(pt(left, y), pt(right, y), .{ .color = t.line });
            label(c, right + 8, y - 7, c.print("{d:.1}%", .{value}), 11, t.muted, true);
        }
        cv.line(pt(left, zero), pt(right, zero), .{ .color = t.muted.alpha(0.6), .dash = .{ 4, 3 } });
        label(c, right + 8, zero - 7, "0%", 11, t.muted, true);
        const x = left + f(focus) * dx;
        if (s.cursor != null or s.pinned != null) cv.line(pt(x, top), pt(x, bottom), .{ .color = t.muted, .dash = .{ 3, 4 } });
        for (series, 0..) |line, k| {
            const start = left + f(k) * 156;
            if (start + 146 <= r.w) {
                cv.circle(pt(start + 3, 18), 3.5, line.color);
                label(c, start + 13, 10, line.name, 12, t.fg, false);
                label(c, start + 74, 10, kit.percent(c, t, line.values[focus]).text, 12, line.color, true);
            }
            var prev: ?ui.Point = null;
            for (line.values, 0..) |value, i| {
                if (value == null or !std.math.isFinite(value.?)) {
                    prev = null;
                    continue;
                }
                const v = value.?;
                const p = pt(left + f(i) * dx, top + (hi - v) * scale);
                if (prev) |a| cv.line(a, p, .{ .width = 1.65, .color = line.color });
                if (i == focus) cv.circle(p, 3.5, line.color);
                prev = p;
            }
        }
        label(c, left, 30, dates[focus], 12, t.muted, true);
        label(c, left, bottom + 9, dates[0], 11, t.muted, true);
        if (dates.len > 1) label(c, right - 58, bottom + 9, dates[dates.len - 1], 11, t.muted, true);
    }
};

test "curve pin keeps a missing observation missing and releases on second press" {
    const Scene = struct {
        curve: Curve = .{},
        fn view(s: *@This(), c: *ui.Context) void {
            const panel = ui.div(c).absolute().offset(20, 40).w(490).h(230);
            defer panel.end();
            s.curve.panel(c, kit.Theme.light, .{ .x = 20, .y = 40, .w = 490, .h = 230 }, &.{ "a", "b", "c" }, &.{
                .{ .name = "A", .color = kit.Theme.light.accent, .values = &.{ -1, null, 2 } },
            });
        }
    };
    var s = Scene{};
    var t: ui.Tester = undefined;
    try t.init(std.testing.allocator, .init(&s, Scene.view), .{ .width = 550, .height = 300 });
    defer t.deinit();
    t.click(236, 130);
    t.move(10, 10);
    try std.testing.expect(s.curve.pinned == 1 and t.hasText("—") and t.hasText("b"));
    t.click(236, 130);
    t.move(10, 10);
    try std.testing.expect(s.curve.pinned == null and t.hasText("+2.00%"));
}
