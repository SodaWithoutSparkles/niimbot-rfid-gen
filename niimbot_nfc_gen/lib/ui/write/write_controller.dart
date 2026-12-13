// Owns the write flow: form state, validation, generation, NFC, report.

import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_nfc_kit/flutter_nfc_kit.dart';

import '../../core/generator.dart';
import '../../core/l10n.dart';
import '../../core/log.dart';
import '../../core/nfc/flutter_nfc_session.dart';
import '../../core/nfc/roll_reader.dart';
import '../../core/nfc/tag_session.dart';
import '../../core/nfc/write_plan.dart';
import '../../core/nfc/write_progress.dart';
import '../../core/nfc/write_runner.dart';

/// An immutable write request. Identity and authentication are captured with
/// the generated plan so later UI edits cannot change an already-confirmed run.
typedef Prepared = ({
  Uint8List memory,
  List<PagePlan> plan,
  String uid,
  TagType tagType,
  List<int> password,
  bool autoTryPasswords,
});

/// The image is bound to the UID entered during preparation. Check the physical
/// target again after polling so presenting another tag cannot overwrite it.
/// Unknown tag types remain allowed only when the user explicitly selected one.
void validateWriteTarget(
  TagInfo actual, {
  required String expectedUid,
  required TagType expectedType,
}) {
  final wantedUid = parseUid(expectedUid);
  if (!bytesEqual(actual.uid, wantedUid)) {
    throw NfcException(
      NfcErrorKind.removed,
      tr(
        'Wrong tag presented: UID ${formatUidBytes(actual.uid)} does not match ${formatUidBytes(wantedUid)}. Nothing was written.',
        '检测到其他标签：UID ${formatUidBytes(actual.uid)} 与 ${formatUidBytes(wantedUid)} 不匹配，未写入任何内容。',
      ),
    );
  }
  final actualType = actual.tagType;
  if (actualType != null && actualType != expectedType) {
    throw NfcException(
      NfcErrorKind.unsupported,
      tr(
        'Tag type mismatch: detected ${trTagType(getTagTypeSpec(actualType).label)}, expected ${trTagType(getTagTypeSpec(expectedType).label)}. Nothing was written.',
        '标签类型不匹配：检测到 ${trTagType(getTagTypeSpec(actualType).label)}，应为 ${trTagType(getTagTypeSpec(expectedType).label)}，未写入任何内容。',
      ),
    );
  }
}

/// One entry in the roll dropdown: the built-in roll profile, a catalogue
/// dimension, or Custom.
class RollPreset {
  final String label;

  /// Null for the roll profile and for Custom.
  final CatalogueEntry? entry;

  final bool isCustom;

  const RollPreset(this.label, {this.entry, this.isCustom = false});
}

/// Custom comes first: it is the entry people reach for when their roll is
/// not in the catalogue, and burying it under 68 presets is hostile.
List<RollPreset> buildPresets() => [
  RollPreset(tr('Custom…', '自定义…'), isCustom: true),
  RollPreset('${rollProfile.displayName} · ${printerProfile.name}'),
  ...catalogue
      .where((e) => e.mediaType == 1)
      .map(
        (e) => RollPreset(
          '${e.widthMm} × ${e.heightMm} mm · ${tr('source', '来源')} ${e.sourceId}',
          entry: e,
        ),
      ),
];

class WriteController extends ChangeNotifier {
  static const defaultPasswordHex = '12345678';

  List<RollPreset> get presets => buildPresets();

  /// Custom is entry 0, and it is the default: most people writing a tag want
  /// their own roll, not the built-in 30307 profile.
  int presetIndex = 0;

  int mediaType = 1;
  int widthMm = 50;
  int heightMm = 30;
  int gapMm = 6;

  /// The largest quantity the tag can carry (a 1.2× usage limit has to fit in
  /// 16 bits), so the default claims a whole roll rather than the 230 labels
  /// of the 30307 profile.
  int nominalQuantity = maxNominalQuantity;
  int density = 7;
  int tailHeight = 0;
  int colorLevel = 2;
  int lightAdmittingLevel = 2;
  late String serial;
  String barcode = '';

  final Random _random;

  TagType tagType = TagType.ntag213;
  String uid = '';

  String passwordHex = defaultPasswordHex;
  bool autoTryPasswords = true;

  bool busy = false;
  bool preparing = false;
  bool nfcAvailable = false;

