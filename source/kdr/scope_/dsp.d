/**
 * ScopeEngine: Pure zero-latency pass-through metering & analysis engine for kdr-scope.
 *
 * Computes simultaneously in real time (100% @nogc nothrow):
 * - 1024-pt Hann-windowed radix-2 FFT -> 128-bin log spectrum + peak hold + 32x32 3D waterfall
 * - Stereo Sound Field polar vectorscope ring buffer (256 samples) + phase correlation (-1..+1) + balance
 * - ITU-R BS.1770-4 K-weighted Loudness: Momentary (400 ms), Short-Term (3 s), Gated Integrated, LRA
 * - 4x Hermite oversampled True-Peak (dBTP) + Sample Peak + RMS for L & R
 * - 180-point scrolling Loudness History ring buffer (Momentary / Short-Term / Integrated)
 *
 * Copyright: kdr 2026.
 * License: Boost License 1.0.
 */
module kdr.scope_.dsp;

import core.atomic : atomicStore, atomicLoad;
import std.math : cos, sin, exp, log, log10, pow, sqrt, fabs, PI;

private enum float PI_F = cast(float) PI;

@nogc nothrow pure @safe {
  float clampF(float x, float lo, float hi) {
    return (x < lo) ? lo : ((x > hi) ? hi : x);
  }
  float linToDb(float x) {
    if (x <= 1e-6f) return -120.0f;
    return 20.0f * log10(x);
  }
}

/// 2nd-order Direct Form II Transposed biquad (used for ITU-R BS.1770 K-weighting).
struct ScopeBiquad {
  float b0 = 1.0f, b1 = 0.0f, b2 = 0.0f;
  float a1 = 0.0f, a2 = 0.0f;
  float z1 = 0.0f, z2 = 0.0f;

  @nogc nothrow pure @safe:
  void clear() { z1 = 0.0f; z2 = 0.0f; }

  float process(float x) {
    const float y = b0 * x + z1;
    z1 = b1 * x - a1 * y + z2;
    z2 = b2 * x - a2 * y;
    return y;
  }

  void setHighShelf(float fs, float fc, float gainDb, float q) {
    const float A = pow(10.0f, gainDb / 40.0f);
    const float w0 = 2.0f * PI_F * clampF(fc, 20.0f, fs * 0.45f) / fs;
    const float cw = cos(w0);
    const float sw = sin(w0);
    const float alpha = sw / (2.0f * q);
    const float twoSqrtAAlpha = 2.0f * sqrt(A) * alpha;
    const float a0 = (A + 1.0f) - (A - 1.0f) * cw + twoSqrtAAlpha;
    const float invA0 = 1.0f / a0;
    b0 = (A * ((A + 1.0f) + (A - 1.0f) * cw + twoSqrtAAlpha)) * invA0;
    b1 = (-2.0f * A * ((A - 1.0f) + (A + 1.0f) * cw)) * invA0;
    b2 = (A * ((A + 1.0f) + (A - 1.0f) * cw - twoSqrtAAlpha)) * invA0;
    a1 = (2.0f * ((A - 1.0f) - (A + 1.0f) * cw)) * invA0;
    a2 = ((A + 1.0f) - (A - 1.0f) * cw - twoSqrtAAlpha) * invA0;
  }

  void setHighPass(float fs, float fc, float q) {
    const float w0 = 2.0f * PI_F * clampF(fc, 10.0f, fs * 0.45f) / fs;
    const float cw = cos(w0);
    const float sw = sin(w0);
    const float alpha = sw / (2.0f * q);
    const float invA0 = 1.0f / (1.0f + alpha);
    b0 = (1.0f + cw) * 0.5f * invA0;
    b1 = -(1.0f + cw) * invA0;
    b2 = (1.0f + cw) * 0.5f * invA0;
    a1 = (-2.0f * cw) * invA0;
    a2 = (1.0f - alpha) * invA0;
  }
}

/// 4x Catmull-Rom cubic Hermite inter-sample True-Peak estimator per channel.
struct TruePeak4x {
  float x0 = 0.0f, x1 = 0.0f, x2 = 0.0f, x3 = 0.0f;

