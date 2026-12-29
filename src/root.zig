const std = @import("std");
pub const nano = @import("nanoui");
pub const ui = nano.ui;
pub const chart = @import("chart.zig");
pub const Chart = chart.Chart;
pub const History = chart.History;
pub const Grid = @import("grid.zig").Grid;
pub const VariableList = @import("variable_list.zig").VariableList;
pub const Column = @import("grid.zig").Column;
pub const Cell = @import("grid.zig").Cell;
pub const Workspace = @import("workspace.zig").Workspace;
pub const MacPacing = @import("macos_pacing.zig").MacPacing;
const widgets = @import("widgets.zig");
pub const Tone = widgets.Tone;
pub const Button = widgets.Button;
pub const button = widgets.button;
pub const badge = widgets.badge;
pub const status = widgets.status;
pub const notice = widgets.notice;
pub const metric = widgets.metric;
pub const detail = widgets.detail;
pub const timeline = widgets.timeline;
pub const placeholder = widgets.placeholder;
pub const search = widgets.search;
pub const drawer = widgets.drawer;
pub const Curve = @import("market.zig").Curve;
pub const Scatter = @import("scatter.zig").Scatter;
pub const depthRow = @import("market.zig").depthRow;
const Color = ui.Color;
const hex = Color.hex;

/// DirectComposition has no GDI fallback. Use it only on the local Windows console.
pub fn windowsComposition(init: std.process.Init) bool {
    if (@import("builtin").os.tag != .windows) return false;
    if (init.environ_map.contains("NANOUI_NO_D3D") or init.environ_map.contains("FINUI_STANDARD_PACING")) return false;
    const win = struct {
        extern "kernel32" fn WTSGetActiveConsoleSessionId() callconv(.winapi) u32;
        extern "kernel32" fn GetCurrentProcessId() callconv(.winapi) u32;
        extern "kernel32" fn ProcessIdToSessionId(pid: u32, session: *u32) callconv(.winapi) i32;
    };
    var session: u32 = undefined;
    return win.ProcessIdToSessionId(win.GetCurrentProcessId(), &session) != 0 and
        session == win.WTSGetActiveConsoleSessionId();
}

/// For opaque native views. Check the actual swap chain before exposing the window.
pub fn desktopWindow(app: *nano.App, init: std.process.Init, options: nano.WindowOptions) !*nano.Window {
    if (comptime @import("builtin").os.tag != .windows) return app.newWindow(options);
    if (!windowsComposition(init) or !app.gui or app.flags.hidden or !options.visible or
        options.content != .view or options.transparent or options.backdrop.isMaterial())
        return app.newWindow(options);

    // Setting the initial size can call the view even before newWindow returns.
    const paint = struct {
        fn empty(_: *nano.App, _: *ui.Context) void {}
        extern "user32" fn SendMessageW(hwnd: *anyopaque, msg: u32, wp: usize, lp: isize) callconv(.winapi) isize;
    };
    var hidden = options;
    hidden.visible = false;
    hidden.composition_ready = true;
    hidden.on_close = null;
    hidden.content = .{ .view = .init(app, paint.empty) };
    const win = app.newWindow(hidden) catch return app.newWindow(options);
    const surface = win.surface.?;
    surface.size_dirty = true;
    _ = paint.SendMessageW(@ptrCast(win.hwnd.?), 0x000F, 0, 0); // WM_PAINT
    if (surface.presenter == null or surface.presenter.?.comp == null or surface.gpu == null) {
        // NOREDIRECTIONBITMAP cannot be undone after CreateWindowExW.
        win.destroyNow();
        std.log.warn("FinUI: DirectComposition unavailable, using the standard window", .{});
        return app.newWindow(options);
    }
    win.view = options.content.view;
    surface.view = win.nativeView().?.view;
    win.on_close = options.on_close;
    surface.size_dirty = true;
    win.show();
    surface.requestFrame();
    return win;
}

