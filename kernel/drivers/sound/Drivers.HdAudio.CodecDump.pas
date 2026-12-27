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
  A codec dump for the hardware report (HardwareDataHdAudioCodec): what
  one codec answers now to the read-only verbs, every answer kept with
  the command that asked it, for hwreport to lay out as Linux's
  /proc/asound/card*/codec#* does (the codec's identity, each function
  group's parameters, power state and GPIO, each widget's capabilities,
  amplifiers and their values, connections, pin configuration, pin
  control, sense, EAPD, power state, a converter's stream and format,
  an HDMI pin's ELD, and on a Realtek codec its processing
  coefficients).

  Only "get" verbs are sent, except for the coefficients: Realtek's
  coefficient is read by setting the vendor widget's coefficient index,
  so the index is read first and put back after, the four commands
  sent with nothing of the driver's between them (the controller's
  THdAudioCoefficientRead). Plain Pascal
  over a THdAudioCodecAccess (played by tools/HdAudioTest).
}
unit Drivers.HdAudio.CodecDump;

{$mode objfpc}
{$pointermath on}

interface

uses
  Abi.SystemCalls,
  Drivers.HdAudio.Verbs;

type
  { Reads processing coefficient Index of widget Node of the codec at
    Address, putting the coefficient index register back as it was,
    with no other command between: get the index, set Index, get the
    coefficient, set the old index. False if the codec did not answer. }
  THdAudioCoefficientRead = function(Context: Pointer; Address, Node, Index: LongWord; out Value: LongWord): Boolean;

  { Where the answers go. }
  THdAudioDumpSink = record
    Answers: PAbiHdAudioVerbAnswer;
    Capacity: LongInt;
    Count: LongInt;
    Truncated: Boolean;
  end;

{ Asks the codec of Access everything a dump holds. ReadCoefficient
  (nil: no coefficients are read) reads a Realtek codec's coefficients. }
procedure DumpCodec(constref Access: THdAudioCodecAccess; ReadCoefficient: THdAudioCoefficientRead;
  CoefficientContext: Pointer; var Sink: THdAudioDumpSink);

{ A THdAudioCoefficientRead made of four commands through Access (for a
  codec nothing else talks to: the host tests). }
function ReadCoefficientThrough(constref Access: THdAudioCodecAccess; Node, Index: LongWord;
  out Value: LongWord): Boolean;

const
  { Verbs of a dump besides Drivers.HdAudio.Verbs' (the HD Audio
    specification, section 7.3). }
  VerbGetConnectionSelect = $F01;
  VerbGetProcessingState = $F03;
  VerbGetPowerState = $F05;
  VerbGetStream = $F06;
  VerbGetPinControl = $F07;
  VerbGetUnsolicited = $F08;
  VerbGetEapd = $F0C;
  VerbGetDigitalConverter = $F0D;
  VerbGetVolumeKnob = $F0F;
  VerbGetGpioData = $F15;
  VerbGetGpioMask = $F16;
  VerbGetGpioDirection = $F17;
  VerbGetGpioWake = $F18;
  VerbGetGpioUnsolicited = $F19;
  VerbGetGpioSticky = $F1A;
  VerbGetHdmiDipSize = $F2E;
  VerbGetChannelCount = $F2D;
  { Four-bit verbs. }
  ShortVerbGetFormat = $A;
  ShortVerbGetAmplifier = $B;
  ShortVerbGetCoefficient = $C;
  ShortVerbGetCoefficientIndex = $D;
  ShortVerbSetCoefficientIndex = $5;

  ParameterAudioGroupCapabilities = $08;
  ParameterStreamFormats = $0B;
  ParameterPowerStates = $0F;
  ParameterProcessingCapabilities = $10;
  ParameterGpioCount = $11;
  ParameterVolumeKnob = $13;

  { Widget types past the pin. }
  WidgetTypePower = 5;
  WidgetTypeVolumeKnob = 6;
  WidgetTypeBeep = 7;
  WidgetTypeVendor = $F;

  { Widget capabilities. }
  WidgetHasInputAmplifier = $2;
  WidgetHasOutputAmplifier = $4;
  WidgetHasProcessing = $40;
  WidgetHasConnectionList = $100;
  WidgetHasPowerControl = $400;
  { Pin capabilities. }
  PinHasEapd = $10000;
  { The ELD buffer's size (HDMI DIP size verb's payload). }
  DipSizeEld = $08;

  RealtekVendor = $10EC;
  RealtekCoefficientNode = $20;
  RealtekCoefficients = $80;
  MaximumEldBytes = 256;
  MaximumAmplifierInputs = 16;

