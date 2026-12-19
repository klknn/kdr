/**
 * ScopeGUI: Single-Screen All-in-One Audio Metering & Analysis Suite UI for kdr-scope.
 *
 * Displays all 5 mastering analyzers simultaneously on one dark retro-green CRT screen:
 * - Top-Left:    3D Spectrogram Waterfall (Frequency x Time x Amplitude)
 * - Top-Right:   High-Resolution Spectrum Analyzer (128-bin log FFT + Peak Hold)
 * - Mid-Left:    Sound Field Polar Vectorscope + Phase Correlation (-1..+1) + Balance
 * - Mid-Right:   Levels & ITU-R BS.1770 Loudness (L/R Peak+RMS, Integrated/Short/Mom/LRA/TP, I/S/M bars)
 * - Bottom-Full: Scrolling Loudness History Graph (Momentary / Short-Term / Integrated vs Target)
 *
 * 100% @nogc nothrow.
 *
 * Copyright: kdr 2026.
 * License: Boost License 1.0.
 */
module kdr.scope_.gui;

import core.atomic : atomicLoad;
import core.stdc.stdio : snprintf;
import std.math : cos, sin, exp, log, log10, pow, fabs, sqrt, PI;

import dplug.core.nogc : mallocNew, destroyFree;
import dplug.client.params : Parameter, BoolParameter, FloatParameter, IntegerParameter, IParameterListener;
import dplug.math.box : box2i, rectangle;
import dplug.graphics : ImageRef, RGBA, Font, HorizontalAlignment, VerticalAlignment, cropImageRef, toRef;
import dplug.canvas : Canvas;
import dplug.gui : GUIGraphics, UIElement, UIContext, flagRaw, flagAnimated, Click, MouseState,
  makeSizeConstraintsDiscrete;
import dplug.flatwidgets.windowresizer : UIWindowResizer;
version (unittest) import dplug.window.window : MouseButton, WindowPixelFormat;

import ui = kdr.ui;
import kdr.ui : clampF, clampI, inRect, drawThickLine;
import kdr.scope_.params;
import kdr.scope_.dsp : ScopeEngine, linToDb;
import kdr.scope_.client : ScopeClient;

private enum float PI_F = cast(float) PI;

private enum int BASE_WIDTH     = 960;
private enum int BASE_HEIGHT    = 600;
private enum int DEFAULT_WIDTH  = 960;
private enum int DEFAULT_HEIGHT = 600;

// Panel geometry (960 x 600)
private enum float HDR_H   = 42.0f;

private enum float R1_Y    = 48.0f;
private enum float R1_H    = 204.0f;
private enum float L_X     = 12.0f;
private enum float L_W     = 362.0f;
private enum float R_X     = 382.0f;
private enum float R_W     = 566.0f;

private enum float R2_Y    = 260.0f;
private enum float R2_H    = 216.0f;

private enum float R3_Y    = 484.0f;
private enum float R3_H    = 104.0f;
private enum float R3_W    = 936.0f;

// Retro-green dark metering suite palette (unified with kdr-maximizer)
private enum RGBA colBevelDark   = RGBA(  8,  14,  10, 245);
private enum RGBA colCrtBg       = RGBA(  5,  15,   9, 255);
private enum RGBA colCrtBorder   = RGBA( 38,  88,  54, 215);
private enum RGBA colCrtGrid     = RGBA( 16,  50,  28, 195);
private enum RGBA colCrtGridMaj  = RGBA( 32,  90,  50, 225);
private enum RGBA colLcdBg       = RGBA(  7,  20,  12, 255);
private enum RGBA colLcdText     = RGBA(140, 255, 168, 255);
private enum RGBA colTextBright  = RGBA(226, 250, 232, 255);
private enum RGBA colTextMuted   = RGBA(148, 182, 158, 255);
private enum RGBA colTextDim     = RGBA( 86, 120,  96, 255);
private enum RGBA colPhosGreen   = RGBA( 60, 248, 116, 255);
private enum RGBA colPhosCyan    = RGBA( 54, 232, 196, 255);
private enum RGBA colPhosHot     = RGBA(214, 255, 224, 255);
private enum RGBA colAmber       = RGBA(255, 202,  62, 255);
private enum RGBA colClipRed     = RGBA(255,  72,  66, 255);

@nogc nothrow {
  private float pReadFloat(Parameter p) {
    if (auto fp = cast(FloatParameter) p) return fp.valueAtomic();
    return 0.0f;
  }
  private int pReadInt(Parameter p) {
    if (auto ip = cast(IntegerParameter) p) return ip.valueAtomic();
    return 0;
  }
  private bool pReadBool(Parameter p) {
    if (auto bp = cast(BoolParameter) p) return bp.valueAtomic();
    return false;
  }
  private void pWriteFloat(Parameter p, float v, bool hasClient) {
    if (auto fp = cast(FloatParameter) p) {
      if (hasClient) { fp.beginParamEdit(); fp.setFromGUI(v); fp.endParamEdit(); }
      else fp.setFromHost(fp.toNormalized(v));
    }
  }
  private void pWriteInt(Parameter p, int v, bool hasClient) {
    if (auto ip = cast(IntegerParameter) p) {
      if (hasClient) { ip.beginParamEdit(); ip.setFromGUI(v); ip.endParamEdit(); }
      else {
        const int span = ip.maxValue() - ip.minValue();
        ip.setFromHost((span > 0) ? (cast(double)(v - ip.minValue()) / cast(double) span) : 0.0);
      }
    }
  }
  private void pWriteBool(Parameter p, bool v, bool hasClient) {
    if (auto bp = cast(BoolParameter) p) {
      if (hasClient) { bp.beginParamEdit(); bp.setFromGUI(v); bp.endParamEdit(); }
      else bp.setFromHost(v ? 1.0 : 0.0);
    }
  }
}

private class ScopeCanvasOverlay : UIElement {
public:
  @nogc nothrow:

  this(UIContext context, ScopeGUI host) {
    super(context, flagRaw | flagAnimated);
    _host = host;
  }

  override Click onMouseClick(int x, int y, int button, bool isDoubleClick, MouseState mstate) {
    return _host.handleMouseClick(_host.toLogicalX(x), _host.toLogicalY(y), button);
  }
  override void onMouseMove(int x, int y, int dx, int dy, MouseState mstate) {
    _host.handleMouseMove(_host.toLogicalX(x), _host.toLogicalY(y));
  }
  override void onMouseExit() {
    _host.handleMouseExit();
  }
  override void onAnimate(double dt, double time) {
    _host.handleAnimate(dt, time);
    setDirtyWhole();
  }
  override void onDrawRaw(ImageRef!RGBA rawMap, box2i[] dirtyRects) {
    _host.drawRawOverlay(rawMap, dirtyRects, _canvas);
  }

private:
  ScopeGUI _host;
  Canvas _canvas;
}

class ScopeGUI : GUIGraphics, IParameterListener {
public:
  @nogc nothrow:

  this(ScopeClient client, Parameter[] params) {
    static immutable float[5] scales = [0.75f, 0.85f, 1.0f, 1.25f, 1.5f];
    super(makeSizeConstraintsDiscrete(DEFAULT_WIDTH, DEFAULT_HEIGHT, scales[]), flagRaw | flagAnimated);
    _client = client;
    _params = params;
    _font = mallocNew!Font(cast(ubyte[]) import("Inter-Medium.ttf"));

    _overlay = mallocNew!ScopeCanvasOverlay(context(), this);
    addChild(_overlay);
    _resizer = mallocNew!UIWindowResizer(context());
    addChild(_resizer);

    foreach (p; _params) {
      if (p !is null) p.addListener(this);
    }
  }

  ~this() {
    foreach (p; _params) {
      if (p !is null) p.removeListener(this);
    }
    if (_font !is null) { destroyFree(_font); _font = null; }
  }

  override void onParameterChanged(Parameter sender) { setDirtyWhole(); }
  override void onBeginParameterEdit(Parameter sender) {}
  override void onEndParameterEdit(Parameter sender) {}
  override void onBeginParameterHover(Parameter sender) {}
  override void onEndParameterHover(Parameter sender) {}

  override void reflow() {
    const box2i pos = position();
    const int w = pos.width;
    const int h = pos.height;
    _scale = (w > 0) ? (cast(float) w / cast(float) BASE_WIDTH) : 1.0f;
    _overlay.position = rectangle(0, 0, w, h);
    const int rz = clampI(cast(int)(16.0f * _scale), 12, 28);
    _resizer.position = rectangle(w - rz, h - rz, rz, rz);
  }

  private bool hasHost() {
    return (_client !is null && _client.hostCommand() !is null);
  }

  float toLogicalX(int x) const pure @safe { return (_scale > 0.0f) ? (cast(float) x / _scale) : cast(float) x; }
  float toLogicalY(int y) const pure @safe { return (_scale > 0.0f) ? (cast(float) y / _scale) : cast(float) y; }
  float currentScale() const pure @safe { return _scale; }

  // ===========================================================================
  // Mouse Interaction
  // ===========================================================================

