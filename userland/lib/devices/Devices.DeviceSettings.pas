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
  The Device Manager's persistent actions and their undo
  (driver-framework-device-manager.md, "Undo"): what an administrator
  set for a device or a driver, kept across boots, and the journal of
  actions with their inverses.

  /var/lib/drivers/settings.txt, one setting a line, a tab between the
  fields:
    disabled   NODE      yes             the device is left without a
                                         driver (devices disable)
    driver     NODE      DRIVER          bind this driver (devices bind
                                         NODE DRIVER --always)
    idle-power NODE      on|off          allow idle power-down or keep
                                         it powered up
    wake       NODE      on|off          allow or forbid wake
    approval   NODE      allow|block     an external device's tunnel
                                         (USB4 and external PCIe)
    driver-disabled NAME yes             the driver is not loaded or
                                         bound (drivers disable)
  The driver service gives them to the kernel at every start
  (DriverService.Settings). The file is written whole to a new file
  then renamed over the old one, so a stop while writing keeps the
  old.

  /var/lib/drivers/actions.txt, the journal, one action a line (the
  last KeptJournalEntries): number, time, who, verb, target, value,
  the inverse verb and value ("" when it cannot be undone), the number
  of the action that undid it (0: none), the number it undoes (an undo
  is an action of its own, with its own impact, not a rewind), "auto"
  for an automatic undo (a provisional action not kept, a swap rolled
  back), a note, and the boot's start (the wall clock less the time
  since start, in nanoseconds) with the time since start in
  milliseconds, which put this boot's actions in its timeline
  (AddJournalEvents: kind "action", their undo named).

  Verbs: disable, enable, bind (an override), unbind-override (back to
  the matcher's choice), idle-power, wake, allow, block,
  driver-disable, driver-enable. Their inverses are computed from the
  setting before (InverseOf). Actions that cannot be undone say why
  before they are done (NotUndoableReason): reset (the device's own
  state is lost), forget (the record is gone), eject (it is plugged
  in again to undo it).
}
unit Devices.DeviceSettings;

{$mode objfpc}{$H+}

interface

uses
  Classes,
  Devices.Model;

const
  DefaultDriverStateFolder = '/var/lib/drivers';
  DeviceSettingsFileName = 'settings.txt';
  ActionJournalFileName = 'actions.txt';
  KeptJournalEntries = 200;
  { Edit > Undo lists this many. }
  UndoListLength = 10;
  { A provisional action reverts by itself after this long. }
  ProvisionalSeconds = 15;

