/// `--run-command` 的参数解析（从 `main.dart` 抽出来，便于单测）。
class HeadlessRequest {
  const HeadlessRequest({
    required this.name,
    required this.args,
    required this.json,
  });

  final String name;
  final Map<String, Object?> args;
  final bool json;

  /// 从完整命令行参数里找 `--run-command <name>`；没有则返回 null（正常开窗）。
  ///
  /// 支持 `--force` / `--query 词` / `--date YYYY-MM-DD` / `--k 8` / `--json`；
  /// 命令名可写 `status` 或 `app_status`，统一补 `app_` 前缀。
  static HeadlessRequest? parse(List<String> args) {
    final index = args.indexOf('--run-command');
    if (index < 0 || index + 1 >= args.length) return null;
    final raw = args[index + 1].trim();
    if (raw.isEmpty || raw.startsWith('--')) return null;
    final name = raw.startsWith('app_') ? raw : 'app_$raw';
    final parsed = <String, Object?>{};
    var json = false;
    for (var i = 0; i < args.length; i++) {
      final arg = args[i];
      if (arg == '--json') json = true;
      if (arg == '--force') parsed['force'] = true;
      if (arg == '--query' && i + 1 < args.length) parsed['query'] = args[i + 1];
      if (arg == '--date' && i + 1 < args.length) parsed['date'] = args[i + 1];
      if (arg == '--k' && i + 1 < args.length) {
        parsed['k'] = int.tryParse(args[i + 1]) ?? 8;
      }
    }
    return HeadlessRequest(name: name, args: parsed, json: json);
  }
}
