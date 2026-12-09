import 'dart:convert';
import 'dart:typed_data';

import 'dap_transport.dart';

/// Kommando-IDs und Konstanten von CMSIS-DAP.
///
/// Quelle: ARM CMSIS-DAP Reference, "Commands"
/// https://arm-software.github.io/CMSIS-DAP/latest/group__DAP__Commands__gr.html
abstract final class DapCmd {
  static const info = 0x00;
  static const hostStatus = 0x01;
  static const connect = 0x02;
  static const disconnect = 0x03;
  static const transferConfigure = 0x04;
  static const transfer = 0x05;
  static const transferBlock = 0x06;
  static const writeAbort = 0x08;
  static const delay = 0x09;
  static const resetTarget = 0x0A;
  static const swjPins = 0x10;
  static const swjClock = 0x11;
  static const swjSequence = 0x12;
  static const swdConfigure = 0x13;
}

/// IDs für `DAP_Info`. Quelle: CMSIS-DAP Reference, "DAP_Info".
abstract final class DapInfoId {
  static const vendor = 0x01;
  static const product = 0x02;
  static const serial = 0x03;
  static const protocolVersion = 0x04;
  static const targetDeviceVendor = 0x05;
  static const targetDeviceName = 0x06;
  static const targetBoardVendor = 0x07;
  static const targetBoardName = 0x08;
  static const firmwareVersion = 0x09;
  static const capabilities = 0xF0;
  static const packetCount = 0xFE;
  static const packetSize = 0xFF;
}

/// Port-Auswahl für `DAP_Connect`.
enum DapPort {
  defaultPort(0),
  swd(1),
  jtag(2);

  const DapPort(this.code);
  final int code;
}

/// ACK-Werte im Response-Byte von `DAP_Transfer` (Bits 0..2).
/// Quelle: CMSIS-DAP Reference, "DAP_Transfer", Transfer Response.
abstract final class DapAck {
  static const ok = 1;
  static const wait = 2;
  static const fault = 4;
  static const noAck = 7;
  static const protocolErrorBit = 0x08;
  static const mismatchBit = 0x10;

  static String describe(int response) {
    final ack = response & 0x07;
    final parts = <String>[
      switch (ack) {
        ok => 'OK',
        wait => 'WAIT',
        fault => 'FAULT',
        noAck => 'keine Antwort (NO_ACK)',
        _ => 'ACK=$ack',
      },
    ];
    if (response & protocolErrorBit != 0) parts.add('SWD-Protokollfehler');
    if (response & mismatchBit != 0) parts.add('Wert-Mismatch');
    return parts.join(', ');
  }
}

class DapCommandException implements Exception {
  DapCommandException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Ein `DAP_Transfer` ist an einem ACK ungleich OK gescheitert.
class DapTransferException implements Exception {
  DapTransferException(this.response, this.completed, this.request);

  /// Rohes Response-Byte des Adapters.
  final int response;

  /// Anzahl erfolgreich ausgeführter Einzeltransfers vor dem Fehler.
  final int completed;
  final String request;

  int get ack => response & 0x07;
  bool get isFault => ack == DapAck.fault;
  bool get isWait => ack == DapAck.wait;

  @override
  String toString() =>
      'Transfer fehlgeschlagen ($request): ${DapAck.describe(response)}, '
      '$completed Teil-Transfers ausgeführt';
}

/// Ein Einzeltransfer in einem `DAP_Transfer`-Kommando.
class DapTransferRequest {
  const DapTransferRequest._(this.ap, this.read, this.addr, this.value);

  factory DapTransferRequest.readDp(int addr) =>
      DapTransferRequest._(false, true, addr, null);
  factory DapTransferRequest.writeDp(int addr, int value) =>
      DapTransferRequest._(false, false, addr, value);
  factory DapTransferRequest.readAp(int addr) =>
      DapTransferRequest._(true, true, addr, null);
  factory DapTransferRequest.writeAp(int addr, int value) =>
      DapTransferRequest._(true, false, addr, value);

  final bool ap;
  final bool read;

  /// Registeradresse (nur Bits 2..3 werden übertragen).
  final int addr;
  final int? value;

  /// Request-Byte: Bit0 APnDP, Bit1 RnW, Bit2..3 A[3:2].
  int get requestByte => (ap ? 0x01 : 0) | (read ? 0x02 : 0) | (addr & 0x0C);

  @override
  String toString() =>
      '${read ? 'R' : 'W'} ${ap ? 'AP' : 'DP'}[0x${addr.toRadixString(16)}]'
      '${value != null ? ' = 0x${value!.toRadixString(16).padLeft(8, '0')}' : ''}';
}

/// Ergebnis von [CmsisDap.readInfo].
class DapProbeInfo {
  DapProbeInfo({
    this.vendor,
    this.product,
    this.serial,
    this.protocolVersion,
    this.firmwareVersion,
    this.targetDeviceVendor,
    this.targetDeviceName,
    this.boardVendor,
    this.boardName,
    required this.capabilities,
    required this.packetCount,
    required this.packetSize,
  });

