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
  A set of strings (open addressing over 64-bit hashes), for the
  compiler: the keys of $badfilter filters, filters already seen.
}
unit ContentBlocking.StringSets;

{$mode objfpc}
{$H+}

interface

type
  TStringSet = class
  private type
    TSetSlot = record
      Hash: QWord;
      Text: string;
    end;
  private
    FSlots: array of TSetSlot;
    FCount: Integer;
    procedure Grow;
    function Place(const Text: string; Hash: QWord): PtrUInt;
  public
    constructor Create;
    { False when Text was there already. }
    function Add(const Text: string): Boolean;
    function Contains(const Text: string): Boolean;
    procedure Clear;
    property Count: Integer read FCount;
  end;

implementation

uses
  ContentBlocking.Hashing;

constructor TStringSet.Create;
begin
  inherited Create;
  SetLength(FSlots, 64);
end;

procedure TStringSet.Clear;
begin
  FSlots := nil;
  SetLength(FSlots, 64);
  FCount := 0;
end;

function TStringSet.Place(const Text: string; Hash: QWord): PtrUInt;
var
  Mask: PtrUInt;
begin
  Mask := Length(FSlots) - 1;
  Result := Hash and Mask;
  while (FSlots[Result].Hash <> 0) and not ((FSlots[Result].Hash = Hash) and (FSlots[Result].Text = Text)) do
    Result := (Result + 1) and Mask;
end;

procedure TStringSet.Grow;
var
  Old: array of TSetSlot;
  Index: Integer;
  Slot: PtrUInt;
begin
  Old := FSlots;
  FSlots := nil;
  SetLength(FSlots, Length(Old) * 2);
  for Index := 0 to High(Old) do
    if Old[Index].Hash <> 0 then
    begin
      Slot := Place(Old[Index].Text, Old[Index].Hash);
      FSlots[Slot] := Old[Index];
    end;
end;

function HashOf(const Text: string): QWord; inline;
begin
  Result := HashString64(Text);
  if Result = 0 then
    Result := 1;
end;

function TStringSet.Add(const Text: string): Boolean;
var
  Hash: QWord;
  Slot: PtrUInt;
begin
  Hash := HashOf(Text);
  Slot := Place(Text, Hash);
  if FSlots[Slot].Hash <> 0 then
    Exit(False);
  FSlots[Slot].Hash := Hash;
  FSlots[Slot].Text := Text;
  Inc(FCount);
  if FCount * 2 > Length(FSlots) then
    Grow;
  Result := True;
end;

function TStringSet.Contains(const Text: string): Boolean;
var
  Hash: QWord;
begin
  if FCount = 0 then
    Exit(False);
  Hash := HashOf(Text);
  Result := FSlots[Place(Text, Hash)].Hash <> 0;
end;

end.
