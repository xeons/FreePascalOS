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
  The devices command's persistent actions and their undo
  (driver-framework-device-manager.md, "Undo", "The command line"):
  disable and enable a device, bind it to a driver for good (bind
  --always; bind --always without a driver goes back to the matcher's
  choice), the power switches (power DEVICE idle on|off, wake on|off),
  allow and block an external device, a driver disabled and enabled
  (drivers disable|enable NAME), each kept in /var/lib/drivers for the
  next boots and journalled with its inverse
  (Devices.PersistentActions); devices undo [N] undoes the newest or
  action N (an action of its own, with its impact), devices actions
  lists the journal.

  An action that could cost control of the machine (the input device
  the console reads, the display in use, the network of this remote
  session: ProvisionalReason) is made provisionally: "press Enter
  within 15 s to keep", else it is undone by itself (--keep keeps it
  without asking). Root only.
}
unit DevicesCommand.Persistent;

{$mode objfpc}{$H+}

interface

uses
  Classes,
  Devices.Model,
  Devices.Source,
  DevicesCommand.Actions;

{ disable, enable, bind (with Options.Always), allow, block: on Node. }
procedure RunPersistentDeviceCommand(Source: TDeviceSource; Tree: TDeviceTree; Node: TDeviceNode;
  const Command: string; constref Options: TDeviceActionOptions);
{ power DEVICE idle|wake on|off. }
procedure SetPowerSwitch(Source: TDeviceSource; Tree: TDeviceTree; Node: TDeviceNode; const Switch, Value: string;
  constref Options: TDeviceActionOptions);
{ drivers disable|enable NAME. }
procedure RunDriverSwitch(Source: TDeviceSource; Tree: TDeviceTree; const DriverName: string; Disable: Boolean;
  constref Options: TDeviceActionOptions);
{ devices undo [N]. }
procedure UndoAction(Source: TDeviceSource; Tree: TDeviceTree; Number: Integer; constref Options: TDeviceActionOptions);
{ devices actions [--json]. }
procedure ShowActions(AsJson: Boolean);

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Json.Values,
  Util.Messages,
  Util.Accounts,
  Sys.Kernel,
  Sys.Console,
  Devices.ManagerReader,
  Devices.DeviceSettings,
  Devices.PersistentActions,
  DevicesCommand.Manager;

procedure NeedRoot(const Command: string);
begin
  if CurrentRealUserId <> RootId then
    Fail(ExitRefused, Format('%s is root''s (su -c "devices %s ...")', [Command, Command]));
end;

procedure NeedManager(Source: TDeviceSource);
begin
  if (Source = nil) or (Source.DeviceManager = nil) then
    Fail(1, 'the kernel has no device manager (/dev/devices) to ask');
end;

{ Waits for Enter on the console for Seconds; True if it came. }
function ConfirmedWithin(Seconds: Integer): Boolean;
var
  Mode: Int64;
  Key: Char;
  Got: Int64;
  Left: Integer;
