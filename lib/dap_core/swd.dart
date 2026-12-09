import 'dart:typed_data';

import 'cmsis_dap.dart';

/// Register und Sequenzen des ARM Debug Interface (ADIv5/ADIv5.2).
///
/// Quellen:
/// - ARM IHI0031 "ARM Debug Interface Architecture Specification ADIv5.0 to
///   ADIv5.2": DP-Register (DPIDR 0x0, CTRL/STAT 0x4, SELECT 0x8, RDBUFF 0xC),
///   MEM-AP-Register (CSW 0x00, TAR 0x04, DRW 0x0C, IDR 0xFC), SWJ-DP
///   Umschaltsequenzen (JTAG-to-SWD 0xE79E, Selection Alert, Activation Code).
/// - OpenOCD `src/jtag/swd.h` (`swd_seq_jtag_to_swd`,
///   `swd_seq_dormant_to_swd`) als Referenz für die Byte-Reihenfolge.
abstract final class DpReg {
  static const dpidr = 0x0; // Read
  static const abort = 0x0; // Write
  static const ctrlStat = 0x4;
  static const select = 0x8;
  static const rdbuff = 0xC;
}

abstract final class CtrlStat {
  static const csysPwrUpAck = 1 << 31;
  static const csysPwrUpReq = 1 << 30;
  static const cdbgPwrUpAck = 1 << 29;
  static const cdbgPwrUpReq = 1 << 28;
  static const stickyErr = 1 << 5;
}

/// ABORT: STKCMPCLR | STKERRCLR | WDERRCLR | ORUNERRCLR (Bits 1..4).
const abortClearAll = 0x1E;

abstract final class MemApReg {
  static const csw = 0x00;
  static const tar = 0x04;
  static const drw = 0x0C;

  /// Banked Data BD0..BD3 (Bank 1): Zugriff auf TAR[31:4] + 0x0/0x4/0x8/0xC
  /// ohne Auto-Increment (ARM IHI0031, MEM-AP "BD0-BD3").
  static const bd0 = 0x10;
  static const bd1 = 0x14;
  static const bd2 = 0x18;
  static const bd3 = 0x1C;
  static const idr = 0xFC;
}

abstract final class SwjSequences {
  /// ≥ 50 Takte SWDIO high (Line Reset), hier 56.
  static const lineReset = [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF];

  /// JTAG-to-SWD 0xE79E, LSB zuerst.
  static const jtagToSwd = [0x9E, 0xE7];

  /// 8 Takte Idle (SWDIO low).
  static const idle = [0x00];

  /// Dormant-to-SWD nach ADIv5.2: 8× high, 128-Bit Selection Alert,
  /// 4× low, Activation Code 0x1A, danach 4× high (+ Line Reset separat).
  static const dormantToSwd = [
    0xFF,
    0x92, 0xF3, 0x09, 0x62, 0x95, 0x2D, 0x85, 0x86, //
    0xE9, 0xAF, 0xDD, 0xE3, 0xA2, 0x0E, 0xBC, 0x19,
    0xA0, 0xF1,
  ];

  /// SWD-to-Dormant (ADIv5.2): Line Reset, dann 0xE3BC LSB zuerst.
  static const swdToDormant = [0xBC, 0xE3];
}

/// Dekodierte DPIDR.
class Dpidr {
  Dpidr(this.raw);
  final int raw;

  int get revision => (raw >> 28) & 0xF;
  int get partNo => (raw >> 20) & 0xFF;
  bool get minimal => (raw >> 16) & 1 == 1;
  int get version => (raw >> 12) & 0xF;

  /// JEP106-Designer (Bits 11..1). ARM = 0x23B.
  int get designer => (raw >> 1) & 0x7FF;
  bool get isArm => designer == 0x23B;

  @override
  String toString() =>
      'DPIDR 0x${raw.toRadixString(16).padLeft(8, '0')} '
      '(DPv$version, Part 0x${partNo.toRadixString(16)}, Rev $revision, '
      'Designer 0x${designer.toRadixString(16)}${isArm ? ' = ARM' : ''}'
      '${minimal ? ', MINDP' : ''})';
}

