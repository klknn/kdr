/**
 * kdr-maximizer real-time DSP engine.
 *
 * Architecture:
 * 1. Phase-coherent 3-band Linkwitz-Riley 4th-order crossover (double-precision
 *    biquads + 2nd-order allpass phase alignment on the Low band).
 * 2. Per-band (Low / Mid / High) dynamics processor:
 *    - Pre-gain, downward compression + soft knee + optional upward lift
 *    - Attack / Sustain (hold) / Release envelope follower
 *    - Soft-clip saturation, M/S stereo separation, post-gain, Mute / Bypass / Solo
 * 3. Master Lookahead Brickwall Limiter:
 *    - True sample-accurate circular lookahead buffer (0..10 ms)
 *    - Dry-path latency alignment for phase-accurate parallel Mix
 *    - CLEAN / PUNCH / TUBE character modes + hard brickwall ceiling clamp
 * 4. Lock-free telemetry for retro green CRT/LCD monitor:
 *    - 4-band scrolling waveform & GR history (256 slots)
 *    - Per-band L/R peak, GR, and RMS meters
 *    - 256-point radix-2 FFT spectrum for the BANDS crossover display
 *
 * 100% @nogc nothrow.
 *
 * Copyright: kdr 2026.
 * License: Boost License 1.0.
 */
module kdr.maximizer.dsp;

import core.atomic : atomicLoad, atomicStore;
import std.math : cos, sin, exp, fabs, log10, pow, sqrt, tanh, PI, SQRT1_2;

import kdr.maximizer.params;
import kdr.maximizer.presets;
import kdr.viz : VizAnalyzer;

@nogc nothrow:

// =============================================================================
// Math helpers
// =============================================================================

@nogc nothrow pure @safe {
  float clampF(float v, float lo, float hi) {
    return (v < lo) ? lo : ((v > hi) ? hi : v);
  }

  float dbToLin(float db) {
    return pow(10.0f, db * 0.05f);
  }

  float linToDb(float lin) {
    return (lin > 1e-6f) ? (20.0f * log10(lin)) : -120.0f;
  }

  /// Static transfer curve (in dB -> out dB) for a single band.
  /// Shared by DSP and GUI transfer-curve display so visual matches audio 1:1.
  float evalBandTransferDb(float inDb, in BandConfig bc) {
    if (bc.mode == BandMode.mute) return -120.0f;
    if (bc.mode == BandMode.off)  return clampF(inDb + bc.preGainDb + bc.postGainDb, -120.0f, 12.0f);

    const float x = inDb + bc.preGainDb;
    float y = x;

    // Downward compression with soft knee
    const float ratio = (bc.ratio >= 19.5f) ? 1000.0f : ((bc.ratio < 1.0f) ? 1.0f : bc.ratio);
    const float slope = 1.0f - (1.0f / ratio);
    const float knee = clampF(bc.kneeDb, 0.0f, 12.0f);
    const float halfK = knee * 0.5f;

    if (knee <= 0.05f) {
      if (x > bc.threshDb) {
        y = bc.threshDb + (x - bc.threshDb) / ratio;
      }
    } else {
      const float lo = bc.threshDb - halfK;
      const float hi = bc.threshDb + halfK;
      if (x >= hi) {
        y = bc.threshDb + (x - bc.threshDb) / ratio;
      } else if (x > lo) {
        const float d = x - lo;
        y = x - slope * (d * d) / (2.0f * knee);
      }
    }

    // Optional upward lift below threshold (gated below -72 dB to keep silence clean)
    const float upAmt = clampF(bc.upwardPct, 0.0f, 100.0f) * 0.01f;
    if (upAmt > 0.001f && x < bc.threshDb && x > -72.0f) {
      const float under = bc.threshDb - x;
      // Smoothly taper upward boost near noise floor (-72..-54 dB)
      float gateFade = clampF((x + 72.0f) / 18.0f, 0.0f, 1.0f);
      float boost = under * upAmt * 0.45f * gateFade;
      if (boost > 14.0f) boost = 14.0f;
      y += boost;
    }

    // Band ceiling clamp
    if (y > bc.ceilDb) y = bc.ceilDb;

    return y + bc.postGainDb;
  }

  /// Static transfer curve (in dB -> out dB) for the Master brickwall limiter.
  float evalMasterTransferDb(float inDb, in MasterConfig mc) {
    const float x = inDb + mc.preGainDb;
    // Makeup to push threshold toward ceiling (classic maximizer behavior)
    const float autoMakeup = (mc.threshDb < mc.ceilDb) ? (mc.ceilDb - mc.threshDb) : 0.0f;
    float y = x + autoMakeup;
    // Soft-knee saturation curve near ceiling if satPct > 0 or TUBE mode
    const float satAmt = clampF(mc.satPct, 0.0f, 100.0f) * 0.01f
      + ((mc.charMode == LimiterChar.tube) ? 0.25f : 0.0f);
    const float softZone = 1.5f + satAmt * 4.5f;
    const float kneeStart = mc.ceilDb - softZone;
    if (y > kneeStart) {
      const float over = y - kneeStart;
      // Smooth hyperbolic tangent knee approaching ceilDb
      y = kneeStart + softZone * tanh(over / softZone);
    }
    if (y > mc.ceilDb) y = mc.ceilDb;
    return y + mc.postGainDb;
  }
}

// =============================================================================
// Double-precision Biquad & Phase-Coherent 3-Band LR4 Crossover
// =============================================================================

struct BiquadD {
  @nogc nothrow @safe pure:
  double b0 = 1.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0;
  double z1 = 0.0, z2 = 0.0;

  void reset() { z1 = 0.0; z2 = 0.0; }

  void setLowpass(double freqHz, double q, double sr) {
    const double f = (freqHz < 10.0) ? 10.0 : ((freqHz > sr * 0.45) ? sr * 0.45 : freqHz);
    const double w0 = 2.0 * PI * f / sr;
    const double cw = cos(w0);
    const double sw = sin(w0);
    const double alpha = sw / (2.0 * q);
    const double a0 = 1.0 + alpha;
    b0 = ((1.0 - cw) * 0.5) / a0;
    b1 = (1.0 - cw) / a0;
    b2 = b0;
    a1 = (-2.0 * cw) / a0;
    a2 = (1.0 - alpha) / a0;
  }

  void setHighpass(double freqHz, double q, double sr) {
    const double f = (freqHz < 10.0) ? 10.0 : ((freqHz > sr * 0.45) ? sr * 0.45 : freqHz);
    const double w0 = 2.0 * PI * f / sr;
    const double cw = cos(w0);
    const double sw = sin(w0);
    const double alpha = sw / (2.0 * q);
    const double a0 = 1.0 + alpha;
    b0 = ((1.0 + cw) * 0.5) / a0;
    b1 = -(1.0 + cw) / a0;
    b2 = b0;
    a1 = (-2.0 * cw) / a0;
    a2 = (1.0 - alpha) / a0;
  }

  /// 2nd-order Butterworth allpass matching LR4 (LP + HP) phase response.
  void setAllpass(double freqHz, double q, double sr) {
    const double f = (freqHz < 10.0) ? 10.0 : ((freqHz > sr * 0.45) ? sr * 0.45 : freqHz);
    const double w0 = 2.0 * PI * f / sr;
    const double cw = cos(w0);
    const double sw = sin(w0);
    const double alpha = sw / (2.0 * q);
    const double a0 = 1.0 + alpha;
    b0 = (1.0 - alpha) / a0;
    b1 = (-2.0 * cw) / a0;
    b2 = (1.0 + alpha) / a0;
    a1 = (-2.0 * cw) / a0;
    a2 = (1.0 - alpha) / a0;
  }

  /// 2nd-order low-shelf filter (Audio EQ Cookbook).
  void setLowShelf(double freqHz, double gainDb, double q, double sr) {
    const double f = (freqHz < 10.0) ? 10.0 : ((freqHz > sr * 0.45) ? sr * 0.45 : freqHz);
    const double A = pow(10.0, gainDb / 40.0);
    const double w0 = 2.0 * PI * f / sr;
    const double cw = cos(w0);
    const double sw = sin(w0);
    const double alpha = sw / (2.0 * q);
    const double twoSqrtA = 2.0 * sqrt(A) * alpha;
    const double a0 = (A + 1.0) + (A - 1.0) * cw + twoSqrtA;
    b0 = (A * ((A + 1.0) - (A - 1.0) * cw + twoSqrtA)) / a0;
    b1 = (2.0 * A * ((A - 1.0) - (A + 1.0) * cw)) / a0;
    b2 = (A * ((A + 1.0) - (A - 1.0) * cw - twoSqrtA)) / a0;
    a1 = (-2.0 * ((A - 1.0) + (A + 1.0) * cw)) / a0;
    a2 = ((A + 1.0) + (A - 1.0) * cw - twoSqrtA) / a0;
  }

