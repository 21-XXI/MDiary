import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// 极简 ZIP 归档写入（deflate，压不动就原样存），不引第三方依赖。
///
/// 只服务「整库导出」这一种场景，因此刻意保持最小实现：
/// - 文件名用 UTF-8（通用标志位 0x0800），中文名在 Windows/Linux/macOS 都能正确解出；
/// - 不写注释、不写额外字段；超过 ZIP 经典上限（单文件 / 偏移 > 4 GB、
///   条目 > 65535）时自动改写 ZIP64 扩展记录（EOCD64 + locator + 0x0001 extra），
///   因此不再有大小/条目上限；
/// - 每个条目单独 deflate，压缩后不比原文小就退回 store，图片/视频不会被无谓膨胀。
class ZipEntry {
  const ZipEntry(this.path, this.bytes, {this.modified});

  /// 归档内路径，一律用 `/` 分隔（不带前导 `/`）。
  final String path;

  /// 文件内容。
  final List<int> bytes;

  /// 修改时间；为空时取当前时间。
  final DateTime? modified;
}

class ZipWriter {
  ZipWriter._();

  /// 经典 32 位字段能直接存下的最大值（再大就要写 0xFFFFFFFF 并进 ZIP64 extra）。
  static const int _defaultFieldLimit = 0xFFFFFFFE;

  /// 经典 EOCD 能直接存下的最大条目数。
  static const int _defaultCountLimit = 0xFFFE;

  /// 实际生效的阈值。生产固定为格式上限；测试可临时调小来覆盖 ZIP64 分支。
  static int zip64FieldLimit = _defaultFieldLimit;
  static int zip64CountLimit = _defaultCountLimit;

  /// 测试用：把 ZIP64 触发阈值调小，跑完记得还原。
  static void debugSetZip64Limits({int? fieldLimit, int? countLimit}) {
    zip64FieldLimit = fieldLimit ?? _defaultFieldLimit;
    zip64CountLimit = countLimit ?? _defaultCountLimit;
  }

  /// 把 [entries] 写成 [targetPath]（覆盖已有文件），返回归档字节数。
  ///
  /// [rootFolder] 非空时，所有条目都放进这个顶层目录里 —— 解压后不会散落一地。
  static Future<int> writeFile(
    String targetPath,
    Iterable<ZipEntry> entries, {
    String? rootFolder,
  }) async {
    final prefix = (rootFolder == null || rootFolder.isEmpty)
        ? ''
        : '${_cleanSegment(rootFolder)}/';
    final file = File(targetPath);
    await file.parent.create(recursive: true);
    final raf = await file.open(mode: FileMode.write);
    final central = <Uint8List>[];
    var offset = 0;
    var count = 0;
    try {
      for (final entry in entries) {
        final raw = Uint8List.fromList(entry.bytes);
        final name = utf8.encode('$prefix${_cleanPath(entry.path)}');
        final crc = crc32(raw);
        final deflated = _deflate(raw);
        final store = deflated == null || deflated.length >= raw.length;
        final payload = store ? raw : deflated;
        final method = store ? 0 : 8;
        final time = entry.modified ?? DateTime.now();
        final sizeOverflow =
            raw.length > zip64FieldLimit || payload.length > zip64FieldLimit;
        final offsetOverflow = offset > zip64FieldLimit;

        final local = _localHeader(
          name: name,
          crc: crc,
          compressedSize: payload.length,
          size: raw.length,
          method: method,
          time: time,
          zip64: sizeOverflow,
        );
        raf.writeFromSync(local);
        raf.writeFromSync(payload);
        central.add(
          _centralHeader(
            name: name,
            crc: crc,
            compressedSize: payload.length,
            size: raw.length,
            method: method,
            time: time,
            offset: offset,
            zip64Sizes: sizeOverflow,
            zip64Offset: offsetOverflow,
          ),
        );
        offset += local.length + payload.length;
        count++;
      }

      final centralStart = offset;
      var centralSize = 0;
      for (final block in central) {
        raf.writeFromSync(block);
        centralSize += block.length;
      }
      final zip64End = count > zip64CountLimit ||
          centralSize > zip64FieldLimit ||
          centralStart > zip64FieldLimit;
      var tailBytes = 0;
      if (zip64End) {
        final record = _zip64EndOfCentralDirectory(
          entries: count,
          centralSize: centralSize,
          centralOffset: centralStart,
        );
        final locator = _zip64Locator(centralStart + centralSize);
        raf.writeFromSync(record);
        raf.writeFromSync(locator);
        tailBytes += record.length + locator.length;
      }
      final end = _endOfCentralDirectory(
        entries: count,
        centralSize: centralSize,
        centralOffset: centralStart,
        zip64: zip64End,
      );
      raf.writeFromSync(end);
      await raf.flush();
      return centralStart + centralSize + tailBytes + end.length;
    } finally {
      await raf.close();
    }
  }

