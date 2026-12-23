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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}
{
  Recording what a driver did with its device, to play it back later
  without the device (Driver.Replay): every description, register read
  and write, interrupt connection, interrupt taken and acknowledgement,
  in order, with what the device answered.

  The file is text, one event a line, so a recording can be read,
  written by hand and compared:

      # driver bus recording 1
      describe <identifier> <resource count>
      resource <index> <kind> <flags> <length>
      read <index> <offset> <width> <value> <status>
      write <index> <offset> <width> <value> <status>
      connect <index> <status>
      interrupt <index> <count>
      acknowledge <index> <status>

  Numbers are decimal; values hexadecimal with a 0x prefix. Lines
  starting with # are comments.
}
unit Driver.Recording;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Classes,
  Abi.SystemCalls,
  Driver.Bus;

type
  TBusEventKind = (BusDescribe, BusRead, BusWrite, BusConnect, BusInterrupt, BusAcknowledge);

  TBusEvent = record
    Kind: TBusEventKind;
    Index: LongWord;
    Offset: QWord;
    Width: LongWord;
    Value: QWord;
    Status: LongInt;
    { The source line (1 based), for messages. }
    Line: LongInt;
  end;

  EBusRecording = class(Exception);

  TBusRecording = class
  private
    FEvents: array of TBusEvent;
    FCount: LongInt;
    function GetEvent(Index: LongInt): TBusEvent;
  public
    Description: TAbiGrantDescription;
    HasDescription: Boolean;
    procedure Add(const Event: TBusEvent);
    procedure Clear;
    function ToText: string;
    procedure FromText(const Text: string);
    procedure SaveToFile(const Path: string);
    procedure LoadFromFile(const Path: string);
    property Count: LongInt read FCount;
    property Events[Index: LongInt]: TBusEvent read GetEvent; default;
  end;

  TRecordingBus = class(TDeviceBus)
  private
    FInner: TDeviceBus;
    FRecording: TBusRecording;
  public
    constructor Create(Inner: TDeviceBus; Recording: TBusRecording);
    function Describe(out Description: TAbiGrantDescription): LongInt; override;
    function ReadRegister(Index: LongWord; Offset: QWord; Width: LongWord; out Value: QWord): LongInt; override;
    function WriteRegister(Index: LongWord; Offset: QWord; Width: LongWord; Value: QWord): LongInt; override;
    function ConnectInterrupt(Index: LongWord; out Interrupt: TDeviceInterrupt): LongInt; override;
    procedure Note(Kind: TBusEventKind; Index: LongWord; Offset: QWord; Width: LongWord; Value: QWord;
      Status: LongInt);
  end;

function BusEvent(Kind: TBusEventKind; Index: LongWord; Offset: QWord; Width: LongWord; Value: QWord;
  Status: LongInt): TBusEvent;
function BusEventText(const Event: TBusEvent): string;

implementation

const
  RecordingTitle = '# driver bus recording 1';
  KindNames: array[TBusEventKind] of string = ('describe', 'read', 'write', 'connect', 'interrupt',
    'acknowledge');

type
  TRecordingInterrupt = class(TDeviceInterrupt)
  private
    FInner: TDeviceInterrupt;
    FBus: TRecordingBus;
  public
    constructor Create(Inner: TDeviceInterrupt; Bus: TRecordingBus);
    destructor Destroy; override;
    function WaitHandle: Int64; override;
    function Take(out Count: QWord): LongInt; override;
    function Acknowledge: LongInt; override;
  end;

function BusEvent(Kind: TBusEventKind; Index: LongWord; Offset: QWord; Width: LongWord; Value: QWord;
  Status: LongInt): TBusEvent;
begin
  Result := Default(TBusEvent);
  Result.Kind := Kind;
  Result.Index := Index;
  Result.Offset := Offset;
  Result.Width := Width;
  Result.Value := Value;
  Result.Status := Status;
end;

function BusEventText(const Event: TBusEvent): string;
begin
  case Event.Kind of
    BusRead, BusWrite:
      Result := Format('%s %d %d %d 0x%x %d', [KindNames[Event.Kind], Event.Index, Event.Offset, Event.Width,
        Event.Value, Event.Status]);
    BusConnect, BusAcknowledge:
      Result := Format('%s %d %d', [KindNames[Event.Kind], Event.Index, Event.Status]);
    BusInterrupt:
      Result := Format('%s %d %d', [KindNames[Event.Kind], Event.Index, Event.Value]);
  else
    Result := KindNames[Event.Kind];
  end;
end;

function TBusRecording.GetEvent(Index: LongInt): TBusEvent;
begin
  if (Index < 0) or (Index >= FCount) then
    raise EBusRecording.CreateFmt('no event %d', [Index]);
  Result := FEvents[Index];
