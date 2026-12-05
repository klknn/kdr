/**
 * kdr-bassin DSP Engine: Psychoacoustic Upper Harmonics (Waves RBass / MaxxBass style)
 * + High-Resonance Sub-Bass & Sub-Octave Generator.
 *
 * 100% @nogc nothrow real-time safe.
 *
 * Copyright: kdr 2026.
 * License: Boost License 1.0.
 */
module kdr.bassin.dsp;

import std.math : cos, sin, tan, sqrt, pow, exp, fabs, tanh, isFinite, log10, PI;

import kdr.bassin.params;
import kdr.bassin.presets : BassinConfig;

private enum float TWO_PI = 2.0f * cast(float) PI;

/// Lightweight @nogc 2nd-order Transposed Direct Form II biquad.
struct Biquad2 {
  float b0 = 1.0f, b1 = 0.0f, b2 = 0.0f;
  float a1 = 0.0f, a2 = 0.0f;
  float z1 = 0.0f, z2 = 0.0f;

  @nogc nothrow pure @safe:

  void reset() {
    z1 = 0.0f;
    z2 = 0.0f;
  }

  void setLowPass(float freq, float q, float sr) {
    freq = clampFreq(freq, sr);
    if (q < 0.1f) q = 0.1f;
    const float w0 = TWO_PI * freq / sr;
    const float cs = cos(w0);
    const float sn = sin(w0);
    const float alpha = sn / (2.0f * q);
    const float invA0 = 1.0f / (1.0f + alpha);
    b0 = ((1.0f - cs) * 0.5f) * invA0;
    b1 = (1.0f - cs) * invA0;
    b2 = b0;
    a1 = (-2.0f * cs) * invA0;
    a2 = (1.0f - alpha) * invA0;
  }

  void setHighPass(float freq, float q, float sr) {
    freq = clampFreq(freq, sr);
    if (q < 0.1f) q = 0.1f;
    const float w0 = TWO_PI * freq / sr;
    const float cs = cos(w0);
    const float sn = sin(w0);
    const float alpha = sn / (2.0f * q);
    const float invA0 = 1.0f / (1.0f + alpha);
    b0 = ((1.0f + cs) * 0.5f) * invA0;
    b1 = -(1.0f + cs) * invA0;
    b2 = b0;
    a1 = (-2.0f * cs) * invA0;
    a2 = (1.0f - alpha) * invA0;
  }

  void setBandPass(float freq, float q, float sr) {
    freq = clampFreq(freq, sr);
    if (q < 0.1f) q = 0.1f;
    const float w0 = TWO_PI * freq / sr;
    const float cs = cos(w0);
    const float sn = sin(w0);
    const float alpha = sn / (2.0f * q);
    const float invA0 = 1.0f / (1.0f + alpha);
    b0 = alpha * invA0;
    b1 = 0.0f;
    b2 = -alpha * invA0;
    a1 = (-2.0f * cs) * invA0;
    a2 = (1.0f - alpha) * invA0;
  }

  /// 2nd-order RBJ All-Pass Filter (exact unity magnitude, 360° phase rotation per stage).
  void setAllPass(float freq, float q, float sr) {
    freq = clampFreq(freq, sr);
    if (q < 0.1f) q = 0.1f;
    const float w0 = TWO_PI * freq / sr;
    const float cs = cos(w0);
    const float sn = sin(w0);
    const float alpha = sn / (2.0f * q);
    const float invA0 = 1.0f / (1.0f + alpha);
    b0 = (1.0f - alpha) * invA0;
    b1 = (-2.0f * cs) * invA0;
    b2 = (1.0f + alpha) * invA0;
    a1 = b1;
    a2 = b0;
  }

  float process(float x) {
    const float y = b0 * x + z1;
    z1 = b1 * x - a1 * y + z2;
    z2 = b2 * x - a2 * y;
    return y;
  }

  private static float clampFreq(float f, float sr) {
    const float hi = sr * 0.45f;
    if (f < 8.0f) return 8.0f;
    if (f > hi) return hi;
    return f;
  }
}

/// Linkwitz-Riley 4th-order (24 dB/oct) crossover for one channel (flat magnitude sum).
struct LR4Crossover {
  Biquad2 lp1, lp2;
  Biquad2 hp1, hp2;

  @nogc nothrow pure @safe:

  void reset() {
    lp1.reset(); lp2.reset();
    hp1.reset(); hp2.reset();
  }

  void setCutoff(float freq, float sr) {
    enum float Q_BUTTER = 0.70710678f;
    lp1.setLowPass(freq, Q_BUTTER, sr);
    lp2.setLowPass(freq, Q_BUTTER, sr);
    hp1.setHighPass(freq, Q_BUTTER, sr);
    hp2.setHighPass(freq, Q_BUTTER, sr);
  }

  void split(float x, out float low, out float high) {
    low = lp2.process(lp1.process(x));
    high = hp2.process(hp1.process(x));
  }
}

/// Main kdr-bassin stereo DSP engine.
struct BassinEngine {
  enum int SCOPE_LEN = 1024; // 1024-pt ring for crisp low-end FFT (46.8 Hz/bin @ 48k, interpolated)