  Click handleMouseClick(float lx, float ly, int button) {
    if (button != 1 && button != 0) return Click.unhandled;

    // Header: Preset prev / next
    if (inRect(lx, ly, 276.0f, 8.0f, 22.0f, 26.0f)) {
      if (_client !is null) {
        const int n = cast(int) scopePresets.length;
        _client.applyFactoryPreset((_client.currentPresetIdx + n - 1) % n);
        setDirtyWhole();
      }
      return Click.handled;
    }
    if (inRect(lx, ly, 476.0f, 8.0f, 22.0f, 26.0f)) {
      if (_client !is null) {
        const int n = cast(int) scopePresets.length;
        _client.applyFactoryPreset((_client.currentPresetIdx + 1) % n);
        setDirtyWhole();
      }
      return Click.handled;
    }

    // Quick Target LUFS buttons (-23 / -16 / -14 / -9)
    static immutable float[4] quickTargets = [-23.0f, -16.0f, -14.0f, -9.0f];
    foreach (i; 0 .. 4) {
      const float bx = 508.0f + cast(float) i * 38.0f;
      if (inRect(lx, ly, bx, 9.0f, 35.0f, 24.0f)) {
        pWriteFloat(_params[ScopeParam.targetLufs], quickTargets[i], hasHost());
        setDirtyWhole();
        return Click.handled;
      }
    }

    // PEAK HOLD toggle
    if (inRect(lx, ly, 670.0f, 9.0f, 52.0f, 24.0f)) {
      pWriteBool(_params[ScopeParam.peakHold], !pReadBool(_params[ScopeParam.peakHold]), hasHost());
      setDirtyWhole();
      return Click.handled;
    }

    // FFT SPEED cycle (FAST / MED / SLOW)
    if (inRect(lx, ly, 728.0f, 9.0f, 52.0f, 24.0f)) {
      const int nxt = (pReadInt(_params[ScopeParam.fftSpeed]) + 1) % 3;
      pWriteInt(_params[ScopeParam.fftSpeed], nxt, hasHost());
      setDirtyWhole();
      return Click.handled;
    }

    // FREEZE toggle
    if (inRect(lx, ly, 786.0f, 9.0f, 64.0f, 24.0f)) {
      pWriteBool(_params[ScopeParam.freeze], !pReadBool(_params[ScopeParam.freeze]), hasHost());
      setDirtyWhole();
      return Click.handled;
    }

    // RESET all meters & history
    if (inRect(lx, ly, 856.0f, 9.0f, 88.0f, 24.0f)) {
      if (_client !is null) _client.engine.resetMeters();
      _dispPkL = 0.0f; _dispPkR = 0.0f;
      _dispRmsL = 0.0f; _dispRmsR = 0.0f;
      _holdPkL = 0.0f; _holdPkR = 0.0f;
      setDirtyWhole();
      return Click.handled;
    }

    // 3D Spectrogram theme button (PHOS / THERM / CYBER)
    if (inRect(lx, ly, L_X + L_W - 110.0f, R1_Y + 3.0f, 50.0f, 16.0f)) {
      const int nxt = (pReadInt(_params[ScopeParam.theme3d]) + 1) % 3;
      pWriteInt(_params[ScopeParam.theme3d], nxt, hasHost());
      setDirtyWhole();
      return Click.handled;
    }

    // 3D Spectrogram angle button (top-right of 3D panel)
    if (inRect(lx, ly, L_X + L_W - 56.0f, R1_Y + 3.0f, 48.0f, 16.0f)) {
      const int nxt = (pReadInt(_params[ScopeParam.tilt3d]) + 1) % 3;
      pWriteInt(_params[ScopeParam.tilt3d], nxt, hasHost());
      setDirtyWhole();
      return Click.handled;
    }

    // Loudness History time-window zoom button (18s / 36s / 108s)
    if (inRect(lx, ly, L_X + R3_W - 278.0f, R3_Y + 3.0f, 46.0f, 16.0f)) {
      const int nxt = (pReadInt(_params[ScopeParam.histSpan]) + 1) % 3;
      pWriteInt(_params[ScopeParam.histSpan], nxt, hasHost());
      setDirtyWhole();
      return Click.handled;
    }

    // Clickable TP CEIL strip in Levels & Loudness (-0.1 / -0.3 / -1.0 / -2.0 dBTP)
    if (inRect(lx, ly, R_X + 276.0f, R2_Y + 184.0f, 134.0f, 18.0f)) {
      static immutable float[4] ceils = [-0.1f, -0.3f, -1.0f, -2.0f];
      const float cur = pReadFloat(_params[ScopeParam.truePeakCeil]);
      int idx = 0;
      foreach (i; 0 .. 4) {
        if (fabs(cur - ceils[i]) < 0.12f) { idx = (cast(int) i + 1) % 4; break; }
      }
      pWriteFloat(_params[ScopeParam.truePeakCeil], ceils[idx], hasHost());
      setDirtyWhole();
      return Click.handled;
    }

    // Spectrum Mode button (L+R / M/S / L/R)
    if (inRect(lx, ly, R_X + R_W - 108.0f, R1_Y + 3.0f, 48.0f, 16.0f)) {
      const int nxt = (pReadInt(_params[ScopeParam.specMode]) + 1) % 3;
      pWriteInt(_params[ScopeParam.specMode], nxt, hasHost());
      setDirtyWhole();
      return Click.handled;
    }

    // Spectrum Slope button (FLAT / +3dB / +4.5)
    if (inRect(lx, ly, R_X + R_W - 56.0f, R1_Y + 3.0f, 48.0f, 16.0f)) {
      const int nxt = (pReadInt(_params[ScopeParam.specSlope]) + 1) % 3;
      pWriteInt(_params[ScopeParam.specSlope], nxt, hasHost());
      setDirtyWhole();
      return Click.handled;
    }

    // Sound Field Mode button (POLAR / LISS / CORR)
    if (inRect(lx, ly, L_X + L_W - 60.0f, R2_Y + 3.0f, 52.0f, 16.0f)) {
      const int nxt = (pReadInt(_params[ScopeParam.fieldMode]) + 1) % 3;
      pWriteInt(_params[ScopeParam.fieldMode], nxt, hasHost());
      setDirtyWhole();
      return Click.handled;
    }

    // Clicking Peak readouts resets peak holds only
    if (inRect(lx, ly, R_X + 10.0f, R2_Y + 24.0f, 120.0f, 180.0f)) {
      if (_client !is null) _client.engine.resetPeakHoldOnly();
      _holdPkL = 0.0f; _holdPkR = 0.0f;
      setDirtyWhole();
      return Click.handled;
    }

    return Click.unhandled;
  }

  void handleMouseMove(float lx, float ly) {
    _hoverX = lx;
    _hoverY = ly;
  }

  void handleMouseExit() {
    _hoverX = -1000.0f;
    _hoverY = -1000.0f;
  }

  // ===========================================================================
  // Animation & Meter Ballistics
  // ===========================================================================

  void handleAnimate(double dt, double time) {
    if (_client is null) return;
    if (pReadBool(_params[ScopeParam.freeze])) return;

    const float decay = exp(-cast(float) dt * 12.0f);
    const float holdDecay = exp(-cast(float) dt * 1.8f);

    const float pkL  = atomicLoad(_client.engine.peakL);
    const float pkR  = atomicLoad(_client.engine.peakR);
    const float rmsL = atomicLoad(_client.engine.rmsL);
    const float rmsR = atomicLoad(_client.engine.rmsR);

    _dispPkL  = (pkL  > _dispPkL)  ? pkL  : (_dispPkL  * decay + pkL  * (1.0f - decay));
    _dispPkR  = (pkR  > _dispPkR)  ? pkR  : (_dispPkR  * decay + pkR  * (1.0f - decay));
    _dispRmsL = (rmsL > _dispRmsL) ? rmsL : (_dispRmsL * decay + rmsL * (1.0f - decay));
    _dispRmsR = (rmsR > _dispRmsR) ? rmsR : (_dispRmsR * decay + rmsR * (1.0f - decay));

    if (_dispPkL > _holdPkL) _holdPkL = _dispPkL;
    else _holdPkL = _holdPkL * holdDecay + _dispPkL * (1.0f - holdDecay);

    if (_dispPkR > _holdPkR) _holdPkR = _dispPkR;
    else _holdPkR = _holdPkR * holdDecay + _dispPkR * (1.0f - holdDecay);
  }

  // ===========================================================================
  // Drawing Primitives
  // ===========================================================================

  private static RGBA lerpCol(RGBA a, RGBA b, float t) pure @safe {
    const float u = clampF(t, 0.0f, 1.0f);
    return RGBA(
      cast(ubyte)(cast(float) a.r + (cast(float) b.r - cast(float) a.r) * u),
      cast(ubyte)(cast(float) a.g + (cast(float) b.g - cast(float) a.g) * u),
      cast(ubyte)(cast(float) a.b + (cast(float) b.b - cast(float) a.b) * u),
      cast(ubyte)(cast(float) a.a + (cast(float) b.a - cast(float) a.a) * u)
    );
  }

  private void drawBevelBox(ref Canvas c, float x, float y, float w, float h, RGBA fill, float rad, bool recessed) {
    ui.pathRoundedRect(c, x, y, w, h, rad);
    c.fillStyle = fill;
    c.fill();
    const RGBA topCol = recessed ? colBevelDark : RGBA(116, 152, 128, 175);
    const RGBA botCol = recessed ? RGBA(74, 114, 86, 165) : colBevelDark;
    ui.drawHLine(c, x + rad, x + w - rad, y, topCol, _scale);
    ui.drawVLine(c, x, y + rad, y + h - rad, topCol, _scale);
    ui.drawHLine(c, x + rad, x + w - rad, y + h - 1.0f, botCol, _scale);
    ui.drawVLine(c, x + w - 1.0f, y + rad, y + h - rad, botCol, _scale);
  }

  private void drawCgButton(ref Canvas c, float x, float y, float w, float h, float rad,
                            RGBA midCol, bool lit, RGBA glowCol) {
    ui.pathRoundedRect(c, x + 1.2f, y + 1.8f, w, h, rad);
    c.fillStyle = RGBA(2, 6, 4, 175);
    c.fill();

    const RGBA rim = lit ? lerpCol(glowCol, RGBA(210, 255, 224, 255), 0.25f)
                         : RGBA(104, 134, 114, 185);
    ui.pathRoundedRect(c, x, y, w, h, rad);
    c.fillStyle = rim;
    c.fill();

    const float ix = x + 1.2f, iy = y + 1.2f, iw = w - 2.4f, ih = h - 2.4f;
    const float ir = (rad > 1.2f) ? (rad - 1.0f) : 1.0f;
    ui.pathRoundedRect(c, ix, iy, iw, ih, ir);
    c.fillStyle = lit ? lerpCol(midCol, glowCol, 0.28f) : lerpCol(midCol, RGBA(12, 20, 15, 255), 0.45f);
    c.fill();

    ui.pathRoundedRect(c, ix + 1.5f, iy + 1.2f, iw - 3.0f, ih * 0.42f, ir * 0.6f);
    c.fillStyle = lit ? RGBA(glowCol.r, glowCol.g, glowCol.b, 58) : RGBA(220, 248, 228, 42);
    c.fill();
  }

  private void pathHex(ref Canvas c, float cx, float cy, float r) {
    c.beginPath();
    foreach (k; 0 .. 6) {
      const float a = -PI_F * 0.5f + cast(float) k * (PI_F / 3.0f);
      const float px = cx + cos(a) * r;
      const float py = cy + sin(a) * r;
      if (k == 0) c.moveTo(px, py);
      else        c.lineTo(px, py);
    }
    c.closePath();
  }

  private void strokeHex(ref Canvas c, float cx, float cy, float r, float w, RGBA col) {
    foreach (k; 0 .. 6) {
      const float a0 = -PI_F * 0.5f + cast(float) k * (PI_F / 3.0f);
      const float a1 = -PI_F * 0.5f + cast(float)((k + 1) % 6) * (PI_F / 3.0f);
      drawThickLine(c, cx + cos(a0) * r, cy + sin(a0) * r,
                       cx + cos(a1) * r, cy + sin(a1) * r, w, col);
    }
  }

  private void drawPanelFrame(ref Canvas c, ImageRef!RGBA cropped, box2i dirty,
                              float x, float y, float w, float h, string title) {
    // Dark CRT panel bay with sleek emerald header bar
    drawBevelBox(c, x, y, w, h, colCrtBg, 4.0f, true);
    ui.pathRoundedRect(c, x + 1.0f, y + 1.0f, w - 2.0f, 19.0f, 3.0f);
    c.fillStyle = RGBA(14, 34, 21, 235);
    c.fill();
    ui.drawHLine(c, x + 2.0f, x + w - 2.0f, y + 20.0f, colCrtBorder, _scale);
    ui.drawTxt(_font, cropped, dirty, _scale, title, x + 9.0f, y + 10.5f, 8.8f, colLcdText, HorizontalAlignment.left);
  }

  // ===========================================================================
  // Main Render Pipeline
  // ===========================================================================

  void drawRawOverlay(ImageRef!RGBA rawMap, box2i[] dirtyRects, ref Canvas c) {
    if (dirtyRects.length == 0) return;

    foreach (dirty; dirtyRects) {
      if (dirty.empty()) continue;
      ImageRef!RGBA cropped = rawMap.cropImageRef(dirty);
      c.initialize(cropped);
      c.save();
      c.translate(-cast(float) dirty.min.x, -cast(float) dirty.min.y);
      c.scale(_scale, _scale);

      drawChassis(c);
      drawHeader(c, cropped, dirty);
      draw3dSpectrogram(c, cropped, dirty);
      drawSpectrumAnalyzer(c, cropped, dirty);
      drawSoundField(c, cropped, dirty);
      drawLevelsAndLoudness(c, cropped, dirty);
      drawLoudnessHistory(c, cropped, dirty);

      c.restore();
    }
  }

