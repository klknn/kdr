/**
 * kdr-maximizer Dplug Client implementation.
 *
 * Bridges Dplug parameters, factory presets, lookahead latency reporting,
 * MaximizerEngine real-time DSP, and retro green MaximizerGUI.
 *
 * 100% @nogc nothrow.
 *
 * Copyright: kdr 2026.
 * License: Boost License 1.0.
 */
module kdr.maximizer.client;

import dplug.core.nogc : mallocNew;
import dplug.core.vec : makeVec, Vec;
import dplug.client.client : Client, LegalIO, PluginInfo, TimeInfo;
import dplug.client.graphics : IGraphics;
import dplug.client.params : Parameter, BoolParameter, FloatParameter, IntegerParameter;

import kdr.maximizer.params;
import kdr.maximizer.presets;
import kdr.maximizer.dsp;
import kdr.maximizer.gui;

@nogc nothrow {
  private float readFloat(Parameter p) {
    if (auto fp = cast(FloatParameter) p) return fp.valueAtomic();
    return 0.0f;
  }
  private int readInt(Parameter p) {
    if (auto ip = cast(IntegerParameter) p) return ip.valueAtomic();
    return 0;
  }
  private bool readBool(Parameter p) {
    if (auto bp = cast(BoolParameter) p) return bp.valueAtomic();
    return false;
  }
  private void writeFloat(Parameter p, float v, bool hasHost) {
    if (auto fp = cast(FloatParameter) p) {
      if (hasHost) { fp.beginParamEdit(); fp.setFromGUI(v); fp.endParamEdit(); }
      else fp.setFromHost(fp.toNormalized(v));
    }
  }
  private void writeInt(Parameter p, int v, bool hasHost) {
    if (auto ip = cast(IntegerParameter) p) {
      if (hasHost) { ip.beginParamEdit(); ip.setFromGUI(v); ip.endParamEdit(); }
      else {
        const int span = ip.maxValue() - ip.minValue();
        ip.setFromHost((span > 0) ? (cast(double)(v - ip.minValue()) / cast(double) span) : 0.0);
      }
    }
  }
  private void writeBool(Parameter p, bool v, bool hasHost) {
    if (auto bp = cast(BoolParameter) p) {
      if (hasHost) { bp.beginParamEdit(); bp.setFromGUI(v); bp.endParamEdit(); }
      else bp.setFromHost(v ? 1.0 : 0.0);
    }
  }
}

class MaximizerClient : Client {
public:
  nothrow @nogc:

  MaximizerEngine engine;
  MaximizerConfig cachedCfg;
  int currentPresetIdx = 0;

  this() {
    super();
    engine.init(48000.0);
    loadMaximizerPreset(0, cachedCfg);
  }

  override PluginInfo buildPluginInfo() {
    return PluginInfo.init;
  }

  override Parameter[] buildParameters() {
    return buildMaximizerParameters();
  }

  override LegalIO[] buildLegalIO() {
    auto io = makeVec!LegalIO();
    io ~= LegalIO(1, 1);
    io ~= LegalIO(1, 2);
    io ~= LegalIO(2, 2);
    return io.releaseData();
  }

  override int maxFramesInProcess() {
    return 512;
  }

  override int latencySamples(double sampleRate) {
    return engine.latencySamples(cachedCfg);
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
    if (frames <= 0 || outputs.length < 1) return;
    syncConfigFromParams();

    const(float)* inL = (inputs.length >= 1) ? inputs[0] : outputs[0];
    const(float)* inR = (inputs.length >= 2) ? inputs[1] : inL;
    float* outL = outputs[0];
    float* outR = (outputs.length >= 2) ? outputs[1] : outputs[0];

    engine.processBlock(inL, inR, outL, outR, frames, cachedCfg);
  }

  override IGraphics createGraphics() {
    return mallocNew!MaximizerGUI(this, params());
  }