  Timer? _cooldownTimer;
  DateTime? _cooldownUntil;

  /// Set while a scan is waiting for a tag.
  String? scanning;

  /// Set for anything that is not a field-level problem.
  String? banner;

  WriteReport? report;

  /// Where the write has got to. Null when nothing is running.
  ///
  /// A write is about 70 NFC round trips and one of them can block for ten
  /// seconds waiting for a tag, so this is what keeps the screen honest
  /// instead of showing an indeterminate spinner.
  WriteProgress? progress;

  /// Messages keyed by the generator's own field names, so a FieldError can
  /// be rendered under the field that caused it.
  final Map<String, String> fieldErrors = {};

  WriteController({Random? random}) : _random = random ?? Random.secure() {
    serial = generateRandomSerial(random: _random);
    revalidate();
  }

  @override
  void dispose() {
    _cooldownTimer?.cancel();
    super.dispose();
  }

  bool get isCustom => presets[presetIndex].isCustom;

  bool get isContinuous => mediaType == 3;

  MediaParameters currentParams() => MediaParameters(
    mediaType: mediaType,
    widthMm: widthMm,
    heightMm: heightMm,
    gapMm: gapMm,
    nominalQuantity: nominalQuantity,
    usageLimit: safeUsageLimit(),
    density: density,
    tailHeight: tailHeight,
    colorLevel: colorLevel,
    lightAdmittingLevel: lightAdmittingLevel,
  );

  /// True when the catalogue has no barcode for the current dimensions. This
  /// is advisory: the tag still writes, it just has no catalogue barcode.
  bool get noCatalogueBarcode =>
      barcode.isEmpty && findCatalogueEntry(currentParams()) == null;

  String? errorFor(String field) => fieldErrors[field];

  bool get isScanning => scanning != null;

  /// One shared lock covers every operation and every input that contributes
  /// to a write plan. It also prevents duplicate scans and prepare/write races.
  bool get controlsLocked => busy || preparing || isScanning;

  bool get writeCoolingDown =>
      _cooldownUntil != null && _cooldownUntil!.isAfter(DateTime.now());

  bool get canWrite =>
      !controlsLocked &&
      !writeCoolingDown &&
      fieldErrors.isEmpty &&
      uid.isNotEmpty &&
      banner == null;

  void _clearResultForEdit() {
    report = null;
    _cooldownTimer?.cancel();
    _cooldownTimer = null;
    _cooldownUntil = null;
  }

  void _edited() {
    _clearResultForEdit();
    revalidate();
    notifyListeners();
  }

  @visibleForTesting
  void startResultCooldownForTest() => _startResultCooldown();

  void _startResultCooldown() {
    _cooldownTimer?.cancel();
    _cooldownUntil = DateTime.now().add(const Duration(seconds: 3));
    _cooldownTimer = Timer(const Duration(seconds: 3), () {
      _cooldownUntil = null;
      _cooldownTimer = null;
      notifyListeners();
    });
  }

  Future<void> refreshAvailability() async {
    final availability = await FlutterNfcKit.nfcAvailability;
    nfcAvailable = availability == NFCAvailability.available;
    notifyListeners();
  }

  int _rollRevision = 0;

  /// Reloads initialValue-based form fields after a preset or scan replaces
  /// the whole roll, including when the preset index itself did not change.
  int get rollRevision => _rollRevision;

  void selectPreset(int index) {
    _rollRevision++;
    presetIndex = index;
    final entry = presets[index].entry;
    if (!presets[index].isCustom) {
      final physical = rollProfile.physical;
      mediaType = entry?.mediaType ?? 1;
      widthMm = entry?.widthMm ?? physical.widthMm;
      heightMm = entry?.heightMm ?? physical.heightMm;
      // The catalogue only knows the label size. Gap and quantity come from
      // the roll profile the payload template was built around.
      gapMm = physical.gapMm;
      nominalQuantity = physical.nominalQuantity;
      // Presets describe the roll geometry, not the label surface. Start with
      // the verified white-label values; the extended fields remain visible
      // and editable so black-label users can choose 10 / 6 / 5 instead.
      density = 10;
      tailHeight = 0;
      colorLevel = 1;
      lightAdmittingLevel = 3;
    }
    _edited();
  }

