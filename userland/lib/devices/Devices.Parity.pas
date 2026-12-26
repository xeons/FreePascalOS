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
  A driver's parity file (driver-framework-device-manager.md, "Where
  the Parity tab's data comes from"): /lib/drivers/DRIVER/parity.toml,
  kept with the driver's sources (kernel/parity/DRIVER.toml for a
  kernel driver, userland/lib/drivers/NAME/parity.toml for a user-mode
  package) and installed by the system disk's build.

    driver = "iwlwifi"              the driver's name, as it binds
    module = "iwlwifi"              its module (a kernel driver), if it
                                    has one
    reference = "Linux 7.3.7 drivers/net/wireless/intel/iwlwifi"
    license = "dual GPL-2.0/BSD, translated"
    audit = "docs/architecture/wireless-intel-audit.md"
    checked = "2026-12-24"          when it was last compared

    [[feature]]
    name = "Firmware restart after a NIC error"
    state = "implemented"           implemented, partial, missing,
                                    not-applicable
    note = "as iwl_mvm_nic_restart"
    when = "Device=2725"            optional: only for a device whose
                                    property NAME has VALUE (several
                                    values with |)

  The reader takes this subset of TOML: key = "string" lines, [[feature]]
  headers and comments. Unknown keys are kept out; a line it cannot read
  makes the file's Problem say which, and the rest is still read.
}
unit Devices.Parity;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  Devices.Model;

const
  ParityFolder = '/lib/drivers';
  ParityFileName = 'parity.toml';

type
  TParityState = (ParityNotSaid, ParityImplemented, ParityPartial, ParityMissing, ParityNotApplicable);

  TParityFeature = record
    Name: string;
    State: TParityState;
    Note: string;
    { 'NAME=VALUE[|VALUE...]', '' for every device. }
    Condition: string;
  end;
  TParityFeatures = array of TParityFeature;

  TDriverParity = record
    Found: Boolean;
    Path: string;
    Driver: string;
    Module: string;
    Reference: string;
    License: string;
    Audit: string;
    Checked: string;
    Features: TParityFeatures;
    { The first line not read, '' when every line was. }
    Problem: string;
  end;

