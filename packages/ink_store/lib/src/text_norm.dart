/// Search normalisation: lowercase, strip Arabic diacritics/tatweel, unify
/// alef/ya/ta-marbuta variants so "إلكترونيات" matches "الكترونيات".
String normalizeText(String s) {
  final b = StringBuffer();
  for (final r in s.toLowerCase().runes) {
    if ((r >= 0x064B && r <= 0x065F) || r == 0x0670 || r == 0x0640) continue;
    switch (r) {
      case 0x0623: // أ
      case 0x0625: // إ
      case 0x0622: // آ
      case 0x0671: // ٱ
        b.writeCharCode(0x0627);
      case 0x0649: // ى
        b.writeCharCode(0x064A);
      case 0x0629: // ة
        b.writeCharCode(0x0647);
      default:
        b.writeCharCode(r);
    }
  }
  return b.toString().trim();
}
