/**
 * BassyGUI: KDR Obsidian + Satin-Matte + Frosted-Glass UI for kdr-bassy.
 *
 * Features:
 * - Compact 760x460 default window (logical 960x580, resizable 0.85x..1.75x)
 * - Live low-end Pre/Post FFT analyzer (20 Hz .. 1.6 kHz) with boxless musical note ruler
 * - Direct draggable nodes for Resonant Sub-Bass (Freq x Reso) & Upper Harmonics (Freq x Intensity)
 * - Dual Satin-Matte Lower Decks: SUB RESONATOR (rose-red) + UPPER HARMONICS (amber-gold)
 * - Instant FULL / HARM / SUB audition solo, persisted Factory Presets, Stereo Peak Meter
 *
 * Copyright: kdr 2026.
 * License: Boost License 1.0.
 */
module kdr.bassy.gui;

import core.stdc.stdio : snprintf;
import std.math : cos, sin, pow, log, log10, exp, sqrt, fabs, PI;

import dplug.core.nogc : mallocNew, destroyFree;
import dplug.client.params : Parameter, BoolParameter, FloatParameter, IntegerParameter, IParameterListener;
import dplug.math.box : box2i, rectangle;
import dplug.graphics : ImageRef, RGBA, Font, HorizontalAlignment, VerticalAlignment, fillText, toRef, cropImageRef;
import dplug.canvas : Canvas;
import dplug.gui : GUIGraphics, UIElement, UIContext, flagPBR, flagRaw, flagAnimated, Click, MouseState,
  makeSizeConstraintsDiscrete;
import dplug.flatwidgets.windowresizer : UIWindowResizer;
version (unittest) import dplug.window.window : MouseButton, WindowPixelFormat;

import kdr.bassy.params;
import kdr.bassy.presets : BassyConfig, bassyPresetNames;
import kdr.bassy.dsp : BassyEngine;
import kdr.bassy.client : BassyClient;

private enum float PI_F = cast(float) PI;

// Logical canvas coordinates (default opens compactly at 760x460)
private enum int BASE_WIDTH     = 960;
private enum int BASE_HEIGHT    = 580;
private enum int DEFAULT_WIDTH  = 760;
private enum int DEFAULT_HEIGHT = 460;

// Graph & meter geometry
private enum float GRAPH_X = 16.0f;
private enum float GRAPH_Y = 54.0f;
private enum float GRAPH_W = 894.0f;
private enum float GRAPH_H = 264.0f;
private enum float GRAPH_MIN_HZ = 20.0f;
private enum float GRAPH_MAX_HZ = 1600.0f;

private enum float METER_X = 922.0f;
private enum float METER_Y = 54.0f;
private enum float METER_W = 24.0f;
private enum float METER_H = 514.0f;

private enum float DECK_Y  = 330.0f;
private enum float DECK_H  = 238.0f;

// Palette (`docs/design_v1.md`)
private enum RGBA colBgRoot     = RGBA(10, 11, 18, 255);
private enum RGBA colTextBright = RGBA(242, 240, 255, 255);
private enum RGBA colTextMuted  = RGBA(154, 152, 184, 255);
private enum RGBA colTextDim    = RGBA(98, 98, 128, 255);
private enum RGBA colLedOff     = RGBA(108, 108, 138, 145);

private enum RGBA colPurple     = RGBA(182, 136, 255, 255); // Post spectrum & primary accent
private enum RGBA colSubRed     = RGBA(255,  88, 126, 255); // Resonant Sub-Bass accent
private enum RGBA colHarmGold   = RGBA(255, 184,  92, 255); // Upper Harmonics accent (RBass/MaxxBass)
private enum RGBA colPreSlate   = RGBA(124, 148, 198, 155); // Pre (dry) spectrum

private class BassyCanvasOverlay : UIElement {
public:
  @nogc nothrow:

  this(UIContext context, BassyGUI host) {
    super(context, flagRaw | flagAnimated);
    _host = host;
  }

  override Click onMouseClick(int x, int y, int button, bool isDoubleClick, MouseState mstate) {
    return _host.handleMouseClick(_host.toLogicalX(x), _host.toLogicalY(y), button, isDoubleClick, mstate);
  }
  override void onMouseMove(int x, int y, int dx, int dy, MouseState mstate) {
    _host.handleMouseMove(_host.toLogicalX(x), _host.toLogicalY(y));
  }
  override void onMouseDrag(int x, int y, int dx, int dy, MouseState mstate) {
    _host.handleMouseDrag(_host.toLogicalX(x), _host.toLogicalY(y), mstate);
  }
  override void onStopDrag() { _host.handleStopDrag(); }
  override void onMouseExit() { _host.handleMouseExit(); }

  override void onAnimate(double dt, double time) {
    _host.handleAnimate(dt, time);
    setDirtyWhole();
  }

  override void onDrawRaw(ImageRef!RGBA rawMap, box2i[] dirtyRects) {
    _host.drawRawOverlay(rawMap, dirtyRects, _canvas);
  }

private:
  BassyGUI _host;
  Canvas _canvas;
}

class BassyGUI : GUIGraphics, IParameterListener {
public:
nothrow @nogc:

  this(BassyClient client, Parameter[] params) {
    static immutable float[5] scales = [0.85f, 1.0f, 1.25f, 1.5f, 1.75f];
    super(makeSizeConstraintsDiscrete(DEFAULT_WIDTH, DEFAULT_HEIGHT, scales[]), flagPBR);

    _client = client;
    _params = params;
    version (unittest) _hasClient = false;
    else _hasClient = (client !is null);

    _font = mallocNew!Font(cast(ubyte[]) import("Inter-Medium.ttf"));
    _logoFont = mallocNew!Font(cast(ubyte[]) import("FORCED SQUARE.ttf"));

    foreach (p; _params) {
      if (p !is null) p.addListener(this);
    }
    if (_client !is null) _client.syncConfigFromParams();

    _overlay = mallocNew!BassyCanvasOverlay(context(), this);
    addChild(_overlay);

    _resizer = mallocNew!UIWindowResizer(context());
    addChild(_resizer);
  }

  ~this() {
    foreach (p; _params) {
      if (p !is null) p.removeListener(this);
    }
    if (_font !is null) destroyFree(_font);
    if (_logoFont !is null) destroyFree(_logoFont);
  }

  override void reflow() {
    const int W = position.width;
    const int H = position.height;
    if (_overlay !is null) _overlay.position = rectangle(0, 0, W, H);
    if (_resizer !is null) {
      const int rs = cast(int)(16.0f * currentScale());
      _resizer.position = rectangle(W - rs, H - rs, rs, rs);
    }
  }

  override void onParameterChanged(Parameter sender) {
    if (_overlay !is null) _overlay.setDirtyWhole();
  }
  override void onBeginParameterEdit(Parameter sender) {}
  override void onEndParameterEdit(Parameter sender) {}
  override void onBeginParameterHover(Parameter sender) {}
  override void onEndParameterHover(Parameter sender) {}

  float currentScale() {
    const int w = position.width;
    return (w > 0) ? (cast(float) w / cast(float) BASE_WIDTH) : 1.0f;
  }
  float toLogicalX(int px) { return cast(float) px / currentScale(); }
  float toLogicalY(int py) { return cast(float) py / currentScale(); }

  version (unittest) {
    public nothrow @nogc:

    void testResize(int width, int height) { _windowListener.onResized(width, height); }
    void testDraw(WindowPixelFormat pf = WindowPixelFormat.RGBA8) {
      setDirtyWhole();
      if (_overlay !is null) _overlay.setDirtyWhole();
      _windowListener.recomputeDirtyAreas();
      _windowListener.onDraw(pf);
    }
    bool testClick(int x, int y, MouseButton mb = MouseButton.left, bool dbl = false) {
      MouseState mstate;
      return _windowListener.onMouseClick(x, y, mb, dbl, mstate);
    }
    void testAnimate(double dt, double time) { _windowListener.onAnimate(dt, time); }
    ImageRef!RGBA testFramebuffer() { return _renderedBuffer.toRef(); }
  }

package:

  void handleAnimate(double dt, double time) {
    _animTime = time;
    if (_client !is null) {
      const float oL = _client.engine.meterOutL;
      const float oR = _client.engine.meterOutR;
      const float mH = _client.engine.meterHarm;
      const float mS = _client.engine.meterSub;
      _dispOutL = (oL > _dispOutL) ? oL : (_dispOutL * 0.86f + oL * 0.14f);
      _dispOutR = (oR > _dispOutR) ? oR : (_dispOutR * 0.86f + oR * 0.14f);
      _dispHarm = (mH > _dispHarm) ? mH : (_dispHarm * 0.86f + mH * 0.14f);
      _dispSub  = (mS > _dispSub)  ? mS : (_dispSub  * 0.86f + mS * 0.14f);
      if (oL >= _holdOutL) _holdOutL = oL; else _holdOutL *= 0.992f;
      if (oR >= _holdOutR) _holdOutR = oR; else _holdOutR *= 0.992f;
      computeSpectra();
    }
  }

  /// @nogc 512-point radix-2 FFT on pre & post low-end buffers for live analyzer.
  private void computeSpectra() {
    enum int N = 512;
    computeOneFft(_client.engine.preRing[], _client.engine.scopeWriteIdx, _preSpec[]);
    computeOneFft(_client.engine.postRing[], _client.engine.scopeWriteIdx, _postSpec[]);
  }

