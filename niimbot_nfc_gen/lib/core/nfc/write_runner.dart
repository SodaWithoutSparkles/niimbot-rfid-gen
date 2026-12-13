// Authenticate, write, verify. The only file that drives a live tag.
//
// Two rules shape everything here:
//
//   * A NAK on a later page becomes a warning and the run continues after
//     reselecting the tag. Access configuration determines whether password
//     and PACK pages accept writes; the app never assumes they will reject.
//     Only [WriteReport.fatalError] makes the whole run unsuccessful.
//   * Wrong passwords can exhaust a tag's configurable authentication-attempt
//     limit and block further authentication. So we never guess a password
//     until the tag has actually refused a write, and every candidate is tried
//     at most once per tag.

import 'dart:typed_data';

import '../generator/bytes.dart';
import '../generator/export.dart';
import '../log.dart';
import '../l10n.dart';
import 'commands.dart';
import 'lock_guard.dart';
import 'tag_session.dart';
import 'write_plan.dart';
import 'write_progress.dart';

/// Tried after the entered password when auto-try is on, in this order.
///
/// FFFFFFFF is first because it is the NXP factory default. Automatic attempts
/// can be disabled; the entered password is always considered first.
const List<String> knownPasswordHex = ['FFFFFFFF', '12345678', '00000000'];

enum PageStatus {
  /// Written and confirmed by a read-back.
  written,

  /// The tag rejected the write. Expected for the password and pack pages.
  failed,

  /// Never attempted, because the run stopped first.
  notWritten,

  /// Written, but the read-back did not confirm it.
  mismatched,
}

class PageOutcome {
  final int page;
  final PageStatus status;

  /// The user-facing warning for this page, verbatim. Null when there is none.
  final String? warning;

  const PageOutcome({required this.page, required this.status, this.warning});
}

class WriteReport {
  final List<PageOutcome> outcomes;
  final List<String> warnings;

  /// Set only when the run could not continue at all. A report with warnings
  /// and no fatal error is a success.
  final String? fatalError;

  /// Language-neutral page ranges captured when the permanent lock-bit guard
  /// stops the plan before any WRITE. The view localises the explanation.
  final String? permanentLockPages;

  const WriteReport({
    required this.outcomes,
    required this.warnings,
    this.fatalError,
    this.permanentLockPages,
  });

  /// An expected protection outcome, not a communication or operation failure.
  bool get permanentLockProtection => permanentLockPages != null;

  /// The run reached the end. This does not mean every page was written.
  bool get isSuccess => fatalError == null;

  bool get hasWarnings =>
      warnings.isNotEmpty || failedCount > 0 || mismatchedCount > 0;

  bool get isFullyWritten => isSuccess && !hasWarnings;

  int get writtenCount =>
      outcomes.where((o) => o.status == PageStatus.written).length;

  int get failedCount => outcomes
      .where(
        (o) =>
            o.status == PageStatus.failed || o.status == PageStatus.notWritten,
      )
      .length;

  int get mismatchedCount =>
      outcomes.where((o) => o.status == PageStatus.mismatched).length;
}

/// What the pre-flight settled before the main loop starts.
class _Gate {
  /// How the probe page turned out.
  final PageStatus probeStatus;

  /// First page the main loop still has to write. The probe is page 0, so this
  /// is always 1.
  final int nextIndex;

  /// The password that authenticated, kept so a revive can re-authenticate.
  /// Null when the tag needed no password.
  final List<int>? unlocked;

  /// Set when the probe page could not be written at all.
  final String? fatal;

  const _Gate(this.probeStatus, this.nextIndex, this.unlocked, this.fatal);
}

/// Counts round trips across the whole run and emits a [WriteProgress].
class _Preflight {
  final List<int>? unlocked;
  final String? fatal;
  final String? lockedPages;

  const _Preflight(this.unlocked, this.fatal, {this.lockedPages});
}

class _Progress {
  final ProgressCallback? _callback;
  int done = 0;
  int total;

  _Progress(this._callback, this.total);

  void emit(WritePhase phase, String message) {
    _callback?.call(WriteProgress(phase, done, total, message));
  }

  void step(WritePhase phase, String message) {
    done++;
    emit(phase, message);
  }
}

