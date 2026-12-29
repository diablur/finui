const std = @import("std");
const kit = @import("finui");
const ui = kit.ui;
const data = @import("fixtures.zig");
const Table = @import("table.zig").Table;
const Ctx = ui.Context;
const Str = []const u8;
const f = kit.chart.f;
const Id = ui.dock.PanelId;

pub fn main(init: std.process.Init) !void {
    const app = try kit.nano.App.create(init, .{ .name = "FinUI Gallery" });
    defer app.destroy();
    var scene = Scene{};
    try scene.init(init.gpa);
    defer scene.deinit(init.gpa);
    const win = try app.newWindow(.{
        .title = "FinUI   ·   金融组件工作台",
        .width = 1380,
        .height = 848,
        .min_width = 870,
        .min_height = 600,
        .content = .{ .view = .init(&scene, Scene.view) },
    });
    if (comptime @import("builtin").os.tag == .macos) {
        var pacing: kit.MacPacing = .{};
        if (!init.environ_map.contains("FINUI_STANDARD_PACING")) pacing.install(win.surface.?);
        defer pacing.deinit();
        return app.run();
    }
    try app.run();
}

const Panel = enum(u8) { chart, watch, depth, positions, returns, events, executions, account, scatter };
const catalog = [_]ui.dock.PanelInfo{
    .{ .title = "日 K", .min_w = 320, .min_h = 270 },
    .{ .title = "自选行情", .min_w = 222, .min_h = 180 },
    .{ .title = "五档盘口", .min_w = 207, .min_h = 200 },
    .{ .title = "模拟持仓", .min_w = 275, .min_h = 166 },
    .{ .title = "收益对比", .min_w = 320, .min_h = 190 },
    .{ .title = "事件", .min_w = 207, .min_h = 160 },
    .{ .title = "成交流水", .min_w = 275, .min_h = 166 },
    .{ .title = "资金", .min_w = 210, .min_h = 180 },
    .{ .title = "量价散点", .min_w = 285, .min_h = 170 },
};

fn panelId(p: Panel) Id {
    return @backingInt(p);
}

fn layout() kit.Workspace {
    var tree = ui.dock.Tree.init(&catalog);
    const chart = panelId(.chart);
    const positions = panelId(.positions);
    const depth = panelId(.depth);
    if (!tree.insert(chart, null)) unreachable;
    if (!tree.split(positions, chart, .bottom)) unreachable;
    if (!tree.split(panelId(.watch), chart, .left)) unreachable;
    if (!tree.split(depth, chart, .right)) unreachable;
    if (!tree.tabBehind(panelId(.returns), chart)) unreachable;
    if (!tree.tabBehind(panelId(.scatter), chart)) unreachable;
    if (!tree.tabBehind(panelId(.events), depth)) unreachable;
    if (!tree.tabBehind(panelId(.executions), positions)) unreachable;
    if (!tree.tabBehind(panelId(.account), depth)) unreachable;
    if (!tree.setWeights(positions, &.{ 0.63, 0.37 }, 0)) unreachable;
    if (!tree.setWeights(chart, &.{ 0.225, 0.56, 0.215 }, 0)) unreachable;
    return kit.Workspace.init(tree);
}

