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
  The PCIe host interface of the Realtek 802.11ax chips (rtw89's pci.c):

    - the rings: TX buffer descriptor rings for the firmware's commands
      (channel 12), best effort (ACH0) and management (B0MG), small idle
      rings for the other channels the chip has; the RX queue and the
      release-report queue with their buffers; written to the chip as
      rtw89_pci_reset_trx_rings does (count, BD RAM, address);
    - rtw89_pci_ops_mac_pre_init_ax: the PHY's tunings through MDIO, the
      DMA stopped and idle, the indexes cleared, the modes (rtw89_pci_
      mode_op), the rings, the BD RAM reset, only the command channel
      open for the download; rtw89_pci_ops_mac_post_init_ax;
    - interrupts (rtw89_pci_config_intr_mask, enable_intr,
      recognize_intrs): the handler masks them and a deferred call
      serves the release reports and the RX queue (rtw89_pci_napi_poll)
      and unmasks them; a 20 ms timer polls as well, so a lost interrupt
      only slows things down;
    - sending: a command (the TX WD body before it, rtw89_pci_fwcmd_
      submit), a frame (a WD page with WP and address info before the
      frame in the same buffer, rtw89_pci_txwd_submit), the kick.
}
unit RealtekWireless.Pci;

{$mode objfpc}
{$pointermath on}

interface

uses
  RealtekWireless.Device,
  RealtekWireless.Descriptors;

