/**
 * Real-time @nogc Radix-2 FFT, Pre/Post Spectrum Analyzer, and Pro-Q 4
 * Spectral Dynamics STFT overlap-add processor for kdr-eq.
 *
 * Copyright: kdr 2026.
 * License: Boost License 1.0.
 */
module kdr.eq.fft;

import std.math : PI, sin, cos, sqrt, log, log2, log10, exp, pow, fabs;

import kdr.eq.params : FilterShape, StereoPlacement, GRAPH_MIN_FREQ, GRAPH_MAX_FREQ;

enum int ANALYZER_FFT_SIZE = 2048;
enum int ANALYZER_FFT_HALF = ANALYZER_FFT_SIZE / 2;
enum int SPECTRUM_POINTS = 256;

enum int SPEC_FFT_SIZE = 1024;
enum int SPEC_FFT_HALF = SPEC_FFT_SIZE / 2;
enum int SPEC_HOP_SIZE = 256; // 4x overlap-add

// =============================================================================
// Pure @nogc Radix-2 Cooley-Tukey In-Place FFT
// =============================================================================

@nogc nothrow pure @safe
void fftInPlace(int N)(ref float[N] re, ref float[N] im, bool inverse = false) {
  static assert((N & (N - 1)) == 0 && N >= 2, "FFT size must be a power of 2");

  // Bit-reversal permutation
  int j = 0;
  foreach (i; 1 .. N) {
    int bit = N >> 1;
    while ((j & bit) != 0) {
      j ^= bit;
      bit >>= 1;
    }
    j ^= bit;
    if (i < j) {
      const float tr = re[i]; re[i] = re[j]; re[j] = tr;
      const float ti = im[i]; im[i] = im[j]; im[j] = ti;
    }
  }

  // Butterfly stages
  const float sign = inverse ? 1.0f : -1.0f;
  for (int len = 2; len <= N; len <<= 1) {
    const float ang = sign * (2.0f * cast(float) PI / cast(float) len);
    const float wlenR = cos(ang);
    const float wlenI = sin(ang);
    const int halfLen = len >> 1;

    for (int i = 0; i < N; i += len) {
      float wR = 1.0f;
      float wI = 0.0f;
      foreach (k; 0 .. halfLen) {
        const int uIdx = i + k;
        const int vIdx = uIdx + halfLen;
        const float uR = re[uIdx];
        const float uI = im[uIdx];
        const float vR = re[vIdx] * wR - im[vIdx] * wI;
        const float vI = re[vIdx] * wI + im[vIdx] * wR;

        re[uIdx] = uR + vR;
        im[uIdx] = uI + vI;
        re[vIdx] = uR - vR;
        im[vIdx] = uI - vI;

        const float nextWR = wR * wlenR - wI * wlenI;
        wI = wR * wlenI + wI * wlenR;
        wR = nextWR;
      }
    }
  }

  if (inverse) {
    const float invN = 1.0f / cast(float) N;
    foreach (i; 0 .. N) {
      re[i] *= invN;
      im[i] *= invN;
    }
  }
}

// =============================================================================
// Pre/Post Real-Time Spectrum Analyzer (2048-pt Hann FFT -> 256 Log Points)
// =============================================================================

struct RealtimeSpectrumAnalyzer {
  float[ANALYZER_FFT_SIZE] preRing = 0.0f;
  float[ANALYZER_FFT_SIZE] postRing = 0.0f;
  int writePos = 0;
  int samplesSinceFft = 0;

  float[ANALYZER_FFT_SIZE] hannWindow = 0.0f;
  float[ANALYZER_FFT_SIZE] fftRe = 0.0f;
  float[ANALYZER_FFT_SIZE] fftIm = 0.0f;

  // Smoothed display curves in dB (-96 .. +12 dB)
  float[SPECTRUM_POINTS] preDb = -96.0f;
  float[SPECTRUM_POINTS] postDb = -96.0f;
  float[SPECTRUM_POINTS] peakHoldDb = -96.0f;

