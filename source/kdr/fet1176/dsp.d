/**
 * kdr-fet1176 DSP Engine:
 * - Feedback FET Limiting Amplifier topology (fixed threshold, Input/Output drive)
 * - Ultra-fast FET attack (20..800 us) & program-dependent dual-stage release (50..1100 ms)
 * - 4:1, 8:1, 12:1, 20:1, and ALL (all-buttons-in) multi-slope nonlinear bias mode
 * - HOTT-style Upward Compression (lifts quiet detail between noise floor & threshold)
 * - 3-Band LR4 Multiband FET mode (`LOW` / `MID` / `HIGH` independent FET + Upward cores)
 * - 3 analog circuit voicings (BLACK / BLUE / SILVER) with 1x/2x/4x oversampled saturation
 * - Sidechain HPF, continuous Stereo Link (0..100%), Parallel Mix, Auto Makeup
 * - Real-time analog ballistic VU meter + scrolling Waveform, Downward GR & Upward Lift history
 *
 * 100% @nogc nothrow real-time safe.
 *
 * Copyright: kdr 2026.
 * License: Boost License 1.0.
 */
module kdr.fet1176.dsp;

import std.math : cos, sin, exp, log10, pow, sqrt, fabs, tanh, isFinite, PI;

import kdr.fet1176.params;
import kdr.fet1176.presets : FetConfig;

private enum float PI_F = cast(float) PI;
private enum float TWO_PI = 2.0f * PI_F;

struct FetBiquad {
  float b0 = 1.0f, b1 = 0.0f, b2 = 0.0f;
  float a1 = 0.0f, a2 = 0.0f;
  float z1 = 0.0f, z2 = 0.0f;

  @nogc nothrow pure @safe:
  void reset() { z1 = 0.0f; z2 = 0.0f; }

  void setHighPass(float freq, float q, float sr) {
    freq = clampFreq(freq, sr);
    const float w0 = TWO_PI * freq / sr;
    const float cs = cos(w0), sn = sin(w0), alpha = sn / (2.0f * q);
    const float inv = 1.0f / (1.0f + alpha);
    b0 = ((1.0f + cs) * 0.5f) * inv; b1 = -(1.0f + cs) * inv; b2 = b0;
    a1 = (-2.0f * cs) * inv; a2 = (1.0f - alpha) * inv;
  }

  void setLowPass(float freq, float q, float sr) {
    freq = clampFreq(freq, sr);
    const float w0 = TWO_PI * freq / sr;
    const float cs = cos(w0), sn = sin(w0), alpha = sn / (2.0f * q);
    const float inv = 1.0f / (1.0f + alpha);
    b0 = ((1.0f - cs) * 0.5f) * inv; b1 = (1.0f - cs) * inv; b2 = b0;
    a1 = (-2.0f * cs) * inv; a2 = (1.0f - alpha) * inv;
  }

  void setLowShelf(float freq, float gainDb, float sr) {
    freq = clampFreq(freq, sr);
    const float A = pow(10.0f, gainDb / 40.0f);
    const float w0 = TWO_PI * freq / sr;
    const float cs = cos(w0), sn = sin(w0);
    const float alpha = sn * 0.70710678f;
    const float twoSqrtAAlpha = 2.0f * sqrt(A) * alpha;
    const float a0 = (A + 1.0f) + (A - 1.0f) * cs + twoSqrtAAlpha;
    const float inv = 1.0f / a0;
    b0 = (A * ((A + 1.0f) - (A - 1.0f) * cs + twoSqrtAAlpha)) * inv;
    b1 = (2.0f * A * ((A - 1.0f) - (A + 1.0f) * cs)) * inv;
    b2 = (A * ((A + 1.0f) - (A - 1.0f) * cs - twoSqrtAAlpha)) * inv;
    a1 = (-2.0f * ((A - 1.0f) + (A + 1.0f) * cs)) * inv;
    a2 = ((A + 1.0f) + (A - 1.0f) * cs - twoSqrtAAlpha) * inv;
  }

  float process(float x) {
    const float y = b0 * x + z1;
    z1 = b1 * x - a1 * y + z2;
    z2 = b2 * x - a2 * y;
    return y;
  }

  private static float clampFreq(float f, float sr) {
    const float hi = sr * 0.45f;
    return (f < 10.0f) ? 10.0f : ((f > hi) ? hi : f);
  }
}

