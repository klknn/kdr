/**
 * kdr-stereo parameter definitions & enums.
 *
 * Unified Stereo Imager & Mono-Compatible Pseudo-Stereo Maker:
 * - IMAGER (Waves S1 style): Width, Asymmetry, Rotation, Blumlein Shuffler, L/R Swap & Phase
 * - SPREADER (Waves PS22 style): Mono-compatible complementary frequency-alternating stereoizer
 * - FOCUS: LR4 Bass Mono Maker + Haas Micro-Delay + L/R Balance + Mono Check
 *
 * Copyright: kdr 2026.
 * License: Boost License 1.0.
 */
module kdr.stereo.params;

import dplug.core.nogc : mallocNew;
import dplug.core.vec : makeVec, Vec;
import dplug.client.params : BoolParameter, EnumParameter, IntegerParameter,
  LinearFloatParameter, LogFloatParameter, Parameter;

enum int NUM_STEREO_PRESETS = 8;

/// Monitoring mode for instant stereo/mono/side auditioning.
enum StereoMonitor : int {
  stereo = 0,
  mono = 1,
  side = 2,
}

static immutable string[] stereoMonitorNames = [
  "STEREO",
  "MONO",
  "SIDE",
];

enum StereoParam : int {
  // 1. IMAGER (Waves S1)
  imagerEnabled = 0,   // bool
  widthPct = 1,        // 0..300% (100% = neutral)
  asymDeg = 2,         // -45..+45 deg (S1 phantom center shift)
  rotDeg = 3,          // -45..+45 deg (S1 orthogonal stereo rotation)
  shufflerAmt = 4,     // 0..100% (S1 Blumlein frequency-dependent bass width)
  shufflerHz = 5,      // 120..1200 Hz (Shuffler shelf crossover)
  swapLR = 6,          // bool
  invL = 7,            // bool
  invR = 8,            // bool

  // 2. SPREADER (Waves PS22 mono-compatible frequency-split pseudo-stereo)
  spreadEnabled = 9,   // bool
  spreadAmt = 10,      // 0..100%
  spreadLowHz = 11,    // 80..1000 Hz
  spreadHighHz = 12,   // 1500..16000 Hz
  spreadBands = 13,    // 4..16 alternating complementary bands
  spreadTilt = 14,     // -100..+100% (L/R spectral tilt)

  // 3. FOCUS (Bass Mono Maker + Haas Micro-Delay + Balance)
  focusEnabled = 15,   // bool
  monoFreqHz = 16,     // 20..400 Hz (LR4 low-end mono-maker cutoff)
  monoAmount = 17,     // 0..100% (how tightly low-end is centered)
  haasMs = 18,         // -20..+20 ms (precedence micro-delay)
  balancePct = 19,     // -100..+100% (L/R pan balance)

  // Global / Master
  monitorMode = 20,    // STEREO / MONO / SIDE
  mixPct = 21,         // 0..100%
  outGainDb = 22,      // -24..+12 dB
  bypass = 23,         // bool

  // Persisted factory preset index (non-automatable, kept at end)
  presetIndex = 24,
}

enum int TOTAL_STEREO_PARAMS = 25;

