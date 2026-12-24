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
  The usb-serial package's driver: a USB serial adapter's port in user
  mode, published to the serial port class through the relay
  (DriverClassSerial, Relay.SerialClass): the kernel makes /dev/serialN
  of it, with the serial port ABI programs already have.

  The chip (UsbSerial.Chip and its kinds) turns each class request into
  a plan of control transfers; one plan runs at a time, in the order
  the requests came, and the request completes when its plan has
  (ErrorUnsupported at once for settings the chip cannot make). The
  start's plan (the chip's probe) ends with the port published
  (DriverSerialEventPublished).

  While the port is open (DriverControlSerialOpen 1) BulkReadsPosted
  bulk IN reads are kept posted (the relay streams the endpoint) as
  long as fewer than ReceiveHoldBytes wait for the relay's receive
  reads; when the relay reads less, the reads are not posted again and
  the kernel holds the endpoint (no byte is lost: the adapter's buffer
  fills, and with RTS/CTS the other end stops). An interrupt endpoint
  is read the same way (CH34x, CDC ACM), a CP210x polled every
  PollMilliseconds; what changes goes up as DriverSerialEventStatus.
  A transmit write is sent as bulk OUT pieces (the chip's framing), and
  completes with the bytes taken once the last piece went.
}
unit UsbSerial.Driver;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  SerialLineSettings,
  Driver.Objects,
  Driver.UsbBus,
  Driver.UsbClass,
  UsbSerial.Chip;

const
  BulkReadsPosted = 2;
  BulkReadBytes = 1024;
  InterruptReadsPosted = 1;
  ReceiveHoldBytes = 16384;
  PollMilliseconds = 200;
  EventQueueLimit = 32;
  { Reads failing this many times in a row (a stalled endpoint) are
    not posted again until the port is opened again. }
  ReadFailureLimit = 8;

type
  TPlanKind = (PlanProbe, PlanOpen, PlanClose, PlanRequest, PlanPoll);

  TQueuedPlan = record
    Plan: TControlPlan;
    Kind: TPlanKind;
    Request: TDriverRequest;
    HasRequest: Boolean;
  end;

  TRequestQueue = array of TDriverRequest;

  TUsbSerialDriver = class(TUsbClassDriver)
  private
    FChip: TSerialChip;
    FPlans: array of TQueuedPlan;
    FStep: LongInt;
    FStepInFlight: Boolean;
    FSerialEventReads: TRequestQueue;
    FSerialEvents: array of TAbiDriverSerialEvent;
    FReceiveReads: TRequestQueue;
    FReceived: TBytes;
    FWrites: TRequestQueue;
    FReadFailures: LongInt;
    FWriteOffset: LongWord;
    FWritePiece: LongWord;
    FWriteInFlight: Boolean;
    FBulkReads: LongInt;
    FInterruptReads: LongInt;
    FIsOpen: Boolean;
    FPublished: Boolean;
    FNextPoll: QWord;
    FBytesIn, FBytesOut: QWord;
    procedure QueuePlan(Plan: TControlPlan; Kind: TPlanKind; const Request: TDriverRequest; HasRequest: Boolean);
    procedure RunPlans;
    procedure FinishPlan(Status: LongInt);
    procedure StepCompleted(const Completion: TUsbCompletion);
    procedure PostReads;
    procedure PublishPort;
    procedure QueueStatus;
    procedure SendSerialEvents;
    procedure DeliverReceived;
    procedure SendNextPiece;
    procedure WriteCompleted(const Completion: TUsbCompletion);
    procedure TakeControl(const Request: TDriverRequest);
    procedure NoteReadOutcome(Status: LongInt);
    function TakeFromQueue(var Queue: TRequestQueue; First: LongInt; RequestId: QWord): Boolean;
  protected
    function ClassKind: LongWord; override;
    function StartUsb: LongInt; override;
    procedure UsbCompleted(const Completion: TUsbCompletion); override;
    procedure ClassRequest(const Request: TDriverRequest); override;
    procedure CancelRequest(RequestId: QWord); override;
  public
    destructor Destroy; override;
    function Name: string; override;
    function Version: string; override;
    function NextTimer: QWord; override;
    procedure TimerDue(TimeNow: QWord); override;
    { The chip for the grant's device, nil if none of the package's. }
    class function ChipFor(const Description: TAbiGrantUsbDescription): TSerialChip;
    property Chip: TSerialChip read FChip;
    property IsOpen: Boolean read FIsOpen;
    property Published: Boolean read FPublished;
    property BytesIn: QWord read FBytesIn;
    property BytesOut: QWord read FBytesOut;
    function BulkReadsWaiting: LongInt;
    function PlansWaiting: LongInt;
  end;

