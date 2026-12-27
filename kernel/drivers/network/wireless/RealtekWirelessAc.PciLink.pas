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

  Translated in part from Linux's rtw88 driver
  (drivers/net/wireless/realtek/rtw88), dual licensed GPL-2.0 OR
  BSD-3-Clause, used here under its BSD licence:

  Copyright (c) 2018-2019 Realtek Corporation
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
  The RTL8821CE's PCIe link as rtw88's pci.c sets it up:

    - the chip's DBI window on its own configuration space (rtw_dbi_
      read8, rtw_dbi_write8) and its PHY's MDIO (rtw_mdio_write), 20
      polls 10 us apart each;
    - rtw_pci_phy_cfg: pcie_gen1_param_8821c (MDIO 0x09 = 0x6380 for all
      cuts; nothing for gen 2), rtw_pci_link_cfg (the chip's CLKREQ
      module on only when the host enabled CLKREQ in LNKCTL), the
      completion timeout off in DEVCTL2 for the 8821CE;
    - rtw_pci_link_ps: the chip's ASPM L1 module, on only when the host
      enabled L1, turned off around each receive poll on an 8821CE below
      an Intel bridge (rx_no_aspm);
    - disable_aspm (rtw88.disableaspm) leaves CLKREQ and ASPM alone, as
      rtw_pci_disable_aspm does.
}
unit RealtekWirelessAc.PciLink;

{$mode objfpc}

interface

uses
  RealtekWirelessAc.Device;

{ rtw_pci_phy_cfg. }
procedure ConfigurePciePhy(Device: PAcDevice);
{ rtw_pci_link_ps. }
procedure LinkPowerSave(Device: PAcDevice; Enter: Boolean);
{ pci_upstream_bridge(pdev)->vendor == PCI_VENDOR_ID_INTEL. }
function BehindIntelBridge(Device: PAcDevice): Boolean;

implementation

uses
  Runtime.Atomic,
  Io.Pci,
  RealtekWirelessAc.Registers;

const
  PciCapabilityExpress = $10;
  PciExpressLinkControl = $10;
  PciExpressDeviceControl2 = $28;
  PciVendorIntel = $8086;

function DbiRead8(Device: PAcDevice; Address: Word; out Value: Byte): Boolean;
var
  Attempt: Integer;
begin
  Value := 0;
  Write16(Device, RegDbiFlagV1, Address and BitsDbiAddrMask);
  Write8(Device, RegDbiFlagV1 + 2, BitDbiRflag shr 16);
  for Attempt := 1 to RtwPciWrRetryCnt do
  begin
    if Read8(Device, RegDbiFlagV1 + 2) = 0 then
    begin
      Value := Read8(Device, RegDbiRdataV1 + (Address and 3));
      Exit(True);
    end;
    WaitMicroseconds(10);
  end;
  SayValue(Device, 'failed to read DBI register', Address);
  Result := False;
end;

procedure DbiWrite8(Device: PAcDevice; Address: Word; Data: Byte);
var
  WriteAddress, Remainder: Word;
  Attempt: Integer;
begin
  Remainder := Address and not (BitsDbiWren or BitsDbiAddrMask) and $FFFF;
  WriteAddress := Address and BitsDbiAddrMask;
  WriteAddress := WriteAddress or (((1 shl Remainder) shl 12) and BitsDbiWren);
  Write8(Device, RegDbiWdataV1 + Remainder, Data);
  Write16(Device, RegDbiFlagV1, WriteAddress);
  Write8(Device, RegDbiFlagV1 + 2, BitDbiWflag shr 16);
  for Attempt := 1 to RtwPciWrRetryCnt do
  begin
    if Read8(Device, RegDbiFlagV1 + 2) = 0 then
      Exit;
    WaitMicroseconds(10);
  end;
  SayValue(Device, 'failed to write to DBI register', Address);
end;

procedure MdioWrite(Device: PAcDevice; Address: Byte; Data: Word; Gen1: Boolean);
var
  Page: Byte;
  Attempt: Integer;
