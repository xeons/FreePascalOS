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
  drivers - the user-mode drivers' relays (/dev/relays, root only)

  ID is a relay's number, its device's name or its driver's name.

  drivers [list]                   every relay: its device, driver, state,
                                   generation, restarts, host process and
                                   request counters
  drivers trace ID on|off          turns the relay's trace ring on or off
  drivers trace ID show            prints what the trace ring holds
  drivers restart ID               ends the driver's host on purpose; the
                                   relay starts a new one (not counted as
                                   a failure)
  drivers inject ID RULES          fault injection, as driver.inject=
                                   (crash-every=S, hang-at=MESSAGE,
                                   request-fail=N, interrupt-lose=N,
                                   interrupt-spurious=N; clear or ""
                                   clears)
  drivers enable ID                starts a device marked failed again
  drivers index                    the driver index: every user-mode and
                                   dual-mode driver the kernel knows, its
                                   mode and how many devices it drives
  drivers mode NAME user|kernel    a dual-mode driver's mode for devices
                                   bound from now on (plugged in again,
                                   or at the next start: it is kept in
                                   /etc/drivers/modes)
  drivers latency [clear]          interrupt to event latency of each
                                   driver's input path, kernel and user
                                   mode (microseconds: median, 99th and
                                   99.9th percentile, maximum)
  drivers modules                  the driver modules (/dev/modules): the
                                   loaded ones with their address, size,
                                   signature and drivers, then the
                                   index's others (available, failed or
                                   disabled)
  drivers load NAME                loads the index's module NAME
  drivers unload NAME [--dry-run]  unloads module NAME: its devices are
                                   unbound (DEVICE-NO-DRIVER/
                                   MODULE-UNLOADED), its memory freed
                                   once nothing points into it (else
                                   kept, and why); refused for a library
                                   in use, the system volume's driver
                                   (reload it instead) and drivers that
                                   cannot stop
  drivers reload NAME [--image]    replaces module NAME by a new copy (its
                                   file read again, or with --image the
                                   bytes it was loaded from): each device
                                   moves, its requests held; one that
                                   does not start rolls every device
                                   back to the old copy
  drivers rollback NAME            brings back the copy a reload replaced
  drivers cycle NAME COUNT         unloads and loads NAME COUNT times and
                                   says the kernel's memory before and
                                   after (pages)
  drivers copies                   the loaded module copies: state (live,
                                   replacing, kept, hung), copy number,
                                   image hash, devices, references

  The Device Manager's drivers subcommands (show, resources, check,
  install, swap, disable, health, boot-set, list --installed, and trace, inject
  and restart of a kernel driver, not a relay's) are run by devices
  drivers, as devices drivers runs this one's.

  Exit status 1 on an error. The subcommands are those of the Device
  Manager design's drivers command (driver-framework-device-manager.md,
  "The command line"), which takes this one's place with /dev/devices.
}
program drivers;

{$mode objfpc}{$H+}

uses
  SysUtils,
  Classes,
  Abi.SystemCalls,
  Sys.Kernel,
  Sys.Processes;

const
  RelaysPath = '/dev/relays';
  ModesFolder = '/etc/drivers';
  ModesFile = '/etc/drivers/modes';
  ModulesPath = '/dev/modules';
  DevicesPath = '/dev/devices';
  ModuleListCapacity = 16384;

var
  Relays: Int64;

procedure Fail(const Text: string);
begin
  WriteLn(StdErr, 'drivers: ', Text);
  Halt(1);
end;

function Call(Code: QWord; Data: Pointer; Bytes: QWord; Direction: LongWord): Int64;
begin
  Result := KernelControlHandleWithData(Relays, Code, Data, Bytes, Direction);
end;

function StateName(State: LongWord): string;
begin
  case State of
    RelayStateWaitingForService: Result := 'waiting for the service';
    RelayStateStarting: Result := 'starting';
    RelayStateRunning: Result := 'running';
    RelayStateRecovering: Result := 'recovering';
    RelayStateFailed: Result := 'failed';
    RelayStateRemoved: Result := 'removed';
    RelayStateWaitingForDriver: Result := 'waiting for its driver';
  else
    Result := 'unknown';
  end;
