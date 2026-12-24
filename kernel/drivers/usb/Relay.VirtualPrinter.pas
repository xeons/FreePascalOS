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
  A virtual IPP over USB printer for the tests of the usb-printer driver
  and the print service (driver.test=usb-virtual-printer; make
  usb-u3-driver-test): QEMU has no USB printer, so this stands behind a
  TRelayUsbBackend, bound to a relay running the real usb-printer
  package as Relay.UsbDevices binds a real interface.

  It is interface 0 of a printer, 07/01/04 (IPP over USB), bulk OUT 01h
  and IN 81h of 512 bytes, with an IEEE 1284 device ID. What comes on
  bulk OUT is HTTP/1.1 (IPP over USB 1.0, 5): each request (its head
  and Content-Length body) is answered on bulk IN, a 512-byte packet
  at a time from a thread of its own (not inside the relay's calls),
  held while the relay asks (HoldReports):
    - POST /ipp/print with an IPP request (RFC 8010):
      Get-Printer-Attributes: an IPP Everywhere printer of PWG raster
      (75 dpi, sgray_8 and srgb_8) and URF, A4; printer-state-message
      says what the last job brought;
      Print-Job: the job is completed if its document is PWG raster or
      URF whose first page header reads, aborted otherwise (its
      job-state-message says why); Validate-Job, Get-Job-Attributes,
      Cancel-Job;
    - eSCL (Mopria eSCL 2.x, through the same pipe) for the scan
      command: /eSCL/ScannerCapabilities, /eSCL/ScannerStatus,
      POST /eSCL/ScanJobs (201 and a Location), the job's
      NextDocument (a small JPEG page, then 404), DELETE of the job;
    - anything else: 404.
}
unit Relay.VirtualPrinter;

{$mode objfpc}
{$pointermath on}

interface

{ Makes the virtual printer and its relay when driver.test names
  usb-virtual-printer. }
procedure StartVirtualPrinterIfAsked;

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
  Relay.VirtualScanner,
  Debug.Output;

const
  PacketBytes = 512;
  HeadLimit = 4096;
  BodyKept = 8192;
  AnswerLimit = 32768;
  DeviceId: PChar = 'MFG:FreePascalOS;MDL:Virtual IPP Printer;CMD:PWG,URF;CLS:PRINTER;SN:VP0001;';
  Configuration: array[0..31] of Byte = (
    9, 2, 32, 0, 1, 1, 0, $C0, 1,
    9, 4, 0, 0, 2, $07, $01, $04, 0,
    7, 5, $01, 2, $00, $02, 0,
    7, 5, $81, 2, $00, $02, 0);

type
  TPrinterModel = record
    Lock: TMutex;
    Wake: TEvent;
    Handler: TRelayReportHandler;
    HandlerContext: Pointer;
    Held: Boolean;
    { The request being received. }
    Head: array[0..HeadLimit - 1] of Byte;
    HeadLength: LongWord;
    InBody: Boolean;
    BodyLength, BodyWanted: QWord;
    Body: array[0..BodyKept - 1] of Byte;
    Method: array[0..7] of Char;
    Path: array[0..127] of Char;
    { What is to go back. }
    Answer: array[0..AnswerLimit - 1] of Byte;
    AnswerLength, AnswerSent: LongWord;
    { The jobs. }
    JobCount: LongInt;
    LastJobState: LongInt;
    LastMessage: array[0..127] of Char;
    PagesPrinted: LongInt;
  end;

