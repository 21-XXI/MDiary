import 'dart:typed_data';

import 'package:image_picker/image_picker.dart';

/// 拍照结果（与文件选择解耦，桌面端不需要 image_picker 也能注入假实现做测试）。
class CapturedImage {
  const CapturedImage({required this.name, required this.bytes});

  final String name;
  final Uint8List bytes;
}

typedef CameraCapture = Future<CapturedImage?> Function();

/// 调系统相机拍照（移动端「拍照直入今日」，§11.4）。
Future<CapturedImage?> captureImageFromCamera() async {
  final picker = ImagePicker();
  final file = await picker.pickImage(
    source: ImageSource.camera,
    maxWidth: 2560,
    imageQuality: 88,
  );
  if (file == null) return null;
  return CapturedImage(name: file.name, bytes: await file.readAsBytes());
}
