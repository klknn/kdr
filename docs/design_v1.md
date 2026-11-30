# kdr Audio Plugin UI Design Skill (`v1`)

Practical design principles, visual rules, and implementation tips for building modern, high-craft audio plugin UIs in Dplug (`13.x` / `Canvas` + `stb_truetype`). Distilled from the iterative design of `kdr-eq`.

---

## 1. Core Philosophy: Full-Bleed Automotive Cockpit Glass

- **100% Full-Bleed Canvas**: Extend the primary analyzer, waveform, or EQ graph edge-to-edge across the entire window (`0..W × 0..H`). Avoid boxing top bars, bottom bars, or right-edge level meters into separate opaque frames.
- **Eliminate Visual Clutter**: Never add unnecessary dividing lines, hard button borders, or segmented LED ticks. Every line on screen must carry musical or functional meaning.
- **Keep Audio Data as the Visual Hero**: Reserve vivid color for signal data (EQ curves, FFT spectrum, dynamic delta ribbons, phase aurora, continuous gradient meters). Keep UI chrome in calm, neutral monochrome frosted glass.

---

## 2. Frosted Glass Materiality & Layering

### Unified Cockpit Frosted Glass (`drawCockpitGlassSurface`)
All floating containers (top dock, band HUD, inspector drawers) must share the **exact same glass material**:

1. **Real-Time 2-Pass Frosted Backdrop Blur (`@nogc`)**: Apply a separable horizontal + vertical box blur (`radius = 4px`, or `6px` at HiDPI `>= 1.5x`) directly to the framebuffer behind the floating panel.
2. **Smoked Glass Surface & Delicate Rim**: `fill = RGBA(20, 26, 42, 92)`, `rim = RGBA(210, 228, 255, 68)`, `radius = 16px`.
3. **Curved-Glass Specular Sheen**: Overlay an inset top-half sheen (`h * 0.44`, `RGBA(220, 236, 255, 13)`) plus a crisp `1px` top specular edge (`RGBA(255, 255, 255, 92)`).

### Borderless Hover-Lift Controls (`drawHoverBtn` / `drawSoftWell`)
- **At Rest**: Render buttons completely borderless (no fill, no outline)—let typography, vector icons, and tiny LED dots float directly on the frosted glass. Use subtle `14px`-tall vertical hairlines (`RGBA(200, 220, 255, 22)`) only between logical groups.
- **On Hover**: Lift only the hovered control with a soft glass highlight (`RGBA(255, 255, 255, 26)`), fine rim (`RGBA(220, 236, 255, 64)`), and top specular glint.
- **Value Readout Wells**: Reserve subtle recessed borderless wells (`RGBA(8, 12, 22, 54)`) strictly for value displays and selectors (preset title, `100%`, `0.0 dB`, band ID, filter shape).

### State Indication: Tiny `◯` LED Dots Over Glowing Buttons
- Avoid filling or outlining entire buttons in bright colors when active—it breaks cohesion and looks dated.
- Communicate active states using a **tiny `2.5–2.6px` radius `◯` LED indicator dot** (`RGBA(130, 145, 175, 78)` when off, accent color when on) paired with subtle text/icon brightness (`colTextMuted` → `colTextBright`).
- **No Decorative-Only Dots**: Reserve indicator dots strictly for functional state (on/off, mode, placement). Never place meaningless decorative dots beside logos or static titles.

### Frosted-Glass Auto Dropdown / Drop-Up Menus (`computePopupGeometry` / `drawPopupMenu`)
- For multi-option selectors (Presets, Filter Shapes, Slopes, Stereo Placement), render a floating frosted-glass popup menu at the top Z-layer using the exact same `drawCockpitGlassSurface` materiality plus a slightly deeper smoked backing (`RGBA(10, 14, 24, 96)`) for crisp legibility over busy waveforms.
- **Automatic Direction Flip**: Prefer dropping **down** below the anchor; when insufficient vertical space remains near the bottom edge (e.g., controls inside a bottom-floating HUD), automatically flip to a **drop-up** menu above the anchor and clamp cleanly within window bounds.
- Pair filter shape rows with live vector curve icons (`drawFilterShapeIcon`), highlight the hovered row via `drawHoverBtn`, mark the active selection with a tiny `◯` LED dot, and close immediately on selection or any outside click.

---

## 3. Typography & Alignment Rules