  double sampleRate = 48000.0;

  // Crossover filters (L/R)
  LR4Crossover xoverL, xoverR;

  // Upper harmonics band-shaping & DC blocking
  Biquad2 harmHp1, harmHp2;
  Biquad2 harmLp1, harmLp2;
  float dcPrevX = 0.0f, dcPrevY = 0.0f;

  // Lower resonant sub-bass filters & sub-octave divider
  Biquad2 subDetLp;    // Clean fundamental detector for zero-crossing divider
  Biquad2 subOctLp1;   // Smooths square-ish sub-octave divider into pure sine sub
  Biquad2 subOctLp2;   // High-Q resonant sub LPF
  Biquad2 subResoBp;   // High-Q resonant sub-bass resonator driven by bass transient
  Biquad2 subHpf1, subHpf2; // Sub-sonic safety HPF (L/R or mono)
  Biquad2 outHpfL, outHpfR;

  // Sub-octave flip-flop divider state
  float prevDetSample = 0.0f;
  float subFlipFlop = 1.0f;
  int subHoldSamples = 0;

  // Envelope followers
  float envLowFast = 0.0f;
  float envLowSlow = 0.0f;
  float envSub = 0.0f;

  // Cached filter params to avoid recomputing trig every sample
  float lastXoverHz = -1.0f;
  float lastHarmDecay = -1.0f;
  float lastSubHz = -1.0f;
  float lastSubReso = -1.0f;
  int   lastSubHpf = -1;

  // Multi-Stage All-Pass Disperser (up to 16 cascaded 2nd-order APFs per channel, BEFORE Saturator!)
  enum int MAX_DISP_STAGES = 16;
  Biquad2[MAX_DISP_STAGES] dispApL, dispApR;
  float lastDispFreqL = -1.0f, lastDispFreqR = -1.0f;
  float lastDispPinch = -1.0f;
  int   lastDispStages = -1;

  // Saturator DC blocker & 1-pole tone filter states (L/R)
  float satDcXL = 0.0f, satDcYL = 0.0f;
  float satDcXR = 0.0f, satDcYR = 0.0f;
  float satToneL = 0.0f, satToneR = 0.0f;

  // Real-time lock-free visualization buffers & meters (GUI reads atomically/benignly)
  float[SCOPE_LEN] preRing = 0.0f;
  float[SCOPE_LEN] postRing = 0.0f;
  float[SCOPE_LEN] harmRing = 0.0f;
  float[SCOPE_LEN] subRing = 0.0f;
  int scopeWriteIdx = 0;

  float meterInL = 0.0f, meterInR = 0.0f;
  float meterOutL = 0.0f, meterOutR = 0.0f;
  float meterHarm = 0.0f;
  float meterSub = 0.0f;
  float meterDisp = 0.0f;
  float meterSat = 0.0f;
  float liveSubDynMul = 1.0f;  // Live Dynamic-EQ excursion multiplier for GUI animation
  float liveHarmDynMul = 1.0f; // Live Dynamic-EQ excursion multiplier for GUI animation

  @nogc nothrow:

  void init(double sr) {
    sampleRate = (sr > 8000.0) ? sr : 48000.0;
    xoverL.reset();
    xoverR.reset();
    harmHp1.reset(); harmHp2.reset();
    harmLp1.reset(); harmLp2.reset();
    subDetLp.reset();
    subOctLp1.reset(); subOctLp2.reset();
    subResoBp.reset();
    subHpf1.reset(); subHpf2.reset();
    outHpfL.reset(); outHpfR.reset();
    dcPrevX = 0.0f; dcPrevY = 0.0f;
    prevDetSample = 0.0f;
    subFlipFlop = 1.0f;
    subHoldSamples = 0;
    envLowFast = 0.0f;
    envLowSlow = 0.0f;
    envSub = 0.0f;
    lastXoverHz = -1.0f;
    lastHarmDecay = -1.0f;
    lastSubHz = -1.0f;
    lastSubReso = -1.0f;
    lastSubHpf = -1;
    meterInL = 0.0f; meterInR = 0.0f;
    meterOutL = 0.0f; meterOutR = 0.0f;
    meterHarm = 0.0f; meterSub = 0.0f; meterDisp = 0.0f; meterSat = 0.0f;
    liveSubDynMul = 1.0f; liveHarmDynMul = 1.0f;
    foreach (k; 0 .. MAX_DISP_STAGES) { dispApL[k].reset(); dispApR[k].reset(); }
    lastDispFreqL = -1.0f; lastDispFreqR = -1.0f; lastDispPinch = -1.0f; lastDispStages = -1;
    satDcXL = 0.0f; satDcYL = 0.0f;
    satDcXR = 0.0f; satDcYR = 0.0f;
    satToneL = 0.0f; satToneR = 0.0f;
  }

