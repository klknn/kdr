/**
 * HarmonizerGUI: Compact 560x295 KDR Obsidian + Satin-Matte UI for kdr-harmonizer.
 *
 * Reuses shared `kdr.ui` components (`drawDial`, `ParamDragState`, `drawStereoPeakMeter`,
 * `drawGlassPanel`, `drawLedToggle`, `drawPowerIcon`, typography & param helpers):
 * - Top bar: Brand lockup + Preset browser (`<` | dropdown | `>`) + `HQ` / `MIDI` / `SPECTRAL` / `⏻`
 * - Upper unified frameless display: Live 32-band Pre/Post Harmonic Spectrum + glowing active pitch-class comb lines
 * - Floating satin-matte lower deck: Hero `COLOR` rotary dial + Interactive 12-Note Chromatic Scale Keyboard + quick scale buttons
 * - Right edge: Seamless multi-color gradient Stereo Peak Level Meter (`ui.drawStereoPeakMeter`)
 *
 * 100% @nogc nothrow.
 *
 * Copyright: kdr 2026.
 * License: Boost License 1.0.
 */
module kdr.harmonizer.gui;

import core.stdc.stdio : snprintf;
import std.math : cos, sin, exp2, log, fabs, PI;

import dplug.core.nogc : mallocNew, destroyFree;
import dplug.client.params : Parameter, IParameterListener;
import dplug.math.box : box2i, rectangle;
import dplug.graphics : ImageRef, RGBA, Font, HorizontalAlignment, VerticalAlignment, toRef, cropImageRef;
import dplug.canvas : Canvas;
import dplug.gui : GUIGraphics, UIElement, UIContext, flagPBR, flagRaw, flagAnimated, Click, MouseState,
  makeSizeConstraintsDiscrete;
import dplug.flatwidgets.windowresizer : UIWindowResizer;
version (unittest) import dplug.window.window : MouseButton, WindowPixelFormat;

import ui = kdr.ui;
import kdr.ui : clampF, snapF, snapToScale, physBorder, inRect, hitDial, drawThickLine,
  drawPowerIcon, fmtPct,
  colBgRoot, colTextBright, colTextMuted, colTextDim,
  colCyan, colPurple, colRose, colGold, colMint;
import kdr.harmonizer.params : Params, noteNames, presetNames, presets;
import kdr.harmonizer.dsp : SpectrumAnalyzer;
import kdr.harmonizer.client : HarmonizerClient;

private enum float PI_F = cast(float) PI;

private enum int BASE_WIDTH     = 960;
private enum int BASE_HEIGHT    = 506;
private enum int DEFAULT_WIDTH  = 560;
private enum int DEFAULT_HEIGHT = 295;

// Unified frameless upper display (`y = 48 .. 346`)
private enum float STAGE_X = 14.0f;
private enum float STAGE_Y = 48.0f;
private enum float STAGE_W = 896.0f;
private enum float STAGE_H = 298.0f;

// Right-edge shared stereo peak meter
private enum float METER_X = 922.0f;
private enum float METER_Y = 52.0f;
private enum float METER_W = 24.0f;
private enum float METER_H = 440.0f;

// Floating Synth2-style satin-matte lower control deck
private enum float DECK_X = 16.0f;
private enum float DECK_Y = 354.0f;
private enum float DECK_W = 894.0f;
private enum float DECK_H = 138.0f;

// Interactive 12-note scale piano geometry inside right side of lower deck
private enum float KB_X = 432.0f;
private enum float KB_Y = DECK_Y + 34.0f;
private enum float KB_W = 444.0f;
private enum float KB_H = 92.0f;

// Hero COLOR dial center inside left side of lower deck
private enum float COLOR_CX = DECK_X + 82.0f;
private enum float COLOR_CY = DECK_Y + 69.0f;
private enum float COLOR_R  = 31.0f;

private class HarmonizerCanvasOverlay : UIElement {
public:
  @nogc nothrow:

  this(UIContext context, HarmonizerGUI host) {
    super(context, flagRaw | flagAnimated);
    _host = host;
  }

  override Click onMouseClick(int x, int y, int button, bool isDoubleClick, MouseState mstate) {
    Click res = _host.handleMouseClick(_host.toLogicalX(x), _host.toLogicalY(y), button, isDoubleClick, mstate);
    _pendingStartDrag = (res == Click.startDrag);
    return res;
  }
  override void onBeginDrag() { _pendingStartDrag = false; }
  override void onMouseMove(int x, int y, int dx, int dy, MouseState mstate) {
    _host.handleMouseMove(_host.toLogicalX(x), _host.toLogicalY(y));
  }
  override void onMouseDrag(int x, int y, int dx, int dy, MouseState mstate) {
    _host.handleMouseDrag(_host.toLogicalX(x), _host.toLogicalY(y), mstate);
  }
  override void onStopDrag() {
    if (!_pendingStartDrag) _host.handleStopDrag();
  }
  override void onMouseExit() { _host.handleMouseExit(); }

