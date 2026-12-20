/**
 * ScopeClient: Dplug plugin client for kdr-scope (All-in-One Audio Metering & Analysis Suite).
 *
 * Zero-latency bit-exact pass-through metering plugin.
 * 100% @nogc nothrow.
 *
 * Copyright: kdr 2026.
 * License: Boost License 1.0.
 */
module kdr.scope_.client;

import dplug.core : mallocNew, makeVec;
import dplug.client : Client, PluginInfo, LegalIO, Parameter, BoolParameter, FloatParameter,
  IntegerParameter, TimeInfo, IGraphics, Preset;

import kdr.scope_.params;
import kdr.scope_.dsp : ScopeEngine;
import kdr.scope_.gui : ScopeGUI;

class ScopeClient : Client {
public:
  nothrow @nogc:

  ScopeEngine engine;
  int currentPresetIdx = 0;

  this() {
    super();
    engine.reset(48000.0f);
  }

  override PluginInfo buildPluginInfo() {
    PluginInfo info;
    info.vendorName = "kdr";
    info.pluginName = "kdr-scope";
    info.hasGUI = true;
    info.isSynth = false;
    info.receivesMIDI = false;
    return info;
  }

  override Parameter[] buildParameters() {
    return buildScopeParameters();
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

  override void reset(double sampleRate, int maxFrames, int numInputs, int numOutputs) nothrow @nogc {
    engine.reset(cast(float) sampleRate);
  }

  override void processAudio(const(float*)[] inputs, float*[] outputs, int frames, TimeInfo info) nothrow @nogc {
    if (frames <= 0 || inputs.length == 0 || outputs.length == 0) return;

    auto pSpeed  = cast(IntegerParameter) param(ScopeParam.fftSpeed);
    auto pFreeze = cast(BoolParameter)    param(ScopeParam.freeze);
    auto pCeil   = cast(FloatParameter)   param(ScopeParam.truePeakCeil);
    if (pSpeed !is null)  engine.viz.fftSpeed   = pSpeed.valueAtomic();
    if (pFreeze !is null) engine.frozen         = pFreeze.valueAtomic();
    if (pCeil !is null)   engine.truePeakCeilDb = pCeil.valueAtomic();

    const(float)* inL = inputs[0];
    const(float)* inR = (inputs.length > 1) ? inputs[1] : inputs[0];
    float* outL = outputs[0];
    float* outR = (outputs.length > 1) ? outputs[1] : outputs[0];

    engine.processBlock(inL, inR, outL, outR, frames);
  }

  override IGraphics createGraphics() {
    return mallocNew!ScopeGUI(this, params());
  }

  void applyFactoryPreset(int idx) nothrow @nogc {
    if (idx < 0) idx = 0;
    if (idx >= cast(int) scopePresets.length) idx = cast(int) scopePresets.length - 1;
    currentPresetIdx = idx;
    const auto p = scopePresets[idx];
    if (auto fp = cast(FloatParameter) param(ScopeParam.targetLufs))
      fp.setFromHost(fp.toNormalized(p.targetLufs));
    if (auto fp = cast(FloatParameter) param(ScopeParam.truePeakCeil))
      fp.setFromHost(fp.toNormalized(p.truePeakCeil));
    if (auto ip = cast(IntegerParameter) param(ScopeParam.fftSpeed))
      ip.setFromHost(cast(double) p.fftSpeed / 2.0);
    if (auto bp = cast(BoolParameter) param(ScopeParam.peakHold))
      bp.setFromHost(p.peakHold ? 1.0 : 0.0);
  }
}

unittest {
  import dplug.core.nogc : destroyFree;

  auto c = mallocNew!ScopeClient();
  scope(exit) destroyFree(c);
  c.reset(48000.0, 256, 2, 2);

  float[256] inL = 0.25f, inR = -0.25f, outL = 0.0f, outR = 0.0f;
  const(float)*[2] ins = [inL.ptr, inR.ptr];
  float*[2] outs = [outL.ptr, outR.ptr];
  TimeInfo ti;
  c.processAudio(ins[], outs[], 256, ti);
  assert(outL[0] == 0.25f && outR[0] == -0.25f);
}