class WriteRunner {
  /// How many times a dead session may be brought back before the run stops.
  static const int maxRevives = 2;

  /// Used when the probe page cannot be written even after authenticating.
  static String get earlyAbortMessage => tr(
    'The tag rejected the first write. Authentication failed, or the tag is read-only or incompatible.',
    '标签拒绝了第一页写入。可能是认证失败，也可能是标签只读或不兼容。',
  );

  static Future<WriteReport> run(
    TagSession session,
    List<PagePlan> plan, {
    List<int> password = const [],
    bool autoTryKnownPasswords = true,
    TagType type = TagType.ntag213,
    ProgressCallback? onProgress,
  }) async {
    // A listener that throws must never abort a write that is half done.
    void safeEmit(WriteProgress value) {
      try {
        onProgress?.call(value);
      } catch (e) {
        log.w('progress listener threw, ignoring: $e');
      }
    }

    if (plan.isEmpty) {
      return const WriteReport(outcomes: [], warnings: []);
    }

    // Two lock-page reads + connecting (1) + one write and one verification
    // read per page. Authentication and revives are bounded and rare, so they
    // do not add their own steps.
    final progress = _Progress(safeEmit, 3 + plan.length * 2);

    progress.emit(
      WritePhase.probing,
      tr('Checking permanent lock bits…', '正在检查永久锁定位…'),
    );

    // Genuine rolls can have only a subset of payload pages writable. Check
    // every target against both lock pages before the first WRITE, otherwise
    // an unlocked page 5 could be changed before page 7 turns out to be locked.
    final preflight = await _checkLockBits(
      session,
      plan,
      type,
      password,
      autoTryKnownPasswords,
      progress,
    );
    if (preflight.fatal != null) {
      final fatal = preflight.fatal!;
      log.w('write preflight stopped before any WRITE: $fatal');
      progress.done = progress.total;
      progress.emit(WritePhase.done, tr('Done', '完成'));
      return WriteReport(
        outcomes: [
          for (final entry in plan)
            PageOutcome(
              page: entry.page,
              status: PageStatus.notWritten,
              warning: tr(
                'page ${entry.page} was not written; its original bytes were kept',
                '第 ${entry.page} 页未写入，原字节保持不变',
              ),
            ),
        ],
        warnings: const [],
        fatalError: fatal,
        permanentLockPages: preflight.lockedPages,
      );
    }

    progress.emit(
      WritePhase.probing,
      tr('Checking whether the tag accepts writes…', '正在检查标签是否允许写入…'),
    );

    // Get in before writing anything else. See _openTheTag.
    final gate = await _openTheTag(
      session,
      plan,
      password,
      autoTryKnownPasswords,
      progress,
      alreadyUnlocked: preflight.unlocked,
    );

    // The probe page counts as one write step.
    progress.done = gate.nextIndex + 1;

    final outcomes = <PageOutcome>[
      PageOutcome(
        page: plan.first.page,
        status: gate.probeStatus,
        warning: gate.probeStatus == PageStatus.failed
            ? _rejectedWarning(plan.first.page)
            : null,
      ),
    ];

    final unlocked = gate.unlocked;
    var revivesLeft = maxRevives;
    String? fatal = gate.fatal;

    for (var index = gate.nextIndex; index < plan.length; index++) {
      final entry = plan[index];

      progress.emit(
        WritePhase.writing,
        tr(
          'Writing page ${index + 1} of ${plan.length}…',
          '正在写入第 ${index + 1}/${plan.length} 页…',
        ),
      );

      if (fatal != null) {
        outcomes.add(
          PageOutcome(
            page: entry.page,
            status: PageStatus.notWritten,
            warning: tr(
              'page ${entry.page} was not written; its original bytes were kept',
              '第 ${entry.page} 页未写入，原字节保持不变',
            ),
          ),
        );
        progress.done++;
        continue;
      }

      final failure = await _tryWrite(session, entry);
      progress.done++;

      if (failure == null) {
        outcomes.add(PageOutcome(page: entry.page, status: PageStatus.written));
        continue;
      }

      if (failure.kind != NfcErrorKind.comms) {
        // The tag is gone, or the hardware cannot do this. Nothing to continue.
        fatal = _fatalFor(failure);
        outcomes.add(
          PageOutcome(
            page: entry.page,
            status: PageStatus.failed,
            warning: tr(
              'page ${entry.page} could not be written (${failure.kind.name})',
              '第 ${entry.page} 页写入失败（${failure.kind.name}）',
            ),
          ),
        );
        continue;
      }

      // A NAK on a later page. Record it honestly and reselect before continuing.
      outcomes.add(_rejected(entry, failure));

      if (index + 1 >= plan.length) {
        break; // nothing left to save, do not revive
      }
      if (revivesLeft <= 0) {
        fatal = tr(
          'The tag stopped responding and could not be revived.',
          '标签停止响应，无法重新连接。',
        );
        continue;
      }

      // A NAK leaves the tag IDLE; the session has to come back before the
      // remaining pages can be attempted at all. So does an authentication.
      revivesLeft--;
      log.i(
        'reviving before the remaining pages '
        '(${maxRevives - revivesLeft}/$maxRevives)',
      );
      progress.emit(
        WritePhase.reviving,
        tr(
          'Tag went idle — hold it against the phone…',
          '标签已进入空闲状态，请保持标签贴合手机…',
        ),
      );
      try {
        await session.revive();
        if (unlocked != null && !await _pwdAuth(session, unlocked)) {
          log.w('re-auth after revive failed; stopping remaining writes');
          fatal = tr(
            'Authentication failed after reconnecting; remaining pages were not written.',
            '重新连接后认证失败，其余页面未写入。',
          );
        }
      } on NfcException catch (e) {
        log.w('revive failed: $e');
        fatal = tr(
          'Lost contact with the tag: ${e.message}',
          '与标签失去连接：${e.message}',
        );
      }
    }

    progress.emit(
      WritePhase.verifying,
      tr(
        'Reading back to confirm (1 of ${outcomes.length})…',
        '正在回读验证（1/${outcomes.length}）…',
      ),
    );
    final verified = await _verify(session, plan, outcomes, progress, type);
    progress.done = progress.total;
    progress.emit(WritePhase.done, tr('Done', '完成'));

    final warnings = verified
        .map((o) => o.warning)
        .whereType<String>()
        .toList();

    log.i(
      'write result: ${verified.length} pages, '
      '${verified.where((o) => o.status == PageStatus.written).length} written, '
      '${warnings.length} warning(s), fatal=${fatal ?? 'none'}',
    );

    return WriteReport(
      outcomes: verified,
      warnings: warnings,
      fatalError: fatal,
    );
  }

