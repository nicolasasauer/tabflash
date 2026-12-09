import 'package:flutter/services.dart';

/// Eine vom Nutzer gewählte Datei.
class PickedFile {
  const PickedFile(this.name, this.bytes);
  final String name;
  final Uint8List bytes;
}

/// Dateiauswahl über `FileBridge.kt` (Storage Access Framework).
class FileBridge {
  FileBridge({MethodChannel? methods})
    : _methods = methods ?? const MethodChannel('tabflash/files');

  final MethodChannel _methods;

  /// Öffnet die Systemauswahl. `null`, wenn der Nutzer abbricht.
  Future<PickedFile?> pickFile() async {
    final r = await _methods.invokeMapMethod<String, Object?>('pickFile');
    if (r == null) return null;
    return PickedFile(r['name']! as String, r['bytes']! as Uint8List);
  }
}
