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
  driverservice: the driver service (docs/architecture/
  driver-framework-user-mode.md). It holds the kernel's 'drivers' port
  connection (only one, and only root's, is kept) and starts a driver
  host when a relay asks (DriverServiceStartHost):

    - /bin/driverhost as the user "driver", in a new session, with the
      relay's control channel passed to it, in a job of its own whose
      commit limit is the relay's memory limit;
    - with HEAP_CHECKS=pages when the relay checks heaps
      (driver.check=...heap);

  and answers DriverServiceHostStarted with the host's process id (the
  relay binds the device grant to that process), or with the error.
  A package whose manifest names a class service's port ([service]
  port: the printing, scanning, fingerprint or smart card service) has
  the service connected for it: the host can't connect to ports
  itself, so the service's channel is passed to it with the control
  channel (tried for ServiceConnectMilliseconds; without it the host
  starts with none, and its driver says so).
  Each boot's devices and events are kept under /var/lib/drivers/boots
  (DriverService.BootRecords, the last 10 boots), for the Device
  Manager's remembered devices and earlier boots' timelines; before
  the first, the persistent device settings (/var/lib/drivers/
  settings.txt: devices disabled, driver overrides, power and wake
  switches) are given to the kernel (DriverService.Settings), and the
  USB4 devices allowed are approved as they come.

  It reaps hosts that ended and logs how; restarting one is the
  relay's decision, which asks for a new host. If the kernel's channel
  breaks it connects again.

  Once connected it builds the driver index: each installed package's
  manifest (/lib/drivers/NAME/driver.toml, Driver.Manifest) is sent as
  DriverServiceRegisterDriver, a dual-mode driver's mode as set in
  /etc/drivers/modes ("NAME user" or "NAME kernel" lines; drivers mode
  writes it) taking the place of the manifest's first mode, then
  DriverServiceIndexDone. A manifest it cannot read is logged and
  left out.
}
program driverservice;

{$mode objfpc}{$H+}

uses
  SysUtils,
  Classes,
  Abi.SystemCalls,
  Sys.Objects,
  Sys.Processes,
  Sys.Jobs,
  Util.Logins,
  Driver.Manifest,
  DriverService.UsbAccess,
  DriverService.BootRecords,
  DriverService.Settings;

const
  HostProgram = '/bin/driverhost';
  HostUser = 'driver';
  ReconnectMilliseconds = 500;
  ReapMilliseconds = 1000;
  ServiceConnectMilliseconds = 3000;
  ServiceConnectStepMilliseconds = 100;
  PackageFolder = '/lib/drivers/';
  ModesFile = '/etc/drivers/modes';

type
  THost = record
    Process: Int64;
    Job: Int64;
    ProcessId: Int64;
    RelayId: LongWord;
    Name: string;
  end;

var
  Hosts: array of THost;

procedure Log(const Text: string);
begin
  WriteLn('driverservice: ', Text);
end;

function Connect: Int64;
begin
  repeat
    Result := ConnectPort(DriverServicePortName);
    if Result >= 0 then
      Exit;
    SleepMilliseconds(ReconnectMilliseconds);
  until False;
end;

