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
  AES modes for encrypted storage:

    XTS      (IEEE 1619) for file contents: each data unit (a file
             system block) on its own, its number the tweak; whole
             16-byte blocks only, as storage has no partial ones
    CTS-CBC  (CBC with ciphertext stealing, the variant that swaps the
             last two blocks: RFC 3962, NIST SP 800-38A addendum CS3)
             for file names, which keep their length past 16 bytes

  Both change Data in place.
}
unit Cryptography.AesModes;

{$mode objfpc}
{$pointermath on}

interface

uses
  Cryptography.Aes;

type
  { The two halves of an XTS key: one encrypts the data, the other the
    tweak. }
  TXtsKey = record
    DataKey: TAesKeySchedule;
    TweakKey: TAesKeySchedule;
  end;

{ KeyLength 32 (AES-128) or 64 (AES-256). }
function PrepareXtsKey(Key: PByte; KeyLength: Integer; out XtsKey: TXtsKey): Boolean;
{ Length a multiple of 16; Tweak 16 bytes (fscrypt: the block number,
  little endian). False for other lengths. }
function EncryptXts(constref XtsKey: TXtsKey; Tweak: PByte; Data: PByte; Length: PtrUInt): Boolean;
function DecryptXts(constref XtsKey: TXtsKey; Tweak: PByte; Data: PByte; Length: PtrUInt): Boolean;

{ Length 16 or more; Iv 16 bytes. False for shorter data. }
function EncryptCtsCbc(constref Schedule: TAesKeySchedule; Iv: PByte; Data: PByte; Length: PtrUInt): Boolean;
function DecryptCtsCbc(constref Schedule: TAesKeySchedule; Iv: PByte; Data: PByte; Length: PtrUInt): Boolean;

implementation

uses
  Runtime.Memory;

procedure XorBlock(Target, Source: PByte; Count: PtrUInt = 16);
var
  Index: PtrUInt;
begin
  if Count > 0 then
    for Index := 0 to Count - 1 do
      Target[Index] := Target[Index] xor Source[Index];
end;

{ --- XTS ------------------------------------------------------------------- }

function PrepareXtsKey(Key: PByte; KeyLength: Integer; out XtsKey: TXtsKey): Boolean;
begin
  FillMemory(@XtsKey, SizeOf(XtsKey), 0);
  Result := ((KeyLength = 32) or (KeyLength = 64)) and
    ExpandAesKey(Key, KeyLength div 2, XtsKey.DataKey) and
    ExpandAesKey(Key + KeyLength div 2, KeyLength div 2, XtsKey.TweakKey);
end;

{ The tweak times x in GF(2^128), little endian (x^128 = x^7 + x^2 + x + 1). }
procedure NextTweak(var Tweak: TAesBlock);
var
  Index: Integer;
  Carry, NextCarry: Byte;
