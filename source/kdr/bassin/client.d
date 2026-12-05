/**
 * BassinClient: Dplug audio effect client for kdr-bassin.
 *
 * Bridges host parameters, stereo audio processing (`BassinEngine`),
 * persisted factory presets, and `BassinGUI`.
 *
 * Copyright: kdr 2026.
 * License: Boost License 1.0.
 */
module kdr.bassin.client;

import dplug.core : mallocNew, makeVec, Vec;
import dplug.client : Client, IGraphics, LegalIO, Parameter, PluginInfo, TimeInfo;
import dplug.client.params : BoolParameter, FloatParameter, IntegerParameter;

import kdr.bassin.params;
import kdr.bassin.presets : BassinConfig, loadBassinPreset;
import kdr.bassin.dsp : BassinEngine;
import kdr.bassin.gui : BassinGUI;

class BassinClient : Client {
public:
  nothrow @nogc:

  BassinEngine engine;
  BassinConfig cachedCfg;
  int currentPresetIdx = 0;

  this() {
    super();
    engine.init(48000.0);
  }

  override PluginInfo buildPluginInfo() {
    PluginInfo info;
    info.vendorName = "kdr";
    info.vendorUniqueID = "KDR_";
    info.pluginName = "kdr-bassin";
    info.pluginUniqueID = "krbn";
    info.isSynth = false;
    info.hasGUI = true;
    info.receivesMIDI = false;
    return info;
  }

  override Parameter[] buildParameters() {
    return buildBassinParameters();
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
    return mallocNew!BassinGUI(this, params());
  }

  void syncConfigFromParams() {
    Parameter[] ps = params();
    if (ps.length < TOTAL_BASSIN_PARAMS) return;

    cachedCfg.xoverFreq     = readFloat(ps[BassinParam.xoverFreq]);
    cachedCfg.harmIntensity = readFloat(ps[BassinParam.harmIntensity]);
    cachedCfg.harmDecay     = readFloat(ps[BassinParam.harmDecay]);
    cachedCfg.harmPunch     = readFloat(ps[BassinParam.harmPunch]);
    cachedCfg.harmMode      = cast(HarmonicMode) readInt(ps[BassinParam.harmMode]);
    cachedCfg.origBassDb    = readFloat(ps[BassinParam.origBassDb]);

    cachedCfg.subFreq       = readFloat(ps[BassinParam.subFreq]);
    cachedCfg.subReso       = readFloat(ps[BassinParam.subReso]);
    cachedCfg.subAmount     = readFloat(ps[BassinParam.subAmount]);
    cachedCfg.subDecayMs    = readFloat(ps[BassinParam.subDecayMs]);
    cachedCfg.subOctBlend   = readFloat(ps[BassinParam.subOctBlend]);
    cachedCfg.subHpf        = cast(SubHpfMode) readInt(ps[BassinParam.subHpf]);

    cachedCfg.monoLow       = readBool(ps[BassinParam.monoLow]);
    cachedCfg.softClip      = readBool(ps[BassinParam.softClip]);
    cachedCfg.monitorMode   = cast(MonitorMode) readInt(ps[BassinParam.monitorMode]);
    cachedCfg.mix           = readFloat(ps[BassinParam.mix]);
    cachedCfg.outputGainDb  = readFloat(ps[BassinParam.outputGainDb]);
    cachedCfg.bypass        = readBool(ps[BassinParam.bypass]);
    cachedCfg.subAttackMs   = readFloat(ps[BassinParam.subAttackMs]);
    cachedCfg.harmAttackMs  = readFloat(ps[BassinParam.harmAttackMs]);
    cachedCfg.showPhase     = readBool(ps[BassinParam.showPhase]);
    cachedCfg.subEnabled    = readBool(ps[BassinParam.subEnabled]);
    cachedCfg.harmEnabled   = readBool(ps[BassinParam.harmEnabled]);
    cachedCfg.subDyn        = readFloat(ps[BassinParam.subDyn]);
    cachedCfg.harmDyn       = readFloat(ps[BassinParam.harmDyn]);
    cachedCfg.satEnabled    = readBool(ps[BassinParam.satEnabled]);
    cachedCfg.satMode       = cast(SatMode) readInt(ps[BassinParam.satMode]);
    cachedCfg.satDrive      = readFloat(ps[BassinParam.satDrive]);
    cachedCfg.satBias       = readFloat(ps[BassinParam.satBias]);
    cachedCfg.satTone       = readFloat(ps[BassinParam.satTone]);
    cachedCfg.satDyn        = readFloat(ps[BassinParam.satDyn]);
    cachedCfg.satMix        = readFloat(ps[BassinParam.satMix]);
    cachedCfg.satTrimDb     = readFloat(ps[BassinParam.satTrimDb]);
    cachedCfg.dispEnabled   = readBool(ps[BassinParam.dispEnabled]);
    cachedCfg.dispFreq      = readFloat(ps[BassinParam.dispFreq]);
    cachedCfg.dispStages    = cast(DispStages) readInt(ps[BassinParam.dispStages]);
    cachedCfg.dispPinch     = readFloat(ps[BassinParam.dispPinch]);
    cachedCfg.dispSpread    = readFloat(ps[BassinParam.dispSpread]);
    cachedCfg.dispDyn       = readFloat(ps[BassinParam.dispDyn]);
    cachedCfg.dispMix       = readFloat(ps[BassinParam.dispMix]);
    currentPresetIdx        = readInt(ps[BassinParam.presetIndex]);
  }

