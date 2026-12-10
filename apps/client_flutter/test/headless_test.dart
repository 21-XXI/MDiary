import 'package:flutter_test/flutter_test.dart';

import 'package:mdiary/agent/headless.dart';

void main() {
  group('HeadlessRequest.parse', () {
    test('没有 --run-command 时返回 null（正常开窗）', () {
      expect(HeadlessRequest.parse(const <String>[]), isNull);
      expect(HeadlessRequest.parse(const <String>['--json']), isNull);
      expect(HeadlessRequest.parse(const <String>['--run-command']), isNull);
    });

    test('命令名补 app_ 前缀，--json 生效', () {
      final request = HeadlessRequest.parse(const <String>[
        '--run-command',
        'status',
        '--json',
      ]);
      expect(request, isNotNull);
      expect(request!.name, 'app_status');
      expect(request.json, isTrue);
      expect(request.args, isEmpty);
    });

    test('已经是 app_ 开头不重复加', () {
      final request = HeadlessRequest.parse(const <String>[
        '--run-command',
        'app_reindex',
        '--force',
      ]);
      expect(request!.name, 'app_reindex');
      expect(request.args['force'], isTrue);
    });

    test('--query / --date / --k 解析', () {
      final request = HeadlessRequest.parse(const <String>[
        '--run-command',
        'search',
        '--query',
        '杭州 西湖',
        '--k',
        '12',
      ]);
      expect(request!.args['query'], '杭州 西湖');
      expect(request.args['k'], 12);

      final report = HeadlessRequest.parse(const <String>[
        '--run-command',
        'report',
        '--date',
        '2026-12-09',
      ]);
      expect(report!.args['date'], '2026-12-09');
    });

    test('--k 非数字退默认 8；命令名后紧跟 -- 视为无效', () {
      final request = HeadlessRequest.parse(const <String>[
        '--run-command',
        'search',
        '--query',
        'x',
        '--k',
        'abc',
      ]);
      expect(request!.args['k'], 8);
      expect(
        HeadlessRequest.parse(const <String>['--run-command', '--json']),
        isNull,
      );
    });
  });
}
