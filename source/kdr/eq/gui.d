/**
 * Reactive FabFilter Pro-Q 4 inspired Vector GUI for kdr-eq (`1080 x 620`, HiDPI scalable).
 *
 * Features:
 * - Full-width interactive EQ display (20 Hz..20 kHz, selectable ±3/6/12/30 dB scale)
 * - Real-time Pre/Post FFT spectrum analyzer with peak hold, tilt, and freeze
 * - Combined static EQ curve + live animated Dynamic EQ curve + Pro-Q 4 Spectral Dynamics heatmap
 * - Separate Stereo / Mid / Side / Left / Right color-coded curves and nodes
 * - Double-click to create band (smart edge shapes), drag Freq/Gain, scroll/Alt-drag Q
 * - Pro-Q 4 EQ Sketch freehand curve drawing mode (auto-fits multiple EQ bands on release)
 * - Interactive logarithmic Piano Roll with pitch highlight & click-to-snap frequency
 * - Docked Pro-Q 4 Band Control Strip: 9 graphical filter shapes, 8 slopes, Stereo placement,
 *   precision rotary dials (Freq, Gain with outer Dynamic arc, Q), Dynamic EQ (Range, Threshold,
 *   Auto-Thresh, Attack, Release), and Spectral Dynamics (Spectral toggle, Density, Tilt)
 * - Top bar (Presets, Undo/Redo, A/B, EQ Sketch, Character modes, Range, Bypass)
 * - Bottom status bar (Analyzer, Process mode, Piano, Auto-Gain, Gain Scale, Phase, Output)
 * - Live dual vertical Stereo Peak Output Meter
 *
 * Copyright: kdr 2026.
 * License: Boost License 1.0.
 */
module kdr.eq.gui;

import core.stdc.stdio : snprintf;
import core.math : cos, sin, fabs, sqrt;
import std.math : PI, log, exp, log2, log10, pow, round, isNaN, isFinite;

import dplug.core : mallocNew, destroyFree, Vec, makeVec;
import dplug.client : Client, Parameter, IParameterListener, BoolParameter,
  IntegerParameter, FloatParameter, EnumParameter;
import dplug.math : vec2f, box2i, rectangle;
import dplug.gui : GUIGraphics, UIElement, UIContext, Click, MouseButton,
  MouseState, WindowPixelFormat, flagPBR, flagRaw, flagAnimated;
import dplug.graphics : RGBA, L16, Font, ImageRef, cropImageRef, fillAll, toRef,
  fillText, HorizontalAlignment, VerticalAlignment;
import dplug.canvas : Canvas;
import dplug.flatwidgets : UIWindowResizer, makeSizeConstraintsDiscrete;

import kdr.eq.params;
import kdr.eq.dsp : EqBandConfig, EqGlobalConfig, SketchPoint;
import kdr.eq.fft : SPECTRUM_POINTS;
import kdr.eq.presets : NUM_EQ_PRESETS, eqPresetNames;
import kdr.eq.client : EqClient;

private static string fontRaw = import("Inter-Medium.ttf");
private static string logoFontRaw = import("FORCED SQUARE.ttf");

// =============================================================================
// Layout Constants & Pro-Q 4 Dark Palette
// =============================================================================

enum int BASE_WIDTH  = 1080;
enum int BASE_HEIGHT = 620;

// Regions (100% Full-Bleed Automotive Cockpit Glass Canvas: Graph fills 0..1080 x 0..620!)
enum int TOP_BAR_H       = 72;
enum int GRAPH_X         = 0;
enum int GRAPH_Y         = 0;
enum int GRAPH_W         = BASE_WIDTH;
enum int GRAPH_H         = BASE_HEIGHT;
enum int GRAPH_PAD_TOP   = 84;
enum int GRAPH_PAD_BOT   = 44;
enum int PIANO_Y         = 584;
enum int PIANO_H         = 36;
enum int METER_X         = 1048;
enum int METER_Y         = 76;
enum int METER_W         = 26;
enum int METER_H         = 502;
enum int HUD_COMPACT_W   = 560;
enum int HUD_EXPANDED_W  = 880;
enum int HUD_H           = 92;
enum int STRIP_Y         = 480;

enum float PI_F = 3.14159265f;

// Unified Seamless Obsidian Canvas Palette (Borderless Modern Pro-Q 4 Style)
enum RGBA colBgRoot      = RGBA(14, 17, 24, 255);    // #0E1118 Unified Seamless Canvas
enum RGBA colBgGraph     = RGBA(14, 17, 24, 255);    // Same as Root (Zero Seam!)
enum RGBA colBgBar       = RGBA(14, 17, 24, 255);    // Same as Root (Zero Seam!)
enum RGBA colBgPanel     = RGBA(22, 27, 38, 255);    // #161B26 Subtle Surface
enum RGBA colBgButton    = RGBA(26, 32, 46, 165);    // Ghost-glass pill (blends seamlessly)
enum RGBA colBgBtnHover  = RGBA(42, 50, 70, 220);    // Hover lift
enum RGBA colBgTrough    = RGBA(10, 12, 18, 180);    // Subtle recessed trough
enum RGBA colBorderDim   = RGBA(110, 128, 168, 48);  // Ultra-subtle hairline
enum RGBA colBorderHi    = RGBA(130, 150, 194, 96);  // Subtle highlight rim
enum RGBA colGridLine    = RGBA(32, 38, 54, 255);    // #202636 Clean Grid
enum RGBA colGridZero    = RGBA(78, 92, 124, 255);   // #4E5C7C 0 dB Reference

enum RGBA colTextBright  = RGBA(248, 250, 255, 255);
enum RGBA colTextMuted   = RGBA(194, 206, 230, 255);
enum RGBA colTextDim     = RGBA(142, 156, 184, 255);

// Signature Pro-Q Curve & Placement Colors
enum RGBA colGold        = RGBA(255, 208, 64, 255);  // #FFD040 Stereo Primary Curve
enum RGBA colGoldSoft    = RGBA(255, 208, 64, 42);
enum RGBA colCyan        = RGBA(56, 216, 255, 255);  // #38D8FF Spectral / Sketch / Mid
enum RGBA colMint        = RGBA(64, 224, 176, 255);  // #40E0B0 Left / Mid Accent
enum RGBA colMagenta     = RGBA(255, 92, 152, 255);  // #FF5C98 Side / Right Accent
enum RGBA colOrange      = RGBA(255, 148, 56, 255);  // #FF9438 Warm / Solo Accent
enum RGBA colViolet      = RGBA(148, 120, 255, 255); // #9478FF Spatial Depth Accent
enum RGBA colRedAlert    = RGBA(255, 74, 94, 255);   // #FF4A5E Clip / Bypass / Delete

/// 12-color vivid jewel-tone palette cycled across all 24 bands so every band is
/// instantly distinguishable on the graph, nodes, tooltip, and control strip.
static immutable RGBA[12] BAND_PALETTE = [
  RGBA(255, 208,  64, 255), // B1 / B13: Luminous Gold
  RGBA( 56, 216, 255, 255), // B2 / B14: Electric Cyan
  RGBA(255, 108, 128, 255), // B3 / B15: Coral Rose
  RGBA( 72, 232, 168, 255), // B4 / B16: Mint Emerald
  RGBA(172, 128, 255, 255), // B5 / B17: Vivid Violet
  RGBA(255, 152,  58, 255), // B6 / B18: Warm Tangerine
  RGBA(104, 180, 255, 255), // B7 / B19: Sky Azure
  RGBA(255,  96, 204, 255), // B8 / B20: Neon Magenta
  RGBA(168, 236,  72, 255), // B9 / B21: Lime Volt
  RGBA(255, 186, 120, 255), // B10 / B22: Peach Amber
  RGBA( 72, 224, 216, 255), // B11 / B23: Aqua Teal
  RGBA(218, 148, 255, 255), // B12 / B24: Orchid Lilac
];

/// Distinct per-band color (index 0..23).
@nogc nothrow pure @safe
RGBA bandColorByIndex(int bandIdx, ubyte alpha = 255) {
  int idx = bandIdx % 12;
  if (idx < 0) idx += 12;
  const RGBA c = BAND_PALETTE[idx];
  return RGBA(c.r, c.g, c.b, alpha);
}

/// Color for stereo placement badges.
@nogc nothrow pure @safe
RGBA bandColor(StereoPlacement stereo, bool spectral, ubyte alpha = 255) {
  if (spectral) return RGBA(56, 216, 255, alpha);
  final switch (stereo) {
    case StereoPlacement.stereo: return RGBA(255, 208, 64, alpha);
    case StereoPlacement.left:   return RGBA(82, 226, 142, alpha);
    case StereoPlacement.right:  return RGBA(255, 96, 118, alpha);
    case StereoPlacement.mid:    return RGBA(64, 224, 196, alpha);
    case StereoPlacement.side:   return RGBA(255, 92, 168, alpha);
  }
}

// =============================================================================
// Interactive Raw Canvas Overlay
// =============================================================================

class EqCanvasOverlay : UIElement {
public:
  @nogc nothrow:

  this(UIContext context, EqGUI host) {
    super(context, flagRaw | flagAnimated);
    _host = host;
  }

  override Click onMouseClick(int x, int y, int button, bool isDoubleClick, MouseState mstate) {
    const float sx = _host.toLogicalX(x);
    const float sy = _host.toLogicalY(y);
    Click res = _host.handleMouseClick(sx, sy, button, isDoubleClick, mstate);
    _pendingStartDrag = (res == Click.startDrag);
    return res;
  }

  override void onBeginDrag() {
    _pendingStartDrag = false;
  }

  override void onStopDrag() {
    if (!_pendingStartDrag) {
      _host.handleStopDrag();
    }
  }

  override void onMouseExit() {
    _host.handleMouseExit();
  }

  override void onMouseMove(int x, int y, int dx, int dy, MouseState mstate) {
    const float sx = _host.toLogicalX(x);
    const float sy = _host.toLogicalY(y);
    const float sdx = _host.toLogicalDelta(dx);
    const float sdy = _host.toLogicalDelta(dy);
    _host.handleMouseMove(sx, sy, sdx, sdy, mstate);
  }

  override void onMouseDrag(int x, int y, int dx, int dy, MouseState mstate) {
    const float sx = _host.toLogicalX(x);
    const float sy = _host.toLogicalY(y);
    const float sdx = _host.toLogicalDelta(dx);
    const float sdy = _host.toLogicalDelta(dy);
    _host.handleMouseDrag(sx, sy, sdx, sdy, mstate);
  }

  override bool onMouseWheel(int x, int y, int wheelDeltaX, int wheelDeltaY, MouseState mstate) {
    const float sx = _host.toLogicalX(x);
    const float sy = _host.toLogicalY(y);
    return _host.handleMouseWheel(sx, sy, wheelDeltaY, mstate);
  }

  override void onAnimate(double dt, double time) {
    _host.handleAnimate(dt, time);
    setDirtyWhole();
  }

  override void onDrawRaw(ImageRef!RGBA rawMap, box2i[] dirtyRects) {
    _host.drawRawOverlay(rawMap, dirtyRects, _canvas);
  }

private:
  EqGUI _host;
  Canvas _canvas;
  bool _pendingStartDrag = false;
}

// =============================================================================
// Main EqGUI Class
// =============================================================================

class EqGUI : GUIGraphics, IParameterListener {
public:
  @nogc nothrow:

  this(EqClient client, Parameter[] params) {
    static immutable float[6] ratios = [0.75f, 1.0f, 1.25f, 1.5f, 1.75f, 2.0f];
    super(makeSizeConstraintsDiscrete(BASE_WIDTH, BASE_HEIGHT, ratios),
          flagPBR | flagAnimated);
    setUpdateMargin(0);

    _client = client;
    _params = params;
    _hasClient = (client !is null) && (client.hostCommand() !is null);
    _font = mallocNew!Font(cast(ubyte[]) fontRaw);
    _logoFont = mallocNew!Font(cast(ubyte[]) logoFontRaw);

    foreach (p; _params) {
      if (p !is null) p.addListener(this);
    }

    _overlay = mallocNew!EqCanvasOverlay(context, this);
    _overlay.position = rectangle(0, 0, BASE_WIDTH, BASE_HEIGHT);
    addChild(_overlay);

    _resizer = mallocNew!UIWindowResizer(context);
    _resizer.position = rectangle(BASE_WIDTH - 16, BASE_HEIGHT - 16, 16, 16);
    addChild(_resizer);

    // Select first used band if any
    if (_client !is null) {
      _client.syncConfigsFromParams();
      foreach (b; 0 .. MAX_BANDS) {
        if (_client.cachedBands[b].used) {
          _selectedBand = b;
          break;
        }
      }
    }
  }

  ~this() {
    foreach (p; _params) {
      if (p !is null) p.removeListener(this);
    }
    if (_font !is null) {
      _font.destroyFree();
      _font = null;
    }
    if (_logoFont !is null) {
      _logoFont.destroyFree();
      _logoFont = null;
    }
  }

  override void reflow() {
    const int w = position.width;
    const int h = position.height;
    if (_overlay !is null) {
      _overlay.position = rectangle(0, 0, w, h);
    }
    if (_resizer !is null) {
      const float s = (w > 0) ? (cast(float) w / cast(float) BASE_WIDTH) : 1.0f;
      const int rw = cast(int)(16.0f * s + 0.5f);
      _resizer.position = rectangle(w - rw, h - rw, rw, rw);
    }
  }

  // IParameterListener
  override void onParameterChanged(Parameter sender) {
    if (_overlay !is null) _overlay.setDirtyWhole();
  }
  override void onBeginParameterEdit(Parameter sender) {}
  override void onEndParameterEdit(Parameter sender) {}
  override void onBeginParameterHover(Parameter sender) {}
  override void onEndParameterHover(Parameter sender) {}

  // Public inspection for tests
  int selectedBand() const pure { return _selectedBand; }
  bool isSketchMode() const pure { return _sketchMode; }
  bool is3DView() const pure { return _view3D; }

  // ===========================================================================
  // Coordinate Conversions
  // ===========================================================================

  float uiScale() {
    return (position.width > 0) ? (cast(float) position.width / cast(float) BASE_WIDTH) : 1.0f;
  }

  float toLogicalX(int px) { return cast(float) px / uiScale(); }
  float toLogicalY(int py) { return cast(float) py / uiScale(); }
  float toLogicalDelta(int d) { return cast(float) d / uiScale(); }

  float freqToGraphX(float freqHz) const pure {
    float f = freqHz;
    if (f < GRAPH_MIN_FREQ) f = GRAPH_MIN_FREQ;
    if (f > GRAPH_MAX_FREQ) f = GRAPH_MAX_FREQ;
    const float t = (log(f) - log(GRAPH_MIN_FREQ)) / (log(GRAPH_MAX_FREQ) - log(GRAPH_MIN_FREQ));
    return cast(float) GRAPH_X + t * cast(float) GRAPH_W;
  }

  float graphXToFreq(float gx) const pure {
    float t = (gx - cast(float) GRAPH_X) / cast(float) GRAPH_W;
    if (t < 0.0f) t = 0.0f;
    if (t > 1.0f) t = 1.0f;
    return exp(log(GRAPH_MIN_FREQ) + t * (log(GRAPH_MAX_FREQ) - log(GRAPH_MIN_FREQ)));
  }

  float currentMaxDb() const {
    const int idx = getIntParam(GlobalParam.displayRange, DisplayRange.r12);
    return displayRangeMaxDb[(idx >= 0 && idx < 4) ? idx : 2];
  }

  float gainToGraphY(float gainDb) const {
    const float maxDb = currentMaxDb();
    const float norm = gainDb / maxDb; // +1 at top, -1 at bottom
    const float usableTop = cast(float)(GRAPH_Y + GRAPH_PAD_TOP);
    const float usableBot = cast(float)(GRAPH_Y + GRAPH_H - GRAPH_PAD_BOT);
    const float cy = 0.5f * (usableTop + usableBot);
    const float halfH = 0.46f * (usableBot - usableTop);
    float y = cy - norm * halfH;
    if (y < cast(float) GRAPH_Y + 4.0f) y = cast(float) GRAPH_Y + 4.0f;
    if (y > cast(float)(GRAPH_Y + GRAPH_H) - 4.0f) y = cast(float)(GRAPH_Y + GRAPH_H) - 4.0f;
    return y;
  }

  float graphYToGain(float gy) const {
    const float maxDb = currentMaxDb();
    const float usableTop = cast(float)(GRAPH_Y + GRAPH_PAD_TOP);
    const float usableBot = cast(float)(GRAPH_Y + GRAPH_H - GRAPH_PAD_BOT);
    const float cy = 0.5f * (usableTop + usableBot);
    const float halfH = 0.46f * (usableBot - usableTop);
    float db = ((cy - gy) / halfH) * maxDb;
    if (db < MIN_GAIN_DB) db = MIN_GAIN_DB;
    if (db > MAX_GAIN_DB) db = MAX_GAIN_DB;
    return db;
  }

  float specDbToGraphY(float db) const pure {
    // Map -90 dB (bottom of full-bleed canvas) .. +6 dB (top of full-bleed canvas)
    float t = (db + 90.0f) / 96.0f;
    if (t < 0.0f) t = 0.0f;
    if (t > 1.0f) t = 1.0f;
    return cast(float)(GRAPH_Y + GRAPH_H) - t * cast(float) GRAPH_H;
  }

  // ===========================================================================
  // Animation
  // ===========================================================================

  void handleAnimate(double dt, double time) {
    _animTime = time;
    if (_client !is null) {
      const float pL = _client.engine.meterPeakL;
      const float pR = _client.engine.meterPeakR;
      _meterDispL = (pL > _meterDispL) ? pL : (_meterDispL * 0.86f + pL * 0.14f);
      _meterDispR = (pR > _meterDispR) ? pR : (_meterDispR * 0.86f + pR * 0.14f);
      if (pL > _meterHoldL) _meterHoldL = pL; else _meterHoldL *= 0.985f;
      if (pR > _meterHoldR) _meterHoldR = pR; else _meterHoldR *= 0.985f;
    }
  }

  // ===========================================================================
  // PBR Base Fill
  // ===========================================================================

  override void onDrawPBR(
      ImageRef!RGBA diffuseMap, ImageRef!L16 depthMap,
      ImageRef!RGBA materialMap, box2i[] dirtyRects) nothrow @nogc {
    foreach (dirty; dirtyRects) {
      if (dirty.empty || dirty.min.x < 0 || dirty.min.y < 0 ||
          dirty.max.x > diffuseMap.w || dirty.max.y > diffuseMap.h) {
        continue;
      }
      diffuseMap.cropImageRef(dirty).fillAll(colBgRoot);
      depthMap.cropImageRef(dirty).fillAll(L16(16000));
      materialMap.cropImageRef(dirty).fillAll(RGBA(180, 20, 40, 0));
    }
  }

  // ===========================================================================
  // Main Vector Rendering Entry
  // ===========================================================================

  void drawRawOverlay(ImageRef!RGBA rawMap, box2i[] dirtyRects, ref Canvas canvas) {
    const float scale = uiScale();
    _renderScale = scale;
    scope(exit) _renderScale = 1.0f;

    if (_client !is null) {
      _client.syncConfigsFromParams();
    }

    foreach (ref rect; dirtyRects) {
      if (rect.empty || rect.min.x < 0 || rect.min.y < 0 ||
          rect.max.x > rawMap.w || rect.max.y > rawMap.h) {
        continue;
      }
      ImageRef!RGBA cropped = rawMap.cropImageRef(rect);
      canvas.initialize(cropped);
      canvas.translate(-rect.min.x, -rect.min.y);
      canvas.scale(scale, scale);

      // Draw Full-Bleed EQ Graph / 3D Stage FIRST, then float Frosted Glass Top/HUD/Bottom bars OVER it!
      drawEqGraph(canvas, cropped, rect, scale);
      drawPianoRoll(canvas, cropped, rect, scale);
      drawOutputMeter(canvas, cropped, rect, scale);
      drawTopBar(canvas, cropped, rect, scale);
      drawBandControlStrip(canvas, cropped, rect, scale);
      drawPopupMenu(canvas, cropped, rect, scale);
    }
  }

  // ===========================================================================
  // Section 1: Top Utility Bar (Rounded Pills + Vector Icons + Round-Robin)
  // ===========================================================================

  /// Shared automotive-cockpit frosted glass surface used identically by both the
  /// Top Dock and the Floating Band HUD for 100% unified visual materiality.
  private void drawCockpitGlassSurface(
      ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale,
      float x, float y, float w, float h, float rad = 14.0f) {
    applyFrostedGlassBlur(cropped, dirty, scale, x, y, w, h);
    drawGlassPanel(c, x, y, w, h, RGBA(20, 26, 42, 92), RGBA(210, 228, 255, 68), rad);
    // Subtle curved-glass upper specular sheen
    pathRoundedRect(c, x + 2.0f, y + 2.0f, w - 4.0f, h * 0.44f, rad - 2.0f);
    c.fillStyle = RGBA(220, 236, 255, 13);
    c.fill();
    // Crisp top specular highlight hairline
    fillBox(c, x + rad, y + 1.0f, w - rad * 2.0f, 1.0f, RGBA(255, 255, 255, 92));
  }

  /// Borderless hover-lift glass button: completely seamless at rest, lifts smoothly on hover!
  private void drawHoverBtn(ref Canvas c, float x, float y, float w, float h, float rad = 10.0f) {
    if (inRect(_hoverX, _hoverY, x, y, w, h)) {
      drawGlassPanel(c, x, y, w, h, RGBA(255, 255, 255, 26), RGBA(220, 236, 255, 64), rad);
      fillBox(c, x + rad * 0.7f, y + 1.0f, w - rad * 1.4f, 1.0f, RGBA(255, 255, 255, 70));
    }
  }

  /// Subtle recessed borderless well for readout/value fields (no hard border lines).
  private void drawSoftWell(ref Canvas c, float x, float y, float w, float h, float rad = 10.0f) {
    const bool hov = inRect(_hoverX, _hoverY, x, y, w, h);
    pathRoundedRect(c, x, y, w, h, rad);
    c.fillStyle = hov ? RGBA(255, 255, 255, 22) : RGBA(8, 12, 22, 54);
    c.fill();
    if (hov) {
      drawGlassPanel(c, x, y, w, h, RGBA(255, 255, 255, 12), RGBA(220, 236, 255, 58), rad);
    }
  }