  void applyFactoryPreset(int presetIdx) {
    if (presetIdx < 0) presetIdx = NUM_BASSIN_PRESETS - 1;
    if (presetIdx >= NUM_BASSIN_PRESETS) presetIdx = 0;

    BassinConfig cfg;
    loadBassinPreset(presetIdx, cfg);

    Parameter[] ps = params();
    if (ps.length < TOTAL_BASSIN_PARAMS) return;

    writeFloat(ps[BassinParam.xoverFreq], cfg.xoverFreq);
    writeFloat(ps[BassinParam.harmIntensity], cfg.harmIntensity);
    writeFloat(ps[BassinParam.harmDecay], cfg.harmDecay);
    writeFloat(ps[BassinParam.harmPunch], cfg.harmPunch);
    writeInt(ps[BassinParam.harmMode], cast(int) cfg.harmMode);
    writeFloat(ps[BassinParam.origBassDb], cfg.origBassDb);

    writeFloat(ps[BassinParam.subFreq], cfg.subFreq);
    writeFloat(ps[BassinParam.subReso], cfg.subReso);
    writeFloat(ps[BassinParam.subAmount], cfg.subAmount);
    writeFloat(ps[BassinParam.subDecayMs], cfg.subDecayMs);
    writeFloat(ps[BassinParam.subOctBlend], cfg.subOctBlend);
    writeInt(ps[BassinParam.subHpf], cast(int) cfg.subHpf);

    writeBool(ps[BassinParam.monoLow], cfg.monoLow);
    writeBool(ps[BassinParam.softClip], cfg.softClip);
    writeInt(ps[BassinParam.monitorMode], cast(int) cfg.monitorMode);
    writeFloat(ps[BassinParam.mix], cfg.mix);
    writeFloat(ps[BassinParam.outputGainDb], cfg.outputGainDb);
    writeBool(ps[BassinParam.bypass], cfg.bypass);
    writeFloat(ps[BassinParam.subAttackMs], cfg.subAttackMs);
    writeFloat(ps[BassinParam.harmAttackMs], cfg.harmAttackMs);
    writeBool(ps[BassinParam.subEnabled], cfg.subEnabled);
    writeBool(ps[BassinParam.harmEnabled], cfg.harmEnabled);
    writeFloat(ps[BassinParam.subDyn], cfg.subDyn);
    writeFloat(ps[BassinParam.harmDyn], cfg.harmDyn);
    writeBool(ps[BassinParam.satEnabled], cfg.satEnabled);
    writeInt(ps[BassinParam.satMode], cast(int) cfg.satMode);
    writeFloat(ps[BassinParam.satDrive], cfg.satDrive);
    writeFloat(ps[BassinParam.satBias], cfg.satBias);
    writeFloat(ps[BassinParam.satTone], cfg.satTone);
    writeFloat(ps[BassinParam.satDyn], cfg.satDyn);
    writeFloat(ps[BassinParam.satMix], cfg.satMix);
    writeFloat(ps[BassinParam.satTrimDb], cfg.satTrimDb);
    writeBool(ps[BassinParam.dispEnabled], cfg.dispEnabled);
    writeFloat(ps[BassinParam.dispFreq], cfg.dispFreq);
    writeInt(ps[BassinParam.dispStages], cast(int) cfg.dispStages);
    writeFloat(ps[BassinParam.dispPinch], cfg.dispPinch);
    writeFloat(ps[BassinParam.dispSpread], cfg.dispSpread);
    writeFloat(ps[BassinParam.dispDyn], cfg.dispDyn);
    writeFloat(ps[BassinParam.dispMix], cfg.dispMix);
    writeInt(ps[BassinParam.presetIndex], presetIdx);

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

  auto c1 = new BassinClient();
  c1.reset(48000.0, 256, 2, 2);
  c1.applyFactoryPreset(2); // "808 Resonant Sub"
  assert(c1.currentPresetIdx == 2);

  // Tweak subReso after picking preset
  auto pReso = cast(FloatParameter) c1.params()[BassinParam.subReso];
  pReso.setFromHost(pReso.toNormalized(71.0f));
  c1.syncConfigFromParams();

  ubyte[] chunk = c1.presetBank().getStateChunkFromCurrentState();
  scope(exit) free(chunk.ptr);

  auto c2 = new BassinClient();
  c2.reset(48000.0, 256, 2, 2);
  c2.presetBank().loadStateChunk(chunk);
  c2.syncConfigFromParams();

  assert(c2.currentPresetIdx == 2, "kdr-bassin preset index must persist across DAW state reload");
  assert(fabs(c2.cachedCfg.subReso - 71.0f) < 0.2f, "Tweaked subReso must persist across DAW state reload");
}
