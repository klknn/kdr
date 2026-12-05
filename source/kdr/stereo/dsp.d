/**
 * kdr-stereo DSP Engine:
 * - Waves S1 Stereo Imager (Width, Asymmetry, Rotation, Blumlein Shuffler, Swap/Phase)
 * - Waves PS22 Mono-Compatible Stereo Maker (complementary alternating-band Side synthesis:
 *   mathematically 100% mono-compatible when L+R are summed!)
 * - Dedicated HAAS Stage (fractional precedence micro-delay, wet/dry mix, low/high tone shaping,
 *   and gentle anti-comb sinusoidal LFO modulation)
 * - Focus Stage (LR4 Bass Mono Maker + L/R Balance + Mid/Side Trim)
 * - Live iZotope-style Polar Level Radar (36 angular energy + peak-hold bins) + Lissajous buffer
 *
 * 100% @nogc nothrow real-time safe.
 *
 * Copyright: kdr 2026.
 * License: Boost License 1.0.
 */
module kdr.stereo.dsp;

import std.math : cos, sin, sqrt, pow, fabs, atan2, isFinite, PI;

import kdr.stereo.params;
import kdr.stereo.presets : StereoConfig;

private enum float PI_F = cast(float) PI;
private enum float TWO_PI = 2.0f * PI_F;

struct StereoBiquad {
  float b0 = 1.0f, b1 = 0.0f, b2 = 0.0f;
  float a1 = 0.0f, a2 = 0.0f;
  float z1 = 0.0f, z2 = 0.0f;

  @nogc nothrow pure @safe:

  void reset() { z1 = 0.0f; z2 = 0.0f; }

  void setLowPass(float freq, float q, float sr) {
    freq = clampFreq(freq, sr);
    const float w0 = TWO_PI * freq / sr;
    const float cs = cos(w0), sn = sin(w0), alpha = sn / (2.0f * q);
    const float inv = 1.0f / (1.0f + alpha);
    b0 = ((1.0f - cs) * 0.5f) * inv; b1 = (1.0f - cs) * inv; b2 = b0;
    a1 = (-2.0f * cs) * inv; a2 = (1.0f - alpha) * inv;
  }

  void setHighPass(float freq, float q, float sr) {
    freq = clampFreq(freq, sr);
    const float w0 = TWO_PI * freq / sr;
    const float cs = cos(w0), sn = sin(w0), alpha = sn / (2.0f * q);
    const float inv = 1.0f / (1.0f + alpha);
    b0 = ((1.0f + cs) * 0.5f) * inv; b1 = -(1.0f + cs) * inv; b2 = b0;
    a1 = (-2.0f * cs) * inv; a2 = (1.0f - alpha) * inv;
  }

