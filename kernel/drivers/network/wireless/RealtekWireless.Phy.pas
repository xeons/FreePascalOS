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
  The baseband and RF of a Realtek 802.11ax chip (rtw89's phy.c and
  rtw8852b.c): BB registers at 0x10000 of BAR 2, RF registers directly
  (the address's bit 16) or through the software serial interface
  (rtw89_phy_write_rf_v1/read_rf_v1), and the initialisation
  rtw89_core_start does with the register tables of the firmware file:
  the BB reset around the BB table (rtw89_chip_reset_bb_rf,
  rtw89_phy_init_bb_reg, rtw8852b_bb_reset), the RF tables per path with
  the registers above 0x100 told to the firmware (rtw89_phy_init_rf_reg,
  rtw89_phy_config_rf_reg_v1, rtw89_fw_h2c_rf_reg), the NCTL block and
  its table (rtw89_phy_init_rf_nctl), the parts of bb_sethw that need
  no gain tables.

  Not translated yet: the BB gain table's parse (RSSI compensation),
  the channel set-up (set_channel_mac/bb/rf), TX power, DIG, CFO, EDCCA
  and the calibrations (RFK).
}
unit RealtekWireless.Phy;

{$mode objfpc}
{$pointermath on}

interface

uses
  RealtekWireless.Device,
  RealtekWireless.FirmwareFile;

const
  BbBase = $10000;

procedure BbWrite32(Device: PRealtekDevice; Address, Value: LongWord);
function BbRead32(Device: PRealtekDevice; Address: LongWord): LongWord;
procedure BbWriteMask32(Device: PRealtekDevice; Address, Mask, Value: LongWord);
function BbReadMask32(Device: PRealtekDevice; Address, Mask: LongWord): LongWord;
function RfWrite(Device: PRealtekDevice; Path: Integer; Address, Mask, Value: LongWord): Boolean;
function RfRead(Device: PRealtekDevice; Path: Integer; Address, Mask: LongWord): LongWord;
{ The BB, RF and NCTL tables of the firmware file written; False when a
  table is missing or has no variant for the chip. }
function InitializePhy(Device: PRealtekDevice; const Firmware: TRealtekFirmware): Boolean;

implementation

uses
  Memory.KernelHeap,
  Kernel.Scheduler,
  IntelWireless.Bytes,
  RealtekWireless.Registers,
  RealtekWireless.Models,
  RealtekWireless.Descriptors,
  RealtekWireless.PhyTables,
  RealtekWireless.Mac,
  RealtekWireless.Commands,
  RealtekWireless.EfuseData,
  RealtekWireless.TransmitPower,
  Debug.Output;

const
  RfBase: array[0..1] of LongWord = ($E000, $F000);
  RfRegisterMask = $FFFFF;
  RfAddressDirect = $10000;
  InvalidRfData = $FFFFFFFF;
  BypassData = $BABECAFE;

  RegSwsi = $174C;
  BitSwsiWriteBusy = $1000000;
  BitSwsiReadBusy = $2000000;
  BitSwsiReadDone = $4000000;
  RegSwsiData = $370;
  RegSwsiBitMask = $374;
  RegSwsiReadAddress = $378;

  RegIoqIqkDpk = $C60;
  RegGntBtWeightEnable = $C6C;
  RegPath0Reset = $58AC;
  RegPath1Reset = $78AC;
  RegNctlConfig = $8000;
  RegNctlPoll = $8080;

  RegS0HwSiDisable = $1200;
  RegS1HwSiDisable = $3200;
  BitHwSiDisableTrigger = $70000000;
  RegResetAsync = $704;
  BitResetAsyncAll = $2;
  RegPath0TxPowerReset = $58DC;
  RegPath1TxPowerReset = $78DC;
  BitTxPowerResetManual = $40000000;
  RegPath0TssiTrack = $5818;
  RegPath1TssiTrack = $7818;
  BitTssiTrackEnable = $40000000;

  { H2C classes of the RF register lists (H2C_CAT_OUTSRC). }
  ClassRfRegistersA = 8;
  ClassRfRegistersB = 9;
  RfPageEntries = 500;
  RfPages = 3;

type
  TRfWalk = record
    Device: PRealtekDevice;
    Path: Integer;
    Count: Integer;
    Entries: PLongWord;
  end;
  PRfWalk = ^TRfWalk;