  private void drawChassis(ref Canvas c) {
    // Brushed gunmetal-olive chassis matching kdr-maximizer
    enum int STRIPS = 16;
    const float sh = cast(float) BASE_HEIGHT / cast(float) STRIPS;
    foreach (s; 0 .. STRIPS) {
      const float t = cast(float) s / cast(float)(STRIPS - 1);
      const float sheen = 0.5f + 0.5f * sin(t * PI_F * 1.15f);
      c.fillStyle = lerpCol(RGBA(18, 25, 20, 255), RGBA(34, 46, 38, 255), sheen * 0.72f);
      c.fillRect(0, cast(float) s * sh, BASE_WIDTH, sh + 1.0f);
    }
    for (float y = 2.0f; y < BASE_HEIGHT; y += 3.0f) {
      ui.drawHLine(c, 0, BASE_WIDTH, y, RGBA(10, 16, 12, 38), _scale);
    }
    ui.drawHLine(c, 0, BASE_WIDTH, 0, RGBA(120, 156, 132, 185), _scale);
    ui.drawHLine(c, 0, BASE_WIDTH, BASE_HEIGHT - 1.5f, colBevelDark, _scale);
  }

  private void drawHeader(ref Canvas c, ImageRef!RGBA cropped, box2i dirty) {
    // Top rail
    c.fillStyle = RGBA(22, 32, 26, 255);
    c.fillRect(0, 0, BASE_WIDTH, HDR_H);
    ui.drawHLine(c, 0, BASE_WIDTH, HDR_H - 1.0f, colBevelDark, _scale);
    ui.drawHLine(c, 0, BASE_WIDTH, HDR_H, RGBA(96, 134, 108, 120), _scale);

    const bool frozen = pReadBool(_params[ScopeParam.freeze]);

    // Left: Split-Pill Hex-Core Logo (same balanced emerald aesthetic as kdr-maximizer)
    {
      const float lx = 12.0f, ly = 4.0f, lw = 254.0f, lh = 34.0f;
      const float rad = lh * 0.5f;
      const RGBA accent = frozen ? colAmber : colPhosGreen;

      ui.pathRoundedRect(c, lx + 1.4f, ly + 2.0f, lw, lh, rad);
      c.fillStyle = RGBA(2, 6, 4, 185);
      c.fill();

      ui.pathRoundedRect(c, lx, ly, lw, lh, rad);
      c.fillStyle = frozen ? RGBA(184, 136, 44, 195) : RGBA(48, 168, 92, 185);
      c.fill();
      ui.pathRoundedRect(c, lx + 1.1f, ly + 1.1f, lw - 2.2f, lh - 2.2f, rad - 1.1f);
      c.fillStyle = RGBA(9, 22, 14, 250);
      c.fill();

      const float ix = lx + 1.8f, iy = ly + 1.8f, iw = lw - 3.6f, ih = lh - 3.6f;
      const float irad = ih * 0.5f;
      ui.pathRoundedRect(c, ix, iy, iw, ih, irad);
      c.fillStyle = frozen ? RGBA(84, 62, 18, 255) : RGBA(16, 80, 42, 255);
      c.fill();
      ui.pathRoundedRect(c, ix + 0.5f, iy + 0.4f, iw - 1.0f, ih * 0.74f, irad * 0.74f);
      c.fillStyle = frozen ? RGBA(116, 88, 24, 255) : RGBA(28, 116, 62, 255);
      c.fill();
      ui.pathRoundedRect(c, ix + 2.0f, iy + 0.7f, iw - 4.0f, ih * 0.46f, irad * 0.46f);
      c.fillStyle = frozen ? RGBA(154, 118, 34, 255) : RGBA(50, 158, 90, 255);
      c.fill();
      ui.pathRoundedRect(c, ix + 10.0f, iy + 1.6f, iw - 20.0f, ih * 0.34f, ih * 0.17f);
      c.fillStyle = RGBA(224, 255, 234, 56);
      c.fill();

      // Dark circular hex bay
      const float hx = lx + 20.0f, hy = ly + lh * 0.5f;
      ui.fillCircle(c, hx, hy, 15.5f, RGBA(6, 16, 10, 252), _scale);
      ui.strokeCircle(c, hx, hy, 15.2f, RGBA(104, 208, 138, 165), 1.1f, _scale);
      pathHex(c, hx, hy, 10.2f);
      c.fillStyle = RGBA(6, 18, 11, 245);
      c.fill();
      strokeHex(c, hx, hy, 10.4f, 1.7f, accent);
      strokeHex(c, hx, hy, 7.0f,  1.1f, lerpCol(accent, RGBA(190, 255, 214, 255), 0.45f));
      ui.fillCircle(c, hx, hy, 2.3f, RGBA(230, 255, 238, 255), _scale);

      ui.drawTxt(_font, cropped, dirty, _scale, "KDR SCOPE",
                 lx + 46.0f, ly + 13.8f, 14.8f, RGBA(4, 18, 9, 235), HorizontalAlignment.left);
      ui.drawTxt(_font, cropped, dirty, _scale, "KDR SCOPE",
                 lx + 45.0f, ly + 12.8f, 14.8f, RGBA(246, 255, 249, 255), HorizontalAlignment.left);
      ui.drawTxt(_font, cropped, dirty, _scale, "ALL-IN-ONE METERING SUITE",
                 lx + 46.2f, ly + 26.2f, 7.8f, RGBA(4, 18, 9, 200), HorizontalAlignment.left);
      ui.drawTxt(_font, cropped, dirty, _scale, "ALL-IN-ONE METERING SUITE",
                 lx + 45.6f, ly + 25.6f, 7.8f, RGBA(220, 255, 232, 245), HorizontalAlignment.left);
    }

    // Center: Preset selector
    drawCgButton(c, 276.0f, 8.0f, 22.0f, 26.0f, 4.0f, RGBA(46, 62, 52, 255), false, colPhosGreen);
    ui.drawTxt(_font, cropped, dirty, _scale, "<", 287.0f, 21.0f, 11.0f, colPhosHot, HorizontalAlignment.center);

    drawBevelBox(c, 300.0f, 8.0f, 174.0f, 26.0f, colLcdBg, 3.0f, true);
    const int pIdx = (_client !is null) ? clampI(_client.currentPresetIdx, 0, cast(int) scopePresets.length - 1) : 0;
    ui.drawTxtFit(_font, cropped, dirty, _scale, scopePresets[pIdx].name,
                  387.0f, 21.0f, 164.0f, 10.2f, colLcdText, HorizontalAlignment.center);

    drawCgButton(c, 476.0f, 8.0f, 22.0f, 26.0f, 4.0f, RGBA(46, 62, 52, 255), false, colPhosGreen);
    ui.drawTxt(_font, cropped, dirty, _scale, ">", 487.0f, 21.0f, 11.0f, colPhosHot, HorizontalAlignment.center);

    // Quick LUFS Target buttons (-23 / -16 / -14 / -9)
    const float tgt = pReadFloat(_params[ScopeParam.targetLufs]);
    static immutable float[4] quickTargets = [-23.0f, -16.0f, -14.0f, -9.0f];
    static immutable string[4] quickLabels = ["-23", "-16", "-14", "-9"];
    foreach (i; 0 .. 4) {
      const float bx = 508.0f + cast(float) i * 38.0f;
      const bool on = fabs(tgt - quickTargets[i]) < 0.6f;
      drawCgButton(c, bx, 9.0f, 35.0f, 24.0f, 4.0f,
                   on ? RGBA(22, 92, 48, 255) : RGBA(42, 56, 48, 255), on, colPhosGreen);
      ui.drawTxt(_font, cropped, dirty, _scale, quickLabels[i],
                 bx + 17.5f, 21.2f, 8.6f, on ? colPhosHot : colTextBright, HorizontalAlignment.center);
    }

    // PEAK HOLD
    const bool pkOn = pReadBool(_params[ScopeParam.peakHold]);
    drawCgButton(c, 670.0f, 9.0f, 52.0f, 24.0f, 4.0f,
                 pkOn ? RGBA(22, 92, 48, 255) : RGBA(42, 56, 48, 255), pkOn, colPhosGreen);
    ui.drawTxt(_font, cropped, dirty, _scale, "PEAK", 696.0f, 21.2f, 8.4f,
               pkOn ? colPhosHot : colTextMuted, HorizontalAlignment.center);

    // FFT SPEED
    const int spd = clampI(pReadInt(_params[ScopeParam.fftSpeed]), 0, 2);
    drawCgButton(c, 728.0f, 9.0f, 52.0f, 24.0f, 4.0f, RGBA(42, 56, 48, 255), false, colPhosGreen);
    ui.drawTxt(_font, cropped, dirty, _scale, fftSpeedNames[spd], 754.0f, 21.2f, 8.4f,
               colLcdText, HorizontalAlignment.center);

    // FREEZE
    drawCgButton(c, 786.0f, 9.0f, 64.0f, 24.0f, 4.0f,
                 frozen ? RGBA(126, 86, 20, 255) : RGBA(42, 56, 48, 255), frozen, colAmber);
    ui.drawTxt(_font, cropped, dirty, _scale, frozen ? "FROZEN" : "FREEZE", 818.0f, 21.2f, 8.4f,
               frozen ? RGBA(255, 244, 198, 255) : colTextBright, HorizontalAlignment.center);

    // RESET
    drawCgButton(c, 856.0f, 9.0f, 88.0f, 24.0f, 4.0f, RGBA(46, 60, 52, 255), false, colPhosGreen);
    ui.drawTxt(_font, cropped, dirty, _scale, "RESET ALL", 900.0f, 21.2f, 8.4f,
               colTextBright, HorizontalAlignment.center);
  }

  // ===========================================================================
  // Panel 1 (Top-Left): 3D Spectrogram Waterfall
  // ===========================================================================

