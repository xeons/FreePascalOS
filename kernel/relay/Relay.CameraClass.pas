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
  A camera published by a user-mode driver (docs/architecture/
  driver-framework-user-mode-u2.md): a camera of Io.Cameras, as the
  kernel's UVC driver registers, its device ABI the same.

  The driver says what the camera is and its modes with camera events
  (DriverControlCameraEvent, a read kept posted: the first publishes,
  more modes follow); once all have come the worker registers the
  camera. Io.Cameras' routines (a program's thread, the camera's lock
  held) become requests the routine waits for: configure (the mode and
  interval; the driver negotiates), start (into the frame pool, by its
  serial), stop, get and set a control. Statistics are those the last
  frame carried.

  While streaming the worker keeps FillsPosted fill reads posted
  (DriverControlCameraFill), each naming a frame buffer taken from the
  camera (CameraTakeFillBuffer): the driver writes the frame into the
  frame pool (the camera's buffers, as a section over their pages that
  the host maps with ControlGrantMapClassPool) and completes the read
  when the frame ends; the buffer becomes the program's next frame. The
  user-mode path's frame latency is measured from the bus completion
  that ended the frame (the frame's ReportTime) to here.

  After a restart the camera stays registered (programs see no change)
  and frames in flight are lost. If it was streaming, the new instance is
  configured with the mode and interval set, given the controls set
  since, and started again into the same pool: the stream goes on. If
  any step fails, the stream is interrupted: the program's wait for a
  frame fails with ErrorIo until it stops and starts the stream again
  (then the requests go to the instance as at first).

  After a removal the camera leaves /dev (CameraWentAway) and its record
  stays (a program may have it open): the kernel's from then on.
}
unit Relay.CameraClass;

{$mode objfpc}

interface

uses
  Abi.SystemCalls,
  Relay.Types;

function InitializeCameraClass(Relay: PRelay): Boolean;
procedure CameraInstanceRunning(Relay: PRelay);
procedure ServeCameraClass(Relay: PRelay);
procedure WithdrawCameraClass(Relay: PRelay);
{ ControlGrantMapClassPool: the frame pool of Serial, a section handle
  of the calling process. }
function MapCameraPool(Relay: PRelay; var Request: TAbiGrantClassPool): LongInt;

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  Kernel.Clock,
  Kernel.Events,
  Kernel.Threads,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.LedgerOwners,
  Kernel.Mutex,
  Objects.Manager,
  Objects.Sections,
  Processes.Handles,
  Processes.Process,
  Processes.Thread,
  Io.Manager,
  Io.Cameras,
  Relay.Latency,
  Relay.Requests;

const
  FillsPosted = 2;
  CallWaitMilliseconds = 5000;
  MaximumKeptControls = 16;

type
  PCameraRelay = ^TCameraRelay;

  TFillRead = record
    Owner: PCameraRelay;
    Request: TIoRequest;
    Frame: TAbiDriverCameraFrame;
    Posted: Boolean;
    Index: Integer;
    Serial: LongWord;
  end;
  PFillRead = ^TFillRead;

  TResumeStep = (ResumeIdle, ResumeConfigure, ResumeControls, ResumeStart);

  TCameraRelay = record
    Relay: PRelay;
    Lock: TSpinLock;
    Camera: TCamera;
    Registered: Boolean;
    Withdrawn: Boolean;
    { Modes gathered from camera events; Published: all came. }
    ModeTotal: LongWord;
    ModesHave: LongWord;
    Published: Boolean;
    EventRequest: TIoRequest;
    Event: TAbiDriverCameraEvent;
    EventPosted: Boolean;
    { One routine's request at a time (the camera's lock is held). }
    CallRequest: TIoRequest;
    CallControl: TAbiCameraControl;
    CallBusy: Boolean;
    CallDone: TEvent;
    { What was set, for a new instance. }
    Mode: LongWord;
    Interval: LongWord;
    Configured: Boolean;
    Controls: array[0..MaximumKeptControls - 1] of TAbiCameraControl;
    ControlCount: Integer;
    { The program streams (Start returned ErrorNone until Stop). }
    StreamWanted: Boolean;
    { The instance streams into the pool: fills are posted. }
    Streaming: Boolean;
    Serial: LongWord;
    Pool: PSectionObject;
    BufferCount: LongWord;
    BufferBytes: LongWord;
    Fills: array[0..FillsPosted - 1] of TFillRead;
    Statistics: TAbiCameraStatistics;
    Resume: TResumeStep;
    ResumeControl: Integer;
    ResumeRequest: TIoRequest;
    ResumeBuffer: TAbiCameraControl;
    ResumeInFlight: Boolean;
    ResumeFailed: Boolean;
  end;

