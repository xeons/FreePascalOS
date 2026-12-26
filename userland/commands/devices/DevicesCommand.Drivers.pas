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
  The drivers half of the command line (driver-framework-device-
  manager.md, "The command line"): devices drivers SUBCOMMAND, and the
  drivers program's subcommands it does not keep for the relays.

    drivers list [--installed]      loaded drivers; --installed: every
                                    module of the index and user-mode
                                    package, loaded or not
    drivers show NAME               the driver detail pane as text
    drivers resources NAME          the ledger of each of its devices
    drivers load|unload NAME        the index's module NAME
    drivers restart NAME            a fresh copy of the same version (the
                                    bytes it was loaded from); a user-mode
                                    driver's host started again
    drivers swap NAME [FILE]        the installed file of NAME replaces
                                    the running copy; with FILE (another
                                    build of the module, signed), FILE is
                                    installed first (one version of a
                                    module is installed at a time, in the
                                    kernel version's modules folder); a
                                    copy that does not start rolls back,
                                    and the file before is put back
    drivers rollback NAME           the copy the last swap replaced
    drivers check NAME on|off       checking mode (from its devices' next
                                    start)
    drivers inject NAME RULES|clear fault injection, as driver.inject=
    drivers trace DEVICE on|off|clear|show|capture FILE
                                    a kernel driver's device's trace ring
                                    (a user-mode driver's: its relay's)
    drivers mode NAME kernel|user   a dual-mode driver's mode
    drivers install FILE|PACKAGE    through pkg; the module index read
                                    again and the devices without a driver
                                    offered to it

  Anything else of the drivers program's own (index, latency, modules,
  copies, cycle, a relay's restart) is run by /bin/drivers.
}
unit DevicesCommand.Drivers;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  Devices.Model,
  Devices.Source;

{ Runs drivers Operands[0] ...; False if it is not one of these. }
function RunDriversSubcommand(Source: TDeviceSource; Tree: TDeviceTree; Operands: TStrings; AsJson, Installed,
  Yes: Boolean): Boolean;
{ Runs /bin/drivers with Operands (its own subcommands); does not
  return. }
procedure HandToDriversProgram(Operands: TStrings);

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Json.Values,
  Sys.Processes,
  Sys.Information,
  Sys.Errors,
  Util.Accounts,
  Util.Messages,
  Devices.ManagerReader,
  Devices.ManagerOutput,
  Devices.DriverTexts,
  Devices.Parity,
  Devices.PersistentActions,
  Devices.BootSets,
  Util.BootOptions,
  DevicesCommand.Manager;

const
  DriversProgram = '/bin/drivers';
  PkgProgram = '/bin/pkg';
  DriverPackagesFolder = '/lib/drivers';
  ModulesRoot = '/lib/modules/';

function RunWith(const Path: string; Arguments: array of string): LongInt;
var
  Pointers: array of PChar;
  Index: Integer;
begin
  SetLength(Pointers, Length(Arguments) + 2);
  Pointers[0] := PChar(Path);
  for Index := 0 to High(Arguments) do
    Pointers[Index + 1] := PChar(Arguments[Index]);
  Pointers[High(Pointers)] := nil;
  Result := RunProgram(PChar(Path), @Pointers[0]);
end;

procedure HandToDriversProgram(Operands: TStrings);
var
  Arguments: array of string;
  Index: Integer;
begin
  SetLength(Arguments, Operands.Count);
  for Index := 0 to Operands.Count - 1 do
    Arguments[Index] := Operands[Index];
  Halt(RunWith(DriversProgram, Arguments));
end;

procedure NeedRoot(const What: string);
begin
  if CurrentRealUserId <> 0 then
    Fail(ExitRefused, Format('drivers %s is root''s (su -c "devices drivers %s ...")', [What, What]));
end;

procedure NeedCount(Operands: TStrings; Count: Integer; const Usage: string);
begin
  if Operands.Count <> Count then
    FailWithUsageHint('usage: drivers ' + Usage);
end;

{ A line for /dev/modules (or the trace and health), said back. }
procedure Carry(Source: TDeviceSource; NodeId: QWord; const Line, Done: string);
var
  Error: LongInt;
  Text: string;
begin
  Error := CarryOutDriverLine(Source.DeviceManager, NodeId, Line, Text);
  if Error <> ErrorNone then
  begin
    if Text = '' then
      Text := StrPas(ErrorMessage(Error));
    Fail(1, Format('%s: not done: %s', [Line, Text]));
  end;
  if Text <> '' then
    WriteLn(Done, ': ', Text)
  else
    WriteLn(Done);