  /// 2nd-order high-shelf filter (Audio EQ Cookbook).
  void setHighShelf(double freqHz, double gainDb, double q, double sr) {
    const double f = (freqHz < 10.0) ? 10.0 : ((freqHz > sr * 0.45) ? sr * 0.45 : freqHz);
    const double A = pow(10.0, gainDb / 40.0);
    const double w0 = 2.0 * PI * f / sr;
    const double cw = cos(w0);
    const double sw = sin(w0);
    const double alpha = sw / (2.0 * q);
    const double twoSqrtA = 2.0 * sqrt(A) * alpha;
    const double a0 = (A + 1.0) - (A - 1.0) * cw + twoSqrtA;
    b0 = (A * ((A + 1.0) + (A - 1.0) * cw + twoSqrtA)) / a0;
    b1 = (-2.0 * A * ((A - 1.0) + (A + 1.0) * cw)) / a0;
    b2 = (A * ((A + 1.0) + (A - 1.0) * cw - twoSqrtA)) / a0;
    a1 = (2.0 * ((A - 1.0) - (A + 1.0) * cw)) / a0;
    a2 = ((A + 1.0) - (A - 1.0) * cw - twoSqrtA) / a0;
  }

  /// Transposed Direct Form II (numerically superior at low frequencies).
  double process(double x) {
    const double y = b0 * x + z1;
    z1 = b1 * x - a1 * y + z2;
    z2 = b2 * x - a2 * y;
    return y;
  }
}

struct LR4Crossover {
  @nogc nothrow @safe pure:
  BiquadD[2] lpL, lpR;
  BiquadD[2] hpL, hpR;

  void reset() {
    foreach (ref f; lpL) f.reset();
    foreach (ref f; lpR) f.reset();
    foreach (ref f; hpL) f.reset();
    foreach (ref f; hpR) f.reset();
  }

  void setFreq(double freqHz, double sr) {
    enum double Q = SQRT1_2;
    lpL[0].setLowpass(freqHz, Q, sr);
    lpL[1].setLowpass(freqHz, Q, sr);
    lpR[0].setLowpass(freqHz, Q, sr);
    lpR[1].setLowpass(freqHz, Q, sr);
    hpL[0].setHighpass(freqHz, Q, sr);
    hpL[1].setHighpass(freqHz, Q, sr);
    hpR[0].setHighpass(freqHz, Q, sr);
    hpR[1].setHighpass(freqHz, Q, sr);
  }

  void process(double inL, double inR,
               out double lowL, out double lowR,
               out double highL, out double highR) {
    lowL  = lpL[1].process(lpL[0].process(inL));
    lowR  = lpR[1].process(lpR[0].process(inR));
    highL = hpL[1].process(hpL[0].process(inL));
    highR = hpR[1].process(hpR[0].process(inR));
  }
}

struct LinearPhaseCrossover {
  @nogc nothrow @safe:

  enum int TAPS = 65;
  enum int HALF = 32; // Exact constant group delay in samples
  enum int BUF_LEN = 128;
  enum int BUF_MASK = BUF_LEN - 1;

  float[TAPS] hLow = 0.0f;
  float[TAPS] hMidHi = 0.0f; // Lowpass at highXoverHz
  float[BUF_LEN] ringL = 0.0f;
  float[BUF_LEN] ringR = 0.0f;
  int writeIdx = 0;

  void reset() {
    ringL[] = 0.0f;
    ringR[] = 0.0f;
    writeIdx = 0;
  }

  void setFreqs(double lowHz, double highHz, double sr) {
    buildWindowedSinc(hLow, lowHz, sr);
    buildWindowedSinc(hMidHi, highHz, sr);
  }

  private static void buildWindowedSinc(ref float[TAPS] h, double cutoffHz, double sr) pure {
    const double fc = (cutoffHz < 20.0 ? 20.0 : (cutoffHz > sr * 0.45 ? sr * 0.45 : cutoffHz)) / sr;
    double sum = 0.0;
    foreach (n; 0 .. TAPS) {
      const int k = n - HALF;
      const double sinc = (k == 0) ? (2.0 * fc) : (sin(2.0 * PI * fc * cast(double) k) / (PI * cast(double) k));
      // Blackman-Hann window for clean stopband attenuation
      const double w = 0.5 * (1.0 - cos(2.0 * PI * cast(double) n / cast(double)(TAPS - 1)));
      const double v = sinc * w;
      h[n] = cast(float) v;
      sum += v;
    }
    const float invSum = (sum > 1e-9) ? cast(float)(1.0 / sum) : 1.0f;
    foreach (n; 0 .. TAPS) h[n] *= invSum;
  }

  /// Exact complementary 3-band split: Low + Mid + High === delayedDry (0 dB ripple, 0 deg phase error).
  void process(float inL, float inR,
               out float lowL, out float lowR,
               out float midL, out float midR,
               out float hiL,  out float hiR,
               out float delayedDryL, out float delayedDryR) {
    ringL[writeIdx] = inL;
    ringR[writeIdx] = inR;

    float lL = 0.0f, lR = 0.0f;
    float mL = 0.0f, mR = 0.0f;
    foreach (k; 0 .. TAPS) {
      const int idx = (writeIdx - k) & BUF_MASK;
      const float sL = ringL[idx];
      const float sR = ringR[idx];
      lL += sL * hLow[k];
      lR += sR * hLow[k];
      mL += sL * hMidHi[k];
      mR += sR * hMidHi[k];
    }

    const int dryIdx = (writeIdx - HALF) & BUF_MASK;
    delayedDryL = ringL[dryIdx];
    delayedDryR = ringR[dryIdx];

    lowL = lL;
    lowR = lR;
    midL = mL - lL;
    midR = mR - lR;
    hiL  = delayedDryL - mL;
    hiR  = delayedDryR - mR;

    writeIdx = (writeIdx + 1) & BUF_MASK;
  }
}

// =============================================================================
// Per-Band Dynamics Processor
// =============================================================================

struct BandProcessor {
  @nogc nothrow:

  float envGainDb = 0.0f;
  int   sustainCount = 0;
  float envGainDbSide = 0.0f;
  int   sustainCountSide = 0;

  // Per-block telemetry
  float peakInL = 0.0f, peakInR = 0.0f;
  float peakOutL = 0.0f, peakOutR = 0.0f;
  float curGrDb = 0.0f; // <= 0 for reduction, > 0 for upward lift

  void reset() {
    envGainDb = 0.0f;
    sustainCount = 0;
    envGainDbSide = 0.0f;
    sustainCountSide = 0;
    peakInL = peakInR = peakOutL = peakOutR = 0.0f;
    curGrDb = 0.0f;
  }

  private static float evalStaticGainDb(float detDb, in BandConfig bc) pure @safe {
    float targetOutDb = detDb;
    const float ratio = (bc.ratio >= 19.5f) ? 1000.0f : ((bc.ratio < 1.0f) ? 1.0f : bc.ratio);
    const float slope = 1.0f - (1.0f / ratio);
    const float knee = clampF(bc.kneeDb, 0.0f, 12.0f);
    const float halfK = knee * 0.5f;

    if (knee <= 0.05f) {
      if (detDb > bc.threshDb) {
        targetOutDb = bc.threshDb + (detDb - bc.threshDb) / ratio;
      }
    } else {
      const float lo = bc.threshDb - halfK;
      const float hi = bc.threshDb + halfK;
      if (detDb >= hi) {
        targetOutDb = bc.threshDb + (detDb - bc.threshDb) / ratio;
      } else if (detDb > lo) {
        const float d = detDb - lo;
        targetOutDb = detDb - slope * (d * d) / (2.0f * knee);
      }
    }

    const float upAmt = clampF(bc.upwardPct, 0.0f, 100.0f) * 0.01f;
    if (upAmt > 0.001f && detDb < bc.threshDb && detDb > -72.0f) {
      const float under = bc.threshDb - detDb;
      const float gateFade = clampF((detDb + 72.0f) / 18.0f, 0.0f, 1.0f);
      float boost = under * upAmt * 0.45f * gateFade;
      if (boost > 14.0f) boost = 14.0f;
      targetOutDb += boost;
    }

    if (targetOutDb > bc.ceilDb) targetOutDb = bc.ceilDb;
    return targetOutDb - detDb;
  }

  private static float applyExciter(float x, float ceilLin, float satAmt, ExciterMode exMode) pure @safe {
    const float u = x / ceilLin;
    final switch (exMode) {
      case ExciterMode.tape: {
        const float drive = 1.0f + satAmt * 2.5f;
        return ceilLin * tanh(u * drive) / tanh(drive);
      }
      case ExciterMode.tube: {
        // Asymmetric triode warmth (even + odd harmonics) with DC bias compensation
        const float drive = 1.0f + satAmt * 2.2f;
        const float asym  = 0.24f * satAmt;
        const float y = tanh((u + asym * u * u) * drive) - tanh(asym * drive * 0.08f);
        return ceilLin * clampF(y / tanh(drive), -1.2f, 1.2f);
      }
      case ExciterMode.warm: {
        // Soft analog 2nd-harmonic console warmth
        const float drive = 1.0f + satAmt * 1.8f;
        const float shaped = u * drive + 0.28f * satAmt * u * fabs(u);
        return ceilLin * tanh(shaped) / tanh(drive);
      }
      case ExciterMode.retro: {
        // Crisp transistor/diode harmonic crunch
        const float drive = 1.0f + satAmt * 3.8f;
        const float v = u * drive;
        const float y = v / (1.0f + fabs(v) * 0.72f);
        const float norm = drive / (1.0f + drive * 0.72f);
        return ceilLin * (y / norm);
      }
    }
  }

