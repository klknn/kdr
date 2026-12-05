/**
 * Curated factory presets for kdr-bassin showcasing RBass warm harmonic lift,
 * MaxxBass small-speaker bass replacement, and high-resonance 808 sub-bass.
 *
 * Copyright: kdr 2026.
 * License: Boost License 1.0.
 */
module kdr.bassin.presets;

import kdr.bassin.params;

struct BassinConfig {
  float xoverFreq = 68.0f;
  float harmIntensity = 42.0f;
  float harmDecay = 55.0f;
  float harmAttackMs = 2.5f;
  float harmDyn = 0.0f;
  float harmPunch = 35.0f;
  HarmonicMode harmMode = HarmonicMode.warm;
  float origBassDb = 0.0f;

  float subFreq = 45.0f;
  float subReso = 52.0f;
  float subAmount = 38.0f;
  float subAttackMs = 4.0f;
  float subDecayMs = 140.0f;
  float subDyn = 0.0f;
  float subOctBlend = 55.0f;
  SubHpfMode subHpf = SubHpfMode.hz25;

  bool monoLow = true;
  bool softClip = true;
  bool showPhase = true;
  bool subEnabled = true;
  bool harmEnabled = true;
  bool satEnabled = true;
  SatMode satMode = SatMode.tape;
  float satDrive = 28.0f;
  float satBias = 15.0f;
  float satTone = 0.0f;
  float satDyn = 25.0f;
  float satMix = 45.0f;
  float satTrimDb = 0.0f;
  bool dispEnabled = true;
  float dispFreq = 110.0f;
  DispStages dispStages = DispStages.x4;
  float dispPinch = 1.4f;
  float dispSpread = 0.0f;
  float dispDyn = 0.0f;
  float dispMix = 100.0f;
  MonitorMode monitorMode = MonitorMode.full;
  float mix = 100.0f;
  float outputGainDb = 0.0f;
  bool bypass = false;
}

static immutable string[NUM_BASSIN_PRESETS] bassinPresetNames = [
  "RBass Warm Lift",
  "MaxxBass Club Cut",
  "808 Resonant Sub",
  "Kick Chest & Boom",
  "Small Speaker Magic",
  "Neuro Bass Grit",
  "Sub Octave Monster",
  "Init Neutral",
];

