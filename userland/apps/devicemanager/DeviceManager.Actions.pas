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
  The Device Manager's actions on the device chosen (stage M3 of
  docs/architecture/driver-framework-device-manager.md): Disable (its
  driver stopped and taken away), Enable (the best driver bound),
  Restart (stopped and started with the same driver) and Rebind
  (stopped, then the best match bound again); and on the module of its
  driver (migration phase 7, driver-framework-recovery.md, "As built
  (phase 7)"): Reload Driver Module (a new copy of the module replaces
  the running one, every device of it moved with its requests held,
  rolled back if one does not start) and Unload Driver Module (its
  devices let go, its memory freed once nothing points into it).

  Reset Device (M3, the recovery ladder's resets: driver-framework-
  recovery.md) restarts the driver around a reset of the device: the
  function's own (FLR, a USB port reset) or, for a PCI function, its
  bridge's secondary bus reset. Eject (Safely Remove, M3) is for a USB
  device or a card behind a hot plug slot: the volumes of its disks
  unmounted (Sys.SafeRemoval), their caches flushed, its driver stopped
  with a shutdown and the slot powered off (DEVICE-STOPPED/EJECTED); a
  volume in use stops it, named. Scan for Hardware Changes looks behind
  the hot plug ports again and offers the devices without a driver to
  the drivers (ControlDevicesRescan); it says "action rescan done N".

  Disable and Enable are kept for the next boots and journalled with
  their inverse (Devices.PersistentActions: /var/lib/drivers); one that
  could cost control of the machine (the keyboard the console reads,
  the display in use) is kept only if Keep is pressed within 15 s
  (Controls.KeepChangesDialog), else undone by itself. Edit > Undo
  undoes the newest kept action, its submenu the last few (RunUndo):
  each an action of its own with its impact shown first; it says
  "undo #N done", "undo #N not done: TEXT" or "undo #N cancelled", and
  "action KEY ID kept" or "action KEY ID reverted" after the countdown.

  Each first asks the device manager what it would affect (a dry run,
  which anyone may make) and shows it: the devices it reaches, the
  class devices' users and what happens to each (waits, fails, goes).
  A device that cannot stop says why and nothing is offered; one the
  device manager does only with force (the system volume's disk) is
  not done here at all (devices --force, as root, is for that). Then,
  asked to go on, root acts at once and anyone else as an administrator
  through the system settings service (SystemRequestDeviceAction,
  their password asked once).

  A module action first asks whether the module may change (a dry run)
  and shows the refusal (the system volume's driver, a library in use,
  a driver that cannot stop), else asks to go on; root acts at once and
  anyone else through the system settings service
  (SystemRequestModuleAction). It says "module KEY ID NAME: done",
  "... refused: TEXT", "... not done: TEXT" or "... cancelled".

  Says "action KEY ID SEVERITY affected N users N" after the dry run,
  then "action KEY ID done", "action KEY ID not done: TEXT",
  "action KEY ID refused: TEXT" or "action KEY ID cancelled".
}
unit DeviceManager.Actions;

{$mode objfpc}
{$H+}

interface

uses
  Windowing.Windows,
  Devices.Model,
  Devices.Source;

type
  TDeviceManagerAction = (ActionDisable, ActionEnable, ActionRestart, ActionRebind, ActionReset, ActionEject,
    ActionReloadModule, ActionUnloadModule, ActionAllowIdle, ActionKeepUp, ActionRescan, ActionLoadModule,
    ActionRestartModule, ActionRollbackModule, ActionHealth, ActionCheckDriver, ActionInjectFaults,
    ActionTraceDevice, ActionDisableDriver, ActionEnableDriver, ActionForget, ActionAllowDevice, ActionBlockDevice,
    ActionInstallDriver);