end;

function GrantKindsText(Kinds: LongWord): string;

  procedure Add(Bit: LongWord; const Name: string);
  begin
    if (Kinds and Bit) <> 0 then
    begin
      if Result <> '' then
        Result := Result + ', ';
      Result := Result + Name;
    end;
  end;

begin
  Result := '';
  Add(DriverGrantRegisters, 'registers');
  Add(DriverGrantInterrupts, 'interrupts');
  Add(DriverGrantUsb, 'USB');
  Add(DriverGrantI2c, 'I2C');
  Add(DriverGrantGpio, 'GPIO');
  Add(DriverGrantAcpi, 'ACPI');
  Add(DriverGrantHid, 'HID');
  Add(DriverGrantPci, 'PCI');
  Add(DriverGrantDma, 'DMA');
  Add(DriverGrantPorts, 'ports');
end;

procedure List;
var
  Relay: TAbiRelayList;
  Index: LongInt;
  Status: ^TAbiRelayStatus;
  Result: Int64;
  DeviceText: string;
begin
  Relay := Default(TAbiRelayList);
  Result := Call(ControlRelayList, @Relay, SizeOf(Relay), ControlDataOut);
  if Result < 0 then
    Fail(Format('cannot list the relays (error %d)', [-Result]));
  if Relay.Count = 0 then
  begin
    WriteLn('no user-mode drivers');
    Exit;
  end;
  for Index := 0 to LongInt(Relay.Count) - 1 do
  begin
    Status := @Relay.Relays[Index];
    if Status^.DeviceName[0] <> #0 then
      DeviceText := '/dev/' + StrPas(@Status^.DeviceName[0])
    else
      DeviceText := '-';
    WriteLn(Format('%d  %s  driver %s  %s  generation %d  restarts %d  host %d%s',
      [Status^.RelayId, DeviceText, StrPas(@Status^.DriverName[0]), StateName(Status^.State),
      Status^.Generation, Status^.Restarts, Status^.HostProcessId, BoolToStr(Status^.TraceOn <> 0, '  traced', '')]));
    if Status^.BusKind = DriverBusUsbInterface then
      WriteLn(Format('   USB interface (node %d)%s: %d transfers, %d failed, %d reports dropped',
        [Status^.NodeId, BoolToStr(Status^.DualMode <> 0, ', dual mode', ''), Status^.Transfers,
        Status^.TransfersFailed, Status^.ReportsDropped]))
    else if Status^.BusKind = DriverBusI2cDevice then
      WriteLn(Format('   I2C device (node %d)%s: %d transfers, %d failed; %d GPIO calls, %d ACPI evaluations, ' +
        '%d ACPI refused, %d notifications; %d refused',
        [Status^.NodeId, BoolToStr(Status^.DualMode <> 0, ', dual mode', ''), Status^.Transfers,
        Status^.TransfersFailed, Status^.GpioCalls, Status^.AcpiEvaluations, Status^.AcpiRefused,
        Status^.Notifications, Status^.Refused]))
    else if Status^.BusKind = DriverBusHidCollection then
      WriteLn(Format('   HID collection (node %d)%s: %d operations, %d failed, %d reports dropped; %d refused',
        [Status^.NodeId, BoolToStr(Status^.DualMode <> 0, ', dual mode', ''), Status^.Transfers,
        Status^.TransfersFailed, Status^.ReportsDropped, Status^.Refused]));
    if Status^.GrantKinds <> 0 then
      WriteLn('   grants: ', GrantKindsText(Status^.GrantKinds));
    WriteLn(Format('   requests %d submitted, %d completed, %d cancelled, %d abandoned, %d replayed, ' +
      '%d past deadline; %d violations, %d interrupts',
      [Status^.Submitted, Status^.Completed, Status^.Cancelled, Status^.Abandoned, Status^.Replayed,
      Status^.DeadlinesMissed, Status^.Violations, Status^.Interrupts]));
    if Status^.Rules[0] <> #0 then
      WriteLn('   injecting ', StrPas(@Status^.Rules[0]));
  end;
