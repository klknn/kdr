/**
 * EqClient: Dplug audio effect client for kdr-eq.
 *
 * Bridges host parameters, audio processing (`EqEngine`), Undo/Redo stack,
 * A/B state comparison, Factory Presets, EQ Sketch commit, and `EqGUI`.
 *
 * Copyright: kdr 2026.
 * License: Boost License 1.0.
 */
module kdr.eq.client;

import dplug.core : mallocNew, makeVec, Vec;
import dplug.client : Client, IGraphics, LegalIO, Parameter, PluginInfo, TimeInfo;
import dplug.client.params : BoolParameter, EnumParameter, FloatParameter, IntegerParameter;

import kdr.eq.params;
import kdr.eq.dsp : EqEngine, EqBandConfig, EqGlobalConfig, SketchPoint, fitSketchToBands;
import kdr.eq.presets : NUM_EQ_PRESETS, loadFactoryPreset;
import kdr.eq.gui : EqGUI;

enum int UNDO_STACK_SIZE = 32;

struct EqStateSnapshot {
  EqGlobalConfig globalCfg;
  EqBandConfig[MAX_BANDS] bands;
}

class EqClient : Client {
public:
  nothrow @nogc:

  EqEngine engine;
  EqGlobalConfig cachedGlobal;
  EqBandConfig[MAX_BANDS] cachedBands;

  int currentPresetIdx = 0;
  bool isSlotB = false;
  EqStateSnapshot slotA;
  EqStateSnapshot slotB;
  bool abInitialized = false;

  // Lightweight @nogc Undo/Redo ring stack
  EqStateSnapshot[UNDO_STACK_SIZE] undoStack;
  int undoHead = 0;
  int undoCount = 0;
  int redoCount = 0;

  this() {
    super();
    engine.init(48000.0);
  }

  override PluginInfo buildPluginInfo() {
    PluginInfo info;
    info.vendorName = "kdr";
    info.vendorUniqueID = "KDR_";
    info.pluginName = "kdr-eq";
    info.pluginUniqueID = "kreq";
    info.isSynth = false;
    info.hasGUI = true;
    info.receivesMIDI = false;
    return info;
  }

  override Parameter[] buildParameters() {
    return buildEqParameters();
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
    syncConfigsFromParams();
  }

  override void processAudio(
      const(float*)[] inputs,
      float*[] outputs,
      int frames,
      TimeInfo info) {
    if (frames <= 0 || outputs.length == 0) return;

    syncConfigsFromParams();

    const(float)* inL = (inputs.length >= 1) ? inputs[0] : outputs[0];
    const(float)* inR = (inputs.length >= 2) ? inputs[1] : inL;
    float* outL = outputs[0];
    float* outR = (outputs.length >= 2) ? outputs[1] : outL;

    if (outputs.length == 1) {
      // Mono fallback using scratch buffer
      float[512] tmpR = 0.0f;
      int offset = 0;
      while (offset < frames) {
        int chunk = frames - offset;
        if (chunk > 512) chunk = 512;
        engine.processBlock(inL + offset, inL + offset, outL + offset, tmpR.ptr,
          chunk, cachedGlobal, cachedBands);
        offset += chunk;
      }
      return;
    }

    engine.processBlock(inL, inR, outL, outR, frames, cachedGlobal, cachedBands);
  }

  override IGraphics createGraphics() {
    return mallocNew!EqGUI(this, params());
  }

  // ===========================================================================
  // Parameter <-> Config Sync
  // ===========================================================================

