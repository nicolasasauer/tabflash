import 'dart:typed_data';

import '../dap_core/cmsis_dap.dart';
import '../dap_core/swd.dart';
import '../formats/firmware_image.dart';
import 'flash_target.dart';

/// Register des Flash-Controllers (MSC) beim EFR32MG24.
///
/// Quellen (Silicon Labs gecko_sdk, Tag gsdk_4.4):
/// - platform/Device/SiliconLabs/EFR32MG24/Include/efr32mg24b220f1536im48.h:
///   MSC_S_BASE 0x40030000 (Secure-Alias; der Debugger greift Secure zu,
///   siehe `MemAp.init`)
/// - .../Include/efr32mg24_msc.h, MSC_TypeDef: IPVERSION 0x00, READCTRL 0x04,
///   RDATACTRL 0x08, WRITECTRL 0x0C, WRITECMD 0x10, ADDRB 0x14, WDATA 0x18,
///   STATUS 0x1C, …, LOCK 0x3C; Bitfelder `_MSC_WRITECTRL_WREN_MASK` 0x1,
///   `MSC_WRITECMD_ERASEPAGE` 0x2, `MSC_WRITECMD_WRITEEND` 0x4,
///   `_MSC_STATUS_*` (BUSY 0x1, LOCKED 0x2, INVADDR 0x4, WDATAREADY 0x8,
///   PENDING 0x20, REGLOCK 0x10000), `_MSC_LOCK_LOCKKEY_UNLOCK` 0x1B71
/// - platform/emlib/src/em_msc.c (Series-2-Zweig): Ablauf von `MSC_Init`,
///   `MSC_ErasePage`, `MSC_WriteWord`/`writeBurst` und `mscStatusWait`
abstract final class Msc {
  static const base = 0x40030000;
  static const writeCtrl = base + 0x0C;
  static const writeCmd = base + 0x10;
  static const addrB = base + 0x14;
  static const wData = base + 0x18;
  static const status = base + 0x1C;
  static const lock = base + 0x3C;

  /// Block WRITECMD, ADDRB, WDATA, STATUS für die Banked-Data-Register:
  /// BD0 = WRITECMD, BD1 = ADDRB, BD2 = WDATA, BD3 = STATUS.
  static const bankBase = base + 0x10;
  static const bdWriteCmd = 0x0;
  static const bdAddrB = 0x4;
  static const bdWData = 0x8;
  static const bdStatus = 0xC;

  static const writeCtrlWren = 1 << 0;
  static const cmdErasePage = 1 << 1;
  static const cmdWriteEnd = 1 << 2;

  static const statusBusy = 1 << 0;
  static const statusLocked = 1 << 1;
  static const statusInvAddr = 1 << 2;
  static const statusWDataReady = 1 << 3;
  static const statusPending = 1 << 5;
  static const statusRegLock = 1 << 16;

  static const lockKeyUnlock = 0x1B71;
  static const lockKeyLock = 0x0000;
}

/// Takt des Flash-Controllers. Quelle: gecko_sdk gsdk_4.4,
/// efr32mg24b220f1536im48.h (CMU_S_BASE 0x40008000), efr32mg24_cmu.h
/// (CMU_TypeDef: CLKEN1 bei 0x68; `CMU_CLKEN1_MSC` = Bit 16); em_msc.c
/// schaltet ihn vor jedem Löschen/Schreiben ein.
abstract final class Cmu {
  static const base = 0x40008000;
  static const clkEn1 = base + 0x68;
  static const clkEn1Msc = 1 << 16;
}

/// Löscht, schreibt und prüft den internen Flash des EFR32MG24 direkt über
/// die MSC-Register – ohne Flash-Algorithmus im RAM.
///
/// Das Warten auf WDATAREADY und auf das Ende von BUSY/PENDING übernimmt der
/// Adapter per Match-Read (CMSIS-DAP `DAP_Transfer`, Match Value), so dass
/// pro Wort nur ein Write und ein Match-Read über USB gehen und viele Wörter
/// in ein Paket passen.
class Efr32Mg24Flash {
  Efr32Mg24Flash(
    this.ap, {
    required this.flashBase,
    required this.flashSize,
    required this.pageSize,
    this.log,
  });

  final MemAp ap;
  final int flashBase;
  final int flashSize;
  final int pageSize;
  final void Function(String line)? log;

