const std = @import("std");
const nano = @import("nanoui");
const ui = nano.ui;
const kit = @import("root.zig");
const Color = ui.Color;
const left = 24;
const Context = ui.Context;

pub fn f(n: usize) f32 {
    return @floatFromInt(n);
}
pub fn pt(x: f32, y: f32) ui.Point {
    return .{ .x = x, .y = y };
}
pub fn fmt(c: *Context, comptime pattern: []const u8, args: anytype) []const u8 {
    return std.fmt.allocPrint(c.alloc(), pattern, args) catch unreachable;
}
pub fn label(c: *Context, x: f32, y: f32, text: []const u8, size: f32, color: Color, mono: bool) void {
    const box = ui.div(c).absolute().offset(x, y);
    defer box.end();
    ui.text(c, text, .{ .size = size, .weight = if (size >= 16) .semibold else .medium, .color = color, .mono = mono });
}
pub fn tag(c: *Context, x: f32, y: f32, width: f32, text: []const u8, color: Color, bg: Color) void {
    const box = ui.div(c).absolute().offset(x, y - 11).w(width).h(22).center().rounded(4).bg(color);
    defer box.end();
    ui.text(c, text, .{ .color = bg, .size = 12, .weight = .semibold, .mono = true });
}
fn average(bars: anytype, i: usize, n: usize) ?f32 {
    if (i + 1 < n) return null;
    var sum: f32 = 0;
    for (bars[i + 1 - n .. i + 1]) |b| sum += b.c;
    return sum / f(n);
}
const Scale = struct {
    high: f32,
    low: f32,
    top: f32,
    bottom: f32,
    fn y(s: Scale, price: f32) f32 {
        return s.top + (s.high - price) / (s.high - s.low) * (s.bottom - s.top);
    }
    fn priceAt(s: Scale, y_pos: f32) f32 {
        return s.high - (y_pos - s.top) / (s.bottom - s.top) * (s.high - s.low);
    }
};

/// Optional summary for immutable history. Keep the source alive until deinit.
/// New ticks and corrected bars require a new snapshot.
pub const History = struct {
    pub const Bar = struct { o: f32, h: f32, l: f32, c: f32, v: f32, date: []const u8 };
    const stride = 16;
    const Block = struct {
        high: f32 = -std.math.inf(f32),
        low: f32 = std.math.inf(f32),
        volume: f64 = 0,

        fn add(b: *Block, x: Bar) void {
            b.high = @max(b.high, x.h);
            b.low = @min(b.low, x.l);
            b.volume += x.v;
        }
    };

    bars: []const Bar,
    blocks: []Block,

    pub fn init(alloc: std.mem.Allocator, bars: []const Bar) !History {
        const blocks = try alloc.alloc(Block, bars.len / stride);
        for (blocks, 0..) |*block, k| {
            block.* = .{};
            for (bars[k * stride ..][0..stride]) |v| block.add(v);
        }
        return .{ .bars = bars, .blocks = blocks };
    }

    pub fn deinit(h: *History, alloc: std.mem.Allocator) void {
        alloc.free(h.blocks);
    }

    fn aggregate(h: *const History, begin: usize, end: usize) Block {
        const first = @min(std.mem.alignForward(usize, begin, stride), end);
        const last = @max(first, end / stride * stride);
        var result = Block{};
        for (h.bars[begin..first]) |x| result.add(x);
        for (h.blocks[first / stride .. last / stride]) |block| {
            result.high = @max(result.high, block.high);
            result.low = @min(result.low, block.low);
            result.volume += block.volume;
        }
        for (h.bars[last..end]) |x| result.add(x);
        return result;
    }
};

const Window = struct { source: *const History, offset: usize };

// Reduce only the drawing. Cursor values, panning, and averages refer to the
// original bars, including history before the visible range.
const Candle = struct {
    o: f32,
    h: f32,
    l: f32,
    c: f32,
    v: f32,
    end: usize,
    ma: [2]?f32,

    fn from(bars: anytype, begin: usize, end: usize, window: ?Window) Candle {
        var result = Candle{
            .o = bars[begin].o,
            .h = bars[begin].h,
            .l = bars[begin].l,
            .c = bars[end - 1].c,
            .v = 0,
            .end = end - 1,
            .ma = .{ average(bars, end - 1, 5), average(bars, end - 1, 20) },
        };
        if (window) |w| {
            const block = w.source.aggregate(w.offset + begin, w.offset + end);
            result.h = block.high;
            result.l = block.low;
            result.v = @floatCast(block.volume);
            return result;
        }
        var volume: f64 = 0;
        for (bars[begin..end]) |b| {
            result.h = @max(result.h, b.h);
            result.l = @min(result.l, b.l);
            volume += b.v;
        }
        result.v = @floatCast(volume);
        return result;
    }
};

