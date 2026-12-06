/**
 * FetGUI: Ultra-compact 560x295 KDR Obsidian / Whiteface UI for kdr-fet1176.
 *
 * Reuses `kdr.ui` primitives and shared seamless gradient Stereo Peak Meter (`drawStereoPeakMeter`).
 * Features:
 * - Blackface / Whiteface studio faceplate theme toggle (`BLACK` / `WHITE`)
 * - Left: Warm Backlit Analog Needle VU Meter (`GR` | `OUT` | `IN`) voiced by circuit (`BLACK` / `BLUE` / `SILVER`)
 * - Right: Real-Time Scrolling Waveform + Downward GR (rose) & Upward Lift (mint) History + 3-Band L/M/H meters
 * - Bottom Satin-Matte Deck (`MAIN` | `UPWARD / 3-BAND` | `ANALOG & SC`) + Always-Visible `4:1..ALL` Ratio Strip
 *
 * Copyright: kdr 2026.
 * License: Boost License 1.0.
 */
module kdr.fet1176.gui;

import core.stdc.stdio : snprintf;
import std.math : cos, sin, exp, log10, fabs, PI;

import dplug.core.nogc : mallocNew, destroyFree;
import dplug.client.params : Parameter, IParameterListener;
import dplug.math.box : box2i, rectangle;
import dplug.graphics : ImageRef, RGBA, Font, HorizontalAlignment, VerticalAlignment, fillText, toRef, cropImageRef;
import dplug.canvas : Canvas;
import dplug.gui : GUIGraphics, UIElement, UIContext, flagPBR, flagRaw, flagAnimated, Click, MouseState,
  makeSizeConstraintsDiscrete;
import dplug.flatwidgets.windowresizer : UIWindowResizer;
version (unittest) import dplug.window.window : MouseButton, WindowPixelFormat;

import ui = kdr.ui;
import kdr.ui : clampF, clampI, snapF, snapToScale, physBorder, inRect, hitDial, drawThickLine, drawArc,
  drawPowerIcon, fmtPct, fmtDb1, fmtHz,
  colBgRoot, colTextBright, colTextMuted, colTextDim,
  colCyan, colPurple, colRose, colGold, colMint, colRedAlert;
import kdr.fet1176.params;
import kdr.fet1176.presets : fetPresetNames;
import kdr.fet1176.dsp : FetEngine;
import kdr.fet1176.client : FetClient;

private enum float PI_F = cast(float) PI;

private enum int BASE_WIDTH     = 960;
private enum int BASE_HEIGHT    = 506;
private enum int DEFAULT_WIDTH  = 560;
private enum int DEFAULT_HEIGHT = 295;

// Unified frameless upper display zones (`y = 48 .. 346`):
// Left: In/Out Curve | Waveform+GR+Upward  ||  Right (classic hardware trio): RATIO [4] | Analog VU | METER [4]
private enum float STAGE_Y  = 48.0f;
private enum float STAGE_H  = 298.0f;
private enum float CURVE_X  = 14.0f;
private enum float CURVE_W  = 186.0f;
private enum float WAVE_X   = 206.0f;
private enum float WAVE_W   = 342.0f;
private enum float RATIO_X  = 554.0f;
private enum float RATIO_W  = 54.0f;
private enum float VU_X     = 612.0f;
private enum float VU_W     = 240.0f;
private enum float MTRBTN_X = 856.0f;
private enum float MTRBTN_W = 54.0f;

private enum float METER_X = 922.0f;
private enum float METER_Y = 52.0f;
private enum float METER_W = 24.0f;
private enum float METER_H = 440.0f;

// Floating Synth2-style satin-matte control pane (zero protruding tab seams!)
private enum float DECK_X  = 16.0f;
private enum float DECK_W  = 894.0f;
private enum float DECK_Y  = 354.0f;
private enum float DECK_H  = 138.0f;

private class FetCanvasOverlay : UIElement {
public:
  @nogc nothrow:

  this(UIContext context, FetGUI host) {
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
  FetGUI _host;
  Canvas _canvas;
}

class FetGUI : GUIGraphics, IParameterListener {
public:
nothrow @nogc:

  this(FetClient client, Parameter[] params) {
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

    _overlay = mallocNew!FetCanvasOverlay(context(), this);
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
      _dispGrDb = _dispGrDb * 0.72f + _client.engine.meterGrDb * 0.28f;
      _dispUpDb = _dispUpDb * 0.72f + _client.engine.meterUpDb * 0.28f;
      _dispVuDb = _dispVuDb * 0.65f + _client.engine.vuNeedleDb * 0.35f;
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
      drawUnifiedDisplayFrame(canvas);
      drawTransferCurvePanel(canvas, cropped, rect, scale);
      drawWaveformGrPanel(canvas, cropped, rect, scale);
      drawRatioColumn(canvas, cropped, rect, scale);
      drawAnalogVuPanel(canvas, cropped, rect, scale);
      drawMeterButtonColumn(canvas, cropped, rect, scale);
      drawLowerDeck(canvas, cropped, rect, scale);
      ui.drawStereoPeakMeter(canvas, _font, cropped, rect, scale,
                             METER_X, METER_Y, METER_W, METER_H,
                             _dispOutL, _dispOutR, _holdOutL, _holdOutR, isWhiteFace());
      drawPopupMenu(canvas, cropped, rect, scale);
    }
  }

  private bool isWhiteFace() const {
    return getIntParam(FetParam.faceMode, 0) == FetFaceMode.whiteFace;
  }

  private RGBA circuitAccent() const {
    const int cm = getIntParam(FetParam.circuitMode, 0);
    if (cm == 1) return RGBA(68, 156, 255, 255);  // BLUE
    if (cm == 2) return isWhiteFace() ? RGBA(46, 138, 186, 255) : RGBA(186, 224, 246, 255); // SILVER
    return isWhiteFace() ? RGBA(214, 132, 28, 255) : colGold; // BLACK
  }

  private RGBA themeTextPrimary() const { return isWhiteFace() ? RGBA(22, 26, 38, 255) : colTextBright; }
  private RGBA themeTextMuted()   const { return isWhiteFace() ? RGBA(84, 92, 112, 255) : colTextMuted; }
  private RGBA themeTextDim()     const { return isWhiteFace() ? RGBA(116, 124, 142, 255) : colTextDim; }

  // ===========================================================================
  // 1. Blackface (Obsidian) / Whiteface (Brushed Studio Ivory-Aluminum) Backdrop
  // ===========================================================================

  private void drawBackdrop(ref Canvas c) const {
    const bool wf = isWhiteFace();
    const RGBA acc = circuitAccent();
    fillBox(c, 0, 0, BASE_WIDTH, BASE_HEIGHT, wf ? RGBA(230, 234, 242, 255) : RGBA(5, 6, 10, 255));
    enum int G_SLICES = 20;
    const float sliceH = cast(float) BASE_HEIGHT / cast(float) G_SLICES;
    foreach (s; 0 .. G_SLICES) {
      const float t = (cast(float) s + 0.5f) / cast(float) G_SLICES;
      if (wf) {
        const ubyte shade = cast(ubyte)(t * 14.0f);
        if (shade > 0) { c.fillStyle = RGBA(140, 150, 174, shade); c.fillRect(0, s * sliceH, BASE_WIDTH, sliceH + 0.6f); }
      } else {
        const float d1 = (t - 0.30f) * 2.6f;
        const ubyte a1 = cast(ubyte)(exp(-d1 * d1 * 2.4f) * 14.0f);
        if (a1 > 0) { c.fillStyle = RGBA(acc.r, acc.g, acc.b, a1); c.fillRect(0, s * sliceH, BASE_WIDTH, sliceH + 0.6f); }
      }
    }
  }

  // ===========================================================================
  // 2. Top Dock (`KDR/FET1176` | Preset | BLACK/BLUE/SILVER | 3-BAND | FACE | OS | AUTO | ⏻)
  // ===========================================================================

