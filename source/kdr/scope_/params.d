/**
 * Parameter definitions for kdr-scope (All-in-One Audio Metering & Analysis Suite).
 *
 * 100% @nogc nothrow.
 *
 * Copyright: kdr 2026.
 * License: Boost License 1.0.
 */
module kdr.scope_.params;

import dplug.client.params : Parameter, BoolParameter, FloatParameter, IntegerParameter,
  LinearFloatParameter;
import dplug.core.nogc : mallocNew;
import dplug.core.vec : makeVec;

enum ScopeParam : int {
  targetLufs = 0,   // Loudness target (-24..-6 LUFS, default -14)
  truePeakCeil,     // True-peak ceiling (-6..0 dBTP, default -1.0)
  fftSpeed,         // 0=FAST, 1=MED, 2=SLOW
  peakHold,         // Peak hold trace & bars on/off
  freeze,           // Freeze/pause display
  tilt3d,           // 3D spectrogram camera angle: 0=ISO, 1=HIGH, 2=LOW
  specMode,         // Spectrum mode: 0=L+R, 1=M/S, 2=L/R
  specSlope,        // Spectrum tilt slope: 0=0dB, 1=+3dB, 2=+4.5dB/oct
  fieldMode,        // Sound field mode: 0=POLAR, 1=LISS, 2=CORR (8-band)
  theme3d,          // 3D spectrogram palette: 0=PHOS, 1=THERM, 2=CYBER
  histSpan,         // Loudness history span: 0=18s, 1=36s, 2=108s
  hiRes,            // High-Definition visualization mode (64x64 3D, 256-bin FFT, 1024-pt CRT cloud)
  count
}

static immutable string[3] fftSpeedNames  = ["FAST", "MED", "SLOW"];
static immutable string[3] tilt3dNames    = ["ISO", "HIGH", "LOW"];
static immutable string[3] specModeNames  = ["L+R", "M/S", "L/R"];
static immutable string[3] specSlopeNames = ["FLAT", "+3dB", "+4.5"];
static immutable string[3] fieldModeNames = ["POLAR", "LISS", "CORR"];
static immutable string[3] theme3dNames   = ["PHOS", "THERM", "CYBER"];
static immutable string[3] histSpanNames  = ["18s", "36s", "108s"];

struct ScopePreset {
  string name;
  float targetLufs;
  float truePeakCeil;
  int fftSpeed;
  bool peakHold;
}

static immutable ScopePreset[4] scopePresets = [
  ScopePreset("Streaming (-14 LUFS)", -14.0f, -1.0f, 1, true),
  ScopePreset("Club / EDM (-9 LUFS)",  -9.0f, -0.3f, 0, true),
  ScopePreset("Broadcast EBU (-23)",  -23.0f, -1.0f, 1, true),
  ScopePreset("Mastering (-16 LUFS)", -16.0f, -1.0f, 2, true),
];

@nogc nothrow
Parameter[] buildScopeParameters() {
  auto ps = makeVec!Parameter();
  ps ~= mallocNew!LinearFloatParameter(ScopeParam.targetLufs,   "Target LUFS", "LUFS", -24.0f, -6.0f, -14.0f);
  ps ~= mallocNew!LinearFloatParameter(ScopeParam.truePeakCeil, "TP Ceiling",  "dBTP",  -6.0f,  0.0f,  -1.0f);
  ps ~= mallocNew!IntegerParameter    (ScopeParam.fftSpeed,     "FFT Speed",   "",       0,     2,      1);
  ps ~= mallocNew!BoolParameter       (ScopeParam.peakHold,     "Peak Hold",   true);
  ps ~= mallocNew!BoolParameter       (ScopeParam.freeze,       "Freeze",      false);
  ps ~= mallocNew!IntegerParameter    (ScopeParam.tilt3d,       "3D Angle",    "",       0,     2,      0);
  ps ~= mallocNew!IntegerParameter    (ScopeParam.specMode,     "Spec Mode",   "",       0,     2,      0);
  ps ~= mallocNew!IntegerParameter    (ScopeParam.specSlope,    "Spec Slope",  "",       0,     2,      1);
  ps ~= mallocNew!IntegerParameter    (ScopeParam.fieldMode,    "Field Mode",  "",       0,     2,      0);
  ps ~= mallocNew!IntegerParameter    (ScopeParam.theme3d,      "3D Theme",    "",       0,     2,      0);
  ps ~= mallocNew!IntegerParameter    (ScopeParam.histSpan,     "Hist Span",   "",       0,     2,      1);
  ps ~= mallocNew!BoolParameter       (ScopeParam.hiRes,        "HD Viz",      true);
  return ps.releaseData();
}