procedure BbWrite32(Device: PRealtekDevice; Address, Value: LongWord);
begin
  Write32(Device, Address + BbBase, Value);
end;

function BbRead32(Device: PRealtekDevice; Address: LongWord): LongWord;
begin
  Result := Read32(Device, Address + BbBase);
end;

procedure BbWriteMask32(Device: PRealtekDevice; Address, Mask, Value: LongWord);
begin
  WriteMask32(Device, Address + BbBase, Mask, Value);
end;

function BbReadMask32(Device: PRealtekDevice; Address, Mask: LongWord): LongWord;
begin
  Result := ReadMask32(Device, Address + BbBase, Mask);
end;

function SwsiIdle(Device: PRealtekDevice): Boolean;
var
  Tries: Integer;
begin
  for Tries := 0 to 30 do
  begin
    if (BbRead32(Device, RegSwsi) and (BitSwsiWriteBusy or BitSwsiReadBusy)) = 0 then
      Exit(True);
    WaitMicroseconds(1);
  end;
  Result := False;
end;

function RfWrite(Device: PRealtekDevice; Path: Integer; Address, Mask, Value: LongWord): Boolean;
var
  Data: LongWord;
  Masked: Boolean;
begin
  Result := False;
  if (Path < 0) or (Path > 1) then
    Exit;
  Mask := Mask and RfRegisterMask;
  { The RTL8852A has only the direct access (rtw89_phy_write_rf). }
  if ((Address and RfAddressDirect) <> 0) or (Device^.Model^.Chip = ChipRtl8852a) then
  begin
    BbWriteMask32(Device, RfBase[Path] + ((Address and $FF) shl 2), Mask, Value);
    WaitMicroseconds(1);
    Exit(True);
  end;
  if not SwsiIdle(Device) then
  begin
    SayLine(Device, 'RF: the serial interface stayed busy (write)');
    Exit;
  end;
  Data := Value and RfRegisterMask;
  Masked := Mask <> RfRegisterMask;
  if Masked then
  begin
    BbWriteMask32(Device, RegSwsiBitMask, RfRegisterMask, Mask);
    Data := (Value shl LowestBit(Mask)) and RfRegisterMask;
  end;
  Data := Data or ((Address and $FF) shl 20) or ((LongWord(Path) and 7) shl 28);
  if Masked then
    Data := Data or $80000000;
  BbWrite32(Device, RegSwsiData, Data);
  Result := True;
end;

function RfRead(Device: PRealtekDevice; Path: Integer; Address, Mask: LongWord): LongWord;
var
  Tries: Integer;
begin
  Result := InvalidRfData;
  if (Path < 0) or (Path > 1) then
    Exit;
  Mask := Mask and RfRegisterMask;
  if ((Address and RfAddressDirect) <> 0) or (Device^.Model^.Chip = ChipRtl8852a) then
    Exit(BbReadMask32(Device, RfBase[Path] + ((Address and $FF) shl 2), Mask));
  if not SwsiIdle(Device) then
    Exit;
  BbWriteMask32(Device, RegSwsiReadAddress, $7FF, (Address and $FF) or ((LongWord(Path) and 7) shl 8));
  WaitMicroseconds(2);
  for Tries := 0 to 30 do
  begin
    if (BbRead32(Device, RegSwsi) and BitSwsiReadDone) <> 0 then
      Exit(BbReadMask32(Device, RegSwsi, Mask));
    WaitMicroseconds(1);
  end;
end;

{ rtw89_phy_config_bb_reg: the delays and the bypass marker, else a
  BB write. }
procedure WriteBbPair(Context: Pointer; Address, Data: LongWord);
var
  Device: PRealtekDevice;
begin
  Device := PRealtekDevice(Context);
  case Address of
    $FE: SleepMilliseconds(50);
    $FD: SleepMilliseconds(5);
    $FC: SleepMilliseconds(1);
    $FB: WaitMicroseconds(50);
    $FA: WaitMicroseconds(5);
    $F9: WaitMicroseconds(1);
  else
    if Data <> BypassData then
      BbWrite32(Device, Address, Data);
  end;
end;

{ rtw89_phy_config_rf_reg_v1: the RF write, and the registers from 0x100
  on stored for the firmware. }
procedure WriteRfPair(Context: Pointer; Address, Data: LongWord);
var
  Walk: PRfWalk;