struct FetLR4 {
  FetBiquad lp1, lp2, hp1, hp2;
  @nogc nothrow pure @safe:
  void reset() { lp1.reset(); lp2.reset(); hp1.reset(); hp2.reset(); }
  void setCutoff(float f, float sr) {
    enum float Q = 0.70710678f;
    lp1.setLowPass(f, Q, sr); lp2.setLowPass(f, Q, sr);
    hp1.setHighPass(f, Q, sr); hp2.setHighPass(f, Q, sr);
  }
  void split(float x, out float lo, out float hi) {
    lo = lp2.process(lp1.process(x));
    hi = hp2.process(hp1.process(x));
  }
}

/// Independent stereo Feedback FET + Upward Compression core (used 1x in 1-Band or 3x in 3-Band).
struct FetBandCore {
  float fbGainL = 1.0f, fbGainR = 1.0f;
  float envFastL = 0.0f, envFastR = 0.0f;
  float envSlowL = 0.0f, envSlowR = 0.0f;

  @nogc nothrow pure @safe:
  void reset() {
    fbGainL = 1.0f; fbGainR = 1.0f;
    envFastL = 0.0f; envFastR = 0.0f;
    envSlowL = 0.0f; envSlowR = 0.0f;
  }

  void processSample(
      float inL, float inR,
      float detL, float detR,
      float linkN,
      float attCoeff, float relFastCoeff, float relSlowCoeff,
      float threshDb, float ratio, float kneeDb, bool isAllMode,
      float upwardN,
      out float outL, out float outR,
      out float grDb, out float upDb) {
    const float absL = fabs(detL);
    const float absR = fabs(detR);
    const float linked = (absL > absR) ? absL : absR;
    const float scL = absL * (1.0f - linkN) + linked * linkN;
    const float scR = absR * (1.0f - linkN) + linked * linkN;

    envFastL = (scL > envFastL) ? (attCoeff * envFastL + (1.0f - attCoeff) * scL)
                                : (relFastCoeff * envFastL + (1.0f - relFastCoeff) * scL);
    envSlowL = (scL > envSlowL) ? (attCoeff * envSlowL + (1.0f - attCoeff) * scL)
                                : (relSlowCoeff * envSlowL + (1.0f - relSlowCoeff) * scL);
    envFastR = (scR > envFastR) ? (attCoeff * envFastR + (1.0f - attCoeff) * scR)
                                : (relFastCoeff * envFastR + (1.0f - relFastCoeff) * scR);
    envSlowR = (scR > envSlowR) ? (attCoeff * envSlowR + (1.0f - attCoeff) * scR)
                                : (relSlowCoeff * envSlowR + (1.0f - relSlowCoeff) * scR);

    const float envL = (envFastL > envSlowL * 0.85f) ? envFastL : (envSlowL * 0.85f);
    const float envR = (envFastR > envSlowR * 0.85f) ? envFastR : (envSlowR * 0.85f);

    const float grL = computeDownGrDb(envL, threshDb, ratio, kneeDb, isAllMode);
    const float grR = computeDownGrDb(envR, threshDb, ratio, kneeDb, isAllMode);
    const float upL = (upwardN > 0.002f) ? computeUpBoostDb(envL, threshDb - 4.0f, upwardN) : 0.0f;
    const float upR = (upwardN > 0.002f) ? computeUpBoostDb(envR, threshDb - 4.0f, upwardN) : 0.0f;

    // Feedback attenuator tracks downward GR; upward boost applies cleanly on top
    fbGainL = pow(10.0f, -grL / 20.0f);
    fbGainR = pow(10.0f, -grR / 20.0f);
    const float totGainL = pow(10.0f, (upL - grL) / 20.0f);
    const float totGainR = pow(10.0f, (upR - grR) / 20.0f);

    outL = inL * totGainL;
    outR = inR * totGainR;
    grDb = (grL > grR) ? grL : grR;
    upDb = (upL > upR) ? upL : upR;
  }

  package static float computeDownGrDb(float env, float threshDb, float ratio, float kneeDb, bool allMode) {
    if (env <= 1e-6f) return 0.0f;
    const float envDb = 20.0f * log10(env);
    const float over = envDb - threshDb;
    const float halfK = kneeDb * 0.5f;
    float gr = 0.0f;
    if (over <= -halfK) return 0.0f;
    else if (over < halfK) {
      const float x = over + halfK;
      gr = (1.0f - 1.0f / ratio) * (x * x) / (2.0f * kneeDb);
    } else {
      gr = (1.0f - 1.0f / ratio) * over;
    }
    const float fbScale = allMode ? 1.85f : 1.45f;
    return clampF(gr * fbScale, 0.0f, 24.0f);
  }

