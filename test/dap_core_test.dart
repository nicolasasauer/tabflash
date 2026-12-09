import 'package:flutter_test/flutter_test.dart';
import 'package:tabflash/dap_core/cmsis_dap.dart';
import 'package:tabflash/dap_core/swd.dart';

import 'support/simulated_dap.dart';

void main() {
  group('CmsisDap', () {
    test('readInfo liest Strings, Fähigkeiten und setzt Paketgröße', () async {
      final sim = SimulatedDap(reportedPacketSize: 512)..packetSize = 64;
      final info = await CmsisDap(sim).readInfo();
      expect(info.protocolVersion, '2.0.0');
      expect(info.firmwareVersion, isNull);
      expect(info.product, 'Generic CMSIS-DAP Adapter');
      expect(info.packetCount, 2);
      expect(info.supportsSwd, isTrue);
      expect(info.supportsJtag, isFalse);
      expect(info.packetSize, 512);
      expect(sim.packetSize, 512);
      expect(info.toDisplayMap()['Paketgröße'], '512 Byte');
    });

    test('Transfer-Request-Byte kodiert APnDP, RnW und A[3:2]', () {
      expect(DapTransferRequest.readDp(0x0).requestByte, 0x02);
      expect(DapTransferRequest.writeDp(0x8, 0).requestByte, 0x08);
      expect(DapTransferRequest.readAp(0xC).requestByte, 0x0F);
      expect(DapTransferRequest.writeAp(0x4, 0).requestByte, 0x05);
    });

    test('Transfer wird bei kleiner Paketgröße aufgeteilt', () async {
      final sim = SimulatedDap();
      final dp = DebugPort(CmsisDap(sim));
      await dp.connect();
      sim.packetSize = 16; // 3 Byte Kopf + max. 2 Writes
      sim.commands.clear();
      await dp.dap.transfer([
        for (var i = 0; i < 5; i++) DapTransferRequest.writeDp(0x8, 0),
      ]);
      final transfers = sim.commands
          .where((c) => c[0] == DapCmd.transfer)
          .toList();
      expect(transfers.length, 3);
      expect(transfers.map((c) => c[2]), [2, 2, 1]);
    });

    test('swjSequence teilt Sequenzen über 256 Bit', () async {
      final sim = SimulatedDap();
      await CmsisDap(sim).swjSequence(List.filled(40, 0xFF)); // 320 Bit
      final seqs = sim.commands
          .where((c) => c[0] == DapCmd.swjSequence)
          .toList();
      expect(seqs.length, 2);
      expect(seqs[0][1], 0); // 0 = 256 Bit
      expect(seqs[0].length, 2 + 32);
      expect(seqs[1][1], 64);
    });

    test('Kommando größer als Paket wird abgelehnt', () async {
      final sim = SimulatedDap()..packetSize = 4;
      expect(
        () => CmsisDap(sim).swjClock(1000000),
        throwsA(isA<DapCommandException>()),
      );
    });
  });

  group('DebugPort', () {
    test(
      'connect per JTAG-to-SWD liest DPIDR und schaltet Domains ein',
      () async {
        final sim = SimulatedDap();
        final logs = <String>[];
        final dp = DebugPort(CmsisDap(sim), log: logs.add);
        final id = await dp.connect();
        expect(id.raw, 0x6BA02477);
        expect(id.isArm, isTrue);
        expect(id.version, 2);
        expect(sim.lineState, SimLineState.swd);
        expect(logs.any((l) => l.startsWith('Power-up OK')), isTrue);
        expect(logs.where((l) => l.contains('Dormant')), isEmpty);
      },
    );

    test('connect fällt auf Dormant-to-SWD zurück', () async {
      final sim = SimulatedDap(
        initialState: SimLineState.dormant,
        acceptsJtagToSwd: false,
      );
      final logs = <String>[];
      final id = await DebugPort(CmsisDap(sim), log: logs.add).connect();
      expect(id.raw, 0x6BA02477);
      expect(logs, contains('SWJ-Sequenz: Dormant-to-SWD'));
    });

    test('ohne Ziel gibt es eine verständliche Fehlermeldung', () async {
      final sim = SimulatedDap(connected: false);
      await expectLater(
        DebugPort(CmsisDap(sim)).connect(),
        throwsA(
          isA<SwdException>().having(
            (e) => e.message,
            'message',
            contains('Kein SWD-Ziel'),
          ),
        ),
      );
    });

    test('Power-up wartet auf beide ACK-Bits', () async {
      final sim = SimulatedDap(powerUpPolls: 5);
      await DebugPort(CmsisDap(sim)).connect();
      final ctrlReads = sim.commands
          .where((c) => c[0] == DapCmd.transfer && c[3] == 0x06)
          .length;
      expect(ctrlReads, 6);
    });

    test('MEM-AP finden und CPUID eines Cortex-M33 lesen', () async {
      final sim = SimulatedDap();
      final dp = DebugPort(CmsisDap(sim));
      await dp.connect();
      final ap = await dp.findMemAp();
      expect(ap.apsel, 0);
      expect(ap.idr.isMemAp, isTrue);
      expect(ap.csw! & 0x37, 0x12);
      final cpuid = await ap.readCpuId();
      expect(cpuid.isCortexM33, isTrue);
      expect(cpuid.toString(), contains('Cortex-M33 r0p4'));
    });

    test('nimmt den ersten MEM-AP, auch wenn AP0 keiner ist', () async {
      final sim = SimulatedDap(
        apIdrs: {0: 0x14770000 | (0x1 << 13), 1: 0x84770001},
      );
      final dp = DebugPort(CmsisDap(sim));
      await dp.connect();
      final ap = await dp.findMemAp();
      expect(ap.apsel, 1);
    });

    test('gesperrter Chip: AP-Zugriff FAULT, Fehler wird gemeldet', () async {
      final sim = SimulatedDap(debugLocked: true);
      final logs = <String>[];
      final dp = DebugPort(CmsisDap(sim), log: logs.add);
      await dp.connect();
      await expectLater(dp.findMemAp(), throwsA(isA<SwdException>()));
      expect(logs.any((l) => l.contains('FAULT')), isTrue);
    });

    test('write32/read32 mit SELECT-Cache', () async {
      final sim = SimulatedDap();
      final dp = DebugPort(CmsisDap(sim));
      await dp.connect();
      final ap = await dp.findMemAp();
      await ap.write32(0x20000000, 0xCAFEBABE);
      expect(await ap.read32(0x20000000), 0xCAFEBABE);
      expect(sim.memory[0x20000000], 0xCAFEBABE);
    });
  });

  group('Dekodierung', () {
    test('DPIDR', () {
      final d = Dpidr(0x6BA02477);
      expect(d.revision, 6);
      expect(d.partNo, 0xBA);
      expect(d.designer, 0x23B);
      expect(d.toString(), contains('DPv2'));
    });

    test('AP-IDR', () {
      final a = ApIdr(0, 0x84770001);
      expect(a.isMemAp, isTrue);
      expect(a.typeName, 'AHB3-AP');
      expect(a.designer, 0x23B);
    });

    test('CPUID', () {
      final c = CpuId(0x410FC241);
      expect(c.coreName, 'Cortex-M4');
      expect(c.isCortexM33, isFalse);
    });

    test('DapAck.describe', () {
      expect(DapAck.describe(0x04), 'FAULT');
      expect(DapAck.describe(0x09), 'OK, SWD-Protokollfehler');
    });
  });

  group('Match-Transfers', () {
    test('Request-Bytes nach CMSIS-DAP-Referenz', () {
      final m = DapTransferRequest.matchAp(0xC, 0x8);
      expect(m.requestByte, 0x1F); // AP, Read, A=0xC, Match Value
      expect(m.returnsData, isFalse);
      expect(m.requestLength, 5);
      final mask = DapTransferRequest.setMatchMask(0x21);
      expect(mask.requestByte, 0x20);
      expect(mask.responseLength, 0);
      final out = <int>[];
      mask.encodeTo(out);
      expect(out, [0x20, 0x21, 0, 0, 0]);
    });

    test('Mismatch wird als solcher gemeldet', () async {
      final sim = SimulatedDap();
      final dp = DebugPort(CmsisDap(sim));
      await dp.connect();
      // match_retry ist nach connect 0 -> sofort Mismatch
      await expectLater(
        dp.dap.transfer([
          DapTransferRequest.setMatchMask(0xFFFFFFFF),
          DapTransferRequest.matchAp(0xC, 0x12345678),
        ]),
        throwsA(
          isA<DapTransferException>().having(
            (e) => e.isMismatch,
            'isMismatch',
            isTrue,
          ),
        ),
      );
    });
  });
}
