/**
 * Shared Real-Time Audio Visualization Engine & Renderers (`kdr.viz`)
 *
 * Unified across `kdr-scope` and `kdr-maximizer` (100% @nogc nothrow):
 * - 2048-pt Hann-windowed dual-channel radix-2 FFT
 * - 256-bin log-spaced Spectrum (L+R, Mid, Side, L, R, Peak Hold)
 * - 64x64 High-Definition 3D Spectrogram Waterfall (STD 32x32 / HD 64x64)
 * - 1024-sample Stereo Vectorscope Ring (Polar / 360° Lissajous XY, STD 256 / HD 1024 phosphor glow)
 * - 8-Band Cross-Spectral Phase Correlation (-1..+1)
 * - Shared Canvas renderers for 3D Waterfall, Spectrum Analyzer (with hover Hz/Note/dB HUD),
 *   and Sound Field (Polar / Lissajous / 8-Band Correlation).
 *
 * Copyright: kdr 2026.
 * License: Boost License 1.0.
 */
module kdr.viz;

import core.atomic : atomicStore, atomicLoad;
import core.stdc.stdio : snprintf;
import std.math : cos, sin, exp, log, log10, pow, sqrt, fabs, PI;

import dplug.math.box : box2i;
import dplug.graphics : ImageRef, RGBA, Font, HorizontalAlignment;
import dplug.canvas : Canvas;

import ui = kdr.ui;
import kdr.ui : clampF, clampI, inRect, drawThickLine;

private enum float PI_F = cast(float) PI;

// Shared retro-green CRT palette
private enum RGBA colCrtGrid    = RGBA( 16,  50,  28, 195);
private enum RGBA colCrtGridMaj = RGBA( 32,  90,  50, 225);
private enum RGBA colLcdText    = RGBA(140, 255, 168, 255);
private enum RGBA colTextMuted  = RGBA(148, 182, 158, 255);
private enum RGBA colTextDim    = RGBA( 86, 120,  96, 255);
private enum RGBA colPhosGreen  = RGBA( 60, 248, 116, 255);
private enum RGBA colPhosCyan   = RGBA( 54, 232, 196, 255);
private enum RGBA colPhosHot    = RGBA(214, 255, 224, 255);
private enum RGBA colAmber      = RGBA(255, 202,  62, 255);
private enum RGBA colClipRed    = RGBA(255,  72,  66, 255);

@nogc nothrow pure @safe {
  private float linToDb(float x) {
    if (x <= 1e-6f) return -120.0f;
    return 20.0f * log10(x);
  }

  private RGBA lerpCol(RGBA a, RGBA b, float t) {
    const float u = clampF(t, 0.0f, 1.0f);
    return RGBA(
      cast(ubyte)(cast(float) a.r + (cast(float) b.r - cast(float) a.r) * u),
      cast(ubyte)(cast(float) a.g + (cast(float) b.g - cast(float) a.g) * u),
      cast(ubyte)(cast(float) a.b + (cast(float) b.b - cast(float) a.b) * u),
      cast(ubyte)(cast(float) a.a + (cast(float) b.a - cast(float) a.a) * u)
    );
  }
}

/// Shared 2048-pt FFT + 64x64 3D Waterfall + 1024-pt Vectorscope + 8-Band Correlation analyzer.
struct VizAnalyzer {
  enum int FFT_N       = 2048;
  enum int FFT_HOP     = 512;
  enum int SPEC_BINS   = 256;
  enum int SPEC3D_T    = 64;
  enum int SPEC3D_B    = 64;
  enum int VEC_LEN     = 1024;
  enum int CORR_BANDS  = 8;

  float sr = 48000.0f;
  int fftSpeed = 1; // 0=FAST, 1=MED, 2=SLOW

  // --- 256-bin log Spectrum (-90..0 dB) ---
  float[SPEC_BINS] specDb     = -90.0f;
  float[SPEC_BINS] specPeakDb = -90.0f;
  float[SPEC_BINS] specMidDb  = -90.0f;
  float[SPEC_BINS] specSideDb = -90.0f;
  float[SPEC_BINS] specLDb    = -90.0f;
  float[SPEC_BINS] specRDb    = -90.0f;

  // --- 64x64 High-Definition 3D Spectrogram Waterfall (-72..0 dB) ---
  float[SPEC3D_B][SPEC3D_T] spec3dHist;
  shared int spec3dHead = 0;

  // --- 1024-sample Stereo Vectorscope Ring ---
  float[VEC_LEN] vecL = 0.0f;
  float[VEC_LEN] vecR = 0.0f;
  shared int vecHead = 0;