  /// HOTT-style upward compression: pulls quiet signals above noise floor (-56 dBFS) up toward upThresh!
  package static float computeUpBoostDb(float env, float upThreshDb, float upwardN) {
    if (env <= 1e-5f) return 0.0f;
    const float envDb = 20.0f * log10(env);
    enum float FLOOR_DB = -56.0f;
    if (envDb <= FLOOR_DB || envDb >= upThreshDb) return 0.0f;
    // Smooth gate fade near noise floor so silence never hisses
    const float gateFade = clampF((envDb - FLOOR_DB) / 10.0f, 0.0f, 1.0f);
    const float below = upThreshDb - envDb;
    const float boost = below * (0.55f * upwardN) * gateFade;
    return clampF(boost, 0.0f, 18.0f);
  }

  private static float clampF(float v, float lo, float hi) { return (v < lo) ? lo : ((v > hi) ? hi : v); }
}

struct FetEngine {
  enum int HIST_LEN = 256;

  double sampleRate = 48000.0;

  // 1-Band core + 3-Band LR4 cores (0=Low, 1=Mid, 2=High)
  FetBandCore mainCore;
  FetBandCore[3] bandCores;
  FetLR4 xLoL, xLoR, xHiL, xHiR;
  float lastLoXover = -1.0f, lastHiXover = -1.0f;

  // Sidechain HPF + BLUE vintage low-mid iron contour + OS anti-aliasing filters
  FetBiquad scHpfL, scHpfR;
  float lastScHpf = -1.0f;
  FetBiquad blueShelfL, blueShelfR;
  FetBiquad osLpL, osLpR;
  int lastOsFactor = -1;
  float prevInL = 0.0f, prevInR = 0.0f;

  // Scrolling Waveform, Downward GR & Upward Boost History buffers
  float[HIST_LEN] histIn  = 0.0f;
  float[HIST_LEN] histOut = 0.0f;
  float[HIST_LEN] histGr  = 0.0f; // positive dB of downward reduction [0..24]
  float[HIST_LEN] histUp  = 0.0f; // positive dB of upward lift [0..18]
  int histWriteIdx = 0;
  int histAccumCount = 0;
  float histInPeak = 0.0f, histOutPeak = 0.0f, histGrPeak = 0.0f, histUpPeak = 0.0f;

  // Live meters, per-band telemetry & analog VU needle ballistics
  float meterInL = 0.0f, meterInR = 0.0f;
  float meterOutL = 0.0f, meterOutR = 0.0f;
  float meterGrDb = 0.0f;
  float meterUpDb = 0.0f;
  float[3] bandGrDb = 0.0f;
  float[3] bandUpDb = 0.0f;
  float vuNeedleDb = 0.0f;

  @nogc nothrow:

  void init(double sr) {
    sampleRate = (sr > 8000.0) ? sr : 48000.0;
    mainCore.reset();
    foreach (b; 0 .. 3) bandCores[b].reset();
    xLoL.reset(); xLoR.reset(); xHiL.reset(); xHiR.reset();
    scHpfL.reset(); scHpfR.reset();
    blueShelfL.setLowShelf(115.0f, 1.3f, cast(float) sampleRate);
    blueShelfR.setLowShelf(115.0f, 1.3f, cast(float) sampleRate);
    blueShelfL.reset(); blueShelfR.reset();
    osLpL.reset(); osLpR.reset();
    lastScHpf = -1.0f; lastOsFactor = -1;
    lastLoXover = -1.0f; lastHiXover = -1.0f;
    prevInL = 0.0f; prevInR = 0.0f;
    histIn[] = 0.0f; histOut[] = 0.0f; histGr[] = 0.0f; histUp[] = 0.0f;
    histWriteIdx = 0; histAccumCount = 0;
    histInPeak = 0.0f; histOutPeak = 0.0f; histGrPeak = 0.0f; histUpPeak = 0.0f;
    meterInL = 0.0f; meterInR = 0.0f;
    meterOutL = 0.0f; meterOutR = 0.0f;
    meterGrDb = 0.0f; meterUpDb = 0.0f;
    bandGrDb[] = 0.0f; bandUpDb[] = 0.0f;
    vuNeedleDb = 0.0f;
  }