  static String _rejectedWarning(int page) => tr(
    'page $page was rejected; its original bytes were kept',
    '第 $page 页被标签拒绝，原字节保持不变',
  );

  static PageOutcome _rejected(PagePlan entry, NfcException failure) {
    log.w('page ${entry.page} rejected: ${failure.message}');
    return PageOutcome(
      page: entry.page,
      status: PageStatus.failed,
      warning: _rejectedWarning(entry.page),
    );
  }

  static Future<_Preflight> _checkLockBits(
    TagSession session,
    List<PagePlan> plan,
    TagType type,
    List<int> password,
    bool autoTry,
    _Progress progress,
  ) async {
    List<List<int>> lockPages;
    List<int>? unlocked;

    try {
      lockPages = await _readLockPages(session, type);
    } on NfcException catch (direct) {
      if (direct.kind != NfcErrorKind.comms) {
        return _Preflight(null, _fatalFor(direct));
      }

      // PROT=1 also protects the dynamic lock page from READ. Reselect after
      // the NAK, then authenticate before checking it. No WRITE has happened.
      log.i('lock-page READ refused; reviving before PWD_AUTH');
      try {
        await session.revive();
      } on NfcException catch (e) {
        return _Preflight(null, _fatalFor(e));
      }

      final candidates = _candidates(password, autoTry);
      for (var i = 0; i < candidates.length; i++) {
        if (i > 0) {
          try {
            await session.revive();
          } on NfcException catch (e) {
            return _Preflight(null, _fatalFor(e));
          }
        }
        progress.emit(
          WritePhase.authenticating,
          tr(
            'Trying passwords (${i + 1} of ${candidates.length})…',
            '正在尝试密码（${i + 1}/${candidates.length}）…',
          ),
        );
        if (await _pwdAuth(session, candidates[i])) {
          unlocked = candidates[i];
          log.i('PWD_AUTH accepted for lock-bit preflight');
          break;
        }
        log.i('lock-bit preflight PWD_AUTH rejected');
      }

      if (unlocked == null) {
        return _Preflight(
          null,
          tr(
            'Could not authenticate to read the permanent lock bits. Nothing was written.',
            '无法通过认证读取永久锁定位，未写入任何内容。',
          ),
        );
      }

      try {
        lockPages = await _readLockPages(session, type);
      } on NfcException catch (e) {
        return _Preflight(null, _fatalFor(e));
      }
    }

    final locked = findLockedPages(
      plan.map((entry) => entry.page),
      type,
      lockPages[0],
      lockPages[1],
    );
    if (locked.isNotEmpty) {
      return _Preflight(
        unlocked,
        tr(
          'Target pages are permanently locked by the chip: ${_formatPages(locked)}. Nothing was written. This hardware restriction cannot be bypassed by disabling software protection. Use an unlocked blank NTAG.',
          '目标页面已被芯片永久锁定：${_formatPages(locked)}，未写入任何内容。这是硬件限制，关闭软件保护也无法绕过。请使用未锁定的空白 NTAG 标签。',
        ),
        lockedPages: _formatPages(locked),
      );
    }
    return _Preflight(unlocked, null);
  }