var
  Printer: TPrinterModel;
  { The IPP or eSCL answer being built (the worker's, under Lock). }
  Build: array[0..AnswerLimit - 1] of Byte;
  BuildLength: LongWord;
  { An answer's content while its HTTP head is put before it. }
  Content: array[0..AnswerLimit - 1] of Byte;

{ --- Building answers ------------------------------------------------------- }

procedure PutByte(Value: Byte);
begin
  if BuildLength < AnswerLimit then
  begin
    Build[BuildLength] := Value;
    Inc(BuildLength);
  end;
end;

procedure PutWord(Value: Word);
begin
  PutByte(Byte(Value shr 8));
  PutByte(Byte(Value));
end;

procedure PutLong(Value: LongWord);
begin
  PutWord(Word(Value shr 16));
  PutWord(Word(Value));
end;

procedure PutText(Text: PChar);
begin
  while Text^ <> #0 do
  begin
    PutByte(Byte(Text^));
    Inc(Text);
  end;
end;

procedure PutBytes(Data: PByte; Count: LongWord);
var
  Index: LongWord;
begin
  for Index := 1 to Count do
    PutByte(Data[Index - 1]);
end;

function TextLength(Text: PChar): LongWord;
begin
  Result := 0;
  while Text[Result] <> #0 do
    Inc(Result);
end;

{ An attribute (Name '' for an additional value) of a string value. }
procedure PutStringAttribute(Tag: Byte; Name, Value: PChar);
begin
  PutByte(Tag);
  PutWord(TextLength(Name));
  PutText(Name);
  PutWord(TextLength(Value));
  PutText(Value);
end;

procedure PutIntegerAttribute(Tag: Byte; Name: PChar; Value: LongInt);
begin
  PutByte(Tag);
  PutWord(TextLength(Name));
  PutText(Name);
  PutWord(4);
  PutLong(LongWord(Value));
end;

procedure PutDecimal(Value: LongWord);
var
  Digits: array[0..11] of Char;
  Count: LongInt;
begin
  Count := 0;
  repeat
    Digits[Count] := Char(Ord('0') + Value mod 10);
    Value := Value div 10;
    Inc(Count);
  until Value = 0;
  while Count > 0 do
  begin
    Dec(Count);
    PutByte(Byte(Digits[Count]));
  end;
end;

procedure CopyText(Destination: PChar; Capacity: LongWord; Source: PChar);
var
  Index: LongWord;
begin
  Index := 0;
  while (Source[Index] <> #0) and (Index + 1 < Capacity) do
  begin
    Destination[Index] := Source[Index];
    Inc(Index);
  end;
  Destination[Index] := #0;
end;

{ The HTTP answer around what Build holds (Build is moved after the
  head). }
procedure FinishHttp(Status: LongInt; Reason, ContentType, Location: PChar);
var
  ContentLength: LongWord;
begin
  ContentLength := BuildLength;
  CopyMemory(@Content[0], @Build[0], ContentLength);
  BuildLength := 0;
  PutText('HTTP/1.1 ');
  PutDecimal(Status);
  PutByte(Ord(' '));
  PutText(Reason);
  PutText(#13#10'Server: FreePascalOS virtual printer'#13#10);
  if ContentType <> nil then
  begin
    PutText('Content-Type: ');
    PutText(ContentType);
    PutText(#13#10);
  end;
  if Location <> nil then
  begin
    PutText('Location: ');
    PutText(Location);
    PutText(#13#10);
  end;
  PutText('Content-Length: ');
  PutDecimal(ContentLength);
  PutText(#13#10#13#10);
  PutBytes(@Content[0], ContentLength);
end;

{ --- IPP ------------------------------------------------------------------- }

function BodyWord(Offset: LongWord): Word;
begin
  Result := (Word(Printer.Body[Offset]) shl 8) or Printer.Body[Offset + 1];
end;

function BodyLong(Offset: LongWord): LongWord;
begin
  Result := (LongWord(BodyWord(Offset)) shl 16) or BodyWord(Offset + 2);
end;

{ Where the document starts after the attributes (0: not within what
  was kept). }
function DocumentOffset: LongWord;
var
  Offset, Kept: LongWord;
  Tag: Byte;
begin
  Result := 0;
  Kept := Printer.BodyLength;
  if Kept > BodyKept then
    Kept := BodyKept;
  Offset := 8;
  while Offset < Kept do
  begin
    Tag := Printer.Body[Offset];
    Inc(Offset);
    if Tag = 3 then
      Exit(Offset);
    if Tag < $10 then
      Continue;
    if Offset + 2 > Kept then
      Exit(0);
    Inc(Offset, 2 + BodyWord(Offset));
    if Offset + 2 > Kept then
      Exit(0);
    Inc(Offset, 2 + BodyWord(Offset));
  end;
end;

procedure PutResponseStart(Status: Word; RequestId: LongWord);
begin
  PutByte(2);
  PutByte(0);
  PutWord(Status);
  PutLong(RequestId);
  PutByte(1);
  PutStringAttribute($47, 'attributes-charset', 'utf-8');
  PutStringAttribute($48, 'attributes-natural-language', 'en');
end;

procedure PutPrinterAttributes;
begin
  PutByte(4);
  PutStringAttribute($45, 'printer-uri-supported', 'ipp://localhost/ipp/print');
  PutStringAttribute($42, 'printer-name', 'Virtual IPP Printer');
  PutStringAttribute($41, 'printer-make-and-model', 'FreePascalOS Virtual IPP Printer');
  PutIntegerAttribute($23, 'printer-state', 3);
  PutStringAttribute($44, 'printer-state-reasons', 'none');
  PutStringAttribute($41, 'printer-state-message', @Printer.LastMessage[0]);
  PutIntegerAttribute($21, 'printer-impressions-completed', Printer.PagesPrinted);
  PutStringAttribute($49, 'document-format-supported', 'application/octet-stream');
  PutStringAttribute($49, '', 'image/pwg-raster');
  PutStringAttribute($49, '', 'image/urf');
  PutStringAttribute($49, 'document-format-default', 'application/octet-stream');
  PutByte($32);
  PutWord(TextLength('pwg-raster-document-resolution-supported'));
  PutText('pwg-raster-document-resolution-supported');
  PutWord(9);
  PutLong(75);
  PutLong(75);
  PutByte(3);
  PutStringAttribute($44, 'pwg-raster-document-type-supported', 'sgray_8');
  PutStringAttribute($44, '', 'srgb_8');
  PutStringAttribute($44, 'urf-supported', 'V1.4');
  PutStringAttribute($44, '', 'W8');
  PutStringAttribute($44, '', 'SRGB24');
  PutStringAttribute($44, '', 'RS75');
  PutStringAttribute($44, 'media-default', 'iso_a4_210x297mm');
  PutStringAttribute($44, 'print-color-mode-supported', 'color');
  PutStringAttribute($44, '', 'monochrome');
  PutIntegerAttribute($23, 'operations-supported', $0002);
  PutIntegerAttribute($23, '', $0004);
  PutIntegerAttribute($23, '', $0008);
  PutIntegerAttribute($23, '', $0009);
  PutIntegerAttribute($23, '', $000B);
end;

procedure SetLastMessage(Text: PChar; Width, Height: LongWord);
begin
  BuildLength := 0;
  PutText('job ');
  PutDecimal(Printer.JobCount);
  PutText(': ');
  PutText(Text);
  if Width > 0 then
  begin
    PutText(' ');
    PutDecimal(Width);
    PutText('x');
    PutDecimal(Height);
  end;
  PutByte(0);
  CopyText(@Printer.LastMessage[0], SizeOf(Printer.LastMessage), PChar(@Build[0]));
  BuildLength := 0;
end;

{ Print-Job: the document's first page header. }
procedure TakeJob;
var
  Offset: LongWord;
  Width, Height: LongWord;
begin
  Inc(Printer.JobCount);
  Offset := DocumentOffset;
  Width := 0;
  Height := 0;
  Printer.LastJobState := 8;
  if (Offset > 0) and (Offset + 4 + 380 <= BodyKept) and (Printer.Body[Offset] = Ord('R')) and
     (Printer.Body[Offset + 1] = Ord('a')) and (Printer.Body[Offset + 2] = Ord('S')) and
     (Printer.Body[Offset + 3] = Ord('2')) then
  begin
    Width := BodyLong(Offset + 4 + 372);
    Height := BodyLong(Offset + 4 + 376);
    if (Width > 0) and (Height > 0) then
    begin
      Printer.LastJobState := 9;
      Inc(Printer.PagesPrinted, BodyLong(Offset + 4 + 452));
      SetLastMessage('PWG raster', Width, Height);
    end;
  end
  else if (Offset > 0) and (Offset + 44 <= BodyKept) and (Printer.Body[Offset] = Ord('U')) and
     (Printer.Body[Offset + 1] = Ord('N')) then
  begin
    Width := BodyLong(Offset + 12 + 12);
    Height := BodyLong(Offset + 12 + 16);
    Printer.LastJobState := 9;
    Inc(Printer.PagesPrinted, BodyLong(Offset + 8));
    SetLastMessage('URF', Width, Height);
  end;
  if Printer.LastJobState <> 9 then
    SetLastMessage('not a raster document', 0, 0);
end;

procedure PutJobAttributes(JobId: LongInt);
begin
  PutByte(2);
  PutIntegerAttribute($21, 'job-id', JobId);
  PutStringAttribute($45, 'job-uri', 'ipp://localhost/ipp/print/job');
  PutIntegerAttribute($23, 'job-state', Printer.LastJobState);
  if Printer.LastJobState = 9 then
    PutStringAttribute($44, 'job-state-reasons', 'job-completed-successfully')
  else
    PutStringAttribute($44, 'job-state-reasons', 'document-format-error');
  PutStringAttribute($41, 'job-state-message', @Printer.LastMessage[0]);
end;

procedure AnswerIpp;
var
  Operation: Word;
  RequestId: LongWord;
begin
  BuildLength := 0;
  if Printer.BodyLength < 9 then
  begin
    FinishHttp(400, 'Bad Request', nil, nil);
    Exit;
  end;
  Operation := BodyWord(2);
  RequestId := BodyLong(4);
  case Operation of
    $000B:
      begin
        PutResponseStart(0, RequestId);
        PutPrinterAttributes;
      end;
    $0002:
      begin
        TakeJob;
        PutResponseStart(0, RequestId);
        PutJobAttributes(Printer.JobCount);
      end;
    $0004:
      PutResponseStart(0, RequestId);
    $0009:
      begin
        PutResponseStart(0, RequestId);
        PutJobAttributes(Printer.JobCount);
      end;
    $0008:
      begin
        Printer.LastJobState := 7;
        PutResponseStart(0, RequestId);
      end;
  else
    PutResponseStart($0501, RequestId);
  end;
  PutByte(3);
  FinishHttp(200, 'OK', 'application/ipp', nil);
end;

{ --- Requests --------------------------------------------------------------- }

function PathIs(Text: PChar): Boolean;
var
  Index: LongInt;
begin
  Index := 0;
  while (Text[Index] <> #0) and (Printer.Path[Index] = Text[Index]) do
    Inc(Index);
  Result := (Text[Index] = #0) and (Printer.Path[Index] = #0);
end;

procedure Respond;
var
  Scan: TVirtualScanAnswer;
begin
  BuildLength := 0;
  if (Printer.Method[0] = 'P') and PathIs('/ipp/print') then
    AnswerIpp
  else if AnswerVirtualScanner(@Printer.Method[0], @Printer.Path[0], @Printer.Body[0], Printer.BodyLength,
    @Build[0], AnswerLimit - 1024, Scan) then
  begin
    BuildLength := Scan.Length;
    FinishHttp(Scan.Status, Scan.Reason, Scan.ContentType, Scan.Location);
  end
  else
  begin
    PutText('not found');
    FinishHttp(404, 'Not Found', 'text/plain', nil);
  end;
  if Printer.AnswerLength + BuildLength <= AnswerLimit then
  begin
    CopyMemory(@Printer.Answer[Printer.AnswerLength], @Build[0], BuildLength);
    Inc(Printer.AnswerLength, BuildLength);
  end;
end;

{ The request line and Content-Length of the head received. }
procedure ParseHead;
var
  Index, Field: LongWord;
  Length: QWord;

  function Lower(Value: Byte): Byte;
  begin
    if (Value >= Ord('A')) and (Value <= Ord('Z')) then
      Result := Value + 32
    else
      Result := Value;
  end;

  function FieldIs(At: LongWord; Name: PChar): Boolean;
  var
    Position: LongWord;
  begin
    Position := 0;
    while (Name[Position] <> #0) and (At + Position < Printer.HeadLength) and
          (Lower(Printer.Head[At + Position]) = Byte(Name[Position])) do
      Inc(Position);
    Result := Name[Position] = #0;
  end;

begin
  Index := 0;
  Field := 0;
  while (Index < Printer.HeadLength) and (Printer.Head[Index] <> Ord(' ')) and (Field + 1 < SizeOf(Printer.Method)) do
  begin
    Printer.Method[Field] := Char(Printer.Head[Index]);
    Inc(Index);
    Inc(Field);
  end;
  Printer.Method[Field] := #0;
  Inc(Index);
  Field := 0;
  while (Index < Printer.HeadLength) and (Printer.Head[Index] <> Ord(' ')) and (Field + 1 < SizeOf(Printer.Path)) do
  begin
    Printer.Path[Field] := Char(Printer.Head[Index]);
    Inc(Index);
    Inc(Field);
  end;
  Printer.Path[Field] := #0;
  Printer.BodyWanted := 0;
  for Index := 0 to Printer.HeadLength - 1 do { unsigned-loop: a head always holds its request line (HeadLength >= 4) }
    if ((Index = 0) or (Printer.Head[Index - 1] = 10)) and FieldIs(Index, 'content-length:') then
    begin
      Field := Index + 15;
      while (Field < Printer.HeadLength) and (Printer.Head[Field] = Ord(' ')) do
        Inc(Field);
      Length := 0;
      while (Field < Printer.HeadLength) and (Printer.Head[Field] >= Ord('0')) and (Printer.Head[Field] <= Ord('9')) do
      begin
        Length := Length * 10 + (Printer.Head[Field] - Ord('0'));
        Inc(Field);
      end;
      Printer.BodyWanted := Length;
    end;
end;

{ Bytes of the HTTP stream from the host. }
procedure TakeStream(Data: PByte; Count: LongWord);
var
  Index: LongWord;
begin
  Index := 0;
  while Index < Count do
  begin
    if not Printer.InBody then
    begin
      if Printer.HeadLength < HeadLimit then
      begin
        Printer.Head[Printer.HeadLength] := Data[Index];
        Inc(Printer.HeadLength);
      end;
      Inc(Index);
      if (Printer.HeadLength >= 4) and (Printer.Head[Printer.HeadLength - 1] = 10) and
         (Printer.Head[Printer.HeadLength - 2] = 13) and (Printer.Head[Printer.HeadLength - 3] = 10) and
         (Printer.Head[Printer.HeadLength - 4] = 13) then
      begin
        ParseHead;
        Printer.InBody := True;
        Printer.BodyLength := 0;
      end;
    end
    else
    begin
      if Printer.BodyLength < BodyKept then
        Printer.Body[Printer.BodyLength] := Data[Index];
      Inc(Printer.BodyLength);
      Inc(Index);
    end;
    if Printer.InBody and (Printer.BodyLength >= Printer.BodyWanted) then
    begin
      Respond;
      Printer.InBody := False;
      Printer.HeadLength := 0;
    end;
  end;
end;

{ --- The backend ------------------------------------------------------------- }

procedure Describe(Context: Pointer; var Description: TAbiGrantUsbDescription);
begin
  FillMemory(@Description, SizeOf(Description), 0);
  Description.Size := SizeOf(Description);
  Description.Speed := 3;
  Description.Vendor := $1209;
  Description.Product := $0001;
  Description.Release := $0100;
  Description.InterfaceNumber := 0;
  Description.InterfaceClass := $07;
  Description.InterfaceSubclass := $01;
  Description.InterfaceProtocol := $04;
  Description.EndpointCount := 2;
  Description.Endpoints[0].Address := $01;
  Description.Endpoints[0].Attributes := 2;
  Description.Endpoints[0].MaximumPacket := PacketBytes;
  Description.Endpoints[1].Address := $81;
  Description.Endpoints[1].Attributes := 2;
  Description.Endpoints[1].MaximumPacket := PacketBytes;
  Description.Location[0] := 'v';
  Description.Location[1] := '3';
  Description.ConfigurationLength := SizeOf(Configuration);
end;

function Control(Context: Pointer; Setup: QWord; Buffer: Pointer; out Moved: LongWord): LongInt;
var
  Length, Count: LongWord;
  Data: PByte;
begin
  Moved := 0;
  Length := Word(Setup shr 48);
  Data := Buffer;
  { GET_DEVICE_ID (printer class 1.1, 4.2.1). }
  if (Byte(Setup) = $A1) and (Byte(Setup shr 8) = 0) then
  begin
    Count := TextLength(DeviceId) + 2;
    if Count > Length then
      Count := Length;
    if Count >= 2 then
    begin
      Data[0] := Byte((TextLength(DeviceId) + 2) shr 8);
      Data[1] := Byte(TextLength(DeviceId) + 2);
      CopyMemory(@Data[2], DeviceId, Count - 2);
    end;
    Moved := Count;
    Exit(ErrorNone);
  end;
  { GET_DESCRIPTOR (configuration). }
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
  if Endpoint <> $01 then
    Exit(ErrorInvalidArgument);
  AcquireMutex(Printer.Lock);
  TakeStream(Buffer, Length);
  ReleaseMutex(Printer.Lock);
  SignalEvent(Printer.Wake);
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
  if Endpoint <> $81 then
    Exit(ErrorInvalidArgument);
  AcquireMutex(Printer.Lock);
  Printer.HandlerContext := HandlerContext;
  Printer.Handler := Handler;
  ReleaseMutex(Printer.Lock);
  SignalEvent(Printer.Wake);
  Result := ErrorNone;
end;

procedure HoldReports(Context: Pointer; Endpoint: Byte);
begin
  Printer.Held := True;
end;

procedure ReleaseReports(Context: Pointer; Endpoint: Byte);
begin
  Printer.Held := False;
  SignalEvent(Printer.Wake);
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
    WaitForEventWithOptions(Printer.Wake, 20, False);
    repeat
      Count := 0;
      AcquireMutex(Printer.Lock);
      Handler := Printer.Handler;
      HandlerContext := Printer.HandlerContext;
      if Assigned(Handler) and not Printer.Held and (Printer.AnswerSent < Printer.AnswerLength) then
      begin
        Count := Printer.AnswerLength - Printer.AnswerSent;
        if Count > PacketBytes then
          Count := PacketBytes;
        CopyMemory(@Packet[0], @Printer.Answer[Printer.AnswerSent], Count);
        Inc(Printer.AnswerSent, Count);
        if Printer.AnswerSent = Printer.AnswerLength then
        begin
          Printer.AnswerSent := 0;
          Printer.AnswerLength := 0;
        end;
      end;
      ReleaseMutex(Printer.Lock);
      if Count > 0 then
        Handler(HandlerContext, $81, @Packet[0], Count);
    until Count = 0;
  until False;
end;

procedure StartVirtualPrinterIfAsked;
var
  Setup: TRelaySetup;
begin
  if not DriverTestOptionHas('usb-virtual-printer') then
    Exit;
  FillMemory(@Printer, SizeOf(Printer), 0);
  InitializeMutex(Printer.Lock);
  InitializeEvent(Printer.Wake, EventKindSynchronization, False);
  CopyText(@Printer.LastMessage[0], SizeOf(Printer.LastMessage), 'no jobs yet');
  BlankRelaySetup(Setup);
  Setup.DriverName := 'usb-printer';
  Setup.LibraryName := 'usb-printer';
  Setup.Identifier := 'usb:virtual-ipp-printer';
  Setup.BusKind := DriverBusUsbInterface;
  Setup.ClassKind := DriverClassService;
  Setup.DualMode := False;
  Setup.WaitForDriver := not DriverIsInstalled('usb-printer');
  Setup.Usb.Context := @Printer;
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
  CreateSystemThread(@AnswerThread, nil, 12, 'VirtualPrinter', False);
  if CreateRelayFromSetup(Setup) = nil then
    DebugWriteLine('[relay] the virtual printer''s relay could not be made');
end;

end.