  private void drawTopBar(ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale) {
    // Unified 2-row Automotive-Cockpit Frosted Glass Top Dock (symmetric 8px margins edge-to-edge!)
    const float barX = 8.0f;
    const float barY = 6.0f;
    const float barW = 1064.0f;
    const float barH = 62.0f;

    drawCockpitGlassSurface(c, cropped, dirty, scale, barX, barY, barW, barH, 16.0f);

    const RGBA ledOff = RGBA(130, 145, 175, 78);
    const RGBA sepCol = RGBA(200, 220, 255, 22);

    // === ROW 1 (y=10..34, cy=22): Branding, Presets, Undo/Redo, A/B, Sketch, 3D, Character, Range, Power ===
    // Branding (x=22..106) using signature FORCED SQUARE display logo font
    if (_logoFont !is null) {
      const float lPx = snapF(17.5f * scale);
      const float lx = snapF(22.0f * scale - cast(float) dirty.min.x);
      const float ly = snapF(22.0f * scale - cast(float) dirty.min.y);
      cropped.fillText(_logoFont, "KDR/EQ", lPx, 0.5f * scale, colTextBright,
                       lx, ly, HorizontalAlignment.left, VerticalAlignment.center);
    }

    // Preset Selector (x=114..382, borderless hover-lift arrows + soft recessed preset title)
    drawHoverBtn(c, 114, 10, 24, 24, 10.0f);
    drawTxtFit(cropped, dirty, scale, "<", 126, 22, 16, 12.0f, colTextMuted, HorizontalAlignment.center);

    drawSoftWell(c, 140, 10, 212, 24, 10.0f);
    const int pIdx = (_client !is null) ? _client.currentPresetIdx : 0;
    const string pName = (pIdx >= 0 && pIdx < NUM_EQ_PRESETS) ? eqPresetNames[pIdx] : "Init Flat";
    drawTxtFit(cropped, dirty, scale, pName, 246, 22, 194, 12.0f, colTextBright, HorizontalAlignment.center);

    drawHoverBtn(c, 354, 10, 24, 24, 10.0f);
    drawTxtFit(cropped, dirty, scale, ">", 366, 22, 16, 12.0f, colTextMuted, HorizontalAlignment.center);

    drawVLine(c, 383, 15, 29, sepCol);

    // Undo / Redo Vector Icon Buttons (x=388..448)
    const bool canU = (_client !is null) && _client.canUndo();
    const bool canR = (_client !is null) && _client.canRedo();
    drawHoverBtn(c, 388, 10, 28, 24, 10.0f);
    drawUndoRedoIcon(c, 402, 22, false, canU ? colTextBright : colTextDim);

    drawHoverBtn(c, 420, 10, 28, 24, 10.0f);
    drawUndoRedoIcon(c, 434, 22, true, canR ? colTextBright : colTextDim);

    drawVLine(c, 452, 15, 29, sepCol);

    // A/B & Copy Vector Icon (x=456..522)
    const bool isB = (_client !is null) && _client.isSlotB;
    drawHoverBtn(c, 456, 10, 32, 24, 10.0f);
    drawTxtFit(cropped, dirty, scale, isB ? "B" : "A", 472, 22, 20, 11.5f, colTextBright, HorizontalAlignment.center);

    drawHoverBtn(c, 492, 10, 28, 24, 10.0f);
    drawCopyIcon(c, 506, 22, colTextMuted);

    drawVLine(c, 525, 15, 29, sepCol);

    // EQ Sketch & 3D Depth Stage (x=530..714) — completely borderless at rest, lifts on hover!
    drawHoverBtn(c, 530, 10, 92, 24, 10.0f);
    drawSketchIcon(c, 548, 22, _sketchMode ? colCyan : colTextMuted);
    drawTxtFit(cropped, dirty, scale, "SKETCH", 589, 22, 54, 10.5f, _sketchMode ? colTextBright : colTextMuted, HorizontalAlignment.center);

    drawHoverBtn(c, 628, 10, 82, 24, 10.0f);
    drawCube3DIcon(c, 646, 22, _view3D ? colViolet : colTextMuted);
    drawTxtFit(cropped, dirty, scale, "3D", 680, 22, 44, 10.5f, _view3D ? colTextBright : colTextMuted, HorizontalAlignment.center);
    if (_view3D) fillCircle(c, 699, 22, 2.5f, colViolet);

    drawVLine(c, 714, 15, 29, sepCol);

    // Character Mode Round-Robin (x=718..830) — borderless + tiny LED dot
    const int charMode = getIntParam(GlobalParam.characterMode, 0);
    static immutable string[3] charLabels = ["CLEAN", "SUBTLE", "WARM"];
    const RGBA charLed = (charMode == 2) ? colOrange : ((charMode == 1) ? colGold : ledOff);
    drawHoverBtn(c, 718, 10, 112, 24, 10.0f);
    fillCircle(c, 734, 22, 2.6f, charLed);
    drawTxtFit(cropped, dirty, scale, charLabels[(charMode >= 0 && charMode < 3) ? charMode : 0],
               782, 22, 68, 10.5f, (charMode > 0) ? colTextBright : colTextMuted, HorizontalAlignment.center);

    drawVLine(c, 834, 15, 29, sepCol);

    // Display Range Round-Robin (x=838..944) — borderless
    const int rngIdx = getIntParam(GlobalParam.displayRange, DisplayRange.r12);
    static immutable string[4] rngLabels = ["3 dB", "6 dB", "12 dB", "30 dB"];
    drawHoverBtn(c, 838, 10, 106, 24, 10.0f);
    drawMagnifierIcon(c, 858, 22, colTextMuted);
    drawTxtFit(cropped, dirty, scale, rngLabels[(rngIdx >= 0 && rngIdx < 4) ? rngIdx : 2],
               902, 22, 62, 10.5f, colTextBright, HorizontalAlignment.center);

    drawVLine(c, 948, 15, 29, sepCol);

    // Power / Bypass (x=952..1064) — borderless + subtle power icon tint
    const bool byp = getBoolParam(GlobalParam.bypass, false);
    drawHoverBtn(c, 952, 10, 110, 24, 10.0f);
    drawPowerIcon(c, 986, 22, byp ? colRedAlert : colMint, 0.88f);
    drawTxtFit(cropped, dirty, scale, byp ? "OFF" : "ON", 1020, 22, 40, 10.5f,
               byp ? colTextDim : colTextBright, HorizontalAlignment.center);

    // === ROW 2 (y=40..64, cy=52): Analyzer, Freeze, Tilt, Process Mode, Piano, Auto-Gain, Scale, Phase, Output, Bands ===
    const float py2 = 40.0f;
    const float ph2 = 24.0f;
    const float cy2 = 52.0f;

    // Analyzer Mode (x=16..122) — borderless + tiny LED dot
    const int anaIdx = getIntParam(GlobalParam.analyzerMode, AnalyzerMode.prePost);
    const string anaStr = (anaIdx >= 0 && anaIdx < 4) ? analyzerModeNames[anaIdx] : "Pre+Post";
    drawHoverBtn(c, 16, py2, 106, ph2, 10.0f);
    fillCircle(c, 30, cy2, 2.6f, (anaIdx != 0) ? colCyan : ledOff);
    drawTxtFit(cropped, dirty, scale, anaStr, 74, cy2, 76, 10.5f, (anaIdx != 0) ? colTextBright : colTextMuted, HorizontalAlignment.center);

    // Freeze Snowflake Icon (x=128..158)
    const bool frz = getBoolParam(GlobalParam.analyzerFreeze, false);
    drawHoverBtn(c, 128, py2, 30, ph2, 10.0f);
    drawSnowflakeIcon(c, 143, cy2, frz ? colCyan : colTextMuted);

    // Analyzer Tilt (x=164..266)
    const int tiltIdx = getIntParam(GlobalParam.analyzerTilt, AnalyzerTilt.t45);
    const string tiltStr = (tiltIdx >= 0 && tiltIdx < 4) ? analyzerTiltNames[tiltIdx] : "4.5 dB/oct";
    drawHoverBtn(c, 164, py2, 102, ph2, 10.0f);
    drawTxtFit(cropped, dirty, scale, tiltStr, 215, cy2, 80, 10.5f, colTextMuted, HorizontalAlignment.center);

    drawVLine(c, 269, 45, 59, sepCol);

    // Process Mode (x=272..412): FAST / ANALOG / LINEAR — borderless + tiny LED dot
    const int procIdx = getIntParam(GlobalParam.processMode, 0);
    const string procStr = (procIdx == 2) ? "LINEAR" : ((procIdx == 1) ? "ANALOG" : "FAST");
    const RGBA procLed = (procIdx == 2) ? colCyan : ((procIdx == 1) ? colGold : ledOff);
    drawHoverBtn(c, 272, py2, 140, ph2, 10.0f);
    fillCircle(c, 294, cy2, 2.6f, procLed);
    drawTxtFit(cropped, dirty, scale, procStr, 348, cy2, 100, 10.5f, colTextBright, HorizontalAlignment.center);

    drawVLine(c, 415, 45, 59, sepCol);

    // Piano Keyboard Icon (x=418..454)
    const bool showP = getBoolParam(GlobalParam.showPiano, true);
    drawHoverBtn(c, 418, py2, 36, ph2, 10.0f);
    drawPianoIcon(c, 436, cy2, showP ? colTextBright : colTextDim);

    // Auto Gain (x=460..556) — borderless + tiny LED dot
    const bool autoG = getBoolParam(GlobalParam.autoGain, false);
    drawHoverBtn(c, 460, py2, 96, ph2, 10.0f);
    fillCircle(c, 474, cy2, 2.6f, autoG ? colMint : ledOff);
    drawTxtFit(cropped, dirty, scale, "AUTO GAIN", 514, cy2, 68, 10.5f, autoG ? colTextBright : colTextMuted, HorizontalAlignment.center);

    drawVLine(c, 559, 45, 59, sepCol);

    // Gain Scale with Magnifier Icon (x=562..660) — soft recessed value readout
    const float gScale = getFloatParam(GlobalParam.gainScale, 100.0f);
    char[24] scBuf;
    const int sn = snprintf(scBuf.ptr, scBuf.length, "%.0f%%", cast(double) gScale);
    drawSoftWell(c, 562, py2, 98, ph2, 10.0f);
    drawMagnifierIcon(c, 582, cy2, fabs(gScale - 100.0f) > 1.0f ? colGold : colTextMuted);
    if (sn > 0) drawTxtFit(cropped, dirty, scale, scBuf[0 .. sn], 624, cy2, 52, 10.5f, colTextBright, HorizontalAlignment.center);

    // Phase Invert (Ø) Icon (x=666..696)
    const bool phInv = getBoolParam(GlobalParam.phaseInvert, false);
    drawHoverBtn(c, 666, py2, 30, ph2, 10.0f);
    drawPhaseIcon(c, 681, cy2, phInv ? colOrange : colTextMuted);

    // Output Gain with Speaker Icon (x=702..832) — soft recessed value readout
    const float outDb = getFloatParam(GlobalParam.outputGain, 0.0f);
    char[24] oBuf;
    const auto oStr = formatDb(outDb, oBuf);
    drawSoftWell(c, 702, py2, 130, ph2, 10.0f);
    drawSpeakerIcon(c, 724, cy2, fabs(outDb) > 0.1f ? colGold : colTextMuted);
    drawTxtFit(cropped, dirty, scale, oStr, 782, cy2, 80, 10.5f, colTextBright, HorizontalAlignment.center);

    drawVLine(c, 835, 45, 59, sepCol);

    // Frequency-Phase Viewer Overlay Toggle (x=838..914) — borderless + tiny LED dot
    drawHoverBtn(c, 838, py2, 76, ph2, 10.0f);
    fillCircle(c, 852, cy2, 2.6f, _showPhase ? colViolet : ledOff);
    drawTxtFit(cropped, dirty, scale, "PHASE", 882, cy2, 52, 10.5f,
               _showPhase ? colTextBright : colTextMuted, HorizontalAlignment.center);

    // Active Band Counter Badge (x=920..1064) — quiet borderless telemetry
    int usedCnt = 0;
    if (_client !is null) {
      foreach (b; 0 .. MAX_BANDS) if (_client.cachedBands[b].used) usedCnt++;
    }
    char[24] cntBuf;
    const int cn = snprintf(cntBuf.ptr, cntBuf.length, "BANDS %d/%d", usedCnt, MAX_BANDS);
    if (cn > 0) drawTxtFit(cropped, dirty, scale, cntBuf[0 .. cn], 992, cy2, 120, 10.5f, colTextDim, HorizontalAlignment.center);
  }

  // ===========================================================================
  // Section 2: Main Interactive EQ Display
  // ===========================================================================

  private void drawEqGraph(ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale) {
    if (_view3D) {
      drawEqGraph3D(c, cropped, dirty, scale);
      return;
    }
    // 1. Seamless borderless analyzer backdrop (unified with top & bottom bars)
    fillBox(c, GRAPH_X, GRAPH_Y, GRAPH_W, GRAPH_H, colBgRoot);

    // 2. Frequency vertical grid lines
    static immutable float[11] gridFreqs = [
      20.0f, 30.0f, 50.0f, 100.0f, 200.0f, 500.0f, 1000.0f, 2000.0f, 5000.0f, 10000.0f, 20000.0f
    ];
    static immutable string[11] gridLabels = [
      "20", "30", "50", "100", "200", "500", "1k", "2k", "5k", "10k", "20k"
    ];
    foreach (i, f; gridFreqs) {
      const float gx = freqToGraphX(f);
      if (gx > GRAPH_X + 2 && gx < GRAPH_X + GRAPH_W - 2) {
        drawVLine(c, gx, GRAPH_Y + 1, GRAPH_Y + GRAPH_H - 1, colGridLine);
        drawTxt(cropped, dirty, scale, gridLabels[i], gx, GRAPH_Y + GRAPH_PAD_TOP - 8, 8.8f, colTextDim, HorizontalAlignment.center);
      }
    }

    // 3. Horizontal dB grid lines
    const float maxDb = currentMaxDb();
    const float stepDb = (maxDb <= 3.0f) ? 1.0f : ((maxDb <= 6.0f) ? 2.0f : ((maxDb <= 12.0f) ? 3.0f : 6.0f));
    for (float db = -maxDb; db <= maxDb + 0.01f; db += stepDb) {
      const float gy = gainToGraphY(db);
      const bool isZero = fabs(db) < 0.01f;
      drawHLine(c, GRAPH_X + 1, GRAPH_X + GRAPH_W - 1, gy, isZero ? colGridZero : colGridLine);
      if (!isZero && gy > GRAPH_Y + 14 && gy < GRAPH_Y + GRAPH_H - 10) {
        char[12] dBuf;
        const int n = snprintf(dBuf.ptr, dBuf.length, "%+.0f", cast(double) db);
        if (n > 0) {
          drawTxt(cropped, dirty, scale, dBuf[0 .. n], METER_X - 18, gy, 8.5f, colTextDim, HorizontalAlignment.center);
        }
      }
    }

    // 3b. FL-EQ2-style Phase Color Gradient Backdrop (behind spectrum & EQ curves!)
    if (_showPhase && _client !is null) {
      drawPhaseBackdrop(c, cropped, dirty, scale);
    }

    // 4. Real-Time Pre/Post FFT Spectrum Analyzer
    const int anaMode = getIntParam(GlobalParam.analyzerMode, AnalyzerMode.prePost);
    if (_client !is null && anaMode != AnalyzerMode.off) {
      if (anaMode == AnalyzerMode.pre || anaMode == AnalyzerMode.prePost) {
        drawSpectrumCurve(c, _client.engine.analyzer.preDb,
          RGBA(84, 130, 198, 28), RGBA(96, 148, 218, 95), 1.1f);
      }
      if (anaMode == AnalyzerMode.post || anaMode == AnalyzerMode.prePost) {
        drawSpectrumCurve(c, _client.engine.analyzer.postDb,
          RGBA(110, 178, 255, 36), RGBA(168, 216, 255, 175), 1.4f);
        // Subtle peak-hold hairline
        drawSpectrumLineOnly(c, _client.engine.analyzer.peakHoldDb, RGBA(190, 224, 255, 62), 0.9f);
      }
    }

    // 5. Pro-Q 4 Spectral Dynamics Per-Bin Heatmap Ribbon
    if (_client !is null) {
      bool anySpectral = false;
      foreach (b; 0 .. MAX_BANDS) {
        if (_client.cachedBands[b].used && _client.cachedBands[b].enabled &&
            _client.cachedBands[b].spectralMode && fabs(_client.cachedBands[b].dynRangeDb) > 0.05f) {
          anySpectral = true;
          break;
        }
      }
      if (anySpectral) {
        drawSpectralHeatmap(c, _client.engine.spectral.displayGainDb);
      }
    }

    // 6. All Active Bands Individual Soft Gradient Fills (Pro-Q 4 Colorful Layered Look!)
    if (_client !is null) {
      foreach (b; 0 .. MAX_BANDS) {
        if (b == _selectedBand) continue;
        if (_client.cachedBands[b].used && _client.cachedBands[b].enabled) {
          drawSingleBandFill(c, b, false);
        }
      }
      if (_selectedBand >= 0 && _selectedBand < MAX_BANDS &&
          _client.cachedBands[_selectedBand].used && _client.cachedBands[_selectedBand].enabled) {
        drawSingleBandFill(c, _selectedBand, true);
      }
    }

    // 7. Combined EQ Curves (Colorful Band-Blended Gradient Curve + Live Dynamic Delta Ribbon!)
    if (_client !is null) {
      bool hasMid = false, hasSide = false, hasLeft = false, hasRight = false, hasDyn = false;
      foreach (b; 0 .. MAX_BANDS) {
        const auto bc = _client.cachedBands[b];
        if (!bc.used || !bc.enabled) continue;
        if (bc.stereo == StereoPlacement.mid) hasMid = true;
        else if (bc.stereo == StereoPlacement.side) hasSide = true;
        else if (bc.stereo == StereoPlacement.left) hasLeft = true;
        else if (bc.stereo == StereoPlacement.right) hasRight = true;
        if (!bc.spectralMode && fabs(bc.dynRangeDb) > 0.05f && shapeSupportsDynamics(bc.shape)) {
          hasDyn = true;
        }
      }

      if (hasMid || hasSide) {
        if (hasDyn) {
          drawCombinedCurve(c, StereoPlacement.mid, false, RGBA(64, 224, 196, 12), RGBA(64, 224, 196, 105), 1.3f);
          drawCombinedCurve(c, StereoPlacement.side, false, RGBA(255, 92, 168, 12), RGBA(255, 92, 168, 105), 1.3f);
          drawDynamicDeltaRibbon(c, StereoPlacement.mid, RGBA(64, 224, 196, 95), colMint, 2.4f);
          drawDynamicDeltaRibbon(c, StereoPlacement.side, RGBA(255, 92, 168, 95), colMagenta, 2.4f);
        } else {
          drawCombinedCurve(c, StereoPlacement.mid, false, RGBA(64, 224, 196, 26), colMint, 2.0f);
          drawCombinedCurve(c, StereoPlacement.side, false, RGBA(255, 92, 168, 26), colMagenta, 2.0f);
        }
      } else if (hasLeft || hasRight) {
        if (hasDyn) {
          drawCombinedCurve(c, StereoPlacement.left, false, RGBA(82, 226, 142, 12), RGBA(82, 226, 142, 105), 1.3f);
          drawCombinedCurve(c, StereoPlacement.right, false, RGBA(255, 96, 118, 12), RGBA(255, 96, 118, 105), 1.3f);
          drawDynamicDeltaRibbon(c, StereoPlacement.left, RGBA(82, 226, 142, 95), RGBA(82, 226, 142, 255), 2.4f);
          drawDynamicDeltaRibbon(c, StereoPlacement.right, RGBA(255, 96, 118, 95), RGBA(255, 96, 118, 255), 2.4f);
        } else {
          drawCombinedCurve(c, StereoPlacement.left, false, RGBA(82, 226, 142, 24), RGBA(82, 226, 142, 255), 2.0f);
          drawCombinedCurve(c, StereoPlacement.right, false, RGBA(255, 96, 118, 24), RGBA(255, 96, 118, 255), 2.0f);
        }
      } else {
        if (hasDyn) {
          // Subtle colorful static reference + glowing live dynamic curve & delta ribbon!
          drawColorfulCombinedCurve(c, StereoPlacement.stereo, false, 1.4f, 130);
          drawDynamicDeltaRibbon(c, StereoPlacement.stereo, RGBA(255, 164, 52, 92), colGold, 2.8f, true);
        } else {
          drawColorfulCombinedCurve(c, StereoPlacement.stereo, false, 2.6f, 255);
        }
      }
    }

    // 8. Interactive Band Nodes + Dynamic Range Halos
    if (_client !is null) {
      foreach (b; 0 .. MAX_BANDS) {
        const auto cfg = _client.cachedBands[b];
        if (!cfg.used) continue;

        const float nx = freqToGraphX(cfg.freq);
        const float staticGain = shapeUsesGain(cfg.shape) ? cfg.gainDb : 0.0f;
        const float ny = gainToGraphY(staticGain);
        const bool isSel = (b == _selectedBand);
        const bool isHov = (b == _hoverBand);
        const bool isSolo = (_client.engine.soloBandIndex == b);
        const RGBA baseCol = cfg.enabled
          ? bandColorByIndex(b, 255)
          : RGBA(110, 118, 136, 190);

        // Dynamic Range visual track & live animated bouncing indicator!
        if (cfg.enabled && shapeSupportsDynamics(cfg.shape) && fabs(cfg.dynRangeDb) > 0.05f) {
          const float liveDynDb = _client.engine.bands[b].currentDynGainDb;
          const float dynTargetY = gainToGraphY(staticGain + cfg.dynRangeDb);
          const float dynLiveY = gainToGraphY(staticGain + liveDynDb);
          const RGBA dynGlow = (cfg.dynRangeDb < 0.0f) ? colOrange : colCyan;

          // Subtle range limit rail (staticGain -> staticGain + dynRange)
          const float railTop = (ny < dynTargetY) ? ny : dynTargetY;
          const float railBot = (ny > dynTargetY) ? ny : dynTargetY;
          fillBox(c, nx - 2.0f, railTop, 4.0f, railBot - railTop, RGBA(baseCol.r, baseCol.g, baseCol.b, 55));

          // End cap tick at max dynamic range
          fillBox(c, nx - 7.0f, dynTargetY - 1.0f, 14.0f, 2.0f, baseCol);

          // Live active gain-reduction/expansion illuminated bar (staticGain -> liveDyn)
          if (!cfg.spectralMode && fabs(liveDynDb) > 0.05f) {
            const float actTop = (ny < dynLiveY) ? ny : dynLiveY;
            const float actBot = (ny > dynLiveY) ? ny : dynLiveY;
            fillBox(c, nx - 3.5f, actTop, 7.0f, actBot - actTop, RGBA(dynGlow.r, dynGlow.g, dynGlow.b, 215));

            // Glowing live moving bead + halo at current dynamic gain
            strokeCircle(c, nx, dynLiveY, 7.5f, RGBA(dynGlow.r, dynGlow.g, dynGlow.b, 150), 1.8f);
            fillCircle(c, nx, dynLiveY, 4.5f, colTextBright);

            // Live dB readout beside the moving dynamic bead
            if (fabs(liveDynDb) >= 0.2f) {
              char[16] grBuf;
              const int gn = snprintf(grBuf.ptr, grBuf.length, "%+.1f", cast(double) liveDynDb);
              if (gn > 0) {
                drawTxt(cropped, dirty, scale, grBuf[0 .. gn], nx + 14.0f, dynLiveY, 10.0f, dynGlow, HorizontalAlignment.left);
              }
            }
          }
        }

        // Psychoacoustic Depth Spatial EQ visual aura (concentric ripple for Far, focus ring for Close)
        if (cfg.enabled && fabs(cfg.depthPct) > 2.0f) {
          const float dMag = fabs(cfg.depthPct) * 0.01f;
          if (cfg.depthPct > 0.0f) {
            // Far / Deep: expanding translucent indigo-violet distance ripples
            const float r1 = 12.0f + dMag * 10.0f;
            const float r2 = 16.0f + dMag * 20.0f;
            strokeCircle(c, nx, ny, r1, RGBA(148, 120, 255, cast(ubyte)(70 + 85 * dMag)), 1.5f);
            strokeCircle(c, nx, ny, r2, RGBA(148, 120, 255, cast(ubyte)(32 + 48 * dMag)), 1.1f);
          } else {
            // Close / Forward: crisp bright foreground emphasis ring
            strokeCircle(c, nx, ny, 10.5f + dMag * 4.0f, RGBA(255, 232, 160, cast(ubyte)(110 + 110 * dMag)), 1.8f);
          }
        }

        // Spectral outer glow ring
        if (cfg.spectralMode && cfg.enabled) {
          strokeCircle(c, nx, ny, isSel ? 13.5f : 11.0f, RGBA(56, 216, 255, 160), 1.6f);
        }

        // Selection / Solo / Hover outer ring
        if (isSolo) {
          strokeCircle(c, nx, ny, 14.5f, colOrange, 2.2f);
        } else if (isSel) {
          strokeCircle(c, nx, ny, 11.5f, colTextBright, 2.0f);
        } else if (isHov) {
          strokeCircle(c, nx, ny, 10.5f, RGBA(255, 255, 255, 160), 1.5f);
        }

        // Node body (crisp & readable)
        const float r = isSel ? 9.5f : (isHov ? 8.5f : 7.8f);
        fillCircle(c, nx, ny, r, baseCol);

        // Band index number inside node
        char[8] idxBuf;
        const int n = snprintf(idxBuf.ptr, idxBuf.length, "%d", b + 1);
        if (n > 0) {
          drawTxtFit(cropped, dirty, scale, idxBuf[0 .. n], nx, ny, 16, 11.5f, colBgRoot, HorizontalAlignment.center);
        }

        // Stereo placement micro-badge if not Stereo (L/R/M/S)
        if (cfg.stereo != StereoPlacement.stereo) {
          drawTxtFit(cropped, dirty, scale, stereoPlacementShortNames[cast(int) cfg.stereo],
                     nx, ny - r - 8.0f, 28, 10.0f, baseCol, HorizontalAlignment.center);
        }
      }
    }

    // 9. Active EQ Sketch Freehand Stroke Overlay
    if (_isSketching && _sketchCount >= 2) {
      foreach (i; 1 .. _sketchCount) {
        drawThickLine(c,
          freqToGraphX(_sketchPts[i - 1].freqHz), gainToGraphY(_sketchPts[i - 1].gainDb),
          freqToGraphX(_sketchPts[i].freqHz), gainToGraphY(_sketchPts[i].gainDb),
          3.0f, colCyan);
      }
    } else if (_sketchMode) {
      drawTxt(cropped, dirty, scale, "SKETCH MODE: DRAG ACROSS GRAPH TO DRAW AN EQ CURVE",
              GRAPH_X + GRAPH_W * 0.5f, GRAPH_Y + 28, 10.0f, colCyan, HorizontalAlignment.center);
    }

    // 10. Empty-State Hint or Floating Band Hover/Drag Tooltip
    if (_client !is null) {
      int activeCount = 0;
      foreach (b; 0 .. MAX_BANDS) if (_client.cachedBands[b].used) activeCount++;

      if (activeCount == 0 && !_sketchMode) {
        drawTxt(cropped, dirty, scale, "DOUBLE-CLICK ANYWHERE TO ADD BAND  |  ENABLE EQ SKETCH TO DRAW CURVES",
                GRAPH_X + GRAPH_W * 0.5f, GRAPH_Y + GRAPH_H - 18, 9.5f, colTextDim, HorizontalAlignment.center);
      }

      const int tipBand = (_dragMode == DragMode.bandNode) ? _selectedBand : _hoverBand;
      if (tipBand >= 0 && tipBand < MAX_BANDS && _client.cachedBands[tipBand].used) {
        drawBandTooltip(c, cropped, dirty, scale, tipBand);
      }
    }
  }

