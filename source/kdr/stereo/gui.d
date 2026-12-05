/**
 * StereoGUI: Ultra-compact 560x295 KDR Obsidian + Satin-Matte UI for kdr-stereo.
 *
 * Features:
 * - Left: Luminous Polar Lissajous Vectorscope + S1 Soundstage Wedge + Correlation Meter (-1..+1)
 * - Right: Waves PS22 Alternating L/R Frequency Pan Map (20 Hz..20 kHz) + Bass Mono Zone
 * - Compact Single-Row Chrome-Tabbed Satin-Matte Deck (`⏻ IMAGER` | `⏻ SPREADER` | `⏻ FOCUS`)
 * - Per-tab power toggles with active color indicators + STEREO / MONO / SIDE auditioning
 *
 * Copyright: kdr 2026.
 * License: Boost License 1.0.
 */
module kdr.stereo.gui;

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

import kdr.stereo.params;
import kdr.stereo.presets : StereoConfig, stereoPresetNames;
import kdr.stereo.dsp : StereoEngine;
import kdr.stereo.client : StereoClient;

private enum float PI_F = cast(float) PI;

// Ultra-compact ~1/4 screen 560x295 default (logical 960x506, resizable 0.85x..1.75x)
private enum int BASE_WIDTH     = 960;
private enum int BASE_HEIGHT    = 506;
private enum int DEFAULT_WIDTH  = 560;
private enum int DEFAULT_HEIGHT = 295;

// Stage layout
private enum float STAGE_Y  = 54.0f;
private enum float STAGE_H  = 292.0f;
private enum float VEC_X    = 16.0f;
private enum float VEC_W    = 324.0f;
private enum float PAN_X    = 352.0f;
private enum float PAN_W    = 558.0f;
private enum float PAN_MIN_HZ = 20.0f;
private enum float PAN_MAX_HZ = 20000.0f;

private enum float METER_X = 922.0f;
private enum float METER_Y = 54.0f;
private enum float METER_W = 24.0f;
private enum float METER_H = 438.0f;

private enum float DECK_Y  = 358.0f;
private enum float DECK_H  = 134.0f;

// Palette (`docs/design_v1.md`)
private enum RGBA colBgRoot     = RGBA(10, 11, 18, 255);
private enum RGBA colTextBright = RGBA(242, 240, 255, 255);
private enum RGBA colTextMuted  = RGBA(154, 152, 184, 255);
private enum RGBA colTextDim    = RGBA(98, 98, 128, 255);
private enum RGBA colLedOff     = RGBA(108, 108, 138, 145);

private enum RGBA colCyan       = RGBA( 86, 214, 255, 255); // S1 IMAGER & Left-pan accent
private enum RGBA colPurple     = RGBA(182, 136, 255, 255); // PS22 SPREADER accent
private enum RGBA colRose       = RGBA(255,  88, 126, 255); // FOCUS & Right-pan accent
private enum RGBA colGold       = RGBA(255, 184,  92, 255); // Subtle highlight

private class StereoCanvasOverlay : UIElement {
public:
  @nogc nothrow:

  this(UIContext context, StereoGUI host) {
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
  StereoGUI _host;
  Canvas _canvas;
}

class StereoGUI : GUIGraphics, IParameterListener {
public:
nothrow @nogc:

  this(StereoClient client, Parameter[] params) {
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

    _overlay = mallocNew!StereoCanvasOverlay(context(), this);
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
    const int W = position.width, H = position.height;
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
      _dispOutL = (oL > _dispOutL) ? oL : (_dispOutL * 0.86f + oL * 0.14f);
      _dispOutR = (oR > _dispOutR) ? oR : (_dispOutR * 0.86f + oR * 0.14f);
      if (oL >= _holdOutL) _holdOutL = oL; else _holdOutL *= 0.992f;
      if (oR >= _holdOutR) _holdOutR = oR; else _holdOutR *= 0.992f;
      _dispCorr  = _dispCorr  * 0.82f + _client.engine.meterCorr  * 0.18f;
      _dispWidth = _dispWidth * 0.82f + _client.engine.meterWidth * 0.18f;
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
      drawVectorscopePanel(canvas, cropped, rect, scale);
      drawPs22PanMapPanel(canvas, cropped, rect, scale);
      drawLowerDeck(canvas, cropped, rect, scale);
      drawStereoMeters(canvas, cropped, rect, scale);
      drawPopupMenu(canvas, cropped, rect, scale);
    }
  }

  // ===========================================================================
  // 1. Deep Obsidian + Cyan/Amethyst Atmospheric Backdrop
  // ===========================================================================

  private void drawBackdrop(ref Canvas c) const {
    fillBox(c, 0, 0, BASE_WIDTH, BASE_HEIGHT, colBgRoot);
    enum int G_SLICES = 20;
    const float sliceH = cast(float) BASE_HEIGHT / cast(float) G_SLICES;
    foreach (s; 0 .. G_SLICES) {
      const float t = (cast(float) s + 0.5f) / cast(float) G_SLICES;
      const float d1 = (t - 0.30f) * 2.5f;
      const float d2 = (t - 0.72f) * 2.5f;
      const ubyte a1 = cast(ubyte)(exp(-d1 * d1 * 2.0f) * 26.0f);
      const ubyte a2 = cast(ubyte)(exp(-d2 * d2 * 2.2f) * 22.0f);
      if (a1 > 0) { c.fillStyle = RGBA(72, 168, 240, a1); c.fillRect(0, s * sliceH, BASE_WIDTH, sliceH + 0.6f); }
      if (a2 > 0) { c.fillStyle = RGBA(148, 86, 232, a2); c.fillRect(0, s * sliceH, BASE_WIDTH, sliceH + 0.6f); }
    }
  }

  // ===========================================================================
  // 2. Top Dock (`KDR/STEREO` | Preset Browser | STEREO/MONO/SIDE | Phase/Swap | Master)
  // ===========================================================================

  private void drawTopDock(ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale) {
    const float barH = 44.0f, cy = 22.0f, py = 10.0f, ph = 24.0f;
    fillBox(c, 0, 0, BASE_WIDTH, barH, RGBA(7, 9, 14, 245));
    drawHLine(c, 0, BASE_WIDTH, barH, RGBA(214, 228, 255, 48));

    if (_logoFont !is null) {
      cropped.fillText(_logoFont, "KDR/STEREO", snapF(14.5f * scale), 0.35f * scale, colTextBright,
                       snapF(14.0f * scale - cast(float) dirty.min.x),
                       snapF(cy * scale - cast(float) dirty.min.y),
                       HorizontalAlignment.left, VerticalAlignment.center);
    }

    drawVLine(c, 134, 12, barH - 10, RGBA(200, 220, 255, 22));

    // Factory Preset Browser (`x = 140 .. 322`)
    const int pIdx = getIntParam(StereoParam.presetIndex, 0);
    const string pName = (pIdx >= 0 && pIdx < NUM_STEREO_PRESETS) ? stereoPresetNames[pIdx] : "S1 + PS22 Wide";
    drawSoftWell(c, 140, py, 18, ph, 7.0f);
    drawTxt(cropped, dirty, scale, "<", 149, cy, 11.0f, colTextMuted, HorizontalAlignment.center);
    drawSoftWell(c, 160, py, 142, ph, 8.0f);
    drawTxtFit(cropped, dirty, scale, pName, 231, cy, 132, 10.0f, colTextBright, HorizontalAlignment.center);
    drawSoftWell(c, 304, py, 18, ph, 7.0f);
    drawTxt(cropped, dirty, scale, ">", 313, cy, 11.0f, colTextMuted, HorizontalAlignment.center);

    drawVLine(c, 328, 12, barH - 10, RGBA(200, 220, 255, 22));

    // Monitor Solo (`STEREO | MONO | SIDE`, x = 334 .. 494)
    const int mon = getIntParam(StereoParam.monitorMode, 0);
    static immutable string[3] monLbls = ["STEREO", "MONO", "SIDE"];
    static immutable RGBA[3] monCols = [colCyan, colGold, colPurple];
    foreach (i; 0 .. 3) {
      const float mx = 334.0f + cast(float) i * 54.0f;
      const bool act = (mon == i);
      drawGlassPanel(c, mx, py, 50, ph,
                     act ? RGBA(monCols[i].r, monCols[i].g, monCols[i].b, 38) : RGBA(255, 255, 255, 9),
                     act ? RGBA(monCols[i].r, monCols[i].g, monCols[i].b, 145) : RGBA(0, 0, 0, 0), 7.0f);
      drawTxtFit(cropped, dirty, scale, monLbls[i], mx + 25.0f, cy, 44.0f, 9.0f,
                 act ? colTextBright : colTextMuted, HorizontalAlignment.center);
    }

    drawVLine(c, 498, 12, barH - 10, RGBA(200, 220, 255, 22));

    // S1 Swap & Phase Invert pills (`SWAP`, `ØL`, `ØR`, x = 504 .. 678)
    drawLedToggle(c, cropped, dirty, scale, 504, py, 64, ph, "SWAP", getBoolParam(StereoParam.swapLR, false), colCyan);
    drawLedToggle(c, cropped, dirty, scale, 572, py, 50, ph, "ØL", getBoolParam(StereoParam.invL, false), colRose);
    drawLedToggle(c, cropped, dirty, scale, 626, py, 50, ph, "ØR", getBoolParam(StereoParam.invR, false), colRose);

    // MIX (`x = 684 .. 772`) & OUT (`x = 778 .. 898`) & Power (`x = 904 .. 944`)
    char[24] buf;
    drawSoftWell(c, 684, py, 88, ph, 8.0f);
    drawTxt(cropped, dirty, scale, "MIX", 704, cy, 9.5f, colTextDim, HorizontalAlignment.center);
    drawTxtFit(cropped, dirty, scale, fmtPct(getFloatParam(StereoParam.mixPct, 100.0f), buf), 746, cy, 44, 10.0f, colTextBright, HorizontalAlignment.center);

    drawSoftWell(c, 778, py, 120, ph, 8.0f);
    drawSpeakerIcon(c, 794, cy, colTextBright);
    drawTxtFit(cropped, dirty, scale, fmtDb1(getFloatParam(StereoParam.outGainDb, 0.0f), buf), 848, cy, 78, 10.0f, colTextBright, HorizontalAlignment.center);

    const bool byp = getBoolParam(StereoParam.bypass, false);
    drawGlassPanel(c, 904, py, 40, ph,
                   byp ? RGBA(255, 88, 126, 26) : RGBA(86, 214, 255, 26),
                   byp ? RGBA(255, 88, 126, 120) : RGBA(86, 214, 255, 110), 8.0f);
    drawPowerIcon(c, 924, cy, 5.5f, byp ? colTextDim : colCyan);
  }

