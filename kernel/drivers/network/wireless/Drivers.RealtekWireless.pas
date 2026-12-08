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

  Translated in part from Linux's rtw89 driver
  (drivers/net/wireless/realtek/rtw89), dual licensed GPL-2.0 OR
  BSD-3-Clause, used here under its BSD licence:

  Copyright (c) 2019-2025 Realtek Corporation
  All rights reserved.

  Redistribution and use in source and binary forms, with or without
  modification, are permitted provided that the following conditions
  are met:

  1. Redistributions of source code must retain the above copyright
     notice, this list of conditions and the following disclaimer.
  2. Redistributions in binary form must reproduce the above copyright
     notice, this list of conditions and the following disclaimer in the
     documentation and/or other materials provided with the distribution.
  3. Neither the name of the copyright holder nor the names of its
     contributors may be used to endorse or promote products derived
     from this software without specific prior written permission.

  THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
  "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
  LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
  A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
  HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
  SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
  LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
  DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
  THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
  (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
  OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
}

{
  Realtek 802.11ax PCIe adapters of the rtw89 family: RTL8852AE
  (10ec:8852, a85a), RTL8852BE (10ec:b852, b85b), RTL8852CE (10ec:c852),
  and RTL8922AE (10ec:8922, 892b) recognized.

  What this first stage does, as rtw89's probe does (pci.c, core.c,
  mac.c, efuse.c, rtw8852b.c): maps BAR 2, reads the chip version
  (R_AX_SYS_CFG1), powers the MAC on (the RTL8852B's power-on function:
  the switching regulators, the power state machine, the crystal's
  serial interface, isolation, the DMAC and CMAC functions), dumps the
  efuse and decodes its logical map for the MAC address and the RFE
  type, then loads the firmware (rtw89/rtwNNNNx_fw-N.bin, the highest
  format first), selects the image for the chip version and parses its
  sections, and checks the BB and RF register tables the file carries
  (walked for the chip's RFE type and CV, as they will be written).
  Everything is logged; the adapter is powered off again.

  Not done yet (TODO.md): the DLE and HFC quotas, the PCIe rings, the
  firmware download over H2C, the BB/RF initialisation and calibration
  (RFK), the H2C/C2H command channel, scans, joining, the data path -
  so no wlan adapter is registered for these chips yet. The power-on of
  the RTL8852AE and RTL8852CE is not translated; for them (and the
  RTL8922AE, an 802.11be chip) only the firmware file is checked.

  Boot options: rtw89.disable=1 (leave them alone), rtw89.poweron=0
  (do not power the chip on: no efuse, only the firmware file).
}
unit Drivers.RealtekWireless;

{$mode objfpc}
{$pointermath on}

interface

{ Probes every supported adapter; how many were found. }
function InitializeRealtekWirelessAdapters: Integer;

implementation

uses
  Runtime.Memory,
  Runtime.Atomic,
  Memory.KernelHeap,
  Memory.DeviceMapping,
  Kernel.Options,
  Kernel.Scheduler,
  Io.Pci,
  Io.Firmware,
  IntelWireless.Bytes,
  RealtekWireless.Registers,
  RealtekWireless.Models,
  RealtekWireless.FirmwareFile,
  RealtekWireless.PhyTables,
  Debug.Output;

type
  PRealtekAdapter = ^TRealtekAdapter;
  TRealtekAdapter = record
    Pci: PPciDevice;
    Model: PRealtekModel;
    Registers: PByte;
    Cv: Byte;
    PoweredOn: Boolean;
    EfuseValid: Boolean;
    RfeType: Byte;
    Address: array[0..5] of Byte;
    Format: Integer;
    FirmwareName: array[0..63] of Char;
  end;