  // Detected dominant peak (for Spectrum Grab)
  float dominantFreqHz = 1000.0f;
  float dominantDb = -96.0f;

  float sampleRate = 48000.0f;
  bool initialized = false;

  @nogc nothrow pure @safe:

  void init(float sr) {
    sampleRate = sr > 0.0f ? sr : 48000.0f;
    foreach (i; 0 .. ANALYZER_FFT_SIZE) {
      hannWindow[i] = 0.5f * (1.0f - cos(2.0f * cast(float) PI * cast(float) i / cast(float)(ANALYZER_FFT_SIZE - 1)));
    }
    reset();
    initialized = true;
  }

  void reset() {
    preRing[] = 0.0f;
    postRing[] = 0.0f;
    preDb[] = -96.0f;
    postDb[] = -96.0f;
    peakHoldDb[] = -96.0f;
    writePos = 0;
    samplesSinceFft = 0;
    dominantFreqHz = 1000.0f;
    dominantDb = -96.0f;
  }

  /// Push one stereo pre/post audio sample pair into the circular buffers.
  void pushSample(float preL, float preR, float postL, float postR, bool frozen, float tiltDbPerOct) {
    if (!initialized) init(sampleRate);
    preRing[writePos] = 0.5f * (preL + preR);
    postRing[writePos] = 0.5f * (postL + postR);
    writePos = (writePos + 1) & (ANALYZER_FFT_SIZE - 1);
    samplesSinceFft++;

    // Run FFT every 512 samples (~93 Hz update rate at 48 kHz)
    if (samplesSinceFft >= 512) {
      samplesSinceFft = 0;
      if (!frozen) {
        computeSpectrum(preRing, preDb, false, tiltDbPerOct);
        computeSpectrum(postRing, postDb, true, tiltDbPerOct);
      }
    }
  }

