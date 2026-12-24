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
  A virtual Goodix match-on-chip fingerprint reader for the U3 test
  (driver.test=usb-virtual-fingerprint; docs/architecture/
  driver-framework-user-mode-u3.md, "Fingerprints"): the relay of the
  goodix-fingerprint driver over a model of the reader, as the
  Framework 16's (27c6:609c, interface 0, vendor class, bulk OUT 01h
  and IN 83h of 64 bytes).

  Each command package on bulk OUT (its CRC-32 checked) is answered on
  bulk IN with the acknowledgement and the command's answer, sent a
  64-byte packet at a time from a thread of its own, held while the
  relay asks. The model keeps up to 10 templates as the commit gave
  them (template id and user id):
    - the version (an "APP" firmware), the configuration (10 templates
      held), the power button shield, the template list;
    - an enrolment: a new template id, captures (the first touch of an
      enrolment too far off center, so the driver asks again), the
      enrolment steps, the finger lifted, no duplicate, the commit;
    - an identification: the finger touched is the template enrolled
      last (none: no match); a delete of one or all.
  A capture and the finger lifted answer after 300 ms, as a touch
  would.
}
unit Relay.VirtualFingerprint;

{$mode objfpc}
{$pointermath on}

interface

{ Makes the virtual reader and its relay when driver.test names
  usb-virtual-fingerprint. }
procedure StartVirtualFingerprintIfAsked;

implementation

uses
  Runtime.Memory,
  Abi.SystemCalls,
  Kernel.Events,
  Kernel.Mutex,
  Processes.Thread,
  Relay.Types,
  Relay.Devices,
  Relay.Index,
  Debug.Output;

const
  PacketBytes = 64;
  AnswerLimit = 4096;
  CommandLimit = 512;
  MaximumTemplates = 10;
  FingerIdLimit = 160;
  TemplateIdBytes = 32;
  TouchTicks = 15;
  TickMilliseconds = 20;
  Configuration: array[0..31] of Byte = (
    9, 2, 32, 0, 1, 1, 0, $A0, 50,
    9, 4, 0, 0, 2, $FF, $00, $00, 0,
    7, 5, $01, 2, 64, 0, 0,
    7, 5, $83, 2, 64, 0, 0);

type
  TStoredTemplate = record
    { The finger id as the commit gave it (43h ... user id, 0), without
      its 2-byte length. }
    FingerId: array[0..FingerIdLimit - 1] of Byte;
    Length: LongWord;
  end;

  TReaderModel = record
    Lock: TMutex;
    Wake: TEvent;
    Handler: TRelayReportHandler;
    HandlerContext: Pointer;
    Held: Boolean;
    Answer: array[0..AnswerLimit - 1] of Byte;
    AnswerLength, AnswerSent: LongWord;
    { Ticks before what is in Answer may go (a touch). }
    Delay: LongInt;
    Sequence: Byte;
    Templates: array[0..MaximumTemplates - 1] of TStoredTemplate;
    TemplateCount: LongInt;
    NextTemplateId: LongWord;
    CapturesThisEnrolment: LongInt;
  end;

var
  Reader: TReaderModel;
  Body: array[0..AnswerLimit - 1] of Byte;
  BodyLength: LongWord;

function Crc32(Data: PByte; Count: LongWord): LongWord;
var
  Index: LongWord;
  Bit: LongInt;
begin
  Result := $FFFFFFFF;
  Index := 0;
  while Index < Count do
  begin
    Result := Result xor Data[Index];
    for Bit := 1 to 8 do
      if (Result and 1) <> 0 then
        Result := (Result shr 1) xor $EDB88320
      else
        Result := Result shr 1;
    Inc(Index);
  end;
  Result := not Result;
end;

function Crc8(Data: PByte; Count: LongWord): Byte;
var
  Crc: LongWord;
  Index: LongWord;
  Bit: LongInt;
begin
  Crc := 0;
  Index := 0;
  while Index < Count do
  begin
    Crc := Crc xor (LongWord(Data[Index]) shl 8);
    for Bit := 1 to 8 do
    begin
      if (Crc and $8000) <> 0 then
        Crc := Crc xor ($1070 shl 3);
      Crc := (Crc shl 1) and $FFFF;
    end;
    Inc(Index);
  end;
  Result := Byte(not (Crc shr 8));
end;

procedure PutBody(Value: Byte);
begin
  if BodyLength < AnswerLimit then
  begin
    Body[BodyLength] := Value;
    Inc(BodyLength);
  end;
