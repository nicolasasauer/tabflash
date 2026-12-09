import 'dart:convert';
import 'dart:typed_data';

import 'bin.dart';
import 'elf.dart';
import 'firmware_image.dart';
import 'intel_hex.dart';

export 'firmware_image.dart';

/// Erkennt das Format an Endung und Inhalt und lädt die Firmware.
///
/// ELF an der Magic-Nummer, Intel HEX an der Endung oder einem ":" am
/// Anfang, sonst BIN ab [binBase].
FirmwareImage loadFirmware(
  String fileName,
  Uint8List bytes, {
  required int binBase,
}) {
  final name = fileName.toLowerCase();
  if (bytes.length >= 4 &&
      bytes[0] == 0x7F &&
      bytes[1] == 0x45 &&
      bytes[2] == 0x4C &&
      bytes[3] == 0x46) {
    return parseElf(bytes);
  }
  final looksHex = bytes.isNotEmpty && bytes.first == 0x3A; // ':'
  if (name.endsWith('.hex') || name.endsWith('.ihex') || looksHex) {
    final String text;
    try {
      text = ascii.decode(bytes);
    } on FormatException {
      throw FirmwareFormatException('HEX-Datei enthält Nicht-ASCII-Zeichen');
    }
    return parseIntelHex(text);
  }
  return imageFromBin(bytes, baseAddress: binBase);
}
