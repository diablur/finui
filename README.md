# FinUI

FinUI 是用 Zig 编写的原生金融桌面组件库，支持 macOS 和 Windows。你可以单独嵌入一张行情表或一幅 K 线图，也可以用可停靠面板把自选、盘口、图表和成交流水组合成一个工作台。

FinUI 的设计灵感来自 Longbridge 的 [GPUI Kit](https://github.com/longbridge/gpui-kit)。我们借鉴了它按用途定义主题颜色的方式，以及表格中固定列、拖动列宽和选择单元格的交互设计。

[运行示例](#运行示例) · [组件一览](#组件一览) · [接入项目](#接入项目) · [MIT 许可证](LICENSE)

![FinUI 深色工作台，左侧为自选行情，中央为日 K 和成交量，右侧为五档盘口，下方为持仓表](preview.png)

[查看浅色工作台，包含收益对比、事件时间线和成交流水](preview-light.png)

## 运行示例

安装 Zig 0.17.1，在仓库根目录执行下列命令。首次构建需要联网获取 [build.zig.zon](build.zig.zon) 锁定的 NanoUI 0.16.3 及其依赖。

```sh
zig build gallery -Doptimize=ReleaseFast
```

[FinUI Gallery](examples/gallery.zig) 使用[本地生成的示例数据](examples/fixtures.zig)，包括 12 个标的、每个标的 252 根日 K 和 10 万笔成交流水。运行时无需账户或行情连接。

- **联动查看**　搜索 `MSFT` 并按回车，观察日 K、盘口和持仓选区同步切换。在图上用滚轮缩放，拖动平移，双击复位。
- **按点查日期**　在「量价散点」中点击任意一点，切换到「日 K」或「收益对比」查看同一天。再次点击该点取消固定。
- **复制表格**　打开「成交流水」，点击表头排序。选中一个单元格后，按住 `Shift` 用方向键扩选。按 `Ctrl+C` 或 `⌘C` 复制选区，再粘贴到电子表格中。
- **调整布局**　将「五档盘口」标签拖到日 K 面板下边缘，让盘口显示在图表下方。拖动分隔线调整宽度，点击「还原布局」恢复初始位置。

## 组件一览

| 组件 | 功能 |
| --- | --- |
| [`Chart` 和 `History`](src/chart.zig) | K 线、成交量、外部曲线、水平价位、事件标记、十字线和日期定位。缩小时合并相邻 K 线，保留区间开高低收与总成交量。 |
| [`Grid`](src/grid.zig) | 按可见行列绘制，支持冻结列、调宽、换列、排序、弹性列、拖选、键盘选区和多格复制。 |
| [`quoteRow` 和 `sparkline`](src/root.zig) | 在一行内显示代码、走势、最新价和涨跌幅，随可用宽度调整显示内容。 |
| [`depthRow` 和 `Curve`](src/market.zig) | 绘制买卖盘深度和多条收益曲线。密集曲线按屏幕分辨率保留首尾、峰谷和选中点，遇到缺失值断开。点击可固定日期查看原始读数。 |
| [`Scatter`](src/scatter.zig) | 在两条连续数轴上绘制多组散点，按距离命中数据点，可按 ID 固定并联动其他视图。 |
| [`Workspace`](src/workspace.zig) | 拖动标签换序、分栏或合并，调整面板大小，单独放大和还原面板。窄窗可从下拉菜单切换标签。 |
| [`VariableList`](src/variable_list.zig) | 按行高索引定位可见区，只构建附近的记录，适用于长短不一的消息和时间线。 |
| [常用控件](src/widgets.zig) | 搜索框、按钮、徽标、状态提示、指标卡、事件时间线和详情侧栏。 |

`Theme.dark` 和 `Theme.light` 默认绿涨红跌。用 `Theme.dark.redUp()` 或 `Theme.light.redUp()` 切换为红涨绿跌，警告和错误提示的颜色保持不变。

## 接入项目

下面用一条可点击的报价演示如何在 Zig 应用中使用 FinUI。新建应用时，先在空目录中运行 `zig init`。已有项目可直接从第一步开始。

**1. 从 GitHub 添加依赖。** 在应用的根目录运行以下命令。

```sh
zig fetch --save=finui "git+https://github.com/diablur/finui#v0.6.1"
```

Zig 会把带有提交号的仓库地址和包哈希写入 `build.zig.zon`。将这个文件提交到版本库，其他开发者就能构建相同版本的 FinUI。

**2. 导入模块。** 在应用的 `build.zig` 中，找到 `b.installArtifact(exe);`，在它前面添加以下代码。

```zig
const finui = b.dependency("finui", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("finui", finui.module("finui"));
```

**3. 绘制行情。** 用以下内容替换应用的 `src/main.zig`。`fin.nano` 提供窗口，`fin.ui` 提供基础布局，`fin.quoteRow` 负责绘制行情并返回点击状态。

```zig
const std = @import("std");
const fin = @import("finui");

pub fn main(init: std.process.Init) !void {
    const app = try fin.nano.App.create(init, .{ .name = "FinUI Demo" });
    defer app.destroy();

    var quote = Quote{};
    _ = try fin.desktopWindow(app, init, .{
        .title = "FinUI Demo",
        .width = 380,
        .height = 120,
        .content = .{ .view = .init(&quote, Quote.view) },
    });
    try app.run();
}

const Quote = struct {
    selected: bool = false,

    fn view(self: *Quote, c: *fin.ui.Context) void {
        const theme = fin.Theme.dark;
        const root = fin.ui.div(c).sizeFull().center().bg(theme.bg);
        defer root.end();

        const row = fin.ui.div(c).w(320).h(40);
        defer row.end();
        const canvas = fin.ui.canvas(c, .{ .width = .fill, .height = .fill });
        const rect = fin.ui.Rect{ .x = 0, .y = 0, .w = 320, .h = 40 };
        const closes = [_]f32{ 100, 101, 99, 102, 101.25 };
        if (fin.quoteRow(c, canvas, theme, rect, "DEMO", &closes, self.selected)) {
            self.selected = !self.selected;
        }
    }
};
```

在应用目录运行 `zig build run -Doptimize=ReleaseFast`。窗口中应显示 `DEMO`、迷你走势图、`101.25` 和 `+1.25%`。点击这一行可选中，再点一次取消选中。

## 数据与交互

应用提供数据并保存交互状态。把 `Chart`、`Grid` 和 `Workspace` 放在视图状态中，让缩放、选区和布局在重绘后保留下来。

### 行情与图表

- `quoteRow` 用首尾两个收盘价计算涨跌幅。显示近 5 日涨跌幅时传入 6 个收盘价。`percent` 接收百分数，`1.25` 显示为 `+1.25%`，`null` 显示为 `—`。
- `Chart.panel` 接收按时间升序排列的 K 线。每根包含字符串 `date` 和 `f32` 类型的 `o`、`h`、`l`、`c`、`v`。传入的矩形以窗口为坐标原点。切换标的时调用 `chart.period(chart.count)` 重置平移和定位。
- 全窗口画布上的 `Chart.draw` 和 `drawWith` 会在空间不足时切换到紧凑标题。滚轮和双指缩放最少可显示两根 K 线。
- 对于反复查看的固定历史数据，使用 `History.init(allocator, bars)` 建立索引，交给 `chart.historyPanel` 绘制 `[first, end)` 区间。原始 K 线和日期字符串需保留到 `history.deinit(allocator)`。数据修订后重建索引。

从 0.3 起，图表默认只画行情。应用负责计算和命名附加序列，用 `theme.series` 取通用配色。将 `fin.chart.Options` 传给 `panelWith` 或 `historyPanelWith` 即可叠加数据。0.6 起，全窗口画布也可用 `drawWith`，水平线可指定 `index`，仅在该根 K 线可见时显示并参与定标。

```zig
chart.panelWith(c, bars, rect, theme, .{
    .lines = &.{.{ .name = "参考", .values = values, .color = theme.series[0] }},
    .levels = &.{.{ .name = "价位", .price = 102.5, .color = theme.accent }},
    .markers = &.{.{ .index = 19, .price = 101, .shape = .up, .text = "A", .color = theme.up }},
    .decimals = 3,
});
```

`values` 是与原始行情对齐的 `[]const ?f32`。空值和非有限值会断线。索引从完整输入的第 0 根开始，平移、压缩和截取历史窗口都不改变索引。图层只在本帧借用。用 `domain = .{ .min = 90, .max = 110 }` 固定价格范围，或让图表自动适配。水平线默认不拉伸价格范围，可用 `fit = true` 加入自动定标。`tick_count`、`format_tick`、`show_axis` 和 `show_close` 分别控制刻度数、刻度文字、价格轴和最后可见收盘线。

### 散点图

```zig
scatter.panel(c, theme, rect, &.{
    .{ .name = "样本", .color = theme.accent, .points = &.{
        .{ .id = 42, .x = 1.25, .y = -2, .label = "A" },
        .{ .id = 83, .x = 3.10, .y = 4, .label = "B" },
    } },
}, .{ .x = .{ .name = "X" }, .y = .{ .name = "Y" } });
```

每个点用跨序列唯一的 `u64` 标识，坐标是 `f64`。`scatter.cursor` 是当前悬停的 ID，`scatter.pinned` 是点击固定的 ID，可以和表格共用。两轴可独立设置 `domain` 和 `format`。默认自动定标，跳过非有限坐标。示例把点的 ID 映射到原始 K 线序号，再用 `chart.locate` 定位。

### 表格与工作区

- [表格示例](examples/table.zig) 演示如何通过 `id(i)` 和 `cell(c, i, j)` 提供数据。用稳定 ID 标识记录，排序后仍能选中同一条。`Grid.header` 返回 `true` 时，先更新行顺序，再调用 `Grid.rows`。
- `Cell.text` 控制显示内容，`Cell.copy` 可单独指定复制的文本。例如，表格显示 `$1,234.50`，复制时得到 `1234.50`。多格复制按当前行列顺序输出制表符分隔的文本。
- 拖动鼠标框选，越过边缘会自动滚动。Shift 可扩选，Ctrl / Cmd + A 全选，Ctrl / Cmd + C 复制。只有单击、纵向键盘导航和回车激活记录，框选和复制不会触发联动。用 `selectedRange` 读取当前选区。
- 每种表格在应用中保存一个 `Grid.Preferences(列数)`，从文件恢复时先检查 `prefs.valid(grid.frozen)`。绘制表头前调用 `prefs.bind(&grid)`，拖表头换列，拖分隔线调宽。冻结列不能移动。排序和取值仍用原始列号。`resetColumns()` 恢复原顺序与宽度。设置 `Column.fill = true` 可让未手动调宽的列从 `min_width` 开始平分空余宽度。
- `Grid.RowIndex` 缓存筛选和排序结果，增减行时复用已分配的空间。用同一个数据快照的 arena 管理索引，释放快照时一并丢弃索引。行数变化会自动触发更新，行内容或筛选条件改变时递增 `revision`。
- [工作台示例](examples/gallery.zig) 用 `Workspace.init(tree)` 创建布局，通过 `panel(c, id, rect)` 绘制各组当前可见的面板。布局保存方式由应用决定。
- 将标签拖到同组另一标签的左半边或右半边，竖线指示松手后的插入位置。标题放不下时，点 ▾ 可查看完整列表，也可用上下键和回车选择。
- 变高列表用 `VariableList.indexInPlace(heights)` 将调用方的行高数组就地改为累计高度。保留这份数组，内容或换行宽度变化时重新建立。用 `list.rows(c, .{})` 取得迭代器，对每个 `next()` 返回的 `index` 和 `height` 绘制对应高度的一行，结束时调用 `end()`。`scroll_to` 接受目标行号。

## 构建与测试

```sh
zig build test install -Doptimize=ReleaseFast
```

测试覆盖图表缩放、表格选区、面板停靠和 Gallery 联动。编译后的程序位于 `zig-out/bin/`。在 macOS 上运行 `sh examples/package-macos.sh` 可生成本地签名的 `zig-out/FinUI Gallery.app`。

- **macOS** 使用 Metal。Gallery 启用 [`MacPacing`](src/macos_pacing.zig)，它会关闭该图层的垂直同步，可能出现画面撕裂。它还会设置 `NANOUI_RESIZE_SYNC=0`，影响同一进程的其他窗口。启动 Gallery 前设置 `FINUI_STANDARD_PACING=1` 可恢复默认调度。
- **Windows** 使用 D3D11。`desktopWindow` 为本机不透明窗口探测 DirectComposition，初始化失败或处于远程会话时使用普通窗口。

## 许可证

FinUI 采用 [MIT 许可证](LICENSE)。