  override void onAnimate(double dt, double time) {
    _host.handleAnimate(dt, time);
    setDirtyWhole();
  }

  override void onDrawRaw(ImageRef!RGBA rawMap, box2i[] dirtyRects) {
    _host.drawRawOverlay(rawMap, dirtyRects, _canvas);
  }

private:
  HarmonizerGUI _host;
  Canvas _canvas;
  bool _pendingStartDrag = false;
}

class HarmonizerGUI : GUIGraphics, IParameterListener {
public:
nothrow @nogc:

  this(HarmonizerClient client, Parameter[] params) {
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

    _overlay = mallocNew!HarmonizerCanvasOverlay(context(), this);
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
    void testMove(int x, int y, int dx, int dy) {
      MouseState mstate;
      mstate.leftButtonDown = true;
      _windowListener.onMouseMove(x, y, dx, dy, mstate);
    }
    void testRelease(int x = 0, int y = 0, MouseButton mb = MouseButton.left) {
      MouseState mstate;
      _windowListener.onMouseRelease(x, y, mb, mstate);
    }
    void testAnimate(double dt, double time) { _windowListener.onAnimate(dt, time); }
    ImageRef!RGBA testFramebuffer() { return _renderedBuffer.toRef(); }
  }

package:

  void handleAnimate(double dt, double time) {
    _animTime = time;
    if (_client !is null) {
      const float oL = _client.meterOutL();
      const float oR = _client.meterOutR();
      _dispOutL = (oL > _dispOutL) ? oL : (_dispOutL * 0.86f + oL * 0.14f);
      _dispOutR = (oR > _dispOutR) ? oR : (_dispOutR * 0.86f + oR * 0.14f);
      if (oL >= _holdOutL) _holdOutL = oL; else _holdOutL *= 0.992f;
      if (oR >= _holdOutR) _holdOutR = oR; else _holdOutR *= 0.992f;

      if (const auto sp = _client.spectrum()) {
        foreach (b; 0 .. SpectrumAnalyzer.NUM_BANDS) {
          const float iv = sp.inputLevels[b];
          const float ov = sp.outputLevels[b];
          _dispPre[b]  = (iv > _dispPre[b])  ? iv : (_dispPre[b]  * 0.84f + iv * 0.16f);
          _dispPost[b] = (ov > _dispPost[b]) ? ov : (_dispPost[b] * 0.84f + ov * 0.16f);
        }
      }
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
      drawHarmonicSpectrumStage(canvas, cropped, rect, scale);
      drawLowerControlDeck(canvas, cropped, rect, scale);
      ui.drawStereoPeakMeter(canvas, _font, cropped, rect, scale,
                             METER_X, METER_Y, METER_W, METER_H,
                             _dispOutL, _dispOutR, _holdOutL, _holdOutR, false);
      drawPopupMenu(canvas, cropped, rect, scale);
    }
  }

  // ===========================================================================
  // 1. Backdrop & Top Dock
  // ===========================================================================

  private void drawBackdrop(ref Canvas c) {
    c.fillStyle = colBgRoot;
    c.fillRect(0, 0, BASE_WIDTH, BASE_HEIGHT);
    // Subtle deep violet ambient glow behind harmonic display
    ui.fillCircle(c, 460.0f, 170.0f, 320.0f, RGBA(120, 72, 220, 12), _renderScale);
    ui.fillCircle(c, 740.0f, 220.0f, 220.0f, RGBA(44, 180, 240, 9), _renderScale);
  }