  private void updateFilters(ref const BassinConfig cfg) {
    const float sr = cast(float) sampleRate;
    const bool xoverChanged = fabs(cfg.xoverFreq - lastXoverHz) > 0.05f;
    const bool decayChanged = fabs(cfg.harmDecay - lastHarmDecay) > 0.05f;
    const bool subChanged   = fabs(cfg.subFreq - lastSubHz) > 0.05f || fabs(cfg.subReso - lastSubReso) > 0.05f;
    const bool hpfChanged   = cast(int) cfg.subHpf != lastSubHpf;

    if (xoverChanged) {
      xoverL.setCutoff(cfg.xoverFreq, sr);
      xoverR.setCutoff(cfg.xoverFreq, sr);
      // High-pass generated harmonics above fundamental so they never mud/phase-cancel the sub
      const float hpHz = cfg.xoverFreq * 1.32f;
      harmHp1.setHighPass(hpHz, 0.7071f, sr);
      harmHp2.setHighPass(hpHz, 0.7071f, sr);
      // Clean detector low-pass for sub-octave zero-crossing
      subDetLp.setLowPass(cfg.xoverFreq * 1.15f, 0.7071f, sr);
      lastXoverHz = cfg.xoverFreq;
    }

    if (xoverChanged || decayChanged) {
      // Harmonic decay controls how high the upper harmonic series reaches (2.8x .. 9.5x crossover)
      const float decN = clampF(cfg.harmDecay * 0.01f, 0.0f, 1.0f);
      const float lpHz = cfg.xoverFreq * (2.6f + decN * 7.2f);
      harmLp1.setLowPass(lpHz, 0.7071f, sr);
      harmLp2.setLowPass(lpHz, 0.7071f, sr);
      lastHarmDecay = cfg.harmDecay;
    }

    if (subChanged) {
      const float rN = clampF(cfg.subReso * 0.01f, 0.0f, 0.95f);
      // High-Q resonant sub-bass (Q from 0.85 up to 11.5 for tight booming 808 resonance!)
      const float qSubLp = 0.75f + rN * rN * 7.5f;
      const float qSubBp = 1.10f + rN * rN * 11.0f;
      subOctLp1.setLowPass(cfg.subFreq * 1.18f, 0.85f, sr);
      subOctLp2.setLowPass(cfg.subFreq, qSubLp, sr);
      subResoBp.setBandPass(cfg.subFreq, qSubBp, sr);
      lastSubHz = cfg.subFreq;
      lastSubReso = cfg.subReso;
    }

    if (hpfChanged) {
      const int idx = clampI(cast(int) cfg.subHpf, 0, 4);
      const float hpfHz = subHpfCutoffs[idx];
      if (hpfHz > 1.0f) {
        subHpf1.setHighPass(hpfHz, 0.7071f, sr);
        subHpf2.setHighPass(hpfHz, 0.7071f, sr);
        outHpfL.setHighPass(hpfHz, 0.7071f, sr);
        outHpfR.setHighPass(hpfHz, 0.7071f, sr);
      }
      lastSubHpf = idx;
    }
  }