  // ===========================================================================
  // 3A. Left Hero: iZotope-Style Polar Radar + 360° Lissajous Curve + Correlation
  // ===========================================================================

  private void drawVectorscopePanel(ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale) {
    drawGlassPanel(c, VEC_X, STAGE_Y, VEC_W, STAGE_H, RGBA(11, 13, 22, 198), RGBA(214, 206, 255, 36), 14.0f);

    // Top-bar viewer mode selector pills: `RADAR` | `LISSAJOUS` | `BOTH`
    static immutable string[3] vModes = ["RADAR", "LISSAJOUS", "BOTH"];
    const float pillY = STAGE_Y + 8.0f, pillH = 18.0f;
    const float pillW = 72.0f, pillGap = 5.0f;
    const float pillX0 = VEC_X + (VEC_W - (3.0f * pillW + 2.0f * pillGap)) * 0.5f;
    foreach (i; 0 .. 3) {
      const float px = pillX0 + cast(float) i * (pillW + pillGap);
      const bool act = (_scopeMode == i);
      drawGlassPanel(c, px, pillY, pillW, pillH,
                     act ? RGBA(colCyan.r, colCyan.g, colCyan.b, 42) : RGBA(255, 255, 255, 8),
                     act ? RGBA(colCyan.r, colCyan.g, colCyan.b, 155) : RGBA(200, 216, 255, 22), 6.0f);
      drawTxtFit(cropped, dirty, scale, vModes[i], px + pillW * 0.5f, pillY + pillH * 0.5f, pillW - 8.0f, 8.5f,
                 act ? colTextBright : colTextDim, HorizontalAlignment.center);
    }

    const float cx = VEC_X + VEC_W * 0.5f;

    if (_scopeMode == 1) {
      // -----------------------------------------------------------------------
      // MODE 1: Classic 360° X-Y Lissajous Curve Oscilloscope (4-Quadrant Diamond)
      // -----------------------------------------------------------------------
      const float cy = STAGE_Y + 130.0f;
      const float R  = 82.0f;

      // Concentric circular graticule
      strokeCircle(c, cx, cy, R,        RGBA(200, 216, 255, 34), 1.0f);
      strokeCircle(c, cx, cy, R * 0.66f, RGBA(200, 216, 255, 22), 1.0f);
      strokeCircle(c, cx, cy, R * 0.33f, RGBA(200, 216, 255, 16), 1.0f);

      // Rotated 45° stereo diamond + M/S crosshairs + L/R axes
      const float d45 = R * 0.7071f;
      drawThickLine(c, cx, cy - R, cx + R, cy, 1.0f, RGBA(200, 216, 255, 26));
      drawThickLine(c, cx + R, cy, cx, cy + R, 1.0f, RGBA(200, 216, 255, 26));
      drawThickLine(c, cx, cy + R, cx - R, cy, 1.0f, RGBA(200, 216, 255, 26));
      drawThickLine(c, cx - R, cy, cx, cy - R, 1.0f, RGBA(200, 216, 255, 26));
      drawHLine(c, cx - R, cx + R, cy, RGBA(200, 216, 255, 26));
      drawVLine(c, cx, cy - R, cy + R, RGBA(200, 216, 255, 32));
      drawThickLine(c, cx - d45, cy - d45, cx + d45, cy + d45, 1.0f, RGBA(colCyan.r, colCyan.g, colCyan.b, 48));
      drawThickLine(c, cx + d45, cy - d45, cx - d45, cy + d45, 1.0f, RGBA(colRose.r, colRose.g, colRose.b, 48));

      drawTxt(cropped, dirty, scale, "+M", cx, cy - R - 8.0f, 9.0f, colTextMuted, HorizontalAlignment.center);
      drawTxt(cropped, dirty, scale, "-M", cx, cy + R + 8.0f, 9.0f, colTextDim, HorizontalAlignment.center);
      drawTxt(cropped, dirty, scale, "L", cx - d45 - 10.0f, cy - d45 - 6.0f, 9.5f, colCyan, HorizontalAlignment.center);
      drawTxt(cropped, dirty, scale, "R", cx + d45 + 10.0f, cy - d45 - 6.0f, 9.5f, colRose, HorizontalAlignment.center);
      drawTxt(cropped, dirty, scale, "-S", cx - R - 14.0f, cy, 8.5f, colTextDim, HorizontalAlignment.center);
      drawTxt(cropped, dirty, scale, "+S", cx + R + 14.0f, cy, 8.5f, colTextDim, HorizontalAlignment.center);

      // Luminous 4-quadrant phosphor-persistence Lissajous curve!
      if (_client !is null) {
        const int wr = _client.engine.scopeWriteIdx;
        enum int NPTS = 240;
        float prevX = cx, prevY = cy;
        foreach (i; 0 .. NPTS) {
          const int idx = (wr - NPTS + i) & (StereoEngine.SCOPE_LEN - 1);
          const float l = _client.engine.vecRingL[idx];
          const float r = _client.engine.vecRingR[idx];
          const float side = (r - l) * 0.7071f;
          const float mid  = (l + r) * 0.7071f;
          const float px = cx + clampF(side * 1.15f, -1.0f, 1.0f) * R * 0.92f;
          const float py = cy - clampF(mid  * 1.15f, -1.0f, 1.0f) * R * 0.92f;
          const float age = cast(float) i / cast(float) NPTS;
          const ubyte glowA = cast(ubyte)(16.0f + age * 65.0f);
          const ubyte coreA = cast(ubyte)(32.0f + age * 205.0f);
          if (i > 0) {
            drawThickLine(c, prevX, prevY, px, py, 3.6f, RGBA(colPurple.r, colPurple.g, colPurple.b, glowA));
            drawThickLine(c, prevX, prevY, px, py, 1.5f, RGBA(colCyan.r, colCyan.g, colCyan.b, coreA));
          }
          if (age > 0.78f) fillCircle(c, px, py, 1.6f, RGBA(235, 248, 255, coreA));
          prevX = px; prevY = py;
        }
      }
    } else {
      // -----------------------------------------------------------------------
      // MODE 0 (`RADAR`) & MODE 2 (`BOTH`): iZotope Ozone Polar Level Radar
      // -----------------------------------------------------------------------
      const float cy = STAGE_Y + 214.0f;
      const float R  = 138.0f;

      // Concentric polar radar dB rings + 15° angular spokes
      drawArc(c, cx, cy, R,         PI_F, 2.0f * PI_F, RGBA(200, 216, 255, 34), 1.0f);
      drawArc(c, cx, cy, R * 0.72f, PI_F, 2.0f * PI_F, RGBA(200, 216, 255, 22), 1.0f);
      drawArc(c, cx, cy, R * 0.44f, PI_F, 2.0f * PI_F, RGBA(200, 216, 255, 18), 1.0f);
      drawArc(c, cx, cy, R * 0.20f, PI_F, 2.0f * PI_F, RGBA(200, 216, 255, 14), 1.0f);
      drawHLine(c, cx - R, cx + R, cy, RGBA(200, 216, 255, 30));
      drawVLine(c, cx, cy - R, cy, RGBA(200, 216, 255, 34));

      // Subtle 15° radar grid spokes
      foreach (s; 1 .. 12) {
        if (s == 3 || s == 6 || s == 9) continue;
        const float sa = PI_F + (cast(float) s / 12.0f) * PI_F;
        drawThickLine(c, cx, cy, cx + cos(sa) * R, cy + sin(sa) * R, 0.8f, RGBA(200, 216, 255, 14));
      }
      const float d45 = R * 0.7071f;
      drawThickLine(c, cx, cy, cx - d45, cy - d45, 1.0f, RGBA(colCyan.r, colCyan.g, colCyan.b, 56));
      drawThickLine(c, cx, cy, cx + d45, cy - d45, 1.0f, RGBA(colRose.r, colRose.g, colRose.b, 56));

      drawTxt(cropped, dirty, scale, "L", cx - d45 - 10.0f, cy - d45 - 8.0f, 10.0f, colCyan, HorizontalAlignment.center);
      drawTxt(cropped, dirty, scale, "M", cx, cy - R - 10.0f, 10.0f, colTextMuted, HorizontalAlignment.center);
      drawTxt(cropped, dirty, scale, "R", cx + d45 + 10.0f, cy - d45 - 8.0f, 10.0f, colRose, HorizontalAlignment.center);

      // S1 Soundstage Wedge
      const bool imgOn = getBoolParam(StereoParam.imagerEnabled, true);
      const float wNorm = imgOn ? clampF(getFloatParam(StereoParam.widthPct, 125.0f) * 0.01f, 0.0f, 3.0f) : 1.0f;
      const float rotDeg = imgOn ? getFloatParam(StereoParam.rotDeg, 0.0f) : 0.0f;
      const float asymDeg = imgOn ? getFloatParam(StereoParam.asymDeg, 0.0f) : 0.0f;
      const float halfSpread = clampF(0.25f * PI_F * wNorm, 0.03f, 0.49f * PI_F);
      const float centerAng = 1.5f * PI_F + (rotDeg + asymDeg * 0.5f) * (PI_F / 180.0f);
      const float aL = centerAng - halfSpread;
      const float aR = centerAng + halfSpread;
      c.beginPath();
      c.moveTo(cx, cy);
      enum int WSEGS = 24;
      foreach (k; 0 .. WSEGS + 1) {
        const float a = aL + (aR - aL) * (cast(float) k / cast(float) WSEGS);
        c.lineTo(cx + cos(a) * R, cy + sin(a) * R);
      }
      c.closePath();
      c.fillStyle = RGBA(colCyan.r, colCyan.g, colCyan.b, 16);
      c.fill();
      drawThickLine(c, cx, cy, cx + cos(aL) * R, cy + sin(aL) * R, 1.3f, RGBA(colCyan.r, colCyan.g, colCyan.b, 115));
      drawThickLine(c, cx, cy, cx + cos(aR) * R, cy + sin(aR) * R, 1.3f, RGBA(colRose.r, colRose.g, colRose.b, 115));

      // iZotope Polar Level Radar Petals + Radial Beams + Decaying Peak-Hold Contour!
      if (_client !is null) {
        enum int NB = StereoEngine.RADAR_BINS;

        // 1. Filled luminous radar energy fan (live smoothed bins)
        c.beginPath();
        c.moveTo(cx, cy);
        foreach (b; 0 .. NB) {
          const float a = PI_F + ((cast(float) b + 0.5f) / cast(float) NB) * PI_F;
          const float rv = clampF(_client.engine.radarBins[b], 0.0f, 1.0f) * R * 0.94f;
          c.lineTo(cx + cos(a) * rv, cy + sin(a) * rv);
        }
        c.closePath();
        c.fillStyle = RGBA(colCyan.r, colCyan.g, colCyan.b, 48);
        c.fill();

        // 2. Radial energy spokes colored by angle (cyan L -> bright M -> rose R)
        foreach (b; 0 .. NB) {
          const float rv = clampF(_client.engine.radarBins[b], 0.0f, 1.0f) * R * 0.94f;
          if (rv < 3.0f) continue;
          const float frac = (cast(float) b + 0.5f) / cast(float) NB; // 0 (L-out) .. 0.5 (M) .. 1 (R-out)
          const float a = PI_F + frac * PI_F;
          const RGBA beamCol = (frac < 0.22f || frac > 0.78f) ? colRose
                             : ((frac < 0.48f) ? colCyan : ((frac > 0.52f) ? colPurple : colTextBright));
          drawThickLine(c, cx, cy, cx + cos(a) * rv, cy + sin(a) * rv, 2.2f, RGBA(beamCol.r, beamCol.g, beamCol.b, 135));
        }

        // 3. Crisp decaying Peak-Hold Radar Outer Contour (signature iZotope Polar Level look!)
        float pkPrevX = cx, pkPrevY = cy;
        foreach (b; 0 .. NB) {
          const float frac = (cast(float) b + 0.5f) / cast(float) NB;
          const float a = PI_F + frac * PI_F;
          const float pv = clampF(_client.engine.radarPeak[b], 0.0f, 1.0f) * R * 0.96f;
          const float px = cx + cos(a) * pv;
          const float py = cy + sin(a) * pv;
          if (b > 0) {
            drawThickLine(c, pkPrevX, pkPrevY, px, py, 1.8f, RGBA(colGold.r, colGold.g, colGold.b, 180));
          }
          pkPrevX = px; pkPrevY = py;
        }

        // 4. In `BOTH` mode, overlay live luminous Lissajous curve inside the radar!
        if (_scopeMode == 2) {
          const int wr = _client.engine.scopeWriteIdx;
          enum int NPTS = 160;
          float prevX = cx, prevY = cy;
          foreach (i; 0 .. NPTS) {
            const int idx = (wr - NPTS + i) & (StereoEngine.SCOPE_LEN - 1);
            const float l = _client.engine.vecRingL[idx];
            const float r = _client.engine.vecRingR[idx];
            const float side = (r - l) * 0.7071f;
            const float mid  = (l + r) * 0.7071f;
            const float px = cx + clampF(side, -1.0f, 1.0f) * R * 0.90f;
            const float py = cy - clampF(fabs(mid), 0.0f, 1.0f) * R * 0.90f;
            const float age = cast(float) i / cast(float) NPTS;
            const ubyte alpha = cast(ubyte)(26.0f + age * 185.0f);
            if (i > 0) drawThickLine(c, prevX, prevY, px, py, 1.4f, RGBA(230, 246, 255, alpha));
            prevX = px; prevY = py;
          }
        }
      }
    }

    // Bottom Phase Correlation Meter (`-1 .. 0 .. +1`)
    const float barX = VEC_X + 20.0f, barW = VEC_W - 40.0f, barY = STAGE_Y + STAGE_H - 36.0f;
    drawTxt(cropped, dirty, scale, "CORRELATION", cx, barY - 10.0f, 9.0f, colTextDim, HorizontalAlignment.center);
    drawGlassPanel(c, barX, barY, barW, 10.0f, RGBA(18, 20, 32, 220), RGBA(200, 216, 255, 36), 4.0f);
    const float midX = barX + barW * 0.5f;
    drawVLine(c, midX, barY, barY + 10.0f, RGBA(240, 240, 255, 80));
    const float corrX = midX + clampF(_dispCorr, -1.0f, 1.0f) * (barW * 0.48f);
    const RGBA corrCol = (_dispCorr >= 0.0f) ? colCyan : colRose;
    const float fx0 = (corrX < midX) ? corrX : midX;
    fillBox(c, fx0, barY + 2.0f, fabs(corrX - midX), 6.0f, RGBA(corrCol.r, corrCol.g, corrCol.b, 175));
    fillBox(c, corrX - 2.0f, barY + 1.0f, 4.0f, 8.0f, colTextBright);

    drawTxt(cropped, dirty, scale, "-1", barX + 4.0f, barY + 20.0f, 8.5f, colRose, HorizontalAlignment.left);
    drawTxt(cropped, dirty, scale, "0",  midX, barY + 20.0f, 8.5f, colTextDim, HorizontalAlignment.center);
    drawTxt(cropped, dirty, scale, "+1", barX + barW - 4.0f, barY + 20.0f, 8.5f, colCyan, HorizontalAlignment.center);
  }