  private void computeSpectrum(
      ref const float[ANALYZER_FFT_SIZE] ring,
      ref float[SPECTRUM_POINTS] outDb,
      bool updatePeakHold,
      float tiltDbPerOct) {
    // Copy circular buffer with Hann window
    foreach (i; 0 .. ANALYZER_FFT_SIZE) {
      const int idx = (writePos + i) & (ANALYZER_FFT_SIZE - 1);
      fftRe[i] = ring[idx] * hannWindow[i];
      fftIm[i] = 0.0f;
    }

    fftInPlace!ANALYZER_FFT_SIZE(fftRe, fftIm, false);

    // Map linear FFT bins onto 256 log-spaced points from 20 Hz to 20 kHz
    const float logMin = log(GRAPH_MIN_FREQ);
    const float logMax = log(GRAPH_MAX_FREQ);
    const float binHz = sampleRate / cast(float) ANALYZER_FFT_SIZE;
    const float invNorm = 2.0f / (cast(float) ANALYZER_FFT_SIZE * 0.5f); // Hann coherent gain = 0.5

    float bestDb = -96.0f;
    float bestFreq = 1000.0f;

    foreach (p; 0 .. SPECTRUM_POINTS) {
      const float t0 = cast(float) p / cast(float)(SPECTRUM_POINTS - 1);
      const float freq = exp(logMin + t0 * (logMax - logMin));
      const float exactBin = freq / binHz;

      // Aggregate energy across bin neighborhood for smooth high-frequency curve
      const float tNext = cast(float)(p + 1) / cast(float)(SPECTRUM_POINTS - 1);
      const float freqNext = exp(logMin + (tNext > 1.0f ? 1.0f : tNext) * (logMax - logMin));
      int b0 = cast(int) exactBin;
      int b1 = cast(int)(freqNext / binHz);
      if (b0 < 1) b0 = 1;
      if (b0 >= ANALYZER_FFT_HALF - 1) b0 = ANALYZER_FFT_HALF - 2;
      if (b1 <= b0) b1 = b0;
      if (b1 >= ANALYZER_FFT_HALF) b1 = ANALYZER_FFT_HALF - 1;

      float mag = 0.0f;
      if (b1 == b0) {
        // Linear interpolation between adjacent bins at low frequencies
        const float frac = exactBin - cast(float) b0;
        const float m0 = sqrt(fftRe[b0] * fftRe[b0] + fftIm[b0] * fftIm[b0]);
        const float m1 = sqrt(fftRe[b0 + 1] * fftRe[b0 + 1] + fftIm[b0 + 1] * fftIm[b0 + 1]);
        mag = (1.0f - frac) * m0 + frac * m1;
      } else {
        float maxM = 0.0f;
        foreach (b; b0 .. b1 + 1) {
          const float m = sqrt(fftRe[b] * fftRe[b] + fftIm[b] * fftIm[b]);
          if (m > maxM) maxM = m;
        }
        mag = maxM;
      }

      const float normMag = mag * invNorm;
      float db = -96.0f;
      if (normMag > 1e-6f) {
        db = 20.0f * log10(normMag);
        // Apply Pro-Q tilt around 1 kHz ONLY to real signal above the noise floor
        // (prevents silent floor from ramping upward above ~2.5 kHz / E7!)
        if (tiltDbPerOct != 0.0f) {
          db += tiltDbPerOct * log2(freq / 1000.0f);
        }
      }

      if (db < -96.0f) db = -96.0f;
      if (db > 12.0f) db = 12.0f;

      // Fast attack, smooth exponential decay
      if (db > outDb[p]) {
        outDb[p] = 0.55f * outDb[p] + 0.45f * db;
      } else {
        outDb[p] = 0.88f * outDb[p] + 0.12f * db;
      }

      if (updatePeakHold) {
        if (outDb[p] > peakHoldDb[p]) {
          peakHoldDb[p] = outDb[p];
        } else {
          peakHoldDb[p] -= 0.18f;
          if (peakHoldDb[p] < outDb[p]) peakHoldDb[p] = outDb[p];
        }
        if (outDb[p] > bestDb) {
          bestDb = outDb[p];
          bestFreq = freq;
        }
      }
    }

    if (updatePeakHold) {
      dominantDb = bestDb;
      dominantFreqHz = bestFreq;
    }
  }
}

// =============================================================================
// Pro-Q 4 Spectral Dynamics Processor (1024-pt 4x Overlap-Add Stereo STFT)
// =============================================================================

/// Lightweight descriptor passed from EqEngine to SpectralDynamicsProcessor.
struct SpectralBandSpec {
  bool active = false;
  float freq = 1000.0f;
  float q = 1.0f;
  FilterShape shape = FilterShape.bell;
  StereoPlacement stereo = StereoPlacement.stereo;
  float dynRangeDb = 0.0f;
  float threshDb = -24.0f;
  bool autoThresh = true;
  float attackMs = 15.0f;
  float releaseMs = 120.0f;
  float density = 50.0f; // 0..100%
}

struct SpectralDynamicsProcessor {
  float[SPEC_FFT_SIZE] inBufL = 0.0f;
  float[SPEC_FFT_SIZE] inBufR = 0.0f;
  float[SPEC_FFT_SIZE] outAccumL = 0.0f;
  float[SPEC_FFT_SIZE] outAccumR = 0.0f;
  float[SPEC_FFT_SIZE] window = 0.0f;

  // Per-bin smoothed envelopes (left/right or mid/side)
  float[SPEC_FFT_HALF + 1] binEnvL = 0.0f;
  float[SPEC_FFT_HALF + 1] binEnvR = 0.0f;
  float[SPEC_FFT_HALF + 1] binAutoRef = 0.02f;
  float[SPEC_FFT_HALF + 1] binGainDbL = 0.0f;
  float[SPEC_FFT_HALF + 1] binGainDbR = 0.0f;
  float[SPEC_FFT_HALF + 1] smoothedGainDb = 0.0f;

