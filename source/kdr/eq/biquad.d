/**
 * Double-precision multi-stage biquad filter & dynamic EQ detector for kdr-eq.
 *
 * Supports all 9 Pro-Q 4 filter shapes (Bell, LowShelf, HighShelf, LowCut,
 * HighCut, Notch, BandPass, TiltShelf, FlatTilt), 8 slopes (6..96 dB/oct),
 * Natural Phase high-frequency cramping compensation, exact complex frequency
 * response H(e^{jw}) evaluation, and per-band Dynamic EQ sidechain detection.
 *
 * Copyright: kdr 2026.
 * License: Boost License 1.0.
 */
module kdr.eq.biquad;

import std.math : PI, sin, cos, tan, sinh, sqrt, pow, log10, exp, fabs, atan2, isNaN, isFinite;

import kdr.eq.params : FilterShape, FilterSlope, ProcessMode, allPassStageCounts;

enum int MAX_STAGES = 16; // Up to 96 dB/oct (8 biquads) or 16x cascaded 2nd-order All-Pass Disperser

// =============================================================================
// Double-Precision Biquad Stage (Transposed Direct Form II)
// =============================================================================

struct BiquadCoeffs {
  double b0 = 1.0;
  double b1 = 0.0;
  double b2 = 0.0;
  double a1 = 0.0;
  double a2 = 0.0;

  @nogc nothrow pure @safe:

  void setIdentity() {
    b0 = 1.0;
    b1 = 0.0;
    b2 = 0.0;
    a1 = 0.0;
    a2 = 0.0;
  }

  /// Evaluate squared magnitude |H(e^{jw})|^2 at normalized angular frequency w = 2*pi*f/fs.
  double magnitudeSquaredAt(double w) const {
    const double cw = cos(w);
    const double sw = sin(w);
    const double c2w = 2.0 * cw * cw - 1.0;
    const double s2w = 2.0 * sw * cw;

    const double numR = b0 + b1 * cw + b2 * c2w;
    const double numI = -(b1 * sw + b2 * s2w);
    const double denR = 1.0 + a1 * cw + a2 * c2w;
    const double denI = -(a1 * sw + a2 * s2w);

    const double numMag2 = numR * numR + numI * numI;
    const double denMag2 = denR * denR + denI * denI;
    if (denMag2 <= 1e-30) return 1.0;
    return numMag2 / denMag2;
  }

  /// Evaluate exact phase angle arg(H(e^{jw})) in radians (-pi .. +pi).
  double phaseRadAt(double w) const {
    const double cw = cos(w);
    const double sw = sin(w);
    const double c2w = 2.0 * cw * cw - 1.0;
    const double s2w = 2.0 * sw * cw;

    const double numR = b0 + b1 * cw + b2 * c2w;
    const double numI = -(b1 * sw + b2 * s2w);
    const double denR = 1.0 + a1 * cw + a2 * c2w;
    const double denI = -(a1 * sw + a2 * s2w);

    // arg(N / D) = arg(N * conj(D))
    const double re = numR * denR + numI * denI;
    const double im = numI * denR - numR * denI;
    return atan2(im, re);
  }
}

struct BiquadState {
  double z1 = 0.0;
  double z2 = 0.0;

  @nogc nothrow pure @safe:

  void reset() {
    z1 = 0.0;
    z2 = 0.0;
  }

  double process(double x, ref const BiquadCoeffs c) {
    const double y = c.b0 * x + z1;
    z1 = c.b1 * x - c.a1 * y + z2;
    z2 = c.b2 * x - c.a2 * y;
    // Flush denormals
    if (fabs(z1) < 1e-24) z1 = 0.0;
    if (fabs(z2) < 1e-24) z2 = 0.0;
    return y;
  }
}

// =============================================================================
// Biquad Coefficient Design (RBJ + First-Order + Analog-Matched Cramping Comp)
// =============================================================================

@nogc nothrow pure @safe:

private double clampFreq(double freq, double sampleRate) {
  const double nyq = sampleRate * 0.492;
  if (freq < 10.0) return 10.0;
  if (freq > nyq) return nyq;
  return freq;
}

