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
  TDeviceManagerAction = (ActionDisable, ActionEnable, ActionRestart, ActionRebind, ActionReloadModule,
    ActionUnloadModule, ActionAllowIdle, ActionKeepUp);

function ActionKey(Kind: TDeviceManagerAction): string;
{ The action's key from the command line ("restart"), True if known. }
function ActionOfKey(const Key: string; out Kind: TDeviceManagerAction): Boolean;
{ Whether Kind makes sense for Node now (Enable for one without a
  driver, the others for one with one). }
function ActionFits(Node: TDeviceNode; Kind: TDeviceManagerAction): Boolean;
{ Does Kind to Node as described above; True if it was done. }
function RunDeviceAction(Owner: TWindow; Source: TDeviceSource; Node: TDeviceNode;
  Kind: TDeviceManagerAction): Boolean;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.SystemSettings,
  Controls.MessageBoxes,
  SystemPanels.Administrator,
  DeviceManager.Output;

{$include PendingControlAbi.inc}

const
  Keys: array[TDeviceManagerAction] of string = ('disable', 'enable', 'restart', 'rebind', 'reload-module',
    'unload-module', 'power-auto', 'power-on');
  Titles: array[TDeviceManagerAction] of string = ('Disable Device', 'Enable Device', 'Restart Device',
    'Rebind Driver', 'Reload Driver Module', 'Unload Driver Module', 'Allow Idle Power-Down', 'Keep Powered Up');
  GoCaptions: array[TDeviceManagerAction] of string = ('&Disable', '&Enable', '&Restart', 'Re&bind', 'Re&load',
    '&Unload', '&Allow', '&Keep Up');
  KernelActions: array[TDeviceManagerAction] of LongWord = (DeviceActionUnbind, DeviceActionBind,
    DeviceActionRestart, DeviceActionRebind, ModuleActionReload, ModuleActionUnload, DeviceActionPowerPolicy,
    DeviceActionPowerPolicy);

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
  Result := (Node <> nil) and (Node.KernelId <> 0);
  if not Result then
    Exit;
  if Kind = ActionEnable then
    Result := Node.Driver = ''
  else if Kind = ActionAllowIdle then
    Result := Node.Power.Known and ((Node.Power.Flags and DevicePowerListed) <> 0) and
      ((Node.Power.Flags and DevicePowerAllowed) = 0)
  else if Kind = ActionKeepUp then
    Result := Node.Power.Known and ((Node.Power.Flags and DevicePowerListed) <> 0) and
      ((Node.Power.Flags and DevicePowerAllowed) <> 0)
  else
    Result := Node.Driver <> '';
end;

{ The power policy: no impact to show (nothing stops); root at once,
  anyone else through the system settings service, which asks for an
  administrator. Says "action KEY ID done" or "... not done: TEXT". }
function RunPowerPolicy(Owner: TWindow; Source: TDeviceSource; Node: TDeviceNode;
  Kind: TDeviceManagerAction): Boolean;
var
  Action: TAbiDeviceAction;
  Request: TSystemSettingsRequest;
  Error: LongInt;
  Prefix: string;
begin
  Prefix := Format('action %s %s', [Keys[Kind], Node.Id]);
  if RunningAsRoot then
  begin
    FillChar(Action, SizeOf(Action), 0);
    Action.NodeId := Node.KernelId;
    Action.Action := DeviceActionPowerPolicy;
    if Kind = ActionAllowIdle then
      Action.Count := DevicePowerPolicyAllowIdle
    else
      Action.Count := DevicePowerPolicyForbidIdle;
    if (Source = nil) or (Source.DeviceManager = nil) then
      Error := ErrorNotFound
    else
      Error := Source.DeviceManager.Control(ControlDevicesAction, Action, SizeOf(Action));
    Result := (Error = ErrorNone) and (Action.Done <> 0);
    if Result then
      Say(Prefix + ' done')
    else if Error <> ErrorNone then
      Say(Prefix + ' not done: ' + RefusalText(Error))
    else
      Say(Prefix + ' not done: ' + StrPas(PChar(@Action.Reason[0])));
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

function RunDeviceAction(Owner: TWindow; Source: TDeviceSource; Node: TDeviceNode;
  Kind: TDeviceManagerAction): Boolean;
var
  Action: TAbiDeviceAction;
  Options: TChoiceBoxOptions;
  Error: LongInt;
  Failure: string;
  Prefix: string;
begin
  Result := False;
  if Kind in [ActionReloadModule, ActionUnloadModule] then
    Exit(RunModuleChange(Owner, Source, Node, Kind));
  if Kind in [ActionAllowIdle, ActionKeepUp] then
    Exit(RunPowerPolicy(Owner, Source, Node, Kind));
  Prefix := Format('action %s %s', [Keys[Kind], Node.Id]);
  FillChar(Action, SizeOf(Action), 0);
  Action.NodeId := Node.KernelId;
  Action.Action := KernelActions[Kind];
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
  SetLength(Options.Captions, 2);
  Options.Captions[0] := GoCaptions[Kind];
  Options.Captions[1] := 'Cancel';
  Options.CancelIndex := 1;
  Options.CheckBoxText := '';
  Options.Checked := False;
  Options.OnShowing := nil;
  if ShowChoiceBox(Titles[Kind], Titles[Kind] + ': ' + Node.Name + LineEnding + LineEnding + ImpactText(Action),
     Options, SignQuestion, Owner) <> 0 then
  begin
    Say(Prefix + ' cancelled');
    Exit;
  end;
  Result := CarryOut(Owner, Source, Action, Failure);
  if Result then
    Say(Prefix + ' done')
  else
  begin
    Say(Prefix + ' not done: ' + Failure);
    if Failure <> 'cancelled' then
      ShowMessageBox(Titles[Kind], Titles[Kind] + ' did not go through: ' + Failure, MessageOk, SignError, Owner);
  end;
end;

end.