  static Future<List<List<int>>> _readLockPages(
    TagSession session,
    TagType type,
  ) async {
    final dynamicLockPage = getTagTypeSpec(type).configPage - 1;
    final staticPage = await session.transceive(cmdReadPage(2));
    final dynamicPage = await session.transceive(cmdReadPage(dynamicLockPage));
    if (staticPage.length < 4 || dynamicPage.length < 4) {
      throw NfcException(
        NfcErrorKind.comms,
        tr(
          'A lock-page read returned fewer than four bytes.',
          '锁定位页面读取结果不足 4 字节。',
        ),
      );
    }
    return [staticPage, dynamicPage];
  }

  static String _formatPages(List<int> pages) {
    final ranges = <String>[];
    var start = pages.first;
    var end = start;
    for (final page in pages.skip(1)) {
      if (page == end + 1) {
        end = page;
        continue;
      }
      ranges.add(start == end ? '$start' : '$start–$end');
      start = end = page;
    }
    ranges.add(start == end ? '$start' : '$start–$end');
    return ranges.join(', ');
  }

  /// Works out how to get into the tag, using the first page as the probe.
  ///
  /// The order matters. A refused WRITE costs no authentication attempt, but
  /// a refused PWD_AUTH increments the tag's finite failure counter and can
  /// block later authentication. So we first try the probe page with no
  /// password at all:
  ///
  ///  * most tags are unprotected, so this succeeds immediately and we spend no
  ///    authentication attempts whatsoever;
  ///  * only when the write is refused do we start guessing passwords, and each
  ///    candidate is confirmed by re-probing that same single page rather than
  ///    by starting the whole 34-page write.
  ///
  /// The probe page is genuinely written, so the main loop resumes after it.
  static Future<_Gate> _openTheTag(
    TagSession session,
    List<PagePlan> plan,
    List<int> password,
    bool autoTry,
    _Progress progress, {
    List<int>? alreadyUnlocked,
  }) async {
    final probe = plan.first;

    final direct = await _tryWrite(session, probe);
    if (direct == null) {
      log.i(
        alreadyUnlocked == null
            ? 'page ${probe.page} accepted an unauthenticated write'
            : 'page ${probe.page} accepted after lock-bit authentication',
      );
      return _Gate(PageStatus.written, 1, alreadyUnlocked, null);
    }

    // A failed preflight authentication was already accounted for. Do not spend
    // a second attempt on the same password when the probe itself is refused.
    if (alreadyUnlocked != null) {
      return _Gate(PageStatus.failed, 1, alreadyUnlocked, earlyAbortMessage);
    }

    // A NAK could mean the tag is protected. Anything else means the tag is
    // gone or the hardware cannot do this, and guessing a password would only
    // turn a clear diagnosis into a misleading one.
    if (direct.kind != NfcErrorKind.comms) {
      return _Gate(PageStatus.failed, 1, null, _fatalFor(direct));
    }

    log.i(
      'page ${probe.page} refused an unauthenticated write: '
      '${direct.message}',
    );

    // The tag is protected, or refuses writes outright. A WRITE/PWD_AUTH NAK
    // can leave an NTAG21x in IDLE, so every attempt needs a fresh selection.
    // Reselecting also resets authentication; never reuse a previous session.
    final candidates = _candidates(password, autoTry);
    for (var i = 0; i < candidates.length; i++) {
      final candidate = candidates[i];
      try {
        await session.revive();
      } on NfcException catch (e) {
        return _Gate(PageStatus.failed, 1, null, _fatalFor(e));
      }
      progress.emit(
        WritePhase.authenticating,
        tr(
          'Trying passwords (${i + 1} of ${candidates.length})…',
          '正在尝试密码（${i + 1}/${candidates.length}）…',
        ),
      );
      if (!await _pwdAuth(session, candidate)) {
        log.i('PWD_AUTH rejected ${formatHex(candidate)}');
        continue;
      }

      log.i('PWD_AUTH accepted ${formatHex(candidate)}, re-probing');
      final afterAuth = await _tryWrite(session, probe);
      if (afterAuth == null) {
        log.i('page ${probe.page} accepted after authenticating');
        return _Gate(PageStatus.written, 1, candidate, null);
      }
      log.w(
        'page ${probe.page} still refused after authenticating: '
        '${afterAuth.message}',
      );
    }

    return _Gate(PageStatus.failed, 1, null, earlyAbortMessage);
  }

