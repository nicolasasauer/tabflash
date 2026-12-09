import 'dart:typed_data';

import 'firmware_image.dart';

/// Intel-HEX-Parser.
///
/// Quelle: Intel, "Hexadecimal Object File Format Specification", Rev. A
/// (1988). Record: `:LLAAAATT<Daten>CC`, Prüfsumme = Zweierkomplement der
/// Bytesumme. Typen: 00 Daten, 01 Dateiende, 02 Extended Segment Address
/// (×16), 03 Start Segment Address, 04 Extended Linear Address (obere 16 Bit),
/// 05 Start Linear Address.
FirmwareImage parseIntelHex(String text) {
  final chunks = <FirmwareSegment>[];
  var base = 0;
  int? entry;
  var sawEof = false;
  final lines = text.split('\n');
  for (var n = 0; n < lines.length; n++) {
    final line = lines[n].trim();
    if (line.isEmpty) continue;
    final no = n + 1;
    if (sawEof) {
      throw FirmwareFormatException('Zeile $no: Daten nach Dateiende-Record');
    }
    if (!line.startsWith(':')) {
      throw FirmwareFormatException('Zeile $no: beginnt nicht mit ":"');
    }
    final hex = line.substring(1);
    if (hex.length < 10 || hex.length.isOdd) {
      throw FirmwareFormatException('Zeile $no: ungültige Länge');
    }
    final bytes = Uint8List(hex.length ~/ 2);
    for (var i = 0; i < bytes.length; i++) {
      final v = int.tryParse(hex.substring(i * 2, i * 2 + 2), radix: 16);
      if (v == null) {
        throw FirmwareFormatException('Zeile $no: kein Hex-Zeichen');
      }
      bytes[i] = v;
    }
    final len = bytes[0];
    if (bytes.length != len + 5) {
      throw FirmwareFormatException(
        'Zeile $no: Längenfeld $len passt nicht zur Zeile',
      );
    }
    var sum = 0;
    for (final b in bytes) {
      sum += b;
    }
    if (sum & 0xFF != 0) {
      throw FirmwareFormatException('Zeile $no: Prüfsumme falsch');
    }
    final offset = (bytes[1] << 8) | bytes[2];
    final type = bytes[3];
    final data = Uint8List.sublistView(bytes, 4, 4 + len);
    int be16() => (data[0] << 8) | data[1];
    void need(int n) {
      if (len != n) {
        throw FirmwareFormatException(
          'Zeile $no: Record-Typ 0x${type.toRadixString(16).padLeft(2, '0')} '
          'braucht $n Byte',
        );
      }
    }

    switch (type) {
      case 0x00:
        final addr = base + offset;
        // Ein Record, der über eine 64-KB-Grenze läuft, bleibt in Intels
        // Definition im Segment (Offset läuft über); in der Praxis erzeugen
        // Linker das nicht. Wir legen die Bytes linear ab.
        chunks.add(FirmwareSegment(addr, Uint8List.fromList(data)));
      case 0x01:
        sawEof = true;
      case 0x02:
        need(2);
        base = be16() << 4;
      case 0x03:
        need(4);
        entry = (be16() << 4) + ((data[2] << 8) | data[3]);
      case 0x04:
        need(2);
        base = be16() << 16;
      case 0x05:
        need(4);
        entry = (data[0] << 24) | (data[1] << 16) | (data[2] << 8) | data[3];
      default:
        throw FirmwareFormatException(
          'Zeile $no: unbekannter Record-Typ 0x${type.toRadixString(16)}',
        );
    }
  }
  if (!sawEof) {
    throw FirmwareFormatException(
      'Kein Dateiende-Record (:00000001FF) – Datei unvollständig?',
    );
  }
  return FirmwareImage.fromChunks(
    chunks,
    entryPoint: entry,
    format: 'Intel HEX',
  );
}
