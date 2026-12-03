/**
 * kdr-eq parameter definitions, enums, and @nogc formatting helpers.
 *
 * Inspired by FabFilter Pro-Q 4: up to 24 bands with 9 filter shapes,
 * 8 slopes (6..96 dB/oct), per-band Stereo/L/R/M/S placement,
 * Dynamic EQ (range, threshold, auto-threshold, attack, release),
 * Spectral Dynamics (mode, density), Character modes, and Analyzer controls.
 *
 * Copyright: kdr 2026.
 * License: Boost License 1.0.
 */
module kdr.eq.params;

import core.stdc.stdio : snprintf;
import std.math : log2, exp2, pow, log10, fabs, round;

import dplug.core.nogc : mallocNew;
import dplug.core.vec : makeVec, Vec;
import dplug.client.params : BoolParameter, EnumParameter, IntegerParameter,
  LinearFloatParameter, LogFloatParameter, Parameter;

// =============================================================================
// Constants & Limits
// =============================================================================

enum int MAX_BANDS = 24;

enum float MIN_FREQ_HZ = 10.0f;
enum float MAX_FREQ_HZ = 30000.0f;
enum float GRAPH_MIN_FREQ = 20.0f;
enum float GRAPH_MAX_FREQ = 20000.0f;
enum float MIN_GAIN_DB = -30.0f;
enum float MAX_GAIN_DB = 30.0f;
enum float MIN_Q = 0.025f;
enum float MAX_Q = 40.0f;

// =============================================================================
// Enums & Labels
// =============================================================================

/// 10 filter shapes (9 Pro-Q 4 shapes + Multi-Stage All-Pass / Disperser).
enum FilterShape : int {
  bell = 0,
  lowShelf = 1,
  highShelf = 2,
  lowCut = 3,
  highCut = 4,
  notch = 5,
  bandPass = 6,
  tiltShelf = 7,
  flatTilt = 8,
  allPass = 9,
}

enum int NUM_FILTER_SHAPES = 10;

static immutable string[] filterShapeNames = [
  "Bell",
  "Low Shelf",
  "High Shelf",
  "Low Cut",
  "High Cut",
  "Notch",
  "Band Pass",
  "Tilt Shelf",
  "Flat Tilt",
  "All-Pass",
];

static immutable string[NUM_FILTER_SHAPES] filterShapeShortNames = [
  "BELL", "L-SHF", "H-SHF", "L-CUT", "H-CUT", "NOTCH", "BPASS", "TILT", "FLAT", "ALLP",
];

/// 8 filter slopes (6 dB/oct up to 96 dB/oct Brickwall).
enum FilterSlope : int {
  s6 = 0,
  s12 = 1,
  s18 = 2,
  s24 = 3,
  s36 = 4,
  s48 = 5,
  s72 = 6,
  s96 = 7,
}

enum int NUM_FILTER_SLOPES = 8;

static immutable string[] filterSlopeNames = [
  "6 dB/oct",
  "12 dB/oct",
  "18 dB/oct",
  "24 dB/oct",
  "36 dB/oct",
  "48 dB/oct",
  "72 dB/oct",
  "96 dB/oct",
];

static immutable string[NUM_FILTER_SLOPES] filterSlopeShortNames = [
  "6", "12", "18", "24", "36", "48", "72", "96",
];

static immutable int[NUM_FILTER_SLOPES] filterSlopeDbPerOct = [
  6, 12, 18, 24, 36, 48, 72, 96,
];

/// All-Pass Disperser stage count labels mapped from FilterSlope (1x..16x 2nd-order APF).
static immutable string[NUM_FILTER_SLOPES] allPassStageNames = [
  "1x AP", "2x AP", "3x AP", "4x AP", "6x AP", "8x AP", "12x AP", "16x AP",
];

static immutable int[NUM_FILTER_SLOPES] allPassStageCounts = [
  1, 2, 3, 4, 6, 8, 12, 16,
];