/// Keep a chart below menus, drawers and other controls in the native hit tree.
pub fn pointerInPlot(c: *Context, rect: ui.Rect, mouse: ui.Point) bool {
    const area = ui.div(c).absolute().offset(rect.x, rect.y).w(rect.w).h(rect.h);
    defer area.end();
    return area.hovered() and rect.contains(mouse);
}

pub const Chart = struct {
    pinned: ?usize = null,
    cursor: ?usize = null,
    count: usize = 63,
    offset: f32 = 0,
    zoom_remainder: f32 = 0,
    drag: ?struct { x: f32, offset: f32 } = null,

    pub fn period(s: *Chart, n: usize) void {
        s.* = .{ .count = @max(2, n) };
    }

    pub fn fitsPanel(w: f32, h: f32) bool {
        return w >= 245 and h >= 205;
    }

    pub fn selectedIndex(s: *const Chart, total: usize) ?usize {
        if (total == 0) return null;
        if (s.cursor orelse s.pinned) |i| return @min(i, total - 1);
        return s.lastVisible(total);
    }

    fn lastVisible(s: *const Chart, total: usize) usize {
        const offset: usize = @intFromFloat(@max(0, @round(s.offset)));
        return (total - 1) -| offset;
    }

    pub fn locate(s: *Chart, index: usize, total: usize) void {
        s.period(@min(total, s.count));
        if (index >= total or total < 2) return;
        s.pinned = index;
        const end = std.math.clamp(index + s.count / 2 + 1, s.count, total);
        s.offset = f(total - end);
    }

    fn navigate(s: *Chart, c: *Context, x: f32, inside: bool, width: f32, total: usize) void {
        const in = c.input;
        if (!in.down or in.pointer_cancelled) s.drag = null;
        if (inside and in.pressed) {
            if (in.click_count == 2) return s.period(@min(63, total));
            s.drag = .{ .x = x, .offset = s.offset };
        }
        if (s.drag) |d| {
            s.offset = d.offset + (x - d.x) * f(s.count) / width;
        } else if (inside) {
            if (@abs(in.scroll.x) > @abs(in.scroll.y)) {
                s.offset += in.scroll.x * f(s.count) / width;
            } else if (in.scroll.y != 0 or in.zoom != 1) {
                const power = std.math.clamp(in.scroll.y * (if (in.precise) @as(f32, 0.003) else 0.006), -0.5, 0.5);
                const desired = std.math.clamp((f(s.count) + s.zoom_remainder) * @exp(-power) / @max(in.zoom, 0.1), f(@min(12, total)), f(total));
                const next = @round(desired);
                s.zoom_remainder = desired - next;
                s.offset += (f(s.count) - next) * (1 - (x - left) / width);
                s.count = @intFromFloat(next);
            }
        }
        s.offset = std.math.clamp(s.offset, 0, f(total - s.count));
    }

    /// Draw in the left pane of a full-window canvas. Bars are oldest first.
    pub fn draw(s: *Chart, c: *Context, cv: anytype, bars: anytype, w: f32, h: f32, theme: kit.Theme) void {
        if (w < 790 or h < 340) return;
        s.render(c, cv, bars, .{ .w = w, .h = h }, theme, false, null);
    }

    /// Fill a panel's content area. The origin in rect is in window coordinates.
    pub fn panel(s: *Chart, c: *Context, bars: anytype, rect: ui.Rect, theme: kit.Theme) void {
        const cv = ui.canvas(c, .{ .width = .fill, .height = .fill, .wheel = true });
        s.render(c, cv, bars, rect, theme, true, null);
    }

    /// Same dates and MA lookback as panel(history.bars[first..end]), with
    /// precomputed highs, lows and volume only for fully covered blocks.
    pub fn historyPanel(s: *Chart, c: *Context, history: *const History, first: usize, end: usize, rect: ui.Rect, theme: kit.Theme) void {
        const cv = ui.canvas(c, .{ .width = .fill, .height = .fill, .wheel = true });
        s.render(c, cv, history.bars[first..end], rect, theme, true, .{ .source = history, .offset = first });
    }

    fn render(s: *Chart, c: *Context, cv: anytype, bars: anytype, rect: ui.Rect, theme: kit.Theme, embedded: bool, window: ?Window) void {
        const w = rect.w;
        const h = rect.h;
        const top: f32 = if (embedded) 70 else 152;
        const bottom = h - (if (embedded) @as(f32, 34) else 74);
        s.cursor = null;
        if (!fitsPanel(w, h) or bars.len < 2) {
            s.drag = null;
            label(c, 14, 12, if (bars.len == 0) "暂无行情" else if (bars.len == 1) "等待更多行情" else "请放大图表面板", 12, theme.muted, false);
            return;
        }
        c.wants_moves = true;
        c.wants_wheel = true;
        const ink = theme.fg;
        const dim = theme.muted;
        const grid = theme.line;
        const up = theme.up;
        const down = theme.down;
        const right = w - 84;
        const width = right - left;
        const split = bottom - (bottom - top) * 0.21;
        const m = pt(c.input.mouse.x - rect.x, c.input.mouse.y - rect.y);
        const inside = pointerInPlot(c, .{ .x = left, .y = top, .w = width, .h = bottom - top }, m);
        if (s.count > bars.len) s.period(bars.len);
        if (inside and (c.input.pressed or c.input.scroll.y != 0 or c.input.scroll.x != 0 or c.input.zoom != 1)) s.pinned = null;
        s.navigate(c, m.x, inside, width, bars.len);
        const end = s.lastVisible(bars.len) + 1;
        const start = end - s.count;
        if (s.pinned) |p| {
            if (p < start or p >= end) s.pinned = null;
        }
        const raw_step = width / f(s.count);
        if (inside) s.cursor = start + @min(s.count - 1, @as(usize, @intFromFloat((m.x - left) / raw_step)));
        const selected = s.selectedIndex(bars.len).?;
        if (embedded) compactHeader(c, bars, selected, w, theme) else header(c, bars, selected, w, theme);
        const n = @min(s.count, @as(usize, @intFromFloat(@floor(width / 1.5))));
        const step = width / f(n);
        const candles = c.alloc().alloc(Candle, n) catch unreachable;
        var lo = bars[start].l;
        var hi = bars[start].h;
        var max_v: f32 = 1;
        for (candles, 0..) |*b, i| {
            b.* = Candle.from(bars, start + i * s.count / n, start + (i + 1) * s.count / n, if (s.count / n >= History.stride * 2) window else null);
            lo = @min(lo, b.l, b.ma[0] orelse b.l, b.ma[1] orelse b.l);
            hi = @max(hi, b.h, b.ma[0] orelse b.h, b.ma[1] orelse b.h);
            max_v = @max(max_v, b.v);
        }
        const pad = @max((hi - lo) * 0.08, 0.01, hi * 0.00001);
        const scale = Scale{ .low = lo - pad, .high = hi + pad, .top = top, .bottom = split };
        const price = bars[end - 1].c;
        const last_y = scale.y(price);
        const hover_y = inside and m.y < split;
        const raw_tick = (scale.high - scale.low) / @max(3, @floor((split - top) / 57));
        const unit = std.math.pow(f32, 10, @floor(@log10(raw_tick)));
        const factor: f32 = if (raw_tick <= unit * 1.5) 1 else if (raw_tick <= unit * 3) 2 else if (raw_tick <= unit * 7) 5 else 10;
        const tick = unit * factor;
        var level = @ceil(scale.low / tick) * tick;
        while (level <= scale.high) : (level += tick) {
            const y = scale.y(level);
            cv.line(pt(left, y), pt(right, y), .{ .color = grid });
            if (@abs(y - last_y) > 19 and (!hover_y or @abs(y - m.y) > 19)) label(c, right + 12, y - 8, fmt(c, "{d:.2}", .{level}), 12, dim, true);
        }
        cv.line(pt(left, split), pt(right, split), .{ .color = grid });
        cv.line(pt(left, bottom), pt(right, bottom), .{ .color = grid });
        const stride: usize = @intFromFloat(@ceil(115 / step));
        const bw = @max(1, @min(28, step * 0.70));
        const cross_x = left + (f(selected - start) + 0.5) * raw_step;
        var prev = [_]?ui.Point{ null, null };
        for (candles, 0..) |b, i| {
            const x = left + (f(i) + 0.5) * step;
            if ((n - 1 - i) % stride == 0 and x >= 42) {
                cv.line(pt(x, top), pt(x, bottom), .{ .color = grid });
                if ((!inside and s.pinned == null) or @abs(x - cross_x) > 86) label(c, x - 34, bottom + 10, bars[b.end].date, 11, dim, true);
            }
            const color = if (b.c >= b.o) up else down;
            const v_h = b.v / max_v * (bottom - split - 6);
            cv.rect(.{ .x = x - bw / 2, .y = bottom - v_h, .w = bw, .h = v_h }, if (b.c >= b.o) theme.volume_up else theme.volume_down, 0);
            const yo = scale.y(b.o);
            const yc = scale.y(b.c);
            cv.line(pt(x, scale.y(b.h)), pt(x, scale.y(b.l)), .{ .color = color, .width = 1 });
            cv.rect(.{ .x = x - bw / 2, .y = @min(yo, yc), .w = bw, .h = @max(1, @abs(yo - yc)) }, color, 0.6);
            for (b.ma, [_]Color{ theme.ma5, theme.ma20 }, 0..) |ma, ma_color, k| {
                if (ma) |avg| {
                    const p = pt(x, scale.y(avg));
                    if (prev[k]) |last| cv.line(last, p, .{ .color = ma_color, .width = 1.5 });
                    prev[k] = p;
                }
            }
        }
        const last_color = if (price >= bars[end - 2].c) up else down;
        cv.line(pt(left, last_y), pt(right, last_y), .{ .color = last_color, .dash = .{ 3, 5 }, .width = 0.8 });
        if (!hover_y or @abs(m.y - last_y) > 23) tag(c, right + 4, last_y, 72, fmt(c, "{d:.2}", .{price}), last_color, theme.bg);
        label(c, right + 12, split + 4, "VOL", 11, dim, true);
        if (bottom - split > 38) label(c, right + 12, split + 21, fmt(c, "{d:.1}M", .{max_v / 1e6}), 11, dim, true);
        if (inside or s.pinned != null) {
            const cross = ui.Stroke{ .color = dim, .dash = .{ 4, 4 } };
            cv.line(pt(cross_x, top), pt(cross_x, bottom), cross);
            if (hover_y) {
                cv.line(pt(left, m.y), pt(right, m.y), cross);
                tag(c, right + 4, m.y, 72, fmt(c, "{d:.2}", .{scale.priceAt(m.y)}), ink, theme.bg);
            }
            tag(c, @max(4, cross_x - 46), bottom + 17, 92, bars[selected].date, ink, theme.bg);
        }
    }
};