  /// Process one stereo block of `frames` samples.
  void processBlock(
      const(float)* inL, const(float)* inR,
      float* outL, float* outR,
      int frames,
      ref const BassinConfig cfg) {
    if (frames <= 0) return;

    updateFilters(cfg);

    const float sr = cast(float) sampleRate;
    const float harmAmt = clampF(cfg.harmIntensity * 0.01f, 0.0f, 1.0f);
    const float harmPunch = clampF(cfg.harmPunch * 0.01f, 0.0f, 1.0f);
    const float subAmt = clampF(cfg.subAmount * 0.01f, 0.0f, 1.0f);
    const float subResoN = clampF(cfg.subReso * 0.01f, 0.0f, 0.95f);
    const float subOctN = clampF(cfg.subOctBlend * 0.01f, 0.0f, 1.0f);
    const float origBassLin = (cfg.origBassDb <= -23.5f) ? 0.0f : pow(10.0f, cfg.origBassDb / 20.0f);
    const float mixWet = clampF(cfg.mix * 0.01f, 0.0f, 1.0f);
    const float outLin = pow(10.0f, clampF(cfg.outputGainDb, -24.0f, 12.0f) / 20.0f);
    const bool useHpf = (cfg.subHpf != SubHpfMode.off);

    // Envelope coefficients (user-controllable Harm Attack & Sub Attack/Decay!)
    const float harmAttSec = clampF(cfg.harmAttackMs * 0.001f, 0.0005f, 0.080f);
    const float attFast = 1.0f - exp(-1.0f / (harmAttSec * sr));
    const float relFast = 1.0f - exp(-1.0f / (0.045f * sr));
    const float relSlow = 1.0f - exp(-1.0f / (0.160f * sr));
    const float subAttSec = clampF(cfg.subAttackMs * 0.001f, 0.0005f, 0.120f);
    const float subRelSec = clampF(cfg.subDecayMs * 0.001f, 0.015f, 0.600f);
    const float attSub = 1.0f - exp(-1.0f / (subAttSec * sr));
    const float relSub = 1.0f - exp(-1.0f / (subRelSec * sr));

    // Minimum half-period guard for zero-crossing divider (prevents ultrasonic chatter)
    const int minHold = cast(int)(sr / (cfg.xoverFreq * 4.5f + 20.0f));

    float blkInL = 0.0f, blkInR = 0.0f;
    float blkOutL = 0.0f, blkOutR = 0.0f;
    float blkHarm = 0.0f, blkSub = 0.0f, blkDisp = 0.0f, blkSat = 0.0f;
    float blkSubDyn = 1.0f, blkHarmDyn = 1.0f;

    // Multi-Stage All-Pass Disperser coefficients (updated per-block with stereo spread & dynamic sweep!)
    const int dispStageIdx = clampI(cast(int) cfg.dispStages, 0, 7);
    const int dispN = dispStageCounts[dispStageIdx];
    const float dispMixN = clampF(cfg.dispMix * 0.01f, 0.0f, 1.0f);
    const float dispSpreadN = clampF(cfg.dispSpread * 0.01f, 0.0f, 1.0f);
    const float dispDynN = clampF(cfg.dispDyn * 0.01f, -1.0f, 1.0f);
    if (cfg.dispEnabled) {
      const float dynEnv = clampF(envLowFast * 3.5f, 0.0f, 1.2f);
      const float dynOct = dispDynN * dynEnv * 0.85f;
      const float baseF = clampF(cfg.dispFreq * pow(2.0f, dynOct), 20.0f, 2400.0f);
      const float fL = clampF(baseF * pow(2.0f, -dispSpreadN * 0.25f), 20.0f, 2400.0f);
      const float fR = clampF(baseF * pow(2.0f,  dispSpreadN * 0.25f), 20.0f, 2400.0f);
      const float qD = clampF(cfg.dispPinch, 0.25f, 8.0f);
      if (fabs(fL - lastDispFreqL) > 0.1f || fabs(fR - lastDispFreqR) > 0.1f ||
          fabs(qD - lastDispPinch) > 0.01f || dispN != lastDispStages) {
        foreach (k; 0 .. dispN) {
          dispApL[k].setAllPass(fL, qD, sr);
          dispApR[k].setAllPass(fR, qD, sr);
        }
        lastDispFreqL = fL; lastDispFreqR = fR; lastDispPinch = qD; lastDispStages = dispN;
      }
    }

    const float subDynN  = clampF(cfg.subDyn * 0.01f, -1.0f, 1.0f);
    const float harmDynN = clampF(cfg.harmDyn * 0.01f, -1.0f, 1.0f);
    const float satDriveN = clampF(cfg.satDrive * 0.01f, 0.0f, 1.0f);
    const float satBiasN  = clampF(cfg.satBias * 0.01f, -1.0f, 1.0f);
    const float satToneN  = clampF(cfg.satTone * 0.01f, -1.0f, 1.0f);
    const float satDynN   = clampF(cfg.satDyn * 0.01f, -1.0f, 1.0f);
    const float satMixN   = clampF(cfg.satMix * 0.01f, 0.0f, 1.0f);
    const float satTrim   = pow(10.0f, clampF(cfg.satTrimDb, -12.0f, 12.0f) / 20.0f);
    const float satToneAlpha = 1.0f - exp(-TWO_PI * (900.0f + (satToneN + 1.0f) * 3200.0f) / sr);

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
        const int wi = scopeWriteIdx;
        preRing[wi] = 0.5f * (dryL + dryR);
        postRing[wi] = preRing[wi];
        harmRing[wi] = 0.0f;
        subRing[wi] = 0.0f;
        scopeWriteIdx = (wi + 1) & (SCOPE_LEN - 1);
        continue;
      }

      // 1. Phase-coherent LR4 Crossover
      float lowL, highL, lowR, highR;
      xoverL.split(dryL, lowL, highL);
      xoverR.split(dryR, lowR, highR);

      const float lowMono = 0.5f * (lowL + lowR);
      const float absLow = fabs(lowMono);

      // Envelope tracking for punch & sub-tail dynamics
      envLowFast += ((absLow > envLowFast) ? attFast : relFast) * (absLow - envLowFast);
      envLowSlow += ((absLow > envLowSlow) ? attFast : relSlow) * (absLow - envLowSlow);
      envSub     += ((absLow > envSub)     ? attSub  : relSub)  * (absLow - envSub);