end;

function TraceKindName(Kind: LongWord): string;
begin
  case Kind of
    RelayTraceControlSent: Result := 'sent';
    RelayTraceControlAnswered: Result := 'received';
    RelayTraceRequestSubmitted: Result := 'submitted';
    RelayTraceRequestCompleted: Result := 'completed';
    RelayTraceInterruptDelivered: Result := 'interrupt';
    RelayTraceInterruptAcknowledged: Result := 'acknowledged';
    RelayTraceGrantCall: Result := 'grant';
    RelayTraceFailure: Result := 'failure';
    RelayTraceRestart: Result := 'restart';
    RelayTraceViolation: Result := 'violation';
  else
    Result := 'kind ' + IntToStr(Kind);
  end;
end;

procedure ShowTrace(Id: LongWord);
var
  Read: TAbiRelayTraceRead;
  Index: LongInt;
  Entry: ^TAbiRelayTraceEntry;
  Result: Int64;
  Next: LongWord;
begin
  Next := 0;
  repeat
    Read := Default(TAbiRelayTraceRead);
    Read.RelayId := Id;
    Read.Next := Next;
    Result := Call(ControlRelayReadTrace, @Read, SizeOf(Read), ControlDataIn or ControlDataOut);
    if Result < 0 then
      Fail(Format('cannot read the trace of relay %d (error %d)', [Id, -Result]));
    if Read.Lost > 0 then
      WriteLn(Format('(%d entries lost)', [Read.Lost]));
    for Index := 0 to LongInt(Read.Count) - 1 do
    begin
      Entry := @Read.Entries[Index];
      WriteLn(Format('%12.6f  %-12s %4d  request %x  value %d  status %d  length %d',
        [Entry^.Time / 1000000, TraceKindName(Entry^.Kind), Entry^.Detail, Entry^.RequestId, Entry^.Value,
        Entry^.Status, Entry^.Length]));
    end;
    Next := Read.Next;
  until Read.Count = 0;
end;

procedure Command(Code: QWord; Id: LongWord; Value: LongWord; const Rules: string);
var
  Request: TAbiRelayCommand;
  Result: Int64;
begin
  Request := Default(TAbiRelayCommand);
  Request.RelayId := Id;
  Request.Value := Value;
  if Length(Rules) >= RelayRulesLength then
    Fail('the rules are too long');
  StrPLCopy(@Request.Rules[0], Rules, RelayRulesLength - 1);
  Result := Call(Code, @Request, SizeOf(Request), ControlDataIn);
  if Result < 0 then
    Fail(Format('relay %d refused (error %d)', [Id, -Result]));
end;

procedure ShowIndex;
var
  List: TAbiDriverIndexList;
  Index: LongInt;
  Entry: ^TAbiDriverIndexEntry;
  Mode: string;
  Result: Int64;
begin
  List := Default(TAbiDriverIndexList);
  Result := Call(ControlRelayListDrivers, @List, SizeOf(List), ControlDataOut);
  if Result < 0 then
    Fail(Format('cannot read the driver index (error %d)', [-Result]));
  if List.Count = 0 then
    WriteLn('the driver index is empty');
  for Index := 0 to LongInt(List.Count) - 1 do
  begin
    Entry := @List.Drivers[Index];
    if (Entry^.Flags and DriverIndexDualMode) = 0 then
      Mode := 'user mode only'
    else if (Entry^.Flags and DriverIndexUserMode) <> 0 then
      Mode := 'dual mode, runs in user mode'
    else
      Mode := 'dual mode, runs in kernel mode';
    WriteLn(Format('%s %s  %s%s  %d matches  %d bound%s', [StrPas(@Entry^.Name[0]), StrPas(@Entry^.Version[0]),
      Mode, BoolToStr((Entry^.Flags and DriverIndexTest) <> 0, ', test', ''), Entry^.MatchCount, Entry^.BoundCount,
      BoolToStr(Entry^.Installed = 0, ', not installed', '')]));
  end;
  if List.Complete = 0 then
    WriteLn('(the driver service has not finished the index)');