  /// Match-Wiederholungen im Adapter. Ein Match-Read dauert bei 1 MHz SWD
  /// etwa 50 µs; 1024 Versuche reichen für ein Wort sicher, beim Löschen
  /// wird bei Bedarf vom Host aus weiter gewartet.
  static const matchRetry = 1024;

  /// Höchstdauer für Löschen einer Seite bzw. Abschluss eines Bursts.
  static const busyTimeout = Duration(seconds: 2);

  /// Lücken aus gelöschten Wörtern bis zu dieser Länge werden mitgeschrieben,
  /// statt einen neuen Burst zu starten.
  static const _maxGapWords = 16;

  CmsisDap get _dap => ap.dp.dap;

  Future<FlashResult> program(
    FirmwareImage image, {
    bool verify = true,
    void Function(FlashProgress progress)? onProgress,
  }) async {
    _checkRange(image);
    onProgress?.call(const FlashProgress(FlashPhase.prepare, 0, 1));
    final pages = await _buildPages(image);
    final total = pages.length * pageSize;
    log?.call(
      'Flash: ${pages.length} Seite(n) zu ${pageSize ~/ 1024} KB, '
      '${image.totalBytes} Byte Daten, '
      '${_h(pages.first.address)}–${_h(pages.last.address + pageSize - 1)}',
    );

    final sw = Stopwatch()..start();
    await _dap.transferConfigure(matchRetry: matchRetry);
    await _unlock();
    try {
      var done = 0;
      onProgress?.call(FlashProgress(FlashPhase.write, 0, total));
      for (final p in pages) {
        await _programPage(p);
        done += pageSize;
        onProgress?.call(FlashProgress(FlashPhase.write, done, total));
      }
    } finally {
      await _relock();
    }
    final writeTime = sw.elapsed;
    log?.call(
      'Geschrieben in ${_secs(writeTime)} '
      '(${_rate(total, writeTime)} inkl. Löschen)',
    );

    var verifyTime = Duration.zero;
    if (verify) {
      sw
        ..reset()
        ..start();
      var done = 0;
      onProgress?.call(FlashProgress(FlashPhase.verify, 0, total));
      for (final p in pages) {
        final got = await ap.readBytes(p.address, pageSize);
        for (var i = 0; i < pageSize; i++) {
          if (got[i] != p.data[i]) {
            throw FlashException(
              'Prüfung fehlgeschlagen bei ${_h(p.address + i)}: '
              'erwartet 0x${p.data[i].toRadixString(16).padLeft(2, '0')}, '
              'gelesen 0x${got[i].toRadixString(16).padLeft(2, '0')}',
            );
          }
        }
        done += pageSize;
        onProgress?.call(FlashProgress(FlashPhase.verify, done, total));
      }
      verifyTime = sw.elapsed;
      log?.call('Prüfung OK in ${_secs(verifyTime)}');
    }
    return FlashResult(
      pages: pages.length,
      bytes: image.totalBytes,
      verified: verify,
      writeTime: writeTime,
      verifyTime: verifyTime,
    );
  }

  void _checkRange(FirmwareImage image) {
    final end = flashBase + flashSize;
    for (final s in image.segments) {
      if (s.address < flashBase || s.end > end) {
        throw FlashException(
          'Bereich $s liegt außerhalb des Flash '
          '(${_h(flashBase)}–${_h(end - 1)})',
        );
      }
    }
  }

  /// Teilt das Image in Seiten. Teilweise belegte Seiten werden vorher
  /// gelesen, damit Bytes außerhalb des Images erhalten bleiben (wie pyOCD
  /// `keep_unwritten`).
  Future<List<_Page>> _buildPages(FirmwareImage image) async {
    final pages = <int, _Page>{};
    for (final s in image.segments) {
      var a = s.address;
      while (a < s.end) {
        final pageAddr = a - (a - flashBase) % pageSize;
        final page = pages.putIfAbsent(
          pageAddr,
          () => _Page(pageAddr, pageSize),
        );
        final pageEnd = pageAddr + pageSize;
        final n = (s.end < pageEnd ? s.end : pageEnd) - a;
        page.data.setRange(
          a - pageAddr,
          a - pageAddr + n,
          s.data,
          a - s.address,
        );
        page.covered += n;
        a += n;
      }
    }
    final list = pages.values.toList()
      ..sort((a, b) => a.address.compareTo(b.address));
    for (final p in list) {
      if (p.covered == pageSize) continue;
      // Nicht belegte Bytes mit dem aktuellen Inhalt füllen.
      final cur = await ap.readBytes(p.address, pageSize);
      final mask = Uint8List(pageSize);
      for (final s in image.segments) {
        final from = s.address > p.address ? s.address : p.address;
        final to = s.end < p.address + pageSize ? s.end : p.address + pageSize;
        for (var a = from; a < to; a++) {
          mask[a - p.address] = 1;
        }
      }
      for (var i = 0; i < pageSize; i++) {
        if (mask[i] == 0) p.data[i] = cur[i];
      }
    }
    return list;
  }