pub const Theme = struct {
    bg: Color,
    fg: Color,
    muted: Color,
    surface: Color,
    line: Color,
    hover: Color,
    selected: Color,
    accent: Color,
    up: Color,
    down: Color,
    volume_up: Color,
    volume_down: Color,
    series: [4]Color,
    positive: Color = hex(0x31c6a0),
    warning: Color = hex(0xf2ba55),
    danger: Color = hex(0xfa6676),

    pub const dark = Theme{
        .bg = hex(0x0e0e10),
        .fg = hex(0xf5f5f6),
        .muted = hex(0xa1a1aa),
        .surface = hex(0x18181b),
        .line = hex(0x29292d),
        .hover = hex(0x27272b),
        .selected = hex(0x192943),
        .accent = hex(0x77aaff),
        .up = hex(0x31c6a0),
        .down = hex(0xfa6676),
        .volume_up = hex(0x1d6655),
        .volume_down = hex(0x853846),
        .series = .{ hex(0xf2ba55), hex(0xa894ff), hex(0x56cce1), hex(0xe98bb7) },
    };
    pub const light = Theme{
        .bg = hex(0xffffff),
        .fg = hex(0x18181b),
        .muted = hex(0x66666e),
        .surface = hex(0xf7f7f8),
        .line = hex(0xe6e6e9),
        .hover = hex(0xeeeeef),
        .selected = hex(0xe6f0ff),
        .accent = hex(0x1d57bc),
        .up = hex(0x008368),
        .down = hex(0xd33852),
        .volume_up = hex(0x8ad7c1),
        .volume_down = hex(0xf7acb5),
        .series = .{ hex(0xad6610), hex(0x7450d2), hex(0x08798e), hex(0xb5427d) },
        .positive = hex(0x007861),
        .warning = hex(0x955501),
        .danger = hex(0xbf2843),
    };
    pub fn redUp(self: Theme) Theme {
        var t = self;
        std.mem.swap(Color, &t.up, &t.down);
        std.mem.swap(Color, &t.volume_up, &t.volume_down);
        return t;
    }

    pub fn tone(self: Theme, role: Tone) Color {
        return switch (role) {
            .normal => self.fg,
            .muted => self.muted,
            .accent => self.accent,
            .gain => self.up,
            .loss => self.down,
            .ok => self.positive,
            .warning => self.warning,
            .error_state => self.danger,
        };
    }
    pub fn change(self: Theme, delta: f32) Color {
        return if (delta > 0) self.up else if (delta < 0) self.down else self.muted;
    }
};

pub fn percent(c: *ui.Context, t: Theme, value: ?f32) Cell {
    if (value == null or !std.math.isFinite(value.?)) return .{ .text = "—", .color = t.muted };
    const n = if (@abs(value.?) < 0.005) 0 else value.?;
    const sign: []const u8 = if (n > 0) "+" else "";
    return .{ .text = c.print("{s}{d:.2}%", .{ sign, n }), .color = t.change(n) };
}

pub fn segments(c: *ui.Context, t: Theme, rect: ui.Rect, labels: []const []const u8, active: ?usize) ?usize {
    if (labels.len == 0) return null;
    const strip = ui.div(c).absolute().offset(rect.x, rect.y).w(rect.w).h(rect.h).row().p(3).rounded(7).bg(t.hover);
    defer strip.end();
    var result: ?usize = null;
    const width = (rect.w - 6) / chart.f(labels.len);
    var previous: u64 = 0;
    var focus_next = false;
    for (labels, 0..) |text, i| {
        const b = ui.div(c).w(width).h(rect.h - 6).rounded(5).center().control();
        defer b.end();
        if (focus_next) {
            ui.focusId(c, b.id());
            focus_next = false;
        }
        const it = c.interact(b.index, .{ .focusable = true });
        c.addA11y(b.index, .tab, text, "", active == i, true);
        _ = b.bg(if (active == i) t.bg else if (it.hovered) t.surface else t.hover);
        ui.text(c, text, .{ .size = 12, .weight = .semibold, .color = if (active == i or it.hovered) t.fg else t.muted });
        if (it.clicked) {
            result = i;
            c.changed = true;
        }
        if (it.focused) {
            const left = c.input.key == .left or c.shortcut(.{ .key = ui.Shortcut.left });
            const right = c.input.key == .right or c.shortcut(.{ .key = ui.Shortcut.right });
            if (left or right) {
                if (left and i > 0) {
                    result = i - 1;
                    ui.focusId(c, previous);
                } else if (right and i + 1 < labels.len) {
                    result = i + 1;
                    focus_next = true;
                }
                c.input.key = null;
                c.changed = true;
            }
        }
        previous = b.id();
    }
    return result;
}