      // 2. UPPER HARMONICS GENERATOR (RBass / MaxxBass psychoacoustic upper overtones)
      float harmSig = 0.0f;
      if (cfg.harmEnabled && harmAmt > 0.001f) {
        // Drive scales smoothly with intensity
        const float drive = 1.4f + harmAmt * 4.2f;
        const float x = lowMono * drive;
        float shaped = 0.0f;
        final switch (cfg.harmMode) {
          case HarmonicMode.warm:
            // RBass-style: rich 2nd harmonic (x^2) + gentle odd 3rd (tanh)
            shaped = 0.65f * (x * x / (1.0f + fabs(x))) + 0.55f * tanh(x * 1.15f);
            break;
          case HarmonicMode.punch:
            // MaxxBass-style: asymmetric 2nd + 3rd + 4th with snappy edge
            shaped = tanh(x * 1.45f + 0.38f * x * x) + 0.22f * (x * x * x) / (1.0f + x * x);
            break;
          case HarmonicMode.grit:
            // Aggressive harmonic fold + odd/even crunch
            shaped = sin(clampF(x * 1.35f, -2.4f, 2.4f)) + 0.42f * tanh(x * x * 1.2f);
            break;
          case HarmonicMode.tube:
            // Smooth asymmetric triode curve
            shaped = (x >= 0.0f) ? tanh(x * 1.1f) : (tanh(x * 1.65f) * 0.78f);
            break;
        }

        // DC blocker (removes 0 Hz offset from even harmonics)
        const float dcOut = shaped - dcPrevX + 0.995f * dcPrevY;
        dcPrevX = shaped;
        dcPrevY = dcOut;

        // Band-limit generated harmonics strictly ABOVE xoverFreq and shaped by harmDecay
        float hBand = harmHp2.process(harmHp1.process(dcOut));
        hBand = harmLp2.process(harmLp1.process(hBand));

        // Transient punch boost & smooth onset shaping controlled by harmAttackMs
        float trans = envLowFast - envLowSlow;
        if (trans < 0.0f) trans = 0.0f;
        const float punchMul = 1.0f + harmPunch * clampF(trans * 6.5f, 0.0f, 1.8f);
        const float onsetGate = (cfg.harmAttackMs > 3.0f)
          ? clampF(envLowFast / (absLow + 1e-4f), 0.15f, 1.0f)
          : 1.0f;

        // Dynamic-EQ behavior for Upper Harmonics (+ expand on bass hits, - compress/duck peaks)
        const float hEnvNorm = clampF(envLowFast * 3.8f, 0.0f, 1.5f);
        const float hDynMul = (harmDynN >= 0.0f)
          ? (1.0f - 0.45f * harmDynN + harmDynN * hEnvNorm * 1.15f)
          : (1.0f / (1.0f + (-harmDynN) * hEnvNorm * 1.85f));
        blkHarmDyn = hDynMul;

        harmSig = hBand * harmAmt * 1.35f * punchMul * onsetGate * hDynMul;
      }

      // 3. LOWER RESONANT SUB-BASS GENERATOR (Sub-Octave + High-Q Sub Resonator)
      float subSig = 0.0f;
      if (cfg.subEnabled && subAmt > 0.001f) {
        // 3a. Fundamental detector + zero-crossing flip-flop sub-octave divider (f / 2)
        const float det = subDetLp.process(lowMono);
        if (subHoldSamples > 0) --subHoldSamples;
        if (prevDetSample <= 0.0f && det > 0.0f && subHoldSamples == 0) {
          subFlipFlop = -subFlipFlop;
          subHoldSamples = minHold;
        }
        prevDetSample = det;

        // Shape sub-octave square wave with envelope + 4-pole resonant low-pass -> pure booming sub!
        const float rawOct = subFlipFlop * envSub * 1.65f;
        float octSmooth = subOctLp2.process(subOctLp1.process(rawOct));

        // 3b. High-Q Resonant Sub-Bass Resonator excited by low-end energy (808-style resonant thump!)
        // Scale compensation inversely with Q so resonance rings musically without exploding
        const float resoGain = 1.15f + subResoN * 2.1f;
        float resoExc = subResoBp.process(lowMono * resoGain);
        // Gate/shape resonator tail gently with subDecay envelope
        const float subEnvGate = clampF(envSub * 5.5f, 0.0f, 1.0f);
        resoExc *= (0.45f + 0.55f * subEnvGate);

        // Blend resonant sub + sub-octave synth, softly saturated for analog weight
        float rawSub = resoExc * (1.0f - 0.45f * subOctN) + octSmooth * (0.35f + 0.85f * subOctN);
        rawSub = tanh(rawSub * 0.95f);

        if (useHpf) {
          rawSub = subHpf2.process(subHpf1.process(rawSub));
        }
        // Dynamic-EQ behavior for Resonant Sub (+ expand on hits, - duck/compress loud boom)
        const float sEnvNorm = clampF(envSub * 3.8f, 0.0f, 1.5f);
        const float sDynMul = (subDynN >= 0.0f)
          ? (1.0f - 0.50f * subDynN + subDynN * sEnvNorm * 1.25f)
          : (1.0f / (1.0f + (-subDynN) * sEnvNorm * 1.95f));
        blkSubDyn = sDynMul;

        subSig = rawSub * subAmt * 1.30f * sDynMul;
      }

      // 4. Recombine Original Bass + High Band + Upper Harmonics + Resonant Sub
      float wetL, wetR;
      final switch (cfg.monitorMode) {
        case MonitorMode.full:
          const float baseLowL = cfg.monoLow ? lowMono : lowL;
          const float baseLowR = cfg.monoLow ? lowMono : lowR;
          wetL = highL + baseLowL * origBassLin + harmSig + subSig;
          wetR = highR + baseLowR * origBassLin + harmSig + subSig;
          break;
        case MonitorMode.harmOnly:
          wetL = harmSig;
          wetR = harmSig;
          break;
        case MonitorMode.subOnly:
          wetL = subSig;
          wetR = subSig;
          break;
      }

      if (useHpf && cfg.monitorMode == MonitorMode.full) {
        wetL = outHpfL.process(wetL);
        wetR = outHpfR.process(wetR);
      }

