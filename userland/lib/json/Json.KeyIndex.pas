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
  An object's keys found fast: an open-addressing hash table of member
  positions over the object's own key array, made once an object grows
  past a few members (below that a scan is quicker). The hash is seeded
  per process, so text written to make every key collide cannot be
  prepared in advance.
}
unit Json.KeyIndex;

{$mode objfpc}
{$H+}
{$modeswitch advancedrecords}

interface

type
  TJsonKeyArray = array of string;

  TJsonKeyIndex = record
  private
    { Member position + 1; 0 for an empty slot. }
    FSlots: array of Integer;
    FUsed: Integer;
    procedure Grow(const Keys: TJsonKeyArray; Count: Integer);
    procedure Place(const Key: string; Position: Integer);
  public
    procedure Clear;
    function Active: Boolean; inline;
    { Indexes the first Count keys (or drops the table when few). }
    procedure Rebuild(const Keys: TJsonKeyArray; Count: Integer);
    { Keys[Position] was appended (Count members now). }
    procedure Added(const Keys: TJsonKeyArray; Position, Count: Integer);
    { The position of Key among the first Count keys, or -1. }
    function Find(const Keys: TJsonKeyArray; Count: Integer; const Key: string): Integer;
  end;

const
  { Objects of up to this many members are searched in order. }
  JsonKeyIndexThreshold = 8;

function JsonKeyHash(const Key: string): LongWord;

implementation

uses
  SysUtils;

var
  HashSeed: LongWord;

{$push}
{$rangechecks off}
{$overflowchecks off}
{$push}{$Q-}{$R-} { FNV and murmur3 multiply modulo 2^32 }
function JsonKeyHash(const Key: string): LongWord;
var
  Index: Integer;
begin
  { FNV-1a from the seed, then murmur3's finalizer to spread the bits. }
  Result := 2166136261 xor HashSeed;
  for Index := 1 to Length(Key) do
    Result := (Result xor Ord(Key[Index])) * 16777619;
  Result := Result xor (Result shr 16);
  Result := Result * $85EBCA6B;
  Result := Result xor (Result shr 13);
  Result := Result * $C2B2AE35;
  Result := Result xor (Result shr 16);
end;
{$pop}
{$pop}

procedure TJsonKeyIndex.Clear;
begin
  FSlots := nil;
  FUsed := 0;
end;

function TJsonKeyIndex.Active: Boolean;
begin
  Result := FSlots <> nil;
end;

procedure TJsonKeyIndex.Place(const Key: string; Position: Integer);
var
  Mask, Slot: LongWord;
begin
  Mask := LongWord(Length(FSlots) - 1);
  Slot := JsonKeyHash(Key) and Mask;
  while FSlots[Slot] <> 0 do
    Slot := (Slot + 1) and Mask;
  FSlots[Slot] := Position + 1;
  Inc(FUsed);
end;

procedure TJsonKeyIndex.Grow(const Keys: TJsonKeyArray; Count: Integer);
var
  Size, Position: Integer;
begin
  Size := 16;
  { At most half full. }
  while Size < Count * 2 do
    Size := Size * 2;
  FSlots := nil;
  SetLength(FSlots, Size);
  FUsed := 0;
  for Position := 0 to Count - 1 do
    Place(Keys[Position], Position);
end;

procedure TJsonKeyIndex.Rebuild(const Keys: TJsonKeyArray; Count: Integer);
begin
  if Count <= JsonKeyIndexThreshold then
    Clear
  else
    Grow(Keys, Count);
end;

procedure TJsonKeyIndex.Added(const Keys: TJsonKeyArray; Position, Count: Integer);
begin
  if not Active then
  begin
    if Count > JsonKeyIndexThreshold then
      Grow(Keys, Count);
    Exit;
  end;
  if (FUsed + 1) * 2 > Length(FSlots) then
    Grow(Keys, Count)
  else
    Place(Keys[Position], Position);
end;

function TJsonKeyIndex.Find(const Keys: TJsonKeyArray; Count: Integer; const Key: string): Integer;
var
  Mask, Slot: LongWord;
  Position: Integer;
begin
  if not Active then
  begin
    for Position := 0 to Count - 1 do
      if Keys[Position] = Key then
        Exit(Position);
    Exit(-1);
  end;
  Mask := LongWord(Length(FSlots) - 1);
  Slot := JsonKeyHash(Key) and Mask;
  while FSlots[Slot] <> 0 do
  begin
    Position := FSlots[Slot] - 1;
    if (Position < Count) and (Keys[Position] = Key) then
      Exit(Position);
    Slot := (Slot + 1) and Mask;
  end;
  Result := -1;
end;

initialization
  { The time and where the library was loaded (randomized). }
  HashSeed := LongWord(GetTickCount64 and $FFFFFFFF) xor LongWord((PtrUInt(@HashSeed) shr 4) and $FFFFFFFF);
end.
