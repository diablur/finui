const std = @import("std");
const kit = @import("root.zig");
const ui = kit.ui;
const f = kit.chart.f;

pub const Column = struct {
    title: []const u8,
    width: f32,
    numeric: bool = false,
    sortable: bool = true,
    min_width: f32 = 60,
    max_width: f32 = 600,
    resizable: bool = true,
    fill: bool = false,
};

pub const Cell = struct {
    text: []const u8,
    color: ?ui.Color = null,
    /// Optional plain value for a spreadsheet, e.g. without currency symbols.
    copy: ?[]const u8 = null,
};

// Header and body use exactly the same two clipped strips. Only intersecting
// columns call the adapter, even when thousands of rows are selected.
const Layout = struct {
    edges: []const f32,
    fixed: usize,
    divider: f32,
    width: f32,
    max_x: f32,

    fn init(c: *ui.Context, g: *Grid, cols: []const Column, w: f32) Layout {
        const edges = c.alloc().alloc(f32, cols.len + 1) catch unreachable;
        edges[0] = 0;
        var fill_count: usize = 0;
        for (0..cols.len) |pos| {
            const j = g.logical(pos);
            const col = cols[j];
            const width = if (g.overridden(col, j))
                std.math.clamp(g.widths[j], col.min_width, col.max_width)
            else if (col.fill) blk: {
                fill_count += 1;
                break :blk col.min_width;
            } else col.width;
            edges[pos + 1] = edges[pos] + width;
        }
        if (fill_count > 0 and w > edges[cols.len]) {
            const extra = (w - edges[cols.len]) / f(fill_count);
            var shift: f32 = 0;
            for (edges[1..], 0..) |*right, pos| {
                const j = g.logical(pos);
                const col = cols[j];
                if (col.fill and !g.overridden(col, j)) shift += @min(extra, col.max_width - col.min_width);
                right.* += shift;
            }
        }
        const overflow = edges[cols.len] - w;
        const max_x = if (overflow > 0.01) overflow else 0;
        var fixed = @min(g.frozen, cols.len);
        // In a narrow pane release trailing frozen columns until a scrollable area fits.
        while (fixed > 0 and max_x > 0 and edges[fixed] > w - 64) fixed -= 1;
        g.scroll_x = std.math.clamp(g.scroll_x, 0, max_x);
        return .{ .edges = edges, .fixed = fixed, .divider = edges[fixed], .width = w, .max_x = max_x };
    }

    fn endsBefore(x: f32, right: f32) bool {
        return right <= x;
    }

    fn column(l: Layout, x: f32, dx: f32) ?usize {
        const p = if (x < l.divider) x else x + dx;
        const j = std.sort.partitionPoint(f32, l.edges[1..], p, endsBefore);
        return if (j < l.edges.len - 1) j else null;
    }

    fn strips(l: Layout, dx: f32) [2]Strip {
        const end = l.edges.len - 1;
        const first = if (dx == 0) l.fixed else l.column(l.divider, dx) orelse end;
        return .{
            .{ .edges = l.edges, .j = 0, .end = l.fixed, .x = 0, .offset = 0, .size = l.divider },
            .{ .edges = l.edges, .j = first, .end = end, .x = l.divider, .offset = l.divider + dx, .size = l.width - l.divider },
        };
    }

    fn reveal(l: Layout, j: usize, dx: *f32) void {
        if (j < l.fixed) return;
        const left = l.edges[j] - l.divider;
        const right = l.edges[j + 1] - l.width;
        dx.* = std.math.clamp(@min(left, @max(dx.*, right)), 0, l.max_x);
    }
};

const Address = struct { id: u64, index: usize, column: usize };

pub const Range = struct {
    top: usize,
    bottom: usize,
    first: usize,
    last: usize,

    fn includes(r: Range, i: usize, j: usize) bool {
        return i >= r.top and i <= r.bottom and j >= r.first and j <= r.last;
    }
};