  private void drawTopDock(ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale) {
    const float barH = 44.0f, cy = 22.0f, py = 10.0f, ph = 24.0f;
    const bool wf = isWhiteFace();
    const RGBA acc = circuitAccent();
    const RGBA txtHi = themeTextPrimary();
    const RGBA txtMu = themeTextMuted();

    fillBox(c, 0, 0, BASE_WIDTH, barH, wf ? RGBA(242, 245, 250, 250) : RGBA(7, 9, 14, 245));
    drawHLine(c, 0, BASE_WIDTH, barH, wf ? RGBA(120, 130, 152, 95) : RGBA(214, 228, 255, 48));

    if (_logoFont !is null) {
      cropped.fillText(_logoFont, "KDR/FET1176", snapF(13.5f * scale), 0.35f * scale, txtHi,
                       snapF(12.0f * scale - cast(float) dirty.min.x),
                       snapF(cy * scale - cast(float) dirty.min.y),
                       HorizontalAlignment.left, VerticalAlignment.center);
    }

    const RGBA divCol = wf ? RGBA(120, 130, 152, 55) : RGBA(200, 220, 255, 22);
    drawVLine(c, 138, 12, barH - 10, divCol);

    // Preset Browser (`x = 144 .. 326`)
    const int pIdx = getIntParam(FetParam.presetIndex, 0);
    const string pName = (pIdx >= 0 && pIdx < NUM_FET_PRESETS) ? fetPresetNames[pIdx] : "Vocal Classic 4:1";
    drawThemeWell(c, 144, py, 18, ph, 7.0f);
    drawTxt(cropped, dirty, scale, "<", 153, cy, 11.0f, txtMu, HorizontalAlignment.center);
    drawThemeWell(c, 164, py, 142, ph, 8.0f);
    drawTxtFit(cropped, dirty, scale, pName, 235, cy, 132, 9.8f, txtHi, HorizontalAlignment.center);
    drawThemeWell(c, 308, py, 18, ph, 7.0f);
    drawTxt(cropped, dirty, scale, ">", 317, cy, 11.0f, txtMu, HorizontalAlignment.center);

    drawVLine(c, 332, 12, barH - 10, divCol);

    // Circuit Voicing (`BLACK | BLUE | SILVER`, x = 338 .. 500)
    const int cm = getIntParam(FetParam.circuitMode, 0);
    static immutable string[3] cLbls = ["BLACK", "BLUE", "SILVER"];
    static immutable RGBA[3] cCols = [colGold, RGBA(68, 156, 255, 255), RGBA(120, 184, 224, 255)];
    foreach (i; 0 .. 3) {
      const float cx0 = 338.0f + cast(float) i * 55.0f;
      const bool act = (cm == i);
      drawGlassPanel(c, cx0, py, 51, ph,
                     act ? RGBA(cCols[i].r, cCols[i].g, cCols[i].b, wf ? 52 : 38)
                         : (wf ? RGBA(20, 26, 40, 14) : RGBA(255, 255, 255, 9)),
                     act ? RGBA(cCols[i].r, cCols[i].g, cCols[i].b, 175) : RGBA(0, 0, 0, 0), 7.0f);
      drawTxtFit(cropped, dirty, scale, cLbls[i], cx0 + 25.5f, cy, 45.0f, 9.0f,
                 act ? txtHi : txtMu, HorizontalAlignment.center);
    }

    drawVLine(c, 505, 12, barH - 10, divCol);

    // 3-BAND toggle (`x = 511 .. 589`)
    const bool mb = getBoolParam(FetParam.multiband, false);
    drawGlassPanel(c, 511, py, 78, ph,
                   mb ? RGBA(colMint.r, colMint.g, colMint.b, wf ? 58 : 36)
                      : (wf ? RGBA(20, 26, 40, 14) : RGBA(255, 255, 255, 9)),
                   mb ? RGBA(colMint.r, colMint.g, colMint.b, 170) : RGBA(0, 0, 0, 0), 7.0f);
    ui.fillCircle(c, 522, cy, 2.5f, mb ? (wf ? RGBA(22, 156, 112, 255) : colMint) : ui.colLedOff, _renderScale);
    drawTxtFit(cropped, dirty, scale, "3-BAND", 556, cy, 52, 9.2f, mb ? txtHi : txtMu, HorizontalAlignment.center);

    // Faceplate Theme (`BLK/WHT`, x = 595 .. 677)
    drawGlassPanel(c, 595, py, 82, ph,
                   wf ? RGBA(24, 28, 42, 24) : RGBA(255, 255, 255, 14),
                   wf ? RGBA(24, 28, 42, 110) : RGBA(220, 232, 255, 70), 7.0f);
    drawTxtFit(cropped, dirty, scale, wf ? "FACE: WHT" : "FACE: BLK", 636, cy, 74, 9.0f, txtHi, HorizontalAlignment.center);

    // Oversampling (`OS 1x/2x/4x`, x = 683 .. 755)
    const int osIdx = clampI(getIntParam(FetParam.oversample, 1), 0, 2);
    char[16] osBuf;
    const int osN = snprintf(osBuf.ptr, osBuf.length, "OS %s", fetOversampleNames[osIdx].ptr);
    drawThemeWell(c, 683, py, 72, ph, 7.0f);
    if (osN > 0) drawTxtFit(cropped, dirty, scale, osBuf[0 .. osN], 719, cy, 64, 9.2f,
                            (osIdx > 0) ? (wf ? RGBA(28, 128, 176, 255) : colCyan) : txtMu, HorizontalAlignment.center);

    // Auto Makeup (`AUTO`, x = 761 .. 835)
    const bool autoG = getBoolParam(FetParam.autoMakeup, false);
    drawThemeWell(c, 761, py, 74, ph, 7.0f);
    ui.fillCircle(c, 772, cy, 2.3f, autoG ? (wf ? RGBA(22, 156, 112, 255) : colMint) : ui.colLedOff, _renderScale);
    drawTxtFit(cropped, dirty, scale, "AUTO", 804, cy, 48, 9.2f, autoG ? txtHi : txtMu, HorizontalAlignment.center);

    // Output quick readout (`x = 841 .. 898`) + Power (`x = 904 .. 944`)
    char[24] buf;
    drawThemeWell(c, 841, py, 57, ph, 7.0f);
    drawTxtFit(cropped, dirty, scale, fmtDb1(getFloatParam(FetParam.outputDb, 2.5f), buf), 869.5f, cy, 52, 9.2f, txtHi, HorizontalAlignment.center);

    const bool byp = getBoolParam(FetParam.bypass, false);
    drawGlassPanel(c, 904, py, 40, ph,
                   byp ? RGBA(255, 88, 126, 32) : RGBA(acc.r, acc.g, acc.b, 32),
                   byp ? RGBA(255, 88, 126, 145) : RGBA(acc.r, acc.g, acc.b, 145), 8.0f);
    drawPowerIcon(c, 924, cy, 5.5f, byp ? themeTextDim() : acc);
  }

  // ===========================================================================
  // 3. Unified Frameless Upper Display Canvas (1 seamless screen, subtle hairlines only)
  // ===========================================================================

  private void drawUnifiedDisplayFrame(ref Canvas c) const {
    const bool wf = isWhiteFace();
    // Full-bleed unified instrument screen (deep jet-black on Blackface, brushed ivory on Whiteface)
    fillBox(c, 0, 44.0f, BASE_WIDTH, 304.0f,
            wf ? RGBA(236, 240, 246, 175) : RGBA(4, 5, 9, 200));
    // Ultra-subtle hairline zone separators (Curve | Waveform | Hardware RATIO-VU-METER Trio)
    const RGBA sep = wf ? RGBA(120, 130, 152, 42) : RGBA(200, 214, 255, 22);
    drawVLine(c, WAVE_X - 3.0f,  STAGE_Y + 12.0f, STAGE_Y + STAGE_H - 12.0f, sep);
    drawVLine(c, RATIO_X - 3.0f, STAGE_Y + 12.0f, STAGE_Y + STAGE_H - 12.0f, sep);
  }

  // ===========================================================================
  // 3A-0. Far-Left Zone: Live In/Out Gain Transfer Curve (-60..0 dB) + Live Dot
  // ===========================================================================

