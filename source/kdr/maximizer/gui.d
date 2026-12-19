/**
 * MaximizerGUI: Retro Green Early-2000s Mastering Rack UI for kdr-maximizer.
 *
 * Aesthetic:
 * - Brushed olive-charcoal metallic rack chassis with beveled edges & subtle grooves
 * - Recessed phosphor-green CRT/LCD display bay with scanlines & emerald graticule
 * - Left: Interactive real-time In/Out Transfer Curve with glowing phosphor dot
 * - Center: Dual-mode MONITOR (scrolling waveform + GR trace) & BANDS (FFT + draggable crossovers)
 * - Right: Segmented retro LED mastering meters (IN L/R, GR, OUT L/R) + green LCD readouts
 * - Middle: 4 beveled band tabs (LOW / MID / HIGH / MASTER) with live mini GR bars & M/S LEDs
 * - Bottom: 2-row studio rotary control deck reusing `kdr.ui.drawDial` & `ParamDragState`
 *
 * 100% @nogc nothrow.
 *
 * Copyright: kdr 2026.
 * License: Boost License 1.0.
 */
module kdr.maximizer.gui;

import core.atomic : atomicLoad;
import core.stdc.stdio : snprintf;
import std.math : cos, sin, exp, log10, pow, fabs, PI;

import dplug.core.nogc : mallocNew, destroyFree;
import dplug.client.params : Parameter, BoolParameter, FloatParameter, IntegerParameter, IParameterListener;
import dplug.math.box : box2i, rectangle;
import dplug.graphics : ImageRef, RGBA, Font, HorizontalAlignment, VerticalAlignment, fillText, toRef, cropImageRef;
import dplug.canvas : Canvas;
import dplug.gui : GUIGraphics, UIElement, UIContext, flagRaw, flagAnimated, Click, MouseState,
  makeSizeConstraintsDiscrete;
import dplug.flatwidgets.windowresizer : UIWindowResizer;
version (unittest) import dplug.window.window : MouseButton, WindowPixelFormat;

import ui = kdr.ui;
import kdr.ui : clampF, clampI, snapF, snapToScale, physBorder, inRect, hitDial,
  drawThickLine, drawArc, drawPowerIcon, fmtPct, fmtDb1, fmtHz;
import kdr.maximizer.params;
import kdr.maximizer.presets : maximizerPresetNames, BandConfig, MasterConfig;
import kdr.maximizer.dsp : MaximizerEngine, evalBandTransferDb, evalMasterTransferDb, dbToLin;
import kdr.maximizer.client : MaximizerClient;

private enum float PI_F = cast(float) PI;

private enum int BASE_WIDTH     = 960;
private enum int BASE_HEIGHT    = 540;
private enum int DEFAULT_WIDTH  = 768;
private enum int DEFAULT_HEIGHT = 432;

// Layout constants (logical 960 x 540)
private enum float HDR_H     = 44.0f;

private enum float STAGE_X   = 14.0f;
private enum float STAGE_Y   = 50.0f;
private enum float STAGE_W   = 932.0f;
private enum float STAGE_H   = 232.0f;

private enum float CURVE_X   = 20.0f;
private enum float CURVE_Y   = 56.0f;
private enum float CURVE_W   = 230.0f;
private enum float CURVE_H   = 220.0f;

private enum float MON_X     = 258.0f;
private enum float MON_Y     = 56.0f;
private enum float MON_W     = 478.0f;
private enum float MON_H     = 220.0f;

private enum float MTR_X     = 744.0f;
private enum float MTR_Y     = 56.0f;
private enum float MTR_W     = 196.0f;
private enum float MTR_H     = 220.0f;

private enum float STRIP_X   = 14.0f;
private enum float STRIP_Y   = 288.0f;
private enum float STRIP_W   = 932.0f;
private enum float STRIP_H   = 38.0f;

private enum float DECK_X    = 14.0f;
private enum float DECK_Y    = 332.0f;
private enum float DECK_W    = 582.0f;
private enum float DECK_H    = 194.0f;

private enum float LUFS_X    = 604.0f;
private enum float LUFS_Y    = 332.0f;
private enum float LUFS_W    = 342.0f;
private enum float LUFS_H    = 194.0f;

// Retro Green Early-2000s / Late-90s 3D CG Mastering Rack Palette
private enum RGBA colChassisBg     = RGBA( 34,  44,  38, 255); // Gunmetal olive-steel base
private enum RGBA colChassisDeck   = RGBA( 40,  52,  45, 255); // Molded metallic deck
private enum RGBA colChassisHeader = RGBA( 30,  40,  34, 255);
private enum RGBA colBevelLight    = RGBA(126, 158, 136, 210); // Bright metallic specular rim
private enum RGBA colBevelMid      = RGBA( 64,  84,  70, 220);
private enum RGBA colBevelDark     = RGBA(  9,  14,  11, 245); // Deep 3D cast shadow
private enum RGBA colCrtBg         = RGBA(  5,  16,   9, 255);
private enum RGBA colCrtGrid       = RGBA( 18,  56,  30, 200);
private enum RGBA colCrtGridMajor  = RGBA( 36,  98,  54, 230);
private enum RGBA colLcdBg         = RGBA(  7,  22,  12, 255);
private enum RGBA colLcdBorder     = RGBA( 46, 112,  66, 210);
private enum RGBA colLcdText       = RGBA(140, 255, 168, 255);
private enum RGBA colTextBright    = RGBA(226, 250, 232, 255);
private enum RGBA colTextMuted     = RGBA(154, 186, 162, 255);
private enum RGBA colTextDim       = RGBA( 90, 124,  98, 255);

private enum RGBA colPhosMaster    = RGBA( 60, 248, 116, 255);
private enum RGBA colPhosLow       = RGBA( 42, 234, 182, 255);
private enum RGBA colPhosMid       = RGBA( 86, 250, 112, 255);
private enum RGBA colPhosHigh      = RGBA(182, 250,  72, 255);
private enum RGBA colPhosHot       = RGBA(214, 255, 224, 255);
private enum RGBA colGrAmber       = RGBA(255, 202,  62, 255);
private enum RGBA colClipRed       = RGBA(255,  72,  66, 255);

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

@nogc nothrow pure @safe
private RGBA bandAccent(int band) {
  if (band == BAND_LOW)  return colPhosLow;
  if (band == BAND_MID)  return colPhosMid;
  if (band == BAND_HIGH) return colPhosHigh;
  return colPhosMaster;
}

private class MaximizerCanvasOverlay : UIElement {
public:
  @nogc nothrow:

  this(UIContext context, MaximizerGUI host) {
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
  override bool onMouseWheel(int x, int y, int wheelDeltaX, int wheelDeltaY, MouseState mstate) {
    return _host.handleMouseWheel(_host.toLogicalX(x), _host.toLogicalY(y), wheelDeltaY, mstate);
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
  MaximizerGUI _host;
  Canvas _canvas;
  bool _pendingStartDrag = false;
}

class MaximizerGUI : GUIGraphics, IParameterListener {
public:
nothrow @nogc:

  this(MaximizerClient client, Parameter[] params) {
    static immutable float[5] scales = [0.75f, 0.85f, 1.0f, 1.25f, 1.5f];
    super(makeSizeConstraintsDiscrete(DEFAULT_WIDTH, DEFAULT_HEIGHT, scales[]), flagRaw | flagAnimated);
    _client = client;
    _params = params;
    foreach (p; _params) {
      if (p !is null) p.addListener(this);
    }

    _font = mallocNew!Font(cast(ubyte[]) import("Inter-Medium.ttf"));
    _overlay = mallocNew!MaximizerCanvasOverlay(context(), this);
    addChild(_overlay);

    _resizer = mallocNew!UIWindowResizer(context());
    addChild(_resizer);

    // Default to MASTER tab on initial load
    _activeBand = BAND_MASTER;
    _viewMode = MaxViewMode.monitor;
  }

  ~this() {
    foreach (p; _params) {
      if (p !is null) p.removeListener(this);
    }
    if (_font !is null) destroyFree(_font);
  }

  override void onParameterChanged(Parameter sender) {
    if (sender is null) return;
    if (sender.index == MaxParam.activeBand) {
      _activeBand = clampI(ui.readIntParam(_params, MaxParam.activeBand, BAND_MASTER), 0, 3);
    } else if (sender.index == MaxParam.viewMode) {
      _viewMode = cast(MaxViewMode) clampI(ui.readIntParam(_params, MaxParam.viewMode, 0), 0, 3);
    }
    setDirtyWhole();
  }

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
  // Layout helpers for Deck Knobs (6 columns x 2 rows)
  // ===========================================================================

  private struct KnobSlot {
    int paramIdx = -1;
    string label;
    bool bipolar = false;
    bool isDb = false;
    bool isMs = false;
    bool isPct = false;
    bool isRatio = false;
  }

  private void getKnobSlot(int band, int row, int col, out KnobSlot s) const pure @safe {
    s = KnobSlot.init;
    if (band == BAND_MASTER) {
      if (row == 0) {
        switch (col) {
          case 0: s = KnobSlot(MaxParam.masterPreGain,   "DRIVE",     false, true,  false, false, false); break;
          case 1: s = KnobSlot(MaxParam.masterThresh,    "THRESH",    false, true,  false, false, false); break;
          case 2: s = KnobSlot(MaxParam.masterCeil,      "CEILING",   false, true,  false, false, false); break;
          case 3: s = KnobSlot(MaxParam.masterLookahead, "LOOKAHEAD", false, false, true,  false, false); break;
          case 4: s = KnobSlot(MaxParam.mixPct,          "MIX",       false, false, false, true,  false); break;
          case 5: s = KnobSlot(MaxParam.masterPostGain,  "POST GAIN", true,  true,  false, false, false); break;
          default: break;
        }
      } else {
        switch (col) {
          case 0: s = KnobSlot(MaxParam.masterAttack,    "ATTACK",    false, false, true,  false, false); break;
          case 1: s = KnobSlot(MaxParam.masterRelease,   "RELEASE",   false, false, true,  false, false); break;
          case 2: s = KnobSlot(MaxParam.masterSustain,   "SUSTAIN",   false, false, true,  false, false); break;
          case 3: s = KnobSlot(MaxParam.masterSat,       "SATURATE",  false, false, false, true,  false); break;
          case 4: s = KnobSlot(MaxParam.masterStereoSep, "STEREO",    true,  false, false, true,  false); break;
          case 5: s = KnobSlot(MaxParam.masterTiltDb,    "TILT EQ",   true,  true,  false, false, false); break;
          default: break;
        }
      }
    } else {
      const int base = bandParamBase(band);
      if (row == 0) {
        switch (col) {
          case 0: s = KnobSlot(base + 0, "PRE GAIN",  true,  true,  false, false, false); break;
          case 1: s = KnobSlot(base + 1, "THRESH",    false, true,  false, false, false); break;
          case 2: s = KnobSlot(base + 2, "CEILING",   false, true,  false, false, false); break;
          case 3: s = KnobSlot(base + 3, "RATIO",     false, false, false, false, true);  break;
          case 4: s = KnobSlot(base + 4, "KNEE",      false, true,  false, false, false); break;
          case 5: s = KnobSlot(base + 5, "UPWARD",    false, false, false, true,  false); break;
          default: break;
        }
      } else {
        switch (col) {
          case 0: s = KnobSlot(base + 6,  "ATTACK",    false, false, true,  false, false); break;
          case 1: s = KnobSlot(base + 7,  "RELEASE",   false, false, true,  false, false); break;
          case 2: s = KnobSlot(base + 8,  "SUSTAIN",   false, false, true,  false, false); break;
          case 3: s = KnobSlot(base + 9,  "SATURATE",  false, false, false, true,  false); break;
          case 4: s = KnobSlot(base + 10, "STEREO",    true,  false, false, true,  false); break;
          case 5: s = KnobSlot(base + 11, "POST GAIN", true,  true,  false, false, false); break;
          default: break;
        }
      }
    }
  }

  private void knobCenter(int row, int col, out float cx, out float cy) const pure @safe {
    const float colW = (DECK_W - 12.0f) / 6.0f;
    cx = DECK_X + 6.0f + colW * (cast(float) col + 0.5f);
    cy = DECK_Y + ((row == 0) ? 51.0f : 148.0f);
  }

  private enum float KNOB_R = 18.0f;

  // ===========================================================================
  // Interaction
  // ===========================================================================

  Click handleMouseClick(float lx, float ly, int button, bool isDoubleClick, MouseState mstate) {
    _hoverX = lx;
    _hoverY = ly;

    // 1. Header: Preset prev/next
    if (inRect(lx, ly, 288.0f, 10.0f, 22.0f, 24.0f)) {
      if (_client !is null) _client.applyFactoryPreset(_client.currentPresetIdx - 1);
      return Click.handled;
    }
    if (inRect(lx, ly, 470.0f, 10.0f, 22.0f, 24.0f)) {
      if (_client !is null) _client.applyFactoryPreset(_client.currentPresetIdx + 1);
      return Click.handled;
    }

    // 2. Header: Character selector (CLEAN / PUNCH / TUBE)
    foreach (i; 0 .. 3) {
      const float bx = 498.0f + cast(float) i * 46.0f;
      if (inRect(lx, ly, bx, 10.0f, 44.0f, 24.0f)) {
        pWriteInt(_params[MaxParam.masterChar], i, hasHost());
        return Click.handled;
      }
    }

    // 2b. Header: Mastering Utilities (MONO / DLTA / HPF / DITH)
    if (inRect(lx, ly, 642.0f, 10.0f, 42.0f, 24.0f)) {
      pWriteBool(_params[MaxParam.monoCheck], !pReadBool(_params[MaxParam.monoCheck]), hasHost());
      return Click.handled;
    }
    if (inRect(lx, ly, 686.0f, 10.0f, 42.0f, 24.0f)) {
      pWriteBool(_params[MaxParam.deltaListen], !pReadBool(_params[MaxParam.deltaListen]), hasHost());
      return Click.handled;
    }
    if (inRect(lx, ly, 732.0f, 10.0f, 48.0f, 24.0f)) {
      const int cur = pReadInt(_params[MaxParam.hpfMode]);
      pWriteInt(_params[MaxParam.hpfMode], (cur + 1) % 3, hasHost());
      return Click.handled;
    }
    if (inRect(lx, ly, 782.0f, 10.0f, 48.0f, 24.0f)) {
      const int cur = pReadInt(_params[MaxParam.ditherMode]);
      pWriteInt(_params[MaxParam.ditherMode], (cur + 1) % 3, hasHost());
      return Click.handled;
    }
    if (inRect(lx, ly, 834.0f, 10.0f, 44.0f, 24.0f)) {
      const int cur = pReadInt(_params[MaxParam.oversample]);
      pWriteInt(_params[MaxParam.oversample], (cur + 1) % 3, hasHost());
      return Click.handled;
    }

    // 3. Header: Bypass power button
    if (inRect(lx, ly, 882.0f, 10.0f, 64.0f, 24.0f)) {
      const bool cur = pReadBool(_params[MaxParam.bypass]);
      pWriteBool(_params[MaxParam.bypass], !cur, hasHost());
      return Click.handled;
    }

    // 4. BANDS view draggable crossover lines
    if (_viewMode == MaxViewMode.bands && inRect(lx, ly, MON_X, MON_Y, MON_W, MON_H)) {
      const float xLo = freqToMonX(pReadFloat(_params[MaxParam.lowXoverHz]));
      const float xHi = freqToMonX(pReadFloat(_params[MaxParam.highXoverHz]));
      if (fabs(lx - xLo) <= 10.0f) {
        _dragXover = 0;
        return Click.startDrag;
      }
      if (fabs(lx - xHi) <= 10.0f) {
        _dragXover = 1;
        return Click.startDrag;
      }
    }

    // 4a. Direct interactive dragging on Transfer Curve (Threshold X / Ceiling Y)
    {
      const float gx = CURVE_X + 22.0f;
      const float gy = CURVE_Y + 18.0f;
      const float gw = CURVE_W - 30.0f;
      const float gh = CURVE_H - 34.0f;
      if (inRect(lx, ly, gx - 4.0f, gy - 4.0f, gw + 8.0f, gh + 8.0f)) {
        const float thDb = (_activeBand < 3)
          ? pReadFloat(_params[bandParamBase(_activeBand) + 1])
          : pReadFloat(_params[MaxParam.masterThresh]);
        const float clDb = (_activeBand < 3)
          ? pReadFloat(_params[bandParamBase(_activeBand) + 2])
          : pReadFloat(_params[MaxParam.masterCeil]);
        const float xTh = gx + clampF((thDb + 48.0f) / 48.0f, 0.0f, 1.0f) * gw;
        const float yCl = gy + (1.0f - clampF((clDb + 48.0f) / 48.0f, 0.0f, 1.0f)) * gh;
        if (fabs(ly - yCl) <= 9.0f && fabs(lx - xTh) > 9.0f) {
          _dragCurveMode = 2; // Ceiling only
        } else if (fabs(lx - xTh) <= 9.0f && fabs(ly - yCl) > 9.0f) {
          _dragCurveMode = 1; // Threshold only
        } else {
          _dragCurveMode = 3; // Both Threshold (X) + Ceiling (Y)
        }
        return Click.startDrag;
      }
    }

    // 4b. Always-visible bottom-right LUFS panel RESET button
    if (inRect(lx, ly, LUFS_X + 150.0f, LUFS_Y + 12.0f, 44.0f, 18.0f)) {
      if (_client !is null) _client.engine.lufs.resetIntegrated();
      return Click.handled;
    }

    // 5. Middle Strip: 4 Band Tabs (LOW / MID / HIGH / MASTER) + M / S mini buttons
    foreach (b; 0 .. 4) {
      const float tx = STRIP_X + 6.0f + ((b < 3) ? (cast(float) b * 116.0f) : 348.0f);
      const float ty = STRIP_Y + 4.0f;
      const float tw = (b < 3) ? 114.0f : 86.0f;
      const float th = 30.0f;
      if (inRect(lx, ly, tx, ty, tw, th)) {
        if (b < 3) {
          // Mini M (Mode cycle COMP -> OFF -> MUTE -> COMP)
          if (inRect(lx, ly, tx + tw - 41.0f, ty + 5.0f, 18.0f, 18.0f)) {
            const int modeIdx = bandParamBase(b) + 12;
            const int cur = pReadInt(_params[modeIdx]);
            pWriteInt(_params[modeIdx], (cur + 1) % 3, hasHost());
            return Click.handled;
          }
          // Mini S (Solo toggle)
          if (inRect(lx, ly, tx + tw - 21.0f, ty + 5.0f, 18.0f, 18.0f)) {
            const int curSolo = pReadInt(_params[MaxParam.soloBand]);
            pWriteInt(_params[MaxParam.soloBand], (curSolo == b) ? -1 : b, hasHost());
            return Click.handled;
          }
        }
        _activeBand = b;
        pWriteInt(_params[MaxParam.activeBand], b, hasHost());
        return Click.handled;
      }
    }

    // 5b. Phase 3 Engine Mode Buttons: EXCITER (TAPE/TUBE/WARM/RETRO), M/S, LINEAR-PHASE
    if (inRect(lx, ly, 458.0f, STRIP_Y + 5.0f, 42.0f, 28.0f)) {
      const int cur = pReadInt(_params[MaxParam.exciterMode]);
      pWriteInt(_params[MaxParam.exciterMode], (cur + 1) % 4, hasHost());
      return Click.handled;
    }
    if (inRect(lx, ly, 502.0f, STRIP_Y + 5.0f, 33.0f, 28.0f)) {
      pWriteBool(_params[MaxParam.msMode], !pReadBool(_params[MaxParam.msMode]), hasHost());
      return Click.handled;
    }
    if (inRect(lx, ly, 537.0f, STRIP_Y + 5.0f, 34.0f, 28.0f)) {
      pWriteBool(_params[MaxParam.linearPhase], !pReadBool(_params[MaxParam.linearPhase]), hasHost());
      return Click.handled;
    }

    // 6. Middle Strip: Draggable LO XOVER / HI XOVER pills
    if (inRect(lx, ly, 574.0f, STRIP_Y + 5.0f, 82.0f, 28.0f)) {
      return _drag.begin(_params, hasHost(), MaxParam.lowXoverHz, ly, isDoubleClick);
    }
    if (inRect(lx, ly, 660.0f, STRIP_Y + 5.0f, 82.0f, 28.0f)) {
      return _drag.begin(_params, hasHost(), MaxParam.highXoverHz, ly, isDoubleClick);
    }

    // 7. Middle Strip: 4-mode HUD View Selector (MON / 3D / BAND / FIELD) — LUFS always visible below-right!
    foreach (vm; 0 .. 4) {
      const float vx = 748.0f + cast(float) vm * 48.0f;
      if (inRect(lx, ly, vx, STRIP_Y + 5.0f, 46.0f, 28.0f)) {
        _viewMode = cast(MaxViewMode) vm;
        pWriteInt(_params[MaxParam.viewMode], vm, hasHost());
        return Click.handled;
      }
    }

    // 8. Bottom Deck: Compact Dense Rotary Knobs (2 rows x 6 cols)
    foreach (row; 0 .. 2) {
      foreach (col; 0 .. 6) {
        KnobSlot s;
        getKnobSlot(_activeBand, row, col, s);
        float cx, cy;
        knobCenter(row, col, cx, cy);
        if (s.paramIdx >= 0) {
          if (hitDial(lx, ly, cx, cy, KNOB_R + 9.0f)) {
            return _drag.begin(_params, hasHost(), s.paramIdx, ly, isDoubleClick);
          }
        } else if (_activeBand == BAND_MASTER && row == 1 && col == 5) {
          // Character mode cycle button in slot (1, 5)
          if (inRect(lx, ly, cx - 42.0f, cy - 20.0f, 84.0f, 40.0f)) {
            const int cur = pReadInt(_params[MaxParam.masterChar]);
            pWriteInt(_params[MaxParam.masterChar], (cur + 1) % 3, hasHost());
            return Click.handled;
          }
        }
      }
    }

    return Click.unhandled;
  }

  void handleMouseMove(float lx, float ly) {
    _hoverX = lx;
    _hoverY = ly;
  }

  void handleMouseDrag(float lx, float ly, MouseState mstate) {
    _hoverX = lx;
    _hoverY = ly;
    if (_dragCurveMode > 0) {
      const float gx = CURVE_X + 22.0f;
      const float gy = CURVE_Y + 18.0f;
      const float gw = CURVE_W - 30.0f;
      const float gh = CURVE_H - 34.0f;
      const float inDb  = -48.0f + clampF((lx - gx) / gw, 0.0f, 1.0f) * 48.0f;
      const float outDb = -48.0f + (1.0f - clampF((ly - gy) / gh, 0.0f, 1.0f)) * 48.0f;
      const int thIdx = (_activeBand < 3) ? (bandParamBase(_activeBand) + 1) : MaxParam.masterThresh;
      const int clIdx = (_activeBand < 3) ? (bandParamBase(_activeBand) + 2) : MaxParam.masterCeil;
      if (_dragCurveMode == 1 || _dragCurveMode == 3) {
        const float minTh = (_activeBand < 3) ? -36.0f : -24.0f;
        pWriteFloat(_params[thIdx], clampF(inDb, minTh, 0.0f), hasHost());
      }
      if (_dragCurveMode == 2 || _dragCurveMode == 3) {
        const float maxCl = (_activeBand < 3) ? 0.0f : -0.1f;
        pWriteFloat(_params[clIdx], clampF(outDb, -12.0f, maxCl), hasHost());
      }
      return;
    }
    if (_dragXover >= 0) {
      const float freq = monXToFreq(lx);
      if (_dragXover == 0) {
        pWriteFloat(_params[MaxParam.lowXoverHz], clampF(freq, 40.0f, 500.0f), hasHost());
      } else {
        pWriteFloat(_params[MaxParam.highXoverHz], clampF(freq, 1200.0f, 12000.0f), hasHost());
      }
      return;
    }
    _drag.drag(_params, hasHost(), ly, mstate);
  }

  void handleStopDrag() {
    _drag.stop();
    _dragXover = -1;
    _dragCurveMode = 0;
  }

  bool handleMouseWheel(float lx, float ly, int wheelDeltaY, MouseState mstate) {
    foreach (row; 0 .. 2) {
      foreach (col; 0 .. 6) {
        KnobSlot s;
        getKnobSlot(_activeBand, row, col, s);
        if (s.paramIdx < 0) continue;
        float cx, cy;
        knobCenter(row, col, cx, cy);
        if (hitDial(lx, ly, cx, cy, KNOB_R + 10.0f)) {
          return ui.ParamDragState.wheel(_params, hasHost(), s.paramIdx, wheelDeltaY, mstate);
        }
      }
    }
    return false;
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
    const float decay = exp(-cast(float) dt * 11.0f);
    const float holdDecay = exp(-cast(float) dt * 2.2f);

    foreach (b; 0 .. NUM_BANDS) {
      const float inL  = atomicLoad(_client.engine.meterInL[b]);
      const float inR  = atomicLoad(_client.engine.meterInR[b]);
      const float outL = atomicLoad(_client.engine.meterOutL[b]);
      const float outR = atomicLoad(_client.engine.meterOutR[b]);
      const float gr   = atomicLoad(_client.engine.meterGrDb[b]);

      _dispInL[b]  = (inL  > _dispInL[b])  ? inL  : (_dispInL[b]  * decay + inL  * (1.0f - decay));
      _dispInR[b]  = (inR  > _dispInR[b])  ? inR  : (_dispInR[b]  * decay + inR  * (1.0f - decay));
      _dispOutL[b] = (outL > _dispOutL[b]) ? outL : (_dispOutL[b] * decay + outL * (1.0f - decay));
      _dispOutR[b] = (outR > _dispOutR[b]) ? outR : (_dispOutR[b] * decay + outR * (1.0f - decay));
      _dispGr[b]   = (fabs(gr) > fabs(_dispGr[b])) ? gr : (_dispGr[b] * decay + gr * (1.0f - decay));

      if (_dispOutL[b] > _holdOutL[b]) _holdOutL[b] = _dispOutL[b];
      else _holdOutL[b] = _holdOutL[b] * holdDecay + _dispOutL[b] * (1.0f - holdDecay);

      if (_dispOutR[b] > _holdOutR[b]) _holdOutR[b] = _dispOutR[b];
      else _holdOutR[b] = _holdOutR[b] * holdDecay + _dispOutR[b] * (1.0f - holdDecay);

      if (_dispGr[b] < _holdGr[b]) _holdGr[b] = _dispGr[b];
      else _holdGr[b] = _holdGr[b] * holdDecay + _dispGr[b] * (1.0f - holdDecay);
    }

    const float rms = atomicLoad(_client.engine.meterMasterRmsDb);
    _dispRms = _dispRms * 0.88f + rms * 0.12f;
  }

  // ===========================================================================
  // Drawing
  // ===========================================================================

  private float freqToMonX(float hz) const pure @safe {
    const float f = clampF(hz, 20.0f, 20000.0f);
    const float t = log10(f / 20.0f) / 3.0f; // log10(20000/20) = 3.0
    return MON_X + 8.0f + t * (MON_W - 16.0f);
  }

  private float monXToFreq(float lx) const pure @safe {
    const float t = clampF((lx - (MON_X + 8.0f)) / (MON_W - 16.0f), 0.0f, 1.0f);
    return 20.0f * pow(1000.0f, t);
  }

  private static RGBA lerpCol(RGBA a, RGBA b, float t) pure @safe {
    const float u = clampF(t, 0.0f, 1.0f);
    return RGBA(
      cast(ubyte)(a.r + u * (cast(float) b.r - cast(float) a.r)),
      cast(ubyte)(a.g + u * (cast(float) b.g - cast(float) a.g)),
      cast(ubyte)(a.b + u * (cast(float) b.b - cast(float) a.b)),
      cast(ubyte)(a.a + u * (cast(float) b.a - cast(float) a.a)));
  }

  /// Late-90s / Beast Wars pre-rendered 3D CG Phong-shaded pillow button.
  private void drawCgButton(ref Canvas c, float x, float y, float w, float h,
                            float rad, RGBA midCol, bool pressed, RGBA glowCol) {
    // 1. Deep inset dark socket + cast 3D drop shadow
    ui.pathRoundedRect(c, x - 1.2f, y - 1.2f, w + 2.4f, h + 2.4f, rad + 1.0f);
    c.fillStyle = RGBA(4, 8, 6, 235);
    c.fill();
    if (!pressed) {
      ui.pathRoundedRect(c, x + 1.8f, y + 2.4f, w, h, rad);
      c.fillStyle = RGBA(2, 6, 4, 175);
      c.fill();
    }

    // 2. Outer chamfered metallic rim
    const float ox = pressed ? (x + 0.5f) : x;
    const float oy = pressed ? (y + 1.0f) : y;
    const RGBA hiRim = pressed ? RGBA(24, 52, 34, 240)
                               : lerpCol(midCol, RGBA(210, 244, 222, 255), 0.55f);
    const RGBA loRim = pressed ? lerpCol(glowCol, RGBA(180, 255, 200, 255), 0.35f)
                               : RGBA(8, 14, 10, 250);
    ui.pathRoundedRect(c, ox, oy, w, h, rad);
    c.fillStyle = hiRim;
    c.fill();
    ui.pathRoundedRect(c, ox + 1.2f, oy + 1.2f, w - 1.2f, h - 1.2f, (rad > 1.2f) ? (rad - 1.0f) : 1.0f);
    c.fillStyle = loRim;
    c.fill();

    // 3. Multi-band Phong cylindrical vertical gradient body
    const float ix = ox + 1.5f;
    const float iy = oy + 1.5f;
    const float iw = w - 3.0f;
    const float ih = h - 3.0f;
    if (iw <= 2.0f || ih <= 2.0f) return;

    const RGBA topSpec  = pressed ? lerpCol(midCol, RGBA(14, 30, 20, 255), 0.45f)
                                  : lerpCol(midCol, RGBA(220, 252, 230, 255), 0.50f);
    const RGBA bodyHi   = pressed ? lerpCol(midCol, glowCol, 0.25f)
                                  : lerpCol(midCol, RGBA(160, 206, 176, 255), 0.18f);
    const RGBA bodyLo   = pressed ? lerpCol(midCol, glowCol, 0.42f)
                                  : lerpCol(midCol, RGBA(10, 18, 13, 255), 0.58f);
    const RGBA botBounce = pressed ? lerpCol(glowCol, RGBA(200, 255, 214, 255), 0.30f)
                                   : lerpCol(midCol, RGBA(96, 142, 112, 255), 0.22f);

    enum int BANDS = 10;
    const float bh = ih / cast(float) BANDS;
    foreach (s; 0 .. BANDS) {
      const float t = (cast(float) s + 0.5f) / cast(float) BANDS;
      RGBA col;
      if (t < 0.28f)      col = lerpCol(topSpec, bodyHi, t / 0.28f);
      else if (t < 0.82f) col = lerpCol(bodyHi, bodyLo, (t - 0.28f) / 0.54f);
      else                col = lerpCol(bodyLo, botBounce, (t - 0.82f) / 0.18f);
      // Slight horizontal inset on first/last band for rounded silhouette
      const float inset = (s == 0 || s == BANDS - 1) ? 1.5f : 0.0f;
      c.fillStyle = col;
      c.fillRect(ix + inset, iy + cast(float) s * bh, iw - inset * 2.0f, bh + 0.6f);
    }

    // 4. Glossy Beast-Wars-style specular highlight capsule near top!
    const float specH = clampF(ih * 0.26f, 2.5f, 7.0f);
    ui.pathRoundedRect(c, ix + 3.0f, iy + 1.8f, iw - 6.0f, specH, specH * 0.5f);
    c.fillStyle = pressed ? RGBA(glowCol.r, glowCol.g, glowCol.b, 55)
                          : RGBA(232, 255, 240, 78);
    c.fill();

    // 5. Inner glowing rim if pressed/lit
    if (pressed) {
      ui.drawHLine(c, ix + 2.0f, ix + iw - 2.0f, iy + 0.5f, RGBA(glowCol.r, glowCol.g, glowCol.b, 195), _scale);
      ui.drawHLine(c, ix + 2.0f, ix + iw - 2.0f, iy + ih - 1.2f, RGBA(glowCol.r, glowCol.g, glowCol.b, 165), _scale);
    }
  }

  /// 3D glass-sphere LED jewel with Phong specular pinpoint & phosphor halo.
  private void drawCgLedOrb(ref Canvas c, float cx, float cy, float r, RGBA col, bool on) {
    // Chrome bezel socket
    ui.fillCircle(c, cx, cy, r + 2.2f, RGBA(10, 16, 12, 245), _scale);
    ui.strokeCircle(c, cx, cy, r + 1.8f, RGBA(118, 152, 128, 185), 1.0f, _scale);

    if (on) {
      // Soft outer phosphor glow
      ui.fillCircle(c, cx, cy, r + 4.5f, RGBA(col.r, col.g, col.b, 48), _scale);
      ui.fillCircle(c, cx, cy, r + 2.2f, RGBA(col.r, col.g, col.b, 85), _scale);
      // Shaded glass sphere
      ui.fillCircle(c, cx, cy, r, lerpCol(col, RGBA(12, 34, 18, 255), 0.35f), _scale);
      ui.fillCircle(c, cx - r * 0.15f, cy - r * 0.15f, r * 0.78f, col, _scale);
      ui.fillCircle(c, cx - r * 0.28f, cy - r * 0.28f, r * 0.42f, RGBA(220, 255, 232, 235), _scale);
      ui.fillCircle(c, cx - r * 0.34f, cy - r * 0.34f, r * 0.22f, RGBA(255, 255, 255, 255), _scale);
    } else {
      ui.fillCircle(c, cx, cy, r, RGBA(18, 32, 22, 255), _scale);
      ui.fillCircle(c, cx - r * 0.25f, cy - r * 0.25f, r * 0.35f, RGBA(90, 120, 100, 110), _scale);
    }
  }

  /// 3D Phong-shaded chrome rack screw in panel corners.
  private void drawRackScrew(ref Canvas c, float cx, float cy, float r) {
    // Recessed counterbore
    ui.fillCircle(c, cx + 0.8f, cy + 1.0f, r + 1.5f, RGBA(6, 10, 8, 220), _scale);
    ui.fillCircle(c, cx - 0.5f, cy - 0.5f, r + 1.2f, RGBA(92, 118, 98, 120), _scale);
    // Metallic dome head
    ui.fillCircle(c, cx, cy, r, RGBA(52, 66, 56, 255), _scale);
    ui.fillCircle(c, cx - r * 0.18f, cy - r * 0.18f, r * 0.76f, RGBA(104, 128, 110, 255), _scale);
    ui.fillCircle(c, cx - r * 0.32f, cy - r * 0.32f, r * 0.36f, RGBA(194, 220, 200, 210), _scale);
    // Diagonal screw slot
    const float d = r * 0.62f;
    drawThickLine(c, cx - d, cy - d, cx + d, cy + d, 1.5f, RGBA(10, 16, 12, 240));
    drawThickLine(c, cx - d + 0.8f, cy - d + 0.8f, cx + d + 0.8f, cy + d + 0.8f, 0.8f, RGBA(168, 198, 176, 140));
  }

  /// Thick chamfered 3D molded metallic housing (for CRT bezel, decks, LCD wells).
  private void drawBevelBox(ref Canvas c, float x, float y, float w, float h,
                            RGBA fill, float rad, bool recessed) {
    if (recessed) {
      ui.pathRoundedRect(c, x - 1.5f, y - 1.5f, w + 3.0f, h + 3.0f, rad + 1.0f);
      c.fillStyle = colBevelDark;
      c.fill();
      ui.pathRoundedRect(c, x, y, w + 1.5f, h + 1.5f, rad);
      c.fillStyle = RGBA(104, 136, 112, 175);
      c.fill();
    } else {
      ui.pathRoundedRect(c, x + 2.0f, y + 2.5f, w, h, rad);
      c.fillStyle = RGBA(4, 8, 6, 165);
      c.fill();
    }

    ui.pathRoundedRect(c, x, y, w, h, rad);
    c.fillStyle = fill;
    c.fill();

    const RGBA topCol = recessed ? colBevelDark : colBevelLight;
    const RGBA botCol = recessed ? RGBA(96, 132, 106, 165) : colBevelDark;
    ui.drawHLine(c, x + rad, x + w - rad, y, topCol, _scale);
    ui.drawHLine(c, x + rad, x + w - rad, y + 1.0f, recessed ? RGBA(8, 16, 10, 160) : RGBA(148, 184, 158, 90), _scale);
    ui.drawVLine(c, x, y + rad, y + h - rad, topCol, _scale);
    ui.drawHLine(c, x + rad, x + w - rad, y + h - 1.0f, botCol, _scale);
    ui.drawVLine(c, x + w - 1.0f, y + rad, y + h - rad, botCol, _scale);
  }

  /// Late-90s / Ozone-3 style 3D Phong-shaded machined metallic rotary knob with LED ring & LCD capsule.
  private void drawCgKnob(ref Canvas c, ImageRef!RGBA cropped, box2i dirty,
                          float cx, float cy, float r, double normValD, bool bipolar,
                          RGBA accent, string label, const(char)[] valueText) {
    const float nv = clampF(cast(float) normValD, 0.0f, 1.0f);
    const float startAng = 0.75f * PI_F;
    const float sweepAng = 1.50f * PI_F;
    const float valAng   = startAng + nv * sweepAng;

    // 1. 15 discrete retro LED dots around outer ring
    enum int LEDS = 15;
    const float ledRingR = r + 5.5f;
    foreach (i; 0 .. LEDS) {
      const float frac = cast(float) i / cast(float)(LEDS - 1);
      const float ang  = startAng + frac * sweepAng;
      const float lx   = cx + cos(ang) * ledRingR;
      const float ly   = cy + sin(ang) * ledRingR;
      bool lit;
      if (bipolar) {
        lit = (nv >= 0.5f) ? (frac >= 0.49f && frac <= nv + 0.03f)
                           : (frac <= 0.51f && frac >= nv - 0.03f);
      } else {
        lit = (frac <= nv + 0.02f && nv > 0.005f);
      }
      if (lit) {
        ui.fillCircle(c, lx, ly, 2.8f, RGBA(accent.r, accent.g, accent.b, 65), _scale);
        ui.fillCircle(c, lx, ly, 1.6f, accent, _scale);
        ui.fillCircle(c, lx - 0.4f, ly - 0.4f, 0.7f, colPhosHot, _scale);
      } else {
        ui.fillCircle(c, lx, ly, 1.4f, RGBA(10, 22, 14, 220), _scale);
      }
    }

    // 2. Deep 3D cast drop shadow
    ui.fillCircle(c, cx + 3.2f, cy + 4.2f, r + 0.5f, RGBA(3, 7, 5, 195), _scale);

    // 3. Recessed chrome bezel collar
    ui.fillCircle(c, cx, cy, r + 1.0f, RGBA(10, 16, 12, 250), _scale);
    ui.fillCircle(c, cx - 0.8f, cy - 0.8f, r - 0.2f, RGBA(126, 158, 136, 220), _scale);
    ui.fillCircle(c, cx + 0.8f, cy + 0.8f, r - 0.5f, RGBA(14, 22, 17, 250), _scale);

    // 4. Sculpted 3D metallic body + concentric Phong specular dome
    ui.fillCircle(c, cx, cy, r - 1.8f, RGBA(44, 58, 49, 255), _scale);
    ui.fillCircle(c, cx - r * 0.14f, cy - r * 0.16f, r * 0.76f, RGBA(68, 88, 74, 255), _scale);
    ui.fillCircle(c, cx - r * 0.22f, cy - r * 0.24f, r * 0.54f, RGBA(98, 124, 105, 255), _scale);
    ui.fillCircle(c, cx - r * 0.28f, cy - r * 0.30f, r * 0.30f, RGBA(154, 188, 164, 225), _scale);
    ui.fillCircle(c, cx - r * 0.34f, cy - r * 0.36f, r * 0.14f, RGBA(226, 252, 234, 195), _scale);

    // Machined inner cap rim
    ui.strokeCircle(c, cx, cy, r - 4.8f, RGBA(18, 28, 22, 185), 1.2f, _scale);

    // 5. Glowing phosphor pointer groove
    const float p0x = cx + cos(valAng) * (r * 0.26f);
    const float p0y = cy + sin(valAng) * (r * 0.26f);
    const float p1x = cx + cos(valAng) * (r - 4.5f);
    const float p1y = cy + sin(valAng) * (r - 4.5f);
    drawThickLine(c, p0x + 0.8f, p0y + 1.0f, p1x + 0.8f, p1y + 1.0f, 3.0f, RGBA(6, 12, 8, 210));
    drawThickLine(c, p0x, p0y, p1x, p1y, 2.2f, accent);
    drawThickLine(c, p0x, p0y, p1x, p1y, 1.0f, colPhosHot);

    // 6. 3D Sculpted Metallic Nameplate above knob + recessed green LCD capsule below
    const float plW = 78.0f;
    const float plH = 13.5f;
    const float plX = cx - plW * 0.5f;
    const float plY = cy - r - 22.5f;
    // Recessed dark mounting border + cast shadow
    ui.pathRoundedRect(c, plX + 1.0f, plY + 1.4f, plW, plH, 3.0f);
    c.fillStyle = RGBA(3, 7, 5, 190);
    c.fill();
    ui.pathRoundedRect(c, plX - 0.6f, plY - 0.6f, plW + 1.2f, plH + 1.2f, 3.2f);
    c.fillStyle = RGBA(10, 16, 12, 240);
    c.fill();
    // 3D Phong metallic horizontal nameplate gradient
    enum int PB = 5;
    const float pbh = plH / cast(float) PB;
    foreach (s; 0 .. PB) {
      const float t = (cast(float) s + 0.5f) / cast(float) PB;
      const RGBA pCol = (t < 0.42f)
        ? lerpCol(RGBA(98, 128, 108, 255), RGBA(52, 70, 58, 255), t / 0.42f)
        : lerpCol(RGBA(52, 70, 58, 255), RGBA(26, 36, 30, 255), (t - 0.42f) / 0.58f);
      c.fillStyle = pCol;
      c.fillRect(plX + 0.8f, plY + cast(float) s * pbh, plW - 1.6f, pbh + 0.5f);
    }
    // Specular top bevel + dark bottom edge + tiny chrome rivets on left/right
    ui.drawHLine(c, plX + 2.0f, plX + plW - 2.0f, plY + 0.6f, RGBA(186, 224, 198, 165), _scale);
    ui.drawHLine(c, plX + 2.0f, plX + plW - 2.0f, plY + plH - 0.8f, RGBA(6, 12, 8, 230), _scale);
    ui.fillCircle(c, plX + 4.0f, plY + plH * 0.5f, 1.1f, RGBA(186, 220, 196, 210), _scale);
    ui.fillCircle(c, plX + plW - 4.0f, plY + plH * 0.5f, 1.1f, RGBA(186, 220, 196, 210), _scale);

    ui.drawTxtFit(_font, cropped, dirty, _scale, label, cx + 0.7f, plY + plH * 0.5f + 1.0f,
                  plW - 12.0f, 8.6f, RGBA(4, 10, 6, 235), HorizontalAlignment.center);
    ui.drawTxtFit(_font, cropped, dirty, _scale, label, cx, plY + plH * 0.5f + 0.3f,
                  plW - 12.0f, 8.6f, colPhosHot, HorizontalAlignment.center);

    const float pillW = 64.0f;
    const float pillH = 14.5f;
    const float pillY = cy + r + 5.0f;
    drawBevelBox(c, cx - pillW * 0.5f, pillY, pillW, pillH, colLcdBg, 3.0f, true);
    ui.drawTxtFit(_font, cropped, dirty, _scale, valueText, cx, pillY + pillH * 0.5f + 0.5f,
                  pillW - 6.0f, 9.2f, colLcdText, HorizontalAlignment.center);
  }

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
      drawUpperStage(c, cropped, dirty);
      drawBandStrip(c, cropped, dirty);
      drawControlDeck(c, cropped, dirty);

      c.restore();
    }
  }