  @nogc nothrow pure @safe:
  void reset() { x0 = 0.0f; x1 = 0.0f; x2 = 0.0f; x3 = 0.0f; }

  float pushAndMax(float s) {
    x0 = x1; x1 = x2; x2 = x3; x3 = s;
    float pk = fabs(x2);
    static immutable float[3] ts = [0.25f, 0.50f, 0.75f];
    foreach (t; ts) {
      const float t2 = t * t;
      const float t3 = t2 * t;
      const float v = 0.5f * (
        (2.0f * x1)
        + (-x0 + x2) * t
        + (2.0f * x0 - 5.0f * x1 + 4.0f * x2 - x3) * t2
        + (-x0 + 3.0f * x1 - 3.0f * x2 + x3) * t3
      );
      const float av = fabs(v);
      if (av > pk) pk = av;
    }
    return pk;
  }
}

/// Complete real-time analysis & metering engine.
struct ScopeEngine {
  enum int FFT_N       = 1024;
  enum int SPEC_BINS   = 128;
  enum int SPEC3D_T    = 32;
  enum int SPEC3D_B    = 32;
  enum int VEC_LEN     = 256;
  enum int HIST_LEN    = 540; // ~108 s at 0.2 s/frame

  float sr = 48000.0f;
  bool frozen = false;
  int fftSpeed = 1; // 0=FAST, 1=MED, 2=SLOW
  float truePeakCeilDb = -1.0f;

  // --- Atomic instant meters for GUI ---
  shared float peakL        = 0.0f;
  shared float peakR        = 0.0f;
  shared float rmsL         = 0.0f;
  shared float rmsR         = 0.0f;
  shared float truePeakL    = 0.0f;
  shared float truePeakR    = 0.0f;
  shared float maxTruePeakDb = -120.0f;
  shared float maxPeakLDb   = -120.0f;
  shared float maxPeakRDb   = -120.0f;
  shared int   truePeakClips = 0;
  shared float psrDb        = 0.0f; // Peak-to-Short-Term Loudness Ratio
  shared float plrDb        = 0.0f; // Peak-to-Integrated Loudness Ratio
  shared float correlation  = 1.0f;
  shared float balance      = 0.0f; // -1 (L) .. +1 (R)
  shared float stereoWidth  = 0.0f; // 0..200% (0=mono, 100=equal M/S, 200=pure side)

  // --- Loudness (ITU-R BS.1770-4) ---
  shared float lufsMomentary  = -70.0f;
  shared float lufsShortTerm  = -70.0f;
  shared float lufsIntegrated = -70.0f;
  shared float lufsLra        = 0.0f;

  // --- Spectrum Analyzer (128 log bins, dB -90..0) ---
  float[SPEC_BINS] specDb     = -90.0f;
  float[SPEC_BINS] specPeakDb = -90.0f;
  float[SPEC_BINS] specMidDb  = -90.0f;
  float[SPEC_BINS] specSideDb = -90.0f;
  float[SPEC_BINS] specLDb    = -90.0f;
  float[SPEC_BINS] specRDb    = -90.0f;

  // --- 8-Band Multiband Phase Correlation (-1..+1) ---
  enum int CORR_BANDS = 8;
  float[CORR_BANDS] bandCorr = 1.0f;

  // --- 3D Spectrogram Waterfall (32 time slices x 32 log bands, dB -72..0) ---
  float[SPEC3D_B][SPEC3D_T] spec3dHist;
  shared int spec3dHead = 0;

  // --- Sound Field Polar Vectorscope Ring ---
  float[VEC_LEN] vecL = 0.0f;
  float[VEC_LEN] vecR = 0.0f;
  shared int vecHead = 0;

  // --- Loudness History Ring (180 frames, ~0.2 s/step = 36 s window) ---
  float[HIST_LEN] histMom = -70.0f;
  float[HIST_LEN] histSht = -70.0f;
  float[HIST_LEN] histInt = -70.0f;
  shared int histHead = 0;

