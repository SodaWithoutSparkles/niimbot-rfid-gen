// What the write did: an honest summary, a per-page grid, and all warnings.

import 'package:flutter/material.dart';

import '../../core/l10n.dart';
import '../../core/nfc/write_runner.dart';

class WriteResultView extends StatelessWidget {
  final WriteReport report;

  const WriteResultView({super.key, required this.report});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final rejected = report.outcomes
        .where((o) => o.status == PageStatus.failed)
        .length;
    final skipped = report.outcomes
        .where((o) => o.status == PageStatus.notWritten)
        .length;
    final warningAppearance =
        report.isSuccess || report.permanentLockProtection;
    final title = report.isFullyWritten
        ? tr('Written and verified', '全部写入并验证')
        : report.permanentLockProtection
        ? tr('Protected; nothing written', '已保护，未写入')
        : report.isSuccess
        ? tr('Completed with warnings', '完成，但有警告')
        : tr('Write failed', '写入失败');
    final dark = scheme.brightness == Brightness.dark;
    final statusColor = report.isFullyWritten
        ? (dark ? const Color(0xFF81C784) : const Color(0xFF2E7D32))
        : warningAppearance
        ? (dark ? const Color(0xFFFFB74D) : const Color(0xFFEF6C00))
        : scheme.error;
    final statusIcon = report.isFullyWritten
        ? Icons.check_circle_outline
        : warningAppearance
        ? Icons.warning_amber_outlined
        : Icons.error_outline;
    final fatalMessage = report.permanentLockProtection
        ? tr(
            'Target pages are permanently locked by the chip: ${report.permanentLockPages}. Nothing was written. This hardware restriction cannot be bypassed by disabling software protection. Use an unlocked blank NTAG.',
            '目标页面已被芯片永久锁定：${report.permanentLockPages}，未写入任何内容。这是硬件限制，关闭软件保护也无法绕过。请使用未锁定的空白 NTAG 标签。',
          )
        : report.fatalError;

    return Card(
      color: statusColor.withValues(alpha: 0.08),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: statusColor.withValues(alpha: 0.45)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(
              liveRegion: true,
              child: Row(
                children: [
                  Icon(statusIcon, color: statusColor),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      title,
                      style: theme.textTheme.titleMedium?.copyWith(
                        color: statusColor,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 4),
            Text(
              tr(
                '${report.writtenCount} written · $rejected rejected · '
                    '$skipped not written · ${report.mismatchedCount} unconfirmed',
                '已写入 ${report.writtenCount} 页 · 拒绝 $rejected 页 · '
                    '未写入 $skipped 页 · 未确认 ${report.mismatchedCount} 页',
              ),
              style: theme.textTheme.bodyMedium,
            ),
            if (fatalMessage != null) ...[
              const SizedBox(height: 12),
              Text(
                fatalMessage,
                style: theme.textTheme.bodyMedium?.copyWith(color: statusColor),
              ),
            ],
            const SizedBox(height: 16),

            if (report.outcomes.isNotEmpty) ...[
              Text(tr('Pages', '页面'), style: theme.textTheme.labelLarge),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final outcome in report.outcomes)
                    _OutcomeChip(outcome: outcome),
                ],
              ),
              const SizedBox(height: 16),
            ],

            if (report.warnings.isNotEmpty) ...[
              Text(tr('Warnings', '警告'), style: theme.textTheme.labelLarge),
              const SizedBox(height: 8),
              for (final warning in report.warnings)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('⚠ ', style: TextStyle(color: statusColor)),
                      Expanded(
                        child: Text(warning, style: theme.textTheme.bodySmall),
                      ),
                    ],
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}

class _OutcomeChip extends StatelessWidget {
  final PageOutcome outcome;

  const _OutcomeChip({required this.outcome});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (icon, colour, tooltip) = switch (outcome.status) {
      PageStatus.written => (
        '✓',
        scheme.primary,
        tr('written and verified', '已写入并验证'),
      ),
      PageStatus.mismatched => (
        '⚠',
        scheme.error,
        tr('written but not confirmed', '写入后未确认'),
      ),
      PageStatus.failed => (
        '✗',
        scheme.error,
        tr('rejected by the tag', '被标签拒绝'),
      ),
      PageStatus.notWritten => (
        '–',
        scheme.outline,
        tr('not attempted', '未尝试'),
      ),
    };

    return Tooltip(
      message: tr(
        'page ${outcome.page}: $tooltip',
        '第 ${outcome.page} 页：$tooltip',
      ),
      child: Container(
        width: 46,
        padding: const EdgeInsets.symmetric(vertical: 4),
        decoration: BoxDecoration(
          color: colour.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: colour),
        ),
        child: Column(
          children: [
            Text(icon, style: TextStyle(color: colour, fontSize: 14)),
            Text(
              '${outcome.page}',
              style: TextStyle(color: colour, fontSize: 10),
            ),
          ],
        ),
      ),
    );
  }
}