/// Per-band stereo placement (Pro-Q signature feature).
enum StereoPlacement : int {
  stereo = 0,
  left = 1,
  right = 2,
  mid = 3,
  side = 4,
}

enum int NUM_STEREO_PLACEMENTS = 5;

static immutable string[] stereoPlacementNames = [
  "Stereo",
  "Left",
  "Right",
  "Mid",
  "Side",
];

static immutable string[NUM_STEREO_PLACEMENTS] stereoPlacementShortNames = [
  "ST", "L", "R", "MID", "SIDE",
];

/// Pro-Q 4 Character saturation modes.
enum CharacterMode : int {
  clean = 0,
  subtle = 1,
  warm = 2,
}

static immutable string[] characterModeNames = [
  "Clean",
  "Subtle",
  "Warm",
];

/// Processing phase / quality mode.
enum ProcessMode : int {
  zeroLatency = 0,
  naturalPhase = 1,
  linearPhase = 2,
}

static immutable string[] processModeNames = [
  "Fast",
  "Analog",
  "Linear",
];

/// Spectrum analyzer display mode.
enum AnalyzerMode : int {
  off = 0,
  pre = 1,
  post = 2,
  prePost = 3,
}

static immutable string[] analyzerModeNames = [
  "Off",
  "Pre",
  "Post",
  "Pre+Post",
];

/// Spectrum analyzer tilt (dB/oct).
enum AnalyzerTilt : int {
  t0 = 0,
  t15 = 1,
  t30 = 2,
  t45 = 3,
}

static immutable string[] analyzerTiltNames = [
  "0 dB/oct",
  "1.5 dB/oct",
  "3.0 dB/oct",
  "4.5 dB/oct",
];

static immutable float[4] analyzerTiltDbPerOct = [0.0f, 1.5f, 3.0f, 4.5f];

/// Display dB scale range.
enum DisplayRange : int {
  r3 = 0,
  r6 = 1,
  r12 = 2,
  r30 = 3,
}

static immutable string[] displayRangeNames = [
  "3 dB",
  "6 dB",
  "12 dB",
  "30 dB",
];

static immutable float[4] displayRangeMaxDb = [3.0f, 6.0f, 12.0f, 30.0f];

// =============================================================================
// Parameter Layout
// =============================================================================

/// Global parameter indices (0 .. NUM_GLOBAL_PARAMS - 1).
enum GlobalParam : int {
  outputGain = 0,     // -36 .. +36 dB
  outputPan = 1,      // -1 .. +1
  gainScale = 2,      // -200% .. +200% (default 100%)
  phaseInvert = 3,    // bool
  bypass = 4,         // bool
  autoGain = 5,       // bool
  characterMode = 6,  // Clean / Subtle / Warm
  processMode = 7,    // Zero Latency / Natural Phase
  analyzerMode = 8,   // Off / Pre / Post / Pre+Post
  analyzerTilt = 9,   // 0 / 1.5 / 3.0 / 4.5 dB/oct
  analyzerFreeze = 10,// bool
  displayRange = 11,  // 3 / 6 / 12 / 30 dB
  showPiano = 12,     // bool
  spectralTilt = 13,  // bool (3 dB/oct pink tilt for spectral dynamics)
}

enum int NUM_GLOBAL_PARAMS = 14;

/// Per-band parameter offsets (repeated MAX_BANDS times).
enum BandParam : int {
  used = 0,            // bool: whether this band slot is active/visible
  enabled = 1,         // bool: band power on/off (bypass per band)
  freq = 2,            // log float: 10..30000 Hz
  gain = 3,            // linear float: -30..+30 dB
  q = 4,               // log float: 0.025..40.0
  shape = 5,           // enum: FilterShape (0..8)
  slope = 6,           // enum: FilterSlope (0..7)
  stereo = 7,          // enum: StereoPlacement (0..4)
  dynRange = 8,        // linear float: -30..+30 dB (0 = static)
  dynThreshold = 9,    // linear float: -60..0 dB
  dynAutoThresh = 10,  // bool: automatic threshold
  dynAttack = 11,      // log float: 1..250 ms
  dynRelease = 12,     // log float: 10..2000 ms
  spectralMode = 13,   // bool: Pro-Q 4 Spectral Dynamics mode
  spectralDensity = 14,// linear float: 0..100%
  depth = 15,          // linear float: -100% (Close/Forward) .. +100% (Far/Deep)
}