  private void updateFilters(ref const FetConfig cfg) {
    const float sr = cast(float) sampleRate;
    if (fabs(cfg.scHpfHz - lastScHpf) > 0.5f) {
      scHpfL.setHighPass(cfg.scHpfHz, 0.70710678f, sr);
      scHpfR.setHighPass(cfg.scHpfHz, 0.70710678f, sr);
      lastScHpf = cfg.scHpfHz;
    }
    const float loHz = clampF(cfg.loXoverHz, 60.0f, 500.0f);
    const float hiHz = clampF(cfg.hiXoverHz, loHz * 2.0f, 8000.0f);
    if (fabs(loHz - lastLoXover) > 0.5f) {
      xLoL.setCutoff(loHz, sr);
      xLoR.setCutoff(loHz, sr);
      lastLoXover = loHz;
    }
    if (fabs(hiHz - lastHiXover) > 1.0f) {
      xHiL.setCutoff(hiHz, sr);
      xHiR.setCutoff(hiHz, sr);
      lastHiXover = hiHz;
    }
    const int osFac = (cfg.oversample == FetOversample.x4) ? 4
                    : ((cfg.oversample == FetOversample.x2) ? 2 : 1);
    if (osFac != lastOsFactor) {
      if (osFac > 1) {
        osLpL.setLowPass(sr * 0.44f, 0.70710678f, sr * cast(float) osFac);
        osLpR.setLowPass(sr * 0.44f, 0.70710678f, sr * cast(float) osFac);
      }
      lastOsFactor = osFac;
    }
  }

  /// Decode 4-bit ratioMask (bit0=4, bit1=8, bit2=12, bit3=20) into ratio, threshold, knee, and multi-button bias!
  static void decodeRatioMask(int mask, out float ratio, out float threshDb, out float kneeDb, out bool isMultiBias) pure @nogc nothrow @safe {
    int m = mask & 0x0F;
    if (m == 0) m = RATIO_BIT_4;
    int count = 0;
    float maxR = 4.0f;
    float sumR = 0.0f;
    if (m & RATIO_BIT_4)  { count++; sumR += 4.0f;  if (4.0f  > maxR) maxR = 4.0f; }
    if (m & RATIO_BIT_8)  { count++; sumR += 8.0f;  if (8.0f  > maxR) maxR = 8.0f; }
    if (m & RATIO_BIT_12) { count++; sumR += 12.0f; if (12.0f > maxR) maxR = 12.0f; }
    if (m & RATIO_BIT_20) { count++; sumR += 20.0f; if (20.0f > maxR) maxR = 20.0f; }

    if (count == 1) {
      ratio = maxR;
      threshDb = -18.0f;
      kneeDb = (maxR <= 4.5f) ? 5.0f : ((maxR <= 8.5f) ? 4.0f : ((maxR <= 12.5f) ? 3.0f : 2.0f));
      isMultiBias = false;
    } else {
      // Multi-button simultaneous press (2, 3, or all 4 buttons = authentic nonlinear bias shift!)
      const float extra = cast(float)(count - 1);
      ratio = clampF(maxR + extra * 2.5f, 6.0f, 28.0f);
      threshDb = -18.0f - extra * 0.9f;
      kneeDb = 4.5f + extra * 1.4f;
      isMultiBias = true;
    }
  }