fn compactHeader(c: *Context, bars: anytype, i: usize, w: f32, t: kit.Theme) void {
    const b = bars[i];
    label(c, 14, 6, fmt(c, "{d:.2}", .{b.c}), 22, t.fg, true);
    if (i > 0 and w >= 391) {
        const diff = b.c - bars[i - 1].c;
        const delta = kit.percent(c, t, diff / bars[i - 1].c * 100);
        label(c, 132, 13, delta.text, 13, delta.color.?, true);
    }
    label(c, w - 112, 13, b.date, 12, t.muted, true);
    for ([_][]const u8{ "开", "高", "低", "收" }, [_]f32{ b.o, b.h, b.l, b.c }, 0..) |title, v, k| {
        const x = 14 + f(k) * 91;
        if (x + 85 > w) break;
        label(c, x, 40, title, 12, t.muted, false);
        label(c, x + 19, 40, fmt(c, "{d:.2}", .{v}), 12, t.fg, true);
    }
    for ([_]usize{ 5, 20 }, [_]Color{ t.ma5, t.ma20 }, 0..) |n, col, k| {
        const x = 386 + f(k) * 114;
        if (x + 108 > w) break;
        if (average(bars, i, n)) |v| label(c, x, 40, fmt(c, "MA{d} {d:.2}", .{ n, v }), 12, col, true);
    }
}

