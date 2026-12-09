import 'dart:typed_data';

/// Klassischer Hexdump: Adresse, 16 Bytes hex, ASCII.
List<String> hexdump(Uint8List data, {int baseAddress = 0}) {
  final lines = <String>[];
  for (var off = 0; off < data.length; off += 16) {
    final row = data.sublist(
      off,
      off + 16 > data.length ? data.length : off + 16,
    );
    final hex = row.map((b) => b.toRadixString(16).padLeft(2, '0')).join(' ');
    final ascii = String.fromCharCodes(
      row.map((b) => b >= 0x20 && b < 0x7F ? b : 0x2E),
    );
    lines.add(
      '${(baseAddress + off).toRadixString(16).padLeft(8, '0')}  '
      '${hex.padRight(47)}  $ascii',
    );
  }
  return lines;
}