function CameraRelayOf(Relay: PRelay): PCameraRelay;
begin
  Result := PCameraRelay(Relay^.ClassPart);
end;

{ --- Requests ------------------------------------------------------------------ }

procedure PrepareRequest(Owner: PCameraRelay; var Request: TIoRequest; Operation: TIoFunction; Code, Argument: QWord;
  Buffer: Pointer; Length: LongWord; Done: TCompletionRoutine; Context: Pointer);
begin
  FillMemory(@Request, SizeOf(TIoRequest), 0);
  Request.Operation := Operation;
  Request.Device := Owner^.Relay^.ClassDevice;
  Request.ControlCode := Code;
  Request.ControlArgument := Argument;
  Request.Buffer := Buffer;
  Request.Length := Length;
  Request.Status := StatusPending;
  Request.CompletionRoutine := Done;
  Request.CompletionContext := Context;
end;

procedure CallFinished(Request: PIoRequest);
var
  Owner: PCameraRelay;
begin
  Owner := PCameraRelay(Request^.CompletionContext);
  Owner^.CallBusy := False;
  SignalEvent(Owner^.CallDone);
end;

{ Sends the routine's request and waits for it: its status, Information
  its completion's Value. }
function Call(Owner: PCameraRelay; Operation: TIoFunction; Code, Argument: QWord; Buffer: Pointer; Length: LongWord;
  out Information: Int64): LongInt;
var
  Events: array[0..0] of PEvent;
  Which: LongInt;
begin
  Information := 0;
  if Owner^.Withdrawn then
    Exit(ErrorNoDevice);
  { A request that outlived its wait is still out. }
  if Owner^.CallBusy then
    Exit(ErrorBusy);
  ResetEvent(Owner^.CallDone);
  PrepareRequest(Owner, Owner^.CallRequest, Operation, Code, Argument, Buffer, Length, @CallFinished, Owner);
  Owner^.CallBusy := True;
  Result := SendRelayRequest(Owner^.Relay, Owner^.CallRequest);
  if Result <> StatusPending then
  begin
    Owner^.CallBusy := False;
    Exit;
  end;
  Events[0] := @Owner^.CallDone;
  if WaitForAnyEvent(@Events[0], 1, CallWaitMilliseconds, False, Which) <> WaitSignaled then
    Exit(ErrorTimedOut);
  Result := Owner^.CallRequest.Status;
  Information := Owner^.CallRequest.Information;
end;

{ --- Io.Cameras' routines (a program's thread, the camera's lock held) ------------ }

function CameraConfigure(Context: Pointer; ModeIndex: LongWord; var Interval: LongWord;
  out MaximumFrameBytes: LongWord): LongInt;
var
  Owner: PCameraRelay;
  Information: Int64;
begin
  Owner := PCameraRelay(Context);
  MaximumFrameBytes := 0;
  Result := Call(Owner, IoFunctionControl, DriverControlCameraConfigure, QWord(ModeIndex) or (QWord(Interval) shl 32),
    nil, 0, Information);
  if Result <> ErrorNone then
    Exit;
  Interval := LongWord(QWord(Information) and $FFFFFFFF);
  MaximumFrameBytes := LongWord(QWord(Information) shr 32);
  Owner^.Mode := ModeIndex;
  Owner^.Interval := Interval;
  Owner^.Configured := True;
end;

{ Lets go of the frame pool (the host may keep its own mapping until it
  closes its handle). }
procedure DropPool(Owner: PCameraRelay);
begin
  if Owner^.Pool <> nil then
    DereferenceObject(Owner^.Pool);
  Owner^.Pool := nil;
  Owner^.BufferCount := 0;
  Owner^.BufferBytes := 0;
end;

function CameraStart(Context: Pointer): LongInt;
var
  Owner: PCameraRelay;
  Pages: PQWord;
  Count: LongWord;
  Bytes: LongWord;
  Information: Int64;
  PreviousOwner: TLedgerOwner;
begin
  Owner := PCameraRelay(Context);
  if not CameraFramePages(@Owner^.Camera, Pages, Count, Bytes) then
    Exit(ErrorInvalidArgument);
  DropPool(Owner);
  PreviousOwner := EnterLedgerOwner(TLedgerOwner(Owner^.Relay^.NodeId));
  Owner^.Pool := CreateSectionOverPages(Pages, QWord(Count) * (Bytes div 4096));
  LeaveLedgerOwner(PreviousOwner);
  if Owner^.Pool = nil then
    Exit(ErrorOutOfMemory);
  Owner^.BufferCount := Count;
  Owner^.BufferBytes := Bytes;
  Inc(Owner^.Serial);
  if Owner^.Serial = 0 then
    Owner^.Serial := 1;
  Owner^.Resume := ResumeIdle;
  Owner^.StreamWanted := True;
  Result := Call(Owner, IoFunctionControl, DriverControlCameraStart, Owner^.Serial, nil, 0, Information);
  if Result <> ErrorNone then
  begin
    Owner^.StreamWanted := False;
    DropPool(Owner);
    Exit;
  end;
  Owner^.Streaming := True;
  SignalEvent(Owner^.Relay^.Work);
end;

procedure CameraStop(Context: Pointer);
var
  Owner: PCameraRelay;
  Information: Int64;
begin
  Owner := PCameraRelay(Context);
  Owner^.StreamWanted := False;
  Owner^.Streaming := False;
  Owner^.Resume := ResumeIdle;
  { The driver completes the fills it holds as it stops. }
  if Owner^.Relay^.Phase = PhaseRunning then
    Call(Owner, IoFunctionControl, DriverControlCameraStop, Owner^.Serial, nil, 0, Information);
  { A frame the driver fills from now on is no frame (the serial is old). }
  Inc(Owner^.Serial);
  DropPool(Owner);
end;

function CameraGetControl(Context: Pointer; var Control: TAbiCameraControl): LongInt;
var
  Owner: PCameraRelay;
  Information: Int64;
begin
  Owner := PCameraRelay(Context);
  Owner^.CallControl := Control;
  Result := Call(Owner, IoFunctionRead, DriverControlCameraGetControl, Control.Control, @Owner^.CallControl,
    SizeOf(TAbiCameraControl), Information);
  if (Result = ErrorNone) and (Information = SizeOf(TAbiCameraControl)) then
    Control := Owner^.CallControl
  else if Result = ErrorNone then
    Result := ErrorIo;
end;

procedure KeepControl(Owner: PCameraRelay; const Control: TAbiCameraControl);
var
  Index: Integer;
begin
  for Index := 0 to Owner^.ControlCount - 1 do
    if Owner^.Controls[Index].Control = Control.Control then
    begin
      Owner^.Controls[Index] := Control;
      Exit;
    end;
  if Owner^.ControlCount < MaximumKeptControls then
  begin
    Owner^.Controls[Owner^.ControlCount] := Control;
    Inc(Owner^.ControlCount);
  end;
end;

function CameraSetControl(Context: Pointer; var Control: TAbiCameraControl): LongInt;
var
  Owner: PCameraRelay;
  Information: Int64;
begin
  Owner := PCameraRelay(Context);
  Owner^.CallControl := Control;
  Result := Call(Owner, IoFunctionWrite, DriverControlCameraSetControl, Control.Control, @Owner^.CallControl,
    SizeOf(TAbiCameraControl), Information);
  if Result = ErrorNone then
    KeepControl(Owner, Control);
end;

procedure CameraGetStatistics(Context: Pointer; out Statistics: TAbiCameraStatistics);
var
  Owner: PCameraRelay;
  PreviousLevel: TPriorityLevel;
begin
  Owner := PCameraRelay(Context);
  PreviousLevel := AcquireSpinLock(Owner^.Lock);
  Statistics := Owner^.Statistics;
  ReleaseSpinLock(Owner^.Lock, PreviousLevel);
end;

const
  CameraRoutines: TCameraRoutines = (
    Configure: @CameraConfigure;
    Start: @CameraStart;
    Stop: @CameraStop;
    GetControl: @CameraGetControl;
    SetControl: @CameraSetControl;
    GetStatistics: @CameraGetStatistics);

{ --- Camera events -------------------------------------------------------------- }

procedure PostEvent(Owner: PCameraRelay); forward;

procedure TakeModes(Owner: PCameraRelay; const Event: TAbiDriverCameraEvent);
var
  Index: LongWord;
  Target: LongWord;
begin
  if Event.ModeCount > DriverCameraEventModesEach then
    Exit;
  for Index := 1 to Event.ModeCount do
  begin
    Target := Event.FirstMode + Index - 1;
    if Target < MaximumCameraModes then
    begin
      Owner^.Camera.Modes[Target] := Event.Modes[Index - 1];
      Owner^.Camera.Modes[Target].Index := Target;
    end;
  end;
  if Event.FirstMode + Event.ModeCount > Owner^.ModesHave then
    Owner^.ModesHave := Event.FirstMode + Event.ModeCount;
end;

procedure EventArrived(Request: PIoRequest);
var
  Owner: PCameraRelay;
  Event: ^TAbiDriverCameraEvent;
begin
  Owner := PCameraRelay(Request^.CompletionContext);
  Owner^.EventPosted := False;
  if Owner^.Withdrawn then
    Exit;
  Event := @Owner^.Event;
  if (Request^.Status = ErrorNone) and (Request^.Information = SizeOf(TAbiDriverCameraEvent)) and
     (Event^.Size = SizeOf(TAbiDriverCameraEvent)) and not Owner^.Registered then
    case Event^.Kind of
      DriverCameraEventPublished:
        begin
          Owner^.Camera.Description := Event^.Description;
          Owner^.ModeTotal := Event^.ModeTotal;
          if Owner^.ModeTotal > MaximumCameraModes then
            Owner^.ModeTotal := MaximumCameraModes;
          Owner^.ModesHave := 0;
          TakeModes(Owner, Event^);
        end;
      DriverCameraEventModes:
        TakeModes(Owner, Event^);
    end;
  if not Owner^.Registered and (Owner^.ModeTotal > 0) and (Owner^.ModesHave >= Owner^.ModeTotal) then
  begin
    Owner^.Published := True;
    SignalEvent(Owner^.Relay^.Work);
  end;
  if Request^.Status <> ErrorNoDevice then
    PostEvent(Owner);
end;

procedure PostEvent(Owner: PCameraRelay);
begin
  if Owner^.EventPosted or Owner^.Withdrawn then
    Exit;
  FillMemory(@Owner^.Event, SizeOf(Owner^.Event), 0);
  PrepareRequest(Owner, Owner^.EventRequest, IoFunctionRead, DriverControlCameraEvent, 0, @Owner^.Event,
    SizeOf(TAbiDriverCameraEvent), @EventArrived, Owner);
  Owner^.EventPosted := True;
  if SendRelayRequest(Owner^.Relay, Owner^.EventRequest) <> StatusPending then
    Owner^.EventPosted := False;
end;

{ --- Fills ------------------------------------------------------------------------ }

procedure FillArrived(Request: PIoRequest);
var
  Fill: PFillRead;
  Owner: PCameraRelay;
  PreviousLevel: TPriorityLevel;
  Kept: Boolean;
begin
  Fill := PFillRead(Request^.CompletionContext);
  Owner := Fill^.Owner;
  Kept := False;
  { A fill of an older stream names a buffer that is not its any more. }
  if Fill^.Serial = Owner^.Serial then
  begin
    if (Request^.Status = ErrorNone) and (Request^.Information = SizeOf(TAbiDriverCameraFrame)) and
       (Fill^.Frame.Size = SizeOf(TAbiDriverCameraFrame)) and (Fill^.Frame.BytesUsed <= Owner^.BufferBytes) then
    begin
      Kept := CameraFinishFillBuffer(@Owner^.Camera, Fill^.Index, Fill^.Frame.BytesUsed, Fill^.Frame.Flags,
        Fill^.Frame.PresentationTime);
      PreviousLevel := AcquireSpinLock(Owner^.Lock);
      Owner^.Statistics := Fill^.Frame.Statistics;
      ReleaseSpinLock(Owner^.Lock, PreviousLevel);
      if Kept and (Fill^.Frame.ReportTime <> 0) then
        RecordRelayLatency(Owner^.Relay, Fill^.Frame.ReportTime);
    end;
    if not Kept then
      CameraDropFillBuffer(@Owner^.Camera, Fill^.Index);
  end;
  Fill^.Posted := False;
  SignalEvent(Owner^.Relay^.Work);
end;

procedure PostFills(Owner: PCameraRelay);
var
  Index: Integer;
  Fill: PFillRead;
  Buffer: Integer;
  Capacity: LongWord;
begin
  for Index := 0 to FillsPosted - 1 do
  begin
    Fill := @Owner^.Fills[Index];
    if Fill^.Posted then
      Continue;
    if not CameraTakeFillBuffer(@Owner^.Camera, Buffer, Capacity) then
      Exit;
    Fill^.Owner := Owner;
    Fill^.Index := Buffer;
    Fill^.Serial := Owner^.Serial;
    FillMemory(@Fill^.Frame, SizeOf(Fill^.Frame), 0);
    PrepareRequest(Owner, Fill^.Request, IoFunctionRead, DriverControlCameraFill,
      QWord(LongWord(Buffer)) or (QWord(Owner^.Serial) shl 32), @Fill^.Frame, SizeOf(TAbiDriverCameraFrame),
      @FillArrived, Fill);
    Fill^.Posted := True;
    if SendRelayRequest(Owner^.Relay, Fill^.Request) <> StatusPending then
    begin
      Fill^.Posted := False;
      CameraDropFillBuffer(@Owner^.Camera, Buffer);
      Exit;
    end;
  end;
end;

{ --- Taking the stream up again ----------------------------------------------------- }

procedure ResumeStepDone(Request: PIoRequest);
var
  Owner: PCameraRelay;
begin
  Owner := PCameraRelay(Request^.CompletionContext);
  if Request^.Status <> ErrorNone then
    Owner^.ResumeFailed := True;
  Owner^.ResumeInFlight := False;
  SignalEvent(Owner^.Relay^.Work);
end;

procedure SendResumeStep(Owner: PCameraRelay; Operation: TIoFunction; Code, Argument: QWord; Buffer: Pointer;
  Length: LongWord);
begin
  PrepareRequest(Owner, Owner^.ResumeRequest, Operation, Code, Argument, Buffer, Length, @ResumeStepDone, Owner);
  Owner^.ResumeInFlight := True;
  if SendRelayRequest(Owner^.Relay, Owner^.ResumeRequest) <> StatusPending then
  begin
    Owner^.ResumeInFlight := False;
    Owner^.ResumeFailed := True;
  end;
end;

procedure AdvanceResume(Owner: PCameraRelay);
begin
  if Owner^.ResumeInFlight then
    Exit;
  if not Owner^.StreamWanted then
  begin
    Owner^.Resume := ResumeIdle;
    Exit;
  end;
  if Owner^.ResumeFailed then
  begin
    Owner^.Resume := ResumeIdle;
    Owner^.ResumeFailed := False;
    { The program learns of it; it stops and starts again. }
    CameraStreamInterrupted(@Owner^.Camera, ErrorIo);
    Exit;
  end;
  case Owner^.Resume of
    ResumeConfigure:
      begin
        Owner^.Resume := ResumeControls;
        Owner^.ResumeControl := 0;
        SendResumeStep(Owner, IoFunctionControl, DriverControlCameraConfigure,
          QWord(Owner^.Mode) or (QWord(Owner^.Interval) shl 32), nil, 0);
      end;
    ResumeControls:
      if Owner^.ResumeControl < Owner^.ControlCount then
      begin
        Owner^.ResumeBuffer := Owner^.Controls[Owner^.ResumeControl];
        Inc(Owner^.ResumeControl);
        SendResumeStep(Owner, IoFunctionWrite, DriverControlCameraSetControl, Owner^.ResumeBuffer.Control,
          @Owner^.ResumeBuffer, SizeOf(TAbiCameraControl));
      end
      else
      begin
        Owner^.Resume := ResumeStart;
        SendResumeStep(Owner, IoFunctionControl, DriverControlCameraStart, Owner^.Serial, nil, 0);
      end;
    ResumeStart:
      begin
        Owner^.Resume := ResumeIdle;
        Owner^.Streaming := True;
      end;
  end;
end;

{ --- The class part --------------------------------------------------------------- }

function InitializeCameraClass(Relay: PRelay): Boolean;
var
  Owner: PCameraRelay;
begin
  { A camera given up stays the kernel's; a new record each time. }
  if Relay^.ClassPart = nil then
    Relay^.ClassPart := AllocateZeroedKernelMemory(SizeOf(TCameraRelay))
  else
    FillMemory(Relay^.ClassPart, SizeOf(TCameraRelay), 0);
  Owner := CameraRelayOf(Relay);
  if Owner = nil then
    Exit(False);
  Owner^.Relay := Relay;
  InitializeSpinLock(Owner^.Lock);
  InitializeEvent(Owner^.CallDone, EventKindNotification, False);
  Owner^.Camera.Routines := CameraRoutines;
  Owner^.Camera.Context := Owner;
  Result := True;
end;

procedure CameraInstanceRunning(Relay: PRelay);
var
  Owner: PCameraRelay;
begin
  Owner := CameraRelayOf(Relay);
  if (Owner = nil) or Owner^.Withdrawn then
    Exit;
  PostEvent(Owner);
  { Frames in flight went with the old instance (their fills are sent
    again to this one). }
  Owner^.Streaming := False;
  if Owner^.StreamWanted and Owner^.Configured then
  begin
    Owner^.Resume := ResumeConfigure;
    Owner^.ResumeFailed := False;
  end;
  SignalEvent(Relay^.Work);
end;

procedure ServeCameraClass(Relay: PRelay);
var
  Owner: PCameraRelay;
begin
  Owner := CameraRelayOf(Relay);
  if (Owner = nil) or Owner^.Withdrawn then
    Exit;
  if Owner^.Published and not Owner^.Registered then
  begin
    Owner^.Camera.ModeCount := Owner^.ModeTotal;
    Owner^.Camera.Description.ModeCount := Owner^.ModeTotal;
    Owner^.Registered := RegisterCamera(@Owner^.Camera);
    Owner^.Published := False;
  end;
  if Relay^.Phase <> PhaseRunning then
    Exit;
  if Owner^.Resume <> ResumeIdle then
    AdvanceResume(Owner);
  if Owner^.Streaming and Owner^.StreamWanted then
    PostFills(Owner);
end;

procedure WithdrawCameraClass(Relay: PRelay);
var
  Owner: PCameraRelay;
begin
  Owner := CameraRelayOf(Relay);
  if (Owner = nil) or Owner^.Withdrawn then
    Exit;
  Owner^.Withdrawn := True;
  Owner^.StreamWanted := False;
  Owner^.Streaming := False;
  if Owner^.Registered then
  begin
    CameraWentAway(@Owner^.Camera);
    DropPool(Owner);
    { The camera's device file may still be open: the record stays. }
    SetKernelMemoryOwner(Owner, LedgerOwnerKernel);
    Relay^.ClassPart := nil;
  end
  else
    DropPool(Owner);
end;

function MapCameraPool(Relay: PRelay; var Request: TAbiGrantClassPool): LongInt;
var
  Owner: PCameraRelay;
  Process: PProcess;
  Handle: Int64;
begin
  Request.Section := -1;
  Owner := CameraRelayOf(Relay);
  if (Relay^.ClassKind <> DriverClassCamera) or (Owner = nil) then
    Exit(ErrorUnsupported);
  if (Owner^.Pool = nil) or (Request.Serial <> Owner^.Serial) then
    Exit(ErrorNotFound);
  Process := CurrentProcess;
  AcquireMutex(Process^.Lock);
  Handle := InsertHandle(Process^.Handles, HandleKindSection, Owner^.Pool, 0);
  ReleaseMutex(Process^.Lock);
  if Handle < 0 then
    Exit(ErrorTooManyHandles);
  Request.Section := Handle;
  Request.Bytes := QWord(Owner^.BufferCount) * Owner^.BufferBytes;
  Request.BufferCount := Owner^.BufferCount;
  Request.BufferBytes := Owner^.BufferBytes;
  Result := ErrorNone;
end;

end.
