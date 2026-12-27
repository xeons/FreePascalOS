{
  FreePascalOS
  Copyright (C) 2026 Brandon Scott

  This program is free software: you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation, either version 3 of the License, or
  (at your option) any later version.

  This program is distributed in the hope that it will be useful,
  but WITHOUT ANY WARRANTY; without even the implied warranty of
  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
  GNU General Public License for more details.

  You should have received a copy of the GNU General Public License
  along with this program.  If not, see <https://www.gnu.org/licenses/>.
}

{
  What the analog codec driver does when a jack changes, on the modelled
  ALC295 (tools/HdAudioTest): every output pin's path and the speaker's
  automute (Linux's generic parser), the microphone chosen, and the
  combo jack's headset mode, its coefficient writes and delays compared
  with the sequence Linux's realtek.c tables give for the ALC225 family.
}
unit JackPolicyChecks;

{$mode objfpc}
{$H+}

interface

procedure TestOutputsAndAutomute;
procedure TestInputChoice;
procedure TestHeadsetMode;

implementation

uses
  SysUtils,
  Io.SubFunctionMatching,
  Drivers.HdAudio.Verbs,
  Drivers.HdAudio.Codecs,
  Drivers.HdAudio.Jacks,
  Drivers.HdAudio.CodecIds,
  Drivers.HdAudio.Fixups,
  Drivers.HdAudio.Automute,
  Drivers.HdAudio.InputChoice,
  Drivers.HdAudio.HeadsetMode,
  HdAudioModel;

var
  Delays: string;

procedure RecordDelay(Milliseconds: LongWord);
begin
  if Delays <> '' then
    Delays := Delays + ' ';
  Delays := Delays + IntToStr(Milliseconds);
end;

procedure FrameworkFixup(out Fixup: TCodecFixup);
var
  Identity: TSubFunctionIdentity;
begin
  ReadCodecIdentity(Access, Identity);
  FindCodecFixup(Identity, Fixup);
end;

procedure ReadAllJacks(out Jacks: TCodecJacks; Overrides: PPinOverrides);
var
  Index: Integer;
begin
  FindCodecJacks(Access, Overrides, Jacks);
  for Index := 0 to Jacks.Count - 1 do
    ReadJackPresence(Access, Jacks.Items[Index]);
end;

procedure TestOutputsAndAutomute;
var
  Outputs: TCodecOutputs;
  Jacks: TCodecJacks;
begin
  BuildFrameworkCodec;
  Model.Widgets[PinSpeaker].PinCapabilities := Model.Widgets[PinSpeaker].PinCapabilities or PinHasExternalAmplifier;
  Check(FindCodecOutputs(Access, 4, nil, Outputs), 'outputs: found');
  Check(Outputs.Count = 2, 'outputs: speaker and headphones (' + IntToStr(Outputs.Count) + ')');
  if Outputs.Count <> 2 then
    Exit;
  Check((Outputs.Items[0].Role = OutputSpeaker) and (Outputs.Items[0].Path.Pin = PinSpeaker) and
    (Outputs.Items[0].Path.Converter = ConverterFront), 'outputs: the speaker is the primary, on the front DAC');
  Check((Outputs.Items[1].Role = OutputHeadphone) and (Outputs.Items[1].Path.Pin = PinHeadphone) and
    (Outputs.Items[1].Path.Converter = ConverterHeadphone), 'outputs: the headphones on a DAC of their own');
  Check(Outputs.DetectHeadphone and Outputs.AutomuteSpeaker and not Outputs.AutomuteLineOut,
    'automute: the speaker follows the headphone jack');
  SetOutputsStream(Access, Outputs, 6);
  Check((Model.Widgets[ConverterFront].Stream = 6 shl 4) and (Model.Widgets[ConverterHeadphone].Stream = 6 shl 4),
    'outputs: both DACs on the output''s stream');
  Check(Model.Widgets[PinHeadphone].PinControl = PinControlOutput or PinControlHeadphone,
    'outputs: the headphone pin driven with its amplifier');

  ReadAllJacks(Jacks, nil);
  ReadOutputJacks(Outputs, Jacks);
  Check(not Outputs.HeadphonePresent and not UpdateAutomute(Access, Outputs),
    'automute: nothing plugged in, nothing changes');
  Model.Widgets[PinHeadphone].Sense := PinSensePresence;
  ReadAllJacks(Jacks, nil);
  ReadOutputJacks(Outputs, Jacks);
  Check(Outputs.HeadphonePresent and UpdateAutomute(Access, Outputs), 'automute: headphones plugged in');
  Check((Model.Widgets[PinSpeaker].PinControl = 0) and (Model.Widgets[PinSpeaker].ExternalAmplifier = 0),
    'automute: the speaker''s pin and external amplifier off');
  Check(Model.Widgets[PinHeadphone].PinControl = PinControlOutput or PinControlHeadphone,
    'automute: the headphones keep playing');
  Model.Widgets[PinHeadphone].Sense := 0;
  ReadAllJacks(Jacks, nil);
  ReadOutputJacks(Outputs, Jacks);
  Check(UpdateAutomute(Access, Outputs) and (Model.Widgets[PinSpeaker].PinControl = PinControlOutput) and
    (Model.Widgets[PinSpeaker].ExternalAmplifier = 2), 'automute: unplugged, the speaker back on');

  { One DAC for both (the headphone pin reaches only the front DAC):
    shared, its amplifier set once. }
  BuildFrameworkCodec;
  Model.Widgets[PinHeadphone].Connections[0] := ConverterFront;
  FindCodecOutputs(Access, 1, nil, Outputs);
  Check((Outputs.Count = 2) and (Outputs.Items[1].Path.Converter = ConverterFront), 'outputs: a shared DAC');
  ClearLog;
  SetOutputsAmplifier(Access, Outputs, $40);
  Check(LoggedVerbsTo(ConverterFront) = '003=B040', 'outputs: the shared DAC''s volume once: ' +
    LoggedVerbsTo(ConverterFront));

  { A headphone jack that cannot detect presence: no automute. }
  BuildFrameworkCodec;
  Model.Widgets[PinHeadphone].PinCapabilities := PinCanOutput or PinCanDriveHeadphones;
  FindCodecOutputs(Access, 1, nil, Outputs);
  Check(not Outputs.AutomuteSpeaker, 'automute: not without a detecting headphone jack');
  { The speaker alone: one kind of output. }
  BuildFrameworkCodec;
  Model.Widgets[PinHeadphone].Configuration := ConfigurationNone;
  FindCodecOutputs(Access, 1, nil, Outputs);
  Check((Outputs.Count = 1) and not Outputs.AutomuteSpeaker, 'automute: not with one kind of output');
end;

procedure TestInputChoice;
var
  Fixup: TCodecFixup;
  Choice: TInputChoice;
  Path: TCodecPath;
begin
  BuildFrameworkCodec;
  FrameworkFixup(Fixup);
  Check(Fixup.HeadsetMode, 'Framework fix-up: the headset mode chained');
  FindInputChoice(Access, @Fixup.Pins, True, Choice);
  Check((Choice.Internal = PinInternalMicrophone) and (Choice.External = PinMicrophoneJack) and
    Choice.FollowsHeadphone and not Choice.ExternalDetectable,
    'input: built-in microphone and the headset microphone that follows the headphone jack');
  Check(WantedInputPin(Choice, False, False) = PinInternalMicrophone, 'input: nothing plugged in, built in');
  Check(WantedInputPin(Choice, False, True) = PinMicrophoneJack, 'input: a headset plugged in, its microphone');
  Check(FindInputPathTo(Access, PinInternalMicrophone, 2, @Fixup.Pins, Path) and
    (Model.Widgets[ConverterCapture].Selected = 1), 'input: the built-in microphone is the ADC''s second connection');
  Check(FindInputPathTo(Access, PinMicrophoneJack, 2, @Fixup.Pins, Path) and
    (Model.Widgets[ConverterCapture].Selected = 0) and (Path.Pin = PinMicrophoneJack),
    'input: the headset microphone its first');

  { Without the fix-up the jack is unconnected: nothing to choose. }
  FindInputChoice(Access, nil, False, Choice);
  Check((Choice.External = 0) and (WantedInputPin(Choice, True, True) = 0), 'input: no choice without the fix-up');
  { A microphone jack that detects presence beside the built-in one:
    Linux's auto-mic. }
  Model.Widgets[PinMicrophoneJack].Configuration := $03A11030;
  FindInputChoice(Access, nil, False, Choice);
  Check(Choice.ExternalDetectable and not Choice.FollowsHeadphone and
    (WantedInputPin(Choice, True, False) = PinMicrophoneJack) and
    (WantedInputPin(Choice, False, True) = PinInternalMicrophone), 'input: auto-mic on the detecting jack');
end;

procedure TestHeadsetMode;
var
  Headset: TRealtekHeadset;
const
  { What Linux's tables give from all-zero coefficients, pole sense
    46h reading F0h (a CTIA plug at the first measurement):
    alc_determine_headset_type (alc225_pre_hsmode; 67h; 45h bit 9 clear;
    45h, 49h; 46h read; 4Ah, 4Ah, 67h), then alc_headset_mode_ctia
    (coef0225_1). }
  PlugWrites = '20:4A=0000 57:05=0000 20:63=C000 20:4A=0020 20:4A=0C20 20:45=D000 20:4A=0020 ' +
    '20:67=1000 20:45=D000 20:49=0100 20:4A=01E0 20:4A=01F0 20:67=3000 20:45=D400 20:63=8000';
  { alc_headset_mode_unplugged after it: alc225_pre_hsmode, coef0225. }
  UnplugWrites = '20:4A=00F0 57:05=0000 20:63=C000 20:4A=00E0 20:4A=0CE0 20:45=D000 20:4A=00E0 20:63=0000';
begin
  Check(HasRealtekHeadsetMode($0295) and HasRealtekHeadsetMode($0225) and not HasRealtekHeadsetMode($0274) and
    not HasRealtekHeadsetMode($1220), 'headset: the ALC225 family');
  BuildFrameworkCodec;
  Model.Coefficients[0, $46] := $00F0;
  SetUpRealtekHeadset(Headset, PinHeadphone, PinMicrophoneJack, @RecordDelay);
  ClearLog;
  Delays := '';
  Check(UpdateRealtekHeadset(Access, Headset, True, True), 'headset: plugged in is a change');
  Check((Headset.Mode = HeadsetModeHeadset) and (Headset.Plug = HeadsetPlugCtia), 'headset: a CTIA headset');
  Check(LoggedCoefficientWrites = PlugWrites, 'headset: Linux''s coefficient writes, got ' + LoggedCoefficientWrites);
  Check(Delays = '800 75 75', 'headset: the measurement''s and the headphone''s delays: ' + Delays);
  Check(LoggedVerbsTo(PinHeadphone) = '707=40 003=B000 707=C0', 'headset: the headphone pin on, unmuted, '
    + 'its amplifier on: ' + LoggedVerbsTo(PinHeadphone));
  Check(not UpdateRealtekHeadset(Access, Headset, True, True), 'headset: the same again is no change');

  ClearLog;
  Delays := '';
  Check(UpdateRealtekHeadset(Access, Headset, False, True) and (Headset.Mode = HeadsetModeUnplugged) and
    (Headset.Plug = HeadsetPlugUnknown), 'headset: unplugged, the plug forgotten');
  Check(LoggedCoefficientWrites = UnplugWrites, 'headset: unplugged''s writes, got ' + LoggedCoefficientWrites);
  Check(LoggedVerbsTo(PinHeadphone) = '003=B080 707=00 707=C0', 'headset: the headphone muted and off first: ' +
    LoggedVerbsTo(PinHeadphone));
  Check(Delays = '75 75', 'headset: unplugged''s delays: ' + Delays);

  { An OMTP plug: 46h does not read F0h at the first measurement, does
    at the second (pole order swapped). }
  Model.Coefficients[0, $46] := $0000;
  ClearLog;
  Check(UpdateRealtekHeadset(Access, Headset, True, True) and (Headset.Plug = HeadsetPlugCtia),
    'headset: 46h never F0h is CTIA by the second test');
  UpdateRealtekHeadset(Access, Headset, False, True);
  Model.Coefficients[0, $46] := $00F0;
  Model.Coefficients[0, $45] := 0;
  Check(UpdateRealtekHeadset(Access, Headset, True, False) and (Headset.Mode = HeadsetModeHeadphone),
    'headset: another input chosen, headphones mode');
  Check(Pos('20:67=3000', LoggedCoefficientWrites) > 0, 'headset: headphones mode writes 67h');
end;

end.
