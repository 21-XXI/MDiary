import 'package:flutter/material.dart';

/// 助手的「命令」目录：一条斜杠命令就是一张命令卡，统一给输入框、`/` 补全和
/// 「命令/技能」按钮使用。加命令只改这张表，不再靠用户背斜杠。
///
/// 命名约定（2026-12-17 对齐）：命令 = 这里的 slash 表；技能 = 外部 SKILL.md
/// 目录（可执行）；人设 = 蒸馏产物（记忆对话角色）。三者不再共用 skill 一词。
class AssistantCommand {
  const AssistantCommand({
    required this.command,
    required this.title,
    required this.description,
    required this.usage,
    required this.icon,
    this.example = '',
  });

  /// 实际发送的命令前缀，如 `/问`。
  final String command;
  final String title;
  final String description;

  /// 参数说明，如 `<问题>`。
  final String usage;
  final IconData icon;
  final String example;

  String get invocation => usage.isEmpty ? command : '$command $usage';
}

const List<AssistantCommand> assistantCommands = <AssistantCommand>[
  AssistantCommand(
    command: '/问',
    title: '查日记',
    description: '快速定位：只查当前库，列出命中的日记与片段，不写长答案；完整问答去 RAG。',
    usage: '<关键词>',
    icon: Icons.manage_search,
    example: '/问 上个月去杭州吃了什么',
  ),
  AssistantCommand(
    command: '/资料',
    title: '找资料',
    description: '联网搜索并抓正文，先预览再写入授权目录，可接着排学习计划。',
    usage: '<主题> [到 <目录>]',
    icon: Icons.travel_explore,
    example: '/资料 傅里叶变换 到 D:\\学习',
  ),
  AssistantCommand(
    command: '/切分',
    title: '分词导入',
    description: '把一个文件夹按日期切成日记；会新建库并切换（确认前会提示）。',
    usage: '[目录]',
    icon: Icons.call_split,
    example: '/切分 "D:\\日记素材"',
  ),
  AssistantCommand(
    command: '/计划',
    title: '学习计划',
    description: '把资料排成按日期的学习计划，写入当前库；天数与每天时长可调。',
    usage: '[目录] [N天] [H小时]',
    icon: Icons.school_outlined,
    example: '/计划 "D:\\教材" 7天 2小时',
  ),
  AssistantCommand(
    command: '/蒸馏',
    title: '蒸馏人设',
    description: '读取全部日记与灵魂档案，蒸成一份人设（skill）；保存后回设置里切换角色。',
    usage: '',
    icon: Icons.auto_fix_high,
    example: '/蒸馏',
  ),
];

/// 按输入前缀找命令（`/问`、`/资料 主题` 都能命中）。
AssistantCommand? commandForInput(String text) {
  final trimmed = text.trimLeft();
  for (final command in assistantCommands) {
    if (trimmed == command.command ||
        trimmed.startsWith('${command.command} ')) {
      return command;
    }
  }
  return null;
}

/// 目录搜索：名称、命令、说明、示例都可匹配。
List<AssistantCommand> searchCommands(String query) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return assistantCommands;
  return <AssistantCommand>[
    for (final command in assistantCommands)
      if (command.title.toLowerCase().contains(q) ||
          command.command.toLowerCase().contains(q) ||
          command.description.toLowerCase().contains(q) ||
          command.example.toLowerCase().contains(q))
        command,
  ];
}
