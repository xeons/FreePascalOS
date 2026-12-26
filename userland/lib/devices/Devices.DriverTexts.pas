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
  What the Device Manager's Health tab, its Driver tab's module and
  developer parts, and the drivers command's show, health and trace read
  from the device manager (/dev/devices), and their words:

  - health reporters (ControlDevicesListHealthReporters, a page at a
    time) and the actions on them (ControlDevicesHealthAction);
  - a driver's module: its name (a dry run of an unload names the
    module of a node's driver and why it could not go now), its copy
    from ControlDevicesListModules (state, copy number, signed, image
    hash, loaded at, whether a rollback can bring the copy before back);
  - /dev/modules' text: the index's modules that are not loaded, the
    drivers in checking mode and the fault injection rules (read by the
    caller: the file is the running system's);
  - a device's trace ring (DevicePartTrace) and its entries' words.
}
unit Devices.DriverTexts;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  Abi.SystemCalls,
  Devices.Model,
  Devices.ManagerReader;

type
  TDeviceHealthReporters = array of TAbiHealthReporterSummary;
  TModuleSummaries = array of TAbiModuleSummary;
  TDeviceTraceEntries = array of TAbiDeviceTraceEntry;

  { A module of the index, from /dev/modules ("available NAME CLASS N
    rules"). }
  TIndexModule = record
    Name: string;
    State: string;
    LoadClass: string;
  end;
  TIndexModules = array of TIndexModule;

{ --- Health --- }

{ NodeId's reporters (0: every node's); empty when none or on an error. }
function ReadHealthReporters(Reader: TDeviceManagerReader; NodeId: QWord): TDeviceHealthReporters;
function HealthStateText(Flags: LongWord): string;
{ The Health tab's lines. }
procedure WriteHealthLines(Reader: TDeviceManagerReader; Node: TDeviceNode; Lines: TStrings);
{ diagnose, dump, recover or clear on Reporter of NodeId: the error
  (ErrorNone when the device manager took it), whether it ran and its
  text. }
function RunHealthVerb(Reader: TDeviceManagerReader; NodeId: QWord; const Verb, Reporter: string;
  out Done: Boolean; out Text: string): LongInt;
function HealthActionOfVerb(const Verb: string; out Action: LongWord): Boolean;

{ --- Modules --- }

{ The module of Node's driver ('' when it is not a module's), and why
  it could not be unloaded now ('' when it could). }
function ModuleOfNode(Reader: TDeviceManagerReader; Node: TDeviceNode; out Why: string): string;
function ReadModuleSummaries(Reader: TDeviceManagerReader): TModuleSummaries;
{ The live copy of module Name; False if none is loaded. }
function FindLiveModule(constref Summaries: TModuleSummaries; const Name: string;
  out Summary: TAbiModuleSummary): Boolean;
function ModuleStateText(State: LongWord): string;
{ The module lines of the Driver tab and drivers show. }
procedure WriteModuleLines(Reader: TDeviceManagerReader; Node: TDeviceNode; Lines: TStrings);
procedure WriteModuleSummaryLines(constref Summary: TAbiModuleSummary; Lines: TStrings; const Indent: string);

{ /dev/modules' text: the index's modules not loaded now. }
function IndexModulesOf(const ModulesText: string): TIndexModules;
{ The drivers in checking mode ("all" or names, '' when none). }
function CheckedDriversOf(const ModulesText: string): string;
{ Driver's fault injection rules ('' when none). }
function InjectionRulesOf(const ModulesText, Driver: string): string;
function DriverIsCheckedIn(const ModulesText, Driver: string): Boolean;

{ --- Trace --- }

{ NodeId's ring after sequence After: its entries, whether it is on, and
  how many were written since it was turned on. }
function ReadDeviceTrace(Reader: TDeviceManagerReader; NodeId, After: QWord; out Enabled: Boolean;
  out Written: QWord): TDeviceTraceEntries;
function TraceEntryText(constref Entry: TAbiDeviceTraceEntry; StartedAt: QWord): string;
function IoFunctionText(Operation: LongWord): string;

implementation

uses
  SysUtils,
  Devices.ManagerTexts,
  Devices.HealthDumps;

function Chars(const Field: array of Char): string;
begin
  Result := FieldText(Field);
end;

{ --- Health ------------------------------------------------------------------ }

function ReadHealthReporters(Reader: TDeviceManagerReader; NodeId: QWord): TDeviceHealthReporters;
var
  List: TAbiHealthReporterList;
  Index: Integer;
begin
  Result := nil;
  if Reader = nil then
    Exit;
  FillChar(List, SizeOf(List), 0);
  List.NodeId := NodeId;
  repeat
    if Reader.Control(ControlDevicesListHealthReporters, List, SizeOf(List)) <> ErrorNone then
      Exit;
    for Index := 0 to Integer(List.Count) - 1 do
    begin
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := List.Reporters[Index];
    end;
    List.AfterIndex := List.Next;
  until List.More = 0;
end;

function HealthStateText(Flags: LongWord): string;
begin
  if (Flags and DeviceHealthActive) = 0 then
    Result := 'inactive'
  else if (Flags and DeviceHealthInError) <> 0 then
    Result := 'error'
  else
    Result := 'healthy';
  if (Flags and DeviceHealthDumpHeld) <> 0 then
    Result := Result + ', dump held';
end;

function MillisecondsWords(Milliseconds: QWord): string;
begin
  if Milliseconds = 0 then
    Result := 'never'
  else
    Result := Format('%d.%.3d s after start', [Milliseconds div 1000, Milliseconds mod 1000]);
end;

{ The dumps the driver service saved of Reporter (Devices.HealthDumps)
  and the newest's first lines. }
procedure AddSavedDumpLines(const DeviceId, Reporter: string; Lines: TStrings);
const
  ShownLines = 16;
var
  Saved: THealthDumpFiles;
  Text: TStringList;
  Index: Integer;
begin
  Saved := ListHealthDumps(DefaultHealthDumpFolder, DeviceId, Reporter);
  if Length(Saved) = 0 then
    Exit;
  Lines.Add(Format('  Dumps saved: %d (the newest %d are kept), the newest %s:', [Length(Saved), KeptDumpsPerReporter,
    Saved[0].Path]));
  Text := TStringList.Create;
  try
    Text.Text := ReadHealthDump(Saved[0].Path);
    for Index := 0 to Text.Count - 1 do
    begin
      if Index = ShownLines then
      begin
        Lines.Add(Format('    ... %d lines more (devices drivers health DEVICE dumps %s)', [Text.Count - ShownLines,
          Reporter]));
        Break;
      end;
      Lines.Add('    ' + Text[Index]);
    end;
  finally
    Text.Free;
  end;
end;

procedure WriteHealthLines(Reader: TDeviceManagerReader; Node: TDeviceNode; Lines: TStrings);
var
  Reporters: TDeviceHealthReporters;
  Index: Integer;
  Abilities: string;
begin
  if (Reader = nil) or (Node.KernelId = 0) then
  begin
    Lines.Add('Health reporters are the running system''s device manager''s.');
    Exit;
  end;
  Reporters := ReadHealthReporters(Reader, Node.KernelId);
  if Length(Reporters) = 0 then
  begin
    Lines.Add('Its driver has no health reporters.');
    Lines.Add('');
    Lines.Add('Hardware errors naming this device are on the Overview page.');
    Exit;
  end;
  for Index := 0 to High(Reporters) do
  begin
    if Index > 0 then
      Lines.Add('');
    Lines.Add(Format('%s: %s', [Chars(Reporters[Index].Name), HealthStateText(Reporters[Index].Flags)]));
    Lines.Add(Format('  Errors %d, recoveries %d, escalated to the recovery ladder %d', [Reporters[Index].Errors,
      Reporters[Index].Recoveries, Reporters[Index].Escalations]));
    Lines.Add('  Last recovery: ' + MillisecondsWords(Reporters[Index].LastRecoveryTime));
    if (Reporters[Index].Flags and DeviceHealthDumpHeld) <> 0 then
      Lines.Add('  Dump held since ' + MillisecondsWords(Reporters[Index].DumpTime) +
        ' (Action > Health Reporter..., Dump; devices drivers health DEVICE dump ' + Chars(Reporters[Index].Name) + ')');
    if Reporters[Index].GraceMilliseconds <> 0 then
      Lines.Add(Format('  Grace period: %d ms between automatic recoveries', [Reporters[Index].GraceMilliseconds]));
    Abilities := '';
    if (Reporters[Index].Flags and DeviceHealthCanDiagnose) <> 0 then
      Abilities := Abilities + ', diagnose';
    if (Reporters[Index].Flags and DeviceHealthCanDump) <> 0 then
      Abilities := Abilities + ', dump';
    if (Reporters[Index].Flags and DeviceHealthCanRecover) <> 0 then
      Abilities := Abilities + ', recover';
    if (Reporters[Index].Flags and DeviceHealthAutoRecover) <> 0 then
      Abilities := Abilities + ', recovers by itself';
    if Abilities <> '' then
      Lines.Add('  It can' + Copy(Abilities, 2, MaxInt));
    AddSavedDumpLines(HealthDumpDeviceId(Node), Chars(Reporters[Index].Name), Lines);
  end;
end;

function HealthActionOfVerb(const Verb: string; out Action: LongWord): Boolean;
begin
  Result := True;
  if Verb = 'diagnose' then
    Action := DeviceHealthDiagnose
  else if Verb = 'dump' then
    Action := DeviceHealthDump
  else if Verb = 'recover' then
    Action := DeviceHealthRecover
  else if Verb = 'clear' then
    Action := DeviceHealthClearDump
  else
  begin
    Action := 0;
    Result := False;
  end;
end;

function RunHealthVerb(Reader: TDeviceManagerReader; NodeId: QWord; const Verb, Reporter: string;
  out Done: Boolean; out Text: string): LongInt;
var
  Action: TAbiHealthAction;
  Kind: LongWord;
begin
  Done := False;
  Text := '';
  if not HealthActionOfVerb(Verb, Kind) then
    Exit(ErrorInvalidArgument);
  if Reader = nil then
    Exit(ErrorNotFound);
  FillChar(Action, SizeOf(Action), 0);
  Action.Action := Kind;
  Action.NodeId := NodeId;
  SetFieldText(Action.Name, Reporter);
  Result := Reader.Control(ControlDevicesHealthAction, Action, SizeOf(Action));
  if Result <> ErrorNone then
    Exit;
  Done := Action.Done <> 0;
  Text := Chars(Action.Text);
end;

{ --- Modules ----------------------------------------------------------------- }

function ModuleOfNode(Reader: TDeviceManagerReader; Node: TDeviceNode; out Why: string): string;
var
  Action: TAbiModuleAction;
begin
  Result := '';
  Why := '';
  if (Reader = nil) or (Node = nil) or (Node.KernelId = 0) then
    Exit;
  FillChar(Action, SizeOf(Action), 0);
  Action.Action := ModuleActionUnload;
  Action.Flags := ModuleActionDryRun or ModuleActionOfNode;
  Action.Count := LongWord(Node.KernelId);
  if Reader.Control(ControlDevicesModuleAction, Action, SizeOf(Action)) <> ErrorNone then
    Exit;
  if Action.Outcome = ModuleOutcomeNotLoaded then
    Exit;
  Result := Chars(Action.Name);
  if Action.Outcome <> ModuleOutcomeDone then
    Why := Chars(Action.Reason);
end;

function ReadModuleSummaries(Reader: TDeviceManagerReader): TModuleSummaries;
var
  List: ^TAbiModuleList;
  Index: Integer;
begin
  Result := nil;
  if Reader = nil then
    Exit;
  New(List);
  try
    FillChar(List^, SizeOf(List^), 0);
    if Reader.Control(ControlDevicesListModules, List^, SizeOf(List^)) <> ErrorNone then
      Exit;
    SetLength(Result, List^.Count);
    for Index := 0 to Integer(List^.Count) - 1 do
      Result[Index] := List^.Modules[Index];
  finally
    Dispose(List);
  end;
end;

function FindLiveModule(constref Summaries: TModuleSummaries; const Name: string;
  out Summary: TAbiModuleSummary): Boolean;
var
  Index: Integer;
begin
  Summary := Default(TAbiModuleSummary);
  for Index := 0 to High(Summaries) do
    if (Chars(Summaries[Index].Name) = Name) and
       (Summaries[Index].State in [ModuleCopyStateLive, ModuleCopyStateReplacing]) then
    begin
      Summary := Summaries[Index];
      Exit(True);
    end;
  Result := False;
end;

function ModuleStateText(State: LongWord): string;
begin
  case State of
    ModuleCopyStateLive: Result := 'live';
    ModuleCopyStateReplacing: Result := 'replacing';
    ModuleCopyStateGoing: Result := 'going';
    ModuleCopyStateKept: Result := 'unloaded, its memory kept';
    ModuleCopyStateHung: Result := 'left hung';
  else
    Result := 'state ' + IntToStr(State);
  end;
end;

procedure WriteModuleSummaryLines(constref Summary: TAbiModuleSummary; Lines: TStrings; const Indent: string);
var
  Signature, Kind: string;
begin
  if (Summary.Flags and ModuleCopyFlagSigned) <> 0 then
    Signature := 'signed with the build''s module key (checked at load)'
  else
    Signature := 'unsigned (taken only because module.signatures= allows it)';
  Kind := 'demand-loaded';
  if (Summary.Flags and ModuleCopyFlagBootSet) <> 0 then
    Kind := 'boot set';
  if (Summary.Flags and ModuleCopyFlagLibrary) <> 0 then
    Kind := Kind + ', a library';
  Lines.Add(Format('%sModule:     %s, copy %d (%s), %s', [Indent, Chars(Summary.Name), Summary.Copy,
    ModuleStateText(Summary.State), Kind]));
  Lines.Add(Format('%sSignature:  %s', [Indent, Signature]));
  Lines.Add(Format('%sImage:      SHA-512 %.16x..., %d KiB at %.16x', [Indent, Summary.ImageHash,
    Summary.Size div 1024, Summary.Base]));
  Lines.Add(Format('%sLoaded:     %d.%.3d s after start; %d drivers, %d devices, %d references, %d users', [Indent,
    Summary.LoadedAt div 1000, Summary.LoadedAt mod 1000, Summary.Drivers, Summary.Nodes, Summary.References,
    Summary.Users]));
  if (Summary.Flags and ModuleCopyFlagPrevious) <> 0 then
    Lines.Add(Indent + 'Roll back:  the copy it replaced is kept (Action > Roll Back Driver Module; drivers rollback ' +
      Chars(Summary.Name) + ')')
  else
    Lines.Add(Indent + 'Roll back:  no earlier copy is kept');
  if Summary.Note[0] <> #0 then
    Lines.Add(Indent + 'Note:       ' + Chars(Summary.Note));
end;

procedure WriteModuleLines(Reader: TDeviceManagerReader; Node: TDeviceNode; Lines: TStrings);
var
  Name, Why: string;
  Summary: TAbiModuleSummary;
begin
  if (Reader = nil) or (Node.Driver = '') or Node.DriverImplied then
    Exit;
  if Node.DriverMode = 'user' then
  begin
    Lines.Add('Package:    /lib/drivers/' + Node.Driver + ' (user mode: its host process is a program of the ' +
      'driver service''s; packages are checked by pkg when installed)');
    Exit;
  end;
  Name := ModuleOfNode(Reader, Node, Why);
  if Name = '' then
  begin
    Lines.Add('Module:     none: built into the kernel image');
    Exit;
  end;
  if FindLiveModule(ReadModuleSummaries(Reader), Name, Summary) then
    WriteModuleSummaryLines(Summary, Lines, '')
  else
    Lines.Add('Module:     ' + Name);
  if Why <> '' then
    Lines.Add('Unload now: no: ' + Why);
end;

function WordsOf(const Line: string): TStringArray;
begin
  Result := Trim(Line).Split([' '], TStringSplitOptions.ExcludeEmpty);
end;

function IndexModulesOf(const ModulesText: string): TIndexModules;
var
  Lines: TStringList;
  Index: Integer;
  Words: TStringArray;
begin
  Result := nil;
  Lines := TStringList.Create;
  try
    Lines.Text := ModulesText;
    for Index := 0 to Lines.Count - 1 do
    begin
      Words := WordsOf(Lines[Index]);
      if (Length(Words) >= 4) and ((Words[0] = 'available') or (Words[0] = 'failed') or (Words[0] = 'disabled')) and
         (Words[High(Words)] = 'rules') then
      begin
        SetLength(Result, Length(Result) + 1);
        Result[High(Result)].State := Words[0];
        Result[High(Result)].Name := Words[1];
        Result[High(Result)].LoadClass := Words[2];
      end;
    end;
  finally
    Lines.Free;
  end;
end;

function LineValue(const ModulesText, Prefix: string): string;
var
  Lines: TStringList;
  Index: Integer;
begin
  Result := '';
  Lines := TStringList.Create;
  try
    Lines.Text := ModulesText;
    for Index := 0 to Lines.Count - 1 do
      if Copy(Lines[Index], 1, Length(Prefix)) = Prefix then
        Exit(Trim(Copy(Lines[Index], Length(Prefix) + 1, MaxInt)));
  finally
    Lines.Free;
  end;
end;

function CheckedDriversOf(const ModulesText: string): string;
begin
  Result := LineValue(ModulesText, 'checking ');
end;

function DriverIsCheckedIn(const ModulesText, Driver: string): Boolean;
var
  Names: TStringArray;
  Name: string;
begin
  Result := False;
  Names := CheckedDriversOf(ModulesText).Split([',']);
  for Name in Names do
    if (Name = 'all') or (Name = Driver) then
      Exit(True);
end;

function InjectionRulesOf(const ModulesText, Driver: string): string;
begin
  Result := LineValue(ModulesText, 'inject ' + Driver + ': ');
end;

{ --- Trace ------------------------------------------------------------------- }

function ReadDeviceTrace(Reader: TDeviceManagerReader; NodeId, After: QWord; out Enabled: Boolean;
  out Written: QWord): TDeviceTraceEntries;
var
  Trace: ^TAbiDeviceTrace;
  Index: Integer;
begin
  Result := nil;
  Enabled := False;
  Written := 0;
  if Reader = nil then
    Exit;
  New(Trace);
  try
    repeat
      FillChar(Trace^, SizeOf(Trace^), 0);
      Trace^.Header.NodeId := NodeId;
      Trace^.Header.Part := DevicePartTrace;
      Trace^.After := After;
      if Reader.Control(ControlDevicesDescribeNode, Trace^, SizeOf(Trace^)) <> ErrorNone then
        Exit;
      Enabled := Trace^.Enabled <> 0;
      Written := Trace^.Written;
      for Index := 0 to Integer(Trace^.Count) - 1 do
      begin
        SetLength(Result, Length(Result) + 1);
        Result[High(Result)] := Trace^.Entries[Index];
      end;
      { The kernel says where it stopped; a ring written faster than it
        is read is bounded by its length. }
      if Trace^.After <= After then
        Break;
      After := Trace^.After;
    until (Trace^.More = 0) or (Length(Result) >= DeviceTraceRingLength);
  finally
    Dispose(Trace);
  end;
end;

function IoFunctionText(Operation: LongWord): string;
begin
  case Operation of
    0: Result := 'open';
    1: Result := 'close';
    2: Result := 'read';
    3: Result := 'write';
    4: Result := 'control';
    5: Result := 'flush';
    6: Result := 'map';
    7: Result := 'discard';
  else
    Result := 'function ' + IntToStr(Operation);
  end;
end;

function StatusWords(Status: LongInt): string;
begin
  if Status = 0 then
    Result := 'done'
  else
    Result := 'error ' + IntToStr(Status);
end;

function TraceEntryText(constref Entry: TAbiDeviceTraceEntry; StartedAt: QWord): string;
var
  Time: string;
  Elapsed: QWord;
begin
  Elapsed := 0;
  if Entry.Time > StartedAt then
    Elapsed := Entry.Time - StartedAt;
  Time := Format('%6d %4d.%.6d', [Entry.Sequence, Elapsed div 1000000000, (Elapsed mod 1000000000) div 1000]);
  case Entry.Kind of
    DeviceTraceRequestStarted:
      if Entry.Operation = 4 then
        Result := Format('%s  -> %s code %x', [Time, IoFunctionText(Entry.Operation), Entry.Value])
      else
        Result := Format('%s  -> %s %d bytes at %d', [Time, IoFunctionText(Entry.Operation), Entry.Length,
          Entry.Offset]);
    DeviceTraceRequestFinished:
      Result := Format('%s  <- %s %s, %d bytes, %d us in the driver', [Time, IoFunctionText(Entry.Operation),
        StatusWords(Entry.Status), Entry.Length, Entry.Value div 1000]);
    DeviceTraceTransferStarted:
      if Entry.Flags <> 0 then
        Result := Time + '  -> transfer (write)'
      else
        Result := Time + '  -> transfer (read)';
    DeviceTraceTransferFinished:
      Result := Format('%s  <- transfer %s, %d bytes', [Time, StatusWords(Entry.Status), Entry.Length]);
    DeviceTraceEvent:
      Result := Format('%s  event %s', [Time, DeviceEventKindText(Entry.Operation)]);
  else
    Result := Format('%s  kind %d', [Time, Entry.Kind]);
  end;
end;

end.
