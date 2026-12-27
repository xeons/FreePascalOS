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
  USB interface buses for tests on the development host (Driver.UsbBus):

  - TModelUsbBus: a device modelled in Pascal. A test subclasses it:
    AnswerControl answers control transfers, TakeOut takes what is sent
    on OUT endpoints, and the test (or the model, answering) calls
    SendReport, which completes the oldest interrupt IN read waiting on
    the endpoint (a report that finds none waits for one, as the
    kernel's bus ring keeps it).
  - TRecordingUsbBus: wraps another bus and writes a capture of what
    went over it: every submission, cancel and completion, in order.
  - TReplayUsbBus: plays a capture back. Every submission must be the
    one recorded next (operation, endpoint, setup packet, length and the
    bytes sent), every cancel too; completions come in the recorded
    order as soon as the transfer they complete was submitted. Anything
    else is a mismatch (Mismatches, FirstMismatch), the test's failure.

  Streams (U2): the model bus has a stream pool and class pools (memory
  of its own); a test moves time on with ServeMicroframes, each
  microframe giving, for each endpoint streaming (one with isochronous
  transfers submitted since the last SET_INTERFACE that found it idle),
  its oldest packet queued to the model: an IN one to FillIsochronous
  (none queued: MissMicroframe), an OUT one to TakeIsochronous. Two
  streams of one device go on side by side. Bulk transfers in the pool are answered at once
  (FillBulk, TakeOut), alternate settings by SelectSetting.

  A capture is text, a line an event:

    S <id> <operation> <endpoint> <setup> <length> <data|->
    X <id>
    C <id> <status> <moved> <data|->
    I <id> <operation> <endpoint> <count> <length,length,...> <data|->
    P <id> <status> <moved> <actual/status/frame,...> <data|->
    B <id> <operation> <endpoint> <length> <data|->
    D 0 <status> <data|->

  numbers in hexadecimal but status, counts and lengths in decimal,
  data as hex bytes (an isochronous transfer's: its packets' bytes one
  after another; a pool transfer's: what went out or came in, which the
  replay puts in its pool where the transfer asked), runs folded in
  them ("(0A80*74)": 0A 80 74 times, CompactHex); '#' starts a
  comment line. Ids are the recorded run's. I and P are isochronous
  transfers, B a bulk transfer in the stream pool (its completion a C),
  D the whole configuration descriptor read from the grant
  (ReadConfiguration).
}
unit Driver.UsbReplay;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Classes,
  Abi.SystemCalls,
  Driver.UsbBus;