  /// Takt an, Register entsperren, Schreiben erlauben (em_msc.c `MSC_Init`
  /// und Anfang von `MSC_WriteWord`).
  Future<void> _unlock() async {
    final clk = await ap.read32(Cmu.clkEn1);
    if (clk & Cmu.clkEn1Msc == 0) {
      await ap.write32(Cmu.clkEn1, clk | Cmu.clkEn1Msc);
      log?.call('MSC-Takt eingeschaltet (CMU_CLKEN1)');
    }
    await ap.write32(Msc.lock, Msc.lockKeyUnlock);
    final st = await ap.read32(Msc.status);
    if (st & Msc.statusRegLock != 0) {
      throw FlashException(
        'Flash-Controller bleibt gesperrt (MSC_STATUS ${_h(st)})',
      );
    }
    final wc = await ap.read32(Msc.writeCtrl);
    await ap.write32(Msc.writeCtrl, wc | Msc.writeCtrlWren);
  }

  /// Schreiben verbieten und Register wieder sperren (em_msc.c, Ende von
  /// `MSC_WriteWord`). Fehler hier überdecken keinen vorherigen Fehler.
  Future<void> _relock() async {
    try {
      final wc = await ap.read32(Msc.writeCtrl);
      await ap.write32(Msc.writeCtrl, wc & ~Msc.writeCtrlWren);
      await ap.write32(Msc.lock, Msc.lockKeyLock);
    } on Exception catch (e) {
      log?.call('Hinweis: MSC nicht wieder gesperrt: $e');
    }
  }

  Future<void> _programPage(_Page p) async {
    for (var attempt = 1; ; attempt++) {
      try {
        await _erasePage(p.address);
        await _writePage(p);
        return;
      } on FlashException catch (e) {
        if (attempt >= 2) rethrow;
        log?.call('Seite ${_h(p.address)}: $e – neuer Versuch');
      } on DapTransferException catch (e) {
        if (attempt >= 2) {
          throw FlashException('Seite ${_h(p.address)}: $e');
        }
        log?.call('Seite ${_h(p.address)}: $e – neuer Versuch');
      }
      // Einen evtl. offenen Burst beenden, bevor neu gelöscht wird.
      await ap.runBanked(Msc.bankBase, (b) {
        b.transfer([
          DapTransferRequest.writeAp(Msc.bdWriteCmd, Msc.cmdWriteEnd),
        ]);
      });
      await _waitIdle();
    }
  }

  /// Seite löschen: ADDRB, WRITECMD = ERASEPAGE, warten bis BUSY und PENDING
  /// zweimal hintereinander 0 sind (em_msc.c `MSC_ErasePage`).
  Future<void> _erasePage(int address) async {
    var status = 0;
    try {
      await ap.runBanked(Msc.bankBase, (b) {
        b.transfer([
          DapTransferRequest.writeAp(Msc.bdAddrB, address),
          DapTransferRequest.writeAp(Msc.bdWriteCmd, Msc.cmdErasePage),
          DapTransferRequest.setMatchMask(Msc.statusBusy | Msc.statusPending),
          DapTransferRequest.matchAp(Msc.bdStatus, 0),
          DapTransferRequest.matchAp(Msc.bdStatus, 0),
          DapTransferRequest.readAp(Msc.bdStatus),
        ], onReads: (r) => status = r.single);
      });
    } on DapTransferException catch (e) {
      if (!e.isMismatch) rethrow;
      status = await _waitIdle();
    }
    _checkStatus(status, 'Löschen von ${_h(address)}');
  }