  private void drawSpectrumCurve(
      ref Canvas c,
      ref const float[SPECTRUM_POINTS] dbCurve,
      RGBA fillCol,
      RGBA strokeCol,
      float lineW) {
    const float bottomY = cast(float)(GRAPH_Y + GRAPH_H - 1);
    c.beginPath();
    c.moveTo(GRAPH_X + 1, bottomY);
    foreach (i; 0 .. SPECTRUM_POINTS) {
      const float x = cast(float) GRAPH_X + (cast(float) i / cast(float)(SPECTRUM_POINTS - 1)) * cast(float) GRAPH_W;
      const float y = specDbToGraphY(dbCurve[i]);
      c.lineTo(x, y);
    }
    c.lineTo(GRAPH_X + GRAPH_W - 1, bottomY);
    c.closePath();
    c.fillStyle = fillCol;
    c.fill();

    drawSpectrumLineOnly(c, dbCurve, strokeCol, lineW);
  }

  private void drawSpectrumLineOnly(
      ref Canvas c,
      ref const float[SPECTRUM_POINTS] dbCurve,
      RGBA strokeCol,
      float lineW) {
    float prevX = cast(float) GRAPH_X;
    float prevY = specDbToGraphY(dbCurve[0]);
    foreach (i; 1 .. SPECTRUM_POINTS) {
      const float x = cast(float) GRAPH_X + (cast(float) i / cast(float)(SPECTRUM_POINTS - 1)) * cast(float) GRAPH_W;
      const float y = specDbToGraphY(dbCurve[i]);
      drawThickLine(c, prevX, prevY, x, y, lineW, strokeCol);
      prevX = x;
      prevY = y;
    }
  }

  private void drawSpectralHeatmap(ref Canvas c, ref const float[SPECTRUM_POINTS] specGainDb) {
    const float zeroY = gainToGraphY(0.0f);
    c.beginPath();
    c.moveTo(GRAPH_X + 1, zeroY);
    foreach (i; 0 .. SPECTRUM_POINTS) {
      const float x = cast(float) GRAPH_X + (cast(float) i / cast(float)(SPECTRUM_POINTS - 1)) * cast(float) GRAPH_W;
      const float y = gainToGraphY(specGainDb[i]);
      c.lineTo(x, y);
    }
    c.lineTo(GRAPH_X + GRAPH_W - 1, zeroY);
    c.closePath();
    c.fillStyle = RGBA(56, 216, 255, 76);
    c.fill();

    float prevX = cast(float) GRAPH_X;
    float prevY = gainToGraphY(specGainDb[0]);
    foreach (i; 1 .. SPECTRUM_POINTS) {
      const float x = cast(float) GRAPH_X + (cast(float) i / cast(float)(SPECTRUM_POINTS - 1)) * cast(float) GRAPH_W;
      const float y = gainToGraphY(specGainDb[i]);
      drawThickLine(c, prevX, prevY, x, y, 1.6f, colCyan);
      prevX = x;
      prevY = y;
    }
  }

  /// Computes a smooth colorful blended RGB color at frequency `freqHz` weighted by
  /// each active band's magnitude contribution at that frequency (Pro-Q 4 colorful curve look!).
  private RGBA blendedBandColorAt(float freqHz, bool includeDynamic, ubyte alpha = 255) const {
    if (_client is null) return RGBA(colGold.r, colGold.g, colGold.b, alpha);
    float sumW = 0.0f;
    float sumR = 0.0f;
    float sumG = 0.0f;
    float sumB = 0.0f;
    foreach (b; 0 .. MAX_BANDS) {
      const auto cfg = _client.cachedBands[b];
      if (!cfg.used || !cfg.enabled) continue;
      const float db = fabs(cast(float) _client.engine.evaluateBandResponseDb(
        b, freqHz, cfg, _client.cachedGlobal, includeDynamic));
      if (db < 0.04f) continue;
      // Weight stronger contributions more sharply so each band's peak glows in its own hue
      const float w = db * db;
      const RGBA c = bandColorByIndex(b, 255);
      sumW += w;
      sumR += w * cast(float) c.r;
      sumG += w * cast(float) c.g;
      sumB += w * cast(float) c.b;
    }
    if (sumW < 0.02f) {
      return RGBA(226, 214, 168, alpha); // Warm luminous neutral where curve is flat at 0 dB
    }
    return RGBA(
      cast(ubyte)(sumR / sumW),
      cast(ubyte)(sumG / sumW),
      cast(ubyte)(sumB / sumW),
      alpha);
  }

  /// Draws a single band's soft multi-layer vertical gradient fill (bright near curve,
  /// smoothly fading toward 0 dB like FabFilter Pro-Q 4) + subtle colored outline.
  private void drawSingleBandFill(ref Canvas c, int b, bool isSelected) {
    const auto cfg = _client.cachedBands[b];
    if (!cfg.enabled) return;
    enum int N = 140;
    const float zeroY = gainToGraphY(0.0f);

    float[N] xs;
    float[N] ys;
    foreach (i; 0 .. N) {
      const float t = cast(float) i / cast(float)(N - 1);
      xs[i] = cast(float) GRAPH_X + t * cast(float) GRAPH_W;
      const float f = graphXToFreq(xs[i]);
      const float db = cast(float) _client.engine.evaluateBandResponseDb(
        b, f, cfg, _client.cachedGlobal, false);
      ys[i] = gainToGraphY(db);
    }

    // 3-layer soft vertical gradient from 0 dB (transparent) up to the curve edge (luminous)!
    static immutable float[3] fracStops = [0.0f, 0.42f, 0.72f];
    const ubyte[3] alphas = isSelected ? [cast(ubyte) 18, cast(ubyte) 24, cast(ubyte) 30]
                                       : [cast(ubyte) 11, cast(ubyte) 15, cast(ubyte) 20];
    foreach (layer; 0 .. 3) {
      const float frac = fracStops[layer];
      c.beginPath();
      foreach (i; 0 .. N) {
        const float yInner = zeroY + (ys[i] - zeroY) * frac;
        if (i == 0) c.moveTo(xs[i], yInner);
        else c.lineTo(xs[i], yInner);
      }
      for (int i = N - 1; i >= 0; --i) {
        c.lineTo(xs[i], ys[i]);
      }
      c.closePath();
      c.fillStyle = bandColorByIndex(b, alphas[layer]);
      c.fill();
    }

    // Subtle colored band contour line
    const RGBA lineCol = bandColorByIndex(b, isSelected ? 175 : 95);
    const float lw = isSelected ? 1.6f : 1.0f;
    foreach (i; 1 .. N) {
      if (fabs(ys[i] - zeroY) > 0.6f || fabs(ys[i - 1] - zeroY) > 0.6f) {
        drawThickLine(c, xs[i - 1], ys[i - 1], xs[i], ys[i], lw, lineCol);
      }
    }
  }

  /// Draws the combined EQ curve with smooth per-segment band-color blending (colorful gradient stroke!).
  private void drawColorfulCombinedCurve(
      ref Canvas c,
      StereoPlacement channelFilter,
      bool includeDynamic,
      float strokeW,
      ubyte alpha) {
    enum int N = 200;
    float[N] xs;
    float[N] ys;
    float[N] fs;
    foreach (i; 0 .. N) {
      const float t = cast(float) i / cast(float)(N - 1);
      xs[i] = cast(float) GRAPH_X + t * cast(float) GRAPH_W;
      fs[i] = graphXToFreq(xs[i]);
      const float db = cast(float) _client.engine.evaluateCombinedResponseDb(
        fs[i], _client.cachedBands, _client.cachedGlobal, includeDynamic, channelFilter);
      ys[i] = gainToGraphY(db);
    }

    // Soft outer glow pass + crisp colorful gradient core stroke
    foreach (i; 1 .. N) {
      const RGBA segCol = blendedBandColorAt(fs[i], includeDynamic, alpha);
      if (alpha >= 200) {
        drawThickLine(c, xs[i - 1], ys[i - 1], xs[i], ys[i], strokeW + 2.8f,
                      RGBA(segCol.r, segCol.g, segCol.b, 48));
      }
      drawThickLine(c, xs[i - 1], ys[i - 1], xs[i], ys[i], strokeW, segCol);
    }
  }

  private void drawCombinedCurve(
      ref Canvas c,
      StereoPlacement channelFilter,
      bool includeDynamic,
      RGBA fillCol,
      RGBA strokeCol,
      float strokeW) {
    enum int N = 220;
    const float zeroY = gainToGraphY(0.0f);

    float[N] xs;
    float[N] ys;
    foreach (i; 0 .. N) {
      const float t = cast(float) i / cast(float)(N - 1);
      xs[i] = cast(float) GRAPH_X + t * cast(float) GRAPH_W;
      const float f = graphXToFreq(xs[i]);
      const float db = cast(float) _client.engine.evaluateCombinedResponseDb(
        f, _client.cachedBands, _client.cachedGlobal, includeDynamic, channelFilter);
      ys[i] = gainToGraphY(db);
    }

    if (fillCol.a > 0) {
      c.beginPath();
      c.moveTo(xs[0], zeroY);
      foreach (i; 0 .. N) c.lineTo(xs[i], ys[i]);
      c.lineTo(xs[N - 1], zeroY);
      c.closePath();
      c.fillStyle = fillCol;
      c.fill();
    }

    // Draw smooth filled ribbon for the curve stroke
    const float halfW = strokeW * 0.5f;
    c.beginPath();
    foreach (i; 0 .. N) {
      if (i == 0) c.moveTo(xs[i], ys[i] - halfW);
      else c.lineTo(xs[i], ys[i] - halfW);
    }
    for (int i = N - 1; i >= 0; --i) {
      c.lineTo(xs[i], ys[i] + halfW);
    }
    c.closePath();
    c.fillStyle = strokeCol;
    c.fill();
  }

  /// Draws the Pro-Q 4 style live animated Dynamic EQ curve + glowing delta fill
  /// between the static EQ curve and the real-time dynamically modulated curve.
  private void drawDynamicDeltaRibbon(
      ref Canvas c,
      StereoPlacement channelFilter,
      RGBA deltaFillCol,
      RGBA liveStrokeCol,
      float strokeW,
      bool useBandColors = false) {
    enum int N = 200;
    float[N] xs;
    float[N] fs;
    float[N] yStatic;
    float[N] yLive;

    foreach (i; 0 .. N) {
      const float t = cast(float) i / cast(float)(N - 1);
      xs[i] = cast(float) GRAPH_X + t * cast(float) GRAPH_W;
      fs[i] = graphXToFreq(xs[i]);
      const float sDb = cast(float) _client.engine.evaluateCombinedResponseDb(
        fs[i], _client.cachedBands, _client.cachedGlobal, false, channelFilter);
      const float lDb = cast(float) _client.engine.evaluateCombinedResponseDb(
        fs[i], _client.cachedBands, _client.cachedGlobal, true, channelFilter);
      yStatic[i] = gainToGraphY(sDb);
      yLive[i] = gainToGraphY(lDb);
    }

    // 1. Vibrant glowing delta ribbon strictly between static curve and live dynamic curve!
    c.beginPath();
    foreach (i; 0 .. N) {
      if (i == 0) c.moveTo(xs[i], yStatic[i]);
      else c.lineTo(xs[i], yStatic[i]);
    }
    for (int i = N - 1; i >= 0; --i) {
      c.lineTo(xs[i], yLive[i]);
    }
    c.closePath();
    c.fillStyle = deltaFillCol;
    c.fill();

    // 2. Crisp bright live dynamic curve stroke (colorful band-blended gradient when enabled!)
    if (useBandColors) {
      foreach (i; 1 .. N) {
        const RGBA segCol = blendedBandColorAt(fs[i], true, 255);
        drawThickLine(c, xs[i - 1], yLive[i - 1], xs[i], yLive[i], strokeW + 3.0f,
                      RGBA(segCol.r, segCol.g, segCol.b, 55));
        drawThickLine(c, xs[i - 1], yLive[i - 1], xs[i], yLive[i], strokeW, segCol);
      }
    } else {
      const float halfW = strokeW * 0.5f;
      c.beginPath();
      foreach (i; 0 .. N) {
        if (i == 0) c.moveTo(xs[i], yLive[i] - halfW);
        else c.lineTo(xs[i], yLive[i] - halfW);
      }
      for (int i = N - 1; i >= 0; --i) {
        c.lineTo(xs[i], yLive[i] + halfW);
      }
      c.closePath();
      c.fillStyle = liveStrokeCol;
      c.fill();
    }
  }

  /// Wrap phase in radians into [-180, +180] degrees.
  private static float wrapPhaseDeg(double rad) pure @nogc nothrow @safe {
    double deg = rad * (180.0 / PI);
    // Modular wrap into (-180, +180]
    deg = deg - 360.0 * cast(long)((deg + (deg >= 0.0 ? 180.0 : -180.0)) / 360.0);
    if (deg > 180.0) deg -= 360.0;
    if (deg < -180.0) deg += 360.0;
    return cast(float) deg;
  }

  /// Map wrapped phase [-180..+180 deg] to graph Y coordinate.
  private float phaseDegToGraphY(float deg) const pure {
    const float usableH = cast(float)(GRAPH_H - GRAPH_PAD_TOP - GRAPH_PAD_BOT);
    const float midY = cast(float)(GRAPH_Y + GRAPH_PAD_TOP) + usableH * 0.5f;
    return midY - (deg / 180.0f) * (usableH * 0.5f);
  }

  /// Smooth FL-EQ2-style cyclic color mapping for phase angle in [-180..+180] deg.
  ///   0 deg -> calm dark (zero distortion = blends cleanly into canvas)
  ///  +90 deg -> electric cyan-blue
  ///  -90 deg -> warm coral-amber
  /// +-180 deg -> vivid violet-magenta
  private static RGBA phaseAngleColor(float deg, ubyte alpha) pure @nogc nothrow @safe {
    // Map deg in [-180..180] to 4 smooth cardinal stops
    // -180: Violet (168, 72, 255)
    //  -90: Warm Rose/Amber (255, 112, 92)
    //    0: Calm Indigo-Teal (44, 148, 220) (used at very low alpha so 0 deg stays quiet)
    //  +90: Electric Cyan (48, 214, 248)
    // +180: Violet (168, 72, 255)
    float r, g, b;
    if (deg < -90.0f) {
      const float t = (deg + 180.0f) / 90.0f; // 0 (-180) .. 1 (-90)
      r = 168.0f + t * (255.0f - 168.0f);
      g =  72.0f + t * (112.0f -  72.0f);
      b = 255.0f + t * ( 92.0f - 255.0f);
    } else if (deg < 0.0f) {
      const float t = (deg + 90.0f) / 90.0f; // 0 (-90) .. 1 (0)
      r = 255.0f + t * ( 44.0f - 255.0f);
      g = 112.0f + t * (148.0f - 112.0f);
      b =  92.0f + t * (220.0f -  92.0f);
    } else if (deg < 90.0f) {
      const float t = deg / 90.0f; // 0 (0) .. 1 (+90)
      r =  44.0f + t * ( 48.0f -  44.0f);
      g = 148.0f + t * (214.0f - 148.0f);
      b = 220.0f + t * (248.0f - 220.0f);
    } else {
      const float t = (deg - 90.0f) / 90.0f; // 0 (+90) .. 1 (+180)
      r =  48.0f + t * (168.0f -  48.0f);
      g = 214.0f + t * ( 72.0f - 214.0f);
      b = 248.0f + t * (255.0f - 248.0f);
    }
    return RGBA(cast(ubyte) r, cast(ubyte) g, cast(ubyte) b, alpha);
  }

  /// Draw an FL-Studio-EQ2-inspired atmospheric Phase Color Gradient Backdrop
  /// directly behind the FFT spectrum & EQ curves!
  /// - Zero phase distortion (0 deg) stays calm and transparent.
  /// - Phase shifts glow smoothly in color (Cyan +90°, Coral -90°, Violet ±180°),
  ///   and high group-delay regions (All-Pass Disperser / steep cuts) shimmer gently.
  /// - In Linear Phase mode the distortion aurora clears away, leaving a serene
  ///   0° cyan center glow + a subtle dashed-feel minimum-phase comparison trace!
  private void drawPhaseBackdrop(ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale) {
    enum int COLS = 220;
    enum int V_SLICES = 18;
    const bool isLin = (_client.cachedGlobal.processMode == ProcessMode.linearPhase);

    const float topY = cast(float)(GRAPH_Y + GRAPH_PAD_TOP - 8);
    const float botY = cast(float)(PIANO_Y + 6);
    const float spanH = botY - topY;
    const float colW = cast(float) GRAPH_W / cast(float) COLS;
    const float sliceH = spanH / cast(float) V_SLICES;

    // Pre-sample unwrapped phase across frequency so we can measure both angle & group-delay density
    double[COLS] rawRad;
    foreach (i; 0 .. COLS) {
      const float gx = cast(float) GRAPH_X + (cast(float) i + 0.5f) * colW;
      const float f = graphXToFreq(gx);
      rawRad[i] = _client.engine.evaluateCombinedPhaseRad(
        f, _client.cachedBands, _client.cachedGlobal, true, StereoPlacement.stereo, false);
    }

    if (isLin) {
      // Serene horizontal cyan zero-phase sheen around the 0 dB axis (proving 0° phase distortion!)
      const float midY = phaseDegToGraphY(0.0f);
      foreach (s; 0 .. V_SLICES) {
        const float vt = (cast(float) s + 0.5f) / cast(float) V_SLICES; // 0..1
        const float bell = sin(vt * PI_F); // 0 at top/bottom, 1 at center
        const ubyte a = cast(ubyte)(bell * bell * 22.0f);
        if (a > 0) {
          c.fillStyle = RGBA(56, 216, 255, a);
          c.fillRect(GRAPH_X, topY + s * sliceH, GRAPH_W, sliceH + 0.6f);
        }
      }
      drawThickLine(c, GRAPH_X, midY, GRAPH_X + GRAPH_W, midY, 1.4f, RGBA(56, 216, 255, 115));

      // Subtle ghost trace of what Zero Latency phase would look like
      float prevX = 0.0f, prevDeg = 0.0f, prevY = 0.0f;
      foreach (i; 0 .. COLS) {
        const float gx = cast(float) GRAPH_X + (cast(float) i + 0.5f) * colW;
        const float f = graphXToFreq(gx);
        const double gRad = _client.engine.evaluateCombinedPhaseRad(
          f, _client.cachedBands, _client.cachedGlobal, true, StereoPlacement.stereo, true);
        const float deg = wrapPhaseDeg(gRad);
        const float gy = phaseDegToGraphY(deg);
        if (i > 0 && fabs(deg - prevDeg) < 165.0f) {
          drawThickLine(c, prevX, prevY, gx, gy, 1.1f, RGBA(255, 130, 178, 56));
        }
        prevX = gx;
        prevDeg = deg;
        prevY = gy;
      }

      drawTxtFit(cropped, dirty, scale,
                 "PHASE  |  LINEAR (0 DEG CLEAR)  vs  MIN-PHASE GHOST",
                 GRAPH_X + GRAPH_W * 0.5f, GRAPH_Y + GRAPH_PAD_TOP + 10.0f,
                 430, 10.5f, colCyan, HorizontalAlignment.center);
    } else {
      // 1. Atmospheric FL-EQ2-style vertical gradient columns colored by phase angle & group delay!
      foreach (i; 0 .. COLS) {
        const float gx = cast(float) GRAPH_X + cast(float) i * colW;
        const float deg = wrapPhaseDeg(rawRad[i]);
        const float absNorm = fabs(deg) / 180.0f; // 0 at 0 deg -> 1 at +-180 deg

        // Local phase slope (group delay density) makes All-Pass Disperser focal zones glow warmly
        const double dRad = (i > 0) ? fabs(rawRad[i] - rawRad[i - 1]) : 0.0;
        float gdBoost = cast(float)(dRad * 0.45);
        if (gdBoost > 1.0f) gdBoost = 1.0f;

        // Intensity: 0 deg with low group delay stays nearly invisible; distorted bands glow richly
        float intensity = absNorm * 0.72f + gdBoost * 0.58f;
        if (intensity > 1.0f) intensity = 1.0f;
        if (intensity < 0.03f) continue;

        foreach (s; 0 .. V_SLICES) {
          const float vt = (cast(float) s + 0.5f) / cast(float) V_SLICES;
          // Smooth vertical vignette (fades softly toward top dock & bottom piano roll)
          const float vEnv = sin(vt * PI_F);
          const float vShape = vEnv * (0.35f + 0.65f * vEnv);
          const ubyte alpha = cast(ubyte)(intensity * vShape * 68.0f);
          if (alpha < 2) continue;
          c.fillStyle = phaseAngleColor(deg, alpha);
          c.fillRect(gx, topY + s * sliceH, colW + 0.7f, sliceH + 0.6f);
        }
      }

      // 2. Delicate translucent phase contour whisper (subtle enough never to clutter the EQ curve!)
      float prevX = 0.0f, prevDeg = 0.0f, prevY = 0.0f;
      foreach (i; 0 .. COLS) {
        const float gx = cast(float) GRAPH_X + (cast(float) i + 0.5f) * colW;
        const float deg = wrapPhaseDeg(rawRad[i]);
        const float gy = phaseDegToGraphY(deg);
        if (i > 0 && fabs(deg - prevDeg) < 165.0f) {
          drawThickLine(c, prevX, prevY, gx, gy, 1.15f, phaseAngleColor(deg, 92));
        }
        prevX = gx;
        prevDeg = deg;
        prevY = gy;
      }

      // 3. Compact color-keyed legend & mode pill tucked cleanly at top center
      const string mLbl = (_client.cachedGlobal.processMode == ProcessMode.naturalPhase)
        ? "PHASE  |  ANALOG   (+90 CYAN  /  +-180 VIOLET  /  -90 CORAL)"
        : "PHASE  |  FAST   (+90 CYAN  /  +-180 VIOLET  /  -90 CORAL)";
      drawTxtFit(cropped, dirty, scale, mLbl,
                 GRAPH_X + GRAPH_W * 0.5f, GRAPH_Y + GRAPH_PAD_TOP + 10.0f,
                 520, 10.0f, RGBA(196, 212, 240, 185), HorizontalAlignment.center);
    }

    // Subtle color-coded left-edge phase ticks
    static immutable float[5] degTicks = [180.0f, 90.0f, 0.0f, -90.0f, -180.0f];
    static immutable string[5] degLabels = ["+180", "+90", "0 deg", "-90", "-180"];
    foreach (ti, d; degTicks) {
      const float gy = phaseDegToGraphY(d);
      const RGBA tCol = (fabs(d) < 1.0f) ? RGBA(160, 180, 210, 150) : phaseAngleColor(d, 195);
      drawTxt(cropped, dirty, scale, degLabels[ti], GRAPH_X + 24.0f, gy, 9.0f,
              tCol, HorizontalAlignment.center);
    }
  }

