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
  Atomic commits (docs/Graphics.md, "Atomic state and commits"): every
  change of the modesetting state - atomic ioctls, the legacy ones
  carried out as commits, the kernel's display emulation - goes through
  here.

  A commit starts as a copy of the device's state (BeginKmsCommit), is
  changed (its Changed marks say what), then CommitKms checks it (the
  core's rules, Graphics.KmsChecks, then the driver's AtomicCheck),
  stops there for TEST_ONLY, or has the driver carry it out. The new
  state becomes the device's at once; on each CRTC it touches it shows
  at the next vblank, when its flip events are queued, its out-fence
  signals and, on the device's commit thread, what it replaced is let
  go (framebuffers, mode blobs). A blocking commit waits for that; a
  NONBLOCK one returns at once, and another commit on one of its CRTCs
  before then is refused with ErrorBusy.

  The device's Lock is held around BeginKmsCommit and CommitKms.
}
unit Graphics.KmsAtomic;

{$mode objfpc}

interface

uses
  Graphics.KmsState,
  Graphics.Types;

const
  { A commit flag of the kernel's own: the commit counts as shown at
    once, without waiting for a vblank or for commits in flight - cursor
    updates (Linux's legacy cursor path), which do not tear. }
  KmsCommitImmediate = LongWord($80000000);

{ The commit thread of a device (letting go of replaced states). }
procedure StartKmsCommits(Device: PGraphicsDevice);
{ Ends it, once what it has to let go of is gone; False if it did not
  end within Milliseconds. Passive level. }
function StopKmsCommits(Device: PGraphicsDevice; Milliseconds: QWord): Boolean;
{ A commit starting from the device's state, for File (nil: the
  kernel's); nil if memory is short. }
function BeginKmsCommit(Device: PGraphicsDevice; File_: PGraphicsFile): PKmsCommit;
{ Drops a commit that was not committed. }
procedure AbandonKmsCommit(Device: PGraphicsDevice; Commit: PKmsCommit);
{ Checks and carries out Commit with Flags (DrmModeAtomic*,
  DrmModePageFlipEvent: an event for each CRTC it touches, with
  UserData). Always consumes the commit. ErrorNone or an Abi error. }
function CommitKms(Device: PGraphicsDevice; Commit: PKmsCommit; Flags: LongWord; UserData: QWord): LongInt;
{ A display on holds the device (runtime power): held while a CRTC of
  its state is active, let go of when none is or Stopping (its driver
  stops). Passive level. }
procedure NoteKmsDisplaysLit(Device: PGraphicsDevice; Stopping: Boolean);
{ Waits until no commit of File_ is still to show (it is closing). }
procedure WaitForFileCommits(Device: PGraphicsDevice; File_: PGraphicsFile);
{ Which CRTCs a commit touches (as bits): those it changed and those of
  the planes and connectors it changed, before and after. }
function TouchedCrtcs(Device: PGraphicsDevice; Commit: PKmsCommit): LongWord;

implementation

uses
  Runtime.Atomic,
  Abi.SystemCalls,
  Abi.Graphics,
  Io.RuntimePower,
  Runtime.Memory,
  Kernel.PriorityLevel,
  Kernel.SpinLock,
  Kernel.Mutex,
  Kernel.Events,
  Kernel.Threads,
  Kernel.Clock,
  Memory.KernelHeap,
  Processes.Thread,
  Debug.Output,
  Kernel.LedgerOwners,
  Io.Requester,
  Graphics.Fences,
  Graphics.Events,
  Graphics.Sharing,
  Graphics.KmsChecks,
  Graphics.KmsObjects,
  Graphics.KmsProperties,
  Graphics.KmsVblank;

const
  { How long a blocking commit waits to show, and in-fences to signal. }
  CommitWaitMilliseconds = 1000;
  InFenceWaitNanoseconds = QWord(2000000000);

procedure DereferenceCommit(Commit: PKmsCommit);
begin
  if AtomicDecrement(Commit^.References) = 0 then
  begin
    DereferenceFence(Commit^.OutFence);
    FreeKernelMemory(Commit);
  end;
end;

{ --- The commit thread ---------------------------------------------------------- }

procedure RunCommitThread(Context: Pointer);
var
  Device: PGraphicsDevice;
  PreviousLevel: TPriorityLevel;
  Finished: PKmsCommit;
  Commit: PKmsCommit;
begin
  Device := PGraphicsDevice(Context);
  while True do
  begin
    { Told to end once nothing is left to let go of. }
    if Device^.CommitsStopping and (Device^.FinishedCommits = nil) then
      Break;
    WaitForEvent(Device^.CommitWork);
    PreviousLevel := AcquireSpinLock(Device^.VblankLock);
    Finished := Device^.FinishedCommits;
    Device^.FinishedCommits := nil;
    ReleaseSpinLock(Device^.VblankLock, PreviousLevel);
    while Finished <> nil do
    begin
      Commit := Finished;
      Finished := Commit^.Next;
      AcquireMutex(Device^.Lock);
      ReleaseStateReferences(Device, Commit^.Previous);
      ReleaseMutex(Device^.Lock);
      DereferenceCommit(Commit);
    end;
  end;
  { The thread was the driver's (its node's ledger): it ends as the kernel's. }
  EnterLedgerOwner(LedgerOwnerKernel);
  SignalEvent(Device^.CommitThreadEnded);
end;


{ --- Showing ------------------------------------------------------------------------ }

{ A commit has shown on every CRTC it touched (dispatch level,
  VblankLock held): its events, its out-fence, and the rest for the
  commit thread. }
procedure CommitShown(Device: PGraphicsDevice; Commit: PKmsCommit);
var
  Index: LongInt;
begin
  for Index := 0 to Device^.Kms.Description.CrtcCount - 1 do
  begin
    if Device^.Kms.Crtcs[Index].CommitInFlight = Commit then
      Device^.Kms.Crtcs[Index].CommitInFlight := nil;
    if Commit^.Events[Index] <> nil then
    begin
      FillVblankEvent(Commit^.Events[Index], DrmEventFlipComplete, Commit^.State.Crtcs[Index].EventUserData,
        Device^.Kms.Crtcs[Index].Vblank.Time, LongWord(Device^.Kms.Crtcs[Index].Vblank.Count),
        Device^.Kms.Crtcs[Index].Header.Id);
      QueueGraphicsEvent(Commit^.File_, Commit^.Events[Index]);
      Commit^.Events[Index] := nil;
    end;
  end;
  if Commit^.OutFence <> nil then
    SignalFence(Commit^.OutFence, 0);
  Commit^.DoneSignaled := True;
  SignalEvent(Commit^.Done);
  Commit^.Next := Device^.FinishedCommits;
  Device^.FinishedCommits := Commit;
  SignalEvent(Device^.CommitWork);
end;

procedure StartKmsCommits(Device: PGraphicsDevice);
begin
  InitializeEvent(Device^.CommitWork, EventKindSynchronization, False);
  InitializeEvent(Device^.CommitThreadEnded, EventKindNotification, False);
  Device^.CommitsStopping := False;
  InitializeDeviceVblanks(Device, @CommitShown);
  CreateSystemThread(@RunCommitThread, Device, DefaultThreadPriority + 2, 'GraphicsCommits', False);
end;

function StopKmsCommits(Device: PGraphicsDevice; Milliseconds: QWord): Boolean;
begin
  Device^.CommitsStopping := True;
  SignalEvent(Device^.CommitWork);
  Result := WaitForEventWithOptions(Device^.CommitThreadEnded, Milliseconds, False) = WaitSignaled;
end;

{ --- Beginning ------------------------------------------------------------------------ }

function BeginKmsCommit(Device: PGraphicsDevice; File_: PGraphicsFile): PKmsCommit;
begin
  Result := PKmsCommit(AllocateZeroedKernelMemory(SizeOf(TKmsCommit)));
  if Result = nil then
    Exit;
  Result^.Device := Device;
  Result^.File_ := File_;
  Result^.References := 1;
  InitializeEvent(Result^.Done, EventKindNotification, False);
  Result^.State := Device^.Kms.State;
  ForgetKmsCommitRequests(Result^.State);
  HoldStateReferences(Result^.State);
end;

procedure FreeCommitEvents(Commit: PKmsCommit);
var
  Index: LongInt;
begin
  for Index := 0 to MaximumKmsCrtcs - 1 do
    if Commit^.Events[Index] <> nil then
    begin
      ReleaseEventSpace(Commit^.File_, SizeOf(TDrmEventVblank));
      FreeGraphicsEvent(Commit^.Events[Index]);
      Commit^.Events[Index] := nil;
    end;
end;

procedure AbandonKmsCommit(Device: PGraphicsDevice; Commit: PKmsCommit);
begin
  ReleaseStateReferences(Device, Commit^.State);
  FreeCommitEvents(Commit);
  DereferenceCommit(Commit);
end;

function TouchedCrtcs(Device: PGraphicsDevice; Commit: PKmsCommit): LongWord;

  procedure Touch(Crtc: LongInt);
  begin
    if Crtc <> NoKmsCrtc then
      Result := Result or (LongWord(1) shl Crtc);
  end;

var
  Index: LongInt;
begin
  Result := 0;
  for Index := 0 to Device^.Kms.Description.CrtcCount - 1 do
    if Commit^.State.Crtcs[Index].Changed then
      Touch(Index);
  for Index := 0 to Device^.Kms.Description.PlaneCount - 1 do
    if Commit^.State.Planes[Index].Changed then
    begin
      Touch(Commit^.State.Planes[Index].Crtc);
      Touch(Device^.Kms.State.Planes[Index].Crtc);
    end;
  for Index := 0 to Device^.Kms.Description.ConnectorCount - 1 do
    if Commit^.State.Connectors[Index].Changed then
    begin
      Touch(Commit^.State.Connectors[Index].Crtc);
      Touch(Device^.Kms.State.Connectors[Index].Crtc);
    end;
end;

{ --- Committing ---------------------------------------------------------------------- }

procedure LogRefusal(Device: PGraphicsDevice; const Outcome: TKmsCheckResult);
begin
  DebugBeginMessage;
  DebugWriteTag('graphics');
  DebugWrite(@Device^.Name[0]);
  DebugWrite(': commit refused: ');
  DebugWriteLine(KmsProblemText(Outcome.Problem));
  DebugEndMessage;
end;

{ Waits for the commits in flight on the commit's CRTCs (ErrorBusy for a
  NONBLOCK commit). The device's Lock is let go while waiting. }
function WaitForCrtcs(Device: PGraphicsDevice; Commit: PKmsCommit; NonBlocking: Boolean): LongInt;
var
  Index: LongInt;
  InFlight: PKmsCommit;
  PreviousLevel: TPriorityLevel;
begin
  for Index := 0 to Device^.Kms.Description.CrtcCount - 1 do
  begin
    if (Commit^.Crtcs and (LongWord(1) shl Index)) = 0 then
      Continue;
    PreviousLevel := AcquireSpinLock(Device^.VblankLock);
    InFlight := Device^.Kms.Crtcs[Index].CommitInFlight;
    if InFlight <> nil then
      AtomicIncrement(InFlight^.References);
    ReleaseSpinLock(Device^.VblankLock, PreviousLevel);
    if InFlight = nil then
      Continue;
    if NonBlocking then
    begin
      DereferenceCommit(InFlight);
      Exit(ErrorBusy);
    end;
    ReleaseMutex(Device^.Lock);
    WaitForEventWithOptions(InFlight^.Done, CommitWaitMilliseconds, False);
    AcquireMutex(Device^.Lock);
    DereferenceCommit(InFlight);
  end;
  Result := ErrorNone;
end;

{ The flip events asked for: room promised and records made. }
function PrepareEvents(Commit: PKmsCommit; UserData: QWord): LongInt;
var
  Index: LongInt;
begin
  Result := ErrorNone;
  if Commit^.File_ = nil then
    Exit;
  for Index := 0 to MaximumKmsCrtcs - 1 do
  begin
    if (Commit^.Crtcs and (LongWord(1) shl Index)) = 0 then
      Continue;
    if not ReserveEventSpace(Commit^.File_, SizeOf(TDrmEventVblank)) then
      Exit(ErrorOutOfMemory);
    Commit^.Events[Index] := NewGraphicsEvent;
    if Commit^.Events[Index] = nil then
    begin
      ReleaseEventSpace(Commit^.File_, SizeOf(TDrmEventVblank));
      Exit(ErrorOutOfMemory);
    end;
    Commit^.State.Crtcs[Index].EventRequested := True;
    Commit^.State.Crtcs[Index].EventUserData := UserData;
  end;
end;

{ OUT_FENCE_PTR: a sync file for the commit's fence, its handle written
  where the program asked. }
function PrepareOutFences(Device: PGraphicsDevice; Commit: PKmsCommit): LongInt;
var
  Index: LongInt;
  Handle: Int64;
  Value: LongInt;
begin
  Result := ErrorNone;
  for Index := 0 to Device^.Kms.Description.CrtcCount - 1 do
  begin
    if Commit^.State.Crtcs[Index].OutFenceAddress = 0 then
      Continue;
    if Commit^.OutFence = nil then
    begin
      Inc(Device^.CommitFenceSequence);
      Commit^.OutFence := CreateFence(Device^.CommitFenceContext, Device^.CommitFenceSequence, nil);
      if Commit^.OutFence = nil then
        Exit(ErrorOutOfMemory);
    end;
    Handle := ShareFence(Commit^.OutFence);
    if Handle < 0 then
      Exit(LongInt(-Handle));
    Value := LongInt(Handle);
    Result := CopyToRequester(Commit^.State.Crtcs[Index].OutFenceAddress, @Value, SizeOf(Value));
    if Result <> ErrorNone then
      Exit;
  end;
end;

function WaitForInFences(Device: PGraphicsDevice; Commit: PKmsCommit): LongInt;
var
  Index: LongInt;
  Fence: PGraphicsFence;
begin
  Result := ErrorNone;
  for Index := 0 to Device^.Kms.Description.PlaneCount - 1 do
  begin
    Fence := PGraphicsFence(Commit^.State.Planes[Index].InFence);
    if Fence = nil then
      Continue;
    ReleaseMutex(Device^.Lock);
    Result := WaitForFence(Fence, ClockNanoseconds + InFenceWaitNanoseconds, True);
    AcquireMutex(Device^.Lock);
    if Result <> ErrorNone then
      Exit;
  end;
end;

function CommitKms(Device: PGraphicsDevice; Commit: PKmsCommit; Flags: LongWord; UserData: QWord): LongInt;
var
  Outcome: TKmsCheckResult;
  Index: LongInt;
  PreviousLevel: TPriorityLevel;
  Pending: LongWord;
begin
  Commit^.Flags := Flags;
  Commit^.Crtcs := TouchedCrtcs(Device, Commit);
  if not CheckKmsState(Device^.Kms.Description, Device^.Kms.State, Commit^.State,
     (Flags and DrmModeAtomicAllowModeset) <> 0, Outcome) then
  begin
    LogRefusal(Device, Outcome);
    AbandonKmsCommit(Device, Commit);
    Exit(ErrorInvalidArgument);
  end;
  Result := ErrorNone;
  if Assigned(Device^.Operations^.AtomicCheck) then
    Result := Device^.Operations^.AtomicCheck(Device, Commit);
  if (Result <> ErrorNone) or ((Flags and DrmModeAtomicTestOnly) <> 0) then
  begin
    AbandonKmsCommit(Device, Commit);
    Exit;
  end;
  Result := ErrorNone;
  if (Flags and KmsCommitImmediate) = 0 then
    Result := WaitForCrtcs(Device, Commit, (Flags and DrmModeAtomicNonblock) <> 0);
  if (Result = ErrorNone) and ((Flags and DrmModePageFlipEvent) <> 0) then
    Result := PrepareEvents(Commit, UserData);
  if Result = ErrorNone then
    Result := PrepareOutFences(Device, Commit);
  if Result = ErrorNone then
    Result := WaitForInFences(Device, Commit);
  if (Result = ErrorNone) and Device^.Suspended then
    Result := ErrorBusy;
  if Result = ErrorNone then
  begin
    Commit^.Previous := Device^.Kms.State;
    Result := Device^.Operations^.AtomicCommit(Device, Commit);
  end;
  if Result <> ErrorNone then
  begin
    AbandonKmsCommit(Device, Commit);
    Exit;
  end;
  { The device's state is the commit's now (with its references); what
    belonged to this commit alone (damage, in-fences) goes. The old one
    is let go once the commit shows. }
  Device^.Kms.State := Commit^.State;
  NoteKmsDisplaysLit(Device, False);
  for Index := 0 to MaximumKmsPlanes - 1 do
  begin
    DereferenceKmsBlob(Device, PKmsBlob(Device^.Kms.State.Planes[Index].DamageBlobObject));
    DereferenceFence(PGraphicsFence(Device^.Kms.State.Planes[Index].InFence));
  end;
  ForgetKmsCommitRequests(Device^.Kms.State);
  for Index := 0 to Device^.Kms.Description.CrtcCount - 1 do
    if (Commit^.Crtcs and (LongWord(1) shl Index)) <> 0 then
      SetVblankRate(Device, Index, ModeRefreshMillihertz(Device^.Kms.State.Crtcs[Index].Mode));
  { One reference for the pipeline, one for a blocking wait here. }
  AtomicIncrement(Commit^.References);
  PreviousLevel := AcquireSpinLock(Device^.VblankLock);
  Pending := 0;
  if (Flags and KmsCommitImmediate) = 0 then
    for Index := 0 to Device^.Kms.Description.CrtcCount - 1 do
      if ((Commit^.Crtcs and (LongWord(1) shl Index)) <> 0) and Device^.Kms.State.Crtcs[Index].Active then
        Pending := Pending or (LongWord(1) shl Index);
  Commit^.CrtcsPending := Pending;
  if Pending = 0 then
    CommitShown(Device, Commit)
  else
    for Index := 0 to Device^.Kms.Description.CrtcCount - 1 do
      if (Pending and (LongWord(1) shl Index)) <> 0 then
      begin
        Device^.Kms.Crtcs[Index].CommitInFlight := Commit;
        QueueCommitForVblankLocked(Device, Index, Commit);
      end;
  ReleaseSpinLock(Device^.VblankLock, PreviousLevel);
  if (Flags and (DrmModeAtomicNonblock or KmsCommitImmediate)) = 0 then
  begin
    ReleaseMutex(Device^.Lock);
    WaitForEventWithOptions(Commit^.Done, CommitWaitMilliseconds, False);
    AcquireMutex(Device^.Lock);
  end;
  DereferenceCommit(Commit);
end;

procedure NoteKmsDisplaysLit(Device: PGraphicsDevice; Stopping: Boolean);
var
  Index: LongInt;
  Lit: Boolean;
begin
  Lit := False;
  if not Stopping then
    for Index := 0 to Device^.Kms.Description.CrtcCount - 1 do
      if Device^.Kms.State.Crtcs[Index].Active then
        Lit := True;
  if Lit = Device^.DisplaysLitHeld then
    Exit;
  Device^.DisplaysLitHeld := Lit;
  if Lit then
    HoldDeviceForClass(Device^.OwnerNode)
  else
    ReleaseDeviceForClass(Device^.OwnerNode);
end;

procedure WaitForFileCommits(Device: PGraphicsDevice; File_: PGraphicsFile);
var
  Index: LongInt;
  InFlight: PKmsCommit;
  PreviousLevel: TPriorityLevel;
begin
  for Index := 0 to Device^.Kms.Description.CrtcCount - 1 do
  begin
    PreviousLevel := AcquireSpinLock(Device^.VblankLock);
    InFlight := Device^.Kms.Crtcs[Index].CommitInFlight;
    if (InFlight <> nil) and (InFlight^.File_ = File_) then
      AtomicIncrement(InFlight^.References)
    else
      InFlight := nil;
    ReleaseSpinLock(Device^.VblankLock, PreviousLevel);
    if InFlight = nil then
      Continue;
    WaitForEventWithOptions(InFlight^.Done, CommitWaitMilliseconds, False);
    DereferenceCommit(InFlight);
  end;
end;

end.
