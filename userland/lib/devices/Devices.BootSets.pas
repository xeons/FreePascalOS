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
  The per-machine boot set (docs/architecture/boot-set.md, "This
  machine's boot set"): the build's boot set (the generic one, every
  storage and input boot module) less the modules that drive nothing on
  this machine, decided from the device manager's module list (each
  module's Nodes: the devices its drivers drive).

  On the boot volume's \FreePascalOS\boot\:

    boot-set          this machine's: a "machine" line, then "module"
                      lines in the generic file's order
    boot-set.generic  the build's, kept as it came; the boot menu's
                      second choice (bootset=generic) reads it
    NAME.fmod         every boot module, as before (both sets use them)

  and \FreePascalOS\menu.txt starts the first choice at once (timeout =
  0: the menu only shows while a key is held) with the generic set as
  its second choice.

  A module stays when one of its drivers drives a device here, when it
  has no rules (i8042: no device of its own to judge it by), when a
  module that stays depends on it (usb-core for usb-hid), or, when the
  set is brought up to date, when the set had it already: the set only
  grows after the installation, so a disk that is unplugged for one
  boot keeps its driver. A module the generic set no longer names (a
  new kernel's) is dropped. The installer writes the set
  (Installation.BootFiles); the driver service brings it up to date
  when a boot module comes to drive a device it left out (one loaded
  from /lib/modules: a disk controller added, a USB keyboard plugged).
}
unit Devices.BootSets;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  SysUtils,
  Abi.SystemCalls,
  Devices.ManagerReader;

const
  BootSetFileName = 'boot-set';
  GenericBootSetFileName = 'boot-set.generic';
  BootMenuFileName = 'menu.txt';
  BootSetFolder = 'FreePascalOS/boot';
  MachineKeyword = 'machine';
  GenericBootSetOption = 'bootset=generic';

type
  TBootSetFile = record
    Machine: Boolean;
    InterfaceLine: string;
    Modules: array of string;
  end;

  { A module of the running kernel, as the device manager lists it. }
  TBootSetModuleUse = record
    Name: string;
    Nodes: LongWord;
  end;
  TBootSetModuleUses = array of TBootSetModuleUse;

  { What modules.index says of one module. }
  TIndexedModule = record
    Name: string;
    Depends: array of string;
    RuleCount: Integer;
  end;
  TIndexedModules = array of TIndexedModule;

  TMachineBootSet = record
    Modules: array of string;
    { Why each stays ("drives 2 devices", "no rules", "usb-hid needs
      it", "kept"), parallel to Modules. }
    Reasons: array of string;
    LeftOut: array of string;
  end;

function ParseBootSetText(const Text: string): TBootSetFile;
function ParseModuleIndex(const Text: string): TIndexedModules;
{ The set for this machine: Generic's modules that drive devices (ModuleUses),
  have no rules or are needed by one that stays, and, with Current a
  machine set, the ones it named. }
function ChooseMachineBootSet(constref Generic: TBootSetFile; constref Index: TIndexedModules;
  constref ModuleUses: TBootSetModuleUses; constref Current: TBootSetFile): TMachineBootSet;
function MachineBootSetText(constref Generic: TBootSetFile; constref Chosen: TMachineBootSet;
  const Writer: string): string;
{ menu.txt of an installed system: this machine's set at once, the
  generic one as the second choice. }
function MachineBootMenuText: string;
{ The live modules and their devices (ControlDevicesListModules). }
function ReadModuleUses(Reader: TDeviceManagerReader; out ModuleUses: TBootSetModuleUses): Boolean;
function SameModules(const First, Second: array of string): Boolean;
{ The running kernel's modules.index (/lib/modules/RELEASE/). }
function RunningModuleIndexPath: string;

type
  TBootSetUpdate = record
    { The set was written (Changed) or is as it was. }
    Changed: Boolean;
    Modules: array of string;
    Added: array of string;
    LeftOut: array of string;
    Problem: string;
  end;

{ Writes this machine's boot set into Folder (an ESP's FreePascalOS
  folder): boot-set.generic from the generic boot-set when it is not
  there yet, boot-set for this machine, menu.txt when Folder has none.
  OnlyIfMachine: leaves a generic boot-set as it is (the driver
  service's update; an image that was never installed keeps the
  generic set). False with Problem when nothing could be decided. }
function UpdateMachineBootSet(const Folder, Writer: string; Reader: TDeviceManagerReader;
  OnlyIfMachine: Boolean; out Update: TBootSetUpdate): Boolean;

implementation

uses
  Sys.Information;

function Words(const Line: string): TStringArray;
begin
  Result := Trim(Line).Split([' ', #9], TStringSplitOptions.ExcludeEmpty);
end;

function ParseBootSetText(const Text: string): TBootSetFile;
var
  Lines: TStringArray;
  Line: string;
  Parts: TStringArray;
begin
  Result := Default(TBootSetFile);
  Lines := Text.Split([#10]);
  for Line in Lines do
  begin
    Parts := Words(Line);
    if (Length(Parts) = 0) or (Parts[0][1] = '#') then
      Continue;
    if (Parts[0] = MachineKeyword) and (Length(Parts) = 1) then
      Result.Machine := True
    else if Parts[0] = 'interface' then
      Result.InterfaceLine := Trim(Line)
    else if (Parts[0] = 'module') and (Length(Parts) = 2) then
    begin
      SetLength(Result.Modules, Length(Result.Modules) + 1);
      Result.Modules[High(Result.Modules)] := Parts[1];
    end;
  end;
end;

function ParseModuleIndex(const Text: string): TIndexedModules;
var
  Lines: TStringArray;
  Line: string;
  Parts: TStringArray;
  Index: Integer;
begin
  Result := nil;
  Lines := Text.Split([#10]);
  for Line in Lines do
  begin
    Parts := Words(Line);
    if Length(Parts) < 2 then
      Continue;
    if Parts[0] = 'module' then
    begin
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := Default(TIndexedModule);
      Result[High(Result)].Name := Parts[1];
    end
    else if Length(Result) = 0 then
      Continue
    else if Parts[0] = 'depends' then
      for Index := 1 to High(Parts) do
      begin
        SetLength(Result[High(Result)].Depends, Length(Result[High(Result)].Depends) + 1);
        Result[High(Result)].Depends[High(Result[High(Result)].Depends)] := Parts[Index];
      end
    else if Parts[0] = 'rule' then
      Inc(Result[High(Result)].RuleCount);
  end;
end;

function FindIndexed(constref Index: TIndexedModules; const Name: string): Integer;
var
  Position: Integer;
begin
  for Position := 0 to High(Index) do
    if Index[Position].Name = Name then
      Exit(Position);
  Result := -1;
end;

function Contains(const List: array of string; const Name: string): Boolean;
var
  Item: string;
begin
  for Item in List do
    if Item = Name then
      Exit(True);
  Result := False;
end;

function SameModules(const First, Second: array of string): Boolean;
var
  Position: Integer;
begin
  if Length(First) <> Length(Second) then
    Exit(False);
  for Position := 0 to High(First) do
    if First[Position] <> Second[Position] then
      Exit(False);
  Result := True;
end;

function ChooseMachineBootSet(constref Generic: TBootSetFile; constref Index: TIndexedModules;
  constref ModuleUses: TBootSetModuleUses; constref Current: TBootSetFile): TMachineBootSet;
var
  Reasons: array of string;
  Position, Found, Other: Integer;
  Name, Dependency: string;
  Changed: Boolean;
begin
  Result := Default(TMachineBootSet);
  SetLength(Reasons, Length(Generic.Modules));
  for Position := 0 to High(Generic.Modules) do
  begin
    Name := Generic.Modules[Position];
    Reasons[Position] := '';
    for Other := 0 to High(ModuleUses) do
      if (ModuleUses[Other].Name = Name) and (ModuleUses[Other].Nodes > 0) then
        if ModuleUses[Other].Nodes = 1 then
          Reasons[Position] := 'drives 1 device'
        else
          Reasons[Position] := Format('drives %d devices', [ModuleUses[Other].Nodes]);
    Found := FindIndexed(Index, Name);
    if (Reasons[Position] = '') and ((Found < 0) or (Index[Found].RuleCount = 0)) then
      Reasons[Position] := 'no rules: nothing to judge it by';
    if (Reasons[Position] = '') and Current.Machine and Contains(Current.Modules, Name) then
      Reasons[Position] := 'kept: the set had it';
  end;
  { The modules those need, until nothing changes. }
  repeat
    Changed := False;
    for Position := 0 to High(Generic.Modules) do
    begin
      if Reasons[Position] = '' then
        Continue;
      Found := FindIndexed(Index, Generic.Modules[Position]);
      if Found < 0 then
        Continue;
      for Dependency in Index[Found].Depends do
        for Other := 0 to High(Generic.Modules) do
          if (Generic.Modules[Other] = Dependency) and (Reasons[Other] = '') then
          begin
            Reasons[Other] := Generic.Modules[Position] + ' needs it';
            Changed := True;
          end;
    end;
  until not Changed;
  for Position := 0 to High(Generic.Modules) do
    if Reasons[Position] <> '' then
    begin
      SetLength(Result.Modules, Length(Result.Modules) + 1);
      Result.Modules[High(Result.Modules)] := Generic.Modules[Position];
      SetLength(Result.Reasons, Length(Result.Reasons) + 1);
      Result.Reasons[High(Result.Reasons)] := Reasons[Position];
    end
    else
    begin
      SetLength(Result.LeftOut, Length(Result.LeftOut) + 1);
      Result.LeftOut[High(Result.LeftOut)] := Generic.Modules[Position];
    end;
end;

function MachineBootSetText(constref Generic: TBootSetFile; constref Chosen: TMachineBootSet;
  const Writer: string): string;
var
  Position: Integer;
begin
  Result := '# This machine''s boot set (docs/architecture/boot-set.md), written by ' + Writer + #10 +
    '# from the devices it has: the build''s boot set (boot-set.generic) less the' + #10 +
    '# modules that drive nothing here. The boot menu''s second choice' + #10 +
    '# (bootset=generic) reads boot-set.generic instead.' + #10;
  if Length(Chosen.LeftOut) > 0 then
    Result := Result + '# Left out: ' + string.Join(' ', Chosen.LeftOut) + #10;
  Result := Result + MachineKeyword + #10;
  if Generic.InterfaceLine <> '' then
    Result := Result + Generic.InterfaceLine + #10;
  for Position := 0 to High(Chosen.Modules) do
    Result := Result + 'module ' + Chosen.Modules[Position] + #10;
  for Position := 0 to High(Chosen.Modules) do
    Result := Result + '# ' + Chosen.Modules[Position] + ': ' + Chosen.Reasons[Position] + #10;
end;

function MachineBootMenuText: string;
begin
  Result := '# The installed system''s boot menu (docs/architecture/boot-set.md): the first' + #10 +
    '# choice starts at once; hold a key while the loader starts to see the menu.' + #10 +
    'timeout = 0' + #10 +
    'FreePascalOS |' + #10 +
    'FreePascalOS with the generic boot set (every storage and input driver) | ' + GenericBootSetOption + #10;
end;

function ReadModuleUses(Reader: TDeviceManagerReader; out ModuleUses: TBootSetModuleUses): Boolean;
var
  List: ^TAbiModuleList;
  Position: Integer;
begin
  ModuleUses := nil;
  Result := False;
  if Reader = nil then
    Exit;
  New(List);
  try
    FillChar(List^, SizeOf(List^), 0);
    if Reader.Control(ControlDevicesListModules, List^, SizeOf(List^)) <> ErrorNone then
      Exit;
    for Position := 0 to Integer(List^.Count) - 1 do
      if List^.Modules[Position].State in [ModuleCopyStateLive, ModuleCopyStateReplacing] then
      begin
        SetLength(ModuleUses, Length(ModuleUses) + 1);
        ModuleUses[High(ModuleUses)].Name := FieldText(List^.Modules[Position].Name);
        ModuleUses[High(ModuleUses)].Nodes := List^.Modules[Position].Nodes;
      end;
    Result := True;
  finally
    Dispose(List);
  end;
end;

function ReadWholeFile(const Path: string; out Text: string): Boolean;
var
  Lines: TStringList;
begin
  Text := '';
  if not FileExists(Path) then
    Exit(False);
  Lines := TStringList.Create;
  try
    try
      Lines.LoadFromFile(Path);
      Text := Lines.Text;
      Result := True;
    except
      Result := False;
    end;
  finally
    Lines.Free;
  end;
end;

{ Written beside, then renamed over: a boot volume never holds half a
  boot set. }
function WriteWholeFile(const Path, Text: string): Boolean;
var
  Stream: TFileStream;
  Temporary: string;
begin
  Result := False;
  Temporary := Path + '.new';
  try
    Stream := TFileStream.Create(Temporary, fmCreate);
    try
      if Length(Text) > 0 then
        Stream.WriteBuffer(Text[1], Length(Text));
    finally
      Stream.Free;
    end;
  except
    Exit;
  end;
  if FileExists(Path) and not DeleteFile(Path) then
    Exit;
  Result := RenameFile(Temporary, Path);
end;

function RunningModuleIndexPath: string;
var
  Information: TSystemInformation;
begin
  Information := Default(TSystemInformation);
  if GetSystemInformation(Information) <> 0 then
    Exit('');
  Result := '/lib/modules/' + StrPas(PChar(@Information.Release[0])) + '/modules.index';
end;

function UpdateMachineBootSet(const Folder, Writer: string; Reader: TDeviceManagerReader;
  OnlyIfMachine: Boolean; out Update: TBootSetUpdate): Boolean;
var
  BootFolder, Text, IndexText, NewText: string;
  Generic, Current: TBootSetFile;
  ModuleUses: TBootSetModuleUses;
  Chosen: TMachineBootSet;
  Name: string;
begin
  Result := False;
  Update := Default(TBootSetUpdate);
  BootFolder := IncludeTrailingPathDelimiter(Folder) + 'boot/';
  if not ReadWholeFile(BootFolder + BootSetFileName, Text) then
  begin
    Update.Problem := 'no ' + BootFolder + BootSetFileName;
    Exit;
  end;
  Current := ParseBootSetText(Text);
  if OnlyIfMachine and not Current.Machine then
  begin
    Update.Problem := 'the boot set is the generic one';
    Exit;
  end;
  if not ReadWholeFile(BootFolder + GenericBootSetFileName, Text) then
  begin
    if Current.Machine then
    begin
      Update.Problem := 'no ' + BootFolder + GenericBootSetFileName + ' to choose from';
      Exit;
    end;
    { The live medium's set is the generic one: kept as it came. }
    if not ReadWholeFile(BootFolder + BootSetFileName, Text) or
       not WriteWholeFile(BootFolder + GenericBootSetFileName, Text) then
    begin
      Update.Problem := 'cannot write ' + BootFolder + GenericBootSetFileName;
      Exit;
    end;
  end;
  Generic := ParseBootSetText(Text);
  if not ReadWholeFile(RunningModuleIndexPath, IndexText) then
  begin
    Update.Problem := 'no ' + RunningModuleIndexPath;
    Exit;
  end;
  if not ReadModuleUses(Reader, ModuleUses) then
  begin
    Update.Problem := 'the device manager lists no modules';
    Exit;
  end;
  Chosen := ChooseMachineBootSet(Generic, ParseModuleIndex(IndexText), ModuleUses, Current);
  Update.Modules := Chosen.Modules;
  Update.LeftOut := Chosen.LeftOut;
  for Name in Chosen.Modules do
    if not Current.Machine or not Contains(Current.Modules, Name) then
    begin
      SetLength(Update.Added, Length(Update.Added) + 1);
      Update.Added[High(Update.Added)] := Name;
    end;
  if not (Current.Machine and SameModules(Current.Modules, Chosen.Modules)) then
  begin
    NewText := MachineBootSetText(Generic, Chosen, Writer);
    if not WriteWholeFile(BootFolder + BootSetFileName, NewText) then
    begin
      Update.Problem := 'cannot write ' + BootFolder + BootSetFileName;
      Exit;
    end;
    Update.Changed := True;
  end;
  if not FileExists(IncludeTrailingPathDelimiter(Folder) + BootMenuFileName) and
     not WriteWholeFile(IncludeTrailingPathDelimiter(Folder) + BootMenuFileName, MachineBootMenuText) then
  begin
    Update.Problem := 'cannot write ' + IncludeTrailingPathDelimiter(Folder) + BootMenuFileName;
    Exit;
  end;
  Result := True;
end;

end.