pub const Grid = struct {
    pub const Sort = struct { column: usize, descending: bool = true };

    /// Store one value per schema in the host layout, never row contents or selection.
    pub fn Preferences(comptime n: usize) type {
        return struct {
            widths: [n]f32 = @splat(0),
            order: [n]usize = identity(),

            fn identity() [n]usize {
                var result: [n]usize = undefined;
                for (&result, 0..) |*item, i| item.* = i;
                return result;
            }

            pub fn valid(p: *const @This(), frozen: usize) bool {
                var seen: [n]bool = @splat(false);
                for (p.order, p.widths, 0..) |j, width_px, i| {
                    if (j >= n or seen[j] or (i < frozen and j != i)) return false;
                    if (width_px < 0 or !std.math.isFinite(width_px)) return false;
                    seen[j] = true;
                }
                return true;
            }

            pub fn bind(p: *@This(), g: *Grid) void {
                g.widths = &p.widths;
                g.order = &p.order;
            }
        };
    }
    /// Keep this index in the dataset's arena. Advance revision when the filter or rows change.
    pub const RowIndex = struct {
        storage: []usize = &.{},
        source_count: usize = 0,
        rows: []usize = &.{},
        revision: ?u64 = null,
        sort: ?Sort = null,

        pub fn update(index: *RowIndex, arena: std.mem.Allocator, count: usize, revision: u64, sort: ?Sort, source: anytype) !bool {
            if (index.revision == revision and index.source_count == count and std.meta.eql(index.sort, sort)) return false;
            if (count > index.storage.len)
                index.storage = try arena.realloc(index.storage, @max(count, index.storage.len * 2));
            index.source_count = count;
            var n: usize = 0;
            for (0..count) |row| {
                if (!source.include(row)) continue;
                index.storage[n] = row;
                n += 1;
            }
            index.rows = index.storage[0..n];
            if (sort) |spec| source.sortRows(index.rows, spec);
            index.sort = sort;
            index.revision = revision;
            return true;
        }
    };
    sort: ?Sort = null,
    selected: ?u64 = null,
    row_height: f32 = 32,
    scroll_to: ?f32 = null,
    /// Keep the override buffer in the caller's state. Zero uses Column.width.
    widths: []f32 = &.{},
    order: []usize = &.{},
    frozen: usize = 0,
    scroll_x: f32 = 0,
    column: usize = 0,
    row_hint: usize = 0,
    anchor: ?Address = null,
    resize: ?struct { index: usize, x: f32, width: f32 } = null,
    pan: ?struct { x: f32, scroll: f32 } = null,
    refocus: bool = false,
    reorder: ?struct { from: usize, x: f32, moving: bool = false } = null,
    drag: ?struct { start: Address, moved: bool = false } = null,

    pub fn resetColumns(g: *Grid) void {
        g.resetWidths();
        for (g.order, 0..) |*j, i| j.* = i;
        g.reorder = null;
        g.anchor = null;
    }

    pub fn resetWidths(g: *Grid) void {
        @memset(g.widths, 0);
        g.resize = null;
        g.scroll_x = 0;
    }

    pub fn clearSelection(g: *Grid) void {
        g.selected = null;
        g.anchor = null;
        g.column = 0;
        g.drag = null;
    }

    /// Resolve the stable ID against the current display order, including off-screen rows.
    pub fn selectedIndex(g: *Grid, count: usize, source: anytype) ?usize {
        const id = g.selected orelse return null;
        g.row_hint = lookup(source, count, id, g.row_hint) orelse {
            g.clearSelection();
            return null;
        };
        return g.row_hint;
    }

    pub fn logical(g: *const Grid, visual: usize) usize {
        return if (g.order.len == 0) visual else g.order[visual];
    }

    fn overridden(g: *const Grid, col: Column, j: usize) bool {
        return col.resizable and j < g.widths.len and g.widths[j] != 0;
    }

    /// Apply a changed sort to the source before calling rows in this frame.
    pub fn header(g: *Grid, c: *ui.Context, t: kit.Theme, cols: []const Column, w: f32) bool {
        std.debug.assert(g.order.len == 0 or g.order.len == cols.len);
        const head = ui.div(c).w(w).h(g.row_height).clip().bg(t.surface);
        defer head.end();
        if (!c.input.down or c.input.pointer_cancelled) {
            g.resize = null;
            g.pan = null;
        }
        if (g.resize) |d| {
            if (d.index < cols.len and d.index < g.widths.len) {
                const col = cols[d.index];
                g.widths[d.index] = std.math.clamp(d.width + (c.input.mouse.x - d.x), col.min_width, col.max_width);
                c.cursor = .resize_left_right;
            }
        }
        const l = Layout.init(c, g, cols, w);
        if (c.input.pointer_cancelled or (!c.input.down and !c.input.released)) g.reorder = null;
        if (g.reorder) |*drag| {
            if (@abs(drag.x - c.input.mouse.x) > 4) drag.moving = true;
        }
        const moving = g.reorder != null and g.reorder.?.moving;
        if (l.max_x > 0) {
            c.wants_wheel = true;
            if (head.hovered()) g.scroll_x = std.math.clamp(g.scroll_x - c.input.scroll.x, 0, l.max_x);
        }
        var changed = false;
        for (l.strips(g.scroll_x)) |part| {
            const clip = part.open(c, g.row_height) orelse continue;
            defer clip.end();
            var strip = part;
            while (strip.next()) |slot| {
                const j = g.logical(slot.index);
                const col = cols[j];
                ui.keyInt(c, j);
                const field = slot.open(c, g.row_height, col.numeric);
                defer field.end();
                const sorted = g.sort != null and g.sort.?.column == j;
                const movable = g.order.len != 0 and slot.index >= g.frozen;
                if (col.sortable or movable) {
                    _ = field.control();
                    const hit = c.interact(field.index, .{ .focusable = true });
                    if (hit.hovered) _ = field.bg(t.hover);
                    if (movable and hit.pressed and c.input.pressed)
                        g.reorder = .{ .from = slot.index, .x = c.input.mouse.x };
                    if (hit.clicked and col.sortable and !moving) {
                        g.sort = .{ .column = j, .descending = !sorted or !g.sort.?.descending };
                        g.anchor = null;
                        g.scroll_to = 0;
                        g.refocus = true;
                        c.changed = true;
                        changed = true;
                    }
                }
                ui.text(c, col.title, .{ .size = 12, .color = if (sorted) t.fg else t.muted, .truncate = .ellipsis });
                if (sorted) ui.text(c, if (g.sort.?.descending) " ↓" else " ↑", .{ .size = 12, .color = t.accent });
                if (j < g.widths.len and col.resizable) g.grip(c, t, slot, j);
            }
        }
        separator(c, t, l, g.row_height);
        if (moving) {
            if (c.rects.get(head.id())) |rect| g.dragColumn(c, t, l, rect);
        }
        if (c.input.released) g.reorder = null;
        return changed;
    }

    fn dragColumn(g: *Grid, c: *ui.Context, t: kit.Theme, l: Layout, rect: ui.Rect) void {
        c.cursor = .closed_hand;
        const from = g.reorder.?.from;
        const mouse = c.input.mouse;
        if (mouse.y < rect.y - 12 or mouse.y > rect.y + rect.h + 12) return;
        const x = mouse.x - rect.x;
        g.scroll_x = edgeScroll(c, x, l.width, g.scroll_x, l.max_x);
        const at = x + g.scroll_x;
        var gap = g.frozen;
        while (gap < g.order.len and at > (l.edges[gap] + l.edges[gap + 1]) / 2) gap += 1;
        const line_x = std.math.clamp(l.edges[gap] - g.scroll_x, l.divider, l.width);
        ui.div(c).absolute().offset(@max(0, line_x - 2), 0).w(2).h(g.row_height).bg(t.accent).end();
        if (!c.input.released) return;
        const to = if (gap > from) gap - 1 else gap;
        const before = g.logical(g.column);
        if (to != from) {
            const item = g.order[from];
            if (from < to) {
                std.mem.copyForwards(usize, g.order[from..to], g.order[from + 1 .. to + 1]);
            } else {
                std.mem.copyBackwards(usize, g.order[to + 1 .. from + 1], g.order[to..from]);
            }
            g.order[to] = item;
            g.column = std.mem.indexOfScalar(usize, g.order, before).?;
            g.anchor = null;
            g.refocus = true;
            c.changed = true;
        }
    }

    fn grip(g: *Grid, c: *ui.Context, t: kit.Theme, slot: Slot, j: usize) void {
        const r = ui.div(c).absolute().offset(slot.w - Slot.inset - 8, 0).w(8).h(g.row_height).center();
        defer r.end();
        c.adjustable(r.index, .{ .role = .splitter, .label = "Column width" });
        const it = r.interaction();
        if (it.pressed and g.resize == null) {
            g.reorder = null;
            g.resize = .{ .index = j, .x = c.input.mouse.x, .width = slot.w };
            g.refocus = true;
        }
        if (it.double_clicked) {
            g.widths[j] = 0;
            c.changed = true;
        }
        if (it.a11y_step != 0) {
            g.widths[j] = @max(1, slot.w + @as(f32, @floatFromInt(it.a11y_step)) * 12);
            c.changed = true;
        }
        const hot = it.hovered or (g.resize != null and g.resize.?.index == j);
        if (hot) c.cursor = .resize_left_right;
        ui.div(c).w(if (hot) 2 else 1).h(g.row_height * 0.48).bg(if (hot) t.accent else t.line).end();
    }

    /// id(index) is durable across sorting. cell(context, index, column) is lazy.
    /// Returns an activated row. A range selection never activates its endpoint.
    pub fn rows(g: *Grid, c: *ui.Context, t: kit.Theme, cols: []const Column, w: f32, h: f32, count: usize, source: anytype) ?u64 {
        const box = ui.div(c).w(w).h(h).column().clip();
        defer box.end();
        if (cols.len == 0) {
            g.clearSelection();
            return null;
        }
        if (g.refocus) {
            if (g.selected != null) ui.focusId(c, box.id());
            g.refocus = false;
        }
        const it = c.interact(box.index, .{ .focusable = true });
        const l = Layout.init(c, g, cols, w);
        if (it.hovered and c.input.scroll.x != 0) {
            const next = std.math.clamp(g.scroll_x - c.input.scroll.x, 0, l.max_x);
            if (g.scroll_x != next) c.changed = true;
            g.scroll_x = next;
        }
        const bar_h: f32 = if (l.max_x > 0) 12 else 0;
        const body_h = @max(0, h - bar_h);
        var clicked: ?u64 = null;
        if (count == 0) g.clearSelection();
        if (g.column >= cols.len) g.column = 0;
        const list_id = c.peekId(null);
        if (c.input.pointer_cancelled) g.drag = null;
        if (g.drag != null and it.rect != null and body_h > 0)
            g.extendDrag(c, l, it.rect.?, body_h, ui.scrollOffset(c, list_id, .y), count, source);
        if (it.focused and count > 0) {
            const copy = c.copy_requested or c.shortcut(.{ .key = 'c', .cmd = true });
            if (it.clicked and !c.input.released and !c.input.shift) {
                // NanoUI folds Return, Space and accessibility activation into clicked.
                if (g.selectedIndex(count, source) != null) {
                    g.anchor = null;
                    clicked = g.selected;
                }
            } else if (copy) {
                if (g.copySelection(c, count, cols.len, source)) c.copy_done = true;
            } else if (c.shortcut(.{ .key = 'a', .cmd = true }) or selectAllRequested(c)) {
                g.choose(0, source.id(0), 0, false);
                g.choose(count - 1, source.id(count - 1), cols.len - 1, true);
                c.changed = true;
            } else if (c.input.key != null or navigationShortcut(c)) {
                clicked = g.move(c, l, count, body_h, ui.scrollOffset(c, list_id, .y), source);
            }
        }
        const range = if (g.anchor != null) g.selectedRange(count, cols.len, source) else null;
        const strips = l.strips(g.scroll_x);
        var list = ui.list(c, .{ .count = count, .row_height = g.row_height, .scroll_to = g.scroll_to, .width = .{ .px = w }, .height = .{ .px = body_h } });
        g.scroll_to = null;
        while (list.next()) |i| {
            const id = source.id(i);
            ui.keyInt(c, id);
            const row = ui.div(c).w(w).h(g.row_height).control();
            defer row.end();
            const hit = row.interaction();
            if (hit.pressed and c.input.pressed) {
                const x = c.input.mouse.x - hit.rect.?.x;
                if (l.column(x, g.scroll_x)) |j| {
                    g.drag = .{ .start = .{ .id = id, .index = i, .column = j } };
                    ui.focusId(c, box.id());
                }
            }
            if (hit.clicked and (g.drag == null or !g.drag.?.moved)) {
                const x = c.input.mouse.x - (hit.rect orelse ui.Rect{}).x;
                g.choose(i, id, l.column(x, g.scroll_x) orelse 0, c.input.shift);
                ui.focusId(c, box.id());
                c.changed = true;
                if (!c.input.shift) clicked = id;
            }
            const active = g.selected == id;
            if (active) g.row_hint = i;
            _ = row.bg(if (active and range == null) t.selected else if (hit.hovered) t.hover else t.bg);
            for (strips) |part| {
                const clip = part.open(c, g.row_height) orelse continue;
                defer clip.end();
                var strip = part;
                while (strip.next()) |slot| {
                    const j = g.logical(slot.index);
                    const col = cols[j];
                    const field = slot.open(c, g.row_height, col.numeric);
                    defer field.end();
                    if (range != null and range.?.includes(i, slot.index)) _ = field.bg(t.selected);
                    if (active and slot.index == g.column and it.focused) _ = field.border(t.accent);
                    slot.drawCell(c, t, field, strip.size, col.numeric, source.cell(c, i, j));
                }
            }
            separator(c, t, l, g.row_height);
        }
        list.end();
        if (!c.input.down) g.drag = null;
        if (bar_h != 0) g.scrollbar(c, t, l, bar_h);
        return clicked;
    }

    fn selectAllRequested(c: *ui.Context) bool {
        for (c.input.ops) |op| if (op == .command and op.command == .select_all) return true;
        return false;
    }

    fn edgeScroll(c: *ui.Context, p: f32, size: f32, current: f32, limit: f32) f32 {
        if (!c.input.down or limit == 0) return current;
        const beyond = p - std.math.clamp(p, 0, size);
        if (beyond == 0) return current;
        const speed = std.math.clamp(beyond * 14, -1500, 1500);
        const next = std.math.clamp(current + speed * @min(0.05, c.frame_time), 0, limit);
        if (next != current) c.animating = true;
        return next;
    }

    fn extendDrag(g: *Grid, c: *ui.Context, l: Layout, rect: ui.Rect, h: f32, scroll: f32, count: usize, source: anytype) void {
        const x = c.input.mouse.x - rect.x;
        const y = c.input.mouse.y - rect.y;
        const top = edgeScroll(c, y, h, scroll, @max(0, f(count) * g.row_height - h));
        if (top != scroll) g.scroll_to = top;
        g.scroll_x = edgeScroll(c, x, l.width, g.scroll_x, l.max_x);
        const at = top + std.math.clamp(y, 0, @max(0, h - 0.01));
        const i = @min(count - 1, @as(usize, @intFromFloat(at / g.row_height)));
        const j = l.column(std.math.clamp(x, 0, @max(0, l.width - 0.01)), g.scroll_x) orelse l.edges.len - 2;
        const start = g.drag.?.start;
        if (!g.drag.?.moved) {
            if (i == start.index and j == start.column) return;
            g.drag.?.moved = true;
            g.anchor = start;
        }
        const id = source.id(i);
        if (g.selected != id or g.column != j) c.changed = true;
        g.choose(i, id, j, true);
    }

    fn scrollbar(g: *Grid, c: *ui.Context, t: kit.Theme, l: Layout, h: f32) void {
        const track = ui.div(c).w(l.width).h(h).bg(t.surface);
        defer track.end();
        const it = track.interaction();
        const room = l.width - l.divider;
        const thumb = @min(room, @max(32, room * room / (room + l.max_x)));
        const travel = room - thumb;
        if (travel <= 0) return;
        const start = l.divider + travel * g.scroll_x / l.max_x;
        if (it.pressed and g.pan == null) {
            const x = c.input.mouse.x - it.rect.?.x;
            if (x >= l.divider) {
                if (x < start or x > start + thumb) {
                    g.scroll_x = l.max_x * std.math.clamp((x - l.divider - thumb / 2) / travel, 0, 1);
                    c.changed = true;
                }
                g.pan = .{ .x = c.input.mouse.x, .scroll = g.scroll_x };
                g.refocus = true;
            }
        }
        if (g.pan) |p| {
            const next = std.math.clamp(p.scroll + (c.input.mouse.x - p.x) * l.max_x / travel, 0, l.max_x);
            if (g.scroll_x != next) c.changed = true;
            g.scroll_x = next;
        }
        ui.div(c).absolute().offset(start, 3).w(thumb).h(6).rounded(3).bg(if (it.hovered or g.pan != null) t.muted else t.muted.alpha(0.45)).end();
    }

    fn choose(g: *Grid, i: usize, id: u64, col: usize, extend: bool) void {
        if (!extend) {
            g.anchor = null;
        } else if (g.anchor == null and g.selected != null) {
            g.anchor = .{ .id = g.selected.?, .index = g.row_hint, .column = g.column };
        }
        g.column = col;
        g.selected = id;
        g.row_hint = i;
    }

    // Native windows offer a shortcut before the text system delivers the
    // same navigation key. Take it now to avoid another full layout pass.
    fn navigationShortcut(c: *ui.Context) bool {
        const key = c.input.shortcut orelse return false;
        if (key.cmd or key.alt or key.ctrl) return false;
        const S = ui.Shortcut;
        const navigation: @TypeOf(c.input.key) = switch (key.key) {
            S.up => .up,
            S.down => .down,
            S.left => .left,
            S.right => .right,
            S.home => .home,
            S.end => .end,
            S.page_up => .page_up,
            S.page_down => .page_down,
            else => return false,
        };
        // NanoUI clears the paired key when it consumes a shortcut.
        if (!c.shortcut(key)) return false;
        c.input.key = navigation;
        return true;
    }

    fn move(g: *Grid, c: *ui.Context, l: Layout, count: usize, h: f32, y: f32, source: anytype) ?u64 {
        const key = c.input.key.?;
        const page: usize = @intFromFloat(@max(1, @floor(h / g.row_height)));
        const present = g.selectedIndex(count, source);
        var i = present orelse 0;
        var j = g.column;
        switch (key) {
            .escape => {
                g.clearSelection();
                c.changed = true;
                return null;
            },
            .up => i -|= 1,
            .down => if (present != null) {
                i = @min(count - 1, i + 1);
            },
            .page_up => i -|= page,
            .page_down => i = @min(count - 1, i + page),
            .home => i = 0,
            .end => i = count - 1,
            .left => j -|= 1,
            .right => j = @min(l.edges.len - 2, j + 1),
            else => return null,
        }
        g.choose(i, source.id(i), j, c.input.shift);
        const top = f(i) * g.row_height;
        if (top < y) g.scroll_to = top else if (top + g.row_height > y + h) g.scroll_to = @max(0, top + g.row_height - h);
        l.reveal(j, &g.scroll_x);
        c.input.key = null;
        c.changed = true;
        if (c.input.shift or key == .left or key == .right) return null;
        return g.selected;
    }

    pub fn selectedRange(g: *Grid, count: usize, columns: usize, source: anytype) ?Range {
        if (g.column >= columns) return null;
        const i = g.selectedIndex(count, source) orelse return null;
        var r = Range{ .top = i, .bottom = i, .first = g.column, .last = g.column };
        if (g.anchor) |*a| {
            if (a.column >= columns) {
                g.anchor = null;
                return null;
            }
            a.index = lookup(source, count, a.id, a.index) orelse {
                g.anchor = null;
                return null;
            };
            r.top = @min(i, a.index);
            r.bottom = @max(i, a.index);
            r.first = @min(g.column, a.column);
            r.last = @max(g.column, a.column);
        }
        return r;
    }

    /// An explicit copy is the only time off-screen cells are requested.
    pub fn copySelection(g: *Grid, c: *ui.Context, count: usize, columns: usize, source: anytype) bool {
        const r = g.selectedRange(count, columns, source) orelse return false;
        const alloc = c.alloc();
        var out: std.ArrayList(u8) = .empty;
        for (r.top..r.bottom + 1) |i| {
            if (i != r.top) out.append(alloc, '\n') catch return false;
            for (r.first..r.last + 1) |j| {
                if (j != r.first) out.append(alloc, '\t') catch return false;
                const cell: Cell = source.cell(c, i, g.logical(j));
                const value = cell.copy orelse cell.text;
                if (r.top == r.bottom and r.first == r.last or std.mem.indexOfAny(u8, value, "\t\r\n\"") == null) {
                    out.appendSlice(alloc, value) catch return false;
                } else {
                    out.append(alloc, '"') catch return false;
                    for (value) |char| {
                        if (char == '"') out.append(alloc, '"') catch return false;
                        out.append(alloc, char) catch return false;
                    }
                    out.append(alloc, '"') catch return false;
                }
            }
        }
        c.clipboard.write(c.clipboard.ctx, out.items);
        return true;
    }
};