  private void drawChassis(ref Canvas c) {
    // Vertical brushed gunmetal-olive metallic plate gradient
    enum int STRIPS = 18;
    const float sh = cast(float) BASE_HEIGHT / cast(float) STRIPS;
    foreach (s; 0 .. STRIPS) {
      const float t = cast(float) s / cast(float)(STRIPS - 1);
      // Metallic cylindrical sheen across the faceplate
      const float sheen = 0.5f + 0.5f * sin(t * PI_F * 1.15f);
      const RGBA col = lerpCol(RGBA(24, 32, 27, 255), RGBA(44, 58, 49, 255), sheen * 0.72f);
      c.fillStyle = col;
      c.fillRect(0, cast(float) s * sh, BASE_WIDTH, sh + 1.0f);
    }

    // Fine brushed-metal horizontal grooves
    for (float y = 2.0f; y < BASE_HEIGHT; y += 3.0f) {
      ui.drawHLine(c, 0, BASE_WIDTH, y, RGBA(14, 22, 17, 44), _scale);
    }

    // Chunky 3D outer metallic rack chamfer
    ui.drawHLine(c, 0, BASE_WIDTH, 0, RGBA(154, 190, 164, 210), _scale);
    ui.drawHLine(c, 0, BASE_WIDTH, 1.5f, RGBA(98, 128, 106, 150), _scale);
    ui.drawVLine(c, 0, 0, BASE_HEIGHT, RGBA(134, 168, 144, 185), _scale);
    ui.drawHLine(c, 0, BASE_WIDTH, BASE_HEIGHT - 1.5f, colBevelDark, _scale);
    ui.drawVLine(c, BASE_WIDTH - 1.5f, 0, BASE_HEIGHT, colBevelDark, _scale);

    // 4 Corner 3D Chrome Rack Screws!
    drawRackScrew(c, 9.0f, 9.0f, 4.2f);
    drawRackScrew(c, BASE_WIDTH - 9.0f, 9.0f, 4.2f);
    drawRackScrew(c, 9.0f, BASE_HEIGHT - 9.0f, 4.2f);
    drawRackScrew(c, BASE_WIDTH - 9.0f, BASE_HEIGHT - 9.0f, 4.2f);
  }

