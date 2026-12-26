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
  The Device Manager's driver actions beyond a device's (driver-
  framework-device-manager.md, "The driver detail pane" and
  "Actions"): Load Driver Module (one of the index's modules that is not
  loaded, the device's candidates first), Restart Driver Module (a new
  copy from the bytes it was loaded from), Roll Back Driver Module (the
  copy a reload replaced), a health reporter's Diagnose, Dump, Recover
  and Clear, and the developer tools: checking mode for the driver,
  fault injection rules (as driver.inject=), and the device's trace ring
  (shown on its Driver page). Root does them at once; anyone else
  through the system settings service (SystemDeviceDriverTools), which
  asks for an administrator. Each says "action KEY ID done" or "...
  not done: TEXT" (or cancelled) for the tests.
}
unit DeviceManager.DriverActions;

{$mode objfpc}
{$H+}

interface

uses
  Windowing.Windows,
  Devices.Model,
  Devices.Source;

var
  { Given on the command line (--answer TEXT, for the tests): the
    module to load, the rules to inject or the reporter's "VERB NAME",
    asked for no more. }
  GivenAnswer: string = '';

{ /dev/modules' text ('' when it cannot be read). }
function ReadModulesText: string;

function RunLoadModule(Owner: TWindow; Source: TDeviceSource; Node: TDeviceNode; const Key: string): Boolean;
{ Restart (a fresh copy from its image) or roll back Node's module. }
function RunModuleCopyChange(Owner: TWindow; Source: TDeviceSource; Node: TDeviceNode; Rollback: Boolean;
  const Key: string): Boolean;
function RunHealthReporterAction(Owner: TWindow; Source: TDeviceSource; Node: TDeviceNode; const Key: string): Boolean;
function RunCheckingSwitch(Owner: TWindow; Source: TDeviceSource; Node: TDeviceNode; const Key: string): Boolean;
function RunFaultInjection(Owner: TWindow; Source: TDeviceSource; Node: TDeviceNode; const Key: string): Boolean;
function RunTraceSwitch(Owner: TWindow; Source: TDeviceSource; Node: TDeviceNode; const Key: string): Boolean;
{ Disable Driver and Enable Driver (the driver of Node, kept for the
  next boots), Allow Device and Block Device (a USB4 or external PCI
  Express device's approval, kept): journalled, Edit > Undo takes them
  back. Key is disable-driver, enable-driver, allow or block. }
function RunKeptDriverAction(Owner: TWindow; Source: TDeviceSource; Tree: TDeviceTree; Node: TDeviceNode;
  const Key, Title: string): Boolean;
{ Forget Device: a remembered device left out of the earlier boots. }
function RunForget(Owner: TWindow; Source: TDeviceSource; Node: TDeviceNode; const Key: string): Boolean;
{ Install Driver Package: a package file or a repository package's name
  through pkg, then the module index read again and a rescan. }
function RunInstallDriver(Owner: TWindow; Source: TDeviceSource; Node: TDeviceNode; const Key: string): Boolean;

implementation

uses
  SysUtils,
  Classes,
  Abi.SystemCalls,
  Sys.SystemSettings,
  Controls.MessageBoxes,
  Controls.TextQuestion,
  Devices.ManagerReader,
  Devices.DriverTexts,
  Devices.PersistentActions,
  Devices.DeviceSettings,
  SystemPanels.Administrator,
  DeviceManager.Output;

{$include PendingManagerAbi.inc}

function ReadModulesText: string;
begin
  Result := ReadModulesFile;
end;

{ Line done: root writes it to /dev/modules (or, for the trace and
  health, acts on the device manager); anyone else sends it to the
  system settings service. Says Prefix and the outcome. }
function Carry(Owner: TWindow; Source: TDeviceSource; Node: TDeviceNode; const Prefix, Title, Line: string;
  out Text: string): Boolean;
var
  Request: TSystemSettingsRequest;
  Error: LongInt;
  NodeId: QWord;
begin
  Text := '';
  NodeId := 0;
  if Node <> nil then
    NodeId := Node.KernelId;
  if RunningAsRoot then
  begin
    if (Source = nil) or (Source.DeviceManager = nil) then
      Error := ErrorNotFound
    else
      Error := CarryOutDriverLine(Source.DeviceManager, NodeId, Line, Text);
  end
  else
  begin
    Request := NewSystemSettingsRequest(SystemRequestDeviceAction);
    Request.PlatformValue := SystemDeviceDriverTools;
    Request.ProcessId := NodeId;
    SetRequestText(Request.Text, Line);
    Error := SendAsAdministrator(Owner, Request);
    if Error = ErrorInterrupted then
    begin
      Say(Prefix + ' cancelled');
      Exit(False);
    end;
  end;
  Result := Error = ErrorNone;
  if Result then
  begin
    if Text <> '' then
      Say(Prefix + ' done: ' + Text)
    else
      Say(Prefix + ' done');
  end
  else
  begin
    if Text = '' then
      Text := RefusalText(Error);
    Say(Prefix + ' not done: ' + Text);
    ShowMessageBox(Title, Title + ' did not go through:' + LineEnding + LineEnding + Text, MessageOk, SignError,
      Owner);
  end;
end;

function Confirmed(Owner: TWindow; const Title, Text, Go: string): Boolean;
var
  Options: TChoiceBoxOptions;
begin
  if GivenAnswer <> '' then
    Exit(True);
  SetLength(Options.Captions, 2);
  Options.Captions[0] := Go;
  Options.Captions[1] := 'Cancel';
  Options.CancelIndex := 1;
  Options.CheckBoxText := '';
  Options.Checked := False;
  Options.OnShowing := nil;
  Result := ShowChoiceBox(Title, Text, Options, SignQuestion, Owner) = 0;
end;

function RunLoadModule(Owner: TWindow; Source: TDeviceSource; Node: TDeviceNode; const Key: string): Boolean;
var
  Modules: TIndexModules;
  Index, Candidate: Integer;
  Names, Initial, Name, Text, Prefix, Id: string;
begin
  Result := False;
  Id := '-';
  if Node <> nil then
    Id := Node.Id;
  Prefix := Format('action %s %s', [Key, Id]);
  Modules := IndexModulesOf(ReadModulesText);
  Names := '';
  Initial := '';
  for Index := 0 to High(Modules) do
  begin
    if Modules[Index].State <> 'available' then
      Continue;
    if Names <> '' then
      Names := Names + ', ';
    Names := Names + Modules[Index].Name;
    if (Node <> nil) and (Initial = '') then
      for Candidate := 0 to High(Node.Candidates) do
        if Node.Candidates[Candidate].Driver = Modules[Index].Name then
          Initial := Modules[Index].Name;
  end;
  if GivenAnswer <> '' then
    Name := GivenAnswer
  else if not AskForText(Owner, 'Load Driver Module', 'A module of the driver index that is not loaded: ' + Names +
     '. Its drivers are offered the devices without a driver.', '&Module:', Initial, 47, Name) then
  begin
    Say(Prefix + ' cancelled');
    Exit;
  end;
  if Name = '' then
  begin
    Say(Prefix + ' cancelled');
    Exit;
  end;
  Result := Carry(Owner, Source, Node, Prefix + ' ' + Name, 'Load Driver Module', 'load ' + Name, Text);
end;

function RunModuleCopyChange(Owner: TWindow; Source: TDeviceSource; Node: TDeviceNode; Rollback: Boolean;
  const Key: string): Boolean;
var
  Name, Why, Title, Text, Prefix, Question: string;
begin
  Result := False;
  Prefix := Format('action %s %s', [Key, Node.Id]);
  if Rollback then
    Title := 'Roll Back Driver Module'
  else
    Title := 'Restart Driver Module';
  Name := '';
  if Source <> nil then
    Name := ModuleOfNode(Source.DeviceManager, Node, Why);
  if Name = '' then
  begin
    Say(Prefix + ' refused: not a module''s driver');
    ShowMessageBox(Title, 'The driver of ' + Node.Name + ' is built into the kernel: it has no module to change.',
      MessageOk, SignInformation, Owner);
    Exit;
  end;
  if Rollback then
    Question := 'Bring back the copy of ' + Name + ' that the last reload replaced?'
  else
    Question := 'Restart ' + Name + ' with a fresh copy of the same version (the bytes it was loaded from)?';
  if not Confirmed(Owner, Title, Question + LineEnding + LineEnding +
     'Every device it drives stops while it changes; their requests wait.', '&Go') then
  begin
    Say(Prefix + ' cancelled');
    Exit;
  end;
  if Rollback then
    Result := Carry(Owner, Source, Node, Prefix + ' ' + Name, Title, 'rollback ' + Name, Text)
  else
    Result := Carry(Owner, Source, Node, Prefix + ' ' + Name, Title, 'reload-image ' + Name, Text);
end;

function RunHealthReporterAction(Owner: TWindow; Source: TDeviceSource; Node: TDeviceNode; const Key: string): Boolean;
const
  Verbs: array[0..3] of string = ('diagnose', 'dump', 'recover', 'clear');
var
  Reporters: TDeviceHealthReporters;
  Options: TChoiceBoxOptions;
  Index, Chosen: Integer;
  Verb, Reporter, Text, Prefix, Answer: string;
begin
  Result := False;
  Prefix := Format('action %s %s', [Key, Node.Id]);
  Reporters := nil;
  if Source <> nil then
    Reporters := ReadHealthReporters(Source.DeviceManager, Node.KernelId);
  if Length(Reporters) = 0 then
  begin
    Say(Prefix + ' refused: no health reporters');
    ShowMessageBox('Health Reporter', 'The driver of ' + Node.Name + ' has no health reporters.', MessageOk,
      SignInformation, Owner);
    Exit;
  end;
  if GivenAnswer <> '' then
  begin
    Answer := GivenAnswer;
    Verb := Trim(Copy(Answer, 1, Pos(' ', Answer + ' ') - 1));
    Reporter := Trim(Copy(Answer, Pos(' ', Answer + ' ') + 1, MaxInt));
  end
  else
  begin
    Reporter := FieldText(Reporters[0].Name);
    if Length(Reporters) > 1 then
    begin
      SetLength(Options.Captions, Length(Reporters) + 1);
      for Index := 0 to High(Reporters) do
        Options.Captions[Index] := FieldText(Reporters[Index].Name);
      Options.Captions[High(Options.Captions)] := 'Cancel';
      Options.CancelIndex := High(Options.Captions);
      Options.CheckBoxText := '';
      Options.Checked := False;
      Options.OnShowing := nil;
      Chosen := ShowChoiceBox('Health Reporter', 'Which of ' + Node.Name + '''s health reporters?', Options,
        SignQuestion, Owner);
      if Chosen >= Length(Reporters) then
      begin
        Say(Prefix + ' cancelled');
        Exit;
      end;
      Reporter := FieldText(Reporters[Chosen].Name);
    end;
    SetLength(Options.Captions, 5);
    Options.Captions[0] := '&Diagnose';
    Options.Captions[1] := 'D&ump';
    Options.Captions[2] := '&Recover';
    Options.Captions[3] := 'C&lear Dump';
    Options.Captions[4] := 'Cancel';
    Options.CancelIndex := 4;
    Options.CheckBoxText := '';
    Options.Checked := False;
    Options.OnShowing := nil;
    Chosen := ShowChoiceBox('Health Reporter', Reporter + ' of ' + Node.Name + ': ' +
      HealthStateText(Reporters[0].Flags) + '. Recover runs its recovery now; Dump keeps what it holds.', Options,
      SignQuestion, Owner);
    if Chosen > 3 then
    begin
      Say(Prefix + ' cancelled');
      Exit;
    end;
    Verb := Verbs[Chosen];
  end;
  Result := Carry(Owner, Source, Node, Prefix + ' ' + Verb + ' ' + Reporter, 'Health Reporter',
    'health ' + Verb + ' ' + Reporter, Text);
  if Result and (Text <> '') and (GivenAnswer = '') then
    ShowMessageBox('Health Reporter', Reporter + ' ' + Verb + ':' + LineEnding + LineEnding + Text, MessageOk,
      SignInformation, Owner);
end;

function RunCheckingSwitch(Owner: TWindow; Source: TDeviceSource; Node: TDeviceNode; const Key: string): Boolean;
var
  On: Boolean;
  Text, Prefix, Word: string;
begin
  Prefix := Format('action %s %s', [Key, Node.Id]);
  On := not DriverIsCheckedIn(ReadModulesText, Node.Driver);
  Word := 'off';
  if On then
    Word := 'on';
  if not Confirmed(Owner, 'Checking Mode', Format('Turn checking mode %s for %s? It applies to its devices from ' +
     'their next start (Restart Device): the resource ledger checks what each start and stop takes and gives back.',
     [Word, Node.Driver]), '&' + UpperCase(Word[1]) + Copy(Word, 2, MaxInt)) then
  begin
    Say(Prefix + ' cancelled');
    Exit(False);
  end;
  Result := Carry(Owner, Source, Node, Prefix + ' ' + Word, 'Checking Mode', 'check ' + Node.Driver + ' ' + Word,
    Text);
end;

function RunFaultInjection(Owner: TWindow; Source: TDeviceSource; Node: TDeviceNode; const Key: string): Boolean;
var
  Rules, Text, Prefix: string;
begin
  Result := False;
  Prefix := Format('action %s %s', [Key, Node.Id]);
  if GivenAnswer <> '' then
    Rules := GivenAnswer
  else if not AskForText(Owner, 'Fault Injection', 'Rules for ' + Node.Driver + ', as driver.inject= takes them ' +
     '(fault-after=N, fault-in=start|stop|request..., alloc-fail=N, request-lose=N, report=REPORTER, times=T); ' +
     '"clear" takes them away.', '&Rules:', InjectionRulesOf(ReadModulesText, Node.Driver), 200, Rules) then
  begin
    Say(Prefix + ' cancelled');
    Exit;
  end;
  if Rules = '' then
    Rules := 'clear';
  Result := Carry(Owner, Source, Node, Prefix, 'Fault Injection', 'inject ' + Node.Driver + ' ' + Rules, Text);
end;

function RunKeptDriverAction(Owner: TWindow; Source: TDeviceSource; Tree: TDeviceTree; Node: TDeviceNode;
  const Key, Title: string): Boolean;
var
  Verb, Target, Question, Text, Prefix: string;
  Outcome: TPersistentOutcome;
  Index: Integer;
begin
  Prefix := Format('action %s %s', [Key, Node.Id]);
  if Key = 'disable-driver' then
  begin
    Verb := 'driver-disable';
    Target := Node.Driver;
    Question := Format('Disable the driver %s? Every device it drives is stopped and left without a driver, now ' +
      'and at the next boots, until it is enabled again (Edit > Undo).', [Target]);
  end
  else if Key = 'enable-driver' then
  begin
    Verb := 'driver-enable';
    { The candidate its driver's disabling left out. }
    Target := '';
    for Index := 0 to High(Node.Candidates) do
      if (Target = '') and (Pos('disabled', Node.Candidates[Index].Outcome) > 0) then
        Target := Node.Candidates[Index].Driver;
    if (Target = '') and (Length(Node.Candidates) > 0) then
      Target := Node.Candidates[0].Driver;
    Question := Format('Enable the driver %s again? The devices it matches are offered to it.', [Target]);
  end
  else
  begin
    Verb := Key;
    Target := SettingTarget(Node, Verb);
    if Verb = 'allow' then
      Question := 'Allow ' + Node.Name + ' to connect (its tunnels are set up), now and whenever it is plugged in?'
    else
      Question := 'Block ' + Node.Name + ' (no tunnels), now and whenever it is plugged in?';
  end;
  if Target = '' then
  begin
    Say(Prefix + ' refused: no driver to name');
    Exit(False);
  end;
  if not Confirmed(Owner, Title, Question, '&' + UpperCase(Copy(Key, 1, 1)) + Copy(Key, 2, Pos('-', Key + '-') - 2))
  then
  begin
    Say(Prefix + ' cancelled');
    Exit(False);
  end;
  if RunningAsRoot then
  begin
    Result := DoPersistentAction(Source.DeviceManager, Tree, DefaultDriverStateFolder, Verb, Target, '', '',
      CurrentUserName, 0, False, Outcome);
    if Result then
      Say(Format('%s done: %s (#%d)', [Prefix, Outcome.Text, Outcome.Entry.Number]))
    else
    begin
      Say(Prefix + ' not done: ' + Outcome.Text);
      ShowMessageBox(Title, Title + ' did not go through:' + LineEnding + LineEnding + Outcome.Text, MessageOk,
        SignError, Owner);
    end;
  end
  else
    Result := Carry(Owner, Source, Node, Prefix, Title, Format('keep %s %s', [Verb, Target]), Text);
end;

function RunForget(Owner: TWindow; Source: TDeviceSource; Node: TDeviceNode; const Key: string): Boolean;
var
  Text: string;
begin
  if not Confirmed(Owner, 'Forget Device', 'Forget ' + Node.Name + '? It is left out of the earlier boots kept ' +
     'from now on. This cannot be undone.', '&Forget') then
  begin
    Say(Format('action %s %s cancelled', [Key, Node.Id]));
    Exit(False);
  end;
  Result := Carry(Owner, Source, Node, Format('action %s %s', [Key, Node.Id]), 'Forget Device', 'forget ' + Node.Id,
    Text);
end;

function RunInstallDriver(Owner: TWindow; Source: TDeviceSource; Node: TDeviceNode; const Key: string): Boolean;
var
  Path, Text, Id: string;
begin
  Id := '-';
  if Node <> nil then
    Id := Node.Id;
  if GivenAnswer <> '' then
    Path := GivenAnswer
  else if not AskForText(Owner, 'Install Driver Package', 'A driver package file (.pkg) or the name of a ' +
     'repository''s package. pkg installs it, then the devices without a driver are offered to it.', '&Package:', '',
     200, Path) or (Path = '') then
  begin
    Say(Format('action %s %s cancelled', [Key, Id]));
    Exit(False);
  end;
  Result := Carry(Owner, Source, Node, Format('action %s %s', [Key, Id]), 'Install Driver Package',
    'install ' + Path, Text);
end;

function RunTraceSwitch(Owner: TWindow; Source: TDeviceSource; Node: TDeviceNode; const Key: string): Boolean;
var
  Enabled: Boolean;
  Written: QWord;
  Text, Prefix, Word: string;
begin
  Prefix := Format('action %s %s', [Key, Node.Id]);
  Enabled := False;
  if Source <> nil then
    ReadDeviceTrace(Source.DeviceManager, Node.KernelId, High(QWord) - 1, Enabled, Written);
  if Enabled then
    Word := 'off'
  else
    Word := 'on';
  Result := Carry(Owner, Source, Node, Prefix + ' ' + Word, 'Trace Ring', 'trace ' + Word, Text);
end;

end.