  /// Writes one page. Never throws: the caller gets null on success.
  static Future<NfcException?> _tryWrite(
    TagSession session,
    PagePlan entry,
  ) async {
    try {
      if (!entry.isFull) {
        final current = await session.transceive(cmdReadPage(entry.page));
        if (current.length < 4) {
          return NfcException(
            NfcErrorKind.comms,
            'page ${entry.page} read back only ${current.length} bytes',
          );
        }
        final response = await session.transceive(
          cmdWritePage(entry.page, entry.apply(current)),
        );
        if (!isAck(response)) {
          return NfcException(NfcErrorKind.comms, describeAck(response));
        }
      } else {
        final response = await session.transceive(
          cmdWritePage(entry.page, entry.value),
        );
        if (!isAck(response)) {
          return NfcException(NfcErrorKind.comms, describeAck(response));
        }
      }
      return null;
    } on NfcException catch (e) {
      return e;
    }
  }

  /// Re-reads every written page and compares only the masked bytes.
  ///
  /// [outcomes] is positionally aligned with [plan].
  static Future<List<PageOutcome>> _verify(
    TagSession session,
    List<PagePlan> plan,
    List<PageOutcome> outcomes,
    _Progress progress,
    TagType type,
  ) async {
    final results = <PageOutcome>[];
    var sessionIsGone = false;

    for (var index = 0; index < outcomes.length; index++) {
      final outcome = outcomes[index];
      final entry = plan[index];

      progress.emit(
        WritePhase.verifying,
        tr(
          'Reading back to confirm (${index + 1} of ${outcomes.length})…',
          '正在回读验证（${index + 1}/${outcomes.length}）…',
        ),
      );

      if (outcome.status != PageStatus.written) {
        results.add(outcome);
        progress.done++;
        continue;
      }

      if (sessionIsGone) {
        results.add(_unverified(entry.page));
        progress.done++;
        continue;
      }

      Uint8List current;
      try {
        current = await session.transceive(cmdReadPage(entry.page));
      } on NfcException catch (e) {
        if (e.kind != NfcErrorKind.comms) sessionIsGone = true;
        log.w('page ${entry.page} could not be verified: ${e.message}');
        results.add(_unverified(entry.page));
        progress.done++;
        continue;
      }

      if (current.length < 4) {
        results.add(_unverified(entry.page));
        progress.done++;
        continue;
      }

      final wrong = [
        for (var i = 0; i < 4; i++)
          if ((current[i] ^ entry.value[i]) & entry.mask[i] != 0) i,
      ];
      if (wrong.isEmpty) {
        results.add(outcome);
      } else {
        log.w(
          'data mismatch in page ${entry.page}: bytes $wrong are '
          '${formatHex(current)} on the tag, expected ${formatHex(entry.value)}',
        );
        results.add(
          PageOutcome(
            page: entry.page,
            status: PageStatus.mismatched,
            warning: tr(
              'data mismatch in page ${entry.page}',
              '第 ${entry.page} 页数据不匹配',
            ),
          ),
        );
      }
      progress.done++;
    }

    await _verifyHiddenPasswordAndPack(session, plan, results, type);
    return results;
  }