  // ===========================================================================
  // 3B. Right Hero: Waves PS22 Alternating L/R Frequency Pan Map + Bass Mono Zone
  // ===========================================================================

  private void drawPs22PanMapPanel(ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale) {
    drawGlassPanel(c, PAN_X, STAGE_Y, PAN_W, STAGE_H, RGBA(11, 13, 22, 198), RGBA(214, 206, 255, 36), 14.0f);

    const float gx0 = PAN_X + 18.0f, gx1 = PAN_X + PAN_W - 18.0f, gw = gx1 - gx0;
    const float gy0 = STAGE_Y + 24.0f, gy1 = STAGE_Y + STAGE_H - 22.0f, gh = gy1 - gy0;
    const float midY = (gy0 + gy1) * 0.5f;

    // Header title
    drawTxt(cropped, dirty, scale, "PS22 STEREO PAN MAP  ·  L / R FREQUENCY DISTRIBUTION",
            gx0, STAGE_Y + 13.0f, 9.5f, colTextMuted, HorizontalAlignment.left);

    // Log frequency gridlines (50 Hz .. 10 kHz)
    static immutable float[7] fGrid = [50, 100, 250, 500, 1000, 3000, 10000];
    static immutable string[7] fLbl = ["50", "100", "250", "500", "1k", "3k", "10k"];
    foreach (i; 0 .. fGrid.length) {
      const float lx = hzToPanX(fGrid[i], gx0, gw);
      drawVLine(c, lx, gy0, gy1, RGBA(210, 214, 248, 20));
      drawTxt(cropped, dirty, scale, fLbl[i], lx, STAGE_Y + STAGE_H - 10.0f, 9.0f, colTextDim, HorizontalAlignment.center);
    }

    // Center C axis + L (top) / R (bottom) labels
    drawHLine(c, gx0, gx1, midY, RGBA(214, 224, 255, 58));
    drawTxt(cropped, dirty, scale, "L", gx0 + 6.0f, gy0 + 10.0f, 10.0f, colCyan, HorizontalAlignment.left);
    drawTxt(cropped, dirty, scale, "C", gx0 + 6.0f, midY - 8.0f, 9.0f, colTextDim, HorizontalAlignment.left);
    drawTxt(cropped, dirty, scale, "R", gx0 + 6.0f, gy1 - 10.0f, 10.0f, colRose, HorizontalAlignment.left);

    // Bass Mono Zone shading (`20 Hz .. monoFreqHz`)
    const bool focOn = getBoolParam(StereoParam.focusEnabled, true);
    const float monoHz = getFloatParam(StereoParam.monoFreqHz, 110.0f);
    const float monoAmt = getFloatParam(StereoParam.monoAmount, 100.0f);
    const float monoX = hzToPanX(monoHz, gx0, gw);
    if (focOn && monoAmt > 1.0f) {
      fillBox(c, gx0, gy0, monoX - gx0, gh, RGBA(colRose.r, colRose.g, colRose.b, cast(ubyte)(14.0f + monoAmt * 0.22f)));
      drawVLine(c, monoX, gy0, gy1, RGBA(colRose.r, colRose.g, colRose.b, 145));
      char[24] mBuf;
      const int mn = snprintf(mBuf.ptr, mBuf.length, "MONO %.0fHz", cast(double) monoHz);
      if (mn > 0) drawTxt(cropped, dirty, scale, mBuf[0 .. mn], monoX + 34.0f, gy0 + 10.0f, 9.0f, colRose, HorizontalAlignment.center);
    }

    // PS22 Frequency Window `[spreadLowHz .. spreadHighHz]` + Alternating Complementary L/R Curve!
    StereoConfig cfg;
    if (_client !is null) cfg = _client.cachedCfg;
    const float loX = hzToPanX(cfg.spreadLowHz, gx0, gw);
    const float hiX = hzToPanX(cfg.spreadHighHz, gx0, gw);
    if (cfg.spreadEnabled && cfg.spreadAmt > 0.5f) {
      drawVLine(c, loX, gy0, gy1, RGBA(colPurple.r, colPurple.g, colPurple.b, 92));
      drawVLine(c, hiX, gy0, gy1, RGBA(colPurple.r, colPurple.g, colPurple.b, 92));

      enum int N = 140;
      float prevX = gx0, prevY = midY;
      foreach (i; 0 .. N) {
        const float frac = cast(float) i / cast(float)(N - 1);
        const float hz = PAN_MIN_HZ * pow(PAN_MAX_HZ / PAN_MIN_HZ, frac);
        const float px = gx0 + frac * gw;
        float pan = StereoEngine.evalPs22PanCurve(hz, cfg);
        // Attenuate pan inside Bass Mono zone so visual matches exact DSP output!
        if (focOn && hz < monoHz) pan *= (1.0f - monoAmt * 0.01f);
        const float py = midY - pan * (gh * 0.42f);
        const RGBA segCol = (pan >= 0.0f) ? colCyan : colRose;

        // Vertical translucent bar from center C axis -> shows alternating L (cyan) / R (rose) bands!
        if (fabs(py - midY) > 1.5f) {
          const float fy = (py < midY) ? py : midY;
          fillBox(c, px - 1.5f, fy, 3.2f, fabs(py - midY), RGBA(segCol.r, segCol.g, segCol.b, 52));
        }
        if (i > 0) {
          drawThickLine(c, prevX, prevY, px, py, 4.5f, RGBA(colPurple.r, colPurple.g, colPurple.b, 32));
          drawThickLine(c, prevX, prevY, px, py, 2.0f, segCol);
        }
        prevX = px; prevY = py;
      }
    }
  }