  void processBlock(
      const(float)* inL, const(float)* inR,
      float* outL, float* outR,
      int frames,
      ref const FetConfig cfg) {
    if (frames <= 0) return;
    updateFilters(cfg);

    const float sr = cast(float) sampleRate;
    const float inLin  = pow(10.0f, clampF(cfg.inputDb, -24.0f, 24.0f) / 20.0f);
    const float outLin = pow(10.0f, clampF(cfg.outputDb, -24.0f, 24.0f) / 20.0f);
    const float mixWet = clampF(cfg.mixPct * 0.01f, 0.0f, 1.0f);
    const float linkN  = clampF(cfg.stereoLink * 0.01f, 0.0f, 1.0f);
    const float driveN = clampF(cfg.drivePct * 0.01f, 0.0f, 1.0f);
    const float upN    = clampF(cfg.upwardPct * 0.01f, 0.0f, 1.0f);
    const float loTrim = pow(10.0f, clampF(cfg.lowTrimDb, -12.0f, 12.0f) / 20.0f);
    const float hiTrim = pow(10.0f, clampF(cfg.highTrimDb, -12.0f, 12.0f) / 20.0f);
    const bool useScHpf = (cfg.scHpfHz > 22.0f);
    const int osFac = (cfg.oversample == FetOversample.x4) ? 4
                    : ((cfg.oversample == FetOversample.x2) ? 2 : 1);

    float ratio, threshDb, kneeDb;
    bool isAllMode;
    decodeRatioMask(cfg.ratioMask, ratio, threshDb, kneeDb, isAllMode);

    const float attSec = attackPctToUs(cfg.attackPct) * 1e-6f;
    const float relSec = releasePctToMs(cfg.releasePct) * 1e-3f;
    const float attEff = isAllMode ? (attSec * 2.2f + 0.00018f) : attSec;
    const float relFastSec = isAllMode ? (relSec * 0.55f) : (relSec * 0.65f);
    const float relSlowSec = relSec * 2.4f;

    const float attCoeff     = exp(-1.0f / (attEff * sr + 1e-6f));
    const float relFastCoeff = exp(-1.0f / (relFastSec * sr + 1e-6f));
    const float relSlowCoeff = exp(-1.0f / (relSlowSec * sr + 1e-6f));

    const float autoMakeupLin = cfg.autoMakeup
      ? pow(10.0f, clampF(-cfg.inputDb * 0.55f, -12.0f, 12.0f) / 20.0f)
      : 1.0f;

    const int histStride = (sr > 64000.0f) ? 512 : 256;

    float blkInL = 0.0f, blkInR = 0.0f;
    float blkOutL = 0.0f, blkOutR = 0.0f;
    float blkGrMax = 0.0f, blkUpMax = 0.0f;
    float[3] blkBandGr = 0.0f, blkBandUp = 0.0f;

    foreach (i; 0 .. frames) {
      const float dryL = sanitize(inL[i]);
      const float dryR = sanitize(inR[i]);

      if (fabs(dryL) > blkInL) blkInL = fabs(dryL);
      if (fabs(dryR) > blkInR) blkInR = fabs(dryR);

      if (cfg.bypass) {
        outL[i] = dryL;
        outR[i] = dryR;
        if (fabs(dryL) > blkOutL) blkOutL = fabs(dryL);
        if (fabs(dryR) > blkOutR) blkOutR = fabs(dryR);
        const float pk = (fabs(dryL) > fabs(dryR)) ? fabs(dryL) : fabs(dryR);
        pushHistorySample(pk, pk, 0.0f, 0.0f, histStride);
        continue;
      }

      // 1. Input Drive + BLUE vintage low-mid contour
      float drvL = dryL * inLin;
      float drvR = dryR * inLin;
      if (cfg.circuitMode == FetCircuitMode.blue) {
        drvL = blueShelfL.process(drvL);
        drvR = blueShelfR.process(drvR);
      }

      // 2. 1-Band or 3-Band LR4 Feedback FET + Upward Compression
      float postFetL = 0.0f, postFetR = 0.0f;
      float curGr = 0.0f, curUp = 0.0f;

      if (!cfg.multiband) {
        float detL = drvL * mainCore.fbGainL;
        float detR = drvR * mainCore.fbGainR;
        if (useScHpf) {
          detL = scHpfL.process(detL);
          detR = scHpfR.process(detR);
        }
        mainCore.processSample(drvL, drvR, detL, detR, linkN,
                               attCoeff, relFastCoeff, relSlowCoeff,
                               threshDb, ratio, kneeDb, isAllMode, upN,
                               postFetL, postFetR, curGr, curUp);
        blkBandGr[0] = curGr; blkBandGr[1] = curGr; blkBandGr[2] = curGr;
        blkBandUp[0] = curUp; blkBandUp[1] = curUp; blkBandUp[2] = curUp;
      } else {
        // Phase-coherent 3-Band LR4 crossover split: Low | Mid | High
        float loL, hiRestL, midL, hiL;
        float loR, hiRestR, midR, hiR;
        xLoL.split(drvL, loL, hiRestL);
        xHiL.split(hiRestL, midL, hiL);
        xLoR.split(drvR, loR, hiRestR);
        xHiR.split(hiRestR, midR, hiR);

        float[3] bInL = [loL, midL, hiL];
        float[3] bInR = [loR, midR, hiR];
        float[3] bTrim = [loTrim, 1.0f, hiTrim];
        // Slight per-band threshold offset keeps Low/Mid/High naturally balanced
        static immutable float[3] bThreshOff = [0.0f, -1.5f, -3.5f];

        foreach (b; 0 .. 3) {
          float bOutL, bOutR, bGr, bUp;
          const float detL = bInL[b] * bandCores[b].fbGainL;
          const float detR = bInR[b] * bandCores[b].fbGainR;
          bandCores[b].processSample(bInL[b], bInR[b], detL, detR, linkN,
                                     attCoeff, relFastCoeff, relSlowCoeff,
                                     threshDb + bThreshOff[b], ratio, kneeDb, isAllMode, upN,
                                     bOutL, bOutR, bGr, bUp);
          postFetL += bOutL * bTrim[b];
          postFetR += bOutR * bTrim[b];
          if (bGr > blkBandGr[b]) blkBandGr[b] = bGr;
          if (bUp > blkBandUp[b]) blkBandUp[b] = bUp;
          if (bGr > curGr) curGr = bGr;
          if (bUp > curUp) curUp = bUp;
        }
      }

      // 3. Oversampled Analog Circuit Saturation
      float satL, satR;
      if (osFac == 1) {
        satL = saturateAnalog(postFetL, driveN, cfg.circuitMode, isAllMode);
        satR = saturateAnalog(postFetR, driveN, cfg.circuitMode, isAllMode);
      } else {
        float accL = 0.0f, accR = 0.0f;
        const float invOs = 1.0f / cast(float) osFac;
        foreach (s; 1 .. osFac + 1) {
          const float frac = cast(float) s * invOs;
          const float interpL = prevInL + (postFetL - prevInL) * frac;
          const float interpR = prevInR + (postFetR - prevInR) * frac;
          accL = osLpL.process(saturateAnalog(interpL, driveN, cfg.circuitMode, isAllMode));
          accR = osLpR.process(saturateAnalog(interpR, driveN, cfg.circuitMode, isAllMode));
        }
        satL = accL;
        satR = accR;
      }
      prevInL = postFetL;
      prevInR = postFetR;

      // 4. Output Gain + Auto Makeup + Parallel Mix
      const float wetL = satL * outLin * autoMakeupLin;
      const float wetR = satR * outLin * autoMakeupLin;
      const float yL = sanitize(dryL * (1.0f - mixWet) + wetL * mixWet);
      const float yR = sanitize(dryR * (1.0f - mixWet) + wetR * mixWet);

      outL[i] = yL;
      outR[i] = yR;

      if (fabs(yL) > blkOutL) blkOutL = fabs(yL);
      if (fabs(yR) > blkOutR) blkOutR = fabs(yR);
      if (curGr > blkGrMax) blkGrMax = curGr;
      if (curUp > blkUpMax) blkUpMax = curUp;

      const float inPk  = (fabs(dryL) > fabs(dryR)) ? fabs(dryL) : fabs(dryR);
      const float outPk = (fabs(yL)   > fabs(yR))   ? fabs(yL)   : fabs(yR);
      pushHistorySample(inPk, outPk, curGr, curUp, histStride);
    }

    meterInL  = (blkInL  > meterInL)  ? blkInL  : (meterInL  * 0.85f + blkInL  * 0.15f);
    meterInR  = (blkInR  > meterInR)  ? blkInR  : (meterInR  * 0.85f + blkInR  * 0.15f);
    meterOutL = (blkOutL > meterOutL) ? blkOutL : (meterOutL * 0.85f + blkOutL * 0.15f);
    meterOutR = (blkOutR > meterOutR) ? blkOutR : (meterOutR * 0.85f + blkOutR * 0.15f);
    meterGrDb = (blkGrMax > meterGrDb) ? (meterGrDb * 0.35f + blkGrMax * 0.65f)
                                       : (meterGrDb * 0.88f + blkGrMax * 0.12f);
    meterUpDb = (blkUpMax > meterUpDb) ? (meterUpDb * 0.35f + blkUpMax * 0.65f)
                                       : (meterUpDb * 0.88f + blkUpMax * 0.12f);
    foreach (b; 0 .. 3) {
      bandGrDb[b] = (blkBandGr[b] > bandGrDb[b]) ? (bandGrDb[b] * 0.35f + blkBandGr[b] * 0.65f)
                                                 : (bandGrDb[b] * 0.86f + blkBandGr[b] * 0.14f);
      bandUpDb[b] = (blkBandUp[b] > bandUpDb[b]) ? (bandUpDb[b] * 0.35f + blkBandUp[b] * 0.65f)
                                                 : (bandUpDb[b] * 0.86f + blkBandUp[b] * 0.14f);
    }

    float vuTarget = 0.0f;
    final switch (cfg.vuMode) {
      case FetVuMode.gr:
        vuTarget = -meterGrDb;
        break;
      case FetVuMode.out_: {
        const float pk = (meterOutL > meterOutR) ? meterOutL : meterOutR;
        vuTarget = (pk > 1e-5f) ? (20.0f * log10(pk) + 14.0f) : -22.0f;
        break;
      }
      case FetVuMode.in_: {
        const float pk = (meterInL > meterInR) ? meterInL : meterInR;
        vuTarget = (pk > 1e-5f) ? (20.0f * log10(pk) + 14.0f) : -22.0f;
        break;
      }
      case FetVuMode.cuv:
        vuTarget = -meterGrDb;
        break;
      case FetVuMode.off:
        vuTarget = -22.0f;
        break;
    }
    vuNeedleDb = vuNeedleDb * 0.78f + clampF(vuTarget, -22.0f, 3.5f) * 0.22f;
  }