  // --- 8-Band Multiband Phase Correlation (-1..+1) ---
  float[CORR_BANDS] bandCorr = 1.0f;

  private {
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
  }

  @nogc nothrow:

  void init(float sampleRate) {
    sr = clampF(sampleRate, 8000.0f, 384000.0f);
    if (!hannInit) {
      foreach (i; 0 .. FFT_N) {
        hannWin[i] = 0.5f - 0.5f * cos(2.0f * PI_F * cast(float) i / cast(float)(FFT_N - 1));
      }
      hannInit = true;
    }
    reset();
  }

  void reset() {
    specDb[]     = -90.0f;
    specPeakDb[] = -90.0f;
    specMidDb[]  = -90.0f;
    specSideDb[] = -90.0f;
    specLDb[]    = -90.0f;
    specRDb[]    = -90.0f;
    bandCorr[]   = 1.0f;

    foreach (t; 0 .. SPEC3D_T)
      foreach (b; 0 .. SPEC3D_B)
        spec3dHist[t][b] = -72.0f;
    atomicStore(spec3dHead, 0);

    vecL[] = 0.0f;
    vecR[] = 0.0f;
    atomicStore(vecHead, 0);

    fftRingL[] = 0.0f;
    fftRingR[] = 0.0f;
    fftWritePos = 0;
    fftHopCounter = 0;
  }

  void resetPeakHold() {
    specPeakDb[] = -90.0f;
  }

