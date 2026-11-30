/**
 * Full 24-band Dynamic & Spectral EQ DSP engine for kdr-eq.
 *
 * Coordinates:
 * - 24 independent bands with Stereo / Left / Right / Mid / Side placement
 * - Real-time Dynamic EQ (sidechain detector + live gain modulation)
 * - Pro-Q 4 Spectral Dynamics (selective per-bin STFT dynamics)
 * - Band Solo / Audition mode
 * - Character saturation modes (Clean / Subtle / Warm)
 * - Auto-Gain loudness compensation, Gain Scale, Output Gain/Pan/Phase
 * - Pre/Post FFT Spectrum Analyzer & EQ Sketch curve-to-bands fitter
 *
 * Copyright: kdr 2026.
 * License: Boost License 1.0.
 */
module kdr.eq.dsp;

import std.math : PI, sin, cos, exp, log, log2, log10, pow, fabs, sqrt, tanh, isFinite;

import kdr.eq.params;
import kdr.eq.biquad : MultiStageFilter, DynamicDetector, BiquadCoeffs, BiquadState,
  designBandPass, designFirstOrderHP;
import kdr.eq.fft : RealtimeSpectrumAnalyzer, SpectralDynamicsProcessor,
  LinearPhaseProcessor, SpectralBandSpec, SPECTRUM_POINTS, SPEC_FFT_SIZE, SPEC_FFT_HALF;
import kdr.eq.spatial : SpatialBandProcessor;

// =============================================================================
// Band Parameter Snapshot (Shared between Client, DSP, and GUI)
// =============================================================================

struct EqBandConfig {
  bool used = false;
  bool enabled = true;
  float freq = 1000.0f;
  float gainDb = 0.0f;
  float q = 1.0f;
  FilterShape shape = FilterShape.bell;
  FilterSlope slope = FilterSlope.s12;
  StereoPlacement stereo = StereoPlacement.stereo;
  float dynRangeDb = 0.0f;
  float dynThreshDb = -24.0f;
  bool dynAutoThresh = true;
  float dynAttackMs = 15.0f;
  float dynReleaseMs = 120.0f;
  bool spectralMode = false;
  float spectralDensity = 50.0f;
  float depthPct = 0.0f; // -100% (Close/Forward) .. +100% (Far/Deep)
}

struct EqGlobalConfig {
  float outputGainDb = 0.0f;
  float outputPan = 0.0f;
  float gainScalePct = 100.0f;
  bool phaseInvert = false;
  bool bypass = false;
  bool autoGain = false;
  CharacterMode characterMode = CharacterMode.clean;
  ProcessMode processMode = ProcessMode.zeroLatency;
  AnalyzerMode analyzerMode = AnalyzerMode.prePost;
  AnalyzerTilt analyzerTilt = AnalyzerTilt.t45;
  bool analyzerFreeze = false;
  DisplayRange displayRange = DisplayRange.r12;
  bool showPiano = true;
  bool spectralTilt = true;
}

// =============================================================================
// Per-Band Runtime State
// =============================================================================

struct BandRuntime {
  MultiStageFilter filter;
  DynamicDetector detector;
  SpatialBandProcessor spatial;

  // Live telemetry read by GUI
  float currentDynGainDb = 0.0f;
  float sidechainLevelDb = -96.0f;

  // Cached config to avoid redundant coefficient recalculation on static bands
  float lastFreq = -1.0f;
  float lastEffectiveGain = -999.0f;
  float lastQ = -1.0f;
  FilterShape lastShape = FilterShape.bell;
  FilterSlope lastSlope = FilterSlope.s12;
  ProcessMode lastProcMode = ProcessMode.zeroLatency;

  @nogc nothrow pure:

  void reset() {
    filter.reset();
    detector.reset();
    spatial.reset();
    currentDynGainDb = 0.0f;
    sidechainLevelDb = -96.0f;
    lastFreq = -1.0f;
    lastEffectiveGain = -999.0f;
  }
}

// =============================================================================
// Main 24-Band EQ Engine
// =============================================================================

struct EqEngine {
  BandRuntime[MAX_BANDS] bands;
  RealtimeSpectrumAnalyzer analyzer;
  SpectralDynamicsProcessor spectral;
  LinearPhaseProcessor linearPhase;

