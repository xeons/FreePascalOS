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
  The AES block cipher (FIPS 197) with 128, 192 and 256-bit keys, both
  ways, for the kernel's own uses of it (the 802.11 layer's frame
  protection, Wireless.Aes; encrypted files, Cryptography.AesModes).

  Constant time: the S-box is not a table but computed - the inverse in
  GF(2^8) as x^254, eight bytes at once in a 64-bit word (each byte its
  own lane), and the affine map - so nothing taken or touched depends
  on the key or the data. No vector registers are used (the kernel does
  not save them). Slower than a table by far.
}
unit Cryptography.Aes;

{$mode objfpc}
{$pointermath on}
{ The lane arithmetic wraps by design (also where -Cr is on). }
{$rangechecks off}
{$overflowchecks off}

interface

type
  TAesBlock = array[0..15] of Byte;

  TAesKeySchedule = record
    Rounds: Integer;
    RoundKeys: array[0..239] of Byte;
  end;

{ KeyLength 16, 24 or 32; False for anything else. The schedule serves
  both directions. }
function ExpandAesKey(Key: PByte; KeyLength: Integer; out Schedule: TAesKeySchedule): Boolean;
procedure EncryptAesBlock(constref Schedule: TAesKeySchedule; Input, Output: PByte);
procedure DecryptAesBlock(constref Schedule: TAesKeySchedule; Input, Output: PByte);
{ True when the Count bytes are the same; the time does not depend on
  where they differ. }
function SameBytesConstantTime(First, Second: PByte; Count: Integer): Boolean;
procedure WipeBytes(Data: Pointer; Count: Integer);

implementation

uses
  Runtime.Memory;

const
  LowBits = QWord($0101010101010101);
  HighBits = QWord($8080808080808080);

{ Eight GF(2^8) products at once, each byte of First times the same
  byte of Second (modulo x^8 + x^4 + x^3 + x + 1). }
function MultiplyLanes(First, Second: QWord): QWord;
var
  Bit: Integer;
  Carry: QWord;
