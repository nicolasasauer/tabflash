/// Erzeugt Intel HEX (16 Byte je Record, Typ 04 bei 64-KB-Wechsel).
String toIntelHex(Map<int, List<int>> blocks, {int? entry}) {
  final out = StringBuffer();
  void rec(int type, int offset, List<int> data) {
    final bytes = [data.length, offset >> 8, offset & 0xFF, type, ...data];
    final sum = (-bytes.fold<int>(0, (a, b) => a + b)) & 0xFF;
    out.write(':');
    for (final b in [...bytes, sum]) {
      out.write(b.toRadixString(16).padLeft(2, '0').toUpperCase());
    }
    out.write('\r\n');
  }

  var upper = -1;
  final keys = blocks.keys.toList()..sort();
  for (final start in keys) {
    final data = blocks[start]!;
    var i = 0;
    while (i < data.length) {
      final addr = start + i;
      if (addr >> 16 != upper) {
        upper = addr >> 16;
        rec(0x04, 0, [upper >> 8, upper & 0xFF]);
      }
      var n = data.length - i < 16 ? data.length - i : 16;
      final toBoundary = 0x10000 - (addr & 0xFFFF);
      if (n > toBoundary) n = toBoundary;
      rec(0x00, addr & 0xFFFF, data.sublist(i, i + n));
      i += n;
    }
  }
  if (entry != null) {
    rec(0x05, 0, [
      entry >> 24,
      (entry >> 16) & 0xFF,
      (entry >> 8) & 0xFF,
      entry & 0xFF,
    ]);
  }
  rec(0x01, 0, []);
  return out.toString();
}