  private void drawTopDock(ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale) {
    fillBox(c, 0, 0, BASE_WIDTH, 44, RGBA(10, 11, 18, 250));
    drawHLine(c, 0, BASE_WIDTH, 43.5f, RGBA(210, 224, 255, 22));

    // Brand lockup: `KDR / HARMONIZER`
    ui.drawTxt(_logoFont, cropped, dirty, scale, "KDR", 18, 22, 18.0f, colTextBright, HorizontalAlignment.left);
    drawTxt(cropped, dirty, scale, "/ HARMONIZER", 68, 22.5f, 11.5f, colPurple, HorizontalAlignment.left);

    // Preset Browser (`<` | dropdown | `>`)
    drawSoftWell(c, 200, 10, 22, 24, 7.0f);
    drawTxt(cropped, dirty, scale, "<", 211, 22, 12.0f, colTextMuted, HorizontalAlignment.center);
    drawSoftWell(c, 226, 10, 220, 24, 7.0f);
    const int pIdx = clampI(getIntParam(Params.preset, 0), 0, cast(int) presetNames.length - 1);
    drawTxtFit(cropped, dirty, scale, presetNames[pIdx], 336, 22, 204, 11.0f, colTextBright, HorizontalAlignment.center);
    drawSoftWell(c, 450, 10, 22, 24, 7.0f);
    drawTxt(cropped, dirty, scale, ">", 461, 22, 12.0f, colTextMuted, HorizontalAlignment.center);

    // Quick Mode Toggles in Top Bar
    const bool isHQ   = (getIntParam(Params.quality, 1) == 1);
    const bool isMidi = getBoolParam(Params.midiMode, false);
    const bool isSpec = getBoolParam(Params.spectral, true);
    const bool isOn   = getBoolParam(Params.power, true);

    drawLedToggle(c, cropped, dirty, scale, 520, 10, 96, 24, isHQ ? "HQ 3-OCT" : "LOW LAT", isHQ, colCyan);
    drawLedToggle(c, cropped, dirty, scale, 624, 10, 88, 24, "MIDI IN", isMidi, colMint);
    drawLedToggle(c, cropped, dirty, scale, 720, 10, 108, 24, "SPECTRAL", isSpec, colGold);

    // Master Power / Bypass Button
    drawSoftWell(c, 840, 10, 70, 24, 7.0f);
    drawPowerIcon(c, 856, 22, 5.2f, isOn ? colPurple : colTextDim);
    drawTxt(cropped, dirty, scale, isOn ? "ON" : "BYP", 884, 22, 10.5f, isOn ? colTextBright : colTextDim,
            HorizontalAlignment.center);
  }

  // ===========================================================================
  // 2. Unified Frameless Harmonic Spectrum + Comb Resonator Visualizer
  // ===========================================================================

  private void drawHarmonicSpectrumStage(ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale) {
    drawGlassPanel(c, STAGE_X, STAGE_Y, STAGE_W, STAGE_H,
                   RGBA(13, 15, 24, 232), RGBA(214, 228, 255, 24), 12.0f);

    const float gx0 = STAGE_X + 14.0f, gy0 = STAGE_Y + 26.0f;
    const float gw  = STAGE_W - 28.0f, gh  = STAGE_H - 48.0f;
    const float gy1 = gy0 + gh;

    // Subtle logarithmic frequency grid (`100`, `250`, `500`, `1k`, `2k`, `4k`)
    static immutable float[6] gridHz = [100.0f, 250.0f, 500.0f, 1000.0f, 2000.0f, 4000.0f];
    static immutable string[6] gridLbl = ["100", "250", "500", "1k", "2k", "4k"];
    foreach (i; 0 .. 6) {
      const float x = hzToStageX(gridHz[i], gx0, gw);
      drawVLine(c, x, gy0, gy1, RGBA(210, 224, 255, 14));
      drawTxt(cropped, dirty, scale, gridLbl[i], x, gy1 + 12.0f, 9.5f, colTextDim, HorizontalAlignment.center);
    }
    foreach (row; 1 .. 4) {
      drawHLine(c, gx0, gx0 + gw, gy0 + gh * (cast(float) row * 0.25f), RGBA(210, 224, 255, 11));
    }

    // Active resonant pitch-class comb lines (Octave 3 + optional Octaves 2 & 4 in HQ)
    bool[12] activeNotes;
    const int activeCnt = gatherActiveNotes(activeNotes);
    const bool isHQ = (getIntParam(Params.quality, 1) == 1);
    const float colorVal = getFloatParam(Params.color, 0.85f);
    const float glowAlpha = clampF(0.25f + colorVal * 0.35f, 0.15f, 0.90f);

    foreach (n; 0 .. 12) {
      if (!activeNotes[n]) continue;
      const float baseHz = 130.81278f * exp2(cast(float) n / 12.0f); // C3..B3
      static immutable float[3] octMul = [0.5f, 1.0f, 2.0f];
      foreach (oIdx; 0 .. 3) {
        if (!isHQ && oIdx != 1) continue;
        const float hz = baseHz * octMul[oIdx];
        if (hz < 70.0f || hz > 7200.0f) continue;
        const float lx = hzToStageX(hz, gx0, gw);
        const ubyte aGlow = cast(ubyte)(glowAlpha * ((oIdx == 1) ? 90.0f : 42.0f));
        const RGBA lineCol = (oIdx == 1) ? RGBA(colPurple.r, colPurple.g, colPurple.b, aGlow)
                                         : RGBA(colCyan.r, colCyan.g, colCyan.b, aGlow);
        drawVLine(c, lx, gy0 + 4.0f, gy1, lineCol);
        if (oIdx == 1) {
          drawTxt(cropped, dirty, scale, noteNames[n], lx, gy0 + 8.0f, 9.5f,
                  RGBA(colPurple.r, colPurple.g, colPurple.b, 210), HorizontalAlignment.center);
        }
      }
    }

    // 32-Band Pre (dry slate) & Post (vivid harmonic color gradient) Spectrum Bars
    enum int B = SpectrumAnalyzer.NUM_BANDS;
    const float slotW = gw / cast(float) B;
    const float barW  = (slotW > 5.0f) ? (slotW - 4.0f) : 2.0f;
    foreach (b; 0 .. B) {
      const float bx = gx0 + cast(float) b * slotW + 2.0f;
      const float preN  = clampF(_dispPre[b]  * 1.35f, 0.0f, 1.0f);
      const float postN = clampF(_dispPost[b] * 1.35f, 0.0f, 1.0f);
      const float preH  = preN  * (gh - 18.0f);
      const float postH = postN * (gh - 18.0f);

      if (preH > 1.0f) {
        fillBox(c, bx, gy1 - preH, barW, preH, RGBA(118, 138, 184, 72));
      }
      if (postH > 1.0f) {
        const float frac = cast(float) b / cast(float)(B - 1);
        const ubyte rC = cast(ubyte)(168.0f + frac * 76.0f);
        const ubyte gC = cast(ubyte)(112.0f + (1.0f - fabs(frac - 0.5f) * 2.0f) * 96.0f);
        const ubyte bC = cast(ubyte)(255.0f - frac * 68.0f);
        fillBox(c, bx, gy1 - postH, barW, postH, RGBA(rC, gC, bC, 195));
        fillBox(c, bx, gy1 - postH, barW, 2.2f, RGBA(242, 240, 255, 225));
      }
    }

    // Header Title + Live Active Note Summary Badge
    drawTxt(cropped, dirty, scale, "HARMONIC RESONATOR SPECTRUM", STAGE_X + 16, STAGE_Y + 14, 10.0f,
            colTextMuted, HorizontalAlignment.left);

    char[48] badge;
    const bool isMidi = getBoolParam(Params.midiMode, false);
    const int nLen = isMidi
      ? snprintf(badge.ptr, badge.length, "MIDI TRACKING  (%d ACTIVE)", activeCnt)
      : snprintf(badge.ptr, badge.length, "SCALE RESONATOR  (%d NOTES)", activeCnt);
    drawTxt(cropped, dirty, scale, (nLen > 0) ? badge[0 .. nLen] : "SCALE RESONATOR",
            STAGE_X + STAGE_W - 104, STAGE_Y + 14, 10.0f, isMidi ? colMint : colCyan, HorizontalAlignment.center);
  }