  private void drawHeader(ref Canvas c, ImageRef!RGBA cropped, box2i dirty) {
    // Sculpted top metallic rail
    enum int HB = 8;
    const float hbh = HDR_H / cast(float) HB;
    foreach (s; 0 .. HB) {
      const float t = cast(float) s / cast(float)(HB - 1);
      c.fillStyle = lerpCol(RGBA(50, 66, 56, 255), RGBA(22, 30, 25, 255), t);
      c.fillRect(0, cast(float) s * hbh, BASE_WIDTH, hbh + 0.6f);
    }
    // Re-stamp top corner screws on top of header rail
    drawRackScrew(c, 9.0f, 9.0f, 4.2f);
    drawRackScrew(c, BASE_WIDTH - 9.0f, 9.0f, 4.2f);

    ui.drawHLine(c, 0, BASE_WIDTH, HDR_H - 1.5f, colBevelDark, _scale);
    ui.drawHLine(c, 0, BASE_WIDTH, HDR_H, RGBA(122, 156, 132, 145), _scale);

    // Left: Heavy-Duty Sculpted Armored Chrome Beast Wars / PS1 Emblem Plate!
    const bool bypassed = pReadBool(_params[MaxParam.bypass]);
    {
      const float ex = 14.0f, ey = 2.0f, ew = 269.0f, eh = 40.0f;
      const float cut = 9.0f;

      // Helper for octagonal armored shield polygon
      void armorPath(float ox, float oy, float inset) {
        const float x0 = ex + ox + inset;
        const float y0 = ey + oy + inset;
        const float x1 = ex + ox + ew - inset;
        const float y1 = ey + oy + eh - inset;
        const float c0 = (cut - inset * 0.5f > 2.0f) ? (cut - inset * 0.5f) : 2.0f;
        c.beginPath();
        c.moveTo(x0 + c0, y0);
        c.lineTo(x1 - 3.0f, y0);
        c.lineTo(x1, y0 + 5.0f);
        c.lineTo(x1 - c0, y1);
        c.lineTo(x0 + 3.0f, y1);
        c.lineTo(x0, y1 - 5.0f);
        c.closePath();
      }

      // 1. Deep heavy 3D cast drop shadow
      armorPath(2.8f, 3.2f, 0.0f);
      c.fillStyle = RGBA(2, 5, 3, 235);
      c.fill();

      // 2. Heavy outer dark gunmetal armor base
      armorPath(0.0f, 0.0f, 0.0f);
      c.fillStyle = RGBA(12, 18, 14, 255);
      c.fill();

      // 3. Thick bright brushed-chrome top-left chamfered armor rim
      armorPath(-0.4f, -0.4f, 1.0f);
      c.fillStyle = RGBA(184, 224, 196, 245);
      c.fill();

      // 4. Mid-tone machined steel armor plate
      armorPath(0.6f, 0.6f, 2.2f);
      c.fillStyle = RGBA(58, 78, 65, 255);
      c.fill();

      // 5. Recessed deep dark emerald-steel armored core well
      armorPath(0.0f, 0.0f, 4.2f);
      c.fillStyle = RGBA(8, 22, 13, 255);
      c.fill();

      // Horizontal metallic sheen bands inside the core well
      c.fillStyle = RGBA(142, 248, 174, 38);
      c.fillRect(ex + 12.0f, ey + 5.0f, ew - 24.0f, 11.0f);
      c.fillStyle = RGBA(36, 112, 62, 32);
      c.fillRect(ex + 10.0f, ey + 16.0f, ew - 22.0f, 9.0f);

      // 4 Heavy 3D chrome corner rivets bolted onto the armor frame!
      drawRackScrew(c, ex + 10.5f,      ey + 7.5f,       2.6f);
      drawRackScrew(c, ex + ew - 8.5f,  ey + 7.5f,       2.6f);
      drawRackScrew(c, ex + 7.5f,       ey + eh - 7.5f,  2.6f);
      drawRackScrew(c, ex + ew - 12.0f, ey + eh - 7.5f,  2.6f);

      // 6. Heavy bolted chrome turret housing for the 3D glass power orb!
      const float orbX = ex + 26.0f;
      const float orbY = ey + eh * 0.5f;
      ui.fillCircle(c, orbX + 1.4f, orbY + 1.6f, 11.2f, RGBA(3, 8, 5, 230), _scale);
      ui.fillCircle(c, orbX - 0.6f, orbY - 0.6f, 10.6f, RGBA(154, 192, 166, 235), _scale);
      ui.fillCircle(c, orbX + 0.5f, orbY + 0.5f, 10.2f, RGBA(24, 36, 28, 255), _scale);
      ui.fillCircle(c, orbX,        orbY,         8.6f, RGBA(44, 62, 50, 255), _scale);
      drawCgLedOrb(c, orbX, orbY, 5.8f, bypassed ? colClipRed : colPhosMaster, true);

      // 7. Chunky 3D beveled cyber-vent energy bars on right wing!
      foreach (k; 0 .. 3) {
        const float sx = ex + ew - 46.0f + cast(float) k * 10.0f;
        // Dark inset slot
        c.beginPath();
        c.moveTo(sx + 6.0f, ey + 6.5f); c.lineTo(sx + 13.0f, ey + 6.5f);
        c.lineTo(sx + 6.0f, ey + eh - 6.5f); c.lineTo(sx - 1.0f, ey + eh - 6.5f);
        c.closePath();
        c.fillStyle = RGBA(4, 10, 6, 240);
        c.fill();
        // Glowing 3D energy bar inside slot
        c.beginPath();
        c.moveTo(sx + 6.8f, ey + 7.5f); c.lineTo(sx + 11.8f, ey + 7.5f);
        c.lineTo(sx + 5.4f, ey + eh - 7.5f); c.lineTo(sx + 0.4f, ey + eh - 7.5f);
        c.closePath();
        c.fillStyle = (k == 0) ? RGBA(52, 244, 112, 235)
                    : ((k == 1) ? RGBA(154, 255, 184, 210) : RGBA(255, 198, 54, 230));
        c.fill();
      }

      // Thick glowing emerald plasma rail separating title & subtitle
      ui.fillBox(c, ex + 43.0f, ey + 26.0f, ew - 92.0f, 2.2f, RGBA(52, 244, 112, 210), _scale);
      ui.drawHLine(c, ex + 43.0f, ex + ew - 49.0f, ey + 26.0f, colPhosHot, _scale);

      // 8. Heavy Bold 5-Pass 3D Chrome-Extruded Block Title ("KDR MAXIMIZER")!
      const float tx = ex + 44.0f;
      const float ty = ey + 15.5f;
      const float fs = 17.5f;
      // Deep drop shadow
      ui.drawTxt(_font, cropped, dirty, _scale, "KDR MAXIMIZER", tx + 2.8f, ty + 2.6f, fs, RGBA(2, 6, 3, 250), HorizontalAlignment.left);
      // Chunky 3D steel extrusion
      ui.drawTxt(_font, cropped, dirty, _scale, "KDR MAXIMIZER", tx + 1.8f, ty + 1.7f, fs, RGBA(18, 92, 44, 255), HorizontalAlignment.left);
      ui.drawTxt(_font, cropped, dirty, _scale, "KDR MAXIMIZER", tx + 1.0f, ty + 0.9f, fs, RGBA(44, 176, 86, 255), HorizontalAlignment.left);
      // Bright chrome top-left specular bevel
      ui.drawTxt(_font, cropped, dirty, _scale, "KDR MAXIMIZER", tx - 0.8f, ty - 0.8f, fs, RGBA(236, 255, 242, 250), HorizontalAlignment.left);
      // Muscular bold double-struck phosphor face
      ui.drawTxt(_font, cropped, dirty, _scale, "KDR MAXIMIZER", tx,        ty,        fs, colPhosMaster, HorizontalAlignment.left);
      ui.drawTxt(_font, cropped, dirty, _scale, "KDR MAXIMIZER", tx + 0.6f, ty,        fs, RGBA(164, 255, 192, 210), HorizontalAlignment.left);

      // Embossed industrial sub-designation
      ui.drawTxt(_font, cropped, dirty, _scale, "/// MK-III MULTIBAND LIMITER", tx + 1.0f, ey + 33.0f, 8.2f, colLcdText, HorizontalAlignment.left);
    }

    // Center: 3D CG prev/next buttons flanking recessed green LCD Preset Window
    drawCgButton(c, 288.0f, 9.0f, 22.0f, 26.0f, 4.0f, RGBA(52, 70, 58, 255), false, colPhosMaster);
    ui.drawTxt(_font, cropped, dirty, _scale, "<", 299.0f, 22.0f, 11.5f, colPhosHot, HorizontalAlignment.center);

    drawBevelBox(c, 312.0f, 9.0f, 156.0f, 26.0f, colLcdBg, 3.0f, true);
    const int pIdx = (_client !is null) ? clampI(_client.currentPresetIdx, 0, NUM_MAX_PRESETS - 1) : 0;
    ui.drawTxtFit(_font, cropped, dirty, _scale, maximizerPresetNames[pIdx],
                  390.0f, 22.0f, 148.0f, 10.8f, colLcdText, HorizontalAlignment.center);

    drawCgButton(c, 470.0f, 9.0f, 22.0f, 26.0f, 4.0f, RGBA(52, 70, 58, 255), false, colPhosMaster);
    ui.drawTxt(_font, cropped, dirty, _scale, ">", 481.0f, 22.0f, 11.5f, colPhosHot, HorizontalAlignment.center);

    // Character selector (CLEAN / PUNCH / TUBE) — Beast Wars 3D glossy gel buttons!
    const int ch = pReadInt(_params[MaxParam.masterChar]);
    foreach (i; 0 .. 3) {
      const float bx = 498.0f + cast(float) i * 46.0f;
      const bool on = (ch == i);
      drawCgButton(c, bx, 10.0f, 44.0f, 24.0f, 5.0f,
                   on ? RGBA(26, 98, 52, 255) : RGBA(48, 64, 54, 255), on, colPhosMaster);
      ui.drawTxt(_font, cropped, dirty, _scale, limiterCharNames[i],
                 bx + 22.0f, 22.5f + (on ? 0.6f : 0.0f), 8.6f,
                 on ? colPhosHot : colTextBright, HorizontalAlignment.center);
    }

    // Phase 1 Mastering Utilities: MONO / DLTA / HPF / DITH
    const bool monoOn  = pReadBool(_params[MaxParam.monoCheck]);
    const bool deltaOn = pReadBool(_params[MaxParam.deltaListen]);
    const int  hpfM    = clampI(pReadInt(_params[MaxParam.hpfMode]), 0, 2);
    const int  dithM   = clampI(pReadInt(_params[MaxParam.ditherMode]), 0, 2);

    drawCgButton(c, 642.0f, 10.0f, 42.0f, 24.0f, 5.0f,
                 monoOn ? RGBA(126, 96, 22, 255) : RGBA(44, 58, 49, 255), monoOn, colGrAmber);
    ui.drawTxt(_font, cropped, dirty, _scale, "MONO", 663.0f, 22.5f + (monoOn ? 0.6f : 0.0f), 8.2f,
               monoOn ? RGBA(255, 244, 188, 255) : colTextMuted, HorizontalAlignment.center);

    drawCgButton(c, 686.0f, 10.0f, 42.0f, 24.0f, 5.0f,
                 deltaOn ? RGBA(126, 46, 22, 255) : RGBA(44, 58, 49, 255), deltaOn, colClipRed);
    ui.drawTxt(_font, cropped, dirty, _scale, "DLTA", 707.0f, 22.5f + (deltaOn ? 0.6f : 0.0f), 8.2f,
               deltaOn ? RGBA(255, 206, 188, 255) : colTextMuted, HorizontalAlignment.center);

    static immutable string[3] hpfShort = ["HPF", "20Hz", "30Hz"];
    drawCgButton(c, 732.0f, 10.0f, 48.0f, 24.0f, 5.0f,
                 (hpfM > 0) ? RGBA(26, 98, 52, 255) : RGBA(44, 58, 49, 255), hpfM > 0, colPhosLow);
    ui.drawTxt(_font, cropped, dirty, _scale, hpfShort[hpfM], 756.0f, 22.5f + ((hpfM > 0) ? 0.6f : 0.0f), 8.2f,
               (hpfM > 0) ? colPhosHot : colTextMuted, HorizontalAlignment.center);

    static immutable string[3] dithShort = ["DITH", "24b", "16b"];
    drawCgButton(c, 782.0f, 10.0f, 48.0f, 24.0f, 5.0f,
                 (dithM > 0) ? RGBA(26, 98, 52, 255) : RGBA(44, 58, 49, 255), dithM > 0, colPhosHigh);
    ui.drawTxt(_font, cropped, dirty, _scale, dithShort[dithM], 806.0f, 22.5f + ((dithM > 0) ? 0.6f : 0.0f), 8.2f,
               (dithM > 0) ? colPhosHot : colTextMuted, HorizontalAlignment.center);

    // Phase 2B Oversampling toggle button (1x / 2x / 4x)
    const int osM = clampI(pReadInt(_params[MaxParam.oversample]), 0, 2);
    static immutable string[3] osShort = ["1xOS", "2xOS", "4xOS"];
    drawCgButton(c, 834.0f, 10.0f, 44.0f, 24.0f, 5.0f,
                 (osM > 0) ? RGBA(26, 98, 52, 255) : RGBA(44, 58, 49, 255), osM > 0, colPhosMaster);
    ui.drawTxt(_font, cropped, dirty, _scale, osShort[osM], 856.0f, 22.5f + ((osM > 0) ? 0.6f : 0.0f), 8.2f,
               (osM > 0) ? colPhosHot : colTextMuted, HorizontalAlignment.center);

    // Chunky 3D CG Power / Bypass button
    drawCgButton(c, 882.0f, 10.0f, 64.0f, 24.0f, 6.0f,
                 bypassed ? RGBA(112, 36, 34, 255) : RGBA(28, 92, 48, 255),
                 bypassed, bypassed ? colClipRed : colPhosMaster);
    drawPowerIcon(c, 894.0f, 22.0f + (bypassed ? 0.6f : 0.0f), 4.6f, bypassed ? colClipRed : colPhosHot);
    ui.drawTxt(_font, cropped, dirty, _scale, bypassed ? "BYP" : "ON",
               922.0f, 22.5f + (bypassed ? 0.6f : 0.0f), 9.0f,
               bypassed ? RGBA(255, 190, 186, 255) : colPhosHot, HorizontalAlignment.center);
  }

  private void drawUpperStage(ref Canvas c, ImageRef!RGBA cropped, box2i dirty) {
    // Thick molded 3D metallic CRT hood around the green phosphor screen
    drawBevelBox(c, STAGE_X - 3.0f, STAGE_Y - 3.0f, STAGE_W + 6.0f, STAGE_H + 6.0f, RGBA(28, 38, 32, 255), 8.0f, false);
    drawBevelBox(c, STAGE_X, STAGE_Y, STAGE_W, STAGE_H, colCrtBg, 6.0f, true);

    // Subtle CRT glass top reflection sheen
    ui.pathRoundedRect(c, STAGE_X + 6.0f, STAGE_Y + 3.0f, STAGE_W - 12.0f, 14.0f, 5.0f);
    c.fillStyle = RGBA(130, 240, 166, 14);
    c.fill();

    // CRT phosphor scanlines across the whole display bay
    for (float y = STAGE_Y + 2.0f; y < STAGE_Y + STAGE_H - 2.0f; y += 3.0f) {
      ui.drawHLine(c, STAGE_X + 2.0f, STAGE_X + STAGE_W - 2.0f, y, RGBA(22, 68, 36, 34), _scale);
    }

    // Inner zone dividers
    ui.drawVLine(c, CURVE_X + CURVE_W + 4.0f, STAGE_Y + 6.0f, STAGE_Y + STAGE_H - 6.0f, colCrtGridMajor, _scale);
    ui.drawVLine(c, MON_X + MON_W + 4.0f, STAGE_Y + 6.0f, STAGE_Y + STAGE_H - 6.0f, colCrtGridMajor, _scale);

    drawTransferCurve(c, cropped, dirty);
    final switch (_viewMode) {
      case MaxViewMode.monitor: drawScrollingMonitor(c, cropped, dirty); break;
      case MaxViewMode.spec3d:  drawSpec3D(c, cropped, dirty); break;
      case MaxViewMode.bands:   drawBandsSpectrum(c, cropped, dirty); break;
      case MaxViewMode.field:   drawSoundField(c, cropped, dirty); break;
    }
    drawMasteringMeters(c, cropped, dirty);
  }

  private void drawTransferCurve(ref Canvas c, ImageRef!RGBA cropped, box2i dirty) {
    const float gx = CURVE_X + 22.0f;
    const float gy = CURVE_Y + 18.0f;
    const float gw = CURVE_W - 30.0f;
    const float gh = CURVE_H - 34.0f;
    const RGBA accent = bandAccent(_activeBand);

    // Distinct curve colors so all 4 bands (LOW / MID / HIGH / MASTER) read clearly at once
    static immutable RGBA[4] curveCols = [
      colPhosLow,                   // LOW:    emerald-teal
      colPhosMid,                   // MID:    pure phosphor green
      colPhosHigh,                  // HIGH:   bright lime-chartreuse
      RGBA(232, 255, 168, 255),     // MASTER: luminous mint-gold
    ];

    // 4x4 phosphor grid (-48..0 dB in 12 dB steps)
    foreach (i; 0 .. 5) {
      const float t = cast(float) i / 4.0f;
      const float x = gx + t * gw;
      const float y = gy + t * gh;
      const RGBA gCol = (i == 0 || i == 4) ? colCrtGridMajor : colCrtGrid;
      ui.drawVLine(c, x, gy, gy + gh, gCol, _scale);
      ui.drawHLine(c, gx, gx + gw, y, gCol, _scale);
    }

    // Diagonal 1:1 unity reference line
    foreach (seg; 0 .. 16) {
      if ((seg & 1) != 0) continue;
      const float t0 = cast(float) seg / 16.0f;
      const float t1 = cast(float)(seg + 1) / 16.0f;
      drawThickLine(c, gx + t0 * gw, gy + (1.0f - t0) * gh,
                       gx + t1 * gw, gy + (1.0f - t1) * gh, 1.0f, RGBA(72, 134, 90, 110));
    }

    // Helper to evaluate a band's transfer output dB
    float evalBandDb(int b, float inDb) {
      if (_client is null) return inDb;
      if (b < 3) return evalBandTransferDb(inDb, _client.cachedCfg.bands[b]);
      return evalMasterTransferDb(inDb, _client.cachedCfg.master);
    }

    // Threshold & Ceiling guide lines for the active band
    float threshDb = -6.0f, ceilDb = -0.3f;
    if (_client !is null) {
      if (_activeBand < 3) {
        threshDb = _client.cachedCfg.bands[_activeBand].threshDb;
        ceilDb   = _client.cachedCfg.bands[_activeBand].ceilDb;
      } else {
        threshDb = _client.cachedCfg.master.threshDb;
        ceilDb   = _client.cachedCfg.master.ceilDb;
      }
    }
    const float thNorm = clampF((threshDb + 48.0f) / 48.0f, 0.0f, 1.0f);
    const float clNorm = clampF((ceilDb + 48.0f) / 48.0f, 0.0f, 1.0f);
    ui.drawVLine(c, gx + thNorm * gw, gy, gy + gh, RGBA(accent.r, accent.g, accent.b, 95), _scale);
    ui.drawHLine(c, gx, gx + gw, gy + (1.0f - clNorm) * gh, RGBA(255, 196, 64, 135), _scale);

    // 1. Draw all INACTIVE bands first as crisp color-coded multiband ghost curves + live dots!
    enum int STEPS = 48;
    foreach (b; 0 .. NUM_BANDS) {
      if (b == _activeBand) continue;
      const RGBA col = curveCols[b];
      const RGBA ghostCol = RGBA(col.r, col.g, col.b, 115);
      float prevX = 0.0f, prevY = 0.0f;
      foreach (i; 0 .. STEPS + 1) {
        const float t = cast(float) i / cast(float) STEPS;
        const float inDb = -48.0f + t * 48.0f;
        const float outDb = evalBandDb(b, inDb);
        const float py = gy + (1.0f - clampF((outDb + 48.0f) / 48.0f, 0.0f, 1.0f)) * gh;
        const float px = gx + t * gw;
        if (i > 0) {
          drawThickLine(c, prevX, prevY, px, py, 1.25f, ghostCol);
        }
        prevX = px;
        prevY = py;
      }

      // Secondary live operating dot on inactive band curve
      const float bIn = (_dispInL[b] > _dispInR[b]) ? _dispInL[b] : _dispInR[b];
      if (bIn > -48.0f) {
        const float inT  = clampF((bIn + 48.0f) / 48.0f, 0.0f, 1.0f);
        const float outT = clampF((evalBandDb(b, bIn) + 48.0f) / 48.0f, 0.0f, 1.0f);
        const float dx = gx + inT * gw;
        const float dy = gy + (1.0f - outT) * gh;
        ui.fillCircle(c, dx, dy, 3.6f, RGBA(col.r, col.g, col.b, 55), _scale);
        ui.fillCircle(c, dx, dy, 1.8f, RGBA(col.r, col.g, col.b, 210), _scale);
      }
    }

    // 2. Draw ACTIVE band curve on top with full phosphor glow + crisp bright core!
    const RGBA actCol = curveCols[_activeBand];
    float prevX = 0.0f, prevY = 0.0f;
    foreach (i; 0 .. STEPS + 1) {
      const float t = cast(float) i / cast(float) STEPS;
      const float inDb = -48.0f + t * 48.0f;
      const float outDb = evalBandDb(_activeBand, inDb);
      const float py = gy + (1.0f - clampF((outDb + 48.0f) / 48.0f, 0.0f, 1.0f)) * gh;
      const float px = gx + t * gw;
      if (i > 0) {
        drawThickLine(c, prevX, prevY, px, py, 4.6f, RGBA(actCol.r, actCol.g, actCol.b, 62));
        drawThickLine(c, prevX, prevY, px, py, 2.0f, actCol);
        drawThickLine(c, prevX, prevY, px, py, 0.8f, colPhosHot);
      }
      prevX = px;
      prevY = py;
    }

    // Active band live bouncing phosphor dot + faint crosshair
    const float curIn = (_dispInL[_activeBand] > _dispInR[_activeBand]) ? _dispInL[_activeBand] : _dispInR[_activeBand];
    if (curIn > -48.0f) {
      const float inT  = clampF((curIn + 48.0f) / 48.0f, 0.0f, 1.0f);
      const float outT = clampF((evalBandDb(_activeBand, curIn) + 48.0f) / 48.0f, 0.0f, 1.0f);
      const float dx = gx + inT * gw;
      const float dy = gy + (1.0f - outT) * gh;
      ui.drawVLine(c, dx, dy, gy + gh, RGBA(actCol.r, actCol.g, actCol.b, 55), _scale);
      ui.drawHLine(c, gx, dx, dy, RGBA(actCol.r, actCol.g, actCol.b, 55), _scale);
      ui.fillCircle(c, dx, dy, 6.5f, RGBA(actCol.r, actCol.g, actCol.b, 72), _scale);
      ui.fillCircle(c, dx, dy, 3.0f, colPhosHot, _scale);
    }

    // Header: Title + compact L / M / H / MST color legend
    ui.drawTxt(_font, cropped, dirty, _scale, "CURVES", gx, CURVE_Y + 8.0f, 9.0f, colLcdText, HorizontalAlignment.left);
    static immutable string[4] legLbls = ["L", "M", "H", "MST"];
    static immutable float[4]  legXs   = [112.0f, 136.0f, 160.0f, 192.0f];
    foreach (b; 0 .. 4) {
      const bool sel = (b == _activeBand);
      const RGBA lc = curveCols[b];
      const float lx = CURVE_X + legXs[b];
      ui.fillCircle(c, lx - 6.0f, CURVE_Y + 8.0f, sel ? 2.6f : 1.8f, sel ? lc : RGBA(lc.r, lc.g, lc.b, 120), _scale);
      ui.drawTxt(_font, cropped, dirty, _scale, legLbls[b], lx, CURVE_Y + 8.0f, 8.2f,
                 sel ? colPhosHot : RGBA(lc.r, lc.g, lc.b, 150), HorizontalAlignment.left);
    }

    ui.drawTxt(_font, cropped, dirty, _scale, "0",   gx - 12.0f, gy + 3.0f,         8.5f, colTextDim, HorizontalAlignment.center);
    ui.drawTxt(_font, cropped, dirty, _scale, "-24", gx - 12.0f, gy + gh * 0.5f,    8.5f, colTextDim, HorizontalAlignment.center);
    ui.drawTxt(_font, cropped, dirty, _scale, "-48", gx - 12.0f, gy + gh - 2.0f,    8.5f, colTextDim, HorizontalAlignment.center);
    ui.drawTxt(_font, cropped, dirty, _scale, "IN dB", gx + gw * 0.5f, gy + gh + 10.0f, 8.5f, colTextDim, HorizontalAlignment.center);
  }

