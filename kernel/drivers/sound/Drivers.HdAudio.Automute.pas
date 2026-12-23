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
  An analog codec's output pins and their automute, as Linux's generic
  parser does it (sound/hda/codecs/generic.c: the auto pin
  configuration's line-out, speaker and headphone pins;
  check_auto_mute_availability, snd_hda_gen_update_outputs,
  do_automute).

  Every connected analog output pin gets a path, all on the output's
  one stream: the first of the line outs (or, with none, the speakers,
  or the headphones: Linux's line_out_type) is the primary, the others
  take a converter of their own when their pin reaches one. With two
  kinds of output and a headphone jack that detects presence, plugging
  headphones mutes the speakers (their pin control 0, the external
  amplifier off) and the line outs; with speakers beside them, a line
  out that detects presence mutes the speakers too. Plain Pascal
  (tools/HdAudioTest).
}
unit Drivers.HdAudio.Automute;

{$mode objfpc}

interface

uses
  Drivers.HdAudio.Verbs,
  Drivers.HdAudio.Codecs,
  Drivers.HdAudio.Jacks;

const
  MaximumOutputPins = 6;
  PinHasExternalAmplifier = $10000;

type
  TOutputRole = (OutputLineOut, OutputSpeaker, OutputHeadphone);

  TOutputPin = record
    Path: TCodecPath;
    Role: TOutputRole;
    Detectable: Boolean;
    { Its pin control when playing (Linux's pin target). }
    Control: LongWord;
    HasExternalAmplifier: Boolean;
    Muted: Boolean;
  end;

  TCodecOutputs = record
    Count: LongInt;
    { Items[0] is the primary (its converter the output's volume). }
    Items: array[0..MaximumOutputPins - 1] of TOutputPin;
    { What the board allows (check_auto_mute_availability). }
    DetectHeadphone: Boolean;
    DetectLineOut: Boolean;
    AutomuteSpeaker: Boolean;
    AutomuteLineOut: Boolean;
    { What the jacks say now. }
    HeadphonePresent: Boolean;
    LineOutPresent: Boolean;
  end;

{ Sets up every analog output pin's path on stream Tag; False if there
  is none. }
function FindCodecOutputs(constref Access: THdAudioCodecAccess; Tag: LongWord; Overrides: PPinOverrides;
  out Outputs: TCodecOutputs): Boolean;
{ The converters' stream again (each converter once). }
procedure SetOutputsStream(constref Access: THdAudioCodecAccess; constref Outputs: TCodecOutputs; Tag: LongWord);
{ Each distinct converter's amplifier gets Value (a Set Amplifier payload
  without the side and direction bits). }
procedure SetOutputsAmplifier(constref Access: THdAudioCodecAccess; constref Outputs: TCodecOutputs; Value: LongWord);
{ The headphone and line-out jacks' presence from Jacks (a headphone pin
  that cannot detect presence counts as absent, as Linux's
  detect_jacks skips it). }
procedure ReadOutputJacks(var Outputs: TCodecOutputs; constref Jacks: TCodecJacks);
{ Mutes and unmutes the pins for the jacks' presence (Linux's
  update_outputs): Speaker muted when headphones or a detecting line
  out are in, line outs when headphones are. Returns True if a pin
  changed. }
function UpdateAutomute(constref Access: THdAudioCodecAccess; var Outputs: TCodecOutputs): Boolean;
function OutputRoleName(Role: TOutputRole): PChar;

implementation

uses
  Runtime.Memory;

function RoleOf(Configuration: LongWord; out Role: TOutputRole): Boolean;
begin
  Result := True;
  case DefaultDevice(Configuration) of
    DeviceLineOut: Role := OutputLineOut;
    DeviceSpeaker: Role := OutputSpeaker;
    DeviceHeadphones: Role := OutputHeadphone;
  else
    Result := False;
  end;
end;

function OutputRoleName(Role: TOutputRole): PChar;
begin
  case Role of
    OutputLineOut: Result := 'line out';
    OutputSpeaker: Result := 'speaker';
  else
    Result := 'headphones';
  end;
end;

function HasRole(constref Outputs: TCodecOutputs; Role: TOutputRole): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to Outputs.Count - 1 do
    if Outputs.Items[Index].Role = Role then
      Exit(True);
  Result := False;
end;

{ The connected analog output pins of Role, in node order, each set up
  on its own converter where it can be. }
procedure AddPinsOf(constref Access: THdAudioCodecAccess; Group, Tag: LongWord; Overrides: PPinOverrides;
  Role: TOutputRole; var Outputs: TCodecOutputs);
var
  Nodes: LongWord;
  Step: LongWord;
  Node: LongWord;
  Configuration: LongWord;
  Capabilities: LongWord;
  PinRole: TOutputRole;
  Avoid: LongWord;
  Item: ^TOutputPin;
begin
  Nodes := CodecParameter(Access, Group, ParameterNodeCount);
  for Step := 1 to SubordinateCount(Nodes) do
  begin
    if Outputs.Count >= MaximumOutputPins then
      Exit;
    Node := FirstSubordinate(Nodes) + Step - 1;
    if (WidgetType(Access, Node) <> WidgetTypePin) or ((WidgetCapabilities(Access, Node) and WidgetIsDigital) <> 0) then
      Continue;
    Capabilities := PinCapabilities(Access, Node);
    Configuration := EffectivePinConfiguration(Access, Node, Overrides);
    if ((Capabilities and PinCanOutput) = 0) or (PortConnectivity(Configuration) = PortNone) or
       not RoleOf(Configuration, PinRole) or (PinRole <> Role) then
      Continue;
    Avoid := 0;
    if Outputs.Count > 0 then
      Avoid := Outputs.Items[0].Path.Converter;
    Item := @Outputs.Items[Outputs.Count];
    if not FindOutputPathFrom(Access, Node, Avoid, Tag, Overrides, Item^.Path) then
      Continue;
    Item^.Role := Role;
    Item^.Detectable := JackIsDetectable(Configuration, Capabilities);
    Item^.Control := OutputPinControl(Access, Node, Overrides);
    Item^.HasExternalAmplifier := (Capabilities and PinHasExternalAmplifier) <> 0;
    Item^.Muted := False;
    Inc(Outputs.Count);
  end;
end;

function FindCodecOutputs(constref Access: THdAudioCodecAccess; Tag: LongWord; Overrides: PPinOverrides;
  out Outputs: TCodecOutputs): Boolean;
var
  Group: LongWord;
  Kinds: LongInt;
  Index: LongInt;
begin
  ZeroMemory(@Outputs, SizeOf(Outputs));
  Group := AudioFunctionGroup(Access);
  if Group = 0 then
    Exit(False);
  AddPinsOf(Access, Group, Tag, Overrides, OutputLineOut, Outputs);
  AddPinsOf(Access, Group, Tag, Overrides, OutputSpeaker, Outputs);
  AddPinsOf(Access, Group, Tag, Overrides, OutputHeadphone, Outputs);
  Result := Outputs.Count > 0;
  if not Result then
    Exit;
  { check_auto_mute_availability: two kinds of output at least. }
  Kinds := Ord(HasRole(Outputs, OutputLineOut)) + Ord(HasRole(Outputs, OutputSpeaker)) +
    Ord(HasRole(Outputs, OutputHeadphone));
  if Kinds < 2 then
    Exit;
  for Index := 0 to Outputs.Count - 1 do
    if (Outputs.Items[Index].Role = OutputHeadphone) and Outputs.Items[Index].Detectable then
      Outputs.DetectHeadphone := True;
  if HasRole(Outputs, OutputLineOut) then
  begin
    if HasRole(Outputs, OutputSpeaker) then
      for Index := 0 to Outputs.Count - 1 do
        if (Outputs.Items[Index].Role = OutputLineOut) and Outputs.Items[Index].Detectable then
          Outputs.DetectLineOut := True;
    Outputs.AutomuteLineOut := Outputs.DetectHeadphone;
  end;
  Outputs.AutomuteSpeaker := HasRole(Outputs, OutputSpeaker) and (Outputs.DetectHeadphone or Outputs.DetectLineOut);
end;

function ConverterSeen(constref Outputs: TCodecOutputs; Before: LongInt): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to Before - 1 do
    if Outputs.Items[Index].Path.Converter = Outputs.Items[Before].Path.Converter then
      Exit(True);
  Result := False;
end;

procedure SetOutputsStream(constref Access: THdAudioCodecAccess; constref Outputs: TCodecOutputs; Tag: LongWord);
var
  Index: LongInt;
begin
  for Index := 0 to Outputs.Count - 1 do
    if not ConverterSeen(Outputs, Index) then
      SetConverterStream(Access, Outputs.Items[Index].Path, Tag);
end;

procedure SetOutputsAmplifier(constref Access: THdAudioCodecAccess; constref Outputs: TCodecOutputs; Value: LongWord);
var
  Index: LongInt;
begin
  for Index := 0 to Outputs.Count - 1 do
    if not ConverterSeen(Outputs, Index) then
      CodecShortVerb(Access, Outputs.Items[Index].Path.Converter, VerbSetAmplifier,
        AmplifierOutput or AmplifierBothSides or Value);
end;

function JackPresentAt(constref Jacks: TCodecJacks; Pin: LongWord): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to Jacks.Count - 1 do
    if Jacks.Items[Index].Pin = Pin then
      Exit(Jacks.Items[Index].Detectable and (Jacks.Items[Index].Presence = JackPresent));
  Result := False;
end;

procedure ReadOutputJacks(var Outputs: TCodecOutputs; constref Jacks: TCodecJacks);
var
  Index: LongInt;
begin
  Outputs.HeadphonePresent := False;
  Outputs.LineOutPresent := False;
  for Index := 0 to Outputs.Count - 1 do
    if JackPresentAt(Jacks, Outputs.Items[Index].Path.Pin) then
      case Outputs.Items[Index].Role of
        OutputHeadphone: Outputs.HeadphonePresent := True;
        OutputLineOut: if Outputs.DetectLineOut then Outputs.LineOutPresent := True;
      end;
end;

{ do_automute for one pin: pin control 0 (or its target) and the
  external amplifier (set_pin_eapd: 2 on, 0 off, pins that have one). }
function MutePin(constref Access: THdAudioCodecAccess; var Item: TOutputPin; Mute: Boolean): Boolean;
begin
  Result := Item.Muted <> Mute;
  if not Result then
    Exit;
  Item.Muted := Mute;
  if Mute then
    CodecVerb(Access, Item.Path.Pin, VerbSetPinControl, 0)
  else
    CodecVerb(Access, Item.Path.Pin, VerbSetPinControl, Item.Control);
  if Item.HasExternalAmplifier then
    if Mute then
      CodecVerb(Access, Item.Path.Pin, VerbSetExternalAmplifier, 0)
    else
      CodecVerb(Access, Item.Path.Pin, VerbSetExternalAmplifier, 2);
end;

function UpdateAutomute(constref Access: THdAudioCodecAccess; var Outputs: TCodecOutputs): Boolean;
var
  Index: LongInt;
  SpeakerMuted: Boolean;
  LineOutMuted: Boolean;
begin
  Result := False;
  SpeakerMuted := Outputs.AutomuteSpeaker and (Outputs.HeadphonePresent or Outputs.LineOutPresent);
  LineOutMuted := Outputs.AutomuteLineOut and Outputs.HeadphonePresent;
  for Index := 0 to Outputs.Count - 1 do
    case Outputs.Items[Index].Role of
      OutputSpeaker: if MutePin(Access, Outputs.Items[Index], SpeakerMuted) then Result := True;
      OutputLineOut: if MutePin(Access, Outputs.Items[Index], LineOutMuted) then Result := True;
    end;
end;

end.