  final String? vendor;
  final String? product;
  final String? serial;
  final String? protocolVersion;
  final String? firmwareVersion;
  final String? targetDeviceVendor;
  final String? targetDeviceName;
  final String? boardVendor;
  final String? boardName;
  final int capabilities;
  final int packetCount;
  final int packetSize;

  bool get supportsSwd => capabilities & 0x01 != 0;
  bool get supportsJtag => capabilities & 0x02 != 0;

  Map<String, String> toDisplayMap() => {
    'Hersteller': vendor ?? '–',
    'Produkt': product ?? '–',
    'Seriennummer': serial ?? '–',
    'CMSIS-DAP-Version': protocolVersion ?? '–',
    'Firmware': firmwareVersion ?? '–',
    'Ziel-Hersteller': ?targetDeviceVendor,
    'Ziel-Chip': ?targetDeviceName,
    'Board-Hersteller': ?boardVendor,
    'Board': ?boardName,
    'Fähigkeiten':
        '0x${capabilities.toRadixString(16)}'
        ' (${[if (supportsSwd) 'SWD', if (supportsJtag) 'JTAG'].join(', ')})',
    'Paketgröße': '$packetSize Byte',
    'Pakete gepuffert': '$packetCount',
  };
}

/// CMSIS-DAP-Kommandoschicht über einem [DapTransport].
class CmsisDap {
  CmsisDap(this.transport, {this.log});

  final DapTransport transport;

  /// Optionaler Logger für Rohdaten (Hex).
  final void Function(String line)? log;

  int get packetSize => transport.packetSize;

  Future<Uint8List> _cmd(List<int> request) async {
    final req = Uint8List.fromList(request);
    if (req.length > transport.packetSize) {
      throw DapCommandException(
        'Kommando 0x${req[0].toRadixString(16)} ist ${req.length} Byte lang, '
        'Paketgröße ${transport.packetSize}',
      );
    }
    log?.call('> ${_hex(req)}');
    final resp = await transport.exchange(req);
    log?.call('< ${_hex(resp)}');
    if (resp.isEmpty || resp[0] != req[0]) {
      throw DapCommandException(
        'Antwort passt nicht zu Kommando 0x${req[0].toRadixString(16)}: '
        '${_hex(resp)}',
      );
    }
    return resp;
  }

  static String _hex(List<int> b) {
    const max = 32;
    final s = b
        .take(max)
        .map((x) => x.toRadixString(16).padLeft(2, '0'))
        .join(' ');
    return b.length > max ? '$s … (${b.length} B)' : s;
  }

  void _checkStatus(Uint8List resp, String what) {
    if (resp.length < 2 || resp[1] != 0x00) {
      throw DapCommandException(
        '$what: Status 0x${resp.length > 1 ? resp[1].toRadixString(16) : '?'}'
        ' (erwartet DAP_OK)',
      );
    }
  }

  /// `DAP_Info`: liefert die Rohdaten oder `null`, wenn der Adapter den Wert
  /// nicht kennt (Länge 0).
  Future<Uint8List?> info(int id) async {
    final resp = await _cmd([DapCmd.info, id]);
    if (resp.length < 2) throw DapCommandException('DAP_Info: zu kurz');
    final len = resp[1];
    if (len == 0) return null;
    if (resp.length < 2 + len) {
      throw DapCommandException('DAP_Info($id): Länge $len, Antwort kürzer');
    }
    return Uint8List.sublistView(resp, 2, 2 + len);
  }

  Future<String?> infoString(int id) async {
    final raw = await info(id);
    if (raw == null) return null;
    // Strings sind laut Spezifikation null-terminiert.
    final end = raw.indexOf(0);
    return latin1.decode(end >= 0 ? raw.sublist(0, end) : raw).trim();
  }

