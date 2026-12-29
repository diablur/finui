const std = @import("std");
const kit = @import("finui");
const ui = kit.ui;
const data = @import("fixtures.zig");
const names = data.names;
const f = kit.chart.f;
const Str = []const u8;

const positions = [_]kit.Column{
    .{ .title = "标的", .width = 104, .min_width = 88 },
    .{ .title = "名称", .width = 125, .min_width = 125, .fill = true },
    .{ .title = "股数", .width = 86, .numeric = true },
    .{ .title = "现价", .width = 114, .numeric = true },
    .{ .title = "近 21 日", .width = 112, .numeric = true },
    .{ .title = "成本价", .width = 115, .numeric = true },
    .{ .title = "持仓市值", .width = 129, .numeric = true },
    .{ .title = "浮动盈亏", .width = 123, .numeric = true },
    .{ .title = "收益率", .width = 109, .numeric = true },
    .{ .title = "组合占比", .width = 112, .numeric = true },
    .{ .title = "当日最高", .width = 119, .numeric = true },
    .{ .title = "当日最低", .width = 119, .numeric = true },
    .{ .title = "币种", .width = 85, .sortable = false },
};
const executions = [_]kit.Column{
    .{ .title = "记录号", .width = 125, .min_width = 108 },
    .{ .title = "标的", .width = 102, .min_width = 85 },
    .{ .title = "交易日", .width = 105 },
    .{ .title = "方向", .width = 96 },
    .{ .title = "委托股数", .width = 120, .numeric = true },
    .{ .title = "成交股数", .width = 120, .numeric = true },
    .{ .title = "未成交", .width = 110, .numeric = true },
    .{ .title = "平均成交价", .width = 145, .numeric = true },
    .{ .title = "成交额", .width = 145, .numeric = true },
    .{ .title = "回报状态", .width = 140 },
    .{ .title = "费用", .width = 105, .numeric = true, .sortable = false },
    .{ .title = "币种", .width = 90, .sortable = false },
    .{ .title = "来源", .width = 132, .min_width = 132, .fill = true, .sortable = false },
};