end;

{ Keeps NAME's mode in /etc/drivers/modes for the driver service. }
procedure KeepMode(const Name, Mode: string);
var
  Lines: TStringList;
  Index: LongInt;
begin
  Lines := TStringList.Create;
  try
    if FileExists(ModesFile) then
      Lines.LoadFromFile(ModesFile);
    for Index := Lines.Count - 1 downto 0 do
      if (Copy(Lines[Index], 1, Length(Name) + 1) = Name + ' ') or (Trim(Lines[Index]) = '') then
        Lines.Delete(Index);
    Lines.Add(Name + ' ' + Mode);
    if not DirectoryExists(ModesFolder) then
      CreateDir(ModesFolder);
    try
      Lines.SaveToFile(ModesFile);
    except
      on Problem: Exception do
        WriteLn(StdErr, 'drivers: the mode was set, but not kept in ', ModesFile, ': ', Problem.Message);
    end;
  finally
    Lines.Free;
  end;
end;

procedure SetMode(const Name, Mode: string);
var
  Request: TAbiRelayCommand;
  Result: Int64;
begin
  if (Mode <> 'user') and (Mode <> 'kernel') then
    Fail('the mode is user or kernel');
  Request := Default(TAbiRelayCommand);
  StrPLCopy(@Request.Rules[0], Name + ':' + Mode, RelayRulesLength - 1);
  Result := Call(ControlRelaySetMode, @Request, SizeOf(Request), ControlDataIn);
  if Result < 0 then
    Fail(Format('%s is no dual-mode driver the kernel knows (error %d)', [Name, -Result]));
  KeepMode(Name, Mode);
  WriteLn(Format('%s runs in %s mode for devices bound from now on (plug them in again)', [Name, Mode]));
end;

procedure ShowLatency;
var
  List: TAbiEventLatencyList;
  Index: LongInt;
  Path: ^TAbiEventLatency;
  Result: Int64;
begin
  List := Default(TAbiEventLatencyList);
  Result := Call(ControlRelayLatency, @List, SizeOf(List), ControlDataOut);
  if Result < 0 then
    Fail(Format('cannot read the latencies (error %d)', [-Result]));
  if List.Count = 0 then
    WriteLn('no input path has been measured');
  for Index := 0 to LongInt(List.Count) - 1 do
  begin
    Path := @List.Paths[Index];
    WriteLn(Format('latency %s %s: %d events, median %d us, 99%% %d us, 99.9%% %d us, max %d us, min %d us, mean %d us',
      [StrPas(@Path^.Name[0]), BoolToStr(Path^.Mode = EventLatencyUserMode, 'user', 'kernel'), Path^.Count,
      Path^.Median, Path^.Percentile99, Path^.Percentile999, Path^.Maximum, Path^.Minimum, Path^.Mean]));
  end;
end;

procedure ClearLatency;
var
  Request: TAbiRelayCommand;
  Result: Int64;
begin
  Request := Default(TAbiRelayCommand);
  Result := Call(ControlRelayLatencyClear, @Request, SizeOf(Request), ControlDataIn);
  if Result < 0 then
    Fail(Format('cannot clear the latencies (error %d)', [-Result]));
end;

{ A relay by its id, its device's name (relaytest, /dev/relaytest) or
  its driver's name. }
function RelayId(Position: LongInt): LongWord;
var
  Value: LongInt;
  Name: string;
  Relay: TAbiRelayList;
  Index: LongInt;
begin
  Name := ParamStr(Position);
  if TryStrToInt(Name, Value) then
  begin
    if Value <= 0 then
      Fail('not a relay id: ' + Name);
    Exit(LongWord(Value));
  end;
  if Copy(Name, 1, 5) = '/dev/' then
    Delete(Name, 1, 5);
  Relay := Default(TAbiRelayList);
  if Call(ControlRelayList, @Relay, SizeOf(Relay), ControlDataOut) < 0 then
    Fail('cannot list the relays');
  for Index := 0 to LongInt(Relay.Count) - 1 do
    if (Relay.Relays[Index].State <> RelayStateRemoved) and
       ((StrPas(@Relay.Relays[Index].DeviceName[0]) = Name) or (StrPas(@Relay.Relays[Index].DriverName[0]) = Name)) then
      Exit(Relay.Relays[Index].RelayId);
  Fail('no relay for ' + ParamStr(Position));
  Result := 0;
end;

{ The relay Position names exists (a number, a device's or a driver's
  name), without failing. }
function IsRelay(Position: LongInt): Boolean;
var
  Value: LongInt;
  Name: string;
  Relay: TAbiRelayList;
  Index: LongInt;
begin
  Result := False;
  Name := ParamStr(Position);
  if TryStrToInt(Name, Value) then
    Exit(Value > 0);
  if Copy(Name, 1, 5) = '/dev/' then
    Delete(Name, 1, 5);
  Relay := Default(TAbiRelayList);
  if Call(ControlRelayList, @Relay, SizeOf(Relay), ControlDataOut) < 0 then
    Exit;
  for Index := 0 to LongInt(Relay.Count) - 1 do
    if (Relay.Relays[Index].State <> RelayStateRemoved) and
       ((StrPas(@Relay.Relays[Index].DeviceName[0]) = Name) or (StrPas(@Relay.Relays[Index].DriverName[0]) = Name)) then
      Exit(True);
end;

{ devices drivers ARGUMENTS: the Device Manager's own subcommands. }
procedure HandToDevices;
var
  Arguments: array of PChar;
  Texts: array of string;
  Index: Integer;
begin
  SetLength(Texts, ParamCount + 2);
  Texts[0] := '/bin/devices';
  Texts[1] := 'drivers';
  for Index := 1 to ParamCount do
    Texts[Index + 1] := ParamStr(Index);
  SetLength(Arguments, Length(Texts) + 1);
  for Index := 0 to High(Texts) do
    Arguments[Index] := PChar(Texts[Index]);
  Arguments[High(Arguments)] := nil;
  Halt(RunProgram(PChar(Texts[0]), @Arguments[0]));
end;

procedure ShowModules;
var
  Handle: Int64;
  Text: array[0..ModuleListCapacity - 1] of Char;
  Count: Int64;
begin
  Handle := KernelOpen(ModulesPath, OpenRead);
  if Handle < 0 then
    Fail(Format('cannot open %s (error %d)', [ModulesPath, -Handle]));
  Count := KernelRead(Handle, @Text[0], SizeOf(Text) - 1);
  KernelClose(Handle);
  if Count < 0 then
    Fail(Format('cannot read %s (error %d)', [ModulesPath, -Count]));
  if Count = 0 then
    WriteLn('no driver modules')
  else
  begin
    Text[Count] := #0;
    Write(StrPas(@Text[0]));
  end;
end;

procedure LoadModule(const Name: string);
var
  Handle: Int64;
  Line: string;
  Written: Int64;
begin
  Handle := KernelOpen(ModulesPath, OpenWrite);
  if Handle < 0 then
    Fail(Format('cannot open %s (error %d)', [ModulesPath, -Handle]));
  Line := 'load ' + Name;
  Written := KernelWrite(Handle, PChar(Line), Length(Line));
  KernelClose(Handle);
  if Written < 0 then
    Fail(Format('module %s not loaded (error %d): the kernel log says why', [Name, -Written]));
  WriteLn('loaded ', Name);
end;

function OpenDevices: Int64;
begin
  Result := KernelOpen(DevicesPath, OpenRead);
  if Result < 0 then
    Fail(Format('cannot open %s (error %d)', [DevicesPath, -Result]));
end;

function OutcomeName(Outcome: LongWord): string;
begin
  case Outcome of
    ModuleOutcomeDone: Result := 'done';
    ModuleOutcomeRefused: Result := 'refused';
    ModuleOutcomeRolledBack: Result := 'rolled back';
    ModuleOutcomeKept: Result := 'unloaded, its memory kept';
    ModuleOutcomeNotLoaded: Result := 'not loaded';
  else
    Result := 'failed';
  end;
end;

procedure ChangeModule(Action: LongWord; const Name: string; Flags, Count: LongWord);
var
  Handle: Int64;
  Request: TAbiModuleAction;
  Answer: Int64;
  Line: string;
begin
  FillChar(Request, SizeOf(Request), 0);
  Request.Action := Action;
  Request.Flags := Flags;
  Request.Count := Count;
  StrPLCopy(@Request.Name[0], Name, SizeOf(Request.Name) - 1);
  Handle := OpenDevices;
  Answer := KernelControlHandleWithData(Handle, ControlDevicesModuleAction, @Request, SizeOf(Request),
    ControlDataIn or ControlDataOut);
  KernelClose(Handle);
  if Answer < 0 then
    Fail(Format('%s: error %d', [Name, -Answer]));
  Line := Name + ': ' + OutcomeName(Request.Outcome);
  if Request.Nodes > 0 then
    Line := Line + Format(', %d devices', [Request.Nodes]);
  if (Request.OldCopy > 0) and (Request.NewCopy > 0) then
    Line := Line + Format(', copy %d replaced copy %d', [Request.NewCopy, Request.OldCopy]);
  if Request.LeakedBlocks > 0 then
    Line := Line + Format(', %d heap blocks (%d bytes) it did not free, freed with its heap',
      [Request.LeakedBlocks, Request.LeakedBytes]);
  if Action = ModuleActionCycle then
    Line := Line + Format(', %d cycles, kernel pages %d before, %d after', [Request.Cycles,
      Request.MemoryBefore, Request.MemoryAfter]);
  if Request.Reason[0] <> #0 then
    Line := Line + ' (' + StrPas(@Request.Reason[0]) + ')';
  WriteLn(Line);
  if Request.Outcome in [ModuleOutcomeRefused, ModuleOutcomeFailed, ModuleOutcomeNotLoaded] then
    Halt(1);
end;

function CopyStateName(State: LongWord): string;
begin
  case State of
    ModuleCopyStateLive: Result := 'live';
    ModuleCopyStateReplacing: Result := 'replacing';
    ModuleCopyStateGoing: Result := 'going';
    ModuleCopyStateKept: Result := 'kept';
    ModuleCopyStateHung: Result := 'hung';
  else
    Result := '?';
  end;
end;

procedure ShowCopies;
var
  Handle: Int64;
  List: ^TAbiModuleList;
  Answer: Int64;
  Index: LongInt;
  Entry: PAbiModuleSummary;
  Line: string;
begin
  New(List);
  Handle := OpenDevices;
  Answer := KernelControlHandleWithData(Handle, ControlDevicesListModules, List, SizeOf(List^), ControlDataOut);
  KernelClose(Handle);
  if Answer < 0 then
    Fail(Format('cannot list the module copies (error %d)', [-Answer]));
  for Index := 0 to LongInt(List^.Count) - 1 do
  begin
    Entry := @List^.Modules[Index];
    Line := Format('%-24s %-9s copy %-4d %.16x %d drivers %d devices %d references', [StrPas(@Entry^.Name[0]),
      CopyStateName(Entry^.State), Entry^.Copy, Entry^.ImageHash, Entry^.Drivers, Entry^.Nodes,
      Entry^.References]);
    if (Entry^.Flags and ModuleCopyFlagPrevious) <> 0 then
      Line := Line + ', previous copy kept';
    if Entry^.Note[0] <> #0 then
      Line := Line + ' (' + StrPas(@Entry^.Note[0]) + ')';
    WriteLn(Line);
  end;
  WriteLn(Format('%d copies, %d unloaded so far, %d kept', [List^.Total, List^.Unloaded, List^.Kept]));
  Dispose(List);
end;

var
  Verb: string;

begin
  Verb := ParamStr(1);
  if (Verb = 'show') or (Verb = 'resources') or (Verb = 'check') or (Verb = 'install') or (Verb = 'swap') or
     (Verb = 'disable') or (Verb = 'health') or (Verb = 'boot-set') or ((Verb = 'list') and (ParamCount > 1)) then
    HandToDevices;
  if (Verb = 'modules') and (ParamCount = 1) then
  begin
    ShowModules;
    Exit;
  end;
  if (Verb = 'load') and (ParamCount = 2) then
  begin
    LoadModule(ParamStr(2));
    Exit;
  end;
  if (Verb = 'unload') and (ParamCount = 2) then
  begin
    ChangeModule(ModuleActionUnload, ParamStr(2), 0, 0);
    Exit;
  end;
  if (Verb = 'unload') and (ParamCount = 3) and (ParamStr(3) = '--dry-run') then
  begin
    ChangeModule(ModuleActionUnload, ParamStr(2), ModuleActionDryRun, 0);
    Exit;
  end;
  if (Verb = 'reload') and (ParamCount = 2) then
  begin
    ChangeModule(ModuleActionReload, ParamStr(2), 0, 0);
    Exit;
  end;
  if (Verb = 'reload') and (ParamCount = 3) and (ParamStr(3) = '--image') then
  begin
    ChangeModule(ModuleActionReload, ParamStr(2), ModuleActionFromImage, 0);
    Exit;
  end;
  if (Verb = 'rollback') and (ParamCount = 2) then
  begin
    ChangeModule(ModuleActionRollback, ParamStr(2), 0, 0);
    Exit;
  end;
  if (Verb = 'cycle') and (ParamCount = 3) then
  begin
    ChangeModule(ModuleActionCycle, ParamStr(2), 0, StrToIntDef(ParamStr(3), 1));
    Exit;
  end;
  if (Verb = 'copies') and (ParamCount = 1) then
  begin
    ShowCopies;
    Exit;
  end;
  Relays := KernelOpen(RelaysPath, OpenRead or OpenWrite);
  if Relays < 0 then
    Fail(Format('cannot open %s (error %d)', [RelaysPath, -Relays]));
  { A kernel driver's trace ring, fault injection or restart: devices
    drivers. }
  if (((Verb = 'trace') or (Verb = 'inject')) and (ParamCount >= 3) or (Verb = 'restart') and (ParamCount = 2)) and
     not IsRelay(2) then
    HandToDevices;
  if (Verb = '') or (Verb = 'list') then
    List
  else if (Verb = 'trace') and (ParamCount = 3) and (ParamStr(3) = 'show') then
    ShowTrace(RelayId(2))
  else if (Verb = 'trace') and (ParamCount = 3) and ((ParamStr(3) = 'on') or (ParamStr(3) = 'off')) then
    Command(ControlRelayTrace, RelayId(2), Ord(ParamStr(3) = 'on'), '')
  else if (Verb = 'restart') and (ParamCount = 2) then
    Command(ControlRelayRestart, RelayId(2), 0, '')
  else if (Verb = 'enable') and (ParamCount = 2) then
    Command(ControlRelayEnable, RelayId(2), 0, '')
  else if (Verb = 'inject') and (ParamCount = 3) and (ParamStr(3) = 'clear') then
    Command(ControlRelayInject, RelayId(2), 0, '')
  else if (Verb = 'inject') and (ParamCount = 3) then
    Command(ControlRelayInject, RelayId(2), 0, ParamStr(3))
  else if (Verb = 'index') and (ParamCount = 1) then
    ShowIndex
  else if (Verb = 'mode') and (ParamCount = 3) then
    SetMode(ParamStr(2), ParamStr(3))
  else if (Verb = 'latency') and (ParamCount = 1) then
    ShowLatency
  else if (Verb = 'latency') and (ParamCount = 2) and (ParamStr(2) = 'clear') then
    ClearLatency
  else
    Fail('usage: drivers [list] | trace ID on|off|show | restart ID | inject ID RULES|clear | enable ID | index | ' +
      'mode NAME user|kernel | latency [clear] | modules | load NAME | unload NAME [--dry-run] | ' +
      'reload NAME [--image] | rollback NAME | cycle NAME COUNT | copies');
end.