function AllocateRings(Device: PRealtekDevice): Boolean;
procedure FreeRings(Device: PRealtekDevice);
{ rtw89_pci_ops_mac_pre_init_ax. }
function PreparePcie(Device: PRealtekDevice): Boolean;
{ rtw89_pci_ops_mac_post_init_ax: all channels open. }
procedure FinishPcie(Device: PRealtekDevice);
procedure ConnectInterrupt(Device: PRealtekDevice);
procedure StartInterrupts(Device: PRealtekDevice);
procedure StopInterrupts(Device: PRealtekDevice);
{ rtw89_pci_free_irq (a driver's stop): the interrupt masked and
  disconnected, the poll timer and deferred calls out of the way.
  Passive level. }
procedure DisconnectInterrupt(Device: PRealtekDevice);
{ Sends a command (Data: H2C header and payload). Waits for room in the
  ring up to WaitMilliseconds; False if there was none. Any level up
  to dispatch (WaitMilliseconds 0 then). }
function SendCommand(Device: PRealtekDevice; Data: PByte; Length: Integer; Download: Boolean;
  WaitMilliseconds: Integer): Boolean;
{ Waits until the chip fetched every command sent. }
function WaitCommandsTaken(Device: PRealtekDevice; Milliseconds: Integer): Boolean;
{ Sends a frame on a data channel; Description gives the WD (the
  packet size, channel and WD page fields are filled here). False when
  the ring is full. }
function SendFrame(Device: PRealtekDevice; Channel: Integer; var Description: TTransmitDescription; Frame: PByte;
  Length: Integer): Boolean;
{ Serves the release reports and the RX queue now (the deferred call's
  work; also for polling while interrupts are off). }
procedure ServiceRings(Device: PRealtekDevice);

implementation

uses
  Runtime.Memory,
  Runtime.Atomic,
  IntelWireless.Bytes,
  Kernel.Arch.TrapFrame,
  Kernel.PriorityLevel,
  Kernel.SpinLock,
  Kernel.DeferredCalls,
  Kernel.Timers,
  Kernel.Scheduler,
  Io.Pci,
  Io.Dma,
  Io.PciMessageInterrupts,
  Io.PciLineInterrupts,
  Io.PlatformDevices,
  Io.NodeDma,
  RealtekWireless.Models,
  RealtekWireless.Registers,
  RealtekWireless.PciRegisters,
  Debug.Output;

const
  PollMilliseconds = 20;
  { The PCIe PHY rates of the MDIO. }
  PhyGen1 = 1;
  PhyGen2 = 2;

type
  TRingRegisters = record
    Number, Index, BdRam, Address: LongWord;
    BdRamStart, BdRamMaximum, BdRamMinimum: Byte;
  end;

const
  { rtw89_pci_ch_dma_addr_set and rtw89_bd_ram_table_single (the RTL8852B
    has no ACH4-7, CH10, CH11); the RTL8852A/C's dual table. }
  TransmitRingRegisters: array[0..TransmitChannelCount - 1] of TRingRegisters = (
    (Number: $1024; Index: $1058; BdRam: $1200; Address: $1110; BdRamStart: 0; BdRamMaximum: 5; BdRamMinimum: 2),
    (Number: $1026; Index: $105C; BdRam: $1204; Address: $1118; BdRamStart: 5; BdRamMaximum: 5; BdRamMinimum: 2),
    (Number: $1028; Index: $1060; BdRam: $1208; Address: $1120; BdRamStart: 10; BdRamMaximum: 5; BdRamMinimum: 2),
    (Number: $102A; Index: $1064; BdRam: $120C; Address: $1128; BdRamStart: 15; BdRamMaximum: 5; BdRamMinimum: 2),
    (Number: $102C; Index: $1068; BdRam: $1210; Address: $1130; BdRamStart: 20; BdRamMaximum: 5; BdRamMinimum: 2),
    (Number: $102E; Index: $106C; BdRam: $1214; Address: $1138; BdRamStart: 25; BdRamMaximum: 5; BdRamMinimum: 2),
    (Number: $1030; Index: $1070; BdRam: $1218; Address: $1140; BdRamStart: 30; BdRamMaximum: 5; BdRamMinimum: 2),
    (Number: $1032; Index: $1074; BdRam: $121C; Address: $1148; BdRamStart: 35; BdRamMaximum: 5; BdRamMinimum: 2),
    (Number: $1034; Index: $1078; BdRam: $1220; Address: $1150; BdRamStart: 40; BdRamMaximum: 5; BdRamMinimum: 1),
    (Number: $1036; Index: $107C; BdRam: $1224; Address: $1158; BdRamStart: 45; BdRamMaximum: 5; BdRamMinimum: 1),
    (Number: $1338; Index: $137C; BdRam: $1320; Address: $1358; BdRamStart: 50; BdRamMaximum: 5; BdRamMinimum: 1),
    (Number: $133A; Index: $1380; BdRam: $1324; Address: $1360; BdRamStart: 55; BdRamMaximum: 5; BdRamMinimum: 1),
    (Number: $1038; Index: $1080; BdRam: $1228; Address: $1160; BdRamStart: 60; BdRamMaximum: 4; BdRamMinimum: 1));
  SingleBdRam: array[0..TransmitChannelCount - 1] of array[0..2] of Byte = (
    (0, 5, 2), (5, 5, 2), (10, 5, 2), (15, 5, 2), (0, 0, 0), (0, 0, 0), (0, 0, 0), (0, 0, 0),
    (20, 4, 1), (24, 4, 1), (0, 0, 0), (0, 0, 0), (28, 4, 1));

{ The channels the chip has (rtw8852xe's tx_dma_ch_mask inverted). }
function ChannelPresent(Device: PRealtekDevice; Channel: Integer): Boolean;
begin
  if Device^.Model^.Chip = ChipRtl8852b then
    Result := not (Channel in [4..7, 10, 11])
  else
    Result := True;
end;

function SingleBdRamTable(Device: PRealtekDevice): Boolean;
begin
  Result := Device^.Model^.Chip = ChipRtl8852b;
end;

{ --- Rings ------------------------------------------------------------------ }

function AllocateTransmitRing(Device: PRealtekDevice; Channel: Integer; Entries: Word; SlotBytes: LongWord): Boolean;
var
  Ring: PTransmitRing;
begin
  Ring := @Device^.Rings[Channel];
  FillChar(Ring^, SizeOf(Ring^), 0);
  Ring^.Channel := Channel;
  Ring^.Entries := Entries;
  Ring^.SlotBytes := SlotBytes;
  Ring^.NumberRegister := TransmitRingRegisters[Channel].Number;
  Ring^.IndexRegister := TransmitRingRegisters[Channel].Index;
  Ring^.BdRamRegister := TransmitRingRegisters[Channel].BdRam;
  Ring^.AddressRegister := TransmitRingRegisters[Channel].Address;
  Result := AllocateAlignedDmaBuffer(Device^.Dma, LongWord(Entries) * TransmitBdBytes, 4096, DmaShared,
    Ring^.Descriptors);
  if not Result then
    Exit;
  FillChar(Ring^.Descriptors.Address^, LongWord(Entries) * TransmitBdBytes, 0);
  if SlotBytes > 0 then
    Result := AllocateAlignedDmaBuffer(Device^.Dma, LongWord(Entries) * SlotBytes, 4096, DmaShared, Ring^.Slots);
  Ring^.Present := Result;
end;

function AllocateReceiveRing(Device: PRealtekDevice; Queue: Integer; Entries: Word): Boolean;
var
  Ring: ^TReceiveRing;
  Index: Integer;
begin
  Result := False;
  Ring := @Device^.ReceiveRings[Queue];
  FillChar(Ring^, SizeOf(Ring^), 0);
  Ring^.Entries := Entries;
  if Queue = ReceiveQueue then
  begin
    Ring^.NumberRegister := RegRxqRxbdNum;
    Ring^.IndexRegister := RegRxqRxbdIdx;
    Ring^.AddressRegister := RegRxqRxbdDesaL;
  end
  else
  begin
    Ring^.NumberRegister := RegRpqRxbdNum;
    Ring^.IndexRegister := RegRpqRxbdIdx;
    Ring^.AddressRegister := RegRpqRxbdDesaL;
  end;
  if not AllocateAlignedDmaBuffer(Device^.Dma, LongWord(Entries) * ReceiveBdBytes, 4096, DmaShared,
    Ring^.Descriptors) then
    Exit;
  for Index := 0 to Entries - 1 do
  begin
    if not AllocateAlignedDmaBuffer(Device^.Dma, ReceiveBufferBytes, 64, DmaShared, Ring^.Buffers[Index]) then
      Exit;
    FillChar(Ring^.Buffers[Index].Address^, ReceiveInfoBytes, 0);
    FillReceiveBd(Ring^.Descriptors.Address + Index * ReceiveBdBytes, ReceiveBufferBytes,
      Ring^.Buffers[Index].DeviceAddress);
  end;
  Result := True;
end;

function AllocateRings(Device: PRealtekDevice): Boolean;
var
  Channel: Integer;
begin
  Result := False;
  if Device^.RingsAllocated then
    Exit(True);
  InitializeSpinLock(Device^.RingLock);
  GetPciFunctionDmaAttributes(Device^.Pci, Device^.Dma);
  { The descriptors carry 40-bit addresses. }
  LimitDmaBusAddresses(Device^.Dma, QWord(1) shl 40);
  for Channel := 0 to TransmitChannelCount - 1 do
  begin
    if not ChannelPresent(Device, Channel) then
      Continue;
    case Channel of
      ChannelCommand:
        if not AllocateTransmitRing(Device, Channel, CommandRingEntries, CommandSlotBytes) then
          Exit;
      ChannelBestEffort, ChannelManagement:
        if not AllocateTransmitRing(Device, Channel, DataRingEntries, DataSlotBytes) then
          Exit;
    else
      if not AllocateTransmitRing(Device, Channel, IdleRingEntries, 0) then
        Exit;
    end;
  end;
  if not AllocateReceiveRing(Device, ReceiveQueue, ReceiveRingEntries) or
    not AllocateReceiveRing(Device, ReleaseQueue, ReleaseRingEntries) then
    Exit;
  Device^.RingsAllocated := True;
  Result := True;
end;

procedure FreeRings(Device: PRealtekDevice);
var
  Channel, Queue, Index: Integer;
begin
  for Channel := 0 to TransmitChannelCount - 1 do
  begin
    if Device^.Rings[Channel].Descriptors.Address <> nil then
      FreeDmaBuffer(Device^.Rings[Channel].Descriptors);
    if Device^.Rings[Channel].Slots.Address <> nil then
      FreeDmaBuffer(Device^.Rings[Channel].Slots);
    Device^.Rings[Channel].Present := False;
  end;
  for Queue := ReceiveQueue to ReleaseQueue do
  begin
    if Device^.ReceiveRings[Queue].Descriptors.Address <> nil then
      FreeDmaBuffer(Device^.ReceiveRings[Queue].Descriptors);
    for Index := 0 to ReceiveRingEntries - 1 do
      if Device^.ReceiveRings[Queue].Buffers[Index].Address <> nil then
        FreeDmaBuffer(Device^.ReceiveRings[Queue].Buffers[Index]);
  end;
  Device^.RingsAllocated := False;
end;

{ rtw89_pci_reset_trx_rings. }
procedure WriteRings(Device: PRealtekDevice);
var
  Channel, Queue: Integer;
  Ring: PTransmitRing;
  Start, Maximum, Minimum: Byte;
begin
  for Channel := 0 to TransmitChannelCount - 1 do
  begin
    Ring := @Device^.Rings[Channel];
    if not Ring^.Present then
      Continue;
    Ring^.WritePointer := 0;
    Ring^.ReadPointer := 0;
    FillChar(Ring^.Busy, SizeOf(Ring^.Busy), 0);
    Ring^.BusyCount := 0;
    Write16(Device, Ring^.NumberRegister, Ring^.Entries);
    if SingleBdRamTable(Device) then
    begin
      Start := SingleBdRam[Channel][0];
      Maximum := SingleBdRam[Channel][1];
      Minimum := SingleBdRam[Channel][2];
    end
    else
    begin
      Start := TransmitRingRegisters[Channel].BdRamStart;
      Maximum := TransmitRingRegisters[Channel].BdRamMaximum;
      Minimum := TransmitRingRegisters[Channel].BdRamMinimum;
    end;
    Write32(Device, Ring^.BdRamRegister, Start or (LongWord(Maximum) shl 8) or (LongWord(Minimum) shl 16));
    Write32(Device, Ring^.AddressRegister, LongWord(Ring^.Descriptors.DeviceAddress));
    Write32(Device, Ring^.AddressRegister + 4, LongWord(Ring^.Descriptors.DeviceAddress shr 32));
  end;
  for Queue := ReceiveQueue to ReleaseQueue do
    with Device^.ReceiveRings[Queue] do
    begin
      WritePointer := 0;
      Write16(Device, NumberRegister, Entries);
      Write32(Device, AddressRegister, LongWord(Descriptors.DeviceAddress));
      Write32(Device, AddressRegister + 4, LongWord(Descriptors.DeviceAddress shr 32));
    end;
end;

{ --- PCIe PHY (MDIO) ------------------------------------------------------- }

function CheckMdio(Device: PRealtekDevice; Address: Byte; Speed: Integer; Flag: Word): Boolean;
var
  Value: Word;
  Page: Word;
  Waited: Integer;
begin
  Write8(Device, RegMdioCfg, Address and $1F);
  Value := Read16(Device, RegMdioCfg);
  if Speed = PhyGen1 then
  begin
    if Address < $20 then
      Page := MdioPg0G1
    else
      Page := MdioPg1G1;
  end
  else if Address < $20 then
    Page := MdioPg0G2
  else
    Page := MdioPg1G2;
  Value := (Value and not BitMdioPhyAddrMask) or (Page shl 12);
  Write16(Device, RegMdioCfg, Value);
  Set16(Device, RegMdioCfg, Flag);
  for Waited := 0 to 200 do
  begin
    if (Read16(Device, RegMdioCfg) and Flag) = 0 then
      Exit(True);
    WaitMicroseconds(10);
  end;
  Result := False;
end;

function ReadMdio(Device: PRealtekDevice; Address: Byte; Speed: Integer; out Value: Word): Boolean;
begin
  Value := 0;
  Result := CheckMdio(Device, Address, Speed, BitMdioRflag);
  if Result then
    Value := Read16(Device, RegMdioRdata);
end;

function WriteMdio(Device: PRealtekDevice; Address: Byte; Value: Word; Speed: Integer): Boolean;
begin
  Write16(Device, RegMdioWdata, Value);
  Result := CheckMdio(Device, Address, Speed, BitMdioWflag);
end;

function WriteMdioMask(Device: PRealtekDevice; Address: Byte; Mask, Data: Word; Speed: Integer): Boolean;
var
  Value: Word;
begin
  Result := ReadMdio(Device, Address, Speed, Value) and
    WriteMdio(Device, Address, (Value and not Mask) or ((Data shl LowestBit(Mask)) and Mask), Speed);
end;

{ rtw89_pci_auto_refclk_cal with autook off (the 885xB): the PHY's
  calibration bit cleared with L1 off meanwhile. }
procedure ClearRefclkCalibration(Device: PRealtekDevice);
var
  Rate, L1: Byte;
  Speed: Integer;
  Value: Word;
begin
  Rate := PciRead8(Device^.Pci, Rtw89PciePhyRate) and Rtw89PciePhyRateMask;
  case Rate of
    1: Speed := PhyGen1;
    2: Speed := PhyGen2;
  else
    SayValue(Device, 'PCIe: unknown PHY rate, link status', Rate);
    Exit;
  end;
  L1 := PciRead8(Device^.Pci, Rtw89PcieL1Ctrl);
  if (L1 and Rtw89PcieBitL1) <> 0 then
    PciWrite8(Device^.Pci, Rtw89PcieL1Ctrl, L1 and not Rtw89PcieBitL1);
  if ReadMdio(Device, RacCtrlPprV1, Speed, Value) and ((Value and BitCalibEn) <> 0) then
    WriteMdio(Device, RacCtrlPprV1, Value and not BitCalibEn, Speed);
  if (L1 and Rtw89PcieBitL1) <> 0 then
    PciWrite8(Device^.Pci, Rtw89PcieL1Ctrl, L1);
end;

{ --- Pre-initialisation ----------------------------------------------------- }

procedure ClearIndexes(Device: PRealtekDevice);
var
  Bits: LongWord;
begin
  Bits := BitClrAch0Idx or BitClrAch1Idx or BitClrAch2Idx or BitClrAch3Idx or BitClrCh8Idx or BitClrCh9Idx or
    BitClrCh12Idx;
  if Device^.Model^.Chip <> ChipRtl8852b then
    Bits := Bits or BitClrAch4Idx or BitClrAch5Idx or BitClrAch6Idx or BitClrAch7Idx;
  Set32(Device, RegTxbdRwptrClr1, Bits);
  if Device^.Model^.Chip <> ChipRtl8852b then
    Set32(Device, RegTxbdRwptrClr2, BitClrCh10Idx or BitClrCh11Idx);
  Set32(Device, RegRxbdRwptrClr, BitClrRxqIdx or BitClrRpqIdx);
end;

function StopMask(Device: PRealtekDevice): LongWord;
begin
  if Device^.Model^.Chip = ChipRtl8852b then
    Result := BitTxStop1MaskV1
  else
    Result := BitTxStop1Mask;
end;

{ rtw89_pci_ctrl_dma_all. }
procedure ControlDma(Device: PRealtekDevice; Enable: Boolean);
begin
  if Enable then
  begin
    Set32(Device, RegPcieInitCfg1, BitTxhciEn or BitRxhciEn);
    Clear32(Device, RegPcieDmaStop1, BitStopPcieio);
  end
  else
  begin
    Clear32(Device, RegPcieInitCfg1, BitTxhciEn or BitRxhciEn);
    Set32(Device, RegPcieDmaStop1, BitStopPcieio);
  end;
end;

procedure SetModes(Device: PRealtekDevice);
begin
  { rtw89_pci_mode_op for the 8852A/B: BD truncation (only the 8852A CBV
    sets the bits), packet RX BD mode, 2048-byte TX and 128-byte RX
    bursts, multi-tag latency control, 8 tags, 256 ns WD intervals,
    8-byte address info. }
  if (Device^.Model^.Chip = ChipRtl8852a) and (Device^.Cv = ChipVersionCbv) then
    Set32(Device, RegPcieInitCfg1, BitTxTruncMode or BitRxTruncMode);
  Clear32(Device, RegPcieInitCfg1, BitRxbdMode);
  WriteMask32(Device, RegPcieInitCfg1, BitPcieMaxTxdmaMask, 7);
  WriteMask32(Device, RegPcieInitCfg1, BitPcieMaxRxdmaMask, 3);
  Set32(Device, RegPcieInitCfg1, BitLatencyControl);
  WriteMask32(Device, RegPcieExpCtrl, BitMaxTagNum, 7);
  WriteMask32(Device, RegPcieInitCfg2, BitWdItvlIdle, 1);
  WriteMask32(Device, RegPcieInitCfg2, BitWdItvlAct, 1);
  Set32(Device, RegTxAddressInfoModeSetting, BitHostAddrInfo8bSel);
  Clear32(Device, RegPktinSetting, BitWdAddrInfoLength);
end;

function PreparePcie(Device: PRealtekDevice): Boolean;
var
  Chip: Integer;
  Lbc: LongWord;
begin
  Result := False;
  Chip := Device^.Model^.Chip;
  if Chip = ChipRtl8852c then
  begin
    SayLine(Device, 'PCIe: the RTL8852C''s AXI DMA set-up is not translated yet');
    Exit;
  end;
  if Chip = ChipRtl8852a then
    Set32(Device, RegPcieInitCfg1, BitDisRxdmaPre);
  Clear32(Device, RegPciePsCtrl, BitL1offPwrOffEn);
  if Chip = ChipRtl8852a then
  begin
    { rtw89_pci_deglitch_setting and rtw89_pci_l2_rxen_lat. }
    WriteMdioMask(Device, RacAna24, BitDeglitch, 0, PhyGen1);
    WriteMdioMask(Device, RacAna24, BitDeglitch, 0, PhyGen2);
    WriteMdioMask(Device, RacAna26, BitRxen, 0, PhyGen1);
    WriteMdioMask(Device, RacAna26, BitRxen, 0, PhyGen2);
  end;
  Clear32(Device, RegSysPwCtrl, BitPsusOffCapcEn);
  Set32(Device, RegSysSdioCtrl, BitPcieDisL2CtrlLdoHci);
  Clear32(Device, RegSysSdioCtrl, BitPcieDisWlsusAftPdn);
  if Chip = ChipRtl8852b then
  begin
    WriteMdioMask(Device, RacRegRev2, BacCmuEnDlyMask, PcieDphyDly25us, PhyGen1);
    WriteMdioMask(Device, RacRegFld0, BacAutokNMask, PcieAutok4, PhyGen1);
    ClearRefclkCalibration(Device);
  end;
  { rtw89_pci_power_wake_ax(true). }
  Set32(Device, RegHciOptCtrl, BitWakeCtrl);
  Clear32(Device, RegPcieExpCtrl, BitSicEnForceClkreq);
  { rtw89_pci_set_lbc: enabled, 2 ms. }
  Lbc := Read32(Device, RegLbcWatchdog);
  Lbc := (Lbc and not BitLbcTimer) or (1 shl 4) or BitLbcFlag or BitLbcEn;
  Write32(Device, RegLbcWatchdog, Lbc);
  { rtw89_pci_set_dbg, rtw89_pci_set_keep_reg. }
  Set32(Device, RegPcieDbgCtrl, BitAsffFullNoStk or BitEnStuckDbg);
  WriteMask32(Device, RegPcieExpCtrl, BitEnStuckDbg or BitAsffFullNoStk, BitEnStuckDbg);
  if Chip = ChipRtl8852a then
    Set32(Device, RegPcieExpCtrl, BitEnChkdscNoRxStuck);
  Set32(Device, RegPcieInitCfg1, BitPcieTxrstKeepReg or BitPcieRxrstKeepReg);
  Set32(Device, RegPcieDmaStop1, BitStopWpdma);
  ControlDma(Device, False);
  if not SpinClear32(Device, RegPcieDmaBusy1, DmaBusy1CheckV1, 1000) or
    not SpinClear32(Device, RegPcieDmaBusy1, BitRxqBusy or BitRpqBusy, 1000) then
  begin
    SayValue(Device, 'PCIe: the DMA did not go idle, DMA_BUSY1', Read32(Device, RegPcieDmaBusy1));
    Exit;
  end;
  ClearIndexes(Device);
  SetModes(Device);
  WriteRings(Device);
  Set32(Device, RegPcieInitCfg1, BitRstBdram);
  if not SpinClear32(Device, RegPcieInitCfg1, BitRstBdram, 1000) then
  begin
    SayLine(Device, 'PCIe: the BD RAM reset did not finish');
    Exit;
  end;
  { Only the command channel for the download. }
  Set32(Device, RegPcieDmaStop1, StopMask(Device));
  Clear32(Device, RegPcieDmaStop1, BitStopCh12);
  ControlDma(Device, True);
  Result := True;
end;

procedure FinishPcie(Device: PRealtekDevice);
begin
  { LTR is left as the firmware has it (rtw89_pci_ltr_set needs the
    device's LTR enable, which this system does not turn on). }
  Set32(Device, RegTxAddressInfoModeSetting, BitHostAddrInfo8bSel);
  Clear32(Device, RegPktinSetting, BitWdAddrInfoLength);
  Clear32(Device, RegPcieDmaStop1, StopMask(Device));
  Clear32(Device, RegPcieDmaStop1, BitStopWpdma or BitStopPcieio);
end;

{ --- Sending ----------------------------------------------------------------- }

function FreeEntries(Ring: PTransmitRing): Integer;
begin
  Result := (Integer(Ring^.ReadPointer) - Integer(Ring^.WritePointer) - 1 + Ring^.Entries) mod Ring^.Entries;
end;

{ rtw89_pci_txbd_recalc: where the chip's read pointer is. }
procedure ReclaimRing(Device: PRealtekDevice; Ring: PTransmitRing);
var
  Hardware: Word;
begin
  Hardware := (Read32(Device, Ring^.IndexRegister) and TxbdHwIdxMask) shr 16;
  if Hardware < Ring^.Entries then
    Ring^.ReadPointer := Hardware;
end;

function SendCommand(Device: PRealtekDevice; Data: PByte; Length: Integer; Download: Boolean;
  WaitMilliseconds: Integer): Boolean;
var
  Ring: PTransmitRing;
  Slot: PByte;
  Description: TTransmitDescription;
  Bytes, Waited: Integer;
  Previous: TPriorityLevel;
begin
  Result := False;
  Ring := @Device^.Rings[ChannelCommand];
  if not Ring^.Present or (Length + TransmitBodyBytes > Integer(Ring^.SlotBytes)) then
    Exit;
  Waited := 0;
  repeat
    Previous := AcquireSpinLock(Device^.RingLock);
    ReclaimRing(Device, Ring);
    if FreeEntries(Ring) > 0 then
    begin
      Slot := Ring^.Slots.Address + LongWord(Ring^.WritePointer) * Ring^.SlotBytes;
      FillChar(Description, SizeOf(Description), 0);
      Description.PacketSize := Length;
      Description.ChannelDma := ChannelCommand;
      Description.FirmwareDownload := Download;
      Bytes := FillTransmitDescriptor(Slot, Description, False);
      Move(Data^, Slot[Bytes], Length);
      FillTransmitBd(Ring^.Descriptors.Address + LongWord(Ring^.WritePointer) * TransmitBdBytes, Bytes + Length,
        Ring^.Slots.DeviceAddress + LongWord(Ring^.WritePointer) * Ring^.SlotBytes);
      Ring^.WritePointer := (Ring^.WritePointer + 1) mod Ring^.Entries;
      Write16(Device, Ring^.IndexRegister, Ring^.WritePointer);
      ReleaseSpinLock(Device^.RingLock, Previous);
      Exit(True);
    end;
    ReleaseSpinLock(Device^.RingLock, Previous);
    if Waited >= WaitMilliseconds then
      Exit;
    SleepMilliseconds(1);
    Inc(Waited);
  until False;
end;

function WaitCommandsTaken(Device: PRealtekDevice; Milliseconds: Integer): Boolean;
var
  Ring: PTransmitRing;
  Waited: Integer;
begin
  Ring := @Device^.Rings[ChannelCommand];
  Waited := 0;
  repeat
    ReclaimRing(Device, Ring);
    if Ring^.ReadPointer = Ring^.WritePointer then
      Exit(True);
    SleepMilliseconds(1);
    Inc(Waited);
  until Waited > Milliseconds;
  Result := False;
end;

function SendFrame(Device: PRealtekDevice; Channel: Integer; var Description: TTransmitDescription; Frame: PByte;
  Length: Integer): Boolean;
var
  Ring: PTransmitRing;
  Slot: PByte;
  Entry: Word;
  Bytes: Integer;
  SlotAddress: QWord;
  Previous: TPriorityLevel;
begin
  Result := False;
  Ring := @Device^.Rings[Channel];
  if not Ring^.Present or (Ring^.SlotBytes = 0) or (Length > Integer(Ring^.SlotBytes) - DataFrameOffset) then
    Exit;
  Previous := AcquireSpinLock(Device^.RingLock);
  ReclaimRing(Device, Ring);
  Entry := Ring^.WritePointer;
  { The slot of an entry is free again once its release report came. }
  if (FreeEntries(Ring) = 0) or Ring^.Busy[Entry] then
  begin
    ReleaseSpinLock(Device^.RingLock, Previous);
    Exit;
  end;
  Slot := Ring^.Slots.Address + LongWord(Entry) * Ring^.SlotBytes;
  SlotAddress := Ring^.Slots.DeviceAddress + LongWord(Entry) * Ring^.SlotBytes;
  Move(Frame^, Slot[DataFrameOffset], Length);
  Description.PacketSize := Length;
  Description.ChannelDma := Channel;
  Description.WdPage := True;
  Description.AddressInfoCount := 1;
  Bytes := FillTransmitDescriptor(Slot, Description, Device^.Model^.Chip = ChipRtl8852c);
  { The WP info's sequence names the slot in the release report. }
  FillWpInfo(Slot + Bytes, Entry);
  FillAddressInfo(Slot + Bytes + TransmitWpInfoBytes, Length, SlotAddress + DataFrameOffset);
  FillTransmitBd(Ring^.Descriptors.Address + LongWord(Entry) * TransmitBdBytes,
    Bytes + TransmitWpInfoBytes + TransmitAddressInfoBytes, SlotAddress);
  Ring^.Busy[Entry] := True;
  Inc(Ring^.BusyCount);
  Ring^.WritePointer := (Entry + 1) mod Ring^.Entries;
  Write16(Device, Ring^.IndexRegister, Ring^.WritePointer);
  ReleaseSpinLock(Device^.RingLock, Previous);
  Result := True;
end;

{ --- Receiving ---------------------------------------------------------------- }

{ The channel a release report's queue selection belongs to
  (rtw89_core_get_ch_dma). }
function ChannelOfQsel(Qsel: Byte): Integer;
begin
  case Qsel of
    QselBestEffort0..7: Result := ChannelBestEffort;
    QselManagement, QselHigh, QselBeacon: Result := ChannelManagement;
  else
    Result := -1;
  end;
end;

procedure ServiceReleaseReports(Device: PRealtekDevice; Buffer: PByte; WrittenBytes: Word);
var
  Description: TReceiveDescription;
  Report: TReleaseReport;
  Offset, Channel: Integer;
  Ring: PTransmitRing;
  Freed: Boolean;
begin
  Freed := False;
  ReadReceiveDescriptor(Buffer, ReceiveInfoBytes, False, Description);
  Offset := Description.Offset;
  while Offset + 4 <= WrittenBytes do
  begin
    ReadReleaseReport(Buffer + Offset, Report);
    Inc(Offset, 4);
    Inc(Device^.ReleaseReports);
    Channel := ChannelOfQsel(Report.Qsel);
    if (Channel < 0) or (Report.Sequence >= DataRingEntries) then
      Continue;
    Ring := @Device^.Rings[Channel];
    AcquireSpinLockAtCurrentLevel(Device^.RingLock);
    if Ring^.Busy[Report.Sequence] then
    begin
      Ring^.Busy[Report.Sequence] := False;
      Dec(Ring^.BusyCount);
      Freed := Freed or (Channel = ChannelBestEffort);
    end;
    ReleaseSpinLockAtCurrentLevel(Device^.RingLock);
  end;
  if Freed and Device^.TransmitBlocked and Assigned(Device^.TransmitReadyHandler) then
  begin
    Device^.TransmitBlocked := False;
    Device^.TransmitReadyHandler(Device);
  end;
end;

procedure DeliverPacket(Device: PRealtekDevice; Buffer: PByte; WrittenBytes: Word);
var
  Description: TReceiveDescription;
  Category, ClassId, FunctionId: Byte;
  Length: Word;
begin
  ReadReceiveDescriptor(Buffer, ReceiveInfoBytes, Device^.Model^.Chip = ChipRtl8852c, Description);
  if Description.Offset + Description.PacketSize > WrittenBytes then
    Exit;
  Inc(Device^.ReceivedPackets);
  case Description.PacketType of
    ReceiveTypeC2h:
      begin
        Inc(Device^.C2hPackets);
        if Description.PacketSize < C2hHeaderBytes then
          Exit;
        ReadC2hHeader(Buffer + Description.Offset, Category, ClassId, FunctionId, Length);
        if (Length < C2hHeaderBytes) or (Length > Description.PacketSize) then
          Length := Description.PacketSize;
        if Assigned(Device^.C2hHandler) then
          Device^.C2hHandler(Device, Category, ClassId, FunctionId, Buffer + Description.Offset + C2hHeaderBytes,
            Length - C2hHeaderBytes);
      end;
    ReceiveTypeWifi, ReceiveTypePpduStatus:
      if Assigned(Device^.FrameHandler) then
        Device^.FrameHandler(Device, @Description, Buffer + Description.Offset, Description.PacketSize);
  end;
end;

procedure ServiceQueue(Device: PRealtekDevice; Queue: Integer);
var
  Ring: ^TReceiveRing;
  Hardware: Word;
  Info: TReceiveInfoWord;
  Buffer: PByte;
  Count: Integer;
begin
  Ring := @Device^.ReceiveRings[Queue];
  if Ring^.Entries = 0 then
    Exit;
  Hardware := (Read32(Device, Ring^.IndexRegister) and TxbdHwIdxMask) shr 16;
  if Hardware >= Ring^.Entries then
    Exit;
  Count := 0;
  while (Ring^.WritePointer <> Hardware) and (Count < Ring^.Entries) do
  begin
    Buffer := Ring^.Buffers[Ring^.WritePointer].Address;
    ReadReceiveInfo(Buffer, Info);
    { Packets over one buffer do not happen with 11.5 KB buffers. }
    if Info.FirstSegment and Info.LastSegment and (Info.WrittenBytes <= ReceiveBufferBytes) then
      if Queue = ReleaseQueue then
        ServiceReleaseReports(Device, Buffer, Info.WrittenBytes)
      else
        DeliverPacket(Device, Buffer, Info.WrittenBytes);
    PLongWord(Buffer)^ := 0;
    Ring^.WritePointer := (Ring^.WritePointer + 1) mod Ring^.Entries;
    Inc(Count);
  end;
  if Count > 0 then
    Write16(Device, Ring^.IndexRegister, Ring^.WritePointer);
end;

procedure ServiceRings(Device: PRealtekDevice);
begin
  if not Device^.RingsAllocated then
    Exit;
  Write32(Device, RegPcieHisr00, BitRpqdmaInt or BitRpqbdFullInt);
  ServiceQueue(Device, ReleaseQueue);
  Write32(Device, RegPcieHisr00, BitRxp1dmaInt or BitRxdmaInt or BitRduInt);
  ServiceQueue(Device, ReceiveQueue);
end;

{ --- Interrupts ------------------------------------------------------------------ }

procedure MaskInterrupts(Device: PRealtekDevice);
begin
  Write32(Device, RegHimr0, 0);
  Write32(Device, RegPcieHimr00, 0);
  Write32(Device, RegPcieHimr10, 0);
end;

procedure UnmaskInterrupts(Device: PRealtekDevice);
begin
  Write32(Device, RegHimr0, Device^.InterruptMask0);
  Write32(Device, RegPcieHimr00, Device^.InterruptMask00);
  Write32(Device, RegPcieHimr10, Device^.InterruptMask10);
end;

procedure HandleInterrupt(Frame: PTrapFrame; Context: Pointer);
var
  Device: PRealtekDevice;
begin
  Device := PRealtekDevice(Context);
  if not Device^.Running then
    Exit;
  MaskInterrupts(Device);
  Inc(Device^.InterruptCount);
  QueueDeferredCall(Device^.ServiceCall);
end;

procedure ServiceDevice(Context: Pointer);
var
  Device: PRealtekDevice;
  Halt, Status00, Status10: LongWord;
begin
  Device := PRealtekDevice(Context);
  if not Device^.Running then
    Exit;
  { rtw89_pci_recognize_intrs. }
  Halt := Read32(Device, RegHisr0) and Device^.InterruptMask0;
  Status00 := Read32(Device, RegPcieHisr00) and Device^.InterruptMask00;
  Status10 := Read32(Device, RegPcieHisr10) and Device^.InterruptMask10;
  Write32(Device, RegHisr0, Halt);
  Write32(Device, RegPcieHisr00, Status00);
  Write32(Device, RegPcieHisr10, Status10);
  if (Halt and BitHaltC2hIntEn) <> 0 then
    SayValue(Device, 'the firmware halted (system error recovery is not translated), HALT_C2H',
      Read32(Device, RegHaltC2h));
  ServiceRings(Device);
  UnmaskInterrupts(Device);
end;

procedure PollDevice(Context: Pointer);
var
  Device: PRealtekDevice;
begin
  Device := PRealtekDevice(Context);
  if not Device^.Running then
    Exit;
  ServiceRings(Device);
  SetTimer(Device^.PollTimer, PollMilliseconds, Device^.PollCall);
end;

procedure ConnectInterrupt(Device: PRealtekDevice);
begin
  InitializeDeferredCall(Device^.ServiceCall, @ServiceDevice, Device);
  InitializeDeferredCall(Device^.PollCall, @PollDevice, Device);
  InitializeTimer(Device^.PollTimer);
  { rtw89_pci_config_intr_mask. }
  Device^.InterruptMask0 := BitHaltC2hIntEn;
  Device^.InterruptMask00 := BitTxdmaStuckIntEn or BitRxdmaIntEn or BitRxp1dmaIntEn or BitRpqdmaIntEn or
    BitRxdmaStuckIntEn or BitRduIntEn or BitRpqbdFullIntEn or BitHs0isrIndIntEn;
  Device^.InterruptMask10 := BitHc10isrIndIntEn;
  MaskInterrupts(Device);
  Device^.InterruptKind := ConnectPciInterrupt(Device^.Pci, @HandleInterrupt, Device);
  if Device^.InterruptKind = PciInterruptNone then
    SayLine(Device, 'no MSI or MSI-X: the rings are polled every 20 ms');
end;

procedure StartInterrupts(Device: PRealtekDevice);
begin
  Device^.Running := True;
  UnmaskInterrupts(Device);
  SetTimer(Device^.PollTimer, PollMilliseconds, Device^.PollCall);
end;

procedure StopInterrupts(Device: PRealtekDevice);
begin
  Device^.Running := False;
  MaskInterrupts(Device);
  CancelTimer(Device^.PollTimer);
  CancelDeferredCall(Device^.PollCall);
  CancelDeferredCall(Device^.ServiceCall);
end;

procedure DisconnectInterrupt(Device: PRealtekDevice);
begin
  if not Device^.RingsAllocated then
    Exit;
  StopInterrupts(Device);
  if Device^.InterruptKind <> PciInterruptNone then
    DisconnectPciInterrupt(Device^.Pci, @HandleInterrupt, Device);
  Device^.InterruptKind := PciInterruptNone;
end;

end.
