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
  Paths for the getters: a JSON Pointer ('/servers/0/name'), or the
  shorter dotted form most configuration code is written with
  ('servers[0].name'). A dotted path cannot name a key that has a dot or
  a bracket in it; a pointer can name any.
}
unit Json.ValuePaths;

{$mode objfpc}
{$H+}

interface

uses
  Json.Values;

{ The value at Path in Root, or nil (a malformed path finds nothing). }
function FindValueAtPath(Root: TJsonValue; const Path: string): TJsonValue;

implementation

uses
  Json.Errors,
  Json.Pointer;

function FindDotted(Root: TJsonValue; const Path: string): TJsonValue;
var
  Position, Start, Index: Integer;
  Name: string;
begin
  Result := Root;
  Position := 1;
  while Position <= Length(Path) do
  begin
    if Result = nil then
      Exit;
    if Path[Position] = '[' then
    begin
      Start := Position + 1;
      while (Position <= Length(Path)) and (Path[Position] <> ']') do
        Inc(Position);
      if Position > Length(Path) then
        Exit(nil);
      if (Result.Kind <> jvkArray) or not TryJsonArrayIndex(Copy(Path, Start, Position - Start), Index) or
        (Index >= TJsonArray(Result).Count) then
        Exit(nil);
      Result := TJsonArray(Result)[Index];
      Inc(Position);
      { A dot may follow an index before the next name. }
      if (Position <= Length(Path)) and (Path[Position] = '.') then
      begin
        Inc(Position);
        if (Position > Length(Path)) or (Path[Position] = '[') then
          Exit(nil);
      end;
      Continue;
    end;
    Start := Position;
    while (Position <= Length(Path)) and not (Path[Position] in ['.', '[']) do
      Inc(Position);
    Name := Copy(Path, Start, Position - Start);
    if Result.Kind <> jvkObject then
      Exit(nil);
    Result := TJsonObject(Result).Values[Name];
    if (Position <= Length(Path)) and (Path[Position] = '.') then
    begin
      Inc(Position);
      if (Position > Length(Path)) or (Path[Position] = '[') then
        Exit(nil);
    end;
  end;
end;

function FindValueAtPath(Root: TJsonValue; const Path: string): TJsonValue;
begin
  if Path = '' then
    Exit(Root);
  if Path[1] in ['/', '#'] then
  begin
    try
      Result := ResolveJsonPointer(Root, Path);
    except
      on EJsonPointerError do
        Result := nil;
    end;
    Exit;
  end;
  Result := FindDotted(Root, Path);
end;

end.
