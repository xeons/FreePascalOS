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
  The kernel's own frame protection on the host: constant-time AES
  (FIPS 197 C.1, C.3), AES-CMAC (RFC 4493), BIP-CMAC-128/256 and
  BIP-GMAC-128/256 (IEEE 802.11 Annex J's broadcast deauthentication, as
  hostapd's wlantest test_vectors.c gives them; the CMAC ones also
  computed independently), a protected beacon (Timestamp masked),
  replayed and forged MMEs, and the packet number replay counters.
}
unit WirelessTest.Protection;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

procedure TestFrameProtection;

implementation

uses
  SysUtils,
  TestChecks,
  Cryptography.Aes,
  Wireless.Aes,
  Wireless.Replay,
  Wireless.ManagementProtection,
  Wpa.Bip;

const
  DeauthenticationFrame = 'c0000000ffffffffffff02000000000002000000000009000200';
  BipKey128 = '4ea9543e09cf2b1eca66ffc58bdecbcf';
  BipKey256 = '4ea9543e09cf2b1eca66ffc58bdecbcf000102030405060708090a0b0c0d0e0f';

procedure TestAes;
var
  Key, Plain: TByteArray;
  Schedule: TAesKeySchedule;
  Output: array[0..15] of Byte;
  Message: TByteArray;
begin
  Key := HexToBytes('000102030405060708090a0b0c0d0e0f');
  Plain := HexToBytes('00112233445566778899aabbccddeeff');
  Check(ExpandAesKey(@Key[0], 16, Schedule), 'AES-128 key expansion');
  EncryptAesBlock(Schedule, @Plain[0], @Output[0]);
  CheckBytes(@Output[0], 16, '69c4e0d86a7b0430d8cdb78070b4c55a', 'constant-time AES-128, FIPS 197 C.1');
  Key := HexToBytes('000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f');
  Check(ExpandAesKey(@Key[0], 32, Schedule), 'AES-256 key expansion');
  EncryptAesBlock(Schedule, @Plain[0], @Output[0]);
  CheckBytes(@Output[0], 16, '8ea2b7ca516745bfeafc49904b496089', 'constant-time AES-256, FIPS 197 C.3');
  Key := HexToBytes('2b7e151628aed2a6abf7158809cf4f3c');
  ExpandAesKey(@Key[0], 16, Schedule);
  ComputeCmac(Schedule, nil, 0, @Output[0]);
  CheckBytes(@Output[0], 16, 'bb1d6929e95937287fa37d129b756746', 'kernel AES-CMAC, RFC 4493 empty');
  Message := HexToBytes('6bc1bee22e409f96e93d7e117393172aae2d8a571e03ac9c9eb76fac45af8e5130c81c46a35ce411');
  ComputeCmac(Schedule, @Message[0], 40, @Output[0]);
  CheckBytes(@Output[0], 16, 'dfa66747de9ae63030ca32611497c827', 'kernel AES-CMAC, RFC 4493 40 bytes');
end;

function SignedDeauthentication(Cipher: LongWord; const KeyHex: string; out Keys: TManagementKeys;
  out Frame: TByteArray): Integer;
var
  Key, Plain: TByteArray;
  Ipn: array[0..5] of Byte;