  // Scratch FFT buffers
  float[SPEC_FFT_SIZE] fftReL = 0.0f;
  float[SPEC_FFT_SIZE] fftImL = 0.0f;
  float[SPEC_FFT_SIZE] fftReR = 0.0f;
  float[SPEC_FFT_SIZE] fftImR = 0.0f;

  // Telemetry for GUI: log-spaced spectral gain reduction in dB (-30..+30)
  float[SPECTRUM_POINTS] displayGainDb = 0.0f;

  int hopCounter = 0;
  int outReadPos = 0;
  float sampleRate = 48000.0f;
  bool initialized = false;

  @nogc nothrow pure @safe:

  void init(float sr) {
    sampleRate = sr > 0.0f ? sr : 48000.0f;
    // sqrt-Hann analysis/synthesis window for perfect 4x overlap-add (COLA gain = 2.0 -> scale by 0.5)
    foreach (i; 0 .. SPEC_FFT_SIZE) {
      const float h = 0.5f * (1.0f - cos(2.0f * cast(float) PI * cast(float) i / cast(float) SPEC_FFT_SIZE));
      window[i] = sqrt(h);
    }
    reset();
    initialized = true;
  }

  void reset() {
    inBufL[] = 0.0f;
    inBufR[] = 0.0f;
    outAccumL[] = 0.0f;
    outAccumR[] = 0.0f;
    binEnvL[] = 0.0f;
    binEnvR[] = 0.0f;
    binAutoRef[] = 0.02f;
    binGainDbL[] = 0.0f;
    binGainDbR[] = 0.0f;
    smoothedGainDb[] = 0.0f;
    displayGainDb[] = 0.0f;
    hopCounter = 0;
    outReadPos = 0;
  }

  /// Process one stereo sample through the spectral dynamics engine.
  void processSample(
      ref float sampleL,
      ref float sampleR,
      scope const SpectralBandSpec[] bands,
      int numActiveSpectral,
      bool spectralTilt) {
    if (numActiveSpectral <= 0) {
      // Decay display telemetry cleanly when no spectral band is active
      foreach (i; 0 .. SPECTRUM_POINTS) {
        displayGainDb[i] *= 0.999f;
      }
      return;
    }
    if (!initialized) init(sampleRate);

    // Shift input buffer by 1 (using circular write via outReadPos)
    inBufL[outReadPos] = sampleL;
    inBufR[outReadPos] = sampleR;

    // Read completed overlap-add output sample
    const float outL = outAccumL[outReadPos];
    const float outR = outAccumR[outReadPos];
    outAccumL[outReadPos] = 0.0f;
    outAccumR[outReadPos] = 0.0f;

    outReadPos = (outReadPos + 1) & (SPEC_FFT_SIZE - 1);
    hopCounter++;

    if (hopCounter >= SPEC_HOP_SIZE) {
      hopCounter = 0;
      processFrame(bands, numActiveSpectral, spectralTilt);
    }

    sampleL = outL;
    sampleR = outR;
  }