implementation

uses
  UsbSerial.Ftdi,
  UsbSerial.Cp210x,
  UsbSerial.Ch34x,
  UsbSerial.Pl2303,
  UsbSerial.CdcAcm;

const
  TagStep = 1;
  TagBulkRead = 2;
  TagInterruptRead = 3;
  TagWrite = 4;
  ClassCommunications = $02;
  SubclassAbstractControl = $02;

function BulkInTransfer(Tag: QWord; Endpoint: Byte; Length: LongWord): TUsbTransfer;
begin
  Result := Default(TUsbTransfer);
  Result.Tag := Tag;
  Result.Operation := DriverUsbBulkIn;
  Result.Endpoint := Endpoint;
  Result.Length := Length;
end;

function BulkOutTransfer(Tag: QWord; Endpoint: Byte; const Data: TBytes): TUsbTransfer;
begin
  Result := Default(TUsbTransfer);
  Result.Tag := Tag;
  Result.Operation := DriverUsbBulkOut;
  Result.Endpoint := Endpoint;
  Result.Data := Data;
  Result.Length := Length(Data);
end;

class function TUsbSerialDriver.ChipFor(const Description: TAbiGrantUsbDescription): TSerialChip;
begin
  if (Description.InterfaceClass = ClassCommunications) and (Description.InterfaceSubclass = SubclassAbstractControl) then
    Result := TCdcAcmChip.Create(Description)
  else
    case Description.Vendor of
      $0403: Result := TFtdiChip.Create(Description);
      $10C4: Result := TCp210xChip.Create(Description);
      $1A86, $4348, $2184, $9986: Result := TCh34xChip.Create(Description);
      $067B:
        if Pl2303IsKnownProduct(Description.Product) then
          Result := TPl2303Chip.Create(Description)
        else
          Result := nil;
    else
      Result := nil;
    end;
end;

destructor TUsbSerialDriver.Destroy;
var
  Index: LongInt;
begin
  for Index := 0 to High(FPlans) do
    FPlans[Index].Plan.Free;
  FChip.Free;
  inherited Destroy;
end;

function TUsbSerialDriver.Name: string;
begin
  Result := 'usb-serial';
end;

function TUsbSerialDriver.Version: string;
begin
  Result := '1.0.0';
end;

function TUsbSerialDriver.ClassKind: LongWord;
begin
  Result := DriverClassSerial;
end;

function TUsbSerialDriver.BulkReadsWaiting: LongInt;
begin
  Result := FBulkReads;
end;

function TUsbSerialDriver.PlansWaiting: LongInt;
begin
  Result := Length(FPlans);
end;

function TUsbSerialDriver.StartUsb: LongInt;
var
  Plan: TControlPlan;
  NoRequest: TDriverRequest;
begin
  FChip := ChipFor(FUsbDescription);
  if FChip = nil then
  begin
    Say(Format('%.4x:%.4x is no adapter this driver knows', [FUsbDescription.Vendor, FUsbDescription.Product]));
    Exit(ErrorNoDevice);
  end;
  if (FChip is TFtdiChip) and (TFtdiChip(FChip).Chip = FtdiUnknown) then
  begin
    Say(Format('FTDI bcdDevice %.4x is no UART this driver knows', [FUsbDescription.Release]));
    Exit(ErrorNoDevice);
  end;
  if not FChip.FindEndpoints(FUsb) then
  begin
    Say('the adapter has no bulk IN and OUT endpoints');
    Exit(ErrorNoDevice);
  end;
  Plan := TControlPlan.Create;
  FChip.Probe(Plan);
  NoRequest := Default(TDriverRequest);
  QueuePlan(Plan, PlanProbe, NoRequest, False);
  Result := ErrorNone;
end;