  private void computeOneFft(const(float)[] ring, int writeIdx, float[] outBins) {
    enum int N = 512;
    float[N] re;
    float[N] im;
    bool hasSig = false;
    const int st = (writeIdx - N) & (BassyEngine.SCOPE_LEN - 1);
    foreach (i; 0 .. N) {
      const float s = ring[(st + i) & (BassyEngine.SCOPE_LEN - 1)];
      if (fabs(s) > 1e-5f) hasSig = true;
      const float win = 0.5f * (1.0f - cos(2.0f * PI_F * cast(float) i / cast(float)(N - 1)));
      re[i] = s * win;
      im[i] = 0.0f;
    }

    if (!hasSig) {
      foreach (i; 0 .. outBins.length) outBins[i] *= 0.82f;
      return;
    }

    // Bit-reversal
    int j = 0;
    foreach (i; 1 .. N) {
      int bit = N >> 1;
      while ((j & bit) != 0) { j ^= bit; bit >>= 1; }
      j ^= bit;
      if (i < j) {
        const float tr = re[i]; re[i] = re[j]; re[j] = tr;
        const float ti = im[i]; im[i] = im[j]; im[j] = ti;
      }
    }
    for (int len = 2; len <= N; len <<= 1) {
      const float ang = -2.0f * PI_F / cast(float) len;
      const float wLenR = cos(ang), wLenI = sin(ang);
      for (int i = 0; i < N; i += len) {
        float wR = 1.0f, wI = 0.0f;
        const int half = len >> 1;
        foreach (k; 0 .. half) {
          const float uR = re[i + k], uI = im[i + k];
          const float vR = re[i + k + half] * wR - im[i + k + half] * wI;
          const float vI = re[i + k + half] * wI + im[i + k + half] * wR;
          re[i + k] = uR + vR; im[i + k] = uI + vI;
          re[i + k + half] = uR - vR; im[i + k + half] = uI - vI;
          const float nwR = wR * wLenR - wI * wLenI;
          wI = wR * wLenI + wI * wLenR;
          wR = nwR;
        }
      }
    }

    const float sr = (_client !is null && _client.engine.sampleRate > 8000.0)
      ? cast(float) _client.engine.sampleRate : 48000.0f;
    const float binHz = sr / cast(float) N;

    foreach (b; 0 .. outBins.length) {
      const float frac = cast(float) b / cast(float)(outBins.length - 1);
      const float hz = GRAPH_MIN_HZ * pow(GRAPH_MAX_HZ / GRAPH_MIN_HZ, frac);
      float bf = hz / binHz;
      if (bf < 0.5f) bf = 0.5f;
      if (bf > cast(float)(N / 2 - 2)) bf = cast(float)(N / 2 - 2);
      const int b0 = cast(int) bf;
      const float t = bf - cast(float) b0;
      const float m0 = sqrt(re[b0] * re[b0] + im[b0] * im[b0]) / (cast(float) N * 0.25f);
      const float m1 = sqrt(re[b0 + 1] * re[b0 + 1] + im[b0 + 1] * im[b0 + 1]) / (cast(float) N * 0.25f);
      const float mag = m0 * (1.0f - t) + m1 * t;
      float db = (mag > 1e-5f) ? (20.0f * log10(mag)) : -72.0f;
      float norm = (db + 64.0f) / 64.0f;
      if (norm < 0.0f) norm = 0.0f;
      if (norm > 1.0f) norm = 1.0f;
      outBins[b] = (norm > outBins[b]) ? (outBins[b] * 0.35f + norm * 0.65f) : (outBins[b] * 0.82f + norm * 0.18f);
    }
  }

  void drawRawOverlay(ImageRef!RGBA rawMap, box2i[] dirtyRects, ref Canvas canvas) {
    const float scale = (rawMap.w > 0) ? (cast(float) rawMap.w / cast(float) BASE_WIDTH) : 1.0f;
    _renderScale = scale;

    foreach (ref rect; dirtyRects) {
      if (rect.empty || rect.min.x < 0 || rect.min.y < 0 ||
          rect.max.x > rawMap.w || rect.max.y > rawMap.h) continue;
      ImageRef!RGBA cropped = rawMap.cropImageRef(rect);
      canvas.initialize(cropped);
      canvas.translate(-rect.min.x, -rect.min.y);
      canvas.scale(scale, scale);

      drawBackdrop(canvas);
      drawTopDock(canvas, cropped, rect, scale);
      drawHeroAnalyzer(canvas, cropped, rect, scale);
      drawLowerDecks(canvas, cropped, rect, scale);
      drawStereoMeters(canvas, cropped, rect, scale);
      drawPopupMenu(canvas, cropped, rect, scale);
    }
  }

  // ===========================================================================
  // 1. Deep Obsidian + Subtle Amethyst Aurora Backdrop
  // ===========================================================================

  private void drawBackdrop(ref Canvas c) const {
    fillBox(c, 0, 0, BASE_WIDTH, BASE_HEIGHT, colBgRoot);
    enum int G_SLICES = 20;
    const float sliceH = cast(float) BASE_HEIGHT / cast(float) G_SLICES;
    foreach (s; 0 .. G_SLICES) {
      const float t = (cast(float) s + 0.5f) / cast(float) G_SLICES;
      const float d1 = (t - 0.30f) * 2.5f;
      const float d2 = (t - 0.75f) * 2.5f;
      const ubyte a1 = cast(ubyte)(exp(-d1 * d1 * 2.0f) * 30.0f);
      const ubyte a2 = cast(ubyte)(exp(-d2 * d2 * 2.2f) * 22.0f);
      if (a1 > 0) {
        c.fillStyle = RGBA(132, 82, 224, a1);
        c.fillRect(0, s * sliceH, BASE_WIDTH, sliceH + 0.6f);
      }
      if (a2 > 0) {
        c.fillStyle = RGBA(220, 74, 118, a2);
        c.fillRect(0, s * sliceH, BASE_WIDTH, sliceH + 0.6f);
      }
    }
  }

  // ===========================================================================
  // 2. Top Dock (`KDR/BASSY` | Preset Browser | Audition Solo | Global Controls)
  // ===========================================================================

  private void drawTopDock(ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale) {
    const float barH = 44.0f, cy = 22.0f, py = 10.0f, ph = 24.0f;
    fillBox(c, 0, 0, BASE_WIDTH, barH, RGBA(7, 9, 14, 245));
    drawHLine(c, 0, BASE_WIDTH, barH, RGBA(214, 228, 255, 48));

    if (_logoFont !is null) {
      const float lPx = snapF(15.0f * scale);
      const float lx = snapF(16.0f * scale - cast(float) dirty.min.x);
      const float ly = snapF(cy * scale - cast(float) dirty.min.y);
      cropped.fillText(_logoFont, "KDR/BASSY", lPx, 0.35f * scale, colTextBright,
                       lx, ly, HorizontalAlignment.left, VerticalAlignment.center);
    }

    drawVLine(c, 134, 12, barH - 10, RGBA(200, 220, 255, 22));

    // Factory Preset Browser (`x = 144 .. 340`)
    const int pIdx = getIntParam(BassyParam.presetIndex, 0);
    const string pName = (pIdx >= 0 && pIdx < NUM_BASSY_PRESETS) ? bassyPresetNames[pIdx] : "RBass Warm Lift";
    drawSoftWell(c, 144, py, 20, ph, 7.0f);
    drawTxt(cropped, dirty, scale, "<", 154, cy, 11.0f, colTextMuted, HorizontalAlignment.center);
    drawSoftWell(c, 166, py, 152, ph, 8.0f);
    drawTxtFit(cropped, dirty, scale, pName, 242, cy, 140, 10.5f, colTextBright, HorizontalAlignment.center);
    drawSoftWell(c, 320, py, 20, ph, 7.0f);
    drawTxt(cropped, dirty, scale, ">", 330, cy, 11.0f, colTextMuted, HorizontalAlignment.center);

    drawVLine(c, 350, 12, barH - 10, RGBA(200, 220, 255, 22));

    // Audition / Monitor Solo Selector (`FULL | HARM | SUB`, x = 360 .. 522)
    const int mon = getIntParam(BassyParam.monitorMode, 0);
    static immutable string[3] monLbls = ["FULL", "HARM", "SUB"];
    static immutable RGBA[3] monCols = [colPurple, colHarmGold, colSubRed];
    foreach (i; 0 .. 3) {
      const float mx = 360.0f + cast(float) i * 54.0f;
      const bool act = (mon == i);
      drawGlassPanel(c, mx, py, 50, ph,
                     act ? RGBA(monCols[i].r, monCols[i].g, monCols[i].b, 38) : RGBA(255, 255, 255, 9),
                     act ? RGBA(monCols[i].r, monCols[i].g, monCols[i].b, 145) : RGBA(0, 0, 0, 0), 7.0f);
      drawTxtFit(cropped, dirty, scale, monLbls[i], mx + 25.0f, cy, 44.0f, 9.5f,
                 act ? colTextBright : colTextMuted, HorizontalAlignment.center);
    }

    drawVLine(c, 530, 12, barH - 10, RGBA(200, 220, 255, 22));

    // MONO LOW & SOFT CLIP pills (`x = 540 .. 678`)
    drawLedToggle(c, cropped, dirty, scale, 540, py, 68, ph, "MONO", getBoolParam(BassyParam.monoLow, true), colPurple);
    drawLedToggle(c, cropped, dirty, scale, 612, py, 66, ph, "CLIP", getBoolParam(BassyParam.softClip, true), colHarmGold);

    // MIX readout (`x = 686 .. 778`)
    char[24] buf;
    const float mixPct = getFloatParam(BassyParam.mix, 100.0f);
    drawSoftWell(c, 686, py, 92, ph, 8.0f);
    drawTxt(cropped, dirty, scale, "MIX", 706, cy, 9.5f, colTextDim, HorizontalAlignment.center);
    drawTxtFit(cropped, dirty, scale, fmtPct(mixPct, buf), 748, cy, 46, 10.5f, colTextBright, HorizontalAlignment.center);

    // OUT gain readout (`x = 784 .. 898`)
    const float outDb = getFloatParam(BassyParam.outputGainDb, 0.0f);
    drawSoftWell(c, 784, py, 114, ph, 8.0f);
    drawSpeakerIcon(c, 800, cy, colTextBright);
    drawTxtFit(cropped, dirty, scale, fmtDb1(outDb, buf), 850, cy, 74, 10.5f, colTextBright, HorizontalAlignment.center);

    // Power / Bypass icon (`x = 906 .. 944`)
    const bool byp = getBoolParam(BassyParam.bypass, false);
    drawGlassPanel(c, 906, py, 38, ph,
                   byp ? RGBA(255, 88, 126, 26) : RGBA(182, 136, 255, 26),
                   byp ? RGBA(255, 88, 126, 120) : RGBA(182, 136, 255, 110), 8.0f);
    drawPowerIcon(c, 925, cy, 5.5f, byp ? colTextDim : colPurple);
  }