fn lookup(source: anytype, count: usize, id: u64, hint: usize) ?usize {
    if (hint < count and source.id(hint) == id) return hint;
    for (0..count) |i| if (source.id(i) == id) return i;
    return null;
}

fn separator(c: *ui.Context, t: kit.Theme, l: Layout, h: f32) void {
    if (l.divider > 0 and l.divider < l.width) {
        ui.div(c).absolute().offset(l.divider - 1, 0).w(1).h(h).bg(t.line).end();
    }
}

const Slot = struct {
    const inset = 12;
    index: usize,
    x: f32,
    w: f32,

    fn open(s: Slot, c: *ui.Context, h: f32, numeric: bool) ui.Div {
        const box = ui.div(c).absolute().offset(s.x, 0).row().itemsCenter().w(s.w).h(h).px(inset).clip();
        if (numeric) _ = box.justifyEnd();
        return box;
    }

    fn drawCell(s: Slot, c: *ui.Context, t: kit.Theme, field: ui.Div, clip_width: f32, numeric: bool, cell: Cell) void {
        const style = ui.TextStyle{ .color = cell.color orelse t.fg, .size = 12, .mono = numeric, .truncate = .ellipsis };
        const right = s.x + s.w - inset;
        const w = ui.measureText(c, cell.text, style, null).w;
        const narrow = w > s.w - 2 * inset or (numeric and (right - w < 0 or right > clip_width));
        if (narrow) _ = field.tooltip(cell.text, .{});
        // A clipped amount can silently lose its sign or its leading digits.
        if (numeric and right > clip_width) _ = field.pr(inset + s.x + s.w - clip_width);
        ui.text(c, if (numeric and narrow) "…" else cell.text, style);
    }
};