  private void draw3dSpectrogram(ref Canvas c, ImageRef!RGBA cropped, box2i dirty) {
    drawPanelFrame(c, cropped, dirty, L_X, R1_Y, L_W, R1_H, "SPECTROGRAM  //  3D WATERFALL");

    const int theme = clampI(pReadInt(_params[ScopeParam.theme3d]), 0, 2);
    const int tilt  = clampI(pReadInt(_params[ScopeParam.tilt3d]),  0, 2);

    drawCgButton(c, L_X + L_W - 110.0f, R1_Y + 3.0f, 50.0f, 15.0f, 3.0f,
                 (theme != 0) ? RGBA(24, 68, 52, 255) : RGBA(30, 50, 38, 255), theme != 0,
                 (theme == 1) ? colAmber : ((theme == 2) ? colPhosCyan : colPhosGreen));
    ui.drawTxt(_font, cropped, dirty, _scale, theme3dNames[theme], L_X + L_W - 85.0f, R1_Y + 10.6f, 7.4f,
               (theme == 1) ? colAmber : ((theme == 2) ? colPhosCyan : colLcdText), HorizontalAlignment.center);

    drawCgButton(c, L_X + L_W - 56.0f, R1_Y + 3.0f, 48.0f, 15.0f, 3.0f, RGBA(30, 50, 38, 255), false, colPhosGreen);
    ui.drawTxt(_font, cropped, dirty, _scale, tilt3dNames[tilt], L_X + L_W - 32.0f, R1_Y + 10.6f, 7.6f,
               colLcdText, HorizontalAlignment.center);

    const float gx = L_X + 10.0f;
    const float gy = R1_Y + 26.0f;
    const float gw = L_W - 20.0f;
    const float gh = R1_H - 36.0f;

    // Camera tilt presets (ISO / HIGH / LOW)
    const float backYOff  = (tilt == 0) ? 0.30f : ((tilt == 1) ? 0.18f : 0.42f);
    const float ampScale  = (tilt == 0) ? 0.46f : ((tilt == 1) ? 0.38f : 0.56f);
    const float perspMin  = (tilt == 0) ? 0.58f : ((tilt == 1) ? 0.66f : 0.52f);

    void proj3d(float u, float z, float hNorm, out float sx, out float sy) {
      const float persp = perspMin + (1.0f - perspMin) * z;
      const float cx = gx + gw * 0.50f;
      const float baseW = gw * 0.90f;
      sx = cx + (u - 0.5f) * baseW * persp;
      const float yBack  = gy + gh * backYOff;
      const float yFront = gy + gh * 0.88f;
      sy = yBack + (yFront - yBack) * z - hNorm * (gh * ampScale) * persp;
    }

    // Perspective floor grid
    foreach (k; 0 .. 5) {
      float x0, y0, x1, y1;
      const float u = cast(float) k / 4.0f;
      proj3d(u, 0.0f, 0.0f, x0, y0);
      proj3d(u, 1.0f, 0.0f, x1, y1);
      drawThickLine(c, x0, y0, x1, y1, 0.7f, colCrtGrid);
    }
    foreach (k; 0 .. 5) {
      float x0, y0, x1, y1;
      const float z = cast(float) k / 4.0f;
      proj3d(0.0f, z, 0.0f, x0, y0);
      proj3d(1.0f, z, 0.0f, x1, y1);
      drawThickLine(c, x0, y0, x1, y1, 0.7f, colCrtGrid);
    }

    if (_client !is null) {
      enum int T = ScopeEngine.SPEC3D_T;
      enum int B = ScopeEngine.SPEC3D_B;
      const int head = atomicLoad(_client.engine.spec3dHead);

      float[B][T] hGrid;
      foreach (t; 0 .. T) {
        const int sliceIdx = (head + t) % T;
        foreach (b; 0 .. B) {
          const float db = _client.engine.spec3dHist[sliceIdx][b];
          hGrid[t][b] = clampF((db + 72.0f) / 72.0f, 0.0f, 1.0f);
        }
      }

      foreach (t; 0 .. T - 1) {
        const float z0 = cast(float) t / cast(float)(T - 1);
        const float z1 = cast(float)(t + 1) / cast(float)(T - 1);
        const float depthFade = 0.40f + 0.60f * z1;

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

          const float hAvg = 0.25f * (h00 + h10 + h11 + h01);
          const float slope = clampF(0.5f + ((h00 + h10) - (h01 + h11)) * 2.4f, 0.0f, 1.0f);
          const float lit = clampF((0.20f + hAvg * 0.72f + slope * 0.32f) * depthFade, 0.0f, 1.0f);

          RGBA qCol;
          RGBA ridgeCol;
          if (theme == 1) {
            // THERM: deep emerald -> warm amber -> bright gold-red peaks
            qCol = (hAvg > 0.68f)
              ? lerpCol(RGBA(238, 178, 42, 245), RGBA(255, 108, 66, 255), (hAvg - 0.68f) / 0.32f)
              : lerpCol(RGBA(18, 38, 22, 238), RGBA(214, 178, 52, 245), lit);
            ridgeCol = (t == T - 2) ? RGBA(255, 226, 154, 255) : RGBA(255, 198, 86, cast(ubyte)(44 + 72 * z1));
          } else if (theme == 2) {
            // CYBER: deep ocean teal -> neon cyan -> ice white peaks
            qCol = (hAvg > 0.72f)
              ? lerpCol(RGBA(58, 224, 208, 245), RGBA(218, 255, 252, 255), (hAvg - 0.72f) / 0.28f)
              : lerpCol(RGBA(10, 34, 42, 238), RGBA(52, 212, 192, 245), lit);
            ridgeCol = (t == T - 2) ? RGBA(216, 255, 252, 255) : RGBA(110, 248, 236, cast(ubyte)(44 + 72 * z1));
          } else {
            // PHOS: classic retro phosphor green
            qCol = (hAvg > 0.74f)
              ? lerpCol(RGBA(136, 232, 92, 245), RGBA(238, 255, 200, 255), (hAvg - 0.74f) / 0.26f)
              : lerpCol(RGBA(14, 46, 20, 238), RGBA(126, 228, 96, 245), lit);
            ridgeCol = (t == T - 2) ? colPhosHot : RGBA(168, 255, 186, cast(ubyte)(44 + 72 * z1));
          }

          c.beginPath();
          c.moveTo(x00, y00); c.lineTo(x10, y10);
          c.lineTo(x11, y11); c.lineTo(x01, y01);
          c.closePath();
          c.fillStyle = qCol;
          c.fill();

          if ((t & 1) == 0 || t == T - 2) {
            drawThickLine(c, x01, y01, x11, y11, (t == T - 2) ? 1.3f : 0.7f, ridgeCol);
          }
        }
      }

      // Dark emerald front slab skirt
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
        c.fillStyle = RGBA(12, 42, 22, 238);
        c.fill();
      }
      float fx0, fy0, fx1, fy1;
      proj3d(0.0f, 1.0f, 0.0f, fx0, fy0);
      proj3d(1.0f, 1.0f, 0.0f, fx1, fy1);
      drawThickLine(c, fx0, fy0, fx1, fy1, 1.4f, colPhosGreen);
    }

    static immutable string[4] fLbls = ["50Hz", "250Hz", "2kHz", "16kHz"];
    foreach (i; 0 .. 4) {
      float lx, ly;
      proj3d(cast(float) i / 3.0f, 1.0f, 0.0f, lx, ly);
      ui.drawTxt(_font, cropped, dirty, _scale, fLbls[i], lx, ly + 10.0f, 7.8f, colTextMuted, HorizontalAlignment.center);
    }
  }

  // ===========================================================================
  // Panel 2 (Top-Right): High-Resolution Spectrum Analyzer
  // ===========================================================================

  private void drawSpectrumAnalyzer(ref Canvas c, ImageRef!RGBA cropped, box2i dirty) {
    drawPanelFrame(c, cropped, dirty, R_X, R1_Y, R_W, R1_H, "SPECTRUM ANALYZER  //  1024-PT LOG FFT");

    const int sMode  = clampI(pReadInt(_params[ScopeParam.specMode]),  0, 2);
    const int sSlope = clampI(pReadInt(_params[ScopeParam.specSlope]), 0, 2);

    // Top-right clickable mode & tilt slope badges
    drawCgButton(c, R_X + R_W - 108.0f, R1_Y + 3.0f, 48.0f, 15.0f, 3.0f,
                 (sMode != 0) ? RGBA(20, 82, 46, 255) : RGBA(30, 50, 38, 255), sMode != 0, colPhosGreen);
    ui.drawTxt(_font, cropped, dirty, _scale, specModeNames[sMode], R_X + R_W - 84.0f, R1_Y + 10.6f, 7.6f,
               (sMode != 0) ? colPhosHot : colLcdText, HorizontalAlignment.center);

    drawCgButton(c, R_X + R_W - 56.0f, R1_Y + 3.0f, 48.0f, 15.0f, 3.0f,
                 RGBA(30, 50, 38, 255), false, colPhosGreen);
    ui.drawTxt(_font, cropped, dirty, _scale, specSlopeNames[sSlope], R_X + R_W - 32.0f, R1_Y + 10.6f, 7.6f,
               colLcdText, HorizontalAlignment.center);

    const float gx = R_X + 12.0f;
    const float gy = R1_Y + 26.0f;
    const float gw = R_W - 44.0f;
    const float gh = R1_H - 46.0f;

    // dB horizontal grid (0, -18, -36, -54, -72, -90)
    static immutable string[6] dbLbls = ["0", "-18", "-36", "-54", "-72", "-90"];
    foreach (i; 0 .. 6) {
      const float ty = gy + (cast(float) i / 5.0f) * gh;
      ui.drawHLine(c, gx, gx + gw, ty, (i == 0 || i == 5) ? colCrtGridMaj : colCrtGrid, _scale);
      ui.drawTxt(_font, cropped, dirty, _scale, dbLbls[i], gx + gw + 16.0f, ty + 0.5f, 7.6f,
                 colTextDim, HorizontalAlignment.center);
    }

    // Log frequency vertical grid (30Hz..16kHz)
    static immutable float[9] fTicks = [30.0f, 60.0f, 125.0f, 250.0f, 500.0f, 1000.0f, 2000.0f, 4000.0f, 8000.0f];
    static immutable string[9] fLbls = ["30", "60", "125", "250", "500", "1k", "2k", "4k", "8k"];
    const float logSpan = log(20000.0f / 20.0f);
    foreach (i; 0 .. 9) {
      const float u = log(fTicks[i] / 20.0f) / logSpan;
      const float tx = gx + u * gw;
      ui.drawVLine(c, tx, gy, gy + gh, (i == 5) ? colCrtGridMaj : colCrtGrid, _scale);
      ui.drawTxt(_font, cropped, dirty, _scale, fLbls[i], tx, gy + gh + 10.0f, 7.6f,
                 colTextMuted, HorizontalAlignment.center);
    }
    ui.drawTxt(_font, cropped, dirty, _scale, "16k", gx + (log(16000.0f / 20.0f) / logSpan) * gw,
               gy + gh + 10.0f, 7.6f, colTextMuted, HorizontalAlignment.center);

    if (_client is null) return;

    enum int N = ScopeEngine.SPEC_BINS;
    const bool showPeak = pReadBool(_params[ScopeParam.peakHold]);
    const float slopeDbPerOct = (sSlope == 0) ? 0.0f : ((sSlope == 1) ? 3.0f : 4.5f);

    float tiltOffset(int idx) {
      if (slopeDbPerOct == 0.0f) return 0.0f;
      const float u = cast(float) idx / cast(float)(N - 1);
      const float freq = 20.0f * exp(u * logSpan);
      const float octFrom1k = log(freq / 1000.0f) / 0.6931472f;
      return octFrom1k * slopeDbPerOct;
    }

    float binToY(float db, int idx) {
      const float adj = clampF(db + tiltOffset(idx), -90.0f, 0.0f);
      return gy + (1.0f - (adj + 90.0f) / 90.0f) * gh;
    }

    if (sMode == 0) {
      // L+R Mono Sum with filled emerald area + Peak Hold
      c.beginPath();
      c.moveTo(gx, gy + gh);
      foreach (i; 0 .. N) {
        c.lineTo(gx + (cast(float) i / cast(float)(N - 1)) * gw, binToY(_client.engine.specDb[i], i));
      }
      c.lineTo(gx + gw, gy + gh);
      c.closePath();
      c.fillStyle = RGBA(42, 210, 98, 56);
      c.fill();

      if (showPeak) {
        float px0 = gx, py0 = gy + gh;
        foreach (i; 0 .. N) {
          const float x = gx + (cast(float) i / cast(float)(N - 1)) * gw;
          const float y = binToY(_client.engine.specPeakDb[i], i);
          if (i > 0) drawThickLine(c, px0, py0, x, y, 1.1f, RGBA(255, 202, 62, 165));
          px0 = x; py0 = y;
        }
      }

      float lx0 = gx, ly0 = gy + gh;
      foreach (i; 0 .. N) {
        const float x = gx + (cast(float) i / cast(float)(N - 1)) * gw;
        const float y = binToY(_client.engine.specDb[i], i);
        if (i > 0) drawThickLine(c, lx0, ly0, x, y, 1.75f, colPhosGreen);
        lx0 = x; ly0 = y;
      }
    } else if (sMode == 1) {
      // M/S Dual Overlay: Mid (emerald) + Side (cyan)
      c.beginPath();
      c.moveTo(gx, gy + gh);
      foreach (i; 0 .. N) {
        c.lineTo(gx + (cast(float) i / cast(float)(N - 1)) * gw, binToY(_client.engine.specMidDb[i], i));
      }
      c.lineTo(gx + gw, gy + gh);
      c.closePath();
      c.fillStyle = RGBA(42, 210, 98, 42);
      c.fill();

      c.beginPath();
      c.moveTo(gx, gy + gh);
      foreach (i; 0 .. N) {
        c.lineTo(gx + (cast(float) i / cast(float)(N - 1)) * gw, binToY(_client.engine.specSideDb[i], i));
      }
      c.lineTo(gx + gw, gy + gh);
      c.closePath();
      c.fillStyle = RGBA(44, 216, 188, 36);
      c.fill();

      float mx0 = gx, my0 = gy + gh, sx0 = gx, sy0 = gy + gh;
      foreach (i; 0 .. N) {
        const float x = gx + (cast(float) i / cast(float)(N - 1)) * gw;
        const float my = binToY(_client.engine.specMidDb[i], i);
        const float sy = binToY(_client.engine.specSideDb[i], i);
        if (i > 0) {
          drawThickLine(c, mx0, my0, x, my, 1.65f, colPhosGreen);
          drawThickLine(c, sx0, sy0, x, sy, 1.45f, colPhosCyan);
        }
        mx0 = x; my0 = my; sx0 = x; sy0 = sy;
      }
      ui.drawTxt(_font, cropped, dirty, _scale, "M", gx + 10.0f, gy + 10.0f, 8.0f, colPhosGreen, HorizontalAlignment.left);
      ui.drawTxt(_font, cropped, dirty, _scale, "S", gx + 24.0f, gy + 10.0f, 8.0f, colPhosCyan,  HorizontalAlignment.left);
    } else {
      // L/R Dual Overlay: Left (emerald) + Right (amber)
      float lx0 = gx, ly0 = gy + gh, rx0 = gx, ry0 = gy + gh;
      foreach (i; 0 .. N) {
        const float x = gx + (cast(float) i / cast(float)(N - 1)) * gw;
        const float ly = binToY(_client.engine.specLDb[i], i);
        const float ry = binToY(_client.engine.specRDb[i], i);
        if (i > 0) {
          drawThickLine(c, lx0, ly0, x, ly, 1.60f, colPhosGreen);
          drawThickLine(c, rx0, ry0, x, ry, 1.45f, colAmber);
        }
        lx0 = x; ly0 = ly; rx0 = x; ry0 = ry;
      }
      ui.drawTxt(_font, cropped, dirty, _scale, "L", gx + 10.0f, gy + 10.0f, 8.0f, colPhosGreen, HorizontalAlignment.left);
      ui.drawTxt(_font, cropped, dirty, _scale, "R", gx + 22.0f, gy + 10.0f, 8.0f, colAmber,     HorizontalAlignment.left);
    }

    // Hover crosshair + live Hz / Musical Note / dB HUD!
    if (inRect(_hoverX, _hoverY, gx, gy, gw, gh)) {
      ui.drawVLine(c, _hoverX, gy, gy + gh, RGBA(180, 255, 200, 125), _scale);
      ui.drawHLine(c, gx, gx + gw, _hoverY, RGBA(180, 255, 200, 105), _scale);

      const float u = clampF((_hoverX - gx) / gw, 0.0f, 1.0f);
      const float hz = 20.0f * exp(u * logSpan);
      const float db = -90.0f + (1.0f - clampF((_hoverY - gy) / gh, 0.0f, 1.0f)) * 90.0f;

      // Convert Hz to nearest MIDI note name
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
      const float tagX = (_hoverX + tagW + 10.0f < gx + gw) ? (_hoverX + 6.0f) : (_hoverX - tagW - 6.0f);
      const float tagY = (_hoverY - tagH - 6.0f > gy) ? (_hoverY - tagH - 4.0f) : (_hoverY + 6.0f);
      drawBevelBox(c, tagX, tagY, tagW, tagH, RGBA(6, 22, 12, 235), 3.0f, false);
      ui.drawTxt(_font, cropped, dirty, _scale, cast(string) hbuf[0 .. hn],
                 tagX + tagW * 0.5f, tagY + tagH * 0.5f + 0.5f, 7.6f, colPhosHot, HorizontalAlignment.center);
    }
  }

  // ===========================================================================
  // Panel 3 (Middle-Left): Sound Field (Polar / Lissajous / 8-Band Correlation)
  // ===========================================================================

  private void drawSoundField(ref Canvas c, ImageRef!RGBA cropped, box2i dirty) {
    const int fMode = clampI(pReadInt(_params[ScopeParam.fieldMode]), 0, 2);
    const string title = (fMode == 0) ? "SOUND FIELD  //  POLAR VECTORSCOPE"
                       : ((fMode == 1) ? "SOUND FIELD  //  360° LISSAJOUS XY"
                                       : "SOUND FIELD  //  8-BAND CORRELATION");
    drawPanelFrame(c, cropped, dirty, L_X, R2_Y, L_W, R2_H, title);

    drawCgButton(c, L_X + L_W - 60.0f, R2_Y + 3.0f, 52.0f, 15.0f, 3.0f,
                 (fMode != 0) ? RGBA(20, 82, 46, 255) : RGBA(30, 50, 38, 255), fMode != 0, colPhosGreen);
    ui.drawTxt(_font, cropped, dirty, _scale, fieldModeNames[fMode], L_X + L_W - 34.0f, R2_Y + 10.6f, 7.6f,
               (fMode != 0) ? colPhosHot : colLcdText, HorizontalAlignment.center);

    const float cx = L_X + L_W * 0.5f;

    if (fMode == 0) {
      // --- Mode 0: Semicircular Polar Vectorscope ---
      const float cy = R2_Y + R2_H - 46.0f;
      const float rad = 132.0f;

      static immutable float[3] rings = [0.35f, 0.68f, 1.0f];
      foreach (ri, rf; rings) {
        const float rr = rad * rf;
        const RGBA arcCol = (ri == 2) ? colCrtGridMaj : colCrtGrid;
        enum int SEGS = 48;
        float px0 = cx - rr, py0 = cy;
        foreach (s; 1 .. SEGS + 1) {
          const float ang = PI_F - cast(float) s * (PI_F / cast(float) SEGS);
          const float px1 = cx + cos(ang) * rr;
          const float py1 = cy - sin(ang) * rr;
          drawThickLine(c, px0, py0, px1, py1, (ri == 2) ? 1.15f : 0.75f, arcCol);
          px0 = px1; py0 = py1;
        }
      }

      ui.drawHLine(c, cx - rad, cx + rad, cy, colCrtGridMaj, _scale);
      ui.drawVLine(c, cx, cy - rad, cy, colCrtGridMaj, _scale);
      const float d45 = rad * 0.7071f;
      drawThickLine(c, cx, cy, cx - d45, cy - d45, 0.9f, RGBA(44, 128, 72, 210));
      drawThickLine(c, cx, cy, cx + d45, cy - d45, 0.9f, RGBA(44, 128, 72, 210));

      ui.drawTxt(_font, cropped, dirty, _scale, "L", cx - d45 - 10.0f, cy - d45 - 4.0f, 8.6f, colLcdText, HorizontalAlignment.center);
      ui.drawTxt(_font, cropped, dirty, _scale, "R", cx + d45 + 10.0f, cy - d45 - 4.0f, 8.6f, colLcdText, HorizontalAlignment.center);
      ui.drawTxt(_font, cropped, dirty, _scale, "C", cx, cy - rad - 8.0f, 8.2f, colTextMuted, HorizontalAlignment.center);
      ui.drawTxt(_font, cropped, dirty, _scale, "+S", cx + rad + 10.0f, cy - 3.0f, 7.6f, colTextDim, HorizontalAlignment.center);
      ui.drawTxt(_font, cropped, dirty, _scale, "-S", cx - rad - 10.0f, cy - 3.0f, 7.6f, colTextDim, HorizontalAlignment.center);

      if (_client !is null) {
        enum int N = ScopeEngine.VEC_LEN;
        const int head = atomicLoad(_client.engine.vecHead);
        float prevX = cx, prevY = cy;
        bool hasPrev = false;

        foreach (k; 0 .. N) {
          const int idx = (head + k) & (N - 1);
          const float l = _client.engine.vecL[idx];
          const float r = _client.engine.vecR[idx];
          const float mid  = (l + r) * 0.7071f;
          const float side = (r - l) * 0.7071f;
          const float mag  = sqrt(mid * mid + side * side);
          const float comp = (mag > 1e-4f) ? (pow(clampF(mag, 0.0f, 1.2f), 0.58f) / mag) : 0.0f;

          const float px = cx + clampF(side * comp, -1.0f, 1.0f) * rad * 0.92f;
          const float py = cy - clampF(fabs(mid) * comp, 0.0f, 1.0f) * rad * 0.92f;
          const float age = cast(float) k / cast(float) N;

          if (hasPrev && fabs(px - prevX) < 55.0f && fabs(py - prevY) < 55.0f) {
            drawThickLine(c, prevX, prevY, px, py, 0.9f,
                          RGBA(60, 248, 116, cast(ubyte)(20 + age * 115)));
          }
          ui.fillCircle(c, px, py, 1.15f + age * 0.65f,
                        RGBA(168, 255, 196, cast(ubyte)(38 + age * 195)), _scale);
          prevX = px; prevY = py; hasPrev = true;
        }
      }
    } else if (fMode == 1) {
      // --- Mode 1: Full 360° Lissajous XY Diamond Scope ---
      const float cy = R2_Y + 98.0f;
      const float rad = 68.0f;
      ui.strokeCircle(c, cx, cy, rad, colCrtGridMaj, 1.0f, _scale);
      ui.strokeCircle(c, cx, cy, rad * 0.55f, colCrtGrid, 0.8f, _scale);
      ui.drawHLine(c, cx - rad, cx + rad, cy, colCrtGrid, _scale);
      ui.drawVLine(c, cx, cy - rad, cy + rad, colCrtGrid, _scale);
      const float d45 = rad * 0.7071f;
      drawThickLine(c, cx - d45, cy - d45, cx + d45, cy + d45, 0.9f, RGBA(44, 128, 72, 185));
      drawThickLine(c, cx - d45, cy + d45, cx + d45, cy - d45, 0.9f, RGBA(44, 128, 72, 185));

      ui.drawTxt(_font, cropped, dirty, _scale, "L", cx - d45 - 9.0f, cy - d45 - 4.0f, 8.2f, colLcdText, HorizontalAlignment.center);
      ui.drawTxt(_font, cropped, dirty, _scale, "R", cx + d45 + 9.0f, cy - d45 - 4.0f, 8.2f, colLcdText, HorizontalAlignment.center);
      ui.drawTxt(_font, cropped, dirty, _scale, "+M", cx, cy - rad - 8.0f, 7.6f, colTextMuted, HorizontalAlignment.center);

      if (_client !is null) {
        enum int N = ScopeEngine.VEC_LEN;
        const int head = atomicLoad(_client.engine.vecHead);
        float prevX = cx, prevY = cy;
        bool hasPrev = false;
        foreach (k; 0 .. N) {
          const int idx = (head + k) & (N - 1);
          const float l = _client.engine.vecL[idx];
          const float r = _client.engine.vecR[idx];
          const float mid  = (l + r) * 0.7071f;
          const float side = (r - l) * 0.7071f;
          const float px = cx + clampF(side, -1.0f, 1.0f) * rad * 0.92f;
          const float py = cy - clampF(mid,  -1.0f, 1.0f) * rad * 0.92f;
          const float age = cast(float) k / cast(float) N;
          if (hasPrev && fabs(px - prevX) < 55.0f && fabs(py - prevY) < 55.0f) {
            drawThickLine(c, prevX, prevY, px, py, 0.95f,
                          RGBA(54, 232, 196, cast(ubyte)(24 + age * 130)));
          }
          ui.fillCircle(c, px, py, 1.1f + age * 0.5f,
                        RGBA(176, 255, 224, cast(ubyte)(42 + age * 195)), _scale);
          prevX = px; prevY = py; hasPrev = true;
        }
      }
    } else {
      // --- Mode 2: 8-Band Multiband Phase Correlation Meter ---
      const float gx = L_X + 28.0f;
      const float gy = R2_Y + 30.0f;
      const float gw = L_W - 44.0f;
      const float gh = 132.0f;
      const float zeroY = gy + gh * 0.5f;

      ui.drawHLine(c, gx, gx + gw, gy,      colCrtGrid,    _scale);
      ui.drawHLine(c, gx, gx + gw, zeroY,   colCrtGridMaj, _scale);
      ui.drawHLine(c, gx, gx + gw, gy + gh, colCrtGrid,    _scale);
      ui.drawTxt(_font, cropped, dirty, _scale, "+1", gx - 12.0f, gy + 2.0f,       7.4f, colPhosGreen, HorizontalAlignment.center);
      ui.drawTxt(_font, cropped, dirty, _scale, "0",  gx - 12.0f, zeroY + 0.5f,    7.4f, colTextMuted, HorizontalAlignment.center);
      ui.drawTxt(_font, cropped, dirty, _scale, "-1", gx - 12.0f, gy + gh - 2.0f,  7.4f, colClipRed,   HorizontalAlignment.center);

      static immutable string[8] bandLbls = ["60", "125", "250", "500", "1k", "2k", "4k", "8k+"];
      const float colW = gw / 8.0f;
      foreach (b; 0 .. 8) {
        const float bx = gx + cast(float) b * colW + 5.0f;
        const float bw = colW - 10.0f;
        const float cv = (_client !is null) ? clampF(_client.engine.bandCorr[b], -1.0f, 1.0f) : 1.0f;
        const float bh = fabs(cv) * (gh * 0.5f - 2.0f);
        const RGBA bCol = (cv < 0.0f) ? colClipRed : ((cv < 0.35f) ? colAmber : colPhosGreen);

        drawBevelBox(c, bx, gy + 1.0f, bw, gh - 2.0f, RGBA(4, 12, 7, 220), 2.0f, true);
        if (cv >= 0.0f) {
          c.fillStyle = bCol;
          c.fillRect(bx + 2.0f, zeroY - bh, bw - 4.0f, bh);
        } else {
          c.fillStyle = bCol;
          c.fillRect(bx + 2.0f, zeroY, bw - 4.0f, bh);
        }
        ui.drawTxt(_font, cropped, dirty, _scale, bandLbls[b], bx + bw * 0.5f, gy + gh + 9.0f,
                   7.4f, colTextMuted, HorizontalAlignment.center);
      }
    }

    // Bottom bar 1: Global Phase Correlation (-1 .. 0 .. +1)
    const float corr = (_client !is null) ? atomicLoad(_client.engine.correlation) : 1.0f;
    const float barX = L_X + 46.0f;
    const float barW = L_W - 92.0f;
    const float barY = R2_Y + R2_H - 30.0f;
    drawBevelBox(c, barX, barY, barW, 8.0f, colLcdBg, 2.0f, true);
    const float midX = barX + barW * 0.5f;
    ui.drawVLine(c, midX, barY - 1.0f, barY + 9.0f, colTextDim, _scale);
    const float fillW = fabs(corr) * (barW * 0.5f - 1.0f);
    const RGBA corrCol = (corr < 0.0f) ? colClipRed : ((corr < 0.35f) ? colAmber : colPhosGreen);
    if (corr >= 0.0f) {
      c.fillStyle = corrCol;
      c.fillRect(midX, barY + 1.5f, fillW, 5.0f);
    } else {
      c.fillStyle = corrCol;
      c.fillRect(midX - fillW, barY + 1.5f, fillW, 5.0f);
    }
    ui.drawTxt(_font, cropped, dirty, _scale, "-1", barX - 14.0f, barY + 4.0f, 7.6f, colClipRed, HorizontalAlignment.center);
    ui.drawTxt(_font, cropped, dirty, _scale, "+1", barX + barW + 14.0f, barY + 4.0f, 7.6f, colPhosGreen, HorizontalAlignment.center);

    // Bottom bar 2: Correlation + Stereo Width % + Balance
    const float bal   = (_client !is null) ? atomicLoad(_client.engine.balance)     : 0.0f;
    const float width = (_client !is null) ? atomicLoad(_client.engine.stereoWidth) : 0.0f;
    char[64] buf;
    const int n = snprintf(buf.ptr, buf.length, "CORR %+.2f  |  WIDTH %.0f%%  |  BAL %+.2f", corr, width, bal);
    ui.drawTxt(_font, cropped, dirty, _scale, cast(string) buf[0 .. n],
               cx, R2_Y + R2_H - 11.0f, 7.8f, colTextMuted, HorizontalAlignment.center);
  }

  // ===========================================================================
  // Panel 4 (Middle-Right): Levels & ITU-R BS.1770 Loudness
  // ===========================================================================

  private void drawSegmentedBar(ref Canvas c, float x, float y, float w, float h,
                                float norm, float holdNorm, bool showHold, float targetNorm = -1.0f) {
    drawBevelBox(c, x, y, w, h, RGBA(4, 12, 7, 255), 2.0f, true);
    enum int SEGS = 28;
    const float pad = 2.0f;
    const float segPitch = (h - pad * 2.0f) / cast(float) SEGS;
    const float segH = segPitch - 1.3f;
    const int litCount = cast(int)(clampF(norm, 0.0f, 1.0f) * cast(float) SEGS + 0.5f);
    const int holdIdx  = cast(int)(clampF(holdNorm, 0.0f, 1.0f) * cast(float)(SEGS - 1) + 0.5f);

    foreach (s; 0 .. SEGS) {
      const float frac = cast(float) s / cast(float)(SEGS - 1);
      const float sy = y + h - pad - cast(float)(s + 1) * segPitch + 0.6f;
      const bool on = (s < litCount);
      RGBA col;
      if (frac > 0.87f)      col = on ? colClipRed   : RGBA(44, 14, 14, 210);
      else if (frac > 0.72f) col = on ? colAmber     : RGBA(46, 36, 12, 210);
      else                   col = on ? colPhosGreen : RGBA(12, 34, 18, 210);
      c.fillStyle = col;
      c.fillRect(x + 2.0f, sy, w - 4.0f, segH);
    }

    if (showHold && holdNorm > 0.02f) {
      const float hy = y + h - pad - cast(float)(holdIdx + 1) * segPitch + 0.6f;
      c.fillStyle = colPhosHot;
      c.fillRect(x + 1.5f, hy, w - 3.0f, 2.0f);
    }

    if (targetNorm >= 0.0f && targetNorm <= 1.0f) {
      const float ty = y + (1.0f - targetNorm) * h;
      ui.drawHLine(c, x - 2.0f, x + w + 2.0f, ty, colAmber, _scale);
    }
  }

  private void drawLevelsAndLoudness(ref Canvas c, ImageRef!RGBA cropped, box2i dirty) {
    drawPanelFrame(c, cropped, dirty, R_X, R2_Y, R_W, R2_H, "LEVELS & LOUDNESS  //  ITU-R BS.1770-4");

    const float tgtLufs = pReadFloat(_params[ScopeParam.targetLufs]);
    const float tpCeil  = pReadFloat(_params[ScopeParam.truePeakCeil]);
    const bool showHold = pReadBool(_params[ScopeParam.peakHold]);

    const float lufsInt = (_client !is null) ? atomicLoad(_client.engine.lufsIntegrated) : -70.0f;
    const float lufsSht = (_client !is null) ? atomicLoad(_client.engine.lufsShortTerm)  : -70.0f;
    const float lufsMom = (_client !is null) ? atomicLoad(_client.engine.lufsMomentary)  : -70.0f;
    const float lufsLra = (_client !is null) ? atomicLoad(_client.engine.lufsLra)        : 0.0f;
    const float maxTpDb = (_client !is null) ? atomicLoad(_client.engine.maxTruePeakDb)  : -120.0f;
    const float maxPkL  = (_client !is null) ? atomicLoad(_client.engine.maxPeakLDb)     : -120.0f;
    const float maxPkR  = (_client !is null) ? atomicLoad(_client.engine.maxPeakRDb)     : -120.0f;
    const int   tpClips = (_client !is null) ? atomicLoad(_client.engine.truePeakClips)  : 0;
    const float psrDb   = (_client !is null) ? atomicLoad(_client.engine.psrDb)          : 0.0f;
    const float plrDb   = (_client !is null) ? atomicLoad(_client.engine.plrDb)          : 0.0f;

    // Top-right Broadcast / Streaming Compliance Status Pill
    {
      char[32] cbuf;
      int cn;
      RGBA badgeCol, txtCol;
      if (tpClips > 0 || maxTpDb > tpCeil) {
        cn = snprintf(cbuf.ptr, cbuf.length, "TP CLIP (%d)", tpClips);
        badgeCol = RGBA(136, 26, 24, 240);
        txtCol = RGBA(255, 220, 218, 255);
      } else if (lufsInt > tgtLufs + 0.5f) {
        cn = snprintf(cbuf.ptr, cbuf.length, "OVER TARGET");
        badgeCol = RGBA(126, 86, 18, 240);
        txtCol = RGBA(255, 242, 194, 255);
      } else {
        cn = snprintf(cbuf.ptr, cbuf.length, "COMPLIANT");
        badgeCol = RGBA(18, 86, 44, 235);
        txtCol = colPhosHot;
      }
      ui.pathRoundedRect(c, R_X + R_W - 96.0f, R2_Y + 3.0f, 88.0f, 15.0f, 3.0f);
      c.fillStyle = badgeCol;
      c.fill();
      ui.drawTxt(_font, cropped, dirty, _scale, cast(string) cbuf[0 .. cn],
                 R_X + R_W - 52.0f, R2_Y + 10.6f, 7.4f, txtCol, HorizontalAlignment.center);
    }

    // --- Left Column: L / R Peak & RMS Meters ---
    const float mY = R2_Y + 32.0f;
    const float mH = 148.0f;
    const float pkLNorm  = clampF((linToDb(_dispPkL)  + 48.0f) / 48.0f, 0.0f, 1.0f);
    const float pkRNorm  = clampF((linToDb(_dispPkR)  + 48.0f) / 48.0f, 0.0f, 1.0f);
    const float rmsLNorm = clampF((linToDb(_dispRmsL) + 48.0f) / 48.0f, 0.0f, 1.0f);
    const float rmsRNorm = clampF((linToDb(_dispRmsR) + 48.0f) / 48.0f, 0.0f, 1.0f);
    const float hLNorm   = clampF((linToDb(_holdPkL)  + 48.0f) / 48.0f, 0.0f, 1.0f);
    const float hRNorm   = clampF((linToDb(_holdPkR)  + 48.0f) / 48.0f, 0.0f, 1.0f);

    drawSegmentedBar(c, R_X + 18.0f, mY, 16.0f, mH, pkLNorm,  hLNorm, showHold);
    drawSegmentedBar(c, R_X + 38.0f, mY, 16.0f, mH, pkRNorm,  hRNorm, showHold);
    drawSegmentedBar(c, R_X + 64.0f, mY, 12.0f, mH, rmsLNorm, 0.0f,   false);
    drawSegmentedBar(c, R_X + 79.0f, mY, 12.0f, mH, rmsRNorm, 0.0f,   false);

    ui.drawTxt(_font, cropped, dirty, _scale, "L",   R_X + 26.0f, mY + mH + 10.0f, 8.0f, colTextMuted, HorizontalAlignment.center);
    ui.drawTxt(_font, cropped, dirty, _scale, "R",   R_X + 46.0f, mY + mH + 10.0f, 8.0f, colTextMuted, HorizontalAlignment.center);
    ui.drawTxt(_font, cropped, dirty, _scale, "RMS", R_X + 77.5f, mY + mH + 10.0f, 7.6f, colTextDim,   HorizontalAlignment.center);

    static immutable string[5] dbScale = ["0", "-12", "-24", "-36", "-48"];
    foreach (i; 0 .. 5) {
      const float ty = mY + (cast(float) i / 4.0f) * mH;
      ui.drawTxt(_font, cropped, dirty, _scale, dbScale[i], R_X + 108.0f, ty + 0.5f, 7.6f, colTextDim, HorizontalAlignment.center);
    }

    // Peak numeric readouts at top of L/R bars
    char[32] buf;
    int n = (maxPkL > -99.0f) ? snprintf(buf.ptr, buf.length, "%+.1f", maxPkL) : snprintf(buf.ptr, buf.length, "-inf");
    ui.drawTxt(_font, cropped, dirty, _scale, cast(string) buf[0 .. n], R_X + 26.0f, R2_Y + 25.0f, 7.4f,
               (maxPkL > tpCeil) ? colClipRed : colLcdText, HorizontalAlignment.center);
    n = (maxPkR > -99.0f) ? snprintf(buf.ptr, buf.length, "%+.1f", maxPkR) : snprintf(buf.ptr, buf.length, "-inf");
    ui.drawTxt(_font, cropped, dirty, _scale, cast(string) buf[0 .. n], R_X + 54.0f, R2_Y + 25.0f, 7.4f,
               (maxPkR > tpCeil) ? colClipRed : colLcdText, HorizontalAlignment.center);

    // Vertical divider
    ui.drawVLine(c, R_X + 128.0f, R2_Y + 26.0f, R2_Y + R2_H - 10.0f, colCrtGridMaj, _scale);

    // --- Center Column: Large Integrated LUFS + Short-Term / Momentary / LRA / True Peak ---
    const float cx = R_X + 142.0f;
    const float cw = 266.0f;

    ui.drawTxt(_font, cropped, dirty, _scale, "INTEGRATED LOUDNESS", cx, R2_Y + 32.0f, 8.2f, colTextMuted, HorizontalAlignment.left);

    const bool intOver = (lufsInt > tgtLufs + 0.5f);
    const RGBA intCol  = (lufsInt <= -69.0f) ? colTextDim : (intOver ? colClipRed : colPhosGreen);
    n = (lufsInt > -69.0f) ? snprintf(buf.ptr, buf.length, "%+.1f", lufsInt) : snprintf(buf.ptr, buf.length, "---.-");
    ui.drawTxt(_font, cropped, dirty, _scale, cast(string) buf[0 .. n], cx, R2_Y + 64.0f, 32.0f, intCol, HorizontalAlignment.left);
    ui.drawTxt(_font, cropped, dirty, _scale, "LUFS", cx + 124.0f, R2_Y + 72.0f, 10.5f, colTextMuted, HorizontalAlignment.left);

    // Live Dynamics Ratios (PSR & PLR) beside Integrated LUFS
    n = snprintf(buf.ptr, buf.length, "PSR  %4.1f dB", psrDb);
    ui.drawTxt(_font, cropped, dirty, _scale, cast(string) buf[0 .. n], cx + 178.0f, R2_Y + 54.0f, 8.2f, colPhosCyan, HorizontalAlignment.left);
    n = snprintf(buf.ptr, buf.length, "PLR  %4.1f dB", plrDb);
    ui.drawTxt(_font, cropped, dirty, _scale, cast(string) buf[0 .. n], cx + 178.0f, R2_Y + 70.0f, 8.2f, colLcdText, HorizontalAlignment.left);

    ui.drawHLine(c, cx, cx + cw, R2_Y + 90.0f, colCrtGridMaj, _scale);

    // 2x2 numeric LCD cards: SHORT-TERM, MOMENTARY, LRA, MAX TRUE PEAK
    void drawStatCard(float sx, float sy, float sw, float sh, string lbl, string val, RGBA vCol) {
      drawBevelBox(c, sx, sy, sw, sh, colLcdBg, 3.0f, true);
      ui.drawTxt(_font, cropped, dirty, _scale, lbl, sx + 7.0f, sy + 9.0f, 7.4f, colTextDim, HorizontalAlignment.left);
      ui.drawTxt(_font, cropped, dirty, _scale, val, sx + 7.0f, sy + 24.0f, 13.5f, vCol, HorizontalAlignment.left);
    }

    n = (lufsSht > -69.0f) ? snprintf(buf.ptr, buf.length, "%+.1f LUFS", lufsSht) : snprintf(buf.ptr, buf.length, "---.- LUFS");
    drawStatCard(cx, R2_Y + 98.0f, 128.0f, 36.0f, "SHORT-TERM (3s)", cast(string) buf[0 .. n],
                 (lufsSht > tgtLufs + 0.5f) ? colAmber : colLcdText);

    n = (lufsMom > -69.0f) ? snprintf(buf.ptr, buf.length, "%+.1f LUFS", lufsMom) : snprintf(buf.ptr, buf.length, "---.- LUFS");
    drawStatCard(cx + 136.0f, R2_Y + 98.0f, 128.0f, 36.0f, "MOMENTARY (400ms)", cast(string) buf[0 .. n], colPhosGreen);

    n = snprintf(buf.ptr, buf.length, "%.1f LU", lufsLra);
    drawStatCard(cx, R2_Y + 140.0f, 128.0f, 36.0f, "LOUDNESS RANGE (LRA)", cast(string) buf[0 .. n], colPhosCyan);

    n = (maxTpDb > -99.0f) ? snprintf(buf.ptr, buf.length, "%+.1f dBTP", maxTpDb) : snprintf(buf.ptr, buf.length, "---.- dBTP");
    drawStatCard(cx + 136.0f, R2_Y + 140.0f, 128.0f, 36.0f, "MAX TRUE PEAK (4x)", cast(string) buf[0 .. n],
                 (maxTpDb > tpCeil) ? colClipRed : colLcdText);

    // Target / Ceiling status footer
    char[64] tbuf;
    const int tn = snprintf(tbuf.ptr, tbuf.length, "TARGET: %.1f LUFS   |   TP CEIL: %.1f dBTP", tgtLufs, tpCeil);
    ui.drawTxt(_font, cropped, dirty, _scale, cast(string) tbuf[0 .. tn],
               cx, R2_Y + 194.0f, 8.2f, colAmber, HorizontalAlignment.left);

    // Vertical divider
    ui.drawVLine(c, R_X + 418.0f, R2_Y + 26.0f, R2_Y + R2_H - 10.0f, colCrtGridMaj, _scale);

    // --- Right Column: Vertical I / S / M LUFS Bar Meters ---
    const float ismX = R_X + 432.0f;
    const float tgtNorm = clampF((tgtLufs + 48.0f) / 48.0f, 0.0f, 1.0f);
    const float iNorm = clampF((lufsInt + 48.0f) / 48.0f, 0.0f, 1.0f);
    const float sNorm = clampF((lufsSht + 48.0f) / 48.0f, 0.0f, 1.0f);
    const float mNorm = clampF((lufsMom + 48.0f) / 48.0f, 0.0f, 1.0f);

    drawSegmentedBar(c, ismX +  0.0f, mY, 22.0f, mH, iNorm, 0.0f, false, tgtNorm);
    drawSegmentedBar(c, ismX + 30.0f, mY, 22.0f, mH, sNorm, 0.0f, false, tgtNorm);
    drawSegmentedBar(c, ismX + 60.0f, mY, 22.0f, mH, mNorm, 0.0f, false, tgtNorm);

    ui.drawTxt(_font, cropped, dirty, _scale, "I", ismX + 11.0f, mY + mH + 10.0f, 8.6f, colAmber,     HorizontalAlignment.center);
    ui.drawTxt(_font, cropped, dirty, _scale, "S", ismX + 41.0f, mY + mH + 10.0f, 8.6f, colPhosCyan,  HorizontalAlignment.center);
    ui.drawTxt(_font, cropped, dirty, _scale, "M", ismX + 71.0f, mY + mH + 10.0f, 8.6f, colPhosGreen, HorizontalAlignment.center);

    foreach (i; 0 .. 5) {
      const float ty = mY + (cast(float) i / 4.0f) * mH;
      ui.drawTxt(_font, cropped, dirty, _scale, dbScale[i], ismX + 104.0f, ty + 0.5f, 7.6f, colTextDim, HorizontalAlignment.center);
    }
  }

  // ===========================================================================
  // Panel 5 (Bottom Full-Width): Scrolling Loudness History Graph
  // ===========================================================================

  private void drawLoudnessHistory(ref Canvas c, ImageRef!RGBA cropped, box2i dirty) {
    drawPanelFrame(c, cropped, dirty, L_X, R3_Y, R3_W, R3_H, "LOUDNESS HISTORY  //  MOMENTARY  /  SHORT-TERM  /  INTEGRATED");

    const int spanIdx = clampI(pReadInt(_params[ScopeParam.histSpan]), 0, 2);
    drawCgButton(c, L_X + R3_W - 278.0f, R3_Y + 3.0f, 46.0f, 15.0f, 3.0f, RGBA(30, 50, 38, 255), false, colPhosGreen);
    ui.drawTxt(_font, cropped, dirty, _scale, histSpanNames[spanIdx], L_X + R3_W - 255.0f, R3_Y + 10.6f, 7.4f,
               colLcdText, HorizontalAlignment.center);

    // Legend on right side of panel title bar
    ui.drawTxt(_font, cropped, dirty, _scale, "M: GREEN",   L_X + R3_W - 220.0f, R3_Y + 10.5f, 7.8f, colPhosGreen, HorizontalAlignment.left);
    ui.drawTxt(_font, cropped, dirty, _scale, "S: CYAN",    L_X + R3_W - 154.0f, R3_Y + 10.5f, 7.8f, colPhosCyan,  HorizontalAlignment.left);
    ui.drawTxt(_font, cropped, dirty, _scale, "I: AMBER",   L_X + R3_W -  96.0f, R3_Y + 10.5f, 7.8f, colAmber,     HorizontalAlignment.left);
    ui.drawTxt(_font, cropped, dirty, _scale, "TGT",        L_X + R3_W -  36.0f, R3_Y + 10.5f, 7.8f, colClipRed,   HorizontalAlignment.left);

    const float gx = L_X + 12.0f;
    const float gy = R3_Y + 25.0f;
    const float gw = R3_W - 46.0f;
    const float gh = R3_H - 34.0f;

    const float tgtLufs = pReadFloat(_params[ScopeParam.targetLufs]);
    const float tgtNorm = clampF((tgtLufs + 48.0f) / 48.0f, 0.0f, 1.0f);
    const float tgtY = gy + (1.0f - tgtNorm) * gh;

    // Red over-target warning band above Target LUFS
    c.fillStyle = RGBA(168, 28, 28, 52);
    c.fillRect(gx, gy, gw, tgtY - gy);

    // Horizontal grid lines (0, -12, -24, -36, -48 LUFS)
    static immutable string[5] lLbls = ["0", "-12", "-24", "-36", "-48"];
    foreach (i; 0 .. 5) {
      const float ty = gy + (cast(float) i / 4.0f) * gh;
      ui.drawHLine(c, gx, gx + gw, ty, colCrtGrid, _scale);
      ui.drawTxt(_font, cropped, dirty, _scale, lLbls[i], gx + gw + 16.0f, ty + 0.5f, 7.4f, colTextDim, HorizontalAlignment.center);
    }
    // Vertical time ticks
    foreach (k; 1 .. 6) {
      const float tx = gx + (cast(float) k / 6.0f) * gw;
      ui.drawVLine(c, tx, gy, gy + gh, colCrtGrid, _scale);
    }

    // Target line
    ui.drawHLine(c, gx, gx + gw, tgtY, RGBA(255, 86, 78, 215), _scale);

    if (_client is null) return;

    enum int H = ScopeEngine.HIST_LEN;
    const int visPts = (spanIdx == 0) ? 90 : ((spanIdx == 1) ? 180 : H);
    const int head = atomicLoad(_client.engine.histHead);
    const int startOffset = (head + H - visPts) % H;

    // 1. Translucent green fill under Momentary curve
    c.beginPath();
    c.moveTo(gx, gy + gh);
    foreach (k; 0 .. visPts) {
      const int idx = (startOffset + k) % H;
      const float x = gx + (cast(float) k / cast(float)(visPts - 1)) * gw;
      const float n = clampF((_client.engine.histMom[idx] + 48.0f) / 48.0f, 0.0f, 1.0f);
      c.lineTo(x, gy + (1.0f - n) * gh);
    }
    c.lineTo(gx + gw, gy + gh);
    c.closePath();
    c.fillStyle = RGBA(46, 224, 106, 42);
    c.fill();

    // 2. Momentary (green), Short-Term (cyan), Integrated (amber) lines
    float mpx = gx, mpy = gy + gh;
    float spx = gx, spy = gy + gh;
    float ipx = gx, ipy = gy + gh;
    foreach (k; 0 .. visPts) {
      const int idx = (startOffset + k) % H;
      const float x = gx + (cast(float) k / cast(float)(visPts - 1)) * gw;
      const float my = gy + (1.0f - clampF((_client.engine.histMom[idx] + 48.0f) / 48.0f, 0.0f, 1.0f)) * gh;
      const float sy = gy + (1.0f - clampF((_client.engine.histSht[idx] + 48.0f) / 48.0f, 0.0f, 1.0f)) * gh;
      const float iy = gy + (1.0f - clampF((_client.engine.histInt[idx] + 48.0f) / 48.0f, 0.0f, 1.0f)) * gh;
      if (k > 0) {
        drawThickLine(c, mpx, mpy, x, my, 1.25f, RGBA(60, 248, 116, 210));
        drawThickLine(c, spx, spy, x, sy, 1.50f, colPhosCyan);
        drawThickLine(c, ipx, ipy, x, iy, 1.75f, colAmber);
      }
      mpx = x; mpy = my;
      spx = x; spy = sy;
      ipx = x; ipy = iy;
    }
  }

  // ===========================================================================
  // Headless Unittest Helpers
  // ===========================================================================

  version (unittest) {
    void testResize(int w, int h) { _windowListener.onResized(w, h); }
    void testAnimate(double dt, double t) { _windowListener.onAnimate(dt, t); }
    void testDraw() { _windowListener.onDraw(WindowPixelFormat.RGBA8); }
    bool testClick(int x, int y) {
      return _windowListener.onMouseClick(x, y, MouseButton.left, false, MouseState.init);
    }
    ImageRef!RGBA testFramebuffer() { return _renderedBuffer.toRef(); }
  }