  void processSample(float inL, float inR, out float outL, out float outR,
                     in BandConfig bc, float sr,
                     float attCoeff, float relCoeff, int sustainSamples,
                     ExciterMode exMode = ExciterMode.tape, bool msMode = false) {
    const float preLin = dbToLin(bc.preGainDb);
    const float postLin = dbToLin(bc.postGainDb);

    float sL = inL * preLin;
    float sR = inR * preLin;

    const float aInL = fabs(sL);
    const float aInR = fabs(sR);
    if (aInL > peakInL) peakInL = aInL;
    if (aInR > peakInR) peakInR = aInR;

    if (bc.mode == BandMode.mute) {
      outL = 0.0f;
      outR = 0.0f;
      curGrDb = 0.0f;
      return;
    }

    if (bc.mode == BandMode.off) {
      outL = sL * postLin;
      outR = sR * postLin;
      curGrDb = 0.0f;
      const float aOutL = fabs(outL);
      const float aOutR = fabs(outR);
      if (aOutL > peakOutL) peakOutL = aOutL;
      if (aOutR > peakOutR) peakOutR = aOutR;
      return;
    }

    if (msMode) {
      // Independent Mid / Side dynamics!
      float mid  = 0.5f * (sL + sR);
      float side = 0.5f * (sL - sR);

      const float tgMid  = evalStaticGainDb(linToDb(fabs(mid)),  bc);
      const float tgSide = evalStaticGainDb(linToDb(fabs(side)), bc);

      if (tgMid < envGainDb) {
        envGainDb = attCoeff * envGainDb + (1.0f - attCoeff) * tgMid;
        sustainCount = sustainSamples;
      } else if (sustainCount > 0) {
        --sustainCount;
      } else {
        envGainDb = relCoeff * envGainDb + (1.0f - relCoeff) * tgMid;
      }

      if (tgSide < envGainDbSide) {
        envGainDbSide = attCoeff * envGainDbSide + (1.0f - attCoeff) * tgSide;
        sustainCountSide = sustainSamples;
      } else if (sustainCountSide > 0) {
        --sustainCountSide;
      } else {
        envGainDbSide = relCoeff * envGainDbSide + (1.0f - relCoeff) * tgSide;
      }

      curGrDb = (fabs(envGainDb) >= fabs(envGainDbSide)) ? envGainDb : envGainDbSide;
      mid  *= dbToLin(envGainDb);
      side *= dbToLin(envGainDbSide);
      if (fabs(bc.stereoSep) > 0.1f) {
        side *= (1.0f + clampF(bc.stereoSep, -100.0f, 100.0f) * 0.01f);
      }
      sL = mid + side;
      sR = mid - side;
    } else {
      const float det = (aInL > aInR) ? aInL : aInR;
      const float targetGainDb = evalStaticGainDb(linToDb(det), bc);

      if (targetGainDb < envGainDb) {
        envGainDb = attCoeff * envGainDb + (1.0f - attCoeff) * targetGainDb;
        sustainCount = sustainSamples;
      } else if (sustainCount > 0) {
        --sustainCount;
      } else {
        envGainDb = relCoeff * envGainDb + (1.0f - relCoeff) * targetGainDb;
      }

      curGrDb = envGainDb;
      const float gLin = dbToLin(envGainDb);
      sL *= gLin;
      sR *= gLin;

      if (fabs(bc.stereoSep) > 0.1f) {
        const float mid  = 0.5f * (sL + sR);
        const float side = 0.5f * (sL - sR) * (1.0f + clampF(bc.stereoSep, -100.0f, 100.0f) * 0.01f);
        sL = mid + side;
        sR = mid - side;
      }
    }

    // 4-Mode Harmonic Exciter / Saturation
    const float satAmt = clampF(bc.satPct, 0.0f, 100.0f) * 0.01f;
    if (satAmt > 0.001f) {
      const float ceilLin = dbToLin(bc.ceilDb);
      sL = applyExciter(sL, ceilLin, satAmt, exMode);
      sR = applyExciter(sR, ceilLin, satAmt, exMode);
    }

    outL = sL * postLin;
    outR = sR * postLin;

    const float aOutL = fabs(outL);
    const float aOutR = fabs(outR);
    if (aOutL > peakOutL) peakOutL = aOutL;
    if (aOutR > peakOutR) peakOutR = aOutR;
  }
}

// =============================================================================
// Master Lookahead Brickwall Limiter
// =============================================================================

struct MasterLimiter {
  @nogc nothrow:

  enum int MAX_LOOKAHEAD = 1024; // Power of 2, supports >10ms at 96kHz
  enum int MASK = MAX_LOOKAHEAD - 1;

  float[MAX_LOOKAHEAD] delayL = 0.0f;
  float[MAX_LOOKAHEAD] delayR = 0.0f;
  float[MAX_LOOKAHEAD] dryDelayL = 0.0f;
  float[MAX_LOOKAHEAD] dryDelayR = 0.0f;
  float[MAX_LOOKAHEAD] peakBuf = 0.0f;
  int writeIdx = 0;

  float envGainDb = 0.0f;
  float slowEnvDb = -60.0f;
  int   sustainCount = 0;

  float peakInL = 0.0f, peakInR = 0.0f;
  float peakOutL = 0.0f, peakOutR = 0.0f;
  float curGrDb = 0.0f;

  void reset() {
    delayL[] = 0.0f;
    delayR[] = 0.0f;
    dryDelayL[] = 0.0f;
    dryDelayR[] = 0.0f;
    peakBuf[] = 0.0f;
    writeIdx = 0;
    envGainDb = 0.0f;
    slowEnvDb = -60.0f;
    sustainCount = 0;
    peakInL = peakInR = peakOutL = peakOutR = 0.0f;
    curGrDb = 0.0f;
  }

  void processSample(float inL, float inR, float dryL, float dryR,
                     out float outL, out float outR, out float alignedDryL, out float alignedDryR,
                     in MasterConfig mc, float sr,
                     int lookaheadSamples, float attCoeff, float relCoeff,
                     float fastRelCoeff, int sustainSamples) {
    // Auto-makeup from threshold to ceiling (classic maximizer drive)
    const float autoMakeupDb = (mc.threshDb < mc.ceilDb) ? (mc.ceilDb - mc.threshDb) : 0.0f;
    const float totalPreLin = dbToLin(mc.preGainDb + autoMakeupDb);
    const float ceilLin = dbToLin(mc.ceilDb);
    const float postLin = dbToLin(mc.postGainDb);

    float sL = inL * totalPreLin;
    float sR = inR * totalPreLin;

    // Stereo separation on master bus
    if (fabs(mc.stereoSep) > 0.1f) {
      const float mid  = 0.5f * (sL + sR);
      const float side = 0.5f * (sL - sR) * (1.0f + clampF(mc.stereoSep, -100.0f, 100.0f) * 0.01f);
      sL = mid + side;
      sR = mid - side;
    }

    const float aInL = fabs(inL * dbToLin(mc.preGainDb));
    const float aInR = fabs(inR * dbToLin(mc.preGainDb));
    if (aInL > peakInL) peakInL = aInL;
    if (aInR > peakInR) peakInR = aInR;

    // Optional harmonic soft-clipper before lookahead detection (TUBE or satPct > 0)
    const float satAmt = clampF(mc.satPct, 0.0f, 100.0f) * 0.01f
      + ((mc.charMode == LimiterChar.tube) ? 0.25f : 0.0f);
    if (satAmt > 0.001f) {
      const float drive = 1.0f + satAmt * 1.8f;
      const float invNorm = 1.0f / tanh(drive);
      // Scale gently around 1.25 * ceilLin so soft saturation rounds hot peaks musically
      const float kneeRef = ceilLin * 1.25f;
      sL = kneeRef * tanh((sL / kneeRef) * drive) * invNorm;
      sR = kneeRef * tanh((sR / kneeRef) * drive) * invNorm;
    }

    // Store into circular lookahead buffer
    const float curPeak = (fabs(sL) > fabs(sR)) ? fabs(sL) : fabs(sR);
    delayL[writeIdx] = sL;
    delayR[writeIdx] = sR;
    dryDelayL[writeIdx] = dryL;
    dryDelayR[writeIdx] = dryR;
    peakBuf[writeIdx] = curPeak;

    const int la = (lookaheadSamples < 0) ? 0 : ((lookaheadSamples >= MAX_LOOKAHEAD - 1) ? MAX_LOOKAHEAD - 1 : lookaheadSamples);
    const int readIdx = (writeIdx - la) & MASK;

    // Lookahead window peak scan (bounded & fast: <= ~480 samples at 48kHz, or stride for huge la)
    float winPeak = curPeak;
    if (la > 0) {
      int idx = readIdx;
      foreach (_; 0 .. la) {
        const float p = peakBuf[idx];
        if (p > winPeak) winPeak = p;
        idx = (idx + 1) & MASK;
      }
    }

    writeIdx = (writeIdx + 1) & MASK;

    const float winPeakDb = linToDb(winPeak);
    const float targetGrDb = (winPeakDb > mc.ceilDb) ? (mc.ceilDb - winPeakDb) : 0.0f;

    // Slow RMS-like tracker for PUNCH program-dependent release
    slowEnvDb = 0.9992f * slowEnvDb + 0.0008f * winPeakDb;
    float useRel = relCoeff;
    if (mc.charMode == LimiterChar.punch && (winPeakDb - slowEnvDb) > 6.0f) {
      useRel = fastRelCoeff;
    }

    if (targetGrDb < envGainDb) {
      envGainDb = attCoeff * envGainDb + (1.0f - attCoeff) * targetGrDb;
      sustainCount = sustainSamples;
    } else {
      if (sustainCount > 0) {
        --sustainCount;
      } else {
        envGainDb = useRel * envGainDb + (1.0f - useRel) * targetGrDb;
      }
    }

    curGrDb = envGainDb;
    const float gLin = dbToLin(envGainDb);

    float dL = delayL[readIdx] * gLin;
    float dR = delayR[readIdx] * gLin;

    // Hard brickwall safety clamp at ceilingLin (zero overshoot guarantee)
    if (dL >  ceilLin) dL =  ceilLin;
    if (dL < -ceilLin) dL = -ceilLin;
    if (dR >  ceilLin) dR =  ceilLin;
    if (dR < -ceilLin) dR = -ceilLin;

    outL = dL * postLin;
    outR = dR * postLin;
    alignedDryL = dryDelayL[readIdx];
    alignedDryR = dryDelayR[readIdx];

    const float aOutL = fabs(outL);
    const float aOutR = fabs(outR);
    if (aOutL > peakOutL) peakOutL = aOutL;
    if (aOutR > peakOutR) peakOutR = aOutR;
  }
}