  // --- Internal DSP state ---
  private {
    ScopeBiquad kShelfL, kShelfR;
    ScopeBiquad kHpL,    kHpR;
    TruePeak4x  tpL,     tpR;

    // 100 ms gating blocks (4 blocks = 400 ms Momentary, 30 blocks = 3.0 s Short-Term)
    float[30] blockMs = 0.0f;
    int blockIdx = 0;
    float blockAcc = 0.0f;
    int blockCount = 0;
    int blockLenSamples = 4800;

    // Gated Integrated LUFS histogram (-70..0 LUFS in 0.5 dB bins -> 141 bins)
    enum int LUFS_BINS = 141;
    uint[LUFS_BINS] intHist = 0;
    uint[LUFS_BINS] lraHist = 0;
    uint intTotalBlocks = 0;
    uint lraTotalBlocks = 0;
    int histSubDiv = 0;

    // Stereo correlation & balance smoothers
    float corrLL = 1e-6f, corrRR = 1e-6f, corrLR = 1e-6f;
    float rmsAccL = 0.0f, rmsAccR = 0.0f;
    float rmsAccM = 0.0f, rmsAccS = 0.0f;
    float corrAlpha = 0.999f;

    // Dual-channel FFT capture buffer & workspace
    float[FFT_N] fftRingL = 0.0f;
    float[FFT_N] fftRingR = 0.0f;
    int fftWritePos = 0;
    int fftHopCounter = 0;
    float[FFT_N] fftReL = 0.0f;
    float[FFT_N] fftImL = 0.0f;
    float[FFT_N] fftReR = 0.0f;
    float[FFT_N] fftImR = 0.0f;
    float[FFT_N] hannWin = 0.0f;
    bool hannInit = false;

    int vecDecim = 0;
  }

  @nogc nothrow:

  void reset(float sampleRate) {
    sr = clampF(sampleRate, 8000.0f, 384000.0f);

    // ITU-R BS.1770-4 K-weighting cascade
    kShelfL.setHighShelf(sr, 1681.97f, 4.0f, 0.7071f);
    kShelfR.setHighShelf(sr, 1681.97f, 4.0f, 0.7071f);
    kHpL.setHighPass(sr, 38.135f, 0.5003f);
    kHpR.setHighPass(sr, 38.135f, 0.5003f);
    kShelfL.clear(); kShelfR.clear();
    kHpL.clear();    kHpR.clear();

    tpL.reset();
    tpR.reset();

    blockLenSamples = cast(int)(sr * 0.1f); // 100 ms blocks
    if (blockLenSamples < 64) blockLenSamples = 64;
    corrAlpha = exp(-1.0f / (sr * 0.12f));

    if (!hannInit) {
      foreach (i; 0 .. FFT_N) {
        hannWin[i] = 0.5f - 0.5f * cos(2.0f * PI_F * cast(float) i / cast(float)(FFT_N - 1));
      }
      hannInit = true;
    }

    resetMeters();
  }