/// First-order (6 dB/oct) Low-Cut (High-Pass) bilinear transform.
BiquadCoeffs designFirstOrderHP(double freq, double sampleRate) {
  BiquadCoeffs c;
  const double f = clampFreq(freq, sampleRate);
  const double K = tan(PI * f / sampleRate);
  const double norm = 1.0 / (1.0 + K);
  c.b0 = norm;
  c.b1 = -norm;
  c.b2 = 0.0;
  c.a1 = (K - 1.0) * norm;
  c.a2 = 0.0;
  return c;
}

/// First-order (6 dB/oct) High-Cut (Low-Pass) bilinear transform.
BiquadCoeffs designFirstOrderLP(double freq, double sampleRate) {
  BiquadCoeffs c;
  const double f = clampFreq(freq, sampleRate);
  const double K = tan(PI * f / sampleRate);
  const double norm = 1.0 / (1.0 + K);
  c.b0 = K * norm;
  c.b1 = K * norm;
  c.b2 = 0.0;
  c.a1 = (K - 1.0) * norm;
  c.a2 = 0.0;
  return c;
}

/// 2nd-order High-Pass (Low-Cut).
BiquadCoeffs designHP2(double freq, double q, double sampleRate) {
  BiquadCoeffs c;
  const double f = clampFreq(freq, sampleRate);
  if (q < 0.05) q = 0.05;
  const double w0 = 2.0 * PI * f / sampleRate;
  const double cw = cos(w0);
  const double sw = sin(w0);
  const double alpha = sw / (2.0 * q);
  const double a0 = 1.0 + alpha;
  const double invA0 = 1.0 / a0;
  c.b0 = ((1.0 + cw) * 0.5) * invA0;
  c.b1 = -(1.0 + cw) * invA0;
  c.b2 = ((1.0 + cw) * 0.5) * invA0;
  c.a1 = (-2.0 * cw) * invA0;
  c.a2 = (1.0 - alpha) * invA0;
  return c;
}

/// 2nd-order Low-Pass (High-Cut).
BiquadCoeffs designLP2(double freq, double q, double sampleRate) {
  BiquadCoeffs c;
  const double f = clampFreq(freq, sampleRate);
  if (q < 0.05) q = 0.05;
  const double w0 = 2.0 * PI * f / sampleRate;
  const double cw = cos(w0);
  const double sw = sin(w0);
  const double alpha = sw / (2.0 * q);
  const double a0 = 1.0 + alpha;
  const double invA0 = 1.0 / a0;
  c.b0 = ((1.0 - cw) * 0.5) * invA0;
  c.b1 = (1.0 - cw) * invA0;
  c.b2 = ((1.0 - cw) * 0.5) * invA0;
  c.a1 = (-2.0 * cw) * invA0;
  c.a2 = (1.0 - alpha) * invA0;
  return c;
}

