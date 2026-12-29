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
const Str = []const u8;

pub const Domain = struct {
    min: f32,
    max: f32,

    pub fn valid(d: Domain) bool {
        return std.math.isFinite(d.min) and std.math.isFinite(d.max) and d.min < d.max;
    }
};

/// Values and marker indices align to the original source, before pan or reduction.
pub const Line = struct {
    name: Str,
    color: Color,
    values: []const ?f32,
    width: f32 = 1.5,

    fn sample(line: Line, index: usize) ?f32 {
        return if (index < line.values.len) finite(line.values[index]) else null;
    }

    fn finite(v: ?f32) ?f32 {
        const value = v orelse return null;
        return if (std.math.isFinite(value)) value else null;
    }

    // Reduction must not draw a segment across a missing source value.
    fn hasGap(values: []const ?f32) bool {
        for (values) |v| if (!std.math.isFinite(v orelse return true)) return true;
        return false;
    }
};

pub const Level = struct {
    price: f32,
    color: Color,
    name: Str = "",
    dashed: bool = true,
    fit: bool = false,
    /// Only show this level while the associated source index is visible.
    index: ?usize = null,

    fn visible(level: Level, start: usize, end: usize) bool {
        const i = level.index orelse return true;
        return i >= start and i < end;
    }
};

pub const Marker = struct {
    index: usize,
    price: f32,
    color: Color,
    text: Str = "",
    shape: enum { dot, up, down } = .dot,
};

