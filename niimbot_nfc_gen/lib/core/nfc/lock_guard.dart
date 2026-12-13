// NTAG21x permanent lock-bit decoding.
//
// Lock bits are one-way: a successful write to an earlier page must never be
// used as evidence that the rest of a plan is writable. The writer reads both
// lock pages before its first WRITE and rejects the whole plan instead.

import '../generator/export.dart';

/// Returns the requested [pages] that are permanently read-only.
///
/// [staticPage] is the 16-byte response to READ page 2. Its first four bytes
/// contain BCC1, the internal byte, and the two static lock bytes.
/// [dynamicPage] is the response to READ of the variant's dynamic-lock page
/// (40 for NTAG213, 130 for NTAG215, 226 for NTAG216).
List<int> findLockedPages(
  Iterable<int> pages,
  TagType type,
  List<int> staticPage,
  List<int> dynamicPage,
) {
  if (staticPage.length < 4 || dynamicPage.length < 3) {
    throw ArgumentError(
      'Both lock-page reads must contain their first 4 bytes.',
    );
  }

  bool isLocked(int page) {
    if (page == 3) return staticPage[2] & 0x08 != 0;
    if (page >= 4 && page <= 7) {
      return staticPage[2] & (1 << page) != 0;
    }
    if (page >= 8 && page <= 15) {
      return staticPage[3] & (1 << (page - 8)) != 0;
    }

    final firstDynamicPage = 16;
    final lastUserPage = getTagTypeSpec(type).configPage - 2;
    if (page < firstDynamicPage || page > lastUserPage) return false;
    final granularity = type == TagType.ntag213 ? 2 : 16;
    final bit = (page - firstDynamicPage) ~/ granularity;
    return dynamicPage[bit ~/ 8] & (1 << (bit % 8)) != 0;
  }

  final locked = pages.where(isLocked).toSet().toList()..sort();
  return locked;
}
