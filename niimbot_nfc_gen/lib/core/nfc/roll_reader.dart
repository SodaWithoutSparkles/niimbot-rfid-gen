// Read-only: work out whether a tag carries the NIIMBOT roll payload.
//
// This never writes. The payload is TEA-encrypted with a fixed key that lives
// in the generator's constants, so decoding a tag needs no key material from
// the tag itself and no lookup table.

import 'dart:typed_data';

import 'package:charset/charset.dart';

import '../generator.dart';
import '../log.dart';
import '../l10n.dart';
import 'commands.dart';
import 'flutter_nfc_session.dart';
import 'tag_session.dart';

/// The NIIMBOT payload is 120 bytes starting at page 5, on every NTAG21x.
const int payloadStartPage = 5;
const int payloadPageCount = 30;
const int payloadByteCount = payloadPageCount * 4;

/// Reads [pageCount] pages starting at [startPage].
///
/// `READ` answers with 16 bytes spanning four pages, but the reference app
/// keeps only the first four because the extra twelve wrap around at the end
/// of memory. So one command per page, four bytes kept.
Future<Uint8List> readPages(
  TagSession session,
  int startPage,
  int pageCount,
) async {
  final out = Uint8List(pageCount * 4);

  for (var i = 0; i < pageCount; i++) {
    final page = startPage + i;
    final response = await session.transceive(cmdReadPage(page));
    if (response.length < 4) {
      throw NfcException(
        NfcErrorKind.comms,
        tr(
          'Page $page returned ${response.length} bytes instead of at least 4.',
          '第 $page 页仅返回 ${response.length} 字节，应至少返回 4 字节。',
        ),
      );
    }
    out.setRange(i * 4, i * 4 + 4, response.sublist(0, 4));
  }

  return out;
}

const _ribbonColorEnglish = <String, String>{
  '\u9ed1\u8272': 'Black',
  '\u767d\u8272': 'White',
  '\u91d1\u8272': 'Gold',
  '\u7ea2\u8272': 'Red',
  '\u84dd\u8272': 'Blue',
  '\u7eff\u8272': 'Green',
  '\u7ea2\u9ed1\u53cc\u8272': 'Red-black dual-color',
  '\u9ed1\u8272\u4f4e\u6e29': 'Black low-temperature',
};

const _ribbonColorSlugs = <String, String>{
  '\u9ed1\u8272': 'black',
  '\u767d\u8272': 'white',
  '\u91d1\u8272': 'gold',
  '\u7ea2\u8272': 'red',
  '\u84dd\u8272': 'blue',
  '\u7eff\u8272': 'green',
  '\u7ea2\u9ed1\u53cc\u8272': 'red_black_dual_color',
  '\u9ed1\u8272\u4f4e\u6e29': 'black_low_temperature',
};

String localizeRibbonColor(String name, List<int> bytes) {
  final hex = bytesToHex(Uint8List.fromList(bytes)).toUpperCase();
  if (name.isEmpty) {
    return bytes.isEmpty
        ? tr('not provided', '未提供')
        : tr('Unknown text (GBK: $hex)', '未知文本（GBK：$hex）');
  }
  final english = _ribbonColorEnglish[name];
  if (english == null) {
    return tr(
      '$name (translation unavailable; GBK: $hex)',
      '$name（暂无英文翻译；GBK：$hex）',
    );
  }
  return tr(english, name);
}

class RollInfo {
  final Uint8List uid;
  final TagType? tagType;
  final int pageCount;

  final int count;
  final int capacity;
  final int usageLimit;
  final int nominalQuantity;
  final int widthMm;
  final int heightMm;
  final int gapMm;
  final int mediaType;
  final int density;
  final int tailHeight;
  final int colorLevel;
  final int lightAdmittingLevel;

  /// Printable identification fields stored alongside the media parameters.
  final String serial;
  final String barcode;

  /// Ribbon-only fields decoded from fixed[62..79] (GBK) and fixed[91].
  /// Empty/null on label-paper rolls; no unobserved color code is inferred.
  final String ribbonColorName;
  final Uint8List? ribbonColorBytes;
  final int? ribbonColorCode;

  final CatalogueEntry? catalogueEntry;

  const RollInfo({
    required this.uid,
    required this.tagType,
    required this.pageCount,
    required this.count,
    required this.capacity,
    required this.usageLimit,
    required this.nominalQuantity,
    required this.widthMm,
    required this.heightMm,
    required this.gapMm,
    required this.mediaType,
    required this.density,
    required this.tailHeight,
    required this.colorLevel,
    required this.lightAdmittingLevel,
    required this.serial,
    required this.barcode,
    required this.catalogueEntry,
    this.ribbonColorName = '',
    this.ribbonColorBytes,
    this.ribbonColorCode,
  });

