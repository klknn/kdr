/**
 * Psychoacoustic Per-Band Depth Spatial EQ Engine for kdr-eq.
 *
 * Grounded in four foundational psychoacoustic models:
 * 1. ISO 9613-1: Atmospheric sound absorption by air (20°C, 50% RH, 101.325 kPa)
 *    for physically accurate frequency-dependent air damping over distance.
 * 2. Wallach, Newman & Rosenzweig (1949), "The precedence effect in sound localization":
 *    Fused stereo early reflections within the 6..35 ms Haas precedence window.
 * 3. Zahorik, Brungart & Bronkhorst (2005), "Auditory distance perception in humans":
 *    Direct-to-Reverberant Energy Ratio (DRR), level cue, and near-field proximity cue.
 * 4. Blauert & Lindemann (1986), "Auditory spaciousness: Some further psychoacoustic analyses":
 *    Interaural decorrelation (IACC reduction) via complementary L/R all-pass diffusion.
 *
 * Copyright: kdr 2026.
 * License: Boost License 1.0.
 */
module kdr.eq.spatial;

import std.math : PI, exp, pow, sqrt, fabs, log10, sin, cos;

import kdr.eq.biquad : BiquadCoeffs, BiquadState, designBandPass, designFirstOrderLP, designFirstOrderHP;

// =============================================================================
// ISO 9613-1 Atmospheric Air Absorption Model
// =============================================================================

/// Computes atmospheric sound attenuation in dB/meter according to ISO 9613-1
/// at standard studio/concert-hall conditions: T = 20°C (293.15 K),
/// p_a = 101.325 kPa, relative humidity h_r = 50%.
@nogc nothrow pure @safe
double iso9613AirAbsorptionDbPerMeter(double freqHz) {
  if (freqHz <= 1.0) return 0.0;
  // Standard atmospheric constants (ISO 9613-1, 20°C, 50% RH, 1 atm)
  // Molar concentration of water vapor h (%) at 20°C, 50% RH ≈ 1.153%
  enum double T = 293.15;
  enum double T0 = 293.15;
  enum double h = 1.153;

  // Oxygen relaxation frequency f_rO (Hz)
  enum double frO = 24.0 + 4.04e4 * h * ((0.02 + h) / (0.391 + h));
  // Nitrogen relaxation frequency f_rN (Hz)
  enum double frN = 9.0 + 280.0 * h;

  const double f2 = freqHz * freqHz;
  const double termClassic = 1.84e-11;
  const double termO = 0.01275 * exp(-2239.1 / T) / (frO + f2 / frO);
  const double termN = 0.1068 * exp(-3352.0 / T) / (frN + f2 / frN);

  // alpha in dB/m
  const double alpha = 8.686 * f2 * (termClassic + termO + termN);
  return alpha;
}

/// Computes total air absorption attenuation in dB at `freqHz` over `distanceMeters`.
@nogc nothrow pure @safe
double iso9613AttenuationDb(double freqHz, double distanceMeters) {
  if (distanceMeters <= 0.0) return 0.0;
  // Scale psychoacoustically for musical mixing distances (up to ~18 m virtual hall)
  const double db = iso9613AirAbsorptionDbPerMeter(freqHz) * distanceMeters;
  return (db > 24.0) ? 24.0 : db;
}

// =============================================================================
// Compact @nogc Delay Line & Schroeder All-Pass Decorrelator
// =============================================================================

struct SpatialDelayLine {
  enum int SIZE = 4096; // Up to ~85 ms at 48 kHz (42 ms at 96 kHz)
  enum int MASK = SIZE - 1;

  float[SIZE] buf = 0.0f;
  int writeIdx = 0;

  @nogc nothrow pure @safe:

  void reset() {
    buf[] = 0.0f;
    writeIdx = 0;
  }

  void push(float x) {
    buf[writeIdx] = x;
    writeIdx = (writeIdx + 1) & MASK;
  }

  float read(int delaySamples) const {
    int d = delaySamples;
    if (d < 1) d = 1;
    if (d >= SIZE - 1) d = SIZE - 2;
    return buf[(writeIdx - d) & MASK];
  }
}

struct AllPassStage {
  enum int SIZE = 512;
  enum int MASK = SIZE - 1;

  float[SIZE] buf = 0.0f;
  int idx = 0;

  @nogc nothrow pure @safe:

  void reset() {
    buf[] = 0.0f;
    idx = 0;
  }

  float process(float x, int delaySamples, float g) {
    int d = delaySamples;
    if (d < 1) d = 1;
    if (d >= SIZE - 1) d = SIZE - 2;
    const float delayed = buf[(idx - d) & MASK];
    const float v = x - g * delayed;
    buf[idx] = v;
    idx = (idx + 1) & MASK;
    return delayed + g * v;
  }
}

