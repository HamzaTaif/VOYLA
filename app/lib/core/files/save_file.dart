import 'dart:io' show File, Platform;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';

/// Saves [bytes] as [fileName]. On the web this starts a normal browser download;
/// on Windows it opens a "Save as" window and writes the file; on a phone the
/// share/save sheet receives the bytes. Returns a short description of where
/// the file went, or null if the user cancelled.
Future<String?> saveBytesAs(String fileName, Uint8List bytes) async {
  final ext = fileName.contains('.') ? fileName.split('.').last : null;
  final isAndroid = !kIsWeb && Platform.isAndroid;
  var path = await FilePicker.platform.saveFile(
    dialogTitle: 'Save $fileName',
    fileName: fileName,
    bytes: bytes,
    type: isAndroid || ext == null ? FileType.any : FileType.custom,
    allowedExtensions: isAndroid || ext == null ? null : [ext],
  );
  if (kIsWeb) return 'Downloaded $fileName';
  if (path == null) return null;
  if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
    if (ext != null && !path.toLowerCase().endsWith('.$ext')) {
      path = '$path.$ext';
    }
    await File(path).writeAsBytes(bytes, flush: true);
  }
  return 'Saved to $path';
}