function ParityStateName(State: TParityState): string;
function ParityStateOfName(const Name: string): TParityState;
{ Reads Lines (a parity file's text). }
function ReadParityText(Lines: TStrings; const Path: string): TDriverParity;
function ReadParityFile(const Path: string): TDriverParity;
{ DRIVER's file under Folder (Folder/DRIVER/parity.toml), or the one
  whose driver line names it; Found False if there is none. }
function FindDriverParity(const Folder, Driver: string): TDriverParity;
{ The feature applies to Node (nil: to every device). }
function FeatureApplies(constref Feature: TParityFeature; Node: TDeviceNode): Boolean;
{ The Parity tab's lines for Node (its driver's file under Folder). }
procedure WriteParityLines(Node: TDeviceNode; const Folder: string; Lines: TStrings);
{ How many of the features applying to Node are in State. }
function CountParityState(constref Parity: TDriverParity; Node: TDeviceNode; State: TParityState): Integer;

implementation

uses
  SysUtils;

function ParityStateName(State: TParityState): string;
begin
  case State of
    ParityImplemented: Result := 'implemented';
    ParityPartial: Result := 'partial';
    ParityMissing: Result := 'missing';
    ParityNotApplicable: Result := 'not applicable';
  else
    Result := 'not said';
  end;
end;

function ParityStateOfName(const Name: string): TParityState;
var
  Text: string;
begin
  Text := LowerCase(Trim(Name));
  if Text = 'implemented' then
    Result := ParityImplemented
  else if (Text = 'partial') or (Text = 'partly') then
    Result := ParityPartial
  else if Text = 'missing' then
    Result := ParityMissing
  else if (Text = 'not-applicable') or (Text = 'not applicable') or (Text = 'n/a') then
    Result := ParityNotApplicable
  else
    Result := ParityNotSaid;
end;

{ The string of a value: "text" with \" and \\ in it. }
function ReadStringValue(const Text: string; out Value: string): Boolean;
var
  Index: Integer;
begin
  Value := '';
  Result := False;
  if (Length(Text) < 2) or (Text[1] <> '"') then
    Exit;
  Index := 2;
  while Index <= Length(Text) do
  begin
    if Text[Index] = '\' then
    begin
      if Index = Length(Text) then
        Exit;
      Inc(Index);
      Value := Value + Text[Index];
    end
    else if Text[Index] = '"' then
    begin
      Result := (Index = Length(Text)) or (Trim(Copy(Text, Index + 1, MaxInt)) = '') or
        (Trim(Copy(Text, Index + 1, MaxInt))[1] = '#');
      Exit;
    end
    else
      Value := Value + Text[Index];
    Inc(Index);
  end;
end;

function ReadParityText(Lines: TStrings; const Path: string): TDriverParity;
var
  Index: Integer;
  Line, Key, Value: string;
  Equals: Integer;
  InFeature: Boolean;
  Feature: ^TParityFeature;
begin
  Result := Default(TDriverParity);
  Result.Found := True;
  Result.Path := Path;
  InFeature := False;
  Feature := nil;
  for Index := 0 to Lines.Count - 1 do
  begin
    Line := Trim(Lines[Index]);
    if (Line = '') or (Line[1] = '#') then
      Continue;
    if Line = '[[feature]]' then
    begin
      SetLength(Result.Features, Length(Result.Features) + 1);
      Feature := @Result.Features[High(Result.Features)];
      Feature^ := Default(TParityFeature);
      InFeature := True;
      Continue;
    end;
    Equals := Pos('=', Line);
    if (Equals < 2) or not ReadStringValue(Trim(Copy(Line, Equals + 1, MaxInt)), Value) then
    begin
      if Result.Problem = '' then
        Result.Problem := Format('line %d: %s', [Index + 1, Line]);
      Continue;
    end;
    Key := LowerCase(Trim(Copy(Line, 1, Equals - 1)));
    if InFeature then
    begin
      if Key = 'name' then
        Feature^.Name := Value
      else if Key = 'state' then
        Feature^.State := ParityStateOfName(Value)
      else if Key = 'note' then
        Feature^.Note := Value
      else if Key = 'when' then
        Feature^.Condition := Value;
    end
    else if Key = 'driver' then
      Result.Driver := Value
    else if Key = 'module' then
      Result.Module := Value
    else if Key = 'reference' then
      Result.Reference := Value
    else if Key = 'license' then
      Result.License := Value
    else if Key = 'audit' then
      Result.Audit := Value
    else if Key = 'checked' then
      Result.Checked := Value;
  end;
end;

function ReadParityFile(const Path: string): TDriverParity;
var
  Lines: TStringList;
begin
  Result := Default(TDriverParity);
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
    Result := ReadParityText(Lines, Path);
  finally
    Lines.Free;
  end;
end;

function FindDriverParity(const Folder, Driver: string): TDriverParity;
var
  Search: TSearchRec;
  Candidate: TDriverParity;
begin
  Result := Default(TDriverParity);
  if Driver = '' then
    Exit;
  Result := ReadParityFile(IncludeTrailingPathDelimiter(Folder) + Driver + PathDelim + ParityFileName);
  if Result.Found then
    Exit;
  if FindFirst(IncludeTrailingPathDelimiter(Folder) + '*', faDirectory, Search) <> 0 then
    Exit;
  try
    repeat
      if (Search.Name = '.') or (Search.Name = '..') or ((Search.Attr and faDirectory) = 0) then
        Continue;
      Candidate := ReadParityFile(IncludeTrailingPathDelimiter(Folder) + Search.Name + PathDelim + ParityFileName);
      if Candidate.Found and (Candidate.Driver = Driver) then
        Exit(Candidate);
    until FindNext(Search) <> 0;
  finally
    FindClose(Search);
  end;
end;

function FeatureApplies(constref Feature: TParityFeature; Node: TDeviceNode): Boolean;
var
  Equals: Integer;
  Name, Wanted, Value: string;
  Values: TStringList;
begin
  if (Feature.Condition = '') or (Node = nil) then
    Exit(True);
  Equals := Pos('=', Feature.Condition);
  if Equals < 2 then
    Exit(True);
  Name := Trim(Copy(Feature.Condition, 1, Equals - 1));
  Wanted := Trim(Copy(Feature.Condition, Equals + 1, MaxInt));
  Value := Node.PropertyValue(Name);
  Values := TStringList.Create;
  try
    Values.Delimiter := '|';
    Values.StrictDelimiter := True;
    Values.DelimitedText := Wanted;
    Result := Values.IndexOf(Value) >= 0;
  finally
    Values.Free;
  end;
end;

function CountParityState(constref Parity: TDriverParity; Node: TDeviceNode; State: TParityState): Integer;
var
  Index: Integer;
begin
  Result := 0;
  for Index := 0 to High(Parity.Features) do
    if (Parity.Features[Index].State = State) and FeatureApplies(Parity.Features[Index], Node) then
      Inc(Result);
end;

procedure WriteParityLines(Node: TDeviceNode; const Folder: string; Lines: TStrings);
var
  Parity: TDriverParity;
  Index, Shown: Integer;
  State: TParityState;
  Feature: TParityFeature;
  Line: string;
begin
  if (Node.Driver = '') or Node.DriverImplied then
  begin
    Lines.Add('No driver: nothing to compare.');
    Exit;
  end;
  Parity := FindDriverParity(Folder, Node.Driver);
  if not Parity.Found then
  begin
    Lines.Add(Format('%s has no parity file (%s/%s/%s).', [Node.Driver, Folder, Node.Driver, ParityFileName]));
    Exit;
  end;
  Lines.Add('Driver:     ' + Node.Driver);
  if Parity.Module <> '' then
    Lines.Add('Module:     ' + Parity.Module);
  if Parity.Reference <> '' then
    Lines.Add('Follows:    ' + Parity.Reference);
  if Parity.License <> '' then
    Lines.Add('Licence:    ' + Parity.License);
  if Parity.Audit <> '' then
    Lines.Add('Audit:      ' + Parity.Audit);
  if Parity.Checked <> '' then
    Lines.Add('Compared:   ' + Parity.Checked);
  Lines.Add(Format('Features:   %d implemented, %d partial, %d missing, %d not applicable', [
    CountParityState(Parity, Node, ParityImplemented), CountParityState(Parity, Node, ParityPartial),
    CountParityState(Parity, Node, ParityMissing), CountParityState(Parity, Node, ParityNotApplicable)]));
  if Parity.Problem <> '' then
    Lines.Add('Not read:   ' + Parity.Problem);
  Shown := 0;
  for State := ParityMissing downto ParityImplemented do
    for Index := 0 to High(Parity.Features) do
    begin
      Feature := Parity.Features[Index];
      if (Feature.State <> State) or not FeatureApplies(Feature, Node) then
        Continue;
      if Shown = 0 then
        Lines.Add('');
      Line := Format('  %-15s %s', [ParityStateName(Feature.State), Feature.Name]);
      if Feature.Note <> '' then
        Line := Line + ': ' + Feature.Note;
      Lines.Add(Line);
      Inc(Shown);
    end;
  for Index := 0 to High(Parity.Features) do
  begin
    Feature := Parity.Features[Index];
    if (Feature.State in [ParityNotApplicable, ParityNotSaid]) and FeatureApplies(Feature, Node) then
      Lines.Add(Format('  %-15s %s', [ParityStateName(Feature.State), Feature.Name]));
  end;
end;

end.
