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
  An HD Audio codec's jacks: which pins are jacks, what each is for, and
  whether something is plugged in (Linux's sound/hda/common/jack.c and
  the pin labels of auto_parser.c).

  A pin's configuration default says what it is: its port connectivity
  (a jack, a fixed device such as the built-in speakers or microphone,
  both, or nothing), its default device (line out, speaker, headphones,
  microphone, line in, S/PDIF, digital), where it is. A jack's presence
  can be read (Get Pin Sense, its presence bit) when the pin can detect
  it, as Linux's is_jack_detectable decides: the pin's capabilities
  say so and its configuration does not say "no presence detect"; a jack
  that cannot be detected is always taken as present. HDMI and
  DisplayPort pins also say whether the monitor's ELD is valid.

  The codec drivers read the states (from their thread, every second:
  Linux's jack polling, since unsolicited responses need the command
  rings), and keep each as a property of the codec's node
  (jack.headphone = "plugged in"), which posts a property event when it
  changes. Plain Pascal (tools/HdAudioTest).
}
unit Drivers.HdAudio.Jacks;

{$mode objfpc}
{$pointermath on}

interface

uses
  Drivers.HdAudio.Verbs,
  Drivers.HdAudio.Codecs;

const
  MaximumCodecJacks = 12;
  JackNameLength = 32;

  { Port connectivity (configuration default bits 30-31). }
  PortJack = 0;
  PortNone = 1;
  PortFixed = 2;
  PortBoth = 3;
  { Default device (bits 20-23). }
  DeviceLineOut = 0;
  DeviceSpeaker = 1;
  DeviceHeadphones = 2;
  DeviceCd = 3;
  DeviceSpdifOut = 4;
  DeviceDigitalOut = 5;
  DeviceModemLine = 6;
  DeviceModemHandset = 7;
  DeviceLineIn = 8;
  DeviceAux = 9;
  DeviceMicrophone = $A;
  DeviceTelephony = $B;
  DeviceSpdifIn = $C;
  DeviceDigitalIn = $D;
  { Misc (bits 8-11), bit 0: the jack cannot detect presence. }
  MiscNoPresence = 1;

