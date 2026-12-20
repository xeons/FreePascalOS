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
  The security manager's cryptographic functions (Core Vol 3 Part H 2.2):
  e (AES-128), c1 and s1 for LE legacy pairing, f4, f5, f6 and g2 for LE
  Secure Connections (on AES-CMAC), and ah, which resolves a private
  address with an identity resolving key.

  The specification writes every value most significant octet first;
  SMP carries them least significant octet first. Every routine here
  takes and gives them as SMP carries them (little endian), and turns
  them around for AES itself, so the protocol code passes packet bytes
  straight in. A1 and A2 are seven bytes: the address as on the air
  (least significant octet first), then its type (0 public, 1 random).
  IOcap is three bytes: IO capability, OOB flag, AuthReq.
}
unit Bluetooth.SmpCrypto;

{$mode objfpc}
{$pointermath on}

interface

type
  TSmpBlock = array[0..15] of Byte;
  TSmpPublicCoordinate = array[0..31] of Byte;

{ e(Key, Plain): AES-128. }
procedure SmpEncrypt(constref Key, Plain: TSmpBlock; out Cipher: TSmpBlock);
{ AES-CMAC of Length bytes of Message with Key. }
procedure SmpCmac(constref Key: TSmpBlock; Message: PByte; Length: LongWord; out Mac: TSmpBlock);

{ c1: the legacy pairing confirm value. Request and Response are the
  7-byte Pairing Request and Response commands (code first);
  InitiatorType and ResponderType are 0 public, 1 random. }
procedure SmpC1(constref Key, Random: TSmpBlock; Request, Response: PByte; InitiatorType: Byte;
  Initiator: PByte; ResponderType: Byte; Responder: PByte; out Confirm: TSmpBlock);
{ s1: the short term key from the responder's and initiator's randoms. }
procedure SmpS1(constref Key, ResponderRandom, InitiatorRandom: TSmpBlock; out ShortTermKey: TSmpBlock);
{ f4: a Secure Connections confirm value; U and V are public key X
  coordinates, X the nonce, Z the passkey bit (80h or 81h) or 0. }
procedure SmpF4(U, V: PByte; constref X: TSmpBlock; Z: Byte; out Confirm: TSmpBlock);
{ f5: MacKey and LTK from the Diffie-Hellman key W. }
procedure SmpF5(W: PByte; constref FirstNonce, SecondNonce: TSmpBlock; FirstAddress, SecondAddress: PByte;
  out MacKey, LongTermKey: TSmpBlock);
{ f6: a DHKey check value. }
procedure SmpF6(constref MacKey, FirstNonce, SecondNonce, R: TSmpBlock; IoCapability: PByte;
  FirstAddress, SecondAddress: PByte; out Check: TSmpBlock);
{ g2: the six-digit number for numeric comparison. }
function SmpG2(U, V: PByte; constref X, Y: TSmpBlock): LongWord;
{ ah: the hash of a resolvable private address's random part (3 bytes
  in, 3 bytes out). }
procedure SmpAh(constref IdentityKey: TSmpBlock; Random: PByte; Hash: PByte);
{ True if the resolvable private Address (6 bytes, on-air order) was
  made with IdentityKey. }
function ResolvesPrivateAddress(constref IdentityKey: TSmpBlock; Address: PByte): Boolean;

implementation

uses
  Runtime.Memory,
  Cryptography.Aes,
  Wireless.Aes;

const
  MaximumCmacMessage = 80;

procedure Reverse(Source, Destination: PByte; Count: LongWord);
var
  Index: LongWord;
begin
  for Index := 0 to Count - 1 do
    Destination[Index] := Source[Count - 1 - Index];
end;

procedure SmpEncrypt(constref Key, Plain: TSmpBlock; out Cipher: TSmpBlock);
var
  KeyBigEndian, PlainBigEndian, Output: TSmpBlock;
  Schedule: TAesKeySchedule;