  private void drawBandTooltip(ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale, int b) {
    const auto cfg = _client.cachedBands[b];
    const float nx = freqToGraphX(cfg.freq);
    const float ny = gainToGraphY(shapeUsesGain(cfg.shape) ? cfg.gainDb : 0.0f);

    const float tipW = 210.0f;
    const float tipH = 38.0f;
    float tx = nx + 16.0f;
    float ty = ny - tipH - 10.0f;
    if (tx + tipW > GRAPH_X + GRAPH_W - 8) tx = nx - tipW - 16.0f;
    if (ty < GRAPH_Y + 8) ty = ny + 16.0f;

    const RGBA acc = bandColorByIndex(b, 255);
    drawPill(c, tx, ty, tipW, tipH, RGBA(14, 17, 24, 240), acc);

    char[24] fBuf, nBuf, gBuf, qBuf;
    const auto fStr = formatFreqHz(cfg.freq, fBuf);
    const auto nStr = formatNoteFromFreq(cfg.freq, nBuf);
    const auto gStr = formatDb(cfg.gainDb, gBuf);
    const auto qStr = formatQ(cfg.q, qBuf);

    char[64] line1, line2;
    const int n1 = snprintf(line1.ptr, line1.length, "B%d  %.*s  (%.*s)",
      b + 1, cast(int) fStr.length, fStr.ptr, cast(int) nStr.length, nStr.ptr);
    const int n2 = snprintf(line2.ptr, line2.length, "%.*s  Q %.*s  %s",
      cast(int) gStr.length, gStr.ptr, cast(int) qStr.length, qStr.ptr,
      filterShapeShortNames[cast(int) cfg.shape].ptr);

    if (n1 > 0) drawTxtFit(cropped, dirty, scale, line1[0 .. n1], tx + 8, ty + 12, tipW - 14, 11.5f, colTextBright, HorizontalAlignment.left);
    if (n2 > 0) drawTxtFit(cropped, dirty, scale, line2[0 .. n2], tx + 8, ty + 27, tipW - 14, 11.0f, acc, HorizontalAlignment.left);
  }

  // ===========================================================================
  // Section 2A-3D: Interactive 3D Perspective Depth Spatial EQ Stage
  // ===========================================================================

  /// Projects normalized 3D coordinates into the EQ graph viewport:
  ///   nx in [0..1] = Frequency (20Hz..20kHz)
  ///   ny in [-1..+1] = Gain (-maxDb..+maxDb)
  ///   nz in [0..1] = Depth (0 = Close/Front -100%, 0.5 = Neutral 0%, 1.0 = Far/Back +100%)
  private vec2f project3D(float nx, float ny, float nz, out float perspScale) const pure {
    // 1-point perspective camera slightly elevated looking into the virtual hall
    // Front plane (nz=0): full width (0.94), lower vertical anchor
    // Back plane  (nz=1): narrowed width (0.54), elevated toward horizon
    const float zClamped = (nz < 0.0f) ? 0.0f : ((nz > 1.0f) ? 1.0f : nz);
    perspScale = 1.0f - 0.44f * zClamped; // 1.0 at front -> 0.56 at back wall

    const float cx = cast(float) GRAPH_X + cast(float) GRAPH_W * 0.5f;
    const float frontW = cast(float) GRAPH_W * 0.92f;
    const float px = cx + (nx - 0.5f) * frontW * perspScale;

    // Horizon rises from front (0.64 H) to back wall (0.37 H), cleanly below the 2-row top dock
    const float baseY = cast(float) GRAPH_Y + cast(float) GRAPH_H * (0.64f - 0.27f * zClamped);
    const float gainAmp = cast(float) GRAPH_H * 0.30f * perspScale;
    const float py = baseY - ny * gainAmp;
    return vec2f(px, py);
  }

  private void drawEqGraph3D(ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale) {
    // Seamless borderless 3D space-stage backdrop
    fillBox(c, GRAPH_X, GRAPH_Y, GRAPH_W, GRAPH_H, colBgRoot);

    float scTmp;

    // 1. 3D Perspective Room Wireframe (Floor at y=-1, 0dB Mid-plane, Back Wall at z=1)
    // Floor depth slices: CLOSE (-100%), -50%, 0m (0%), +50% (8m), FAR (+100% / 16m)
    static immutable float[5] depthSlices = [0.0f, 0.25f, 0.5f, 0.75f, 1.0f];
    static immutable string[5] depthLabels = ["CLOSE", "NEAR", "0m", "8m", "16m FAR"];
    foreach (di, dz; depthSlices) {
      const vec2f fL = project3D(0.0f, -1.0f, dz, scTmp);
      const vec2f fR = project3D(1.0f, -1.0f, dz, scTmp);
      const RGBA sliceCol = (di == 2) ? RGBA(120, 138, 184, 150) : RGBA(54, 66, 96, 135);
      drawThickLine(c, fL.x, fL.y, fR.x, fR.y, (di == 2) ? 1.5f : 1.0f, sliceCol);

      // Zero-dB plane side rails & distance label cleanly outside left edge
      const vec2f zL = project3D(0.0f, 0.0f, dz, scTmp);
      const vec2f zR = project3D(1.0f, 0.0f, dz, scTmp);
      drawThickLine(c, zL.x, zL.y, zR.x, zR.y, 0.9f, RGBA(66, 78, 110, 72));
      const float lblX = (fL.x - 42.0f < GRAPH_X + 6.0f) ? (GRAPH_X + 6.0f) : (fL.x - 42.0f);
      const float lblY = (di == 0) ? (fL.y - 7.0f) : fL.y;
      drawTxtFit(cropped, dirty, scale, depthLabels[di], lblX, lblY, 54, 10.5f,
                 (di == 4) ? colViolet : colTextDim, HorizontalAlignment.left);
    }

    // Perspective frequency rails running from front (z=0) to back wall (z=1) + vertical back-wall pillars
    static immutable float[8] freqRails = [50.0f, 100.0f, 200.0f, 500.0f, 1000.0f, 2000.0f, 5000.0f, 10000.0f];
    static immutable string[8] freqRailLabels = ["50", "100", "200", "500", "1k", "2k", "5k", "10k"];
    foreach (fi, f; freqRails) {
      const float nx = (log(f) - log(GRAPH_MIN_FREQ)) / (log(GRAPH_MAX_FREQ) - log(GRAPH_MIN_FREQ));
      const vec2f pFront = project3D(nx, -1.0f, 0.0f, scTmp);
      const vec2f pBackFloor = project3D(nx, -1.0f, 1.0f, scTmp);
      const vec2f pBackTop = project3D(nx, 1.0f, 1.0f, scTmp);
      drawThickLine(c, pFront.x, pFront.y, pBackFloor.x, pBackFloor.y, 1.0f, RGBA(52, 62, 88, 135));
      drawThickLine(c, pBackFloor.x, pBackFloor.y, pBackTop.x, pBackTop.y, 1.0f, RGBA(44, 54, 78, 110));
      drawTxtFit(cropped, dirty, scale, freqRailLabels[fi], pBackTop.x, pBackTop.y - 10.0f, 34, 10.5f,
                 colTextDim, HorizontalAlignment.center);
    }

    // Back-wall frame & left/right perspective edges
    const vec2f bBL = project3D(0.0f, -1.0f, 1.0f, scTmp);
    const vec2f bBR = project3D(1.0f, -1.0f, 1.0f, scTmp);
    const vec2f bTL = project3D(0.0f,  1.0f, 1.0f, scTmp);
    const vec2f bTR = project3D(1.0f,  1.0f, 1.0f, scTmp);
    const vec2f fTL = project3D(0.0f,  1.0f, 0.0f, scTmp);
    const vec2f fTR = project3D(1.0f,  1.0f, 0.0f, scTmp);
    drawThickLine(c, bTL.x, bTL.y, bTR.x, bTR.y, 1.2f, RGBA(86, 102, 146, 150));
    drawThickLine(c, bTL.x, bTL.y, bBL.x, bBL.y, 1.2f, RGBA(86, 102, 146, 150));
    drawThickLine(c, bTR.x, bTR.y, bBR.x, bBR.y, 1.2f, RGBA(86, 102, 146, 150));
    drawThickLine(c, fTL.x, fTL.y, bTL.x, bTL.y, 1.0f, RGBA(66, 78, 114, 95));
    drawThickLine(c, fTR.x, fTR.y, bTR.x, bTR.y, 1.0f, RGBA(66, 78, 114, 95));

    // 1b. 3D Projected Real-Time Pre/Post FFT Spectrum Analyzer!
    // Pre-EQ sits on the Back Wall (z=1.0), Post-EQ floats at the 0m Reference Plane (z=0.5).
    const int anaMode = getIntParam(GlobalParam.analyzerMode, AnalyzerMode.prePost);
    if (_client !is null && anaMode != AnalyzerMode.off) {
      if (anaMode == AnalyzerMode.pre || anaMode == AnalyzerMode.prePost) {
        drawSpectrumCurve3D(c, _client.engine.analyzer.preDb, 1.0f,
          RGBA(84, 132, 204, 34), RGBA(104, 158, 228, 115), 1.2f);
      }
      if (anaMode == AnalyzerMode.post || anaMode == AnalyzerMode.prePost) {
        drawSpectrumCurve3D(c, _client.engine.analyzer.postDb, 0.5f,
          RGBA(110, 182, 255, 42), RGBA(172, 222, 255, 190), 1.6f);
        drawSpectrumCurve3D(c, _client.engine.analyzer.peakHoldDb, 0.5f,
          RGBA(0, 0, 0, 0), RGBA(200, 232, 255, 78), 0.9f);
      }
    }

    // 2. Collect active bands and painter-sort back-to-front (largest depthPct drawn first!)
    if (_client !is null) {
      int[MAX_BANDS] order;
      int activeCount = 0;
      foreach (b; 0 .. MAX_BANDS) {
        if (_client.cachedBands[b].used) order[activeCount++] = b;
      }
      // Simple insertion sort descending by depthPct (far -> close)
      foreach (i; 1 .. activeCount) {
        const int key = order[i];
        const float keyD = _client.cachedBands[key].depthPct;
        int j = i - 1;
        while (j >= 0 && _client.cachedBands[order[j]].depthPct < keyD) {
          order[j + 1] = order[j];
          j--;
        }
        order[j + 1] = key;
      }

      const float maxDb = currentMaxDb();

      // 3. Draw each band's 3D slice curve, floor drop-line, floor shadow, and 3D node!
      foreach (k; 0 .. activeCount) {
        const int b = order[k];
        const auto cfg = _client.cachedBands[b];
        const float nz = (cfg.depthPct + 100.0f) / 200.0f; // 0=close .. 1=far
        const bool isSel = (b == _selectedBand);
        const bool isHov = (b == _hoverBand);

        // Air-perspective alpha fade for distant bands (ISO 9613-1 depth cue)
        const ubyte sliceAlpha = cast(ubyte)(cfg.enabled ? (235 - 75 * nz) : 95);
        const RGBA bCol = cfg.enabled ? bandColorByIndex(b, sliceAlpha) : RGBA(110, 118, 136, 110);

        // Draw band's individual 3D response curve on its Depth plane `nz`
        if (cfg.enabled) {
          enum int S_PTS = 96;
          vec2f[S_PTS] curvePts;
          vec2f[S_PTS] zeroPts;
          foreach (p; 0 .. S_PTS) {
            const float t = cast(float) p / cast(float)(S_PTS - 1);
            const float f = exp(log(GRAPH_MIN_FREQ) + t * (log(GRAPH_MAX_FREQ) - log(GRAPH_MIN_FREQ)));
            const float db = cast(float) _client.engine.evaluateBandResponseDb(
              b, f, cfg, _client.cachedGlobal, true);
            float ny = db / maxDb;
            if (ny < -1.0f) ny = -1.0f;
            if (ny > 1.0f) ny = 1.0f;
            curvePts[p] = project3D(t, ny, nz, scTmp);
            zeroPts[p] = project3D(t, 0.0f, nz, scTmp);
          }

          // Translucent 3D ribbon fill between 0dB plane and band curve
          c.beginPath();
          c.moveTo(zeroPts[0].x, zeroPts[0].y);
          foreach (p; 0 .. S_PTS) c.lineTo(curvePts[p].x, curvePts[p].y);
          for (int p = S_PTS - 1; p >= 0; --p) c.lineTo(zeroPts[p].x, zeroPts[p].y);
          c.closePath();
          c.fillStyle = bandColorByIndex(b, isSel ? 76 : 38);
          c.fill();

          // Crisp 3D curve stroke
          const float sw = (isSel ? 2.8f : 2.0f) * scTmp;
          foreach (p; 1 .. S_PTS) {
            drawThickLine(c, curvePts[p - 1].x, curvePts[p - 1].y,
                          curvePts[p].x, curvePts[p].y, sw, bCol);
          }
        }

        // Band 3D node position + floor shadow + vertical drop stem!
        const float nx = (log(cfg.freq) - log(GRAPH_MIN_FREQ)) / (log(GRAPH_MAX_FREQ) - log(GRAPH_MIN_FREQ));
        const float staticG = shapeUsesGain(cfg.shape) ? cfg.gainDb : 0.0f;
        const float liveG = staticG + ((!cfg.spectralMode && cfg.enabled) ? _client.engine.bands[b].currentDynGainDb : 0.0f);
        float nyStatic = staticG / maxDb;
        float nyLive = liveG / maxDb;
        if (nyStatic < -1.0f) nyStatic = -1.0f; if (nyStatic > 1.0f) nyStatic = 1.0f;
        if (nyLive < -1.0f) nyLive = -1.0f;     if (nyLive > 1.0f) nyLive = 1.0f;

        float pScale;
        const vec2f nodePt = project3D(nx, nyStatic, nz, pScale);
        const vec2f livePt = project3D(nx, nyLive, nz, scTmp);
        const vec2f floorPt = project3D(nx, -1.0f, nz, scTmp);

        // Vertical drop stem from 3D node down to 3D floor (makes depth crystal clear!)
        drawThickLine(c, nodePt.x, nodePt.y, floorPt.x, floorPt.y, 1.4f * pScale,
                      bandColorByIndex(b, isSel ? 185 : 110));

        // Floor landing shadow disc
        fillCircle(c, floorPt.x, floorPt.y, 5.5f * pScale, bandColorByIndex(b, isSel ? 170 : 95));

        // Live Dynamic EQ movement bar in 3D space
        if (cfg.enabled && !cfg.spectralMode && fabs(liveG - staticG) > 0.1f) {
          const RGBA dynCol = (liveG < staticG) ? colOrange : colCyan;
          drawThickLine(c, nodePt.x, nodePt.y, livePt.x, livePt.y, 4.5f * pScale, dynCol);
          fillCircle(c, livePt.x, livePt.y, 4.5f * pScale, colTextBright);
        }

        // Perspective-scaled 3D Band Node!
        const float nodeR = (isSel ? 11.0f : (isHov ? 9.8f : 8.8f)) * pScale;
        if (isSel) {
          strokeCircle(c, nodePt.x, nodePt.y, nodeR + 3.0f, colTextBright, 2.0f);
        } else if (isHov) {
          strokeCircle(c, nodePt.x, nodePt.y, nodeR + 2.5f, RGBA(255, 255, 255, 175), 1.5f);
        }
        fillCircle(c, nodePt.x, nodePt.y, nodeR, bCol);

        // Band index inside 3D node
        char[8] idxBuf;
        const int n = snprintf(idxBuf.ptr, idxBuf.length, "%d", b + 1);
        if (n > 0) {
          drawTxtFit(cropped, dirty, scale, idxBuf[0 .. n], nodePt.x, nodePt.y,
                     nodeR * 1.8f, 11.5f * pScale, colBgRoot, HorizontalAlignment.center);
        }

        // Show depth badge below selected 3D node
        if (isSel) {
          char[24] dLbl;
          int dn;
          if (fabs(cfg.depthPct) < 0.5f) dn = snprintf(dLbl.ptr, dLbl.length, "0m");
          else if (cfg.depthPct > 0.0f) dn = snprintf(dLbl.ptr, dLbl.length, "+%.0f%% (%.1fm)", cast(double) cfg.depthPct, cast(double)(cfg.depthPct * 0.16f));
          else dn = snprintf(dLbl.ptr, dLbl.length, "CLOSE %.0f%%", cast(double)(-cfg.depthPct));
          if (dn > 0) {
            drawTxtFit(cropped, dirty, scale, dLbl[0 .. dn], floorPt.x, floorPt.y + 12.0f,
                       110, 11.0f, bCol, HorizontalAlignment.center);
          }
        }
      }
    }

    // 4. 3D Mode HUD Hint (sits cleanly beneath the 2-row floating glass top dock, above 3D back-wall labels)
    drawTxtFit(cropped, dirty, scale, "3D DEPTH STAGE  |  DRAG: FREQ & GAIN   SCROLL / SHIFT+DRAG: DEPTH (CLOSE <-> FAR)",
               GRAPH_X + GRAPH_W * 0.5f, GRAPH_Y + 80.0f, GRAPH_W - 20, 11.0f, colViolet, HorizontalAlignment.center);
  }

  /// Draws a real-time FFT spectrum curve projected onto depth plane `nz` in the 3D Depth Stage.
  private void drawSpectrumCurve3D(
      ref Canvas c,
      ref const float[SPECTRUM_POINTS] dbCurve,
      float nz,
      RGBA fillCol,
      RGBA strokeCol,
      float lineW) const {
    enum int STEP = 2; // 128 smooth projected segments for fast 60 FPS 3D rendering
    enum int N_PTS = SPECTRUM_POINTS / STEP;
    vec2f[N_PTS] pts;
    float scTmp;

    foreach (k; 0 .. N_PTS) {
      const int idx = k * STEP;
      const float nx = cast(float) idx / cast(float)(SPECTRUM_POINTS - 1);
      // Map -90 dB (floor y=-1.0) .. +6 dB (top y=+1.0)
      float t = (dbCurve[idx] + 90.0f) / 96.0f;
      if (t < 0.0f) t = 0.0f;
      if (t > 1.0f) t = 1.0f;
      const float ny = -1.0f + 2.0f * t;
      pts[k] = project3D(nx, ny, nz, scTmp);
    }

    if (fillCol.a > 0) {
      const vec2f floorL = project3D(0.0f, -1.0f, nz, scTmp);
      const vec2f floorR = project3D(1.0f, -1.0f, nz, scTmp);
      c.beginPath();
      c.moveTo(floorL.x, floorL.y);
      foreach (k; 0 .. N_PTS) c.lineTo(pts[k].x, pts[k].y);
      c.lineTo(floorR.x, floorR.y);
      c.closePath();
      c.fillStyle = fillCol;
      c.fill();
    }

    const float sw = lineW * scTmp;
    foreach (k; 1 .. N_PTS) {
      drawThickLine(c, pts[k - 1].x, pts[k - 1].y, pts[k].x, pts[k].y, sw, strokeCol);
    }
  }

  // ===========================================================================
  // Section 2B: Interactive Logarithmic Piano Roll
  // ===========================================================================

  private void drawPianoRoll(ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale) {
    if (!getBoolParam(GlobalParam.showPiano, true)) return;

    // Selected band's nearest MIDI note
    int activeMidi = -1;
    if (_client !is null && _selectedBand >= 0 && _selectedBand < MAX_BANDS &&
        _client.cachedBands[_selectedBand].used) {
      activeMidi = cast(int) round(freqToMidi(_client.cachedBands[_selectedBand].freq));
    }

    // Smooth vertical fade-in backdrop (almost fully transparent at top -> dark base at bottom)
    enum int BG_SLICES = 8;
    const float bgSliceH = cast(float) PIANO_H / cast(float) BG_SLICES;
    foreach (s; 0 .. BG_SLICES) {
      const float t = (cast(float) s + 0.5f) / cast(float) BG_SLICES;
      const ubyte a = cast(ubyte)(t * t * 140.0f);
      c.fillStyle = RGBA(8, 10, 16, a);
      c.fillRect(GRAPH_X, PIANO_Y + s * bgSliceH, GRAPH_W, bgSliceH + 0.5f);
    }

    // Draw MIDI notes 15 (D#0 ~ 19.4 Hz) .. 135 (D#10 ~ 19.9 kHz) covering full 20Hz..20kHz edge-to-edge!
    static immutable bool[12] isBlack = [false, true, false, true, false, false, true, false, true, false, true, false];

    // Pass 1: White keys with vertical alpha gradient (almost transparent at top -> crisp luminous white at bottom)
    enum int WK_SLICES = 10;
    const float wkSliceH = cast(float) PIANO_H / cast(float) WK_SLICES;
    foreach (midi; 15 .. 136) {
      const int pc = midi % 12;
      if (isBlack[pc]) continue;
      const float f0 = midiToFreq(cast(float) midi - 0.5f);
      const float f1 = midiToFreq(cast(float) midi + 0.5f);
      if (f1 < GRAPH_MIN_FREQ || f0 > GRAPH_MAX_FREQ) continue;
      const float x0 = freqToGraphX(f0);
      const float x1 = freqToGraphX(f1);
      const float kw = x1 - x0;
      if (kw < 1.0f) continue;
      const bool isSelNote = (midi == activeMidi);
      foreach (s; 0 .. WK_SLICES) {
        const float t = (cast(float) s + 0.5f) / cast(float) WK_SLICES;
        const float fade = t * t; // Transparent top, solid bottom
        const RGBA col = isSelNote
          ? RGBA(255, 208, 64, cast(ubyte)(16.0f + fade * 235.0f))
          : RGBA(214, 224, 242, cast(ubyte)(4.0f + fade * 196.0f));
        c.fillStyle = col;
        c.fillRect(x0 + 0.5f, PIANO_Y + s * wkSliceH, kw - 1.0f, wkSliceH + 0.5f);
      }
    }

    // Pass 2: Black keys cleanly overlaid on upper 56% with matching top-transparent -> bottom-solid gradient
    enum int BK_SLICES = 8;
    const float bkH = PIANO_H * 0.56f;
    const float bkSliceH = bkH / cast(float) BK_SLICES;
    foreach (midi; 15 .. 136) {
      const int pc = midi % 12;
      if (!isBlack[pc]) continue;
      const float f0 = midiToFreq(cast(float) midi - 0.45f);
      const float f1 = midiToFreq(cast(float) midi + 0.45f);
      if (f1 < GRAPH_MIN_FREQ || f0 > GRAPH_MAX_FREQ) continue;
      const float x0 = freqToGraphX(f0);
      const float x1 = freqToGraphX(f1);
      const float kw = x1 - x0;
      if (kw < 1.0f) continue;
      const bool isSelNote = (midi == activeMidi);
      foreach (s; 0 .. BK_SLICES) {
        const float t = (cast(float) s + 0.5f) / cast(float) BK_SLICES;
        const float fade = t * 0.85f + 0.15f * t * t;
        const RGBA col = isSelNote
          ? RGBA(255, 208, 64, cast(ubyte)(20.0f + fade * 230.0f))
          : RGBA(10, 13, 20, cast(ubyte)(14.0f + fade * 238.0f));
        c.fillStyle = col;
        c.fillRect(x0, PIANO_Y + s * bkSliceH, kw, bkSliceH + 0.5f);
      }
    }

    // Pass 3: Crisp high-contrast C1..C10 octave labels along bottom strip (baseline-aligned!)
    foreach (midi; 24 .. 133) {
      if ((midi % 12) != 0) continue;
      const float fc = midiToFreq(cast(float) midi);
      if (fc < GRAPH_MIN_FREQ || fc > GRAPH_MAX_FREQ) continue;
      const float xc = freqToGraphX(fc);
      char[8] cBuf;
      const int oct = (midi / 12) - 1;
      const int n = snprintf(cBuf.ptr, cBuf.length, "C%d", oct);
      if (n > 0) {
        const float badgeW = (oct >= 10) ? 26.0f : 20.0f;
        pathRoundedRect(c, xc - badgeW * 0.5f, PIANO_Y + PIANO_H - 14.5f, badgeW, 12.5f, 3.0f);
        c.fillStyle = (midi == activeMidi) ? RGBA(255, 208, 64, 245) : RGBA(226, 234, 248, 225);
        c.fill();
        drawTxt(cropped, dirty, scale, cBuf[0 .. n], xc, PIANO_Y + PIANO_H - 4.5f, 12.0f,
                RGBA(12, 16, 26, 255), HorizontalAlignment.center, VerticalAlignment.baseline);
      }
    }
  }

