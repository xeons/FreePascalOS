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
  Audio input: recording, the part that does not depend on the hardware.

  A sound driver registers each input it has (RegisterAudioInput) with
  routines to start and stop capturing, report where the hardware is in
  the ring, and set the gain. The input gets a ring like an output's
  (AudioPeriodCount pages of 16-bit stereo at AudioInputRate) that the
  hardware fills round and round, and a device file: the first input is
  /dev/audioin.

  Every open of the device is a capture stream of its own
  (Io.CaptureStreams) with its own format and volume, so any number of
  programs record at once. The hardware captures while any stream is
  open. As it finishes each period (the driver calls
  AudioInputPeriodsElapsed), the capture thread (RunAudioCapture) hands
  the period to every stream. A read waits until its stream has
  something.

  Each output also has a monitor input (RegisterAudioMonitor:
  /dev/audiomonitor0 for /dev/audio0, then audiomonitor1, ...): no
  hardware, but fed by the mixer with every period it mixes, so what is
  played can be recorded. Like loopback capture elsewhere, it only
  delivers while the output plays. /dev/audiomonitor
  (RegisterDefaultAudioMonitor) records what /dev/audio plays: the
  mixer feeds it the periods of whichever output that is, so it follows
  the default output with no streams to move.

  There is no default input to follow: /dev/audioin is the first
  input's file, then audioin1... The order is a rule, not who
  registered first: each driver says what kind of input it registers
  (AudioInputRank*): an HD Audio codec's inputs (its jacks and the
  microphones wired to it) come first, then a digital microphone array
  on a controller of its own (AMD's ACP), then a headset's (Bluetooth),
  in their order of registration within a kind. An input that comes
  before inputs already there takes its place and moves them on by one
  (RenameDevice: their open files stay theirs), as udev names a
  machine's network cards by a rule whichever driver loaded first; so
  with the sound drivers loaded as modules in either order the codec's
  input is /dev/audioin and the ACP's /dev/audioin1.
}
unit Io.AudioInput;

{$mode objfpc}
{$pointermath on}

interface

uses
  Io.Manager,
  Io.Dma,
  Io.CaptureStreams;

