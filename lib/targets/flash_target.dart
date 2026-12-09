import '../dap_core/swd.dart';

/// Gemeinsame Schnittstelle der Ziel-Chips. Ab M4 kommen Löschen,
/// Schreiben und Verifizieren dazu.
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
}
