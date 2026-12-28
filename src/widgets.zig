const std = @import("std");
const kit = @import("root.zig");
const ui = kit.ui;
const Theme = kit.Theme;
const Context = ui.Context;
const Str = []const u8;

pub const Tone = enum { normal, muted, accent, gain, loss, ok, warning, error_state };

pub const Button = struct {
    variant: enum { primary, subtle, ghost } = .subtle,
    enabled: bool = true,
    height: f32 = 30,
    width: ?f32 = null,
    help: Str = "",
};

pub fn button(c: *Context, t: Theme, name: Str, opts: Button) bool {
    const b = ui.div(c).h(opts.height).px(11).rounded(6).center();
    defer b.end();
    if (opts.width) |w| _ = b.w(w);
    if (opts.help.len > 0) _ = b.tooltip(opts.help, .{});
    c.addA11y(b.index, .button, name, "", false, opts.enabled);
    var ink = t.muted;
    var clicked = false;
    if (opts.enabled) {
        const hit = c.interact(b.control().index, .{ .focusable = true });
        clicked = hit.clicked;
        ink = if (opts.variant == .primary) t.bg else t.fg;
        if (opts.variant == .primary) {
            _ = b.bg(if (hit.pressed) t.muted else if (hit.hovered) t.accent else t.fg);
        } else if (opts.variant == .subtle or hit.hovered) {
            _ = b.bg(if (hit.pressed) t.selected else if (hit.hovered) t.line else t.hover);
        }
    } else _ = b.bg(t.surface);
    ui.text(c, name, .{ .color = ink, .size = 13, .weight = .semibold });
    if (clicked) c.changed = true;
    return clicked;
}

pub fn badge(c: *Context, t: Theme, name: Str, role: Tone) void {
    const ink = t.tone(role);
    const b = ui.div(c).h(22).px(8).rounded(4).center().bg(t.bg.mix(ink, 0.12));
    defer b.end();
    ui.text(c, name, .{ .color = ink, .size = 12, .weight = .semibold });
}

pub fn status(c: *Context, t: Theme, name: Str, role: Tone) void {
    const s = ui.div(c).h(24).row().itemsCenter().gap(7);
    defer s.end();
    ui.div(c).w(7).h(7).rounded(4).bg(t.tone(role)).end();
    ui.text(c, name, .{ .color = t.fg, .size = 12 });
}

pub fn notice(c: *Context, t: Theme, message: Str, role: Tone) void {
    const ink = t.tone(role);
    const line = ui.div(c).row().itemsCenter().gap(11).h(32).wFull().bg(t.bg.mix(ink, 0.09)).clip();
    defer line.end();
    ui.div(c).hFull().w(3).bg(ink).end();
    ui.text(c, message, .{ .size = 13, .color = ink, .weight = .medium });
}

/// Monetary strings keep the precision and unit chosen by the source.
pub fn metric(c: *Context, t: Theme, width: f32, title: Str, value: Str, role: Tone) void {
    const b = ui.div(c).w(width).h(65).column().px(16).py(7).gap(5).clip();
    defer b.end();
    ui.text(c, title, .{ .size = 12, .color = t.muted });
    ui.text(c, value, .{ .size = if (width < 170) 16 else 20, .mono = true, .color = t.tone(role), .weight = .semibold });
}

pub fn detail(c: *Context, t: Theme, title: Str, value: Str, role: Tone) void {
    const row = ui.div(c).wFull().h(29).row().itemsCenter().clip();
    defer row.end();
    ui.text(c, title, .{ .size = 13, .color = t.muted });
    ui.div(c).grow().end();
    ui.text(c, value, .{ .size = 13, .mono = true, .color = t.tone(role) });
}

pub fn timeline(c: *Context, t: Theme, time: Str, title: Str, detail_text: Str, role: Tone) void {
    const row = ui.div(c).wFull().h(54).row().gap(10).py(6).clip();
    defer row.end();
    ui.text(c, time, .{ .size = 12, .mono = true, .color = t.muted });
    const mark = ui.div(c).column().gap(4).center();
    ui.div(c).w(8).h(8).rounded(4).bg(t.tone(role)).end();
    ui.div(c).w(1).h(24).bg(t.line).end();
    mark.end();
    const content = ui.div(c).column().gap(4).grow();
    defer content.end();
    ui.text(c, title, .{ .size = 13, .weight = .semibold, .color = t.fg });
    ui.text(c, detail_text, .{ .size = 12, .color = t.muted });
}

pub fn placeholder(c: *Context, t: Theme, title: Str, hint: Str, role: Tone) void {
    const area = ui.div(c).sizeFull().column().center().gap(8).clip();
    defer area.end();
    ui.text(c, title, .{ .size = 15, .weight = .semibold, .color = t.tone(role) });
    if (hint.len != 0) ui.text(c, hint, .{ .size = 12, .color = t.muted });
}