/// Peaking Bell EQ (standard RBJ or Nyquist-matched Natural Phase).
BiquadCoeffs designBell(double freq, double gainDb, double q, double sampleRate, bool naturalPhase) {
  BiquadCoeffs c;
  if (fabs(gainDb) < 1e-4) {
    c.setIdentity();
    return c;
  }
  const double f = clampFreq(freq, sampleRate);
  if (q < 0.025) q = 0.025;

  if (naturalPhase && f > sampleRate * 0.08) {
    // Vicanek / analog-matched peaking EQ that avoids Nyquist cramping
    const double w0 = 2.0 * PI * f / sampleRate;
    const double G = pow(10.0, gainDb / 20.0);
    const double phi0 = sin(w0 * 0.5);
    const double phi0Sq = phi0 * phi0;
    const double phi1 = 1.0 - phi0Sq;

    // Analog prototype poles mapped via impulse-invariant decay
    const double bw = w0 / q;
    const double r = exp(-bw * 0.5 / sqrt(G > 1.0 ? G : 1.0 / G));
    const double a1 = -2.0 * r * cos(w0);
    const double a2 = r * r;

    const double A0 = (1.0 + a1 + a2) * (1.0 + a1 + a2);
    const double A1 = (1.0 - a1 + a2) * (1.0 - a1 + a2);
    const double A2 = -4.0 * a2;

    // Solve B0, B1, B2 for DC = 1, peak at w0 = G^2, and smooth Nyquist response
    const double G2 = G * G;
    const double denAtW0 = A0 * phi1 * phi1 + A1 * phi0Sq * phi0Sq + A2 * phi0Sq * phi1;
    // Target Nyquist gain matched to analog prototype at f = fs/2
    const double ratioNyq = (sampleRate * 0.5) / f;
    const double xNyq = ratioNyq - 1.0 / ratioNyq;
    const double numAn = (G * G) / (q * q) + xNyq * xNyq;
    const double denAn = 1.0 / (q * q) + xNyq * xNyq;
    const double Gnyq2 = (G >= 1.0) ? (numAn / denAn) : (denAn / numAn);

    const double B0 = A0;
    const double B1 = A1 * Gnyq2;
    double B2 = (G2 * denAtW0 - B0 * phi1 * phi1 - B1 * phi0Sq * phi0Sq) / (phi0Sq * phi1 + 1e-18);

    const double W = 0.5 * (sqrt(B0) + sqrt(B1));
    double b0, b1, b2;
    const double disc = W * W + 0.25 * B2;
    if (disc >= 0.0 && isFinite(disc)) {
      b0 = 0.5 * (W + sqrt(disc));
      b1 = 0.5 * (sqrt(B0) - sqrt(B1));
      b2 = -0.25 * B2 / (b0 + 1e-18);
      if (isFinite(b0) && isFinite(b1) && isFinite(b2) && fabs(b0) < 1e4) {
        c.b0 = b0;
        c.b1 = b1;
        c.b2 = b2;
        c.a1 = a1;
        c.a2 = a2;
        return c;
      }
    }
  }

  // Standard RBJ Audio EQ Cookbook Peaking EQ
  const double A = pow(10.0, gainDb / 40.0);
  const double w0 = 2.0 * PI * f / sampleRate;
  const double cw = cos(w0);
  const double sw = sin(w0);
  const double alpha = sw / (2.0 * q);
  const double a0 = 1.0 + alpha / A;
  const double invA0 = 1.0 / a0;

  c.b0 = (1.0 + alpha * A) * invA0;
  c.b1 = (-2.0 * cw) * invA0;
  c.b2 = (1.0 - alpha * A) * invA0;
  c.a1 = (-2.0 * cw) * invA0;
  c.a2 = (1.0 - alpha / A) * invA0;
  return c;
}

/// Low Shelf EQ with Q control.
BiquadCoeffs designLowShelf(double freq, double gainDb, double q, double sampleRate) {
  BiquadCoeffs c;
  if (fabs(gainDb) < 1e-4) {
    c.setIdentity();
    return c;
  }
  const double f = clampFreq(freq, sampleRate);
  if (q < 0.1) q = 0.1;
  const double A = pow(10.0, gainDb / 40.0);
  const double w0 = 2.0 * PI * f / sampleRate;
  const double cw = cos(w0);
  const double sw = sin(w0);
  const double alpha = sw / (2.0 * q);
  const double twoSqrtAAlpha = 2.0 * sqrt(A) * alpha;

  const double a0 = (A + 1.0) + (A - 1.0) * cw + twoSqrtAAlpha;
  const double invA0 = 1.0 / a0;
  c.b0 = (A * ((A + 1.0) - (A - 1.0) * cw + twoSqrtAAlpha)) * invA0;
  c.b1 = (2.0 * A * ((A - 1.0) - (A + 1.0) * cw)) * invA0;
  c.b2 = (A * ((A + 1.0) - (A - 1.0) * cw - twoSqrtAAlpha)) * invA0;
  c.a1 = (-2.0 * ((A - 1.0) + (A + 1.0) * cw)) * invA0;
  c.a2 = ((A + 1.0) + (A - 1.0) * cw - twoSqrtAAlpha) * invA0;
  return c;
}