  void resetMeters() {
    atomicStore(peakL, 0.0f);
    atomicStore(peakR, 0.0f);
    atomicStore(rmsL, 0.0f);
    atomicStore(rmsR, 0.0f);
    atomicStore(truePeakL, 0.0f);
    atomicStore(truePeakR, 0.0f);
    atomicStore(maxTruePeakDb, -120.0f);
    atomicStore(maxPeakLDb, -120.0f);
    atomicStore(maxPeakRDb, -120.0f);
    atomicStore(truePeakClips, 0);
    atomicStore(psrDb, 0.0f);
    atomicStore(plrDb, 0.0f);
    atomicStore(correlation, 1.0f);
    atomicStore(balance, 0.0f);
    atomicStore(stereoWidth, 0.0f);

    atomicStore(lufsMomentary, -70.0f);
    atomicStore(lufsShortTerm, -70.0f);
    atomicStore(lufsIntegrated, -70.0f);
    atomicStore(lufsLra, 0.0f);

    blockMs[] = 0.0f;
    blockIdx = 0;
    blockAcc = 0.0f;
    blockCount = 0;
    intHist[] = 0;
    lraHist[] = 0;
    intTotalBlocks = 0;
    lraTotalBlocks = 0;
    histSubDiv = 0;

    corrLL = 1e-6f; corrRR = 1e-6f; corrLR = 1e-6f;
    rmsAccL = 0.0f; rmsAccR = 0.0f;
    rmsAccM = 0.0f; rmsAccS = 0.0f;

    specDb[] = -90.0f;
    specPeakDb[] = -90.0f;
    specMidDb[] = -90.0f;
    specSideDb[] = -90.0f;
    specLDb[] = -90.0f;
    specRDb[] = -90.0f;
    bandCorr[] = 1.0f;
    foreach (t; 0 .. SPEC3D_T)
      foreach (b; 0 .. SPEC3D_B)
        spec3dHist[t][b] = -72.0f;
    atomicStore(spec3dHead, 0);

    vecL[] = 0.0f;
    vecR[] = 0.0f;
    atomicStore(vecHead, 0);

    histMom[] = -70.0f;
    histSht[] = -70.0f;
    histInt[] = -70.0f;
    atomicStore(histHead, 0);

    fftRingL[] = 0.0f;
    fftRingR[] = 0.0f;
    fftWritePos = 0;
    fftHopCounter = 0;
  }

  void resetPeakHoldOnly() {
    atomicStore(maxTruePeakDb, -120.0f);
    atomicStore(maxPeakLDb, -120.0f);
    atomicStore(maxPeakRDb, -120.0f);
    atomicStore(truePeakClips, 0);
    specPeakDb[] = -90.0f;
  }

