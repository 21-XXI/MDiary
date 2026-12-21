# 2026-12-21 desktop_drop 替换自写拖拽通道（平台抽象层 2/4）

## 范围

- 新增依赖 `desktop_drop`（三桌面端拖拽，OLE IDropTarget / NSDragging / GTK）。
- 删除 `lib/core/file_drop_channel.dart`（mdiary/drop 通道）与 runner 侧全部
  WM_DROPFILES 代码（DragAcceptFiles / HandleDropFiles / 消息分支 / 通道成员）。
- `lib/main.dart`：根组件改为 `DropTarget(MDiaryApp)`，onDragDone 取路径走
  既有 `state.attachDroppedFiles`，提示文案不变。
- 文档同步：architecture.md（目录树 / 启动流程 / 平台集成表）、project.md §11.2、
  design-assets.md B7。

## 改动

1. 拖拽从「Windows 专属自写通道」变为「包覆盖三桌面端」，Dart 侧不再感知平台；
   移动端无拖拽事件，DropTarget 自然无效，为 §11.4 分享接收留位。
2. runner 只保留剪贴板截图（mdiary/clipboard）与系统打开（mdiary/shell）两条通道。
3. 行为差异：desktop_drop 走 OLE 拖拽（支持拖入悬停反馈），不再使用
   DragAcceptFiles 的旧式 WM_DROPFILES；对用户可见行为（拖文件进窗口挂附件）一致。

## 发现的问题

- 无新增构建前置；desktop_drop Windows 实现为 C++ 插件，随常规插件注册编译。
- 测试面不变：drop_import_test 只测 state.attachDroppedFiles（4 例），与通道解耦。

## 风险与遗留

- **实机拖拽未手工验收**：无法自动化模拟资源管理器 OLE 拖拽；留发布冒烟
  （拖 1 个图片 + 1 个任意文件进窗口，确认挂到当前日记并出提示）。
- 拖拽悬停高亮（onDragEntered/Exited）未接 UI，后续可按需加视觉反馈。
- 绿色版/安装版行为一致；多文件拖入仍走 attachDroppedFiles 的超限/占用过滤。

## 验证数据（2026-12-21）

- `flutter analyze`：0 issue（6.9s）。
- `flutter build windows --release`：成功（57.5s，native 删改后全量编译通过）。
- `verify.ps1 -Local`：analyze 0 issue + **634 测试全过**。

## 回滚方式

- `git revert <本提交>`：恢复 file_drop_channel.dart 与 runner WM_DROPFILES 代码，
  移除 desktop_drop 依赖；拖拽回到 Windows 专属实现。