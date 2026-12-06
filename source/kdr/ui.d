/**
 * Shared KDR Obsidian + Satin-Matte UI Primitives & Components.
 *
 * Single source of truth reused across kdr-eq, kdr-bassin, and kdr-stereo:
 * - Seamless multi-color gradient Stereo Peak Level Meter (`drawStereoPeakMeter`)
 * - Pixel-snapped vector & glass primitives (`drawGlassPanel`, `drawDial`, `drawArc`, ...)
 * - Crisp iconography (`drawPowerIcon`, `drawSpeakerIcon`, `drawLedToggle`)
 * - Typography (`drawTxt`, `drawTxtFit`) & value formatters (`fmtDb1`, `fmtHz`, `fmtPct`, ...)
 * - Real-time safe Dplug parameter helpers
 *
 * 100% @nogc nothrow.
 *
 * Copyright: kdr 2026.
 * License: Boost License 1.0.
 */
module kdr.ui;

import core.stdc.stdio : snprintf;
import std.math : cos, sin, log10, sqrt, fabs, PI;

import dplug.client.params : Parameter, BoolParameter, FloatParameter, IntegerParameter;
import dplug.math.box : box2i;
import dplug.graphics : ImageRef, RGBA, Font, HorizontalAlignment, VerticalAlignment, fillText;
import dplug.canvas : Canvas;
import dplug.gui : Click, MouseState;

private enum float PI_F = cast(float) PI;

// =============================================================================
// 1. Shared KDR Obsidian Palette
// =============================================================================

enum RGBA colBgRoot     = RGBA(10, 11, 18, 255);
enum RGBA colTextBright = RGBA(242, 240, 255, 255);
enum RGBA colTextMuted  = RGBA(154, 152, 184, 255);
enum RGBA colTextDim    = RGBA(98, 98, 128, 255);
enum RGBA colLedOff     = RGBA(108, 108, 138, 145);

enum RGBA colCyan       = RGBA( 86, 214, 255, 255);
enum RGBA colPurple     = RGBA(182, 136, 255, 255);
enum RGBA colRose       = RGBA(255,  88, 126, 255);
enum RGBA colGold       = RGBA(255, 184,  92, 255);
enum RGBA colMint       = RGBA( 92, 232, 178, 255);
enum RGBA colRedAlert   = RGBA(255,  72, 102, 255);

// =============================================================================
// 2. Math, Pixel-Snapping & Hit-Testing
// =============================================================================

@nogc nothrow pure @safe {
  float clampF(float v, float lo, float hi) { return (v < lo) ? lo : ((v > hi) ? hi : v); }
  int clampI(int v, int lo, int hi) { return (v < lo) ? lo : ((v > hi) ? hi : v); }
  float snapF(float v) { return (v >= 0.0f) ? cast(float) cast(int)(v + 0.5f) : -cast(float) cast(int)(-v + 0.5f); }
  float snapToScale(float v, float sc) { return (sc > 0.0f) ? (snapF(v * sc) / sc) : snapF(v); }
  float physBorder(float sc) { return (sc > 0.0f) ? (((sc >= 1.8f) ? 2.0f : 1.0f) / sc) : 1.0f; }
  bool inRect(float px, float py, float x, float y, float w, float h) {
    return px >= x && px <= x + w && py >= y && py <= y + h;
  }
  bool hitDial(float px, float py, float cx, float cy, float radius = 30.0f) {
    return (px - cx) * (px - cx) + (py - cy) * (py - cy) <= radius * radius;
  }
}

// =============================================================================
// 3. Vector & Glass Primitives
// =============================================================================

@nogc nothrow:

void fillBox(ref Canvas c, float x, float y, float w, float h, RGBA col, float sc = 1.0f) {
  const float s = (sc > 0.0f) ? sc : 1.0f;
  const float x0 = snapToScale(x, s), y0 = snapToScale(y, s);
  const float x1 = snapToScale(x + w, s), y1 = snapToScale(y + h, s);
  if (x1 <= x0 || y1 <= y0) return;
  c.fillStyle = col;
  c.fillRect(x0, y0, x1 - x0, y1 - y0);
}