begin
  Reverse(@Key[0], @KeyBigEndian[0], 16);
  Reverse(@Plain[0], @PlainBigEndian[0], 16);
  ExpandAesKey(@KeyBigEndian[0], 16, Schedule);
  EncryptAesBlock(Schedule, @PlainBigEndian[0], @Output[0]);
  Reverse(@Output[0], @Cipher[0], 16);
  WipeBytes(@Schedule, SizeOf(Schedule));
  WipeBytes(@KeyBigEndian[0], 16);
end;

procedure SmpCmac(constref Key: TSmpBlock; Message: PByte; Length: LongWord; out Mac: TSmpBlock);
var
  KeyBigEndian, Output: TSmpBlock;
  MessageBigEndian: array[0..MaximumCmacMessage - 1] of Byte;
  Schedule: TAesKeySchedule;
begin
  ZeroMemory(@Mac, SizeOf(Mac));
  if Length > MaximumCmacMessage then
    Exit;
  Reverse(@Key[0], @KeyBigEndian[0], 16);
  if Length > 0 then
    Reverse(Message, @MessageBigEndian[0], Length);
  ExpandAesKey(@KeyBigEndian[0], 16, Schedule);
  ComputeCmac(Schedule, @MessageBigEndian[0], Length, @Output[0]);
  Reverse(@Output[0], @Mac[0], 16);
  WipeBytes(@Schedule, SizeOf(Schedule));
  WipeBytes(@KeyBigEndian[0], 16);
  WipeBytes(@MessageBigEndian[0], SizeOf(MessageBigEndian));
end;

procedure XorBlock(var Target: TSmpBlock; constref Other: TSmpBlock);
var
  Index: Integer;
begin
  for Index := 0 to 15 do
    Target[Index] := Target[Index] xor Other[Index];
end;

procedure SmpC1(constref Key, Random: TSmpBlock; Request, Response: PByte; InitiatorType: Byte;
  Initiator: PByte; ResponderType: Byte; Responder: PByte; out Confirm: TSmpBlock);
var
  First, Second, Work: TSmpBlock;
  Index: Integer;
begin
  { p1 = pres || preq || rat' || iat', least significant octet first. }
  First[0] := InitiatorType;
  First[1] := ResponderType;
  for Index := 0 to 6 do
  begin
    First[2 + Index] := Request[Index];
    First[9 + Index] := Response[Index];
  end;
  { p2 = padding || ia || ra. }
  ZeroMemory(@Second, SizeOf(Second));
  for Index := 0 to 5 do
  begin
    Second[Index] := Responder[Index];
    Second[6 + Index] := Initiator[Index];
  end;
  Work := Random;
  XorBlock(Work, First);
  SmpEncrypt(Key, Work, Work);
  XorBlock(Work, Second);
  SmpEncrypt(Key, Work, Confirm);
end;

procedure SmpS1(constref Key, ResponderRandom, InitiatorRandom: TSmpBlock; out ShortTermKey: TSmpBlock);
var
  Joined: TSmpBlock;
  Index: Integer;
begin
  { r' = r1' || r2': the low halves, r1 (the responder's) on top. }
  for Index := 0 to 7 do
  begin
    Joined[Index] := InitiatorRandom[Index];
    Joined[8 + Index] := ResponderRandom[Index];
  end;
  SmpEncrypt(Key, Joined, ShortTermKey);
end;

procedure SmpF4(U, V: PByte; constref X: TSmpBlock; Z: Byte; out Confirm: TSmpBlock);
var
  Message: array[0..64] of Byte;
  Index: Integer;
begin
  { U || V || Z, least significant first: Z, then V, then U. }
  Message[0] := Z;
  for Index := 0 to 31 do
  begin
    Message[1 + Index] := V[Index];
    Message[33 + Index] := U[Index];
  end;
  SmpCmac(X, @Message[0], SizeOf(Message), Confirm);
end;

procedure SmpF5(W: PByte; constref FirstNonce, SecondNonce: TSmpBlock; FirstAddress, SecondAddress: PByte;
  out MacKey, LongTermKey: TSmpBlock);
