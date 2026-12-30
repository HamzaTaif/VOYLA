import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';

/// Saves [bytes] as a browser download on the web.
Future<String?> saveBytesAs(String fileName, Uint8List bytes) async {
  final ext = fileName.contains('.') ? fileName.split('.').last : null;
  await FilePicker.platform.saveFile(
    dialogTitle: 'Save $fileName',
    fileName: fileName,
    bytes: bytes,
    type: ext == null ? FileType.any : FileType.custom,
    allowedExtensions: ext == null ? null : [ext],
  );
  return 'Downloaded $fileName';
}
