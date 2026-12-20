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
  How an Intel .sfi firmware file is sent to the bootloader, written for
  this system after the behaviour of Linux's btintel (read for
  behaviour only).

  The file starts with an RSA header of 644 bytes: a 128-byte CSS header
  (its version, at byte 8, 00010000h), the 256-byte public key, a 4-byte
  exponent and the 256-byte signature. Files for hardware variants 17h
  on (AX210 and later) follow it with an ECDSA header of 320 bytes (its
  CSS header starting with 06h, version 00020000h at its byte 8, a
  96-byte public key at 128 and a 96-byte signature at 224). Then come
  the firmware's own HCI commands.

  The bootloader takes it through Intel Secure Send (FC09h), each
  command carrying a fragment type and up to 252 bytes:
  - type 00h: the CSS header (128 bytes);
  - type 03h: the public key (256 bytes RSA, 96 ECDSA);
  - type 02h: the signature (256 or 96);
  - type 01h: the payload, a run of whole commands at a time, cut where
    the length so far is a multiple of four (the file pads with Intel
    NOP commands so that it can be).
  The engine is RSA for variants up to 14h, and for later ones what the
  controller's secure boot engine type says (0 RSA, 1 ECDSA); the
  payload starts after both headers whenever the ECDSA one is there.

  One of the payload's commands, Intel Write Boot Params (FC0Eh), holds
  the address the controller boots the firmware from (given back in
  Intel Reset once the download is done) and the firmware's build
  (number, week, year): when the controller already runs that build,
  nothing needs sending.
}
unit IntelBluetooth.SecureSend;

{$mode objfpc}
{$pointermath on}

interface

const
  IntelRsaHeaderLength = 644;
  IntelEcdsaHeaderLength = 320;
  IntelCssHeaderLength = 128;
  IntelSecureSendChunk = 252;

  IntelFragmentInit = $00;
  IntelFragmentData = $01;
  IntelFragmentSignature = $02;
  IntelFragmentPublicKey = $03;

  IntelWriteBootParams = $FC0E;

type
  TIntelSecureBoot = (IntelSecureBootRsa, IntelSecureBootEcdsa);

  TIntelFirmwarePlan = record
    Engine: TIntelSecureBoot;
    HeaderOffset: LongWord;
    PublicKeyOffset: LongWord;
    PublicKeyLength: LongWord;
    SignatureOffset: LongWord;
    SignatureLength: LongWord;
    PayloadOffset: LongWord;
    { From Intel Write Boot Params, if the payload has it. }
    HasBootParameters: Boolean;
    BootAddress: LongWord;
    BuildNumber: Byte;
    BuildWeek: Byte;
    BuildYear: Byte;
  end;

  { Where sending is: the three header fragments, then the payload's
    runs of commands. }
  TIntelSendCursor = record
    Step: LongInt;
    Position: LongWord;
  end;

  TIntelFragment = record
    FragmentType: Byte;
    Offset: LongWord;
    Length: LongWord;
  end;

{ Checks the file's headers for HardwareVariant and the engine type
  (SecureBootEngine: 0 RSA, 1 ECDSA) and plans the download; False with
  Reason if the file does not fit. Also finds Write Boot Params. }
function PlanIntelFirmware(Data: PByte; Size: LongWord; HardwareVariant, SecureBootEngine: Byte;
  out Plan: TIntelFirmwarePlan; out Reason: PChar): Boolean;
{ A legacy bootloader's file (btintel_download_firmware): the RSA
  header and the payload after it, no header checks. }
procedure PlanLegacyIntelFirmware(Data: PByte; Size: LongWord; out Plan: TIntelFirmwarePlan);
procedure StartIntelSend(out Cursor: TIntelSendCursor);
{ The next fragment to send (each goes in Secure Send commands of at
  most IntelSecureSendChunk bytes); False when everything went, or with
  Failed set if a payload command runs past the end of the file. }
function NextIntelFragment(const Plan: TIntelFirmwarePlan; Data: PByte; Size: LongWord;
  var Cursor: TIntelSendCursor; out Fragment: TIntelFragment; out Failed: Boolean): Boolean;
{ Only finds the file's Intel Write Boot Params (the boot address and
  build), walking it as commands from its first byte; Plan's other
  fields are zero. False if there is none. }