end;

procedure PutBodyBytes(Data: PByte; Count: LongWord);
var
  Index: LongWord;
begin
  Index := 0;
  while Index < Count do
  begin
    PutBody(Data[Index]);
    Inc(Index);
  end;
end;

procedure PutBodyText(Text: PChar; Field: LongWord);
var
  Index: LongWord;
  Ended: Boolean;
begin
  Ended := False;
  Index := 0;
  while Index < Field do
  begin
    if Text[Index] = #0 then
      Ended := True;
    if Ended then
      PutBody(0)
    else
      PutBody(Byte(Text[Index]));
    Inc(Index);
  end;
end;

{ Puts the package of Command0/1 with Body (BodyLength bytes) after what
  is to go back. }
procedure QueuePackage(Command0, Command1: Byte);
var
  Start, Size: LongWord;
  Crc: LongWord;
begin
  Start := Reader.AnswerLength;
  Size := BodyLength + 4;
  if Start + 8 + Size > AnswerLimit then
    Exit;
  Reader.Answer[Start] := Command0;
  Reader.Answer[Start + 1] := Command1;
  Reader.Answer[Start + 2] := 0;
  Reader.Answer[Start + 3] := Reader.Sequence;
  Inc(Reader.Sequence);
  Reader.Answer[Start + 4] := Byte(Size);
  Reader.Answer[Start + 5] := Byte(Size shr 8);
  Reader.Answer[Start + 6] := Crc8(@Reader.Answer[Start], 6);
  Reader.Answer[Start + 7] := Byte(not Reader.Answer[Start + 6]);
  if BodyLength > 0 then
    CopyMemory(@Reader.Answer[Start + 8], @Body[0], BodyLength);
  Crc := Crc32(@Reader.Answer[Start], 8 + BodyLength);
  Reader.Answer[Start + 8 + BodyLength] := Byte(Crc);
  Reader.Answer[Start + 9 + BodyLength] := Byte(Crc shr 8);
  Reader.Answer[Start + 10 + BodyLength] := Byte(Crc shr 16);
  Reader.Answer[Start + 11 + BodyLength] := Byte(Crc shr 24);
  Reader.AnswerLength := Start + 8 + Size;
end;

procedure Acknowledge(Command0: Byte);
begin
  BodyLength := 0;
  PutBody(0);
  PutBody(Command0);
  QueuePackage($AA, 0);
end;

procedure PutFingerList;
var
  Index: LongInt;
begin
  PutBody(Byte(Reader.TemplateCount));
  for Index := 0 to Reader.TemplateCount - 1 do
  begin
    PutBody(Byte(Reader.Templates[Index].Length));
    PutBody(Byte(Reader.Templates[Index].Length shr 8));
    PutBodyBytes(@Reader.Templates[Index].FingerId[0], Reader.Templates[Index].Length);
  end;
end;

function SameTemplateId(const Template: TStoredTemplate; Payload: PByte; Length: LongWord): Boolean;
var
  Index: LongInt;
begin
  { The template id is at 4 + 32 in a finger id; the payload's finger id
    starts after its 2-byte length. }
  Result := (Length >= 2 + 4 + 32 + TemplateIdBytes) and (Template.Length >= 4 + 32 + TemplateIdBytes);
  if not Result then
    Exit;
  for Index := 0 to TemplateIdBytes - 1 do
    if Template.FingerId[4 + 32 + Index] <> Payload[2 + 4 + 32 + Index] then
      Exit(False);
end;

procedure Commit(Payload: PByte; Length: LongWord);
var
  Size: LongWord;
begin
  BodyLength := 0;
  if (Length < 2) or (Reader.TemplateCount >= MaximumTemplates) then
  begin
    PutBody($8F);
    Exit;
  end;
  Size := Length - 2;
  if Size > FingerIdLimit then
    Size := FingerIdLimit;
  CopyMemory(@Reader.Templates[Reader.TemplateCount].FingerId[0], @Payload[2], Size);
  Reader.Templates[Reader.TemplateCount].Length := Size;
  Inc(Reader.TemplateCount);
  PutBody(0);
end;

procedure Delete(Command1: Byte; Payload: PByte; Length: LongWord);
var
  Index, Found: LongInt;