  void syncConfigsFromParams() {
    Parameter[] ps = params();
    if (ps.length < TOTAL_EQ_PARAMS) return;

    cachedGlobal.outputGainDb = readFloat(ps[GlobalParam.outputGain]);
    cachedGlobal.outputPan = readFloat(ps[GlobalParam.outputPan]);
    cachedGlobal.gainScalePct = readFloat(ps[GlobalParam.gainScale]);
    cachedGlobal.phaseInvert = readBool(ps[GlobalParam.phaseInvert]);
    cachedGlobal.bypass = readBool(ps[GlobalParam.bypass]);
    cachedGlobal.autoGain = readBool(ps[GlobalParam.autoGain]);
    cachedGlobal.characterMode = cast(CharacterMode) readInt(ps[GlobalParam.characterMode]);
    cachedGlobal.processMode = cast(ProcessMode) readInt(ps[GlobalParam.processMode]);
    cachedGlobal.analyzerMode = cast(AnalyzerMode) readInt(ps[GlobalParam.analyzerMode]);
    cachedGlobal.analyzerTilt = cast(AnalyzerTilt) readInt(ps[GlobalParam.analyzerTilt]);
    cachedGlobal.analyzerFreeze = readBool(ps[GlobalParam.analyzerFreeze]);
    cachedGlobal.displayRange = cast(DisplayRange) readInt(ps[GlobalParam.displayRange]);
    cachedGlobal.showPiano = readBool(ps[GlobalParam.showPiano]);
    cachedGlobal.spectralTilt = readBool(ps[GlobalParam.spectralTilt]);
    currentPresetIdx = readInt(ps[EQ_PRESET_PARAM_IDX]);

    foreach (b; 0 .. MAX_BANDS) {
      cachedBands[b].used = readBool(ps[bandParamIdx(b, BandParam.used)]);
      cachedBands[b].enabled = readBool(ps[bandParamIdx(b, BandParam.enabled)]);
      cachedBands[b].freq = readFloat(ps[bandParamIdx(b, BandParam.freq)]);
      cachedBands[b].gainDb = readFloat(ps[bandParamIdx(b, BandParam.gain)]);
      cachedBands[b].q = readFloat(ps[bandParamIdx(b, BandParam.q)]);
      cachedBands[b].shape = cast(FilterShape) readInt(ps[bandParamIdx(b, BandParam.shape)]);
      cachedBands[b].slope = cast(FilterSlope) readInt(ps[bandParamIdx(b, BandParam.slope)]);
      cachedBands[b].stereo = cast(StereoPlacement) readInt(ps[bandParamIdx(b, BandParam.stereo)]);
      cachedBands[b].dynRangeDb = readFloat(ps[bandParamIdx(b, BandParam.dynRange)]);
      cachedBands[b].dynThreshDb = readFloat(ps[bandParamIdx(b, BandParam.dynThreshold)]);
      cachedBands[b].dynAutoThresh = readBool(ps[bandParamIdx(b, BandParam.dynAutoThresh)]);
      cachedBands[b].dynAttackMs = readFloat(ps[bandParamIdx(b, BandParam.dynAttack)]);
      cachedBands[b].dynReleaseMs = readFloat(ps[bandParamIdx(b, BandParam.dynRelease)]);
      cachedBands[b].spectralMode = readBool(ps[bandParamIdx(b, BandParam.spectralMode)]);
      cachedBands[b].spectralDensity = readFloat(ps[bandParamIdx(b, BandParam.spectralDensity)]);
      cachedBands[b].depthPct = readFloat(ps[bandParamIdx(b, BandParam.depth)]);
    }
  }