{ --- Plans ------------------------------------------------------------------ }

procedure TUsbSerialDriver.QueuePlan(Plan: TControlPlan; Kind: TPlanKind; const Request: TDriverRequest;
  HasRequest: Boolean);
begin
  SetLength(FPlans, Length(FPlans) + 1);
  FPlans[High(FPlans)].Plan := Plan;
  FPlans[High(FPlans)].Kind := Kind;
  FPlans[High(FPlans)].Request := Request;
  FPlans[High(FPlans)].HasRequest := HasRequest;
  RunPlans;
end;

procedure TUsbSerialDriver.RunPlans;
var
  Transfer: TUsbTransfer;
begin
  while not FStepInFlight and (Length(FPlans) > 0) do
  begin
    if FGone then
    begin
      FinishPlan(ErrorNoDevice);
      Continue;
    end;
    if FStep >= FPlans[0].Plan.Count then
    begin
      FinishPlan(ErrorNone);
      Continue;
    end;
    Transfer := FPlans[0].Plan.Steps[FStep].Transfer;
    Transfer.Tag := TagStep;
    if not Submit(Transfer) then
    begin
      if FGone then
        FinishPlan(ErrorNoDevice)
      else
        FinishPlan(ErrorIo);
      Continue;
    end;
    FStepInFlight := True;
  end;
end;

procedure TUsbSerialDriver.FinishPlan(Status: LongInt);
var
  Done: TQueuedPlan;
begin
  Done := FPlans[0];
  Delete(FPlans, 0, 1);
  FStep := 0;
  if Done.HasRequest then
    Complete(Done.Request, Status, 0);
  case Done.Kind of
    PlanProbe:
      if Status = ErrorNone then
        PublishPort
      else
        Say(Format('the adapter did not answer its probe (error %d)', [Status]));
    PlanOpen:
      if Status = ErrorNone then
        PostReads;
  end;
  Done.Plan.Free;
end;

procedure TUsbSerialDriver.StepCompleted(const Completion: TUsbCompletion);
var
  Step: TControlStep;
  Failed: Boolean;
  Data: TBytes;
begin
  FStepInFlight := False;
  if Length(FPlans) = 0 then
    Exit;
  Step := FPlans[0].Plan.Steps[FStep];
  Failed := Completion.Status <> ErrorNone;
  if Failed and not Step.MayFail then
  begin
    FinishPlan(Completion.Status);
    RunPlans;
    Exit;
  end;
  if FPlans[0].Kind = PlanPoll then
  begin
    if not Failed and FChip.TakePoll(Copy(Completion.Data, 0, Completion.Moved)) then
      QueueStatus;
  end
  else if Step.Answer <> 0 then
  begin
    Data := Copy(Completion.Data, 0, Completion.Moved);
    FChip.Learn(Step.Answer, Data, Failed, FPlans[0].Plan);
  end;
  Inc(FStep);
  RunPlans;
end;

{ --- Events ----------------------------------------------------------------- }

procedure TUsbSerialDriver.SendSerialEvents;
var
  Request: TDriverRequest;
begin
  while (Length(FSerialEventReads) > 0) and (Length(FSerialEvents) > 0) do
  begin
    Request := FSerialEventReads[0];
    Delete(FSerialEventReads, 0, 1);
    Move(FSerialEvents[0], Request.Data^, SizeOf(TAbiDriverSerialEvent));
    Delete(FSerialEvents, 0, 1);
    Complete(Request, ErrorNone, SizeOf(TAbiDriverSerialEvent));
  end;
end;

procedure TUsbSerialDriver.PublishPort;
var
  Event: TAbiDriverSerialEvent;
begin
  Event := Default(TAbiDriverSerialEvent);
  Event.Size := SizeOf(Event);
  Event.Kind := DriverSerialEventPublished;
  Event.SerialKind := FChip.SerialKind;
  Event.Capabilities := FChip.Capabilities;
  Event.MaximumBaud := FChip.MaximumBaud;
  StrPLCopy(@Event.Name[0], FChip.ChipName, High(Event.Name));
  SetLength(FSerialEvents, Length(FSerialEvents) + 1);
  FSerialEvents[High(FSerialEvents)] := Event;
  FPublished := True;
  Say(Format('%s published (bulk IN %.2x, OUT %.2x)', [FChip.ChipName, FChip.BulkIn.Address,
    FChip.BulkOut.Address]));
  SendSerialEvents;