begin
  Result := 0;
  for Bit := 0 to 7 do
  begin
    { Each lane's low bit of Second, spread to the whole lane. }
    Result := Result xor (First and ((Second and LowBits) * $FF));
    Carry := (First and HighBits) shr 7;
    First := ((First shl 1) and not LowBits) xor (Carry * $1B);
    Second := (Second shr 1) and not HighBits;
  end;
end;

function RotateLanes(Value: QWord; Count: Integer): QWord; inline;
var
  HighMask: QWord;
begin
  { Bits that move up within each byte, and those that wrap. }
  HighMask := LowBits * ((QWord($FF) shl Count) and $FF);
  Result := ((Value shl Count) and HighMask) or ((Value shr (8 - Count)) and not HighMask);
end;

{ The S-box of each byte: the inverse (x^254; 0 stays 0) and the affine
  map b ^ rot(b,1) ^ rot(b,2) ^ rot(b,3) ^ rot(b,4) ^ 0x63. }
function SubstituteLanes(Value: QWord): QWord;
var
  Square, Power: QWord;
  Step: Integer;
begin
  { x^254 = x^2 x^4 x^8 x^16 x^32 x^64 x^128. }
  Square := MultiplyLanes(Value, Value);
  Power := Square;
  for Step := 2 to 7 do
  begin
    Square := MultiplyLanes(Square, Square);
    Power := MultiplyLanes(Power, Square);
  end;
  Result := Power xor RotateLanes(Power, 1) xor RotateLanes(Power, 2) xor RotateLanes(Power, 3) xor
    RotateLanes(Power, 4) xor (LowBits * $63);
end;

function LoadLanes(Bytes: PByte): QWord;
var
  Index: Integer;
begin
  Result := 0;
  for Index := 7 downto 0 do
    Result := (Result shl 8) or Bytes[Index];
end;

procedure StoreLanes(Bytes: PByte; Value: QWord);
var
  Index: Integer;
begin
  for Index := 0 to 7 do
  begin
    Bytes[Index] := Byte(Value);
    Value := Value shr 8;
  end;
end;

procedure SubstituteBytes(Bytes: PByte; Count: Integer);
var
  Lanes: array[0..7] of Byte;
  Done, Index, Chunk: Integer;
begin
  Done := 0;
  while Done < Count do
  begin
    Chunk := Count - Done;
    if Chunk > 8 then
      Chunk := 8;
    FillMemory(@Lanes, SizeOf(Lanes), 0);
    for Index := 0 to Chunk - 1 do
      Lanes[Index] := Bytes[Done + Index];
    StoreLanes(@Lanes[0], SubstituteLanes(LoadLanes(@Lanes[0])));
    for Index := 0 to Chunk - 1 do
      Bytes[Done + Index] := Lanes[Index];
    Inc(Done, Chunk);
  end;
end;

function TimesX(Value: Byte): Byte; inline;
begin
  Result := Byte((Value shl 1) xor ((Value shr 7) * $1B));
end;

function ExpandAesKey(Key: PByte; KeyLength: Integer; out Schedule: TAesKeySchedule): Boolean;
var
  Words, Total, Index: Integer;
  Temporary: array[0..3] of Byte;
  RoundConstant, Saved: Byte;
begin
  FillMemory(@Schedule, SizeOf(Schedule), 0);
  case KeyLength of
    16: Schedule.Rounds := 10;
    24: Schedule.Rounds := 12;
    32: Schedule.Rounds := 14;
  else
    Exit(False);
  end;
  Words := KeyLength div 4;
  Total := 4 * (Schedule.Rounds + 1);
  CopyMemory(@Schedule.RoundKeys[0], @Key^, KeyLength);
  RoundConstant := 1;
  for Index := Words to Total - 1 do
  begin
    CopyMemory(@Temporary[0], @Schedule.RoundKeys[4 * (Index - 1)], 4);
    if Index mod Words = 0 then
    begin
      Saved := Temporary[0];
      Temporary[0] := Temporary[1];
      Temporary[1] := Temporary[2];
      Temporary[2] := Temporary[3];
      Temporary[3] := Saved;
      SubstituteBytes(@Temporary[0], 4);
      Temporary[0] := Temporary[0] xor RoundConstant;
      RoundConstant := TimesX(RoundConstant);
    end
    else if (Words > 6) and (Index mod Words = 4) then
      SubstituteBytes(@Temporary[0], 4);
    Schedule.RoundKeys[4 * Index] := Schedule.RoundKeys[4 * (Index - Words)] xor Temporary[0];
    Schedule.RoundKeys[4 * Index + 1] := Schedule.RoundKeys[4 * (Index - Words) + 1] xor Temporary[1];
    Schedule.RoundKeys[4 * Index + 2] := Schedule.RoundKeys[4 * (Index - Words) + 2] xor Temporary[2];
    Schedule.RoundKeys[4 * Index + 3] := Schedule.RoundKeys[4 * (Index - Words) + 3] xor Temporary[3];
  end;
  WipeBytes(@Temporary[0], 4);
  Result := True;
end;

procedure AddRoundKey(var State: TAesBlock; constref Schedule: TAesKeySchedule; Round: Integer);
var
  Index: Integer;
begin
  for Index := 0 to 15 do
    State[Index] := State[Index] xor Schedule.RoundKeys[16 * Round + Index];
end;

{ The state is column by column (byte 4c + r is row r of column c). }
procedure ShiftRows(var State: TAesBlock);
var
  Copy: TAesBlock;
  Row, Column: Integer;
begin
  Copy := State;
  for Column := 0 to 3 do
    for Row := 1 to 3 do
      State[4 * Column + Row] := Copy[4 * ((Column + Row) mod 4) + Row];
end;

procedure MixColumns(var State: TAesBlock);
var
  Column: Integer;
  A0, A1, A2, A3, Total: Byte;
begin
  for Column := 0 to 3 do
  begin
    A0 := State[4 * Column];
    A1 := State[4 * Column + 1];
    A2 := State[4 * Column + 2];
    A3 := State[4 * Column + 3];
    Total := A0 xor A1 xor A2 xor A3;
    State[4 * Column] := A0 xor Total xor TimesX(A0 xor A1);
    State[4 * Column + 1] := A1 xor Total xor TimesX(A1 xor A2);
    State[4 * Column + 2] := A2 xor Total xor TimesX(A2 xor A3);
    State[4 * Column + 3] := A3 xor Total xor TimesX(A3 xor A0);
  end;
end;

procedure EncryptAesBlock(constref Schedule: TAesKeySchedule; Input, Output: PByte);
var
  State: TAesBlock;
  Round: Integer;
begin
  CopyMemory(@State[0], @Input^, 16);
  AddRoundKey(State, Schedule, 0);
  for Round := 1 to Schedule.Rounds do
  begin
    SubstituteBytes(@State[0], 16);
    ShiftRows(State);
    if Round < Schedule.Rounds then
      MixColumns(State);
    AddRoundKey(State, Schedule, Round);
  end;
  CopyMemory(@Output^, @State[0], 16);
  WipeBytes(@State[0], 16);
end;

{ The inverse S-box of each byte: the inverse affine map
  rot(b,1) ^ rot(b,3) ^ rot(b,6) ^ 0x05, then the inverse in GF(2^8). }
function InverseSubstituteLanes(Value: QWord): QWord;
var
  Affine, Square, Power: QWord;
  Step: Integer;
begin
  Affine := RotateLanes(Value, 1) xor RotateLanes(Value, 3) xor RotateLanes(Value, 6) xor (LowBits * $05);
  Square := MultiplyLanes(Affine, Affine);
  Power := Square;
  for Step := 2 to 7 do
  begin
    Square := MultiplyLanes(Square, Square);
    Power := MultiplyLanes(Power, Square);
  end;
  Result := Power;
end;

procedure InverseSubstituteBlock(var State: TAesBlock);
begin
  StoreLanes(@State[0], InverseSubstituteLanes(LoadLanes(@State[0])));
  StoreLanes(@State[8], InverseSubstituteLanes(LoadLanes(@State[8])));
end;

procedure InverseShiftRows(var State: TAesBlock);
var
  Copy: TAesBlock;
  Row, Column: Integer;
begin
  Copy := State;
  for Column := 0 to 3 do
    for Row := 1 to 3 do
      State[4 * ((Column + Row) mod 4) + Row] := Copy[4 * Column + Row];
end;

{ The inverse of MixColumns: a step that makes each column what
  MixColumns then takes back (multiplying by 4 x^2 + 5 first). }
procedure InverseMixColumns(var State: TAesBlock);
var
  Column: Integer;
  Even, Odd: Byte;
begin
  for Column := 0 to 3 do
  begin
    Even := TimesX(TimesX(State[4 * Column] xor State[4 * Column + 2]));
    Odd := TimesX(TimesX(State[4 * Column + 1] xor State[4 * Column + 3]));
    State[4 * Column] := State[4 * Column] xor Even;
    State[4 * Column + 1] := State[4 * Column + 1] xor Odd;
    State[4 * Column + 2] := State[4 * Column + 2] xor Even;
    State[4 * Column + 3] := State[4 * Column + 3] xor Odd;
  end;
  MixColumns(State);
end;

procedure DecryptAesBlock(constref Schedule: TAesKeySchedule; Input, Output: PByte);
var
  State: TAesBlock;
  Round: Integer;
begin
  CopyMemory(@State[0], @Input^, 16);
  AddRoundKey(State, Schedule, Schedule.Rounds);
  for Round := Schedule.Rounds - 1 downto 0 do
  begin
    InverseShiftRows(State);
    InverseSubstituteBlock(State);
    AddRoundKey(State, Schedule, Round);
    if Round > 0 then
      InverseMixColumns(State);
  end;
  CopyMemory(@Output^, @State[0], 16);
  WipeBytes(@State[0], 16);
end;

function SameBytesConstantTime(First, Second: PByte; Count: Integer): Boolean;
var
  Index: Integer;
  Difference: Byte;
begin
  Difference := 0;
  for Index := 0 to Count - 1 do
    Difference := Difference or (First[Index] xor Second[Index]);
  Result := Difference = 0;
end;

procedure WipeBytes(Data: Pointer; Count: Integer);
var
  Bytes: PByte;
  Index: Integer;
begin
  Bytes := PByte(Data);
  for Index := 0 to Count - 1 do
    PByte(Bytes + Index)^ := 0;
end;

end.