  private void drawTransferCurvePanel(ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale) {
    const bool wf = isWhiteFace();
    const RGBA gridCol = wf ? RGBA(70, 80, 104, 48) : RGBA(210, 214, 248, 22);
    const RGBA edgeCol = wf ? RGBA(70, 80, 104, 96) : RGBA(210, 214, 248, 52);

    drawTxt(cropped, dirty, scale, "IN / OUT CURVE", CURVE_X + CURVE_W * 0.5f, STAGE_Y + 14.0f,
            9.0f, themeTextMuted(), HorizontalAlignment.center);

    // Square plot area (`152 × 152` centered cleanly, borderless on the unified display!)
    const float gx0 = CURVE_X + 24.0f;
    const float gx1 = CURVE_X + CURVE_W - 10.0f;
    const float gw  = gx1 - gx0; // 152px
    const float gy0 = STAGE_Y + 34.0f;
    const float gy1 = gy0 + gw;  // 152px square!
    const float gh  = gy1 - gy0;

    // Subtle inset backing only behind the plot grid itself
    fillBox(c, gx0, gy0, gw, gh, wf ? RGBA(20, 26, 40, 14) : RGBA(4, 6, 12, 110));

    // Gridlines at -60, -45, -30, -15, 0 dB
    static immutable float[5] ticks = [-60.0f, -45.0f, -30.0f, -15.0f, 0.0f];
    foreach (i; 0 .. ticks.length) {
      const float frac = (ticks[i] + 60.0f) / 60.0f;
      const float lx = gx0 + frac * gw;
      const float ly = gy1 - frac * gh;
      const RGBA gc = (i == 0 || i == 4) ? edgeCol : gridCol;
      drawVLine(c, lx, gy0, gy1, gc);
      drawHLine(c, gx0, gx1, ly, gc);
    }

    // Axis ticks (-60, -30, 0 dB)
    drawTxt(cropped, dirty, scale, "0",   gx0 - 11.0f, gy0, 8.0f, themeTextDim(), HorizontalAlignment.center);
    drawTxt(cropped, dirty, scale, "-30", gx0 - 11.0f, gy0 + gh * 0.5f, 8.0f, themeTextDim(), HorizontalAlignment.center);
    drawTxt(cropped, dirty, scale, "-60", gx0 - 11.0f, gy1, 8.0f, themeTextDim(), HorizontalAlignment.center);
    drawTxt(cropped, dirty, scale, "-60", gx0 + 4.0f, gy1 + 11.0f, 8.0f, themeTextDim(), HorizontalAlignment.left);
    drawTxt(cropped, dirty, scale, "-30", gx0 + gw * 0.5f, gy1 + 11.0f, 8.0f, themeTextDim(), HorizontalAlignment.center);
    drawTxt(cropped, dirty, scale, "0",   gx1 - 4.0f, gy1 + 11.0f, 8.0f, themeTextDim(), HorizontalAlignment.center);
    drawTxt(cropped, dirty, scale, "IN dB", gx0 + gw * 0.5f, gy1 + 24.0f, 8.5f, themeTextMuted(), HorizontalAlignment.center);

    // 1:1 Unity Diagonal Reference Line (dashed segments)
    enum int DSEGS = 16;
    foreach (k; 0 .. DSEGS) {
      if ((k & 1) == 1) continue;
      const float f0 = cast(float) k / cast(float) DSEGS;
      const float f1 = cast(float)(k + 1) / cast(float) DSEGS;
      drawThickLine(c, gx0 + f0 * gw, gy1 - f0 * gh, gx0 + f1 * gw, gy1 - f1 * gh, 1.0f,
                    wf ? RGBA(80, 90, 114, 90) : RGBA(180, 190, 224, 58));
    }

    if (_client is null) return;

    const auto cfg = _client.cachedCfg;
    const RGBA acc = circuitAccent();
    const RGBA mintCol = wf ? RGBA(18, 152, 108, 255) : colMint;
    const RGBA roseCol = wf ? RGBA(214, 42, 74, 255)  : colRose;

    // Plot exact analytic In -> Out transfer curve across [-60 .. 0 dB]
    enum int NPTS = 64;
    float prevX = gx0, prevY = gy1;
    foreach (i; 0 .. NPTS) {
      const float frac = cast(float) i / cast(float)(NPTS - 1);
      const float inDb = -60.0f + frac * 60.0f;
      const float outDb = clampF(FetEngine.evalTransferCurveDb(inDb, cfg), -60.0f, 0.0f);
      const float px = gx0 + frac * gw;
      const float py = gy1 - ((outDb + 60.0f) / 60.0f) * gh;
      const float delta = outDb - inDb;
      const RGBA segCol = (delta > 1.2f) ? mintCol : ((delta < -1.2f) ? roseCol : acc);
      if (i > 0) {
        drawThickLine(c, prevX, prevY, px, py, 4.2f, RGBA(segCol.r, segCol.g, segCol.b, wf ? 46 : 38));
        drawThickLine(c, prevX, prevY, px, py, 2.0f, segCol);
      }
      prevX = px; prevY = py;
    }

    // Live operating point dot riding the transfer curve!
    const float pkIn = (_client.engine.meterInL > _client.engine.meterInR)
                     ? _client.engine.meterInL : _client.engine.meterInR;
    if (pkIn > 1e-3f) {
      const float liveInDb  = clampF(20.0f * log10(pkIn), -60.0f, 0.0f);
      const float liveOutDb = clampF(FetEngine.evalTransferCurveDb(liveInDb, cfg), -60.0f, 0.0f);
      const float dx = gx0 + ((liveInDb  + 60.0f) / 60.0f) * gw;
      const float dy = gy1 - ((liveOutDb + 60.0f) / 60.0f) * gh;
      drawVLine(c, dx, dy, gy1, wf ? RGBA(40, 48, 68, 55) : RGBA(240, 244, 255, 42));
      drawHLine(c, gx0, dx, dy, wf ? RGBA(40, 48, 68, 55) : RGBA(240, 244, 255, 42));
      ui.fillCircle(c, dx, dy, 6.5f, RGBA(roseCol.r, roseCol.g, roseCol.b, 85), _renderScale);
      ui.fillCircle(c, dx, dy, 3.2f, wf ? RGBA(20, 24, 34, 255) : colTextBright, _renderScale);
    }

    // Compact legend at bottom
    const float legY = STAGE_Y + STAGE_H - 26.0f;
    ui.fillCircle(c, CURVE_X + 24.0f, legY, 3.0f, roseCol, _renderScale);
    drawTxt(cropped, dirty, scale, "COMP", CURVE_X + 32.0f, legY, 8.5f, themeTextMuted(), HorizontalAlignment.left);
    ui.fillCircle(c, CURVE_X + 108.0f, legY, 3.0f, mintCol, _renderScale);
    drawTxt(cropped, dirty, scale, "UPWARD", CURVE_X + 116.0f, legY, 8.5f, themeTextMuted(), HorizontalAlignment.left);
  }

  // ===========================================================================
  // 3A. Right-Center Zone: Full-Height Backlit Analog Needle VU Meter (between RATIO & METER!)
  // ===========================================================================

  private void drawAnalogVuPanel(ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale) {
    const bool wf = isWhiteFace();
    const int vuM = clampI(getIntParam(FetParam.vuMode, 0), 0, 3);
    const bool vuOff = (vuM == FetVuMode.off);

    const int cm = getIntParam(FetParam.circuitMode, 0);
    const RGBA glowCol = (cm == 1) ? RGBA(70, 148, 255, 255)
                       : ((cm == 2) ? RGBA(152, 204, 238, 255) : RGBA(255, 182, 74, 255));

    // Full-height vintage backlit VU window centered cleanly between 4 RATIO & 4 METER keys!
    const float wx = VU_X + 6.0f, wy = STAGE_Y + 26.0f, ww = VU_W - 12.0f, wh = 250.0f;
    drawTxt(cropped, dirty, scale, "VU METER", VU_X + VU_W * 0.5f, STAGE_Y + 14.0f, 8.8f,
            themeTextDim(), HorizontalAlignment.center);

    drawGlassPanel(c, wx, wy, ww, wh,
                   vuOff ? (wf ? RGBA(186, 184, 178, 255) : RGBA(10, 11, 15, 250))
                         : (wf ? RGBA(248, 240, 218, 255) : RGBA(22, 19, 16, 248)),
                   vuOff ? RGBA(90, 96, 112, 80)
                         : (wf ? RGBA(126, 116, 98, 150) : RGBA(glowCol.r, glowCol.g, glowCol.b, 78)), 10.0f);

    if (!vuOff) {
      enum int GLOW_BANDS = 14;
      const float gbH = wh / cast(float) GLOW_BANDS;
      foreach (k; 0 .. GLOW_BANDS) {
        const float t = (cast(float) k + 0.5f) / cast(float) GLOW_BANDS;
        const float d = (t - 0.36f) * 2.2f;
        const ubyte a = cast(ubyte)(exp(-d * d * 2.1f) * (wf ? 28.0f : 44.0f));
        if (a > 0) {
          c.fillStyle = RGBA(glowCol.r, glowCol.g, glowCol.b, a);
          c.fillRect(wx + 2.0f, wy + cast(float) k * gbH, ww - 4.0f, gbH + 0.5f);
        }
      }
    }

    // VU Scale geometry (fills the taller VU window gracefully)
    const float pivX = wx + ww * 0.5f;
    const float pivY = wy + wh + 18.0f;
    const float arcR = 152.0f;
    const float angMin = 1.5f * PI_F - 0.68f;
    const float angMax = 1.5f * PI_F + 0.68f;
    const float angZero = vuDbToAngle(0.0f, angMin, angMax);

    const RGBA inkCol = vuOff ? RGBA(110, 114, 128, 120)
                              : (wf ? RGBA(34, 32, 30, 225) : RGBA(242, 234, 214, 210));
    const RGBA redCol = vuOff ? RGBA(140, 60, 72, 110)
                              : (wf ? RGBA(214, 38, 58, 245) : colRedAlert);

    drawArc(c, pivX, pivY, arcR, angMin, angZero, inkCol, 2.0f);
    drawArc(c, pivX, pivY, arcR, angZero, angMax, redCol, 3.4f);
    drawArc(c, pivX, pivY, arcR - 14.0f, angMin, angMax, RGBA(inkCol.r, inkCol.g, inkCol.b, 48), 1.0f);

    static immutable float[9] tickDb = [-20.0f, -10.0f, -7.0f, -5.0f, -3.0f, -1.0f, 0.0f, 1.0f, 3.0f];
    static immutable string[9] tickLbl = ["-20", "-10", "-7", "-5", "-3", "-1", "0", "+1", "+3"];
    foreach (i; 0 .. tickDb.length) {
      const float a = vuDbToAngle(tickDb[i], angMin, angMax);
      const bool red = (tickDb[i] > 0.0f);
      const RGBA tc = red ? redCol : inkCol;
      const float r0 = arcR - 9.0f, r1 = arcR + 4.0f;
      drawThickLine(c, pivX + cos(a) * r0, pivY + sin(a) * r0,
                       pivX + cos(a) * r1, pivY + sin(a) * r1, red ? 1.8f : 1.3f, tc);
      const float lr = arcR + 17.0f;
      drawTxt(cropped, dirty, scale, tickLbl[i], pivX + cos(a) * lr, pivY + sin(a) * lr,
              8.8f, tc, HorizontalAlignment.center);
    }

    drawTxt(cropped, dirty, scale, vuOff ? "OFF" : "VU", pivX, wy + 150.0f, 16.0f,
            vuOff ? RGBA(110, 114, 128, 150) : (wf ? RGBA(52, 48, 42, 185) : RGBA(glowCol.r, glowCol.g, glowCol.b, 165)),
            HorizontalAlignment.center);
    if (!vuOff) {
      char[32] grBuf;
      const int grN = (_dispUpDb > 0.4f)
        ? snprintf(grBuf.ptr, grBuf.length, "-%.1f dB  |  +%.1f UP", cast(double) _dispGrDb, cast(double) _dispUpDb)
        : snprintf(grBuf.ptr, grBuf.length, "-%.1f dB GR", cast(double) _dispGrDb);
      if (grN > 0) {
        drawTxtFit(cropped, dirty, scale, grBuf[0 .. grN], pivX, wy + 176.0f, ww - 20.0f, 10.0f,
                   (_dispGrDb > 0.5f) ? redCol : (wf ? RGBA(70, 66, 58, 210) : colTextMuted), HorizontalAlignment.center);
      }
    }

    // Analog Needle (rests cleanly at -20 when METER = OFF)
    const float needleAng = vuDbToAngle(vuOff ? -20.0f : _dispVuDb, angMin, angMax);
    const float tipR = arcR + 2.0f, baseR = 30.0f;
    const float nx0 = pivX + cos(needleAng) * baseR, ny0 = pivY + sin(needleAng) * baseR;
    const float nx1 = pivX + cos(needleAng) * tipR,  ny1 = pivY + sin(needleAng) * tipR;
    drawThickLine(c, nx0 + 2.5f, ny0 + 2.5f, nx1 + 2.5f, ny1 + 2.5f, 2.4f, RGBA(0, 0, 0, wf ? 60 : 110));
    drawThickLine(c, nx0, ny0, nx1, ny1, 2.0f,
                  vuOff ? RGBA(110, 114, 126, 180) : (wf ? RGBA(28, 28, 34, 248) : RGBA(255, 248, 232, 245)));
    drawGlassPanel(c, pivX - 24.0f, wy + wh - 16.0f, 48.0f, 16.0f,
                   wf ? RGBA(46, 50, 62, 245) : RGBA(12, 14, 20, 250), RGBA(200, 214, 240, 42), 7.0f);
  }