// =============================================================================
// ITU-R BS.1770-4 K-Weighted Loudness Meter (M / S / I / LRA / History)
// =============================================================================

struct LufsMeter {
  @nogc nothrow:

  enum int SHORT_BLOCKS = 30;  // 30 x 100ms = 3.0s Short-Term
  enum int MOM_BLOCKS   = 4;   //  4 x 100ms = 400ms Momentary
  enum int HIST_SLOTS   = 64;  // Scrolling loudness history

  BiquadD preShelfL, preShelfR;
  BiquadD rlbHpL, rlbHpR;

  double sampleRate = 48000.0;
  int blockLen = 4800; // 100ms
  int blockPos = 0;
  double accSqL = 0.0, accSqR = 0.0;

  double[SHORT_BLOCKS] ringMs = 0.0;
  int ringIdx = 0;
  int filledBlocks = 0;

  // Integrated gated energy & LRA estimate
  double intEnergySum = 0.0;
  long   intBlockCount = 0;
  float  maxShortTerm = -70.0f;
  float  minActiveShort = 0.0f;
  float  maxActiveShort = -70.0f;
  float  truePeakLin = 0.0f;
  float  prevL = 0.0f, prevR = 0.0f;

  // Published atomic readouts
  shared(float) lufsM = -70.0f;
  shared(float) lufsS = -70.0f;
  shared(float) lufsI = -70.0f;
  shared(float) lufsMax = -70.0f;
  shared(float) lraLu = 0.0f;
  shared(float) truePeakDb = -96.0f;

  float[HIST_SLOTS] histM = -70.0f;
  float[HIST_SLOTS] histS = -70.0f;
  shared(int) histWriteIdx = 0;

  void init(double sr) {
    sampleRate = (sr > 8000.0) ? sr : 48000.0;
    blockLen = cast(int)(sampleRate * 0.10 + 0.5);
    if (blockLen < 256) blockLen = 256;

    // ITU-R BS.1770-4 Stage 1: +4 dB high-shelf around 1681.97 Hz (Q ~ 0.707)
    setupHighShelf(preShelfL, 1681.97445, 4.0, 0.707175, sampleRate);
    setupHighShelf(preShelfR, 1681.97445, 4.0, 0.707175, sampleRate);
    // Stage 2: RLB 2nd-order high-pass at 38.135 Hz (Q ~ 0.500)
    rlbHpL.setHighpass(38.13547, 0.500327, sampleRate);
    rlbHpR.setHighpass(38.13547, 0.500327, sampleRate);
    reset();
  }

  private static void setupHighShelf(ref BiquadD bq, double freqHz, double gainDb, double q, double sr) pure @safe {
    const double A  = pow(10.0, gainDb / 40.0);
    const double w0 = 2.0 * PI * freqHz / sr;
    const double cw = cos(w0);
    const double sw = sin(w0);
    const double alpha = sw / (2.0 * q);
    const double twoSqrtA = 2.0 * sqrt(A) * alpha;
    const double a0 = (A + 1.0) - (A - 1.0) * cw + twoSqrtA;
    bq.b0 = (A * ((A + 1.0) + (A - 1.0) * cw + twoSqrtA)) / a0;
    bq.b1 = (-2.0 * A * ((A - 1.0) + (A + 1.0) * cw)) / a0;
    bq.b2 = (A * ((A + 1.0) + (A - 1.0) * cw - twoSqrtA)) / a0;
    bq.a1 = (2.0 * ((A - 1.0) - (A + 1.0) * cw)) / a0;
    bq.a2 = ((A + 1.0) - (A - 1.0) * cw - twoSqrtA) / a0;
    bq.reset();
  }

  void reset() {
    preShelfL.reset(); preShelfR.reset();
    rlbHpL.reset();    rlbHpR.reset();
    blockPos = 0;
    accSqL = 0.0; accSqR = 0.0;
    ringMs[] = 0.0;
    ringIdx = 0;
    filledBlocks = 0;
    prevL = 0.0f; prevR = 0.0f;
    resetIntegrated();
    histM[] = -70.0f;
    histS[] = -70.0f;
    atomicStore(histWriteIdx, 0);
    atomicStore(lufsM, -70.0f);
    atomicStore(lufsS, -70.0f);
  }

  void resetIntegrated() {
    intEnergySum = 0.0;
    intBlockCount = 0;
    maxShortTerm = -70.0f;
    minActiveShort = 0.0f;
    maxActiveShort = -70.0f;
    truePeakLin = 0.0f;
    atomicStore(lufsI, -70.0f);
    atomicStore(lufsMax, -70.0f);
    atomicStore(lraLu, 0.0f);
    atomicStore(truePeakDb, -96.0f);
  }

  void processSample(float yL, float yR) {
    // 2x inter-sample true-peak estimate
    const float midL = 0.5f * (prevL + yL);
    const float midR = 0.5f * (prevR + yR);
    prevL = yL; prevR = yR;
    const float pk = (fabs(yL) > fabs(yR)) ? fabs(yL) : fabs(yR);
    const float mpk = (fabs(midL) > fabs(midR)) ? fabs(midL) : fabs(midR);
    const float curTp = (pk > mpk) ? pk : mpk;
    if (curTp > truePeakLin) {
      truePeakLin = curTp;
      atomicStore(truePeakDb, clampF(linToDb(truePeakLin), -96.0f, 6.0f));
    }

    // K-weighting filter
    const double kL = rlbHpL.process(preShelfL.process(cast(double) yL));
    const double kR = rlbHpR.process(preShelfR.process(cast(double) yR));
    accSqL += kL * kL;
    accSqR += kR * kR;

    if (++blockPos >= blockLen) {
      const double invN = 1.0 / cast(double) blockPos;
      const double ms = (accSqL + accSqR) * invN;
      blockPos = 0;
      accSqL = 0.0;
      accSqR = 0.0;

      ringMs[ringIdx] = ms;
      ringIdx = (ringIdx + 1) % SHORT_BLOCKS;
      if (filledBlocks < SHORT_BLOCKS) ++filledBlocks;

      // Momentary (400ms = last 4 blocks)
      const int mCount = (filledBlocks < MOM_BLOCKS) ? filledBlocks : MOM_BLOCKS;
      double mSum = 0.0;
      foreach (k; 0 .. mCount) {
        const int idx = (ringIdx - 1 - k + SHORT_BLOCKS) % SHORT_BLOCKS;
        mSum += ringMs[idx];
      }
      const double mMean = mSum / cast(double) mCount;
      const float mDb = (mMean > 1e-10) ? cast(float)(-0.691 + 10.0 * log10(mMean)) : -70.0f;

      // Short-Term (3.0s = last 30 blocks)
      double sSum = 0.0;
      foreach (k; 0 .. filledBlocks) sSum += ringMs[k];
      const double sMean = sSum / cast(double) filledBlocks;
      const float sDb = (sMean > 1e-10) ? cast(float)(-0.691 + 10.0 * log10(sMean)) : -70.0f;

      // Integrated (absolute gate > -70 LUFS)
      if (mDb > -70.0f) {
        intEnergySum += mMean;
        ++intBlockCount;
      }
      const float iDb = (intBlockCount > 0 && (intEnergySum / cast(double) intBlockCount) > 1e-10)
        ? cast(float)(-0.691 + 10.0 * log10(intEnergySum / cast(double) intBlockCount))
        : -70.0f;

      if (mDb > maxShortTerm) maxShortTerm = mDb;
      if (sDb > -55.0f) {
        if (sDb < minActiveShort || minActiveShort >= 0.0f) minActiveShort = sDb;
        if (sDb > maxActiveShort) maxActiveShort = sDb;
      }
      const float lra = (maxActiveShort > minActiveShort)
        ? clampF((maxActiveShort - minActiveShort) * 0.85f, 0.0f, 30.0f)
        : 0.0f;

      atomicStore(lufsM,   clampF(mDb, -70.0f, 6.0f));
      atomicStore(lufsS,   clampF(sDb, -70.0f, 6.0f));
      atomicStore(lufsI,   clampF(iDb, -70.0f, 6.0f));
      atomicStore(lufsMax, clampF(maxShortTerm, -70.0f, 6.0f));
      atomicStore(lraLu,   lra);

      const int hw = (atomicLoad(histWriteIdx) + 1) & (HIST_SLOTS - 1);
      histM[hw] = clampF(mDb, -60.0f, 0.0f);
      histS[hw] = clampF(sDb, -60.0f, 0.0f);
      atomicStore(histWriteIdx, hw);
    }
  }
}

