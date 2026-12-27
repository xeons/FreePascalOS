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
  A USB audio function's volume and mute, as Linux 7.3.7's
  sound/usb/mixer.c reads its feature units, for the sound class's one
  volume an output and one gain an input:
  - the feature unit of a path: from an output terminal back through
    selectors, mixers, processing, effect and extension units and
    sample rate converters (parse_audio_unit's sources) to an input
    terminal; playback's path runs from the USB streaming input
    terminal to a speaker or headphone, capture's from a microphone (or
    any input terminal) to the USB streaming output terminal. The unit
    nearest the output terminal with a volume control is chosen, with
    its mute (the one ALSA's "Master"/"PCM" pair would be);
  - each feature unit's controls as parse_audio_feature_unit reads them:
    UAC1's bControlSize-wide bitmaps (a bit a control), UAC2/3's 32-bit
    two-bit pairs (readable, writeable), the master (channel 0) and the
    channels, the PCM2702 and Tenx TP6911 master quirks;
  - the range as get_min_max_with_quirks finds it: GET_MAX and GET_MIN
    on the first channel, GET_RES (UAC1: halved with SET_RES while the
    device takes it), the sticky GET_CUR check, the resolution doubled
    until a step sticks (check_volume_control_res), the quirks of
    volume_control_quirks for PCM and microphone volumes, the dB scale
    in 1/256 dB with its sanity checks;
  - the UAC3 BADD profiles' fixed units (feature unit 2 for playback,
    5 for capture, master mute and channel volumes);
  - reading and writing a value (UAC1 GET_CUR/SET_CUR, UAC2/3 CUR and
    RANGE, 1 byte for booleans and 2 for volumes).
  Plain Pascal over TUsbAudioFunction's bus: the host test runs it.
}
unit Drivers.UsbAudioMixer;

{$mode objfpc}
{$pointermath on}

interface

uses
  Runtime.Memory,
  Drivers.UsbAudioQuirks,
  Drivers.UsbAudioFunction;

const
  { Feature unit control selectors (UAC_FU_*). }
  FeatureMute = $01;
  FeatureVolume = $02;
  FeatureBass = $03;
  FeatureAutomaticGain = $07;
  FeatureInputGain = $0B;
  { Terminal types. }
  TerminalUsbStreaming = $0101;
  TerminalMicrophoneFirst = $0201;
  TerminalMicrophoneLast = $0206;
  TerminalSpeaker = $0301;
  TerminalHeadphones = $0302;
  MaximumMixerChannels = 16;
  MaximumUnitDepth = 16;