  // Audition / Solo bandpass filter
  BiquadCoeffs soloCoeffs;
  BiquadState soloStateL;
  BiquadState soloStateR;

  // DC blocker for Warm/Subtle character modes
  BiquadCoeffs dcCoeffs;
  BiquadState dcStateL;
  BiquadState dcStateR;

  // Smoothed global gains
  double smoothedOutGain = 1.0;
  double smoothedAutoGain = 1.0;

  // Live output peak meters (linear 0..2+)
  float meterPeakL = 0.0f;
  float meterPeakR = 0.0f;

  // Currently soloed band index (-1 = none)
  int soloBandIndex = -1;

  double sampleRate = 48000.0;
  int dynUpdateCounter = 0;

  @nogc nothrow pure:

  void init(double sr) {
    sampleRate = (sr > 0.0) ? sr : 48000.0;
    analyzer.init(cast(float) sampleRate);
    spectral.init(cast(float) sampleRate);
    linearPhase.init(cast(float) sampleRate);
    dcCoeffs = designFirstOrderHP(12.0, sampleRate);
    reset();
  }

  void reset() {
    foreach (b; 0 .. MAX_BANDS) {
      bands[b].reset();
    }
    analyzer.reset();
    spectral.reset();
    linearPhase.reset();
    soloStateL.reset();
    soloStateR.reset();
    dcStateL.reset();
    dcStateR.reset();
    smoothedOutGain = 1.0;
    smoothedAutoGain = 1.0;
    meterPeakL = 0.0f;
    meterPeakR = 0.0f;
    dynUpdateCounter = 0;
  }