  private void processFrame(
      scope const SpectralBandSpec[] bands,
      int numActiveSpectral,
      bool spectralTilt) {
    // 1. Gather windowed frame
    foreach (i; 0 .. SPEC_FFT_SIZE) {
      const int idx = (outReadPos + i) & (SPEC_FFT_SIZE - 1);
      const float w = window[i];
      fftReL[i] = inBufL[idx] * w;
      fftImL[i] = 0.0f;
      fftReR[i] = inBufR[idx] * w;
      fftImR[i] = 0.0f;
    }

    // 2. Forward FFT
    fftInPlace!SPEC_FFT_SIZE(fftReL, fftImL, false);
    fftInPlace!SPEC_FFT_SIZE(fftReR, fftImR, false);

    // 3. Per-bin spectral dynamics gain computation
    const float binHz = sampleRate / cast(float) SPEC_FFT_SIZE;
    const float hopSec = cast(float) SPEC_HOP_SIZE / sampleRate;
    const float invFftNorm = 2.0f / cast(float) SPEC_FFT_SIZE;

    binGainDbL[] = 0.0f;
    binGainDbR[] = 0.0f;

    // Use first active band's attack/release for envelope ballistics (fast & consistent)
    float atkMs = 15.0f;
    float relMs = 120.0f;
    float avgDensity = 50.0f;
    foreach (b; 0 .. numActiveSpectral) {
      if (bands[b].active) {
        atkMs = bands[b].attackMs;
        relMs = bands[b].releaseMs;
        avgDensity = bands[b].density;
        break;
      }
    }
    const float atkCoeff = exp(-hopSec / ((atkMs < 1.0f ? 1.0f : atkMs) * 0.001f));
    const float relCoeff = exp(-hopSec / ((relMs < 10.0f ? 10.0f : relMs) * 0.001f));
    const float autoCoeff = exp(-hopSec / 1.2f);

    foreach (k; 1 .. SPEC_FFT_HALF + 1) {
      const float freq = cast(float) k * binHz;
      const float magL = sqrt(fftReL[k] * fftReL[k] + fftImL[k] * fftImL[k]) * invFftNorm;
      const float magR = sqrt(fftReR[k] * fftReR[k] + fftImR[k] * fftImR[k]) * invFftNorm;

      // Update per-bin envelopes
      binEnvL[k] = (magL > binEnvL[k])
        ? (atkCoeff * binEnvL[k] + (1.0f - atkCoeff) * magL)
        : (relCoeff * binEnvL[k] + (1.0f - relCoeff) * magL);
      binEnvR[k] = (magR > binEnvR[k])
        ? (atkCoeff * binEnvR[k] + (1.0f - atkCoeff) * magR)
        : (relCoeff * binEnvR[k] + (1.0f - relCoeff) * magR);

      const float avgMag = 0.5f * (binEnvL[k] + binEnvR[k]);
      binAutoRef[k] = autoCoeff * binAutoRef[k] + (1.0f - autoCoeff) * (avgMag + 1e-5f);

      // Optional 3 dB/oct pink tilt weighting (Pro-Q 4 Spectral Tilt)
      const float tiltDb = spectralTilt ? (3.0f * log2(freq / 1000.0f)) : 0.0f;
      const float lvlDb = ((avgMag > 1e-6f) ? (20.0f * log10(avgMag)) : -100.0f) + tiltDb;
      const float refDb = ((binAutoRef[k] > 1e-6f) ? (20.0f * log10(binAutoRef[k])) : -70.0f) + tiltDb;

      float totalDbL = 0.0f;
      float totalDbR = 0.0f;

      foreach (b; 0 .. numActiveSpectral) {
        if (!bands[b].active || fabs(bands[b].dynRangeDb) < 0.05f) continue;

        // Compute spectral band weighting mask w in [0, 1] at frequency `freq`
        float weight = 0.0f;
        const float octDist = log2((freq + 1e-3f) / (bands[b].freq + 1e-3f));
        if (bands[b].shape == FilterShape.lowShelf) {
          // Smooth logistic transition below freq
          const float s = octDist * (2.5f + bands[b].q * 1.5f);
          weight = 1.0f / (1.0f + exp(s));
        } else if (bands[b].shape == FilterShape.highShelf) {
          const float s = -octDist * (2.5f + bands[b].q * 1.5f);
          weight = 1.0f / (1.0f + exp(s));
        } else {
          // Gaussian-in-log-frequency bell envelope
          const float sigma = 1.0f / (bands[b].q * 1.4f + 0.25f);
          const float z = octDist / sigma;
          weight = exp(-0.5f * z * z);
        }
        if (weight < 0.01f) continue;

        // Threshold (auto or manual)
        float effThresh = bands[b].threshDb;
        if (bands[b].autoThresh) {
          // Spectral auto-threshold targets resonant peaks sticking above local average
          effThresh = refDb + 2.0f;
          if (effThresh < -60.0f) effThresh = -60.0f;
          if (effThresh > -6.0f) effThresh = -6.0f;
        }

        const float overDb = lvlDb - effThresh;
        if (overDb > 0.0f) {
          const float ratio = overDb / (overDb + 10.0f);
          const float gDb = bands[b].dynRangeDb * ratio * weight;
          if (bands[b].stereo == StereoPlacement.left) {
            totalDbL += gDb;
          } else if (bands[b].stereo == StereoPlacement.right) {
            totalDbR += gDb;
          } else {
            totalDbL += gDb;
            totalDbR += gDb;
          }
        }
      }

      if (totalDbL < -30.0f) totalDbL = -30.0f;
      if (totalDbL > 30.0f) totalDbL = 30.0f;
      if (totalDbR < -30.0f) totalDbR = -30.0f;
      if (totalDbR > 30.0f) totalDbR = 30.0f;

      binGainDbL[k] = totalDbL;
      binGainDbR[k] = totalDbR;
    }

    // 4. Density smoothing across adjacent bins (low density = smoother/wider, high density = surgical)
    const float smoothAmt = (100.0f - avgDensity) * 0.0045f; // 0.0 .. 0.45
    foreach (k; 1 .. SPEC_FFT_HALF) {
      const float avgDb = 0.5f * (binGainDbL[k] + binGainDbR[k]);
      const float nb = 0.5f * (binGainDbL[k - 1] + binGainDbL[k + 1]);
      const float gL = binGainDbL[k] * (1.0f - smoothAmt) + nb * smoothAmt;
      const float gR = binGainDbR[k] * (1.0f - smoothAmt) + nb * smoothAmt;
      smoothedGainDb[k] = avgDb * (1.0f - smoothAmt) + nb * smoothAmt;

      const float linL = pow(10.0f, gL / 20.0f);
      const float linR = pow(10.0f, gR / 20.0f);

      fftReL[k] *= linL;
      fftImL[k] *= linL;
      fftReR[k] *= linR;
      fftImR[k] *= linR;

      // Mirror conjugate bins
      const int mk = SPEC_FFT_SIZE - k;
      fftReL[mk] *= linL;
      fftImL[mk] *= linL;
      fftReR[mk] *= linR;
      fftImR[mk] *= linR;
    }

    // 5. Inverse FFT + overlap-add synthesis (4x sqrt-Hann COLA gain = 2.0 -> multiply by 0.5)
    fftInPlace!SPEC_FFT_SIZE(fftReL, fftImL, true);
    fftInPlace!SPEC_FFT_SIZE(fftReR, fftImR, true);

    foreach (i; 0 .. SPEC_FFT_SIZE) {
      const int idx = (outReadPos + i) & (SPEC_FFT_SIZE - 1);
      const float w = window[i] * 0.5f;
      outAccumL[idx] += fftReL[i] * w;
      outAccumR[idx] += fftReR[i] * w;
    }

    // 6. Update log-spaced GUI telemetry curve
    const float logMin = log(GRAPH_MIN_FREQ);
    const float logMax = log(GRAPH_MAX_FREQ);
    foreach (p; 0 .. SPECTRUM_POINTS) {
      const float t = cast(float) p / cast(float)(SPECTRUM_POINTS - 1);
      const float freq = exp(logMin + t * (logMax - logMin));
      int bin = cast(int)(freq / binHz + 0.5f);
      if (bin < 1) bin = 1;
      if (bin >= SPEC_FFT_HALF) bin = SPEC_FFT_HALF - 1;
      displayGainDb[p] = 0.65f * displayGainDb[p] + 0.35f * smoothedGainDb[bin];
    }
  }
}

