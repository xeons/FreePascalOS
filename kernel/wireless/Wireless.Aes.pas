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
  AES-CMAC (RFC 4493) and AES-GMAC (NIST SP 800-38D with a 96-bit
  nonce) for the 802.11 layer's own protection of management frames
  (BIP, Wireless.ManagementProtection) where the hardware does not do
  it, over the constant-time block cipher of Cryptography.Aes. Written
  from the NIST documents. GHASH multiplies bit by bit with masks.
}
unit Wireless.Aes;

{$mode objfpc}
{$pointermath on}

interface

uses
  Cryptography.Aes;

{ The 16-byte AES-CMAC of Data. }
procedure ComputeCmac(constref Schedule: TAesKeySchedule; Data: PByte; Length: Integer; Mac: PByte);
{ The 16-byte GMAC tag of Data (all authenticated, nothing encrypted)
  with a 12-byte nonce. }
procedure ComputeGmac(constref Schedule: TAesKeySchedule; Nonce: PByte; Data: PByte; Length: Integer; Tag: PByte);

implementation

uses
  Runtime.Memory;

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
{$push}{$Q-}{$R-} { masks are made by 0 - bit, modulo 2^64 }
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
{$pop}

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

end.