enum int PARAMS_PER_BAND = 16;
/// Trailing non-automatable parameter persisting the active factory preset index
/// across DAW project save/reload (kept at the end so existing automation IDs never shift).
enum int EQ_PRESET_PARAM_IDX = NUM_GLOBAL_PARAMS + MAX_BANDS * PARAMS_PER_BAND;
enum int TOTAL_EQ_PARAMS = EQ_PRESET_PARAM_IDX + 1;

/// Compute the flat parameter index for a given band (0..23) and field.
@nogc nothrow pure @safe
int bandParamIdx(int band, BandParam field) {
  return NUM_GLOBAL_PARAMS + band * PARAMS_PER_BAND + cast(int) field;
}

/// Compile-time band parameter name table for @nogc parameter construction.
private static immutable string[MAX_BANDS][PARAMS_PER_BAND] bandParamLabels = () {
  import std.conv : to;
  string[MAX_BANDS][PARAMS_PER_BAND] tbl;
  static immutable string[PARAMS_PER_BAND] suffixes = [
    "Used", "Enabled", "Freq", "Gain", "Q", "Shape", "Slope", "Stereo",
    "Dyn Range", "Dyn Thresh", "Dyn Auto", "Dyn Attack", "Dyn Release",
    "Spectral", "Spec Density", "Depth",
  ];
  foreach (f; 0 .. PARAMS_PER_BAND) {
    foreach (b; 0 .. MAX_BANDS) {
      tbl[f][b] = "B" ~ to!string(b + 1) ~ " " ~ suffixes[f];
    }
  }
  return tbl;
}();