pub fn sparkline(cv: anytype, rect: ui.Rect, values: []const f32, color: Color) void {
    if (values.len < 2) return;
    var lo = std.math.inf(f32);
    var hi = -std.math.inf(f32);
    for (values) |v| {
        if (!std.math.isFinite(v)) continue;
        lo = @min(lo, v);
        hi = @max(hi, v);
    }
    var prev: ?ui.Point = null;
    for (values, 0..) |v, i| {
        if (!std.math.isFinite(v)) {
            prev = null;
            continue;
        }
        const fraction = if (hi == lo) 0.5 else (hi - v) / (hi - lo);
        const p = chart.pt(rect.x + rect.w * chart.f(i) / chart.f(values.len - 1), rect.y + fraction * rect.h);
        if (prev) |a| cv.line(a, p, .{ .color = color, .width = 1.4 });
        prev = p;
    }
}

/// Pass N+1 closing prices for an N-session change, including the base close.
pub fn quoteRow(c: *ui.Context, cv: anytype, t: Theme, rect: ui.Rect, symbol: []const u8, closes: []const f32, selected: bool) bool {
    const last = if (closes.len > 0 and std.math.isFinite(closes[closes.len - 1])) closes[closes.len - 1] else null;
    const ch = percent(c, t, if (last != null and closes.len > 1 and closes[0] != 0 and std.math.isFinite(closes[0])) (last.? / closes[0] - 1) * 100 else null);
    const price: []const u8 = if (last) |v| c.print("{d:.2}", .{v}) else "—";
    ui.key(c, symbol);
    const row = ui.div(c).absolute().offset(rect.x, rect.y).w(rect.w).h(rect.h).control();
    const it = c.interact(row.index, .{ .focusable = true });
    c.addA11y(row.index, .button, c.print("{s} {s} {s}", .{ symbol, price, ch.text }), "", selected, true);
    const color = if (selected) t.selected else if (it.hovered) t.hover else t.bg;
    const clicked = it.clicked;
    if (clicked) c.changed = true;
    row.end();
    cv.rect(rect, color, 0);
    if (selected) cv.rect(.{ .x = rect.x, .y = rect.y, .w = 3, .h = rect.h }, t.accent, 0);
    const mid = rect.y + rect.h / 2;
    chart.label(c, rect.x + 13, mid - 9, symbol, 13, t.fg, false);
    if (rect.w >= 270) sparkline(cv, .{ .x = rect.x + 72, .y = mid - 10, .w = rect.w - 239, .h = 20 }, closes, ch.color.?);
    if (rect.w >= 222) chart.label(c, rect.x + rect.w - 149, mid - 9, price, 13, t.fg, true);
    chart.label(c, rect.x + rect.w - 78, mid - 9, ch.text, 13, ch.color.?, true);
    return clicked;
}

test "close at the oldest and newest session stays visible" {
    _ = @import("grid.zig");
    _ = @import("scatter.zig");
    _ = @import("variable_list.zig");
    _ = @import("workspace.zig");
    _ = widgets;
    _ = @import("market.zig");
    var state = Chart{};
    state.locate(0, 309);
    try std.testing.expect(state.pinned == 0 and state.offset == 246);
    state.locate(308, 309);
    try std.testing.expect(state.pinned == 308 and state.offset == 0);
    state.period(21);
    try std.testing.expect(state.pinned == null and state.count == 21);
}

test "focused segments move once, and missing and rounded-zero percentages stay neutral" {
    const Scene = struct {
        active: usize = 1,
        fn view(s: *@This(), c: *ui.Context) void {
            const t = Theme.dark;
            if (segments(c, t, .{ .w = 200, .h = 30 }, &.{ "one", "two", "three" }, s.active)) |i| s.active = i;
            ui.text(c, percent(c, t, -0.0001).text, .{});
            ui.text(c, percent(c, t, std.math.inf(f32)).text, .{});
        }
    };
    var s = Scene{};
    var t: ui.Tester = undefined;
    try t.init(std.testing.allocator, .init(&s, Scene.view), .{ .width = 230, .height = 105 });
    defer t.deinit();
    t.settle(0.1);
    try std.testing.expect(t.hasText("0.00%") and t.hasText("—"));
    try t.clickText("two");
    try std.testing.expect(t.shortcut(.{ .key = ui.Shortcut.left }));
    try std.testing.expectEqual(0, s.active);
    t.key(.right);
    try std.testing.expectEqual(1, s.active);
    t.key(.right);
    try std.testing.expectEqual(2, s.active);
}