  // ===========================================================================
  // 3. Hero Live Low-End Analyzer (20 Hz .. 1.6 kHz) + Draggable SUB / HARM Nodes
  // ===========================================================================

  private void drawHeroAnalyzer(ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale) {
    // Smoked obsidian-glass analyzer frame
    drawGlassPanel(c, GRAPH_X, GRAPH_Y, GRAPH_W, GRAPH_H, RGBA(11, 13, 22, 195), RGBA(214, 206, 255, 36), 14.0f);

    const float gx0 = GRAPH_X + 12.0f;
    const float gx1 = GRAPH_X + GRAPH_W - 12.0f;
    const float gw  = gx1 - gx0;
    const float gy0 = GRAPH_Y + 14.0f;
    const float gy1 = GRAPH_Y + GRAPH_H - 22.0f; // leave 22px for boxless musical note ruler
    const float gh  = gy1 - gy0;
    const float baseY = gy1 - 12.0f;

    // Vertical log frequency gridlines
    static immutable float[8] gridHz = [30, 50, 80, 120, 200, 400, 800, 1200];
    static immutable string[8] gridLbl = ["30", "50", "80", "120", "200", "400", "800", "1.2k"];
    foreach (i; 0 .. gridHz.length) {
      const float lx = hzToGraphX(gridHz[i], gx0, gw);
      drawVLine(c, lx, gy0, gy1, RGBA(210, 214, 248, 20));
      drawTxt(cropped, dirty, scale, gridLbl[i], lx, gy0 + 8.0f, 9.0f, colTextDim, HorizontalAlignment.center);
    }

    // Horizontal dB gridlines
    foreach (k; 1 .. 4) {
      const float ly = gy0 + gh * (cast(float) k / 4.0f);
      drawHLine(c, gx0, gx1, ly, RGBA(210, 214, 248, 16));
    }

    // Boxless minimal piano note ruler along bottom (`C1 .. C6`)
    static immutable float[6] noteHz = [32.70f, 65.41f, 130.81f, 261.63f, 523.25f, 1046.5f];
    static immutable string[6] noteLbl = ["C1", "C2", "C3", "C4", "C5", "C6"];
    foreach (i; 0 .. noteHz.length) {
      const float nx = hzToGraphX(noteHz[i], gx0, gw);
      drawVLine(c, nx, gy1 - 3.0f, gy1 + 2.0f, RGBA(182, 136, 255, 68));
      drawTxt(cropped, dirty, scale, noteLbl[i], nx, GRAPH_Y + GRAPH_H - 9.0f, 9.0f, colTextDim, HorizontalAlignment.center);
    }

    // 1. Pre (Dry) FFT Spectrum (subtle slate-blue fill + hairline)
    drawSpectrumTrace(c, _preSpec[], gx0, gw, gy0 + 18.0f, baseY, colPreSlate, false);

    // 2. Post (Wet) FFT Spectrum (luminous KDR Purple with distance-fade gradient!)
    drawSpectrumTrace(c, _postSpec[], gx0, gw, gy0 + 18.0f, baseY, colPurple, true);

    // 3. Analytic Resonant Sub-Bass Curve (Rose-Red) & Upper Harmonics Curve (Amber-Gold)
    const float subHz    = getFloatParam(BassyParam.subFreq, 45.0f);
    const float subReso  = getFloatParam(BassyParam.subReso, 52.0f);
    const float subAmt   = getFloatParam(BassyParam.subAmount, 38.0f);
    const float xoverHz  = getFloatParam(BassyParam.xoverFreq, 68.0f);
    const float harmInt  = getFloatParam(BassyParam.harmIntensity, 42.0f);
    const float harmDec  = getFloatParam(BassyParam.harmDecay, 55.0f);

    enum int CN = 128;
    float[CN] cx, subY, harmY;
    foreach (i; 0 .. CN) {
      const float frac = cast(float) i / cast(float)(CN - 1);
      const float hz = GRAPH_MIN_HZ * pow(GRAPH_MAX_HZ / GRAPH_MIN_HZ, frac);
      cx[i] = gx0 + frac * gw;
      const float sDb = BassyEngine.evalSubResonatorCurveDb(hz, subHz, subReso, subAmt);
      const float hDb = BassyEngine.evalHarmBandCurveDb(hz, xoverHz, harmDec, harmInt);
      subY[i]  = baseY - (sDb / 18.0f) * (gh * 0.72f);
      harmY[i] = baseY - (hDb / 18.0f) * (gh * 0.72f);
    }

    // Distance-fade gradient fills + crisp glowing strokes
    if (subAmt > 0.5f) {
      drawCurveDistanceFade(c, cx[], subY[], baseY, colSubRed);
    }
    if (harmInt > 0.5f) {
      drawCurveDistanceFade(c, cx[], harmY[], baseY, colHarmGold);
    }

    // Crossover vertical hairline at xoverHz
    const float xovX = hzToGraphX(xoverHz, gx0, gw);
    drawVLine(c, xovX, gy0 + 16.0f, baseY, RGBA(colHarmGold.r, colHarmGold.g, colHarmGold.b, 85));

    // Draggable SUB RESONATOR Node (x = subFreq, y = subReso)
    _subNodeX = hzToGraphX(subHz, gx0, gw);
    _subNodeY = baseY - (subReso / 95.0f) * (gh * 0.72f);
    fillCircle(c, _subNodeX, _subNodeY, 14.0f, RGBA(colSubRed.r, colSubRed.g, colSubRed.b, 38));
    fillCircle(c, _subNodeX, _subNodeY, 6.0f, colSubRed);
    strokeCircle(c, _subNodeX, _subNodeY, 7.2f, colTextBright, 1.4f);

    char[16] nBuf;
    char[32] tagBuf;
    const auto subNote = formatNoteFromFreq(subHz, nBuf);
    const int sn = snprintf(tagBuf.ptr, tagBuf.length, "SUB %.0fHz · %.*s",
                            cast(double) subHz, cast(int) subNote.length, subNote.ptr);
    if (sn > 0) {
      drawTxt(cropped, dirty, scale, tagBuf[0 .. sn], _subNodeX, _subNodeY - 15.0f, 9.5f, colSubRed, HorizontalAlignment.center);
    }

    // Draggable UPPER HARMONICS Node (x = xoverFreq, y = harmIntensity)
    _harmNodeX = xovX;
    _harmNodeY = baseY - (harmInt / 100.0f) * (gh * 0.72f);
    fillCircle(c, _harmNodeX, _harmNodeY, 14.0f, RGBA(colHarmGold.r, colHarmGold.g, colHarmGold.b, 38));
    fillCircle(c, _harmNodeX, _harmNodeY, 6.0f, colHarmGold);
    strokeCircle(c, _harmNodeX, _harmNodeY, 7.2f, colTextBright, 1.4f);

    const int hn = snprintf(tagBuf.ptr, tagBuf.length, "HARM %.0fHz · %.0f%%",
                            cast(double) xoverHz, cast(double) harmInt);
    if (hn > 0) {
      drawTxt(cropped, dirty, scale, tagBuf[0 .. hn], _harmNodeX + 54.0f, _harmNodeY - 12.0f, 9.5f, colHarmGold, HorizontalAlignment.center);
    }
  }

