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
| USB-IDs | VID 0x2886, PID 0x0062, CMSIS-DAP 2.0.0 (Bulk) | bestätigt am Board (M1) |
| Flash-Startadresse | 0x08000000, Größe 0x180000 | bestätigt (gecko_sdk gsdk_4.4, `efr32mg24b220f1536im48.h`: FLASH_BASE/FLASH_SIZE) |
| Flash-Seitengröße | 8 KB (0x2000) | bestätigt (ebd. FLASH_PAGE_SIZE; DEVINFO.MEMINFO am Board: 8 KB) |
| Flash-Controller | MSC_S 0x40030000; WRITECTRL 0x0C (WREN Bit 0), WRITECMD 0x10 (ERASEPAGE 0x2, WRITEEND 0x4), ADDRB 0x14, WDATA 0x18, STATUS 0x1C (BUSY 0x1, LOCKED 0x2, INVADDR 0x4, WDATAREADY 0x8, PENDING 0x20, REGLOCK 0x10000), LOCK 0x3C (Key 0x1B71); Ablauf nach emlib | bestätigt (gecko_sdk gsdk_4.4 `efr32mg24_msc.h`, `em_msc.c` Series-2-Zweig); am Board in M4 prüfen |
| MSC-Takt | CMU_S 0x40008000, CLKEN1 0x68, Bit 16 MSC | bestätigt (ebd. `efr32mg24_cmu.h`, `em_msc.c` `MSC_Init`) |
| Match-Transfers | free-dap kann Match Value/Mask in `DAP_Transfer`; `match_retry` per TransferConfigure (nach Connect 0) | bestätigt (free-dap `dap.c`, `dap_transfer`) |
| DEVINFO | 0x0FE08000; INFO, PART, MEMINFO, MSIZE, PKGINFO, …, EUI64L 0x48, EUI64H 0x4C | bestätigt (ebd. DEVINFO_BASE, `efr32mg24_devinfo.h`, emlib `em_system.c`) |
| SRAM | 0x20000000, 256 KB | bestätigt (ebd. SRAM_BASE/SRAM_SIZE) |
| Adapter-Firmware | free-dap (Alex Taradov), „Generic CMSIS-DAP Adapter“, DAP_Info 0x09 leer, Paketgröße 64, 2 Pakete gepuffert | bestätigt am Board |
| USB-Interfaces | IF0 HID (CMSIS-DAP v1), IF1 Vendor Bulk (CMSIS-DAP v2, EP 0x03 out / 0x84 in), IF2 CDC-Control, IF3 CDC-Data (EP 0x07 out / 0x86 in) | bestätigt am Board |
| DPIDR | 0x6BA02477 (DPv2, ARM) | bestätigt am Board (M2) |
| APs | AP0 AHB3-AP (0x84770001), AP1 APB-AP (0x54770002), AP2/AP3 AHB3-AP | bestätigt am Board; Rolle von AP1–3 noch offen |
| MEM-AP0 CSW | Reset 0x43800042 (HNONSEC=1, SDEVICEEN=1); gesetzt 0x03800052 = Secure-Zugriff | am Board: mit HNONSEC=1 faulten Flash und DEVINFO (TrustZone). Secure wie pyOCD/OpenOCD; bestätigt am Board (M3) |
| CPUID | 0x410FD214, Cortex-M33 r0p4 | bestätigt am Board (M2) |
| USB-Latenz | 6,1 ms je Einzelkommando ohne Log (40–50 ms waren Log-Overhead) | gemessen am Board (M3) |
| Batch/Pipelining | Tiefe 1: 0,44 ms/Kommando, 25,9 KB/s Lesen; Tiefe 2: 0,27 ms, 37,9 KB/s | gemessen am Board (M3); Tiefe 2 Standard-Empfehlung |
| DEVINFO am Board | EFR32MG24B220F1536, Rev 22, 1536 KB Flash, 256 KB RAM, Seite 8 KB, PKGINFO 0xff304d01 | bestätigt am Board (M3), MEMINFO-Seitengröße passt |

ARM-Standardwerte, die `dap_core` schon nutzt (Quelle jeweils im Code):
DP-/MEM-AP-Register nach ARM IHI0031 (ADIv5.2), SWJ-Sequenzen nach ADIv5.2
und OpenOCD `swd.h`, CPUID 0xE000ED00, DHCSR 0xE000EDF0, DEMCR 0xE000EDFC,
AIRCR 0xE000ED0C nach ARMv8-M ARM (DDI0553), CMSIS-DAP-Kommandos nach der
CMSIS-DAP Reference. TAR-Auto-Increment nur innerhalb 1 KB (IHI0031).

Silicon-Labs-Header holen (für M4):
`https://raw.githubusercontent.com/SiliconLabs/gecko_sdk/gsdk_4.4/platform/Device/SiliconLabs/EFR32MG24/Include/<datei>`

## Architektur

```
lib/
  usb/        usb_bridge.dart (Platform Channel), usb_dap_transport.dart,
              file_bridge.dart (Dateiauswahl)
  dap_core/   dap_transport.dart (inkl. exchangeBatch/Pipelining),
              cmsis_dap.dart (Kommandos, DapBatch), swd.dart (DP, MEM-AP,
              Blockzugriff), cortex_m.dart (Halt/Reset), benchmark.dart,
              hexdump.dart
  targets/    flash_target.dart, efr32mg24.dart (DEVINFO, Flash-Layout),
              efr32mg24_msc.dart (Löschen/Schreiben/Prüfen über MSC)
  formats/    firmware_image.dart, intel_hex.dart, elf.dart, bin.dart,
              firmware_loader.dart (Formaterkennung)
  ui/         flasher_controller.dart, home_page.dart
android/app/src/main/kotlin/de/nsauer/tabflash/UsbBridge.kt, FileBridge.kt
android/app/src/main/res/xml/device_filter.xml
test/support/simulated_dap.dart   SWD-Zielmodell für Unit-Tests
```

## Meilensteine

| Meilenstein | Stand |
| --- | --- |
| M0 Grundgerüst, Manifest, device_filter | bestanden am Tablet |
| M1 USB öffnen, Interfaces loggen, DAP_Info | bestanden am Tablet |
| M2 SWD-Connect, DPIDR, Power-up, MEM-AP, CPUID | bestanden am Tablet (Abgleich mit pyOCD optional) |
| M3 Speicherzugriff, Halt, Reset, DEVINFO, Messung | bestanden am Tablet (DEVINFO, Flash-Lesen, Halt/Resume, Reset ± Halt, Messung) |
| M4 Flashen (HEX/ELF/BIN, MSC) | umgesetzt, im Simulator getestet; am Board prüfen |
| M5 UI, „Öffnen mit“, Log-Export | offen |
| M6 Serielles Terminal (CDC) | offen |
| M7 Recovery, BLE-OTA, weitere Chips | optional |

## Bauen und testen

- Lokal ohne Hardware: `flutter test` (simulierter DAP).
- Echte Mitschnitte in `test/fixtures/*.log` werden von
  `test/real_trace_test.dart` Byte für Byte abgespielt. Änderungen am
  Protokollablauf, die davon abweichen, brechen diesen Test bewusst.
- APK: GitHub Actions (`.github/workflows/android.yml`) baut bei jedem Push
  eine Debug-APK als Artefakt `tabflash-debug-apk`.
- Mit PC + adb: `flutter run` aufs Tablet, Logcat-Filter `tabflash`.
- Referenz am PC: `pyocd pack install EFR32MG24`, dann
  `pyocd commander -t efr32mg24b220f1536im48` und `-v` für DAP-Mitschnitte.