const Strip = struct {
    edges: []const f32,
    j: usize,
    end: usize,
    x: f32,
    offset: f32,
    size: f32,

    fn open(s: Strip, c: *ui.Context, h: f32) ?ui.Div {
        if (s.size <= 0) return null;
        return ui.div(c).absolute().offset(s.x, 0).w(s.size).h(h).clip();
    }

    fn next(s: *Strip) ?Slot {
        const j = s.j;
        if (j >= s.end) return null;
        const x = s.edges[j] - s.offset;
        if (x >= s.size) return null;
        s.j += 1;
        return .{ .x = x, .index = j, .w = s.edges[j + 1] - s.edges[j] };
    }
};

test "virtual viewport keeps a stable ID across sort and scroll" {
    const Source = struct {
        grid: Grid = .{},
        calls: usize = 0,
        pub fn id(s: *@This(), i: usize) u64 {
            return if (s.grid.sort != null and i < 2) 1 - i else i;
        }
        pub fn cell(s: *@This(), c: *ui.Context, i: usize, _: usize) Cell {
            s.calls += 1;
            return .{ .text = c.print("{d}", .{s.id(i)}) };
        }
        fn view(s: *@This(), c: *ui.Context) void {
            const root = ui.div(c).sizeFull().column();
            defer root.end();
            const cols = [_]Column{.{ .title = "Symbol", .width = 200 }};
            _ = s.grid.header(c, kit.Theme.dark, &cols, 200);
            s.calls = 0;
            _ = s.grid.rows(c, kit.Theme.dark, &cols, 200, 160, 100000, s);
        }
    };
    var s = Source{};
    var t: ui.Tester = undefined;
    try t.init(std.testing.allocator, .init(&s, Source.view), .{ .width = 200, .height = 192 });
    defer t.deinit();
    t.click(55, 78);
    try std.testing.expect(s.grid.selected == 1);
    t.click(50, 15);
    try std.testing.expect(s.grid.sort.?.descending and s.id(0) == s.grid.selected);
    t.click(50, 15);
    try std.testing.expect(!s.grid.sort.?.descending);
    t.scroll(60, 100, -580);
    t.frame();
    try std.testing.expect(t.hasText("Symbol") and !t.hasText("0") and s.calls > 0 and s.calls < 20);
}