// =============================================================================
// 1024-pt 4x Overlap-Add Zero-Phase Linear-Phase EQ Processor
// =============================================================================

struct LinearPhaseProcessor {
  float[SPEC_FFT_SIZE] inRingL = 0.0f;
  float[SPEC_FFT_SIZE] inRingR = 0.0f;
  float[SPEC_FFT_SIZE] outAccumL = 0.0f;
  float[SPEC_FFT_SIZE] outAccumR = 0.0f;
  float[SPEC_FFT_SIZE] window = 0.0f;

  // Target per-bin real magnitude gains (zero phase distortion!)
  float[SPEC_FFT_HALF + 1] binGainL = 1.0f;
  float[SPEC_FFT_HALF + 1] binGainR = 1.0f;

  int writePos = 0;
  int outReadPos = 0;
  int hopCounter = 0;
  float sampleRate = 48000.0f;

  // Working buffers
  float[SPEC_FFT_SIZE] fftReL = 0.0f;
  float[SPEC_FFT_SIZE] fftImL = 0.0f;
  float[SPEC_FFT_SIZE] fftReR = 0.0f;
  float[SPEC_FFT_SIZE] fftImR = 0.0f;

  @nogc nothrow pure @safe:

  void init(float sr) {
    sampleRate = (sr > 0.0f) ? sr : 48000.0f;
    foreach (i; 0 .. SPEC_FFT_SIZE) {
      const float hann = 0.5f * (1.0f - cos(2.0f * cast(float) PI * cast(float) i / cast(float) SPEC_FFT_SIZE));
      window[i] = sqrt(hann);
    }
    reset();
  }

