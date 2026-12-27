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
  When a driver instance fails (docs/architecture/driver-framework-user-mode.md,
  "Failure and restart"):

    1. fence: no request goes to the ring any more (they wait in the
       relay), the grant is revoked, interrupt objects are cut off with
       their sources masked;
    2. end the instance: a host still answering gets StopDevice
       (recovery) and 1 s to leave cleanly (and save a restart record);
       then, or at once, its process is ended;
    3. outstanding requests: the test class's are idempotent, so they
       are sent again to the new instance (one being cancelled
       completes as cancelled; one that passed its deadline was failed
       already);
    4. reset the device;
    5. reclaim: the ring section, its events and the grant go;
    6. restart after 1 s, 2 s, 4 s for the first three failures in 10
       minutes; the fourth marks the device failed (every request fails
       with ErrorNoDevice) until it is enabled again (drivers enable).
       A restart asked for (drivers restart) or injected (crash-every)
       does not count.

  The class device stays: clients keep their handles throughout, and
  its generation goes up at each restart.

  A USB interface's bus ring closes with the instance (Relay.BusRing);
  a removed device (RemoveRelayedDevice, the worker's last turn) gets
  SurpriseRemoved and up to 1 s, then its host is ended, everything
  waiting fails with ErrorNoDevice, the class registrations are
  withdrawn and the class device unlisted.
}
unit Relay.Recovery;

{$mode objfpc}

interface

uses
  Relay.Types;

procedure RecoverFromFailure(Relay: PRelay; Failure: TRelayFailure);
{ A failed device is given another start (drivers enable). }
procedure EnableFailedDevice(Relay: PRelay);
{ The device went: the instance ends, nothing is restarted. Worker. }
procedure RemoveRelayedDevice(Relay: PRelay);

implementation

uses
  Runtime.Memory,
  Abi.SystemCalls,
  Kernel.Clock,
  Kernel.Events,
  Kernel.Scheduler,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Memory.KernelHeap,
  Objects.Manager,
  Processes.Channels,
  Relay.Control,
  Relay.Grants,
  Relay.Interrupts,
  Relay.Requests,
  Relay.Rings,
  Relay.BusRing,
  Relay.UsbStreams,
  Relay.Classes,
  Io.Manager,
  Relay.Trace,
  Debug.Output;

function FailureName(Failure: TRelayFailure): PChar;
begin
  case Failure of
    FailureHostEnded: Result := 'the host ended';
    FailureDeadline: Result := 'a control message was not answered in time';
    FailureRequestHang: Result := 'a request passed its deadline';
    FailureInterruptHang: Result := 'an interrupt was not acknowledged';
    FailureViolations: Result := 'protocol violations';
    FailureReported: Result := 'the driver reported its device broken';
    FailureNotConfined: Result := 'the host is not confined';
    FailureVersion: Result := 'no common protocol version';
    FailureStartRefused: Result := 'the start failed';
    FailureInjectedCrash: Result := 'injected crash';
    FailureRestartAsked: Result := 'restart asked for';
    FailureDeviceGone: Result := 'the device was removed';
    FailureDmaFault: Result := 'the device''s DMA reached memory it was not given';
  else
    Result := 'unknown';
  end;
end;

procedure Fence(Relay: PRelay);
var
  PreviousLevel: TPriorityLevel;
  Index: LongWord;
begin
  PreviousLevel := AcquireSpinLock(Relay^.Lock);
  Relay^.StreamReady := False;
  Relay^.SubmitSignalOwed := False;
  ReleaseSpinLock(Relay^.Lock, PreviousLevel);
  if Relay^.Grant <> nil then
    RevokeDeviceGrant(PDeviceGrant(Relay^.Grant));
  { A device the driver reached directly stops reaching memory, and the
    driver stops reaching it, before the host is ended (the order at
    teardown: bus mastering, the DMA domain). }
  if Assigned(Relay^.Device.Fence) then
    Relay^.Device.Fence(Relay^.Device.Context);
  for Index := 0 to GrantMaximumResources - 1 do
    if Relay^.Interrupts[Index] <> nil then
    begin
      DisconnectInterruptObject(Relay^.Interrupts[Index]);
      DereferenceObject(Relay^.Interrupts[Index]);
      Relay^.Interrupts[Index] := nil;
    end;
end;

{ StopDevice (recovery), or SurpriseRemoved, to a host that still
  answers; up to 1 s for its answer, keeping what it saves meanwhile. }