// =============================================================================
// Per-Band Depth Spatial Processor
// =============================================================================

struct SpatialBandProcessor {
  // Band-isolation bandpass filter (splits target frequency region cleanly)
  BiquadCoeffs bpCoeffs;
  BiquadState bpStateL;
  BiquadState bpStateR;

  // ISO 9613-1 air-absorption damping filter on reflections/far signal
  BiquadCoeffs airLpCoeffs;
  BiquadState airStateL;
  BiquadState airStateR;

  // Wallach et al. (1949) Precedence-window stereo early-reflection delay lines
  SpatialDelayLine erDelayL;
  SpatialDelayLine erDelayR;

  // Blauert & Lindemann (1986) IACC interaural decorrelator (2 complementary all-passes per ear)
  AllPassStage apL1, apL2;
  AllPassStage apR1, apR2;

  // Fast/slow envelope for subtle upfront transient presence when depth < 0
  float fastEnv = 0.0f;
  float slowEnv = 0.0f;

  float lastFreq = -1.0f;
  float lastQ = -1.0f;
  float lastDepth = -999.0f;

  @nogc nothrow pure @safe:

  void reset() {
    bpStateL.reset();
    bpStateR.reset();
    airStateL.reset();
    airStateR.reset();
    erDelayL.reset();
    erDelayR.reset();
    apL1.reset();
    apL2.reset();
    apR1.reset();
    apR2.reset();
    fastEnv = 0.0f;
    slowEnv = 0.0f;
    lastFreq = -1.0f;
    lastQ = -1.0f;
    lastDepth = -999.0f;
  }

  /// Update filter coefficients when band freq, Q, or depth changes.
  void configure(float freq, float q, float depthPct, double sampleRate) {
    if (sampleRate <= 0.0) return;
    if (fabs(freq - lastFreq) > 0.1f || fabs(q - lastQ) > 0.01f) {
      double bpQ = q;
      if (bpQ < 0.45) bpQ = 0.45;
      if (bpQ > 6.0) bpQ = 6.0;
      bpCoeffs = designBandPass(freq, bpQ, sampleRate);
      lastFreq = freq;
      lastQ = q;
    }

    if (fabs(depthPct - lastDepth) > 0.25f) {
      // ISO 9613-1 air absorption low-pass cutoff drops smoothly with virtual distance
      const float dPos = (depthPct > 0.0f) ? (depthPct * 0.01f) : 0.0f;
      // 0% -> 18 kHz (transparent), 100% -> 2.8 kHz air-damped reflection field
      const double airCutoff = 18000.0 * pow(2800.0 / 18000.0, cast(double) dPos);
      airLpCoeffs = designFirstOrderLP(airCutoff, sampleRate);
      lastDepth = depthPct;
    }
  }

