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
  AES key wrap (RFC 3394; NIST SP 800-38F's KW): a key wrapped in
  another, 64 bits at a time over six rounds, with an integrity check
  value. The 4-way handshake sends the group keys wrapped in the
  key-encryption key this way (802.11-2020 12.7.2, key descriptor
  versions 2 and 3, and the AKMs that use AES-CMAC or HMAC-SHA256/384).
}
unit Crypto.AesKeyWrap;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

{ Wraps PlainLength bytes (a multiple of 8, at least 16) of Plain into
  PlainLength + 8 bytes of Wrapped. False for a bad length or key. }
function WrapAesKey(Key: PByte; KeyLength: Integer; Plain: PByte; PlainLength: Integer; Wrapped: PByte): Boolean;
{ Unwraps WrappedLength bytes into WrappedLength - 8 of Plain; False if
  the integrity check fails (Plain is then zeroed). }
function UnwrapAesKey(Key: PByte; KeyLength: Integer; Wrapped: PByte; WrappedLength: Integer; Plain: PByte): Boolean;

implementation

uses
  Crypto.Aes;

const
  DefaultValue: array[0..7] of Byte = ($A6, $A6, $A6, $A6, $A6, $A6, $A6, $A6);

function WrapAesKey(Key: PByte; KeyLength: Integer; Plain: PByte; PlainLength: Integer; Wrapped: PByte): Boolean;
var
  Expanded: TAesKey;
  Block: TAesBlock;
  Count, Round, Index, Byte: Integer;
  Step: QWord;
begin
  Result := False;
  if (PlainLength < 16) or (PlainLength mod 8 <> 0) or not ExpandAesKey(Expanded, Key, KeyLength) then
    Exit;
  Count := PlainLength div 8;
  Move(DefaultValue[0], Wrapped^, 8);
  Move(Plain^, Wrapped[8], PlainLength);
  for Round := 0 to 5 do
    for Index := 1 to Count do
    begin
      Move(Wrapped^, Block[0], 8);
      Move(Wrapped[8 * Index], Block[8], 8);
      EncryptAesBlock(Expanded, @Block[0], @Block[0]);
      Step := QWord(Count) * Round + Index;
      for Byte := 0 to 7 do
        Block[7 - Byte] := Block[7 - Byte] xor ((Step shr (8 * Byte)) and $FF);
      Move(Block[0], Wrapped^, 8);
      Move(Block[8], Wrapped[8 * Index], 8);
    end;
  WipeAesKey(Expanded);
  Result := True;
end;

function UnwrapAesKey(Key: PByte; KeyLength: Integer; Wrapped: PByte; WrappedLength: Integer; Plain: PByte): Boolean;
var
  Expanded: TAesKey;
  Block: TAesBlock;
  Check: array[0..7] of Byte;
  Count, Round, Index, Byte: Integer;
  Step: QWord;
  Difference: Integer;
begin
  Result := False;
  if (WrappedLength < 24) or (WrappedLength mod 8 <> 0) or not ExpandAesKey(Expanded, Key, KeyLength) then
    Exit;
  Count := WrappedLength div 8 - 1;
  Move(Wrapped^, Check[0], 8);
  Move(Wrapped[8], Plain^, WrappedLength - 8);
  for Round := 5 downto 0 do
    for Index := Count downto 1 do
    begin
      Step := QWord(Count) * Round + Index;
      Move(Check[0], Block[0], 8);
      for Byte := 0 to 7 do
        Block[7 - Byte] := Block[7 - Byte] xor ((Step shr (8 * Byte)) and $FF);
      Move(Plain[8 * (Index - 1)], Block[8], 8);
      DecryptAesBlock(Expanded, @Block[0], @Block[0]);
      Move(Block[0], Check[0], 8);
      Move(Block[8], Plain[8 * (Index - 1)], 8);
    end;
  WipeAesKey(Expanded);
  Difference := 0;
  for Byte := 0 to 7 do
    Difference := Difference or (Check[Byte] xor DefaultValue[Byte]);
  Result := Difference = 0;
  if not Result then
    FillChar(Plain^, WrappedLength - 8, 0);
end;

end.
