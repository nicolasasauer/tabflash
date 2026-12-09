import 'dart:typed_data';

import 'firmware_image.dart';

/// Eine Rohdatei (.bin) enthält keine Adressen; sie wird ab [baseAddress]
/// abgelegt (beim MG24 typisch der Flash-Anfang 0x08000000).
FirmwareImage imageFromBin(Uint8List bytes, {required int baseAddress}) {
  if (bytes.isEmpty) throw FirmwareFormatException('Datei ist leer');
  return FirmwareImage.fromChunks([
    FirmwareSegment(baseAddress, bytes),
  ], format: 'BIN');
}
