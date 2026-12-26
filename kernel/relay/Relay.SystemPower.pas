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
  System suspend for driver hosts (driver-framework-user-mode.md, "Plug
  and Play and power", "System suspend"): hosts get Suspend while
  programs still run, and Resume after they are thawed.

  The suspend thread (Processes.SuspendToIdle, Processes.Suspend) calls
  SuspendRelayHosts before freezing programs: every running relay with
  a host is asked (SuspendAsked), its worker sends DriverMessageSuspend
  when no other answer is awaited, and the call waits until each has
  answered or SuspendDeadline passed. A host that missed it does not
  hold the suspend: the suspend goes on, and the relay restarts it
  after the resume (RestartAfterResume; Linux's freezer gives up on a
  task the same way and the system sleeps). Relays are the device
  tree's leaves (no kernel driver sits on a user-mode one), so all are
  asked at once. ResumeRelayHosts, after the thaw, asks each suspended
  host's worker to send DriverMessageResume (not waited for).

  The worker's part is ServeSystemPower and TakeSystemPowerAnswer; an
  answer's error status is logged, never a failure (the device stays
  as the driver left it).
}
unit Relay.SystemPower;

{$mode objfpc}

interface

uses
  Abi.SystemCalls,
  Relay.Types;

{ Passive level, programs running. True if every host answered. }
function SuspendRelayHosts: Boolean;
procedure ResumeRelayHosts;