void drawHLine(ref Canvas c, float x0, float x1, float y, RGBA col, float sc = 1.0f) {
  const float s = (sc > 0.0f) ? sc : 1.0f;
  const float sx0 = snapToScale(x0, s), sx1 = snapToScale(x1, s), sy = snapToScale(y, s);
  if (sx1 <= sx0) return;
  c.fillStyle = col;
  c.fillRect(sx0, sy, sx1 - sx0, physBorder(s));
}

void drawVLine(ref Canvas c, float x, float y0, float y1, RGBA col, float sc = 1.0f) {
  const float s = (sc > 0.0f) ? sc : 1.0f;
  const float sx = snapToScale(x, s), sy0 = snapToScale(y0, s), sy1 = snapToScale(y1, s);
  if (sy1 <= sy0) return;
  c.fillStyle = col;
  c.fillRect(sx, sy0, physBorder(s), sy1 - sy0);
}

void fillCircle(ref Canvas c, float cx, float cy, float r, RGBA col, float sc = 1.0f) {
  const float s = (sc > 0.0f) ? sc : 1.0f;
  c.fillStyle = col;
  c.fillCircle(snapToScale(cx, s), snapToScale(cy, s), r);
}

void strokeCircle(ref Canvas c, float cx, float cy, float r, RGBA col, float w, float sc = 1.0f) {
  const float s = (sc > 0.0f) ? sc : 1.0f;
  drawArc(c, snapToScale(cx, s), snapToScale(cy, s), r, 0.0f, 2.0f * PI_F, col, w);
}

