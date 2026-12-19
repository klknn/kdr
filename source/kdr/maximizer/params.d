/**
 * kdr-maximizer parameter definitions & enums.
 *
 * 3-Band + Master Lookahead Multiband Limiter & Mastering Maximizer:
 * - Phase-coherent 3-band Linkwitz-Riley 4th-order crossover (with APF phase alignment)
 * - Per-band (Low / Mid / High) pre-gain, threshold, ceiling, ratio, knee, upward comp,
 *   attack, release, sustain/hold, soft-clip saturation, stereo separation, post-gain, mode/solo
 * - Master lookahead brickwall limiter with CLEAN / PUNCH / TUBE character modes
 * - Dry/Wet mix, Bypass, UI band selection & display mode
 *
 * 100% @nogc nothrow.
 *
 * Copyright: kdr 2026.
 * License: Boost License 1.0.
 */
module kdr.maximizer.params;

import dplug.core.nogc : mallocNew;
import dplug.core.vec : makeVec, Vec;
import dplug.client.params : BoolParameter, EnumParameter, IntegerParameter,
  LinearFloatParameter, LogFloatParameter, Parameter;

enum int NUM_MAX_PRESETS = 8;

/// Band indices used across DSP and GUI.
enum int BAND_LOW    = 0;
enum int BAND_MID    = 1;
enum int BAND_HIGH   = 2;
enum int BAND_MASTER = 3;
enum int NUM_BANDS   = 4;

/// Per-band processing mode.
enum BandMode : int {
  comp = 0, // Active dynamics
  off  = 1, // Bypass band dynamics (audio passes through)
  mute = 2, // Mute band
}

static immutable string[] bandModeNames = [
  "COMP",
  "OFF",
  "MUTE",
];

/// Master limiter character / release behavior.
enum LimiterChar : int {
  clean = 0, // Transparent lookahead brickwall
  punch = 1, // Program-dependent fast transient recovery
  tube  = 2, // Warm harmonic soft-clipping before final brickwall
}

static immutable string[] limiterCharNames = [
  "CLEAN",
  "PUNCH",
  "TUBE",
];

/// Center display mode.
enum MaxViewMode : int {
  monitor = 0, // Scrolling waveform + gain reduction history
  spec3d  = 1, // 3D isometric waterfall spectrogram terrain
  bands   = 2, // Real-time spectrum + draggable crossover bands
  field   = 3, // Semicircular polar Sound Field / Lissajous vectorscope
}

static immutable string[] maxViewModeNames = [
  "MON",
  "3D",
  "BANDS",
  "FIELD",
];

/// Mastering input HPF / DC-blocker mode.
enum HpfMode : int {
  off  = 0,
  hz20 = 1,
  hz30 = 2,
}

static immutable string[] hpfModeNames = [
  "HPF OFF",
  "HPF 20",
  "HPF 30",
];

/// Final-stage TPDF dithering + 1st-order noise shaping.
enum DitherMode : int {
  off   = 0,
  bit24 = 1,
  bit16 = 2,
}

static immutable string[] ditherModeNames = [
  "DITH OFF",
  "24-BIT",
  "16-BIT",
];

/// Master stage oversampling factor for True-Peak limiting & anti-aliased saturation.
enum OversampleMode : int {
  x1 = 0,
  x2 = 1,
  x4 = 2,
}

static immutable string[] oversampleModeNames = [
  "1x",
  "2x",
  "4x",
];

/// Multiband harmonic exciter / saturation character.
enum ExciterMode : int {
  tape  = 0, // Symmetric odd-harmonic magnetic tape warmth
  tube  = 1, // Asymmetric triode even+odd harmonic glow
  warm  = 2, // Soft 2nd-harmonic analog console warmth
  retro = 3, // Crisp diode/transistor harmonic crunch
}

static immutable string[] exciterModeNames = [
  "TAPE",
  "TUBE",
  "WARM",
  "RETRO",
];

