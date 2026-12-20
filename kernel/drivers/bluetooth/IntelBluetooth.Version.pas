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
  What an Intel Bluetooth controller says it is, and the firmware file
  that goes with it. Written for this system after the behaviour of
  Linux's btintel (read for behaviour only).

  Intel Read Version (vendor command FC05h) asked with the parameter
  FFh answers two ways:
  - controllers from TyP (AX210, hardware variant 17h) on, and newer
    firmware of older ones, answer a list of type-length-value items
    (ParseIntelTlvVersion): CNVi and CNVr top and BT registers, the
    image type (1 bootloader, 2 intermediate loader, 3 operational),
    the secure boot engine type, the minimum firmware build, the
    address in OTP...;
  - older controllers (JfP, ThP, HrP, CcP: variants 11h-14h) answer the
    10-byte legacy record whose hardware platform is 37h
    (IsLegacyIntelVersion).

  Firmware names (in /lib/firmware, as linux-firmware lays them out):
  - TLV: intel/ibt-CCCC-RRRR.sfi and .ddc, CCCC and RRRR from the CNVi
    and CNVr top registers: type (bits 0-11) and step (bits 24-27)
    packed as (type shl 4) or step, then byte swapped, in hexadecimal
    (an AX210 is ibt-0041-0041, an AX211 or AX201 in an Alder Lake
    laptop ibt-0040-4150 or the like);
  - legacy JfP to CcP: intel/ibt-V-R-F.sfi, decimal hardware variant,
    hardware revision and firmware revision (ibt-19-0-4 on an AX201).
}
unit IntelBluetooth.Version;

{$mode objfpc}
{$pointermath on}

interface

const
  IntelImageBootloader = $01;
  IntelImageIntermediateLoader = $02;
  IntelImageOperational = $03;

  IntelLegacyFirmwareBootloader = $06;
  IntelLegacyFirmwareOperational = $23;

  IntelFirmwareNameLength = 48;

type
  TIntelTlvVersion = record
    CnviTop: LongWord;
    CnvrTop: LongWord;
    CnviBt: LongWord;
    CnvrBt: LongWord;
    DeviceRevision: Word;
    ImageType: Byte;
    BuildType: Byte;
    Timestamp: Word;
    BuildNumber: LongWord;
    SecureBoot: Byte;
    OtpLock: Byte;
    ApiLock: Byte;
    DebugLock: Byte;
    MinimumBuildNumber: Byte;
    MinimumBuildWeek: Byte;
    MinimumBuildYear: Byte;
    LimitedCce: Byte;
    SecureBootEngine: Byte;
    OtpAddress: array[0..5] of Byte;
    HasOtpAddress: Boolean;
    { Which items came: the four CNV registers and the image type must. }
    HasCnviTop, HasCnvrTop, HasCnviBt, HasImageType: Boolean;
  end;

  TIntelLegacyVersion = record
    HardwarePlatform: Byte;
    HardwareVariant: Byte;
    HardwareRevision: Byte;
    FirmwareVariant: Byte;
    FirmwareRevision: Byte;
    BuildNumber: Byte;
    BuildWeek: Byte;
    BuildYear: Byte;
    PatchNumber: Byte;
  end;

  { Intel Read Boot Params (FC0Dh), legacy bootloaders. }
  TIntelBootParameters = record
    OtpFormat: Byte;
    OtpContent: Byte;
    OtpPatch: Byte;
    DeviceRevision: Word;
    SecureBoot: Byte;
    KeyFromHeader: Byte;
    KeyType: Byte;
    OtpLock: Byte;
    ApiLock: Byte;
    DebugLock: Byte;
    OtpAddress: array[0..5] of Byte;
    MinimumBuildNumber: Byte;
    MinimumBuildWeek: Byte;
    MinimumBuildYear: Byte;
    LimitedCce: Byte;
    UnlockedState: Byte;
  end;

  TIntelFirmwareName = array[0..IntelFirmwareNameLength - 1] of Char;

{ True if a Read Version answer (status byte first) is the legacy
  record. }