{ drivers mode's choice for Name: 'user', 'kernel', or '' (none). }
function ChosenMode(Modes: TStrings; const Name: string): string;
var
  Index: LongInt;
  Fields: TStringArray;
begin
  Result := '';
  for Index := 0 to Modes.Count - 1 do
  begin
    Fields := Trim(Modes[Index]).Split([' ']);
    if (Length(Fields) = 2) and (Fields[0] = Name) and ((Fields[1] = 'user') or (Fields[1] = 'kernel')) then
      Result := Fields[1];
  end;
end;

procedure RegisterPackage(Channel: Int64; const Folder: string; Modes: TStrings);
var
  Manifest: TDriverManifest;
  Entry: TAbiDriverServiceDriver;
  Policy: TAbiDriverServicePciPolicy;
  Mode: string;
begin
  try
    Manifest := LoadDriverManifest(PackageFolder + Folder + '/driver.toml');
    if Manifest.Name <> Folder then
      raise EManifest.Create('its name is not its folder''s');
    Entry := ManifestToServiceEntry(Manifest);
    Policy := Default(TAbiDriverServicePciPolicy);
    if ManifestIsPci(Manifest) then
      Policy := ManifestToPciPolicy(Manifest);
  except
    on Problem: Exception do
    begin
      Log(Format('the package %s is left out: %s', [Folder, Problem.Message]));
      Exit;
    end;
  end;
  Mode := ChosenMode(Modes, Manifest.Name);
  if (Mode <> '') and ((Entry.Flags and DriverIndexDualMode) <> 0) then
  begin
    if Mode = 'user' then
      Entry.Flags := Entry.Flags or DriverIndexUserMode
    else
      Entry.Flags := Entry.Flags and not DriverIndexUserMode;
  end;
  { A PCI driver's grant policy first: its functions may be bound the
    moment its entry is in. }
  if (Policy.Header.Kind = DriverServiceRegisterPciPolicy) and
     (SendMessage(Channel, @Policy, SizeOf(Policy), []) <> ErrorNone) then
    Log(Format('the PCI grant policy of %s could not be sent', [Manifest.Name]));
  if SendMessage(Channel, @Entry, SizeOf(Entry), []) = ErrorNone then
    Log(Format('indexed %s %s (%d matches)', [Manifest.Name, Manifest.Version, Length(Manifest.Matches)]));
end;

{ Every installed package into the kernel's driver index. }
procedure RegisterPackages(Channel: Int64);
var
  Found: TSearchRec;
  Modes: TStringList;
  Done: TAbiDriverMessageHeader;
begin
  Modes := TStringList.Create;
  try
    if FileExists(ModesFile) then
      try
        Modes.LoadFromFile(ModesFile);
      except
        Modes.Clear;
      end;
    if FindFirst(PackageFolder + '*', faDirectory, Found) = 0 then
    begin
      repeat
        if (Found.Name <> '.') and (Found.Name <> '..') and ((Found.Attr and faDirectory) <> 0) and
           FileExists(PackageFolder + Found.Name + '/driver.toml') then
          RegisterPackage(Channel, Found.Name, Modes);
      until FindNext(Found) <> 0;
      FindClose(Found);
    end;
  finally
    Modes.Free;
  end;
  Done := Default(TAbiDriverMessageHeader);
  Done.Size := SizeOf(Done);
  Done.Kind := DriverServiceIndexDone;
  SendMessage(Channel, @Done, SizeOf(Done), []);
end;

procedure Reap;
var
  Index: LongInt;
  ExitCode: LongInt;
begin
  Index := 0;
  while Index < Length(Hosts) do
  begin
    if WaitForProgramWithTimeout(Hosts[Index].Process, 0, ExitCode) = ErrorNone then
    begin
      Log(Format('the host of %s (relay %d, process %d) ended with %d',
        [Hosts[Index].Name, Hosts[Index].RelayId, Hosts[Index].ProcessId, ExitCode]));
      CloseHandle(Hosts[Index].Process);
      CloseHandle(Hosts[Index].Job);
      Delete(Hosts, Index, 1);
    end
    else
      Inc(Index);
  end;
end;

{ The class service's port its package names ('' none). }
function ServicePortOf(const LibraryName: string): string;
begin
  Result := '';
  try
    Result := LoadDriverManifest(PackageFolder + LibraryName + '/driver.toml').ServicePort;
  except
    Result := '';
  end;
end;

function ConnectService(const Port: string): Int64;
var
  Waited: LongInt;
begin
  Waited := 0;
  repeat
    Result := ConnectPort(PChar(Port));
    if Result >= 0 then
      Exit;
    SleepMilliseconds(ServiceConnectStepMilliseconds);
    Inc(Waited, ServiceConnectStepMilliseconds);
  until Waited >= ServiceConnectMilliseconds;
  Log(Format('the service port %s did not answer', [Port]));
end;

function StartHost(const Request: TAbiDriverServiceMessage; HostChannel: Int64; out ProcessId: Int64): LongInt;
var
  Account: TLoginAccount;
  Options: TProcessOptions;
  Arguments: array[0..4] of PChar;
  ChannelText, LibraryText, ServiceText: string;
  Environment: array[0..2] of PChar;
  Passed: array[0..1] of Int64;
  Host: THost;
  ServicePort: string;
  ServiceChannel: Int64;
begin
  ProcessId := 0;
  if not FindLoginAccount(HostUser, Account) then
    Exit(ErrorNotFound);
  DefaultProcessOptions(Options);
  Options.Identity := @Account.Identity;
  Options.WorkingDirectory := '/';
  Options.NewSession := True;
  Environment[0] := 'PATH=/bin';
  Environment[1] := nil;
  if (Request.CheckFlags and DriverCheckHeap) <> 0 then
  begin
    Environment[1] := 'HEAP_CHECKS=pages';
    Environment[2] := nil;
  end;
  Options.Environment := @Environment[0];
  Passed[0] := HostChannel;
  Options.PassedHandles := @Passed[0];
  Options.PassedHandleCount := 1;
  ChannelText := IntToStr(HostChannel);
  LibraryText := StrPas(@Request.LibraryName[0]);
  Arguments[0] := HostProgram;
  Arguments[1] := PChar(ChannelText);
  Arguments[2] := PChar(LibraryText);
  Arguments[3] := nil;
  ServiceChannel := -1;
  ServicePort := ServicePortOf(LibraryText);
  if ServicePort <> '' then
    ServiceChannel := ConnectService(ServicePort);
  if ServiceChannel >= 0 then
  begin
    Passed[1] := ServiceChannel;
    Options.PassedHandleCount := 2;
    ServiceText := IntToStr(ServiceChannel);
    Arguments[3] := PChar(ServiceText);
    Arguments[4] := nil;
  end;
  Host := Default(THost);
  Host.Job := CreateJob;
  if Host.Job < 0 then
    Exit(LongInt(-Host.Job));
  if Request.MemoryLimit > 0 then
    SetJobCommitLimit(Host.Job, Request.MemoryLimit);
  Host.Process := StartProgram(HostProgram, @Arguments[0], Options);
  { The host has its own copy of the service's channel now. }
  if ServiceChannel >= 0 then
    CloseHandle(ServiceChannel);
  if Host.Process < 0 then
  begin
    CloseHandle(Host.Job);
    Exit(LongInt(-Host.Process));
  end;
  AssignProcessToJob(Host.Job, Host.Process);
  Host.ProcessId := ProcessIdOf(Host.Process);
  Host.RelayId := Request.RelayId;
  Host.Name := StrPas(@Request.DriverName[0]);
  Insert(Host, Hosts, Length(Hosts));
  ProcessId := Host.ProcessId;
  Result := ErrorNone;
end;

procedure Answer(Channel: Int64; const Request: TAbiDriverServiceMessage; Status: LongInt; ProcessId: Int64);
var
  Reply: TAbiDriverServiceMessage;
begin
  Reply := Default(TAbiDriverServiceMessage);
  Reply.Header.Size := SizeOf(Reply);
  Reply.Header.Kind := DriverServiceHostStarted;
  Reply.Header.Answers := Request.Header.Sequence;
  Reply.Header.Status := Status;
  Reply.RelayId := Request.RelayId;
  Reply.Attempt := Request.Attempt;
  Reply.ProcessId := ProcessId;
  Reply.DriverName := Request.DriverName;
  SendMessage(Channel, @Reply, SizeOf(Reply), []);
end;

procedure Serve(Channel: Int64);
var
  Request: TAbiDriverServiceMessage;
  Length: QWord;
  Handles: array[0..MaximumMessageHandles - 1] of Int64;
  HandleCount: QWord;
  Status: LongInt;
  ProcessId: Int64;
  Index: LongInt;
begin
  repeat
    Status := WaitForMessage(Channel, @Request, SizeOf(Request), Length, Handles, HandleCount, ReapMilliseconds);
    Reap;
    if Status = ErrorTimedOut then
      Continue;
    if Status <> ErrorNone then
      Exit;
    if (Length < SizeOf(Request)) or (Request.Header.Kind <> DriverServiceStartHost) or (HandleCount <> 1) or
       (Handles[0] < 0) then
    begin
      for Index := 0 to LongInt(HandleCount) - 1 do
        if Handles[Index] >= 0 then
          CloseHandle(Handles[Index]);
      Continue;
    end;
    Request.DriverName[DriverNameLength - 1] := #0;
    Request.LibraryName[DriverNameLength - 1] := #0;
    Status := StartHost(Request, Handles[0], ProcessId);
    { The host has its own copy of the channel now. }
    CloseHandle(Handles[0]);
    if Status = ErrorNone then
      Log(Format('started the host of %s (relay %d, attempt %d) as process %d',
        [StrPas(@Request.DriverName[0]), Request.RelayId, Request.Attempt, ProcessId]))
    else
      Log(Format('could not start the host of %s: error %d', [StrPas(@Request.DriverName[0]), Status]));
    Answer(Channel, Request, Status, ProcessId);
  until False;
end;

var
  Channel: Int64;

begin
  if not StartUsbAccessService then
    Log('could not make the port usbaccess: programs cannot ask for raw USB access');
  StartBootRecords(@ApplySettingsAtStart);
  repeat
    Channel := Connect;
    Log('connected to the kernel''s relays');
    RegisterPackages(Channel);
    Serve(Channel);
    CloseHandle(Channel);
    Log('the kernel closed the channel; connecting again');
  until False;
end.
