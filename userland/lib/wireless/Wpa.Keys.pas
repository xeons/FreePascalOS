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
  The keys of RSN (802.11-2020 12.7.1): the PMK from a passphrase
  (PBKDF2-HMAC-SHA1, J.4), the two pseudo-random functions - the PRF of
  HMAC-SHA1 (12.7.1.2) and the KDF of HMAC-SHA256/384 (12.7.1.7.2) - the
  pairwise transient key split into KCK, KEK and TK (12.7.1.3), the
  PMKID (12.7.1.3), and the MIC of EAPOL-Key frames by the key
  management in use (HMAC-SHA1-128, AES-128-CMAC, HMAC-SHA256-128).
  Written from the standard; the KDF's bit-length encoding follows
  wpa_supplicant (BSD) where the text is terse.
}
unit Wpa.Keys;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

const
  Akm8021X = 1;
  AkmPsk = 2;
  Akm8021XSha256 = 5;
  Akm8021XSuiteB192 = 12;
  AkmPskSha256 = 6;
  AkmSae = 8;
  AkmOwe = 18;
  AkmSaeExt = 24;

  CipherCcmp128 = 4;
  CipherGcmp128 = 8;
  CipherGcmp256 = 9;
  CipherCcmp256 = 10;
  CipherBipCmac128 = 6;
  CipherBipGmac128 = 11;
  CipherBipGmac256 = 12;
  CipherBipCmac256 = 13;

  PmkBytes = 32;
  NonceBytes = 32;
  MaximumPtkBytes = 96;