const
  { 6C88 8391 AAF5 A538 6037 0BDB 5A60 83BE, least significant first. }
  Salt: TSmpBlock = ($BE, $83, $60, $5A, $DB, $0B, $37, $60, $38, $A5, $F5, $AA, $91, $83, $88, $6C);
var
  Key: TSmpBlock;
  Message: array[0..52] of Byte;
  Index: Integer;
begin
  SmpCmac(Salt, W, 32, Key);
  { Counter || "btle" || N1 || N2 || A1 || A2 || Length (256),
    least significant first. }
  Message[0] := $00;
  Message[1] := $01;
  for Index := 0 to 6 do
  begin
    Message[2 + Index] := SecondAddress[Index];
    Message[9 + Index] := FirstAddress[Index];
  end;
  for Index := 0 to 15 do
  begin
    Message[16 + Index] := SecondNonce[Index];
    Message[32 + Index] := FirstNonce[Index];
  end;
  Message[48] := $65;
  Message[49] := $6C;
  Message[50] := $74;
  Message[51] := $62;
  Message[52] := 0;
  SmpCmac(Key, @Message[0], SizeOf(Message), MacKey);
  Message[52] := 1;
  SmpCmac(Key, @Message[0], SizeOf(Message), LongTermKey);
  ZeroMemory(@Key, SizeOf(Key));
end;

procedure SmpF6(constref MacKey, FirstNonce, SecondNonce, R: TSmpBlock; IoCapability: PByte;
  FirstAddress, SecondAddress: PByte; out Check: TSmpBlock);
var
  Message: array[0..64] of Byte;
  Index: Integer;
begin
  { N1 || N2 || R || IOcap || A1 || A2, least significant first. }
  for Index := 0 to 6 do
  begin
    Message[Index] := SecondAddress[Index];
    Message[7 + Index] := FirstAddress[Index];
  end;
  for Index := 0 to 2 do
    Message[14 + Index] := IoCapability[Index];
  for Index := 0 to 15 do
  begin
    Message[17 + Index] := R[Index];
    Message[33 + Index] := SecondNonce[Index];
    Message[49 + Index] := FirstNonce[Index];
  end;
  SmpCmac(MacKey, @Message[0], SizeOf(Message), Check);
end;

function SmpG2(U, V: PByte; constref X, Y: TSmpBlock): LongWord;
var
  Message: array[0..79] of Byte;
  Mac: TSmpBlock;
  Index: Integer;
begin
  { U || V || Y, least significant first. }
  for Index := 0 to 15 do
    Message[Index] := Y[Index];
  for Index := 0 to 31 do
  begin
    Message[16 + Index] := V[Index];
    Message[48 + Index] := U[Index];
  end;
  SmpCmac(X, @Message[0], SizeOf(Message), Mac);
  Result := (Mac[0] or (LongWord(Mac[1]) shl 8) or (LongWord(Mac[2]) shl 16) or (LongWord(Mac[3]) shl 24))
    mod 1000000;
end;

procedure SmpAh(constref IdentityKey: TSmpBlock; Random: PByte; Hash: PByte);
var
  Padded, Output: TSmpBlock;
begin
  ZeroMemory(@Padded, SizeOf(Padded));
  Padded[0] := Random[0];
  Padded[1] := Random[1];
  Padded[2] := Random[2];
  SmpEncrypt(IdentityKey, Padded, Output);
  Hash[0] := Output[0];
  Hash[1] := Output[1];
  Hash[2] := Output[2];
end;

function ResolvesPrivateAddress(constref IdentityKey: TSmpBlock; Address: PByte): Boolean;
var
  Hash: array[0..2] of Byte;
begin
  { A resolvable private address: the two top bits of the random part
    (its most significant octet, the last on the air) are 01. }
  if (Address[5] and $C0) <> $40 then
    Exit(False);
  SmpAh(IdentityKey, Address + 3, @Hash[0]);
  Result := (Hash[0] = Address[0]) and (Hash[1] = Address[1]) and (Hash[2] = Address[2]);
end;

end.
