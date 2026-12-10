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
  A backup of the content blocker's settings (the dashboard's "Back up
  to file" and "Restore from file", as uBO's): plain text in sections,

    # Tuxcat content blocker backup
    [settings]        name: value lines
    [lists]           the ids of the lists that are on
    [custom-lists]    the addresses of lists the user added
    [my-filters]      the user's own filters, as written
    [my-rules]        the permanent switches and dynamic rules
    [trusted-sites]   the trusted site directives

  A line of a section that starts with "[" is written with a "\" before
  it, so filters and rules come back as they were.
}
unit ContentBlocking.Backups;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Classes;

const
  BackupHeading = '# Tuxcat content blocker backup';

type
  TBlockerBackup = record
    Settings: TStringArray;
    EnabledLists: TStringArray;
    CustomLists: TStringArray;
    MyFilters: string;
    MyRules: string;
    TrustedSites: string;
  end;

function EncodeBackup(constref Backup: TBlockerBackup): string;
{ False when Text is not a backup (its heading is missing). }
function DecodeBackup(const Text: string; out Backup: TBlockerBackup): Boolean;
{ "name: value" of a settings line. }
function SettingValue(const Settings: TStringArray; const Name, Default: string): string;

implementation

function Protect(const Line: string): string;
begin
  if (Line <> '') and ((Line[1] = '[') or (Line[1] = '\')) then
    Result := '\' + Line
  else
    Result := Line;
end;

function Unprotect(const Line: string): string;
begin
  if (Line <> '') and (Line[1] = '\') then
    Result := Copy(Line, 2, Length(Line))
  else
    Result := Line;
end;

function TextSection(const Name, Text: string): string;
var
  Lines: TStringList;
  Index: Integer;
begin
  Result := '[' + Name + ']'#10;
  Lines := TStringList.Create;
  try
    Lines.Text := Text;
    for Index := 0 to Lines.Count - 1 do
      Result := Result + Protect(Lines[Index]) + #10;
  finally
    Lines.Free;
  end;
end;

function ListSection(const Name: string; const Items: TStringArray): string;
var
  Index: Integer;
begin
  Result := '[' + Name + ']'#10;
  for Index := 0 to High(Items) do
    Result := Result + Protect(Items[Index]) + #10;
end;

function EncodeBackup(constref Backup: TBlockerBackup): string;
begin
  Result := BackupHeading + #10 + ListSection('settings', Backup.Settings) +
    ListSection('lists', Backup.EnabledLists) + ListSection('custom-lists', Backup.CustomLists) +
    TextSection('my-filters', Backup.MyFilters) + TextSection('my-rules', Backup.MyRules) +
    TextSection('trusted-sites', Backup.TrustedSites);
end;

procedure Append(var Items: TStringArray; const Value: string);
begin
  SetLength(Items, Length(Items) + 1);
  Items[High(Items)] := Value;
end;

function DecodeBackup(const Text: string; out Backup: TBlockerBackup): Boolean;
var
  Lines: TStringList;
  Index: Integer;
  Line, Section: string;
begin
  Backup := Default(TBlockerBackup);
  Lines := TStringList.Create;
  try
    Lines.Text := Text;
    if (Lines.Count = 0) or (Trim(Lines[0]) <> BackupHeading) then
      Exit(False);
    Section := '';
    for Index := 1 to Lines.Count - 1 do
    begin
      Line := Lines[Index];
      if (Line <> '') and (Line[1] = '[') and (Line[Length(Line)] = ']') then
      begin
        Section := Copy(Line, 2, Length(Line) - 2);
        Continue;
      end;
      Line := Unprotect(Line);
      if Section = 'settings' then
      begin
        if Trim(Line) <> '' then
          Append(Backup.Settings, Trim(Line));
      end
      else if Section = 'lists' then
      begin
        if Trim(Line) <> '' then
          Append(Backup.EnabledLists, Trim(Line));
      end
      else if Section = 'custom-lists' then
      begin
        if Trim(Line) <> '' then
          Append(Backup.CustomLists, Trim(Line));
      end
      else if Section = 'my-filters' then
        Backup.MyFilters := Backup.MyFilters + Line + #10
      else if Section = 'my-rules' then
        Backup.MyRules := Backup.MyRules + Line + #10
      else if Section = 'trusted-sites' then
        Backup.TrustedSites := Backup.TrustedSites + Line + #10;
    end;
    Result := True;
  finally
    Lines.Free;
  end;
end;

function SettingValue(const Settings: TStringArray; const Name, Default: string): string;
var
  Index: Integer;
begin
  for Index := 0 to High(Settings) do
    if Copy(Settings[Index], 1, Length(Name) + 1) = Name + ':' then
      Exit(Trim(Copy(Settings[Index], Length(Name) + 2, Length(Settings[Index]))));
  Result := Default;
end;

end.
