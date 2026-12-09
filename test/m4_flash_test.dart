import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabflash/dap_core/cmsis_dap.dart';
import 'package:tabflash/dap_core/swd.dart';
import 'package:tabflash/formats/firmware_loader.dart';
import 'package:tabflash/targets/efr32mg24.dart';
import 'package:tabflash/targets/efr32mg24_msc.dart';
import 'package:tabflash/targets/flash_target.dart';

import 'support/hex_writer.dart';
import 'support/simulated_dap.dart';

const _target = Efr32Mg24();

Future<(SimulatedDap, MemAp)> _connected(SimulatedDap sim) async {
  final dp = DebugPort(CmsisDap(sim));
  await dp.connect();
  return (sim, await dp.findMemAp());
}

FirmwareImage _image(Map<int, List<int>> blocks) => FirmwareImage.fromChunks([
  for (final e in blocks.entries)
    FirmwareSegment(e.key, Uint8List.fromList(e.value)),
], format: 'Test');

List<int> _pattern(int n, [int seed = 1]) => [
  for (var i = 0; i < n; i++) (i * 7 + seed * 31 + (i >> 8)) & 0xFF,
];

int _word(SimulatedDap sim, int addr) =>
    sim.memory[addr] ?? (SimulatedDap.isFlash(addr) ? 0xFFFFFFFF : 0);

List<int> _bytes(SimulatedDap sim, int addr, int n) => [
  for (var a = addr; a < addr + n; a++)
    (_word(sim, a & ~3) >> ((a & 3) * 8)) & 0xFF,
];

