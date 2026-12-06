/**
 * HarmonizerClient: Dplug audio effect client for kdr-harmonizer.
 *
 * Bridges host parameters, HarmonizerDSP (3-octave resonant comb bank + spectral sweetening),
 * MIDI note tracking, curated factory presets, and HarmonizerGUI.
 *
 * Copyright: kdr 2026.
 * License: Boost License 1.0.
 */
module kdr.harmonizer.client;

import dplug.client : Client, IGraphics, LegalIO, Parameter, PluginInfo, TimeInfo;
import dplug.client.params : BoolParameter, LinearFloatParameter, EnumParameter;
import dplug.core : Vec, makeVec, mallocNew;

import kdr.harmonizer.dsp : HarmonizerDSP, SpectrumAnalyzer;
import kdr.harmonizer.params : Params, buildHarmonizerParameters, presets;

/// kdr-harmonizer audio plugin client.
class HarmonizerClient : Client {
 public:
  nothrow @nogc:

  this() {
    super();
    _dsp = mallocNew!HarmonizerDSP();
  }

  ~this() {
    import dplug.core : destroyFree;
    destroyFree(_dsp);
  }

  override Parameter[] buildParameters() {
    return buildHarmonizerParameters();
  }

  @safe
  override PluginInfo buildPluginInfo() {
    PluginInfo info;
    info.vendorName = "kdr";
    info.vendorUniqueID = "KDR_";
    info.pluginName = "kdr-harmonizer";
    info.pluginUniqueID = "khrm";
    info.isSynth = false;
    info.hasGUI = true;
    info.receivesMIDI = true;
    return info;
  }

  override IGraphics createGraphics() {
    import kdr.harmonizer.gui : HarmonizerGUI;
    return mallocNew!HarmonizerGUI(this, params);
  }

  override LegalIO[] buildLegalIO() {
    Vec!LegalIO io = makeVec!LegalIO();
    io ~= LegalIO(1, 1);
    io ~= LegalIO(2, 2);
    return io.releaseData();
  }

  override int maxFramesInProcess() {
    return 32;
  }

  const(SpectrumAnalyzer)* spectrum() const pure {
    return _dsp ? _dsp.spectrum() : null;
  }

  float meterOutL() const pure { return _dsp ? _dsp.meterOutL : 0.0f; }
  float meterOutR() const pure { return _dsp ? _dsp.meterOutR : 0.0f; }
  const(float)[] scopeRing() const pure { return _dsp ? _dsp.scopeRing[] : null; }
  int scopeWriteIdx() const pure { return _dsp ? _dsp.scopeWriteIdx : 0; }
  float sampleRate() const pure { return _sampleRate; }
  const(bool[12]) midiNotes() const pure { return _midiNotes; }
  int midiNoteCount() const pure { return _midiNoteCount; }

  override void reset(double sampleRate, int maxFrames, int numInputs, int numOutputs) {
    _sampleRate = cast(float) sampleRate;
    _dsp.reset(_sampleRate);
    _midiNotes[] = false;
    _midiNoteCount = 0;
    _lastPreset = -1;
  }

  override void processAudio(const(float*)[] inputs, float*[] outputs, int frames, TimeInfo info) {
    // Process incoming MIDI events
    foreach (msg; getNextMidiMessages(frames)) {
      if (msg.isNoteOn) {
        int pitchClass = msg.noteNumber() % 12;
        if (!_midiNotes[pitchClass]) {
          _midiNotes[pitchClass] = true;
          _midiNoteCount++;
        }
      } else if (msg.isNoteOff) {
        int pitchClass = msg.noteNumber() % 12;
        if (_midiNotes[pitchClass]) {
          _midiNotes[pitchClass] = false;
          _midiNoteCount--;
          if (_midiNoteCount < 0) _midiNoteCount = 0;
        }
      }
    }

    // Handle preset selection changes
    const int currentPreset = readParam!int(Params.preset);
    if (_lastPreset != -1 && currentPreset != _lastPreset) {
      applyPreset(currentPreset);
    }
    _lastPreset = currentPreset;

    // Read parameters
    const bool power = readParam!bool(Params.power);
    const float color = readParam!float(Params.color);
    const int quality = readParam!int(Params.quality);
    const bool midiMode = readParam!bool(Params.midiMode);
    const bool spectral = readParam!bool(Params.spectral);

    bool[12] scaleNotes;
    foreach (i; 0 .. 12) {
      scaleNotes[i] = readParam!bool(cast(Params)(Params.noteC + i));
    }

    const float* inL = inputs[0];
    const float* inR = inputs.length > 1 ? inputs[1] : inputs[0];
    float* outL = outputs[0];
    float* outR = outputs.length > 1 ? outputs[1] : outputs[0];

    _dsp.process(
      inL, inR,
      outL, outR,
      frames,
      power,
      color,
      quality,
      midiMode,
      spectral,
      scaleNotes,
      _midiNotes
    );
  }

  void applyPreset(int index) {
    if (index < 0 || index >= cast(int) presets.length) return;
    const auto p = presets[index];

    if (auto cp = cast(LinearFloatParameter) params[Params.color]) {
      cp.setFromHost(cp.toNormalized(p.color));
    }
    if (auto qp = cast(EnumParameter) params[Params.quality]) {
      const int span = qp.maxValue() - qp.minValue();
      qp.setFromHost((span > 0) ? cast(double)(p.quality - qp.minValue()) / cast(double) span : 0.0);
    }
    if (auto mp = cast(BoolParameter) params[Params.midiMode]) {
      mp.setFromHost(p.midiMode ? 1.0 : 0.0);
    }
    if (auto sp = cast(BoolParameter) params[Params.spectral]) {
      sp.setFromHost(p.spectral ? 1.0 : 0.0);
    }
    foreach (i; 0 .. 12) {
      if (auto np = cast(BoolParameter) params[Params.noteC + i]) {
        np.setFromHost(p.notes[i] ? 1.0 : 0.0);
      }
    }
    if (auto pp = cast(EnumParameter) params[Params.preset]) {
      const int span = pp.maxValue() - pp.minValue();
      pp.setFromHost((span > 0) ? cast(double)(index - pp.minValue()) / cast(double) span : 0.0);
    }
    _lastPreset = index;
  }

 private:
  float _sampleRate = 44100.0f;
  HarmonizerDSP _dsp;

  bool[12] _midiNotes = false;
  int _midiNoteCount = 0;
  int _lastPreset = -1;
}

unittest {
  import kdr.testing : benchmarkWithDefaultParams;
  benchmarkWithDefaultParams!HarmonizerClient();

  auto client = new HarmonizerClient();
  client.reset(48000.0, 32, 2, 2);
  client.applyPreset(1);
  auto gui = client.createGraphics();
  assert(gui !is null);
  import dplug.core : destroyFree;
  destroyFree(gui);
}
