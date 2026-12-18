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
  HMAC-SHA512 (RFC 2104) and HKDF-SHA512 (RFC 5869) for the kernel: the
  key derivation of encrypted files (fscrypt policies of version 2).
}
unit Cryptography.Hkdf;

{$mode objfpc}
{$pointermath on}

interface

uses
  Cryptography.Sha512;

const
  HkdfPseudorandomKeySize = Sha512DigestSize;

type
  THmacSha512 = record
    Inner: TSha512Context;
    Outer: TSha512Context;
  end;

procedure StartHmacSha512(out Hmac: THmacSha512; Key: PByte; KeyLength: PtrUInt);
procedure AddHmacSha512(var Hmac: THmacSha512; Data: PByte; Count: PtrUInt);
{ The 64-byte tag; the state is wiped. }
procedure FinishHmacSha512(var Hmac: THmacSha512; Tag: PByte);

{ HKDF-Extract: the 64-byte pseudorandom key of Material with Salt (an
  empty salt stands for 64 zero bytes). }
procedure ExtractHkdf(Salt: PByte; SaltLength: PtrUInt; Material: PByte; MaterialLength: PtrUInt;
  PseudorandomKey: PByte);
{ HKDF-Expand: OutputLength bytes (at most 255 x 64) for Info. False if
  OutputLength is too large. }
function ExpandHkdf(PseudorandomKey: PByte; Info: PByte; InfoLength: PtrUInt; Output: PByte;
  OutputLength: PtrUInt): Boolean;

implementation

uses
  Runtime.Memory,
  Cryptography.Aes;

procedure StartHmacSha512(out Hmac: THmacSha512; Key: PByte; KeyLength: PtrUInt);
var
  Block: array[0..Sha512BlockSize - 1] of Byte;
  Pad: array[0..Sha512BlockSize - 1] of Byte;
  Index: Integer;
  Hashed: TSha512Context;
begin
  FillMemory(@Block[0], SizeOf(Block), 0);
  if KeyLength > Sha512BlockSize then
  begin
    StartSha512(Hashed);
    AddSha512(Hashed, Key, KeyLength);
    FinishSha512(Hashed, @Block[0]);
  end
  else if KeyLength > 0 then
    CopyMemory(@Block[0], Key, KeyLength);
  for Index := 0 to Sha512BlockSize - 1 do
    Pad[Index] := Block[Index] xor $36;
  StartSha512(Hmac.Inner);
  AddSha512(Hmac.Inner, @Pad[0], Sha512BlockSize);
  for Index := 0 to Sha512BlockSize - 1 do
    Pad[Index] := Block[Index] xor $5C;
  StartSha512(Hmac.Outer);
  AddSha512(Hmac.Outer, @Pad[0], Sha512BlockSize);
  WipeBytes(@Block[0], SizeOf(Block));
  WipeBytes(@Pad[0], SizeOf(Pad));
end;

procedure AddHmacSha512(var Hmac: THmacSha512; Data: PByte; Count: PtrUInt);
begin
  AddSha512(Hmac.Inner, Data, Count);
end;

procedure FinishHmacSha512(var Hmac: THmacSha512; Tag: PByte);
var
  InnerDigest: array[0..Sha512DigestSize - 1] of Byte;
begin
  FinishSha512(Hmac.Inner, @InnerDigest[0]);
  AddSha512(Hmac.Outer, @InnerDigest[0], Sha512DigestSize);
  FinishSha512(Hmac.Outer, Tag);
  WipeBytes(@InnerDigest[0], SizeOf(InnerDigest));
end;

procedure ExtractHkdf(Salt: PByte; SaltLength: PtrUInt; Material: PByte; MaterialLength: PtrUInt;
  PseudorandomKey: PByte);
var
  Hmac: THmacSha512;
begin
  { An empty key pads to the same block as HashLen zero bytes. }
  StartHmacSha512(Hmac, Salt, SaltLength);
  AddHmacSha512(Hmac, Material, MaterialLength);
  FinishHmacSha512(Hmac, PseudorandomKey);
end;

function ExpandHkdf(PseudorandomKey: PByte; Info: PByte; InfoLength: PtrUInt; Output: PByte;
  OutputLength: PtrUInt): Boolean;
var
  Hmac: THmacSha512;
  Previous: array[0..Sha512DigestSize - 1] of Byte;
  Counter: Byte;
  Done, Taken: PtrUInt;
begin
  if OutputLength > 255 * Sha512DigestSize then
    Exit(False);
  Done := 0;
  Counter := 0;
  while Done < OutputLength do
  begin
    Inc(Counter);
    StartHmacSha512(Hmac, PseudorandomKey, HkdfPseudorandomKeySize);
    if Counter > 1 then
      AddHmacSha512(Hmac, @Previous[0], Sha512DigestSize);
    AddHmacSha512(Hmac, Info, InfoLength);
    AddHmacSha512(Hmac, @Counter, 1);
    FinishHmacSha512(Hmac, @Previous[0]);
    Taken := OutputLength - Done;
    if Taken > Sha512DigestSize then
      Taken := Sha512DigestSize;
    CopyMemory(Output + Done, @Previous[0], Taken);
    Inc(Done, Taken);
  end;
  WipeBytes(@Previous[0], SizeOf(Previous));
  Result := True;
end;

end.
