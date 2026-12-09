import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../dap_core/benchmark.dart';
import '../dap_core/cmsis_dap.dart';
import '../dap_core/cortex_m.dart';
import '../dap_core/dap_transport.dart';
import '../dap_core/hexdump.dart';
import '../dap_core/swd.dart';
import '../targets/efr32mg24.dart';
import '../usb/usb_bridge.dart';
import '../usb/usb_dap_transport.dart';

typedef TransportFactory = DapTransport Function(
  UsbBridge bridge,
  UsbInterfaceInfo intf,
);

enum ProbeState { noDevice, found, probeConnected, targetConnected }

class LogLine {
  LogLine(this.text, {this.isError = false}) : time = DateTime.now();
  final DateTime time;
  final String text;
  final bool isError;

  @override
  String toString() {
    final t = time.toIso8601String().substring(11, 23);
    return '$t ${isError ? '!! ' : ''}$text';
  }
}

/// Zustand und Abläufe: Gerät finden, DAP-Info, SWD-Verbindung (M0–M2),
/// Speicher, Halt/Reset und Geschwindigkeitsmessung (M3).
class FlasherController extends ChangeNotifier {
  FlasherController({UsbBridge? bridge, TransportFactory? transportFactory})
    : bridge = bridge ?? UsbBridge(),
      _transportFactory = transportFactory ?? ((b, i) => UsbDapTransport(b, i));

  final UsbBridge bridge;
  final TransportFactory _transportFactory;
  StreamSubscription<UsbEvent>? _sub;

  final List<LogLine> log = [];
  bool verboseDap = false;
  bool busy = false;

  List<UsbDeviceInfo> devices = [];
  UsbDeviceInfo? device;
  UsbInterfaceInfo? dapInterface;
  CmsisDap? dap;
  DapProbeInfo? probeInfo;
  Dpidr? dpidr;
  List<ApIdr> aps = [];
  CpuId? cpuId;

  // M3
  MemAp? memAp;
  CortexM? core;
  CoreStatus? coreStatus;
  Map<String, String>? deviceInfo;
  DapBenchmarkResult? benchmark;
  final target = const Efr32Mg24();

  bool get targetReady => core != null;

  ProbeState get state {
    if (cpuId != null || dpidr != null) return ProbeState.targetConnected;
    if (probeInfo != null) return ProbeState.probeConnected;
    if (device != null) return ProbeState.found;
    return ProbeState.noDevice;
  }

  void _log(String text, {bool error = false}) {
    log.add(LogLine(text, isError: error));
    if (log.length > 5000) log.removeRange(0, log.length - 5000);
    debugPrint('[tabflash] $text');
    notifyListeners();
  }

  String get logText => log.join('\n');

