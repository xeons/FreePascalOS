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
  Vblanks (docs/Graphics.md, "Vblank and page flips"): each CRTC counts
  them and keeps the time of the last one; at each, the events waiting
  for it are queued on their files and the commit waiting for it is
  finished on that CRTC.

  The driver reports a vblank with HandleVblank from its interrupt's
  deferred call. A CRTC whose driver has no vblank interrupt (virtual
  hardware: virtio-gpu) gets a timer at its mode's refresh rate instead,
  running only while something waits for a vblank. All of it runs at up
  to dispatch level under the device's VblankLock; a finished commit is
  handed to the device's commit thread (Graphics.KmsAtomic) to let go of
  what it replaced at passive level.
}
unit Graphics.KmsVblank;

{$mode objfpc}

interface

uses
  Graphics.Types;

type
  TVblankWaiterKind = (VblankWaiterEvent, VblankWaiterSequence);

  PVblankWaiter = ^TVblankWaiter;
  TVblankWaiter = record
    Next: PVblankWaiter;
    Kind: TVblankWaiterKind;
    { The vblank count it waits for. }
    Target: QWord;
    File_: PGraphicsFile;
    Event: PGraphicsEvent;
    UserData: QWord;
  end;

  { Called with a commit that has shown on every CRTC it touched (at
    dispatch level, VblankLock held). }
  TCommitShownRoutine = procedure(Device: PGraphicsDevice; Commit: PKmsCommit);

procedure InitializeDeviceVblanks(Device: PGraphicsDevice; Shown: TCommitShownRoutine);
{ A waiter with its event record in one piece of memory (freed with the
  event, by whoever reads it); nil if memory is short. Passive level. }
function NewVblankWaiter: PVblankWaiter;
{ A vblank of Crtc happened (the driver's interrupt; or the timer). Up
  to dispatch level. }
procedure HandleVblank(Device: PGraphicsDevice; Crtc: LongInt);
{ Something waits for Crtc's next vblanks: keep them coming (the
  interrupt or the timer on). VblankLock held. }