  void syncConfigFromParams() {
    Parameter[] ps = params();
    if (ps.length < TOTAL_MAX_PARAMS) return;

    cachedCfg.lowXoverHz  = readFloat(ps[MaxParam.lowXoverHz]);
    cachedCfg.highXoverHz = readFloat(ps[MaxParam.highXoverHz]);
    cachedCfg.mixPct      = readFloat(ps[MaxParam.mixPct]);
    cachedCfg.bypass      = readBool(ps[MaxParam.bypass]);
    cachedCfg.soloBand    = readInt(ps[MaxParam.soloBand]);
    cachedCfg.monoCheck   = readBool(ps[MaxParam.monoCheck]);
    cachedCfg.deltaListen = readBool(ps[MaxParam.deltaListen]);
    cachedCfg.hpfMode     = cast(HpfMode) readInt(ps[MaxParam.hpfMode]);
    cachedCfg.ditherMode  = cast(DitherMode) readInt(ps[MaxParam.ditherMode]);
    cachedCfg.oversample   = cast(OversampleMode) readInt(ps[MaxParam.oversample]);
    cachedCfg.masterTiltDb = readFloat(ps[MaxParam.masterTiltDb]);
    cachedCfg.gainMatch    = readBool(ps[MaxParam.gainMatch]);
    cachedCfg.exciterMode  = cast(ExciterMode) readInt(ps[MaxParam.exciterMode]);
    cachedCfg.msMode       = readBool(ps[MaxParam.msMode]);
    cachedCfg.linearPhase  = readBool(ps[MaxParam.linearPhase]);

    foreach (b; 0 .. 3) {
      const int base = bandParamBase(b);
      cachedCfg.bands[b].preGainDb  = readFloat(ps[base + 0]);
      cachedCfg.bands[b].threshDb   = readFloat(ps[base + 1]);
      cachedCfg.bands[b].ceilDb     = readFloat(ps[base + 2]);
      cachedCfg.bands[b].ratio      = readFloat(ps[base + 3]);
      cachedCfg.bands[b].kneeDb     = readFloat(ps[base + 4]);
      cachedCfg.bands[b].upwardPct  = readFloat(ps[base + 5]);
      cachedCfg.bands[b].attackMs   = readFloat(ps[base + 6]);
      cachedCfg.bands[b].releaseMs  = readFloat(ps[base + 7]);
      cachedCfg.bands[b].sustainMs  = readFloat(ps[base + 8]);
      cachedCfg.bands[b].satPct     = readFloat(ps[base + 9]);
      cachedCfg.bands[b].stereoSep  = readFloat(ps[base + 10]);
      cachedCfg.bands[b].postGainDb = readFloat(ps[base + 11]);
      cachedCfg.bands[b].mode       = cast(BandMode) readInt(ps[base + 12]);
    }

    cachedCfg.master.preGainDb   = readFloat(ps[MaxParam.masterPreGain]);
    cachedCfg.master.threshDb    = readFloat(ps[MaxParam.masterThresh]);
    cachedCfg.master.ceilDb      = readFloat(ps[MaxParam.masterCeil]);
    cachedCfg.master.lookaheadMs = readFloat(ps[MaxParam.masterLookahead]);
    cachedCfg.master.attackMs    = readFloat(ps[MaxParam.masterAttack]);
    cachedCfg.master.releaseMs   = readFloat(ps[MaxParam.masterRelease]);
    cachedCfg.master.sustainMs   = readFloat(ps[MaxParam.masterSustain]);
    cachedCfg.master.satPct      = readFloat(ps[MaxParam.masterSat]);
    cachedCfg.master.stereoSep   = readFloat(ps[MaxParam.masterStereoSep]);
    cachedCfg.master.postGainDb  = readFloat(ps[MaxParam.masterPostGain]);
    cachedCfg.master.charMode    = cast(LimiterChar) readInt(ps[MaxParam.masterChar]);

    currentPresetIdx = readInt(ps[MaxParam.presetIndex]);
  }

