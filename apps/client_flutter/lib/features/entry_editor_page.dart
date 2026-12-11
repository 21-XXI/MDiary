import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../core/formatters.dart';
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

enum EditorMode { edit, split, preview }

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
  });

  final AppState state;
  final Entry entry;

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
  late final TextEditingController _titleController = TextEditingController(
    text: widget.entry.title,
  );
  late final MarkdownEditingController _bodyController = MarkdownEditingController(
    text: widget.entry.bodyMd,
  );
  final FocusNode _bodyFocus = FocusNode();
  final ScrollController _bodyScroll = ScrollController();
  final ScrollController _gutterScroll = ScrollController();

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

  @override
  void initState() {
    super.initState();
    _reloadAttachments();
    _syncChild();
    _bodyScroll.addListener(() {
      if (_gutterScroll.hasClients && _bodyScroll.hasClients) {
        _gutterScroll.jumpTo(_bodyScroll.offset);
      }
    });

  }

  @override
  void didUpdateWidget(covariant EntryEditorPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.entry.id != widget.entry.id) {
      _titleController.text = widget.entry.title;
      _bodyController.text = widget.entry.bodyMd;
      _reloadAttachments();
    _bodyScroll.addListener(() {
      if (_gutterScroll.hasClients && _bodyScroll.hasClients) {
        _gutterScroll.jumpTo(_bodyScroll.offset);
      }
    });
    }
    if (oldWidget.entry.id != widget.entry.id ||
        oldWidget.activeChildId != widget.activeChildId) {
      _syncChild();
    }
  }

  @override
  void dispose() {
    _childSaveTimer?.cancel();
    _childBody?.dispose();
    _titleController.dispose();
    _bodyController.dispose();
    _bodyFocus.dispose();
    _bodyScroll.dispose();
    _gutterScroll.dispose();
    super.dispose();
  }

  /// 把编辑区切到 [widget.activeChildId] 指向的子笔记（或切回主笔记）。
  ///
  /// 切换前先把没落库的改动冲掉，避免「点走就丢」。
  void _syncChild() {
    _flushChildNow();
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

  void _onChildChanged(String value) {
    _childSaveTimer?.cancel();
    _childSaveTimer = Timer(const Duration(milliseconds: 800), _flushChildNow);
    setState(() {});
  }

  /// 子笔记就地保存：同一份 md 更新内容，主文件里的链接由 AppState 同步重写。
  void _flushChildNow() {
    _childSaveTimer?.cancel();
    final child = _child;
    final controller = _childBody;
    if (child == null || controller == null) return;
    if (controller.text == _childSavedText) return;
    final text = controller.text;
    _childSavedText = text;
    unawaited(
      _state
          .saveMarkdownNote(
            widget.entry,
            filename: child.filename,
            text: text,
            existing: child,
          )
          .then((saved) {
            if (!mounted) return;
            setState(() {
              _child = saved;
              _reloadAttachments();
            });
          }),
    );
  }

  void _reloadAttachments() {
    _attachments = _state.attachmentsOf(widget.entry.id);
  }

  void _onTitleChanged(String value) {
    _state.draftChanged(title: value);
    _reloadAttachments();
    _bodyScroll.addListener(() {
      if (_gutterScroll.hasClients && _bodyScroll.hasClients) {
        _gutterScroll.jumpTo(_bodyScroll.offset);
      }
    });
  }

  void _onBodyChanged(String value) {
    _state.draftChanged(body: value);
    // wiki 补全触发：光标前未闭合的 `[[前缀`（库级候选，代码块内不弹）。
    final cursor = _bodyController.selection.baseOffset;
    _wikiTrigger = detectWikiTrigger(value, cursor < 0 ? value.length : cursor);
    setState(() {});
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
      for (final item
          in rankWikiCandidates(trigger.query, _state.wikiCandidates()))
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
            ActionChip(
              label: Text(slug),
              onPressed: () => _insertWiki(slug),
            ),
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
      final path = await _state.exportCurrent(widget.entry);
      if (path != null && mounted) _showMessage('已导出到 $path');
    } catch (error) {
      if (mounted) _showMessage('导出失败：$error');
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
    return Column(
      children: <Widget>[
        _buildToolbar(context),
        const Divider(height: 1),
        Expanded(child: _buildBody(context)),
        _buildWikiBar(context),
        const Divider(height: 1),
        _buildFooter(context, scheme),
      ],
    );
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
              ? MarkdownViewPlus(
                  data: controller.text,
                  resolveLocalPath: _resolveReference,
                  emoji: _state.emojiMap,
                  resolveName: _nameOfReference,
                  onOpenLink: _onOpenReference,
                  resolveNote: _resolveNoteText,
                  onModuleChanged: (lang, index, json) {
                    controller.text = replaceBlock(controller.text, index, json);
                    _onChildChanged(controller.text);
                  },
                  onTaskToggle: (index, checked) {
                    controller.text = flipTask(controller.text, index, checked);
                    _onChildChanged(controller.text);
                  },
                )
              : Padding(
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
        const Divider(height: 1),
        _buildFooter(context, scheme, chars: controller.text.length),
      ],
    );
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

  Widget _buildToolbar(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 10, 12, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          TextField(
            key: const Key('editor-title'),
            controller: _titleController,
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
                      icon: Icon(Icons.edit_note, size: 18),
                      label: Text('编辑'),
                    ),
                    ButtonSegment<EditorMode>(
                      value: EditorMode.split,
                      icon: Icon(Icons.vertical_split_outlined, size: 18),
                      label: Text('分栏'),
                    ),
                    ButtonSegment<EditorMode>(
                      value: EditorMode.preview,
                      icon: Icon(Icons.visibility_outlined, size: 18),
                      label: Text('预览'),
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
                        if (value == 'find') {
                          showFindReplaceDialog(
                            context,
                            _bodyController,
                            () => _onBodyChanged(_bodyController.text),
                          );
                        } else if (value == 'outline') {
                          showOutlineDialog(context, _bodyController, _bodyFocus);
                        } else if (value == 'commands') {
                          showCommandPalette(
                            context,
                            _bodyController,
                            onChanged: () => _onBodyChanged(_bodyController.text),
                          );
                        }
                      },
                      itemBuilder: (menuContext) => const <PopupMenuEntry<String>>[
                        PopupMenuItem<String>(
                          value: 'find',
                          child: Text('查找替换（Ctrl+F）'),
                        ),
                        PopupMenuItem<String>(
                          value: 'outline',
                          child: Text('大纲'),
                        ),
                        PopupMenuItem<String>(
                          value: 'commands',
                          child: Text('命令面板（Ctrl+P）'),
                        ),
                      ],
                    ),
                    IconButton(
                      tooltip: '任务进度（勾选 checkbox）',
                      onPressed: _showTasks,
                      icon: const Icon(Icons.checklist_outlined),
                    ),
                    IconButton(
                      tooltip: '符号与公式',
                      onPressed: () => showSymbolPalette(context, _bodyController),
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
                      tooltip: '粘贴截图（Ctrl+Shift+V）',
                      onPressed: _busy ? null : _pasteScreenshot,
                      icon: const Icon(Icons.add_photo_alternate_outlined),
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
                        final attachment = _noteOfEntryByFilename(row.noteFilename);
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
        return MarkdownViewPlus(
          data: _bodyController.text,
          resolveLocalPath: _resolveReference,
          emoji: _state.emojiMap,
          resolveName: _nameOfReference,
          onOpenLink: _onOpenReference,
          onModuleChanged: _onModuleChanged,
          onTaskToggle: _onTaskToggle,
          resolveNote: _resolveNoteText,
          onWikiLink: _onWikiLink,
        );
      case EditorMode.split:
        return Row(
          children: <Widget>[
            Expanded(child: _buildEditor(context)),
            const VerticalDivider(width: 1),
            Expanded(
              child: MarkdownViewPlus(
                data: _bodyController.text,
                resolveLocalPath: _resolveReference,
                emoji: _state.emojiMap,
                resolveName: _nameOfReference,
                onOpenLink: _onOpenReference,
                onModuleChanged: _onModuleChanged,
                onTaskToggle: _onTaskToggle,
                resolveNote: _resolveNoteText,
                onWikiLink: _onWikiLink,
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 48),
              ),
            ),
          ],
        );
    }
  }

  /// 预览勾选普通任务：翻转正文第 index 个 checkbox 并立即落库。
  void _onTaskToggle(int index, bool checked) {
    final body = flipTask(_bodyController.text, index, checked);
    if (body == _bodyController.text) return;
    _bodyController.text = body;
    _state.draftChanged(body: body, immediate: true);
  }

  /// 交互模块编辑：把新 JSON 写回正文对应代码块并立即落库。
  void _onModuleChanged(String lang, int index, String newJson) {
    final body = replaceBlock(_bodyController.text, index, newJson);
    if (body == _bodyController.text) return;
    _bodyController.text = body;
    _state.draftChanged(body: body, immediate: true);
  }

  Widget _buildEditor(BuildContext context) {
    final theme = Theme.of(context);
    final style = AppTheme.editorStyle(
      _state.editorFontSize,
      theme.colorScheme.onSurface,
      fontFamily: _state.editorFont,
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final editorWidth = constraints.maxWidth - 46;
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              SizedBox(
                width: 36,
                child: ValueListenableBuilder<TextEditingValue>(
                  valueListenable: _bodyController,
                  builder: (context, value, _) {
                    final lines = value.text.split('\n');
                    final offset = value.selection.baseOffset.clamp(0, value.text.length);
                    final currentLine =
                        '\n'.allMatches(value.text.substring(0, offset)).length;
                    final heights = <double>[];
                    final scheme = theme.colorScheme;
                    var inFence = false;
                    for (final line in lines) {
                      // 必须用与控制器相同的 span 度量：粗体标题字形更宽、
                      // 围栏内换等宽字体，plain 样式量出的软换行位置与真实渲染
                      // 不同，行号会累积漂移。
                      final span = line.isEmpty
                          ? TextSpan(text: ' ', style: style)
                          : TextSpan(
                              style: style,
                              children: editorLineSpans(
                                line,
                                base: style,
                                heading: scheme.primary,
                                code: scheme.tertiary,
                                mathColor: scheme.secondary,
                                link: scheme.tertiary,
                                inFence: inFence,
                              ),
                            );
                      if (line.trimLeft().startsWith('```')) inFence = !inFence;
                      final painter = TextPainter(
                        text: span,
                        textDirection: TextDirection.ltr,
                      )..layout(maxWidth: math.max(editorWidth, 80));
                      heights.add(math.max(painter.height, style.fontSize! * 1.6));
                    }
                    final children = <Widget>[];
                    for (var i = 0; i < lines.length; i++) {
                      children.add(
                        SizedBox(
                          height: heights[i],
                          child: Align(
                            alignment: Alignment.topRight,
                            child: Padding(
                              padding: const EdgeInsets.only(top: 2, right: 4),
                              child: Text(
                                '${i + 1}',
                                style: style.copyWith(
                                  fontSize: (style.fontSize ?? 14) * 0.8,
                                  color: i == currentLine
                                      ? theme.colorScheme.primary
                                      : theme.colorScheme.onSurfaceVariant
                                            .withValues(alpha: 0.45),
                                  fontWeight: i == currentLine
                                      ? FontWeight.w700
                                      : FontWeight.w400,
                                ),
                              ),
                            ),
                          ),
                        ),
                      );
                    }
                    return SingleChildScrollView(
                      controller: _gutterScroll,
                      physics: const NeverScrollableScrollPhysics(),
                      child: Column(children: children),
                    );
                  },
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Focus(
                  onKeyEvent: (node, event) {
                    if (event is! KeyDownEvent) return KeyEventResult.ignored;
                    final control = HardwareKeyboard.instance.isControlPressed;
                    final shift = HardwareKeyboard.instance.isShiftPressed;
                    if (control &&
                        shift &&
                        event.logicalKey == LogicalKeyboardKey.keyV) {
                      _pasteScreenshot();
                      return KeyEventResult.handled;
                    }
                    if (control && event.logicalKey == LogicalKeyboardKey.keyF) {
                      showFindReplaceDialog(
                        context,
                        _bodyController,
                        () => _onBodyChanged(_bodyController.text),
                      );
                      return KeyEventResult.handled;
                    }
                    if (control && event.logicalKey == LogicalKeyboardKey.keyP) {
                      showCommandPalette(
                        context,
                        _bodyController,
                        onChanged: () => _onBodyChanged(_bodyController.text),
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
                      final next = continueListOnEnter(_bodyController.value);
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
                    inputFormatters: <TextInputFormatter>[AutoPairFormatter()],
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
  }

  /// 任务进度：解析正文 `- [ ]` / `- [x]`，勾选即改写正文并立即落库。
  Future<void> _showTasks() async {
    final pattern = RegExp(r'^(\s*[-*+] \[)([ xX])(\])', multiLine: true);
    var text = _bodyController.text;
    if (pattern.allMatches(text).isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('正文里没有 - [ ] / - [x] 任务')),
      );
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
      _bodyController.text = text;
      _state.draftChanged(body: text, immediate: true);
    }
  }

  static int _lineEnd(String text, int from) {
    final i = text.indexOf('\n', from);
    return i < 0 ? text.length : i;
  }

  /// 新建子笔记：只问文件名，建完直接在编辑区里打开（不跳新页面）。
  Future<void> _createChildNote() async {
    final controller = TextEditingController(text: '子笔记.md');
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
    final trimmed = name.trim();
    final filename = trimmed.isEmpty
        ? '子笔记.md'
        : (trimmed.toLowerCase().endsWith('.md') ? trimmed : '$trimmed.md');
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
        _bodyController.text = updated.bodyMd;
        _onBodyChanged(updated.bodyMd);
      }
      _reloadAttachments();
      widget.onSelectLevel?.call(note.id);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// [chars] 传子笔记字数时，页脚只报那一篇（就地编辑子笔记的场景）。
  Widget _buildFooter(
    BuildContext context,
    ColorScheme scheme, {
    int? chars,
  }) {
    final theme = Theme.of(context);
    final childMode = chars != null;
    final mainChars = countCharacters(_bodyController.text);
    var childChars = 0;
    for (final attachment in _attachments) {
      if (!attachment.filename.toLowerCase().endsWith('.md')) continue;
      childChars += countCharacters(_state.attachmentText(attachment) ?? '');
    }
    final totalChars = childMode ? chars : mainChars + childChars;
    final updated = widget.entry.updatedAt;
    final style = theme.textTheme.labelSmall?.copyWith(
      color: scheme.onSurfaceVariant,
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
      child: SizedBox(
        width: double.infinity,
        // 窄窗口下两段文字改为换行排列，避免 Row 溢出
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          spacing: 12,
          runSpacing: 2,
          children: <Widget>[
            Tooltip(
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