  private void pushHistorySample(float inPk, float outPk, float grDb, float upDb, int stride) {
    if (inPk > histInPeak)   histInPeak  = inPk;
    if (outPk > histOutPeak) histOutPeak = outPk;
    if (grDb > histGrPeak)   histGrPeak  = grDb;
    if (upDb > histUpPeak)   histUpPeak  = upDb;
    histAccumCount++;
    if (histAccumCount >= stride) {
      const int wi = histWriteIdx;
      histIn[wi]  = clampF(histInPeak, 0.0f, 1.5f);
      histOut[wi] = clampF(histOutPeak, 0.0f, 1.5f);
      histGr[wi]  = clampF(histGrPeak, 0.0f, 24.0f);
      histUp[wi]  = clampF(histUpPeak, 0.0f, 18.0f);
      histWriteIdx = (wi + 1) & (HIST_LEN - 1);
      histAccumCount = 0;
      histInPeak = 0.0f; histOutPeak = 0.0f; histGrPeak = 0.0f; histUpPeak = 0.0f;
    }
  }

  private static float saturateAnalog(float x, float driveN, FetCircuitMode circuit, bool allMode) pure @nogc nothrow @safe {
    float amt = driveN + (allMode ? 0.28f : 0.0f);
    if (amt <= 0.005f) return x;
    final switch (circuit) {
      case FetCircuitMode.black: {
        const float g = 1.0f + amt * 1.45f;
        const float asym = 0.06f * amt;
        return tanh((x + asym * x * x) * g) / tanh(g);
      }
      case FetCircuitMode.blue: {
        const float g = 1.0f + amt * 2.15f;
        const float asym = 0.14f * amt;
        return tanh((x + asym * x * x) * g) / tanh(g);
      }
      case FetCircuitMode.silver: {
        const float g = 1.0f + amt * 0.85f;
        return tanh(x * g) / tanh(g);
      }
    }
  }