procedure StopCleanly(Relay: PRelay; Kind: LongWord);
var
  Stop: TAbiDriverStopDevice;
  Handles: TControlHandles;
  Events: array[0..0] of PEvent;
  Index: LongInt;
  GiveUpAt: QWord;
  Now: QWord;
  Length: LongWord;
  HadHandles: Boolean;
  Header: TAbiDriverMessageHeader;
  Error: LongInt;
  Sequence: LongWord;
  Save: TAbiDriverSaveRestartRecord;
  Copy: PByte;
begin
  FillMemory(@Stop, SizeOf(Stop), 0);
  Stop.Reason := DriverStopRecovery;
  NoHandles(Handles);
  if Kind = DriverMessageSurpriseRemoved then
  begin
    if SendControlMessage(Relay, Kind, @Stop, SizeOf(TAbiDriverMessageHeader), Handles, SurpriseRemovedDeadline) <>
       ErrorNone then
      Exit;
  end
  else if SendControlMessage(Relay, Kind, @Stop, SizeOf(Stop), Handles, StopDeviceDeadline) <> ErrorNone then
    Exit;
  Sequence := Relay^.NextSequence;
  GiveUpAt := UptimeMilliseconds + StopDeviceDeadline;
  repeat
    Error := ReceiveControlMessage(Relay, Relay^.ReceiveBuffer, MaximumMessageBytes, Length, HadHandles);
    if Error = ErrorWouldBlock then
    begin
      Now := UptimeMilliseconds;
      if Now >= GiveUpAt then
        Exit;
      Events[0] := @Relay^.KernelEnd^.Readable;
      WaitForAnyEvent(@Events[0], 1, GiveUpAt - Now, False, Index);
      Continue;
    end;
    if Error <> ErrorNone then
      Exit;
    if Length < SizeOf(Header) then
      Continue;
    CopyMemory(@Header, Relay^.ReceiveBuffer, SizeOf(Header));
    if (Header.Answers = Sequence) and (Header.Kind = Kind) then
      Exit;
    { A record saved on the way out. }
    if (Header.Kind = DriverMessageSaveRestartRecord) and (Length >= SizeOf(Save)) then
    begin
      CopyMemory(@Save, Relay^.ReceiveBuffer, SizeOf(Save));
      if (Save.Bytes > 0) and (Save.Bytes <= DriverRestartRecordBytes) and (Save.Bytes <= Length - SizeOf(Save)) then
      begin
        Copy := AllocateKernelMemory(Save.Bytes);
        if Copy <> nil then
        begin
          CopyMemory(Copy, Relay^.ReceiveBuffer + SizeOf(Save), Save.Bytes);
          if Relay^.RestartRecord <> nil then
            FreeKernelMemory(Relay^.RestartRecord);
          Relay^.RestartRecord := Copy;
          Relay^.RestartRecordBytes := Save.Bytes;
          CopyMemory(@Relay^.RestartRecordVersion[0], @Relay^.DriverVersion[0], DriverVersionLength);
        end;
      end;
    end;
  until UptimeMilliseconds >= GiveUpAt;
end;

procedure EndInstance(Relay: PRelay; Failure: TRelayFailure);
begin
  if (Relay^.KernelEnd <> nil) and (Relay^.Phase = PhaseRunning) and
     not (Failure in [FailureHostEnded, FailureInjectedCrash, FailureRestartAsked, FailureViolations,
       FailureNotConfined, FailureDeviceGone, FailureDmaFault]) then
    StopCleanly(Relay, DriverMessageStopDevice)
  else if (Relay^.KernelEnd <> nil) and (Relay^.Phase = PhaseRunning) and (Failure = FailureDeviceGone) then
    StopCleanly(Relay, DriverMessageSurpriseRemoved);
  EndHostProcess(Relay^.HostProcessId);
  if Relay^.KernelEnd <> nil then
    DereferenceObject(Relay^.KernelEnd);
  Relay^.KernelEnd := nil;
  Relay^.HostProcessId := 0;
  Relay^.AwaitedSequence := 0;
  Relay^.AwaitedKind := 0;
end;

procedure Reclaim(Relay: PRelay);
begin
  CloseBusRing(Relay);
  { After the ring: nothing submits any more. }
  CloseUsbStreams(Relay);
  ReclaimOutstandingRequests(Relay);
  Relay^.Device.Reset(Relay^.Device.Context);
  { Only after the reset: the DMA the instance held. }
  if Assigned(Relay^.Device.AfterReset) then
    Relay^.Device.AfterReset(Relay^.Device.Context);
  ReleaseRingSection(Relay);
  if Relay^.Grant <> nil then
    DereferenceObject(Relay^.Grant);
  Relay^.Grant := nil;
end;

{ Counts Failure in the window; the delay before the next start, or 0
  when the device is to be marked failed. }