  /// Process a stereo audio buffer in-place.
  void processBlock(
      const(float)* inL,
      const(float)* inR,
      float* outL,
      float* outR,
      int frames,
      ref const EqGlobalConfig globalCfg,
      ref const EqBandConfig[MAX_BANDS] bandCfgs) {
    if (frames <= 0) return;

    const float tiltDbPerOct = analyzerTiltDbPerOct[cast(int) globalCfg.analyzerTilt];
    const float gainScale = globalCfg.gainScalePct * 0.01f;

    // Collect active spectral bands & update static coefficients at block start
    SpectralBandSpec[MAX_BANDS] specBands;
    int numActiveSpectral = 0;
    bool anyDynamic = false;
    bool anyMS = false;

    foreach (b; 0 .. MAX_BANDS) {
      const auto cfg = bandCfgs[b];
      if (!cfg.used || !cfg.enabled) {
        bands[b].currentDynGainDb = 0.0f;
        bands[b].sidechainLevelDb = -96.0f;
        continue;
      }

      if (cfg.stereo == StereoPlacement.mid || cfg.stereo == StereoPlacement.side) {
        anyMS = true;
      }

      const bool isSpectral = cfg.spectralMode && shapeSupportsDynamics(cfg.shape)
        && fabs(cfg.dynRangeDb) > 0.05f;

      if (isSpectral) {
        specBands[numActiveSpectral].active = true;
        specBands[numActiveSpectral].freq = cfg.freq;
        specBands[numActiveSpectral].q = cfg.q;
        specBands[numActiveSpectral].shape = cfg.shape;
        specBands[numActiveSpectral].stereo = cfg.stereo;
        specBands[numActiveSpectral].dynRangeDb = cfg.dynRangeDb * gainScale;
        specBands[numActiveSpectral].threshDb = cfg.dynThreshDb;
        specBands[numActiveSpectral].autoThresh = cfg.dynAutoThresh;
        specBands[numActiveSpectral].attackMs = cfg.dynAttackMs;
        specBands[numActiveSpectral].releaseMs = cfg.dynReleaseMs;
        specBands[numActiveSpectral].density = cfg.spectralDensity;
        numActiveSpectral++;
      }

      const bool isDyn = !isSpectral && shapeSupportsDynamics(cfg.shape)
        && fabs(cfg.dynRangeDb) > 0.05f;
      if (isDyn) {
        anyDynamic = true;
        if (fabs(bands[b].lastFreq - cfg.freq) > 0.01f || fabs(bands[b].lastQ - cfg.q) > 0.001f) {
          bands[b].detector.configureSidechain(cfg.freq, cfg.q, sampleRate);
        }
      } else {
        bands[b].currentDynGainDb = 0.0f;
      }

      const float staticGain = shapeUsesGain(cfg.shape) ? (cfg.gainDb * gainScale) : 0.0f;
      const float effGain = staticGain + (isDyn ? bands[b].currentDynGainDb : 0.0f);

      if (fabs(bands[b].lastFreq - cfg.freq) > 0.01f ||
          fabs(bands[b].lastEffectiveGain - effGain) > 0.005f ||
          fabs(bands[b].lastQ - cfg.q) > 0.001f ||
          bands[b].lastShape != cfg.shape ||
          bands[b].lastSlope != cfg.slope ||
          bands[b].lastProcMode != globalCfg.processMode) {
        bands[b].filter.configure(
          cfg.shape, cfg.slope, cfg.freq, effGain, cfg.q, sampleRate, globalCfg.processMode);
        bands[b].lastFreq = cfg.freq;
        bands[b].lastEffectiveGain = effGain;
        bands[b].lastQ = cfg.q;
        bands[b].lastShape = cfg.shape;
        bands[b].lastSlope = cfg.slope;
        bands[b].lastProcMode = globalCfg.processMode;
      }

      if (fabs(cfg.depthPct) >= 0.25f) {
        bands[b].spatial.configure(cfg.freq, cfg.q, cfg.depthPct, sampleRate);
      }
    }

    // Configure Band Solo audition filter if active
    const bool soloActive = (soloBandIndex >= 0 && soloBandIndex < MAX_BANDS && bandCfgs[soloBandIndex].used);
    if (soloActive) {
      const auto scfg = bandCfgs[soloBandIndex];
      double soloQ = scfg.q;
      if (soloQ < 1.0) soloQ = 1.0;
      if (soloQ > 12.0) soloQ = 12.0;
      soloCoeffs = designBandPass(scfg.freq, soloQ, sampleRate);
    }

    // Precompute real-valued per-bin magnitude response for Linear Phase mode (zero phase distortion!)
    const bool isLinearPhase = (globalCfg.processMode == ProcessMode.linearPhase);
    if (isLinearPhase && !globalCfg.bypass && !soloActive) {
      const double binHz = sampleRate / cast(double) SPEC_FFT_SIZE;
      foreach (k; 0 .. SPEC_FFT_HALF + 1) {
        const double f = (k == 0) ? 10.0 : (cast(double) k * binHz);
        double dbL = 0.0;
        double dbR = 0.0;
        foreach (b; 0 .. MAX_BANDS) {
          const auto cfg = bandCfgs[b];
          if (!cfg.used || !cfg.enabled) continue;
          const double d = bands[b].filter.magnitudeDbAt(f, sampleRate);
          if (cfg.stereo == StereoPlacement.left) {
            dbL += d;
          } else if (cfg.stereo == StereoPlacement.right) {
            dbR += d;
          } else {
            dbL += d;
            dbR += d;
          }
        }
        if (dbL < -60.0) dbL = -60.0; if (dbL > 36.0) dbL = 36.0;
        if (dbR < -60.0) dbR = -60.0; if (dbR > 36.0) dbR = 36.0;
        linearPhase.binGainL[k] = cast(float) pow(10.0, dbL / 20.0);
        linearPhase.binGainR[k] = cast(float) pow(10.0, dbR / 20.0);
      }
    }

    // Estimate Auto-Gain compensation (average static response across perceptual mid frequencies)
    double targetAutoGain = 1.0;
    if (globalCfg.autoGain && !globalCfg.bypass) {
      static immutable double[7] probeFreqs = [120.0, 250.0, 500.0, 1000.0, 2000.0, 4000.0, 8000.0];
      double sumDb = 0.0;
      foreach (pf; probeFreqs) {
        sumDb += evaluateCombinedResponseDb(pf, bandCfgs, globalCfg, false, StereoPlacement.stereo);
      }
      double avgDb = sumDb / 7.0;
      if (avgDb > 18.0) avgDb = 18.0;
      if (avgDb < -18.0) avgDb = -18.0;
      targetAutoGain = pow(10.0, -avgDb * 0.75 / 20.0);
    }

    const double targetOutGain = pow(10.0, globalCfg.outputGainDb / 20.0)
      * (globalCfg.phaseInvert ? -1.0 : 1.0);
    const double panAngle = (globalCfg.outputPan + 1.0) * 0.25 * PI;
    const double panL = cos(panAngle) * 1.41421356;
    const double panR = sin(panAngle) * 1.41421356;
    const double smoothCoeff = exp(-1.0 / (0.010 * sampleRate));

    float blockPeakL = 0.0f;
    float blockPeakR = 0.0f;

    foreach (i; 0 .. frames) {
      const float rawL = inL[i];
      const float rawR = inR[i];
      double sL = rawL;
      double sR = rawR;

      if (!globalCfg.bypass) {
        if (soloActive) {
          // Band audition mode: listen exclusively to the soloed frequency band
          sL = soloStateL.process(sL, soloCoeffs);
          sR = soloStateR.process(sR, soloCoeffs);
        } else {
          // Update dynamic detectors per sample, refresh biquad coeffs every 16 samples
          dynUpdateCounter++;
          const bool refreshDynCoeffs = (dynUpdateCounter >= 16);
          if (refreshDynCoeffs) dynUpdateCounter = 0;

          // Process all active bands in series (supporting Stereo, L, R, Mid, Side)
          foreach (b; 0 .. MAX_BANDS) {
            const auto cfg = bandCfgs[b];
            if (!cfg.used || !cfg.enabled) continue;

            const bool isSpectral = cfg.spectralMode && shapeSupportsDynamics(cfg.shape)
              && fabs(cfg.dynRangeDb) > 0.05f;
            const bool isDyn = !isSpectral && shapeSupportsDynamics(cfg.shape)
              && fabs(cfg.dynRangeDb) > 0.05f;

            if (isDyn) {
              const double dGain = bands[b].detector.processSample(
                sL, sR,
                cfg.dynRangeDb * gainScale,
                cfg.dynThreshDb,
                cfg.dynAutoThresh,
                cfg.dynAttackMs,
                cfg.dynReleaseMs,
                sampleRate);
              bands[b].currentDynGainDb = cast(float) dGain;
              bands[b].sidechainLevelDb = cast(float) bands[b].detector.currentLevelDb();

              if (refreshDynCoeffs) {
                const float effGain = cfg.gainDb * gainScale + cast(float) dGain;
                if (fabs(bands[b].lastEffectiveGain - effGain) > 0.015f) {
                  bands[b].filter.configure(
                    cfg.shape, cfg.slope, cfg.freq, effGain, cfg.q, sampleRate, globalCfg.processMode);
                  bands[b].lastEffectiveGain = effGain;
                }
              }
            }

            if (!isLinearPhase) {
              final switch (cfg.stereo) {
                case StereoPlacement.stereo:
                  sL = bands[b].filter.processL(sL);
                  sR = bands[b].filter.processR(sR);
                  break;
                case StereoPlacement.left:
                  sL = bands[b].filter.processL(sL);
                  break;
                case StereoPlacement.right:
                  sR = bands[b].filter.processR(sR);
                  break;
                case StereoPlacement.mid: {
                  double m = (sL + sR) * 0.5;
                  const double s = (sL - sR) * 0.5;
                  m = bands[b].filter.processL(m);
                  sL = m + s;
                  sR = m - s;
                  break;
                }
                case StereoPlacement.side: {
                  const double m = (sL + sR) * 0.5;
                  double s = (sL - sR) * 0.5;
                  s = bands[b].filter.processR(s);
                  sL = m + s;
                  sR = m - s;
                  break;
                }
              }
            }

            // Per-band Psychoacoustic Depth Spatial EQ (ISO 9613-1 + Haas + DRR + IACC)
            if (fabs(cfg.depthPct) >= 0.25f) {
              bands[b].spatial.processSample(sL, sR, cfg.freq, cfg.depthPct, sampleRate);
            }
          }

          // Linear Phase zero-phase magnitude pass (1024-pt 4x OLA STFT, 0 deg phase distortion!)
          if (isLinearPhase) {
            float fL = cast(float) sL;
            float fR = cast(float) sR;
            linearPhase.processSample(fL, fR);
            sL = fL;
            sR = fR;
          }

          // Pro-Q 4 Spectral Dynamics pass (zero-latency bypass if numActiveSpectral == 0)
          if (numActiveSpectral > 0) {
            float fL = cast(float) sL;
            float fR = cast(float) sR;
            spectral.processSample(fL, fR, specBands[0 .. numActiveSpectral],
              numActiveSpectral, globalCfg.spectralTilt);
            sL = fL;
            sR = fR;
          }

          // Pro-Q 4 Character Mode (Clean / Subtle / Warm analog saturation)
          if (globalCfg.characterMode != CharacterMode.clean) {
            const double drive = (globalCfg.characterMode == CharacterMode.warm) ? 1.65 : 1.18;
            const double asym = (globalCfg.characterMode == CharacterMode.warm) ? 0.045 : 0.018;
            // Subtle asymmetric tube/transformer harmonic saturation + DC blocker
            sL = tanh((sL + asym * sL * sL) * drive) / drive;
            sR = tanh((sR + asym * sR * sR) * drive) / drive;
            sL = dcStateL.process(sL, dcCoeffs);
            sR = dcStateR.process(sR, dcCoeffs);
          }
        }

        // Smooth output gain & auto-gain
        smoothedOutGain = smoothCoeff * smoothedOutGain + (1.0 - smoothCoeff) * targetOutGain;
        smoothedAutoGain = smoothCoeff * smoothedAutoGain + (1.0 - smoothCoeff) * targetAutoGain;
        const double totalG = smoothedOutGain * smoothedAutoGain;
        sL *= totalG * panL;
        sR *= totalG * panR;
      }

      // Guard against NaN/Inf
      if (!isFinite(sL)) sL = 0.0;
      if (!isFinite(sR)) sR = 0.0;

      const float fOutL = cast(float) sL;
      const float fOutR = cast(float) sR;
      outL[i] = fOutL;
      outR[i] = fOutR;

      const float aL = fabs(fOutL);
      const float aR = fabs(fOutR);
      if (aL > blockPeakL) blockPeakL = aL;
      if (aR > blockPeakR) blockPeakR = aR;

      // Feed Pre/Post FFT spectrum analyzer
      if (globalCfg.analyzerMode != AnalyzerMode.off) {
        analyzer.pushSample(rawL, rawR, fOutL, fOutR, globalCfg.analyzerFreeze, tiltDbPerOct);
      }
    }

    // Smooth peak meter release
    meterPeakL = (blockPeakL > meterPeakL) ? blockPeakL : (meterPeakL * 0.88f + blockPeakL * 0.12f);
    meterPeakR = (blockPeakR > meterPeakR) ? blockPeakR : (meterPeakR * 0.88f + blockPeakR * 0.12f);
  }