  private void drawSpectrumTrace(ref Canvas c, const(float)[] bins, float x0, float w, float yTop, float yBot, RGBA col, bool glow) const {
    const int N = cast(int) bins.length;
    if (N < 2) return;
    const float h = yBot - yTop;
    c.beginPath();
    c.moveTo(x0, yBot);
    foreach (i; 0 .. N) {
      const float px = x0 + (cast(float) i / cast(float)(N - 1)) * w;
      const float py = yBot - bins[i] * h;
      c.lineTo(px, py);
    }
    c.lineTo(x0 + w, yBot);
    c.closePath();
    c.fillStyle = RGBA(col.r, col.g, col.b, glow ? 32 : 16);
    c.fill();

    foreach (i; 1 .. N) {
      const float px0 = x0 + (cast(float)(i - 1) / cast(float)(N - 1)) * w;
      const float px1 = x0 + (cast(float) i / cast(float)(N - 1)) * w;
      const float py0 = yBot - bins[i - 1] * h;
      const float py1 = yBot - bins[i] * h;
      if (glow) drawThickLine(c, px0, py0, px1, py1, 4.2f, RGBA(col.r, col.g, col.b, 26));
      drawThickLine(c, px0, py0, px1, py1, glow ? 1.8f : 1.1f, col);
    }
  }

  private void drawCurveDistanceFade(ref Canvas c, const(float)[] xs, const(float)[] ys, float baseY, RGBA col) const {
    const int N = cast(int) xs.length;
    enum int BANDS = 6;
    static immutable float[BANDS] off = [0.0f, 3.0f, 8.0f, 16.0f, 28.0f, 44.0f];
    static immutable ubyte[BANDS] alp = [48, 34, 22, 14, 8, 4];
    foreach (b; 0 .. BANDS - 1) {
      c.beginPath();
      foreach (i; 0 .. N) {
        float yA = ys[i] + off[b]; if (yA > baseY) yA = baseY;
        if (i == 0) c.moveTo(xs[i], yA); else c.lineTo(xs[i], yA);
      }
      for (int i = N - 1; i >= 0; --i) {
        float yB = ys[i] + off[b + 1]; if (yB > baseY) yB = baseY;
        c.lineTo(xs[i], yB);
      }
      c.closePath();
      c.fillStyle = RGBA(col.r, col.g, col.b, alp[b]);
      c.fill();
    }
    foreach (i; 1 .. N) {
      drawThickLine(c, xs[i - 1], ys[i - 1], xs[i], ys[i], 5.5f, RGBA(col.r, col.g, col.b, 28));
      drawThickLine(c, xs[i - 1], ys[i - 1], xs[i], ys[i], 2.0f, col);
    }
  }

  // ===========================================================================
  // 4. Dual Elevated Satin-Matte Decks (`SUB RESONATOR` | `UPPER HARMONICS`)
  // ===========================================================================

  private void drawLowerDecks(ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale) {
    const float wDeck = 440.0f;
    const float xSub = GRAPH_X;
    const float xHarm = GRAPH_X + wDeck + 14.0f;
    const float row1Y = DECK_Y + 86.0f;
    const float row2Y = DECK_Y + 180.0f;
    const float dR = 20.0f;
    char[24] buf;
    char[16] nBuf;

    // ---- LEFT DECK: SUB RESONATOR (Rose-Red) ----
    drawMatteDeck(c, xSub, DECK_Y, wDeck, DECK_H, 15.0f);
    drawThickLine(c, xSub + 18.0f, DECK_Y + 2.0f, xSub + 148.0f, DECK_Y + 2.0f, 2.0f, colSubRed);
    drawTxt(cropped, dirty, scale, "SUB RESONATOR", xSub + 18.0f, DECK_Y + 24.0f, 11.5f, colTextBright, HorizontalAlignment.left);

    // HPF selector well on top-right of SUB deck
    const int hpfIdx = getIntParam(BassyParam.subHpf, 2);
    drawSoftWell(c, xSub + 332.0f, DECK_Y + 11.0f, 92.0f, 24.0f, 8.0f);
    drawTxt(cropped, dirty, scale, "HPF", xSub + 350.0f, DECK_Y + 23.0f, 9.0f, colTextDim, HorizontalAlignment.center);
    drawTxtFit(cropped, dirty, scale, subHpfModeNames[clampI(hpfIdx, 0, 4)], xSub + 394.0f, DECK_Y + 23.0f, 52.0f, 10.0f, colTextBright, HorizontalAlignment.center);

    // Live SUB energy bar inside header
    fillBox(c, xSub + 158.0f, DECK_Y + 20.0f, 154.0f, 5.0f, RGBA(12, 13, 20, 180));
    const float subBarW = clampF(_dispSub * 1.4f, 0.0f, 1.0f) * 154.0f;
    if (subBarW > 1.0f) fillBox(c, xSub + 158.0f, DECK_Y + 20.0f, subBarW, 5.0f, colSubRed);

    const float sHz = getFloatParam(BassyParam.subFreq, 45.0f);
    drawDial(c, cropped, dirty, scale, xSub + 78.0f,  row1Y, dR, getNormParam(BassyParam.subFreq), false, colSubRed,
             "SUB FREQ", fmtHzNote(sHz, nBuf, buf));
    drawDial(c, cropped, dirty, scale, xSub + 220.0f, row1Y, dR, getNormParam(BassyParam.subReso), false, colSubRed,
             "RESONANCE", fmtPct(getFloatParam(BassyParam.subReso, 52.0f), buf));
    drawDial(c, cropped, dirty, scale, xSub + 362.0f, row1Y, dR, getNormParam(BassyParam.subAmount), false, colSubRed,
             "SUB LEVEL", fmtPct(getFloatParam(BassyParam.subAmount, 38.0f), buf));

    drawDial(c, cropped, dirty, scale, xSub + 140.0f, row2Y, dR, getNormParam(BassyParam.subDecayMs), false, colSubRed,
             "DECAY", fmtMs(getFloatParam(BassyParam.subDecayMs, 140.0f), buf));
    drawDial(c, cropped, dirty, scale, xSub + 300.0f, row2Y, dR, getNormParam(BassyParam.subOctBlend), false, colSubRed,
             "OCT BLEND", fmtPct(getFloatParam(BassyParam.subOctBlend, 55.0f), buf));

    // ---- RIGHT DECK: UPPER HARMONICS (Amber-Gold) ----
    drawMatteDeck(c, xHarm, DECK_Y, wDeck, DECK_H, 15.0f);
    drawThickLine(c, xHarm + 18.0f, DECK_Y + 2.0f, xHarm + 162.0f, DECK_Y + 2.0f, 2.0f, colHarmGold);
    drawTxt(cropped, dirty, scale, "UPPER HARMONICS", xHarm + 18.0f, DECK_Y + 24.0f, 11.5f, colTextBright, HorizontalAlignment.left);

    // Harmonic Mode dropdown on top-right of HARM deck
    const int hmIdx = getIntParam(BassyParam.harmMode, 0);
    drawSoftWell(c, xHarm + 332.0f, DECK_Y + 11.0f, 92.0f, 24.0f, 8.0f);
    drawTxtFit(cropped, dirty, scale, harmonicModeNames[clampI(hmIdx, 0, 3)], xHarm + 378.0f, DECK_Y + 23.0f, 76.0f, 10.5f, colHarmGold, HorizontalAlignment.center);

    // Live HARM energy bar inside header
    fillBox(c, xHarm + 174.0f, DECK_Y + 20.0f, 142.0f, 5.0f, RGBA(12, 13, 20, 180));
    const float harmBarW = clampF(_dispHarm * 1.4f, 0.0f, 1.0f) * 142.0f;
    if (harmBarW > 1.0f) fillBox(c, xHarm + 174.0f, DECK_Y + 20.0f, harmBarW, 5.0f, colHarmGold);

    drawDial(c, cropped, dirty, scale, xHarm + 78.0f,  row1Y, dR, getNormParam(BassyParam.xoverFreq), false, colHarmGold,
             "HARM FREQ", fmtHz(getFloatParam(BassyParam.xoverFreq, 68.0f), buf));
    drawDial(c, cropped, dirty, scale, xHarm + 220.0f, row1Y, dR, getNormParam(BassyParam.harmIntensity), false, colHarmGold,
             "INTENSITY", fmtPct(getFloatParam(BassyParam.harmIntensity, 42.0f), buf));
    drawDial(c, cropped, dirty, scale, xHarm + 362.0f, row1Y, dR, getNormParam(BassyParam.harmDecay), false, colHarmGold,
             "DECAY", fmtPct(getFloatParam(BassyParam.harmDecay, 55.0f), buf));

    drawDial(c, cropped, dirty, scale, xHarm + 140.0f, row2Y, dR, getNormParam(BassyParam.harmPunch), false, colHarmGold,
             "PUNCH", fmtPct(getFloatParam(BassyParam.harmPunch, 35.0f), buf));
    const float obDb = getFloatParam(BassyParam.origBassDb, 0.0f);
    drawDial(c, cropped, dirty, scale, xHarm + 300.0f, row2Y, dR, getNormParam(BassyParam.origBassDb), true, colPurple,
             "ORIG BASS", (obDb <= -23.5f) ? "OFF" : fmtDb1(obDb, buf));
  }

  private void drawMatteDeck(ref Canvas c, float x, float y, float w, float h, float rad) const {
    drawGlassPanel(c, x, y + 3.0f, w, h, RGBA(2, 3, 7, 130), RGBA(0, 0, 0, 0), rad);
    drawGlassPanel(c, x, y, w, h, RGBA(44, 46, 56, 242), RGBA(198, 200, 218, 56), rad);
  }

  // ===========================================================================
  // 5. Full-Height Stereo Output Peak Meter
  // ===========================================================================

