/**
 * kdr-maximizer factory presets.
 *
 * 8 musical mastering & sound-design presets covering transparent limiting,
 * loud EDM brickwalling, warm analog glue, sub-tightening, and OTT-style crush.
 *
 * 100% @nogc nothrow.
 *
 * Copyright: kdr 2026.
 * License: Boost License 1.0.
 */
module kdr.maximizer.presets;

import kdr.maximizer.params;

struct BandConfig {
  float preGainDb  = 0.0f;
  float threshDb   = -12.0f;
  float ceilDb     = 0.0f;
  float ratio      = 3.0f;
  float kneeDb     = 4.0f;
  float upwardPct  = 0.0f;
  float attackMs   = 8.0f;
  float releaseMs  = 120.0f;
  float sustainMs  = 2.0f;
  float satPct     = 0.0f;
  float stereoSep  = 0.0f;
  float postGainDb = 0.0f;
  BandMode mode    = BandMode.comp;
}

struct MasterConfig {
  float preGainDb   = 3.0f;
  float threshDb    = -6.0f;
  float ceilDb      = -0.3f;
  float lookaheadMs = 2.5f;
  float attackMs    = 0.3f;
  float releaseMs   = 80.0f;
  float sustainMs   = 1.5f;
  float satPct      = 10.0f;
  float stereoSep   = 0.0f;
  float postGainDb  = 0.0f;
  LimiterChar charMode = LimiterChar.clean;
}

struct MaximizerConfig {
  float lowXoverHz  = 160.0f;
  float highXoverHz = 3200.0f;
  float mixPct      = 100.0f;
  bool  bypass      = false;
  int   soloBand    = -1;

  bool       monoCheck   = false;
  bool       deltaListen = false;
  HpfMode    hpfMode     = HpfMode.off;
  DitherMode ditherMode  = DitherMode.off;

  OversampleMode oversample   = OversampleMode.x1;
  float          masterTiltDb = 0.0f;
  bool           gainMatch    = false;

  ExciterMode exciterMode = ExciterMode.tape;
  bool        msMode      = false;
  bool        linearPhase = false;

  BandConfig[3] bands;
  MasterConfig  master;
}

static immutable string[NUM_MAX_PRESETS] maximizerPresetNames = [
  "Transparent Master",
  "Loud & Punchy",
  "Club Brickwall",
  "Warm Analog Glue",
  "Tight Sub & Air",
  "Multiband Crush",
  "Broadcast Safe",
  "Init / Flat",
];

