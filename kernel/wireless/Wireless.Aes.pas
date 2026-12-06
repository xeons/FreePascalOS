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
  AES encryption (128 and 256-bit keys), AES-CMAC (RFC 4493) and
  AES-GMAC (NIST SP 800-38D with a 96-bit nonce) for the 802.11 layer's
  own protection of management frames (BIP, Wireless.ManagementProtection)
  where the hardware does not do it. Written from FIPS 197 and the NIST
  documents.

  Constant time: the S-box is not a table but computed - the inverse in
  GF(2^8) as x^254, eight bytes at once in a 64-bit word (each byte its
  own lane), then the affine map - so nothing taken or touched depends
  on the key or the data; GHASH multiplies bit by bit with masks. No
  vector registers are used (the kernel does not save them). Slower than
  a table, but the frames it runs on are few (group-addressed management
  frames, beacons).
}
unit Wireless.Aes;

{$mode objfpc}
{$pointermath on}

interface

type
  TAesBlock = array[0..15] of Byte;

  TAesKeySchedule = record
    Rounds: Integer;
    RoundKeys: array[0..239] of Byte;
  end;

{ KeyLength 16 or 32; False for anything else. }
function ExpandAesKey(Key: PByte; KeyLength: Integer; out Schedule: TAesKeySchedule): Boolean;
procedure EncryptAesBlock(constref Schedule: TAesKeySchedule; Input, Output: PByte);
{ The 16-byte AES-CMAC of Data. }
procedure ComputeCmac(constref Schedule: TAesKeySchedule; Data: PByte; Length: Integer; Mac: PByte);
{ The 16-byte GMAC tag of Data (all authenticated, nothing encrypted)
  with a 12-byte nonce. }
procedure ComputeGmac(constref Schedule: TAesKeySchedule; Nonce: PByte; Data: PByte; Length: Integer; Tag: PByte);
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

{ Doubling in GF(2^128) as CMAC's subkeys take it (big endian). }
procedure DoubleBlock(var Block: TAesBlock);
var
  Index: Integer;
  Carry: Byte;
begin
  Carry := Block[0] shr 7;
  for Index := 0 to 14 do
    Block[Index] := Byte((Block[Index] shl 1) or (Block[Index + 1] shr 7));
  Block[15] := Byte((Block[15] shl 1) xor (Carry * $87));
end;

procedure ComputeCmac(constref Schedule: TAesKeySchedule; Data: PByte; Length: Integer; Mac: PByte);
var
  First, Second, Chain, Last: TAesBlock;
  Zero: TAesBlock;
  Blocks, Index, Block, Remaining: Integer;
begin
  FillMemory(@Zero, SizeOf(Zero), 0);
  EncryptAesBlock(Schedule, @Zero[0], @First[0]);
  DoubleBlock(First);
  Second := First;
  DoubleBlock(Second);
  Blocks := (Length + 15) div 16;
  if Blocks = 0 then
    Blocks := 1;
  FillMemory(@Chain, SizeOf(Chain), 0);
  for Block := 0 to Blocks - 2 do
  begin
    for Index := 0 to 15 do
      Chain[Index] := Chain[Index] xor Data[16 * Block + Index];
    EncryptAesBlock(Schedule, @Chain[0], @Chain[0]);
  end;
  Remaining := Length - 16 * (Blocks - 1);
  FillMemory(@Last, SizeOf(Last), 0);
  if Remaining > 0 then
    CopyMemory(@Last[0], @Data[16 * (Blocks - 1)], Remaining);
  if Remaining = 16 then
    for Index := 0 to 15 do
      Last[Index] := Last[Index] xor First[Index]
  else
  begin
    Last[Remaining] := $80;
    for Index := 0 to 15 do
      Last[Index] := Last[Index] xor Second[Index];
  end;
  for Index := 0 to 15 do
    Chain[Index] := Chain[Index] xor Last[Index];
  EncryptAesBlock(Schedule, @Chain[0], Mac);
  WipeBytes(@First[0], 16);
  WipeBytes(@Second[0], 16);
  WipeBytes(@Chain[0], 16);
end;

function LoadBigEndian64(Bytes: PByte): QWord;
var
  Index: Integer;
begin
  Result := 0;
  for Index := 0 to 7 do
    Result := (Result shl 8) or Bytes[Index];
end;

procedure StoreBigEndian64(Bytes: PByte; Value: QWord);
var
  Index: Integer;
begin
  for Index := 7 downto 0 do
  begin
    Bytes[Index] := Byte(Value);
    Value := Value shr 8;
  end;
end;

{ X := X * H in GCM's GF(2^128) (SP 800-38D algorithm 1), bit by bit. }
procedure MultiplyGhash(var XHigh, XLow: QWord; HHigh, HLow: QWord);
var
  ZHigh, ZLow, VHigh, VLow, Mask, Bit: QWord;
  Index: Integer;
begin
  ZHigh := 0;
  ZLow := 0;
  VHigh := HHigh;
  VLow := HLow;
  for Index := 0 to 127 do
  begin
    if Index < 64 then
      Bit := (XHigh shr (63 - Index)) and 1
    else
      Bit := (XLow shr (127 - Index)) and 1;
    Mask := QWord(0) - Bit;
    ZHigh := ZHigh xor (VHigh and Mask);
    ZLow := ZLow xor (VLow and Mask);
    Mask := QWord(0) - (VLow and 1);
    VLow := (VLow shr 1) or (VHigh shl 63);
    VHigh := (VHigh shr 1) xor (QWord($E100000000000000) and Mask);
  end;
  XHigh := ZHigh;
  XLow := ZLow;
end;

procedure ComputeGmac(constref Schedule: TAesKeySchedule; Nonce: PByte; Data: PByte; Length: Integer; Tag: PByte);
var
  Hash, Counter, Mask: TAesBlock;
  HHigh, HLow, XHigh, XLow: QWord;
  Block: TAesBlock;
  Done, Count, Index: Integer;
begin
  FillMemory(@Block, SizeOf(Block), 0);
  EncryptAesBlock(Schedule, @Block[0], @Hash[0]);
  HHigh := LoadBigEndian64(@Hash[0]);
  HLow := LoadBigEndian64(@Hash[8]);
  XHigh := 0;
  XLow := 0;
  Done := 0;
  while Done < Length do
  begin
    Count := Length - Done;
    if Count > 16 then
      Count := 16;
    FillMemory(@Block, SizeOf(Block), 0);
    CopyMemory(@Block[0], @Data[Done], Count);
    XHigh := XHigh xor LoadBigEndian64(@Block[0]);
    XLow := XLow xor LoadBigEndian64(@Block[8]);
    MultiplyGhash(XHigh, XLow, HHigh, HLow);
    Inc(Done, Count);
  end;
  { The lengths block: len(A) || len(C) in bits; C is empty. }
  XHigh := XHigh xor (QWord(Length) * 8);
  MultiplyGhash(XHigh, XLow, HHigh, HLow);
  CopyMemory(@Counter[0], @Nonce^, 12);
  Counter[12] := 0;
  Counter[13] := 0;
  Counter[14] := 0;
  Counter[15] := 1;
  EncryptAesBlock(Schedule, @Counter[0], @Mask[0]);
  StoreBigEndian64(@Block[0], XHigh);
  StoreBigEndian64(@Block[8], XLow);
  for Index := 0 to 15 do
    Tag[Index] := Block[Index] xor Mask[Index];
  WipeBytes(@Hash[0], 16);
  WipeBytes(@Mask[0], 16);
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