  /// Draws anime/PS1 tactical HUD corner brackets around a monitor viewport.
  private void drawHudBrackets(ref Canvas c, float x, float y, float w, float h, RGBA col) {
    const float L = 11.0f;
    // Top-left
    drawThickLine(c, x, y, x + L, y, 1.8f, col);
    drawThickLine(c, x, y, x, y + L, 1.8f, col);
    // Top-right
    drawThickLine(c, x + w - L, y, x + w, y, 1.8f, col);
    drawThickLine(c, x + w, y, x + w, y + L, 1.8f, col);
    // Bottom-left
    drawThickLine(c, x, y + h, x + L, y + h, 1.8f, col);
    drawThickLine(c, x, y + h - L, x, y + h, 1.8f, col);
    // Bottom-right
    drawThickLine(c, x + w - L, y + h, x + w, y + h, 1.8f, col);
    drawThickLine(c, x + w, y + h - L, x + w, y + h, 1.8f, col);
  }

  private void drawScrollingMonitor(ref Canvas c, ImageRef!RGBA cropped, box2i dirty) {
    const float mx = MON_X + 6.0f;
    const float my = MON_Y + 18.0f;
    const float mw = MON_W - 12.0f;
    const float mh = MON_H - 26.0f;
    const RGBA accent = bandAccent(_activeBand);

    // Sleek 2000s mastering grid (0, -12, -24, -36, -48 dB)
    foreach (i; 0 .. 5) {
      const float y = my + (cast(float) i / 4.0f) * mh;
      ui.drawHLine(c, mx, mx + mw, y, (i == 0 || i == 4) ? colCrtGridMajor : colCrtGrid, _scale);
    }
    foreach (i; 1 .. 8) {
      const float x = mx + (cast(float) i / 8.0f) * mw;
      ui.drawVLine(c, x, my, my + mh, RGBA(22, 58, 34, 110), _scale);
    }

    if (_client !is null) {
      const int wIdx = atomicLoad(_client.engine.histWriteIdx);
      enum int N = MaximizerEngine.HIST_LEN;
      const float stepX = mw / cast(float)(N - 1);

      // 1. Smooth 2000s translucent input silhouette + glowing phosphor output waveform + crisp crest line
      float prevOutX = mx, prevOutY = my + mh;
      foreach (i; 0 .. N) {
        const int idx = (wIdx + 1 + i) & (N - 1);
        const float inDb  = _client.engine.histInDb[_activeBand][idx];
        const float outDb = _client.engine.histOutDb[_activeBand][idx];
        const float inN  = clampF((inDb  + 48.0f) / 48.0f, 0.0f, 1.0f);
        const float outN = clampF((outDb + 48.0f) / 48.0f, 0.0f, 1.0f);
        const float x = mx + cast(float) i * stepX;

        if (inN > 0.01f) {
          const float hIn = inN * mh;
          c.fillStyle = RGBA(22, 92, 48, 118);
          c.fillRect(x, my + mh - hIn, stepX + 0.6f, hIn);
        }
        if (outN > 0.01f) {
          const float hOut = outN * mh;
          const float yTop = my + mh - hOut;
          // Smooth two-tone emerald depth gradient (richer deeper base, luminous top)
          const float hiBand = hOut * 0.28f;
          c.fillStyle = RGBA(accent.r / 2, cast(ubyte) clampI(cast(int)(accent.g * 0.72f), 0, 255), accent.b / 2, 138);
          c.fillRect(x, yTop + hiBand, stepX + 0.6f, hOut - hiBand);
          c.fillStyle = RGBA(accent.r, accent.g, accent.b, 168);
          c.fillRect(x, yTop, stepX + 0.6f, hiBand + 0.6f);
        }

        const float curOutY = my + mh - outN * mh;
        if (i > 0 && outN > 0.02f) {
          drawThickLine(c, prevOutX, prevOutY, x, curOutY, 1.3f, RGBA(184, 255, 204, 215));
        }
        prevOutX = x;
        prevOutY = curOutY;
      }

      // 2. Sleek 2000s glowing amber-gold Gain Reduction trace + soft translucent curtain
      float prevX = mx, prevY = my;
      foreach (i; 0 .. N) {
        const int idx = (wIdx + 1 + i) & (N - 1);
        const float grDb = _client.engine.histGrDb[_activeBand][idx];
        const float grDrop = clampF(-grDb / 24.0f, 0.0f, 1.0f) * (mh * 0.72f);
        const float x = mx + cast(float) i * stepX;
        const float y = my + grDrop;
        if (grDrop > 0.8f) {
          c.fillStyle = RGBA(255, 186, 52, 54);
          c.fillRect(x, my, stepX + 0.6f, grDrop);
        }
        if (i > 0) {
          drawThickLine(c, prevX, prevY, x, y, 3.6f, RGBA(255, 152, 36, 58));
          drawThickLine(c, prevX, prevY, x, y, 1.8f, colGrAmber);
          drawThickLine(c, prevX, prevY, x, y, 0.7f, RGBA(255, 248, 200, 210));
        }
        prevX = x;
        prevY = y;
      }
    }

    // Threshold & Ceiling reference lines + sleek right-edge pointer tabs
    const float thDb = (_activeBand < 3)
      ? pReadFloat(_params[bandParamBase(_activeBand) + 1])
      : pReadFloat(_params[MaxParam.masterThresh]);
    const float clDb = (_activeBand < 3)
      ? pReadFloat(_params[bandParamBase(_activeBand) + 2])
      : pReadFloat(_params[MaxParam.masterCeil]);

    const float yTh = my + (1.0f - clampF((thDb + 48.0f) / 48.0f, 0.0f, 1.0f)) * mh;
    const float yCl = my + (1.0f - clampF((clDb + 48.0f) / 48.0f, 0.0f, 1.0f)) * mh;
    ui.drawHLine(c, mx, mx + mw, yTh, RGBA(accent.r, accent.g, accent.b, 155), _scale);
    ui.drawHLine(c, mx, mx + mw, yCl, RGBA(255, 202, 62, 195), _scale);

    c.beginPath();
    c.moveTo(mx + mw - 6.0f, yTh); c.lineTo(mx + mw, yTh - 3.5f); c.lineTo(mx + mw, yTh + 3.5f);
    c.closePath();
    c.fillStyle = accent;
    c.fill();

    c.beginPath();
    c.moveTo(mx + mw - 6.0f, yCl); c.lineTo(mx + mw, yCl - 3.5f); c.lineTo(mx + mw, yCl + 3.5f);
    c.closePath();
    c.fillStyle = colGrAmber;
    c.fill();

    // Clean 2000s header + status badge
    const bool limiting = (_dispGr[_activeBand] < -0.4f);
    ui.drawTxt(_font, cropped, dirty, _scale, "REAL-TIME WAVEFORM & GAIN REDUCTION",
               mx + 2.0f, MON_Y + 8.0f, 9.2f, colLcdText, HorizontalAlignment.left);
    ui.pathRoundedRect(c, mx + mw - 84.0f, MON_Y + 2.5f, 82.0f, 12.0f, 3.0f);
    c.fillStyle = limiting ? RGBA(116, 44, 16, 215) : RGBA(16, 48, 26, 195);
    c.fill();
    ui.drawTxt(_font, cropped, dirty, _scale, limiting ? "LIMIT ACTIVE" : "STANDBY",
               mx + mw - 43.0f, MON_Y + 8.5f, 8.2f, limiting ? colGrAmber : colPhosMaster, HorizontalAlignment.center);
  }

  private void drawBandsSpectrum(ref Canvas c, ImageRef!RGBA cropped, box2i dirty) {
    const float mx = MON_X + 6.0f;
    const float my = MON_Y + 18.0f;
    const float mw = MON_W - 12.0f;
    const float mh = MON_H - 26.0f;

    const float loHz = pReadFloat(_params[MaxParam.lowXoverHz]);
    const float hiHz = pReadFloat(_params[MaxParam.highXoverHz]);
    const float xLo = clampF(freqToMonX(loHz), mx + 20.0f, mx + mw - 60.0f);
    const float xHi = clampF(freqToMonX(hiHz), xLo + 30.0f, mx + mw - 20.0f);

    // Subtle 2000s band zone tinting
    ui.fillBox(c, mx,  my, xLo - mx,        mh, (_activeBand == BAND_LOW)  ? RGBA(42, 234, 182, 28) : RGBA(42, 234, 182, 9), _scale);
    ui.fillBox(c, xLo, my, xHi - xLo,       mh, (_activeBand == BAND_MID)  ? RGBA(86, 250, 112, 28) : RGBA(86, 250, 112, 9), _scale);
    ui.fillBox(c, xHi, my, (mx + mw) - xHi, mh, (_activeBand == BAND_HIGH) ? RGBA(182, 250, 72, 28) : RGBA(182, 250, 72, 9), _scale);

    // Horizontal dB grid + subtle vertical log-frequency grid
    foreach (i; 0 .. 5) {
      const float y = my + (cast(float) i / 4.0f) * mh;
      ui.drawHLine(c, mx, mx + mw, y, (i == 0 || i == 4) ? colCrtGridMajor : colCrtGrid, _scale);
    }
    static immutable float[5] gridFreqs = [100.0f, 300.0f, 1000.0f, 3000.0f, 10000.0f];
    foreach (gf; gridFreqs) {
      const float gx = freqToMonX(gf);
      ui.drawVLine(c, gx, my, my + mh, RGBA(22, 56, 34, 95), _scale);
    }

    // Per-band GR curtains dropping smoothly from top
    const float[3] bx0 = [mx, xLo, xHi];
    const float[3] bx1 = [xLo, xHi, mx + mw];
    static immutable string[3] bHud = ["LOW", "MID", "HIGH"];
    foreach (b; 0 .. 3) {
      const float drop = clampF(-_dispGr[b] / 24.0f, 0.0f, 1.0f) * (mh * 0.65f);
      if (drop > 1.0f) {
        ui.fillBox(c, bx0[b] + 1.0f, my, (bx1[b] - bx0[b]) - 2.0f, drop, RGBA(255, 186, 52, 54), _scale);
        drawThickLine(c, bx0[b] + 1.0f, my + drop, bx1[b] - 1.0f, my + drop, 2.0f, colGrAmber);
      }
      if ((bx1[b] - bx0[b]) > 42.0f) {
        ui.drawTxt(_font, cropped, dirty, _scale, bHud[b],
                   0.5f * (bx0[b] + bx1[b]), my + mh - 10.0f, 8.5f,
                   (_activeBand == b) ? bandAccent(b) : RGBA(104, 162, 122, 175), HorizontalAlignment.center);
      }
    }

    // Smooth 2000s Ozone-style 64-bin glowing phosphor FFT curve + translucent gradient fill
    if (_client !is null) {
      enum int BINS = MaximizerEngine.SPEC_BINS;
      const float bw = mw / cast(float)(BINS - 1);
      float prevX = mx, prevY = my + mh;
      foreach (i; 0 .. BINS) {
        const float db = atomicLoad(_client.engine.specBinsDb[i]);
        const float norm = clampF((db + 64.0f) / 64.0f, 0.0f, 1.0f);
        const float x = mx + cast(float) i * bw;
        const float y = my + (1.0f - norm) * mh;
        if (norm > 0.01f) {
          const float hBar = my + mh - y;
          const float topSlice = (hBar > 14.0f) ? 14.0f : hBar;
          c.fillStyle = RGBA(34, 152, 74, 74);
          c.fillRect(x, y + topSlice, bw + 0.7f, hBar - topSlice);
          c.fillStyle = RGBA(62, 236, 118, 118);
          c.fillRect(x, y, bw + 0.7f, topSlice + 0.5f);
        }
        if (i > 0) {
          drawThickLine(c, prevX, prevY, x, y, 4.0f, RGBA(60, 248, 116, 48));
          drawThickLine(c, prevX, prevY, x, y, 1.8f, colPhosMaster);
          drawThickLine(c, prevX, prevY, x, y, 0.8f, colPhosHot);
        }
        prevX = x;
        prevY = y;
      }
    }

    // Sleek 2000s glowing vertical crossover lines + 3D metallic orb drag handles
    void drawXoverHandle(float x, RGBA col, const(char)[] hzTxt) {
      drawThickLine(c, x, my, x, my + mh, 3.0f, RGBA(col.r, col.g, col.b, 55));
      ui.drawVLine(c, x, my, my + mh, colPhosHot, _scale);
      drawCgLedOrb(c, x, my + mh * 0.5f, 4.5f, col, true);
      ui.drawTxt(_font, cropped, dirty, _scale, hzTxt, x + 6.0f, my + 12.0f, 9.0f, col, HorizontalAlignment.left);
    }

    char[24] loBuf, hiBuf;
    drawXoverHandle(xLo, colPhosLow,  fmtHz(loHz, loBuf));
    drawXoverHandle(xHi, colPhosHigh, fmtHz(hiHz, hiBuf));

    ui.drawTxt(_font, cropped, dirty, _scale, "MULTIBAND SPECTRUM & CROSSOVER (DRAG HANDLES)",
               mx + 2.0f, MON_Y + 8.0f, 9.2f, colLcdText, HorizontalAlignment.left);
  }

