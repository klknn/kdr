/**
 * BassyClient: Dplug audio effect client for kdr-bassy.
 *
 * Bridges host parameters, stereo audio processing (`BassyEngine`),
 * persisted factory presets, and `BassyGUI`.
 *
 * Copyright: kdr 2026.
 * License: Boost License 1.0.
 */
module kdr.bassy.client;

import dplug.core : mallocNew, makeVec, Vec;
import dplug.client : Client, IGraphics, LegalIO, Parameter, PluginInfo, TimeInfo;
import dplug.client.params : BoolParameter, FloatParameter, IntegerParameter;

import kdr.bassy.params;
import kdr.bassy.presets : BassyConfig, loadBassyPreset;
import kdr.bassy.dsp : BassyEngine;
import kdr.bassy.gui : BassyGUI;

class BassyClient : Client {
public:
  nothrow @nogc:

  BassyEngine engine;
  BassyConfig cachedCfg;
  int currentPresetIdx = 0;

  this() {
    super();
    engine.init(48000.0);
  }

  override PluginInfo buildPluginInfo() {
    PluginInfo info;
    info.vendorName = "kdr";
    info.vendorUniqueID = "KDR_";
    info.pluginName = "kdr-bassy";
    info.pluginUniqueID = "krbs";
    info.isSynth = false;
    info.hasGUI = true;
    info.receivesMIDI = false;
    return info;
  }

  override Parameter[] buildParameters() {
    return buildBassyParameters();
  }

  override LegalIO[] buildLegalIO() {
    auto io = makeVec!LegalIO();
    io.pushBack(LegalIO(1, 1));
    io.pushBack(LegalIO(1, 2));
    io.pushBack(LegalIO(2, 2));
    return io.releaseData();
  }

  override int maxFramesInProcess() const {
    return 512;
  }

  override void reset(double sampleRate, int maxFrames, int numInputs, int numOutputs) {
    engine.init(sampleRate);
    syncConfigFromParams();
  }

  override void processAudio(
      const(float*)[] inputs,
      float*[] outputs,
      int frames,
      TimeInfo info) {
    if (frames <= 0 || outputs.length == 0) return;
    syncConfigFromParams();

    const(float)* inL = (inputs.length >= 1) ? inputs[0] : outputs[0];
    const(float)* inR = (inputs.length >= 2) ? inputs[1] : inL;
    float* outL = outputs[0];
    float* outR = (outputs.length >= 2) ? outputs[1] : outL;

    if (outputs.length == 1) {
      float[512] tmpR = 0.0f;
      int offset = 0;
      while (offset < frames) {
        int chunk = frames - offset;
        if (chunk > 512) chunk = 512;
        engine.processBlock(inL + offset, inL + offset, outL + offset, tmpR.ptr, chunk, cachedCfg);
        offset += chunk;
      }
      return;
    }

    engine.processBlock(inL, inR, outL, outR, frames, cachedCfg);
  }

  override IGraphics createGraphics() {
    return mallocNew!BassyGUI(this, params());
  }

