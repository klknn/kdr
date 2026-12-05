/**
 * Curated factory presets for kdr-stereo combining Waves S1 stereo imaging,
 * Waves PS22 mono-compatible pseudo-stereo, dedicated Haas widener, and Bass Mono focus.
 *
 * Copyright: kdr 2026.
 * License: Boost License 1.0.
 */
module kdr.stereo.presets;

import kdr.stereo.params;

struct StereoConfig {
  bool imagerEnabled = true;
  float widthPct = 125.0f;
  float asymDeg = 0.0f;
  float rotDeg = 0.0f;
  float shufflerAmt = 25.0f;
  float shufflerHz = 380.0f;
  bool swapLR = false;
  bool invL = false;
  bool invR = false;

  bool spreadEnabled = true;
  float spreadAmt = 48.0f;
  float spreadLowHz = 220.0f;
  float spreadHighHz = 8500.0f;
  int spreadBands = 10;
  float spreadTilt = 0.0f;

  bool haasEnabled = false;
  float haasMs = 12.0f;
  float haasMix = 75.0f;
  float haasLowCutHz = 140.0f;
  float haasHighCutHz = 9000.0f;
  float haasModPct = 18.0f;

  bool focusEnabled = true;
  float monoFreqHz = 110.0f;
  float monoAmount = 100.0f;
  float balancePct = 0.0f;
  float midGainDb = 0.0f;
  float sideGainDb = 0.0f;

  StereoMonitor monitorMode = StereoMonitor.stereo;
  float mixPct = 100.0f;
  float outGainDb = 0.0f;
  bool bypass = false;
}

static immutable string[NUM_STEREO_PRESETS] stereoPresetNames = [
  "S1 + PS22 Wide",
  "PS22 Mono-to-Stereo",
  "Haas Guitar Double",
  "S1 Master Polish",
  "Vocal Air Spread",
  "Tight Club Bass",
  "Blumlein Shuffler",
  "Init Neutral",
];

@nogc nothrow pure @safe
void loadStereoPreset(int idx, ref StereoConfig cfg) {
  cfg = StereoConfig.init;
  switch (idx) {
    case 0: // S1 + PS22 Wide (showcase)
      cfg.imagerEnabled = true; cfg.widthPct = 132.0f; cfg.shufflerAmt = 28.0f; cfg.shufflerHz = 360.0f;
      cfg.spreadEnabled = true; cfg.spreadAmt = 52.0f; cfg.spreadLowHz = 240.0f; cfg.spreadHighHz = 9200.0f; cfg.spreadBands = 10;
      cfg.haasEnabled = false; cfg.haasMs = 11.0f; cfg.haasMix = 65.0f;
      cfg.focusEnabled = true; cfg.monoFreqHz = 110.0f; cfg.monoAmount = 100.0f;
      break;

    case 1: // PS22 Mono-to-Stereo (100% mono-compatible pseudo-stereo!)
      cfg.imagerEnabled = true; cfg.widthPct = 115.0f; cfg.shufflerAmt = 0.0f;
      cfg.spreadEnabled = true; cfg.spreadAmt = 84.0f; cfg.spreadLowHz = 160.0f; cfg.spreadHighHz = 11000.0f; cfg.spreadBands = 12;
      cfg.haasEnabled = false;
      cfg.focusEnabled = true; cfg.monoFreqHz = 120.0f; cfg.monoAmount = 100.0f;
      break;

    case 2: // Haas Guitar Double (classic precedence micro-delay with warm high-cut & mono-safe bass)
      cfg.imagerEnabled = true; cfg.widthPct = 118.0f; cfg.shufflerAmt = 0.0f;
      cfg.spreadEnabled = true; cfg.spreadAmt = 28.0f; cfg.spreadLowHz = 260.0f; cfg.spreadHighHz = 6500.0f; cfg.spreadBands = 8;
      cfg.haasEnabled = true; cfg.haasMs = 14.5f; cfg.haasMix = 88.0f; cfg.haasLowCutHz = 180.0f; cfg.haasHighCutHz = 6800.0f; cfg.haasModPct = 26.0f;
      cfg.focusEnabled = true; cfg.monoFreqHz = 120.0f; cfg.monoAmount = 90.0f;
      break;

    case 3: // S1 Master Polish
      cfg.imagerEnabled = true; cfg.widthPct = 116.0f; cfg.shufflerAmt = 18.0f; cfg.shufflerHz = 450.0f;
      cfg.spreadEnabled = false; cfg.spreadAmt = 0.0f;
      cfg.haasEnabled = false;
      cfg.focusEnabled = true; cfg.monoFreqHz = 85.0f; cfg.monoAmount = 100.0f;
      break;

    case 4: // Vocal Air Spread (keeps core vocal centered, spreads highs smoothly + gentle Haas sheen)
      cfg.imagerEnabled = true; cfg.widthPct = 108.0f; cfg.shufflerAmt = 0.0f;
      cfg.spreadEnabled = true; cfg.spreadAmt = 62.0f; cfg.spreadLowHz = 650.0f; cfg.spreadHighHz = 14000.0f; cfg.spreadBands = 10;
      cfg.haasEnabled = true; cfg.haasMs = 8.5f; cfg.haasMix = 42.0f; cfg.haasLowCutHz = 360.0f; cfg.haasHighCutHz = 12500.0f; cfg.haasModPct = 32.0f;
      cfg.focusEnabled = true; cfg.monoFreqHz = 240.0f; cfg.monoAmount = 90.0f;
      break;

    case 5: // Tight Club Bass
      cfg.imagerEnabled = true; cfg.widthPct = 124.0f; cfg.shufflerAmt = 12.0f; cfg.shufflerHz = 520.0f;
      cfg.spreadEnabled = true; cfg.spreadAmt = 36.0f; cfg.spreadLowHz = 320.0f; cfg.spreadHighHz = 7000.0f; cfg.spreadBands = 8;
      cfg.haasEnabled = false;
      cfg.focusEnabled = true; cfg.monoFreqHz = 155.0f; cfg.monoAmount = 100.0f;
      break;

    case 6: // Blumlein Shuffler
      cfg.imagerEnabled = true; cfg.widthPct = 108.0f; cfg.shufflerAmt = 78.0f; cfg.shufflerHz = 340.0f;
      cfg.spreadEnabled = false; cfg.spreadAmt = 0.0f;
      cfg.haasEnabled = false;
      cfg.focusEnabled = true; cfg.monoFreqHz = 70.0f; cfg.monoAmount = 90.0f;
      break;

    case 7: // Init Neutral
      cfg.imagerEnabled = true; cfg.widthPct = 100.0f; cfg.shufflerAmt = 0.0f;
      cfg.spreadEnabled = false; cfg.spreadAmt = 0.0f;
      cfg.haasEnabled = false; cfg.haasMs = 0.0f; cfg.haasMix = 0.0f;
      cfg.focusEnabled = false; cfg.monoFreqHz = 100.0f; cfg.monoAmount = 0.0f;
      break;

    default: break;
  }
}
