import '../dap_core/swd.dart';
import '../formats/firmware_image.dart';
import 'efr32mg24_msc.dart';
import 'flash_target.dart';

/// Silicon Labs EFR32MG24 (Series 2), wie auf dem XIAO MG24.
///
/// Quellen (Silicon Labs gecko_sdk, Tag gsdk_4.4):
/// - platform/Device/SiliconLabs/EFR32MG24/Include/efr32mg24b220f1536im48.h:
///   FLASH_BASE 0x08000000, FLASH_SIZE 0x00180000, FLASH_PAGE_SIZE 0x2000,
///   SRAM_BASE 0x20000000, DEVINFO_BASE 0x0FE08000
/// - .../Include/efr32mg24_devinfo.h: Reihenfolge und Bitfelder von
///   DEVINFO (INFO, PART, MEMINFO, MSIZE, …, EUI48L/H, EUI64L/H)
/// - platform/emlib/src/em_system.c: Seitengröße = 1 << (FLASHPAGESIZE + 10),
///   DEVICENUM = (Buchstabe − 'A') · 1000 + Zahl
class Efr32Mg24 implements FlashTarget {
  const Efr32Mg24();

  static const devinfoBase = 0x0FE08000;

  /// Wortoffsets in DEVINFO (efr32mg24_devinfo.h, DEVINFO_TypeDef).
  static const _info = 0x00 ~/ 4;
  static const _part = 0x04 ~/ 4;
  static const _meminfo = 0x08 ~/ 4;
  static const _msize = 0x0C ~/ 4;
  static const _pkginfo = 0x10 ~/ 4;
  static const _eui64l = 0x48 ~/ 4;
  static const _eui64h = 0x4C ~/ 4;
  static const _wordsToRead = 0x50 ~/ 4;

  static const _families = {0: 'FG', 1: 'MG', 2: 'BG'};

  @override
  String get name => 'EFR32MG24';

  @override
  int get flashBase => 0x08000000;

  @override
  int get flashSize => 0x00180000;

  @override
  int get pageSize => 0x2000;

  @override
  Future<Map<String, String>> readDeviceInfo(MemAp ap) async {
    final w = await ap.readBlock(devinfoBase, _wordsToRead);
    return decodeDeviceInfo(w);
  }

  @override
  Future<FlashResult> program(
    MemAp ap,
    FirmwareImage image, {
    bool verify = true,
    void Function(FlashProgress progress)? onProgress,
    void Function(String line)? log,
  }) => Efr32Mg24Flash(
    ap,
    flashBase: flashBase,
    flashSize: flashSize,
    pageSize: pageSize,
    log: log,
  ).program(image, verify: verify, onProgress: onProgress);

  /// Dekodiert die ersten 0x50 Byte von DEVINFO.
  static Map<String, String> decodeDeviceInfo(List<int> w) {
    final part = w[_part];
    final deviceNum = part & 0xFFFF;
    final familyNum = (part >> 16) & 0x3F;
    final family = _families[(part >> 24) & 0x3F] ?? '??';
    final letter = String.fromCharCode(0x41 + deviceNum ~/ 1000);
    final number = (deviceNum % 1000).toString().padLeft(3, '0');
    final flashKb = w[_msize] & 0xFFFF;
    final sramKb = (w[_msize] >> 16) & 0x7FF;
    final pageSize = 1 << (((w[_meminfo] & 0xFF) + 10) & 0x1F);
    final prodRev = (w[_info] >> 16) & 0xFF;
    final eui64 =
        (w[_eui64h].toRadixString(16).padLeft(8, '0') +
                w[_eui64l].toRadixString(16).padLeft(8, '0'))
            .toUpperCase();
    return {
      'Chip': 'EFR32$family$familyNum$letter${number}F$flashKb',
      'Produktrevision': '$prodRev',
      'Flash': '$flashKb KB',
      'RAM': '$sramKb KB',
      'Flash-Seite': '${pageSize ~/ 1024} KB',
      'PKGINFO': '0x${w[_pkginfo].toRadixString(16).padLeft(8, '0')}',
      'EUI-64': eui64,
    };
  }
}
