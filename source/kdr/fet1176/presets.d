/**
 * Curated factory presets for kdr-fet1176.
 *
 * Copyright: kdr 2026.
 * License: Boost License 1.0.
 */
module kdr.fet1176.presets;

import kdr.fet1176.params;

struct FetConfig {
  float inputDb = 8.0f;
  float outputDb = 2.5f;
  float attackPct = 52.0f;
  float releasePct = 64.0f;
  int ratioMask = RATIO_BIT_4; // 4-bit mask: bit0=4, bit1=8, bit2=12, bit3=20 (15 = all 4 pressed!)
  FetCircuitMode circuitMode = FetCircuitMode.black;
  float scHpfHz = 80.0f;
  float drivePct = 38.0f;
  float stereoLink = 100.0f;
  float mixPct = 100.0f;
  FetVuMode vuMode = FetVuMode.gr;
  FetOversample oversample = FetOversample.x2;
  bool autoMakeup = false;
  bool bypass = false;

  float upwardPct = 0.0f;
  bool multiband = false;
  float loXoverHz = 220.0f;
  float hiXoverHz = 2500.0f;
  float lowTrimDb = 0.0f;
  float highTrimDb = 0.0f;
  FetFaceMode faceMode = FetFaceMode.blackFace;
}

static immutable string[NUM_FET_PRESETS] fetPresetNames = [
  "Vocal Classic 4:1",
  "HOTT 3-Band FET",
  "Drum Room ALL-IN",
  "Punchy Bass 8:1",
  "Whiteface Air 4:1",
  "Blue Vintage Grit",
  "Parallel NY Crush",
  "Init Neutral",
  "Over The Top",
];