  void setMediaType(int value) {
    _rollRevision++;
    mediaType = value;
    // The generator zeroes length and gap for continuous media, so the form
    // must show that rather than a stale value.
    if (value == 3) {
      heightMm = 0;
      gapMm = 0;
    }
    _edited();
  }

  /// Sets one custom field. An unparseable value becomes -1 so the
  /// generator's own range check produces the message.
  void setField(String key, String raw) {
    final value = int.tryParse(raw.trim()) ?? -1;
    switch (key) {
      case 'widthMm':
        widthMm = value;
      case 'heightMm':
        heightMm = value;
      case 'gapMm':
        gapMm = value;
      case 'nominalQuantity':
        nominalQuantity = value;
      case 'density':
        density = value;
      case 'tailHeight':
        tailHeight = value;
      case 'colorLevel':
        colorLevel = value;
      case 'lightAdmittingLevel':
        lightAdmittingLevel = value;
    }
    _edited();
  }

  void setSerial(String value) {
    serial = value.trim();
    _edited();
  }

  /// Regenerates only the twelve decimal placeholder digits. The observed
  /// four-character prefix is preserved and scanned values are never replaced
  /// unless the user explicitly presses this button.
  void randomizeSerial() {
    _rollRevision++;
    serial = generateRandomSerial(current: serial, random: _random);
    _edited();
  }

  void setBarcode(String value) {
    barcode = value.trim();
    _edited();
  }

  int _tagTypeRevision = 0;
  int get tagTypeRevision => _tagTypeRevision;

  void setTagType(TagType value) {
    tagType = value;
    _clearResultForEdit();
    notifyListeners();
  }

  void applyScannedTagType(TagType value) {
    _tagTypeRevision++;
    setTagType(value);
  }

  void setUid(String value) {
    uid = value.trim();
    _edited();
  }

  int _uidRevision = 0;

  /// Bumped when the UID is filled by a scan rather than typed.
  ///
  /// The field is a TextFormField with an initialValue, and Flutter only reads
  /// that once when the field state is created. Without re-keying, a scanned
  /// UID lands in the controller but the box on screen stays empty.
  int get uidRevision => _uidRevision;

  void applyScannedUid(String value) {
    _uidRevision++;
    setUid(value);
  }

  /// Replaces the editable roll with the values decoded from the physical tag.
  /// Custom mode keeps every scanned field visible and editable. The catalogue
  /// barcode is copied explicitly, including an empty value, so generation does
  /// not silently substitute a different code for unusual dimensions.
  void applyScannedRoll(RollInfo info) {
    if (info.isRibbon) {
      // Ribbons are decoder/backup-only. Keep any existing paper parameters
      // intact and never import mediaType 6 or its zero length into the writer.
      revalidate();
      banner = tr(
        'Ribbon detected. Open Decoder to read or back it up; the writer supports label paper only.',
        '检测到色带，请前往读取与解析查看和备份；制作与写入仅支持标签纸。',
      );
      notifyListeners();
      return;
    }
    _rollRevision++;
    presetIndex = 0;
    mediaType = info.mediaType;
    widthMm = info.widthMm;
    heightMm = info.heightMm;
    gapMm = info.gapMm;
    nominalQuantity = info.nominalQuantity;
    density = info.density;
    tailHeight = info.tailHeight;
    colorLevel = info.colorLevel;
    lightAdmittingLevel = info.lightAdmittingLevel;
    serial = info.serial;
    barcode = info.barcode;
    applyScannedUid(bytesToHex(info.uid).toUpperCase());
    final scannedType = info.tagType;
    if (scannedType != null) applyScannedTagType(scannedType);
    _edited();
  }

  void setPassword(String value) {
    passwordHex = value.trim();
    _edited();
  }

  int _passwordRevision = 0;

  /// Bumped when the password is set from outside the field, so the field
  /// reloads what it displays. Typing does not bump it, because that would
  /// reset the cursor on every keystroke.
  int get passwordRevision => _passwordRevision;

  /// Sets the password from a quick-pick chip.
  void applyPassword(String value) {
    _passwordRevision++;
    setPassword(value);
  }

  void setAutoTry(bool value) {
    autoTryPasswords = value;
    _clearResultForEdit();
    notifyListeners();
  }

  void clearBanner() {
    if (banner == null) return;
    banner = null;
    notifyListeners();
  }

  /// Rebuilds validation messages after the UI language changes. Field errors
  /// are stored as display strings, so merely rebuilding the widgets would
  /// otherwise leave messages from the previous locale on screen.
  void refreshLocalization() {
    revalidate();
    notifyListeners();
  }