end;

function DevicesOfDriver(Tree: TDeviceTree; const Name: string): TList;
var
  Index: Integer;
begin
  Result := TList.Create;
  for Index := 0 to Tree.Count - 1 do
    if (Tree[Index].Driver = Name) and not Tree[Index].DriverImplied and (Tree[Index].KernelId <> 0) then
      Result.Add(Tree[Index]);
end;

function CopyWholeFile(const FromPath, ToPath: string): Boolean;
var
  Input, Output: TFileStream;
begin
  Result := False;
  try
    Input := TFileStream.Create(FromPath, fmOpenRead);
    try
      Output := TFileStream.Create(ToPath, fmCreate);
      try
        Output.CopyFrom(Input, 0);
        Result := True;
      finally
        Output.Free;
      end;
    finally
      Input.Free;
    end;
  except
    on EStreamError do
      Result := False;
  end;
end;

{ drivers swap NAME FILE: FILE installed as NAME's module (the one
  before kept beside it until the new copy runs), the index read again,
  then the running copy replaced by it. }
procedure SwapToFile(Source: TDeviceSource; const Name, FilePath: string);
var
  Installed, Kept, Text: string;
  Error: LongInt;
  Information: TSystemInformation;
begin
  { The running kernel's modules folder (/lib/modules/RELEASE/). }
  Information := Default(TSystemInformation);
  if GetSystemInformation(Information) <> 0 then
    Fail(1, 'cannot tell the kernel''s release');
  Installed := ModulesRoot + StrPas(PChar(@Information.Release[0])) + '/' + Name + '.fmod';
  Kept := Installed + '.before-swap';
  if not FileExists(Installed) then
    Fail(1, Format('%s is not an installed module (%s)', [Name, Installed]));
  if not FileExists(FilePath) then
    Fail(1, Format('''%s'': no such file (drivers swap NAME FILE takes a module file; one version of a module is ' +
      'installed at a time)', [FilePath]));
  DeleteFile(Kept);
  if not RenameFile(Installed, Kept) then
    Fail(1, 'cannot keep the installed file aside: ' + Kept);
  if not CopyWholeFile(FilePath, Installed) then
  begin
    RenameFile(Kept, Installed);
    Fail(1, 'cannot install ' + FilePath + ' as ' + Installed);
  end;
  CarryOutDriverLine(Source.DeviceManager, 0, 'reindex', Text);
  Error := CarryOutDriverLine(Source.DeviceManager, 0, 'reload ' + Name, Text);
  if Error <> ErrorNone then
  begin
    { The running copy is the one before (a copy that does not start
      rolls back): the file before goes back too. }
    DeleteFile(Installed);
    RenameFile(Kept, Installed);
    CarryOutDriverLine(Source.DeviceManager, 0, 'reindex', Text);
    Fail(1, Format('drivers swap %s %s: not done (%s); the module before stays installed and running',
      [Name, FilePath, StrPas(ErrorMessage(Error))]));
  end;
  DeleteFile(Kept);
  WriteLn(Format('drivers swap %s: done: %s installed and running (drivers rollback %s brings the copy before ' +
    'back until the next boot)', [Name, FilePath, Name]));
end;

function UserModeDriver(Tree: TDeviceTree; const Name: string): Boolean;
var
  Index: Integer;
begin
  Result := False;
  for Index := 0 to Tree.Count - 1 do
    if (Tree[Index].Driver = Name) and (Tree[Index].DriverMode = 'user') then
      Exit(True);
end;

procedure ListInstalled(Source: TDeviceSource; Tree: TDeviceTree; AsJson: Boolean);
var
  Summaries: TModuleSummaries;
  Modules: TIndexModules;
  Index: Integer;
  Items: TJsonArray;
  Item: TJsonObject;
  Search: TSearchRec;
  Name: string;

  procedure Add(const Kind, ItemName, State, Detail: string);
  begin
    if AsJson then
    begin
      Item := TJsonObject.Create;
      Item.PutString('name', ItemName);
      Item.PutString('kind', Kind);
      Item.PutString('state', State);
      Item.PutString('detail', Detail);
      Items.Add(Item);
    end
    else
      WriteLn(Format('%-24s %-8s %-10s %s', [ItemName, Kind, State, Detail]));
  end;

begin
  Items := TJsonArray.Create;
  try
    if not AsJson then
      WriteLn(Format('%-24s %-8s %-10s %s', ['NAME', 'KIND', 'STATE', 'DETAIL']));
    Summaries := ReadModuleSummaries(Source.DeviceManager);
    for Index := 0 to High(Summaries) do
      if Summaries[Index].State in [ModuleCopyStateLive, ModuleCopyStateReplacing] then
        Add('module', FieldText(Summaries[Index].Name), 'loaded', Format('copy %d, %d devices',
          [Summaries[Index].Copy, Summaries[Index].Nodes]));
    Modules := IndexModulesOf(ReadModulesFile);
    for Index := 0 to High(Modules) do
      Add('module', Modules[Index].Name, Modules[Index].State, Modules[Index].LoadClass);
    if FindFirst(DriverPackagesFolder + '/*', faDirectory, Search) = 0 then
    begin
      repeat
        Name := Search.Name;
        if (Name <> '.') and (Name <> '..') and FileExists(DriverPackagesFolder + '/' + Name + '/driver.toml') then
          Add('user', Name, 'installed', DriverPackagesFolder + '/' + Name);
      until FindNext(Search) <> 0;
      FindClose(Search);
    end;
    if AsJson then
      WriteLn(Items.ToPrettyJson);
  finally
    Items.Free;
  end;
end;

procedure ShowDriver(Source: TDeviceSource; Tree: TDeviceTree; const Name: string);
var
  Devices: TList;
  Index: Integer;
  Node: TDeviceNode;
  Lines: TStringList;
  Info: TDeviceDriverInfo;
  Known: Boolean;
  ModulesText, Rules, Why, ModuleName: string;
  Summary: TAbiModuleSummary;
  Parity: TDriverParity;
  Enabled: Boolean;
  Written: QWord;
  Restarts, Faults: Integer;
begin
  Known := False;
  Info := Default(TDeviceDriverInfo);
  for Index := 0 to High(Tree.Drivers) do
    if Tree.Drivers[Index].Name = Name then
    begin
      Info := Tree.Drivers[Index];
      Known := True;
    end;
  Devices := DevicesOfDriver(Tree, Name);
  Lines := TStringList.Create;
  try
    if not Known and (Devices.Count = 0) then
      Fail(1, Format('no driver ''%s'' (devices drivers lists them; drivers list --installed every one)', [Name]));
    ModulesText := ReadModulesFile;
    WriteLn('Identity');
    WriteLn('  Name:       ', Name);
    if Known then
      WriteLn('  Bus:        ', Info.Bus);
    ModuleName := '';
    if Devices.Count > 0 then
      ModuleName := ModuleOfNode(Source.DeviceManager, TDeviceNode(Devices[0]), Why);
    if (ModuleName <> '') and FindLiveModule(ReadModuleSummaries(Source.DeviceManager), ModuleName, Summary) then
      WriteModuleSummaryLines(Summary, Lines, '  ')
    else if (Devices.Count > 0) and (TDeviceNode(Devices[0]).DriverMode = 'user') then
      Lines.Add('  Package:    ' + DriverPackagesFolder + '/' + Name + ' (user mode)')
    else if Known and Info.BuiltIn then
      Lines.Add('  Module:     none: built into the kernel image')
    else if ModuleName <> '' then
      Lines.Add('  Module:     ' + ModuleName);
    for Index := 0 to Lines.Count - 1 do
      WriteLn(Lines[Index]);
    Parity := FindDriverParity(ParityFolder, Name);
    if Parity.Found and (Parity.Reference <> '') then
      WriteLn('  Follows:    ', Parity.Reference, ' (', Parity.License, ')');
    WriteLn('Running');
    if (Devices.Count > 0) and (TDeviceNode(Devices[0]).DriverMode = 'user') then
      for Index := 0 to Devices.Count - 1 do
        WriteLn(Format('  %s: user mode, relay %s, host process %d', [TDeviceNode(Devices[Index]).Id,
          TDeviceNode(Devices[Index]).RelayState, TDeviceNode(Devices[Index]).HostProcessId]))
    else
      WriteLn('  Mode:       kernel');
    WriteLn('Devices');
    if Devices.Count = 0 then
      WriteLn('  (none now)');
    Restarts := 0;
    Faults := 0;
    for Index := 0 to Devices.Count - 1 do
    begin
      Node := TDeviceNode(Devices[Index]);
      WriteLn(Format('  %-28s %-10s %s', [Node.Id, LowerCase(StatusName(Node.Status)), Node.Name]));
      Inc(Restarts, StrToIntDef(Node.PropertyValue('recovery.count'), 0) + Integer(Node.DriverRestarts));
      if Node.PropertyValue('recovery.last-failure') <> '' then
        Inc(Faults);
    end;
    WriteLn('Memory and threads (the ledger, over its devices)');
    for Index := 0 to Devices.Count - 1 do
    begin
      Node := TDeviceNode(Devices[Index]);
      if Node.Ledger.Known then
      begin
        Lines.Clear;
        WriteLedger(Node, Lines, '    ');
        WriteLn('  ', Node.Id, ':');
        for Why in Lines do
          WriteLn(Why);
      end;
    end;
    WriteLn('Faults and restarts');
    WriteLn(Format('  %d recoveries and restarts, %d devices with a recorded failure this boot', [Restarts, Faults]));
    for Index := 0 to Devices.Count - 1 do
    begin
      Node := TDeviceNode(Devices[Index]);
      if Node.PropertyValue('recovery.last-failure') <> '' then
        WriteLn(Format('  %s: %s %s (%s)', [Node.Id, Node.PropertyValue('recovery.last-failure'),
          Node.PropertyValue('recovery.last-detail'), Node.PropertyValue('recovery.state')]));
    end;
    WriteLn('Checking');
    if DriverIsCheckedIn(ModulesText, Name) then
      WriteLn('  Checking mode: on')
    else
      WriteLn('  Checking mode: off');
    Rules := InjectionRulesOf(ModulesText, Name);
    if Rules = '' then
      Rules := 'none';
    WriteLn('  Fault injection: ', Rules);
    for Index := 0 to Devices.Count - 1 do
    begin
      Node := TDeviceNode(Devices[Index]);
      ReadDeviceTrace(Source.DeviceManager, Node.KernelId, High(QWord) - 1, Enabled, Written);
      if Enabled then
        WriteLn(Format('  Trace ring of %s: on, %d entries written', [Node.Id, Written]));
    end;
    WriteLn('Settings');
    if Known and Info.Disabled then
      WriteLn('  Disabled')
    else
      WriteLn('  Enabled');
    if (ModuleName <> '') and ((Summary.Flags and ModuleCopyFlagPrevious) <> 0) then
      WriteLn('  A previous copy is kept: drivers rollback ', ModuleName);
    WriteLn('Rules');
    ShowDriverRules(Source, Name);
  finally
    Lines.Free;
    Devices.Free;
  end;
end;

procedure ShowResources(Tree: TDeviceTree; const Name: string);
var
  Devices: TList;
  Index: Integer;
  Lines: TStringList;
  Line: string;
  Node: TDeviceNode;
begin
  Devices := DevicesOfDriver(Tree, Name);
  Lines := TStringList.Create;
  try
    if Devices.Count = 0 then
      Fail(1, Format('''%s'' drives no device now', [Name]));
    for Index := 0 to Devices.Count - 1 do
    begin
      Node := TDeviceNode(Devices[Index]);
      WriteLn(Node.Id, '  ', Node.Name);
      Lines.Clear;
      if Node.Ledger.Known then
        WriteLedger(Node, Lines, '  ')
      else
        Lines.Add('  (the ledger says nothing for it)');
      for Line in Lines do
        WriteLn(Line);
    end;
  finally
    Lines.Free;
    Devices.Free;
  end;
end;

procedure TraceCommand(Source: TDeviceSource; Tree: TDeviceTree; Operands: TStrings);
var
  Node: TDeviceNode;
  Entries: TDeviceTraceEntries;
  Enabled: Boolean;
  Written, StartedAt: QWord;
  Index: Integer;
  Output: TStringList;
begin
  if Operands.Count < 3 then
    FailWithUsageHint('usage: drivers trace DEVICE on|off|clear|show|capture FILE');
  Node := ResolveDevice(Tree, Operands[1]);
  if (Node = nil) or (Node.KernelId = 0) then
    Fail(1, Format('no device ''%s''', [Operands[1]]));
  if Node.DriverMode = 'user' then
  begin
    { A user-mode driver's ring is its relay's (/dev/relays). }
    Operands.Delete(1);
    Operands.Insert(1, Node.Driver);
    HandToDriversProgram(Operands);
  end;
  if (Operands[2] = 'on') or (Operands[2] = 'off') or (Operands[2] = 'clear') then
  begin
    NeedRoot('trace');
    Carry(Source, Node.KernelId, 'trace ' + Operands[2], 'drivers trace ' + Node.Id + ' ' + Operands[2]);
    Exit;
  end;
  if (Operands[2] <> 'show') and not ((Operands[2] = 'capture') and (Operands.Count = 4)) then
    FailWithUsageHint('usage: drivers trace DEVICE on|off|clear|show|capture FILE');
  Entries := ReadDeviceTrace(Source.DeviceManager, Node.KernelId, 0, Enabled, Written);
  if not Enabled then
    Fail(1, Format('%s''s trace ring is off (drivers trace %s on)', [Node.Id, Node.Id]));
  StartedAt := 0;
  if Length(Entries) > 0 then
    StartedAt := Entries[0].Time;
  Output := TStringList.Create;
  try
    Output.Add(Format('trace ring of %s (%s): %d entries written, the last %d here', [Node.Id, Node.Driver, Written,
      Length(Entries)]));
    Output.Add('   SEQ  SECONDS     WHAT');
    for Index := 0 to High(Entries) do
      Output.Add(TraceEntryText(Entries[Index], StartedAt));
    if Operands[2] = 'capture' then
    begin
      Output.SaveToFile(Operands[3]);
      WriteLn(Format('drivers trace %s capture: %d entries in %s', [Node.Id, Length(Entries), Operands[3]]));
    end
    else
      for Index := 0 to Output.Count - 1 do
        WriteLn(Output[Index]);
  finally
    Output.Free;
  end;
end;

function ReadText(const Path: string): string;
var
  Lines: TStringList;
begin
  Result := '';
  if not FileExists(Path) then
    Exit;
  Lines := TStringList.Create;
  try
    Lines.LoadFromFile(Path);
    Result := Lines.Text;
  finally
    Lines.Free;
  end;
end;

{ drivers boot-set [machine|generic]: the boot volume's boot set, or
  this machine's written now, or the generic one made the boot set
  again (docs/architecture/boot-set.md). }
procedure BootSetCommand(Source: TDeviceSource; Operands: TStrings);
var
  Volume, Folder, IndexText: string;
  Current, Generic: TBootSetFile;
  ModuleUses: TBootSetModuleUses;
  Chosen: TMachineBootSet;
  Update: TBootSetUpdate;
  Lines: TStringList;
  Text: string;
begin
  Volume := FindBootVolume;
  if Volume = '' then
    Fail(1, 'drivers boot-set: no writable boot volume is mounted');
  Folder := Volume + '/FreePascalOS';
  if (Operands.Count = 2) and (Operands[1] = 'machine') then
  begin
    NeedRoot('boot-set');
    if not UpdateMachineBootSet(Folder, 'drivers boot-set machine', Source.DeviceManager, False, Update) then
      Fail(1, 'drivers boot-set machine: ' + Update.Problem);
    Text := '';
    if not Update.Changed then
      Text := ' (as it was)';
    WriteLn(Format('drivers boot-set machine: %s/boot/boot-set: %s; left out: %s%s', [Folder,
      string.Join(' ', Update.Modules), string.Join(' ', Update.LeftOut), Text]));
    Exit;
  end;
  if (Operands.Count = 2) and (Operands[1] = 'generic') then
  begin
    NeedRoot('boot-set');
    if not FileExists(Folder + '/boot/' + GenericBootSetFileName) then
      Fail(1, 'drivers boot-set generic: no ' + Folder + '/boot/' + GenericBootSetFileName +
        ' (the boot set is the generic one)');
    Lines := TStringList.Create;
    try
      Lines.Text := ReadText(Folder + '/boot/' + GenericBootSetFileName);
      Lines.SaveToFile(Folder + '/boot/' + BootSetFileName);
    finally
      Lines.Free;
    end;
    WriteLn('drivers boot-set generic: ', Folder, '/boot/boot-set is the generic one again');
    Exit;
  end;
  if Operands.Count <> 1 then
    FailWithUsageHint('usage: drivers boot-set [machine|generic]');
  Current := ParseBootSetText(ReadText(Folder + '/boot/' + BootSetFileName));
  if Current.Machine then
    WriteLn('boot set: this machine''s (', Folder, '/boot/boot-set): ', string.Join(' ', Current.Modules))
  else
    WriteLn('boot set: the generic one (', Folder, '/boot/boot-set): ', string.Join(' ', Current.Modules));
  if FileExists(Folder + '/boot/' + GenericBootSetFileName) then
  begin
    Generic := ParseBootSetText(ReadText(Folder + '/boot/' + GenericBootSetFileName));
    WriteLn('generic (boot-set.generic, the boot menu''s bootset=generic): ', string.Join(' ', Generic.Modules));
  end
  else
    Generic := Current;
  IndexText := ReadText(RunningModuleIndexPath);
  if (IndexText <> '') and ReadModuleUses(Source.DeviceManager, ModuleUses) then
  begin
    Chosen := ChooseMachineBootSet(Generic, ParseModuleIndex(IndexText), ModuleUses, Current);
    WriteLn('this machine''s now: ', string.Join(' ', Chosen.Modules), '; left out: ',
      string.Join(' ', Chosen.LeftOut));
  end;
end;

function RunDriversSubcommand(Source: TDeviceSource; Tree: TDeviceTree; Operands: TStrings; AsJson, Installed,
  Yes: Boolean): Boolean;
var
  Verb, Text: string;
  Error: LongInt;
begin
  Result := True;
  if Operands.Count = 0 then
    Exit(False);
  Verb := Operands[0];
  if (Source = nil) or (Source.DeviceManager = nil) then
    Fail(1, 'drivers ' + Verb + ' asks the running system''s device manager');
  if Verb = 'list' then
  begin
    if Installed then
      ListInstalled(Source, Tree, AsJson)
    else
      ShowDrivers(Tree, AsJson);
  end
  else if Verb = 'show' then
  begin
    NeedCount(Operands, 2, 'show NAME');
    ShowDriver(Source, Tree, Operands[1]);
  end
  else if Verb = 'resources' then
  begin
    NeedCount(Operands, 2, 'resources NAME');
    ShowResources(Tree, Operands[1]);
  end
  else if (Verb = 'swap') and (Operands.Count = 3) then
  begin
    NeedRoot(Verb);
    SwapToFile(Source, Operands[1], Operands[2]);
  end
  else if (Verb = 'load') or (Verb = 'unload') or (Verb = 'swap') or (Verb = 'rollback') or
          ((Verb = 'restart') and (Operands.Count = 2)) then
  begin
    NeedCount(Operands, 2, Verb + ' NAME');
    NeedRoot(Verb);
    if Verb = 'swap' then
      Carry(Source, 0, 'reload ' + Operands[1], 'drivers swap ' + Operands[1] + ': done')
    else if Verb = 'restart' then
    begin
      { A user-mode driver's host: the relay's restart (/bin/drivers). }
      if UserModeDriver(Tree, Operands[1]) then
        HandToDriversProgram(Operands);
      Carry(Source, 0, 'reload-image ' + Operands[1], 'drivers restart ' + Operands[1] + ': done');
    end
    else
      Carry(Source, 0, Verb + ' ' + Operands[1], 'drivers ' + Verb + ' ' + Operands[1] + ': done');
  end
  else if Verb = 'check' then
  begin
    NeedCount(Operands, 3, 'check NAME on|off');
    NeedRoot('check');
    Carry(Source, 0, 'check ' + Operands[1] + ' ' + Operands[2], Format('drivers check %s %s: done (its devices ' +
      'are checked from their next start: devices restart DEVICE)', [Operands[1], Operands[2]]));
  end
  else if Verb = 'inject' then
  begin
    if Operands.Count < 3 then
      FailWithUsageHint('usage: drivers inject NAME RULES|clear');
    { A user-mode driver's injection is its relay's (/bin/drivers). }
    if UserModeDriver(Tree, Operands[1]) then
      HandToDriversProgram(Operands);
    NeedRoot('inject');
    Operands.Delete(0);
    Verb := Operands[0];
    Operands.Delete(0);
    Operands.Delimiter := ' ';
    Carry(Source, 0, 'inject ' + Verb + ' ' + Trim(StringReplace(Operands.DelimitedText, '"', '', [rfReplaceAll])),
      'drivers inject ' + Verb + ': done');
  end
  else if Verb = 'trace' then
    TraceCommand(Source, Tree, Operands)
  else if Verb = 'boot-set' then
    BootSetCommand(Source, Operands)
  else if Verb = 'install' then
  begin
    NeedCount(Operands, 2, 'install FILE|PACKAGE');
    NeedRoot('install');
    Error := InstallDriverPackage(Source.DeviceManager, Operands[1], Text);
    if Error <> ErrorNone then
      Fail(1, 'drivers install ' + Operands[1] + ': ' + Text);
    WriteLn('drivers install ', Operands[1], ': ', Text);
  end
  else
    Result := False;
end;

end.