  void processBlock(const(float)* inL, const(float)* inR, float* outL, float* outR, int frames) {
    // Pure zero-latency pass-through!
    if (outL !is inL) {
      foreach (i; 0 .. frames) outL[i] = inL[i];
    }
    if (outR !is inR) {
      foreach (i; 0 .. frames) outR[i] = inR[i];
    }

    if (frozen || frames <= 0) return;

    float blkPkL = 0.0f, blkPkR = 0.0f;
    float blkTpL = 0.0f, blkTpR = 0.0f;
    const float oneMinusA = 1.0f - corrAlpha;

    foreach (i; 0 .. frames) {
      const float l = inL[i];
      const float r = inR[i];
      const float al = fabs(l);
      const float ar = fabs(r);
      if (al > blkPkL) blkPkL = al;
      if (ar > blkPkR) blkPkR = ar;

      // 4x True Peak
      const float tpl = tpL.pushAndMax(l);
      const float tpr = tpR.pushAndMax(r);
      if (tpl > blkTpL) blkTpL = tpl;
      if (tpr > blkTpR) blkTpR = tpr;

      // RMS, Mid/Side width & Stereo correlation / balance
      const float mSig = 0.5f * (l + r);
      const float sSig = 0.5f * (r - l);
      rmsAccL = corrAlpha * rmsAccL + oneMinusA * (l * l);
      rmsAccR = corrAlpha * rmsAccR + oneMinusA * (r * r);
      rmsAccM = corrAlpha * rmsAccM + oneMinusA * (mSig * mSig);
      rmsAccS = corrAlpha * rmsAccS + oneMinusA * (sSig * sSig);
      corrLL  = corrAlpha * corrLL  + oneMinusA * (l * l);
      corrRR  = corrAlpha * corrRR  + oneMinusA * (r * r);
      corrLR  = corrAlpha * corrLR  + oneMinusA * (l * r);

      // K-weighted energy for BS.1770 LUFS
      const float kl = kHpL.process(kShelfL.process(l));
      const float kr = kHpR.process(kShelfR.process(r));
      blockAcc += (kl * kl + kr * kr);
      blockCount++;
      if (blockCount >= blockLenSamples) {
        finishLoudnessBlock();
      }

      // Vectorscope decimation (store every 2nd sample for dense 256-pt cloud)
      if ((vecDecim++ & 1) == 0) {
        const int vh = atomicLoad(vecHead);
        vecL[vh] = l;
        vecR[vh] = r;
        atomicStore(vecHead, (vh + 1) & (VEC_LEN - 1));
      }

      // Dual-channel FFT ring capture
      fftRingL[fftWritePos] = l;
      fftRingR[fftWritePos] = r;
      fftWritePos = (fftWritePos + 1) & (FFT_N - 1);
      fftHopCounter++;
      if (fftHopCounter >= 512) {
        fftHopCounter = 0;
        computeFftFrame();
      }
    }

    // Publish block meters atomically
    atomicStore(peakL, blkPkL);
    atomicStore(peakR, blkPkR);
    atomicStore(truePeakL, blkTpL);
    atomicStore(truePeakR, blkTpR);
    atomicStore(rmsL, sqrt(rmsAccL));
    atomicStore(rmsR, sqrt(rmsAccR));

    const float pkLDb = linToDb(blkPkL);
    const float pkRDb = linToDb(blkPkR);
    const float tpDb  = linToDb((blkTpL > blkTpR) ? blkTpL : blkTpR);
    if (pkLDb > atomicLoad(maxPeakLDb)) atomicStore(maxPeakLDb, pkLDb);
    if (pkRDb > atomicLoad(maxPeakRDb)) atomicStore(maxPeakRDb, pkRDb);
    if (tpDb  > atomicLoad(maxTruePeakDb)) atomicStore(maxTruePeakDb, tpDb);
    if (tpDb  > truePeakCeilDb) {
      atomicStore(truePeakClips, atomicLoad(truePeakClips) + 1);
    }

    // Dynamics metrics: PSR (Peak-to-Short-Term) and PLR (Peak-to-Integrated)
    const float sht = atomicLoad(lufsShortTerm);
    const float intL = atomicLoad(lufsIntegrated);
    if (sht > -65.0f && tpDb > -65.0f) {
      const float instPsr = clampF(tpDb - sht, 0.0f, 36.0f);
      const float prevPsr = atomicLoad(psrDb);
      atomicStore(psrDb, (prevPsr <= 0.01f) ? instPsr : (prevPsr * 0.85f + instPsr * 0.15f));
    }
    const float maxTp = atomicLoad(maxTruePeakDb);
    if (intL > -65.0f && maxTp > -65.0f) {
      atomicStore(plrDb, clampF(maxTp - intL, 0.0f, 36.0f));
    }

    const float denom = sqrt(corrLL * corrRR) + 1e-9f;
    atomicStore(correlation, clampF(corrLR / denom, -1.0f, 1.0f));

    const float rSum = sqrt(rmsAccL) + sqrt(rmsAccR) + 1e-7f;
    atomicStore(balance, clampF((sqrt(rmsAccR) - sqrt(rmsAccL)) / rSum, -1.0f, 1.0f));

    const float rM = sqrt(rmsAccM);
    const float rS = sqrt(rmsAccS);
    atomicStore(stereoWidth, clampF((rS / (rM + rS + 1e-7f)) * 200.0f, 0.0f, 200.0f));
  }