implementation

type
  TDumper = record
    Access: THdAudioCodecAccess;
    Sink: ^THdAudioDumpSink;
  end;

function Keep(var Dumper: TDumper; Command, Response: LongWord; Answered: Boolean): LongWord;
var
  Answer: PAbiHdAudioVerbAnswer;
begin
  if not Answered then
    Response := 0;
  Result := Response;
  if Dumper.Sink^.Count >= Dumper.Sink^.Capacity then
  begin
    Dumper.Sink^.Truncated := True;
    Exit;
  end;
  Answer := @Dumper.Sink^.Answers[Dumper.Sink^.Count];
  Answer^.Command := Command;
  Answer^.Response := Response;
  Answer^.Answered := Ord(Answered);
  Answer^.Reserved := 0;
  Inc(Dumper.Sink^.Count);
end;

function CommandWord(constref Access: THdAudioCodecAccess; Node, VerbAndPayload: LongWord): LongWord;
begin
  Result := (Access.Address shl 28) or ((Node and $FF) shl 20) or (VerbAndPayload and $FFFFF);
end;

function Send(var Dumper: TDumper; Node, VerbAndPayload: LongWord): LongWord;
var
  Command: LongWord;
  Response: LongWord;
  Answered: Boolean;
begin
  if Dumper.Sink^.Count >= Dumper.Sink^.Capacity then
  begin
    Dumper.Sink^.Truncated := True;
    Exit(0);
  end;
  Command := CommandWord(Dumper.Access, Node, VerbAndPayload);
  Answered := Dumper.Access.Command(Dumper.Access.Context, Command, Response);
  Result := Keep(Dumper, Command, Response, Answered);
end;

function Ask(var Dumper: TDumper; Node, Verb, Payload: LongWord): LongWord;
begin
  Result := Send(Dumper, Node, ((Verb and $FFF) shl 8) or (Payload and $FF));
end;

function AskShort(var Dumper: TDumper; Node, Verb, Payload: LongWord): LongWord;
begin
  Result := Send(Dumper, Node, ((Verb and $F) shl 16) or (Payload and $FFFF));
end;

function AskParameter(var Dumper: TDumper; Node, Which: LongWord): LongWord;
begin
  Result := Ask(Dumper, Node, VerbGetParameter, Which);
end;

{ The amplifier values: output left and right; input left and right
  for each of the first Inputs connections. }
procedure DumpAmplifierValues(var Dumper: TDumper; Node: LongWord; Output: Boolean; Inputs: LongWord);
var
  Index: LongWord;
begin
  if Output then
  begin
    AskShort(Dumper, Node, ShortVerbGetAmplifier, $8000 or $2000);
    AskShort(Dumper, Node, ShortVerbGetAmplifier, $8000);
    Exit;
  end;
  if Inputs = 0 then
    Inputs := 1;
  if Inputs > MaximumAmplifierInputs then
    Inputs := MaximumAmplifierInputs;
  for Index := 0 to Inputs - 1 do { unsigned-loop: Inputs is at least 1 here }
  begin
    AskShort(Dumper, Node, ShortVerbGetAmplifier, $2000 or Index);
    AskShort(Dumper, Node, ShortVerbGetAmplifier, Index);
  end;
end;

procedure DumpConnections(var Dumper: TDumper; Node, ListLength: LongWord);
var
  Count: LongWord;
  PerAnswer: LongWord;
  Index: LongWord;
begin
  Count := ListLength and $7F;
  if Count = 0 then
    Exit;
  PerAnswer := 4;
  if (ListLength and $80) <> 0 then
    PerAnswer := 2;
  Index := 0;
  while Index < Count do
  begin
    Ask(Dumper, Node, VerbGetConnectionList, Index);
    Inc(Index, PerAnswer);
  end;
end;

procedure DumpEld(var Dumper: TDumper; Node: LongWord);
var
  Size: LongWord;
  Index: LongWord;
  Sense: LongWord;