  private static float vuDbToAngle(float db, float angMin, float angMax) pure @nogc nothrow @safe {
    const float clamped = clampF(db, -20.0f, 3.0f);
    float norm;
    if (clamped <= -10.0f) norm = 0.0f + ((clamped + 20.0f) / 10.0f) * 0.24f;
    else if (clamped <= -3.0f) norm = 0.24f + ((clamped + 10.0f) / 7.0f) * 0.34f;
    else if (clamped <= 0.0f) norm = 0.58f + ((clamped + 3.0f) / 3.0f) * 0.20f;
    else norm = 0.78f + (clamped / 3.0f) * 0.22f;
    return angMin + clampF(norm, 0.0f, 1.0f) * (angMax - angMin);
  }

  // ===========================================================================
  // 3A-2. Left of VU: 4 Independent Multi-Press 3D Retro Keycap RATIO Switches (20 / 12 / 8 / 4)
  //       Right of VU: 4 Symmetric 3D Retro Keycap METER Switches (GR / OUT / IN / OFF)
  // ===========================================================================

  private void drawRatioColumn(ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale) {
    const bool wf = isWhiteFace();
    const RGBA acc = circuitAccent();

    drawTxt(cropped, dirty, scale, "RATIO", RATIO_X + RATIO_W * 0.5f, STAGE_Y + 14.0f, 8.8f,
            themeTextDim(), HorizontalAlignment.center);

    const int mask = getIntParam(FetParam.ratioMask, RATIO_BIT_4) & 0x0F;
    const int popCount = ((mask & 1) != 0) + ((mask & 2) != 0) + ((mask & 4) != 0) + ((mask & 8) != 0);
    const bool multiPressed = (popCount > 1);
    const RGBA activeCol = multiPressed ? colRose : acc;

    static immutable int[4]    rBits = [RATIO_BIT_20, RATIO_BIT_12, RATIO_BIT_8, RATIO_BIT_4];
    static immutable string[4] rLbls = ["20", "12", "8", "4"];

    const float bx = RATIO_X + 3.0f, bw = RATIO_W - 6.0f;
    const float by0 = STAGE_Y + 26.0f, bh = 55.0f, gap = 10.0f;
    foreach (row; 0 .. 4) {
      const float by = by0 + cast(float) row * (bh + gap);
      const bool pressed = (mask & rBits[row]) != 0;
      drawRetroKeycap3D(c, cropped, dirty, scale, bx, by, bw, bh, rLbls[row], pressed, wf, activeCol);
    }
  }

  private void drawMeterButtonColumn(ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale) {
    const bool wf = isWhiteFace();
    const RGBA acc = circuitAccent();

    drawTxt(cropped, dirty, scale, "METER", MTRBTN_X + MTRBTN_W * 0.5f, STAGE_Y + 14.0f, 8.8f,
            themeTextDim(), HorizontalAlignment.center);

    const int vuM = clampI(getIntParam(FetParam.vuMode, 0), 0, 3);
    static immutable string[4] mLbls = ["GR", "OUT", "IN", "OFF"];
    const RGBA[4] mCols = [colRose, acc, colCyan, RGBA(140, 146, 164, 255)];

    const float bx = MTRBTN_X + 3.0f, bw = MTRBTN_W - 6.0f;
    const float by0 = STAGE_Y + 26.0f, bh = 55.0f, gap = 10.0f;
    foreach (row; 0 .. 4) {
      const float by = by0 + cast(float) row * (bh + gap);
      const bool pressed = (vuM == row);
      drawRetroKeycap3D(c, cropped, dirty, scale, bx, by, bw, bh, mLbls[row], pressed, wf, mCols[row]);
    }
  }