  /// Process one stereo sample in-place for a band with non-zero `depthPct` (-100..+100).
  /// - `depthPct > 0`: Push band deeper into space (ISO 9613-1 air absorption + Haas
  ///   precedence early reflections + Zahorik DRR shift + Blauert IACC spaciousness).
  /// - `depthPct < 0`: Pull band forward/closer (increased direct focus, subtle
  ///   transient presence, narrowed reflections).
  void processSample(
      ref double sL,
      ref double sR,
      float freq,
      float depthPct,
      double sampleRate) {
    if (fabs(depthPct) < 0.25f) return;

    // 1. Isolate target frequency band
    const double dryBandL = bpStateL.process(sL, bpCoeffs);
    const double dryBandR = bpStateR.process(sR, bpCoeffs);

    if (depthPct > 0.0f) {
      // --- PUSH BACK / DEEPER IN VIRTUAL SPACE ---
      const double dNorm = cast(double) depthPct * 0.01; // 0..1
      const double distMeters = dNorm * 16.0;            // 0..16 meters virtual distance

      // (a) ISO 9613-1 frequency-dependent air absorption at band center frequency
      const double airAttenDb = iso9613AttenuationDb(freq, distMeters * 2.5);
      const double airGain = pow(10.0, -airAttenDb / 20.0);

      // (b) Zahorik et al. (2005) Direct-to-Reverberant Ratio (DRR)
      // Direct band attenuates smoothly as distance increases; reflection energy rises
      const double directGain = (1.0 - 0.58 * dNorm) * airGain;
      const double reflGain = 0.62 * sqrt(dNorm);

      // (c) Wallach et al. (1949) Precedence-window stereo early reflections (6..35 ms)
      // Push air-damped band signal into stereo reflection delay lines
      const float dampedL = cast(float) airStateL.process(dryBandL, airLpCoeffs);
      const float dampedR = cast(float) airStateR.process(dryBandR, airLpCoeffs);
      erDelayL.push(dampedL);
      erDelayR.push(dampedR);

      const double srMs = sampleRate * 0.001;
      // Prime-spaced lateral early reflections inside Haas fusion window (7..34 ms)
      const float erL = 0.36f * erDelayL.read(cast(int)(7.3 * srMs))
                      - 0.28f * erDelayR.read(cast(int)(13.7 * srMs))
                      + 0.22f * erDelayL.read(cast(int)(21.1 * srMs))
                      - 0.16f * erDelayR.read(cast(int)(31.3 * srMs));
      const float erR = 0.36f * erDelayR.read(cast(int)(9.1 * srMs))
                      - 0.28f * erDelayL.read(cast(int)(16.3 * srMs))
                      + 0.22f * erDelayR.read(cast(int)(24.7 * srMs))
                      - 0.16f * erDelayL.read(cast(int)(34.9 * srMs));

      // (d) Blauert & Lindemann (1986) IACC Interaural Decorrelation (Auditory Spaciousness)
      // Complementary asymmetric Schroeder all-pass stages reduce L/R coherence smoothly
      const float gAp = cast(float)(0.45 * dNorm);
      float diffL = apL1.process(erL, cast(int)(2.9 * srMs), gAp);
      diffL = apL2.process(diffL, cast(int)(5.7 * srMs), -gAp * 0.85f);

      float diffR = apR1.process(erR, cast(int)(3.7 * srMs), -gAp);
      diffR = apR2.process(diffR, cast(int)(6.8 * srMs), gAp * 0.85f);

      const double wetBandL = dryBandL * directGain + cast(double) diffL * reflGain;
      const double wetBandR = dryBandR * directGain + cast(double) diffR * reflGain;

      // Parallel band replacement: preserves untouched spectrum outside this band!
      sL += (wetBandL - dryBandL);
      sR += (wetBandR - dryBandR);
    } else {
      // --- PULL FORWARD / CLOSER & MORE INTIMATE ---
      const double cNorm = cast(double)(-depthPct) * 0.01; // 0..1

      // Track transient punch in this band (closer sounds have crisper, drier transients)
      const float mag = cast(float)(0.5 * (fabs(dryBandL) + fabs(dryBandR)));
      fastEnv = (mag > fastEnv) ? (0.35f * mag + 0.65f * fastEnv) : (0.04f * mag + 0.96f * fastEnv);
      slowEnv = 0.004f * mag + 0.996f * slowEnv;
      float trans = (fastEnv - slowEnv) / (slowEnv + 0.015f);
      if (trans < 0.0f) trans = 0.0f;
      if (trans > 1.0f) trans = 1.0f;

      // Focus band toward center (increases IACC / directness per Blauert 1986) + subtle transient lift
      const double mid = 0.5 * (dryBandL + dryBandR);
      const double side = 0.5 * (dryBandL - dryBandR);
      const double focusedSide = side * (1.0 - 0.45 * cNorm);
      const double presenceGain = 1.0 + cNorm * (0.18 + 0.35 * cast(double) trans);

      const double wetBandL = (mid + focusedSide) * presenceGain;
      const double wetBandR = (mid - focusedSide) * presenceGain;

      sL += (wetBandL - dryBandL);
      sR += (wetBandR - dryBandR);
    }
  }
}

// =============================================================================
// Unit Tests
// =============================================================================

unittest {
  // 1. ISO 9613-1 air absorption increases dramatically with frequency
  const double a100 = iso9613AirAbsorptionDbPerMeter(100.0);
  const double a1k  = iso9613AirAbsorptionDbPerMeter(1000.0);
  const double a10k = iso9613AirAbsorptionDbPerMeter(10000.0);
  assert(a100 < a1k && a1k < a10k, "ISO 9613-1 air absorption must rise with frequency");
  assert(a10k > 0.08 && a10k < 0.35, "ISO 9613-1 at 10 kHz (20C, 50% RH) is ~0.13-0.16 dB/m");

  // 2. SpatialBandProcessor creates interaural decorrelation (L != R) on a mono impulse when depth > 0
  SpatialBandProcessor sp;
  sp.configure(2000.0f, 1.0f, 80.0f, 48000.0);
  double maxDiffLR = 0.0;
  foreach (n; 0 .. 2400) {
    double l = (n == 0) ? 1.0 : 0.0;
    double r = l;
    sp.processSample(l, r, 2000.0f, 80.0f, 48000.0);
    const double diff = fabs(l - r);
    if (diff > maxDiffLR) maxDiffLR = diff;
  }
  assert(maxDiffLR > 0.01, "Positive Depth must generate decorrelated stereo Haas/IACC reflections");

  // 3. Depth == 0% is an exact bit-identical pass-through
  SpatialBandProcessor spZero;
  double zL = 0.42, zR = -0.31;
  spZero.processSample(zL, zR, 1000.0f, 0.0f, 48000.0);
  assert(zL == 0.42 && zR == -0.31);
}
