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
  The modelled codec the HD Audio host test plays (tools/HdAudioTest):
  widgets with capabilities, pin configurations and pin sense answering
  the drivers' verbs, Realtek's processing coefficients (vendor node 20h
  and the extra node 57h), and a log of the verbs that set something,
  for comparing a driver's sequence with Linux's.
}
unit HdAudioModel;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Drivers.HdAudio.Verbs,
  Drivers.HdAudio.Fixups;

const
  FunctionGroupNode = 1;
  FirstWidget = 2;
  LastWidget = $21;
  MaximumLoggedVerbs = 512;

type
  TModelWidget = record
    Capabilities: LongWord;
    PinCapabilities: LongWord;
    Configuration: LongWord;
    Connections: array[0..3] of Byte;
    ConnectionCount: LongWord;
    Sense: LongWord;
    { What the driver set. }
    PinControl: LongWord;
    Stream: LongWord;
    Format: LongWord;
    Selected: LongWord;
    Amplifier: LongWord;
    ExternalAmplifier: LongWord;
  end;

  { A verb that set something: node, verb (12 bits, or the 4-bit verbs
    as 0..F) and payload. }
  TLoggedVerb = record
    Node: LongWord;
    Verb: LongWord;
    Payload: LongWord;
  end;

  TModelCodec = record
    VendorId: LongWord;
    Subsystem: LongWord;
    Widgets: array[0..LastWidget] of TModelWidget;
    { Node 20h's, node 57h's and node 58h's coefficients. }
    Coefficients: array[0..2, 0..255] of Word;
    CoefficientIndex: array[0..2] of LongWord;
    GpioData: LongWord;
    Commands: Integer;
    Log: array[0..MaximumLoggedVerbs - 1] of TLoggedVerb;
    LogCount: Integer;
  end;

var
  Model: TModelCodec;
  Checks: Integer = 0;
  Failures: Integer = 0;

procedure Check(Condition: Boolean; const What: string);
function WidgetCapability(WidgetType: LongWord; Digital: Boolean): LongWord;
procedure SetWidget(Node, WidgetType, PinCaps, Configuration: LongWord; const Connections: array of Byte);
function Answer(Context: Pointer; Command: LongWord; out Response: LongWord): Boolean;
function Access: THdAudioCodecAccess;
procedure ClearLog;
{ The coefficient writes logged since ClearLog, as "node:index=value"
  separated by spaces (hex). }
function LoggedCoefficientWrites: string;
{ The logged verbs to Node, as "verb=payload" separated by spaces (hex). }
function LoggedVerbsTo(Node: LongWord): string;

const
  PinSpeaker = $14;
  PinMicrophoneJack = $19;
  PinHeadphone = $21;
  PinInternalMicrophone = $12;
  PinUnused = $1B;
  ConverterFront = $02;
  ConverterHeadphone = $03;
  ConverterCapture = $08;
  { Unconnected (port connectivity 1), as the Framework's BIOS leaves
    the headset microphone pin. }
  ConfigurationNone = $411111F0;

{ The Framework 16's ALC295 as its BIOS leaves it. }
procedure BuildFrameworkCodec;

implementation

procedure Check(Condition: Boolean; const What: string);
begin
  Inc(Checks);
  if not Condition then
  begin
    Inc(Failures);
    WriteLn('HD AUDIO TEST: failed: ', What);
  end;
end;

{ --- The modelled codec --------------------------------------------------------------- }

function WidgetCapability(WidgetType: LongWord; Digital: Boolean): LongWord;
begin
  Result := WidgetType shl 20;
  if Digital then
    Result := Result or WidgetIsDigital;
end;

procedure SetWidget(Node, WidgetType, PinCaps, Configuration: LongWord; const Connections: array of Byte);
var
  Index: Integer;
begin
  FillChar(Model.Widgets[Node], SizeOf(TModelWidget), 0);
  Model.Widgets[Node].Capabilities := WidgetCapability(WidgetType, False);
  Model.Widgets[Node].PinCapabilities := PinCaps;
  Model.Widgets[Node].Configuration := Configuration;
  for Index := 0 to High(Connections) do
    Model.Widgets[Node].Connections[Index] := Connections[Index];
  Model.Widgets[Node].ConnectionCount := Length(Connections);
end;

function Parameter(Node, Which: LongWord): LongWord;
begin
  Result := 0;
  if Node = 0 then
    case Which of
      ParameterVendorId: Result := Model.VendorId;
      ParameterRevisionId: Result := $100002;
      ParameterNodeCount: Result := (FunctionGroupNode shl 16) or 1;
    end
  else if Node = FunctionGroupNode then
    case Which of
      ParameterFunctionType: Result := FunctionTypeAudio;
      ParameterNodeCount: Result := (FirstWidget shl 16) or (LastWidget - FirstWidget + 1);
      ParameterPcmRates: Result := $E0560;
      ParameterOutputAmplifier: Result := $80057F57;
    end
  else if Node <= LastWidget then
    case Which of
      ParameterWidgetCapabilities: Result := Model.Widgets[Node].Capabilities;
      ParameterPinCapabilities: Result := Model.Widgets[Node].PinCapabilities;
      ParameterConnectionListLength: Result := Model.Widgets[Node].ConnectionCount;
    end;
end;

procedure LogVerb(Node, Verb, Payload: LongWord);
begin
  if Model.LogCount >= MaximumLoggedVerbs then
    Exit;
  Model.Log[Model.LogCount].Node := Node;
  Model.Log[Model.LogCount].Verb := Verb;
  Model.Log[Model.LogCount].Payload := Payload;
  Inc(Model.LogCount);
end;

const
  { The four-bit verb that reads the coefficient index back. }
  ModelVerbGetCoefficientIndex = $D;

{ Which coefficient bank a node's are (-1: none). }
function BankOf(Node: LongWord): Integer;
begin
  case Node of
    RealtekVendorNode: Result := 0;
    $57: Result := 1;
    $58: Result := 2;
  else
    Result := -1;
  end;
end;

function Answer(Context: Pointer; Command: LongWord; out Response: LongWord): Boolean;
var
  Node: LongWord;
  Verb: LongWord;
  Payload: LongWord;
  Short: LongWord;
  Index: Integer;
  Bank: Integer;
begin
  Inc(Model.Commands);
  Response := 0;
  Result := True;
  Node := (Command shr 20) and $FF;
  Short := (Command shr 16) and $F;
  { Four-bit verbs: 2 (format), 3 (amplifier), 4, 5, C, D (coefficients). }
  if Short in [VerbSetFormat, VerbSetAmplifier, VerbSetProcessingCoefficient, VerbSetCoefficientIndex,
     VerbGetProcessingCoefficient, ModelVerbGetCoefficientIndex] then
  begin
    Payload := Command and $FFFF;
    Bank := BankOf(Node);
    if not (Short in [VerbGetProcessingCoefficient, ModelVerbGetCoefficientIndex]) then
      LogVerb(Node, Short, Payload);
    case Short of
      VerbSetFormat: if Node <= LastWidget then Model.Widgets[Node].Format := Payload;
      VerbSetAmplifier: if Node <= LastWidget then Model.Widgets[Node].Amplifier := Payload;
      VerbSetCoefficientIndex: if Bank >= 0 then Model.CoefficientIndex[Bank] := Payload and $FF;
      VerbGetProcessingCoefficient: if Bank >= 0 then
        Response := Model.Coefficients[Bank, Model.CoefficientIndex[Bank]];
      ModelVerbGetCoefficientIndex: if Bank >= 0 then
        Response := Model.CoefficientIndex[Bank];
      VerbSetProcessingCoefficient: if Bank >= 0 then
        Model.Coefficients[Bank, Model.CoefficientIndex[Bank]] := Word(Payload);
    end;
    Exit;
  end;
  Verb := (Command shr 8) and $FFF;
  Payload := Command and $FF;
  if (Verb and $F00) = $700 then
    LogVerb(Node, Verb, Payload);
  case Verb of
    VerbGetParameter: Response := Parameter(Node, Payload);
    VerbGetConfiguration: if Node <= LastWidget then Response := Model.Widgets[Node].Configuration;
    VerbGetSubsystemId: if Node = FunctionGroupNode then Response := Model.Subsystem;
    VerbGetPinSense: if Node <= LastWidget then Response := Model.Widgets[Node].Sense;
    VerbGetConnectionList:
      if Node <= LastWidget then
        for Index := 0 to 3 do
          if Payload + LongWord(Index) < Model.Widgets[Node].ConnectionCount then
            Response := Response or (LongWord(Model.Widgets[Node].Connections[Payload + LongWord(Index)]) shl
              (8 * Index));
    VerbSetPinControl: if Node <= LastWidget then Model.Widgets[Node].PinControl := Payload;
    VerbSetStream: if Node <= LastWidget then Model.Widgets[Node].Stream := Payload;
    VerbSetConnectionSelect: if Node <= LastWidget then Model.Widgets[Node].Selected := Payload;
    VerbSetExternalAmplifier: if Node <= LastWidget then Model.Widgets[Node].ExternalAmplifier := Payload;
    VerbSetGpioData: if Node = FunctionGroupNode then Model.GpioData := Payload;
  end;
end;

procedure ClearLog;
begin
  Model.LogCount := 0;
end;

function LoggedCoefficientWrites: string;
var
  Index: Integer;
  CoefficientIndex: array[0..2] of LongWord;
  Bank: Integer;
begin
  Result := '';
  CoefficientIndex[0] := 0;
  CoefficientIndex[1] := 0;
  CoefficientIndex[2] := 0;
  for Index := 0 to Model.LogCount - 1 do
  begin
    Bank := BankOf(Model.Log[Index].Node);
    if Bank < 0 then
      Continue;
    if Model.Log[Index].Verb = VerbSetCoefficientIndex then
      CoefficientIndex[Bank] := Model.Log[Index].Payload
    else if Model.Log[Index].Verb = VerbSetProcessingCoefficient then
    begin
      if Result <> '' then
        Result := Result + ' ';
      Result := Result + IntToHex(Model.Log[Index].Node, 2) + ':' + IntToHex(CoefficientIndex[Bank], 2) + '=' +
        IntToHex(Model.Log[Index].Payload, 4);
    end;
  end;
end;

function LoggedVerbsTo(Node: LongWord): string;
var
  Index: Integer;
begin
  Result := '';
  for Index := 0 to Model.LogCount - 1 do
    if Model.Log[Index].Node = Node then
    begin
      if Result <> '' then
        Result := Result + ' ';
      Result := Result + IntToHex(Model.Log[Index].Verb, 3) + '=' + IntToHex(Model.Log[Index].Payload, 2);
    end;
end;

{ The Framework 16's ALC295 as its BIOS leaves it. }
procedure BuildFrameworkCodec;
var
  Node: LongWord;
begin
  FillChar(Model, SizeOf(Model), 0);
  Model.VendorId := $10EC0295;
  Model.Subsystem := $F1110006;
  for Node := FirstWidget to LastWidget do
    SetWidget(Node, $F, 0, 0, []);
  SetWidget(ConverterFront, WidgetTypeOutput, 0, 0, []);
  SetWidget(ConverterHeadphone, WidgetTypeOutput, 0, 0, []);
  SetWidget(ConverterCapture, WidgetTypeInput, 0, 0, [PinMicrophoneJack, PinInternalMicrophone]);
  SetWidget(PinSpeaker, WidgetTypePin, PinCanOutput, $90170110, [ConverterFront]);
  SetWidget(PinHeadphone, WidgetTypePin, PinCanOutput or PinCanDriveHeadphones or PinCanDetectPresence, $03211020,
    [ConverterHeadphone]);
  SetWidget(PinMicrophoneJack, WidgetTypePin, PinCanInput or PinCanDetectPresence, ConfigurationNone, []);
  SetWidget(PinInternalMicrophone, WidgetTypePin, PinCanInput, $90A60130, []);
  SetWidget(PinUnused, WidgetTypePin, PinCanOutput, ConfigurationNone, [ConverterFront]);
end;

function Access: THdAudioCodecAccess;
begin
  Result.Context := nil;
  Result.Command := @Answer;
  Result.Address := 0;
end;

end.
