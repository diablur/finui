const std = @import("std");
const kit = @import("root.zig");
const ui = kit.ui;
const pt = kit.chart.pt;
const label = kit.chart.label;
const Str = []const u8;

pub const Scatter = struct {
    /// IDs must be unique across all series. The application owns point storage.
    pub const Point = struct { id: u64, x: f64, y: f64, label: Str = "" };
    pub const Series = struct { name: Str, color: ui.Color, points: []const Point, radius: f32 = 3 };
    pub const Domain = struct {
        min: f64 = std.math.inf(f64),
        max: f64 = -std.math.inf(f64),

        fn include(d: *Domain, value: f64) void {
            d.min = @min(d.min, value);
            d.max = @max(d.max, value);
        }

        fn padded(d: Domain) Domain {
            const pad = if (d.max > d.min) (d.max - d.min) * 0.055 else @max(1, @abs(d.min) * 0.05);
            return .{ .min = d.min - pad, .max = d.max + pad };
        }

        fn valid(d: Domain) bool {
            return d.min < d.max and std.math.isFinite(d.max - d.min);
        }

        fn unit(d: Domain, v: f64) f32 {
            return @floatCast((v - d.min) / (d.max - d.min));
        }
    };

    pub const Axis = struct {
        name: Str = "",
        domain: ?Domain = null,
        format: ?*const fn (*ui.Context, f64) Str = null,

        fn text(axis: Axis, c: *ui.Context, v: f64) Str {
            if (axis.format) |fmt| return fmt(c, v);
            if (@abs(v) >= 1e6 or (v != 0 and @abs(v) < 0.01)) return c.print("{e:.1}", .{v});
            return c.print("{d:.2}", .{if (v == 0) 0 else v});
        }
    };

    pub const Options = struct {
        x: Axis = .{},
        y: Axis = .{},
        pick_radius: f32 = 9,
    };

    const Hit = struct {
        item: Point,
        center: ui.Point,
        name: Str,
        color: ui.Color,
    };

    cursor: ?u64 = null,
    pinned: ?u64 = null,

    /// The panel borrows the series for one frame. Read 'pinned' after drawing to sync other views.
    pub fn panel(s: *Scatter, c: *ui.Context, t: kit.Theme, r: ui.Rect, series: []const Series, opt: Options) void {
        s.cursor = null;
        if (r.w < 235 or r.h < 142) return kit.placeholder(c, t, "面板空间不足", "", .muted);
        var xs = Domain{};
        var ys = Domain{};
        const fixed = opt.x.domain != null and opt.y.domain != null;
        bounds: for (series) |group| {
            for (group.points) |p| {
                if (!finite(p)) continue;
                xs.include(p.x);
                ys.include(p.y);
                if (fixed) break :bounds;
            }
        }
        if (xs.min > xs.max) {
            s.pinned = null;
            return kit.placeholder(c, t, "暂无有效观测", "", .muted);
        }
        xs = opt.x.domain orelse xs.padded();
        ys = opt.y.domain orelse ys.padded();
        if (!xs.valid() or !ys.valid()) {
            s.pinned = null;
            return kit.placeholder(c, t, "坐标范围无效", "", .muted);
        }

        const plot = ui.Rect{ .x = 72, .y = 51, .w = r.w - 103, .h = r.h - 82 };
        const mouse = pt(c.input.mouse.x - r.x, c.input.mouse.y - r.y);
        const inside = kit.chart.pointerInPlot(c, plot, mouse);
        c.wants_moves = true;
        const cv = ui.canvas(c, .{ .width = .fill, .height = .fill });
        axes(c, t, cv, plot, xs, ys, opt);
        var closest: ?Hit = null;
        var pinned: ?Hit = null;
        var distance = opt.pick_radius * opt.pick_radius;
        var legend_x: f32 = 13;
        for (series) |group| {
            if (legend_x < r.w) {
                const width = ui.measureText(c, group.name, .{ .size = 12, .weight = .medium }, null).w + 26;
                if (legend_x + width <= r.w) {
                    cv.circle(pt(legend_x + 4, 15), 3.5, group.color);
                    label(c, legend_x + 14, 7, group.name, 12, t.fg, false);
                }
                legend_x += width;
            }
            const color = group.color.alpha(0.8);
            for (group.points) |p| {
                if (!(p.x >= xs.min and p.x <= xs.max and p.y >= ys.min and p.y <= ys.max)) continue;
                const center = pt(plot.x + xs.unit(p.x) * plot.w, plot.y + (1 - ys.unit(p.y)) * plot.h);
                const hit = Hit{ .item = p, .name = group.name, .color = group.color, .center = center };
                if (s.pinned == p.id) pinned = hit;
                cv.circle(center, group.radius, color);
                if (!inside) continue;
                const dx = mouse.x - center.x;
                const dy = mouse.y - center.y;
                const d = dx * dx + dy * dy;
                if (d <= distance) {
                    distance = d;
                    closest = hit;
                }
            }
        }
        if (pinned == null) s.pinned = null;
        if (closest) |hit| {
            s.cursor = hit.item.id;
            c.cursor = .crosshair;
        }
        if (inside and c.input.pressed and c.input.button == .left) {
            s.pinned = if (s.pinned == s.cursor) null else s.cursor;
            pinned = if (s.pinned == null) null else closest;
            c.changed = true;
        }
        const focus = closest orelse pinned;
        const info = ui.div(c).absolute().offset(12, 25).w(r.w - 23).h(20).itemsCenter().clip();
        defer info.end();
        if (focus) |hit| {
            const p = hit.center;
            cv.line(pt(plot.x, p.y), p, .{ .color = t.muted, .dash = .{ 3, 4 } });
            cv.line(pt(p.x, plot.y + plot.h), p, .{ .color = t.muted, .dash = .{ 3, 4 } });
            cv.circle(p, 6.5, hit.color);
            cv.circle(p, 4.5, t.bg);
            cv.circle(p, 2.6, hit.color);
            const readout = c.print("{s}  {s}    {s} {s}    {s} {s}", .{ hit.name, hit.item.label, opt.x.name, opt.x.text(c, hit.item.x), opt.y.name, opt.y.text(c, hit.item.y) });
            ui.text(c, readout, .{ .size = 12, .color = t.fg, .truncate = .ellipsis });
        } else {
            const text = c.print("X  {s}      Y  {s}", .{ opt.x.name, opt.y.name });
            ui.text(c, text, .{ .size = 12, .color = t.muted, .truncate = .ellipsis });
        }
    }

    fn finite(p: Point) bool {
        return std.math.isFinite(p.x) and std.math.isFinite(p.y);
    }

    fn axes(c: *ui.Context, t: kit.Theme, cv: anytype, plot: ui.Rect, xs: Domain, ys: Domain, opt: Options) void {
        const bottom = plot.y + plot.h;
        for ([_]bool{ false, true }) |vertical| {
            const axis = if (vertical) opt.y else opt.x;
            const domain = if (vertical) ys else xs;
            const ticks = @max(2, @floor(if (vertical) plot.h / 35 else plot.w / 85));
            const raw = (domain.max - domain.min) / ticks;
            const unit = std.math.pow(f64, 10, @floor(@log10(raw)));
            const step = unit * @as(f64, if (raw <= unit) 1 else if (raw <= 2 * unit) 2 else if (raw <= 5 * unit) 5 else 10);
            const first = @ceil(domain.min / step);
            for (0..@as(usize, @intFromFloat(ticks)) + 1) |k| {
                const v = (first + @as(f64, @floatFromInt(k))) * step;
                if (v > domain.max) break;
                const at = domain.unit(v);
                const str = axis.text(c, v);
                const width = ui.measureText(c, str, .{ .size = 11, .mono = true, .weight = .medium }, null).w;
                const color = if (v == 0) t.muted.alpha(0.65) else t.line;
                if (vertical) {
                    const y = bottom - at * plot.h;
                    cv.line(pt(plot.x, y), pt(plot.x + plot.w, y), .{ .color = color });
                    label(c, @max(2, plot.x - width - 10), y - 7, str, 11, t.muted, true);
                } else {
                    const x = plot.x + at * plot.w;
                    cv.line(pt(x, plot.y), pt(x, bottom), .{ .color = color });
                    label(c, x - width / 2, bottom + 8, str, 11, t.muted, true);
                }
            }
        }
    }
};