  // ===========================================================================
  // 3. Floating Satin-Matte Lower Control Deck (COLOR Dial + 12-Note Piano)
  // ===========================================================================

  private void drawLowerControlDeck(ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale) {
    // Floating Synth2-style satin-matte pane
    drawGlassPanel(c, DECK_X, DECK_Y, DECK_W, DECK_H,
                   RGBA(24, 26, 36, 236), RGBA(214, 226, 255, 32), 14.0f);

    // Left Zone: Hero `COLOR` Rotary Dial (shared `kdr.ui.drawDial` from kdr-eq!)
    const float colorVal = getFloatParam(Params.color, 0.85f);
    char[24] buf;
    const RGBA colorAcc = (colorVal > 1.0f) ? colRose : colPurple;
    ui.drawDial(c, _font, cropped, dirty, scale, COLOR_CX, COLOR_CY, COLOR_R,
                getNormParam(Params.color), false, colorAcc, "COLOR", fmtPct(colorVal * 100.0f, buf));

    // Middle-Left Zone: Mode & Voicing Status Pills
    const float midX = DECK_X + 166.0f;
    const bool isHQ   = (getIntParam(Params.quality, 1) == 1);
    const bool isMidi = getBoolParam(Params.midiMode, false);
    const bool isSpec = getBoolParam(Params.spectral, true);
    drawTxt(cropped, dirty, scale, "ENGINE MODES", midX, DECK_Y + 18, 9.5f, colTextMuted, HorizontalAlignment.left);
    drawLedToggle(c, cropped, dirty, scale, midX, DECK_Y + 30, 114, 28, "HIGH QUALITY", isHQ, colCyan);
    drawLedToggle(c, cropped, dirty, scale, midX, DECK_Y + 64, 114, 28, "MIDI FOLLOW", isMidi, colMint);
    drawLedToggle(c, cropped, dirty, scale, midX, DECK_Y + 98, 114, 28, "SPECTRAL", isSpec, colGold);

    // Quick Scale Preset Buttons (`ALL`, `MAJ`, `MIN`, `PENT`, `CLR`)
    const float qx = DECK_X + 298.0f;
    drawTxt(cropped, dirty, scale, "QUICK SCALE", qx, DECK_Y + 18, 9.5f, colTextMuted, HorizontalAlignment.left);
    static immutable string[4] qLbls = ["MAJ", "MIN", "ALL", "CLR"];
    foreach (i; 0 .. 4) {
      const float bx = qx + cast(float)(i % 2) * 52.0f;
      const float by = DECK_Y + 34.0f + cast(float)(i / 2) * 44.0f;
      drawSoftWell(c, bx, by, 46, 34, 8.0f);
      drawTxt(cropped, dirty, scale, qLbls[i], bx + 23.0f, by + 17.0f, 10.5f, colTextBright, HorizontalAlignment.center);
    }

    // Subtle vertical divider before interactive scale keyboard
    drawVLine(c, KB_X - 18.0f, DECK_Y + 14.0f, DECK_Y + DECK_H - 14.0f, RGBA(214, 226, 255, 22));

    // Right Zone: Interactive 12-Note Chromatic Scale Piano (`C .. B`)
    drawTxt(cropped, dirty, scale, "HARMONIC SCALE KEYBOARD  (CLICK NOTES TO TOGGLE)", KB_X, DECK_Y + 18, 9.5f,
            colTextMuted, HorizontalAlignment.left);

    bool[12] activeNotes;
    gatherActiveNotes(activeNotes);
    const RGBA activeAcc = isMidi ? colMint : colPurple;

    static immutable int[7] whitePc = [0, 2, 4, 5, 7, 9, 11];
    static immutable int[5] blackPc = [1, 3, 6, 8, 10];
    static immutable float[5] blackSlot = [0.68f, 1.68f, 3.68f, 4.68f, 5.68f];

    const float wkW = KB_W / 7.0f;
    const float bkW = wkW * 0.62f;
    const float bkH = KB_H * 0.58f;

    // 7 White Keys
    foreach (wi; 0 .. 7) {
      const int pc = whitePc[wi];
      const bool on = activeNotes[pc];
      const float kx = KB_X + cast(float) wi * wkW + 1.5f;
      const float kw = wkW - 3.0f;
      const RGBA fill = on ? RGBA(activeAcc.r, activeAcc.g, activeAcc.b, 85) : RGBA(226, 232, 246, 225);
      const RGBA bord = on ? activeAcc : RGBA(255, 255, 255, 90);
      drawGlassPanel(c, kx, KB_Y, kw, KB_H, fill, bord, 6.0f);
      if (on) {
        fillBox(c, kx + 6.0f, KB_Y + KB_H - 8.0f, kw - 12.0f, 3.5f, activeAcc);
      }
      drawTxt(cropped, dirty, scale, noteNames[pc], kx + kw * 0.5f, KB_Y + KB_H - 18.0f, 11.0f,
              on ? colTextBright : RGBA(34, 38, 52, 240), HorizontalAlignment.center);
    }

    // 5 Raised Black Keys
    foreach (bi; 0 .. 5) {
      const int pc = blackPc[bi];
      const bool on = activeNotes[pc];
      const float kx = KB_X + blackSlot[bi] * wkW;
      const RGBA fill = on ? RGBA(activeAcc.r, activeAcc.g, activeAcc.b, 215) : RGBA(16, 18, 28, 250);
      const RGBA bord = on ? colTextBright : RGBA(140, 152, 188, 65);
      drawGlassPanel(c, kx, KB_Y, bkW, bkH, fill, bord, 5.0f);
      drawTxt(cropped, dirty, scale, noteNames[pc], kx + bkW * 0.5f, KB_Y + bkH - 14.0f, 9.5f,
              on ? RGBA(12, 14, 22, 255) : colTextMuted, HorizontalAlignment.center);
    }
  }