  /// Genuine NTAG21x chips can hide both PWD and PACK from an ordinary READ.
  /// A successful WRITE followed by zero readback therefore does not prove a
  /// mismatch. If either page could not be confirmed, authenticate once with
  /// the password and PACK that the plan actually wrote. One PWD_AUTH response
  /// verifies both values without guessing or spending a list of passwords.
  static Future<void> _verifyHiddenPasswordAndPack(
    TagSession session,
    List<PagePlan> plan,
    List<PageOutcome> results,
    TagType type,
  ) async {
    final spec = getTagTypeSpec(type);
    final passwordIndex = plan.indexWhere(
      (entry) => entry.page == spec.passwordPage,
    );
    final packIndex = plan.indexWhere((entry) => entry.page == spec.packPage);
    if (passwordIndex < 0 || packIndex < 0) return;
    if (results[passwordIndex].status != PageStatus.mismatched &&
        results[packIndex].status != PageStatus.mismatched) {
      return;
    }

    final passwordPlan = plan[passwordIndex];
    final packPlan = plan[packIndex];
    if (!passwordPlan.mask.every((mask) => mask == 0xff) ||
        packPlan.mask[0] != 0xff ||
        packPlan.mask[1] != 0xff) {
      return;
    }

    try {
      final response = await session.transceive(cmdPwdAuth(passwordPlan.value));
      final confirmed = isExpectedPack(response, packPlan.value.sublist(0, 2));
      if (!confirmed) {
        log.w('password/PACK verification returned a mismatched PACK');
        return;
      }
      log.i('password/PACK verified by PWD_AUTH with the written values');
      for (final index in [passwordIndex, packIndex]) {
        if (results[index].status == PageStatus.mismatched) {
          results[index] = PageOutcome(
            page: plan[index].page,
            status: PageStatus.written,
          );
        }
      }
    } on NfcException catch (e) {
      log.w('password/PACK verification by PWD_AUTH failed: ${e.message}');
    }
  }

  static PageOutcome _unverified(int page) => PageOutcome(
    page: page,
    status: PageStatus.mismatched,
    warning: tr('page $page could not be verified', '第 $page 页无法验证'),
  );

  static String _fatalFor(NfcException failure) => switch (failure.kind) {
    NfcErrorKind.removed => tr(
      'The tag was removed from the phone.',
      '标签已离开手机。',
    ),
    NfcErrorKind.unavailable => tr(
      'This device has no NFC adapter.',
      '此设备没有 NFC 适配器。',
    ),
    NfcErrorKind.unsupported => tr(
      'This tag does not support raw NFC commands.',
      '此标签不支持原始 NFC 命令。',
    ),
    NfcErrorKind.timeout => tr('The tag was not presented in time.', '等待标签超时。'),
    NfcErrorKind.noTag => tr('No tag is connected.', '未连接标签。'),
    _ => failure.message,
  };

  /// The entered password first, then the known ones, without duplicates.
  static List<List<int>> _candidates(List<int> password, bool autoTry) {
    final candidates = <List<int>>[];
    final seen = <String>{};

    void consider(List<int> candidate) {
      if (candidate.length != 4) return;
      if (!seen.add(formatHex(candidate))) return;
      candidates.add(candidate);
    }

    consider(password);
    if (autoTry) {
      for (final hex in knownPasswordHex) {
        consider(hexToBytes(hex));
      }
    }

    return candidates;
  }

  /// Tries PWD_AUTH. A tag with no protection NAKs this too, which is why the
  /// unauthenticated probe runs first and this is only reached once the tag has
  /// refused a write.
  ///
  /// PWD_AUTH succeeds only when the tag returns its two-byte PACK. An empty
  /// response is not a valid PACK and must never unlock the remaining writes.
  static Future<bool> _pwdAuth(TagSession session, List<int> password) async {
    try {
      final response = await session.transceive(cmdPwdAuth(password));
      return response.length == 2;
    } on NfcException {
      return false;
    }
  }
}
