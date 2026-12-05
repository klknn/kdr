/**
 * kdr-bassin parameter definitions, enums, and @nogc formatting helpers.
 *
 * Psychoacoustic Bass Enhancer & Resonant Sub-Bass Generator:
 * - Upper Harmonics (Waves RBass / MaxxBass style missing-fundamental generator)
 * - Lower Resonant Sub-Bass (phase-locked sub-octave + high-Q sub resonator)
 *
 * Copyright: kdr 2026.
 * License: Boost License 1.0.
 */
module kdr.bassin.params;

import core.stdc.stdio : snprintf;
import std.math : log2, exp2, fabs, round;

import dplug.core.nogc : mallocNew;
import dplug.core.vec : makeVec, Vec;
import dplug.client.params : BoolParameter, EnumParameter, IntegerParameter,
  LinearFloatParameter, LogFloatParameter, Parameter;

// =============================================================================
// Constants & Limits
// =============================================================================

enum float MIN_XOVER_HZ = 28.0f;
enum float MAX_XOVER_HZ = 250.0f;
enum float MIN_SUB_HZ   = 24.0f;
enum float MAX_SUB_HZ   = 110.0f;
enum int   NUM_BASSIN_PRESETS = 8;

// =============================================================================
// Enums & Labels
// =============================================================================

/// Upper harmonic waveshaping character.
enum HarmonicMode : int {
  warm = 0,   // RBass-style 2nd + soft 3rd (silky, warm lift)
  punch = 1,  // MaxxBass-style 2nd+3rd+4th tight asymmetric saturation
  grit = 2,   // Aggressive odd+even harmonic fold (808 / neurobass)
  tube = 3,   // Smooth vintage triode warmth
}

static immutable string[] harmonicModeNames = [
  "Warm",
  "Punch",
  "Grit",
  "Tube",
];

/// Audition / Solo monitoring mode (classic RBass / MaxxBass workflow).
enum MonitorMode : int {
  full = 0,
  harmOnly = 1,
  subOnly = 2,
}

static immutable string[] monitorModeNames = [
  "FULL",
  "HARM",
  "SUB",
];

/// Sub-sonic safety high-pass filter cutoff.
enum SubHpfMode : int {
  off = 0,
  hz20 = 1,
  hz25 = 2,
  hz30 = 3,
  hz35 = 4,
}

static immutable string[] subHpfModeNames = [
  "OFF",
  "20 Hz",
  "25 Hz",
  "30 Hz",
  "35 Hz",
];

static immutable float[5] subHpfCutoffs = [
  0.0f, 20.0f, 25.0f, 30.0f, 35.0f,
];

/// Bass Saturator circuit character.
enum SatMode : int {
  tape = 0,
  tube = 1,
  soft = 2,
  fold = 3,
}

static immutable string[] satModeNames = [
  "Tape",
  "Tube",
  "Soft",
  "Fold",
];

/// Multi-Stage All-Pass Disperser stage count (matching KDR/EQ: 1x..16x 2nd-order APF).
enum DispStages : int {
  x1 = 0,
  x2 = 1,
  x3 = 2,
  x4 = 3,
  x6 = 4,
  x8 = 5,
  x12 = 6,
  x16 = 7,
}

static immutable string[] dispStageNames = [
  "1x AP", "2x AP", "3x AP", "4x AP", "6x AP", "8x AP", "12x AP", "16x AP",
];

static immutable int[8] dispStageCounts = [
  1, 2, 3, 4, 6, 8, 12, 16,
];

// =============================================================================
// Parameter Layout
// =============================================================================

enum BassinParam : int {
  // Upper Harmonics (RBass / MaxxBass)
  xoverFreq = 0,      // 28..250 Hz (default 68 Hz)
  harmIntensity = 1,  // 0..100% (default 42%)
  harmDecay = 2,      // 0..100% (controls upper harmonic bandwidth/tilt, default 55%)
  harmPunch = 3,      // 0..100% (envelope transient emphasis, default 35%)
  harmMode = 4,       // Warm / Punch / Grit / Tube
  origBassDb = 5,     // -24..+6 dB (0 dB = RBass additive; -24 dB = MaxxBass replace)