  /// Evaluate a single band's static or live (including dynamic gain) magnitude response in dB.
  double evaluateBandResponseDb(
      int bandIdx,
      double freqHz,
      ref const EqBandConfig cfg,
      ref const EqGlobalConfig globalCfg,
      bool includeDynamic) const {
    if (!cfg.used || !cfg.enabled) return 0.0;
    const float gainScale = globalCfg.gainScalePct * 0.01f;
    const float staticGain = shapeUsesGain(cfg.shape) ? (cfg.gainDb * gainScale) : 0.0f;
    const float dynGain = (includeDynamic && !cfg.spectralMode && shapeSupportsDynamics(cfg.shape))
      ? bands[bandIdx].currentDynGainDb : 0.0f;

    MultiStageFilter tmp;
    tmp.configure(cfg.shape, cfg.slope, cfg.freq, staticGain + dynGain, cfg.q,
      sampleRate, globalCfg.processMode);
    return tmp.magnitudeDbAt(freqHz, sampleRate);
  }

  /// Evaluate combined EQ curve in dB at `freqHz` for a target stereo channel filter.
  /// `channelFilter`: StereoPlacement.stereo sums Stereo bands (or all if combined);
  /// Mid/Side/Left/Right sums bands affecting that channel.
  double evaluateCombinedResponseDb(
      double freqHz,
      ref const EqBandConfig[MAX_BANDS] bandCfgs,
      ref const EqGlobalConfig globalCfg,
      bool includeDynamic,
      StereoPlacement channelFilter) const {
    double totalDb = 0.0;
    foreach (b; 0 .. MAX_BANDS) {
      const auto cfg = bandCfgs[b];
      if (!cfg.used || !cfg.enabled) continue;

      bool match = false;
      final switch (channelFilter) {
        case StereoPlacement.stereo:
          match = (cfg.stereo == StereoPlacement.stereo);
          break;
        case StereoPlacement.left:
          match = (cfg.stereo == StereoPlacement.stereo || cfg.stereo == StereoPlacement.left);
          break;
        case StereoPlacement.right:
          match = (cfg.stereo == StereoPlacement.stereo || cfg.stereo == StereoPlacement.right);
          break;
        case StereoPlacement.mid:
          match = (cfg.stereo == StereoPlacement.stereo || cfg.stereo == StereoPlacement.mid);
          break;
        case StereoPlacement.side:
          match = (cfg.stereo == StereoPlacement.stereo || cfg.stereo == StereoPlacement.side);
          break;
      }
      if (!match) continue;
      totalDb += evaluateBandResponseDb(b, freqHz, cfg, globalCfg, includeDynamic);
    }
    return totalDb;
  }

