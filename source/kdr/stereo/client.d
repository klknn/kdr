/**
 * StereoClient: Dplug audio effect client for kdr-stereo.
 *
 * Bridges host parameters, StereoEngine (Waves S1 + PS22 + Haas + Focus),
 * persisted factory presets, and StereoGUI.
 *
 * Copyright: kdr 2026.
 * License: Boost License 1.0.
 */
module kdr.stereo.client;

import dplug.core : mallocNew, makeVec, Vec;
import dplug.client : Client, IGraphics, LegalIO, Parameter, PluginInfo, TimeInfo;
import dplug.client.params : BoolParameter, FloatParameter, IntegerParameter;

import kdr.stereo.params;
import kdr.stereo.presets : StereoConfig, loadStereoPreset;
import kdr.stereo.dsp : StereoEngine;
import kdr.stereo.gui : StereoGUI;

class StereoClient : Client {
public:
  nothrow @nogc:

  StereoEngine engine;
  StereoConfig cachedCfg;
  int currentPresetIdx = 0;

  this() {
    super();
    engine.init(48000.0);
  }

  override PluginInfo buildPluginInfo() {
    PluginInfo info;
    info.vendorName = "kdr";
    info.vendorUniqueID = "KDR_";
    info.pluginName = "kdr-stereo";
    info.pluginUniqueID = "krst";
    info.isSynth = false;
    info.hasGUI = true;
    info.receivesMIDI = false;
    return info;
  }

  override Parameter[] buildParameters() {
    return buildStereoParameters();
  }

  override LegalIO[] buildLegalIO() {
    auto io = makeVec!LegalIO();
    io.pushBack(LegalIO(1, 2)); // Mono-to-Stereo (Waves PS22 / Haas signature!)
    io.pushBack(LegalIO(2, 2)); // Stereo-to-Stereo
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
    if (frames <= 0 || outputs.length < 2) return;
    syncConfigFromParams();

    const(float)* inL = (inputs.length >= 1) ? inputs[0] : outputs[0];
    const(float)* inR = (inputs.length >= 2) ? inputs[1] : inL;
    engine.processBlock(inL, inR, outputs[0], outputs[1], frames, cachedCfg);
  }

  override IGraphics createGraphics() {
    return mallocNew!StereoGUI(this, params());
  }

  void syncConfigFromParams() {
    Parameter[] ps = params();
    if (ps.length < TOTAL_STEREO_PARAMS) return;

    cachedCfg.imagerEnabled = readBool(ps[StereoParam.imagerEnabled]);
    cachedCfg.widthPct      = readFloat(ps[StereoParam.widthPct]);
    cachedCfg.asymDeg       = readFloat(ps[StereoParam.asymDeg]);
    cachedCfg.rotDeg        = readFloat(ps[StereoParam.rotDeg]);
    cachedCfg.shufflerAmt   = readFloat(ps[StereoParam.shufflerAmt]);
    cachedCfg.shufflerHz    = readFloat(ps[StereoParam.shufflerHz]);
    cachedCfg.swapLR        = readBool(ps[StereoParam.swapLR]);
    cachedCfg.invL          = readBool(ps[StereoParam.invL]);
    cachedCfg.invR          = readBool(ps[StereoParam.invR]);

    cachedCfg.spreadEnabled = readBool(ps[StereoParam.spreadEnabled]);
    cachedCfg.spreadAmt     = readFloat(ps[StereoParam.spreadAmt]);
    cachedCfg.spreadLowHz   = readFloat(ps[StereoParam.spreadLowHz]);
    cachedCfg.spreadHighHz  = readFloat(ps[StereoParam.spreadHighHz]);
    cachedCfg.spreadBands   = readInt(ps[StereoParam.spreadBands]);
    cachedCfg.spreadTilt    = readFloat(ps[StereoParam.spreadTilt]);

    cachedCfg.haasEnabled   = readBool(ps[StereoParam.haasEnabled]);
    cachedCfg.haasMs        = readFloat(ps[StereoParam.haasMs]);
    cachedCfg.haasMix       = readFloat(ps[StereoParam.haasMix]);
    cachedCfg.haasLowCutHz  = readFloat(ps[StereoParam.haasLowCutHz]);
    cachedCfg.haasHighCutHz = readFloat(ps[StereoParam.haasHighCutHz]);
    cachedCfg.haasModPct    = readFloat(ps[StereoParam.haasModPct]);

    cachedCfg.focusEnabled  = readBool(ps[StereoParam.focusEnabled]);
    cachedCfg.monoFreqHz    = readFloat(ps[StereoParam.monoFreqHz]);
    cachedCfg.monoAmount    = readFloat(ps[StereoParam.monoAmount]);
    cachedCfg.balancePct    = readFloat(ps[StereoParam.balancePct]);
    cachedCfg.midGainDb     = readFloat(ps[StereoParam.midGainDb]);
    cachedCfg.sideGainDb    = readFloat(ps[StereoParam.sideGainDb]);

    cachedCfg.monitorMode   = cast(StereoMonitor) readInt(ps[StereoParam.monitorMode]);
    cachedCfg.mixPct        = readFloat(ps[StereoParam.mixPct]);
    cachedCfg.outGainDb     = readFloat(ps[StereoParam.outGainDb]);
    cachedCfg.bypass        = readBool(ps[StereoParam.bypass]);
    currentPresetIdx        = readInt(ps[StereoParam.presetIndex]);
  }

