import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mdiary/core/app_lock.dart';
import 'package:mdiary/core/share_receiver.dart';

/// 触屏首发四项里平台中立的纯逻辑（Windows 与 Arch 都跑）：
/// 应用锁加盐哈希、分享内容解析、`mdiary/share` 通道冷/热接收。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('应用锁密码哈希（纯函数）', () {
    test('随机盐非空，同密码同盐结果稳定，换盐/换密码结果不同', () {
      final saltA = generateLockSalt();
      final saltB = generateLockSalt();
      expect(saltA, isNotEmpty);
      expect(saltB, isNotEmpty);
      expect(saltA, isNot(saltB));

      final hashA1 = hashLockPassword('2468', saltA);
      final hashA2 = hashLockPassword('2468', saltA);
      expect(hashA1, hashA2);
      expect(hashA1, isNot(contains('2468')));
      expect(hashA1, isNot(hashLockPassword('2468', saltB)));
      expect(hashA1, isNot(hashLockPassword('2469', saltA)));
    });

    test('verifyLockPassword：正确通过，错误/长度不符拒绝', () {
      final salt = generateLockSalt();
      final hash = hashLockPassword('correct horse', salt);
      expect(verifyLockPassword('correct horse', salt, hash), isTrue);
      expect(verifyLockPassword('wrong', salt, hash), isFalse);
      expect(verifyLockPassword('correct horse', salt, ''), isFalse);
      expect(
        verifyLockPassword('correct horse', salt, hash.substring(1)),
        isFalse,
      );
    });
  });

  group('SharedContent.fromMap', () {
    test('非 Map / 空内容返回 null', () {
      expect(SharedContent.fromMap(null), isNull);
      expect(SharedContent.fromMap('text'), isNull);
      expect(SharedContent.fromMap(<Object?, Object?>{}), isNull);
      expect(
        SharedContent.fromMap(<Object?, Object?>{
          'text': '   ',
          'paths': <Object?>[],
        }),
        isNull,
      );
      expect(
        SharedContent.fromMap(<Object?, Object?>{
          'text': '',
          'paths': <Object?>['', 123, null],
        }),
        isNull,
      );
    });

    test('文本去空白判定，paths 过滤非字符串与空串', () {
      final textOnly = SharedContent.fromMap(<Object?, Object?>{
        'text': ' 来自浏览器 ',
        'paths': <Object?>[],
      });
      expect(textOnly, isNotNull);
      expect(textOnly!.text, ' 来自浏览器 ');
      expect(textOnly.paths, isEmpty);
      expect(textOnly.isEmpty, isFalse);

      final fileOnly = SharedContent.fromMap(<Object?, Object?>{
        'text': null,
        'paths': <Object?>['/cache/a.jpg', '', 42, '/cache/b.pdf'],
      });
      expect(fileOnly, isNotNull);
      expect(fileOnly!.text, isNull);
      expect(fileOnly.paths, <String>['/cache/a.jpg', '/cache/b.pdf']);
    });
  });

  group('MobileShareChannel', () {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

    tearDown(() {
      messenger.setMockMethodCallHandler(MobileShareChannel.channel, null);
      MobileShareChannel.stopListening();
    });

    test('takeInitial：取回原生 pending 的分享内容', () async {
      messenger.setMockMethodCallHandler(MobileShareChannel.channel, (
        call,
      ) async {
        expect(call.method, 'getInitialShare');
        return <String, Object?>{
          'text': '分享文字',
          'paths': <String>['/cache/incoming_share/1_a.png'],
        };
      });
      final content = await MobileShareChannel.takeInitial();
      expect(content, isNotNull);
      expect(content!.text, '分享文字');
      expect(content.paths, <String>['/cache/incoming_share/1_a.png']);
    });

    test('takeInitial：无原生实现或原生异常都静默返回 null', () async {
      messenger.setMockMethodCallHandler(MobileShareChannel.channel, null);
      expect(await MobileShareChannel.takeInitial(), isNull);

      messenger.setMockMethodCallHandler(MobileShareChannel.channel, (
        call,
      ) async {
        throw PlatformException(code: 'share_failed');
      });
      expect(await MobileShareChannel.takeInitial(), isNull);
    });

    test('listen 收到 onShare 推送，stopListening 后不再回调', () async {
      final received = <SharedContent>[];
      MobileShareChannel.listen(received.add);
      final codec = const StandardMethodCodec();
      Future<void> push(Object? payload) async {
        final message = codec.encodeMethodCall(MethodCall('onShare', payload));
        await messenger.handlePlatformMessage(
          MobileShareChannel.channel.name,
          message,
          (_) {},
        );
      }

      await push(<String, Object?>{'text': '热启动分享'});
      expect(received, hasLength(1));
      expect(received.single.text, '热启动分享');

      await push(<String, Object?>{'text': '   '});
      expect(received, hasLength(1), reason: '空内容不入队');

      MobileShareChannel.stopListening();
      await push(<String, Object?>{'text': '停止后'});
      expect(received, hasLength(1));
    });
  });
}