{ The worker's, at each step with the stream ready. }
procedure ServeSystemPower(Relay: PRelay; Now: QWord);
{ The worker's, for an answer to Suspend or Resume. }
procedure TakeSystemPowerAnswer(Relay: PRelay; const Header: TAbiDriverMessageHeader);
{ The worker's deadline check: True if the Suspend answer it awaits is
  overdue (handled here: not a failure now). }
function SystemPowerAnswerOverdue(Relay: PRelay; Now: QWord): Boolean;
{ At start: the suspend threads call the routines above
  (Io.PowerManagement's host power hooks). }
procedure RegisterRelaySystemPower;

implementation

uses
  Runtime.Memory,
  Kernel.Clock,
  Kernel.Events,
  Kernel.Scheduler,
  Io.PowerManagement,
  Relay.Control,
  Relay.Registry,
  Relay.Requests,
  Relay.Interrupts,
  Debug.Output;

const
  WaitStepMilliseconds = 5;

procedure SayRelay(Relay: PRelay; Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('relay');
  DebugWrite(@Relay^.DriverName[0]);
  DebugWriteLine(Text);
  DebugEndMessage;
end;

function HasRunningHost(Relay: PRelay): Boolean;
begin
  Result := (Relay <> nil) and (Relay^.Phase = PhaseRunning) and (Relay^.HostProcessId <> 0) and
    not Relay^.RemovalAsked;
end;

function SuspendRelayHosts: Boolean;
var
  Index: LongInt;
  Relay: PRelay;
  Asked: LongWord;
  Waiting: LongWord;
  GiveUpAt: QWord;
begin
  Result := True;
  Asked := 0;
  for Index := 0 to LongInt(RelayCount) - 1 do
  begin
    Relay := RelayAt(LongWord(Index));
    if not HasRunningHost(Relay) then
      Continue;
    Relay^.HostSuspended := False;
    Relay^.SuspendSent := False;
    Relay^.SuspendAsked := True;
    SignalEvent(Relay^.Work);
    Inc(Asked);
  end;
  if Asked = 0 then
    Exit;
  { Each worker sends within a tick and the host has SuspendDeadline to
    answer. }
  GiveUpAt := UptimeMilliseconds + SuspendDeadline + 200;
  repeat
    Waiting := 0;
    for Index := 0 to LongInt(RelayCount) - 1 do
    begin
      Relay := RelayAt(LongWord(Index));
      if (Relay <> nil) and (Relay^.SuspendAsked or (Relay^.SuspendSent and not Relay^.HostSuspended and
         not Relay^.RestartAfterResume)) and HasRunningHost(Relay) then
        Inc(Waiting);
    end;
    if Waiting = 0 then
      Break;
    if UptimeMilliseconds > GiveUpAt then
    begin
      Result := False;
      Break;
    end;
    SleepMilliseconds(WaitStepMilliseconds);
  until False;
  DebugBeginMessage;
  DebugWriteTag('relay');
  DebugWrite('system suspend: ');
  DebugWriteDecimal(Asked - Waiting);
  DebugWrite(' of ');
  DebugWriteDecimal(Asked);
  if Waiting = 0 then
    DebugWriteLine(' driver hosts suspended their devices')
  else
    DebugWriteLine(' driver hosts suspended their devices; the rest are restarted after the resume');
  DebugEndMessage;
end;

procedure ResumeRelayHosts;
var
  Index: LongInt;
  Relay: PRelay;
begin
  for Index := 0 to LongInt(RelayCount) - 1 do
  begin
    Relay := RelayAt(LongWord(Index));
    if Relay = nil then
      Continue;
    Relay^.SuspendAsked := False;
    if Relay^.HostSuspended or Relay^.SuspendSent or Relay^.RestartAfterResume then
    begin
      Relay^.ResumeAsked := True;
      SignalEvent(Relay^.Work);
    end;
  end;
end;

procedure ServeSystemPower(Relay: PRelay; Now: QWord);
var
  Index: LongWord;
  Header: TAbiDriverMessageHeader;
  Handles: TControlHandles;
begin
  if Relay^.ResumeAsked then
  begin
    Relay^.ResumeAsked := False;
    if (Relay^.SuspendSent or Relay^.HostSuspended) and (Now > Relay^.SuspendedSince) then
    begin
      PostponeRequestDeadlines(Relay, Now - Relay^.SuspendedSince);
      { A line masked while the host was frozen is owed from now. }
      for Index := 0 to GrantMaximumResources - 1 do
        if (Relay^.Interrupts[Index] <> nil) and (Relay^.Interrupts[Index]^.MaskedSince <> 0) then
          Relay^.Interrupts[Index]^.MaskedSince := Now;
    end;
    Relay^.SuspendSent := False;
    if Relay^.RestartAfterResume then
    begin
      Relay^.RestartAfterResume := False;
      Relay^.HostSuspended := False;
      SayRelay(Relay, ': its host did not answer the suspend in time: restarted after the resume');
      if Relay^.PendingFailure = FailureNone then
        Relay^.PendingFailure := FailureDeadline;
      Exit;
    end;
    if Relay^.HostSuspended and (Relay^.Phase = PhaseRunning) then
    begin
      Relay^.HostSuspended := False;
      FillMemory(@Header, SizeOf(Header), 0);
      NoHandles(Handles);
      Relay^.LastActivity := Now;
      SendControlMessage(Relay, DriverMessageResume, @Header, SizeOf(Header), Handles, 0);
    end;
    Relay^.HostSuspended := False;
    Exit;
  end;
  if not Relay^.SuspendAsked or (Relay^.AwaitedSequence <> 0) then
    Exit;
  Relay^.SuspendAsked := False;
  if Relay^.Phase <> PhaseRunning then
    Exit;
  FillMemory(@Header, SizeOf(Header), 0);
  NoHandles(Handles);
  Relay^.LastActivity := Now;
  if SendControlMessage(Relay, DriverMessageSuspend, @Header, SizeOf(Header), Handles, SuspendDeadline) =
     ErrorNone then
  begin
    Relay^.SuspendedSince := Now;
    Relay^.SuspendSent := True;
  end;
end;

procedure TakeSystemPowerAnswer(Relay: PRelay; const Header: TAbiDriverMessageHeader);
begin
  if Header.Kind = DriverMessageSuspend then
  begin
    Relay^.HostSuspended := True;
    if Header.Status <> ErrorNone then
      SayRelay(Relay, ': its driver did not suspend its device (its error is ignored)');
  end
  else if (Header.Kind = DriverMessageResume) and (Header.Status <> ErrorNone) then
    SayRelay(Relay, ': its driver did not resume its device (its error is ignored)');
end;

function SystemPowerAnswerOverdue(Relay: PRelay; Now: QWord): Boolean;
begin
  Result := (Relay^.AwaitedSequence <> 0) and (Relay^.AwaitedKind = DriverMessageSuspend) and
    (Now > Relay^.PhaseDeadline);
  if not Result then
    Exit;
  Relay^.AwaitedSequence := 0;
  Relay^.AwaitedKind := 0;
  Relay^.RestartAfterResume := True;
end;

procedure RegisterRelaySystemPower;
begin
  SetHostPowerRoutines(@SuspendRelayHosts, @ResumeRelayHosts);
end;

end.