begin
  Write16(Device, RegMdioV1, Data);
  if Address < RtwPciMdioPgSz then
    Page := 0
  else
    Page := 1;
  if Gen1 then
    Inc(Page, RtwPciMdioPgOffsG1)
  else
    Inc(Page, RtwPciMdioPgOffsG2);
  Write8(Device, RegPcieMixCfg, Address and BitsMdioAddrMask);
  Write8(Device, RegPcieMixCfg + 3, Page);
  WriteMask32(Device, RegPcieMixCfg, BitMdioWflagV1, 1);
  for Attempt := 1 to RtwPciWrRetryCnt do
  begin
    if ReadMask32(Device, RegPcieMixCfg, BitMdioWflagV1) = 0 then
      Exit;
    WaitMicroseconds(10);
  end;
  SayValue(Device, 'failed to write to MDIO register', Address);
end;

procedure SetLinkConfigurationBit(Device: PAcDevice; Bit: Byte; Enable: Boolean);
var
  Value: Byte;
begin
  if Device^.AspmDisabled then
    Exit;
  if not DbiRead8(Device, RtkPcieLinkCfg, Value) then
    Exit;
  if Enable then
    Value := Value or Bit
  else
    Value := Value and not Bit;
  DbiWrite8(Device, RtkPcieLinkCfg, Value);
end;

procedure LinkPowerSave(Device: PAcDevice; Enter: Boolean);
var
  Usage: Int64;
begin
  if (Device^.LinkControl and PciExpressLinkControlAspmL1) = 0 then
    Exit;
  if Enter then
  begin
    { atomic_dec_if_positive(&link_usage) == 0. }
    repeat
      Usage := Device^.LinkUsage;
      if Usage <= 0 then
        Exit;
    until AtomicCompareExchange(PtrUInt(Device^.LinkUsage), PtrUInt(Usage - 1), PtrUInt(Usage)) = PtrUInt(Usage);
    if Usage - 1 = 0 then
      SetLinkConfigurationBit(Device, BitL1SwEn, True);
  end
  else if AtomicIncrement(Device^.LinkUsage) = 1 then
    SetLinkConfigurationBit(Device, BitL1SwEn, False);
end;

procedure ConfigurePciePhy(Device: PAcDevice);
var
  Capability: Word;
  Value: Word;
begin
  { pcie_gen1_param_8821c: cut mask RTW_INTF_PHY_CUT_ALL, IP PHY. }
  MdioWrite(Device, PcieGen1MdioAddress, PcieGen1MdioValue, True);
  { rtw_pci_link_cfg. }
  Capability := FindPciCapability(Device^.Pci, PciCapabilityExpress);
  if Capability = 0 then
  begin
    SayLine(Device, 'failed to read PCI cap');
    Exit;
  end;
  Device^.LinkControl := PciRead16(Device^.Pci, Capability + PciExpressLinkControl);
  if (Device^.LinkControl and PciExpressLinkControlClockRequest) <> 0 then
    SetLinkConfigurationBit(Device, BitClkreqSwEn, True);
  { Disable 8821ce completion timeout by default. }
  Value := PciRead16(Device^.Pci, Capability + PciExpressDeviceControl2);
  PciWrite16(Device^.Pci, Capability + PciExpressDeviceControl2,
    Value or PciExpressDeviceControl2CompletionTimeoutDisable);
end;

function BehindIntelBridge(Device: PAcDevice): Boolean;
var
  Index: Integer;
  Bridge: PPciDevice;
begin
  for Index := 0 to PciDeviceCount - 1 do
  begin
    Bridge := PciDeviceAt(Index);
    if (Bridge = nil) or Bridge^.Removed or (Bridge^.Segment <> Device^.Pci^.Segment) then
      Continue;
    if (Bridge^.HeaderType and $7F) <> 1 then
      Continue;
    { The secondary bus number. }
    if PciRead8(Bridge, $19) = Device^.Pci^.Bus then
      Exit(Bridge^.VendorId = PciVendorIntel);
  end;
  Result := False;
end;

end.