  /// 标准 CRC-32（IEEE 多项式），ZIP 每条记录都要带。
  static int crc32(List<int> data) {
    var crc = 0xFFFFFFFF;
    for (final byte in data) {
      crc = _crcTable[(crc ^ byte) & 0xFF] ^ (crc >> 8);
    }
    return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
  }

  static final Uint32List _crcTable = _buildCrcTable();

  static Uint32List _buildCrcTable() {
    final table = Uint32List(256);
    for (var i = 0; i < 256; i++) {
      var value = i;
      for (var bit = 0; bit < 8; bit++) {
        value = (value & 1) != 0 ? 0xEDB88320 ^ (value >> 1) : value >> 1;
      }
      table[i] = value;
    }
    return table;
  }

  static Uint8List? _deflate(Uint8List raw) {
    if (raw.isEmpty) return null;
    try {
      return Uint8List.fromList(ZLibEncoder(raw: true, level: 6).convert(raw));
    } on Object {
      return null;
    }
  }

  static Uint8List _localHeader({
    required List<int> name,
    required int crc,
    required int compressedSize,
    required int size,
    required int method,
    required DateTime time,
    bool zip64 = false,
  }) {
    final extra = zip64
        ? _zip64Extra(
            size: size,
            compressedSize: compressedSize,
            zip64Sizes: true,
            offset: 0,
            zip64Offset: false,
          )
        : null;
    final extraLen = extra?.length ?? 0;
    final header = ByteData(30 + name.length + extraLen);
    header.setUint32(0, 0x04034b50, Endian.little); // 本地文件头签名
    header.setUint16(4, zip64 ? 45 : 20, Endian.little); // 2.0 / ZIP64 需 4.5
    header.setUint16(6, 0x0800, Endian.little); // 文件名是 UTF-8
    header.setUint16(8, method, Endian.little);
    header.setUint16(10, _dosTime(time), Endian.little);
    header.setUint16(12, _dosDate(time), Endian.little);
    header.setUint32(14, crc, Endian.little);
    header.setUint32(
      18,
      zip64 ? 0xFFFFFFFF : compressedSize,
      Endian.little,
    );
    header.setUint32(22, zip64 ? 0xFFFFFFFF : size, Endian.little);
    header.setUint16(26, name.length, Endian.little);
    header.setUint16(28, extraLen, Endian.little);
    final bytes = header.buffer.asUint8List();
    bytes.setRange(30, 30 + name.length, name);
    if (extra != null) {
      bytes.setRange(30 + name.length, 30 + name.length + extra.length, extra);
    }
    return bytes;
  }

  static Uint8List _centralHeader({
    required List<int> name,
    required int crc,
    required int compressedSize,
    required int size,
    required int method,
    required DateTime time,
    required int offset,
    bool zip64Sizes = false,
    bool zip64Offset = false,
  }) {
    final zip64 = zip64Sizes || zip64Offset;
    final extra = zip64
        ? _zip64Extra(
            size: size,
            compressedSize: compressedSize,
            zip64Sizes: zip64Sizes,
            offset: offset,
            zip64Offset: zip64Offset,
          )
        : null;
    final extraLen = extra?.length ?? 0;
    final header = ByteData(46 + name.length + extraLen);
    header.setUint32(0, 0x02014b50, Endian.little); // 中央目录签名
    header.setUint16(4, zip64 ? 45 : 20, Endian.little); // 生成方版本
    header.setUint16(6, zip64 ? 45 : 20, Endian.little); // 需要的解压版本
    header.setUint16(8, 0x0800, Endian.little);
    header.setUint16(10, method, Endian.little);
    header.setUint16(12, _dosTime(time), Endian.little);
    header.setUint16(14, _dosDate(time), Endian.little);
    header.setUint32(16, crc, Endian.little);
    header.setUint32(
      20,
      zip64Sizes ? 0xFFFFFFFF : compressedSize,
      Endian.little,
    );
    header.setUint32(24, zip64Sizes ? 0xFFFFFFFF : size, Endian.little);
    header.setUint16(28, name.length, Endian.little);
    header.setUint16(30, extraLen, Endian.little); // extra
    header.setUint16(32, 0, Endian.little); // 注释
    header.setUint16(34, 0, Endian.little); // 起始磁盘号
    header.setUint16(36, 0, Endian.little); // 内部属性
    header.setUint32(38, 0, Endian.little); // 外部属性
    header.setUint32(
      42,
      zip64Offset ? 0xFFFFFFFF : offset,
      Endian.little,
    );
    final bytes = header.buffer.asUint8List();
    bytes.setRange(46, 46 + name.length, name);
    if (extra != null) {
      bytes.setRange(46 + name.length, 46 + name.length + extra.length, extra);
    }
    return bytes;
  }

