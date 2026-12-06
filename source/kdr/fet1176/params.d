/**
 * kdr-fet1176 parameter definitions & enums.
 *
 * Ultra-fast analog-modeled FET feedback limiting amplifier with modern extensions:
 * - Fixed-threshold Input/Output drive architecture
 * - 4:1, 8:1, 12:1, 20:1, and ALL (all-buttons-in) ratio modes
 * - 3 analog circuit voicings (BLACK / BLUE / SILVER) + oversampled transformer saturation
 * - HOTT-style Upward Compression + 3-Band LR4 Multiband FET mode
 * - Black / White faceplate UI theme toggle
 * - Sidechain HPF, Stereo Link / Dual Mono, Parallel Mix, VU Meter mode (GR / OUT / IN)
 *
 * Copyright: kdr 2026.
 * License: Boost License 1.0.
 */
module kdr.fet1176.params;

import dplug.core.nogc : mallocNew;
import dplug.core.vec : makeVec, Vec;
import dplug.client.params : BoolParameter, EnumParameter, IntegerParameter,
  LinearFloatParameter, LogFloatParameter, Parameter;

enum int NUM_FET_PRESETS = 8;

/// 4-bit bitmask for independent multi-button RATIO selection (just like hardware 20/12/8/4 buttons!).
enum int RATIO_BIT_4  = 1 << 0; // 1
enum int RATIO_BIT_8  = 1 << 1; // 2
enum int RATIO_BIT_12 = 1 << 2; // 4
enum int RATIO_BIT_20 = 1 << 3; // 8
enum int RATIO_BIT_ALL = RATIO_BIT_4 | RATIO_BIT_8 | RATIO_BIT_12 | RATIO_BIT_20; // 15

enum FetCircuitMode : int {
  black  = 0,
  blue   = 1,
  silver = 2,
}

static immutable string[] fetCircuitNames = [
  "BLACK",
  "BLUE",
  "SILVER",
];

enum FetFaceMode : int {
  blackFace = 0,
  whiteFace = 1,
}

static immutable string[] fetFaceNames = [
  "BLACK",
  "WHITE",
];

enum FetVuMode : int {
  gr   = 0,
  out_ = 1,
  in_  = 2,
  cuv  = 3,
  off  = 4,
}

static immutable string[] fetVuNames = [
  "GR",
  "OUT",
  "IN",
  "CUV",
  "OFF",
];

enum FetOversample : int {
  x1 = 0,
  x2 = 1,
  x4 = 2,
}

static immutable string[] fetOversampleNames = [
  "1x",
  "2x",
  "4x",
];

enum FetParam : int {
  inputDb     = 0,  // -24..+24 dB (drives signal into fixed-threshold FET)
  outputDb    = 1,  // -24..+24 dB (makeup gain)
  attackPct   = 2,  // 0..100% (0% = 800 us slowest .. 100% = 20 us fastest)
  releasePct  = 3,  // 0..100% (0% = 1100 ms slowest .. 100% = 50 ms fastest)
  ratioMask   = 4,  // 4-bit mask [1..15]: bit0=4:1, bit1=8:1, bit2=12:1, bit3=20:1 (multi-press!)
  circuitMode = 5,  // BLACK / BLUE / SILVER
  scHpfHz     = 6,  // 20..300 Hz (sidechain HPF; <=22 Hz = off)
  drivePct    = 7,  // 0..100% (analog transformer saturation)
  stereoLink  = 8,  // 0..100% (0% = Dual Mono, 100% = Linked Stereo)
  mixPct      = 9,  // 0..100% (parallel blend)
  vuMode      = 10, // GR / OUT / IN
  oversample  = 11, // 1x / 2x / 4x
  autoMakeup  = 12, // bool
  bypass      = 13, // bool

  // Extended Upward + 3-Band Multiband + Faceplate Theme
  upwardPct   = 14, // 0..100% (HOTT-style upward compression)
  multiband   = 15, // bool (false = 1-Band FET, true = 3-Band LR4 FET)
  loXoverHz   = 16, // 60..500 Hz (3-Band Low/Mid crossover)
  hiXoverHz   = 17, // 1200..8000 Hz (3-Band Mid/High crossover)
  lowTrimDb   = 18, // -12..+12 dB (3-Band Low output trim)
  highTrimDb  = 19, // -12..+12 dB (3-Band High output trim)
  faceMode    = 20, // BLACK / WHITE faceplate theme (non-automatable)

  // Persisted factory preset index (non-automatable, kept at end)
  presetIndex = 21,
}

enum int TOTAL_FET_PARAMS = 22;

/// Convert normalized attack knob [0..100%] (left=slowest .. right=fastest) to microseconds [800..20 us].
@nogc nothrow pure @safe
float attackPctToUs(float pct) {
  import std.math : pow;
  const float n = (pct < 0.0f) ? 0.0f : ((pct > 100.0f) ? 1.0f : (pct * 0.01f));
  return 800.0f * pow(20.0f / 800.0f, n);
}