const
  AudioInputRate = 48000;
  { RegisterAudioInput's Rank: the order of /dev/audioin, audioin1... }
  AudioInputRankCodec = 0;
  AudioInputRankDigitalMicrophones = 1;
  AudioInputRankHeadset = 2;

type
  TAudioInputRoutines = record
    { Starts capturing into the ring from its beginning. }
    Start: procedure(Context: Pointer);
    Stop: procedure(Context: Pointer);
    { Bytes into the ring the hardware has filled. }
    Position: function(Context: Pointer): LongWord;
    { 0-100 percent. }
    SetGain: procedure(Context: Pointer; Percent: LongWord);
  end;

  PAudioInput = ^TAudioInput;
  TAudioInput = record
    Routines: TAudioInputRoutines;
    Context: Pointer;
    { The ring (none for a monitor). }
    Periods: array[0..15] of PByte;
    PeriodsPhysical: array[0..15] of QWord;
    { What the device that fills the ring is given (as for an output's
      ring, Io.AudioOutput). }
    PeriodsDeviceAddress: array[0..15] of QWord;
    { Private to this unit. }
    Device: PDeviceObject;
    State: Pointer;
  end;

{ Creates an input with its ring and device file. With Dma (the
  attributes of the device that fills the ring) the pages are shared DMA
  memory it can reach (uncached when it does not snoop, so what it wrote
  is read without cache maintenance), as for RegisterAudioOutput. nil if
  memory is short. Under the sound registration lock
  (Io.AudioOutput.AcquireAudioRegistration), as DetachAudioInput and the
  monitors' registrations are: the inputs that move along for it are
  renamed under it. }
function RegisterAudioInput(const Routines: TAudioInputRoutines; Context: Pointer; Rank: LongWord;
  Dma: PDmaAttributes = nil): PAudioInput;
{ The input's driver stops (docs/architecture/stop-and-start.md): its
  capture stops and its ring goes, but the input and /dev/audioinN stay
  with their readers (whose reads wait). The next driver to register an
  input from the same device node (ledger owner) takes it again, and
  capture starts again if anyone still reads. }
procedure DetachAudioInput(Input: PAudioInput);
{ Creates the monitor input of output Number (/dev/audiomonitorN). }
function RegisterAudioMonitor(Number: Integer): PAudioInput;
{ Creates /dev/audiomonitor, which the mixer feeds what the default
  output plays. }
function RegisterDefaultAudioMonitor: PAudioInput;
{ For the driver, at dispatch level or below: the hardware went on. }
procedure AudioInputPeriodsElapsed(Input: PAudioInput);
{ For the mixer: Frames frames of 16-bit stereo went to the output this
  monitor belongs to. }
procedure FeedAudioMonitor(Input: PAudioInput; Samples: PSmallInt; Frames: LongWord);
{ How many hardware inputs registered (monitors are not counted). }
function AudioInputCount: Integer;
{ The capture thread: a system thread runs this once there is a hardware
  input (Io.AudioOutput.SetAudioThreadStarter); it never returns. }
procedure RunAudioCapture(Context: Pointer);

implementation

uses
  Io.PowerManagement,
  Runtime.Memory,
  Runtime.Text,
  Abi.SystemCalls,
  Memory.Layout,
  Memory.PhysicalPages,
  Memory.KernelHeap,
  Kernel.Threads,
  Kernel.Scheduler,
  Kernel.Events,
  Kernel.Mutex,
  Kernel.LedgerOwners,
  Runtime.Atomic,
  Io.AudioOutput,
  Debug.Output;

const
  { Hardware inputs and the monitors (one per output and the default's). }
  MaximumInputs = 12;
  DefaultGain = 80;
  CaptureIntervalMilliseconds = 50;

type
  PInputState = ^TInputState;
  TInputState = record
    StreamsLock: TMutex;
    Streams: PCaptureStream;
    StreamCount: Integer;
    IsMonitor: Boolean;
    IsCapturing: Boolean;
    { Periods handed to the streams since capturing started. }
    Consumed: QWord;
    Gain: LongWord;
    { The node whose driver registered it, and whether that driver
      stopped (DetachAudioInput) and how its ring was taken. }
    Owner: TLedgerOwner;
    Detached: Boolean;
    RingIsDma: Boolean;
    { A hardware input's AudioInputRank*. }
    Rank: LongWord;
  end;

var
  InputDriver: PDriverObject;
  Inputs: array[0..MaximumInputs - 1] of PAudioInput;
  { How many of Inputs are there (InputCount) and how many are hardware
    inputs (HardwareInputCount): the capture thread, suspend and resume
    read them without the registration lock, so they
    are stored with release once the entry and its records are written,
    and read with acquire (Linux's smp_store_release /
    smp_load_acquire). }
  PublishedInputCount: PtrUInt;
  PublishedHardwareInputCount: PtrUInt;
  { The hardware inputs in their files' order: HardwareInputs[N] is
    audioinN (audioin for 0). }
  HardwareInputs: array[0..MaximumInputs - 1] of PAudioInput;
  CaptureWake: TEvent;
  CaptureSuspended: Boolean;

function InputCount: Integer;
begin
  Result := Integer(AtomicLoad(PublishedInputCount));
end;

function HardwareInputCount: Integer;
begin
  Result := Integer(AtomicLoad(PublishedHardwareInputCount));
end;

function StateOf(Input: PAudioInput): PInputState;
begin
  Result := PInputState(Input^.State);
end;

{ --- Handing out what was captured ------------------------------------- }

{ Gives Frames frames to every stream. Caller holds the streams lock. }
procedure FeedStreamsLocked(State: PInputState; Samples: PSmallInt; Frames: LongWord);
var
  Stream: PCaptureStream;
begin
  Stream := State^.Streams;
  while Stream <> nil do
  begin
    FeedCaptureStream(Stream, Samples, Frames);
    Stream := Stream^.Next;
  end;
end;

procedure FeedAudioMonitor(Input: PAudioInput; Samples: PSmallInt; Frames: LongWord);
var
  State: PInputState;
begin
  State := StateOf(Input);
  if State^.StreamCount = 0 then
    Exit;
  AcquireMutex(State^.StreamsLock);
  FeedStreamsLocked(State, Samples, Frames);
  ReleaseMutex(State^.StreamsLock);
end;

procedure AudioInputPeriodsElapsed(Input: PAudioInput);
begin
  SignalEvent(CaptureWake);
end;

{ Hands every period the hardware has finished to the streams. }
procedure ServiceInput(Input: PAudioInput);
var
  State: PInputState;
  Filling: QWord;
begin
  State := StateOf(Input);
  AcquireMutex(State^.StreamsLock);
  if State^.IsCapturing and not State^.Detached then
  begin
    Filling := (Input^.Routines.Position(Input^.Context) div AudioPeriodBytes) mod AudioPeriodCount;
    while (State^.Consumed mod AudioPeriodCount) <> Filling do
    begin
      FeedStreamsLocked(State, PSmallInt(Input^.Periods[State^.Consumed mod AudioPeriodCount]),
        AudioPeriodFrames);
      Inc(State^.Consumed);
    end;
  end;
  ReleaseMutex(State^.StreamsLock);
end;

procedure RunAudioCapture(Context: Pointer);
var
  Index: Integer;
begin
  while True do
  begin
    WaitForEventWithOptions(CaptureWake, CaptureIntervalMilliseconds, False);
    if not CaptureSuspended then
      for Index := 0 to InputCount - 1 do
        if not StateOf(Inputs[Index])^.IsMonitor then
          ServiceInput(Inputs[Index]);
  end;
end;

{ --- Suspend to RAM ------------------------------------------------------- }

{ Capturing hardware stops (and starts again on resume, from the start
  of its ring, if a reader is still there). }
procedure SuspendInputs(Context: Pointer);
var
  Index: Integer;
  State: PInputState;
begin
  CaptureSuspended := True;
  for Index := 0 to InputCount - 1 do
  begin
    State := StateOf(Inputs[Index]);
    AcquireMutex(State^.StreamsLock);
    if State^.IsCapturing and not State^.Detached then
      Inputs[Index]^.Routines.Stop(Inputs[Index]^.Context);
    ReleaseMutex(State^.StreamsLock);
  end;
end;

procedure ResumeInputs(Context: Pointer);
var
  Index: Integer;
  State: PInputState;
begin
  for Index := 0 to InputCount - 1 do
  begin
    State := StateOf(Inputs[Index]);
    if State^.IsMonitor or State^.Detached then
      Continue;
    AcquireMutex(State^.StreamsLock);
    if Assigned(Inputs[Index]^.Routines.SetGain) then
      Inputs[Index]^.Routines.SetGain(Inputs[Index]^.Context, State^.Gain);
    if State^.IsCapturing then
    begin
      State^.Consumed := 0;
      Inputs[Index]^.Routines.Start(Inputs[Index]^.Context);
    end;
    ReleaseMutex(State^.StreamsLock);
  end;
  CaptureSuspended := False;
end;

function AudioInputCount: Integer;
begin
  Result := HardwareInputCount;
end;

{ --- The device file --------------------------------------------------------- }

function InputOfDevice(Device: PDeviceObject): PAudioInput;
begin
  Result := PAudioInput(Device^.Extension);
end;

function StreamOf(var Request: TIoRequest): PCaptureStream;
begin
  Result := PCaptureStream(Request.OpenFile^.Context);
end;

function OpenInputDevice(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Input: PAudioInput;
  State: PInputState;
  Stream: PCaptureStream;
begin
  { /dev/audioinN is found once CreateDevice listed it, before its
    registration gave it its input (and let go of this lock). }
  AcquireAudioRegistration;
  Input := InputOfDevice(Device);
  ReleaseAudioRegistration;
  State := StateOf(Input);
  Stream := CreateCaptureStream(AudioInputRate);
  if Stream = nil then
    Exit(ErrorOutOfMemory);
  AcquireMutex(State^.StreamsLock);
  Stream^.Next := State^.Streams;
  State^.Streams := Stream;
  Inc(State^.StreamCount);
  { The first reader starts the hardware. }
  if not State^.IsMonitor and not State^.IsCapturing then
  begin
    State^.Consumed := 0;
    State^.IsCapturing := True;
    if not State^.Detached then
      Input^.Routines.Start(Input^.Context);
  end;
  ReleaseMutex(State^.StreamsLock);
  Request.OpenFile^.Context := Stream;
  Result := ErrorNone;
end;

function CloseInputDevice(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Input: PAudioInput;
  State: PInputState;
  Stream: PCaptureStream;
  Link: ^PCaptureStream;
begin
  Input := InputOfDevice(Device);
  State := StateOf(Input);
  Stream := StreamOf(Request);
  Result := ErrorNone;
  if Stream = nil then
    Exit;
  AcquireMutex(State^.StreamsLock);
  Link := @State^.Streams;
  while (Link^ <> nil) and (Link^ <> Stream) do
    Link := @Link^^.Next;
  if Link^ = Stream then
  begin
    Link^ := Stream^.Next;
    Dec(State^.StreamCount);
  end;
  { The last reader stops it. }
  if (State^.StreamCount = 0) and State^.IsCapturing then
  begin
    State^.IsCapturing := False;
    if not State^.Detached then
      Input^.Routines.Stop(Input^.Context);
  end;
  ReleaseMutex(State^.StreamsLock);
  DestroyCaptureStream(Stream);
  Request.OpenFile^.Context := nil;
end;

function ReadInputDevice(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Stream: PCaptureStream;
  Taken: QWord;
begin
  Stream := StreamOf(Request);
  Result := ErrorNone;
  Request.Information := 0;
  if Request.Length < Stream^.BytesPerFrame then
    Exit(ErrorInvalidArgument);
  repeat
    ResetEvent(Stream^.DataArrived);
    Taken := TakeCapturedData(Stream, PByte(Request.Buffer), Request.Length);
    if Taken > 0 then
      Break;
    if WaitForEventWithOptions(Stream^.DataArrived, InfiniteTimeout, True) = WaitAlerted then
      Exit(ErrorInterrupted);
  until False;
  Request.Information := Int64(Taken);
end;

function ControlInputDevice(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Input: PAudioInput;
  State: PInputState;
  Stream: PCaptureStream;
  Argument: QWord;
begin
  Input := InputOfDevice(Device);
  State := StateOf(Input);
  Stream := StreamOf(Request);
  Argument := Request.ControlArgument;
  Result := ErrorNone;
  case Request.ControlCode of
    ControlAudioGetFormat:
      Request.Information := (Int64(Stream^.Rate) shl 16) or (Int64(Stream^.Channels) shl 8) or Stream^.Kind;
    ControlAudioSetFormat:
      if not SetCaptureFormat(Stream, LongWord(Argument shr 16), LongWord((Argument shr 8) and $FF),
        LongWord(Argument and $FF)) then
        Result := ErrorInvalidArgument;
    ControlAudioGetVolume:
      Request.Information := Stream^.Volume;
    ControlAudioSetVolume:
      if Argument > 100 then
        Result := ErrorInvalidArgument
      else
        SetCaptureVolume(Stream, LongWord(Argument));
    ControlAudioGetMasterVolume:
      Request.Information := State^.Gain;
    ControlAudioSetMasterVolume:
      if Argument > 100 then
        Result := ErrorInvalidArgument
      else
      begin
        State^.Gain := LongWord(Argument);
        if Assigned(Input^.Routines.SetGain) and not State^.Detached then
          Input^.Routines.SetGain(Input^.Context, State^.Gain);
      end;
    ControlAudioGetQueued:
      Request.Information := CapturedBytes(Stream);
    ControlAudioGetDropped:
      Request.Information := Int64(Stream^.FramesDropped);
  else
    Result := ErrorInvalidArgument;
  end;
end;

{ --- Registering ------------------------------------------------------------------ }

{ Makes Name: Base, then Base followed by Number if it is not 0. }
procedure NumberedName(Name: PChar; Capacity: Integer; Base: PChar; Number: Integer);
var
  Length: Integer;
begin
  CopyText(Name, Base, Capacity);
  if Number = 0 then
    Exit;
  Length := TextLength(Name);
  Name[Length] := Char(Ord('0') + Number);
  Name[Length + 1] := #0;
end;

function CreateInput(Name: PChar; IsMonitor: Boolean): PAudioInput;
const
  EveryoneReadWrite = $1B6; { rw-rw-rw- }
var
  Dispatch: TDispatchTable;
  State: PInputState;
  PreviousOwner: TLedgerOwner;
begin
  Result := nil;
  if InputCount = MaximumInputs then
    Exit;
  if InputDriver = nil then
  begin
    FillMemory(@Dispatch, SizeOf(Dispatch), 0);
    Dispatch[IoFunctionOpen] := @OpenInputDevice;
    Dispatch[IoFunctionClose] := @CloseInputDevice;
    Dispatch[IoFunctionRead] := @ReadInputDevice;
    Dispatch[IoFunctionControl] := @ControlInputDevice;
    InputDriver := CreateDriver('audioin', Dispatch);
    InitializeEvent(CaptureWake, EventKindSynchronization, False);
  end;
  { The records and the device file are the system's (they stay across
    a driver's stop); the ring is the driver's node's. }
  PreviousOwner := EnterLedgerOwner(LedgerOwnerKernel);
  State := PInputState(AllocateZeroedKernelMemory(SizeOf(TInputState)));
  Result := PAudioInput(AllocateZeroedKernelMemory(SizeOf(TAudioInput)));
  if (State = nil) or (Result = nil) then
  begin
    LeaveLedgerOwner(PreviousOwner);
    Exit(nil);
  end;
  InitializeMutex(State^.StreamsLock);
  State^.IsMonitor := IsMonitor;
  State^.Gain := DefaultGain;
  Result^.State := State;
  Result^.Device := CreateDevice(InputDriver, Name, DeviceKindCharacter, EveryoneReadWrite, 0);
  LeaveLedgerOwner(PreviousOwner);
  if Result^.Device = nil then
    Exit(nil);
  State^.Owner := CurrentLedgerOwner;
  Result^.Device^.Extension := Result;
  Inputs[InputCount] := Result;
  { Last: whoever reads the count then sees the entry and its records. }
  AtomicStore(PublishedInputCount, PtrUInt(InputCount + 1));
end;

procedure DoNothing(Context: Pointer);
begin
end;

function NoPosition(Context: Pointer): LongWord;
begin
  Result := 0;
end;

procedure DetachAudioInputLocked(Input: PAudioInput);
var
  State: PInputState;
  Index: Integer;
begin
  State := StateOf(Input);
  AcquireMutex(State^.StreamsLock);
  if State^.Detached then
  begin
    ReleaseMutex(State^.StreamsLock);
    Exit;
  end;
  if State^.IsCapturing then
    Input^.Routines.Stop(Input^.Context);
  State^.Detached := True;
  Input^.Routines.Start := @DoNothing;
  Input^.Routines.Stop := @DoNothing;
  Input^.Routines.Position := @NoPosition;
  Input^.Routines.SetGain := nil;
  Input^.Context := nil;
  for Index := 0 to AudioPeriodCount - 1 do
  begin
    if Input^.Periods[Index] <> nil then
      FreeAudioPeriod(State^.RingIsDma, Input^.Periods[Index], Input^.PeriodsPhysical[Index],
        Input^.PeriodsDeviceAddress[Index]);
    Input^.Periods[Index] := nil;
    Input^.PeriodsPhysical[Index] := 0;
    Input^.PeriodsDeviceAddress[Index] := 0;
  end;
  ReleaseMutex(State^.StreamsLock);
end;

procedure DetachAudioInput(Input: PAudioInput);
begin
  if Input = nil then
    Exit;
  AcquireAudioRegistration;
  DetachAudioInputLocked(Input);
  ReleaseAudioRegistration;
end;

{ An input a driver of the current owner's node had before it stopped. }
function DetachedInputOfCurrentOwner: PAudioInput;
var
  Index: Integer;
  Owner: TLedgerOwner;
begin
  Result := nil;
  Owner := CurrentLedgerOwner;
  if Owner = LedgerOwnerKernel then
    Exit;
  for Index := 0 to InputCount - 1 do
    if StateOf(Inputs[Index])^.Detached and (StateOf(Inputs[Index])^.Owner = Owner) then
      Exit(Inputs[Index]);
end;

{ The place of an input of Rank: after every input of its rank or
  before it. }
function PlaceForRank(Rank: LongWord): Integer;
begin
  Result := 0;
  while (Result < HardwareInputCount) and (StateOf(HardwareInputs[Result])^.Rank <= Rank) do
    Inc(Result);
end;

function NameInput(Position, Number: Integer): Boolean;
var
  Name: array[0..23] of Char;
  OldName: array[0..23] of Char;
begin
  NumberedName(@Name[0], SizeOf(Name), 'audioin', Number);
  CopyText(@OldName[0], @HardwareInputs[Position]^.Device^.Name[0], SizeOf(OldName));
  if TextIsEqual(@OldName[0], @Name[0]) then
    Exit(True);
  Result := RenameDevice(HardwareInputs[Position]^.Device, @Name[0]);
  if not Result then
    Exit;
  DebugBeginMessage;
  DebugWrite('[sound] /dev/');
  DebugWrite(@OldName[0]);
  DebugWrite(' is /dev/');
  DebugWrite(@Name[0]);
  DebugWriteLine(' now (an input of a kind before it registered)');
  DebugEndMessage;
end;

{ The hardware inputs from Place on given their own numbers again
  (lowest first: each one's name was freed by the one before). }
procedure MoveInputsBack(Place: Integer);
var
  Position: LongInt;
begin
  for Position := Place to HardwareInputCount - 1 do
    NameInput(Position, Position);
end;

{ The hardware inputs from Place on go to the next number, the last
  first so that each name is free when it is taken. False if a name was
  taken: they are given their own numbers back. }
function MoveInputsOn(Place: Integer): Boolean;
var
  Position: LongInt;
begin
  Result := True;
  for Position := HardwareInputCount - 1 downto Place do
    if not NameInput(Position, Position + 1) then
    begin
      Result := False;
      Break;
    end;
  if not Result then
    MoveInputsBack(Place);
end;

{ The ring's pages RegisterAudioInput took for an input it could not
  make. }
procedure FreeUnusedPeriods(Dma: PDmaAttributes; Count: Integer; const Pages: array of PByte;
  const Physical, DeviceAddresses: array of QWord);
var
  Index: Integer;
begin
  for Index := 0 to Count - 1 do
    FreeAudioPeriod(Dma <> nil, Pages[Index], Physical[Index], DeviceAddresses[Index]);
end;

function RegisterAudioInputLocked(const Routines: TAudioInputRoutines; Context: Pointer; Rank: LongWord;
  Dma: PDmaAttributes): PAudioInput;
var
  Name: array[0..23] of Char;
  Index: Integer;
  Place: Integer;
  Pages: array[0..AudioPeriodCount - 1] of PByte;
  Physical: array[0..AudioPeriodCount - 1] of QWord;
  DeviceAddresses: array[0..AudioPeriodCount - 1] of QWord;
  State: PInputState;
  PreviousOwner: TLedgerOwner;
begin
  Result := nil;
  for Index := 0 to AudioPeriodCount - 1 do
    if not AllocateAudioPeriod(Dma, Pages[Index], Physical[Index], DeviceAddresses[Index]) then
    begin
      FreeUnusedPeriods(Dma, Index, Pages, Physical, DeviceAddresses);
      Exit;
    end;
  Result := DetachedInputOfCurrentOwner;
  if Result <> nil then
  begin
    { Back with its driver: the new ring, and capture again if read. }
    State := StateOf(Result);
    AcquireMutex(State^.StreamsLock);
    for Index := 0 to AudioPeriodCount - 1 do
    begin
      Result^.PeriodsPhysical[Index] := Physical[Index];
      Result^.PeriodsDeviceAddress[Index] := DeviceAddresses[Index];
      Result^.Periods[Index] := Pages[Index];
    end;
    State^.RingIsDma := Dma <> nil;
    Result^.Routines := Routines;
    Result^.Context := Context;
    State^.Detached := False;
    if Assigned(Routines.SetGain) then
      Routines.SetGain(Context, State^.Gain);
    if State^.IsCapturing then
    begin
      State^.Consumed := 0;
      Routines.Start(Context);
    end;
    ReleaseMutex(State^.StreamsLock);
    Exit;
  end;
  if HardwareInputCount = MaximumInputs then
  begin
    FreeUnusedPeriods(Dma, AudioPeriodCount, Pages, Physical, DeviceAddresses);
    Exit(nil);
  end;
  Place := PlaceForRank(Rank);
  if not MoveInputsOn(Place) then
  begin
    FreeUnusedPeriods(Dma, AudioPeriodCount, Pages, Physical, DeviceAddresses);
    Exit(nil);
  end;
  NumberedName(@Name[0], SizeOf(Name), 'audioin', Place);
  Result := CreateInput(@Name[0], False);
  if Result = nil then
  begin
    MoveInputsBack(Place);
    FreeUnusedPeriods(Dma, AudioPeriodCount, Pages, Physical, DeviceAddresses);
    Exit;
  end;
  for Index := HardwareInputCount downto Place + 1 do
    HardwareInputs[Index] := HardwareInputs[Index - 1];
  HardwareInputs[Place] := Result;
  StateOf(Result)^.Rank := Rank;
  StateOf(Result)^.RingIsDma := Dma <> nil;
  for Index := 0 to AudioPeriodCount - 1 do
  begin
    Result^.PeriodsPhysical[Index] := Physical[Index];
    Result^.PeriodsDeviceAddress[Index] := DeviceAddresses[Index];
    Result^.Periods[Index] := Pages[Index];
  end;
  Result^.Routines := Routines;
  Result^.Context := Context;
  if Assigned(Routines.SetGain) then
    Routines.SetGain(Context, DefaultGain);
  if HardwareInputCount = 0 then
  begin
    { The system's (a driver's stop does not take it away). }
    PreviousOwner := EnterLedgerOwner(LedgerOwnerKernel);
    RegisterPowerHandler('audio inputs', PowerStageServices, @SuspendInputs, @ResumeInputs, nil);
    LeaveLedgerOwner(PreviousOwner);
  end;
  AtomicStore(PublishedHardwareInputCount, PtrUInt(HardwareInputCount + 1));
  AskForAudioThread(AudioThreadCapture);
end;

{ Two at once (a headset's from Bluetooth's thread, a codec's from a
  driver's start) would take the same place and move the same names. }
function RegisterAudioInput(const Routines: TAudioInputRoutines; Context: Pointer; Rank: LongWord;
  Dma: PDmaAttributes): PAudioInput;
begin
  AcquireAudioRegistration;
  Result := RegisterAudioInputLocked(Routines, Context, Rank, Dma);
  ReleaseAudioRegistration;
end;

function RegisterAudioMonitor(Number: Integer): PAudioInput;
var
  Name: array[0..23] of Char;
begin
  { audiomonitor0, 1, ... (an output's number is under ten). }
  CopyText(@Name[0], 'audiomonitor', SizeOf(Name));
  Name[12] := Char(Ord('0') + Number);
  Name[13] := #0;
  AcquireAudioRegistration;
  Result := CreateInput(@Name[0], True);
  ReleaseAudioRegistration;
end;

function RegisterDefaultAudioMonitor: PAudioInput;
begin
  AcquireAudioRegistration;
  Result := CreateInput('audiomonitor', True);
  ReleaseAudioRegistration;
end;

end.
