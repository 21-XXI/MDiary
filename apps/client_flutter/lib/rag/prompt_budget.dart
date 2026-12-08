/// 提示词 token 预算：与切片器同一套估算（CJK 1 token/字，其它 4 字符 1 token）。
int estimateTokens(String text) {
  var tokens = 0;
  var asciiRun = 0;
  for (final rune in text.runes) {
    if (rune > 0x2e7f) {
      tokens += 1;
      asciiRun = 0;
    } else {
      asciiRun += 1;
      if (asciiRun == 4) {
        tokens += 1;
        asciiRun = 0;
      }
    }
  }
  return tokens + (asciiRun > 0 ? 1 : 0);
}

/// 超预算时保留头部 60% + 尾部 25%（中间省略），保证指令与最新材料都在窗内。
/// [maxTokens] 应已扣除回答预留（调用方负责）。
String budgetPrompt(String prompt, int maxTokens) {
  if (maxTokens <= 0 || estimateTokens(prompt) <= maxTokens) return prompt;
  final headChars = (prompt.length * 0.6).floor();
  final tailChars = (prompt.length * 0.25).floor();
  // 按比例缩到预算内：先粗截，再按估算微调。
  var head = prompt.substring(0, headChars);
  var tail = prompt.substring(prompt.length - tailChars);
  const marker = '\n……（中间材料因长度省略）……\n';
  while (estimateTokens('$head$marker$tail') > maxTokens && head.length > 200) {
    head = head.substring(0, (head.length * 0.8).floor());
    tail = tail.substring((tail.length * 0.2).ceil());
  }
  return '$head$marker$tail';
}