end;

procedure TUsbSerialDriver.QueueStatus;
var
  Status: TSerialLineStatus;
  Event: TAbiDriverSerialEvent;
begin
  Status := FChip.TakeStatus;
  { A status that waits is replaced, its errors kept. }
  if (Length(FSerialEvents) > 0) and (FSerialEvents[High(FSerialEvents)].Kind = DriverSerialEventStatus) then
  begin
    FSerialEvents[High(FSerialEvents)].ModemInputs := Status.ModemInputs;
    FSerialEvents[High(FSerialEvents)].Errors := FSerialEvents[High(FSerialEvents)].Errors or Status.Errors;
    FSerialEvents[High(FSerialEvents)].TransmitterEmpty := Ord(Status.TransmitterEmpty);
    Exit;
  end;
  if Length(FSerialEvents) >= EventQueueLimit then
    Exit;
  Event := Default(TAbiDriverSerialEvent);
  Event.Size := SizeOf(Event);
  Event.Kind := DriverSerialEventStatus;
  Event.ModemInputs := Status.ModemInputs;
  Event.Errors := Status.Errors;
  Event.TransmitterEmpty := Ord(Status.TransmitterEmpty);
  SetLength(FSerialEvents, Length(FSerialEvents) + 1);
  FSerialEvents[High(FSerialEvents)] := Event;
  SendSerialEvents;
end;

{ --- Received bytes ---------------------------------------------------------- }

procedure TUsbSerialDriver.PostReads;
begin
  if FReadFailures >= ReadFailureLimit then
    Exit;
  while FIsOpen and not FGone and (FBulkReads < BulkReadsPosted) and (Length(FReceived) < ReceiveHoldBytes) do
  begin
    if not Submit(BulkInTransfer(TagBulkRead, FChip.BulkIn.Address, BulkReadBytes)) then
      Break;
    Inc(FBulkReads);
  end;
  while FIsOpen and not FGone and FChip.HasInterruptIn and (FInterruptReads < InterruptReadsPosted) do
  begin
    if not Submit(UsbInterruptInTransfer(TagInterruptRead, FChip.InterruptIn.Address, FChip.InterruptReadBytes)) then
      Break;
    Inc(FInterruptReads);
  end;
end;

procedure TUsbSerialDriver.DeliverReceived;
var
  Request: TDriverRequest;
  Count: LongWord;
begin
  while (Length(FReceiveReads) > 0) and (Length(FReceived) > 0) do
  begin
    Request := FReceiveReads[0];
    Delete(FReceiveReads, 0, 1);
    Count := Length(FReceived);
    if Count > Request.Entry.BufferLength then
      Count := Request.Entry.BufferLength;
    Move(FReceived[0], Request.Data^, Count);
    Delete(FReceived, 0, Count);
    Complete(Request, ErrorNone, Count);
  end;
  PostReads;
end;

{ --- Transmitted bytes ------------------------------------------------------- }

procedure TUsbSerialDriver.SendNextPiece;
var
  Request: TDriverRequest;
  Piece: LongWord;
  Data: TBytes;
begin
  while not FWriteInFlight and (Length(FWrites) > 0) do
  begin
    Request := FWrites[0];
    if FGone or not FIsOpen or (FWriteOffset >= Request.Entry.BufferLength) then
    begin
      Delete(FWrites, 0, 1);
      if FGone then
        Complete(Request, ErrorNoDevice, 0)
      else if not FIsOpen then
        Complete(Request, ErrorIo, 0)
      else
        Complete(Request, ErrorNone, FWriteOffset);
      FWriteOffset := 0;
      Continue;
    end;
    Piece := Request.Entry.BufferLength - FWriteOffset;
    if Piece > FChip.OutPieceBytes then
      Piece := FChip.OutPieceBytes;
    SetLength(Data, Piece);
    Move(Request.Data[FWriteOffset], Data[0], Piece);
    if not Submit(BulkOutTransfer(TagWrite, FChip.BulkOut.Address, FChip.FrameOut(Data))) then
    begin
      Delete(FWrites, 0, 1);
      Complete(Request, ErrorIo, FWriteOffset);
      FWriteOffset := 0;
      Continue;
    end;
    FWritePiece := Piece;
    FWriteInFlight := True;
  end;