begin
  Carry := 0;
  for Index := 0 to 15 do
  begin
    NextCarry := Tweak[Index] shr 7;
    Tweak[Index] := Byte((Tweak[Index] shl 1) or Carry);
    Carry := NextCarry;
  end;
  { Without a branch on the tweak's top bit. }
  Tweak[0] := Tweak[0] xor (Carry * $87);
end;

function TransformXts(constref XtsKey: TXtsKey; TweakValue: PByte; Data: PByte; Length: PtrUInt;
  Encrypting: Boolean): Boolean;
var
  Tweak: TAesBlock;
  Offset: PtrUInt;
begin
  if (Length = 0) or ((Length mod 16) <> 0) then
    Exit(False);
  EncryptAesBlock(XtsKey.TweakKey, TweakValue, @Tweak[0]);
  Offset := 0;
  while Offset < Length do
  begin
    XorBlock(Data + Offset, @Tweak[0]);
    if Encrypting then
      EncryptAesBlock(XtsKey.DataKey, Data + Offset, Data + Offset)
    else
      DecryptAesBlock(XtsKey.DataKey, Data + Offset, Data + Offset);
    XorBlock(Data + Offset, @Tweak[0]);
    NextTweak(Tweak);
    Inc(Offset, 16);
  end;
  WipeBytes(@Tweak[0], SizeOf(Tweak));
  Result := True;
end;

function EncryptXts(constref XtsKey: TXtsKey; Tweak: PByte; Data: PByte; Length: PtrUInt): Boolean;
begin
  Result := TransformXts(XtsKey, Tweak, Data, Length, True);
end;

function DecryptXts(constref XtsKey: TXtsKey; Tweak: PByte; Data: PByte; Length: PtrUInt): Boolean;
begin
  Result := TransformXts(XtsKey, Tweak, Data, Length, False);
end;

{ --- CTS-CBC ------------------------------------------------------------- }

{ The bytes in the last (partial or full) block, and where the blocks
  before the last two end. }
procedure SplitTail(Length: PtrUInt; out TailLength, LeadLength: PtrUInt);
begin
  TailLength := Length mod 16;
  if TailLength = 0 then
    TailLength := 16;
  LeadLength := Length - TailLength - 16;
end;

function EncryptCtsCbc(constref Schedule: TAesKeySchedule; Iv: PByte; Data: PByte; Length: PtrUInt): Boolean;
var
  Chain, Last: TAesBlock;
  Offset, TailLength, LeadLength: PtrUInt;
begin
  if Length < 16 then
    Exit(False);
  CopyMemory(@Chain[0], Iv, 16);
  if Length = 16 then
  begin
    XorBlock(Data, @Chain[0]);
    EncryptAesBlock(Schedule, Data, Data);
    WipeBytes(@Chain[0], 16);
    Exit(True);
  end;
  SplitTail(Length, TailLength, LeadLength);
  Offset := 0;
  while Offset < LeadLength do
  begin
    XorBlock(Data + Offset, @Chain[0]);
    EncryptAesBlock(Schedule, Data + Offset, Data + Offset);
    CopyMemory(@Chain[0], Data + Offset, 16);
    Inc(Offset, 16);
  end;
  { The second to last block, chained: its first TailLength bytes become
    the last block; the last block, zero padded and chained to it, comes
    before them. }
  XorBlock(@Chain[0], Data + LeadLength);
  EncryptAesBlock(Schedule, @Chain[0], @Chain[0]);
  FillMemory(@Last[0], 16, 0);
  CopyMemory(@Last[0], Data + LeadLength + 16, TailLength);
  XorBlock(@Last[0], @Chain[0]);
  EncryptAesBlock(Schedule, @Last[0], Data + LeadLength);
  CopyMemory(Data + LeadLength + 16, @Chain[0], TailLength);
  WipeBytes(@Chain[0], 16);
  WipeBytes(@Last[0], 16);
  Result := True;
end;

function DecryptCtsCbc(constref Schedule: TAesKeySchedule; Iv: PByte; Data: PByte; Length: PtrUInt): Boolean;
var
  Chain, Cipher, Middle, Last: TAesBlock;
  Offset, TailLength, LeadLength: PtrUInt;
begin
  if Length < 16 then
    Exit(False);
  CopyMemory(@Chain[0], Iv, 16);
  if Length = 16 then
  begin
    DecryptAesBlock(Schedule, Data, Data);
    XorBlock(Data, @Chain[0]);
    WipeBytes(@Chain[0], 16);
    Exit(True);
  end;
  SplitTail(Length, TailLength, LeadLength);
  Offset := 0;
  while Offset < LeadLength do
  begin
    CopyMemory(@Cipher[0], Data + Offset, 16);
    DecryptAesBlock(Schedule, Data + Offset, Data + Offset);
    XorBlock(Data + Offset, @Chain[0]);
    Chain := Cipher;
    Inc(Offset, 16);
  end;
  { The full block first gives the last plaintext (against the
    encrypted second to last block, whose missing end it also holds). }
  DecryptAesBlock(Schedule, Data + LeadLength, @Last[0]);
  FillMemory(@Middle[0], 16, 0);
  CopyMemory(@Middle[0], Data + LeadLength + 16, TailLength);
  if TailLength < 16 then
    CopyMemory(@Middle[TailLength], @Last[TailLength], 16 - TailLength);
  XorBlock(@Last[0], @Middle[0]);
  DecryptAesBlock(Schedule, @Middle[0], @Middle[0]);
  XorBlock(@Middle[0], @Chain[0]);
  CopyMemory(Data + LeadLength, @Middle[0], 16);
  CopyMemory(Data + LeadLength + 16, @Last[0], TailLength);
  WipeBytes(@Chain[0], 16);
  WipeBytes(@Middle[0], 16);
  WipeBytes(@Last[0], 16);
  Result := True;
end;

end.