/// High Shelf EQ with Q control.
BiquadCoeffs designHighShelf(double freq, double gainDb, double q, double sampleRate) {
  BiquadCoeffs c;
  if (fabs(gainDb) < 1e-4) {
    c.setIdentity();
    return c;
  }
  const double f = clampFreq(freq, sampleRate);
  if (q < 0.1) q = 0.1;
  const double A = pow(10.0, gainDb / 40.0);
  const double w0 = 2.0 * PI * f / sampleRate;
  const double cw = cos(w0);
  const double sw = sin(w0);
  const double alpha = sw / (2.0 * q);
  const double twoSqrtAAlpha = 2.0 * sqrt(A) * alpha;

  const double a0 = (A + 1.0) - (A - 1.0) * cw + twoSqrtAAlpha;
  const double invA0 = 1.0 / a0;
  c.b0 = (A * ((A + 1.0) + (A - 1.0) * cw + twoSqrtAAlpha)) * invA0;
  c.b1 = (-2.0 * A * ((A - 1.0) + (A + 1.0) * cw)) * invA0;
  c.b2 = (A * ((A + 1.0) + (A - 1.0) * cw - twoSqrtAAlpha)) * invA0;
  c.a1 = (2.0 * ((A - 1.0) - (A + 1.0) * cw)) * invA0;
  c.a2 = ((A + 1.0) - (A - 1.0) * cw - twoSqrtAAlpha) * invA0;
  return c;
}

/// Notch (Band-Reject) EQ.
BiquadCoeffs designNotch(double freq, double q, double sampleRate) {
  BiquadCoeffs c;
  const double f = clampFreq(freq, sampleRate);
  if (q < 0.05) q = 0.05;
  const double w0 = 2.0 * PI * f / sampleRate;
  const double cw = cos(w0);
  const double sw = sin(w0);
  const double alpha = sw / (2.0 * q);
  const double a0 = 1.0 + alpha;
  const double invA0 = 1.0 / a0;
  c.b0 = invA0;
  c.b1 = (-2.0 * cw) * invA0;
  c.b2 = invA0;
  c.a1 = (-2.0 * cw) * invA0;
  c.a2 = (1.0 - alpha) * invA0;
  return c;
}

/// Constant-0-dB-peak Band-Pass filter (for BandPass shape & Band Solo/Sidechain).
BiquadCoeffs designBandPass(double freq, double q, double sampleRate) {
  BiquadCoeffs c;
  const double f = clampFreq(freq, sampleRate);
  if (q < 0.05) q = 0.05;
  const double w0 = 2.0 * PI * f / sampleRate;
  const double cw = cos(w0);
  const double sw = sin(w0);
  const double alpha = sw / (2.0 * q);
  const double a0 = 1.0 + alpha;
  const double invA0 = 1.0 / a0;
  c.b0 = alpha * invA0;
  c.b1 = 0.0;
  c.b2 = -alpha * invA0;
  c.a1 = (-2.0 * cw) * invA0;
  c.a2 = (1.0 - alpha) * invA0;
  return c;
}

/// 2nd-order All-Pass filter (flat 0 dB magnitude, 360-degree phase rotation at `freq`).
/// Cascading multiple stages creates a Disperser-style transient phase dispersion effect!
BiquadCoeffs designAllPass2(double freq, double q, double sampleRate) {
  BiquadCoeffs c;
  const double f = clampFreq(freq, sampleRate);
  if (q < 0.05) q = 0.05;
  const double w0 = 2.0 * PI * f / sampleRate;
  const double cw = cos(w0);
  const double sw = sin(w0);
  const double alpha = sw / (2.0 * q);
  const double a0 = 1.0 + alpha;
  const double invA0 = 1.0 / a0;
  c.b0 = (1.0 - alpha) * invA0;
  c.b1 = (-2.0 * cw) * invA0;
  c.b2 = (1.0 + alpha) * invA0;
  c.a1 = (-2.0 * cw) * invA0;
  c.a2 = (1.0 - alpha) * invA0;
  return c;
}