const TableScene = struct {
    table: Grid = .{ .frozen = 1 },
    sizes: [5]f32 = @splat(0),
    activated: usize = 0,
    calls: usize = 0,
    count: usize = 100_000,
    removed: bool = false,
    const cols = [_]Column{
        .{ .title = "Ticker", .width = 80, .max_width = 130 },
        .{ .title = "Cost", .width = 100, .numeric = true },
        .{ .title = "Mark", .width = 100, .numeric = true },
        .{ .title = "P/L", .width = 100, .numeric = true },
        .{ .title = "Memo", .width = 100, .sortable = false },
    };
    pub fn id(s: *TableScene, i: usize) u64 {
        const k = if (s.table.sort != null and s.table.sort.?.descending) s.count - 1 - i else i;
        return if (s.removed) k + 1 else k;
    }
    pub fn cell(s: *TableScene, c: *ui.Context, i: usize, j: usize) Cell {
        s.calls += 1;
        const k = s.id(i);
        return switch (j) {
            0 => .{ .text = c.print("S{d}", .{k}) },
            1 => if (k == 99999) .{ .text = "-99,999.25", .copy = "-99999.25" } else .{ .text = c.print("\x24{d}.25", .{k}), .copy = c.print("{d}.25", .{k}) },
            4 => .{ .text = "x\ty" },
            else => .{ .text = c.print("C{d}-{d}", .{ j, k }) },
        };
    }
    fn view(s: *TableScene, c: *ui.Context) void {
        const root = ui.div(c).sizeFull().column();
        defer root.end();
        s.table.widths = &s.sizes;
        const t = kit.Theme.dark;
        s.calls = 0;
        _ = s.table.header(c, t, &cols, c.size.w);
        if (s.table.rows(c, t, &cols, c.size.w, c.size.h - 32, s.count, s) != null) s.activated += 1;
    }
    fn start(s: *TableScene, t: *ui.Tester) !void {
        try t.init(std.testing.allocator, .init(s, TableScene.view), .{ .width = 280, .height = 204 });
        t.settle(0.1);
    }
};

