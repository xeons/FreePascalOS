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
  The headset mode of a Realtek combo jack (headphones and a headset
  microphone on one four-pole jack), as Linux programs it
  (sound/hda/codecs/realtek/realtek.c: alc_update_headset_mode and the
  alc_headset_mode_* coefficient tables), for the codecs the machines
  here have: the ALC225 family (ALC215, ALC225, ALC285, ALC289, ALC295,
  ALC299; the Framework laptops' ALC295 with
  ALC269_FIXUP_HEADSET_MODE_NO_HP_MIC).

  The jack's mode follows the headphone pin's presence and the input
  chosen: unplugged (the combo jack's detection circuit armed, the
  headphone amplifier off), headset (the plug's pole order measured
  once, CTIA as Apple's or OMTP as older phones', and the microphone
  pole and ground switched for it), or headphones (a three-pole plug,
  or the input on another microphone). The steps, delays included, are
  Linux's; a machine without a headphone microphone (the NO_HP_MIC
  fix-up) never takes Linux's mic-in mode, so it is not here. Plain
  Pascal (tools/HdAudioTest), sleeping through a Delay routine.
}
unit Drivers.HdAudio.HeadsetMode;

{$mode objfpc}

interface

uses
  Drivers.HdAudio.Verbs;

const
  RealtekCoefficientNode = $20;
  RealtekExtraCoefficientNode = $57;
  { Linux's helpers drive this pin, whatever the board's headphone pin. }
  RealtekHeadphonePin = $21;

type
  TDelayRoutine = procedure(Milliseconds: LongWord);

  THeadsetMode = (HeadsetModeUnknown, HeadsetModeUnplugged, HeadsetModeHeadset, HeadsetModeHeadphone);
  THeadsetPlug = (HeadsetPlugUnknown, HeadsetPlugCtia, HeadsetPlugOmtp);

  TRealtekHeadset = record
    HeadphonePin: LongWord;
    MicrophonePin: LongWord;
    Mode: THeadsetMode;
    Plug: THeadsetPlug;
    Delay: TDelayRoutine;
  end;

{ The codec (its Realtek device id) has a headset mode here. }
function HasRealtekHeadsetMode(DeviceId: Word): Boolean;
procedure SetUpRealtekHeadset(out Headset: TRealtekHeadset; HeadphonePin, MicrophonePin: LongWord;
  Delay: TDelayRoutine);
{ alc_update_headset_mode: the mode for the headphone pin's presence
  and whether the input is the headset microphone; True if it changed
  (the caller's automute follows, as Linux's update_outputs). }
function UpdateRealtekHeadset(constref Access: THdAudioCodecAccess; var Headset: TRealtekHeadset;
  HeadphonePresent, MicrophoneSelected: Boolean): Boolean;
{ After a reset (resume): the mode is programmed again at the next
  update. }
procedure ForgetRealtekHeadset(var Headset: TRealtekHeadset);
function HeadsetModeName(Mode: THeadsetMode): PChar;
function HeadsetPlugName(Plug: THeadsetPlug): PChar;

{ Realtek's processing coefficients (Linux's alc_read_coefex_idx,
  alc_write_coefex_idx, alc_update_coefex_idx). }
function ReadCoefficient(constref Access: THdAudioCodecAccess; Node, Index: LongWord): LongWord;
procedure WriteCoefficient(constref Access: THdAudioCodecAccess; Node, Index, Value: LongWord);
procedure UpdateCoefficient(constref Access: THdAudioCodecAccess; Node, Index, Mask, Bits: LongWord);

implementation

