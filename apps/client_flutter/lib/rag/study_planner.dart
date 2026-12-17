import 'diary_segmenter.dart';
import 'material_reader.dart';
import 'skill_prompts.g.dart';

/// 学习计划参数。
class StudyPlanParams {
  const StudyPlanParams({
    required this.startDate,
    this.days = 0,
    this.hoursPerDay = 2,
    this.focus = '',
  });

  final DateTime startDate;
  final int days;
  final double hoursPerDay;
  final String focus;
}

/// 把学习资料排成按日期的学习计划（任务体），复用分词导入的 days 解析与警告。
class StudyPlanner {
  StudyPlanner({
    required this.complete,
    this.maxChars = 80000,
    this.maxCharsPerFile = 25000,
  });

  final Future<String> Function(String prompt) complete;

  /// 送进模型的材料预算（字符）。一份教材 PDF 动辄十万字，全塞进去会直接顶爆
  /// 云端上下文（实测 27 万字 ≈ 8.8 万 tokens）。默认按 8 万字（约 2.7 万 tokens）截断。
  final int maxChars;

  /// 单份文件预算：防止一份大 PDF 吃掉全部材料额度。
  final int maxCharsPerFile;

  Future<SegmentPlan> plan({
    String? directory,
    String? text,
    required StudyPlanParams params,
  }) async {
    if (params.days < 0 || params.days > 60) {
      throw const SegmenterException('days 必须在 0（自动）–60');
    }
    if (params.hoursPerDay < 0.5 || params.hoursPerDay > 8) {
      throw const SegmenterException('hours_per_day 必须在 0.5–8');
    }
    String material;
    var names = const <String>{};
    final warnings = <String>[];
    if (text != null && text.trim().isNotEmpty) {
      material = text;
    } else if (directory != null) {
      final read = await readMaterials(
        directory,
        maxChars: maxChars,
        maxCharsPerFile: maxCharsPerFile,
      );
      material = read.text;
      names = read.names;
      warnings.addAll(read.warnings);
    } else {
      throw const SegmenterException('需要 folder 或 text 材料');
    }
    if (material.trim().isEmpty) {
      throw const SegmenterException('材料为空');
    }
    final start = params.startDate;
    final effectiveDays = params.days > 0
        ? params.days
        : (material.replaceAll(RegExp(r'\s'), '').length / 3000)
              .ceil()
              .clamp(3, 30);
    final startText =
        '${start.year}-${start.month.toString().padLeft(2, '0')}-'
        '${start.day.toString().padLeft(2, '0')}';
    final note = warnings.isEmpty
        ? ''
        : '\n（材料提示：${warnings.join('；')}）';
    final prompt =
        '$plannerSkillMarkdown\n\n'
        '===== 参数 =====\n'
        'start_date=$startText\ndays=$effectiveDays\n'
        'hours_per_day=${params.hoursPerDay}\n'
        '${params.focus.trim().isEmpty ? '' : 'focus=${params.focus.trim()}\n'}'
        '$note'
        '\n===== 材料 =====\n$material';
    final raw = await complete(prompt);
    final plan = DiarySegmenter.parsePlan(raw, availableAttachments: names);
    return SegmentPlan(
      days: plan.days,
      warnings: <String>[...warnings, ...plan.warnings],
    );
  }
}
