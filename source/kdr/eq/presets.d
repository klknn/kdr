/**
 * Curated factory presets for kdr-eq showcasing static EQ, Dynamic EQ,
 * Mid/Side placement, Character saturation, and Pro-Q 4 Spectral Dynamics.
 *
 * Copyright: kdr 2026.
 * License: Boost License 1.0.
 */
module kdr.eq.presets;

import kdr.eq.params;
import kdr.eq.dsp : EqBandConfig, EqGlobalConfig;

enum int NUM_EQ_PRESETS = 10;

static immutable string[NUM_EQ_PRESETS] eqPresetNames = [
  "Init Flat",
  "Vocal Presence & Dyn De-Ess",
  "Master Glue & Silk Air",
  "Kick Punch & Sub Tighten",
  "Acoustic Resonance (Spectral)",
  "Mid/Side Stereo Widener",
  "Warm Analog Tilt",
  "Spectral Harshness Tamer",
  "3D Depth Spatial Stage",
  "All-Pass Disperser",
];

/// Populate `globalCfg` and `bands` for the given factory preset index (0..NUM_EQ_PRESETS-1).
@nogc nothrow pure @safe
void loadFactoryPreset(int presetIdx, ref EqGlobalConfig g, ref EqBandConfig[MAX_BANDS] bands) {
  // Reset all bands to unused defaults
  foreach (i; 0 .. MAX_BANDS) {
    bands[i] = EqBandConfig.init;
  }
  g = EqGlobalConfig.init;

  switch (presetIdx) {
    case 0: // Init Flat
      break;

    case 1: // Vocal Presence & Dyn De-Ess
      g.characterMode = CharacterMode.subtle;
      // B1: Low Cut 85 Hz 18 dB/oct
      bands[0].used = true; bands[0].freq = 85.0f; bands[0].shape = FilterShape.lowCut;
      bands[0].slope = FilterSlope.s18; bands[0].q = 0.71f;
      // B2: Dynamic Mud Tamer at 240 Hz
      bands[1].used = true; bands[1].freq = 240.0f; bands[1].gainDb = -1.5f; bands[1].q = 1.6f;
      bands[1].dynRangeDb = -4.5f; bands[1].dynAutoThresh = true;
      bands[1].dynAttackMs = 12.0f; bands[1].dynReleaseMs = 110.0f;
      // B3: Vocal Presence Bell at 3.2 kHz
      bands[2].used = true; bands[2].freq = 3200.0f; bands[2].gainDb = 2.8f; bands[2].q = 1.1f;
      // B4: Dynamic De-Esser at 6.8 kHz
      bands[3].used = true; bands[3].freq = 6800.0f; bands[3].gainDb = 0.0f; bands[3].q = 3.2f;
      bands[3].dynRangeDb = -8.0f; bands[3].dynAutoThresh = true;
      bands[3].dynAttackMs = 3.0f; bands[3].dynReleaseMs = 55.0f;
      // B5: Silky Air Shelf at 12 kHz
      bands[4].used = true; bands[4].freq = 12000.0f; bands[4].gainDb = 2.2f; bands[4].q = 0.8f;
      bands[4].shape = FilterShape.highShelf;
      break;

    case 2: // Master Glue & Silk Air
      g.characterMode = CharacterMode.subtle;
      g.processMode = ProcessMode.naturalPhase;
      g.displayRange = DisplayRange.r6;
      // B1: Sub cleanup Low Cut 28 Hz 24 dB/oct
      bands[0].used = true; bands[0].freq = 28.0f; bands[0].shape = FilterShape.lowCut;
      bands[0].slope = FilterSlope.s24; bands[0].q = 0.71f;
      // B2: Side Low Cut 110 Hz (tightens mono bass)
      bands[1].used = true; bands[1].freq = 110.0f; bands[1].shape = FilterShape.lowCut;
      bands[1].slope = FilterSlope.s12; bands[1].stereo = StereoPlacement.side; bands[1].q = 0.71f;
      // B3: Warm Low Shelf 68 Hz
      bands[2].used = true; bands[2].freq = 68.0f; bands[2].gainDb = 1.4f; bands[2].q = 0.75f;
      bands[2].shape = FilterShape.lowShelf;
      // B4: Dynamic Harshness Control at 2.6 kHz
      bands[3].used = true; bands[3].freq = 2600.0f; bands[3].gainDb = -0.5f; bands[3].q = 1.8f;
      bands[3].dynRangeDb = -2.5f; bands[3].dynAutoThresh = true;
      bands[3].dynAttackMs = 15.0f; bands[3].dynReleaseMs = 140.0f;
      // B5: Silk Air High Shelf 14 kHz
      bands[4].used = true; bands[4].freq = 14000.0f; bands[4].gainDb = 1.8f; bands[4].q = 0.7f;
      bands[4].shape = FilterShape.highShelf;
      break;

    case 3: // Kick Punch & Sub Tighten
      // B1: Sub protection 32 Hz 24 dB/oct
      bands[0].used = true; bands[0].freq = 32.0f; bands[0].shape = FilterShape.lowCut;
      bands[0].slope = FilterSlope.s24; bands[0].q = 0.85f;
      // B2: Sub Weight 58 Hz +3.5 dB
      bands[1].used = true; bands[1].freq = 58.0f; bands[1].gainDb = 3.5f; bands[1].q = 1.4f;
      // B3: Boxy Mud Scoop 290 Hz -4.5 dB
      bands[2].used = true; bands[2].freq = 290.0f; bands[2].gainDb = -4.5f; bands[2].q = 1.5f;
      // B4: Dynamic Beater Punch 3.8 kHz (upward dynamic expansion!)
      bands[3].used = true; bands[3].freq = 3800.0f; bands[3].gainDb = 2.0f; bands[3].q = 1.3f;
      bands[3].dynRangeDb = 4.5f; bands[3].dynAutoThresh = true;
      bands[3].dynAttackMs = 4.0f; bands[3].dynReleaseMs = 65.0f;
      break;

    case 4: // Acoustic Resonance (Spectral)
      // B1: Low Cut 75 Hz
      bands[0].used = true; bands[0].freq = 75.0f; bands[0].shape = FilterShape.lowCut;
      bands[0].slope = FilterSlope.s12; bands[0].q = 0.71f;
      // B2: Spectral Body Boominess Tamer 210 Hz
      bands[1].used = true; bands[1].freq = 210.0f; bands[1].gainDb = -1.0f; bands[1].q = 1.2f;
      bands[1].dynRangeDb = -7.5f; bands[1].spectralMode = true; bands[1].spectralDensity = 72.0f;
      bands[1].dynAttackMs = 10.0f; bands[1].dynReleaseMs = 130.0f;
      // B3: Spectral String Squeak / Harshness Tamer 3.1 kHz
      bands[2].used = true; bands[2].freq = 3100.0f; bands[2].gainDb = 0.0f; bands[2].q = 1.4f;
      bands[2].dynRangeDb = -8.0f; bands[2].spectralMode = true; bands[2].spectralDensity = 80.0f;
      bands[2].dynAttackMs = 6.0f; bands[2].dynReleaseMs = 90.0f;
      // B4: Shimmer High Shelf 11 kHz
      bands[3].used = true; bands[3].freq = 11000.0f; bands[3].gainDb = 2.4f; bands[3].q = 0.7f;
      bands[3].shape = FilterShape.highShelf;
      break;

    case 5: // Mid/Side Stereo Widener
      // B1: Side Low Cut 140 Hz (solid mono center bass)
      bands[0].used = true; bands[0].freq = 140.0f; bands[0].shape = FilterShape.lowCut;
      bands[0].slope = FilterSlope.s18; bands[0].stereo = StereoPlacement.side; bands[0].q = 0.71f;
      // B2: Mid Low Punch 90 Hz +2 dB
      bands[1].used = true; bands[1].freq = 90.0f; bands[1].gainDb = 2.0f; bands[1].q = 1.0f;
      bands[1].stereo = StereoPlacement.mid;
      // B3: Mid 420 Hz Cleanup -2 dB
      bands[2].used = true; bands[2].freq = 420.0f; bands[2].gainDb = -2.0f; bands[2].q = 1.3f;
      bands[2].stereo = StereoPlacement.mid;
      // B4: Side Presence & Air High Shelf 3.5 kHz +3.5 dB
      bands[3].used = true; bands[3].freq = 3500.0f; bands[3].gainDb = 3.5f; bands[3].q = 0.7f;
      bands[3].shape = FilterShape.highShelf; bands[3].stereo = StereoPlacement.side;
      break;

    case 6: // Warm Analog Tilt
      g.characterMode = CharacterMode.warm;
      g.displayRange = DisplayRange.r6;
      // B1: Gentle 6 dB/oct Low Cut 24 Hz
      bands[0].used = true; bands[0].freq = 24.0f; bands[0].shape = FilterShape.lowCut;
      bands[0].slope = FilterSlope.s6; bands[0].q = 0.71f;
      // B2: Flat Tilt -2.2 dB at 900 Hz (warm analog downward tilt)
      bands[1].used = true; bands[1].freq = 900.0f; bands[1].gainDb = -2.2f; bands[1].q = 0.7f;
      bands[1].shape = FilterShape.flatTilt;
      // B3: Gentle 18 kHz High Cut 12 dB/oct
      bands[2].used = true; bands[2].freq = 18000.0f; bands[2].shape = FilterShape.highCut;
      bands[2].slope = FilterSlope.s12; bands[2].q = 0.71f;
      break;

    case 7: // Spectral Harshness Tamer
      // 3 Pro-Q 4 Spectral Dynamics bands covering upper-mids & sibilance transparently
      bands[0].used = true; bands[0].freq = 2200.0f; bands[0].gainDb = 0.0f; bands[0].q = 1.2f;
      bands[0].dynRangeDb = -6.5f; bands[0].spectralMode = true; bands[0].spectralDensity = 75.0f;
      bands[0].dynAttackMs = 8.0f; bands[0].dynReleaseMs = 100.0f;

      bands[1].used = true; bands[1].freq = 4800.0f; bands[1].gainDb = 0.0f; bands[1].q = 1.5f;
      bands[1].dynRangeDb = -8.5f; bands[1].spectralMode = true; bands[1].spectralDensity = 82.0f;
      bands[1].dynAttackMs = 5.0f; bands[1].dynReleaseMs = 80.0f;

      bands[2].used = true; bands[2].freq = 9000.0f; bands[2].gainDb = 0.0f; bands[2].q = 1.2f;
      bands[2].shape = FilterShape.highShelf;
      bands[2].dynRangeDb = -6.0f; bands[2].spectralMode = true; bands[2].spectralDensity = 65.0f;
      bands[2].dynAttackMs = 4.0f; bands[2].dynReleaseMs = 70.0f;
      break;

    case 8: // 3D Depth Spatial Stage (Psychoacoustic Depth EQ showcase)
      // B1: Low-end anchor pulled close & focused (-45% depth)
      bands[0].used = true; bands[0].freq = 110.0f; bands[0].gainDb = 1.2f; bands[0].q = 0.9f;
      bands[0].depthPct = -45.0f;
      // B2: Core vocal/lead presence pulled upfront (-55% depth)
      bands[1].used = true; bands[1].freq = 1800.0f; bands[1].gainDb = 1.8f; bands[1].q = 1.1f;
      bands[1].depthPct = -55.0f;
      // B3: Upper-mid room bloom pushed deep (+55% depth: Haas ER + Blauert IACC)
      bands[2].used = true; bands[2].freq = 4500.0f; bands[2].gainDb = 0.5f; bands[2].q = 1.0f;
      bands[2].depthPct = 55.0f;
      // B4: Air/shimmer halo pushed far back (+75% depth: ISO 9613-1 + spacious halo)
      bands[3].used = true; bands[3].freq = 11500.0f; bands[3].gainDb = 2.0f; bands[3].q = 0.8f;
      bands[3].shape = FilterShape.highShelf;
      bands[3].depthPct = 75.0f;
      break;

    case 9: // All-Pass Disperser (Multi-stage All-Pass phase dispersion showcase!)
      // B1: 8x cascaded 2nd-order All-Pass at 120 Hz -> punchy dispersed sub/kick transient
      bands[0].used = true; bands[0].freq = 120.0f; bands[0].gainDb = 0.0f; bands[0].q = 1.4f;
      bands[0].shape = FilterShape.allPass; bands[0].slope = FilterSlope.s48; // 8x AP
      // B2: 12x cascaded 2nd-order All-Pass at 520 Hz -> signature Disperser laser-sweep phase rotation
      bands[1].used = true; bands[1].freq = 520.0f; bands[1].gainDb = 0.0f; bands[1].q = 1.8f;
      bands[1].shape = FilterShape.allPass; bands[1].slope = FilterSlope.s72; // 12x AP
      // B3: Subtle high-shelf air so user can compare magnitude + phase together
      bands[2].used = true; bands[2].freq = 6500.0f; bands[2].gainDb = 2.0f; bands[2].q = 0.8f;
      bands[2].shape = FilterShape.highShelf;
      break;

    default:
      break;
  }
}
