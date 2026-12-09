import 'package:flutter/services.dart';

import '../dap_core/dap_transport.dart';
import 'usb_bridge.dart';

/// CMSIS-DAP v2 über zwei Bulk-Endpunkte des [UsbBridge].
class UsbDapTransport implements DapTransport {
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
        responseLength: packetSize < interface.bulkIn!.maxPacketSize
            ? interface.bulkIn!.maxPacketSize
            : packetSize,
        timeoutMs: timeoutMs,
      );
    } on PlatformException catch (e) {
      throw DapTransportException(e.message ?? e.code);
    }
  }
}