test "wide table locks the leading column and virtualizes both axes" {
    var s = TableScene{};
    var t: ui.Tester = undefined;
    try s.start(&t);
    defer t.deinit();
    try std.testing.expect(!t.hasText("Memo") and s.calls < 60);
    const x = t.findText("S0").?.x;
    t.moveTo(185, 108);
    t.ctx.input.scroll.x = -200;
    t.frame();
    try std.testing.expectEqual(@as(f32, 200), s.table.scroll_x);
    try std.testing.expectEqual(x, t.findText("S0").?.x);
    try std.testing.expect(t.hasText("Memo") and t.hasText("C3-0") and !t.hasText("Cost") and !t.hasText("Mark"));
    t.click(130, 48);
    try std.testing.expectEqual(@as(usize, 3), s.table.column);
    t.textOps(&.{.{ .command = .copy }});
    try std.testing.expectEqualStrings("C3-0", t.clipboard.items);
    t.drag(250, 198, 90, 198);
    try std.testing.expectEqual(@as(f32, 0), s.table.scroll_x);
    try std.testing.expect(t.hasText("Cost") and !t.hasText("Memo"));
    t.resize(600, 204);
    try std.testing.expect(t.hasText("Memo") and s.table.scroll_x == 0);
}

test "resize handle doesn't sort and the selected key survives reordering" {
    var s = TableScene{};
    var t: ui.Tester = undefined;
    try s.start(&t);
    defer t.deinit();
    t.drag(77, 15, 112, 15);
    try std.testing.expectEqual(@as(f32, 115), s.sizes[0]);
    try std.testing.expect(s.table.sort == null);
    t.drag(112, 15, 215, 15);
    try std.testing.expectEqual(@as(f32, 130), s.sizes[0]);
    t.doubleClick(127, 15);
    try std.testing.expect(s.sizes[0] == 0 and s.table.sort == null);
    s.table.resetWidths();
    t.frame();
    t.click(135, 45);
    try std.testing.expect(s.table.column == 1 and s.table.selected == 0);
    t.textOps(&.{.{ .command = .copy }});
    try std.testing.expectEqualStrings("0.25", t.clipboard.items);
    try t.clickText("Cost");
    try std.testing.expect(s.table.sort.?.descending and s.table.selected == 0);
    try std.testing.expectEqual(99999, s.table.selectedIndex(s.count, &s).?);
    try std.testing.expectEqual(99999, s.table.row_hint);
    t.clipboard.clearRetainingCapacity();
    try std.testing.expect(t.shortcut(.{ .cmd = true, .key = 'c' }));
    try std.testing.expectEqualStrings("0.25", t.clipboard.items);
    s.removed = true;
    try std.testing.expect(!s.table.copySelection(&t.ctx, s.count, 5, &s));
    try std.testing.expect(s.table.selected == null);
}