/// Buffer and filtering policy stay with the application. Clearing also reports a change.
pub fn search(c: *Context, t: Theme, buf: *ui.TextBuffer, width: f32, hint: Str) ui.TextFieldResult {
    const area = ui.div(c).w(width).h(30).px(8).row().itemsCenter().gap(6).bg(t.bg).rounded(6).border(t.line);
    defer area.end();
    const icon = ui.canvas(c, .{ .width = .{ .px = 15 }, .height = .{ .px = 16 } });
    icon.circle(.{ .x = 6, .y = 7 }, 5, t.muted);
    icon.circle(.{ .x = 6, .y = 7 }, 3.5, t.bg);
    icon.line(.{ .x = 9, .y = 10 }, .{ .x = 13, .y = 14 }, .{ .width = 1.6, .color = t.muted });
    var result = ui.textField(c, buf, .{ .bare = true, .width = .{ .px = @max(10, width - 68) }, .placeholder = hint, .color = t.fg, .placeholder_color = t.muted, .caret_color = t.accent, .selection_color = t.accent.alpha(0.25), .size = 13 });
    if (result.focused) _ = area.border(t.accent);
    if (buf.text().len > 0) {
        const clear = ui.div(c).w(22).h(22).center().rounded(4).control();
        defer clear.end();
        c.addA11y(clear.index, .button, "清空搜索", "", false, true);
        if (clear.hovered()) _ = clear.bg(t.hover);
        ui.text(c, "×", .{ .size = 16, .color = t.muted });
        if (clear.clicked() or (result.focused and c.input.key == .escape)) {
            buf.clear();
            buf.focus();
            result.changed = true;
            c.input.key = null;
            c.changed = true;
        }
    }
    return result;
}

/// Call at the window root after the workspace. Body is clipped and vertically scrollable.
pub fn drawer(c: *Context, t: Theme, open: *bool, title: Str, width: f32, host: anytype, comptime body: fn (@TypeOf(host), *Context) void) void {
    if (!open.*) return;
    // The modal is the last child of the root. Keep Tab inside its contents.
    c.focusable_ids.clearRetainingCapacity();
    const w = @min(c.size.w, width);
    const shade = ui.div(c).absolute().fixed().offset(0, 0).sizeFull().layer(12).occlude().bg(ui.Color.black.alpha(0.32));
    const dismiss = shade.clicked();
    shade.end();
    const pane = ui.div(c).absolute().fixed().offset(c.size.w - w, 0).w(w).h(c.size.h).layer(13).occlude().bg(t.bg).column().shadowLg();
    defer pane.end();
    const bar = ui.div(c).wFull().h(48).row().px(14).itemsCenter().bg(t.surface);
    ui.text(c, title, .{ .size = 15, .weight = .semibold, .color = t.fg });
    ui.div(c).grow().end();
    const close = button(c, t, "关闭", .{ .variant = .ghost });
    bar.end();
    if (dismiss or close or c.input.key == .escape) {
        open.* = false;
        c.input.key = null;
        c.changed = true;
    }
    const content = ui.div(c).wFull().grow().column().p(16).scrollY();
    defer content.end();
    body(host, c);
}

test "market colors reverse without changing status and risk semantics" {
    const us = kit.Theme.dark;
    const cn = us.redUp();
    try std.testing.expectEqual(us.down, cn.change(1));
    try std.testing.expectEqual(us.up, cn.tone(.loss));
    try std.testing.expectEqual(us.tone(.ok), cn.tone(.ok));
    try std.testing.expectEqual(us.tone(.error_state), cn.tone(.error_state));
    try std.testing.expectEqual(us, cn.redUp());
}

test "native text, clear, disabled action and drawer" {
    const Scene = struct {
        query: ui.TextBuffer = .{},
        opened: bool = false,
        hits: usize = 0,
        fn content(_: *@This(), c: *Context) void {
            detail(c, Theme.dark, "Commission", "—", .warning);
            timeline(c, Theme.dark, "10:30", "Pending", "Receipt pending", .warning);
        }
        fn view(s: *@This(), c: *Context) void {
            const root = ui.div(c).sizeFull().column();
            defer root.end();
            const t = Theme.dark;
            _ = search(c, t, &s.query, 240, "Symbol");
            if (button(c, t, "Disabled", .{ .enabled = false })) s.hits += 1;
            if (button(c, t, "Details", .{})) s.opened = true;
            notice(c, t, "Stale", .warning);
            status(c, t, "Online", .ok);
            badge(c, t, "Paper", .accent);
            metric(c, t, 230, "NAV", "10,000", .normal);
            drawer(c, t, &s.opened, "Orders", 280, s, content);
        }
    };
    var scene = Scene{};
    defer scene.query.deinit();
    var t: ui.Tester = undefined;
    try t.init(std.testing.allocator, .init(&scene, Scene.view), .{ .width = 560, .height = 380 });
    defer t.deinit();
    t.click(56, 14);
    t.typeText("MSFT");
    try std.testing.expectEqualStrings("MSFT", scene.query.text());
    try t.clickText("×");
    try std.testing.expect(scene.query.text().len == 0);
    try t.clickText("Disabled");
    try std.testing.expectEqual(@as(usize, 0), scene.hits);
    try t.clickText("Details");
    try std.testing.expect(scene.opened and t.hasText("Commission"));
    t.key(.escape);
    try std.testing.expect(!scene.opened and !t.hasText("Commission"));
    try t.clickText("Details");
    try t.clickText("关闭");
    try std.testing.expect(!scene.opened);
    try t.clickText("Details");
    t.key(.tab);
    t.key(.tab);
    t.key(.enter);
    try std.testing.expect(!scene.opened);
}
