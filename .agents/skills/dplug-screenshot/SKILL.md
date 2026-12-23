---
name: dplug-screenshot
description: >-
  Capture headless, DAW-less PNG screenshots of Dplug plugin GUIs in `kdr` via `dub test`,
  convert offscreen PPM framebuffers to lossless PNGs, and visually verify UI changes.
  Use whenever the user asks for plugin screenshots, UI previews, or visual verification
  after editing a plugin GUI.
---

# Dplug Headless Screenshot Capture (`dplug-screenshot`)

Dplug `GUIGraphics` renders 100% on the CPU into an internal `OwnedImage!RGBA` (`_renderedBuffer`).
This skill captures pixel-exact plugin screenshots without launching a DAW or OS window.

## Quick Usage

Run the bundled zero-dependency Python tool from the repository root:

```bash
# Capture one or more specific plugins
python3 .agents/skills/dplug-screenshot/scripts/capture_screenshots.py \
  --plugins maximizer scope \
  --out /tmp/kdr_previews

# Capture every supported plugin in one `dub test` run
python3 .agents/skills/dplug-screenshot/scripts/capture_screenshots.py \
  --all \
  --out /tmp/kdr_previews
```

Supported plugin keys and their trigger environment variables:

| Plugin key   | Environment variable         | Source file                     |
| :----------- | :--------------------------- | :------------------------------ |
| `eq`         | `KDR_EQ_DUMP_PREVIEW`        | `source/kdr/eq/gui.d`           |
| `synth2`     | `KDR_SYNTH2_DUMP_PREVIEW`    | `source/kdr/synth2/gui.d`       |
| `bassin`     | `KDR_BASSIN_DUMP_PREVIEW`    | `source/kdr/bassin/gui.d`       |
| `stereo`     | `KDR_STEREO_DUMP_PREVIEW`    | `source/kdr/stereo/gui.d`       |
| `fet1176`    | `KDR_FET_DUMP_PREVIEW`       | `source/kdr/fet1176/gui.d`      |
| `harmonizer` | `KDR_HARMONIZER_DUMP_PREVIEW`| `source/kdr/harmonizer/gui.d`   |
| `envtool`    | `KDR_ENVTOOL_DUMP_PREVIEW`   | `source/kdr/envtool/gui.d`      |
| `maximizer`  | `KDR_MAX_DUMP_PREVIEW`       | `source/kdr/maximizer/gui.d`    |
| `scope`      | `KDR_SCOPE_DUMP_PREVIEW`     | `source/kdr/scope_/gui.d`       |

## Visual Verification Workflow

1. Run `capture_screenshots.py` targeting the edited plugin(s).
2. Open the resulting PNG(s) with `read_file` to inspect for overlapping labels, clipped text, alignment, and color balance before replying to the user.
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
3. When `getenv("KDR_<NAME>_DUMP_PREVIEW")` is non-null, write `_renderedBuffer` as a binary `P6` PPM file using `core.stdc.stdio` (`fopen`/`fprintf`/`fwrite`/`fclose`) — zero extra dependencies and `@nogc`-friendly.
4. Register the new plugin key and env var in `scripts/capture_screenshots.py`.
