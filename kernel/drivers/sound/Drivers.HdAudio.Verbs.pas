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
  Talking to one HD Audio codec: its verbs and parameters (the HD Audio
  specification, section 7; Linux's include/sound/hda_verbs.h).

  A codec driver holds a THdAudioCodecAccess: the codec's address on the
  link and the routine that sends a command and returns the codec's
  response (the controller's, handed down through the codec's sub-node:
  Drivers.HdAudio.Bus). Everything here goes through it, so the host
  tests (tools/HdAudioTest) play a codec. Plain Pascal.
}
unit Drivers.HdAudio.Verbs;

{$mode objfpc}
{$pointermath on}

interface

const
  { Twelve-bit verbs (eight-bit payload). }
  VerbGetParameter = $F00;
  VerbGetConnectionList = $F02;
  VerbGetPinSense = $F09;
  VerbGetConfiguration = $F1C;
  VerbGetSubsystemId = $F20;
  VerbGetEldData = $F2F;
  VerbSetConnectionSelect = $701;
  VerbSetPowerState = $705;
  VerbSetStream = $706;
  VerbSetPinControl = $707;
  VerbSetUnsolicited = $708;
  VerbSetExternalAmplifier = $70C;
  VerbSetDigitalConverter = $70D;
  VerbSetChannelCount = $72D;
  { Four-bit verbs (sixteen-bit payload). }
  VerbSetFormat = $2;
  VerbSetAmplifier = $3;

  ParameterVendorId = $00;
  ParameterRevisionId = $02;
  ParameterNodeCount = $04;
  ParameterFunctionType = $05;
  ParameterWidgetCapabilities = $09;
  ParameterPcmRates = $0A;
  ParameterPinCapabilities = $0C;
  ParameterInputAmplifier = $0D;
  ParameterConnectionListLength = $0E;
  ParameterOutputAmplifier = $12;

  FunctionTypeAudio = 1;
  FunctionTypeModem = 2;

  WidgetTypeOutput = 0;
  WidgetTypeInput = 1;
  WidgetTypeMixer = 2;
  WidgetTypeSelector = 3;
  WidgetTypePin = 4;
  { Widget capabilities. }
  WidgetCanSendUnsolicited = $80;
  WidgetIsDigital = $200;
  { Pin capabilities. }
  PinCanDetectPresence = $4;
  PinCanDriveHeadphones = $8;
  PinCanOutput = $10;
  PinCanInput = $20;
  PinIsHdmi = $80;
  PinIsDisplayPort = $1000000;
  { Pin control. }
  PinControlInput = $20;
  PinControlOutput = $40;
  PinControlHeadphone = $80;
  { Pin sense. }
  PinSensePresence = LongWord($80000000);
  PinSenseEldValid = $40000000;
  { The digital converter's control 1: digital output on. }
  DigitalConverterEnable = 1;

  AmplifierOutput = $8000;
  AmplifierInput = $4000;
  AmplifierBothSides = $3000;
  AmplifierMute = $80;
  RateBit48000 = $40;
  { Sixteen-bit stereo at 48 kHz (the stream format the converters and
    streams carry). }
  FormatStereo16Bit48000 = $0011;

  { A node number is eight bits in a verb. }
  MaximumNodeId = $FF;
  MaximumCodecAddress = 14;

type
  { Sends Command (address, node, verb and payload in one word) and
    returns the codec's response; False if it did not answer. }
  THdAudioCommandRoutine = function(Context: Pointer; Command: LongWord; out Response: LongWord): Boolean;

  THdAudioCodecAccess = record
    Context: Pointer;
    Command: THdAudioCommandRoutine;
    { The codec's address on the link (0-14). }
    Address: LongWord;
  end;

{ A twelve-bit verb with an eight-bit payload to Node; 0 if no answer. }
function CodecVerb(constref Access: THdAudioCodecAccess; Node, VerbId, Payload: LongWord): LongWord;
{ A four-bit verb with a sixteen-bit payload. }
function CodecShortVerb(constref Access: THdAudioCodecAccess; Node, VerbId, Payload: LongWord): LongWord;
function CodecParameter(constref Access: THdAudioCodecAccess; Node, Which: LongWord): LongWord;
function WidgetType(constref Access: THdAudioCodecAccess; Node: LongWord): LongWord;
function WidgetCapabilities(constref Access: THdAudioCodecAccess; Node: LongWord): LongWord;
function PinCapabilities(constref Access: THdAudioCodecAccess; Node: LongWord): LongWord;
function PinConfiguration(constref Access: THdAudioCodecAccess; Node: LongWord): LongWord;
function ConnectionCount(constref Access: THdAudioCodecAccess; Node: LongWord): LongWord;
{ Entry Index of Node's connection list (short or long form), 0 if
  none. }
function Connection(constref Access: THdAudioCodecAccess; Node, Index: LongWord): LongWord;

{ The "subordinate node count" answer (first node in bits 16-23, count
  in bits 0-7): the nodes it names are walked only as far as a node
  number fits a verb (to 255), and a count of 0 walks none. }
function FirstSubordinate(Nodes: LongWord): LongWord;
function SubordinateCount(Nodes: LongWord): LongWord;
{ The codec's first audio function group, 0 if it has none (a modem). }
function AudioFunctionGroup(constref Access: THdAudioCodecAccess): LongWord;

implementation

function CodecVerb(constref Access: THdAudioCodecAccess; Node, VerbId, Payload: LongWord): LongWord;
begin
  if not Access.Command(Access.Context, (Access.Address shl 28) or ((Node and $FF) shl 20) or
     ((VerbId and $FFF) shl 8) or (Payload and $FF), Result) then
    Result := 0;
end;

function CodecShortVerb(constref Access: THdAudioCodecAccess; Node, VerbId, Payload: LongWord): LongWord;
begin
  if not Access.Command(Access.Context, (Access.Address shl 28) or ((Node and $FF) shl 20) or
     ((VerbId and $F) shl 16) or (Payload and $FFFF), Result) then
    Result := 0;
end;

function CodecParameter(constref Access: THdAudioCodecAccess; Node, Which: LongWord): LongWord;
begin
  Result := CodecVerb(Access, Node, VerbGetParameter, Which);
end;

function WidgetCapabilities(constref Access: THdAudioCodecAccess; Node: LongWord): LongWord;
begin
  Result := CodecParameter(Access, Node, ParameterWidgetCapabilities);
end;

function WidgetType(constref Access: THdAudioCodecAccess; Node: LongWord): LongWord;
begin
  Result := (WidgetCapabilities(Access, Node) shr 20) and $F;
end;

function PinCapabilities(constref Access: THdAudioCodecAccess; Node: LongWord): LongWord;
begin
  Result := CodecParameter(Access, Node, ParameterPinCapabilities);
end;

function PinConfiguration(constref Access: THdAudioCodecAccess; Node: LongWord): LongWord;
begin
  Result := CodecVerb(Access, Node, VerbGetConfiguration, 0);
end;

function ConnectionCount(constref Access: THdAudioCodecAccess; Node: LongWord): LongWord;
begin
  Result := CodecParameter(Access, Node, ParameterConnectionListLength) and $7F;
end;

function Connection(constref Access: THdAudioCodecAccess; Node, Index: LongWord): LongWord;
var
  Length: LongWord;
begin
  Length := CodecParameter(Access, Node, ParameterConnectionListLength);
  if Index >= (Length and $7F) then
    Exit(0);
  if (Length and $80) <> 0 then
    { Long form: two sixteen-bit entries a response. }
    Result := (CodecVerb(Access, Node, VerbGetConnectionList, Index and not 1) shr ((Index and 1) * 16)) and $FF
  else
    Result := (CodecVerb(Access, Node, VerbGetConnectionList, Index and not 3) shr ((Index and 3) * 8)) and $FF;
end;

function FirstSubordinate(Nodes: LongWord): LongWord;
begin
  Result := (Nodes shr 16) and $FF;
end;

function SubordinateCount(Nodes: LongWord): LongWord;
begin
  Result := Nodes and $FF;
  if FirstSubordinate(Nodes) + Result > MaximumNodeId + 1 then
    Result := MaximumNodeId + 1 - FirstSubordinate(Nodes);
end;

function AudioFunctionGroup(constref Access: THdAudioCodecAccess): LongWord;
var
  Nodes: LongWord;
  Step: LongWord;
  Group: LongWord;
begin
  Nodes := CodecParameter(Access, 0, ParameterNodeCount);
  for Step := 1 to SubordinateCount(Nodes) do
  begin
    Group := FirstSubordinate(Nodes) + Step - 1;
    if (CodecParameter(Access, Group, ParameterFunctionType) and $FF) = FunctionTypeAudio then
      Exit(Group);
  end;
  Result := 0;
end;

end.
