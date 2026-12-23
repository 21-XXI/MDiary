/// 响应式宽度三档（§11.2）：
/// - `< 600dp`：compact 单栏（列表 ↔ 编辑器整页切换，日历/三级导航收侧抽屉）；
/// - `600–840dp`：medium 两栏（列表 + 编辑器，三级导航/日历收侧抽屉）；
/// - `> 840dp`：expanded 三栏（复用桌面左栏 + 编辑区 + Agent 右栏）。
enum LayoutWidth { compact, medium, expanded }

/// 紧凑档上界（不含）：宽度 < 600 为 compact。
const double compactWidthBreakpoint = 600;

/// 中等档上界（含）：600 ≤ 宽度 ≤ 840 为 medium；> 840 为 expanded。
const double expandedWidthBreakpoint = 840;

/// 中等档列表列宽：按窗口 38% 取，夹在 240–320 之间（给编辑区至少留出空间）。
double mediumListPaneWidth(double windowWidth) =>
    (windowWidth * 0.38).clamp(240.0, 320.0);

/// 按窗口逻辑宽度（dp）判定三档布局。
LayoutWidth layoutWidthFor(double width) {
  if (width < compactWidthBreakpoint) return LayoutWidth.compact;
  if (width <= expandedWidthBreakpoint) return LayoutWidth.medium;
  return LayoutWidth.expanded;
}
