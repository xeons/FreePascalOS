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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}


{
  The persistent actions of the Device Manager and the devices and
  drivers commands (driver-framework-device-manager.md, "Undo"), done
  as root: each verb of Devices.DeviceSettings carried out on the
  running system, kept in /var/lib/drivers/settings.txt for the next
  boots and journalled with its inverse, so it can be undone (an undo
  is an action of its own, journalled too). The driver service gives
  the settings to the kernel at every start (ApplyDeviceSettings), and
  approves the USB4 devices allowed when they are connected
  (ApplyApprovals, every few seconds).

  On the running system:
    disable, enable          unbind or bind the device's driver (bind:
                             the override if one is kept, else the
                             matcher's choice)
    bind, unbind-override    bind the named driver, or the matcher's
                             choice again
    idle-power on|off        allow idle power-down, or keep it up
                             (DeviceActionPowerPolicy)
    wake on|off              its ACPI wake source enabled or not (the
                             node's firmware path; CallSetWakeSource)
    allow, block             a USB4 device's PCIe tunnel approved now
                             (PlatformControlUsb4Approve); block keeps
                             it from the next connection on (a tunnel
                             up stays until it is unplugged); the
                             setting is kept by the router's unique ID
                             ("usb4:UID"), so it follows the device
    driver-disable, -enable  /dev/modules "disable NAME" or "enable
                             NAME" now, its devices unbound (disable),
                             and driver.disable= in the boot options
                             file for the next boots

  ProvisionalReason says when an action could cost control of the
  machine (the input devices the console reads, the display in use,
  the network of a remote session): then it is kept only if confirmed
  within ProvisionalSeconds, else undone by itself (an automatic
  undo).
}
unit Devices.PersistentActions;

{$mode objfpc}{$H+}

interface

uses
  Classes,
  Abi.SystemCalls,
  Devices.Model,
  Devices.ManagerReader,
  Devices.DeviceSettings;

type
  TPersistentOutcome = record
    Done: Boolean;
    { What was done, or why not. }
    Text: string;
    Entry: TDeviceActionEntry;
  end;

{ The setting's target for Node and Verb: the node's id, or for allow
  and block the router's "usb4:UID". }
function SettingTarget(Node: TDeviceNode; const Verb: string): string;
{ Verb's kernel side, now. Target is a node's id, or a driver's name for
  driver-disable and driver-enable. }
function CarryOutVerb(Reader: TDeviceManagerReader; Tree: TDeviceTree; const Verb, Target, Value: string;
  out Text: string): Boolean;
{ CarryOutVerb, then the setting kept under Folder and the action
  journalled with its inverse (Previous: the switch's state before, for
  one never set: "on" or "off"). UndoOf: the action this one undoes. }
function DoPersistentAction(Reader: TDeviceManagerReader; Tree: TDeviceTree; const Folder, Verb, Target, Value,
  Previous, Who: string; UndoOf: Integer; Automatic: Boolean; out Outcome: TPersistentOutcome): Boolean;
{ Undoes action Number (0: the newest that can be undone). }
function UndoPersistentAction(Reader: TDeviceManagerReader; Tree: TDeviceTree; const Folder: string;
  Number: Integer; const Who: string; Automatic: Boolean; out Outcome: TPersistentOutcome): Boolean;
{ Every setting given to the running system (the driver service at
  start); a line in Lines for each. Returns how many were applied. }
function ApplyDeviceSettings(Reader: TDeviceManagerReader; Tree: TDeviceTree; const Folder: string;
  Lines: TStrings): Integer;
{ The USB4 devices allowed and waiting now approved; how many. }
function ApplyApprovals(const Folder: string; Lines: TStrings): Integer;
{ Why an action with this impact should be provisional ('' if not);
  Remote: the caller is in a remote session (SSH). }
function ProvisionalReason(constref Impact: TAbiDeviceAction; Remote: Boolean): string;
{ The caller's name for the journal. }
function CurrentUserName: string;
{ True if the caller is in a remote session (SSH_CONNECTION is set). }
function InRemoteSession: Boolean;

{ /dev/modules' text ('' when it cannot be read). }
function ReadModulesFile: string;
{ A driver tool's line (the Device Manager's and the drivers command's,
  and the system settings service's SystemDeviceDriverTools): "load
  NAME", "reload-image NAME", "rollback NAME", "check NAME on|off",
  "inject NAME RULES|clear" (written to /dev/modules), "trace
  on|off|clear" and "health VERB REPORTER" (on node NodeId). Text: what
  came of it. }
function CarryOutDriverLine(Reader: TDeviceManagerReader; NodeId: QWord; const Line: string;
  out Text: string): LongInt;
{ A driver package installed from Path (a file or a repository
  package's name) through pkg, the module index read again and the
  devices without a driver offered again (drivers install, Action >
  Install Driver Package). Text says what came of it. Root only. }
function InstallDriverPackage(Reader: TDeviceManagerReader; const Path: string; out Text: string): LongInt;

implementation

uses
  SysUtils,
  Devices.DriverTexts,
  Sys.Kernel,
  Sys.Errors,
  Sys.Platform,
  Sys.HardwareData,
  Sys.BootStart,
  Sys.Time,
  Sys.Processes,
  Devices.BootHistory,
  Util.Accounts,
  Util.BootOptions;

{ PENDING ABI: the Device Manager's M3 to M6 additions until
  Abi.Devices.inc has them (the commit marked ABI-DEPENDENT removes
  this). }
{$include PendingManagerAbi.inc}

const
  ModulesPath = '/dev/modules';
  DisableOptionName = 'driver.disable';

function FieldText(const Field: array of Char): string;
begin
  Result := StrPas(PChar(@Field[0]));
end;

function CurrentUserName: string;
begin
  Result := UserNameOrNumber(CurrentRealUserId);
end;

function InRemoteSession: Boolean;
begin
  Result := GetEnvironmentVariable('SSH_CONNECTION') <> '';
end;

function SettingTarget(Node: TDeviceNode; const Verb: string): string;
var
  Uid: string;
begin
  Result := '';
  if Node = nil then
    Exit;
  Result := Node.Id;
  if (Verb = 'allow') or (Verb = 'block') then
  begin
    Uid := Node.PropertyValue('Unique ID');
    if Uid <> '' then
      Result := 'usb4:' + LowerCase(Uid);
  end;
end;

{ A device action on the kernel node; True if done, Text the reason. }
function Act(Reader: TDeviceManagerReader; Node: TDeviceNode; Kind: LongWord; const Driver: string; Count: LongWord;
  out Text: string): Boolean;
var
  Action: TAbiDeviceAction;
  Error: LongInt;
begin
  Result := False;
  Text := '';
  if (Node = nil) or (Node.KernelId = 0) then
  begin
    Text := 'no such device now';
    Exit;
  end;
  FillChar(Action, SizeOf(Action), 0);
  Action.NodeId := Node.KernelId;
  Action.Action := Kind;
  Action.Count := Count;
  if Driver <> '' then
    StrPLCopy(PChar(@Action.Driver[0]), Driver, SizeOf(Action.Driver) - 1);
  Error := Reader.Control(ControlDevicesAction, Action, SizeOf(Action));
  if Error <> ErrorNone then
  begin
    Text := StrPas(ErrorMessage(Error));
    Exit;
  end;
  Result := Action.Done <> 0;
  Text := FieldText(Action.Reason);
end;

{ Node's driver as the device manager says now ('' when it has none):
  the tree may be older than the last action (an automatic undo reads it
  before the action). }
function DriverNow(Reader: TDeviceManagerReader; Node: TDeviceNode): string;
var
  Identity: TAbiDeviceIdentity;
begin
  Result := '';
  if (Reader = nil) or (Node = nil) or (Node.KernelId = 0) then
    Exit;
  FillChar(Identity, SizeOf(Identity), 0);
  Identity.Header.NodeId := Node.KernelId;
  Identity.Header.Part := DevicePartIdentity;
  if Reader.Control(ControlDevicesDescribeNode, Identity, SizeOf(Identity)) = ErrorNone then
    Result := FieldText(Identity.Summary.Driver);
end;

function ReadModulesFile: string;
const
  Capacity = 65536;
var
  Handle: Int64;
  Count: Int64;
  Buffer: array of Char;
begin
  Result := '';
  Handle := KernelOpen(ModulesPath, OpenRead);
  if Handle < 0 then
    Exit;
  SetLength(Buffer, Capacity);
  Count := KernelRead(Handle, @Buffer[0], Capacity - 1);
  KernelClose(Handle);
  if Count > 0 then
    SetString(Result, PChar(@Buffer[0]), Count);
end;

function WriteModules(const Line: string): LongInt;
var
  Handle: Int64;
  Written: Int64;
begin
  Handle := KernelOpen(ModulesPath, OpenWrite);
  if Handle < 0 then
    Exit(ErrorCodeOf(Handle));
  Written := KernelWrite(Handle, PChar(Line), Length(Line));
  KernelClose(Handle);
  if Written < 0 then
    Exit(ErrorCodeOf(Written));
  Result := ErrorNone;
end;

{ driver.disable= of the next boots with Name added or taken out. }
function KeepDriverDisabled(const Name: string; Disabled: Boolean): LongInt;
var
  Value: string;
  Names: TStringList;
  Index: Integer;
begin
  if not ReadBootOption(DisableOptionName, Value) then
    Value := '';
  Names := TStringList.Create;
  try
    Names.Delimiter := ',';
    Names.StrictDelimiter := True;
    Names.DelimitedText := Value;
    for Index := Names.Count - 1 downto 0 do
      if (Names[Index] = '') or (Names[Index] = Name) then
        Names.Delete(Index);
    if Disabled then
      Names.Add(Name);
    Result := WriteBootOption(DisableOptionName, Names.DelimitedText);
  finally
    Names.Free;
  end;
end;

function UidOf(const Target: string; out Uid: QWord): Boolean;
begin
  Result := (Copy(Target, 1, 5) = 'usb4:') and TryStrToQWord('$' + Copy(Target, 6, MaxInt), Uid);
end;

function SetWake(Node: TDeviceNode; Enabled: Boolean; out Text: string): Boolean;
var
  Sources: array[0..63] of TAbiWakeSource;
  Count: Int64;
  Index: Integer;
  Path: string;
begin
  Result := False;
  Path := '';
  if Node <> nil then
    Path := Node.PropertyValue('Firmware path');
  if Path = '' then
  begin
    Text := 'it has no ACPI device, so no wake source';
    Exit;
  end;
  Count := KernelListWakeSources(@Sources[0], Length(Sources));
  if Count < 0 then
  begin
    Text := StrPas(ErrorMessage(ErrorCodeOf(Count)));
    Exit;
  end;
  if Count > Length(Sources) then
    Count := Length(Sources);
  for Index := 0 to Integer(Count) - 1 do
    if FieldText(Sources[Index].Name) = Path then
    begin
      Result := KernelSetWakeSource(Index, Enabled) >= 0;
      if Result and Enabled then
        Text := Path + ' may wake the machine'
      else if Result then
        Text := Path + ' does not wake the machine'
      else
        Text := 'its wake source could not be changed';
      Exit;
    end;
  Text := 'it cannot wake the machine (no ACPI wake source for ' + Path + ')';
end;

function CarryOutVerb(Reader: TDeviceManagerReader; Tree: TDeviceTree; const Verb, Target, Value: string;
  out Text: string): Boolean;
var
  Node: TDeviceNode;
  Index: Integer;
  Count: Integer;
  Error: LongInt;
  Uid: QWord;
  Candidate: Integer;
  Why: string;
  Waiting: TList;
begin
  Result := False;
  Text := '';
  Node := nil;
  if (Tree <> nil) and (Copy(Verb, 1, 7) <> 'driver-') then
    Node := Tree.Find(Target);
  if Verb = 'disable' then
  begin
    if (Node <> nil) and (Node.KernelId <> 0) and (DriverNow(Reader, Node) = '') then
    begin
      Text := 'it has no driver now';
      Exit(True);
    end;
    Result := Act(Reader, Node, DeviceActionUnbind, '', 0, Text);
    if Result and (Text = '') then
      Text := 'it has no driver now';
  end
  else if Verb = 'enable' then
  begin
    if (Node <> nil) and (Node.KernelId <> 0) and (DriverNow(Reader, Node) <> '') then
    begin
      Text := 'it has its driver';
      Exit(True);
    end;
    Result := Act(Reader, Node, DeviceActionBind, Value, 0, Text);
    if Result then
    begin
      Why := DriverNow(Reader, Node);
      if Why <> '' then
        Text := 'it has its driver (' + Why + ')'
      else if Text = '' then
        Text := 'no driver took it';
    end;
  end
  else if (Verb = 'bind') or (Verb = 'unbind-override') then
  begin
    if (Node <> nil) and (Node.Driver <> '') then
      Result := Act(Reader, Node, DeviceActionRebind, Value, 0, Text)
    else
      Result := Act(Reader, Node, DeviceActionBind, Value, 0, Text);
  end
  else if Verb = 'idle-power' then
  begin
    if Value = 'on' then
      Result := Act(Reader, Node, DeviceActionPowerPolicy, '', DevicePowerPolicyAllowIdle, Text)
    else
      Result := Act(Reader, Node, DeviceActionPowerPolicy, '', DevicePowerPolicyForbidIdle, Text);
  end
  else if Verb = 'wake' then
    Result := SetWake(Node, Value = 'on', Text)
  else if Verb = 'allow' then
  begin
    if not UidOf(Target, Uid) then
    begin
      Text := 'not a USB4 device (no unique ID)';
      Exit;
    end;
    Error := SetPlatformControl(PlatformControlUsb4Approve, Uid);
    Result := (Error = ErrorNone) or (Error = ErrorNotFound);
    if Error = ErrorNone then
      Text := 'its PCIe tunnel is allowed'
    else if Error = ErrorNotFound then
      Text := 'allowed when it is connected'
    else
      Text := StrPas(ErrorMessage(Error));
  end
  else if Verb = 'block' then
  begin
    Result := UidOf(Target, Uid);
    if Result then
      Text := 'not allowed from its next connection on (a tunnel up now stays until it is unplugged)'
    else
      Text := 'not a USB4 device (no unique ID)';
  end
  else if Verb = 'driver-disable' then
  begin
    Error := WriteModules('disable ' + Target);
    if Error <> ErrorNone then
    begin
      Text := 'the kernel refused: ' + StrPas(ErrorMessage(Error));
      Exit;
    end;
    Count := 0;
    if Tree <> nil then
      for Index := 0 to Tree.Count - 1 do
        if (Tree[Index].Driver = Target) and (Tree[Index].KernelId <> 0) and
           Act(Reader, Tree[Index], DeviceActionUnbind, '', 0, Why) then
          Inc(Count);
    Error := KeepDriverDisabled(Target, True);
    Result := True;
    Text := Format('disabled, %d devices unbound', [Count]);
    if Error <> ErrorNone then
      Text := Text + '; for this boot only (the boot options cannot be written: ' + StrPas(ErrorMessage(Error)) + ')';
  end
  else if Verb = 'driver-enable' then
  begin
    { The devices without a driver that it matches: the kernel offers
      them to it when it is enabled; one it did not take is bound here. }
    Waiting := TList.Create;
    try
      if Tree <> nil then
        for Index := 0 to Tree.Count - 1 do
          if (Tree[Index].KernelId <> 0) and (DriverNow(Reader, Tree[Index]) = '') then
            for Candidate := 0 to High(Tree[Index].Candidates) do
              if Tree[Index].Candidates[Candidate].Driver = Target then
              begin
                Waiting.Add(Tree[Index]);
                Break;
              end;
      Error := WriteModules('enable ' + Target);
      if Error <> ErrorNone then
      begin
        Text := 'the kernel refused: ' + StrPas(ErrorMessage(Error));
        Exit;
      end;
      Count := 0;
      for Index := 0 to Waiting.Count - 1 do
        if DriverNow(Reader, TDeviceNode(Waiting[Index])) = Target then
          Inc(Count)
        else if Act(Reader, TDeviceNode(Waiting[Index]), DeviceActionBind, Target, 0, Why) and
                (DriverNow(Reader, TDeviceNode(Waiting[Index])) = Target) then
          Inc(Count);
    finally
      Waiting.Free;
    end;
    Error := KeepDriverDisabled(Target, False);
    Result := True;
    Text := Format('enabled, %d devices bound again', [Count]);
    if Error <> ErrorNone then
      Text := Text + '; the boot options cannot be written: ' + StrPas(ErrorMessage(Error));
  end
  else
    Text := 'not an action that is kept: ' + Verb;
end;

function InstallDriverPackage(Reader: TDeviceManagerReader; const Path: string; out Text: string): LongInt;
const
  PkgProgram = '/bin/pkg';
var
  Arguments: array[0..3] of PChar;
  Status: LongInt;
  Arrived: Int64;
begin
  Text := '';
  Arguments[0] := PkgProgram;
  Arguments[1] := 'install';
  Arguments[2] := PChar(Path);
  Arguments[3] := nil;
  Status := RunProgram(PkgProgram, @Arguments[0]);
  if Status <> 0 then
  begin
    Text := Format('pkg install %s did not go through (%d)', [Path, Status]);
    Exit(ErrorIo);
  end;
  Result := WriteModules('reindex');
  if Result <> ErrorNone then
  begin
    Text := 'installed; the module index was not read again: ' + StrPas(ErrorMessage(Result));
    Exit;
  end;
  Arrived := 0;
  if (Reader <> nil) and (Reader.Rescan(0, Arrived) = ErrorNone) then
    Text := 'installed; the module index read again and the devices without a driver offered to it'
  else
    Text := 'installed; the module index read again (the rescan was not done: devices rescan)';
end;

function CarryOutDriverLine(Reader: TDeviceManagerReader; NodeId: QWord; const Line: string;
  out Text: string): LongInt;
var
  Words: TStringArray;
  Action: TAbiDeviceAction;
  Done: Boolean;
begin
  Text := '';
  Words := Trim(Line).Split([' '], TStringSplitOptions.ExcludeEmpty);
  { The module index read again (a driver package was installed). }
  if (Length(Words) = 1) and (Words[0] = 'reindex') then
  begin
    Result := WriteModules('reindex');
    if Result <> ErrorNone then
      Text := StrPas(ErrorMessage(Result));
    Exit;
  end;
  if Length(Words) < 2 then
    Exit(ErrorInvalidArgument);
  if Words[0] = 'install' then
    Exit(InstallDriverPackage(Reader, Trim(Copy(Trim(Line), 9, MaxInt)), Text));
  if Words[0] = 'forget' then
  begin
    if not ForgetRememberedDevice(DefaultBootHistoryFolder, Words[1]) then
    begin
      Text := 'cannot write ' + DefaultBootHistoryFolder;
      Exit(ErrorIo);
    end;
    Text := 'left out of the earlier boots from now on';
    Exit(ErrorNone);
  end;
  if Words[0] = 'trace' then
  begin
    if (Reader = nil) or (NodeId = 0) then
      Exit(ErrorNotFound);
    FillChar(Action, SizeOf(Action), 0);
    Action.NodeId := NodeId;
    Action.Action := DeviceActionTrace;
    if Words[1] = 'on' then
      Action.Count := 1
    else if Words[1] = 'clear' then
      Action.Count := 2
    else if Words[1] = 'off' then
      Action.Count := 0
    else
      Exit(ErrorInvalidArgument);
    Result := Reader.Control(ControlDevicesAction, Action, SizeOf(Action));
    if (Result = ErrorNone) and (Action.Done = 0) then
      Result := ErrorIo;
    Text := FieldText(Action.Reason);
    Exit;
  end;
  if Words[0] = 'health' then
  begin
    if Length(Words) < 3 then
      Exit(ErrorInvalidArgument);
    Result := RunHealthVerb(Reader, NodeId, Words[1], Words[2], Done, Text);
    if (Result = ErrorNone) and not Done then
      Result := ErrorIo;
    Exit;
  end;
  if (Words[0] <> 'load') and (Words[0] <> 'reload-image') and (Words[0] <> 'reload') and
     (Words[0] <> 'rollback') and (Words[0] <> 'check') and (Words[0] <> 'inject') and (Words[0] <> 'unload') then
    Exit(ErrorInvalidArgument);
  if ((Words[0] = 'check') and ((Length(Words) <> 3) or ((Words[2] <> 'on') and (Words[2] <> 'off')))) or
     ((Words[0] = 'inject') and (Length(Words) < 3)) then
    Exit(ErrorInvalidArgument);
  Result := WriteModules(Trim(Line));
  if Result <> ErrorNone then
    Text := StrPas(ErrorMessage(Result));
end;

function DoPersistentAction(Reader: TDeviceManagerReader; Tree: TDeviceTree; const Folder, Verb, Target, Value,
  Previous, Who: string; UndoOf: Integer; Automatic: Boolean; out Outcome: TPersistentOutcome): Boolean;
var
  Settings: TDeviceSettings;
  InverseVerb, InverseValue: string;
begin
  Outcome := Default(TPersistentOutcome);
  Settings := TDeviceSettings.Create;
  try
    Settings.LoadFromFolder(Folder);
    if not InverseOf(Settings, Verb, Target, Value, Previous, InverseVerb, InverseValue) then
    begin
      InverseVerb := '';
      InverseValue := '';
    end;
    Outcome.Done := CarryOutVerb(Reader, Tree, Verb, Target, Value, Outcome.Text);
    if not Outcome.Done then
      Exit(False);
    ApplyVerb(Settings, Verb, Target, Value);
    if not Settings.SaveToFolder(Folder) then
      Outcome.Text := Outcome.Text + '; for this boot only (' + Folder + ' cannot be written)';
  finally
    Settings.Free;
  end;
  Outcome.Entry.Time := FormatDateTime('yyyy-mm-dd hh:nn:ss', Now);
  Outcome.Entry.Who := Who;
  Outcome.Entry.Verb := Verb;
  Outcome.Entry.Target := Target;
  Outcome.Entry.Value := Value;
  Outcome.Entry.InverseVerb := InverseVerb;
  Outcome.Entry.InverseValue := InverseValue;
  Outcome.Entry.UndoOf := UndoOf;
  Outcome.Entry.Automatic := Automatic;
  Outcome.Entry.Note := Outcome.Text;
  Outcome.Entry.BootStart := BootStartNanoseconds;
  Outcome.Entry.Uptime := UptimeMilliseconds;
  AppendActionJournal(Folder, Outcome.Entry);
  Result := True;
end;

function UndoPersistentAction(Reader: TDeviceManagerReader; Tree: TDeviceTree; const Folder: string;
  Number: Integer; const Who: string; Automatic: Boolean; out Outcome: TPersistentOutcome): Boolean;
var
  Entries, Undoable: TDeviceActionEntries;
  Position: Integer;
  Entry: TDeviceActionEntry;
begin
  Outcome := Default(TPersistentOutcome);
  Entries := ReadActionJournal(Folder);
  if Number = 0 then
  begin
    Undoable := UndoableActions(Entries, 1);
    if Length(Undoable) = 0 then
    begin
      Outcome.Text := 'nothing to undo';
      Exit(False);
    end;
    Entry := Undoable[0];
  end
  else
  begin
    Position := FindAction(Entries, Number);
    if Position < 0 then
    begin
      Outcome.Text := Format('no action #%d in the journal', [Number]);
      Exit(False);
    end;
    Entry := Entries[Position];
    if Entry.UndoneBy <> 0 then
    begin
      Outcome.Text := Format('#%d was undone already (by #%d)', [Number, Entry.UndoneBy]);
      Exit(False);
    end;
    if Entry.InverseVerb = '' then
    begin
      Outcome.Text := Format('#%d cannot be undone', [Number]);
      if NotUndoableReason(Entry.Verb) <> '' then
        Outcome.Text := Outcome.Text + ': ' + NotUndoableReason(Entry.Verb);
      Exit(False);
    end;
  end;
  Result := DoPersistentAction(Reader, Tree, Folder, Entry.InverseVerb, Entry.Target, Entry.InverseValue,
    Entry.Value, Who, Entry.Number, Automatic, Outcome);
end;

function ApplyDeviceSettings(Reader: TDeviceManagerReader; Tree: TDeviceTree; const Folder: string;
  Lines: TStrings): Integer;
var
  Settings: TDeviceSettings;
  Index: Integer;
  Setting: TDeviceSetting;
  Node: TDeviceNode;
  Text: string;
  Done: Boolean;
  Verb: string;
begin
  Result := 0;
  Settings := TDeviceSettings.Create;
  try
    Settings.LoadFromFolder(Folder);
    for Index := 0 to Settings.Count - 1 do
    begin
      Setting := Settings.Item(Index);
      Node := Tree.Find(Setting.Target);
      Done := False;
      Text := '';
      case Setting.Kind of
        SettingDisabled:
          begin
            Verb := 'disable';
            if Node = nil then
              Text := 'not connected'
            else
              Done := CarryOutVerb(Reader, Tree, 'disable', Setting.Target, '', Text);
          end;
        SettingDriver:
          begin
            Verb := 'bind ' + Setting.Value;
            if Node = nil then
              Text := 'not connected'
            else if Node.Driver = Setting.Value then
            begin
              Done := True;
              Text := 'it has it';
            end
            else if Settings.ValueOf(SettingDisabled, Setting.Target) = '' then
              Done := CarryOutVerb(Reader, Tree, 'bind', Setting.Target, Setting.Value, Text);
          end;
        SettingIdlePower:
          begin
            Verb := 'idle-power ' + Setting.Value;
            if Node <> nil then
              Done := CarryOutVerb(Reader, Tree, 'idle-power', Setting.Target, Setting.Value, Text);
          end;
        SettingWake:
          begin
            Verb := 'wake ' + Setting.Value;
            if Node <> nil then
              Done := CarryOutVerb(Reader, Tree, 'wake', Setting.Target, Setting.Value, Text);
          end;
        SettingApproval, SettingDriverDisabled:
          { Approvals as the devices come (ApplyApprovals); a disabled
            driver is in driver.disable= already. }
          Continue;
      end;
      if Done then
        Inc(Result);
      if Lines <> nil then
        Lines.Add(Format('%s %s: %s', [Verb, Setting.Target, Text]));
    end;
  finally
    Settings.Free;
  end;
end;

function ApplyApprovals(const Folder: string; Lines: TStrings): Integer;
var
  Settings: TDeviceSettings;
  Router: TAbiUsb4Router;
  Index: Integer;
  Target: string;
begin
  Result := 0;
  Settings := TDeviceSettings.Create;
  try
    Settings.LoadFromFolder(Folder);
    Index := 0;
    while (Index < 256) and (ReadHardwareRecord(HardwareDataUsb4Router, Index, Router, SizeOf(Router)) = ErrorNone) do
    begin
      Target := 'usb4:' + LowerCase(IntToHex(Router.Uid, 16));
      if (Router.PciePending <> 0) and (Settings.ValueOf(SettingApproval, Target) = 'allow') and
         (SetPlatformControl(PlatformControlUsb4Approve, Router.Uid) = ErrorNone) then
      begin
        Inc(Result);
        if Lines <> nil then
          Lines.Add('allowed ' + Target + ': its PCIe tunnel is set up');
      end;
      Inc(Index);
    end;
  finally
    Settings.Free;
  end;
end;

function ProvisionalReason(constref Impact: TAbiDeviceAction; Remote: Boolean): string;
var
  Index: Integer;
  User: TAbiDeviceUser;
begin
  Result := '';
  if not (Impact.Action in [DeviceActionUnbind, DeviceActionRebind, DeviceActionBind]) then
    Exit;
  for Index := 0 to Integer(Impact.UserCount) - 1 do
  begin
    User := Impact.Users[Index];
    if User.Effect = DeviceUserHeld then
      Continue;
    if (User.Kind = DeviceUserInputDevice) and (User.Count > 0) then
      Exit('it stops ' + FieldText(User.Text) + ', an input device in use');
    if (User.Kind = DeviceUserClassDevice) and (Copy(FieldText(User.Name), 1, 7) = 'display') then
      Exit('it stops ' + FieldText(User.Text) + ', the display in use');
    if Remote and (User.Kind = DeviceUserNetworkInterface) and (Pos('link up', FieldText(User.Text)) > 0) then
      Exit('it stops ' + FieldText(User.Text) + ', which may carry this remote session');
  end;
end;

end.