  /// Wartet vom Host aus, bis BUSY und PENDING 0 sind; liefert STATUS.
  Future<int> _waitIdle() async {
    final sw = Stopwatch()..start();
    while (true) {
      try {
        var status = 0;
        await ap.runBanked(Msc.bankBase, (b) {
          b.transfer([
            DapTransferRequest.setMatchMask(Msc.statusBusy | Msc.statusPending),
            DapTransferRequest.matchAp(Msc.bdStatus, 0),
            DapTransferRequest.matchAp(Msc.bdStatus, 0),
            DapTransferRequest.readAp(Msc.bdStatus),
          ], onReads: (r) => status = r.single);
        });
        return status;
      } on DapTransferException catch (e) {
        if (!e.isMismatch) rethrow;
        if (sw.elapsed > busyTimeout) {
          throw FlashException('Flash-Controller bleibt beschäftigt');
        }
      }
    }
  }

  /// Schreibt die nicht gelöschten Wörter einer Seite in Bursts (em_msc.c
  /// `writeBurst`: ADDRB, INVADDR prüfen, je Wort WDATA schreiben und auf
  /// WDATAREADY warten, WRITEEND, auf BUSY/PENDING = 0 warten).
  Future<void> _writePage(_Page p) async {
    final words = ByteData.sublistView(p.data);
    final runs = _runs(words);
    if (runs.isEmpty) return;
    final checks = <(String, int)>[];
    await ap.runBanked(Msc.bankBase, (b) {
      final perPacket = (b.packetSize - 3 - 5) ~/ 10;
      for (final (start, count) in runs) {
        final addr = p.address + start * 4;
        b.transfer([
          DapTransferRequest.writeAp(Msc.bdAddrB, addr),
          DapTransferRequest.readAp(Msc.bdStatus),
          DapTransferRequest.setMatchMask(Msc.statusWDataReady),
        ], onReads: (r) => checks.add(('Adresse ${_h(addr)}', r.single)));
        var i = 0;
        while (i < count) {
          final n = count - i < perPacket ? count - i : perPacket;
          b.transfer([
            for (var k = i; k < i + n; k++) ...[
              DapTransferRequest.writeAp(
                Msc.bdWData,
                words.getUint32((start + k) * 4, Endian.little),
              ),
              DapTransferRequest.matchAp(Msc.bdStatus, Msc.statusWDataReady),
            ],
          ]);
          i += n;
        }
        b.transfer([
          DapTransferRequest.writeAp(Msc.bdWriteCmd, Msc.cmdWriteEnd),
          DapTransferRequest.setMatchMask(Msc.statusBusy | Msc.statusPending),
          DapTransferRequest.matchAp(Msc.bdStatus, 0),
          DapTransferRequest.matchAp(Msc.bdStatus, 0),
          DapTransferRequest.readAp(Msc.bdStatus),
        ], onReads: (r) => checks.add(('Burst ab ${_h(addr)}', r.single)));
      }
    });
    for (final (what, status) in checks) {
      _checkStatus(status, what);
    }
  }

  /// Bereiche [start, count] (in Wörtern) mit Inhalt ungleich 0xFFFFFFFF.
  List<(int, int)> _runs(ByteData words) {
    final n = words.lengthInBytes ~/ 4;
    final runs = <(int, int)>[];
    var i = 0;
    while (i < n) {
      while (i < n && words.getUint32(i * 4) == 0xFFFFFFFF) {
        i++;
      }
      if (i >= n) break;
      final start = i;
      var lastData = i;
      while (i < n) {
        if (words.getUint32(i * 4) != 0xFFFFFFFF) {
          lastData = i;
        } else if (i - lastData > _maxGapWords) {
          break;
        }
        i++;
      }
      runs.add((start, lastData - start + 1));
      i = lastData + 1;
    }
    return runs;
  }

  void _checkStatus(int status, String what) {
    if (status & Msc.statusInvAddr != 0) {
      throw FlashException(
        '$what: ungültige Adresse (MSC_STATUS ${_h(status)})',
      );
    }
    if (status & (Msc.statusLocked | Msc.statusRegLock) != 0) {
      throw FlashException(
        '$what: Flash oder Seite gesperrt (MSC_STATUS ${_h(status)})',
      );
    }
  }

  static String _h(int v) => '0x${v.toRadixString(16).padLeft(8, '0')}';

  static String _secs(Duration d) =>
      '${(d.inMilliseconds / 1000).toStringAsFixed(1)} s';

  static String _rate(int bytes, Duration d) {
    final ms = d.inMilliseconds;
    if (ms == 0) return '– KB/s';
    return '${(bytes / 1024 / (ms / 1000)).toStringAsFixed(1)} KB/s';
  }
}

class _Page {
  _Page(this.address, int size)
    : data = Uint8List(size)..fillRange(0, size, 0xFF);
  final int address;
  final Uint8List data;
  int covered = 0;
}
