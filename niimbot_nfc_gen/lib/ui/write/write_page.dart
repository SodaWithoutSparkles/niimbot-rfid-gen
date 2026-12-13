// The main screen: roll details, tag, write button, result.

import 'package:flutter/material.dart';

import '../../core/generator.dart';
import '../../core/log.dart';
import '../../core/l10n.dart';
import '../../core/nfc/write_plan.dart';
import '../decoder/decoder_page.dart';
import '../log/log_page.dart';
import 'roll_form.dart';
import 'tag_form.dart';
import 'write_controller.dart';
import 'write_progress_bar.dart';
import 'write_result_view.dart';

class WritePage extends StatefulWidget {
  const WritePage({super.key, this.controller});

  /// Injectable so tests can drive the same controller the screen uses.
  final WriteController? controller;

  @override
  State<WritePage> createState() => _WritePageState();
}

class _WritePageState extends State<WritePage> {
  late final WriteController _controller =
      widget.controller ?? WriteController();

  @override
  void initState() {
    super.initState();
    _controller.refreshAvailability();
    log.i('app ready');
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  /// Validates, generates, then asks before anything is written. Writing the
  /// config page changes the tag permanently, so the user sees the page list.
  Future<void> _startWrite() async {
    final prepared = await _controller.prepare();
    if (!mounted) return;

    if (prepared == null) {
      setState(() {});
      return;
    }

    final confirmed = await _confirm(prepared.plan);
    if (confirmed != true || !mounted) return;

    setState(() {});
    await _controller.writePlan(prepared.plan, prepared: prepared);
    if (mounted) setState(() {});
  }

  Future<bool?> _confirm(List<PagePlan> plan) {
    final pages = plan.map((p) => p.page).toList();
    final summary = pages.length <= 12
        ? pages.join(', ')
        : '${pages.take(6).join(', ')} … ${pages.skip(pages.length - 6).join(', ')}';
    final spec = getTagTypeSpec(_controller.tagType);

    return showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(tr('Write this tag?', '确认写入此标签？')),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                tr(
                  'Target: ${trTagType(spec.label)} · UID ${_controller.uid.toUpperCase()}',
                  '目标：${trTagType(spec.label)} · UID ${_controller.uid.toUpperCase()}',
                ),
                style: Theme.of(context).textTheme.bodyMedium,
              ),
              const SizedBox(height: 12),
              Text(
                tr(
                  '${plan.length} pages will be written:',
                  '将写入 ${plan.length} 页：',
                ),
              ),
              const SizedBox(height: 8),
              Text(summary, style: const TextStyle(fontFamily: 'monospace')),
              const SizedBox(height: 16),
              Text(
                tr(
                  'The physical UID and tag type are checked again before writing. UID bytes and unmasked bytes are preserved.',
                  '写入前会再次核对实体标签的 UID 和类型。UID 字节及未掩码字节会保留。',
                ),
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 12),
              Text(
                tr(
                  'The plan includes configuration pages ${spec.configPage}–${spec.configPage + 1} and password/PACK pages ${spec.passwordPage}/${spec.packPage}. These can change access protection and authentication. Rejected or unverified pages are reported as warnings. Continue only with a backup and the correct password.',
                  '写入计划包含配置页 ${spec.configPage}–${spec.configPage + 1} 和密码/PACK 页 ${spec.passwordPage}/${spec.packPage}，可能改变访问保护与认证状态。被拒绝或无法验证的页面会显示警告。请仅在已有备份且密码正确时继续。',
                ),
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(tr('Cancel', '取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(tr('Write tag', '写入标签')),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final controller = _controller;
        final scheme = Theme.of(context).colorScheme;
        final result = controller.report;
        final resultColor = result == null
            ? null
            : result.isFullyWritten
            ? const Color(0xFF2E7D32)
            : result.isSuccess || result.permanentLockProtection
            ? const Color(0xFFEF6C00)
            : scheme.error;
        final buttonLabel = controller.preparing
            ? tr('Preparing…', '正在准备…')
            : controller.busy
            ? tr('Writing…', '正在写入…')
            : controller.isScanning
            ? tr('Scanning…', '正在扫描…')
            : controller.writeCoolingDown
            ? tr('Wait 3 seconds…', '请等待 3 秒…')
            : result != null
            ? tr('Write again', '再次写入')
            : tr('Write tag', '写入标签');
        return Scaffold(
          appBar: AppBar(
            // Keep the original English title intact even with large system
            // fonts; AppBar otherwise ellipsises it beside the two actions.
            title: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(
                tr('NIIMBOT NFC Writer', '精臣NFC读写'),
                maxLines: 1,
                softWrap: false,
              ),
            ),
            actions: [
              IconButton(
                tooltip: tr('Transaction log', '通信日志'),
                icon: const Icon(Icons.receipt_long),
                onPressed: controller.controlsLocked
                    ? null
                    : () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => const LogPage(),
                        ),
                      ),
              ),
            ],
          ),
          drawer: controller.controlsLocked
              ? null
              : _Menu(controller: controller),
          body: ListView(
            padding: const EdgeInsets.all(12),
            children: [
              if (!controller.nfcAvailable)
                _Banner(
                  tr('NFC is not available on this device.', '此设备不能使用 NFC。'),
                ),
              if (controller.banner != null)
                _Banner(controller.banner!, onDismiss: controller.clearBanner),
              RollForm(controller: controller),
              const SizedBox(height: 12),
              TagForm(controller: controller),
              const SizedBox(height: 12),
              FilledButton.icon(
                key: const ValueKey('write-button'),
                onPressed: controller.canWrite ? _startWrite : null,
                style:
                    FilledButton.styleFrom(
                      minimumSize: const Size.fromHeight(56),
                      textStyle: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ).copyWith(
                      backgroundColor: resultColor == null
                          ? null
                          : WidgetStateProperty.resolveWith(
                              (states) => states.contains(WidgetState.disabled)
                                  ? resultColor.withValues(alpha: 0.72)
                                  : resultColor,
                            ),
                      foregroundColor: resultColor == null
                          ? null
                          : const WidgetStatePropertyAll(Colors.white),
                    ),
                icon: controller.controlsLocked
                    ? const SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(strokeWidth: 2.4),
                      )
                    : Icon(
                        result?.isFullyWritten == true
                            ? Icons.check_circle_outline
                            : result?.isSuccess == true ||
                                  result?.permanentLockProtection == true
                            ? Icons.warning_amber_outlined
                            : result != null
                            ? Icons.error_outline
                            : Icons.nfc,
                        size: 24,
                      ),
                label: Text(buttonLabel),
              ),
              if (controller.progress != null) ...[
                const SizedBox(height: 12),
                WriteProgressBar(progress: controller.progress!),
              ],
              if (controller.report != null) ...[
                const SizedBox(height: 12),
                WriteResultView(report: controller.report!),
              ],
            ],
          ),
        );
      },
    );
  }
}