test "a focused grid handles the first native shortcut without moving twice" {
    var s = TableScene{};
    var t: ui.Tester = undefined;
    try s.start(&t);
    defer t.deinit();
    t.click(55, 48);
    try std.testing.expect(t.shortcut(.{ .key = ui.Shortcut.down }));
    t.frame();
    try std.testing.expectEqual(@as(u64, 1), s.table.selected.?);
    try std.testing.expectEqual(1, s.table.row_hint);
    try std.testing.expect(!t.shortcut(.{ .cmd = true, .key = ui.Shortcut.right }));
    try std.testing.expectEqual(@as(usize, 0), s.table.column);
    t.ctx.input.shift = true;
    try std.testing.expect(t.shortcut(.{ .key = ui.Shortcut.right, .shift = true }));
    t.ctx.input.shift = false;
    t.textOps(&.{.{ .command = .copy }});
    try std.testing.expectEqualStrings("S1\t1.25", t.clipboard.items);
}

test "a narrow amount does not lose its sign or digits on copy" {
    var s = TableScene{};
    s.sizes[1] = 60;
    var t: ui.Tester = undefined;
    try s.start(&t);
    defer t.deinit();
    t.click(115, 48);
    t.key(.end);
    try std.testing.expect(t.hasText("…"));
    t.textOps(&.{.{ .command = .copy }});
    try std.testing.expectEqualStrings("-99999.25", t.clipboard.items);
    s.table.resetWidths();
    t.frame();
    try std.testing.expect(t.hasText("-99,999.25"));
    t.moveTo(165, 90);
    t.ctx.input.scroll.x = -60;
    t.frame();
    try std.testing.expect(!t.hasText("-99,999.25") and t.hasText("…"));
    t.textOps(&.{.{ .command = .copy }});
    try std.testing.expectEqualStrings("-99999.25", t.clipboard.items);
}

test "row index only filters and sorts again when its inputs change" {
    const Source = struct {
        visits: usize = 0,
        sorts: usize = 0,
        first: usize = 0,

        pub fn include(s: *@This(), row: usize) bool {
            s.visits += 1;
            return row >= s.first;
        }

        pub fn sortRows(s: *@This(), rows: []usize, spec: Grid.Sort) void {
            s.sorts += 1;
            if (spec.descending) std.mem.reverse(usize, rows);
        }
    };
    var source = Source{};
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    var index = Grid.RowIndex{};
    const descending = Grid.Sort{ .column = 1 };
    try std.testing.expect(try index.update(alloc, 4, 0, descending, &source));
    try std.testing.expectEqualSlices(usize, &.{ 3, 2, 1, 0 }, index.rows);
    try std.testing.expect(!try index.update(alloc, 4, 0, descending, &source));
    try std.testing.expect(source.visits == 4 and source.sorts == 1);
    source.first = 2;
    try std.testing.expect(try index.update(alloc, 4, 1, descending, &source));
    try std.testing.expectEqualSlices(usize, &.{ 3, 2 }, index.rows);
    try std.testing.expect(try index.update(alloc, 4, 1, .{ .column = 1, .descending = false }, &source));
    try std.testing.expectEqualSlices(usize, &.{ 2, 3 }, index.rows);
    try std.testing.expect(try index.update(alloc, 4, 1, null, &source));
    try std.testing.expect(try index.update(alloc, 0, 1, null, &source));
    try std.testing.expect(index.rows.len == 0 and source.sorts == 3);
    try std.testing.expect(try index.update(alloc, 5, 1, null, &source));
    const buffer = index.storage.ptr;
    try std.testing.expect(try index.update(alloc, 3, 1, null, &source));
    try std.testing.expectEqualSlices(usize, &.{2}, index.rows);
    try std.testing.expect(try index.update(alloc, 6, 1, null, &source));
    try std.testing.expect(buffer == index.storage.ptr);
    try std.testing.expectEqualSlices(usize, &.{ 2, 3, 4, 5 }, index.rows);
}

