import 'dart:typed_data';

import 'package:tabflash/dap_core/cmsis_dap.dart';
import 'package:tabflash/dap_core/dap_transport.dart';

enum SimLineState { jtag, swd, dormant }

/// Wie sich die Debug-Verbindung bei einem System-Reset verhält.
enum SimResetBehavior {
  /// Nichts passiert mit der Verbindung.
  clean,

  /// Der nächste AP-Zugriff liefert einmal FAULT (Sticky-Fehler).
  stickyFault,

  /// Die Debug-Logik wird mit zurückgesetzt: neue SWJ-Sequenz nötig.
  dropsLink,
}

/// Ein CMSIS-DAP-Adapter samt SWD-Ziel als Software-Modell.
///
/// Die Default-Werte (DAP_Info, DPIDR, AP-IDRs, CSW, CPUID) stammen aus dem
/// echten XIAO MG24 (Mitschnitt `test/fixtures/xiao_mg24_m1_m2.log`).
///
/// Das Modell ist absichtlich klein: Es versteht die Kommandos, die
/// `dap_core` benutzt, verfolgt den Zustand der SWJ-Leitung (JTAG, SWD,
/// Dormant), bildet DP-Register, APs mit IDR/CSW/TAR/DRW und einen
/// Speicher aus 32-Bit-Wörtern nach.
class SimulatedDap extends DapTransport {
  SimulatedDap({
    this.initialState = SimLineState.jtag,
    this.acceptsJtagToSwd = true,
    this.dpidr = 0x6BA02477,
    Map<int, int>? apIdrs,
    Map<int, int>? memory,
    this.powerUpPolls = 2,
    this.debugLocked = false,
    this.protocolVersion = '2.0.0',
    this.reportedPacketSize = 64,
    this.connected = true,
    this.resetBehavior = SimResetBehavior.clean,
    this.trustZone = true,
    this.cswReset = 0x43800042,
  }) : apIdrs =
           apIdrs ??
           {0: 0x84770001, 1: 0x54770002, 2: 0x84770001, 3: 0x84770001},
       memory = memory ?? defaultMemory(),
       _line = initialState;

  final SimLineState initialState;
  final bool acceptsJtagToSwd;
  final int dpidr;
  final Map<int, int> apIdrs;
  final Map<int, int> memory;

  /// So oft muss CTRL/STAT gelesen werden, bis die Power-ACKs kommen.
  final int powerUpPolls;

  /// Simuliert einen gesperrten Chip: AP-Zugriffe liefern FAULT.
  final bool debugLocked;
  final String protocolVersion;
  final int reportedPacketSize;

  /// `false` = kein Ziel am SWD-Bus (z. B. Board ohne Strom).
  final bool connected;
  final SimResetBehavior resetBehavior;

  /// TrustZone wie am MG24 beobachtet: Non-secure-Zugriffe (CSW.HNONSEC=1)
  /// außerhalb des PPB (ab 0xE0000000) liefern FAULT.
  final bool trustZone;

  /// CSW nach Reset; 0x43800042 ist der am Board gelesene Wert.
  final int cswReset;

  /// Speicherinhalt wie beim MG24: CPUID, DEVINFO (Aufbau nach
  /// efr32mg24_devinfo.h) und die ersten Flash-Wörter einer Firmware.
  static Map<int, int> defaultMemory() => {
    0xE000ED00: 0x410FD214,
    // DEVINFO
    0x0FE08000: 0x00020000, // INFO: PRODREV 2
    0x0FE08004: (1 << 24) | (24 << 16) | 1220, // PART: MG, 24, B220
    0x0FE08008: 0x00000003, // MEMINFO: FLASHPAGESIZE 3 -> 8 KB
    0x0FE0800C: (256 << 16) | 1536, // MSIZE: 256 KB RAM, 1536 KB Flash
    0x0FE08010: 0x00000030, // PKGINFO
    0x0FE08048: 0x89ABCDEF, // EUI64L
    0x0FE0804C: 0x01234567, // EUI64H
    // Vektortabelle einer Firmware
    0x08000000: 0x20040000,
    0x08000004: 0x08000101,
  };