end;

procedure TBusRecording.Add(const Event: TBusEvent);
begin
  if FCount = Length(FEvents) then
    SetLength(FEvents, 16 + 2 * FCount);
  FEvents[FCount] := Event;
  Inc(FCount);
end;

procedure TBusRecording.Clear;
begin
  FEvents := nil;
  FCount := 0;
  HasDescription := False;
  Description := Default(TAbiGrantDescription);
end;

function TBusRecording.ToText: string;
var
  Lines: TStringList;
  Index: LongInt;
begin
  Lines := TStringList.Create;
  try
    Lines.Add(RecordingTitle);
    if HasDescription then
    begin
      Lines.Add(Format('describe %s %d', [StrPas(@Description.Identifier[0]), Description.ResourceCount]));
      for Index := 0 to LongInt(Description.ResourceCount) - 1 do
        Lines.Add(Format('resource %d %s %d %d', [Index, GrantResourceKindName(Description.Resources[Index].Kind),
          Description.Resources[Index].Flags, Description.Resources[Index].Length]));
    end;
    for Index := 0 to FCount - 1 do
      if FEvents[Index].Kind <> BusDescribe then
        Lines.Add(BusEventText(FEvents[Index]));
    Result := Lines.Text;
  finally
    Lines.Free;
  end;
end;

function KindOfName(const Name: string; Line: LongInt): TBusEventKind;
var
  Kind: TBusEventKind;
begin
  for Kind := Low(TBusEventKind) to High(TBusEventKind) do
    if KindNames[Kind] = Name then
      Exit(Kind);
  raise EBusRecording.CreateFmt('line %d: unknown event "%s"', [Line, Name]);
end;

function ResourceKindOfName(const Name: string; Line: LongInt): LongWord;
begin
  if Name = 'memory' then
    Result := GrantResourceMemory
  else if Name = 'ports' then
    Result := GrantResourcePorts
  else if Name = 'interrupt' then
    Result := GrantResourceInterrupt
  else
    raise EBusRecording.CreateFmt('line %d: unknown resource kind "%s"', [Line, Name]);
end;

procedure TBusRecording.FromText(const Text: string);
var
  Lines: TStringList;
  Fields: TStringList;
  LineIndex: LongInt;
  Line: string;
  Event: TBusEvent;
  Resource: LongInt;

  function Number(Field: LongInt): QWord;
  var
    Code: Word;
    Value: QWord;
    Item: string;
  begin
    if Field >= Fields.Count then
      raise EBusRecording.CreateFmt('line %d: %d fields expected', [LineIndex + 1, Field + 1]);
    Item := Fields[Field];
    if Copy(Item, 1, 2) = '0x' then
      Item := '$' + Copy(Item, 3, Length(Item));
    Val(Item, Value, Code);
    if Code <> 0 then
      raise EBusRecording.CreateFmt('line %d: "%s" is no number', [LineIndex + 1, Fields[Field]]);
    Result := Value;
  end;

  function SignedNumber(Field: LongInt): LongInt;
  var
    Code: Word;
    Value: LongInt;
  begin
    if Field >= Fields.Count then
      raise EBusRecording.CreateFmt('line %d: %d fields expected', [LineIndex + 1, Field + 1]);
    Val(Fields[Field], Value, Code);
    if Code <> 0 then
      raise EBusRecording.CreateFmt('line %d: "%s" is no number', [LineIndex + 1, Fields[Field]]);
    Result := Value;
  end;