function FindIntelBootParameters(Data: PByte; Size: LongWord; out Plan: TIntelFirmwarePlan): Boolean;
{ True if the build the controller gave (its minimum build in the
  bootloader, its running build otherwise) is the file's: the firmware
  is taken as loaded already (nothing to send). }
function IntelFirmwareAlreadyRunning(const Plan: TIntelFirmwarePlan; Number, Week, Year: Byte): Boolean;

implementation

uses
  Runtime.Memory;

const
  CssVersionOffset = 8;
  CssVersionRsa = $00010000;
  CssVersionEcdsa = $00020000;
  EcdsaHeaderMarker = $06;
  EcdsaPublicKeyLength = 96;
  EcdsaSignatureOffset = 224;
  RsaPublicKeyLength = 256;
  RsaSignatureOffset = 388;
  HciCommandHeader = 3;

function ReadLongWord(Data: PByte): LongWord;
begin
  Result := Data[0] or (LongWord(Data[1]) shl 8) or (LongWord(Data[2]) shl 16) or (LongWord(Data[3]) shl 24);
end;

{ As btintel_firmware_version: the file is walked as HCI commands from
  its very first byte (the headers too), and the first Intel Write Boot
  Params gives the boot address and build. }
procedure FindBootParameters(Data: PByte; Size: LongWord; var Plan: TIntelFirmwarePlan);
var
  Position, Length: LongWord;
  Opcode: Word;
begin
  Position := 0;
  while Position + HciCommandHeader <= Size do
  begin
    Opcode := Data[Position] or (Word(Data[Position + 1]) shl 8);
    Length := Data[Position + 2];
    if Position + HciCommandHeader + Length > Size then
      Exit;
    if (Opcode = IntelWriteBootParams) and (Length >= 7) then
    begin
      Plan.HasBootParameters := True;
      Plan.BootAddress := ReadLongWord(Data + Position + HciCommandHeader);
      Plan.BuildNumber := Data[Position + HciCommandHeader + 4];
      Plan.BuildWeek := Data[Position + HciCommandHeader + 5];
      Plan.BuildYear := Data[Position + HciCommandHeader + 6];
      Exit;
    end;
    Position := Position + HciCommandHeader + Length;
  end;
end;

function PlanIntelFirmware(Data: PByte; Size: LongWord; HardwareVariant, SecureBootEngine: Byte;
  out Plan: TIntelFirmwarePlan; out Reason: PChar): Boolean;
var
  HasEcdsaHeader: Boolean;
begin
  ZeroMemory(@Plan, SizeOf(Plan));
  Result := False;
  Reason := nil;
  if Size < IntelRsaHeaderLength then
  begin
    Reason := 'the file is shorter than its RSA header';
    Exit;
  end;
  if ReadLongWord(Data + CssVersionOffset) <> CssVersionRsa then
  begin
    Reason := 'the CSS header version is not RSA''s';
    Exit;
  end;
  HasEcdsaHeader := False;
  if HardwareVariant in [$15, $16] then
  begin
    { btintel_download_fw_tlv sends nothing for these. }
    Reason := 'no download rule for this hardware variant';
    Exit;
  end;
  if HardwareVariant >= $17 then
  begin
    if (Size < IntelRsaHeaderLength + IntelEcdsaHeaderLength) or
       (Data[IntelRsaHeaderLength] <> EcdsaHeaderMarker) or
       (ReadLongWord(Data + IntelRsaHeaderLength + CssVersionOffset) <> CssVersionEcdsa) then
    begin
      Reason := 'the ECDSA header is missing';
      Exit;
    end;
    HasEcdsaHeader := True;
  end
  else if SecureBootEngine <> 0 then
  begin
    Reason := 'an ECDSA engine on a variant whose files are RSA only';
    Exit;
  end;
  if HasEcdsaHeader and (SecureBootEngine = 1) then
  begin
    Plan.Engine := IntelSecureBootEcdsa;
    Plan.HeaderOffset := IntelRsaHeaderLength;
    Plan.PublicKeyOffset := IntelRsaHeaderLength + IntelCssHeaderLength;
    Plan.PublicKeyLength := EcdsaPublicKeyLength;
    Plan.SignatureOffset := IntelRsaHeaderLength + EcdsaSignatureOffset;
    Plan.SignatureLength := EcdsaPublicKeyLength;
  end
  else if SecureBootEngine <= 1 then
  begin
    Plan.Engine := IntelSecureBootRsa;
    Plan.HeaderOffset := 0;
    Plan.PublicKeyOffset := IntelCssHeaderLength;
    Plan.PublicKeyLength := RsaPublicKeyLength;
    Plan.SignatureOffset := RsaSignatureOffset;
    Plan.SignatureLength := RsaPublicKeyLength;
  end
  else
  begin
    Reason := 'an unknown secure boot engine';
    Exit;
  end;
  Plan.PayloadOffset := IntelRsaHeaderLength;
  if HasEcdsaHeader then
    Plan.PayloadOffset := IntelRsaHeaderLength + IntelEcdsaHeaderLength;
  FindBootParameters(Data, Size, Plan);
  Result := True;