  private void finishLoudnessBlock() {
    const float ms = blockAcc / cast(float) blockCount;
    blockAcc = 0.0f;
    blockCount = 0;

    blockMs[blockIdx] = ms;
    blockIdx = (blockIdx + 1) % 30;

    // 400 ms Momentary (last 4 blocks)
    float momSum = 0.0f;
    foreach (k; 0 .. 4) {
      momSum += blockMs[(blockIdx + 30 - 1 - k) % 30];
    }
    const float momMs = momSum * 0.25f;
    const float momLufs = (momMs > 1e-10f) ? (-0.691f + 10.0f * log10(momMs)) : -70.0f;
    atomicStore(lufsMomentary, clampF(momLufs, -70.0f, 6.0f));

    // 3.0 s Short-Term (all 30 blocks)
    float shtSum = 0.0f;
    foreach (k; 0 .. 30) shtSum += blockMs[k];
    const float shtMs = shtSum / 30.0f;
    const float shtLufs = (shtMs > 1e-10f) ? (-0.691f + 10.0f * log10(shtMs)) : -70.0f;
    atomicStore(lufsShortTerm, clampF(shtLufs, -70.0f, 6.0f));

    // Gated Integrated LUFS (-70 LUFS absolute gate, -10 LU relative gate)
    if (momLufs > -70.0f) {
      const int bin = cast(int) clampF((momLufs + 70.0f) * 2.0f + 0.5f, 0.0f, cast(float)(LUFS_BINS - 1));
      intHist[bin]++;
      intTotalBlocks++;

      // Pass 1: ungated mean energy above -70 LUFS
      double eSum = 0.0;
      foreach (b; 0 .. LUFS_BINS) {
        if (intHist[b] == 0) continue;
        const double lDb = -70.0 + cast(double) b * 0.5;
        eSum += cast(double) intHist[b] * pow(10.0, (lDb + 0.691) / 10.0);
      }
      const double meanL = -0.691 + 10.0 * log10((eSum / cast(double) intTotalBlocks) + 1e-12);
      const double relGate = meanL - 10.0;

      // Pass 2: relative-gated mean
      double gSum = 0.0;
      uint gCnt = 0;
      foreach (b; 0 .. LUFS_BINS) {
        if (intHist[b] == 0) continue;
        const double lDb = -70.0 + cast(double) b * 0.5;
        if (lDb >= relGate) {
          gSum += cast(double) intHist[b] * pow(10.0, (lDb + 0.691) / 10.0);
          gCnt += intHist[b];
        }
      }
      if (gCnt > 0) {
        const float intL = cast(float)(-0.691 + 10.0 * log10((gSum / cast(double) gCnt) + 1e-12));
        atomicStore(lufsIntegrated, clampF(intL, -70.0f, 6.0f));
      }
    }

    // Loudness Range (LRA) from Short-Term histogram (10th to 95th percentile above -70 LUFS)
    if (shtLufs > -70.0f) {
      const int bin = cast(int) clampF((shtLufs + 70.0f) * 2.0f + 0.5f, 0.0f, cast(float)(LUFS_BINS - 1));
      lraHist[bin]++;
      lraTotalBlocks++;
      if (lraTotalBlocks >= 4) {
        const uint p10Target = cast(uint)(lraTotalBlocks * 0.10f);
        const uint p95Target = cast(uint)(lraTotalBlocks * 0.95f);
        uint acc = 0;
        float l10 = -70.0f, l95 = -70.0f;
        bool got10 = false;
        foreach (b; 0 .. LUFS_BINS) {
          acc += lraHist[b];
          const float lDb = -70.0f + cast(float) b * 0.5f;
          if (!got10 && acc >= p10Target) { l10 = lDb; got10 = true; }
          if (acc >= p95Target) { l95 = lDb; break; }
        }
        atomicStore(lufsLra, clampF(l95 - l10, 0.0f, 40.0f));
      }
    }

    // Push to Loudness History every 200 ms (every 2 blocks)
    histSubDiv++;
    if (histSubDiv >= 2) {
      histSubDiv = 0;
      const int hh = atomicLoad(histHead);
      histMom[hh] = atomicLoad(lufsMomentary);
      histSht[hh] = atomicLoad(lufsShortTerm);
      histInt[hh] = atomicLoad(lufsIntegrated);
      atomicStore(histHead, (hh + 1) % HIST_LEN);
    }
  }