  // Kernzustand (DHCSR/DEMCR/AIRCR, ARMv8-M ARM).
  bool coreHalted = false;
  bool _debugEn = false;
  bool _resetSeen = false;
  int _demcr = 0;
  int resetCount = 0;
  bool _pendingResetFault = false;

  /// Anzahl der Batch-Aufrufe und der Kommandos darin.
  int batchCalls = 0;
  int batchedCommands = 0;

  @override
  Future<List<Uint8List>> exchangeBatch(List<Uint8List> requests) {
    batchCalls++;
    batchedCommands += requests.length;
    return super.exchangeBatch(requests);
  }

  @override
  int packetSize = 64;

  /// Alle empfangenen Kommandos, zum Prüfen in Tests.
  final List<Uint8List> commands = [];

  SimLineState _line;
  SimLineState get lineState => _line;
  final List<int> _bits = [];
  int _ones = 0;
  bool _lineResetSinceSwitch = false;

  int _ctrlStatReq = 0;
  int _ctrlPolls = 0;
  int _select = 0;
  bool _stickyErr = false;
  final Map<int, int> _csw = {};
  final Map<int, int> _tar = {};

  @override
  Future<Uint8List> exchange(Uint8List request) async {
    commands.add(Uint8List.fromList(request));
    final cmd = request[0];
    final out = switch (cmd) {
      DapCmd.info => _info(request[1]),
      DapCmd.hostStatus => [cmd, 0],
      DapCmd.connect => [cmd, request[1] == 2 ? 0 : 1],
      DapCmd.disconnect => [cmd, 0],
      DapCmd.transferConfigure => [cmd, 0],
      DapCmd.swjClock => [cmd, 0],
      DapCmd.swdConfigure => [cmd, 0],
      DapCmd.swjSequence => _swjSequence(request),
      DapCmd.transfer => _transfer(request),
      DapCmd.transferBlock => _transferBlock(request),
      DapCmd.writeAbort => [cmd, 0],
      DapCmd.resetTarget => [cmd, 0, 0],
      _ => [0xFF],
    };
    return Uint8List.fromList(out);
  }

  List<int> _info(int id) {
    List<int> str(String s) => [DapCmd.info, s.length + 1, ...s.codeUnits, 0];
    return switch (id) {
      DapInfoId.vendor => str('Alex Taradov'),
      DapInfoId.product => str('Generic CMSIS-DAP Adapter'),
      DapInfoId.serial => str('9C24931E'),
      DapInfoId.protocolVersion => str(protocolVersion),
      DapInfoId.capabilities => [DapCmd.info, 1, 0x01],
      DapInfoId.packetCount => [DapCmd.info, 1, 2],
      DapInfoId.packetSize => [
        DapCmd.info,
        2,
        reportedPacketSize & 0xFF,
        reportedPacketSize >> 8,
      ],
      _ => [DapCmd.info, 0],
    };
  }

  // --- SWJ-Leitungszustand -------------------------------------------------

  static List<int> _toBits(List<int> bytes, int count) => [
    for (var i = 0; i < count; i++) (bytes[i >> 3] >> (i & 7)) & 1,
  ];

  static final _jtagToSwd = _toBits([0x9E, 0xE7], 16);
  static final _swdToDormant = _toBits([0xBC, 0xE3], 16);
  static final _alertAndActivation = [
    ..._toBits([
      0x92, 0xF3, 0x09, 0x62, 0x95, 0x2D, 0x85, 0x86, //
      0xE9, 0xAF, 0xDD, 0xE3, 0xA2, 0x0E, 0xBC, 0x19,
    ], 128),
    0,
    0,
    0,
    0,
    ..._toBits([0x1A], 8),
  ];

  bool _endsWith(List<int> pattern, {int leadingOnes = 0}) {
    final need = pattern.length + leadingOnes;
    if (_bits.length < need) return false;
    final start = _bits.length - pattern.length;
    for (var i = 0; i < pattern.length; i++) {
      if (_bits[start + i] != pattern[i]) return false;
    }
    for (var i = start - leadingOnes; i < start; i++) {
      if (_bits[i] != 1) return false;
    }
    return true;
  }