/// Flat parameter indices (58 total).
/// Per-band layout (13 params per band for Low=0, Mid=1, High=2):
///   base + 0:  preGainDb   (-12..+18 dB)
///   base + 1:  threshDb    (-36..0 dB)
///   base + 2:  ceilDb      (-12..0 dB)
///   base + 3:  ratio       (1..20, >=19.5 = inf:1)
///   base + 4:  kneeDb      (0..12 dB)
///   base + 5:  upwardPct   (0..100 %)
///   base + 6:  attackMs    (0.1..100 ms)
///   base + 7:  releaseMs   (10..1000 ms)
///   base + 8:  sustainMs   (0..20 ms)
///   base + 9:  satPct      (0..100 %)
///   base + 10: stereoSep   (-100..+100 %)
///   base + 11: postGainDb  (-12..+12 dB)
///   base + 12: mode        (COMP / OFF / MUTE)
enum int PARAMS_PER_BAND = 13;

enum MaxParam : int {
  // Global crossover & routing (0..4)
  lowXoverHz   = 0,  // 40..500 Hz
  highXoverHz  = 1,  // 1200..12000 Hz
  mixPct       = 2,  // 0..100 %
  bypass       = 3,  // bool
  soloBand     = 4,  // -1 = none, 0 = Low, 1 = Mid, 2 = High

  // Low Band (5..17)
  lowPreGain   = 5,
  lowThresh    = 6,
  lowCeil      = 7,
  lowRatio     = 8,
  lowKnee      = 9,
  lowUpward    = 10,
  lowAttack    = 11,
  lowRelease   = 12,
  lowSustain   = 13,
  lowSat       = 14,
  lowStereoSep = 15,
  lowPostGain  = 16,
  lowMode      = 17,

  // Mid Band (18..30)
  midPreGain   = 18,
  midThresh    = 19,
  midCeil      = 20,
  midRatio     = 21,
  midKnee      = 22,
  midUpward    = 23,
  midAttack    = 24,
  midRelease   = 25,
  midSustain   = 26,
  midSat       = 27,
  midStereoSep = 28,
  midPostGain  = 29,
  midMode      = 30,

  // High Band (31..43)
  highPreGain   = 31,
  highThresh    = 32,
  highCeil      = 33,
  highRatio     = 34,
  highKnee      = 35,
  highUpward    = 36,
  highAttack    = 37,
  highRelease   = 38,
  highSustain   = 39,
  highSat       = 40,
  highStereoSep = 41,
  highPostGain  = 42,
  highMode      = 43,

  // Master Limiter Stage (44..54)
  masterPreGain   = 44, // -6..+24 dB
  masterThresh    = 45, // -24..0 dB
  masterCeil      = 46, // -12..-0.1 dB
  masterLookahead = 47, // 0..10 ms
  masterAttack    = 48, // 0.05..20 ms
  masterRelease   = 49, // 10..1000 ms
  masterSustain   = 50, // 0..20 ms
  masterSat       = 51, // 0..100 %
  masterStereoSep = 52, // -100..+100 %
  masterPostGain  = 53, // -12..+12 dB
  masterChar      = 54, // CLEAN / PUNCH / TUBE

  // UI & Preset state (55..57)
  activeBand  = 55, // 0=LOW, 1=MID, 2=HIGH, 3=MASTER
  viewMode    = 56, // 0=MON, 1=3D, 2=BANDS, 3=FIELD
  presetIndex = 57, // 0..NUM_MAX_PRESETS-1

  // Phase 1 Mastering Utilities (58..61)
  monoCheck   = 58, // bool: sum final output to mono
  deltaListen = 59, // bool: monitor wet - alignedDry difference
  hpfMode     = 60, // OFF / 20Hz / 30Hz
  ditherMode  = 61, // OFF / 24-bit / 16-bit

  // Phase 2B Mastering Oversampling & Tilt EQ (62..64)
  oversample   = 62, // 1x / 2x / 4x
  masterTiltDb = 63, // -6..+6 dB mastering tilt EQ
  gainMatch    = 64, // bool: auto-compensate master drive for equal-loudness A/B

  // Phase 3 Multiband Exciter, M/S Dynamics & Linear-Phase Crossover (65..67)
  exciterMode  = 65, // TAPE / TUBE / WARM / RETRO
  msMode       = 66, // bool: independent Mid/Side band dynamics
  linearPhase  = 67, // bool: symmetric 65-tap FIR linear-phase 3-band crossover
}

enum int TOTAL_MAX_PARAMS = 68;

@nogc nothrow pure @safe
int bandParamBase(int band) {
  if (band == BAND_LOW)  return MaxParam.lowPreGain;
  if (band == BAND_MID)  return MaxParam.midPreGain;
  if (band == BAND_HIGH) return MaxParam.highPreGain;
  return MaxParam.masterPreGain;
}