  private static void runRadix2Fft(ref float[FFT_N] re, ref float[FFT_N] im) pure @safe {
    int j = 0;
    foreach (i; 1 .. FFT_N) {
      int bit = FFT_N >> 1;
      for (; (j & bit) != 0; bit >>= 1) j ^= bit;
      j ^= bit;
      if (i < j) {
        const float tr = re[i]; re[i] = re[j]; re[j] = tr;
        const float ti = im[i]; im[i] = im[j]; im[j] = ti;
      }
    }
    for (int len = 2; len <= FFT_N; len <<= 1) {
      const float ang = -2.0f * PI_F / cast(float) len;
      const float wLenR = cos(ang);
      const float wLenI = sin(ang);
      const int half = len >> 1;
      for (int i = 0; i < FFT_N; i += len) {
        float wR = 1.0f, wI = 0.0f;
        foreach (k; 0 .. half) {
          const int u = i + k;
          const int v = u + half;
          const float vr = re[v] * wR - im[v] * wI;
          const float vi = re[v] * wI + im[v] * wR;
          re[v] = re[u] - vr;
          im[v] = im[u] - vi;
          re[u] += vr;
          im[u] += vi;
          const float nextR = wR * wLenR - wI * wLenI;
          wI = wR * wLenI + wI * wLenR;
          wR = nextR;
        }
      }
    }
  }

