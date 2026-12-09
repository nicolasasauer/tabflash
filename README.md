# TabFlash

Flasht den Seeed XIAO MG24 (Sense) per USB-C direkt vom Android-Tablet –
über die CMSIS-DAP-Bridge (SAMD11) auf dem Board, per SWD, ohne PC.

- Plan: [docs/PLAN.md](docs/PLAN.md)
- Projektregeln und Stand: [CLAUDE.md](CLAUDE.md)

## Stand

M0–M2: App erkennt das Board, liest `DAP_Info` und verbindet sich per SWD
(DPIDR, MEM-AP, CPUID). Flashen folgt ab M3/M4.

## APK holen

GitHub → Actions → letzter Lauf von „Android“ → Artefakt
`tabflash-debug-apk` herunterladen, entpacken, auf dem Tablet installieren.

## Entwicklung

```
flutter test          # Unit-Tests mit simuliertem DAP, ohne Hardware
flutter run           # mit Tablet per adb
```
