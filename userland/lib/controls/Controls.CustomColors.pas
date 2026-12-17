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
  The colour dialog's sixteen custom colours, kept for each program.

  They live in the user's settings as a list of "rrggbb" texts:

    ColorDialog/<program>/CustomColors = ["ff8000", "ffffff", ...]

  where <program> is the program's file name (paint, controlpanel). A
  program reads them once (ProgramCustomColors, white where none were
  kept) and every colour dialog it shows starts with them and keeps
  what the user mixed into them, so they last from one dialog to the
  next and from one run of the program to the next.
}
unit Controls.CustomColors;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Colors;

const
  CustomColorCount = 16;

type
  TCustomColors = array[0..CustomColorCount - 1] of TColor;

{ Sixteen whites. }
function DefaultCustomColors: TCustomColors;
{ This program's custom colours (read from the settings the first time). }
function ProgramCustomColors: TCustomColors;
{ They are now Colors, for the program's next dialog and in its
  settings. }
procedure KeepProgramCustomColors(const Colors: TCustomColors);
{ The settings path the program's colours are kept under. }
function CustomColorsSettingPath: string;

implementation

uses
  SysUtils,
  Configuration.Settings,
  Configuration.Locations;

var
  Loaded: Boolean;
  Kept: TCustomColors;

function DefaultCustomColors: TCustomColors;
var
  Index: LongInt;
begin
  for Index := 0 to CustomColorCount - 1 do
    Result[Index] := ColorWhite;
end;

{ The program's file name, with only letters, digits, '-', '_' and '.'
  (the rest '_'), so it is one name in a settings path. }
function ProgramSettingName: string;
var
  Index: LongInt;
begin
  Result := ChangeFileExt(ExtractFileName(ParamStr(0)), '');
  if Result = '' then
    Result := 'program';
  for Index := 1 to Length(Result) do
    if not (Result[Index] in ['a'..'z', 'A'..'Z', '0'..'9', '-', '_', '.']) then
      Result[Index] := '_';
end;

function CustomColorsSettingPath: string;
begin
  Result := 'ColorDialog/' + ProgramSettingName + '/CustomColors';
end;

function ParseColor(const Text: string; out Color: TColor): Boolean;
var
  Value: LongInt;
begin
  Result := (Length(Text) = 6) and TryStrToInt('$' + Text, Value);
  if Result then
    Color := $FF000000 or LongWord(Value);
end;

function ProgramCustomColors: TCustomColors;
var
  Store: TSettings;
  Texts: TStringArray;
  Index: LongInt;
  Color: TColor;
begin
  if not Loaded then
  begin
    Kept := DefaultCustomColors;
    Store := OpenSettings;
    try
      Texts := Store.ReadList(CustomColorsSettingPath, nil);
    finally
      Store.Free;
    end;
    for Index := 0 to High(Texts) do
      if (Index < CustomColorCount) and ParseColor(Trim(Texts[Index]), Color) then
        Kept[Index] := Color;
    Loaded := True;
  end;
  Result := Kept;
end;

procedure KeepProgramCustomColors(const Colors: TCustomColors);
var
  Store: TSettings;
  Texts: TStringArray;
  Index: LongInt;
  Changed: Boolean;
begin
  ProgramCustomColors;
  Changed := False;
  for Index := 0 to CustomColorCount - 1 do
    if Kept[Index] <> WithAlpha(Colors[Index], 255) then
      Changed := True;
  if not Changed then
    Exit;
  Texts := nil;
  SetLength(Texts, CustomColorCount);
  for Index := 0 to CustomColorCount - 1 do
  begin
    Kept[Index] := WithAlpha(Colors[Index], 255);
    Texts[Index] := LowerCase(IntToHex(Kept[Index] and $FFFFFF, 6));
  end;
  { Freeing the settings flushes them. }
  Store := OpenSettings;
  try
    Store.WriteList(CustomColorsSettingPath, Texts);
  finally
    Store.Free;
  end;
end;

end.