pub const Scene = struct {
    market: data.Market = .{},
    board: kit.Workspace = undefined,
    query: ui.TextBuffer = .{},
    holding_keys: [data.names.len]usize = undefined,
    holdings: Table = undefined,
    trades: Table = undefined,
    ticker: usize = 0,
    chart: kit.Chart = .{},
    curve: kit.Curve = .{},
    scatter: kit.Scatter = .{},
    light: bool = false,
    red: bool = false,
    opened: bool = false,
    trade_drawer: bool = false,
    level: ?f32 = null,
    reveal_quote: bool = false,

    pub fn init(s: *Scene, gpa: std.mem.Allocator) !void {
        s.market.init();
        s.board = layout();
        s.holdings = Table.init(&s.market, &s.holding_keys, false);
        s.holdings.grid.selected = s.ticker;
        s.trades = Table.init(&s.market, try gpa.alloc(usize, 100000), true);
    }

    pub fn deinit(s: *Scene, gpa: std.mem.Allocator) void {
        gpa.free(s.trades.order);
        s.query.deinit();
    }

    fn theme(s: *Scene) kit.Theme {
        const t = if (s.light) kit.Theme.light else kit.Theme.dark;
        return if (s.red) t.redUp() else t;
    }

    fn select(s: *Scene, k: usize) void {
        const positions = &s.holdings.grid;
        if (positions.selected != k) {
            positions.clearSelection();
            positions.selected = k;
            const row = positions.selectedIndex(s.holdings.order.len, &s.holdings).?;
            positions.scroll_to = f(row -| 1) * positions.row_height;
            s.holdings.copied = false;
        }
        if (k == s.ticker) return;
        s.ticker = k;
        s.reveal_quote = true;
        s.chart.period(s.chart.count);
        s.curve = .{};
        s.scatter = .{};
        s.level = null;
    }

    pub fn view(s: *Scene, c: *Ctx) void {
        const t = s.theme();
        const root = ui.div(c).sizeFull().column().bg(t.bg);
        defer root.end();
        const tools = ui.div(c).wFull().h(52).row().itemsCenter().px(16).gap(11).bg(t.surface);
        const icon = ui.canvas(c, .{ .width = .{ .px = 24 }, .height = .{ .px = 28 } });
        for (0..3) |i| {
            const x = 4 + f(i) * 8;
            const y = 19 - f(i) * 5;
            icon.line(.{ .x = x, .y = y - 8 }, .{ .x = x, .y = y + 8 }, .{ .color = t.accent, .width = 1.7 });
            icon.rect(.{ .x = x - 2.5, .y = y - 5, .w = 5, .h = 10 }, t.accent, 1);
        }
        ui.text(c, "FinUI", .{ .size = 20, .color = t.fg, .weight = .bold });
        ui.div(c).h(21).w(1).bg(t.line).end();
        ui.text(c, "金融组件工作台", .{ .size = 15, .color = t.fg, .weight = .semibold });
        kit.badge(c, t, "离线样例", .accent);
        ui.div(c).grow().end();
        if (kit.button(c, t, if (s.red) "红涨绿跌" else "绿涨红跌", .{ .variant = .ghost, .help = "切换行情配色" })) s.red = !s.red;
        if (kit.button(c, t, if (s.light) "深色" else "浅色", .{ .width = 65 })) s.light = !s.light;
        if (kit.button(c, t, "还原布局", .{ .variant = .primary })) s.board = layout();
        tools.end();
        ui.div(c).wFull().h(1).bg(t.line).end();
        const area = ui.div(c).wFull().grow().clip();
        s.board.draw(c, t, s);
        area.end();
        const footer = ui.div(c).wFull().h(29).row().itemsCenter().px(14).gap(15).bg(t.surface);
        kit.status(c, t, "合成数据", .ok);
        ui.text(c, "USD", .{ .size = 12, .color = t.muted, .mono = true });
        if (s.level) |price| ui.text(c, c.print("{s}   已选价位  {d:.2}", .{ data.names[s.ticker].code, price }), .{ .color = t.accent, .mono = true, .size = 12 });
        ui.div(c).grow().end();
        ui.text(c, "拖动标签停靠    ·    拖动分隔线调整布局    ·    点击箭头放大", .{ .color = t.muted, .size = 12 });
        footer.end();
        if (s.opened) {
            ui.access.hide(c, tools.index);
            ui.access.hide(c, area.index);
            ui.access.hide(c, footer.index);
        }
        const table = if (s.trade_drawer) &s.trades else &s.holdings;
        kit.drawer(c, t, &s.opened, if (s.trade_drawer) "成交详情" else "持仓详情", 342, @as(*const Table, table), Table.details);
    }

    pub fn panel(s: *Scene, c: *Ctx, id: Id, r: ui.Rect) void {
        const which: Panel = @fromBackingInt(@intCast(id));
        switch (which) {
            .chart => s.candles(c, r),
            .watch => s.watch(c, r),
            .depth => s.depth(c, r),
            .positions, .executions => {
                const trades = which == .executions;
                const table = if (trades) &s.trades else &s.holdings;
                const was_open = s.opened;
                if (table.draw(c, s.theme(), r, &s.opened)) |k| s.select(k);
                if (!was_open and s.opened) s.trade_drawer = trades;
            },
            .returns => s.returns(c, r),
            .scatter => s.distribution(c, r),
            .events => s.events(c),
            .account => s.account(c, r.w),
        }
    }

    fn distribution(s: *Scene, c: *Ctx, r: ui.Rect) void {
        const t = s.theme();
        const bars = &s.market.history[s.ticker].bars;
        var points: [2][data.days]kit.Scatter.Point = undefined;
        var counts = [_]usize{ 0, 0 };
        for (bars[1..], 1..) |bar, i| {
            const change = (bar.c / bars[i - 1].c - 1) * 100;
            const side: usize = @intFromBool(change < 0);
            points[side][counts[side]] = .{ .id = i, .x = bar.v / 1e6, .y = change, .label = bar.date };
            counts[side] += 1;
        }
        const before = s.scatter.pinned;
        s.scatter.panel(c, t, r, &.{
            .{ .name = "上涨或持平", .color = t.up, .points = points[0][0..counts[0]] },
            .{ .name = "下跌", .color = t.down, .points = points[1][0..counts[1]] },
        }, .{ .x = .{ .name = "成交量（百万股）" }, .y = .{ .name = "日涨跌幅（%）" } });
        if (s.scatter.pinned != before) {
            if (s.scatter.pinned) |i| {
                s.chart.locate(@intCast(i), bars.len);
                s.curve.pinned = @intCast(i);
            } else {
                s.chart.pinned = null;
                s.curve.pinned = null;
            }
        }
    }

    fn candles(s: *Scene, c: *Ctx, r: ui.Rect) void {
        const t = s.theme();
        const chosen = data.names[s.ticker];
        const top = ui.div(c).wFull().h(40).px(14).row().itemsCenter().gap(10).clip();
        ui.text(c, chosen.code, .{ .size = 16, .weight = .bold, .color = t.fg });
        if (r.w >= 415) ui.text(c, chosen.name, .{ .size = 13, .color = t.muted });
        const periods = [_]usize{ 21, 63, 126, 252 };
        var active: ?usize = null;
        for (periods, 0..) |n, i| if (s.chart.count == n and s.chart.offset == 0) {
            active = i;
        };
        if (kit.segments(c, t, .{ .x = r.w - 222, .y = 5, .w = 196, .h = 30 }, &.{ "1M", "3M", "6M", "1Y" }, active)) |i| s.chart.period(periods[i]);
        top.end();
        const plot = ui.div(c).wFull().h(@max(0, r.h - 40)).clip();
        defer plot.end();
        const series = &s.market.history[s.ticker];
        const i = data.days - 16;
        s.chart.panelWith(c, &series.bars, .{ .x = r.x, .y = r.y + 40, .w = r.w, .h = r.h - 40 }, t, .{
            .lines = &.{.{ .name = "参考", .color = t.series[1], .values = &series.reference }},
            .levels = &.{.{ .name = "价位", .color = t.accent, .price = s.level orelse series.bars[i].o }},
            .markers = &.{.{ .index = i, .price = series.bars[i].l, .shape = .up, .color = t.series[0], .text = "B" }},
        });
    }

    fn returns(s: *Scene, c: *Ctx, r: ui.Rect) void {
        const t = s.theme();
        const benchmark: usize = if (s.ticker == 3) 11 else 3;
        s.curve.panel(c, t, r, &s.market.dates, &.{
            .{ .name = data.names[s.ticker].code, .color = t.accent, .values = &s.market.history[s.ticker].trend },
            .{ .name = data.names[benchmark].code, .color = t.series[0], .values = &s.market.history[benchmark].trend },
        });
    }

    fn watch(s: *Scene, c: *Ctx, r: ui.Rect) void {
        const t = s.theme();
        const box = ui.div(c).wFull().h(44).center();
        const result = kit.search(c, t, &s.query, r.w - 20, "搜索代码或名称");
        box.end();
        var filtered: [data.names.len]usize = undefined;
        var n: usize = 0;
        const query = std.mem.trim(u8, s.query.text(), " \t");
        for (data.names, 0..) |item, k| {
            if (std.ascii.findIgnoreCase(item.code, query) != null or std.ascii.findIgnoreCase(item.name, query) != null) {
                filtered[n] = k;
                n += 1;
            }
        }
        if (n == 0) {
            const empty = ui.div(c).wFull().grow();
            defer empty.end();
            return kit.placeholder(c, t, "未找到标的", "试试 AAPL 或 苹果", .muted);
        }
        if (result.submitted) s.select(filtered[0]);
        const hints = ui.div(c).wFull().h(21).px(13).row().itemsCenter();
        ui.text(c, "标的", .{ .size = 11, .color = t.muted });
        ui.div(c).grow().end();
        ui.text(c, "近 21 日涨跌", .{ .size = 11, .color = t.muted });
        hints.end();
        const height = @max(0, r.h - 65);
        var target: ?f32 = if (result.changed) 0 else null;
        if (s.reveal_quote) {
            s.reveal_quote = false;
            if (std.mem.indexOfScalar(usize, filtered[0..n], s.ticker)) |i| {
                const y = ui.scrollOffset(c, c.peekId(null), .y);
                const top = f(i) * 36;
                if (top < y) target = top else if (top + 36 > y + height) target = top + 36 - height;
            }
        }
        var rows = ui.list(c, .{ .count = n, .row_height = 36, .height = .{ .px = height }, .scroll_to = target });
        defer rows.end();
        while (rows.next()) |idx| {
            const k = filtered[idx];
            const row = ui.div(c).wFull().h(36);
            defer row.end();
            const cv = ui.canvas(c, .{ .width = .fill, .height = .fill });
            if (kit.quoteRow(c, cv, t, .{ .x = 0, .y = 0, .w = r.w, .h = 36 }, data.names[k].code, &s.market.history[k].closes, s.ticker == k)) s.select(k);
        }
    }

    fn depth(s: *Scene, c: *Ctx, r: ui.Rect) void {
        const t = s.theme();
        const h = &s.market.history[s.ticker];
        const last = h.last();
        const book = ui.div(c).sizeFull().column().scrollY();
        defer book.end();
        const head = ui.div(c).wFull().row().h(32).px(13).itemsCenter();
        ui.text(c, data.names[s.ticker].code, .{ .size = 13, .weight = .semibold, .color = t.fg });
        ui.div(c).grow().end();
        ui.text(c, "数量（股）", .{ .size = 12, .color = t.muted });
        head.end();
        const height = std.math.clamp(@floor((r.h - 75) / 10), 21, 34);
        for (0..11) |i| {
            if (i == 5) {
                const spread = ui.div(c).wFull().h(38).px(13).row().itemsCenter().bg(t.surface);
                ui.text(c, c.print("{d:.2}", .{last}), .{ .size = 16, .weight = .bold, .mono = true, .color = t.fg });
                ui.div(c).grow().end();
                ui.text(c, "价差  0.02", .{ .size = 12, .color = t.muted });
                spread.end();
                continue;
            }
            const bid = i > 5;
            const n = if (bid) i - 5 else 5 - i;
            const qty = (i * 173 + (i + 7) * (s.ticker + 5) * 49) % 900 + 85;
            const price = last + (if (bid) -f(n) else f(n)) * 0.01;
            if (kit.depthRow(c, t, .{
                .side = if (bid) .bid else .ask,
                .label = c.print("{s} {d}", .{ if (bid) @as(Str, "买") else "卖", n }),
                .price = c.print("{d:.2}", .{price}),
                .size = c.print("{d}", .{qty}),
                .fraction = f(qty) / 1000,
                .width = r.w,
                .height = height,
            })) s.level = price;
        }
    }

    fn events(s: *Scene, c: *Ctx) void {
        const t = s.theme();
        kit.notice(c, t, "尚有费用待核对", .warning);
        const stream = ui.div(c).wFull().grow().column().p(12);
        defer stream.end();
        const entries = [_]struct { Str, Str, Str, kit.Tone }{
            .{ "10:32", "等待费用", "保留原始成交记录", .warning },
            .{ "10:29", "部分成交", "委托 100 股，成交 50 股", .accent },
            .{ "10:28", "已收到委托回报", "等待后续成交", .ok },
            .{ "10:27", "行情恢复", "已收到最新报价", .ok },
            .{ "10:26", "连接中断", "显示历史快照", .error_state },
        };
        const index = comptime blk: {
            var heights = [_]f32{ 54, 54, 54, 78, 54 };
            _ = kit.VariableList.indexInPlace(&heights);
            break :blk heights;
        };
        const list = kit.VariableList{ .bottoms = &index };
        var rows = list.rows(c, .{});
        defer rows.end();
        while (rows.next()) |item| {
            const box = ui.div(c).wFull().h(item.height).column();
            defer box.end();
            if (item.index == 3) ui.text(c, "行情连接", .{ .size = 12, .color = t.muted });
            const e = entries[item.index];
            kit.timeline(c, t, e[0], e[1], e[2], e[3]);
        }
    }

    fn account(s: *Scene, c: *Ctx, w: f32) void {
        const t = s.theme();
        const box = ui.div(c).sizeFull().column().scrollY();
        defer box.end();
        const total = s.holdings.total;
        kit.metric(c, t, w, "模拟净值  USD", c.print("{d:.2}", .{total + 3000}), .normal);
        kit.metric(c, t, w, "持仓市值", c.print("{d:.2}", .{total}), .accent);
        kit.metric(c, t, w, "现金", "3000.00", .normal);
        kit.notice(c, t, "资金示例仅供界面核对", .accent);
    }
};