type
  TModelUsbBus = class(TUsbDeviceBus)
  private
    type
      TWaitingRead = record
        Id: QWord;
        Tag: QWord;
        Endpoint: Byte;
        Length: LongWord;
      end;
      TKeptReport = record
        Endpoint: Byte;
        Data: TBytes;
        Time: QWord;
      end;
      TQueuedStream = record
        Id: QWord;
        Tag: QWord;
        Operation: LongWord;
        Endpoint: Byte;
        Packets: array of TAbiUsbIsochronousPacket;
        Next: LongInt;
        Moved: LongWord;
      end;
      TModelPool = record
        Serial: LongWord;
        Memory: TBytes;
        BufferCount: LongWord;
        BufferBytes: LongWord;
      end;
    var
      FReads: array of TWaitingRead;
      FKept: array of TKeptReport;
      FCompletions: array of TUsbCompletion;
      FNextId: QWord;
      FStreams: array of TQueuedStream;
      FPool: TBytes;
      FClassPools: array of TModelPool;
      FMicroframe: QWord;
      FActive: array of Byte;
    procedure AddCompletion(const Completion: TUsbCompletion);
    procedure Activate(Endpoint: Byte);
    procedure DeactivateIdle;
    procedure FinishStream(Index: LongInt; Status: LongInt);
  protected
    FDescription: TAbiGrantUsbDescription;
    { Control transfers: Status and what comes in (IN). }
    function AnswerControl(Setup: QWord; const Data: TBytes; out Answer: TBytes): LongInt; virtual;
    { What is sent on an OUT endpoint (interrupt or bulk). }
    function TakeOut(Endpoint: Byte; const Data: TBytes): LongInt; virtual;
    { SET_INTERFACE (through the bus). }
    function SelectSetting(InterfaceNumber, Setting: Byte): LongInt; virtual;
    { An isochronous IN packet's bytes for this microframe (up to
      Capacity); an OUT packet's bytes; a microframe with no IN packet
      queued. }
    function FillIsochronous(Endpoint: Byte; Data: PByte; Capacity: LongWord): LongWord; virtual;
    procedure TakeIsochronous(Endpoint: Byte; Data: PByte; Length: LongWord); virtual;
    procedure MissMicroframe(Endpoint: Byte); virtual;
    { A bulk IN transfer in the pool: what comes (up to Capacity). }
    function FillBulk(Endpoint: Byte; Data: PByte; Capacity: LongWord): LongWord; virtual;
  public
    Gone: Boolean;
    Clock: QWord;
    { Microframes served with no IN packet queued. }
    Missed: QWord;
    { Every FailEvery-th microframe's IN packet fails (ErrorIo, its
      bytes lost); 0: none. }
    FailEvery: LongWord;
    function OpenStreamPool(Bytes: LongWord): LongInt; override;
    function StreamPool: PByte; override;
    function StreamPoolBytes: LongWord; override;
    function MapClassPool(Serial: LongWord; out Pool: TClassPool): LongInt; override;
    { The descriptor as GET_DESCRIPTOR of 64 KiB answers it. }
    function ReadConfiguration(out Data: TBytes): LongInt; override;
    { A class pool the relay would have made (a camera's frame buffers). }
    procedure ProvideClassPool(Serial, BufferCount, BufferBytes: LongWord);
    { Moves time on Count microframes (125 us each; Clock goes with it,
      in microseconds). }
    procedure ServeMicroframes(Count: LongInt);
    function QueuedStreamPackets: LongInt;
    constructor Create(const Description: TAbiGrantUsbDescription);
    function DescribeUsb(out Description: TAbiGrantUsbDescription): LongInt; override;
    function Submit(const Transfer: TUsbTransfer; out TransferId: QWord): LongInt; override;
    procedure CancelTransfer(TransferId: QWord); override;
    function TakeCompletion(out Completion: TUsbCompletion): Boolean; override;
    function Outstanding: LongInt; override;
    { A report on an interrupt IN endpoint (or what a bulk IN endpoint
      read outside the pool gets), made at Clock. }
    procedure SendReport(Endpoint: Byte; const Data: TBytes);
    { The device was unplugged: everything waiting fails. }
    procedure Unplug;
    function WaitingReads(Endpoint: Byte): LongInt;
  end;

  TRecordingUsbBus = class(TUsbDeviceBus)
  private
    type
      TRecorded = record
        Id: QWord;
        InPool: Boolean;
        PoolOffset: LongWord;
        Packets: array of TAbiUsbIsochronousPacket;
      end;
    var
      FInner: TUsbDeviceBus;
      FCapture: TStringList;
      FRecorded: array of TRecorded;
    function PoolBytes(Offset, Length: LongWord): TBytes;
  public
    function OpenStreamPool(Bytes: LongWord): LongInt; override;
    function StreamPool: PByte; override;
    function StreamPoolBytes: LongWord; override;
    function MapClassPool(Serial: LongWord; out Pool: TClassPool): LongInt; override;
    procedure UnmapClassPool(var Pool: TClassPool); override;
    function ReadConfiguration(out Data: TBytes): LongInt; override;
    constructor Create(Inner: TUsbDeviceBus);
    destructor Destroy; override;
    function DescribeUsb(out Description: TAbiGrantUsbDescription): LongInt; override;
    function Submit(const Transfer: TUsbTransfer; out TransferId: QWord): LongInt; override;
    procedure CancelTransfer(TransferId: QWord); override;
    function TakeCompletion(out Completion: TUsbCompletion): Boolean; override;
    function Outstanding: LongInt; override;
    procedure Comment(const Text: string);
    property Capture: TStringList read FCapture;
  end;

  TReplayUsbBus = class(TUsbDeviceBus)
  private
    type
      TCaptureEvent = record
        Kind: Char;
        Id: QWord;
        Operation: LongWord;
        Endpoint: Byte;
        Setup: QWord;
        Length: LongWord;
        Status: LongInt;
        Moved: LongWord;
        Data: TBytes;
        Lengths: array of LongWord;
        Results: array of TAbiUsbIsochronousPacket;
      end;
      TIdPair = record
        Recorded: QWord;
        Live: QWord;
        Tag: QWord;
        Operation: LongWord;
        Endpoint: Byte;
        InPool: Boolean;
        PoolOffset: LongWord;
        Packets: array of TAbiUsbIsochronousPacket;
      end;
    var
      FEvents: array of TCaptureEvent;
      FPosition: LongInt;
      FPairs: array of TIdPair;
      FNextId: QWord;
      FDescription: TAbiGrantUsbDescription;
      FOutstanding: LongInt;
      FPool: TBytes;
      FClassPools: array of TClassPool;
      FClassMemory: array of TBytes;
    function PairOf(Recorded: QWord): LongInt;
    procedure Mismatch(const Text: string);
    procedure PutInPool(Offset: LongWord; const Data: TBytes; At, Length: LongWord);
  public
    Mismatches: LongInt;
    FirstMismatch: string;
    function OpenStreamPool(Bytes: LongWord): LongInt; override;
    function StreamPool: PByte; override;
    function StreamPoolBytes: LongWord; override;
    function MapClassPool(Serial: LongWord; out Pool: TClassPool): LongInt; override;
    procedure ProvideClassPool(Serial, BufferCount, BufferBytes: LongWord);
    function ReadConfiguration(out Data: TBytes): LongInt; override;
    constructor Create(const Description: TAbiGrantUsbDescription; Capture: TStrings);
    function DescribeUsb(out Description: TAbiGrantUsbDescription): LongInt; override;
    function Submit(const Transfer: TUsbTransfer; out TransferId: QWord): LongInt; override;
    procedure CancelTransfer(TransferId: QWord); override;
    function TakeCompletion(out Completion: TUsbCompletion): Boolean; override;
    function Outstanding: LongInt; override;
    { Every recorded event was played. }
    function Finished: Boolean;
    property Position: LongInt read FPosition;
    function EventCount: LongInt;
  end;

function BytesToHex(const Data: TBytes): string;
function HexToBytes(const Text: string): TBytes;
{ Hex with runs folded: "(0A80*74)" is 0A 80 repeated 74 times (the data
  of I, P and B lines: a stream's payloads repeat). }
function CompactHex(const Data: TBytes): string;
function ExpandHex(const Text: string): TBytes;
function MakeBytes(const Values: array of Byte): TBytes;

implementation

function BytesToHex(const Data: TBytes): string;
var
  Index: LongInt;
begin
  if Length(Data) = 0 then
    Exit('-');
  Result := '';
  for Index := 0 to High(Data) do
    Result := Result + IntToHex(Data[Index], 2);
end;

function HexToBytes(const Text: string): TBytes;
var
  Index: LongInt;
begin
  Result := nil;
  if (Text = '-') or (Text = '') then
    Exit;
  SetLength(Result, Length(Text) div 2);
  for Index := 0 to High(Result) do
    Result[Index] := StrToInt('$' + Copy(Text, 1 + Index * 2, 2));
end;

function CompactHex(const Data: TBytes): string;
const
  Digits: array[0..15] of Char = '0123456789ABCDEF';
var
  Text: TStringBuilder;
  At: LongInt;
  Period: LongInt;
  Best: LongInt;
  BestRepeats: LongInt;
  Repeats: LongInt;
  Index: LongInt;
begin
  if Length(Data) = 0 then
    Exit('-');
  Text := TStringBuilder.Create(Length(Data) * 2);
  try
    At := 0;
    while At < Length(Data) do
    begin
      Best := 0;
      BestRepeats := 0;
      for Period := 1 to 4 do
      begin
        Repeats := 1;
        while (At + (Repeats + 1) * Period <= Length(Data)) and
          CompareMem(@Data[At], @Data[At + Repeats * Period], Period) do
          Inc(Repeats);
        if (Repeats >= 3) and (Repeats * Period >= 8) and (Repeats * Period > Best * BestRepeats) then
        begin
          Best := Period;
          BestRepeats := Repeats;
        end;
      end;
      if Best > 0 then
      begin
        Text.Append('(');
        for Index := At to At + Best - 1 do
          Text.Append(Digits[Data[Index] shr 4]).Append(Digits[Data[Index] and 15]);
        Text.Append('*').Append(IntToStr(BestRepeats)).Append(')');
        Inc(At, Best * BestRepeats);
      end
      else
      begin
        Text.Append(Digits[Data[At] shr 4]).Append(Digits[Data[At] and 15]);
        Inc(At);
      end;
    end;
    Result := Text.ToString;
  finally
    Text.Free;
  end;
end;

function ExpandHex(const Text: string): TBytes;
var
  At: LongInt;
  Used: LongInt;
  Pattern: TBytes;
  Close: LongInt;
  Star: LongInt;
  Count: LongInt;
  Start: LongInt;
  Index: LongInt;

  procedure Put(Value: Byte);
  begin
    if Used >= Length(Result) then
      SetLength(Result, Length(Result) * 2 + 64);
    Result[Used] := Value;
    Inc(Used);
  end;

begin
  Result := nil;
  if (Text = '-') or (Text = '') then
    Exit;
  Used := 0;
  At := 1;
  while At <= Length(Text) do
    if Text[At] = '(' then
    begin
      Star := Pos('*', Text, At);
      Close := Pos(')', Text, At);
      if (Star = 0) or (Close < Star) then
        Break;
      Pattern := HexToBytes(Copy(Text, At + 1, Star - At - 1));
      Count := StrToIntDef(Copy(Text, Star + 1, Close - Star - 1), 0);
      At := Close + 1;
      for Start := 1 to Count do
        for Index := 0 to High(Pattern) do
          Put(Pattern[Index]);
    end
    else
    begin
      Put(StrToInt('$' + Copy(Text, At, 2)));
      Inc(At, 2);
    end;
  SetLength(Result, Used);
end;

function SameBytes(const A, B: TBytes): Boolean;
begin
  Result := (Length(A) = Length(B)) and ((Length(A) = 0) or CompareMem(@A[0], @B[0], Length(A)));
end;

function MakeBytes(const Values: array of Byte): TBytes;
var
  Index: LongInt;
begin
  Result := nil;
  SetLength(Result, Length(Values));
  for Index := 0 to High(Values) do
    Result[Index] := Values[Index];
end;

{ --- TModelUsbBus ---------------------------------------------------------- }

constructor TModelUsbBus.Create(const Description: TAbiGrantUsbDescription);
begin
  inherited Create;
  FDescription := Description;
end;

function TModelUsbBus.DescribeUsb(out Description: TAbiGrantUsbDescription): LongInt;
begin
  Description := FDescription;
  Result := ErrorNone;
end;

function TModelUsbBus.AnswerControl(Setup: QWord; const Data: TBytes; out Answer: TBytes): LongInt;
begin
  Answer := nil;
  Result := ErrorBusy;
end;

function TModelUsbBus.TakeOut(Endpoint: Byte; const Data: TBytes): LongInt;
begin
  Result := ErrorNone;
end;

function TModelUsbBus.SelectSetting(InterfaceNumber, Setting: Byte): LongInt;
begin
  Result := ErrorNone;
end;

function TModelUsbBus.FillIsochronous(Endpoint: Byte; Data: PByte; Capacity: LongWord): LongWord;
begin
  Result := 0;
end;

procedure TModelUsbBus.TakeIsochronous(Endpoint: Byte; Data: PByte; Length: LongWord);
begin
end;

procedure TModelUsbBus.MissMicroframe(Endpoint: Byte);
begin
end;

function TModelUsbBus.ReadConfiguration(out Data: TBytes): LongInt;
const
  GetConfiguration = QWord($80) or (QWord(6) shl 8) or (QWord($0200) shl 16) or (QWord($FFFF) shl 48);
begin
  Result := AnswerControl(GetConfiguration, nil, Data);
  if Result <> ErrorNone then
    Data := nil;
end;

procedure TModelUsbBus.Activate(Endpoint: Byte);
var
  Index: LongInt;
begin
  for Index := 0 to High(FActive) do
    if FActive[Index] = Endpoint then
      Exit;
  Insert(Endpoint, FActive, Length(FActive));
end;

{ A SET_INTERFACE: endpoints with nothing queued stop streaming. }
procedure TModelUsbBus.DeactivateIdle;
var
  Index: LongInt;
  Stream: LongInt;
  Busy: Boolean;
begin
  for Index := High(FActive) downto 0 do
  begin
    Busy := False;
    for Stream := 0 to High(FStreams) do
      if FStreams[Stream].Endpoint = FActive[Index] then
        Busy := True;
    if not Busy then
      Delete(FActive, Index, 1);
  end;
end;

function TModelUsbBus.FillBulk(Endpoint: Byte; Data: PByte; Capacity: LongWord): LongWord;
begin
  Result := 0;
end;

function TModelUsbBus.OpenStreamPool(Bytes: LongWord): LongInt;
begin
  if Length(FPool) > 0 then
    Exit(ErrorBusy);
  SetLength(FPool, Bytes);
  Result := ErrorNone;
end;

function TModelUsbBus.StreamPool: PByte;
begin
  if Length(FPool) = 0 then
    Exit(nil);
  Result := @FPool[0];
end;

function TModelUsbBus.StreamPoolBytes: LongWord;
begin
  Result := Length(FPool);
end;

procedure TModelUsbBus.ProvideClassPool(Serial, BufferCount, BufferBytes: LongWord);
begin
  SetLength(FClassPools, Length(FClassPools) + 1);
  FClassPools[High(FClassPools)].Serial := Serial;
  FClassPools[High(FClassPools)].BufferCount := BufferCount;
  FClassPools[High(FClassPools)].BufferBytes := BufferBytes;
  SetLength(FClassPools[High(FClassPools)].Memory, QWord(BufferCount) * BufferBytes);
end;

function TModelUsbBus.MapClassPool(Serial: LongWord; out Pool: TClassPool): LongInt;
var
  Index: LongInt;
begin
  Pool := Default(TClassPool);
  Pool.Handle := -1;
  for Index := 0 to High(FClassPools) do
    if FClassPools[Index].Serial = Serial then
    begin
      Pool.Base := @FClassPools[Index].Memory[0];
      Pool.Bytes := Length(FClassPools[Index].Memory);
      Pool.BufferCount := FClassPools[Index].BufferCount;
      Pool.BufferBytes := FClassPools[Index].BufferBytes;
      Pool.Serial := Serial;
      Exit(ErrorNone);
    end;
  Result := ErrorNotFound;
end;

procedure TModelUsbBus.FinishStream(Index: LongInt; Status: LongInt);
var
  Completion: TUsbCompletion;
  Packet: LongInt;
begin
  Completion := Default(TUsbCompletion);
  Completion.Tag := FStreams[Index].Tag;
  Completion.TransferId := FStreams[Index].Id;
  Completion.Operation := FStreams[Index].Operation;
  Completion.Endpoint := FStreams[Index].Endpoint;
  Completion.Status := Status;
  Completion.Moved := FStreams[Index].Moved;
  Completion.ReportTime := Clock;
  Completion.Packets := Copy(FStreams[Index].Packets);
  for Packet := FStreams[Index].Next to High(Completion.Packets) do
  begin
    Completion.Packets[Packet].Status := Status;
    Completion.Packets[Packet].Actual := 0;
  end;
  if Status <> ErrorNone then
    Completion.Moved := 0;
  Delete(FStreams, Index, 1);
  AddCompletion(Completion);
end;

procedure TModelUsbBus.ServeMicroframes(Count: LongInt);
var
  Turn: LongInt;
  Index: LongInt;
  Active: LongInt;
  Wanted: LongWord;
  Endpoint: Byte;
  Served: Boolean;
  Packet: ^TAbiUsbIsochronousPacket;
begin
  for Turn := 1 to Count do
  begin
    Inc(FMicroframe);
    Inc(Clock, 125);
    for Active := 0 to High(FActive) do
    begin
      Endpoint := FActive[Active];
      if (Endpoint and $80) <> 0 then
        Wanted := DriverUsbIsochronousIn
      else
        Wanted := DriverUsbIsochronousOut;
      Served := False;
      for Index := 0 to High(FStreams) do
        if (FStreams[Index].Endpoint = Endpoint) and (FStreams[Index].Next < Length(FStreams[Index].Packets)) then
        begin
          Packet := @FStreams[Index].Packets[FStreams[Index].Next];
          if Wanted = DriverUsbIsochronousIn then
            Packet^.Actual := FillIsochronous(FStreams[Index].Endpoint, @FPool[Packet^.Offset], Packet^.Length)
          else
          begin
            TakeIsochronous(FStreams[Index].Endpoint, @FPool[Packet^.Offset], Packet^.Length);
            Packet^.Actual := Packet^.Length;
          end;
          if Packet^.Actual > Packet^.Length then
            Packet^.Actual := Packet^.Length;
          Packet^.Status := ErrorNone;
          if (Wanted = DriverUsbIsochronousIn) and (FailEvery > 0) and (FMicroframe mod FailEvery = 0) then
          begin
            Packet^.Actual := 0;
            Packet^.Status := ErrorIo;
          end;
          Packet^.Frame := LongWord((FMicroframe div 8) and $7FF);
          Inc(FStreams[Index].Moved, Packet^.Actual);
          Inc(FStreams[Index].Next);
          if FStreams[Index].Next = Length(FStreams[Index].Packets) then
            FinishStream(Index, ErrorNone);
          Served := True;
          Break;
        end;
      if not Served and (Wanted = DriverUsbIsochronousIn) then
      begin
        Inc(Missed);
        MissMicroframe(Endpoint);
      end;
    end;
  end;
end;

function TModelUsbBus.QueuedStreamPackets: LongInt;
var
  Index: LongInt;
begin
  Result := 0;
  for Index := 0 to High(FStreams) do
    Inc(Result, Length(FStreams[Index].Packets) - FStreams[Index].Next);
end;

procedure TModelUsbBus.AddCompletion(const Completion: TUsbCompletion);
begin
  SetLength(FCompletions, Length(FCompletions) + 1);
  FCompletions[High(FCompletions)] := Completion;
end;

function TModelUsbBus.Submit(const Transfer: TUsbTransfer; out TransferId: QWord): LongInt;
var
  Completion: TUsbCompletion;
  Answer: TBytes;
  Index: LongInt;
begin
  Inc(FNextId);
  TransferId := FNextId;
  Completion := Default(TUsbCompletion);
  Completion.Tag := Transfer.Tag;
  Completion.TransferId := TransferId;
  Completion.Operation := Transfer.Operation;
  Completion.Endpoint := Transfer.Endpoint;
  if Gone then
  begin
    Completion.Status := ErrorNoDevice;
    AddCompletion(Completion);
    Exit(ErrorNone);
  end;
  if Transfer.Operation in [DriverUsbIsochronousIn, DriverUsbIsochronousOut] then
  begin
    for Index := 0 to High(Transfer.Packets) do
      if (Length(FPool) = 0) or (QWord(Transfer.Packets[Index].Offset) + Transfer.Packets[Index].Length >
         QWord(Length(FPool))) then
      begin
        Completion.Status := ErrorInvalidArgument;
        AddCompletion(Completion);
        Exit(ErrorNone);
      end;
    SetLength(FStreams, Length(FStreams) + 1);
    FStreams[High(FStreams)] := Default(TQueuedStream);
    FStreams[High(FStreams)].Id := TransferId;
    FStreams[High(FStreams)].Tag := Transfer.Tag;
    FStreams[High(FStreams)].Operation := Transfer.Operation;
    FStreams[High(FStreams)].Endpoint := Transfer.Endpoint;
    FStreams[High(FStreams)].Packets := Copy(Transfer.Packets);
    Activate(Transfer.Endpoint);
    Exit(ErrorNone);
  end;
  if Transfer.InPool then
  begin
    if QWord(Transfer.PoolOffset) + Transfer.Length > QWord(Length(FPool)) then
      Completion.Status := ErrorInvalidArgument
    else if Transfer.Operation = DriverUsbBulkIn then
    begin
      Completion.Moved := FillBulk(Transfer.Endpoint, @FPool[Transfer.PoolOffset], Transfer.Length);
      if Completion.Moved > Transfer.Length then
        Completion.Moved := Transfer.Length;
    end
    else
    begin
      Completion.Status := TakeOut(Transfer.Endpoint, Copy(FPool, Transfer.PoolOffset, Transfer.Length));
      Completion.Moved := Transfer.Length;
    end;
    Completion.ReportTime := Clock;
    AddCompletion(Completion);
    Exit(ErrorNone);
  end;
  case Transfer.Operation of
    DriverUsbSetInterface:
      begin
        DeactivateIdle;
        Completion.Status := SelectSetting(Byte(Transfer.Setup), Byte(Transfer.Setup shr 8));
        AddCompletion(Completion);
      end;
    DriverUsbControl:
      begin
        Completion.Status := AnswerControl(Transfer.Setup, Transfer.Data, Answer);
        if (Byte(Transfer.Setup) and UsbDirectionIn) <> 0 then
        begin
          if Length(Answer) > Int64(Transfer.Length) then
            SetLength(Answer, Transfer.Length);
          Completion.Data := Answer;
          Completion.Moved := Length(Answer);
        end
        else
          Completion.Moved := Transfer.Length;
        AddCompletion(Completion);
      end;
    { A bulk IN read outside the pool waits like an interrupt IN read
      (the relay streams the endpoint: Relay.BusRing). }
    DriverUsbInterruptIn, DriverUsbBulkIn:
      begin
        for Index := 0 to High(FKept) do
          if FKept[Index].Endpoint = Transfer.Endpoint then
          begin
            Completion.Status := ErrorNone;
            Completion.Data := Copy(FKept[Index].Data, 0, Transfer.Length);
            Completion.Moved := Length(Completion.Data);
            Completion.ReportTime := FKept[Index].Time;
            Delete(FKept, Index, 1);
            AddCompletion(Completion);
            Exit(ErrorNone);
          end;
        SetLength(FReads, Length(FReads) + 1);
        FReads[High(FReads)].Id := TransferId;
        FReads[High(FReads)].Tag := Transfer.Tag;
        FReads[High(FReads)].Endpoint := Transfer.Endpoint;
        FReads[High(FReads)].Length := Transfer.Length;
      end;
    DriverUsbInterruptOut, DriverUsbBulkOut:
      begin
        Completion.Status := TakeOut(Transfer.Endpoint, Copy(Transfer.Data, 0, Transfer.Length));
        Completion.Moved := Transfer.Length;
        AddCompletion(Completion);
      end;
  else
    begin
      Completion.Status := ErrorUnsupported;
      AddCompletion(Completion);
    end;
  end;
  Result := ErrorNone;
end;

procedure TModelUsbBus.CancelTransfer(TransferId: QWord);
var
  Index: LongInt;
  Completion: TUsbCompletion;
begin
  for Index := 0 to High(FStreams) do
    if FStreams[Index].Id = TransferId then
    begin
      FinishStream(Index, ErrorInterrupted);
      Exit;
    end;
  for Index := 0 to High(FReads) do
    if FReads[Index].Id = TransferId then
    begin
      Completion := Default(TUsbCompletion);
      Completion.Tag := FReads[Index].Tag;
      Completion.TransferId := TransferId;
      Completion.Operation := DriverUsbInterruptIn;
      Completion.Endpoint := FReads[Index].Endpoint;
      Completion.Status := ErrorInterrupted;
      Delete(FReads, Index, 1);
      AddCompletion(Completion);
      Exit;
    end;
end;

function TModelUsbBus.TakeCompletion(out Completion: TUsbCompletion): Boolean;
begin
  Result := Length(FCompletions) > 0;
  if not Result then
  begin
    Completion := Default(TUsbCompletion);
    Exit;
  end;
  Completion := FCompletions[0];
  Delete(FCompletions, 0, 1);
end;

function TModelUsbBus.Outstanding: LongInt;
begin
  Result := Length(FReads) + Length(FCompletions) + Length(FStreams);
end;

procedure TModelUsbBus.SendReport(Endpoint: Byte; const Data: TBytes);
var
  Index: LongInt;
  Completion: TUsbCompletion;
begin
  if Gone then
    Exit;
  for Index := 0 to High(FReads) do
    if FReads[Index].Endpoint = Endpoint then
    begin
      Completion := Default(TUsbCompletion);
      Completion.Tag := FReads[Index].Tag;
      Completion.TransferId := FReads[Index].Id;
      Completion.Operation := DriverUsbInterruptIn;
      Completion.Endpoint := Endpoint;
      Completion.Status := ErrorNone;
      Completion.Data := Copy(Data, 0, FReads[Index].Length);
      Completion.Moved := Length(Completion.Data);
      Completion.ReportTime := Clock;
      Delete(FReads, Index, 1);
      AddCompletion(Completion);
      Exit;
    end;
  SetLength(FKept, Length(FKept) + 1);
  FKept[High(FKept)].Endpoint := Endpoint;
  FKept[High(FKept)].Data := Copy(Data);
  FKept[High(FKept)].Time := Clock;
end;

procedure TModelUsbBus.Unplug;
var
  Completion: TUsbCompletion;
  Index: LongInt;
begin
  Gone := True;
  for Index := 0 to High(FReads) do
  begin
    Completion := Default(TUsbCompletion);
    Completion.Tag := FReads[Index].Tag;
    Completion.TransferId := FReads[Index].Id;
    Completion.Operation := DriverUsbInterruptIn;
    Completion.Endpoint := FReads[Index].Endpoint;
    Completion.Status := ErrorNoDevice;
    AddCompletion(Completion);
  end;
  FReads := nil;
  while Length(FStreams) > 0 do
    FinishStream(0, ErrorNoDevice);
end;

function TModelUsbBus.WaitingReads(Endpoint: Byte): LongInt;
var
  Index: LongInt;
begin
  Result := 0;
  for Index := 0 to High(FReads) do
    if FReads[Index].Endpoint = Endpoint then
      Inc(Result);
end;

{ --- TRecordingUsbBus ------------------------------------------------------ }

constructor TRecordingUsbBus.Create(Inner: TUsbDeviceBus);
begin
  inherited Create;
  FInner := Inner;
  FCapture := TStringList.Create;
end;

destructor TRecordingUsbBus.Destroy;
begin
  FCapture.Free;
  inherited Destroy;
end;

function TRecordingUsbBus.DescribeUsb(out Description: TAbiGrantUsbDescription): LongInt;
begin
  Result := FInner.DescribeUsb(Description);
end;

function TRecordingUsbBus.OpenStreamPool(Bytes: LongWord): LongInt;
begin
  Result := FInner.OpenStreamPool(Bytes);
end;

function TRecordingUsbBus.StreamPool: PByte;
begin
  Result := FInner.StreamPool;
end;

function TRecordingUsbBus.StreamPoolBytes: LongWord;
begin
  Result := FInner.StreamPoolBytes;
end;

function TRecordingUsbBus.MapClassPool(Serial: LongWord; out Pool: TClassPool): LongInt;
begin
  Result := FInner.MapClassPool(Serial, Pool);
end;

procedure TRecordingUsbBus.UnmapClassPool(var Pool: TClassPool);
begin
  FInner.UnmapClassPool(Pool);
end;

function TRecordingUsbBus.PoolBytes(Offset, Length: LongWord): TBytes;
begin
  Result := nil;
  if (FInner.StreamPool = nil) or (Length = 0) or (QWord(Offset) + Length > FInner.StreamPoolBytes) then
    Exit;
  SetLength(Result, Length);
  Move(FInner.StreamPool[Offset], Result[0], Length);
end;

function PacketLengths(const Packets: array of TAbiUsbIsochronousPacket): string;
var
  Index: LongInt;
begin
  Result := '';
  for Index := 0 to High(Packets) do
  begin
    if Index > 0 then
      Result := Result + ',';
    Result := Result + IntToStr(Packets[Index].Length);
  end;
end;

function TRecordingUsbBus.Submit(const Transfer: TUsbTransfer; out TransferId: QWord): LongInt;
var
  Sent: TBytes;
  Index: LongInt;
begin
  Result := FInner.Submit(Transfer, TransferId);
  if Result <> ErrorNone then
    Exit;
  if (Transfer.Operation in [DriverUsbIsochronousIn, DriverUsbIsochronousOut]) or Transfer.InPool then
  begin
    SetLength(FRecorded, Length(FRecorded) + 1);
    FRecorded[High(FRecorded)].Id := TransferId;
    FRecorded[High(FRecorded)].InPool := Transfer.InPool;
    FRecorded[High(FRecorded)].PoolOffset := Transfer.PoolOffset;
    FRecorded[High(FRecorded)].Packets := Copy(Transfer.Packets);
    Sent := nil;
    if Transfer.Operation = DriverUsbIsochronousOut then
      for Index := 0 to High(Transfer.Packets) do
        Sent := Concat(Sent, PoolBytes(Transfer.Packets[Index].Offset, Transfer.Packets[Index].Length))
    else if Transfer.Operation = DriverUsbBulkOut then
      Sent := PoolBytes(Transfer.PoolOffset, Transfer.Length);
    if Transfer.InPool then
      FCapture.Add(Format('B %x %d %x %d %s', [TransferId, Transfer.Operation, Transfer.Endpoint, Transfer.Length,
        CompactHex(Sent)]))
    else
      FCapture.Add(Format('I %x %d %x %d %s %s', [TransferId, Transfer.Operation, Transfer.Endpoint,
        Length(Transfer.Packets), PacketLengths(Transfer.Packets), CompactHex(Sent)]));
    Exit;
  end;
  Sent := nil;
  if not (Transfer.Operation in [DriverUsbInterruptIn, DriverUsbBulkIn]) and
     not ((Transfer.Operation = DriverUsbControl) and ((Byte(Transfer.Setup) and UsbDirectionIn) <> 0)) then
    Sent := Copy(Transfer.Data, 0, Transfer.Length);
  FCapture.Add(Format('S %x %d %x %x %d %s', [TransferId, Transfer.Operation, Transfer.Endpoint, Transfer.Setup,
    Transfer.Length, BytesToHex(Sent)]));
end;

procedure TRecordingUsbBus.CancelTransfer(TransferId: QWord);
begin
  FCapture.Add(Format('X %x', [TransferId]));
  FInner.CancelTransfer(TransferId);
end;

function TRecordingUsbBus.TakeCompletion(out Completion: TUsbCompletion): Boolean;
var
  Index: LongInt;
  Packet: LongInt;
  Came: TBytes;
  Results: string;
begin
  Result := FInner.TakeCompletion(Completion);
  if not Result then
    Exit;
  for Index := 0 to High(FRecorded) do
    if FRecorded[Index].Id = Completion.TransferId then
    begin
      Came := nil;
      if FRecorded[Index].InPool then
      begin
        if Completion.Operation = DriverUsbBulkIn then
          Came := PoolBytes(FRecorded[Index].PoolOffset, Completion.Moved);
        FCapture.Add(Format('C %x %d %d %s', [Completion.TransferId, Completion.Status, Completion.Moved,
          CompactHex(Came)]));
      end
      else
      begin
        Results := '';
        for Packet := 0 to High(Completion.Packets) do
        begin
          if Packet > 0 then
            Results := Results + ',';
          Results := Results + Format('%d/%d/%d', [Completion.Packets[Packet].Actual, Completion.Packets[Packet].Status,
            Completion.Packets[Packet].Frame]);
          if (Completion.Operation = DriverUsbIsochronousIn) and (Packet <= High(FRecorded[Index].Packets)) then
            Came := Concat(Came, PoolBytes(FRecorded[Index].Packets[Packet].Offset, Completion.Packets[Packet].Actual));
        end;
        if Results = '' then
          Results := '-';
        FCapture.Add(Format('P %x %d %d %s %s', [Completion.TransferId, Completion.Status, Completion.Moved, Results,
          CompactHex(Came)]));
      end;
      Delete(FRecorded, Index, 1);
      Exit;
    end;
  FCapture.Add(Format('C %x %d %d %s', [Completion.TransferId, Completion.Status, Completion.Moved,
    BytesToHex(Completion.Data)]));
end;

function TRecordingUsbBus.Outstanding: LongInt;
begin
  Result := FInner.Outstanding;
end;

function TRecordingUsbBus.ReadConfiguration(out Data: TBytes): LongInt;
begin
  Result := FInner.ReadConfiguration(Data);
  if Length(Data) > 0 then
    FCapture.Add(Format('D 0 %d %s', [Result, CompactHex(Data)]))
  else
    FCapture.Add(Format('D 0 %d -', [Result]));
end;

procedure TRecordingUsbBus.Comment(const Text: string);
begin
  FCapture.Add('# ' + Text);
end;

{ --- TReplayUsbBus ---------------------------------------------------------- }

constructor TReplayUsbBus.Create(const Description: TAbiGrantUsbDescription; Capture: TStrings);
var
  Line: LongInt;
  Fields: TStringArray;
  Parts: TStringArray;
  Triple: TStringArray;
  Part: LongInt;
  Event: TCaptureEvent;
begin
  inherited Create;
  FDescription := Description;
  for Line := 0 to Capture.Count - 1 do
  begin
    if (Trim(Capture[Line]) = '') or (Capture[Line][1] = '#') then
      Continue;
    Fields := Capture[Line].Split([' ']);
    Event := Default(TCaptureEvent);
    Event.Kind := Fields[0][1];
    Event.Id := StrToQWord('$' + Fields[1]);
    case Event.Kind of
      'S':
        begin
          Event.Operation := StrToInt(Fields[2]);
          Event.Endpoint := StrToInt('$' + Fields[3]);
          Event.Setup := StrToQWord('$' + Fields[4]);
          Event.Length := StrToInt(Fields[5]);
          Event.Data := HexToBytes(Fields[6]);
        end;
      'C':
        begin
          Event.Status := StrToInt(Fields[2]);
          Event.Moved := StrToInt(Fields[3]);
          Event.Data := ExpandHex(Fields[4]);
        end;
      'D':
        begin
          Event.Status := StrToInt(Fields[2]);
          Event.Data := ExpandHex(Fields[3]);
        end;
      'I':
        begin
          Event.Operation := StrToInt(Fields[2]);
          Event.Endpoint := StrToInt('$' + Fields[3]);
          Parts := Fields[5].Split([',']);
          SetLength(Event.Lengths, Length(Parts));
          for Part := 0 to High(Parts) do
            Event.Lengths[Part] := StrToInt(Parts[Part]);
          Event.Data := ExpandHex(Fields[6]);
        end;
      'P':
        begin
          Event.Status := StrToInt(Fields[2]);
          Event.Moved := StrToInt(Fields[3]);
          if Fields[4] <> '-' then
          begin
            Parts := Fields[4].Split([',']);
            SetLength(Event.Results, Length(Parts));
            for Part := 0 to High(Parts) do
            begin
              Triple := Parts[Part].Split(['/']);
              Event.Results[Part] := Default(TAbiUsbIsochronousPacket);
              Event.Results[Part].Actual := StrToInt(Triple[0]);
              Event.Results[Part].Status := StrToInt(Triple[1]);
              Event.Results[Part].Frame := StrToInt(Triple[2]);
            end;
          end;
          Event.Data := ExpandHex(Fields[5]);
        end;
      'B':
        begin
          Event.Operation := StrToInt(Fields[2]);
          Event.Endpoint := StrToInt('$' + Fields[3]);
          Event.Length := StrToInt(Fields[4]);
          Event.Data := ExpandHex(Fields[5]);
        end;
    end;
    SetLength(FEvents, Length(FEvents) + 1);
    FEvents[High(FEvents)] := Event;
  end;
end;

function TReplayUsbBus.EventCount: LongInt;
begin
  Result := Length(FEvents);
end;

function TReplayUsbBus.DescribeUsb(out Description: TAbiGrantUsbDescription): LongInt;
begin
  Description := FDescription;
  Result := ErrorNone;
end;

procedure TReplayUsbBus.Mismatch(const Text: string);
begin
  Inc(Mismatches);
  if FirstMismatch = '' then
    FirstMismatch := Format('event %d: %s', [FPosition + 1, Text]);
end;

function TReplayUsbBus.PairOf(Recorded: QWord): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to High(FPairs) do
    if FPairs[Index].Recorded = Recorded then
      Exit(Index);
  Result := -1;
end;

function TReplayUsbBus.ReadConfiguration(out Data: TBytes): LongInt;
begin
  Data := nil;
  if (FPosition >= Length(FEvents)) or (FEvents[FPosition].Kind <> 'D') then
  begin
    Mismatch('an unrecorded read of the configuration descriptor');
    Exit(ErrorIo);
  end;
  Data := Copy(FEvents[FPosition].Data);
  Result := FEvents[FPosition].Status;
  Inc(FPosition);
end;

function TReplayUsbBus.OpenStreamPool(Bytes: LongWord): LongInt;
begin
  if Length(FPool) > 0 then
    Exit(ErrorBusy);
  SetLength(FPool, Bytes);
  Result := ErrorNone;
end;

function TReplayUsbBus.StreamPool: PByte;
begin
  if Length(FPool) = 0 then
    Exit(nil);
  Result := @FPool[0];
end;

function TReplayUsbBus.StreamPoolBytes: LongWord;
begin
  Result := Length(FPool);
end;

procedure TReplayUsbBus.ProvideClassPool(Serial, BufferCount, BufferBytes: LongWord);
var
  Pool: TClassPool;
begin
  SetLength(FClassMemory, Length(FClassMemory) + 1);
  SetLength(FClassMemory[High(FClassMemory)], QWord(BufferCount) * BufferBytes);
  Pool := Default(TClassPool);
  Pool.Base := @FClassMemory[High(FClassMemory)][0];
  Pool.Bytes := QWord(BufferCount) * BufferBytes;
  Pool.BufferCount := BufferCount;
  Pool.BufferBytes := BufferBytes;
  Pool.Serial := Serial;
  Pool.Handle := -1;
  SetLength(FClassPools, Length(FClassPools) + 1);
  FClassPools[High(FClassPools)] := Pool;
end;

function TReplayUsbBus.MapClassPool(Serial: LongWord; out Pool: TClassPool): LongInt;
var
  Index: LongInt;
begin
  Pool := Default(TClassPool);
  for Index := 0 to High(FClassPools) do
    if FClassPools[Index].Serial = Serial then
    begin
      Pool := FClassPools[Index];
      Exit(ErrorNone);
    end;
  Result := ErrorNotFound;
end;

procedure TReplayUsbBus.PutInPool(Offset: LongWord; const Data: TBytes; At, Length: LongWord);
begin
  if (Length = 0) or (QWord(At) + Length > QWord(System.Length(Data))) or
     (QWord(Offset) + Length > QWord(System.Length(FPool))) then
    Exit;
  Move(Data[At], FPool[Offset], Length);
end;

function TReplayUsbBus.Submit(const Transfer: TUsbTransfer; out TransferId: QWord): LongInt;
var
  Event: TCaptureEvent;
  Sent: TBytes;
  Index: LongInt;
  Matches: Boolean;
begin
  Inc(FNextId);
  TransferId := FNextId;
  if (Transfer.Operation in [DriverUsbIsochronousIn, DriverUsbIsochronousOut]) or Transfer.InPool then
  begin
    if Transfer.InPool then
      Event.Kind := 'B'
    else
      Event.Kind := 'I';
    if (FPosition >= Length(FEvents)) or (FEvents[FPosition].Kind <> Event.Kind) then
    begin
      Mismatch(Format('an unrecorded %s transfer on endpoint %x', [UsbOperationName(Transfer.Operation),
        Transfer.Endpoint]));
      Exit(ErrorIo);
    end;
    Event := FEvents[FPosition];
    Sent := nil;
    if Transfer.Operation = DriverUsbIsochronousOut then
      for Index := 0 to High(Transfer.Packets) do
        Sent := Concat(Sent, Copy(FPool, Transfer.Packets[Index].Offset, Transfer.Packets[Index].Length))
    else if Transfer.Operation = DriverUsbBulkOut then
      Sent := Copy(FPool, Transfer.PoolOffset, Transfer.Length);
    Matches := (Event.Operation = Transfer.Operation) and (Event.Endpoint = Transfer.Endpoint) and
      SameBytes(Event.Data, Sent);
    if Transfer.InPool then
      Matches := Matches and (Event.Length = Transfer.Length)
    else
    begin
      Matches := Matches and (Length(Event.Lengths) = Length(Transfer.Packets));
      if Matches then
        for Index := 0 to High(Transfer.Packets) do
          if Event.Lengths[Index] <> Transfer.Packets[Index].Length then
            Matches := False;
    end;
    if not Matches then
    begin
      Mismatch(Format('%s on %x (%d packets, %d bytes) is not the one recorded', [UsbOperationName(Transfer.Operation),
        Transfer.Endpoint, Length(Transfer.Packets), Transfer.Length]));
      Exit(ErrorIo);
    end;
    SetLength(FPairs, Length(FPairs) + 1);
    FPairs[High(FPairs)] := Default(TIdPair);
    FPairs[High(FPairs)].Recorded := Event.Id;
    FPairs[High(FPairs)].Live := TransferId;
    FPairs[High(FPairs)].Tag := Transfer.Tag;
    FPairs[High(FPairs)].Operation := Transfer.Operation;
    FPairs[High(FPairs)].Endpoint := Transfer.Endpoint;
    FPairs[High(FPairs)].InPool := Transfer.InPool;
    FPairs[High(FPairs)].PoolOffset := Transfer.PoolOffset;
    FPairs[High(FPairs)].Packets := Copy(Transfer.Packets);
    Inc(FOutstanding);
    Inc(FPosition);
    Exit(ErrorNone);
  end;
  if (FPosition >= Length(FEvents)) or (FEvents[FPosition].Kind <> 'S') then
  begin
    Mismatch(Format('an unrecorded %s transfer on endpoint %x', [UsbOperationName(Transfer.Operation),
      Transfer.Endpoint]));
    Exit(ErrorIo);
  end;
  Event := FEvents[FPosition];
  Sent := nil;
  if not (Transfer.Operation in [DriverUsbInterruptIn, DriverUsbBulkIn]) and
     not ((Transfer.Operation = DriverUsbControl) and ((Byte(Transfer.Setup) and UsbDirectionIn) <> 0)) then
    Sent := Copy(Transfer.Data, 0, Transfer.Length);
  if (Event.Operation <> Transfer.Operation) or (Event.Endpoint <> Transfer.Endpoint) or
     (Event.Setup <> Transfer.Setup) or (Event.Length <> Transfer.Length) or
     (BytesToHex(Event.Data) <> BytesToHex(Sent)) then
  begin
    Mismatch(Format('%s %x %x %d %s, recorded %s %x %x %d %s', [UsbOperationName(Transfer.Operation),
      Transfer.Endpoint, Transfer.Setup, Transfer.Length, BytesToHex(Sent), UsbOperationName(Event.Operation),
      Event.Endpoint, Event.Setup, Event.Length, BytesToHex(Event.Data)]));
    Exit(ErrorIo);
  end;
  SetLength(FPairs, Length(FPairs) + 1);
  FPairs[High(FPairs)].Recorded := Event.Id;
  FPairs[High(FPairs)].Live := TransferId;
  FPairs[High(FPairs)].Tag := Transfer.Tag;
  FPairs[High(FPairs)].Operation := Transfer.Operation;
  FPairs[High(FPairs)].Endpoint := Transfer.Endpoint;
  Inc(FOutstanding);
  Inc(FPosition);
  Result := ErrorNone;
end;

procedure TReplayUsbBus.CancelTransfer(TransferId: QWord);
var
  Index: LongInt;
begin
  if (FPosition >= Length(FEvents)) or (FEvents[FPosition].Kind <> 'X') then
  begin
    Mismatch('an unrecorded cancel');
    Exit;
  end;
  Index := PairOf(FEvents[FPosition].Id);
  if (Index < 0) or (FPairs[Index].Live <> TransferId) then
  begin
    Mismatch('a cancel of another transfer');
    Exit;
  end;
  Inc(FPosition);
end;

function TReplayUsbBus.TakeCompletion(out Completion: TUsbCompletion): Boolean;
var
  Index: LongInt;
  Event: TCaptureEvent;
  Packet: LongInt;
  At: LongWord;
begin
  Completion := Default(TUsbCompletion);
  Result := False;
  if (FPosition >= Length(FEvents)) or not (FEvents[FPosition].Kind in ['C', 'P']) then
    Exit;
  Event := FEvents[FPosition];
  Index := PairOf(Event.Id);
  if Index < 0 then
    Exit;
  Completion.Tag := FPairs[Index].Tag;
  Completion.TransferId := FPairs[Index].Live;
  Completion.Operation := FPairs[Index].Operation;
  Completion.Endpoint := FPairs[Index].Endpoint;
  Completion.Status := Event.Status;
  Completion.Moved := Event.Moved;
  if Event.Kind = 'P' then
  begin
    { Each packet's bytes where this run's transfer put it. }
    Completion.Packets := Copy(FPairs[Index].Packets);
    At := 0;
    for Packet := 0 to High(Completion.Packets) do
      if Packet <= High(Event.Results) then
      begin
        Completion.Packets[Packet].Actual := Event.Results[Packet].Actual;
        Completion.Packets[Packet].Status := Event.Results[Packet].Status;
        Completion.Packets[Packet].Frame := Event.Results[Packet].Frame;
        if Completion.Operation = DriverUsbIsochronousIn then
        begin
          PutInPool(Completion.Packets[Packet].Offset, Event.Data, At, Event.Results[Packet].Actual);
          Inc(At, Event.Results[Packet].Actual);
        end;
      end;
  end
  else if FPairs[Index].InPool then
  begin
    if Completion.Operation = DriverUsbBulkIn then
      PutInPool(FPairs[Index].PoolOffset, Event.Data, 0, Length(Event.Data));
  end
  else
    Completion.Data := Copy(Event.Data);
  Delete(FPairs, Index, 1);
  Dec(FOutstanding);
  Inc(FPosition);
  Result := True;
end;

function TReplayUsbBus.Outstanding: LongInt;
begin
  Result := FOutstanding;
end;

function TReplayUsbBus.Finished: Boolean;
begin
  Result := FPosition >= Length(FEvents);
end;

end.