  /// Runs the generator's own validators. Never throws: every problem
  /// becomes an inline message under the field that caused it.
  void revalidate() {
    fieldErrors.clear();
    banner = null;

    safeUsageLimit();
    try {
      validateParameters(currentParams());
    } on FieldError catch (e) {
      fieldErrors[e.field] = e.message;
    }

    if (uid.isEmpty) {
      fieldErrors['uid'] = tr(
        'Scan the physical tag to fill its UID.',
        '请扫描实体标签以读取 UID。',
      );
    } else {
      try {
        parseUid(uid);
      } on ArgumentError {
        fieldErrors['uid'] = tr(
          'Enter 14 hexadecimal characters.',
          '请输入 14 个十六进制字符。',
        );
      }
    }

    if (serial.isEmpty ||
        serial.length > 16 ||
        serial.codeUnits.any((c) => c < 0x20 || c > 0x7e)) {
      fieldErrors['serial'] = tr(
        'Use 1..16 printable ASCII characters.',
        '请输入 1–16 个可打印 ASCII 字符。',
      );
    }
    if (barcode.isNotEmpty && !RegExp(r'^[0-9]{1,15}$').hasMatch(barcode)) {
      fieldErrors['barcode'] = tr(
        'Use 1..15 digits, or leave blank for catalogue auto-fill.',
        '请输入 1–15 位数字，或留空以自动使用目录条码。',
      );
    }

    if (passwordHex.isNotEmpty) {
      final normalized = normalisePassword(passwordHex);
      if (!RegExp(r'^[0-9A-Fa-f\s:-]+$').hasMatch(passwordHex) ||
          normalized.length != 8) {
        fieldErrors['password'] = tr(
          'Password must be 8 hexadecimal digits.',
          '密码必须是 8 位十六进制字符。',
        );
      }
    }
  }

  /// Usage limit is derived, so a bad quantity surfaces as a quantity error.
  int safeUsageLimit() {
    try {
      return computeUsageLimit(nominalQuantity);
    } on FieldError catch (e) {
      fieldErrors[e.field] = e.message;
      return 0;
    }
  }

  static String normalisePassword(String input) =>
      input.replaceAll(RegExp(r'[\s:-]'), '');

  List<int> get passwordBytes {
    if (passwordHex.isEmpty) return const [];
    return hexToBytes(normalisePassword(passwordHex));
  }

  /// Scans the identity and, when possible, decodes the complete editable roll.
  /// A non-NIIMBOT tag still supplies its UID and detected type; no write is
  /// performed during scanning and only the verified default password is tried.
  Future<void> scan() async {
    if (controlsLocked) return;
    _clearResultForEdit();
    scanning = tr('Waiting for a tag…', '正在等待标签…');
    notifyListeners();

    TagSession? session;
    try {
      session = await FlutterNfcSession.poll(allowUnknownType: true);
      applyScannedUid(bytesToHex(session.tag.uid).toUpperCase());
      final scanned = session.tag.tagType;
      if (scanned != null) applyScannedTagType(scanned);

      scanning = tr('Reading roll parameters…', '正在读取标签卷参数…');
      notifyListeners();
      final probe = await readRoll(session);
      switch (probe) {
        case RollFound():
          applyScannedRoll(probe.info);
        case RollNotRecognised():
          revalidate();
          banner = tr(
            'UID and tag type were filled in, but roll parameters could not be decoded. ${probe.reason}',
            '已填入 UID 和标签类型，但无法解析标签卷参数。${probe.reason}',
          );
      }
    } on NfcException catch (e) {
      banner = switch (e.kind) {
        NfcErrorKind.timeout => tr('No tag was presented.', '未检测到标签。'),
        NfcErrorKind.unavailable => tr(
          'This device has no NFC adapter.',
          '此设备没有 NFC 适配器。',
        ),
        _ => e.message,
      };
    } catch (error) {
      log.e('scan failed unexpectedly: $error');
      banner = tr(
        'The scan could not be completed. Check NFC and try again.',
        '扫描无法完成，请检查 NFC 后重试。',
      );
    } finally {
      scanning = null;
      await session?.close();
      notifyListeners();
    }
  }