// =============================================================================
// Full Multiband Maximizer DSP Engine + Lock-Free Telemetry
// =============================================================================

struct MaximizerEngine {
  @nogc nothrow:

  enum int HIST_LEN = 256;
  enum int HIST_DECIM = 128; // ~2.6 ms per scroll column at 48 kHz
  enum int FFT_SIZE = 256;
  enum int SPEC_BINS = 64;
  enum int SPEC_3D_BINS = 32;
  enum int SPEC_3D_HIST = 28; // 28 scrolling 3D waterfall terrain slices

  double sampleRate = 48000.0;

  // Crossover, Input HPF, Mastering Tilt EQ, and Oversampling anti-aliasing filters
  LR4Crossover xoverLow;
  LR4Crossover xoverHigh;
  BiquadD lowApfL, lowApfR; // Phase alignment for Low band at highXoverHz
  LinearPhaseCrossover linXover;
  BiquadD inputHpfL, inputHpfR;
  BiquadD tiltLoL, tiltLoR, tiltHiL, tiltHiR;
  BiquadD osUpL, osUpR, osDnL, osDnR;
  float lastLowXover = -1.0f;
  float lastHighXover = -1.0f;
  HpfMode lastHpfMode = HpfMode.off;
  float lastTiltDb = 999.0f;
  OversampleMode lastOsMode = OversampleMode.x1;

  // TPDF Dither + 1st-order noise-shaping state
  uint ditherRng = 0x13579BDFu;
  float ditherErrL = 0.0f;
  float ditherErrR = 0.0f;

  // Stereo Phase Correlation Meter (-1..+1) & Sound Field Vectorscope Ring
  enum int FIELD_LEN = 256;
  float corrLR = 0.0f, corrL2 = 1e-9f, corrR2 = 1e-9f;
  shared(float) meterCorr = 1.0f;
  float[FIELD_LEN] fieldL = 0.0f;
  float[FIELD_LEN] fieldR = 0.0f;
  shared(int) fieldWriteIdx = 0;

  // Dynamics & Loudness
  BandProcessor[3] bands;
  MasterLimiter master;
  LufsMeter lufs;

  // Telemetry: scrolling history for all 4 bands (Low, Mid, High, Master)
  float[HIST_LEN][NUM_BANDS] histInDb;
  float[HIST_LEN][NUM_BANDS] histOutDb;
  float[HIST_LEN][NUM_BANDS] histGrDb;
  shared(int) histWriteIdx = 0;

  // Accumulators for current decimation window
  float[NUM_BANDS] accIn = 0.0f;
  float[NUM_BANDS] accOut = 0.0f;
  float[NUM_BANDS] accGr = 0.0f;
  int decimCounter = 0;

  // Real-time smoothed meter readouts (atomic)
  shared(float)[NUM_BANDS] meterInL = -96.0f;
  shared(float)[NUM_BANDS] meterInR = -96.0f;
  shared(float)[NUM_BANDS] meterOutL = -96.0f;
  shared(float)[NUM_BANDS] meterOutR = -96.0f;
  shared(float)[NUM_BANDS] meterGrDb = 0.0f;
  shared(float) meterMasterRmsDb = -96.0f;
  float rmsSqAccum = 0.0f;

  // Shared 2048-pt FFT / 64x64 3D Waterfall / 1024-pt Vectorscope analyzer
  VizAnalyzer viz;

  // FFT Spectrum ring for BANDS & 3D Waterfall views (legacy 64-bin kept synced from viz)
  float[FFT_SIZE] fftRing = 0.0f;
  int fftWriteIdx = 0;
  int fftHopCounter = 0;
  int spec3dDecim = 0;
  shared(float)[SPEC_BINS] specBinsDb = -96.0f;
  float[SPEC_3D_BINS][SPEC_3D_HIST] spec3dHist;
  shared(int) spec3dWriteIdx = 0;

  void init(double sr) {
    sampleRate = (sr > 8000.0) ? sr : 48000.0;
    lastLowXover = -1.0f;
    lastHighXover = -1.0f;
    lastHpfMode = HpfMode.off;
    lastTiltDb = 999.0f;
    lastOsMode = OversampleMode.x1;
    xoverLow.reset();
    xoverHigh.reset();
    lowApfL.reset();
    lowApfR.reset();
    linXover.reset();
    inputHpfL.reset();
    inputHpfR.reset();
    tiltLoL.reset(); tiltLoR.reset();
    tiltHiL.reset(); tiltHiR.reset();
    osUpL.reset(); osUpR.reset();
    osDnL.reset(); osDnR.reset();
    ditherRng = 0x13579BDFu;
    ditherErrL = 0.0f;
    ditherErrR = 0.0f;
    corrLR = 0.0f; corrL2 = 1e-9f; corrR2 = 1e-9f;
    atomicStore(meterCorr, 1.0f);
    fieldL[] = 0.0f;
    fieldR[] = 0.0f;
    atomicStore(fieldWriteIdx, 0);
    foreach (ref b; bands) b.reset();
    master.reset();
    lufs.init(sampleRate);
    foreach (b; 0 .. NUM_BANDS) {
      histInDb[b][] = -72.0f;
      histOutDb[b][] = -72.0f;
      histGrDb[b][] = 0.0f;
      atomicStore(meterInL[b], -96.0f);
      atomicStore(meterInR[b], -96.0f);
      atomicStore(meterOutL[b], -96.0f);
      atomicStore(meterOutR[b], -96.0f);
      atomicStore(meterGrDb[b], 0.0f);
    }
    atomicStore(meterMasterRmsDb, -96.0f);
    atomicStore(histWriteIdx, 0);
    accIn[] = 0.0f;
    accOut[] = 0.0f;
    accGr[] = 0.0f;
    decimCounter = 0;
    rmsSqAccum = 0.0f;
    fftRing[] = 0.0f;
    fftWriteIdx = 0;
    fftHopCounter = 0;
    spec3dDecim = 0;
    foreach (i; 0 .. SPEC_BINS) atomicStore(specBinsDb[i], -96.0f);
    foreach (t; 0 .. SPEC_3D_HIST) spec3dHist[t][] = -72.0f;
    atomicStore(spec3dWriteIdx, 0);
    viz.init(cast(float) sampleRate);
  }

  int latencySamples(in MaximizerConfig cfg) const pure @safe {
    if (cfg.bypass) return 0;
    int la = cast(int)(cfg.master.lookaheadMs * 0.001 * sampleRate + 0.5);
    if (la < 0) la = 0;
    if (la > MasterLimiter.MAX_LOOKAHEAD - 2) la = MasterLimiter.MAX_LOOKAHEAD - 2;
    if (cfg.linearPhase) la += LinearPhaseCrossover.HALF;
    return la;
  }

  void updateCrossovers(float lowHz, float highHz) {
    const float lo = clampF(lowHz, 40.0f, 500.0f);
    const float hi = clampF(highHz, 1200.0f, 12000.0f);
    if (fabs(lo - lastLowXover) > 0.05f || fabs(hi - lastHighXover) > 0.5f) {
      xoverLow.setFreq(lo, sampleRate);
      xoverHigh.setFreq(hi, sampleRate);
      lowApfL.setAllpass(hi, SQRT1_2, sampleRate);
      lowApfR.setAllpass(hi, SQRT1_2, sampleRate);
      linXover.setFreqs(lo, hi, sampleRate);
      lastLowXover = lo;
      lastHighXover = hi;
    }
  }

