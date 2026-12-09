import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabflash/dap_core/benchmark.dart';
import 'package:tabflash/dap_core/cmsis_dap.dart';
import 'package:tabflash/dap_core/cortex_m.dart';
import 'package:tabflash/dap_core/hexdump.dart';
import 'package:tabflash/dap_core/swd.dart';
import 'package:tabflash/targets/efr32mg24.dart';

import 'support/simulated_dap.dart';

Future<(SimulatedDap, MemAp)> _connected({
  SimResetBehavior reset = SimResetBehavior.clean,
}) async {
  final sim = SimulatedDap(resetBehavior: reset);
  final dp = DebugPort(CmsisDap(sim));
  await dp.connect();
  return (sim, await dp.findMemAp());
}

/// Alle TAR-Schreibzugriffe (DAP_Transfer, Write AP 0x04) in Reihenfolge.
List<int> _tarWrites(SimulatedDap sim) => [
  for (final c in sim.commands)
    if (c[0] == DapCmd.transfer && c[2] == 1 && c[3] == 0x05)
      c[4] | (c[5] << 8) | (c[6] << 16) | (c[7] << 24),
];

void main() {
  group('MemAp-Blockzugriff', () {
    test('Schreiben und Lesen über eine 1-KB-Grenze', () async {
      final (sim, ap) = await _connected();
      const base = 0x200003F0; // 4 Wörter vor der Grenze 0x20000400
      final values = [for (var i = 0; i < 64; i++) 0x11110000 + i];
      sim.commands.clear();
      await ap.writeBlock(base, values);
      expect(_tarWrites(sim), [0x200003F0, 0x20000400]);
      expect(sim.memory[0x20000400], 0x11110004);

      sim.commands.clear();
      expect(await ap.readBlock(base, 64), values);
      expect(_tarWrites(sim), [0x200003F0, 0x20000400]);
    });

    test('4 KB lesen ist ein einziger Batch', () async {
      final (sim, ap) = await _connected();
      sim.batchCalls = 0;
      final words = await ap.readBlock(0x08000000, 1024);
      expect(words.length, 1024);
      expect(sim.batchCalls, 1);
      // 4 TAR-Writes + 4 × ceil(256 / 15) Block-Reads (64-Byte-Pakete)
      expect(sim.batchedCommands, 4 + 4 * 18);
    });

    test('mehr als 4 KB wird in Stücken mit Fortschritt gelesen', () async {
      final (sim, ap) = await _connected();
      final progress = <int>[];
      sim.batchCalls = 0;
      await ap.readBlock(0x08000000, 2048 + 16, onProgress: progress.add);
      expect(progress, [4096, 8192, 8256]);
      expect(sim.batchCalls, 3);
    });

    test('readBytes liefert Little-Endian-Bytes', () async {
      final (_, ap) = await _connected();
      final b = await ap.readBytes(0x08000000, 8);
      expect(b, [0x00, 0x00, 0x04, 0x20, 0x01, 0x01, 0x00, 0x08]);
    });

    test('nicht ausgerichtete Adresse wird abgelehnt', () async {
      final (_, ap) = await _connected();
      expect(() => ap.readBlock(0x08000002, 1), throwsArgumentError);
    });

    test(
      'FAULT im Blocklesen wird als DapTransferException gemeldet',
      () async {
        final sim = SimulatedDap(debugLocked: true);
        final dp = DebugPort(CmsisDap(sim));
        await dp.connect();
        final ap = MemAp(dp, ApIdr(0, 0x84770001));
        await expectLater(
          ap.readBlock(0x08000000, 16),
          throwsA(
            isA<DapTransferException>().having((e) => e.isFault, 'FAULT', true),
          ),
        );
      },
    );
  });

  group('CortexM', () {
    test('anhalten und weiterlaufen', () async {
      final (sim, ap) = await _connected();
      final core = CortexM(ap);
      expect((await core.status()).halted, isFalse);
      final s = await core.halt();
      expect(s.halted, isTrue);
      expect(sim.coreHalted, isTrue);
      expect((await core.resume()).halted, isFalse);
      expect(sim.coreHalted, isFalse);
    });

    test(
      'Reset mit Halt hält an und schaltet Vector Catch wieder ab',
      () async {
        final (sim, ap) = await _connected();
        final s = await CortexM(ap).reset(halt: true);
        expect(s.halted, isTrue);
        expect(sim.resetCount, 1);
        expect(await ap.read32(Scs.demcr) & Demcr.vcCoreReset, 0);
      },
    );

    test('Reset ohne Halt lässt die Firmware laufen', () async {
      final (sim, ap) = await _connected();
      final core = CortexM(ap);
      await core.halt();
      final s = await core.reset();
      expect(s.halted, isFalse);
      expect(sim.coreHalted, isFalse);
      expect(sim.resetCount, 1);
    });

    test('Reset übersteht einen Sticky-FAULT', () async {
      final (sim, ap) = await _connected(reset: SimResetBehavior.stickyFault);
      final logs = <String>[];
      final s = await CortexM(ap, log: logs.add).reset(halt: true);
      expect(s.halted, isTrue);
      expect(logs.any((l) => l.contains('FAULT')), isTrue);
    });

    test('Reset baut eine abgerissene SWD-Verbindung neu auf', () async {
      final (sim, ap) = await _connected(reset: SimResetBehavior.dropsLink);
      final logs = <String>[];
      final s = await CortexM(ap, log: logs.add).reset(halt: true);
      expect(s.halted, isTrue);
      expect(sim.lineState, SimLineState.swd);
      // Erst kommt keine Antwort mehr, dann klappt es nach dem Neuaufbau.
      expect(logs.any((l) => l.contains('NO_ACK')), isTrue);
      // Danach funktioniert der Speicherzugriff wieder.
      expect((await ap.readCpuId()).isCortexM33, isTrue);
    });
  });

  group('EFR32MG24', () {
    test('DEVINFO dekodieren', () async {
      final (_, ap) = await _connected();
      final info = await const Efr32Mg24().readDeviceInfo(ap);
      expect(info['Chip'], 'EFR32MG24B220F1536');
      expect(info['Flash'], '1536 KB');
      expect(info['RAM'], '256 KB');
      expect(info['Flash-Seite'], '8 KB');
      expect(info['EUI-64'], '0123456789ABCDEF');
    });

    test('Flash-Layout stimmt mit DEVINFO überein', () {
      const t = Efr32Mg24();
      expect(t.flashSize, 1536 * 1024);
      expect(t.pageSize, 8 * 1024);
      expect(t.flashBase, 0x08000000);
    });
  });

  test('Benchmark findet funktionierende Pipeline-Tiefen', () async {
    final (sim, ap) = await _connected();
    sim.pipelineDepth = 1;
    final r = await runDapBenchmark(
      ap.dp.dap,
      ap,
      packetCount: 2,
      readAddr: 0x08000000,
      readBytes: 1024,
      commands: 5,
    );
    expect(r.workingDepths, {1, 2});
    expect(r.singleMs, isNotNull);
    expect(r.readKBps.keys, [1, 2]);
    expect(r.lines.last, startsWith('Empfehlung'));
    expect(sim.pipelineDepth, 1, reason: 'Tiefe wird zurückgesetzt');
  });

  test('Hexdump', () {
    final lines = hexdump(
      Uint8List.fromList([0x41, 0x42, 0x00, 0xFF, ...List.filled(14, 0x2E)]),
      baseAddress: 0x08000000,
    );
    expect(lines.length, 2);
    expect(lines[0], startsWith('08000000  41 42 00 ff 2e'));
    expect(lines[0], endsWith('AB..............'));
    expect(lines[1], startsWith('08000010  2e 2e'));
  });

  group('TrustZone (M3-Befund am Board)', () {
    test('Secure-Debug erlaubt: HNONSEC wird gelöscht, Flash lesbar', () async {
      final (_, ap) = await _connected();
      expect(ap.csw! & MemAp.cswHnonsec, 0);
      expect(ap.csw, 0x03800052);
      expect(await ap.read32(0x08000000), 0x20040000);
    });

    test('ohne Secure-Debug bleibt HNONSEC, FAULT reißt nichts mit', () async {
      // SDEVICEEN (Bit 23) = 0: Secure-Zugriff nicht erlaubt.
      final sim = SimulatedDap(cswReset: 0x43000042);
      final dp = DebugPort(CmsisDap(sim));
      await dp.connect();
      final ap = await dp.findMemAp();
      expect(ap.csw! & MemAp.cswHnonsec, MemAp.cswHnonsec);
      await expectLater(
        ap.readBlock(0x0FE08000, 4),
        throwsA(isA<DapTransferException>()),
      );
      // Früher scheiterte danach jeder Zugriff am Sticky-Fehler.
      expect((await ap.readCpuId()).isCortexM33, isTrue);
      expect((await CortexM(ap).halt()).halted, isTrue);
    });
  });
}
