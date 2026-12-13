import 'package:flutter/services.dart';

import '../log.dart';

const _readerGuardChannel = MethodChannel('niimbot_nfc_gen/reader_guard');

/// Restores MainActivity's foreground reader mode after flutter_nfc_kit has
/// disabled it at the end of poll() or finish().
///
/// This is deliberately best-effort: a restore failure must not hide the NFC
/// result that the caller is already handling. MainActivity ignores the request
/// when the app is paused, so a late completion cannot capture NFC in the
/// background.
Future<void> restoreReaderGuard() => _callReaderGuard('restore');

/// Restarts discovery before a scan so a tag that never left the RF field also
/// produces a fresh event. MainActivity performs disable/enable atomically.
Future<void> restartReaderGuard() => _callReaderGuard('restart');

Future<void> _callReaderGuard(String method) async {
  try {
    await _readerGuardChannel.invokeMethod<void>(method);
  } on MissingPluginException {
    // Unit tests and non-Android hosts do not provide MainActivity.
  } on PlatformException catch (e) {
    log.w('reader guard $method failed: ${e.code} ${e.message}');
  }
}