end;

procedure TUsbSerialDriver.WriteCompleted(const Completion: TUsbCompletion);
var
  Request: TDriverRequest;
begin
  FWriteInFlight := False;
  if Length(FWrites) = 0 then
    Exit;
  if Completion.Status <> ErrorNone then
  begin
    Request := FWrites[0];
    Delete(FWrites, 0, 1);
    if FWriteOffset > 0 then
      Complete(Request, ErrorNone, FWriteOffset)
    else
      Complete(Request, Completion.Status, 0);
    FWriteOffset := 0;
  end
  else
  begin
    Inc(FWriteOffset, FWritePiece);
    Inc(FBytesOut, FWritePiece);
  end;
  SendNextPiece;
end;

{ --- Completions -------------------------------------------------------------- }

procedure TUsbSerialDriver.NoteReadOutcome(Status: LongInt);
begin
  if (Status = ErrorNone) or (Status = ErrorInterrupted) then
    FReadFailures := 0
  else if Status <> ErrorNoDevice then
  begin
    Inc(FReadFailures);
    if FReadFailures = ReadFailureLimit then
      Say(Format('the adapter''s reads fail (error %d): not read until opened again', [Status]));
  end;
end;

procedure TUsbSerialDriver.UsbCompleted(const Completion: TUsbCompletion);
var
  Before: LongInt;
begin
  case Completion.Tag of
    TagStep:
      StepCompleted(Completion);
    TagBulkRead:
      begin
        Dec(FBulkReads);
        NoteReadOutcome(Completion.Status);
        if (Completion.Status = ErrorNone) and FIsOpen then
        begin
          Before := Length(FReceived);
          if FChip.TakeBulkIn(Completion.Data, Completion.Moved, FReceived) then
            QueueStatus;
          Inc(FBytesIn, Length(FReceived) - Before);
          DeliverReceived;
        end
        else if Completion.Status <> ErrorNoDevice then
          PostReads;
      end;
    TagInterruptRead:
      begin
        Dec(FInterruptReads);
        NoteReadOutcome(Completion.Status);
        if (Completion.Status = ErrorNone) and FChip.TakeInterrupt(Completion.Data, Completion.Moved) then
          QueueStatus;
        if Completion.Status <> ErrorNoDevice then
          PostReads;
      end;
    TagWrite:
      WriteCompleted(Completion);
  end;
end;