  void setBandPass(float freq, float q, float sr) {
    freq = clampFreq(freq, sr);
    if (q < 0.2f) q = 0.2f;
    const float w0 = TWO_PI * freq / sr;
    const float cs = cos(w0), sn = sin(w0), alpha = sn / (2.0f * q);
    const float inv = 1.0f / (1.0f + alpha);
    b0 = alpha * inv; b1 = 0.0f; b2 = -alpha * inv;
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

struct StereoLR4 {
  StereoBiquad lp1, lp2, hp1, hp2;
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

struct StereoEngine {
  enum int SCOPE_LEN = 512;
  enum int RADAR_BINS = 36;      // 5° angular resolution across [-90° (-S) .. 0° (M) .. +90° (+S)]
  enum int MAX_PS22_BANDS = 16;
  enum int HAAS_BUF_LEN = 8192;  // > 42ms even at 192 kHz

  double sampleRate = 48000.0;

  // PS22 complementary alternating filter bank (applied to Mid -> injected into Side)
  StereoBiquad[MAX_PS22_BANDS] ps22Bp;
  float lastSpreadLow = -1.0f, lastSpreadHigh = -1.0f;
  int lastSpreadBands = -1;

  // S1 Blumlein Shuffler shelf on Side
  StereoBiquad shufflerShelf;
  float lastShufflerAmt = -1.0f, lastShufflerHz = -1.0f;

  // Dedicated Haas Micro-Delay + Tone Shaping + LFO
  float[HAAS_BUF_LEN] haasBufL = 0.0f;
  float[HAAS_BUF_LEN] haasBufR = 0.0f;
  int haasWriteIdx = 0;
  StereoBiquad haasHpL, haasHpR, haasLpL, haasLpR;
  float lastHaasLowCut = -1.0f, lastHaasHighCut = -1.0f;
  float haasLfoPhase = 0.0f;

  // Bass Mono Maker LR4 crossover
  StereoLR4 monoXoverL, monoXoverR;
  float lastMonoHz = -1.0f;

  // Live Lissajous ring buffer + iZotope-style Polar Level Radar bins
  float[SCOPE_LEN] vecRingL = 0.0f;
  float[SCOPE_LEN] vecRingR = 0.0f;
  int scopeWriteIdx = 0;

  float[RADAR_BINS] radarBins = 0.0f; // Smoothed live radial energy [0..1]
  float[RADAR_BINS] radarPeak = 0.0f; // Slower decaying peak-hold contour [0..1]

  float meterOutL = 0.0f, meterOutR = 0.0f;
  float meterCorr = 1.0f;     // Phase correlation [-1 .. +1]
  float meterWidth = 0.0f;    // Live stereo width [0 .. 1]
  float corrNum = 0.0f, corrDenL = 1e-6f, corrDenR = 1e-6f;

  @nogc nothrow:

  void init(double sr) {
    sampleRate = (sr > 8000.0) ? sr : 48000.0;
    foreach (k; 0 .. MAX_PS22_BANDS) ps22Bp[k].reset();
    shufflerShelf.reset();
    haasHpL.reset(); haasHpR.reset();
    haasLpL.reset(); haasLpR.reset();
    monoXoverL.reset(); monoXoverR.reset();
    haasBufL[] = 0.0f;
    haasBufR[] = 0.0f;
    haasWriteIdx = 0;
    haasLfoPhase = 0.0f;
    vecRingL[] = 0.0f;
    vecRingR[] = 0.0f;
    scopeWriteIdx = 0;
    radarBins[] = 0.0f;
    radarPeak[] = 0.0f;
    lastSpreadLow = -1.0f; lastSpreadHigh = -1.0f; lastSpreadBands = -1;
    lastShufflerAmt = -1.0f; lastShufflerHz = -1.0f;
    lastHaasLowCut = -1.0f; lastHaasHighCut = -1.0f;
    lastMonoHz = -1.0f;
    meterOutL = 0.0f; meterOutR = 0.0f;
    meterCorr = 1.0f; meterWidth = 0.0f;
    corrNum = 0.0f; corrDenL = 1e-6f; corrDenR = 1e-6f;
  }

  private void updateFilters(ref const StereoConfig cfg) {
    const float sr = cast(float) sampleRate;
    const int nBands = clampI(cfg.spreadBands, 4, MAX_PS22_BANDS);
    const float fLo = clampF(cfg.spreadLowHz, 60.0f, 1200.0f);
    const float fHi = clampF(cfg.spreadHighHz, fLo * 1.8f, sr * 0.42f);

    if (fabs(fLo - lastSpreadLow) > 0.5f || fabs(fHi - lastSpreadHigh) > 1.0f || nBands != lastSpreadBands) {
      const float octSpan = log2F(fHi / fLo);
      const float bwOct = (octSpan / cast(float) nBands) * 1.15f;
      const float q = clampF(1.414f / (bwOct > 0.12f ? bwOct : 0.12f), 1.2f, 9.0f);
      foreach (k; 0 .. nBands) {
        const float frac = (cast(float) k + 0.5f) / cast(float) nBands;
        const float fc = fLo * pow(fHi / fLo, frac);
        ps22Bp[k].setBandPass(fc, q, sr);
      }
      lastSpreadLow = fLo; lastSpreadHigh = fHi; lastSpreadBands = nBands;
    }

    if (fabs(cfg.shufflerAmt - lastShufflerAmt) > 0.1f || fabs(cfg.shufflerHz - lastShufflerHz) > 0.5f) {
      const float shDb = clampF(cfg.shufflerAmt * 0.01f, 0.0f, 1.0f) * 9.0f;
      shufflerShelf.setLowShelf(cfg.shufflerHz, shDb, sr);
      lastShufflerAmt = cfg.shufflerAmt; lastShufflerHz = cfg.shufflerHz;
    }

    if (fabs(cfg.haasLowCutHz - lastHaasLowCut) > 0.5f) {
      haasHpL.setHighPass(cfg.haasLowCutHz, 0.70710678f, sr);
      haasHpR.setHighPass(cfg.haasLowCutHz, 0.70710678f, sr);
      lastHaasLowCut = cfg.haasLowCutHz;
    }
    if (fabs(cfg.haasHighCutHz - lastHaasHighCut) > 1.0f) {
      haasLpL.setLowPass(cfg.haasHighCutHz, 0.70710678f, sr);
      haasLpR.setLowPass(cfg.haasHighCutHz, 0.70710678f, sr);
      lastHaasHighCut = cfg.haasHighCutHz;
    }

    if (fabs(cfg.monoFreqHz - lastMonoHz) > 0.2f) {
      monoXoverL.setCutoff(cfg.monoFreqHz, sr);
      monoXoverR.setCutoff(cfg.monoFreqHz, sr);
      lastMonoHz = cfg.monoFreqHz;
    }
  }

  void processBlock(
      const(float)* inL, const(float)* inR,
      float* outL, float* outR,
      int frames,
      ref const StereoConfig cfg) {
    if (frames <= 0) return;

    updateFilters(cfg);

    const float sr = cast(float) sampleRate;
    const int nBands = clampI(cfg.spreadBands, 4, MAX_PS22_BANDS);
    const float spreadN = clampF(cfg.spreadAmt * 0.01f, 0.0f, 1.0f);
    const float tiltN   = clampF(cfg.spreadTilt * 0.01f, -1.0f, 1.0f);
    const float widthN  = clampF(cfg.widthPct * 0.01f, 0.0f, 3.0f);
    const float rotRad  = clampF(cfg.rotDeg, -45.0f, 45.0f) * (PI_F / 180.0f);
    const float cosR = cos(rotRad), sinR = sin(rotRad);
    const float asymN   = clampF(cfg.asymDeg / 45.0f, -1.0f, 1.0f);

    // Haas parameters
    const float haasWet    = clampF(cfg.haasMix * 0.01f, 0.0f, 1.0f);
    const float haasBaseSmp = clampF(fabs(cfg.haasMs) * 0.001f * sr, 0.0f, cast(float)(HAAS_BUF_LEN - 16));
    const float haasModSmp  = clampF(cfg.haasModPct * 0.01f, 0.0f, 1.0f) * 0.0008f * sr; // up to ±0.8 ms
    const float haasLfoInc  = TWO_PI * 0.35f / sr;
    const bool haasDelL = cfg.haasEnabled && haasWet > 0.001f && (cfg.haasMs < -0.02f);
    const bool haasDelR = cfg.haasEnabled && haasWet > 0.001f && (cfg.haasMs >  0.02f);
    const bool haasUseHp = (cfg.haasLowCutHz > 25.0f);
    const bool haasUseLp = (cfg.haasHighCutHz < 19200.0f);

    // Focus parameters
    const float monoAmt = clampF(cfg.monoAmount * 0.01f, 0.0f, 1.0f);
    const float balN    = clampF(cfg.balancePct * 0.01f, -1.0f, 1.0f);
    const float balGainL = (balN > 0.0f) ? (1.0f - balN) : 1.0f;
    const float balGainR = (balN < 0.0f) ? (1.0f + balN) : 1.0f;
    const float midTrim  = pow(10.0f, clampF(cfg.midGainDb, -12.0f, 12.0f) / 20.0f);
    const float sideTrim = pow(10.0f, clampF(cfg.sideGainDb, -12.0f, 12.0f) / 20.0f);
    const bool useMsTrim = (fabs(cfg.midGainDb) > 0.05f || fabs(cfg.sideGainDb) > 0.05f);

    const float mixWet  = clampF(cfg.mixPct * 0.01f, 0.0f, 1.0f);
    const float outLin  = pow(10.0f, clampF(cfg.outGainDb, -24.0f, 12.0f) / 20.0f);

    float blkL = 0.0f, blkR = 0.0f;
    float blkMidE = 0.0f, blkSideE = 0.0f;
    float[RADAR_BINS] blkRadar = 0.0f;

    foreach (i; 0 .. frames) {
      const float dryL = sanitize(inL[i]);
      const float dryR = sanitize(inR[i]);

      if (cfg.bypass) {
        outL[i] = dryL;
        outR[i] = dryR;
        recordTelemetry(dryL, dryR, blkL, blkR, blkMidE, blkSideE, blkRadar);
        continue;
      }

      float xL = dryL;
      float xR = dryR;

      // 1. SPREADER (Waves PS22 mono-compatible alternating-band Side synthesis!)
      if (cfg.spreadEnabled && spreadN > 0.001f) {
        const float midIn = 0.5f * (xL + xR);
        float altSide = 0.0f;
        foreach (k; 0 .. nBands) {
          const float b = ps22Bp[k].process(midIn);
          const float sign = ((k & 1) == 0) ? 1.0f : -1.0f;
          const float bandFrac = (cast(float) k / cast(float)(nBands - 1)) * 2.0f - 1.0f;
          const float tiltW = 1.0f + tiltN * bandFrac * 0.5f;
          altSide += b * sign * tiltW;
        }
        const float ps22S = altSide * spreadN * 0.85f;
        xL += ps22S;
        xR -= ps22S;
      }

      // 2. IMAGER (Waves S1: Swap/Phase + Rotation + Asymmetry + Width + Blumlein Shuffler)
      if (cfg.imagerEnabled) {
        if (cfg.swapLR) { const float t = xL; xL = xR; xR = t; }
        if (cfg.invL) xL = -xL;
        if (cfg.invR) xR = -xR;

        const float rL = xL * cosR - xR * sinR;
        const float rR = xL * sinR + xR * cosR;

        float mid  = 0.5f * (rL + rR);
        float side = 0.5f * (rL - rR);

        if (cfg.shufflerAmt > 0.5f) side = shufflerShelf.process(side);
        side *= widthN;

        const float asymShift = asymN * 0.42f;
        xL = (mid * (1.0f - asymShift) + side);
        xR = (mid * (1.0f + asymShift) - side);
      }

      // 3. HAAS (Dedicated precedence micro-delay with tone shaping & subtle LFO anti-comb)
      haasBufL[haasWriteIdx] = xL;
      haasBufR[haasWriteIdx] = xR;
      if (haasDelL || haasDelR) {
        haasLfoPhase += haasLfoInc;
        if (haasLfoPhase >= TWO_PI) haasLfoPhase -= TWO_PI;
        const float modOffset = sin(haasLfoPhase) * haasModSmp;
        const float dSmp = clampF(haasBaseSmp + modOffset, 0.0f, cast(float)(HAAS_BUF_LEN - 4));
        if (haasDelL) {
          float dL = readFracDelay(haasBufL[], haasWriteIdx, dSmp);
          float loKeep = 0.0f;
          if (haasUseHp) { const float hp = haasHpL.process(dL); loKeep = xL - haasHpL.process(0.0f); dL = hp; }
          if (haasUseLp) dL = haasLpL.process(dL);
          // Re-inject dry low end below LowCut so sub-bass stays solid while highs get Haas delay!
          const float wetL = haasUseHp ? (dL + (xL - haasHpR.process(xL))) : dL;
          xL = xL * (1.0f - haasWet) + wetL * haasWet;
        } else if (haasDelR) {
          float dR = readFracDelay(haasBufR[], haasWriteIdx, dSmp);
          if (haasUseHp) dR = haasHpR.process(dR);
          if (haasUseLp) dR = haasLpR.process(dR);
          const float wetR = haasUseHp ? (dR + (xR - haasHpL.process(xR))) : dR;
          xR = xR * (1.0f - haasWet) + wetR * haasWet;
        }
      }
      haasWriteIdx = (haasWriteIdx + 1) & (HAAS_BUF_LEN - 1);

      // 4. FOCUS (LR4 Bass Mono Maker + M/S Trim + Balance)
      if (cfg.focusEnabled) {
        if (monoAmt > 0.001f) {
          float loL, hiL, loR, hiR;
          monoXoverL.split(xL, loL, hiL);
          monoXoverR.split(xR, loR, hiR);
          const float loMono = 0.5f * (loL + loR);
          xL = hiL + loL * (1.0f - monoAmt) + loMono * monoAmt;
          xR = hiR + loR * (1.0f - monoAmt) + loMono * monoAmt;
        }
        if (useMsTrim) {
          const float m = 0.5f * (xL + xR) * midTrim;
          const float s = 0.5f * (xL - xR) * sideTrim;
          xL = m + s;
          xR = m - s;
        }
        xL *= balGainL;
        xR *= balGainR;
      }

      // Dry/Wet Mix + Output Gain
      float yL = (dryL * (1.0f - mixWet) + xL * mixWet) * outLin;
      float yR = (dryR * (1.0f - mixWet) + xR * mixWet) * outLin;

      // Monitor solo (STEREO / MONO / SIDE)
      final switch (cfg.monitorMode) {
        case StereoMonitor.stereo: break;
        case StereoMonitor.mono:
          const float m = 0.5f * (yL + yR);
          yL = m; yR = m;
          break;
        case StereoMonitor.side:
          const float s = 0.5f * (yL - yR);
          yL = s; yR = -s;
          break;
      }

      outL[i] = sanitize(yL);
      outR[i] = sanitize(yR);
      recordTelemetry(outL[i], outR[i], blkL, blkR, blkMidE, blkSideE, blkRadar);
    }

    meterOutL = (blkL > meterOutL) ? blkL : (meterOutL * 0.85f + blkL * 0.15f);
    meterOutR = (blkR > meterOutR) ? blkR : (meterOutR * 0.85f + blkR * 0.15f);
    const float denom = sqrt(corrDenL * corrDenR);
    meterCorr = (denom > 1e-6f) ? clampF(corrNum / denom, -1.0f, 1.0f) : 1.0f;
    const float totE = blkMidE + blkSideE;
    const float wInst = (totE > 1e-6f) ? clampF(blkSideE / totE * 2.0f, 0.0f, 1.0f) : 0.0f;
    meterWidth = meterWidth * 0.80f + wInst * 0.20f;

    // Update iZotope-style Polar Level Radar angular bins + decaying peak-hold contour
    foreach (b; 0 .. RADAR_BINS) {
      const float v = clampF(blkRadar[b], 0.0f, 1.0f);
      radarBins[b] = (v > radarBins[b]) ? (radarBins[b] * 0.45f + v * 0.55f)
                                        : (radarBins[b] * 0.86f + v * 0.14f);
      if (radarBins[b] >= radarPeak[b]) radarPeak[b] = radarBins[b];
      else radarPeak[b] *= 0.965f;
    }
  }

  private void recordTelemetry(
      float yL, float yR,
      ref float blkL, ref float blkR,
      ref float blkMidE, ref float blkSideE,
      ref float[RADAR_BINS] blkRadar) {
    if (fabs(yL) > blkL) blkL = fabs(yL);
    if (fabs(yR) > blkR) blkR = fabs(yR);
    const float m = 0.5f * (yL + yR), s = 0.5f * (yL - yR);
    blkMidE  += m * m;
    blkSideE += s * s;

    enum float CORR_A = 0.002f;
    corrNum  = corrNum  * (1.0f - CORR_A) + (yL * yR) * CORR_A;
    corrDenL = corrDenL * (1.0f - CORR_A) + (yL * yL) * CORR_A;
    corrDenR = corrDenR * (1.0f - CORR_A) + (yR * yR) * CORR_A;

    // Polar radar angle in [-PI/2 (Left-out) .. 0 (M) .. +PI/2 (Right-out)]
    const float pm = (yL + yR) * 0.7071f;
    const float ps = (yR - yL) * 0.7071f;
    const float mag = sqrt(pm * pm + ps * ps);
    if (mag > 0.004f) {
      // Fold lower hemisphere into upper polar radar (standard iZotope Polar Level convention)
      const float ang = atan2(ps, fabs(pm)); // [-PI/2 .. +PI/2]
      const float normA = (ang + 0.5f * PI_F) / PI_F; // [0 .. 1]
      const int bin = clampI(cast(int)(normA * cast(float) RADAR_BINS), 0, RADAR_BINS - 1);
      // Perceptual soft-compressed radius so quiet details remain visible on the radar
      const float r = clampF(pow(mag * 1.15f, 0.55f), 0.0f, 1.0f);
      if (r > blkRadar[bin]) blkRadar[bin] = r;
    }

    const int wi = scopeWriteIdx;
    vecRingL[wi] = yL;
    vecRingR[wi] = yR;
    scopeWriteIdx = (wi + 1) & (SCOPE_LEN - 1);
  }

  /// Analytic PS22 alternating L/R pan curve in [-1..+1] for GUI pan-map visualization!
  static float evalPs22PanCurve(float hz, ref const StereoConfig cfg) pure @nogc nothrow @safe {
    if (!cfg.spreadEnabled || cfg.spreadAmt <= 0.5f) return 0.0f;
    const float fLo = clampF(cfg.spreadLowHz, 60.0f, 1200.0f);
    const float fHi = clampF(cfg.spreadHighHz, fLo * 1.8f, 18000.0f);
    if (hz < fLo * 0.6f || hz > fHi * 1.4f) return 0.0f;
    const float frac = (log2F(hz / fLo)) / (log2F(fHi / fLo));
    if (frac < -0.1f || frac > 1.1f) return 0.0f;
    const float env = (frac >= 0.0f && frac <= 1.0f) ? sin(frac * PI_F) : 0.0f;
    const int nBands = clampI(cfg.spreadBands, 4, MAX_PS22_BANDS);
    const float wave = sin(frac * cast(float) nBands * PI_F);
    return wave * (0.35f + 0.65f * env) * clampF(cfg.spreadAmt * 0.01f, 0.0f, 1.0f);
  }

  private static float readFracDelay(const(float)[] buf, int wr, float delaySmp) pure @nogc nothrow @safe {
    const int d0 = cast(int) delaySmp;
    const float f = delaySmp - cast(float) d0;
    const int i0 = (wr - d0) & (HAAS_BUF_LEN - 1);
    const int i1 = (wr - d0 - 1) & (HAAS_BUF_LEN - 1);
    return buf[i0] * (1.0f - f) + buf[i1] * f;
  }

  private static float log2F(float x) pure @nogc nothrow @safe {
    import std.math : log2;
    return log2((x > 1e-6f) ? x : 1e-6f);
  }
  private static float sanitize(float x) pure @nogc nothrow @safe { return isFinite(x) ? x : 0.0f; }
  private static float clampF(float v, float lo, float hi) pure @nogc nothrow @safe { return (v < lo) ? lo : ((v > hi) ? hi : v); }
  private static int clampI(int v, int lo, int hi) pure @nogc nothrow @safe { return (v < lo) ? lo : ((v > hi) ? hi : v); }
}

// =============================================================================
// DSP Unit Tests (PS22 Mono-Compatibility + S1 Width + Haas Delay + Polar Radar)
// =============================================================================

unittest {
  StereoEngine eng;
  eng.init(48000.0);
  enum int N = 2048;
  float[N] inL, inR, outL, outR;

  // Feed a pure MONO multi-harmonic chord (250 Hz + 600 Hz + 1400 Hz)
  foreach (i; 0 .. N) {
    const float t = cast(float) i / 48000.0f;
    const float s = 0.25f * sin(TWO_PI * 250.0f * t)
                  + 0.20f * sin(TWO_PI * 600.0f * t)
                  + 0.15f * sin(TWO_PI * 1400.0f * t);
    inL[i] = s;
    inR[i] = s;
  }

  // 1. PS22 Mono-to-Stereo: must create strong stereo difference AND sum to exact mono!
  StereoConfig cfg;
  cfg.imagerEnabled = false;
  cfg.haasEnabled = false;
  cfg.focusEnabled = false;
  cfg.spreadEnabled = true;
  cfg.spreadAmt = 85.0f;
  cfg.spreadLowHz = 160.0f;
  cfg.spreadHighHz = 8000.0f;
  cfg.spreadBands = 10;
  eng.processBlock(inL.ptr, inR.ptr, outL.ptr, outR.ptr, N, cfg);

  float maxSide = 0.0f, maxMonoErr = 0.0f;
  foreach (i; N / 2 .. N) {
    const float side = fabs(0.5f * (outL[i] - outR[i]));
    const float monoSum = 0.5f * (outL[i] + outR[i]);
    const float err = fabs(monoSum - inL[i]);
    if (side > maxSide) maxSide = side;
    if (err > maxMonoErr) maxMonoErr = err;
  }
  assert(maxSide > 0.05f, "PS22 Spreader must generate vivid stereo width from a mono source");
  assert(maxMonoErr < 1e-5f, "PS22 Spreader must be mathematically 100% mono-compatible when summed L+R!");

  // Polar Radar must populate non-zero angular bins
  float maxRadar = 0.0f;
  foreach (b; 0 .. StereoEngine.RADAR_BINS) {
    if (eng.radarBins[b] > maxRadar) maxRadar = eng.radarBins[b];
  }
  assert(maxRadar > 0.2f, "Polar Radar bins must capture stereo energy");

  // 2. Haas Effect: mono impulse with +10 ms Haas delay must delay R by ~480 samples!
  eng.init(48000.0);
  inL[] = 0.0f; inR[] = 0.0f;
  inL[10] = 1.0f; inR[10] = 1.0f;
  cfg.spreadEnabled = false;
  cfg.haasEnabled = true;
  cfg.haasMs = 10.0f;
  cfg.haasMix = 100.0f;
  cfg.haasLowCutHz = 20.0f;
  cfg.haasHighCutHz = 20000.0f;
  cfg.haasModPct = 0.0f;
  eng.processBlock(inL.ptr, inR.ptr, outL.ptr, outR.ptr, N, cfg);
  assert(fabs(outL[10] - 1.0f) < 1e-5f, "Undelayed L channel must pass impulse immediately");
  assert(fabs(outR[10]) < 1e-5f, "Delayed R channel must be silent at t=10");
  assert(fabs(outR[490] - 1.0f) < 0.02f, "Delayed R channel must peak at t=10+480 (10 ms @ 48 kHz)");

  // 3. S1 Width = 0% must collapse a hard-panned signal to pure mono
  eng.init(48000.0);
  foreach (i; 0 .. N) { inL[i] = 0.5f * sin(TWO_PI * 440.0f * cast(float) i / 48000.0f); inR[i] = 0.0f; }
  cfg.haasEnabled = false;
  cfg.imagerEnabled = true;
  cfg.widthPct = 0.0f;
  eng.processBlock(inL.ptr, inR.ptr, outL.ptr, outR.ptr, N, cfg);
  foreach (i; 0 .. N) {
    assert(fabs(outL[i] - outR[i]) < 1e-6f, "Width=0% must collapse stereo to mono");
  }
}