  /// Write a full snapshot back into Dplug parameters.
  void applySnapshot(ref const EqStateSnapshot snap) {
    Parameter[] ps = params();
    if (ps.length < TOTAL_EQ_PARAMS) return;

    writeFloat(ps[GlobalParam.outputGain], snap.globalCfg.outputGainDb);
    writeFloat(ps[GlobalParam.outputPan], snap.globalCfg.outputPan);
    writeFloat(ps[GlobalParam.gainScale], snap.globalCfg.gainScalePct);
    writeBool(ps[GlobalParam.phaseInvert], snap.globalCfg.phaseInvert);
    writeBool(ps[GlobalParam.bypass], snap.globalCfg.bypass);
    writeBool(ps[GlobalParam.autoGain], snap.globalCfg.autoGain);
    writeInt(ps[GlobalParam.characterMode], cast(int) snap.globalCfg.characterMode);
    writeInt(ps[GlobalParam.processMode], cast(int) snap.globalCfg.processMode);
    writeInt(ps[GlobalParam.analyzerMode], cast(int) snap.globalCfg.analyzerMode);
    writeInt(ps[GlobalParam.analyzerTilt], cast(int) snap.globalCfg.analyzerTilt);
    writeBool(ps[GlobalParam.analyzerFreeze], snap.globalCfg.analyzerFreeze);
    writeInt(ps[GlobalParam.displayRange], cast(int) snap.globalCfg.displayRange);
    writeBool(ps[GlobalParam.showPiano], snap.globalCfg.showPiano);
    writeBool(ps[GlobalParam.spectralTilt], snap.globalCfg.spectralTilt);

    foreach (b; 0 .. MAX_BANDS) {
      writeBandConfig(b, snap.bands[b]);
    }
    syncConfigsFromParams();
  }

  void writeBandConfig(int b, ref const EqBandConfig cfg) {
    if (b < 0 || b >= MAX_BANDS) return;
    Parameter[] ps = params();
    if (ps.length < TOTAL_EQ_PARAMS) return;

    writeBool(ps[bandParamIdx(b, BandParam.used)], cfg.used);
    writeBool(ps[bandParamIdx(b, BandParam.enabled)], cfg.enabled);
    writeFloat(ps[bandParamIdx(b, BandParam.freq)], cfg.freq);
    writeFloat(ps[bandParamIdx(b, BandParam.gain)], cfg.gainDb);
    writeFloat(ps[bandParamIdx(b, BandParam.q)], cfg.q);
    writeInt(ps[bandParamIdx(b, BandParam.shape)], cast(int) cfg.shape);
    writeInt(ps[bandParamIdx(b, BandParam.slope)], cast(int) cfg.slope);
    writeInt(ps[bandParamIdx(b, BandParam.stereo)], cast(int) cfg.stereo);
    writeFloat(ps[bandParamIdx(b, BandParam.dynRange)], cfg.dynRangeDb);
    writeFloat(ps[bandParamIdx(b, BandParam.dynThreshold)], cfg.dynThreshDb);
    writeBool(ps[bandParamIdx(b, BandParam.dynAutoThresh)], cfg.dynAutoThresh);
    writeFloat(ps[bandParamIdx(b, BandParam.dynAttack)], cfg.dynAttackMs);
    writeFloat(ps[bandParamIdx(b, BandParam.dynRelease)], cfg.dynReleaseMs);
    writeBool(ps[bandParamIdx(b, BandParam.spectralMode)], cfg.spectralMode);
    writeFloat(ps[bandParamIdx(b, BandParam.spectralDensity)], cfg.spectralDensity);
    writeFloat(ps[bandParamIdx(b, BandParam.depth)], cfg.depthPct);
  }

  // ===========================================================================
  // High-Level Band & Workflow Operations (Called by GUI & Tests)
  // ===========================================================================