  Future<void> init() async {
    _sub = bridge.events.listen(
      _onEvent,
      onError: (Object e) {
        _log('USB-Ereignis-Fehler: $e', error: true);
      },
    );
    final launch = await bridge.launchDevice();
    if (launch != null) _log('Gestartet durch Einstecken: ${launch.label}');
    await refresh();
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  void _onEvent(UsbEvent e) {
    switch (e) {
      case UsbAttached(:final device):
        // Android meldet dasselbe Einstecken oft doppelt: als Broadcast und
        // als Activity-Intent (nach der Rückfrage „Mit TabFlash öffnen?“).
        if (devices.any((d) => d.deviceName == device.deviceName)) return;
        _log('Eingesteckt: ${device.label}');
      case UsbDetached(:final device):
        _log('Abgezogen: ${device.label}');
        if (this.device?.deviceName == device.deviceName) _resetSession();
    }
    refresh();
  }

  void _resetSession() {
    dap = null;
    dapInterface = null;
    probeInfo = null;
    dpidr = null;
    aps = [];
    cpuId = null;
    memAp = null;
    core = null;
    coreStatus = null;
    deviceInfo = null;
    benchmark = null;
  }

  Future<void> refresh() async {
    try {
      devices = await bridge.listDevices();
    } on PlatformException catch (e) {
      _log('Geräteliste: ${e.message}', error: true);
      return;
    } on MissingPluginException {
      _log(
        'USB-Bridge nicht verfügbar (läuft die App auf Android?)',
        error: true,
      );
      return;
    }
    final xiao = devices.where((d) => d.isXiaoMg24).firstOrNull;
    final keep = devices
        .where((d) => d.deviceName == device?.deviceName)
        .firstOrNull;
    final next = keep ?? xiao ?? devices.firstOrNull;
    if (next?.deviceName != device?.deviceName) _resetSession();
    device = next;
    notifyListeners();
  }

  void selectDevice(UsbDeviceInfo d) {
    if (d.deviceName == device?.deviceName) return;
    _resetSession();
    device = d;
    notifyListeners();
  }

  Future<T?> _run<T>(String what, Future<T> Function() body) async {
    if (busy) return null;
    busy = true;
    notifyListeners();
    try {
      return await body();
    } catch (e) {
      _log('$what fehlgeschlagen: $e', error: true);
      return null;
    } finally {
      busy = false;
      notifyListeners();
    }
  }

  /// M1: Gerät öffnen, Descriptor loggen, CMSIS-DAP beanspruchen, DAP_Info.
  Future<void> connectProbe() => _run('Verbinden', _connectProbe);

  Future<void> _connectProbe() async {
    final d = device;
    if (d == null) throw StateError('Kein USB-Gerät gefunden');
    _resetSession();
    _log('Berechtigung für ${d.label} anfragen …');
    if (!await bridge.requestPermission(d.deviceName)) {
      throw StateError('USB-Berechtigung verweigert');
    }
    final opened = await bridge.open(d.deviceName);
    device = opened;
    _log(
      'Geöffnet: ${opened.manufacturerName ?? '?'} / '
      '${opened.productName ?? '?'}, S/N ${opened.serialNumber ?? '?'}, '
      'USB ${opened.version ?? '?'}',
    );
    for (final i in opened.interfaces) {
      _log('  $i');
      for (final e in i.endpoints) {
        _log('      $e');
      }
    }
    final intf = opened.cmsisDapInterface;
    if (intf == null) {
      throw StateError(
        'Keine CMSIS-DAP-v2-Schnittstelle (Vendor-Klasse, Bulk, Name '
        '"CMSIS-DAP") gefunden',
      );
    }
    if (!await bridge.claimInterface(intf.id)) {
      throw StateError('Interface ${intf.id} lässt sich nicht beanspruchen');
    }
    _log('CMSIS-DAP: Interface ${intf.id} beansprucht');
    dapInterface = intf;
    final transport = _transportFactory(bridge, intf);
    dap = CmsisDap(transport, log: verboseDap ? _log : null);
    probeInfo = await dap!.readInfo();
    probeInfo!.toDisplayMap().forEach((k, v) => _log('  $k: $v'));
    // Die "2.0.0" aus dem OpenOCD-Log ist die CMSIS-DAP-Protokollversion,
    // keine Firmware-Version (free-dap meldet DAP_Info 0x09 leer).
    final proto = probeInfo!.protocolVersion;
    if (proto == null || !proto.startsWith('2.')) {
      _log('Hinweis: CMSIS-DAP-Version $proto, erwartet 2.x (Bulk)');
    }
  }

  /// M2: SWD-Verbindung, DPIDR, Power-up, MEM-AP, CPUID.
  Future<void> connectTarget() => _run('SWD-Verbindung', () async {
    if (dap == null) await _connectProbe();
    final d = dap!;
    dpidr = null;
    cpuId = null;
    aps = [];
    final dp = DebugPort(d, log: _log);
    dpidr = await dp.connect();
    notifyListeners();
    final memAp = await dp.findMemAp();
    aps = dp.aps;
    cpuId = await memAp.readCpuId();
    this.memAp = memAp;
    core = CortexM(memAp, log: _log);
    coreStatus = await core!.status();
    _log(coreStatus.toString());
    _log(cpuId.toString());
    if (cpuId!.isCortexM33) {
      _log(
        'Cortex-M33 erkannt: M2 bestanden, wenn DPIDR/CPUID zu pyOCD passen.',
      );
    } else {
      _log('Unerwarteter Kern: ${cpuId!.coreName}', error: true);
    }
    try {
      await d.hostStatus(type: 0, on: true);
    } catch (_) {
      // LED ist optional.
    }
  });

  Future<void> disconnect() => _run('Trennen', () async {
    try {
      if (dap != null) await dap!.disconnect();
    } catch (_) {}
    await bridge.close();
    _resetSession();
    _log('Getrennt');
  });

  void clearLog() {
    log.clear();
    notifyListeners();
  }

  void setVerbose(bool v) {
    verboseDap = v;
    dap?.log = v ? _log : null;
    notifyListeners();
  }

  int get pipelineDepth => dap?.transport.pipelineDepth ?? 1;

  // --- M3 --------------------------------------------------------------------

  Future<void> _ensureTarget() async {
    if (core != null) return;
    if (dap == null) await _connectProbe();
    final dp = DebugPort(dap!, log: _log);
    dpidr = await dp.connect();
    final ap = await dp.findMemAp();
    aps = dp.aps;
    cpuId = await ap.readCpuId();
    memAp = ap;
    core = CortexM(ap, log: _log);
  }

  /// DEVINFO auslesen und die ersten 256 Byte Flash als Hexdump loggen.
  Future<void> readDeviceInfo() => _run('Geräteinfo', () async {
    await _ensureTarget();
    deviceInfo = await target.readDeviceInfo(memAp!);
    _log('DEVINFO (0x${Efr32Mg24.devinfoBase.toRadixString(16)}):');
    deviceInfo!.forEach((k, v) => _log('  $k: $v'));
    final sw = Stopwatch()..start();
    final data = await memAp!.readBytes(target.flashBase, 256);
    _log(
      'Flash ab 0x${target.flashBase.toRadixString(16)} '
      '(256 Byte in ${sw.elapsedMilliseconds} ms):',
    );
    for (final l in hexdump(data, baseAddress: target.flashBase)) {
      _log(l);
    }
  });

  Future<void> refreshCoreStatus() => _run('Kernstatus', () async {
    await _ensureTarget();
    coreStatus = await core!.status();
    _log(coreStatus.toString());
  });

  Future<void> haltCore() => _run('Anhalten', () async {
    await _ensureTarget();
    coreStatus = await core!.halt();
  });

  Future<void> resumeCore() => _run('Weiterlaufen', () async {
    await _ensureTarget();
    coreStatus = await core!.resume();
  });

  Future<void> resetCore({bool halt = false}) => _run('Reset', () async {
    await _ensureTarget();
    coreStatus = await core!.reset(halt: halt);
  });

  /// Misst Kommando-Latenz und Lesedurchsatz und übernimmt die beste
  /// fehlerfreie Pipeline-Tiefe.
  Future<void> runBenchmark() => _run('Messung', () async {
    await _ensureTarget();
    _log('Geschwindigkeit messen …');
    final r = await runDapBenchmark(
      dap!,
      memAp!,
      packetCount: probeInfo?.packetCount ?? 1,
      readAddr: target.flashBase,
    );
    benchmark = r;
    for (final l in r.lines) {
      _log(l);
    }
    dap!.transport.pipelineDepth = r.bestDepth;
    _log('Pipeline-Tiefe jetzt ${r.bestDepth}');
  });
}