Parameter[] buildStereoParameters() nothrow @nogc {
  Vec!Parameter params = makeVec!Parameter(TOTAL_STEREO_PARAMS);

  // IMAGER (S1)
  params[StereoParam.imagerEnabled] = mallocNew!BoolParameter(
    StereoParam.imagerEnabled, "Imager On", true);
  params[StereoParam.widthPct] = mallocNew!LinearFloatParameter(
    StereoParam.widthPct, "Width", "%", 0.0f, 300.0f, 125.0f);
  params[StereoParam.asymDeg] = mallocNew!LinearFloatParameter(
    StereoParam.asymDeg, "Asymmetry", "deg", -45.0f, 45.0f, 0.0f);
  params[StereoParam.rotDeg] = mallocNew!LinearFloatParameter(
    StereoParam.rotDeg, "Rotation", "deg", -45.0f, 45.0f, 0.0f);
  params[StereoParam.shufflerAmt] = mallocNew!LinearFloatParameter(
    StereoParam.shufflerAmt, "Shuffler", "%", 0.0f, 100.0f, 25.0f);
  params[StereoParam.shufflerHz] = mallocNew!LogFloatParameter(
    StereoParam.shufflerHz, "Shuffler Freq", "Hz", 120.0f, 1200.0f, 380.0f);
  params[StereoParam.swapLR] = mallocNew!BoolParameter(
    StereoParam.swapLR, "Swap L/R", false);
  params[StereoParam.invL] = mallocNew!BoolParameter(
    StereoParam.invL, "Invert L", false);
  params[StereoParam.invR] = mallocNew!BoolParameter(
    StereoParam.invR, "Invert R", false);

  // SPREADER (PS22)
  params[StereoParam.spreadEnabled] = mallocNew!BoolParameter(
    StereoParam.spreadEnabled, "Spreader On", true);
  params[StereoParam.spreadAmt] = mallocNew!LinearFloatParameter(
    StereoParam.spreadAmt, "PS22 Spread", "%", 0.0f, 100.0f, 48.0f);
  params[StereoParam.spreadLowHz] = mallocNew!LogFloatParameter(
    StereoParam.spreadLowHz, "Spread Low", "Hz", 80.0f, 1000.0f, 220.0f);
  params[StereoParam.spreadHighHz] = mallocNew!LogFloatParameter(
    StereoParam.spreadHighHz, "Spread High", "Hz", 1500.0f, 16000.0f, 8500.0f);
  params[StereoParam.spreadBands] = mallocNew!IntegerParameter(
    StereoParam.spreadBands, "Spread Bands", "x", 4, 16, 10);
  params[StereoParam.spreadTilt] = mallocNew!LinearFloatParameter(
    StereoParam.spreadTilt, "Spread Tilt", "%", -100.0f, 100.0f, 0.0f);

  // FOCUS (Bass Mono + Haas)
  params[StereoParam.focusEnabled] = mallocNew!BoolParameter(
    StereoParam.focusEnabled, "Focus On", true);
  params[StereoParam.monoFreqHz] = mallocNew!LogFloatParameter(
    StereoParam.monoFreqHz, "Bass Mono Freq", "Hz", 20.0f, 400.0f, 110.0f);
  params[StereoParam.monoAmount] = mallocNew!LinearFloatParameter(
    StereoParam.monoAmount, "Bass Mono Amt", "%", 0.0f, 100.0f, 100.0f);
  params[StereoParam.haasMs] = mallocNew!LinearFloatParameter(
    StereoParam.haasMs, "Haas Delay", "ms", -20.0f, 20.0f, 0.0f);
  params[StereoParam.balancePct] = mallocNew!LinearFloatParameter(
    StereoParam.balancePct, "Balance", "%", -100.0f, 100.0f, 0.0f);

  // Global
  params[StereoParam.monitorMode] = mallocNew!EnumParameter(
    StereoParam.monitorMode, "Monitor", stereoMonitorNames, StereoMonitor.stereo);
  params[StereoParam.mixPct] = mallocNew!LinearFloatParameter(
    StereoParam.mixPct, "Mix", "%", 0.0f, 100.0f, 100.0f);
  params[StereoParam.outGainDb] = mallocNew!LinearFloatParameter(
    StereoParam.outGainDb, "Output Gain", "dB", -24.0f, 12.0f, 0.0f);
  params[StereoParam.bypass] = mallocNew!BoolParameter(
    StereoParam.bypass, "Bypass", false);

  params[StereoParam.presetIndex] = mallocNew!IntegerParameter(
    StereoParam.presetIndex, "Preset", "", 0, NUM_STEREO_PRESETS - 1, 0).nonAutomatable();

  return params.releaseData();
}

unittest {
  Parameter[] ps = buildStereoParameters();
  assert(ps.length == TOTAL_STEREO_PARAMS);
  assert(ps[StereoParam.presetIndex].index == TOTAL_STEREO_PARAMS - 1);
  assert(!ps[StereoParam.presetIndex].isAutomatable());
}