begin
  Key := HexToBytes(KeyHex);
  Plain := HexToBytes(DeauthenticationFrame);
  ClearManagementKeys(Keys);
  { SignBip takes the next IPN: start at 3 for the vectors' IPN 4. }
  FillChar(Ipn, SizeOf(Ipn), 0);
  Ipn[0] := 3;
  InstallManagementKey(Keys, 4, Cipher, @Key[0], Length(Key), @Ipn[0]);
  SetLength(Frame, 128);
  Move(Plain[0], Frame[0], Length(Plain));
  Result := SignBip(Keys, 4, @Frame[0], Length(Plain), Length(Frame));
end;

procedure TestBipVector(Cipher: LongWord; const Name, KeyHex, Expected: string);
var
  Keys, Receiver: TManagementKeys;
  Frame: TByteArray;
  FrameLength: Integer;
  Key: TByteArray;
  UserFrame: TByteArray;
  UserLength, KeyIndex: Integer;
  Ipn: QWord;
begin
  FrameLength := SignedDeauthentication(Cipher, KeyHex, Keys, Frame);
  CheckBytes(@Frame[0], FrameLength, Expected, Name + ' signs the broadcast deauthentication');
  Key := HexToBytes(KeyHex);
  ClearManagementKeys(Receiver);
  InstallManagementKey(Receiver, 4, Cipher, @Key[0], Length(Key), nil);
  Check(VerifyBip(Receiver, 4, @Frame[0], FrameLength) = BipValid, Name + ' verifies it');
  Check(VerifyBip(Receiver, 4, @Frame[0], FrameLength) = BipReplay, Name + ' refuses it replayed (same IPN)');
  ClearManagementKeys(Receiver);
  InstallManagementKey(Receiver, 4, Cipher, @Key[0], Length(Key), nil);
  Frame[25] := Frame[25] xor 1;
  Check(VerifyBip(Receiver, 4, @Frame[0], FrameLength) = BipBadMic, Name + ' refuses a changed reason code');
  Frame[25] := Frame[25] xor 1;
  Check(VerifyBip(Receiver, 4, @Frame[0], FrameLength - 2) = BipNoElement, Name + ' finds no MME in a cut frame');
  UserFrame := HexToBytes(DeauthenticationFrame);
  SetLength(UserFrame, 128);
  UserLength := SignManagementFrame(Cipher, @Key[0], 4, 4, @UserFrame[0], 26);
  CheckBytes(@UserFrame[0], UserLength, Expected, Name + ': libwireless''s Wpa.Bip signs it the same');
  Check(CheckManagementFrame(Cipher, @Key[0], @UserFrame[0], UserLength, KeyIndex, Ipn) and (KeyIndex = 4) and (Ipn = 4),
    Name + ': and checks it');
end;

procedure TestBip;
var
  Keys: TManagementKeys;
  Beacon: TByteArray;
  Frame: array[0..127] of Byte;
  Key: TByteArray;
  Length_: Integer;
  Receiver: TManagementKeys;
  Ipn: array[0..5] of Byte;
begin
  TestBipVector(BipCmac128, 'BIP-CMAC-128', BipKey128, DeauthenticationFrame + '4c1004000400000000004' +
    '8dfbfa7b8278872');
  TestBipVector(BipCmac256, 'BIP-CMAC-256', BipKey256, DeauthenticationFrame + '4c180400040000000000' +
    '4b6fe836c8a3ad6a8abd7f61a63a11d2');
  TestBipVector(BipGmac128, 'BIP-GMAC-128 (802.11ac M.9.1)', BipKey128, DeauthenticationFrame +
    '4c1804000400000000003ed862fb0f3338dd3386c897e2ed053d');
  TestBipVector(BipGmac256, 'BIP-GMAC-256 (802.11ac M.9.1)', BipKey256, DeauthenticationFrame +
    '4c18040004000000000023be59dcc7022ee383627ebb1017ddfc');
  { A beacon with the BIGTK (key ID 6): the Timestamp does not count. }
  Key := HexToBytes(BipKey128);
  ClearManagementKeys(Keys);
  FillChar(Ipn, SizeOf(Ipn), 0);
  Ipn[0] := 8;
  InstallManagementKey(Keys, 6, BipCmac128, @Key[0], 16, @Ipn[0]);
  Beacon := HexToBytes('80000000ffffffffffff020000000010020000000010a0001122334455667788640011040004686f6d65');
  Move(Beacon[0], Frame[0], System.Length(Beacon));
  Length_ := SignBip(Keys, 6, @Frame[0], System.Length(Beacon), SizeOf(Frame));
  CheckBytes(@Frame[0], Length_, '80000000ffffffffffff020000000010020000000010a0001122334455667788640011040004686f6d65' +
    '4c10060009000000000084ce1aaeb6175404', 'a beacon protected with BIP-CMAC-128 (key ID 6, Timestamp masked)');
  ClearManagementKeys(Receiver);
  InstallManagementKey(Receiver, 6, BipCmac128, @Key[0], 16, nil);
  Frame[24] := $99;
  Check(VerifyBip(Receiver, 6, @Frame[0], Length_) = BipValid, 'a later Timestamp does not break the beacon''s MIC');
  Frame[38] := Ord('x');
  Check(VerifyBip(Receiver, 6, @Frame[0], Length_) = BipReplay, 'the same beacon again is a replay');
  ClearManagementKeys(Receiver);
  InstallManagementKey(Receiver, 6, BipCmac128, @Key[0], 16, nil);
  Check(VerifyBip(Receiver, 6, @Frame[0], Length_) = BipBadMic, 'a beacon whose SSID was changed fails');
  ClearManagementKeys(Receiver);
  InstallManagementKey(Receiver, 4, BipCmac128, @Key[0], 16, nil);
  InstallManagementKey(Receiver, 6, BipCmac128, @Key[0], 16, nil);
  Check(VerifyBip(Receiver, 4, @Frame[0], Length_) = BipUnknownKey, 'a beacon''s key ID is no IGTK''s');
end;

procedure TestReplay;
var
  Counters: TReplayCounters;
  Groups: TGroupReplayCounters;
  Header: array[0..7] of Byte = ($05, $00, $00, $60, $00, $00, $00, $00);
  Number: QWord;
  KeyIndex: Integer;
  Sequence: array[0..5] of Byte = ($10, $00, $00, $00, $00, $00);
begin
  Check(SecurityHeaderPacketNumber(@Header[0], Number, KeyIndex) and (Number = 5) and (KeyIndex = 1),
    'the CCMP header gives PN 5, key 1');
  Header[4] := 1;
  Header[7] := 2;
  SecurityHeaderPacketNumber(@Header[0], Number, KeyIndex);
  Check(Number = QWord($020000010005), 'the PN''s high bytes come from PN2-PN5');
  Header[3] := $40;
  Check(not SecurityHeaderPacketNumber(@Header[0], Number, KeyIndex), 'no Extended IV: not CCMP');
  ResetReplayCounters(Counters);
  Check(AcceptPacketNumber(Counters, 0, 1), 'TID 0: PN 1 taken');
  Check(AcceptPacketNumber(Counters, 0, 2), 'TID 0: PN 2 taken');
  Check(not AcceptPacketNumber(Counters, 0, 2), 'TID 0: PN 2 again is a replay');
  Check(not AcceptPacketNumber(Counters, 0, 1), 'TID 0: an older PN is a replay');
  Check(AcceptPacketNumber(Counters, 5, 1), 'TID 5 counts on its own');
  Check(AcceptPacketNumber(Counters, ReplayCounterManagement, 1), 'management frames count on their own');
  ResetGroupReplayCounters(Groups);
  SetGroupReplayCounter(Groups, 1, @Sequence[0]);
  Check(not AcceptGroupPacketNumber(Groups, 1, 0, $10), 'group key 1: the RSC itself was sent before');
  Check(AcceptGroupPacketNumber(Groups, 1, 0, $11), 'group key 1: the next PN is taken');
  Check(not AcceptGroupPacketNumber(Groups, 1, 0, $11), 'group key 1: replayed');
  { mac80211 keeps a group key's rx_pn per security_idx too: a frame of
    another TID with a lower PN (sent earlier, held in another access
    category) is not a replay. }
  Check(AcceptGroupPacketNumber(Groups, 1, 6, $11), 'group key 1, TID 6: its own counter');
  Check(not AcceptGroupPacketNumber(Groups, 1, 6, $10), 'group key 1, TID 6: not below the RSC');
  FillChar(Sequence, SizeOf(Sequence), 0);
  SetGroupReplayCounter(Groups, 2, @Sequence[0]);
  Check(not AcceptGroupPacketNumber(Groups, 2, 0, 0), 'group key 2 with RSC 0: PN 0 is not above it');
  Check(AcceptGroupPacketNumber(Groups, 2, 0, 1), 'group key 2 with RSC 0: PN 1 is');
  ResetReplayCounters(Counters);
  Check(not AcceptPacketNumber(Counters, 3, 0), 'a new pairwise key: PN 0 is never taken (mac80211''s rx_pn 0)');
end;

procedure TestFrameProtection;
begin
  TestAes;
  TestBip;
  TestReplay;
end;

end.
