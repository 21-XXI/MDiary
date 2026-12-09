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
import '../ui/markdown_view.dart';
import 'child_note_page.dart';
import '../ui/emoji_picker.dart';
import '../ui/markdown_editor.dart';
import '../ui/symbol_palette.dart';

enum EditorMode { edit, split, preview }

/// 右侧编辑区：标题 + 正文 + 工具栏 + 附件条。
///
/// 本组件不直接写数据库：内容变化交给 AppState 做 800ms 防抖落库。
class EntryEditorPage extends StatefulWidget {
  const EntryEditorPage({super.key, required this.state, required this.entry});

  final AppState state;
  final Entry entry;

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

  /// 三栏开关（窄窗自动退化标签页，不受这两个开关影响）。
  bool _showNotes = true;
  bool _showAttachments = true;
  List<Attachment> _attachments = const <Attachment>[];
  bool _busy = false;

  AppState get _state => widget.state;

  @override
  void initState() {
    super.initState();
    _reloadAttachments();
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
  }

  @override
  void dispose() {
    _titleController.dispose();
    _bodyController.dispose();
    _bodyFocus.dispose();
    _bodyScroll.dispose();
    _gutterScroll.dispose();
    super.dispose();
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
    // wiki 补全触发：行尾未闭合的 `[[前缀`。
    final trigger = RegExp(r'\[\[([^\]\n]*)$').firstMatch(value);
    _wikiQuery = trigger?.group(1);
    setState(() {});
  }

  String? _wikiQuery;

  String? _resolveNoteText(String slug) {
    final note = noteBySlug(_attachments, slug);
    if (note == null) return null;
    return _state.attachmentText(note);
  }

  List<Attachment> get _wikiSuggestions {
    final query = _wikiQuery;
    if (query == null) return const <Attachment>[];
    return <Attachment>[
      for (final attachment in _attachments)
        if (isNoteAttachment(attachment) &&
            noteSlug(attachment.filename).contains(query))
          attachment,
    ];
  }

  void _insertWiki(String slug) {
    final value = _bodyController.text;
    final trigger = RegExp(r'\[\[([^\]\n]*)$').firstMatch(value);
    if (trigger == null) return;
    final next = value.replaceRange(trigger.start, trigger.end, '[[$slug]]');
    _bodyController.text = next;
    _wikiQuery = null;
    _onBodyChanged(next);
  }