procedure Say(Adapter: PRealtekAdapter; Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('rtw89');
  DebugWriteHex(Adapter^.Pci^.Bus, 2);
  DebugWrite(':');
  DebugWriteHex(Adapter^.Pci^.Device, 2);
  DebugWrite('.');
  DebugWriteDecimal(Adapter^.Pci^.FunctionNumber);
  DebugWrite(' 10ec:');
  DebugWriteHex(Adapter^.Pci^.DeviceId, 4);
  DebugWrite(': ');
  DebugWrite(Text);
end;

procedure SayEnd;
begin
  DebugWriteLine('');
  DebugEndMessage;
end;

function PowerOnDisabled: Boolean;
var
  Value: array[0..7] of Char;
begin
  Result := GetKernelOptionValue('rtw89.poweron', @Value[0], SizeOf(Value)) and
    ((Value[0] = '0') or ((Value[0] = 'o') and (Value[1] = 'f')));
end;

{ --- Register access ---------------------------------------------------- }

function Read32(Adapter: PRealtekAdapter; Offset: LongWord): LongWord;
begin
  Result := PLongWord(Adapter^.Registers + Offset)^;
  FullMemoryBarrier;
end;

function Read16(Adapter: PRealtekAdapter; Offset: LongWord): Word;
begin
  Result := PWord(Adapter^.Registers + Offset)^;
  FullMemoryBarrier;
end;

function Read8(Adapter: PRealtekAdapter; Offset: LongWord): Byte;
begin
  Result := PByte(Adapter^.Registers + Offset)^;
  FullMemoryBarrier;
end;

procedure Write32(Adapter: PRealtekAdapter; Offset, Value: LongWord);
begin
  FullMemoryBarrier;
  PLongWord(Adapter^.Registers + Offset)^ := Value;
end;

procedure Write16(Adapter: PRealtekAdapter; Offset: LongWord; Value: Word);
begin
  FullMemoryBarrier;
  PWord(Adapter^.Registers + Offset)^ := Value;
end;

procedure Write8(Adapter: PRealtekAdapter; Offset: LongWord; Value: Byte);
begin
  FullMemoryBarrier;
  PByte(Adapter^.Registers + Offset)^ := Value;
end;

procedure Set32(Adapter: PRealtekAdapter; Offset, Bits: LongWord);
begin
  Write32(Adapter, Offset, Read32(Adapter, Offset) or Bits);
end;

procedure Clear32(Adapter: PRealtekAdapter; Offset, Bits: LongWord);
begin
  Write32(Adapter, Offset, Read32(Adapter, Offset) and not Bits);
end;

procedure Set8(Adapter: PRealtekAdapter; Offset: LongWord; Bits: Byte);
begin
  Write8(Adapter, Offset, Read8(Adapter, Offset) or Bits);
end;

procedure Clear8(Adapter: PRealtekAdapter; Offset: LongWord; Bits: Byte);
begin
  Write8(Adapter, Offset, Read8(Adapter, Offset) and not Bits);
end;

function LowestBit(Mask: LongWord): Integer;
begin
  Result := 0;
  while (Mask <> 0) and ((Mask and 1) = 0) do
  begin
    Mask := Mask shr 1;
    Inc(Result);
  end;
end;

{ rtw89_write32_mask: the field under Mask set to Value. }
procedure WriteMask32(Adapter: PRealtekAdapter; Offset, Mask, Value: LongWord);
begin
  Write32(Adapter, Offset, (Read32(Adapter, Offset) and not Mask) or ((Value shl LowestBit(Mask)) and Mask));
end;

procedure WriteMask16(Adapter: PRealtekAdapter; Offset: LongWord; Mask, Value: Word);
begin
  Write16(Adapter, Offset, (Read16(Adapter, Offset) and not Mask) or ((Value shl LowestBit(Mask)) and Mask));
end;

function ReadMask32(Adapter: PRealtekAdapter; Offset, Mask: LongWord): LongWord;
begin
  Result := (Read32(Adapter, Offset) and Mask) shr LowestBit(Mask);
end;

function PollSet32(Adapter: PRealtekAdapter; Offset, Bits: LongWord; Milliseconds: Integer): Boolean;
var
  Waited: Integer;
begin
  Waited := 0;
  repeat
    if (Read32(Adapter, Offset) and Bits) = Bits then
      Exit(True);
    SleepMilliseconds(1);
    Inc(Waited);
  until Waited >= Milliseconds;
  Result := (Read32(Adapter, Offset) and Bits) = Bits;
end;

function PollClear32(Adapter: PRealtekAdapter; Offset, Bits: LongWord; Milliseconds: Integer): Boolean;
var
  Waited: Integer;
begin
  Waited := 0;
  repeat
    if (Read32(Adapter, Offset) and Bits) = 0 then
      Exit(True);
    SleepMilliseconds(1);
    Inc(Waited);
  until Waited >= Milliseconds;
  Result := (Read32(Adapter, Offset) and Bits) = 0;
end;

{ rtw89_mac_write_xtal_si_ax: a write through the crystal's serial
  interface. }
function WriteXtal(Adapter: PRealtekAdapter; Offset, Value, Mask: Byte): Boolean;
begin
  Write32(Adapter, RegWlanXtalSiCtrl, LongWord(Offset) or (LongWord(Value) shl 8) or (LongWord(Mask) shl 16) or
    (LongWord(XtalSiNormalWrite) shl 24) or BitWlXtalSiCmdPoll);
  Result := PollClear32(Adapter, RegWlanXtalSiCtrl, BitWlXtalSiCmdPoll, 50);
  if not Result then
  begin
    Say(Adapter, 'the crystal''s serial interface did not answer, offset 0x');
    DebugWriteHex(Offset, 2);
    SayEnd;
  end;
end;

{ --- Power ------------------------------------------------------------------- }

{ rtw8852b_pwr_on_func, after rtw89_mac_reset_pwr_state_ax. }
function PowerOn8852b(Adapter: PRealtekAdapter): Boolean;
begin
  Result := False;
  if ReadMask32(Adapter, RegIcPwrState, BitWlmacPwrSteMask) = MacAxMacOn then
  begin
    Say(Adapter, 'the MAC was already powered on (by the firmware before us)');
    SayEnd;
    Exit;
  end;
  if Adapter^.RfeType = 5 then
    Write16(Adapter, RegSpsAnaOnCtrl2, Rtl8852bRfe05SpsAna);
  Clear32(Adapter, RegSysPwCtrl, BitAfsmWlsusEn or BitAfsmPcieSusEn);
  Set32(Adapter, RegSysPwCtrl, BitDisWlbtPdnsusenSopc);
  Set32(Adapter, RegWllpsCtrl, BitDisWlbtLpsenLopc);
  Clear32(Adapter, RegSysPwCtrl, BitApdmHpdn);
  Clear32(Adapter, RegSysPwCtrl, BitApfmSwlps);
  if not PollSet32(Adapter, RegSysPwCtrl, BitRdySyspwr, 20) then
    Exit;
  Set32(Adapter, RegAfeLdoCtrl, BitAonOffPcEn);
  if not PollSet32(Adapter, RegAfeLdoCtrl, BitAonOffPcEn, 20) then
    Exit;
  { rtw8852b_pwr_sps_dig_off. }
  if Adapter^.RfeType = 5 then
  begin
    WriteMask32(Adapter, RegSpsDigOffCtrl0, BitC1L1Mask, 1);
    WriteMask32(Adapter, RegSpsDigOffCtrl0, BitC2L1Mask, 1);
    WriteMask32(Adapter, RegSpsDigOffCtrl0, BitC3L1Mask, 2);
    WriteMask32(Adapter, RegSpsDigOffCtrl0, BitR1L1Mask, 1);
  end
  else
  begin
    WriteMask32(Adapter, RegSpsDigOffCtrl0, BitC1L1Mask, 1);
    WriteMask32(Adapter, RegSpsDigOffCtrl0, BitC3L1Mask, 3);
  end;
  Set32(Adapter, RegSysPwCtrl, BitEnWlon);
  Set32(Adapter, RegSysPwCtrl, BitApfnOnmac);
  if not PollClear32(Adapter, RegSysPwCtrl, BitApfnOnmac, 20) then
    Exit;
  Set8(Adapter, RegPlatformEnable, BitPlatformEn);
  Clear8(Adapter, RegPlatformEnable, BitPlatformEn);
  Set8(Adapter, RegPlatformEnable, BitPlatformEn);
  Clear8(Adapter, RegPlatformEnable, BitPlatformEn);
  Set8(Adapter, RegPlatformEnable, BitPlatformEn);
  Clear32(Adapter, RegSysSdioCtrl, BitPcieCalibEnV1);
  Set32(Adapter, RegSysAdiePadPwrCtrl, BitSymPadpdnWlPta1p3);
  if not WriteXtal(Adapter, XtalSiAnaparWl, XtalSiGndShdnWl, XtalSiGndShdnWl) then
    Exit;
  Set32(Adapter, RegSysAdiePadPwrCtrl, BitSymPadpdnWlRfc1p3);
  if not WriteXtal(Adapter, XtalSiAnaparWl, XtalSiShdnWl, XtalSiShdnWl) or
    not WriteXtal(Adapter, XtalSiAnaparWl, XtalSiOffWei, XtalSiOffWei) or
    not WriteXtal(Adapter, XtalSiAnaparWl, XtalSiOffEi, XtalSiOffEi) or
    not WriteXtal(Adapter, XtalSiAnaparWl, 0, XtalSiRfc2rf) or
    not WriteXtal(Adapter, XtalSiAnaparWl, XtalSiPonWei, XtalSiPonWei) or
    not WriteXtal(Adapter, XtalSiAnaparWl, XtalSiPonEi, XtalSiPonEi) or
    not WriteXtal(Adapter, XtalSiAnaparWl, 0, XtalSiSram2rfc) or
    not WriteXtal(Adapter, XtalSiSramCtrl, 0, XtalSiSramDis) or
    not WriteXtal(Adapter, XtalSiXtalXmd2, 0, XtalSiLdoLps) or
    not WriteXtal(Adapter, XtalSiXtalXmd4, 0, XtalSiLpsCap) then
    Exit;
  Set32(Adapter, RegPmcDbgCtrl2, BitSysonDisPmcrAxWrmsk);
  Set32(Adapter, RegSysIsoCtrl, BitIsoEb2core);
  Clear32(Adapter, RegSysIsoCtrl, BitPwcEv2efB15);
  SleepMilliseconds(1);
  Clear32(Adapter, RegSysIsoCtrl, BitPwcEv2efB14);
  Clear32(Adapter, RegPmcDbgCtrl2, BitSysonDisPmcrAxWrmsk);
  { Not before the efuse is read (no power calibration known): the
    defaults of the regulator, as rtw89 for an unread or uncalibrated
    efuse. }
  if Adapter^.EfuseValid then
  begin
    WriteMask32(Adapter, RegSpsDigOnCtrl0, BitVolL1Mask, $9);
    WriteMask32(Adapter, RegSpsDigOnCtrl0, BitVrefpfmLMask, $A);
    if Adapter^.Cv = ChipVersionCbv then
    begin
      Set32(Adapter, RegPmcDbgCtrl2, BitSysonDisPmcrAxWrmsk);
      WriteMask16(Adapter, RegHciLdoCtrl, BitRAxVadjMask, $A);
      Clear32(Adapter, RegPmcDbgCtrl2, BitSysonDisPmcrAxWrmsk);
    end;
  end;
  Set32(Adapter, RegDmacFuncEn, DmacFunctions);
  Set32(Adapter, RegCmacFuncEn, CmacFunctions);
  WriteMask32(Adapter, RegEecsEeskFuncSel, BitPinmuxEeskFuncSelMask, PinmuxEeskFuncSelBtLog);
  Result := True;
end;

{ rtw8852b_pwr_off_func (PCIe). }
procedure PowerOff8852b(Adapter: PRealtekAdapter);
const
  XtalSiWlRfcS0 = $80;
  XtalSiRf00 = $1;
  XtalSiWlRfcS1 = $81;
  XtalSiRf10 = $1;
  RegWlrfCtrl = $2F0;
  BitAfcAfedig = $20000;
  RegSysFuncEn = $2;
  BitFenBbResets = $2 or $1;
  BitApfmOffmac = $200;
  SwLpsOption = $1A0B2;
  RegSysSwrCtrl1 = $10;
  BitSymCtrlSpsPwmfreq = $400;
  BitRegZcdcHMask = $60000;
begin
  Adapter^.PoweredOn := False;
  if Adapter^.RfeType = 5 then
    Write16(Adapter, RegSpsAnaOnCtrl2, Rtl8852bRfe05SpsAna);
  if not WriteXtal(Adapter, XtalSiAnaparWl, XtalSiRfc2rf, XtalSiRfc2rf) or
    not WriteXtal(Adapter, XtalSiAnaparWl, 0, XtalSiOffEi) or
    not WriteXtal(Adapter, XtalSiAnaparWl, 0, XtalSiOffWei) or
    not WriteXtal(Adapter, XtalSiWlRfcS0, 0, XtalSiRf00) or
    not WriteXtal(Adapter, XtalSiWlRfcS1, 0, XtalSiRf10) or
    not WriteXtal(Adapter, XtalSiAnaparWl, XtalSiSram2rfc, XtalSiSram2rfc) or
    not WriteXtal(Adapter, XtalSiAnaparWl, 0, XtalSiPonEi) or
    not WriteXtal(Adapter, XtalSiAnaparWl, 0, XtalSiPonWei) then
    Exit;
  Set32(Adapter, RegSysPwCtrl, BitEnWlon);
  Clear32(Adapter, RegWlrfCtrl, BitAfcAfedig);
  Clear8(Adapter, RegSysFuncEn, BitFenBbResets);
  Clear32(Adapter, RegSysAdiePadPwrCtrl, BitSymPadpdnWlRfc1p3);
  if not WriteXtal(Adapter, XtalSiAnaparWl, 0, XtalSiShdnWl) then
    Exit;
  Clear32(Adapter, RegSysAdiePadPwrCtrl, BitSymPadpdnWlPta1p3);
  if not WriteXtal(Adapter, XtalSiAnaparWl, 0, XtalSiGndShdnWl) then
    Exit;
  Set32(Adapter, RegSysPwCtrl, BitApfmOffmac);
  if not PollClear32(Adapter, RegSysPwCtrl, BitApfmOffmac, 20) then
    Exit;
  Write32(Adapter, RegWllpsCtrl, SwLpsOption);
  Set32(Adapter, RegSysSwrCtrl1, BitSymCtrlSpsPwmfreq);
  WriteMask32(Adapter, RegSpsDigOnCtrl0, BitRegZcdcHMask, $3);
  Set32(Adapter, RegSysPwCtrl, BitApfmSwlps);
end;

{ --- Efuse -------------------------------------------------------------------- }

{ rtw89_dump_physical_efuse_map_ddv. }
function DumpEfuse(Adapter: PRealtekAdapter; Map: PByte; Bytes: Integer): Boolean;
var
  Address, Waited: Integer;
  Control: LongWord;
begin
  Result := False;
  Set8(Adapter, RegPmcDbgCtrl2, BitSysonDisPmcrAxWrmsk);
  Write16(Adapter, RegSysIsoCtrl, Read16(Adapter, RegSysIsoCtrl) or BitPwcEv2efB14);
  SleepMilliseconds(1);
  Write16(Adapter, RegSysIsoCtrl, Read16(Adapter, RegSysIsoCtrl) or BitPwcEv2efB15);
  Write16(Adapter, RegSysIsoCtrl, Read16(Adapter, RegSysIsoCtrl) and not BitIsoEb2core);
  if (Adapter^.Model^.Chip = ChipRtl8852b) and (Adapter^.Cv = ChipVersionCav) then
    Set32(Adapter, RegEfuseCtrl1V1, BitEfBurst);
  for Address := 0 to Bytes - 1 do
  begin
    Write32(Adapter, RegEfuseCtrl, (LongWord(Address) shl 16) and BitEfAddrMask);
    Waited := 0;
    repeat
      Control := Read32(Adapter, RegEfuseCtrl);
      Inc(Waited);
    until ((Control and BitEfRdy) <> 0) or (Waited > 100000);
    if (Control and BitEfRdy) = 0 then
      Exit;
    Map[Address] := Control and $FF;
  end;
  if (Adapter^.Model^.Chip = ChipRtl8852b) and (Adapter^.Cv = ChipVersionCav) then
    Clear32(Adapter, RegEfuseCtrl1V1, BitEfBurst);
  Write16(Adapter, RegSysIsoCtrl, Read16(Adapter, RegSysIsoCtrl) or BitIsoEb2core);
  Write16(Adapter, RegSysIsoCtrl, Read16(Adapter, RegSysIsoCtrl) and not BitPwcEv2efB15);
  SleepMilliseconds(1);
  Write16(Adapter, RegSysIsoCtrl, Read16(Adapter, RegSysIsoCtrl) and not BitPwcEv2efB14);
  Clear8(Adapter, RegPmcDbgCtrl2, BitSysonDisPmcrAxWrmsk);
  Result := True;
end;

procedure ReadEfuse(Adapter: PRealtekAdapter);
var
  Physical, Logical: PByte;
  Index: Integer;
begin
  Physical := AllocateKernelMemory(Adapter^.Model^.PhysicalEfuseBytes);
  Logical := AllocateKernelMemory(Adapter^.Model^.LogicalEfuseBytes);
  if (Physical = nil) or (Logical = nil) then
    Exit;
  if (Read16(Adapter, RegSysWlEfuseCtrl) and BitAutoloadSus) = 0 then
  begin
    Say(Adapter, 'the efuse autoload did not finish');
    SayEnd;
  end;
  if DumpEfuse(Adapter, Physical, Adapter^.Model^.PhysicalEfuseBytes) and
    DecodeLogicalEfuse(Physical, Adapter^.Model^.PhysicalEfuseBytes, Adapter^.Model^.SecureControlEfuseBytes,
    Logical, Adapter^.Model^.LogicalEfuseBytes) then
  begin
    for Index := 0 to 5 do
      Adapter^.Address[Index] := Logical[EfuseMacAddressOffset + Index];
    Adapter^.RfeType := Logical[EfuseRfeTypeOffset];
    Adapter^.EfuseValid := True;
    Say(Adapter, 'efuse: MAC address ');
    for Index := 0 to 5 do
    begin
      if Index > 0 then
        DebugWrite(':');
      DebugWriteHex(Adapter^.Address[Index], 2);
    end;
    DebugWrite(', RFE type ');
    DebugWriteDecimal(Adapter^.RfeType);
    SayEnd;
  end
  else
  begin
    Say(Adapter, 'the efuse could not be read');
    SayEnd;
  end;
  FreeKernelMemory(Physical);
  FreeKernelMemory(Logical);
end;

{ --- Firmware ------------------------------------------------------------------ }

procedure CountWrite(Context: Pointer; Address, Data: LongWord);
begin
end;

procedure CheckFirmware(Adapter: PRealtekAdapter; Data: PByte; Size: QWord);
var
  Firmware: TRealtekFirmware;
  Image: TRealtekImage;
  ImageType: Byte;
  Index, Count, Path, Written: Integer;
  Pairs: PByte;
begin
  if not ParseRealtekContainer(Data, Size, Firmware) then
  begin
    Say(Adapter, 'the firmware file is not a valid container');
    SayEnd;
    Exit;
  end;
  ImageType := FirmwareTypeNormal;
  if Adapter^.Model^.PreferCeImage and SelectRealtekImage(Data, Size, FirmwareTypeNormalCe, Adapter^.Cv, Image) then
    ImageType := FirmwareTypeNormalCe
  else
    SelectRealtekImage(Data, Size, FirmwareTypeNormal, Adapter^.Cv, Image);
  Say(Adapter, 'firmware ');
  DebugWrite(@Adapter^.FirmwareName[0]);
  if Image.Valid then
  begin
    DebugWrite(': image ');
    DebugWriteDecimal(ImageType);
    DebugWrite(' for CV ');
    DebugWriteDecimal(Image.Cv);
    DebugWrite(', version ');
    DebugWriteDecimal(Image.Major);
    DebugWrite('.');
    DebugWriteDecimal(Image.Minor);
    DebugWrite('.');
    DebugWriteDecimal(Image.SubVersion);
    DebugWrite('.');
    DebugWriteDecimal(Image.SubIndex);
    DebugWrite(', ');
    DebugWriteDecimal(Image.SectionCount);
    DebugWrite(' sections, ');
    DebugWriteDecimal(Firmware.ElementCount);
    DebugWrite(' elements');
  end
  else
  begin
    DebugWrite(': no usable image (');
    if Image.Problem <> nil then
      DebugWrite(Image.Problem);
    DebugWrite(')');
  end;
  SayEnd;
  for Index := 0 to Firmware.ElementCount - 1 do
    if RegisterTableOf(Firmware.Elements[Index], Pairs, Count, Path) then
    begin
      Say(Adapter, 'register table ');
      DebugWriteDecimal(Firmware.Elements[Index].Identifier);
      if Path >= 0 then
      begin
        DebugWrite(' (RF path ');
        DebugWriteDecimal(Path);
        DebugWrite(')');
      end;
      DebugWrite(': ');
      DebugWriteDecimal(Count);
      DebugWrite(' pairs');
      if WalkPhyTable(Pairs, Count, Adapter^.RfeType, Adapter^.Cv, @CountWrite, nil, Written) then
      begin
        DebugWrite(', ');
        DebugWriteDecimal(Written);
        DebugWrite(' writes for RFE ');
        DebugWriteDecimal(Adapter^.RfeType);
      end
      else
        DebugWrite(', no variant for this RFE type and CV');
      SayEnd;
    end;
end;

procedure RequestNextFirmware(Adapter: PRealtekAdapter); forward;

procedure FirmwareArrived(Context: Pointer; Data: PByte; Size: QWord);
var
  Adapter: PRealtekAdapter;
begin
  Adapter := PRealtekAdapter(Context);
  if Data = nil then
  begin
    Dec(Adapter^.Format);
    if Adapter^.Format >= 0 then
    begin
      RequestNextFirmware(Adapter);
      Exit;
    end;
    Say(Adapter, 'no firmware found (');
    DebugWrite(Adapter^.Model^.FirmwareBase);
    DebugWrite('*.bin in /lib/firmware; make wifi-firmware, then make system-disk)');
    SayEnd;
    Exit;
  end;
  CheckFirmware(Adapter, Data, Size);
  FreeKernelMemory(Data);
  Say(Adapter, 'stage one done; this driver does not run the chip yet (see docs/Architecture.md, "Realtek Wi-Fi")');
  SayEnd;
end;

procedure RequestNextFirmware(Adapter: PRealtekAdapter);
begin
  RealtekFirmwareName(Adapter^.Model^, Adapter^.Format, @Adapter^.FirmwareName[0]);
  RequestFirmware(@Adapter^.FirmwareName[0], @FirmwareArrived, Adapter);
end;

{ --- Probing ------------------------------------------------------------------------ }

function StartAdapter(Pci: PPciDevice; Model: PRealtekModel): Boolean;
var
  Adapter: PRealtekAdapter;
  Bar: TPciBar;
begin
  Result := False;
  Adapter := AllocateZeroedKernelMemory(SizeOf(TRealtekAdapter));
  if Adapter = nil then
    Exit;
  Adapter^.Pci := Pci;
  Adapter^.Model := Model;
  if not PciReadBar(Pci, 2, Bar) or Bar.IsIoPort then
  begin
    Say(Adapter, 'no memory BAR 2');
    SayEnd;
    Exit;
  end;
  PciEnableDevice(Pci, True);
  Adapter^.Registers := MapDeviceMemory(Bar.PhysicalAddress, Bar.SizeInBytes);
  if Adapter^.Registers = nil then
    Exit;
  Adapter^.Cv := ReadMask32(Adapter, RegSysCfg1, BitChipVerMask);
  if (Model^.Chip = ChipRtl8852a) and (Adapter^.Cv <= ChipVersionCbv) then
    if Read32(Adapter, RegGpio07FuncSel) = RegisterDead then
      Adapter^.Cv := ChipVersionCav
    else
      Adapter^.Cv := ChipVersionCbv;
  Say(Adapter, Model^.Name);
  DebugWrite(', chip version ');
  DebugWriteDecimal(Adapter^.Cv);
  DebugWrite(' (CV ');
  DebugWriteCharacter(Char(Ord('A') + Adapter^.Cv));
  DebugWrite('), subsystem ');
  DebugWriteHex(PciRead16(Pci, $2C), 4);
  DebugWrite(':');
  DebugWriteHex(PciRead16(Pci, $2E), 4);
  SayEnd;
  if Model^.PowerOnTranslated and not PowerOnDisabled then
  begin
    if PowerOn8852b(Adapter) then
    begin
      Adapter^.PoweredOn := True;
      Say(Adapter, 'MAC powered on');
      SayEnd;
      ReadEfuse(Adapter);
      PowerOff8852b(Adapter);
    end
    else
    begin
      Say(Adapter, 'the power-on sequence did not complete (send this log)');
      SayEnd;
    end;
  end
  else if not Model^.PowerOnTranslated then
  begin
    Say(Adapter, 'the power-on sequence of this chip is not translated yet; only the firmware file is checked');
    SayEnd;
  end;
  Adapter^.Format := Model^.FirmwareFormatMaximum;
  RequestNextFirmware(Adapter);
  Result := True;
end;

function InitializeRealtekWirelessAdapters: Integer;
var
  Index: Integer;
  Pci: PPciDevice;
  Model: PRealtekModel;
begin
  Result := 0;
  for Index := 0 to PciDeviceCount - 1 do
  begin
    Pci := PciDeviceAt(Index);
    if Pci^.VendorId <> RealtekVendorId then
      Continue;
    Model := FindRealtekModel(Pci^.DeviceId);
    if Model = nil then
      Continue;
    if KernelOptionIsSet('rtw89.disable') then
    begin
      DebugBeginMessage;
      DebugWriteTag('rtw89');
      DebugWrite('10ec:');
      DebugWriteHex(Pci^.DeviceId, 4);
      DebugWriteLine(' left alone (rtw89.disable)');
      DebugEndMessage;
      Continue;
    end;
    if StartAdapter(Pci, Model) then
      Inc(Result);
  end;
end;

end.