/// Dekodierte AP-IDR.
class ApIdr {
  ApIdr(this.apsel, this.raw);
  final int apsel;
  final int raw;

  int get revision => (raw >> 28) & 0xF;
  int get designer => (raw >> 17) & 0x7FF;

  /// CLASS (Bits 16..13): 0b1000 = MEM-AP.
  int get apClass => (raw >> 13) & 0xF;
  int get variant => (raw >> 4) & 0xF;
  int get type => raw & 0xF;
  bool get isMemAp => apClass == 0x8;

  String get typeName => switch ((apClass, type)) {
    (0x8, 0x0) => 'MEM-AP (JTAG)',
    (0x8, 0x1) => 'AHB3-AP',
    (0x8, 0x2) => 'APB2/3-AP',
    (0x8, 0x4) => 'AXI3/4-AP',
    (0x8, 0x5) => 'AXI5-AP',
    (0x8, 0x6) => 'APB4/5-AP',
    (0x8, 0x8) => 'AHB5-AP',
    (0x8, 0x9) => 'AHB5-AP (HPROT)',
    (0x8, _) => 'MEM-AP Typ $type',
    _ => 'AP Klasse $apClass Typ $type',
  };

  @override
  String toString() =>
      'AP$apsel IDR 0x${raw.toRadixString(16).padLeft(8, '0')} ($typeName, '
      'Designer 0x${designer.toRadixString(16)}, Rev $revision)';
}

/// Dekodierte CPUID (SCB, 0xE000ED00).
///
/// Quelle: ARMv8-M Architecture Reference Manual (DDI0553), "CPUID";
/// Teilenummern aus den jeweiligen Cortex-M TRMs (Cortex-M33: 0xD21).
class CpuId {
  CpuId(this.raw);
  static const address = 0xE000ED00;

  final int raw;
  int get implementer => (raw >> 24) & 0xFF;
  int get variant => (raw >> 20) & 0xF;
  int get architecture => (raw >> 16) & 0xF;
  int get partNo => (raw >> 4) & 0xFFF;
  int get revision => raw & 0xF;

  static const _names = {
    0xC20: 'Cortex-M0',
    0xC60: 'Cortex-M0+',
    0xC21: 'Cortex-M1',
    0xC23: 'Cortex-M3',
    0xC24: 'Cortex-M4',
    0xC27: 'Cortex-M7',
    0xD20: 'Cortex-M23',
    0xD21: 'Cortex-M33',
    0xD22: 'Cortex-M55',
    0xD23: 'Cortex-M85',
    0xD24: 'Cortex-M52',
  };

  String get coreName => implementer == 0x41
      ? (_names[partNo] ?? 'ARM 0x${partNo.toRadixString(16)}')
      : 'Implementer 0x${implementer.toRadixString(16)}';

  bool get isCortexM33 => implementer == 0x41 && partNo == 0xD21;

  @override
  String toString() =>
      'CPUID 0x${raw.toRadixString(16).padLeft(8, '0')} '
      '($coreName r${variant}p$revision)';
}

class SwdException implements Exception {
  SwdException(this.message, [this.cause]);
  final String message;
  final Object? cause;
  @override
  String toString() => cause == null ? message : '$message ($cause)';
}

/// Zugriff auf den Debug Port eines Ziels über CMSIS-DAP.
class DebugPort {
  DebugPort(this.dap, {this.log});

  final CmsisDap dap;
  final void Function(String)? log;

  int? _select;
  Dpidr? dpidr;

  /// Ergebnis des letzten [scanAps].
  List<ApIdr> aps = [];