/// Build all Dplug parameters for kdr-eq (@nogc nothrow).
Parameter[] buildEqParameters() nothrow @nogc {
  Vec!Parameter params = makeVec!Parameter(TOTAL_EQ_PARAMS);

  // Global parameters
  params[GlobalParam.outputGain] = mallocNew!LinearFloatParameter(
    GlobalParam.outputGain, "Output Gain", "dB", -36.0f, 36.0f, 0.0f);
  params[GlobalParam.outputPan] = mallocNew!LinearFloatParameter(
    GlobalParam.outputPan, "Output Pan", "", -1.0f, 1.0f, 0.0f);
  params[GlobalParam.gainScale] = mallocNew!LinearFloatParameter(
    GlobalParam.gainScale, "Gain Scale", "%", -200.0f, 200.0f, 100.0f);
  params[GlobalParam.phaseInvert] = mallocNew!BoolParameter(
    GlobalParam.phaseInvert, "Phase Invert", false);
  params[GlobalParam.bypass] = mallocNew!BoolParameter(
    GlobalParam.bypass, "Bypass", false);
  params[GlobalParam.autoGain] = mallocNew!BoolParameter(
    GlobalParam.autoGain, "Auto Gain", false);
  params[GlobalParam.characterMode] = mallocNew!EnumParameter(
    GlobalParam.characterMode, "Character", characterModeNames, CharacterMode.clean);
  params[GlobalParam.processMode] = mallocNew!EnumParameter(
    GlobalParam.processMode, "Process Mode", processModeNames, ProcessMode.zeroLatency);
  params[GlobalParam.analyzerMode] = mallocNew!EnumParameter(
    GlobalParam.analyzerMode, "Analyzer", analyzerModeNames, AnalyzerMode.prePost);
  params[GlobalParam.analyzerTilt] = mallocNew!EnumParameter(
    GlobalParam.analyzerTilt, "Analyzer Tilt", analyzerTiltNames, AnalyzerTilt.t45);
  params[GlobalParam.analyzerFreeze] = mallocNew!BoolParameter(
    GlobalParam.analyzerFreeze, "Analyzer Freeze", false);
  params[GlobalParam.displayRange] = mallocNew!EnumParameter(
    GlobalParam.displayRange, "Display Range", displayRangeNames, DisplayRange.r12);
  params[GlobalParam.showPiano] = mallocNew!BoolParameter(
    GlobalParam.showPiano, "Piano Roll", true);
  params[GlobalParam.spectralTilt] = mallocNew!BoolParameter(
    GlobalParam.spectralTilt, "Spectral Tilt", true);

  // 24 Band parameter blocks
  foreach (b; 0 .. MAX_BANDS) {
    params[bandParamIdx(b, BandParam.used)] = mallocNew!BoolParameter(
      bandParamIdx(b, BandParam.used), bandParamLabels[BandParam.used][b], false);
    params[bandParamIdx(b, BandParam.enabled)] = mallocNew!BoolParameter(
      bandParamIdx(b, BandParam.enabled), bandParamLabels[BandParam.enabled][b], true);
    params[bandParamIdx(b, BandParam.freq)] = mallocNew!LogFloatParameter(
      bandParamIdx(b, BandParam.freq), bandParamLabels[BandParam.freq][b], "Hz",
      MIN_FREQ_HZ, MAX_FREQ_HZ, 1000.0f);
    params[bandParamIdx(b, BandParam.gain)] = mallocNew!LinearFloatParameter(
      bandParamIdx(b, BandParam.gain), bandParamLabels[BandParam.gain][b], "dB",
      MIN_GAIN_DB, MAX_GAIN_DB, 0.0f);
    params[bandParamIdx(b, BandParam.q)] = mallocNew!LogFloatParameter(
      bandParamIdx(b, BandParam.q), bandParamLabels[BandParam.q][b], "",
      MIN_Q, MAX_Q, 1.0f);
    params[bandParamIdx(b, BandParam.shape)] = mallocNew!EnumParameter(
      bandParamIdx(b, BandParam.shape), bandParamLabels[BandParam.shape][b],
      filterShapeNames, FilterShape.bell);
    params[bandParamIdx(b, BandParam.slope)] = mallocNew!EnumParameter(
      bandParamIdx(b, BandParam.slope), bandParamLabels[BandParam.slope][b],
      filterSlopeNames, FilterSlope.s12);
    params[bandParamIdx(b, BandParam.stereo)] = mallocNew!EnumParameter(
      bandParamIdx(b, BandParam.stereo), bandParamLabels[BandParam.stereo][b],
      stereoPlacementNames, StereoPlacement.stereo);
    params[bandParamIdx(b, BandParam.dynRange)] = mallocNew!LinearFloatParameter(
      bandParamIdx(b, BandParam.dynRange), bandParamLabels[BandParam.dynRange][b], "dB",
      -30.0f, 30.0f, 0.0f);
    params[bandParamIdx(b, BandParam.dynThreshold)] = mallocNew!LinearFloatParameter(
      bandParamIdx(b, BandParam.dynThreshold), bandParamLabels[BandParam.dynThreshold][b], "dB",
      -60.0f, 0.0f, -24.0f);
    params[bandParamIdx(b, BandParam.dynAutoThresh)] = mallocNew!BoolParameter(
      bandParamIdx(b, BandParam.dynAutoThresh), bandParamLabels[BandParam.dynAutoThresh][b], true);
    params[bandParamIdx(b, BandParam.dynAttack)] = mallocNew!LogFloatParameter(
      bandParamIdx(b, BandParam.dynAttack), bandParamLabels[BandParam.dynAttack][b], "ms",
      1.0f, 250.0f, 15.0f);
    params[bandParamIdx(b, BandParam.dynRelease)] = mallocNew!LogFloatParameter(
      bandParamIdx(b, BandParam.dynRelease), bandParamLabels[BandParam.dynRelease][b], "ms",
      10.0f, 2000.0f, 120.0f);
    params[bandParamIdx(b, BandParam.spectralMode)] = mallocNew!BoolParameter(
      bandParamIdx(b, BandParam.spectralMode), bandParamLabels[BandParam.spectralMode][b], false);
    params[bandParamIdx(b, BandParam.spectralDensity)] = mallocNew!LinearFloatParameter(
      bandParamIdx(b, BandParam.spectralDensity), bandParamLabels[BandParam.spectralDensity][b], "%",
      0.0f, 100.0f, 50.0f);
    params[bandParamIdx(b, BandParam.depth)] = mallocNew!LinearFloatParameter(
      bandParamIdx(b, BandParam.depth), bandParamLabels[BandParam.depth][b], "%",
      -100.0f, 100.0f, 0.0f);
  }

  // Persisted factory preset index (non-automatable, appended at end for compatibility)
  params[EQ_PRESET_PARAM_IDX] = mallocNew!IntegerParameter(
    EQ_PRESET_PARAM_IDX, "Preset", "", 0, 9, 0).nonAutomatable();

  return params.releaseData();
}