  void reset() {
    inRingL[] = 0.0f;
    inRingR[] = 0.0f;
    outAccumL[] = 0.0f;
    outAccumR[] = 0.0f;
    binGainL[] = 1.0f;
    binGainR[] = 1.0f;
    writePos = 0;
    outReadPos = 0;
    hopCounter = 0;
  }

  void processSample(ref float sL, ref float sR) {
    inRingL[writePos] = sL;
    inRingR[writePos] = sR;
    writePos = (writePos + 1) & (SPEC_FFT_SIZE - 1);

    const float yL = outAccumL[outReadPos];
    const float yR = outAccumR[outReadPos];
    outAccumL[outReadPos] = 0.0f;
    outAccumR[outReadPos] = 0.0f;
    outReadPos = (outReadPos + 1) & (SPEC_FFT_SIZE - 1);

    hopCounter++;
    if (hopCounter >= SPEC_HOP_SIZE) {
      hopCounter = 0;
      processFrame();
    }

    sL = yL;
    sR = yR;
  }

  private void processFrame() {
    foreach (i; 0 .. SPEC_FFT_SIZE) {
      const int idx = (writePos + i) & (SPEC_FFT_SIZE - 1);
      const float w = window[i];
      fftReL[i] = inRingL[idx] * w;
      fftImL[i] = 0.0f;
      fftReR[i] = inRingR[idx] * w;
      fftImR[i] = 0.0f;
    }

    fftInPlace!SPEC_FFT_SIZE(fftReL, fftImL, false);
    fftInPlace!SPEC_FFT_SIZE(fftReR, fftImR, false);

    // Multiply by purely real magnitude gains -> strictly zero phase distortion (Linear Phase)!
    fftReL[0] *= binGainL[0];
    fftImL[0] *= binGainL[0];
    fftReR[0] *= binGainR[0];
    fftImR[0] *= binGainR[0];

    foreach (k; 1 .. SPEC_FFT_HALF) {
      const float gL = binGainL[k];
      const float gR = binGainR[k];
      fftReL[k] *= gL;
      fftImL[k] *= gL;
      fftReR[k] *= gR;
      fftImR[k] *= gR;

      const int mk = SPEC_FFT_SIZE - k;
      fftReL[mk] *= gL;
      fftImL[mk] *= gL;
      fftReR[mk] *= gR;
      fftImR[mk] *= gR;
    }

    fftReL[SPEC_FFT_HALF] *= binGainL[SPEC_FFT_HALF];
    fftImL[SPEC_FFT_HALF] *= binGainL[SPEC_FFT_HALF];
    fftReR[SPEC_FFT_HALF] *= binGainR[SPEC_FFT_HALF];
    fftImR[SPEC_FFT_HALF] *= binGainR[SPEC_FFT_HALF];

    fftInPlace!SPEC_FFT_SIZE(fftReL, fftImL, true);
    fftInPlace!SPEC_FFT_SIZE(fftReR, fftImR, true);

    foreach (i; 0 .. SPEC_FFT_SIZE) {
      const int idx = (outReadPos + i) & (SPEC_FFT_SIZE - 1);
      const float w = window[i] * 0.5f;
      outAccumL[idx] += fftReL[i] * w;
      outAccumR[idx] += fftReR[i] * w;
    }
  }
}

