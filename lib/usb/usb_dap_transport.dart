import 'package:flutter/services.dart';

import '../dap_core/dap_transport.dart';
import 'usb_bridge.dart';

/// CMSIS-DAP v2 über zwei Bulk-Endpunkte des [UsbBridge].
class UsbDapTransport extends DapTransport {
  UsbDapTransport(this.bridge, this.interface, {this.timeoutMs = 1000})
    : packetSize = interface.bulkIn!.maxPacketSize;

  final UsbBridge bridge;
  final UsbInterfaceInfo interface;
  final int timeoutMs;

  @override
  int packetSize;

  @override
  Future<Uint8List> exchange(Uint8List request) async {
    try {
      return await bridge.exchange(
        outEndpoint: interface.bulkOut!.address,
        inEndpoint: interface.bulkIn!.address,
        data: request,
        // Antworten können bis zu packetSize lang sein; der Puffer muss
        // mindestens eine volle Bulk-Paketgröße fassen.
        responseLength: _responseLength,
        timeoutMs: timeoutMs,
      );
    } on PlatformException catch (e) {
      throw DapTransportException(e.message ?? e.code);
    }
  }

  int get _responseLength => packetSize < interface.bulkIn!.maxPacketSize
      ? interface.bulkIn!.maxPacketSize
      : packetSize;

  @override
  Future<List<Uint8List>> exchangeBatch(List<Uint8List> requests) async {
    try {
      return await bridge.exchangeBatch(
        outEndpoint: interface.bulkOut!.address,
        inEndpoint: interface.bulkIn!.address,
        packets: requests,
        responseLength: _responseLength,
        window: pipelineDepth,
        timeoutMs: timeoutMs,
      );
    } on PlatformException catch (e) {
      throw DapTransportException(e.message ?? e.code);
    }
  }
}
