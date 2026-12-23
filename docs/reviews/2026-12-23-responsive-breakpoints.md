# 2026-12-23 Android 站第四步：响应式三档断点（手机单栏 / 平板两栏 / 桌面三栏）

## 范围

- `apps/client_flutter/lib/ui/responsive.dart`（新增）：
  - `enum LayoutWidth { compact, medium, expanded }` 与断点常量 `compactWidthBreakpoint = 600`、
    `expandedWidthBreakpoint = 840`；
  - `layoutWidthFor(width)`：`< 600dp` → compact；`600–840dp`（含端点）→ medium；`> 840dp` → expanded；
  - `mediumListPaneWidth(windowWidth)`：中等档列表列宽 = 窗口 38%，夹在 240–320。
- `apps/client_flutter/lib/features/home_page.dart`：
  - 新增 `_scaffoldKey`（打开抽屉）、`_compactEditorOpen`（紧凑单栏当前是否在编辑页）；
  - `build` 用 `layoutWidthFor(MediaQuery.sizeOf(context).width)` 判定三档；`Scaffold` 在 compact 挂左侧
    `drawer`，在 medium 挂右侧 `endDrawer`，两者内容都是 `_buildSideDrawer`（月历 + 三级导航）；
  - 紧凑单栏（`<600dp`）：`_buildBody` 在 `compact-list-pane`（列表页：头部搜索/筛选 + 按日期分组的
    `_buildEntryList`）与 `compact-editor-pane`（整页 `EntryEditorPage`）之间切换；`PopScope` 拦截系统返回键
    （Android）先把 `_compactEditorOpen` 置 false 并 `flushNow()`，不直接退出应用；列表点条目、新建日记
    （`_newEntry`）、星图/RAG 带回落、搜索命中子笔记都会自动进入编辑页；
  - 中等两栏（`600–840dp`）：左列 `medium-list-pane`（`mediumListPaneWidth`）+ `VerticalDivider` + 右列编辑器，
    不显示 Agent 栏；日历与三级导航收进右侧 `endDrawer`；
  - 扩展三栏（`>840dp`）：维持原桌面布局（左栏 `left-pane` 月历 + 三级导航、可拖拽分隔条、编辑区、
    Agent 栏与右缘入口）不变；
  - 头部 `_buildHeader` 新增 `compact` / `showNavButton` 参数：compact/medium 列表页显示「日历与三级导航」
    按钮（打开对应侧抽屉）；compact 搜索框 hint 省略桌面快捷键提示；`_buildEntryList` 新增 `compact` 参数
    用于点条目后切编辑页。
- `apps/client_flutter/lib/features/entry_editor_page.dart`：新增可选 `onBack`；非空时主笔记工具栏标题行左侧
  与 `_buildChildNote` 头部显示 `editor-back-to-list`（tooltip「返回列表」）按钮；桌面/两栏传 null 不显示，
  既有界面不变。
- 测试：
  - 新增 `test/responsive_test.dart`（5 测）：纯函数边界（599 紧凑 / 600、720、840 中等 / 841 以上扩展）与
    列宽夹取 240–320；360x720 紧凑单栏（列表↔编辑整页切换、抽屉内月历+三级导航、返回列表、点条目重进编辑、
    系统返回键先回列表、无溢出）；800x700 中等两栏（列表+编辑器、无 Agent 栏、抽屉、无溢出）；
    1280x820 扩展三栏（左栏与 Agent 入口保留）。
  - `test/ai_assistant_test.dart`：桌面界面用例显式设 `1280x820` 视口（`flutter_test` 默认 800x600 属中等档，
    不再显示 Agent 栏）。
- 文档：`docs/development.md` Android 小节新增响应式三档条目并调整未做/未验证项；`docs/project.md` §11.2 断点
  与 §11.6/§12.3 队列更新；`README.md` Android 段补响应式说明；回填前两笔审查单的 Arch 同步验证数据。
- 版本号 `1.0.0+20 → 1.0.0+21`（显示 1.0.0.21）。

## 原因

§11.2 规定手机/平板/桌面三档断点：`<600dp` 单栏列表↔编辑器整页切换并收日历进抽屉，`600–840dp` 两栏列表+
编辑器且三级导航收侧抽屉，`>840dp` 复用桌面三栏。此前首页固定按桌面三栏宽度分配（左栏 230–340 + 右栏
Agent），在手机宽度下编辑区被挤到不可用；移动端平台回落层已落地，本步补齐布局层。

## 风险

- 响应式行为目前只在 Windows 测试环境用不同逻辑尺寸验证（360x720 / 800x700 / 1280x820），真机触控、
  横竖屏切换、系统字体缩放与软键盘遮挡待真机实测。
- 紧凑单栏从编辑页返回列表会 `flushNow()` 并重置 `_activeChildId`（再进同一篇回到主笔记）；子笔记内
  未落库编辑依赖 800ms 防抖与返回时 flush。
- 中等档（600–840dp）桌面窗口会隐藏 Agent 栏与左栏拖拽分隔条（按 §11.2 两栏定义），拉宽到 >840dp 自动恢复；
  窄桌面窗口下搜索/筛选与列表替代原左栏导航（日历/三级导航进右抽屉）。
- 紧凑/中等档抽屉宽固定 320；极窄屏（<320 逻辑宽）可能被系统收窄，未特判。
- 扩展档桌面原有布局与快捷键路径未改；全量 694 测试通过（基线 689 + responsive 5）。

## 验证数据（2026-12-23）

- Windows：`flutter analyze` 0 issue；定向 `flutter test test/responsive_test.dart test/layout_test.dart
  test/ai_assistant_test.dart test/app_widget_test.dart` 38 通过；bump 后 `pwsh -NoProfile -File
  scripts/verify.ps1 -Local` → analyze 0 issue，**全量测试 694 通过**（基线 689 + responsive 5）。
- Arch 同步后：平台中立测试（responsive 中纯函数不依赖 sqlite；widget 用例 `@TestOn('windows')` 不在 Arch 跑）
  与 `flutter build apk --debug --no-tree-shake-icons` 重新构建结果见同步记录。

## 回滚

删除 `lib/ui/responsive.dart` 与 `test/responsive_test.dart`，还原 `home_page.dart`（恢复固定三栏 `Row`）与
`entry_editor_page.dart`（去掉 `onBack` 及返回按钮）、`ai_assistant_test.dart` 视口设置与文档改动，版本号回退
`1.0.0+20`；无数据库/数据格式变更，桌面端 >840dp 行为不变。