  private void drawPopupMenu(ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale) {
    if (!_presetMenuOpen) return;
    const float mx = 226.0f, my = 40.0f, mw = 220.0f, rowH = 26.0f;
    const float mh = cast(float) presetNames.length * rowH + 12.0f;
    drawGlassPanel(c, mx, my, mw, mh, RGBA(14, 17, 28, 244), RGBA(214, 228, 255, 68), 12.0f);
    const int cur = getIntParam(Params.preset, 0);
    foreach (i; 0 .. cast(int) presetNames.length) {
      const float ry = my + 6.0f + cast(float) i * rowH;
      ui.drawHoverBtn(c, mx + 5, ry + 1, mw - 10, rowH - 2, _hoverX, _hoverY, 7.0f, _renderScale);
      if (i == cur) ui.fillCircle(c, mx + 15, ry + rowH * 0.5f, 2.5f, colPurple, _renderScale);
      drawTxtFit(cropped, dirty, scale, presetNames[i], mx + 26, ry + rowH * 0.5f, mw - 34, 11.0f,
                 (i == cur) ? colTextBright : colTextMuted, HorizontalAlignment.left);
    }
  }

  // ===========================================================================
  // 4. Interactive Mouse Handling (`ParamDragState` + Piano Keys + Preset Menu)
  // ===========================================================================