  /// Sculpted 3D retro PC-keycap / hardware push-button (popped out with 4 trapezoidal bevels vs sunk in when pressed!).
  private void drawRetroKeycap3D(
      ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale,
      float x, float y, float w, float h,
      string label, bool pressed, bool wf, RGBA accent) {
    // 1. Machined recessed chassis socket
    drawGlassPanel(c, x, y, w, h,
                   wf ? RGBA(94, 100, 114, 215) : RGBA(4, 5, 9, 245),
                   wf ? RGBA(155, 162, 178, 120) : RGBA(160, 170, 200, 32), 6.0f);

    // Outer base of the keycap seated inside the socket
    const float kx = x + 2.0f, ky = y + 2.0f, kw = w - 4.0f, kh = h - 4.0f;

    // 2. Popped-out vs Pushed-in 3D geometry
    // Unpressed: top face floats high with thick bottom/side sculpted bevel skirt + cast shadow
    // Pressed:   top face sinks down into socket with thin rim + top inner shadow
    const float sideInset = pressed ? 3.5f : 5.5f;
    const float topInset  = pressed ? 4.5f : 2.5f;
    const float botInset  = pressed ? 3.5f : 8.5f;

    const float tx0 = kx + sideInset;
    const float tx1 = kx + kw - sideInset;
    const float ty0 = ky + topInset;
    const float ty1 = ky + kh - botInset;

    if (!pressed) {
      // Cast drop shadow under protruding keycap
      fillBox(c, kx + 1.5f, ky + kh - 2.0f, kw - 1.5f, 4.5f, RGBA(0, 0, 0, wf ? 85 : 155));
    }

    // Keycap surface colors (Blackface = charcoal PBT keycap; Whiteface = retro warm-ivory/platinum keycap!)
    RGBA colTop, colBevelTop, colBevelLeft, colBevelRight, colBevelBot, colRim;
    if (wf) {
      if (pressed) {
        colTop        = RGBA(cast(ubyte)(214 * 0.72f + accent.r * 0.28f),
                             cast(ubyte)(218 * 0.72f + accent.g * 0.28f),
                             cast(ubyte)(226 * 0.72f + accent.b * 0.28f), 255);
        colBevelTop   = RGBA(126, 132, 148, 255);
        colBevelLeft  = RGBA(162, 168, 182, 255);
        colBevelRight = RGBA(148, 154, 168, 255);
        colBevelBot   = RGBA(196, 202, 214, 255);
        colRim        = RGBA(accent.r, accent.g, accent.b, 220);
      } else {
        colTop        = RGBA(242, 240, 234, 255); // Classic warm ivory PBT keycap top
        colBevelTop   = RGBA(255, 255, 252, 255);
        colBevelLeft  = RGBA(220, 218, 212, 255);
        colBevelRight = RGBA(184, 184, 182, 255);
        colBevelBot   = RGBA(146, 148, 154, 255); // Deep shaded front skirt!
        colRim        = RGBA(255, 255, 255, 195);
      }
    } else {
      if (pressed) {
        colTop        = RGBA(cast(ubyte)(16 * 0.72f + accent.r * 0.28f),
                             cast(ubyte)(18 * 0.72f + accent.g * 0.28f),
                             cast(ubyte)(24 * 0.72f + accent.b * 0.28f), 255);
        colBevelTop   = RGBA(6, 7, 11, 255);
        colBevelLeft  = RGBA(12, 14, 20, 255);
        colBevelRight = RGBA(10, 11, 16, 255);
        colBevelBot   = RGBA(22, 24, 32, 255);
        colRim        = RGBA(accent.r, accent.g, accent.b, 235);
      } else {
        colTop        = RGBA(32, 35, 44, 255);    // Deep jet-charcoal PBT keycap top
        colBevelTop   = RGBA(64, 68, 84, 255);    // Crisp top specular catch-light
        colBevelLeft  = RGBA(42, 45, 56, 255);
        colBevelRight = RGBA(22, 24, 32, 255);
        colBevelBot   = RGBA(12, 14, 20, 255);    // Deep shaded front wall!
        colRim        = RGBA(130, 140, 168, 95);
      }
    }

    // 3. Draw 4 sculpted trapezoidal bevel faces around the raised/sunk top cap
    void fillQuad(float x0, float y0, float x1, float y1, float x2, float y2, float x3, float y3, RGBA col) {
      c.beginPath();
      c.moveTo(x0, y0); c.lineTo(x1, y1); c.lineTo(x2, y2); c.lineTo(x3, y3);
      c.closePath();
      c.fillStyle = col;
      c.fill();
    }
    // Top bevel
    fillQuad(kx, ky, kx + kw, ky, tx1, ty0, tx0, ty0, colBevelTop);
    // Left bevel
    fillQuad(kx, ky, tx0, ty0, tx0, ty1, kx, ky + kh, colBevelLeft);
    // Right bevel
    fillQuad(kx + kw, ky, kx + kw, ky + kh, tx1, ty1, tx1, ty0, colBevelRight);
    // Bottom front skirt (thickest when popped out!)
    fillQuad(tx0, ty1, tx1, ty1, kx + kw, ky + kh, kx, ky + kh, colBevelBot);

    // 4. Keycap Top Dish (slightly rounded + subtle specular rim)
    drawGlassPanel(c, tx0, ty0, tx1 - tx0, ty1 - ty0, colTop, colRim, 4.0f);

    if (pressed) {
      // Inner top shadow from chassis cutout + glowing LED slit on the pushed-in key!
      fillBox(c, tx0 + 1.0f, ty0 + 1.0f, (tx1 - tx0) - 2.0f, 2.2f, RGBA(0, 0, 0, wf ? 48 : 90));
      drawThickLine(c, tx0 + 6.0f, ty1 - 3.5f, tx1 - 6.0f, ty1 - 3.5f, 2.2f, accent);
    } else {
      // Crisp top specular edge highlight on unpressed raised keycap
      drawHLine(c, tx0 + 3.0f, tx1 - 3.0f, ty0 + 1.0f, RGBA(255, 255, 255, wf ? 185 : 64));
    }

    // 5. Keycap Legend (shifts physically down with the keycap face!)
    const float lblY = (ty0 + ty1) * 0.5f - (pressed ? 1.5f : 0.0f);
    const RGBA lblCol = pressed
      ? (wf ? RGBA(18, 22, 34, 255) : colTextBright)
      : (wf ? RGBA(52, 56, 70, 235) : RGBA(206, 210, 230, 220));
    drawTxtFit(cropped, dirty, scale, label, (tx0 + tx1) * 0.5f, lblY, (tx1 - tx0) - 4.0f, 9.8f,
               lblCol, HorizontalAlignment.center);
  }

  // ===========================================================================
  // 3B. Right Zone: Scrolling Waveform + Downward GR (rose) & Upward Lift (mint) + 3-Band L/M/H
  // ===========================================================================

  private void drawWaveformGrPanel(ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale) {
    const bool wf = isWhiteFace();
    const float gx0 = WAVE_X + 10.0f, gx1 = WAVE_X + WAVE_W - 34.0f, gw = gx1 - gx0;
    const float gy0 = STAGE_Y + 28.0f, gy1 = STAGE_Y + STAGE_H - 16.0f, gh = gy1 - gy0;
    const float zeroY = gy0 + gh * 0.26f;
    const RGBA acc = circuitAccent();
    const RGBA mintCol = wf ? RGBA(18, 152, 108, 255) : colMint;
    const RGBA roseCol = wf ? RGBA(214, 42, 74, 255)  : colRose;

    const bool mb = getBoolParam(FetParam.multiband, false);
    drawTxt(cropped, dirty, scale, mb ? "3-BAND FET" : "WAVEFORM, GR & UPWARD",
            gx0, STAGE_Y + 14.0f, 9.5f, themeTextMuted(), HorizontalAlignment.left);

    // Live 3-Band L/M/H mini-meters in top-right header when 3-BAND mode is active!
    if (mb && _client !is null) {
      static immutable string[3] bLbl = ["L", "M", "H"];
      const RGBA[3] bCol = [roseCol, acc, wf ? RGBA(26, 136, 184, 255) : colCyan];
      foreach (b; 0 .. 3) {
        const float bx = gx1 - 168.0f + cast(float) b * 56.0f;
        const float by = STAGE_Y + 8.0f;
        drawTxt(cropped, dirty, scale, bLbl[b], bx, by + 6.0f, 8.5f, bCol[b], HorizontalAlignment.left);
        fillBox(c, bx + 12.0f, by + 2.0f, 38.0f, 4.0f, wf ? RGBA(20, 26, 40, 24) : RGBA(255, 255, 255, 18));
        const float grW = clampF(_client.engine.bandGrDb[b] / 20.0f, 0.0f, 1.0f) * 38.0f;
        if (grW > 0.5f) fillBox(c, bx + 12.0f, by + 2.0f, grW, 4.0f, roseCol);
        fillBox(c, bx + 12.0f, by + 8.0f, 38.0f, 4.0f, wf ? RGBA(20, 26, 40, 24) : RGBA(255, 255, 255, 18));
        const float upW = clampF(_client.engine.bandUpDb[b] / 14.0f, 0.0f, 1.0f) * 38.0f;
        if (upW > 0.5f) fillBox(c, bx + 12.0f, by + 8.0f, upW, 4.0f, mintCol);
      }
    }

    // Subtle inset backing behind scrolling graph (no outer box border!)
    fillBox(c, gx0, gy0, gw, gh, wf ? RGBA(20, 26, 40, 12) : RGBA(4, 6, 12, 96));

    // Horizontal gridlines: +12, 0 (zeroY), -6, -12, -18, -24 dB
    drawHLine(c, gx0, gx1, gy0 + (zeroY - gy0) * 0.33f, RGBA(mintCol.r, mintCol.g, mintCol.b, wf ? 52 : 28));
    drawTxt(cropped, dirty, scale, "+12", gx1 + 17.0f, gy0 + (zeroY - gy0) * 0.33f, 8.5f, RGBA(mintCol.r, mintCol.g, mintCol.b, 195), HorizontalAlignment.center);
    static immutable float[5] dbGrid = [0.0f, 6.0f, 12.0f, 18.0f, 24.0f];
    static immutable string[5] dbLbl = ["0", "-6", "-12", "-18", "-24"];
    foreach (i; 0 .. dbGrid.length) {
      const float ly = zeroY + (dbGrid[i] / 24.0f) * (gy1 - zeroY);
      drawHLine(c, gx0, gx1, ly, (i == 0) ? (wf ? RGBA(60, 70, 94, 90) : RGBA(214, 224, 255, 68))
                                          : (wf ? RGBA(70, 80, 104, 34) : RGBA(210, 214, 248, 18)));
      drawTxt(cropped, dirty, scale, dbLbl[i], gx1 + 17.0f, ly, 8.5f, themeTextDim(), HorizontalAlignment.center);
    }

    if (_client is null) return;

    enum int N = FetEngine.HIST_LEN;
    const int wr = _client.engine.histWriteIdx;
    const float dx = gw / cast(float)(N - 1);

    foreach (i; 0 .. N) {
      const int idx = (wr + i) & (N - 1);
      const float px = gx0 + cast(float) i * dx;
      const float inH  = clampF(_client.engine.histIn[idx],  0.0f, 1.0f) * (gy1 - zeroY) * 0.94f;
      const float outH = clampF(_client.engine.histOut[idx], 0.0f, 1.0f) * (gy1 - zeroY) * 0.94f;
      if (inH > 1.0f)  fillBox(c, px, gy1 - inH,  dx + 0.6f, inH,  wf ? RGBA(80, 92, 120, 44) : RGBA(170, 178, 214, 34));
      if (outH > 1.0f) fillBox(c, px, gy1 - outH, dx + 0.6f, outH, RGBA(acc.r, acc.g, acc.b, wf ? 96 : 86));
    }

    float prevUx = gx0, prevUy = zeroY;
    foreach (i; 0 .. N) {
      const int idx = (wr + i) & (N - 1);
      const float px = gx0 + cast(float) i * dx;
      const float upNorm = clampF(_client.engine.histUp[idx] / 18.0f, 0.0f, 1.0f);
      const float py = zeroY - upNorm * (zeroY - gy0);
      if (py < zeroY - 1.0f) fillBox(c, px, py, dx + 0.6f, zeroY - py, RGBA(mintCol.r, mintCol.g, mintCol.b, 62));
      if (i > 0 && (py < zeroY - 0.5f || prevUy < zeroY - 0.5f)) drawThickLine(c, prevUx, prevUy, px, py, 2.0f, mintCol);
      prevUx = px; prevUy = py;
    }

    float prevX = gx0, prevY = zeroY;
    foreach (i; 0 .. N) {
      const int idx = (wr + i) & (N - 1);
      const float px = gx0 + cast(float) i * dx;
      const float grNorm = clampF(_client.engine.histGr[idx] / 24.0f, 0.0f, 1.0f);
      const float py = zeroY + grNorm * (gy1 - zeroY);
      if (py > zeroY + 1.0f) fillBox(c, px, zeroY, dx + 0.6f, py - zeroY, RGBA(roseCol.r, roseCol.g, roseCol.b, 56));
      if (i > 0) {
        drawThickLine(c, prevX, prevY, px, py, 4.0f, RGBA(roseCol.r, roseCol.g, roseCol.b, 38));
        drawThickLine(c, prevX, prevY, px, py, 2.0f, roseCol);
      }
      prevX = px; prevY = py;
    }
  }

