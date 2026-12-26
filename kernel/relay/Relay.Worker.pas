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
  Each relay's thread. It waits for its Work event, the control
  channel and the completion ring's event (at most a tick, for the
  timers), and then

    - starts a host when one is due (no host yet, the restart delay
      over, the driver service back);
    - takes the service's answer and the host's messages, moving the
      start along (Relay.Lifecycle);
    - drains completions, sends waiting requests and cancels;
    - watches the deadlines: the awaited answer, every request, every
      unacknowledged interrupt, the ping of an idle host, the injected
      crash;
    - recovers from whatever failed (Relay.Recovery), and does what
      /dev/relays asked (a restart, enabling a failed device);
    - sends what the class part owes the driver (Relay.Classes);
    - for a device that was removed, ends the instance and itself
      (Relay.UsbDevices waits for RemovalDone).

  It sets the completion ring's Sleeping word before it waits, so the
  host signals only then.
}
unit Relay.Worker;

{$mode objfpc}

interface

uses
  Relay.Types;

procedure StartRelayWorker(Relay: PRelay);

var
  { Relay.UsbRaw: a program's relay ended because the program let go of
    its grant (the interface goes back to having no driver). }
  ProgramRelayEnded: procedure(Relay: PRelay) = nil;

implementation

uses
  Abi.SystemCalls,
  DriverRings,
  Kernel.Clock,
  Kernel.Events,
  Kernel.Scheduler,
  Processes.Thread,
  Objects.Manager,
  Relay.Control,
  Relay.Lifecycle,
  Relay.Recovery,
  Relay.Requests,
  Relay.Classes,
  Relay.Index,
  Relay.SystemPower,
  Relay.Service;

const
  WorkerPriority = 12;
  TickMilliseconds = 50;

procedure CheckDeadlines(Relay: PRelay; Now: QWord);
var
  Index: LongWord;
  MaskedSince: QWord;
begin
  if (Relay^.Phase = PhaseWaitingForHost) and (Now > Relay^.PhaseDeadline) then
    Relay^.PendingFailure := FailureStartRefused
  else if SystemPowerAnswerOverdue(Relay, Now) then
    { Restarted after the resume, not while programs are frozen. }
  else if (Relay^.AwaitedSequence <> 0) and (Now > Relay^.PhaseDeadline) then
    Relay^.PendingFailure := FailureDeadline;
  if Relay^.PendingFailure <> FailureNone then
    Exit;
  { Frozen for a system suspend: nothing it owes can be late. }
  if Relay^.SuspendSent or Relay^.HostSuspended then
    Exit;
  if Relay^.DmaFaulted and (Relay^.Phase in [PhaseHello..PhaseRunning]) then
  begin
    Relay^.DmaFaulted := False;
    Relay^.PendingFailure := FailureDmaFault;
    Exit;
  end;
  if ExpireRequests(Relay, Now) then
  begin
    Relay^.PendingFailure := FailureRequestHang;
    Exit;
  end;
  { MaskedSince is set by the deferred delivery on any processor, so it
    can be later than Now, read before it: read once, and only a time
    before Now counts (Now - MaskedSince would wrap). }
  for Index := 0 to GrantMaximumResources - 1 do
    if Relay^.Interrupts[Index] <> nil then
    begin
      MaskedSince := Relay^.Interrupts[Index]^.MaskedSince;
      if (MaskedSince <> 0) and (Now > MaskedSince) and
         (Now - MaskedSince > ScaledDeadline(Relay, InterruptAcknowledgeDeadline)) then
      begin
        Relay^.PendingFailure := FailureInterruptHang;
        Exit;
      end;
    end;
  if (Relay^.Phase = PhaseRunning) and (Relay^.NextInjectedCrash <> 0) and (Now >= Relay^.NextInjectedCrash) then
  begin
    Relay^.NextInjectedCrash := 0;
    Relay^.PendingFailure := FailureInjectedCrash;
  end;
end;

procedure Step(Relay: PRelay);
var
  Now: QWord;
begin
  if Relay^.EnableAsked then
  begin
    Relay^.EnableAsked := False;
    EnableFailedDevice(Relay);
  end;
  if Relay^.RestartAsked then
  begin
    Relay^.RestartAsked := False;
    if Relay^.Phase in [PhaseHello..PhaseRunning] then
      Relay^.PendingFailure := FailureRestartAsked;
  end;
  Now := UptimeMilliseconds;
  case Relay^.Phase of
    PhaseWaitingForDriver:
      if DriverIsInstalled(@Relay^.DriverName[0]) then
        BeginHostStart(Relay);
    PhaseIdle:
      BeginHostStart(Relay);
    PhaseWaitingForService:
      if DriverServiceIsConnected then
        BeginHostStart(Relay);
    PhaseRestartDelay:
      if Now >= Relay^.RestartAt then
        BeginHostStart(Relay);
    PhaseProgram:
      begin
        { The program closed the grant's handle, or ended. }
        if (Relay^.Grant <> nil) and (ObjectHandleCount(Relay^.Grant) <= 0) then
        begin
          Relay^.ProgramClosed := True;
          Relay^.RemovalAsked := True;
        end;
        Exit;
      end;
  end;
  if Relay^.HostReported then
    TakeHostReport(Relay);
  ReadHostMessages(Relay);
  if Relay^.StreamReady then
  begin
    TakeCompletions(Relay);
    SubmitWaitingRequests(Relay);
    TellClients(Relay);
    ServeClass(Relay);
    ServeSystemPower(Relay, Now);
    PingIfIdle(Relay, Now);
  end;
  if Relay^.PendingFailure = FailureNone then
    CheckDeadlines(Relay, UptimeMilliseconds);
  if Relay^.PendingFailure <> FailureNone then
    RecoverFromFailure(Relay, Relay^.PendingFailure);
end;

procedure WorkerMain(Context: Pointer);
var
  Relay: PRelay;
  Events: array[0..2] of PEvent;
  Count: LongInt;
  Index: LongInt;
  Timeout: QWord;
begin
  Relay := PRelay(Context);
  repeat
    if Relay^.RemovalAsked then
      Break;
    Step(Relay);
    Events[0] := @Relay^.Work;
    Count := 1;
    if Relay^.KernelEnd <> nil then
    begin
      Events[Count] := @Relay^.KernelEnd^.Readable;
      Inc(Count);
    end;
    Timeout := TickMilliseconds;
    if Relay^.StreamReady and (Relay^.CompleteEvent <> nil) then
    begin
      Events[Count] := @Relay^.CompleteEvent^.Event;
      Inc(Count);
      { Entries came meanwhile: no wait. }
      if not PrepareToSleep(Relay^.Completion) then
        Timeout := 0;
    end;
    if Timeout > 0 then
      WaitForAnyEvent(@Events[0], Count, Timeout, False, Index);
    if Relay^.StreamReady then
      CancelSleep(Relay^.Completion);
  until False;
  RemoveRelayedDevice(Relay);
  if Relay^.ProgramClosed and Assigned(ProgramRelayEnded) then
    ProgramRelayEnded(Relay);
  Relay^.WorkerEnded := True;
  SignalEvent(Relay^.RemovalDone);
end;

procedure StartRelayWorker(Relay: PRelay);
begin
  CreateSystemThread(@WorkerMain, Relay, WorkerPriority, 'Relay', False);
end;

end.