  Click handleMouseClick(float x, float y, int button, bool dbl, MouseState mstate) {
    _hoverX = x; _hoverY = y;

    // 1. Open Preset Popup Menu
    if (_presetMenuOpen) {
      const float mx = 226.0f, my = 40.0f, mw = 220.0f, rowH = 26.0f;
      const float mh = cast(float) presetNames.length * rowH + 12.0f;
      if (inRect(x, y, mx, my, mw, mh)) {
        const int idx = cast(int)((y - (my + 6.0f)) / rowH);
        if (idx >= 0 && idx < cast(int) presetNames.length) applyPresetFromGui(idx);
      }
      _presetMenuOpen = false;
      return Click.handled;
    }

    // 2. Top Dock Clicks
    if (y <= 44.0f) {
      const int cur = getIntParam(Params.preset, 0);
      const int cnt = cast(int) presetNames.length;
      if (inRect(x, y, 200, 10, 22, 24)) { applyPresetFromGui((cur + cnt - 1) % cnt); return Click.handled; }
      if (inRect(x, y, 226, 10, 220, 24)) { _presetMenuOpen = true; return Click.handled; }
      if (inRect(x, y, 450, 10, 22, 24)) { applyPresetFromGui((cur + 1) % cnt); return Click.handled; }
      if (inRect(x, y, 520, 10, 96, 24)) { setIntParam(Params.quality, 1 - getIntParam(Params.quality, 1)); return Click.handled; }
      if (inRect(x, y, 624, 10, 88, 24)) { toggleBool(Params.midiMode); return Click.handled; }
      if (inRect(x, y, 720, 10, 108, 24)) { toggleBool(Params.spectral); return Click.handled; }
      if (inRect(x, y, 840, 10, 70, 24)) { toggleBool(Params.power); return Click.handled; }
      return Click.handled;
    }

    // 3. Hero COLOR Rotary Dial (uses shared `ParamDragState` -> guaranteed `Click.startDrag`!)
    if (hitDial(x, y, COLOR_CX, COLOR_CY, COLOR_R + 10.0f)) {
      return _paramDrag.begin(_params, _hasClient, Params.color, y, dbl);
    }

    // 4. Lower Deck Engine Mode Toggles
    const float midX = DECK_X + 166.0f;
    if (inRect(x, y, midX, DECK_Y + 30, 114, 28)) { setIntParam(Params.quality, 1 - getIntParam(Params.quality, 1)); return Click.handled; }
    if (inRect(x, y, midX, DECK_Y + 64, 114, 28)) { toggleBool(Params.midiMode); return Click.handled; }
    if (inRect(x, y, midX, DECK_Y + 98, 114, 28)) { toggleBool(Params.spectral); return Click.handled; }

    // 5. Quick Scale Buttons (`MAJ`, `MIN`, `ALL`, `CLR`)
    const float qx = DECK_X + 298.0f;
    static immutable bool[12][4] quickScales = [
      [true, false, true, false, true, true, false, true, false, true, false, true],   // C MAJ
      [true, false, true, true, false, true, false, true, true, false, true, false],   // C MIN
      [true, true, true, true, true, true, true, true, true, true, true, true],        // ALL
      [false, false, false, false, false, false, false, false, false, false, false, false], // CLR
    ];
    foreach (i; 0 .. 4) {
      const float bx = qx + cast(float)(i % 2) * 52.0f;
      const float by = DECK_Y + 34.0f + cast(float)(i / 2) * 44.0f;
      if (inRect(x, y, bx, by, 46, 34)) {
        foreach (n; 0 .. 12) setBoolParam(Params.noteC + n, quickScales[i][n]);
        return Click.handled;
      }
    }

    // 6. Interactive 12-Note Chromatic Scale Piano Keyboard
    if (inRect(x, y, KB_X, KB_Y, KB_W, KB_H)) {
      const int pc = hitTestScaleKeyboard(x, y);
      if (pc >= 0 && pc < 12) {
        toggleBool(Params.noteC + pc);
        return Click.handled;
      }
    }

    return Click.unhandled;
  }

  void handleMouseMove(float x, float y) { _hoverX = x; _hoverY = y; }
  void handleMouseDrag(float x, float y, MouseState mstate) {
    _hoverX = x; _hoverY = y;
    _paramDrag.drag(_params, _hasClient, y, mstate);
  }
  void handleStopDrag() { _paramDrag.stop(); }
  void handleMouseExit() { _hoverX = -100.0f; _hoverY = -100.0f; }

  // ===========================================================================
  // 5. Helpers
  // ===========================================================================

