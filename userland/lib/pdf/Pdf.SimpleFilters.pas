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
  The small stream filters (ISO 32000-1, 7.4.2, 7.4.3, 7.4.5):
  ASCIIHexDecode (pairs of hexadecimal digits up to >, white space
  ignored, an odd last digit followed by 0), ASCII85Decode (groups of
  five base-85 digits for four bytes, z for four zeros, ~> at the end,
  a short last group padded with u) and RunLengthDecode (a length byte:
  0-127 copies the next length+1 bytes, 129-255 repeats the next byte
  257-length times, 128 ends).

  All three stop at the end of their data or at a byte that breaks the
  format, keeping what they decoded.
}
unit Pdf.SimpleFilters;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  SysUtils,
  Pdf.ByteBuffers;

function DecodeAsciiHex(Data: PByte; Count: SizeInt): TBytes;
function DecodeAscii85(Data: PByte; Count: SizeInt): TBytes;
function DecodeRunLength(Data: PByte; Count: SizeInt): TBytes;

implementation

function HexDigitValue(Value: Byte): LongInt;
begin
  case Value of
    Ord('0')..Ord('9'): Result := Value - Ord('0');
    Ord('a')..Ord('f'): Result := Value - Ord('a') + 10;
    Ord('A')..Ord('F'): Result := Value - Ord('A') + 10;
  else
    Result := -1;
  end;
end;

function DecodeAsciiHex(Data: PByte; Count: SizeInt): TBytes;
var
  Buffer: TByteBuffer;
  Position: SizeInt;
  Digit, Pending: LongInt;
begin
  StartBuffer(Buffer, Count div 2);
  Pending := -1;
  Position := 0;
  while Position < Count do
  begin
    if Data[Position] = Ord('>') then
      Break;
    Digit := HexDigitValue(Data[Position]);
    Inc(Position);
    if Digit < 0 then
      Continue;
    if Pending < 0 then
      Pending := Digit
    else
    begin
      AppendByte(Buffer, Byte(Pending * 16 + Digit));
      Pending := -1;
    end;
  end;
  if Pending >= 0 then
    AppendByte(Buffer, Byte(Pending * 16));
  Result := FinishBuffer(Buffer);
end;

function DecodeAscii85(Data: PByte; Count: SizeInt): TBytes;
var
  Buffer: TByteBuffer;
  Position: SizeInt;
  Group: array[0..4] of LongWord;
  Filled, Index: LongInt;
  Value: QWord;
  Character: Byte;
begin
  StartBuffer(Buffer, (Count div 5) * 4 + 4);
  Filled := 0;
  Position := 0;
  { A leading <~ (as PostScript writes it) is skipped. }
  if (Count >= 2) and (Data[0] = Ord('<')) and (Data[1] = Ord('~')) then
    Position := 2;
  while Position < Count do
  begin
    Character := Data[Position];
    Inc(Position);
    if Character in [0, 9, 10, 12, 13, 32] then
      Continue;
    if Character = Ord('~') then
      Break;
    if (Character = Ord('z')) and (Filled = 0) then
    begin
      for Index := 1 to 4 do
        AppendByte(Buffer, 0);
      Continue;
    end;
    if (Character < Ord('!')) or (Character > Ord('u')) then
      Break;
    Group[Filled] := Character - Ord('!');
    Inc(Filled);
    if Filled = 5 then
    begin
      Value := 0;
      for Index := 0 to 4 do
        Value := Value * 85 + Group[Index];
      AppendByte(Buffer, Byte(Value shr 24));
      AppendByte(Buffer, Byte(Value shr 16));
      AppendByte(Buffer, Byte(Value shr 8));
      AppendByte(Buffer, Byte(Value));
      Filled := 0;
    end;
  end;
  if Filled > 1 then
  begin
    for Index := Filled to 4 do
      Group[Index] := 84;
    Value := 0;
    for Index := 0 to 4 do
      Value := Value * 85 + Group[Index];
    for Index := 0 to Filled - 2 do
      AppendByte(Buffer, Byte(Value shr (24 - 8 * Index)));
  end;
  Result := FinishBuffer(Buffer);
end;

function DecodeRunLength(Data: PByte; Count: SizeInt): TBytes;
var
  Buffer: TByteBuffer;
  Position: SizeInt;
  RunLength, Index: LongInt;
begin
  StartBuffer(Buffer, Count * 2);
  Position := 0;
  while Position < Count do
  begin
    RunLength := Data[Position];
    Inc(Position);
    if RunLength = 128 then
      Break;
    if RunLength < 128 then
    begin
      Index := RunLength + 1;
      if Index > Count - Position then
        Index := Count - Position;
      AppendBytes(Buffer, Data + Position, Index);
      Inc(Position, Index);
    end
    else
    begin
      if Position >= Count then
        Break;
      for Index := 1 to 257 - RunLength do
        AppendByte(Buffer, Data[Position]);
      Inc(Position);
    end;
    if Buffer.Overflowed then
      Break;
  end;
  Result := FinishBuffer(Buffer);
end;

end.