private:
  ScopeClient _client;
  Parameter[] _params;
  Font _font;
  ScopeCanvasOverlay _overlay;
  UIWindowResizer _resizer;

  float _scale = 1.0f;
  float _hoverX = -1000.0f;
  float _hoverY = -1000.0f;
  float _dispPkL = 0.0f, _dispPkR = 0.0f;
  float _dispRmsL = 0.0f, _dispRmsR = 0.0f;
  float _holdPkL = 0.0f, _holdPkR = 0.0f;
}

unittest {
  import core.stdc.stdlib : getenv;
  import core.stdc.stdio : fopen, fprintf, fwrite, fclose;
  import dplug.client : TimeInfo;

  auto client = mallocNew!ScopeClient();
  scope(exit) destroyFree(client);

  auto gui = mallocNew!ScopeGUI(client, client.params());
  scope(exit) destroyFree(gui);

  float[256] inL, inR, outL, outR;
  const(float)*[2] inPtrs = [inL.ptr, inR.ptr];
  float*[2] outPtrs = [outL.ptr, outR.ptr];
  TimeInfo ti; ti.tempo = 128.0;

  gui.testResize(DEFAULT_WIDTH, DEFAULT_HEIGHT);

  // Pump rich stereo musical test signal (punchy bass + stereo mid synth + sparkling hi-hat)
  foreach (blk; 0 .. 260) {
    const float beat = cast(float)(blk % 24) / 24.0f;
    const float env  = 0.14f + 0.78f * exp(-beat * 4.2f);
    const float pan  = 0.18f * sin(cast(float) blk * 0.09f);
    foreach (i; 0 .. 256) {
      const float t = cast(float)(blk * 256 + i) / 48000.0f;
      const float bass = 0.42f * sin(2.0f * PI_F * 65.0f * t) + 0.20f * sin(2.0f * PI_F * 130.0f * t);
      const float midL = 0.28f * sin(2.0f * PI_F * 440.0f * t) + 0.18f * sin(2.0f * PI_F * 1320.0f * t + 0.4f);
      const float midR = 0.28f * sin(2.0f * PI_F * 443.0f * t + 0.7f) + 0.18f * sin(2.0f * PI_F * 1315.0f * t);
      const float hiL  = 0.14f * sin(2.0f * PI_F * 6200.0f * t);
      const float hiR  = 0.14f * sin(2.0f * PI_F * 6240.0f * t + 1.1f);
      inL[i] = env * (bass + (1.0f - pan) * midL + hiL);
      inR[i] = env * (bass + (1.0f + pan) * midR + hiR);
    }
    client.processAudio(inPtrs[], outPtrs[], 256, ti);
    gui.testAnimate(0.016, cast(double) blk * 0.016);
  }

  gui.testDraw();
  assert(gui.testFramebuffer().w == DEFAULT_WIDTH && gui.testFramebuffer().h == DEFAULT_HEIGHT);

  if (auto dumpDir = getenv("KDR_SCOPE_DUMP_PREVIEW")) {
    void dumpPpm(const(char)* name) {
      char[256] path;
      snprintf(path.ptr, path.length, "%s/%s", dumpDir, name);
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
    dumpPpm("scope_main.ppm");

    // Mode 2 preview: M/S Spectrum + Hover HUD + 8-Band Correlation
    const float sc0 = gui.currentScale();
    gui.testClick(cast(int)((R_X + R_W - 84.0f) * sc0), cast(int)((R1_Y + 10.0f) * sc0)); // M/S
    gui.testClick(cast(int)((L_X + L_W - 34.0f) * sc0), cast(int)((R2_Y + 10.0f) * sc0)); // LISS
    gui.testClick(cast(int)((L_X + L_W - 34.0f) * sc0), cast(int)((R2_Y + 10.0f) * sc0)); // CORR
    gui.handleMouseMove(R_X + 275.0f, R1_Y + 92.0f);
    gui.testDraw();
    dumpPpm("scope_ms_corr.ppm");
    gui.handleMouseExit();

    // Mode 3 preview: THERM 3D + L/R Spectrum + Lissajous XY + 18s History
    gui.testClick(cast(int)((L_X + L_W - 85.0f) * sc0), cast(int)((R1_Y + 10.0f) * sc0)); // THERM
    gui.testClick(cast(int)((R_X + R_W - 84.0f) * sc0), cast(int)((R1_Y + 10.0f) * sc0)); // L/R
    gui.testClick(cast(int)((L_X + L_W - 34.0f) * sc0), cast(int)((R2_Y + 10.0f) * sc0)); // POLAR
    gui.testClick(cast(int)((L_X + L_W - 34.0f) * sc0), cast(int)((R2_Y + 10.0f) * sc0)); // LISS
    gui.testClick(cast(int)((L_X + R3_W - 255.0f) * sc0), cast(int)((R3_Y + 10.0f) * sc0)); // 108s
    gui.testClick(cast(int)((L_X + R3_W - 255.0f) * sc0), cast(int)((R3_Y + 10.0f) * sc0)); // 18s
    gui.testDraw();
    dumpPpm("scope_therm_liss.ppm");
  }

  // Test interactive buttons: quick target -9 LUFS & Freeze toggle
  const float sc = gui.currentScale();
  gui.testClick(cast(int)(640.0f * sc), cast(int)(20.0f * sc)); // -9 target
  assert(pReadFloat(client.params()[ScopeParam.targetLufs]) > -10.0f);
  gui.testClick(cast(int)(810.0f * sc), cast(int)(20.0f * sc)); // FREEZE
  assert(pReadBool(client.params()[ScopeParam.freeze]) == true);
}