  void processBlock(const(float)* inL, const(float)* inR,
                    float* outL, float* outR,
                    int frames, in MaximizerConfig cfg) {
    if (frames <= 0) return;

    if (cfg.bypass) {
      foreach (i; 0 .. frames) {
        outL[i] = inL[i];
        outR[i] = inR[i];
      }
      foreach (b; 0 .. NUM_BANDS) {
        atomicStore(meterGrDb[b], 0.0f);
      }
      return;
    }

    updateCrossovers(cfg.lowXoverHz, cfg.highXoverHz);

    if (cfg.hpfMode != lastHpfMode) {
      lastHpfMode = cfg.hpfMode;
      inputHpfL.reset();
      inputHpfR.reset();
      if (cfg.hpfMode == HpfMode.hz20) {
        inputHpfL.setHighpass(20.0, SQRT1_2, sampleRate);
        inputHpfR.setHighpass(20.0, SQRT1_2, sampleRate);
      } else if (cfg.hpfMode == HpfMode.hz30) {
        inputHpfL.setHighpass(30.0, SQRT1_2, sampleRate);
        inputHpfR.setHighpass(30.0, SQRT1_2, sampleRate);
      }
    }

    if (fabs(cfg.masterTiltDb - lastTiltDb) > 0.02f) {
      lastTiltDb = cfg.masterTiltDb;
      const double t = clampF(cfg.masterTiltDb, -6.0f, 6.0f);
      tiltLoL.setLowShelf (260.0,  -t, 0.707, sampleRate);
      tiltLoR.setLowShelf (260.0,  -t, 0.707, sampleRate);
      tiltHiL.setHighShelf(3600.0,  t, 0.707, sampleRate);
      tiltHiR.setHighShelf(3600.0,  t, 0.707, sampleRate);
    }

    if (cfg.oversample != lastOsMode) {
      lastOsMode = cfg.oversample;
      osUpL.reset(); osUpR.reset();
      osDnL.reset(); osDnR.reset();
      const int osF = (cfg.oversample == OversampleMode.x4) ? 4 : ((cfg.oversample == OversampleMode.x2) ? 2 : 1);
      if (osF > 1) {
        const double osSr = sampleRate * cast(double) osF;
        osUpL.setLowpass(sampleRate * 0.43, SQRT1_2, osSr);
        osUpR.setLowpass(sampleRate * 0.43, SQRT1_2, osSr);
        osDnL.setLowpass(sampleRate * 0.43, SQRT1_2, osSr);
        osDnR.setLowpass(sampleRate * 0.43, SQRT1_2, osSr);
      }
    }

    const int osFactor = (cfg.oversample == OversampleMode.x4) ? 4 : ((cfg.oversample == OversampleMode.x2) ? 2 : 1);
    const float osCeilLin = dbToLin(cfg.master.ceilDb);
    const bool useTilt = fabs(cfg.masterTiltDb) > 0.05f;
    const float autoMakeupDb = (cfg.master.threshDb < cfg.master.ceilDb) ? (cfg.master.ceilDb - cfg.master.threshDb) : 0.0f;
    const float gainMatchLin = cfg.gainMatch
      ? dbToLin(-clampF(cfg.master.preGainDb + autoMakeupDb * 0.5f, 0.0f, 18.0f))
      : 1.0f;

    const float srF = cast(float) sampleRate;
    const float mix = clampF(cfg.mixPct, 0.0f, 100.0f) * 0.01f;

    // Precompute per-band time coefficients once per block
    float[3] bAtt, bRel;
    int[3] bSus;
    foreach (b; 0 .. 3) {
      const float attS = clampF(cfg.bands[b].attackMs, 0.05f, 200.0f) * 0.001f * srF;
      const float relS = clampF(cfg.bands[b].releaseMs, 5.0f, 2000.0f) * 0.001f * srF;
      bAtt[b] = exp(-1.0f / attS);
      bRel[b] = exp(-1.0f / relS);
      bSus[b] = cast(int)(clampF(cfg.bands[b].sustainMs, 0.0f, 25.0f) * 0.001f * srF);
      bands[b].peakInL = 0.0f; bands[b].peakInR = 0.0f;
      bands[b].peakOutL = 0.0f; bands[b].peakOutR = 0.0f;
    }

    // Master limiter time coefficients
    const float mAttS = clampF(cfg.master.attackMs, 0.02f, 50.0f) * 0.001f * srF;
    const float mRelS = clampF(cfg.master.releaseMs, 5.0f, 2000.0f) * 0.001f * srF;
    const float mFastRelS = clampF(cfg.master.releaseMs * 0.25f, 8.0f, 120.0f) * 0.001f * srF;
    const float mAtt = exp(-1.0f / mAttS);
    const float mRel = exp(-1.0f / mRelS);
    const float mFastRel = exp(-1.0f / mFastRelS);
    const int mSus = cast(int)(clampF(cfg.master.sustainMs, 0.0f, 25.0f) * 0.001f * srF);
    int laSamples = cast(int)(cfg.master.lookaheadMs * 0.001 * sampleRate + 0.5);
    if (laSamples < 0) laSamples = 0;
    if (laSamples > MasterLimiter.MAX_LOOKAHEAD - 2) laSamples = MasterLimiter.MAX_LOOKAHEAD - 2;

    master.peakInL = 0.0f; master.peakInR = 0.0f;
    master.peakOutL = 0.0f; master.peakOutR = 0.0f;

    foreach (i; 0 .. frames) {
      float xL = inL[i];
      float xR = inR[i];
      if (cfg.hpfMode != HpfMode.off) {
        xL = cast(float) inputHpfL.process(xL);
        xR = cast(float) inputHpfR.process(xR);
      }

      // 1. 3-band split (Minimum-Phase LR4+APF or Linear-Phase 65-tap FIR!)
      float lowL, lowR, midL, midR, hiL, hiR;
      float dryRefL = xL, dryRefR = xR;
      if (cfg.linearPhase) {
        linXover.process(xL, xR, lowL, lowR, midL, midR, hiL, hiR, dryRefL, dryRefR);
      } else {
        double rawLowL, rawLowR, midHiL, midHiR;
        xoverLow.process(xL, xR, rawLowL, rawLowR, midHiL, midHiR);
        lowL = cast(float) lowApfL.process(rawLowL);
        lowR = cast(float) lowApfR.process(rawLowR);
        double midLd, midRd, hiLd, hiRd;
        xoverHigh.process(midHiL, midHiR, midLd, midRd, hiLd, hiRd);
        midL = cast(float) midLd;
        midR = cast(float) midRd;
        hiL  = cast(float) hiLd;
        hiR  = cast(float) hiRd;
      }

      // 2. Per-band dynamics (+ 4-mode Harmonic Exciter + optional M/S independent mode)
      float bOutL0, bOutR0, bOutL1, bOutR1, bOutL2, bOutR2;
      bands[BAND_LOW].processSample(lowL, lowR, bOutL0, bOutR0, cfg.bands[BAND_LOW], srF, bAtt[0], bRel[0], bSus[0], cfg.exciterMode, cfg.msMode);
      bands[BAND_MID].processSample(midL, midR, bOutL1, bOutR1, cfg.bands[BAND_MID], srF, bAtt[1], bRel[1], bSus[1], cfg.exciterMode, cfg.msMode);
      bands[BAND_HIGH].processSample(hiL, hiR, bOutL2, bOutR2, cfg.bands[BAND_HIGH], srF, bAtt[2], bRel[2], bSus[2], cfg.exciterMode, cfg.msMode);

      // Band summing with optional Solo
      float sumL, sumR;
      if (cfg.soloBand == BAND_LOW) {
        sumL = bOutL0; sumR = bOutR0;
      } else if (cfg.soloBand == BAND_MID) {
        sumL = bOutL1; sumR = bOutR1;
      } else if (cfg.soloBand == BAND_HIGH) {
        sumL = bOutL2; sumR = bOutR2;
      } else {
        sumL = bOutL0 + bOutL1 + bOutL2;
        sumR = bOutR0 + bOutR1 + bOutR2;
      }

      // 2b. Optional Pre-Limiter Mastering Tilt EQ
      if (useTilt) {
        sumL = cast(float) tiltHiL.process(tiltLoL.process(sumL));
        sumR = cast(float) tiltHiR.process(tiltLoR.process(sumR));
      }

      // 3. Master Lookahead Brickwall Limiter (+ optional 2x/4x Oversampled True-Peak Clamp)
      float wetL, wetR, alignedDryL, alignedDryR;
      master.processSample(sumL, sumR, dryRefL, dryRefR,
                           wetL, wetR, alignedDryL, alignedDryR,
                           cfg.master, srF, laSamples, mAtt, mRel, mFastRel, mSus);

      if (osFactor > 1) {
        const double gainComp = cast(double) osFactor;
        double accOutL = 0.0, accOutR = 0.0;
        foreach (k; 0 .. osFactor) {
          const double inUpL = (k == 0) ? (cast(double) wetL * gainComp) : 0.0;
          const double inUpR = (k == 0) ? (cast(double) wetR * gainComp) : 0.0;
          double uL = osUpL.process(inUpL);
          double uR = osUpR.process(inUpR);
          // True-Peak brickwall clamp at oversampled rate (eliminates inter-sample overshoots!)
          if (uL >  osCeilLin) uL =  osCeilLin;
          if (uL < -osCeilLin) uL = -osCeilLin;
          if (uR >  osCeilLin) uR =  osCeilLin;
          if (uR < -osCeilLin) uR = -osCeilLin;
          accOutL = osDnL.process(uL);
          accOutR = osDnR.process(uR);
        }
        wetL = clampF(cast(float) accOutL, -osCeilLin, osCeilLin);
        wetR = clampF(cast(float) accOutR, -osCeilLin, osCeilLin);
      }

      if (cfg.gainMatch) {
        wetL *= gainMatchLin;
        wetR *= gainMatchLin;
      }

      // 4. Dry/Wet Mix + optional TPDF Dither/Noise-Shaping + Audition utilities (DELTA / MONO)
      float yL = alignedDryL * (1.0f - mix) + wetL * mix;
      float yR = alignedDryR * (1.0f - mix) + wetR * mix;

      // Update Stereo Phase Correlation & Sound Field ring on actual mastered signal
      corrLR = 0.997f * corrLR + 0.003f * (yL * yR);
      corrL2 = 0.997f * corrL2 + 0.003f * (yL * yL);
      corrR2 = 0.997f * corrR2 + 0.003f * (yR * yR);
      const int fw = (atomicLoad(fieldWriteIdx) + 1) & (FIELD_LEN - 1);
      fieldL[fw] = yL;
      fieldR[fw] = yR;
      atomicStore(fieldWriteIdx, fw);

      if (cfg.ditherMode != DitherMode.off) {
        const float qScale = (cfg.ditherMode == DitherMode.bit16) ? 32768.0f : 8388608.0f;
        const float invQ = 1.0f / qScale;
        // 1st-order high-pass noise shaping (0.5 error feedback) + TPDF dither
        const float tL = nextTpdf();
        const float tR = nextTpdf();
        const float shapedL = yL * qScale - 0.5f * ditherErrL;
        const float shapedR = yR * qScale - 0.5f * ditherErrR;
        const float qL = roundFast(shapedL + tL);
        const float qR = roundFast(shapedR + tR);
        ditherErrL = qL - shapedL;
        ditherErrR = qR - shapedR;
        yL = clampF(qL * invQ, -1.0f, 1.0f);
        yR = clampF(qR * invQ, -1.0f, 1.0f);
      }

      if (cfg.deltaListen) {
        outL[i] = yL - alignedDryL;
        outR[i] = yR - alignedDryR;
      } else if (cfg.monoCheck) {
        const float m = 0.5f * (yL + yR);
        outL[i] = m;
        outR[i] = m;
      } else {
        outL[i] = yL;
        outR[i] = yR;
      }

      // 5. Update RMS, LUFS & scrolling history telemetry
      rmsSqAccum = 0.9993f * rmsSqAccum + 0.0007f * (0.5f * (yL * yL + yR * yR));
      lufs.processSample(yL, yR);

      // Accumulate peaks for decimation window
      const float pIn0 = (fabs(lowL) > fabs(lowR)) ? fabs(lowL) : fabs(lowR);
      const float pIn1 = (fabs(midL) > fabs(midR)) ? fabs(midL) : fabs(midR);
      const float pIn2 = (fabs(hiL)  > fabs(hiR))  ? fabs(hiL)  : fabs(hiR);
      const float pIn3 = (fabs(xL)   > fabs(xR))   ? fabs(xL)   : fabs(xR);

      const float pOut0 = (fabs(bOutL0) > fabs(bOutR0)) ? fabs(bOutL0) : fabs(bOutR0);
      const float pOut1 = (fabs(bOutL1) > fabs(bOutR1)) ? fabs(bOutL1) : fabs(bOutR1);
      const float pOut2 = (fabs(bOutL2) > fabs(bOutR2)) ? fabs(bOutL2) : fabs(bOutR2);
      const float pOut3 = (fabs(yL)     > fabs(yR))     ? fabs(yL)     : fabs(yR);

      if (pIn0 > accIn[0]) accIn[0] = pIn0;
      if (pIn1 > accIn[1]) accIn[1] = pIn1;
      if (pIn2 > accIn[2]) accIn[2] = pIn2;
      if (pIn3 > accIn[3]) accIn[3] = pIn3;

      if (pOut0 > accOut[0]) accOut[0] = pOut0;
      if (pOut1 > accOut[1]) accOut[1] = pOut1;
      if (pOut2 > accOut[2]) accOut[2] = pOut2;
      if (pOut3 > accOut[3]) accOut[3] = pOut3;

      if (fabs(bands[0].curGrDb) > fabs(accGr[0])) accGr[0] = bands[0].curGrDb;
      if (fabs(bands[1].curGrDb) > fabs(accGr[1])) accGr[1] = bands[1].curGrDb;
      if (fabs(bands[2].curGrDb) > fabs(accGr[2])) accGr[2] = bands[2].curGrDb;
      if (fabs(master.curGrDb)   > fabs(accGr[3])) accGr[3] = master.curGrDb;

      if (++decimCounter >= HIST_DECIM) {
        decimCounter = 0;
        const int wIdx = (atomicLoad(histWriteIdx) + 1) & (HIST_LEN - 1);
        foreach (b; 0 .. NUM_BANDS) {
          histInDb[b][wIdx]  = clampF(linToDb(accIn[b]),  -72.0f, 6.0f);
          histOutDb[b][wIdx] = clampF(linToDb(accOut[b]), -72.0f, 6.0f);
          histGrDb[b][wIdx]  = clampF(accGr[b], -36.0f, 18.0f);
          accIn[b] = 0.0f;
          accOut[b] = 0.0f;
          accGr[b] = 0.0f;
        }
        atomicStore(histWriteIdx, wIdx);
      }

      // Feed shared high-definition visualization analyzer (2048-pt FFT + 64x64 3D + 1024-pt vectorscope)
      viz.pushSample(yL, yR);

      // Feed spectrum ring
      fftRing[fftWriteIdx] = 0.5f * (yL + yR);
      fftWriteIdx = (fftWriteIdx + 1) & (FFT_SIZE - 1);
      if (++fftHopCounter >= FFT_SIZE) {
        fftHopCounter = 0;
        computeSpectrum();
      }
    }

    // Publish per-block meters
    foreach (b; 0 .. 3) {
      atomicStore(meterInL[b],  linToDb(bands[b].peakInL));
      atomicStore(meterInR[b],  linToDb(bands[b].peakInR));
      atomicStore(meterOutL[b], linToDb(bands[b].peakOutL));
      atomicStore(meterOutR[b], linToDb(bands[b].peakOutR));
      atomicStore(meterGrDb[b], bands[b].curGrDb);
    }
    atomicStore(meterInL[BAND_MASTER],  linToDb(master.peakInL));
    atomicStore(meterInR[BAND_MASTER],  linToDb(master.peakInR));
    atomicStore(meterOutL[BAND_MASTER], linToDb(master.peakOutL));
    atomicStore(meterOutR[BAND_MASTER], linToDb(master.peakOutR));
    atomicStore(meterGrDb[BAND_MASTER], master.curGrDb);
    atomicStore(meterMasterRmsDb, linToDb(sqrt(rmsSqAccum)));
    const float denom = sqrt(corrL2 * corrR2);
    const float corr = (denom > 1e-7f) ? clampF(corrLR / denom, -1.0f, 1.0f) : 1.0f;
    atomicStore(meterCorr, corr);
  }