  // ===========================================================================
  // Section 2C: Seamless Right-Edge Multi-Color Gradient Stereo Peak Meter
  // ===========================================================================

  private void drawOutputMeter(ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale) {
    // Peak dB numeric readout cleanly anchored above the integrated meter bars
    const float peakHold = (_meterHoldL > _meterHoldR) ? _meterHoldL : _meterHoldR;
    const float peakDb = (peakHold > 1e-5f) ? (20.0f * log10(peakHold)) : -99.0f;
    char[16] dbBuf;
    const(char)[] dbTxt;
    if (peakDb <= -60.0f) {
      dbTxt = "-inf";
    } else {
      const int n = snprintf(dbBuf.ptr, dbBuf.length, "%+.1f", cast(double) peakDb);
      dbTxt = (n > 0) ? dbBuf[0 .. n] : "-inf";
    }
    const RGBA dbCol = (peakDb > -0.3f) ? colRedAlert : ((peakDb > -60.0f) ? colTextBright : colTextDim);
    drawTxtFit(cropped, dirty, scale, dbTxt, METER_X + METER_W * 0.5f, METER_Y + 8.0f, 32.0f, 10.0f,
               dbCol, HorizontalAlignment.center);

    // Seamless slim stereo gradient bars integrated directly over the full-bleed analyzer!
    const float barTop = METER_Y + 20.0f;
    const float barH = METER_H - 22.0f;
    drawMeterBar(c, METER_X + 5.0f, barTop, 6.0f, barH, _meterDispL, _meterHoldL);
    drawMeterBar(c, METER_X + 14.0f, barTop, 6.0f, barH, _meterDispR, _meterHoldR);
  }

  /// Smooth Blue -> Cyan -> Green -> Yellow -> Orange -> Red level meter gradient color!
  private static RGBA meterGradientColor(float norm01) pure @nogc nothrow @safe {
    // norm01: 0.0 (-60 dB) .. 1.0 (0 dB)
    static immutable float[6] stops = [0.0f, 0.35f, 0.62f, 0.82f, 0.93f, 1.0f];
    static immutable ubyte[3][6] cols = [
      [ 46, 124, 255], // -60 dB: Deep Blue
      [ 44, 212, 232], // -39 dB: Electric Cyan
      [ 64, 226, 132], // -23 dB: Emerald Green
      [255, 212,  64], // -11 dB: Luminous Yellow
      [255, 138,  48], //  -4 dB: Warm Orange
      [255,  56,  84], //   0 dB: Clip Red
    ];
    if (norm01 <= 0.0f) return RGBA(cols[0][0], cols[0][1], cols[0][2], 255);
    if (norm01 >= 1.0f) return RGBA(cols[5][0], cols[5][1], cols[5][2], 255);
    foreach (i; 0 .. 5) {
      if (norm01 >= stops[i] && norm01 <= stops[i + 1]) {
        const float t = (norm01 - stops[i]) / (stops[i + 1] - stops[i]);
        const ubyte r = cast(ubyte)(cols[i][0] + t * (cols[i + 1][0] - cols[i][0]));
        const ubyte g = cast(ubyte)(cols[i][1] + t * (cols[i + 1][1] - cols[i][1]));
        const ubyte b = cast(ubyte)(cols[i][2] + t * (cols[i + 1][2] - cols[i][2]));
        return RGBA(r, g, b, 255);
      }
    }
    return RGBA(255, 56, 84, 255);
  }

  private void drawMeterBar(ref Canvas c, float x, float y, float w, float h, float peakLin, float holdLin) {
    // Sleek seamless glass trough (zero segment gaps or lines!)
    pathRoundedRect(c, x, y, w, h, 3.0f);
    c.fillStyle = RGBA(255, 255, 255, 14);
    c.fill();

    const float db = (peakLin > 1e-5f) ? (20.0f * log10(peakLin)) : -60.0f;
    float norm = (db + 60.0f) / 60.0f;
    if (norm < 0.0f) norm = 0.0f;
    if (norm > 1.0f) norm = 1.0f;

    // Continuous seamless gradient ribbon from Blue (-60dB) -> Cyan -> Green -> Yellow -> Orange -> Red (0dB)
    const float activeH = norm * h;
    if (activeH > 0.5f) {
      enum int BANDS = 64;
      const float stepH = h / cast(float) BANDS;
      foreach (s; 0 .. BANDS) {
        const float n0 = cast(float) s / cast(float) BANDS;
        if (n0 >= norm) break;
        const float n1 = (cast(float)(s + 1) / cast(float) BANDS > norm)
          ? norm : (cast(float)(s + 1) / cast(float) BANDS);
        const float yBot = y + h - n0 * h;
        const float yTop = y + h - n1 * h;
        c.fillStyle = meterGradientColor(0.5f * (n0 + n1));
        c.fillRect(x, yTop, w, (yBot - yTop) + 0.6f); // Slight overlap eliminates any seam lines!
      }
    }

    // Crisp peak-hold hairline cap
    const float holdDb = (holdLin > 1e-5f) ? (20.0f * log10(holdLin)) : -60.0f;
    float hNorm = (holdDb + 60.0f) / 60.0f;
    if (hNorm > 0.01f) {
      if (hNorm > 1.0f) hNorm = 1.0f;
      const float hy = y + h - hNorm * h;
      c.fillStyle = (holdDb > -0.5f) ? colRedAlert : colTextBright;
      c.fillRect(x, hy, w, 2.0f);
    }
  }

  // ===========================================================================
  // Section 3: Pro-Q 4 Compact Translucent Floating Band HUD (Expandable DYN Drawer)
  // ===========================================================================

  private bool hasSelectedBandActive() const {
    return (_client !is null && _selectedBand >= 0 && _selectedBand < MAX_BANDS &&
            _client.cachedBands[_selectedBand].used);
  }

  private int hudWidth() const pure {
    return _dynDrawerOpen ? HUD_EXPANDED_W : HUD_COMPACT_W;
  }

  private int hudX() const pure {
    return GRAPH_X + (GRAPH_W - hudWidth()) / 2;
  }

  private void drawBandControlStrip(ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale) {
    if (!hasSelectedBandActive()) {
      return;
    }

    const auto cfg = _client.cachedBands[_selectedBand];
    const RGBA acc = bandColorByIndex(_selectedBand, 255);
    const bool isSolo = (_client.engine.soloBandIndex == _selectedBand);
    const bool dynActive = shapeSupportsDynamics(cfg.shape) && fabs(cfg.dynRangeDb) > 0.05f;

    const float hx = cast(float) hudX();
    const float hy = cast(float) STRIP_Y;
    const float hw = cast(float) hudWidth();
    const float hh = cast(float) HUD_H;

    // 1. Unified Cockpit Frosted Glass Surface (identical materiality to the Top Dock!)
    drawCockpitGlassSurface(c, cropped, dirty, scale, hx, hy, hw, hh, 16.0f);
    // Subtle band-color bottom accent hairline
    fillBox(c, hx + 16, hy + hh - 2, hw - 32, 1.5f, RGBA(acc.r, acc.g, acc.b, 185));

    // --- Left Block (hx+8 .. hx+202, width 194): Borderless hover-lift controls ---
    // Row 1 (y = hy+7, h=22): Power Icon | < B# > | Headphone Solo Icon | Close Icon
    drawHoverBtn(c, hx + 8, hy + 7, 24, 22, 8.0f);
    drawPowerIcon(c, hx + 20, hy + 18, cfg.enabled ? acc : colTextDim, 0.78f);

    drawHoverBtn(c, hx + 36, hy + 7, 20, 22, 8.0f);
    drawTxtFit(cropped, dirty, scale, "<", hx + 46, hy + 18, 12, 11.0f, colTextMuted, HorizontalAlignment.center);
    char[12] bLbl;
    const int bn = snprintf(bLbl.ptr, bLbl.length, "B%d", _selectedBand + 1);
    drawSoftWell(c, hx + 58, hy + 7, 44, 22, 8.0f);
    if (bn > 0) drawTxtFit(cropped, dirty, scale, bLbl[0 .. bn], hx + 80, hy + 18, 30, 11.0f, acc, HorizontalAlignment.center);
    drawHoverBtn(c, hx + 104, hy + 7, 20, 22, 8.0f);
    drawTxtFit(cropped, dirty, scale, ">", hx + 114, hy + 18, 12, 11.0f, colTextMuted, HorizontalAlignment.center);

    drawHoverBtn(c, hx + 130, hy + 7, 32, 22, 8.0f);
    drawHeadphoneIcon(c, hx + 146, hy + 18, isSolo ? colOrange : colTextMuted);

    drawHoverBtn(c, hx + 166, hy + 7, 34, 22, 8.0f);
    drawCloseIcon(c, hx + 183, hy + 18, inRect(_hoverX, _hoverY, hx + 166, hy + 7, 34, 22) ? colRedAlert : colTextMuted);

    // Row 2 (y = hy+33, h=26): < [Vector Curve Icon + Shape Name] >
    drawHoverBtn(c, hx + 8, hy + 33, 20, 26, 8.0f);
    drawTxtFit(cropped, dirty, scale, "<", hx + 18, hy + 46, 16, 11.5f, colTextMuted, HorizontalAlignment.center);

    drawSoftWell(c, hx + 30, hy + 33, 148, 26, 9.0f);
    drawFilterShapeIcon(c, hx + 37, hy + 37, 36, 18, cfg.shape, acc);
    drawTxtFit(cropped, dirty, scale, filterShapeNames[cast(int) cfg.shape], hx + 79, hy + 46, 94, 11.5f,
               colTextBright, HorizontalAlignment.left);

    drawHoverBtn(c, hx + 180, hy + 33, 20, 26, 8.0f);
    drawTxtFit(cropped, dirty, scale, ">", hx + 190, hy + 46, 16, 11.5f, colTextMuted, HorizontalAlignment.center);

    // Row 3 (y = hy+63, h=22): Borderless Slope / All-Pass Stages & Stereo Round-Robin
    drawHoverBtn(c, hx + 8, hy + 63, 94, 22, 8.0f);
    const string slopeLabel = (cfg.shape == FilterShape.allPass)
      ? allPassStageNames[cast(int) cfg.slope]
      : filterSlopeNames[cast(int) cfg.slope];
    drawTxtFit(cropped, dirty, scale, slopeLabel, hx + 55, hy + 74, 86, 10.5f,
               colTextBright, HorizontalAlignment.center);

    const RGBA stCol = bandColor(cfg.stereo, false, 255);
    drawHoverBtn(c, hx + 106, hy + 63, 94, 22, 8.0f);
    fillCircle(c, hx + 118, hy + 74, 2.5f, stCol);
    drawTxtFit(cropped, dirty, scale, stereoPlacementNames[cast(int) cfg.stereo], hx + 157, hy + 74, 72, 10.5f,
               colTextBright, HorizontalAlignment.center);

    drawVLine(c, hx + 207, hy + 14, hy + hh - 14, RGBA(200, 220, 255, 24));

    // --- Center Block (hx+214 .. hx+476): 4 Sleek Precision Dials (FREQ, GAIN, Q, DEPTH) ---
    char[24] fBuf, gBuf, qBuf, dpBuf;
    const float normFreq = (log(cfg.freq) - log(MIN_FREQ_HZ)) / (log(MAX_FREQ_HZ) - log(MIN_FREQ_HZ));
    drawRotaryDial(c, cropped, dirty, scale, hx + 244, hy + 46, 20.0f, normFreq, false, acc,
                   "FREQ", formatFreqHz(cfg.freq, fBuf), 0.0f);

    const float normGain = (cfg.gainDb - MIN_GAIN_DB) / (MAX_GAIN_DB - MIN_GAIN_DB);
    const float dynArcNorm = shapeSupportsDynamics(cfg.shape) ? (cfg.dynRangeDb / 60.0f) : 0.0f;
    const float liveDynArcNorm = (shapeSupportsDynamics(cfg.shape) && !cfg.spectralMode && _client !is null)
      ? (_client.engine.bands[_selectedBand].currentDynGainDb / 60.0f) : 0.0f;
    drawRotaryDial(c, cropped, dirty, scale, hx + 310, hy + 46, 20.0f, normGain, true,
                   shapeUsesGain(cfg.shape) ? acc : colTextDim,
                   "GAIN", formatDb(cfg.gainDb, gBuf), dynArcNorm, liveDynArcNorm);

    const float normQ = (log(cfg.q) - log(MIN_Q)) / (log(MAX_Q) - log(MIN_Q));
    drawRotaryDial(c, cropped, dirty, scale, hx + 376, hy + 46, 20.0f, normQ, false, acc,
                   "Q", formatQ(cfg.q, qBuf), 0.0f);

    const float normDepth = (cfg.depthPct + 100.0f) / 200.0f;
    int dpN;
    if (fabs(cfg.depthPct) < 0.5f) {
      dpN = snprintf(dpBuf.ptr, dpBuf.length, "0%%");
    } else if (cfg.depthPct > 0.0f) {
      dpN = snprintf(dpBuf.ptr, dpBuf.length, "FAR %.0f%%", cast(double) cfg.depthPct);
    } else {
      dpN = snprintf(dpBuf.ptr, dpBuf.length, "CLS %.0f%%", cast(double)(-cfg.depthPct));
    }
    drawRotaryDial(c, cropped, dirty, scale, hx + 442, hy + 46, 20.0f, normDepth, true,
                   fabs(cfg.depthPct) > 0.5f ? colViolet : colTextMuted,
                   "DEPTH", dpN > 0 ? dpBuf[0 .. dpN] : "0%", 0.0f);

    drawVLine(c, hx + 478, hy + 14, hy + hh - 14, RGBA(200, 220, 255, 24));

    // --- Compact Right Action Column (hx+484 .. hx+552): Borderless [DYN >] & [SPEC] ---
    const RGBA ledDim = RGBA(130, 145, 175, 78);
    drawHoverBtn(c, hx + 485, hy + 12, 66, 30, 10.0f);
    fillCircle(c, hx + 496, hy + 27, 2.5f, (_dynDrawerOpen || dynActive) ? colOrange : ledDim);
    drawTxtFit(cropped, dirty, scale, _dynDrawerOpen ? "DYN <" : "DYN >", hx + 523, hy + 27, 46, 11.0f,
               (_dynDrawerOpen || dynActive) ? colTextBright : colTextMuted, HorizontalAlignment.center);

    drawHoverBtn(c, hx + 485, hy + 48, 66, 30, 10.0f);
    fillCircle(c, hx + 496, hy + 63, 2.5f, cfg.spectralMode ? colCyan : ledDim);
    drawTxtFit(cropped, dirty, scale, "SPEC", hx + 523, hy + 63, 46, 11.0f,
               cfg.spectralMode ? colTextBright : colTextMuted, HorizontalAlignment.center);

    // --- Expandable Dynamic & Spectral Drawer (only visible when _dynDrawerOpen == true!) ---
    if (!_dynDrawerOpen) return;

    drawVLine(c, hx + 558, hy + 14, hy + hh - 14, RGBA(200, 220, 255, 24));

    const bool dynSupported = shapeSupportsDynamics(cfg.shape);
    const RGBA dynCol = cfg.spectralMode ? colCyan : colGold;

    // Top mini toggles inside drawer: borderless hover-lift + tiny LED dots!
    drawHoverBtn(c, hx + 566, hy + 6, 78, 18, 8.0f);
    fillCircle(c, hx + 575, hy + 15, 2.3f, cfg.dynAutoThresh ? colGold : ledDim);
    drawTxtFit(cropped, dirty, scale, "AUTO THR", hx + 610, hy + 15, 62, 10.0f,
               cfg.dynAutoThresh ? colTextBright : colTextMuted, HorizontalAlignment.center);

    const bool sTilt = getBoolParam(GlobalParam.spectralTilt, true);
    drawHoverBtn(c, hx + 648, hy + 6, 84, 18, 8.0f);
    fillCircle(c, hx + 657, hy + 15, 2.3f, (cfg.spectralMode && sTilt) ? colCyan : ledDim);
    drawTxtFit(cropped, dirty, scale, "TILT 3dB", hx + 694, hy + 15, 66, 10.0f,
               (cfg.spectralMode && sTilt) ? colTextBright : colTextDim, HorizontalAlignment.center);

    // Live Sidechain + GR bar inside drawer header (hx+738..hx+872)
    if (dynSupported && fabs(cfg.dynRangeDb) > 0.05f && _client !is null) {
      const float grDb = _client.engine.bands[_selectedBand].currentDynGainDb;
      fillBox(c, hx + 738, hy + 12, 132, 6, RGBA(8, 12, 22, 72));
      const float ratio = fabs(grDb) / (fabs(cfg.dynRangeDb) + 0.001f);
      const float grNorm = (ratio > 1.0f) ? 1.0f : ratio;
      if (grNorm > 0.01f) {
        fillBox(c, hx + 738, hy + 12, grNorm * 132.0f, 6, (grDb < 0.0f) ? colOrange : colMint);
      }
    }

    // 5 compact Dynamic/Spectral dials inside drawer
    char[24] drBuf, thBuf, akBuf, rlBuf, dnBuf;
    const float normDyn = (cfg.dynRangeDb + 30.0f) / 60.0f;
    drawRotaryDial(c, cropped, dirty, scale, hx + 592, hy + 54, 16.5f, normDyn, true,
                   dynSupported ? dynCol : colTextDim, "RANGE", formatDb(cfg.dynRangeDb, drBuf), 0.0f);

    const float normThr = (cfg.dynThreshDb + 60.0f) / 60.0f;
    drawRotaryDial(c, cropped, dirty, scale, hx + 654, hy + 54, 16.5f, normThr, false,
                   (dynSupported && !cfg.dynAutoThresh) ? dynCol : colTextDim,
                   "THRESH", cfg.dynAutoThresh ? "AUTO" : formatDb(cfg.dynThreshDb, thBuf), 0.0f);

    const float normAtk = (log(cfg.dynAttackMs) - log(1.0f)) / (log(250.0f) - log(1.0f));
    drawRotaryDial(c, cropped, dirty, scale, hx + 716, hy + 54, 16.5f, normAtk, false,
                   dynSupported ? dynCol : colTextDim, "ATK", formatMs(cfg.dynAttackMs, akBuf), 0.0f);

    const float normRel = (log(cfg.dynReleaseMs) - log(10.0f)) / (log(2000.0f) - log(10.0f));
    drawRotaryDial(c, cropped, dirty, scale, hx + 778, hy + 54, 16.5f, normRel, false,
                   dynSupported ? dynCol : colTextDim, "REL", formatMs(cfg.dynReleaseMs, rlBuf), 0.0f);

    const float normDen = cfg.spectralDensity / 100.0f;
    const int dnN = snprintf(dnBuf.ptr, dnBuf.length, "%.0f%%", cast(double) cfg.spectralDensity);
    drawRotaryDial(c, cropped, dirty, scale, hx + 840, hy + 54, 16.5f, normDen, false,
                   cfg.spectralMode ? colCyan : colTextDim, "DENS",
                   dnN > 0 ? dnBuf[0 .. dnN] : "50%", 0.0f);
  }

  // ===========================================================================
  // Mouse Interaction Handlers
  // ===========================================================================

