import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show AppExitResponse;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/app_info.dart';
import '../core/formatters.dart';
import '../core/platform_keys.dart';
import '../data/models.dart';
import '../state/app_scope.dart';
import '../state/app_state.dart';
import '../ui/month_calendar.dart';
import '../ui/responsive.dart';
import '../ui/widgets.dart';
import 'assistant/assistant_panel.dart';
import 'entry_editor_page.dart';
import 'level_tree.dart';
import 'rag_page.dart';
import 'settings_page.dart';
import 'update_dialog.dart';
import 'star_map/star_map_page.dart';
import 'trash_page.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> with WidgetsBindingObserver {
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  AppLifecycleListener? _lifecycleListener;
  AppState? _boundState;

  /// 紧凑单栏（<600dp）下是否处于编辑器页；false = 列表页。
  bool _compactEditorOpen = false;

  /// 移动端列表多选（长按进入）勾选的日记 id；空集 = 不在多选模式。
  final Set<String> _checkedEntryIds = <String>{};

  /// Agent 助手从右侧独立一栏展开（可折叠）；收起时右缘留一条细栏做入口。
  bool _showAssistant = false;

  /// 用户拖拽分隔条后的栏宽覆盖（null = 按窗口比例默认）；拖完写入 app_meta。
  double? _leftWidth;
  double? _assistantWidth;

  /// 当前在编辑区里就地打开的子笔记（null = 主笔记），随选中日记重置。
  String? _activeChildId;
  String? _activeChildEntryId;

  /// 启动后只自动查一次更新。
  bool _updateChecked = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // 关窗是「最后 800ms 输入」最容易丢的路径：Windows 直接关窗不会走 dispose，
    // onExitRequested 会在进程退出前给我们一次强制落库的机会。
    _lifecycleListener = AppLifecycleListener(
      onExitRequested: () async {
        final state = mounted ? AppScope.of(context) : null;
        await state?.flushNow(forceSnapshot: true);
        return AppExitResponse.exit;
      },
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final state = AppScope.of(context);
    if (identical(_boundState, state)) return;
    _boundState?.removeListener(_onStateChanged);
    _boundState = state;
    state.addListener(_onStateChanged);
    _leftWidth = state.metaRepo.getInt('pane_left_width')?.toDouble();
    _assistantWidth = state.metaRepo.getInt('pane_assistant_width')?.toDouble();
    if (!_updateChecked) {
      _updateChecked = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(maybeAutoCheckUpdate(context));
      });
    }
  }

  /// 没有页面上下文的操作（比如拖拽导入）通过一次性提示反馈给用户。
  void _onStateChanged() {
    final state = _boundState;
    if (state == null) return;
    final message = state.takeToast();
    if (message == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(message),
            duration: const Duration(seconds: 3),
          ),
        );
    });
  }

  @override
  void dispose() {
    _boundState?.removeListener(_onStateChanged);
    _lifecycleListener?.dispose();
    WidgetsBinding.instance.removeObserver(this);
    _searchController.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState lifecycle) {
    if (!mounted) return;
    // 窗口失焦/最小化/退出时强制落库，配合 800ms 防抖形成双保险。
    if (lifecycle == AppLifecycleState.inactive ||
        lifecycle == AppLifecycleState.paused ||
        lifecycle == AppLifecycleState.detached) {
      AppScope.of(context).flushNow(forceSnapshot: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    if (state.loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    // 换日记时把「就地打开的子笔记」收回主笔记（切走再切回来不记忆，避免误编辑）。
    final selectedId = state.selected?.id;
    if (selectedId != _activeChildEntryId) {
      _activeChildEntryId = selectedId;
      _activeChildId = null;
    }
    // 专注模式下切到别的日记就自动退出（状态改动延到本帧末，避免 build 中通知）。
    if (state.editorZen && state.zenAnchorEntryId != selectedId) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) state.setEditorZen(false);
      });
    }
    final layout = layoutWidthFor(MediaQuery.sizeOf(context).width);
    final compact = layout == LayoutWidth.compact;
    final medium = layout == LayoutWidth.medium;
    final compactEditorVisible =
        compact && _compactEditorOpen && state.selected != null;
    final selectingEntries = isMobilePlatform() && _checkedEntryIds.isNotEmpty;
    // 单栏编辑页/多选态拦截系统返回键（Android）：先退多选或回列表，不直接退出应用。
    return PopScope(
      canPop: !compactEditorVisible && !selectingEntries,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        if (selectingEntries) {
          setState(() => _checkedEntryIds.clear());
          return;
        }
        if (!compactEditorVisible) return;
        unawaited(state.flushNow());
        setState(() {
          _compactEditorOpen = false;
          _activeChildId = null;
        });
      },
      child: Scaffold(
        key: _scaffoldKey,
        // 单栏：日历/三级导航收左抽屉；两栏：收右侧抽屉（§11.2）。
        drawer: compact
            ? _buildSideDrawer(context, state, compact: true)
            : null,
        endDrawer: medium
            ? _buildSideDrawer(context, state, compact: false)
            : null,
        body: Focus(
          autofocus: true,
          onKeyEvent: _handleKeyEvent,
          child: Column(
            children: <Widget>[
              if (state.dataRootNotice != null)
                _DataRootNoticeBar(state: state),
              Expanded(child: _buildBody(context, state, layout)),
            ],
          ),
        ),
        bottomNavigationBar: _StatusBar(state: state),
      ),
    );
  }

  /// 按三档宽度切换主体布局：
  /// expanded 复用桌面三栏；medium 列表 + 编辑器两栏；compact 列表 ↔ 编辑器整页切换。
  Widget _buildBody(BuildContext context, AppState state, LayoutWidth layout) {
    if (layout == LayoutWidth.compact) {
      if (_compactEditorOpen && state.selected != null) {
        return KeyedSubtree(
          key: const Key('compact-editor-pane'),
          child: _buildContentPane(context, state, compact: true),
        );
      }
      return KeyedSubtree(
        key: const Key('compact-list-pane'),
        child: _buildListPane(context, state, compact: true),
      );
    }
    if (layout == LayoutWidth.medium) {
      return Row(
        children: <Widget>[
          SizedBox(
            key: const Key('medium-list-pane'),
            width: mediumListPaneWidth(MediaQuery.sizeOf(context).width),
            child: _buildListPane(context, state, compact: false),
          ),
          const VerticalDivider(width: 1),
          Expanded(child: _buildContentPane(context, state)),
        ],
      );
    }
    return Row(
      children: <Widget>[
        // 专注模式下把左栏收成 0 宽，而不是从 children 里删掉：
        // 同层增删会让 Row 后面的子树重建，编辑器的滚动控制器会
        // 短暂挂到两个 Scrollable 上（debug 下直接断言失败）。
        SizedBox(
          key: const Key('left-pane'),
          width: state.editorZen ? 0 : _leftPaneWidth(context),
          child: state.editorZen ? null : _buildLeftPane(context, state),
        ),
        if (state.editorZen)
          const VerticalDivider(width: 0)
        else
          _PaneGrip(
            onDrag: (dx) => setState(() {
              _leftWidth = (_leftWidth ?? _leftPaneWidth(context)) + dx;
            }),
            onEnd: () => _savePaneWidth('pane_left_width', _leftWidth),
          ),
        Expanded(child: _buildContentPane(context, state)),
        // Agent 是右侧独立一栏（可折叠）；收起时右缘细栏保留入口。
        // 移动端隐藏 RAG / agent（§11.3），右栏整块不出现。
        if (!isMobilePlatform()) ...<Widget>[
          if (_showAssistant) ...<Widget>[
            if (state.editorZen)
              const VerticalDivider(width: 0)
            else
              _PaneGrip(
                onDrag: (dx) => setState(() {
                  _assistantWidth =
                      (_assistantWidth ?? _assistantPaneWidth(context)) - dx;
                }),
                onEnd: () =>
                    _savePaneWidth('pane_assistant_width', _assistantWidth),
              ),
            SizedBox(
              key: const Key('assistant-pane'),
              width: state.editorZen ? 0 : _assistantPaneWidth(context),
              child: state.editorZen
                  ? null
                  : AssistantPanel(
                      onClose: () => setState(() => _showAssistant = false),
                    ),
            ),
          ] else ...<Widget>[
            VerticalDivider(width: state.editorZen ? 0 : 1),
            SizedBox(
              width: state.editorZen ? 0 : 36,
              child: state.editorZen
                  ? null
                  : _AgentRail(
                      onOpen: () => setState(() => _showAssistant = true),
                    ),
            ),
          ],
        ],
      ],
    );
  }

  /// 左栏宽度：默认窗口 24%；拖拽分隔条可自由调整，编辑区至少留 320。
  double _leftPaneWidth(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final desired = _leftWidth ?? (width * 0.24).clamp(230.0, 340.0);
    final rightDesired = _showAssistant
        ? (_assistantWidth ?? (width * 0.24).clamp(260.0, 380.0))
        : 36.0;
    final maxLeft = math.max(180.0, width - 320 - rightDesired);
    return desired.clamp(180.0, maxLeft);
  }

  /// Agent 栏宽度：默认窗口 24%；拖拽分隔条可自由调整。
  double _assistantPaneWidth(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final desired = _assistantWidth ?? (width * 0.24).clamp(260.0, 380.0);
    final maxRight = math.max(240.0, width - 320 - _leftPaneWidth(context));
    return desired.clamp(240.0, maxRight);
  }

  void _savePaneWidth(String key, double? value) {
    if (value == null) return;
    _boundState?.metaRepo.set(key, value.round().toString());
  }

  /// 全局快捷键。用 Focus.onKeyEvent 显式处理，而不是 CallbackShortcuts：
  /// 后者在无头测试与部分桌面场景下收不到组合键（Ctrl+N 不触发）。
  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final keyboard = HardwareKeyboard.instance;
    final key = event.logicalKey;
    if (isPrimaryModifierPressed(keyboard)) {
      if (key == LogicalKeyboardKey.keyN) {
        _newEntry(AppScope.of(context));
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.keyS) {
        AppScope.of(context).flushNow();
        return KeyEventResult.handled;
      }
      // Ctrl+Shift+F：专注模式（Ctrl+F 仍是搜索）。
      if (key == LogicalKeyboardKey.keyF && keyboard.isShiftPressed) {
        final state = AppScope.of(context);
        state.setEditorZen(!state.editorZen);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.keyF) {
        _searchFocus.requestFocus();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.escape) {
      final state = AppScope.of(context);
      if (state.editorZen) {
        state.setEditorZen(false);
        return KeyEventResult.handled;
      }
      _searchFocus.unfocus();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  // ───────────────────────────── 左栏 ─────────────────────────────

  /// 单栏/两栏下的「列表」页：头部（搜索/筛选）+ 全部日记列表（按日期分组）。
  Widget _buildListPane(
    BuildContext context,
    AppState state, {
    required bool compact,
  }) {
    return Column(
      children: <Widget>[
        _buildHeader(context, state, compact: compact, showNavButton: true),
        const Divider(height: 1),
        Expanded(child: _buildEntryList(context, state, compact: compact)),
      ],
    );
  }

  void _openSideDrawer({required bool compact}) {
    final scaffold = _scaffoldKey.currentState;
    if (scaffold == null) return;
    if (compact) {
      scaffold.openDrawer();
    } else {
      scaffold.openEndDrawer();
    }
  }

  /// 侧抽屉：月历 + 三级导航。单栏/两栏共用；点日期或层级后按需收起并进入编辑。
  Widget _buildSideDrawer(
    BuildContext context,
    AppState state, {
    required bool compact,
  }) {
    return Drawer(
      width: 320,
      child: SafeArea(
        child: Column(
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 4, 6),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      '日历与三级导航',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Flexible(
              child: SingleChildScrollView(
                child: MonthCalendar(
                  month: state.calendarMonth,
                  selectedDate: state.selectedDate,
                  markedDates: state.markedDates,
                  today: DateTime.now(),
                  onSelect: (day) async {
                    final navigator = Navigator.of(context);
                    await state.selectDay(day);
                    if (!mounted) return;
                    navigator.pop();
                    if (compact) {
                      setState(() => _compactEditorOpen = true);
                    }
                  },
                  onMonthChanged: state.showMonth,
                ),
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: LevelTree(
                state: state,
                activeChildId: _activeChildId,
                onSelect: (id) {
                  setState(() => _activeChildId = id);
                  if (compact) {
                    Navigator.of(context).pop();
                    setState(() => _compactEditorOpen = true);
                  }
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 左栏：月历 + 三级导航常驻；搜索/筛选时临时切成结果列表，清空后回到导航。
  Widget _buildLeftPane(BuildContext context, AppState state) {
    final searching =
        state.query.trim().isNotEmpty ||
        state.tagFilter != null ||
        state.hasExtraFilter;
    return Column(
      children: <Widget>[
        _buildHeader(context, state),
        const Divider(height: 1),
        MonthCalendar(
          month: state.calendarMonth,
          selectedDate: state.selectedDate,
          markedDates: state.markedDates,
          today: DateTime.now(),
          onSelect: (day) => state.selectDay(day),
          onMonthChanged: state.showMonth,
        ),
        const Divider(height: 1),
        Expanded(
          child: searching
              ? _buildEntryList(context, state)
              : _buildNavTree(context, state),
        ),
      ],
    );
  }

  /// 三级导航是左栏主体（不再是覆盖层）；空库时给新建入口。
  Widget _buildNavTree(BuildContext context, AppState state) {
    if (state.allEntries.isEmpty) {
      return EmptyState(
        icon: Icons.menu_book_outlined,
        title: '还没有日记',
        description: '按 ${primaryShortcutLabel('N')} 开始写第一篇',
        action: FilledButton.icon(
          onPressed: () => _newEntry(state),
          icon: const Icon(Icons.add, size: 18),
          label: const Text('新建日记'),
        ),
      );
    }
    return LevelTree(
      state: state,
      activeChildId: _activeChildId,
      onSelect: (id) => setState(() => _activeChildId = id),
    );
  }

  Widget _buildHeader(
    BuildContext context,
    AppState state, {
    bool compact = false,
    bool showNavButton = false,
  }) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 10, 10),
      child: Column(
        children: <Widget>[
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 6,
            runSpacing: 6,
            children: <Widget>[
              if (showNavButton)
                _HeaderIconButton(
                  tooltip: '日历与三级导航',
                  onPressed: () => _openSideDrawer(compact: compact),
                  icon: const Icon(Icons.calendar_month_outlined),
                ),
              _HeaderIconButton(
                tooltip: '星图',
                onPressed: _openStarMap,
                icon: const Icon(Icons.hub_outlined),
              ),
              if (!isMobilePlatform())
                _HeaderIconButton(
                  tooltip: 'RAG（问答 / 日报 / 档案）',
                  onPressed: _openRag,
                  icon: const Icon(Icons.auto_awesome_outlined),
                ),
              _HeaderIconButton(
                tooltip: '设置',
                onPressed: () => _openPage(const SettingsPage()),
                icon: const Icon(Icons.settings_outlined),
              ),
              PopupMenuButton<String>(
                tooltip: '更多',
                icon: const Icon(Icons.more_vert),
                onSelected: (value) {
                  switch (value) {
                    case 'trash':
                      _openPage(const TrashPage());
                  }
                },
                itemBuilder: (menuContext) => <PopupMenuEntry<String>>[
                  PopupMenuItem<String>(
                    value: 'trash',
                    child: ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.delete_outline, size: 18),
                      title: Text(
                        state.trashCount > 0
                            ? '回收站（${state.trashCount}）'
                            : '回收站',
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _searchController,
            focusNode: _searchFocus,
            onChanged: state.setQuery,
            onSubmitted: state.rememberQuery,
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              isDense: true,
              hintText: compact
                  ? '搜索标题、正文或标签'
                  : '搜索标题、正文或标签（${primaryShortcutLabel('F')}）',
              hintStyle: theme.textTheme.bodySmall,
              prefixIcon: const Icon(Icons.search, size: 18),
              prefixIconConstraints: const BoxConstraints(minWidth: 36),
              suffixIcon: state.query.isEmpty
                  ? null
                  : IconButton(
                      tooltip: '清空',
                      iconSize: 16,
                      onPressed: () {
                        _searchController.clear();
                        state.setQuery('');
                      },
                      icon: const Icon(Icons.close),
                    ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(8),
                borderSide: BorderSide.none,
              ),
              filled: true,
              fillColor: theme.colorScheme.surfaceContainerHighest.withValues(
                alpha: 0.55,
              ),
              contentPadding: const EdgeInsets.symmetric(
                vertical: 10,
                horizontal: 8,
              ),
            ),
          ),
          if (state.allTags.isNotEmpty || state.recentQueries.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: _buildFilterBar(context, state),
            ),
        ],
      ),
    );
  }

  /// 搜索框下面的筛选条：时间范围 + 属性 + 标签 + 最近搜索。
  Widget _buildFilterBar(BuildContext context, AppState state) {
    final theme = Theme.of(context);
    final tags = state.allTags;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final from = state.filterFrom;
    final to = state.filterTo;
    bool isRange(DateTime start, DateTime end) =>
        from != null &&
        to != null &&
        from.year == start.year &&
        from.month == start.month &&
        from.day == start.day &&
        to.year == end.year &&
        to.month == end.month &&
        to.day == end.day;
    final weekStart = today.subtract(const Duration(days: 6));
    final monthStart = today.subtract(const Duration(days: 29));
    final yearStart = DateTime(today.year);
    final isWeek = isRange(weekStart, today);
    final isMonth = isRange(monthStart, today);
    final isYear = isRange(yearStart, today);
    final hasDate = from != null || to != null;
    final customDate = hasDate && !isWeek && !isMonth && !isYear;

    Future<void> pickRange() async {
      final picked = await showDateRangePicker(
        context: context,
        firstDate: DateTime(2000),
        lastDate: DateTime(today.year + 2, 12, 31),
        initialDateRange: from != null && to != null
            ? DateTimeRange(start: from, end: to)
            : null,
      );
      if (picked == null) return;
      state.setDateFilter(picked.start, picked.end);
    }

    return SizedBox(
      height: 28,
      child: Row(
        children: <Widget>[
          Expanded(
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: <Widget>[
                _FilterChip(
                  label: '全部',
                  selected: state.tagFilter == null && !state.hasExtraFilter,
                  onTap: () {
                    if (state.tagFilter != null) state.setTagFilter(null);
                    state.clearFilters();
                  },
                ),
                _FilterChip(
                  label: '近7天',
                  selected: isWeek,
                  onTap: () => isWeek
                      ? state.setDateFilter(null, null)
                      : state.setDateFilter(weekStart, today),
                ),
                _FilterChip(
                  label: '近30天',
                  selected: isMonth,
                  onTap: () => isMonth
                      ? state.setDateFilter(null, null)
                      : state.setDateFilter(monthStart, today),
                ),
                _FilterChip(
                  label: '今年',
                  selected: isYear,
                  onTap: () => isYear
                      ? state.setDateFilter(null, null)
                      : state.setDateFilter(yearStart, today),
                ),
                _FilterChip(
                  label: customDate && from != null && to != null
                      ? '${from.month}/${from.day}–${to.month}/${to.day}'
                      : '日期…',
                  selected: customDate,
                  onTap: () {
                    if (customDate) {
                      state.setDateFilter(null, null);
                    } else {
                      pickRange();
                    }
                  },
                ),
                _FilterChip(
                  label: '置顶',
                  selected: state.onlyPinned,
                  onTap: () =>
                      state.setAttributeFilters(pinned: !state.onlyPinned),
                ),
                _FilterChip(
                  label: '有附件',
                  selected: state.onlyWithAttachments,
                  onTap: () => state.setAttributeFilters(
                    withAttachments: !state.onlyWithAttachments,
                  ),
                ),
                _FilterChip(
                  label: '有子笔记',
                  selected: state.onlyWithNotes,
                  onTap: () => state.setAttributeFilters(
                    withNotes: !state.onlyWithNotes,
                  ),
                ),
                for (final tag in tags)
                  _FilterChip(
                    label: tag,
                    selected: state.tagFilter == tag,
                    onTap: () =>
                        state.setTagFilter(state.tagFilter == tag ? null : tag),
                  ),
              ],
            ),
          ),
          if (state.recentQueries.isNotEmpty)
            PopupMenuButton<String>(
              tooltip: '最近搜索',
              iconSize: 18,
              padding: EdgeInsets.zero,
              onSelected: (value) {
                if (value == '__clear__') {
                  state.clearQueryHistory();
                  return;
                }
                _searchController.text = value;
                state.setQuery(value);
              },
              itemBuilder: (menuContext) => <PopupMenuEntry<String>>[
                for (final query in state.recentQueries)
                  PopupMenuItem<String>(value: query, child: Text(query)),
                const PopupMenuDivider(),
                const PopupMenuItem<String>(
                  value: '__clear__',
                  child: Text('清空搜索历史'),
                ),
              ],
              icon: Icon(
                Icons.history,
                size: 18,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildEntryList(
    BuildContext context,
    AppState state, {
    bool compact = false,
  }) {
    final entries = state.entries;
    if (entries.isEmpty) {
      final filtered =
          state.query.isEmpty &&
          (state.tagFilter != null || state.hasExtraFilter);
      if (filtered) {
        return EmptyState(
          icon: Icons.filter_alt_off_outlined,
          title: '没有符合筛选的日记',
          description: '放宽或清空筛选条件试试',
          action: OutlinedButton.icon(
            onPressed: state.clearFilters,
            icon: const Icon(Icons.clear_all, size: 18),
            label: const Text('清空筛选'),
          ),
        );
      }
      return EmptyState(
        icon: state.query.isEmpty ? Icons.menu_book_outlined : Icons.search_off,
        title: state.query.isEmpty ? '还没有日记' : '没有匹配的日记',
        description: state.query.isEmpty
            ? '按 ${primaryShortcutLabel('N')} 开始写第一篇'
            : '换个关键词试试',
        action: state.query.isEmpty
            ? FilledButton.icon(
                onPressed: () => _newEntry(state),
                icon: const Icon(Icons.add, size: 18),
                label: const Text('新建日记'),
              )
            : null,
      );
    }
    // 按日期分组：插入 "日期 -> 条目" 的扁平序列，交给 ListView.builder 惰性构建。
    final items = <_ListItem>[];
    String? lastDate;
    for (final entry in entries) {
      final date = formatDate(entry.entryDate);
      if (date != lastDate) {
        items.add(_ListItem.header(date));
        lastDate = date;
      }
      items.add(_ListItem.entry(entry));
    }
    final gestureMode = isMobilePlatform();
    final selecting = gestureMode && _checkedEntryIds.isNotEmpty;
    final list = ListView.builder(
      padding: const EdgeInsets.only(bottom: 12),
      itemCount: items.length,
      itemBuilder: (context, index) {
        final item = items[index];
        if (item.dateHeader != null) {
          return SectionLabel(item.dateHeader!);
        }
        final entry = item.entry!;
        // 搜索命中来自子笔记时：摘要改取子笔记正文，并在结果里标出是哪篇。
        final noteHit = state.query.trim().isEmpty
            ? null
            : state.searchNoteHit(entry, state.query);
        final checked = _checkedEntryIds.contains(entry.id);
        final tile = EntryListTile(
          entry: entry,
          selected: state.selected?.id == entry.id,
          selecting: selecting,
          checked: checked,
          attachmentCount: state.attachmentCountOf(entry.id),
          tags: state.tagsOf(entry.id),
          query: state.query,
          previewNoteName: noteHit?.filename,
          previewNoteText: noteHit == null
              ? null
              : state.attachmentText(noteHit),
          onLongPress: gestureMode
              ? () {
                  HapticFeedback.selectionClick();
                  if (selecting) {
                    _toggleChecked(entry.id);
                  } else {
                    _enterSelection(entry.id);
                  }
                }
              : null,
          onTap: () {
            if (selecting) {
              _toggleChecked(entry.id);
              return;
            }
            if (noteHit == null) {
              state.select(entry);
              if (compact) setState(() => _compactEditorOpen = true);
              return;
            }
            // 命中来自子笔记：切到当天主笔记，并就地打开命中的那篇子笔记。
            unawaited(() async {
              await state.select(entry);
              if (!mounted) return;
              setState(() {
                _activeChildEntryId = entry.id;
                _activeChildId = noteHit.id;
                if (compact) _compactEditorOpen = true;
              });
            }());
          },
          onMenu: (position) => _showEntryMenu(context, state, entry, position),
        );
        if (!gestureMode || selecting) return tile;
        final scheme = Theme.of(context).colorScheme;
        return Dismissible(
          key: ValueKey<String>('entry-swipe-${entry.id}'),
          direction: DismissDirection.horizontal,
          background: _SwipeActionBackground(
            alignment: Alignment.centerLeft,
            color: scheme.primaryContainer,
            icon: entry.pinned ? Icons.push_pin_outlined : Icons.push_pin,
            label: entry.pinned ? '取消置顶' : '置顶',
          ),
          secondaryBackground: _SwipeActionBackground(
            alignment: Alignment.centerRight,
            color: scheme.errorContainer,
            icon: Icons.delete_outline,
            label: '移到回收站',
          ),
          // 动作在 confirmDismiss 里做完后返回 false：让列表按新状态重建，
          // 不依赖 Dismissible 自己的删除动画（避免「dismissed widget still in tree」）。
          confirmDismiss: (direction) async {
            if (direction == DismissDirection.startToEnd) {
              await state.togglePin(entry);
              state.notifyUser(entry.pinned ? '已取消置顶' : '已置顶');
            } else {
              await state.deleteEntry(entry);
              if (mounted) _checkedEntryIds.remove(entry.id);
              state.notifyUser('已移到回收站：${_entryTitle(entry)}');
            }
            return false;
          },
          child: tile,
        );
      },
    );
    if (!selecting) return list;
    return Column(
      children: <Widget>[
        _buildSelectionBar(context, state),
        const Divider(height: 1),
        Expanded(child: list),
      ],
    );
  }

  String _entryTitle(Entry entry) {
    final title = entry.title.trim();
    if (title.isNotEmpty) return title;
    final firstLine = entry.bodyMd
        .split('\n')
        .map((line) => line.trim())
        .firstWhere((line) => line.isNotEmpty, orElse: () => '');
    return firstLine.isEmpty ? '无标题' : firstLine;
  }

  void _enterSelection(String entryId) {
    setState(() => _checkedEntryIds.add(entryId));
  }

  void _toggleChecked(String entryId) {
    setState(() {
      if (!_checkedEntryIds.remove(entryId)) _checkedEntryIds.add(entryId);
    });
  }

  void _clearSelection() {
    if (_checkedEntryIds.isEmpty) return;
    setState(_checkedEntryIds.clear);
  }

  Widget _buildSelectionBar(BuildContext context, AppState state) {
    final theme = Theme.of(context);
    final ids = state.entries.map((entry) => entry.id).toSet();
    final allSelected = ids.isNotEmpty && ids.every(_checkedEntryIds.contains);
    return Material(
      key: const Key('entry-selection-bar'),
      color: theme.colorScheme.secondaryContainer,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
        child: Row(
          children: <Widget>[
            IconButton(
              tooltip: '退出多选',
              onPressed: _clearSelection,
              icon: const Icon(Icons.close),
            ),
            Expanded(
              child: Text(
                '已选 ${_checkedEntryIds.length} 项',
                style: theme.textTheme.labelLarge,
              ),
            ),
            IconButton(
              key: const Key('batch-select-all'),
              tooltip: allSelected ? '取消全选' : '全选',
              onPressed: () {
                setState(() {
                  if (allSelected) {
                    _checkedEntryIds.clear();
                  } else {
                    _checkedEntryIds
                      ..clear()
                      ..addAll(ids);
                  }
                });
              },
              icon: Icon(allSelected ? Icons.deselect : Icons.select_all),
            ),
            IconButton(
              key: const Key('batch-tag'),
              tooltip: '批量打标签',
              onPressed: () => _batchAddTags(state),
              icon: const Icon(Icons.sell_outlined),
            ),
            IconButton(
              key: const Key('batch-export'),
              tooltip: '批量导出',
              onPressed: () => _batchExport(state),
              icon: const Icon(Icons.file_download_outlined),
            ),
          ],
        ),
      ),
    );
  }

  List<Entry> _checkedEntries(AppState state) => state.entries
      .where((entry) => _checkedEntryIds.contains(entry.id))
      .toList();

  Future<void> _batchAddTags(AppState state) async {
    var text = '';
    final raw = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('批量添加标签'),
        content: TextFormField(
          key: const Key('batch-tag-input'),
          autofocus: true,
          onChanged: (value) => text = value,
          onFieldSubmitted: (value) => Navigator.of(dialogContext).pop(value),
          decoration: const InputDecoration(
            hintText: '空格或逗号分隔，例如：旅行 杭州',
            border: OutlineInputBorder(),
            isDense: true,
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const Key('batch-tag-confirm'),
            onPressed: () => Navigator.of(dialogContext).pop(text),
            child: const Text('添加'),
          ),
        ],
      ),
    );
    if (raw == null || !mounted) return;
    final tags = _parseBatchTags(raw);
    if (tags.isEmpty) return;
    final selected = _checkedEntries(state);
    for (final entry in selected) {
      final existing = state.tagsOf(entry.id);
      final merged = <String>[
        ...existing,
        ...tags.where((tag) => !existing.contains(tag)),
      ];
      if (merged.length != existing.length) {
        await state.setTags(entry, merged);
      }
    }
    if (!mounted) return;
    setState(_checkedEntryIds.clear);
    state.notifyUser('已为 ${selected.length} 篇添加标签：${tags.join('、')}');
  }

  List<String> _parseBatchTags(String raw) => raw
      .split(RegExp(r'[,，、\s]+'))
      .map((tag) => tag.trim().replaceAll(RegExp(r'^#+'), '').trim())
      .where((tag) => tag.isNotEmpty)
      .toSet()
      .toList(growable: false);

  Future<void> _batchExport(AppState state) async {
    final selected = _checkedEntries(state);
    if (selected.isEmpty) return;
    if (isMobilePlatform()) {
      // Android 目录树是 SAF content://，先在沙盒暂存导出，再经原生通道写入用户选的目录。
      try {
        final count = await state.exportEntriesToSaf(selected);
        if (!mounted) return;
        if (count == 0) return;
        setState(_checkedEntryIds.clear);
        state.notifyUser('已导出 $count 篇到所选目录');
      } on Object catch (error) {
        if (!mounted) return;
        state.notifyUser('批量导出失败：$error');
      }
      return;
    }
    final dir = await state.pickDirectory(title: '选择批量导出目录');
    if (dir == null || !mounted) return;
    try {
      final count = await state.exportEntriesToDirectory(selected, dir);
      if (!mounted) return;
      setState(_checkedEntryIds.clear);
      state.notifyUser('已导出 $count 篇到 $dir');
    } on Object catch (error) {
      if (!mounted) return;
      state.notifyUser('批量导出失败：$error');
    }
  }

  Future<void> _showEntryMenu(
    BuildContext context,
    AppState state,
    Entry entry,
    Offset position,
  ) async {
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    final selected = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(
        position.dx,
        position.dy,
        overlay.size.width - position.dx,
        overlay.size.height - position.dy,
      ),
      items: <PopupMenuEntry<String>>[
        PopupMenuItem<String>(
          value: 'pin',
          child: Text(entry.pinned ? '取消置顶' : '置顶'),
        ),
        const PopupMenuItem<String>(value: 'export', child: Text('导出为 .md')),
        const PopupMenuDivider(),
        const PopupMenuItem<String>(value: 'delete', child: Text('移到回收站')),
      ],
    );
    if (selected == null || !context.mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    if (selected == 'pin') {
      await state.togglePin(entry);
    } else if (selected == 'export') {
      final path = await state.exportCurrent(entry);
      if (path != null) {
        messenger.showSnackBar(SnackBar(content: Text('已导出到 $path')));
      }
    } else if (selected == 'delete') {
      await state.deleteEntry(entry);
    }
  }

  // ───────────────────────────── 右栏 ─────────────────────────────

  Widget _buildContentPane(
    BuildContext context,
    AppState state, {
    bool compact = false,
  }) {
    final selected = state.selected;
    if (selected == null) {
      return const EmptyState(
        icon: Icons.edit_note,
        title: '选择一篇日记，或新建',
        description: '内容输入后自动保存为 Markdown，可随时导出 .md 文件',
      );
    }
    return EntryEditorPage(
      key: ValueKey<String>(selected.id),
      state: state,
      entry: selected,
      activeChildId: _activeChildId,
      onBack: compact
          ? () {
              unawaited(state.flushNow());
              setState(() {
                _compactEditorOpen = false;
                _activeChildId = null;
              });
            }
          : null,
      onSelectLevel: (id) {
        if (!mounted) return;
        // 切层前把主笔记没落库的正文冲掉，否则子笔记保存时重写的链接会被旧草稿盖回。
        if (id != null) unawaited(state.flushNow());
        setState(() => _activeChildId = id);
      },
      onOpenEntry: (entryId, {String? childId}) {
        // 跨日记 wiki / 反链跳转：先切日记，再指定要就地打开的第 2 级。
        if (!mounted) return;
        final target = state.allEntries
            .where((candidate) => candidate.id == entryId)
            .toList();
        if (target.isEmpty) return;
        unawaited(() async {
          await state.select(target.first);
          if (!mounted) return;
          setState(() => _activeChildId = childId);
        }());
      },
    );
  }

  void _openPage(Widget page) {
    Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (context) => page));
  }

  /// RAG 界面里点日记命中 -> 带着那篇回来并选中。
  Future<void> _openRag() async {
    final entry = await Navigator.of(context).push<Entry>(
      MaterialPageRoute<Entry>(builder: (context) => const RagPage()),
    );
    if (!mounted || entry == null) return;
    await AppScope.of(context).select(entry);
    if (!mounted) return;
    if (layoutWidthFor(MediaQuery.sizeOf(context).width) ==
        LayoutWidth.compact) {
      setState(() {
        _activeChildId = null;
        _compactEditorOpen = true;
      });
    }
  }

  /// 星图里点日记星 -> 带着那篇回来并选中，直接进入编辑。
  /// 新建日记 = 保证今天有主笔记并打开它。
  ///
  /// 主笔记是当天导览（可以全空、永不自动删），写作落在子笔记上：
  /// 这里不再"当天已有就跳走不给新建"，但也保证一天只有这一个主笔记。
  Future<void> _newEntry(AppState state) async {
    final entry = await state.ensureDailyEntry();
    if (!mounted) return;
    await state.select(entry);
    if (!mounted) return;
    if (layoutWidthFor(MediaQuery.sizeOf(context).width) ==
        LayoutWidth.compact) {
      setState(() => _compactEditorOpen = true);
    }
  }

  Future<void> _openStarMap() async {
    final entry = await Navigator.of(context).push<Entry>(
      MaterialPageRoute<Entry>(builder: (context) => const StarMapPage()),
    );
    if (!mounted || entry == null) return;
    await AppScope.of(context).select(entry);
    if (!mounted) return;
    if (layoutWidthFor(MediaQuery.sizeOf(context).width) ==
        LayoutWidth.compact) {
      setState(() {
        _activeChildId = null;
        _compactEditorOpen = true;
      });
    }
  }
}

class _ListItem {
  _ListItem.header(this.dateHeader) : entry = null;

  _ListItem.entry(this.entry) : dateHeader = null;

  final String? dateHeader;
  final Entry? entry;
}

/// 移动端列表左右滑手势的背景条。
class _SwipeActionBackground extends StatelessWidget {
  const _SwipeActionBackground({
    required this.alignment,
    required this.color,
    required this.icon,
    required this.label,
  });

  final Alignment alignment;
  final Color color;
  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      color: color,
      alignment: alignment,
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(icon, color: scheme.onSecondaryContainer, size: 20),
          const SizedBox(width: 8),
          Text(
            label,
            style: TextStyle(
              color: scheme.onSecondaryContainer,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

/// 左栏头部的小图标按钮：240 宽的窄栏里「新建 + 星图 + 回收站 + 设置」必须挤得下，
/// 默认 IconButton 的 40~48 点击区会把这一行撑溢出，这里固定 32x32。
class _HeaderIconButton extends StatelessWidget {
  const _HeaderIconButton({
    required this.tooltip,
    required this.onPressed,
    required this.icon,
  });

  final String tooltip;
  final VoidCallback onPressed;
  final Widget icon;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      icon: icon,
      iconSize: 20,
      style: IconButton.styleFrom(
        minimumSize: const Size(32, 32),
        maximumSize: const Size(32, 32),
        padding: EdgeInsets.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
    );
  }
}

/// 数据没能放在默认目录时的常驻提示：不能让用户以为日记丢了。
class _DataRootNoticeBar extends StatelessWidget {
  const _DataRootNoticeBar({required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Material(
      color: scheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
        child: Row(
          children: <Widget>[
            Icon(
              Icons.warning_amber_rounded,
              size: 18,
              color: scheme.onErrorContainer,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '默认数据目录不可写，本次数据存放在：${state.dataRootPath}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onErrorContainer,
                ),
              ),
            ),
            if (!isMobilePlatform())
              TextButton(
                onPressed: () => state.openInSystem(state.dataRootPath),
                child: const Text('打开目录'),
              ),
          ],
        ),
      ),
    );
  }
}

/// 右缘细条：助手收起时的 Agent 入口；展开后隐藏，用面板头部按钮收起。
class _AgentRail extends StatelessWidget {
  const _AgentRail({required this.onOpen});

  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ColoredBox(
      color: scheme.surfaceContainerLow,
      child: Column(
        children: <Widget>[
          const SizedBox(height: 8),
          IconButton(
            tooltip: '展开 Agent 栏',
            onPressed: onOpen,
            icon: Icon(
              Icons.smart_toy_outlined,
              size: 20,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

/// 栏间可拖拽分隔条：横向拖动调整相邻栏宽，松手持久化。
class _PaneGrip extends StatelessWidget {
  const _PaneGrip({required this.onDrag, required this.onEnd});

  final ValueChanged<double> onDrag;
  final VoidCallback onEnd;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 7,
      child: MouseRegion(
        cursor: SystemMouseCursors.resizeLeftRight,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onHorizontalDragUpdate: (details) => onDrag(details.delta.dx),
          onHorizontalDragEnd: (_) => onEnd(),
          child: const Center(child: VerticalDivider(width: 1)),
        ),
      ),
    );
  }
}

class _StatusBar extends StatelessWidget {
  const _StatusBar({required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      height: 30,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.35),
        border: Border(
          top: BorderSide(color: scheme.outlineVariant, width: 0.6),
        ),
      ),
      child: Row(
        children: <Widget>[
          Text(
            '${state.entries.length} 篇',
            style: theme.textTheme.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
          if (state.query.isNotEmpty) ...<Widget>[
            const SizedBox(width: 10),
            Text(
              '搜索：${state.query}',
              style: theme.textTheme.labelSmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
          const Spacer(),
          SaveIndicator(
            status: state.status,
            error: state.lastError,
            onRetry: () => state.flushNow(),
          ),
          const SizedBox(width: 14),
          Text(
            appVersionLabel,
            style: theme.textTheme.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

/// 搜索框下面的一枚小筛选标签。
class _FilterChip extends StatelessWidget {
  const _FilterChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(
            color: selected
                ? theme.colorScheme.primaryContainer
                : theme.colorScheme.surfaceContainerHighest.withValues(
                    alpha: 0.6,
                  ),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Text(
            label,
            style: theme.textTheme.labelSmall?.copyWith(
              color: selected
                  ? theme.colorScheme.onPrimaryContainer
                  : theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );
  }
}