// =============================================================================
// Multi-Stage Filter (Up to 8 Cascaded Biquads = 96 dB/oct Brickwall)
// =============================================================================

struct MultiStageFilter {
  BiquadCoeffs[MAX_STAGES] coeffs;
  BiquadState[MAX_STAGES] stateL;
  BiquadState[MAX_STAGES] stateR;
  int numStages = 0;

  @nogc nothrow pure @safe:

  void reset() {
    foreach (i; 0 .. MAX_STAGES) {
      stateL[i].reset();
      stateR[i].reset();
    }
  }

  /// Compute all cascaded biquad stages for the given band parameters.
  void configure(
      FilterShape shape,
      FilterSlope slope,
      double freq,
      double gainDb,
      double q,
      double sampleRate,
      ProcessMode procMode) {
    if (sampleRate <= 0.0) {
      numStages = 0;
      return;
    }
    const bool natPhase = (procMode == ProcessMode.naturalPhase);

    final switch (shape) {
      case FilterShape.bell: {
        // Slopes > 12 dB/oct cascade multiple bells with fractional gain for steeper skirts
        int stages = 1;
        if (slope == FilterSlope.s24) stages = 2;
        else if (slope == FilterSlope.s36) stages = 3;
        else if (slope >= FilterSlope.s48) stages = 4;

        numStages = stages;
        const double stageGain = gainDb / cast(double) stages;
        // Slightly widen Q per stage when cascading to keep musical bandwidth
        const double stageQ = q * (stages == 1 ? 1.0 : (1.0 + 0.15 * (stages - 1)));
        foreach (i; 0 .. stages) {
          coeffs[i] = designBell(freq, stageGain, stageQ, sampleRate, natPhase);
        }
        break;
      }

      case FilterShape.lowShelf: {
        int stages = 1;
        if (slope == FilterSlope.s24) stages = 2;
        else if (slope == FilterSlope.s36) stages = 3;
        else if (slope >= FilterSlope.s48) stages = 4;

        numStages = stages;
        const double stageGain = gainDb / cast(double) stages;
        foreach (i; 0 .. stages) {
          coeffs[i] = designLowShelf(freq, stageGain, q * 0.70710678, sampleRate);
        }
        break;
      }

      case FilterShape.highShelf: {
        int stages = 1;
        if (slope == FilterSlope.s24) stages = 2;
        else if (slope == FilterSlope.s36) stages = 3;
        else if (slope >= FilterSlope.s48) stages = 4;

        numStages = stages;
        const double stageGain = gainDb / cast(double) stages;
        foreach (i; 0 .. stages) {
          coeffs[i] = designHighShelf(freq, stageGain, q * 0.70710678, sampleRate);
        }
        break;
      }

      case FilterShape.lowCut:
      case FilterShape.highCut: {
        const bool isHP = (shape == FilterShape.lowCut);
        // Butterworth pole distribution for 1..16th order!
        int order = 2;
        final switch (slope) {
          case FilterSlope.s6:  order = 1; break;
          case FilterSlope.s12: order = 2; break;
          case FilterSlope.s18: order = 3; break;
          case FilterSlope.s24: order = 4; break;
          case FilterSlope.s36: order = 6; break;
          case FilterSlope.s48: order = 8; break;
          case FilterSlope.s72: order = 12; break;
          case FilterSlope.s96: order = 16; break;
        }
        int idx = 0;
        const int numBiquads = order / 2;
        const bool hasOdd = (order % 2) == 1;
        // Scale user Q around neutral 0.7071 on the primary resonant stage
        const double qScale = (q / 0.70710678);

        if (hasOdd) {
          coeffs[idx++] = isHP ? designFirstOrderHP(freq, sampleRate)
                               : designFirstOrderLP(freq, sampleRate);
        }
        foreach (k; 0 .. numBiquads) {
          // Exact Butterworth Q_k = 1 / (2 * cos(pi * (2*k + 1) / (2*order)))
          const double angle = PI * (2.0 * k + 1.0 + (hasOdd ? 1.0 : 0.0)) / (2.0 * order);
          double bwQ = 0.5 / cos(angle);
          // Apply user resonance Q to the highest-Q stage
          if (k == numBiquads - 1) {
            bwQ *= qScale;
            if (bwQ < 0.1) bwQ = 0.1;
            if (bwQ > 30.0) bwQ = 30.0;
          }
          coeffs[idx++] = isHP ? designHP2(freq, bwQ, sampleRate)
                               : designLP2(freq, bwQ, sampleRate);
        }
        numStages = idx;
        break;
      }

      case FilterShape.notch: {
        int stages = 1;
        if (slope >= FilterSlope.s24) stages = 2;
        if (slope >= FilterSlope.s48) stages = 3;
        numStages = stages;
        foreach (i; 0 .. stages) {
          coeffs[i] = designNotch(freq, q, sampleRate);
        }
        break;
      }

      case FilterShape.bandPass: {
        int stages = 1;
        if (slope >= FilterSlope.s24) stages = 2;
        if (slope >= FilterSlope.s48) stages = 3;
        numStages = stages;
        foreach (i; 0 .. stages) {
          coeffs[i] = designBandPass(freq, q, sampleRate);
        }
        break;
      }

      case FilterShape.tiltShelf: {
        // Symmetric tilt shelf: +gain/2 above pivot, -gain/2 below pivot
        numStages = 2;
        const double shelfQ = q * 0.70710678;
        coeffs[0] = designHighShelf(freq, gainDb * 0.5, shelfQ, sampleRate);
        coeffs[1] = designLowShelf(freq, -gainDb * 0.5, shelfQ, sampleRate);
        break;
      }

      case FilterShape.flatTilt: {
        // Pro-Q 4 Flat Tilt: 4 log-spaced gentle shelves spanning 4 octaves around pivot
        // producing a remarkably linear dB/octave slope across the audible spectrum!
        numStages = 4;
        const double perStage = gainDb * 0.25;
        static immutable double[4] mults = [0.25, 0.65, 1.55, 4.0];
        foreach (i; 0 .. 4) {
          const double fStage = clampFreq(freq * mults[i], sampleRate);
          coeffs[i] = designHighShelf(fStage, perStage, 0.5, sampleRate);
        }
        // Normalize center pivot so gain at `freq` is ~0 dB
        const double wPivot = 2.0 * PI * clampFreq(freq, sampleRate) / sampleRate;
        double mag2 = 1.0;
        foreach (i; 0 .. 4) mag2 *= coeffs[i].magnitudeSquaredAt(wPivot);
        if (mag2 > 1e-12) {
          const double invGain = 1.0 / sqrt(mag2);
          coeffs[0].b0 *= invGain;
          coeffs[0].b1 *= invGain;
          coeffs[0].b2 *= invGain;
        }
        break;
      }

      case FilterShape.allPass: {
        // Multi-stage 2nd-order All-Pass Disperser (1x..16x cascaded APF stages!)
        const int sIdx = cast(int) slope;
        const int stages = (sIdx >= 0 && sIdx < cast(int) allPassStageCounts.length)
          ? allPassStageCounts[sIdx] : 4;
        numStages = (stages > MAX_STAGES) ? MAX_STAGES : stages;
        const BiquadCoeffs ap = designAllPass2(freq, q, sampleRate);
        foreach (i; 0 .. numStages) {
          coeffs[i] = ap;
        }
        break;
      }
    }
  }

