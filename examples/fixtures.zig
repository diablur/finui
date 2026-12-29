//! Deterministic illustrative data. No exchange calendar or market connection.
const std = @import("std");

pub const Symbol = struct { code: []const u8, name: []const u8, base: f32, shares: u32 };
pub const names = [_]Symbol{
    .{ .code = "AAPL", .name = "苹果", .base = 224.80, .shares = 65 },
    .{ .code = "MSFT", .name = "微软", .base = 415.23, .shares = 24 },
    .{ .code = "NVDA", .name = "英伟达", .base = 153.20, .shares = 88 },
    .{ .code = "QQQ", .name = "纳指 100 ETF", .base = 547.90, .shares = 35 },
    .{ .code = "AMZN", .name = "亚马逊", .base = 218.60, .shares = 26 },
    .{ .code = "GOOGL", .name = "谷歌", .base = 185.47, .shares = 42 },
    .{ .code = "META", .name = "Meta", .base = 601.12, .shares = 8 },
    .{ .code = "TSLA", .name = "特斯拉", .base = 312.15, .shares = 16 },
    .{ .code = "AMD", .name = "超威半导体", .base = 135.62, .shares = 36 },
    .{ .code = "AVGO", .name = "博通", .base = 280.60, .shares = 21 },
    .{ .code = "JPM", .name = "摩根大通", .base = 259.65, .shares = 30 },
    .{ .code = "VOO", .name = "标普 500 ETF", .base = 520.68, .shares = 5 },
};
pub const days = 252;
pub const Bar = struct { date: []const u8, o: f32, h: f32, l: f32, c: f32, v: f32 };
pub const History = struct {
    bars: [days]Bar = undefined,
    trend: [days]?f32 = undefined,
    reference: [days]?f32 = undefined,
    closes: [22]f32 = undefined,

    pub fn last(s: *const History) f32 {
        return s.bars[days - 1].c;
    }
    pub fn change(s: *const History) f32 {
        return (s.last() / s.closes[0] - 1) * 100;
    }
};

pub const Market = struct {
    labels: [days][5]u8 = undefined,
    dates: [days][]const u8 = undefined,
    history: [names.len]History = undefined,

    pub fn init(s: *Market) void {
        var i: usize = 0;
        var weekday: usize = 3;
        for ([_]usize{ 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 }, 1..) |length, month| {
            for (1..length + 1) |day| {
                if (weekday < 5 and i < days) {
                    s.dates[i] = std.fmt.bufPrint(&s.labels[i], "{d:0>2}/{d:0>2}", .{ month, day }) catch unreachable;
                    i += 1;
                }
                weekday = (weekday + 1) % 7;
            }
        }
        for (&s.history, names, 0..) |*h, name, k| {
            var rng = std.Random.DefaultPrng.init(47 + k * 17);
            const random = rng.random();
            var last = name.base;
            for (&h.bars, s.dates, 0..) |*b, date, idx| {
                const x: f32 = @floatFromInt(idx);
                const angle: f32 = @floatFromInt(k);
                const cycle = 0.0028 * @cos(x * 0.119 + angle) + 0.0016 * @sin(x * 0.25);
                const o = hundredth(last * (0.994 + 0.012 * random.float(f32)));
                const move = random.float(f32) + random.float(f32) - 1;
                const close = hundredth(o * (1.00035 + cycle + 0.028 * move));
                b.* = .{ .date = date, .o = o, .c = close, .h = hundredth(@max(o, close) * (1 + random.float(f32) * 0.013)), .l = hundredth(@min(o, close) * (1 - random.float(f32) * 0.013)), .v = (9 + random.float(f32) * 20 + @abs(move) * 52) * 1e6 };
                h.trend[idx] = (close / name.base - 1) * 100;
                h.reference[idx] = if (idx == 0) close else h.reference[idx - 1].? * 0.85 + close * 0.15;
                last = close;
            }
            for (&h.closes, h.bars[days - h.closes.len ..]) |*v, b| v.* = b.c;
        }
    }
};

fn hundredth(v: f32) f32 {
    return @round(v * 100) / 100;
}
