import 'dart:async';

import 'package:flutter/services.dart';

/// Bekannte USB-IDs. Quelle: docs/PLAN.md (OpenOCD-Log im Seeed-Forum).
abstract final class KnownUsbIds {
  static const seeedVid = 0x2886;
  static const xiaoMg24Pid = 0x0062;
}

class UsbEndpointInfo {
  UsbEndpointInfo.fromMap(Map<Object?, Object?> m)
    : address = m['address'] as int,
      direction = m['direction'] as String,
      type = m['type'] as String,
      maxPacketSize = m['maxPacketSize'] as int,
      interval = m['interval'] as int? ?? 0;

  final int address;
  final String direction;
  final String type;
  final int maxPacketSize;
  final int interval;

  bool get isIn => direction == 'in';
  bool get isBulk => type == 'bulk';

  @override
  String toString() =>
      'EP 0x${address.toRadixString(16).padLeft(2, '0')} $direction $type '
      'max $maxPacketSize';
}

class UsbInterfaceInfo {
  UsbInterfaceInfo.fromMap(Map<Object?, Object?> m)
    : id = m['id'] as int,
      alternateSetting = m['alternateSetting'] as int? ?? 0,
      name = m['name'] as String?,
      interfaceClass = m['interfaceClass'] as int,
      interfaceSubclass = m['interfaceSubclass'] as int,
      interfaceProtocol = m['interfaceProtocol'] as int,
      endpoints = [
        for (final e in m['endpoints'] as List<Object?>)
          UsbEndpointInfo.fromMap(e as Map<Object?, Object?>),
      ];

  final int id;
  final int alternateSetting;
  final String? name;
  final int interfaceClass;
  final int interfaceSubclass;
  final int interfaceProtocol;
  final List<UsbEndpointInfo> endpoints;

  UsbEndpointInfo? get bulkIn =>
      endpoints.where((e) => e.isBulk && e.isIn).firstOrNull;
  UsbEndpointInfo? get bulkOut =>
      endpoints.where((e) => e.isBulk && !e.isIn).firstOrNull;

  /// CMSIS-DAP v2: Vendor-Klasse, Interface-String enthält "CMSIS-DAP",
  /// Bulk-OUT + Bulk-IN. Quelle: CMSIS-DAP Reference, "USB Configuration"
  /// (https://arm-software.github.io/CMSIS-DAP/latest/dap_firmware.html).
  bool get isCmsisDapV2 =>
      interfaceClass == 0xFF &&
      (name?.contains('CMSIS-DAP') ?? false) &&
      bulkIn != null &&
      bulkOut != null;

  /// CDC-Datenschnittstelle (Klasse 0x0A).
  bool get isCdcData => interfaceClass == 0x0A;

  String get className => switch (interfaceClass) {
    0x02 => 'CDC-Control',
    0x03 => 'HID',
    0x08 => 'Mass Storage',
    0x0A => 'CDC-Data',
    0xFF => 'Vendor',
    _ => 'Klasse 0x${interfaceClass.toRadixString(16)}',
  };

  @override
  String toString() =>
      'IF $id${alternateSetting != 0 ? '/alt$alternateSetting' : ''} '
      '$className (${interfaceSubclass.toRadixString(16)}/'
      '${interfaceProtocol.toRadixString(16)}) '
      '"${name ?? ''}"';
}

class UsbDeviceInfo {
  UsbDeviceInfo.fromMap(Map<Object?, Object?> m)
    : deviceName = m['deviceName'] as String,
      vendorId = m['vendorId'] as int,
      productId = m['productId'] as int,
      manufacturerName = m['manufacturerName'] as String?,
      productName = m['productName'] as String?,
      serialNumber = m['serialNumber'] as String?,
      version = m['version'] as String?,
      hasPermission = m['hasPermission'] as bool? ?? false,
      interfaces = [
        for (final i in m['interfaces'] as List<Object?>)
          UsbInterfaceInfo.fromMap(i as Map<Object?, Object?>),
      ];

  final String deviceName;
  final int vendorId;
  final int productId;
  final String? manufacturerName;
  final String? productName;
  final String? serialNumber;
  final String? version;
  final bool hasPermission;
  final List<UsbInterfaceInfo> interfaces;

  bool get isXiaoMg24 =>
      vendorId == KnownUsbIds.seeedVid && productId == KnownUsbIds.xiaoMg24Pid;

  UsbInterfaceInfo? get cmsisDapInterface =>
      interfaces.where((i) => i.isCmsisDapV2).firstOrNull;