  void applyFactoryPreset(int presetIdx) {
    if (presetIdx < 0) presetIdx = NUM_STEREO_PRESETS - 1;
    if (presetIdx >= NUM_STEREO_PRESETS) presetIdx = 0;

    StereoConfig cfg;
    loadStereoPreset(presetIdx, cfg);
    Parameter[] ps = params();
    if (ps.length < TOTAL_STEREO_PARAMS) return;

    writeBool(ps[StereoParam.imagerEnabled], cfg.imagerEnabled);
    writeFloat(ps[StereoParam.widthPct], cfg.widthPct);
    writeFloat(ps[StereoParam.asymDeg], cfg.asymDeg);
    writeFloat(ps[StereoParam.rotDeg], cfg.rotDeg);
    writeFloat(ps[StereoParam.shufflerAmt], cfg.shufflerAmt);
    writeFloat(ps[StereoParam.shufflerHz], cfg.shufflerHz);
    writeBool(ps[StereoParam.swapLR], cfg.swapLR);
    writeBool(ps[StereoParam.invL], cfg.invL);
    writeBool(ps[StereoParam.invR], cfg.invR);

    writeBool(ps[StereoParam.spreadEnabled], cfg.spreadEnabled);
    writeFloat(ps[StereoParam.spreadAmt], cfg.spreadAmt);
    writeFloat(ps[StereoParam.spreadLowHz], cfg.spreadLowHz);
    writeFloat(ps[StereoParam.spreadHighHz], cfg.spreadHighHz);
    writeInt(ps[StereoParam.spreadBands], cfg.spreadBands);
    writeFloat(ps[StereoParam.spreadTilt], cfg.spreadTilt);

    writeBool(ps[StereoParam.haasEnabled], cfg.haasEnabled);
    writeFloat(ps[StereoParam.haasMs], cfg.haasMs);
    writeFloat(ps[StereoParam.haasMix], cfg.haasMix);
    writeFloat(ps[StereoParam.haasLowCutHz], cfg.haasLowCutHz);
    writeFloat(ps[StereoParam.haasHighCutHz], cfg.haasHighCutHz);
    writeFloat(ps[StereoParam.haasModPct], cfg.haasModPct);

    writeBool(ps[StereoParam.focusEnabled], cfg.focusEnabled);
    writeFloat(ps[StereoParam.monoFreqHz], cfg.monoFreqHz);
    writeFloat(ps[StereoParam.monoAmount], cfg.monoAmount);
    writeFloat(ps[StereoParam.balancePct], cfg.balancePct);
    writeFloat(ps[StereoParam.midGainDb], cfg.midGainDb);
    writeFloat(ps[StereoParam.sideGainDb], cfg.sideGainDb);

    writeInt(ps[StereoParam.monitorMode], cast(int) cfg.monitorMode);
    writeFloat(ps[StereoParam.mixPct], cfg.mixPct);
    writeFloat(ps[StereoParam.outGainDb], cfg.outGainDb);
    writeBool(ps[StereoParam.bypass], cfg.bypass);
    writeInt(ps[StereoParam.presetIndex], presetIdx);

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

/// Regression test: preset selection + parameter tweak must persist across DAW state reload.
unittest {
  import core.stdc.stdlib : free;
  import std.math : fabs;

  auto c1 = new StereoClient();
  c1.reset(48000.0, 256, 2, 2);
  c1.applyFactoryPreset(2); // "Haas Guitar Double"
  assert(c1.currentPresetIdx == 2);
  assert(c1.cachedCfg.haasEnabled);

  auto pW = cast(FloatParameter) c1.params()[StereoParam.widthPct];
  pW.setFromHost(pW.toNormalized(165.0f));
  c1.syncConfigFromParams();

  ubyte[] chunk = c1.presetBank().getStateChunkFromCurrentState();
  scope(exit) free(chunk.ptr);

  auto c2 = new StereoClient();
  c2.reset(48000.0, 256, 2, 2);
  c2.presetBank().loadStateChunk(chunk);
  c2.syncConfigFromParams();

  assert(c2.currentPresetIdx == 2);
  assert(c2.cachedCfg.haasEnabled);
  assert(fabs(c2.cachedCfg.widthPct - 165.0f) < 0.2f);
}
