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
  AES-CMAC (RFC 4493; NIST SP 800-38B): a message authentication code
  from AES-128 or AES-256. WPA3's SAE and WPA2's PSK-SHA256 key
  management check EAPOL-Key frames with AES-128-CMAC (802.11-2020
  12.7.3), and BIP-CMAC protects management frames with it.
}
unit Crypto.AesCmac;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

{ The 16-byte CMAC of Count bytes at Data under a 16 or 32 byte Key.
  False for a bad key length. }
function ComputeAesCmac(Key: PByte; KeyLength: Integer; Data: PByte; Count: QWord; Mac: PByte): Boolean;

implementation

uses
  Crypto.Aes;

procedure DoubleBlock(var Block: TAesBlock);
var
  Index: Integer;
  Carry: Byte;
begin
  Carry := Block[0] shr 7;
  for Index := 0 to 14 do
    Block[Index] := Byte((Block[Index] shl 1) or (Block[Index + 1] shr 7));
  Block[15] := Byte(Block[15] shl 1);
  if Carry <> 0 then
    Block[15] := Block[15] xor $87;
end;

function ComputeAesCmac(Key: PByte; KeyLength: Integer; Data: PByte; Count: QWord; Mac: PByte): Boolean;
var
  Expanded: TAesKey;
  First, Second, State, Last: TAesBlock;
  BlockCount, Index, Position, Length: Int64;
  Complete: Boolean;
begin
  Length := Count;
  Result := ExpandAesKey(Expanded, Key, KeyLength);
  if not Result then
    Exit;
  FillChar(First, SizeOf(First), 0);
  EncryptAesBlock(Expanded, @First[0], @First[0]);
  DoubleBlock(First);
  Second := First;
  DoubleBlock(Second);
  BlockCount := (Length + 15) div 16;
  if BlockCount = 0 then
  begin
    BlockCount := 1;
    Complete := False;
  end
  else
    Complete := Length mod 16 = 0;
  FillChar(State, SizeOf(State), 0);
  for Index := 0 to BlockCount - 2 do
  begin
    for Position := 0 to 15 do
      State[Position] := State[Position] xor Data[Index * 16 + Position];
    EncryptAesBlock(Expanded, @State[0], @State[0]);
  end;
  FillChar(Last, SizeOf(Last), 0);
  for Position := 0 to Length - (BlockCount - 1) * 16 - 1 do
    Last[Position] := Data[(BlockCount - 1) * 16 + Position];
  if Complete then
    for Position := 0 to 15 do
      Last[Position] := Last[Position] xor First[Position]
  else
  begin
    Last[Length - (BlockCount - 1) * 16] := $80;
    for Position := 0 to 15 do
      Last[Position] := Last[Position] xor Second[Position];
  end;
  for Position := 0 to 15 do
    State[Position] := State[Position] xor Last[Position];
  EncryptAesBlock(Expanded, @State[0], Mac);
  WipeAesKey(Expanded);
end;

end.