  /// Liest alle bekannten Info-Felder und setzt die Paketgröße des
  /// Transports auf den gemeldeten Wert.
  Future<DapProbeInfo> readInfo() async {
    final sizeRaw = await info(DapInfoId.packetSize);
    final size = sizeRaw != null && sizeRaw.length >= 2
        ? sizeRaw[0] | (sizeRaw[1] << 8)
        : transport.packetSize;
    if (size > 0) transport.packetSize = size;
    final countRaw = await info(DapInfoId.packetCount);
    final capRaw = await info(DapInfoId.capabilities);
    return DapProbeInfo(
      vendor: await infoString(DapInfoId.vendor),
      product: await infoString(DapInfoId.product),
      serial: await infoString(DapInfoId.serial),
      protocolVersion: await infoString(DapInfoId.protocolVersion),
      firmwareVersion: await infoString(DapInfoId.firmwareVersion),
      targetDeviceVendor: await infoString(DapInfoId.targetDeviceVendor),
      targetDeviceName: await infoString(DapInfoId.targetDeviceName),
      boardVendor: await infoString(DapInfoId.targetBoardVendor),
      boardName: await infoString(DapInfoId.targetBoardName),
      capabilities: capRaw == null || capRaw.isEmpty ? 0 : capRaw[0],
      packetCount: countRaw == null || countRaw.isEmpty ? 1 : countRaw[0],
      packetSize: size,
    );
  }

  /// `DAP_HostStatus`: steuert die LEDs des Adapters (0 = Connect, 1 = Running).
  Future<void> hostStatus({required int type, required bool on}) async {
    final r = await _cmd([DapCmd.hostStatus, type, on ? 1 : 0]);
    _checkStatus(r, 'DAP_HostStatus');
  }

  /// `DAP_Connect`. Liefert den tatsächlich gewählten Port.
  Future<DapPort> connect(DapPort port) async {
    final r = await _cmd([DapCmd.connect, port.code]);
    final got = r.length > 1 ? r[1] : 0;
    return switch (got) {
      1 => DapPort.swd,
      2 => DapPort.jtag,
      _ => throw DapCommandException(
        'DAP_Connect(${port.name}) fehlgeschlagen (Antwort $got)',
      ),
    };
  }

  Future<void> disconnect() async {
    final r = await _cmd([DapCmd.disconnect]);
    _checkStatus(r, 'DAP_Disconnect');
  }

  /// `DAP_SWJ_Clock` in Hz.
  Future<void> swjClock(int hz) async {
    final r = await _cmd([
      DapCmd.swjClock,
      hz & 0xFF,
      (hz >> 8) & 0xFF,
      (hz >> 16) & 0xFF,
      (hz >> 24) & 0xFF,
    ]);
    _checkStatus(r, 'DAP_SWJ_Clock');
  }

  /// `DAP_TransferConfigure`.
  Future<void> transferConfigure({
    int idleCycles = 0,
    int waitRetry = 0x0100,
    int matchRetry = 0,
  }) async {
    final r = await _cmd([
      DapCmd.transferConfigure,
      idleCycles,
      waitRetry & 0xFF,
      waitRetry >> 8,
      matchRetry & 0xFF,
      matchRetry >> 8,
    ]);
    _checkStatus(r, 'DAP_TransferConfigure');
  }

  /// `DAP_SWD_Configure`: Turnaround 1 Takt, kein Data Phase.
  Future<void> swdConfigure({
    int turnaround = 1,
    bool dataPhase = false,
  }) async {
    final cfg = ((turnaround - 1) & 0x03) | (dataPhase ? 0x04 : 0);
    final r = await _cmd([DapCmd.swdConfigure, cfg]);
    _checkStatus(r, 'DAP_SWD_Configure');
  }

  /// `DAP_SWJ_Sequence`: gibt [bitCount] Bits aus [data] (LSB zuerst) auf
  /// SWDIO/TMS aus. Lange Sequenzen werden in Stücke zu 256 Bit geteilt.
  Future<void> swjSequence(List<int> data, {int? bitCount}) async {
    var bits = bitCount ?? data.length * 8;
    var offset = 0;
    while (bits > 0) {
      final n = bits > 256 ? 256 : bits;
      final bytes = (n + 7) >> 3;
      final r = await _cmd([
        DapCmd.swjSequence,
        n == 256 ? 0 : n,
        ...data.sublist(offset, offset + bytes),
      ]);
      _checkStatus(r, 'DAP_SWJ_Sequence');
      bits -= n;
      offset += bytes;
    }
  }

  /// `DAP_ResetTarget`: Reset über den Adapter (falls er das kann).
  Future<bool> resetTarget() async {
    final r = await _cmd([DapCmd.resetTarget]);
    _checkStatus(r, 'DAP_ResetTarget');
    return r.length > 2 && r[2] == 1;
  }

  /// `DAP_WriteABORT` auf DP-Index 0.
  Future<void> writeAbort(int value) async {
    final r = await _cmd([
      DapCmd.writeAbort,
      0,
      value & 0xFF,
      (value >> 8) & 0xFF,
      (value >> 16) & 0xFF,
      (value >> 24) & 0xFF,
    ]);
    _checkStatus(r, 'DAP_WriteABORT');
  }

