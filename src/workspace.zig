const std = @import("std");
const kit = @import("root.zig");
const ui = kit.ui;
const dock = ui.dock;
const Id = dock.PanelId;

/// The caller owns the catalog and the initial layout. Only the active contents
/// of each group are built. The host can keep a Tree value for an in-memory reset.
pub const Workspace = struct {
    tree: dock.Tree,
    state: dock.State = .{},
    solo: ?Id = null,

    pub fn init(tree: dock.Tree) Workspace {
        var ws: Workspace = .{ .tree = tree };
        ws.tree.metrics = .{ .header_height = 36, .border = 0, .bottom_inset = 0, .divider = 4, .grab_slop = 2 };
        return ws;
    }

    pub fn focus(ws: *Workspace, id: Id) void {
        ws.tree.focus(id);
        if (ws.solo != null) ws.solo = id;
    }

    pub fn maximize(ws: *Workspace, id: Id) void {
        if (ws.solo != null and ws.tree.groupOf(ws.solo.?) == ws.tree.groupOf(id)) {
            ws.solo = null;
        } else {
            ws.tree.focus(id);
            ws.solo = id;
        }
    }

    /// host.panel(context, id, window_rect) draws in a clipped, panel-local column.
    pub fn draw(ws: *Workspace, c: *ui.Context, t: kit.Theme, host: anytype) void {
        const Hooks = struct {
            ws: *Workspace,
            t: kit.Theme,
            host: @TypeOf(host),
            reorder: ?struct { from: Id, to: Id, after: bool } = null,
            compact: bool = false,
            widths: [@typeInfo(@FieldType(dock.Node, "tabs")).array.len]f32 = undefined,
            extra: f32 = 0,

            pub fn tab(self: *@This(), ctx: *ui.Context, id: Id, state: dock.TabState) void {
                const theme = self.t;
                const label = self.ws.tree.title(id);
                const style = ui.TextStyle{ .size = 13, .weight = .semibold };
                var text_width: f32 = undefined;
                var w: f32 = undefined;
                if (state.ghost) {
                    text_width = ui.measureText(ctx, label, style, null).w;
                    w = text_width + 24;
                } else {
                    const group = self.ws.tree.groupOf(id).?;
                    const space = @max(0, self.ws.state.layout.group(group).?.header.w - 32);
                    const node = &self.ws.tree.nodes[group];
                    const tabs = node.tabs[0..node.tab_count];
                    const index = std.mem.indexOfScalar(Id, tabs, id).?;
                    if (index == 0) {
                        var total: f32 = 0;
                        for (tabs, 0..) |p, i| {
                            self.widths[i] = ui.measureText(ctx, self.ws.tree.title(p), style, null).w;
                            total += @max(52, self.widths[i] + 6);
                        }
                        self.extra = @min(18, (space - total) / kit.chart.f(tabs.len));
                        self.compact = tabs.len > 1 and total > space;
                    }
                    if (self.compact and !state.active) return;
                    text_width = self.widths[index];
                    const limit = if (self.compact) @max(0, space - 32) else @max(52, text_width + 6) + self.extra;
                    w = @min(text_width + 24, limit);
                }
                const item = ui.div(ctx).h(34).w(w).clip();
                defer item.end();
                if (w < text_width + 4) {
                    _ = item.px(2).row().itemsCenter().tooltip(label, .{});
                } else _ = item.center();
                if (state.active or state.ghost) {
                    _ = item.bg(theme.bg);
                    ui.div(ctx).absolute().offset(0, 32).wFull().h(2).bg(theme.accent).end();
                } else if (state.hovered) _ = item.bg(theme.hover);
                ui.text(ctx, label, .{ .size = 13, .weight = .semibold, .truncate = .ellipsis, .color = if (state.active or state.hovered or state.ghost) theme.fg else theme.muted });
                if (state.ghost or !self.ws.state.dragging) return;
                const from = self.ws.state.press_panel.?;
                const rect = ctx.rects.get(item.id()) orelse return;
                if (from == id or !rect.contains(ctx.input.mouse) or self.ws.tree.groupOf(from) != self.ws.tree.groupOf(id)) return;
                const after = ctx.input.mouse.x >= rect.x + rect.w / 2;
                ui.div(ctx).absolute().offset(if (after) w - 3 else 0, 3).w(3).h(28).bg(theme.accent).end();
                if (ctx.input.released) self.reorder = .{ .from = from, .to = id, .after = after };
            }

            pub fn content(self: *@This(), ctx: *ui.Context, id: Id, rect: ui.Rect) void {
                self.host.panel(ctx, id, rect);
            }

            pub fn header(self: *@This(), ctx: *ui.Context, id: Id, _: ui.Rect) void {
                if (self.compact) self.more(ctx, id);
                const b = ui.div(ctx).w(32).h(34).center().control();
                defer b.end();
                const maximized = self.ws.solo != null;
                const it = ctx.interact(b.index, .{ .focusable = true });
                const help: []const u8 = if (maximized) "还原面板" else "放大面板";
                ctx.addA11y(b.index, .button, help, "", false, true);
                _ = b.tooltip(help, .{});
                ui.text(ctx, if (maximized) "↙" else "↗", .{ .size = 15, .color = if (it.hovered) self.t.accent else self.t.muted });
                if (it.clicked) {
                    self.ws.maximize(id);
                    ctx.changed = true;
                }
            }

            fn more(self: *@This(), ctx: *ui.Context, id: Id) void {
                const node = &self.ws.tree.nodes[self.ws.tree.groupOf(id).?];
                const state = ctx.state(struct { open: bool = false, index: usize = 0 }, "tab-menu");
                const button = ui.div(ctx).w(32).h(34).center().control();
                const it = ctx.interact(button.index, .{ .focusable = true });
                ctx.addA11y(button.index, .button, "切换面板", "", state.open, true);
                _ = button.tooltip("切换面板", .{});
                ui.text(ctx, "▾", .{ .size = 16, .color = if (it.hovered or state.open) self.t.accent else self.t.fg });
                button.end();
                if (it.clicked) {
                    state.open = !state.open;
                    state.index = node.active_tab;
                    ctx.changed = true;
                }
                if (!state.open) return;
                const pop = kit.nano.kit.popover(ctx, "all-panels", &state.open, it.rect, .{
                    .width = @min(204, ctx.size.w - 16),
                    .placement = .bottom_end,
                    .padding = 5,
                }) orelse return;
                defer pop.end();
                _ = pop.div.bg(self.t.surface).border(self.t.line);
                const tabs = node.tabs[0..node.tab_count];
                if (ctx.input.key == .escape) {
                    state.open = false;
                    ctx.input.key = null;
                    ctx.changed = true;
                }
                if (!state.open) return;
                if (ctx.input.key == .down or ctx.input.key == .up) {
                    const step = if (ctx.input.key == .down) 1 else tabs.len - 1;
                    state.index = (state.index + step) % tabs.len;
                    ctx.input.key = null;
                    ctx.changed = true;
                }
                const list = ui.div(ctx).wFull().h(@min(kit.chart.f(tabs.len) * 30, ctx.size.h - 32)).column().scrollY();
                defer list.end();
                for (tabs, 0..) |p, idx| {
                    const option = ui.div(ctx).wFull().h(30).row().px(9).itemsCenter().rounded(4).control();
                    defer option.end();
                    if (idx == state.index) ui.focusId(ctx, option.id());
                    const pick = ctx.interact(option.index, .{ .focusable = true });
                    const title = self.ws.tree.title(p);
                    ctx.addA11y(option.index, .tab, title, "", p == id, true);
                    if (pick.hovered or pick.focused) _ = option.bg(self.t.hover);
                    ui.text(ctx, title, .{ .size = 13, .color = if (p == id) self.t.accent else self.t.fg, .truncate = .ellipsis });
                    if (pick.clicked) {
                        self.ws.focus(p);
                        state.open = false;
                        ctx.changed = true;
                    }
                }
            }
        };
        var hooks: Hooks = .{ .ws = ws, .t = t, .host = host };
        dock.view(c, &ws.tree, &ws.state, .{
            .background = t.line,
            .panel = t.bg,
            .header = t.surface,
            .radius = 0,
            .tab_inset = 0,
            .tab_gap = 0,
            .divider_hot = t.accent,
            .drop = t.accent.alpha(0.15),
            .drop_border = t.accent,
            .solo = ws.solo,
        }, &hooks, Hooks);
        if (hooks.reorder) |r| {
            const node = &ws.tree.nodes[ws.tree.groupOf(r.from).?];
            const tabs = node.tabs[0..node.tab_count];
            var i = std.mem.indexOfScalar(Id, tabs, r.from).?;
            const gap = std.mem.indexOfScalar(Id, tabs, r.to).? + @as(usize, @intFromBool(r.after));
            const to = if (i < gap) gap - 1 else gap;
            if (i == to) return;
            while (i != to) {
                const next = if (i < to) i + 1 else i - 1;
                std.mem.swap(Id, &tabs[i], &tabs[next]);
                i = next;
            }
            node.active_tab = @intCast(to);
            ws.state.moved += 1;
            c.changed = true;
        }
    }
};