type
  TPmk = array[0..PmkBytes - 1] of Byte;
  PPmk = ^TPmk;
  TNonce = array[0..NonceBytes - 1] of Byte;
  TPmkid = array[0..15] of Byte;
  TMacAddress = array[0..5] of Byte;

  TPtk = record
    Kck: array[0..31] of Byte;
    KckLength: Integer;
    Kek: array[0..31] of Byte;
    KekLength: Integer;
    Tk: array[0..31] of Byte;
    TkLength: Integer;
    { The EAPOL-Key MIC's length (16, 24 or 32). }
    MicLength: Integer;
  end;

{ The PMK of a WPA2-Personal passphrase (8-63 characters) and SSID. }
procedure PmkFromPassphrase(const Passphrase: string; Ssid: PByte; SsidLength: Integer; out Pmk: TPmk);
{ PRF-Bits (HMAC-SHA1). }
procedure PrfSha1(Key: PByte; KeyLength: Integer; const LabelText: string; Data: PByte; DataLength: Integer;
  Output: PByte; OutputLength: Integer);
{ KDF-Hash-Bits (HMAC-SHA256 with Sha384 False, HMAC-SHA384 with True):
  OutputBits of output (whole bytes are written). }
procedure KdfSha(Sha384: Boolean; Key: PByte; KeyLength: Integer; const LabelText: string; Data: PByte;
  DataLength: Integer; Output: PByte; OutputBits: Integer);
{ KDF-Hash-Bits with the hash of HashLength bytes (32 SHA-256, 48
  SHA-384, 64 SHA-512). }
procedure KdfHash(HashLength: Integer; Key: PByte; KeyLength: Integer; const LabelText: string; Data: PByte;
  DataLength: Integer; Output: PByte; OutputBits: Integer);
{ The IGTK/BIGTK length of a group management cipher (16 or 32; 0
  unknown). }
function ManagementCipherKeyLength(Cipher: LongWord): Integer;
{ The temporal key's length for a cipher suite (16 or 32; 0 unknown). }
function CipherKeyLength(Cipher: LongWord): Integer;
{ The EAPOL-Key MIC's length for an AKM and its PMK's length: 24 for
  802.1X Suite B 192, 24 or 32 for SAE-EXT-KEY and OWE with a 48 or
  64-byte PMK, else 16. }
function EapolMicLength(Akm: LongWord; PmkLength: Integer): Integer;
{ The PTK of the AKM and pairwise cipher. Aa: the authenticator's address. }
procedure DerivePtk(Akm, Cipher: LongWord; Pmk: PByte; PmkLength: Integer; const Aa, Spa: TMacAddress;
  const ANonce, SNonce: TNonce; out Ptk: TPtk);
{ HMAC-SHA1-128 or HMAC-SHA256-128 of "PMK Name" || AA || SPA by the AKM. }
procedure ComputePmkid(Akm: LongWord; Pmk: PByte; PmkLength: Integer; const Aa, Spa: TMacAddress; out Pmkid: TPmkid);
{ The key descriptor version an AKM's EAPOL-Key frames carry: 2 (SHA1/
  AES key wrap) for PSK, 3 for PSK-SHA256, 0 (AKM-defined) for SAE and
  OWE. }
function KeyDescriptorVersion(Akm: LongWord): Integer;
{ The MIC of an EAPOL frame (with its MIC field zeroed): 16 bytes, or the
  KCK's length for the HMAC-SHA384/512 AKMs. }
procedure ComputeEapolMic(Akm: LongWord; Kck: PByte; KckLength: Integer; Frame: PByte; FrameLength: Integer;
  Mic: PByte);

implementation

uses
  Crypto.Digests,
  Crypto.Hmac,
  Crypto.Pbkdf2,
  Crypto.AesCmac;

procedure PmkFromPassphrase(const Passphrase: string; Ssid: PByte; SsidLength: Integer; out Pmk: TPmk);
begin
  DerivePbkdf2(DigestSha1, PByte(PChar(Passphrase)), Length(Passphrase), Ssid, SsidLength, 4096, @Pmk[0], PmkBytes);
end;

procedure PrfSha1(Key: PByte; KeyLength: Integer; const LabelText: string; Data: PByte; DataLength: Integer;
  Output: PByte; OutputLength: Integer);
var
  Context: THmacContext;
  Digest: TDigestOutput;
  Counter: Byte;
  Zero: Byte;
  Done, Count: Integer;
begin
  Done := 0;
  Counter := 0;
  Zero := 0;
  while Done < OutputLength do
  begin
    BeginHmac(Context, DigestSha1, Key, KeyLength);
    UpdateHmac(Context, PByte(PChar(LabelText)), Length(LabelText));
    UpdateHmac(Context, @Zero, 1);
    UpdateHmac(Context, Data, DataLength);
    UpdateHmac(Context, @Counter, 1);
    FinishHmac(Context, Digest);
    Count := 20;
    if Count > OutputLength - Done then
      Count := OutputLength - Done;
    Move(Digest[0], Output[Done], Count);
    Inc(Done, Count);
    Inc(Counter);
  end;
  FillChar(Digest, SizeOf(Digest), 0);
end;

procedure KdfSha(Sha384: Boolean; Key: PByte; KeyLength: Integer; const LabelText: string; Data: PByte;
  DataLength: Integer; Output: PByte; OutputBits: Integer);
begin
  if Sha384 then
    KdfHash(48, Key, KeyLength, LabelText, Data, DataLength, Output, OutputBits)
  else
    KdfHash(32, Key, KeyLength, LabelText, Data, DataLength, Output, OutputBits);
end;

procedure KdfHash(HashLength: Integer; Key: PByte; KeyLength: Integer; const LabelText: string; Data: PByte;
  DataLength: Integer; Output: PByte; OutputBits: Integer);
var
  Context: THmacContext;
  Digest: TDigestOutput;
  Algorithm: TDigestAlgorithm;
  Size: Integer;
  Counter: Word;
  CounterBytes, LengthBytes: array[0..1] of Byte;
  Done, Count, OutputLength: Integer;
begin
  case HashLength of
    48: Algorithm := DigestSha384;
    64: Algorithm := DigestSha512;
  else
    Algorithm := DigestSha256;
  end;
  Size := DigestSize(Algorithm);
  OutputLength := (OutputBits + 7) div 8;
  LengthBytes[0] := OutputBits and $FF;
  LengthBytes[1] := OutputBits shr 8;
  Counter := 1;
  Done := 0;
  while Done < OutputLength do
  begin
    CounterBytes[0] := Counter and $FF;
    CounterBytes[1] := Counter shr 8;
    BeginHmac(Context, Algorithm, Key, KeyLength);
    UpdateHmac(Context, @CounterBytes[0], 2);
    UpdateHmac(Context, PByte(PChar(LabelText)), Length(LabelText));
    UpdateHmac(Context, Data, DataLength);
    UpdateHmac(Context, @LengthBytes[0], 2);
    FinishHmac(Context, Digest);
    Count := Size;
    if Count > OutputLength - Done then
      Count := OutputLength - Done;
    Move(Digest[0], Output[Done], Count);
    Inc(Done, Count);
    Inc(Counter);
  end;
  { A bit length that is not whole bytes keeps the leftmost bits. }
  if OutputBits mod 8 <> 0 then
    Output[OutputLength - 1] := Output[OutputLength - 1] and Byte($FF shl (8 - OutputBits mod 8));
  FillChar(Digest, SizeOf(Digest), 0);
end;

function CipherKeyLength(Cipher: LongWord): Integer;
begin
  case Cipher of
    CipherCcmp128, CipherGcmp128: Result := 16;
    CipherCcmp256, CipherGcmp256: Result := 32;
  else
    Result := 0;
  end;
end;

function ManagementCipherKeyLength(Cipher: LongWord): Integer;
begin
  case Cipher of
    CipherBipCmac128, CipherBipGmac128: Result := 16;
    CipherBipCmac256, CipherBipGmac256: Result := 32;
  else
    Result := 0;
  end;
end;

function Compare(First, Second: PByte; Count: Integer): Integer;
var
  Index: Integer;
begin
  for Index := 0 to Count - 1 do
    if First[Index] <> Second[Index] then
      Exit(Integer(First[Index]) - Integer(Second[Index]));
  Result := 0;
end;

function EapolMicLength(Akm: LongWord; PmkLength: Integer): Integer;
begin
  Result := 16;
  if Akm = Akm8021XSuiteB192 then
    Result := 24
  else if Akm in [AkmSaeExt, AkmOwe] then
    case PmkLength of
      48: Result := 24;
      64: Result := 32;
    end;
end;

procedure DerivePtk(Akm, Cipher: LongWord; Pmk: PByte; PmkLength: Integer; const Aa, Spa: TMacAddress;
  const ANonce, SNonce: TNonce; out Ptk: TPtk);
var
  Data: array[0..75] of Byte;
  Output: array[0..MaximumPtkBytes - 1] of Byte;
  Total, HashLength: Integer;
begin
  FillChar(Ptk, SizeOf(Ptk), 0);
  if Compare(@Aa[0], @Spa[0], 6) < 0 then
  begin
    Move(Aa[0], Data[0], 6);
    Move(Spa[0], Data[6], 6);
  end
  else
  begin
    Move(Spa[0], Data[0], 6);
    Move(Aa[0], Data[6], 6);
  end;
  if Compare(@ANonce[0], @SNonce[0], NonceBytes) < 0 then
  begin
    Move(ANonce[0], Data[12], NonceBytes);
    Move(SNonce[0], Data[44], NonceBytes);
  end
  else
  begin
    Move(SNonce[0], Data[12], NonceBytes);
    Move(ANonce[0], Data[44], NonceBytes);
  end;
  Ptk.KckLength := 16;
  Ptk.KekLength := 16;
  HashLength := 32;
  Ptk.MicLength := EapolMicLength(Akm, PmkLength);
  if Ptk.MicLength > 16 then
  begin
    Ptk.KckLength := Ptk.MicLength;
    Ptk.KekLength := 32;
    HashLength := 2 * Ptk.MicLength;
  end;
  Ptk.TkLength := CipherKeyLength(Cipher);
  if Ptk.TkLength = 0 then
    Ptk.TkLength := 16;
  Total := Ptk.KckLength + Ptk.KekLength + Ptk.TkLength;
  if Akm in [AkmPsk, Akm8021X] then
    PrfSha1(Pmk, PmkLength, 'Pairwise key expansion', @Data[0], 76, @Output[0], Total)
  else
    KdfHash(HashLength, Pmk, PmkLength, 'Pairwise key expansion', @Data[0], 76, @Output[0], Total * 8);
  Move(Output[0], Ptk.Kck[0], Ptk.KckLength);
  Move(Output[Ptk.KckLength], Ptk.Kek[0], Ptk.KekLength);
  Move(Output[Ptk.KckLength + Ptk.KekLength], Ptk.Tk[0], Ptk.TkLength);
  FillChar(Output, SizeOf(Output), 0);
end;

procedure ComputePmkid(Akm: LongWord; Pmk: PByte; PmkLength: Integer; const Aa, Spa: TMacAddress; out Pmkid: TPmkid);
var
  Data: array[0..19] of Byte;
  Digest: TDigestOutput;
  NameText: string;
begin
  NameText := 'PMK Name';
  Move(NameText[1], Data[0], 8);
  Move(Aa[0], Data[8], 6);
  Move(Spa[0], Data[14], 6);
  if Akm in [AkmPsk, Akm8021X] then
    ComputeHmac(DigestSha1, Pmk, PmkLength, @Data[0], 20, Digest)
  else if Akm = Akm8021XSuiteB192 then
    ComputeHmac(DigestSha384, Pmk, PmkLength, @Data[0], 20, Digest)
  else
    ComputeHmac(DigestSha256, Pmk, PmkLength, @Data[0], 20, Digest);
  Move(Digest[0], Pmkid[0], 16);
end;

function KeyDescriptorVersion(Akm: LongWord): Integer;
begin
  case Akm of
    AkmPsk, Akm8021X: Result := 2;
    { FT over 802.1X and FT-PSK (3, 4): AES-128-CMAC, AES key wrap. }
    AkmPskSha256, Akm8021XSha256, 3, 4: Result := 3;
  else
    Result := 0;
  end;
end;

procedure ComputeEapolMic(Akm: LongWord; Kck: PByte; KckLength: Integer; Frame: PByte; FrameLength: Integer;
  Mic: PByte);
var
  Digest: TDigestOutput;
begin
  case Akm of
    AkmPsk, Akm8021X:
      begin
        ComputeHmac(DigestSha1, Kck, KckLength, Frame, FrameLength, Digest);
        Move(Digest[0], Mic^, 16);
      end;
    AkmPskSha256, AkmSae, Akm8021XSha256, 3, 4, 9:
      ComputeAesCmac(Kck, 16, Frame, FrameLength, Mic);
  else
    { OWE, SAE-EXT-KEY, Suite B 192: HMAC of the KCK's size, truncated
      to it (SHA-256-128, SHA-384-192, SHA-512-256). }
    case KckLength of
      24:
        begin
          ComputeHmac(DigestSha384, Kck, KckLength, Frame, FrameLength, Digest);
          Move(Digest[0], Mic^, 24);
        end;
      32:
        begin
          ComputeHmac(DigestSha512, Kck, KckLength, Frame, FrameLength, Digest);
          Move(Digest[0], Mic^, 32);
        end;
    else
      begin
        ComputeHmac(DigestSha256, Kck, KckLength, Frame, FrameLength, Digest);
        Move(Digest[0], Mic^, 16);
      end;
    end;
  end;
end;

end.