@nogc nothrow pure @safe
void loadFetPreset(int idx, ref FetConfig cfg) {
  cfg = FetConfig.init;
  switch (idx) {
    case 0: // Vocal Classic 4:1 (Blackface)
      cfg.inputDb = 8.0f; cfg.outputDb = 2.5f;
      cfg.attackPct = 52.0f; cfg.releasePct = 64.0f;
      cfg.ratioMask = RATIO_BIT_4; cfg.circuitMode = FetCircuitMode.black;
      cfg.scHpfHz = 80.0f; cfg.drivePct = 38.0f; cfg.mixPct = 100.0f;
      cfg.upwardPct = 12.0f; cfg.multiband = false; cfg.faceMode = FetFaceMode.blackFace;
      break;

    case 1: // HOTT 3-Band FET (3-Band LR4 + Upward + Fast FET)
      cfg.inputDb = 11.0f; cfg.outputDb = 1.0f;
      cfg.attackPct = 62.0f; cfg.releasePct = 76.0f;
      cfg.ratioMask = RATIO_BIT_8; cfg.circuitMode = FetCircuitMode.silver;
      cfg.scHpfHz = 35.0f; cfg.drivePct = 35.0f; cfg.mixPct = 78.0f;
      cfg.upwardPct = 64.0f; cfg.multiband = true;
      cfg.loXoverHz = 220.0f; cfg.hiXoverHz = 2800.0f;
      cfg.lowTrimDb = 1.5f; cfg.highTrimDb = 2.0f;
      cfg.faceMode = FetFaceMode.whiteFace;
      break;

    case 2: // Drum Room ALL-IN (BLUE circuit + all 4 buttons pressed simultaneously!)
      cfg.inputDb = 15.0f; cfg.outputDb = 2.0f;
      cfg.attackPct = 68.0f; cfg.releasePct = 82.0f;
      cfg.ratioMask = RATIO_BIT_ALL; cfg.circuitMode = FetCircuitMode.blue;
      cfg.scHpfHz = 65.0f; cfg.drivePct = 68.0f; cfg.mixPct = 72.0f;
      cfg.upwardPct = 32.0f; cfg.multiband = false; cfg.faceMode = FetFaceMode.blackFace;
      break;

    case 3: // Punchy Bass 8:1
      cfg.inputDb = 9.5f; cfg.outputDb = 2.0f;
      cfg.attackPct = 28.0f; cfg.releasePct = 48.0f;
      cfg.ratioMask = RATIO_BIT_8; cfg.circuitMode = FetCircuitMode.black;
      cfg.scHpfHz = 55.0f; cfg.drivePct = 46.0f; cfg.mixPct = 100.0f;
      cfg.upwardPct = 0.0f; cfg.multiband = false; cfg.faceMode = FetFaceMode.blackFace;
      break;

    case 4: // Whiteface Air 4:1 (Clean studio Whiteface + gentle 3-Band glue)
      cfg.inputDb = 6.5f; cfg.outputDb = 1.5f;
      cfg.attackPct = 22.0f; cfg.releasePct = 55.0f;
      cfg.ratioMask = RATIO_BIT_4; cfg.circuitMode = FetCircuitMode.silver;
      cfg.scHpfHz = 90.0f; cfg.drivePct = 22.0f; cfg.mixPct = 100.0f;
      cfg.upwardPct = 28.0f; cfg.multiband = true;
      cfg.loXoverHz = 180.0f; cfg.hiXoverHz = 3200.0f;
      cfg.highTrimDb = 1.2f;
      cfg.faceMode = FetFaceMode.whiteFace;
      break;

    case 5: // Blue Vintage Grit
      cfg.inputDb = 12.0f; cfg.outputDb = -0.5f;
      cfg.attackPct = 60.0f; cfg.releasePct = 58.0f;
      cfg.ratioMask = RATIO_BIT_8 | RATIO_BIT_12; cfg.circuitMode = FetCircuitMode.blue;
      cfg.scHpfHz = 45.0f; cfg.drivePct = 82.0f; cfg.mixPct = 100.0f;
      cfg.upwardPct = 0.0f; cfg.multiband = false; cfg.faceMode = FetFaceMode.blackFace;
      break;

    case 6: // Parallel NY Crush
      cfg.inputDb = 18.0f; cfg.outputDb = 1.5f;
      cfg.attackPct = 78.0f; cfg.releasePct = 86.0f;
      cfg.ratioMask = RATIO_BIT_ALL; cfg.circuitMode = FetCircuitMode.black;
      cfg.scHpfHz = 75.0f; cfg.drivePct = 55.0f; cfg.mixPct = 45.0f;
      cfg.upwardPct = 45.0f; cfg.multiband = true; cfg.faceMode = FetFaceMode.blackFace;
      break;

    case 7: // Init Neutral
      cfg.inputDb = 0.0f; cfg.outputDb = 0.0f;
      cfg.attackPct = 50.0f; cfg.releasePct = 50.0f;
      cfg.ratioMask = RATIO_BIT_4; cfg.circuitMode = FetCircuitMode.black;
      cfg.scHpfHz = 20.0f; cfg.drivePct = 0.0f; cfg.mixPct = 100.0f;
      cfg.upwardPct = 0.0f; cfg.multiband = false; cfg.faceMode = FetFaceMode.blackFace;
      break;

    case 8: // Over The Top (HOTT default-inspired 3-Band Upward/Downward FET)
      cfg.inputDb = 12.0f; cfg.outputDb = 2.0f;
      cfg.attackPct = 35.0f; cfg.releasePct = 42.0f;
      cfg.ratioMask = RATIO_BIT_20; cfg.circuitMode = FetCircuitMode.silver;
      cfg.scHpfHz = 20.0f; cfg.drivePct = 18.0f; cfg.mixPct = 100.0f;
      cfg.upwardPct = 85.0f; cfg.multiband = true;
      cfg.loXoverHz = 88.0f; cfg.hiXoverHz = 2500.0f;
      cfg.lowTrimDb = 4.5f; cfg.highTrimDb = 4.5f;
      cfg.faceMode = FetFaceMode.blackFace;
      break;

    default: break;
  }
}
