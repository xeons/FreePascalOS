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
  Paths through one HD Audio codec.

  A codec's audio function group holds widgets wired together by
  connection lists. An output path runs from an audio output converter
  to an output pin; an input path from an input pin to an audio input
  converter; either may pass through one mixer or selector on the way.
  FindOutputPath and FindInputPath look for one, power it up, enable the
  pin and unmute the way through. A pin's configuration may be
  overridden (a machine's fix-ups, Drivers.HdAudio.Fixups, as Linux's
  pin configuration quirks do). Through a THdAudioCodecAccess: plain
  Pascal, played by the host tests.
}
unit Drivers.HdAudio.Codecs;

{$mode objfpc}
{$pointermath on}

interface

uses
  Drivers.HdAudio.Verbs;

const
  MaximumPinOverrides = 8;
  { Configuration default, port connectivity: nothing attached. }
  PortNotConnected = 1;

type
  { A machine's pin configurations, used instead of the codec's. }
  TPinOverride = record
    Pin: LongWord;
    Configuration: LongWord;
  end;
  TPinOverrides = record
    Count: LongInt;
    Items: array[0..MaximumPinOverrides - 1] of TPinOverride;
  end;
  PPinOverrides = ^TPinOverrides;

  { A way through a codec: the converter, the pin, and the mixer or
    selector between them (0 if none). }
  TCodecPath = record
    Converter: LongWord;
    Pin: LongWord;
    Between: LongWord;
    { The converter's amplifier (its volume or gain): its last step, the
      step that is 0 dB and the millibels a step (from its capabilities,
      or the function group's when it has none of its own), and for an
      input converter the connection it takes (its amplifier's index). }
    AmplifierSteps: LongWord;
    AmplifierZeroStep: LongWord;
    AmplifierStepMillibels: LongWord;
    ConnectionIndex: LongWord;
    SupportedRates: LongWord;
  end;

{ The configuration of Pin, the override's if there is one. }
function EffectivePinConfiguration(constref Access: THdAudioCodecAccess; Pin: LongWord;
  Overrides: PPinOverrides): LongWord;
{ Looks through the codec's audio function group for an output path,
  or an input path, and sets it up with stream tag Tag. }
function FindOutputPath(constref Access: THdAudioCodecAccess; Tag: LongWord; Overrides: PPinOverrides;
  out Path: TCodecPath): Boolean;
function FindInputPath(constref Access: THdAudioCodecAccess; Tag: LongWord; Overrides: PPinOverrides;
  out Path: TCodecPath): Boolean;
{ The same for one pin: an output path from Pin (to a converter other
  than Avoid when the pin reaches one, Avoid itself otherwise; 0 avoids
  none), an input path to Pin. }
function FindOutputPathFrom(constref Access: THdAudioCodecAccess; Pin, Avoid, Tag: LongWord; Overrides: PPinOverrides;
  out Path: TCodecPath): Boolean;
function FindInputPathTo(constref Access: THdAudioCodecAccess; Pin, Tag: LongWord; Overrides: PPinOverrides;
  out Path: TCodecPath): Boolean;
{ The pin control an output pin is driven with: out, and the headphone
  amplifier on a headphone jack that has one. }
function OutputPinControl(constref Access: THdAudioCodecAccess; Pin: LongWord; Overrides: PPinOverrides): LongWord;
{ The converter's format and stream tag again (after a stream changed
  or the codec was reset). }
procedure SetConverterStream(constref Access: THdAudioCodecAccess; constref Path: TCodecPath; Tag: LongWord);

implementation

uses
  Runtime.Memory;

const
  MaximumGain = $7F;

type
  TPathKind = (PathOutput, PathInput);

function EffectivePinConfiguration(constref Access: THdAudioCodecAccess; Pin: LongWord;
  Overrides: PPinOverrides): LongWord;
var
  Index: LongInt;
begin
  if Overrides <> nil then
    for Index := 0 to Overrides^.Count - 1 do
      if Overrides^.Items[Index].Pin = Pin then
        Exit(Overrides^.Items[Index].Configuration);
  Result := PinConfiguration(Access, Pin);
end;

function PinIsConnected(constref Access: THdAudioCodecAccess; Pin: LongWord; Overrides: PPinOverrides): Boolean;
begin
  Result := (EffectivePinConfiguration(Access, Pin, Overrides) shr 30) <> PortNotConnected;
end;

{ The connection of From that is a widget of type Wanted (and, for a
  pin, one that can take the path's direction and has something
  attached: an input converter's list often starts with pins its board
  left unconnected), its index in From's list returned too; 0 if none.
  Only (when not 0) is the one wanted, Skip (when not 0) one passed
  over. }
function ConnectedWidget(constref Access: THdAudioCodecAccess; From, Wanted: LongWord; Kind: TPathKind;
  Overrides: PPinOverrides; Only, Skip: LongWord; out Index: LongWord): LongWord;
var
  Position: LongWord;
  Candidate: LongWord;
  PinWanted: LongWord;
begin
  Index := 0;
  if Kind = PathOutput then
    PinWanted := PinCanOutput
  else
    PinWanted := PinCanInput;
  Position := 0;
  while Position < ConnectionCount(Access, From) do
  begin
    Candidate := Connection(Access, From, Position);
    if (Candidate <> 0) and ((Only = 0) or (Candidate = Only)) and (Candidate <> Skip) and
       (WidgetType(Access, Candidate) = Wanted) and
       ((Wanted <> WidgetTypePin) or (((PinCapabilities(Access, Candidate) and PinWanted) <> 0) and
       PinIsConnected(Access, Candidate, Overrides))) then
    begin
      Index := Position;
      Exit(Candidate);
    end;
    Inc(Position);
  end;
  Result := 0;
end;

{ The end of a path that starts at Node: for an output path Node is a
  pin and the end a converter; for an input path Node is an input
  converter and the end a pin. Directly, or through one mixer or
  selector (Middle, with the index of the end in its list). Index is
  the position in Node's list of what comes next. }
function FollowPath(constref Access: THdAudioCodecAccess; Node: LongWord; Kind: TPathKind; Overrides: PPinOverrides;
  Only, Skip: LongWord; out Index, Middle, Inner: LongWord): LongWord;
var
  EndType: LongWord;
  Position: LongWord;
begin
  if Kind = PathOutput then
    EndType := WidgetTypeOutput
  else
    EndType := WidgetTypePin;
  Middle := 0;
  Inner := 0;
  Result := ConnectedWidget(Access, Node, EndType, Kind, Overrides, Only, Skip, Index);
  if Result <> 0 then
    Exit;
  Position := 0;
  while Position < ConnectionCount(Access, Node) do
  begin
    Middle := Connection(Access, Node, Position);
    if (Middle <> 0) and (WidgetType(Access, Middle) in [WidgetTypeMixer, WidgetTypeSelector]) then
    begin
      Result := ConnectedWidget(Access, Middle, EndType, Kind, Overrides, Only, Skip, Inner);
      if Result <> 0 then
      begin
        Index := Position;
        Exit;
      end;
    end;
    Inc(Position);
  end;
  Middle := 0;
  Result := 0;
end;

procedure PowerUp(constref Access: THdAudioCodecAccess; Node: LongWord);
begin
  CodecVerb(Access, Node, VerbSetPowerState, 0);
end;

{ Amplifier capabilities: offset (the 0 dB step) in bits 0-6, the
  number of steps less one in 8-14, the step size in quarter decibels
  less one in 16-22. }
procedure ReadAmplifier(var Path: TCodecPath; Capabilities: LongWord);
begin
  Path.AmplifierZeroStep := Capabilities and $7F;
  Path.AmplifierSteps := (Capabilities shr 8) and $7F;
  Path.AmplifierStepMillibels := (((Capabilities shr 16) and $7F) + 1) * 25;
end;

function OutputPinControl(constref Access: THdAudioCodecAccess; Pin: LongWord; Overrides: PPinOverrides): LongWord;
begin
  Result := PinControlOutput;
  { Linux sets HP_EN on headphone pins that can drive them. }
  if (((EffectivePinConfiguration(Access, Pin, Overrides) shr 20) and $F) = 2) and
     ((PinCapabilities(Access, Pin) and PinCanDriveHeadphones) <> 0) then
    Result := Result or PinControlHeadphone;
end;

procedure SetConverterStream(constref Access: THdAudioCodecAccess; constref Path: TCodecPath; Tag: LongWord);
begin
  CodecVerb(Access, Path.Converter, VerbSetStream, Tag shl 4);
  CodecShortVerb(Access, Path.Converter, VerbSetFormat, FormatStereo16Bit48000);
end;

{ Sets up a path found in Group: unmuted all the way, the converter on
  stream Tag. }
procedure EnablePath(constref Access: THdAudioCodecAccess; Group: LongWord; Kind: TPathKind; Tag: LongWord;
  Overrides: PPinOverrides; Index, Inner: LongWord; var Path: TCodecPath);
var
  Capabilities: LongWord;
begin
  PowerUp(Access, Path.Pin);
  PowerUp(Access, Path.Converter);
  if Kind = PathOutput then
  begin
    CodecVerb(Access, Path.Pin, VerbSetConnectionSelect, Index);
    CodecVerb(Access, Path.Pin, VerbSetPinControl, OutputPinControl(Access, Path.Pin, Overrides));
    CodecVerb(Access, Path.Pin, VerbSetExternalAmplifier, 2);
    CodecShortVerb(Access, Path.Pin, VerbSetAmplifier, AmplifierOutput or AmplifierBothSides or MaximumGain);
    Capabilities := CodecParameter(Access, Path.Converter, ParameterOutputAmplifier);
    if Capabilities = 0 then
      Capabilities := CodecParameter(Access, Group, ParameterOutputAmplifier);
    ReadAmplifier(Path, Capabilities);
  end
  else
  begin
    CodecVerb(Access, Path.Converter, VerbSetConnectionSelect, Index);
    Path.ConnectionIndex := Index;
    CodecVerb(Access, Path.Pin, VerbSetPinControl, PinControlInput);
    CodecShortVerb(Access, Path.Pin, VerbSetAmplifier, AmplifierInput or AmplifierBothSides or MaximumGain);
    Capabilities := CodecParameter(Access, Path.Converter, ParameterInputAmplifier);
    if Capabilities = 0 then
      Capabilities := CodecParameter(Access, Group, ParameterInputAmplifier);
    ReadAmplifier(Path, Capabilities);
  end;
  if Path.Between <> 0 then
  begin
    PowerUp(Access, Path.Between);
    CodecVerb(Access, Path.Between, VerbSetConnectionSelect, Inner);
    CodecShortVerb(Access, Path.Between, VerbSetAmplifier,
      AmplifierOutput or AmplifierInput or AmplifierBothSides or (Inner shl 8) or MaximumGain);
  end;
  CodecVerb(Access, Path.Converter, VerbSetStream, Tag shl 4);
  Path.SupportedRates := CodecParameter(Access, Path.Converter, ParameterPcmRates);
  if Path.SupportedRates = 0 then
    Path.SupportedRates := CodecParameter(Access, Group, ParameterPcmRates);
end;

{ Looks in the audio function group Group for a path of Kind: any, or
  (Pin not 0) the one of that pin, its converter not Skip (0: any). }
function SetUpPath(constref Access: THdAudioCodecAccess; Group: LongWord; Kind: TPathKind; Tag: LongWord;
  Overrides: PPinOverrides; Pin, Skip: LongWord; out Path: TCodecPath): Boolean;
var
  Nodes: LongWord;
  Node: LongWord;
  First: LongWord;
  Index: LongWord;
  Middle: LongWord;
  Inner: LongWord;
  Found: LongWord;
  Step: LongWord;
begin
  Result := False;
  ZeroMemory(@Path, SizeOf(Path));
  Nodes := CodecParameter(Access, Group, ParameterNodeCount);
  First := FirstSubordinate(Nodes);
  PowerUp(Access, Group);
  for Step := 1 to SubordinateCount(Nodes) do
  begin
    Node := First + Step - 1;
    if Kind = PathOutput then
    begin
      { From an output pin back to a converter; digital pins (HDMI,
        S/PDIF) are the digital codec drivers'. }
      if ((Pin <> 0) and (Node <> Pin)) or (WidgetType(Access, Node) <> WidgetTypePin) or
         ((WidgetCapabilities(Access, Node) and WidgetIsDigital) <> 0) or
         ((PinCapabilities(Access, Node) and PinCanOutput) = 0) or not PinIsConnected(Access, Node, Overrides) then
        Continue;
      Found := FollowPath(Access, Node, Kind, Overrides, 0, Skip, Index, Middle, Inner);
      if Found = 0 then
        Continue;
      Path.Pin := Node;
      Path.Converter := Found;
    end
    else
    begin
      { From an input converter back to a pin. }
      if WidgetType(Access, Node) <> WidgetTypeInput then
        Continue;
      Found := FollowPath(Access, Node, Kind, Overrides, Pin, 0, Index, Middle, Inner);
      if (Found = 0) or not PinIsConnected(Access, Found, Overrides) then
        Continue;
      Path.Converter := Node;
      Path.Pin := Found;
    end;
    Path.Between := Middle;
    EnablePath(Access, Group, Kind, Tag, Overrides, Index, Inner, Path);
    Exit(True);
  end;
end;

function FindPath(constref Access: THdAudioCodecAccess; Kind: TPathKind; Tag: LongWord; Overrides: PPinOverrides;
  Pin, Skip: LongWord; out Path: TCodecPath): Boolean;
var
  Group: LongWord;
begin
  ZeroMemory(@Path, SizeOf(Path));
  Group := AudioFunctionGroup(Access);
  Result := (Group <> 0) and SetUpPath(Access, Group, Kind, Tag, Overrides, Pin, Skip, Path);
end;

function FindOutputPath(constref Access: THdAudioCodecAccess; Tag: LongWord; Overrides: PPinOverrides;
  out Path: TCodecPath): Boolean;
begin
  Result := FindPath(Access, PathOutput, Tag, Overrides, 0, 0, Path);
end;

function FindInputPath(constref Access: THdAudioCodecAccess; Tag: LongWord; Overrides: PPinOverrides;
  out Path: TCodecPath): Boolean;
begin
  Result := FindPath(Access, PathInput, Tag, Overrides, 0, 0, Path);
end;

function FindOutputPathFrom(constref Access: THdAudioCodecAccess; Pin, Avoid, Tag: LongWord; Overrides: PPinOverrides;
  out Path: TCodecPath): Boolean;
begin
  Result := ((Avoid <> 0) and FindPath(Access, PathOutput, Tag, Overrides, Pin, Avoid, Path)) or
    FindPath(Access, PathOutput, Tag, Overrides, Pin, 0, Path);
end;

function FindInputPathTo(constref Access: THdAudioCodecAccess; Pin, Tag: LongWord; Overrides: PPinOverrides;
  out Path: TCodecPath): Boolean;
begin
  Result := FindPath(Access, PathInput, Tag, Overrides, Pin, 0, Path);
end;

end.
