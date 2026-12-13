// Random serial placeholders are a convenience, not an official NIIMBOT
// serial-number algorithm. Physical tag UIDs are never generated here.

import 'dart:math';

const defaultSerialPrefix = 'PC0I';
const serialLength = 16;

/// Returns a 16-character serial with four prefix characters and twelve
/// random decimal digits.
///
/// A four-character alphanumeric prefix from the current value is preserved so
/// regenerating a scanned roll does not silently discard its observed family.
/// The remaining digits are random placeholders; no material, date, batch or
/// manufacturer meaning is claimed for them.
String generateRandomSerial({String? current, Random? random}) {
  final value = current?.trim() ?? '';
  final prefix = RegExp(r'^[A-Za-z0-9]{4}').hasMatch(value)
      ? value.substring(0, 4).toUpperCase()
      : defaultSerialPrefix;
  final generator = random ?? Random.secure();
  final suffix = List.generate(12, (_) => generator.nextInt(10)).join();
  return '$prefix$suffix';
}
