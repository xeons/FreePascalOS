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
  Which list a filter came from, for the request logger (uBO's reverse
  lookup): the lines of the lists the image was compiled from, filed by
  the hash of their text. Only hashes are kept (a few megabytes for the
  default lists); two lines of the same hash name the first list.
}
unit ContentBlocking.FilterOrigins;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils;

type
  TFilterOriginIndex = class
  private
    FLists: array of string;
    FKeys: array of QWord;
    FValues: array of LongInt;
    FCount: Integer;
    procedure Grow;
    procedure Put(Key: QWord; ListNumber: LongInt);
  public
    constructor Create;
    { Files every filter line of a list. }
    procedure AddList(const Id, Text: string);
    { The list's id ('' when no list has the line). }
    function ListOf(const Filter: string): string;
    property Count: Integer read FCount;
  end;

implementation

uses
  ContentBlocking.Hashing;

constructor TFilterOriginIndex.Create;
begin
  inherited Create;
  SetLength(FKeys, 1024);
  SetLength(FValues, 1024);
end;

procedure TFilterOriginIndex.Grow;
var
  OldKeys: array of QWord;
  OldValues: array of LongInt;
  Index: Integer;
begin
  OldKeys := FKeys;
  OldValues := FValues;
  FKeys := nil;
  FValues := nil;
  SetLength(FKeys, Length(OldKeys) * 2);
  SetLength(FValues, Length(OldKeys) * 2);
  FCount := 0;
  for Index := 0 to High(OldKeys) do
    if OldKeys[Index] <> 0 then
      Put(OldKeys[Index], OldValues[Index]);
end;

procedure TFilterOriginIndex.Put(Key: QWord; ListNumber: LongInt);
var
  Slot, Mask: PtrUInt;
begin
  if Key = 0 then
    Key := 1;
  if (FCount + 1) * 2 > Length(FKeys) then
    Grow;
  Mask := PtrUInt(Length(FKeys) - 1);
  Slot := PtrUInt(Key) and Mask;
  while FKeys[Slot] <> 0 do
  begin
    if FKeys[Slot] = Key then
      Exit;
    Slot := (Slot + 1) and Mask;
  end;
  FKeys[Slot] := Key;
  FValues[Slot] := ListNumber;
  Inc(FCount);
end;

procedure TFilterOriginIndex.AddList(const Id, Text: string);
var
  Number, Start, Finish, Last: Integer;
  Line: string;
begin
  Number := Length(FLists);
  SetLength(FLists, Number + 1);
  FLists[Number] := Id;
  Start := 1;
  Last := Length(Text);
  while Start <= Last do
  begin
    Finish := Start;
    while (Finish <= Last) and (Text[Finish] <> #10) do
      Inc(Finish);
    Line := Trim(Copy(Text, Start, Finish - Start));
    if (Line <> '') and (Line[1] <> '!') and not ((Line[1] = '#') and ((Length(Line) = 1) or (Line[2] = ' '))) then
      Put(HashString64(Line), Number);
    Start := Finish + 1;
  end;
end;

function TFilterOriginIndex.ListOf(const Filter: string): string;
var
  Key: QWord;
  Slot, Mask: PtrUInt;
begin
  Result := '';
  if Filter = '' then
    Exit;
  Key := HashString64(Trim(Filter));
  if Key = 0 then
    Key := 1;
  Mask := PtrUInt(Length(FKeys) - 1);
  Slot := PtrUInt(Key) and Mask;
  while FKeys[Slot] <> 0 do
  begin
    if FKeys[Slot] = Key then
      Exit(FLists[FValues[Slot]]);
    Slot := (Slot + 1) and Mask;
  end;
end;

end.
