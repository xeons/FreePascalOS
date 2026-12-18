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
  BIP, the broadcast/multicast integrity protocol (802.11-2020 12.5.4):
  group-addressed robust management frames (deauthentication,
  disassociation, robust action frames) carry a management MIC element
  (MME, the last element: key ID, IPN, MIC) made with the IGTK (key IDs
  4 and 5); with beacon protection, beacons carry one made with the
  BIGTK (key IDs 6 and 7). The four ciphers: BIP-CMAC-128 (8-byte MIC),
  BIP-CMAC-256, BIP-GMAC-128 and BIP-GMAC-256 (16-byte MICs).

  The MIC covers the AAD - the frame control field with Retry, Power
  Management and More Data cleared, then addresses 1, 2 and 3 - and the
  frame body with the MME's MIC field zeroed; a beacon's Timestamp field
  is zeroed too (it changes after the MIC is made). GMAC's nonce is
  address 2 then the IPN, most significant byte first.

  For drivers whose hardware does not do it (no
  CapabilityManagementProtectionInHardware, CapabilityBeaconProtectionInHardware),
  the 802.11 layer verifies received frames here (the IPN must grow:
  replays are refused) and signs those it sends (the access point's
  broadcast deauthentications, protected beacons). Pure; checked by the
  host test against IEEE 802.11 Annex J vectors (from hostapd's
  wlantest test_vectors.c, BSD).
}
unit Wireless.ManagementProtection;

{$mode objfpc}
{$pointermath on}

interface

uses
  Cryptography.Aes,
  Wireless.Aes;

const
  BipCmac128 = 6;
  BipGmac128 = 11;
  BipGmac256 = 12;
  BipCmac256 = 13;

  { Key IDs: IGTK 4 and 5, BIGTK 6 and 7. }
  FirstManagementKeyIndex = 4;
  ManagementKeySlots = 4;

  ManagementMicElement = 76;

type
  TBipResult = (BipValid, BipNoElement, BipUnknownKey, BipReplay, BipBadMic);

  TGroupManagementKey = record
    Installed: Boolean;
    Cipher: LongWord;
    KeyIndex: Integer;
    Schedule: TAesKeySchedule;
    { The last IPN taken (received), or the last one sent. }
    PacketNumber: QWord;
  end;

  { Slots for key IDs 4 to 7. }
  TManagementKeys = record
    Keys: array[0..ManagementKeySlots - 1] of TGroupManagementKey;
  end;