fn header(c: *Context, bars: anytype, i: usize, w: f32, theme: kit.Theme) void {
    const ink = theme.fg;
    const dim = theme.muted;
    const b = bars[i];
    label(c, left, 70, fmt(c, "{d:.2}", .{b.c}), 28, ink, false);
    if (i > 0) {
        const diff = b.c - bars[i - 1].c;
        const sign: []const u8 = if (diff >= 0) "+" else "";
        label(c, 142, 82, fmt(c, "{s}{d:.2}  ({s}{d:.2}%)", .{ sign, diff, sign, diff / bars[i - 1].c * 100 }), 14, theme.change(diff), true);
    }
    label(c, w - 135, 81, b.date, 15, ink, true);
    for ([_][]const u8{ "开", "高", "低", "收" }, [_]f32{ b.o, b.h, b.l, b.c }, 0..) |name, value, j| {
        const x = left + f(j) * 98;
        label(c, x, 118, name, 12, dim, false);
        label(c, x + 21, 117, fmt(c, "{d:.2}", .{value}), 13, ink, true);
    }
    label(c, 418, 117, fmt(c, "VOL {d:.2}M", .{b.v / 1e6}), 13, dim, true);
    for ([_]usize{ 5, 20 }, [_]Color{ theme.ma5, theme.ma20 }, 0..) |n, col, j| {
        const t = if (average(bars, i, n)) |a| fmt(c, "MA{d} {d:.2}", .{ n, a }) else fmt(c, "MA{d} —", .{n});
        label(c, w - 257 + f(j) * 120, 117, t, 13, col, true);
    }
}