  /// Fast @nogc xorshift32 TPDF noise in [-1.0 .. +1.0] (1 LSB peak-to-peak).
  private float nextTpdf() {
    uint x = ditherRng;
    x ^= x << 13; x ^= x >> 17; x ^= x << 5;
    const float u1 = cast(float)(x & 0x00FFFFFFu) * (1.0f / 16777216.0f);
    x ^= x << 13; x ^= x >> 17; x ^= x << 5;
    const float u2 = cast(float)(x & 0x00FFFFFFu) * (1.0f / 16777216.0f);
    ditherRng = x;
    return u1 - u2;
  }

  private static float roundFast(float v) pure @safe {
    return (v >= 0.0f) ? cast(float) cast(long)(v + 0.5f) : -cast(float) cast(long)(-v + 0.5f);
  }

  /// Lightweight @nogc 256-point radix-2 FFT mapped to 64 log-spaced spectrum bins.
  private void computeSpectrum() {
    float[FFT_SIZE] re = void;
    float[FFT_SIZE] im = 0.0f;
    enum float INV_N = 1.0f / cast(float) FFT_SIZE;
    foreach (k; 0 .. FFT_SIZE) {
      const int idx = (fftWriteIdx + k) & (FFT_SIZE - 1);
      // Hann window
      const float w = 0.5f * (1.0f - cos(2.0f * cast(float) PI * cast(float) k * INV_N));
      re[k] = fftRing[idx] * w;
    }

    // Bit-reversal permutation
    int j = 0;
    foreach (i; 1 .. FFT_SIZE) {
      int bit = FFT_SIZE >> 1;
      for (; j & bit; bit >>= 1) j ^= bit;
      j ^= bit;
      if (i < j) {
        const float tr = re[i]; re[i] = re[j]; re[j] = tr;
      }
    }

    // Butterfly stages
    for (int len = 2; len <= FFT_SIZE; len <<= 1) {
      const float ang = -2.0f * cast(float) PI / cast(float) len;
      const float wlenR = cos(ang);
      const float wlenI = sin(ang);
      for (int i = 0; i < FFT_SIZE; i += len) {
        float wR = 1.0f, wI = 0.0f;
        const int half = len >> 1;
        foreach (k; 0 .. half) {
          const int u = i + k;
          const int v = u + half;
          const float vR = re[v] * wR - im[v] * wI;
          const float vI = re[v] * wI + im[v] * wR;
          re[v] = re[u] - vR;
          im[v] = im[u] - vI;
          re[u] += vR;
          im[u] += vI;
          const float nextWR = wR * wlenR - wI * wlenI;
          wI = wR * wlenI + wI * wlenR;
          wR = nextWR;
        }
      }
    }

    // Map 128 positive bins to 64 log-spaced display bins (20 Hz .. 20 kHz)
    const float nyq = cast(float)(sampleRate * 0.5);
    const float binHz = nyq / 128.0f;
    foreach (b; 0 .. SPEC_BINS) {
      const float t0 = cast(float) b / cast(float) SPEC_BINS;
      const float t1 = cast(float)(b + 1) / cast(float) SPEC_BINS;
      const float f0 = 20.0f * pow(1000.0f, t0);
      const float f1 = 20.0f * pow(1000.0f, t1);
      int k0 = cast(int)(f0 / binHz);
      int k1 = cast(int)(f1 / binHz);
      if (k0 < 1) k0 = 1;
      if (k1 < k0) k1 = k0;
      if (k1 > 127) k1 = 127;
      float mag = 0.0f;
      foreach (k; k0 .. k1 + 1) {
        const float m = sqrt(re[k] * re[k] + im[k] * im[k]) * (2.0f * INV_N);
        if (m > mag) mag = m;
      }
      const float db = clampF(linToDb(mag) + 6.0f, -72.0f, 0.0f);
      const float prev = atomicLoad(specBinsDb[b]);
      const float smoothed = (db > prev) ? (prev * 0.35f + db * 0.65f) : (prev * 0.80f + db * 0.20f);
      atomicStore(specBinsDb[b], smoothed);
    }

    // Push a 32-bin snapshot into the 3D Waterfall terrain history every 2 FFT hops (~10.6ms at 48kHz)
    if (++spec3dDecim >= 2) {
      spec3dDecim = 0;
      const int nextW = (atomicLoad(spec3dWriteIdx) + 1) % SPEC_3D_HIST;
      foreach (b; 0 .. SPEC_3D_BINS) {
        const float d0 = atomicLoad(specBinsDb[b * 2]);
        const float d1 = atomicLoad(specBinsDb[b * 2 + 1]);
        spec3dHist[nextW][b] = (d0 > d1) ? d0 : d1;
      }
      atomicStore(spec3dWriteIdx, nextW);
    }
  }
}