  double processL(double x) {
    double y = x;
    foreach (i; 0 .. numStages) {
      y = stateL[i].process(y, coeffs[i]);
    }
    return y;
  }

  double processR(double x) {
    double y = x;
    foreach (i; 0 .. numStages) {
      y = stateR[i].process(y, coeffs[i]);
    }
    return y;
  }

  /// Evaluate exact combined frequency response in dB at `freqHz`.
  double magnitudeDbAt(double freqHz, double sampleRate) const {
    if (numStages <= 0 || sampleRate <= 0.0) return 0.0;
    const double w = 2.0 * PI * freqHz / sampleRate;
    double mag2 = 1.0;
    foreach (i; 0 .. numStages) {
      mag2 *= coeffs[i].magnitudeSquaredAt(w);
    }
    if (mag2 <= 1e-12) return -120.0;
    return 10.0 * log10(mag2);
  }

  /// Evaluate exact combined unwrapped phase response in radians at `freqHz`.
  double phaseRadAt(double freqHz, double sampleRate) const {
    if (numStages <= 0 || sampleRate <= 0.0) return 0.0;
    const double w = 2.0 * PI * freqHz / sampleRate;
    double totalPhase = 0.0;
    foreach (i; 0 .. numStages) {
      totalPhase += coeffs[i].phaseRadAt(w);
    }
    return totalPhase;
  }
}

