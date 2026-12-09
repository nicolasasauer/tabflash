import 'dart:typed_data';

/// Überträgt ein CMSIS-DAP-Kommando an den Debug-Adapter und liefert die
/// Antwort.
///
/// Bei CMSIS-DAP v2 (Bulk) ist das ein Bulk-OUT-Paket gefolgt von einem
/// Bulk-IN-Paket. Die Implementierung auf dem Gerät steckt in
/// `lib/usb/usb_dap_transport.dart`, für Tests gibt es `SimulatedDap`.
abstract interface class DapTransport {
  /// Maximale Paketgröße in Byte. Bis `DAP_Info(0xFF)` gelesen wurde, gilt
  /// die Bulk-Endpunktgröße.
  int get packetSize;
  set packetSize(int value);

  /// Sendet [request] und liefert die Antwort des Adapters.
  Future<Uint8List> exchange(Uint8List request);
}

class DapTransportException implements Exception {
  DapTransportException(this.message);
  final String message;

  @override
  String toString() => 'DapTransportException: $message';
}