  /// Find first unused band slot, initialize it with smart Pro-Q shape defaults,
  /// and return its index (or -1 if all 24 bands are in use).
  int createBandAt(float freqHz, float gainDb) {
    syncConfigsFromParams();
    int slot = -1;
    foreach (b; 0 .. MAX_BANDS) {
      if (!cachedBands[b].used) {
        slot = b;
        break;
      }
    }
    if (slot < 0) return -1;

    pushUndoSnapshot();

    EqBandConfig cfg;
    cfg.used = true;
    cfg.enabled = true;
    cfg.freq = clampF(freqHz, MIN_FREQ_HZ, MAX_FREQ_HZ);
    cfg.gainDb = clampF(gainDb, MIN_GAIN_DB, MAX_GAIN_DB);
    cfg.q = 1.0f;
    cfg.slope = FilterSlope.s12;
    cfg.stereo = StereoPlacement.stereo;

    // Pro-Q smart edge shape selection!
    if (freqHz < 38.0f) {
      cfg.shape = FilterShape.lowCut;
      cfg.slope = FilterSlope.s18;
      cfg.q = 0.71f;
      cfg.gainDb = 0.0f;
    } else if (freqHz < 95.0f && (gainDb > -12.0f && gainDb < 12.0f)) {
      cfg.shape = FilterShape.lowShelf;
      cfg.q = 0.75f;
    } else if (freqHz > 16000.0f) {
      cfg.shape = FilterShape.highCut;
      cfg.slope = FilterSlope.s18;
      cfg.q = 0.71f;
      cfg.gainDb = 0.0f;
    } else if (freqHz > 9500.0f && (gainDb > -12.0f && gainDb < 12.0f)) {
      cfg.shape = FilterShape.highShelf;
      cfg.q = 0.75f;
    } else {
      cfg.shape = FilterShape.bell;
    }

    writeBandConfig(slot, cfg);
    syncConfigsFromParams();
    return slot;
  }

  /// Delete a band slot and clear its filter state.
  void deleteBand(int b) {
    if (b < 0 || b >= MAX_BANDS) return;
    pushUndoSnapshot();
    EqBandConfig blank;
    blank.used = false;
    writeBandConfig(b, blank);
    engine.bands[b].reset();
    if (engine.soloBandIndex == b) engine.soloBandIndex = -1;
    syncConfigsFromParams();
  }

  /// Apply a curated factory preset (0..NUM_EQ_PRESETS-1).
  void applyFactoryPreset(int presetIdx) {
    if (presetIdx < 0) presetIdx = NUM_EQ_PRESETS - 1;
    if (presetIdx >= NUM_EQ_PRESETS) presetIdx = 0;
    pushUndoSnapshot();
    currentPresetIdx = presetIdx;
    Parameter[] ps = params();
    if (ps.length > EQ_PRESET_PARAM_IDX) {
      writeInt(ps[EQ_PRESET_PARAM_IDX], presetIdx);
    }
    EqStateSnapshot snap;
    loadFactoryPreset(presetIdx, snap.globalCfg, snap.bands);
    applySnapshot(snap);
    engine.soloBandIndex = -1;
  }

  /// Commit a Pro-Q 4 EQ Sketch stroke by fitting curves into available band slots.
  /// Returns the index of the first created band, or -1 if none fit.
  int commitSketch(scope const SketchPoint[] points) {
    if (points.length < 2) return -1;
    syncConfigsFromParams();

    EqBandConfig[MAX_BANDS] fitted;
    const int nFit = fitSketchToBands(points, fitted, 6);
    if (nFit <= 0) return -1;

    pushUndoSnapshot();
    int firstCreated = -1;
    foreach (k; 0 .. nFit) {
      int slot = -1;
      foreach (b; 0 .. MAX_BANDS) {
        if (!cachedBands[b].used) {
          slot = b;
          break;
        }
      }
      if (slot < 0) break;
      writeBandConfig(slot, fitted[k]);
      cachedBands[slot] = fitted[k];
      if (firstCreated < 0) firstCreated = slot;
    }
    syncConfigsFromParams();
    return firstCreated;
  }

  // ===========================================================================
  // Undo / Redo & A/B Comparison
  // ===========================================================================

  EqStateSnapshot captureSnapshot() {
    syncConfigsFromParams();
    EqStateSnapshot s;
    s.globalCfg = cachedGlobal;
    s.bands = cachedBands;
    return s;
  }

  void pushUndoSnapshot() {
    undoStack[undoHead] = captureSnapshot();
    undoHead = (undoHead + 1) % UNDO_STACK_SIZE;
    if (undoCount < UNDO_STACK_SIZE - 1) undoCount++;
    redoCount = 0;
  }