  // ===========================================================================
  // 4. Compact Single-Row Chrome-Tabbed Satin-Matte Deck (`⏻ IMAGER` | `⏻ SPREADER` | `⏻ HAAS` | `⏻ FOCUS`)
  // ===========================================================================

  private void drawLowerDeck(ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale) {
    const float x0 = VEC_X, w = (PAN_X + PAN_W) - VEC_X; // 894px
    const float tabH = 28.0f, bodyY = DECK_Y + tabH, bodyH = DECK_H - tabH;
    const float dialY = bodyY + 56.0f, dR = 19.5f;
    char[24] buf;

    const bool imgOn  = getBoolParam(StereoParam.imagerEnabled, true);
    const bool sprOn  = getBoolParam(StereoParam.spreadEnabled, true);
    const bool haasOn = getBoolParam(StereoParam.haasEnabled, false);
    const bool focOn  = getBoolParam(StereoParam.focusEnabled, true);
    static immutable string[4] tabNames = ["IMAGER (S1)", "SPREADER (PS22)", "HAAS", "FOCUS"];
    static immutable RGBA[4] tabCols = [colCyan, colPurple, colGold, colRose];
    const bool[4] tabOn = [imgOn, sprOn, haasOn, focOn];
    const RGBA activeCol = tabCols[clampI(_activeTab, 0, 3)];

    drawGlassPanel(c, x0, bodyY + 3.0f, w, bodyH, RGBA(2, 3, 7, 130), RGBA(0, 0, 0, 0), 14.0f);
    drawGlassPanel(c, x0, bodyY, w, bodyH, RGBA(44, 46, 56, 244), RGBA(198, 200, 218, 56), 14.0f);

    const float tabW2 = 148.0f;
    foreach (i; 0 .. 4) {
      const float tx = x0 + cast(float) i * (tabW2 + 5.0f);
      const bool sel = (_activeTab == i);
      const bool on  = tabOn[i];
      const RGBA tc  = tabCols[i];
      if (sel) {
        drawGlassPanel(c, tx, DECK_Y, tabW2, tabH + 8.0f, RGBA(44, 46, 56, 248), RGBA(198, 200, 218, 56), 10.0f);
        fillBox(c, tx + 1.5f, bodyY - 1.0f, tabW2 - 3.0f, 10.0f, RGBA(44, 46, 56, 250));
        if (on) drawThickLine(c, tx + 10.0f, DECK_Y + 1.5f, tx + tabW2 - 10.0f, DECK_Y + 1.5f, 2.2f, tc);
        drawPowerIcon(c, tx + 15.0f, DECK_Y + 14.5f, 4.8f, on ? tc : colTextDim);
        drawTxtFit(cropped, dirty, scale, tabNames[i], tx + 26.0f + (tabW2 - 32.0f) * 0.5f, DECK_Y + 14.5f, tabW2 - 34.0f, 9.8f,
                   on ? colTextBright : colTextMuted, HorizontalAlignment.center);
      } else {
        drawGlassPanel(c, tx, DECK_Y + 3.0f, tabW2, tabH - 4.0f,
                       on ? RGBA(tc.r, tc.g, tc.b, 26) : RGBA(20, 22, 32, 185),
                       on ? RGBA(tc.r, tc.g, tc.b, 115) : RGBA(180, 184, 210, 28), 8.0f);
        drawPowerIcon(c, tx + 15.0f, DECK_Y + 15.0f, 4.6f, on ? tc : colTextDim);
        drawTxtFit(cropped, dirty, scale, tabNames[i], tx + 26.0f + (tabW2 - 32.0f) * 0.5f, DECK_Y + 15.0f, tabW2 - 34.0f, 9.3f,
                   on ? tc : colTextDim, HorizontalAlignment.center);
      }
    }

    // Live Stereo Width Bar right of tabs
    const float barX = x0 + 4.0f * (tabW2 + 5.0f) + 12.0f;
    const float barW = (x0 + w) - barX - 8.0f;
    fillBox(c, barX, DECK_Y + 11.0f, barW, 5.0f, RGBA(14, 15, 24, 195));
    const float fillW = clampF(_dispWidth, 0.0f, 1.0f) * barW;
    if (fillW > 1.0f) fillBox(c, barX, DECK_Y + 11.0f, fillW, 5.0f, activeCol);

    // Single-row 5 dials per tab!
    static immutable float[5] d5 = [100.0f, 272.0f, 444.0f, 616.0f, 788.0f];
    if (_activeTab == 0) {
      drawDial(c, cropped, dirty, scale, x0 + d5[0], dialY, dR, getNormParam(StereoParam.widthPct), false, colCyan,
               "WIDTH", fmtPct(getFloatParam(StereoParam.widthPct, 125.0f), buf));
      drawDial(c, cropped, dirty, scale, x0 + d5[1], dialY, dR, getNormParam(StereoParam.asymDeg), true, colCyan,
               "ASYMMETRY", fmtSignedDeg(getFloatParam(StereoParam.asymDeg, 0.0f), buf));
      drawDial(c, cropped, dirty, scale, x0 + d5[2], dialY, dR, getNormParam(StereoParam.rotDeg), true, colCyan,
               "ROTATION", fmtSignedDeg(getFloatParam(StereoParam.rotDeg, 0.0f), buf));
      drawDial(c, cropped, dirty, scale, x0 + d5[3], dialY, dR, getNormParam(StereoParam.shufflerAmt), false, colCyan,
               "SHUFFLER", fmtPct(getFloatParam(StereoParam.shufflerAmt, 25.0f), buf));
      drawDial(c, cropped, dirty, scale, x0 + d5[4], dialY, dR, getNormParam(StereoParam.shufflerHz), false, colCyan,
               "SHUF FREQ", fmtHz(getFloatParam(StereoParam.shufflerHz, 380.0f), buf));
    } else if (_activeTab == 1) {
      drawDial(c, cropped, dirty, scale, x0 + d5[0], dialY, dR, getNormParam(StereoParam.spreadAmt), false, colPurple,
               "PS22 SPREAD", fmtPct(getFloatParam(StereoParam.spreadAmt, 48.0f), buf));
      drawDial(c, cropped, dirty, scale, x0 + d5[1], dialY, dR, getNormParam(StereoParam.spreadLowHz), false, colPurple,
               "LOW FREQ", fmtHz(getFloatParam(StereoParam.spreadLowHz, 220.0f), buf));
      drawDial(c, cropped, dirty, scale, x0 + d5[2], dialY, dR, getNormParam(StereoParam.spreadHighHz), false, colPurple,
               "HIGH FREQ", fmtHz(getFloatParam(StereoParam.spreadHighHz, 8500.0f), buf));
      drawDial(c, cropped, dirty, scale, x0 + d5[3], dialY, dR, getNormParam(StereoParam.spreadBands), false, colPurple,
               "BANDS", fmtBands(getIntParam(StereoParam.spreadBands, 10), buf));
      drawDial(c, cropped, dirty, scale, x0 + d5[4], dialY, dR, getNormParam(StereoParam.spreadTilt), true, colPurple,
               "L/R TILT", fmtSignedPct(getFloatParam(StereoParam.spreadTilt, 0.0f), buf));
    } else if (_activeTab == 2) {
      drawDial(c, cropped, dirty, scale, x0 + d5[0], dialY, dR, getNormParam(StereoParam.haasMs), true, colGold,
               "HAAS DELAY", fmtSignedMs(getFloatParam(StereoParam.haasMs, 12.0f), buf));
      drawDial(c, cropped, dirty, scale, x0 + d5[1], dialY, dR, getNormParam(StereoParam.haasMix), false, colGold,
               "HAAS MIX", fmtPct(getFloatParam(StereoParam.haasMix, 75.0f), buf));
      drawDial(c, cropped, dirty, scale, x0 + d5[2], dialY, dR, getNormParam(StereoParam.haasLowCutHz), false, colGold,
               "LOW CUT", fmtHz(getFloatParam(StereoParam.haasLowCutHz, 140.0f), buf));
      drawDial(c, cropped, dirty, scale, x0 + d5[3], dialY, dR, getNormParam(StereoParam.haasHighCutHz), false, colGold,
               "HIGH CUT", fmtHz(getFloatParam(StereoParam.haasHighCutHz, 9000.0f), buf));
      drawDial(c, cropped, dirty, scale, x0 + d5[4], dialY, dR, getNormParam(StereoParam.haasModPct), false, colGold,
               "MOD DEPTH", fmtPct(getFloatParam(StereoParam.haasModPct, 18.0f), buf));
    } else {
      drawDial(c, cropped, dirty, scale, x0 + d5[0], dialY, dR, getNormParam(StereoParam.monoFreqHz), false, colRose,
               "BASS MONO", fmtHz(getFloatParam(StereoParam.monoFreqHz, 110.0f), buf));
      drawDial(c, cropped, dirty, scale, x0 + d5[1], dialY, dR, getNormParam(StereoParam.monoAmount), false, colRose,
               "MONO AMT", fmtPct(getFloatParam(StereoParam.monoAmount, 100.0f), buf));
      drawDial(c, cropped, dirty, scale, x0 + d5[2], dialY, dR, getNormParam(StereoParam.balancePct), true, colRose,
               "BALANCE", fmtBal(getFloatParam(StereoParam.balancePct, 0.0f), buf));
      drawDial(c, cropped, dirty, scale, x0 + d5[3], dialY, dR, getNormParam(StereoParam.midGainDb), true, colRose,
               "MID GAIN", fmtDb1(getFloatParam(StereoParam.midGainDb, 0.0f), buf));
      drawDial(c, cropped, dirty, scale, x0 + d5[4], dialY, dR, getNormParam(StereoParam.sideGainDb), true, colRose,
               "SIDE GAIN", fmtDb1(getFloatParam(StereoParam.sideGainDb, 0.0f), buf));
    }
  }