@nogc nothrow pure @safe
void loadMaximizerPreset(int idx, out MaximizerConfig cfg) {
  cfg = MaximizerConfig.init;
  // Base defaults
  cfg.lowXoverHz  = 160.0f;
  cfg.highXoverHz = 3200.0f;
  cfg.mixPct      = 100.0f;
  cfg.bypass      = false;
  cfg.soloBand    = -1;

  cfg.bands[BAND_LOW]  = BandConfig(0.0f, -14.0f, 0.0f, 3.0f, 4.0f, 0.0f, 12.0f, 160.0f, 4.0f,  0.0f, -25.0f, 0.0f, BandMode.comp);
  cfg.bands[BAND_MID]  = BandConfig(0.0f, -12.0f, 0.0f, 2.8f, 4.0f, 0.0f,  6.0f, 120.0f, 2.0f,  0.0f,   0.0f, 0.0f, BandMode.comp);
  cfg.bands[BAND_HIGH] = BandConfig(0.0f, -14.0f, 0.0f, 3.2f, 4.0f, 0.0f,  3.0f,  90.0f, 1.0f,  0.0f,  15.0f, 0.0f, BandMode.comp);
  cfg.master           = MasterConfig(3.0f, -6.0f, -0.3f, 2.5f, 0.3f, 80.0f, 1.5f, 10.0f, 0.0f, 0.0f, LimiterChar.clean);

  switch (idx) {
    case 0: // Transparent Master
      break;

    case 1: // Loud & Punchy
      cfg.lowXoverHz  = 140.0f;
      cfg.highXoverHz = 3400.0f;
      cfg.bands[BAND_LOW]  = BandConfig(2.0f, -14.0f, -1.0f, 4.5f, 3.0f, 12.0f, 10.0f, 130.0f, 4.0f, 18.0f, -55.0f, 0.5f, BandMode.comp);
      cfg.bands[BAND_MID]  = BandConfig(2.5f, -12.0f, -1.0f, 4.0f, 3.0f, 15.0f,  5.0f, 100.0f, 2.0f, 14.0f,  10.0f, 0.5f, BandMode.comp);
      cfg.bands[BAND_HIGH] = BandConfig(2.0f, -14.0f, -1.0f, 4.5f, 3.0f, 10.0f,  2.5f,  75.0f, 1.0f, 12.0f,  25.0f, 0.5f, BandMode.comp);
      cfg.master           = MasterConfig(6.0f, -8.0f, -0.2f, 2.0f, 0.2f, 55.0f, 1.0f, 22.0f, 5.0f, 0.0f, LimiterChar.punch);
      break;

    case 2: // Club Brickwall
      cfg.lowXoverHz  = 120.0f;
      cfg.highXoverHz = 3800.0f;
      cfg.bands[BAND_LOW]  = BandConfig(4.0f, -12.0f, -1.5f, 8.0f, 2.0f, 20.0f,  8.0f, 100.0f, 5.0f, 25.0f, -85.0f, 1.0f, BandMode.comp);
      cfg.bands[BAND_MID]  = BandConfig(3.5f, -11.0f, -1.0f, 6.0f, 2.0f, 20.0f,  4.0f,  80.0f, 2.0f, 20.0f,  15.0f, 0.5f, BandMode.comp);
      cfg.bands[BAND_HIGH] = BandConfig(3.0f, -13.0f, -1.0f, 7.0f, 2.0f, 15.0f,  1.5f,  60.0f, 1.0f, 18.0f,  35.0f, 0.5f, BandMode.comp);
      cfg.master           = MasterConfig(9.0f, -10.0f, -0.1f, 1.5f, 0.1f, 40.0f, 0.5f, 35.0f, 8.0f, 0.0f, LimiterChar.punch);
      break;

    case 3: // Warm Analog Glue
      cfg.lowXoverHz  = 180.0f;
      cfg.highXoverHz = 2800.0f;
      cfg.bands[BAND_LOW]  = BandConfig(1.5f, -16.0f, 0.0f, 2.5f, 6.0f,  0.0f, 18.0f, 220.0f, 5.0f, 30.0f, -30.0f, 0.5f, BandMode.comp);
      cfg.bands[BAND_MID]  = BandConfig(1.0f, -15.0f, 0.0f, 2.2f, 6.0f,  0.0f, 12.0f, 180.0f, 3.0f, 28.0f,   0.0f, 0.0f, BandMode.comp);
      cfg.bands[BAND_HIGH] = BandConfig(0.5f, -16.0f, 0.0f, 2.5f, 6.0f,  0.0f,  6.0f, 140.0f, 2.0f, 24.0f,  12.0f, 0.0f, BandMode.comp);
      cfg.master           = MasterConfig(4.0f, -7.0f, -0.3f, 3.5f, 0.5f, 130.0f, 2.5f, 45.0f, 0.0f, 0.0f, LimiterChar.tube);
      break;

    case 4: // Tight Sub & Air
      cfg.lowXoverHz  = 135.0f;
      cfg.highXoverHz = 4500.0f;
      cfg.bands[BAND_LOW]  = BandConfig(1.5f, -14.0f, -1.5f, 5.0f, 3.0f,  8.0f, 12.0f, 140.0f, 6.0f, 15.0f, -100.0f, 0.0f, BandMode.comp);
      cfg.bands[BAND_MID]  = BandConfig(0.0f, -12.0f,  0.0f, 2.0f, 5.0f,  0.0f,  8.0f, 120.0f, 2.0f,  0.0f,   0.0f, 0.0f, BandMode.comp);
      cfg.bands[BAND_HIGH] = BandConfig(2.5f, -18.0f,  0.0f, 3.0f, 5.0f, 25.0f,  3.0f,  90.0f, 1.0f, 15.0f,  40.0f, 1.0f, BandMode.comp);
      cfg.master           = MasterConfig(3.5f, -6.0f, -0.3f, 2.5f, 0.3f, 80.0f, 1.5f, 12.0f, 0.0f, 0.0f, LimiterChar.clean);
      break;

    case 5: // Multiband Crush (OTT-inspired)
      cfg.lowXoverHz  = 100.0f;
      cfg.highXoverHz = 2500.0f;
      cfg.bands[BAND_LOW]  = BandConfig(4.0f, -20.0f, -2.0f, 12.0f, 2.0f, 70.0f,  6.0f, 140.0f, 3.0f, 20.0f, -40.0f, 1.5f, BandMode.comp);
      cfg.bands[BAND_MID]  = BandConfig(4.0f, -18.0f, -2.0f, 10.0f, 2.0f, 75.0f,  4.0f, 110.0f, 2.0f, 18.0f,  15.0f, 1.5f, BandMode.comp);
      cfg.bands[BAND_HIGH] = BandConfig(5.0f, -20.0f, -2.0f, 12.0f, 2.0f, 80.0f,  2.0f,  85.0f, 1.0f, 18.0f,  30.0f, 2.0f, BandMode.comp);
      cfg.master           = MasterConfig(5.0f, -8.0f, -0.2f, 2.0f, 0.2f, 65.0f, 1.0f, 25.0f, 5.0f, 0.0f, LimiterChar.punch);
      break;

    case 6: // Broadcast Safe (-1.0 dB ceiling)
      cfg.lowXoverHz  = 160.0f;
      cfg.highXoverHz = 3000.0f;
      cfg.bands[BAND_LOW]  = BandConfig(0.0f, -16.0f, -1.0f, 3.0f, 5.0f, 10.0f, 15.0f, 180.0f, 4.0f,  0.0f, -30.0f, 0.0f, BandMode.comp);
      cfg.bands[BAND_MID]  = BandConfig(0.5f, -15.0f, -1.0f, 3.0f, 5.0f, 12.0f,  8.0f, 150.0f, 2.0f,  0.0f,   0.0f, 0.0f, BandMode.comp);
      cfg.bands[BAND_HIGH] = BandConfig(0.0f, -16.0f, -1.0f, 3.5f, 5.0f,  8.0f,  4.0f, 120.0f, 1.0f,  0.0f,   0.0f, 0.0f, BandMode.comp);
      cfg.master           = MasterConfig(2.5f, -6.0f, -1.0f, 4.0f, 0.2f, 110.0f, 2.0f, 5.0f, 0.0f, 0.0f, LimiterChar.clean);
      break;

    case 7: // Init / Flat
      cfg.bands[BAND_LOW]  = BandConfig(0.0f, 0.0f, 0.0f, 1.0f, 0.0f, 0.0f, 10.0f, 120.0f, 0.0f, 0.0f, 0.0f, 0.0f, BandMode.off);
      cfg.bands[BAND_MID]  = BandConfig(0.0f, 0.0f, 0.0f, 1.0f, 0.0f, 0.0f,  5.0f, 100.0f, 0.0f, 0.0f, 0.0f, 0.0f, BandMode.off);
      cfg.bands[BAND_HIGH] = BandConfig(0.0f, 0.0f, 0.0f, 1.0f, 0.0f, 0.0f,  2.0f,  80.0f, 0.0f, 0.0f, 0.0f, 0.0f, BandMode.off);
      cfg.master           = MasterConfig(0.0f, 0.0f, -0.3f, 2.0f, 0.2f, 80.0f, 0.0f, 0.0f, 0.0f, 0.0f, LimiterChar.clean);
      break;

    default:
      break;
  }
}