  /// Generates the image and the page plan without touching the tag.
  ///
  /// Returns null when the input is bad; the reason is in [fieldErrors] or
  /// [banner].
  Future<Prepared?> prepare() async {
    if (controlsLocked) return null;
    preparing = true;
    notifyListeners();
    try {
      banner = null;
      revalidate();
      if (fieldErrors.isNotEmpty) return null;

      final generated = await generateTagFile(
        GenerateInput(
          mediaType: mediaType,
          widthMm: widthMm,
          heightMm: heightMm,
          gapMm: gapMm,
          nominalQuantity: nominalQuantity,
          uid: uid,
          tagType: tagType,
          serial: serial,
          barcode: barcode.isEmpty ? null : barcode,
          density: density,
          tailHeight: tailHeight,
          colorLevel: colorLevel,
          lightAdmittingLevel: lightAdmittingLevel,
        ),
      );
      return (
        memory: generated.bytes,
        plan: buildWritePlan(generated.bytes, tagType),
        uid: uid,
        tagType: tagType,
        password: List<int>.unmodifiable(passwordBytes),
        autoTryPasswords: autoTryPasswords,
      );
    } on FieldError catch (e) {
      fieldErrors[e.field] = e.message;
      return null;
    } on ArgumentError catch (e) {
      banner = e.message.toString();
      return null;
    } catch (error) {
      log.e('write preparation failed unexpectedly: $error');
      banner = tr(
        'Could not prepare the tag image. Review the parameters and try again.',
        '无法生成标签数据，请检查参数后重试。',
      );
      return null;
    } finally {
      preparing = false;
      notifyListeners();
    }
  }

  /// Polls for a tag and runs the write. The caller confirms the plan first.
  ///
  /// [progress] is updated throughout, because a write is dozens of NFC round
  /// trips and one of them can block waiting for the tag. Passing [prepared]
  /// binds the run to the exact identity and password confirmed by the user.
  Future<WriteReport> writePlan(
    List<PagePlan> plan, {
    Prepared? prepared,
  }) async {
    if (controlsLocked) {
      return WriteReport(
        outcomes: const [],
        warnings: const [],
        fatalError: tr(
          'Another NFC operation is already running.',
          '另一个 NFC 操作正在进行。',
        ),
      );
    }
    busy = true;
    _clearResultForEdit();
    progress = WriteProgress(
      WritePhase.connecting,
      0,
      1,
      tr('Waiting for a tag…', '正在等待标签…'),
    );
    notifyListeners();

    final targetUid = prepared?.uid ?? uid;
    final targetType = prepared?.tagType ?? tagType;
    final targetPassword = prepared?.password ?? passwordBytes;
    final targetAutoTry = prepared?.autoTryPasswords ?? autoTryPasswords;

    TagSession? session;
    try {
      // A transient GET_VERSION failure needs the same reselect as the reader.
      // The explicit form selection remains the fallback type, while the
      // physical UID is still checked before WriteRunner can issue any WRITE.
      session = await FlutterNfcSession.poll(allowUnknownType: true);
      validateWriteTarget(
        session.tag,
        expectedUid: targetUid,
        expectedType: targetType,
      );
      final result = await WriteRunner.run(
        session,
        plan,
        password: targetPassword,
        autoTryKnownPasswords: targetAutoTry,
        type: targetType,
        onProgress: (value) {
          progress = value;
          notifyListeners();
        },
      );
      report = result;
      return result;
    } on NfcException catch (e) {
      final failure = WriteReport(
        outcomes: const [],
        warnings: const [],
        fatalError: e.message,
      );
      report = failure;
      return failure;
    } catch (error) {
      log.e('write failed unexpectedly: $error');
      final failure = WriteReport(
        outcomes: const [],
        warnings: const [],
        fatalError: tr(
          'The write stopped unexpectedly. No further pages were attempted; read the tag before retrying.',
          '写入意外停止，未继续尝试后续页面。重试前请先读取标签。',
        ),
      );
      report = failure;
      return failure;
    } finally {
      try {
        await session?.close();
      } finally {
        progress = null;
        busy = false;
        if (report != null) _startResultCooldown();
        notifyListeners();
      }
    }
  }

  /// Prepare, write and publish, with no confirm step. Used by tests.
  Future<WriteReport> write() async {
    final prepared = await prepare();
    if (prepared == null) {
      return const WriteReport(outcomes: [], warnings: []);
    }
    return writePlan(prepared.plan, prepared: prepared);
  }
}
