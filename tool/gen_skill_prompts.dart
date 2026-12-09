import 'dart:io';

/// 把 skills/*/SKILL.md 生成为 Dart 常量，保证代码提示词与 skill 同源。
void main() {
  final distiller = File('skills/diary-distiller/SKILL.md').readAsStringSync();
  final planner = File('skills/diary-planner/SKILL.md').readAsStringSync();
  final out = File('apps/client_flutter/lib/rag/skill_prompts.g.dart');
  out.writeAsStringSync(
    '// 由 skills/*/SKILL.md 生成；不要手改，改 skill 后重跑 tool/gen_skill_prompts.dart。\n\n'
    "const String distillerSkillMarkdown = r'''\n$distiller\n''';\n\n"
    "const String plannerSkillMarkdown = r'''\n$planner\n''';\n",
  );
  stdout.writeln('generated ${out.path}');
}