void main() {
  group('EFR32MG24 flashen (MSC)', () {
    test('Image schreiben, prüfen, MSC danach wieder gesperrt', () async {
      final (sim, ap) = await _connected(SimulatedDap());
      final data = _pattern(3000);
      final log = <String>[];
      final r = await _target.program(
        ap,
        _image({0x08000000: data}),
        log: log.add,
      );
      expect(r.pages, 1);
      expect(r.bytes, 3000);
      expect(r.verified, isTrue);
      expect(_bytes(sim, 0x08000000, 3000), data);
      expect(sim.erasedPages, [0x08000000]);
      expect(sim.cmuClkEn1 & Cmu.clkEn1Msc, isNot(0)); // Takt eingeschaltet
      expect(sim.mscRegLocked, isTrue);
      expect(sim.mscWriteEnabled, isFalse);
      expect(sim.wdataOverflows, 0);
      expect(sim.directFlashWrites, 0);
      expect(log.join('\n'), contains('Prüfung OK'));
    });

    test('Rest einer teilweise belegten Seite bleibt erhalten', () async {
      final sim = SimulatedDap();
      sim.memory[0x08001000] =
          0x12345678; // gleiche Seite, außerhalb des Images
      sim.memory[0x08001FFC] = 0xCAFEBABE;
      final (_, ap) = await _connected(sim);
      await _target.program(ap, _image({0x08000000: _pattern(16)}));
      expect(sim.memory[0x08001000], 0x12345678);
      expect(sim.memory[0x08001FFC], 0xCAFEBABE);
      expect(_bytes(sim, 0x08000000, 16), _pattern(16));
    });

    test(
      'nur berührte Seiten werden gelöscht, auch über Seitengrenzen',
      () async {
        final sim = SimulatedDap();
        sim.memory[0x08006000] = 0x11111111; // Seite 3, nicht im Image
        final (_, ap) = await _connected(sim);
        final a = _pattern(0x2100, 2); // Seite 0 ganz und Anfang von Seite 1
        final b = _pattern(64, 3);
        await _target.program(ap, _image({0x08000000: a, 0x0800A010: b}));
        expect(sim.erasedPages, [0x08000000, 0x08002000, 0x0800A000]);
        expect(_bytes(sim, 0x08000000, a.length), a);
        expect(_bytes(sim, 0x0800A010, 64), b);
        expect(sim.memory[0x08006000], 0x11111111);
      },
    );

    test('Fortschritt für Schreiben und Prüfen bis 100 %', () async {
      final (_, ap) = await _connected(SimulatedDap());
      final events = <FlashProgress>[];
      await _target.program(
        ap,
        _image({0x08000000: _pattern(0x4000)}),
        onProgress: events.add,
      );
      final write = events.where((e) => e.phase == FlashPhase.write);
      final verify = events.where((e) => e.phase == FlashPhase.verify);
      expect(write.last.fraction, 1.0);
      expect(verify.last.fraction, 1.0);
      expect(write.map((e) => e.done), [0, 0x2000, 0x4000]);
    });

    test('langsames Löschen: Host wartet nach Mismatch weiter', () async {
      // Mehr BUSY-Lesungen, als der Adapter per Match-Retry abwartet.
      final sim = SimulatedDap(eraseBusyReads: Efr32Mg24Flash.matchRetry * 3);
      final (_, ap) = await _connected(sim);
      await _target.program(ap, _image({0x08000000: _pattern(64)}));
      expect(_bytes(sim, 0x08000000, 64), _pattern(64));
    });

    test(
      'Adresse außerhalb des Flash wird vor dem Löschen abgelehnt',
      () async {
        final (sim, ap) = await _connected(SimulatedDap());
        await expectLater(
          _target.program(ap, _image({0x20000000: _pattern(16)})),
          throwsA(
            isA<FlashException>().having(
              (e) => e.message,
              'message',
              contains('außerhalb des Flash'),
            ),
          ),
        );
        expect(sim.erasedPages, isEmpty);
      },
    );

    test('gesperrte Seite: klare Meldung, MSC wieder gesperrt', () async {
      final sim = SimulatedDap(lockedPages: {0x08000000});
      final (_, ap) = await _connected(sim);
      await expectLater(
        _target.program(ap, _image({0x08000000: _pattern(16)})),
        throwsA(
          isA<FlashException>().having(
            (e) => e.message,
            'message',
            contains('gesperrt'),
          ),
        ),
      );
      expect(sim.mscRegLocked, isTrue);
      expect(sim.mscWriteEnabled, isFalse);
    });

    test('Prüfung findet ein defektes Wort', () async {
      final sim = SimulatedDap()..brokenFlashWords.add(0x08000010);
      final (_, ap) = await _connected(sim);
      await expectLater(
        _target.program(ap, _image({0x08000000: List.filled(32, 0xAB)})),
        throwsA(
          isA<FlashException>().having(
            (e) => e.message,
            'message',
            contains('Prüfung fehlgeschlagen bei 0x08000010'),
          ),
        ),
      );
    });

    test('gelöschte Wörter (0xFFFFFFFF) werden übersprungen', () async {
      final (sim, ap) = await _connected(SimulatedDap());
      final data = [
        ...List.filled(16, 0x01),
        ...List.filled(4096, 0xFF), // lange Lücke -> zwei Bursts
        ...List.filled(16, 0x02),
      ];
      sim.commands.clear();
      await _target.program(ap, _image({0x08000000: data}));
      expect(_bytes(sim, 0x08000000, data.length), data);
      // WDATA-Writes zählen: Request 0x09 (AP-Write auf BD2) in DAP_Transfer
      var wdata = 0;
      for (final c in sim.commands.where((c) => c[0] == DapCmd.transfer)) {
        var p = 3;
        for (var i = 0; i < c[2]; i++) {
          final r = c[p++];
          if (r == 0x09) wdata++;
          if (r & 0x02 == 0 || r & 0x10 != 0) p += 4;
        }
      }
      expect(wdata, 8); // 2 × 4 Wörter statt 1028
    });

    test('langsames WDATAREADY wartet der Adapter per Match ab', () async {
      final sim = SimulatedDap(wordBusyReads: 6);
      final (_, ap) = await _connected(sim);
      final data = _pattern(512, 4);
      await _target.program(ap, _image({0x08000000: data}));
      expect(_bytes(sim, 0x08000000, 512), data);
      expect(sim.wdataOverflows, 0);
    });

    test('mit Pipeline-Tiefe 2 identisch', () async {
      final sim = SimulatedDap()..pipelineDepth = 2;
      final (_, ap) = await _connected(sim);
      final data = _pattern(0x2000, 5);
      await _target.program(ap, _image({0x08000000: data}));
      expect(_bytes(sim, 0x08000000, data.length), data);
    });

    test('HEX-Datei bis in den Flash', () async {
      final (sim, ap) = await _connected(SimulatedDap());
      final data = _pattern(1000, 9);
      final hex = Uint8List.fromList(
        ascii.encode(toIntelHex({0x08000000: data})),
      );
      final img = loadFirmware('blink.ino.hex', hex, binBase: 0x08000000);
      await _target.program(ap, img);
      expect(_bytes(sim, 0x08000000, 1000), data);
    });
  });
}