pub const Table = struct {
    grid: kit.Grid = .{ .frozen = 1, .row_height = 31 },
    prefs: kit.Grid.Preferences(positions.len) = .{},
    market: *const data.Market,
    order: []usize,
    trades: bool,
    t: kit.Theme = kit.Theme.dark,
    total: f32 = 0,
    copied: bool = false,

    pub fn init(m: *const data.Market, order: []usize, trades: bool) Table {
        var s = Table{ .market = m, .order = order, .trades = trades };
        s.grid.sort = .{ .column = if (trades) 0 else 6 };
        for (order, 0..) |*k, i| k.* = if (trades) order.len - 1 - i else i;
        for (&m.history, names) |*series, item| s.total += series.last() * f(item.shares);
        if (!trades) s.sort();
        return s;
    }

    pub fn id(s: *const Table, i: usize) u64 {
        return s.order[i];
    }

    fn numeric(s: *const Table, k: usize, j: usize) f32 {
        const symbol = k % names.len;
        const h = &s.market.history[symbol];
        if (s.trades) {
            const qty = f((k % 13 + 1) * 10);
            const done = if (k % 7 == 0) qty / 2 else qty;
            const price = h.bars[k % data.days].c;
            return switch (j) {
                0 => f(k),
                2 => f(k % data.days),
                3 => f(k % 2),
                4 => qty,
                5 => done,
                6 => qty - done,
                7 => price,
                8 => price * done,
                9 => if (k % 7 == 0) 1 else 0,
                else => 0,
            };
        }
        const b = h.bars[data.days - 1];
        const cost = h.bars[data.days - 45].c;
        const qty = f(names[k].shares);
        return switch (j) {
            2 => qty,
            3 => b.c,
            4 => h.change(),
            5 => cost,
            6 => b.c * qty,
            7 => (b.c - cost) * qty,
            8 => (b.c / cost - 1) * 100,
            9 => b.c * qty / s.total * 100,
            10 => b.h,
            11 => b.l,
            else => 0,
        };
    }

    fn before(s: *const Table, a: usize, b: usize) bool {
        const spec = s.grid.sort.?;
        const j = spec.column;
        const cmp = if (j == @as(usize, if (s.trades) 1 else 0))
            std.mem.order(u8, names[a % names.len].code, names[b % names.len].code)
        else if (!s.trades and j == 1)
            std.mem.order(u8, names[a].name, names[b].name)
        else
            std.math.order(s.numeric(a, j), s.numeric(b, j));
        if (cmp == .eq) return a < b;
        return if (spec.descending) cmp == .gt else cmp == .lt;
    }

    fn sort(s: *Table) void {
        std.mem.sort(usize, s.order, @as(*const Table, s), before);
    }

    pub fn cell(s: *const Table, c: *ui.Context, i: usize, j: usize) kit.Cell {
        return s.value(c, s.order[i], j);
    }

    fn value(s: *const Table, c: *ui.Context, k: usize, j: usize) kit.Cell {
        const name = names[k % names.len];
        const n = s.numeric(k, j);
        if (s.trades) return switch (j) {
            0 => .{ .text = c.print("EX-{d:0>6}", .{k + 1}), .color = s.t.accent },
            1 => .{ .text = name.code },
            2 => .{ .text = s.market.dates[k % data.days] },
            3 => .{ .text = if (k % 2 == 0) "买入" else "卖出", .color = if (k % 2 == 0) s.t.up else s.t.down },
            4, 5, 6 => .{ .text = c.print("{d:.0}", .{n}) },
            7, 8 => .{ .text = c.print("{d:.2}", .{n}) },
            9 => if (n > 0) .{ .text = "部分成交", .color = s.t.warning } else .{ .text = "全部成交", .color = s.t.positive },
            10 => if (k % 7 == 0) .{ .text = "待核对", .color = s.t.warning } else .{ .text = "1.00" },
            11 => .{ .text = "USD" },
            12 => .{ .text = "合成数据", .color = s.t.muted },
            else => unreachable,
        };
        return switch (j) {
            0 => .{ .text = name.code },
            1 => .{ .text = name.name, .color = s.t.muted },
            2 => .{ .text = c.print("{d}", .{name.shares}) },
            4, 8 => kit.percent(c, s.t, n),
            7 => .{ .text = c.print("{s}{d:.2}", .{ if (n > 0) @as(Str, "+") else "", n }), .color = s.t.change(n) },
            9 => .{ .text = c.print("{d:.2}%", .{n}) },
            12 => .{ .text = "USD", .color = s.t.muted },
            else => .{ .text = c.print("{d:.2}", .{n}) },
        };
    }

    pub fn draw(s: *Table, c: *ui.Context, t: kit.Theme, r: ui.Rect, open: *bool) ?usize {
        s.t = t;
        const cols = if (s.trades) &executions else &positions;
        s.prefs.bind(&s.grid);
        const enabled = s.grid.selected != null;
        const tools = ui.div(c).wFull().h(36).px(12).row().gap(8).itemsCenter().clip();
        ui.text(c, if (s.trades) "100,000 笔" else c.print("{d} 项", .{s.order.len}), .{ .size = 12, .color = t.muted });
        if (r.w >= 730) {
            ui.div(c).w(1).h(13).bg(t.line).end();
            ui.text(c, "首列固定    ·    拖表头换列    ·    拖选复制", .{ .size = 12, .color = t.muted });
        }
        ui.div(c).grow().end();
        if (r.w >= 470 and kit.button(c, t, "还原表格", .{ .variant = .ghost, .height = 26 })) s.grid.resetColumns();
        if (r.w >= 328 and kit.button(c, t, if (s.copied) "已复制" else "复制选区", .{ .height = 26, .enabled = enabled })) {
            s.copied = s.grid.copySelection(c, s.order.len, cols.len, s);
        }
        if (kit.button(c, t, "详情", .{ .height = 26, .enabled = enabled })) {
            open.* = true;
            ui.focusId(c, 0);
        }
        tools.end();
        if (s.grid.header(c, t, cols, r.w)) {
            s.sort();
            s.copied = false;
        }
        if (s.grid.rows(c, t, cols, r.w, @max(0, r.h - 36 - s.grid.row_height), s.order.len, s)) |key| {
            s.copied = false;
            return @intCast(key % names.len);
        }
        return null;
    }

    pub fn details(s: *const Table, c: *ui.Context) void {
        const key: usize = @intCast(s.grid.selected orelse return);
        const cols = if (s.trades) &executions else &positions;
        kit.badge(c, s.t, if (s.trades) "合成流水" else "模拟持仓", .accent);
        ui.div(c).h(10).end();
        for (cols, 0..) |col, j| kit.detail(c, s.t, col.title, s.value(c, key, j).text, .normal);
        if (s.trades and key % 7 == 0) kit.notice(c, s.t, "费用回报尚未到达", .warning);
    }
};
