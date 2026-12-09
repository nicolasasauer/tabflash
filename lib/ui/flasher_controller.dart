import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../dap_core/cmsis_dap.dart';
import '../dap_core/dap_transport.dart';
import '../dap_core/swd.dart';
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

/// Zustand und Abläufe von M0–M2: Gerät finden, DAP-Info, SWD-Verbindung.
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
    aps = [memAp.idr];
    cpuId = await memAp.readCpuId();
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
    if (dap != null) {
      dap = CmsisDap(dap!.transport, log: v ? _log : null);
    }
    notifyListeners();
  }
}