  /// wiki 补全条：输入 `[[` 时列出匹配子笔记，点选插入闭合链接。
  Widget _buildWikiBar(BuildContext context) {
    final suggestions = _wikiSuggestions;
    if (_wikiQuery == null || suggestions.isEmpty) {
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
          Text('[[ 补全', style: theme.textTheme.labelSmall),
          for (final note in suggestions.take(8))
            ActionChip(
              label: Text(noteSlug(note.filename)),
              onPressed: () => _insertWiki(noteSlug(note.filename)),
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
    // wiki 内链 / 嵌入卡片打开：[[slug]] → 子笔记。
    if (reference.startsWith('wiki:')) {
      final note = noteBySlug(_attachments, reference.substring(5));
      if (note != null) {
        _showNoteDialog(existing: note);
        return;
      }
      _showMessage('子笔记不存在：${reference.substring(5)}');
      return;
    }
    // 三级架构内链：子 md 在应用内打开编辑，不丢给系统编辑器。
    final sha = shaFromAssetsRef(reference);
    if (sha != null) {
      final note = noteBySha(_attachments, sha);
      if (note != null && isNoteAttachment(note)) {
        _showNoteDialog(existing: note);
        return;
      }
    }
    if (reference.toLowerCase().endsWith('.md') &&
        !reference.startsWith('http')) {
      final slug = noteSlug(p.basename(reference));
      final note = noteBySlug(_attachments, slug);
      if (note != null) {
        _showNoteDialog(existing: note);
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
    return Column(
      children: <Widget>[
        _buildToolbar(context),
        const Divider(height: 1),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              // 三栏：主 md 导览 | 子笔记 | 附件参考；窄窗退化标签页。
              if (constraints.maxWidth < 900) {
                return DefaultTabController(
                  length: 3,
                  child: Column(
                    children: <Widget>[
                      const TabBar(
                        tabs: <Widget>[
                          Tab(text: '导览'),
                          Tab(text: '子笔记'),
                          Tab(text: '附件'),
                        ],
                      ),
                      Expanded(
                        child: TabBarView(
                          children: <Widget>[
                            _buildBody(context),
                            _notesPanel(context),
                            _attachmentsPanel(context),
                          ],
                        ),
                      ),
                    ],
                  ),
                );
              }
              return Row(
                children: <Widget>[
                  Expanded(child: _buildBody(context)),
                  if (_showNotes) ...<Widget>[
                    const VerticalDivider(width: 1),
                    SizedBox(width: 260, child: _notesPanel(context)),
                  ],
                  if (_showAttachments) ...<Widget>[
                    const VerticalDivider(width: 1),
                    SizedBox(width: 240, child: _attachmentsPanel(context)),
                  ],
                ],
              );
            },
          ),
        ),
        if (_attachments.isNotEmpty && !_showAttachments) ...<Widget>[
          const Divider(height: 1),
          _buildAttachmentStrip(context),
        ],
        _buildWikiBar(context),
        const Divider(height: 1),
        _buildFooter(context, scheme),
      ],
    );
  }

  /// 中栏：子 md 笔记列表（三级架构第二级）。
  Widget _notesPanel(BuildContext context) {
    final theme = Theme.of(context);
    final notes = <Attachment>[
      for (final attachment in _attachments)
        if (isNoteAttachment(attachment)) attachment,
    ];
    // 反链统计：其它子笔记正文里 [[slug]] 指向本篇的次数。
    final incoming = <String, int>{};
    for (final source in notes) {
      final text = _state.attachmentText(source) ?? '';
      for (final match
          in RegExp(r'\[\[([^\]\n]+)\]\]').allMatches(text)) {
        final target = match.group(1)!.trim();
        incoming[target] = (incoming[target] ?? 0) + 1;
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 4, 4),
          child: Row(
            children: <Widget>[
              Text('子笔记 ${notes.length}', style: theme.textTheme.titleSmall),
              const Spacer(),
              IconButton(
                tooltip: '新建子笔记',
                icon: const Icon(Icons.note_add_outlined, size: 18),
                onPressed: _busy ? null : () => _showNoteDialog(),
              ),
              IconButton(
                tooltip: '收起',
                icon: const Icon(Icons.chevron_right, size: 18),
                onPressed: () => setState(() => _showNotes = false),
              ),
            ],
          ),
        ),
        Expanded(
          child: notes.isEmpty
              ? Center(
                  child: Text(
                    '还没有子笔记\n学习完成后在这里写笔记',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.labelSmall,
                  ),
                )
              : ListView(
                  children: <Widget>[
                    for (final note in notes)
                      ListTile(
                        dense: true,
                        leading: const Icon(Icons.description_outlined, size: 18),
                        title: Text(
                          note.filename,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          '${noteSlug(note.filename)}'
                          '${(incoming[noteSlug(note.filename)] ?? 0) > 0 ? ' · 被引 ${incoming[noteSlug(note.filename)]} 次' : ''}',
                          style: theme.textTheme.labelSmall,
                        ),
                        onTap: () => _showNoteDialog(existing: note),
                      ),
                  ],
                ),
        ),
      ],
    );
  }

  /// 右栏：参考资料附件（三级架构第三级）。
  Widget _attachmentsPanel(BuildContext context) {
    final theme = Theme.of(context);
    final refs = <Attachment>[
      for (final attachment in _attachments)
        if (!isNoteAttachment(attachment)) attachment,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 4, 4),
          child: Row(
            children: <Widget>[
              Text('参考附件 ${refs.length}', style: theme.textTheme.titleSmall),
              const Spacer(),
              IconButton(
                tooltip: '插入附件',
                icon: const Icon(Icons.attach_file, size: 18),
                onPressed: _busy ? null : _insertAttachment,
              ),
              IconButton(
                tooltip: '收起',
                icon: const Icon(Icons.chevron_right, size: 18),
                onPressed: () => setState(() => _showAttachments = false),
              ),
            ],
          ),
        ),
        Expanded(
          child: refs.isEmpty
              ? Center(
                  child: Text(
                    '还没有参考附件',
                    style: theme.textTheme.labelSmall,
                  ),
                )
              : ListView(
                  children: <Widget>[
                    for (final attachment in refs)
                      ListTile(
                        dense: true,
                        leading: const Icon(Icons.insert_drive_file_outlined,
                            size: 18),
                        title: Text(
                          attachment.filename,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          '${(attachment.sizeBytes / 1024).toStringAsFixed(0)} KB',
                          style: theme.textTheme.labelSmall,
                        ),
                        onTap: () => _openAttachment(
                          attachment,
                          _resolveReference(attachment.relativeRef),
                        ),
                        trailing: IconButton(
                          tooltip: '移除',
                          icon: const Icon(Icons.delete_outline, size: 16),
                          onPressed: () =>
                              _confirmRemoveAttachment(attachment),
                        ),
                      ),
                  ],
                ),
        ),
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
                      tooltip: _showNotes ? '收起子笔记栏' : '展开子笔记栏',
                      onPressed: () => setState(() => _showNotes = !_showNotes),
                      icon: Icon(
                        _showNotes
                            ? Icons.view_sidebar_outlined
                            : Icons.view_sidebar,
                        size: 20,
                      ),
                    ),
                    IconButton(
                      tooltip: _showAttachments ? '收起附件栏' : '展开附件栏',
                      onPressed: () =>
                          setState(() => _showAttachments = !_showAttachments),
                      icon: Icon(
                        _showAttachments
                            ? Icons.folder_outlined
                            : Icons.folder_open,
                        size: 20,
                      ),
                    ),
                    IconButton(
                      tooltip: '符号与公式',
                      onPressed: () => showSymbolPalette(context, _bodyController),
                      icon: const Icon(Icons.functions),
                    ),
                    IconButton(
                      tooltip: '添加子 md 文件',
                      onPressed: _busy ? null : () => _showNoteDialog(),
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
        ],
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    switch (_mode) {
      case EditorMode.edit:
        return _buildEditor(context);
      case EditorMode.preview:
        return MarkdownView(
          data: _bodyController.text,
          resolveLocalPath: _resolveReference,
          emoji: _state.emojiMap,
          resolveName: _nameOfReference,
          onOpenLink: _onOpenReference,
          onModuleChanged: _onModuleChanged,
          onTaskToggle: _onTaskToggle,
          resolveNote: _resolveNoteText,
        );
      case EditorMode.split:
        return Row(
          children: <Widget>[
            Expanded(child: _buildEditor(context)),
            const VerticalDivider(width: 1),
            Expanded(
              child: MarkdownView(
                data: _bodyController.text,
                resolveLocalPath: _resolveReference,
                emoji: _state.emojiMap,
                resolveName: _nameOfReference,
                onOpenLink: _onOpenReference,
                onModuleChanged: _onModuleChanged,
                onTaskToggle: _onTaskToggle,
                resolveNote: _resolveNoteText,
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

  /// 附件条上的 ×：确认后移除索引行、正文引用与孤儿字节。
  Future<void> _confirmRemoveAttachment(Attachment attachment) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('移除附件'),
        content: Text(
          '移除「${attachment.filename}」？会同时删除正文里的引用；'
          '库内字节在没有其它日记引用时一并清理，不可恢复。',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('移除'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    await _state.flushNow();
    await _state.removeAttachment(widget.entry, attachment);
    if (!mounted) return;
    setState(() {
      _reloadAttachments();
      _bodyController.text =
          _state.entryRepo.findById(widget.entry.id)?.bodyMd ??
          _bodyController.text;
    });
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

  void _openAttachment(Attachment attachment, String? local) {
    if (attachment.filename.toLowerCase().endsWith('.md')) {
      _showNoteDialog(existing: attachment);
      return;
    }
    if (local != null) _state.openInSystem(local);
  }

  Future<void> _showNoteDialog({Attachment? existing}) async {
    final result = await Navigator.of(context).push<Map<String, String>>(
      MaterialPageRoute<Map<String, String>>(
        builder: (_) => ChildNotePage(
          initialName: existing?.filename ?? '子笔记.md',
          initialText: existing == null
              ? ''
              : (_state.attachmentText(existing) ?? ''),
        ),
      ),
    );
    if (result == null) return;
    await _state.saveMarkdownNote(
      widget.entry,
      filename: result['name'] ?? '子笔记.md',
      text: result['text'] ?? '',
      existing: existing,
    );
    if (!mounted) return;
    final updated = _state.entryRepo.findById(widget.entry.id);
    if (updated != null) {
      _bodyController.text = updated.bodyMd;
      _onBodyChanged(updated.bodyMd);
    }
    _reloadAttachments();
    _bodyScroll.addListener(() {
      if (_gutterScroll.hasClients && _bodyScroll.hasClients) {
        _gutterScroll.jumpTo(_bodyScroll.offset);
      }
    });
  }

  Widget _buildAttachmentStrip(BuildContext context) {
    final theme = Theme.of(context);
    return SizedBox(
      height: 56,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        itemCount: _attachments.length,
        separatorBuilder: (context, index) => const SizedBox(width: 8),
        itemBuilder: (context, index) {
          final attachment = _attachments[index];
          final local = _state.localPathOf(attachment);
          final missing = local == null;
          return InputChip(
            avatar: Icon(
              missing
                  ? Icons.link_off
                  : (attachment.filename.endsWith('.md')
                        ? Icons.description_outlined
                        : Icons.attachment),
              size: 16,
              color: missing
                  ? theme.colorScheme.error
                  : theme.colorScheme.primary,
            ),
            label: Text(
              '${attachment.filename}  ${formatBytes(attachment.sizeBytes)}',
              style: theme.textTheme.labelSmall,
            ),
            onPressed: () => _openAttachment(attachment, local),
            onDeleted: () => _confirmRemoveAttachment(attachment),
            tooltip: missing ? '附件文件缺失' : '用系统默认程序打开',
          );
        },
      ),
    );
  }

  Widget _buildFooter(BuildContext context, ColorScheme scheme) {
    final theme = Theme.of(context);
    final chars = countCharacters(_bodyController.text);
    var childChars = 0;
    for (final attachment in _attachments) {
      if (!attachment.filename.toLowerCase().endsWith('.md')) continue;
      childChars += countCharacters(_state.attachmentText(attachment) ?? '');
    }
    final totalChars = chars + childChars;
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
                  '当前 $chars 字。',
              child: Text(
                '${formatDayLabel(widget.entry.entryDate)} · $totalChars 字'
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