begin
  BodyLength := 0;
  if Command1 = $01 then
  begin
    Reader.TemplateCount := 0;
    PutBody(0);
    Exit;
  end;
  Found := -1;
  for Index := 0 to Reader.TemplateCount - 1 do
    if SameTemplateId(Reader.Templates[Index], Payload, Length) then
      Found := Index;
  if Found < 0 then
  begin
    PutBody($9C);
    Exit;
  end;
  for Index := Found to Reader.TemplateCount - 2 do
    Reader.Templates[Index] := Reader.Templates[Index + 1];
  Dec(Reader.TemplateCount);
  PutBody(0);
end;

procedure Identify;
var
  Last: LongInt;
begin
  BodyLength := 0;
  if Reader.TemplateCount = 0 then
  begin
    PutBody(1);
    Exit;
  end;
  Last := Reader.TemplateCount - 1;
  PutBody(0);
  { Reject detail, score, study. }
  PutBody(0);
  PutBody(0);
  PutBody(90);
  PutBody(0);
  PutBody(0);
  PutBody(0);
  PutBody(0);
  PutBody(Byte(Reader.Templates[Last].Length));
  PutBody(Byte(Reader.Templates[Last].Length shr 8));
  PutBodyBytes(@Reader.Templates[Last].FingerId[0], Reader.Templates[Last].Length);
end;

{ Answers the command package Data (Count bytes). }
procedure TakeCommand(Data: PByte; Count: LongWord);
var
  Size: LongWord;
  Command0, Command1: Byte;
  Payload: PByte;
  PayloadLength: LongWord;
  Crc: LongWord;
  Index: LongInt;
