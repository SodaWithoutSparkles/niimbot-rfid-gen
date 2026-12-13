// Decoder page: read, back up, load and show a NIIMBOT roll.

import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../core/generator.dart';
import '../../core/log.dart';
import '../../core/l10n.dart';
import '../../core/nfc/commands.dart';
import '../../core/nfc/roll_backup_files.dart';
import '../../core/nfc/roll_reader.dart';
import '../../core/nfc/tag_session.dart';
import '../write/write_controller.dart';

typedef RollBackupPicker = Future<Uint8List?> Function();
typedef RollBackupSaver =
    Future<String?> Function(String fileName, Uint8List bytes);

class DecoderPage extends StatefulWidget {
  const DecoderPage({
    super.key,
    this.controller,
    this.rollScanner,
    this.backupPicker,
    this.backupSaver,
  });

  final WriteController? controller;
  final Future<RollProbe> Function()? rollScanner;
  final RollBackupPicker? backupPicker;
  final RollBackupSaver? backupSaver;

  @override
  State<DecoderPage> createState() => _DecoderPageState();
}

class _DecoderPageState extends State<DecoderPage> {
  RollProbe? _result;
  String? _scanning;
  String? _fileAction;
  String? _error;
  String? _notice;

  bool get _busy => _scanning != null || _fileAction != null;