  // ===========================================================================
  // 4. Floating Satin-Matte Anodized Control Pane (exact Synth2 upper grey pane!)
  //    Zero protruding tab corners — clean internal segmented tabs + top bevel!
  // ===========================================================================

  private void drawLowerDeck(ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale) {
    const float x0 = DECK_X, y0 = DECK_Y, w = DECK_W, h = DECK_H, rad = 14.0f;
    const float hdrH = 28.0f;
    const float dialY = y0 + hdrH + 56.0f, dR = 19.5f;
    const bool wf = isWhiteFace();
    const RGBA acc = circuitAccent();
    char[24] buf;

    // Soft floating drop shadow beneath the elevated pane (Synth2 signature!)
    drawGlassPanel(c, x0 + 2.0f, y0 + 5.0f, w - 4.0f, h, RGBA(2, 3, 7, wf ? 42 : 145), RGBA(0, 0, 0, 0), rad);

    // Elevated Satin-Matte Anodized Pane (deep obsidian black on Blackface, studio ivory-silver on Whiteface!)
    const RGBA paneFill   = wf ? RGBA(220, 224, 234, 250) : RGBA(18, 20, 26, 252);
    const RGBA paneBorder = wf ? RGBA(130, 138, 160, 140) : RGBA(255, 255, 255, 34);
    drawGlassPanel(c, x0, y0, w, h, paneFill, paneBorder, rad);
    // Crisp machined top edge bevel
    drawThickLine(c, x0 + rad, y0 + 1.0f, x0 + w - rad, y0 + 1.0f, 1.0f,
                  wf ? RGBA(255, 255, 255, 170) : RGBA(255, 255, 255, 24));

    // Internal tab bar inside the floating pane (zero outer corner seams!)
    const float seamY = y0 + hdrH;
    drawHLine(c, x0 + 12.0f, x0 + w - 12.0f, seamY, wf ? RGBA(120, 130, 152, 65) : RGBA(255, 255, 255, 24));

    static immutable string[3] tabNames = ["MAIN", "UPWARD / 3-BAND", "ANALOG & SC"];
    const float tabW = 138.0f;
    foreach (i; 0 .. 3) {
      const float tx = x0 + 12.0f + cast(float) i * (tabW + 6.0f);
      const bool sel = (_activeTab == i);
      const RGBA tabAcc = (i == 1) ? (wf ? RGBA(18, 152, 108, 255) : colMint) : acc;
      if (sel) {
        drawGlassPanel(c, tx, y0 + 5.0f, tabW, hdrH - 8.0f,
                       wf ? RGBA(255, 255, 255, 160) : RGBA(255, 255, 255, 20),
                       RGBA(tabAcc.r, tabAcc.g, tabAcc.b, 120), 6.0f);
        drawThickLine(c, tx + 10.0f, seamY - 1.0f, tx + tabW - 10.0f, seamY - 1.0f, 2.0f, tabAcc);
      }
      drawTxtFit(cropped, dirty, scale, tabNames[i], tx + tabW * 0.5f, y0 + hdrH * 0.5f, tabW - 14.0f, 9.5f,
                 sel ? themeTextPrimary() : themeTextMuted(), HorizontalAlignment.center);
    }

    // Live GR Activity Bar right of tabs inside header strip
    const float barX = x0 + 12.0f + 3.0f * (tabW + 6.0f) + 14.0f;
    const float barW = (x0 + w - 14.0f) - barX;
    fillBox(c, barX, y0 + 12.0f, barW, 4.5f, wf ? RGBA(20, 26, 40, 28) : RGBA(16, 18, 26, 175));
    const float grFill = clampF(_dispGrDb / 20.0f, 0.0f, 1.0f) * barW;
    if (grFill > 1.0f) fillBox(c, barX + barW - grFill, y0 + 12.0f, grFill, 4.5f, wf ? RGBA(214, 42, 74, 255) : colRose);

    // 5 Rotary Knobs per tab!
    static immutable float[5] d5 = [100.0f, 272.0f, 444.0f, 616.0f, 788.0f];
    const RGBA mintAcc = wf ? RGBA(22, 156, 112, 255) : colMint;
    const RGBA cyanAcc = wf ? RGBA(26, 136, 184, 255) : colCyan;
    const RGBA purpAcc = wf ? RGBA(122, 78, 214, 255) : colPurple;

    if (_activeTab == 0) {
      drawThemeDial(c, cropped, dirty, scale, x0 + d5[0], dialY, dR, getNormParam(FetParam.inputDb), true, acc,
                    "INPUT", fmtDb1(getFloatParam(FetParam.inputDb, 8.0f), buf));
      drawThemeDial(c, cropped, dirty, scale, x0 + d5[1], dialY, dR, getNormParam(FetParam.outputDb), true, acc,
                    "OUTPUT", fmtDb1(getFloatParam(FetParam.outputDb, 2.5f), buf));
      drawThemeDial(c, cropped, dirty, scale, x0 + d5[2], dialY, dR, getNormParam(FetParam.attackPct), false, colRose,
                    "ATTACK", fmtUs(attackPctToUs(getFloatParam(FetParam.attackPct, 52.0f)), buf));
      drawThemeDial(c, cropped, dirty, scale, x0 + d5[3], dialY, dR, getNormParam(FetParam.releasePct), false, cyanAcc,
                    "RELEASE", fmtRelMs(releasePctToMs(getFloatParam(FetParam.releasePct, 64.0f)), buf));
      drawThemeDial(c, cropped, dirty, scale, x0 + d5[4], dialY, dR, getNormParam(FetParam.mixPct), false, purpAcc,
                    "MIX", fmtPct(getFloatParam(FetParam.mixPct, 100.0f), buf));
    } else if (_activeTab == 1) {
      drawThemeDial(c, cropped, dirty, scale, x0 + d5[0], dialY, dR, getNormParam(FetParam.upwardPct), false, mintAcc,
                    "UPWARD", fmtPct(getFloatParam(FetParam.upwardPct, 0.0f), buf));
      drawThemeDial(c, cropped, dirty, scale, x0 + d5[1], dialY, dR, getNormParam(FetParam.loXoverHz), false, colRose,
                    "LO XOVER", fmtHz(getFloatParam(FetParam.loXoverHz, 220.0f), buf));
      drawThemeDial(c, cropped, dirty, scale, x0 + d5[2], dialY, dR, getNormParam(FetParam.hiXoverHz), false, cyanAcc,
                    "HI XOVER", fmtHz(getFloatParam(FetParam.hiXoverHz, 2500.0f), buf));
      drawThemeDial(c, cropped, dirty, scale, x0 + d5[3], dialY, dR, getNormParam(FetParam.lowTrimDb), true, acc,
                    "LOW TRIM", fmtDb1(getFloatParam(FetParam.lowTrimDb, 0.0f), buf));
      drawThemeDial(c, cropped, dirty, scale, x0 + d5[4], dialY, dR, getNormParam(FetParam.highTrimDb), true, purpAcc,
                    "HIGH TRIM", fmtDb1(getFloatParam(FetParam.highTrimDb, 0.0f), buf));
    } else {
      const float hpfHz = getFloatParam(FetParam.scHpfHz, 80.0f);
      drawThemeDial(c, cropped, dirty, scale, x0 + d5[0], dialY, dR, getNormParam(FetParam.scHpfHz), false, cyanAcc,
                    "SC HPF", (hpfHz <= 22.0f) ? "OFF" : fmtHz(hpfHz, buf));
      drawThemeDial(c, cropped, dirty, scale, x0 + d5[1], dialY, dR, getNormParam(FetParam.drivePct), false, acc,
                    "DRIVE", fmtPct(getFloatParam(FetParam.drivePct, 38.0f), buf));
      drawThemeDial(c, cropped, dirty, scale, x0 + d5[2], dialY, dR, getNormParam(FetParam.stereoLink), false, purpAcc,
                    "LINK", fmtPct(getFloatParam(FetParam.stereoLink, 100.0f), buf));
      drawThemeDial(c, cropped, dirty, scale, x0 + d5[3], dialY, dR, getNormParam(FetParam.inputDb), true, acc,
                    "INPUT", fmtDb1(getFloatParam(FetParam.inputDb, 8.0f), buf));
      drawThemeDial(c, cropped, dirty, scale, x0 + d5[4], dialY, dR, getNormParam(FetParam.outputDb), true, acc,
                    "OUTPUT", fmtDb1(getFloatParam(FetParam.outputDb, 2.5f), buf));
    }
  }

