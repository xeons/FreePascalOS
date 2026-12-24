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
  /dev/meiN (Linux 7.3.7's main.c: mei_register, mei_fops), named by
  the lowest free number as mei_minor_get does. The file operations
  are Drivers.MeiFiles'; what Linux waits for here is a request kept
  in the open's queue (a read until a message or the disconnect, a
  write until the queue has room) and finished when the interrupt
  thread says the client changed (ClientChanged, under the device
  lock). Waiting requests can be cancelled.

  poll cannot ask the driver: each open's ready event is set while a
  message waits for it, or while it is not connected (EPOLLERR), and a
  read is kept asked for after the connect and after each message
  taken (mei_poll's mei_cl_read_start); its writable event while fewer
  than tx_queue_limit writes are queued (or it is not connected).
  ControlSetNonBlocking (CallControlHandle) makes a read with no
  message and a write with the queue full fail with ErrorWouldBlock
  (O_NONBLOCK's -EAGAIN); the C library keeps O_NONBLOCK to itself for
  device handles, so open and fcntl do not send it yet.

  The device stays when the card goes: its opens are taken off the
  card and answer ENODEV.
}
unit Drivers.MeiCharDevice;

{$mode objfpc}

interface

uses
  Drivers.MeiTypes;

type
  PMeiCharDevice = Pointer;

{ mei_register: /dev/meiN for Mei; nil if it could not be made. Sets
  Mei^.ClientChanged. }
function MeiCreateCharDevice(Mei: PMeiDevice): PMeiCharDevice;
{ mei_deregister: after the link is stopped (mei_stop), before the
  card is freed. }
procedure MeiRemoveCharDevice(CharDevice: PMeiCharDevice);

implementation

uses
  Runtime.Memory,
  Abi.SystemCalls,
  Memory.KernelHeap,
  Kernel.Events,
  Kernel.Mutex,
  Kernel.Scheduler,
  Io.Manager,
  Drivers.MeiClients,
  Drivers.MeiFiles;

const
  MaximumCharDevices = 8;
  OwnerReadWrite = $180;

type
  PMeiCharDeviceRecord = ^TMeiCharDeviceRecord;
  PMeiOpen = ^TMeiOpen;

  TMeiOpen = record
    Next: PMeiOpen;
    CharDevice: PMeiCharDeviceRecord;
    Client: TMeiHostClient;
    { The file's position in the message being read (*offset). }
    Offset: LongWord;
    Reads: TRequestQueue;
    Writes: TRequestQueue;
    Ready: TEvent;
    Writable: TEvent;
    { ControlSetNonBlocking: no waiting (O_NONBLOCK). }
    NonBlocking: Boolean;
    { Taken off the card that went. }
    Detached: Boolean;
  end;

  TMeiCharDeviceRecord = record
    { nil once the card is gone. }
    Mei: PMeiDevice;
    Device: PDeviceObject;
    Number: Integer;
    Name: array[0..15] of Char;
    { Guards Mei, InFlight and Opens. }
    Lock: TMutex;
    InFlight: LongInt;
    Opens: PMeiOpen;
  end;

var
  DeviceDriver: PDriverObject;
  NumbersLock: TMutex;
  NumbersReady: Boolean;
  NumberUsed: array[0..MaximumCharDevices - 1] of Boolean;

function AbiError(Status: LongInt): LongInt;
begin
  if Status = MeiErrorNoIoctl then
    Exit(ErrorUnsupported);
  Result := -Status;
end;

{ The card, locked, with this operation counted; nil once it is gone. }
function Enter(Record_: PMeiCharDeviceRecord): PMeiDevice;
begin
  AcquireMutex(Record_^.Lock);
  Result := Record_^.Mei;
  if Result <> nil then
    Inc(Record_^.InFlight);
  ReleaseMutex(Record_^.Lock);
  if Result <> nil then
    Result^.Lock(Result);
end;

procedure Leave(Record_: PMeiCharDeviceRecord; Mei: PMeiDevice);
begin
  Mei^.Unlock(Mei);
  AcquireMutex(Record_^.Lock);
  Dec(Record_^.InFlight);
  ReleaseMutex(Record_^.Lock);
end;

procedure UpdateReady(Open: PMeiOpen);
begin
  if Open^.Detached or MeiFileReadable(@Open^.Client, Open) then
    SignalEvent(Open^.Ready)
  else
    ResetEvent(Open^.Ready);
  if Open^.Detached or MeiFileWritable(@Open^.Client) then
    SignalEvent(Open^.Writable)
  else
    ResetEvent(Open^.Writable);
end;

procedure Finish(Request: PIoRequest; Status: LongInt);
begin
  if Status >= 0 then
  begin
    Request^.Information := Status;
    CompleteRequest(Request^, ErrorNone);
  end
  else
    CompleteRequest(Request^, AbiError(Status));
end;

procedure FailQueue(var Queue: TRequestQueue; Error: LongInt);
var
  Request: PIoRequest;
begin
  repeat
    Request := TakeQueuedRequest(Queue);
    if Request <> nil then
      CompleteRequest(Request^, Error);
  until Request = nil;
end;

{ The waiting reads and writes, oldest first, as far as they go now. }
procedure ServiceOpen(Open: PMeiOpen);
var
  Request: PIoRequest;
  Status: LongInt;
begin
  repeat
    Request := TakeQueuedRequest(Open^.Reads);
    if Request = nil then
      Break;
    { mei_read after wait_event_interruptible. }
    Status := MeiFileReadAgain(@Open^.Client, Open, Request^.Buffer, LongWord(Request^.Length), Open^.Offset);
    if Status = MeiErrorTryAgain then
    begin
      if not QueueRequestAtFront(Open^.Reads, Request^) then
        CompleteRequest(Request^, ErrorInterrupted);
      Break;
    end;
    Finish(Request, Status);
    if Status > 0 then
      MeiFileArmRead(@Open^.Client, Open);
  until False;
  repeat
    Request := TakeQueuedRequest(Open^.Writes);
    if Request = nil then
      Break;
    Status := MeiFileWrite(@Open^.Client, Open, Request^.Buffer, LongWord(Request^.Length));
    if Status = MeiErrorTryAgain then
    begin
      if not QueueRequestAtFront(Open^.Writes, Request^) then
        CompleteRequest(Request^, ErrorInterrupted);
      Break;
    end;
    Finish(Request, Status);
  until False;
  UpdateReady(Open);
end;

procedure ClientChanged(Client: PMeiHostClient);
begin
  if Client^.Owner <> nil then
    ServiceOpen(PMeiOpen(Client^.Owner));
end;

function OpenOf(var Request: TIoRequest): PMeiOpen;
begin
  Result := PMeiOpen(Request.OpenFile^.Context);
end;

function OpenMeiFile(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Record_: PMeiCharDeviceRecord;
  Mei: PMeiDevice;
  Open: PMeiOpen;
begin
  Record_ := PMeiCharDeviceRecord(Device^.Extension);
  Open := AllocateZeroedKernelMemory(SizeOf(TMeiOpen));
  if Open = nil then
    Exit(ErrorOutOfMemory);
  Mei := Enter(Record_);
  if Mei = nil then
  begin
    FreeKernelMemory(Open);
    Exit(ErrorNoDevice);
  end;
  Result := MeiFileOpen(Mei, @Open^.Client, Open);
  if Result = 0 then
  begin
    Open^.CharDevice := Record_;
    InitializeRequestQueue(Open^.Reads);
    InitializeRequestQueue(Open^.Writes);
    InitializeEvent(Open^.Ready, EventKindNotification, False);
    InitializeEvent(Open^.Writable, EventKindNotification, False);
    AcquireMutex(Record_^.Lock);
    Open^.Next := Record_^.Opens;
    Record_^.Opens := Open;
    ReleaseMutex(Record_^.Lock);
    UpdateReady(Open);
    Request.OpenFile^.Context := Open;
    Request.OpenFile^.ReadyEvent := @Open^.Ready;
    Request.OpenFile^.WritableEvent := @Open^.Writable;
  end;
  Leave(Record_, Mei);
  if Result <> 0 then
  begin
    FreeKernelMemory(Open);
    Exit(AbiError(Result));
  end;
  Result := ErrorNone;
end;

procedure ForgetOpen(Record_: PMeiCharDeviceRecord; Open: PMeiOpen);
var
  Link: ^PMeiOpen;
begin
  AcquireMutex(Record_^.Lock);
  Link := @Record_^.Opens;
  while Link^ <> nil do
  begin
    if Link^ = Open then
    begin
      Link^ := Open^.Next;
      Break;
    end;
    Link := @Link^^.Next;
  end;
  ReleaseMutex(Record_^.Lock);
end;

function CloseMeiFile(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Open: PMeiOpen;
  Mei: PMeiDevice;
begin
  Open := OpenOf(Request);
  if Open = nil then
    Exit(ErrorNone);
  Mei := nil;
  if not Open^.Detached then
    Mei := Enter(Open^.CharDevice);
  if Mei <> nil then
  begin
    if not Open^.Detached then
      MeiFileRelease(@Open^.Client, Open);
    FailQueue(Open^.Reads, ErrorNoDevice);
    FailQueue(Open^.Writes, ErrorNoDevice);
    Leave(Open^.CharDevice, Mei);
  end;
  ForgetOpen(Open^.CharDevice, Open);
  Request.OpenFile^.ReadyEvent := nil;
  Request.OpenFile^.WritableEvent := nil;
  Request.OpenFile^.Context := nil;
  FreeKernelMemory(Open);
  Result := ErrorNone;
end;

{ Read and write: done now, or kept until the client changes. }
function Transfer(var Request: TIoRequest; Reading: Boolean): LongInt;
var
  Open: PMeiOpen;
  Mei: PMeiDevice;
  Status: LongInt;
begin
  Open := OpenOf(Request);
  Request.Information := 0;
  if Open^.Detached then
    Exit(ErrorNoDevice);
  Mei := Enter(Open^.CharDevice);
  if Mei = nil then
    Exit(ErrorNoDevice);
  if Open^.Detached then
    Status := MeiErrorNoDevice
  else if Reading then
    Status := MeiFileRead(@Open^.Client, Open, Request.Buffer, LongWord(Request.Length), Open^.Offset)
  else
    Status := MeiFileWrite(@Open^.Client, Open, Request.Buffer, LongWord(Request.Length));
  if (Status = MeiErrorTryAgain) and Open^.NonBlocking then
    Result := ErrorWouldBlock
  else if Status = MeiErrorTryAgain then
  begin
    if Reading then
    begin
      if QueueRequest(Open^.Reads, Request) then
        Result := StatusPending
      else
        Result := ErrorInterrupted;
    end
    else if QueueRequest(Open^.Writes, Request) then
      Result := StatusPending
    else
      Result := ErrorInterrupted;
  end
  else if Status >= 0 then
  begin
    Request.Information := Status;
    Result := ErrorNone;
    if Reading and (Status > 0) then
      MeiFileArmRead(@Open^.Client, Open);
  end
  else
    Result := AbiError(Status);
  UpdateReady(Open);
  Leave(Open^.CharDevice, Mei);
end;

function ReadMeiFile(Device: PDeviceObject; var Request: TIoRequest): LongInt;
begin
  Result := Transfer(Request, True);
end;

function WriteMeiFile(Device: PDeviceObject; var Request: TIoRequest): LongInt;
begin
  Result := Transfer(Request, False);
end;

function ControlMeiFile(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Open: PMeiOpen;
  Mei: PMeiDevice;
  Status: LongInt;
begin
  Open := OpenOf(Request);
  Request.Information := 0;
  { fcntl's O_NONBLOCK, whatever the card's state. }
  if Request.ControlCode = ControlSetNonBlocking then
  begin
    Open^.NonBlocking := Request.ControlArgument <> 0;
    Exit(ErrorNone);
  end;
  if Open^.Detached then
    Exit(ErrorNoDevice);
  Mei := Enter(Open^.CharDevice);
  if Mei = nil then
    Exit(ErrorNoDevice);
  Status := MeiErrorNoDevice;
  if not Open^.Detached then
    Status := MeiFileControl(@Open^.Client, Open, LongWord(Request.ControlCode), Request.Buffer,
      LongWord(Request.Length));
  if (Status = 0) and ((Request.ControlCode = MeiIoctlConnectClient) or
    (Request.ControlCode = MeiIoctlConnectClientVtag)) then
    MeiFileArmRead(@Open^.Client, Open);
  if not Open^.Detached then
    UpdateReady(Open);
  Leave(Open^.CharDevice, Mei);
  if Status <> 0 then
    Exit(AbiError(Status));
  Result := ErrorNone;
end;

function TakeNumber: Integer;
var
  Index: Integer;
begin
  Result := -1;
  AcquireMutex(NumbersLock);
  for Index := 0 to MaximumCharDevices - 1 do
    if not NumberUsed[Index] then
    begin
      NumberUsed[Index] := True;
      Result := Index;
      Break;
    end;
  ReleaseMutex(NumbersLock);
end;

procedure GiveNumber(Number: Integer);
begin
  AcquireMutex(NumbersLock);
  NumberUsed[Number] := False;
  ReleaseMutex(NumbersLock);
end;

function MeiCreateCharDevice(Mei: PMeiDevice): PMeiCharDevice;
var
  Dispatch: TDispatchTable;
  Record_: PMeiCharDeviceRecord;
  Position: Integer;
begin
  Result := nil;
  if not NumbersReady then
  begin
    InitializeMutex(NumbersLock);
    NumbersReady := True;
  end;
  if DeviceDriver = nil then
  begin
    ZeroMemory(@Dispatch, SizeOf(Dispatch));
    Dispatch[IoFunctionOpen] := @OpenMeiFile;
    Dispatch[IoFunctionClose] := @CloseMeiFile;
    Dispatch[IoFunctionRead] := @ReadMeiFile;
    Dispatch[IoFunctionWrite] := @WriteMeiFile;
    Dispatch[IoFunctionControl] := @ControlMeiFile;
    DeviceDriver := CreateDriver('mei', Dispatch);
    if DeviceDriver = nil then
      Exit;
  end;
  Record_ := AllocateZeroedKernelMemory(SizeOf(TMeiCharDeviceRecord));
  if Record_ = nil then
    Exit;
  Record_^.Number := TakeNumber;
  if Record_^.Number < 0 then
  begin
    MeiSay(Mei, 'unable to get minor number');
    FreeKernelMemory(Record_);
    Exit;
  end;
  Position := 0;
  MeiAppendText(Record_^.Name, Position, 'mei');
  MeiAppendDecimal(Record_^.Name, Position, Record_^.Number);
  InitializeMutex(Record_^.Lock);
  Record_^.Device := CreateDevice(DeviceDriver, @Record_^.Name[0], DeviceKindCharacter, OwnerReadWrite, 0);
  if Record_^.Device = nil then
  begin
    MeiSay(Mei, 'unable to add device');
    GiveNumber(Record_^.Number);
    FreeKernelMemory(Record_);
    Exit;
  end;
  Record_^.Device^.Extension := Record_;
  Record_^.Mei := Mei;
  Mei^.Lock(Mei);
  Mei^.ClientChanged := @ClientChanged;
  Mei^.Unlock(Mei);
  Result := Record_;
end;

procedure MeiRemoveCharDevice(CharDevice: PMeiCharDevice);
var
  Record_: PMeiCharDeviceRecord;
  Mei: PMeiDevice;
  Open: PMeiOpen;
  Busy: Boolean;
begin
  Record_ := PMeiCharDeviceRecord(CharDevice);
  if Record_ = nil then
    Exit;
  AcquireMutex(Record_^.Lock);
  Mei := Record_^.Mei;
  Record_^.Mei := nil;
  ReleaseMutex(Record_^.Lock);
  if Mei = nil then
    Exit;
  UnlistDevice(Record_^.Device);
  { The operations under way end first. }
  repeat
    AcquireMutex(Record_^.Lock);
    Busy := Record_^.InFlight <> 0;
    ReleaseMutex(Record_^.Lock);
    if Busy then
      SleepMilliseconds(1);
  until not Busy;
  Mei^.Lock(Mei);
  Mei^.ClientChanged := nil;
  AcquireMutex(Record_^.Lock);
  Open := Record_^.Opens;
  while Open <> nil do
  begin
    MeiFileRelease(@Open^.Client, Open);
    Open^.Detached := True;
    FailQueue(Open^.Reads, ErrorNoDevice);
    FailQueue(Open^.Writes, ErrorNoDevice);
    SignalEvent(Open^.Ready);
    SignalEvent(Open^.Writable);
    Open := Open^.Next;
  end;
  ReleaseMutex(Record_^.Lock);
  Mei^.Unlock(Mei);
  GiveNumber(Record_^.Number);
end;

end.