  Click handleMouseClick(float x, float y, int button, bool isDoubleClick, MouseState mstate) {
    _hoverX = x;
    _hoverY = y;
    _dragMode = DragMode.none;

    // 0. Floating Frosted-Glass Dropdown / Drop-up Menu takes absolute priority when open!
    if (_openMenu != PopupMenu.none) {
      return handlePopupMenuClick(x, y);
    }

    // 1. Unified 2-Row Floating Frosted-Glass Top Dock clicks
    if (y < TOP_BAR_H) {
      // Row 1 (y = 10..34)
      if (y < 37.0f) {
        if (_client !is null) {
          if (inRect(x, y, 114, 10, 24, 24)) {
            _client.applyFactoryPreset(_client.currentPresetIdx - 1);
            selectFirstUsedBand();
            return Click.handled;
          }
          if (inRect(x, y, 140, 10, 212, 24)) {
            _openMenu = PopupMenu.preset;
            return Click.handled;
          }
          if (inRect(x, y, 354, 10, 24, 24)) {
            _client.applyFactoryPreset(_client.currentPresetIdx + 1);
            selectFirstUsedBand();
            return Click.handled;
          }
          if (inRect(x, y, 388, 10, 28, 24)) { _client.undo(); return Click.handled; }
          if (inRect(x, y, 420, 10, 28, 24)) { _client.redo(); return Click.handled; }
          if (inRect(x, y, 456, 10, 32, 24)) { _client.toggleAB(); return Click.handled; }
          if (inRect(x, y, 492, 10, 28, 24)) { _client.copyAB(); return Click.handled; }
        }
        if (inRect(x, y, 530, 10, 92, 24)) {
          _sketchMode = !_sketchMode;
          if (_sketchMode) _view3D = false;
          return Click.handled;
        }
        if (inRect(x, y, 628, 10, 82, 24)) {
          _view3D = !_view3D;
          if (_view3D) _sketchMode = false;
          return Click.handled;
        }
        if (inRect(x, y, 718, 10, 112, 24)) {
          const int cur = getIntParam(GlobalParam.characterMode, 0);
          setIntParam(GlobalParam.characterMode, (cur + 1) % 3);
          return Click.handled;
        }
        if (inRect(x, y, 838, 10, 106, 24)) {
          const int cur = getIntParam(GlobalParam.displayRange, DisplayRange.r12);
          setIntParam(GlobalParam.displayRange, (cur + 1) % 4);
          return Click.handled;
        }
        if (inRect(x, y, 952, 10, 110, 24)) {
          setBoolParam(GlobalParam.bypass, !getBoolParam(GlobalParam.bypass, false));
          return Click.handled;
        }
        return Click.handled;
      }

      // Row 2 (y = 40..64)
      const float py2 = 40.0f;
      if (inRect(x, y, 16, py2, 106, 24)) {
        const int cur = getIntParam(GlobalParam.analyzerMode, AnalyzerMode.prePost);
        setIntParam(GlobalParam.analyzerMode, (cur + 1) % 4);
        return Click.handled;
      }
      if (inRect(x, y, 128, py2, 30, 24)) {
        setBoolParam(GlobalParam.analyzerFreeze, !getBoolParam(GlobalParam.analyzerFreeze, false));
        return Click.handled;
      }
      if (inRect(x, y, 164, py2, 102, 24)) {
        const int cur = getIntParam(GlobalParam.analyzerTilt, AnalyzerTilt.t45);
        setIntParam(GlobalParam.analyzerTilt, (cur + 1) % 4);
        return Click.handled;
      }
      if (inRect(x, y, 272, py2, 140, 24)) {
        const int cur = getIntParam(GlobalParam.processMode, 0);
        setIntParam(GlobalParam.processMode, (cur + 1) % 3);
        return Click.handled;
      }
      if (inRect(x, y, 418, py2, 36, 24)) {
        setBoolParam(GlobalParam.showPiano, !getBoolParam(GlobalParam.showPiano, true));
        return Click.handled;
      }
      if (inRect(x, y, 460, py2, 96, 24)) {
        setBoolParam(GlobalParam.autoGain, !getBoolParam(GlobalParam.autoGain, false));
        return Click.handled;
      }
      if (inRect(x, y, 562, py2, 98, 24)) {
        if (isDoubleClick) { setFloatParam(GlobalParam.gainScale, 100.0f); return Click.handled; }
        _dragMode = DragMode.dialParam;
        _dragParamIdx = GlobalParam.gainScale;
        _dragStartNorm = getNormParam(GlobalParam.gainScale);
        _dragStartY = y;
        return Click.startDrag;
      }
      if (inRect(x, y, 666, py2, 30, 24)) {
        setBoolParam(GlobalParam.phaseInvert, !getBoolParam(GlobalParam.phaseInvert, false));
        return Click.handled;
      }
      if (inRect(x, y, 702, py2, 130, 24)) {
        if (isDoubleClick) { setFloatParam(GlobalParam.outputGain, 0.0f); return Click.handled; }
        _dragMode = DragMode.dialParam;
        _dragParamIdx = GlobalParam.outputGain;
        _dragStartNorm = getNormParam(GlobalParam.outputGain);
        _dragStartY = y;
        return Click.startDrag;
      }
      if (inRect(x, y, 838, py2, 76, 24)) {
        _showPhase = !_showPhase;
        return Click.handled;
      }
      return Click.handled;
    }

    // 2. Compact Floating Band HUD takes priority over graph clicks when visible!
    if (hasSelectedBandActive() && inRect(x, y, hudX(), STRIP_Y, hudWidth(), HUD_H)) {
      return handleBandStripClick(x, y, isDoubleClick);
    }

    // 3. Interactive Bottom Piano Roll click -> snap selected band freq to musical note!
    if (getBoolParam(GlobalParam.showPiano, true) && inRect(x, y, GRAPH_X, PIANO_Y, GRAPH_W, PIANO_H)) {
      if (hasSelectedBandActive()) {
        const float rawF = graphXToFreq(x);
        const float snappedMidi = round(freqToMidi(rawF));
        const float snappedFreq = midiToFreq(snappedMidi);
        setFloatParam(bandParamIdx(_selectedBand, BandParam.freq), snappedFreq);
      }
      return Click.handled;
    }

    // 4. Main EQ Graph interactions
    if (inRect(x, y, GRAPH_X, GRAPH_Y, GRAPH_W, GRAPH_H)) {
      if (_sketchMode && button == MouseButton.left) {
        _isSketching = true;
        _sketchCount = 0;
        addSketchPoint(graphXToFreq(x), graphYToGain(y));
        _dragMode = DragMode.sketch;
        return Click.startDrag;
      }

      const int hit = hitTestBandNode(x, y);
      if (hit >= 0) {
        _selectedBand = hit;
        if (button == MouseButton.right && _client !is null) {
          _client.deleteBand(hit);
          selectFirstUsedBand();
          return Click.handled;
        }
        if (isDoubleClick) {
          const bool curEn = getBoolParam(bandParamIdx(hit, BandParam.enabled), true);
          setBoolParam(bandParamIdx(hit, BandParam.enabled), !curEn);
          return Click.handled;
        }
        if (_client !is null) _client.pushUndoSnapshot();
        _dragMode = DragMode.bandNode;
        _dragStartX = x;
        _dragStartY = y;
        return Click.startDrag;
      }

      // Double-click empty graph creates a new band!
      if (isDoubleClick && button == MouseButton.left && _client !is null) {
        const float f = graphXToFreq(x);
        const float g = graphYToGain(y);
        const int newIdx = _client.createBandAt(f, g);
        if (newIdx >= 0) {
          _selectedBand = newIdx;
          _dragMode = DragMode.bandNode;
          return Click.startDrag;
        }
      }

      // Single-click empty graph dismisses floating HUD so user can inspect full-screen graph!
      if (button == MouseButton.left && !isDoubleClick) {
        _selectedBand = -1;
      }
      return Click.handled;
    }

    return Click.unhandled;
  }

  private Click handleBandStripClick(float x, float y, bool isDoubleClick) {
    if (!hasSelectedBandActive()) return Click.unhandled;

    const int b = _selectedBand;
    const float hx = cast(float) hudX();
    const float hy = cast(float) STRIP_Y;

    // Row 1: Power | < B# > | Solo Headphone | Close X
    if (inRect(x, y, hx + 8, hy + 7, 24, 22)) {
      const bool en = getBoolParam(bandParamIdx(b, BandParam.enabled), true);
      setBoolParam(bandParamIdx(b, BandParam.enabled), !en);
      return Click.handled;
    }
    if (inRect(x, y, hx + 36, hy + 7, 20, 22)) { cycleSelectedBand(-1); return Click.handled; }
    if (inRect(x, y, hx + 104, hy + 7, 20, 22)) { cycleSelectedBand(1); return Click.handled; }
    if (inRect(x, y, hx + 130, hy + 7, 32, 22)) {
      if (_client !is null) {
        _client.setBandSolo(_client.engine.soloBandIndex == b ? -1 : b);
      }
      return Click.handled;
    }
    if (inRect(x, y, hx + 166, hy + 7, 34, 22)) {
      if (_client !is null) {
        _client.deleteBand(b);
        selectFirstUsedBand();
      }
      return Click.handled;
    }

    // Row 2: Vector-Icon Filter Shape Selector (< prev | click center for drop-up menu | > next)
    if (inRect(x, y, hx + 8, hy + 33, 20, 26)) {
      const int cur = getIntParam(bandParamIdx(b, BandParam.shape), 0);
      setIntParam(bandParamIdx(b, BandParam.shape), (cur + NUM_FILTER_SHAPES - 1) % NUM_FILTER_SHAPES);
      return Click.handled;
    }
    if (inRect(x, y, hx + 30, hy + 33, 148, 26)) {
      _openMenu = PopupMenu.shape;
      return Click.handled;
    }
    if (inRect(x, y, hx + 180, hy + 33, 20, 26)) {
      const int cur = getIntParam(bandParamIdx(b, BandParam.shape), 0);
      setIntParam(bandParamIdx(b, BandParam.shape), (cur + 1) % NUM_FILTER_SHAPES);
      return Click.handled;
    }

    // Row 3: Slope & Stereo Drop-up Menus
    if (inRect(x, y, hx + 8, hy + 63, 94, 22)) {
      _openMenu = PopupMenu.slope;
      return Click.handled;
    }
    if (inRect(x, y, hx + 106, hy + 63, 94, 22)) {
      _openMenu = PopupMenu.stereo;
      return Click.handled;
    }

    // Right Compact Column: [DYN >] Drawer Toggle & [SPEC] Toggle
    if (inRect(x, y, hx + 485, hy + 12, 66, 30)) {
      _dynDrawerOpen = !_dynDrawerOpen;
      return Click.handled;
    }
    if (inRect(x, y, hx + 485, hy + 48, 66, 30)) {
      const bool cur = getBoolParam(bandParamIdx(b, BandParam.spectralMode), false);
      setBoolParam(bandParamIdx(b, BandParam.spectralMode), !cur);
      if (!cur && fabs(getFloatParam(bandParamIdx(b, BandParam.dynRange), 0.0f)) < 0.1f) {
        setFloatParam(bandParamIdx(b, BandParam.dynRange), -6.0f);
      }
      return Click.handled;
    }

    // Main 4 Rotary Dials: FREQ, GAIN, Q, DEPTH
    struct DialHit { float cx, cy, r; int paramIdx; float defaultVal; }
    DialHit[4] mainDials = [
      DialHit(hx + 244, hy + 46, 26, bandParamIdx(b, BandParam.freq), 1000.0f),
      DialHit(hx + 310, hy + 46, 26, bandParamIdx(b, BandParam.gain), 0.0f),
      DialHit(hx + 376, hy + 46, 26, bandParamIdx(b, BandParam.q), 1.0f),
      DialHit(hx + 442, hy + 46, 26, bandParamIdx(b, BandParam.depth), 0.0f),
    ];
    foreach (d; mainDials) {
      const float dx = x - d.cx;
      const float dy = y - d.cy;
      if (dx * dx + dy * dy <= d.r * d.r) {
        if (isDoubleClick) { setFloatParam(d.paramIdx, d.defaultVal); return Click.handled; }
        _dragMode = DragMode.dialParam;
        _dragParamIdx = d.paramIdx;
        _dragStartNorm = getNormParam(d.paramIdx);
        _dragStartY = y;
        return Click.startDrag;
      }
    }

    // Expanded Dynamic & Spectral Drawer interactions
    if (_dynDrawerOpen) {
      if (inRect(x, y, hx + 566, hy + 6, 78, 18)) {
        const bool cur = getBoolParam(bandParamIdx(b, BandParam.dynAutoThresh), true);
        setBoolParam(bandParamIdx(b, BandParam.dynAutoThresh), !cur);
        return Click.handled;
      }
      if (inRect(x, y, hx + 648, hy + 6, 84, 18)) {
        setBoolParam(GlobalParam.spectralTilt, !getBoolParam(GlobalParam.spectralTilt, true));
        return Click.handled;
      }

      DialHit[5] dynDials = [
        DialHit(hx + 592, hy + 54, 22, bandParamIdx(b, BandParam.dynRange), 0.0f),
        DialHit(hx + 654, hy + 54, 22, bandParamIdx(b, BandParam.dynThreshold), -24.0f),
        DialHit(hx + 716, hy + 54, 22, bandParamIdx(b, BandParam.dynAttack), 15.0f),
        DialHit(hx + 778, hy + 54, 22, bandParamIdx(b, BandParam.dynRelease), 120.0f),
        DialHit(hx + 840, hy + 54, 22, bandParamIdx(b, BandParam.spectralDensity), 50.0f),
      ];
      foreach (d; dynDials) {
        const float dx = x - d.cx;
        const float dy = y - d.cy;
        if (dx * dx + dy * dy <= d.r * d.r) {
          if (isDoubleClick) { setFloatParam(d.paramIdx, d.defaultVal); return Click.handled; }
          if (d.paramIdx == bandParamIdx(b, BandParam.dynThreshold)) {
            setBoolParam(bandParamIdx(b, BandParam.dynAutoThresh), false);
          }
          _dragMode = DragMode.dialParam;
          _dragParamIdx = d.paramIdx;
          _dragStartNorm = getNormParam(d.paramIdx);
          _dragStartY = y;
          return Click.startDrag;
        }
      }
    }

    return Click.handled;
  }

  void handleMouseMove(float x, float y, float dx, float dy, MouseState mstate) {
    _hoverX = x;
    _hoverY = y;
    _hoverBand = inRect(x, y, GRAPH_X, GRAPH_Y, GRAPH_W, GRAPH_H) ? hitTestBandNode(x, y) : -1;
  }

  void handleMouseDrag(float x, float y, float dx, float dy, MouseState mstate) {
    _hoverX = x;
    _hoverY = y;

    if (_dragMode == DragMode.sketch && _isSketching) {
      if (inRect(x, y, GRAPH_X, GRAPH_Y, GRAPH_W, GRAPH_H)) {
        addSketchPoint(graphXToFreq(x), graphYToGain(y));
      }
      return;
    }

    if (_dragMode == DragMode.bandNode && _selectedBand >= 0 && _selectedBand < MAX_BANDS) {
      if (_view3D && mstate.shiftPressed) {
        // Shift+drag vertically in 3D view pushes/pulls band Depth (Close <-> Far)!
        const int dIdx = bandParamIdx(_selectedBand, BandParam.depth);
        const double curN = getNormParam(dIdx);
        setNormParam(dIdx, curN - cast(double) dy * 0.005);
      } else if (mstate.altPressed) {
        // Alt+drag adjusts Q smoothly
        const int qIdx = bandParamIdx(_selectedBand, BandParam.q);
        const double curN = getNormParam(qIdx);
        setNormParam(qIdx, curN - cast(double) dy * 0.005);
      } else {
        const float newFreq = graphXToFreq(x);
        const float newGain = graphYToGain(y);
        setFloatParam(bandParamIdx(_selectedBand, BandParam.freq), newFreq);
        setFloatParam(bandParamIdx(_selectedBand, BandParam.gain), newGain);
      }
      return;
    }

    if (_dragMode == DragMode.dialParam && _dragParamIdx >= 0) {
      const double sens = mstate.shiftPressed ? 0.0012 : 0.0045;
      const double newN = _dragStartNorm + cast(double)(_dragStartY - y) * sens;
      setNormParam(_dragParamIdx, newN);
    }
  }

  void handleStopDrag() {
    if (_dragMode == DragMode.sketch && _isSketching) {
      _isSketching = false;
      if (_client !is null && _sketchCount >= 2) {
        const int firstBand = _client.commitSketch(_sketchPts[0 .. _sketchCount]);
        if (firstBand >= 0) _selectedBand = firstBand;
      }
      _sketchCount = 0;
      _sketchMode = false;
    }
    _dragMode = DragMode.none;
  }

  void handleMouseExit() {
    _hoverX = -100.0f;
    _hoverY = -100.0f;
    _hoverBand = -1;
  }

  bool handleMouseWheel(float x, float y, int wheelDeltaY, MouseState mstate) {
    if (wheelDeltaY == 0) return false;
    if (inRect(x, y, GRAPH_X, GRAPH_Y, GRAPH_W, GRAPH_H)) {
      const int target = (hitTestBandNode(x, y) >= 0) ? hitTestBandNode(x, y) : _selectedBand;
      if (target >= 0 && target < MAX_BANDS && _client !is null && _client.cachedBands[target].used) {
        if (_view3D) {
          // Scroll in 3D view smoothly pushes/pulls Depth (Close <-> Far)!
          const int dIdx = bandParamIdx(target, BandParam.depth);
          const double curN = getNormParam(dIdx);
          setNormParam(dIdx, curN + cast(double) wheelDeltaY * 0.04);
        } else {
          const int qIdx = bandParamIdx(target, BandParam.q);
          const double curN = getNormParam(qIdx);
          setNormParam(qIdx, curN + cast(double) wheelDeltaY * 0.03);
        }
        return true;
      }
    }
    return false;
  }

  // ===========================================================================
  // Helpers: Band Hit-Testing, Sketch Buffer, Drawing Primitives
  // ===========================================================================

  private int hitTestBandNode(float x, float y) const {
    if (_client is null) return -1;
    int best = -1;
    float bestDist2 = 18.0f * 18.0f;
    const float maxDb = currentMaxDb();
    foreach (b; 0 .. MAX_BANDS) {
      const auto cfg = _client.cachedBands[b];
      if (!cfg.used) continue;
      float nx, ny;
      if (_view3D) {
        const float normF = (log(cfg.freq) - log(GRAPH_MIN_FREQ)) / (log(GRAPH_MAX_FREQ) - log(GRAPH_MIN_FREQ));
        const float staticG = shapeUsesGain(cfg.shape) ? cfg.gainDb : 0.0f;
        float normG = staticG / maxDb;
        if (normG < -1.0f) normG = -1.0f;
        if (normG > 1.0f) normG = 1.0f;
        const float nz = (cfg.depthPct + 100.0f) / 200.0f;
        float pScale;
        const vec2f pt = project3D(normF, normG, nz, pScale);
        nx = pt.x;
        ny = pt.y;
      } else {
        nx = freqToGraphX(cfg.freq);
        ny = gainToGraphY(shapeUsesGain(cfg.shape) ? cfg.gainDb : 0.0f);
      }
      const float d2 = (x - nx) * (x - nx) + (y - ny) * (y - ny);
      if (d2 < bestDist2) {
        bestDist2 = d2;
        best = b;
      }
    }
    return best;
  }

  private void addSketchPoint(float freqHz, float gainDb) {
    if (_sketchCount < MAX_SKETCH_PTS) {
      _sketchPts[_sketchCount++] = SketchPoint(freqHz, gainDb);
    }
  }

  private void selectFirstUsedBand() {
    if (_client is null) { _selectedBand = -1; return; }
    _client.syncConfigsFromParams();
    foreach (b; 0 .. MAX_BANDS) {
      if (_client.cachedBands[b].used) {
        _selectedBand = b;
        return;
      }
    }
    _selectedBand = -1;
  }

  private void cycleSelectedBand(int dir) {
    if (_client is null) return;
    foreach (step; 1 .. MAX_BANDS + 1) {
      const int idx = (_selectedBand + dir * step + MAX_BANDS * 4) % MAX_BANDS;
      if (_client.cachedBands[idx].used) {
        _selectedBand = idx;
        return;
      }
    }
  }

  /// Draws an SVG-like crisp vector curve icon for each of the 9 Pro-Q 4 filter shapes!
  private void drawFilterShapeIcon(
      ref Canvas c, float x, float y, float w, float h, FilterShape shape, RGBA col) const {
    const float midY = y + h * 0.55f;
    // Subtle 0 dB center hairline
    drawHLine(c, x, x + w, midY, RGBA(80, 94, 124, 130));

    enum int N = 24;
    float[N] px;
    float[N] py;
    foreach (i; 0 .. N) {
      const float t = cast(float) i / cast(float)(N - 1); // 0..1
      px[i] = x + t * w;
      float v = 0.0f; // -1 (down) .. +1 (up)
      final switch (shape) {
        case FilterShape.bell: {
          const float d = (t - 0.5f) * 4.5f;
          v = exp(-d * d);
          break;
        }
        case FilterShape.lowShelf: {
          const float d = (t - 0.45f) * 8.0f;
          v = 0.85f / (1.0f + exp(d));
          break;
        }
        case FilterShape.highShelf: {
          const float d = (0.55f - t) * 8.0f;
          v = 0.85f / (1.0f + exp(d));
          break;
        }
        case FilterShape.lowCut: {
          if (t < 0.42f) v = -1.0f * (1.0f - t / 0.42f) * (1.0f - t / 0.42f);
          else v = 0.0f;
          break;
        }
        case FilterShape.highCut: {
          if (t > 0.58f) {
            const float u = (t - 0.58f) / 0.42f;
            v = -1.0f * u * u;
          } else v = 0.0f;
          break;
        }
        case FilterShape.notch: {
          const float d = (t - 0.5f) * 7.0f;
          v = -exp(-d * d);
          break;
        }
        case FilterShape.bandPass: {
          const float d = (t - 0.5f) * 4.5f;
          v = -0.85f + 1.65f * exp(-d * d);
          break;
        }
        case FilterShape.tiltShelf: {
          const float d = (t - 0.5f) * 6.0f;
          v = 0.75f * (2.0f / (1.0f + exp(-d)) - 1.0f);
          break;
        }
        case FilterShape.flatTilt: {
          v = (t - 0.5f) * 1.4f;
          break;
        }
        case FilterShape.allPass: {
          // Disperser / All-Pass phase rotation S-curve icon
          const float d = (t - 0.5f) * 8.0f;
          v = -0.85f * (2.0f / (1.0f + exp(-d)) - 1.0f);
          break;
        }
      }
      py[i] = midY - v * (h * 0.44f);
    }

    // Soft tinted fill under the icon curve
    c.beginPath();
    c.moveTo(px[0], midY);
    foreach (i; 0 .. N) c.lineTo(px[i], py[i]);
    c.lineTo(px[N - 1], midY);
    c.closePath();
    c.fillStyle = RGBA(col.r, col.g, col.b, 55);
    c.fill();

    // Crisp vector stroke
    foreach (i; 1 .. N) {
      drawThickLine(c, px[i - 1], py[i - 1], px[i], py[i], 2.0f, col);
    }
  }

  private void drawRotaryDial(
      ref Canvas c,
      ImageRef!RGBA cropped,
      box2i dirty,
      float scale,
      float cx,
      float cy,
      float r,
      float normVal,
      bool bipolar,
      RGBA accent,
      string label,
      const(char)[] valueText,
      float outerDynArc,
      float liveDynArc = 0.0f) {
    float nv = normVal;
    if (nv < 0.0f) nv = 0.0f;
    if (nv > 1.0f) nv = 1.0f;

    const float startAng = 0.75f * PI_F;
    const float sweepAng = 1.50f * PI_F;
    const float valAng = startAng + nv * sweepAng;

    const float sc = (_renderScale > 0.0f) ? _renderScale : 1.0f;
    cx = snapToScale(cx, sc);
    cy = snapToScale(cy, sc);

    // Dial interior disc (translucent smoked glass so frosted backdrop shows through!)
    fillCircle(c, cx, cy, r - 4.0f, RGBA(12, 16, 26, 125));
    strokeCircle(c, cx, cy, r - 4.0f, RGBA(210, 228, 255, 85), physBorder(sc));

    // Background arc track
    drawArc(c, cx, cy, r, startAng, startAng + sweepAng, colBorderDim, 3.0f);

    // Active value arc
    if (bipolar) {
      const float midAng = startAng + 0.5f * sweepAng;
      if (valAng >= midAng) drawArc(c, cx, cy, r, midAng, valAng, accent, 3.2f);
      else drawArc(c, cx, cy, r, valAng, midAng, accent, 3.2f);
    } else {
      if (nv > 0.005f) drawArc(c, cx, cy, r, startAng, valAng, accent, 3.2f);
    }

    // Pro-Q 4 Outer Dynamic Range Ring around GAIN dial (guide rail + live bouncing arc!)
    if (fabs(outerDynArc) > 0.005f) {
      float endDyn = valAng + outerDynArc * sweepAng;
      if (endDyn < startAng) endDyn = startAng;
      if (endDyn > startAng + sweepAng) endDyn = startAng + sweepAng;
      if (endDyn >= valAng) drawArc(c, cx, cy, r + 4.5f, valAng, endDyn, RGBA(56, 216, 255, 95), 2.2f);
      else drawArc(c, cx, cy, r + 4.5f, endDyn, valAng, RGBA(255, 148, 56, 95), 2.2f);
    }
    if (fabs(liveDynArc) > 0.002f) {
      float endLive = valAng + liveDynArc * sweepAng;
      if (endLive < startAng) endLive = startAng;
      if (endLive > startAng + sweepAng) endLive = startAng + sweepAng;
      const RGBA liveCol = (liveDynArc < 0.0f) ? colOrange : colCyan;
      if (endLive >= valAng) drawArc(c, cx, cy, r + 4.5f, valAng, endLive, liveCol, 3.2f);
      else drawArc(c, cx, cy, r + 4.5f, endLive, valAng, liveCol, 3.2f);
    }

    // Pointer tick
    const float px0 = cx + cos(valAng) * (r * 0.35f);
    const float py0 = cy + sin(valAng) * (r * 0.35f);
    const float px1 = cx + cos(valAng) * (r - 5.0f);
    const float py1 = cy + sin(valAng) * (r - 5.0f);
    drawThickLine(c, px0, py0, px1, py1, 2.0f, colTextBright);

    // Label above & value readout below — baseline-aligned so FREQ / GAIN / Q / DEPTH
    // sit on a razor-sharp horizontal line regardless of glyph ascenders/descenders!
    drawTxt(cropped, dirty, scale, label, cx, cy - r - 7.0f, 11.5f, colTextMuted,
            HorizontalAlignment.center, VerticalAlignment.baseline);
    drawTxt(cropped, dirty, scale, valueText, cx, cy + r + 15.0f, 12.0f, colTextBright,
            HorizontalAlignment.center, VerticalAlignment.baseline);
  }