void drawThickLine(ref Canvas c, float x0, float y0, float x1, float y1, float w, RGBA col) {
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

void drawArc(ref Canvas c, float cx, float cy, float r, float a0, float a1, RGBA col, float w) {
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

void pathRoundedRect(ref Canvas c, float x, float y, float w, float h, float rad) {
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

void drawGlassPanel(ref Canvas c, float x, float y, float w, float h,
                    RGBA fill, RGBA border, float rad = 12.0f, float sc = 1.0f) {
  const float s = (sc > 0.0f) ? sc : 1.0f;
  const float sx = snapToScale(x, s), sy = snapToScale(y, s);
  const float sw = snapToScale(x + w, s) - sx, sh = snapToScale(y + h, s) - sy;
  if (sw <= 2.0f || sh <= 2.0f) return;
  const float bw = physBorder(s);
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

void drawHoverBtn(ref Canvas c, float x, float y, float w, float h,
                  float hoverX, float hoverY, float rad = 8.0f, float sc = 1.0f) {
  if (inRect(hoverX, hoverY, x, y, w, h)) {
    drawGlassPanel(c, x, y, w, h, RGBA(255, 255, 255, 22), RGBA(255, 255, 255, 52), rad, sc);
  }
}

void drawSoftWell(ref Canvas c, float x, float y, float w, float h,
                  float hoverX, float hoverY, float rad = 8.0f, float sc = 1.0f) {
  const bool hov = inRect(hoverX, hoverY, x, y, w, h);
  drawGlassPanel(c, x, y, w, h,
                 hov ? RGBA(255, 255, 255, 24) : RGBA(255, 255, 255, 10),
                 hov ? RGBA(255, 255, 255, 54) : RGBA(0, 0, 0, 0), rad, sc);
}

void drawPowerIcon(ref Canvas c, float cx, float cy, float r, RGBA col) {
  drawArc(c, cx, cy, r, -0.25f * PI_F, 1.25f * PI_F, col, 1.5f);
  drawThickLine(c, cx, cy - r - 1.2f, cx, cy - 0.5f, 1.5f, col);
}

void drawSpeakerIcon(ref Canvas c, float cx, float cy, RGBA col) {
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

// =============================================================================
// 4. Typography Helpers
// =============================================================================

void drawTxt(Font font, ImageRef!RGBA cropped, box2i dirty, float scale,
             const(char)[] text, float lx, float ly, float sizePx, RGBA col,
             HorizontalAlignment hAlign, VerticalAlignment vAlign = VerticalAlignment.center) {
  if (font is null || text.length == 0) return;
  float scaledPx = snapF(((sizePx < 10.0f) ? 10.0f : sizePx) * scale);
  if (scaledPx < 8.5f) scaledPx = 8.5f;
  cropped.fillText(font, text, scaledPx, 0.25f * scale, col,
                   snapF(lx * scale - cast(float) dirty.min.x),
                   snapF(ly * scale - cast(float) dirty.min.y), hAlign, vAlign);
}

void drawTxtFit(Font font, ImageRef!RGBA cropped, box2i dirty, float scale,
                const(char)[] text, float lx, float ly, float maxW, float sizePx,
                RGBA col, HorizontalAlignment hAlign) {
  if (font is null || text.length == 0) return;
  float scaledPx = snapF(((sizePx < 10.0f) ? 10.0f : sizePx) * scale);
  if (scaledPx < 8.5f) scaledPx = 8.5f;
  const float lsp = 0.25f * scale, maxPhys = maxW * scale;
  if (maxPhys > 4.0f) {
    const box2i b = font.measureText(text, scaledPx, lsp);
    if (b.width > maxPhys && b.width > 0) {
      scaledPx = snapF(scaledPx * (maxPhys / cast(float) b.width));
      if (scaledPx < 8.0f) scaledPx = 8.0f;
    }
  }
  cropped.fillText(font, text, scaledPx, lsp, col,
                   snapF(lx * scale - cast(float) dirty.min.x),
                   snapF(ly * scale - cast(float) dirty.min.y), hAlign, VerticalAlignment.center);
}

void drawLedToggle(ref Canvas c, Font font, ImageRef!RGBA cropped, box2i dirty, float scale,
                   float x, float y, float w, float h, string label, bool on, RGBA accent,
                   float hoverX, float hoverY) {
  drawSoftWell(c, x, y, w, h, hoverX, hoverY, 8.0f, scale);
  fillCircle(c, x + 11.0f, y + h * 0.5f, 2.3f, on ? accent : colLedOff, scale);
  drawTxtFit(font, cropped, dirty, scale, label, x + (w + 14.0f) * 0.5f, y + h * 0.5f,
             w - 20.0f, 9.5f, on ? colTextBright : colTextMuted, HorizontalAlignment.center);
}

// =============================================================================
// 5. Shared Seamless Multi-Color Gradient Stereo Peak Meter (kdr/eq signature)
// =============================================================================

/// Smooth Blue (-60 dB) -> Cyan -> Green -> Yellow -> Orange -> Red (0 dB) meter gradient.
RGBA meterGradientColor(float norm01) pure @nogc nothrow @safe {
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

/// Draws a single seamless continuous-gradient level meter bar with glass trough & peak-hold cap.
void drawMeterBar(ref Canvas c, float x, float y, float w, float h, float peakLin, float holdLin, bool lightBg = false) {
  pathRoundedRect(c, x, y, w, h, 3.0f);
  c.fillStyle = lightBg ? RGBA(20, 26, 40, 32) : RGBA(255, 255, 255, 14);
  c.fill();

  const float db = (peakLin > 1e-5f) ? (20.0f * log10(peakLin)) : -60.0f;
  const float norm = clampF((db + 60.0f) / 60.0f, 0.0f, 1.0f);

  const float activeH = norm * h;
  if (activeH > 0.5f) {
    enum int BANDS = 64;
    foreach (s; 0 .. BANDS) {
      const float n0 = cast(float) s / cast(float) BANDS;
      if (n0 >= norm) break;
      const float n1 = (cast(float)(s + 1) / cast(float) BANDS > norm)
        ? norm : (cast(float)(s + 1) / cast(float) BANDS);
      const float yBot = y + h - n0 * h;
      const float yTop = y + h - n1 * h;
      c.fillStyle = meterGradientColor(0.5f * (n0 + n1));
      c.fillRect(x, yTop, w, (yBot - yTop) + 0.6f);
    }
  }

  const float holdDb = (holdLin > 1e-5f) ? (20.0f * log10(holdLin)) : -60.0f;
  const float hNorm = clampF((holdDb + 60.0f) / 60.0f, 0.0f, 1.0f);
  if (hNorm > 0.01f) {
    const float hy = y + h - hNorm * h;
    c.fillStyle = (holdDb > -0.5f) ? colRedAlert : (lightBg ? RGBA(24, 28, 40, 240) : colTextBright);
    c.fillRect(x, hy, w, 2.0f);
  }
}

/// Complete right-edge Stereo Peak Meter (exact same component shared by kdr-eq, kdr-bassin, kdr-stereo, kdr-fet1176).
void drawStereoPeakMeter(ref Canvas c, Font font, ImageRef!RGBA cropped, box2i dirty, float scale,
                         float x, float y, float w, float h,
                         float dispL, float dispR, float holdL, float holdR, bool lightBg = false) {
  const float peakHold = (holdL > holdR) ? holdL : holdR;
  const float peakDb = (peakHold > 1e-5f) ? (20.0f * log10(peakHold)) : -99.0f;
  char[16] dbBuf;
  const(char)[] dbTxt;
  if (peakDb <= -60.0f) {
    dbTxt = "-inf";
  } else {
    const int n = snprintf(dbBuf.ptr, dbBuf.length, "%+.1f", cast(double) peakDb);
    dbTxt = (n > 0) ? dbBuf[0 .. n] : "-inf";
  }
  const RGBA normCol = lightBg ? RGBA(24, 28, 40, 255) : colTextBright;
  const RGBA dimCol  = lightBg ? RGBA(116, 124, 142, 255) : colTextDim;
  const RGBA dbCol = (peakDb > -0.3f) ? colRedAlert : ((peakDb > -60.0f) ? normCol : dimCol);
  drawTxtFit(font, cropped, dirty, scale, dbTxt, x + w * 0.5f, y + 8.0f, w + 8.0f, 10.0f,
             dbCol, HorizontalAlignment.center);

  const float barTop = y + 20.0f;
  const float barH = h - 22.0f;
  const float barW = (w >= 22.0f) ? 6.0f : 5.0f;
  const float gap = 3.0f;
  const float xL = x + (w - (2.0f * barW + gap)) * 0.5f;
  const float xR = xL + barW + gap;
  drawMeterBar(c, xL, barTop, barW, barH, dispL, holdL, lightBg);
  drawMeterBar(c, xR, barTop, barW, barH, dispR, holdR, lightBg);
}

// =============================================================================
// 6. Shared KDR Rotary Dial (Unified from kdr-eq)
// =============================================================================

void drawDial(ref Canvas c, Font font, ImageRef!RGBA cropped, box2i dirty, float scale,
              float cx, float cy, float r, double normValD, bool bipolar, RGBA accent,
              string label, const(char)[] valueText,
              bool lightBg = false, float outerDynArc = 0.0f, float liveDynArc = 0.0f) {
  const float nv = clampF(cast(float) normValD, 0.0f, 1.0f);
  const float startAng = 0.75f * PI_F, sweepAng = 1.50f * PI_F, valAng = startAng + nv * sweepAng;
  const float sc = (scale > 0.0f) ? scale : 1.0f;
  cx = snapToScale(cx, sc);
  cy = snapToScale(cy, sc);

  // Smoked translucent interior disc (or dark studio cap on Whiteface)
  const RGBA discFill   = lightBg ? RGBA(40, 44, 56, 235) : RGBA(12, 16, 26, 125);
  const RGBA discStroke = lightBg ? RGBA(18, 22, 32, 160) : RGBA(210, 228, 255, 85);
  const RGBA trackCol   = lightBg ? RGBA(110, 120, 144, 85) : RGBA(110, 128, 168, 52);
  fillCircle(c, cx, cy, r - 4.0f, discFill, sc);
  strokeCircle(c, cx, cy, r - 4.0f, discStroke, physBorder(sc), sc);

  // Background arc track
  drawArc(c, cx, cy, r, startAng, startAng + sweepAng, trackCol, 3.0f);

  // Active value arc
  if (bipolar) {
    const float midAng = startAng + 0.5f * sweepAng;
    if (valAng >= midAng) drawArc(c, cx, cy, r, midAng, valAng, accent, 3.2f);
    else drawArc(c, cx, cy, r, valAng, midAng, accent, 3.2f);
  } else if (nv > 0.005f) {
    drawArc(c, cx, cy, r, startAng, valAng, accent, 3.2f);
  }

  // Optional outer dynamic range ring (guide rail + live bouncing arc, used by kdr-eq)
  if (fabs(outerDynArc) > 0.005f) {
    const float endDyn = clampF(valAng + outerDynArc * sweepAng, startAng, startAng + sweepAng);
    if (endDyn >= valAng) drawArc(c, cx, cy, r + 4.5f, valAng, endDyn, RGBA(56, 216, 255, 95), 2.2f);
    else drawArc(c, cx, cy, r + 4.5f, endDyn, valAng, RGBA(255, 148, 56, 95), 2.2f);
  }
  if (fabs(liveDynArc) > 0.002f) {
    const float endLive = clampF(valAng + liveDynArc * sweepAng, startAng, startAng + sweepAng);
    const RGBA liveCol = (liveDynArc < 0.0f) ? RGBA(255, 148, 56, 255) : colCyan;
    if (endLive >= valAng) drawArc(c, cx, cy, r + 4.5f, valAng, endLive, liveCol, 3.2f);
    else drawArc(c, cx, cy, r + 4.5f, endLive, valAng, liveCol, 3.2f);
  }

  // Pointer tick
  drawThickLine(c, cx + cos(valAng) * (r * 0.35f), cy + sin(valAng) * (r * 0.35f),
                cx + cos(valAng) * (r - 5.0f), cy + sin(valAng) * (r - 5.0f), 2.0f, colTextBright);

  // Baseline-aligned label above & value readout below
  const RGBA lblCol = lightBg ? RGBA(74, 80, 96, 255) : colTextMuted;
  const RGBA valCol = lightBg ? RGBA(24, 26, 34, 255) : colTextBright;
  drawTxt(font, cropped, dirty, scale, label, cx, cy - r - 7.5f, 11.0f, lblCol,
          HorizontalAlignment.center, VerticalAlignment.baseline);
  drawTxt(font, cropped, dirty, scale, valueText, cx, cy + r + 15.0f, 11.5f, valCol,
          HorizontalAlignment.center, VerticalAlignment.baseline);
}

// =============================================================================
// 7. Shared Value Formatters
// =============================================================================

const(char)[] fmtPct(float v, ref char[24] b) {
  const int n = snprintf(b.ptr, b.length, "%.0f%%", cast(double) v);
  return (n > 0) ? b[0 .. n] : "0%";
}
const(char)[] fmtSignedPct(float v, ref char[24] b) {
  const int n = snprintf(b.ptr, b.length, "%+.0f%%", cast(double) v);
  return (n > 0) ? b[0 .. n] : "0%";
}
const(char)[] fmtSignedDeg(float v, ref char[24] b) {
  const int n = snprintf(b.ptr, b.length, "%+.0f°", cast(double) v);
  return (n > 0) ? b[0 .. n] : "0°";
}
const(char)[] fmtSignedMs(float v, ref char[24] b) {
  const int n = snprintf(b.ptr, b.length, "%+.1f ms", cast(double) v);
  return (n > 0) ? b[0 .. n] : "0.0 ms";
}
const(char)[] fmtMs0(float v, ref char[24] b) {
  const int n = snprintf(b.ptr, b.length, "%.0f ms", cast(double) v);
  return (n > 0) ? b[0 .. n] : "0 ms";
}
const(char)[] fmtDb1(float v, ref char[24] b) {
  const int n = snprintf(b.ptr, b.length, "%+.1f dB", cast(double) v);
  return (n > 0) ? b[0 .. n] : "0.0 dB";
}
const(char)[] fmtBands(int v, ref char[24] b) {
  const int n = snprintf(b.ptr, b.length, "%dx", v);
  return (n > 0) ? b[0 .. n] : "10x";
}
const(char)[] fmtHz(float v, ref char[24] b) {
  const int n = (v >= 1000.0f) ? snprintf(b.ptr, b.length, "%.1fk", cast(double)(v * 0.001f))
                               : snprintf(b.ptr, b.length, "%.0f Hz", cast(double) v);
  return (n > 0) ? b[0 .. n] : "1k";
}
const(char)[] fmtBal(float v, ref char[24] b) {
  const int n = (fabs(v) < 1.0f) ? snprintf(b.ptr, b.length, "C")
    : ((v < 0.0f) ? snprintf(b.ptr, b.length, "%.0fL", cast(double)(-v))
                  : snprintf(b.ptr, b.length, "%.0fR", cast(double) v));
  return (n > 0) ? b[0 .. n] : "C";
}

// =============================================================================
// 8. Shared Real-Time Parameter Accessor Helpers
// =============================================================================

bool readBoolParam(const(Parameter)[] params, int idx, bool fb) {
  if (idx < 0 || idx >= cast(int) params.length) return fb;
  if (auto p = cast(const(BoolParameter)) params[idx]) return (cast(BoolParameter) p).valueAtomic();
  return fb;
}

int readIntParam(const(Parameter)[] params, int idx, int fb) {
  if (idx < 0 || idx >= cast(int) params.length) return fb;
  if (auto p = cast(const(IntegerParameter)) params[idx]) return (cast(IntegerParameter) p).valueAtomic();
  return fb;
}

float readFloatParam(const(Parameter)[] params, int idx, float fb) {
  if (idx < 0 || idx >= cast(int) params.length) return fb;
  if (auto p = cast(const(FloatParameter)) params[idx]) return (cast(FloatParameter) p).valueAtomic();
  return fb;
}

double readNormParam(Parameter[] params, int idx) {
  if (idx < 0 || idx >= cast(int) params.length) return 0.0;
  return params[idx].getNormalized();
}

void writeBoolParam(Parameter[] params, bool hasClient, int idx, bool v) {
  if (idx < 0 || idx >= cast(int) params.length) return;
  if (auto p = cast(BoolParameter) params[idx]) {
    if (hasClient) { p.beginParamEdit(); p.setFromGUI(v); p.endParamEdit(); }
    else p.setFromHost(v ? 1.0 : 0.0);
  }
}

void writeIntParam(Parameter[] params, bool hasClient, int idx, int v) {
  if (idx < 0 || idx >= cast(int) params.length) return;
  if (auto p = cast(IntegerParameter) params[idx]) {
    if (v < p.minValue()) v = p.minValue();
    if (v > p.maxValue()) v = p.maxValue();
    if (hasClient) { p.beginParamEdit(); p.setFromGUI(v); p.endParamEdit(); }
    else {
      const int span = p.maxValue() - p.minValue();
      p.setFromHost((span > 0) ? (cast(double)(v - p.minValue()) / cast(double) span) : 0.0);
    }
  }
}

void writeNormParam(Parameter[] params, bool hasClient, int idx, double norm) {
  if (idx < 0 || idx >= cast(int) params.length) return;
  if (norm < 0.0) norm = 0.0;
  if (norm > 1.0) norm = 1.0;
  auto p = params[idx];
  if (hasClient) {
    if (auto fp = cast(FloatParameter) p) { fp.beginParamEdit(); fp.setFromGUINormalized(norm); fp.endParamEdit(); return; }
    if (auto ip = cast(IntegerParameter) p) { ip.beginParamEdit(); ip.setFromGUINormalized(norm); ip.endParamEdit(); return; }
    if (auto bp = cast(BoolParameter) p) { bp.beginParamEdit(); bp.setFromGUI(norm >= 0.5); bp.endParamEdit(); return; }
  }
  p.setFromHost(norm);
}

// =============================================================================
// 9. Shared Rotary Knob Drag & Wheel State (`Click.startDrag` Guaranteed)
// =============================================================================

struct ParamDragState {
@nogc nothrow:
  int paramIdx = -1;
  double startNorm = 0.0;
  float startY = 0.0f;

  bool active() const pure @safe { return paramIdx >= 0; }

  /// Starts a vertical knob drag (always returns Click.startDrag) or resets on double-click.
  Click begin(Parameter[] params, bool hasClient, int idx, float y, bool isDoubleClick) {
    if (idx < 0 || idx >= cast(int) params.length) return Click.handled;
    if (isDoubleClick) {
      writeNormParam(params, hasClient, idx, params[idx].getNormalizedDefault());
      paramIdx = -1;
      return Click.handled;
    }
    paramIdx = idx;
    startNorm = readNormParam(params, idx);
    startY = y;
    return Click.startDrag;
  }

  /// Updates the active parameter from vertical drag delta (Shift = fine precision).
  bool drag(Parameter[] params, bool hasClient, float y, MouseState mstate) {
    if (paramIdx < 0) return false;
    const double sens = mstate.shiftPressed ? 0.0018 : 0.0055;
    writeNormParam(params, hasClient, paramIdx, startNorm + cast(double)(startY - y) * sens);
    return true;
  }

  /// Adjusts a hovered parameter via mouse wheel (Shift = fine precision).
  static bool wheel(Parameter[] params, bool hasClient, int idx, int wheelDeltaY, MouseState mstate) {
    if (idx < 0 || idx >= cast(int) params.length || wheelDeltaY == 0) return false;
    const double step = mstate.shiftPressed ? 0.008 : 0.03;
    const double cur = readNormParam(params, idx);
    writeNormParam(params, hasClient, idx, cur + cast(double) wheelDeltaY * step);
    return true;
  }

  void stop() pure @safe { paramIdx = -1; }
}
