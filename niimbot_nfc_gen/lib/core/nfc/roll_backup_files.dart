import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';

import '../l10n.dart';

/// Opens one raw tag dump through the platform file picker. Cancellation is a
/// normal null result; a selected file is returned as bytes for validation.
Future<Uint8List?> pickRollBackupFile() async {
  final file = await FilePicker.pickFile(
    dialogTitle: tr('Load tag backup', '加载标签备份'),
    type: FileType.custom,
    allowedExtensions: const ['bin'],
  );
  if (file == null) return null;

  // Avoid reading a known oversized file into memory. Unknown sizes are still
  // checked again by decodeRollBackup after reading.
  final length = await file.length();
  if (length != null && !const [180, 540, 924].contains(length)) {
    throw ArgumentError(
      tr(
        'Backup length must be 180, 540 or 924 bytes; got $length.',
        '备份长度必须为 180、540 或 924 字节，实际为 $length 字节。',
      ),
    );
  }
  return file.readAsBytes();
}

/// Saves the exact raw dump bytes through the system document UI.
Future<String?> saveRollBackupFile(String fileName, Uint8List bytes) async {
  final saved = await FilePicker.saveFile(
    dialogTitle: tr('Save tag backup', '保存标签备份'),
    fileName: fileName,
    bytes: bytes,
    mimeType: 'application/octet-stream',
  );
  return saved?.toString();
}