      // 4A. Multi-Stage All-Pass Disperser (`⏻ DISPERSER`: routed RIGHT BEFORE Saturator!)
      if (cfg.dispEnabled && dispMixN > 0.001f && cfg.monitorMode == MonitorMode.full) {
        float apL = wetL;
        float apR = wetR;
        foreach (k; 0 .. dispN) {
          apL = dispApL[k].process(apL);
          apR = dispApR[k].process(apR);
        }
        const float dDiff = 0.5f * (fabs(apL - wetL) + fabs(apR - wetR));
        if (dDiff > blkDisp) blkDisp = dDiff;
        wetL = wetL * (1.0f - dispMixN) + apL * dispMixN;
        wetR = wetR * (1.0f - dispMixN) + apR * dispMixN;
      }

      // 4B. Dedicated Bass Saturator stage (`⏻ SATURATOR`: Tape / Tube / Soft / Fold + Dynamic Drive!)
      if (cfg.satEnabled && satMixN > 0.001f && cfg.monitorMode == MonitorMode.full) {
        const float sDyn = clampF(envLowFast * 3.6f, 0.0f, 1.4f);
        float dynDrive = 1.0f + satDriveN * 5.2f;
        if (satDynN >= 0.0f) dynDrive *= (1.0f + satDynN * sDyn * 0.95f);
        else                 dynDrive /= (1.0f + (-satDynN) * sDyn * 0.85f);
        const float bias = satBiasN * 0.32f;

        float sL = shapeSat(wetL * dynDrive + bias, cfg.satMode) - shapeSat(bias, cfg.satMode);
        float sR = shapeSat(wetR * dynDrive + bias, cfg.satMode) - shapeSat(bias, cfg.satMode);

        // DC blocker + Tone tilt + auto gain compensation
        const float dL = sL - satDcXL + 0.995f * satDcYL; satDcXL = sL; satDcYL = dL;
        const float dR = sR - satDcXR + 0.995f * satDcYR; satDcXR = sR; satDcYR = dR;
        satToneL += satToneAlpha * (dL - satToneL);
        satToneR += satToneAlpha * (dR - satToneR);
        const float tL = (satToneN < 0.0f) ? (dL * (1.0f + satToneN) + satToneL * (-satToneN))
                                           : (dL + (dL - satToneL) * satToneN * 0.65f);
        const float tR = (satToneN < 0.0f) ? (dR * (1.0f + satToneN) + satToneR * (-satToneN))
                                           : (dR + (dR - satToneR) * satToneN * 0.65f);
        const float comp = satTrim / (1.0f + satDriveN * 0.45f);
        const float satOutL = tL * comp;
        const float satOutR = tR * comp;
        const float satDiff = fabs(satOutL - wetL) + fabs(satOutR - wetR);
        if (satDiff * 0.5f > blkSat) blkSat = satDiff * 0.5f;

        wetL = wetL * (1.0f - satMixN) + satOutL * satMixN;
        wetR = wetR * (1.0f - satMixN) + satOutR * satMixN;
      }

      // Dry/Wet mix + Output Gain + optional musical Soft Clipper
      float yL = (dryL * (1.0f - mixWet) + wetL * mixWet) * outLin;
      float yR = (dryR * (1.0f - mixWet) + wetR * mixWet) * outLin;

      if (cfg.softClip) {
        yL = softClipSample(yL);
        yR = softClipSample(yR);
      }

      outL[i] = sanitize(yL);
      outR[i] = sanitize(yR);

      if (fabs(outL[i]) > blkOutL) blkOutL = fabs(outL[i]);
      if (fabs(outR[i]) > blkOutR) blkOutR = fabs(outR[i]);
      if (fabs(harmSig) > blkHarm) blkHarm = fabs(harmSig);
      if (fabs(subSig)  > blkSub)  blkSub  = fabs(subSig);

