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
  PBKDF2 (RFC 8018 5.2) with HMAC of any digest: a key stretched from a
  password and a salt by Iterations rounds. WPA2-Personal makes its
  pairwise master key with it (PBKDF2-HMAC-SHA1, the SSID as the salt,
  4096 rounds, 32 bytes: 802.11-2020 J.4).
}
unit Crypto.Pbkdf2;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  Crypto.Digests;

procedure DerivePbkdf2(Algorithm: TDigestAlgorithm; Password: PByte; PasswordLength: QWord; Salt: PByte;
  SaltLength: QWord; Iterations: LongWord; Output: PByte; OutputLength: QWord);

implementation

uses
  Crypto.Hmac;

procedure DerivePbkdf2(Algorithm: TDigestAlgorithm; Password: PByte; PasswordLength: QWord; Salt: PByte;
  SaltLength: QWord; Iterations: LongWord; Output: PByte; OutputLength: QWord);
var
  Size: Integer;
  BlockNumber: LongWord;
  Counter: array[0..3] of Byte;
  Context: THmacContext;
  Previous, Sum: TDigestOutput;
  Round: LongWord;
  Index: Integer;
  Count: QWord;
begin
  Size := DigestSize(Algorithm);
  BlockNumber := 1;
  while OutputLength > 0 do
  begin
    Counter[0] := BlockNumber shr 24;
    Counter[1] := (BlockNumber shr 16) and $FF;
    Counter[2] := (BlockNumber shr 8) and $FF;
    Counter[3] := BlockNumber and $FF;
    BeginHmac(Context, Algorithm, Password, PasswordLength);
    UpdateHmac(Context, Salt, SaltLength);
    UpdateHmac(Context, @Counter[0], 4);
    FinishHmac(Context, Previous);
    Sum := Previous;
    for Round := 2 to Iterations do
    begin
      ComputeHmac(Algorithm, Password, PasswordLength, @Previous[0], Size, Previous);
      for Index := 0 to Size - 1 do
        Sum[Index] := Sum[Index] xor Previous[Index];
    end;
    Count := Size;
    if Count > OutputLength then
      Count := OutputLength;
    Move(Sum[0], Output^, Count);
    Inc(Output, Count);
    Dec(OutputLength, Count);
    Inc(BlockNumber);
  end;
  FillChar(Previous, SizeOf(Previous), 0);
  FillChar(Sum, SizeOf(Sum), 0);
end;

end.