class _Menu extends StatelessWidget {
  const _Menu({required this.controller});

  final WriteController controller;

  void _open(BuildContext context, Widget page) {
    Navigator.of(context)
      ..pop() // close the drawer
      ..push(MaterialPageRoute<void>(builder: (_) => page));
  }

  @override
  Widget build(BuildContext context) {
    return Drawer(
      child: ListView(
        padding: EdgeInsets.zero,
        children: [
          const DrawerHeader(
            decoration: BoxDecoration(color: Colors.blue),
            child: Center(
              child: Text(
                'NIIMBOT NFC',
                style: TextStyle(color: Colors.white, fontSize: 20),
              ),
            ),
          ),
          ListTile(
            leading: const Icon(Icons.edit_note),
            title: Text(tr('Writer', '制作与写入')),
            selected: true,
            onTap: () => Navigator.of(context).pop(),
          ),
          ListTile(
            leading: const Icon(Icons.travel_explore),
            title: Text(tr('Decoder', '读取与解析')),
            onTap: () => _open(context, DecoderPage(controller: controller)),
          ),
          ListTile(
            leading: const Icon(Icons.receipt_long),
            title: Text(tr('Transaction log', '通信日志')),
            onTap: () => _open(context, const LogPage()),
          ),
          ListTile(
            leading: const Icon(Icons.translate),
            title: Text(appLanguage.isChinese ? 'Switch to English' : '切换为中文'),
            onTap: () {
              appLanguage.toggle();
              controller.refreshLocalization();
              Navigator.of(context).pop();
            },
          ),
        ],
      ),
    );
  }
}

class _Banner extends StatelessWidget {
  final String message;
  final VoidCallback? onDismiss;

  const _Banner(this.message, {this.onDismiss});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      color: scheme.errorContainer,
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
        child: Row(
          children: [
            Expanded(
              child: Text(
                message,
                style: TextStyle(color: scheme.onErrorContainer),
              ),
            ),
            if (onDismiss != null)
              IconButton(
                icon: const Icon(Icons.close),
                color: scheme.onErrorContainer,
                onPressed: onDismiss,
              ),
          ],
        ),
      ),
    );
  }
}