  private static float snapF(float v) pure @nogc nothrow @safe {
    return (v >= 0.0f) ? cast(float) cast(int)(v + 0.5f)
                       : -cast(float) cast(int)(-v + 0.5f);
  }

  private static float snapToScale(float v, float scale) pure @nogc nothrow @safe {
    return (scale > 0.0f) ? (snapF(v * scale) / scale) : snapF(v);
  }

  private static float physBorder(float scale) pure @nogc nothrow @safe {
    const float bPx = (scale >= 1.8f) ? 2.0f : 1.0f;
    return (scale > 0.0f) ? (bPx / scale) : 1.0f;
  }

  private static void drawThickLine(ref Canvas c, float x0, float y0, float x1, float y1, float w, RGBA col) {
    const float dx = x1 - x0;
    const float dy = y1 - y0;
    const float len = sqrt(dx * dx + dy * dy);
    if (len < 1e-4f) return;
    const float nx = (-dy / len) * (w * 0.5f);
    const float ny = (dx / len) * (w * 0.5f);
    c.beginPath();
    c.moveTo(x0 + nx, y0 + ny);
    c.lineTo(x1 + nx, y1 + ny);
    c.lineTo(x1 - nx, y1 - ny);
    c.lineTo(x0 - nx, y0 - ny);
    c.closePath();
    c.fillStyle = col;
    c.fill();
  }

  private static void drawArc(ref Canvas c, float cx, float cy, float r, float a0, float a1, RGBA col, float w) {
    if (a1 <= a0 + 0.001f) return;
    enum int SEGS = 32;
    const float rIn = r - w * 0.5f;
    const float rOut = r + w * 0.5f;
    c.beginPath();
    foreach (i; 0 .. SEGS + 1) {
      const float a = a0 + (a1 - a0) * (cast(float) i / cast(float) SEGS);
      const float px = cx + cos(a) * rOut;
      const float py = cy + sin(a) * rOut;
      if (i == 0) c.moveTo(px, py);
      else c.lineTo(px, py);
    }
    for (int i = SEGS; i >= 0; --i) {
      const float a = a0 + (a1 - a0) * (cast(float) i / cast(float) SEGS);
      c.lineTo(cx + cos(a) * rIn, cy + sin(a) * rIn);
    }
    c.closePath();
    c.fillStyle = col;
    c.fill();
  }

  private void fillBox(ref Canvas c, float x, float y, float w, float h, RGBA col) const {
    const float sc = (_renderScale > 0.0f) ? _renderScale : 1.0f;
    const float x0 = snapToScale(x, sc);
    const float y0 = snapToScale(y, sc);
    const float x1 = snapToScale(x + w, sc);
    const float y1 = snapToScale(y + h, sc);
    if (x1 <= x0 || y1 <= y0) return;
    c.fillStyle = col;
    c.fillRect(x0, y0, x1 - x0, y1 - y0);
  }

  /// Fast @nogc 2-pass separable box blur directly on the framebuffer region behind the
  /// floating HUD to produce authentic frosted-glass / macOS vibrancy translucency!
  private static void applyFrostedGlassBlur(
      ImageRef!RGBA cropped, box2i dirty, float scale,
      float lx, float ly, float lw, float lh) {
    int x0 = cast(int)(lx * scale) - dirty.min.x;
    int y0 = cast(int)(ly * scale) - dirty.min.y;
    int x1 = cast(int)((lx + lw) * scale) - dirty.min.x;
    int y1 = cast(int)((ly + lh) * scale) - dirty.min.y;

    if (x0 < 0) x0 = 0;
    if (y0 < 0) y0 = 0;
    if (x1 > cropped.w) x1 = cropped.w;
    if (y1 > cropped.h) y1 = cropped.h;
    const int w = x1 - x0;
    const int h = y1 - y0;
    if (w <= 4 || h <= 4) return;

    const int rad = (scale >= 1.5f) ? 6 : 4;
    enum int MAX_DIM = 2048;
    if (w > MAX_DIM || h > MAX_DIM) return;

    // 2 iterations of separable horizontal + vertical box blur ≈ smooth Gaussian frosted glass!
    RGBA[MAX_DIM] lineBuf;
    foreach (pass; 0 .. 2) {
      // Horizontal pass
      foreach (y; y0 .. y1) {
        auto row = cropped.scanline(y);
        int sumR = 0, sumG = 0, sumB = 0;
        const int span = rad * 2 + 1;
        // Prime sliding window
        foreach (k; -rad .. rad + 1) {
          int sx = x0 + k;
          if (sx < x0) sx = x0;
          if (sx >= x1) sx = x1 - 1;
          sumR += row[sx].r;
          sumG += row[sx].g;
          sumB += row[sx].b;
        }
        foreach (i; 0 .. w) {
          lineBuf[i] = RGBA(
            cast(ubyte)(sumR / span),
            cast(ubyte)(sumG / span),
            cast(ubyte)(sumB / span),
            255);
          int outX = x0 + i - rad;
          int inX  = x0 + i + rad + 1;
          if (outX < x0) outX = x0;
          if (inX >= x1) inX = x1 - 1;
          sumR += cast(int) row[inX].r - cast(int) row[outX].r;
          sumG += cast(int) row[inX].g - cast(int) row[outX].g;
          sumB += cast(int) row[inX].b - cast(int) row[outX].b;
        }
        row[x0 .. x1] = lineBuf[0 .. w];
      }

      // Vertical pass
      foreach (x; x0 .. x1) {
        int sumR = 0, sumG = 0, sumB = 0;
        const int span = rad * 2 + 1;
        foreach (k; -rad .. rad + 1) {
          int sy = y0 + k;
          if (sy < y0) sy = y0;
          if (sy >= y1) sy = y1 - 1;
          const RGBA p = cropped.scanline(sy)[x];
          sumR += p.r;
          sumG += p.g;
          sumB += p.b;
        }
        foreach (i; 0 .. h) {
          lineBuf[i] = RGBA(
            cast(ubyte)(sumR / span),
            cast(ubyte)(sumG / span),
            cast(ubyte)(sumB / span),
            255);
          int outY = y0 + i - rad;
          int inY  = y0 + i + rad + 1;
          if (outY < y0) outY = y0;
          if (inY >= y1) inY = y1 - 1;
          const RGBA pIn  = cropped.scanline(inY)[x];
          const RGBA pOut = cropped.scanline(outY)[x];
          sumR += cast(int) pIn.r - cast(int) pOut.r;
          sumG += cast(int) pIn.g - cast(int) pOut.g;
          sumB += cast(int) pIn.b - cast(int) pOut.b;
        }
        foreach (i; 0 .. h) {
          cropped.scanline(y0 + i)[x] = lineBuf[i];
        }
      }
    }
  }

  /// Builds a smooth rounded-rectangle path on `Canvas`.
  private static void pathRoundedRect(ref Canvas c, float x, float y, float w, float h, float r) {
    float rad = r;
    if (rad > w * 0.5f) rad = w * 0.5f;
    if (rad > h * 0.5f) rad = h * 0.5f;
    if (rad < 0.5f) {
      c.beginPath();
      c.moveTo(x, y);
      c.lineTo(x + w, y);
      c.lineTo(x + w, y + h);
      c.lineTo(x, y + h);
      c.closePath();
      return;
    }

    enum int C_SEGS = 6;
    c.beginPath();
    // Top-right corner
    foreach (i; 0 .. C_SEGS + 1) {
      const float a = -0.5f * PI_F + (0.5f * PI_F) * (cast(float) i / cast(float) C_SEGS);
      const float px = (x + w - rad) + cos(a) * rad;
      const float py = (y + rad) + sin(a) * rad;
      if (i == 0) c.moveTo(px, py);
      else c.lineTo(px, py);
    }
    // Bottom-right corner
    foreach (i; 0 .. C_SEGS + 1) {
      const float a = (0.5f * PI_F) * (cast(float) i / cast(float) C_SEGS);
      c.lineTo((x + w - rad) + cos(a) * rad, (y + h - rad) + sin(a) * rad);
    }
    // Bottom-left corner
    foreach (i; 0 .. C_SEGS + 1) {
      const float a = 0.5f * PI_F + (0.5f * PI_F) * (cast(float) i / cast(float) C_SEGS);
      c.lineTo((x + rad) + cos(a) * rad, (y + h - rad) + sin(a) * rad);
    }
    // Top-left corner
    foreach (i; 0 .. C_SEGS + 1) {
      const float a = PI_F + (0.5f * PI_F) * (cast(float) i / cast(float) C_SEGS);
      c.lineTo((x + rad) + cos(a) * rad, (y + rad) + sin(a) * rad);
    }
    c.closePath();
  }

  /// Rounded pill button with crisp 1px rounded border.
  private void drawRoundedPill(ref Canvas c, float x, float y, float w, float h, float r, RGBA fill, RGBA border) const {
    const float sc = (_renderScale > 0.0f) ? _renderScale : 1.0f;
    const float bw = physBorder(sc);
    // Outer rounded border shape
    pathRoundedRect(c, x, y, w, h, r);
    c.fillStyle = border;
    c.fill();
    // Inner fill shape inset by 1 physical pixel (punch out border with seamless colBgRoot, then apply translucent fill!)
    if (w > 2.0f * bw && h > 2.0f * bw) {
      const float ir = (r - bw > 0.5f) ? (r - bw) : 0.5f;
      pathRoundedRect(c, x + bw, y + bw, w - 2.0f * bw, h - 2.0f * bw, ir);
      c.fillStyle = colBgRoot;
      c.fill();
      if (fill.a > 0) {
        pathRoundedRect(c, x + bw, y + bw, w - 2.0f * bw, h - 2.0f * bw, ir);
        c.fillStyle = fill;
        c.fill();
      }
    }
  }

  /// Translucent rounded dark-glass HUD panel (no opaque under-fill so frosted backdrop shows through!).
  private void drawGlassPanel(ref Canvas c, float x, float y, float w, float h, RGBA fill, RGBA border, float r = 8.0f) const {
    const float sc = (_renderScale > 0.0f) ? _renderScale : 1.0f;
    const float bw = physBorder(sc);
    const float rad = (h >= 80.0f) ? 14.0f : ((h <= 24.0f) ? 6.0f : r);
    // Soft translucent glass interior
    pathRoundedRect(c, x + bw, y + bw, w - 2.0f * bw, h - 2.0f * bw, (rad - bw > 0.5f) ? (rad - bw) : 0.5f);
    c.fillStyle = fill;
    c.fill();
    // Crisp rounded hairline rim (drawn as 4-arc thin perimeter via outer-minus-inner approximation)
    // Top, bottom, left, right straight edges + 4 rounded corner arcs
    const float rClamp = (rad > h * 0.5f) ? (h * 0.5f) : ((rad > w * 0.5f) ? (w * 0.5f) : rad);
    c.fillStyle = border;
    c.fillRect(x + rClamp, y, w - 2.0f * rClamp, bw);
    c.fillRect(x + rClamp, y + h - bw, w - 2.0f * rClamp, bw);
    c.fillRect(x, y + rClamp, bw, h - 2.0f * rClamp);
    c.fillRect(x + w - bw, y + rClamp, bw, h - 2.0f * rClamp);
    drawArc(c, x + w - rClamp, y + rClamp, rClamp - bw * 0.5f, -0.5f * PI_F, 0.0f, border, bw);
    drawArc(c, x + w - rClamp, y + h - rClamp, rClamp - bw * 0.5f, 0.0f, 0.5f * PI_F, border, bw);
    drawArc(c, x + rClamp, y + h - rClamp, rClamp - bw * 0.5f, 0.5f * PI_F, PI_F, border, bw);
    drawArc(c, x + rClamp, y + rClamp, rClamp - bw * 0.5f, PI_F, 1.5f * PI_F, border, bw);
  }

  /// Vector Undo / Redo curved arrow icon.
  private static void drawUndoRedoIcon(ref Canvas c, float cx, float cy, bool isRedo, RGBA col) {
    if (!isRedo) {
      drawArc(c, cx + 1.0f, cy + 1.5f, 5.5f, -0.85f * PI_F, 0.25f * PI_F, col, 1.7f);
      // Left arrowhead
      c.beginPath();
      c.moveTo(cx - 5.5f, cy - 2.5f);
      c.lineTo(cx - 1.5f, cy - 5.0f);
      c.lineTo(cx - 1.5f, cy + 0.2f);
      c.closePath();
      c.fillStyle = col;
      c.fill();
    } else {
      drawArc(c, cx - 1.0f, cy + 1.5f, 5.5f, -1.25f * PI_F, -0.15f * PI_F, col, 1.7f);
      // Right arrowhead
      c.beginPath();
      c.moveTo(cx + 5.5f, cy - 2.5f);
      c.lineTo(cx + 1.5f, cy - 5.0f);
      c.lineTo(cx + 1.5f, cy + 0.2f);
      c.closePath();
      c.fillStyle = col;
      c.fill();
    }
  }

  /// Vector Sketch S-curve wave icon.
  private static void drawSketchIcon(ref Canvas c, float cx, float cy, RGBA col) {
    drawThickLine(c, cx - 6.5f, cy + 3.0f, cx - 2.0f, cy - 4.0f, 1.8f, col);
    drawThickLine(c, cx - 2.0f, cy - 4.0f, cx + 2.5f, cy + 3.5f, 1.8f, col);
    drawThickLine(c, cx + 2.5f, cy + 3.5f, cx + 6.5f, cy - 3.0f, 1.8f, col);
  }

  /// Vector 3D isometric wireframe cube icon.
  private static void drawCube3DIcon(ref Canvas c, float cx, float cy, RGBA col) {
    // Back square
    drawThickLine(c, cx - 2.5f, cy - 5.5f, cx + 5.5f, cy - 5.5f, 1.2f, col);
    drawThickLine(c, cx + 5.5f, cy - 5.5f, cx + 5.5f, cy + 2.5f, 1.2f, col);
    // Front square
    drawThickLine(c, cx - 5.5f, cy - 2.5f, cx + 2.5f, cy - 2.5f, 1.4f, col);
    drawThickLine(c, cx + 2.5f, cy - 2.5f, cx + 2.5f, cy + 5.5f, 1.4f, col);
    drawThickLine(c, cx + 2.5f, cy + 5.5f, cx - 5.5f, cy + 5.5f, 1.4f, col);
    drawThickLine(c, cx - 5.5f, cy + 5.5f, cx - 5.5f, cy - 2.5f, 1.4f, col);
    // Perspective depth connectors
    drawThickLine(c, cx - 5.5f, cy - 2.5f, cx - 2.5f, cy - 5.5f, 1.2f, col);
    drawThickLine(c, cx + 2.5f, cy - 2.5f, cx + 5.5f, cy - 5.5f, 1.2f, col);
    drawThickLine(c, cx + 2.5f, cy + 5.5f, cx + 5.5f, cy + 2.5f, 1.2f, col);
  }

  /// Vector Power (⏻) icon.
  private static void drawPowerIcon(ref Canvas c, float cx, float cy, RGBA col, float s = 1.0f) {
    drawArc(c, cx, cy + 0.5f * s, 5.2f * s, -0.28f * PI_F, 1.28f * PI_F, col, 1.7f * s);
    drawThickLine(c, cx, cy - 6.0f * s, cx, cy - 0.5f * s, 1.8f * s, col);
  }

  /// Vector Copy (overlapping pages) icon.
  private static void drawCopyIcon(ref Canvas c, float cx, float cy, RGBA col) {
    // Back page (top-left L-edge)
    drawThickLine(c, cx - 5.5f, cy - 5.5f, cx + 1.5f, cy - 5.5f, 1.3f, col);
    drawThickLine(c, cx - 5.5f, cy - 5.5f, cx - 5.5f, cy + 2.5f, 1.3f, col);
    // Front page rectangle
    drawThickLine(c, cx - 2.0f, cy - 2.5f, cx + 5.0f, cy - 2.5f, 1.4f, col);
    drawThickLine(c, cx + 5.0f, cy - 2.5f, cx + 5.0f, cy + 5.5f, 1.4f, col);
    drawThickLine(c, cx + 5.0f, cy + 5.5f, cx - 2.0f, cy + 5.5f, 1.4f, col);
    drawThickLine(c, cx - 2.0f, cy + 5.5f, cx - 2.0f, cy - 2.5f, 1.4f, col);
  }

  /// Vector Magnifier / Scale (🔎) icon.
  private static void drawMagnifierIcon(ref Canvas c, float cx, float cy, RGBA col) {
    drawArc(c, cx - 1.5f, cy - 1.5f, 4.2f, 0.0f, 2.0f * PI_F, col, 1.5f);
    drawThickLine(c, cx + 1.6f, cy + 1.6f, cx + 5.8f, cy + 5.8f, 1.8f, col);
  }

  /// Vector Headphones (🎧 Solo) icon.
  private static void drawHeadphoneIcon(ref Canvas c, float cx, float cy, RGBA col) {
    drawArc(c, cx, cy + 0.5f, 5.2f, PI_F, 2.0f * PI_F, col, 1.5f);
    c.fillStyle = col;
    c.fillRect(cx - 6.2f, cy + 0.5f, 2.6f, 4.5f);
    c.fillRect(cx + 3.6f, cy + 0.5f, 2.6f, 4.5f);
  }

  /// Vector Crisp Close (×) icon.
  private static void drawCloseIcon(ref Canvas c, float cx, float cy, RGBA col) {
    drawThickLine(c, cx - 4.0f, cy - 4.0f, cx + 4.0f, cy + 4.0f, 1.7f, col);
    drawThickLine(c, cx + 4.0f, cy - 4.0f, cx - 4.0f, cy + 4.0f, 1.7f, col);
  }

  /// Vector Snowflake (❄ Freeze) icon.
  private static void drawSnowflakeIcon(ref Canvas c, float cx, float cy, RGBA col) {
    drawThickLine(c, cx, cy - 6.0f, cx, cy + 6.0f, 1.4f, col);
    drawThickLine(c, cx - 5.2f, cy - 3.0f, cx + 5.2f, cy + 3.0f, 1.4f, col);
    drawThickLine(c, cx + 5.2f, cy - 3.0f, cx - 5.2f, cy + 3.0f, 1.4f, col);
  }

  /// Vector Mini Piano Keyboard (🎹) icon.
  private static void drawPianoIcon(ref Canvas c, float cx, float cy, RGBA col) {
    drawThickLine(c, cx - 7.5f, cy - 4.5f, cx + 7.5f, cy - 4.5f, 1.3f, col);
    drawThickLine(c, cx - 7.5f, cy + 4.5f, cx + 7.5f, cy + 4.5f, 1.3f, col);
    drawThickLine(c, cx - 7.5f, cy - 4.5f, cx - 7.5f, cy + 4.5f, 1.3f, col);
    drawThickLine(c, cx + 7.5f, cy - 4.5f, cx + 7.5f, cy + 4.5f, 1.3f, col);
    // Black keys
    c.fillStyle = col;
    c.fillRect(cx - 4.5f, cy - 4.0f, 2.2f, 5.2f);
    c.fillRect(cx - 0.8f, cy - 4.0f, 2.2f, 5.2f);
    c.fillRect(cx + 3.0f, cy - 4.0f, 2.2f, 5.2f);
  }

  /// Vector Phase Invert (Ø) icon.
  private static void drawPhaseIcon(ref Canvas c, float cx, float cy, RGBA col) {
    drawArc(c, cx, cy, 4.6f, 0.0f, 2.0f * PI_F, col, 1.5f);
    drawThickLine(c, cx - 4.8f, cy + 4.8f, cx + 4.8f, cy - 4.8f, 1.6f, col);
  }

  /// Vector Speaker (🔊 Output) icon.
  private static void drawSpeakerIcon(ref Canvas c, float cx, float cy, RGBA col) {
    c.beginPath();
    c.moveTo(cx - 5.5f, cy - 2.2f);
    c.lineTo(cx - 2.5f, cy - 2.2f);
    c.lineTo(cx + 1.2f, cy - 5.2f);
    c.lineTo(cx + 1.2f, cy + 5.2f);
    c.lineTo(cx - 2.5f, cy + 2.2f);
    c.lineTo(cx - 5.5f, cy + 2.2f);
    c.closePath();
    c.fillStyle = col;
    c.fill();
    drawArc(c, cx + 1.5f, cy, 3.6f, -0.32f * PI_F, 0.32f * PI_F, col, 1.4f);
    drawArc(c, cx + 1.5f, cy, 6.0f, -0.32f * PI_F, 0.32f * PI_F, col, 1.3f);
  }

  private void drawPill(ref Canvas c, float x, float y, float w, float h, RGBA fill, RGBA border) const {
    const float rad = (h >= 120.0f) ? 4.0f : 7.0f;
    drawRoundedPill(c, x, y, w, h, rad, fill, border);
  }

  private void drawHLine(ref Canvas c, float x0, float x1, float y, RGBA col) const {
    const float sc = (_renderScale > 0.0f) ? _renderScale : 1.0f;
    const float sx0 = snapToScale(x0, sc);
    const float sx1 = snapToScale(x1, sc);
    const float sy = snapToScale(y, sc);
    const float bw = physBorder(sc);
    if (sx1 <= sx0) return;
    c.fillStyle = col;
    c.fillRect(sx0, sy, sx1 - sx0, bw);
  }