@nogc nothrow pure @safe
void loadBassinPreset(int idx, ref BassinConfig cfg) {
  cfg = BassinConfig.init;
  switch (idx) {
    case 0: // RBass Warm Lift
      cfg.xoverFreq = 68.0f; cfg.harmIntensity = 42.0f; cfg.harmDecay = 55.0f;
      cfg.harmPunch = 35.0f; cfg.harmMode = HarmonicMode.warm; cfg.origBassDb = 0.0f;
      cfg.subFreq = 45.0f; cfg.subReso = 52.0f; cfg.subAmount = 38.0f;
      cfg.subDecayMs = 140.0f; cfg.subOctBlend = 55.0f; cfg.subHpf = SubHpfMode.hz25;
      break;

    case 1: // MaxxBass Club Cut (attenuates muddy orig sub, replaces with punchy upper harmonics)
      cfg.xoverFreq = 82.0f; cfg.harmIntensity = 68.0f; cfg.harmDecay = 64.0f; cfg.harmAttackMs = 1.5f; cfg.harmDyn = -28.0f;
      cfg.harmPunch = 60.0f; cfg.harmMode = HarmonicMode.punch; cfg.origBassDb = -7.5f;
      cfg.subFreq = 50.0f; cfg.subReso = 38.0f; cfg.subAmount = 24.0f; cfg.subAttackMs = 6.0f; cfg.subDyn = 20.0f;
      cfg.subDecayMs = 95.0f; cfg.subOctBlend = 35.0f; cfg.subHpf = SubHpfMode.hz30;
      break;

    case 2: // 808 Resonant Sub (high-Q booming sub + 6x All-Pass punch into Tape Saturator!)
      cfg.xoverFreq = 62.0f; cfg.harmIntensity = 36.0f; cfg.harmDecay = 42.0f; cfg.harmAttackMs = 3.0f; cfg.harmDyn = 32.0f;
      cfg.harmPunch = 25.0f; cfg.harmMode = HarmonicMode.tube; cfg.origBassDb = -1.5f;
      cfg.subFreq = 41.2f; // E1
      cfg.subReso = 84.0f; cfg.subAmount = 74.0f; cfg.subAttackMs = 3.5f; cfg.subDyn = 48.0f;
      cfg.subDecayMs = 340.0f; cfg.subOctBlend = 68.0f; cfg.subHpf = SubHpfMode.hz25;
      cfg.dispEnabled = true; cfg.dispFreq = 125.0f; cfg.dispStages = DispStages.x6; cfg.dispPinch = 1.8f;
      break;

    case 3: // Kick Chest & Boom
      cfg.xoverFreq = 95.0f; cfg.harmIntensity = 54.0f; cfg.harmDecay = 50.0f; cfg.harmAttackMs = 1.2f; cfg.harmDyn = 40.0f;
      cfg.harmPunch = 78.0f; cfg.harmMode = HarmonicMode.punch; cfg.origBassDb = 0.5f;
      cfg.subFreq = 49.0f; // G1
      cfg.subReso = 76.0f; cfg.subAmount = 62.0f; cfg.subAttackMs = 14.0f; cfg.subDyn = 55.0f;
      cfg.subDecayMs = 180.0f; cfg.subOctBlend = 50.0f; cfg.subHpf = SubHpfMode.hz25;
      break;

    case 4: // Small Speaker Magic (strong upper harmonics so bass translates on phones/laptops)
      cfg.xoverFreq = 90.0f; cfg.harmIntensity = 76.0f; cfg.harmDecay = 74.0f;
      cfg.harmPunch = 45.0f; cfg.harmMode = HarmonicMode.warm; cfg.origBassDb = -12.0f;
      cfg.subFreq = 55.0f; cfg.subReso = 22.0f; cfg.subAmount = 12.0f;
      cfg.subDecayMs = 100.0f; cfg.subOctBlend = 20.0f; cfg.subHpf = SubHpfMode.hz35;
      break;

    case 5: // Neuro Bass Grit
      cfg.xoverFreq = 115.0f; cfg.harmIntensity = 82.0f; cfg.harmDecay = 82.0f;
      cfg.harmPunch = 65.0f; cfg.harmMode = HarmonicMode.grit; cfg.origBassDb = -2.0f;
      cfg.subFreq = 43.7f; // F1
      cfg.subReso = 68.0f; cfg.subAmount = 58.0f;
      cfg.subDecayMs = 160.0f; cfg.subOctBlend = 60.0f; cfg.subHpf = SubHpfMode.hz25;
      break;

    case 6: // Sub Octave Monster
      cfg.xoverFreq = 75.0f; cfg.harmIntensity = 28.0f; cfg.harmDecay = 40.0f;
      cfg.harmPunch = 20.0f; cfg.harmMode = HarmonicMode.warm; cfg.origBassDb = 0.0f;
      cfg.subFreq = 36.7f; // D1
      cfg.subReso = 82.0f; cfg.subAmount = 85.0f;
      cfg.subDecayMs = 280.0f; cfg.subOctBlend = 92.0f; cfg.subHpf = SubHpfMode.hz20;
      break;

    case 7: // Init Neutral
      cfg.xoverFreq = 65.0f; cfg.harmIntensity = 0.0f; cfg.harmDecay = 50.0f;
      cfg.harmPunch = 0.0f; cfg.harmMode = HarmonicMode.warm; cfg.origBassDb = 0.0f;
      cfg.subFreq = 45.0f; cfg.subReso = 35.0f; cfg.subAmount = 0.0f;
      cfg.subDecayMs = 120.0f; cfg.subOctBlend = 50.0f; cfg.subHpf = SubHpfMode.off;
      break;

    default:
      break;
  }
}