  /// Labels the tag still allows.
  int get capacityLeft => capacity - count;

  /// Labels left against the nominal roll size. Can go negative if a roll is
  /// used past its stated quantity.
  int get rollsLeft => nominalQuantity - count;

  bool get isPrinted => count > 0;

  bool get isRibbon => mediaType == 6;

  String get mediaTypeLabel => localizedMediaTypeLabel(mediaType);

  /// Shows both the GBK text on the tag and its translation. Unknown text is
  /// preserved verbatim rather than being assigned an invented color or code.
  String get ribbonColorLabel =>
      localizeRibbonColor(ribbonColorName, ribbonColorBytes ?? const []);

  /// Ribbon bytes are NFC parameter fields, not the cartridge's dimensions.
  String get geometryLabel {
    if (isRibbon) {
      return tr(
        'NFC fields: width $widthMm, length $heightMm, gap $gapMm (not physical dimensions)',
        'NFC 字段：宽 $widthMm、高 $heightMm、间隙 $gapMm（非实体尺寸）',
      );
    }
    return heightMm == 0 && gapMm == 0
        ? tr('$widthMm mm wide, continuous', '宽 $widthMm mm，连续介质')
        : tr(
            '$widthMm × $heightMm mm, ${gapMm}mm gap',
            '$widthMm × $heightMm mm，间隙 $gapMm mm',
          );
  }
}

/// What a scan found. A tag that is not a NIIMBOT roll is a normal outcome,
/// not an error.
sealed class RollProbe {
  const RollProbe();
}

class RollFound extends RollProbe {
  final RollInfo info;

  /// Complete raw tag memory, present when the caller requested a backup.
  final Uint8List? memory;

  /// A decoded roll remains useful when a protected page prevents a full dump.
  final String? backupError;

  const RollFound(this.info, {this.memory, this.backupError});
}

/// Standard raw-dump name shared with the existing tag archive. Ribbon names
/// identify the decoded color instead of presenting NFC parameter bytes as a
/// physical size. Label-paper naming remains unchanged.
String rollBackupFileName(RollInfo info) {
  final uid = bytesToHex(info.uid).toUpperCase();
  if (!info.isRibbon) {
    return '${info.widthMm}x${info.heightMm}mm_${uid}_dump.bin';
  }
  final slug = _ribbonColorSlugs[info.ribbonColorName];
  return slug == null
      ? 'ribbon_${uid}_dump.bin'
      : 'ribbon_${slug}_${uid}_dump.bin';
}

class RollNotRecognised extends RollProbe {
  final String reason;

  const RollNotRecognised(this.reason);
}

/// Reads unprotected pages directly. If READ is refused, revives the session
/// and tries the verified NIIMBOT default password exactly once. Authentication
/// succeeds only with PACK 55 55; there is no password list or retry loop.
Future<Uint8List> readPagesWithDefaultAuth(
  TagSession session,
  int startPage,
  int pageCount,
) async {
  try {
    return await readPages(session, startPage, pageCount);
  } on NfcException catch (direct) {
    if (direct.kind != NfcErrorKind.comms) rethrow;
    log.i('unauthenticated READ refused; reviving before one PWD_AUTH');
    await session.revive();

    final Uint8List response;
    try {
      response = await session.transceive(
        cmdPwdAuth(const [0x12, 0x34, 0x56, 0x78]),
      );
    } on NfcException catch (e) {
      throw NfcException(
        NfcErrorKind.comms,
        tr(
          'Default PWD_AUTH was rejected: ${e.message}',
          '默认密码认证被拒绝：${e.message}',
        ),
      );
    }
    if (!isExpectedPack(response, const [0x55, 0x55])) {
      throw NfcException(
        NfcErrorKind.comms,
        tr(
          'Default PWD_AUTH returned an invalid PACK '
              '(expected 55 55, got ${formatHex(response)}).',
          '默认密码认证返回了错误的 PACK（应为 55 55，实际为 ${formatHex(response)}）。',
        ),
      );
    }
    log.i('default PWD_AUTH accepted with PACK 55 55');
    return readPages(session, startPage, pageCount);
  }
}

Future<Uint8List> readPayloadWithDefaultAuth(TagSession session) =>
    readPagesWithDefaultAuth(session, payloadStartPage, payloadPageCount);

