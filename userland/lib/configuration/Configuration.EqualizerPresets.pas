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
  The user's own equalizer presets (the Control Panel's Sound page
  saves them, the equalizer command uses them), kept in the user's
  settings as the list Equalizer/Presets, each entry "NAME|TEXT": the
  preset's name and the equalizer in libaudio's text form
  (Audio.EqualizerDesign). Here they are only names and texts.
}
unit Configuration.EqualizerPresets;

{$mode objfpc}
{$H+}

interface

type
  TUserEqualizerPreset = record
    Name: string;
    Text: string;
  end;
  TUserEqualizerPresets = array of TUserEqualizerPreset;

function LoadUserEqualizerPresets: TUserEqualizerPresets;
{ The text of the user's preset Name; False if there is none. }
function FindUserEqualizerPresetText(const Name: string; out Text: string): Boolean;
{ Keeps it (replacing one of the same name). A "|" in the name becomes
  "/". }
procedure SaveUserEqualizerPreset(const Name, Text: string);
procedure DeleteUserEqualizerPreset(const Name: string);

implementation

uses
  SysUtils,
  Configuration.Settings,
  Configuration.Locations;

const
  PresetsSetting = 'Equalizer/Presets';

function LoadUserEqualizerPresets: TUserEqualizerPresets;
var
  Store: TSettings;
  Entry: string;
  Bar: Integer;
  Count: Integer;
begin
  Result := nil;
  Store := OpenSettings;
  Count := 0;
  for Entry in Store.ReadList(PresetsSetting, nil) do
  begin
    Bar := Pos('|', Entry);
    if Bar <= 1 then
      Continue;
    SetLength(Result, Count + 1);
    Result[Count].Name := Copy(Entry, 1, Bar - 1);
    Result[Count].Text := Copy(Entry, Bar + 1, Length(Entry));
    Inc(Count);
  end;
  Store.Free;
end;

function FindUserEqualizerPresetText(const Name: string; out Text: string): Boolean;
var
  Preset: TUserEqualizerPreset;
begin
  Text := '';
  for Preset in LoadUserEqualizerPresets do
    if Preset.Name = Name then
    begin
      Text := Preset.Text;
      Exit(True);
    end;
  Result := False;
end;

procedure WritePresets(const Presets: TUserEqualizerPresets);
var
  Store: TSettings;
  Entries: TStringArray;
  Index: Integer;
begin
  Entries := nil;
  SetLength(Entries, Length(Presets));
  for Index := 0 to High(Presets) do
    Entries[Index] := Presets[Index].Name + '|' + Presets[Index].Text;
  Store := OpenSettings;
  Store.WriteList(PresetsSetting, Entries);
  Store.Flush;
  Store.Free;
end;

procedure SaveUserEqualizerPreset(const Name, Text: string);
var
  Presets: TUserEqualizerPresets;
  Index: Integer;
  Kept: string;
begin
  Kept := StringReplace(Trim(Name), '|', '/', [rfReplaceAll]);
  if Kept = '' then
    Exit;
  Presets := LoadUserEqualizerPresets;
  for Index := 0 to High(Presets) do
    if Presets[Index].Name = Kept then
    begin
      Presets[Index].Text := Text;
      WritePresets(Presets);
      Exit;
    end;
  SetLength(Presets, Length(Presets) + 1);
  Presets[High(Presets)].Name := Kept;
  Presets[High(Presets)].Text := Text;
  WritePresets(Presets);
end;

procedure DeleteUserEqualizerPreset(const Name: string);
var
  Presets, Kept: TUserEqualizerPresets;
  Preset: TUserEqualizerPreset;
begin
  Presets := LoadUserEqualizerPresets;
  Kept := nil;
  for Preset in Presets do
    if Preset.Name <> Name then
    begin
      SetLength(Kept, Length(Kept) + 1);
      Kept[High(Kept)] := Preset;
    end;
  WritePresets(Kept);
end;

end.