function ActionKey(Kind: TDeviceManagerAction): string;
{ The action's key from the command line ("restart"), True if known. }
function ActionOfKey(const Key: string; out Kind: TDeviceManagerAction): Boolean;
{ Whether Kind makes sense for Node now (Enable for one without a
  driver, the others for one with one). }
function ActionFits(Node: TDeviceNode; Kind: TDeviceManagerAction): Boolean;
{ Does Kind to Node as described above; True if it was done. Rescan
  takes no node (nil). }
function RunDeviceAction(Owner: TWindow; Source: TDeviceSource; Tree: TDeviceTree; Node: TDeviceNode;
  Kind: TDeviceManagerAction): Boolean;
{ Undoes kept action Number (0: the newest), after showing it. }
function RunUndo(Owner: TWindow; Source: TDeviceSource; Tree: TDeviceTree; Number: Integer): Boolean;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Classes,
  Sys.SystemSettings,
  Sys.SafeRemoval,
  Controls.MessageBoxes,
  Controls.KeepChangesDialog,
  Devices.DeviceSettings,
  Devices.PersistentActions,
  SystemPanels.Administrator,
  DeviceManager.DriverActions,
  DeviceManager.Output;

{ PENDING ABI: the Device Manager's M3 to M6 additions until
  Abi.Devices.inc has them (the commit marked ABI-DEPENDENT removes
  this). }
{$include PendingManagerAbi.inc}

const
  Keys: array[TDeviceManagerAction] of string = ('disable', 'enable', 'restart', 'rebind', 'reset', 'eject',
    'reload-module', 'unload-module', 'power-auto', 'power-on', 'rescan', 'load-module', 'restart-module',
    'rollback-module', 'health', 'check-driver', 'inject', 'trace', 'disable-driver', 'enable-driver', 'forget',
    'allow', 'block', 'install-driver');
  Titles: array[TDeviceManagerAction] of string = ('Disable Device', 'Enable Device', 'Restart Device',
    'Rebind Driver', 'Reset Device', 'Safely Remove', 'Swap Driver Module', 'Unload Driver Module',
    'Allow Idle Power-Down', 'Keep Powered Up', 'Scan for Hardware Changes', 'Load Driver Module',
    'Restart Driver Module', 'Roll Back Driver Module', 'Health Reporter', 'Checking Mode', 'Fault Injection',
    'Trace Ring', 'Disable Driver', 'Enable Driver', 'Forget Device', 'Allow Device', 'Block Device',
    'Install Driver Package');
  GoCaptions: array[TDeviceManagerAction] of string = ('&Disable', '&Enable', '&Restart', 'Re&bind', '&Reset',
    '&Eject', '&Swap', '&Unload', '&Allow', '&Keep Up', '&Scan', '&Load', '&Restart', '&Roll Back', '&Go', '&Go',
    '&Go', '&Go', '&Disable', '&Enable', '&Forget', '&Allow', '&Block', '&Install');
  KernelActions: array[TDeviceManagerAction] of LongWord = (DeviceActionUnbind, DeviceActionBind,
    DeviceActionRestart, DeviceActionRebind, DeviceActionReset, DeviceActionEject, ModuleActionReload,
    ModuleActionUnload, DeviceActionPowerPolicy, DeviceActionPowerPolicy, 0, ModuleActionLoad, ModuleActionReload,
    ModuleActionRollback, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0);

function ActionKey(Kind: TDeviceManagerAction): string;
begin
  Result := Keys[Kind];
end;

function ActionOfKey(const Key: string; out Kind: TDeviceManagerAction): Boolean;
var
  Candidate: TDeviceManagerAction;
begin
  for Candidate := Low(TDeviceManagerAction) to High(TDeviceManagerAction) do
    if Keys[Candidate] = Key then
    begin
      Kind := Candidate;
      Exit(True);
    end;
  Kind := ActionRestart;
  Result := False;
end;

function ActionFits(Node: TDeviceNode; Kind: TDeviceManagerAction): Boolean;
begin
  { Loading a module of the index, installing a package and rescanning
    are for the machine, not the device chosen. }
  if Kind in [ActionRescan, ActionInstallDriver, ActionLoadModule] then
    Exit(True);
  if Kind = ActionForget then
    Exit((Node <> nil) and Node.Remembered);
  if Kind in [ActionAllowDevice, ActionBlockDevice] then
    Exit((Node <> nil) and (Node.KernelId <> 0) and (Node.Bus in [BusUsb4, BusPci]) and
      (Node.PropertyValue('Unique ID') <> ''));
  if Kind = ActionEnableDriver then
    Exit((Node <> nil) and (Node.KernelId <> 0) and (Node.StatusCode = 'DEVICE-DISABLED/DRIVER-DISABLED'));
  Result := (Node <> nil) and (Node.KernelId <> 0);
  if not Result then
    Exit;
  if Kind = ActionEnable then
    Result := Node.Driver = ''
  else if Kind in [ActionRestartModule, ActionRollbackModule, ActionCheckDriver, ActionInjectFaults] then
    Result := (Node.Driver <> '') and not Node.DriverImplied and (Node.DriverMode <> 'user')
  else if Kind in [ActionHealth, ActionTraceDevice] then
    Result := (Node.Driver <> '') and not Node.DriverImplied
  else if Kind = ActionAllowIdle then
    Result := Node.Power.Known and ((Node.Power.Flags and DevicePowerListed) <> 0) and
      ((Node.Power.Flags and DevicePowerAllowed) = 0)
  else if Kind = ActionKeepUp then
    Result := Node.Power.Known and ((Node.Power.Flags and DevicePowerListed) <> 0) and
      ((Node.Power.Flags and DevicePowerAllowed) <> 0)
  else if Kind = ActionEject then
    { The device manager decides (a function behind a hot plug slot is
      removable too); these are the likely ones. }
    Result := (Node.Driver <> '') and ((Node.Bus in [BusUsb, BusUsb4]) or Node.HotPlugged or
      (Node.Bus = BusPci))
  else
    Result := Node.Driver <> '';
end;

{ The power policy: no impact to show (nothing stops); kept for the
  next boots and journalled (Edit > Undo); root at once, anyone else
  through the system settings service (allowing idle power-down needs
  no password there). Says "action KEY ID done" or "... not done:
  TEXT". }
function RunPowerPolicy(Owner: TWindow; Source: TDeviceSource; Tree: TDeviceTree; Node: TDeviceNode;
  Kind: TDeviceManagerAction): Boolean;
var
  Request: TSystemSettingsRequest;
  Error: LongInt;
  Prefix, Value, Previous: string;
  Outcome: TPersistentOutcome;
begin
  Prefix := Format('action %s %s', [Keys[Kind], Node.Id]);
  if RunningAsRoot then
  begin
    if (Source = nil) or (Source.DeviceManager = nil) then
    begin
      Say(Prefix + ' not done: ' + RefusalText(ErrorNotFound));
      Exit(False);
    end;
    if Kind = ActionAllowIdle then
    begin
      Value := 'on';
      Previous := 'off';
    end
    else
    begin
      Value := 'off';
      Previous := 'on';
    end;
    Result := DoPersistentAction(Source.DeviceManager, Tree, DefaultDriverStateFolder, 'idle-power', Node.Id, Value,
      Previous, CurrentUserName, 0, False, Outcome);
    if Result then
      Say(Format('%s done (#%d)', [Prefix, Outcome.Entry.Number]))
    else
      Say(Prefix + ' not done: ' + Outcome.Text);
    Exit;
  end;
  Request := NewSystemSettingsRequest(SystemRequestDeviceAction);
  Request.ProcessId := Node.KernelId;
  Request.PlatformValue := DeviceActionPowerPolicy;
  if Kind = ActionAllowIdle then
    SetRequestText(Request.Text, 'auto')
  else
    SetRequestText(Request.Text, 'on');
  Error := SendAsAdministrator(Owner, Request);
  Result := Error = ErrorNone;
  if Result then
    Say(Prefix + ' done')
  else if Error = ErrorInterrupted then
    Say(Prefix + ' cancelled')
  else
  begin
    Say(Prefix + ' not done: ' + RefusalText(Error));
    ShowMessageBox(Titles[Kind], 'The power policy could not be changed.'#10 + RefusalText(Error), MessageOk,
      SignError, Owner);
  end;
end;

function Chars(const Text: array of Char): string;
begin
  Result := StrPas(PChar(@Text[0]));
end;

function SeverityKey(Severity: LongWord): string;
begin
  case Severity of
    DeviceImpactNone: Result := 'none';
    DeviceImpactNotice: Result := 'notice';
    DeviceImpactWarning: Result := 'warning';
    DeviceImpactForcedOnly: Result := 'forced-only';
  else
    Result := 'refused';
  end;
end;

function RelationText(Relation: LongWord): string;
begin
  case Relation of
    DeviceAffectedChild: Result := 'Below it: ';
    DeviceAffectedConsumer: Result := 'Depends on it: ';
  else
    Result := '';
  end;
end;

function EffectText(Effect: LongWord): string;
begin
  case Effect of
    DeviceUserHeld: Result := 'waits for its driver to come back';
    DeviceUserFailed: Result := 'fails until a driver is bound again';
    DeviceUserRemoved: Result := 'goes away and comes back as new';
  else
    Result := 'is affected';
  end;
end;

{ What the dry run found, as the box shows it. }
function ImpactText(constref Action: TAbiDeviceAction): string;
var
  Index: Integer;
  Line: string;
begin
  Result := 'This affects:';
  for Index := 0 to Integer(Action.AffectedCount) - 1 do
  begin
    Line := RelationText(Action.Affected[Index].Relation) + Chars(Action.Affected[Index].Location);
    if Action.Affected[Index].Driver[0] <> #0 then
      Line := Line + ' (' + Chars(Action.Affected[Index].Driver) + ')';
    if Action.Affected[Index].CanStop = 0 then
      Line := Line + ', which cannot stop yet';
    Result := Result + LineEnding + '  ' + Line;
  end;
  if Action.UserCount > 0 then
  begin
    Result := Result + LineEnding + LineEnding + 'What uses it:';
    for Index := 0 to Integer(Action.UserCount) - 1 do
      Result := Result + LineEnding + '  ' + Chars(Action.Users[Index].Text) + ': ' +
        EffectText(Action.Users[Index].Effect) + '.';
  end;
  if Action.Reason[0] <> #0 then
    Result := Result + LineEnding + LineEnding + Chars(Action.Reason);
end;

function AskDeviceManager(Source: TDeviceSource; var Action: TAbiDeviceAction): LongInt;
begin
  if (Source = nil) or (Source.DeviceManager = nil) then
    Exit(ErrorNotFound);
  Result := Source.DeviceManager.Control(ControlDevicesAction, Action, SizeOf(Action));
end;

{ Root: at once; anyone else: through the system settings service. }
function CarryOut(Owner: TWindow; Source: TDeviceSource; var Action: TAbiDeviceAction; out Failure: string): Boolean;
var
  Request: TSystemSettingsRequest;
  Error: LongInt;
begin
  Failure := '';
  if RunningAsRoot then
  begin
    Action.Flags := 0;
    Error := AskDeviceManager(Source, Action);
    Result := (Error = ErrorNone) and (Action.Done <> 0);
    if Error <> ErrorNone then
      Failure := RefusalText(Error)
    else if not Result then
      Failure := Chars(Action.Reason);
    Exit;
  end;
  Request := NewSystemSettingsRequest(SystemRequestDeviceAction);
  Request.ProcessId := Action.NodeId;
  Request.PlatformValue := Action.Action;
  if Action.Action = DeviceActionReset then
  begin
    if Action.ResetKind = DeviceResetBus then
      SetRequestText(Request.Text, 'bus')
    else
      SetRequestText(Request.Text, 'flr');
  end
  else
    SetRequestText(Request.Text, Chars(Action.Driver));
  Error := SendAsAdministrator(Owner, Request);
  Result := Error = ErrorNone;
  if Error = ErrorInterrupted then
    Failure := 'cancelled'
  else if not Result then
    Failure := RefusalText(Error);
end;

function AskAboutModule(Source: TDeviceSource; var Action: TAbiModuleAction): LongInt;
begin
  if (Source = nil) or (Source.DeviceManager = nil) then
    Exit(ErrorNotFound);
  Result := Source.DeviceManager.Control(ControlDevicesModuleAction, Action, SizeOf(Action));
end;

function OutcomeWords(Outcome: LongWord): string;
begin
  case Outcome of
    ModuleOutcomeDone: Result := 'done';
    ModuleOutcomeKept: Result := 'done (its memory is kept: something still points into it)';
    ModuleOutcomeRolledBack: Result := 'rolled back to the running copy';
    ModuleOutcomeRefused: Result := 'refused';
    ModuleOutcomeNotLoaded: Result := 'not a module''s driver';
  else
    Result := 'failed';
  end;
end;

{ The module of Node's driver: asked whether it may change, then
  changed. }
function RunModuleChange(Owner: TWindow; Source: TDeviceSource; Node: TDeviceNode;
  Kind: TDeviceManagerAction): Boolean;
var
  Action: TAbiModuleAction;
  Options: TChoiceBoxOptions;
  Request: TSystemSettingsRequest;
  Error: LongInt;
  Prefix: string;
  ModuleName: string;
begin
  Result := False;
  Prefix := Format('module %s %s', [Keys[Kind], Node.Id]);
  FillChar(Action, SizeOf(Action), 0);
  Action.Action := KernelActions[Kind];
  Action.Flags := ModuleActionDryRun or ModuleActionOfNode;
  Action.Count := LongWord(Node.KernelId);
  Error := AskAboutModule(Source, Action);
  if Error <> ErrorNone then
  begin
    Say(Prefix + ' refused: ' + RefusalText(Error));
    ShowMessageBox(Titles[Kind], 'The device manager did not answer: ' + RefusalText(Error), MessageOk, SignError,
      Owner);
    Exit;
  end;
  ModuleName := Chars(Action.Name);
  if Action.Outcome <> ModuleOutcomeDone then
  begin
    Say(Prefix + ' ' + ModuleName + ' refused: ' + Chars(Action.Reason));
    ShowMessageBox(Titles[Kind], 'The driver module of ' + Node.Name + ' (' + ModuleName + ') cannot change now:' +
      LineEnding + LineEnding + Chars(Action.Reason), MessageOk, SignWarning, Owner);
    Exit;
  end;
  SetLength(Options.Captions, 2);
  Options.Captions[0] := GoCaptions[Kind];
  Options.Captions[1] := 'Cancel';
  Options.CancelIndex := 1;
  Options.CheckBoxText := '';
  Options.Checked := False;
  Options.OnShowing := nil;
  Prefix := Prefix + ' ' + ModuleName;
  if ShowChoiceBox(Titles[Kind], Titles[Kind] + ': ' + ModuleName + ', the driver module of ' + Node.Name +
     LineEnding + LineEnding + 'Every device it drives stops while it changes; their requests wait.', Options,
     SignQuestion, Owner) <> 0 then
  begin
    Say(Prefix + ': cancelled');
    Exit;
  end;
  if RunningAsRoot then
  begin
    Action.Flags := ModuleActionOfNode;
    Action.Count := LongWord(Node.KernelId);
    Error := AskAboutModule(Source, Action);
    Result := (Error = ErrorNone) and (Action.Outcome in [ModuleOutcomeDone, ModuleOutcomeKept]);
    if Error <> ErrorNone then
      Say(Prefix + ': not done: ' + RefusalText(Error))
    else
      Say(Prefix + ': ' + OutcomeWords(Action.Outcome) + ' ' + Chars(Action.Reason));
    if not Result then
      ShowMessageBox(Titles[Kind], Titles[Kind] + ' did not go through: ' + OutcomeWords(Action.Outcome) + LineEnding +
        LineEnding + Chars(Action.Reason), MessageOk, SignError, Owner);
    Exit;
  end;
  Request := NewSystemSettingsRequest(SystemRequestModuleAction);
  Request.ProcessId := Node.KernelId;
  Request.PlatformValue := KernelActions[Kind];
  Error := SendAsAdministrator(Owner, Request);
  Result := Error = ErrorNone;
  if Result then
    Say(Prefix + ': done')
  else if Error = ErrorInterrupted then
    Say(Prefix + ': cancelled')
  else
  begin
    Say(Prefix + ': not done: ' + RefusalText(Error));
    ShowMessageBox(Titles[Kind], Titles[Kind] + ' did not go through: ' + RefusalText(Error), MessageOk, SignError,
      Owner);
  end;
end;

{ Scan for Hardware Changes: root at once, anyone else through the
  system settings service. }
function RunRescan(Owner: TWindow; Source: TDeviceSource): Boolean;
var
  Request: TSystemSettingsRequest;
  Arrived: Int64;
  Error: LongInt;
begin
  Arrived := 0;
  if RunningAsRoot then
  begin
    if (Source = nil) or (Source.DeviceManager = nil) then
      Error := ErrorNotFound
    else
      Error := Source.DeviceManager.Rescan(0, Arrived);
  end
  else
  begin
    Request := NewSystemSettingsRequest(SystemRequestDeviceAction);
    Request.PlatformValue := SystemDeviceRescan;
    Error := SendAsAdministrator(Owner, Request);
  end;
  Result := Error = ErrorNone;
  if Result then
    Say(Format('action rescan done %d', [Arrived]))
  else if Error = ErrorInterrupted then
    Say('action rescan cancelled')
  else
  begin
    Say('action rescan not done: ' + RefusalText(Error));
    ShowMessageBox(Titles[ActionRescan], 'The buses could not be scanned: ' + RefusalText(Error), MessageOk,
      SignError, Owner);
  end;
end;

{ Eject as root: the volumes the dry run lists unmounted here, then the
  impact read again (a volume in use stops it). Anyone else: the system
  settings service unmounts them. False with Failure set if it stops. }
function UnmountForEject(Source: TDeviceSource; var Action: TAbiDeviceAction; out Failure: string): Boolean;
var
  Unmounted: TStringList;
  Line: string;
begin
  Failure := '';
  if not RunningAsRoot then
    Exit(True);
  Unmounted := TStringList.Create;
  try
    Failure := UnmountVolumesForRemoval(Action, Unmounted);
    for Line in Unmounted do
      Say('unmounted ' + Line);
  finally
    Unmounted.Free;
  end;
  Result := Failure = '';
  if Result then
  begin
    Action.Flags := DeviceActionDryRun;
    if AskDeviceManager(Source, Action) <> ErrorNone then
      Exit(False);
    Result := Action.Severity < DeviceImpactRefused;
    if not Result then
      Failure := Chars(Action.Reason);
  end;
end;

procedure SayLine(const Text: string);
begin
  Say(Text);
end;

{ The kept action just made (Number, 0: the newest) undone by itself:
  root at once, anyone else through the system settings service. }
function UndoAutomatically(Owner: TWindow; Source: TDeviceSource; Tree: TDeviceTree; Number: Integer): Boolean;
var
  Outcome: TPersistentOutcome;
  Request: TSystemSettingsRequest;
begin
  if RunningAsRoot then
    Exit(UndoPersistentAction(Source.DeviceManager, Tree, DefaultDriverStateFolder, Number, CurrentUserName, True,
      Outcome));
  Request := NewSystemSettingsRequest(SystemRequestDeviceAction);
  Request.PlatformValue := SystemDeviceUndo;
  Request.ProcessId := QWord(Number);
  SetRequestText(Request.Text, 'auto');
  Result := SendAsAdministrator(Owner, Request) = ErrorNone;
end;

{ Disable and Enable, kept: root here, anyone else through the system
  settings service (which keeps them too); then the countdown when it
  could cost control of the machine. }
function Persist(Owner: TWindow; Source: TDeviceSource; Tree: TDeviceTree; Node: TDeviceNode;
  Kind: TDeviceManagerAction; var Action: TAbiDeviceAction; out Failure: string): Boolean;
var
  Outcome: TPersistentOutcome;
  Verb: string;
  Number: Integer;
  Prefix: string;
  Keep: TKeepChangesOptions;
  Provisional: string;
begin
  Prefix := Format('action %s %s', [Keys[Kind], Node.Id]);
  Provisional := ProvisionalReason(Action, False);
  Number := 0;
  if RunningAsRoot then
  begin
    if Kind = ActionDisable then
      Verb := 'disable'
    else
      Verb := 'enable';
    Result := DoPersistentAction(Source.DeviceManager, Tree, DefaultDriverStateFolder, Verb, Node.Id, '', '',
      CurrentUserName, 0, False, Outcome);
    Failure := Outcome.Text;
    Number := Outcome.Entry.Number;
  end
  else
    Result := CarryOut(Owner, Source, Action, Failure);
  if not Result or (Provisional = '') then
    Exit;
  Say(Prefix + ' provisional: ' + Provisional);
  Keep := DefaultKeepChangesOptions(Titles[Kind], 'Keep this change? ' + Provisional + '.');
  Keep.Say := @SayLine;
  if AskToKeepChanges(Owner, Keep) then
    Say(Prefix + ' kept')
  else if UndoAutomatically(Owner, Source, Tree, Number) then
  begin
    Say(Prefix + ' reverted');
    Failure := 'reverted: not kept within the time';
    Result := False;
  end
  else
    Say(Prefix + ' not reverted: the undo failed');
end;

function RunUndo(Owner: TWindow; Source: TDeviceSource; Tree: TDeviceTree; Number: Integer): Boolean;
var
  Entries, Undoable: TDeviceActionEntries;
  Entry: TDeviceActionEntry;
  Position: Integer;
  Options: TChoiceBoxOptions;
  Outcome: TPersistentOutcome;
  Request: TSystemSettingsRequest;
  Error: LongInt;
  Prefix: string;
  Impact: TAbiDeviceAction;
  Node: TDeviceNode;
  Text: string;
begin
  Result := False;
  Entries := ReadActionJournal(DefaultDriverStateFolder);
  if Number = 0 then
  begin
    Undoable := UndoableActions(Entries, 1);
    if Length(Undoable) = 0 then
    begin
      Say('undo nothing');
      Exit;
    end;
    Entry := Undoable[0];
  end
  else
  begin
    Position := FindAction(Entries, Number);
    if Position < 0 then
    begin
      Say(Format('undo #%d not done: no such action', [Number]));
      Exit;
    end;
    Entry := Entries[Position];
  end;
  Prefix := Format('undo #%d', [Entry.Number]);
  Text := 'Undo ' + ActionText(Entry) + '?' + LineEnding + LineEnding + 'This does: ' + UndoText(Entry) + '.';
  { Its own impact, where it stops or binds a driver. }
  Node := nil;
  if Tree <> nil then
    Node := Tree.Find(Entry.Target);
  if (Node <> nil) and (Node.KernelId <> 0) and ((Entry.InverseVerb = 'disable') or (Entry.InverseVerb = 'enable') or
     (Entry.InverseVerb = 'bind') or (Entry.InverseVerb = 'unbind-override')) then
  begin
    FillChar(Impact, SizeOf(Impact), 0);
    Impact.NodeId := Node.KernelId;
    if Entry.InverseVerb = 'disable' then
      Impact.Action := DeviceActionUnbind
    else if Node.Driver <> '' then
      Impact.Action := DeviceActionRebind
    else
      Impact.Action := DeviceActionBind;
    Impact.Flags := DeviceActionDryRun;
    if AskDeviceManager(Source, Impact) = ErrorNone then
    begin
      Say(Format('%s %s affected %d users %d', [Prefix, SeverityKey(Impact.Severity), Impact.AffectedCount,
        Impact.UserCount]));
      Text := Text + LineEnding + LineEnding + ImpactText(Impact);
    end;
  end;
  SetLength(Options.Captions, 2);
  Options.Captions[0] := '&Undo';
  Options.Captions[1] := 'Cancel';
  Options.CancelIndex := 1;
  Options.CheckBoxText := '';
  Options.Checked := False;
  Options.OnShowing := nil;
  if ShowChoiceBox('Undo', Text, Options, SignQuestion, Owner) <> 0 then
  begin
    Say(Prefix + ' cancelled');
    Exit;
  end;
  if RunningAsRoot then
  begin
    Result := UndoPersistentAction(Source.DeviceManager, Tree, DefaultDriverStateFolder, Entry.Number,
      CurrentUserName, False, Outcome);
    Text := Outcome.Text;
  end
  else
  begin
    Request := NewSystemSettingsRequest(SystemRequestDeviceAction);
    Request.PlatformValue := SystemDeviceUndo;
    Request.ProcessId := QWord(Entry.Number);
    Error := SendAsAdministrator(Owner, Request);
    Result := Error = ErrorNone;
    Text := RefusalText(Error);
    if Error = ErrorInterrupted then
    begin
      Say(Prefix + ' cancelled');
      Exit;
    end;
  end;
  if Result then
    Say(Prefix + ' done')
  else
  begin
    Say(Prefix + ' not done: ' + Text);
    ShowMessageBox('Undo', 'The undo did not go through: ' + Text, MessageOk, SignError, Owner);
  end;
end;

function RunDeviceAction(Owner: TWindow; Source: TDeviceSource; Tree: TDeviceTree; Node: TDeviceNode;
  Kind: TDeviceManagerAction): Boolean;
var
  Action: TAbiDeviceAction;
  Options: TChoiceBoxOptions;
  Error: LongInt;
  Failure: string;
  Prefix: string;
  Volumes: TStringList;
  Unmounts: string;
  Pressed: LongInt;
begin
  Result := False;
  if Kind = ActionRescan then
    Exit(RunRescan(Owner, Source));
  if Kind in [ActionReloadModule, ActionUnloadModule] then
    Exit(RunModuleChange(Owner, Source, Node, Kind));
  if Kind in [ActionAllowIdle, ActionKeepUp] then
    Exit(RunPowerPolicy(Owner, Source, Tree, Node, Kind));
  case Kind of
    ActionLoadModule: Exit(RunLoadModule(Owner, Source, Node, Keys[Kind]));
    ActionRestartModule: Exit(RunModuleCopyChange(Owner, Source, Node, False, Keys[Kind]));
    ActionRollbackModule: Exit(RunModuleCopyChange(Owner, Source, Node, True, Keys[Kind]));
    ActionHealth: Exit(RunHealthReporterAction(Owner, Source, Node, Keys[Kind]));
    ActionCheckDriver: Exit(RunCheckingSwitch(Owner, Source, Node, Keys[Kind]));
    ActionInjectFaults: Exit(RunFaultInjection(Owner, Source, Node, Keys[Kind]));
    ActionTraceDevice: Exit(RunTraceSwitch(Owner, Source, Node, Keys[Kind]));
    ActionDisableDriver, ActionEnableDriver, ActionAllowDevice, ActionBlockDevice:
      Exit(RunKeptDriverAction(Owner, Source, Tree, Node, Keys[Kind], Titles[Kind]));
    ActionForget: Exit(RunForget(Owner, Source, Node, Keys[Kind]));
    ActionInstallDriver: Exit(RunInstallDriver(Owner, Source, Node, Keys[Kind]));
  end;
  Prefix := Format('action %s %s', [Keys[Kind], Node.Id]);
  FillChar(Action, SizeOf(Action), 0);
  Action.NodeId := Node.KernelId;
  Action.Action := KernelActions[Kind];
  Action.ResetKind := DeviceResetFunction;
  Action.Flags := DeviceActionDryRun;
  Error := AskDeviceManager(Source, Action);
  if Error <> ErrorNone then
  begin
    Say(Prefix + ' refused: ' + RefusalText(Error));
    ShowMessageBox(Titles[Kind], 'The device manager did not answer: ' + RefusalText(Error), MessageOk, SignError,
      Owner);
    Exit;
  end;
  Say(Format('%s %s affected %d users %d', [Prefix, SeverityKey(Action.Severity), Action.AffectedCount,
    Action.UserCount]));
  { Eject refused only for its mounted volumes: offered with them
    unmounted first. }
  Unmounts := '';
  if (Kind = ActionEject) and (Action.Severity = DeviceImpactRefused) then
  begin
    Volumes := MountedVolumesOf(Action);
    if Volumes.Count > 0 then
    begin
      Unmounts := StringReplace(Trim(Volumes.Text), LineEnding, ', ', [rfReplaceAll]);
      Action.Severity := DeviceImpactWarning;
      Action.Reason[0] := #0;
      Say(Prefix + ' unmounts ' + Unmounts);
    end;
    Volumes.Free;
  end;
  if Action.Severity = DeviceImpactRefused then
  begin
    Say(Prefix + ' refused: ' + Chars(Action.Reason));
    ShowMessageBox(Titles[Kind], Node.Name + ' cannot be changed now:' + LineEnding + LineEnding +
      Chars(Action.Reason), MessageOk, SignWarning, Owner);
    Exit;
  end;
  if Action.Severity = DeviceImpactForcedOnly then
  begin
    { The system volume's disk, above all: not from here. }
    Say(Prefix + ' refused: ' + Chars(Action.Reason));
    ShowMessageBox(Titles[Kind], Node.Name + ' is protected: ' + Chars(Action.Reason) + LineEnding + LineEnding +
      'The system needs it while it runs. Only "devices --force", as root, would go on.', MessageOk, SignWarning,
      Owner);
    Exit;
  end;
  { Reset of a PCI function: its own reset, or its bridge's secondary
    bus reset (what shares the bus resets too). }
  if (Kind = ActionReset) and (Node.Bus = BusPci) then
  begin
    SetLength(Options.Captions, 3);
    Options.Captions[0] := GoCaptions[Kind];
    Options.Captions[1] := 'Reset the &Bus';
    Options.Captions[2] := 'Cancel';
    Options.CancelIndex := 2;
  end
  else
  begin
    SetLength(Options.Captions, 2);
    Options.Captions[0] := GoCaptions[Kind];
    Options.Captions[1] := 'Cancel';
    Options.CancelIndex := 1;
  end;
  Options.CheckBoxText := '';
  Options.Checked := False;
  Options.OnShowing := nil;
  if Unmounts <> '' then
    Unmounts := LineEnding + LineEnding + 'Unmounted first: ' + Unmounts + '.';
  Pressed := ShowChoiceBox(Titles[Kind], Titles[Kind] + ': ' + Node.Name + LineEnding + LineEnding +
    ImpactText(Action) + Unmounts, Options, SignQuestion, Owner);
  if Pressed = Options.CancelIndex then
  begin
    Say(Prefix + ' cancelled');
    Exit;
  end;
  if (Kind = ActionReset) and (Pressed = 1) then
  begin
    Action.ResetKind := DeviceResetBus;
    Say(Prefix + ' kind bus');
  end;
  if (Kind = ActionEject) and (Unmounts <> '') and not UnmountForEject(Source, Action, Failure) then
  begin
    Say(Prefix + ' not done: ' + Failure);
    ShowMessageBox(Titles[Kind], Node.Name + ' cannot be removed safely now:' + LineEnding + LineEnding + Failure,
      MessageOk, SignWarning, Owner);
    Exit;
  end;
  if Kind in [ActionDisable, ActionEnable] then
    Result := Persist(Owner, Source, Tree, Node, Kind, Action, Failure)
  else
    Result := CarryOut(Owner, Source, Action, Failure);
  if Result then
  begin
    Say(Prefix + ' done');
    if Kind = ActionEject then
      ShowMessageBox(Titles[Kind], Node.Name + ' can be unplugged now.', MessageOk, SignInformation, Owner);
  end
  else
  begin
    Say(Prefix + ' not done: ' + Failure);
    if Failure <> 'cancelled' then
      ShowMessageBox(Titles[Kind], Titles[Kind] + ' did not go through: ' + Failure, MessageOk, SignError, Owner);
  end;
end;

end.