  /// Kompletter Verbindungsaufbau bis einschließlich Power-up.
  ///
  /// Ablauf (wie pyOCD/OpenOCD): `DAP_Connect(SWD)`, Takt, Transfer-Config,
  /// JTAG-to-SWD, DPIDR lesen; scheitert das, Dormant-to-SWD (ADIv5.2) und
  /// erneut DPIDR. Danach Sticky-Fehler löschen und Debug-/System-Domain
  /// einschalten.
  Future<Dpidr> connect({int clockHz = 1000000}) async {
    final port = await dap.connect(DapPort.swd);
    if (port != DapPort.swd) {
      throw SwdException('Adapter hat nicht SWD gewählt, sondern ${port.name}');
    }
    await dap.swjClock(clockHz);
    await dap.transferConfigure(
      idleCycles: 0,
      waitRetry: 0x0100,
      matchRetry: 0,
    );
    await dap.swdConfigure();
    return _establish();
  }

  /// Baut die SWD-Verbindung neu auf, ohne den Adapter neu zu konfigurieren,
  /// z. B. nach einem System-Reset, der die Debug-Logik mit zurücksetzt.
  Future<Dpidr> reconnect() async {
    log?.call('SWD-Verbindung neu aufbauen');
    return _establish();
  }

  Future<Dpidr> _establish() async {
    Dpidr? id;
    Object? lastError;
    for (final (name, seq) in [
      ('JTAG-to-SWD', _jtagToSwd),
      ('Dormant-to-SWD', _dormantToSwd),
    ]) {
      log?.call('SWJ-Sequenz: $name');
      await seq();
      try {
        id = await readDpidr();
        break;
      } on DapTransferException catch (e) {
        lastError = e;
        log?.call('DPIDR nach $name nicht lesbar: $e');
      }
    }
    if (id == null) {
      throw SwdException(
        'Kein SWD-Ziel antwortet. Board richtig eingesteckt? '
        'Chip evtl. im Tiefschlaf oder debug-gesperrt.',
        lastError,
      );
    }
    dpidr = id;
    log?.call(id.toString());

    await clearErrors();
    await powerUp();
    return id;
  }

  Future<void> _jtagToSwd() async {
    await dap.swjSequence(SwjSequences.lineReset, bitCount: 51);
    await dap.swjSequence(SwjSequences.jtagToSwd);
    await dap.swjSequence(SwjSequences.lineReset, bitCount: 51);
    await dap.swjSequence(SwjSequences.idle);
  }

  Future<void> _dormantToSwd() async {
    // Erst sicher in Dormant (falls das Ziel in SWD hängt), dann aufwecken.
    await dap.swjSequence(SwjSequences.lineReset, bitCount: 51);
    await dap.swjSequence(SwjSequences.swdToDormant);
    await dap.swjSequence(SwjSequences.dormantToSwd);
    await dap.swjSequence(SwjSequences.lineReset, bitCount: 51);
    await dap.swjSequence(SwjSequences.idle);
  }

  Future<Dpidr> readDpidr() async {
    _select = null; // Nach Line Reset ist SELECT undefiniert.
    final v = await dap.transfer([DapTransferRequest.readDp(DpReg.dpidr)]);
    return Dpidr(v.single);
  }

  Future<void> clearErrors() async {
    await dap.transfer([
      DapTransferRequest.writeDp(DpReg.abort, abortClearAll),
    ]);
  }

  Future<int> readDp(int addr) async {
    if (addr == DpReg.ctrlStat) await _setSelect(apsel: 0, apBank: 0);
    return (await dap.transfer([DapTransferRequest.readDp(addr)])).single;
  }

  Future<void> writeDp(int addr, int value) async {
    if (addr == DpReg.ctrlStat) await _setSelect(apsel: 0, apBank: 0);
    await dap.transfer([DapTransferRequest.writeDp(addr, value)]);
  }