type
  TUsbAudioControl = record
    Present: Boolean;
    Unit_: Byte;
    Selector: Byte;
    { Channels with the control (bit 0: channel 1); 0 for the master. }
    ChannelMask: LongWord;
    Writeable: Boolean;
    IsBoolean: Boolean;
    Minimum: LongInt;
    Maximum: LongInt;
    Resolution: LongInt;
    { 1/100 dB, both 0 when the range is not a dB one. }
    DecibelMinimum: LongInt;
    DecibelMaximum: LongInt;
    GetCurrentBroken: Boolean;
    { What the device was last given, for a broken GET_CUR. }
    Cached: LongInt;
  end;

  TUsbAudioPathControls = record
    Volume: TUsbAudioControl;
    Mute: TUsbAudioControl;
    { The input terminal's type the path starts from. }
    SourceTerminalType: Word;
    { The output terminal's type it ends at. }
    SinkTerminalType: Word;
  end;

{ The playback (IsCapture False) or capture path's volume and mute,
  their ranges read. False if the function has no such feature unit. }
function FindAudioPathControls(var Audio: TUsbAudioFunction; IsCapture: Boolean;
  out Controls: TUsbAudioPathControls): Boolean;
{ Sets Control on its master or every channel of its mask. }
function SetAudioControl(var Audio: TUsbAudioFunction; var Control: TUsbAudioControl; Value: LongInt): Boolean;
function ReadAudioControl(var Audio: TUsbAudioFunction; const Control: TUsbAudioControl; Channel: Byte;
  out Value: LongInt): Boolean;
{ The device value nearest Millibels (1/100 dB) in Control's range. }
function AudioControlValueFor(const Control: TUsbAudioControl; Millibels: LongInt): LongInt;

implementation

function FirstChannel(const Control: TUsbAudioControl): Byte;
var
  Index: Integer;
begin
  Result := 0;
  if Control.ChannelMask <> 0 then
    for Index := 0 to MaximumMixerChannels - 1 do
      if (Control.ChannelMask and (LongWord(1) shl Index)) <> 0 then
        Exit(Index + 1);
end;

function ValueBytes(const Control: TUsbAudioControl): Word;
begin
  if Control.IsBoolean then
    Result := 1
  else
    Result := 2;
end;

function SignedValue(const Control: TUsbAudioControl; Raw: LongWord): LongInt;
begin
  if Control.IsBoolean then
    Result := LongInt(Raw and 1)
  else
    Result := SmallInt(Word(Raw));
end;

{ get_ctl_value (v1 and v2/3): Request one of AudioGetCurrent,
  AudioGetMinimum, AudioGetMaximum, AudioGetResolution. }
function GetControlValue(var Audio: TUsbAudioFunction; const Control: TUsbAudioControl; Request: Byte;
  Channel: Byte; out Value: LongInt): Boolean;
var
  Data: array[0..13] of Byte;
  Size: Word;
  Offset: Integer;
  Index: Word;
  Retries: Integer;
begin
  Value := 0;
  ZeroMemory(@Data, SizeOf(Data));
  Index := Audio.ControlInterface or (Word(Control.Unit_) shl 8);
  if Audio.Protocol = UsbAudioVersion1 then
  begin
    { get_ctl_value_v1 tries 10 times. }
    Result := False;
    Retries := 0;
    while not Result and (Retries < 10) do
    begin
      Result := AudioClassRequest(Audio, AudioRequestInterfaceIn, Request, (Word(Control.Selector) shl 8) or Channel,
        Index, @Data[0], ValueBytes(Control));
      Inc(Retries);
    end;
    if Result then
      Value := SignedValue(Control, Data[0] or (LongWord(Data[1]) shl 8));
    Exit;
  end;
  if Request = AudioGetCurrent then
    Size := ValueBytes(Control)
  else
    Size := 2 + 3 * ValueBytes(Control);
  if Request = AudioGetCurrent then
    Result := AudioClassRequest(Audio, AudioRequestInterfaceIn, Audio2Current,
      (Word(Control.Selector) shl 8) or Channel, Index, @Data[0], Size)
  else
    Result := AudioClassRequest(Audio, AudioRequestInterfaceIn, Audio2Range,
      (Word(Control.Selector) shl 8) or Channel, Index, @Data[0], Size);
  if not Result then
    Exit;
  case Request of
    AudioGetMinimum: Offset := 2;
    AudioGetMaximum: Offset := 2 + ValueBytes(Control);
    AudioGetResolution: Offset := 2 + 2 * ValueBytes(Control);
  else
    Offset := 0;
  end;
  Value := SignedValue(Control, Data[Offset] or (LongWord(Data[Offset + 1]) shl 8));
end;

{ snd_usb_mixer_set_ctl_value. }
function SetControlValue(var Audio: TUsbAudioFunction; const Control: TUsbAudioControl; Request: Byte;
  Channel: Byte; Value: LongInt): Boolean;
var
  Data: array[0..1] of Byte;
  Retries: Integer;
  Code: Byte;
begin
  Data[0] := Byte(Value);
  Data[1] := Byte(Value shr 8);
  Code := Request;
  if Audio.Protocol <> UsbAudioVersion1 then
  begin
    if Request <> AudioSetCurrent then
      Exit(False);
    Code := Audio2Current;
  end;
  Result := False;
  Retries := 0;
  while not Result and (Retries < 10) do
  begin
    Result := AudioClassRequest(Audio, AudioRequestInterfaceOut, Code, (Word(Control.Selector) shl 8) or Channel,
      Audio.ControlInterface or (Word(Control.Unit_) shl 8), @Data[0], ValueBytes(Control));
    Inc(Retries);
  end;
end;

function ReadAudioControl(var Audio: TUsbAudioFunction; const Control: TUsbAudioControl; Channel: Byte;
  out Value: LongInt): Boolean;
begin
  if Control.GetCurrentBroken then
  begin
    Value := Control.Cached;
    Exit(True);
  end;
  Result := GetControlValue(Audio, Control, AudioGetCurrent, Channel, Value);
end;

function SetAudioControl(var Audio: TUsbAudioFunction; var Control: TUsbAudioControl; Value: LongInt): Boolean;
var
  Index: Integer;
begin
  Result := Control.Present and Control.Writeable;
  if not Result then
    Exit;
  Control.Cached := Value;
  if Control.ChannelMask = 0 then
    Exit(SetControlValue(Audio, Control, AudioSetCurrent, 0, Value));
  for Index := 0 to MaximumMixerChannels - 1 do
    if (Control.ChannelMask and (LongWord(1) shl Index)) <> 0 then
      if not SetControlValue(Audio, Control, AudioSetCurrent, Index + 1, Value) then
        Result := False;
end;

{ check_sticky_volume_control: False (and GET_CUR marked broken) if
  GET_CUR answers the same whatever is set. }
procedure CheckStickyControl(var Audio: TUsbAudioFunction; var Control: TUsbAudioControl; Channel: Byte;
  Saved: LongInt);
var
  Tests: array[0..1] of LongInt;
  Index: Integer;
  Check: LongInt;
begin
  Tests[0] := Control.Minimum;
  Tests[1] := Control.Maximum;
  for Index := 0 to 1 do
  begin
    if Tests[Index] = Saved then
      Continue;
    if not SetControlValue(Audio, Control, AudioSetCurrent, Channel, Tests[Index]) or
       not GetControlValue(Audio, Control, AudioGetCurrent, Channel, Check) or (Check <> Saved) then
      Exit;
  end;
  Control.GetCurrentBroken := True;
end;

procedure CheckControlResolution(var Audio: TUsbAudioFunction; var Control: TUsbAudioControl; Channel: Byte;
  Saved: LongInt);
var
  LastValid: LongInt;
  Test: LongInt;
  Check: LongInt;
begin
  LastValid := Control.Resolution;
  repeat
    Test := Saved;
    if Test < Control.Maximum then
      Test := Test + Control.Resolution
    else
      Test := Test - Control.Resolution;
    if (Test < Control.Minimum) or (Test > Control.Maximum) or
       not SetControlValue(Audio, Control, AudioSetCurrent, Channel, Test) or
       not GetControlValue(Audio, Control, AudioGetCurrent, Channel, Check) then
    begin
      Control.Resolution := LastValid;
      Exit;
    end;
    if Test = Check then
      Exit;
    Control.Resolution := Control.Resolution * 2;
  until Control.Resolution > $10000;
end;

{ volume_control_quirks for the controls this unit finds: Linux matches
  the ALSA name ("PCM Playback Volume" where the path starts at the USB
  streaming terminal, "Speaker Playback Volume" at a speaker, "Mic
  Capture Volume" from a microphone). }
procedure VolumeControlQuirks(const Audio: TUsbAudioFunction; var Control: TUsbAudioControl;
  const Path: TUsbAudioPathControls; IsCapture: Boolean);
var
  IsPcm: Boolean;
  IsSpeaker: Boolean;
  IsMicrophone: Boolean;
begin
  IsPcm := not IsCapture and (Path.SourceTerminalType = TerminalUsbStreaming);
  IsSpeaker := not IsCapture and (Path.SinkTerminalType = TerminalSpeaker) and not IsPcm;
  IsMicrophone := IsCapture and (Path.SourceTerminalType >= TerminalMicrophoneFirst) and
    (Path.SourceTerminalType <= TerminalMicrophoneLast);
  if IsMicrophone then
    if (Audio.QuirkFlags and UsbAudioQuirkMicrophoneResolution384) <> 0 then
      Control.Resolution := 384
    else if (Audio.QuirkFlags and UsbAudioQuirkMicrophoneResolution16) <> 0 then
      Control.Resolution := 16;
  case Audio.Id of
    $07632030, $07632031:
      if not IsCapture then
      begin
        Control.Minimum := LongInt(SmallInt($B5FB));
        Control.Maximum := LongInt(SmallInt($FCFE));
        Control.Resolution := $0073;
      end;
    $0D8C0103:
      if IsPcm then
        Control.Minimum := -256;
    $045E070F:
      if IsSpeaker then
        Control.Resolution := 192;
    $04710101, $04710104, $04710105, $06721041:
      if IsPcm and (Control.Minimum = -15616) then
        Control.Maximum := -256;
    $046D09A4:
      if IsMicrophone then
      begin
        Control.Minimum := 6080;
        Control.Maximum := 8768;
        Control.Resolution := 192;
      end;
    $04953042:
      begin
        { C's >>= 8 on a negative int: an arithmetic shift (FPC's shr
          is a logical one and made the minimum a huge positive). }
        if Control.Minimum < 0 then
          Control.Minimum := -((-(Control.Minimum + 1)) div 256) - 1
        else
          Control.Minimum := Control.Minimum div 256;
        Control.Maximum := 0;
        Control.Resolution := 1;
      end;
    $0E6F024A, $0E6F0249:
      if IsPcm then
        Control.Minimum := -2560;
    $330212DB:
      if IsPcm then
        Control.Minimum := -14208;
    $12D13A07:
      if IsPcm then
        Control.Minimum := -11264;
    $31B20111:
      if IsPcm then
        Control.Minimum := -10880;
  end;
end;

{ get_min_max_with_quirks. False when the range cannot be read or makes
  no sense (Linux drops the control). }
function ReadControlRange(var Audio: TUsbAudioFunction; var Control: TUsbAudioControl;
  const Path: TUsbAudioPathControls; IsCapture: Boolean): Boolean;
var
  Channel: Byte;
  LastValid: LongInt;
  Saved: LongInt;
begin
  Control.Minimum := 0;
  Control.Maximum := 1;
  Control.Resolution := 1;
  Control.DecibelMinimum := 0;
  Control.DecibelMaximum := 0;
  if Control.IsBoolean then
    Exit(True);
  Channel := FirstChannel(Control);
  if not GetControlValue(Audio, Control, AudioGetMaximum, Channel, Control.Maximum) or
     not GetControlValue(Audio, Control, AudioGetMinimum, Channel, Control.Minimum) then
    Exit(False);
  if not GetControlValue(Audio, Control, AudioGetResolution, Channel, Control.Resolution) then
    Control.Resolution := 1
  else if Audio.Protocol = UsbAudioVersion1 then
  begin
    LastValid := Control.Resolution;
    while Control.Resolution > 1 do
    begin
      if not SetControlValue(Audio, Control, AudioSetResolution, Channel, Control.Resolution div 2) then
        Break;
      Control.Resolution := Control.Resolution div 2;
    end;
    if not GetControlValue(Audio, Control, AudioGetResolution, Channel, Control.Resolution) then
      Control.Resolution := LastValid;
  end;
  if Control.Resolution = 0 then
    Control.Resolution := 1;
  if Control.Minimum < Control.Maximum then
    if GetControlValue(Audio, Control, AudioGetCurrent, Channel, Saved) then
    begin
      CheckStickyControl(Audio, Control, Channel, Saved);
      if not Control.GetCurrentBroken then
      begin
        if Control.Minimum + Control.Resolution < Control.Maximum then
          CheckControlResolution(Audio, Control, Channel, Saved);
        SetControlValue(Audio, Control, AudioSetCurrent, Channel, Saved);
      end;
      Control.Cached := Saved;
    end;
  VolumeControlQuirks(Audio, Control, Path, IsCapture);
  Control.DecibelMinimum := Control.Minimum * 100 div 256;
  Control.DecibelMaximum := Control.Maximum * 100 div 256;
  if Control.DecibelMinimum > Control.DecibelMaximum then
  begin
    if Control.DecibelMinimum < 0 then
      Control.DecibelMaximum := 0
    else if Control.DecibelMinimum > 0 then
      Control.DecibelMinimum := 0;
    if Control.DecibelMinimum > Control.DecibelMaximum then
      Exit(False);
  end
  else if Control.DecibelMaximum <= -9600 then
  begin
    Control.DecibelMinimum := 0;
    Control.DecibelMaximum := 0;
  end;
  if (Audio.QuirkFlags and UsbAudioQuirkMixerGetCurrentOk) <> 0 then
    Control.GetCurrentBroken := False;
  Result := True;
end;

function AudioControlValueFor(const Control: TUsbAudioControl; Millibels: LongInt): LongInt;
var
  Steps: LongInt;
begin
  if Control.DecibelMinimum = Control.DecibelMaximum then
  begin
    { Not a dB scale: linear over the range from the 1/100 dB value's
      share of 50 dB. }
    if Millibels < -5000 then
      Millibels := -5000;
    if Millibels > 0 then
      Millibels := 0;
    Result := Control.Minimum + Int64(Control.Maximum - Control.Minimum) * (Millibels + 5000) div 5000;
  end
  else
  begin
    if Millibels < Control.DecibelMinimum then
      Millibels := Control.DecibelMinimum;
    if Millibels > Control.DecibelMaximum then
      Millibels := Control.DecibelMaximum;
    Result := Int64(Millibels) * 256 div 100;
  end;
  if Result < Control.Minimum then
    Result := Control.Minimum;
  if Result > Control.Maximum then
    Result := Control.Maximum;
  if Control.Resolution > 1 then
  begin
    Steps := (Result - Control.Minimum) div Control.Resolution;
    Result := Control.Minimum + Steps * Control.Resolution;
  end;
end;

{ --- The feature units --------------------------------------------------------- }

function FeatureSubtype(Protocol: Byte): Byte;
begin
  if Protocol = UsbAudioVersion3 then
    Result := Audio3FeatureUnit
  else
    Result := AudioFeatureUnit;
end;

{ A feature unit's bmaControls for channel Channel (0: master). }
function FeatureControlsOf(const Audio: TUsbAudioFunction; Position: LongWord; Channel: Integer;
  out Channels: Integer): LongWord;
var
  Descriptor: PByte;
  Size: Integer;
  Index: Integer;
begin
  Descriptor := Audio.Configuration + Position;
  Result := 0;
  if Audio.Protocol = UsbAudioVersion1 then
  begin
    Size := Descriptor[5];
    if Size = 0 then
    begin
      Channels := 0;
      Exit;
    end;
    Channels := (Integer(Descriptor[0]) - 7) div Size - 1;
    if 6 + (Channel + 1) * Size > Descriptor[0] then
      Exit;
    for Index := Size - 1 downto 0 do
      if Index < 4 then
        Result := (Result shl 8) or Descriptor[6 + Channel * Size + Index];
  end
  else
  begin
    if Audio.Protocol = UsbAudioVersion2 then
      Channels := (Integer(Descriptor[0]) - 6) div 4 - 1
    else
      Channels := (Integer(Descriptor[0]) - 7) div 4 - 1;
    if 5 + (Channel + 1) * 4 > Descriptor[0] then
      Exit;
    Result := ReadLittle32(Descriptor + 5 + Channel * 4);
  end;
end;

function HasControl(const Audio: TUsbAudioFunction; Bits: LongWord; Selector: Byte; out Writeable: Boolean): Boolean;
begin
  if Audio.Protocol = UsbAudioVersion1 then
  begin
    { "audio class v1 controls are never read-only" }
    Result := (Bits and (LongWord(1) shl (Selector - 1))) <> 0;
    Writeable := True;
  end
  else
  begin
    Result := AudioControlReadable(Bits, Selector);
    Writeable := AudioControlWriteable(Bits, Selector);
  end;
end;

{ The feature unit's control Selector (the master if it has it, else
  the channels that do, which must include the first as Linux needs). }
function FeatureControl(const Audio: TUsbAudioFunction; Position: LongWord; Selector: Byte;
  out Control: TUsbAudioControl): Boolean;
var
  Channels: Integer;
  Master: LongWord;
  Channel: Integer;
  Writeable: Boolean;
  Mask: LongWord;
  AllReadOnly: Boolean;
begin
  ZeroMemory(@Control, SizeOf(Control));
  Control.Unit_ := Audio.Configuration[Position + 3];
  Control.Selector := Selector;
  Control.IsBoolean := Selector = FeatureMute;
  Master := FeatureControlsOf(Audio, Position, 0, Channels);
  if Channels > MaximumMixerChannels then
    Exit(False);
  { PCM2702: its master volume does nothing (UAC_CONTROL_BIT as Linux
    clears it); Tenx TP6911: nor do its channels'. }
  if Audio.Id = $08BB2702 then
    Master := Master and not (LongWord(1) shl (FeatureVolume - 1));
  if Audio.Id = $1130F211 then
    Channels := 0;
  if HasControl(Audio, Master, Selector, Writeable) then
  begin
    Control.Present := True;
    Control.Writeable := Writeable;
    Exit(True);
  end;
  Mask := 0;
  AllReadOnly := True;
  for Channel := 1 to Channels do
    if HasControl(Audio, FeatureControlsOf(Audio, Position, Channel, Channels), Selector, Writeable) then
    begin
      Mask := Mask or (LongWord(1) shl (Channel - 1));
      if Writeable then
        AllReadOnly := False;
    end;
  if (Mask and 1) = 0 then
    Exit(False);
  Control.Present := True;
  Control.ChannelMask := Mask;
  Control.Writeable := not AllReadOnly;
  Result := True;
end;

{ The sources of a unit (parse_audio_unit's), Count 0 for a terminal. }
procedure UnitSources(const Audio: TUsbAudioFunction; Position: LongWord; out First: PByte; out Count: Integer);
var
  Descriptor: PByte;
  Subtype: Byte;
begin
  Descriptor := Audio.Configuration + Position;
  Subtype := Descriptor[2];
  First := nil;
  Count := 0;
  if Audio.Protocol = UsbAudioVersion3 then
    case Subtype of
      AudioOutputTerminal:
        begin
          First := Descriptor + 7;
          Count := 1;
        end;
      Audio3FeatureUnit, Audio3EffectUnit:
        begin
          First := Descriptor + 4;
          Count := 1;
        end;
      Audio3MixerUnit, Audio3SelectorUnit:
        begin First := Descriptor + 5; Count := Descriptor[4]; end;
      Audio3ProcessingUnit, Audio3ExtensionUnit:
        begin First := Descriptor + 7; Count := Descriptor[6]; end;
      Audio3SampleRateConverter:
        begin First := Descriptor + 4; Count := 1; end;
    end
  else
    case Subtype of
      AudioOutputTerminal:
        begin First := Descriptor + 7; Count := 1; end;
      AudioFeatureUnit:
        begin First := Descriptor + 4; Count := 1; end;
      AudioMixerUnit, AudioSelectorUnit:
        begin First := Descriptor + 5; Count := Descriptor[4]; end;
      $07, $08, $09:
        if (Audio.Protocol = UsbAudioVersion2) and (Subtype = Audio2EffectUnit) then
        begin
          First := Descriptor + 4;
          Count := 1;
        end
        else
        begin
          First := Descriptor + 7;
          Count := Descriptor[6];
        end;
      Audio2SampleRateConverter:
        if Audio.Protocol = UsbAudioVersion2 then
        begin
          First := Descriptor + 4;
          Count := 1;
        end;
    end;
  if (First <> nil) and (First + Count > Descriptor + Descriptor[0]) then
    Count := 0;
end;

{ Walks back from entity Id: the input terminal type reached (0 if
  none), and the nearest feature unit with Selector on the way. }
function WalkBack(const Audio: TUsbAudioFunction; Id: Byte; Depth: Integer; out Feature: LongWord): Word;
var
  Position: LongWord;
  First: PByte;
  Count: Integer;
  Index: Integer;
  Found: LongWord;
  Writeable: Boolean;
  Channels: Integer;
begin
  Result := 0;
  Feature := 0;
  if Depth > MaximumUnitDepth then
    Exit;
  Position := FindAudioUnit(Audio, Id);
  if (Position = 0) or not ValidAudioDescriptor(Audio.Configuration + Position, Audio.Protocol) then
    Exit;
  if Audio.Configuration[Position + 2] = AudioInputTerminal then
    Exit(ReadLittle16(Audio.Configuration + Position + 4));
  UnitSources(Audio, Position, First, Count);
  for Index := 0 to Count - 1 do
  begin
    Result := WalkBack(Audio, First[Index], Depth + 1, Found);
    if Result <> 0 then
    begin
      Feature := Found;
      if (Audio.Configuration[Position + 2] = FeatureSubtype(Audio.Protocol)) and
         (HasControl(Audio, FeatureControlsOf(Audio, Position, 0, Channels), FeatureVolume, Writeable) or
          HasControl(Audio, FeatureControlsOf(Audio, Position, 1, Channels), FeatureVolume, Writeable)) then
        Feature := Position;
      Exit;
    end;
  end;
end;

function FindBaddControls(var Audio: TUsbAudioFunction; IsCapture: Boolean;
  out Controls: TUsbAudioPathControls): Boolean;
var
  Index: Integer;
  Mask: LongWord;
begin
  Mask := 0;
  for Index := 0 to Audio.FormatCount - 1 do
    if Audio.Formats[Index].IsCapture = IsCapture then
      if Audio.Formats[Index].Channels = 1 then
        Mask := Mask or 1
      else
        Mask := 3;
  if Mask = 0 then
    Exit(False);
  ZeroMemory(@Controls.Mute, SizeOf(Controls.Mute));
  Controls.Mute.Present := True;
  Controls.Mute.Writeable := True;
  Controls.Mute.IsBoolean := True;
  Controls.Mute.Selector := FeatureMute;
  Controls.Volume := Controls.Mute;
  Controls.Volume.IsBoolean := False;
  Controls.Volume.Selector := FeatureVolume;
  Controls.Volume.ChannelMask := Mask;
  if IsCapture then
    Controls.Mute.Unit_ := 5
  else
    Controls.Mute.Unit_ := 2;
  Controls.Volume.Unit_ := Controls.Mute.Unit_;
  if not ReadControlRange(Audio, Controls.Volume, Controls, IsCapture) then
    Controls.Volume.Present := False;
  Result := True;
end;

function FindAudioPathControls(var Audio: TUsbAudioFunction; IsCapture: Boolean;
  out Controls: TUsbAudioPathControls): Boolean;
var
  Position: LongWord;
  Source: Word;
  Sink: Word;
  Feature: LongWord;
  Best: LongWord;
  BestSource: Word;
  BestSink: Word;
begin
  ZeroMemory(@Controls, SizeOf(Controls));
  if (Audio.Protocol = UsbAudioVersion3) and (Audio.BaddProfile >= Audio3BaddGenericIo) then
  begin
    Result := FindBaddControls(Audio, IsCapture, Controls);
    Exit;
  end;
  Best := 0;
  BestSource := 0;
  BestSink := 0;
  Position := 0;
  repeat
    Position := FindClassDescriptor(Audio, Audio.Alternates[Audio.ControlAlternate].ExtraOffset,
      Audio.Alternates[Audio.ControlAlternate].ExtraLength, Position, AudioOutputTerminal);
    if (Position = 0) or not ValidAudioDescriptor(Audio.Configuration + Position, Audio.Protocol) then
      Continue;
    Sink := ReadLittle16(Audio.Configuration + Position + 4);
    if IsCapture <> (Sink = TerminalUsbStreaming) then
      Continue;
    Source := WalkBack(Audio, Audio.Configuration[Position + 7], 0, Feature);
    if (Source = 0) or (Feature = 0) then
      Continue;
    if IsCapture = (Source = TerminalUsbStreaming) then
      Continue;
    { Prefer a microphone for capture, the first path otherwise. }
    if (Best = 0) or (IsCapture and (Source >= TerminalMicrophoneFirst) and (Source <= TerminalMicrophoneLast) and
       not ((BestSource >= TerminalMicrophoneFirst) and (BestSource <= TerminalMicrophoneLast))) then
    begin
      Best := Feature;
      BestSource := Source;
      BestSink := Sink;
    end;
  until Position = 0;
  if Best = 0 then
    Exit(False);
  Controls.SourceTerminalType := BestSource;
  Controls.SinkTerminalType := BestSink;
  if FeatureControl(Audio, Best, FeatureVolume, Controls.Volume) then
    if not ReadControlRange(Audio, Controls.Volume, Controls, IsCapture) then
      Controls.Volume.Present := False;
  FeatureControl(Audio, Best, FeatureMute, Controls.Mute);
  Result := Controls.Volume.Present or Controls.Mute.Present;
end;

end.
