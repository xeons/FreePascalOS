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
  Reading a JBIG2 stream: big-endian fields of whole bytes (segment
  headers and data headers), and bits from the highest of each byte
  (Huffman codes and the fields between them). Reading past the end of
  the data a reader was given is EJbig2Error, never a fault.
}
unit Pdf.Jbig2.Readers;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  Pdf.Jbig2.Bitmaps;

type
  TJbig2Reader = record
    Data: PByte;
    Position: SizeInt;
    Finish: SizeInt;
  end;

  TJbig2BitReader = record
    Data: PByte;
    { The byte being read and the bit in it (0 = the highest). }
    Position: SizeInt;
    Bit: LongInt;
    Finish: SizeInt;
  end;

procedure StartReader(out Reader: TJbig2Reader; Data: PByte; Start, Finish: SizeInt);
function BytesLeft(constref Reader: TJbig2Reader): SizeInt; inline;
function ReadByte(var Reader: TJbig2Reader): Byte;
function ReadSignedByte(var Reader: TJbig2Reader): LongInt;
function ReadWord(var Reader: TJbig2Reader): LongWord;
function ReadLongWord(var Reader: TJbig2Reader): LongWord;
function ReadLongInt(var Reader: TJbig2Reader): LongInt;
procedure SkipBytes(var Reader: TJbig2Reader; Count: SizeInt);

procedure StartBitReader(out Reader: TJbig2BitReader; Data: PByte; Start, Finish: SizeInt);
function ReadBit(var Reader: TJbig2BitReader): LongInt; inline;
{ Count bits (at most 32), the first read the highest. }
function ReadBits(var Reader: TJbig2BitReader; Count: LongInt): LongWord;
{ Skips what is left of the byte being read. }
procedure AlignBitReader(var Reader: TJbig2BitReader);
{ The first byte not yet (wholly or partly) read. }
function BitReaderBytePosition(constref Reader: TJbig2BitReader): SizeInt;

implementation

procedure StartReader(out Reader: TJbig2Reader; Data: PByte; Start, Finish: SizeInt);
begin
  Reader.Data := Data;
  Reader.Position := Start;
  Reader.Finish := Finish;
end;

function BytesLeft(constref Reader: TJbig2Reader): SizeInt;
begin
  Result := Reader.Finish - Reader.Position;
  if Result < 0 then
    Result := 0;
end;

function ReadByte(var Reader: TJbig2Reader): Byte;
begin
  if (Reader.Position < 0) or (Reader.Position >= Reader.Finish) then
    Jbig2Fail('data ends early');
  Result := Reader.Data[Reader.Position];
  Inc(Reader.Position);
end;

function ReadSignedByte(var Reader: TJbig2Reader): LongInt;
begin
  Result := ShortInt(ReadByte(Reader));
end;

function ReadWord(var Reader: TJbig2Reader): LongWord;
begin
  Result := LongWord(ReadByte(Reader)) shl 8;
  Result := Result or ReadByte(Reader);
end;

function ReadLongWord(var Reader: TJbig2Reader): LongWord;
begin
  Result := ReadWord(Reader) shl 16;
  Result := Result or ReadWord(Reader);
end;

function ReadLongInt(var Reader: TJbig2Reader): LongInt;
begin
  Result := LongInt(ReadLongWord(Reader));
end;

procedure SkipBytes(var Reader: TJbig2Reader; Count: SizeInt);
begin
  if (Count < 0) or (Count > BytesLeft(Reader)) then
    Jbig2Fail('data ends early');
  Inc(Reader.Position, Count);
end;

procedure StartBitReader(out Reader: TJbig2BitReader; Data: PByte; Start, Finish: SizeInt);
begin
  Reader.Data := Data;
  Reader.Position := Start;
  Reader.Bit := 0;
  Reader.Finish := Finish;
end;

function ReadBit(var Reader: TJbig2BitReader): LongInt;
begin
  if (Reader.Position < 0) or (Reader.Position >= Reader.Finish) then
    Jbig2Fail('data ends early');
  Result := (Reader.Data[Reader.Position] shr (7 - Reader.Bit)) and 1;
  Inc(Reader.Bit);
  if Reader.Bit = 8 then
  begin
    Reader.Bit := 0;
    Inc(Reader.Position);
  end;
end;

function ReadBits(var Reader: TJbig2BitReader; Count: LongInt): LongWord;
var
  Index: LongInt;
begin
  if (Count < 0) or (Count > 32) then
    Jbig2Fail('bad field size');
  Result := 0;
  for Index := 1 to Count do
    Result := (Result shl 1) or LongWord(ReadBit(Reader));
end;

procedure AlignBitReader(var Reader: TJbig2BitReader);
begin
  if Reader.Bit <> 0 then
  begin
    Reader.Bit := 0;
    Inc(Reader.Position);
  end;
end;

function BitReaderBytePosition(constref Reader: TJbig2BitReader): SizeInt;
begin
  Result := Reader.Position;
  if Reader.Bit <> 0 then
    Inc(Result);
end;

end.