begin
  Result := False;
  if not IsConsole(0) then
  begin
    WriteLn('(no terminal to confirm on)');
    Exit;
  end;
  Mode := GetConsoleMode(0);
  if Mode < 0 then
    Exit;
  SetConsoleMode(0, LongWord(Mode) and not (ConsoleModeLineEditing or ConsoleModeEcho));
  FlushConsoleInput(0);
  SetConsoleReadLimits(0, 0, 1000);
  try
    Left := Seconds;
    while Left > 0 do
    begin
      Write(Format(#13'press Enter within %d s to keep it ', [Left]));
      Got := KernelRead(0, @Key, 1);
      if (Got = 1) and (Key in [#10, #13]) then
        Exit(True);
      if Got <= 0 then
        Dec(Left);
    end;
  finally
    SetConsoleMode(0, LongWord(Mode));
    WriteLn;
  end;
end;

function KernelActionOf(const Verb: string; Node: TDeviceNode): LongWord;
begin
  if Verb = 'disable' then
    Result := DeviceActionUnbind
  else if (Node <> nil) and (Node.Driver <> '') and ((Verb = 'bind') or (Verb = 'unbind-override')) then
    Result := DeviceActionRebind
  else
    Result := DeviceActionBind;
end;

procedure Report(constref Outcome: TPersistentOutcome; const Command: string; AsJson: Boolean);
var
  Json: TJsonObject;
begin
  if AsJson then
  begin
    Json := TJsonObject.Create;
    Json.PutBoolean('done', Outcome.Done);
    Json.PutString('text', Outcome.Text);
    Json.PutInteger('action', Outcome.Entry.Number);
    Json.PutString('verb', Outcome.Entry.Verb);
    Json.PutString('target', Outcome.Entry.Target);
    if Outcome.Entry.InverseVerb <> '' then
      Json.PutString('undo', UndoText(Outcome.Entry));
    WriteLn(Json.ToPrettyJson);
    Json.Free;
  end
  else if Outcome.Entry.InverseVerb <> '' then
    WriteLn(Format('%s: done, %s (#%d; undo: devices undo %d)', [Command, Outcome.Text, Outcome.Entry.Number,
      Outcome.Entry.Number]))
  else
    WriteLn(Format('%s: done, %s (#%d)', [Command, Outcome.Text, Outcome.Entry.Number]));
end;

{ Verb after its impact (a dry run of its kernel action), then kept;
  provisional where it could cost control of the machine. }
procedure Persist(Source: TDeviceSource; Tree: TDeviceTree; Node: TDeviceNode; const Verb, Target, Value,
  Previous, Command: string; constref Options: TDeviceActionOptions; WithImpact: Boolean);
var
  Action: TAbiDeviceAction;
  Error: LongInt;
  Outcome, Undone: TPersistentOutcome;
  Provisional: string;
begin
  NeedRoot(Command);
  NeedManager(Source);
  Provisional := '';
  if WithImpact and (Node <> nil) and (Node.KernelId <> 0) then
  begin
    FillChar(Action, SizeOf(Action), 0);
    Action.NodeId := Node.KernelId;
    Action.Action := KernelActionOf(Verb, Node);
    Action.Flags := DeviceActionDryRun;
    if Value <> '' then
      StrPLCopy(PChar(@Action.Driver[0]), Value, SizeOf(Action.Driver) - 1);
    Error := Source.DeviceManager.Control(ControlDevicesAction, Action, SizeOf(Action));
    if Error <> ErrorNone then
      FailWithError(1, Error, 'the device manager did not answer');
    if not Options.AsJson then
      PrintImpact(Action, Command);
    if Options.DryRun then
      Exit;
    if Action.Severity = DeviceImpactRefused then
      Fail(ExitRefused, 'refused: ' + StrPas(PChar(@Action.Reason[0])));
    if Action.Severity = DeviceImpactForcedOnly then
      Fail(ExitRefused, 'refused: ' + StrPas(PChar(@Action.Reason[0])) + ' (only a one-boot action with --force)');
    if (Action.Severity >= DeviceImpactWarning) and not Options.Yes and not Ask('Go on?') then
      Fail(ExitRefused, 'not done');
    Provisional := ProvisionalReason(Action, InRemoteSession);
  end
  else if Options.DryRun then
  begin
    WriteLn(Format('%s: would set %s %s %s', [Command, Verb, Target, Value]));
    Exit;
  end;
  if not DoPersistentAction(Source.DeviceManager, Tree, DefaultDriverStateFolder, Verb, Target, Value, Previous,
     CurrentUserName, 0, False, Outcome) then
    Fail(1, Format('%s: not done: %s', [Command, Outcome.Text]));
  if (Provisional <> '') and not Options.Keep then
  begin
    WriteLn(Format('%s: provisional: %s', [Command, Provisional]));
    if not ConfirmedWithin(ProvisionalSeconds) then
    begin
      if UndoPersistentAction(Source.DeviceManager, Tree, DefaultDriverStateFolder, Outcome.Entry.Number,
         CurrentUserName, True, Undone) then
        Fail(ExitRefused, Format('%s: not confirmed within %d s: undone (%s, #%d)', [Command, ProvisionalSeconds,
          Undone.Text, Undone.Entry.Number]))
      else
        Fail(1, Format('%s: not confirmed, and the undo failed: %s', [Command, Undone.Text]));
    end;
    WriteLn(Command + ': kept');
  end;
  Report(Outcome, Command, Options.AsJson);
end;

procedure RunPersistentDeviceCommand(Source: TDeviceSource; Tree: TDeviceTree; Node: TDeviceNode;
  const Command: string; constref Options: TDeviceActionOptions);
var
  Verb: string;
begin
  Verb := Command;
  if (Command = 'bind') and (Options.Driver = '') then
    Verb := 'unbind-override';
  if (Command = 'allow') or (Command = 'block') then
  begin
    if Node.PropertyValue('Unique ID') = '' then
      Fail(1, Format('%s is not an external device waiting for approval (no USB4 unique ID)', [Node.Id]));
    Persist(Source, Tree, Node, Verb, SettingTarget(Node, Verb), '', '', Command, Options, False);
    Exit;
  end;
  if Node.KernelId = 0 then
    Fail(1, Format('%s has no device manager node', [Node.Id]));
  if (Verb = 'enable') and (Node.Driver = '') then
    Persist(Source, Tree, Node, Verb, Node.Id, '', '', Command, Options, True)
  else
    Persist(Source, Tree, Node, Verb, Node.Id, Options.Driver, '', Command, Options, True);
end;

procedure SetPowerSwitch(Source: TDeviceSource; Tree: TDeviceTree; Node: TDeviceNode; const Switch, Value: string;
  constref Options: TDeviceActionOptions);
var
  Previous: string;
begin
  if (Value <> 'on') and (Value <> 'off') then
    FailWithUsageHint(Format('''%s'': %s takes on or off', [Value, Switch]));
  if Switch = 'idle' then
  begin
    if Node.Power.Known and ((Node.Power.Flags and DevicePowerAllowed) <> 0) then
      Previous := 'on'
    else
      Previous := 'off';
    Persist(Source, Tree, Node, 'idle-power', Node.Id, Value, Previous, 'power ' + Switch, Options, False);
  end
  else if Switch = 'wake' then
  begin
    if Node.Power.Known and ((Node.Power.Flags and DevicePowerWakeArmed) <> 0) then
      Previous := 'on'
    else
      Previous := 'off';
    Persist(Source, Tree, Node, 'wake', Node.Id, Value, Previous, 'power ' + Switch, Options, False);
  end
  else
    FailWithUsageHint(Format('''%s'': power DEVICE takes idle on|off or wake on|off', [Switch]));
end;

procedure RunDriverSwitch(Source: TDeviceSource; Tree: TDeviceTree; const DriverName: string; Disable: Boolean;
  constref Options: TDeviceActionOptions);
var
  Index: Integer;
  Count: Integer;
begin
  if Disable then
  begin
    Count := 0;
    for Index := 0 to Tree.Count - 1 do
      if Tree[Index].Driver = DriverName then
      begin
        if Count = 0 then
          WriteLn(Format('drivers disable %s stops:', [DriverName]));
        WriteLn('  ' + Tree[Index].Id + '  ' + Tree[Index].Name);
        Inc(Count);
      end;
    if (Count > 0) and not Options.DryRun and not Options.Yes and not Ask('Go on?') then
      Fail(ExitRefused, 'not done');
    Persist(Source, Tree, nil, 'driver-disable', DriverName, '', '', 'drivers disable', Options, False);
  end
  else
    Persist(Source, Tree, nil, 'driver-enable', DriverName, '', '', 'drivers enable', Options, False);
end;

procedure UndoAction(Source: TDeviceSource; Tree: TDeviceTree; Number: Integer; constref Options: TDeviceActionOptions);
var
  Outcome: TPersistentOutcome;
begin
  NeedRoot('undo');
  NeedManager(Source);
  if not UndoPersistentAction(Source.DeviceManager, Tree, DefaultDriverStateFolder, Number, CurrentUserName, False,
     Outcome) then
    Fail(1, 'undo: not done: ' + Outcome.Text);
  Report(Outcome, 'undo', Options.AsJson);
end;

procedure ShowActions(AsJson: Boolean);
var
  Entries: TDeviceActionEntries;
  Index: Integer;
  List: TJsonArray;
  Item: TJsonObject;
begin
  Entries := ReadActionJournal(DefaultDriverStateFolder);
  if AsJson then
  begin
    List := TJsonArray.Create;
    for Index := High(Entries) downto 0 do
    begin
      Item := TJsonObject.Create;
      Item.PutInteger('number', Entries[Index].Number);
      Item.PutString('time', Entries[Index].Time);
      Item.PutString('who', Entries[Index].Who);
      Item.PutString('verb', Entries[Index].Verb);
      Item.PutString('target', Entries[Index].Target);
      Item.PutString('value', Entries[Index].Value);
      if Entries[Index].InverseVerb <> '' then
        Item.PutString('undo', UndoText(Entries[Index]));
      Item.PutInteger('undoneBy', Entries[Index].UndoneBy);
      Item.PutInteger('undoes', Entries[Index].UndoOf);
      Item.PutBoolean('automatic', Entries[Index].Automatic);
      Item.PutString('note', Entries[Index].Note);
      List.Add(Item);
    end;
    WriteLn(List.ToPrettyJson);
    List.Free;
    Exit;
  end;
  if Length(Entries) = 0 then
  begin
    WriteLn('(no actions kept: ' + IncludeTrailingPathDelimiter(DefaultDriverStateFolder) + ActionJournalFileName + ')');
    Exit;
  end;
  for Index := High(Entries) downto 0 do
    WriteLn(ActionText(Entries[Index]));
end;

end.