function RestartDelay(Relay: PRelay; Failure: TRelayFailure): QWord;
var
  Now: QWord;
  Index: LongWord;
  Recent: LongWord;
begin
  if Failure in [FailureInjectedCrash, FailureRestartAsked] then
    Exit(100);
  Now := UptimeMilliseconds;
  Recent := 0;
  for Index := 0 to RecoveryLimit - 1 do
    if (Relay^.FailureTimes[Index] <> 0) and (Now - Relay^.FailureTimes[Index] < RecoveryWindowMilliseconds) then
      Inc(Recent);
  if Recent >= RecoveryLimit then
    Exit(0);
  { Kept oldest first. }
  for Index := 0 to RecoveryLimit - 2 do
    Relay^.FailureTimes[Index] := Relay^.FailureTimes[Index + 1];
  Relay^.FailureTimes[RecoveryLimit - 1] := Now;
  Result := QWord(1000) shl Recent;
end;

procedure MarkFailed(Relay: PRelay);
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(Relay^.Lock);
  Relay^.Phase := PhaseFailed;
  ReleaseSpinLock(Relay^.Lock, PreviousLevel);
  FailWaitingRequests(Relay, ErrorNoDevice);
  DebugBeginMessage;
  DebugWriteTag('relay');
  DebugWrite('/dev/');
  DebugWrite(@Relay^.DeviceName[0]);
  DebugWrite(' (driver ');
  DebugWrite(@Relay^.DriverName[0]);
  DebugWriteLine(') failed too often and is marked failed until it is enabled again');
  DebugEndMessage;
end;

procedure RecoverFromFailure(Relay: PRelay; Failure: TRelayFailure);
var
  Delay: QWord;
begin
  DebugBeginMessage;
  DebugWriteTag('relay');
  DebugWrite(@Relay^.DriverName[0]);
  DebugWrite(' (process ');
  DebugWriteDecimal(Relay^.HostProcessId);
  DebugWrite('): ');
  DebugWrite(FailureName(Failure));
  DebugWriteLine(', recovering');
  DebugEndMessage;
  AddTraceEntry(Relay^.Trace, RelayTraceFailure, Ord(Failure), 0, 0, 0, 0);
  Relay^.PendingFailure := FailureNone;
  Fence(Relay);
  EndInstance(Relay, Failure);
  Reclaim(Relay);
  if Relay^.GaveRecord then
    Inc(Relay^.RecordFailures);
  Relay^.GaveRecord := False;
  Delay := RestartDelay(Relay, Failure);
  if Delay = 0 then
  begin
    MarkFailed(Relay);
    Exit;
  end;
  Inc(Relay^.Restarts);
  Inc(Relay^.Generation);
  AddTraceEntry(Relay^.Trace, RelayTraceRestart, Relay^.Generation, 0, Int64(Delay), 0, 0);
  Relay^.Phase := PhaseRestartDelay;
  Relay^.RestartAt := UptimeMilliseconds + Delay;
end;

procedure RemoveRelayedDevice(Relay: PRelay);
var
  PreviousLevel: TPriorityLevel;
begin
  MarkBusGone(Relay);
  AddTraceEntry(Relay^.Trace, RelayTraceFailure, Ord(FailureDeviceGone), 0, 0, 0, 0);
  Relay^.PendingFailure := FailureNone;
  Fence(Relay);
  EndInstance(Relay, FailureDeviceGone);
  PreviousLevel := AcquireSpinLock(Relay^.Lock);
  Relay^.Phase := PhaseRemoved;
  ReleaseSpinLock(Relay^.Lock, PreviousLevel);
  Reclaim(Relay);
  FailWaitingRequests(Relay, ErrorNoDevice);
  WithdrawClass(Relay);
  if Relay^.ClassDevice <> nil then
    UnlistDevice(Relay^.ClassDevice);
  DebugBeginMessage;
  DebugWriteTag('relay');
  DebugWrite(@Relay^.DriverName[0]);
  DebugWrite(': ');
  DebugWrite(@Relay^.Identifier[0]);
  DebugWriteLine(' was removed');
  DebugEndMessage;
end;

procedure EnableFailedDevice(Relay: PRelay);
var
  Index: LongWord;
begin
  if Relay^.Phase <> PhaseFailed then
    Exit;
  for Index := 0 to RecoveryLimit - 1 do
    Relay^.FailureTimes[Index] := 0;
  Relay^.RecordFailures := 0;
  Inc(Relay^.Generation);
  Relay^.Phase := PhaseRestartDelay;
  Relay^.RestartAt := UptimeMilliseconds;
end;

end.