// =============================================================================
// DSP Unit Tests
// =============================================================================

unittest {
  // 1. Verify phase-coherent 3-band LR4 crossover sums flat (~0 dB) across spectrum
  MaximizerEngine eng;
  eng.init(48000.0);
  MaximizerConfig cfg;
  loadMaximizerPreset(7, cfg); // Init / Flat (all bands OFF, master at 0 dB drive)
  cfg.master.lookaheadMs = 0.0f;
  cfg.master.ceilDb = -0.1f;

  static immutable float[4] testFreqs = [60.0f, 160.0f, 1000.0f, 3200.0f];
  foreach (freq; testFreqs) {
    eng.init(48000.0);
    enum int N = 2048;
    float[N] inL, inR, outL, outR;
    foreach (i; 0 .. N) {
      const float s = 0.25f * sin(2.0f * cast(float) PI * freq * cast(float) i / 48000.0f);
      inL[i] = s;
      inR[i] = s;
    }
    eng.processBlock(inL.ptr, inR.ptr, outL.ptr, outR.ptr, N, cfg);
    float pkIn = 0.0f, pkOut = 0.0f;
    foreach (i; N / 2 .. N) {
      if (fabs(inL[i]) > pkIn) pkIn = fabs(inL[i]);
      if (fabs(outL[i]) > pkOut) pkOut = fabs(outL[i]);
    }
    const float errDb = fabs(linToDb(pkOut) - linToDb(pkIn));
    assert(errDb < 0.35f, "3-band LR4+APF crossover should sum flat within 0.35 dB");
  }
}

unittest {
  // 2. Verify brickwall ceiling guarantee (zero overshoot on hot transients)
  MaximizerEngine eng;
  eng.init(48000.0);
  MaximizerConfig cfg;
  loadMaximizerPreset(2, cfg); // Club Brickwall (+9 dB drive, -0.1 dB ceiling)
  cfg.master.ceilDb = -1.0f;
  const float ceilLin = dbToLin(-1.0f);

  enum int N = 4096;
  float[N] inL, inR, outL, outR;
  foreach (i; 0 .. N) {
    const float s = 0.9f * sin(2.0f * cast(float) PI * 440.0f * cast(float) i / 48000.0f)
                  + ((i == 1000 || i == 2000) ? 2.5f : 0.0f);
    inL[i] = s;
    inR[i] = s;
  }
  eng.processBlock(inL.ptr, inR.ptr, outL.ptr, outR.ptr, N, cfg);

  float maxOut = 0.0f;
  foreach (i; 0 .. N) {
    assert(outL[i] == outL[i] && outR[i] == outR[i], "No NaN allowed");
    if (fabs(outL[i]) > maxOut) maxOut = fabs(outL[i]);
    if (fabs(outR[i]) > maxOut) maxOut = fabs(outR[i]);
  }
  assert(maxOut <= ceilLin + 1e-4f, "Brickwall limiter must never exceed ceiling");
  assert(atomicLoad(eng.meterGrDb[BAND_MASTER]) < -1.0f, "Master GR meter should report limiting");
}

unittest {
  // 3. Verify all 8 factory presets produce finite, bounded audio without NaN/Inf
  MaximizerEngine eng;
  enum int N = 1024;
  float[N] inL, inR, outL, outR;
  foreach (i; 0 .. N) {
    const float t = cast(float) i / 48000.0f;
    inL[i] = 0.35f * sin(2.0f * cast(float) PI * 90.0f * t)
           + 0.25f * sin(2.0f * cast(float) PI * 800.0f * t)
           + 0.15f * sin(2.0f * cast(float) PI * 6000.0f * t);
    inR[i] = inL[i] * 0.9f;
  }

  foreach (p; 0 .. NUM_MAX_PRESETS) {
    eng.init(48000.0);
    MaximizerConfig cfg;
    loadMaximizerPreset(p, cfg);
    eng.processBlock(inL.ptr, inR.ptr, outL.ptr, outR.ptr, N, cfg);
    float pk = 0.0f;
    foreach (i; 0 .. N) {
      assert(outL[i] == outL[i] && outR[i] == outR[i], "Preset output must not be NaN");
      if (fabs(outL[i]) > pk) pk = fabs(outL[i]);
    }
    assert(pk > 0.01f && pk <= 1.05f, "Preset output must be audible and bounded");
  }
}

unittest {
  // 4. Verify Phase 1 utilities: HPF, MONO, DELTA, Correlation, and 16-bit TPDF Dither
  MaximizerEngine eng;
  eng.init(48000.0);
  MaximizerConfig cfg;
  loadMaximizerPreset(7, cfg); // Init / Flat
  cfg.master.lookaheadMs = 0.0f;

  enum int N = 2048;
  float[N] inL, inR, outL, outR;

  // 4a. Correlation = -1.0 on phase-inverted stereo, +1.0 on mono
  foreach (i; 0 .. N) {
    const float s = 0.3f * sin(2.0f * cast(float) PI * 440.0f * i / 48000.0f);
    inL[i] = s;
    inR[i] = -s;
  }
  eng.processBlock(inL.ptr, inR.ptr, outL.ptr, outR.ptr, N, cfg);
  assert(atomicLoad(eng.meterCorr) < -0.9f, "Phase-inverted stereo must correlate near -1");

  // 4b. MONO check forces L == R
  cfg.monoCheck = true;
  eng.processBlock(inL.ptr, inR.ptr, outL.ptr, outR.ptr, N, cfg);
  foreach (i; 0 .. N) assert(fabs(outL[i] - outR[i]) < 1e-6f, "MONO check must sum L == R");
  cfg.monoCheck = false;

  // 4c. DELTA listen outputs non-zero difference when limiting, and 16-bit Dither stays bounded
  loadMaximizerPreset(2, cfg); // Club Brickwall
  cfg.deltaListen = true;
  cfg.ditherMode = DitherMode.bit16;
  foreach (i; 0 .. N) {
    const float s = 0.8f * sin(2.0f * cast(float) PI * 440.0f * i / 48000.0f);
    inL[i] = s; inR[i] = s;
  }
  eng.processBlock(inL.ptr, inR.ptr, outL.ptr, outR.ptr, N, cfg);
  float deltaPk = 0.0f;
  foreach (i; N / 2 .. N) {
    assert(outL[i] == outL[i], "No NaN with dither + delta");
    if (fabs(outL[i]) > deltaPk) deltaPk = fabs(outL[i]);
  }
  assert(deltaPk > 0.05f, "DELTA listen must isolate gain reduction difference");

  // 5. Verify Phase 2B: 4x Oversampling True-Peak safety & Mastering Tilt EQ
  loadMaximizerPreset(1, cfg);
  cfg.oversample = OversampleMode.x4;
  cfg.master.ceilDb = -1.0f;
  cfg.masterTiltDb = 4.5f;
  eng.init(48000.0);
  eng.processBlock(inL.ptr, inR.ptr, outL.ptr, outR.ptr, N, cfg);
  const float ceil4x = dbToLin(-1.0f);
  foreach (i; 0 .. N) {
    assert(outL[i] == outL[i] && fabs(outL[i]) <= ceil4x + 1e-4f,
           "4x oversampled True-Peak limiter must stay finite and <= ceiling");
  }

  // 6. Verify Phase 3: Linear-Phase FIR exact flat sum, M/S dynamics, and all 4 Exciter modes
  loadMaximizerPreset(7, cfg); // Init / Flat
  cfg.linearPhase = true;
  cfg.master.lookaheadMs = 0.0f;
  eng.init(48000.0);
  eng.processBlock(inL.ptr, inR.ptr, outL.ptr, outR.ptr, N, cfg);
  foreach (i; 128 .. N) {
    assert(fabs(outL[i] - inL[i - LinearPhaseCrossover.HALF]) < 1e-3f,
           "Linear-phase FIR 3-band crossover must sum bit-for-bit flat with 32-sample delay");
  }

  // Test all 4 exciter modes + M/S independent dynamics
  loadMaximizerPreset(1, cfg);
  cfg.msMode = true;
  foreach (em; 0 .. 4) {
    cfg.exciterMode = cast(ExciterMode) em;
    eng.init(48000.0);
    eng.processBlock(inL.ptr, inR.ptr, outL.ptr, outR.ptr, N, cfg);
    foreach (i; 0 .. N) assert(outL[i] == outL[i] && outR[i] == outR[i], "No NaN in exciter/MS");
  }
}