  /// Theme-aware rotary dial (uses dark knob cap & dark labels on Whiteface, standard `kdr.ui.drawDial` on Blackface).
  private void drawThemeDial(ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale,
                             float cx, float cy, float r, double normValD, bool bipolar, RGBA accent,
                             string label, const(char)[] valueText) {
    if (!isWhiteFace()) {
      ui.drawDial(c, _font, cropped, dirty, scale, cx, cy, r, normValD, bipolar, accent, label, valueText);
      return;
    }
    const float nv = clampF(cast(float) normValD, 0.0f, 1.0f);
    const float startAng = 0.75f * PI_F, sweepAng = 1.50f * PI_F, valAng = startAng + nv * sweepAng;
    const float sc = (scale > 0.0f) ? scale : 1.0f;
    cx = snapToScale(cx, sc);
    cy = snapToScale(cy, sc);
    ui.fillCircle(c, cx, cy, r - 3.5f, RGBA(40, 44, 56, 235), sc);
    ui.strokeCircle(c, cx, cy, r - 3.5f, RGBA(18, 22, 32, 160), physBorder(sc), sc);
    drawArc(c, cx, cy, r, startAng, startAng + sweepAng, RGBA(110, 120, 144, 85), 3.0f);
    if (bipolar) {
      const float midAng = startAng + 0.5f * sweepAng;
      if (valAng >= midAng) drawArc(c, cx, cy, r, midAng, valAng, accent, 3.2f);
      else drawArc(c, cx, cy, r, valAng, midAng, accent, 3.2f);
    } else if (nv > 0.005f) {
      drawArc(c, cx, cy, r, startAng, valAng, accent, 3.2f);
    }
    drawThickLine(c, cx + cos(valAng) * (r * 0.32f), cy + sin(valAng) * (r * 0.32f),
                  cx + cos(valAng) * (r - 4.5f), cy + sin(valAng) * (r - 4.5f), 2.0f, colTextBright);
    drawTxt(cropped, dirty, scale, label, cx, cy - r - 8.0f, 10.5f, themeTextMuted(),
            HorizontalAlignment.center, VerticalAlignment.baseline);
    drawTxt(cropped, dirty, scale, valueText, cx, cy + r + 15.0f, 11.0f, themeTextPrimary(),
            HorizontalAlignment.center, VerticalAlignment.baseline);
  }

  private void drawPopupMenu(ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale) {
    if (!_presetMenuOpen) return;
    const float mx = 144.0f, my = 40.0f, mw = 196.0f, rowH = 26.0f;
    const float mh = cast(float) NUM_FET_PRESETS * rowH + 12.0f;
    drawGlassPanel(c, mx, my, mw, mh, RGBA(14, 17, 28, 242), RGBA(214, 228, 255, 68), 12.0f);
    const int cur = getIntParam(FetParam.presetIndex, 0);
    const RGBA acc = circuitAccent();
    foreach (i; 0 .. NUM_FET_PRESETS) {
      const float ry = my + 6.0f + cast(float) i * rowH;
      const float rcy = ry + rowH * 0.5f;
      ui.drawHoverBtn(c, mx + 5, ry + 1, mw - 10, rowH - 2, _hoverX, _hoverY, 7.0f, _renderScale);
      if (i == cur) ui.fillCircle(c, mx + 15, rcy, 2.5f, acc, _renderScale);
      drawTxtFit(cropped, dirty, scale, fetPresetNames[i], mx + 26, rcy, mw - 34, 10.5f,
                 (i == cur) ? colTextBright : colTextMuted, HorizontalAlignment.left);
    }
  }

  // ===========================================================================
  // 5. Mouse Interaction
  // ===========================================================================