test "scatter selects by distance and keeps the stable ID across reordering" {
    const Scene = struct {
        plot: Scatter = .{},
        points: [3]Scatter.Point = .{
            .{ .id = 5, .x = 4.9, .y = 0, .label = "alpha" },
            .{ .id = 7, .x = 5, .y = 0, .label = "beta" },
            .{ .id = 8, .x = 44, .y = 1 },
        },
        count: usize = 3,
        fixed: bool = true,
        fn view(s: *@This(), c: *ui.Context) void {
            const box = ui.div(c).absolute().offset(20, 30).w(503).h(282);
            defer box.end();
            const t = kit.Theme.light;
            s.plot.panel(c, t, .{ .x = 20, .y = 30, .w = 503, .h = 282 }, &.{
                .{ .name = "A", .color = t.up, .points = s.points[0..s.count] },
                .{ .name = "B", .color = t.down, .points = &.{.{ .id = 12, .x = 5, .y = std.math.nan(f64) }} },
            }, if (s.fixed) .{ .x = .{ .domain = .{ .min = 0, .max = 10 } }, .y = .{ .domain = .{ .min = -1, .max = 1 } } } else .{});
        }
    };
    var s = Scene{};
    var t: ui.Tester = undefined;
    try t.init(std.testing.allocator, .init(&s, Scene.view), .{ .width = 550, .height = 340 });
    defer t.deinit();
    t.settle(0.1);
    t.moveTo(292, 181);
    try std.testing.expectEqual(7, s.plot.cursor.?);
    t.click(292, 181);
    t.moveTo(14, 14);
    std.mem.swap(Scatter.Point, &s.points[0], &s.points[1]);
    t.frame();
    try std.testing.expect(s.plot.cursor == null and s.plot.pinned == 7);
    t.click(292, 181);
    try std.testing.expect(s.plot.pinned == null);
    s.fixed = false;
    s.count = 1;
    t.frame();
    t.click(292, 181);
    try std.testing.expectEqual(7, s.plot.pinned.?);
    s.count = 0;
    t.frame();
    try std.testing.expect(s.plot.pinned == null and t.hasText("暂无有效观测"));
    s.fixed = true;
    t.frame();
    try std.testing.expect(t.hasText("暂无有效观测"));
}