  // Lower Resonant Sub-Bass
  subFreq = 6,        // 24..110 Hz (default 45 Hz)
  subReso = 7,        // 0..95% (high-Q resonant sub peak, default 52%)
  subAmount = 8,      // 0..100% (default 38%)
  subDecayMs = 9,     // 15..600 ms (sub envelope release / boom tail, default 140 ms)
  subOctBlend = 10,   // 0..100% (0% = pure resonant filter, 100% = full sub-octave synth, default 55%)
  subHpf = 11,        // OFF / 20 / 25 / 30 / 35 Hz (default 25 Hz)

  // Global / Output
  monoLow = 12,       // bool: mono-center sub & bass below crossover (default true)
  softClip = 13,      // bool: musical output soft-clipper (default true)
  monitorMode = 14,   // FULL / HARM / SUB
  mix = 15,           // 0..100% (default 100%)
  outputGainDb = 16,  // -24..+12 dB (default 0 dB)
  bypass = 17,        // bool

  // Attack shaping, Dynamic EQ depth, per-module power & Phase View
  subAttackMs = 18,   // 0.5..120 ms (default 4.0 ms)
  harmAttackMs = 19,  // 0.5..80 ms (default 2.5 ms)
  showPhase = 20,     // bool: KDR/EQ-style color-gradient phase view (default true)
  subEnabled = 21,    // bool: RESONATOR module power on/off (default true)
  harmEnabled = 22,   // bool: HARMONIZER module power on/off (default true)
  subDyn = 23,        // -100..+100% (Dynamic EQ: + expand on hits, - duck/compress)
  harmDyn = 24,       // -100..+100% (Dynamic EQ: + expand on hits, - duck/compress)

  // Bass Saturator tab (`⏻ SATURATOR`)
  satEnabled = 25,    // bool: SATURATOR module power on/off (default false on init, on in hot presets)
  satMode = 26,       // Tape / Tube / Soft / Fold
  satDrive = 27,      // 0..100%
  satBias = 28,       // -100..+100% (asymmetric even harmonics)
  satTone = 29,       // -100..+100% (dark warmth <-> bright bite)
  satDyn = 30,        // -100..+100% (dynamic saturation depth)
  satMix = 31,        // 0..100%
  satTrimDb = 32,     // -12..+12 dB

  // Multi-Stage All-Pass Disperser (`⏻ DISPERSER`, routed right BEFORE Saturator!)
  dispEnabled = 33,   // bool: DISPERSER power on/off
  dispFreq = 34,      // 24..1200 Hz (focal dispersion frequency)
  dispStages = 35,    // 1x..16x cascaded 2nd-order APF
  dispPinch = 36,     // 0.2..8.0 (Q / group-delay sharpness)
  dispSpread = 37,    // 0..100% (stereo L/R dispersion offset)
  dispDyn = 38,       // -100..+100% (dynamic frequency sweep on hits)
  dispMix = 39,       // 0..100% (100% = pure all-pass; <100% = phaser comb)

  // Persisted factory preset index (non-automatable, kept at end for compatibility)
  presetIndex = 40,
}

enum int TOTAL_BASSIN_PARAMS = 41;