  /// Evaluate a single band's exact unwrapped phase response in radians at `freqHz`.
  double evaluateBandPhaseRad(
      int bandIdx,
      double freqHz,
      ref const EqBandConfig cfg,
      ref const EqGlobalConfig globalCfg,
      bool includeDynamic) const {
    if (!cfg.used || !cfg.enabled) return 0.0;
    const float gainScale = globalCfg.gainScalePct * 0.01f;
    const float staticGain = shapeUsesGain(cfg.shape) ? (cfg.gainDb * gainScale) : 0.0f;
    const float dynGain = (includeDynamic && !cfg.spectralMode && shapeSupportsDynamics(cfg.shape))
      ? bands[bandIdx].currentDynGainDb : 0.0f;

    MultiStageFilter tmp;
    tmp.configure(cfg.shape, cfg.slope, cfg.freq, staticGain + dynGain, cfg.q,
      sampleRate, globalCfg.processMode);
    return tmp.phaseRadAt(freqHz, sampleRate);
  }

  /// Evaluate combined EQ phase response in radians at `freqHz`.
  /// In Linear Phase mode (unless `forceMinimumPhase` is true for comparison),
  /// residual phase distortion is strictly 0.0 rad (or PI when Phase Invert is active).
  double evaluateCombinedPhaseRad(
      double freqHz,
      ref const EqBandConfig[MAX_BANDS] bandCfgs,
      ref const EqGlobalConfig globalCfg,
      bool includeDynamic,
      StereoPlacement channelFilter = StereoPlacement.stereo,
      bool forceMinimumPhase = false) const {
    const double invOffset = globalCfg.phaseInvert ? PI : 0.0;
    if (globalCfg.processMode == ProcessMode.linearPhase && !forceMinimumPhase) {
      return invOffset;
    }

    double totalRad = invOffset;
    foreach (b; 0 .. MAX_BANDS) {
      const auto cfg = bandCfgs[b];
      if (!cfg.used || !cfg.enabled) continue;

      bool match = false;
      final switch (channelFilter) {
        case StereoPlacement.stereo:
          match = (cfg.stereo == StereoPlacement.stereo);
          break;
        case StereoPlacement.left:
          match = (cfg.stereo == StereoPlacement.stereo || cfg.stereo == StereoPlacement.left);
          break;
        case StereoPlacement.right:
          match = (cfg.stereo == StereoPlacement.stereo || cfg.stereo == StereoPlacement.right);
          break;
        case StereoPlacement.mid:
          match = (cfg.stereo == StereoPlacement.stereo || cfg.stereo == StereoPlacement.mid);
          break;
        case StereoPlacement.side:
          match = (cfg.stereo == StereoPlacement.stereo || cfg.stereo == StereoPlacement.side);
          break;
      }
      if (!match) continue;
      totalRad += evaluateBandPhaseRad(b, freqHz, cfg, globalCfg, includeDynamic);
    }
    return totalRad;
  }
}