procedure RequestVblanksLocked(Device: PGraphicsDevice; Crtc: LongInt);
{ The count and time of Crtc's last vblank. }
procedure GetVblankCount(Device: PGraphicsDevice; Crtc: LongInt; out Count, Time: QWord);
{ Queues Waiter (its event room promised) for Crtc's vblank number
  Target; if that has passed, it is sent at once. }
procedure QueueVblankWaiter(Device: PGraphicsDevice; Crtc: LongInt; Waiter: PVblankWaiter);
{ Hands Commit to Crtc's next vblank. VblankLock held. }
procedure QueueCommitForVblankLocked(Device: PGraphicsDevice; Crtc: LongInt; Commit: PKmsCommit);
{ Takes away the waiters of a file that is closing (their events are
  freed). }
procedure ForgetFileVblankWaiters(Device: PGraphicsDevice; File_: PGraphicsFile);
{ The CRTC's mode changed (the timer's period follows its refresh). }
procedure SetVblankRate(Device: PGraphicsDevice; Crtc: LongInt; RefreshMillihertz: QWord);

implementation

uses
  Runtime.Memory,
  Abi.Graphics,
  Kernel.PriorityLevel,
  Kernel.SpinLock,
  Kernel.Events,
  Kernel.Timers,
  Kernel.DeferredCalls,
  Kernel.Clock,
  Memory.KernelHeap,
  Graphics.Events;

const
  DefaultRefreshMillihertz = 60000;

var
  CommitShown: TCommitShownRoutine;

procedure VblankTimerExpired(Context: Pointer);
var
  Crtc: PKmsCrtc;
begin
  Crtc := PKmsCrtc(Context);
  HandleVblank(Crtc^.Device, Crtc^.Index);
end;

procedure InitializeDeviceVblanks(Device: PGraphicsDevice; Shown: TCommitShownRoutine);
var
  Index: LongInt;
  Vblank: ^TKmsVblank;
begin
  CommitShown := Shown;
  InitializeSpinLock(Device^.VblankLock);
  InitializeEvent(Device^.VblankSeen, EventKindNotification, False);
  for Index := 0 to Device^.Kms.Description.CrtcCount - 1 do
  begin
    Vblank := @Device^.Kms.Crtcs[Index].Vblank;
    Vblank^.UsesTimer := not Assigned(Device^.Operations^.EnableVblank);
    Vblank^.TimerPeriodNanoseconds := QWord(1000000000000) div DefaultRefreshMillihertz;
    InitializeTimer(Vblank^.Timer);
    InitializeDeferredCall(Vblank^.TimerCall, @VblankTimerExpired, @Device^.Kms.Crtcs[Index]);
  end;
end;

function NewVblankWaiter: PVblankWaiter;
var
  Block: PByte;
begin
  Block := AllocateZeroedKernelMemory(SizeOf(TGraphicsEvent) + SizeOf(TVblankWaiter));
  if Block = nil then
    Exit(nil);
  Result := PVblankWaiter(Block + SizeOf(TGraphicsEvent));
  Result^.Event := PGraphicsEvent(Block);
end;

procedure SetVblankRate(Device: PGraphicsDevice; Crtc: LongInt; RefreshMillihertz: QWord);
var
  PreviousLevel: TPriorityLevel;
begin
  if (RefreshMillihertz < 1000) or (RefreshMillihertz > 1000000) then
    RefreshMillihertz := DefaultRefreshMillihertz;
  PreviousLevel := AcquireSpinLock(Device^.VblankLock);
  Device^.Kms.Crtcs[Crtc].Vblank.TimerPeriodNanoseconds := QWord(1000000000000) div RefreshMillihertz;
  ReleaseSpinLock(Device^.VblankLock, PreviousLevel);
end;

{ Whether anything waits for the CRTC's vblanks. }
function NeedsVblanks(const Vblank: TKmsVblank): Boolean;
begin
  Result := (Vblank.PendingEvents <> nil) or (Vblank.PendingCommit <> nil) or (Vblank.Users > 0);
end;


procedure RequestVblanksLocked(Device: PGraphicsDevice; Crtc: LongInt);
var
  Vblank: ^TKmsVblank;
begin
  Vblank := @Device^.Kms.Crtcs[Crtc].Vblank;
  if Vblank^.UsesTimer then
  begin
    if not Vblank^.TimerRunning then
    begin
      Vblank^.TimerRunning := True;
      SetTimerAt(Vblank^.Timer, ClockNanoseconds + Vblank^.TimerPeriodNanoseconds, Vblank^.TimerCall);
    end;
  end
  else if not Vblank^.Enabled then
    Vblank^.Enabled := Device^.Operations^.EnableVblank(Device, Crtc);
end;

{ A CRTC_QUEUE_SEQUENCE event. }
procedure FillSequenceEvent(Event: PGraphicsEvent; UserData, TimeNanoseconds, Sequence: QWord);
var
  Record_: TDrmEventCrtcSequence;
begin
  ZeroMemory(@Record_, SizeOf(Record_));
  Record_.Base.EventType := DrmEventCrtcSequence;
  Record_.Base.Length := SizeOf(Record_);
  Record_.UserData := UserData;
  Record_.TimeNs := Int64(TimeNanoseconds);
  Record_.Sequence := Sequence;
  Event^.Length := SizeOf(Record_);
  CopyMemory(@Event^.Data[0], @Record_, SizeOf(Record_));
end;

{ Sends the waiters that are due and keeps the rest. Lock held. }
procedure SendDueWaiters(Device: PGraphicsDevice; Crtc: LongInt);
var
  Vblank: ^TKmsVblank;
  Link: ^PVblankWaiter;
  Waiter: PVblankWaiter;
  Event: PGraphicsEvent;
begin
  Vblank := @Device^.Kms.Crtcs[Crtc].Vblank;
  Link := @Vblank^.PendingEvents;
  while Link^ <> nil do
  begin
    Waiter := Link^;
    if Waiter^.Target > Vblank^.Count then
    begin
      Link := @Waiter^.Next;
      Continue;
    end;
    Link^ := Waiter^.Next;
    Event := Waiter^.Event;
    if Waiter^.Kind = VblankWaiterSequence then
      FillSequenceEvent(Event, Waiter^.UserData, Vblank^.Time, Vblank^.Count)
    else
      FillVblankEvent(Event, DrmEventVblank, Waiter^.UserData, Vblank^.Time, LongWord(Vblank^.Count),
        Device^.Kms.Crtcs[Crtc].Header.Id);
    QueueGraphicsEvent(Waiter^.File_, Event);
    { The waiter record is the event's: freed with it. }
  end;
end;

procedure HandleVblank(Device: PGraphicsDevice; Crtc: LongInt);
var
  PreviousLevel: TPriorityLevel;
  Vblank: ^TKmsVblank;
  Commit: PKmsCommit;
begin
  if (Crtc < 0) or (Crtc >= Device^.Kms.Description.CrtcCount) then
    Exit;
  PreviousLevel := AcquireSpinLock(Device^.VblankLock);
  Vblank := @Device^.Kms.Crtcs[Crtc].Vblank;
  Inc(Vblank^.Count);
  Vblank^.Time := ClockNanoseconds;
  SendDueWaiters(Device, Crtc);
  Commit := Vblank^.PendingCommit;
  { Not on the screen yet (written just after this vblank began): it
    stays for the next one. }
  if (Commit <> nil) and Assigned(Device^.Operations^.CommitLatched) and
     not Device^.Operations^.CommitLatched(Device, Crtc) then
    Commit := nil
  else
    Vblank^.PendingCommit := nil;
  if Commit <> nil then
  begin
    Commit^.CrtcsPending := Commit^.CrtcsPending and not (LongWord(1) shl Crtc);
    if Commit^.CrtcsPending = 0 then
      CommitShown(Device, Commit);
  end;
  if Vblank^.UsesTimer then
  begin
    if NeedsVblanks(Vblank^) then
      SetTimerAt(Vblank^.Timer, Vblank^.Time + Vblank^.TimerPeriodNanoseconds, Vblank^.TimerCall)
    else
      Vblank^.TimerRunning := False;
  end
  else if Vblank^.Enabled and not NeedsVblanks(Vblank^) then
  begin
    Vblank^.Enabled := False;
    Device^.Operations^.DisableVblank(Device, Crtc);
  end;
  ReleaseSpinLock(Device^.VblankLock, PreviousLevel);
  SignalEvent(Device^.VblankSeen);
  ResetEvent(Device^.VblankSeen);
end;

procedure GetVblankCount(Device: PGraphicsDevice; Crtc: LongInt; out Count, Time: QWord);
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(Device^.VblankLock);
  Count := Device^.Kms.Crtcs[Crtc].Vblank.Count;
  Time := Device^.Kms.Crtcs[Crtc].Vblank.Time;
  ReleaseSpinLock(Device^.VblankLock, PreviousLevel);
end;

procedure QueueVblankWaiter(Device: PGraphicsDevice; Crtc: LongInt; Waiter: PVblankWaiter);
var
  PreviousLevel: TPriorityLevel;
  Vblank: ^TKmsVblank;
begin
  PreviousLevel := AcquireSpinLock(Device^.VblankLock);
  Vblank := @Device^.Kms.Crtcs[Crtc].Vblank;
  Waiter^.Next := PVblankWaiter(Vblank^.PendingEvents);
  Vblank^.PendingEvents := Waiter;
  if Waiter^.Target <= Vblank^.Count then
    SendDueWaiters(Device, Crtc)
  else
    RequestVblanksLocked(Device, Crtc);
  ReleaseSpinLock(Device^.VblankLock, PreviousLevel);
end;

procedure QueueCommitForVblankLocked(Device: PGraphicsDevice; Crtc: LongInt; Commit: PKmsCommit);
begin
  Device^.Kms.Crtcs[Crtc].Vblank.PendingCommit := Commit;
  RequestVblanksLocked(Device, Crtc);
end;

procedure ForgetFileVblankWaiters(Device: PGraphicsDevice; File_: PGraphicsFile);
var
  PreviousLevel: TPriorityLevel;
  Index: LongInt;
  Link: ^PVblankWaiter;
  Waiter: PVblankWaiter;
  Forgotten: PVblankWaiter;
begin
  Forgotten := nil;
  PreviousLevel := AcquireSpinLock(Device^.VblankLock);
  for Index := 0 to Device^.Kms.Description.CrtcCount - 1 do
  begin
    Link := @Device^.Kms.Crtcs[Index].Vblank.PendingEvents;
    while Link^ <> nil do
    begin
      Waiter := Link^;
      if Waiter^.File_ = File_ then
      begin
        Link^ := Waiter^.Next;
        Waiter^.Next := Forgotten;
        Forgotten := Waiter;
      end
      else
        Link := @Waiter^.Next;
    end;
  end;
  ReleaseSpinLock(Device^.VblankLock, PreviousLevel);
  while Forgotten <> nil do
  begin
    Waiter := Forgotten;
    Forgotten := Waiter^.Next;
    FreeGraphicsEvent(Waiter^.Event);
  end;
end;

end.