  /// 3D Perspective Waterfall Spectrogram Terrain (frequency x time x amplitude).
  private void drawSpec3D(ref Canvas c, ImageRef!RGBA cropped, box2i dirty) {
    const float mx = MON_X + 6.0f;
    const float my = MON_Y + 18.0f;
    const float mw = MON_W - 12.0f;
    const float mh = MON_H - 26.0f;

    // Perspective projection helper: u in [0..1] (freq), z in [0..1] (0=oldest/back, 1=newest/front), h in [0..1]
    void proj3d(float u, float z, float h, out float sx, out float sy) {
      const float persp = 0.60f + 0.40f * z;
      const float cx = mx + mw * 0.50f;
      // Slight isometric tilt to the right as depth moves back
      const float xShift = (0.5f - z) * 34.0f;
      const float halfW = mw * 0.43f * persp;
      sx = cx + xShift + (u - 0.5f) * 2.0f * halfW;
      const float baseY = my + mh * (0.34f + 0.55f * z);
      const float ampH  = mh * (0.28f + 0.16f * z);
      sy = baseY - h * ampH;
    }

    // 1. Draw 3D perspective floor grid & back vertical axis wall
    foreach (i; 0 .. 5) {
      const float u = cast(float) i / 4.0f;
      float x0, y0, x1, y1;
      proj3d(u, 0.0f, 0.0f, x0, y0);
      proj3d(u, 1.0f, 0.0f, x1, y1);
      drawThickLine(c, x0, y0, x1, y1, 0.9f, RGBA(28, 76, 44, 150));
      // Back wall vertical tick
      float bx, by;
      proj3d(u, 0.0f, 1.0f, bx, by);
      drawThickLine(c, x0, y0, bx, by, 0.8f, RGBA(22, 60, 36, 120));
    }
    foreach (j; 0 .. 5) {
      const float z = cast(float) j / 4.0f;
      float x0, y0, x1, y1;
      proj3d(0.0f, z, 0.0f, x0, y0);
      proj3d(1.0f, z, 0.0f, x1, y1);
      drawThickLine(c, x0, y0, x1, y1, 0.9f, RGBA(28, 76, 44, 145));
    }

    // 2. Render 3D shaded terrain mesh back-to-front (painter's algorithm)
    if (_client !is null) {
      enum int T = MaximizerEngine.SPEC_3D_HIST;
      enum int B = MaximizerEngine.SPEC_3D_BINS;
      const int wIdx = atomicLoad(_client.engine.spec3dWriteIdx);

      // Compute normalized heights for all slices
      float[B][T] hGrid = 0.0f;
      foreach (t; 0 .. T) {
        const int sliceIdx = (wIdx + 1 + t) % T; // t=0 oldest (back), t=T-1 newest (front)
        foreach (b; 0 .. B) {
          const float db = _client.engine.spec3dHist[sliceIdx][b];
          hGrid[t][b] = clampF((db + 64.0f) / 64.0f, 0.0f, 1.0f);
        }
      }

      foreach (t; 0 .. T - 1) {
        const float z0 = cast(float) t / cast(float)(T - 1);
        const float z1 = cast(float)(t + 1) / cast(float)(T - 1);
        const float depthFade = 0.42f + 0.58f * z1;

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

          // Lambertian-style terrain slope + elevation shading (iconic green 3D spectrogram!)
          const float hAvg = 0.25f * (h00 + h10 + h11 + h01);
          const float slope = clampF(0.5f + ((h00 + h10) - (h01 + h11)) * 2.2f, 0.0f, 1.0f);
          const float lit = clampF((0.20f + hAvg * 0.72f + slope * 0.32f) * depthFade, 0.0f, 1.0f);

          RGBA qCol;
          if (hAvg > 0.72f) {
            qCol = lerpCol(RGBA(136, 232, 92, 245), RGBA(236, 255, 198, 255), (hAvg - 0.72f) / 0.28f);
          } else {
            qCol = lerpCol(RGBA(16, 48, 22, 238), RGBA(124, 224, 96, 245), lit);
          }

          c.beginPath();
          c.moveTo(x00, y00); c.lineTo(x10, y10);
          c.lineTo(x11, y11); c.lineTo(x01, y01);
          c.closePath();
          c.fillStyle = qCol;
          c.fill();

          // Subtle luminous wireframe ridge on front edge of quad
          if ((t & 1) == 0 || t == T - 2) {
            drawThickLine(c, x01, y01, x11, y11, (t == T - 2) ? 1.4f : 0.75f,
                          (t == T - 2) ? colPhosHot : RGBA(168, 255, 186, cast(ubyte)(48 + 75 * z1)));
          }
        }
      }

      // 3. Solid dark-emerald 3D front slab skirt under newest slice (gives chunky floating block feel!)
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
        c.fillStyle = RGBA(14, 46, 24, 235);
        c.fill();
      }
      // Front base rim
      float fx0, fy0, fx1, fy1;
      proj3d(0.0f, 1.0f, 0.0f, fx0, fy0);
      proj3d(1.0f, 1.0f, 0.0f, fx1, fy1);
      drawThickLine(c, fx0, fy0, fx1, fy1, 1.5f, colPhosMaster);
    }

    // Frequency axis labels along front edge
    static immutable string[4] fLbls = ["50Hz", "250Hz", "2kHz", "16kHz"];
    foreach (i; 0 .. 4) {
      float lx, ly;
      proj3d(cast(float) i / 3.0f, 1.0f, 0.0f, lx, ly);
      ui.drawTxt(_font, cropped, dirty, _scale, fLbls[i], lx, ly + 10.0f, 8.2f, colTextMuted, HorizontalAlignment.center);
    }

    // Tactical HUD Corner Brackets + Title
    drawHudBrackets(c, mx, my, mw, mh, RGBA(110, 255, 152, 210));
    ui.drawTxt(_font, cropped, dirty, _scale, "[ HUD // 3D SPECTROGRAM WATERFALL ]",
               mx + 2.0f, MON_Y + 8.0f, 9.2f, colLcdText, HorizontalAlignment.left);
    ui.drawTxt(_font, cropped, dirty, _scale, "FREQ x TIME x AMP",
               mx + mw - 56.0f, MON_Y + 8.0f, 8.2f, colTextMuted, HorizontalAlignment.center);
  }

  /// Retro Green Semicircular Sound Field / Polar Lissajous Vectorscope (`FIELD` view).
  private void drawSoundField(ref Canvas c, ImageRef!RGBA cropped, box2i dirty) {
    const float mx = MON_X + 6.0f;
    const float my = MON_Y + 18.0f;
    const float mw = MON_W - 12.0f;
    const float mh = MON_H - 26.0f;

    const float cx = mx + mw * 0.48f;
    const float cy = my + mh - 14.0f;
    const float rad = mh - 24.0f;

    // 1. Semicircular polar radar arcs (33%, 66%, 100%)
    foreach (k; 1 .. 4) {
      const float r = rad * (cast(float) k / 3.0f);
      drawArc(c, cx, cy, r, PI_F, 2.0f * PI_F, (k == 3) ? colCrtGridMajor : colCrtGrid, (k == 3) ? 1.4f : 1.0f);
    }

    // Base horizon & radial guides (-90, -45=L, 0=C, +45=R, +90)
    ui.drawHLine(c, cx - rad, cx + rad, cy, colCrtGridMajor, _scale);
    static immutable float[3] guideDeg = [-45.0f, 0.0f, 45.0f];
    foreach (deg; guideDeg) {
      const float ang = -0.5f * PI_F + deg * (PI_F / 180.0f);
      drawThickLine(c, cx, cy, cx + cos(ang) * rad, cy + sin(ang) * rad,
                    (deg == 0.0f) ? 1.2f : 0.9f, (deg == 0.0f) ? colCrtGridMajor : colCrtGrid);
    }

    ui.drawTxt(_font, cropped, dirty, _scale, "L", cx - rad * 0.74f, cy - rad * 0.74f, 9.0f, colPhosLow, HorizontalAlignment.center);
    ui.drawTxt(_font, cropped, dirty, _scale, "C", cx,               cy - rad - 7.0f,  9.0f, colLcdText, HorizontalAlignment.center);
    ui.drawTxt(_font, cropped, dirty, _scale, "R", cx + rad * 0.74f, cy - rad * 0.74f, 9.0f, colPhosHigh, HorizontalAlignment.center);
    ui.drawTxt(_font, cropped, dirty, _scale, "-S", cx - rad - 10.0f, cy - 2.0f, 8.0f, colTextDim, HorizontalAlignment.center);
    ui.drawTxt(_font, cropped, dirty, _scale, "+S", cx + rad + 10.0f, cy - 2.0f, 8.0f, colTextDim, HorizontalAlignment.center);

    // 2. Plot 256-sample phosphor green polar vector cloud (M/S rotated 45 deg into upper fan!)
    if (_client !is null) {
      enum int N = MaximizerEngine.FIELD_LEN;
      const int wIdx = atomicLoad(_client.engine.fieldWriteIdx);
      float prevX = cx, prevY = cy;
      foreach (i; 0 .. N) {
        const int idx = (wIdx + 1 + i) & (N - 1);
        const float l = _client.engine.fieldL[idx];
        const float r = _client.engine.fieldR[idx];
        // Mid = vertical axis, Side = horizontal axis; fold into upper semicircle (polar sample fan)
        const float mid  = (l + r) * 0.7071f;
        const float side = (r - l) * 0.7071f;
        const float px = cx + clampF(side, -1.0f, 1.0f) * rad * 0.95f;
        const float py = cy - clampF(fabs(mid), 0.0f, 1.0f) * rad * 0.95f;

        const float age = cast(float) i / cast(float)(N - 1);
        const ubyte alpha = cast(ubyte)(36 + age * 190);
        if (i > 0) {
          drawThickLine(c, prevX, prevY, px, py, 1.1f, RGBA(52, 238, 114, cast(ubyte)(alpha * 0.55f)));
        }
        ui.fillCircle(c, px, py, (age > 0.75f) ? 2.1f : 1.3f,
                      (age > 0.85f) ? RGBA(196, 255, 214, alpha) : RGBA(60, 248, 116, alpha), _scale);
        prevX = px;
        prevY = py;
      }
    }

    // 3. Right-side vertical phase correlation column (+1 top .. -1 bottom)
    const float corr = (_client !is null) ? atomicLoad(_client.engine.meterCorr) : 1.0f;
    const float cbx = mx + mw - 28.0f;
    const float cby = my + 10.0f;
    const float cbh = mh - 26.0f;
    drawBevelBox(c, cbx, cby, 14.0f, cbh, colLcdBg, 2.0f, true);
    const float midY = cby + cbh * 0.5f;
    const float fillH = fabs(corr) * (cbh * 0.5f - 2.0f);
    if (corr >= 0.0f) {
      ui.fillBox(c, cbx + 2.0f, midY - fillH, 10.0f, fillH, colPhosMaster, _scale);
    } else {
      ui.fillBox(c, cbx + 2.0f, midY, 10.0f, fillH, colClipRed, _scale);
    }
    ui.drawHLine(c, cbx, cbx + 14.0f, midY, colTextMuted, _scale);
    ui.drawTxt(_font, cropped, dirty, _scale, "+1", cbx + 7.0f, cby - 5.0f, 7.5f, colPhosMaster, HorizontalAlignment.center);
    ui.drawTxt(_font, cropped, dirty, _scale, "-1", cbx + 7.0f, cby + cbh + 7.0f, 7.5f, colClipRed, HorizontalAlignment.center);

    drawHudBrackets(c, mx, my, mw, mh, RGBA(110, 255, 152, 200));
    char[24] cBuf;
    const int cn = snprintf(cBuf.ptr, cBuf.length, "CORR %+.2f", cast(double) corr);
    ui.drawTxt(_font, cropped, dirty, _scale, "[ HUD // SOUND FIELD VECTORSCOPE ]",
               mx + 2.0f, MON_Y + 8.0f, 9.2f, colLcdText, HorizontalAlignment.left);
    ui.drawTxt(_font, cropped, dirty, _scale, (cn > 0) ? cBuf[0 .. cn] : "CORR +1.00",
               mx + mw - 52.0f, MON_Y + 8.0f, 8.5f, (corr < 0.0f) ? colClipRed : colPhosHot, HorizontalAlignment.center);
  }

  private void drawSegmentedBar(ref Canvas c, float x, float y, float w, float h,
                                float norm01, float hold01, bool topDown, bool isGr) {
    enum int SEGS = 28;
    const float segPitch = h / cast(float) SEGS;
    const float segH = (segPitch > 2.2f) ? (segPitch - 1.3f) : 1.0f;

    foreach (s; 0 .. SEGS) {
      const float frac = cast(float)(s + 1) / cast(float) SEGS;
      const float sy = topDown
        ? (y + cast(float) s * segPitch)
        : (y + h - cast(float)(s + 1) * segPitch);
      const bool lit = (frac <= norm01 + 0.01f);
      const bool isHold = (hold01 > 0.02f && fabs(frac - hold01) <= (1.0f / cast(float) SEGS));

      RGBA col;
      if (isGr) {
        col = (lit || isHold)
          ? ((frac > 0.65f) ? colClipRed : colGrAmber)
          : RGBA(34, 42, 24, 120);
      } else {
        if (lit || isHold) {
          if (frac > 0.92f)      col = colClipRed;
          else if (frac > 0.78f) col = colGrAmber;
          else                   col = colPhosMaster;
        } else {
          col = RGBA(16, 42, 24, 125);
        }
      }
      c.fillStyle = col;
      c.fillRect(x, sy, w, segH);
    }
  }

  private void drawMasteringMeters(ref Canvas c, ImageRef!RGBA cropped, box2i dirty) {
    const float bx = MTR_X + 8.0f;
    const float by = MTR_Y + 20.0f;
    const float bh = 136.0f;

    ui.drawTxt(_font, cropped, dirty, _scale, "IN",  bx + 15.0f,  MTR_Y + 8.0f, 9.0f, colTextMuted, HorizontalAlignment.center);
    ui.drawTxt(_font, cropped, dirty, _scale, "GR",  bx + 62.0f,  MTR_Y + 8.0f, 9.0f, colGrAmber,   HorizontalAlignment.center);
    ui.drawTxt(_font, cropped, dirty, _scale, "OUT", bx + 109.0f, MTR_Y + 8.0f, 9.0f, colLcdText,   HorizontalAlignment.center);

    const float inLN  = clampF((_dispInL[_activeBand]  + 48.0f) / 48.0f, 0.0f, 1.0f);
    const float inRN  = clampF((_dispInR[_activeBand]  + 48.0f) / 48.0f, 0.0f, 1.0f);
    const float grN   = clampF(-_dispGr[_activeBand]   / 24.0f, 0.0f, 1.0f);
    const float grHN  = clampF(-_holdGr[_activeBand]   / 24.0f, 0.0f, 1.0f);
    const float outLN = clampF((_dispOutL[_activeBand] + 48.0f) / 48.0f, 0.0f, 1.0f);
    const float outRN = clampF((_dispOutR[_activeBand] + 48.0f) / 48.0f, 0.0f, 1.0f);
    const float hOutL = clampF((_holdOutL[_activeBand] + 48.0f) / 48.0f, 0.0f, 1.0f);
    const float hOutR = clampF((_holdOutR[_activeBand] + 48.0f) / 48.0f, 0.0f, 1.0f);

    drawSegmentedBar(c, bx +  2.0f, by, 11.0f, bh, inLN,  0.0f,  false, false);
    drawSegmentedBar(c, bx + 16.0f, by, 11.0f, bh, inRN,  0.0f,  false, false);
    drawSegmentedBar(c, bx + 50.0f, by, 24.0f, bh, grN,   grHN,  true,  true);
    drawSegmentedBar(c, bx + 96.0f, by, 11.0f, bh, outLN, hOutL, false, false);
    drawSegmentedBar(c, bx + 110.0f,by, 11.0f, bh, outRN, hOutR, false, false);

    // Right dB scale ticks
    static immutable string[5] scaleLbls = ["0", "-12", "-24", "-36", "-48"];
    foreach (i; 0 .. 5) {
      const float ty = by + (cast(float) i / 4.0f) * bh;
      ui.drawTxt(_font, cropped, dirty, _scale, scaleLbls[i], bx + 132.0f, ty + 2.0f, 8.5f, colTextDim, HorizontalAlignment.left);
    }

    // Stereo Phase Correlation Bar (-1 .. 0 .. +1)
    const float corrY = by + bh + 4.0f;
    const float corrX = MTR_X + 20.0f;
    const float corrW = MTR_W - 40.0f;
    const float corrVal = (_client !is null) ? atomicLoad(_client.engine.meterCorr) : 1.0f;
    ui.drawTxt(_font, cropped, dirty, _scale, "-1", MTR_X + 12.0f, corrY + 4.5f, 7.2f, colClipRed, HorizontalAlignment.center);
    ui.drawTxt(_font, cropped, dirty, _scale, "+1", MTR_X + MTR_W - 12.0f, corrY + 4.5f, 7.2f, colPhosMaster, HorizontalAlignment.center);
    ui.fillBox(c, corrX, corrY + 1.0f, corrW, 7.0f, RGBA(10, 24, 15, 240), _scale);
    const float midCx = corrX + corrW * 0.5f;
    const float barSpan = fabs(corrVal) * (corrW * 0.5f);
    if (corrVal >= 0.0f) {
      ui.fillBox(c, midCx, corrY + 2.0f, barSpan, 5.0f, colPhosMaster, _scale);
    } else {
      ui.fillBox(c, midCx - barSpan, corrY + 2.0f, barSpan, 5.0f, colClipRed, _scale);
    }
    ui.drawVLine(c, midCx, corrY, corrY + 9.0f, colTextMuted, _scale);

    // Bottom green LCD numeric readouts (GR / OUT / LUFS)
    const float lcdY = corrY + 13.0f;
    drawBevelBox(c, MTR_X + 6.0f, lcdY, MTR_W - 12.0f, 34.0f, colLcdBg, 3.0f, true);

    char[24] bGr, bOut, bLufs;
    const float outPk = (_dispOutL[_activeBand] > _dispOutR[_activeBand]) ? _dispOutL[_activeBand] : _dispOutR[_activeBand];
    const float liveS = (_client !is null) ? atomicLoad(_client.engine.lufs.lufsS) : -70.0f;
    const int nGr   = snprintf(bGr.ptr,   bGr.length,   "%.1f", cast(double) _dispGr[_activeBand]);
    const int nOut  = snprintf(bOut.ptr,  bOut.length,  "%.1f", cast(double) clampF(outPk, -96.0f, 6.0f));
    const int nLufs = (liveS <= -69.5f)
      ? snprintf(bLufs.ptr, bLufs.length, "--.-")
      : snprintf(bLufs.ptr, bLufs.length, "%.1f", cast(double) liveS);

    ui.drawTxt(_font, cropped, dirty, _scale, "GR",   MTR_X + 36.0f,  lcdY + 10.0f, 8.0f, colTextDim, HorizontalAlignment.center);
    ui.drawTxt(_font, cropped, dirty, _scale, "OUT",  MTR_X + 98.0f,  lcdY + 10.0f, 8.0f, colTextDim, HorizontalAlignment.center);
    ui.drawTxt(_font, cropped, dirty, _scale, "LUFS", MTR_X + 160.0f, lcdY + 10.0f, 8.0f, colTextDim, HorizontalAlignment.center);

    ui.drawTxt(_font, cropped, dirty, _scale, (nGr   > 0) ? bGr[0 .. nGr]     : "0.0",  MTR_X + 36.0f,  lcdY + 25.0f, 10.5f, colGrAmber, HorizontalAlignment.center);
    ui.drawTxt(_font, cropped, dirty, _scale, (nOut  > 0) ? bOut[0 .. nOut]   : "-96",  MTR_X + 98.0f,  lcdY + 25.0f, 10.5f, colLcdText, HorizontalAlignment.center);
    ui.drawTxt(_font, cropped, dirty, _scale, (nLufs > 0) ? bLufs[0 .. nLufs] : "--.-", MTR_X + 160.0f, lcdY + 25.0f, 10.5f,
               (liveS > -9.0f) ? colClipRed : colLcdText, HorizontalAlignment.center);
  }

  private void drawBandStrip(ref Canvas c, ImageRef!RGBA cropped, box2i dirty) {
    drawBevelBox(c, STRIP_X, STRIP_Y, STRIP_W, STRIP_H, colChassisDeck, 5.0f, false);

    static immutable string[4] tabNames = ["LOW", "MID", "HIGH", "MASTER"];
    const int soloBand = pReadInt(_params[MaxParam.soloBand]);

    foreach (b; 0 .. 4) {
      const float tx = STRIP_X + 6.0f + ((b < 3) ? (cast(float) b * 116.0f) : 348.0f);
      const float ty = STRIP_Y + 4.0f;
      const float tw = (b < 3) ? 114.0f : 86.0f;
      const float th = 30.0f;
      const bool sel = (_activeBand == b);
      const RGBA acc = bandAccent(b);

      // Beast Wars 3D glossy sculpted band button!
      drawCgButton(c, tx, ty, tw, th, 6.0f,
                   sel ? RGBA(26, 98, 52, 255) : RGBA(50, 68, 56, 255), sel, acc);

      // Tiny glowing 3D LED jewel on left of active tab
      drawCgLedOrb(c, tx + 10.0f, ty + 13.0f, 2.8f, acc, sel);

      // Live mini horizontal GR bar along bottom of tab
      const float grFrac = clampF(-_dispGr[b] / 18.0f, 0.0f, 1.0f);
      ui.fillBox(c, tx + 6.0f, ty + th - 5.5f, tw - 12.0f, 2.5f, RGBA(6, 16, 10, 225), _scale);
      if (grFrac > 0.01f) {
        ui.fillBox(c, tx + 6.0f, ty + th - 5.5f, (tw - 12.0f) * grFrac, 2.5f, colGrAmber, _scale);
      }

      const float txtX = (b < 3) ? (tx + 19.0f) : (tx + tw * 0.5f + 5.0f);
      const float txtY = ty + 13.5f + (sel ? 0.6f : 0.0f);
      ui.drawTxt(_font, cropped, dirty, _scale, tabNames[b], txtX + 0.8f, txtY + 0.8f, 10.2f,
                 RGBA(4, 10, 6, 220), (b < 3) ? HorizontalAlignment.left : HorizontalAlignment.center);
      ui.drawTxt(_font, cropped, dirty, _scale, tabNames[b], txtX, txtY, 10.2f,
                 sel ? colPhosHot : colTextBright,
                 (b < 3) ? HorizontalAlignment.left : HorizontalAlignment.center);

      if (b < 3) {
        const BandMode mode = cast(BandMode) pReadInt(_params[bandParamBase(b) + 12]);
        const bool isSolo = (soloBand == b);

        // 3D CG Mode mini pill (C / O / M)
        const float mx = tx + tw - 41.0f;
        const RGBA mFill = (mode == BandMode.mute) ? RGBA(126, 36, 34, 255)
                         : ((mode == BandMode.off) ? RGBA(64, 72, 62, 255) : RGBA(24, 92, 48, 255));
        const RGBA mTxt  = (mode == BandMode.mute) ? RGBA(255, 198, 194, 255)
                         : ((mode == BandMode.off) ? colTextMuted : colPhosHot);
        const string mLbl = (mode == BandMode.mute) ? "M" : ((mode == BandMode.off) ? "O" : "C");
        drawCgButton(c, mx, ty + 4.5f, 18.0f, 17.5f, 4.0f, mFill, mode == BandMode.mute,
                     (mode == BandMode.mute) ? colClipRed : acc);
        ui.drawTxt(_font, cropped, dirty, _scale, mLbl, mx + 9.0f, ty + 13.5f, 8.8f, mTxt, HorizontalAlignment.center);

        // 3D CG Solo mini pill (S)
        const float sx = tx + tw - 21.0f;
        drawCgButton(c, sx, ty + 4.5f, 18.0f, 17.5f, 4.0f,
                     isSolo ? RGBA(136, 108, 24, 255) : RGBA(44, 58, 49, 255), isSolo, colGrAmber);
        ui.drawTxt(_font, cropped, dirty, _scale, "S", sx + 9.0f, ty + 13.5f, 8.8f,
                   isSolo ? RGBA(255, 244, 188, 255) : colTextMuted, HorizontalAlignment.center);
      }
    }

    // Phase 3 Engine Mode Buttons: Exciter (TAPE/TUBE/WARM/RETRO), M/S, Linear-Phase
    const int exM = clampI(pReadInt(_params[MaxParam.exciterMode]), 0, 3);
    const bool msOn = pReadBool(_params[MaxParam.msMode]);
    const bool linOn = pReadBool(_params[MaxParam.linearPhase]);
    static immutable string[4] exShort = ["TAPE", "TUBE", "WARM", "RETR"];

    drawCgButton(c, 458.0f, STRIP_Y + 5.0f, 42.0f, 28.0f, 5.0f,
                 (exM > 0) ? RGBA(116, 72, 22, 255) : RGBA(44, 62, 50, 255), exM > 0, colGrAmber);
    ui.drawTxt(_font, cropped, dirty, _scale, exShort[exM], 479.0f, STRIP_Y + 19.5f, 8.0f,
               (exM > 0) ? RGBA(255, 236, 172, 255) : colLcdText, HorizontalAlignment.center);

    drawCgButton(c, 502.0f, STRIP_Y + 5.0f, 33.0f, 28.0f, 5.0f,
                 msOn ? RGBA(26, 98, 52, 255) : RGBA(44, 58, 49, 255), msOn, colPhosLow);
    ui.drawTxt(_font, cropped, dirty, _scale, msOn ? "M/S" : "L/R", 518.5f, STRIP_Y + 19.5f, 8.0f,
               msOn ? colPhosHot : colTextMuted, HorizontalAlignment.center);

    drawCgButton(c, 537.0f, STRIP_Y + 5.0f, 34.0f, 28.0f, 5.0f,
                 linOn ? RGBA(26, 98, 52, 255) : RGBA(44, 58, 49, 255), linOn, colPhosHigh);
    ui.drawTxt(_font, cropped, dirty, _scale, linOn ? "LIN" : "MIN", 554.0f, STRIP_Y + 19.5f, 8.0f,
               linOn ? colPhosHot : colTextMuted, HorizontalAlignment.center);

    // LO / HI Crossover LCD drag pills
    char[24] loBuf, hiBuf;
    drawBevelBox(c, 574.0f, STRIP_Y + 5.0f, 82.0f, 28.0f, colLcdBg, 3.0f, true);
    ui.drawTxt(_font, cropped, dirty, _scale, "LO", 580.0f, STRIP_Y + 19.0f, 8.0f, colPhosLow, HorizontalAlignment.left);
    ui.drawTxt(_font, cropped, dirty, _scale, fmtHz(pReadFloat(_params[MaxParam.lowXoverHz]), loBuf),
               626.0f, STRIP_Y + 19.0f, 9.5f, colLcdText, HorizontalAlignment.center);

    drawBevelBox(c, 660.0f, STRIP_Y + 5.0f, 82.0f, 28.0f, colLcdBg, 3.0f, true);
    ui.drawTxt(_font, cropped, dirty, _scale, "HI", 666.0f, STRIP_Y + 19.0f, 8.0f, colPhosHigh, HorizontalAlignment.left);
    ui.drawTxt(_font, cropped, dirty, _scale, fmtHz(pReadFloat(_params[MaxParam.highXoverHz]), hiBuf),
               712.0f, STRIP_Y + 19.0f, 9.5f, colLcdText, HorizontalAlignment.center);

    // 4-mode HUD View Selector (MON / 3D / BAND / FIELD) — LUFS always visible below-right!
    static immutable string[4] viewLbls = ["MON", "3D", "BAND", "FIELD"];
    foreach (vm; 0 .. 4) {
      const float vx = 748.0f + cast(float) vm * 48.0f;
      const bool on = (cast(int) _viewMode == vm);
      drawCgButton(c, vx, STRIP_Y + 5.0f, 46.0f, 28.0f, 5.0f,
                   on ? RGBA(26, 98, 52, 255) : RGBA(48, 64, 54, 255), on, colPhosMaster);
      ui.drawTxt(_font, cropped, dirty, _scale, viewLbls[vm],
                 vx + 23.0f, STRIP_Y + 19.5f + (on ? 0.6f : 0.0f), 8.5f,
                 on ? colPhosHot : colTextBright, HorizontalAlignment.center);
    }
  }

  private void drawControlDeck(ref Canvas c, ImageRef!RGBA cropped, box2i dirty) {
    // Sculpted 3D metallic control deck
    drawBevelBox(c, DECK_X, DECK_Y, DECK_W, DECK_H, colChassisDeck, 7.0f, false);

    // Etched industrial groove between Row 1 and Row 2
    ui.drawHLine(c, DECK_X + 16.0f, DECK_X + DECK_W - 16.0f, DECK_Y + DECK_H * 0.5f, colBevelDark, _scale);
    ui.drawHLine(c, DECK_X + 16.0f, DECK_X + DECK_W - 16.0f, DECK_Y + DECK_H * 0.5f + 1.5f, RGBA(122, 158, 132, 110), _scale);

    const RGBA accent = bandAccent(_activeBand);

    foreach (row; 0 .. 2) {
      foreach (col; 0 .. 6) {
        KnobSlot s;
        getKnobSlot(_activeBand, row, col, s);
        float cx, cy;
        knobCenter(row, col, cx, cy);

        if (s.paramIdx >= 0) {
          const float val = pReadFloat(_params[s.paramIdx]);
          const double norm = ui.readNormParam(_params, s.paramIdx);
          char[24] vBuf;
          const(char)[] vTxt;
          if (s.isDb) {
            vTxt = fmtDb1(val, vBuf);
          } else if (s.isMs) {
            const int n = (val < 10.0f)
              ? snprintf(vBuf.ptr, vBuf.length, "%.2fms", cast(double) val)
              : snprintf(vBuf.ptr, vBuf.length, "%.0fms", cast(double) val);
            vTxt = (n > 0) ? vBuf[0 .. n] : "0ms";
          } else if (s.isPct) {
            vTxt = fmtPct(val, vBuf);
          } else if (s.isRatio) {
            if (val >= 19.5f) {
              vTxt = "INF:1";
            } else {
              const int n = snprintf(vBuf.ptr, vBuf.length, "%.1f:1", cast(double) val);
              vTxt = (n > 0) ? vBuf[0 .. n] : "1:1";
            }
          } else {
            vTxt = fmtPct(val, vBuf);
          }

          drawCgKnob(c, cropped, dirty, cx, cy, KNOB_R, norm, s.bipolar, accent, s.label, vTxt);
        } else if (_activeBand == BAND_MASTER && row == 1 && col == 5) {
          // Compact 3D glossy CG Character Mode button in slot (1, 5)
          const int ch = pReadInt(_params[MaxParam.masterChar]);
          drawCgButton(c, cx - 42.0f, cy - 20.0f, 84.0f, 40.0f, 7.0f,
                       RGBA(32, 92, 54, 255), false, colPhosMaster);
          ui.drawTxt(_font, cropped, dirty, _scale, "CHAR", cx, cy - 9.0f, 8.0f, colTextBright, HorizontalAlignment.center);
          ui.drawTxt(_font, cropped, dirty, _scale, limiterCharNames[clampI(ch, 0, 2)],
                     cx + 0.8f, cy + 7.8f, 11.5f, RGBA(4, 10, 6, 220), HorizontalAlignment.center);
          ui.drawTxt(_font, cropped, dirty, _scale, limiterCharNames[clampI(ch, 0, 2)],
                     cx, cy + 7.0f, 11.5f, colPhosHot, HorizontalAlignment.center);
        }
      }
    }

    // Right: Always-visible dedicated ITU-R BS.1770 LUFS Loudness Monitor!
    drawAlwaysLufsPanel(c, cropped, dirty);
  }

  /// Dedicated always-visible bottom-right LUFS Loudness Monitor (Integrated / S / M / LRA / TP / History).
  private void drawAlwaysLufsPanel(ref Canvas c, ImageRef!RGBA cropped, box2i dirty) {
    // Chunky 3D molded metallic CRT housing matching upper stage
    drawBevelBox(c, LUFS_X, LUFS_Y, LUFS_W, LUFS_H, colCrtBg, 6.0f, true);

    // Subtle CRT scanlines
    for (float y = LUFS_Y + 3.0f; y < LUFS_Y + LUFS_H - 3.0f; y += 3.0f) {
      ui.drawHLine(c, LUFS_X + 3.0f, LUFS_X + LUFS_W - 3.0f, y, RGBA(22, 68, 36, 28), _scale);
    }

    float lufsI = -70.0f, lufsS = -70.0f, lufsM = -70.0f, lufsMax = -70.0f, lra = 0.0f, tpDb = -96.0f;
    if (_client !is null) {
      lufsI   = atomicLoad(_client.engine.lufs.lufsI);
      lufsS   = atomicLoad(_client.engine.lufs.lufsS);
      lufsM   = atomicLoad(_client.engine.lufs.lufsM);
      lufsMax = atomicLoad(_client.engine.lufs.lufsMax);
      lra     = atomicLoad(_client.engine.lufs.lraLu);
      tpDb    = atomicLoad(_client.engine.lufs.truePeakDb);
    }

    // ---- Top-Left: Giant Integrated LUFS + S / M / TP / LRA / MAX M ----
    const float lx = LUFS_X + 8.0f;
    const float ly = LUFS_Y + 8.0f;
    const float leftW = 192.0f;
    const float topH  = 114.0f;
    drawBevelBox(c, lx, ly, leftW, topH, RGBA(7, 18, 11, 245), 4.0f, true);

    ui.drawTxt(_font, cropped, dirty, _scale, "INTEGRATED LUFS", lx + 8.0f, ly + 12.0f, 8.2f, colTextMuted, HorizontalAlignment.left);

    // 3D CG RESET button
    drawCgButton(c, LUFS_X + 150.0f, LUFS_Y + 12.0f, 44.0f, 18.0f, 4.0f, RGBA(48, 66, 54, 255), false, colPhosMaster);
    ui.drawTxt(_font, cropped, dirty, _scale, "RST", LUFS_X + 172.0f, LUFS_Y + 21.5f, 8.2f, colPhosHot, HorizontalAlignment.center);

    char[24] bI, bS, bM, bMax, bLra, bTp;
    const int nI = (lufsI <= -69.5f) ? snprintf(bI.ptr, bI.length, "--.-")
                                     : snprintf(bI.ptr, bI.length, "%.1f", cast(double) lufsI);
    const RGBA iCol = (lufsI > -9.0f) ? colClipRed
                    : ((lufsI > -14.0f) ? colGrAmber : colPhosHot);
    ui.drawTxt(_font, cropped, dirty, _scale, (nI > 0) ? bI[0 .. nI] : "--.-",
               lx + 10.0f, ly + 42.0f, 25.0f, iCol, HorizontalAlignment.left);
    ui.drawTxt(_font, cropped, dirty, _scale, "LUFS", lx + 96.0f, ly + 47.0f, 9.2f, colTextMuted, HorizontalAlignment.left);

    ui.drawHLine(c, lx + 6.0f, lx + leftW - 6.0f, ly + 62.0f, colCrtGridMajor, _scale);

    const int nS   = (lufsS   <= -69.5f) ? snprintf(bS.ptr,   bS.length,   "--.-") : snprintf(bS.ptr,   bS.length,   "%.1f", cast(double) lufsS);
    const int nM   = (lufsM   <= -69.5f) ? snprintf(bM.ptr,   bM.length,   "--.-") : snprintf(bM.ptr,   bM.length,   "%.1f", cast(double) lufsM);
    const int nTp  = (tpDb    <= -90.0f) ? snprintf(bTp.ptr,  bTp.length,  "--.-") : snprintf(bTp.ptr,  bTp.length,  "%.1f", cast(double) tpDb);
    const int nLra = snprintf(bLra.ptr, bLra.length, "%.1f LU", cast(double) lra);
    const int nMax = (lufsMax <= -69.5f) ? snprintf(bMax.ptr, bMax.length, "--.-") : snprintf(bMax.ptr, bMax.length, "%.1f", cast(double) lufsMax);

    ui.drawTxt(_font, cropped, dirty, _scale, "SHORT", lx + 8.0f,   ly + 73.0f, 7.5f, colTextDim, HorizontalAlignment.left);
    ui.drawTxt(_font, cropped, dirty, _scale, (nS > 0) ? bS[0 .. nS] : "--.-", lx + 8.0f, ly + 85.0f, 10.5f, colLcdText, HorizontalAlignment.left);

    ui.drawTxt(_font, cropped, dirty, _scale, "MOM",   lx + 68.0f,  ly + 73.0f, 7.5f, colTextDim, HorizontalAlignment.left);
    ui.drawTxt(_font, cropped, dirty, _scale, (nM > 0) ? bM[0 .. nM] : "--.-", lx + 68.0f, ly + 85.0f, 10.5f, colPhosHigh, HorizontalAlignment.left);

    ui.drawTxt(_font, cropped, dirty, _scale, "TP dB", lx + 128.0f, ly + 73.0f, 7.5f, colTextDim, HorizontalAlignment.left);
    ui.drawTxt(_font, cropped, dirty, _scale, (nTp > 0) ? bTp[0 .. nTp] : "--.-", lx + 128.0f, ly + 85.0f, 10.5f,
               (tpDb > -0.3f) ? colClipRed : colLcdText, HorizontalAlignment.left);

    ui.drawTxt(_font, cropped, dirty, _scale, "LRA:", lx + 8.0f, ly + 104.0f, 8.0f, colTextDim, HorizontalAlignment.left);
    ui.drawTxt(_font, cropped, dirty, _scale, (nLra > 0) ? bLra[0 .. nLra] : "0.0 LU", lx + 34.0f, ly + 104.0f, 8.8f, colGrAmber, HorizontalAlignment.left);

    ui.drawTxt(_font, cropped, dirty, _scale, "MAX:", lx + 102.0f, ly + 104.0f, 8.0f, colTextDim, HorizontalAlignment.left);
    ui.drawTxt(_font, cropped, dirty, _scale, (nMax > 0) ? bMax[0 .. nMax] : "--.-", lx + 132.0f, ly + 104.0f, 8.8f, colLcdText, HorizontalAlignment.left);

    // ---- Top-Right: 3 Segmented LED Bars (I / S / M) ----
    const float rx = lx + leftW + 8.0f;
    const float rw = LUFS_W - leftW - 24.0f;
    drawBevelBox(c, rx, ly, rw, topH, RGBA(7, 18, 11, 245), 4.0f, true);

    const float bTop = ly + 10.0f;
    const float bH   = topH - 24.0f;
    const float normI = clampF((lufsI + 48.0f) / 48.0f, 0.0f, 1.0f);
    const float normS = clampF((lufsS + 48.0f) / 48.0f, 0.0f, 1.0f);
    const float normM = clampF((lufsM + 48.0f) / 48.0f, 0.0f, 1.0f);

    drawSegmentedBar(c, rx + 10.0f, bTop, 20.0f, bH, normI, 0.0f, false, false);
    drawSegmentedBar(c, rx + 36.0f, bTop, 20.0f, bH, normS, 0.0f, false, false);
    drawSegmentedBar(c, rx + 62.0f, bTop, 20.0f, bH, normM, 0.0f, false, false);

    // -14 LUFS target marker
    const float yTarget = bTop + (1.0f - ((-14.0f + 48.0f) / 48.0f)) * bH;
    ui.drawHLine(c, rx + 6.0f, rx + 86.0f, yTarget, RGBA(255, 202, 62, 195), _scale);

    ui.drawTxt(_font, cropped, dirty, _scale, "I", rx + 20.0f, bTop + bH + 7.5f, 8.5f, iCol, HorizontalAlignment.center);
    ui.drawTxt(_font, cropped, dirty, _scale, "S", rx + 46.0f, bTop + bH + 7.5f, 8.5f, colLcdText, HorizontalAlignment.center);
    ui.drawTxt(_font, cropped, dirty, _scale, "M", rx + 72.0f, bTop + bH + 7.5f, 8.5f, colPhosHigh, HorizontalAlignment.center);

    static immutable string[4] lScale = ["0", "-14", "-28", "-48"];
    foreach (i; 0 .. 4) {
      const float sy = bTop + (cast(float) i / 3.0f) * bH;
      ui.drawTxt(_font, cropped, dirty, _scale, lScale[i], rx + 90.0f, sy + 2.0f, 7.8f,
                 (i == 1) ? colGrAmber : colTextDim, HorizontalAlignment.left);
    }

    // ---- Bottom Full-Width Strip: Scrolling Loudness History Graph ----
    const float hx = lx;
    const float hy = ly + topH + 6.0f;
    const float hw = LUFS_W - 16.0f;
    const float hh = LUFS_H - topH - 22.0f;
    drawBevelBox(c, hx, hy, hw, hh, RGBA(5, 14, 9, 255), 3.0f, true);

    const float y14 = hy + (1.0f - ((-14.0f + 48.0f) / 48.0f)) * hh;
    ui.fillBox(c, hx + 1.0f, hy + 1.0f, hw - 2.0f, y14 - hy, RGBA(180, 26, 24, 72), _scale);
    ui.drawHLine(c, hx + 1.0f, hx + hw - 1.0f, y14, RGBA(255, 86, 72, 185), _scale);
    ui.drawHLine(c, hx + 1.0f, hx + hw - 1.0f, hy + hh * 0.5f, colCrtGrid, _scale);

    if (_client !is null) {
      enum int H = MaximizerEngine.lufs.HIST_SLOTS;
      const int hwIdx = atomicLoad(_client.engine.lufs.histWriteIdx);
      const float dx = (hw - 4.0f) / cast(float)(H - 1);
      float prevMx = hx + 2.0f, prevMy = hy + hh;
      float prevSx = hx + 2.0f, prevSy = hy + hh;
      foreach (i; 0 .. H) {
        const int idx = (hwIdx + 1 + i) & (H - 1);
        const float mV = clampF((_client.engine.lufs.histM[idx] + 48.0f) / 48.0f, 0.0f, 1.0f);
        const float sV = clampF((_client.engine.lufs.histS[idx] + 48.0f) / 48.0f, 0.0f, 1.0f);
        const float x  = hx + 2.0f + cast(float) i * dx;
        const float ym = hy + (1.0f - mV) * hh;
        const float ys = hy + (1.0f - sV) * hh;
        if (i > 0) {
          drawThickLine(c, prevMx, prevMy, x, ym, 1.2f, RGBA(140, 255, 168, 175));
          drawThickLine(c, prevSx, prevSy, x, ys, 1.9f, colGrAmber);
        }
        prevMx = x; prevMy = ym;
        prevSx = x; prevSy = ys;
      }
    }

    ui.drawTxt(_font, cropped, dirty, _scale, "LOUDNESS HISTORY (-14 LUFS)",
               hx + 6.0f, hy + hh - 7.5f, 7.5f, colTextMuted, HorizontalAlignment.left);
  }

  // ===========================================================================
  // Offscreen Unit-Test Helpers (same pattern as kdr-fet1176)
  // ===========================================================================
  version (unittest) {
    void testResize(int w, int h) { _windowListener.onResized(w, h); }
    void testDraw(WindowPixelFormat pf = WindowPixelFormat.RGBA8) {
      setDirtyWhole();
      if (_overlay !is null) _overlay.setDirtyWhole();
      _windowListener.recomputeDirtyAreas();
      _windowListener.onDraw(pf);
    }
    void testAnimate(double dt, double time) { _windowListener.onAnimate(dt, time); }
    bool testClick(int x, int y, bool dbl = false) {
      MouseState ms;
      return _windowListener.onMouseClick(x, y, MouseButton.left, dbl, ms);
    }
    void testMove(int x, int y, int dx, int dy) {
      MouseState ms;
      ms.leftButtonDown = true;
      _windowListener.onMouseMove(x, y, dx, dy, ms);
    }
    void testRelease(int x, int y) {
      MouseState ms;
      _windowListener.onMouseRelease(x, y, MouseButton.left, ms);
    }
    double getNormParam(int idx) {
      return ui.readNormParam(_params, idx);
    }
    ImageRef!RGBA testFramebuffer() {
      return _renderedBuffer.toRef();
    }
  }

