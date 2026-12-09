import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabflash/dap_core/cmsis_dap.dart';
import 'package:tabflash/dap_core/dap_transport.dart';
import 'package:tabflash/dap_core/swd.dart';

/// Spielt einen echten DAP-Mitschnitt ab: Jede Anfrage muss Byte für Byte
/// der aufgezeichneten entsprechen, die Antwort kommt aus der Aufnahme.
///
/// Damit prüft die CI gegen das echte Board statt nur gegen das eigene
/// Modell. Neue Mitschnitte: In der App „DAP-Rohdaten loggen“ einschalten,
/// Log kopieren, die Zeilen mit `>` und `<` in `test/fixtures/` ablegen.
class ReplayDap extends DapTransport {
  ReplayDap(this.steps);

  factory ReplayDap.fromLog(String path) {
    List<int> bytes(String line) => [
      for (final h in line.split(' ').where((x) => x.isNotEmpty))
        int.parse(h, radix: 16),
    ];
    final steps = <(List<int>, List<int>)>[];
    List<int>? pending;
    for (final raw in File(path).readAsLinesSync()) {
      final m = RegExp(r'^\S+ ([<>]) (.*)$').firstMatch(raw.trim());
      if (m == null) continue;
      if (m[1] == '>') {
        pending = bytes(m[2]!);
      } else {
        steps.add((pending!, bytes(m[2]!)));
        pending = null;
      }
    }
    return ReplayDap(steps);
  }

  final List<(List<int>, List<int>)> steps;
  int position = 0;

  @override
  int packetSize = 64;

  bool get finished => position == steps.length;

  @override
  Future<Uint8List> exchange(Uint8List request) async {
    if (position >= steps.length) {
      fail('Mehr Anfragen als im Mitschnitt: ${_hex(request)}');
    }
    final (expected, response) = steps[position++];
    expect(
      _hex(request),
      _hex(expected),
      reason: 'Anfrage Nr. $position weicht vom echten Board ab',
    );
    return Uint8List.fromList(response);
  }

  static String _hex(List<int> b) =>
      b.map((x) => x.toRadixString(16).padLeft(2, '0')).join(' ');
}

void main() {
  test('XIAO MG24: M1 + M2 genau wie am echten Board (2026-12-09)', () async {
    final replay = ReplayDap.fromLog('test/fixtures/xiao_mg24_m1_m2.log');
    final dap = CmsisDap(replay);

    final info = await dap.readInfo();
    expect(info.vendor, 'Alex Taradov');
    expect(info.product, 'Generic CMSIS-DAP Adapter');
    expect(info.serial, '9C24931E');
    expect(info.protocolVersion, '2.0.0');
    expect(info.firmwareVersion, isNull);
    expect(info.packetSize, 64);
    expect(info.packetCount, 2);
    expect(info.supportsSwd, isTrue);

    final dp = DebugPort(dap);
    final dpidr = await dp.connect();
    expect(dpidr.raw, 0x6BA02477);

    final ap = await dp.findMemAp();
    expect(ap.apsel, 0);
    expect(ap.csw, 0x03800052); // Secure-Zugriff (HNONSEC gelöscht)

    final cpuid = await ap.readCpuId();
    expect(cpuid.raw, 0x410FD214);
    expect(cpuid.isCortexM33, isTrue);

    await dap.hostStatus(type: 0, on: true);
    expect(replay.finished, isTrue, reason: 'Mitschnitt nicht ganz abgespielt');
  });
}