{ The MIC's length (8 or 16), 0 for an unknown cipher. }
function BipMicLength(Cipher: LongWord): Integer;
{ The key's length (16 or 32), 0 for an unknown cipher. }
function BipKeyLength(Cipher: LongWord): Integer;

procedure ClearManagementKeys(out Keys: TManagementKeys);
{ Installs key ID KeyIndex (4 to 7) with its cipher and the IPN it
  starts after (6 bytes, least significant first; nil for 0). }
function InstallManagementKey(var Keys: TManagementKeys; KeyIndex: Integer; Cipher: LongWord; Key: PByte;
  KeyLength: Integer; PacketNumber: PByte): Boolean;
function ManagementKeyInstalled(constref Keys: TManagementKeys; FirstIndex: Integer): Boolean;

{ The MIC of a whole frame (header, body, MME at the end with its MIC
  field as it is: zeroed here). Mic gets BipMicLength bytes. }
function ComputeBipMic(constref Key: TGroupManagementKey; Frame: PByte; Length: Integer; Mic: PByte): Boolean;
{ The key ID and IPN of the MME ending the frame; False if there is
  none (of a length one of the ciphers makes). }
function FindManagementMic(Frame: PByte; Length: Integer; out KeyIndex: Integer; out PacketNumber: QWord;
  out ElementLength: Integer): Boolean;
{ Checks a received group-addressed management frame (FirstKeyIndex 4:
  the IGTKs) or a beacon (6: the BIGTKs) against the keys; on success
  the key's IPN moves on. }
function VerifyBip(var Keys: TManagementKeys; FirstKeyIndex: Integer; Frame: PByte; Length: Integer): TBipResult;
{ Appends the MME with the next IPN of key KeyIndex; the new length, or
  0 when it does not fit in Capacity or the key is missing. }
function SignBip(var Keys: TManagementKeys; KeyIndex: Integer; Frame: PByte; Length, Capacity: Integer): Integer;

implementation

uses
  Runtime.Memory;

const
  MaximumProtectedFrame = 2400;

function BipMicLength(Cipher: LongWord): Integer;
begin
  case Cipher of
    BipCmac128: Result := 8;
    BipCmac256, BipGmac128, BipGmac256: Result := 16;
  else
    Result := 0;
  end;
end;

function BipKeyLength(Cipher: LongWord): Integer;
begin
  case Cipher of
    BipCmac128, BipGmac128: Result := 16;
    BipCmac256, BipGmac256: Result := 32;
  else
    Result := 0;
  end;
end;

procedure ClearManagementKeys(out Keys: TManagementKeys);
begin
  WipeBytes(@Keys, SizeOf(Keys));
end;

function SlotOf(KeyIndex: Integer): Integer; inline;
begin
  Result := KeyIndex - FirstManagementKeyIndex;
end;

function InstallManagementKey(var Keys: TManagementKeys; KeyIndex: Integer; Cipher: LongWord; Key: PByte;
  KeyLength: Integer; PacketNumber: PByte): Boolean;
var
  Slot, Index: Integer;
  Number: QWord;
begin
  Result := False;
  Slot := SlotOf(KeyIndex);
  if (Slot < 0) or (Slot >= ManagementKeySlots) or (BipKeyLength(Cipher) = 0) or
    (KeyLength <> BipKeyLength(Cipher)) then
    Exit;
  WipeBytes(@Keys.Keys[Slot], SizeOf(TGroupManagementKey));
  if not ExpandAesKey(Key, KeyLength, Keys.Keys[Slot].Schedule) then
    Exit;
  Number := 0;
  if PacketNumber <> nil then
    for Index := 5 downto 0 do
      Number := (Number shl 8) or PacketNumber[Index];
  Keys.Keys[Slot].Cipher := Cipher;
  Keys.Keys[Slot].KeyIndex := KeyIndex;
  Keys.Keys[Slot].PacketNumber := Number;
  Keys.Keys[Slot].Installed := True;
  Result := True;
end;

function ManagementKeyInstalled(constref Keys: TManagementKeys; FirstIndex: Integer): Boolean;
var
  Slot: Integer;
begin
  Slot := SlotOf(FirstIndex);
  Result := (Slot >= 0) and (Slot + 1 < ManagementKeySlots) and
    (Keys.Keys[Slot].Installed or Keys.Keys[Slot + 1].Installed);
end;

function IsBeacon(Frame: PByte): Boolean; inline;
begin
  { Management type, beacon subtype. }
  Result := (Frame[0] and $FC) = $80;
end;

function ComputeBipMic(constref Key: TGroupManagementKey; Frame: PByte; Length: Integer; Mic: PByte): Boolean;
var
  Buffer: array[0..MaximumProtectedFrame - 1] of Byte;
  MicLength, BodyLength: Integer;
  Output: array[0..15] of Byte;
  Nonce: array[0..11] of Byte;
  Index: Integer;
begin
  Result := False;
  MicLength := BipMicLength(Key.Cipher);
  if not Key.Installed or (MicLength = 0) or (Length < 24 + 2 + 8 + MicLength) or
    (Length - 4 > MaximumProtectedFrame) then
    Exit;
  BodyLength := Length - 24;
  { AAD: FC (Retry, Power Management, More Data cleared), A1, A2, A3. }
  Buffer[0] := Frame[0];
  Buffer[1] := Frame[1] and not ($08 or $10 or $20);
  CopyMemory(@Buffer[2], @Frame[4], 18);
  CopyMemory(@Buffer[20], @Frame[24], BodyLength);
  FillMemory(@Buffer[20 + BodyLength - MicLength], MicLength, 0);
  if IsBeacon(Frame) and (BodyLength >= 8) then
    FillMemory(@Buffer[20], 8, 0);
  case Key.Cipher of
    BipCmac128, BipCmac256:
      ComputeCmac(Key.Schedule, @Buffer[0], 20 + BodyLength, @Output[0]);
  else
    begin
      { Nonce: A2, then the IPN of the MME most significant first. }
      CopyMemory(@Nonce[0], @Frame[10], 6);
      for Index := 0 to 5 do
        Nonce[6 + Index] := Frame[Length - MicLength - 1 - Index];
      ComputeGmac(Key.Schedule, @Nonce[0], @Buffer[0], 20 + BodyLength, @Output[0]);
    end;
  end;
  CopyMemory(@Mic^, @Output[0], MicLength);
  WipeBytes(@Output[0], 16);
  Result := True;
end;

function FindManagementMic(Frame: PByte; Length: Integer; out KeyIndex: Integer; out PacketNumber: QWord;
  out ElementLength: Integer): Boolean;
var
  Start, Index, Candidate: Integer;
begin
  Result := False;
  KeyIndex := 0;
  PacketNumber := 0;
  { 16 (8-byte MIC) or 24 (16-byte MIC) after the identifier and length. }
  for Candidate := 0 to 1 do
  begin
    ElementLength := 16 + 8 * Candidate;
    Start := Length - 2 - ElementLength;
    if Start < 24 then
      Continue;
    if (Frame[Start] = ManagementMicElement) and (Frame[Start + 1] = ElementLength) then
    begin
      KeyIndex := Frame[Start + 2] or (Frame[Start + 3] shl 8);
      for Index := 5 downto 0 do
        PacketNumber := (PacketNumber shl 8) or Frame[Start + 4 + Index];
      Exit(True);
    end;
  end;
  ElementLength := 0;
end;

function VerifyBip(var Keys: TManagementKeys; FirstKeyIndex: Integer; Frame: PByte; Length: Integer): TBipResult;
var
  KeyIndex, ElementLength, Slot: Integer;
  PacketNumber: QWord;
  Expected: array[0..15] of Byte;
  MicLength: Integer;
begin
  if not FindManagementMic(Frame, Length, KeyIndex, PacketNumber, ElementLength) then
    Exit(BipNoElement);
  Slot := SlotOf(KeyIndex);
  if ((KeyIndex <> FirstKeyIndex) and (KeyIndex <> FirstKeyIndex + 1)) or (Slot < 0) or
    (Slot >= ManagementKeySlots) or not Keys.Keys[Slot].Installed then
    Exit(BipUnknownKey);
  MicLength := BipMicLength(Keys.Keys[Slot].Cipher);
  if ElementLength <> 8 + MicLength then
    Exit(BipBadMic);
  if PacketNumber <= Keys.Keys[Slot].PacketNumber then
    Exit(BipReplay);
  if not ComputeBipMic(Keys.Keys[Slot], Frame, Length, @Expected[0]) then
    Exit(BipBadMic);
  if not SameBytesConstantTime(@Expected[0], Frame + Length - MicLength, MicLength) then
    Exit(BipBadMic);
  Keys.Keys[Slot].PacketNumber := PacketNumber;
  Result := BipValid;
end;

function SignBip(var Keys: TManagementKeys; KeyIndex: Integer; Frame: PByte; Length, Capacity: Integer): Integer;
var
  Slot, MicLength, Index: Integer;
  Number: QWord;
begin
  Result := 0;
  Slot := SlotOf(KeyIndex);
  if (Slot < 0) or (Slot >= ManagementKeySlots) or not Keys.Keys[Slot].Installed then
    Exit;
  MicLength := BipMicLength(Keys.Keys[Slot].Cipher);
  if (Length < 24) or (Length + 10 + MicLength > Capacity) then
    Exit;
  Inc(Keys.Keys[Slot].PacketNumber);
  Number := Keys.Keys[Slot].PacketNumber;
  Frame[Length] := ManagementMicElement;
  Frame[Length + 1] := 8 + MicLength;
  Frame[Length + 2] := KeyIndex and $FF;
  Frame[Length + 3] := 0;
  for Index := 0 to 5 do
  begin
    Frame[Length + 4 + Index] := Byte(Number);
    Number := Number shr 8;
  end;
  FillMemory(@Frame[Length + 10], MicLength, 0);
  if not ComputeBipMic(Keys.Keys[Slot], Frame, Length + 10 + MicLength, Frame + Length + 10) then
    Exit;
  Result := Length + 10 + MicLength;
end;

end.
