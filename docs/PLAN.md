# MG24 Flasher – Umsetzungsplan (Flutter)

Stand: 2026-12-09 · Quelle: Claude-Doc „MG24 Flasher – Umsetzungsplan (Flutter)“

## Ziel und Rahmen

Eine Android-App in Flutter flasht den Seeed XIAO MG24 Sense per USB-C direkt vom Galaxy Tab S10 FE, ohne PC. Sie spricht dafür über USB mit dem CMSIS-DAP-Chip auf dem Board.

- **Muss:** Board erkennen, .hex/.bin flashen, verifizieren, Reset, serielles Terminal
- **Später:** Mass-Erase/Recovery bei gesperrtem Chip, BLE-OTA, Firmware direkt aus einem Chat oder Repo laden
- **Nicht im Umfang:** Kompilieren auf dem Tablet, Debugging mit Breakpoints, andere Boards (die Architektur soll sie aber nicht verbauen)
- **Plattform:** nur Android, getestet auf dem Tab S10 FE

## Hardware-Fakten

Der MG24 wird nicht direkt per USB geflasht: Ein SAMD11 auf dem Board arbeitet als CMSIS-DAP-Adapter und schreibt per SWD in den MG24. Werte mit „prüfen“ muss Claude Code vor der Implementierung im Referenzhandbuch, im Silicon-Labs-Device-Pack oder im OpenOCD/pyOCD-Code bestätigen.