private:
  MaximizerClient _client;
  Parameter[] _params;
  Font _font;
  MaximizerCanvasOverlay _overlay;
  UIWindowResizer _resizer;

  float _scale = 1.0f;
  float _hoverX = -1000.0f;
  float _hoverY = -1000.0f;

  int _activeBand = BAND_MASTER;
  MaxViewMode _viewMode = MaxViewMode.monitor;
  ui.ParamDragState _drag;
  int _dragXover = -1; // 0 = lowXover, 1 = highXover
  int _dragCurveMode = 0; // 0=none, 1=thresh, 2=ceil, 3=both

  // Smoothed meter ballistics
  float[NUM_BANDS] _dispInL  = -96.0f;
  float[NUM_BANDS] _dispInR  = -96.0f;
  float[NUM_BANDS] _dispOutL = -96.0f;
  float[NUM_BANDS] _dispOutR = -96.0f;
  float[NUM_BANDS] _dispGr   = 0.0f;
  float[NUM_BANDS] _holdOutL = -96.0f;
  float[NUM_BANDS] _holdOutR = -96.0f;
  float[NUM_BANDS] _holdGr   = 0.0f;
  float _dispRms = -96.0f;
}

// =============================================================================
// GUI Offscreen Render & Full Dplug Mouse Drag Unit Test
// =============================================================================

