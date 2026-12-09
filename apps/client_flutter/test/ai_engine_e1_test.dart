@TestOn('windows')
library;

import 'dart:ffi' hide Size;
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mdiary/data/attachment_repository.dart';
import 'package:mdiary/data/attachment_store.dart';
import 'package:mdiary/data/database.dart';
import 'package:mdiary/rag/rag_settings.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/open.dart';

/// E1a：大附件分块流式入库 / 上限可配 / 缓存流式重建 / GC / 配置往返。
void main() {
  final dll = _locateSqlite3();
  if (dll != null) {
    open.overrideFor(OperatingSystem.windows, () => DynamicLibrary.open(dll));
  }
  final skip = dll == null;

  late Directory sandbox;
  late AppDatabase db;
  late AttachmentRepository repo;
  late AttachmentStore store;

  setUp(() {
    sandbox = Directory.systemTemp.createTempSync('mdiary_e1_');
    db = AppDatabase.open(p.join(sandbox.path, 'mdiary.sqlite'));
    repo = AttachmentRepository(db);
    store = AttachmentStore(
      Directory(p.join(sandbox.path, 'attachments')),
      blobs: repo,
    );
  });

  tearDown(() {
    db.dispose();
    if (sandbox.existsSync()) sandbox.deleteSync(recursive: true);
  });

  File writeBig(int mb) {
    final file = File(p.join(sandbox.path, 'big.bin'));
    final chunk = Uint8List(1024 * 1024);
    for (var i = 0; i < chunk.length; i++) {
      chunk[i] = i % 251;
    }
    final handle = file.openSync(mode: FileMode.write);
    for (var i = 0; i < mb; i++) {
      handle.writeFromSync(chunk);
    }
    handle.closeSync();
    return file;
  }

  test('12MB 文件分块入库：chunk 行存在、缓存可流式重建、GC 清块', () async {
    final file = writeBig(12);
    final blob = await store.storeFile(file.path);
    expect(blob.sizeBytes, 12 * 1024 * 1024);
    expect(repo.chunkCount(blob.sha256), 12);
    expect(repo.hasBlob(blob.sha256), isTrue);

    // 删缓存后 pathFor 逐块重建
    File(blob.path).deleteSync();
    final rebuilt = store.pathFor(blob.sha256, blob.ext);
    expect(rebuilt, isNotNull);
    expect(File(rebuilt!).lengthSync(), 12 * 1024 * 1024);

    // 无引用时 GC 清掉块
    final removed = await store.collectGarbage(<String>{});
    expect(removed, greaterThan(0));
    expect(repo.chunkCount(blob.sha256), 0);
    expect(repo.hasBlob(blob.sha256), isFalse);
  }, skip: skip);

  test('上限可配：超限明确拒绝', () async {
    final small = AttachmentStore(
      Directory(p.join(sandbox.path, 'att-small')),
      blobs: repo,
      maxFileBytes: 1024 * 1024,
    );
    final file = writeBig(2);
    await expectLater(
      small.storeFile(file.path),
      throwsA(isA<AttachmentTooLargeException>()),
    );
  }, skip: skip);

  test('小附件仍走单行；覆盖写清块', () async {
    final bytes = Uint8List.fromList(List<int>.generate(1000, (i) => i % 256));
    final blob = await store.storeBytes(bytes, 'a.bin');
    expect(repo.chunkCount(blob.sha256), 0);
    expect(repo.readBlob(blob.sha256), bytes);
    await repo.putBlobStream(blob.sha256, Stream<List<int>>.value(bytes), bytes.length);
    expect(repo.chunkCount(blob.sha256), 1);
    repo.putBlob(blob.sha256, bytes);
    expect(repo.chunkCount(blob.sha256), 0);
  }, skip: skip);

  test('RagSettings.attachmentMaxMb 往返与 clamp', () {
    const settings = RagSettings();
    expect(settings.attachmentMaxMb, 500);
    final next = settings.copyWith(attachmentMaxMb: 800);
    expect(RagSettings.fromJson(next.toJson()).attachmentMaxMb, 800);
    expect(
      RagSettings.fromJson(<String, Object?>{'attachment_max_mb': 99999})
          .attachmentMaxMb,
      2048,
    );
    expect(
      RagSettings.fromJson(<String, Object?>{}).attachmentMaxMb,
      500,
    );
  });
}

String? _locateSqlite3() {
  final fromEnv = Platform.environment['MDIARY_SQLITE_DLL'];
  if (fromEnv != null && File(fromEnv).existsSync()) return fromEnv;
  for (final candidate in <String>[
    'build/windows/x64/runner/Release/sqlite3.dll',
    'build/windows/x64/runner/Debug/sqlite3.dll',
  ]) {
    final file = File(candidate);
    if (file.existsSync()) return file.absolute.path;
  }
  return null;
}