end;

procedure PlanLegacyIntelFirmware(Data: PByte; Size: LongWord; out Plan: TIntelFirmwarePlan);
begin
  ZeroMemory(@Plan, SizeOf(Plan));
  Plan.Engine := IntelSecureBootRsa;
  Plan.HeaderOffset := 0;
  Plan.PublicKeyOffset := IntelCssHeaderLength;
  Plan.PublicKeyLength := RsaPublicKeyLength;
  Plan.SignatureOffset := RsaSignatureOffset;
  Plan.SignatureLength := RsaPublicKeyLength;
  Plan.PayloadOffset := IntelRsaHeaderLength;
  FindBootParameters(Data, Size, Plan);
end;

procedure StartIntelSend(out Cursor: TIntelSendCursor);
begin
  Cursor.Step := 0;
  Cursor.Position := 0;
end;

function NextIntelFragment(const Plan: TIntelFirmwarePlan; Data: PByte; Size: LongWord;
  var Cursor: TIntelSendCursor; out Fragment: TIntelFragment; out Failed: Boolean): Boolean;
var
  Length: LongWord;
begin
  Failed := False;
  Result := True;
  case Cursor.Step of
    0:
      begin
        Fragment.FragmentType := IntelFragmentInit;
        Fragment.Offset := Plan.HeaderOffset;
        Fragment.Length := IntelCssHeaderLength;
        Cursor.Step := 1;
      end;
    1:
      begin
        Fragment.FragmentType := IntelFragmentPublicKey;
        Fragment.Offset := Plan.PublicKeyOffset;
        Fragment.Length := Plan.PublicKeyLength;
        Cursor.Step := 2;
      end;
    2:
      begin
        Fragment.FragmentType := IntelFragmentSignature;
        Fragment.Offset := Plan.SignatureOffset;
        Fragment.Length := Plan.SignatureLength;
        Cursor.Step := 3;
        Cursor.Position := Plan.PayloadOffset;
      end;
  else
    begin
      if Cursor.Position >= Size then
        Exit(False);
      { Whole commands until the run is a multiple of four long. }
      Length := 0;
      repeat
        if Cursor.Position + Length + HciCommandHeader > Size then
        begin
          Failed := True;
          Exit(False);
        end;
        Length := Length + HciCommandHeader + Data[Cursor.Position + Length + 2];
        if Cursor.Position + Length > Size then
        begin
          Failed := True;
          Exit(False);
        end;
      until (Length mod 4) = 0;
      Fragment.FragmentType := IntelFragmentData;
      Fragment.Offset := Cursor.Position;
      Fragment.Length := Length;
      Cursor.Position := Cursor.Position + Length;
    end;
  end;
end;

function FindIntelBootParameters(Data: PByte; Size: LongWord; out Plan: TIntelFirmwarePlan): Boolean;
begin
  ZeroMemory(@Plan, SizeOf(Plan));
  FindBootParameters(Data, Size, Plan);
  Result := Plan.HasBootParameters;
end;

function IntelFirmwareAlreadyRunning(const Plan: TIntelFirmwarePlan; Number, Week, Year: Byte): Boolean;
begin
  Result := Plan.HasBootParameters and (Plan.BuildNumber = Number) and (Plan.BuildWeek = Week) and
    (Plan.BuildYear = Year);
end;

end.