type
  TJackKind = (JackHeadphone, JackMicrophone, JackLineOut, JackLineIn, JackSpeaker, JackInternalMicrophone,
    JackDigitalOut, JackDigitalIn, JackHdmi, JackOther);

  TJackPresence = (JackUnknown, JackAbsent, JackPresent);

  TCodecJack = record
    Pin: LongWord;
    Kind: TJackKind;
    Configuration: LongWord;
    { A jack (not a fixed device). }
    IsJack: Boolean;
    Detectable: Boolean;
    Presence: TJackPresence;
    { HDMI and DisplayPort: the monitor's ELD is valid. }
    EldValid: Boolean;
    { The property's name ("jack.headphone", "jack.line-out-2"). }
    Name: array[0..JackNameLength - 1] of Char;
  end;

  TCodecJacks = record
    Count: LongInt;
    Items: array[0..MaximumCodecJacks - 1] of TCodecJack;
  end;

function PortConnectivity(Configuration: LongWord): LongWord;
function DefaultDevice(Configuration: LongWord): LongWord;
{ What a pin is for, by its configuration and capabilities. }
function JackKindOf(Configuration, PinCapabilities: LongWord): TJackKind;
function JackKindName(Kind: TJackKind): PChar;
{ Linux's is_jack_detectable. }
function JackIsDetectable(Configuration, PinCapabilities: LongWord): Boolean;
{ The codec's pins that are jacks or fixed devices (pins with nothing
  attached are left out), named, their presence not read yet. }
procedure FindCodecJacks(constref Access: THdAudioCodecAccess; Overrides: PPinOverrides; out Jacks: TCodecJacks);
{ Reads Jack's presence (Get Pin Sense); True if it changed. A jack
  that cannot detect presence is present; a fixed device always is. }
function ReadJackPresence(constref Access: THdAudioCodecAccess; var Jack: TCodecJack): Boolean;
{ The property's value: "plugged in", "unplugged", "always on (no
  presence detect)", "built in". }
function JackStateText(constref Jack: TCodecJack): PChar;
{ The jacks that can detect presence (whether a codec needs polling). }
function DetectableJackCount(constref Jacks: TCodecJacks): LongInt;

implementation

uses
  Runtime.Memory,
  Runtime.Text;

function PortConnectivity(Configuration: LongWord): LongWord;
begin
  Result := (Configuration shr 30) and 3;
end;

function DefaultDevice(Configuration: LongWord): LongWord;
begin
  Result := (Configuration shr 20) and $F;
end;

function JackKindOf(Configuration, PinCapabilities: LongWord): TJackKind;
var
  Fixed: Boolean;
begin
  Fixed := PortConnectivity(Configuration) = PortFixed;
  case DefaultDevice(Configuration) of
    DeviceLineOut:
      if Fixed then
        Result := JackSpeaker
      else
        Result := JackLineOut;
    DeviceSpeaker: Result := JackSpeaker;
    DeviceHeadphones: Result := JackHeadphone;
    DeviceSpdifOut, DeviceDigitalOut:
      if (PinCapabilities and (PinIsHdmi or PinIsDisplayPort)) <> 0 then
        Result := JackHdmi
      else
        Result := JackDigitalOut;
    DeviceLineIn, DeviceAux, DeviceCd: Result := JackLineIn;
    DeviceMicrophone:
      if Fixed then
        Result := JackInternalMicrophone
      else
        Result := JackMicrophone;
    DeviceSpdifIn, DeviceDigitalIn: Result := JackDigitalIn;
  else
    Result := JackOther;
  end;
end;

function JackKindName(Kind: TJackKind): PChar;
begin
  case Kind of
    JackHeadphone: Result := 'headphone';
    JackMicrophone: Result := 'microphone';
    JackLineOut: Result := 'line-out';
    JackLineIn: Result := 'line-in';
    JackSpeaker: Result := 'speaker';
    JackInternalMicrophone: Result := 'internal-microphone';
    JackDigitalOut: Result := 'digital-out';
    JackDigitalIn: Result := 'digital-in';
    JackHdmi: Result := 'hdmi';
  else
    Result := 'other';
  end;
end;

function JackIsDetectable(Configuration, PinCapabilities: LongWord): Boolean;
begin
  Result := ((PinCapabilities and PinCanDetectPresence) <> 0) and
    ((((Configuration shr 8) and $F) and MiscNoPresence) = 0) and (PortConnectivity(Configuration) <> PortFixed);
end;

procedure NameJack(var Jacks: TCodecJacks; Index: LongInt);
var
  Same: LongInt;
  Other: LongInt;
  Number: array[0..3] of Char;
begin
  Same := 0;
  for Other := 0 to Index - 1 do
    if Jacks.Items[Other].Kind = Jacks.Items[Index].Kind then
      Inc(Same);
  CopyText(@Jacks.Items[Index].Name[0], 'jack.', JackNameLength);
  CopyText(@Jacks.Items[Index].Name[TextLength(@Jacks.Items[Index].Name[0])], JackKindName(Jacks.Items[Index].Kind),
    JackNameLength - TextLength(@Jacks.Items[Index].Name[0]));
  if Same = 0 then
    Exit;
  Number[0] := '-';
  Number[1] := Char(Ord('1') + (Same mod 9));
  Number[2] := #0;
  CopyText(@Jacks.Items[Index].Name[TextLength(@Jacks.Items[Index].Name[0])], @Number[0],
    JackNameLength - TextLength(@Jacks.Items[Index].Name[0]));
end;

procedure FindCodecJacks(constref Access: THdAudioCodecAccess; Overrides: PPinOverrides; out Jacks: TCodecJacks);
var
  Group: LongWord;
  Nodes: LongWord;
  Step: LongWord;
  Node: LongWord;
  Configuration: LongWord;
  Capabilities: LongWord;
  Jack: ^TCodecJack;
begin
  ZeroMemory(@Jacks, SizeOf(Jacks));
  Group := AudioFunctionGroup(Access);
  if Group = 0 then
    Exit;
  Nodes := CodecParameter(Access, Group, ParameterNodeCount);
  for Step := 1 to SubordinateCount(Nodes) do
  begin
    Node := FirstSubordinate(Nodes) + Step - 1;
    if (WidgetType(Access, Node) <> WidgetTypePin) or (Jacks.Count >= MaximumCodecJacks) then
      Continue;
    Configuration := EffectivePinConfiguration(Access, Node, Overrides);
    if PortConnectivity(Configuration) = PortNone then
      Continue;
    Capabilities := PinCapabilities(Access, Node);
    Jack := @Jacks.Items[Jacks.Count];
    Jack^.Pin := Node;
    Jack^.Configuration := Configuration;
    Jack^.Kind := JackKindOf(Configuration, Capabilities);
    Jack^.IsJack := PortConnectivity(Configuration) <> PortFixed;
    Jack^.Detectable := JackIsDetectable(Configuration, Capabilities);
    Jack^.Presence := JackUnknown;
    NameJack(Jacks, Jacks.Count);
    Inc(Jacks.Count);
  end;
end;

function ReadJackPresence(constref Access: THdAudioCodecAccess; var Jack: TCodecJack): Boolean;
var
  Sense: LongWord;
  Presence: TJackPresence;
  EldValid: Boolean;
begin
  EldValid := Jack.EldValid;
  if not Jack.Detectable then
    Presence := JackPresent
  else
  begin
    Sense := CodecVerb(Access, Jack.Pin, VerbGetPinSense, 0);
    if (Sense and PinSensePresence) <> 0 then
      Presence := JackPresent
    else
      Presence := JackAbsent;
    EldValid := (Jack.Kind = JackHdmi) and ((Sense and PinSenseEldValid) <> 0);
  end;
  Result := (Presence <> Jack.Presence) or (EldValid <> Jack.EldValid);
  Jack.Presence := Presence;
  Jack.EldValid := EldValid;
end;

function JackStateText(constref Jack: TCodecJack): PChar;
begin
  if not Jack.IsJack then
    Exit('built in');
  if not Jack.Detectable then
    Exit('always on (no presence detect)');
  case Jack.Presence of
    JackPresent:
      if Jack.Kind = JackHdmi then
      begin
        if Jack.EldValid then
          Result := 'monitor with audio'
        else
          Result := 'monitor'
      end
      else
        Result := 'plugged in';
    JackAbsent: Result := 'unplugged';
  else
    Result := 'not read yet';
  end;
end;

function DetectableJackCount(constref Jacks: TCodecJacks): LongInt;
var
  Index: LongInt;
begin
  Result := 0;
  for Index := 0 to Jacks.Count - 1 do
    if Jacks.Items[Index].Detectable then
      Inc(Result);
end;

end.
