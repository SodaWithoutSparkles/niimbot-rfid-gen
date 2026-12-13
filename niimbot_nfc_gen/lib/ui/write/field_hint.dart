import 'package:flutter/material.dart';

/// Input label that never silently ellipsizes its text.
Widget fieldLabel(String text) => Text(text, overflow: TextOverflow.visible);

/// Input helper text that wraps without InputDecorator's ellipsis limit.
class FieldHint extends StatelessWidget {
  final String text;

  const FieldHint(this.text, {super.key});

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      softWrap: true,
      overflow: TextOverflow.visible,
      style: Theme.of(context).textTheme.bodySmall?.copyWith(
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    );
  }
}