  List<int> _swjSequence(Uint8List req) {
    final n = req[1] == 0 ? 256 : req[1];
    for (final b in _toBits(req.sublist(2), n)) {
      _bits.add(b);
      if (_bits.length > 400) _bits.removeAt(0);
      _ones = b == 1 ? _ones + 1 : 0;
      if (_ones >= 50 && _line == SimLineState.swd) {
        _lineResetSinceSwitch = true;
      }

      if (_line == SimLineState.jtag &&
          acceptsJtagToSwd &&
          _endsWith(_jtagToSwd, leadingOnes: 50)) {
        _switch(SimLineState.swd);
      } else if (_line == SimLineState.swd &&
          _endsWith(_swdToDormant, leadingOnes: 50)) {
        _switch(SimLineState.dormant);
      } else if (_line != SimLineState.swd &&
          _endsWith(_alertAndActivation, leadingOnes: 8)) {
        // Selection Alert wirkt nur aus Dormant; aus JTAG geht ein echter
        // ADIv5.2-Chip erst per JTAG-to-Dormant. Für einen Dormant-only-Chip
        // (acceptsJtagToSwd=false) reicht das Modell hier großzügig.
        if (_line == SimLineState.dormant || !acceptsJtagToSwd) {
          _switch(SimLineState.swd);
        }
      }
    }
    return [DapCmd.swjSequence, 0];
  }

  void _switch(SimLineState s) {
    _line = s;
    _lineResetSinceSwitch = false;
    _ones = 0;
  }

  // --- DAP_Transfer --------------------------------------------------------

  List<int> _transfer(Uint8List req) {
    final count = req[2];
    var p = 3;
    final data = <int>[];
    var done = 0;
    var status = DapAck.ok;
    for (var i = 0; i < count; i++) {
      final r = req[p++];
      final ap = r & 1 == 1;
      final read = r & 2 == 2;
      final a = r & 0x0C;
      int? wv;
      if (!read) {
        wv =
            req[p] |
            (req[p + 1] << 8) |
            (req[p + 2] << 16) |
            (req[p + 3] << 24);
        p += 4;
      }
      if (!connected || _line != SimLineState.swd || !_lineResetSinceSwitch) {
        status = DapAck.noAck;
        break;
      }
      final (ack, value) = ap ? _apAccess(read, a, wv) : _dpAccess(read, a, wv);
      if (ack != DapAck.ok) {
        status = ack;
        break;
      }
      if (read) {
        final v = value!;
        data.addAll([
          v & 0xFF,
          (v >> 8) & 0xFF,
          (v >> 16) & 0xFF,
          (v >> 24) & 0xFF,
        ]);
      }
      done++;
    }
    return [DapCmd.transfer, done, status, ...data];
  }

  List<int> _transferBlock(Uint8List req) {
    final count = req[2] | (req[3] << 8);
    final r = req[4];
    final ap = r & 1 == 1;
    final read = r & 2 == 2;
    final a = r & 0x0C;
    var p = 5;
    final data = <int>[];
    var done = 0;
    var status = DapAck.ok;
    for (var i = 0; i < count; i++) {
      int? wv;
      if (!read) {
        wv =
            req[p] |
            (req[p + 1] << 8) |
            (req[p + 2] << 16) |
            (req[p + 3] << 24);
        p += 4;
      }
      if (!connected || _line != SimLineState.swd || !_lineResetSinceSwitch) {
        status = DapAck.noAck;
        break;
      }
      final (ack, value) = ap ? _apAccess(read, a, wv) : _dpAccess(read, a, wv);
      if (ack != DapAck.ok) {
        status = ack;
        break;
      }
      if (read) {
        final v = value!;
        data.addAll([
          v & 0xFF,
          (v >> 8) & 0xFF,
          (v >> 16) & 0xFF,
          (v >> 24) & 0xFF,
        ]);
      }
      done++;
    }
    return [DapCmd.transferBlock, done & 0xFF, done >> 8, status, ...data];
  }

  // --- Speicher mit Debug-Registern -----------------------------------------