Parameter[] buildMaximizerParameters() nothrow @nogc {
  Vec!Parameter params = makeVec!Parameter(TOTAL_MAX_PARAMS);

  // Global
  params[MaxParam.lowXoverHz] = mallocNew!LogFloatParameter(
    MaxParam.lowXoverHz, "Low Xover", "Hz", 40.0f, 500.0f, 160.0f);
  params[MaxParam.highXoverHz] = mallocNew!LogFloatParameter(
    MaxParam.highXoverHz, "High Xover", "Hz", 1200.0f, 12000.0f, 3200.0f);
  params[MaxParam.mixPct] = mallocNew!LinearFloatParameter(
    MaxParam.mixPct, "Mix", "%", 0.0f, 100.0f, 100.0f);
  params[MaxParam.bypass] = mallocNew!BoolParameter(
    MaxParam.bypass, "Bypass", false);
  params[MaxParam.soloBand] = mallocNew!IntegerParameter(
    MaxParam.soloBand, "Solo Band", "", -1, 2, -1);

  static immutable string[3] prefixes = ["Low", "Mid", "High"];
  static immutable float[3] defThresh = [-14.0f, -12.0f, -14.0f];
  static immutable float[3] defRatio  = [  3.0f,   2.8f,   3.2f];
  static immutable float[3] defAttack = [ 12.0f,   6.0f,   3.0f];
  static immutable float[3] defRel    = [160.0f, 120.0f,  90.0f];
  static immutable float[3] defSus    = [  4.0f,   2.0f,   1.0f];
  static immutable float[3] defSep    = [-25.0f,   0.0f,  15.0f];

  static foreach (b; 0 .. 3) {
    {
      enum int base = MaxParam.lowPreGain + b * PARAMS_PER_BAND;
      enum string p = prefixes[b] ~ " ";
      params[base + 0] = mallocNew!LinearFloatParameter(
        base + 0, p ~ "Pre Gain", "dB", -12.0f, 18.0f, 0.0f);
      params[base + 1] = mallocNew!LinearFloatParameter(
        base + 1, p ~ "Threshold", "dB", -36.0f, 0.0f, defThresh[b]);
      params[base + 2] = mallocNew!LinearFloatParameter(
        base + 2, p ~ "Ceiling", "dB", -12.0f, 0.0f, 0.0f);
      params[base + 3] = mallocNew!LogFloatParameter(
        base + 3, p ~ "Ratio", ":1", 1.0f, 20.0f, defRatio[b]);
      params[base + 4] = mallocNew!LinearFloatParameter(
        base + 4, p ~ "Knee", "dB", 0.0f, 12.0f, 4.0f);
      params[base + 5] = mallocNew!LinearFloatParameter(
        base + 5, p ~ "Upward", "%", 0.0f, 100.0f, 0.0f);
      params[base + 6] = mallocNew!LogFloatParameter(
        base + 6, p ~ "Attack", "ms", 0.1f, 100.0f, defAttack[b]);
      params[base + 7] = mallocNew!LogFloatParameter(
        base + 7, p ~ "Release", "ms", 10.0f, 1000.0f, defRel[b]);
      params[base + 8] = mallocNew!LinearFloatParameter(
        base + 8, p ~ "Sustain", "ms", 0.0f, 20.0f, defSus[b]);
      params[base + 9] = mallocNew!LinearFloatParameter(
        base + 9, p ~ "Saturation", "%", 0.0f, 100.0f, 0.0f);
      params[base + 10] = mallocNew!LinearFloatParameter(
        base + 10, p ~ "Stereo Sep", "%", -100.0f, 100.0f, defSep[b]);
      params[base + 11] = mallocNew!LinearFloatParameter(
        base + 11, p ~ "Post Gain", "dB", -12.0f, 12.0f, 0.0f);
      params[base + 12] = mallocNew!EnumParameter(
        base + 12, p ~ "Mode", bandModeNames, BandMode.comp);
    }
  }

  // Master Stage
  params[MaxParam.masterPreGain] = mallocNew!LinearFloatParameter(
    MaxParam.masterPreGain, "Master Drive", "dB", -6.0f, 24.0f, 3.0f);
  params[MaxParam.masterThresh] = mallocNew!LinearFloatParameter(
    MaxParam.masterThresh, "Master Threshold", "dB", -24.0f, 0.0f, -6.0f);
  params[MaxParam.masterCeil] = mallocNew!LinearFloatParameter(
    MaxParam.masterCeil, "Master Ceiling", "dB", -12.0f, -0.1f, -0.3f);
  params[MaxParam.masterLookahead] = mallocNew!LinearFloatParameter(
    MaxParam.masterLookahead, "Lookahead", "ms", 0.0f, 10.0f, 2.5f);
  params[MaxParam.masterAttack] = mallocNew!LogFloatParameter(
    MaxParam.masterAttack, "Master Attack", "ms", 0.05f, 20.0f, 0.3f);
  params[MaxParam.masterRelease] = mallocNew!LogFloatParameter(
    MaxParam.masterRelease, "Master Release", "ms", 10.0f, 1000.0f, 80.0f);
  params[MaxParam.masterSustain] = mallocNew!LinearFloatParameter(
    MaxParam.masterSustain, "Master Sustain", "ms", 0.0f, 20.0f, 1.5f);
  params[MaxParam.masterSat] = mallocNew!LinearFloatParameter(
    MaxParam.masterSat, "Master Sat", "%", 0.0f, 100.0f, 10.0f);
  params[MaxParam.masterStereoSep] = mallocNew!LinearFloatParameter(
    MaxParam.masterStereoSep, "Master Stereo", "%", -100.0f, 100.0f, 0.0f);
  params[MaxParam.masterPostGain] = mallocNew!LinearFloatParameter(
    MaxParam.masterPostGain, "Master Post", "dB", -12.0f, 12.0f, 0.0f);
  params[MaxParam.masterChar] = mallocNew!EnumParameter(
    MaxParam.masterChar, "Character", limiterCharNames, LimiterChar.clean);

  // UI state (non-automatable)
  params[MaxParam.activeBand] = mallocNew!IntegerParameter(
    MaxParam.activeBand, "Active Band", "", 0, 3, BAND_MASTER).nonAutomatable();
  params[MaxParam.viewMode] = mallocNew!EnumParameter(
    MaxParam.viewMode, "View Mode", maxViewModeNames, MaxViewMode.monitor).nonAutomatable();
  params[MaxParam.presetIndex] = mallocNew!IntegerParameter(
    MaxParam.presetIndex, "Preset", "", 0, NUM_MAX_PRESETS - 1, 0).nonAutomatable();

  // Phase 1 Mastering Utilities
  params[MaxParam.monoCheck] = mallocNew!BoolParameter(
    MaxParam.monoCheck, "Mono Check", false).nonAutomatable();
  params[MaxParam.deltaListen] = mallocNew!BoolParameter(
    MaxParam.deltaListen, "Delta Listen", false).nonAutomatable();
  params[MaxParam.hpfMode] = mallocNew!EnumParameter(
    MaxParam.hpfMode, "Input HPF", hpfModeNames, HpfMode.off);
  params[MaxParam.ditherMode] = mallocNew!EnumParameter(
    MaxParam.ditherMode, "Dither", ditherModeNames, DitherMode.off);

  // Phase 2B Mastering Oversampling & Tilt EQ
  params[MaxParam.oversample] = mallocNew!EnumParameter(
    MaxParam.oversample, "Oversample", oversampleModeNames, OversampleMode.x1);
  params[MaxParam.masterTiltDb] = mallocNew!LinearFloatParameter(
    MaxParam.masterTiltDb, "Tilt EQ", "dB", -6.0f, 6.0f, 0.0f);
  params[MaxParam.gainMatch] = mallocNew!BoolParameter(
    MaxParam.gainMatch, "Gain Match", false).nonAutomatable();

  // Phase 3 Multiband Exciter, M/S Dynamics & Linear-Phase Crossover
  params[MaxParam.exciterMode] = mallocNew!EnumParameter(
    MaxParam.exciterMode, "Exciter Mode", exciterModeNames, ExciterMode.tape);
  params[MaxParam.msMode] = mallocNew!BoolParameter(
    MaxParam.msMode, "M/S Dynamics", false);
  params[MaxParam.linearPhase] = mallocNew!BoolParameter(
    MaxParam.linearPhase, "Linear Phase", false);

  return params.releaseData();
}