/// Build all Dplug parameters for kdr-bassin (@nogc nothrow).
Parameter[] buildBassinParameters() nothrow @nogc {
  Vec!Parameter params = makeVec!Parameter(TOTAL_BASSIN_PARAMS);

  // Upper Harmonics
  params[BassinParam.xoverFreq] = mallocNew!LogFloatParameter(
    BassinParam.xoverFreq, "Harmonic Freq", "Hz", MIN_XOVER_HZ, MAX_XOVER_HZ, 68.0f);
  params[BassinParam.harmIntensity] = mallocNew!LinearFloatParameter(
    BassinParam.harmIntensity, "Harmonic Intensity", "%", 0.0f, 100.0f, 42.0f);
  params[BassinParam.harmDecay] = mallocNew!LinearFloatParameter(
    BassinParam.harmDecay, "Harmonic Decay", "%", 0.0f, 100.0f, 55.0f);
  params[BassinParam.harmPunch] = mallocNew!LinearFloatParameter(
    BassinParam.harmPunch, "Harmonic Punch", "%", 0.0f, 100.0f, 35.0f);
  params[BassinParam.harmMode] = mallocNew!EnumParameter(
    BassinParam.harmMode, "Harmonic Mode", harmonicModeNames, HarmonicMode.warm);
  params[BassinParam.origBassDb] = mallocNew!LinearFloatParameter(
    BassinParam.origBassDb, "Original Bass", "dB", -24.0f, 6.0f, 0.0f);

  // Lower Resonant Sub-Bass
  params[BassinParam.subFreq] = mallocNew!LogFloatParameter(
    BassinParam.subFreq, "Sub Freq", "Hz", MIN_SUB_HZ, MAX_SUB_HZ, 45.0f);
  params[BassinParam.subReso] = mallocNew!LinearFloatParameter(
    BassinParam.subReso, "Sub Resonance", "%", 0.0f, 95.0f, 52.0f);
  params[BassinParam.subAmount] = mallocNew!LinearFloatParameter(
    BassinParam.subAmount, "Sub Amount", "%", 0.0f, 100.0f, 38.0f);
  params[BassinParam.subDecayMs] = mallocNew!LogFloatParameter(
    BassinParam.subDecayMs, "Sub Decay", "ms", 15.0f, 600.0f, 140.0f);
  params[BassinParam.subOctBlend] = mallocNew!LinearFloatParameter(
    BassinParam.subOctBlend, "Sub Octave Blend", "%", 0.0f, 100.0f, 55.0f);
  params[BassinParam.subHpf] = mallocNew!EnumParameter(
    BassinParam.subHpf, "Sub HPF", subHpfModeNames, SubHpfMode.hz25);

  // Global / Output
  params[BassinParam.monoLow] = mallocNew!BoolParameter(
    BassinParam.monoLow, "Mono Low", true);
  params[BassinParam.softClip] = mallocNew!BoolParameter(
    BassinParam.softClip, "Soft Clip", true);
  params[BassinParam.monitorMode] = mallocNew!EnumParameter(
    BassinParam.monitorMode, "Monitor", monitorModeNames, MonitorMode.full);
  params[BassinParam.mix] = mallocNew!LinearFloatParameter(
    BassinParam.mix, "Mix", "%", 0.0f, 100.0f, 100.0f);
  params[BassinParam.outputGainDb] = mallocNew!LinearFloatParameter(
    BassinParam.outputGainDb, "Output Gain", "dB", -24.0f, 12.0f, 0.0f);
  params[BassinParam.bypass] = mallocNew!BoolParameter(
    BassinParam.bypass, "Bypass", false);

  params[BassinParam.subAttackMs] = mallocNew!LogFloatParameter(
    BassinParam.subAttackMs, "Sub Attack", "ms", 0.5f, 120.0f, 4.0f);
  params[BassinParam.harmAttackMs] = mallocNew!LogFloatParameter(
    BassinParam.harmAttackMs, "Harmonic Attack", "ms", 0.5f, 80.0f, 2.5f);
  params[BassinParam.showPhase] = mallocNew!BoolParameter(
    BassinParam.showPhase, "Phase View", true).nonAutomatable();
  params[BassinParam.subEnabled] = mallocNew!BoolParameter(
    BassinParam.subEnabled, "Resonator On", true);
  params[BassinParam.harmEnabled] = mallocNew!BoolParameter(
    BassinParam.harmEnabled, "Harmonizer On", true);
  params[BassinParam.subDyn] = mallocNew!LinearFloatParameter(
    BassinParam.subDyn, "Sub Dynamic", "%", -100.0f, 100.0f, 0.0f);
  params[BassinParam.harmDyn] = mallocNew!LinearFloatParameter(
    BassinParam.harmDyn, "Harmonic Dynamic", "%", -100.0f, 100.0f, 0.0f);

  params[BassinParam.satEnabled] = mallocNew!BoolParameter(
    BassinParam.satEnabled, "Saturator On", true);
  params[BassinParam.satMode] = mallocNew!EnumParameter(
    BassinParam.satMode, "Saturator Mode", satModeNames, SatMode.tape);
  params[BassinParam.satDrive] = mallocNew!LinearFloatParameter(
    BassinParam.satDrive, "Saturator Drive", "%", 0.0f, 100.0f, 28.0f);
  params[BassinParam.satBias] = mallocNew!LinearFloatParameter(
    BassinParam.satBias, "Saturator Bias", "%", -100.0f, 100.0f, 15.0f);
  params[BassinParam.satTone] = mallocNew!LinearFloatParameter(
    BassinParam.satTone, "Saturator Tone", "%", -100.0f, 100.0f, 0.0f);
  params[BassinParam.satDyn] = mallocNew!LinearFloatParameter(
    BassinParam.satDyn, "Saturator Dynamic", "%", -100.0f, 100.0f, 25.0f);
  params[BassinParam.satMix] = mallocNew!LinearFloatParameter(
    BassinParam.satMix, "Saturator Mix", "%", 0.0f, 100.0f, 45.0f);
  params[BassinParam.satTrimDb] = mallocNew!LinearFloatParameter(
    BassinParam.satTrimDb, "Saturator Trim", "dB", -12.0f, 12.0f, 0.0f);

  params[BassinParam.dispEnabled] = mallocNew!BoolParameter(
    BassinParam.dispEnabled, "Disperser On", true);
  params[BassinParam.dispFreq] = mallocNew!LogFloatParameter(
    BassinParam.dispFreq, "Disperser Freq", "Hz", 24.0f, 1200.0f, 110.0f);
  params[BassinParam.dispStages] = mallocNew!EnumParameter(
    BassinParam.dispStages, "Disperser Stages", dispStageNames, DispStages.x4);
  params[BassinParam.dispPinch] = mallocNew!LogFloatParameter(
    BassinParam.dispPinch, "Disperser Pinch", "Q", 0.25f, 8.0f, 1.4f);
  params[BassinParam.dispSpread] = mallocNew!LinearFloatParameter(
    BassinParam.dispSpread, "Disperser Spread", "%", 0.0f, 100.0f, 0.0f);
  params[BassinParam.dispDyn] = mallocNew!LinearFloatParameter(
    BassinParam.dispDyn, "Disperser Dynamic", "%", -100.0f, 100.0f, 0.0f);
  params[BassinParam.dispMix] = mallocNew!LinearFloatParameter(
    BassinParam.dispMix, "Disperser Mix", "%", 0.0f, 100.0f, 100.0f);

  params[BassinParam.presetIndex] = mallocNew!IntegerParameter(
    BassinParam.presetIndex, "Preset", "", 0, NUM_BASSIN_PRESETS - 1, 0).nonAutomatable();

  return params.releaseData();
}