  private void drawStereoMeters(ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale) {
    drawGlassPanel(c, METER_X, METER_Y, METER_W, METER_H, RGBA(10, 12, 20, 210), RGBA(214, 206, 255, 36), 8.0f);
    const float barW = 7.0f;
    const float barY0 = METER_Y + 18.0f;
    const float barH = METER_H - 26.0f;
    const float[2] xs = [METER_X + 4.0f, METER_X + 13.0f];
    const float[2] vals = [_dispOutL, _dispOutR];
    const float[2] holds = [_holdOutL, _holdOutR];

    const float peak = (_dispOutL > _dispOutR) ? _dispOutL : _dispOutR;
    char[12] pBuf;
    const float pDb = (peak > 1e-4f) ? (20.0f * log10(peak)) : -60.0f;
    const int pn = (pDb <= -59.0f) ? snprintf(pBuf.ptr, pBuf.length, "-inf")
                                   : snprintf(pBuf.ptr, pBuf.length, "%+.0f", cast(double) pDb);
    if (pn > 0) drawTxt(cropped, dirty, scale, pBuf[0 .. pn], METER_X + METER_W * 0.5f, METER_Y + 10.0f, 8.5f, colTextMuted, HorizontalAlignment.center);

    enum int SEG = 28;
    const float segH = barH / cast(float) SEG;
    foreach (ch; 0 .. 2) {
      const float norm = ampToMeterNorm(vals[ch]);
      foreach (s; 0 .. SEG) {
        const float frac = (cast(float) s + 0.5f) / cast(float) SEG;
        if (frac > norm) break;
        const float sy = barY0 + barH * (1.0f - frac) - segH * 0.5f;
        fillBox(c, xs[ch], sy, barW, segH - 1.0f, meterGradCol(frac));
      }
      const float hNorm = ampToMeterNorm(holds[ch]);
      if (hNorm > 0.02f) {
        fillBox(c, xs[ch], barY0 + barH * (1.0f - hNorm), barW, 2.0f, colTextBright);
      }
    }
  }

  private static float ampToMeterNorm(float amp) pure @nogc nothrow @safe {
    if (amp <= 1e-5f) return 0.0f;
    float db = 20.0f * log10(amp);
    if (db < -60.0f) return 0.0f;
    if (db > 6.0f) db = 6.0f;
    return (db + 60.0f) / 66.0f;
  }

  private static RGBA meterGradCol(float t) pure @nogc nothrow @safe {
    if (t < 0.55f) return RGBA(146, 118, 255, 240);
    if (t < 0.85f) return RGBA(255, 184,  92, 245);
    return RGBA(255, 88, 126, 250);
  }

  // ===========================================================================
  // 6. Frosted-Glass Popup Menus (Preset, Sub HPF, Harmonic Mode)
  // ===========================================================================

  private enum PopupMenu { none, preset, subHpf, harmMode }

  private struct PopupGeo {
    float x, y, w, h, rowH;
    int count;
    bool valid;
  }

  private PopupGeo computePopupGeo(PopupMenu m) const {
    PopupGeo g;
    if (m == PopupMenu.none) return g;
    const float rowH = 26.0f;
    float ax = 0, ay = 0, aw = 100, ah = 24, mw = 160;
    int cnt = 0;

    final switch (m) {
      case PopupMenu.none: return g;
      case PopupMenu.preset:
        ax = 166; ay = 10; aw = 152; ah = 24; mw = 184; cnt = NUM_BASSY_PRESETS; break;
      case PopupMenu.subHpf:
        ax = GRAPH_X + 332; ay = DECK_Y + 11; aw = 92; ah = 24; mw = 110; cnt = 5; break;
      case PopupMenu.harmMode:
        ax = GRAPH_X + 454 + 332; ay = DECK_Y + 11; aw = 92; ah = 24; mw = 116; cnt = 4; break;
    }

    const float mh = cast(float) cnt * rowH + 12.0f;
    float mx = ax + (aw - mw) * 0.5f;
    if (mx < 10.0f) mx = 10.0f;
    if (mx + mw > BASE_WIDTH - 10.0f) mx = BASE_WIDTH - 10.0f - mw;
    const float belowY = ay + ah + 6.0f;
    const float aboveY = ay - mh - 6.0f;
    const float my = (belowY + mh <= BASE_HEIGHT - 10.0f) ? belowY : aboveY;

    g.x = mx; g.y = my; g.w = mw; g.h = mh; g.rowH = rowH; g.count = cnt; g.valid = true;
    return g;
  }

  private void drawPopupMenu(ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale) {
    if (_openMenu == PopupMenu.none) return;
    const auto g = computePopupGeo(_openMenu);
    if (!g.valid) { _openMenu = PopupMenu.none; return; }

    drawGlassPanel(c, g.x, g.y, g.w, g.h, RGBA(14, 17, 28, 240), RGBA(214, 228, 255, 68), 12.0f);
    const int cur = (_openMenu == PopupMenu.preset) ? getIntParam(BassyParam.presetIndex, 0)
      : ((_openMenu == PopupMenu.subHpf) ? getIntParam(BassyParam.subHpf, 2)
                                         : getIntParam(BassyParam.harmMode, 0));

    foreach (i; 0 .. g.count) {
      const float ry = g.y + 6.0f + cast(float) i * g.rowH;
      const float rcy = ry + g.rowH * 0.5f;
      drawHoverBtn(c, g.x + 5, ry + 1, g.w - 10, g.rowH - 2, 7.0f);
      if (i == cur) fillCircle(c, g.x + 15, rcy, 2.5f, colPurple);
      string lbl = "";
      final switch (_openMenu) {
        case PopupMenu.none: break;
        case PopupMenu.preset: lbl = bassyPresetNames[i]; break;
        case PopupMenu.subHpf: lbl = subHpfModeNames[i]; break;
        case PopupMenu.harmMode: lbl = harmonicModeNames[i]; break;
      }
      drawTxtFit(cropped, dirty, scale, lbl, g.x + 26, rcy, g.w - 34, 10.5f,
                 (i == cur) ? colTextBright : colTextMuted, HorizontalAlignment.left);
    }
  }

  // ===========================================================================
  // 7. Interactive Mouse Handling
  // ===========================================================================

  Click handleMouseClick(float x, float y, int button, bool dbl, MouseState mstate) {
    _hoverX = x; _hoverY = y;

    if (_openMenu != PopupMenu.none) {
      const auto g = computePopupGeo(_openMenu);
      if (g.valid && inRect(x, y, g.x, g.y, g.w, g.h)) {
        const int idx = cast(int)((y - (g.y + 6.0f)) / g.rowH);
        if (idx >= 0 && idx < g.count) {
          if (_openMenu == PopupMenu.preset && _client !is null) _client.applyFactoryPreset(idx);
          else if (_openMenu == PopupMenu.subHpf) setIntParam(BassyParam.subHpf, idx);
          else if (_openMenu == PopupMenu.harmMode) setIntParam(BassyParam.harmMode, idx);
        }
      }
      _openMenu = PopupMenu.none;
      return Click.handled;
    }

    // Top Dock
    if (y <= 44.0f) {
      if (inRect(x, y, 144, 10, 20, 24) && _client !is null) {
        _client.applyFactoryPreset(getIntParam(BassyParam.presetIndex, 0) - 1);
        return Click.handled;
      }
      if (inRect(x, y, 166, 10, 152, 24)) { _openMenu = PopupMenu.preset; return Click.handled; }
      if (inRect(x, y, 320, 10, 20, 24) && _client !is null) {
        _client.applyFactoryPreset(getIntParam(BassyParam.presetIndex, 0) + 1);
        return Click.handled;
      }
      foreach (i; 0 .. 3) {
        if (inRect(x, y, 360.0f + cast(float) i * 54.0f, 10, 50, 24)) {
          setIntParam(BassyParam.monitorMode, i);
          return Click.handled;
        }
      }
      if (inRect(x, y, 540, 10, 68, 24)) { toggleBool(BassyParam.monoLow); return Click.handled; }
      if (inRect(x, y, 612, 10, 66, 24)) { toggleBool(BassyParam.softClip); return Click.handled; }
      if (inRect(x, y, 686, 10, 92, 24)) return startParamDrag(BassyParam.mix, y, dbl);
      if (inRect(x, y, 784, 10, 114, 24)) return startParamDrag(BassyParam.outputGainDb, y, dbl);
      if (inRect(x, y, 906, 10, 38, 24)) { toggleBool(BassyParam.bypass); return Click.handled; }
      return Click.handled;
    }

    // Hero Analyzer direct node drag!
    if (inRect(x, y, GRAPH_X, GRAPH_Y, GRAPH_W, GRAPH_H)) {
      const float dSub2  = (x - _subNodeX) * (x - _subNodeX) + (y - _subNodeY) * (y - _subNodeY);
      const float dHarm2 = (x - _harmNodeX) * (x - _harmNodeX) + (y - _harmNodeY) * (y - _harmNodeY);
      if (dSub2 <= 24.0f * 24.0f && dSub2 <= dHarm2) {
        _dragMode = DragMode.subNode;
        applySubNodeDrag(x, y);
        return Click.handled;
      }
      if (dHarm2 <= 24.0f * 24.0f) {
        _dragMode = DragMode.harmNode;
        applyHarmNodeDrag(x, y);
        return Click.handled;
      }
      return Click.handled;
    }

    // Lower Decks
    const float xSub = GRAPH_X, xHarm = GRAPH_X + 454.0f;
    const float row1Y = DECK_Y + 86.0f, row2Y = DECK_Y + 180.0f;

    if (inRect(x, y, xSub + 332, DECK_Y + 11, 92, 24)) { _openMenu = PopupMenu.subHpf; return Click.handled; }
    if (hitDial(x, y, xSub + 78,  row1Y)) return startParamDrag(BassyParam.subFreq, y, dbl);
    if (hitDial(x, y, xSub + 220, row1Y)) return startParamDrag(BassyParam.subReso, y, dbl);
    if (hitDial(x, y, xSub + 362, row1Y)) return startParamDrag(BassyParam.subAmount, y, dbl);
    if (hitDial(x, y, xSub + 140, row2Y)) return startParamDrag(BassyParam.subDecayMs, y, dbl);
    if (hitDial(x, y, xSub + 300, row2Y)) return startParamDrag(BassyParam.subOctBlend, y, dbl);

    if (inRect(x, y, xHarm + 332, DECK_Y + 11, 92, 24)) { _openMenu = PopupMenu.harmMode; return Click.handled; }
    if (hitDial(x, y, xHarm + 78,  row1Y)) return startParamDrag(BassyParam.xoverFreq, y, dbl);
    if (hitDial(x, y, xHarm + 220, row1Y)) return startParamDrag(BassyParam.harmIntensity, y, dbl);
    if (hitDial(x, y, xHarm + 362, row1Y)) return startParamDrag(BassyParam.harmDecay, y, dbl);
    if (hitDial(x, y, xHarm + 140, row2Y)) return startParamDrag(BassyParam.harmPunch, y, dbl);
    if (hitDial(x, y, xHarm + 300, row2Y)) return startParamDrag(BassyParam.origBassDb, y, dbl);

    return Click.unhandled;
  }