// =============================================================================
// Pro-Q 4 EQ Sketch Curve-to-Bands Fitter
// =============================================================================

struct SketchPoint {
  float freqHz = 1000.0f;
  float gainDb = 0.0f;
}

/// Fits a user-sketched freehand curve into up to `maxOutBands` clean EQ bands.
/// Detects edge LowCut/HighCut rolloffs as well as prominent local peaks & valleys.
@nogc nothrow pure @safe
int fitSketchToBands(
    scope const SketchPoint[] rawPoints,
    ref EqBandConfig[MAX_BANDS] outBands,
    int maxOutBands = 6) {
  if (rawPoints.length < 2 || maxOutBands <= 0) return 0;

  // Resample sketch onto a 64-point log-frequency grid covering the drawn span
  enum int GRID = 64;
  float minF = rawPoints[0].freqHz;
  float maxF = rawPoints[0].freqHz;
  foreach (pt; rawPoints) {
    if (pt.freqHz < minF) minF = pt.freqHz;
    if (pt.freqHz > maxF) maxF = pt.freqHz;
  }
  if (minF < 20.0f) minF = 20.0f;
  if (maxF > 20000.0f) maxF = 20000.0f;
  if (maxF <= minF * 1.05f) {
    // Tiny single-spot gesture -> single Bell
    EqBandConfig b;
    b.used = true;
    b.enabled = true;
    b.freq = rawPoints[$ - 1].freqHz;
    b.gainDb = rawPoints[$ - 1].gainDb;
    b.q = 1.2f;
    b.shape = FilterShape.bell;
    b.slope = FilterSlope.s12;
    outBands[0] = b;
    return 1;
  }

  float[GRID] gridF = 0.0f;
  float[GRID] gridG = 0.0f;
  const float logMin = log(minF);
  const float logMax = log(maxF);

  foreach (i; 0 .. GRID) {
    const float t = cast(float) i / cast(float)(GRID - 1);
    const float f = exp(logMin + t * (logMax - logMin));
    gridF[i] = f;

    // Nearest-neighbor weighted interpolation from rawPoints
    float sumW = 0.0f;
    float sumG = 0.0f;
    const float lf = log(f);
    foreach (pt; rawPoints) {
      const float d = lf - log(pt.freqHz < 10.0f ? 10.0f : pt.freqHz);
      const float w = exp(-d * d * 45.0f);
      sumW += w;
      sumG += w * pt.gainDb;
    }
    gridG[i] = (sumW > 1e-6f) ? (sumG / sumW) : 0.0f;
  }

  int count = 0;

  // Check for Low-Cut at low edge (deep drop below -9 dB on left edge)
  if (minF < 300.0f && gridG[0] < -9.0f && gridG[8] > gridG[0] + 4.0f && count < maxOutBands) {
    // Find -3 dB crossing
    float cutF = minF;
    foreach (i; 0 .. GRID / 2) {
      if (gridG[i] >= -3.0f) {
        cutF = gridF[i];
        break;
      }
    }
    EqBandConfig b;
    b.used = true;
    b.enabled = true;
    b.freq = cutF;
    b.gainDb = 0.0f;
    b.q = 0.71f;
    b.shape = FilterShape.lowCut;
    b.slope = FilterSlope.s18;
    outBands[count++] = b;
  }

  // Check for High-Cut at high edge
  if (maxF > 3000.0f && gridG[GRID - 1] < -9.0f && gridG[GRID - 9] > gridG[GRID - 1] + 4.0f && count < maxOutBands) {
    float cutF = maxF;
    for (int i = GRID - 1; i >= GRID / 2; --i) {
      if (gridG[i] >= -3.0f) {
        cutF = gridF[i];
        break;
      }
    }
    EqBandConfig b;
    b.used = true;
    b.enabled = true;
    b.freq = cutF;
    b.gainDb = 0.0f;
    b.q = 0.71f;
    b.shape = FilterShape.highCut;
    b.slope = FilterSlope.s18;
    outBands[count++] = b;
  }

  // Greedy residual matching: iteratively place Bell bands at largest remaining |error|
  float[GRID] residual;
  foreach (i; 0 .. GRID) {
    // Ignore regions already explained by low-cut/high-cut
    residual[i] = gridG[i];
  }

  while (count < maxOutBands) {
    int bestIdx = -1;
    float bestAbs = 1.2f; // Minimum 1.2 dB significance threshold
    foreach (i; 1 .. GRID - 1) {
      const float a = fabs(residual[i]);
      if (a > bestAbs) {
        bestAbs = a;
        bestIdx = i;
      }
    }
    if (bestIdx < 0) break;

    const float peakFreq = gridF[bestIdx];
    const float peakGain = residual[bestIdx];

    // Estimate bandwidth from half-amplitude crossings
    const float halfG = peakGain * 0.5f;
    int leftIdx = bestIdx;
    while (leftIdx > 0 && ((peakGain > 0 && residual[leftIdx] > halfG) ||
                           (peakGain < 0 && residual[leftIdx] < halfG))) {
      leftIdx--;
    }
    int rightIdx = bestIdx;
    while (rightIdx < GRID - 1 && ((peakGain > 0 && residual[rightIdx] > halfG) ||
                                   (peakGain < 0 && residual[rightIdx] < halfG))) {
      rightIdx++;
    }
    float bwOct = log2(gridF[rightIdx] / (gridF[leftIdx] + 1e-3f));
    if (bwOct < 0.2f) bwOct = 0.2f;
    if (bwOct > 4.0f) bwOct = 4.0f;
    float estQ = 1.414f / bwOct;
    if (estQ < 0.35f) estQ = 0.35f;
    if (estQ > 8.0f) estQ = 8.0f;

    EqBandConfig b;
    b.used = true;
    b.enabled = true;
    b.freq = peakFreq;
    b.gainDb = peakGain;
    if (b.gainDb > 24.0f) b.gainDb = 24.0f;
    if (b.gainDb < -24.0f) b.gainDb = -24.0f;
    b.q = estQ;
    b.shape = FilterShape.bell;
    b.slope = FilterSlope.s12;
    outBands[count++] = b;

    // Subtract approximate Gaussian bell from residual
    const float sigma = 0.5f * bwOct;
    foreach (i; 0 .. GRID) {
      const float dOct = log2(gridF[i] / peakFreq);
      const float bellApprox = peakGain * exp(-0.5f * (dOct / sigma) * (dOct / sigma));
      residual[i] -= bellApprox;
    }
  }

  return count;
}

