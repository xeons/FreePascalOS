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
  A module's manifest and the module index, read (docs/architecture/
  module-loader.md, "Manifest and index"). Both are lines of words;
  the index (/lib/modules/VERSION/modules.index, written by
  scripts/build-modules.py as Linux's depmod writes modules.alias and
  modules.dep) is the kernel's interface version and every module's
  manifest after it:

    interface 3F09A1C2D4E5B6A7
    module usb-video
    file usb-video.fmod
    class demand
    library
    depends usb-video-core
    firmware intel/ibt-0040-0041.sfi
    rule usb usb:ic0Eisc01
    rule pci pci:v8086d4DF0
    rule usb usb:v046Dp0825 device

  "class" is the load class: demand (loaded when a device matches a
  rule), boot (the boot set: the UEFI loader reads it from the ESP and
  the kernel links it before the system volume is there, Modules.
  BootSet; one the boot set did not bring is loaded at the boot pass
  as a demand module), system (loaded with the boot pass, whatever is
  there: a driver with no device node) or disabled (only by name).
  "safe" marks a module safe mode loads by demand too (input and what
  it needs: the I2C and GPIO controllers below a touchpad), as Windows'
  SafeBoot\Minimal lists the drivers safe mode starts.
  "library" marks a library module, whose symbols the modules that
  name it in "depends" are linked against (Modules.Loader). A
  rule is a bus, a rule's text as FormatMatchRule writes it
  (Io.MatchRuleText) and, for USB, "device" when the driver binds
  whole devices rather than interfaces. "#" starts a comment line.

  The text is parsed in place: words are ended with NUL where they
  stand, and every name points into it, so the caller keeps it. Plain
  Pascal: make module-loader-host-test reads index files with it.
}
unit Modules.Manifest;

{$mode objfpc}
{$pointermath on}

interface

uses
  Io.DeviceMatching;

const
  ModuleMaximumDependencies = 8;
  ModuleMaximumFirmware = 8;