// =============================================================================
// Musical Note & Coordinate Helpers (@nogc nothrow)
// =============================================================================

static immutable string[12] NOTE_NAMES = [
  "C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B",
];

/// Convert frequency in Hz to fractional MIDI note number (A4 = 440 Hz = 69).
@nogc nothrow pure @safe
float freqToMidi(float freqHz) {
  if (freqHz <= 1.0f) return 0.0f;
  return 69.0f + 12.0f * log2(freqHz / 440.0f);
}

/// Convert MIDI note number to frequency in Hz.
@nogc nothrow pure @safe
float midiToFreq(float midiNote) {
  return 440.0f * exp2((midiNote - 69.0f) / 12.0f);
}

/// Format frequency as musical note + cents (e.g. "A4 +0c").
@nogc nothrow
const(char)[] formatNoteFromFreq(float freqHz, ref char[24] buf) {
  float midi = freqToMidi(freqHz);
  int nearest = cast(int) round(midi);
  int cents = cast(int) round((midi - cast(float) nearest) * 100.0f);
  int noteIdx = nearest % 12;
  if (noteIdx < 0) noteIdx += 12;
  int octave = (nearest / 12) - 1;
  if (nearest < 0 && (nearest % 12) != 0) octave -= 1;

  const(char)* namePtr = NOTE_NAMES[noteIdx].ptr;
  int n;
  if (cents == 0) {
    n = snprintf(buf.ptr, buf.length, "%s%d", namePtr, octave);
  } else if (cents > 0) {
    n = snprintf(buf.ptr, buf.length, "%s%d +%dc", namePtr, octave, cents);
  } else {
    n = snprintf(buf.ptr, buf.length, "%s%d %dc", namePtr, octave, cents);
  }
  if (n < 0) return "";
  if (n >= cast(int) buf.length) n = cast(int) buf.length - 1;
  return buf[0 .. n];
}

/// Format frequency cleanly ("85.2 Hz" or "2.45 kHz").
@nogc nothrow
const(char)[] formatFreqHz(float freqHz, ref char[24] buf) {
  int n;
  if (freqHz >= 1000.0f) {
    n = snprintf(buf.ptr, buf.length, "%.2f kHz", cast(double)(freqHz * 0.001f));
  } else if (freqHz >= 100.0f) {
    n = snprintf(buf.ptr, buf.length, "%.1f Hz", cast(double) freqHz);
  } else {
    n = snprintf(buf.ptr, buf.length, "%.2f Hz", cast(double) freqHz);
  }
  if (n < 0) return "";
  if (n >= cast(int) buf.length) n = cast(int) buf.length - 1;
  return buf[0 .. n];
}

