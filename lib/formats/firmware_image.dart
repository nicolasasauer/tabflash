import 'dart:typed_data';

/// Fehler beim Einlesen einer Firmware-Datei.
class FirmwareFormatException implements Exception {
  FirmwareFormatException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Ein zusammenhängender Speicherbereich einer Firmware.
class FirmwareSegment {
  FirmwareSegment(this.address, this.data);

  final int address;
  final Uint8List data;

  int get end => address + data.length;

  @override
  String toString() =>
      '0x${address.toRadixString(16).padLeft(8, '0')}–'
      '0x${(end - 1).toRadixString(16).padLeft(8, '0')} '
      '(${data.length} Byte)';
}

/// Eine geladene Firmware: sortierte, überlappungsfreie Segmente.
class FirmwareImage {
  FirmwareImage._(this.segments, {this.entryPoint, required this.format});

  /// Baut ein Image aus beliebigen Stücken. Aneinandergrenzende Stücke werden
  /// verschmolzen; Überlappungen mit unterschiedlichem Inhalt sind ein Fehler.
  factory FirmwareImage.fromChunks(
    Iterable<FirmwareSegment> chunks, {
    int? entryPoint,
    required String format,
  }) {
    final sorted = chunks.where((c) => c.data.isNotEmpty).toList()
      ..sort((a, b) => a.address.compareTo(b.address));
    final out = <FirmwareSegment>[];
    var curAddr = -1;
    BytesBuilder? cur;
    for (final c in sorted) {
      if (cur != null && c.address < curAddr + cur.length) {
        // Überlappung: identischer Inhalt ist erlaubt.
        final existing = cur.toBytes();
        final start = c.address - curAddr;
        for (var i = 0; i < c.data.length; i++) {
          final pos = start + i;
          if (pos < existing.length && existing[pos] != c.data[i]) {
            throw FirmwareFormatException(
              'Bereiche überlappen mit unterschiedlichem Inhalt bei '
              '0x${(c.address + i).toRadixString(16)}',
            );
          }
        }
        final tail = existing.length - start;
        if (tail < c.data.length) cur.add(c.data.sublist(tail));
        continue;
      }
      if (cur != null && c.address == curAddr + cur.length) {
        cur.add(c.data);
        continue;
      }
      if (cur != null) out.add(FirmwareSegment(curAddr, cur.toBytes()));
      curAddr = c.address;
      cur = BytesBuilder(copy: false)..add(c.data);
    }
    if (cur != null) out.add(FirmwareSegment(curAddr, cur.toBytes()));
    if (out.isEmpty) {
      throw FirmwareFormatException('Datei enthält keine Daten');
    }
    return FirmwareImage._(
      List.unmodifiable(out),
      entryPoint: entryPoint,
      format: format,
    );
  }

  final List<FirmwareSegment> segments;

  /// Startadresse aus der Datei (HEX-Record 05 / ELF e_entry), falls vorhanden.
  final int? entryPoint;

  /// Erkanntes Format, z. B. "Intel HEX".
  final String format;

  int get startAddress => segments.first.address;
  int get endAddress => segments.last.end;

  /// Anzahl der Datenbytes (ohne Lücken).
  int get totalBytes => segments.fold(0, (s, e) => s + e.data.length);

  /// Die ersten zwei Wörter (Stack-Pointer, Reset-Vektor), wenn das Image
  /// an [base] beginnt – zur Plausibilitätsprüfung einer Vektortabelle.
  (int, int)? vectorsAt(int base) {
    for (final s in segments) {
      if (s.address == base && s.data.length >= 8) {
        final v = ByteData.sublistView(s.data);
        return (v.getUint32(0, Endian.little), v.getUint32(4, Endian.little));
      }
    }
    return null;
  }
}
