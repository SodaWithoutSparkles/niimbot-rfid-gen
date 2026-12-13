import 'dart:async';

// TagSession on top of flutter_nfc_kit.
//
// The reader-mode configuration and the error handling follow the proven
// reference app (references/nfcraw-en-src/src/nfc/raw/MainActivity.java);
// where this file deviates, it says why.

import 'package:flutter/services.dart';
import 'package:flutter_nfc_kit/flutter_nfc_kit.dart';

import '../generator/bytes.dart';
import '../log.dart';
import '../l10n.dart';
import 'commands.dart';
import 'reader_guard.dart';
import 'tag_session.dart';

/// Maps a flutter_nfc_kit `PlatformException` code onto [NfcErrorKind].
///
/// The codes come from the plugin's Android sources: 500 Communication error,
/// 503 Tag already removed, 404 NFC not available, 405 not supported for this
/// card, 406 No tag polled, 408 Polling tag timeout.
NfcErrorKind nfcErrorKindFor(String code) => switch (code) {
  '500' => NfcErrorKind.comms,
  '503' => NfcErrorKind.removed,
  '404' => NfcErrorKind.unavailable,
  '405' => NfcErrorKind.unsupported,
  '406' => NfcErrorKind.noTag,
  '408' => NfcErrorKind.timeout,
  _ => NfcErrorKind.unknown,
};

class FlutterNfcSession implements TagSession {
  /// How long to wait for the user to present a tag.
  static const pollTimeout = Duration(seconds: 60);

  /// Reviving happens when the session has just died, so the tag is expected
  /// to still be on the phone. It does not need the full poll budget.
  static const revivePollTimeout = Duration(seconds: 10);

  @override
  TagInfo tag;

  /// Whether a communication failure in GET_VERSION should trigger a fresh
  /// selection and leave the type unknown. Readers validate the payload and UID;
  /// writers still require an explicit type and validate the physical UID.
  final bool allowUnknownType;

  /// A failed GET_VERSION can leave the tag selected out. Do not send it again
  /// after reselecting: the next command must be READ or PWD_AUTH instead.
  bool _versionProbeFailed = false;

  FlutterNfcSession._(this.tag, this.allowUnknownType);

  /// Waits for a tag, then confirms what it is with `GET_VERSION`.
  static Future<FlutterNfcSession> poll({bool allowUnknownType = false}) async {
    final polled = await _invoke(_pollTag);

    final uid = _parseUid(polled.id);
    log.i(
      'tag polled: uid=${formatHex(uid)} '
      'atqa=${polled.atqa} sak=${polled.sak} '
      'mifareInfo=${polled.mifareInfo?.type}/${polled.mifareInfo?.blockCount}p '
      '(that page count is unreliable for NTAG21x)',
    );

    final session = FlutterNfcSession._(TagInfo(uid: uid), allowUnknownType);
    await session._detectTagType();
    return session;
  }

  Future<void> _detectTagType() async {
    if (_versionProbeFailed) {
      log.i('skipping repeated GET_VERSION after its communication failure');
      return;
    }

    try {
      // Probe once per physical selection. Some compatible tags stop answering
      // after this command, so a failure requires a fresh selection before READ.
      final response = await transceive(cmdGetVersion());
      final pages = pageCountFromVersionResponse(response);
      if (pages != null) {
        tag = TagInfo(uid: tag.uid, pageCount: pages);
        final type = tagTypeForPages(pages);
        log.i(
          'GET_VERSION: size=0x${response[6].toRadixString(16).padLeft(2, '0')} '
          '-> $pages pages, ${type?.name ?? 'unsupported by this app'}',
        );
      } else {
        log.w(
          'GET_VERSION did not answer with a known size; '
          'page count is unknown and the tag type cannot be auto-detected',
        );
      }
    } on NfcException catch (e) {
      if (!allowUnknownType || e.kind != NfcErrorKind.comms) rethrow;
      _versionProbeFailed = true;
      log.w(
        'GET_VERSION communication failed; reselecting before continuing '
        'with an unknown tag type',
      );
      await _reselectTag();
    }
  }