  void applyFactoryPreset(int presetIdx) {
    if (presetIdx < 0) presetIdx = NUM_MAX_PRESETS - 1;
    if (presetIdx >= NUM_MAX_PRESETS) presetIdx = 0;

    MaximizerConfig cfg;
    loadMaximizerPreset(presetIdx, cfg);
    Parameter[] ps = params();
    if (ps.length < TOTAL_MAX_PARAMS) return;
    const bool hh = (hostCommand() !is null);

    writeFloat(ps[MaxParam.lowXoverHz],  cfg.lowXoverHz,  hh);
    writeFloat(ps[MaxParam.highXoverHz], cfg.highXoverHz, hh);
    writeFloat(ps[MaxParam.mixPct],      cfg.mixPct,      hh);
    writeBool (ps[MaxParam.bypass],      cfg.bypass,      hh);
    writeInt  (ps[MaxParam.soloBand],    cfg.soloBand,    hh);

    foreach (b; 0 .. 3) {
      const int base = bandParamBase(b);
      writeFloat(ps[base + 0],  cfg.bands[b].preGainDb,  hh);
      writeFloat(ps[base + 1],  cfg.bands[b].threshDb,   hh);
      writeFloat(ps[base + 2],  cfg.bands[b].ceilDb,     hh);
      writeFloat(ps[base + 3],  cfg.bands[b].ratio,      hh);
      writeFloat(ps[base + 4],  cfg.bands[b].kneeDb,     hh);
      writeFloat(ps[base + 5],  cfg.bands[b].upwardPct,  hh);
      writeFloat(ps[base + 6],  cfg.bands[b].attackMs,   hh);
      writeFloat(ps[base + 7],  cfg.bands[b].releaseMs,  hh);
      writeFloat(ps[base + 8],  cfg.bands[b].sustainMs,  hh);
      writeFloat(ps[base + 9],  cfg.bands[b].satPct,     hh);
      writeFloat(ps[base + 10], cfg.bands[b].stereoSep,  hh);
      writeFloat(ps[base + 11], cfg.bands[b].postGainDb, hh);
      writeInt  (ps[base + 12], cast(int) cfg.bands[b].mode, hh);
    }

    writeFloat(ps[MaxParam.masterPreGain],   cfg.master.preGainDb,   hh);
    writeFloat(ps[MaxParam.masterThresh],    cfg.master.threshDb,    hh);
    writeFloat(ps[MaxParam.masterCeil],      cfg.master.ceilDb,      hh);
    writeFloat(ps[MaxParam.masterLookahead], cfg.master.lookaheadMs, hh);
    writeFloat(ps[MaxParam.masterAttack],    cfg.master.attackMs,    hh);
    writeFloat(ps[MaxParam.masterRelease],   cfg.master.releaseMs,   hh);
    writeFloat(ps[MaxParam.masterSustain],   cfg.master.sustainMs,   hh);
    writeFloat(ps[MaxParam.masterSat],       cfg.master.satPct,      hh);
    writeFloat(ps[MaxParam.masterStereoSep], cfg.master.stereoSep,   hh);
    writeFloat(ps[MaxParam.masterPostGain],  cfg.master.postGainDb,  hh);
    writeInt  (ps[MaxParam.masterChar],      cast(int) cfg.master.charMode, hh);
    writeInt  (ps[MaxParam.presetIndex],     presetIdx, hh);

    currentPresetIdx = presetIdx;
    syncConfigFromParams();
  }
}

unittest {
  import dplug.core.nogc : destroyFree;
  import std.math : sin, PI;

  MaximizerClient c = mallocNew!MaximizerClient();
  scope(exit) destroyFree(c);
  assert(c.params().length == TOTAL_MAX_PARAMS);
  c.reset(48000.0, 256, 2, 2);

  float[256] inL, inR, outL, outR;
  foreach (i; 0 .. 256) {
    inL[i] = 0.4f * sin(2.0f * cast(float) PI * 440.0f * i / 48000.0f);
    inR[i] = inL[i];
  }
  const(float)*[2] ins = [inL.ptr, inR.ptr];
  float*[2] outs = [outL.ptr, outR.ptr];
  TimeInfo ti;
  c.processAudio(ins[], outs[], 256, ti);

  // Switch preset and verify preset bank state chunk roundtrip
  c.applyFactoryPreset(2);
  assert(c.currentPresetIdx == 2);
  ubyte[] chunk = c.presetBank().getStateChunkFromCurrentState();
  scope(exit) { import core.stdc.stdlib : free; free(chunk.ptr); }
  c.applyFactoryPreset(0);
  assert(c.currentPresetIdx == 0);
  c.presetBank().loadStateChunk(chunk);
  c.syncConfigFromParams();
  assert(c.currentPresetIdx == 2);
}