  /// Schaltet Debug- und System-Power-Domain ein und wartet auf die ACKs.
  Future<void> powerUp({int maxPolls = 100}) async {
    await writeDp(
      DpReg.ctrlStat,
      CtrlStat.csysPwrUpReq | CtrlStat.cdbgPwrUpReq,
    );
    const ackMask = CtrlStat.csysPwrUpAck | CtrlStat.cdbgPwrUpAck;
    for (var i = 0; i < maxPolls; i++) {
      final cs = await readDp(DpReg.ctrlStat);
      if (cs & ackMask == ackMask) {
        log?.call(
          'Power-up OK, CTRL/STAT 0x${cs.toRadixString(16).padLeft(8, '0')}',
        );
        return;
      }
    }
    throw SwdException('Debug-Domain meldet kein Power-up-ACK');
  }

  Future<void> _setSelect({required int apsel, required int apBank}) async {
    final v = ((apsel & 0xFF) << 24) | ((apBank & 0xF) << 4);
    if (_select == v) return;
    await dap.transfer([DapTransferRequest.writeDp(DpReg.select, v)]);
    _select = v;
  }

  Future<int> readAp(int apsel, int reg) async {
    await _setSelect(apsel: apsel, apBank: reg >> 4);
    return (await dap.transfer([DapTransferRequest.readAp(reg & 0x0C)])).single;
  }

  Future<void> writeAp(int apsel, int reg, int value) async {
    await _setSelect(apsel: apsel, apBank: reg >> 4);
    await dap.transfer([DapTransferRequest.writeAp(reg & 0x0C, value)]);
  }

  /// Liest die IDR der APs 0..[maxAp]. Nicht vorhandene APs liefern 0.
  Future<List<ApIdr>> scanAps({int maxAp = 3}) async {
    final found = <ApIdr>[];
    for (var ap = 0; ap <= maxAp; ap++) {
      try {
        final idr = await readAp(ap, MemApReg.idr);
        if (idr != 0) {
          final a = ApIdr(ap, idr);
          found.add(a);
          log?.call(a.toString());
        }
      } on DapTransferException catch (e) {
        log?.call('AP$ap: $e');
        await clearErrors();
      }
    }
    aps = found;
    return found;
  }

  /// Sucht den ersten MEM-AP und richtet ihn für 32-Bit-Zugriffe ein.
  Future<MemAp> findMemAp() async {
    final aps = await scanAps();
    final mem = aps.where((a) => a.isMemAp).toList();
    if (mem.isEmpty) {
      throw SwdException(
        'Kein MEM-AP gefunden (${aps.length} APs). Chip debug-gesperrt?',
      );
    }
    final ap = MemAp(this, mem.first);
    await ap.init();
    return ap;
  }
}

/// Speicherzugriff über einen MEM-AP.
class MemAp {
  MemAp(this.dp, this.idr);

  final DebugPort dp;
  final ApIdr idr;
  int get apsel => idr.apsel;
  int? csw;

  /// CSW-Bits außer Size/AddrInc (Quellen: ARM IHI0031 "CSW";
  /// pyOCD `coresight/ap.py`; OpenOCD `src/target/arm_adi_v5.h`).
  ///
  /// Bit 30 ist beim AHB5-AP HNONSEC (1 = Non-secure-Zugriff), Bit 23
  /// SDEVICEEN/SPIDEN (1 = Secure-Debug erlaubt).
  static const cswHnonsec = 1 << 30;
  static const cswSdeviceEn = 1 << 23;

  /// CSW lesen und auf 32 Bit + Single-Increment setzen.
  ///
  /// Sicherheitszustand wie pyOCD (`AHB_AP`: `_hnonsec = SECURE`, nur bei
  /// SDEVICEEN = 0 Non-secure) und OpenOCD (`CSW_AHB_DEFAULT` ohne Bit 30):
  /// Ist Secure-Debug erlaubt, wird HNONSEC gelöscht. Sonst faulten beim
  /// MG24 (TrustZone) Zugriffe auf Flash und DEVINFO – am Board gesehen
  /// mit dem Reset-CSW 0x43800042.
  Future<void> init() async {
    final cur = await dp.readAp(apsel, MemApReg.csw);
    var v = (cur & ~0x3F) | 0x10 | 0x02; // AddrInc=01, Size=010 (32 Bit)
    if (cur & cswSdeviceEn != 0) v &= ~cswHnonsec;
    await dp.writeAp(apsel, MemApReg.csw, v);
    csw = v;
    dp.log?.call(
      'MEM-AP$apsel CSW 0x${cur.toRadixString(16).padLeft(8, '0')} -> '
      '0x${v.toRadixString(16).padLeft(8, '0')} '
      '(${v & cswHnonsec != 0 ? 'Non-secure' : 'Secure'})',
    );
  }