begin
  if Count < 12 then
    Exit;
  Size := Word(Data[4]) or (Word(Data[5]) shl 8);
  if (Size < 4) or (8 + Size > Count) then
    Exit;
  PayloadLength := Size - 4;
  Crc := LongWord(Data[8 + PayloadLength]) or (LongWord(Data[9 + PayloadLength]) shl 8) or
    (LongWord(Data[10 + PayloadLength]) shl 16) or (LongWord(Data[11 + PayloadLength]) shl 24);
  if Crc <> Crc32(Data, 8 + PayloadLength) then
  begin
    DebugWriteLine('[relay] virtual fingerprint reader: a command with a wrong CRC-32');
    Exit;
  end;
  Command0 := Data[0];
  Command1 := Data[1];
  Payload := @Data[8];
  Acknowledge(Command0);
  BodyLength := 0;
  case Command0 of
    $D0:
      begin
        PutBody(0);
        PutBody(1);
        PutBody(0);
        PutBodyText('APP', 8);
        PutBodyText('03.02.17', 8);
        PutBodyText('FPOS', 8);
        PutBodyText('MCU', 8);
        PutBodyText('GM5288', 8);
        PutBodyText('ALG', 8);
        PutBodyText('USB', 8);
        PutBodyText('MOC', 8);
        PutBodyText('FLASH', 8);
        for Index := 1 to 38 do
          PutBody(0);
      end;
    $C0:
      begin
        PutBody(0);
        PutBody(0);
        PutBody(MaximumTemplates);
      end;
    $A6:
      begin
        PutBody(0);
        PutFingerList;
      end;
    $E0:
      PutBody(0);
    $A1:
      begin
        PutBody(0);
        Inc(Reader.NextTemplateId);
        for Index := 0 to TemplateIdBytes - 1 do
          PutBody(Byte(Reader.NextTemplateId * 37 + LongWord(Index)));
        Reader.CapturesThisEnrolment := 0;
      end;
    $A2:
      begin
        Inc(Reader.CapturesThisEnrolment);
        PutBody(0);
        PutBody(80);
        { An enrolment's first touch is off center (coverage 20). }
        if (Payload[0] = 0) and (Reader.CapturesThisEnrolment = 1) then
          PutBody(20)
        else
          PutBody(90);
        Reader.Delay := TouchTicks;
      end;
    $A0:
      begin
        PutBody(0);
        PutBody(60);
        PutBody(30);
      end;
    $B0:
      begin
        PutBody(0);
        Reader.Delay := TouchTicks;
      end;
    $A3:
      PutBody(0);
    $A4:
      Commit(Payload, PayloadLength);
    $A5:
      Identify;
    $A7:
      Delete(Command1, Payload, PayloadLength);
  else
    PutBody($80);
  end;
  QueuePackage(Command0, Command1);
end;

{ --- The backend ------------------------------------------------------------- }

procedure Describe(Context: Pointer; var Description: TAbiGrantUsbDescription);
begin
  FillMemory(@Description, SizeOf(Description), 0);
  Description.Size := SizeOf(Description);
  Description.Speed := 2;
  Description.Vendor := $27C6;
  Description.Product := $609C;
  Description.Release := $0100;
  Description.InterfaceNumber := 0;
  Description.InterfaceClass := $FF;
  Description.EndpointCount := 2;
  Description.Endpoints[0].Address := $01;
  Description.Endpoints[0].Attributes := 2;
  Description.Endpoints[0].MaximumPacket := PacketBytes;
  Description.Endpoints[1].Address := $83;
  Description.Endpoints[1].Attributes := 2;
  Description.Endpoints[1].MaximumPacket := PacketBytes;
  Description.Location[0] := 'v';
  Description.Location[1] := '4';
  Description.ConfigurationLength := SizeOf(Configuration);
end;

const
  { The device descriptor (iSerialNumber 3) and that string, a serial
    of the form Goodix gives its readers (ending in B0, which libfprint
    looks for). }
  DeviceDescriptor: array[0..17] of Byte = (18, 1, 0, 2, 0, 0, 0, 64, $C6, $27, $9C, $60, 0, 1, 1, 2, 3, 1);
  SerialText = 'UID0FA5C0DE_XXXX_MOC_B0';

{ The string descriptor of SerialText into Buffer, at most Length bytes. }
function CopySerial(Buffer: PByte; Length: LongWord): LongWord;
var
  Index: Integer;
  Descriptor: array[0..2 + 2 * System.Length(SerialText) - 1] of Byte;
begin
  Descriptor[0] := SizeOf(Descriptor);
  Descriptor[1] := 3;
  for Index := 1 to System.Length(SerialText) do
  begin
    Descriptor[2 * Index] := Ord(SerialText[Index]);
    Descriptor[2 * Index + 1] := 0;
  end;
  Result := SizeOf(Descriptor);
  if Result > Length then
    Result := Length;
  CopyMemory(Buffer, @Descriptor[0], Result);
end;

function Control(Context: Pointer; Setup: QWord; Buffer: Pointer; out Moved: LongWord): LongInt;
var
  Length, Count: LongWord;
begin
  Moved := 0;
  Length := Word(Setup shr 48);
  if (Byte(Setup) = $80) and (Byte(Setup shr 8) = 6) and (Word(Setup shr 16) = $0100) then
  begin
    Count := SizeOf(DeviceDescriptor);
    if Count > Length then
      Count := Length;
    CopyMemory(Buffer, @DeviceDescriptor[0], Count);
    Moved := Count;
    Exit(ErrorNone);
  end;
  if (Byte(Setup) = $80) and (Byte(Setup shr 8) = 6) and (Word(Setup shr 16) = $0303) then
  begin
    Moved := CopySerial(Buffer, Length);
    Exit(ErrorNone);
  end;
  if (Byte(Setup) = $80) and (Byte(Setup shr 8) = 6) and (Word(Setup shr 16) = $0200) then
  begin
    Count := SizeOf(Configuration);
    if Count > Length then
      Count := Length;
    CopyMemory(Buffer, @Configuration[0], Count);
    Moved := Count;
    Exit(ErrorNone);
  end;
  Result := ErrorBusy;
end;

function InterruptOut(Context: Pointer; Endpoint: Byte; Buffer: Pointer; Length: LongWord): LongInt;
begin
  Result := ErrorInvalidArgument;
end;

function Bulk(Context: Pointer; Endpoint: Byte; Buffer: Pointer; Length: LongWord; out Moved: LongWord): LongInt;
begin
  Moved := 0;
  if (Endpoint <> $01) or (Length > CommandLimit) then
    Exit(ErrorInvalidArgument);
  AcquireMutex(Reader.Lock);
  TakeCommand(Buffer, Length);
  ReleaseMutex(Reader.Lock);
  SignalEvent(Reader.Wake);
  Moved := Length;
  Result := ErrorNone;
end;

function ClearHalt(Context: Pointer; Endpoint: Byte): LongInt;
begin
  Result := ErrorNone;
end;

function StartReports(Context: Pointer; Endpoint: Byte; Handler: TRelayReportHandler; HandlerContext: Pointer): LongInt;
begin
  Result := ErrorInvalidArgument;
end;

function StartBulkReads(Context: Pointer; Endpoint: Byte; Handler: TRelayReportHandler;
  HandlerContext: Pointer): LongInt;
begin
  if Endpoint <> $83 then
    Exit(ErrorInvalidArgument);
  AcquireMutex(Reader.Lock);
  Reader.HandlerContext := HandlerContext;
  Reader.Handler := Handler;
  { A new driver starts with nothing left over from the last. }
  Reader.AnswerLength := 0;
  Reader.AnswerSent := 0;
  Reader.Delay := 0;
  ReleaseMutex(Reader.Lock);
  SignalEvent(Reader.Wake);
  Result := ErrorNone;
end;

procedure HoldReports(Context: Pointer; Endpoint: Byte);
begin
  Reader.Held := True;
end;

procedure ReleaseReports(Context: Pointer; Endpoint: Byte);
begin
  Reader.Held := False;
  SignalEvent(Reader.Wake);
end;

function IsGone(Context: Pointer): Boolean;
begin
  Result := False;
end;

function ConfigurationOf(Context: Pointer; out Data: PByte; out Length: LongWord): Boolean;
begin
  Data := @Configuration[0];
  Length := SizeOf(Configuration);
  Result := True;
end;

function SetInterfaceOf(Context: Pointer; InterfaceNumber, Setting: Byte): LongInt;
begin
  if (InterfaceNumber = 0) and (Setting = 0) then
    Result := ErrorNone
  else
    Result := ErrorInvalidArgument;
end;

{ Sends what is to go back, a packet at a time, never inside the
  relay's calls and never while it holds the endpoint. }
procedure AnswerThread(Context: Pointer);
var
  Packet: array[0..PacketBytes - 1] of Byte;
  Count: LongWord;
  Handler: TRelayReportHandler;
  HandlerContext: Pointer;
begin
  repeat
    WaitForEventWithOptions(Reader.Wake, TickMilliseconds, False);
    repeat
      Count := 0;
      AcquireMutex(Reader.Lock);
      Handler := Reader.Handler;
      HandlerContext := Reader.HandlerContext;
      if Reader.Delay > 0 then
        Dec(Reader.Delay)
      else if Assigned(Handler) and not Reader.Held and (Reader.AnswerSent < Reader.AnswerLength) then
      begin
        Count := Reader.AnswerLength - Reader.AnswerSent;
        if Count > PacketBytes then
          Count := PacketBytes;
        CopyMemory(@Packet[0], @Reader.Answer[Reader.AnswerSent], Count);
        Inc(Reader.AnswerSent, Count);
        if Reader.AnswerSent = Reader.AnswerLength then
        begin
          Reader.AnswerSent := 0;
          Reader.AnswerLength := 0;
        end;
      end;
      ReleaseMutex(Reader.Lock);
      if Count > 0 then
        Handler(HandlerContext, $83, @Packet[0], Count);
    until Count = 0;
  until False;
end;

procedure StartVirtualFingerprintIfAsked;
var
  Setup: TRelaySetup;
begin
  if not DriverTestOptionHas('usb-virtual-fingerprint') then
    Exit;
  FillMemory(@Reader, SizeOf(Reader), 0);
  InitializeMutex(Reader.Lock);
  InitializeEvent(Reader.Wake, EventKindSynchronization, False);
  BlankRelaySetup(Setup);
  Setup.DriverName := 'goodix-fingerprint';
  Setup.LibraryName := 'goodix-fingerprint';
  Setup.Identifier := 'usb:virtual-goodix-reader';
  Setup.BusKind := DriverBusUsbInterface;
  Setup.ClassKind := DriverClassService;
  Setup.DualMode := False;
  Setup.WaitForDriver := not DriverIsInstalled('goodix-fingerprint');
  Setup.Usb.Context := @Reader;
  Setup.Usb.Describe := @Describe;
  Setup.Usb.Control := @Control;
  Setup.Usb.InterruptOut := @InterruptOut;
  Setup.Usb.Bulk := @Bulk;
  Setup.Usb.ClearHalt := @ClearHalt;
  Setup.Usb.StartReports := @StartReports;
  Setup.Usb.IsGone := @IsGone;
  Setup.Usb.Configuration := @ConfigurationOf;
  Setup.Usb.SetInterface := @SetInterfaceOf;
  Setup.Usb.StartBulkReads := @StartBulkReads;
  Setup.Usb.HoldReports := @HoldReports;
  Setup.Usb.ReleaseReports := @ReleaseReports;
  CreateSystemThread(@AnswerThread, nil, 12, 'VirtualReader', False);
  if CreateRelayFromSetup(Setup) = nil then
    DebugWriteLine('[relay] the virtual fingerprint reader''s relay could not be made');
end;

end.