// =============================================================================
// Unit Tests
// =============================================================================

unittest {
  // 1. FFT round-trip impulse / sine test
  float[256] re = 0.0f;
  float[256] im = 0.0f;
  foreach (i; 0 .. 256) {
    re[i] = sin(2.0f * cast(float) PI * 8.0f * cast(float) i / 256.0f);
  }
  fftInPlace!256(re, im, false);
  // Bin 8 should hold peak energy
  const float mag8 = sqrt(re[8] * re[8] + im[8] * im[8]);
  assert(mag8 > 120.0f, "FFT bin 8 should capture 8-cycle sine");
  fftInPlace!256(re, im, true);
  assert(fabs(re[1] - sin(2.0f * cast(float) PI * 8.0f / 256.0f)) < 1e-4f);

  // 2. Spectrum analyzer detects 1 kHz sine wave near 1 kHz
  RealtimeSpectrumAnalyzer spec;
  spec.init(48000.0f);
  foreach (n; 0 .. 4096) {
    const float s = 0.5f * sin(2.0f * cast(float) PI * 1000.0f * cast(float) n / 48000.0f);
    spec.pushSample(s, s, s, s, false, 0.0f);
  }
  assert(spec.dominantFreqHz > 850.0f && spec.dominantFreqHz < 1150.0f);
  assert(spec.dominantDb > -20.0f);

  // 2b. Silence with +4.5 dB/oct tilt must stay completely flat below -90 dB (no ramp at E7..20kHz)
  RealtimeSpectrumAnalyzer silentSpec;
  silentSpec.init(48000.0f);
  foreach (n; 0 .. 2048) {
    silentSpec.pushSample(0.0f, 0.0f, 0.0f, 0.0f, false, 4.5f);
  }
  foreach (p; 0 .. SPECTRUM_POINTS) {
    assert(silentSpec.preDb[p] <= -90.0f, "Silent pre-spectrum must not ramp up with tilt");
    assert(silentSpec.postDb[p] <= -90.0f, "Silent post-spectrum must not ramp up with tilt");
  }

  // 3. Spectral dynamics unity pass-through when dynRange == 0
  SpectralDynamicsProcessor sdp;
  sdp.init(48000.0f);
  SpectralBandSpec[1] bands;
  bands[0].active = true;
  bands[0].freq = 1000.0f;
  bands[0].dynRangeDb = 0.0f;
  float maxOut = 0.0f;
  foreach (n; 0 .. 2048) {
    float l = 0.5f * sin(2.0f * cast(float) PI * 1000.0f * cast(float) n / 48000.0f);
    float r = l;
    sdp.processSample(l, r, bands[], 1, true);
    if (n >= 1024 && fabs(l) > maxOut) maxOut = fabs(l);
  }
  assert(fabs(maxOut - 0.5f) < 0.05f, "4x overlap-add STFT should preserve unity gain");
}