  private static int hitTestScaleKeyboard(float x, float y) pure @nogc nothrow @safe {
    const float wkW = KB_W / 7.0f;
    const float bkW = wkW * 0.62f;
    const float bkH = KB_H * 0.58f;
    static immutable int[5] blackPc = [1, 3, 6, 8, 10];
    static immutable float[5] blackSlot = [0.68f, 1.68f, 3.68f, 4.68f, 5.68f];
    static immutable int[7] whitePc = [0, 2, 4, 5, 7, 9, 11];

    // Check raised black keys first
    if (y <= KB_Y + bkH) {
      foreach (bi; 0 .. 5) {
        const float kx = KB_X + blackSlot[bi] * wkW;
        if (x >= kx && x <= kx + bkW) return blackPc[bi];
      }
    }
    const int wi = cast(int)((x - KB_X) / wkW);
    if (wi >= 0 && wi < 7) return whitePc[wi];
    return -1;
  }

  private void applyPresetFromGui(int idx) {
    if (idx < 0 || idx >= cast(int) presets.length) return;
    if (_client !is null) {
      _client.applyPreset(idx);
    } else {
      const auto p = presets[idx];
      setIntParam(Params.preset, idx);
      setIntParam(Params.quality, p.quality);
      setBoolParam(Params.midiMode, p.midiMode);
      setBoolParam(Params.spectral, p.spectral);
      foreach (n; 0 .. 12) setBoolParam(Params.noteC + n, p.notes[n]);
    }
  }

  private int gatherActiveNotes(ref bool[12] outNotes) const {
    const bool isMidi = getBoolParam(Params.midiMode, false);
    int cnt = 0;
    if (isMidi && _client !is null) {
      const auto mn = _client.midiNotes();
      foreach (i; 0 .. 12) { outNotes[i] = mn[i]; if (mn[i]) cnt++; }
    } else {
      foreach (i; 0 .. 12) {
        outNotes[i] = getBoolParam(Params.noteC + i, false);
        if (outNotes[i]) cnt++;
      }
    }
    return cnt;
  }

  private static float hzToStageX(float hz, float x0, float w) pure @nogc nothrow @safe {
    hz = clampF(hz, 70.0f, 7200.0f);
    return x0 + (log(hz / 70.0f) / log(7200.0f / 70.0f)) * w;
  }

  private static int clampI(int v, int lo, int hi) pure @nogc nothrow @safe {
    return (v < lo) ? lo : ((v > hi) ? hi : v);
  }

  private void fillBox(ref Canvas c, float x, float y, float w, float h, RGBA col) const { ui.fillBox(c, x, y, w, h, col, _renderScale); }
  private void drawHLine(ref Canvas c, float x0, float x1, float y, RGBA col) const { ui.drawHLine(c, x0, x1, y, col, _renderScale); }
  private void drawVLine(ref Canvas c, float x, float y0, float y1, RGBA col) const { ui.drawVLine(c, x, y0, y1, col, _renderScale); }
  private void drawGlassPanel(ref Canvas c, float x, float y, float w, float h, RGBA fill, RGBA border, float rad = 12.0f) const {
    ui.drawGlassPanel(c, x, y, w, h, fill, border, rad, _renderScale);
  }
  private void drawSoftWell(ref Canvas c, float x, float y, float w, float h, float rad = 8.0f) const {
    ui.drawSoftWell(c, x, y, w, h, _hoverX, _hoverY, rad, _renderScale);
  }
  private void drawLedToggle(ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale,
                             float x, float y, float w, float h, string label, bool on, RGBA accent) {
    ui.drawLedToggle(c, _font, cropped, dirty, scale, x, y, w, h, label, on, accent, _hoverX, _hoverY);
  }
  private void drawTxt(ImageRef!RGBA cropped, box2i dirty, float scale, const(char)[] text,
                       float lx, float ly, float sizePx, RGBA col,
                       HorizontalAlignment hAlign, VerticalAlignment vAlign = VerticalAlignment.center) {
    ui.drawTxt(_font, cropped, dirty, scale, text, lx, ly, sizePx, col, hAlign, vAlign);
  }
  private void drawTxtFit(ImageRef!RGBA cropped, box2i dirty, float scale, const(char)[] text,
                          float lx, float ly, float maxW, float sizePx, RGBA col, HorizontalAlignment hAlign) {
    ui.drawTxtFit(_font, cropped, dirty, scale, text, lx, ly, maxW, sizePx, col, hAlign);
  }

