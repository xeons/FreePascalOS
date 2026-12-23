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
  Cameras: the part that does not depend on the hardware
  (docs/architecture/cameras.md; the requests are in Abi.Cameras.inc).

  A camera driver fills in a TCamera (what it is, its modes, its
  routines) and registers it: the camera gets a device file,
  /dev/camera0, camera1... Any number of programs may open it and ask
  what it is, its modes and its controls. The first to set a mode owns
  the stream until it closes: it gets the frame buffers
  (Io.CameraBuffers) mapped from its handle, starts and stops the
  stream, and takes frames as they come (each buffer its own until it
  gives it back).

  The driver, while streaming, takes a buffer for each frame
  (CameraBeginFrame), writes the frame's bytes in (CameraAppendFrame)
  and finishes it (CameraEndFrame), all at dispatch level. A camera
  unplugged (CameraWentAway) stops, leaves /dev and fails what is
  asked of it from then on; its record stays (open handles name it).
}
unit Io.Cameras;

{$mode objfpc}

interface

uses
  Abi.SystemCalls,
  Io.Manager;

const
  MaximumCameraModes = 64;

type
  TCameraRoutines = record
    { Negotiates mode ModeIndex with the device at Interval (0: the
      mode's default; set to what was agreed). MaximumFrameBytes: the
      buffer each frame needs. ErrorNone or an Abi error. Passive
      level, not while streaming. }
    Configure: function(Context: Pointer; ModeIndex: LongWord; var Interval: LongWord;
      out MaximumFrameBytes: LongWord): LongInt;
    { Starts streaming the mode configured; ErrorNone or an Abi error. }
    Start: function(Context: Pointer): LongInt;
    { Stops it; no frame is begun or written once it returns. }
    Stop: procedure(Context: Pointer);
    GetControl: function(Context: Pointer; var Control: TAbiCameraControl): LongInt;
    SetControl: function(Context: Pointer; var Control: TAbiCameraControl): LongInt;
    GetStatistics: procedure(Context: Pointer; out Statistics: TAbiCameraStatistics);
  end;

  PCamera = ^TCamera;
  TCamera = record
    { Filled by the driver before registering. }
    Routines: TCameraRoutines;
    Context: Pointer;
    Description: TAbiCameraDescription;
    ModeCount: Integer;
    Modes: array[0..MaximumCameraModes - 1] of TAbiCameraMode;
    { Private to this unit. }
    Device: PDeviceObject;
    State: Pointer;
  end;

{ Creates the camera's device file; False if it could not be. Passive
  level. }
function RegisterCamera(Camera: PCamera): Boolean;
{ The camera's device is gone (unplugged): streaming stops, its waiters
  wake, it leaves /dev. Passive level. }
procedure CameraWentAway(Camera: PCamera);
{ For the driver while streaming (dispatch level or below). }
function CameraBeginFrame(Camera: PCamera; out Capacity: LongWord): Boolean;
procedure CameraAppendFrame(Camera: PCamera; Offset: LongWord; Data: PByte; Length: LongWord);
procedure CameraEndFrame(Camera: PCamera; BytesUsed, Flags, PresentationTime: LongWord);

{ For a driver that fills several frames at once from elsewhere (the
  relay, for a user-mode driver: docs/architecture/
  driver-framework-user-mode-u2.md), at dispatch level or below: a
  buffer to fill (a free one, else the oldest frame not taken), its
  frame finished (False: the stream was reset since) or lost. }
function CameraTakeFillBuffer(Camera: PCamera; out Index: Integer; out Capacity: LongWord): Boolean;
function CameraFinishFillBuffer(Camera: PCamera; Index: Integer; BytesUsed, Flags, PresentationTime: LongWord): Boolean;
procedure CameraDropFillBuffer(Camera: PCamera; Index: Integer);
{ The frame buffers' pages (BufferCount buffers of BufferBytes, one
  after another), from the driver's Start routine (the camera's lock is
  held then); False if there are none. }
function CameraFramePages(Camera: PCamera; out Pages: PQWord; out BufferCount, BufferBytes: LongWord): Boolean;
{ The stream broke under its owner (a user-mode driver could not take
  it up again after a restart): waiting for a frame fails with Status
  until the owner stops and starts the stream again. Takes no lock (any
  level up to dispatch). }
procedure CameraStreamInterrupted(Camera: PCamera; Status: LongInt);

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Memory.KernelHeap,
  Kernel.LedgerOwners,
  Kernel.Mutex,
  Kernel.Events,
  Kernel.Threads,
  Kernel.Scheduler,
  Kernel.Clock,
  Io.CameraBuffers,
  Debug.Output;