  Future<void> _scan() async {
    if (_busy) return;
    setState(() {
      _scanning = tr('Waiting for a tag…', '正在等待标签…');
      _error = null;
      _notice = null;
      _result = null;
    });

    try {
      final probe =
          await (widget.rollScanner ?? () => scanRoll(backup: true))();
      if (mounted) setState(() => _result = probe);
    } on NfcException catch (e) {
      log.w('decoder scan failed: $e');
      if (mounted) {
        setState(
          () => _error = switch (e.kind) {
            NfcErrorKind.timeout => tr('No tag was presented.', '未检测到标签。'),
            NfcErrorKind.unavailable => tr(
              'This device has no NFC adapter.',
              '此设备没有 NFC 适配器。',
            ),
            _ => e.message,
          },
        );
      }
    } catch (error) {
      log.e('decoder scan failed unexpectedly: $error');
      if (mounted) {
        setState(
          () => _error = tr(
            'The scan could not be completed. Check NFC and try again.',
            '扫描无法完成，请检查 NFC 后重试。',
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _scanning = null);
    }
  }

  Future<void> _loadBackup() async {
    if (_busy) return;
    setState(() {
      _fileAction = 'load';
      _error = null;
      _notice = null;
    });
    try {
      final bytes = await (widget.backupPicker ?? pickRollBackupFile)();
      if (bytes == null || !mounted) return;
      final loaded = decodeRollBackup(bytes);
      final controller = widget.controller;
      if (controller != null && !loaded.info.isRibbon) {
        controller.applyScannedRoll(loaded.info);
        Navigator.of(context).pop(true);
        return;
      }
      setState(() {
        _result = loaded;
        _notice = loaded.info.isRibbon
            ? tr(
                'Ribbon backup loaded and validated. It is read-only and was not sent to the writer.',
                '色带备份已加载并通过校验。色带仅供读取与备份，未填入制作与写入。',
              )
            : tr('Backup loaded and validated.', '备份已加载并通过校验。');
      });
    } on ArgumentError catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (error) {
      log.e('backup load failed unexpectedly: $error');
      if (mounted) {
        setState(
          () => _error = tr(
            'The backup could not be loaded. Choose a complete raw .bin dump.',
            '备份加载失败，请选择完整的原始 .bin 备份。',
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _fileAction = null);
    }
  }

  Future<void> _saveBackup() async {
    final result = _result;
    if (_busy || result is! RollFound || result.memory == null) return;
    setState(() {
      _fileAction = 'save';
      _error = null;
      _notice = null;
    });
    try {
      final path = await (widget.backupSaver ?? saveRollBackupFile)(
        rollBackupFileName(result.info),
        result.memory!,
      );
      if (path != null && mounted) {
        setState(
          () => _notice = tr('Complete raw backup saved.', '完整原始备份已保存。'),
        );
      }
    } catch (error) {
      log.e('backup save failed unexpectedly: $error');
      if (mounted) {
        setState(
          () => _error = tr(
            'The backup could not be saved. Check storage permission and try again.',
            '备份保存失败，请检查存储权限后重试。',
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _fileAction = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(tr('Decoder', '读取与解析'), maxLines: 1, softWrap: false),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          FilledButton.icon(
            onPressed: _busy ? null : _scan,
            icon: const Icon(Icons.nfc),
            label: Text(_scanning ?? tr('Scan tag', '扫描标签')),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            key: const ValueKey('load-backup-button'),
            onPressed: _busy ? null : _loadBackup,
            icon: _fileAction == 'load'
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.upload_file),
            label: Text(
              _fileAction == 'load'
                  ? tr('Loading backup…', '正在加载备份…')
                  : tr('Load backup', '加载备份'),
            ),
          ),
          const SizedBox(height: 16),
          if (_error != null)
            _Card(
              title: tr('Operation failed', '操作失败'),
              child: Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          if (_notice != null)
            _Card(title: tr('Backup', '备份'), child: Text(_notice!)),
          if (_result is RollNotRecognised)
            _Card(
              // Not "not a roll tag": a genuine NIIMBOT roll reads exactly the
              // same way, and the reason below says so.
              title: tr(
                'No NIIMBOT roll data read from this tag',
                '未从此标签读到 NIIMBOT 标签卷数据',
              ),
              child: Text((_result! as RollNotRecognised).reason),
            ),
          if (_result is RollFound) ...[
            _RollCard(info: (_result! as RollFound).info),
            if ((_result! as RollFound).backupError != null) ...[
              const SizedBox(height: 12),
              _Card(
                title: tr('Backup unavailable', '无法生成备份'),
                child: Text(
                  (_result! as RollFound).backupError!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            ],
            const SizedBox(height: 12),
            OutlinedButton.icon(
              key: const ValueKey('save-backup-button'),
              onPressed: !_busy && (_result! as RollFound).memory != null
                  ? _saveBackup
                  : null,
              icon: _fileAction == 'save'
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.save_alt),
              label: Text(
                _fileAction == 'save'
                    ? tr('Saving backup…', '正在保存备份…')
                    : tr('Save complete backup (.bin)', '保存完整备份（.bin）'),
              ),
            ),
            if (widget.controller != null &&
                !(_result! as RollFound).info.isRibbon) ...[
              const SizedBox(height: 8),
              FilledButton.icon(
                onPressed: _busy
                    ? null
                    : () {
                        widget.controller!.applyScannedRoll(
                          (_result! as RollFound).info,
                        );
                        Navigator.of(context).pop();
                      },
                icon: const Icon(Icons.edit_note),
                label: Text(tr('Use in writer', '填入制作与写入')),
              ),
            ],
          ],
        ],
      ),
    );
  }
}

class _RollCard extends StatelessWidget {
  final RollInfo info;

  const _RollCard({required this.info});

  @override
  Widget build(BuildContext context) {
    final spec = info.tagType == null
        ? tr('unknown tag', '标签型号未知')
        : trTagType(getTagTypeSpec(info.tagType!).label);
    final pages = info.pageCount > 0
        ? tr('${info.pageCount} pages', '${info.pageCount} 页')
        : tr('unknown pages', '页数未知');
    final entry = info.catalogueEntry;

    return Column(
      children: [
        _Card(
          title: info.isRibbon
              ? tr('NIIMBOT ribbon tag', 'NIIMBOT 色带标签')
              : tr('NIIMBOT roll tag', 'NIIMBOT 标签卷'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _Row('UID', formatHex(info.uid)),
              _Row(tr('Tag', '标签'), '$spec · $pages'),
              _Row(tr('Geometry', '尺寸'), info.geometryLabel),
              _Row(tr('Media', '介质'), info.mediaTypeLabel),
              _Row(
                tr('Serial', '序列号'),
                info.serial.isEmpty ? tr('none', '无') : info.serial,
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        _Card(
          title: info.isRibbon
              ? tr('Ribbon parameters', '色带参数')
              : tr('Roll', '标签卷参数'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (info.isRibbon) ...[
                _Row(tr('Ribbon color', '色带颜色'), info.ribbonColorLabel),
                _Row(
                  tr('Color code', '颜色码'),
                  info.ribbonColorCode?.toString() ?? tr('unknown', '未知'),
                ),
              ],
              _Row(tr('Nominal quantity', '标称数量'), '${info.nominalQuantity}'),
              _Row(tr('Usage limit', '使用上限'), '${info.usageLimit}'),
              _Row(tr('Density', '密度'), '${info.density}'),
              _Row(tr('Tail height', '尾部高度'), '${info.tailHeight}'),
              _Row(tr('Print density level', '打印浓度'), '${info.colorLevel}'),
              _Row(
                tr('Light-admitting level', '透光等级'),
                '${info.lightAdmittingLevel}',
              ),
              _Row(
                tr('Catalogue code', '目录条码'),
                info.barcode.isEmpty ? tr('none', '无') : info.barcode,
              ),
              if (entry != null)
                _Row(
                  tr('Catalogue source', '目录来源'),
                  '${tr('source', '来源')} ${entry.sourceId}',
                ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        _Card(
          title: tr('Usage', '计数'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _Row(tr('Printed', '已打印'), '${info.count}'),
              _Row(
                tr('Left on the roll', '标称剩余'),
                info.rollsLeft < 0
                    ? tr('${info.rollsLeft} (over)', '${info.rollsLeft}（超出）')
                    : '${info.rollsLeft}',
              ),
              _Row(tr('Capacity left', '上限余量'), '${info.capacityLeft}'),
              _Row(
                tr('Status', '状态'),
                info.capacityLeft <= 0
                    ? tr('exhausted', '已耗尽')
                    : tr('ok', '正常'),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _Row extends StatelessWidget {
  final String label;
  final String value;

  const _Row(this.label, this.value);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 150,
            child: Text(label, style: Theme.of(context).textTheme.bodySmall),
          ),
          Expanded(
            child: Text(value, style: Theme.of(context).textTheme.bodyMedium),
          ),
        ],
      ),
    );
  }
}

class _Card extends StatelessWidget {
  final String title;
  final Widget child;

  const _Card({required this.title, required this.child});

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(title, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 10),
            child,
          ],
        ),
      ),
    );
  }
}