  private bool getBoolParam(int idx, bool fb) const { return ui.readBoolParam(_params, idx, fb); }
  private int getIntParam(int idx, int fb) const { return ui.readIntParam(_params, idx, fb); }
  private float getFloatParam(int idx, float fb) const { return ui.readFloatParam(_params, idx, fb); }
  private double getNormParam(int idx) { return ui.readNormParam(_params, idx); }
  private void toggleBool(int idx) { setBoolParam(idx, !getBoolParam(idx, false)); }
  private void setBoolParam(int idx, bool v) { ui.writeBoolParam(_params, _hasClient, idx, v); }
  private void setIntParam(int idx, int v) { ui.writeIntParam(_params, _hasClient, idx, v); }

private:
  HarmonizerClient _client;
  Parameter[] _params;
  bool _hasClient = false;
  Font _font;
  Font _logoFont;
  HarmonizerCanvasOverlay _overlay;
  UIWindowResizer _resizer;

  bool _presetMenuOpen = false;
  ui.ParamDragState _paramDrag;

  float _hoverX = -100.0f, _hoverY = -100.0f;
  float _renderScale = 1.0f;
  double _animTime = 0.0;

  float _dispOutL = 0.0f, _dispOutR = 0.0f;
  float _holdOutL = 0.0f, _holdOutR = 0.0f;
  float[SpectrumAnalyzer.NUM_BANDS] _dispPre = 0.0f;
  float[SpectrumAnalyzer.NUM_BANDS] _dispPost = 0.0f;
}

// =============================================================================
// Offscreen GUI Unit Test + Full Dplug _windowListener Verification + Preview
// =============================================================================

unittest {
  import dplug.client : TimeInfo;
  import core.stdc.stdlib : getenv;
  import core.stdc.stdio : fopen, fwrite, fclose, fprintf;

  auto client = new HarmonizerClient();
  client.reset(48000.0, 32, 2, 2);
  client.applyPreset(0); // "Colour Bass (E Minor)"
  auto gui = mallocNew!HarmonizerGUI(client, client.params());
  scope(exit) destroyFree(gui);

  gui.testResize(DEFAULT_WIDTH, DEFAULT_HEIGHT);

  // Pump rich harmonic saw-like bass signal through DSP so spectrum + peak meters light up!
  float[32] inL, inR, outL, outR;
  const(float)*[2] inPtrs = [inL.ptr, inR.ptr];
  float*[2] outPtrs = [outL.ptr, outR.ptr];
  TimeInfo ti;
  foreach (blk; 0 .. 180) {
    foreach (i; 0 .. 32) {
      const float t = cast(float)(blk * 32 + i) / 48000.0f;
      const float s = 0.42f * sin(2.0f * PI_F * 82.41f * t)
                    + 0.28f * sin(2.0f * PI_F * 164.81f * t)
                    + 0.20f * sin(2.0f * PI_F * 329.63f * t)
                    + 0.14f * sin(2.0f * PI_F * 659.25f * t);
      inL[i] = s;
      inR[i] = s * 0.92f;
    }
    client.processAudio(inPtrs[], outPtrs[], 32, ti);
    if ((blk & 7) == 0) gui.testAnimate(0.02, cast(double) blk * 0.005);
  }
  gui.testDraw();
  assert(gui.testFramebuffer().w == DEFAULT_WIDTH && gui.testFramebuffer().h == DEFAULT_HEIGHT);

  if (auto dumpDir = getenv("KDR_HARMONIZER_DUMP_PREVIEW")) {
    char[256] path;
    snprintf(path.ptr, path.length, "%s/harmonizer_main.ppm", dumpDir);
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

  // 1. Verify full Dplug _windowListener knob drag on COLOR dial
  const float sc = gui.currentScale();
  const int cx = cast(int)(COLOR_CX * sc + 0.5f);
  const int cy = cast(int)(COLOR_CY * sc + 0.5f);
  const double beforeColor = gui.getNormParam(Params.color);
  assert(gui.testClick(cx, cy));
  gui.testMove(cx, cy - 30, 0, -30);
  gui.testRelease(cx, cy - 30);
  assert(gui.getNormParam(Params.color) > beforeColor + 0.05,
    "Full Dplug _windowListener knob drag must move Harmonizer COLOR");

  // 2. Verify interactive piano key click toggles note C
  const bool beforeC = gui.getBoolParam(Params.noteC, false);
  const int cKeyX = cast(int)((KB_X + 20.0f) * sc + 0.5f);
  const int cKeyY = cast(int)((KB_Y + KB_H - 16.0f) * sc + 0.5f);
  assert(gui.testClick(cKeyX, cKeyY));
  assert(gui.getBoolParam(Params.noteC, false) == !beforeC,
    "Clicking C key on scale keyboard must toggle note C");

  // 3. Verify preset dropdown click & item selection
  assert(gui.testClick(cast(int)(336.0f * sc + 0.5f), cast(int)(22.0f * sc + 0.5f)));
  assert(gui._presetMenuOpen);
  assert(gui.testClick(cast(int)(336.0f * sc + 0.5f), cast(int)(85.0f * sc + 0.5f)));
  assert(!gui._presetMenuOpen);
  assert(gui.getIntParam(Params.preset, -1) == 1);
}