  /// Waits for MainActivity's persistent reader callback to forward a tag.
  /// Restarting discovery also reports a tag that never left the RF field.
  /// Do not re-arm reader mode after a discovery: doing so can reset the tag
  /// before GET_VERSION and cause a spurious communication timeout.
  static Future<NFCTag> _pollTag({Duration timeout = pollTimeout}) async {
    final firstTag = Completer<NFCTag>();
    late final StreamSubscription<NFCTag> subscription;
    subscription = FlutterNfcKit.tagStream.listen(
      (tag) {
        if (!firstTag.isCompleted) firstTag.complete(tag);
      },
      onError: (Object error) {
        if (!firstTag.isCompleted) firstTag.completeError(error);
      },
    );

    try {
      await restartReaderGuard();
      return await firstTag.future.timeout(
        timeout,
        onTimeout: () => throw PlatformException(
          code: '408',
          message: 'Polling tag timeout',
        ),
      );
    } finally {
      await subscription.cancel();
    }
  }

  @override
  Future<Uint8List> transceive(Uint8List command, {Duration? timeout}) async {
    final started = Stopwatch()..start();
    final tx = formatHex(command);
    String elapsed() =>
        '(${(started.elapsedMicroseconds / 1000).toStringAsFixed(1)}ms)';

    try {
      final response = await FlutterNfcKit.transceive<Uint8List>(
        command,
        timeout: timeout,
      );
      log.i('TX $tx -> ${describeTransceiveResponse(response)} ${elapsed()}');
      return response;
    } on PlatformException catch (e) {
      final kind = nfcErrorKindFor(e.code);
      log.w('TX $tx -> ${kind.name} ${elapsed()} (${e.code}: ${e.message})');
      throw NfcException(kind, e.message ?? 'NFC call failed', code: e.code);
    }
  }

  /// `finish()` + `poll()`. flutter_nfc_kit has no close/connect pair, so
  /// dropping the session and picking the tag up again is the only way back.
  @override
  Future<void> revive() async {
    log.i(
      'reviving session (finish + poll); this resets PWD_AUTH, re-auth is required',
    );
    await _reselectTag();
    await _detectTagType();
    log.i('revived: ${tag.pageCount ?? 0} pages');
  }

  Future<void> _reselectTag() async {
    try {
      await _invoke(() => FlutterNfcKit.finish());
    } finally {
      await restoreReaderGuard();
    }

    final polled = await _invoke(() => _pollTag(timeout: revivePollTimeout));

    final uid = _parseUid(polled.id);
    if (!_sameUid(uid, tag.uid)) {
      throw NfcException(
        NfcErrorKind.removed,
        tr(
          'A different tag was presented (${formatHex(uid)}, expected ${formatHex(tag.uid)}).',
          '检测到其他标签（实际 ${formatHex(uid)}，应为 ${formatHex(tag.uid)}）。',
        ),
      );
    }

    tag = TagInfo(uid: uid, pageCount: tag.pageCount);
  }

  @override
  Future<void> close() async {
    // Never throws: closing must not mask the error that got us here.
    try {
      await FlutterNfcKit.finish();
    } on PlatformException catch (e) {
      log.d('close: ignored ${e.code} ${e.message}');
    } finally {
      await restoreReaderGuard();
    }
  }

  static Uint8List _parseUid(String id) {
    try {
      return parseUid(id);
    } on ArgumentError {
      throw NfcException(
        NfcErrorKind.unknown,
        tr('The tag reported an unusable UID ($id).', '标签报告了不可用的 UID（$id）。'),
      );
    }
  }

  static bool _sameUid(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}

/// Wraps the poll call so a PlatformException becomes an NfcException before
/// anything reaches the UI.
Future<T> _invoke<T>(Future<T> Function() call) async {
  try {
    return await call();
  } on PlatformException catch (e) {
    final kind = nfcErrorKindFor(e.code);
    log.w('NFC ${kind.name} (${e.code}: ${e.message})');
    throw NfcException(kind, e.message ?? 'NFC call failed', code: e.code);
  }
}

/// Formats a transceive response without mislabelling READ data or a two-byte
/// PACK as an ACK/NAK. Only an empty response or a one-byte status is decoded
/// as an acknowledgement; every longer payload is plain response data.
String describeTransceiveResponse(Uint8List response) {
  if (response.isEmpty) return '[empty: ACK]';
  if (response.length == 1) {
    return '[${formatHex(response)}: ${describeAck(response)}]';
  }
  return '[${formatHex(response)}]';
}
