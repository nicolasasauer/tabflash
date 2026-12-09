import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabflash/formats/bin.dart';
import 'package:tabflash/formats/elf.dart';
import 'package:tabflash/formats/firmware_loader.dart';
import 'package:tabflash/formats/intel_hex.dart';

import 'support/hex_writer.dart';

/// Minimale ELF32-Datei (ARM, LE) mit den angegebenen PT_LOAD-Segmenten.
Uint8List _elf(List<(int paddr, List<int> data)> segs, {int entry = 0}) {
  const ehsize = 52, phentsize = 32;
  final phoff = ehsize;
  var dataOff = phoff + phentsize * segs.length;
  final b = BytesBuilder();
  final h = ByteData(ehsize);
  h
    ..setUint32(0, 0x464C457F, Endian.little) // \x7FELF
    ..setUint8(4, 1) // ELFCLASS32
    ..setUint8(5, 1) // ELFDATA2LSB
    ..setUint8(6, 1)
    ..setUint16(0x10, 2, Endian.little) // ET_EXEC
    ..setUint16(0x12, 40, Endian.little) // EM_ARM
    ..setUint32(0x14, 1, Endian.little)
    ..setUint32(0x18, entry, Endian.little)
    ..setUint32(0x1C, phoff, Endian.little)
    ..setUint16(0x28, ehsize, Endian.little)
    ..setUint16(0x2A, phentsize, Endian.little)
    ..setUint16(0x2C, segs.length, Endian.little);
  b.add(h.buffer.asUint8List());
  for (final (paddr, data) in segs) {
    final ph = ByteData(phentsize)
      ..setUint32(0x00, 1, Endian.little) // PT_LOAD
      ..setUint32(0x04, dataOff, Endian.little)
      ..setUint32(0x08, 0x20000000, Endian.little) // VMA (RAM)
      ..setUint32(0x0C, paddr, Endian.little) // LMA (Flash)
      ..setUint32(0x10, data.length, Endian.little)
      ..setUint32(0x14, data.length + 64, Endian.little);
    b.add(ph.buffer.asUint8List());
    dataOff += data.length;
  }
  for (final (_, data) in segs) {
    b.add(data);
  }
  return b.toBytes();
}

void main() {
  group('Intel HEX', () {
    test('Daten mit Extended Linear Address und Startadresse', () {
      final data = List.generate(40, (i) => i);
      final img = parseIntelHex(
        toIntelHex({0x08000000: data}, entry: 0x08000101),
      );
      expect(img.segments.length, 1);
      expect(img.startAddress, 0x08000000);
      expect(img.segments.single.data, data);
      expect(img.entryPoint, 0x08000101);
      expect(img.format, 'Intel HEX');
    });

    test('Beispiel aus der Spezifikation (Typ 02 Segmentadresse)', () {
      const text =
          ':020000021200EA\n'
          ':0400000001020304F2\n'
          ':00000001FF\n';
      final img = parseIntelHex(text);
      expect(img.startAddress, 0x12000);
      expect(img.segments.single.data, [1, 2, 3, 4]);
    });

    test('Lücken ergeben getrennte Segmente, Nachbarn werden verschmolzen', () {
      final img = parseIntelHex(
        toIntelHex({
          0x08000000: List.filled(32, 0xAA),
          0x08000020: List.filled(16, 0xBB),
          0x08004000: List.filled(8, 0xCC),
        }),
      );
      expect(img.segments.length, 2);
      expect(img.segments[0].data.length, 48);
      expect(img.segments[1].address, 0x08004000);
      expect(img.totalBytes, 56);
    });

    test('Daten über eine 64-KB-Grenze', () {
      final data = List.generate(64, (i) => i);
      final img = parseIntelHex(toIntelHex({0x0800FFE0: data}));
      expect(img.segments.single.address, 0x0800FFE0);
      expect(img.segments.single.data, data);
    });

    test('falsche Prüfsumme nennt die Zeile', () {
      expect(
        () => parseIntelHex(':0400000001020304F3\n:00000001FF\n'),
        throwsA(
          isA<FirmwareFormatException>().having(
            (e) => e.message,
            'message',
            contains('Zeile 1: Prüfsumme'),
          ),
        ),
      );
    });

    test('fehlendes Dateiende wird erkannt', () {
      expect(
        () => parseIntelHex(':0400000001020304F2\n'),
        throwsA(isA<FirmwareFormatException>()),
      );
    });

    test('Überlappung mit anderem Inhalt ist ein Fehler', () {
      const text =
          ':0400000001020304F2\n'
          ':0400020009090909D6\n'
          ':00000001FF\n';
      expect(
        () => parseIntelHex(text),
        throwsA(isA<FirmwareFormatException>()),
      );
    });

    test('kein Doppelpunkt am Zeilenanfang', () {
      expect(
        () => parseIntelHex('0400000001020304F2\n'),
        throwsA(isA<FirmwareFormatException>()),
      );
    });
  });

  group('BIN und ELF', () {
    test('BIN liegt ab der Basisadresse', () {
      final img = imageFromBin(
        Uint8List.fromList([1, 2, 3]),
        baseAddress: 0x08000000,
      );
      expect(img.startAddress, 0x08000000);
      expect(img.totalBytes, 3);
    });

    test('ELF: PT_LOAD an der physischen Adresse', () {
      final img = parseElf(
        _elf([
          (0x08000000, [1, 2, 3, 4]),
          (0x08000004, [5, 6, 7, 8]), // .data-Initwerte direkt dahinter
        ], entry: 0x08000101),
      );
      expect(img.segments.single.data, [1, 2, 3, 4, 5, 6, 7, 8]);
      expect(img.entryPoint, 0x08000101);
      expect(img.format, 'ELF');
    });

    test('ELF für andere Architektur wird abgelehnt', () {
      final bytes = _elf([
        (0, [1]),
      ]);
      bytes[0x12] = 62; // x86-64
      expect(() => parseElf(bytes), throwsA(isA<FirmwareFormatException>()));
    });
  });

  group('Formaterkennung', () {
    final hex = Uint8List.fromList(
      ascii.encode(
        toIntelHex({
          0x08000000: [9, 9, 9, 9],
        }),
      ),
    );

    test('HEX an Endung und Inhalt', () {
      expect(loadFirmware('a.hex', hex, binBase: 0).format, 'Intel HEX');
      expect(loadFirmware('a.txt', hex, binBase: 0).format, 'Intel HEX');
    });

    test('ELF an der Magic-Nummer, egal welche Endung', () {
      final elf = _elf([
        (0x08000000, [1, 2, 3, 4]),
      ]);
      expect(loadFirmware('sketch.ino.elf', elf, binBase: 0).format, 'ELF');
      expect(loadFirmware('download', elf, binBase: 0).format, 'ELF');
    });

    test('sonst BIN ab binBase', () {
      final img = loadFirmware(
        'sketch.bin',
        Uint8List.fromList([0, 0, 4, 0x20]),
        binBase: 0x08000000,
      );
      expect(img.format, 'BIN');
      expect(img.vectorsAt(0x08000000), isNull); // nur 4 Byte
    });
  });
}