  int _memRead(int addr) => switch (addr) {
    0xE000EDF0 => _dhcsr(),
    0xE000EDFC => _demcr,
    _ => memory[addr] ?? 0,
  };

  int _dhcsr() {
    var v = 0;
    if (_debugEn) v |= 1;
    if (coreHalted) v |= (1 << 17) | 2;
    if (_resetSeen) v |= 1 << 25;
    _resetSeen = false; // S_RESET_ST wird beim Lesen gelöscht
    return v;
  }

  void _memWrite(int addr, int v) {
    switch (addr) {
      case 0xE000EDF0:
        if (v >> 16 != 0xA05F) return; // ohne DBGKEY ignoriert
        _debugEn = v & 1 != 0;
        coreHalted = _debugEn && v & 2 != 0;
      case 0xE000EDFC:
        _demcr = v;
      case 0xE000ED0C:
        if (v >> 16 == 0x05FA && v & 4 != 0) _systemReset();
      default:
        memory[addr] = v;
    }
  }

  void _systemReset() {
    resetCount++;
    _resetSeen = true;
    coreHalted = _debugEn && _demcr & 1 != 0;
    switch (resetBehavior) {
      case SimResetBehavior.clean:
        break;
      case SimResetBehavior.stickyFault:
        _pendingResetFault = true;
      case SimResetBehavior.dropsLink:
        _switch(SimLineState.jtag);
        _ctrlStatReq = 0;
        _select = 0;
    }
  }

  (int, int?) _dpAccess(bool read, int a, int? wv) {
    if (read) {
      return switch (a) {
        0x0 => (DapAck.ok, dpidr),
        0x4 => (DapAck.ok, _ctrlStat()),
        0xC => (DapAck.ok, 0),
        _ => (DapAck.ok, 0),
      };
    }
    switch (a) {
      case 0x0: // ABORT
        if (wv! & 0x04 != 0) _stickyErr = false;
      case 0x4:
        _ctrlStatReq = wv! & 0x50000000;
        _ctrlPolls = 0;
      case 0x8:
        _select = wv!;
    }
    return (DapAck.ok, null);
  }

  int _ctrlStat() {
    _ctrlPolls++;
    var v = _ctrlStatReq;
    if (_ctrlPolls > powerUpPolls) v |= (_ctrlStatReq << 1) & 0xA0000000;
    if (_stickyErr) v |= 1 << 5;
    return v;
  }

  bool get _poweredUp =>
      _ctrlStatReq & 0x50000000 == 0x50000000 && _ctrlPolls > powerUpPolls;

  (int, int?) _apAccess(bool read, int a, int? wv) {
    final apsel = (_select >> 24) & 0xFF;
    final bank = (_select >> 4) & 0xF;
    final reg = (bank << 4) | a;
    if (debugLocked || !_poweredUp || _stickyErr || _pendingResetFault) {
      _pendingResetFault = false;
      _stickyErr = true;
      return (DapAck.fault, null);
    }
    final idr = apIdrs[apsel];
    if (idr == null) return (DapAck.ok, read ? 0 : null);

    switch (reg) {
      case 0xFC:
        return (DapAck.ok, read ? idr : null);
      case 0x00:
        if (read) return (DapAck.ok, _csw[apsel] ?? cswReset);
        _csw[apsel] = wv!;
        return (DapAck.ok, null);
      case 0x04:
        if (read) return (DapAck.ok, _tar[apsel] ?? 0);
        _tar[apsel] = wv!;
        return (DapAck.ok, null);
      case 0x0C:
        final addr = _tar[apsel] ?? 0;
        final nonSecure = (_csw[apsel] ?? cswReset) & (1 << 30) != 0;
        if (trustZone && nonSecure && addr < 0xE0000000) {
          _stickyErr = true;
          return (DapAck.fault, null);
        }
        int? out;
        if (read) {
          out = _memRead(addr);
        } else {
          _memWrite(addr, wv!);
        }
        if ((_csw[apsel] ?? 0) & 0x30 == 0x10) _tar[apsel] = addr + 4;
        return (DapAck.ok, out);
      default:
        return (DapAck.ok, read ? 0 : null);
    }
  }
}
