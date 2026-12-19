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
  Little and big endian numbers in byte buffers, for laying out the
  on-disk records of the file systems libformatting makes.
}
unit Formatting.Bytes;

{$mode objfpc}{$H+}
{$pointermath on}

interface

procedure PutLittle16(Buffer: PByte; Offset: SizeUInt; Value: Word);
procedure PutLittle32(Buffer: PByte; Offset: SizeUInt; Value: LongWord);
procedure PutLittle64(Buffer: PByte; Offset: SizeUInt; Value: QWord);
procedure PutBig32(Buffer: PByte; Offset: SizeUInt; Value: LongWord);
function GetLittle16(Buffer: PByte; Offset: SizeUInt): Word;
function GetLittle32(Buffer: PByte; Offset: SizeUInt): LongWord;
function GetLittle64(Buffer: PByte; Offset: SizeUInt): QWord;
function GetBig32(Buffer: PByte; Offset: SizeUInt): LongWord;
{ Count bytes of Text (padded with Pad) at Buffer + Offset. }
procedure PutText(Buffer: PByte; Offset: SizeUInt; const Text: string; Count: SizeUInt; Pad: Byte);

{ Value / Divisor, rounded up. }
function DivideRoundingUp(Value, Divisor: QWord): QWord;
{ Value rounded up to a multiple of Alignment (not zero). }
function AlignUp(Value, Alignment: QWord): QWord;

implementation

procedure PutLittle16(Buffer: PByte; Offset: SizeUInt; Value: Word);
begin
  Buffer[Offset] := Byte(Value);
  Buffer[Offset + 1] := Byte(Value shr 8);
end;

procedure PutLittle32(Buffer: PByte; Offset: SizeUInt; Value: LongWord);
begin
  PutLittle16(Buffer, Offset, Word(Value));
  PutLittle16(Buffer, Offset + 2, Word(Value shr 16));
end;

procedure PutLittle64(Buffer: PByte; Offset: SizeUInt; Value: QWord);
begin
  PutLittle32(Buffer, Offset, LongWord(Value));
  PutLittle32(Buffer, Offset + 4, LongWord(Value shr 32));
end;

procedure PutBig32(Buffer: PByte; Offset: SizeUInt; Value: LongWord);
begin
  Buffer[Offset] := Byte(Value shr 24);
  Buffer[Offset + 1] := Byte(Value shr 16);
  Buffer[Offset + 2] := Byte(Value shr 8);
  Buffer[Offset + 3] := Byte(Value);
end;

function GetLittle16(Buffer: PByte; Offset: SizeUInt): Word;
begin
  Result := Word(Buffer[Offset]) or (Word(Buffer[Offset + 1]) shl 8);
end;

function GetLittle32(Buffer: PByte; Offset: SizeUInt): LongWord;
begin
  Result := LongWord(GetLittle16(Buffer, Offset)) or (LongWord(GetLittle16(Buffer, Offset + 2)) shl 16);
end;

function GetLittle64(Buffer: PByte; Offset: SizeUInt): QWord;
begin
  Result := QWord(GetLittle32(Buffer, Offset)) or (QWord(GetLittle32(Buffer, Offset + 4)) shl 32);
end;

function GetBig32(Buffer: PByte; Offset: SizeUInt): LongWord;
begin
  Result := (LongWord(Buffer[Offset]) shl 24) or (LongWord(Buffer[Offset + 1]) shl 16) or
    (LongWord(Buffer[Offset + 2]) shl 8) or LongWord(Buffer[Offset + 3]);
end;

procedure PutText(Buffer: PByte; Offset: SizeUInt; const Text: string; Count: SizeUInt; Pad: Byte);
var
  Index: SizeUInt;
begin
  Index := 0;
  while Index < Count do
  begin
    if Index < SizeUInt(Length(Text)) then
      Buffer[Offset + Index] := Byte(Text[Index + 1])
    else
      Buffer[Offset + Index] := Pad;
    Inc(Index);
  end;
end;

function DivideRoundingUp(Value, Divisor: QWord): QWord;
begin
  Result := Value div Divisor;
  if Value mod Divisor <> 0 then
    Inc(Result);
end;

function AlignUp(Value, Alignment: QWord): QWord;
begin
  Result := DivideRoundingUp(Value, Alignment) * Alignment;
end;

end.