      const int wi = scopeWriteIdx;
      preRing[wi]  = 0.5f * (dryL + dryR);
      postRing[wi] = 0.5f * (outL[i] + outR[i]);
      harmRing[wi] = harmSig;
      subRing[wi]  = subSig;
      scopeWriteIdx = (wi + 1) & (SCOPE_LEN - 1);
    }

    // Smooth peak meters + live Dynamic-EQ visual excursion
    meterInL  = (blkInL  > meterInL)  ? blkInL  : (meterInL  * 0.85f + blkInL  * 0.15f);
    meterInR  = (blkInR  > meterInR)  ? blkInR  : (meterInR  * 0.85f + blkInR  * 0.15f);
    meterOutL = (blkOutL > meterOutL) ? blkOutL : (meterOutL * 0.85f + blkOutL * 0.15f);
    meterOutR = (blkOutR > meterOutR) ? blkOutR : (meterOutR * 0.85f + blkOutR * 0.15f);
    meterHarm = (blkHarm > meterHarm) ? blkHarm : (meterHarm * 0.84f + blkHarm * 0.16f);
    meterSub  = (blkSub  > meterSub)  ? blkSub  : (meterSub  * 0.84f + blkSub  * 0.16f);
    meterDisp = (blkDisp > meterDisp) ? blkDisp : (meterDisp * 0.84f + blkDisp * 0.16f);
    meterSat  = (blkSat  > meterSat)  ? blkSat  : (meterSat  * 0.84f + blkSat  * 0.16f);
    liveSubDynMul  = liveSubDynMul  * 0.72f + blkSubDyn  * 0.28f;
    liveHarmDynMul = liveHarmDynMul * 0.72f + blkHarmDyn * 0.28f;
  }

  private static float shapeSat(float x, SatMode mode) pure @nogc nothrow @safe {
    final switch (mode) {
      case SatMode.tape:
        return tanh(x) + 0.08f * (x / (1.0f + x * x));
      case SatMode.tube:
        return (x >= 0.0f) ? tanh(x * 1.05f) : (tanh(x * 1.48f) * 0.82f);
      case SatMode.soft:
        return x / (1.0f + fabs(x) * 0.85f);
      case SatMode.fold:
        return sin(clampF(x * 1.25f, -2.5f, 2.5f)) * 0.78f + tanh(x * 0.6f) * 0.35f;
    }
  }

  /// Analytic sub-resonator visual response in dB for GUI curve rendering.
  static float evalSubResonatorCurveDb(float hz, float subHz, float subResoPct, float subAmtPct) pure @nogc nothrow @safe {
    if (subAmtPct <= 0.1f) return 0.0f;
    const float r = hz / (subHz > 10.0f ? subHz : 10.0f);
    const float r2 = r * r;
    const float rN = clampF(subResoPct * 0.01f, 0.0f, 0.95f);
    const float q = 1.1f + rN * rN * 9.5f;
    const float denom = sqrt((1.0f - r2) * (1.0f - r2) + (r / q) * (r / q));
    const float bp = (r / q) / (denom > 1e-4f ? denom : 1e-4f);
    // Broad sub-octave foundation + sharp resonant peak at subHz
    const float bell = bp * (0.45f + 0.55f * rN);
    const float amt = clampF(subAmtPct * 0.01f, 0.0f, 1.0f);
    return bell * amt * (9.0f + 9.0f * rN);
  }

  /// Analytic upper-harmonics band envelope in dB for GUI curve rendering.
  static float evalHarmBandCurveDb(float hz, float xoverHz, float harmDecayPct, float harmIntPct) pure @nogc nothrow @safe {
    if (harmIntPct <= 0.1f) return 0.0f;
    const float hpHz = xoverHz * 1.32f;
    const float decN = clampF(harmDecayPct * 0.01f, 0.0f, 1.0f);
    const float lpHz = xoverHz * (2.6f + decN * 7.2f);
    const float rh = hz / (hpHz > 10.0f ? hpHz : 10.0f);
    const float rl = hz / (lpHz > 20.0f ? lpHz : 20.0f);
    const float hpMag = (rh * rh) / (1.0f + rh * rh);
    const float lpMag = 1.0f / (1.0f + rl * rl);
    const float amt = clampF(harmIntPct * 0.01f, 0.0f, 1.0f);
    return hpMag * lpMag * amt * 13.5f;
  }

  /// Unwrapped analytic phase shift in radians for KDR/EQ-style color-gradient Phase Backdrop + group delay!
  static float evalUnwrappedPhaseRad(float hz, ref const BassinConfig cfg) pure @nogc nothrow @safe {
    import std.math : atan2;
    float rad = 0.0f;

    // 1. LR4 crossover all-pass phase shift: -2 * atan2(sqrt(2)*r, 1 - r^2)
    const float rx = hz / (cfg.xoverFreq > 10.0f ? cfg.xoverFreq : 10.0f);
    rad += -2.0f * atan2(1.41421356f * rx, 1.0f - rx * rx);

    // 2. High-Q Sub Resonator phase shift (weighted by subAmount)
    const float subAmt = cfg.subEnabled ? clampF(cfg.subAmount * 0.01f, 0.0f, 1.0f) : 0.0f;
    if (subAmt > 0.01f) {
      const float rs = hz / (cfg.subFreq > 10.0f ? cfg.subFreq : 10.0f);
      const float rN = clampF(cfg.subReso * 0.01f, 0.0f, 0.95f);
      const float q = 1.1f + rN * rN * 9.5f;
      const float bpPhase = (cast(float) PI * 0.5f) - atan2(rs / q, 1.0f - rs * rs);
      const float prox = 1.0f / (1.0f + (rs - 1.0f) * (rs - 1.0f) * 2.5f);
      rad += bpPhase * subAmt * prox;
    }

    // 3. Sub-sonic 2nd-order Butterworth HPF phase shift
    const int hpfIdx = clampI(cast(int) cfg.subHpf, 0, 4);
    const float hpfHz = subHpfCutoffs[hpfIdx];
    if (hpfHz > 1.0f) {
      const float rh = hz / hpfHz;
      rad += cast(float) PI - atan2(1.41421356f * rh, 1.0f - rh * rh);
    }

    // 4. Multi-Stage All-Pass Disperser phase rotation: N * (-2 * atan2(r/Q, 1 - r^2))!
    if (cfg.dispEnabled && cfg.dispMix > 0.5f) {
      const int dIdx = clampI(cast(int) cfg.dispStages, 0, 7);
      const int nStages = dispStageCounts[dIdx];
      const float rd = hz / (cfg.dispFreq > 10.0f ? cfg.dispFreq : 10.0f);
      const float qD = clampF(cfg.dispPinch, 0.25f, 8.0f);
      const float mixW = clampF(cfg.dispMix * 0.01f, 0.0f, 1.0f);
      rad += cast(float) nStages * (-2.0f * atan2(rd / qD, 1.0f - rd * rd)) * mixW;
    }
    return rad;
  }

  /// Analytic wrapped phase shift in degrees [-180..+180] for KDR/EQ-style Phase View!
  static float evalPhaseDeg(float hz, ref const BassinConfig cfg) pure @nogc nothrow @safe {
    float deg = evalUnwrappedPhaseRad(hz, cfg) * (180.0f / cast(float) PI);
    while (deg >  180.0f) deg -= 360.0f;
    while (deg < -180.0f) deg += 360.0f;
    return deg;
  }

  private static float softClipSample(float x) pure @nogc nothrow @safe {
    const float ax = fabs(x);
    if (ax <= 0.72f) return x;
    const float sign = (x >= 0.0f) ? 1.0f : -1.0f;
    return sign * (0.72f + 0.28f * tanh((ax - 0.72f) / 0.28f));
  }

  private static float sanitize(float x) pure @nogc nothrow @safe {
    return isFinite(x) ? x : 0.0f;
  }

  private static float clampF(float v, float lo, float hi) pure @nogc nothrow @safe {
    return (v < lo) ? lo : ((v > hi) ? hi : v);
  }

  private static int clampI(int v, int lo, int hi) pure @nogc nothrow @safe {
    return (v < lo) ? lo : ((v > hi) ? hi : v);
  }
}