  void handleMouseMove(float x, float y) { _hoverX = x; _hoverY = y; }

  void handleMouseDrag(float x, float y, MouseState mstate) {
    _hoverX = x; _hoverY = y;
    if (_dragMode == DragMode.param && _dragParamIdx >= 0) {
      const double sens = mstate.shiftPressed ? 0.0018 : 0.0055;
      setNormParam(_dragParamIdx, _dragStartNorm + cast(double)(_dragStartY - y) * sens);
    } else if (_dragMode == DragMode.subNode) {
      applySubNodeDrag(x, y);
    } else if (_dragMode == DragMode.harmNode) {
      applyHarmNodeDrag(x, y);
    }
  }

  void handleStopDrag() {
    _dragMode = DragMode.none;
    _dragParamIdx = -1;
  }

  void handleMouseExit() { _hoverX = -100.0f; _hoverY = -100.0f; }

  private Click startParamDrag(int idx, float y, bool dbl) {
    if (dbl && idx >= 0 && idx < cast(int) _params.length) {
      setNormParam(idx, _params[idx].getNormalizedDefault());
      return Click.handled;
    }
    _dragMode = DragMode.param;
    _dragParamIdx = idx;
    _dragStartNorm = getNormParam(idx);
    _dragStartY = y;
    return Click.handled;
  }

  private void applySubNodeDrag(float x, float y) {
    const float gx0 = GRAPH_X + 12.0f, gw = GRAPH_W - 24.0f;
    const float gy0 = GRAPH_Y + 14.0f, gy1 = GRAPH_Y + GRAPH_H - 22.0f;
    const float baseY = gy1 - 12.0f, gh = gy1 - gy0;
    const float hz = clampF(graphXToHz(x, gx0, gw), MIN_SUB_HZ, MAX_SUB_HZ);
    const float reso = clampF((baseY - y) / (gh * 0.72f) * 95.0f, 0.0f, 95.0f);
    if (auto fp = cast(FloatParameter) _params[BassyParam.subFreq]) setNormParam(BassyParam.subFreq, fp.toNormalized(hz));
    if (auto fp = cast(FloatParameter) _params[BassyParam.subReso]) setNormParam(BassyParam.subReso, fp.toNormalized(reso));
  }

  private void applyHarmNodeDrag(float x, float y) {
    const float gx0 = GRAPH_X + 12.0f, gw = GRAPH_W - 24.0f;
    const float gy0 = GRAPH_Y + 14.0f, gy1 = GRAPH_Y + GRAPH_H - 22.0f;
    const float baseY = gy1 - 12.0f, gh = gy1 - gy0;
    const float hz = clampF(graphXToHz(x, gx0, gw), MIN_XOVER_HZ, MAX_XOVER_HZ);
    const float intens = clampF((baseY - y) / (gh * 0.72f) * 100.0f, 0.0f, 100.0f);
    if (auto fp = cast(FloatParameter) _params[BassyParam.xoverFreq]) setNormParam(BassyParam.xoverFreq, fp.toNormalized(hz));
    if (auto fp = cast(FloatParameter) _params[BassyParam.harmIntensity]) setNormParam(BassyParam.harmIntensity, fp.toNormalized(intens));
  }

  // ===========================================================================
  // 8. Vector Primitives & Parameter Helpers
  // ===========================================================================

  private static float hzToGraphX(float hz, float x0, float w) pure @nogc nothrow @safe {
    hz = clampF(hz, GRAPH_MIN_HZ, GRAPH_MAX_HZ);
    return x0 + (log(hz / GRAPH_MIN_HZ) / log(GRAPH_MAX_HZ / GRAPH_MIN_HZ)) * w;
  }
  private static float graphXToHz(float x, float x0, float w) pure @nogc nothrow @safe {
    const float frac = clampF((x - x0) / w, 0.0f, 1.0f);
    return GRAPH_MIN_HZ * pow(GRAPH_MAX_HZ / GRAPH_MIN_HZ, frac);
  }
  private static bool hitDial(float px, float py, float cx, float cy) pure @nogc nothrow @safe {
    return (px - cx) * (px - cx) + (py - cy) * (py - cy) <= 30.0f * 30.0f;
  }
  private static bool inRect(float px, float py, float x, float y, float w, float h) pure @nogc nothrow @safe {
    return px >= x && px <= x + w && py >= y && py <= y + h;
  }
  private static float clampF(float v, float lo, float hi) pure @nogc nothrow @safe {
    return (v < lo) ? lo : ((v > hi) ? hi : v);
  }
  private static int clampI(int v, int lo, int hi) pure @nogc nothrow @safe {
    return (v < lo) ? lo : ((v > hi) ? hi : v);
  }
  private static float snapF(float v) pure @nogc nothrow @safe {
    return (v >= 0.0f) ? cast(float) cast(int)(v + 0.5f) : -cast(float) cast(int)(-v + 0.5f);
  }
  private static float snapToScale(float v, float scale) pure @nogc nothrow @safe {
    return (scale > 0.0f) ? (snapF(v * scale) / scale) : snapF(v);
  }
  private static float physBorder(float scale) pure @nogc nothrow @safe {
    const float bPx = (scale >= 1.8f) ? 2.0f : 1.0f;
    return (scale > 0.0f) ? (bPx / scale) : 1.0f;
  }

