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
  A driver instance's start, as the relay's worker drives it:

    1. a new control channel; DriverServiceStartHost to the driver
       service with the host's end (PhaseWaitingForService while there
       is no service, PhaseWaitingForHost until it answers);
    2. Hello (PhaseHello): the host answers with its protocol range and
       the driver's name and version; the highest common major is
       used, and the host must be confined (Relay.Control) by then;
    3. AddDevice (PhaseAddDevice) with the device grant, made for the
       host's process, and the restart record if the last instance of
       the same version left one (not to an instance after two that
       failed with one);
    4. StartDevice (PhaseStartDevice): the answer names the class
       devices; the first must be the relay's class (the test class, a
       keyboard light, a game controller);
    5. SetupStream (PhaseSetupStream) with the ring section and its two
       events: then PhaseRunning, the opens are told (OpenClient),
       waiting requests go, and the class part posts its event reads and
       applies again what was set (Relay.Classes).

  Each step's answer has a deadline; a missed one, a refusal, a wrong
  answer or the host going away is a failure (Relay.Recovery). While
  running, an idle host is pinged every 10 s, opens and closes are told
  as they happen, and the host's own messages (ReportFailure,
  SaveRestartRecord, Counters) are taken; kinds the relay has no use for
  at protocol 1.0 are answered ErrorUnsupported, never ignored.
}
unit Relay.Lifecycle;

{$mode objfpc}
{$pointermath on}

interface

uses
  Relay.Types;