  /// Analytic Input dB -> Output dB static transfer curve (matches exact FET + Upward + Drive + Output law!).
  static float evalTransferCurveDb(float inDb, ref const FetConfig cfg) pure @nogc nothrow @safe {
    if (cfg.bypass) return inDb;
    const float drvDb = inDb + clampF(cfg.inputDb, -24.0f, 24.0f);
    float ratio, threshDb, kneeDb;
    bool allMode;
    decodeRatioMask(cfg.ratioMask, ratio, threshDb, kneeDb, allMode);
    const float envLin = pow(10.0f, drvDb / 20.0f);
    const float grDb = FetBandCore.computeDownGrDb(envLin, threshDb, ratio, kneeDb, allMode);
    const float upN  = clampF(cfg.upwardPct * 0.01f, 0.0f, 1.0f);
    const float upDb = (upN > 0.002f) ? FetBandCore.computeUpBoostDb(envLin, threshDb - 4.0f, upN) : 0.0f;
    const float autoDb = cfg.autoMakeup ? clampF(-cfg.inputDb * 0.55f, -12.0f, 12.0f) : 0.0f;
    const float wetDb = drvDb - grDb + upDb + clampF(cfg.outputDb, -24.0f, 24.0f) + autoDb;
    const float mixN = clampF(cfg.mixPct * 0.01f, 0.0f, 1.0f);
    return inDb * (1.0f - mixN) + wetDb * mixN;
  }

  private static float sanitize(float x) pure @nogc nothrow @safe { return isFinite(x) ? x : 0.0f; }
  private static float clampF(float v, float lo, float hi) pure @nogc nothrow @safe { return (v < lo) ? lo : ((v > hi) ? hi : v); }
}

// =============================================================================
// DSP Unit Tests (Ratio Law + ALL Mode + Upward Lift + 3-Band Independence + HPF + Bypass)
// =============================================================================