  String get ids =>
      '${vendorId.toRadixString(16).padLeft(4, '0')}:'
      '${productId.toRadixString(16).padLeft(4, '0')}';

  String get label => '${productName ?? 'USB-Gerät'} ($ids)';
}

sealed class UsbEvent {
  const UsbEvent(this.device);
  final UsbDeviceInfo device;
}

class UsbAttached extends UsbEvent {
  const UsbAttached(super.device);
}

class UsbDetached extends UsbEvent {
  const UsbDetached(super.device);
}

/// Dart-Seite des Platform Channels zu `UsbBridge.kt`.
class UsbBridge {
  UsbBridge({MethodChannel? methods, EventChannel? events})
    : _methods = methods ?? const MethodChannel('tabflash/usb'),
      _events = events ?? const EventChannel('tabflash/usb_events');

  final MethodChannel _methods;
  final EventChannel _events;

  Stream<UsbEvent>? _eventStream;

  Stream<UsbEvent> get events =>
      _eventStream ??= _events.receiveBroadcastStream().map((e) {
        final m = e as Map<Object?, Object?>;
        final d = UsbDeviceInfo.fromMap(m['device'] as Map<Object?, Object?>);
        return m['event'] == 'attached' ? UsbAttached(d) : UsbDetached(d);
      }).asBroadcastStream();

  Future<List<UsbDeviceInfo>> listDevices() async {
    final list = await _methods.invokeListMethod<Object?>('listDevices');
    return [
      for (final d in list ?? const [])
        UsbDeviceInfo.fromMap(d as Map<Object?, Object?>),
    ];
  }

  Future<UsbDeviceInfo?> launchDevice() async {
    final m = await _methods.invokeMapMethod<Object?, Object?>('launchDevice');
    return m == null ? null : UsbDeviceInfo.fromMap(m);
  }

  Future<bool> requestPermission(String deviceName) async =>
      await _methods.invokeMethod<bool>('requestPermission', {
        'device': deviceName,
      }) ??
      false;

  Future<UsbDeviceInfo> open(String deviceName) async {
    final m = await _methods.invokeMapMethod<Object?, Object?>('open', {
      'device': deviceName,
    });
    return UsbDeviceInfo.fromMap(m!);
  }

  Future<void> close() => _methods.invokeMethod('close');

  Future<bool> claimInterface(int number) async =>
      await _methods.invokeMethod<bool>('claimInterface', {
        'interface': number,
      }) ??
      false;

  Future<bool> releaseInterface(int number) async =>
      await _methods.invokeMethod<bool>('releaseInterface', {
        'interface': number,
      }) ??
      false;

  Future<int> bulkOut(
    int endpoint,
    Uint8List data, {
    int timeoutMs = 1000,
  }) async =>
      await _methods.invokeMethod<int>('bulkOut', {
        'endpoint': endpoint,
        'data': data,
        'timeout': timeoutMs,
      }) ??
      -1;

  Future<Uint8List> bulkIn(
    int endpoint,
    int length, {
    int timeoutMs = 1000,
  }) async =>
      await _methods.invokeMethod<Uint8List>('bulkIn', {
        'endpoint': endpoint,
        'length': length,
        'timeout': timeoutMs,
      }) ??
      Uint8List(0);

  /// OUT-Paket senden und Antwort lesen, in einem Kanal-Roundtrip.
  Future<Uint8List> exchange({
    required int outEndpoint,
    required int inEndpoint,
    required Uint8List data,
    required int responseLength,
    int timeoutMs = 1000,
  }) async =>
      await _methods.invokeMethod<Uint8List>('exchange', {
        'out': outEndpoint,
        'in': inEndpoint,
        'data': data,
        'length': responseLength,
        'timeout': timeoutMs,
      }) ??
      Uint8List(0);

  /// Mehrere Pakete senden und alle Antworten lesen, mit bis zu [window]
  /// Paketen gleichzeitig unterwegs.
  Future<List<Uint8List>> exchangeBatch({
    required int outEndpoint,
    required int inEndpoint,
    required List<Uint8List> packets,
    required int responseLength,
    int window = 1,
    int timeoutMs = 1000,
  }) async {
    final list = await _methods.invokeListMethod<Uint8List>('exchangeBatch', {
      'out': outEndpoint,
      'in': inEndpoint,
      'packets': packets,
      'length': responseLength,
      'window': window,
      'timeout': timeoutMs,
    });
    return list ?? const [];
  }
}
