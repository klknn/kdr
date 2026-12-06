/**
 * Visualizer-First Frosted-Glass Cockpit Vector GUI for KDR/SYNTH2 (`1080 x 660`, HiDPI scalable).
 *
 * Follows `docs/design_v1.md` with the exact same airy, gallery-grade minimalism as `KDR/EQ`:
 * - 100% full-bleed obsidian stage (~75% open visualizer space, zero card clutter!)
 * - 5 full-bleed interactive Hero Visualizer Stages (`OSC` / `FILTER` / `ENV` / `LFO` / `FX`):
 *     * `OSC`:    Edge-to-edge 3D-layered Unison wavefield + OSC 2 ribbon + live output shimmer
 *     * `FILTER`: Full-bleed 20Hz..20kHz log response stage with draggable Cutoff/Resonance node
 *     * `ENV`:    Full-bleed 3-Envelope layered ADSR stage with directly draggable A/D/S/R nodes
 *     * `LFO`:    Full-bleed dual LFO motion stage with glowing phase playhead orbs
 *     * `FX`:     Full-bleed live stereo oscilloscope + centered Lissajous stereo goniometer
 * - ONE sleek floating frosted-glass control HUD anchored above the keyboard (only 4-5 dials!)
 * - Single unified frosted-glass top dock, auto dropdown/drop-up menus, continuous gradient
 *   stereo peak meter with dB readout, and interactive bottom fade-in gradient keyboard.
 *
 * Copyright: klknn, 2021-2026.
 * License:   $(LINK2 http://www.boost.org/LICENSE_1_0.txt, Boost License 1.0)
 */
module kdr.synth2.gui;

import core.stdc.stdio : snprintf;
import core.math : cos, sin, fabs, sqrt;
import std.math : PI, log, log10, exp, pow, round, isFinite;

import dplug.client.params : BoolParameter, EnumParameter, FloatParameter,
  IntegerParameter, Parameter, IParameterListener;
import dplug.core : mallocNew, destroyFree;
import dplug.graphics : Font, RGBA, ImageRef, cropImageRef, fillAll, toRef,
  fillText, HorizontalAlignment, VerticalAlignment;
import dplug.gui : GUIGraphics, UIElement, UIContext, Click, MouseButton,
  MouseState, flagPBR, flagRaw, flagAnimated;
import dplug.canvas : Canvas;
import dplug.flatwidgets : makeSizeConstraintsDiscrete, UIWindowResizer;
import dplug.math : box2i, rectangle;
import dplug.window : WindowPixelFormat;

import std.traits : EnumMembers;
import kdr.delay : DelayKind;
import kdr.effect : EffectKind;
import kdr.filter : FilterKind;
import kdr.lfo : Multiplier;
import kdr.waveform : Waveform;
import kdr.synth2.params : Params, ParamBuilder, MEnvDest, LfoDest, VoiceKind;
import kdr.synth2.client : Synth2Client;

private enum float PI_F = 3.14159265358979323846f;

// =============================================================================
// Layout Constants (`1080 x 660`, 100% Full-Bleed Visualizer Stage)
// =============================================================================

private enum int BASE_WIDTH  = 1080;
private enum int BASE_HEIGHT = 660;
// Compact default DAW window size (~640x480 footprint, resizable up to 1.5x / 1080x660!)
private enum int DEFAULT_WIDTH  = 720;
private enum int DEFAULT_HEIGHT = 440;

// Persistent Right-Side Frosted-Glass Spectrogram / Phasegram (click to toggle!) + Stereo Peak Meter
private enum float SPEC_X  = 940.0f;
private enum float SPEC_Y  = 54.0f;
private enum float SPEC_W  = 104.0f;
private enum float SPEC_H  = 530.0f;
private enum int   SPEC_COLS = 52;
private enum int   SPEC_BINS = 44;

// Full-bleed visualizer stage bounds (left of persistent Spectrogram/Phasegram + Meter)
private enum float STAGE_X = 0.0f;
private enum float STAGE_Y = 44.0f;
private enum float STAGE_W = 936.0f;
private enum float STAGE_H = 550.0f;

// Floating compact frosted-glass HUD for detail tabs (centered over 0..936!)
private enum float HUD_W = 680.0f;
private enum float HUD_H = 88.0f;
private enum float HUD_X = (STAGE_W - HUD_W) * 0.5f; // 128.0
private enum float HUD_Y = 492.0f;

private enum float METER_X = 1054.0f;
private enum float METER_Y = 74.0f;
private enum float METER_H = 510.0f;

// Bottom interactive fade-in gradient keyboard + PB/MOD wheels (8-octave C1..C9!)
private enum float KB_Y = 604.0f;
private enum float KB_H = 56.0f;
private enum float KB_WHEEL_W = 48.0f;
private enum int   KB_WHITES = 57; // 8 full octaves + top C (C1..C9, MIDI 24..120)

// =============================================================================
// Palette (`docs/design_v1.md` — Deep Obsidian + Smoked Glass + Luminous Purple)
// =============================================================================

enum RGBA colBgRoot     = RGBA(10, 11, 18, 255);
enum RGBA colTextBright = RGBA(242, 240, 255, 255);
enum RGBA colTextMuted  = RGBA(154, 152, 184, 255);
enum RGBA colTextDim    = RGBA(98, 98, 128, 255);
enum RGBA colLedOff     = RGBA(108, 108, 138, 145);

// Unified signature luminous purple family + rose-red Dynamic Modulation accent!
enum RGBA colPurple     = RGBA(182, 136, 255, 255); // Primary static curve & dial accent
enum RGBA colPurpleSoft = RGBA(146, 112, 236, 255); // Secondary ghost & subtle glow
enum RGBA colPinkGlow   = RGBA(236, 124, 232, 255); // Subtle hot highlight
enum RGBA colModRed     = RGBA(255,  88, 126, 255); // Dynamic EQ-style modulation range & Unison accent!

// Alias legacy names to the unified purple palette so every detail tab shares the exact same cohesive look
enum RGBA colCyan       = colPurple;
enum RGBA colCoral      = colPurple;
enum RGBA colGold       = colPurple;
enum RGBA colEmerald    = colPurple;
enum RGBA colViolet     = colPurpleSoft;
enum RGBA colOrange     = colPinkGlow;

// =============================================================================
// Full-Window Vector Canvas Overlay
// =============================================================================

private class Synth2CanvasOverlay : UIElement {
public:
  @nogc nothrow:

  this(UIContext context, Synth2GUI host) {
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
    _host.handleMouseDrag(_host.toLogicalX(x), _host.toLogicalY(y),
                          _host.toLogicalDelta(dx), _host.toLogicalDelta(dy), mstate);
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
  Synth2GUI _host;
  Canvas _canvas;
}

// =============================================================================
// Main Synth2GUI Class
// =============================================================================

class Synth2GUI : GUIGraphics, IParameterListener {
public:
nothrow @nogc:

  this(Parameter[] params, Synth2Client client = null) {
    // Default opens compactly at 720x440 (~640x480 footprint); resizable up to 1080x660 (1.5x) & 1260x770 (1.75x)
    static immutable float[5] scales = [0.9f, 1.0f, 1.25f, 1.5f, 1.75f];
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

    _overlay = mallocNew!Synth2CanvasOverlay(context(), this);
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
      const int rs = cast(int)(18.0f * currentScale());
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

  void setTempo(double tempo) { _tempo = tempo; }

  float currentScale() {
    const int w = position.width;
    return (w > 0) ? (cast(float) w / cast(float) BASE_WIDTH) : 1.0f;
  }
  float toLogicalX(int px) { return cast(float) px / currentScale(); }
  float toLogicalY(int py) { return cast(float) py / currentScale(); }
  float toLogicalDelta(int d) { return cast(float) d / currentScale(); }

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
      const float pL = _client.meterPeakL;
      const float pR = _client.meterPeakR;
      _meterDispL = (pL > _meterDispL) ? pL : (_meterDispL * 0.86f + pL * 0.14f);
      _meterDispR = (pR > _meterDispR) ? pR : (_meterDispR * 0.86f + pR * 0.14f);
      if (pL >= _meterHoldL) _meterHoldL = pL; else _meterHoldL *= 0.992f;
      if (pR >= _meterHoldR) _meterHoldR = pR; else _meterHoldR *= 0.992f;
    }
    pushSpectrogramColumn();
  }

