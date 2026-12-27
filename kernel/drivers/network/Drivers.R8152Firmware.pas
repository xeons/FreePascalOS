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
  The r8152 firmware patches (Linux 7.3.7's drivers/net/usb/r8152.c,
  rtl8152_check_firmware and rtl8152_apply_firmware): the rtl_nic
  files' header (a SHA-256 of the rest, the version text) and blocks
  (struct fw_block and the block layouts, all packed little endian):
  the PLA and USB MAC patches (fw_mac: the code, the break point base,
  the break points and their enable mask, the version byte), the PHY
  patch key (PHY_START, PHY_STOP), the NC patch of the RTL8153A
  (fw_phy_nc), the union patches of the RTL8156 (NC, NC1, NC2, UC2, UC,
  MISC), the fixups, the speed-up patch and the PHY version.

  The checks are Linux's, with each block also checked to lie inside the
  file before it is read (Linux reads a block's fields past a short
  file's end).
}
unit Drivers.R8152Firmware;

{$mode objfpc}
{$pointermath on}

interface

uses
  Drivers.R8152Registers,
  Drivers.R8152Access;

const
  { struct fw_header and the block layouts' sizes. }
  FwHeaderBytes = 64;
  FwBlockBytes = 8;
  FwMacBytes = 63;
  FwPhyNcBytes = 40;
  FwPhyUnionBytes = 58;
  FwPhyPatchKeyBytes = 16;
  FwPhySpeedUpBytes = 16;
  FwPhyVerBytes = 16;
  FwPhyFixupBytes = 16;

{ rtl8152_check_firmware: 0, or below 0 (the file is refused). }
function Rtl8152CheckFirmware(Chip: PR8152; Data: PByte; Size: LongWord): LongInt;
{ rtl8152_apply_firmware (Chip^.Firmware's file, already checked). }
procedure Rtl8152ApplyFirmware(Chip: PR8152; PowerCut: Boolean);
{ rtl_phy_patch_request, rtl_pre_ram_code, rtl_post_ram_code,
  rtl_clear_bp (the chip code uses them too). }
function RtlPhyPatchRequest(Chip: PR8152; Request, Wait: Boolean): LongInt;
function RtlPreRamCode(Chip: PR8152; KeyAddress, PatchKey: Word; Wait: Boolean): LongInt;
function RtlPostRamCode(Chip: PR8152; KeyAddress: Word; Wait: Boolean): LongInt;
procedure RtlClearBp(Chip: PR8152; McuType: Word);

implementation

uses
  Drivers.R8152Hardware,
  Cryptography.Sha256;

function Le16(Data: PByte; Offset: LongWord): Word;
begin
  Result := Data[Offset] or (Word(Data[Offset + 1]) shl 8);
end;

function Le32(Data: PByte; Offset: LongWord): LongWord;
begin
  Result := Data[Offset] or (LongWord(Data[Offset + 1]) shl 8) or (LongWord(Data[Offset + 2]) shl 16) or
    (LongWord(Data[Offset + 3]) shl 24);
end;

function Align8(Value: LongWord): LongWord;
begin
  Result := (Value + 7) and not LongWord(7);
end;

procedure RtlClearBp(Chip: PR8152; McuType: Word);
var
  Breakpoints: array[0..31] of Byte;
  BreakpointCount: Word;
  Index: Integer;
begin
  for Index := 0 to High(Breakpoints) do
    Breakpoints[Index] := 0;
  case Chip^.Version of
    RtlVer08, RtlVer09, RtlVer10, RtlVer11, RtlVer12, RtlVer13, RtlVer15,
    RtlVer03, RtlVer04, RtlVer05, RtlVer06:
      begin
        if (McuType = McuTypeUsb) and (Chip^.Version in [RtlVer08, RtlVer09, RtlVer10, RtlVer11, RtlVer12,
          RtlVer13, RtlVer15]) then
        begin
          OcpWriteWord(Chip, McuTypeUsb, UsbBp2En, 0);
          BreakpointCount := 16;
        end
        else
        begin
          OcpWriteByte(Chip, McuType, PlaBpEn, 0);
          BreakpointCount := 8;
        end;
      end;
    RtlVer01, RtlVer02, RtlVer07:
      BreakpointCount := 8;
  else
    { RTL_VER_14, 16, 17 and the rest. }
    OcpWriteWord(Chip, McuType, UsbBp2En, 0);
    BreakpointCount := 16;
  end;
  GenericOcpWrite(Chip, PlaBp0, ByteEnDword, BreakpointCount shl 1, @Breakpoints[0], McuType);
  { 3 ms for the firmware to stop. }
  ChipSleepRange(Chip, 3000, 6000);
  OcpWriteWord(Chip, McuType, PlaBpBa, 0);
end;

function RtlPhyPatchRequest(Chip: PR8152; Request, Wait: Boolean): LongInt;
var
  Check: Word;
  Index: LongInt;
  Data: LongWord;
begin
  if Request then
  begin
    OcpRegSetBits(Chip, OcpPhyPatchCmd, PatchRequest);
    Check := 0;
  end
  else
  begin
    OcpRegClearBits(Chip, OcpPhyPatchCmd, PatchRequest);
    Check := PatchReady;
  end;
  Index := 0;
  while Wait and (Index < 5000) do
  begin
    if TestFlag(Chip, FlagInaccessible) then
      Exit(ErrorNoDevice);
    ChipSleepRange(Chip, 1000, 2000);
    Data := OcpRegRead(Chip, OcpPhyPatchStat);
    if ((Data and PatchReady) xor Check) <> 0 then
      Break;
    Inc(Index);
  end;
  if Request and Wait and ((OcpRegRead(Chip, OcpPhyPatchStat) and PatchReady) = 0) then
  begin
    ChipLog(Chip, 'PHY patch request fail', 0);
    RtlPhyPatchRequest(Chip, False, False);
    Exit(ErrorTime);
  end;
  Result := 0;
end;

{ rtl_patch_key_set. }
procedure RtlPatchKeySet(Chip: PR8152; KeyAddress, PatchKey: Word);
begin
  if (PatchKey <> 0) and (KeyAddress <> 0) then
  begin
    SramWrite(Chip, KeyAddress, PatchKey);
    SramWrite(Chip, SramPhyLock, PhyPatchLock);
  end
  else if KeyAddress <> 0 then
  begin
    SramWrite(Chip, $0000, $0000);
    OcpRegClearBits(Chip, OcpPhyLock, PatchLock);
    SramWrite(Chip, KeyAddress, $0000);
  end;
end;

function RtlPreRamCode(Chip: PR8152; KeyAddress, PatchKey: Word; Wait: Boolean): LongInt;
begin
  if RtlPhyPatchRequest(Chip, True, Wait) <> 0 then
    Exit(ErrorTime);
  RtlPatchKeySet(Chip, KeyAddress, PatchKey);
  Result := 0;
end;

function RtlPostRamCode(Chip: PR8152; KeyAddress: Word; Wait: Boolean): LongInt;
begin
  RtlPatchKeySet(Chip, KeyAddress, 0);
  RtlPhyPatchRequest(Chip, False, Wait);
  Result := 0;
end;

{ --- Checks ------------------------------------------------------------------------ }

function IsFwPhySpeedUpOk(Chip: PR8152; Block: PByte): Boolean;
var
  Offset: Word;
  Length: LongWord;
begin
  Result := False;
  if Chip^.Version in [RtlVer01, RtlVer02, RtlVer03, RtlVer04, RtlVer05, RtlVer06, RtlVer07, RtlVer08, RtlVer09,
    RtlVer10, RtlVer11, RtlVer12, RtlVer14] then
    Exit;
  Offset := Le16(Block, 8);
  Length := Le32(Block, 4);
  if (Offset < FwPhySpeedUpBytes) or (Length <= Offset) then
  begin
    ChipLog(Chip, 'invalid fw_offset', 0);
    Exit;
  end;
  Dec(Length, Offset);
  if (Length and 3) <> 0 then
  begin
    ChipLog(Chip, 'invalid block length', 0);
    Exit;
  end;
  if Le16(Block, 12) <> $9A00 then
  begin
    ChipLog(Chip, 'invalid register to load firmware', 0);
    Exit;
  end;
  Result := True;
end;

function IsFwPhyVerOk(Chip: PR8152; Block: PByte): Boolean;
begin
  Result := False;
  if not (Chip^.Version in [RtlVer10, RtlVer11, RtlVer12, RtlVer13, RtlVer15]) then
    Exit;
  if Le32(Block, 4) <> FwPhyVerBytes then
  begin
    ChipLog(Chip, 'invalid block length', 0);
    Exit;
  end;
  if Le16(Block, 8) <> SramGphyFwVer then
  begin
    ChipLog(Chip, 'invalid phy ver addr', 0);
    Exit;
  end;
  Result := True;
end;

function IsFwPhyFixupOk(Chip: PR8152; Block: PByte): Boolean;
begin
  Result := False;
  if not (Chip^.Version in [RtlVer10, RtlVer11, RtlVer12, RtlVer13, RtlVer15]) then
    Exit;
  if Le32(Block, 4) <> FwPhyFixupBytes then
  begin
    ChipLog(Chip, 'invalid block length', 0);
    Exit;
  end;
  if (Le16(Block, 8) <> OcpPhyPatchCmd) or (Le16(Block, 10) <> (1 shl 7)) then
  begin
    ChipLog(Chip, 'invalid phy fixup', 0);
    Exit;
  end;
  Result := True;
end;

function IsFwPhyUnionOk(Chip: PR8152; Block: PByte): Boolean;
var
  Offset: Word;
  Length: LongWord;
begin
  Result := False;
  if not (Chip^.Version in [RtlVer10, RtlVer11, RtlVer12, RtlVer13, RtlVer15]) then
    Exit;
  Offset := Le16(Block, 8);
  Length := Le32(Block, 4);
  if (Offset < FwPhyUnionBytes) or (Length <= Offset) then
  begin
    ChipLog(Chip, 'invalid fw_offset', 0);
    Exit;
  end;
  Dec(Length, Offset);
  if (Length and 1) <> 0 then
  begin
    ChipLog(Chip, 'invalid block length', 0);
    Exit;
  end;
  if Block[56] > 2 then
  begin
    ChipLog(Chip, 'invalid pre_num ', Block[56]);
    Exit;
  end;
  if Block[57] > 8 then
  begin
    ChipLog(Chip, 'invalid bp_num ', Block[57]);
    Exit;
  end;
  Result := True;
end;

function IsFwPhyNcOk(Chip: PR8152; Block: PByte): Boolean;
var
  Length: LongWord;
  Offset: Word;
begin
  Result := False;
  { RTL_VER_04 to 06: fw_reg A014h, ba_reg A012h, patch_en_addr A01Ah,
    mode_reg B820h, bp_start A000h. }
  if not (Chip^.Version in [RtlVer04, RtlVer05, RtlVer06]) then
    Exit;
  Offset := Le16(Block, 8);
  if Offset < FwPhyNcBytes then
  begin
    ChipLog(Chip, 'fw_offset too small', 0);
    Exit;
  end;
  Length := Le32(Block, 4);
  if Length < Offset then
  begin
    ChipLog(Chip, 'invalid fw_offset', 0);
    Exit;
  end;
  Dec(Length, Offset);
  if (Length = 0) or ((Length and 1) <> 0) then
  begin
    ChipLog(Chip, 'invalid block length', 0);
    Exit;
  end;
  if Le16(Block, 10) <> $A014 then
  begin
    ChipLog(Chip, 'invalid register to load firmware', 0);
    Exit;
  end;
  if Le16(Block, 12) <> $A012 then
  begin
    ChipLog(Chip, 'invalid base address register', 0);
    Exit;
  end;
  if Le16(Block, 16) <> $A01A then
  begin
    ChipLog(Chip, 'invalid patch mode enabled register', 0);
    Exit;
  end;
  if Le16(Block, 20) <> $B820 then
  begin
    ChipLog(Chip, 'invalid register to switch the mode', 0);
    Exit;
  end;
  if Le16(Block, 28) <> $A000 then
  begin
    ChipLog(Chip, 'invalid start register of break point', 0);
    Exit;
  end;
  if Le16(Block, 30) > 4 then
  begin
    ChipLog(Chip, 'invalid break point number', 0);
    Exit;
  end;
  Result := True;
end;

function IsFwMacOk(Chip: PR8152; Block: PByte): Boolean;
var
  FwRegister, BpBaAddress, BpEnAddress, BpStart, Offset: Word;
  Length, BlockType: LongWord;
  Index, MaximumBp: LongInt;
begin
  Result := False;
  BlockType := Le32(Block, 0);
  if BlockType = RtlFwPla then
  begin
    case Chip^.Version of
      RtlVer01, RtlVer02, RtlVer07:
        begin
          FwRegister := $F800;
          BpBaAddress := PlaBpBa;
          BpEnAddress := 0;
          BpStart := PlaBp0;
          MaximumBp := 8;
        end;
      RtlVer03, RtlVer04, RtlVer05, RtlVer06, RtlVer08, RtlVer09, RtlVer11, RtlVer12, RtlVer13, RtlVer15:
        begin
          FwRegister := $F800;
          BpBaAddress := PlaBpBa;
          BpEnAddress := PlaBpEn;
          BpStart := PlaBp0;
          MaximumBp := 8;
        end;
      RtlVer14:
        begin
          FwRegister := $F800;
          BpBaAddress := PlaBpBa;
          BpEnAddress := UsbBp2En;
          BpStart := PlaBp0;
          MaximumBp := 16;
        end;
    else
      Exit;
    end;
  end
  else if BlockType = RtlFwUsb then
  begin
    case Chip^.Version of
      RtlVer03, RtlVer04, RtlVer05, RtlVer06:
        begin
          FwRegister := $F800;
          BpBaAddress := UsbBpBa;
          BpEnAddress := UsbBpEn;
          BpStart := UsbBp0;
          MaximumBp := 8;
        end;
      RtlVer08, RtlVer09, RtlVer11, RtlVer12, RtlVer13, RtlVer14, RtlVer15:
        begin
          FwRegister := $E600;
          BpBaAddress := UsbBpBa;
          BpEnAddress := UsbBp2En;
          BpStart := UsbBp0;
          MaximumBp := 16;
        end;
    else
      Exit;
    end;
  end
  else
    Exit;
  Offset := Le16(Block, 8);
  if Offset < FwMacBytes then
  begin
    ChipLog(Chip, 'fw_offset too small', 0);
    Exit;
  end;
  Length := Le32(Block, 4);
  if Length < Offset then
  begin
    ChipLog(Chip, 'invalid fw_offset', 0);
    Exit;
  end;
  Dec(Length, Offset);
  if (Length < 4) or ((Length and 3) <> 0) then
  begin
    ChipLog(Chip, 'invalid block length', 0);
    Exit;
  end;
  if Le16(Block, 10) <> FwRegister then
  begin
    ChipLog(Chip, 'invalid register to load firmware', 0);
    Exit;
  end;
  if Le16(Block, 12) <> BpBaAddress then
  begin
    ChipLog(Chip, 'invalid base address register', 0);
    Exit;
  end;
  if Le16(Block, 16) <> BpEnAddress then
  begin
    ChipLog(Chip, 'invalid enabled mask register', 0);
    Exit;
  end;
  if Le16(Block, 20) <> BpStart then
  begin
    ChipLog(Chip, 'invalid start register of break point', 0);
    Exit;
  end;
  if Le16(Block, 22) > MaximumBp then
  begin
    ChipLog(Chip, 'invalid break point number', 0);
    Exit;
  end;
  Index := Le16(Block, 22);
  while Index < MaximumBp do
  begin
    if Le16(Block, 24 + LongWord(Index) * 2) <> 0 then
    begin
      ChipLog(Chip, 'unused bp is not zero: ', Index);
      Exit;
    end;
    Inc(Index);
  end;
  Result := True;
end;

{ rtl8152_fw_verify_checksum. }
function VerifyChecksum(Chip: PR8152; Data: PByte; Size: LongWord): LongInt;
var
  Context: TSha256Context;
  Digest: TSha256Digest;
  Index: LongInt;
begin
  BeginSha256(Context);
  AddToSha256(Context, @Data[Sha256DigestBytes], Size - Sha256DigestBytes);
  FinishSha256(Context, Digest);
  for Index := 0 to Sha256DigestBytes - 1 do
    if Digest[Index] <> Data[Index] then
    begin
      ChipLog(Chip, 'checksum fail', 0);
      Exit(ErrorFault);
    end;
  Result := 0;
end;

{ The smallest a block of each type must be to have its fields read
  (the bounds Linux does not check). }
function BlockMinimum(BlockType: LongWord): LongWord;
begin
  case BlockType of
    RtlFwPla, RtlFwUsb: Result := FwMacBytes;
    RtlFwPhyNc: Result := FwPhyNcBytes;
    RtlFwPhyUnionNc, RtlFwPhyUnionNc1, RtlFwPhyUnionNc2, RtlFwPhyUnionUc2, RtlFwPhyUnionUc,
    RtlFwPhyUnionMisc: Result := FwPhyUnionBytes;
    RtlFwPhyStart: Result := FwPhyPatchKeyBytes;
    RtlFwPhySpeedUp: Result := FwPhySpeedUpBytes;
    RtlFwPhyVer: Result := FwPhyVerBytes;
    RtlFwPhyFixup: Result := FwPhyFixupBytes;
  else
    Result := FwBlockBytes;
  end;
end;

function Rtl8152CheckFirmware(Chip: PR8152; Data: PByte; Size: LongWord): LongInt;
var
  Flags: LongWord;
  Position, BlockType, BlockLength: LongWord;
  Block: PByte;

  function Has(Bit: LongWord): Boolean;
  begin
    Has := (Flags and (LongWord(1) shl Bit)) <> 0;
  end;

  procedure Mark(Bit: LongWord);
  begin
    Flags := Flags or (LongWord(1) shl Bit);
  end;

begin
  Flags := 0;
  if Size < FwHeaderBytes then
  begin
    ChipLog(Chip, 'file too small', 0);
    Exit(ErrorFault);
  end;
  Result := VerifyChecksum(Chip, Data, Size);
  if Result <> 0 then
    Exit;
  Result := ErrorFault;
  Position := FwHeaderBytes;
  while Position < Size do
  begin
    Block := @Data[Position];
    if Position + FwBlockBytes > Size then
      Exit;
    BlockType := Le32(Block, 0);
    BlockLength := Le32(Block, 4);
    if (BlockType <> RtlFwEnd) and ((BlockLength > Size - Position) or
       (Size - Position < BlockMinimum(BlockType))) then
    begin
      ChipLog(Chip, 'block past the end of the file, type ', BlockType);
      Exit;
    end;
    case BlockType of
      RtlFwEnd:
        begin
          if BlockLength <> FwBlockBytes then
            Exit;
          Break;
        end;
      RtlFwPla:
        begin
          if Has(FwFlagsPla) then
          begin
            ChipLog(Chip, 'multiple PLA firmware encountered', 0);
            Exit;
          end;
          if not IsFwMacOk(Chip, Block) then
          begin
            ChipLog(Chip, 'check PLA firmware failed', 0);
            Exit;
          end;
          Mark(FwFlagsPla);
        end;
      RtlFwUsb:
        begin
          if Has(FwFlagsUsb) then
          begin
            ChipLog(Chip, 'multiple USB firmware encountered', 0);
            Exit;
          end;
          if not IsFwMacOk(Chip, Block) then
          begin
            ChipLog(Chip, 'check USB firmware failed', 0);
            Exit;
          end;
          Mark(FwFlagsUsb);
        end;
      RtlFwPhyStart:
        begin
          if Has(FwFlagsStart) or Has(FwFlagsNc) or Has(FwFlagsNc1) or Has(FwFlagsNc2) or Has(FwFlagsUc2) or
             Has(FwFlagsUc) or Has(FwFlagsStop) then
          begin
            ChipLog(Chip, 'check PHY_START fail', 0);
            Exit;
          end;
          if BlockLength <> FwPhyPatchKeyBytes then
          begin
            ChipLog(Chip, 'Invalid length for PHY_START', 0);
            Exit;
          end;
          Mark(FwFlagsStart);
        end;
      RtlFwPhyStop:
        begin
          if Has(FwFlagsStop) or not Has(FwFlagsStart) then
          begin
            ChipLog(Chip, 'Check PHY_STOP fail', 0);
            Exit;
          end;
          if BlockLength <> FwBlockBytes then
          begin
            ChipLog(Chip, 'Invalid length for PHY_STOP', 0);
            Exit;
          end;
          Mark(FwFlagsStop);
        end;
      RtlFwPhyNc:
        begin
          if not Has(FwFlagsStart) or Has(FwFlagsStop) then
          begin
            ChipLog(Chip, 'check PHY_NC fail', 0);
            Exit;
          end;
          if Has(FwFlagsNc) then
          begin
            ChipLog(Chip, 'multiple PHY NC encountered', 0);
            Exit;
          end;
          if not IsFwPhyNcOk(Chip, Block) then
          begin
            ChipLog(Chip, 'check PHY NC firmware failed', 0);
            Exit;
          end;
          Mark(FwFlagsNc);
        end;
      RtlFwPhyUnionNc:
        begin
          if not Has(FwFlagsStart) or Has(FwFlagsNc1) or Has(FwFlagsNc2) or Has(FwFlagsUc2) or Has(FwFlagsUc) or
             Has(FwFlagsStop) then
          begin
            ChipLog(Chip, 'PHY_UNION_NC out of order', 0);
            Exit;
          end;
          if Has(FwFlagsNc) then
          begin
            ChipLog(Chip, 'multiple PHY_UNION_NC encountered', 0);
            Exit;
          end;
          if not IsFwPhyUnionOk(Chip, Block) then
          begin
            ChipLog(Chip, 'check PHY_UNION_NC failed', 0);
            Exit;
          end;
          Mark(FwFlagsNc);
        end;
      RtlFwPhyUnionNc1:
        begin
          if not Has(FwFlagsStart) or Has(FwFlagsNc2) or Has(FwFlagsUc2) or Has(FwFlagsUc) or Has(FwFlagsStop) then
          begin
            ChipLog(Chip, 'PHY_UNION_NC1 out of order', 0);
            Exit;
          end;
          if Has(FwFlagsNc1) then
          begin
            ChipLog(Chip, 'multiple PHY NC1 encountered', 0);
            Exit;
          end;
          if not IsFwPhyUnionOk(Chip, Block) then
          begin
            ChipLog(Chip, 'check PHY_UNION_NC1 failed', 0);
            Exit;
          end;
          Mark(FwFlagsNc1);
        end;
      RtlFwPhyUnionNc2:
        begin
          if not Has(FwFlagsStart) or Has(FwFlagsUc2) or Has(FwFlagsUc) or Has(FwFlagsStop) then
          begin
            ChipLog(Chip, 'PHY_UNION_NC2 out of order', 0);
            Exit;
          end;
          if Has(FwFlagsNc2) then
          begin
            ChipLog(Chip, 'multiple PHY NC2 encountered', 0);
            Exit;
          end;
          if not IsFwPhyUnionOk(Chip, Block) then
          begin
            ChipLog(Chip, 'check PHY_UNION_NC2 failed', 0);
            Exit;
          end;
          Mark(FwFlagsNc2);
        end;
      RtlFwPhyUnionUc2:
        begin
          if not Has(FwFlagsStart) or Has(FwFlagsUc) or Has(FwFlagsStop) then
          begin
            ChipLog(Chip, 'PHY_UNION_UC2 out of order', 0);
            Exit;
          end;
          if Has(FwFlagsUc2) then
          begin
            ChipLog(Chip, 'multiple PHY UC2 encountered', 0);
            Exit;
          end;
          if not IsFwPhyUnionOk(Chip, Block) then
          begin
            ChipLog(Chip, 'check PHY_UNION_UC2 failed', 0);
            Exit;
          end;
          Mark(FwFlagsUc2);
        end;
      RtlFwPhyUnionUc:
        begin
          if not Has(FwFlagsStart) or Has(FwFlagsStop) then
          begin
            ChipLog(Chip, 'PHY_UNION_UC out of order', 0);
            Exit;
          end;
          if Has(FwFlagsUc) then
          begin
            ChipLog(Chip, 'multiple PHY UC encountered', 0);
            Exit;
          end;
          if not IsFwPhyUnionOk(Chip, Block) then
          begin
            ChipLog(Chip, 'check PHY_UNION_UC failed', 0);
            Exit;
          end;
          Mark(FwFlagsUc);
        end;
      RtlFwPhyUnionMisc:
        if not IsFwPhyUnionOk(Chip, Block) then
        begin
          ChipLog(Chip, 'check RTL_FW_PHY_UNION_MISC failed', 0);
          Exit;
        end;
      RtlFwPhyFixup:
        if not IsFwPhyFixupOk(Chip, Block) then
        begin
          ChipLog(Chip, 'check PHY fixup failed', 0);
          Exit;
        end;
      RtlFwPhySpeedUp:
        begin
          if Has(FwFlagsSpeedUp) then
          begin
            ChipLog(Chip, 'multiple PHY firmware encountered', 0);
            Exit;
          end;
          if not IsFwPhySpeedUpOk(Chip, Block) then
          begin
            ChipLog(Chip, 'check PHY speed up failed', 0);
            Exit;
          end;
          Mark(FwFlagsSpeedUp);
        end;
      RtlFwPhyVer:
        begin
          if Has(FwFlagsStart) or Has(FwFlagsNc) or Has(FwFlagsNc1) or Has(FwFlagsNc2) or Has(FwFlagsUc2) or
             Has(FwFlagsUc) or Has(FwFlagsStop) then
          begin
            ChipLog(Chip, 'Invalid order to set PHY version', 0);
            Exit;
          end;
          if Has(FwFlagsVer) then
          begin
            ChipLog(Chip, 'multiple PHY version encountered', 0);
            Exit;
          end;
          if not IsFwPhyVerOk(Chip, Block) then
          begin
            ChipLog(Chip, 'check PHY version failed', 0);
            Exit;
          end;
          Mark(FwFlagsVer);
        end;
    else
      ChipLog(Chip, 'Unknown type is found: ', BlockType);
    end;
    { A block of length 0 would loop forever (Linux too); none is
      valid. }
    if Align8(BlockLength) = 0 then
      Exit;
    Inc(Position, Align8(BlockLength));
  end;
  if Has(FwFlagsStart) and not Has(FwFlagsStop) then
  begin
    ChipLog(Chip, 'without PHY_STOP', 0);
    Exit;
  end;
  Result := 0;
end;

{ --- Applying -------------------------------------------------------------------------- }

procedure RtlRamCodeSpeedUp(Chip: PR8152; Block: PByte; Wait: Boolean);
var
  Length, Size: LongWord;
  Data: PByte;
  Index: LongInt;
begin
  RtlResetOcpBase(Chip);
  if SramRead(Chip, SramGphyFwVer) >= Le16(Block, 10) then
    { The PHY firmware is the newest already. }
    Exit;
  Length := Le32(Block, 4);
  Dec(Length, Le16(Block, 8));
  Data := Block + Le16(Block, 8);
  if RtlPhyPatchRequest(Chip, True, Wait) <> 0 then
    Exit;
  while Length <> 0 do
  begin
    if Length < 2048 then
      Size := Length
    else
      Size := 2048;
    OcpWordSetBits(Chip, McuTypeUsb, UsbGphyCtrl, GphyPatchDone or BackupRestrore);
    GenericOcpWrite(Chip, Le16(Block, 12), $FF, Size, Data, McuTypeUsb);
    Inc(Data, Size);
    Dec(Length, Size);
    OcpWordSetBits(Chip, McuTypePla, PlaPolGpioCtrl, PolGphyPatch);
    Index := 0;
    while Index < 1000 do
    begin
      if (OcpReadWord(Chip, McuTypePla, PlaPolGpioCtrl) and PolGphyPatch) = 0 then
        Break;
      Inc(Index);
    end;
    if Index = 1000 then
    begin
      ChipLog(Chip, 'ram code speedup mode timeout', 0);
      Break;
    end;
  end;
  RtlResetOcpBase(Chip);
  RtlPhyPatchRequest(Chip, False, Wait);
  if SramRead(Chip, SramGphyFwVer) <> Le16(Block, 10) then
    ChipLog(Chip, 'ram code speedup mode fail', 0);
end;

{ rtl8152_fw_phy_ver: the version written (0: the PHY's is the newest,
  no PHY patch). }
function Rtl8152FwPhyVer(Chip: PR8152; Block: PByte): LongInt;
var
  Address, Version: Word;
begin
  Address := Le16(Block, 8);
  Version := Le16(Block, 10);
  RtlResetOcpBase(Chip);
  if SramRead(Chip, Address) >= Version then
    Exit(0);
  SramWrite(Chip, Address, Version);
  Result := Version;
end;

procedure Rtl8152FwPhyFixup(Chip: PR8152; Block: PByte);
var
  Address, Data, Setting: Word;
begin
  RtlResetOcpBase(Chip);
  Address := Le16(Block, 8);
  Setting := Le16(Block, 10);
  Data := OcpRegRead(Chip, Address);
  case Le16(Block, 12) of
    FwFixupAnd: Data := Data and Setting;
    FwFixupOr: Data := Data or Setting;
    FwFixupNot: Data := Data and not Setting;
    FwFixupXor: Data := Data xor Setting;
  else
    Exit;
  end;
  OcpRegWrite(Chip, Address, Data);
end;

procedure Rtl8152FwPhyUnionApply(Chip: PR8152; Block: PByte);
var
  Length, Count, Index: LongWord;
  Data: PByte;
begin
  RtlResetOcpBase(Chip);
  Count := Block[56];
  Index := 0;
  while Index < Count do
  begin
    SramWrite(Chip, Le16(Block, 12 + Index * 4), Le16(Block, 14 + Index * 4));
    Inc(Index);
  end;
  Length := Le32(Block, 4);
  Dec(Length, Le16(Block, 8));
  Count := Length div 2;
  Data := Block + Le16(Block, 8);
  OcpRegWrite(Chip, OcpSramAddr, Le16(Block, 10));
  Index := 0;
  while Index < Count do
  begin
    OcpRegWrite(Chip, OcpSramData, Le16(Data, Index * 2));
    Inc(Index);
  end;
  Count := Block[57];
  Index := 0;
  while Index < Count do
  begin
    SramWrite(Chip, Le16(Block, 20 + Index * 4), Le16(Block, 22 + Index * 4));
    Inc(Index);
  end;
  if (Block[57] <> 0) and (Le16(Block, 52) <> 0) then
    SramWrite(Chip, Le16(Block, 52), Le16(Block, 54));
end;

procedure Rtl8152FwPhyNcApply(Chip: PR8152; Block: PByte);
var
  ModeRegister, BpIndex: Word;
  Length, Index, Count: LongWord;
  Data: PByte;
begin
  RtlResetOcpBase(Chip);
  ModeRegister := Le16(Block, 20);
  SramWrite(Chip, ModeRegister, Le16(Block, 22));
  SramWrite(Chip, Le16(Block, 12), Le16(Block, 14));
  Length := Le32(Block, 4);
  Dec(Length, Le16(Block, 8));
  Count := Length div 2;
  Data := Block + Le16(Block, 8);
  OcpRegWrite(Chip, OcpSramAddr, Le16(Block, 10));
  Index := 0;
  while Index < Count do
  begin
    OcpRegWrite(Chip, OcpSramData, Le16(Data, Index * 2));
    Inc(Index);
  end;
  SramWrite(Chip, Le16(Block, 16), Le16(Block, 18));
  BpIndex := Le16(Block, 28);
  Count := Le16(Block, 30);
  Index := 0;
  while Index < Count do
  begin
    SramWrite(Chip, BpIndex, Le16(Block, 32 + Index * 2));
    Inc(BpIndex, 2);
    Inc(Index);
  end;
  SramWrite(Chip, ModeRegister, Le16(Block, 24));
end;

procedure Rtl8152FwMacApply(Chip: PR8152; Block: PByte);
var
  BpEnAddress, McuType, VersionRegister: Word;
  Length: LongWord;
  Data: PByte;
begin
  case Le32(Block, 0) of
    RtlFwPla: McuType := McuTypePla;
    RtlFwUsb: McuType := McuTypeUsb;
  else
    Exit;
  end;
  VersionRegister := Le16(Block, 60);
  if (VersionRegister <> 0) and (OcpReadByte(Chip, McuTypeUsb, VersionRegister) >= Block[62]) then
    { This firmware is the newest already. }
    Exit;
  RtlClearBp(Chip, McuType);
  { The MACDBG backup and restore, after clearing the PLA break points
    and before the PLA firmware. }
  if (Chip^.Version = RtlVer04) and (McuType = McuTypePla) and
     ((OcpReadWord(Chip, McuTypePla, PlaMacdbgPost) and DebugOe) = 0) then
  begin
    OcpWriteWord(Chip, McuTypePla, PlaMacdbgPre, DebugLtssm);
    OcpWriteWord(Chip, McuTypePla, PlaMacdbgPost, DebugLtssm);
  end;
  Length := Le32(Block, 4);
  Dec(Length, Le16(Block, 8));
  Data := Block + Le16(Block, 8);
  if GenericOcpWrite(Chip, Le16(Block, 10), $FF, Length, Data, McuType) < 0 then
  begin
    ChipLog(Chip, 'Write fw fail, type ', McuType);
    Exit;
  end;
  OcpWriteWord(Chip, McuType, Le16(Block, 12), Le16(Block, 14));
  if GenericOcpWrite(Chip, Le16(Block, 20), ByteEnDword, (LongWord(Le16(Block, 22)) shl 1 + 3) and not LongWord(3),
    Block + 24, McuType) < 0 then
  begin
    ChipLog(Chip, 'Write bp fail, type ', McuType);
    Exit;
  end;
  BpEnAddress := Le16(Block, 16);
  if BpEnAddress <> 0 then
    OcpWriteWord(Chip, McuType, BpEnAddress, Le16(Block, 18));
  if VersionRegister <> 0 then
    OcpWriteByte(Chip, McuTypeUsb, VersionRegister, Block[62]);
end;

procedure Rtl8152ApplyFirmware(Chip: PR8152; PowerCut: Boolean);
var
  Data, Block: PByte;
  Size, Position: LongWord;
  KeyAddress: Word;
  PatchPhy: LongInt;
  Index: LongInt;
begin
  Data := Chip^.Firmware.Data;
  Size := Chip^.Firmware.Size;
  if Data = nil then
    Exit;
  KeyAddress := 0;
  PatchPhy := 1;
  RunFirmwareHook(Chip, Chip^.Firmware.PreFirmware);
  Position := FwHeaderBytes;
  while Position < Size do
  begin
    Block := @Data[Position];
    case Le32(Block, 0) of
      RtlFwEnd:
        Break;
      RtlFwPla, RtlFwUsb:
        Rtl8152FwMacApply(Chip, Block);
      RtlFwPhyStart:
        if PatchPhy <> 0 then
        begin
          KeyAddress := Le16(Block, 8);
          RtlPreRamCode(Chip, KeyAddress, Le16(Block, 10), not PowerCut);
        end;
      RtlFwPhyStop:
        if PatchPhy <> 0 then
          RtlPostRamCode(Chip, KeyAddress, not PowerCut);
      RtlFwPhyNc:
        Rtl8152FwPhyNcApply(Chip, Block);
      RtlFwPhyVer:
        PatchPhy := Rtl8152FwPhyVer(Chip, Block);
      RtlFwPhyUnionNc, RtlFwPhyUnionNc1, RtlFwPhyUnionNc2, RtlFwPhyUnionUc2, RtlFwPhyUnionUc, RtlFwPhyUnionMisc:
        if PatchPhy <> 0 then
          Rtl8152FwPhyUnionApply(Chip, Block);
      RtlFwPhyFixup:
        if PatchPhy <> 0 then
          Rtl8152FwPhyFixup(Chip, Block);
      RtlFwPhySpeedUp:
        RtlRamCodeSpeedUp(Chip, Block, not PowerCut);
    end;
    Inc(Position, Align8(Le32(Block, 4)));
  end;
  RunFirmwareHook(Chip, Chip^.Firmware.PostFirmware);
  RtlResetOcpBase(Chip);
  for Index := 0 to FirmwareVersionBytes - 2 do
    Chip^.Firmware.Version[Index] := Char(Data[Sha256DigestBytes + Index]);
  Chip^.Firmware.Version[FirmwareVersionBytes - 1] := #0;
  ChipLog(Chip, 'firmware loaded', 0);
end;

end.