  /// `DAP_Transfer`: führt die Einzeltransfers aus und liefert die gelesenen
  /// Werte in Reihenfolge. Teilt automatisch auf mehrere Pakete auf.
  Future<List<int>> transfer(List<DapTransferRequest> requests) async {
    final results = <int>[];
    var i = 0;
    while (i < requests.length) {
      // Passt die nächste Gruppe in ein Paket? Request: 3 Byte Kopf, je
      // Transfer 1 Byte + 4 Byte bei Writes. Response: 3 Byte + 4 je Read.
      var reqLen = 3;
      var respLen = 3;
      var j = i;
      while (j < requests.length && j - i < 255) {
        final r = requests[j];
        final addReq = 1 + (r.read ? 0 : 4);
        final addResp = r.read ? 4 : 0;
        if (reqLen + addReq > packetSize || respLen + addResp > packetSize) {
          break;
        }
        reqLen += addReq;
        respLen += addResp;
        j++;
      }
      if (j == i) {
        throw DapCommandException('Paketgröße $packetSize zu klein');
      }
      final chunk = requests.sublist(i, j);
      final req = <int>[DapCmd.transfer, 0, chunk.length];
      for (final r in chunk) {
        req.add(r.requestByte);
        if (!r.read) {
          final v = r.value!;
          req.addAll([
            v & 0xFF,
            (v >> 8) & 0xFF,
            (v >> 16) & 0xFF,
            (v >> 24) & 0xFF,
          ]);
        }
      }
      final resp = await _cmd(req);
      if (resp.length < 3) {
        throw DapCommandException('DAP_Transfer: Antwort zu kurz');
      }
      final done = resp[1];
      final status = resp[2];
      // Bei Erfolg: alle Reads liegen vor. Bei Fehler: Reads bis "done".
      var off = 3;
      for (var k = 0; k < done && k < chunk.length; k++) {
        if (chunk[k].read) {
          if (resp.length < off + 4) {
            throw DapCommandException('DAP_Transfer: Lesedaten fehlen');
          }
          results.add(
            resp[off] |
                (resp[off + 1] << 8) |
                (resp[off + 2] << 16) |
                (resp[off + 3] << 24),
          );
          off += 4;
        }
      }
      if ((status & 0x07) != DapAck.ok ||
          (status & (DapAck.protocolErrorBit | DapAck.mismatchBit)) != 0 ||
          done != chunk.length) {
        final failed = done < chunk.length ? chunk[done] : chunk.last;
        throw DapTransferException(status, i + done, failed.toString());
      }
      i = j;
    }
    return results;
  }

  /// `DAP_TransferBlock`: liest [count] Wörter aus einem Register (typisch
  /// MEM-AP DRW mit Auto-Increment).
  Future<List<int>> transferBlockRead({
    required bool ap,
    required int addr,
    required int count,
  }) async {
    final maxWords = (packetSize - 4) ~/ 4;
    final out = <int>[];
    var remaining = count;
    while (remaining > 0) {
      final n = remaining > maxWords ? maxWords : remaining;
      final reqByte = (ap ? 1 : 0) | 0x02 | (addr & 0x0C);
      final resp = await _cmd([
        DapCmd.transferBlock,
        0,
        n & 0xFF,
        n >> 8,
        reqByte,
      ]);
      final done = resp[1] | (resp[2] << 8);
      final status = resp[3];
      for (var k = 0; k < done; k++) {
        final o = 4 + k * 4;
        out.add(
          resp[o] |
              (resp[o + 1] << 8) |
              (resp[o + 2] << 16) |
              (resp[o + 3] << 24),
        );
      }
      if ((status & 0x07) != DapAck.ok || done != n) {
        throw DapTransferException(
          status,
          count - remaining + done,
          'Block-Read',
        );
      }
      remaining -= n;
    }
    return out;
  }

  /// `DAP_TransferBlock`: schreibt [values] in ein Register.
  Future<void> transferBlockWrite({
    required bool ap,
    required int addr,
    required List<int> values,
  }) async {
    final maxWords = (packetSize - 5) ~/ 4;
    var i = 0;
    while (i < values.length) {
      final n = values.length - i > maxWords ? maxWords : values.length - i;
      final reqByte = (ap ? 1 : 0) | (addr & 0x0C);
      final req = <int>[DapCmd.transferBlock, 0, n & 0xFF, n >> 8, reqByte];
      for (final v in values.sublist(i, i + n)) {
        req.addAll([
          v & 0xFF,
          (v >> 8) & 0xFF,
          (v >> 16) & 0xFF,
          (v >> 24) & 0xFF,
        ]);
      }
      final resp = await _cmd(req);
      final done = resp[1] | (resp[2] << 8);
      final status = resp[3];
      if ((status & 0x07) != DapAck.ok || done != n) {
        throw DapTransferException(status, i + done, 'Block-Write');
      }
      i += n;
    }
  }
}