{ --- The class's requests ----------------------------------------------------- }

procedure TUsbSerialDriver.TakeControl(const Request: TDriverRequest);
var
  Plan: TControlPlan;
  Settings: TSerialLineSettings;
  Status: LongInt;
  Lines: LongWord;
begin
  Plan := TControlPlan.Create;
  Status := ErrorNone;
  case Request.Entry.Code of
    DriverControlSerialOpen:
      if Request.Entry.Value <> 0 then
      begin
        FIsOpen := True;
        FReceived := nil;
        FReadFailures := 0;
        FChip.TakeStatus;
        FChip.Open(Plan);
        QueuePlan(Plan, PlanOpen, Request, True);
        Exit;
      end
      else
      begin
        FIsOpen := False;
        FReceived := nil;
        FChip.Close(Plan);
        QueuePlan(Plan, PlanClose, Request, True);
        SendNextPiece;
        Exit;
      end;
    DriverControlSerialSettings:
      if not DecodeSerialSettings(QWord(Request.Entry.Value), Settings) then
        Status := ErrorInvalidArgument
      else
        Status := FChip.Configure(Settings, Plan);
    DriverControlSerialModemLines:
      begin
        Lines := LongWord(Request.Entry.Value);
        FChip.SetModemLines((Lines and SerialModemDtr) <> 0, (Lines and SerialModemRts) <> 0, Plan);
      end;
    DriverControlSerialBreak:
      Status := FChip.SetBreak(Request.Entry.Value <> 0, Plan);
    DriverControlSerialPurge:
      begin
        if (Request.Entry.Value and SerialPurgeReceive) <> 0 then
          FReceived := nil;
        FChip.Purge((Request.Entry.Value and SerialPurgeReceive) <> 0, (Request.Entry.Value and SerialPurgeTransmit) <> 0,
          Plan);
      end;
  else
    Status := ErrorUnsupported;
  end;
  if Status <> ErrorNone then
  begin
    Plan.Free;
    Complete(Request, Status, 0);
    Exit;
  end;
  QueuePlan(Plan, PlanRequest, Request, True);
end;

procedure TUsbSerialDriver.ClassRequest(const Request: TDriverRequest);
begin
  if FChip = nil then
  begin
    Complete(Request, ErrorNoDevice, 0);
    Exit;
  end;
  case Request.Entry.Operation of
    DriverRequestRead:
      case Request.Entry.Code of
        DriverControlSerialEvent:
          begin
            if (Request.Data = nil) or (Request.Entry.BufferLength < SizeOf(TAbiDriverSerialEvent)) then
            begin
              Complete(Request, ErrorInvalidArgument, 0);
              Exit;
            end;
            SetLength(FSerialEventReads, Length(FSerialEventReads) + 1);
            FSerialEventReads[High(FSerialEventReads)] := Request;
            SendSerialEvents;
          end;
        DriverControlSerialReceive:
          begin
            if (Request.Data = nil) or (Request.Entry.BufferLength = 0) then
            begin
              Complete(Request, ErrorInvalidArgument, 0);
              Exit;
            end;
            SetLength(FReceiveReads, Length(FReceiveReads) + 1);
            FReceiveReads[High(FReceiveReads)] := Request;
            DeliverReceived;
          end;
      else
        Complete(Request, ErrorUnsupported, 0);
      end;
    DriverRequestWrite:
      if (Request.Entry.Code = DriverControlSerialTransmit) and (Request.Data <> nil) then
      begin
        SetLength(FWrites, Length(FWrites) + 1);
        FWrites[High(FWrites)] := Request;
        SendNextPiece;
      end
      else
        Complete(Request, ErrorUnsupported, 0);
    DriverRequestControl:
      TakeControl(Request);
  else
    Complete(Request, ErrorUnsupported, 0);
  end;
end;

{ Completes the request of Queue (from First) with ErrorInterrupted. }
function TUsbSerialDriver.TakeFromQueue(var Queue: TRequestQueue; First: LongInt; RequestId: QWord): Boolean;
var
  Index: LongInt;
  Request: TDriverRequest;
begin
  for Index := First to High(Queue) do
    if Queue[Index].Entry.RequestId = RequestId then
    begin
      Request := Queue[Index];
      Delete(Queue, Index, 1);
      Complete(Request, ErrorInterrupted, 0);
      Exit(True);
    end;
  Result := False;
end;

procedure TUsbSerialDriver.CancelRequest(RequestId: QWord);
begin
  { A write being sent (the first) finishes; a later one goes. }
  if not TakeFromQueue(FSerialEventReads, 0, RequestId) and not TakeFromQueue(FReceiveReads, 0, RequestId) then
    TakeFromQueue(FWrites, 1, RequestId);
end;

{ --- Polling ------------------------------------------------------------------- }

function TUsbSerialDriver.NextTimer: QWord;
var
  Transfer: TUsbTransfer;
begin
  if FIsOpen and not FGone and FChip.PollStep(Transfer) then
  begin
    if FNextPoll = 0 then
      FNextPoll := Now + PollMilliseconds;
    Result := FNextPoll;
  end
  else
    Result := 0;
end;

procedure TUsbSerialDriver.TimerDue(TimeNow: QWord);
var
  Transfer: TUsbTransfer;
  Plan: TControlPlan;
  NoRequest: TDriverRequest;
begin
  if (FNextPoll = 0) or (TimeNow < FNextPoll) then
    Exit;
  FNextPoll := TimeNow + PollMilliseconds;
  { Only when nothing else waits: a poll never delays a request. }
  if not FIsOpen or (Length(FPlans) > 0) or not FChip.PollStep(Transfer) then
    Exit;
  Plan := TControlPlan.Create;
  Plan.Add(Transfer, 0, True);
  NoRequest := Default(TDriverRequest);
  QueuePlan(Plan, PlanPoll, NoRequest, False);
end;

end.
