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
  What the Media Player remembers of the files played: the recent files
  (newest first, File > Recent Files) and where each of the last files
  played was left (playback goes on from there when it is opened
  again), kept in the settings as lists: paths, and MICROSECONDS|PATH
  lines.

  Plain logic over string lists, checked on the host (make apps-test).
}
unit MediaPlayer.History;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils;

const
  RecentFileLimit = 20;
  RememberedPositionLimit = 50;

{ Path first in List (moved there if it was in it), no more than Limit
  kept. }
procedure AddRecentFile(var List: TStringArray; const Path: string; Limit: LongInt);
procedure RemoveRecentFile(var List: TStringArray; const Path: string);
{ Where Path was left; 0 if it is not remembered. }
function RememberedPosition(const List: TStringArray; const Path: string): Int64;
{ Remembers Path at Position (first in the list, no more than Limit
  kept); Position 0 or below forgets it. }
procedure RememberPosition(var List: TStringArray; const Path: string; Position: Int64; Limit: LongInt);

implementation

procedure RemoveAt(var List: TStringArray; Index: LongInt);
var
  Position: LongInt;
begin
  for Position := Index to High(List) - 1 do
    List[Position] := List[Position + 1];
  SetLength(List, Length(List) - 1);
end;

procedure PutFirst(var List: TStringArray; const Item: string; Limit: LongInt);
var
  Position: LongInt;
begin
  SetLength(List, Length(List) + 1);
  for Position := High(List) downto 1 do
    List[Position] := List[Position - 1];
  List[0] := Item;
  if Length(List) > Limit then
    SetLength(List, Limit);
end;

procedure RemoveRecentFile(var List: TStringArray; const Path: string);
var
  Index: LongInt;
begin
  for Index := High(List) downto 0 do
    if List[Index] = Path then
      RemoveAt(List, Index);
end;

procedure AddRecentFile(var List: TStringArray; const Path: string; Limit: LongInt);
begin
  RemoveRecentFile(List, Path);
  PutFirst(List, Path, Limit);
end;

{ The path of a MICROSECONDS|PATH line, and its position. }
function SplitPosition(const Line: string; out Position: Int64): string;
var
  Bar: Integer;
begin
  Bar := Pos('|', Line);
  Position := 0;
  if (Bar = 0) or not TryStrToInt64(Copy(Line, 1, Bar - 1), Position) then
    Exit('');
  Result := Copy(Line, Bar + 1, MaxInt);
end;

function RememberedPosition(const List: TStringArray; const Path: string): Int64;
var
  Line: string;
  Position: Int64;
begin
  for Line in List do
    if SplitPosition(Line, Position) = Path then
      Exit(Position);
  Result := 0;
end;

procedure RememberPosition(var List: TStringArray; const Path: string; Position: Int64; Limit: LongInt);
var
  Index: LongInt;
  Ignored: Int64;
begin
  for Index := High(List) downto 0 do
    if SplitPosition(List[Index], Ignored) = Path then
      RemoveAt(List, Index);
  if Position > 0 then
    PutFirst(List, IntToStr(Position) + '|' + Path, Limit);
end;

end.