begin
  Sense := Ask(Dumper, Node, VerbGetPinSense, 0);
  Size := Ask(Dumper, Node, VerbGetHdmiDipSize, DipSizeEld) and $FF;
  if (Sense and PinSensePresence = 0) or (Sense and PinSenseEldValid = 0) then
    Exit;
  if Size > MaximumEldBytes then
    Size := MaximumEldBytes;
  if Size = 0 then
    Exit;
  for Index := 0 to Size - 1 do
    Ask(Dumper, Node, VerbGetEldData, Index);
end;

procedure DumpWidget(var Dumper: TDumper; Node: LongWord);
var
  Capabilities: LongWord;
  Kind: LongWord;
  PinCaps: LongWord;
  ListLength: LongWord;
begin
  Capabilities := AskParameter(Dumper, Node, ParameterWidgetCapabilities);
  Kind := (Capabilities shr 20) and $F;
  if (Capabilities and WidgetHasInputAmplifier) <> 0 then
    AskParameter(Dumper, Node, ParameterInputAmplifier);
  if (Capabilities and WidgetHasOutputAmplifier) <> 0 then
    AskParameter(Dumper, Node, ParameterOutputAmplifier);
  ListLength := 0;
  if (Capabilities and WidgetHasConnectionList) <> 0 then
    ListLength := AskParameter(Dumper, Node, ParameterConnectionListLength);
  if (Capabilities and WidgetHasPowerControl) <> 0 then
  begin
    AskParameter(Dumper, Node, ParameterPowerStates);
    Ask(Dumper, Node, VerbGetPowerState, 0);
  end;
  if (Capabilities and WidgetHasProcessing) <> 0 then
  begin
    AskParameter(Dumper, Node, ParameterProcessingCapabilities);
    Ask(Dumper, Node, VerbGetProcessingState, 0);
  end;
  if (Capabilities and WidgetCanSendUnsolicited) <> 0 then
    Ask(Dumper, Node, VerbGetUnsolicited, 0);
  case Kind of
    WidgetTypeOutput, WidgetTypeInput:
      begin
        AskParameter(Dumper, Node, ParameterPcmRates);
        AskParameter(Dumper, Node, ParameterStreamFormats);
        Ask(Dumper, Node, VerbGetStream, 0);
        AskShort(Dumper, Node, ShortVerbGetFormat, 0);
        Ask(Dumper, Node, VerbGetChannelCount, 0);
        if (Capabilities and WidgetIsDigital) <> 0 then
          Ask(Dumper, Node, VerbGetDigitalConverter, 0);
      end;
    WidgetTypePin:
      begin
        PinCaps := AskParameter(Dumper, Node, ParameterPinCapabilities);
        Ask(Dumper, Node, VerbGetConfiguration, 0);
        Ask(Dumper, Node, VerbGetPinControl, 0);
        if (PinCaps and PinHasEapd) <> 0 then
          Ask(Dumper, Node, VerbGetEapd, 0);
        if (PinCaps and (PinIsHdmi or PinIsDisplayPort)) <> 0 then
          DumpEld(Dumper, Node)
        else if (PinCaps and PinCanDetectPresence) <> 0 then
          Ask(Dumper, Node, VerbGetPinSense, 0);
      end;
    WidgetTypeVolumeKnob:
      begin
        AskParameter(Dumper, Node, ParameterVolumeKnob);
        Ask(Dumper, Node, VerbGetVolumeKnob, 0);
      end;
  end;
  if (Capabilities and WidgetHasOutputAmplifier) <> 0 then
    DumpAmplifierValues(Dumper, Node, True, 0);
  if (Capabilities and WidgetHasInputAmplifier) <> 0 then
  begin
    if Kind in [WidgetTypeMixer, WidgetTypeSelector, WidgetTypeInput] then
      DumpAmplifierValues(Dumper, Node, False, ListLength and $7F)
    else
      DumpAmplifierValues(Dumper, Node, False, 1);
  end;
  if ListLength <> 0 then
  begin
    DumpConnections(Dumper, Node, ListLength);
    if (Kind <> WidgetTypeMixer) and (Kind <> WidgetTypePower) then
      Ask(Dumper, Node, VerbGetConnectionSelect, 0);
  end;
end;

procedure DumpCoefficients(var Dumper: TDumper; ReadCoefficient: THdAudioCoefficientRead; Context: Pointer);
var
  Index: LongWord;
  Value: LongWord;
  Answered: Boolean;