  Click handleMouseClick(float x, float y, int button, bool dbl, MouseState mstate) {
    _hoverX = x; _hoverY = y;

    if (_presetMenuOpen) {
      const float mx = 144.0f, my = 40.0f, mw = 196.0f, rowH = 26.0f;
      const float mh = cast(float) NUM_FET_PRESETS * rowH + 12.0f;
      if (inRect(x, y, mx, my, mw, mh)) {
        const int idx = cast(int)((y - (my + 6.0f)) / rowH);
        if (idx >= 0 && idx < NUM_FET_PRESETS && _client !is null) _client.applyFactoryPreset(idx);
      }
      _presetMenuOpen = false;
      return Click.handled;
    }

    if (y <= 44.0f) {
      if (inRect(x, y, 144, 10, 18, 24) && _client !is null) { _client.applyFactoryPreset(getIntParam(FetParam.presetIndex, 0) - 1); return Click.handled; }
      if (inRect(x, y, 164, 10, 142, 24)) { _presetMenuOpen = true; return Click.handled; }
      if (inRect(x, y, 308, 10, 18, 24) && _client !is null) { _client.applyFactoryPreset(getIntParam(FetParam.presetIndex, 0) + 1); return Click.handled; }
      foreach (i; 0 .. 3) {
        if (inRect(x, y, 338.0f + cast(float) i * 55.0f, 10, 51, 24)) { setIntParam(FetParam.circuitMode, i); return Click.handled; }
      }
      if (inRect(x, y, 511, 10, 78, 24)) { toggleBool(FetParam.multiband); return Click.handled; }
      if (inRect(x, y, 595, 10, 82, 24)) { setIntParam(FetParam.faceMode, isWhiteFace() ? 0 : 1); return Click.handled; }
      if (inRect(x, y, 683, 10, 72, 24)) { setIntParam(FetParam.oversample, (getIntParam(FetParam.oversample, 1) + 1) % 3); return Click.handled; }
      if (inRect(x, y, 761, 10, 74, 24)) { toggleBool(FetParam.autoMakeup); return Click.handled; }
      if (inRect(x, y, 841, 10, 57, 24)) return startParamDrag(FetParam.outputDb, y, dbl);
      if (inRect(x, y, 904, 10, 40, 24)) { toggleBool(FetParam.bypass); return Click.handled; }
      return Click.handled;
    }

    // Left of VU: 4 Independent Multi-Press 3D RATIO Buttons (`20`, `12`, `8`, `4`)
    {
      static immutable int[4] rBits = [RATIO_BIT_20, RATIO_BIT_12, RATIO_BIT_8, RATIO_BIT_4];
      const float bx = RATIO_X + 3.0f, bw = RATIO_W - 6.0f;
      const float by0 = STAGE_Y + 26.0f, bh = 55.0f, gap = 10.0f;
      foreach (row; 0 .. 4) {
        if (inRect(x, y, bx, by0 + cast(float) row * (bh + gap), bw, bh)) {
          const int curMask = getIntParam(FetParam.ratioMask, RATIO_BIT_4) & 0x0F;
          const int nextMask = curMask ^ rBits[row];
          // Independent toggle: allow any combination (including all 4 simultaneously!), keep at least 1 active
          if (nextMask != 0) setIntParam(FetParam.ratioMask, nextMask);
          return Click.handled;
        }
      }
    }

    // Right of VU: 4 Symmetric 3D METER Buttons (`GR`, `OUT`, `IN`, `OFF`)
    {
      const float bx = MTRBTN_X + 3.0f, bw = MTRBTN_W - 6.0f;
      const float by0 = STAGE_Y + 26.0f, bh = 55.0f, gap = 10.0f;
      foreach (row; 0 .. 4) {
        if (inRect(x, y, bx, by0 + cast(float) row * (bh + gap), bw, bh)) {
          setIntParam(FetParam.vuMode, row);
          return Click.handled;
        }
      }
    }

    // 3 Internal Deck Tabs inside floating satin-matte pane
    const float x0 = DECK_X, tabH = 28.0f, tabW = 138.0f;
    foreach (i; 0 .. 3) {
      if (inRect(x, y, x0 + 12.0f + cast(float) i * (tabW + 6.0f), DECK_Y, tabW, tabH)) { _activeTab = i; return Click.handled; }
    }

    const float dialY = DECK_Y + tabH + 56.0f;
    static immutable float[5] d5 = [100.0f, 272.0f, 444.0f, 616.0f, 788.0f];
    if (_activeTab == 0) {
      if (hitDial(x, y, x0 + d5[0], dialY)) return startParamDrag(FetParam.inputDb, y, dbl);
      if (hitDial(x, y, x0 + d5[1], dialY)) return startParamDrag(FetParam.outputDb, y, dbl);
      if (hitDial(x, y, x0 + d5[2], dialY)) return startParamDrag(FetParam.attackPct, y, dbl);
      if (hitDial(x, y, x0 + d5[3], dialY)) return startParamDrag(FetParam.releasePct, y, dbl);
      if (hitDial(x, y, x0 + d5[4], dialY)) return startParamDrag(FetParam.mixPct, y, dbl);
    } else if (_activeTab == 1) {
      if (hitDial(x, y, x0 + d5[0], dialY)) return startParamDrag(FetParam.upwardPct, y, dbl);
      if (hitDial(x, y, x0 + d5[1], dialY)) return startParamDrag(FetParam.loXoverHz, y, dbl);
      if (hitDial(x, y, x0 + d5[2], dialY)) return startParamDrag(FetParam.hiXoverHz, y, dbl);
      if (hitDial(x, y, x0 + d5[3], dialY)) return startParamDrag(FetParam.lowTrimDb, y, dbl);
      if (hitDial(x, y, x0 + d5[4], dialY)) return startParamDrag(FetParam.highTrimDb, y, dbl);
    } else {
      if (hitDial(x, y, x0 + d5[0], dialY)) return startParamDrag(FetParam.scHpfHz, y, dbl);
      if (hitDial(x, y, x0 + d5[1], dialY)) return startParamDrag(FetParam.drivePct, y, dbl);
      if (hitDial(x, y, x0 + d5[2], dialY)) return startParamDrag(FetParam.stereoLink, y, dbl);
      if (hitDial(x, y, x0 + d5[3], dialY)) return startParamDrag(FetParam.inputDb, y, dbl);
      if (hitDial(x, y, x0 + d5[4], dialY)) return startParamDrag(FetParam.outputDb, y, dbl);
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
  // 6. Thin Forwarding Helpers to Shared `kdr.ui`
  // ===========================================================================

  private void fillBox(ref Canvas c, float x, float y, float w, float h, RGBA col) const { ui.fillBox(c, x, y, w, h, col, _renderScale); }
  private void drawHLine(ref Canvas c, float x0, float x1, float y, RGBA col) const { ui.drawHLine(c, x0, x1, y, col, _renderScale); }
  private void drawVLine(ref Canvas c, float x, float y0, float y1, RGBA col) const { ui.drawVLine(c, x, y0, y1, col, _renderScale); }
  private void drawGlassPanel(ref Canvas c, float x, float y, float w, float h, RGBA fill, RGBA border, float rad = 12.0f) const {
    ui.drawGlassPanel(c, x, y, w, h, fill, border, rad, _renderScale);
  }
  private void drawThemeWell(ref Canvas c, float x, float y, float w, float h, float rad = 8.0f) const {
    if (!isWhiteFace()) { ui.drawSoftWell(c, x, y, w, h, _hoverX, _hoverY, rad, _renderScale); return; }
    const bool hov = inRect(_hoverX, _hoverY, x, y, w, h);
    drawGlassPanel(c, x, y, w, h, hov ? RGBA(20, 26, 40, 24) : RGBA(20, 26, 40, 12),
                   hov ? RGBA(100, 110, 134, 100) : RGBA(130, 140, 162, 55), rad);
  }
  private void drawTxt(ImageRef!RGBA cropped, box2i dirty, float scale, const(char)[] text, float lx, float ly, float sizePx, RGBA col,
                       HorizontalAlignment hAlign, VerticalAlignment vAlign = VerticalAlignment.center) {
    ui.drawTxt(_font, cropped, dirty, scale, text, lx, ly, sizePx, col, hAlign, vAlign);
  }
  private void drawTxtFit(ImageRef!RGBA cropped, box2i dirty, float scale, const(char)[] text, float lx, float ly, float maxW, float sizePx, RGBA col, HorizontalAlignment hAlign) {
    ui.drawTxtFit(_font, cropped, dirty, scale, text, lx, ly, maxW, sizePx, col, hAlign);
  }

  private bool getBoolParam(int idx, bool fb) const { return ui.readBoolParam(_params, idx, fb); }
  private int getIntParam(int idx, int fb) const { return ui.readIntParam(_params, idx, fb); }
  private float getFloatParam(int idx, float fb) const { return ui.readFloatParam(_params, idx, fb); }
  private double getNormParam(int idx) { return ui.readNormParam(_params, idx); }
  private void toggleBool(int idx) { setBoolParam(idx, !getBoolParam(idx, false)); }
  private void setBoolParam(int idx, bool v) { ui.writeBoolParam(_params, _hasClient, idx, v); }
  private void setIntParam(int idx, int v) { ui.writeIntParam(_params, _hasClient, idx, v); }
  private void setNormParam(int idx, double norm) { ui.writeNormParam(_params, _hasClient, idx, norm); }

  private static const(char)[] fmtUs(float us, ref char[24] b) {
    const int n = snprintf(b.ptr, b.length, "%.0f us", cast(double) us);
    return (n > 0) ? b[0 .. n] : "100 us";
  }
  private static const(char)[] fmtRelMs(float ms, ref char[24] b) {
    const int n = (ms >= 1000.0f) ? snprintf(b.ptr, b.length, "%.2f s", cast(double)(ms * 0.001f))
                                  : snprintf(b.ptr, b.length, "%.0f ms", cast(double) ms);
    return (n > 0) ? b[0 .. n] : "200 ms";
  }

private:
  FetClient _client;
  Parameter[] _params;
  bool _hasClient = false;
  Font _font;
  Font _logoFont;
  FetCanvasOverlay _overlay;
  UIWindowResizer _resizer;

  bool _presetMenuOpen = false;
  int _activeTab = 0; // 0 = MAIN, 1 = UPWARD / 3-BAND, 2 = ANALOG & SC
  int _dragParamIdx = -1;
  double _dragStartNorm = 0.0;
  float _dragStartY = 0.0f;

  float _hoverX = -100.0f, _hoverY = -100.0f;
  float _renderScale = 1.0f;
  double _animTime = 0.0;

  float _dispOutL = 0.0f, _dispOutR = 0.0f;
  float _holdOutL = 0.0f, _holdOutR = 0.0f;
  float _dispGrDb = 0.0f, _dispUpDb = 0.0f;
  float _dispVuDb = 0.0f;
}

// =============================================================================
// Offscreen GUI Unit Test + Preview Capture (`KDR_FET_DUMP_PREVIEW`)
// =============================================================================

unittest {
  import dplug.client : TimeInfo;
  import core.stdc.stdlib : getenv;
  import core.stdc.stdio : fopen, fwrite, fclose, fprintf;

  auto client = new FetClient();
  client.reset(48000.0, 256, 2, 2);
  client.applyFactoryPreset(0); // "Vocal Classic 4:1" (Blackface)
  auto gui = mallocNew!FetGUI(client, client.params());
  scope(exit) destroyFree(gui);

  float[256] inL, inR, outL, outR;
  const(float)*[2] inPtrs = [inL.ptr, inR.ptr];
  float*[2] outPtrs = [outL.ptr, outR.ptr];
  TimeInfo ti; ti.tempo = 128.0;

  void pumpRhythm(int blocks, double tOffset) {
    foreach (blk; 0 .. blocks) {
      const float beatPhase = cast(float)(blk % 24) / 24.0f;
      // Alternating loud transient + quiet tail so BOTH downward GR and upward lift visibly dance!
      const float env = 0.025f + 0.78f * exp(-beatPhase * 6.5f);
      foreach (i; 0 .. 256) {
        const float t = cast(float)(blk * 256 + i) / 48000.0f;
        const float s = env * (0.50f * sin(2.0f * PI_F * 110.0f * t)
                             + 0.32f * sin(2.0f * PI_F * 680.0f * t)
                             + 0.18f * sin(2.0f * PI_F * 3800.0f * t));
        inL[i] = s;
        inR[i] = s * 0.94f;
      }
      client.processAudio(inPtrs[], outPtrs[], 256, ti);
      gui.testAnimate(0.015, tOffset + cast(double) blk * 0.015);
    }
  }

  gui.testResize(DEFAULT_WIDTH, DEFAULT_HEIGHT);
  pumpRhythm(160, 0.0);
  gui.testDraw();
  assert(gui.testFramebuffer().w == DEFAULT_WIDTH && gui.testFramebuffer().h == DEFAULT_HEIGHT);

  if (auto dumpDir = getenv("KDR_FET_DUMP_PREVIEW")) {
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
    dumpPpm("fet_black_main.ppm");

    // 2. Whiteface + HOTT 3-Band FET + UPWARD / 3-BAND tab (logical x=230, y=368 -> phys x=134, y=214)
    client.applyFactoryPreset(1);
    pumpRhythm(96, 3.0);
    gui.testClick(134, 214);
    gui.testDraw();
    dumpPpm("fet_white_3band.ppm");

    // 3. Blackface + Drum Room ALL-IN (BLUE circuit + ALL-buttons-in) + ANALOG & SC tab (logical x=380, y=368 -> phys x=222, y=214)
    client.applyFactoryPreset(2);
    pumpRhythm(72, 6.0);
    gui.testClick(222, 214);
    gui.testDraw();
    dumpPpm("fet_blue_allin.ppm");
  }
}
