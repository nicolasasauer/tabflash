import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show Key;
import 'package:material_ui/material_ui.dart' show SelectableText;
import 'package:flutter_test/flutter_test.dart';
import 'package:tabflash/main.dart';
import 'package:tabflash/ui/flasher_controller.dart';

import 'support/hex_writer.dart';
import 'support/simulated_dap.dart';

/// Gerätebeschreibung, wie `UsbBridge.kt` sie liefert. Aufbau nach der
/// Zephyr-Doku (CMSIS-DAP + CDC); die echten Werte zeigt M1 im Log.
Map<String, Object?> _xiao({bool permission = true}) => {
  'deviceName': '/dev/bus/usb/001/002',
  'vendorId': 0x2886,
  'productId': 0x0062,
  'manufacturerName': 'Seeed Studio',
  'productName': 'XIAO MG24',
  'serialNumber': 'ABC123',
  'version': '2.00',
  'hasPermission': permission,
  'interfaces': [
    {
      'id': 0,
      'alternateSetting': 0,
      'name': 'CMSIS-DAP v2 Interface',
      'interfaceClass': 0xFF,
      'interfaceSubclass': 0,
      'interfaceProtocol': 0,
      'endpoints': [
        {
          'address': 0x01,
          'direction': 'out',
          'type': 'bulk',
          'maxPacketSize': 64,
          'interval': 0,
        },
        {
          'address': 0x82,
          'direction': 'in',
          'type': 'bulk',
          'maxPacketSize': 64,
          'interval': 0,
        },
      ],
    },
    {
      'id': 1,
      'alternateSetting': 0,
      'name': null,
      'interfaceClass': 0x02,
      'interfaceSubclass': 2,
      'interfaceProtocol': 1,
      'endpoints': [
        {
          'address': 0x83,
          'direction': 'in',
          'type': 'interrupt',
          'maxPacketSize': 8,
          'interval': 10,
        },
      ],
    },
    {
      'id': 2,
      'alternateSetting': 0,
      'name': null,
      'interfaceClass': 0x0A,
      'interfaceSubclass': 0,
      'interfaceProtocol': 0,
      'endpoints': [
        {
          'address': 0x04,
          'direction': 'out',
          'type': 'bulk',
          'maxPacketSize': 64,
          'interval': 0,
        },
        {
          'address': 0x85,
          'direction': 'in',
          'type': 'bulk',
          'maxPacketSize': 64,
          'interval': 0,
        },
      ],
    },
  ],
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <String>[];

  setUp(() {
    calls.clear();
    messenger.setMockMethodCallHandler(const MethodChannel('tabflash/usb'), (
      call,
    ) async {
      calls.add(call.method);
      return switch (call.method) {
        'listDevices' => [_xiao(permission: false)],
        'launchDevice' => null,
        'requestPermission' => true,
        'open' => _xiao(),
        'claimInterface' => true,
        'close' => null,
        _ => throw MissingPluginException(call.method),
      };
    });
    messenger.setMockMethodCallHandler(
      const MethodChannel('tabflash/usb_events'),
      (call) async => null,
    );
  });

  testWidgets('M1 + M2 Ablauf mit simuliertem DAP', (tester) async {
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Finder value(String v) =>
        find.byWidgetPredicate((w) => w is SelectableText && w.data == v);
    final sim = SimulatedDap();
    final c = FlasherController(
      transportFactory: (_, intf) {
        expect(intf.id, 0);
        return sim;
      },
    );
    await c.init();
    await tester.pumpWidget(TabFlashApp(controller: c));
    await tester.pumpAndSettle();
    expect(find.textContaining('nicht verbunden'), findsOneWidget);

    await tester.tap(find.byKey(const Key('connectProbe')));
    await tester.pumpAndSettle();
    expect(
      calls,
      containsAllInOrder(['requestPermission', 'open', 'claimInterface']),
    );
    expect(value('2.0.0'), findsOneWidget);
    expect(c.logText, contains('CMSIS-DAP v2 Interface'));

    await tester.tap(find.byKey(const Key('connectTarget')));
    await tester.pumpAndSettle();
    expect(c.state, ProbeState.targetConnected);
    expect(value('0x6ba02477'), findsOneWidget);
    expect(find.textContaining('Cortex-M33'), findsWidgets);
    expect(c.log.where((l) => l.isError), isEmpty);
  });

  testWidgets('Fehler landen lesbar im Log', (tester) async {
    final c = FlasherController(
      transportFactory: (_, _) => SimulatedDap(connected: false),
    );
    await c.init();
    await tester.pumpWidget(TabFlashApp(controller: c));
    await tester.tap(find.byKey(const Key('connectTarget')));
    await tester.pumpAndSettle();
    expect(c.state, ProbeState.probeConnected);
    expect(
      c.log.where((l) => l.isError).single.text,
      contains('Kein SWD-Ziel'),
    );
  });

  testWidgets('M3: Geräteinfo, Reset + Halt, Messung über die Oberfläche', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1600, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final sim = SimulatedDap();
    final c = FlasherController(transportFactory: (_, _) => sim);
    await c.init();
    await tester.pumpWidget(TabFlashApp(controller: c));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('deviceInfo')));
    await tester.pumpAndSettle();
    expect(c.deviceInfo?['Chip'], 'EFR32MG24B220F1536');
    expect(c.logText, contains('08000000  00 00 04 20 01 01 00 08'));

    await tester.tap(find.byKey(const Key('resetHalt')));
    await tester.pumpAndSettle();
    expect(c.coreStatus?.halted, isTrue);
    expect(sim.resetCount, 1);

    await tester.tap(find.byKey(const Key('resume')));
    await tester.pumpAndSettle();
    expect(sim.coreHalted, isFalse);

    await tester.tap(find.byKey(const Key('benchmark')));
    await tester.pumpAndSettle();
    expect(c.benchmark?.workingDepths, {1, 2});
    expect(c.pipelineDepth, c.benchmark!.bestDepth);
    expect(c.log.where((l) => l.isError), isEmpty, reason: c.logText);
  });

  testWidgets('M4: HEX wählen, flashen, prüfen, starten', (tester) async {
    tester.view.physicalSize = const Size(1600, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final data = [for (var i = 0; i < 600; i++) (i * 13) & 0xFF];
    data.setRange(0, 8, [0x00, 0x10, 0x00, 0x20, 0x71, 0x01, 0x00, 0x08]);
    final hex = toIntelHex({0x08000000: data});
    messenger.setMockMethodCallHandler(const MethodChannel('tabflash/files'), (
      call,
    ) async {
      expect(call.method, 'pickFile');
      return {
        'name': 'blink.ino.hex',
        'bytes': Uint8List.fromList(ascii.encode(hex)),
      };
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(
        const MethodChannel('tabflash/files'),
        null,
      ),
    );
    final sim = SimulatedDap();
    final c = FlasherController(transportFactory: (_, _) => sim);
    await c.init();
    await tester.pumpWidget(TabFlashApp(controller: c));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('pickFirmware')));
    await tester.pumpAndSettle();
    expect(c.firmware?.format, 'Intel HEX');
    expect(
      c.logText,
      contains('Vektortabelle: SP 0x20001000, Reset 0x8000171'),
    );
    expect(
      find.byWidgetPredicate(
        (w) => w is SelectableText && w.data == 'blink.ino.hex',
      ),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const Key('flash')));
    await tester.pumpAndSettle();
    expect(c.log.where((l) => l.isError), isEmpty, reason: c.logText);
    expect(c.lastFlash?.verified, isTrue);
    expect(sim.memory[0x08000000], 0x20001000);
    expect(sim.memory[0x08000004], 0x08000171);
    expect(sim.erasedPages, [0x08000000]);
    expect(sim.coreHalted, isFalse); // danach gestartet
    expect(sim.resetCount, 2); // Reset + Halt vorher, Reset danach
    expect(c.logText, contains('Prüfung OK'));
    expect(c.logText, contains('Firmware gestartet'));
  });

  testWidgets('M4: kaputte Datei wird gemeldet, Flashen bleibt aus', (
    tester,
  ) async {
    final c = FlasherController(transportFactory: (_, _) => SimulatedDap());
    await c.init();
    await tester.pumpWidget(TabFlashApp(controller: c));
    c.loadFirmwareBytes(
      'kaputt.hex',
      Uint8List.fromList(ascii.encode(':0400000001020304F3\n:00000001FF\n')),
    );
    await tester.pumpAndSettle();
    expect(c.firmware, isNull);
    expect(c.log.last.isError, isTrue);
    expect(c.log.last.text, contains('Prüfsumme'));
  });
}