RollInfo _rollInfoFromDecoded(
  Uint8List payload,
  NiimbotPayload decoded,
  Uint8List uid,
  TagType? type,
  int pageCount,
) {
  final isRibbon = decoded.fixed[60] == 6;
  // Preserve all existing paper validation. Only genuine ribbon tags bypass
  // writer-only rules for mediaType 6 and their zero geometric fields.
  final params = payloadToParameters(payload, validateForWriting: !isRibbon);
  return RollInfo(
    uid: Uint8List.fromList(uid),
    tagType: type,
    pageCount: pageCount,
    count: decoded.count,
    capacity: decoded.capacity,
    usageLimit: params.usageLimit,
    nominalQuantity: params.nominalQuantity,
    widthMm: params.widthMm,
    heightMm: params.heightMm,
    gapMm: params.gapMm,
    mediaType: params.mediaType,
    density: params.density,
    tailHeight: params.tailHeight,
    colorLevel: params.colorLevel,
    lightAdmittingLevel: params.lightAdmittingLevel,
    serial: _readAscii(decoded.fixed, 8, 16),
    barcode: _readAscii(decoded.fixed, 32, 16),
    catalogueEntry: findCatalogueEntry(params),
    ribbonColorName: isRibbon ? _readGbk(decoded.fixed, 62, 18) : '',
    ribbonColorBytes: isRibbon
        ? _readNulTerminatedBytes(decoded.fixed, 62, 18)
        : null,
    ribbonColorCode: isRibbon ? decoded.fixed[91] : null,
  );
}

/// Polls for a tag and decodes its payload, writing nothing.
/// With [backup], also reads and validates the complete raw tag memory.
Future<RollProbe> readRoll(TagSession session, {bool backup = false}) async {
  final info = session.tag;
  final type = info.tagType;
  final spec = type == null ? null : getTagTypeSpec(type);
  final knownPages = info.pageCount;
  if (knownPages != null && knownPages < payloadStartPage + payloadPageCount) {
    return RollNotRecognised(
      tr(
        'This tag reports only $knownPages pages, too few to hold a roll payload.',
        '此标签只有 $knownPages 页，无法容纳标签卷数据。',
      ),
    );
  }

  // Some compatible Type 2 tags answer READ but not GET_VERSION. Read-only
  // decoding is still safe: TEA/CRC, geometry and the physical UID below must
  // all match before the payload is accepted. The writer has its own UID check
  // and requires an explicit type before it can use the same reconnect path.

  Uint8List payload;
  try {
    payload = await readPayloadWithDefaultAuth(session);
  } on NfcException catch (e) {
    log.w('could not read the payload: ${e.message}');
    return RollNotRecognised(
      tr(
        'Could not read the payload: ${e.message}. This could be a genuine '
            'NIIMBOT tag with a non-default password or a communication problem. '
            'No password guessing was performed.',
        '无法读取数据：${e.message}。这可能是使用非默认密码的 NIIMBOT 原装标签，也可能是通信问题。未尝试猜测密码。',
      ),
    );
  }

  // decodePayload throws on a bad CRC, which is the format test.
  final NiimbotPayload decoded;
  try {
    decoded = decodePayload(payload);
  } on ArgumentError catch (e) {
    log.i('not a roll tag: ${e.message}');
    return RollNotRecognised(
      tr(
        'The payload is not NIIMBOT roll data (TEA/CRC validation failed).',
        '该数据不是 NIIMBOT 标签卷数据（TEA/CRC 校验失败）。',
      ),
    );
  }

  // The payload must belong to this physical tag. This is what stops a stale
  // roll from being read as if it were freshly written.
  try {
    assertFixedIdentity(decoded.fixed, info.uid);
  } on ArgumentError {
    log.w('payload identity does not match the tag UID');
    return RollNotRecognised(
      tr(
        'The payload carries a different UID, so it belongs to another tag.',
        '数据中的 UID 不同，因此它属于另一张标签。',
      ),
    );
  }

  // A compatible tag can answer READ while GET_VERSION times out. Once the
  // payload and UID have been authenticated by the format checks above, the
  // standard CC page supplies an independent, non-guessed type for a full dump.
  var effectiveType = type;
  var effectiveSpec = spec;
  String? capabilityError;
  if (backup && effectiveType == null) {
    try {
      final cc = await readPagesWithDefaultAuth(session, 3, 1);
      effectiveType = tagTypeFromCapabilityContainer(cc);
      if (effectiveType != null) {
        effectiveSpec = getTagTypeSpec(effectiveType);
        log.i('GET_VERSION unavailable; identified $effectiveType from CC');
      } else {
        capabilityError = tr(
          'The CC page does not contain a supported NTAG21x size.',
          'CC 页不包含受支持的 NTAG21x 容量标识。',
        );
      }
    } on NfcException catch (e) {
      capabilityError = tr(
        'The CC page could not be read: ${e.message}',
        '无法读取 CC 页：${e.message}',
      );
    }
  }

  final RollInfo roll;
  try {
    roll = _rollInfoFromDecoded(
      payload,
      decoded,
      info.uid,
      effectiveType,
      effectiveSpec?.pages ?? info.pageCount ?? 0,
    );
  } on ArgumentError catch (e) {
    log.w('invalid roll parameters: ${e.message}');
    return RollNotRecognised(
      tr(
        'The roll parameters are outside the supported ranges.',
        '标签卷参数超出支持范围。',
      ),
    );
  }
  if (!backup) return RollFound(roll);

  if (roll.pageCount <= 0 || roll.tagType == null) {
    return RollFound(
      roll,
      backupError:
          capabilityError ??
          tr(
            'The tag type is unknown, so a complete backup cannot be read.',
            '标签类型未知，无法读取完整备份。',
          ),
    );
  }

  try {
    final memory = await readPagesWithDefaultAuth(session, 0, roll.pageCount);
    final loaded = decodeRollBackup(memory);
    if (!bytesEqual(loaded.info.uid, info.uid)) {
      throw ArgumentError(
        tr('The full read belongs to a different UID.', '完整读取数据属于另一个 UID。'),
      );
    }
    return RollFound(roll, memory: memory);
  } on NfcException catch (e) {
    log.w('full tag backup failed: ${e.message}');
    return RollFound(roll, backupError: e.message);
  } on ArgumentError catch (e) {
    log.w('full tag backup is invalid: ${e.message}');
    return RollFound(roll, backupError: e.message);
  }
}