| Punkt | Wert | Status |
| --- | --- | --- |
| Ziel-MCU | EFR32MG24B220F1536IM48-B, Cortex-M33 @ 78 MHz | bestätigt ([CNX](https://www.cnx-software.com/2024/11/02/seeed-studio-xiao-mg24-and-xiao-mg24-sense-boards-target-battery-powered-matter-and-ble-applications/)) |
| Interner Flash | 1536 KB, 256 KB RAM; zusätzlich 4 MB SPI-Flash | bestätigt ([Seeed Wiki](https://wiki.seeedstudio.com/xiao_mg24_getting_started/)) |
| Debug-Bridge | SAMD11 mit CMSIS-DAP, plus serieller CDC-Port | bestätigt ([Zephyr-Doku](https://docs.zephyrproject.org/latest/boards/seeed/xiao_mg24/doc/index.html)) |
| USB-IDs | VID 0x2886, PID 0x0062, CMSIS-DAPv2 (Bulk), FW 2.0.0 | aus OpenOCD-Log im [Seeed-Forum](https://forum.seeedstudio.com/t/unable-to-upload-to-xiao-mg24/293258), am Gerät prüfen |
| Flash-Startadresse | 0x08000000 | prüfen |
| Flash-Seitengröße | 8 KB | prüfen |
| Flash-Controller | MSC (Series 2): Adresse, Lock-Key, Erase/Write-Befehle | prüfen |
| Referenz-Implementierungen | pyOCD mit Pack EFR32MG24, OpenOCD mit MG24-Support | als Vorlage nutzen |

Das Arduino-Core für den XIAO MG24 erzeugt .hex-Dateien. Damit gibt es eine einfache, bekannt funktionierende Test-Firmware (Blink).

## Architektur

Die App besteht aus vier Schichten. Jede Schicht kennt nur die darunter, damit die Flash-Logik in reinem Dart ohne Hardware testbar bleibt.

1. **USB-Transport (Kotlin, Platform Channel):** eigene schlanke Anbindung an Androids `UsbManager`. Sie fragt die Berechtigung ab, öffnet das Gerät, beansprucht die CMSIS-DAP- und die CDC-Schnittstelle getrennt und macht Bulk-Transfers. Eine eigene Anbindung statt eines Plugins, weil wir beide Schnittstellen desselben Composite-Geräts brauchen.
2. **CMSIS-DAP + SWD (Dart-Package `dap_core`):** DAP-Befehle (Info, Connect, SWJ-Sequenz, Transfer, TransferBlock), Debug-Port und MEM-AP, Speicher lesen und schreiben, Kern anhalten und resetten.
3. **Ziel-Treiber (Dart, `targets/efr32mg24.dart`):** Flash-Layout, Flash-Controller entsperren, Seiten löschen, schreiben, verifizieren. Hinter einem `FlashTarget`-Interface, damit später andere Chips dazukommen können.
4. **App/UI (Flutter):** Gerätestatus, Datei wählen oder per „Öffnen mit“ empfangen, Fortschritt, Log mit Export, serielles Terminal.

Dazu kommen Parser für Intel-HEX und rohe .bin-Dateien (mit Startadresse).

**Flash-Methode:** zuerst direkt über die Register des Flash-Controllers (kleiner, gut nachvollziehbar). Falls das hakt, Plan B: den offiziellen Flash-Algorithmus (.FLM) aus dem Silicon-Labs-Device-Pack am PC in einen Blob umwandeln, in die App einbetten und im RAM des MG24 ausführen, so wie pyOCD und DAPjs es machen.

```
lib/
  usb/            # Dart-Seite des Platform Channels
  dap_core/       # CMSIS-DAP, SWD, MEM-AP
  targets/        # efr32mg24.dart, flash_target.dart
  formats/        # intel_hex.dart, bin.dart
  ui/
android/.../UsbBridge.kt
test/             # Unit-Tests mit simuliertem DAP
```

## Meilensteine

M2 ist der entscheidende Test: Wenn die App die IDCODE des MG24 liest, ist der Weg technisch frei. Jeder Meilenstein endet mit einem Build, den du auf dem Tablet prüfst.

1. **M0 – Grundgerüst:** Flutter-Projekt nur für Android, USB-Host-Feature im Manifest, `device_filter.xml` für VID 0x2886 / PID 0x0062, CI-freier Debug-Build.
   - Abnahme: App startet beim Einstecken des XIAO automatisch bzw. bietet sich an.
2. **M1 – USB und DAP-Info:** Gerät öffnen, alle Schnittstellen und Endpunkte ins Log schreiben, CMSIS-DAP-Schnittstelle beanspruchen, `DAP_Info` abfragen.
   - Abnahme: App zeigt Hersteller, Produkt, Firmware-Version (erwartet 2.0.0) und Paketgröße.
3. **M2 – SWD-Verbindung:** `DAP_Connect` (SWD), JTAG-zu-SWD-Sequenz, DPIDR lesen, Debug-Domain einschalten, MEM-AP wählen, CPUID lesen.
   - Abnahme: DPIDR und CPUID (Cortex-M33) erscheinen; Werte stimmen mit pyOCD am PC überein.
4. **M3 – Speicherzugriff:** Lesen und Schreiben über MEM-AP mit Auto-Increment und `DAP_TransferBlock`, Kern anhalten, Reset per AIRCR, Geräteinfo des MG24 auslesen.
   - Abnahme: Hexdump der ersten 256 Byte Flash stimmt mit pyOCD überein; Kern lässt sich anhalten und neu starten.
5. **M4 – Flashen:** Intel-HEX- und BIN-Parser mit Tests, Flash-Controller entsperren, betroffene Seiten löschen, schreiben, per Read-back prüfen, Reset.
   - Abnahme: Blink-Firmware aus der Arduino IDE läuft nach dem Flashen vom Tablet; eine zweite Firmware überschreibt sie sauber.
6. **M5 – UI und Dateien:** „Öffnen mit“ für .hex/.bin, Dateiauswahl, Fortschrittsbalken, Fehlertexte im Klartext, Log-Export.
   - Abnahme: Firmware aus dem Download-Ordner in drei Taps geflasht.
7. **M6 – Serielles Terminal:** CDC-Schnittstelle des SAMD11 parallel nutzen, Baudrate wählbar, Ausgabe kopierbar.
   - Abnahme: `Serial.println` der Test-Firmware erscheint im Terminal, auch direkt nach dem Flashen.
8. **M7 – Optional:** Mass-Erase/Recovery bei gesperrtem Chip, BLE-OTA, weitere Ziel-Chips.

## Entwicklungsschleife mit Claude Code

Am schnellsten geht es, wenn Claude Code am PC läuft und das Tablet per WLAN-Debugging (adb) erreicht. Dann kann Claude Code selbst bauen, installieren und das Logcat lesen. Du steckst nur das Board an und drückst Knöpfe.

- **Einrichtung:** Android SDK und Flutter am PC; auf dem Tablet Entwickleroptionen → Wireless Debugging, einmal `adb pair`, dann `adb connect`.
- **Pro Schleife:** Claude Code baut mit `flutter run` oder installiert die APK, du testest am Board, Claude Code liest `adb logcat` und korrigiert.
- **Ohne Hardware testen:** `dap_core` und die Ziel-Treiber bekommen einen simulierten DAP (aufgezeichnete Antworten). Damit laufen Unit-Tests ohne Board und ohne Tablet.
- **Referenz am PC:** pyOCD mit `pyocd pack install EFR32MG24` als Vergleich für IDCODE, Speicherinhalt und Flash-Ablauf. Mit `-v`/Debug-Logs lassen sich die DAP-Befehle mitschneiden und nachbauen.
- **Projektregeln in `CLAUDE.md`:** Hardware-Fakten aus diesem Plan, Status der Meilensteine, „vor jeder Annahme über Register: Quelle nennen“, kein Code, der gegen nicht geprüfte Adressen schreibt.

Ohne PC geht es auch mit Claude Code im Web: Dann baust du die APK über GitHub Actions und testest selbst. Die Schleife ist aber deutlich langsamer.

## Risiken und offene Fragen

Das größte Risiko ist die Kombination aus Android-USB und der Firmware des SAMD11. Beides zeigt sich spätestens in M1/M2.

| Risiko | Folge | Gegenmaßnahme |
| --- | --- | --- |
| Android beansprucht die CDC-Schnittstelle selbst oder erlaubt kein paralleles Öffnen | Terminal und Flashen nicht gleichzeitig möglich | Schnittstellen nacheinander nutzen; Terminal nach dem Flashen neu öffnen |
| SAMD11-Firmware ist zickig (im Forum: `CMD_DISCONNECT failed`, USB-Transfer busy) | Abbrüche beim Flashen | Timeouts, Wiederholungen, kleine Blöcke; Abgleich mit pyOCD |
| Register des Flash-Controllers falsch angenommen | Flashen schlägt fehl, im schlimmsten Fall gesperrter Chip | Werte aus Primärquellen; Plan B mit .FLM-Algorithmus; Recovery per PC bleibt möglich |
| Chip ist debug-gesperrt (Secure Boot, Debug-Lock) | Kein SWD-Zugriff | Erkennen und klar melden; Mass-Erase erst in M7 |
| Stromversorgung über das Tablet schwankt | Verbindungsabbrüche | Kurzes, gutes Kabel; Fehler im Log sichtbar machen |

Offene Fragen:

- Hast du ein Android SDK und einen PC für den Claude-Code-Lauf, oder soll es rein über GitHub Actions gehen?
- Arduino oder Simplicity SDK für die eigene Firmware? Das bestimmt das Dateiformat (.hex vs. .s37/.gbl).

## Aufwand

Bis M6 sind es grob 1–1,5 Mio. Tokens, also etwa 50–75 % eines Pro-Wochenlimits. Die Werte sind grobe Schätzungen.

| Meilenstein | Tokens | Anteil Wochenlimit |
| --- | --- | --- |
| M0–M2 (bis IDCODE) | 150–300k | ca. 8–15 % |
| M3 | 150–250k | ca. 8–12 % |
| M4 | 300–500k | ca. 15–25 % |
| M5–M6 | 250–400k | ca. 12–20 % |
| M7 (optional) | 300k+ | ca. 15 %+ |