/// Format dB value cleanly ("+3.50 dB", "-6.0 dB").
@nogc nothrow
const(char)[] formatDb(float db, ref char[24] buf) {
  int n;
  if (fabs(db) < 0.05f) {
    n = snprintf(buf.ptr, buf.length, "0.0 dB");
  } else if (db > 0.0f) {
    n = snprintf(buf.ptr, buf.length, "+%.1f dB", cast(double) db);
  } else {
    n = snprintf(buf.ptr, buf.length, "%.1f dB", cast(double) db);
  }
  if (n < 0) return "";
  if (n >= cast(int) buf.length) n = cast(int) buf.length - 1;
  return buf[0 .. n];
}

/// Format Q factor cleanly ("1.00", "12.4").
@nogc nothrow
const(char)[] formatQ(float q, ref char[24] buf) {
  int n;
  if (q >= 10.0f) {
    n = snprintf(buf.ptr, buf.length, "%.1f", cast(double) q);
  } else {
    n = snprintf(buf.ptr, buf.length, "%.2f", cast(double) q);
  }
  if (n < 0) return "";
  if (n >= cast(int) buf.length) n = cast(int) buf.length - 1;
  return buf[0 .. n];
}

/// Format milliseconds cleanly ("15 ms", "1.2 s").
@nogc nothrow
const(char)[] formatMs(float ms, ref char[24] buf) {
  int n;
  if (ms >= 1000.0f) {
    n = snprintf(buf.ptr, buf.length, "%.2f s", cast(double)(ms * 0.001f));
  } else if (ms >= 100.0f) {
    n = snprintf(buf.ptr, buf.length, "%.0f ms", cast(double) ms);
  } else {
    n = snprintf(buf.ptr, buf.length, "%.1f ms", cast(double) ms);
  }
  if (n < 0) return "";
  if (n >= cast(int) buf.length) n = cast(int) buf.length - 1;
  return buf[0 .. n];
}

/// Whether a filter shape uses the Gain parameter (LowCut/HighCut/Notch/BandPass don't).
@nogc nothrow pure @safe
bool shapeUsesGain(FilterShape shape) {
  final switch (shape) {
    case FilterShape.bell:
    case FilterShape.lowShelf:
    case FilterShape.highShelf:
    case FilterShape.tiltShelf:
    case FilterShape.flatTilt:
      return true;
    case FilterShape.lowCut:
    case FilterShape.highCut:
    case FilterShape.notch:
    case FilterShape.bandPass:
    case FilterShape.allPass:
      return false;
  }
}

/// Whether a filter shape supports Dynamic EQ / Spectral Dynamics.
@nogc nothrow pure @safe
bool shapeSupportsDynamics(FilterShape shape) {
  final switch (shape) {
    case FilterShape.bell:
    case FilterShape.lowShelf:
    case FilterShape.highShelf:
    case FilterShape.tiltShelf:
      return true;
    case FilterShape.lowCut:
    case FilterShape.highCut:
    case FilterShape.notch:
    case FilterShape.bandPass:
    case FilterShape.flatTilt:
    case FilterShape.allPass:
      return false;
  }
}

unittest {
  Parameter[] ps = buildEqParameters();
  assert(ps.length == TOTAL_EQ_PARAMS);
  assert(ps[GlobalParam.outputGain].index == GlobalParam.outputGain);
  assert(ps[bandParamIdx(0, BandParam.freq)].index == bandParamIdx(0, BandParam.freq));
  assert(ps[bandParamIdx(23, BandParam.depth)].index == EQ_PRESET_PARAM_IDX - 1);
  assert(ps[EQ_PRESET_PARAM_IDX].index == TOTAL_EQ_PARAMS - 1);
  assert(!ps[EQ_PRESET_PARAM_IDX].isAutomatable());

  assert(fabs(freqToMidi(440.0f) - 69.0f) < 1e-4f);
  assert(fabs(midiToFreq(69.0f) - 440.0f) < 1e-3f);
  char[24] buf;
  assert(formatNoteFromFreq(440.0f, buf) == "A4");
}