  private void computeFftFrame() {
    foreach (i; 0 .. FFT_N) {
      const int idx = (fftWritePos + i) & (FFT_N - 1);
      const float w = hannWin[i];
      fftReL[i] = fftRingL[idx] * w;
      fftImL[i] = 0.0f;
      fftReR[i] = fftRingR[idx] * w;
      fftImR[i] = 0.0f;
    }

    runRadix2Fft(fftReL, fftImL);
    runRadix2Fft(fftReR, fftImR);

    const float smooth = (fftSpeed == 0) ? 0.35f : ((fftSpeed == 1) ? 0.65f : 0.84f);
    const float peakFall = (fftSpeed == 0) ? 0.55f : ((fftSpeed == 1) ? 0.22f : 0.10f);
    const float invNorm = 2.0f / cast(float) FFT_N;
    const float nyq = sr * 0.5f;
    const float fMin = 20.0f;
    const float fMax = (nyq < 20000.0f) ? nyq : 20000.0f;
    const float logRatio = log(fMax / fMin);

    // 1. Update 128-bin log Spectrum Analyzer (L+R, Mid, Side, L, R) + Peak Hold
    foreach (b; 0 .. SPEC_BINS) {
      const float u0 = cast(float) b / cast(float) SPEC_BINS;
      const float u1 = cast(float)(b + 1) / cast(float) SPEC_BINS;
      const float f0 = fMin * exp(u0 * logRatio);
      const float f1 = fMin * exp(u1 * logRatio);
      int k0 = cast(int)(f0 * cast(float) FFT_N / sr);
      int k1 = cast(int)(f1 * cast(float) FFT_N / sr);
      if (k0 < 1) k0 = 1;
      if (k1 <= k0) k1 = k0 + 1;
      if (k1 > FFT_N / 2) k1 = FFT_N / 2;

      float maxM2 = 0.0f, maxS2 = 0.0f, maxL2 = 0.0f, maxR2 = 0.0f;
      foreach (k; k0 .. k1) {
        const float lR = fftReL[k], lI = fftImL[k];
        const float rR = fftReR[k], rI = fftImR[k];
        const float mR = 0.5f * (lR + rR), mI = 0.5f * (lI + rI);
        const float sR = 0.5f * (rR - lR), sI = 0.5f * (rI - lI);
        const float m2 = mR * mR + mI * mI;
        const float s2 = sR * sR + sI * sI;
        const float l2 = lR * lR + lI * lI;
        const float r2 = rR * rR + rI * rI;
        if (m2 > maxM2) maxM2 = m2;
        if (s2 > maxS2) maxS2 = s2;
        if (l2 > maxL2) maxL2 = l2;
        if (r2 > maxR2) maxR2 = r2;
      }

      const float dbM = clampF(linToDb(sqrt(maxM2) * invNorm) + 6.0f, -90.0f, 0.0f);
      const float dbS = clampF(linToDb(sqrt(maxS2) * invNorm) + 6.0f, -90.0f, 0.0f);
      const float dbL = clampF(linToDb(sqrt(maxL2) * invNorm) + 6.0f, -90.0f, 0.0f);
      const float dbR = clampF(linToDb(sqrt(maxR2) * invNorm) + 6.0f, -90.0f, 0.0f);

      specDb[b]     = specDb[b]     * smooth + dbM * (1.0f - smooth);
      specMidDb[b]  = specDb[b];
      specSideDb[b] = specSideDb[b] * smooth + dbS * (1.0f - smooth);
      specLDb[b]    = specLDb[b]    * smooth + dbL * (1.0f - smooth);
      specRDb[b]    = specRDb[b]    * smooth + dbR * (1.0f - smooth);

      if (specDb[b] > specPeakDb[b]) specPeakDb[b] = specDb[b];
      else specPeakDb[b] = clampF(specPeakDb[b] - peakFall, -90.0f, 0.0f);
    }

    // 2. 8-Band Multiband Phase Correlation via cross-spectrum Re(L * conj(R)) / sqrt(|L|^2 * |R|^2)
    static immutable float[9] corrEdges = [20.0f, 90.0f, 180.0f, 360.0f, 720.0f, 1440.0f, 2880.0f, 5760.0f, 18000.0f];
    foreach (cb; 0 .. CORR_BANDS) {
      int k0 = cast(int)(corrEdges[cb]     * cast(float) FFT_N / sr);
      int k1 = cast(int)(corrEdges[cb + 1] * cast(float) FFT_N / sr);
      if (k0 < 1) k0 = 1;
      if (k1 <= k0) k1 = k0 + 1;
      if (k1 > FFT_N / 2) k1 = FFT_N / 2;

      float sumLR = 0.0f, sumLL = 0.0f, sumRR = 0.0f;
      foreach (k; k0 .. k1) {
        const float lR = fftReL[k], lI = fftImL[k];
        const float rR = fftReR[k], rI = fftImR[k];
        sumLR += lR * rR + lI * rI;
        sumLL += lR * lR + lI * lI;
        sumRR += rR * rR + rI * rI;
      }
      const float cVal = (sumLL > 1e-9f && sumRR > 1e-9f)
        ? clampF(sumLR / sqrt(sumLL * sumRR), -1.0f, 1.0f)
        : 0.0f;
      bandCorr[cb] = bandCorr[cb] * 0.72f + cVal * 0.28f;
    }

    // 3. Push new 32-band slice into 3D Spectrogram Waterfall
    const int head = atomicLoad(spec3dHead);
    foreach (b; 0 .. SPEC3D_B) {
      const int s0 = (b * SPEC_BINS) / SPEC3D_B;
      const int s1 = ((b + 1) * SPEC_BINS) / SPEC3D_B;
      float m = -90.0f;
      foreach (s; s0 .. s1) {
        if (specDb[s] > m) m = specDb[s];
      }
      spec3dHist[head][b] = clampF(m, -72.0f, 0.0f);
    }
    atomicStore(spec3dHead, (head + 1) % SPEC3D_T);
  }
}

unittest {
  import std.math : isFinite;
  ScopeEngine eng;
  eng.reset(48000.0f);

  float[512] inL, inR, outL, outR;
  foreach (blk; 0 .. 40) {
    foreach (i; 0 .. 512) {
      const float t = cast(float)(blk * 512 + i) / 48000.0f;
      const float s = 0.45f * sin(2.0f * PI_F * 1000.0f * t)
                    + 0.25f * sin(2.0f * PI_F * 220.0f * t);
      inL[i] = s;
      inR[i] = s * 0.9f;
    }
    eng.processBlock(inL.ptr, inR.ptr, outL.ptr, outR.ptr, 512);
    // Bit-exact pass-through verification
    foreach (i; 0 .. 512) {
      assert(outL[i] == inL[i] && outR[i] == inR[i]);
    }
  }

  assert(isFinite(atomicLoad(eng.lufsMomentary)));
  assert(atomicLoad(eng.lufsMomentary) > -20.0f && atomicLoad(eng.lufsMomentary) < 0.0f);
  assert(atomicLoad(eng.correlation) > 0.95f);
  assert(atomicLoad(eng.maxTruePeakDb) > -10.0f && atomicLoad(eng.maxTruePeakDb) < 0.5f);
}