const
  VerbSetCoefficientIndex = $5;
  VerbGetProcessingCoefficient = $C;
  VerbSetProcessingCoefficient = $4;
  { Mask of a step that writes (Linux's WRITE_COEF). }
  WriteWhole = $FFFF;
  HeadphoneDelayMilliseconds = 75;
  AmplifierOutMute = $B080;
  AmplifierOutUnmute = $B000;

type
  TCoefficientStep = record
    Node: Byte;
    Index: Byte;
    Mask: Word;
    Value: Word;
  end;

const
  { alc225_pre_hsmode. }
  PreHeadsetSteps: array[0..6] of TCoefficientStep = (
    (Node: $20; Index: $4A; Mask: 1 shl 8; Value: 0),
    (Node: $57; Index: $05; Mask: 1 shl 14; Value: 0),
    (Node: $20; Index: $63; Mask: 3 shl 14; Value: 3 shl 14),
    (Node: $20; Index: $4A; Mask: 3 shl 4; Value: 2 shl 4),
    (Node: $20; Index: $4A; Mask: 3 shl 10; Value: 3 shl 10),
    (Node: $20; Index: $45; Mask: $3F shl 10; Value: $34 shl 10),
    (Node: $20; Index: $4A; Mask: 3 shl 10; Value: 0));
  { alc_headset_mode_unplugged, coef0225. }
  UnpluggedSteps: array[0..0] of TCoefficientStep = (
    (Node: $20; Index: $63; Mask: 3 shl 14; Value: 0));
  { alc_headset_mode_default, coef0225. }
  HeadphoneSteps: array[0..5] of TCoefficientStep = (
    (Node: $20; Index: $45; Mask: $3F shl 10; Value: $30 shl 10),
    (Node: $20; Index: $45; Mask: $3F shl 10; Value: $31 shl 10),
    (Node: $20; Index: $49; Mask: 3 shl 8; Value: 0),
    (Node: $20; Index: $4A; Mask: 3 shl 4; Value: 3 shl 4),
    (Node: $20; Index: $63; Mask: 3 shl 14; Value: 0),
    (Node: $20; Index: $67; Mask: $F000; Value: $3000));
  { alc_headset_mode_ctia, coef0225_1 and coef0225_2 (coefficient 45h
    bit 9 set). }
  CtiaSteps: array[0..1] of TCoefficientStep = (
    (Node: $20; Index: $45; Mask: $3F shl 10; Value: $35 shl 10),
    (Node: $20; Index: $63; Mask: 3 shl 14; Value: 2 shl 14));
  CtiaSteps2: array[0..1] of TCoefficientStep = (
    (Node: $20; Index: $45; Mask: $3F shl 10; Value: $35 shl 10),
    (Node: $20; Index: $63; Mask: 3 shl 14; Value: 1 shl 14));
  { alc_headset_mode_omtp, coef0225. }
  OmtpSteps: array[0..1] of TCoefficientStep = (
    (Node: $20; Index: $45; Mask: $3F shl 10; Value: $39 shl 10),
    (Node: $20; Index: $63; Mask: 3 shl 14; Value: 2 shl 14));

function HasRealtekHeadsetMode(DeviceId: Word): Boolean;
begin
  case DeviceId of
    $0215, $0225, $0285, $0289, $0295, $0299: Result := True;
  else
    Result := False;
  end;
end;

function ReadCoefficient(constref Access: THdAudioCodecAccess; Node, Index: LongWord): LongWord;
begin
  CodecShortVerb(Access, Node, VerbSetCoefficientIndex, Index);
  Result := CodecShortVerb(Access, Node, VerbGetProcessingCoefficient, 0);
end;

procedure WriteCoefficient(constref Access: THdAudioCodecAccess; Node, Index, Value: LongWord);
begin
  CodecShortVerb(Access, Node, VerbSetCoefficientIndex, Index);
  CodecShortVerb(Access, Node, VerbSetProcessingCoefficient, Value and $FFFF);
end;

procedure UpdateCoefficient(constref Access: THdAudioCodecAccess; Node, Index, Mask, Bits: LongWord);
var
  Value: LongWord;
begin
  Value := ReadCoefficient(Access, Node, Index);
  if Value = $FFFFFFFF then
    Exit;
  WriteCoefficient(Access, Node, Index, (Value and not Mask) or Bits);
end;

{ alc_process_coef_fw. }
procedure RunSteps(constref Access: THdAudioCodecAccess; const Steps: array of TCoefficientStep);
var
  Index: LongInt;
begin
  for Index := 0 to High(Steps) do
    if Steps[Index].Mask = WriteWhole then
      WriteCoefficient(Access, Steps[Index].Node, Steps[Index].Index, Steps[Index].Value)
    else
      UpdateCoefficient(Access, Steps[Index].Node, Steps[Index].Index, Steps[Index].Mask, Steps[Index].Value);
end;

procedure Pause(constref Headset: TRealtekHeadset; Milliseconds: LongWord);
begin
  if Assigned(Headset.Delay) then
    Headset.Delay(Milliseconds);
end;

{ alc_hp_mute_disable and alc_hp_enable_unmute. }
procedure HeadphoneOff(constref Access: THdAudioCodecAccess; constref Headset: TRealtekHeadset);
begin
  CodecShortVerb(Access, RealtekHeadphonePin, VerbSetAmplifier, AmplifierOutMute);
  Pause(Headset, HeadphoneDelayMilliseconds);
  CodecVerb(Access, RealtekHeadphonePin, VerbSetPinControl, 0);
  Pause(Headset, HeadphoneDelayMilliseconds);
end;

procedure HeadphoneOn(constref Access: THdAudioCodecAccess; constref Headset: TRealtekHeadset);
begin
  CodecVerb(Access, RealtekHeadphonePin, VerbSetPinControl, PinControlOutput);
  Pause(Headset, HeadphoneDelayMilliseconds);
  CodecShortVerb(Access, RealtekHeadphonePin, VerbSetAmplifier, AmplifierOutUnmute);
  Pause(Headset, HeadphoneDelayMilliseconds);
end;

function PoleSenseIsCtiaPattern(constref Access: THdAudioCodecAccess): Boolean;
begin
  Result := (ReadCoefficient(Access, RealtekCoefficientNode, $46) and $00F0) = $00F0;
end;

{ alc_determine_headset_type for the ALC225 family. }
function DeterminePlug(constref Access: THdAudioCodecAccess; constref Headset: TRealtekHeadset): THeadsetPlug;
var
  IsCtia: Boolean;
  SenseBit: Boolean;
begin
  RunSteps(Access, PreHeadsetSteps);
  UpdateCoefficient(Access, RealtekCoefficientNode, $67, $F000, $1000);
  SenseBit := (ReadCoefficient(Access, RealtekCoefficientNode, $45) and (1 shl 9)) <> 0;
  UpdateCoefficient(Access, RealtekCoefficientNode, $45, $3F shl 10, $34 shl 10);
  if SenseBit then
    UpdateCoefficient(Access, RealtekCoefficientNode, $49, 3 shl 8, 2 shl 8)
  else
    UpdateCoefficient(Access, RealtekCoefficientNode, $49, 3 shl 8, 1 shl 8);
  Pause(Headset, 800);
  IsCtia := PoleSenseIsCtiaPattern(Access);
  if not IsCtia then
  begin
    UpdateCoefficient(Access, RealtekCoefficientNode, $45, $3F shl 10, $38 shl 10);
    UpdateCoefficient(Access, RealtekCoefficientNode, $49, 3 shl 8, 1 shl 8);
    Pause(Headset, 100);
    IsCtia := not PoleSenseIsCtiaPattern(Access);
  end;
  UpdateCoefficient(Access, RealtekCoefficientNode, $4A, 7 shl 6, 7 shl 6);
  UpdateCoefficient(Access, RealtekCoefficientNode, $4A, 3 shl 4, 3 shl 4);
  UpdateCoefficient(Access, RealtekCoefficientNode, $67, $F000, $3000);
  if IsCtia then
    Result := HeadsetPlugCtia
  else
    Result := HeadsetPlugOmtp;
end;

procedure SetUpRealtekHeadset(out Headset: TRealtekHeadset; HeadphonePin, MicrophonePin: LongWord;
  Delay: TDelayRoutine);
begin
  Headset.HeadphonePin := HeadphonePin;
  Headset.MicrophonePin := MicrophonePin;
  Headset.Mode := HeadsetModeUnknown;
  Headset.Plug := HeadsetPlugUnknown;
  Headset.Delay := Delay;
end;

procedure ForgetRealtekHeadset(var Headset: TRealtekHeadset);
begin
  Headset.Mode := HeadsetModeUnknown;
  Headset.Plug := HeadsetPlugUnknown;
end;

function UpdateRealtekHeadset(constref Access: THdAudioCodecAccess; var Headset: TRealtekHeadset;
  HeadphonePresent, MicrophoneSelected: Boolean): Boolean;
var
  Wanted: THeadsetMode;
begin
  if not HeadphonePresent then
    Wanted := HeadsetModeUnplugged
  else if MicrophoneSelected then
    Wanted := HeadsetModeHeadset
  else
    Wanted := HeadsetModeHeadphone;
  Result := Wanted <> Headset.Mode;
  if not Result then
    Exit;
  case Wanted of
    HeadsetModeUnplugged:
      begin
        HeadphoneOff(Access, Headset);
        RunSteps(Access, PreHeadsetSteps);
        RunSteps(Access, UnpluggedSteps);
        { The next plug is measured again. }
        Headset.Plug := HeadsetPlugUnknown;
      end;
    HeadsetModeHeadset:
      begin
        if Headset.Plug = HeadsetPlugUnknown then
          Headset.Plug := DeterminePlug(Access, Headset);
        if Headset.Plug = HeadsetPlugCtia then
        begin
          if (ReadCoefficient(Access, RealtekCoefficientNode, $45) and (1 shl 9)) <> 0 then
            RunSteps(Access, CtiaSteps2)
          else
            RunSteps(Access, CtiaSteps);
        end
        else
          RunSteps(Access, OmtpSteps);
        HeadphoneOn(Access, Headset);
      end;
    HeadsetModeHeadphone:
      begin
        RunSteps(Access, PreHeadsetSteps);
        RunSteps(Access, HeadphoneSteps);
        HeadphoneOn(Access, Headset);
      end;
  end;
  CodecVerb(Access, Headset.HeadphonePin, VerbSetPinControl, PinControlOutput or PinControlHeadphone);
  Headset.Mode := Wanted;
end;

function HeadsetModeName(Mode: THeadsetMode): PChar;
begin
  case Mode of
    HeadsetModeUnplugged: Result := 'unplugged';
    HeadsetModeHeadset: Result := 'headset';
    HeadsetModeHeadphone: Result := 'headphones';
  else
    Result := 'not set yet';
  end;
end;

function HeadsetPlugName(Plug: THeadsetPlug): PChar;
begin
  case Plug of
    HeadsetPlugCtia: Result := 'CTIA';
    HeadsetPlugOmtp: Result := 'OMTP';
  else
    Result := 'not measured';
  end;
end;

end.
