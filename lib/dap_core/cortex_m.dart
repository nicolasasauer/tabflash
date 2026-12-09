import 'cmsis_dap.dart';
import 'swd.dart';

/// Debug-Register im System Control Space eines Cortex-M (ARMv8-M).
///
/// Quelle: ARM DDI0553 "ARMv8-M Architecture Reference Manual":
/// DHCSR 0xE000EDF0, DEMCR 0xE000EDFC (Kapitel "Debug", "Debug register
/// support in the SCS"), AIRCR 0xE000ED0C ("System Control Block").
abstract final class Scs {
  static const aircr = 0xE000ED0C;
  static const dhcsr = 0xE000EDF0;
  static const demcr = 0xE000EDFC;
}

abstract final class Dhcsr {
  /// Schlüssel für Schreibzugriffe (Bits 31..16).
  static const dbgKey = 0xA05F << 16;
  static const cDebugEn = 1 << 0;
  static const cHalt = 1 << 1;
  static const cMaskInts = 1 << 3;
  static const sRegRdy = 1 << 16;
  static const sHalt = 1 << 17;
  static const sSleep = 1 << 18;
  static const sLockup = 1 << 19;
  static const sRetireSt = 1 << 24;

  /// Wird beim Lesen gelöscht: Seit dem letzten Lesen gab es einen Reset.
  static const sResetSt = 1 << 25;
}

abstract final class Demcr {
  /// Vector Catch: nach Core-Reset vor dem ersten Befehl anhalten.
  static const vcCoreReset = 1 << 0;
}

abstract final class Aircr {
  static const vectKey = 0x05FA << 16;
  static const sysResetReq = 1 << 2;
}

/// Momentaufnahme von DHCSR.
class CoreStatus {
  CoreStatus(this.dhcsr);
  final int dhcsr;

  bool get debugEnabled => dhcsr & Dhcsr.cDebugEn != 0;
  bool get halted => dhcsr & Dhcsr.sHalt != 0;
  bool get sleeping => dhcsr & Dhcsr.sSleep != 0;
  bool get lockup => dhcsr & Dhcsr.sLockup != 0;
  bool get wasReset => dhcsr & Dhcsr.sResetSt != 0;

  String get label {
    if (lockup) return 'Lockup';
    if (halted) return 'angehalten';
    if (sleeping) return 'schläft';
    return 'läuft';
  }

  @override
  String toString() =>
      'DHCSR 0x${dhcsr.toRadixString(16).padLeft(8, '0')} ($label'
      '${debugEnabled ? ', Debug an' : ''}${wasReset ? ', Reset gesehen' : ''})';
}

class CortexMException implements Exception {
  CortexMException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Anhalten, Weiterlaufen und Reset eines Cortex-M-Kerns über einen MEM-AP.
class CortexM {
  CortexM(this.ap, {this.log});

  MemAp ap;
  final void Function(String)? log;

  DebugPort get dp => ap.dp;

  Future<CoreStatus> status() async => CoreStatus(await ap.read32(Scs.dhcsr));

  /// Hält den Kern an und wartet, bis S_HALT gesetzt ist.
  Future<CoreStatus> halt({int maxPolls = 50}) async {
    await ap.write32(Scs.dhcsr, Dhcsr.dbgKey | Dhcsr.cDebugEn | Dhcsr.cHalt);
    for (var i = 0; i < maxPolls; i++) {
      final s = await status();
      if (s.halted) {
        log?.call('Kern angehalten: $s');
        return s;
      }
    }
    throw CortexMException('Kern hält nicht an');
  }

  /// Lässt den Kern weiterlaufen; Debug bleibt eingeschaltet.
  Future<CoreStatus> resume() async {
    await ap.write32(Scs.dhcsr, Dhcsr.dbgKey | Dhcsr.cDebugEn);
    final s = await status();
    log?.call('Kern läuft weiter: $s');
    return s;
  }

  /// System-Reset per AIRCR.SYSRESETREQ.
  ///
  /// Mit [halt] wird per DEMCR.VC_CORERESET vor dem ersten Befehl
  /// angehalten (wie pyOCD `reset_and_halt`), sonst läuft die Firmware an.
  Future<CoreStatus> reset({bool halt = false, int maxPolls = 50}) async {
    // Vector Catch setzen oder löschen, Debug für den Halt aktiv lassen.
    final demcr = await ap.read32(Scs.demcr);
    await ap.write32(
      Scs.demcr,
      halt ? demcr | Demcr.vcCoreReset : demcr & ~Demcr.vcCoreReset,
    );
    // C_DEBUGEN muss für Vector Catch gesetzt sein; C_HALT=0 lässt einen
    // angehaltenen Kern los, damit der Reset sauber durchläuft.
    await ap.write32(Scs.dhcsr, Dhcsr.dbgKey | Dhcsr.cDebugEn);
    // S_RESET_ST vorab lesen und damit löschen.
    await status();

    log?.call(halt ? 'Reset mit Halt' : 'Reset');
    try {
      await ap.write32(Scs.aircr, Aircr.vectKey | Aircr.sysResetReq);
    } on DapTransferException catch (e) {
      // Der Reset kann die laufende Übertragung abbrechen: erwartet.
      log?.call('Schreibzugriff auf AIRCR quittiert mit: $e');
    }

    CoreStatus? s;
    var sawReset = false;
    for (var i = 0; i < maxPolls; i++) {
      try {
        s = await status();
      } on DapTransferException catch (e) {
        log?.call('Nach Reset: $e');
        await _recover();
        continue;
      }
      sawReset |= s.wasReset;
      if (sawReset && (!halt || s.halted)) break;
    }
    if (s == null || !sawReset) {
      throw CortexMException('Reset nicht bestätigt (S_RESET_ST blieb 0)');
    }
    if (halt && !s.halted) {
      throw CortexMException('Kern nach Reset nicht angehalten: $s');
    }
    if (halt) {
      // Vector Catch wieder abschalten, sonst hält jeder weitere Reset an.
      final d = await ap.read32(Scs.demcr);
      await ap.write32(Scs.demcr, d & ~Demcr.vcCoreReset);
    }
    log?.call('Nach Reset: $s');
    return s;
  }

  /// Nach einem Reset: Sticky-Fehler löschen; antwortet das Ziel gar nicht,
  /// die SWD-Verbindung neu aufbauen und den MEM-AP neu einrichten.
  Future<void> _recover() async {
    try {
      await dp.clearErrors();
      await dp.powerUp();
    } on Exception {
      await dp.reconnect();
    }
    await ap.init();
  }
}
