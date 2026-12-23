---
name: dplug-screenshot
description: >-
  Capture headless, DAW-less PNG screenshots of Dplug plugin GUIs in `kdr` via
  `dub test -c screenshot` (`version (KdrDumpPreview)`), convert offscreen PPM
  framebuffers in `screenshots/` to lossless PNGs, and visually verify UI changes.
  Use whenever the user asks for plugin screenshots, UI previews, or visual
  verification after editing a plugin GUI.
---

# Dplug Headless Screenshot Capture (`dplug-screenshot`)

Dplug `GUIGraphics` renders 100% on the CPU into an internal `OwnedImage!RGBA` (`_renderedBuffer`).
This skill captures pixel-exact plugin screenshots without launching a DAW or OS window, using the `screenshot` DUB configuration (`version (KdrDumpPreview)`) and the gitignored `screenshots/` directory.

## Quick Usage

Run the bundled zero-dependency Python tool from the repository root:

```bash
# Capture one or more specific plugins into ./screenshots/
python3 .agents/skills/dplug-screenshot/scripts/capture_screenshots.py \
  --plugins maximizer scope

# Capture every supported plugin into ./screenshots/ (or a custom --out directory)
python3 .agents/skills/dplug-screenshot/scripts/capture_screenshots.py \
  --all --out screenshots
```

Supported plugin keys and output prefixes:

| Plugin key   | Output prefix  | Source file                     |
| :----------- | :------------- | :------------------------------ |
| `eq`         | `eq_`          | `source/kdr/eq/gui.d`           |
| `synth2`     | `synth2_`      | `source/kdr/synth2/gui.d`       |
| `bassin`     | `bassin_`      | `source/kdr/bassin/gui.d`       |
| `stereo`     | `stereo_`      | `source/kdr/stereo/gui.d`       |
| `fet1176`    | `fet_`         | `source/kdr/fet1176/gui.d`      |
| `harmonizer` | `harmonizer_`  | `source/kdr/harmonizer/gui.d`   |
| `envtool`    | `envtool_`     | `source/kdr/envtool/gui.d`      |
| `maximizer`  | `max_`         | `source/kdr/maximizer/gui.d`    |
| `scope`      | `scope_`       | `source/kdr/scope_/gui.d`       |

## Visual Verification Workflow

1. Run `capture_screenshots.py` targeting the edited plugin(s).
2. Open the resulting PNG(s) in `screenshots/` with `read_file` to inspect for overlapping labels, clipped text, alignment, and color balance before replying to the user.
3. If presenting previews in a markdown artifact, copy PNGs into the conversation artifact directory first and embed them using absolute paths.

## Adding Screenshot Support to a New Dplug Plugin

1. Inside the plugin's `GUIGraphics` subclass, expose headless test helpers under `version (unittest)`:
   ```d
   version (unittest) {
     void testResize(int w, int h) { _windowListener.onResized(w, h); }
     void testAnimate(double dt, double t) { _windowListener.onAnimate(dt, t); }
     void testDraw() { _windowListener.onDraw(WindowPixelFormat.RGBA8); }
     bool testClick(int x, int y) {
       return _windowListener.onMouseClick(x, y, MouseButton.left, false, MouseState.init);
     }
     ImageRef!RGBA testFramebuffer() { return _renderedBuffer.toRef(); }
   }
   ```
2. In the module's `unittest`, pump a representative test signal through `client.processAudio(...)`, call `gui.testResize(...)`, `gui.testAnimate(...)`, and `gui.testDraw()`.
3. Add a `version (KdrDumpPreview)` block calling `kdr.screenshot.dumpPreviewPpm(gui.testFramebuffer(), "<prefix>_main.ppm")` — this compiles only under `dub test -c screenshot` and writes into `screenshots/`.
4. Register the new plugin key and prefix in `scripts/capture_screenshots.py`.
