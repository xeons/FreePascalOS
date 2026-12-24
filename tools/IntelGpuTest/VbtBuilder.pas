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
  Building VBTs in the tests: bytes, words and text appended, and blocks
  whose size is filled in when they end (intel_vbt_defs.h's
  bdb_block_entry: an id byte, then a 16-bit size).
}
unit VbtBuilder;

{$mode objfpc}

interface

type
  TVbtBuilder = record
    Data: array of Byte;
    Length: LongInt;
  end;

procedure PutByte(var Builder: TVbtBuilder; Value: Byte);
procedure PutWord(var Builder: TVbtBuilder; Value: Word);
procedure PutLongWord(var Builder: TVbtBuilder; Value: LongWord);
procedure PutText(var Builder: TVbtBuilder; const Text: string; Size: LongInt);
procedure SetWord(var Builder: TVbtBuilder; Offset: LongInt; Value: Word);
{ Starts a block: its id and a size filled in by EndBlock. }
function BeginBlock(var Builder: TVbtBuilder; Id: Byte): LongInt;
procedure EndBlock(var Builder: TVbtBuilder; SizeOffset: LongInt);

implementation

procedure PutByte(var Builder: TVbtBuilder; Value: Byte);
begin
  if Builder.Length >= System.Length(Builder.Data) then
    SetLength(Builder.Data, System.Length(Builder.Data) * 2 + 256);
  Builder.Data[Builder.Length] := Value;
  Inc(Builder.Length);
end;

procedure PutWord(var Builder: TVbtBuilder; Value: Word);
begin
  PutByte(Builder, Value and $FF);
  PutByte(Builder, Value shr 8);
end;

procedure PutLongWord(var Builder: TVbtBuilder; Value: LongWord);
begin
  PutWord(Builder, Value and $FFFF);
  PutWord(Builder, Value shr 16);
end;

procedure PutText(var Builder: TVbtBuilder; const Text: string; Size: LongInt);
var
  Index: LongInt;
begin
  for Index := 1 to Size do
    if Index <= System.Length(Text) then
      PutByte(Builder, Ord(Text[Index]))
    else
      PutByte(Builder, 0);
end;

procedure SetWord(var Builder: TVbtBuilder; Offset: LongInt; Value: Word);
begin
  Builder.Data[Offset] := Value and $FF;
  Builder.Data[Offset + 1] := Value shr 8;
end;

function BeginBlock(var Builder: TVbtBuilder; Id: Byte): LongInt;
begin
  PutByte(Builder, Id);
  Result := Builder.Length;
  PutWord(Builder, 0);
end;

procedure EndBlock(var Builder: TVbtBuilder; SizeOffset: LongInt);
begin
  SetWord(Builder, SizeOffset, Builder.Length - SizeOffset - 2);
end;

end.
