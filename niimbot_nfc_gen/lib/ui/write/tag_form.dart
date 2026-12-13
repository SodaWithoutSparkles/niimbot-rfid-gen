// Tag card: type, UID with scan, and password handling.

import 'package:flutter/material.dart';

import '../../core/generator.dart';
import '../../core/l10n.dart';
import '../../core/nfc/write_runner.dart';
import 'field_error_text.dart';
import 'field_hint.dart';
import 'write_controller.dart';

class TagForm extends StatelessWidget {
  final WriteController controller;

  const TagForm({super.key, required this.controller});

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              tr('Tag', '标签'),
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 12),

            DropdownButtonFormField<TagType>(
              key: ValueKey('tag-type-${controller.tagTypeRevision}'),
              isExpanded: true,
              initialValue: controller.tagType,
              decoration: InputDecoration(
                label: fieldLabel(tr('Tag type', '标签类型')),
                border: const OutlineInputBorder(),
                helper: FieldHint(
                  tr(
                    'Scan detects this automatically; choose manually only if detection is unavailable',
                    '扫描会自动识别；仅在无法识别时手动选择',
                  ),
                ),
              ),
              items: [
                for (final option in tagTypes)
                  DropdownMenuItem(
                    value: option.id,
                    child: Text(trTagType(option.label)),
                  ),
              ],
              onChanged: controller.controlsLocked
                  ? null
                  : (value) {
                      if (value != null) controller.setTagType(value);
                    },
            ),
            const SizedBox(height: 16),

            TextFormField(
              // Re-keyed after a scan: initialValue is read only when the field
              // state is created, so a scanned UID would never appear.
              key: ValueKey('uid-${controller.uidRevision}'),
              initialValue: controller.uid,
              readOnly: true,
              enabled: !controller.controlsLocked,
              decoration: InputDecoration(
                label: fieldLabel('UID'),
                hintText: tr('Scan to fill', '扫描标签后自动填入'),
                hintMaxLines: 2,
                helper: FieldHint(
                  tr(
                    'Factory UID of the physical chip. Filled only by scanning; never generated randomly.',
                    '实体芯片的出厂 UID。只能通过扫描填入，不会随机生成。',
                  ),
                ),
                border: const OutlineInputBorder(),
                error: wrapFieldError(controller.errorFor('uid')),
              ),
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              key: const ValueKey('scan-button'),
              onPressed: controller.controlsLocked ? null : controller.scan,
              icon: controller.isScanning
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.nfc),
              label: Text(controller.scanning ?? tr('Scan tag', '扫描标签')),
            ),
            const SizedBox(height: 16),

            TextFormField(
              // Re-keyed by the quick-pick chips: initialValue alone would
              // leave the field showing the old password.
              key: ValueKey('password-${controller.passwordRevision}'),
              initialValue: controller.passwordHex,
              enabled: !controller.controlsLocked,
              decoration: InputDecoration(
                label: fieldLabel(tr('Password', '密码')),
                helper: FieldHint(
                  tr(
                    'Authenticates the current physical tag only. New rolls are always written with password 12345678 and PACK 55 55.',
                    '只用于认证当前实体标签。制作后的标签固定使用原装密码 12345678、PACK 55 55。',
                  ),
                ),
                border: const OutlineInputBorder(),
                error: wrapFieldError(controller.errorFor('password')),
              ),
              onChanged: controller.setPassword,
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: [
                for (final candidate in knownPasswordHex)
                  ActionChip(
                    label: Text(candidate),
                    onPressed: controller.controlsLocked
                        ? null
                        : () => controller.applyPassword(candidate),
                  ),
              ],
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: controller.autoTryPasswords,
              onChanged: controller.controlsLocked
                  ? null
                  : controller.setAutoTry,
              title: Text(
                tr('Auto-try the three known passwords', '自动尝试三个已知密码'),
              ),
              subtitle: Text(
                tr(
                  'Each is tried at most once per tag. NTAG21x counts failed authentications against a finite limit.',
                  '每个密码对每张标签最多尝试一次。NTAG21x 的失败认证次数有限。',
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
