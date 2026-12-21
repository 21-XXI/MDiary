import 'package:flutter_test/flutter_test.dart';
import 'package:mdiary/core/app_paths.dart';
import 'package:path/path.dart' as p;

/// 位置记忆目录在 macOS/Linux 的落点（平台中立，Windows 与 Linux 都跑）。
/// 期望值同样用 p.join 拼，避免在 Windows 宿主上因路径分隔符不同而误报。
void main() {
  test('Linux：AppImage 只读 mount 下记忆文件落到用户数据目录', () {
    expect(
      AppPaths.locationDirectory(
        env: const <String, String>{'HOME': '/home/demo'},
        platformKey: 'linux',
        resolvedExecutable: '/tmp/.mount_MDiaryAbc/usr/mdiary/mdiary',
      ),
      p.join('/home/demo', '.local', 'share', 'MDiary'),
    );
    expect(
      AppPaths.locationDirectory(
        env: const <String, String>{
          'HOME': '/home/demo',
          'XDG_DATA_HOME': '/data',
        },
        platformKey: 'linux',
        resolvedExecutable: '/usr/bin/mdiary',
      ),
      p.join('/data', 'MDiary'),
    );
  });

  test('macOS：记忆文件落到 Application Support', () {
    expect(
      AppPaths.locationDirectory(
        env: const <String, String>{'HOME': '/Users/demo'},
        platformKey: 'macos',
        resolvedExecutable: '/Applications/MDiary.app/Contents/MacOS/mdiary',
      ),
      p.join('/Users/demo', 'Library', 'Application Support', 'MDiary'),
    );
  });
}