### Font Pairing & Concise Naming
- **UI Labels & Numeric Readouts**: Use a clean, modern sans-serif engineered for small-size legibility such as **`Inter Medium`** (SIL OFL, `resource/Inter-Medium.ttf`) with `letterSpacing = 0.25f * scale`.
- **Brand Wordmark Only**: Pair the neutral UI font with a distinctive geometric display font exclusively for the top-left wordmark (e.g., `FORCED SQUARE.ttf` rendering **`KDR/EQ`**).
- **Concise Original Terminology**: Prefer crisp, original single-word labels (e.g., `FAST` / `ANALOG` / `LINEAR`) over verbose or derivative phase-mode names.

### Strict Horizontal Alignment
- **Uniform Dial Radii**: Never give one dial in a horizontal row (e.g., `FREQ`, `GAIN`, `Q`, `DEPTH`) a different radius—offset radii immediately misalign labels and values above/below.
- **Always Use `VerticalAlignment.baseline` for Horizontal Rows**: Dplug's `VerticalAlignment.center` centers each string's individual glyph bounding box, causing visible vertical jitter between strings with descenders/tall glyphs (`Q` vs `GAIN`, `85.00 Hz` vs `0.71`, `C1..C10`). Anchor all horizontally aligned labels and readouts to `VerticalAlignment.baseline`.
- **Generous Padding & Vector Icons**: Protect all labels with `measureText`-based auto-fitting (`drawTxtFit`), and replace verbose text buttons (Undo/Redo, Copy, Freeze, Piano, Phase Invert, Gain Scale, Output, Solo, Power, Close) with crisp vector icons.

---

## 4. Data Visualization Patterns

### Multi-Color EQ Curves & Layered Gradients
- Assign each band a distinct jewel-tone accent from a curated 12-color palette. Render individual bands with 3-layer vertical soft gradient fills and blend band colors along the combined EQ curve.
- Visualize Dynamic EQ with a translucent delta ribbon between static and live curves plus a live bouncing node indicator.

### Seamless Full-Bleed Level Meter
- Avoid segmented LED gaps/lines; draw a **continuous 64-band slightly overlapping gradient ribbon** (Blue → Cyan → Green → Yellow → Orange → Red).
- Integrate the meter directly over the right edge of the full-bleed analyzer with a live numeric peak dB readout anchored cleanly above the bars.

### Bottom Fade-In Gradient Piano Roll
- Consolidate utility controls into a unified 2-row top dock so the logarithmic Piano Roll (`20 Hz–20 kHz`, MIDI `15..135`) sits cleanly along the bottom edge of the window.
- Render white and black keys with a **vertical alpha gradient** (nearly transparent at the top so the analyzer melts into the keys, opaque and crisp toward the bottom).
- Place `C1..C10` octave labels in the lower half (clear of upper black keys) on tiny high-contrast backing pills aligned with `VerticalAlignment.baseline`.

### Atmospheric Phase Backdrop (FL Studio EQ2 Style)
- Instead of drawing dense, distracting phase wrap lines on top of EQ curves, render phase response **behind the FFT spectrum and EQ curves** as an 18-slice vertically vignetted color gradient backdrop driven by phase angle $\phi(f) \in [-180^\circ, +180^\circ]$ and group-delay density.
- Zero phase distortion (`0°`, or `LINEAR` mode) remains calm and transparent, while phase-rotated regions (such as cascaded All-Pass Dispersers) glow softly in color.

---

## 5. Practical Dplug Implementation Tips

1. **Fill-Only `Canvas` API**: Dplug 13's `Canvas` provides `fill()`, `fillRect()`, and `fillCircle()` without `stroke()`. Render curves, arcs, and rounded borders as closed filled ribbon paths.
2. **Avoid Double-Painting Translucent Rounded Panels**: Draw rounded borders as an explicit outer-minus-inner ring path rather than overpainting a filled rounded rect, preserving true translucency and clean anti-aliased corners.
3. **Guard Analyzer Tilt on Silence**: Only apply positive spectral tilt (e.g., `+4.5 dB/oct`) when bin magnitude exceeds the silence floor (`normMag > 1e-6f`), preventing silent noise floors from ramping upward toward 20 kHz.
4. **Automated Offscreen Visual Regression Testing**: Hook an optional environment variable (e.g., `KDR_EQ_DUMP_PREVIEW`) in GUI `unittest` blocks to dump PPM → PNG captures directly from the Dplug framebuffer for rapid visual verification.
5. **macOS Build Environment**: Set `MACOSX_DEPLOYMENT_TARGET=15.0` when invoking `dub test` or `dplug-build` with `ldc2`, and snap coordinates with `snapToScale` / `physBorder` for crisp HiDPI scaling (`0.75x–2.0x`).