test "gallery links watch, chart, filters, selected records and drawer" {
    var s = Scene{};
    try s.init(std.testing.allocator);
    defer s.deinit(std.testing.allocator);
    var t: ui.Tester = undefined;
    try t.init(std.testing.allocator, .init(&s, Scene.view), .{ .width = 1320, .height = 808 });
    defer t.deinit();
    t.settle(0.2);
    try std.testing.expect(t.hasText("AAPL") and t.hasText("买 1") and t.hasText("持仓市值"));
    try t.clickText("MSFT");
    try std.testing.expect(s.ticker == 1 and t.hasText("微软"));
    try std.testing.expectEqual(@as(u64, 1), s.holdings.grid.selected.?);
    try t.clickText("6M");
    try std.testing.expectEqual(126, s.chart.count);
    try t.clickText("收益对比");
    try std.testing.expect(!t.hasText("6M"));
    try t.clickText("搜索代码或名称");
    t.typeText("nothing");
    try std.testing.expect(t.hasText("未找到标的"));
    try t.clickText("×");
    try t.clickText("卖 3");
    try std.testing.expect(s.level != null);
    try t.clickText("事件");
    try std.testing.expect(t.hasText("等待费用"));
    try t.clickText("资金");
    try std.testing.expect(t.hasText("3000.00"));
    try t.clickText("成交流水");
    try t.clickText("EX-099996");
    try std.testing.expectEqual(@as(usize, 11), s.ticker);
    const quote = t.findText("VOO").?;
    try std.testing.expect(quote.x < 300 and quote.y < 505);
    try t.clickText("EX-100000");
    try std.testing.expectEqual(99999, s.trades.grid.selected.?);
    try std.testing.expectEqual(@as(u64, 3), s.holdings.grid.selected.?);
    t.key(.end);
    try std.testing.expect(t.hasText("EX-000001"));
    try t.clickText("记录号");
    try std.testing.expect(t.shortcut(.{ .cmd = true, .key = 'c' }));
    try std.testing.expectEqualStrings("EX-000001", t.clipboard.items);
    try t.clickText("详情");
    try std.testing.expect(t.hasText("成交详情"));
    t.click(530, 260);
    try std.testing.expect(!s.opened and s.curve.pinned == null);
    try t.clickText("日 K");
    try t.clickText("详情");
    const bars = s.chart.count;
    t.scroll(540, 260, 125);
    try std.testing.expect(s.opened and s.chart.count == bars);
    t.moveTo(500, 690);
    t.ctx.input.scroll.x = -120;
    t.frame();
    try std.testing.expectEqual(@as(f32, 0), s.trades.grid.scroll_x);
    try t.clickText("关闭");
    try t.clickText("浅色");
    try std.testing.expect(s.light);
    try t.clickText("还原布局");
    t.resize(900, 610);
    t.settle(0.2);
    try std.testing.expect(t.hasText("6M") and t.hasText("买 1"));
}
