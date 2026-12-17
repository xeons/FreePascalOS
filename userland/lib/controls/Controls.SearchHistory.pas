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
  What the find and replace dialogs remember: the texts looked for and
  the texts put instead, most recent first, at most SearchHistoryLength
  of each.

  They are kept for the program's session (every find dialog it opens
  shares them) and in the user's settings, so the next run starts with
  them: group FindDialog, a section named after the program's file
  (FindDialog/notepad/Find, FindDialog/notepad/Replace; lists of
  strings). A program whose file name is not a settings name gets one
  made of its letters (others become "_").
}
unit Controls.SearchHistory;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils;

const
  SearchHistoryLength = 16;

type
  TSearchHistoryKind = (HistoryFind, HistoryReplace);

{ The texts remembered, most recent first. }
function SearchHistory(Kind: TSearchHistoryKind): TStringArray;
{ Text goes first (out of where it was, if it was there); '' is not
  remembered. Written to the user's settings at once. }
procedure RememberSearchText(Kind: TSearchHistoryKind; const Text: string);

implementation

uses
  Configuration.Settings,
  Configuration.Locations;

const
  HistoryGroup = 'FindDialog';
  KindKeys: array[TSearchHistoryKind] of string = ('Find', 'Replace');

var
  Loaded: array[TSearchHistoryKind] of Boolean;
  Texts: array[TSearchHistoryKind] of TStringArray;

{ The program's file name as a settings name. }
function ProgramSection: string;
var
  Index: LongInt;
begin
  Result := ExtractFileName(ParamStr(0));
  if Result = '' then
    Result := 'program';
  for Index := 1 to Length(Result) do
    if not (Result[Index] in ['A'..'Z', 'a'..'z', '0'..'9', '_', '-', '.']) then
      Result[Index] := '_';
  if not (Result[1] in ['A'..'Z', 'a'..'z', '0'..'9', '_']) then
    Result := '_' + Result;
  if Length(Result) > 64 then
    SetLength(Result, 64);
end;

function SettingPath(Kind: TSearchHistoryKind): string;
begin
  Result := HistoryGroup + '/' + ProgramSection + '/' + KindKeys[Kind];
end;

procedure Load(Kind: TSearchHistoryKind);
var
  Store: TSettings;
begin
  if Loaded[Kind] then
    Exit;
  Loaded[Kind] := True;
  Texts[Kind] := nil;
  try
    Store := OpenSettings;
    try
      Texts[Kind] := Store.ReadList(SettingPath(Kind), nil);
    finally
      Store.Free;
    end;
  except
    { No settings (no home, say): the session's alone. }
    Texts[Kind] := nil;
  end;
  if Length(Texts[Kind]) > SearchHistoryLength then
    SetLength(Texts[Kind], SearchHistoryLength);
end;

function SearchHistory(Kind: TSearchHistoryKind): TStringArray;
begin
  Load(Kind);
  Result := Copy(Texts[Kind]);
end;

procedure RememberSearchText(Kind: TSearchHistoryKind; const Text: string);
var
  Index: LongInt;
  Store: TSettings;
begin
  if Text = '' then
    Exit;
  Load(Kind);
  if (Length(Texts[Kind]) > 0) and (Texts[Kind][0] = Text) then
    Exit;
  for Index := High(Texts[Kind]) downto 0 do
    if Texts[Kind][Index] = Text then
      Delete(Texts[Kind], Index, 1);
  Insert(Text, Texts[Kind], 0);
  if Length(Texts[Kind]) > SearchHistoryLength then
    SetLength(Texts[Kind], SearchHistoryLength);
  try
    { Freeing the settings flushes them. }
    Store := OpenSettings;
    try
      Store.WriteList(SettingPath(Kind), Texts[Kind]);
    finally
      Store.Free;
    end;
  except
    { Not kept past the session. }
  end;
end;

end.