  private void fillBox(ref Canvas c, float x, float y, float w, float h, RGBA col) const {
    const float sc = (_renderScale > 0.0f) ? _renderScale : 1.0f;
    const float x0 = snapToScale(x, sc), y0 = snapToScale(y, sc);
    const float x1 = snapToScale(x + w, sc), y1 = snapToScale(y + h, sc);
    if (x1 <= x0 || y1 <= y0) return;
    c.fillStyle = col;
    c.fillRect(x0, y0, x1 - x0, y1 - y0);
  }
  private void drawHLine(ref Canvas c, float x0, float x1, float y, RGBA col) const {
    const float sc = (_renderScale > 0.0f) ? _renderScale : 1.0f;
    const float sx0 = snapToScale(x0, sc), sx1 = snapToScale(x1, sc), sy = snapToScale(y, sc);
    if (sx1 <= sx0) return;
    c.fillStyle = col;
    c.fillRect(sx0, sy, sx1 - sx0, physBorder(sc));
  }
  private void drawVLine(ref Canvas c, float x, float y0, float y1, RGBA col) const {
    const float sc = (_renderScale > 0.0f) ? _renderScale : 1.0f;
    const float sx = snapToScale(x, sc), sy0 = snapToScale(y0, sc), sy1 = snapToScale(y1, sc);
    if (sy1 <= sy0) return;
    c.fillStyle = col;
    c.fillRect(sx, sy0, physBorder(sc), sy1 - sy0);
  }
  private void fillCircle(ref Canvas c, float cx, float cy, float r, RGBA col) const {
    const float sc = (_renderScale > 0.0f) ? _renderScale : 1.0f;
    c.fillStyle = col;
    c.fillCircle(snapToScale(cx, sc), snapToScale(cy, sc), r);
  }
  private void strokeCircle(ref Canvas c, float cx, float cy, float r, RGBA col, float w) const {
    const float sc = (_renderScale > 0.0f) ? _renderScale : 1.0f;
    drawArc(c, snapToScale(cx, sc), snapToScale(cy, sc), r, 0.0f, 2.0f * PI_F, col, w);
  }
  private static void drawThickLine(ref Canvas c, float x0, float y0, float x1, float y1, float w, RGBA col) {
    const float dx = x1 - x0, dy = y1 - y0, len = sqrt(dx * dx + dy * dy);
    if (len < 1e-4f) return;
    const float nx = (-dy / len) * (w * 0.5f), ny = (dx / len) * (w * 0.5f);
    c.beginPath();
    c.moveTo(x0 + nx, y0 + ny); c.lineTo(x1 + nx, y1 + ny);
    c.lineTo(x1 - nx, y1 - ny); c.lineTo(x0 - nx, y0 - ny);
    c.closePath();
    c.fillStyle = col;
    c.fill();
  }
  private static void drawArc(ref Canvas c, float cx, float cy, float r, float a0, float a1, RGBA col, float w) {
    if (a1 <= a0 + 0.001f) return;
    enum int SEGS = 28;
    const float rIn = r - w * 0.5f, rOut = r + w * 0.5f;
    c.beginPath();
    foreach (i; 0 .. SEGS + 1) {
      const float a = a0 + (a1 - a0) * (cast(float) i / cast(float) SEGS);
      const float px = cx + cos(a) * rOut, py = cy + sin(a) * rOut;
      if (i == 0) c.moveTo(px, py); else c.lineTo(px, py);
    }
    for (int i = SEGS; i >= 0; --i) {
      const float a = a0 + (a1 - a0) * (cast(float) i / cast(float) SEGS);
      c.lineTo(cx + cos(a) * rIn, cy + sin(a) * rIn);
    }
    c.closePath();
    c.fillStyle = col;
    c.fill();
  }
  private static void pathRoundedRect(ref Canvas c, float x, float y, float w, float h, float rad) {
    float r = rad;
    if (r > w * 0.5f) r = w * 0.5f;
    if (r > h * 0.5f) r = h * 0.5f;
    if (r < 0.5f) r = 0.5f;
    enum int COR = 6;
    c.beginPath();
    foreach (i; 0 .. COR + 1) {
      const float a = PI_F + 0.5f * PI_F * (cast(float) i / cast(float) COR);
      const float px = (x + r) + cos(a) * r, py = (y + r) + sin(a) * r;
      if (i == 0) c.moveTo(px, py); else c.lineTo(px, py);
    }
    foreach (i; 0 .. COR + 1) {
      const float a = 1.5f * PI_F + 0.5f * PI_F * (cast(float) i / cast(float) COR);
      c.lineTo((x + w - r) + cos(a) * r, (y + r) + sin(a) * r);
    }
    foreach (i; 0 .. COR + 1) {
      const float a = 0.0f + 0.5f * PI_F * (cast(float) i / cast(float) COR);
      c.lineTo((x + w - r) + cos(a) * r, (y + h - r) + sin(a) * r);
    }
    foreach (i; 0 .. COR + 1) {
      const float a = 0.5f * PI_F + 0.5f * PI_F * (cast(float) i / cast(float) COR);
      c.lineTo((x + r) + cos(a) * r, (y + h - r) + sin(a) * r);
    }
    c.closePath();
  }
  private void drawGlassPanel(ref Canvas c, float x, float y, float w, float h, RGBA fill, RGBA border, float rad = 12.0f) const {
    const float sc = (_renderScale > 0.0f) ? _renderScale : 1.0f;
    const float sx = snapToScale(x, sc), sy = snapToScale(y, sc);
    const float sw = snapToScale(x + w, sc) - sx, sh = snapToScale(y + h, sc) - sy;
    if (sw <= 2.0f || sh <= 2.0f) return;
    const float bw = physBorder(sc);
    pathRoundedRect(c, sx, sy, sw, sh, rad);
    c.fillStyle = fill;
    c.fill();
    if (border.a > 0) {
      const float r = (rad > sw * 0.5f) ? sw * 0.5f : ((rad > sh * 0.5f) ? sh * 0.5f : rad);
      drawThickLine(c, sx + r, sy + bw * 0.5f, sx + sw - r, sy + bw * 0.5f, bw, border);
      drawThickLine(c, sx + r, sy + sh - bw * 0.5f, sx + sw - r, sy + sh - bw * 0.5f, bw, border);
      drawThickLine(c, sx + bw * 0.5f, sy + r, sx + bw * 0.5f, sy + sh - r, bw, border);
      drawThickLine(c, sx + sw - bw * 0.5f, sy + r, sx + sw - bw * 0.5f, sy + sh - r, bw, border);
      drawArc(c, sx + r, sy + r, r - bw * 0.5f, PI_F, 1.5f * PI_F, border, bw);
      drawArc(c, sx + sw - r, sy + r, r - bw * 0.5f, 1.5f * PI_F, 2.0f * PI_F, border, bw);
      drawArc(c, sx + sw - r, sy + sh - r, r - bw * 0.5f, 0.0f, 0.5f * PI_F, border, bw);
      drawArc(c, sx + r, sy + sh - r, r - bw * 0.5f, 0.5f * PI_F, PI_F, border, bw);
    }
  }
  private void drawHoverBtn(ref Canvas c, float x, float y, float w, float h, float rad = 8.0f) const {
    if (inRect(_hoverX, _hoverY, x, y, w, h)) {
      drawGlassPanel(c, x, y, w, h, RGBA(255, 255, 255, 22), RGBA(255, 255, 255, 52), rad);
    }
  }
  private void drawSoftWell(ref Canvas c, float x, float y, float w, float h, float rad = 8.0f) const {
    const bool hov = inRect(_hoverX, _hoverY, x, y, w, h);
    drawGlassPanel(c, x, y, w, h, hov ? RGBA(255, 255, 255, 24) : RGBA(255, 255, 255, 10),
                   hov ? RGBA(255, 255, 255, 54) : RGBA(0, 0, 0, 0), rad);
  }
  private void drawLedToggle(ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale,
                             float x, float y, float w, float h, string label, bool on, RGBA accent) {
    drawSoftWell(c, x, y, w, h, 8.0f);
    fillCircle(c, x + 12.0f, y + h * 0.5f, 2.4f, on ? accent : colLedOff);
    drawTxtFit(cropped, dirty, scale, label, x + (w + 14.0f) * 0.5f, y + h * 0.5f, w - 22.0f, 10.0f,
               on ? colTextBright : colTextMuted, HorizontalAlignment.center);
  }
  private void drawPowerIcon(ref Canvas c, float cx, float cy, float r, RGBA col) const {
    drawArc(c, cx, cy, r, -0.25f * PI_F, 1.25f * PI_F, col, 1.5f);
    drawThickLine(c, cx, cy - r - 1.2f, cx, cy - 0.5f, 1.5f, col);
  }
  private void drawSpeakerIcon(ref Canvas c, float cx, float cy, RGBA col) const {
    c.beginPath();
    c.moveTo(cx - 5.0f, cy - 2.2f); c.lineTo(cx - 2.2f, cy - 2.2f);
    c.lineTo(cx + 1.2f, cy - 5.0f); c.lineTo(cx + 1.2f, cy + 5.0f);
    c.lineTo(cx - 2.2f, cy + 2.2f); c.lineTo(cx - 5.0f, cy + 2.2f);
    c.closePath();
    c.fillStyle = col;
    c.fill();
    drawArc(c, cx + 1.5f, cy, 3.6f, -0.35f * PI_F, 0.35f * PI_F, col, 1.2f);
    drawArc(c, cx + 1.5f, cy, 6.0f, -0.35f * PI_F, 0.35f * PI_F, RGBA(col.r, col.g, col.b, 150), 1.1f);
  }
  private void drawDial(ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale,
                        float cx, float cy, float r, double normValD, bool bipolar, RGBA accent,
                        string label, const(char)[] valueText) {
    float nv = clampF(cast(float) normValD, 0.0f, 1.0f);
    const float startAng = 0.75f * PI_F, sweepAng = 1.50f * PI_F;
    const float valAng = startAng + nv * sweepAng;
    const float sc = (_renderScale > 0.0f) ? _renderScale : 1.0f;
    cx = snapToScale(cx, sc);
    cy = snapToScale(cy, sc);

    fillCircle(c, cx, cy, r - 3.5f, RGBA(12, 16, 26, 155));
    strokeCircle(c, cx, cy, r - 3.5f, RGBA(210, 228, 255, 76), physBorder(sc));
    drawArc(c, cx, cy, r, startAng, startAng + sweepAng, RGBA(110, 128, 168, 52), 3.0f);

    if (bipolar) {
      const float midAng = startAng + 0.5f * sweepAng;
      if (valAng >= midAng) drawArc(c, cx, cy, r, midAng, valAng, accent, 3.2f);
      else drawArc(c, cx, cy, r, valAng, midAng, accent, 3.2f);
    } else if (nv > 0.005f) {
      drawArc(c, cx, cy, r, startAng, valAng, accent, 3.2f);
    }

    drawThickLine(c, cx + cos(valAng) * (r * 0.32f), cy + sin(valAng) * (r * 0.32f),
                  cx + cos(valAng) * (r - 4.5f), cy + sin(valAng) * (r - 4.5f), 2.0f, colTextBright);

    drawTxt(cropped, dirty, scale, label, cx, cy - r - 8.0f, 10.5f, colTextMuted,
            HorizontalAlignment.center, VerticalAlignment.baseline);
    drawTxt(cropped, dirty, scale, valueText, cx, cy + r + 15.0f, 11.0f, colTextBright,
            HorizontalAlignment.center, VerticalAlignment.baseline);
  }
  private void drawTxt(ImageRef!RGBA cropped, box2i dirty, float scale, const(char)[] text,
                       float lx, float ly, float sizePx, RGBA col,
                       HorizontalAlignment hAlign, VerticalAlignment vAlign = VerticalAlignment.center) {
    if (_font is null || text.length == 0) return;
    float scaledPx = snapF(((sizePx < 10.0f) ? 10.0f : sizePx) * scale);
    if (scaledPx < 8.5f) scaledPx = 8.5f;
    cropped.fillText(_font, text, scaledPx, 0.25f * scale, col,
                     snapF(lx * scale - cast(float) dirty.min.x),
                     snapF(ly * scale - cast(float) dirty.min.y), hAlign, vAlign);
  }
  private void drawTxtFit(ImageRef!RGBA cropped, box2i dirty, float scale, const(char)[] text,
                          float lx, float ly, float maxW, float sizePx, RGBA col, HorizontalAlignment hAlign) {
    if (_font is null || text.length == 0) return;
    float scaledPx = snapF(((sizePx < 10.0f) ? 10.0f : sizePx) * scale);
    if (scaledPx < 8.5f) scaledPx = 8.5f;
    const float lsp = 0.25f * scale;
    const float maxPhys = maxW * scale;
    if (maxPhys > 4.0f) {
      const box2i b = _font.measureText(text, scaledPx, lsp);
      if (b.width > maxPhys && b.width > 0) {
        scaledPx = snapF(scaledPx * (maxPhys / cast(float) b.width));
        if (scaledPx < 8.0f) scaledPx = 8.0f;
      }
    }
    cropped.fillText(_font, text, scaledPx, lsp, col,
                     snapF(lx * scale - cast(float) dirty.min.x),
                     snapF(ly * scale - cast(float) dirty.min.y), hAlign, VerticalAlignment.center);
  }