begin
  Clear;
  Lines := TStringList.Create;
  Fields := TStringList.Create;
  try
    Lines.Text := Text;
    Fields.Delimiter := ' ';
    Fields.StrictDelimiter := True;
    for LineIndex := 0 to Lines.Count - 1 do
    begin
      Line := Trim(Lines[LineIndex]);
      if (Line = '') or (Line[1] = '#') then
        Continue;
      Fields.DelimitedText := Line;
      if Fields[0] = 'describe' then
      begin
        if Fields.Count < 3 then
          raise EBusRecording.CreateFmt('line %d: describe <identifier> <count>', [LineIndex + 1]);
        Description := Default(TAbiGrantDescription);
        Description.Size := SizeOf(Description);
        StrPLCopy(@Description.Identifier[0], Fields[1], DriverIdentifierLength - 1);
        Description.ResourceCount := Number(2);
        if Description.ResourceCount > GrantMaximumResources then
          raise EBusRecording.CreateFmt('line %d: at most %d resources', [LineIndex + 1, GrantMaximumResources]);
        HasDescription := True;
        Continue;
      end;
      if Fields[0] = 'resource' then
      begin
        Resource := LongInt(Number(1));
        if not HasDescription or (Resource >= LongInt(Description.ResourceCount)) then
          raise EBusRecording.CreateFmt('line %d: resource %d not described', [LineIndex + 1, Resource]);
        if Fields.Count < 5 then
          raise EBusRecording.CreateFmt('line %d: resource <index> <kind> <flags> <length>', [LineIndex + 1]);
        Description.Resources[Resource].Kind := ResourceKindOfName(Fields[2], LineIndex + 1);
        Description.Resources[Resource].Flags := Number(3);
        Description.Resources[Resource].Length := Number(4);
        Continue;
      end;
      Event := Default(TBusEvent);
      Event.Kind := KindOfName(Fields[0], LineIndex + 1);
      Event.Line := LineIndex + 1;
      Event.Index := Number(1);
      case Event.Kind of
        BusRead, BusWrite:
          begin
            Event.Offset := Number(2);
            Event.Width := Number(3);
            Event.Value := Number(4);
            Event.Status := SignedNumber(5);
          end;
        BusConnect, BusAcknowledge:
          Event.Status := SignedNumber(2);
        BusInterrupt:
          Event.Value := Number(2);
      end;
      Add(Event);
    end;
  finally
    Fields.Free;
    Lines.Free;
  end;
end;

procedure TBusRecording.SaveToFile(const Path: string);
var
  Stream: TFileStream;
  Text: string;
begin
  Text := ToText;
  Stream := TFileStream.Create(Path, fmCreate);
  try
    if Text <> '' then
      Stream.WriteBuffer(Text[1], Length(Text));
  finally
    Stream.Free;
  end;
end;

procedure TBusRecording.LoadFromFile(const Path: string);
var
  Lines: TStringList;
begin
  Lines := TStringList.Create;
  try
    Lines.LoadFromFile(Path);
    FromText(Lines.Text);
  finally
    Lines.Free;
  end;
end;

constructor TRecordingBus.Create(Inner: TDeviceBus; Recording: TBusRecording);
begin
  inherited Create;
  FInner := Inner;
  FRecording := Recording;
end;

procedure TRecordingBus.Note(Kind: TBusEventKind; Index: LongWord; Offset: QWord; Width: LongWord; Value: QWord;
  Status: LongInt);
begin
  FRecording.Add(BusEvent(Kind, Index, Offset, Width, Value, Status));
end;

function TRecordingBus.Describe(out Description: TAbiGrantDescription): LongInt;
begin
  Result := FInner.Describe(Description);
  if Result = ErrorNone then
  begin
    FRecording.Description := Description;
    FRecording.HasDescription := True;
  end;
end;

function TRecordingBus.ReadRegister(Index: LongWord; Offset: QWord; Width: LongWord; out Value: QWord): LongInt;
begin
  Result := FInner.ReadRegister(Index, Offset, Width, Value);
  Note(BusRead, Index, Offset, Width, Value, Result);
end;

function TRecordingBus.WriteRegister(Index: LongWord; Offset: QWord; Width: LongWord; Value: QWord): LongInt;
begin
  Result := FInner.WriteRegister(Index, Offset, Width, Value);
  Note(BusWrite, Index, Offset, Width, Value, Result);
end;

function TRecordingBus.ConnectInterrupt(Index: LongWord; out Interrupt: TDeviceInterrupt): LongInt;
var
  Inner: TDeviceInterrupt;
begin
  Interrupt := nil;
  Result := FInner.ConnectInterrupt(Index, Inner);
  Note(BusConnect, Index, 0, 0, 0, Result);
  if Result = ErrorNone then
    Interrupt := TRecordingInterrupt.Create(Inner, Self);
end;

constructor TRecordingInterrupt.Create(Inner: TDeviceInterrupt; Bus: TRecordingBus);
begin
  inherited Create;
  FInner := Inner;
  FBus := Bus;
  Index := Inner.Index;
end;

destructor TRecordingInterrupt.Destroy;
begin
  FInner.Free;
  inherited Destroy;
end;

function TRecordingInterrupt.WaitHandle: Int64;
begin
  Result := FInner.WaitHandle;
end;

function TRecordingInterrupt.Take(out Count: QWord): LongInt;
begin
  Result := FInner.Take(Count);
  if (Result = ErrorNone) and (Count > 0) then
    FBus.Note(BusInterrupt, Index, 0, 0, Count, ErrorNone);
end;

function TRecordingInterrupt.Acknowledge: LongInt;
begin
  Result := FInner.Acknowledge;
  FBus.Note(BusAcknowledge, Index, 0, 0, 0, Result);
end;

end.