begin
  for Index := 0 to RealtekCoefficients - 1 do
  begin
    Answered := ReadCoefficient(Context, Dumper.Access.Address, RealtekCoefficientNode, Index, Value);
    { Kept as the get it answered, with the index it was read at in the
      payload. }
    Keep(Dumper, CommandWord(Dumper.Access, RealtekCoefficientNode, (ShortVerbGetCoefficient shl 16) or Index), Value,
      Answered);
    if Dumper.Sink^.Truncated then
      Exit;
  end;
end;

function ReadCoefficientThrough(constref Access: THdAudioCodecAccess; Node, Index: LongWord;
  out Value: LongWord): Boolean;
var
  Saved: LongWord;
  Ignored: LongWord;
  Base: LongWord;
begin
  Base := (Access.Address shl 28) or ((Node and $FF) shl 20);
  Value := 0;
  Saved := 0;
  Result := Access.Command(Access.Context, Base or (ShortVerbGetCoefficientIndex shl 16), Saved) and
    Access.Command(Access.Context, Base or (ShortVerbSetCoefficientIndex shl 16) or (Index and $FFFF), Ignored) and
    Access.Command(Access.Context, Base or (ShortVerbGetCoefficient shl 16), Value);
  Access.Command(Access.Context, Base or (ShortVerbSetCoefficientIndex shl 16) or (Saved and $FFFF), Ignored);
end;

procedure DumpCodec(constref Access: THdAudioCodecAccess; ReadCoefficient: THdAudioCoefficientRead;
  CoefficientContext: Pointer; var Sink: THdAudioDumpSink);
var
  Dumper: TDumper;
  Vendor: LongWord;
  Nodes: LongWord;
  Groups: LongWord;
  Group: LongWord;
  GroupStep: LongWord;
  WidgetStep: LongWord;
  GpioCount: LongWord;
  HasVendorWidget: Boolean;
begin
  Dumper.Access := Access;
  Dumper.Sink := @Sink;
  Vendor := AskParameter(Dumper, 0, ParameterVendorId);
  if (Vendor = 0) or (Vendor = $FFFFFFFF) then
    Exit;
  AskParameter(Dumper, 0, ParameterRevisionId);
  Groups := AskParameter(Dumper, 0, ParameterNodeCount);
  HasVendorWidget := False;
  for GroupStep := 1 to SubordinateCount(Groups) do
  begin
    Group := FirstSubordinate(Groups) + GroupStep - 1;
    AskParameter(Dumper, Group, ParameterFunctionType);
    Ask(Dumper, Group, VerbGetSubsystemId, 0);
    AskParameter(Dumper, Group, ParameterAudioGroupCapabilities);
    AskParameter(Dumper, Group, ParameterPcmRates);
    AskParameter(Dumper, Group, ParameterStreamFormats);
    AskParameter(Dumper, Group, ParameterInputAmplifier);
    AskParameter(Dumper, Group, ParameterOutputAmplifier);
    AskParameter(Dumper, Group, ParameterPowerStates);
    Ask(Dumper, Group, VerbGetPowerState, 0);
    GpioCount := AskParameter(Dumper, Group, ParameterGpioCount);
    if (GpioCount and $FF) <> 0 then
    begin
      Ask(Dumper, Group, VerbGetGpioData, 0);
      Ask(Dumper, Group, VerbGetGpioMask, 0);
      Ask(Dumper, Group, VerbGetGpioDirection, 0);
      Ask(Dumper, Group, VerbGetGpioWake, 0);
      Ask(Dumper, Group, VerbGetGpioUnsolicited, 0);
      Ask(Dumper, Group, VerbGetGpioSticky, 0);
    end;
    Nodes := AskParameter(Dumper, Group, ParameterNodeCount);
    for WidgetStep := 1 to SubordinateCount(Nodes) do
    begin
      if FirstSubordinate(Nodes) + WidgetStep - 1 = RealtekCoefficientNode then
        HasVendorWidget := True;
      DumpWidget(Dumper, FirstSubordinate(Nodes) + WidgetStep - 1);
      if Sink.Truncated then
        Exit;
    end;
  end;
  if ((Vendor shr 16) = RealtekVendor) and HasVendorWidget and Assigned(ReadCoefficient) then
    DumpCoefficients(Dumper, ReadCoefficient, CoefficientContext);
end;

end.