  private bool getBoolParam(int idx, bool fb) const {
    if (idx < 0 || idx >= cast(int) _params.length) return fb;
    if (auto p = cast(BoolParameter) _params[idx]) return p.valueAtomic();
    return fb;
  }
  private int getIntParam(int idx, int fb) const {
    if (idx < 0 || idx >= cast(int) _params.length) return fb;
    if (auto p = cast(IntegerParameter) _params[idx]) return p.valueAtomic();
    return fb;
  }
  private float getFloatParam(int idx, float fb) const {
    if (idx < 0 || idx >= cast(int) _params.length) return fb;
    if (auto p = cast(FloatParameter) _params[idx]) return p.valueAtomic();
    return fb;
  }
  private double getNormParam(int idx) {
    if (idx < 0 || idx >= cast(int) _params.length) return 0.0;
    return _params[idx].getNormalized();
  }
  private void toggleBool(int idx) {
    setBoolParam(idx, !getBoolParam(idx, false));
  }
  private void setBoolParam(int idx, bool v) {
    if (idx < 0 || idx >= cast(int) _params.length) return;
    if (auto p = cast(BoolParameter) _params[idx]) {
      if (_hasClient) { p.beginParamEdit(); p.setFromGUI(v); p.endParamEdit(); }
      else p.setFromHost(v ? 1.0 : 0.0);
    }
  }
  private void setIntParam(int idx, int v) {
    if (idx < 0 || idx >= cast(int) _params.length) return;
    if (auto p = cast(IntegerParameter) _params[idx]) {
      if (v < p.minValue()) v = p.minValue();
      if (v > p.maxValue()) v = p.maxValue();
      if (_hasClient) { p.beginParamEdit(); p.setFromGUI(v); p.endParamEdit(); }
      else {
        const int span = p.maxValue() - p.minValue();
        p.setFromHost((span > 0) ? (cast(double)(v - p.minValue()) / cast(double) span) : 0.0);
      }
    }
  }
  private void setNormParam(int idx, double norm) {
    if (idx < 0 || idx >= cast(int) _params.length) return;
    if (norm < 0.0) norm = 0.0; if (norm > 1.0) norm = 1.0;
    auto p = _params[idx];
    if (_hasClient) {
      if (auto fp = cast(FloatParameter) p) { fp.beginParamEdit(); fp.setFromGUINormalized(norm); fp.endParamEdit(); return; }
      if (auto ip = cast(IntegerParameter) p) { ip.beginParamEdit(); ip.setFromGUINormalized(norm); ip.endParamEdit(); return; }
      if (auto bp = cast(BoolParameter) p) { bp.beginParamEdit(); bp.setFromGUI(norm >= 0.5); bp.endParamEdit(); return; }
    }
    p.setFromHost(norm);
  }

  private static const(char)[] fmtPct(float v, ref char[24] b) {
    const int n = snprintf(b.ptr, b.length, "%.0f%%", cast(double) v);
    return (n > 0) ? b[0 .. n] : "0%";
  }
  private static const(char)[] fmtHz(float v, ref char[24] b) {
    const int n = snprintf(b.ptr, b.length, "%.0f Hz", cast(double) v);
    return (n > 0) ? b[0 .. n] : "60 Hz";
  }
  private static const(char)[] fmtHzNote(float v, ref char[16] nb, ref char[24] b) {
    const auto note = formatNoteFromFreq(v, nb);
    const int n = snprintf(b.ptr, b.length, "%.0fHz %.*s", cast(double) v, cast(int) note.length, note.ptr);
    return (n > 0) ? b[0 .. n] : "45Hz";
  }
  private static const(char)[] fmtMs(float v, ref char[24] b) {
    const int n = snprintf(b.ptr, b.length, "%.0f ms", cast(double) v);
    return (n > 0) ? b[0 .. n] : "100 ms";
  }
  private static const(char)[] fmtDb1(float v, ref char[24] b) {
    const int n = snprintf(b.ptr, b.length, "%+.1f dB", cast(double) v);
    return (n > 0) ? b[0 .. n] : "0.0 dB";
  }

private:
  enum DragMode { none, param, subNode, harmNode }
  enum int SPEC_BINS = 96;

  BassyClient _client;
  Parameter[] _params;
  bool _hasClient = false;
  Font _font;
  Font _logoFont;
  BassyCanvasOverlay _overlay;
  UIWindowResizer _resizer;

  PopupMenu _openMenu = PopupMenu.none;
  DragMode _dragMode = DragMode.none;
  int _dragParamIdx = -1;
  double _dragStartNorm = 0.0;
  float _dragStartY = 0.0f;

  float _subNodeX = 180.0f, _subNodeY = 160.0f;
  float _harmNodeX = 280.0f, _harmNodeY = 180.0f;
  float _hoverX = -100.0f, _hoverY = -100.0f;
  float _renderScale = 1.0f;
  double _animTime = 0.0;

  float[SPEC_BINS] _preSpec = 0.0f;
  float[SPEC_BINS] _postSpec = 0.0f;
  float _dispOutL = 0.0f, _dispOutR = 0.0f;
  float _holdOutL = 0.0f, _holdOutR = 0.0f;
  float _dispHarm = 0.0f, _dispSub = 0.0f;
}

// =============================================================================
// Offscreen GUI Unit Test + Preview Capture (`KDR_BASSY_DUMP_PREVIEW`)
// =============================================================================

unittest {
  import dplug.client : TimeInfo;
  import core.stdc.stdlib : getenv;
  import core.stdc.stdio : fopen, fwrite, fclose, fprintf;

  auto client = new BassyClient();
  client.reset(48000.0, 256, 2, 2);
  client.applyFactoryPreset(2); // "808 Resonant Sub" showcase!
  auto gui = mallocNew!BassyGUI(client, client.params());
  scope(exit) destroyFree(gui);

  // Pump a rich 68 Hz bass + kick pulse through BassyClient so Pre/Post FFT & meters come alive!
  float[256] inL, inR, outL, outR;
  const(float)*[2] inPtrs = [inL.ptr, inR.ptr];
  float*[2] outPtrs = [outL.ptr, outR.ptr];
  TimeInfo ti; ti.tempo = 128.0;

  gui.testResize(DEFAULT_WIDTH, DEFAULT_HEIGHT);
  foreach (blk; 0 .. 24) {
    foreach (i; 0 .. 256) {
      const float t = cast(float)(blk * 256 + i) / 48000.0f;
      const float s = 0.42f * sin(2.0f * PI_F * 68.0f * t) + 0.16f * sin(2.0f * PI_F * 136.0f * t);
      inL[i] = s;
      inR[i] = s;
    }
    client.processAudio(inPtrs[], outPtrs[], 256, ti);
    gui.testAnimate(0.02, cast(double) blk * 0.02);
  }

  gui.testDraw();
  assert(gui.testFramebuffer().w == DEFAULT_WIDTH && gui.testFramebuffer().h == DEFAULT_HEIGHT);

  if (auto dumpDir = getenv("KDR_BASSY_DUMP_PREVIEW")) {
    char[256] path;
    snprintf(path.ptr, path.length, "%s/bassy_main.ppm", dumpDir);
    if (auto f = fopen(path.ptr, "wb")) {
      auto fb = gui.testFramebuffer();
      fprintf(f, "P6\n%d %d\n255\n", fb.w, fb.h);
      foreach (y; 0 .. fb.h) {
        auto row = fb.scanline(y);
        foreach (x; 0 .. fb.w) {
          ubyte[3] rgb = [row[x].r, row[x].g, row[x].b];
          fwrite(rgb.ptr, 1, 3, f);
        }
      }
      fclose(f);
    }
  }
}
