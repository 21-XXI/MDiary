import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../core/formatters.dart';
import '../core/platform_keys.dart';
import '../core/theme.dart';
import '../data/models.dart';
import '../data/note_links.dart';
import '../state/app_state.dart';
import '../modules/block_edit.dart';
import '../ui/md_fix/md_autocomplete.dart';
import '../ui/md_fix/md_links.dart';
import '../ui/md_fix/md_view_plus.dart';
import '../ui/emoji_picker.dart';
import '../ui/markdown_editor.dart';
import '../ui/symbol_palette.dart';
import '../ui/undo_stack.dart';
import 'history_dialog.dart';

enum EditorMode { edit, preview }

/// 右侧编辑区：标题 + 正文 + 工具栏 + 附件条。
///
/// 本组件不直接写数据库：内容变化交给 AppState 做 800ms 防抖落库。
class EntryEditorPage extends StatefulWidget {
  const EntryEditorPage({
    super.key,
    required this.state,
    required this.entry,
    this.activeChildId,
    this.onSelectLevel,
    this.onOpenEntry,
    this.onBack,
  });

  final AppState state;
  final Entry entry;

  /// 紧凑布局（<600dp）下的「返回列表」回调：非空时工具栏左侧显示返回按钮。
  /// 桌面/两栏布局为 null，不显示该按钮。
  final VoidCallback? onBack;

  /// 就地显示的子笔记 id（来自左栏三级导航）；null = 主笔记。
  final String? activeChildId;

  /// 切换层级：传子笔记 id 就地打开，传 null 回到主笔记。
  final ValueChanged<String?>? onSelectLevel;

  /// 跨日记跳转（`[[其它日记]]` / 反链点击用）：切到那篇，可顺带打开它的子笔记。
  final void Function(String entryId, {String? childId})? onOpenEntry;

  @override
  State<EntryEditorPage> createState() => _EntryEditorPageState();
}

class _EntryEditorPageState extends State<EntryEditorPage> {
  late final UndoTextController _titleController = UndoTextController(
    text: widget.entry.title,
  );
  late final MarkdownEditingController _bodyController =
      MarkdownEditingController(text: widget.entry.bodyMd);
  final FocusNode _bodyFocus = FocusNode();
  final FocusNode _titleFocus = FocusNode();
  final ScrollController _bodyScroll = ScrollController();

  /// 正文实时字数：只有页脚监听，避免每次按键重建整页。
  late final ValueNotifier<int> _bodyChars = ValueNotifier<int>(
    countCharacters(widget.entry.bodyMd),
  );

  EditorMode _mode = EditorMode.edit;

  List<Attachment> _attachments = const <Attachment>[];
  bool _busy = false;

  /// 就地打开的子笔记（三级导航里的第 2 级）：内容在这里编辑，不再弹新页面。
  Attachment? _child;
  MarkdownEditingController? _childBody;
  Timer? _childSaveTimer;
  String _childSavedText = '';
  bool _childPreview = false;

  AppState get _state => widget.state;

  /// 内容被外部改写（恢复历史版本）时，state 的 contentEpoch 会变；
  /// 记住自己看过的值，变了就整体重载输入框。
  int _seenEpoch = 0;

  @override
  void initState() {
    super.initState();
    _reloadAttachments();
    _syncChild();
    _seenEpoch = _state.contentEpoch;
    _state.addListener(_onStateChanged);
  }

