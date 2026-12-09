import 'dart:typed_data';

/// Überträgt CMSIS-DAP-Kommandos an den Debug-Adapter.
///
/// Bei CMSIS-DAP v2 (Bulk) ist ein Kommando ein Bulk-OUT-Paket gefolgt von
/// einem Bulk-IN-Paket. Die Implementierung auf dem Gerät steckt in
/// `lib/usb/usb_dap_transport.dart`, für Tests gibt es `SimulatedDap`.
abstract class DapTransport {
  /// Maximale Paketgröße in Byte. Bis `DAP_Info(0xFF)` gelesen wurde, gilt
  /// die Bulk-Endpunktgröße.
  int get packetSize;
  set packetSize(int value);

  /// Wie viele Kommandos gleichzeitig unterwegs sein dürfen (Pipelining).
  /// Höchstens `DAP_Info(0xFE)` (Packet Count); 1 = streng abwechselnd.
  int pipelineDepth = 1;

  /// Sendet [request] und liefert die Antwort des Adapters.
  Future<Uint8List> exchange(Uint8List request);

  /// Sendet mehrere Kommandos, deren Antworten erst danach ausgewertet
  /// werden. Die Reihenfolge bleibt erhalten. Implementierungen können das
  /// in einem einzigen Plattform-Aufruf und mit Pipelining erledigen.
  Future<List<Uint8List>> exchangeBatch(List<Uint8List> requests) async => [
    for (final r in requests) await exchange(r),
  ];
}

class DapTransportException implements Exception {
  DapTransportException(this.message);
  final String message;

  @override
  String toString() => 'DapTransportException: $message';
}