/// Convert normalized release knob [0..100%] (left=slowest .. right=fastest) to milliseconds [1100..50 ms].
@nogc nothrow pure @safe
float releasePctToMs(float pct) {
  import std.math : pow;
  const float n = (pct < 0.0f) ? 0.0f : ((pct > 100.0f) ? 1.0f : (pct * 0.01f));
  return 1100.0f * pow(50.0f / 1100.0f, n);
}

Parameter[] buildFetParameters() nothrow @nogc {
  Vec!Parameter params = makeVec!Parameter(TOTAL_FET_PARAMS);

  params[FetParam.inputDb] = mallocNew!LinearFloatParameter(
    FetParam.inputDb, "Input", "dB", -24.0f, 24.0f, 8.0f);
  params[FetParam.outputDb] = mallocNew!LinearFloatParameter(
    FetParam.outputDb, "Output", "dB", -24.0f, 24.0f, 2.5f);
  params[FetParam.attackPct] = mallocNew!LinearFloatParameter(
    FetParam.attackPct, "Attack", "%", 0.0f, 100.0f, 52.0f);
  params[FetParam.releasePct] = mallocNew!LinearFloatParameter(
    FetParam.releasePct, "Release", "%", 0.0f, 100.0f, 64.0f);
  params[FetParam.ratioMask] = mallocNew!IntegerParameter(
    FetParam.ratioMask, "Ratio Mask", "", 1, 15, RATIO_BIT_4);
  params[FetParam.circuitMode] = mallocNew!EnumParameter(
    FetParam.circuitMode, "Circuit", fetCircuitNames, FetCircuitMode.black);
  params[FetParam.scHpfHz] = mallocNew!LogFloatParameter(
    FetParam.scHpfHz, "SC HPF", "Hz", 20.0f, 300.0f, 80.0f);
  params[FetParam.drivePct] = mallocNew!LinearFloatParameter(
    FetParam.drivePct, "Drive", "%", 0.0f, 100.0f, 38.0f);
  params[FetParam.stereoLink] = mallocNew!LinearFloatParameter(
    FetParam.stereoLink, "Stereo Link", "%", 0.0f, 100.0f, 100.0f);
  params[FetParam.mixPct] = mallocNew!LinearFloatParameter(
    FetParam.mixPct, "Mix", "%", 0.0f, 100.0f, 100.0f);
  params[FetParam.vuMode] = mallocNew!EnumParameter(
    FetParam.vuMode, "VU Mode", fetVuNames, FetVuMode.gr);
  params[FetParam.oversample] = mallocNew!EnumParameter(
    FetParam.oversample, "Oversample", fetOversampleNames, FetOversample.x2);
  params[FetParam.autoMakeup] = mallocNew!BoolParameter(
    FetParam.autoMakeup, "Auto Makeup", false);
  params[FetParam.bypass] = mallocNew!BoolParameter(
    FetParam.bypass, "Bypass", false);

  params[FetParam.upwardPct] = mallocNew!LinearFloatParameter(
    FetParam.upwardPct, "Upward", "%", 0.0f, 100.0f, 0.0f);
  params[FetParam.multiband] = mallocNew!BoolParameter(
    FetParam.multiband, "3-Band Mode", false);
  params[FetParam.loXoverHz] = mallocNew!LogFloatParameter(
    FetParam.loXoverHz, "Low Xover", "Hz", 60.0f, 500.0f, 220.0f);
  params[FetParam.hiXoverHz] = mallocNew!LogFloatParameter(
    FetParam.hiXoverHz, "High Xover", "Hz", 1200.0f, 8000.0f, 2500.0f);
  params[FetParam.lowTrimDb] = mallocNew!LinearFloatParameter(
    FetParam.lowTrimDb, "Low Trim", "dB", -12.0f, 12.0f, 0.0f);
  params[FetParam.highTrimDb] = mallocNew!LinearFloatParameter(
    FetParam.highTrimDb, "High Trim", "dB", -12.0f, 12.0f, 0.0f);
  params[FetParam.faceMode] = mallocNew!EnumParameter(
    FetParam.faceMode, "Faceplate", fetFaceNames, FetFaceMode.blackFace).nonAutomatable();

  params[FetParam.presetIndex] = mallocNew!IntegerParameter(
    FetParam.presetIndex, "Preset", "", 0, NUM_FET_PRESETS - 1, 0).nonAutomatable();

  return params.releaseData();
}

unittest {
  Parameter[] ps = buildFetParameters();
  assert(ps.length == TOTAL_FET_PARAMS);
  assert(ps[FetParam.presetIndex].index == TOTAL_FET_PARAMS - 1);
  assert(!ps[FetParam.presetIndex].isAutomatable());
  assert(attackPctToUs(0.0f) > 790.0f && attackPctToUs(100.0f) < 21.0f);
  assert(releasePctToMs(0.0f) > 1090.0f && releasePctToMs(100.0f) < 51.0f);
}