const
  { camera0 to camera9. }
  MaximumCameras = 10;
  { Frame buffers kept, and what they may take in all. }
  PreferredBufferCount = 4;
  MinimumBufferCount = 2;
  MaximumBufferMemory = 64 * 1024 * 1024;

type
  PCameraState = ^TCameraState;
  TCameraState = record
    Lock: TMutex;
    { The open that set the mode (nil: none). }
    Owner: PDeviceFile;
    Configured: Boolean;
    Streaming: Boolean;
    Gone: Boolean;
    Stream: TAbiCameraStream;
    Buffers: TCameraBufferPool;
    FrameArrived: TEvent;
    { CameraStreamInterrupted's status (0: none). }
    StreamError: LongInt;
  end;

var
  CameraDriver: PDriverObject;

function StateOf(Camera: PCamera): PCameraState;
begin
  Result := PCameraState(Camera^.State);
end;

function CameraOf(Device: PDeviceObject): PCamera;
begin
  Result := PCamera(Device^.Extension);
end;

{ --- The driver's side --------------------------------------------------------- }

function CameraBeginFrame(Camera: PCamera; out Capacity: LongWord): Boolean;
begin
  Result := TakeCameraBufferToFill(StateOf(Camera)^.Buffers, Capacity);
end;

procedure CameraAppendFrame(Camera: PCamera; Offset: LongWord; Data: PByte; Length: LongWord);
begin
  WriteCameraBuffer(StateOf(Camera)^.Buffers, Offset, Data, Length);
end;

procedure CameraEndFrame(Camera: PCamera; BytesUsed, Flags, PresentationTime: LongWord);
begin
  if FinishCameraBuffer(StateOf(Camera)^.Buffers, BytesUsed, Flags, PresentationTime, ClockNanoseconds) then
    SignalEvent(StateOf(Camera)^.FrameArrived);
end;

function CameraTakeFillBuffer(Camera: PCamera; out Index: Integer; out Capacity: LongWord): Boolean;
begin
  Result := TakeCameraBufferAt(StateOf(Camera)^.Buffers, Index, Capacity);
end;

function CameraFinishFillBuffer(Camera: PCamera; Index: Integer; BytesUsed, Flags, PresentationTime: LongWord): Boolean;
begin
  Result := FinishCameraBufferAt(StateOf(Camera)^.Buffers, Index, BytesUsed, Flags, PresentationTime,
    ClockNanoseconds);
  if Result then
    SignalEvent(StateOf(Camera)^.FrameArrived);
end;

procedure CameraDropFillBuffer(Camera: PCamera; Index: Integer);
begin
  DropCameraBufferAt(StateOf(Camera)^.Buffers, Index);
end;

function CameraFramePages(Camera: PCamera; out Pages: PQWord; out BufferCount, BufferBytes: LongWord): Boolean;
var
  State: PCameraState;
begin
  State := StateOf(Camera);
  Pages := State^.Buffers.Pages;
  BufferCount := LongWord(State^.Buffers.Count);
  BufferBytes := State^.Buffers.BufferBytes;
  Result := (Pages <> nil) and (BufferCount > 0);
end;

procedure CameraStreamInterrupted(Camera: PCamera; Status: LongInt);
var
  State: PCameraState;
begin
  State := StateOf(Camera);
  if State = nil then
    Exit;
  State^.StreamError := Status;
  SignalEvent(State^.FrameArrived);
end;

{ --- Streaming ------------------------------------------------------------------- }

{ Caller holds the lock. }
procedure StopStreamingLocked(Camera: PCamera);
var
  State: PCameraState;
begin
  State := StateOf(Camera);
  State^.StreamError := 0;
  if not State^.Streaming then
    Exit;
  State^.Streaming := False;
  if not State^.Gone then
    Camera^.Routines.Stop(Camera^.Context);
  ResetCameraBuffers(State^.Buffers, False);
  SignalEvent(State^.FrameArrived);
end;

{ The owner closes, or the camera goes: the stream and its buffers go. }
procedure ReleaseOwnershipLocked(Camera: PCamera);
var
  State: PCameraState;
begin
  State := StateOf(Camera);
  StopStreamingLocked(Camera);
  FreeCameraBuffers(State^.Buffers);
  State^.Owner := nil;
  State^.Configured := False;
end;

function SetMode(Camera: PCamera; OpenFile: PDeviceFile; var Stream: TAbiCameraStream): LongInt;
var
  State: PCameraState;
  Interval: LongWord;
  FrameBytes: LongWord;
  PageBytes: QWord;
  Count: Integer;
  Mode: ^TAbiCameraMode;
begin
  State := StateOf(Camera);
  if (State^.Owner <> nil) and (State^.Owner <> OpenFile) then
    Exit(ErrorBusy);
  if State^.Streaming then
    Exit(ErrorBusy);
  if Stream.ModeIndex >= LongWord(Camera^.ModeCount) then
    Exit(ErrorInvalidArgument);
  Mode := @Camera^.Modes[Stream.ModeIndex];
  Interval := Stream.Interval;
  Result := Camera^.Routines.Configure(Camera^.Context, Stream.ModeIndex, Interval, FrameBytes);
  if Result <> ErrorNone then
    Exit;
  if (FrameBytes = 0) or (FrameBytes > MaximumBufferMemory div MinimumBufferCount) then
    Exit(ErrorInvalidArgument);
  PageBytes := (QWord(FrameBytes) + 4095) and not QWord(4095);
  Count := PreferredBufferCount;
  while (Count > MinimumBufferCount) and (QWord(Count) * PageBytes > MaximumBufferMemory) do
    Dec(Count);
  if not AllocateCameraBuffers(State^.Buffers, Count, FrameBytes) then
    Exit(ErrorOutOfMemory);
  State^.Owner := OpenFile;
  State^.Configured := True;
  Stream.Interval := Interval;
  Stream.Format := Mode^.Format;
  Stream.Width := Mode^.Width;
  Stream.Height := Mode^.Height;
  Stream.MaximumFrameBytes := FrameBytes;
  Stream.BufferCount := State^.Buffers.Count;
  Stream.BufferBytes := State^.Buffers.BufferBytes;
  Stream.MappingBytes := QWord(State^.Buffers.Count) * State^.Buffers.BufferBytes;
  State^.Stream := Stream;
end;

function StartStreaming(Camera: PCamera; OpenFile: PDeviceFile): LongInt;
var
  State: PCameraState;
begin
  State := StateOf(Camera);
  if (State^.Owner <> OpenFile) or not State^.Configured then
    Exit(ErrorInvalidArgument);
  if State^.Streaming then
    Exit(ErrorNone);
  ResetCameraBuffers(State^.Buffers, True);
  State^.StreamError := 0;
  State^.Streaming := True;
  Result := Camera^.Routines.Start(Camera^.Context);
  if Result <> ErrorNone then
  begin
    State^.Streaming := False;
    ResetCameraBuffers(State^.Buffers, False);
  end;
end;

{ Waits for the next frame; the lock is not held while waiting. }
function WaitFrame(Camera: PCamera; OpenFile: PDeviceFile; var Frame: TAbiCameraFrame): LongInt;
var
  State: PCameraState;
  Index: Integer;
  Taken: TCameraFrameRecord;
  Timeout: QWord;
begin
  State := StateOf(Camera);
  if State^.Owner <> OpenFile then
    Exit(ErrorInvalidArgument);
  Timeout := Frame.TimeoutMilliseconds;
  if Frame.TimeoutMilliseconds = CameraWaitForever then
    Timeout := InfiniteTimeout;
  repeat
    ResetEvent(State^.FrameArrived);
    if State^.Gone then
      Exit(ErrorNoDevice);
    if not State^.Streaming then
      Exit(ErrorInvalidArgument);
    if State^.StreamError <> 0 then
      Exit(State^.StreamError);
    if TakeReadyCameraBuffer(State^.Buffers, Index, Taken) then
    begin
      Frame.Buffer := LongWord(Index);
      Frame.BytesUsed := Taken.BytesUsed;
      Frame.Flags := Taken.Flags;
      Frame.Sequence := Taken.Sequence;
      Frame.Time := Taken.Time;
      Frame.PresentationTime := Taken.PresentationTime;
      Exit(ErrorNone);
    end;
    case WaitForEventWithOptions(State^.FrameArrived, Timeout, True) of
      WaitAlerted:
        Exit(ErrorInterrupted);
      WaitTimedOut:
        Exit(ErrorTimedOut);
    end;
  until False;
end;

{ --- The device file ------------------------------------------------------------- }

{ The open a request comes from. A close carries a copy of the device
  file (Io.BoundedRequests), not the file itself, so an open is known by
  its Context: the device file as it opened. }
function OpenerOf(const Request: TIoRequest): PDeviceFile;
begin
  Result := nil;
  if Request.OpenFile <> nil then
    Result := PDeviceFile(Request.OpenFile^.Context);
end;

function OpenCamera(Device: PDeviceObject; var Request: TIoRequest): LongInt;
begin
  if StateOf(CameraOf(Device))^.Gone then
    Exit(ErrorNoDevice);
  Request.OpenFile^.Context := Request.OpenFile;
  Result := ErrorNone;
end;

function CloseCamera(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Camera: PCamera;
  State: PCameraState;
begin
  Camera := CameraOf(Device);
  State := StateOf(Camera);
  AcquireMutex(State^.Lock);
  if State^.Owner = OpenerOf(Request) then
    ReleaseOwnershipLocked(Camera);
  ReleaseMutex(State^.Lock);
  Result := ErrorNone;
end;

function MapCamera(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  State: PCameraState;
  Pages: PQWord;
begin
  State := StateOf(CameraOf(Device));
  AcquireMutex(State^.Lock);
  Result := ErrorInvalidArgument;
  if State^.Owner <> OpenerOf(Request) then
    Result := ErrorAccessDenied
  else
  begin
    Pages := CameraBufferPages(State^.Buffers, Request.Offset, Request.Length);
    if Pages <> nil then
    begin
      Request.MapPages := Pages;
      Result := ErrorNone;
    end;
  end;
  ReleaseMutex(State^.Lock);
end;

{ The record of a request is at least Size bytes. }
function HasRecord(var Request: TIoRequest; Size: QWord): Boolean;
begin
  Result := (Request.Buffer <> nil) and (Request.Length >= Size);
end;

function DescribeCamera(Camera: PCamera; var Request: TIoRequest): LongInt;
var
  Description: ^TAbiCameraDescription;
begin
  if not HasRecord(Request, SizeOf(TAbiCameraDescription)) then
    Exit(ErrorInvalidArgument);
  Description := Request.Buffer;
  Description^ := Camera^.Description;
  Description^.ModeCount := LongWord(Camera^.ModeCount);
  Description^.Streaming := Ord(StateOf(Camera)^.Streaming);
  Result := ErrorNone;
end;

function GetMode(Camera: PCamera; var Request: TIoRequest): LongInt;
var
  Mode: ^TAbiCameraMode;
  Index: LongWord;
begin
  if not HasRecord(Request, SizeOf(TAbiCameraMode)) then
    Exit(ErrorInvalidArgument);
  Mode := Request.Buffer;
  Index := Mode^.Index;
  if Index >= LongWord(Camera^.ModeCount) then
    Exit(ErrorNotFound);
  Mode^ := Camera^.Modes[Index];
  Mode^.Index := Index;
  Result := ErrorNone;
end;

function HandleControl(Camera: PCamera; var Request: TIoRequest): LongInt;
var
  Control: ^TAbiCameraControl;
begin
  if not HasRecord(Request, SizeOf(TAbiCameraControl)) then
    Exit(ErrorInvalidArgument);
  Control := Request.Buffer;
  if (Control^.Control = 0) or (Control^.Control > CameraControlCount) or
     ((Camera^.Description.Controls and (LongWord(1) shl Control^.Control)) = 0) then
    Exit(ErrorUnsupported);
  if Request.ControlCode = ControlCameraGetControl then
    Result := Camera^.Routines.GetControl(Camera^.Context, Control^)
  else
    Result := Camera^.Routines.SetControl(Camera^.Context, Control^);
end;

function GetStatistics(Camera: PCamera; var Request: TIoRequest): LongInt;
var
  Statistics: ^TAbiCameraStatistics;
  Dropped: QWord;
begin
  if not HasRecord(Request, SizeOf(TAbiCameraStatistics)) then
    Exit(ErrorInvalidArgument);
  Statistics := Request.Buffer;
  Camera^.Routines.GetStatistics(Camera^.Context, Statistics^);
  { Frames the program did not take in time count as dropped too. }
  Dropped := StateOf(Camera)^.Buffers.Dropped;
  Statistics^.DroppedFrames := Statistics^.DroppedFrames + Dropped;
  Result := ErrorNone;
end;

function ControlCamera(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Camera: PCamera;
  State: PCameraState;
begin
  Camera := CameraOf(Device);
  State := StateOf(Camera);
  Request.Information := 0;
  if State^.Gone then
    Exit(ErrorNoDevice);
  { Waiting for a frame holds no lock. }
  if Request.ControlCode = ControlCameraWaitFrame then
  begin
    if not HasRecord(Request, SizeOf(TAbiCameraFrame)) then
      Exit(ErrorInvalidArgument);
    Exit(WaitFrame(Camera, OpenerOf(Request), TAbiCameraFrame(Request.Buffer^)));
  end;
  AcquireMutex(State^.Lock);
  case Request.ControlCode of
    ControlCameraDescribe:
      Result := DescribeCamera(Camera, Request);
    ControlCameraGetMode:
      Result := GetMode(Camera, Request);
    ControlCameraSetMode:
      if HasRecord(Request, SizeOf(TAbiCameraStream)) then
        Result := SetMode(Camera, OpenerOf(Request), TAbiCameraStream(Request.Buffer^))
      else
        Result := ErrorInvalidArgument;
    ControlCameraStart:
      Result := StartStreaming(Camera, OpenerOf(Request));
    ControlCameraStop:
      if State^.Owner = OpenerOf(Request) then
      begin
        StopStreamingLocked(Camera);
        Result := ErrorNone;
      end
      else
        Result := ErrorInvalidArgument;
    ControlCameraReleaseFrame:
      if (State^.Owner = OpenerOf(Request)) and (Request.ControlArgument < CameraMaximumBuffers) and
         ReturnCameraBuffer(State^.Buffers, Integer(Request.ControlArgument)) then
        Result := ErrorNone
      else
        Result := ErrorInvalidArgument;
    ControlCameraGetControl, ControlCameraSetControl:
      Result := HandleControl(Camera, Request);
    ControlCameraGetStatistics:
      Result := GetStatistics(Camera, Request);
  else
    Result := ErrorUnsupported;
  end;
  ReleaseMutex(State^.Lock);
end;

{ --- Registering ------------------------------------------------------------------ }

function RegisterCamera(Camera: PCamera): Boolean;
const
  EveryoneReadWrite = $1B6; { rw-rw-rw- }
var
  Dispatch: TDispatchTable;
  State: PCameraState;
  Name: array[0..23] of Char;
  Length: Integer;
  Number: Integer;
begin
  Result := False;
  if CameraDriver = nil then
  begin
    FillMemory(@Dispatch, SizeOf(Dispatch), 0);
    Dispatch[IoFunctionOpen] := @OpenCamera;
    Dispatch[IoFunctionClose] := @CloseCamera;
    Dispatch[IoFunctionControl] := @ControlCamera;
    Dispatch[IoFunctionMap] := @MapCamera;
    CameraDriver := CreateDriver('camera', Dispatch);
    if CameraDriver = nil then
      Exit;
  end;
  State := PCameraState(AllocateZeroedKernelMemory(SizeOf(TCameraState)));
  if State = nil then
    Exit;
  InitializeMutex(State^.Lock);
  InitializeEvent(State^.FrameArrived, EventKindNotification, False);
  InitializeCameraBufferPool(State^.Buffers);
  Camera^.State := State;
  { camera0, camera1...: the first name not taken (a camera unplugged
    left /dev, so plugged in again it may get its name back). }
  Camera^.Device := nil;
  Number := 0;
  while (Camera^.Device = nil) and (Number < MaximumCameras) do
  begin
    CopyText(@Name[0], 'camera', SizeOf(Name));
    Length := TextLength(@Name[0]);
    Name[Length] := Char(Ord('0') + Number);
    Name[Length + 1] := #0;
    Camera^.Device := CreateDevice(CameraDriver, @Name[0], DeviceKindCharacter, EveryoneReadWrite, 0);
    Inc(Number);
  end;
  if Camera^.Device = nil then
  begin
    Camera^.State := nil;
    FreeKernelMemory(State);
    Exit;
  end;
  Camera^.Device^.Extension := Camera;
  Result := True;

  DebugBeginMessage;
  DebugWriteTag('camera');
  DebugWrite('/dev/');
  DebugWrite(@Name[0]);
  DebugWrite(': ');
  DebugWriteDecimal(Camera^.ModeCount);
  DebugWrite(' modes, controls 0x');
  DebugWriteHex(Camera^.Description.Controls, 4);
  DebugWrite(' (');
  DebugWrite(@Camera^.Description.Location[0]);
  DebugWriteLine(')');
  DebugEndMessage;
end;

procedure CameraWentAway(Camera: PCamera);
var
  State: PCameraState;
begin
  State := StateOf(Camera);
  if State = nil then
    Exit;
  AcquireMutex(State^.Lock);
  State^.Gone := True;
  { The driver stopped its stream itself (its device is gone). }
  if State^.Streaming then
  begin
    State^.Streaming := False;
    ResetCameraBuffers(State^.Buffers, False);
  end;
  SignalEvent(State^.FrameArrived);
  ReleaseMutex(State^.Lock);
  UnlistDevice(Camera^.Device);
  { Kept for the files still open on it: the kernel's. }
  SetKernelMemoryOwner(State, LedgerOwnerKernel);
end;

end.