  // ===========================================================================
  // 5. Full-Height Stereo Peak Meter + Preset Dropdown
  // ===========================================================================

  private void drawStereoMeters(ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale) {
    drawGlassPanel(c, METER_X, METER_Y, METER_W, METER_H, RGBA(10, 12, 20, 210), RGBA(214, 206, 255, 36), 8.0f);
    const float barW = 7.0f, barY0 = METER_Y + 18.0f, barH = METER_H - 26.0f;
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
        fillBox(c, xs[ch], sy, barW, segH - 1.0f, (frac < 0.60f) ? colCyan : ((frac < 0.85f) ? colPurple : colRose));
      }
      const float hNorm = ampToMeterNorm(holds[ch]);
      if (hNorm > 0.02f) fillBox(c, xs[ch], barY0 + barH * (1.0f - hNorm), barW, 2.0f, colTextBright);
    }
  }

  private void drawPopupMenu(ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale) {
    if (!_presetMenuOpen) return;
    const float mx = 140.0f, my = 40.0f, mw = 190.0f, rowH = 26.0f;
    const float mh = cast(float) NUM_STEREO_PRESETS * rowH + 12.0f;
    drawGlassPanel(c, mx, my, mw, mh, RGBA(14, 17, 28, 242), RGBA(214, 228, 255, 68), 12.0f);
    const int cur = getIntParam(StereoParam.presetIndex, 0);
    foreach (i; 0 .. NUM_STEREO_PRESETS) {
      const float ry = my + 6.0f + cast(float) i * rowH;
      const float rcy = ry + rowH * 0.5f;
      if (inRect(_hoverX, _hoverY, mx + 5, ry + 1, mw - 10, rowH - 2)) {
        drawGlassPanel(c, mx + 5, ry + 1, mw - 10, rowH - 2, RGBA(255, 255, 255, 22), RGBA(255, 255, 255, 50), 7.0f);
      }
      if (i == cur) fillCircle(c, mx + 15, rcy, 2.5f, colCyan);
      drawTxtFit(cropped, dirty, scale, stereoPresetNames[i], mx + 26, rcy, mw - 34, 10.5f,
                 (i == cur) ? colTextBright : colTextMuted, HorizontalAlignment.left);
    }
  }

  // ===========================================================================
  // 6. Mouse Interaction
  // ===========================================================================

  Click handleMouseClick(float x, float y, int button, bool dbl, MouseState mstate) {
    _hoverX = x; _hoverY = y;

    if (_presetMenuOpen) {
      const float mx = 140.0f, my = 40.0f, mw = 190.0f, rowH = 26.0f;
      const float mh = cast(float) NUM_STEREO_PRESETS * rowH + 12.0f;
      if (inRect(x, y, mx, my, mw, mh)) {
        const int idx = cast(int)((y - (my + 6.0f)) / rowH);
        if (idx >= 0 && idx < NUM_STEREO_PRESETS && _client !is null) _client.applyFactoryPreset(idx);
      }
      _presetMenuOpen = false;
      return Click.handled;
    }

    if (y <= 44.0f) {
      if (inRect(x, y, 140, 10, 18, 24) && _client !is null) { _client.applyFactoryPreset(getIntParam(StereoParam.presetIndex, 0) - 1); return Click.handled; }
      if (inRect(x, y, 160, 10, 142, 24)) { _presetMenuOpen = true; return Click.handled; }
      if (inRect(x, y, 304, 10, 18, 24) && _client !is null) { _client.applyFactoryPreset(getIntParam(StereoParam.presetIndex, 0) + 1); return Click.handled; }
      foreach (i; 0 .. 3) {
        if (inRect(x, y, 334.0f + cast(float) i * 54.0f, 10, 50, 24)) { setIntParam(StereoParam.monitorMode, i); return Click.handled; }
      }
      if (inRect(x, y, 504, 10, 64, 24)) { toggleBool(StereoParam.swapLR); return Click.handled; }
      if (inRect(x, y, 572, 10, 50, 24)) { toggleBool(StereoParam.invL); return Click.handled; }
      if (inRect(x, y, 626, 10, 50, 24)) { toggleBool(StereoParam.invR); return Click.handled; }
      if (inRect(x, y, 684, 10, 88, 24)) return startParamDrag(StereoParam.mixPct, y, dbl);
      if (inRect(x, y, 778, 10, 120, 24)) return startParamDrag(StereoParam.outGainDb, y, dbl);
      if (inRect(x, y, 904, 10, 40, 24)) { toggleBool(StereoParam.bypass); return Click.handled; }
      return Click.handled;
    }

    // Vectorscope viewer mode selector pills (`RADAR` | `LISSAJOUS` | `BOTH`)
    {
      const float pillY = STAGE_Y + 8.0f, pillH = 18.0f;
      const float pillW = 72.0f, pillGap = 5.0f;
      const float pillX0 = VEC_X + (VEC_W - (3.0f * pillW + 2.0f * pillGap)) * 0.5f;
      foreach (i; 0 .. 3) {
        const float px = pillX0 + cast(float) i * (pillW + pillGap);
        if (inRect(x, y, px, pillY, pillW, pillH)) { _scopeMode = i; return Click.handled; }
      }
    }

    // Tabs (`⏻ IMAGER` | `⏻ SPREADER` | `⏻ HAAS` | `⏻ FOCUS`)
    const float x0 = VEC_X, tabW2 = 148.0f, tabH = 28.0f;
    static immutable int[4] tabPwr = [
      StereoParam.imagerEnabled,
      StereoParam.spreadEnabled,
      StereoParam.haasEnabled,
      StereoParam.focusEnabled,
    ];
    foreach (i; 0 .. 4) {
      const float tx = x0 + cast(float) i * (tabW2 + 5.0f);
      if (inRect(x, y, tx, DECK_Y, 26.0f, tabH)) { toggleBool(tabPwr[i]); return Click.handled; }
      if (inRect(x, y, tx + 26.0f, DECK_Y, tabW2 - 26.0f, tabH)) { _activeTab = i; return Click.handled; }
    }

    const float dialY = DECK_Y + tabH + 56.0f;
    static immutable float[5] d5 = [100.0f, 272.0f, 444.0f, 616.0f, 788.0f];
    if (_activeTab == 0) {
      if (hitDial(x, y, x0 + d5[0], dialY)) return startParamDrag(StereoParam.widthPct, y, dbl);
      if (hitDial(x, y, x0 + d5[1], dialY)) return startParamDrag(StereoParam.asymDeg, y, dbl);
      if (hitDial(x, y, x0 + d5[2], dialY)) return startParamDrag(StereoParam.rotDeg, y, dbl);
      if (hitDial(x, y, x0 + d5[3], dialY)) return startParamDrag(StereoParam.shufflerAmt, y, dbl);
      if (hitDial(x, y, x0 + d5[4], dialY)) return startParamDrag(StereoParam.shufflerHz, y, dbl);
    } else if (_activeTab == 1) {
      if (hitDial(x, y, x0 + d5[0], dialY)) return startParamDrag(StereoParam.spreadAmt, y, dbl);
      if (hitDial(x, y, x0 + d5[1], dialY)) return startParamDrag(StereoParam.spreadLowHz, y, dbl);
      if (hitDial(x, y, x0 + d5[2], dialY)) return startParamDrag(StereoParam.spreadHighHz, y, dbl);
      if (hitDial(x, y, x0 + d5[3], dialY)) return startParamDrag(StereoParam.spreadBands, y, dbl);
      if (hitDial(x, y, x0 + d5[4], dialY)) return startParamDrag(StereoParam.spreadTilt, y, dbl);
    } else if (_activeTab == 2) {
      if (hitDial(x, y, x0 + d5[0], dialY)) return startParamDrag(StereoParam.haasMs, y, dbl);
      if (hitDial(x, y, x0 + d5[1], dialY)) return startParamDrag(StereoParam.haasMix, y, dbl);
      if (hitDial(x, y, x0 + d5[2], dialY)) return startParamDrag(StereoParam.haasLowCutHz, y, dbl);
      if (hitDial(x, y, x0 + d5[3], dialY)) return startParamDrag(StereoParam.haasHighCutHz, y, dbl);
      if (hitDial(x, y, x0 + d5[4], dialY)) return startParamDrag(StereoParam.haasModPct, y, dbl);
    } else {
      if (hitDial(x, y, x0 + d5[0], dialY)) return startParamDrag(StereoParam.monoFreqHz, y, dbl);
      if (hitDial(x, y, x0 + d5[1], dialY)) return startParamDrag(StereoParam.monoAmount, y, dbl);
      if (hitDial(x, y, x0 + d5[2], dialY)) return startParamDrag(StereoParam.balancePct, y, dbl);
      if (hitDial(x, y, x0 + d5[3], dialY)) return startParamDrag(StereoParam.midGainDb, y, dbl);
      if (hitDial(x, y, x0 + d5[4], dialY)) return startParamDrag(StereoParam.sideGainDb, y, dbl);
    }
    return Click.unhandled;
  }

  void handleMouseMove(float x, float y) { _hoverX = x; _hoverY = y; }
  void handleMouseDrag(float x, float y, MouseState mstate) {
    _hoverX = x; _hoverY = y;
    if (_dragParamIdx >= 0) {
      const double sens = mstate.shiftPressed ? 0.0018 : 0.0055;
      setNormParam(_dragParamIdx, _dragStartNorm + cast(double)(_dragStartY - y) * sens);
    }
  }
  void handleStopDrag() { _dragParamIdx = -1; }
  void handleMouseExit() { _hoverX = -100.0f; _hoverY = -100.0f; }

  private Click startParamDrag(int idx, float y, bool dbl) {
    if (dbl && idx >= 0 && idx < cast(int) _params.length) {
      setNormParam(idx, _params[idx].getNormalizedDefault());
      return Click.handled;
    }
    _dragParamIdx = idx;
    _dragStartNorm = getNormParam(idx);
    _dragStartY = y;
    return Click.handled;
  }

  // ===========================================================================
  // 7. Helpers & Vector Primitives
  // ===========================================================================

  private static float hzToPanX(float hz, float x0, float w) pure @nogc nothrow @safe {
    hz = clampF(hz, PAN_MIN_HZ, PAN_MAX_HZ);
    return x0 + (log(hz / PAN_MIN_HZ) / log(PAN_MAX_HZ / PAN_MIN_HZ)) * w;
  }
  private static float ampToMeterNorm(float amp) pure @nogc nothrow @safe {
    if (amp <= 1e-5f) return 0.0f;
    float db = 20.0f * log10(amp);
    if (db < -60.0f) return 0.0f; if (db > 6.0f) db = 6.0f;
    return (db + 60.0f) / 66.0f;
  }
  private static bool hitDial(float px, float py, float cx, float cy) pure @nogc nothrow @safe {
    return (px - cx) * (px - cx) + (py - cy) * (py - cy) <= 30.0f * 30.0f;
  }
  private static bool inRect(float px, float py, float x, float y, float w, float h) pure @nogc nothrow @safe {
    return px >= x && px <= x + w && py >= y && py <= y + h;
  }
  private static float clampF(float v, float lo, float hi) pure @nogc nothrow @safe { return (v < lo) ? lo : ((v > hi) ? hi : v); }
  private static int clampI(int v, int lo, int hi) pure @nogc nothrow @safe { return (v < lo) ? lo : ((v > hi) ? hi : v); }
  private static float snapF(float v) pure @nogc nothrow @safe { return (v >= 0.0f) ? cast(float) cast(int)(v + 0.5f) : -cast(float) cast(int)(-v + 0.5f); }
  private static float snapToScale(float v, float sc) pure @nogc nothrow @safe { return (sc > 0.0f) ? (snapF(v * sc) / sc) : snapF(v); }
  private static float physBorder(float sc) pure @nogc nothrow @safe { return (sc > 0.0f) ? (((sc >= 1.8f) ? 2.0f : 1.0f) / sc) : 1.0f; }

  private void fillBox(ref Canvas c, float x, float y, float w, float h, RGBA col) const {
    const float sc = (_renderScale > 0.0f) ? _renderScale : 1.0f;
    const float x0 = snapToScale(x, sc), y0 = snapToScale(y, sc), x1 = snapToScale(x + w, sc), y1 = snapToScale(y + h, sc);
    if (x1 <= x0 || y1 <= y0) return;
    c.fillStyle = col; c.fillRect(x0, y0, x1 - x0, y1 - y0);
  }
  private void drawHLine(ref Canvas c, float x0, float x1, float y, RGBA col) const {
    const float sc = (_renderScale > 0.0f) ? _renderScale : 1.0f;
    const float sx0 = snapToScale(x0, sc), sx1 = snapToScale(x1, sc), sy = snapToScale(y, sc);
    if (sx1 <= sx0) return;
    c.fillStyle = col; c.fillRect(sx0, sy, sx1 - sx0, physBorder(sc));
  }
  private void drawVLine(ref Canvas c, float x, float y0, float y1, RGBA col) const {
    const float sc = (_renderScale > 0.0f) ? _renderScale : 1.0f;
    const float sx = snapToScale(x, sc), sy0 = snapToScale(y0, sc), sy1 = snapToScale(y1, sc);
    if (sy1 <= sy0) return;
    c.fillStyle = col; c.fillRect(sx, sy0, physBorder(sc), sy1 - sy0);
  }
  private void fillCircle(ref Canvas c, float cx, float cy, float r, RGBA col) const {
    const float sc = (_renderScale > 0.0f) ? _renderScale : 1.0f;
    c.fillStyle = col; c.fillCircle(snapToScale(cx, sc), snapToScale(cy, sc), r);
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
    c.closePath(); c.fillStyle = col; c.fill();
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
    c.closePath(); c.fillStyle = col; c.fill();
  }
  private static void pathRoundedRect(ref Canvas c, float x, float y, float w, float h, float rad) {
    float r = rad;
    if (r > w * 0.5f) r = w * 0.5f; if (r > h * 0.5f) r = h * 0.5f; if (r < 0.5f) r = 0.5f;
    enum int COR = 6;
    c.beginPath();
    foreach (i; 0 .. COR + 1) {
      const float a = PI_F + 0.5f * PI_F * (cast(float) i / cast(float) COR);
      const float px = (x + r) + cos(a) * r, py = (y + r) + sin(a) * r;
      if (i == 0) c.moveTo(px, py); else c.lineTo(px, py);
    }
    foreach (i; 0 .. COR + 1) { const float a = 1.5f * PI_F + 0.5f * PI_F * (cast(float) i / cast(float) COR); c.lineTo((x + w - r) + cos(a) * r, (y + r) + sin(a) * r); }
    foreach (i; 0 .. COR + 1) { const float a = 0.0f + 0.5f * PI_F * (cast(float) i / cast(float) COR); c.lineTo((x + w - r) + cos(a) * r, (y + h - r) + sin(a) * r); }
    foreach (i; 0 .. COR + 1) { const float a = 0.5f * PI_F + 0.5f * PI_F * (cast(float) i / cast(float) COR); c.lineTo((x + r) + cos(a) * r, (y + h - r) + sin(a) * r); }
    c.closePath();
  }
  private void drawGlassPanel(ref Canvas c, float x, float y, float w, float h, RGBA fill, RGBA border, float rad = 12.0f) const {
    const float sc = (_renderScale > 0.0f) ? _renderScale : 1.0f;
    const float sx = snapToScale(x, sc), sy = snapToScale(y, sc), sw = snapToScale(x + w, sc) - sx, sh = snapToScale(y + h, sc) - sy;
    if (sw <= 2.0f || sh <= 2.0f) return;
    const float bw = physBorder(sc);
    pathRoundedRect(c, sx, sy, sw, sh, rad); c.fillStyle = fill; c.fill();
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
  private void drawSoftWell(ref Canvas c, float x, float y, float w, float h, float rad = 8.0f) const {
    const bool hov = inRect(_hoverX, _hoverY, x, y, w, h);
    drawGlassPanel(c, x, y, w, h, hov ? RGBA(255, 255, 255, 24) : RGBA(255, 255, 255, 10), hov ? RGBA(255, 255, 255, 54) : RGBA(0, 0, 0, 0), rad);
  }
  private void drawLedToggle(ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale, float x, float y, float w, float h, string label, bool on, RGBA accent) {
    drawSoftWell(c, x, y, w, h, 8.0f);
    fillCircle(c, x + 11.0f, y + h * 0.5f, 2.3f, on ? accent : colLedOff);
    drawTxtFit(cropped, dirty, scale, label, x + (w + 14.0f) * 0.5f, y + h * 0.5f, w - 20.0f, 9.5f, on ? colTextBright : colTextMuted, HorizontalAlignment.center);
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
    c.closePath(); c.fillStyle = col; c.fill();
    drawArc(c, cx + 1.5f, cy, 3.6f, -0.35f * PI_F, 0.35f * PI_F, col, 1.2f);
    drawArc(c, cx + 1.5f, cy, 6.0f, -0.35f * PI_F, 0.35f * PI_F, RGBA(col.r, col.g, col.b, 150), 1.1f);
  }
  private void drawDial(ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale,
                        float cx, float cy, float r, double normValD, bool bipolar, RGBA accent,
                        string label, const(char)[] valueText) {
    float nv = clampF(cast(float) normValD, 0.0f, 1.0f);
    const float startAng = 0.75f * PI_F, sweepAng = 1.50f * PI_F, valAng = startAng + nv * sweepAng;
    const float sc = (_renderScale > 0.0f) ? _renderScale : 1.0f;
    cx = snapToScale(cx, sc); cy = snapToScale(cy, sc);
    fillCircle(c, cx, cy, r - 3.5f, RGBA(12, 16, 26, 155));
    strokeCircle(c, cx, cy, r - 3.5f, RGBA(210, 228, 255, 76), physBorder(sc));
    drawArc(c, cx, cy, r, startAng, startAng + sweepAng, RGBA(110, 128, 168, 52), 3.0f);
    if (bipolar) {
      const float midAng = startAng + 0.5f * sweepAng;
      if (valAng >= midAng) drawArc(c, cx, cy, r, midAng, valAng, accent, 3.2f);
      else drawArc(c, cx, cy, r, valAng, midAng, accent, 3.2f);
    } else if (nv > 0.005f) drawArc(c, cx, cy, r, startAng, valAng, accent, 3.2f);
    drawThickLine(c, cx + cos(valAng) * (r * 0.32f), cy + sin(valAng) * (r * 0.32f),
                  cx + cos(valAng) * (r - 4.5f), cy + sin(valAng) * (r - 4.5f), 2.0f, colTextBright);
    drawTxt(cropped, dirty, scale, label, cx, cy - r - 8.0f, 10.5f, colTextMuted, HorizontalAlignment.center, VerticalAlignment.baseline);
    drawTxt(cropped, dirty, scale, valueText, cx, cy + r + 15.0f, 11.0f, colTextBright, HorizontalAlignment.center, VerticalAlignment.baseline);
  }
  private void drawTxt(ImageRef!RGBA cropped, box2i dirty, float scale, const(char)[] text, float lx, float ly, float sizePx, RGBA col,
                       HorizontalAlignment hAlign, VerticalAlignment vAlign = VerticalAlignment.center) {
    if (_font is null || text.length == 0) return;
    float scaledPx = snapF(((sizePx < 10.0f) ? 10.0f : sizePx) * scale);
    if (scaledPx < 8.5f) scaledPx = 8.5f;
    cropped.fillText(_font, text, scaledPx, 0.25f * scale, col,
                     snapF(lx * scale - cast(float) dirty.min.x), snapF(ly * scale - cast(float) dirty.min.y), hAlign, vAlign);
  }
  private void drawTxtFit(ImageRef!RGBA cropped, box2i dirty, float scale, const(char)[] text, float lx, float ly, float maxW, float sizePx, RGBA col, HorizontalAlignment hAlign) {
    if (_font is null || text.length == 0) return;
    float scaledPx = snapF(((sizePx < 10.0f) ? 10.0f : sizePx) * scale);
    if (scaledPx < 8.5f) scaledPx = 8.5f;
    const float lsp = 0.25f * scale, maxPhys = maxW * scale;
    if (maxPhys > 4.0f) {
      const box2i b = _font.measureText(text, scaledPx, lsp);
      if (b.width > maxPhys && b.width > 0) {
        scaledPx = snapF(scaledPx * (maxPhys / cast(float) b.width));
        if (scaledPx < 8.0f) scaledPx = 8.0f;
      }
    }
    cropped.fillText(_font, text, scaledPx, lsp, col,
                     snapF(lx * scale - cast(float) dirty.min.x), snapF(ly * scale - cast(float) dirty.min.y), hAlign, VerticalAlignment.center);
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
  private void toggleBool(int idx) { setBoolParam(idx, !getBoolParam(idx, false)); }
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
      if (v < p.minValue()) v = p.minValue(); if (v > p.maxValue()) v = p.maxValue();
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

  private static const(char)[] fmtPct(float v, ref char[24] b) { const int n = snprintf(b.ptr, b.length, "%.0f%%", cast(double) v); return (n > 0) ? b[0 .. n] : "0%"; }
  private static const(char)[] fmtSignedPct(float v, ref char[24] b) { const int n = snprintf(b.ptr, b.length, "%+.0f%%", cast(double) v); return (n > 0) ? b[0 .. n] : "0%"; }
  private static const(char)[] fmtSignedDeg(float v, ref char[24] b) { const int n = snprintf(b.ptr, b.length, "%+.0f°", cast(double) v); return (n > 0) ? b[0 .. n] : "0°"; }
  private static const(char)[] fmtSignedMs(float v, ref char[24] b) { const int n = snprintf(b.ptr, b.length, "%+.1f ms", cast(double) v); return (n > 0) ? b[0 .. n] : "0.0 ms"; }
  private static const(char)[] fmtDb1(float v, ref char[24] b) { const int n = snprintf(b.ptr, b.length, "%+.1f dB", cast(double) v); return (n > 0) ? b[0 .. n] : "0.0 dB"; }
  private static const(char)[] fmtBands(int v, ref char[24] b) { const int n = snprintf(b.ptr, b.length, "%dx", v); return (n > 0) ? b[0 .. n] : "10x"; }
  private static const(char)[] fmtHz(float v, ref char[24] b) {
    const int n = (v >= 1000.0f) ? snprintf(b.ptr, b.length, "%.1fk", cast(double)(v * 0.001f))
                                 : snprintf(b.ptr, b.length, "%.0f Hz", cast(double) v);
    return (n > 0) ? b[0 .. n] : "1k";
  }
  private static const(char)[] fmtBal(float v, ref char[24] b) {
    const int n = (fabs(v) < 1.0f) ? snprintf(b.ptr, b.length, "C")
      : ((v < 0.0f) ? snprintf(b.ptr, b.length, "%.0fL", cast(double)(-v)) : snprintf(b.ptr, b.length, "%.0fR", cast(double) v));
    return (n > 0) ? b[0 .. n] : "C";
  }

private:
  StereoClient _client;
  Parameter[] _params;
  bool _hasClient = false;
  Font _font;
  Font _logoFont;
  StereoCanvasOverlay _overlay;
  UIWindowResizer _resizer;

  bool _presetMenuOpen = false;
  int _activeTab = 0; // 0 = IMAGER (S1), 1 = SPREADER (PS22), 2 = HAAS, 3 = FOCUS
  int _scopeMode = 2; // 0 = RADAR (iZotope Polar Level), 1 = LISSAJOUS (360° X-Y), 2 = BOTH
  int _dragParamIdx = -1;
  double _dragStartNorm = 0.0;
  float _dragStartY = 0.0f;

  float _hoverX = -100.0f, _hoverY = -100.0f;
  float _renderScale = 1.0f;
  double _animTime = 0.0;

  float _dispOutL = 0.0f, _dispOutR = 0.0f;
  float _holdOutL = 0.0f, _holdOutR = 0.0f;
  float _dispCorr = 1.0f, _dispWidth = 0.4f;
}

// =============================================================================
// Offscreen GUI Unit Test + Preview Capture (`KDR_STEREO_DUMP_PREVIEW`)
// =============================================================================

unittest {
  import dplug.client : TimeInfo;
  import core.stdc.stdlib : getenv;
  import core.stdc.stdio : fopen, fwrite, fclose, fprintf;

  auto client = new StereoClient();
  client.reset(48000.0, 256, 2, 2);
  client.applyFactoryPreset(0); // "S1 + PS22 Wide" showcase!
  auto gui = mallocNew!StereoGUI(client, client.params());
  scope(exit) destroyFree(gui);

  // Pump a rich stereo chord through StereoClient so Vectorscope + Correlation + Meters blaze!
  float[256] inL, inR, outL, outR;
  const(float)*[2] inPtrs = [inL.ptr, inR.ptr];
  float*[2] outPtrs = [outL.ptr, outR.ptr];
  TimeInfo ti; ti.tempo = 128.0;

  gui.testResize(DEFAULT_WIDTH, DEFAULT_HEIGHT);
  foreach (blk; 0 .. 20) {
    foreach (i; 0 .. 256) {
      const float t = cast(float)(blk * 256 + i) / 48000.0f;
      inL[i] = 0.30f * sin(2.0f * PI_F * 220.0f * t) + 0.22f * sin(2.0f * PI_F * 554.0f * t + 0.4f);
      inR[i] = 0.30f * sin(2.0f * PI_F * 220.0f * t) + 0.22f * sin(2.0f * PI_F * 659.0f * t + 1.1f);
    }
    client.processAudio(inPtrs[], outPtrs[], 256, ti);
    gui.testAnimate(0.02, cast(double) blk * 0.02);
  }

  gui.testDraw();
  assert(gui.testFramebuffer().w == DEFAULT_WIDTH && gui.testFramebuffer().h == DEFAULT_HEIGHT);

  if (auto dumpDir = getenv("KDR_STEREO_DUMP_PREVIEW")) {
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
    dumpPpm("stereo_both_imager.ppm");

    // 2. Click `RADAR` pill (logical x=100, y=71 -> phys x=58, y=41) + `SPREADER (PS22)` tab (logical x=250, y=372 -> phys x=146, y=217)
    gui.testClick(58, 41);
    gui.testClick(146, 217);
    gui.testDraw();
    dumpPpm("stereo_radar_spreader.ppm");

    // 3. Load "Haas Guitar Double" preset, pump audio, click `LISSAJOUS` pill (logical x=178, y=71 -> phys x=104, y=41) + `HAAS` tab (logical x=400, y=372 -> phys x=233, y=217)
    client.applyFactoryPreset(2);
    foreach (blk; 0 .. 12) {
      client.processAudio(inPtrs[], outPtrs[], 256, ti);
      gui.testAnimate(0.02, 0.5 + cast(double) blk * 0.02);
    }
    gui.testClick(104, 41);
    gui.testClick(233, 217);
    gui.testDraw();
    dumpPpm("stereo_lissajous_haas.ppm");
  }
}