type
  TModuleLoadClass = (ModuleLoadDemand, ModuleLoadBoot, ModuleLoadSystem, ModuleLoadDisabled);

  PModuleListEntry = ^TModuleListEntry;
  TModuleListEntry = record
    Name: PChar;
    FileName: PChar;
    LoadClass: TModuleLoadClass;
    { A library module: it offers its symbols to its dependents. }
    IsLibrary: Boolean;
    { Loaded by demand in safe mode too. }
    SafeMode: Boolean;
    Depends: array[0..ModuleMaximumDependencies - 1] of PChar;
    DependencyCount: LongInt;
    Firmware: array[0..ModuleMaximumFirmware - 1] of PChar;
    FirmwareCount: LongInt;
    { Its rules: FirstRule .. FirstRule + RuleCount - 1 of the list's. }
    FirstRule: LongInt;
    RuleCount: LongInt;
  end;

  PModuleRule = ^TModuleRule;
  TModuleRule = record
    Module: LongInt;
    { The driver binds whole USB devices (DriverFlagUsbDevice). }
    UsbDevice: Boolean;
    Text: PChar;
    Match: TDeviceMatch;
  end;

  TModuleListStatus = (ModuleListValid, ModuleListUnknownKey, ModuleListMissingWord, ModuleListTooManyWords,
    ModuleListBadInterface, ModuleListLineOutsideModule, ModuleListTooManyModules, ModuleListTooManyRules,
    ModuleListTooManyDependencies, ModuleListBadClass, ModuleListBadBus, ModuleListBadRule,
    ModuleListDuplicateModule);

  { The caller gives the arrays (CountModuleList says how large). }
  TModuleList = record
    InterfaceVersion: QWord;
    HasInterface: Boolean;
    Modules: PModuleListEntry;
    ModuleCount: LongInt;
    ModuleCapacity: LongInt;
    Rules: PModuleRule;
    RuleCount: LongInt;
    RuleCapacity: LongInt;
    { The line a failure is on (from 1). }
    FailedLine: LongInt;
  end;

{ How many modules and rules Text (NUL ended) has, before parsing. }
procedure CountModuleList(Text: PChar; out ModuleCount, RuleCount: LongInt);
{ Parses Text in place into List. }
function ParseModuleList(Text: PChar; var List: TModuleList): TModuleListStatus;
function ModuleListStatusText(Status: TModuleListStatus): PChar;
{ The module of the list named Name; -1 if none. }
function FindListModule(constref List: TModuleList; Name: PChar): LongInt;
function ModuleLoadClassText(LoadClass: TModuleLoadClass): PChar;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Io.MatchRuleText;

const
  MaximumWords = 4;

type
  TLineWords = record
    Words: array[0..MaximumWords - 1] of PChar;
    Count: LongInt;
    TooMany: Boolean;
  end;

function NamesEqual(First, Second: PChar): Boolean;
begin
  while (First^ <> #0) and (First^ = Second^) do
  begin
    Inc(First);
    Inc(Second);
  end;
  Result := First^ = Second^;
end;

{ Splits the line at Text (up to #10 or NUL) into words, ending each
  with NUL; returns where the next line starts (nil after the last). }
function SplitLine(Text: PChar; out Line: TLineWords): PChar;
begin
  Line.Count := 0;
  Line.TooMany := False;
  while True do
  begin
    while (Text^ = ' ') or (Text^ = #9) or (Text^ = #13) do
    begin
      Text^ := #0;
      Inc(Text);
    end;
    if Text^ = #0 then
      Exit(nil);
    if Text^ = #10 then
    begin
      Text^ := #0;
      Exit(Text + 1);
    end;
    if Line.Count < MaximumWords then
      Line.Words[Line.Count] := Text
    else
      Line.TooMany := True;
    Inc(Line.Count);
    while not (Text^ in [#0, #9, #10, #13, ' ']) do
      Inc(Text);
  end;
end;

procedure CountModuleList(Text: PChar; out ModuleCount, RuleCount: LongInt);
var
  LineStart: Boolean;
begin
  ModuleCount := 0;
  RuleCount := 0;
  LineStart := True;
  while Text^ <> #0 do
  begin
    if LineStart then
    begin
      while (Text^ = ' ') or (Text^ = #9) do
        Inc(Text);
      if (Text[0] = 'm') and (Text[1] = 'o') and (Text[2] = 'd') and (Text[3] = 'u') and (Text[4] = 'l') and
         (Text[5] = 'e') and (Text[6] in [' ', #9]) then
        Inc(ModuleCount)
      else if (Text[0] = 'r') and (Text[1] = 'u') and (Text[2] = 'l') and (Text[3] = 'e') and (Text[4] in [' ', #9]) then
        Inc(RuleCount);
      if Text^ = #0 then
        Break;
    end;
    LineStart := Text^ = #10;
    Inc(Text);
  end;
end;

function ParseHexWord(Text: PChar; out Value: QWord): Boolean;
var
  Count: LongInt;
  Digit: LongWord;
begin
  Value := 0;
  Count := 0;
  while Text^ <> #0 do
  begin
    case Text^ of
      '0'..'9': Digit := Ord(Text^) - Ord('0');
      'A'..'F': Digit := Ord(Text^) - Ord('A') + 10;
      'a'..'f': Digit := Ord(Text^) - Ord('a') + 10;
    else
      Exit(False);
    end;
    Value := (Value shl 4) or Digit;
    Inc(Count);
    Inc(Text);
  end;
  Result := (Count > 0) and (Count <= 16);
end;

function ParseLoadClass(Text: PChar; out LoadClass: TModuleLoadClass): Boolean;
begin
  Result := True;
  if NamesEqual(Text, 'demand') then
    LoadClass := ModuleLoadDemand
  else if NamesEqual(Text, 'boot') then
    LoadClass := ModuleLoadBoot
  else if NamesEqual(Text, 'system') then
    LoadClass := ModuleLoadSystem
  else if NamesEqual(Text, 'disabled') then
    LoadClass := ModuleLoadDisabled
  else
    Result := False;
end;

function ModuleLoadClassText(LoadClass: TModuleLoadClass): PChar;
begin
  case LoadClass of
    ModuleLoadDemand: Result := 'demand';
    ModuleLoadBoot: Result := 'boot';
    ModuleLoadSystem: Result := 'system';
  else
    Result := 'disabled';
  end;
end;

function FindListModule(constref List: TModuleList; Name: PChar): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to List.ModuleCount - 1 do
    if NamesEqual(List.Modules[Index].Name, Name) then
      Exit(Index);
  Result := -1;
end;

function ParseLine(var Line: TLineWords; var List: TModuleList): TModuleListStatus;
var
  Key: PChar;
  Entry: PModuleListEntry;
  Rule: PModuleRule;
  Bus: LongWord;
begin
  Result := ModuleListValid;
  Key := Line.Words[0];
  if (Key^ = '#') or NamesEqual(Key, 'description') then
    { A description is read by the build and the Device Manager, its
      words as they are. }
    Exit;
  if Line.TooMany then
    Exit(ModuleListTooManyWords);
  if NamesEqual(Key, 'library') or NamesEqual(Key, 'safe') then
  begin
    if Line.Count <> 1 then
      Exit(ModuleListTooManyWords);
    if List.ModuleCount = 0 then
      Exit(ModuleListLineOutsideModule);
    if Key^ = 'l' then
      List.Modules[List.ModuleCount - 1].IsLibrary := True
    else
      List.Modules[List.ModuleCount - 1].SafeMode := True;
    Exit;
  end;
  if Line.Count < 2 then
    Exit(ModuleListMissingWord);
  if NamesEqual(Key, 'interface') then
  begin
    if (Line.Count <> 2) or not ParseHexWord(Line.Words[1], List.InterfaceVersion) then
      Exit(ModuleListBadInterface);
    List.HasInterface := True;
    Exit;
  end;
  if NamesEqual(Key, 'module') then
  begin
    if Line.Count <> 2 then
      Exit(ModuleListTooManyWords);
    if List.ModuleCount >= List.ModuleCapacity then
      Exit(ModuleListTooManyModules);
    if FindListModule(List, Line.Words[1]) >= 0 then
      Exit(ModuleListDuplicateModule);
    Entry := @List.Modules[List.ModuleCount];
    ZeroMemory(@Entry^, SizeOf(Entry^));
    Entry^.Name := Line.Words[1];
    Entry^.LoadClass := ModuleLoadDemand;
    Entry^.FirstRule := List.RuleCount;
    Inc(List.ModuleCount);
    Exit;
  end;
  if List.ModuleCount = 0 then
    Exit(ModuleListLineOutsideModule);
  Entry := @List.Modules[List.ModuleCount - 1];
  if NamesEqual(Key, 'rule') then
  begin
    if (Line.Count < 3) or (Line.Count > 4) then
      Exit(ModuleListMissingWord);
    if List.RuleCount >= List.RuleCapacity then
      Exit(ModuleListTooManyRules);
    if not ParseBusName(Line.Words[1], Bus) then
      Exit(ModuleListBadBus);
    Rule := @List.Rules[List.RuleCount];
    Rule^.Module := List.ModuleCount - 1;
    Rule^.Text := Line.Words[2];
    Rule^.UsbDevice := False;
    if Line.Count = 4 then
    begin
      if (Bus <> DeviceBusUsb) or not NamesEqual(Line.Words[3], 'device') then
        Exit(ModuleListBadRule);
      Rule^.UsbDevice := True;
    end;
    if not ParseMatchRule(Bus, Rule^.Text, Rule^.Match) then
      Exit(ModuleListBadRule);
    Inc(List.RuleCount);
    Inc(Entry^.RuleCount);
    Exit;
  end;
  if Line.Count <> 2 then
    Exit(ModuleListTooManyWords);
  if NamesEqual(Key, 'file') then
    Entry^.FileName := Line.Words[1]
  else if NamesEqual(Key, 'class') then
  begin
    if not ParseLoadClass(Line.Words[1], Entry^.LoadClass) then
      Exit(ModuleListBadClass);
  end
  else if NamesEqual(Key, 'depends') then
  begin
    if Entry^.DependencyCount >= ModuleMaximumDependencies then
      Exit(ModuleListTooManyDependencies);
    Entry^.Depends[Entry^.DependencyCount] := Line.Words[1];
    Inc(Entry^.DependencyCount);
  end
  else if NamesEqual(Key, 'firmware') then
  begin
    if Entry^.FirmwareCount >= ModuleMaximumFirmware then
      Exit(ModuleListTooManyDependencies);
    Entry^.Firmware[Entry^.FirmwareCount] := Line.Words[1];
    Inc(Entry^.FirmwareCount);
  end
  else if NamesEqual(Key, 'version') then
    { Read by the build and the Device Manager, not the loader. }
  else
    Result := ModuleListUnknownKey;
end;

function ParseModuleList(Text: PChar; var List: TModuleList): TModuleListStatus;
var
  Line: TLineWords;
  Next: PChar;
  LineNumber: LongInt;
begin
  List.ModuleCount := 0;
  List.RuleCount := 0;
  List.HasInterface := False;
  List.InterfaceVersion := 0;
  List.FailedLine := 0;
  LineNumber := 0;
  Next := Text;
  while Next <> nil do
  begin
    Inc(LineNumber);
    Next := SplitLine(Next, Line);
    if Line.Count = 0 then
      Continue;
    Result := ParseLine(Line, List);
    if Result <> ModuleListValid then
    begin
      List.FailedLine := LineNumber;
      Exit;
    end;
  end;
  Result := ModuleListValid;
end;

function ModuleListStatusText(Status: TModuleListStatus): PChar;
begin
  case Status of
    ModuleListValid: Result := 'valid';
    ModuleListUnknownKey: Result := 'a line of an unknown kind';
    ModuleListMissingWord: Result := 'a line with words missing';
    ModuleListTooManyWords: Result := 'a line with too many words';
    ModuleListBadInterface: Result := 'an interface version that is not hexadecimal';
    ModuleListLineOutsideModule: Result := 'a line before the first module';
    ModuleListTooManyModules: Result := 'more modules than counted';
    ModuleListTooManyRules: Result := 'more rules than counted';
    ModuleListTooManyDependencies: Result := 'too many dependencies or firmware files';
    ModuleListBadClass: Result := 'a load class that is not demand, boot, system or disabled';
    ModuleListBadBus: Result := 'a rule for an unknown bus';
    ModuleListBadRule: Result := 'a rule that is no match rule';
  else
    Result := 'a module named twice';
  end;
end;

end.