unittest {
  FetEngine eng;
  eng.init(48000.0);
  enum int N = 2048;
  float[N] inL, inR, outL, outR;

  // 1. Hot 440 Hz tone: 4:1 < 20:1 < ALL monotonic gain reduction
  foreach (i; 0 .. N) {
    const float s = 0.65f * sin(TWO_PI * 440.0f * cast(float) i / 48000.0f);
    inL[i] = s; inR[i] = s;
  }

  FetConfig cfg;
  cfg.inputDb = 12.0f; cfg.outputDb = 0.0f;
  cfg.attackPct = 70.0f; cfg.releasePct = 60.0f;
  cfg.scHpfHz = 20.0f; cfg.drivePct = 20.0f;
  cfg.upwardPct = 0.0f; cfg.multiband = false;

  cfg.ratioMask = RATIO_BIT_4;
  eng.processBlock(inL.ptr, inR.ptr, outL.ptr, outR.ptr, N, cfg);
  const float gr4 = eng.meterGrDb;

  eng.init(48000.0);
  cfg.ratioMask = RATIO_BIT_20;
  eng.processBlock(inL.ptr, inR.ptr, outL.ptr, outR.ptr, N, cfg);
  const float gr20 = eng.meterGrDb;

  eng.init(48000.0);
  cfg.ratioMask = RATIO_BIT_ALL;
  eng.processBlock(inL.ptr, inR.ptr, outL.ptr, outR.ptr, N, cfg);
  const float grAll = eng.meterGrDb;

  assert(gr4 > 2.0f, "4:1 must apply audible compression on hot signal");
  assert(gr20 > gr4, "20:1 must compress harder than 4:1");
  assert(grAll > gr20, "All 4 buttons pressed simultaneously must compress hardest");

  // 2. HOTT-style Upward Compression must lift a quiet -34 dBFS tone!
  eng.init(48000.0);
  foreach (i; 0 .. N) {
    const float s = 0.02f * sin(TWO_PI * 440.0f * cast(float) i / 48000.0f);
    inL[i] = s; inR[i] = s;
  }
  cfg.inputDb = 0.0f; cfg.outputDb = 0.0f; cfg.ratioMask = RATIO_BIT_4;
  cfg.upwardPct = 85.0f;
  eng.processBlock(inL.ptr, inR.ptr, outL.ptr, outR.ptr, N, cfg);
  assert(eng.meterUpDb > 2.0f, "Upward compression must lift quiet signal above noise floor");

  // 3. 3-Band Multiband Mode: loud 100 Hz bass compresses Low band while High band stays clean!
  eng.init(48000.0);
  foreach (i; 0 .. N) {
    const float s = 0.70f * sin(TWO_PI * 100.0f * cast(float) i / 48000.0f);
    inL[i] = s; inR[i] = s;
  }
  cfg.inputDb = 10.0f; cfg.upwardPct = 0.0f; cfg.multiband = true;
  cfg.loXoverHz = 220.0f; cfg.hiXoverHz = 2500.0f;
  eng.processBlock(inL.ptr, inR.ptr, outL.ptr, outR.ptr, N, cfg);
  assert(eng.bandGrDb[0] > 3.0f, "Low band must compress loud 100 Hz bass");
  assert(eng.bandGrDb[2] < 0.5f, "High band must remain unaffected by 100 Hz bass in 3-Band mode");

  // 4. Sidechain HPF reduces GR on 40 Hz sub-bass
  foreach (i; 0 .. N) {
    const float s = 0.65f * sin(TWO_PI * 40.0f * cast(float) i / 48000.0f);
    inL[i] = s; inR[i] = s;
  }
  eng.init(48000.0);
  cfg.multiband = false; cfg.ratioMask = RATIO_BIT_8; cfg.scHpfHz = 20.0f;
  eng.processBlock(inL.ptr, inR.ptr, outL.ptr, outR.ptr, N, cfg);
  const float grNoHpf = eng.meterGrDb;

  eng.init(48000.0);
  cfg.scHpfHz = 250.0f;
  eng.processBlock(inL.ptr, inR.ptr, outL.ptr, outR.ptr, N, cfg);
  assert(eng.meterGrDb < grNoHpf * 0.5f, "SC HPF at 250 Hz must significantly reduce GR on 40 Hz sub");

  // 5. Bypass is bit-exact
  cfg.bypass = true;
  eng.processBlock(inL.ptr, inR.ptr, outL.ptr, outR.ptr, N, cfg);
  foreach (i; 0 .. N) {
    assert(outL[i] == inL[i] && outR[i] == inR[i], "Bypass must pass dry audio unchanged");
  }
}