  /// Push a single stereo audio sample into vectorscope + FFT rings.
  void pushSample(float l, float r) {
    const int vh = atomicLoad(vecHead);
    vecL[vh] = l;
    vecR[vh] = r;
    atomicStore(vecHead, (vh + 1) & (VEC_LEN - 1));

    fftRingL[fftWritePos] = l;
    fftRingR[fftWritePos] = r;
    fftWritePos = (fftWritePos + 1) & (FFT_N - 1);
    fftHopCounter++;
    if (fftHopCounter >= FFT_HOP) {
      fftHopCounter = 0;
      computeFftFrame();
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

    const float smooth   = (fftSpeed == 0) ? 0.35f : ((fftSpeed == 1) ? 0.65f : 0.84f);
    const float peakFall = (fftSpeed == 0) ? 0.55f : ((fftSpeed == 1) ? 0.22f : 0.10f);
    const float invNorm  = 2.0f / cast(float) FFT_N;
    const float nyq      = sr * 0.5f;
    const float fMin     = 20.0f;
    const float fMax     = (nyq < 20000.0f) ? nyq : 20000.0f;
    const float logRatio = log(fMax / fMin);

    // 1. 256-bin log Spectrum (L+R / Mid / Side / L / R) + Peak Hold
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

    // 2. 8-Band Multiband Phase Correlation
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

    // 3. Push 64-band slice into 64x64 3D Spectrogram Waterfall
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

// =============================================================================
// Shared Canvas Renderers (STD & HD Modes)
// =============================================================================

@nogc nothrow:

/// Shared 3D Spectrogram Waterfall renderer (STD = 32x32, HD = 64x64 ultra-fine mesh).
void drawViz3dSpectrogram(
    ref Canvas c, Font font, ImageRef!RGBA cropped, box2i dirty, float scale,
    const VizAnalyzer* viz,
    float gx, float gy, float gw, float gh,
    int tilt, int theme, bool hiRes)
{
  const float backYOff = (tilt == 0) ? 0.30f : ((tilt == 1) ? 0.18f : 0.42f);
  const float ampScale = (tilt == 0) ? 0.48f : ((tilt == 1) ? 0.40f : 0.58f);
  const float perspMin = (tilt == 0) ? 0.56f : ((tilt == 1) ? 0.65f : 0.50f);

  void proj3d(float u, float z, float hNorm, out float sx, out float sy) {
    const float persp = perspMin + (1.0f - perspMin) * z;
    const float cx = gx + gw * 0.50f;
    const float baseW = gw * 0.90f;
    sx = cx + (u - 0.5f) * baseW * persp;
    const float yBack  = gy + gh * backYOff;
    const float yFront = gy + gh * 0.88f;
    sy = yBack + (yFront - yBack) * z - hNorm * (gh * ampScale) * persp;
  }

  // Perspective floor grid (finer grid in HD)
  const int gDiv = hiRes ? 8 : 4;
  foreach (k; 0 .. gDiv + 1) {
    float x0, y0, x1, y1;
    const float u = cast(float) k / cast(float) gDiv;
    proj3d(u, 0.0f, 0.0f, x0, y0);
    proj3d(u, 1.0f, 0.0f, x1, y1);
    drawThickLine(c, x0, y0, x1, y1, hiRes ? 0.55f : 0.7f, colCrtGrid);
  }
  foreach (k; 0 .. gDiv + 1) {
    float x0, y0, x1, y1;
    const float z = cast(float) k / cast(float) gDiv;
    proj3d(0.0f, z, 0.0f, x0, y0);
    proj3d(1.0f, z, 0.0f, x1, y1);
    drawThickLine(c, x0, y0, x1, y1, hiRes ? 0.55f : 0.7f, colCrtGrid);
  }

  if (viz !is null) {
    enum int FULL_T = VizAnalyzer.SPEC3D_T;
    enum int FULL_B = VizAnalyzer.SPEC3D_B;
    const int step = hiRes ? 1 : 2;
    const int T = FULL_T / step;
    const int B = FULL_B / step;
    const int head = atomicLoad(viz.spec3dHead);

    float[FULL_B][FULL_T] hGrid;
    foreach (t; 0 .. T) {
      const int sliceIdx = (head + t * step) % FULL_T;
      foreach (b; 0 .. B) {
        const float db = viz.spec3dHist[sliceIdx][b * step];
        hGrid[t][b] = clampF((db + 72.0f) / 72.0f, 0.0f, 1.0f);
      }
    }

    foreach (t; 0 .. T - 1) {
      const float z0 = cast(float) t / cast(float)(T - 1);
      const float z1 = cast(float)(t + 1) / cast(float)(T - 1);
      const float depthFade = 0.36f + 0.64f * z1;

      foreach (b; 0 .. B - 1) {
        const float u0 = cast(float) b / cast(float)(B - 1);
        const float u1 = cast(float)(b + 1) / cast(float)(B - 1);
        const float h00 = hGrid[t][b];
        const float h10 = hGrid[t][b + 1];
        const float h11 = hGrid[t + 1][b + 1];
        const float h01 = hGrid[t + 1][b];

        float x00, y00, x10, y10, x11, y11, x01, y01;
        proj3d(u0, z0, h00, x00, y00);
        proj3d(u1, z0, h10, x10, y10);
        proj3d(u1, z1, h11, x11, y11);
        proj3d(u0, z1, h01, x01, y01);

        const float hAvg  = 0.25f * (h00 + h10 + h11 + h01);
        const float dzSlope = ((h00 + h10) - (h01 + h11)) * 2.6f;
        const float dxSlope = ((h00 + h01) - (h10 + h11)) * 1.4f;
        const float slope = clampF(0.5f + dzSlope + (hiRes ? dxSlope * 0.45f : 0.0f), 0.0f, 1.0f);
        const float lit   = clampF((0.18f + hAvg * 0.74f + slope * 0.34f) * depthFade, 0.0f, 1.0f);

        RGBA qCol;
        RGBA ridgeCol;
        if (theme == 1) {
          qCol = (hAvg > 0.68f)
            ? lerpCol(RGBA(238, 178, 42, 245), RGBA(255, 114, 68, 255), (hAvg - 0.68f) / 0.32f)
            : lerpCol(RGBA(18, 38, 22, 238), RGBA(214, 178, 52, 245), lit);
          ridgeCol = (t == T - 2) ? RGBA(255, 230, 162, 255) : RGBA(255, 198, 86, cast(ubyte)(36 + 78 * z1));
        } else if (theme == 2) {
          qCol = (hAvg > 0.72f)
            ? lerpCol(RGBA(58, 224, 208, 245), RGBA(218, 255, 252, 255), (hAvg - 0.72f) / 0.28f)
            : lerpCol(RGBA(10, 34, 42, 238), RGBA(52, 212, 192, 245), lit);
          ridgeCol = (t == T - 2) ? RGBA(216, 255, 252, 255) : RGBA(110, 248, 236, cast(ubyte)(36 + 78 * z1));
        } else {
          qCol = (hAvg > 0.74f)
            ? lerpCol(RGBA(136, 232, 92, 245), RGBA(238, 255, 200, 255), (hAvg - 0.74f) / 0.26f)
            : lerpCol(RGBA(14, 46, 20, 238), RGBA(126, 228, 96, 245), lit);
          ridgeCol = (t == T - 2) ? colPhosHot : RGBA(168, 255, 186, cast(ubyte)(36 + 78 * z1));
        }

        c.beginPath();
        c.moveTo(x00, y00); c.lineTo(x10, y10);
        c.lineTo(x11, y11); c.lineTo(x01, y01);
        c.closePath();
        c.fillStyle = qCol;
        c.fill();

        const bool drawRidge = hiRes ? ((t % 3) == 0 || t == T - 2) : ((t & 1) == 0 || t == T - 2);
        if (drawRidge) {
          drawThickLine(c, x01, y01, x11, y11,
                        (t == T - 2) ? 1.35f : (hiRes ? 0.55f : 0.70f), ridgeCol);
        }
      }
    }

    // Solid dark front slab skirt
    foreach (b; 0 .. B - 1) {
      const float u0 = cast(float) b / cast(float)(B - 1);
      const float u1 = cast(float)(b + 1) / cast(float)(B - 1);
      float tx0, ty0, tx1, ty1, bx0, by0, bx1, by1;
      proj3d(u0, 1.0f, hGrid[T - 1][b],     tx0, ty0);
      proj3d(u1, 1.0f, hGrid[T - 1][b + 1], tx1, ty1);
      proj3d(u0, 1.0f, 0.0f,                bx0, by0);
      proj3d(u1, 1.0f, 0.0f,                bx1, by1);
      c.beginPath();
      c.moveTo(tx0, ty0); c.lineTo(tx1, ty1);
      c.lineTo(bx1, by1); c.lineTo(bx0, by0);
      c.closePath();
      c.fillStyle = (theme == 2) ? RGBA(8, 30, 38, 238) : RGBA(12, 42, 22, 238);
      c.fill();
    }
    float fx0, fy0, fx1, fy1;
    proj3d(0.0f, 1.0f, 0.0f, fx0, fy0);
    proj3d(1.0f, 1.0f, 0.0f, fx1, fy1);
    drawThickLine(c, fx0, fy0, fx1, fy1, 1.4f, (theme == 1) ? colAmber : ((theme == 2) ? colPhosCyan : colPhosGreen));
  }

  static immutable string[4] fLbls = ["50Hz", "250Hz", "2kHz", "16kHz"];
  foreach (i; 0 .. 4) {
    float lx, ly;
    proj3d(cast(float) i / 3.0f, 1.0f, 0.0f, lx, ly);
    ui.drawTxt(font, cropped, dirty, scale, fLbls[i], lx, ly + 10.0f, 7.8f, colTextMuted, HorizontalAlignment.center);
  }
}

/// Shared Log Spectrum Analyzer renderer (STD = 128 pts, HD = 256 pts + glow aura + hover Hz/Note/dB HUD).
void drawVizSpectrum(
    ref Canvas c, Font font, ImageRef!RGBA cropped, box2i dirty, float scale,
    const VizAnalyzer* viz,
    float gx, float gy, float gw, float gh,
    int sMode, int sSlope, bool showPeak, bool hiRes,
    float hoverX, float hoverY)
{
  // dB horizontal grid (0, -18, -36, -54, -72, -90)
  static immutable string[6] dbLbls = ["0", "-18", "-36", "-54", "-72", "-90"];
  foreach (i; 0 .. 6) {
    const float ty = gy + (cast(float) i / 5.0f) * gh;
    ui.drawHLine(c, gx, gx + gw, ty, (i == 0 || i == 5) ? colCrtGridMaj : colCrtGrid, scale);
    ui.drawTxt(font, cropped, dirty, scale, dbLbls[i], gx + gw + 16.0f, ty + 0.5f, 7.6f,
               colTextDim, HorizontalAlignment.center);
  }

  // Log frequency vertical grid (30Hz..16kHz)
  static immutable float[9] fTicks = [30.0f, 60.0f, 125.0f, 250.0f, 500.0f, 1000.0f, 2000.0f, 4000.0f, 8000.0f];
  static immutable string[9] fLbls = ["30", "60", "125", "250", "500", "1k", "2k", "4k", "8k"];
  const float logSpan = log(20000.0f / 20.0f);
  foreach (i; 0 .. 9) {
    const float u = log(fTicks[i] / 20.0f) / logSpan;
    const float tx = gx + u * gw;
    ui.drawVLine(c, tx, gy, gy + gh, (i == 5) ? colCrtGridMaj : colCrtGrid, scale);
    ui.drawTxt(font, cropped, dirty, scale, fLbls[i], tx, gy + gh + 10.0f, 7.6f,
               colTextMuted, HorizontalAlignment.center);
  }
  ui.drawTxt(font, cropped, dirty, scale, "16k", gx + (log(16000.0f / 20.0f) / logSpan) * gw,
             gy + gh + 10.0f, 7.6f, colTextMuted, HorizontalAlignment.center);

  if (viz is null) return;

  enum int FULL_N = VizAnalyzer.SPEC_BINS;
  const int step = hiRes ? 1 : 2;
  const float slopeDbPerOct = (sSlope == 0) ? 0.0f : ((sSlope == 1) ? 3.0f : 4.5f);

  float tiltOffset(int idx) {
    if (slopeDbPerOct == 0.0f) return 0.0f;
    const float u = cast(float) idx / cast(float)(FULL_N - 1);
    const float freq = 20.0f * exp(u * logSpan);
    const float octFrom1k = log(freq / 1000.0f) / 0.6931472f;
    return octFrom1k * slopeDbPerOct;
  }

  float binToY(float db, int idx) {
    const float adj = clampF(db + tiltOffset(idx), -90.0f, 0.0f);
    return gy + (1.0f - (adj + 90.0f) / 90.0f) * gh;
  }

  void drawCurveWithGlow(ref const(float)[FULL_N] arr, RGBA col, float wCore) {
    float x0 = gx, y0 = gy + gh;
    bool first = true;
    for (int i = 0; i < FULL_N; i += step) {
      const float x = gx + (cast(float) i / cast(float)(FULL_N - 1)) * gw;
      const float y = binToY(arr[i], i);
      if (!first) {
        if (hiRes) {
          drawThickLine(c, x0, y0, x, y, wCore + 2.2f, RGBA(col.r, col.g, col.b, 48));
        }
        drawThickLine(c, x0, y0, x, y, wCore, col);
      }
      x0 = x; y0 = y; first = false;
    }
  }

  void fillArea(ref const(float)[FULL_N] arr, RGBA fillCol) {
    c.beginPath();
    c.moveTo(gx, gy + gh);
    for (int i = 0; i < FULL_N; i += step) {
      c.lineTo(gx + (cast(float) i / cast(float)(FULL_N - 1)) * gw, binToY(arr[i], i));
    }
    c.lineTo(gx + gw, gy + gh);
    c.closePath();
    c.fillStyle = fillCol;
    c.fill();
  }

  if (sMode == 0) {
    fillArea(viz.specDb, RGBA(42, 210, 98, hiRes ? 64 : 52));
    if (showPeak) {
      drawCurveWithGlow(viz.specPeakDb, RGBA(255, 202, 62, 175), 1.05f);
    }
    drawCurveWithGlow(viz.specDb, colPhosGreen, hiRes ? 1.55f : 1.75f);
  } else if (sMode == 1) {
    fillArea(viz.specMidDb,  RGBA(42, 210, 98, 44));
    fillArea(viz.specSideDb, RGBA(44, 216, 188, 38));
    drawCurveWithGlow(viz.specMidDb,  colPhosGreen, hiRes ? 1.50f : 1.65f);
    drawCurveWithGlow(viz.specSideDb, colPhosCyan,  hiRes ? 1.35f : 1.45f);
    ui.drawTxt(font, cropped, dirty, scale, "M", gx + 10.0f, gy + 10.0f, 8.0f, colPhosGreen, HorizontalAlignment.left);
    ui.drawTxt(font, cropped, dirty, scale, "S", gx + 24.0f, gy + 10.0f, 8.0f, colPhosCyan,  HorizontalAlignment.left);
  } else {
    drawCurveWithGlow(viz.specLDb, colPhosGreen, hiRes ? 1.45f : 1.60f);
    drawCurveWithGlow(viz.specRDb, colAmber,     hiRes ? 1.35f : 1.45f);
    ui.drawTxt(font, cropped, dirty, scale, "L", gx + 10.0f, gy + 10.0f, 8.0f, colPhosGreen, HorizontalAlignment.left);
    ui.drawTxt(font, cropped, dirty, scale, "R", gx + 22.0f, gy + 10.0f, 8.0f, colAmber,     HorizontalAlignment.left);
  }

  // Hover crosshair + live Hz / Musical Note / dB HUD
  if (inRect(hoverX, hoverY, gx, gy, gw, gh)) {
    ui.drawVLine(c, hoverX, gy, gy + gh, RGBA(180, 255, 200, 125), scale);
    ui.drawHLine(c, gx, gx + gw, hoverY, RGBA(180, 255, 200, 105), scale);

    const float u  = clampF((hoverX - gx) / gw, 0.0f, 1.0f);
    const float hz = 20.0f * exp(u * logSpan);
    const float db = -90.0f + (1.0f - clampF((hoverY - gy) / gh, 0.0f, 1.0f)) * 90.0f;

    static immutable string[12] noteNames = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"];
    const int midi = cast(int)(69.0f + 12.0f * (log(hz / 440.0f) / 0.6931472f) + 0.5f);
    const int noteIdx = ((midi % 12) + 12) % 12;
    const int octave  = (midi / 12) - 1;

    char[64] hbuf;
    int hn;
    if (hz >= 1000.0f) {
      hn = snprintf(hbuf.ptr, hbuf.length, "%.2fkHz (%s%d)  %.1fdB", hz * 0.001f, noteNames[noteIdx].ptr, octave, db);
    } else {
      hn = snprintf(hbuf.ptr, hbuf.length, "%.0fHz (%s%d)  %.1fdB", hz, noteNames[noteIdx].ptr, octave, db);
    }

    const float tagW = 148.0f, tagH = 16.0f;
    const float tagX = (hoverX + tagW + 10.0f < gx + gw) ? (hoverX + 6.0f) : (hoverX - tagW - 6.0f);
    const float tagY = (hoverY - tagH - 6.0f > gy) ? (hoverY - tagH - 4.0f) : (hoverY + 6.0f);
    ui.pathRoundedRect(c, tagX, tagY, tagW, tagH, 3.0f);
    c.fillStyle = RGBA(6, 22, 12, 238);
    c.fill();
    ui.drawHLine(c, tagX + 2.0f, tagX + tagW - 2.0f, tagY, RGBA(96, 210, 134, 185), scale);
    ui.drawTxt(font, cropped, dirty, scale, cast(string) hbuf[0 .. hn],
               tagX + tagW * 0.5f, tagY + tagH * 0.5f + 0.5f, 7.6f, colPhosHot, HorizontalAlignment.center);
  }
}

/// Shared Sound Field renderer (POLAR / 360° LISSAJOUS / 8-Band CORR, STD 256 / HD 1024 phosphor cloud).
void drawVizSoundField(
    ref Canvas c, Font font, ImageRef!RGBA cropped, box2i dirty, float scale,
    const VizAnalyzer* viz,
    float gx, float gy, float gw, float gh,
    int fMode, bool hiRes)
{
  const float cx = gx + gw * 0.5f;

  if (fMode == 0) {
    // --- Mode 0: Semicircular Polar Vectorscope ---
    const float rad = clampF((gw * 0.44f < gh * 0.86f) ? (gw * 0.44f) : (gh * 0.86f), 40.0f, 160.0f);
    const float cy  = gy + gh - 8.0f;

    static immutable float[3] rings = [0.35f, 0.68f, 1.0f];
    foreach (ri, rf; rings) {
      const float rr = rad * rf;
      const RGBA arcCol = (ri == 2) ? colCrtGridMaj : colCrtGrid;
      enum int SEGS = 64;
      float px0 = cx - rr, py0 = cy;
      foreach (s; 1 .. SEGS + 1) {
        const float ang = PI_F - cast(float) s * (PI_F / cast(float) SEGS);
        const float px1 = cx + cos(ang) * rr;
        const float py1 = cy - sin(ang) * rr;
        drawThickLine(c, px0, py0, px1, py1, (ri == 2) ? 1.15f : 0.70f, arcCol);
        px0 = px1; py0 = py1;
      }
    }

    ui.drawHLine(c, cx - rad, cx + rad, cy, colCrtGridMaj, scale);
    ui.drawVLine(c, cx, cy - rad, cy, colCrtGridMaj, scale);
    const float d45 = rad * 0.7071f;
    drawThickLine(c, cx, cy, cx - d45, cy - d45, 0.9f, RGBA(44, 128, 72, 210));
    drawThickLine(c, cx, cy, cx + d45, cy - d45, 0.9f, RGBA(44, 128, 72, 210));

    ui.drawTxt(font, cropped, dirty, scale, "L",  cx - d45 - 10.0f, cy - d45 - 4.0f, 8.4f, colLcdText,   HorizontalAlignment.center);
    ui.drawTxt(font, cropped, dirty, scale, "R",  cx + d45 + 10.0f, cy - d45 - 4.0f, 8.4f, colLcdText,   HorizontalAlignment.center);
    ui.drawTxt(font, cropped, dirty, scale, "C",  cx,               cy - rad - 8.0f, 8.0f, colTextMuted, HorizontalAlignment.center);
    ui.drawTxt(font, cropped, dirty, scale, "+S", cx + rad + 10.0f, cy - 3.0f,       7.4f, colTextDim,   HorizontalAlignment.center);
    ui.drawTxt(font, cropped, dirty, scale, "-S", cx - rad - 10.0f, cy - 3.0f,       7.4f, colTextDim,   HorizontalAlignment.center);

    if (viz !is null) {
      enum int FULL_N = VizAnalyzer.VEC_LEN;
      const int count = hiRes ? FULL_N : 256;
      const int start = (atomicLoad(viz.vecHead) + FULL_N - count) & (FULL_N - 1);
      float prevX = cx, prevY = cy;
      bool hasPrev = false;

      foreach (k; 0 .. count) {
        const int idx = (start + k) & (FULL_N - 1);
        const float l = viz.vecL[idx];
        const float r = viz.vecR[idx];
        const float mid  = (l + r) * 0.7071f;
        const float side = (r - l) * 0.7071f;
        const float mag  = sqrt(mid * mid + side * side);
        const float comp = (mag > 1e-4f) ? (pow(clampF(mag, 0.0f, 1.2f), 0.58f) / mag) : 0.0f;

        const float px = cx + clampF(side * comp, -1.0f, 1.0f) * rad * 0.92f;
        const float py = cy - clampF(fabs(mid) * comp, 0.0f, 1.0f) * rad * 0.92f;
        const float age = cast(float) k / cast(float) count;

        if (hasPrev && fabs(px - prevX) < 55.0f && fabs(py - prevY) < 55.0f) {
          drawThickLine(c, prevX, prevY, px, py, hiRes ? 0.65f : 0.90f,
                        RGBA(60, 248, 116, cast(ubyte)(12 + age * (hiRes ? 88 : 115))));
        }
        if (hiRes) {
          // Multi-layer phosphor glow + crisp hot core
          ui.fillCircle(c, px, py, 2.0f + age * 0.9f, RGBA(46, 232, 108, cast(ubyte)(14 + age * 46)), scale);
          ui.fillCircle(c, px, py, 0.85f + age * 0.45f, RGBA(208, 255, 224, cast(ubyte)(34 + age * 205)), scale);
        } else {
          ui.fillCircle(c, px, py, 1.15f + age * 0.65f,
                        RGBA(168, 255, 196, cast(ubyte)(38 + age * 195)), scale);
        }
        prevX = px; prevY = py; hasPrev = true;
      }
    }
  } else if (fMode == 1) {
    // --- Mode 1: Full 360° Lissajous XY Diamond Scope ---
    const float rad = clampF((gw * 0.42f < gh * 0.46f) ? (gw * 0.42f) : (gh * 0.46f), 36.0f, 100.0f);
    const float cy  = gy + gh * 0.50f;
    ui.strokeCircle(c, cx, cy, rad, colCrtGridMaj, 1.0f, scale);
    ui.strokeCircle(c, cx, cy, rad * 0.55f, colCrtGrid, 0.75f, scale);
    ui.drawHLine(c, cx - rad, cx + rad, cy, colCrtGrid, scale);
    ui.drawVLine(c, cx, cy - rad, cy + rad, colCrtGrid, scale);
    const float d45 = rad * 0.7071f;
    drawThickLine(c, cx - d45, cy - d45, cx + d45, cy + d45, 0.9f, RGBA(44, 128, 72, 185));
    drawThickLine(c, cx - d45, cy + d45, cx + d45, cy - d45, 0.9f, RGBA(44, 128, 72, 185));

    ui.drawTxt(font, cropped, dirty, scale, "L",  cx - d45 - 9.0f, cy - d45 - 4.0f, 8.2f, colLcdText, HorizontalAlignment.center);
    ui.drawTxt(font, cropped, dirty, scale, "R",  cx + d45 + 9.0f, cy - d45 - 4.0f, 8.2f, colLcdText, HorizontalAlignment.center);
    ui.drawTxt(font, cropped, dirty, scale, "+M", cx,              cy - rad - 8.0f, 7.6f, colTextMuted, HorizontalAlignment.center);

    if (viz !is null) {
      enum int FULL_N = VizAnalyzer.VEC_LEN;
      const int count = hiRes ? FULL_N : 256;
      const int start = (atomicLoad(viz.vecHead) + FULL_N - count) & (FULL_N - 1);
      float prevX = cx, prevY = cy;
      bool hasPrev = false;

      foreach (k; 0 .. count) {
        const int idx = (start + k) & (FULL_N - 1);
        const float l = viz.vecL[idx];
        const float r = viz.vecR[idx];
        const float mid  = (l + r) * 0.7071f;
        const float side = (r - l) * 0.7071f;
        const float px = cx + clampF(side, -1.0f, 1.0f) * rad * 0.92f;
        const float py = cy - clampF(mid,  -1.0f, 1.0f) * rad * 0.92f;
        const float age = cast(float) k / cast(float) count;

        if (hasPrev && fabs(px - prevX) < 55.0f && fabs(py - prevY) < 55.0f) {
          drawThickLine(c, prevX, prevY, px, py, hiRes ? 0.70f : 0.95f,
                        RGBA(54, 232, 196, cast(ubyte)(14 + age * (hiRes ? 96 : 130))));
        }
        if (hiRes) {
          ui.fillCircle(c, px, py, 1.8f + age * 0.8f, RGBA(44, 218, 188, cast(ubyte)(14 + age * 46)), scale);
          ui.fillCircle(c, px, py, 0.80f + age * 0.4f, RGBA(214, 255, 244, cast(ubyte)(36 + age * 205)), scale);
        } else {
          ui.fillCircle(c, px, py, 1.1f + age * 0.5f,
                        RGBA(176, 255, 224, cast(ubyte)(42 + age * 195)), scale);
        }
        prevX = px; prevY = py; hasPrev = true;
      }
    }
  } else {
    // --- Mode 2: 8-Band Multiband Phase Correlation Meter ---
    const float bx0 = gx + 18.0f;
    const float by0 = gy + 6.0f;
    const float bw0 = gw - 26.0f;
    const float bh0 = gh - 20.0f;
    const float zeroY = by0 + bh0 * 0.5f;

    ui.drawHLine(c, bx0, bx0 + bw0, by0,       colCrtGrid,    scale);
    ui.drawHLine(c, bx0, bx0 + bw0, zeroY,     colCrtGridMaj, scale);
    ui.drawHLine(c, bx0, bx0 + bw0, by0 + bh0, colCrtGrid,    scale);
    ui.drawTxt(font, cropped, dirty, scale, "+1", bx0 - 11.0f, by0 + 2.0f,       7.4f, colPhosGreen, HorizontalAlignment.center);
    ui.drawTxt(font, cropped, dirty, scale, "0",  bx0 - 11.0f, zeroY + 0.5f,     7.4f, colTextMuted, HorizontalAlignment.center);
    ui.drawTxt(font, cropped, dirty, scale, "-1", bx0 - 11.0f, by0 + bh0 - 2.0f, 7.4f, colClipRed,   HorizontalAlignment.center);

    static immutable string[8] bandLbls = ["60", "125", "250", "500", "1k", "2k", "4k", "8k+"];
    const float colW = bw0 / 8.0f;
    foreach (b; 0 .. 8) {
      const float bx = bx0 + cast(float) b * colW + 4.0f;
      const float bw = colW - 8.0f;
      const float cv = (viz !is null) ? clampF(viz.bandCorr[b], -1.0f, 1.0f) : 1.0f;
      const float bh = fabs(cv) * (bh0 * 0.5f - 2.0f);
      const RGBA bCol = (cv < 0.0f) ? colClipRed : ((cv < 0.35f) ? colAmber : colPhosGreen);

      ui.pathRoundedRect(c, bx, by0 + 1.0f, bw, bh0 - 2.0f, 2.0f);
      c.fillStyle = RGBA(4, 12, 7, 220);
      c.fill();
      if (cv >= 0.0f) {
        c.fillStyle = bCol;
        c.fillRect(bx + 2.0f, zeroY - bh, bw - 4.0f, bh);
      } else {
        c.fillStyle = bCol;
        c.fillRect(bx + 2.0f, zeroY, bw - 4.0f, bh);
      }
      ui.drawTxt(font, cropped, dirty, scale, bandLbls[b], bx + bw * 0.5f, by0 + bh0 + 9.0f,
                 7.4f, colTextMuted, HorizontalAlignment.center);
    }
  }
}

unittest {
  VizAnalyzer v;
  v.init(48000.0f);
  foreach (i; 0 .. 4096) {
    const float t = cast(float) i / 48000.0f;
    const float s = 0.5f * sin(2.0f * PI_F * 1000.0f * t);
    v.pushSample(s, s);
  }
  assert(v.bandCorr[4] > 0.95f); // 1kHz band in-phase
  assert(atomicLoad(v.spec3dHead) > 0);
}