begin
  Walk := PRfWalk(Context);
  if Address = $FE then
  begin
    SleepMilliseconds(50);
    Exit;
  end;
  { The delays of rtw89_phy_config_rf_reg (the RTL8852A; the v1 routine
    only knows 0xFE). }
  if (Address in [$F9..$FD]) and (Walk^.Device^.Model^.Chip = ChipRtl8852a) then
  begin
    WriteBbPair(Walk^.Device, Address, Data);
    Exit;
  end;
  RfWrite(Walk^.Device, Walk^.Path, Address, RfRegisterMask, Data);
  { rtw89_phy_config_rf_reg (the RTL8852A) stores every register. }
  if (Address < $100) and (Walk^.Device^.Model^.Chip <> ChipRtl8852a) then
    Exit;
  if Walk^.Count < RfPages * RfPageEntries then
  begin
    Walk^.Entries[Walk^.Count] := (Address shl 20) or Data;
    Inc(Walk^.Count);
  end;
end;

procedure KeepBbGainPair(Context: Pointer; Address, Data: LongWord);
var
  Device: PRealtekDevice;
begin
  Device := PRealtekDevice(Context);
  AddBbGainPair(Device^.Gain, Address, Data, Device^.RfeType);
end;

function FindTable(const Firmware: TRealtekFirmware; Identifier: LongWord; Path: Integer; out Pairs: PByte;
  out Count: Integer): Boolean;
var
  Index, TablePath: Integer;
begin
  for Index := 0 to Firmware.ElementCount - 1 do
    if (Firmware.Elements[Index].Identifier = Identifier) and
      RegisterTableOf(Firmware.Elements[Index], Pairs, Count, TablePath) and ((Path < 0) or (TablePath = Path)) then
      Exit(True);
  Result := False;
end;

function WriteTable(Device: PRealtekDevice; const Firmware: TRealtekFirmware; Identifier: LongWord; Name: PChar;
  Writer: TPhyRegisterWriter; Context: Pointer; Path: Integer): Boolean;
var
  Pairs: PByte;
  Count, Written: Integer;
begin
  Result := False;
  if not FindTable(Firmware, Identifier, Path, Pairs, Count) then
  begin
    Say(Device, 'PHY: the firmware file has no ');
    DebugWrite(Name);
    DebugWrite(' table (a format-0 file? the driver needs format 1 or 2)');
    SayEnd;
    Exit;
  end;
  if not WalkPhyTable(Pairs, Count, Device^.RfeType, Device^.Cv, Writer, Context, Written) then
  begin
    Say(Device, 'PHY: no variant of the ');
    DebugWrite(Name);
    DebugWrite(' table for this RFE type and CV');
    SayEnd;
    Exit;
  end;
  Say(Device, 'PHY: ');
  DebugWrite(Name);
  DebugWrite(' table written, ');
  DebugWriteDecimal(Written);
  DebugWrite(' registers');
  SayEnd;
  Result := True;
end;

{ __rtw8852bx_bb_reset_all and rtw8852b_bb_reset. }
procedure ResetBb(Device: PRealtekDevice);
begin
  BbWriteMask32(Device, RegPath0TxPowerReset, BitTxPowerResetManual, 1);
  BbWriteMask32(Device, RegPath0TssiTrack, BitTssiTrackEnable, 1);
  BbWriteMask32(Device, RegPath1TxPowerReset, BitTxPowerResetManual, 1);
  BbWriteMask32(Device, RegPath1TssiTrack, BitTssiTrackEnable, 1);
  BbWriteMask32(Device, RegS0HwSiDisable, BitHwSiDisableTrigger, 7);
  BbWriteMask32(Device, RegS1HwSiDisable, BitHwSiDisableTrigger, 7);
  WaitMicroseconds(1);
  BbWriteMask32(Device, RegResetAsync, BitResetAsyncAll, 1);
  BbWriteMask32(Device, RegResetAsync, BitResetAsyncAll, 0);
  BbWriteMask32(Device, RegS0HwSiDisable, BitHwSiDisableTrigger, 0);
  BbWriteMask32(Device, RegS1HwSiDisable, BitHwSiDisableTrigger, 0);
  BbWriteMask32(Device, RegResetAsync, BitResetAsyncAll, 1);
  BbWriteMask32(Device, RegPath0TxPowerReset, BitTxPowerResetManual, 0);
  BbWriteMask32(Device, RegPath0TssiTrack, BitTssiTrackEnable, 0);
  BbWriteMask32(Device, RegPath1TxPowerReset, BitTxPowerResetManual, 0);
  BbWriteMask32(Device, RegPath1TssiTrack, BitTssiTrackEnable, 0);
