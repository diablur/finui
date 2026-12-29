const std = @import("std");
const kit = @import("root.zig");
const ui = kit.ui;

/// Keep the cumulative heights with the data. Rebuild them when wrapping or content changes.
pub const VariableList = struct {
    bottoms: []const f32 = &.{},

    /// Converts a caller-owned array of row heights (including spacing) to cumulative offsets.
    pub fn indexInPlace(heights: []f32) VariableList {
        var offset: f32 = 0;
        for (heights) |*height| {
            std.debug.assert(std.math.isFinite(height.*) and height.* > 0);
            offset += height.*;
            height.* = offset;
        }
        return .{ .bottoms = heights };
    }

    pub fn top(s: VariableList, index: usize) f32 {
        return if (index == 0) 0 else s.bottoms[index - 1];
    }

    fn rowAt(s: VariableList, y: f32) usize {
        var lo: usize = 0;
        var hi = s.bottoms.len;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            if (s.bottoms[mid] <= y) lo = mid + 1 else hi = mid;
        }
        return lo;
    }

    pub const Row = struct { index: usize, height: f32 };
    pub const Rows = struct {
        list: VariableList,
        container: ui.Div,
        index: usize,
        stop: usize,

        pub fn next(rows_it: *Rows) ?Row {
            const i = rows_it.index;
            if (i >= rows_it.stop) return null;
            rows_it.index += 1;
            ui.keyInt(rows_it.container.c, i);
            return .{ .index = i, .height = rows_it.list.bottoms[i] - rows_it.list.top(i) };
        }

        pub fn end(rows_it: *Rows) void {
            const s = rows_it.list;
            if (rows_it.stop < s.bottoms.len) ui.div(rows_it.container.c).h(s.top(s.bottoms.len) - s.top(rows_it.stop)).end();
            rows_it.container.end();
        }
    };
    pub const Options = struct {
        height: ?f32 = null,
        scroll_to: ?usize = null,
        overscan: usize = 2,
    };

    pub fn rows(s: VariableList, c: *ui.Context, opts: Options) Rows {
        c.retain.virtual_list = true;
        const box = ui.div(c).wFull().column().scrollY();
        const id = box.id();
        if (opts.height) |h| _ = box.h(h) else _ = box.hFull();
        const h = opts.height orelse if (c.rects.get(id)) |r| r.h else c.size.h;
        const current = ui.scrollOffset(c, id, .y);
        const count = s.bottoms.len;
        const desired = if (opts.scroll_to) |i| s.top(@min(i, count)) else current;
        const offset = std.math.clamp(desired, 0, @max(0, s.top(count) - h));
        if (offset != current) ui.setScrollOffset(c, id, .y, offset);
        const first = s.rowAt(offset) -| opts.overscan;
        const stop = @min(count, s.rowAt(offset + h) + opts.overscan + 1);
        if (first != 0) ui.div(c).h(s.top(first)).end();
        return .{ .list = s, .container = box, .index = first, .stop = stop };
    }
};

test "variable rows render just the viewport, jump and clamp on data replacement" {
    const Scene = struct {
        index: VariableList,
        target: ?usize = null,
        drawn: usize = 0,
        fn view(s: *@This(), c: *ui.Context) void {
            var list = s.index.rows(c, .{ .height = 190, .scroll_to = s.target });
            defer list.end();
            s.target = null;
            s.drawn = 0;
            while (list.next()) |item| {
                s.drawn += 1;
                const row = ui.div(c).wFull().h(item.height);
                defer row.end();
                ui.text(c, c.print("item {d}", .{item.index}), .{});
            }
        }
    };
    const heights = try std.testing.allocator.alloc(f32, 100000);
    defer std.testing.allocator.free(heights);
    for (heights, 0..) |*h, i| h.* = if (i % 2 == 0) 32 else 82;
    var s = Scene{ .index = VariableList.indexInPlace(heights) };
    var t: ui.Tester = undefined;
    try t.init(std.testing.allocator, .init(&s, Scene.view), .{ .width = 310, .height = 190 });
    defer t.deinit();
    t.settle(0.2);
    try std.testing.expect(t.hasText("item 0") and s.drawn < 12);
    try std.testing.expectEqual(82, t.findText("item 2").?.y - t.findText("item 1").?.y);
    t.scroll(40, 100, -780);
    t.frame();
    try std.testing.expect(!t.hasText("item 0") and s.drawn < 12);
    s.target = 99999;
    t.frame();
    try std.testing.expect(t.hasText("item 99999") and s.drawn < 12);
    s.index.bottoms = heights[0..2];
    t.frame();
    try std.testing.expect(s.drawn == 2 and t.hasText("item 0"));
    s.index = .{};
    t.frame();
    try std.testing.expectEqual(0, s.drawn);
}