  void syncConfigFromParams() {
    Parameter[] ps = params();
    if (ps.length < TOTAL_BASSY_PARAMS) return;

    cachedCfg.xoverFreq     = readFloat(ps[BassyParam.xoverFreq]);
    cachedCfg.harmIntensity = readFloat(ps[BassyParam.harmIntensity]);
    cachedCfg.harmDecay     = readFloat(ps[BassyParam.harmDecay]);
    cachedCfg.harmPunch     = readFloat(ps[BassyParam.harmPunch]);
    cachedCfg.harmMode      = cast(HarmonicMode) readInt(ps[BassyParam.harmMode]);
    cachedCfg.origBassDb    = readFloat(ps[BassyParam.origBassDb]);

    cachedCfg.subFreq       = readFloat(ps[BassyParam.subFreq]);
    cachedCfg.subReso       = readFloat(ps[BassyParam.subReso]);
    cachedCfg.subAmount     = readFloat(ps[BassyParam.subAmount]);
    cachedCfg.subDecayMs    = readFloat(ps[BassyParam.subDecayMs]);
    cachedCfg.subOctBlend   = readFloat(ps[BassyParam.subOctBlend]);
    cachedCfg.subHpf        = cast(SubHpfMode) readInt(ps[BassyParam.subHpf]);

    cachedCfg.monoLow       = readBool(ps[BassyParam.monoLow]);
    cachedCfg.softClip      = readBool(ps[BassyParam.softClip]);
    cachedCfg.monitorMode   = cast(MonitorMode) readInt(ps[BassyParam.monitorMode]);
    cachedCfg.mix           = readFloat(ps[BassyParam.mix]);
    cachedCfg.outputGainDb  = readFloat(ps[BassyParam.outputGainDb]);
    cachedCfg.bypass        = readBool(ps[BassyParam.bypass]);
    cachedCfg.subAttackMs   = readFloat(ps[BassyParam.subAttackMs]);
    cachedCfg.harmAttackMs  = readFloat(ps[BassyParam.harmAttackMs]);
    cachedCfg.showPhase     = readBool(ps[BassyParam.showPhase]);
    cachedCfg.subEnabled    = readBool(ps[BassyParam.subEnabled]);
    cachedCfg.harmEnabled   = readBool(ps[BassyParam.harmEnabled]);
    cachedCfg.subDyn        = readFloat(ps[BassyParam.subDyn]);
    cachedCfg.harmDyn       = readFloat(ps[BassyParam.harmDyn]);
    cachedCfg.satEnabled    = readBool(ps[BassyParam.satEnabled]);
    cachedCfg.satMode       = cast(SatMode) readInt(ps[BassyParam.satMode]);
    cachedCfg.satDrive      = readFloat(ps[BassyParam.satDrive]);
    cachedCfg.satBias       = readFloat(ps[BassyParam.satBias]);
    cachedCfg.satTone       = readFloat(ps[BassyParam.satTone]);
    cachedCfg.satDyn        = readFloat(ps[BassyParam.satDyn]);
    cachedCfg.satMix        = readFloat(ps[BassyParam.satMix]);
    cachedCfg.satTrimDb     = readFloat(ps[BassyParam.satTrimDb]);
    currentPresetIdx        = readInt(ps[BassyParam.presetIndex]);
  }

