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
  BIP (802.11-2020 12.5.4) in user mode, over libcryptography's AES-CMAC
  and AES-GCM: signing group-addressed management frames and beacons
  with an IGTK or BIGTK (an MME appended: key ID, IPN, MIC), and
  checking them. The kernel has its own (Wireless.ManagementProtection)
  for received frames; this is for programs that play an access point
  (wifisim) and the host test that compares the two.
}
unit Wpa.Bip;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

{ The MME's MIC length for a group management cipher (8 or 16, 0 for an
  unknown one). }
function BipMicBytes(Cipher: LongWord): Integer;
{ Appends an MME (key ID KeyIndex, packet number Ipn) to the frame of
  Length bytes and fills its MIC; returns the new length (0 if the
  cipher is unknown). Frame must have room for 26 more bytes. }
function SignManagementFrame(Cipher: LongWord; Key: PByte; KeyIndex: Integer; Ipn: QWord; Frame: PByte;
  Length: Integer): Integer;
{ True when the frame ends with an MME whose MIC checks; KeyIndex and
  Ipn are the MME's. }
function CheckManagementFrame(Cipher: LongWord; Key: PByte; Frame: PByte; Length: Integer; out KeyIndex: Integer;
  out Ipn: QWord): Boolean;

implementation

uses
  Crypto.AesCmac,
  Crypto.AesGcm,
  Wpa.Keys;

function BipMicBytes(Cipher: LongWord): Integer;
begin
  case Cipher of
    CipherBipCmac128: Result := 8;
    CipherBipCmac256, CipherBipGmac128, CipherBipGmac256: Result := 16;
  else
    Result := 0;
  end;
end;

{ The MIC of a frame whose MME (at the end) has a zeroed MIC field. }
function ComputeMic(Cipher: LongWord; Key: PByte; Frame: PByte; Length: Integer; Mic: PByte): Boolean;
var
  Buffer: array of Byte;
  MicLength, BodyLength, Index: Integer;
  Output: array[0..15] of Byte;
  Nonce: array[0..11] of Byte;
  GcmKey: TAesGcmKey;
begin
  MicLength := BipMicBytes(Cipher);
  Result := (MicLength > 0) and (Length >= 24 + 10 + MicLength);
  if not Result then
    Exit;
  BodyLength := Length - 24;
  SetLength(Buffer, 20 + BodyLength);
  Buffer[0] := Frame[0];
  Buffer[1] := Frame[1] and not ($08 or $10 or $20);
  Move(Frame[4], Buffer[2], 18);
  Move(Frame[24], Buffer[20], BodyLength);
  FillChar(Buffer[20 + BodyLength - MicLength], MicLength, 0);
  { A beacon's Timestamp is left out (zeroed). }
  if ((Frame[0] and $FC) = $80) and (BodyLength >= 8) then
    FillChar(Buffer[20], 8, 0);
  case Cipher of
    CipherBipCmac128, CipherBipCmac256:
      Result := ComputeAesCmac(Key, ManagementCipherKeyLength(Cipher), @Buffer[0], System.Length(Buffer), @Output[0]);
  else
    begin
      Move(Frame[10], Nonce[0], 6);
      for Index := 0 to 5 do
        Nonce[6 + Index] := Frame[Length - MicLength - 1 - Index];
      Result := PrepareAesGcmKey(GcmKey, Key, ManagementCipherKeyLength(Cipher));
      if Result then
      begin
        SealAesGcm(GcmKey, @Nonce[0], @Buffer[0], System.Length(Buffer), nil, 0, nil, @Output[0]);
        WipeAesGcmKey(GcmKey);
      end;
    end;
  end;
  Move(Output[0], Mic^, MicLength);
end;

function SignManagementFrame(Cipher: LongWord; Key: PByte; KeyIndex: Integer; Ipn: QWord; Frame: PByte;
  Length: Integer): Integer;
var
  MicLength, Index: Integer;
begin
  Result := 0;
  MicLength := BipMicBytes(Cipher);
  if MicLength = 0 then
    Exit;
  Frame[Length] := 76;
  Frame[Length + 1] := 8 + MicLength;
  Frame[Length + 2] := KeyIndex;
  Frame[Length + 3] := 0;
  for Index := 0 to 5 do
    Frame[Length + 4 + Index] := Byte(Ipn shr (8 * Index));
  FillChar(Frame[Length + 10], MicLength, 0);
  if ComputeMic(Cipher, Key, Frame, Length + 10 + MicLength, Frame + Length + 10) then
    Result := Length + 10 + MicLength;
end;

function CheckManagementFrame(Cipher: LongWord; Key: PByte; Frame: PByte; Length: Integer; out KeyIndex: Integer;
  out Ipn: QWord): Boolean;
var
  MicLength, Start, Index: Integer;
  Copy: array of Byte;
  Expected: array[0..15] of Byte;
  Difference: Byte;
begin
  Result := False;
  KeyIndex := 0;
  Ipn := 0;
  MicLength := BipMicBytes(Cipher);
  Start := Length - 10 - MicLength;
  if (MicLength = 0) or (Start < 24) or (Frame[Start] <> 76) or (Frame[Start + 1] <> 8 + MicLength) then
    Exit;
  KeyIndex := Frame[Start + 2] or (Frame[Start + 3] shl 8);
  for Index := 5 downto 0 do
    Ipn := (Ipn shl 8) or Frame[Start + 4 + Index];
  SetLength(Copy, Length);
  Move(Frame^, Copy[0], Length);
  if not ComputeMic(Cipher, Key, @Copy[0], Length, @Expected[0]) then
    Exit;
  Difference := 0;
  for Index := 0 to MicLength - 1 do
    Difference := Difference or (Expected[Index] xor Frame[Length - MicLength + Index]);
  Result := Difference = 0;
end;

end.
