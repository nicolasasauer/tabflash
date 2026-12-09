// Läuft in CI auf einem Android-Emulator (ohne USB-Gerät).
//
// Prüft, was Unit-Tests nicht sehen: Die echte Kotlin-UsbBridge startet,
// registriert ihre Receiver ohne Absturz (Android 14+ verlangt Flags),
// beantwortet alle Kanal-Methoden und liefert verständliche Fehler.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:tabflash/main.dart';
import 'package:tabflash/ui/flasher_controller.dart';
import 'package:tabflash/usb/usb_bridge.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('App startet, Bridge antwortet, kein Gerät', (tester) async {
    final c = FlasherController();
    await c.init();
    await tester.pumpWidget(TabFlashApp(controller: c));
    await tester.pumpAndSettle();

    expect(c.devices, isEmpty);
    expect(c.state, ProbeState.noDevice);
    expect(find.textContaining('Kein Board gefunden'), findsOneWidget);
    expect(c.log.where((l) => l.isError), isEmpty, reason: c.logText);
  });

  testWidgets('Kanal-Methoden liefern saubere Fehler', (tester) async {
    final bridge = UsbBridge();
    expect(await bridge.listDevices(), isEmpty);
    expect(await bridge.launchDevice(), isNull);

    await expectLater(
      bridge.requestPermission('/dev/bus/usb/999/999'),
      throwsA(
        isA<PlatformException>().having(
          (e) => e.message,
          'message',
          contains('nicht gefunden'),
        ),
      ),
    );
    await expectLater(
      bridge.claimInterface(0),
      throwsA(
        isA<PlatformException>().having(
          (e) => e.message,
          'message',
          contains('Kein Gerät geöffnet'),
        ),
      ),
    );
    await expectLater(
      bridge.exchangeBatch(
        outEndpoint: 0x03,
        inEndpoint: 0x84,
        packets: [
          Uint8List.fromList([0x00, 0xFF]),
        ],
        responseLength: 64,
        window: 2,
      ),
      throwsA(
        isA<PlatformException>().having(
          (e) => e.message,
          'message',
          contains('Kein Gerät geöffnet'),
        ),
      ),
    );
    // close ohne offenes Gerät ist erlaubt.
    await bridge.close();
  });

  testWidgets('Event-Stream lässt sich abonnieren und kündigen', (
    tester,
  ) async {
    final sub = UsbBridge().events.listen((_) {});
    await tester.pump(const Duration(milliseconds: 200));
    await sub.cancel();
  });
}