end;

function SendRfList(Device: PRealtekDevice; Path: Integer; Entries: PLongWord; Count: Integer): Boolean;
var
  Page, Length: Integer;
  ClassId: Byte;
begin
  Result := True;
  if Path = 0 then
    ClassId := ClassRfRegistersA
  else
    ClassId := ClassRfRegistersB;
  Page := 0;
  while Count > 0 do
  begin
    Length := Count;
    if Length > RfPageEntries then
      Length := RfPageEntries;
    if not SendH2c(Device, CategoryOutsource, ClassId, Page, PByte(Entries + Page * RfPageEntries), Length * 4,
      False) then
      Result := False;
    Dec(Count, Length);
    Inc(Page);
  end;
end;

function InitializeNctl(Device: PRealtekDevice; const Firmware: TRealtekFirmware): Boolean;
var
  Tries: Integer;
begin
  { rtw89_phy_preinit_rf_nctl_ax: the IQK/DPK clock and resets, then
    the block's readiness at 0x8080. }
  BbWrite32(Device, RegIoqIqkDpk, BbRead32(Device, RegIoqIqkDpk) or 3);
  BbWrite32(Device, RegGntBtWeightEnable, BbRead32(Device, RegGntBtWeightEnable) or 1);
  BbWrite32(Device, RegPath0Reset, BbRead32(Device, RegPath0Reset) or $8000000);
  BbWrite32(Device, RegPath1Reset, BbRead32(Device, RegPath1Reset) or $8000000);
  if Device^.Model^.Chip = ChipRtl8852b then
    BbWrite32(Device, RegIoqIqkDpk, BbRead32(Device, RegIoqIqkDpk) or 2);
  BbWrite32(Device, RegNctlConfig, 8);
  for Tries := 0 to 100 do
  begin
    BbWrite32(Device, RegNctlPoll, 4);
    WaitMicroseconds(1);
    if BbRead32(Device, RegNctlPoll) = 4 then
      Break;
    WaitMicroseconds(10);
  end;
  if BbRead32(Device, RegNctlPoll) <> 4 then
    SayLine(Device, 'PHY: the NCTL block did not answer at 0x8080');
  Result := WriteTable(Device, Firmware, ElementRfNctl, 'NCTL', @WriteBbPair, Device, -1);
end;

function InitializePhy(Device: PRealtekDevice; const Firmware: TRealtekFirmware): Boolean;
var
  Walk: TRfWalk;
  Path: Integer;
begin
  Result := False;
  { rtw89_chip_reset_bb_rf: off, then on again. }
  Clear8(Device, RegSysFuncEn, BitFenBbrstb or BitFenBbGlbRstn);
  EnableBbRf(Device);
  if not WriteTable(Device, Firmware, ElementBbRegisters, 'BB', @WriteBbPair, Device, -1) then
    Exit;
  { rtw89_phy_init_bb_reg: the power unit, the BB gain table kept (not
    written: the set-channel routines write the gains of the band). }
  InitializeTransmitPowerUnit(Device);
  FillChar(Device^.Gain, SizeOf(Device^.Gain), 0);
  if not WriteTable(Device, Firmware, ElementBbGain, 'BB gain', @KeepBbGainPair, Device, -1) then
    SayLine(Device, 'PHY: no BB gain table; the RSSI and gain errors stay uncompensated');
  ResetBb(Device);
  Walk.Device := Device;
  Walk.Entries := AllocateKernelMemory(RfPages * RfPageEntries * 4);
  if Walk.Entries = nil then
    Exit;
  for Path := 0 to 1 do
  begin
    Walk.Path := Path;
    Walk.Count := 0;
    if not WriteTable(Device, Firmware, ElementRadioA + Path, 'RF', @WriteRfPair, @Walk, Path) then
    begin
      FreeKernelMemory(Walk.Entries);
      Exit;
    end;
    if not SendRfList(Device, Path, Walk.Entries, Walk.Count) then
      SayLine(Device, 'PHY: the RF register list could not be sent to the firmware');
  end;
  FreeKernelMemory(Walk.Entries);
  Result := InitializeNctl(Device, Firmware);
end;

end.