// =============================================================================
// Per-Band Dynamic EQ Sidechain Detector & Gain Computer
// =============================================================================

struct DynamicDetector {
  BiquadCoeffs scCoeffs;
  BiquadState scStateL;
  BiquadState scStateR;

  double envLevel = 0.0;      // Fast envelope follower (linear)
  double autoRefEnv = 0.05;   // Slow program-dependent average for Auto-Threshold
  double smoothedGainDb = 0.0;

  @nogc nothrow pure @safe:

  void reset() {
    scStateL.reset();
    scStateR.reset();
    envLevel = 0.0;
    autoRefEnv = 0.05;
    smoothedGainDb = 0.0;
  }

  /// Tune the sidechain detector bandpass filter to the band's frequency & Q.
  void configureSidechain(double freq, double q, double sampleRate) {
    double scQ = q;
    if (scQ < 0.7) scQ = 0.7;
    if (scQ > 8.0) scQ = 8.0;
    scCoeffs = designBandPass(freq, scQ, sampleRate);
  }

  /// Process one stereo sample through the sidechain detector and update dynamic gain.
  /// Returns the current dynamic gain offset in dB.
  double processSample(
      double inL,
      double inR,
      double dynRangeDb,
      double threshDb,
      bool autoThresh,
      double attackMs,
      double releaseMs,
      double sampleRate) {
    // Filter stereo signal through tuned sidechain bandpass
    const double fL = scStateL.process(inL, scCoeffs);
    const double fR = scStateR.process(inR, scCoeffs);
    const double mag = 0.5 * (fabs(fL) + fabs(fR));

    // Envelope follower with explicit Pro-Q 4 Attack & Release times
    const double atkSec = (attackMs < 0.5 ? 0.5 : attackMs) * 0.001;
    const double relSec = (releaseMs < 5.0 ? 5.0 : releaseMs) * 0.001;
    const double atkCoeff = exp(-1.0 / (atkSec * sampleRate));
    const double relCoeff = exp(-1.0 / (relSec * sampleRate));

    if (mag > envLevel) {
      envLevel = atkCoeff * envLevel + (1.0 - atkCoeff) * mag;
    } else {
      envLevel = relCoeff * envLevel + (1.0 - relCoeff) * mag;
    }

    // Slow ~1.5s tracker for Auto-Threshold
    const double autoCoeff = exp(-1.0 / (1.5 * sampleRate));
    autoRefEnv = autoCoeff * autoRefEnv + (1.0 - autoCoeff) * (mag + 1e-5);

    const double levelDb = (envLevel > 1e-6) ? (20.0 * log10(envLevel)) : -120.0;
    double effThreshDb = threshDb;
    if (autoThresh) {
      // Auto threshold tracks ~7 dB below the slow program average so musical
      // peaks drive the dynamic EQ responsively (Pro-Q 4 style feel)
      const double refDb = (autoRefEnv > 1e-6) ? (20.0 * log10(autoRefEnv)) : -60.0;
      effThreshDb = refDb - 7.0;
      if (effThreshDb < -60.0) effThreshDb = -60.0;
      if (effThreshDb > -6.0) effThreshDb = -6.0;
    }

    // Soft-knee (6 dB knee width) responsive dynamic gain transfer function
    const double knee = 6.0;
    const double overDb = levelDb - effThreshDb;
    double ratioFactor = 0.0;
    if (overDb <= -knee * 0.5) {
      ratioFactor = 0.0;
    } else if (overDb >= knee * 0.5) {
      // Reaches ~65% of full dynRange at +8 dB over threshold, smoothly saturating to 100%
      const double excess = overDb;
      ratioFactor = excess / (excess + 4.5);
    } else {
      const double t = (overDb + knee * 0.5) / knee;
      const double softOver = 0.5 * knee * t * t;
      ratioFactor = softOver / (softOver + 4.5);
    }

    const double targetDynDb = dynRangeDb * ratioFactor;
    // Fast-response smoothing (2.5 ms) so transients visibly pump without zipper noise
    const double smoothCoeff = exp(-1.0 / (0.0025 * sampleRate));
    smoothedGainDb = smoothCoeff * smoothedGainDb + (1.0 - smoothCoeff) * targetDynDb;
    return smoothedGainDb;
  }