function IsLegacyIntelVersion(Reply: PByte; Length: LongWord): Boolean;
function ParseLegacyIntelVersion(Reply: PByte; Length: LongWord; out Version: TIntelLegacyVersion): Boolean;
{ The TLV answer (status byte first); False if an item runs past the
  end or the CNV registers or image type are missing. }
function ParseIntelTlvVersion(Reply: PByte; Length: LongWord; out Version: TIntelTlvVersion): Boolean;
function ParseIntelBootParameters(Reply: PByte; Length: LongWord; out Parameters: TIntelBootParameters): Boolean;

{ The hardware variant (bits 16-21 of CNVi BT) and platform. }
function IntelHardwareVariant(CnviBt: LongWord): Byte;
function IntelHardwarePlatform(CnviBt: LongWord): Byte;
{ "intel/ibt-0041-0041." + Suffix. }
procedure IntelTlvFirmwareName(const Version: TIntelTlvVersion; Suffix: PChar; out Name: TIntelFirmwareName);
{ "intel/ibt-19-0-4." + Suffix (False for a variant without that rule). }
function IntelLegacyFirmwareName(const Version: TIntelLegacyVersion; Suffix: PChar;
  out Name: TIntelFirmwareName): Boolean;
{ The family's code name and a product it is in, for the log. }
function IntelVariantName(Variant: Byte): PChar;

implementation

uses
  Runtime.Memory;

const
  TlvCnviTop = $10;
  TlvCnvrTop = $11;
  TlvCnviBt = $12;
  TlvCnvrBt = $13;
  TlvDeviceRevision = $16;
  TlvImageType = $1C;
  TlvTimestamp = $1D;
  TlvBuildType = $1E;
  TlvBuildNumber = $1F;
  TlvSecureBoot = $28;
  TlvOtpLock = $2A;
  TlvApiLock = $2B;
  TlvDebugLock = $2C;
  TlvMinimumFirmware = $2D;
  TlvLimitedCce = $2E;
  TlvSecureBootEngine = $2F;
  TlvOtpAddress = $30;

  LegacyVersionLength = 10;
  LegacyHardwarePlatform = $37;
  HexDigits: array[0..15] of Char = '0123456789abcdef';

function ReadLittle(Data: PByte; Count: LongWord): LongWord;
var
  Index: LongWord;
begin
  Result := 0;
  if Count > 4 then
    Count := 4;
  for Index := Count downto 1 do
    Result := (Result shl 8) or Data[Index - 1];
end;

function IsLegacyIntelVersion(Reply: PByte; Length: LongWord): Boolean;
begin
  Result := (Length = LegacyVersionLength) and (Reply[1] = LegacyHardwarePlatform);
end;

function ParseLegacyIntelVersion(Reply: PByte; Length: LongWord; out Version: TIntelLegacyVersion): Boolean;
begin
  ZeroMemory(@Version, SizeOf(Version));
  if Length < LegacyVersionLength then
    Exit(False);
  Version.HardwarePlatform := Reply[1];
  Version.HardwareVariant := Reply[2];
  Version.HardwareRevision := Reply[3];
  Version.FirmwareVariant := Reply[4];
  Version.FirmwareRevision := Reply[5];
  Version.BuildNumber := Reply[6];
  Version.BuildWeek := Reply[7];
  Version.BuildYear := Reply[8];
  Version.PatchNumber := Reply[9];
  Result := True;
end;

function ParseIntelTlvVersion(Reply: PByte; Length: LongWord; out Version: TIntelTlvVersion): Boolean;
var
  Position, ItemLength, Index: LongWord;
  ItemType: Byte;
  Value: PByte;
begin
  ZeroMemory(@Version, SizeOf(Version));
  Result := False;
  if Length < 1 then
    Exit;
  { The status byte first. }
  Position := 1;
  while Position < Length do
  begin
    if Position + 2 > Length then
      Exit;
    ItemType := Reply[Position];
    ItemLength := Reply[Position + 1];
    if Position + 2 + ItemLength > Length then
      Exit;
    Value := Reply + Position + 2;
    case ItemType of
      TlvCnviTop:
        begin
          Version.CnviTop := ReadLittle(Value, ItemLength);
          Version.HasCnviTop := ItemLength >= 4;
        end;
      TlvCnvrTop:
        begin
          Version.CnvrTop := ReadLittle(Value, ItemLength);
          Version.HasCnvrTop := ItemLength >= 4;
        end;
      TlvCnviBt:
        begin
          Version.CnviBt := ReadLittle(Value, ItemLength);
          Version.HasCnviBt := ItemLength >= 4;
        end;
      TlvCnvrBt: Version.CnvrBt := ReadLittle(Value, ItemLength);
      TlvDeviceRevision: Version.DeviceRevision := Word(ReadLittle(Value, ItemLength));
      TlvImageType:
        if ItemLength >= 1 then
        begin
          Version.ImageType := Value[0];
          Version.HasImageType := True;
        end;
      TlvTimestamp:
        if ItemLength >= 2 then
        begin
          Version.Timestamp := Word(ReadLittle(Value, 2));
          { Of an operational image: its build's week and year. }
          Version.MinimumBuildWeek := Value[0];
          Version.MinimumBuildYear := Value[1];
        end;
      TlvBuildType:
        if ItemLength >= 1 then
          Version.BuildType := Value[0];
      TlvBuildNumber:
        if ItemLength >= 1 then
        begin
          Version.BuildNumber := ReadLittle(Value, ItemLength);
          Version.MinimumBuildNumber := Value[0];
        end;
      TlvSecureBoot:
        if ItemLength >= 1 then
          Version.SecureBoot := Value[0];
      TlvOtpLock:
        if ItemLength >= 1 then
          Version.OtpLock := Value[0];
      TlvApiLock:
        if ItemLength >= 1 then
          Version.ApiLock := Value[0];
      TlvDebugLock:
        if ItemLength >= 1 then
          Version.DebugLock := Value[0];
      TlvMinimumFirmware:
        if ItemLength >= 3 then
        begin
          Version.MinimumBuildNumber := Value[0];
          Version.MinimumBuildWeek := Value[1];
          Version.MinimumBuildYear := Value[2];
        end;
      TlvLimitedCce:
        if ItemLength >= 1 then
          Version.LimitedCce := Value[0];
      TlvSecureBootEngine:
        if ItemLength >= 1 then
          Version.SecureBootEngine := Value[0];
      TlvOtpAddress:
        if ItemLength >= 6 then
        begin
          for Index := 0 to 5 do
            Version.OtpAddress[Index] := Value[Index];
          Version.HasOtpAddress := True;
        end;
    end;
    Position := Position + 2 + ItemLength;
  end;
  Result := Version.HasCnviTop and Version.HasCnvrTop and Version.HasCnviBt and Version.HasImageType;
end;

function ParseIntelBootParameters(Reply: PByte; Length: LongWord; out Parameters: TIntelBootParameters): Boolean;
var
  Index: Integer;
begin
  ZeroMemory(@Parameters, SizeOf(Parameters));
  if Length < 23 then
    Exit(False);
  Parameters.OtpFormat := Reply[1];
  Parameters.OtpContent := Reply[2];
  Parameters.OtpPatch := Reply[3];
  Parameters.DeviceRevision := Reply[4] or (Word(Reply[5]) shl 8);
  Parameters.SecureBoot := Reply[6];
  Parameters.KeyFromHeader := Reply[7];
  Parameters.KeyType := Reply[8];
  Parameters.OtpLock := Reply[9];
  Parameters.ApiLock := Reply[10];
  Parameters.DebugLock := Reply[11];
  for Index := 0 to 5 do
    Parameters.OtpAddress[Index] := Reply[12 + Index];
  Parameters.MinimumBuildNumber := Reply[18];
  Parameters.MinimumBuildWeek := Reply[19];
  Parameters.MinimumBuildYear := Reply[20];
  Parameters.LimitedCce := Reply[21];
  Parameters.UnlockedState := Reply[22];
  Result := True;
end;

function IntelHardwareVariant(CnviBt: LongWord): Byte;
begin
  Result := (CnviBt and $003F0000) shr 16;
end;

function IntelHardwarePlatform(CnviBt: LongWord): Byte;
begin
  Result := (CnviBt and $0000FF00) shr 8;
end;

{ The packed and byte-swapped type and step of a CNV top register. }
function PackedTop(Top: LongWord): Word;
var
  Joined: Word;
begin
  Joined := Word(((Top and $00000FFF) shl 4) or ((Top and $0F000000) shr 24));
  Result := Word((Joined shr 8) or (Joined shl 8));
end;

procedure AppendText(var Name: TIntelFirmwareName; var Position: Integer; Text: PChar);
begin
  while (Text^ <> #0) and (Position < IntelFirmwareNameLength - 1) do
  begin
    Name[Position] := Text^;
    Inc(Position);
    Inc(Text);
  end;
  Name[Position] := #0;
end;

procedure AppendHex4(var Name: TIntelFirmwareName; var Position: Integer; Value: Word);
var
  Shift: Integer;
begin
  Shift := 12;
  while (Shift >= 0) and (Position < IntelFirmwareNameLength - 1) do
  begin
    Name[Position] := HexDigits[(Value shr Shift) and $F];
    Inc(Position);
    Dec(Shift, 4);
  end;
  Name[Position] := #0;
end;

procedure AppendDecimal(var Name: TIntelFirmwareName; var Position: Integer; Value: LongWord);
var
  Digits: array[0..9] of Char;
  Count: Integer;
begin
  Count := 0;
  repeat
    Digits[Count] := Char(Ord('0') + Value mod 10);
    Value := Value div 10;
    Inc(Count);
  until Value = 0;
  while (Count > 0) and (Position < IntelFirmwareNameLength - 1) do
  begin
    Dec(Count);
    Name[Position] := Digits[Count];
    Inc(Position);
  end;
  Name[Position] := #0;
end;

procedure IntelTlvFirmwareName(const Version: TIntelTlvVersion; Suffix: PChar; out Name: TIntelFirmwareName);
var
  Position: Integer;
begin
  ZeroMemory(@Name, SizeOf(Name));
  Position := 0;
  AppendText(Name, Position, 'intel/ibt-');
  AppendHex4(Name, Position, PackedTop(Version.CnviTop));
  AppendText(Name, Position, '-');
  AppendHex4(Name, Position, PackedTop(Version.CnvrTop));
  AppendText(Name, Position, '.');
  AppendText(Name, Position, Suffix);
end;

function IntelLegacyFirmwareName(const Version: TIntelLegacyVersion; Suffix: PChar;
  out Name: TIntelFirmwareName): Boolean;
var
  Position: Integer;
begin
  ZeroMemory(@Name, SizeOf(Name));
  Result := Version.HardwareVariant in [$11..$14];
  if not Result then
    Exit;
  Position := 0;
  AppendText(Name, Position, 'intel/ibt-');
  AppendDecimal(Name, Position, Version.HardwareVariant);
  AppendText(Name, Position, '-');
  AppendDecimal(Name, Position, Version.HardwareRevision);
  AppendText(Name, Position, '-');
  AppendDecimal(Name, Position, Version.FirmwareRevision);
  AppendText(Name, Position, '.');
  AppendText(Name, Position, Suffix);
end;

function IntelVariantName(Variant: Byte): PChar;
begin
  case Variant of
    $07: Result := 'WP';
    $08: Result := 'StP';
    $0B: Result := 'SfP';
    $0C: Result := 'WsP';
    $11: Result := 'JfP (9260/9560)';
    $12: Result := 'ThP (AX200 family)';
    $13: Result := 'HrP (AX201)';
    $14: Result := 'CcP (AX200)';
    $17: Result := 'TyP (AX210)';
    $18: Result := 'Solar (AX211)';
    $19: Result := 'Solar-F (AX211/AX201 CNVi)';
    $1B: Result := 'Magnetar (BE200)';
    $1C: Result := 'GaP';
    $1D: Result := 'BlazarU (BE201)';
    $1E: Result := 'BlazarI';
    $1F: Result := 'Scorpious';
  else
    Result := 'unknown';
  end;
end;

end.
