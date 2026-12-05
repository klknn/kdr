/**
 * FetClient: Dplug audio effect client for kdr-fet1176.
 *
 * Bridges host parameters, FetEngine, persisted factory presets, and FetGUI.
 *
 * Copyright: kdr 2026.
 * License: Boost License 1.0.
 */
module kdr.fet1176.client;

import dplug.core : mallocNew, makeVec, Vec;
import dplug.client : Client, IGraphics, LegalIO, Parameter, PluginInfo, TimeInfo;
import dplug.client.params : BoolParameter, FloatParameter, IntegerParameter;

import kdr.fet1176.params;
import kdr.fet1176.presets : FetConfig, loadFetPreset;
import kdr.fet1176.dsp : FetEngine;
import kdr.fet1176.gui : FetGUI;

class FetClient : Client {
public:
  nothrow @nogc:

  FetEngine engine;
  FetConfig cachedCfg;
  int currentPresetIdx = 0;

  this() {
    super();
    engine.init(48000.0);
  }

  override PluginInfo buildPluginInfo() {
    PluginInfo info;
    info.vendorName = "kdr";
    info.vendorUniqueID = "KDR_";
    info.pluginName = "kdr-fet1176";
    info.pluginUniqueID = "kr76";
    info.isSynth = false;
    info.hasGUI = true;
    info.receivesMIDI = false;
    return info;
  }

  override Parameter[] buildParameters() {
    return buildFetParameters();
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
    if (frames <= 0 || outputs.length < 1) return;
    syncConfigFromParams();

    const(float)* inL = (inputs.length >= 1) ? inputs[0] : outputs[0];
    const(float)* inR = (inputs.length >= 2) ? inputs[1] : inL;
    float* outL = outputs[0];
    float* outR = (outputs.length >= 2) ? outputs[1] : outputs[0];
    engine.processBlock(inL, inR, outL, outR, frames, cachedCfg);
  }

  override IGraphics createGraphics() {
    return mallocNew!FetGUI(this, params());
  }

  void syncConfigFromParams() {
    Parameter[] ps = params();
    if (ps.length < TOTAL_FET_PARAMS) return;

    cachedCfg.inputDb     = readFloat(ps[FetParam.inputDb]);
    cachedCfg.outputDb    = readFloat(ps[FetParam.outputDb]);
    cachedCfg.attackPct   = readFloat(ps[FetParam.attackPct]);
    cachedCfg.releasePct  = readFloat(ps[FetParam.releasePct]);
    cachedCfg.ratioMode   = cast(FetRatioMode) readInt(ps[FetParam.ratioMode]);
    cachedCfg.circuitMode = cast(FetCircuitMode) readInt(ps[FetParam.circuitMode]);
    cachedCfg.scHpfHz     = readFloat(ps[FetParam.scHpfHz]);
    cachedCfg.drivePct    = readFloat(ps[FetParam.drivePct]);
    cachedCfg.stereoLink  = readFloat(ps[FetParam.stereoLink]);
    cachedCfg.mixPct      = readFloat(ps[FetParam.mixPct]);
    cachedCfg.vuMode      = cast(FetVuMode) readInt(ps[FetParam.vuMode]);
    cachedCfg.oversample  = cast(FetOversample) readInt(ps[FetParam.oversample]);
    cachedCfg.autoMakeup  = readBool(ps[FetParam.autoMakeup]);
    cachedCfg.bypass      = readBool(ps[FetParam.bypass]);
    cachedCfg.upwardPct   = readFloat(ps[FetParam.upwardPct]);
    cachedCfg.multiband   = readBool(ps[FetParam.multiband]);
    cachedCfg.loXoverHz   = readFloat(ps[FetParam.loXoverHz]);
    cachedCfg.hiXoverHz   = readFloat(ps[FetParam.hiXoverHz]);
    cachedCfg.lowTrimDb   = readFloat(ps[FetParam.lowTrimDb]);
    cachedCfg.highTrimDb  = readFloat(ps[FetParam.highTrimDb]);
    cachedCfg.faceMode    = cast(FetFaceMode) readInt(ps[FetParam.faceMode]);
    currentPresetIdx      = readInt(ps[FetParam.presetIndex]);
  }

  void applyFactoryPreset(int presetIdx) {
    if (presetIdx < 0) presetIdx = NUM_FET_PRESETS - 1;
    if (presetIdx >= NUM_FET_PRESETS) presetIdx = 0;

    FetConfig cfg;
    loadFetPreset(presetIdx, cfg);
    Parameter[] ps = params();
    if (ps.length < TOTAL_FET_PARAMS) return;

    writeFloat(ps[FetParam.inputDb], cfg.inputDb);
    writeFloat(ps[FetParam.outputDb], cfg.outputDb);
    writeFloat(ps[FetParam.attackPct], cfg.attackPct);
    writeFloat(ps[FetParam.releasePct], cfg.releasePct);
    writeInt(ps[FetParam.ratioMode], cast(int) cfg.ratioMode);
    writeInt(ps[FetParam.circuitMode], cast(int) cfg.circuitMode);
    writeFloat(ps[FetParam.scHpfHz], cfg.scHpfHz);
    writeFloat(ps[FetParam.drivePct], cfg.drivePct);
    writeFloat(ps[FetParam.stereoLink], cfg.stereoLink);
    writeFloat(ps[FetParam.mixPct], cfg.mixPct);
    writeInt(ps[FetParam.vuMode], cast(int) cfg.vuMode);
    writeInt(ps[FetParam.oversample], cast(int) cfg.oversample);
    writeBool(ps[FetParam.autoMakeup], cfg.autoMakeup);
    writeBool(ps[FetParam.bypass], cfg.bypass);
    writeFloat(ps[FetParam.upwardPct], cfg.upwardPct);
    writeBool(ps[FetParam.multiband], cfg.multiband);
    writeFloat(ps[FetParam.loXoverHz], cfg.loXoverHz);
    writeFloat(ps[FetParam.hiXoverHz], cfg.hiXoverHz);
    writeFloat(ps[FetParam.lowTrimDb], cfg.lowTrimDb);
    writeFloat(ps[FetParam.highTrimDb], cfg.highTrimDb);
    writeInt(ps[FetParam.faceMode], cast(int) cfg.faceMode);
    writeInt(ps[FetParam.presetIndex], presetIdx);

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

  auto c1 = new FetClient();
  c1.reset(48000.0, 256, 2, 2);
  c1.applyFactoryPreset(2); // "Drum Room ALL-IN"
  assert(c1.currentPresetIdx == 2);
  assert(c1.cachedCfg.ratioMode == FetRatioMode.all);

  auto pIn = cast(FloatParameter) c1.params()[FetParam.inputDb];
  pIn.setFromHost(pIn.toNormalized(16.5f));
  c1.syncConfigFromParams();

  ubyte[] chunk = c1.presetBank().getStateChunkFromCurrentState();
  scope(exit) free(chunk.ptr);

  auto c2 = new FetClient();
  c2.reset(48000.0, 256, 2, 2);
  c2.presetBank().loadStateChunk(chunk);
  c2.syncConfigFromParams();

  assert(c2.currentPresetIdx == 2);
  assert(c2.cachedCfg.ratioMode == FetRatioMode.all);
  assert(fabs(c2.cachedCfg.inputDb - 16.5f) < 0.2f);
}
