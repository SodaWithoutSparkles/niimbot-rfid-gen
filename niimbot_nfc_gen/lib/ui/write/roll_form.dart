// Roll details card: preset picker, custom fields, live validation.

import 'package:flutter/material.dart';

import '../../core/generator.dart';
import '../../core/l10n.dart';
import 'field_error_text.dart';
import 'field_hint.dart';
import 'write_controller.dart';

class RollForm extends StatelessWidget {
  final WriteController controller;

  const RollForm({super.key, required this.controller});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              tr('Roll details', '标签卷参数'),
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: 12),

            DropdownButtonFormField<int>(
              key: ValueKey('preset-${controller.rollRevision}'),
              // The roll profile label is long, and without isExpanded the
              // selected item overflows instead of ellipsising.
              isExpanded: true,
              initialValue: controller.presetIndex,
              decoration: InputDecoration(
                label: fieldLabel(tr('Preset', '预设')),
                border: OutlineInputBorder(),
              ),
              items: [
                for (var i = 0; i < controller.presets.length; i++)
                  DropdownMenuItem(
                    value: i,
                    child: Text(
                      controller.presets[i].label,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
              onChanged: controller.controlsLocked
                  ? null
                  : (value) {
                      if (value != null) controller.selectPreset(value);
                    },
            ),

            // Presets define geometry and media. All other parameters remain
            // visible and editable because the catalogue does not supply them.
            if (controller.isCustom) ...[
              const SizedBox(height: 12),
              Text(tr('Custom', '自定义'), style: theme.textTheme.labelLarge),
              const SizedBox(height: 8),
              DropdownButtonFormField<int>(
                key: ValueKey('media-${controller.rollRevision}'),
                isExpanded: true,
                initialValue: controller.mediaType,
                decoration: InputDecoration(
                  label: fieldLabel(tr('Media type', '介质类型')),
                  border: OutlineInputBorder(),
                ),
                items: [
                  for (final option in mediaTypes)
                    DropdownMenuItem(
                      value: option.value,
                      child: Text(localizedMediaTypeLabel(option.value)),
                    ),
                ],
                onChanged: controller.controlsLocked
                    ? null
                    : (value) {
                        if (value != null) controller.setMediaType(value);
                      },
              ),
              const SizedBox(height: 12),
              _NumberField(
                controller: controller,
                key_: 'widthMm',
                label: tr('Width (mm)', '宽度（mm）'),
                value: controller.widthMm,
              ),
              const SizedBox(height: 12),
              _NumberField(
                controller: controller,
                key_: 'heightMm',
                label: tr('Length (mm)', '高度（mm）'),
                value: controller.heightMm,
                // Continuous media has neither, and the generator zeroes them.
                enabled: !controller.isContinuous,
              ),
            ],
            const SizedBox(height: 12),
            _NumberField(
              controller: controller,
              key_: 'gapMm',
              label: tr('Gap (mm)', '间隙（mm）'),
              value: controller.gapMm,
              enabled: !controller.isContinuous,
            ),
            const SizedBox(height: 12),
            _NumberField(
              controller: controller,
              key_: 'nominalQuantity',
              label: tr('Quantity', '标称数量'),
              value: controller.nominalQuantity,
              helperText: tr(
                'Usage limit stored on tag: ${controller.safeUsageLimit()} (nominal quantity × 1.2)',
                '写入标签的使用上限：${controller.safeUsageLimit()}（标称数量 × 1.2）',
              ),
            ),
            const SizedBox(height: 12),
            TextFormField(
              key: ValueKey('serial-${controller.rollRevision}'),
              initialValue: controller.serial,
              enabled: !controller.controlsLocked,
              decoration: InputDecoration(
                label: fieldLabel(tr('Serial', '序列号')),
                helper: FieldHint(
                  tr(
                    '1–16 printable ASCII characters. Random values are placeholders, not official NIIMBOT serials.',
                    '1–16 个可打印 ASCII 字符。随机值仅为占位，不是精臣官方序列号。',
                  ),
                ),
                border: const OutlineInputBorder(),
                error: wrapFieldError(controller.errorFor('serial')),
                suffixIcon: IconButton(
                  key: const ValueKey('random-serial-button'),
                  tooltip: tr('Randomise digits (keep prefix)', '随机数字（保留前缀）'),
                  onPressed: controller.controlsLocked
                      ? null
                      : controller.randomizeSerial,
                  icon: const Icon(Icons.autorenew),
                ),
              ),
              onChanged: controller.setSerial,
            ),
            const SizedBox(height: 12),
            TextFormField(
              key: ValueKey('barcode-${controller.rollRevision}'),
              initialValue: controller.barcode,
              enabled: !controller.controlsLocked,
              decoration: InputDecoration(
                label: fieldLabel(tr('Barcode (optional)', '目录条码（可选）')),
                helper: FieldHint(
                  controller.noCatalogueBarcode
                      ? tr(
                          'No catalogue match for this size. Leave blank for automatic handling, or enter 1–15 digits.',
                          '当前尺寸没有目录匹配。可留空自动处理，或填写 1–15 位数字。',
                        )
                      : tr(
                          'Blank: match by size. Scanned values are kept. Enter 1–15 digits only to replace it.',
                          '留空按尺寸自动匹配；扫描值会保留。仅在需要更换时填写 1–15 位数字。',
                        ),
                ),
                border: const OutlineInputBorder(),
                error: wrapFieldError(controller.errorFor('barcode')),
              ),
              onChanged: controller.setBarcode,
            ),
            const SizedBox(height: 12),
            _NumberField(
              controller: controller,
              key_: 'density',
              label: tr('Density', '密度'),
              value: controller.density,
            ),
            const SizedBox(height: 12),
            _NumberField(
              controller: controller,
              key_: 'tailHeight',
              label: tr('Tail height', '尾部高度'),
              value: controller.tailHeight,
            ),
            const SizedBox(height: 12),
            _NumberField(
              controller: controller,
              key_: 'colorLevel',
              label: tr('Print density', '打印浓度'),
              value: controller.colorLevel,
            ),
            const SizedBox(height: 12),
            _NumberField(
              controller: controller,
              key_: 'lightAdmittingLevel',
              label: tr('Light transmission', '透光等级'),
              value: controller.lightAdmittingLevel,
            ),
            const SizedBox(height: 16),
            const Divider(height: 1),
            const SizedBox(height: 12),
            Text(
              tr('Suggested starting values', '建议起始值'),
              style: theme.textTheme.labelLarge,
            ),
            const SizedBox(height: 4),
            FieldHint(
              tr(
                'White labels: Density 10, print density 1, light transmission 3.\nBlack labels: Density 10, print density 6, light transmission 5.',
                '白色标签：密度 10，打印浓度 1，透光等级 3。\n黑色标签：密度 10，打印浓度 6，透光等级 5。',
              ),
              key: const ValueKey('roll-starting-values'),
            ),
          ],
        ),
      ),
    );
  }
}

class _NumberField extends StatelessWidget {
  final WriteController controller;
  final String key_;
  final String label;
  final int value;
  final bool enabled;
  final String? helperText;

  const _NumberField({
    required this.controller,
    required this.key_,
    required this.label,
    required this.value,
    this.enabled = true,
    this.helperText,
  });

  @override
  Widget build(BuildContext context) {
    return TextFormField(
      // Re-key on the preset so switching preset reloads the value, while
      // typing in Custom mode keeps the cursor where the user left it.
      key: ValueKey('${controller.rollRevision}-$key_'),
      initialValue: value < 0 ? '' : '$value',
      enabled: enabled && !controller.controlsLocked,
      keyboardType: TextInputType.number,
      decoration: InputDecoration(
        label: fieldLabel(label),
        helper: helperText == null ? null : FieldHint(helperText!),
        border: const OutlineInputBorder(),
        // The generator's range messages are long, so let them wrap onto a
        // second line rather than ellipsising away the useful part.
        error: wrapFieldError(controller.errorFor(key_)),
      ),
      onChanged: (text) => controller.setField(key_, text),
    );
  }
}