test "Shift range copies TSV, cursor reveals the end, empty table clears selection" {
    var s = TableScene{};
    var t: ui.Tester = undefined;
    try s.start(&t);
    defer t.deinit();
    t.click(55, 48);
    t.ctx.input.shift = true;
    t.click(137, 81);
    t.ctx.input.shift = false;
    t.textOps(&.{.{ .command = .copy }});
    try std.testing.expectEqualStrings("S0\t0.25\nS1\t1.25", t.clipboard.items);
    t.key(.end);
    try std.testing.expect(s.table.selected == 99999 and t.hasText("S99999"));
    t.key(.right);
    t.key(.right);
    t.ctx.input.shift = true;
    t.key(.right);
    t.ctx.input.shift = false;
    try std.testing.expect(s.table.scroll_x == 200 and t.hasText("Memo"));
    t.textOps(&.{.{ .command = .copy }});
    try std.testing.expectEqualStrings("C3-99999\t\"x\ty\"", t.clipboard.items);
    s.count = 0;
    t.frame();
    try std.testing.expect(s.table.selected == null and s.calls == 0);
}

test "drag, edge scroll, shift and select-all do not activate rows or materialize the selection" {
    var s = TableScene{};
    var t: ui.Tester = undefined;
    try s.start(&t);
    defer t.deinit();
    t.drag(45, 48, 132, 85);
    t.textOps(&.{.{ .command = .copy }});
    try std.testing.expectEqualStrings("S0\t0.25\nS1\t1.25", t.clipboard.items);
    t.drag(45, 48, 230, 48);
    t.textOps(&.{.{ .command = .copy }});
    try std.testing.expectEqualStrings("S0\t0.25\tC2-0", t.clipboard.items);
    t.down(130, 48);
    t.moveTo(350, 256);
    t.advance(0.4);
    t.up();
    const r = s.table.selectedRange(s.count, 5, &s).?;
    try std.testing.expect(r.top == 0 and r.bottom > 5 and r.first == 1 and r.last > 2);
    try std.testing.expect(t.shortcut(.{ .cmd = true, .key = 'a' }));
    try std.testing.expectEqual(Range{ .top = 0, .bottom = 99999, .first = 0, .last = 4 }, s.table.selectedRange(s.count, 5, &s).?);
    try std.testing.expect(s.calls < 60 and s.activated == 0);
    t.click(60, 48);
    t.ctx.input.shift = true;
    t.click(127, 80);
    t.key(.down);
    t.ctx.input.shift = false;
    t.key(.right);
    try std.testing.expectEqual(1, s.activated);
    t.key(.enter);
    try std.testing.expectEqual(2, s.activated);
}

test "header drag preserves logical sort, width, cursor and visual TSV order" {
    var s = TableScene{};
    var p = Grid.Preferences(5){};
    p.bind(&s.table);
    var t: ui.Tester = undefined;
    try s.start(&t);
    defer t.deinit();
    t.resize(535, 204);
    t.click(120, 50);
    t.drag(130, 15, 260, 15);
    try std.testing.expectEqual([_]usize{ 0, 2, 1, 3, 4 }, p.order);
    try std.testing.expect(s.table.column == 2 and s.table.sort == null and p.valid(1));
    t.drag(100, 48, 260, 48);
    t.textOps(&.{.{ .command = .copy }});
    try std.testing.expectEqualStrings("C2-0\t0.25", t.clipboard.items);
    t.click(130, 15);
    try std.testing.expectEqual(2, s.table.sort.?.column);
    t.drag(177, 15, 206, 15);
    try std.testing.expectEqual(129, s.sizes[2]);
    t.drag(262, 15, 10, 15);
    try std.testing.expectEqual([_]usize{ 0, 1, 2, 3, 4 }, p.order);
    p.order = .{ 1, 0, 2, 3, 4 };
    try std.testing.expect(!p.valid(1));
    p.order = .{ 0, 3, 2, 3, 4 };
    try std.testing.expect(!p.valid(1));
    s.table.resetColumns();
    try std.testing.expect(p.valid(1) and s.sizes[2] == 0);
}

test "fluid columns fill spare space and yield to a manual width" {
    var s = TableScene{};
    var t: ui.Tester = undefined;
    try s.start(&t);
    defer t.deinit();
    var cols = TableScene.cols;
    cols[2].fill = true;
    const l = Layout.init(&t.ctx, &s.table, &cols, 630);
    try std.testing.expectEqual(430, l.edges[3]);
    try std.testing.expectEqual(630, l.edges[5]);
    s.sizes[2] = 95;
    try std.testing.expectEqual(475, Layout.init(&t.ctx, &s.table, &cols, 630).edges[5]);
}