unittest {
  import core.stdc.stdlib : getenv;
  import core.stdc.stdio : fopen, fwrite, fclose, fprintf;
  import dplug.client.client : TimeInfo;

  auto client = mallocNew!MaximizerClient();
  scope(exit) destroyFree(client);
  client.reset(48000.0, 256, 2, 2);
  client.applyFactoryPreset(1); // "Loud & Punchy"

  auto gui = mallocNew!MaximizerGUI(client, client.params());
  scope(exit) destroyFree(gui);

  float[256] inL, inR, outL, outR;
  const(float)*[2] inPtrs = [inL.ptr, inR.ptr];
  float*[2] outPtrs = [outL.ptr, outR.ptr];
  TimeInfo ti; ti.tempo = 128.0;

  void pumpAudio(int blocks, double t0) {
    foreach (blk; 0 .. blocks) {
      const float beat = cast(float)(blk % 20) / 20.0f;
      const float env = 0.08f + 0.85f * exp(-beat * 5.2f);
      foreach (i; 0 .. 256) {
        const float t = cast(float)(blk * 256 + i) / 48000.0f;
        const float s = env * (0.50f * sin(2.0f * PI_F * 85.0f * t)
                             + 0.34f * sin(2.0f * PI_F * 820.0f * t)
                             + 0.22f * sin(2.0f * PI_F * 5400.0f * t));
        inL[i] = s;
        inR[i] = s * 0.92f;
      }
      client.processAudio(inPtrs[], outPtrs[], 256, ti);
      gui.testAnimate(0.016, t0 + cast(double) blk * 0.016);
    }
  }

  gui.testResize(DEFAULT_WIDTH, DEFAULT_HEIGHT);
  pumpAudio(160, 0.0);
  gui.testDraw();
  assert(gui.testFramebuffer().w == DEFAULT_WIDTH && gui.testFramebuffer().h == DEFAULT_HEIGHT);

  if (auto dumpDir = getenv("KDR_MAX_DUMP_PREVIEW")) {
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

    // 1. Master Monitor view (with always-visible LUFS panel on bottom-right!)
    dumpPpm("max_master_monitor.ppm");

    // 2. Switch to 3D Waterfall Spectrogram Terrain view
    const float sc0 = gui.currentScale();
    gui.testClick(cast(int)(819.0f * sc0), cast(int)((STRIP_Y + 19.0f) * sc0)); // 3D
    pumpAudio(80, 3.0);
    gui.testDraw();
    dumpPpm("max_spec3d.ppm");

    // 3. Switch to BANDS spectrum view + LOW band selected
    gui.testClick(cast(int)(867.0f * sc0), cast(int)((STRIP_Y + 19.0f) * sc0)); // BAND
    gui.testClick(cast(int)(50.0f * sc0),  cast(int)((STRIP_Y + 19.0f) * sc0)); // LOW
    pumpAudio(80, 5.0);
    gui.testDraw();
    dumpPpm("max_low_bands.ppm");

    // 4. Switch to FIELD Sound Field vectorscope view + MASTER selected
    gui.testClick(cast(int)(915.0f * sc0), cast(int)((STRIP_Y + 19.0f) * sc0)); // FIELD
    gui.testClick(cast(int)((STRIP_X + 6.0f + 348.0f + 40.0f) * sc0), cast(int)((STRIP_Y + 19.0f) * sc0)); // MASTER
    pumpAudio(60, 7.0);
    gui.testDraw();
    dumpPpm("max_field.ppm");
  }

  // Verify full Dplug _windowListener knob drag on Master Drive (row 0, col 0)
  const float sc = gui.currentScale();
  gui.testClick(cast(int)((STRIP_X + 6.0f + 348.0f + 40.0f) * sc), cast(int)((STRIP_Y + 19.0f) * sc)); // MASTER
  float kx, ky;
  gui.knobCenter(0, 0, kx, ky);
  const int px = cast(int)(kx * sc + 0.5f);
  const int py = cast(int)(ky * sc + 0.5f);
  const double beforeDrive = gui.getNormParam(MaxParam.masterPreGain);
  assert(gui.testClick(px, py));
  gui.testMove(px, py - 32, 0, -32);
  gui.testRelease(px, py - 32);
  assert(gui.getNormParam(MaxParam.masterPreGain) > beforeDrive + 0.05,
    "Full Dplug _windowListener knob drag must move Master Drive");

  // Verify direct curve Threshold drag
  const double beforeTh = gui.getNormParam(MaxParam.masterThresh);
  const int cx0 = cast(int)((CURVE_X + 120.0f) * sc);
  const int cy0 = cast(int)((CURVE_Y + 110.0f) * sc);
  assert(gui.testClick(cx0, cy0));
  gui.testMove(cx0 - 40, cy0, -40, 0);
  gui.testRelease(cx0 - 40, cy0);
  assert(gui.getNormParam(MaxParam.masterThresh) < beforeTh - 0.05,
    "Direct curve drag must adjust Master Threshold");
}