/// Validates and decodes a complete raw .bin backup without using NFC.
RollFound decodeRollBackup(Uint8List memory) {
  final bytes = Uint8List.fromList(memory);
  if (!const [180, 540, 924].contains(bytes.length)) {
    throw ArgumentError(
      tr(
        'Backup length must be 180, 540 or 924 bytes; got ${bytes.length}.',
        '备份长度必须为 180、540 或 924 字节，实际为 ${bytes.length} 字节。',
      ),
    );
  }
  final type = tagTypeFromByteLength(bytes.length);
  final ccType = tagTypeFromCapabilityContainer(bytes.sublist(12, 16));
  if (ccType != type) {
    throw ArgumentError(
      tr(
        'The backup CC page does not match its NTAG type and length.',
        '备份 CC 页与 NTAG 类型及文件长度不匹配。',
      ),
    );
  }

  final Uint8List uid;
  try {
    uid = extractUidFromMemory(bytes);
  } on ArgumentError {
    throw ArgumentError(
      tr('The backup has invalid UID check bytes.', '备份中的 UID 校验字节无效。'),
    );
  }

  final payload = Uint8List.fromList(
    bytes.sublist(
      payloadStartPage * 4,
      payloadStartPage * 4 + payloadByteCount,
    ),
  );
  final NiimbotPayload decoded;
  try {
    decoded = decodePayload(payload);
  } on ArgumentError {
    throw ArgumentError(
      tr(
        'The backup is not NIIMBOT roll data (TEA/CRC validation failed).',
        '备份不是 NIIMBOT 标签卷数据（TEA/CRC 校验失败）。',
      ),
    );
  }
  try {
    assertFixedIdentity(decoded.fixed, uid);
  } on ArgumentError {
    throw ArgumentError(
      tr(
        'The backup payload carries a different UID.',
        '备份数据中的 UID 与标签 UID 不一致。',
      ),
    );
  }

  try {
    final info = _rollInfoFromDecoded(
      payload,
      decoded,
      uid,
      type,
      getTagTypeSpec(type).pages,
    );
    return RollFound(info, memory: bytes);
  } on ArgumentError {
    throw ArgumentError(
      tr(
        'The backup roll parameters are outside the supported ranges.',
        '备份中的标签卷参数超出支持范围。',
      ),
    );
  }
}

/// Convenience wrapper: polls for a tag and closes the session afterwards.
Future<RollProbe> scanRoll({bool backup = false}) async {
  TagSession? session;
  try {
    session = await FlutterNfcSession.poll(allowUnknownType: true);
    return await readRoll(session, backup: backup);
  } finally {
    await session?.close();
  }
}

/// Reads a NUL-padded printable field without interpreting adjacent binary
/// customization bytes as text.
String _readAscii(Uint8List fixed, int start, int length) {
  var end = start;
  final limit = start + length;
  while (end < limit && fixed[end] != 0) {
    end++;
  }
  return String.fromCharCodes(fixed.sublist(start, end));
}

Uint8List _readNulTerminatedBytes(Uint8List fixed, int start, int length) {
  var end = start;
  final limit = start + length;
  while (end < limit && fixed[end] != 0) {
    end++;
  }
  return Uint8List.fromList(fixed.sublist(start, end));
}

/// Reads the ribbon color as GBK. Invalid text is represented by an empty name;
/// the UI still shows its original bytes instead of rejecting the whole tag.
String _readGbk(Uint8List fixed, int start, int length) {
  final bytes = _readNulTerminatedBytes(fixed, start, length);
  if (bytes.isEmpty) return '';
  try {
    return gbk.decode(bytes);
  } on FormatException {
    return '';
  }
}
