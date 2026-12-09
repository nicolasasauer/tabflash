import 'dart:typed_data';

import 'cmsis_dap.dart';
import 'swd.dart';

/// Ergebnis von [runDapBenchmark].
class DapBenchmarkResult {
  final lines = <String>[];

  /// Mittlere Zeit je Kommando, einzeln über den Plattform-Kanal (ms).
  double? singleMs;

  /// Mittlere Zeit je Kommando im Batch, je Pipeline-Tiefe (ms).
  final batchMs = <int, double>{};

  /// Lesedurchsatz je Pipeline-Tiefe (KB/s).
  final readKBps = <int, double>{};

  /// Tiefen, die fehlerfrei und mit identischen Daten liefen.
  final workingDepths = <int>{};

  int get bestDepth => workingDepths.isEmpty
      ? 1
      : (readKBps.entries.where((e) => workingDepths.contains(e.key)).toList()
              ..sort((a, b) => b.value.compareTo(a.value)))
            .first
            .key;
}

/// Misst, wo die Zeit pro DAP-Kommando bleibt:
///
/// 1. einzelne Kommandos (je ein Plattform-Aufruf),
/// 2. dieselben Kommandos als Batch (ein Plattform-Aufruf, nur USB),
/// 3. Blocklesen von [readBytes] Byte ab [readAddr],
///
/// und wiederholt 2 und 3 mit Pipelining, wenn der Adapter mehr als ein
/// Paket puffert. Die gelesenen Daten müssen bei allen Tiefen gleich sein.
Future<DapBenchmarkResult> runDapBenchmark(
  CmsisDap dap,
  MemAp ap, {
  required int packetCount,
  required int readAddr,
  int readBytes = 4096,
  int commands = 40,
}) async {
  final r = DapBenchmarkResult();
  final savedLog = dap.log;
  final savedDepth = dap.transport.pipelineDepth;
  dap.log = null; // Logging würde die Messung verfälschen.
  try {
    final sw = Stopwatch()..start();
    for (var i = 0; i < commands; i++) {
      await dap.info(DapInfoId.packetSize);
    }
    r.singleMs = sw.elapsedMicroseconds / 1000 / commands;
    r.lines.add(
      'Einzeln: ${r.singleMs!.toStringAsFixed(1)} ms je Kommando '
      '(Kanal + USB)',
    );

    Uint8List? reference;
    final depths = [1, if (packetCount >= 2) 2];
    for (final depth in depths) {
      dap.transport.pipelineDepth = depth;
      try {
        final expected = await dap.info(DapInfoId.packetSize);
        final b = DapBatch(dap.packetSize);
        var mismatches = 0;
        for (var i = 0; i < commands; i++) {
          b.raw(
            [DapCmd.info, DapInfoId.packetSize],
            onResponse: (resp) {
              if (resp.length < 4 ||
                  resp[2] != expected![0] ||
                  resp[3] != expected[1]) {
                mismatches++;
              }
            },
          );
        }
        sw.reset();
        await dap.run(b);
        final ms = sw.elapsedMicroseconds / 1000 / commands;
        r.batchMs[depth] = ms;

        sw.reset();
        final data = await ap.readBytes(readAddr, readBytes);
        final kbps = readBytes / 1024 / (sw.elapsedMicroseconds / 1e6);
        r.readKBps[depth] = kbps;

        final same = reference == null || _equal(reference, data);
        reference ??= data;
        if (mismatches == 0 && same) r.workingDepths.add(depth);
        r.lines.add(
          'Batch, Tiefe $depth: ${ms.toStringAsFixed(2)} ms je Kommando, '
          'Lesen ${kbps.toStringAsFixed(1)} KB/s'
          '${mismatches > 0 ? ', $mismatches falsche Antworten' : ''}'
          '${same ? '' : ', Daten weichen ab!'}',
        );
      } catch (e) {
        r.lines.add('Tiefe $depth fehlgeschlagen: $e');
        dap.transport.pipelineDepth = 1;
        await ap.dp.clearErrors();
      }
    }
    final best = r.bestDepth;
    final kbps = r.readKBps[best];
    if (kbps != null && kbps > 0) {
      final blinkS = 100 / kbps;
      final fullS = 1536 / kbps;
      r.lines.add(
        'Empfehlung: Tiefe $best. Hochgerechnet (nur Lesen): 100 KB in '
        '${blinkS.toStringAsFixed(0)} s, 1,5 MB in '
        '${(fullS / 60).toStringAsFixed(1)} min',
      );
    }
    return r;
  } finally {
    dap.log = savedLog;
    dap.transport.pipelineDepth = savedDepth;
  }
}

bool _equal(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