// =============================================================================
// DSP Unit Tests
// =============================================================================

unittest {
  BassinEngine eng;
  eng.init(48000.0);

  enum int N = 4096;
  float[N] inL, inR, outL, outR;

  // 1. Feed pure 60 Hz sine wave -> verify Upper Harmonics (120/180 Hz) are generated in harmOnly mode!
  foreach (i; 0 .. N) {
    const float s = 0.5f * sin(TWO_PI * 60.0f * cast(float) i / 48000.0f);
    inL[i] = s;
    inR[i] = s;
  }
  BassinConfig cfg;
  cfg.xoverFreq = 80.0f;
  cfg.harmIntensity = 75.0f;
  cfg.harmDecay = 65.0f;
  cfg.subAmount = 0.0f;
  cfg.monitorMode = MonitorMode.harmOnly;
  eng.processBlock(inL.ptr, inR.ptr, outL.ptr, outR.ptr, N, cfg);

  // Measure energy at 120 Hz (2nd harmonic) vs 60 Hz fundamental in last 2048 samples
  float re120 = 0.0f, im120 = 0.0f;
  foreach (i; N / 2 .. N) {
    const float ang = TWO_PI * 120.0f * cast(float) i / 48000.0f;
    re120 += outL[i] * cos(ang);
    im120 += outL[i] * sin(ang);
  }
  const float mag120 = sqrt(re120 * re120 + im120 * im120) / (N / 2);
  assert(mag120 > 0.02f, "Upper harmonics generator must produce strong 2nd harmonic at 120 Hz");

  // 2. Feed 90 Hz sine wave -> verify Resonant Sub-Bass (45 Hz sub-octave + resonator) in subOnly mode!
  eng.init(48000.0);
  foreach (i; 0 .. N) {
    const float s = 0.5f * sin(TWO_PI * 90.0f * cast(float) i / 48000.0f);
    inL[i] = s;
    inR[i] = s;
  }
  cfg.xoverFreq = 110.0f;
  cfg.subFreq = 45.0f;
  cfg.subReso = 80.0f;
  cfg.subAmount = 80.0f;
  cfg.subOctBlend = 85.0f;
  cfg.monitorMode = MonitorMode.subOnly;
  eng.processBlock(inL.ptr, inR.ptr, outL.ptr, outR.ptr, N, cfg);

  float re45 = 0.0f, im45 = 0.0f;
  foreach (i; N / 2 .. N) {
    const float ang = TWO_PI * 45.0f * cast(float) i / 48000.0f;
    re45 += outL[i] * cos(ang);
    im45 += outL[i] * sin(ang);
  }
  const float mag45 = sqrt(re45 * re45 + im45 * im45) / (N / 2);
  assert(mag45 > 0.03f, "Sub-octave + resonant sub generator must produce strong 45 Hz sub-bass");

  // 3. Bypass transparency + finite output check
  cfg.bypass = true;
  eng.processBlock(inL.ptr, inR.ptr, outL.ptr, outR.ptr, N, cfg);
  foreach (i; 0 .. N) {
    assert(fabs(outL[i] - inL[i]) < 1e-6f);
    assert(isFinite(outL[i]) && isFinite(outR[i]));
  }
}