procedure BeginHostStart(Relay: PRelay);
{ The service's answer to the start (HostReported). }
procedure TakeHostReport(Relay: PRelay);
{ Every message the host sent since the last call. }
procedure ReadHostMessages(Relay: PRelay);
{ Tells the driver of opens and closes it does not know of yet. }
procedure TellClients(Relay: PRelay);
procedure PingIfIdle(Relay: PRelay; Now: QWord);

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Abi.SystemCalls,
  PendingDriversAbi,
  DriverRings,
  SystemVersion,
  Kernel.Clock,
  Kernel.Events,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Memory.KernelHeap,
  Objects.Manager,
  Processes.Handles,
  Processes.Channels,
  Relay.Control,
  Relay.SystemPower,
  Relay.Grants,
  Relay.Rings,
  Relay.Requests,
  Relay.Service,
  Relay.Classes,
  Relay.Trace,
  Debug.Output;

procedure Fail(Relay: PRelay; Failure: TRelayFailure);
begin
  if Relay^.PendingFailure = FailureNone then
    Relay^.PendingFailure := Failure;
end;

procedure BeginHostStart(Relay: PRelay);
var
  KernelEnd: PChannelEnd;
  HostEnd: PChannelEnd;
  Error: LongInt;
begin
  Relay^.AwaitedSequence := 0;
  Relay^.HostReported := False;
  Relay^.HostProcessId := 0;
  if CreateChannel(KernelEnd, HostEnd) <> ErrorNone then
  begin
    Relay^.Phase := PhaseWaitingForService;
    Exit;
  end;
  Error := RequestHostStart(Relay, HostEnd);
  { The message holds the host's end now (or nobody does). }
  DereferenceObject(HostEnd);
  if Error <> ErrorNone then
  begin
    DereferenceObject(KernelEnd);
    Relay^.Phase := PhaseWaitingForService;
    Exit;
  end;
  Inc(Relay^.StartAttempts);
  Relay^.KernelEnd := KernelEnd;
  Relay^.Phase := PhaseWaitingForHost;
  Relay^.PhaseDeadline := UptimeMilliseconds + HostStartDeadline;
end;

procedure SendHello(Relay: PRelay);
var
  Hello: TAbiDriverHello;
  Handles: TControlHandles;
begin
  FillMemory(@Hello, SizeOf(Hello), 0);
  Hello.ProtocolMajor := DriverProtocolMajor;
  Hello.ProtocolMinor := DriverProtocolMinorWithI2cAddresses;
  Hello.OldestMajor := DriverProtocolOldestMajor;
  Hello.CheckFlags := Relay^.CheckFlags;
  CopyText(@Hello.KernelBuild[0], SystemVersionText, SizeOf(Hello.KernelBuild));
  NoHandles(Handles);
  if SendControlMessage(Relay, DriverMessageHello, @Hello, SizeOf(Hello), Handles, HelloDeadline) <> ErrorNone then
    Fail(Relay, FailureHostEnded)
  else
    Relay^.Phase := PhaseHello;
end;

procedure TakeHostReport(Relay: PRelay);
begin
  Relay^.HostReported := False;
  if Relay^.Phase <> PhaseWaitingForHost then
    Exit;
  if (Relay^.HostReportStatus <> ErrorNone) or (Relay^.HostReportProcessId = 0) then
  begin
    Fail(Relay, FailureStartRefused);
    Exit;
  end;
  Relay^.HostProcessId := Relay^.HostReportProcessId;
  SendHello(Relay);
end;

procedure SendAddDevice(Relay: PRelay);
var
  Body: PByte;
  Add: ^TAbiDriverAddDevice;
  Bytes: LongWord;
  RecordBytes: LongWord;
  Handles: TControlHandles;
begin
  RecordBytes := 0;
  Relay^.GaveRecord := False;
  if (Relay^.RestartRecord <> nil) and (Relay^.RecordFailures < 2) and
     TextIsEqual(@Relay^.RestartRecordVersion[0], @Relay^.DriverVersion[0]) then
    RecordBytes := Relay^.RestartRecordBytes;
  Bytes := SizeOf(TAbiDriverAddDevice) + RecordBytes;
  Body := AllocateZeroedKernelMemory(Bytes);
  if Body = nil then
  begin
    Fail(Relay, FailureStartRefused);
    Exit;
  end;
  Add := Pointer(Body);
  Add^.RelayId := Relay^.Id;
  Add^.Generation := Relay^.Generation;
  Add^.RestartRecordBytes := RecordBytes;
  Add^.BusKind := Relay^.BusKind;
  CopyText(@Add^.Identifier[0], @Relay^.Identifier[0], DriverIdentifierLength);
  if RecordBytes > 0 then
  begin
    CopyMemory(Body + SizeOf(TAbiDriverAddDevice), Relay^.RestartRecord, RecordBytes);
    Relay^.GaveRecord := True;
  end;
  Relay^.Grant := CreateDeviceGrant(Relay, Relay^.HostProcessId);
  if Relay^.Grant = nil then
  begin
    FreeKernelMemory(Body);
    Fail(Relay, FailureStartRefused);
    Exit;
  end;
  NoHandles(Handles);
  AddHandle(Handles, HandleKindDeviceGrant, Relay^.Grant);
  if SendControlMessage(Relay, DriverMessageAddDevice, Body, Bytes, Handles, AddDeviceDeadline) <> ErrorNone then
    Fail(Relay, FailureHostEnded)
  else
    Relay^.Phase := PhaseAddDevice;
  FreeKernelMemory(Body);
end;

procedure TakeHelloAnswer(Relay: PRelay; Length: LongWord);
var
  Answer: TAbiDriverHelloAnswer;
begin
  if Length < SizeOf(Answer) then
  begin
    ProtocolViolation(Relay, 10, 0);
    Fail(Relay, FailureVersion);
    Exit;
  end;
  CopyMemory(@Answer, Relay^.ReceiveBuffer, SizeOf(Answer));
  if ChooseProtocolMajor(DriverProtocolOldestMajor, DriverProtocolMajor, Answer.LowestMajor,
     Answer.HighestMajor) = 0 then
  begin
    Fail(Relay, FailureVersion);
    Exit;
  end;
  Answer.DriverVersion[DriverVersionLength - 1] := #0;
  CopyText(@Relay^.DriverVersion[0], @Answer.DriverVersion[0], DriverVersionLength);
  { No grant to a host that could do more than its grant allows. }
  if not HostIsConfined(Relay^.HostProcessId) then
  begin
    Fail(Relay, FailureNotConfined);
    Exit;
  end;
  SendAddDevice(Relay);
end;

procedure SendStart(Relay: PRelay);
var
  Header: TAbiDriverMessageHeader;
  Handles: TControlHandles;
begin
  FillMemory(@Header, SizeOf(Header), 0);
  NoHandles(Handles);
  if SendControlMessage(Relay, DriverMessageStartDevice, @Header, SizeOf(Header), Handles,
     StartDeviceDeadline) <> ErrorNone then
    Fail(Relay, FailureHostEnded)
  else
    Relay^.Phase := PhaseStartDevice;
end;

procedure SendSetupStream(Relay: PRelay);
var
  Setup: TAbiDriverSetupStream;
  Handles: TControlHandles;
begin
  if not CreateRingSection(Relay) then
  begin
    Fail(Relay, FailureStartRefused);
    Exit;
  end;
  TakeCompletionsInHostCalls(Relay);
  FillMemory(@Setup, SizeOf(Setup), 0);
  Setup.ClassDevice := 0;
  Setup.Queue := 0;
  Setup.SectionBytes := DriverRingSectionBytes;
  Setup.EntryCount := DriverRingEntries;
  NoHandles(Handles);
  AddHandle(Handles, HandleKindSection, Relay^.RingSection);
  AddHandle(Handles, HandleKindEvent, Relay^.SubmitEvent);
  AddHandle(Handles, HandleKindEvent, Relay^.CompleteEvent);
  if SendControlMessage(Relay, DriverMessageSetupStream, @Setup, SizeOf(Setup), Handles,
     SetupStreamDeadline) <> ErrorNone then
    Fail(Relay, FailureHostEnded)
  else
    Relay^.Phase := PhaseSetupStream;
end;

procedure TakeStartAnswer(Relay: PRelay; Length: LongWord);
var
  Answer: TAbiDriverStartAnswer;
begin
  if Length < SizeOf(Answer) then
  begin
    ProtocolViolation(Relay, 11, 0);
    Fail(Relay, FailureStartRefused);
    Exit;
  end;
  CopyMemory(@Answer, Relay^.ReceiveBuffer, SizeOf(Answer));
  if (Answer.ClassDeviceCount < 1) or (Answer.ClassDeviceCount > DriverMaximumClassDevices) or
     (Answer.Classes[0] <> Relay^.ClassKind) then
  begin
    Fail(Relay, FailureStartRefused);
    Exit;
  end;
  SendSetupStream(Relay);
end;

procedure BeginRunning(Relay: PRelay);
var
  PreviousLevel: TPriorityLevel;
  Index: LongWord;
begin
  PreviousLevel := AcquireSpinLock(Relay^.Lock);
  Relay^.StreamReady := True;
  Relay^.Phase := PhaseRunning;
  { The new instance knows none of the opens: tell it of each again. }
  for Index := 0 to RelayMaximumClients - 1 do
  begin
    Relay^.Clients[Index].Told := False;
    if not Relay^.Clients[Index].InUse then
      Relay^.Clients[Index].ClosePending := False;
  end;
  ReleaseSpinLock(Relay^.Lock, PreviousLevel);
  Relay^.LastActivity := UptimeMilliseconds;
  Relay^.PingOutstanding := False;
  if Relay^.Injection.CrashEverySeconds > 0 then
    Relay^.NextInjectedCrash := UptimeMilliseconds + Relay^.Injection.CrashEverySeconds * 1000;
  { A start that came this far with the record: it did not kill it. }
  if not Relay^.GaveRecord then
    Relay^.RecordFailures := 0;
  DebugBeginMessage;
  DebugWriteTag('relay');
  DebugWrite(@Relay^.DriverName[0]);
  DebugWrite(' runs in process ');
  DebugWriteDecimal(Relay^.HostProcessId);
  DebugWrite(' (generation ');
  DebugWriteDecimal(Relay^.Generation);
  DebugWriteLine(')');
  DebugEndMessage;
  TellClients(Relay);
  SubmitWaitingRequests(Relay);
  ClassInstanceRunning(Relay);
end;

procedure TakeAnswer(Relay: PRelay; const Header: TAbiDriverMessageHeader; Length: LongWord);
begin
  AddTraceEntry(Relay^.Trace, RelayTraceControlAnswered, Header.Kind, Header.Answers, 0, Header.Status, Length);
  { Answers to OpenClient, CloseClient and Resume are not waited for. }
  if Header.Kind in [DriverMessageOpenClient, DriverMessageCloseClient, DriverMessageResume] then
  begin
    if Header.Kind = DriverMessageResume then
      TakeSystemPowerAnswer(Relay, Header);
    if Header.Answers > Relay^.NextSequence then
      ProtocolViolation(Relay, 12, Header.Answers);
    Exit;
  end;
  if (Relay^.AwaitedSequence = 0) or (Header.Answers <> Relay^.AwaitedSequence) or
     (Header.Kind <> Relay^.AwaitedKind) then
  begin
    { A late answer to one given up on is no violation. }
    if Header.Answers > Relay^.NextSequence then
      ProtocolViolation(Relay, 13, Header.Answers);
    Exit;
  end;
  if (Relay^.Injection.HangAtMessage <> 0) and (Header.Kind = Relay^.Injection.HangAtMessage) then
    Exit;
  Relay^.AwaitedSequence := 0;
  Relay^.AwaitedKind := 0;
  Relay^.LastActivity := UptimeMilliseconds;
  { A system suspend's answer: its error is the driver's to keep. }
  if Header.Kind = DriverMessageSuspend then
  begin
    TakeSystemPowerAnswer(Relay, Header);
    Exit;
  end;
  if (Header.Status <> ErrorNone) and (Header.Kind <> DriverMessagePing) then
  begin
    Fail(Relay, FailureStartRefused);
    Exit;
  end;
  case Header.Kind of
    DriverMessageHello: TakeHelloAnswer(Relay, Length);
    DriverMessageAddDevice: SendStart(Relay);
    DriverMessageStartDevice: TakeStartAnswer(Relay, Length);
    DriverMessageSetupStream: BeginRunning(Relay);
    DriverMessagePing: Relay^.PingOutstanding := False;
  end;
end;

procedure KeepRestartRecord(Relay: PRelay; Length: LongWord);
var
  Save: TAbiDriverSaveRestartRecord;
  Copy: PByte;
begin
  if Length < SizeOf(Save) then
  begin
    ProtocolViolation(Relay, 14, 0);
    Exit;
  end;
  CopyMemory(@Save, Relay^.ReceiveBuffer, SizeOf(Save));
  if (Save.Bytes > DriverRestartRecordBytes) or (Save.Bytes > Length - SizeOf(Save)) then
  begin
    ProtocolViolation(Relay, 15, 0);
    Exit;
  end;
  Copy := nil;
  if Save.Bytes > 0 then
  begin
    Copy := AllocateKernelMemory(Save.Bytes);
    if Copy = nil then
      Exit;
    CopyMemory(Copy, Relay^.ReceiveBuffer + SizeOf(Save), Save.Bytes);
  end;
  if Relay^.RestartRecord <> nil then
    FreeKernelMemory(Relay^.RestartRecord);
  Relay^.RestartRecord := Copy;
  Relay^.RestartRecordBytes := Save.Bytes;
  CopyText(@Relay^.RestartRecordVersion[0], @Relay^.DriverVersion[0], DriverVersionLength);
end;

procedure LogFailureReport(Relay: PRelay; Length: LongWord);
var
  Report: TAbiDriverReportFailure;
begin
  if Length < SizeOf(Report) then
  begin
    ProtocolViolation(Relay, 16, 0);
    Exit;
  end;
  CopyMemory(@Report, Relay^.ReceiveBuffer, SizeOf(Report));
  Report.Reporter[DriverNameLength - 1] := #0;
  Report.Text[DriverTextLength - 1] := #0;
  DebugBeginMessage;
  DebugWriteTag('relay');
  DebugWrite(@Relay^.DriverName[0]);
  DebugWrite(' reports its device broken (');
  DebugWrite(@Report.Reporter[0]);
  DebugWrite('): ');
  DebugWriteLine(@Report.Text[0]);
  DebugEndMessage;
  if Report.Severity = DriverFailureDeviceBroken then
    Fail(Relay, FailureReported);
end;

procedure TakeHostMessage(Relay: PRelay; const Header: TAbiDriverMessageHeader; Length: LongWord);
begin
  AddTraceEntry(Relay^.Trace, RelayTraceControlAnswered, Header.Kind, Header.Sequence, 0, 0, Length);
  case Header.Kind of
    DriverMessageReportFailure: LogFailureReport(Relay, Length);
    DriverMessageSaveRestartRecord: KeepRestartRecord(Relay, Length);
    DriverMessageCounters: ;
  else
    { Publishing more class devices, power references and children
      come with the classes that need them. }
    SendAnswer(Relay, Header.Kind, Header.Sequence, ErrorUnsupported);
  end;
end;

procedure ReadHostMessages(Relay: PRelay);
var
  Length: LongWord;
  HadHandles: Boolean;
  Error: LongInt;
  Header: TAbiDriverMessageHeader;
  Count: LongWord;
begin
  Count := 0;
  while (Relay^.KernelEnd <> nil) and (Relay^.PendingFailure = FailureNone) and (Count < 64) do
  begin
    Inc(Count);
    Error := ReceiveControlMessage(Relay, Relay^.ReceiveBuffer, MaximumMessageBytes, Length, HadHandles);
    if Error = ErrorWouldBlock then
      Exit;
    if Error = ErrorBrokenPipe then
    begin
      Fail(Relay, FailureHostEnded);
      Exit;
    end;
    if (Error <> ErrorNone) or HadHandles or (Length < SizeOf(Header)) then
    begin
      ProtocolViolation(Relay, 17, 0);
      Continue;
    end;
    CopyMemory(@Header, Relay^.ReceiveBuffer, SizeOf(Header));
    if Header.Size <> Length then
    begin
      ProtocolViolation(Relay, 18, 0);
      Continue;
    end;
    if Header.Answers <> 0 then
      TakeAnswer(Relay, Header, Length)
    else
      TakeHostMessage(Relay, Header, Length);
  end;
end;

procedure SendClientMessage(Relay: PRelay; Kind: LongWord; const Client: TRelayClient);
var
  Open: TAbiDriverOpenClient;
  Handles: TControlHandles;
begin
  FillMemory(@Open, SizeOf(Open), 0);
  Open.ClassDevice := 0;
  Open.Context := Client.Context;
  Open.ProcessId := Client.ProcessId;
  Open.UserId := Client.UserId;
  NoHandles(Handles);
  SendControlMessage(Relay, Kind, @Open, SizeOf(Open), Handles, 0);
end;

procedure TellClients(Relay: PRelay);
var
  PreviousLevel: TPriorityLevel;
  Index: LongWord;
  Client: TRelayClient;
  Kind: LongWord;
begin
  if Relay^.Phase <> PhaseRunning then
    Exit;
  for Index := 0 to RelayMaximumClients - 1 do
  begin
    Kind := 0;
    PreviousLevel := AcquireSpinLock(Relay^.Lock);
    Client := Relay^.Clients[Index];
    if Client.InUse and not Client.Told then
    begin
      Relay^.Clients[Index].Told := True;
      Kind := DriverMessageOpenClient;
    end
    else if Client.ClosePending then
    begin
      Relay^.Clients[Index].ClosePending := False;
      Kind := DriverMessageCloseClient;
    end;
    ReleaseSpinLock(Relay^.Lock, PreviousLevel);
    if Kind <> 0 then
      SendClientMessage(Relay, Kind, Client);
  end;
end;

procedure PingIfIdle(Relay: PRelay; Now: QWord);
var
  Header: TAbiDriverMessageHeader;
  Handles: TControlHandles;
begin
  { A host its devices suspended for is frozen with the programs: no
    ping until it is told to resume. }
  if (Relay^.Phase <> PhaseRunning) or (Relay^.AwaitedSequence <> 0) or Relay^.HostSuspended or
     Relay^.SuspendSent or (Now - Relay^.LastActivity < PingInterval) then
    Exit;
  FillMemory(@Header, SizeOf(Header), 0);
  NoHandles(Handles);
  Relay^.LastActivity := Now;
  if SendControlMessage(Relay, DriverMessagePing, @Header, SizeOf(Header), Handles, PingDeadline) = ErrorNone then
    Relay^.PingOutstanding := True;
end;

end.