const TestBar = struct {
    date: []const u8 = "09:30",
    o: f32 = 20,
    h: f32 = 22,
    l: f32 = 17,
    c: f32 = 21,
    v: f32 = 10,
};

test "downsampled candlestick keeps open, extremes, final close, volume and last moving average" {
    var sample: [25]TestBar = @splat(.{});
    sample[20].o = 19;
    sample[21].l = 3;
    sample[22].h = 99;
    sample[24].c = 18;
    const bar = Candle.from(&sample, 20, 25, null);
    try std.testing.expect(bar.o == 19 and bar.c == 18 and bar.h == 99 and bar.l == 3);
    try std.testing.expect(bar.end == 24 and bar.v == 50);
    try std.testing.expectApproxEqAbs(@as(f32, 20.4), bar.ma[0].?, 0.0001);
    try std.testing.expectApproxEqAbs(@as(f32, 20.85), bar.ma[1].?, 0.0001);
}

test "rolling history matches raw OHLCV and averages across partial and whole blocks" {
    var bars: [1003]History.Bar = undefined;
    for (&bars, 0..) |*v, i| {
        const price = f(i * 71 % 149);
        v.* = .{ .date = "09:30", .o = price, .h = price + 2, .l = price - 1, .c = price + 1, .v = f(i * 127) + 0.25 };
    }
    var history = try History.init(std.testing.allocator, &bars);
    defer history.deinit(std.testing.allocator);
    for (0..33) |offset| {
        const slice = bars[offset..];
        for ([_]usize{ 0, 7, 16, 31, 244 }) |start| {
            for ([_]usize{ 1, 15, 16, 17, 32, 33, 201, slice.len - start }) |count| {
                const direct = Candle.from(slice, start, start + count, null);
                const indexed = Candle.from(slice, start, start + count, .{ .source = &history, .offset = offset });
                try std.testing.expectEqualDeep(direct, indexed);
            }
        }
    }
}

test "two independent panel charts, shrinking input and dense history" {
    const View = struct {
        charts: [2]Chart = .{ .{}, .{} },
        bars: []const TestBar,
        fn view(s: *@This(), c: *ui.Context) void {
            const root = ui.div(c).sizeFull();
            defer root.end();
            for (&s.charts, 0..) |*chart, i| {
                const r = ui.Rect{ .x = 30 + f(i) * 360, .y = 50, .w = 350, .h = 300 };
                const pane = ui.div(c).absolute().offset(r.x, r.y).w(r.w).h(r.h).clip();
                defer pane.end();
                chart.panel(c, s.bars, r, kit.Theme.dark);
            }
        }
    };
    const bars = try std.testing.allocator.alloc(TestBar, 100000);
    defer std.testing.allocator.free(bars);
    @memset(bars, .{});
    var s = View{ .bars = bars };
    s.charts[1].period(bars.len);
    var t: ui.Tester = undefined;
    try t.init(std.testing.allocator, .init(&s, View.view), .{ .width = 800, .height = 440 });
    defer t.deinit();
    t.move(535, 180);
    try std.testing.expect(s.charts[0].cursor == null and s.charts[1].cursor.? == 50000);
    try std.testing.expectEqual(50000, s.charts[1].selectedIndex(s.bars.len).?);
    t.scroll(535, 180, 90);
    try std.testing.expect(s.charts[1].count < 100000 and s.charts[0].count == 63);
    t.drag(130, 200, 230, 200);
    try std.testing.expect(s.charts[0].offset > 0);
    s.charts[0].locate(99999, 100000);
    s.bars = bars[0..90];
    try std.testing.expectEqual(89, s.charts[0].selectedIndex(s.bars.len).?);
    t.move(5, 5);
    t.frame();
    try std.testing.expect(s.charts[0].pinned == null);
    s.bars = bars[0..1];
    t.frame();
    try std.testing.expect(t.hasText("等待更多行情"));
    s.bars = bars[0..0];
    s.charts[1].locate(0, 0);
    try std.testing.expect(s.charts[1].selectedIndex(s.bars.len) == null);
    t.frame();
    try std.testing.expect(t.hasText("暂无行情"));
}