  private void drawVLine(ref Canvas c, float x, float y0, float y1, RGBA col) const {
    const float sc = (_renderScale > 0.0f) ? _renderScale : 1.0f;
    const float sx = snapToScale(x, sc);
    const float sy0 = snapToScale(y0, sc);
    const float sy1 = snapToScale(y1, sc);
    const float bw = physBorder(sc);
    if (sy1 <= sy0) return;
    c.fillStyle = col;
    c.fillRect(sx, sy0, bw, sy1 - sy0);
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

  private void drawTxt(
      ImageRef!RGBA cropped,
      box2i dirty,
      float scale,
      const(char)[] text,
      float lx,
      float ly,
      float sizePx,
      RGBA col,
      HorizontalAlignment hAlign,
      VerticalAlignment vAlign = VerticalAlignment.center) {
    if (_font is null || text.length == 0) return;
    const float effPx = (sizePx < 11.5f) ? 11.5f : sizePx;
    const float scaledPx = snapF(effPx * scale);
    const float letterSp = 0.25f * scale;
    const float px = snapF(lx * scale - cast(float) dirty.min.x);
    const float py = snapF(ly * scale - cast(float) dirty.min.y);
    cropped.fillText(_font, text, scaledPx, letterSp, col, px, py, hAlign, vAlign);
  }

  /// Auto-fitting text helper: guarantees text never overflows `maxWidthLogical` by
  /// measuring exact glyph bounds via `_font.measureText` and scaling down cleanly if needed.
  private void drawTxtFit(
      ImageRef!RGBA cropped,
      box2i dirty,
      float scale,
      const(char)[] text,
      float lx,
      float ly,
      float maxWidthLogical,
      float sizePx,
      RGBA col,
      HorizontalAlignment hAlign) {
    if (_font is null || text.length == 0) return;
    float effPx = (sizePx < 11.0f) ? 11.0f : sizePx;
    float scaledPx = snapF(effPx * scale);
    const float letterSp = 0.25f * scale;
    const float maxPhysW = maxWidthLogical * scale;
    if (maxPhysW > 4.0f) {
      const box2i bounds = _font.measureText(text, scaledPx, letterSp);
      if (bounds.width > maxPhysW && bounds.width > 0) {
        scaledPx = snapF(scaledPx * (maxPhysW / cast(float) bounds.width));
        if (scaledPx < 9.5f) scaledPx = 9.5f;
      }
    }
    const float px = snapF(lx * scale - cast(float) dirty.min.x);
    const float py = snapF(ly * scale - cast(float) dirty.min.y);
    cropped.fillText(_font, text, scaledPx, letterSp, col, px, py, hAlign, VerticalAlignment.center);
  }

  private static bool inRect(float px, float py, float x, float y, float w, float h) pure @safe {
    return px >= x && px <= x + w && py >= y && py <= y + h;
  }

  // ===========================================================================
  // Safe Parameter Accessors
  // ===========================================================================

  private bool getBoolParam(int idx, bool fallback) const {
    if (idx < 0 || idx >= cast(int) _params.length) return fallback;
    if (auto bp = cast(BoolParameter) _params[idx]) return bp.valueAtomic();
    return fallback;
  }

  private int getIntParam(int idx, int fallback) const {
    if (idx < 0 || idx >= cast(int) _params.length) return fallback;
    if (auto ip = cast(IntegerParameter) _params[idx]) return ip.valueAtomic();
    return fallback;
  }

  private float getFloatParam(int idx, float fallback) const {
    if (idx < 0 || idx >= cast(int) _params.length) return fallback;
    if (auto fp = cast(FloatParameter) _params[idx]) return fp.valueAtomic();
    return fallback;
  }

  private double getNormParam(int idx) {
    if (idx < 0 || idx >= cast(int) _params.length) return 0.0;
    return _params[idx].getNormalized();
  }

  private void setBoolParam(int idx, bool v) {
    if (idx < 0 || idx >= cast(int) _params.length) return;
    auto bp = cast(BoolParameter) _params[idx];
    if (bp is null) return;
    if (_hasClient) { bp.beginParamEdit(); bp.setFromGUI(v); bp.endParamEdit(); }
    else { bp.setFromHost(v ? 1.0 : 0.0); }
  }

  private void setIntParam(int idx, int v) {
    if (idx < 0 || idx >= cast(int) _params.length) return;
    auto ip = cast(IntegerParameter) _params[idx];
    if (ip is null) return;
    if (v < ip.minValue()) v = ip.minValue();
    if (v > ip.maxValue()) v = ip.maxValue();
    if (_hasClient) { ip.beginParamEdit(); ip.setFromGUI(v); ip.endParamEdit(); }
    else {
      const int mn = ip.minValue(), mx = ip.maxValue();
      ip.setFromHost((mx > mn) ? cast(double)(v - mn) / cast(double)(mx - mn) : 0.0);
    }
  }

  private void setFloatParam(int idx, float v) {
    if (idx < 0 || idx >= cast(int) _params.length) return;
    auto fp = cast(FloatParameter) _params[idx];
    if (fp is null) return;
    const double n = fp.toNormalized(v);
    setNormParam(idx, n);
  }

  private void setNormParam(int idx, double normVal) {
    if (idx < 0 || idx >= cast(int) _params.length) return;
    if (normVal < 0.0) normVal = 0.0;
    if (normVal > 1.0) normVal = 1.0;
    Parameter p = _params[idx];
    if (_hasClient) {
      if (auto fp = cast(FloatParameter) p) {
        fp.beginParamEdit(); fp.setFromGUINormalized(normVal); fp.endParamEdit();
        return;
      }
      if (auto ip = cast(IntegerParameter) p) {
        ip.beginParamEdit(); ip.setFromGUINormalized(normVal); ip.endParamEdit();
        return;
      }
    }
    p.setFromHost(normVal);
  }

  // ===========================================================================
  // Headless Testing Interface
  // ===========================================================================

  version (unittest) {
    public nothrow @nogc:

    void testResize(int width, int height) {
      _windowListener.onResized(width, height);
    }

    void testDraw(WindowPixelFormat pf = WindowPixelFormat.RGBA8) {
      setDirtyWhole();
      if (_overlay !is null) _overlay.setDirtyWhole();
      _windowListener.recomputeDirtyAreas();
      _windowListener.onDraw(pf);
    }

    bool testClick(int x, int y, MouseButton mb = MouseButton.left, bool isDoubleClick = false) {
      MouseState mstate;
      return _windowListener.onMouseClick(x, y, mb, isDoubleClick, mstate);
    }

    void testDrag(int x, int y, int dx, int dy) {
      MouseState mstate;
      _windowListener.onMouseMove(x, y, dx, dy, mstate);
    }

    void testRelease(int x, int y, MouseButton mb = MouseButton.left) {
      MouseState mstate;
      _windowListener.onMouseRelease(x, y, mb, mstate);
    }

    void testAnimate(double dt, double time) {
      _windowListener.onAnimate(dt, time);
    }

    ImageRef!RGBA testFramebuffer() {
      return _renderedBuffer.toRef();
    }
  }

private:
  enum DragMode { none, bandNode, dialParam, sketch }
  enum int MAX_SKETCH_PTS = 256;

  EqClient _client;
  Parameter[] _params;
  bool _hasClient = false;
  Font _font;
  Font _logoFont;
  EqCanvasOverlay _overlay;
  UIWindowResizer _resizer;

  int _selectedBand = -1;
  int _hoverBand = -1;
  float _hoverX = -100.0f;
  float _hoverY = -100.0f;

  DragMode _dragMode = DragMode.none;
  int _dragParamIdx = -1;
  double _dragStartNorm = 0.0;
  float _dragStartX = 0.0f;
  float _dragStartY = 0.0f;

  enum PopupMenu { none, preset, shape, slope, stereo }

  struct PopupGeometry {
    float x, y, w, h;
    float rowH;
    int count;
    bool valid;
  }

  /// Auto-places popup menus below the anchor if space permits, or flips cleanly
  /// upward (drop-up) when near the bottom edge of the window!
  private PopupGeometry computePopupGeometry(PopupMenu menu) const {
    PopupGeometry g;
    if (menu == PopupMenu.none) return g;

    float ax = 0, ay = 0, aw = 0, ah = 0;
    float mw = 160.0f;
    float rowH = 24.0f;
    int count = 0;

    final switch (menu) {
      case PopupMenu.none:
        return g;
      case PopupMenu.preset:
        ax = 140.0f; ay = 10.0f; aw = 212.0f; ah = 24.0f;
        mw = 228.0f; rowH = 24.0f; count = NUM_EQ_PRESETS;
        break;
      case PopupMenu.shape:
        if (!hasSelectedBandActive()) return g;
        ax = cast(float) hudX() + 30.0f; ay = cast(float) STRIP_Y + 33.0f; aw = 148.0f; ah = 26.0f;
        mw = 168.0f; rowH = 24.0f; count = NUM_FILTER_SHAPES;
        break;
      case PopupMenu.slope:
        if (!hasSelectedBandActive()) return g;
        ax = cast(float) hudX() + 8.0f; ay = cast(float) STRIP_Y + 63.0f; aw = 94.0f; ah = 22.0f;
        mw = 112.0f; rowH = 22.0f; count = NUM_FILTER_SLOPES;
        break;
      case PopupMenu.stereo:
        if (!hasSelectedBandActive()) return g;
        ax = cast(float) hudX() + 106.0f; ay = cast(float) STRIP_Y + 63.0f; aw = 94.0f; ah = 22.0f;
        mw = 112.0f; rowH = 22.0f; count = NUM_STEREO_PLACEMENTS;
        break;
    }

    const float padY = 6.0f;
    const float mh = cast(float) count * rowH + padY * 2.0f;
    float mx = ax + (aw - mw) * 0.5f;
    if (mx < 10.0f) mx = 10.0f;
    if (mx + mw > cast(float) BASE_WIDTH - 10.0f) mx = cast(float) BASE_WIDTH - 10.0f - mw;

    // Prefer dropdown below anchor; if insufficient space below, automatically flip to drop-up!
    const float belowY = ay + ah + 6.0f;
    const float aboveY = ay - mh - 6.0f;
    float my;
    if (belowY + mh <= cast(float) BASE_HEIGHT - 10.0f) {
      my = belowY;
    } else if (aboveY >= 10.0f) {
      my = aboveY;
    } else {
      my = (cast(float) BASE_HEIGHT - mh) * 0.5f;
    }

    g.x = mx;
    g.y = my;
    g.w = mw;
    g.h = mh;
    g.rowH = rowH;
    g.count = count;
    g.valid = true;
    return g;
  }

  private void drawPopupMenu(ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale) {
    if (_openMenu == PopupMenu.none) return;
    const auto g = computePopupGeometry(_openMenu);
    if (!g.valid) {
      _openMenu = PopupMenu.none;
      return;
    }

    // Unified cockpit frosted-glass floating menu surface (same glass materiality as Dock & HUD!)
    drawCockpitGlassSurface(c, cropped, dirty, scale, g.x, g.y, g.w, g.h, 14.0f);
    // Slightly deeper smoked tint for crisp text legibility over busy waveforms
    pathRoundedRect(c, g.x + 1.0f, g.y + 1.0f, g.w - 2.0f, g.h - 2.0f, 13.0f);
    c.fillStyle = RGBA(10, 14, 24, 96);
    c.fill();

    const float padY = 6.0f;
    const int b = _selectedBand;
    const RGBA acc = (b >= 0 && b < MAX_BANDS) ? bandColorByIndex(b, 255) : colGold;

    foreach (i; 0 .. g.count) {
      const float ry = g.y + padY + cast(float) i * g.rowH;
      const float rcy = ry + g.rowH * 0.5f;
      drawHoverBtn(c, g.x + 5.0f, ry + 1.0f, g.w - 10.0f, g.rowH - 2.0f, 8.0f);

      final switch (_openMenu) {
        case PopupMenu.none:
          break;
        case PopupMenu.preset: {
          const bool isCur = (_client !is null && _client.currentPresetIdx == i);
          if (isCur) fillCircle(c, g.x + 15.0f, rcy, 2.6f, colGold);
          drawTxtFit(cropped, dirty, scale, eqPresetNames[i], g.x + 25.0f, rcy, g.w - 34.0f, 11.0f,
                     isCur ? colTextBright : colTextMuted, HorizontalAlignment.left);
          break;
        }
        case PopupMenu.shape: {
          const int curSh = getIntParam(bandParamIdx(b, BandParam.shape), 0);
          const bool isCur = (curSh == i);
          drawFilterShapeIcon(c, g.x + 13.0f, ry + 4.0f, 30.0f, g.rowH - 8.0f,
                              cast(FilterShape) i, isCur ? acc : colTextMuted);
          drawTxtFit(cropped, dirty, scale, filterShapeNames[i], g.x + 50.0f, rcy, g.w - 66.0f, 11.0f,
                     isCur ? colTextBright : colTextMuted, HorizontalAlignment.left);
          if (isCur) fillCircle(c, g.x + g.w - 14.0f, rcy, 2.5f, acc);
          break;
        }
        case PopupMenu.slope: {
          const int curSl = getIntParam(bandParamIdx(b, BandParam.slope), 1);
          const bool isCur = (curSl == i);
          const bool isAP = (hasSelectedBandActive() && _client.cachedBands[b].shape == FilterShape.allPass);
          const string lbl = isAP ? allPassStageNames[i] : filterSlopeNames[i];
          if (isCur) fillCircle(c, g.x + 15.0f, rcy, 2.5f, acc);
          drawTxtFit(cropped, dirty, scale, lbl, g.x + 25.0f, rcy, g.w - 32.0f, 10.5f,
                     isCur ? colTextBright : colTextMuted, HorizontalAlignment.left);
          break;
        }
        case PopupMenu.stereo: {
          const int curSt = getIntParam(bandParamIdx(b, BandParam.stereo), 0);
          const bool isCur = (curSt == i);
          const RGBA stCol = bandColor(cast(StereoPlacement) i, false, 255);
          fillCircle(c, g.x + 15.0f, rcy, 2.6f, stCol);
          drawTxtFit(cropped, dirty, scale, stereoPlacementNames[i], g.x + 26.0f, rcy, g.w - 34.0f, 10.5f,
                     isCur ? colTextBright : colTextMuted, HorizontalAlignment.left);
          break;
        }
      }
    }
  }

  private Click handlePopupMenuClick(float x, float y) {
    const auto menu = _openMenu;
    const auto g = computePopupGeometry(menu);
    _openMenu = PopupMenu.none;

    if (!g.valid || !inRect(x, y, g.x, g.y, g.w, g.h)) {
      return Click.handled;
    }

    const int idx = cast(int)((y - (g.y + 6.0f)) / g.rowH);
    if (idx < 0 || idx >= g.count) return Click.handled;

    final switch (menu) {
      case PopupMenu.none:
        break;
      case PopupMenu.preset:
        if (_client !is null) {
          _client.applyFactoryPreset(idx);
          selectFirstUsedBand();
        }
        break;
      case PopupMenu.shape:
        if (hasSelectedBandActive()) {
          setIntParam(bandParamIdx(_selectedBand, BandParam.shape), idx);
        }
        break;
      case PopupMenu.slope:
        if (hasSelectedBandActive()) {
          setIntParam(bandParamIdx(_selectedBand, BandParam.slope), idx);
        }
        break;
      case PopupMenu.stereo:
        if (hasSelectedBandActive()) {
          setIntParam(bandParamIdx(_selectedBand, BandParam.stereo), idx);
        }
        break;
    }
    return Click.handled;
  }

  bool _sketchMode = false;
  bool _isSketching = false;
  bool _view3D = false;
  bool _showPhase = false;
  bool _dynDrawerOpen = false;
  PopupMenu _openMenu = PopupMenu.none;
  SketchPoint[MAX_SKETCH_PTS] _sketchPts;
  int _sketchCount = 0;

  double _animTime = 0.0;
  float _renderScale = 1.0f;
  float _meterDispL = 0.0f;
  float _meterDispR = 0.0f;
  float _meterHoldL = 0.0f;
  float _meterHoldR = 0.0f;
}

// =============================================================================
// GUI Unit Test (Offscreen Render, Double-Click Create, Drag, Sketch, Resize)
// =============================================================================

unittest {
  auto client = new EqClient();
  auto gui = mallocNew!EqGUI(client, client.params());
  scope(exit) destroyFree(gui);

  // 1. Render base 1080 x 620
  gui.testResize(BASE_WIDTH, BASE_HEIGHT);
  gui.testDraw();
  assert(gui.testFramebuffer().w == BASE_WIDTH && gui.testFramebuffer().h == BASE_HEIGHT);

  // 2. Double-click on EQ graph (center ~630 Hz, +4 dB) -> creates Band 0
  gui.testClick(520, 180, MouseButton.left, true);
  assert(gui.selectedBand() == 0);
  assert(client.cachedBands[0].used);
  gui.testDraw();

  // 3. Click SPEC toggle in Compact Floating Band HUD (hudX()+518, STRIP_Y+63) -> enables Spectral Dynamics!
  gui.testClick(gui.hudX() + 518, STRIP_Y + 63);
  client.syncConfigsFromParams();
  assert(client.cachedBands[0].spectralMode);
  assert(client.cachedBands[0].dynRangeDb < -1.0f);
  gui.testDraw();

  // 4. Switch to Factory Preset #1 (Vocal Presence & Dyn De-Ess) via Top Bar '>' button (x=366)
  gui.testClick(366, 22);
  assert(client.currentPresetIdx == 1);
  assert(client.cachedBands[3].dynRangeDb < -5.0f); // Dynamic De-Esser band
  gui.testDraw();

  import core.stdc.stdlib : getenv;
  import core.stdc.stdio : fopen, fwrite, fclose, fprintf;
  if (auto dumpDir = getenv("KDR_EQ_DUMP_PREVIEW")) {
    // Feed musical multi-tone audio so the Pre/Post FFT spectrum analyzer,
    // Dynamic EQ live delta ribbon, and output meters are actively animating!
    client.reset(48000.0, 512, 2, 2);
    float[512] inL, inR, outL, outR;
    const(float)*[2] inPtrs = [inL.ptr, inR.ptr];
    float*[2] outPtrs = [outL.ptr, outR.ptr];
    import dplug.client : TimeInfo;
    TimeInfo ti;
    foreach (blk; 0 .. 12) {
      foreach (i; 0 .. 512) {
        const float t = cast(float)(blk * 512 + i) / 48000.0f;
        const float s = 0.22f * sin(2.0f * PI_F * 110.0f * t)
                      + 0.28f * sin(2.0f * PI_F * 240.0f * t)
                      + 0.16f * sin(2.0f * PI_F * 880.0f * t)
                      + 0.20f * sin(2.0f * PI_F * 3200.0f * t)
                      + 0.26f * sin(2.0f * PI_F * 6800.0f * t);
        inL[i] = s;
        inR[i] = s * 0.92f;
      }
      client.processAudio(inPtrs[], outPtrs[], 512, ti);
    }
    gui.testAnimate(0.03, 1.0);
    gui.testDraw();

    char[256] path2d;
    snprintf(path2d.ptr, path2d.length, "%s/eq_2d.ppm", dumpDir);
    if (auto f = fopen(path2d.ptr, "wb")) {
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

  // 5. Enter EQ Sketch mode (x=576), draw a curve, release -> auto-fits new bands
  gui.testClick(576, 22);
  assert(gui.isSketchMode());
  gui.testClick(220, 220);
  gui.testDrag(420, 140, 200, -80);
  gui.testDrag(650, 280, 230, 140);
  gui.testRelease(650, 280);
  assert(!gui.isSketchMode());
  gui.testDraw();

  // 5b. Switch to 3D Depth Stage preset (#8) and toggle 3D VIEW (x=668) -> render 3D perspective stage!
  client.applyFactoryPreset(8);
  gui.testClick(668, 22);
  assert(gui.is3DView());
  gui.testDraw();
  if (auto dumpDir = getenv("KDR_EQ_DUMP_PREVIEW")) {
    // Feed stereo audio so 3D Pre/Post FFT spectrum analyzer animates in 3D space too!
    float[512] inL, inR, outL, outR;
    const(float)*[2] inPtrs = [inL.ptr, inR.ptr];
    float*[2] outPtrs = [outL.ptr, outR.ptr];
    import dplug.client : TimeInfo;
    TimeInfo ti;
    foreach (blk; 0 .. 10) {
      foreach (i; 0 .. 512) {
        const float t = cast(float)(blk * 512 + i) / 48000.0f;
        const float s = 0.24f * sin(2.0f * PI_F * 110.0f * t)
                      + 0.18f * sin(2.0f * PI_F * 440.0f * t)
                      + 0.22f * sin(2.0f * PI_F * 1800.0f * t)
                      + 0.19f * sin(2.0f * PI_F * 4500.0f * t)
                      + 0.15f * sin(2.0f * PI_F * 11000.0f * t);
        inL[i] = s;
        inR[i] = s * 0.95f;
      }
      client.processAudio(inPtrs[], outPtrs[], 512, ti);
    }
    gui.testAnimate(0.03, 2.0);
    gui.testDraw();

    char[256] path3d;
    snprintf(path3d.ptr, path3d.length, "%s/eq_3d.ppm", dumpDir);
    if (auto f = fopen(path3d.ptr, "wb")) {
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
  gui.testClick(668, 22);
  assert(!gui.is3DView());

  // 5c. Switch to All-Pass Disperser preset (#9) & toggle Frequency-Phase Viewer (x=876, y=52)!
  client.applyFactoryPreset(9);
  assert(client.cachedBands[0].shape == FilterShape.allPass);
  gui.testClick(876, 52);
  assert(gui._showPhase);
  gui.testDraw();
  // Verify All-Pass has 0 dB magnitude at 120 Hz but strong phase rotation in Zero Latency mode!
  const double apMag = client.engine.evaluateBandResponseDb(0, 120.0, client.cachedBands[0], client.cachedGlobal, false);
  const double apPh  = client.engine.evaluateCombinedPhaseRad(120.0, client.cachedBands, client.cachedGlobal, false);
  assert(fabs(apMag) < 1e-3, "All-Pass Disperser must preserve 0 dB flat magnitude");
  assert(fabs(apPh) > 1.0, "All-Pass Disperser must rotate phase in Zero Latency mode");
  if (auto dumpDir = getenv("KDR_EQ_DUMP_PREVIEW")) {
    char[256] pathPh;
    snprintf(pathPh.ptr, pathPh.length, "%s/eq_phase.ppm", dumpDir);
    if (auto f = fopen(pathPh.ptr, "wb")) {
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
  // Cycle Process Mode twice -> Linear Phase (2): phase distortion becomes 0.0 rad!
  gui.testClick(342, 52);
  gui.testClick(342, 52);
  client.syncConfigsFromParams();
  assert(client.cachedGlobal.processMode == ProcessMode.linearPhase);
  const double linPh = client.engine.evaluateCombinedPhaseRad(120.0, client.cachedBands, client.cachedGlobal, false);
  assert(fabs(linPh) < 1e-6, "Linear Phase mode must report 0.0 rad residual phase distortion");
  gui.testDraw();
  gui.testClick(876, 52);
  assert(!gui._showPhase);

  // 5d. Verify Frosted-Glass Dropdown (Preset) & Auto Drop-up (Filter Shape) menus!
  gui.testClick(246, 22);
  assert(gui._openMenu == EqGUI.PopupMenu.preset);
  const auto pg = gui.computePopupGeometry(EqGUI.PopupMenu.preset);
  assert(pg.valid && pg.y > 34.0f, "Preset menu should drop DOWN below top dock");
  gui.testDraw();
  // Select Preset #1 ("Vocal Presence & Dyn De-Ess") from dropdown
  gui.testClick(cast(int)(pg.x + pg.w * 0.5f), cast(int)(pg.y + 6.0f + 1.5f * pg.rowH));
  assert(gui._openMenu == EqGUI.PopupMenu.none);
  assert(client.currentPresetIdx == 1);

  // Open Filter Shape menu on HUD -> must auto-flip UPWARD (drop-up) above the HUD!
  gui.testClick(gui.hudX() + 100, STRIP_Y + 46);
  assert(gui._openMenu == EqGUI.PopupMenu.shape);
  const auto sg = gui.computePopupGeometry(EqGUI.PopupMenu.shape);
  assert(sg.valid && sg.y + sg.h < cast(float)(STRIP_Y + 33), "Shape menu should drop UP above HUD");
  gui.testDraw();
  if (auto dumpDir = getenv("KDR_EQ_DUMP_PREVIEW")) {
    char[256] pathMenu;
    snprintf(pathMenu.ptr, pathMenu.length, "%s/eq_menu.ppm", dumpDir);
    if (auto f = fopen(pathMenu.ptr, "wb")) {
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
  // Pick All-Pass (index 9) from drop-up menu
  gui.testClick(cast(int)(sg.x + sg.w * 0.5f), cast(int)(sg.y + 6.0f + 9.5f * sg.rowH));
  assert(gui._openMenu == EqGUI.PopupMenu.none);
  client.syncConfigsFromParams();
  assert(client.cachedBands[gui.selectedBand()].shape == FilterShape.allPass);

  // 6. Test HiDPI scaling (0.75x and 1.5x)
  gui.testResize(810, 465);
  gui.testDraw();
  assert(gui.testFramebuffer().w == 810);

  gui.testResize(1620, 930);
  gui.testDraw();
  assert(gui.testFramebuffer().w == 1620);
}