  /// Nach einem FAULT bleibt STICKYERR gesetzt, und jeder weitere AP-Zugriff
  /// scheitert (ARM IHI0031, "CTRL/STAT"). Deshalb den Fehler sofort löschen
  /// und erst dann weiterwerfen.
  Future<T> _guard<T>(Future<T> Function() body) async {
    try {
      return await body();
    } on DapTransferException catch (e) {
      if (e.isFault) {
        try {
          await dp.clearErrors();
        } on Exception catch (_) {
          // Der ursprüngliche Fehler ist aussagekräftiger.
        }
      }
      rethrow;
    }
  }

  /// TAR-Auto-Increment ist nur innerhalb eines 1-KB-Blocks garantiert
  /// (ARM IHI0031, MEM-AP "Automatic address increment": mindestens die
  /// unteren 10 Bit). Blockzugriffe setzen TAR deshalb pro 1-KB-Block neu.
  static const autoIncrementBoundary = 0x400;

  /// Größe eines Batches für Blockzugriffe; danach meldet `onProgress`.
  static const chunkBytes = 4096;

  Future<int> read32(int addr) => _guard(() async {
    await dp.writeAp(apsel, MemApReg.tar, addr);
    return dp.readAp(apsel, MemApReg.drw);
  });

  Future<void> write32(int addr, int value) => _guard(() async {
    await dp.writeAp(apsel, MemApReg.tar, addr);
    await dp.writeAp(apsel, MemApReg.drw, value);
    await dp.readDp(DpReg.rdbuff); // Schreibvorgang abschließen
  });

  Future<CpuId> readCpuId() async => CpuId(await read32(CpuId.address));

  /// Liest [words] 32-Bit-Wörter ab [addr] (4-Byte-ausgerichtet) per
  /// `DAP_TransferBlock`.
  Future<List<int>> readBlock(
    int addr,
    int words, {
    void Function(int doneBytes)? onProgress,
  }) {
    _checkAligned(addr);
    return _guard(() => _readBlock(addr, words, onProgress));
  }

  Future<List<int>> _readBlock(
    int addr,
    int words,
    void Function(int doneBytes)? onProgress,
  ) async {
    final out = <int>[];
    var a = addr;
    var left = words;
    while (left > 0) {
      final chunkWords = left < chunkBytes ~/ 4 ? left : chunkBytes ~/ 4;
      await dp._setSelect(apsel: apsel, apBank: 0);
      final b = DapBatch(dp.dap.packetSize);
      final parts = <List<int>>[];
      var ca = a;
      var cl = chunkWords;
      while (cl > 0) {
        final n = _wordsToBoundary(ca, cl);
        b.transfer([DapTransferRequest.writeAp(MemApReg.tar, ca)]);
        final idx = parts.length;
        parts.add(const []);
        b.blockRead(
          ap: true,
          addr: MemApReg.drw,
          count: n,
          onData: (d) => parts[idx] = d,
        );
        ca += n * 4;
        cl -= n;
      }
      await dp.dap.run(b);
      for (final p in parts) {
        out.addAll(p);
      }
      a += chunkWords * 4;
      left -= chunkWords;
      onProgress?.call(out.length * 4);
    }
    return out;
  }

  /// Schreibt [values] als 32-Bit-Wörter ab [addr] per `DAP_TransferBlock`.
  /// Ein abschließendes RDBUFF-Lesen stellt sicher, dass der letzte
  /// (gepostete) Schreibzugriff fertig ist.
  Future<void> writeBlock(
    int addr,
    List<int> values, {
    void Function(int doneBytes)? onProgress,
  }) {
    _checkAligned(addr);
    return _guard(() => _writeBlock(addr, values, onProgress));
  }