  double currentLevelDb() const {
    return (envLevel > 1e-6) ? (20.0 * log10(envLevel)) : -120.0;
  }
}

// =============================================================================
// Unit Tests
// =============================================================================

unittest {
  // 1. Bell filter +6 dB at 1 kHz should have ~+6 dB response at 1 kHz and ~0 dB at 50 Hz
  MultiStageFilter f;
  f.configure(FilterShape.bell, FilterSlope.s12, 1000.0, 6.0, 1.0, 48000.0, ProcessMode.zeroLatency);
  assert(fabs(f.magnitudeDbAt(1000.0, 48000.0) - 6.0) < 0.05);
  assert(fabs(f.magnitudeDbAt(50.0, 48000.0)) < 0.25);

  // 2. LowCut 96 dB/oct Brickwall at 100 Hz should attenuate 50 Hz by ~96 dB and pass 1 kHz at ~0 dB
  f.configure(FilterShape.lowCut, FilterSlope.s96, 100.0, 0.0, 0.7071, 48000.0, ProcessMode.zeroLatency);
  assert(f.numStages == 8);
  assert(f.magnitudeDbAt(50.0, 48000.0) < -85.0);
  assert(fabs(f.magnitudeDbAt(1000.0, 48000.0)) < 0.05);

  // 3. TiltShelf +6 dB at 1 kHz boosts highs and cuts lows symmetrically
  f.configure(FilterShape.tiltShelf, FilterSlope.s12, 1000.0, 6.0, 1.0, 48000.0, ProcessMode.zeroLatency);
  assert(f.magnitudeDbAt(10000.0, 48000.0) > 2.5);
  assert(f.magnitudeDbAt(100.0, 48000.0) < -2.5);
  assert(fabs(f.magnitudeDbAt(1000.0, 48000.0)) < 0.15);

  // 4. FlatTilt +6 dB at 1 kHz has ~0 dB at pivot, positive above, negative below
  f.configure(FilterShape.flatTilt, FilterSlope.s12, 1000.0, 6.0, 1.0, 48000.0, ProcessMode.zeroLatency);
  assert(fabs(f.magnitudeDbAt(1000.0, 48000.0)) < 0.15);
  assert(f.magnitudeDbAt(8000.0, 48000.0) > 1.5);
  assert(f.magnitudeDbAt(125.0, 48000.0) < -1.5);

  // 5. Dynamic detector reacts to a 1 kHz sine wave above threshold
  DynamicDetector det;
  det.configureSidechain(1000.0, 1.5, 48000.0);
  double dynGain = 0.0;
  foreach (n; 0 .. 4800) {
    const double s = 0.5 * sin(2.0 * PI * 1000.0 * n / 48000.0);
    dynGain = det.processSample(s, s, -12.0, -30.0, false, 10.0, 100.0, 48000.0);
  }
  assert(dynGain < -3.0, "Dynamic EQ should compress loud 1 kHz sine");
}