// =============================================================================
// Musical Note Helpers (@nogc nothrow)
// =============================================================================

static immutable string[12] NOTE_NAMES = [
  "C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B",
];

@nogc nothrow pure @safe
float freqToMidi(float hz) {
  if (hz < 1.0f) hz = 1.0f;
  return 69.0f + 12.0f * log2(hz / 440.0f);
}

@nogc nothrow pure @safe
float midiToFreq(float midi) {
  return 440.0f * exp2((midi - 69.0f) / 12.0f);
}

@nogc nothrow
const(char)[] formatNoteFromFreq(float hz, ref char[16] buf) {
  const int midi = cast(int) round(freqToMidi(hz));
  int pc = midi % 12;
  if (pc < 0) pc += 12;
  const int oct = (midi - pc) / 12 - 1;
  const int n = snprintf(buf.ptr, buf.length, "%s%d", NOTE_NAMES[pc].ptr, oct);
  return (n > 0) ? buf[0 .. n] : "A1";
}

unittest {
  Parameter[] ps = buildBassinParameters();
  assert(ps.length == TOTAL_BASSIN_PARAMS);
  assert(ps[BassinParam.xoverFreq].index == 0);
  assert(ps[BassinParam.presetIndex].index == TOTAL_BASSIN_PARAMS - 1);
  assert(!ps[BassinParam.presetIndex].isAutomatable());

  char[16] b;
  assert(formatNoteFromFreq(55.0f, b) == "A1");
  assert(fabs(midiToFreq(33.0f) - 55.0f) < 0.05f);
}