// =============================================================================
// Unit Tests
// =============================================================================

unittest {
  EqEngine eng;
  eng.init(48000.0);

  EqGlobalConfig gcfg;
  EqBandConfig[MAX_BANDS] bcfgs;

  // Band 0: +6 dB Bell at 1 kHz
  bcfgs[0].used = true;
  bcfgs[0].enabled = true;
  bcfgs[0].freq = 1000.0f;
  bcfgs[0].gainDb = 6.0f;
  bcfgs[0].q = 1.0f;
  bcfgs[0].shape = FilterShape.bell;

  float[512] inL, inR, outL, outR;
  foreach (i; 0 .. 512) {
    const float s = 0.25f * sin(2.0f * cast(float) PI * 1000.0f * cast(float) i / 48000.0f);
    inL[i] = s;
    inR[i] = s;
  }
  eng.processBlock(inL.ptr, inR.ptr, outL.ptr, outR.ptr, 512, gcfg, bcfgs);
  // Output peak should be boosted by ~2x (+6 dB) -> ~0.5
  float maxOut = 0.0f;
  foreach (i; 256 .. 512) {
    if (fabs(outL[i]) > maxOut) maxOut = fabs(outL[i]);
  }
  assert(maxOut > 0.45f && maxOut < 0.55f, "Bell +6 dB should boost 1 kHz sine by ~2x");

  // EQ Sketch fitter test: sketch a bump at 1 kHz and dip at 4 kHz
  SketchPoint[16] pts;
  foreach (i; 0 .. 16) {
    const float f = 100.0f * pow(100.0f, cast(float) i / 15.0f);
    const float g = 6.0f * exp(-pow(log2(f / 1000.0f), 2.0f) * 2.0f)
                  - 5.0f * exp(-pow(log2(f / 4000.0f), 2.0f) * 3.0f);
    pts[i] = SketchPoint(f, g);
  }
  EqBandConfig[MAX_BANDS] fitted;
  const int nFitted = fitSketchToBands(pts[], fitted, 4);
  assert(nFitted >= 2, "EQ Sketch should fit both peak and dip");
}
