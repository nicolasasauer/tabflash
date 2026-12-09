import '../dap_core/swd.dart';
import '../formats/firmware_image.dart';

/// Phasen beim Flashen.
enum FlashPhase {
  prepare('Vorbereiten'),
  write('Löschen und Schreiben'),
  verify('Prüfen');

  const FlashPhase(this.label);
  final String label;
}

/// Fortschritt beim Flashen: [done] von [total] Byte der aktuellen Phase.
class FlashProgress {
  const FlashProgress(this.phase, this.done, this.total);
  final FlashPhase phase;
  final int done;
  final int total;
  double get fraction => total == 0 ? 0 : done / total;
}

/// Ergebnis eines erfolgreichen Flash-Vorgangs.
class FlashResult {
  const FlashResult({
    required this.pages,
    required this.bytes,
    required this.verified,
    required this.writeTime,
    required this.verifyTime,
  });

  /// Gelöschte und neu geschriebene Seiten.
  final int pages;

  /// Datenbytes aus der Firmware.
  final int bytes;
  final bool verified;
  final Duration writeTime;
  final Duration verifyTime;
}

/// Fehler beim Löschen, Schreiben oder Prüfen.
class FlashException implements Exception {
  FlashException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Gemeinsame Schnittstelle der Ziel-Chips.
abstract interface class FlashTarget {
  String get name;

  /// Erste Adresse des internen Flash.
  int get flashBase;

  /// Größe des internen Flash in Byte.
  int get flashSize;

  /// Kleinste löschbare Einheit in Byte.
  int get pageSize;

  /// Liest die Geräteinformationen aus dem Chip.
  Future<Map<String, String>> readDeviceInfo(MemAp ap);

  /// Löscht die betroffenen Seiten, schreibt [image] und prüft optional.
  ///
  /// Der Kern muss angehalten sein (am besten per Reset mit Halt, damit
  /// keine Firmware den Flash-Controller sperrt oder umkonfiguriert).
  Future<FlashResult> program(
    MemAp ap,
    FirmwareImage image, {
    bool verify = true,
    void Function(FlashProgress progress)? onProgress,
    void Function(String line)? log,
  });
}