  /// 其他页面（RAG 引用）把文字交过来：插到当前光标处并立刻落库。
  void _onStateChanged() {
    if (!mounted) return;
    if (_seenEpoch != _state.contentEpoch) {
      _seenEpoch = _state.contentEpoch;
      _reloadFromState();
    }
    final text = _state.takePendingInsert();
    if (text == null || text.isEmpty) return;
    final value = _bodyController.value;
    final start = value.selection.start < 0
        ? value.text.length
        : value.selection.start;
    final end = value.selection.end < 0 ? start : value.selection.end;
    final next = value.text.replaceRange(start, end, text);
    _bodyController.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: start + text.length),
    );
    Future<void>.microtask(() {
      if (mounted) _state.draftChanged(body: next, immediate: true);
    });
    _bodyFocus.requestFocus();
  }

  @override
  void didUpdateWidget(covariant EntryEditorPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.entry.id != widget.entry.id) {
      _titleController.text = widget.entry.title;
      _bodyController.text = widget.entry.bodyMd;
      // 换了一篇：旧文的撤销栈留着只会把上一篇的正文"还原"进这一篇。
      _bodyController.clearHistory();
      _titleController.clearHistory();
      _bodyChars.value = countCharacters(widget.entry.bodyMd);
      _reloadAttachments();
    }
    if (oldWidget.entry.id != widget.entry.id ||
        oldWidget.activeChildId != widget.activeChildId) {
      _syncChild();
    }
  }

  @override
  void dispose() {
    _state.removeListener(_onStateChanged);
    _childSaveTimer?.cancel();
    _childBody?.dispose();
    _titleController.dispose();
    _bodyController.dispose();
    _bodyFocus.dispose();
    _titleFocus.dispose();
    _bodyScroll.dispose();
    _bodyChars.dispose();
    super.dispose();
  }

  /// 把编辑区切到 [widget.activeChildId] 指向的子笔记（或切回主笔记）。
  ///
  /// 切换前先把没落库的改动冲掉，避免「点走就丢」。
  void _syncChild() {
    unawaited(_flushChildNow());
    // 切走前收掉空子笔记：子笔记要求有内容，主笔记才允许全空。
    final leaving = _child;
    if (leaving != null && _childSavedText.trim().isEmpty) {
      unawaited(_state.pruneEmptyNote(widget.entry, leaving));
    }
    final id = widget.activeChildId;
    _child = null;
    _childPreview = false;
    _childBody?.dispose();
    _childBody = null;
    if (id == null) return;
    for (final attachment in _attachments) {
      if (attachment.id != id) continue;
      final text = _state.attachmentText(attachment) ?? '';
      _child = attachment;
      _childSavedText = text;
      _childBody = MarkdownEditingController(text: text);
      return;
    }
  }

  /// 恢复历史版本后把输入框整体换成库里的内容。
  ///
  /// 直接赋 controller.text 不会触发 onChanged，所以不会立刻又被自动保存写回去；
  /// 子笔记也用新附件内容重建一次 controller。
  void _reloadFromState() {
    final entry = _state.selected;
    if (entry == null) return;
    _titleController.text = entry.title;
    _titleController.clearHistory();
    final body = entry.bodyMd;
    _bodyChars.value = countCharacters(body);
    if (_bodyController.text != body) {
      _bodyController.value = TextEditingValue(
        text: body,
        selection: TextSelection.collapsed(offset: body.length),
      );
      // 整篇重载（恢复历史版本等）不是用户编辑，清掉撤销栈免得撤回到别处。
      _bodyController.clearHistory();
    }
    _reloadAttachments();
    _syncChild();
    setState(() {});
  }

  void _onChildChanged(String value) {
    _childSaveTimer?.cancel();
    _childSaveTimer = Timer(const Duration(milliseconds: 800), () {
      unawaited(_flushChildNow());
    });
    setState(() {});
  }

  /// 子笔记就地保存：同一份 md 更新内容，主文件里的链接由 AppState 同步重写。
  Future<void> _flushChildNow() async {
    _childSaveTimer?.cancel();
    final child = _child;
    final controller = _childBody;
    if (child == null || controller == null) return;
    if (controller.text == _childSavedText) return;
    final text = controller.text;
    _childSavedText = text;
    final saved = await _state.saveMarkdownNote(
      widget.entry,
      filename: child.filename,
      text: text,
      existing: child,
    );
    if (!mounted) return;
    setState(() {
      _child = saved;
      _reloadAttachments();
    });
  }

  void _reloadAttachments() {
    _attachments = _state.attachmentsOf(widget.entry.id);
  }

  void _onTitleChanged(String value) {
    _state.draftChanged(title: value);
  }

  void _onBodyChanged(String value) {
    _state.draftChanged(body: value);
    // 页脚字数自己走 ValueNotifier，不靠整页 setState。
    _bodyChars.value = countCharacters(value);
    // wiki 补全触发：光标前未闭合的 `[[前缀`（库级候选，代码块内不弹）。
    final cursor = _bodyController.selection.baseOffset;
    final trigger = detectWikiTrigger(
      value,
      cursor < 0 ? value.length : cursor,
    );
    // 只有补全弹窗的开关/候选变化才重建整页；普通输入让 TextField 自己重绘。
    final changed =
        (trigger == null) != (_wikiTrigger == null) ||
        trigger?.start != _wikiTrigger?.start ||
        trigger?.query != _wikiTrigger?.query;
    if (changed) setState(() => _wikiTrigger = trigger);
  }

  MdWikiTrigger? _wikiTrigger;

  /// 跨日记嵌入：库级解析，子笔记优先，其次日记正文。
  String? _resolveNoteText(String slug) {
    final target = _state.resolveSlug(slug);
    if (target == null) return null;
    if (target.isNote) {
      final attachment = _state.attachmentById(target.attachmentId);
      if (attachment == null) return null;
      return _state.attachmentText(attachment);
    }
    return _state.entryBodyOf(target.entryId);
  }

  List<String> get _wikiSuggestions {
    final trigger = _wikiTrigger;
    if (trigger == null) return const <String>[];
    return <String>[
      for (final item in rankWikiCandidates(
        trigger.query,
        _state.wikiCandidates(),
      ))
        item.slug,
    ];
  }

  void _insertWiki(String slug) {
    final trigger = _wikiTrigger;
    if (trigger == null) return;
    final cursor = _bodyController.selection.baseOffset;
    final result = applyWikiCompletion(
      text: _bodyController.text,
      cursor: cursor < 0 ? _bodyController.text.length : cursor,
      trigger: trigger,
      slug: slug,
    );
    _bodyController.value = TextEditingValue(
      text: result.text,
      selection: TextSelection.collapsed(offset: result.cursor),
    );
    _wikiTrigger = null;
    _onBodyChanged(result.text);
    _bodyFocus.requestFocus();
  }

  /// wiki 点击：库级解析（子笔记 / 别篇日记），解析不到给「目标不存在」提示。
  void _onWikiLink(String slug, String? heading) {
    // 附件组引用：在本篇附件里按组弹列表，选一个打开。
    if (slug.startsWith(attachmentGroupPrefix)) {
      _openAttachmentGroup(slug.substring(attachmentGroupPrefix.length));
      return;
    }
    final target = _state.resolveSlug(slug);
    if (target == null) {
      _showMessage('链接目标不存在：[[$slug]]');
      return;
    }
    if (target.isNote) {
      if (target.entryId == widget.entry.id) {
        widget.onSelectLevel?.call(target.attachmentId);
      } else {
        widget.onOpenEntry?.call(target.entryId, childId: target.attachmentId);
      }
      return;
    }
    if (target.entryId == widget.entry.id) return;
    widget.onOpenEntry?.call(target.entryId);
  }

  /// `[[组:名]]`：列出本篇属于该组的附件，点选打开（子笔记就地编辑，文件交系统）。
  Future<void> _openAttachmentGroup(String group) async {
    final name = group.trim();
    final members = <Attachment>[
      for (final attachment in _attachments)
        if (attachment.tags.contains(name)) attachment,
    ];
    if (members.isEmpty) {
      _showMessage('本篇没有「$name」组的附件；在左栏三级导航的附件上点标签图标设组');
      return;
    }
    final picked = await showDialog<Attachment>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('附件组 · $name'),
        content: SizedBox(
          width: 420,
          child: ListView(
            shrinkWrap: true,
            children: <Widget>[
              for (final attachment in members)
                ListTile(
                  dense: true,
                  leading: Icon(
                    isNoteAttachment(attachment)
                        ? Icons.description_outlined
                        : Icons.insert_drive_file_outlined,
                    size: 20,
                  ),
                  title: Text(attachment.filename),
                  subtitle: Text(formatBytes(attachment.sizeBytes)),
                  onTap: () => Navigator.of(dialogContext).pop(attachment),
                ),
            ],
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
    if (picked == null || !mounted) return;
    if (isNoteAttachment(picked)) {
      widget.onSelectLevel?.call(picked.id);
      return;
    }
    final local = _resolveReference(picked.relativeRef);
    if (local != null) _state.openInSystem(local);
  }

  /// wiki 补全条：输入 `[[` 时列出全库匹配项，点选插入闭合链接。
  Widget _buildWikiBar(BuildContext context) {
    final suggestions = _wikiSuggestions;
    if (_wikiTrigger == null || suggestions.isEmpty) {
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    return Container(
      width: double.infinity,
      color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.6),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Wrap(
        spacing: 6,
        runSpacing: 4,
        children: <Widget>[
          Text('[[ 全库补全', style: theme.textTheme.labelSmall),
          for (final slug in suggestions.take(8))
            ActionChip(label: Text(slug), onPressed: () => _insertWiki(slug)),
        ],
      ),
    );
  }

  Future<void> _insertAttachment() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final attached = await _state.pickAttachment(widget.entry);
      if (attached == null || !mounted) return;
      _insertMarkdown(attached.markdownLink);
      setState(_reloadAttachments);
    } on Object catch (error) {
      if (mounted) _showMessage('添加附件失败：$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 系统相机拍照直入当前日记（移动端，§11.4）。
  Future<void> _takePhoto() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final attached = await _state.capturePhoto(widget.entry);
      if (attached == null || !mounted) return;
      _insertMarkdown(attached.markdownLink);
      setState(_reloadAttachments);
    } on Object catch (error) {
      if (mounted) _showMessage('拍照失败：$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 粘贴截图（Windows）：剪贴板里是图片就落成附件并插入引用。
  Future<void> _pasteScreenshot() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final attached = await _state.pasteClipboardImage(widget.entry);
      if (!mounted) return;
      if (attached == null) {
        _showMessage('剪贴板里没有图片（先截图或复制一张图）');
        return;
      }
      _insertMarkdown(attached.markdownLink);
      setState(_reloadAttachments);
    } on Object catch (error) {
      if (mounted) _showMessage('粘贴截图失败：$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 把 Markdown 片段插到光标处（附件、截图共用）。
  void _insertMarkdown(String markdown) {
    final link = '$markdown\n';
    final selection = _bodyController.selection;
    final text = _bodyController.text;
    final start = selection.isValid ? selection.start : text.length;
    final end = selection.isValid ? selection.end : text.length;
    final next = text.replaceRange(start, end, link);
    _bodyController.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: start + link.length),
    );
    _state.draftChanged(body: next);
    _bodyFocus.requestFocus();
  }

  Future<void> _export() async {
    try {
      if (isMobilePlatform()) {
        final ok = await _state.exportCurrentToSaf(widget.entry);
        if (mounted) _showMessage(ok ? '已导出到所选目录' : '已取消导出');
        return;
      }
      final path = await _state.exportCurrent(widget.entry);
      if (path != null && mounted) _showMessage('已导出到 $path');
    } catch (error) {
      if (mounted) _showMessage('导出失败：$error');
    }
  }

  Future<void> _shareEntry() async {
    if (!isMobilePlatform()) return;
    try {
      final ok = await _state.shareCurrentEntry(widget.entry);
      if (mounted) _showMessage(ok ? '已调起系统分享' : '分享未完成');
    } catch (error) {
      if (mounted) _showMessage('分享失败：$error');
    }
  }

  Future<void> _delete() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('删除这篇日记？'),
        content: const Text('会移入回收站，可随时恢复；在回收站彻底删除才会移除附件。'),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('移到回收站'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await _state.deleteEntry(widget.entry);
      if (mounted) _showMessage('已移入回收站');
    }
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(message), duration: const Duration(seconds: 3)),
      );
  }

  String? _resolveReference(String reference) {
    var ref = reference;
    if (ref.startsWith('./')) ref = ref.substring(2);
    if (ref.startsWith('assets/')) ref = ref.substring('assets/'.length);
    final dot = ref.lastIndexOf('.');
    final hash = dot > 0 ? ref.substring(0, dot) : ref;
    final ext = dot > 0 ? ref.substring(dot) : '';
    if (hash.length != 64) return null;
    return _state.store.pathFor(hash, ext);
  }

  /// 老数据正文里只有 `![](assets/<sha>.png)`，没有文件名；
  /// 用当前日记的附件表反查原始文件名，预览里就能显示「西湖.png」。
  String? _nameOfReference(String reference) {
    var ref = reference;
    if (ref.startsWith('./')) ref = ref.substring(2);
    if (ref.startsWith('assets/')) ref = ref.substring('assets/'.length);
    final dot = ref.lastIndexOf('.');
    final hash = dot > 0 ? ref.substring(0, dot) : ref;
    for (final attachment in _attachments) {
      if (attachment.sha256 == hash) return attachment.filename;
    }
    return null;
  }

  void _onOpenReference(String reference) {
    // wiki 内链 / 嵌入卡片打开：`[[slug]]` 走库级解析（子笔记或别篇日记）。
    if (reference.startsWith('wiki:')) {
      _onWikiLink(reference.substring(5), null);
      return;
    }
    // 三级架构内链：子 md 在应用内打开编辑，不丢给系统编辑器。
    final sha = shaFromAssetsRef(reference);
    if (sha != null) {
      final note = noteBySha(_attachments, sha);
      if (note != null && isNoteAttachment(note)) {
        widget.onSelectLevel?.call(note.id);
        return;
      }
    }
    if (reference.toLowerCase().endsWith('.md') &&
        !reference.startsWith('http')) {
      final slug = noteSlug(p.basename(reference));
      final note = noteBySlug(_attachments, slug);
      if (note != null) {
        widget.onSelectLevel?.call(note.id);
        return;
      }
    }
    final local = _resolveReference(reference);
    if (local != null) {
      _state.openInSystem(local);
      return;
    }
    if (reference.startsWith('http')) {
      _state.openInSystem(reference);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    // 子笔记就地显示在主笔记页面上：同一个编辑区，只是内容换成那一篇。
    if (_child != null) {
      return _buildChildNote(context);
    }
    final mobile = isMobilePlatform();
    return Focus(
      canRequestFocus: false,
      onKeyEvent: _handlePageKeys,
      child: Column(
        key: const Key('entry-editor-page'),
        // 专注模式下工具栏/页脚收成 0 高，而不是从 children 里删掉：
        // 同层增删会让正文的 Element 重建，滚动控制器会短暂挂到两个
        // Scrollable 上（debug 下直接断言失败）。
        children: <Widget>[
          SizedBox(
            height: _zen ? 0 : null,
            child: _zen ? null : _buildToolbar(context, mobile: mobile),
          ),
          SizedBox(
            height: _zen ? 0 : 1,
            child: _zen ? null : const Divider(height: 1),
          ),
          Expanded(child: _buildBody(context)),
          _buildWikiBar(context),
          SizedBox(
            height: _zen ? 0 : 1,
            child: _zen ? null : const Divider(height: 1),
          ),
          SizedBox(
            height: _zen ? 0 : null,
            child: _zen ? null : _buildFooter(context, scheme),
          ),
          if (mobile && !_zen) _buildMobileBottomBar(context),
        ],
      ),
    );
  }

  /// 专注模式是纯界面状态，存在 AppState 里（不落库）。
  bool get _zen => _state.editorZen;

  void _toggleZen() => _state.setEditorZen(!_zen);

  /// 页面级撤销/重做：渲染视图里勾任务、改交互模块时焦点不在正文输入框，
  /// 正文自己的按键回调收不到，这里补上（用的是我们自己的快照栈）。
  KeyEventResult _handlePageKeys(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final keyboard = HardwareKeyboard.instance;
    if (!isPrimaryModifierPressed(keyboard)) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final wantsUndo =
        key == LogicalKeyboardKey.keyZ && !keyboard.isShiftPressed;
    final wantsRedo =
        key == LogicalKeyboardKey.keyY ||
        (key == LogicalKeyboardKey.keyZ && keyboard.isShiftPressed);
    if (!wantsUndo && !wantsRedo) return KeyEventResult.ignored;
    // 正文/子笔记/标题输入框有焦点时由各自的按键回调处理，避免同一按键走两遍。
    if (_bodyFocus.hasFocus || _titleFocus.hasFocus) {
      return KeyEventResult.ignored;
    }
    final target = _undoTarget;
    final changed = wantsUndo ? target.undo() : target.redo();
    if (!changed) return KeyEventResult.ignored;
    _applyUndoToState(target);
    _focusUndoTarget(target);
    return KeyEventResult.handled;
  }

  /// 撤销/重做后把焦点还给对应的输入框：点击菜单撤销时焦点会落在菜单上，
  /// 不还回去的话光标位置虽然对了、但看不到。
  void _focusUndoTarget(UndoStack target) {
    final node = identical(target, _titleController) ? _titleFocus : _bodyFocus;
    if (!node.hasFocus) node.requestFocus();
  }

  /// 当前该由谁响应撤销：标题框 > 子笔记 > 正文。
  UndoStack get _undoTarget {
    if (_titleFocus.hasFocus) return _titleController;
    final child = _childBody;
    if (child != null) return child;
    return _bodyController;
  }

  /// 撤销/重做生效后，把新内容同步进草稿（子笔记走自己的防抖落库）。
  void _applyUndoToState(UndoStack target) {
    if (identical(target, _titleController)) {
      _onTitleChanged(_titleController.text);
      return;
    }
    final child = _childBody;
    if (child != null && identical(target, child)) {
      _onChildChanged(child.text);
      return;
    }
    _onBodyChanged(_bodyController.text);
  }

  /// 单个输入框里的 Ctrl+Z / Ctrl+Y（标题、子笔记各自绑一份）。
  KeyEventResult _handleFieldKeys(
    FocusNode node,
    KeyEvent event,
    UndoStack controller,
  ) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final keyboard = HardwareKeyboard.instance;
    if (!isPrimaryModifierPressed(keyboard)) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final undo = key == LogicalKeyboardKey.keyZ && !keyboard.isShiftPressed;
    final redo =
        key == LogicalKeyboardKey.keyY ||
        (key == LogicalKeyboardKey.keyZ && keyboard.isShiftPressed);
    if (!undo && !redo) return KeyEventResult.ignored;
    final changed = undo ? controller.undo() : controller.redo();
    if (!changed) return KeyEventResult.handled;
    _applyUndoToState(controller);
    return KeyEventResult.handled;
  }

  /// 子笔记就地编辑：面包屑 + 编辑/预览，800ms 防抖自动落库。
  Widget _buildChildNote(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final child = _child!;
    final controller = _childBody!;
    final style = AppTheme.editorStyle(
      _state.editorFontSize,
      scheme.onSurface,
      fontFamily: _state.editorFont,
    );
    return Column(
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 8, 6),
          child: Row(
            children: <Widget>[
              if (widget.onBack != null)
                IconButton(
                  key: const Key('editor-back-to-list'),
                  tooltip: '返回列表',
                  visualDensity: VisualDensity.compact,
                  onPressed: widget.onBack,
                  icon: const Icon(Icons.arrow_back),
                ),
              TextButton.icon(
                onPressed: () => widget.onSelectLevel?.call(null),
                icon: const Icon(Icons.arrow_back, size: 16),
                label: const Text('主笔记'),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
              ),
              Icon(Icons.chevron_right, size: 16, color: scheme.outline),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  child.filename,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall,
                ),
              ),
              IconButton(
                tooltip: '子笔记改名',
                visualDensity: VisualDensity.compact,
                onPressed: _busy ? null : _renameChildNote,
                icon: const Icon(Icons.drive_file_rename_outline, size: 18),
              ),
              IconButton(
                tooltip: '子笔记历史版本',
                visualDensity: VisualDensity.compact,
                onPressed: _openHistory,
                icon: const Icon(Icons.history, size: 18),
              ),
              SegmentedButton<bool>(
                showSelectedIcon: false,
                style: const ButtonStyle(visualDensity: VisualDensity.compact),
                segments: const <ButtonSegment<bool>>[
                  ButtonSegment<bool>(
                    value: false,
                    icon: Icon(Icons.edit_note, size: 18),
                    label: Text('编辑'),
                  ),
                  ButtonSegment<bool>(
                    value: true,
                    icon: Icon(Icons.visibility_outlined, size: 18),
                    label: Text('预览'),
                  ),
                ],
                selected: <bool>{_childPreview},
                onSelectionChanged: (selection) =>
                    setState(() => _childPreview = selection.first),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: _childPreview
              // 预览区可选中复制（选择器包住的只是渲染结果，不影响勾任务）。
              ? SelectionArea(
                  child: MarkdownViewPlus(
                    data: controller.text,
                    resolveLocalPath: _resolveReference,
                    emoji: _state.emojiMap,
                    resolveName: _nameOfReference,
                    onOpenLink: _onOpenReference,
                    resolveNote: _resolveNoteText,
                    onModuleChanged: (lang, index, json) {
                      writeBodyText(
                        controller,
                        replaceBlock(controller.text, index, json),
                      );
                      _onChildChanged(controller.text);
                    },
                    onTaskToggle: (index, checked) {
                      writeBodyText(
                        controller,
                        flipTask(controller.text, index, checked),
                      );
                      _onChildChanged(controller.text);
                    },
                  ),
                )
              : Focus(
                  onKeyEvent: (node, event) =>
                      _handleFieldKeys(node, event, controller),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                    child: TextField(
                      key: const Key('child-note-editor'),
                      controller: controller,
                      focusNode: _bodyFocus,
                      maxLines: null,
                      expands: true,
                      textAlignVertical: TextAlignVertical.top,
                      style: style,
                      inputFormatters: <TextInputFormatter>[
                        AutoPairFormatter(),
                      ],
                      onChanged: _onChildChanged,
                      decoration: const InputDecoration(
                        border: InputBorder.none,
                        isDense: true,
                        contentPadding: EdgeInsets.zero,
                        hintText: '写子笔记…自动保存，并用 [[其它子笔记]] 互链',
                      ),
                    ),
                  ),
                ),
        ),
        const Divider(height: 1),
        _buildFooter(context, scheme, chars: controller.text.length),
        if (isMobilePlatform()) _buildMobileBottomBar(context, childMode: true),
      ],
    );
  }

  Future<void> _openHistory() async {
    // 子笔记是 800ms 防抖落库：先冲一次，历史面板里的「当前」才是眼前看到的内容。
    await _flushChildNow();
    if (!mounted) return;
    return showEntryHistory(
      context,
      state: _state,
      entry: widget.entry,
      noteFilename: _child?.filename,
      noteTitle: _child?.filename,
    );
  }

  /// 给当前子笔记改名：只换文件名，当天主笔记的链接行与 [[引用]] 同步重写。
  Future<void> _renameChildNote() async {
    final child = _child;
    if (child == null) return;
    await _flushChildNow();
    if (!mounted) return;
    final current = _child;
    if (current == null) return;
    final controller = TextEditingController(text: current.filename);
    final raw = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('子笔记改名'),
        content: TextField(
          controller: controller,
          autofocus: true,
          onSubmitted: (value) => Navigator.of(dialogContext).pop(value),
          decoration: const InputDecoration(
            labelText: '文件名',
            hintText: '例如：学习笔记.md',
            border: OutlineInputBorder(),
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(controller.text),
            child: const Text('改名'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (raw == null || raw.trim().isEmpty || !mounted) return;
    final wanted = AppState.uniqueNoteName(raw, const <String>{});
    setState(() => _busy = true);
    try {
      final renamed = await _state.renameMarkdownNote(
        widget.entry,
        current,
        raw,
      );
      if (!mounted) return;
      if (renamed.filename.toLowerCase() != wanted.toLowerCase()) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('同一天已有「$wanted」，改用「${renamed.filename}」')),
        );
      }
      setState(() {
        _child = renamed;
        _reloadAttachments();
      });
      // 主笔记里的链接行被改写了：同步回编辑框（不触发额外落库）。
      final updated = _state.entryRepo.findById(widget.entry.id);
      if (updated != null && _bodyController.text != updated.bodyMd) {
        writeBodyText(_bodyController, updated.bodyMd);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _editTags() async {
    final state = _state;
    final result = await showDialog<List<String>>(
      context: context,
      builder: (dialogContext) =>
          _TagEditDialog(initial: state.tagsOf(widget.entry.id)),
    );
    if (result == null || !mounted) return;
    await state.setTags(widget.entry, result);
    if (mounted) setState(() {});
  }

  Widget _buildTagStrip(BuildContext context) {
    final theme = Theme.of(context);
    final tags = _state.tagsOf(widget.entry.id);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 6),
      child: Wrap(
        spacing: 6,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: <Widget>[
          for (final tag in tags)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: theme.colorScheme.tertiaryContainer.withValues(
                  alpha: 0.5,
                ),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                '#$tag',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.tertiary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          TextButton.icon(
            onPressed: _editTags,
            icon: const Icon(Icons.sell_outlined, size: 16),
            label: Text(tags.isEmpty ? '添加标签' : '编辑标签'),
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildToolbar(BuildContext context, {bool mobile = false}) {
    final theme = Theme.of(context);
    return Padding(
      key: const Key('editor-toolbar'),
      padding: EdgeInsets.fromLTRB(widget.onBack != null ? 4 : 20, 10, 12, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              if (widget.onBack != null)
                IconButton(
                  key: const Key('editor-back-to-list'),
                  tooltip: '返回列表',
                  visualDensity: VisualDensity.compact,
                  onPressed: widget.onBack,
                  icon: const Icon(Icons.arrow_back),
                ),
              Expanded(
                child: Focus(
                  onKeyEvent: (node, event) =>
                      _handleFieldKeys(node, event, _titleController),
                  child: TextField(
                    key: const Key('editor-title'),
                    controller: _titleController,
                    focusNode: _titleFocus,
                    onChanged: _onTitleChanged,
                    textInputAction: TextInputAction.next,
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                    decoration: const InputDecoration(
                      isDense: true,
                      border: InputBorder.none,
                      hintText: '标题（可留空，导出时取正文首行）',
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          // 用 Wrap 而不是 Row：窗口收窄时模式切换与操作按钮自动换行，不会溢出
          SizedBox(
            width: double.infinity,
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              runSpacing: 4,
              children: <Widget>[
                SegmentedButton<EditorMode>(
                  showSelectedIcon: false,
                  style: const ButtonStyle(
                    visualDensity: VisualDensity.compact,
                  ),
                  segments: const <ButtonSegment<EditorMode>>[
                    ButtonSegment<EditorMode>(
                      value: EditorMode.edit,
                      icon: Icon(Icons.code, size: 18),
                      label: Text('源码'),
                    ),
                    ButtonSegment<EditorMode>(
                      value: EditorMode.preview,
                      icon: Icon(Icons.visibility_outlined, size: 18),
                      label: Text('渲染'),
                    ),
                  ],
                  selected: <EditorMode>{_mode},
                  onSelectionChanged: (selection) =>
                      setState(() => _mode = selection.first),
                ),
                Wrap(
                  spacing: 0,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    if (!mobile)
                      IconButton(
                        tooltip: '表情',
                        onPressed: () async {
                          final code = await showEmojiPicker(
                            context,
                            state: _state,
                          );
                          if (code == null || !mounted) return;
                          insertSymbol(
                            _bodyController,
                            SymbolItem(code, ':$code: '),
                          );
                        },
                        icon: const Icon(Icons.emoji_emotions_outlined),
                      ),
                    PopupMenuButton<String>(
                      tooltip: '编辑工具',
                      icon: const Icon(Icons.more_horiz),
                      onSelected: (value) {
                        if (value == 'undo') {
                          final target = _undoTarget;
                          if (target.undo()) {
                            _applyUndoToState(target);
                            _focusUndoTarget(target);
                          }
                        } else if (value == 'redo') {
                          final target = _undoTarget;
                          if (target.redo()) {
                            _applyUndoToState(target);
                            _focusUndoTarget(target);
                          }
                        } else if (value == 'find') {
                          showFindReplaceDialog(
                            context,
                            _bodyController,
                            () => _onBodyChanged(_bodyController.text),
                          );
                        } else if (value == 'outline') {
                          showOutlineDialog(
                            context,
                            _bodyController,
                            _bodyFocus,
                          );
                        } else if (value == 'commands') {
                          showCommandPalette(
                            context,
                            _bodyController,
                            onChanged: () =>
                                _onBodyChanged(_bodyController.text),
                          );
                        } else if (value == 'history') {
                          _openHistory();
                        } else if (value == 'export') {
                          _export();
                        } else if (value == 'share') {
                          _shareEntry();
                        } else if (value == 'pin') {
                          _state.togglePin(widget.entry);
                        } else if (value == 'delete') {
                          _delete();
                        }
                      },
                      itemBuilder: (menuContext) => <PopupMenuEntry<String>>[
                        PopupMenuItem<String>(
                          value: 'undo',
                          enabled: _undoTarget.canUndo,
                          child: Text('撤销（${primaryShortcutLabel('Z')}）'),
                        ),
                        PopupMenuItem<String>(
                          value: 'redo',
                          enabled: _undoTarget.canRedo,
                          child: Text('重做（${primaryShortcutLabel('Shift+Z')}）'),
                        ),
                        const PopupMenuDivider(),
                        PopupMenuItem<String>(
                          value: 'find',
                          child: Text('查找替换（${primaryShortcutLabel('F')}）'),
                        ),
                        const PopupMenuItem<String>(
                          value: 'outline',
                          child: Text('大纲'),
                        ),
                        PopupMenuItem<String>(
                          value: 'commands',
                          child: Text('命令面板（${primaryShortcutLabel('P')}）'),
                        ),
                        if (mobile) ...<PopupMenuEntry<String>>[
                          const PopupMenuDivider(),
                          const PopupMenuItem<String>(
                            value: 'history',
                            child: Text('历史版本'),
                          ),
                          const PopupMenuItem<String>(
                            key: Key('mobile-menu-export'),
                            value: 'export',
                            child: Text('导出为 .md'),
                          ),
                          const PopupMenuItem<String>(
                            key: Key('mobile-menu-share'),
                            value: 'share',
                            child: Text('分享 .md'),
                          ),
                          PopupMenuItem<String>(
                            value: 'pin',
                            child: Text(widget.entry.pinned ? '取消置顶' : '置顶'),
                          ),
                          const PopupMenuItem<String>(
                            value: 'delete',
                            child: Text('删除'),
                          ),
                        ],
                      ],
                    ),
                    if (!mobile) ...<Widget>[
                      IconButton(
                        tooltip: '任务进度（勾选 checkbox）',
                        onPressed: _showTasks,
                        icon: const Icon(Icons.checklist_outlined),
                      ),
                      IconButton(
                        tooltip: '符号与公式',
                        onPressed: () =>
                            showSymbolPalette(context, _bodyController),
                        icon: const Icon(Icons.functions),
                      ),
                      IconButton(
                        tooltip: '添加子 md 文件',
                        onPressed: _busy ? null : _createChildNote,
                        icon: const Icon(Icons.note_add_outlined),
                      ),
                      IconButton(
                        tooltip: '插入附件（≤ 100 MB）',
                        onPressed: _busy ? null : _insertAttachment,
                        icon: const Icon(Icons.attach_file),
                      ),
                      IconButton(
                        tooltip: '粘贴截图（${primaryShortcutLabel('Shift+V')}）',
                        onPressed: _busy ? null : _pasteScreenshot,
                        icon: const Icon(Icons.add_photo_alternate_outlined),
                      ),
                      IconButton(
                        tooltip: '历史版本',
                        onPressed: _openHistory,
                        icon: const Icon(Icons.history),
                      ),
                      IconButton(
                        key: const Key('zen-toggle'),
                        tooltip: '专注模式（${primaryShortcutLabel('Shift+F')}）',
                        onPressed: _toggleZen,
                        icon: const Icon(Icons.center_focus_strong_outlined),
                      ),
                      IconButton(
                        tooltip: '导出为 .md',
                        onPressed: _export,
                        icon: const Icon(Icons.file_download_outlined),
                      ),
                      IconButton(
                        tooltip: widget.entry.pinned ? '取消置顶' : '置顶',
                        onPressed: () => _state.togglePin(widget.entry),
                        icon: Icon(
                          widget.entry.pinned
                              ? Icons.push_pin
                              : Icons.push_pin_outlined,
                        ),
                      ),
                      IconButton(
                        tooltip: '删除',
                        onPressed: _delete,
                        icon: const Icon(Icons.delete_outline),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
          _buildTagStrip(context),
          _buildBacklinkBar(context),
        ],
      ),
    );
  }

  /// 反链条：谁在别处引用过这篇（或当前子笔记），点一下跳过去。
  ///
  /// slug 口径与预览一致：主笔记用标题，子笔记用文件名去扩展名。
  Widget _buildBacklinkBar(BuildContext context) {
    final note = _child;
    final slug = note == null
        ? normalizeSlug(widget.entry.title)
        : noteSlugOf(note.filename);
    if (slug.isEmpty) return const SizedBox.shrink();
    final rows = _state.backlinksOf(slug, excludeEntryId: widget.entry.id);
    if (rows.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
      color: scheme.surfaceContainerHighest.withValues(alpha: 0.35),
      child: Row(
        children: <Widget>[
          Icon(Icons.link, size: 14, color: scheme.onSurfaceVariant),
          const SizedBox(width: 6),
          Text(
            '被引用 ${rows.length} 处',
            style: theme.textTheme.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Wrap(
              spacing: 6,
              runSpacing: 4,
              children: <Widget>[
                for (final row in rows.take(6))
                  ActionChip(
                    visualDensity: VisualDensity.compact,
                    label: Text(
                      row.hits > 1 ? '${row.label} ×${row.hits}' : row.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    tooltip: row.excerpt,
                    onPressed: () {
                      if (row.entryId == widget.entry.id) {
                        final attachment = _noteOfEntryByFilename(
                          row.noteFilename,
                        );
                        if (attachment != null) {
                          widget.onSelectLevel?.call(attachment.id);
                        }
                        return;
                      }
                      final childId = row.fromNote
                          ? _noteIdInEntry(row.entryId, row.noteFilename)
                          : null;
                      widget.onOpenEntry?.call(row.entryId, childId: childId);
                    },
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 本篇内按文件名找子笔记（反链点击「同篇」时用）。
  Attachment? _noteOfEntryByFilename(String filename) {
    for (final attachment in _attachments) {
      if (!isNoteAttachment(attachment)) continue;
      if (attachment.filename == filename) return attachment;
    }
    return null;
  }

  /// 别篇里按文件名找子笔记 id（反链跨日记跳转用）。
  String? _noteIdInEntry(String entryId, String filename) {
    for (final attachment in _state.attachmentsOf(entryId)) {
      if (!isNoteAttachment(attachment)) continue;
      if (attachment.filename == filename) return attachment.id;
    }
    return null;
  }

  Widget _buildBody(BuildContext context) {
    switch (_mode) {
      case EditorMode.edit:
        return _buildEditor(context);
      case EditorMode.preview:
        // 渲染视图里没有输入框，焦点得落在这个 Focus 上，Ctrl+Z 才有人接：
        // 勾任务、改交互模块都是结构改动，用户第一反应就是按撤销。
        return Focus(
          key: const Key('preview-focus'),
          autofocus: true,
          onKeyEvent: _handlePageKeys,
          // 预览区可选中复制（整篇包一层，文字、表格、代码块都能拖选）。
          child: SelectionArea(
            child: MarkdownViewPlus(
              data: _bodyController.text,
              resolveLocalPath: _resolveReference,
              emoji: _state.emojiMap,
              resolveName: _nameOfReference,
              onOpenLink: _onOpenReference,
              onModuleChanged: _onModuleChanged,
              onTaskToggle: _onTaskToggle,
              onCalloutRollover: _onCalloutRollover,
              editable: true,
              onSegmentCommit: _onSegmentCommit,
              resolveNote: _resolveNoteText,
              onWikiLink: _onWikiLink,
            ),
          ),
        );
    }
  }

  /// 渲染层块提交：替换该段源码并立即落库。
  void _onSegmentCommit(int start, int end, String replacement) {
    final text = _bodyController.text;
    if (start < 0 || end < start || end > text.length) return;
    final next = text.replaceRange(start, end, replacement);
    if (next == text) return;
    writeBodyText(_bodyController, next);
    _state.draftChanged(body: next, immediate: true);
  }

  /// 预览勾选普通任务：翻转正文第 index 个 checkbox 并立即落库。
  void _onTaskToggle(int index, bool checked) {
    final body = flipTask(_bodyController.text, index, checked);
    if (body == _bodyController.text) return;
    writeBodyText(_bodyController, body);
    _state.draftChanged(body: body, immediate: true);
  }

  /// 计划便签「顺延未完成」：先写目标日，再把原任务勾上并标记。
  Future<void> _onCalloutRollover(String raw, List<String> tasks) async {
    if (tasks.isEmpty) return;
    final now = DateTime.now();
    final tomorrow = DateTime(now.year, now.month, now.day + 1);
    final target = await showDatePicker(
      context: context,
      initialDate: tomorrow,
      firstDate: DateTime(now.year - 1, now.month, now.day),
      lastDate: DateTime(now.year + 1, now.month, now.day),
      helpText: '把未完成任务顺延到',
      cancelText: '取消',
      confirmText: '顺延',
    );
    if (target == null || !mounted) return;
    try {
      final landed = await _state.rolloverPlanTasks(
        tasks: tasks,
        fromDate: widget.entry.entryDate,
        targetDate: target,
      );
      final label = '${landed.month}月${landed.day}日';
      final body = markRolledOverTasks(_bodyController.text, tasks, label);
      if (body != _bodyController.text && mounted) {
        writeBodyText(_bodyController, body);
        _state.draftChanged(body: body, immediate: true);
      }
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(
        context,
      )?.showSnackBar(SnackBar(content: Text('已顺延 ${tasks.length} 项到 $label')));
    } on Object catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(SnackBar(content: Text('顺延失败：$error')));
    }
  }

  /// 交互模块编辑：把新 JSON 写回正文对应代码块并立即落库。
  void _onModuleChanged(String lang, int index, String newJson) {
    final body = replaceBlock(_bodyController.text, index, newJson);
    if (body == _bodyController.text) return;
    writeBodyText(_bodyController, body);
    _state.draftChanged(body: body, immediate: true);
  }

  Widget _buildEditor(BuildContext context) {
    final theme = Theme.of(context);
    final style = AppTheme.editorStyle(
      _state.editorFontSize,
      theme.colorScheme.onSurface,
      fontFamily: _state.editorFont,
    );
    return LayoutBuilder(
      builder: (context, outer) {
        // 专注模式下正文限宽约 900 居中：用左右内边距实现，
        // 不改变子树结构（换结构会让滚动控制器短暂挂到两个 Scrollable）。
        final extra = _zen ? math.max(0.0, (outer.maxWidth - 900) / 2) : 0.0;
        return Padding(
          padding: EdgeInsets.fromLTRB(20 + extra, 8, 20 + extra, 0),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final editorWidth = constraints.maxWidth - 46;
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  SizedBox(
                    width: 36,
                    child: _LineNumberGutter(
                      controller: _bodyController,
                      scroll: _bodyScroll,
                      editorWidth: editorWidth,
                      style: style,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Focus(
                      onKeyEvent: (node, event) {
                        if (event is! KeyDownEvent) {
                          return KeyEventResult.ignored;
                        }
                        final control = isPrimaryModifierPressed(
                          HardwareKeyboard.instance,
                        );
                        final shift = HardwareKeyboard.instance.isShiftPressed;
                        if (control &&
                            shift &&
                            event.logicalKey == LogicalKeyboardKey.keyZ) {
                          if (_bodyController.redo()) {
                            _onBodyChanged(_bodyController.text);
                          }
                          return KeyEventResult.handled;
                        }
                        if (control &&
                            event.logicalKey == LogicalKeyboardKey.keyZ) {
                          if (_bodyController.undo()) {
                            _onBodyChanged(_bodyController.text);
                          }
                          return KeyEventResult.handled;
                        }
                        if (control &&
                            event.logicalKey == LogicalKeyboardKey.keyY) {
                          if (_bodyController.redo()) {
                            _onBodyChanged(_bodyController.text);
                          }
                          return KeyEventResult.handled;
                        }
                        if (control &&
                            shift &&
                            event.logicalKey == LogicalKeyboardKey.keyV) {
                          _pasteScreenshot();
                          return KeyEventResult.handled;
                        }
                        if (control &&
                            event.logicalKey == LogicalKeyboardKey.keyF) {
                          showFindReplaceDialog(
                            context,
                            _bodyController,
                            () => _onBodyChanged(_bodyController.text),
                          );
                          return KeyEventResult.handled;
                        }
                        if (control &&
                            event.logicalKey == LogicalKeyboardKey.keyP) {
                          showCommandPalette(
                            context,
                            _bodyController,
                            onChanged: () =>
                                _onBodyChanged(_bodyController.text),
                          );
                          return KeyEventResult.handled;
                        }
                        if (event.logicalKey == LogicalKeyboardKey.tab) {
                          indentSelection(_bodyController, outdent: shift);
                          _onBodyChanged(_bodyController.text);
                          return KeyEventResult.handled;
                        }
                        if (event.logicalKey == LogicalKeyboardKey.enter &&
                            !shift &&
                            !control) {
                          final next = continueListOnEnter(
                            _bodyController.value,
                          );
                          if (next != null) {
                            _bodyController.value = next;
                            _onBodyChanged(_bodyController.text);
                            return KeyEventResult.handled;
                          }
                        }
                        return KeyEventResult.ignored;
                      },
                      child: TextField(
                        key: const Key('editor-body'),
                        controller: _bodyController,
                        focusNode: _bodyFocus,
                        scrollController: _bodyScroll,
                        onChanged: _onBodyChanged,
                        maxLines: null,
                        expands: true,
                        textAlignVertical: TextAlignVertical.top,
                        keyboardType: TextInputType.multiline,
                        inputFormatters: <TextInputFormatter>[
                          AutoPairFormatter(),
                        ],
                        style: style,
                        decoration: const InputDecoration(
                          border: InputBorder.none,
                          isDense: true,
                          contentPadding: EdgeInsets.zero,
                          hintText: '写点什么…支持 Markdown，输入后自动保存',
                        ),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        );
      },
    );
  }

  /// 任务进度：解析正文 `- [ ]` / `- [x]`，勾选即改写正文并立即落库。
  Future<void> _showTasks() async {
    final pattern = RegExp(r'^(\s*[-*+] \[)([ xX])(\])', multiLine: true);
    var text = _bodyController.text;
    if (pattern.allMatches(text).isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('正文里没有 - [ ] / - [x] 任务')));
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) {
          final matches = pattern.allMatches(text).toList();
          final done = matches.where((m) => m.group(2) != ' ').length;
          return AlertDialog(
            title: Text('任务进度 $done/${matches.length}'),
            content: SizedBox(
              width: 480,
              child: ListView(
                shrinkWrap: true,
                children: <Widget>[
                  for (var i = 0; i < matches.length; i++)
                    CheckboxListTile(
                      dense: true,
                      value: matches[i].group(2) != ' ',
                      title: Text(
                        text
                            .substring(
                              matches[i].end,
                              _lineEnd(text, matches[i].end),
                            )
                            .trim(),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onChanged: (value) {
                        final m = matches[i];
                        final pos = m.start + m.group(1)!.length;
                        text = text.replaceRange(
                          pos,
                          pos + 1,
                          value == true ? 'x' : ' ',
                        );
                        setDialogState(() {});
                      },
                    ),
                ],
              ),
            ),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('关闭'),
              ),
            ],
          );
        },
      ),
    );
    if (!mounted) return;
    if (text != _bodyController.text) {
      writeBodyText(_bodyController, text);
      _state.draftChanged(body: text, immediate: true);
    }
  }

  static int _lineEnd(String text, int from) {
    final i = text.indexOf('\n', from);
    return i < 0 ? text.length : i;
  }

  /// 新建子笔记：只问文件名，建完直接在编辑区里打开（不跳新页面）。
  ///
  /// 文件名必填、当天不重名（重名自动加序号）：约束放在子笔记上，
  /// 主笔记只管导览，允许全空。
  Future<void> _createChildNote() async {
    final taken = <String>{
      for (final attachment in _attachments)
        if (isNoteAttachment(attachment)) attachment.filename.toLowerCase(),
    };
    final controller = TextEditingController(
      text: AppState.uniqueNoteName('', taken),
    );
    final name = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('新建子笔记'),
        content: TextField(
          controller: controller,
          autofocus: true,
          onSubmitted: (value) => Navigator.of(dialogContext).pop(value),
          decoration: const InputDecoration(
            labelText: '文件名',
            hintText: '例如：学习笔记.md',
            border: OutlineInputBorder(),
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(controller.text),
            child: const Text('创建'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (name == null || !mounted) return;
    final wanted = AppState.uniqueNoteName(name, const <String>{});
    final filename = AppState.uniqueNoteName(name, taken);
    if (filename.toLowerCase() != wanted.toLowerCase()) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('同一天已有「$wanted」，改用「$filename」')));
    }
    setState(() => _busy = true);
    try {
      final note = await _state.saveMarkdownNote(
        widget.entry,
        filename: filename,
        text: '',
      );
      if (!mounted) return;
      final updated = _state.entryRepo.findById(widget.entry.id);
      if (updated != null) {
        writeBodyText(_bodyController, updated.bodyMd);
        _onBodyChanged(updated.bodyMd);
      }
      _reloadAttachments();
      widget.onSelectLevel?.call(note.id);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// [chars] 传子笔记字数时，页脚只报那一篇（就地编辑子笔记的场景）。
  Widget _buildMobileBottomBar(BuildContext context, {bool childMode = false}) {
    final scheme = Theme.of(context).colorScheme;
    final controller = childMode ? _childBody : _bodyController;

    void syncText() {
      final target = controller;
      if (target == null) return;
      if (childMode) {
        _onChildChanged(target.text);
      } else {
        _onBodyChanged(target.text);
      }
    }

    void undo(bool redo) {
      final target = _undoTarget;
      final changed = redo ? target.redo() : target.undo();
      if (!changed) return;
      _applyUndoToState(target);
      _focusUndoTarget(target);
    }

    Future<void> insertEmoji() async {
      final code = await showEmojiPicker(context, state: _state);
      if (code == null || !mounted || controller == null) return;
      insertSymbol(controller, SymbolItem(code, ':$code: '));
      syncText();
    }

    return Material(
      key: const Key('editor-mobile-toolbar'),
      color: scheme.surfaceContainerHighest.withValues(alpha: 0.55),
      child: SizedBox(
        height: 48,
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Row(
            children: <Widget>[
              IconButton(
                key: const Key('mobile-undo'),
                tooltip: '撤销',
                onPressed: () => undo(false),
                icon: const Icon(Icons.undo),
              ),
              IconButton(
                key: const Key('mobile-redo'),
                tooltip: '重做',
                onPressed: () => undo(true),
                icon: const Icon(Icons.redo),
              ),
              IconButton(
                tooltip: '符号与公式',
                onPressed: controller == null
                    ? null
                    : () async {
                        await showSymbolPalette(context, controller);
                        if (mounted) syncText();
                      },
                icon: const Icon(Icons.functions),
              ),
              IconButton(
                tooltip: '表情',
                onPressed: controller == null ? null : insertEmoji,
                icon: const Icon(Icons.emoji_emotions_outlined),
              ),
              if (!childMode)
                PopupMenuButton<String>(
                  key: const Key('mobile-attach-menu'),
                  tooltip: '附件与拍照',
                  icon: const Icon(Icons.attach_file),
                  onSelected: (value) {
                    if (value == 'file') {
                      _insertAttachment();
                    } else if (value == 'camera') {
                      _takePhoto();
                    }
                  },
                  itemBuilder: (menuContext) => <PopupMenuEntry<String>>[
                    const PopupMenuItem<String>(
                      key: Key('mobile-attach-file'),
                      value: 'file',
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Icon(Icons.folder_open_outlined, size: 18),
                          SizedBox(width: 10),
                          Text('选择文件'),
                        ],
                      ),
                    ),
                    if (isMobilePlatform())
                      const PopupMenuItem<String>(
                        key: Key('mobile-attach-camera'),
                        value: 'camera',
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Icon(Icons.photo_camera_outlined, size: 18),
                            SizedBox(width: 10),
                            Text('拍照'),
                          ],
                        ),
                      ),
                  ],
                ),
              if (!childMode)
                IconButton(
                  tooltip: '任务进度（勾选 checkbox）',
                  onPressed: _showTasks,
                  icon: const Icon(Icons.checklist_outlined),
                ),
              if (!childMode)
                IconButton(
                  key: const Key('mobile-camera-button'),
                  tooltip: '拍照',
                  onPressed: _busy ? null : _takePhoto,
                  icon: const Icon(Icons.photo_camera_outlined),
                ),
              if (!childMode)
                IconButton(
                  key: const Key('mobile-share-button'),
                  tooltip: '分享 .md',
                  onPressed: _busy ? null : _shareEntry,
                  icon: const Icon(Icons.share_outlined),
                ),
              IconButton(
                tooltip: '历史版本',
                onPressed: _openHistory,
                icon: const Icon(Icons.history),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildFooter(BuildContext context, ColorScheme scheme, {int? chars}) {
    final theme = Theme.of(context);
    final childMode = chars != null;
    var childChars = 0;
    for (final attachment in _attachments) {
      if (!attachment.filename.toLowerCase().endsWith('.md')) continue;
      childChars += countCharacters(_state.attachmentText(attachment) ?? '');
    }
    final updated = widget.entry.updatedAt;
    final style = theme.textTheme.labelSmall?.copyWith(
      color: scheme.onSurfaceVariant,
    );
    return Padding(
      key: const Key('editor-footer'),
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
      child: SizedBox(
        width: double.infinity,
        // 窄窗口下两段文字改为换行排列，避免 Row 溢出
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          spacing: 12,
          runSpacing: 2,
          children: <Widget>[
            // 主笔记字数走 ValueNotifier：输入时只重建这一小块，不重建整页。
            ValueListenableBuilder<int>(
              valueListenable: _bodyChars,
              builder: (context, mainChars, _) {
                final totalChars = childMode ? chars : mainChars + childChars;
                return Tooltip(
                  message:
                      '字数按字符统计：不计空格与换行，Markdown 标记（#、*、[] 等）也计入。\n'
                      '当前 $totalChars 字。',
                  child: Text(
                    childMode
                        ? '子笔记 · $totalChars 字'
                        : '${formatDayLabel(widget.entry.entryDate)} · $totalChars 字'
                              '${childChars > 0 ? '（子 $childChars）' : ''}',
                    style: style,
                  ),
                );
              },
            ),
            Tooltip(
              message:
                  '自动保存：停止输入约 0.8 秒后写入数据库；切换日记或关闭窗口前也会保存。\n'
                  '最后保存 ${formatDateTime(updated)}。',
              child: Text('最后保存 ${formatDateTime(updated)}', style: style),
            ),
          ],
        ),
      ),
    );
  }
}

/// 标签编辑对话框：自己管理 TextEditingController，
/// 避免「对话框还在退场动画里，controller 已经被外部 dispose」。
class _TagEditDialog extends StatefulWidget {
  const _TagEditDialog({required this.initial});

  final List<String> initial;

  @override
  State<_TagEditDialog> createState() => _TagEditDialogState();
}

class _TagEditDialogState extends State<_TagEditDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initial.join(' '),
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  /// 逗号/空格/顿号分隔，允许用户顺手敲 `#标签`。
  static List<String> parse(String raw) => raw
      .split(RegExp(r'[,，、\s]+'))
      .map((tag) => tag.trim().replaceAll(RegExp(r'^#+'), '').trim())
      .where((tag) => tag.isNotEmpty)
      .toList(growable: false);

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('编辑标签'),
      content: TextField(
        key: const Key('tag-input'),
        controller: _controller,
        autofocus: true,
        decoration: const InputDecoration(
          hintText: '空格或逗号分隔，例如：旅行 杭州',
          helperText: '标签会写进导出 .md 的 front matter，也能在搜索框里搜到',
        ),
        onSubmitted: (value) => Navigator.of(context).pop(parse(value)),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(parse(_controller.text)),
          child: const Text('保存'),
        ),
      ],
    );
  }
}

/// 行号栏：只渲染可视区，行高按「行内容 + 围栏状态 + 宽度 + 字号」缓存。
///
/// 旧实现每次按键都对全文每行 `TextPainter.layout` 一遍，再建等量 SizedBox：
/// 5000 行光度量就 ~600ms。现在三件事：
/// 1. 行高只在第一次遇到这一行时度量，之后命中缓存；
/// 2. 只给可视区（+120px 缓冲）建 Text，不再建几千个 Widget；
/// 3. 行号直接按正文滚动偏移平移，不再维护第二个 ScrollController 做同步。
class _LineNumberGutter extends StatefulWidget {
  const _LineNumberGutter({
    required this.controller,
    required this.scroll,
    required this.editorWidth,
    required this.style,
  });

  final TextEditingController controller;
  final ScrollController scroll;
  final double editorWidth;
  final TextStyle style;

  @override
  State<_LineNumberGutter> createState() => _LineNumberGutterState();
}

class _LineNumberGutterState extends State<_LineNumberGutter> {
  final Map<String, double> _heightCache = <String, double>{};
  static const int _cacheLimit = 40000;

  /// 上一次算过的行高前缀和；纯滚动时直接复用，不重复扫全文。
  String _metricsText = '';
  String _metricsSignature = '';
  List<double> _tops = const <double>[];
  List<String> _lines = const <String>[];

  late final Listenable _repaint = Listenable.merge(<Listenable>[
    widget.controller,
    widget.scroll,
  ]);

  String get _signature =>
      '${widget.editorWidth}|${widget.style.fontSize}|'
      '${widget.style.fontFamily}|${widget.style.height}';

  double _heightOf(String line, bool inFence, ColorScheme scheme) {
    final key = '$_signature|${inFence ? 1 : 0}|$line';
    final cached = _heightCache[key];
    if (cached != null) return cached;
    // 必须用与控制器相同的 span 度量：粗体标题字形更宽、围栏内换等宽字体，
    // plain 样式量出的软换行位置与真实渲染不同，行号会累积漂移。
    final span = line.isEmpty
        ? TextSpan(text: ' ', style: widget.style)
        : TextSpan(
            style: widget.style,
            children: editorLineSpans(
              line,
              base: widget.style,
              heading: scheme.primary,
              code: scheme.tertiary,
              mathColor: scheme.secondary,
              link: scheme.tertiary,
              inFence: inFence,
            ),
          );
    final painter = TextPainter(text: span, textDirection: TextDirection.ltr)
      ..layout(maxWidth: math.max(widget.editorWidth, 80));
    final height = math.max(
      painter.height,
      (widget.style.fontSize ?? 14) * 1.6,
    );
    if (_heightCache.length > _cacheLimit) _heightCache.clear();
    _heightCache[key] = height;
    return height;
  }

  void _ensureMetrics(ColorScheme scheme) {
    final text = widget.controller.text;
    if (text == _metricsText && _signature == _metricsSignature) return;
    final lines = text.split('\n');
    final tops = List<double>.filled(lines.length + 1, 0);
    var inFence = false;
    for (var i = 0; i < lines.length; i++) {
      tops[i + 1] = tops[i] + _heightOf(lines[i], inFence, scheme);
      if (lines[i].trimLeft().startsWith('```')) inFence = !inFence;
    }
    _lines = lines;
    _tops = tops;
    _metricsText = text;
    _metricsSignature = _signature;
  }

  /// 光标所在行（按硬换行数，不分配子串）。
  int _lineAt(int offset) {
    var line = 0;
    var index = _metricsText.indexOf('\n');
    while (index >= 0 && index < offset) {
      line++;
      index = _metricsText.indexOf('\n', index + 1);
    }
    return line;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return LayoutBuilder(
      builder: (context, constraints) {
        final viewport = constraints.maxHeight;
        return SizedBox(
          height: viewport.isFinite ? viewport : null,
          child: ClipRect(
            child: ListenableBuilder(
              listenable: _repaint,
              builder: (context, _) {
                _ensureMetrics(scheme);
                final text = widget.controller.text;
                final selection = widget.controller.selection;
                final offset = selection.baseOffset < 0
                    ? text.length
                    : selection.baseOffset.clamp(0, text.length);
                final currentLine = _lineAt(offset);
                final scrollOffset = widget.scroll.hasClients
                    ? widget.scroll.offset
                    : 0.0;
                final bottom =
                    scrollOffset + (viewport.isFinite ? viewport : 800) + 120;

                // 二分找第一个可见行：tops 单调递增。
                var low = 0;
                var high = _tops.length - 1;
                while (low < high) {
                  final mid = (low + high + 1) ~/ 2;
                  if (_tops[mid] <= scrollOffset) {
                    low = mid;
                  } else {
                    high = mid - 1;
                  }
                }
                final first = low.clamp(
                  0,
                  _lines.isEmpty ? 0 : _lines.length - 1,
                );
                var last = first;
                while (last < _lines.length && _tops[last] < bottom) {
                  last++;
                }

                return Stack(
                  clipBehavior: Clip.hardEdge,
                  children: <Widget>[
                    for (var i = first; i < last; i++)
                      Positioned(
                        key: ValueKey<String>('gutter-$i'),
                        top: _tops[i] - scrollOffset,
                        right: 0,
                        child: Padding(
                          padding: const EdgeInsets.only(top: 2, right: 4),
                          child: Text(
                            '${i + 1}',
                            style: widget.style.copyWith(
                              fontSize: (widget.style.fontSize ?? 14) * 0.8,
                              color: i == currentLine
                                  ? scheme.primary
                                  : scheme.onSurfaceVariant.withValues(
                                      alpha: 0.45,
                                    ),
                              fontWeight: i == currentLine
                                  ? FontWeight.w700
                                  : FontWeight.w400,
                            ),
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
        );
      },
    );
  }
}