type
  TDeviceSettingKind = (SettingDisabled, SettingDriver, SettingIdlePower, SettingWake, SettingApproval,
    SettingDriverDisabled);

  TDeviceSetting = record
    Kind: TDeviceSettingKind;
    { A node's id (pci/0000:00:05.0) or, for SettingDriverDisabled, a
      driver's name. }
    Target: string;
    Value: string;
  end;
  TDeviceSettingArray = array of TDeviceSetting;

  TDeviceSettings = class
  private
    FItems: TDeviceSettingArray;
  public
    function Count: Integer;
    function Item(Index: Integer): TDeviceSetting;
    function Find(Kind: TDeviceSettingKind; const Target: string): Integer;
    function ValueOf(Kind: TDeviceSettingKind; const Target: string): string;
    { Value '' removes it. }
    procedure Put(Kind: TDeviceSettingKind; const Target, Value: string);
    procedure LoadFromFolder(const Folder: string);
    function SaveToFolder(const Folder: string): Boolean;
  end;

  TDeviceActionEntry = record
    Number: Integer;
    Time: string;
    Who: string;
    Verb: string;
    Target: string;
    Value: string;
    InverseVerb: string;
    InverseValue: string;
    UndoneBy: Integer;
    UndoOf: Integer;
    Automatic: Boolean;
    Note: string;
    BootStart: Int64;
    Uptime: QWord;
  end;
  TDeviceActionEntries = array of TDeviceActionEntry;

function SettingKindKey(Kind: TDeviceSettingKind): string;
function ReadSettingKind(const Key: string; out Kind: TDeviceSettingKind): Boolean;

{ The verb's setting: its kind and the value it sets ('' removes). False
  for a verb that sets nothing. }
function SettingOfVerb(const Verb, Value: string; out Kind: TDeviceSettingKind; out NewValue: string): Boolean;
{ The setting change of Verb made to Settings. }
procedure ApplyVerb(Settings: TDeviceSettings; const Verb, Target, Value: string);
{ The action that undoes Verb Target Value, given the settings before
  it (and, for a switch never set before, the state the device had:
  Previous). False if it cannot be undone. }
function InverseOf(Settings: TDeviceSettings; const Verb, Target, Value, Previous: string;
  out InverseVerb, InverseValue: string): Boolean;
{ Why Verb cannot be undone ('' if it can). }
function NotUndoableReason(const Verb: string): string;

function ReadActionJournal(const Folder: string): TDeviceActionEntries;
{ Entry with its number given (one past the last); the journal cut to
  the last KeptJournalEntries. If Entry undoes one, that one is marked. }
function AppendActionJournal(const Folder: string; var Entry: TDeviceActionEntry): Boolean;
{ The actions that can be undone now, newest first (at most Limit). }
function UndoableActions(const Entries: TDeviceActionEntries; Limit: Integer): TDeviceActionEntries;
function FindAction(const Entries: TDeviceActionEntries; Number: Integer): Integer;
{ "#12 2026-12-25 10:00:00 root disable pci/0000:00:05.0 (undo: enable)". }
function ActionText(constref Entry: TDeviceActionEntry): string;
{ What the undo of Entry is called ("enable pci/0000:00:05.0"). }
function UndoText(constref Entry: TDeviceActionEntry): string;
{ This boot's actions (BootStart within the boot records' slack of
  CurrentBootStart) added to Tree's events as kind "action"; how many. }
function AddJournalEvents(Tree: TDeviceTree; const Folder: string; CurrentBootStart: Int64): Integer;

implementation

uses
  SysUtils,
  Contnrs;

const
  Keys: array[TDeviceSettingKind] of string = ('disabled', 'driver', 'idle-power', 'wake', 'approval',
    'driver-disabled');
  Tab = #9;

function SettingKindKey(Kind: TDeviceSettingKind): string;
begin
  Result := Keys[Kind];
end;

function ReadSettingKind(const Key: string; out Kind: TDeviceSettingKind): Boolean;
var
  Candidate: TDeviceSettingKind;
begin
  for Candidate := Low(TDeviceSettingKind) to High(TDeviceSettingKind) do
    if Keys[Candidate] = Key then
    begin
      Kind := Candidate;
      Exit(True);
    end;
  Kind := SettingDisabled;
  Result := False;
end;

function TDeviceSettings.Count: Integer;
begin
  Result := Length(FItems);
end;

function TDeviceSettings.Item(Index: Integer): TDeviceSetting;
begin
  Result := FItems[Index];
end;

function TDeviceSettings.Find(Kind: TDeviceSettingKind; const Target: string): Integer;
var
  Index: Integer;
begin
  for Index := 0 to High(FItems) do
    if (FItems[Index].Kind = Kind) and (FItems[Index].Target = Target) then
      Exit(Index);
  Result := -1;
end;

function TDeviceSettings.ValueOf(Kind: TDeviceSettingKind; const Target: string): string;
var
  Index: Integer;
begin
  Index := Find(Kind, Target);
  if Index < 0 then
    Result := ''
  else
    Result := FItems[Index].Value;
end;

procedure TDeviceSettings.Put(Kind: TDeviceSettingKind; const Target, Value: string);
var
  Index: Integer;
begin
  Index := Find(Kind, Target);
  if Value = '' then
  begin
    if Index >= 0 then
      Delete(FItems, Index, 1);
    Exit;
  end;
  if Index < 0 then
  begin
    SetLength(FItems, Length(FItems) + 1);
    Index := High(FItems);
    FItems[Index].Kind := Kind;
    FItems[Index].Target := Target;
  end;
  FItems[Index].Value := Value;
end;

function SplitFields(const Line: string): TStringArray;
begin
  Result := Line.Split([Tab]);
end;

procedure TDeviceSettings.LoadFromFolder(const Folder: string);
var
  Lines: TStringList;
  Index: Integer;
  Fields: TStringArray;
  Kind: TDeviceSettingKind;
  Path: string;
begin
  FItems := nil;
  Path := IncludeTrailingPathDelimiter(Folder) + DeviceSettingsFileName;
  if not FileExists(Path) then
    Exit;
  Lines := TStringList.Create;
  try
    try
      Lines.LoadFromFile(Path);
    except
      on EStreamError do
        Exit;
    end;
    for Index := 0 to Lines.Count - 1 do
    begin
      if (Lines[Index] = '') or (Lines[Index][1] = '#') then
        Continue;
      Fields := SplitFields(Lines[Index]);
      if (Length(Fields) >= 3) and ReadSettingKind(Fields[0], Kind) and (Fields[1] <> '') then
        Put(Kind, Fields[1], Fields[2]);
    end;
  finally
    Lines.Free;
  end;
end;

function WriteLinesSafely(Lines: TStrings; const Path: string): Boolean;
var
  Temporary: string;
begin
  Result := False;
  Temporary := Path + '.new';
  if not ForceDirectories(ExtractFileDir(Path)) then
    Exit;
  try
    Lines.SaveToFile(Temporary);
  except
    on EStreamError do
      Exit;
  end;
  if FileExists(Path) then
    DeleteFile(Path);
  Result := RenameFile(Temporary, Path);
end;

function TDeviceSettings.SaveToFolder(const Folder: string): Boolean;
var
  Lines: TStringList;
  Index: Integer;
begin
  Lines := TStringList.Create;
  try
    Lines.Add('# The Device Manager''s persistent settings (Devices.DeviceSettings): kind, target, value.');
    for Index := 0 to High(FItems) do
      Lines.Add(Keys[FItems[Index].Kind] + Tab + FItems[Index].Target + Tab + FItems[Index].Value);
    Result := WriteLinesSafely(Lines, IncludeTrailingPathDelimiter(Folder) + DeviceSettingsFileName);
  finally
    Lines.Free;
  end;
end;

function SettingOfVerb(const Verb, Value: string; out Kind: TDeviceSettingKind; out NewValue: string): Boolean;
begin
  Result := True;
  NewValue := '';
  Kind := SettingDisabled;
  if Verb = 'disable' then
    NewValue := 'yes'
  else if Verb = 'enable' then
    NewValue := ''
  else if Verb = 'bind' then
  begin
    Kind := SettingDriver;
    NewValue := Value;
  end
  else if Verb = 'unbind-override' then
    Kind := SettingDriver
  else if Verb = 'idle-power' then
  begin
    Kind := SettingIdlePower;
    NewValue := Value;
  end
  else if Verb = 'wake' then
  begin
    Kind := SettingWake;
    NewValue := Value;
  end
  else if Verb = 'allow' then
  begin
    Kind := SettingApproval;
    NewValue := 'allow';
  end
  else if Verb = 'block' then
  begin
    Kind := SettingApproval;
    NewValue := 'block';
  end
  else if Verb = 'driver-disable' then
  begin
    Kind := SettingDriverDisabled;
    NewValue := 'yes';
  end
  else if Verb = 'driver-enable' then
    Kind := SettingDriverDisabled
  else
    Result := False;
end;

procedure ApplyVerb(Settings: TDeviceSettings; const Verb, Target, Value: string);
var
  Kind: TDeviceSettingKind;
  NewValue: string;
begin
  if SettingOfVerb(Verb, Value, Kind, NewValue) then
    Settings.Put(Kind, Target, NewValue);
end;

function NotUndoableReason(const Verb: string): string;
begin
  if Verb = 'reset' then
    Result := 'a reset cannot be undone: the state in the device is lost'
  else if Verb = 'forget' then
    Result := 'forgetting cannot be undone: the device''s record is gone'
  else if Verb = 'eject' then
    Result := 'an eject is undone by plugging the device in again'
  else if Verb = 'flash' then
    Result := 'a firmware flash cannot be undone here'
  else
    Result := '';
end;

function InverseOf(Settings: TDeviceSettings; const Verb, Target, Value, Previous: string;
  out InverseVerb, InverseValue: string): Boolean;
var
  Before: string;
begin
  InverseVerb := '';
  InverseValue := '';
  Result := True;
  if Verb = 'disable' then
    InverseVerb := 'enable'
  else if Verb = 'enable' then
    InverseVerb := 'disable'
  else if (Verb = 'bind') or (Verb = 'unbind-override') then
  begin
    Before := Settings.ValueOf(SettingDriver, Target);
    if Before = '' then
      InverseVerb := 'unbind-override'
    else
    begin
      InverseVerb := 'bind';
      InverseValue := Before;
    end;
    if (Verb = 'unbind-override') and (Before = '') then
      Result := False;
  end
  else if (Verb = 'idle-power') or (Verb = 'wake') then
  begin
    if Verb = 'idle-power' then
      Before := Settings.ValueOf(SettingIdlePower, Target)
    else
      Before := Settings.ValueOf(SettingWake, Target);
    if Before = '' then
      Before := Previous;
    if (Before <> 'on') and (Before <> 'off') then
    begin
      if Value = 'on' then
        Before := 'off'
      else
        Before := 'on';
    end;
    InverseVerb := Verb;
    InverseValue := Before;
  end
  else if (Verb = 'allow') or (Verb = 'block') then
  begin
    Before := Settings.ValueOf(SettingApproval, Target);
    if Before = '' then
    begin
      if Verb = 'allow' then
        Before := 'block'
      else
        Before := 'allow';
    end;
    InverseVerb := Before;
  end
  else if Verb = 'driver-disable' then
    InverseVerb := 'driver-enable'
  else if Verb = 'driver-enable' then
    InverseVerb := 'driver-disable'
  else
    Result := False;
  if not Result then
  begin
    InverseVerb := '';
    InverseValue := '';
  end;
end;

function Escape(const Text: string): string;
begin
  Result := StringReplace(StringReplace(Text, Tab, ' ', [rfReplaceAll]), LineEnding, ' ', [rfReplaceAll]);
end;

function EntryLine(constref Entry: TDeviceActionEntry): string;
var
  Automatic: string;
begin
  if Entry.Automatic then
    Automatic := 'auto'
  else
    Automatic := '-';
  Result := IntToStr(Entry.Number) + Tab + Escape(Entry.Time) + Tab + Escape(Entry.Who) + Tab + Escape(Entry.Verb) +
    Tab + Escape(Entry.Target) + Tab + Escape(Entry.Value) + Tab + Escape(Entry.InverseVerb) + Tab +
    Escape(Entry.InverseValue) + Tab + IntToStr(Entry.UndoneBy) + Tab + IntToStr(Entry.UndoOf) + Tab + Automatic +
    Tab + Escape(Entry.Note) + Tab + IntToStr(Entry.BootStart) + Tab + IntToStr(Entry.Uptime);
end;

function ReadActionJournal(const Folder: string): TDeviceActionEntries;
var
  Lines: TStringList;
  Index: Integer;
  Fields: TStringArray;
  Entry: TDeviceActionEntry;
  Path: string;
begin
  Result := nil;
  Path := IncludeTrailingPathDelimiter(Folder) + ActionJournalFileName;
  if not FileExists(Path) then
    Exit;
  Lines := TStringList.Create;
  try
    try
      Lines.LoadFromFile(Path);
    except
      on EStreamError do
        Exit;
    end;
    for Index := 0 to Lines.Count - 1 do
    begin
      Fields := SplitFields(Lines[Index]);
      if Length(Fields) < 12 then
        Continue;
      Entry := Default(TDeviceActionEntry);
      Entry.Number := StrToIntDef(Fields[0], 0);
      if Entry.Number <= 0 then
        Continue;
      Entry.Time := Fields[1];
      Entry.Who := Fields[2];
      Entry.Verb := Fields[3];
      Entry.Target := Fields[4];
      Entry.Value := Fields[5];
      Entry.InverseVerb := Fields[6];
      Entry.InverseValue := Fields[7];
      Entry.UndoneBy := StrToIntDef(Fields[8], 0);
      Entry.UndoOf := StrToIntDef(Fields[9], 0);
      Entry.Automatic := Fields[10] = 'auto';
      Entry.Note := Fields[11];
      if Length(Fields) >= 14 then
      begin
        Entry.BootStart := StrToInt64Def(Fields[12], 0);
        Entry.Uptime := StrToQWordDef(Fields[13], 0);
      end;
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := Entry;
    end;
  finally
    Lines.Free;
  end;
end;

function FindAction(const Entries: TDeviceActionEntries; Number: Integer): Integer;
var
  Index: Integer;
begin
  for Index := 0 to High(Entries) do
    if Entries[Index].Number = Number then
      Exit(Index);
  Result := -1;
end;

function AppendActionJournal(const Folder: string; var Entry: TDeviceActionEntry): Boolean;
var
  Entries: TDeviceActionEntries;
  Lines: TStringList;
  Index, First, Undone: Integer;
begin
  Entries := ReadActionJournal(Folder);
  Entry.Number := 1;
  if Length(Entries) > 0 then
    Entry.Number := Entries[High(Entries)].Number + 1;
  if Entry.UndoOf > 0 then
  begin
    Undone := FindAction(Entries, Entry.UndoOf);
    if Undone >= 0 then
      Entries[Undone].UndoneBy := Entry.Number;
  end;
  SetLength(Entries, Length(Entries) + 1);
  Entries[High(Entries)] := Entry;
  First := Length(Entries) - KeptJournalEntries;
  if First < 0 then
    First := 0;
  Lines := TStringList.Create;
  try
    for Index := First to High(Entries) do
      Lines.Add(EntryLine(Entries[Index]));
    Result := WriteLinesSafely(Lines, IncludeTrailingPathDelimiter(Folder) + ActionJournalFileName);
  finally
    Lines.Free;
  end;
end;

function UndoableActions(const Entries: TDeviceActionEntries; Limit: Integer): TDeviceActionEntries;
var
  Index: Integer;
begin
  Result := nil;
  for Index := High(Entries) downto 0 do
  begin
    if Length(Result) >= Limit then
      Break;
    if (Entries[Index].InverseVerb = '') or (Entries[Index].UndoneBy <> 0) then
      Continue;
    SetLength(Result, Length(Result) + 1);
    Result[High(Result)] := Entries[Index];
  end;
end;

function UndoText(constref Entry: TDeviceActionEntry): string;
begin
  Result := Entry.InverseVerb + ' ' + Entry.Target;
  if Entry.InverseValue <> '' then
    Result := Result + ' ' + Entry.InverseValue;
end;

function ActionText(constref Entry: TDeviceActionEntry): string;
begin
  Result := Format('#%d %s %s %s %s', [Entry.Number, Entry.Time, Entry.Who, Entry.Verb, Entry.Target]);
  if Entry.Value <> '' then
    Result := Result + ' ' + Entry.Value;
  if Entry.UndoOf > 0 then
    Result := Result + Format(' (undoes #%d)', [Entry.UndoOf]);
  if Entry.Automatic then
    Result := Result + ' (automatic)';
  if Entry.UndoneBy > 0 then
    Result := Result + Format(' (undone by #%d)', [Entry.UndoneBy])
  else if Entry.InverseVerb <> '' then
    Result := Result + ' (undo: ' + UndoText(Entry) + ')'
  else if NotUndoableReason(Entry.Verb) <> '' then
    Result := Result + ' (' + NotUndoableReason(Entry.Verb) + ')';
  if Entry.Note <> '' then
    Result := Result + ': ' + Entry.Note;
end;

function AddJournalEvents(Tree: TDeviceTree; const Folder: string; CurrentBootStart: Int64): Integer;
const
  SlackNanoseconds = 5000000000;
var
  Entries: TDeviceActionEntries;
  Index: Integer;
  Event: TDeviceEvent;
  Text: string;
  Position: Integer;
begin
  Result := 0;
  Entries := ReadActionJournal(Folder);
  for Index := 0 to High(Entries) do
  begin
    if (Entries[Index].BootStart = 0) or (Abs(Entries[Index].BootStart - CurrentBootStart) > SlackNanoseconds) then
      Continue;
    Event := TDeviceEvent.Create;
    Event.Time := Entries[Index].Uptime;
    Event.NodeId := Entries[Index].Target;
    Event.Kind := 'action';
    Text := Format('#%d %s by %s', [Entries[Index].Number, Entries[Index].Verb, Entries[Index].Who]);
    if Entries[Index].Value <> '' then
      Text := Text + ' (' + Entries[Index].Value + ')';
    if Entries[Index].UndoOf > 0 then
      Text := Text + Format(', undoing #%d', [Entries[Index].UndoOf]);
    if Entries[Index].Automatic then
      Text := Text + ', automatic';
    if Entries[Index].UndoneBy > 0 then
      Text := Text + Format('; undone by #%d', [Entries[Index].UndoneBy])
    else if Entries[Index].InverseVerb <> '' then
      Text := Text + Format('; Undo: %s (Edit > Undo, devices undo %d)', [UndoText(Entries[Index]),
        Entries[Index].Number]);
    Event.Text := Text;
    { In time order among the kernel's events. }
    Position := Tree.Events.Count;
    while (Position > 0) and (TDeviceEvent(Tree.Events[Position - 1]).Time > Event.Time) do
      Dec(Position);
    Tree.Events.Insert(Position, Event);
    Inc(Result);
  end;
end;

end.