  void applyFactoryPreset(int presetIdx) {
    if (presetIdx < 0) presetIdx = NUM_BASSY_PRESETS - 1;
    if (presetIdx >= NUM_BASSY_PRESETS) presetIdx = 0;

    BassyConfig cfg;
    loadBassyPreset(presetIdx, cfg);

    Parameter[] ps = params();
    if (ps.length < TOTAL_BASSY_PARAMS) return;

    writeFloat(ps[BassyParam.xoverFreq], cfg.xoverFreq);
    writeFloat(ps[BassyParam.harmIntensity], cfg.harmIntensity);
    writeFloat(ps[BassyParam.harmDecay], cfg.harmDecay);
    writeFloat(ps[BassyParam.harmPunch], cfg.harmPunch);
    writeInt(ps[BassyParam.harmMode], cast(int) cfg.harmMode);
    writeFloat(ps[BassyParam.origBassDb], cfg.origBassDb);

    writeFloat(ps[BassyParam.subFreq], cfg.subFreq);
    writeFloat(ps[BassyParam.subReso], cfg.subReso);
    writeFloat(ps[BassyParam.subAmount], cfg.subAmount);
    writeFloat(ps[BassyParam.subDecayMs], cfg.subDecayMs);
    writeFloat(ps[BassyParam.subOctBlend], cfg.subOctBlend);
    writeInt(ps[BassyParam.subHpf], cast(int) cfg.subHpf);

    writeBool(ps[BassyParam.monoLow], cfg.monoLow);
    writeBool(ps[BassyParam.softClip], cfg.softClip);
    writeInt(ps[BassyParam.monitorMode], cast(int) cfg.monitorMode);
    writeFloat(ps[BassyParam.mix], cfg.mix);
    writeFloat(ps[BassyParam.outputGainDb], cfg.outputGainDb);
    writeBool(ps[BassyParam.bypass], cfg.bypass);
    writeFloat(ps[BassyParam.subAttackMs], cfg.subAttackMs);
    writeFloat(ps[BassyParam.harmAttackMs], cfg.harmAttackMs);
    writeBool(ps[BassyParam.subEnabled], cfg.subEnabled);
    writeBool(ps[BassyParam.harmEnabled], cfg.harmEnabled);
    writeFloat(ps[BassyParam.subDyn], cfg.subDyn);
    writeFloat(ps[BassyParam.harmDyn], cfg.harmDyn);
    writeBool(ps[BassyParam.satEnabled], cfg.satEnabled);
    writeInt(ps[BassyParam.satMode], cast(int) cfg.satMode);
    writeFloat(ps[BassyParam.satDrive], cfg.satDrive);
    writeFloat(ps[BassyParam.satBias], cfg.satBias);
    writeFloat(ps[BassyParam.satTone], cfg.satTone);
    writeFloat(ps[BassyParam.satDyn], cfg.satDyn);
    writeFloat(ps[BassyParam.satMix], cfg.satMix);
    writeFloat(ps[BassyParam.satTrimDb], cfg.satTrimDb);
    writeInt(ps[BassyParam.presetIndex], presetIdx);

    syncConfigFromParams();
  }

  private static float readFloat(Parameter p) {
    if (auto fp = cast(FloatParameter) p) return fp.valueAtomic();
    return 0.0f;
  }
  private static bool readBool(Parameter p) {
    if (auto bp = cast(BoolParameter) p) return bp.valueAtomic();
    return false;
  }
  private static int readInt(Parameter p) {
    if (auto ip = cast(IntegerParameter) p) return ip.valueAtomic();
    return 0;
  }
  private static void writeFloat(Parameter p, float v) {
    if (auto fp = cast(FloatParameter) p) fp.setFromHost(fp.toNormalized(v));
  }
  private static void writeBool(Parameter p, bool v) {
    if (auto bp = cast(BoolParameter) p) bp.setFromHost(v ? 1.0 : 0.0);
  }
  private static void writeInt(Parameter p, int v) {
    if (auto ip = cast(IntegerParameter) p) {
      const int mn = ip.minValue(), mx = ip.maxValue();
      const double norm = (mx > mn) ? cast(double)(v - mn) / cast(double)(mx - mn) : 0.0;
      ip.setFromHost(norm);
    }
  }
}

/// Regression test: preset selection + parameter tweak must persist across DAW state save/reload.
unittest {
  import core.stdc.stdlib : free;
  import std.math : fabs;

  auto c1 = new BassyClient();
  c1.reset(48000.0, 256, 2, 2);
  c1.applyFactoryPreset(2); // "808 Resonant Sub"
  assert(c1.currentPresetIdx == 2);

  // Tweak subReso after picking preset
  auto pReso = cast(FloatParameter) c1.params()[BassyParam.subReso];
  pReso.setFromHost(pReso.toNormalized(71.0f));
  c1.syncConfigFromParams();

  ubyte[] chunk = c1.presetBank().getStateChunkFromCurrentState();
  scope(exit) free(chunk.ptr);

  auto c2 = new BassyClient();
  c2.reset(48000.0, 256, 2, 2);
  c2.presetBank().loadStateChunk(chunk);
  c2.syncConfigFromParams();

  assert(c2.currentPresetIdx == 2, "kdr-bassy preset index must persist across DAW state reload");
  assert(fabs(c2.cachedCfg.subReso - 71.0f) < 0.2f, "Tweaked subReso must persist across DAW state reload");
}