test "split resize, tab reorder and dock, maximize and restore" {
    const Scene = struct {
        ws: Workspace,
        pub fn panel(_: *@This(), c: *ui.Context, id: Id, r: ui.Rect) void {
            ui.text(c, c.print("body {d}", .{id}), .{});
            std.debug.assert(r.h > 0 and r.w > 0);
        }
        fn view(s: *@This(), c: *ui.Context) void {
            s.ws.draw(c, kit.Theme.dark, s);
        }
    };
    const catalog = [_]dock.PanelInfo{ .{ .title = "Prices" }, .{ .title = "Orders" }, .{ .title = "Fills" } };
    var tree = dock.Tree.init(&catalog);
    try std.testing.expect(tree.insert(0, null) and tree.split(1, 0, .right) and tree.tabBehind(2, 1));
    var scene = Scene{ .ws = Workspace.init(tree) };
    var t: ui.Tester = undefined;
    try t.init(std.testing.allocator, .init(&scene, Scene.view), .{ .width = 740, .height = 380 });
    defer t.deinit();
    t.settle(0.1);
    const ws = &scene.ws;
    try std.testing.expect(t.hasText("body 0") and t.hasText("body 1") and !t.hasText("body 2"));
    const d = ws.state.layout.dividers[0].rect;
    t.drag(d.x + 2, 170, d.x + 58, 170);
    t.frame();
    try std.testing.expect(ws.state.resized == 1 and ws.state.layout.dividers[0].rect.x > d.x + 50);
    try t.clickText("Fills");
    try std.testing.expect(t.hasText("body 2") and !t.hasText("body 1"));
    const a = t.findText("Fills").?;
    const b = t.findText("Orders").?;
    t.drag(a.x + 4, a.y + 4, b.x + 4, b.y + 4);
    t.frame();
    try std.testing.expectEqual(@as(Id, 2), ws.tree.nodes[ws.tree.groupOf(2).?].tabs[0]);
    const tab = t.findText("Fills").?;
    t.drag(tab.x + 6, tab.y + 6, 200, 165);
    t.frame();
    try std.testing.expect(ws.tree.groupOf(2) == ws.tree.groupOf(0) and ws.tree.validate());
    ws.maximize(2);
    t.frame();
    try std.testing.expect(t.hasText("body 2") and !t.hasText("body 1"));
    try t.clickText("↙");
    try std.testing.expect(t.hasText("body 1") and t.hasText("body 2"));
    scene.ws = Workspace.init(tree);
    t.frame();
    try std.testing.expect(t.hasText("body 0") and !t.hasText("body 2"));
    var narrow = dock.Tree.init(&catalog);
    try std.testing.expect(narrow.insert(0, null) and narrow.tabBehind(1, 0) and narrow.tabBehind(2, 0));
    scene.ws = Workspace.init(narrow);
    t.resize(172, 270);
    t.settle(0.1);
    const button = t.findText("↗").?;
    try std.testing.expect(button.x + button.w <= 172);
    try t.clickText("▾");
    t.settle(0.25);
    try t.clickText("Fills");
    try std.testing.expect(t.hasText("body 2"));
    try t.clickText("▾");
    t.settle(0.25);
    t.key(.up);
    t.key(.enter);
    try std.testing.expect(t.hasText("body 1"));
    t.resize(660, 270);
    t.settle(0.2);
    const prices = t.findText("Prices").?;
    const orders = t.findText("Orders").?;
    t.drag(prices.x + 3, prices.y + 5, orders.x + 2, orders.y + 5);
    const group = &ws.tree.nodes[ws.tree.groupOf(0).?];
    try std.testing.expectEqualSlices(Id, &.{ 0, 1, 2 }, group.tabs[0..3]);
    t.drag(prices.x + 3, prices.y + 5, orders.x + orders.w - 2, orders.y + 5);
    try std.testing.expectEqualSlices(Id, &.{ 1, 0, 2 }, group.tabs[0..3]);
    try std.testing.expect(ws.tree.validate());

    const uneven = [_]dock.PanelInfo{ .{ .title = "Transaction history" }, .{ .title = "A" }, .{ .title = "B" } };
    var mixed = dock.Tree.init(&uneven);
    try std.testing.expect(mixed.insert(0, null) and mixed.tabBehind(1, 0) and mixed.tabBehind(2, 0));
    scene.ws = Workspace.init(mixed);
    t.resize(302, 270);
    t.settle(0.1);
    try std.testing.expect(t.hasText("Transaction history") and t.hasText("B") and !t.hasText("▾"));
    try t.clickText("B");
    try std.testing.expect(t.hasText("body 2"));
}
