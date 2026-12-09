import 'dart:typed_data';

import 'firmware_image.dart';

/// Lädt die Programmsegmente einer ELF32-Datei (Little Endian).
///
/// Quelle: System V ABI / "ELF Specification" 1.2 (TIS): ELF-Header (e_phoff
/// 0x1C, e_phentsize 0x2A, e_phnum 0x2C, e_entry 0x18), Program Header
/// (p_type 0x00, p_offset 0x04, p_paddr 0x0C, p_filesz 0x10). Geflasht werden
/// PT_LOAD-Segmente mit Dateiinhalt an ihrer physischen Adresse (LMA) – so
/// landen auch die Init-Daten von .data im Flash, wie bei objcopy -O ihex.
FirmwareImage parseElf(Uint8List bytes) {
  if (bytes.length < 52 ||
      bytes[0] != 0x7F ||
      bytes[1] != 0x45 ||
      bytes[2] != 0x4C ||
      bytes[3] != 0x46) {
    throw FirmwareFormatException('Keine ELF-Datei');
  }
  if (bytes[4] != 1) {
    throw FirmwareFormatException('Nur 32-Bit-ELF wird unterstützt');
  }
  if (bytes[5] != 1) {
    throw FirmwareFormatException('Nur Little-Endian-ELF wird unterstützt');
  }
  final v = ByteData.sublistView(bytes);
  int u16(int o) => v.getUint16(o, Endian.little);
  int u32(int o) => v.getUint32(o, Endian.little);
  const emArm = 40;
  if (u16(0x12) != emArm) {
    throw FirmwareFormatException(
      'ELF ist nicht für ARM (e_machine ${u16(0x12)})',
    );
  }
  final entry = u32(0x18);
  final phoff = u32(0x1C);
  final phentsize = u16(0x2A);
  final phnum = u16(0x2C);
  const ptLoad = 1;
  final chunks = <FirmwareSegment>[];
  for (var i = 0; i < phnum; i++) {
    final ph = phoff + i * phentsize;
    if (ph + 32 > bytes.length) {
      throw FirmwareFormatException('ELF: Program Header außerhalb der Datei');
    }
    if (u32(ph) != ptLoad) continue;
    final offset = u32(ph + 0x04);
    final paddr = u32(ph + 0x0C);
    final filesz = u32(ph + 0x10);
    if (filesz == 0) continue;
    if (offset + filesz > bytes.length) {
      throw FirmwareFormatException('ELF: Segment außerhalb der Datei');
    }
    chunks.add(
      FirmwareSegment(
        paddr,
        Uint8List.fromList(bytes.sublist(offset, offset + filesz)),
      ),
    );
  }
  return FirmwareImage.fromChunks(chunks, entryPoint: entry, format: 'ELF');
}
