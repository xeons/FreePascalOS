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
  The SD card registers as Linux's mmc core reads them (drivers/mmc/
  core/sd.c's mmc_decode_cid and the attributes of sd_std_attrs):
  manfid, oemid, name, hwrev, fwrev, serial and date from the CID; the
  registers as Linux prints them (cid, csd: 32 hex digits; scr: 16).

  The host keeps a 136-bit answer's bits 127..8 (the CRC dropped) in
  its four response words, shifted down by 8 (as Drivers.Mmc.SdCard's
  ResponseBits reads them). Plain Pascal; the host test builds it.

  An MMC's (eMMC's) CID is laid out otherwise (mmc.c's mmc_decode_cid
  for MMCA versions 2 to 4): an 8-bit OEM id, six characters of name,
  the product revision (prv), a 32-bit serial at bits 47-16, the month
  and the year from 1997 (16 more for extended CSD revision 5 and later
  if that says before 2010, as mmc_decode_ext_csd adjusts it).
}
unit Io.MmcCardRegisters;

{$mode objfpc}

interface

type
  TSdCardIdentity = record
    ManufacturerId: LongWord;
    OemId: LongWord;
    Name: array[0..6] of Char;
    { MMC only (prv). }
    ProductRevision: LongWord;
    HardwareRevision: LongWord;
    FirmwareRevision: LongWord;
    Serial: LongWord;
    Year: LongWord;
    Month: LongWord;
  end;

function SdResponseBits(constref Words: array of LongWord; High, Low: LongInt): LongWord;
procedure DecodeSdCid(constref Cid: array of LongWord; out Identity: TSdCardIdentity);
procedure DecodeMmcCid(constref Cid: array of LongWord; ExtendedCsdRevision: LongWord;
  out Identity: TSdCardIdentity);
{ A register as 32 hex digits (Linux's "%08x%08x%08x%08x" of the
  answer's four words, its CRC byte 00). }
procedure FormatSdRegister(constref Words: array of LongWord; Text: PChar; Capacity: LongInt);
procedure FormatSdScr(constref Scr: array of Byte; Text: PChar; Capacity: LongInt);
{ "MM/YYYY". }
procedure FormatSdDate(constref Identity: TSdCardIdentity; Text: PChar; Capacity: LongInt);

implementation

function SdResponseBits(constref Words: array of LongWord; High, Low: LongInt): LongWord;
var
  Bit: LongInt;
  Position: LongInt;
begin
  Result := 0;
  Bit := High;
  while Bit >= Low do
  begin
    Position := Bit - 8;
    if Position >= 0 then
      Result := (Result shl 1) or ((Words[Position div 32] shr (Position mod 32)) and 1)
    else
      Result := Result shl 1;
    Dec(Bit);
  end;
end;

procedure DecodeSdCid(constref Cid: array of LongWord; out Identity: TSdCardIdentity);
var
  Index: LongInt;
  Value: LongWord;
begin
  Identity.ManufacturerId := SdResponseBits(Cid, 127, 120);
  Identity.OemId := SdResponseBits(Cid, 119, 104);
  for Index := 0 to 4 do
  begin
    Value := SdResponseBits(Cid, 103 - Index * 8, 96 - Index * 8);
    if (Value >= 32) and (Value <= 126) then
      Identity.Name[Index] := Char(Value)
    else
      Identity.Name[Index] := ' ';
  end;
  Identity.Name[5] := #0;
  Identity.Name[6] := #0;
  Identity.ProductRevision := 0;
  Identity.HardwareRevision := SdResponseBits(Cid, 63, 60);
  Identity.FirmwareRevision := SdResponseBits(Cid, 59, 56);
  Identity.Serial := SdResponseBits(Cid, 55, 24);
  Identity.Year := SdResponseBits(Cid, 19, 12) + 2000;
  Identity.Month := SdResponseBits(Cid, 11, 8);
end;

procedure DecodeMmcCid(constref Cid: array of LongWord; ExtendedCsdRevision: LongWord;
  out Identity: TSdCardIdentity);
var
  Index: LongInt;
  Value: LongWord;
begin
  Identity.ManufacturerId := SdResponseBits(Cid, 127, 120);
  Identity.OemId := SdResponseBits(Cid, 111, 104);
  for Index := 0 to 5 do
  begin
    Value := SdResponseBits(Cid, 103 - Index * 8, 96 - Index * 8);
    if (Value >= 32) and (Value <= 126) then
      Identity.Name[Index] := Char(Value)
    else
      Identity.Name[Index] := ' ';
  end;
  Identity.Name[6] := #0;
  Identity.ProductRevision := SdResponseBits(Cid, 55, 48);
  Identity.HardwareRevision := 0;
  Identity.FirmwareRevision := 0;
  Identity.Serial := SdResponseBits(Cid, 47, 16);
  Identity.Month := SdResponseBits(Cid, 15, 12);
  Identity.Year := SdResponseBits(Cid, 11, 8) + 1997;
  if (ExtendedCsdRevision >= 5) and (Identity.Year < 2010) then
    Identity.Year := Identity.Year + 16;
end;

const
  HexDigits: array[0..15] of Char = '0123456789abcdef';

procedure PutHex(Text: PChar; var Length_: LongInt; Capacity: LongInt; Value: LongWord; Digits: LongInt);
var
  Index: LongInt;
begin
  for Index := Digits - 1 downto 0 do
    if Length_ < Capacity - 1 then
    begin
      Text[Length_] := HexDigits[(Value shr (Index * 4)) and $F];
      Inc(Length_);
    end;
  Text[Length_] := #0;
end;

procedure FormatSdRegister(constref Words: array of LongWord; Text: PChar; Capacity: LongInt);
var
  Length_: LongInt;
  Word_: LongInt;
begin
  Length_ := 0;
  Text[0] := #0;
  { Bits 127..0 a 32-bit word at a time (the low byte the CRC's place). }
  for Word_ := 3 downto 0 do
    PutHex(Text, Length_, Capacity, SdResponseBits(Words, Word_ * 32 + 31, Word_ * 32), 8);
end;

procedure FormatSdScr(constref Scr: array of Byte; Text: PChar; Capacity: LongInt);
var
  Length_: LongInt;
  Index: LongInt;
begin
  Length_ := 0;
  Text[0] := #0;
  for Index := 0 to High(Scr) do
    PutHex(Text, Length_, Capacity, Scr[Index], 2);
end;

procedure FormatSdDate(constref Identity: TSdCardIdentity; Text: PChar; Capacity: LongInt);
var
  Length_: LongInt;
  Number: LongWord;
  Divisor: LongWord;
begin
  Length_ := 0;
  Text[0] := #0;
  if Capacity < 8 then
    Exit;
  Text[0] := Char(Ord('0') + Identity.Month div 10);
  Text[1] := Char(Ord('0') + Identity.Month mod 10);
  Text[2] := '/';
  Length_ := 3;
  Number := Identity.Year;
  Divisor := 1000;
  while Divisor > 0 do
  begin
    Text[Length_] := Char(Ord('0') + (Number div Divisor) mod 10);
    Inc(Length_);
    Divisor := Divisor div 10;
  end;
  Text[Length_] := #0;
end;

end.