pub const Options = struct {
    lines: []const Line = &.{},
    levels: []const Level = &.{},
    markers: []const Marker = &.{},
    domain: ?Domain = null,
    show_axis: bool = true,
    show_close: bool = true,
    tick_count: ?usize = null,
    decimals: u3 = 2,
    format_tick: ?*const fn (*Context, f32) Str = null,

    fn headerWidth(o: Options) f32 {
        return 535 + f(o.decimals -| 2) * 32;
    }

    fn number(o: Options, c: *Context, value: f32) Str {
        return switch (o.decimals) {
            inline else => |n| c.print("{d:." ++ std.fmt.comptimePrint("{d}", .{n}) ++ "}", .{value}),
        };
    }
};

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

    fn contains(s: Scale, price: f32) bool {
        return price >= s.low and price <= s.high;
    }

    fn clipY(s: Scale, price: f32) f32 {
        return s.y(std.math.clamp(price, s.low, s.high));
    }

    fn segment(s: Scale, cv: anytype, a: ui.Point, b: ui.Point, style: ui.Stroke) void {
        if ((a.y < s.top and b.y < s.top) or (a.y > s.bottom and b.y > s.bottom)) return;
        if (@min(a.y, b.y) >= s.top and @max(a.y, b.y) <= s.bottom) return cv.line(a, b, style);
        const y0 = std.math.clamp(a.y, s.top, s.bottom);
        const y1 = std.math.clamp(b.y, s.top, s.bottom);
        const slope = (b.x - a.x) / (b.y - a.y);
        cv.line(pt(a.x + (y0 - a.y) * slope, y0), pt(b.x + (y1 - b.y) * slope, y1), style);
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

        fn add(b: *Block, x: anytype) void {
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

// Reduce only the drawing. Cursor values and overlays use the original indices.
const Candle = struct {
    o: f32,
    h: f32,
    l: f32,
    c: f32,
    v: f32,
    end: usize,
    valid: bool,

    fn from(bars: anytype, begin: usize, end: usize, window: ?Window) Candle {
        const first = bars[begin];
        const close = bars[end - 1].c;
        const block = if (window) |w| w.source.aggregate(w.offset + begin, w.offset + end) else blk: {
            var b = History.Block{ .high = first.h, .low = first.l, .volume = first.v };
            for (bars[begin + 1 .. end]) |bar| b.add(bar);
            break :blk b;
        };
        return .{
            .o = first.o,
            .h = block.high,
            .l = block.low,
            .c = close,
            .v = @floatCast(block.volume),
            .end = end - 1,
            .valid = std.math.isFinite(first.o) and std.math.isFinite(close) and std.math.isFinite(block.high) and std.math.isFinite(block.low),
        };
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
                const desired = std.math.clamp((f(s.count) + s.zoom_remainder) * @exp(-power) / @max(in.zoom, 0.1), 2, f(total));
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
        s.drawWith(c, cv, bars, w, h, theme, .{});
    }

    pub fn drawWith(s: *Chart, c: *Context, cv: anytype, bars: anytype, w: f32, h: f32, theme: kit.Theme, opt: Options) void {
        const compact = w < opt.headerWidth() or h < 340;
        s.render(c, cv, bars, .{ .w = w, .h = h }, theme, compact, null, opt);
    }

    /// Fill a panel's content area. The origin in rect is in window coordinates.
    pub fn panel(s: *Chart, c: *Context, bars: anytype, rect: ui.Rect, theme: kit.Theme) void {
        s.panelWith(c, bars, rect, theme, .{});
    }

    pub fn panelWith(s: *Chart, c: *Context, bars: anytype, rect: ui.Rect, theme: kit.Theme, opt: Options) void {
        const cv = ui.canvas(c, .{ .width = .fill, .height = .fill, .wheel = true });
        s.render(c, cv, bars, rect, theme, true, null, opt);
    }

    pub fn historyPanel(s: *Chart, c: *Context, history: *const History, first: usize, end: usize, rect: ui.Rect, theme: kit.Theme) void {
        s.historyPanelWith(c, history, first, end, rect, theme, .{});
    }

    pub fn historyPanelWith(s: *Chart, c: *Context, history: *const History, first: usize, end: usize, rect: ui.Rect, theme: kit.Theme, opt: Options) void {
        const cv = ui.canvas(c, .{ .width = .fill, .height = .fill, .wheel = true });
        s.render(c, cv, history.bars[first..end], rect, theme, true, .{ .source = history, .offset = first }, opt);
    }

    fn render(s: *Chart, c: *Context, cv: anytype, bars: anytype, rect: ui.Rect, theme: kit.Theme, compact: bool, window: ?Window, opt: Options) void {
        const w = rect.w;
        const h = rect.h;
        const top: f32 = if (compact) 70 else 152;
        const bottom = h - (if (compact) @as(f32, 34) else 74);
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
        if (opt.domain) |d| if (!d.valid()) {
            s.drag = null;
            label(c, 14, 12, "价格范围无效", 12, theme.muted, false);
            return;
        };
        const origin = if (window) |win| win.offset else 0;
        const axis_width: f32 = if (opt.show_axis) 84 + f(opt.decimals -| 2) * 8 else 12;
        const right = w - axis_width;
        const width = right - left;
        const split = bottom - (bottom - top) * 0.21;
        const m = pt(c.input.mouse.x - rect.x, c.input.mouse.y - rect.y);
        const inside = pointerInPlot(c, .{ .x = left, .y = top, .w = width, .h = bottom - top }, m);
        if (s.count < 2 or s.count > bars.len) s.period(@min(s.count, bars.len));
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
        if (compact) compactHeader(c, bars, selected, w, theme, opt) else header(c, bars, selected, w, theme, opt);
        legend(c, opt, origin + selected, w, compact, dim);
        const n = @min(s.count, @as(usize, @intFromFloat(@floor(width / 1.5))));
        const step = width / f(n);
        const candles = c.alloc().alloc(Candle, n) catch unreachable;
        var lo = std.math.inf(f32);
        var hi = -std.math.inf(f32);
        var max_v: f32 = 1;
        const indexed = if (s.count / n >= History.stride * 2) window else null;
        var begin = start;
        for (candles, 0..) |*b, i| {
            const limit = if (s.count == n) begin + 1 else start + (i + 1) * s.count / n;
            b.* = Candle.from(bars, begin, limit, indexed);
            begin = limit;
            if (!b.valid) continue;
            lo = @min(lo, b.l);
            hi = @max(hi, b.h);
            max_v = @max(max_v, b.v);
        }
        if (lo > hi) return;
        const domain = opt.domain orelse blk: {
            for (opt.lines) |line| {
                for (candles) |b| {
                    const index = origin + b.end;
                    if (index >= line.values.len) break;
                    const v = Line.finite(line.values[index]) orelse continue;
                    lo = @min(lo, v);
                    hi = @max(hi, v);
                }
            }
            for (opt.levels) |level| if (level.fit and level.visible(origin + start, origin + end) and std.math.isFinite(level.price)) {
                lo = @min(lo, level.price);
                hi = @max(hi, level.price);
            };
            const pad = @max((hi - lo) * 0.08, std.math.pow(f32, 10, -f(opt.decimals)), @abs(hi) * 0.00001);
            break :blk Domain{ .min = lo - pad, .max = hi + pad };
        };
        const scale = Scale{ .low = domain.min, .high = domain.max, .top = top, .bottom = split };
        const price = bars[end - 1].c;
        const last_y = if (opt.show_close and scale.contains(price)) scale.y(price) else -100;
        const hover_y = inside and m.y < split;
        const span = scale.high - scale.low;
        const tick = if (opt.tick_count) |ticks| span / f(std.math.clamp(ticks, 2, 64) - 1) else blk: {
            const raw = span / @max(3, @floor((split - top) / 57));
            const unit = std.math.pow(f32, 10, @floor(@log10(raw)));
            const factor: f32 = if (raw <= unit * 1.5) 1 else if (raw <= unit * 3) 2 else if (raw <= unit * 7) 5 else 10;
            break :blk unit * factor;
        };
        const first_tick = if (opt.tick_count == null) @ceil(scale.low / tick) * tick else scale.low;
        for (0..64) |k| {
            const level = first_tick + tick * f(k);
            if (level > scale.high + tick * 0.0001) break;
            const y = scale.y(level);
            cv.line(pt(left, y), pt(right, y), .{ .color = grid });
            if (opt.show_axis and @abs(y - last_y) > 19 and (!hover_y or @abs(y - m.y) > 19))
                label(c, right + 12, y - 8, if (opt.format_tick) |fmt_tick| fmt_tick(c, level) else opt.number(c, level), 12, dim, true);
        }
        cv.line(pt(left, split), pt(right, split), .{ .color = grid });
        cv.line(pt(left, bottom), pt(right, bottom), .{ .color = grid });
        const stride: usize = @intFromFloat(@ceil(115 / step));
        const bw = @max(1, @min(28, step * 0.70));
        const cross_x = left + (f(selected - start) + 0.5) * raw_step;
        for (candles, 0..) |b, i| {
            const x = left + (f(i) + 0.5) * step;
            if ((n - 1 - i) % stride == 0 and x >= 42) {
                cv.line(pt(x, top), pt(x, bottom), .{ .color = grid });
                if ((!inside and s.pinned == null) or @abs(x - cross_x) > 86) label(c, x - 34, bottom + 10, bars[b.end].date, 11, dim, true);
            }
            if (!b.valid) continue;
            const color = if (b.c >= b.o) up else down;
            const v_h = if (std.math.isFinite(b.v)) @max(0, b.v) / max_v * (bottom - split - 6) else 0;
            cv.rect(.{ .x = x - bw / 2, .y = bottom - v_h, .w = bw, .h = v_h }, if (b.c >= b.o) theme.volume_up else theme.volume_down, 0);
            if (b.h < scale.low or b.l > scale.high) continue;
            cv.line(pt(x, scale.clipY(b.h)), pt(x, scale.clipY(b.l)), .{ .color = color, .width = 1 });
            if (@max(b.o, b.c) < scale.low or @min(b.o, b.c) > scale.high) continue;
            const yo = scale.clipY(b.o);
            const yc = scale.clipY(b.c);
            cv.rect(.{ .x = x - bw / 2, .y = @min(yo, yc, split - 1), .w = bw, .h = @max(1, @abs(yo - yc)) }, color, 0.6);
        }
        for (opt.lines) |line| {
            var prev: ?ui.Point = null;
            var from = origin + start;
            for (candles, 0..) |b, i| {
                const index = origin + b.end;
                if (index >= line.values.len) break;
                const price_at = Line.finite(line.values[index]) orelse {
                    prev = null;
                    continue;
                };
                const p = pt(left + (f(i) + 0.5) * step, scale.y(price_at));
                if (prev) |last| {
                    if (!Line.hasGap(line.values[from..index])) scale.segment(cv, last, p, .{ .color = line.color, .width = line.width });
                }
                from = index + 1;
                prev = p;
            }
        }
        if (last_y >= 0) {
            const last_color = if (price >= bars[end - 2].c) up else down;
            cv.line(pt(left, last_y), pt(right, last_y), .{ .color = last_color, .dash = .{ 3, 5 }, .width = 0.8 });
            if (opt.show_axis and (!hover_y or @abs(m.y - last_y) > 23)) tag(c, right + 4, last_y, axis_width - 12, opt.number(c, price), last_color, theme.bg);
        }
        drawAnnotations(c, cv, opt, scale, origin + start, origin + end, right, theme);
        if (opt.show_axis) {
            label(c, right + 12, split + 4, "VOL", 11, dim, true);
            if (bottom - split > 38) label(c, right + 12, split + 21, fmt(c, "{d:.1}M", .{max_v / 1e6}), 11, dim, true);
        }
        if (inside or s.pinned != null) {
            const cross = ui.Stroke{ .color = dim, .dash = .{ 4, 4 } };
            cv.line(pt(cross_x, top), pt(cross_x, bottom), cross);
            if (hover_y) {
                cv.line(pt(left, m.y), pt(right, m.y), cross);
                if (opt.show_axis) tag(c, right + 4, m.y, axis_width - 12, opt.number(c, scale.priceAt(m.y)), ink, theme.bg);
            }
            tag(c, @max(4, cross_x - 46), bottom + 17, 92, bars[selected].date, ink, theme.bg);
        }
    }
};

fn drawAnnotations(c: *Context, cv: anytype, opt: Options, scale: Scale, start: usize, end: usize, right: f32, theme: kit.Theme) void {
    const labels = c.alloc().alloc(f32, opt.levels.len) catch unreachable;
    var used: usize = 0;
    for (opt.levels) |level| {
        if (!level.visible(start, end) or !scale.contains(level.price)) continue;
        const y = scale.y(level.price);
        var stroke = ui.Stroke{ .color = level.color, .width = 1 };
        if (level.dashed) stroke.dash = .{ 4, 4 };
        cv.line(pt(left, y), pt(right, y), stroke);
        const text = if (level.name.len != 0) c.print("{s} {s}", .{ level.name, opt.number(c, level.price) }) else opt.number(c, level.price);
        const width = ui.measureText(c, text, .{ .size = 12, .mono = true, .weight = .semibold }, null).w + 14;
        if (width > right - left) continue;
        const pos = std.math.clamp(y, scale.top + 11, scale.bottom - 11);
        var label_y: ?f32 = null;
        for (0..used * 2 + 1) |k| {
            const test_y = pos + (if (k % 2 == 0) @as(f32, 23) else -23) * f((k + 1) / 2);
            if (test_y < scale.top + 11 or test_y > scale.bottom - 11) continue;
            for (labels[0..used]) |other| {
                if (@abs(other - test_y) < 22) break;
            } else {
                label_y = test_y;
                break;
            }
        }
        const dest = label_y orelse continue;
        labels[used] = dest;
        used += 1;
        if (dest != pos) cv.line(pt(left + 2, y), pt(left + 2, dest), stroke);
        tag(c, left, dest, width, text, level.color, theme.bg);
    }
    for (opt.markers) |marker| {
        if (marker.index < start or marker.index >= end or !scale.contains(marker.price)) continue;
        const x = left + (f(marker.index - start) + 0.5) * (right - left) / f(end - start);
        const y = scale.y(marker.price);
        const dy: f32 = if (marker.shape == .down) -1 else 1;
        if (marker.shape == .dot) {
            cv.circle(pt(x, y), 4, marker.color);
        } else {
            const stroke = ui.Stroke{ .color = marker.color, .width = 2 };
            cv.line(pt(x, y), pt(x, y + 12 * dy), stroke);
            cv.line(pt(x - 5, y + 6 * dy), pt(x, y), stroke);
            cv.line(pt(x + 5, y + 6 * dy), pt(x, y), stroke);
        }
        if (marker.text.len != 0) {
            const width = ui.measureText(c, marker.text, .{ .size = 11, .mono = true }, null).w;
            const text_y = std.math.clamp(y + 22 * dy - 7, scale.top, scale.bottom - 14);
            label(c, @max(left, @min(right - width, x - width / 2)), text_y, marker.text, 11, marker.color, true);
        }
    }
}

fn legend(c: *Context, opt: Options, index: usize, w: f32, compact: bool, dim: Color) void {
    var x: f32 = if (compact) 14 + 4 * (91 + f(opt.decimals -| 2) * 8) + 8 else opt.headerWidth();
    for (opt.lines) |line| {
        if (x >= w - 8) break;
        const value = line.sample(index);
        const text = c.print("{s} {s}", .{ line.name, if (value) |v| opt.number(c, v) else "—" });
        const width = ui.measureText(c, text, .{ .size = 12, .mono = true }, null).w;
        if (x + width > w - 8) break;
        label(c, x, if (compact) 40 else 118, text, 12, if (value != null) line.color else dim, true);
        x += width + 16;
    }
}

fn compactHeader(c: *Context, bars: anytype, i: usize, w: f32, t: kit.Theme, opt: Options) void {
    const b = bars[i];
    const extra = f(opt.decimals -| 2);
    label(c, 14, 6, opt.number(c, b.c), 22, t.fg, true);
    if (i > 0 and bars[i - 1].c != 0 and w >= 391 + 14 * extra) {
        const diff = b.c - bars[i - 1].c;
        const delta = kit.percent(c, t, diff / bars[i - 1].c * 100);
        label(c, 132 + 14 * extra, 13, delta.text, 13, delta.color.?, true);
    }
    label(c, w - 112, 13, b.date, 12, t.muted, true);
    for ([_][]const u8{ "开", "高", "低", "收" }, [_]f32{ b.o, b.h, b.l, b.c }, 0..) |title, v, k| {
        const x = 14 + f(k) * (91 + 8 * extra);
        if (x + 85 + 8 * extra > w) break;
        label(c, x, 40, title, 12, t.muted, false);
        label(c, x + 19, 40, opt.number(c, v), 12, t.fg, true);
    }
}

fn header(c: *Context, bars: anytype, i: usize, w: f32, theme: kit.Theme, opt: Options) void {
    const ink = theme.fg;
    const dim = theme.muted;
    const b = bars[i];
    label(c, left, 70, opt.number(c, b.c), 28, ink, false);
    if (i > 0 and bars[i - 1].c != 0) {
        const diff = b.c - bars[i - 1].c;
        const sign: []const u8 = if (diff > 0) "+" else "";
        const delta = kit.percent(c, theme, diff / bars[i - 1].c * 100);
        label(c, 142 + f(opt.decimals -| 2) * 18, 82, fmt(c, "{s}{s}  ({s})", .{ sign, opt.number(c, diff), delta.text }), 14, theme.change(diff), true);
    }
    label(c, w - 135, 81, b.date, 15, ink, true);
    for ([_][]const u8{ "开", "高", "低", "收" }, [_]f32{ b.o, b.h, b.l, b.c }, 0..) |name, value, j| {
        const x = left + f(j) * (98 + f(opt.decimals -| 2) * 8);
        label(c, x, 118, name, 12, dim, false);
        label(c, x + 21, 117, opt.number(c, value), 13, ink, true);
    }
    label(c, 418 + f(opt.decimals -| 2) * 32, 117, fmt(c, "VOL {d:.2}M", .{b.v / 1e6}), 13, dim, true);
}

const TestBar = struct {
    date: []const u8 = "09:30",
    o: f32 = 20,
    h: f32 = 22,
    l: f32 = 17,
    c: f32 = 21,
    v: f32 = 10,
};

test "downsampled candlestick keeps open, extremes, final close and volume" {
    var sample: [25]TestBar = @splat(.{});
    sample[20].o = 19;
    sample[21].l = 3;
    sample[22].h = 99;
    sample[24].c = 18;
    const bar = Candle.from(&sample, 20, 25, null);
    try std.testing.expect(bar.o == 19 and bar.c == 18 and bar.h == 99 and bar.l == 3);
    try std.testing.expect(bar.end == 24 and bar.v == 50);
}

test "rolling history matches raw OHLCV across partial and whole blocks" {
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

test "external levels and lines use full history indices without changing bar data" {
    const Scene = struct {
        chart: Chart = .{ .count = 4 },
        history: History,
        options: Options = .{},

        fn tick(_: *Context, _: f32) Str {
            return "tick";
        }

        fn view(s: *@This(), c: *Context) void {
            const box = ui.div(c).sizeFull();
            defer box.end();
            s.chart.historyPanelWith(c, &s.history, 3, 7, .{ .w = 900, .h = 360 }, kit.Theme.dark, s.options);
        }
    };
    const bars: [8]History.Bar = @splat(.{ .o = 8, .h = 10, .l = 7, .c = 9, .v = 0, .date = "day" });
    var scene = Scene{ .history = try History.init(std.testing.allocator, &bars) };
    defer scene.history.deinit(std.testing.allocator);
    var tester: ui.Tester = undefined;
    try tester.init(std.testing.allocator, .init(&scene, Scene.view), .{ .width = 900, .height = 360 });
    defer tester.deinit();
    tester.frame();
    try std.testing.expect(!tester.hasText("custom 9.125"));
    const line = Line{ .name = "custom", .color = kit.Theme.dark.accent, .values = &.{ 100, 20, 11, 4, null, 8, 9.125, std.math.nan(f32) } };
    try std.testing.expect(line.sample(4) == null and line.sample(7) == null and line.sample(8) == null);
    scene.options = .{
        .decimals = 3,
        .format_tick = Scene.tick,
        .domain = .{ .min = 6, .max = 10 },
        .lines = &.{line},
        .levels = &.{.{ .name = "ref", .price = 8.5, .color = line.color, .index = 6 }},
        .markers = &.{
            .{ .index = 1, .price = 8, .color = line.color, .text = "before" },
            .{ .index = 5, .price = 9, .color = line.color, .text = "here" },
            .{ .index = 6, .price = 77, .color = line.color, .text = "high" },
        },
    };
    tester.frame();
    try std.testing.expect(tester.hasText("tick") and tester.hasText("custom 9.125") and tester.hasText("ref 8.500"));
    try std.testing.expect(tester.hasText("here") and !tester.hasText("before") and !tester.hasText("high"));
    scene.chart.locate(1, 4);
    scene.options.show_axis = false;
    tester.frame();
    try std.testing.expect(!tester.hasText("tick") and tester.hasText("custom —"));
    scene.chart.period(2);
    scene.chart.offset = 1;
    tester.frame();
    try std.testing.expect(!tester.hasText("ref 8.500") and tester.hasText("here"));
    try std.testing.expectEqual(@as(f32, 9), scene.history.bars[6].c);
}

test "compact canvas zooms below twelve bars and preserves gaps inside reduced columns" {
    const Scene = struct {
        chart: Chart = .{ .count = 1000 },
        values: [1000]?f32 = @splat(20),
        const bars: [1000]TestBar = @splat(.{});

        fn view(s: *@This(), c: *Context) void {
            const box = ui.div(c).sizeFull();
            defer box.end();
            const cv = ui.canvas(c, .{ .width = .fill, .height = .fill, .wheel = true });
            const t = kit.Theme.dark;
            s.chart.drawWith(c, cv, &bars, c.size.w, c.size.h, t, .{
                .lines = &.{.{ .name = "line", .values = &s.values, .color = t.accent }},
            });
        }
    };
    var s = Scene{};
    var t: ui.Tester = undefined;
    try t.init(std.testing.allocator, .init(&s, Scene.view), .{ .width = 408, .height = 280 });
    defer t.deinit();
    t.settle(0.1);
    try std.testing.expect(t.hasText("09:30"));
    const continuous = t.instances.items.len;
    // Five bars per column. The missing value lies between two sampled endpoints.
    for ([_]?f32{ null, std.math.nan(f32), std.math.inf(f32) }) |missing| {
        s.values[12] = missing;
        t.frame();
        try std.testing.expectEqual(continuous - 1, t.instances.items.len);
    }
    s.chart.period(6);
    t.moveTo(140, 125);
    t.scroll(140, 125, 100);
    try std.testing.expect(s.chart.cursor != null and s.chart.count < 6);
    t.resize(200, 150);
    try std.testing.expect(s.chart.cursor == null and t.hasText("请放大图表面板"));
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