  /// @nogc 256-point radix-2 FFT on GUI thread from live output scopeRing -> FL Harmor spectrogram!
  private void pushSpectrogramColumn() {
    enum int N = 256;
    float[N] re;
    float[N] im;
    bool hasSig = false;

    if (_client !is null) {
      const int st = (_client.scopeWriteIdx - N) & (Synth2Client.SCOPE_LEN - 1);
      foreach (i; 0 .. N) {
        const float s = _client.scopeRing[(st + i) & (Synth2Client.SCOPE_LEN - 1)];
        if (fabs(s) > 1e-4f) hasSig = true;
        const float win = 0.5f * (1.0f - cos(2.0f * PI_F * cast(float) i / cast(float)(N - 1)));
        re[i] = s * win;
        im[i] = 0.0f;
      }
    } else {
      foreach (i; 0 .. N) { re[i] = 0.0f; im[i] = 0.0f; }
    }

    if (hasSig) {
      // Bit-reversal permutation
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
      // Cooley-Tukey butterflies
      for (int len = 2; len <= N; len <<= 1) {
        const float ang = -2.0f * PI_F / cast(float) len;
        const float wLenR = cos(ang), wLenI = sin(ang);
        for (int i = 0; i < N; i += len) {
          float wR = 1.0f, wI = 0.0f;
          const int halfLen = len >> 1;
          foreach (k; 0 .. halfLen) {
            const float uR = re[i + k], uI = im[i + k];
            const float vR = re[i + k + halfLen] * wR - im[i + k + halfLen] * wI;
            const float vI = re[i + k + halfLen] * wI + im[i + k + halfLen] * wR;
            re[i + k] = uR + vR; im[i + k] = uI + vI;
            re[i + k + halfLen] = uR - vR; im[i + k + halfLen] = uI - vI;
            const float nwR = wR * wLenR - wI * wLenI;
            wI = wR * wLenI + wI * wLenR;
            wR = nwR;
          }
        }
      }

      // Map 128 linear bins onto 44 log-spaced Harmor spectrogram rows (60 Hz .. 16 kHz)
      const int col = _specHead;
      foreach (b; 0 .. SPEC_BINS) {
        const float frac = cast(float) b / cast(float)(SPEC_BINS - 1);
        const float hz = 60.0f * pow(266.0f, frac);
        float binF = hz / (48000.0f / cast(float) N);
        if (binF < 1.0f) binF = 1.0f;
        if (binF > cast(float)(N / 2 - 2)) binF = cast(float)(N / 2 - 2);
        const int b0 = cast(int) binF;
        const float ft = binF - cast(float) b0;
        const float m0 = sqrt(re[b0] * re[b0] + im[b0] * im[b0]) / (cast(float) N * 0.14f);
        const float m1 = sqrt(re[b0 + 1] * re[b0 + 1] + im[b0 + 1] * im[b0 + 1]) / (cast(float) N * 0.14f);
        float mag = m0 * (1.0f - ft) + m1 * ft;
        // Tilt slightly so upper Harmor overtones blaze vividly in cyan -> molten amber -> white-gold!
        mag *= (1.0f + frac * 1.85f);
        float db = (mag > 1e-5f) ? (20.0f * log10(mag)) : -70.0f;
        float norm = (db + 42.0f) / 34.0f;
        if (norm < 0.0f) norm = 0.0f;
        if (norm > 1.0f) norm = 1.0f;
        _specGrid[col][b] = pow(norm, 0.82f);
        // Compute instantaneous wrapped phase [0..1] for symmetrical left-side Phasegram!
        import std.math : atan2;
        const float phRad = atan2(im[b0], re[b0]); // [-pi..+pi]
        _phaseGrid[col][b] = (phRad / PI_F + 1.0f) * 0.5f;
      }
    } else {
      const int col = _specHead;
      foreach (b; 0 .. SPEC_BINS) {
        const int prev = (col + SPEC_COLS - 1) % SPEC_COLS;
        _specGrid[col][b] = _specGrid[prev][b] * 0.88f;
        _phaseGrid[col][b] = _phaseGrid[prev][b];
      }
    }
    _specHead = (_specHead + 1) % SPEC_COLS;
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

      // 1. Full-Bleed Obsidian Root + Subtle Grid
      drawObsidianStageBg(canvas);

      // 2. Active Stage (MAIN Serum-style signal-chain overview OR full-bleed Detail Stage!)
      final switch (_stage) {
        case Stage.main:   drawMainOverviewStage(canvas, cropped, rect, scale); break;
        case Stage.osc:    drawHeroOscStage(canvas, cropped, rect, scale); break;
        case Stage.filter: drawHeroFilterStage(canvas, cropped, rect, scale); break;
        case Stage.env:    drawHeroEnvStage(canvas, cropped, rect, scale); break;
        case Stage.lfo:    drawHeroLfoStage(canvas, cropped, rect, scale); break;
        case Stage.fx:     drawHeroFxStage(canvas, cropped, rect, scale); break;
      }

      // 3. Persistent Right-Side Frosted-Glass Spectrogram / Phasegram (click to toggle) + Stereo Peak Meter
      drawHarmorSpectrogram(canvas, cropped, rect, scale);
      drawOutputMeter(canvas, cropped, rect, scale);

      // 4. Bottom Interactive Fade-In Gradient Keyboard
      drawInteractiveKeyboard(canvas, cropped, rect, scale);

      // 5. Chrome-Style Attached Top Tab Bar (active tab physically merges into stage below!)
      drawTopDock(canvas, cropped, rect, scale);

      // 6. Floating Frosted-Glass Control HUD (detail stages only)
      if (_stage != Stage.main) {
        drawFloatingHud(canvas, cropped, rect, scale);
      }

      // 7. Auto Dropdown / Drop-Up Frosted-Glass Popup Menu
      drawPopupMenu(canvas, cropped, rect, scale);
    }
  }

  // ===========================================================================
  // 1. Obsidian Full-Bleed Canvas Backdrop
  // ===========================================================================

  private void drawObsidianStageBg(ref Canvas c) const {
    fillBox(c, 0, 0, BASE_WIDTH, BASE_HEIGHT, colBgRoot);

    // Dreamy amethyst-indigo atmospheric aurora behind the frosted-glass decks (gives genuine glass refraction!)
    enum int G_SLICES = 22;
    const float sliceH = cast(float) BASE_HEIGHT / cast(float) G_SLICES;
    foreach (s; 0 .. G_SLICES) {
      const float t = (cast(float) s + 0.5f) / cast(float) G_SLICES;
      const float d1 = (t - 0.32f) * 2.4f;
      const float d2 = (t - 0.68f) * 2.4f;
      const float b1 = exp(-d1 * d1 * 2.0f);
      const float b2 = exp(-d2 * d2 * 2.2f);
      const ubyte a1 = cast(ubyte)(b1 * 34.0f);
      const ubyte a2 = cast(ubyte)(b2 * 24.0f);
      if (a1 > 0) {
        c.fillStyle = RGBA(132, 82, 224, a1);
        c.fillRect(0, s * sliceH, BASE_WIDTH, sliceH + 0.6f);
      }
      if (a2 > 0) {
        c.fillStyle = RGBA(62, 118, 228, a2);
        c.fillRect(0, s * sliceH, BASE_WIDTH, sliceH + 0.6f);
      }
    }

    // Ultra-subtle architectural grid
    for (float gx = 90.0f; gx < BASE_WIDTH; gx += 90.0f) {
      drawVLine(c, gx, 0, BASE_HEIGHT, RGBA(42, 44, 72, 72));
    }
    for (float gy = 96.0f; gy < KB_Y; gy += 84.0f) {
      drawHLine(c, 0, BASE_WIDTH, gy, RGBA(42, 44, 72, 72));
    }
  }

  // ===========================================================================
  // 2M. MAIN TAB — 2 Unified Seamless Frosted-Glass Decks (`SUB|OSC1|OSC2|FLT` + `ENV|LFO`)
  // ===========================================================================

  private void drawMainOverviewStage(ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale) {
    // Live ambient stereo output wave flowing behind the glass decks (visibly refracted by frosted blur!)
    drawAmbientOutputScope(c, 326.0f, 155.0f, RGBA(182, 136, 255, 48));

    const float deckX = 12.0f, deckW = 918.0f;
    const float topY  = 54.0f, topH  = 268.0f; // Upper Deck: SUB | OSC 1 | OSC 2 | FILTER
    const float botY  = 336.0f, botH = 250.0f; // Lower Tier: ENV | LFO | FX
    const RGBA divCol = RGBA(216, 206, 255, 24);
    const float dR    = 16.0f;
    char[24] buf;

    // =========================================================================
    // UPPER UNIFIED DECK (`SUB | OSC 1 | OSC 2 | FILTER`) — Clean Satin-Matte Grey Faceplate!
    // =========================================================================
    drawDeckGlassSurface(c, cropped, dirty, scale, deckX, topY, deckW, topH, 16.0f, true);

    // Column geometry: SUB (166) | OSC 1 (250) | OSC 2 (250) | FILTER (252) -> total = 918
    const float xSub = deckX;           const float wSub = 166.0f;
    const float xO1  = xSub + wSub;     const float wO1  = 250.0f;
    const float xO2  = xO1  + wO1;      const float wO2  = 250.0f;
    const float xFlt = xO2  + wO2;      const float wFlt = 252.0f;

    // Whisper-thin 1px vertical hairlines separating modules inside the single faceplate
    drawVLine(c, xO1,  topY + 14, topY + topH - 14, divCol);
    drawVLine(c, xO2,  topY + 14, topY + topH - 14, divCol);
    drawVLine(c, xFlt, topY + 14, topY + topH - 14, divCol);

    const float waveY = topY + 42.0f;
    const float waveH = 126.0f;
    const float topDialY = topY + 218.0f;

    // ---- 1. SUB (w=166) ----
    drawTxt(cropped, dirty, scale, "SUB", xSub + 14, topY + 22, 11.0f, colTextBright, HorizontalAlignment.left, VerticalAlignment.baseline);
    const int wSubWf = getIntParam(Params.oscSubWaveform, Waveform.sine);
    drawSoftWell(c, xSub + 78, topY + 9, 76, 22, 8.0f);
    drawTxtFit(cropped, dirty, scale, waveformLabel(wSubWf), xSub + 116, topY + 20, 66, 10.0f, colTextBright, HorizontalAlignment.center);
    drawFramelessOscWave(c, xSub + 14, waveY, wSub - 28, waveH, wSubWf, 1, 0.0f, 0.0f, 0.5f, false, false, 1.0f);

    const float subN = cast(float) getNormParam(Params.oscSubVol);
    drawDial(c, cropped, dirty, scale, xSub + 46, topDialY, dR, subN, false, colPurple,
             "VOL", (subN < 0.01f) ? "OFF" : fmtPct(subN * 100.0f, buf));
    drawLedToggle(c, cropped, dirty, scale, xSub + 86, topDialY - 12, 68, 24, "-1 OCT", getBoolParam(Params.oscSubOct, true), colPurple);

    // ---- 2. OSC 1 (w=250) ----
    drawTxt(cropped, dirty, scale, "OSC 1", xO1 + 14, topY + 22, 11.0f, colTextBright, HorizontalAlignment.left, VerticalAlignment.baseline);
    const int w1 = getIntParam(Params.osc1Waveform, Waveform.saw);
    drawSoftWell(c, xO1 + 154, topY + 9, 82, 22, 8.0f);
    drawTxtFit(cropped, dirty, scale, waveformLabel(w1), xO1 + 195, topY + 20, 72, 10.0f, colTextBright, HorizontalAlignment.center);

    const int uni = getIntParam(Params.osc1Unison, 1);
    const float det = cast(float) getNormParam(Params.osc1Det);
    const float fm  = cast(float) getNormParam(Params.osc1FM);
    const float pw1 = 0.08f + 0.84f * cast(float) getNormParam(Params.oscPulseWidth);
    drawFramelessOscWave(c, xO1 + 14, waveY, wO1 - 28, waveH, w1, uni, det, fm, pw1, false, false, 2.0f);

    drawDial(c, cropped, dirty, scale, xO1 + 36,  topDialY, dR, getNormParam(Params.osc1Det), false, colPurple,
             "DETUNE", fmtPct(getFloatParam(Params.osc1Det, 0.0f) * 100.0f, buf));
    drawDial(c, cropped, dirty, scale, xO1 + 95,  topDialY, dR, getNormParam(Params.osc1Unison), false, colPurple,
             "UNISON", fmtInt(uni, buf));
    drawDial(c, cropped, dirty, scale, xO1 + 154, topDialY, dR, getNormParam(Params.osc1FM), false, colPurple,
             "FM", fmtFloat1(getFloatParam(Params.osc1FM, 0.0f), buf));
    drawDial(c, cropped, dirty, scale, xO1 + 213, topDialY, dR, getNormParam(Params.oscPulseWidth), true, colPurple,
             "PW", fmtPct(getFloatParam(Params.oscPulseWidth, 0.5f) * 100.0f, buf));

    // ---- 3. OSC 2 (w=250) ----
    drawTxt(cropped, dirty, scale, "OSC 2", xO2 + 14, topY + 22, 11.0f, colTextBright, HorizontalAlignment.left, VerticalAlignment.baseline);
    const bool sy2 = getBoolParam(Params.osc2Sync, false);
    const bool rg2 = getBoolParam(Params.osc2Ring, false);
    drawHoverBtn(c, xO2 + 64, topY + 9, 44, 22, 7.0f);
    fillCircle(c, xO2 + 72, topY + 20, 2.0f, sy2 ? colPurple : colLedOff);
    drawTxtFit(cropped, dirty, scale, "SYN", xO2 + 92, topY + 20, 28, 9.5f, sy2 ? colTextBright : colTextMuted, HorizontalAlignment.center);
    drawHoverBtn(c, xO2 + 110, topY + 9, 44, 22, 7.0f);
    fillCircle(c, xO2 + 118, topY + 20, 2.0f, rg2 ? colPurple : colLedOff);
    drawTxtFit(cropped, dirty, scale, "RNG", xO2 + 138, topY + 20, 28, 9.5f, rg2 ? colTextBright : colTextMuted, HorizontalAlignment.center);

    const int w2 = getIntParam(Params.osc2Waveform, Waveform.pulse);
    drawSoftWell(c, xO2 + 158, topY + 9, 78, 22, 8.0f);
    drawTxtFit(cropped, dirty, scale, waveformLabel(w2), xO2 + 197, topY + 20, 68, 10.0f, colTextBright, HorizontalAlignment.center);

    drawFramelessOscWave(c, xO2 + 14, waveY, wO2 - 28, waveH, w2, 1, 0.0f, 0.0f, 0.5f, sy2, rg2, 2.0f);

    drawDial(c, cropped, dirty, scale, xO2 + 36,  topDialY, dR, getNormParam(Params.osc2Pitch), true, colPurple,
             "PITCH", fmtSignedInt(getIntParam(Params.osc2Pitch, 0), "st", buf));
    drawDial(c, cropped, dirty, scale, xO2 + 95,  topDialY, dR, getNormParam(Params.osc2Fine), true, colPurple,
             "FINE", fmtSignedFloat(getFloatParam(Params.osc2Fine, 0.0f), "c", buf));
    drawDial(c, cropped, dirty, scale, xO2 + 154, topDialY, dR, getNormParam(Params.oscMix), false, colPurple,
             "MIX", fmtPct(getFloatParam(Params.oscMix, 0.35f) * 100.0f, buf));
    const float ph = getFloatParam(Params.oscPhase, 0.0f);
    drawDial(c, cropped, dirty, scale, xO2 + 213, topDialY, dR, getNormParam(Params.oscPhase), false, colPurple,
             "PHASE", (ph < 1.0f) ? "FREE" : fmtDeg(ph, buf));

    // ---- 4. FILTER (w=252) ----
    drawTxt(cropped, dirty, scale, "FILTER", xFlt + 14, topY + 22, 11.0f, colTextBright, HorizontalAlignment.left, VerticalAlignment.baseline);
    const int fk = getIntParam(Params.filterKind, FilterKind.LP24);
    drawSoftWell(c, xFlt + 154, topY + 9, 84, 22, 8.0f);
    drawTxtFit(cropped, dirty, scale, filterLabel(fk), xFlt + 196, topY + 20, 74, 10.0f, colTextBright, HorizontalAlignment.center);

    drawFramelessFilterCurve(c, cropped, dirty, scale, xFlt + 14, waveY, wFlt - 28, waveH);

    // Draw rose-red modulation range arc on CUTOFF dial when Filter Env / LFO->FLT is active!
    const float cutDialMod = evalFilterModSpan(cast(float) getNormParam(Params.filterEnvAmount) * 2.0f - 1.0f);
    if (fabs(cutDialMod) > 0.015f) {
      const float baseN = cast(float) getNormParam(Params.filterCutoff);
      float endN = baseN + cutDialMod;
      if (endN < 0.0f) endN = 0.0f; if (endN > 1.0f) endN = 1.0f;
      const float a0 = 0.75f * PI_F + baseN * 1.50f * PI_F;
      const float a1 = 0.75f * PI_F + endN  * 1.50f * PI_F;
      drawArc(c, xFlt + 36, topDialY, dR + 3.2f, (a0 < a1) ? a0 : a1, (a0 < a1) ? a1 : a0,
              RGBA(colModRed.r, colModRed.g, colModRed.b, 210), 1.8f);
    }
    const float cutHz = 24.0f * pow(800.0f, cast(float) getNormParam(Params.filterCutoff));
    drawDial(c, cropped, dirty, scale, xFlt + 36,  topDialY, dR, getNormParam(Params.filterCutoff), false, colPurple,
             "CUTOFF", fmtFreq(cutHz, buf));
    drawDial(c, cropped, dirty, scale, xFlt + 96,  topDialY, dR, getNormParam(Params.filterQ), false, colPurple,
             "RESO", fmtPct(cast(float) getNormParam(Params.filterQ) * 100.0f, buf));
    drawDial(c, cropped, dirty, scale, xFlt + 156, topDialY, dR, getNormParam(Params.filterEnvAmount), true, colPurple,
             "ENV", fmtPct(getFloatParam(Params.filterEnvAmount, 0.0f) * 100.0f, buf));
    drawDial(c, cropped, dirty, scale, xFlt + 216, topDialY, dR, getNormParam(Params.saturation), false, colPurple,
             "DRIVE", fmtPct(cast(float) getNormParam(Params.saturation) * 100.0f, buf));

    // =========================================================================
    // LOWER TIER (`ENV` | `LFO` | `FX`) — Frameless on obsidian glass (918px: 312 | 304 | 302)
    // =========================================================================
    fillBox(c, deckX + 10, topY + topH, deckW - 20, 12.0f, RGBA(4, 4, 10, 145));

    const float gBotY = 336.0f, gBotH = 250.0f;
    const float subSeamY = gBotY + 30.0f;

    const float wEnv = 312.0f, wLfo = 304.0f, wFx = 302.0f;
    const float xEnv = deckX;
    const float xLfo = xEnv + wEnv;
    const float xFx  = xLfo + wLfo;
    drawVLine(c, xLfo, gBotY + 8, gBotY + gBotH - 8, divCol);
    drawVLine(c, xFx,  gBotY + 8, gBotY + gBotH - 8, divCol);

    const float modCurveY = gBotY + 42.0f;
    const float modCurveH = 110.0f;
    const float botDialY  = gBotY + 202.0f;

    // ---- 1. ENV (`AMP | FLT | MOD`) ----
    drawTxt(cropped, dirty, scale, "ENV", xEnv + 12, gBotY + 20, 11.0f, colTextMuted, HorizontalAlignment.left, VerticalAlignment.baseline);
    static immutable string[3] eTabs = ["AMP", "FLT", "MOD"];
    const float envTabStart = xEnv + 56.0f;
    const float envActX = envTabStart + cast(float)(cast(int) _envSub) * 54.0f;
    drawSubTabSeam(c, xEnv + 10, xEnv + wEnv - 10, subSeamY, envActX, 50.0f);
    foreach (i; 0 .. 3) {
      drawSubTab(c, cropped, dirty, scale, envTabStart + cast(float) i * 54.0f, gBotY + 6, 50, 24, eTabs[i], _envSub == cast(EnvSub) i);
    }
    if (_envSub == EnvSub.mod) {
      drawSoftWell(c, xEnv + 228, gBotY + 6, 72, 20, 7.0f);
      drawTxtFit(cropped, dirty, scale, menvDestLabel(getIntParam(Params.menvDest, 0)), xEnv + 264, gBotY + 16, 62, 9.5f, colTextBright, HorizontalAlignment.center);
    }

    drawFramelessEnvCurve(c, cropped, dirty, scale, xEnv + 14, modCurveY, wEnv - 28, modCurveH);

    if (_envSub == EnvSub.amp) {
      drawDial(c, cropped, dirty, scale, xEnv + 42,  botDialY, dR, getNormParam(Params.ampAttack), false, colPurple,
               "ATK", fmtSec(getFloatParam(Params.ampAttack, 0.01f) - ParamBuilder.logBias, buf));
      drawDial(c, cropped, dirty, scale, xEnv + 118, botDialY, dR, getNormParam(Params.ampDecay), false, colPurple,
               "DEC", fmtSec(getFloatParam(Params.ampDecay, 0.1f) - ParamBuilder.logBias, buf));
      drawDial(c, cropped, dirty, scale, xEnv + 194, botDialY, dR, getNormParam(Params.ampSustain), false, colPurple,
               "SUS", fmtPct(cast(float) getNormParam(Params.ampSustain) * 100.0f, buf));
      drawDial(c, cropped, dirty, scale, xEnv + 270, botDialY, dR, getNormParam(Params.ampRelease), false, colPurple,
               "REL", fmtSec(getFloatParam(Params.ampRelease, 0.05f) - ParamBuilder.logBias, buf));
    } else if (_envSub == EnvSub.filter) {
      drawDial(c, cropped, dirty, scale, xEnv + 42,  botDialY, dR, getNormParam(Params.filterAttack), false, colPurple,
               "ATK", fmtSec(getFloatParam(Params.filterAttack, 0.01f) - ParamBuilder.logBias, buf));
      drawDial(c, cropped, dirty, scale, xEnv + 118, botDialY, dR, getNormParam(Params.filterDecay), false, colPurple,
               "DEC", fmtSec(getFloatParam(Params.filterDecay, 0.2f) - ParamBuilder.logBias, buf));
      drawDial(c, cropped, dirty, scale, xEnv + 194, botDialY, dR, getNormParam(Params.filterSustain), false, colPurple,
               "SUS", fmtPct(cast(float) getNormParam(Params.filterSustain) * 100.0f, buf));
      drawDial(c, cropped, dirty, scale, xEnv + 270, botDialY, dR, getNormParam(Params.filterRelease), false, colPurple,
               "REL", fmtSec(getFloatParam(Params.filterRelease, 0.1f) - ParamBuilder.logBias, buf));
    } else {
      drawDial(c, cropped, dirty, scale, xEnv + 66,  botDialY, dR, getNormParam(Params.menvAttack), false, colPurple,
               "ATK", fmtSec(getFloatParam(Params.menvAttack, 0.01f) - ParamBuilder.logBias, buf));
      drawDial(c, cropped, dirty, scale, xEnv + 156, botDialY, dR, getNormParam(Params.menvDecay), false, colPurple,
               "DEC", fmtSec(getFloatParam(Params.menvDecay, 0.1f) - ParamBuilder.logBias, buf));
      drawDial(c, cropped, dirty, scale, xEnv + 246, botDialY, dR, getNormParam(Params.menvAmount), true, colPurple,
               "AMT", fmtPct(getFloatParam(Params.menvAmount, 0.0f) * 100.0f, buf));
    }

    // ---- 2. LFO (`LFO 1 | LFO 2`) ----
    const bool isL1 = (_lfoSub == 0);
    const float lfoActX = isL1 ? (xLfo + 14.0f) : (xLfo + 74.0f);
    drawSubTabSeam(c, xLfo + 10, xLfo + wLfo - 10, subSeamY, lfoActX, 56.0f);
    drawSubTab(c, cropped, dirty, scale, xLfo + 14, gBotY + 6, 56, 24, "LFO 1", isL1);
    drawSubTab(c, cropped, dirty, scale, xLfo + 74, gBotY + 6, 56, 24, "LFO 2", !isL1);

    const int lWf = getIntParam(isL1 ? Params.lfo1Wave : Params.lfo2Wave, 0);
    const int lDs = getIntParam(isL1 ? Params.lfo1Dest : Params.lfo2Dest, 2);
    drawSoftWell(c, xLfo + 178, gBotY + 6, 54, 20, 7.0f);
    drawTxtFit(cropped, dirty, scale, waveformShortLabel(lWf), xLfo + 205, gBotY + 16, 46, 9.5f, colTextBright, HorizontalAlignment.center);
    drawSoftWell(c, xLfo + 236, gBotY + 6, 56, 20, 7.0f);
    drawTxtFit(cropped, dirty, scale, lfoDestLabel(lDs), xLfo + 264, gBotY + 16, 48, 9.5f, colTextBright, HorizontalAlignment.center);

    const int pSpd = isL1 ? Params.lfo1Speed : Params.lfo2Speed;
    const int pAmt = isL1 ? Params.lfo1Amount : Params.lfo2Amount;
    const int pSyn = isL1 ? Params.lfo1Sync : Params.lfo2Sync;
    const int pMul = isL1 ? Params.lfo1Mul : Params.lfo2Mul;
    drawFramelessLfoCurve(c, cropped, dirty, scale, xLfo + 14, modCurveY, wLfo - 28, modCurveH, lWf,
                          cast(float) getNormParam(pAmt), 0.25f + 2.5f * cast(float) getNormParam(pSpd));

    drawDial(c, cropped, dirty, scale, xLfo + 52,  botDialY, dR, getNormParam(pSpd), false, colPurple,
             "SPEED", fmtPct(cast(float) getNormParam(pSpd) * 100.0f, buf));
    drawDial(c, cropped, dirty, scale, xLfo + 132, botDialY, dR, getNormParam(pAmt), false, colPurple,
             "AMT", fmtPct(cast(float) getNormParam(pAmt) * 100.0f, buf));
    drawLedToggle(c, cropped, dirty, scale, xLfo + 192, botDialY - 14, 96, 24, "SYNC", getBoolParam(pSyn, true), colPurple);
    drawSoftWell(c, xLfo + 192, botDialY + 13, 96, 24, 8.0f);
    drawTxtFit(cropped, dirty, scale, mulLabel(getIntParam(pMul, 0)), xLfo + 240, botDialY + 25, 82, 10.0f, colTextBright, HorizontalAlignment.center);

    // ---- 3. FX (Per-tab Power icon ⏻ + `CHR | DLY | FX | EQ` Chrome tabs + dedicated FX/EQ visuals!) ----
    const int fxIdx = (_fxSub >= 0 && _fxSub < 4) ? _fxSub : 0;
    const bool fxActive = isFxSubActive(fxIdx);
    drawHoverBtn(c, xFx + 6, gBotY + 7, 20, 20, 6.0f);
    drawPowerIcon(c, xFx + 16, gBotY + 17, 5.0f, fxActive ? colPurple : colTextDim);
    drawTxt(cropped, dirty, scale, "FX", xFx + 29, gBotY + 20, 10.5f, colTextMuted, HorizontalAlignment.left, VerticalAlignment.baseline);

    static immutable string[4] fxT = ["CHR", "DLY", "FX", "EQ"];
    const float fxTabStart = xFx + 50.0f;
    const float fxTabW = 40.0f;
    const float fxTabStep = 42.0f;
    const float fxActX = fxTabStart + cast(float) fxIdx * fxTabStep;
    drawSubTabSeam(c, xFx + 8, xFx + wFx - 8, subSeamY, fxActX, fxTabW);
    foreach (i; 0 .. 4) {
      drawSubTab(c, cropped, dirty, scale, fxTabStart + cast(float) i * fxTabStep, gBotY + 6, fxTabW, 24, fxT[i], fxIdx == i);
    }
    if (fxIdx == 1) {
      drawSoftWell(c, xFx + 224, gBotY + 6, 68, 20, 7.0f);
      drawTxtFit(cropped, dirty, scale, delayLabel(getIntParam(Params.delayKind, 0)), xFx + 258, gBotY + 16, 60, 9.5f, colTextBright, HorizontalAlignment.center);
    } else if (fxIdx == 2) {
      drawSoftWell(c, xFx + 224, gBotY + 6, 68, 20, 7.0f);
      drawTxtFit(cropped, dirty, scale, effectLabel(getIntParam(Params.effectKind, 0)), xFx + 258, gBotY + 16, 60, 9.5f, colTextBright, HorizontalAlignment.center);
    }

    drawFramelessFxVisualizer(c, cropped, dirty, scale, xFx + 14, modCurveY, wFx - 28, modCurveH, fxIdx);

    if (fxIdx == 0) {
      drawDial(c, cropped, dirty, scale, xFx + 42,  botDialY, dR, getNormParam(Params.chorusDepth), false, colPurple,
               "DEPTH", fmtPct(getFloatParam(Params.chorusDepth, 0.5f) * 100.0f, buf));
      drawDial(c, cropped, dirty, scale, xFx + 116, botDialY, dR, getNormParam(Params.chorusRate), false, colPurple,
               "RATE", fmtHz1(getFloatParam(Params.chorusRate, 0.8f), buf));
      drawDial(c, cropped, dirty, scale, xFx + 190, botDialY, dR, getNormParam(Params.chorusFeedback), true, colPurple,
               "FDBK", fmtPct(getFloatParam(Params.chorusFeedback, 0.0f) * 100.0f, buf));
      drawDial(c, cropped, dirty, scale, xFx + 264, botDialY, dR, getNormParam(Params.chorusLevel), false, colPurple,
               "LEVEL", fmtDb1(getFloatParam(Params.chorusLevel, 0.0f), buf));
    } else if (fxIdx == 1) {
      drawDial(c, cropped, dirty, scale, xFx + 42,  botDialY, dR, getNormParam(Params.delayTime), false, colPurple,
               "TIME", fmtPct(cast(float) getNormParam(Params.delayTime) * 100.0f, buf));
      drawDial(c, cropped, dirty, scale, xFx + 116, botDialY, dR, getNormParam(Params.delayFeedback), false, colPurple,
               "FDBK", fmtPct(getFloatParam(Params.delayFeedback, 0.0f) * 100.0f, buf));
      drawDial(c, cropped, dirty, scale, xFx + 190, botDialY, dR, getNormParam(Params.delayTone), true, colPurple,
               "TONE", fmtSignedFloat(getFloatParam(Params.delayTone, 0.0f) * 100.0f, "%", buf));
      drawDial(c, cropped, dirty, scale, xFx + 264, botDialY, dR, getNormParam(Params.delayMix), false, colPurple,
               "MIX", fmtPct(getFloatParam(Params.delayMix, 0.0f) * 100.0f, buf));
    } else if (fxIdx == 2) {
      drawDial(c, cropped, dirty, scale, xFx + 42,  botDialY, dR, getNormParam(Params.effectCtrl1), false, colPurple,
               "CTRL 1", fmtPct(getFloatParam(Params.effectCtrl1, 0.5f) * 100.0f, buf));
      drawDial(c, cropped, dirty, scale, xFx + 116, botDialY, dR, getNormParam(Params.effectCtrl2), false, colPurple,
               "CTRL 2", fmtPct(getFloatParam(Params.effectCtrl2, 0.5f) * 100.0f, buf));
      drawDial(c, cropped, dirty, scale, xFx + 190, botDialY, dR, getNormParam(Params.effectMix), false, colPurple,
               "MIX", fmtPct(getFloatParam(Params.effectMix, 0.0f) * 100.0f, buf));
      drawDial(c, cropped, dirty, scale, xFx + 264, botDialY, dR, getNormParam(Params.eqTone), true, colPurple,
               "TONE", fmtSignedFloat(getFloatParam(Params.eqTone, 0.0f) * 100.0f, "%", buf));
    } else {
      drawDial(c, cropped, dirty, scale, xFx + 42,  botDialY, dR, getNormParam(Params.eqFreq), false, colPurple,
               "FREQ", fmtPct(cast(float) getNormParam(Params.eqFreq) * 100.0f, buf));
      drawDial(c, cropped, dirty, scale, xFx + 116, botDialY, dR, getNormParam(Params.eqLevel), true, colPurple,
               "GAIN", fmtSignedFloat(getFloatParam(Params.eqLevel, 0.0f) * 100.0f, "%", buf));
      drawDial(c, cropped, dirty, scale, xFx + 190, botDialY, dR, getNormParam(Params.eqQ), false, colPurple,
               "Q", fmtPct(cast(float) getNormParam(Params.eqQ) * 100.0f, buf));
      drawDial(c, cropped, dirty, scale, xFx + 264, botDialY, dR, getNormParam(Params.eqTone), true, colPurple,
               "TONE", fmtSignedFloat(getFloatParam(Params.eqTone, 0.0f) * 100.0f, "%", buf));
    }
  }

  /// Horizontal seam line that breaks cleanly underneath the active Chrome-style sub-tab!
  private void drawSubTabSeam(ref Canvas c, float x0, float x1, float y, float actX, float actW) const {
    const RGBA seam = RGBA(214, 206, 255, 42);
    if (actX > x0) drawHLine(c, x0, actX, y, seam);
    if (actX + actW < x1) drawHLine(c, actX + actW, x1, y, seam);
  }

  /// Upper tier = elevated satin-matte neutral grey (2021 Synth2 tribute, ZERO gloss!).
  /// Lower tier = recessed one step below, glossy translucent frosted glass with crisp top sheen!
  private void drawDeckGlassSurface(
      ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale,
      float x, float y, float w, float h, float rad, bool upperMatteGrey) const {
    if (upperMatteGrey) {
      // Satin-matte anodized neutral grey faceplate honoring 2021 Synth2 v0.00!
      drawGlassPanel(c, x, y, w, h, RGBA(52, 54, 62, 248), RGBA(255, 255, 255, 42), rad);
      // Subtle matte machined top edge bevel (NO glossy reflection!)
      drawThickLine(c, x + rad, y + 1.0f, x + w - rad, y + 1.0f, 1.0f, RGBA(255, 255, 255, 32));
    } else {
      // Recessed glossy frosted-glass deck (real 2-pass blur + lustrous specular top reflection!)
      applyFrostedGlassBlur(cropped, dirty, scale, x + 2.0f, y + 2.0f, w - 4.0f, h - 4.0f);
      drawGlassPanel(c, x, y, w, h, RGBA(14, 15, 26, 132), RGBA(226, 218, 255, 62), rad);
      // Glossy glass top reflection band
      pathRoundedRect(c, x + 1.0f, y + 1.0f, w - 2.0f, h * 0.42f, rad);
      c.fillStyle = RGBA(240, 234, 255, 18);
      c.fill();
    }
  }

  /// Clean vector power icon (`⏻`, identical aesthetic to KDR/EQ).
  private void drawPowerIcon(ref Canvas c, float cx, float cy, float r, RGBA col) const {
    drawArc(c, cx, cy, r, -0.25f * PI_F, 1.25f * PI_F, col, 1.4f);
    drawThickLine(c, cx, cy - r - 1.2f, cx, cy - 0.8f, 1.4f, col);
  }

  /// Dedicated FX Visualizers (`CHR` multi-tap chorus ribbons, `DLY` echo taps, `FX` waveshaper/phaser!).
  private void drawFramelessFxVisualizer(
      ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale,
      float x, float y, float w, float h, int fxIdx) {
    const float midY = y + h * 0.5f;

    if (fxIdx == 0) {
      // ---- CHORUS: Multi-Tap Detuned Stereo Ribbon Visualizer ----
      const bool on = getBoolParam(Params.chorusOn, false);
      const float depth = cast(float) getNormParam(Params.chorusDepth);
      const float rate  = cast(float) getNormParam(Params.chorusRate);
      const float fdbk  = cast(float) getNormParam(Params.chorusFeedback) * 2.0f - 1.0f;
      const float lvl   = cast(float) getNormParam(Params.chorusLevel);

      // Subtle delay-spread grid & ms labels
      foreach (k; 0 .. 4) {
        const float gx = x + (cast(float) k / 3.0f) * w;
        drawVLine(c, gx, y + 6, y + h - 14, RGBA(214, 200, 255, 16));
      }
      drawHLine(c, x, x + w, midY, RGBA(214, 200, 255, 22));
      drawTxt(cropped, dirty, scale, "0ms",  x + 2,       y + h - 2, 9.0f, colTextDim, HorizontalAlignment.left, VerticalAlignment.baseline);
      drawTxt(cropped, dirty, scale, "LFO",  x + w * 0.5f, y + h - 2, 9.0f, colTextDim, HorizontalAlignment.center, VerticalAlignment.baseline);
      drawTxt(cropped, dirty, scale, "20ms", x + w - 2,   y + h - 2, 9.0f, colTextDim, HorizontalAlignment.center, VerticalAlignment.baseline);

      enum int N = 72;
      float[N] px, py;
      const float ampY = h * 0.34f * (0.45f + 0.55f * lvl);
      const int taps = on ? 5 : 1;

      foreach (tp; 0 .. taps) {
        const float rel = (taps > 1) ? ((cast(float) tp / cast(float)(taps - 1)) * 2.0f - 1.0f) : 0.0f;
        const float spread = rel * (0.08f + depth * 0.32f);
        const float modPh = cast(float)(_animTime * (0.8 + rate * 3.5)) + rel * 1.4f;
        const float yOff = rel * depth * 9.0f;
        const bool isCenter = (fabs(rel) < 0.01f);
        foreach (i; 0 .. N) {
          const float t = cast(float) i / cast(float)(N - 1);
          const float env = sin(t * PI_F);
          const float v = sin((t * 3.0f + spread + sin(modPh) * 0.08f * depth) * 2.0f * PI_F) * env;
          px[i] = x + t * w;
          py[i] = midY + yOff - v * ampY * (1.0f - fabs(rel) * 0.22f);
        }
        const RGBA col = on ? (isCenter ? colPurple : RGBA(168, 132, 255, cast(ubyte)(145 - fabs(rel) * 65)))
                            : RGBA(130, 128, 156, 95);
        foreach (i; 1 .. N) {
          if (isCenter && on) drawThickLine(c, px[i - 1], py[i - 1], px[i], py[i], 4.2f, RGBA(colPurple.r, colPurple.g, colPurple.b, 30));
          drawThickLine(c, px[i - 1], py[i - 1], px[i], py[i], isCenter ? 1.7f : 1.05f, col);
        }
      }
      // Feedback resonance shimmer dots at animated chorus tap peaks
      if (on && (fabs(fdbk) > 0.05f || depth > 0.05f)) {
        const float orbT = 0.5f + 0.28f * sin(cast(float)(_animTime * (1.0 + rate * 3.0)));
        const float ox = x + orbT * w;
        const float oy = midY - sin(orbT * 6.0f * PI_F) * sin(orbT * PI_F) * ampY;
        fillCircle(c, ox, oy, 7.5f, RGBA(colPurple.r, colPurple.g, colPurple.b, 42));
        fillCircle(c, ox, oy, 3.2f, colTextBright);
      }
    } else if (fxIdx == 1) {
      // ---- DELAY: Tempo-Synced Cascading Stereo Echo Taps ----
      const float dTime = 0.12f + 0.88f * cast(float) getNormParam(Params.delayTime);
      const float fdbk  = cast(float) getNormParam(Params.delayFeedback);
      const float mix   = cast(float) getNormParam(Params.delayMix);
      const int kind    = getIntParam(Params.delayKind, 0);
      const float baseY = y + h - 16.0f;
      const float maxH  = h - 28.0f;

      drawHLine(c, x, x + w, baseY, RGBA(214, 200, 255, 24));
      static immutable string[4] bLbls = ["0", "1/4", "1/2", "1"];
      foreach (k; 0 .. 4) {
        const float gx = x + (cast(float) k / 3.0f) * w;
        drawVLine(c, gx, y + 6, baseY, RGBA(214, 200, 255, 16));
        drawTxt(cropped, dirty, scale, bLbls[k], gx, y + h - 2, 9.0f, colTextDim,
                (k == 0) ? HorizontalAlignment.left : ((k == 3) ? HorizontalAlignment.center : HorizontalAlignment.center),
                VerticalAlignment.baseline);
      }

      // Dry impulse + 7 cascading delay echoes
      const float stepX = (0.09f + dTime * 0.17f) * w;
      const float decay = 0.35f + fdbk * 0.58f;
      float amp = 1.0f;
      foreach (tap; 0 .. 8) {
        const float tx = x + 6.0f + cast(float) tap * stepX;
        if (tx > x + w - 4.0f) break;
        const float th = amp * maxH * (tap == 0 ? 0.92f : (0.35f + 0.65f * mix));
        const bool isR = (kind == 1 || kind == 2) && ((tap % 2) == 1);
        const RGBA tCol = (tap == 0) ? colTextBright : (isR ? colPinkGlow : colPurple);
        drawThickLine(c, tx, baseY, tx, baseY - th, 2.6f, RGBA(tCol.r, tCol.g, tCol.b, cast(ubyte)(235 * amp + 20)));
        fillCircle(c, tx, baseY - th, 3.6f, tCol);
        amp *= decay;
      }
    } else if (fxIdx == 2) {
      // ---- MULTI-FX: Transfer Curve (Waveshaper/Bitcrush/Comp) or Phaser Comb ----
      const int ek = getIntParam(Params.effectKind, 0);
      const float c1 = cast(float) getNormParam(Params.effectCtrl1);
      const float c2 = cast(float) getNormParam(Params.effectCtrl2);
      const float mx = cast(float) getNormParam(Params.effectMix);

      drawHLine(c, x, x + w, midY, RGBA(214, 200, 255, 22));
      drawVLine(c, x + w * 0.5f, y + 6, y + h - 14, RGBA(214, 200, 255, 22));
      drawTxt(cropped, dirty, scale, "-1", x + 2,        y + h - 2, 9.0f, colTextDim, HorizontalAlignment.left, VerticalAlignment.baseline);
      drawTxt(cropped, dirty, scale, "0",  x + w * 0.5f, y + h - 2, 9.0f, colTextDim, HorizontalAlignment.center, VerticalAlignment.baseline);
      drawTxt(cropped, dirty, scale, "+1", x + w - 2,    y + h - 2, 9.0f, colTextDim, HorizontalAlignment.center, VerticalAlignment.baseline);

      enum int N = 72;
      float[N] px, py;
      const float ampY = h * 0.38f;
      foreach (i; 0 .. N) {
        const float t = cast(float) i / cast(float)(N - 1);
        const float inp = t * 2.0f - 1.0f;
        float outv = inp;
        if (ek == 3) { // deci (bitcrush staircase)
          const float steps = 2.0f + (1.0f - c1) * 10.0f;
          outv = round(inp * steps) / steps;
        } else if (ek == 6) { // ph3 (phaser 3-notch comb)
          const float ph = t * 3.0f * PI_F + cast(float)(_animTime * (0.8 + c1 * 2.5));
          outv = 0.65f * cos(ph) * (0.4f + 0.6f * c2);
        } else { // ad1 / ad2 / dd / comp waveshaper saturation
          const float drv = 1.0f + c1 * 8.0f;
          const float s = inp * drv;
          outv = s / (1.0f + fabs(s)); // smooth tanh-like soft clip
        }
        outv = inp * (1.0f - mx) + outv * mx;
        px[i] = x + t * w;
        py[i] = midY - outv * ampY;
      }
      foreach (i; 1 .. N) {
        drawThickLine(c, px[i - 1], py[i - 1], px[i], py[i], 4.2f, RGBA(colPurple.r, colPurple.g, colPurple.b, 30));
        drawThickLine(c, px[i - 1], py[i - 1], px[i], py[i], 1.7f, colPurple);
      }
    } else {
      // ---- EQ: Parametric Bell + Tilt Tone Curve Visualizer ----
      const float fN = cast(float) getNormParam(Params.eqFreq);
      const float gN = cast(float) getNormParam(Params.eqLevel) * 2.0f - 1.0f;
      const float qN = 0.15f + 0.85f * cast(float) getNormParam(Params.eqQ);
      const float tN = cast(float) getNormParam(Params.eqTone) * 2.0f - 1.0f;

      drawHLine(c, x, x + w, midY, RGBA(214, 200, 255, 24));
      static immutable string[3] eqLbls = ["100", "1k", "10k"];
      foreach (k; 0 .. 3) {
        const float gx = x + (0.20f + cast(float) k * 0.30f) * w;
        drawVLine(c, gx, y + 6, y + h - 14, RGBA(214, 200, 255, 16));
        drawTxt(cropped, dirty, scale, eqLbls[k], gx, y + h - 2, 9.0f, colTextDim, HorizontalAlignment.center, VerticalAlignment.baseline);
      }

      enum int N = 72;
      float[N] px, py;
      const float sigma = 0.24f - qN * 0.16f;
      foreach (i; 0 .. N) {
        const float t = cast(float) i / cast(float)(N - 1);
        const float d = (t - fN) / (sigma > 0.04f ? sigma : 0.04f);
        const float bell = gN * exp(-d * d * 0.8f);
        const float tilt = tN * (t - 0.5f) * 0.85f;
        float v = bell + tilt;
        if (v < -1.0f) v = -1.0f; if (v > 1.0f) v = 1.0f;
        px[i] = x + t * w;
        py[i] = midY - v * (h * 0.36f);
      }
      drawGradientCurveFill(c, px[], py[], midY, colPurple, 54.0f);
      foreach (i; 1 .. N) {
        drawThickLine(c, px[i - 1], py[i - 1], px[i], py[i], 4.2f, RGBA(colPurple.r, colPurple.g, colPurple.b, 30));
        drawThickLine(c, px[i - 1], py[i - 1], px[i], py[i], 1.7f, colPurple);
      }
    }
  }

  /// Chrome-style open-bottom attached sub-tab (`AMP | FLT | MOD`, `LFO 1 | LFO 2`, `CHR | DLY | FX`).
  private void drawSubTab(
      ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale,
      float x, float y, float w, float h, string label, bool active) {
    if (active) {
      const float r = 7.0f;
      const float sc = (_renderScale > 0.0f) ? _renderScale : 1.0f;
      const float bw = physBorder(sc);
      const RGBA rim = RGBA(214, 206, 255, 58);

      // Open-bottom tab body with subtle top glass sheen + glowing purple top hairline
      c.beginPath();
      c.moveTo(x, y + h);
      c.lineTo(x, y + r);
      enum int COR = 5;
      foreach (k; 0 .. COR + 1) {
        const float a = PI_F + 0.5f * PI_F * (cast(float) k / cast(float) COR);
        c.lineTo((x + r) + cos(a) * r, (y + r) + sin(a) * r);
      }
      foreach (k; 0 .. COR + 1) {
        const float a = 1.5f * PI_F + 0.5f * PI_F * (cast(float) k / cast(float) COR);
        c.lineTo((x + w - r) + cos(a) * r, (y + r) + sin(a) * r);
      }
      c.lineTo(x + w, y + h);
      c.closePath();
      c.fillStyle = RGBA(182, 136, 255, 16);
      c.fill();

      // Open-bottom border (top + left + right + top corners ONLY!)
      drawThickLine(c, x + r, y + bw * 0.5f, x + w - r, y + bw * 0.5f, bw, rim);
      drawThickLine(c, x + bw * 0.5f, y + r, x + bw * 0.5f, y + h + 0.5f, bw, rim);
      drawThickLine(c, x + w - bw * 0.5f, y + r, x + w - bw * 0.5f, y + h + 0.5f, bw, rim);
      drawArc(c, x + r, y + r, r - bw * 0.5f, PI_F, 1.5f * PI_F, rim, bw);
      drawArc(c, x + w - r, y + r, r - bw * 0.5f, 1.5f * PI_F, 2.0f * PI_F, rim, bw);

      drawThickLine(c, x + r + 1.0f, y + 1.4f, x + w - r - 1.0f, y + 1.4f, 1.6f, colPurple);
      drawTxtFit(cropped, dirty, scale, label, x + w * 0.5f, y + h * 0.5f + 1.0f, w - 8, 10.0f, colTextBright, HorizontalAlignment.center);
    } else {
      drawHoverBtn(c, x, y + 2, w, h - 4, 7.0f);
      drawTxtFit(cropped, dirty, scale, label, x + w * 0.5f, y + h * 0.5f + 1.0f, w - 8, 10.0f, colTextMuted, HorizontalAlignment.center);
    }
  }

  /// Multi-layer KDR/EQ-style distance-fade gradient curtain between a curve and baseline!
  /// Brightest right next to the luminous curve, melting smoothly into the background toward baseY.
  private static void drawGradientCurveFill(
      ref Canvas c, const(float)[] px, const(float)[] py, float baseY, RGBA col, float maxAlpha = 58.0f) {
    if (px.length < 2) return;
    enum int BANDS = 5;
    foreach (b; 0 .. BANDS) {
      const float t0 = cast(float) b / cast(float) BANDS;
      const float t1 = cast(float)(b + 1) / cast(float) BANDS;
      const float falloff = (1.0f - t0) * (1.0f - t0); // smooth quadratic fade away from curve!
      const ubyte a = cast(ubyte)(maxAlpha * falloff);
      if (a < 2) continue;
      c.beginPath();
      foreach (i; 0 .. px.length) {
        const float y0 = py[i] + (baseY - py[i]) * t0;
        if (i == 0) c.moveTo(px[i], y0); else c.lineTo(px[i], y0);
      }
      for (int i = cast(int) px.length - 1; i >= 0; --i) {
        const float y1 = py[i] + (baseY - py[i]) * t1;
        c.lineTo(px[i], y1);
      }
      c.closePath();
      c.fillStyle = RGBA(col.r, col.g, col.b, a);
      c.fill();
    }
  }

  /// Frameless luminous purple oscillator wave with subtle architectural grid + distance-fade gradient!
  private void drawFramelessOscWave(
      ref Canvas c, float x, float y, float w, float h,
      int wf, int uni, float det, float fm, float pw, bool syncOn, bool ringOn, float cycles) {
    const float topY = y + 8.0f, botY = y + h - 8.0f;
    const float midY = y + h * 0.5f, ampY = h * 0.38f;

    // Subtle KDR/EQ-style architectural grid behind every oscillator waveform!
    drawHLine(c, x, x + w, topY, RGBA(225, 220, 255, 16));
    drawHLine(c, x, x + w, midY, RGBA(225, 220, 255, 28));
    drawHLine(c, x, x + w, botY, RGBA(225, 220, 255, 16));
    foreach (k; 1 .. 4) {
      drawVLine(c, x + (cast(float) k * 0.25f) * w, topY, botY, RGBA(225, 220, 255, 16));
    }

    const int voices = (uni > 1) ? ((uni > 7) ? 7 : uni) : 1;
    enum int N = 88;
    float[N] px, py;

    // ---- Unison & Live Modulated OSC Waveforms ----
    if (voices > 1) {
      foreach (v; 0 .. voices) {
        const float rel = (cast(float) v / cast(float)(voices - 1)) * 2.0f - 1.0f;
        if (fabs(rel) < 0.01f) continue;
        const float phOff = rel * (0.04f + det * 0.22f) + cast(float)(_animTime * 0.14 * rel);
        foreach (i; 0 .. N) {
          const float t = cast(float) i / cast(float)(N - 1);
          float ph = t * cycles + phOff;
          if (fm > 0.005f) ph += sin(t * 4.0f * PI_F) * fm * 0.5f;
          px[i] = x + t * w;
          py[i] = midY - sampleWaveform(wf, ph, pw) * ampY * 0.88f;
        }
        // Distinct rose-red color for detuned Unison side voices so Unison spread pops cleanly!
        const float edgeW = fabs(rel);
        const RGBA uCol = RGBA(
          cast(ubyte)(182.0f + edgeW * (255.0f - 182.0f)),
          cast(ubyte)(136.0f + edgeW * ( 88.0f - 136.0f)),
          cast(ubyte)(255.0f + edgeW * (126.0f - 255.0f)),
          cast(ubyte)(115.0f - edgeW * 35.0f));
        foreach (i; 1 .. N) drawThickLine(c, px[i - 1], py[i - 1], px[i], py[i], 1.1f, uCol);
      }
    }

    // Check if LFO modulates PW/FM/Pitch so we can animate a live rose-red modulated ghost!
    const float lfoModOsc = evalLiveLfoModForOsc();
    if (fabs(lfoModOsc) > 0.01f) {
      const float pwMod = (pw + lfoModOsc * 0.18f < 0.08f) ? 0.08f : ((pw + lfoModOsc * 0.18f > 0.92f) ? 0.92f : (pw + lfoModOsc * 0.18f));
      const float fmMod = (fm + lfoModOsc * 0.22f < 0.0f) ? 0.0f : (fm + lfoModOsc * 0.22f);
      foreach (i; 0 .. N) {
        const float t = cast(float) i / cast(float)(N - 1);
        float ph = t * cycles + lfoModOsc * 0.10f;
        if (syncOn) ph = (t * cycles - cast(int)(t * cycles)) * (1.45f + lfoModOsc * 0.25f);
        if (fmMod > 0.005f) ph += sin(t * 4.0f * PI_F) * fmMod * 0.5f;
        float v = sampleWaveform(wf, ph, pwMod);
        if (ringOn) v *= sin(t * 4.0f * PI_F);
        px[i] = x + t * w;
        py[i] = midY - v * ampY;
      }
      foreach (i; 1 .. N) drawThickLine(c, px[i - 1], py[i - 1], px[i], py[i], 1.25f, RGBA(colModRed.r, colModRed.g, colModRed.b, 125));
    }

    foreach (i; 0 .. N) {
      const float t = cast(float) i / cast(float)(N - 1);
      float ph = t * cycles;
      if (syncOn) ph = (t * cycles - cast(int)(t * cycles)) * 1.45f;
      if (fm > 0.005f) ph += sin(t * 4.0f * PI_F) * fm * 0.5f;
      float v = sampleWaveform(wf, ph, pw);
      if (ringOn) v *= sin(t * 4.0f * PI_F);
      px[i] = x + t * w;
      py[i] = midY - v * ampY;
    }
    drawGradientCurveFill(c, px[], py[], midY, colPurple, 64.0f);
    foreach (i; 1 .. N) {
      drawThickLine(c, px[i - 1], py[i - 1], px[i], py[i], 4.6f, RGBA(colPurple.r, colPurple.g, colPurple.b, 32));
      drawThickLine(c, px[i - 1], py[i - 1], px[i], py[i], 1.7f, colPurple);
    }
  }

  /// Frameless KDR/EQ-style Filter response with log frequency markers + subtle Phase Response curve!
  private void drawFramelessFilterCurve(ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale,
                                        float x, float y, float w, float h) {
    const float zeroY = y + h * 0.48f;
    drawHLine(c, x, x + w, zeroY, RGBA(214, 200, 255, 24));

    // Minimal log frequency grid (`100`, `1k`, `10k`)
    static immutable float[3] fTicks = [100.0f, 1000.0f, 10000.0f];
    static immutable string[3] fLbls = ["100", "1k", "10k"];
    foreach (i, f; fTicks) {
      const float tx = x + (log(f / 20.0f) / log(1000.0f)) * w;
      drawVLine(c, tx, y + 4, y + h - 14, RGBA(214, 200, 255, 16));
      drawTxt(cropped, dirty, scale, fLbls[i], tx, y + h - 2.0f, 9.5f, colTextDim,
              HorizontalAlignment.center, VerticalAlignment.baseline);
    }

    const int fk = getIntParam(Params.filterKind, FilterKind.LP24);
    const float cutN = cast(float) getNormParam(Params.filterCutoff);
    const float qN   = cast(float) getNormParam(Params.filterQ);
    const float envAmt = cast(float) getNormParam(Params.filterEnvAmount) * 2.0f - 1.0f;
    const float cutF = 24.0f * pow(800.0f, cutN);

    // Dynamic EQ-style modulation excursion (Filter Env + LFO -> FLT!)
    const float fltModSpan = evalFilterModSpan(envAmt);
    const float fltModLive = evalFilterModLive(envAmt);

    enum int N = 96;
    float[N] px, py, phY, modY;
    foreach (i; 0 .. N) {
      const float t = cast(float) i / cast(float)(N - 1);
      const float f = 20.0f * pow(1000.0f, t);
      const float db = evalFilterMagDb(fk, f, cutF, qN);
      const float deg = evalFilterPhaseDeg(fk, f, cutF, qN);
      px[i] = x + t * w;
      float yy = zeroY - (db / 24.0f) * (h * 0.42f);
      if (yy < y + 6.0f) yy = y + 6.0f;
      if (yy > y + h - 14.0f) yy = y + h - 14.0f;
      py[i] = yy;
      phY[i] = zeroY - (deg / 180.0f) * (h * 0.36f);

      float mCutN = cutN + fltModLive;
      if (mCutN < 0.0f) mCutN = 0.0f; if (mCutN > 1.0f) mCutN = 1.0f;
      const float mCutF = 24.0f * pow(800.0f, mCutN);
      float myy = zeroY - (evalFilterMagDb(fk, f, mCutF, qN) / 24.0f) * (h * 0.42f);
      if (myy < y + 6.0f) myy = y + 6.0f;
      if (myy > y + h - 14.0f) myy = y + h - 14.0f;
      modY[i] = myy;
    }

    // Subtle KDR/EQ-inspired Phase Response trace floating gently behind the magnitude curve!
    foreach (i; 1 .. N) {
      if (fabs(phY[i] - phY[i - 1]) < h * 0.45f) {
        drawThickLine(c, px[i - 1], phY[i - 1], px[i], phY[i], 1.1f, RGBA(130, 198, 255, 92));
      }
    }

    drawGradientCurveFill(c, px[], py[], y + h - 14.0f, colPurple, 60.0f);

    // KDR/EQ Dynamic-EQ-style rose-red modulation ribbon between static curve & animated modulated curve!
    if (fabs(fltModSpan) > 0.015f) {
      c.beginPath();
      foreach (i; 0 .. N) {
        if (i == 0) c.moveTo(px[i], py[i]); else c.lineTo(px[i], py[i]);
      }
      for (int i = N - 1; i >= 0; --i) c.lineTo(px[i], modY[i]);
      c.closePath();
      c.fillStyle = RGBA(colModRed.r, colModRed.g, colModRed.b, 56);
      c.fill();
      foreach (i; 1 .. N) {
        drawThickLine(c, px[i - 1], modY[i - 1], px[i], modY[i], 1.5f, RGBA(colModRed.r, colModRed.g, colModRed.b, 215));
      }
    }

    foreach (i; 1 .. N) {
      drawThickLine(c, px[i - 1], py[i - 1], px[i], py[i], 4.6f, RGBA(colPurple.r, colPurple.g, colPurple.b, 32));
      drawThickLine(c, px[i - 1], py[i - 1], px[i], py[i], 1.7f, colPurple);
    }
    const float nx = x + (log(cutF / 20.0f) / log(1000.0f)) * w;
    float ny = zeroY - (evalFilterMagDb(fk, cutF, cutF, qN) / 24.0f) * (h * 0.42f);
    if (ny < y + 8.0f) ny = y + 8.0f;
    if (ny > y + h - 16.0f) ny = y + h - 16.0f;

    // Animated rose-red modulation orb & sweep guide line on Filter!
    if (fabs(fltModSpan) > 0.015f) {
      float mCutN = cutN + fltModLive;
      if (mCutN < 0.0f) mCutN = 0.0f; if (mCutN > 1.0f) mCutN = 1.0f;
      const float mCutF = 24.0f * pow(800.0f, mCutN);
      const float mnx = x + (log(mCutF / 20.0f) / log(1000.0f)) * w;
      drawThickLine(c, nx, ny, mnx, ny, 2.0f, RGBA(colModRed.r, colModRed.g, colModRed.b, 180));
      fillCircle(c, mnx, ny, 6.0f, RGBA(colModRed.r, colModRed.g, colModRed.b, 55));
      fillCircle(c, mnx, ny, 3.0f, colModRed);
    }

    fillCircle(c, nx, ny, 9.0f, RGBA(colPurple.r, colPurple.g, colPurple.b, 42));
    fillCircle(c, nx, ny, 4.5f, colPurple);
    strokeCircle(c, nx, ny, 5.5f, colTextBright, 1.1f);
  }

  /// Helper: returns total signed filter cutoff modulation span (Env + LFO->FLT) in normalized units.
  private float evalFilterModSpan(float envAmtSigned) {
    float span = envAmtSigned * 0.32f;
    if (getIntParam(Params.lfo1Dest, 0) == 2) span += cast(float) getNormParam(Params.lfo1Amount) * 0.25f;
    if (getIntParam(Params.lfo2Dest, 0) == 2) span += cast(float) getNormParam(Params.lfo2Amount) * 0.25f;
    return span;
  }

  /// Helper: returns live animated filter cutoff modulation offset in normalized units.
  private float evalFilterModLive(float envAmtSigned) {
    double cyc = _animTime * 0.42;
    cyc -= cast(int) cyc;
    const float envShape = (cyc < 0.15) ? cast(float)(cyc / 0.15) : exp(-cast(float)(cyc - 0.15) * 2.8f);
    float live = envAmtSigned * 0.32f * envShape;
    if (getIntParam(Params.lfo1Dest, 0) == 2) {
      const float amt = cast(float) getNormParam(Params.lfo1Amount);
      const float spd = 0.25f + 2.5f * cast(float) getNormParam(Params.lfo1Speed);
      live += amt * 0.22f * sampleWaveform(getIntParam(Params.lfo1Wave, 0), cast(float)(_animTime * spd * 0.45), 0.5f);
    }
    if (getIntParam(Params.lfo2Dest, 0) == 2) {
      const float amt = cast(float) getNormParam(Params.lfo2Amount);
      const float spd = 0.25f + 2.5f * cast(float) getNormParam(Params.lfo2Speed);
      live += amt * 0.22f * sampleWaveform(getIntParam(Params.lfo2Wave, 0), cast(float)(_animTime * spd * 0.45), 0.5f);
    }
    return live;
  }

  /// Helper: returns live animated oscillator LFO modulation value if LFO1/2 targets OSC/PW/FM.
  private float evalLiveLfoModForOsc() {
    float v = 0.0f;
    const int d1 = getIntParam(Params.lfo1Dest, 0);
    if (d1 == 0 || d1 == 1 || d1 == 4 || d1 == 5) {
      const float amt = cast(float) getNormParam(Params.lfo1Amount);
      const float spd = 0.25f + 2.5f * cast(float) getNormParam(Params.lfo1Speed);
      v += amt * sampleWaveform(getIntParam(Params.lfo1Wave, 0), cast(float)(_animTime * spd * 0.45), 0.5f);
    }
    return v;
  }

  /// Frameless 3-Envelope purple ADSR with KDR/EQ-style micro-grid, time/level labels & animated mod orb!
  private void drawFramelessEnvCurve(ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale,
                                     float x, float y, float w, float h) {
    const float pL = x + 22.0f, uw = w - 26.0f, topY = y + 10.0f, botY = y + h - 14.0f, uh = botY - topY;
    // Subtle KDR/EQ-style level & time grid with understated micro-labels
    drawHLine(c, pL, x + w, topY, RGBA(214, 200, 255, 16));
    drawHLine(c, pL, x + w, topY + uh * 0.5f, RGBA(214, 200, 255, 16));
    drawHLine(c, pL, x + w, botY, RGBA(214, 200, 255, 24));
    drawTxt(cropped, dirty, scale, "100", pL - 4, topY + 3,           9.0f, colTextDim, HorizontalAlignment.center, VerticalAlignment.baseline);
    drawTxt(cropped, dirty, scale, "50",  pL - 4, topY + uh * 0.5f + 3, 9.0f, colTextDim, HorizontalAlignment.center, VerticalAlignment.baseline);
    drawTxt(cropped, dirty, scale, "0",   pL - 4, botY + 3,           9.0f, colTextDim, HorizontalAlignment.center, VerticalAlignment.baseline);

    static immutable string[4] tLbls = ["0", "250m", "1s", "2s"];
    foreach (k; 0 .. 4) {
      const float gx = pL + (cast(float) k / 3.0f) * uw;
      drawVLine(c, gx, topY, botY, RGBA(214, 200, 255, 16));
      drawTxt(cropped, dirty, scale, tLbls[k], gx, y + h - 2, 9.0f, colTextDim,
              (k == 0) ? HorizontalAlignment.left : ((k == 3) ? HorizontalAlignment.center : HorizontalAlignment.center),
              VerticalAlignment.baseline);
    }

    void oneEnv(float aN, float dN, float sN, float rN, bool pri) {
      const float xA = pL + (0.04f + aN * 0.26f) * uw;
      const float xD = xA + (0.04f + dN * 0.26f) * uw;
      const float xS = xD + 0.16f * uw;
      const float xR = xS + (0.04f + rN * 0.24f) * uw;
      const float yS = botY - sN * uh;
      enum int SEG = 20;
      enum int TOT = SEG * 3 + 2;
      float[TOT] ex, ey;
      int idx = 0;
      foreach (i; 0 .. SEG) {
        const float t = cast(float) i / cast(float) SEG;
        ex[idx] = pL + (xA - pL) * t;
        ey[idx] = botY - (1.0f - pow(1.0f - t, 1.85f)) * uh; idx++;
      }
      foreach (i; 0 .. SEG) {
        const float t = cast(float) i / cast(float) SEG;
        ex[idx] = xA + (xD - xA) * t;
        ey[idx] = yS + (topY - yS) * exp(-t * 3.1f); idx++;
      }
      ex[idx] = xD; ey[idx] = yS; idx++;
      ex[idx] = xS; ey[idx] = yS; idx++;
      foreach (i; 1 .. SEG + 1) {
        const float t = cast(float) i / cast(float) SEG;
        ex[idx] = xS + (xR - xS) * t;
        ey[idx] = botY - (botY - yS) * exp(-t * 3.1f); idx++;
      }
      if (pri) {
        drawGradientCurveFill(c, ex[0 .. idx], ey[0 .. idx], botY, colPurple, 62.0f);
        foreach (k; 1 .. idx) {
          drawThickLine(c, ex[k - 1], ey[k - 1], ex[k], ey[k], 4.6f, RGBA(colPurple.r, colPurple.g, colPurple.b, 34));
          drawThickLine(c, ex[k - 1], ey[k - 1], ex[k], ey[k], 1.8f, colPurple);
        }
        float[4] nx = [xA, xD, xS, xR];
        float[4] ny = [topY, yS, yS, botY];
        foreach (n; 0 .. 4) {
          fillCircle(c, nx[n], ny[n], 6.5f, RGBA(colPurple.r, colPurple.g, colPurple.b, 32));
          fillCircle(c, nx[n], ny[n], 3.4f, colPurple);
          strokeCircle(c, nx[n], ny[n], 4.4f, colTextBright, 1.0f);
        }
        // Animated glowing modulation point gliding along the envelope curve!
        double cyc = _animTime * 0.42;
        cyc -= cast(int) cyc;
        const int pi = cast(int)(cyc * cast(double)(idx - 1));
        const float mx = ex[pi], my = ey[pi];
        drawVLine(c, mx, topY, botY, RGBA(colPinkGlow.r, colPinkGlow.g, colPinkGlow.b, 65));
        fillCircle(c, mx, my, 9.0f, RGBA(colPinkGlow.r, colPinkGlow.g, colPinkGlow.b, 48));
        fillCircle(c, mx, my, 4.0f, colTextBright);
      } else {
        foreach (k; 1 .. idx) drawThickLine(c, ex[k - 1], ey[k - 1], ex[k], ey[k], 1.0f, RGBA(colPurpleSoft.r, colPurpleSoft.g, colPurpleSoft.b, 58));
      }
    }
    const float aA = cast(float) getNormParam(Params.ampAttack), aD = cast(float) getNormParam(Params.ampDecay);
    const float aS = cast(float) getNormParam(Params.ampSustain), aR = cast(float) getNormParam(Params.ampRelease);
    const float fA = cast(float) getNormParam(Params.filterAttack), fD = cast(float) getNormParam(Params.filterDecay);
    const float fS = cast(float) getNormParam(Params.filterSustain), fR = cast(float) getNormParam(Params.filterRelease);
    const float mA = cast(float) getNormParam(Params.menvAttack), mD = cast(float) getNormParam(Params.menvDecay);
    if (_envSub != EnvSub.amp) oneEnv(aA, aD, aS, aR, false);
    if (_envSub != EnvSub.filter) oneEnv(fA, fD, fS, fR, false);
    if (_envSub != EnvSub.mod) oneEnv(mA, mD, 0.0f, 0.05f, false);
    if (_envSub == EnvSub.amp) oneEnv(aA, aD, aS, aR, true);
    else if (_envSub == EnvSub.filter) oneEnv(fA, fD, fS, fR, true);
    else oneEnv(mA, mD, 0.0f, 0.05f, true);
  }

  /// Frameless purple LFO wave with KDR/EQ-style phase & bipolar grid + animated modulation orb!
  private void drawFramelessLfoCurve(ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale,
                                     float x, float y, float w, float h, int wf, float amt, float spd) {
    const float pL = x + 18.0f, uw = w - 20.0f;
    const float topY = y + 10.0f, botY = y + h - 14.0f, uh = botY - topY;
    const float midY = topY + uh * 0.5f, ampY = uh * 0.44f * (0.35f + 0.65f * amt);

    // Subtle bipolar & phase grid with minimal KDR/EQ-style numbers
    drawHLine(c, pL, x + w, topY, RGBA(214, 200, 255, 16));
    drawHLine(c, pL, x + w, midY, RGBA(214, 200, 255, 24));
    drawHLine(c, pL, x + w, botY, RGBA(214, 200, 255, 16));
    drawTxt(cropped, dirty, scale, "+1", pL - 4, topY + 3, 9.0f, colTextDim, HorizontalAlignment.center, VerticalAlignment.baseline);
    drawTxt(cropped, dirty, scale, "0",  pL - 4, midY + 3, 9.0f, colTextDim, HorizontalAlignment.center, VerticalAlignment.baseline);
    drawTxt(cropped, dirty, scale, "-1", pL - 4, botY + 3, 9.0f, colTextDim, HorizontalAlignment.center, VerticalAlignment.baseline);

    static immutable string[5] pLbls = ["0", "1/2", "1", "3/2", "2"];
    foreach (k; 0 .. 5) {
      const float gx = pL + (cast(float) k * 0.25f) * uw;
      drawVLine(c, gx, topY, botY, RGBA(214, 200, 255, 16));
      drawTxt(cropped, dirty, scale, pLbls[k], gx, y + h - 2, 9.0f, colTextDim,
              (k == 0) ? HorizontalAlignment.left : ((k == 4) ? HorizontalAlignment.center : HorizontalAlignment.center),
              VerticalAlignment.baseline);
    }

    enum int N = 96;
    float[N] px, py;
    foreach (i; 0 .. N) {
      const float t = cast(float) i / cast(float)(N - 1);
      px[i] = pL + t * uw;
      py[i] = midY - sampleWaveform(wf, t * 2.0f, 0.5f) * ampY;
    }
    drawGradientCurveFill(c, px[], py[], midY, colPurple, 60.0f);
    foreach (i; 1 .. N) {
      drawThickLine(c, px[i - 1], py[i - 1], px[i], py[i], 4.6f, RGBA(colPurple.r, colPurple.g, colPurple.b, 32));
      drawThickLine(c, px[i - 1], py[i - 1], px[i], py[i], 1.7f, colPurple);
    }
    // Animated glowing modulation point + vertical & horizontal projection hairlines!
    double ph = _animTime * cast(double) spd * 0.45;
    ph -= cast(int) ph;
    const float cx = pL + cast(float) ph * uw;
    const float cy = midY - sampleWaveform(wf, cast(float) ph * 2.0f, 0.5f) * ampY;
    drawVLine(c, cx, topY, botY, RGBA(colPinkGlow.r, colPinkGlow.g, colPinkGlow.b, 65));
    drawHLine(c, pL, cx, cy, RGBA(colPinkGlow.r, colPinkGlow.g, colPinkGlow.b, 42));
    fillCircle(c, cx, cy, 9.5f, RGBA(colPinkGlow.r, colPinkGlow.g, colPinkGlow.b, 48));
    fillCircle(c, cx, cy, 4.0f, colTextBright);
  }

  // ===========================================================================
  // 2S. Persistent Right-Side Frosted-Glass Spectrogram / Phasegram (Click to Toggle!)
  // ===========================================================================

  private void drawHarmorSpectrogram(ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale) {
    pathRoundedRect(c, SPEC_X, SPEC_Y, SPEC_W, SPEC_H, 12.0f);
    c.fillStyle = RGBA(7, 9, 16, 225);
    c.fill();

    const float pad = 2.0f;
    const float ix = SPEC_X + pad, iy = SPEC_Y + pad;
    const float iw = SPEC_W - pad * 2.0f, ih = SPEC_H - pad * 2.0f;
    const float colW = iw / cast(float) SPEC_COLS;
    const float binH = ih / cast(float) SPEC_BINS;

    // Render either Spectrogram (magnitude) or Phasegram (phase angle) in the same blue->cyan->purple->pink palette!
    foreach (ci; 0 .. SPEC_COLS) {
      const int ringCol = (_specHead + ci) % SPEC_COLS;
      const float cx = ix + cast(float) ci * colW;
      const float ageFade = (ci < 8) ? (0.28f + 0.72f * (cast(float) ci / 8.0f)) : 1.0f;
      foreach (b; 0 .. SPEC_BINS) {
        const float mag = _specGrid[ringCol][b];
        if (mag < 0.04f) continue;
        const RGBA hc = _showPhasegram
          ? harmorHeatColor(0.15f + _phaseGrid[ringCol][b] * 0.85f, ageFade * (0.25f + 0.65f * mag))
          : harmorHeatColor(mag, ageFade * 0.85f);
        if (hc.a < 4) continue;
        const float by = iy + ih - cast(float)(b + 1) * binH;
        c.fillStyle = hc;
        c.fillRect(cx, by, colW + 0.55f, binH + 0.55f);
      }
    }

    // Dreamy frosted-glass diffusion veil
    applyFrostedGlassBlur(cropped, dirty, scale, ix, iy, iw, ih);
    pathRoundedRect(c, SPEC_X, SPEC_Y, SPEC_W, SPEC_H, 12.0f);
    c.fillStyle = RGBA(14, 14, 26, 78);
    c.fill();
    pathRoundedRect(c, SPEC_X + 1, SPEC_Y + 1, SPEC_W - 2, SPEC_H * 0.28f, 11.0f);
    c.fillStyle = RGBA(230, 222, 255, 11);
    c.fill();

    // Minimal mode indicator at top (click anywhere on strip to toggle SPEC <-> PHASE!)
    drawTxt(cropped, dirty, scale, _showPhasegram ? "PHASE" : "SPEC", SPEC_X + SPEC_W * 0.5f, SPEC_Y + 14.0f,
            9.0f, RGBA(214, 206, 255, 165), HorizontalAlignment.center, VerticalAlignment.baseline);

    static immutable float[5] mFreqs = [100.0f, 400.0f, 1000.0f, 4000.0f, 12000.0f];
    static immutable string[5] mLbls = ["100", "400", "1k", "4k", "12k"];
    foreach (i, f; mFreqs) {
      const float frac = log(f / 60.0f) / log(266.0f);
      const float ly = iy + ih * (1.0f - frac);
      drawHLine(c, ix, ix + iw, ly, RGBA(220, 212, 255, 22));
      drawTxt(cropped, dirty, scale, mLbls[i], ix + 5.0f, ly - 2.0f, 9.5f, RGBA(198, 196, 226, 155),
              HorizontalAlignment.left, VerticalAlignment.baseline);
    }

    drawGlassPanel(c, SPEC_X, SPEC_Y, SPEC_W, SPEC_H, RGBA(0, 0, 0, 0), RGBA(224, 214, 255, 52), 12.0f);
  }

  /// Cool Cyber-Aurora FL Harmor spectrogram palette (deep blue -> electric cyan -> luminous purple -> neon pink).
  private static RGBA harmorHeatColor(float v, float alphaMul) pure @nogc nothrow @safe {
    if (v <= 0.04f) return RGBA(0, 0, 0, 0);
    if (v > 1.0f) v = 1.0f;
    float r, g, b, a;
    if (v < 0.30f) {
      // Deep obsidian-sapphire -> vivid cobalt blue
      const float k = (v - 0.04f) / 0.26f;
      r = 16.0f + k * (26.0f - 16.0f);
      g = 24.0f + k * (76.0f - 24.0f);
      b = 84.0f + k * (218.0f - 84.0f);
      a = 45.0f + k * 145.0f;
    } else if (v < 0.58f) {
      // Cobalt blue -> electric cyan
      const float k = (v - 0.30f) / 0.28f;
      r = 26.0f + k * (52.0f - 26.0f);
      g = 76.0f + k * (212.0f - 76.0f);
      b = 218.0f + k * (255.0f - 218.0f);
      a = 190.0f + k * 50.0f;
    } else if (v < 0.84f) {
      // Electric cyan -> luminous amethyst purple
      const float k = (v - 0.58f) / 0.26f;
      r = 52.0f + k * (178.0f - 52.0f);
      g = 212.0f + k * (104.0f - 212.0f);
      b = 255.0f;
      a = 240.0f + k * 15.0f;
    } else {
      // Amethyst purple -> radiant neon pink-lavender
      const float k = (v - 0.84f) / 0.16f;
      r = 178.0f + k * (255.0f - 178.0f);
      g = 104.0f + k * (142.0f - 104.0f);
      b = 255.0f + k * (238.0f - 255.0f);
      a = 255.0f;
    }
    return RGBA(cast(ubyte) r, cast(ubyte) g, cast(ubyte) b, cast(ubyte)(a * alphaMul));
  }

  // ===========================================================================
  // 2A. HERO STAGE: OSC — Full-Bleed Layered Unison Wavefield + Live Output
  // ===========================================================================

  private void drawHeroOscStage(ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale) {
    const float midY = 278.0f;
    const float ampY = 148.0f;

    // Subtle horizontal zero-crossing axis
    drawHLine(c, 0, BASE_WIDTH, midY, RGBA(180, 205, 245, 34));

    // Faint ambient real-time stereo output oscilloscope ghost behind the oscillators
    drawAmbientOutputScope(c, midY, ampY * 0.85f, RGBA(120, 185, 255, 36));

    // Read OSC 1 + OSC 2 + SUB parameters
    const int w1 = getIntParam(Params.osc1Waveform, Waveform.saw);
    const int uni = getIntParam(Params.osc1Unison, 1);
    const float det = cast(float) getNormParam(Params.osc1Det);
    const float fm  = cast(float) getNormParam(Params.osc1FM);
    const float pw1 = 0.08f + 0.84f * cast(float) getNormParam(Params.oscPulseWidth);

    const int w2 = getIntParam(Params.osc2Waveform, Waveform.pulse);
    const float mix = cast(float) getNormParam(Params.oscMix);
    const bool sync2 = getBoolParam(Params.osc2Sync, false);
    const bool ring2 = getBoolParam(Params.osc2Ring, false);
    const int pitch2 = getIntParam(Params.osc2Pitch, 0);

    const int wSub = getIntParam(Params.oscSubWaveform, Waveform.sine);
    const float subMix = cast(float) getNormParam(Params.oscSubVol);

    const bool osc1Focus = (_oscSub == OscSub.osc1);
    const bool osc2Focus = (_oscSub == OscSub.osc2);
    const bool subFocus  = (_oscSub == OscSub.sub);

    // ---- Background Layer: SUB Wave (Violet, 1 cycle, gentle presence) ----
    if (subMix > 0.01f || subFocus) {
      drawHeroWaveLayer(c, midY, ampY * (subFocus ? 0.85f : 0.48f), 1.0f, 0.0f,
                        wSub, 0.5f, 0.0f, false, false, colViolet,
                        subFocus ? 1.0f : 0.28f, subFocus);
    }

    // ---- Mid Layer: OSC 2 Wave (Coral, pitch ratio reflected) ----
    const float ratio2 = pow(2.0f, cast(float) pitch2 / 12.0f);
    float cycles2 = 2.0f * ratio2;
    if (cycles2 < 0.75f) cycles2 = 0.75f;
    if (cycles2 > 6.0f) cycles2 = 6.0f;
    drawHeroWaveLayer(c, midY, ampY * (osc2Focus ? 0.92f : (0.50f + 0.35f * mix)),
                      cycles2, 0.14f, w2, 0.5f, 0.0f, sync2, ring2, colCoral,
                      osc2Focus ? 1.0f : (0.24f + 0.36f * mix), osc2Focus);

    // ---- Hero Layer: OSC 1 Unison Wavefield (Luminous Cyan Multi-Ribbon!) ----
    const int voices = (uni > 1) ? ((uni > 9) ? 9 : uni) : 1;
    const float o1Alpha = osc1Focus ? 1.0f : 0.35f;

    // Fan out detuned unison ghost waves in depth!
    if (voices > 1) {
      foreach (v; 0 .. voices) {
        const float rel = (cast(float) v / cast(float)(voices - 1)) * 2.0f - 1.0f; // -1..+1
        if (fabs(rel) < 0.01f) continue;
        const float phaseOff = rel * (0.04f + det * 0.24f) + cast(float)(_animTime * 0.10 * rel);
        const float yShift = rel * det * 14.0f;
        const float distFade = 1.0f - fabs(rel) * 0.55f;
        drawHeroWaveLayer(c, midY + yShift, ampY * (0.86f - fabs(rel) * 0.12f),
                          2.0f, phaseOff, w1, pw1, fm, false, false,
                          RGBA(76, 192, 255, 255), o1Alpha * distFade * 0.36f, false);
      }
    }

    // Center hero OSC 1 trace with soft translucent gradient curtain + crisp glowing core!
    drawHeroWaveLayer(c, midY, ampY * 0.92f, 2.0f, 0.0f, w1, pw1, fm, false, false,
                      colCyan, o1Alpha, osc1Focus);

    // Minimal floating phase / cycle ruler labels along the top of the stage (no boxes!)
    static immutable string[5] phLabels = ["0", "π/2", "π", "3π/2", "2π"];
    foreach (i; 0 .. 5) {
      const float lx = 72.0f + cast(float) i * 234.0f;
      drawTxt(cropped, dirty, scale, phLabels[i], lx, 66.0f, 10.5f, colTextDim,
              HorizontalAlignment.center, VerticalAlignment.baseline);
    }

    // Whisper-minimal floating stage readout (upper-left, pure typography — zero boxes!)
    char[64] infoBuf;
    int infN = 0;
    if (osc1Focus) {
      infN = snprintf(infoBuf.ptr, infoBuf.length, "OSC 1  ·  %s  ·  %d× UNISON",
                      waveformLabel(w1).ptr, uni);
    } else if (osc2Focus) {
      infN = snprintf(infoBuf.ptr, infoBuf.length, "OSC 2  ·  %s  ·  %+d ST%s%s",
                      waveformLabel(w2).ptr, pitch2,
                      sync2 ? "  ·  SYNC".ptr : "".ptr,
                      ring2 ? "  ·  RING".ptr : "".ptr);
    } else {
      infN = snprintf(infoBuf.ptr, infoBuf.length, "SUB  ·  %s  ·  %.0f%%",
                      waveformLabel(wSub).ptr, cast(double)(subMix * 100.0f));
    }
    if (infN > 0) {
      drawTxt(cropped, dirty, scale, infoBuf[0 .. infN], 24.0f, 88.0f, 11.5f, colTextMuted,
              HorizontalAlignment.left, VerticalAlignment.baseline);
    }
  }

  private void drawHeroWaveLayer(
      ref Canvas c, float midY, float ampY, float cycles, float phaseOff,
      int wf, float pw, float fm, bool syncOn, bool ringOn,
      RGBA col, float intensity, bool drawCurtain) const {
    enum int N = 220;
    float[N] px;
    float[N] py;

    foreach (i; 0 .. N) {
      const float t = cast(float) i / cast(float)(N - 1);
      float ph = t * cycles + phaseOff;
      if (syncOn) ph = (t * 2.0f - cast(int)(t * 2.0f)) * 1.45f + phaseOff;
      if (fm > 0.005f) ph += sin(t * 2.0f * PI_F * 2.0f) * fm * 0.55f;
      float v = sampleWaveform(wf, ph, pw);
      if (ringOn) v *= sin(t * 2.0f * PI_F * 2.0f);
      px[i] = t * cast(float) BASE_WIDTH;
      py[i] = midY - v * ampY;
    }

    if (drawCurtain) {
      // Multi-slice translucent gradient curtain from waveform to centerline
      c.beginPath();
      c.moveTo(px[0], midY);
      foreach (i; 0 .. N) c.lineTo(px[i], py[i]);
      c.lineTo(px[N - 1], midY);
      c.closePath();
      c.fillStyle = RGBA(col.r, col.g, col.b, cast(ubyte)(26.0f * intensity));
      c.fill();

      // Wide atmospheric halo
      foreach (i; 1 .. N) {
        drawThickLine(c, px[i - 1], py[i - 1], px[i], py[i], 8.0f,
                      RGBA(col.r, col.g, col.b, cast(ubyte)(22.0f * intensity)));
      }
      // Mid bloom
      foreach (i; 1 .. N) {
        drawThickLine(c, px[i - 1], py[i - 1], px[i], py[i], 3.8f,
                      RGBA(col.r, col.g, col.b, cast(ubyte)(58.0f * intensity)));
      }
    }

    // Crisp luminous core trace
    const float w = drawCurtain ? 1.9f : 1.15f;
    const ubyte a = cast(ubyte)(240.0f * intensity);
    foreach (i; 1 .. N) {
      drawThickLine(c, px[i - 1], py[i - 1], px[i], py[i], w, RGBA(col.r, col.g, col.b, a));
    }
  }

  // ===========================================================================
  // 2B. HERO STAGE: FILTER — Full-Bleed 20Hz..20kHz Log Response + Draggable Node
  // ===========================================================================

  private void drawHeroFilterStage(ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale) {
    const float gTop = 78.0f;
    const float gBot = 540.0f;
    const float gH = gBot - gTop;
    const float zeroY = gTop + gH * 0.42f; // 0 dB reference line

    // Log frequency grid lines & minimal labels (identical aesthetic to KDR/EQ!)
    static immutable float[9] freqs = [30, 50, 100, 200, 500, 1000, 2000, 5000, 10000];
    static immutable string[9] fLbls = ["30", "50", "100", "200", "500", "1k", "2k", "5k", "10k"];
    foreach (i, f; freqs) {
      const float fx = filterFreqToX(f);
      drawVLine(c, fx, 54.0f, KB_Y, RGBA(38, 48, 72, 110));
      drawTxt(cropped, dirty, scale, fLbls[i], fx, 66.0f, 10.5f, colTextDim,
              HorizontalAlignment.center, VerticalAlignment.baseline);
    }
    drawHLine(c, 0, BASE_WIDTH, zeroY, RGBA(180, 205, 245, 42));

    // Faint live output scope floating behind the filter response
    drawAmbientOutputScope(c, zeroY + 45.0f, 95.0f, RGBA(100, 175, 255, 28));

    const int fKind = getIntParam(Params.filterKind, FilterKind.LP24);
    const float cutoffN = cast(float) getNormParam(Params.filterCutoff);
    const float resoN   = cast(float) getNormParam(Params.filterQ);
    const float envAmt  = cast(float) getNormParam(Params.filterEnvAmount) * 2.0f - 1.0f;
    const float drive   = cast(float) getNormParam(Params.saturation);

    const float cutFreq = 24.0f * pow(800.0f, cutoffN);
    const float nodeX = filterFreqToX(cutFreq);

    enum int N = 240;
    float[N] fx;
    float[N] fy;
    foreach (i; 0 .. N) {
      const float t = cast(float) i / cast(float)(N - 1);
      const float freq = 20.0f * pow(1000.0f, t);
      const float db = evalFilterMagDb(fKind, freq, cutFreq, resoN);
      fx[i] = t * cast(float) BASE_WIDTH;
      float y = zeroY - (db / 24.0f) * (gH * 0.48f);
      if (y < gTop) y = gTop;
      if (y > gBot) y = gBot;
      fy[i] = y;
    }

    // Translucent warm purple curtain fill under filter curve
    c.beginPath();
    c.moveTo(fx[0], gBot);
    foreach (i; 0 .. N) c.lineTo(fx[i], fy[i]);
    c.lineTo(fx[N - 1], gBot);
    c.closePath();
    c.fillStyle = RGBA(colGold.r, colGold.g, colGold.b, 26);
    c.fill();

    // KDR/EQ-style subtle Phase Response trace floating gently behind the magnitude curve!
    float prevPhY = zeroY;
    foreach (i; 0 .. N) {
      const float t = cast(float) i / cast(float)(N - 1);
      const float freq = 20.0f * pow(1000.0f, t);
      const float deg = evalFilterPhaseDeg(fKind, freq, cutFreq, resoN);
      const float phY = zeroY - (deg / 180.0f) * (gH * 0.40f);
      if (i > 0 && fabs(phY - prevPhY) < gH * 0.45f) {
        drawThickLine(c, fx[i - 1], prevPhY, fx[i], phY, 1.3f, RGBA(130, 198, 255, 96));
      }
      prevPhY = phY;
    }

    // Envelope modulation range indicator ribbon around cutoff
    if (fabs(envAmt) > 0.02f) {
      float modN = cutoffN + envAmt * 0.35f;
      if (modN < 0.0f) modN = 0.0f;
      if (modN > 1.0f) modN = 1.0f;
      const float modX = filterFreqToX(24.0f * pow(800.0f, modN));
      const float peakY = zeroY - (evalFilterMagDb(fKind, cutFreq, cutFreq, resoN) / 24.0f) * (gH * 0.48f);
      drawThickLine(c, nodeX, peakY, modX, peakY, 2.2f, RGBA(colCyan.r, colCyan.g, colCyan.b, 155));
      fillCircle(c, modX, peakY, 4.0f, colCyan);
    }

    // Soft halo + crisp glowing amber response trace
    foreach (i; 1 .. N) {
      drawThickLine(c, fx[i - 1], fy[i - 1], fx[i], fy[i], 7.5f, RGBA(colGold.r, colGold.g, colGold.b, 24));
      drawThickLine(c, fx[i - 1], fy[i - 1], fx[i], fy[i], 2.2f, colGold);
    }

    // Draggable Cutoff / Resonance Hero Node (just like KDR/EQ band nodes!)
    float nodeY = zeroY - (evalFilterMagDb(fKind, cutFreq, cutFreq, resoN) / 24.0f) * (gH * 0.48f);
    if (nodeY < gTop + 10.0f) nodeY = gTop + 10.0f;
    if (nodeY > gBot - 10.0f) nodeY = gBot - 10.0f;
    _fltNodeX = nodeX;
    _fltNodeY = nodeY;

    // Vertical subtle guide drop from node
    drawVLine(c, nodeX, nodeY + 12.0f, gBot, RGBA(colGold.r, colGold.g, colGold.b, 55));
    fillCircle(c, nodeX, nodeY, 22.0f, RGBA(colGold.r, colGold.g, colGold.b, 26));
    fillCircle(c, nodeX, nodeY, 12.0f, RGBA(colGold.r, colGold.g, colGold.b, 52));
    fillCircle(c, nodeX, nodeY, 7.5f, colGold);
    strokeCircle(c, nodeX, nodeY, 9.0f, colTextBright, 1.5f);

    // Minimal readout beside node
    char[48] fBuf;
    char[24] hzBuf;
    const auto hzStr = fmtFreq(cutFreq, hzBuf);
    const int fn = snprintf(fBuf.ptr, fBuf.length, "%s  ·  %.*s  ·  RESO %.0f%%  ·  DRIVE %.0f%%",
                            filterLabel(fKind).ptr, cast(int) hzStr.length, hzStr.ptr,
                            cast(double)(resoN * 100.0f), cast(double)(drive * 100.0f));
    if (fn > 0) {
      drawTxt(cropped, dirty, scale, fBuf[0 .. fn], 24.0f, 88.0f, 11.5f, colTextMuted,
              HorizontalAlignment.left, VerticalAlignment.baseline);
    }
  }

  // ===========================================================================
  // 2C. HERO STAGE: ENV — Full-Bleed 3-Envelope Layered ADSR Stage (Draggable!)
  // ===========================================================================

  private void drawHeroEnvStage(ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale) {
    const float padL = 72.0f;
    const float padR = 84.0f;
    const float topY = 104.0f;
    const float botY = 468.0f;
    const float uw = cast(float) BASE_WIDTH - padL - padR;
    const float uh = botY - topY;

    // Minimal time markers along top (same understated style as KDR/EQ frequency axis)
    static immutable string[5] tLbls = ["ATK", "DEC", "SUSTAIN", "REL", "END"];
    foreach (i; 0 .. 5) {
      const float tx = padL + uw * (cast(float) i * 0.25f);
      drawVLine(c, tx, 78.0f, botY + 12.0f, RGBA(38, 48, 72, 100));
      drawTxt(cropped, dirty, scale, tLbls[i], tx, 66.0f, 10.5f, colTextDim,
              HorizontalAlignment.center, VerticalAlignment.baseline);
    }
    drawHLine(c, padL, BASE_WIDTH - padR, botY, RGBA(180, 205, 245, 42));
    drawHLine(c, padL, BASE_WIDTH - padR, topY, RGBA(180, 205, 245, 22));

    void drawOneHeroEnv(float aN, float dN, float sN, float rN, RGBA col, bool primary) {
      const float x0 = padL;
      const float xA = x0 + (0.04f + aN * 0.26f) * uw;
      const float xD = xA + (0.04f + dN * 0.26f) * uw;
      const float xS = xD + 0.16f * uw;
      const float xR = xS + (0.04f + rN * 0.24f) * uw;
      const float yPeak = topY;
      const float ySus = botY - sN * uh;

      enum int SEG = 28;
      enum int TOT = SEG * 3 + 2;
      float[TOT] ex;
      float[TOT] ey;
      int idx = 0;

      foreach (i; 0 .. SEG) {
        const float t = cast(float) i / cast(float) SEG;
        const float k = 1.0f - pow(1.0f - t, 1.85f);
        ex[idx] = x0 + (xA - x0) * t;
        ey[idx] = botY - k * uh;
        idx++;
      }
      foreach (i; 0 .. SEG) {
        const float t = cast(float) i / cast(float) SEG;
        const float k = exp(-t * 3.1f);
        ex[idx] = xA + (xD - xA) * t;
        ey[idx] = ySus + (yPeak - ySus) * k;
        idx++;
      }
      ex[idx] = xD; ey[idx] = ySus; idx++;
      ex[idx] = xS; ey[idx] = ySus; idx++;
      foreach (i; 1 .. SEG + 1) {
        const float t = cast(float) i / cast(float) SEG;
        const float k = exp(-t * 3.1f);
        ex[idx] = xS + (xR - xS) * t;
        ey[idx] = botY - (botY - ySus) * k;
        idx++;
      }

      if (primary) {
        // Store draggable node coordinates for hit-testing!
        _envNodeX = [xA, xD, xS, xR];
        _envNodeY = [yPeak, ySus, ySus, botY];

        // Silky translucent gradient curtain fill
        c.beginPath();
        c.moveTo(x0, botY);
        foreach (k; 0 .. idx) c.lineTo(ex[k], ey[k]);
        c.lineTo(xR, botY);
        c.closePath();
        c.fillStyle = RGBA(col.r, col.g, col.b, 30);
        c.fill();

        // Atmospheric glow + crisp luminous curve
        foreach (k; 1 .. idx) {
          drawThickLine(c, ex[k - 1], ey[k - 1], ex[k], ey[k], 8.5f, RGBA(col.r, col.g, col.b, 24));
          drawThickLine(c, ex[k - 1], ey[k - 1], ex[k], ey[k], 3.8f, RGBA(col.r, col.g, col.b, 62));
          drawThickLine(c, ex[k - 1], ey[k - 1], ex[k], ey[k], 2.2f, col);
        }

        // Glowing draggable A / D / S / R nodes
        foreach (n; 0 .. 4) {
          drawVLine(c, _envNodeX[n], _envNodeY[n] + 10.0f, botY, RGBA(col.r, col.g, col.b, 42));
          fillCircle(c, _envNodeX[n], _envNodeY[n], 16.0f, RGBA(col.r, col.g, col.b, 28));
          fillCircle(c, _envNodeX[n], _envNodeY[n], 6.5f, col);
          strokeCircle(c, _envNodeX[n], _envNodeY[n], 8.0f, colTextBright, 1.4f);
        }
      } else {
        // Subtle ghost trace for non-selected envelopes
        foreach (k; 1 .. idx) {
          drawThickLine(c, ex[k - 1], ey[k - 1], ex[k], ey[k], 1.4f, RGBA(col.r, col.g, col.b, 68));
        }
      }
    }

    const float aA = cast(float) getNormParam(Params.ampAttack);
    const float aD = cast(float) getNormParam(Params.ampDecay);
    const float aS = cast(float) getNormParam(Params.ampSustain);
    const float aR = cast(float) getNormParam(Params.ampRelease);

    const float fA = cast(float) getNormParam(Params.filterAttack);
    const float fD = cast(float) getNormParam(Params.filterDecay);
    const float fS = cast(float) getNormParam(Params.filterSustain);
    const float fR = cast(float) getNormParam(Params.filterRelease);

    const float mA = cast(float) getNormParam(Params.menvAttack);
    const float mD = cast(float) getNormParam(Params.menvDecay);

    // Non-selected envelopes first as translucent ghosts
    if (_envSub != EnvSub.amp)    drawOneHeroEnv(aA, aD, aS, aR, colCyan, false);
    if (_envSub != EnvSub.filter) drawOneHeroEnv(fA, fD, fS, fR, colGold, false);
    if (_envSub != EnvSub.mod)    drawOneHeroEnv(mA, mD, 0.0f, 0.05f, colViolet, false);

    // Selected hero envelope on top!
    if (_envSub == EnvSub.amp)         drawOneHeroEnv(aA, aD, aS, aR, colCyan, true);
    else if (_envSub == EnvSub.filter) drawOneHeroEnv(fA, fD, fS, fR, colGold, true);
    else                               drawOneHeroEnv(mA, mD, 0.0f, 0.05f, colViolet, true);

    const string envTitle = (_envSub == EnvSub.amp) ? "AMP ENVELOPE  ·  DRAG NODES TO SHAPE"
      : ((_envSub == EnvSub.filter) ? "FILTER ENVELOPE  ·  DRAG NODES TO SHAPE"
         : "MOD ENVELOPE  ·  DRAG NODES TO SHAPE");
    drawTxt(cropped, dirty, scale, envTitle, 24.0f, 88.0f, 11.5f, colTextMuted,
            HorizontalAlignment.left, VerticalAlignment.baseline);
  }

  // ===========================================================================
  // 2D. HERO STAGE: LFO — Full-Bleed Dual LFO Motion Stage
  // ===========================================================================

  private void drawHeroLfoStage(ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale) {
    const float midY = 278.0f;
    const float ampY = 140.0f;
    drawHLine(c, 0, BASE_WIDTH, midY, RGBA(180, 205, 245, 36));

    const int w1 = getIntParam(Params.lfo1Wave, Waveform.sine);
    const int d1 = getIntParam(Params.lfo1Dest, 2);
    const float amt1 = cast(float) getNormParam(Params.lfo1Amount);
    const float spd1 = 0.25f + 2.5f * cast(float) getNormParam(Params.lfo1Speed);

    const int w2 = getIntParam(Params.lfo2Wave, Waveform.saw);
    const int d2 = getIntParam(Params.lfo2Dest, 6);
    const float amt2 = cast(float) getNormParam(Params.lfo2Amount);
    const float spd2 = 0.25f + 2.5f * cast(float) getNormParam(Params.lfo2Speed);

    const bool l1Focus = (_lfoSub == 0);
    drawHeroLfoWave(c, midY, ampY, w2, amt2, spd2, colViolet, !l1Focus);
    drawHeroLfoWave(c, midY, ampY, w1, amt1, spd1, colEmerald, l1Focus);

    char[64] lBuf;
    const int ln = l1Focus
      ? snprintf(lBuf.ptr, lBuf.length, "LFO 1  ·  %s  →  %s  ·  DEPTH %.0f%%",
                 waveformLabel(w1).ptr, lfoDestLabel(d1).ptr, cast(double)(amt1 * 100.0f))
      : snprintf(lBuf.ptr, lBuf.length, "LFO 2  ·  %s  →  %s  ·  DEPTH %.0f%%",
                 waveformLabel(w2).ptr, lfoDestLabel(d2).ptr, cast(double)(amt2 * 100.0f));
    if (ln > 0) {
      drawTxt(cropped, dirty, scale, lBuf[0 .. ln], 24.0f, 88.0f, 11.5f, colTextMuted,
              HorizontalAlignment.left, VerticalAlignment.baseline);
    }
  }

  private void drawHeroLfoWave(
      ref Canvas c, float midY, float ampY, int wf, float amt, float spd,
      RGBA col, bool primary) const {
    const float effAmp = ampY * (0.28f + 0.72f * amt);
    enum int N = 220;
    float[N] px;
    float[N] py;
    foreach (i; 0 .. N) {
      const float t = cast(float) i / cast(float)(N - 1);
      px[i] = t * cast(float) BASE_WIDTH;
      py[i] = midY - sampleWaveform(wf, t * 2.0f, 0.5f) * effAmp;
    }

    if (primary) {
      c.beginPath();
      c.moveTo(px[0], midY);
      foreach (i; 0 .. N) c.lineTo(px[i], py[i]);
      c.lineTo(px[N - 1], midY);
      c.closePath();
      c.fillStyle = RGBA(col.r, col.g, col.b, 26);
      c.fill();
      foreach (i; 1 .. N) {
        drawThickLine(c, px[i - 1], py[i - 1], px[i], py[i], 7.5f, RGBA(col.r, col.g, col.b, 24));
        drawThickLine(c, px[i - 1], py[i - 1], px[i], py[i], 2.2f, col);
      }
      // Animated glowing phase playhead orb!
      double ph = _animTime * cast(double) spd * 0.45;
      ph -= cast(int) ph;
      const float curX = cast(float) ph * cast(float) BASE_WIDTH;
      const float curY = midY - sampleWaveform(wf, cast(float) ph * 2.0f, 0.5f) * effAmp;
      drawVLine(c, curX, 64.0f, 480.0f, RGBA(col.r, col.g, col.b, 55));
      fillCircle(c, curX, curY, 16.0f, RGBA(col.r, col.g, col.b, 32));
      fillCircle(c, curX, curY, 6.5f, col);
      strokeCircle(c, curX, curY, 8.0f, colTextBright, 1.4f);
    } else {
      foreach (i; 1 .. N) {
        drawThickLine(c, px[i - 1], py[i - 1], px[i], py[i], 1.3f, RGBA(col.r, col.g, col.b, 65));
      }
    }
  }

  // ===========================================================================
  // 2E. HERO STAGE: FX — Full-Bleed Stereo Output Oscilloscope + Goniometer
  // ===========================================================================

  private void drawHeroFxStage(ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale) {
    const float midY = 278.0f;
    drawHLine(c, 0, BASE_WIDTH, midY, RGBA(180, 205, 245, 32));

    // Centered subtle vector stereo goniometer ring
    const float gCx = BASE_WIDTH * 0.5f;
    const float gCy = 278.0f;
    const float gR  = 168.0f;
    strokeCircle(c, gCx, gCy, gR, RGBA(160, 185, 225, 26), 1.0f);
    strokeCircle(c, gCx, gCy, gR * 0.55f, RGBA(160, 185, 225, 18), 1.0f);
    drawThickLine(c, gCx - gR * 0.72f, gCy - gR * 0.72f, gCx + gR * 0.72f, gCy + gR * 0.72f, 1.0f, RGBA(160, 185, 225, 20));
    drawThickLine(c, gCx + gR * 0.72f, gCy - gR * 0.72f, gCx - gR * 0.72f, gCy + gR * 0.72f, 1.0f, RGBA(160, 185, 225, 20));

    // Live full-bleed stereo output oscilloscope!
    drawAmbientOutputScope(c, midY, 150.0f, colCyan, true);

    static immutable string[4] fxTitles = [
      "FX  ·  CHORUS / FLANGER", "FX  ·  STEREO DELAY", "FX  ·  MULTI-EFFECT", "FX  ·  TONE / EQ"
    ];
    drawTxt(cropped, dirty, scale, fxTitles[_fxSub], 24.0f, 88.0f, 11.5f, colTextMuted,
            HorizontalAlignment.left, VerticalAlignment.baseline);
  }

  /// Draws the live stereo output ring buffer across the entire width (either subtle ambient or bright hero).
  private void drawAmbientOutputScope(ref Canvas c, float midY, float ampY, RGBA col, bool hero = false) const {
    enum int N = 256;
    float[N] sx;
    float[N] sy;
    bool hasSig = false;
    if (_client !is null) {
      const int st = _client.scopeWriteIdx;
      foreach (i; 0 .. N) {
        float v = _client.scopeRing[(st + i) & (Synth2Client.SCOPE_LEN - 1)];
        if (fabs(v) > 1e-4f) hasSig = true;
        if (v < -1.1f) v = -1.1f;
        if (v >  1.1f) v =  1.1f;
        sx[i] = cast(float) i / cast(float)(N - 1) * cast(float) BASE_WIDTH;
        sy[i] = midY - v * ampY;
      }
    }
    if (!hasSig) {
      foreach (i; 0 .. N) {
        const float t = cast(float) i / cast(float)(N - 1);
        const float env = sin(t * PI_F);
        const float v = 0.24f * sin(t * 6.0f * PI_F + cast(float)(_animTime * 1.4)) * env;
        sx[i] = t * cast(float) BASE_WIDTH;
        sy[i] = midY - v * ampY;
      }
    }
    if (hero) {
      c.beginPath();
      c.moveTo(sx[0], midY);
      foreach (i; 0 .. N) c.lineTo(sx[i], sy[i]);
      c.lineTo(sx[N - 1], midY);
      c.closePath();
      c.fillStyle = RGBA(col.r, col.g, col.b, 26);
      c.fill();
      foreach (i; 1 .. N) {
        drawThickLine(c, sx[i - 1], sy[i - 1], sx[i], sy[i], 6.5f, RGBA(col.r, col.g, col.b, 24));
        drawThickLine(c, sx[i - 1], sy[i - 1], sx[i], sy[i], 2.0f, col);
      }
    } else {
      foreach (i; 1 .. N) {
        drawThickLine(c, sx[i - 1], sy[i - 1], sx[i], sy[i], 1.2f, col);
      }
    }
  }

  // ===========================================================================
  // 3. Chrome-Style Attached Top Tab Bar (`KDR/SYNTH2` + Connected Tabs + Master)
  // ===========================================================================

  private void drawTopDock(ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale) {
    const float barH = 44.0f;
    const float cy = 22.0f;
    const float py = 10.0f, ph = 24.0f;
    const RGBA sepCol = RGBA(200, 220, 255, 22);
    const RGBA seamCol = RGBA(214, 228, 255, 52);

    // Full-width dark obsidian header rail (`y = 0 .. 44`)
    fillBox(c, 0, 0, BASE_WIDTH, barH, RGBA(7, 9, 14, 245));

    // FORCED SQUARE signature display wordmark (zero decorative dots!)
    if (_logoFont !is null) {
      const float lPx = snapF(14.5f * scale);
      const float lx = snapF(14.0f * scale - cast(float) dirty.min.x);
      const float ly = snapF(cy * scale - cast(float) dirty.min.y);
      cropped.fillText(_logoFont, "KDR/SYNTH2", lPx, 0.35f * scale, colTextBright,
                       lx, ly, HorizontalAlignment.left, VerticalAlignment.center);
    }

    // 6 Chrome-Style Attached Tabs (`MAIN | OSC | FILTER | ENV | LFO | FX`)
    static immutable string[6] stNames = ["MAIN", "OSC", "FILTER", "ENV", "LFO", "FX"];
    static immutable RGBA[6] stCols = [colCyan, colCyan, colGold, colCyan, colEmerald, colViolet];
    const float tabStartX = 138.0f;
    const float tabW = 58.0f;
    const float tabGap = 2.0f;
    const int actIdx = cast(int) _stage;
    const float actX = tabStartX + cast(float) actIdx * (tabW + tabGap);

    // Bottom seam line along y=44 that BREAKS cleanly right beneath the active Chrome tab!
    drawHLine(c, 0, actX, barH, seamCol);
    drawHLine(c, actX + tabW, BASE_WIDTH, barH, seamCol);

    foreach (i; 0 .. 6) {
      const float bx = tabStartX + cast(float) i * (tabW + tabGap);
      const bool act = (i == actIdx);
      if (act) {
        // Chrome-style attached tab: rounded top corners, open bottom merging into stage below!
        const float ty = 7.0f, r = 9.0f;
        const float sc = (_renderScale > 0.0f) ? _renderScale : 1.0f;
        const float bw = physBorder(sc);

        // Fill tab body with exact stage root color so it fuses seamlessly with the view!
        c.beginPath();
        c.moveTo(bx, barH + 2.0f);
        c.lineTo(bx, ty + r);
        enum int COR = 6;
        foreach (k; 0 .. COR + 1) {
          const float a = PI_F + 0.5f * PI_F * (cast(float) k / cast(float) COR);
          c.lineTo((bx + r) + cos(a) * r, (ty + r) + sin(a) * r);
        }
        foreach (k; 0 .. COR + 1) {
          const float a = 1.5f * PI_F + 0.5f * PI_F * (cast(float) k / cast(float) COR);
          c.lineTo((bx + tabW - r) + cos(a) * r, (ty + r) + sin(a) * r);
        }
        c.lineTo(bx + tabW, barH + 2.0f);
        c.closePath();
        c.fillStyle = colBgRoot;
        c.fill();

        // Subtle glass top sheen inside active tab
        c.fillStyle = RGBA(220, 234, 255, 10);
        c.fillRect(bx + 2, ty + 1, tabW - 4, 14);

        // Open-bottom border (top + left + right + top corners ONLY!)
        drawThickLine(c, bx + r, ty + bw * 0.5f, bx + tabW - r, ty + bw * 0.5f, bw, seamCol);
        drawThickLine(c, bx + bw * 0.5f, ty + r, bx + bw * 0.5f, barH + 0.5f, bw, seamCol);
        drawThickLine(c, bx + tabW - bw * 0.5f, ty + r, bx + tabW - bw * 0.5f, barH + 0.5f, bw, seamCol);
        drawArc(c, bx + r, ty + r, r - bw * 0.5f, PI_F, 1.5f * PI_F, seamCol, bw);
        drawArc(c, bx + tabW - r, ty + r, r - bw * 0.5f, 1.5f * PI_F, 2.0f * PI_F, seamCol, bw);

        // Glowing colored top accent hairline ONLY (zero redundant dot!)
        drawThickLine(c, bx + r + 2.0f, ty + 1.5f, bx + tabW - r - 2.0f, ty + 1.5f, 1.8f, stCols[i]);

        drawTxtFit(cropped, dirty, scale, stNames[i], bx + tabW * 0.5f, ty + 19.0f, tabW - 8.0f, 10.0f,
                   colTextBright, HorizontalAlignment.center);
      } else {
        drawHoverBtn(c, bx, py, tabW, ph, 8.0f);
        drawTxtFit(cropped, dirty, scale, stNames[i], bx + tabW * 0.5f, cy, tabW - 8.0f, 10.0f,
                   colTextMuted, HorizontalAlignment.center);
      }
    }

    drawVLine(c, 500, 12, barH - 10, sepCol);

    // Factory Preset Browser (`<  Preset Name  >`, x=506..658)
    drawSoftWell(c, 506, py, 18, ph, 7.0f);
    drawTxt(cropped, dirty, scale, "<", 515, cy, 10.5f, colTextMuted, HorizontalAlignment.center, VerticalAlignment.center);
    drawSoftWell(c, 526, py, 112, ph, 8.0f);
    drawTxtFit(cropped, dirty, scale, presetLabel(currentPresetIdx()), 582, cy, 102, 10.0f, colTextBright, HorizontalAlignment.center);
    drawSoftWell(c, 640, py, 18, ph, 7.0f);
    drawTxt(cropped, dirty, scale, ">", 649, cy, 10.5f, colTextMuted, HorizontalAlignment.center, VerticalAlignment.center);

    drawVLine(c, 662, 12, barH - 10, sepCol);

    // Compact Voice Mode dropdown (x=668..728)
    const int vk = getIntParam(Params.voiceKind, 0);
    const string vkStr = (vk == 2) ? "LEG" : ((vk == 1) ? "MONO" : "POLY");
    drawSoftWell(c, 668, py, 60, ph, 8.0f);
    drawTxtFit(cropped, dirty, scale, vkStr, 698, cy, 52, 10.0f, colTextBright, HorizontalAlignment.center);

    // Live Active Voice Counter + Polyphony (`♪ 4/16`, x=732..800)
    const int poly = getIntParam(Params.voicePoly, 16);
    const int actV = countActiveVoices();
    char[16] pBuf;
    const int pn = snprintf(pBuf.ptr, pBuf.length, "%d/%d", actV, poly);
    drawSoftWell(c, 732, py, 68, ph, 8.0f);
    drawNoteIcon(c, 745, cy, (actV > 0) ? colPurple : colTextMuted);
    if (pn > 0) drawTxtFit(cropped, dirty, scale, pBuf[0 .. pn], 774, cy, 42, 10.0f,
                           (actV > 0) ? colTextBright : colTextMuted, HorizontalAlignment.center);

    // Glide with vector portamento curve icon (x=804..876)
    const float porta = getFloatParam(Params.voicePortament, 0.001f) - ParamBuilder.logBias;
    char[20] gBuf;
    const int gn = (porta < 0.002f)
      ? snprintf(gBuf.ptr, gBuf.length, "OFF")
      : snprintf(gBuf.ptr, gBuf.length, "%.0fms", cast(double)(porta * 1000.0f));
    drawSoftWell(c, 804, py, 72, ph, 8.0f);
    drawGlideIcon(c, 819, cy, (porta >= 0.002f) ? colPurple : colTextMuted);
    if (gn > 0) drawTxtFit(cropped, dirty, scale, gBuf[0 .. gn], 850, cy, 44, 10.0f,
                           (porta >= 0.002f) ? colTextBright : colTextMuted, HorizontalAlignment.center);

    // Master Gain with sleek KDR/EQ-style vector speaker icon 🔊 (x=880..976)
    const float mGain = getFloatParam(Params.ampGain, 0.0f);
    char[20] mgBuf;
    const int mgn = snprintf(mgBuf.ptr, mgBuf.length, "%+.1f dB", cast(double) mGain);
    drawSoftWell(c, 880, py, 96, ph, 8.0f);
    drawSpeakerIcon(c, 895, cy, colTextBright);
    if (mgn > 0) drawTxtFit(cropped, dirty, scale, mgBuf[0 .. mgn], 937, cy, 62, 10.0f, colTextBright, HorizontalAlignment.center);

    // Master Pan (x=980..1070)
    const float mPan = getFloatParam(Params.eqPan, 0.0f);
    char[20] mpBuf;
    const int mpn = (fabs(mPan) < 0.02f)
      ? snprintf(mpBuf.ptr, mpBuf.length, "C")
      : ((mPan < 0) ? snprintf(mpBuf.ptr, mpBuf.length, "%.0fL", cast(double)(-mPan * 100.0f))
                    : snprintf(mpBuf.ptr, mpBuf.length, "%.0fR", cast(double)(mPan * 100.0f)));
    drawSoftWell(c, 980, py, 90, ph, 8.0f);
    drawTxt(cropped, dirty, scale, "L·R", 1000, cy, 9.5f, colTextDim, HorizontalAlignment.center, VerticalAlignment.center);
    if (mpn > 0) drawTxtFit(cropped, dirty, scale, mpBuf[0 .. mpn], 1039, cy, 44, 10.0f, colTextMuted, HorizontalAlignment.center);
  }

  /// Counts currently active MIDI/GUI notes for the real-time voice readout (`♪ 4/16`).
  private int countActiveVoices() const {
    int cnt = 0;
    if (_client !is null) {
      foreach (i; 0 .. 128) {
        if (_client.activeNotes[i]) ++cnt;
      }
    }
    if (_mouseHeldNote >= 0 && (_client is null || !_client.activeNotes[_mouseHeldNote])) ++cnt;
    const int poly = getIntParam(Params.voicePoly, 16);
    return (cnt > poly) ? poly : cnt;
  }

  private bool isFxSubActive(int fxIdx) {
    if (fxIdx == 0) return getBoolParam(Params.chorusOn, false);
    if (fxIdx == 1) return getNormParam(Params.delayMix) > 0.005;
    if (fxIdx == 2) return getNormParam(Params.effectMix) > 0.005;
    return fabs(getFloatParam(Params.eqLevel, 0.0f)) > 0.02f || fabs(getFloatParam(Params.eqTone, 0.0f)) > 0.02f;
  }

  private void toggleFxSubPower(int fxIdx) {
    if (fxIdx == 0) {
      toggleBool(Params.chorusOn);
    } else if (fxIdx == 1) {
      const double m = getNormParam(Params.delayMix);
      if (m > 0.005) { _savedDelayMix = m; setNormParam(Params.delayMix, 0.0); }
      else setNormParam(Params.delayMix, (_savedDelayMix > 0.02) ? _savedDelayMix : 0.24);
    } else if (fxIdx == 2) {
      const double m = getNormParam(Params.effectMix);
      if (m > 0.005) { _savedFxMix = m; setNormParam(Params.effectMix, 0.0); }
      else setNormParam(Params.effectMix, (_savedFxMix > 0.02) ? _savedFxMix : 0.35);
    } else {
      if (isFxSubActive(3)) {
        _savedEqLevel = getNormParam(Params.eqLevel);
        setNormParam(Params.eqLevel, 0.5);
        setNormParam(Params.eqTone, 0.5);
      } else {
        setNormParam(Params.eqLevel, (fabs(_savedEqLevel - 0.5) > 0.05) ? _savedEqLevel : 0.72);
      }
    }
  }

  /// Minimal vector ♪ music note icon for Polyphony readout.
  private void drawNoteIcon(ref Canvas c, float cx, float cy, RGBA col) const {
    fillCircle(c, cx - 2.0f, cy + 3.2f, 2.3f, col);
    drawThickLine(c, cx + 0.1f, cy + 2.8f, cx + 0.1f, cy - 5.2f, 1.3f, col);
    drawThickLine(c, cx + 0.1f, cy - 5.2f, cx + 4.2f, cy - 3.6f, 1.6f, col);
  }

  /// Minimal vector speaker icon (matching KDR/EQ) for Master Gain readout.
  private void drawSpeakerIcon(ref Canvas c, float cx, float cy, RGBA col) const {
    c.beginPath();
    c.moveTo(cx - 5.0f, cy - 2.2f);
    c.lineTo(cx - 2.2f, cy - 2.2f);
    c.lineTo(cx + 1.2f, cy - 5.0f);
    c.lineTo(cx + 1.2f, cy + 5.0f);
    c.lineTo(cx - 2.2f, cy + 2.2f);
    c.lineTo(cx - 5.0f, cy + 2.2f);
    c.closePath();
    c.fillStyle = col;
    c.fill();
    drawArc(c, cx + 1.5f, cy, 3.6f, -0.35f * PI_F, 0.35f * PI_F, col, 1.2f);
    drawArc(c, cx + 1.5f, cy, 6.0f, -0.35f * PI_F, 0.35f * PI_F, RGBA(col.r, col.g, col.b, 150), 1.1f);
  }

  /// Minimal vector portamento glide curve icon.
  private void drawGlideIcon(ref Canvas c, float cx, float cy, RGBA col) const {
    drawThickLine(c, cx - 5.0f, cy + 4.0f, cx + 5.0f, cy - 4.0f, 1.4f, col);
    fillCircle(c, cx - 5.0f, cy + 4.0f, 1.7f, col);
    fillCircle(c, cx + 5.0f, cy - 4.0f, 1.7f, col);
  }

  // ===========================================================================
  // 4. Single Floating Frosted-Glass Control HUD (Minimal — 4 to 5 Dials!)
  // ===========================================================================

  private void drawFloatingHud(ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale) {
    drawCockpitGlassSurface(c, cropped, dirty, scale, HUD_X, HUD_Y, HUD_W, HUD_H, 16.0f);

    // Subtle colored hairline accent along bottom of HUD (identical signature to KDR/EQ!)
    const RGBA acc = stageAccent();
    drawThickLine(c, HUD_X + 18.0f, HUD_Y + HUD_H - 1.5f, HUD_X + HUD_W - 18.0f, HUD_Y + HUD_H - 1.5f,
                  1.5f, RGBA(acc.r, acc.g, acc.b, 180));

    const float dialCy = HUD_Y + 46.0f;
    const float dialR  = 18.5f;
    char[24] buf;

    final switch (_stage) {
      case Stage.main: break;
      case Stage.osc:
        // Left sub-selector column (x = HUD_X + 14 .. HUD_X + 178)
        static immutable string[3] oSubs = ["OSC 1", "OSC 2", "SUB"];
        static immutable RGBA[3] oCols = [colCyan, colCoral, colViolet];
        foreach (i; 0 .. 3) {
          const float sx = HUD_X + 12.0f + cast(float) i * 54.0f;
          const bool act = (_oscSub == cast(OscSub) i);
          drawHoverBtn(c, sx, HUD_Y + 12.0f, 50.0f, 24.0f, 8.0f);
          fillCircle(c, sx + 8.0f, HUD_Y + 24.0f, 2.2f, act ? oCols[i] : colLedOff);
          drawTxtFit(cropped, dirty, scale, oSubs[i], sx + 30.0f, HUD_Y + 24.0f, 34.0f, 9.5f,
                     act ? colTextBright : colTextMuted, HorizontalAlignment.center);
        }
        // Waveform dropdown directly beneath sub-selector
        const int curWf = (_oscSub == OscSub.osc1) ? getIntParam(Params.osc1Waveform, 1)
          : ((_oscSub == OscSub.osc2) ? getIntParam(Params.osc2Waveform, 2)
             : getIntParam(Params.oscSubWaveform, 0));
        drawSoftWell(c, HUD_X + 12.0f, HUD_Y + 46.0f, 158.0f, 26.0f, 9.0f);
        drawTxtFit(cropped, dirty, scale, waveformLabel(curWf), HUD_X + 91.0f, HUD_Y + 59.0f, 132.0f,
                   11.0f, colTextBright, HorizontalAlignment.center);

        drawVLine(c, HUD_X + 182.0f, HUD_Y + 14.0f, HUD_Y + HUD_H - 14.0f, RGBA(200, 220, 255, 22));

        // 5 minimal dials for active oscillator!
        if (_oscSub == OscSub.osc1) {
          drawDial(c, cropped, dirty, scale, HUD_X + 234, dialCy, dialR, getNormParam(Params.osc1Det), false, colCyan,
                   "DETUNE", fmtPct(getFloatParam(Params.osc1Det, 0.0f) * 100.0f, buf));
          drawDial(c, cropped, dirty, scale, HUD_X + 324, dialCy, dialR, getNormParam(Params.osc1Unison), false, colCyan,
                   "UNISON", fmtInt(getIntParam(Params.osc1Unison, 1), buf));
          drawDial(c, cropped, dirty, scale, HUD_X + 414, dialCy, dialR, getNormParam(Params.osc1FM), false, colCyan,
                   "FM", fmtFloat1(getFloatParam(Params.osc1FM, 0.0f), buf));
          drawDial(c, cropped, dirty, scale, HUD_X + 504, dialCy, dialR, getNormParam(Params.oscPulseWidth), true, colCyan,
                   "PW", fmtPct(getFloatParam(Params.oscPulseWidth, 0.5f) * 100.0f, buf));
          drawDial(c, cropped, dirty, scale, HUD_X + 594, dialCy, dialR, getNormParam(Params.oscMix), false, colCoral,
                   "OSC MIX", fmtPct(getFloatParam(Params.oscMix, 0.35f) * 100.0f, buf));
        } else if (_oscSub == OscSub.osc2) {
          drawDial(c, cropped, dirty, scale, HUD_X + 234, dialCy, dialR, getNormParam(Params.osc2Pitch), true, colCoral,
                   "PITCH", fmtSignedInt(getIntParam(Params.osc2Pitch, 0), "st", buf));
          drawDial(c, cropped, dirty, scale, HUD_X + 324, dialCy, dialR, getNormParam(Params.osc2Fine), true, colCoral,
                   "FINE", fmtSignedFloat(getFloatParam(Params.osc2Fine, 0.0f), "c", buf));
          drawDial(c, cropped, dirty, scale, HUD_X + 414, dialCy, dialR, getNormParam(Params.oscMix), false, colCoral,
                   "OSC MIX", fmtPct(getFloatParam(Params.oscMix, 0.35f) * 100.0f, buf));
          // Compact SYNC / RING / TRK LED toggles on right!
          const bool sy = getBoolParam(Params.osc2Sync, false);
          const bool rg = getBoolParam(Params.osc2Ring, false);
          const bool tk = getBoolParam(Params.osc2Track, true);
          drawLedToggle(c, cropped, dirty, scale, HUD_X + 474, HUD_Y + 14, 90, 26, "SYNC", sy, colCoral);
          drawLedToggle(c, cropped, dirty, scale, HUD_X + 572, HUD_Y + 14, 90, 26, "RING", rg, colCoral);
          drawLedToggle(c, cropped, dirty, scale, HUD_X + 474, HUD_Y + 48, 188, 26, "KEY TRACK", tk, colCoral);
        } else {
          drawDial(c, cropped, dirty, scale, HUD_X + 234, dialCy, dialR, getNormParam(Params.oscSubVol), false, colViolet,
                   "SUB MIX", fmtPct(getFloatParam(Params.oscSubVol, 0.0f) * 100.0f, buf));
          drawDial(c, cropped, dirty, scale, HUD_X + 324, dialCy, dialR, getNormParam(Params.oscKeyShift), true, colViolet,
                   "SHIFT", fmtSignedInt(getIntParam(Params.oscKeyShift, 0), "st", buf));
          drawDial(c, cropped, dirty, scale, HUD_X + 414, dialCy, dialR, getNormParam(Params.oscTune), true, colViolet,
                   "TUNE", fmtSignedFloat(getFloatParam(Params.oscTune, 0.0f), "c", buf));
          const float ph = getFloatParam(Params.oscPhase, 0.0f);
          drawDial(c, cropped, dirty, scale, HUD_X + 504, dialCy, dialR, getNormParam(Params.oscPhase), false, colViolet,
                   "PHASE", (ph < 1.0f) ? "FREE" : fmtDeg(ph, buf));
          const bool subOct = getBoolParam(Params.oscSubOct, true);
          drawLedToggle(c, cropped, dirty, scale, HUD_X + 566, HUD_Y + 31, 98, 28, "-1 OCT", subOct, colViolet);
        }
        break;

      case Stage.filter:
        // Left: Filter Type dropdown + VEL toggle
        const int fk = getIntParam(Params.filterKind, FilterKind.LP24);
        drawSoftWell(c, HUD_X + 14.0f, HUD_Y + 14.0f, 152.0f, 28.0f, 9.0f);
        drawTxtFit(cropped, dirty, scale, filterLabel(fk), HUD_X + 90.0f, HUD_Y + 28.0f, 130.0f,
                   11.0f, colTextBright, HorizontalAlignment.center);
        drawLedToggle(c, cropped, dirty, scale, HUD_X + 14.0f, HUD_Y + 48.0f, 152.0f, 24.0f,
                      "VELOCITY", getBoolParam(Params.filterUseVelocity, false), colGold);

        drawVLine(c, HUD_X + 178.0f, HUD_Y + 14.0f, HUD_Y + HUD_H - 14.0f, RGBA(200, 220, 255, 22));

        const float hudCutMod = evalFilterModSpan(cast(float) getNormParam(Params.filterEnvAmount) * 2.0f - 1.0f);
        if (fabs(hudCutMod) > 0.015f) {
          const float baseN = cast(float) getNormParam(Params.filterCutoff);
          float endN = baseN + hudCutMod;
          if (endN < 0.0f) endN = 0.0f; if (endN > 1.0f) endN = 1.0f;
          const float a0 = 0.75f * PI_F + baseN * 1.50f * PI_F;
          const float a1 = 0.75f * PI_F + endN  * 1.50f * PI_F;
          drawArc(c, HUD_X + 230, dialCy, dialR + 3.2f, (a0 < a1) ? a0 : a1, (a0 < a1) ? a1 : a0,
                  RGBA(colModRed.r, colModRed.g, colModRed.b, 210), 1.8f);
        }
        const float cutHz = 24.0f * pow(800.0f, cast(float) getNormParam(Params.filterCutoff));
        drawDial(c, cropped, dirty, scale, HUD_X + 230, dialCy, dialR, getNormParam(Params.filterCutoff), false, colGold,
                 "CUTOFF", fmtFreq(cutHz, buf));
        drawDial(c, cropped, dirty, scale, HUD_X + 322, dialCy, dialR, getNormParam(Params.filterQ), false, colGold,
                 "RESO", fmtPct(cast(float) getNormParam(Params.filterQ) * 100.0f, buf));
        drawDial(c, cropped, dirty, scale, HUD_X + 414, dialCy, dialR, getNormParam(Params.filterEnvAmount), true, colCyan,
                 "ENV AMT", fmtPct(getFloatParam(Params.filterEnvAmount, 0.0f) * 100.0f, buf));
        drawDial(c, cropped, dirty, scale, HUD_X + 506, dialCy, dialR, getNormParam(Params.saturation), false, colOrange,
                 "DRIVE", fmtPct(cast(float) getNormParam(Params.saturation) * 100.0f, buf));
        drawDial(c, cropped, dirty, scale, HUD_X + 598, dialCy, dialR, getNormParam(Params.filterTrack), false, colGold,
                 "TRACK", fmtPct(getFloatParam(Params.filterTrack, 0.0f) * 100.0f, buf));
        break;

      case Stage.env:
        // Left: AMP / FLT / MOD tabs
        static immutable string[3] eSubs = ["AMP", "FLT", "MOD"];
        static immutable RGBA[3] eCols = [colCyan, colGold, colViolet];
        foreach (i; 0 .. 3) {
          const float ex = HUD_X + 12.0f + cast(float) i * 54.0f;
          const bool act = (_envSub == cast(EnvSub) i);
          drawHoverBtn(c, ex, HUD_Y + 16.0f, 50.0f, 26.0f, 8.0f);
          fillCircle(c, ex + 9.0f, HUD_Y + 29.0f, 2.2f, act ? eCols[i] : colLedOff);
          drawTxtFit(cropped, dirty, scale, eSubs[i], ex + 31.0f, HUD_Y + 29.0f, 34.0f, 10.0f,
                     act ? colTextBright : colTextMuted, HorizontalAlignment.center);
        }
        if (_envSub == EnvSub.mod) {
          const int md = getIntParam(Params.menvDest, 0);
          drawSoftWell(c, HUD_X + 12.0f, HUD_Y + 48.0f, 158.0f, 24.0f, 8.0f);
          drawTxtFit(cropped, dirty, scale, menvDestLabel(md), HUD_X + 91.0f, HUD_Y + 60.0f, 132.0f,
                     10.5f, colTextBright, HorizontalAlignment.center);
        } else {
          drawTxt(cropped, dirty, scale, "A · D · S · R", HUD_X + 91.0f, HUD_Y + 62.0f, 10.0f, colTextDim,
                  HorizontalAlignment.center, VerticalAlignment.baseline);
        }

        drawVLine(c, HUD_X + 182.0f, HUD_Y + 14.0f, HUD_Y + HUD_H - 14.0f, RGBA(200, 220, 255, 22));

        if (_envSub == EnvSub.amp) {
          drawDial(c, cropped, dirty, scale, HUD_X + 234, dialCy, dialR, getNormParam(Params.ampAttack), false, colCyan,
                   "ATK", fmtSec(getFloatParam(Params.ampAttack, 0.01f) - ParamBuilder.logBias, buf));
          drawDial(c, cropped, dirty, scale, HUD_X + 324, dialCy, dialR, getNormParam(Params.ampDecay), false, colCyan,
                   "DEC", fmtSec(getFloatParam(Params.ampDecay, 0.1f) - ParamBuilder.logBias, buf));
          drawDial(c, cropped, dirty, scale, HUD_X + 414, dialCy, dialR, getNormParam(Params.ampSustain), false, colCyan,
                   "SUS", fmtPct(cast(float) getNormParam(Params.ampSustain) * 100.0f, buf));
          drawDial(c, cropped, dirty, scale, HUD_X + 504, dialCy, dialR, getNormParam(Params.ampRelease), false, colCyan,
                   "REL", fmtSec(getFloatParam(Params.ampRelease, 0.05f) - ParamBuilder.logBias, buf));
          drawDial(c, cropped, dirty, scale, HUD_X + 594, dialCy, dialR, getNormParam(Params.ampVel), false, colCyan,
                   "VEL", fmtPct(getFloatParam(Params.ampVel, 1.0f) * 100.0f, buf));
        } else if (_envSub == EnvSub.filter) {
          drawDial(c, cropped, dirty, scale, HUD_X + 234, dialCy, dialR, getNormParam(Params.filterAttack), false, colGold,
                   "ATK", fmtSec(getFloatParam(Params.filterAttack, 0.01f) - ParamBuilder.logBias, buf));
          drawDial(c, cropped, dirty, scale, HUD_X + 324, dialCy, dialR, getNormParam(Params.filterDecay), false, colGold,
                   "DEC", fmtSec(getFloatParam(Params.filterDecay, 0.2f) - ParamBuilder.logBias, buf));
          drawDial(c, cropped, dirty, scale, HUD_X + 414, dialCy, dialR, getNormParam(Params.filterSustain), false, colGold,
                   "SUS", fmtPct(cast(float) getNormParam(Params.filterSustain) * 100.0f, buf));
          drawDial(c, cropped, dirty, scale, HUD_X + 504, dialCy, dialR, getNormParam(Params.filterRelease), false, colGold,
                   "REL", fmtSec(getFloatParam(Params.filterRelease, 0.1f) - ParamBuilder.logBias, buf));
          drawDial(c, cropped, dirty, scale, HUD_X + 594, dialCy, dialR, getNormParam(Params.filterEnvAmount), true, colGold,
                   "AMOUNT", fmtPct(getFloatParam(Params.filterEnvAmount, 0.0f) * 100.0f, buf));
        } else {
          drawDial(c, cropped, dirty, scale, HUD_X + 276, dialCy, dialR, getNormParam(Params.menvAttack), false, colViolet,
                   "ATK", fmtSec(getFloatParam(Params.menvAttack, 0.01f) - ParamBuilder.logBias, buf));
          drawDial(c, cropped, dirty, scale, HUD_X + 414, dialCy, dialR, getNormParam(Params.menvDecay), false, colViolet,
                   "DEC", fmtSec(getFloatParam(Params.menvDecay, 0.1f) - ParamBuilder.logBias, buf));
          drawDial(c, cropped, dirty, scale, HUD_X + 552, dialCy, dialR, getNormParam(Params.menvAmount), true, colViolet,
                   "AMOUNT", fmtPct(getFloatParam(Params.menvAmount, 0.0f) * 100.0f, buf));
        }
        break;

      case Stage.lfo:
        const bool isL1 = (_lfoSub == 0);
        const RGBA lCol = isL1 ? colEmerald : colViolet;
        drawHoverBtn(c, HUD_X + 12, HUD_Y + 14, 76, 24, 8.0f);
        fillCircle(c, HUD_X + 24, HUD_Y + 26, 2.3f, isL1 ? colEmerald : colLedOff);
        drawTxtFit(cropped, dirty, scale, "LFO 1", HUD_X + 56, HUD_Y + 26, 46, 10.5f, isL1 ? colTextBright : colTextMuted, HorizontalAlignment.center);
        drawHoverBtn(c, HUD_X + 94, HUD_Y + 14, 76, 24, 8.0f);
        fillCircle(c, HUD_X + 106, HUD_Y + 26, 2.3f, !isL1 ? colViolet : colLedOff);
        drawTxtFit(cropped, dirty, scale, "LFO 2", HUD_X + 138, HUD_Y + 26, 46, 10.5f, !isL1 ? colTextBright : colTextMuted, HorizontalAlignment.center);

        const int lWf = getIntParam(isL1 ? Params.lfo1Wave : Params.lfo2Wave, 0);
        const int lDs = getIntParam(isL1 ? Params.lfo1Dest : Params.lfo2Dest, 0);
        drawSoftWell(c, HUD_X + 12, HUD_Y + 46, 76, 26, 8.0f);
        drawTxtFit(cropped, dirty, scale, waveformShortLabel(lWf), HUD_X + 50, HUD_Y + 59, 64, 10.5f, colTextBright, HorizontalAlignment.center);
        drawSoftWell(c, HUD_X + 94, HUD_Y + 46, 76, 26, 8.0f);
        drawTxtFit(cropped, dirty, scale, lfoDestLabel(lDs), HUD_X + 132, HUD_Y + 59, 64, 10.5f, colTextBright, HorizontalAlignment.center);

        drawVLine(c, HUD_X + 182.0f, HUD_Y + 14.0f, HUD_Y + HUD_H - 14.0f, RGBA(200, 220, 255, 22));

        const int pSpd = isL1 ? Params.lfo1Speed : Params.lfo2Speed;
        const int pAmt = isL1 ? Params.lfo1Amount : Params.lfo2Amount;
        const int pSyn = isL1 ? Params.lfo1Sync : Params.lfo2Sync;
        const int pTrg = isL1 ? Params.lfo1Trigger : Params.lfo2Trigger;
        const int pMul = isL1 ? Params.lfo1Mul : Params.lfo2Mul;

        drawDial(c, cropped, dirty, scale, HUD_X + 244, dialCy, dialR, getNormParam(pSpd), false, lCol,
                 "SPEED", fmtPct(cast(float) getNormParam(pSpd) * 100.0f, buf));
        drawDial(c, cropped, dirty, scale, HUD_X + 350, dialCy, dialR, getNormParam(pAmt), false, lCol,
                 "AMOUNT", fmtPct(cast(float) getNormParam(pAmt) * 100.0f, buf));
        drawLedToggle(c, cropped, dirty, scale, HUD_X + 430, HUD_Y + 14, 106, 26, "SYNC", getBoolParam(pSyn, true), lCol);
        drawLedToggle(c, cropped, dirty, scale, HUD_X + 430, HUD_Y + 48, 106, 26, "RETRIG", getBoolParam(pTrg, false), lCol);
        drawSoftWell(c, HUD_X + 550, HUD_Y + 30, 108, 28, 9.0f);
        drawTxtFit(cropped, dirty, scale, mulLabel(getIntParam(pMul, 0)), HUD_X + 604, HUD_Y + 44, 88, 10.5f, colTextBright, HorizontalAlignment.center);
        break;

      case Stage.fx:
        static immutable string[4] fSubs = ["CHORUS", "DELAY", "MULTI", "TONE"];
        static immutable RGBA[4] fCols = [colCyan, colEmerald, colCoral, colGold];
        foreach (i; 0 .. 4) {
          const float sx = HUD_X + 12.0f + cast(float)(i % 2) * 82.0f;
          const float sy = HUD_Y + 14.0f + cast(float)(i / 2) * 34.0f;
          const bool act = (_fxSub == i);
          drawHoverBtn(c, sx, sy, 78.0f, 26.0f, 8.0f);
          fillCircle(c, sx + 10.0f, sy + 13.0f, 2.2f, act ? fCols[i] : colLedOff);
          drawTxtFit(cropped, dirty, scale, fSubs[i], sx + 45.0f, sy + 13.0f, 54.0f, 9.5f,
                     act ? colTextBright : colTextMuted, HorizontalAlignment.center);
        }
        drawVLine(c, HUD_X + 184.0f, HUD_Y + 14.0f, HUD_Y + HUD_H - 14.0f, RGBA(200, 220, 255, 22));

        if (_fxSub == 0) {
          drawLedToggle(c, cropped, dirty, scale, HUD_X + 198, HUD_Y + 30, 74, 28, "ON", getBoolParam(Params.chorusOn, false), colCyan);
          drawDial(c, cropped, dirty, scale, HUD_X + 322, dialCy, dialR, getNormParam(Params.chorusDepth), false, colCyan,
                   "DEPTH", fmtPct(getFloatParam(Params.chorusDepth, 0.5f) * 100.0f, buf));
          drawDial(c, cropped, dirty, scale, HUD_X + 416, dialCy, dialR, getNormParam(Params.chorusRate), false, colCyan,
                   "RATE", fmtHz1(getFloatParam(Params.chorusRate, 0.8f), buf));
          drawDial(c, cropped, dirty, scale, HUD_X + 510, dialCy, dialR, getNormParam(Params.chorusFeedback), true, colCyan,
                   "FEEDBK", fmtPct(getFloatParam(Params.chorusFeedback, 0.0f) * 100.0f, buf));
          drawDial(c, cropped, dirty, scale, HUD_X + 604, dialCy, dialR, getNormParam(Params.chorusLevel), false, colCyan,
                   "LEVEL", fmtDb1(getFloatParam(Params.chorusLevel, 0.0f), buf));
        } else if (_fxSub == 1) {
          drawSoftWell(c, HUD_X + 198, HUD_Y + 30, 78, 28, 8.0f);
          drawTxtFit(cropped, dirty, scale, delayLabel(getIntParam(Params.delayKind, 0)), HUD_X + 237, HUD_Y + 44, 66, 10.5f, colTextBright, HorizontalAlignment.center);
          drawDial(c, cropped, dirty, scale, HUD_X + 328, dialCy, dialR, getNormParam(Params.delayTime), false, colEmerald,
                   "TIME", fmtPct(cast(float) getNormParam(Params.delayTime) * 100.0f, buf));
          drawDial(c, cropped, dirty, scale, HUD_X + 422, dialCy, dialR, getNormParam(Params.delayFeedback), false, colEmerald,
                   "FEEDBK", fmtPct(getFloatParam(Params.delayFeedback, 0.0f) * 100.0f, buf));
          drawDial(c, cropped, dirty, scale, HUD_X + 516, dialCy, dialR, getNormParam(Params.delayTone), true, colEmerald,
                   "TONE", fmtSignedFloat(getFloatParam(Params.delayTone, 0.0f) * 100.0f, "%", buf));
          drawDial(c, cropped, dirty, scale, HUD_X + 610, dialCy, dialR, getNormParam(Params.delayMix), false, colEmerald,
                   "MIX", fmtPct(getFloatParam(Params.delayMix, 0.0f) * 100.0f, buf));
        } else if (_fxSub == 2) {
          drawSoftWell(c, HUD_X + 198, HUD_Y + 30, 96, 28, 8.0f);
          drawTxtFit(cropped, dirty, scale, effectLabel(getIntParam(Params.effectKind, 0)), HUD_X + 246, HUD_Y + 44, 84, 10.5f, colTextBright, HorizontalAlignment.center);
          drawDial(c, cropped, dirty, scale, HUD_X + 362, dialCy, dialR, getNormParam(Params.effectCtrl1), false, colCoral,
                   "CTRL 1", fmtPct(getFloatParam(Params.effectCtrl1, 0.5f) * 100.0f, buf));
          drawDial(c, cropped, dirty, scale, HUD_X + 478, dialCy, dialR, getNormParam(Params.effectCtrl2), false, colCoral,
                   "CTRL 2", fmtPct(getFloatParam(Params.effectCtrl2, 0.5f) * 100.0f, buf));
          drawDial(c, cropped, dirty, scale, HUD_X + 594, dialCy, dialR, getNormParam(Params.effectMix), false, colCoral,
                   "MIX", fmtPct(getFloatParam(Params.effectMix, 0.0f) * 100.0f, buf));
        } else {
          drawDial(c, cropped, dirty, scale, HUD_X + 258, dialCy, dialR, getNormParam(Params.eqFreq), false, colGold,
                   "FREQ", fmtPct(cast(float) getNormParam(Params.eqFreq) * 100.0f, buf));
          drawDial(c, cropped, dirty, scale, HUD_X + 372, dialCy, dialR, getNormParam(Params.eqLevel), true, colGold,
                   "GAIN", fmtSignedFloat(getFloatParam(Params.eqLevel, 0.0f) * 100.0f, "%", buf));
          drawDial(c, cropped, dirty, scale, HUD_X + 486, dialCy, dialR, getNormParam(Params.eqQ), false, colGold,
                   "Q", fmtPct(cast(float) getNormParam(Params.eqQ) * 100.0f, buf));
          drawDial(c, cropped, dirty, scale, HUD_X + 600, dialCy, dialR, getNormParam(Params.eqTone), true, colGold,
                   "TONE", fmtSignedFloat(getFloatParam(Params.eqTone, 0.0f) * 100.0f, "%", buf));
        }
        break;
    }
  }

  // ===========================================================================
  // 5. Full-Bleed Continuous Gradient Stereo Peak Meter (with Peak dB Readout)
  // ===========================================================================

  private void drawOutputMeter(ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale) {
    const float peakHold = (_meterHoldL > _meterHoldR) ? _meterHoldL : _meterHoldR;
    const float peakDb = (peakHold > 1e-5f) ? (20.0f * log10(peakHold)) : -99.0f;
    char[16] dbBuf;
    const(char)[] dbTxt;
    if (peakDb <= -60.0f) dbTxt = "-inf";
    else {
      const int n = snprintf(dbBuf.ptr, dbBuf.length, (peakDb >= 0.0f) ? "+%.1f" : "%.1f", cast(double) peakDb);
      dbTxt = (n > 0) ? dbBuf[0 .. n] : "0.0";
    }
    const RGBA dbCol = (peakDb >= -0.3f) ? RGBA(255, 86, 98, 255)
                     : ((peakDb >= -6.0f) ? RGBA(255, 206, 78, 240) : colTextMuted);
    drawTxt(cropped, dirty, scale, dbTxt, METER_X + 8.0f, METER_Y - 10.0f, 10.5f, dbCol,
            HorizontalAlignment.center, VerticalAlignment.baseline);

    const float[2] lvls = [_meterDispL, _meterDispR];
    const float[2] holds = [_meterHoldL, _meterHoldR];
    const float barW = 6.0f;
    const float[2] barXs = [METER_X, METER_X + 9.0f];

    foreach (ch; 0 .. 2) {
      fillBox(c, barXs[ch], METER_Y, barW, METER_H, RGBA(24, 32, 50, 95));
      const float norm = ampToMeterNorm(lvls[ch]);
      if (norm > 0.002f) {
        enum int SLICES = 48;
        const float fillH = METER_H * norm;
        const float sliceH = METER_H / cast(float) SLICES;
        foreach (s; 0 .. SLICES) {
          const float frac = (cast(float) s + 0.5f) / cast(float) SLICES;
          if (frac > norm) break;
          const float sy = METER_Y + METER_H - (cast(float)(s + 1) * sliceH);
          const float sh = (sy < METER_Y + METER_H - fillH) ? ((METER_Y + METER_H - cast(float) s * sliceH) - (METER_Y + METER_H - fillH)) : sliceH;
          if (sh <= 0.1f) continue;
          c.fillStyle = meterGradCol(frac);
          c.fillRect(barXs[ch], (sy < METER_Y + METER_H - fillH) ? (METER_Y + METER_H - fillH) : sy, barW, sh + 0.5f);
        }
      }
      const float hNorm = ampToMeterNorm(holds[ch]);
      if (hNorm > 0.01f) {
        fillBox(c, barXs[ch], METER_Y + METER_H * (1.0f - hNorm), barW, 2.0f, meterGradCol(hNorm));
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
    float r, g, b;
    if (t < 0.35f) {
      const float k = t / 0.35f;
      r = 46.0f + k * (46.0f - 46.0f); g = 114.0f + k * (216.0f - 114.0f); b = 248.0f + k * (244.0f - 248.0f);
    } else if (t < 0.70f) {
      const float k = (t - 0.35f) / 0.35f;
      r = 46.0f + k * (112.0f - 46.0f); g = 216.0f + k * (234.0f - 216.0f); b = 244.0f + k * (114.0f - 244.0f);
    } else if (t < 0.88f) {
      const float k = (t - 0.70f) / 0.18f;
      r = 112.0f + k * (255.0f - 112.0f); g = 234.0f + k * (206.0f - 234.0f); b = 114.0f + k * (58.0f - 114.0f);
    } else {
      const float k = (t - 0.88f) / 0.12f;
      r = 255.0f; g = 206.0f + k * (68.0f - 206.0f); b = 58.0f + k * (76.0f - 58.0f);
    }
    return RGBA(cast(ubyte) r, cast(ubyte) g, cast(ubyte) b, 245);
  }

  // ===========================================================================
  // 6. Interactive Bottom Fade-In Gradient Keyboard (Minimal C2..C6 Labels)
  // ===========================================================================

  private void drawInteractiveKeyboard(ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale) {
    enum int BG_SLICES = 10;
    const float bgSliceH = KB_H / cast(float) BG_SLICES;
    foreach (s; 0 .. BG_SLICES) {
      const float t = (cast(float) s + 0.5f) / cast(float) BG_SLICES;
      c.fillStyle = RGBA(6, 8, 14, cast(ubyte)(t * t * 180.0f));
      c.fillRect(0, KB_Y + s * bgSliceH, BASE_WIDTH, bgSliceH + 0.6f);
    }

    // ---- Left Pitch Bend (PB) & Mod Wheel (MOD) vertical glass wheels (`x = 0 .. 48`) ----
    const float trkY = KB_Y + 4.0f;
    const float trkH = KB_H - 16.0f; // 40px vertical travel + 12px micro label below
    const float trkMidY = trkY + trkH * 0.5f;
    const float pbVal  = (_client !is null) ? _client.guiPitchBend : 0.0f; // -1..+1
    const float modVal = (_client !is null) ? _client.guiModWheel  : 0.0f; //  0..+1

    // Pitch Bend wheel (`x = 6..22`)
    drawGlassPanel(c, 6.0f, trkY, 16.0f, trkH, RGBA(12, 13, 24, 215), RGBA(214, 206, 255, 42), 4.0f);
    drawHLine(c, 8.0f, 20.0f, trkMidY, RGBA(214, 206, 255, 58));
    const float pbY = trkMidY - pbVal * (trkH * 0.44f);
    if (fabs(pbVal) > 0.02f) {
      const float fy0 = (pbY < trkMidY) ? pbY : trkMidY;
      const float fh  = fabs(pbY - trkMidY);
      fillBox(c, 8.5f, fy0, 11.0f, fh, RGBA(colPurple.r, colPurple.g, colPurple.b, 128));
    }
    fillBox(c, 7.5f, pbY - 2.0f, 13.0f, 4.0f, (fabs(pbVal) > 0.02f) ? colTextBright : colPurple);
    drawTxt(cropped, dirty, scale, "PB", 14.0f, KB_Y + KB_H - 2.5f, 8.5f, colTextDim,
            HorizontalAlignment.center, VerticalAlignment.baseline);

    // Mod Wheel (`x = 26..42`)
    drawGlassPanel(c, 26.0f, trkY, 16.0f, trkH, RGBA(12, 13, 24, 215), RGBA(214, 206, 255, 42), 4.0f);
    const float modY = trkY + trkH - 3.0f - modVal * (trkH - 6.0f);
    if (modVal > 0.02f) {
      fillBox(c, 28.5f, modY, 11.0f, (trkY + trkH - 2.0f) - modY, RGBA(colPurple.r, colPurple.g, colPurple.b, 132));
    }
    fillBox(c, 27.5f, modY - 2.0f, 13.0f, 4.0f, (modVal > 0.02f) ? colTextBright : colPurpleSoft);
    drawTxt(cropped, dirty, scale, "MD", 34.0f, KB_Y + KB_H - 2.5f, 8.5f, colTextDim,
            HorizontalAlignment.center, VerticalAlignment.baseline);

    const float keysX = KB_WHEEL_W;
    const float keysW = cast(float) BASE_WIDTH - KB_WHEEL_W;
    const float wkW = keysW / cast(float) KB_WHITES;
    const int baseMidi = (_kbOctave + 1) * 12; // _kbOctave=1 -> C1 (MIDI 24)

    static immutable int[7] whitePc = [0, 2, 4, 5, 7, 9, 11];
    static immutable int[7] blackAfter = [1, 3, -1, 6, 8, 10, -1];

    enum int WK_SLICES = 10;
    const float wkSliceH = KB_H / cast(float) WK_SLICES;
    foreach (wi; 0 .. KB_WHITES) {
      const int oct = wi / 7, step = wi % 7;
      const int midi = baseMidi + oct * 12 + whitePc[step];
      const bool active = isNoteActive(midi);
      const float kx = keysX + cast(float) wi * wkW;

      foreach (s; 0 .. WK_SLICES) {
        const float t = (cast(float) s + 0.5f) / cast(float) WK_SLICES;
        const float fade = t * t;
        c.fillStyle = active
          ? RGBA(182, 136, 255, cast(ubyte)(52.0f + fade * 200.0f))
          : RGBA(218, 222, 242, cast(ubyte)(5.0f + fade * 196.0f));
        c.fillRect(kx + 0.5f, KB_Y + s * wkSliceH, wkW - 1.0f, wkSliceH + 0.6f);
      }

      if (step == 0) {
        char[8] cBuf;
        const int n = snprintf(cBuf.ptr, cBuf.length, "C%d", _kbOctave + oct);
        if (n > 0) {
          drawTxt(cropped, dirty, scale, cBuf[0 .. n], kx + wkW * 0.5f, KB_Y + KB_H - 4.5f, 10.0f,
                  active ? RGBA(10, 14, 24, 230) : RGBA(24, 34, 52, 175),
                  HorizontalAlignment.center, VerticalAlignment.baseline);
        }
      }
    }

    enum int BK_SLICES = 8;
    const float bkH = KB_H * 0.56f;
    const float bkSliceH = bkH / cast(float) BK_SLICES;
    const float bkW = wkW * 0.60f;
    foreach (wi; 0 .. KB_WHITES - 1) {
      const int oct = wi / 7, step = wi % 7;
      if (blackAfter[step] < 0) continue;
      const int midi = baseMidi + oct * 12 + blackAfter[step];
      const bool active = isNoteActive(midi);
      const float bx = keysX + (cast(float) wi + 1.0f) * wkW - bkW * 0.5f;

      foreach (s; 0 .. BK_SLICES) {
        const float t = (cast(float) s + 0.5f) / cast(float) BK_SLICES;
        const float fade = t * 0.85f + 0.15f * t * t;
        c.fillStyle = active
          ? RGBA(236, 124, 232, cast(ubyte)(58.0f + fade * 194.0f))
          : RGBA(10, 11, 20, cast(ubyte)(16.0f + fade * 236.0f));
        c.fillRect(bx, KB_Y + s * bkSliceH, bkW, bkSliceH + 0.6f);
      }
    }
  }

  private int hitTestKeyboardNote(float x, float y) const {
    if (y < KB_Y || y > BASE_HEIGHT || x < KB_WHEEL_W || x > BASE_WIDTH) return -1;
    const float lx = x - KB_WHEEL_W;
    const float wkW = (cast(float) BASE_WIDTH - KB_WHEEL_W) / cast(float) KB_WHITES;
    const int baseMidi = (_kbOctave + 1) * 12;
    static immutable int[7] whitePc = [0, 2, 4, 5, 7, 9, 11];
    static immutable int[7] blackAfter = [1, 3, -1, 6, 8, 10, -1];

    const float bkH = KB_H * 0.56f, bkW = wkW * 0.60f;
    if (y <= KB_Y + bkH) {
      foreach (wi; 0 .. KB_WHITES - 1) {
        if (blackAfter[wi % 7] < 0) continue;
        const float bx = (cast(float) wi + 1.0f) * wkW - bkW * 0.5f;
        if (lx >= bx && lx <= bx + bkW) return baseMidi + (wi / 7) * 12 + blackAfter[wi % 7];
      }
    }
    const int wi = cast(int)(lx / wkW);
    if (wi >= 0 && wi < KB_WHITES) return baseMidi + (wi / 7) * 12 + whitePc[wi % 7];
    return -1;
  }

  private bool isNoteActive(int midi) const {
    if (midi < 0 || midi >= 128) return false;
    if (_mouseHeldNote == midi) return true;
    return (_client !is null) ? _client.activeNotes[midi] : false;
  }

  // ===========================================================================
  // 7. Frosted-Glass Auto Dropdown / Drop-Up Popup Menus
  // ===========================================================================

  private enum PopupMenu {
    none, preset, voice, oscWave, filterKind, menvDest, lfoWave, lfoDest, lfoMul, delayKind, effectKind
  }

  private struct PopupGeo {
    float x, y, w, h, rowH;
    int count, paramIdx;
    bool valid;
  }

  private Click openMenuAt(PopupMenu m, float ax, float ay, float aw, float ah) {
    _openMenu = m;
    _menuAnchorX = ax;
    _menuAnchorY = ay;
    _menuAnchorW = aw;
    _menuAnchorH = ah;
    return Click.handled;
  }

  private PopupGeo computePopupGeo(PopupMenu m) const {
    PopupGeo g;
    if (m == PopupMenu.none) return g;
    const float ax = _menuAnchorX;
    const float ay = _menuAnchorY;
    const float aw = _menuAnchorW;
    const float ah = _menuAnchorH;
    float mw = 136;
    const float rowH = 26.0f;
    int cnt = 0, pid = -1;

    final switch (m) {
      case PopupMenu.none: return g;
      case PopupMenu.preset:
        mw = 166; cnt = PRESET_COUNT; pid = -1; break;
      case PopupMenu.voice:
        mw = 112; cnt = cast(int) EnumMembers!VoiceKind.length; pid = Params.voiceKind; break;
      case PopupMenu.oscWave:
        mw = 158; cnt = cast(int) EnumMembers!Waveform.length;
        pid = (_oscSub == OscSub.osc1) ? Params.osc1Waveform : ((_oscSub == OscSub.osc2) ? Params.osc2Waveform : Params.oscSubWaveform); break;
      case PopupMenu.filterKind:
        mw = 152; cnt = cast(int) EnumMembers!FilterKind.length; pid = Params.filterKind; break;
      case PopupMenu.menvDest:
        mw = 158; cnt = cast(int) EnumMembers!MEnvDest.length; pid = Params.menvDest; break;
      case PopupMenu.lfoWave:
        mw = 126; cnt = cast(int) EnumMembers!Waveform.length;
        pid = (_lfoSub == 0) ? Params.lfo1Wave : Params.lfo2Wave; break;
      case PopupMenu.lfoDest:
        mw = 122; cnt = cast(int) EnumMembers!LfoDest.length;
        pid = (_lfoSub == 0) ? Params.lfo1Dest : Params.lfo2Dest; break;
      case PopupMenu.lfoMul:
        mw = 112; cnt = cast(int) EnumMembers!Multiplier.length;
        pid = (_lfoSub == 0) ? Params.lfo1Mul : Params.lfo2Mul; break;
      case PopupMenu.delayKind:
        mw = 120; cnt = cast(int) EnumMembers!DelayKind.length; pid = Params.delayKind; break;
      case PopupMenu.effectKind:
        mw = 136; cnt = cast(int) EnumMembers!EffectKind.length; pid = Params.effectKind; break;
    }

    const float mh = cast(float) cnt * rowH + 12.0f;
    float mx = ax + (aw - mw) * 0.5f;
    if (mx < 10.0f) mx = 10.0f;
    if (mx + mw > BASE_WIDTH - 10.0f) mx = BASE_WIDTH - 10.0f - mw;

    const float belowY = ay + ah + 6.0f;
    const float aboveY = ay - mh - 6.0f;
    const float my = (belowY + mh <= BASE_HEIGHT - 10.0f) ? belowY : ((aboveY >= 10.0f) ? aboveY : (BASE_HEIGHT - mh) * 0.5f);

    g.x = mx; g.y = my; g.w = mw; g.h = mh; g.rowH = rowH; g.count = cnt; g.paramIdx = pid; g.valid = true;
    return g;
  }

  private void drawPopupMenu(ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale) {
    if (_openMenu == PopupMenu.none) return;
    const auto g = computePopupGeo(_openMenu);
    if (!g.valid) { _openMenu = PopupMenu.none; return; }

    drawCockpitGlassSurface(c, cropped, dirty, scale, g.x, g.y, g.w, g.h, 14.0f);
    pathRoundedRect(c, g.x + 1, g.y + 1, g.w - 2, g.h - 2, 13.0f);
    c.fillStyle = RGBA(10, 14, 24, 112);
    c.fill();

    const int cur = (_openMenu == PopupMenu.preset) ? currentPresetIdx() : getIntParam(g.paramIdx, 0);
    foreach (i; 0 .. g.count) {
      const float ry = g.y + 6.0f + cast(float) i * g.rowH;
      const float rcy = ry + g.rowH * 0.5f;
      drawHoverBtn(c, g.x + 5, ry + 1, g.w - 10, g.rowH - 2, 8.0f);
      if (i == cur) fillCircle(c, g.x + 15, rcy, 2.5f, stageAccent());

      string lbl = "";
      final switch (_openMenu) {
        case PopupMenu.none: break;
        case PopupMenu.preset: lbl = presetLabel(i); break;
        case PopupMenu.voice: lbl = (i == 2) ? "LEGATO" : ((i == 1) ? "MONO" : "POLY"); break;
        case PopupMenu.oscWave: case PopupMenu.lfoWave: lbl = waveformLabel(i); break;
        case PopupMenu.filterKind: lbl = filterLabel(i); break;
        case PopupMenu.menvDest: lbl = menvDestLabel(i); break;
        case PopupMenu.lfoDest: lbl = lfoDestLabel(i); break;
        case PopupMenu.lfoMul: lbl = mulLabel(i); break;
        case PopupMenu.delayKind: lbl = delayLabel(i); break;
        case PopupMenu.effectKind: lbl = effectLabel(i); break;
      }
      drawTxtFit(cropped, dirty, scale, lbl, g.x + 26, rcy, g.w - 34, 11.0f,
                 (i == cur) ? colTextBright : colTextMuted, HorizontalAlignment.left);
    }
  }

  // ===========================================================================
  // 8. Interactive Mouse Handling (Direct Stage Manipulation + HUD + Keyboard)
  // ===========================================================================

  Click handleMouseClick(float x, float y, int button, bool isDoubleClick, MouseState mstate) {
    _hoverX = x; _hoverY = y;

    // 1. Open popup menu intercepts first
    if (_openMenu != PopupMenu.none) {
      const auto g = computePopupGeo(_openMenu);
      if (g.valid && inRect(x, y, g.x, g.y, g.w, g.h)) {
        const int idx = cast(int)((y - (g.y + 6.0f)) / g.rowH);
        if (idx >= 0 && idx < g.count) {
          if (_openMenu == PopupMenu.preset) applyPreset(idx);
          else setIntParam(g.paramIdx, idx);
        }
        _openMenu = PopupMenu.none;
        return Click.handled;
      }
      _openMenu = PopupMenu.none;
      return Click.handled;
    }

    // 2. Chrome-Style Attached Top Tab Bar clicks (y=0..44)
    if (y >= 0 && y <= 44) {
      foreach (i; 0 .. 6) {
        const float bx = 138.0f + cast(float) i * 60.0f;
        if (inRect(x, y, bx, 6, 58, 38)) {
          _stage = cast(Stage) i;
          return Click.handled;
        }
      }
      // Factory Preset Browser (`<` | dropdown | `>`)
      if (inRect(x, y, 506, 10, 18, 24)) {
        applyPreset((currentPresetIdx() + PRESET_COUNT - 1) % PRESET_COUNT);
        return Click.handled;
      }
      if (inRect(x, y, 526, 10, 112, 24)) return openMenuAt(PopupMenu.preset, 526, 10, 112, 24);
      if (inRect(x, y, 640, 10, 18, 24)) {
        applyPreset((currentPresetIdx() + 1) % PRESET_COUNT);
        return Click.handled;
      }
      if (inRect(x, y, 668, 10, 60, 24)) return openMenuAt(PopupMenu.voice, 668, 10, 60, 24);
      if (inRect(x, y, 732, 10, 68, 24)) return startParamDrag(Params.voicePoly, y, isDoubleClick);
      if (inRect(x, y, 804, 10, 72, 24)) return startParamDrag(Params.voicePortament, y, isDoubleClick);
      if (inRect(x, y, 880, 10, 96, 24)) return startParamDrag(Params.ampGain, y, isDoubleClick);
      if (inRect(x, y, 980, 10, 90, 24)) return startParamDrag(Params.eqPan, y, isDoubleClick);
      return Click.handled;
    }

    // 3. Bottom Interactive Keyboard + PB / MOD Wheels (`y >= KB_Y`)
    if (y >= KB_Y) {
      if (x < KB_WHEEL_W) {
        if (x < 24.0f) {
          _dragMode = DragMode.pitchWheel;
          applyPitchWheelDrag(y);
        } else {
          _dragMode = DragMode.modWheel;
          applyModWheelDrag(y);
        }
        return Click.startDrag;
      }
      const int note = hitTestKeyboardNote(x, y);
      if (note >= 0) {
        _dragMode = DragMode.keyboard;
        _mouseHeldNote = note;
        if (_client !is null) _client.enqueueGuiNoteOn(note, 96);
        return Click.startDrag;
      }
      return Click.handled;
    }

    // 3B. Right-side Spectrogram / Phasegram click toggle!
    if (inRect(x, y, SPEC_X, SPEC_Y, SPEC_W, SPEC_H)) {
      _showPhasegram = !_showPhasegram;
      return Click.handled;
    }

    // 4. MAIN Signal-Chain Overview clicks
    if (_stage == Stage.main) {
      return handleMainOverviewClick(x, y, isDoubleClick);
    }

    // 5. Floating Frosted-Glass HUD (detail tabs)
    if (inRect(x, y, HUD_X, HUD_Y, HUD_W, HUD_H)) {
      return handleHudClick(x, y, isDoubleClick);
    }

    // 5. Direct Manipulation on the Hero Visualizer Stage!
    if (_stage == Stage.filter) {
      _dragMode = DragMode.filterXY;
      applyFilterXY(x, y);
      return Click.startDrag;
    }
    if (_stage == Stage.env) {
      // Check nearest of the 4 A/D/S/R nodes
      int best = -1;
      float bestD2 = 28.0f * 28.0f;
      foreach (n; 0 .. 4) {
        const float dx = x - _envNodeX[n], dy = y - _envNodeY[n];
        const float d2 = dx * dx + dy * dy;
        if (d2 < bestD2) { bestD2 = d2; best = n; }
      }
      if (best >= 0) {
        _dragMode = DragMode.envNode;
        _dragEnvNode = best;
        return Click.startDrag;
      }
    }
    return Click.unhandled;
  }

  private Click handleMainOverviewClick(float x, float y, bool dbl) {
    const float deckX = 12.0f, topY = 54.0f;
    const float xSub = deckX, xO1 = deckX + 166.0f, xO2 = xO1 + 250.0f, xFlt = xO2 + 250.0f;
    const float topDialY = topY + 218.0f;
    const float xEnv = deckX, xLfo2 = xEnv + 312.0f, xFx2 = xLfo2 + 304.0f;
    const float gBotY = 336.0f, gBotDialY = 538.0f;

    // Upper Deck: SUB
    if (inRect(x, y, xSub + 78, topY + 9, 76, 22)) { _oscSub = OscSub.sub; return openMenuAt(PopupMenu.oscWave, xSub + 78, topY + 9, 76, 22); }
    if (hitDial(x, y, xSub + 46, topDialY)) return startParamDrag(Params.oscSubVol, y, dbl);
    if (inRect(x, y, xSub + 86, topDialY - 12, 68, 24)) { toggleBool(Params.oscSubOct); return Click.handled; }

    // Upper Deck: OSC 1
    if (inRect(x, y, xO1 + 154, topY + 9, 82, 22)) { _oscSub = OscSub.osc1; return openMenuAt(PopupMenu.oscWave, xO1 + 154, topY + 9, 82, 22); }
    if (hitDial(x, y, xO1 + 36,  topDialY)) return startParamDrag(Params.osc1Det, y, dbl);
    if (hitDial(x, y, xO1 + 95,  topDialY)) return startParamDrag(Params.osc1Unison, y, dbl);
    if (hitDial(x, y, xO1 + 154, topDialY)) return startParamDrag(Params.osc1FM, y, dbl);
    if (hitDial(x, y, xO1 + 213, topDialY)) return startParamDrag(Params.oscPulseWidth, y, dbl);

    // Upper Deck: OSC 2
    if (inRect(x, y, xO2 + 64, topY + 9, 44, 22)) { toggleBool(Params.osc2Sync); return Click.handled; }
    if (inRect(x, y, xO2 + 110, topY + 9, 44, 22)) { toggleBool(Params.osc2Ring); return Click.handled; }
    if (inRect(x, y, xO2 + 158, topY + 9, 78, 22)) { _oscSub = OscSub.osc2; return openMenuAt(PopupMenu.oscWave, xO2 + 158, topY + 9, 78, 22); }
    if (hitDial(x, y, xO2 + 36,  topDialY)) return startParamDrag(Params.osc2Pitch, y, dbl);
    if (hitDial(x, y, xO2 + 95,  topDialY)) return startParamDrag(Params.osc2Fine, y, dbl);
    if (hitDial(x, y, xO2 + 154, topDialY)) return startParamDrag(Params.oscMix, y, dbl);
    if (hitDial(x, y, xO2 + 213, topDialY)) return startParamDrag(Params.oscPhase, y, dbl);

    // Upper Deck: FILTER
    if (inRect(x, y, xFlt + 154, topY + 9, 84, 22)) return openMenuAt(PopupMenu.filterKind, xFlt + 154, topY + 9, 84, 22);
    if (hitDial(x, y, xFlt + 36,  topDialY)) return startParamDrag(Params.filterCutoff, y, dbl);
    if (hitDial(x, y, xFlt + 96,  topDialY)) return startParamDrag(Params.filterQ, y, dbl);
    if (hitDial(x, y, xFlt + 156, topDialY)) return startParamDrag(Params.filterEnvAmount, y, dbl);
    if (hitDial(x, y, xFlt + 216, topDialY)) return startParamDrag(Params.saturation, y, dbl);

    // Lower Tier: ENV
    foreach (i; 0 .. 3) {
      if (inRect(x, y, xEnv + 56.0f + cast(float) i * 54.0f, gBotY + 6, 50, 24)) { _envSub = cast(EnvSub) i; return Click.handled; }
    }
    if (_envSub == EnvSub.mod && inRect(x, y, xEnv + 228, gBotY + 6, 72, 20)) return openMenuAt(PopupMenu.menvDest, xEnv + 228, gBotY + 6, 72, 20);
    if (_envSub == EnvSub.amp) {
      if (hitDial(x, y, xEnv + 42,  gBotDialY)) return startParamDrag(Params.ampAttack, y, dbl);
      if (hitDial(x, y, xEnv + 118, gBotDialY)) return startParamDrag(Params.ampDecay, y, dbl);
      if (hitDial(x, y, xEnv + 194, gBotDialY)) return startParamDrag(Params.ampSustain, y, dbl);
      if (hitDial(x, y, xEnv + 270, gBotDialY)) return startParamDrag(Params.ampRelease, y, dbl);
    } else if (_envSub == EnvSub.filter) {
      if (hitDial(x, y, xEnv + 42,  gBotDialY)) return startParamDrag(Params.filterAttack, y, dbl);
      if (hitDial(x, y, xEnv + 118, gBotDialY)) return startParamDrag(Params.filterDecay, y, dbl);
      if (hitDial(x, y, xEnv + 194, gBotDialY)) return startParamDrag(Params.filterSustain, y, dbl);
      if (hitDial(x, y, xEnv + 270, gBotDialY)) return startParamDrag(Params.filterRelease, y, dbl);
    } else {
      if (hitDial(x, y, xEnv + 66,  gBotDialY)) return startParamDrag(Params.menvAttack, y, dbl);
      if (hitDial(x, y, xEnv + 156, gBotDialY)) return startParamDrag(Params.menvDecay, y, dbl);
      if (hitDial(x, y, xEnv + 246, gBotDialY)) return startParamDrag(Params.menvAmount, y, dbl);
    }

    // Lower Tier: LFO
    if (inRect(x, y, xLfo2 + 14, gBotY + 6, 56, 24)) { _lfoSub = 0; return Click.handled; }
    if (inRect(x, y, xLfo2 + 74, gBotY + 6, 56, 24)) { _lfoSub = 1; return Click.handled; }
    if (inRect(x, y, xLfo2 + 178, gBotY + 6, 54, 20)) return openMenuAt(PopupMenu.lfoWave, xLfo2 + 178, gBotY + 6, 54, 20);
    if (inRect(x, y, xLfo2 + 236, gBotY + 6, 56, 20)) return openMenuAt(PopupMenu.lfoDest, xLfo2 + 236, gBotY + 6, 56, 20);
    const bool isL1 = (_lfoSub == 0);
    if (hitDial(x, y, xLfo2 + 52,  gBotDialY)) return startParamDrag(isL1 ? Params.lfo1Speed : Params.lfo2Speed, y, dbl);
    if (hitDial(x, y, xLfo2 + 132, gBotDialY)) return startParamDrag(isL1 ? Params.lfo1Amount : Params.lfo2Amount, y, dbl);
    if (inRect(x, y, xLfo2 + 192, gBotDialY - 14, 96, 24)) { toggleBool(isL1 ? Params.lfo1Sync : Params.lfo2Sync); return Click.handled; }
    if (inRect(x, y, xLfo2 + 192, gBotDialY + 13, 96, 24)) return openMenuAt(PopupMenu.lfoMul, xLfo2 + 192, gBotDialY + 13, 96, 24);

    // Lower Tier: FX (Per-tab Power icon ⏻ + `CHR | DLY | FX | EQ` Chrome tabs)
    if (inRect(x, y, xFx2 + 6, gBotY + 7, 20, 20)) { toggleFxSubPower(_fxSub); return Click.handled; }
    foreach (i; 0 .. 4) {
      if (inRect(x, y, xFx2 + 50.0f + cast(float) i * 42.0f, gBotY + 6, 40, 24)) { _fxSub = i; return Click.handled; }
    }
    if (_fxSub == 0) {
      if (hitDial(x, y, xFx2 + 42,  gBotDialY)) return startParamDrag(Params.chorusDepth, y, dbl);
      if (hitDial(x, y, xFx2 + 116, gBotDialY)) return startParamDrag(Params.chorusRate, y, dbl);
      if (hitDial(x, y, xFx2 + 190, gBotDialY)) return startParamDrag(Params.chorusFeedback, y, dbl);
      if (hitDial(x, y, xFx2 + 264, gBotDialY)) return startParamDrag(Params.chorusLevel, y, dbl);
    } else if (_fxSub == 1) {
      if (inRect(x, y, xFx2 + 224, gBotY + 6, 68, 20)) return openMenuAt(PopupMenu.delayKind, xFx2 + 224, gBotY + 6, 68, 20);
      if (hitDial(x, y, xFx2 + 42,  gBotDialY)) return startParamDrag(Params.delayTime, y, dbl);
      if (hitDial(x, y, xFx2 + 116, gBotDialY)) return startParamDrag(Params.delayFeedback, y, dbl);
      if (hitDial(x, y, xFx2 + 190, gBotDialY)) return startParamDrag(Params.delayTone, y, dbl);
      if (hitDial(x, y, xFx2 + 264, gBotDialY)) return startParamDrag(Params.delayMix, y, dbl);
    } else if (_fxSub == 2) {
      if (inRect(x, y, xFx2 + 224, gBotY + 6, 68, 20)) return openMenuAt(PopupMenu.effectKind, xFx2 + 224, gBotY + 6, 68, 20);
      if (hitDial(x, y, xFx2 + 42,  gBotDialY)) return startParamDrag(Params.effectCtrl1, y, dbl);
      if (hitDial(x, y, xFx2 + 116, gBotDialY)) return startParamDrag(Params.effectCtrl2, y, dbl);
      if (hitDial(x, y, xFx2 + 190, gBotDialY)) return startParamDrag(Params.effectMix, y, dbl);
      if (hitDial(x, y, xFx2 + 264, gBotDialY)) return startParamDrag(Params.eqTone, y, dbl);
    } else {
      if (hitDial(x, y, xFx2 + 42,  gBotDialY)) return startParamDrag(Params.eqFreq, y, dbl);
      if (hitDial(x, y, xFx2 + 116, gBotDialY)) return startParamDrag(Params.eqLevel, y, dbl);
      if (hitDial(x, y, xFx2 + 190, gBotDialY)) return startParamDrag(Params.eqQ, y, dbl);
      if (hitDial(x, y, xFx2 + 264, gBotDialY)) return startParamDrag(Params.eqTone, y, dbl);
    }
    return Click.handled;
  }

  private Click handleHudClick(float x, float y, bool dbl) {
    const float dialCy = HUD_Y + 46.0f;
    final switch (_stage) {
      case Stage.main: return Click.handled;
      case Stage.osc:
        foreach (i; 0 .. 3) {
          if (inRect(x, y, HUD_X + 12.0f + cast(float) i * 54.0f, HUD_Y + 12.0f, 50.0f, 24.0f)) {
            _oscSub = cast(OscSub) i; return Click.handled;
          }
        }
        if (inRect(x, y, HUD_X + 12, HUD_Y + 46, 158, 26)) return openMenuAt(PopupMenu.oscWave, HUD_X + 12, HUD_Y + 46, 158, 26);
        if (_oscSub == OscSub.osc1) {
          if (hitDial(x, y, HUD_X + 234, dialCy)) return startParamDrag(Params.osc1Det, y, dbl);
          if (hitDial(x, y, HUD_X + 324, dialCy)) return startParamDrag(Params.osc1Unison, y, dbl);
          if (hitDial(x, y, HUD_X + 414, dialCy)) return startParamDrag(Params.osc1FM, y, dbl);
          if (hitDial(x, y, HUD_X + 504, dialCy)) return startParamDrag(Params.oscPulseWidth, y, dbl);
          if (hitDial(x, y, HUD_X + 594, dialCy)) return startParamDrag(Params.oscMix, y, dbl);
        } else if (_oscSub == OscSub.osc2) {
          if (hitDial(x, y, HUD_X + 234, dialCy)) return startParamDrag(Params.osc2Pitch, y, dbl);
          if (hitDial(x, y, HUD_X + 324, dialCy)) return startParamDrag(Params.osc2Fine, y, dbl);
          if (hitDial(x, y, HUD_X + 414, dialCy)) return startParamDrag(Params.oscMix, y, dbl);
          if (inRect(x, y, HUD_X + 474, HUD_Y + 14, 90, 26)) { toggleBool(Params.osc2Sync); return Click.handled; }
          if (inRect(x, y, HUD_X + 572, HUD_Y + 14, 90, 26)) { toggleBool(Params.osc2Ring); return Click.handled; }
          if (inRect(x, y, HUD_X + 474, HUD_Y + 48, 188, 26)) { toggleBool(Params.osc2Track); return Click.handled; }
        } else {
          if (hitDial(x, y, HUD_X + 234, dialCy)) return startParamDrag(Params.oscSubVol, y, dbl);
          if (hitDial(x, y, HUD_X + 324, dialCy)) return startParamDrag(Params.oscKeyShift, y, dbl);
          if (hitDial(x, y, HUD_X + 414, dialCy)) return startParamDrag(Params.oscTune, y, dbl);
          if (hitDial(x, y, HUD_X + 504, dialCy)) return startParamDrag(Params.oscPhase, y, dbl);
          if (inRect(x, y, HUD_X + 566, HUD_Y + 31, 98, 28)) { toggleBool(Params.oscSubOct); return Click.handled; }
        }
        return Click.handled;

      case Stage.filter:
        if (inRect(x, y, HUD_X + 14, HUD_Y + 14, 152, 28)) return openMenuAt(PopupMenu.filterKind, HUD_X + 14, HUD_Y + 14, 152, 28);
        if (inRect(x, y, HUD_X + 14, HUD_Y + 48, 152, 24)) { toggleBool(Params.filterUseVelocity); return Click.handled; }
        if (hitDial(x, y, HUD_X + 230, dialCy)) return startParamDrag(Params.filterCutoff, y, dbl);
        if (hitDial(x, y, HUD_X + 322, dialCy)) return startParamDrag(Params.filterQ, y, dbl);
        if (hitDial(x, y, HUD_X + 414, dialCy)) return startParamDrag(Params.filterEnvAmount, y, dbl);
        if (hitDial(x, y, HUD_X + 506, dialCy)) return startParamDrag(Params.saturation, y, dbl);
        if (hitDial(x, y, HUD_X + 598, dialCy)) return startParamDrag(Params.filterTrack, y, dbl);
        return Click.handled;

      case Stage.env:
        foreach (i; 0 .. 3) {
          if (inRect(x, y, HUD_X + 12.0f + cast(float) i * 54.0f, HUD_Y + 16.0f, 50.0f, 26.0f)) {
            _envSub = cast(EnvSub) i; return Click.handled;
          }
        }
        if (_envSub == EnvSub.mod && inRect(x, y, HUD_X + 12, HUD_Y + 48, 158, 24)) {
          return openMenuAt(PopupMenu.menvDest, HUD_X + 12, HUD_Y + 48, 158, 24);
        }
        if (_envSub == EnvSub.amp) {
          if (hitDial(x, y, HUD_X + 234, dialCy)) return startParamDrag(Params.ampAttack, y, dbl);
          if (hitDial(x, y, HUD_X + 324, dialCy)) return startParamDrag(Params.ampDecay, y, dbl);
          if (hitDial(x, y, HUD_X + 414, dialCy)) return startParamDrag(Params.ampSustain, y, dbl);
          if (hitDial(x, y, HUD_X + 504, dialCy)) return startParamDrag(Params.ampRelease, y, dbl);
          if (hitDial(x, y, HUD_X + 594, dialCy)) return startParamDrag(Params.ampVel, y, dbl);
        } else if (_envSub == EnvSub.filter) {
          if (hitDial(x, y, HUD_X + 234, dialCy)) return startParamDrag(Params.filterAttack, y, dbl);
          if (hitDial(x, y, HUD_X + 324, dialCy)) return startParamDrag(Params.filterDecay, y, dbl);
          if (hitDial(x, y, HUD_X + 414, dialCy)) return startParamDrag(Params.filterSustain, y, dbl);
          if (hitDial(x, y, HUD_X + 504, dialCy)) return startParamDrag(Params.filterRelease, y, dbl);
          if (hitDial(x, y, HUD_X + 594, dialCy)) return startParamDrag(Params.filterEnvAmount, y, dbl);
        } else {
          if (hitDial(x, y, HUD_X + 276, dialCy)) return startParamDrag(Params.menvAttack, y, dbl);
          if (hitDial(x, y, HUD_X + 414, dialCy)) return startParamDrag(Params.menvDecay, y, dbl);
          if (hitDial(x, y, HUD_X + 552, dialCy)) return startParamDrag(Params.menvAmount, y, dbl);
        }
        return Click.handled;

      case Stage.lfo:
        if (inRect(x, y, HUD_X + 12, HUD_Y + 14, 76, 24)) { _lfoSub = 0; return Click.handled; }
        if (inRect(x, y, HUD_X + 94, HUD_Y + 14, 76, 24)) { _lfoSub = 1; return Click.handled; }
        if (inRect(x, y, HUD_X + 12, HUD_Y + 46, 76, 26)) return openMenuAt(PopupMenu.lfoWave, HUD_X + 12, HUD_Y + 46, 76, 26);
        if (inRect(x, y, HUD_X + 94, HUD_Y + 46, 76, 26)) return openMenuAt(PopupMenu.lfoDest, HUD_X + 94, HUD_Y + 46, 76, 26);
        const bool isL1 = (_lfoSub == 0);
        if (hitDial(x, y, HUD_X + 244, dialCy)) return startParamDrag(isL1 ? Params.lfo1Speed : Params.lfo2Speed, y, dbl);
        if (hitDial(x, y, HUD_X + 350, dialCy)) return startParamDrag(isL1 ? Params.lfo1Amount : Params.lfo2Amount, y, dbl);
        if (inRect(x, y, HUD_X + 430, HUD_Y + 14, 106, 26)) { toggleBool(isL1 ? Params.lfo1Sync : Params.lfo2Sync); return Click.handled; }
        if (inRect(x, y, HUD_X + 430, HUD_Y + 48, 106, 26)) { toggleBool(isL1 ? Params.lfo1Trigger : Params.lfo2Trigger); return Click.handled; }
        if (inRect(x, y, HUD_X + 550, HUD_Y + 30, 108, 28)) return openMenuAt(PopupMenu.lfoMul, HUD_X + 550, HUD_Y + 30, 108, 28);
        return Click.handled;

      case Stage.fx:
        foreach (i; 0 .. 4) {
          if (inRect(x, y, HUD_X + 12.0f + cast(float)(i % 2) * 82.0f, HUD_Y + 14.0f + cast(float)(i / 2) * 34.0f, 78, 26)) {
            _fxSub = i; return Click.handled;
          }
        }
        if (_fxSub == 0) {
          if (inRect(x, y, HUD_X + 198, HUD_Y + 30, 74, 28)) { toggleBool(Params.chorusOn); return Click.handled; }
          if (hitDial(x, y, HUD_X + 322, dialCy)) return startParamDrag(Params.chorusDepth, y, dbl);
          if (hitDial(x, y, HUD_X + 416, dialCy)) return startParamDrag(Params.chorusRate, y, dbl);
          if (hitDial(x, y, HUD_X + 510, dialCy)) return startParamDrag(Params.chorusFeedback, y, dbl);
          if (hitDial(x, y, HUD_X + 604, dialCy)) return startParamDrag(Params.chorusLevel, y, dbl);
        } else if (_fxSub == 1) {
          if (inRect(x, y, HUD_X + 198, HUD_Y + 30, 78, 28)) return openMenuAt(PopupMenu.delayKind, HUD_X + 198, HUD_Y + 30, 78, 28);
          if (hitDial(x, y, HUD_X + 328, dialCy)) return startParamDrag(Params.delayTime, y, dbl);
          if (hitDial(x, y, HUD_X + 422, dialCy)) return startParamDrag(Params.delayFeedback, y, dbl);
          if (hitDial(x, y, HUD_X + 516, dialCy)) return startParamDrag(Params.delayTone, y, dbl);
          if (hitDial(x, y, HUD_X + 610, dialCy)) return startParamDrag(Params.delayMix, y, dbl);
        } else if (_fxSub == 2) {
          if (inRect(x, y, HUD_X + 198, HUD_Y + 30, 96, 28)) return openMenuAt(PopupMenu.effectKind, HUD_X + 198, HUD_Y + 30, 96, 28);
          if (hitDial(x, y, HUD_X + 362, dialCy)) return startParamDrag(Params.effectCtrl1, y, dbl);
          if (hitDial(x, y, HUD_X + 478, dialCy)) return startParamDrag(Params.effectCtrl2, y, dbl);
          if (hitDial(x, y, HUD_X + 594, dialCy)) return startParamDrag(Params.effectMix, y, dbl);
        } else {
          if (hitDial(x, y, HUD_X + 258, dialCy)) return startParamDrag(Params.eqFreq, y, dbl);
          if (hitDial(x, y, HUD_X + 372, dialCy)) return startParamDrag(Params.eqLevel, y, dbl);
          if (hitDial(x, y, HUD_X + 486, dialCy)) return startParamDrag(Params.eqQ, y, dbl);
          if (hitDial(x, y, HUD_X + 600, dialCy)) return startParamDrag(Params.eqTone, y, dbl);
        }
        return Click.handled;
    }
  }

  void handleMouseMove(float x, float y) { _hoverX = x; _hoverY = y; }

  void handleMouseDrag(float x, float y, float dx, float dy, MouseState mstate) {
    _hoverX = x; _hoverY = y;
    if (_dragMode == DragMode.param && _dragParamIdx >= 0) {
      const double sens = mstate.shiftPressed ? 0.0018 : 0.0055;
      setNormParam(_dragParamIdx, _dragStartNorm + cast(double)(_dragStartY - y) * sens);
    } else if (_dragMode == DragMode.filterXY) {
      applyFilterXY(x, y);
    } else if (_dragMode == DragMode.envNode) {
      applyEnvNodeDrag(x, y);
    } else if (_dragMode == DragMode.pitchWheel) {
      applyPitchWheelDrag(y);
    } else if (_dragMode == DragMode.modWheel) {
      applyModWheelDrag(y);
    } else if (_dragMode == DragMode.keyboard) {
      const int note = hitTestKeyboardNote(x, y);
      if (note != _mouseHeldNote) {
        if (_mouseHeldNote >= 0 && _client !is null) _client.enqueueGuiNoteOff(_mouseHeldNote);
        _mouseHeldNote = note;
        if (note >= 0 && _client !is null) _client.enqueueGuiNoteOn(note, 96);
      }
    }
  }

  void handleStopDrag() {
    if (_dragMode == DragMode.keyboard && _mouseHeldNote >= 0) {
      if (_client !is null) _client.enqueueGuiNoteOff(_mouseHeldNote);
      _mouseHeldNote = -1;
    } else if (_dragMode == DragMode.pitchWheel) {
      // Classic synth spring-return to center on Pitch Bend release!
      if (_client !is null) _client.enqueueGuiPitchBend(0.0f);
    }
    _dragMode = DragMode.none;
    _dragParamIdx = -1;
  }

  private void applyPitchWheelDrag(float y) {
    const float trkY = KB_Y + 4.0f;
    const float trkH = KB_H - 16.0f;
    const float midY = trkY + trkH * 0.5f;
    float pb = (midY - y) / (trkH * 0.44f);
    if (pb < -1.0f) pb = -1.0f;
    if (pb >  1.0f) pb =  1.0f;
    if (_client !is null) _client.enqueueGuiPitchBend(pb);
  }

  private void applyModWheelDrag(float y) {
    const float trkY = KB_Y + 4.0f;
    const float trkH = KB_H - 16.0f;
    float mw = ((trkY + trkH - 3.0f) - y) / (trkH - 6.0f);
    if (mw < 0.0f) mw = 0.0f;
    if (mw > 1.0f) mw = 1.0f;
    if (_client !is null) _client.guiModWheel = mw;
    setNormParam(Params.lfo1Amount, cast(double) mw);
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
    return Click.startDrag;
  }

  private void applyFilterXY(float x, float y) {
    double cn = cast(double) x / cast(double) BASE_WIDTH;
    double rn = 1.0 - cast(double)(y - 78.0f) / 360.0;
    setNormParam(Params.filterCutoff, cn);
    setNormParam(Params.filterQ, rn);
  }

  private void applyEnvNodeDrag(float x, float y) {
    const float padL = 72.0f, uw = cast(float) BASE_WIDTH - 156.0f;
    const float topY = 104.0f, botY = 468.0f, uh = botY - topY;
    const int pA = (_envSub == EnvSub.amp) ? Params.ampAttack : ((_envSub == EnvSub.filter) ? Params.filterAttack : Params.menvAttack);
    const int pD = (_envSub == EnvSub.amp) ? Params.ampDecay  : ((_envSub == EnvSub.filter) ? Params.filterDecay  : Params.menvDecay);
    const int pS = (_envSub == EnvSub.amp) ? Params.ampSustain : Params.filterSustain;
    const int pR = (_envSub == EnvSub.amp) ? Params.ampRelease : Params.filterRelease;

    if (_dragEnvNode == 0) {
      setNormParam(pA, ((x - padL) / uw - 0.04) / 0.26);
    } else if (_dragEnvNode == 1) {
      setNormParam(pD, ((x - _envNodeX[0]) / uw - 0.04) / 0.26);
      if (_envSub != EnvSub.mod) setNormParam(pS, (botY - y) / uh);
    } else if (_dragEnvNode == 2 && _envSub != EnvSub.mod) {
      setNormParam(pS, (botY - y) / uh);
    } else if (_dragEnvNode == 3 && _envSub != EnvSub.mod) {
      setNormParam(pR, ((x - _envNodeX[2]) / uw - 0.04) / 0.24);
    }
  }

  private static bool hitDial(float px, float py, float cx, float cy) pure @nogc nothrow @safe {
    const float dx = px - cx, dy = py - cy;
    return (dx * dx + dy * dy) <= (28.0f * 28.0f);
  }

  // ===========================================================================
  // 9. DSP Visual Math + Frosted-Glass Primitives (`docs/design_v1.md`)
  // ===========================================================================

  private RGBA stageAccent() const pure @nogc nothrow @safe {
    final switch (_stage) {
      case Stage.main:   return colCyan;
      case Stage.osc:    return (_oscSub == OscSub.osc2) ? colCoral : ((_oscSub == OscSub.sub) ? colViolet : colCyan);
      case Stage.filter: return colGold;
      case Stage.env:    return (_envSub == EnvSub.filter) ? colGold : ((_envSub == EnvSub.mod) ? colViolet : colCyan);
      case Stage.lfo:    return (_lfoSub == 0) ? colEmerald : colViolet;
      case Stage.fx:     return colCyan;
    }
  }

  private static float filterFreqToX(float hz) pure @nogc nothrow @safe {
    if (hz < 20.0f) hz = 20.0f;
    if (hz > 20000.0f) hz = 20000.0f;
    return (log(hz / 20.0f) / log(1000.0f)) * cast(float) BASE_WIDTH;
  }

  private static float sampleWaveform(int wf, float phase, float pw) pure @nogc nothrow @safe {
    float p = phase - cast(float) cast(int) phase;
    if (p < 0.0f) p += 1.0f;
    switch (wf) {
      case Waveform.sine:     return sin(p * 2.0f * PI_F);
      case Waveform.saw:      return 1.0f - 2.0f * p;
      case Waveform.pulse:    return (p < pw) ? 0.86f : -0.86f;
      case Waveform.triangle: return (p < 0.25f) ? (4.0f * p) : ((p < 0.75f) ? (2.0f - 4.0f * p) : (4.0f * p - 4.0f));
      case Waveform.noise:
        const float h = sin(p * 127.1f) * 43758.5453f;
        return (h - cast(int) h) * 1.6f - 0.8f;
      default: return sin(p * 2.0f * PI_F);
    }
  }

  private static float evalFilterMagDb(int kind, float freq, float cut, float resoN) pure @nogc nothrow @safe {
    if (kind == 0) return 0.0f;
    const float r = freq / (cut > 1.0f ? cut : 1.0f);
    const float r2 = r * r;
    const float Q = 0.65f + resoN * 4.8f;
    float mag = 1.0f;
    switch (kind) {
      case 4: mag = 1.0f / sqrt(1.0f + r2); break; // LP6
      case 5: mag = 1.0f / sqrt((1.0f - r2) * (1.0f - r2) + (r / Q) * (r / Q)); break; // LP12
      case 6: case 7: // LP24 / 303 LP
        const float m1 = 1.0f / sqrt((1.0f - r2) * (1.0f - r2) + (r / (Q * 0.82f)) * (r / (Q * 0.82f)));
        mag = m1 * m1; break;
      case 1: mag = r / sqrt(1.0f + r2); break; // HP6
      case 2: mag = r2 / sqrt((1.0f - r2) * (1.0f - r2) + (r / Q) * (r / Q)); break; // HP12
      case 3: mag = (r / Q) / sqrt((1.0f - r2) * (1.0f - r2) + (r / Q) * (r / Q)); break; // BP12
      default: break;
    }
    if (mag < 1e-4f) mag = 1e-4f;
    return 20.0f * log10(mag);
  }

  /// Analytic phase response in wrapped degrees [-180..+180] for KDR/EQ-style filter phase trace!
  private static float evalFilterPhaseDeg(int kind, float freq, float cut, float resoN) pure @nogc nothrow @safe {
    if (kind == 0) return 0.0f;
    import std.math : atan2;
    const float r = freq / (cut > 1.0f ? cut : 1.0f);
    const float r2 = r * r;
    const float Q = 0.65f + resoN * 4.8f;
    float rad = 0.0f;
    switch (kind) {
      case 4: rad = -atan2(r, 1.0f); break; // LP6
      case 5: rad = -atan2(r / Q, 1.0f - r2); break; // LP12
      case 6: case 7: rad = -2.0f * atan2(r / (Q * 0.82f), 1.0f - r2); break; // LP24 / LP DL
      case 1: rad = PI_F * 0.5f - atan2(r, 1.0f); break; // HP6
      case 2: rad = PI_F - atan2(r / Q, 1.0f - r2); break; // HP12
      case 3: rad = PI_F * 0.5f - atan2(r / Q, 1.0f - r2); break; // BP12
      default: break;
    }
    float deg = rad * (180.0f / PI_F);
    while (deg >  180.0f) deg -= 360.0f;
    while (deg < -180.0f) deg += 360.0f;
    return deg;
  }

  private void drawCockpitGlassSurface(
      ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale,
      float x, float y, float w, float h, float rad) const {
    applyFrostedGlassBlur(cropped, dirty, scale, x + 2.0f, y + 2.0f, w - 4.0f, h - 4.0f);
    drawGlassPanel(c, x, y, w, h, RGBA(14, 18, 30, 174), RGBA(214, 228, 255, 56), rad);
    pathRoundedRect(c, x + 1.0f, y + 1.0f, w - 2.0f, h * 0.44f, rad);
    c.fillStyle = RGBA(220, 234, 255, 11);
    c.fill();
  }

  private void drawHoverBtn(ref Canvas c, float x, float y, float w, float h, float rad = 9.0f) const {
    if (inRect(_hoverX, _hoverY, x, y, w, h)) {
      drawGlassPanel(c, x, y, w, h, RGBA(255, 255, 255, 22), RGBA(255, 255, 255, 52), rad);
    }
  }

  private void drawSoftWell(ref Canvas c, float x, float y, float w, float h, float rad = 9.0f) const {
    const bool hov = inRect(_hoverX, _hoverY, x, y, w, h);
    drawGlassPanel(c, x, y, w, h, hov ? RGBA(255, 255, 255, 24) : RGBA(255, 255, 255, 9),
                   hov ? RGBA(255, 255, 255, 54) : RGBA(0, 0, 0, 0), rad);
  }

  private void drawLedToggle(
      ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale,
      float x, float y, float w, float h, string label, bool on, RGBA accent) {
    drawHoverBtn(c, x, y, w, h, 8.0f);
    fillCircle(c, x + 13.0f, y + h * 0.5f, 2.5f, on ? accent : colLedOff);
    drawTxtFit(cropped, dirty, scale, label, x + (w + 14.0f) * 0.5f, y + h * 0.5f, w - 24.0f, 10.5f,
               on ? colTextBright : colTextMuted, HorizontalAlignment.center);
  }

  private void drawDial(
      ref Canvas c, ImageRef!RGBA cropped, box2i dirty, float scale,
      float cx, float cy, float r, double normValD, bool bipolar, RGBA accent,
      string label, const(char)[] valueText) {
    float nv = cast(float) normValD;
    if (nv < 0.0f) nv = 0.0f;
    if (nv > 1.0f) nv = 1.0f;

    const float startAng = 0.75f * PI_F, sweepAng = 1.50f * PI_F;
    const float valAng = startAng + nv * sweepAng;
    const float sc = (_renderScale > 0.0f) ? _renderScale : 1.0f;
    cx = snapToScale(cx, sc);
    cy = snapToScale(cy, sc);

    fillCircle(c, cx, cy, r - 3.5f, RGBA(12, 16, 26, 130));
    strokeCircle(c, cx, cy, r - 3.5f, RGBA(210, 228, 255, 76), physBorder(sc));
    drawArc(c, cx, cy, r, startAng, startAng + sweepAng, RGBA(110, 128, 168, 52), 2.8f);

    if (bipolar) {
      const float midAng = startAng + 0.5f * sweepAng;
      if (valAng >= midAng) drawArc(c, cx, cy, r, midAng, valAng, accent, 3.0f);
      else drawArc(c, cx, cy, r, valAng, midAng, accent, 3.0f);
    } else if (nv > 0.005f) {
      drawArc(c, cx, cy, r, startAng, valAng, accent, 3.0f);
    }

    drawThickLine(c, cx + cos(valAng) * (r * 0.32f), cy + sin(valAng) * (r * 0.32f),
                  cx + cos(valAng) * (r - 4.5f), cy + sin(valAng) * (r - 4.5f), 1.9f, colTextBright);

    drawTxt(cropped, dirty, scale, label, cx, cy - r - 6.0f, 10.5f, colTextMuted,
            HorizontalAlignment.center, VerticalAlignment.baseline);
    drawTxt(cropped, dirty, scale, valueText, cx, cy + r + 13.5f, 11.0f, colTextBright,
            HorizontalAlignment.center, VerticalAlignment.baseline);
  }

  private static void applyFrostedGlassBlur(
      ImageRef!RGBA cropped, box2i dirty, float scale,
      float lx, float ly, float lw, float lh) {
    int x0 = cast(int)(lx * scale) - dirty.min.x;
    int y0 = cast(int)(ly * scale) - dirty.min.y;
    int x1 = cast(int)((lx + lw) * scale) - dirty.min.x;
    int y1 = cast(int)((ly + lh) * scale) - dirty.min.y;
    if (x0 < 0) x0 = 0; if (y0 < 0) y0 = 0;
    if (x1 > cropped.w) x1 = cropped.w; if (y1 > cropped.h) y1 = cropped.h;
    const int w = x1 - x0, h = y1 - y0;
    if (w <= 4 || h <= 4) return;
    enum int MAX_DIM = 2048;
    if (w > MAX_DIM || h > MAX_DIM) return;
    const int rad = (scale >= 1.5f) ? 6 : 4;
    const int span = rad * 2 + 1;
    RGBA[MAX_DIM] lineBuf;

    foreach (pass; 0 .. 2) {
      foreach (y; y0 .. y1) {
        auto row = cropped.scanline(y);
        int sr = 0, sg = 0, sb = 0;
        foreach (k; -rad .. rad + 1) {
          int sx = x0 + k; if (sx < x0) sx = x0; if (sx >= x1) sx = x1 - 1;
          sr += row[sx].r; sg += row[sx].g; sb += row[sx].b;
        }
        foreach (i; 0 .. w) {
          lineBuf[i] = RGBA(cast(ubyte)(sr / span), cast(ubyte)(sg / span), cast(ubyte)(sb / span), 255);
          int ox = x0 + i - rad; if (ox < x0) ox = x0;
          int ix = x0 + i + rad + 1; if (ix >= x1) ix = x1 - 1;
          sr += cast(int) row[ix].r - cast(int) row[ox].r;
          sg += cast(int) row[ix].g - cast(int) row[ox].g;
          sb += cast(int) row[ix].b - cast(int) row[ox].b;
        }
        row[x0 .. x1] = lineBuf[0 .. w];
      }
      foreach (x; x0 .. x1) {
        int sr = 0, sg = 0, sb = 0;
        foreach (k; -rad .. rad + 1) {
          int sy = y0 + k; if (sy < y0) sy = y0; if (sy >= y1) sy = y1 - 1;
          const RGBA p = cropped.scanline(sy)[x];
          sr += p.r; sg += p.g; sb += p.b;
        }
        foreach (i; 0 .. h) {
          lineBuf[i] = RGBA(cast(ubyte)(sr / span), cast(ubyte)(sg / span), cast(ubyte)(sb / span), 255);
          int oy = y0 + i - rad; if (oy < y0) oy = y0;
          int iy = y0 + i + rad + 1; if (iy >= y1) iy = y1 - 1;
          const RGBA pin = cropped.scanline(iy)[x], pout = cropped.scanline(oy)[x];
          sr += cast(int) pin.r - cast(int) pout.r;
          sg += cast(int) pin.g - cast(int) pout.g;
          sb += cast(int) pin.b - cast(int) pout.b;
        }
        foreach (i; 0 .. h) cropped.scanline(y0 + i)[x] = lineBuf[i];
      }
    }
  }

  private void drawGlassPanel(
      ref Canvas c, float x, float y, float w, float h, RGBA fill, RGBA border, float rad = 14.0f) const {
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
  private static bool inRect(float px, float py, float x, float y, float w, float h) pure @nogc nothrow @safe {
    return px >= x && px <= x + w && py >= y && py <= y + h;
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

  private void drawTxt(
      ImageRef!RGBA cropped, box2i dirty, float scale, const(char)[] text,
      float lx, float ly, float sizePx, RGBA col,
      HorizontalAlignment hAlign, VerticalAlignment vAlign = VerticalAlignment.center) {
    if (_font is null || text.length == 0) return;
    const float effPx = (sizePx < 10.5f) ? 10.5f : sizePx;
    float scaledPx = snapF(effPx * scale);
    if (scaledPx < 8.5f) scaledPx = 8.5f;
    const float px = snapF(lx * scale - cast(float) dirty.min.x);
    const float py = snapF(ly * scale - cast(float) dirty.min.y);
    cropped.fillText(_font, text, scaledPx, 0.25f * scale, col, px, py, hAlign, vAlign);
  }

  private void drawTxtFit(
      ImageRef!RGBA cropped, box2i dirty, float scale, const(char)[] text,
      float lx, float ly, float maxW, float sizePx, RGBA col, HorizontalAlignment hAlign) {
    if (_font is null || text.length == 0) return;
    float effPx = (sizePx < 10.0f) ? 10.0f : sizePx;
    float scaledPx = snapF(effPx * scale);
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
    const float px = snapF(lx * scale - cast(float) dirty.min.x);
    const float py = snapF(ly * scale - cast(float) dirty.min.y);
    cropped.fillText(_font, text, scaledPx, lsp, col, px, py, hAlign, VerticalAlignment.center);
  }

  // ===========================================================================
  // 10. Parameter Accessors & Formatters
  // ===========================================================================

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
    if (idx < 0 || idx >= cast(int) _params.length) return;
    auto p = cast(BoolParameter) _params[idx];
    if (p is null) return;
    setBoolParam(idx, !p.valueAtomic());
  }
  private void setBoolParam(int idx, bool v) {
    if (idx < 0 || idx >= cast(int) _params.length) return;
    auto p = cast(BoolParameter) _params[idx];
    if (p is null) return;
    if (_hasClient) { p.beginParamEdit(); p.setFromGUI(v); p.endParamEdit(); }
    else p.setFromHost(v ? 1.0 : 0.0);
  }
  private void setIntParam(int idx, int v) {
    if (idx < 0 || idx >= cast(int) _params.length) return;
    auto p = cast(IntegerParameter) _params[idx];
    if (p is null) return;
    if (v < p.minValue()) v = p.minValue();
    if (v > p.maxValue()) v = p.maxValue();
    if (_hasClient) { p.beginParamEdit(); p.setFromGUI(v); p.endParamEdit(); }
    else {
      const int span = p.maxValue() - p.minValue();
      p.setFromHost((span > 0) ? (cast(double)(v - p.minValue()) / cast(double) span) : 0.0);
    }
  }
  private void setNormParam(int idx, double norm) {
    if (idx < 0 || idx >= cast(int) _params.length) return;
    if (norm < 0.0) norm = 0.0;
    if (norm > 1.0) norm = 1.0;
    auto p = _params[idx];
    if (_hasClient) {
      if (auto fp = cast(FloatParameter) p) { fp.beginParamEdit(); fp.setFromGUINormalized(norm); fp.endParamEdit(); return; }
      if (auto ip = cast(IntegerParameter) p) { ip.beginParamEdit(); ip.setFromGUINormalized(norm); ip.endParamEdit(); return; }
      if (auto bp = cast(BoolParameter) p) { bp.beginParamEdit(); bp.setFromGUI(norm >= 0.5); bp.endParamEdit(); return; }
    }
    p.setFromHost(norm);
  }

  private enum int PRESET_COUNT = 8;
  package int currentPresetIdx() const { return getIntParam(Params.presetIndex, 0); }
  private static string presetLabel(int i) pure @nogc nothrow @safe {
    static immutable string[PRESET_COUNT] lbls = [
      "Init Saw", "Hyper Supersaw", "Acid 303 Bass", "Dream Pad",
      "Pluck Bell", "PWM Strings", "Sub Reese Bass", "Cyber Arp Lead"
    ];
    return (i >= 0 && i < PRESET_COUNT) ? lbls[i] : "Init Saw";
  }

  private void applyPreset(int idx) {
    if (idx < 0 || idx >= PRESET_COUNT) return;
    // Reset all sound parameters to clean defaults before applying curated sound patch
    foreach (pIdx; 0 .. cast(int) _params.length) {
      if (pIdx == Params.presetIndex) continue;
      setNormParam(pIdx, _params[pIdx].getNormalizedDefault());
    }
    setIntParam(Params.presetIndex, idx);
    switch (idx) {
      case 0: // Init Saw
        setIntParam(Params.osc1Waveform, Waveform.saw);
        setIntParam(Params.osc1Unison, 1);
        setNormParam(Params.oscMix, 0.0);
        setIntParam(Params.filterKind, FilterKind.LP24);
        setNormParam(Params.filterCutoff, 0.85);
        setNormParam(Params.filterQ, 0.12);
        setNormParam(Params.ampGain, 0.75);
        break;
      case 1: // Hyper Supersaw
        setIntParam(Params.osc1Waveform, Waveform.saw);
        setNormParam(Params.osc1Det, 0.45);
        setIntParam(Params.osc1Unison, 7);
        setNormParam(Params.osc1FM, 0.16);
        setIntParam(Params.osc2Waveform, Waveform.pulse);
        setNormParam(Params.oscMix, 0.36);
        setBoolParam(Params.osc2Sync, true);
        setIntParam(Params.filterKind, FilterKind.LP24);
        setNormParam(Params.filterCutoff, 0.56);
        setNormParam(Params.filterQ, 0.54);
        setNormParam(Params.filterEnvAmount, 0.68);
        setNormParam(Params.saturation, 0.28);
        setNormParam(Params.ampAttack, 0.18);
        setNormParam(Params.ampDecay, 0.44);
        setNormParam(Params.ampSustain, 0.64);
        setNormParam(Params.ampRelease, 0.38);
        setNormParam(Params.lfo1Amount, 0.45);
        setBoolParam(Params.chorusOn, true);
        setNormParam(Params.delayMix, 0.24);
        setNormParam(Params.ampGain, 0.78);
        break;
      case 2: // Acid 303 Bass
        setIntParam(Params.voiceKind, 1); // MONO
        setNormParam(Params.voicePortament, 0.28);
        setIntParam(Params.osc1Waveform, Waveform.saw);
        setIntParam(Params.osc1Unison, 1);
        setNormParam(Params.oscSubVol, 0.55);
        setBoolParam(Params.oscSubOct, true);
        setIntParam(Params.filterKind, FilterKind.LP24);
        setNormParam(Params.filterCutoff, 0.26);
        setNormParam(Params.filterQ, 0.78);
        setNormParam(Params.filterEnvAmount, 0.84);
        setNormParam(Params.filterAttack, 0.01);
        setNormParam(Params.filterDecay, 0.34);
        setNormParam(Params.filterSustain, 0.10);
        setNormParam(Params.saturation, 0.62);
        setNormParam(Params.ampAttack, 0.01);
        setNormParam(Params.ampDecay, 0.38);
        setNormParam(Params.ampSustain, 0.45);
        setNormParam(Params.ampRelease, 0.14);
        setNormParam(Params.ampGain, 0.78);
        break;
      case 3: // Dream Pad
        setIntParam(Params.osc1Waveform, Waveform.triangle);
        setNormParam(Params.osc1Det, 0.62);
        setIntParam(Params.osc1Unison, 5);
        setIntParam(Params.osc2Waveform, Waveform.saw);
        setIntParam(Params.osc2Pitch, 12);
        setNormParam(Params.oscMix, 0.42);
        setIntParam(Params.filterKind, FilterKind.LP12);
        setNormParam(Params.filterCutoff, 0.48);
        setNormParam(Params.filterQ, 0.24);
        setNormParam(Params.filterEnvAmount, 0.62);
        setNormParam(Params.ampAttack, 0.62);
        setNormParam(Params.ampDecay, 0.55);
        setNormParam(Params.ampSustain, 0.82);
        setNormParam(Params.ampRelease, 0.72);
        setNormParam(Params.lfo1Speed, 0.22);
        setNormParam(Params.lfo1Amount, 0.38);
        setBoolParam(Params.chorusOn, true);
        setNormParam(Params.delayMix, 0.36);
        setNormParam(Params.delayFeedback, 0.48);
        setNormParam(Params.ampGain, 0.74);
        break;
      case 4: // Pluck Bell
        setIntParam(Params.osc1Waveform, Waveform.sine);
        setNormParam(Params.osc1FM, 0.52);
        setIntParam(Params.osc2Waveform, Waveform.triangle);
        setIntParam(Params.osc2Pitch, 12);
        setNormParam(Params.oscMix, 0.38);
        setIntParam(Params.filterKind, FilterKind.LP12);
        setNormParam(Params.filterCutoff, 0.34);
        setNormParam(Params.filterQ, 0.36);
        setNormParam(Params.filterEnvAmount, 0.82);
        setNormParam(Params.filterAttack, 0.01);
        setNormParam(Params.filterDecay, 0.32);
        setNormParam(Params.filterSustain, 0.04);
        setNormParam(Params.ampAttack, 0.01);
        setNormParam(Params.ampDecay, 0.42);
        setNormParam(Params.ampSustain, 0.0);
        setNormParam(Params.ampRelease, 0.46);
        setNormParam(Params.delayMix, 0.32);
        setNormParam(Params.ampGain, 0.80);
        break;
      case 5: // PWM Strings
        setIntParam(Params.osc1Waveform, Waveform.pulse);
        setNormParam(Params.oscPulseWidth, 0.34);
        setNormParam(Params.osc1Det, 0.38);
        setIntParam(Params.osc1Unison, 5);
        setIntParam(Params.osc2Waveform, Waveform.pulse);
        setNormParam(Params.oscMix, 0.45);
        setIntParam(Params.filterKind, FilterKind.LP12);
        setNormParam(Params.filterCutoff, 0.64);
        setNormParam(Params.filterQ, 0.18);
        setNormParam(Params.ampAttack, 0.48);
        setNormParam(Params.ampSustain, 0.88);
        setNormParam(Params.ampRelease, 0.56);
        setIntParam(Params.lfo1Dest, 4); // PW
        setNormParam(Params.lfo1Speed, 0.30);
        setNormParam(Params.lfo1Amount, 0.55);
        setBoolParam(Params.chorusOn, true);
        setNormParam(Params.ampGain, 0.74);
        break;
      case 6: // Sub Reese Bass
        setIntParam(Params.voiceKind, 2); // LEGATO
        setNormParam(Params.voicePortament, 0.36);
        setIntParam(Params.osc1Waveform, Waveform.saw);
        setNormParam(Params.osc1Det, 0.58);
        setIntParam(Params.osc1Unison, 5);
        setNormParam(Params.oscSubVol, 0.82);
        setBoolParam(Params.oscSubOct, true);
        setIntParam(Params.filterKind, FilterKind.LP24);
        setNormParam(Params.filterCutoff, 0.32);
        setNormParam(Params.filterQ, 0.38);
        setNormParam(Params.saturation, 0.46);
        setNormParam(Params.ampAttack, 0.06);
        setNormParam(Params.ampSustain, 0.90);
        setNormParam(Params.ampRelease, 0.22);
        setNormParam(Params.ampGain, 0.80);
        break;
      case 7: // Cyber Arp Lead
        setIntParam(Params.osc1Waveform, Waveform.saw);
        setNormParam(Params.osc1Det, 0.26);
        setIntParam(Params.osc1Unison, 3);
        setIntParam(Params.osc2Waveform, Waveform.pulse);
        setBoolParam(Params.osc2Sync, true);
        setBoolParam(Params.osc2Ring, true);
        setNormParam(Params.oscMix, 0.48);
        setIntParam(Params.filterKind, FilterKind.BP12);
        setNormParam(Params.filterCutoff, 0.58);
        setNormParam(Params.filterQ, 0.56);
        setNormParam(Params.filterEnvAmount, 0.76);
        setNormParam(Params.ampAttack, 0.01);
        setNormParam(Params.ampDecay, 0.28);
        setNormParam(Params.ampSustain, 0.24);
        setNormParam(Params.ampRelease, 0.20);
        setNormParam(Params.delayMix, 0.34);
        setNormParam(Params.effectMix, 0.28);
        setNormParam(Params.ampGain, 0.78);
        break;
      default: break;
    }
  }

  private static string waveformLabel(int i) pure @nogc nothrow @safe {
    static immutable string[5] lbls = ["Sine", "Saw", "Pulse", "Triangle", "Noise"];
    return (i >= 0 && i < 5) ? lbls[i] : "Sine";
  }
  private static string waveformShortLabel(int i) pure @nogc nothrow @safe {
    static immutable string[5] lbls = ["SIN", "SAW", "PLS", "TRI", "NSE"];
    return (i >= 0 && i < 5) ? lbls[i] : "SIN";
  }
  private static string filterLabel(int i) pure @nogc nothrow @safe {
    static immutable string[8] lbls = ["OFF", "HP 6", "HP 12", "BP 12", "LP 6", "LP 12", "LP 24", "LP DL"];
    return (i >= 0 && i < 8) ? lbls[i] : "LP 12";
  }
  private static string menvDestLabel(int i) pure @nogc nothrow @safe {
    static immutable string[3] lbls = ["OSC 2", "FM", "PW"];
    return (i >= 0 && i < 3) ? lbls[i] : "OSC 2";
  }
  private static string lfoDestLabel(int i) pure @nogc nothrow @safe {
    static immutable string[7] lbls = ["OSC2", "O1+2", "FLT", "AMP", "PW", "FM", "PAN"];
    return (i >= 0 && i < 7) ? lbls[i] : "O1+2";
  }
  private static string mulLabel(int i) pure @nogc nothrow @safe {
    static immutable string[3] lbls = ["1x", "DOT", "TRIP"];
    return (i >= 0 && i < 3) ? lbls[i] : "1x";
  }
  private static string delayLabel(int i) pure @nogc nothrow @safe {
    static immutable string[4] lbls = ["Stereo", "Cross", "Ping-Pong", "Mono"];
    return (i >= 0 && i < 4) ? lbls[i] : "Stereo";
  }
  private static string effectLabel(int i) pure @nogc nothrow @safe {
    static immutable string[7] lbls = ["ad1", "ad2", "dd", "deci", "ring", "comp", "ph3"];
    return (i >= 0 && i < 7) ? lbls[i] : "ad1";
  }

  private static const(char)[] fmtPct(float v, ref char[24] b) {
    const int n = snprintf(b.ptr, b.length, "%.0f%%", cast(double) v);
    return (n > 0) ? b[0 .. n] : "0%";
  }
  private static const(char)[] fmtInt(int v, ref char[24] b) {
    const int n = snprintf(b.ptr, b.length, "%d", v);
    return (n > 0) ? b[0 .. n] : "0";
  }
  private static const(char)[] fmtFloat1(float v, ref char[24] b) {
    const int n = snprintf(b.ptr, b.length, "%.1f", cast(double) v);
    return (n > 0) ? b[0 .. n] : "0.0";
  }
  private static const(char)[] fmtSignedInt(int v, const(char)* suf, ref char[24] b) {
    const int n = snprintf(b.ptr, b.length, "%+d%s", v, suf);
    return (n > 0) ? b[0 .. n] : "0";
  }
  private static const(char)[] fmtSignedFloat(float v, const(char)* suf, ref char[24] b) {
    const int n = snprintf(b.ptr, b.length, "%+.0f%s", cast(double) v, suf);
    return (n > 0) ? b[0 .. n] : "0";
  }
  private static const(char)[] fmtDb1(float v, ref char[24] b) {
    const int n = snprintf(b.ptr, b.length, "%+.1fdB", cast(double) v);
    return (n > 0) ? b[0 .. n] : "0dB";
  }
  private static const(char)[] fmtDeg(float v, ref char[24] b) {
    const int n = snprintf(b.ptr, b.length, "%.0f deg", cast(double) v);
    return (n > 0) ? b[0 .. n] : "0";
  }
  private static const(char)[] fmtSec(float s, ref char[24] b) {
    int n;
    if (s < 0.002f) n = snprintf(b.ptr, b.length, "0ms");
    else if (s < 1.0f) n = snprintf(b.ptr, b.length, "%.0fms", cast(double)(s * 1000.0f));
    else n = snprintf(b.ptr, b.length, "%.2fs", cast(double) s);
    return (n > 0) ? b[0 .. n] : "0ms";
  }
  private static const(char)[] fmtHz1(float hz, ref char[24] b) {
    const int n = snprintf(b.ptr, b.length, "%.2fHz", cast(double) hz);
    return (n > 0) ? b[0 .. n] : "0Hz";
  }
  private static const(char)[] fmtFreq(float hz, ref char[24] b) {
    const int n = (hz >= 1000.0f)
      ? snprintf(b.ptr, b.length, "%.1fk", cast(double)(hz * 0.001f))
      : snprintf(b.ptr, b.length, "%.0fHz", cast(double) hz);
    return (n > 0) ? b[0 .. n] : "1k";
  }

private:
  enum Stage    { main, osc, filter, env, lfo, fx }
  enum OscSub   { osc1, osc2, sub }
  enum EnvSub   { amp, filter, mod }
  enum DragMode { none, param, filterXY, envNode, keyboard, pitchWheel, modWheel }

  Synth2Client _client;
  Parameter[] _params;
  bool _hasClient = false;
  Font _font;
  Font _logoFont;
  Synth2CanvasOverlay _overlay;
  UIWindowResizer _resizer;

  Stage _stage = Stage.main;
  OscSub _oscSub = OscSub.osc1;
  EnvSub _envSub = EnvSub.amp;
  int _lfoSub = 0;
  int _fxSub = 0;

  PopupMenu _openMenu = PopupMenu.none;
  float _menuAnchorX = 0.0f, _menuAnchorY = 0.0f, _menuAnchorW = 0.0f, _menuAnchorH = 0.0f;
  DragMode _dragMode = DragMode.none;
  int _dragParamIdx = -1;
  int _dragEnvNode = -1;
  double _dragStartNorm = 0.0;
  float _dragStartY = 0.0f;

  float _fltNodeX = 540.0f, _fltNodeY = 240.0f;
  float[4] _envNodeX = [200, 420, 580, 780];
  float[4] _envNodeY = [120, 260, 260, 460];

  float _hoverX = -100.0f, _hoverY = -100.0f;
  float _renderScale = 1.0f;
  double _animTime = 0.0;
  double _tempo = 120.0;

  int _kbOctave = 1;
  int _mouseHeldNote = -1;
  float _meterDispL = 0.0f, _meterDispR = 0.0f;
  float _meterHoldL = 0.0f, _meterHoldR = 0.0f;
  float[SPEC_BINS][SPEC_COLS] _specGrid = 0.0f;
  float[SPEC_BINS][SPEC_COLS] _phaseGrid = 0.0f;
  int _specHead = 0;
  bool _showPhasegram = false;
  double _savedDelayMix = 0.24, _savedFxMix = 0.35, _savedEqLevel = 0.72;
}

// =============================================================================
// Offscreen GUI Unit Test + Preview Capture (`KDR_SYNTH2_DUMP_PREVIEW`)
// =============================================================================

unittest {
  auto client = new Synth2Client();
  client.reset(48000.0, 32, 0, 2);
  auto gui = mallocNew!Synth2GUI(client.params(), client);
  scope(exit) destroyFree(gui);

  // Rich supersaw + resonant LP24 + lush ADSR patch
  gui.setIntParam(Params.presetIndex, 1);
  gui.setIntParam(Params.osc1Waveform, Waveform.saw);
  gui.setNormParam(Params.osc1Det, 0.45);
  gui.setIntParam(Params.osc1Unison, 7);
  gui.setNormParam(Params.osc1FM, 0.16);
  gui.setIntParam(Params.osc2Waveform, Waveform.pulse);
  gui.setNormParam(Params.oscMix, 0.36);
  gui.setBoolParam(Params.osc2Sync, true);
  gui.setIntParam(Params.filterKind, FilterKind.LP24);
  gui.setNormParam(Params.filterCutoff, 0.58);
  gui.setNormParam(Params.filterQ, 0.54);
  gui.setNormParam(Params.filterEnvAmount, 0.68);
  gui.setNormParam(Params.saturation, 0.28);
  gui.setNormParam(Params.ampAttack, 0.18);
  gui.setNormParam(Params.ampDecay, 0.44);
  gui.setNormParam(Params.ampSustain, 0.64);
  gui.setNormParam(Params.ampRelease, 0.38);
  gui.setNormParam(Params.filterAttack, 0.08);
  gui.setNormParam(Params.filterDecay, 0.58);
  gui.setNormParam(Params.filterSustain, 0.28);
  gui.setNormParam(Params.filterRelease, 0.24);
  gui.setNormParam(Params.ampGain, 0.78);
  gui.setNormParam(Params.lfo1Amount, 0.45);
  gui.setBoolParam(Params.chorusOn, true);
  gui.setNormParam(Params.delayMix, 0.24);

  // Trigger a Cmaj7 chord via interactive GUI keyboard & pump live audio + spectrogram frames!
  client.enqueueGuiNoteOn(48, 108); // C3
  client.enqueueGuiNoteOn(55, 102); // G3
  client.enqueueGuiNoteOn(59, 98);  // B3
  client.enqueueGuiNoteOn(64, 104); // E4

  import dplug.client : TimeInfo;
  float[32] outL, outR;
  float*[2] outPtrs = [outL.ptr, outR.ptr];
  const(float)*[] inPtrs;
  TimeInfo ti; ti.tempo = 128.0;

  gui.testResize(DEFAULT_WIDTH, DEFAULT_HEIGHT);
  // Process 54 frames with gentle resonant filter sweep so FL Harmor spectrogram blazes with real harmonics!
  foreach (frame; 0 .. 54) {
    const double sweep = 0.32 + 0.44 * (0.5 + 0.5 * sin(cast(double) frame * 0.11));
    gui.setNormParam(Params.filterCutoff, sweep);
    foreach (blk; 0 .. 4) client.processAudio(inPtrs, outPtrs[], 32, ti);
    gui.testAnimate(0.03, 0.5 + cast(double) frame * 0.03);
  }
  gui.setNormParam(Params.filterCutoff, 0.56);

  gui.testDraw();
  assert(gui.testFramebuffer().w == DEFAULT_WIDTH && gui.testFramebuffer().h == DEFAULT_HEIGHT);

  import core.stdc.stdlib : getenv;
  import core.stdc.stdio : fopen, fwrite, fclose, fprintf;
  void dump(const(char)* fname) {
    if (auto dumpDir = getenv("KDR_SYNTH2_DUMP_PREVIEW")) {
      char[256] path;
      snprintf(path.ptr, path.length, "%s/%s", dumpDir, fname);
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

  // 1. MAIN Serum-style Signal-Chain Overview + Preset Browser + PB/MOD Wheels + Live Voice Counter (at compact 720x440!)
  client.guiModWheel = 0.36f;
  gui.testDraw();
  dump("synth2_main.ppm");

  // 2. OSC Detail Tab (logical x=227 -> physical x=151 at 720x440)
  gui.testClick(151, 15);
  gui.testDraw();
  dump("synth2_osc.ppm");

  // 3. FILTER Detail Tab (logical x=287 -> physical x=191 at 720x440)
  gui.testClick(191, 15);
  gui.testDraw();
  dump("synth2_filter.ppm");

  // 4. ENV Detail Tab (logical x=347 -> physical x=231 at 720x440)
  gui.testClick(231, 15);
  gui.testDraw();
  dump("synth2_env.ppm");
}

/// Regression test: selecting a preset in Synth2, tweaking a parameter, closing and reopening
/// the GUI window OR saving/reloading DAW state chunk (REAPER close/reopen) must preserve
/// both the selected preset index and the tweaked parameter values.
unittest {
  import core.stdc.stdlib : free;
  import std.math : fabs;

  auto client1 = new Synth2Client();
  client1.reset(48000.0, 32, 0, 2);
  auto gui1 = mallocNew!Synth2GUI(client1.params(), client1);

  // 1. Select Factory Preset #2 ("Acid 303 Bass") and tweak filter cutoff
  gui1.applyPreset(2);
  gui1.setNormParam(Params.filterCutoff, 0.73);
  assert(gui1.currentPresetIdx() == 2);

  // 2. Close & reopen GUI window on the same client (REAPER FX window close/open)
  destroyFree(gui1);
  auto gui2 = mallocNew!Synth2GUI(client1.params(), client1);
  scope(exit) destroyFree(gui2);
  assert(gui2.currentPresetIdx() == 2,
    "Regression: Synth2 preset reset to default after closing and reopening GUI window");
  assert(fabs(gui2.getNormParam(Params.filterCutoff) - 0.73) < 0.01);

  // 3. Save DAW state chunk & restore into a brand-new Synth2Client + Synth2GUI (REAPER project close/reopen)
  ubyte[] chunk = client1.presetBank().getStateChunkFromCurrentState();
  scope(exit) free(chunk.ptr);

  auto client2 = new Synth2Client();
  client2.reset(48000.0, 32, 0, 2);
  client2.presetBank().loadStateChunk(chunk);

  auto gui3 = mallocNew!Synth2GUI(client2.params(), client2);
  scope(exit) destroyFree(gui3);
  assert(gui3.currentPresetIdx() == 2,
    "Regression: Synth2 preset reset to default after DAW state save/reload");
  assert(fabs(gui3.getNormParam(Params.filterCutoff) - 0.73) < 0.01,
    "Tweaked Synth2 filter cutoff must be preserved after DAW state save/reload");
}

/// Regression test: knob drags must return Click.startDrag (so Dplug dispatches onMouseDrag)
/// and dropdown menus on the MAIN overview must anchor directly below/above the clicked button.
unittest {
  import std.math : fabs;

  auto client = new Synth2Client();
  client.reset(48000.0, 32, 0, 2);
  auto gui = mallocNew!Synth2GUI(client.params(), client);
  scope(exit) destroyFree(gui);

  MouseState ms;
  // 1. Clicking a knob (FILTER cutoff dial on MAIN overview: xFlt=678, dialX=714, topDialY=272)
  //    must return Click.startDrag and dragging upward must increase the parameter.
  gui.setNormParam(Params.filterCutoff, 0.40);
  const double beforeCutoff = gui.getNormParam(Params.filterCutoff);
  const auto clickRes = gui.handleMouseClick(714.0f, 272.0f, 1, false, ms);
  assert(clickRes == Click.startDrag, "Knob click must return Click.startDrag");
  gui.handleMouseDrag(714.0f, 222.0f, 0.0f, -50.0f, ms);
  gui.handleStopDrag();
  assert(gui.getNormParam(Params.filterCutoff) > beforeCutoff + 0.05,
    "Dragging knob upward must increase filter cutoff");

  // 2. Clicking OSC1 waveform button on MAIN overview (xO1=178, btn=(332, 63, 82, 22))
  //    must open popup directly below that button (y = 63 + 22 + 6 = 91), not near HUD_Y.
  gui.handleMouseClick(360.0f, 74.0f, 1, false, ms);
  assert(gui._openMenu == Synth2GUI.PopupMenu.oscWave);
  const auto gOsc = gui.computePopupGeo(gui._openMenu);
  assert(gOsc.valid);
  assert(fabs(gOsc.y - 91.0f) < 1.0f, "MAIN OSC1 dropdown must open directly below clicked button");
  assert(gOsc.x < 360.0f && gOsc.x + gOsc.w > 360.0f, "MAIN OSC1 dropdown must align horizontally with button");

  // Dismiss menu
  gui.handleMouseClick(10.0f, 10.0f, 1, false, ms);
  assert(gui._openMenu == Synth2GUI.PopupMenu.none);

  // 3. Clicking LFO MUL button near the bottom of MAIN overview (xLfo2=324, btn=(516, 551, 96, 24))
  //    must drop UP directly above the clicked button (g.y + g.h == 551 - 6 = 545).
  gui.handleMouseClick(560.0f, 560.0f, 1, false, ms);
  assert(gui._openMenu == Synth2GUI.PopupMenu.lfoMul);
  const auto gMul = gui.computePopupGeo(gui._openMenu);
  assert(gMul.valid);
  assert(fabs((gMul.y + gMul.h) - 545.0f) < 1.0f, "Bottom-row dropdown must drop up directly above clicked button");
}
