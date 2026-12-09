# TabFlash – Projektregeln für Claude Code

Android-Flutter-App, die den Seeed XIAO MG24 (Sense) über dessen
CMSIS-DAP-Bridge (SAMD11) per SWD flasht – direkt vom Galaxy Tab S10 FE.
Der vollständige Plan steht in `docs/PLAN.md`.

## Regeln

- **Vor jeder Annahme über Register oder Adressen: Quelle nennen** (Kommentar
  im Code mit Dokument/Abschnitt oder Datei in pyOCD/OpenOCD/Device-Pack).
- **Kein Code, der gegen nicht geprüfte Adressen schreibt.** Werte mit Status
  „prüfen“ (unten) erst bestätigen, dann hier auf „bestätigt“ setzen.
- Hardware-Logik bleibt in reinem Dart (`lib/dap_core`, `lib/targets`,
  `lib/formats`) und wird mit dem simulierten DAP getestet
  (`test/support/simulated_dap.dart`). Kein Flutter-Import dort.
- Die Kotlin-Seite (`UsbBridge.kt`) bleibt dünn: Berechtigung, Öffnen,
  Interfaces beanspruchen, Bulk-Transfers. Keine Protokolllogik.
- Vor jedem Commit: `dart format lib test`, `flutter analyze`, `flutter test`.
- Sprache in UI, Log und Kommentaren: Deutsch.

## Hardware-Fakten

| Punkt | Wert | Status |
| --- | --- | --- |
| Ziel-MCU | EFR32MG24B220F1536IM48-B, Cortex-M33 @ 78 MHz | bestätigt (CNX, Seeed Wiki) |
| Flash/RAM | 1536 KB intern, 256 KB RAM, 4 MB SPI-Flash extern | bestätigt (Seeed Wiki) |
| Debug-Bridge | SAMD11, CMSIS-DAP + CDC-Seriell | bestätigt (Zephyr-Doku) |
| USB-IDs | VID 0x2886, PID 0x0062, CMSIS-DAPv2 (Bulk), FW 2.0.0 | Forum-Log, **am Gerät prüfen (M1)** |
| Flash-Startadresse | 0x08000000 | **prüfen** |
| Flash-Seitengröße | 8 KB | **prüfen** |
| Flash-Controller | MSC (Series 2): Adresse, Lock-Key, Befehle | **prüfen** |

ARM-Standardwerte, die `dap_core` schon nutzt (Quelle jeweils im Code):
DP-/MEM-AP-Register nach ARM IHI0031 (ADIv5.2), SWJ-Sequenzen nach ADIv5.2
und OpenOCD `swd.h`, CPUID 0xE000ED00 nach ARMv8-M ARM (DDI0553),
CMSIS-DAP-Kommandos nach der CMSIS-DAP Reference.

## Architektur

```
lib/
  usb/        usb_bridge.dart (Platform Channel), usb_dap_transport.dart
  dap_core/   dap_transport.dart, cmsis_dap.dart, swd.dart
  targets/    (ab M3/M4) flash_target.dart, efr32mg24.dart
  formats/    (ab M4) intel_hex.dart, bin.dart
  ui/         flasher_controller.dart, home_page.dart
android/app/src/main/kotlin/de/nsauer/tabflash/UsbBridge.kt
android/app/src/main/res/xml/device_filter.xml
test/support/simulated_dap.dart   SWD-Zielmodell für Unit-Tests
```

## Meilensteine

| Meilenstein | Stand |
| --- | --- |
| M0 Grundgerüst, Manifest, device_filter | Code fertig, am Tablet prüfen |
| M1 USB öffnen, Interfaces loggen, DAP_Info | Code fertig, am Tablet prüfen |
| M2 SWD-Connect, DPIDR, Power-up, MEM-AP, CPUID | Code fertig, am Tablet prüfen |
| M3 Speicherzugriff, Halt, Reset | offen |
| M4 Flashen (HEX/BIN, MSC) | offen |
| M5 UI, „Öffnen mit“, Log-Export | offen |
| M6 Serielles Terminal (CDC) | offen |
| M7 Recovery, BLE-OTA, weitere Chips | optional |

## Bauen und testen

- Lokal ohne Hardware: `flutter test` (simulierter DAP).
- APK: GitHub Actions (`.github/workflows/android.yml`) baut bei jedem Push
  eine Debug-APK als Artefakt `tabflash-debug-apk`.
- Mit PC + adb: `flutter run` aufs Tablet, Logcat-Filter `tabflash`.
- Referenz am PC: `pyocd pack install EFR32MG24`, dann
  `pyocd commander -t efr32mg24b220f1536im48` und `-v` für DAP-Mitschnitte.