  /// ZIP64 扩展字段（header id 0x0001）：顺序固定为
  /// [原始大小 8][压缩大小 8][本地头偏移 8]，只写需要的那几项。
  static Uint8List? _zip64Extra({
    required int size,
    required int compressedSize,
    required bool zip64Sizes,
    required int offset,
    required bool zip64Offset,
  }) {
    if (!zip64Sizes && !zip64Offset) return null;
    final payloadLen = (zip64Sizes ? 16 : 0) + (zip64Offset ? 8 : 0);
    final data = ByteData(4 + payloadLen);
    data.setUint16(0, 0x0001, Endian.little);
    data.setUint16(2, payloadLen, Endian.little);
    var pos = 4;
    if (zip64Sizes) {
      data.setUint64(pos, size, Endian.little);
      pos += 8;
      data.setUint64(pos, compressedSize, Endian.little);
      pos += 8;
    }
    if (zip64Offset) {
      data.setUint64(pos, offset, Endian.little);
    }
    return data.buffer.asUint8List();
  }

  static Uint8List _zip64EndOfCentralDirectory({
    required int entries,
    required int centralSize,
    required int centralOffset,
  }) {
    final header = ByteData(56);
    header.setUint32(0, 0x06064b50, Endian.little); // ZIP64 EOCD 签名
    header.setUint64(4, 44, Endian.little); // 本记录剩余长度
    header.setUint16(12, 45, Endian.little); // 生成方版本
    header.setUint16(14, 45, Endian.little); // 需要的解压版本
    header.setUint32(16, 0, Endian.little); // 本磁盘号
    header.setUint32(20, 0, Endian.little); // 中央目录所在磁盘
    header.setUint64(24, entries, Endian.little); // 本磁盘条目数
    header.setUint64(32, entries, Endian.little); // 总条目数
    header.setUint64(40, centralSize, Endian.little); // 中央目录大小
    header.setUint64(48, centralOffset, Endian.little); // 中央目录偏移
    return header.buffer.asUint8List();
  }

  static Uint8List _zip64Locator(int zip64EocdOffset) {
    final header = ByteData(20);
    header.setUint32(0, 0x07064b50, Endian.little); // locator 签名
    header.setUint32(4, 0, Endian.little); // ZIP64 EOCD 所在磁盘
    header.setUint64(8, zip64EocdOffset, Endian.little);
    header.setUint32(16, 1, Endian.little); // 总磁盘数
    return header.buffer.asUint8List();
  }

  static Uint8List _endOfCentralDirectory({
    required int entries,
    required int centralSize,
    required int centralOffset,
    bool zip64 = false,
  }) {
    final header = ByteData(22);
    header.setUint32(0, 0x06054b50, Endian.little);
    header.setUint16(4, 0, Endian.little); // 本磁盘号
    header.setUint16(6, 0, Endian.little); // 中央目录所在磁盘
    header.setUint16(8, zip64 ? 0xFFFF : entries, Endian.little);
    header.setUint16(10, zip64 ? 0xFFFF : entries, Endian.little);
    header.setUint32(
      12,
      zip64 ? 0xFFFFFFFF : centralSize,
      Endian.little,
    );
    header.setUint32(
      16,
      zip64 ? 0xFFFFFFFF : centralOffset,
      Endian.little,
    );
    header.setUint16(20, 0, Endian.little); // 注释长度
    return header.buffer.asUint8List();
  }

  static int _dosTime(DateTime time) {
    final hour = time.hour.clamp(0, 23);
    final minute = time.minute.clamp(0, 59);
    final second = time.second.clamp(0, 59);
    return (hour << 11) | (minute << 5) | (second ~/ 2);
  }

  static int _dosDate(DateTime time) {
    final year = time.year < 1980 ? 1980 : time.year;
    return ((year - 1980) << 9) | (time.month << 5) | time.day;
  }

  /// 统一成 `/` 分隔、去掉盘符与 `..`，防止归档里出现越界路径。
  static String _cleanPath(String path) {
    final segments = path
        .replaceAll('\\', '/')
        .split('/')
        .where(
          (segment) => segment.isNotEmpty && segment != '.' && segment != '..',
        );
    return segments.join('/');
  }

  static String _cleanSegment(String segment) =>
      _cleanPath(segment.replaceAll('/', '_'));
}