  Future<void> _writeBlock(
    int addr,
    List<int> values,
    void Function(int doneBytes)? onProgress,
  ) async {
    var a = addr;
    var i = 0;
    while (i < values.length) {
      final rest = values.length - i;
      final chunkWords = rest < chunkBytes ~/ 4 ? rest : chunkBytes ~/ 4;
      await dp._setSelect(apsel: apsel, apBank: 0);
      final b = DapBatch(dp.dap.packetSize);
      var ca = a;
      var ci = i;
      final end = i + chunkWords;
      while (ci < end) {
        final n = _wordsToBoundary(ca, end - ci);
        b.transfer([DapTransferRequest.writeAp(MemApReg.tar, ca)]);
        b.blockWrite(
          ap: true,
          addr: MemApReg.drw,
          values: values.sublist(ci, ci + n),
        );
        ca += n * 4;
        ci += n;
      }
      b.transfer([DapTransferRequest.readDp(DpReg.rdbuff)]);
      await dp.dap.run(b);
      a += chunkWords * 4;
      i = end;
      onProgress?.call(i * 4);
    }
  }

  /// Führt Zugriffe auf einen 16-Byte-Registerblock ab [base] über die
  /// Banked-Data-Register aus (ARM IHI0031, MEM-AP "BD0-BD3"): BD0..BD3
  /// greifen auf base+0x0..0xC zu, ohne TAR neu zu schreiben. So passen
  /// abwechselnde Zugriffe auf zwei Register eines Peripherieblocks
  /// (z. B. Datenregister schreiben, Status abfragen) in einen Batch.
  ///
  /// [build] füllt den Batch mit AP-Transfers auf die Adressen 0x0..0xC
  /// (entspricht BD0..BD3). TAR und SELECT werden im selben Batch gesetzt.
  Future<void> runBanked(int base, void Function(DapBatch batch) build) {
    if (base & 0xF != 0) {
      throw ArgumentError(
        'Basis 0x${base.toRadixString(16)} nicht 16-Byte-ausgerichtet',
      );
    }
    return _guard(() async {
      final sel0 = (apsel & 0xFF) << 24;
      final sel1 = sel0 | (1 << 4); // APBANKSEL = 1 (BD0..BD3)
      final b = DapBatch(dp.dap.packetSize)
        ..transfer([
          DapTransferRequest.writeDp(DpReg.select, sel0),
          DapTransferRequest.writeAp(MemApReg.tar, base),
          DapTransferRequest.writeDp(DpReg.select, sel1),
        ]);
      build(b);
      dp._select = null; // Bei Fehlern ist SELECT unbekannt.
      await dp.dap.run(b);
      dp._select = sel1;
    });
  }

  /// Liest [length] Bytes ab [addr] (beides 4-Byte-ausgerichtet).
  Future<Uint8List> readBytes(
    int addr,
    int length, {
    void Function(int doneBytes)? onProgress,
  }) async {
    if (length % 4 != 0) {
      throw ArgumentError('Länge muss ein Vielfaches von 4 sein');
    }
    final words = await readBlock(addr, length ~/ 4, onProgress: onProgress);
    final bytes = Uint8List(length);
    final view = ByteData.sublistView(bytes);
    for (var i = 0; i < words.length; i++) {
      view.setUint32(i * 4, words[i], Endian.little);
    }
    return bytes;
  }

  static int _wordsToBoundary(int addr, int maxWords) {
    final toBoundary =
        (autoIncrementBoundary - (addr & (autoIncrementBoundary - 1))) ~/ 4;
    return maxWords < toBoundary ? maxWords : toBoundary;
  }

  static void _checkAligned(int addr) {
    if (addr & 3 != 0) {
      throw ArgumentError(
        'Adresse 0x${addr.toRadixString(16)} nicht ausgerichtet',
      );
    }
  }
}