  bool canUndo() const { return undoCount > 0; }
  bool canRedo() const { return redoCount > 0; }

  void undo() {
    if (!canUndo()) return;
    // Save current state at undoHead for redo
    undoStack[undoHead] = captureSnapshot();
    undoHead = (undoHead - 1 + UNDO_STACK_SIZE) % UNDO_STACK_SIZE;
    undoCount--;
    redoCount++;
    applySnapshot(undoStack[undoHead]);
  }

  void redo() {
    if (!canRedo()) return;
    undoHead = (undoHead + 1) % UNDO_STACK_SIZE;
    undoCount++;
    redoCount--;
    applySnapshot(undoStack[undoHead]);
  }

  void toggleAB() {
    if (!abInitialized) {
      slotA = captureSnapshot();
      slotB = slotA;
      abInitialized = true;
    }
    if (!isSlotB) {
      slotA = captureSnapshot();
      isSlotB = true;
      applySnapshot(slotB);
    } else {
      slotB = captureSnapshot();
      isSlotB = false;
      applySnapshot(slotA);
    }
  }

  void copyAB() {
    auto cur = captureSnapshot();
    slotA = cur;
    slotB = cur;
    abInitialized = true;
  }

  void setBandSolo(int bandIdx) {
    if (bandIdx >= 0 && bandIdx < MAX_BANDS && cachedBands[bandIdx].used) {
      engine.soloBandIndex = bandIdx;
    } else {
      engine.soloBandIndex = -1;
    }
  }

  // ===========================================================================
  // Safe Parameter Read/Write Helpers
  // ===========================================================================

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
    if (auto fp = cast(FloatParameter) p) {
      fp.setFromHost(fp.toNormalized(v));
    }
  }

  private static void writeBool(Parameter p, bool v) {
    if (auto bp = cast(BoolParameter) p) {
      bp.setFromHost(v ? 1.0 : 0.0);
    }
  }

  private static void writeInt(Parameter p, int v) {
    if (auto ip = cast(IntegerParameter) p) {
      const int mn = ip.minValue();
      const int mx = ip.maxValue();
      const double norm = (mx > mn) ? cast(double)(v - mn) / cast(double)(mx - mn) : 0.0;
      ip.setFromHost(norm);
    }
  }

  private static float clampF(float v, float lo, float hi) {
    if (v < lo) return lo;
    if (v > hi) return hi;
    return v;
  }
}

/// Regression test: selecting a preset, tweaking a parameter, saving DAW state chunk
/// (as REAPER does on project/plugin close), and reloading into a fresh client must
/// preserve both the selected preset index and the tweaked parameter values.
unittest {
  import core.stdc.stdlib : free;
  import std.math : fabs;

  auto client1 = new EqClient();
  client1.reset(48000.0, 256, 2, 2);

  // 1. Select Factory Preset #2 ("Master Glue & Silk Air")
  client1.applyFactoryPreset(2);
  assert(client1.currentPresetIdx == 2);

  // 2. Tweak Band 2 gain after selecting the preset
  auto band2 = client1.cachedBands[2];
  band2.gainDb = 4.5f;
  client1.writeBandConfig(2, band2);
  client1.syncConfigsFromParams();

  // 3. Serialize state chunk (REAPER close/save) and restore into a brand-new EqClient (REAPER reopen)
  ubyte[] chunk = client1.presetBank().getStateChunkFromCurrentState();
  scope(exit) free(chunk.ptr);

  auto client2 = new EqClient();
  client2.reset(48000.0, 256, 2, 2);
  client2.presetBank().loadStateChunk(chunk);
  client2.syncConfigsFromParams();

  assert(client2.currentPresetIdx == 2,
    "Regression: preset index reset to default after DAW state save/reload");
  assert(fabs(client2.cachedBands[2].gainDb - 4.5f) < 0.05f,
    "Tweaked band gain must be preserved after DAW state save/reload");
}
