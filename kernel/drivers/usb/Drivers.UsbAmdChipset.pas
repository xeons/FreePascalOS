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
  The AMD south bridges' USB quirks every host controller driver shares,
  as Linux 7.3.7's drivers/usb/host/pci-quirks.c:

  - the chipset found once (usb_amd_find_chipset_info with
    amd_chipset_sb_type_init): the SMBus function's vendor, device and
    revision tell the generation (SB600, SB700, SB800, Hudson-2, Bolton,
    Yangtze, Taishan); the north bridge (9601h, 1510h, 9600h) where the
    PLL quirk needs it;
  - the hang symptom of SB600 and early SB700 (usb_amd_hang_symptom_quirk),
    SB800's prefetch (usb_amd_prefetch_quirk), Yangtze's and Taishan's
    remote wakeup (usb_hcd_amd_remote_wakeup_quirk);
  - the PLL quirk (usb_amd_quirk_pll): while isochronous transfers run on
    an SB700 up to revision 3Bh, SB800, Hudson-2 or Bolton, the A-link's
    power management is held off (the alink registers through the PM
    index port CD6h and the AB register window, and the north bridge's
    PCIe power down bits), so streams do not stutter; counted across
    every controller (amd_chipset.isoc_reqs).

  The PLL routines run at dispatch level under their own spin lock
  (amd_lock), as Linux's.
}
unit Drivers.UsbAmdChipset;

{$mode objfpc}

interface

type
  TAmdChipsetGeneration = (AmdNotChipset, AmdSb600, AmdSb700, AmdSb800, AmdHudson2, AmdBolton, AmdYangtze,
    AmdTaishan, AmdUnknownChipset);

{ usb_amd_find_chipset_info: found on the first call (passive level). }
procedure FindUsbAmdChipset;
function UsbAmdChipsetGeneration: TAmdChipsetGeneration;
function UsbAmdChipsetRevision: Byte;
function UsbAmdHangSymptomQuirk: Boolean;
function UsbAmdPrefetchQuirk: Boolean;
function UsbAmdQuirkPllCheck: Boolean;
function UsbAmdRemoteWakeupQuirk: Boolean;
{ usb_amd_quirk_pll_disable and _enable (counted). Any level. }
procedure UsbAmdQuirkPllDisable;
procedure UsbAmdQuirkPllEnable;
{ How many disables are outstanding (for the log and tests). }
function UsbAmdPllDisables: LongInt;

implementation

uses
  Io.Pci,
  Hal.PortIo,
  Kernel.SpinLock,
  Kernel.PriorityLevel;

const
  VendorAti = $1002;
  VendorAmd = $1022;
  DeviceAtiSbx00Smbus = $4385;
  DeviceAmdHudson2Smbus = $780B;
  DeviceAmdTaishanSmbus = $145C;

  AbRegisterBarLow = $E0;
  AbRegisterBarHigh = $E1;
  AbRegisterBarSb700 = $F0;
  AxIndexC = $30;
  AxDataC = $34;
  PmIndexPort = $CD6;
  PmDataPort = $CD7;

  NbPcieIndexAddress = $E0;
  NbPcieIndexData = $E4;
  PcieProcessorControl = $10040;
  BifNb = $10002;
  NbPif0PowerDown0 = $01100012;
  NbPif0PowerDown1 = $01100013;

var
  Probed: Boolean = False;
  Generation: TAmdChipsetGeneration = AmdNotChipset;
  Revision: Byte = 0;
  SmbusDevice: PPciDevice = nil;
  NorthBridge: PPciDevice = nil;
  NorthBridgeType: Integer = 0;
  NeedsPllQuirk: Boolean = False;
  IsochronousRequests: LongInt = 0;
  AmdLock: TSpinLock;

function FindFunction(VendorId, DeviceId: Word): PPciDevice;
var
  Index: Integer;
  Device: PPciDevice;
begin
  for Index := 0 to PciDeviceCount - 1 do
  begin
    Device := PciDeviceAt(Index);
    if (Device <> nil) and not Device^.Removed and (Device^.VendorId = VendorId) and (Device^.DeviceId = DeviceId) then
      Exit(Device);
  end;
  Result := nil;
end;

{ amd_chipset_sb_type_init. }
function FindSouthBridge: Boolean;
begin
  Generation := AmdUnknownChipset;
  Revision := 0;
  SmbusDevice := FindFunction(VendorAti, DeviceAtiSbx00Smbus);
  if SmbusDevice <> nil then
  begin
    Revision := SmbusDevice^.Revision;
    if (Revision >= $10) and (Revision <= $1F) then
      Generation := AmdSb600
    else if (Revision >= $30) and (Revision <= $3F) then
      Generation := AmdSb700
    else if (Revision >= $40) and (Revision <= $4F) then
      Generation := AmdSb800;
  end
  else
  begin
    SmbusDevice := FindFunction(VendorAmd, DeviceAmdHudson2Smbus);
    if SmbusDevice <> nil then
    begin
      Revision := SmbusDevice^.Revision;
      if (Revision >= $11) and (Revision <= $14) then
        Generation := AmdHudson2
      else if (Revision >= $15) and (Revision <= $18) then
        Generation := AmdBolton
      else if (Revision >= $39) and (Revision <= $3A) then
        Generation := AmdYangtze;
    end
    else
    begin
      SmbusDevice := FindFunction(VendorAmd, DeviceAmdTaishanSmbus);
      if SmbusDevice <> nil then
      begin
        Revision := SmbusDevice^.Revision;
        Generation := AmdTaishan;
      end
      else
      begin
        Generation := AmdNotChipset;
        Exit(False);
      end;
    end;
  end;
  Result := True;
end;

procedure FindUsbAmdChipset;
begin
  if Probed then
    Exit;
  Probed := True;
  InitializeSpinLock(AmdLock);
  if not FindSouthBridge then
    Exit;
  case Generation of
    AmdSb700:
      NeedsPllQuirk := Revision <= $3B;
    AmdSb800, AmdHudson2, AmdBolton:
      NeedsPllQuirk := True;
  else
    NeedsPllQuirk := False;
  end;
  if not NeedsPllQuirk then
    Exit;
  NorthBridge := FindFunction(VendorAmd, $9601);
  if NorthBridge <> nil then
    NorthBridgeType := 1
  else
  begin
    NorthBridge := FindFunction(VendorAmd, $1510);
    if NorthBridge <> nil then
      NorthBridgeType := 2
    else
    begin
      NorthBridge := FindFunction(VendorAmd, $9600);
      if NorthBridge <> nil then
        NorthBridgeType := 3;
    end;
  end;
end;

function UsbAmdChipsetGeneration: TAmdChipsetGeneration;
begin
  FindUsbAmdChipset;
  Result := Generation;
end;

function UsbAmdChipsetRevision: Byte;
begin
  FindUsbAmdChipset;
  Result := Revision;
end;

function UsbAmdHangSymptomQuirk: Boolean;
begin
  FindUsbAmdChipset;
  { SB600 and early SB700 hang. }
  Result := (Generation = AmdSb600) or ((Generation = AmdSb700) and (Revision >= $3A) and (Revision <= $3B));
end;

function UsbAmdPrefetchQuirk: Boolean;
begin
  FindUsbAmdChipset;
  Result := Generation = AmdSb800;
end;

function UsbAmdQuirkPllCheck: Boolean;
begin
  FindUsbAmdChipset;
  Result := NeedsPllQuirk;
end;

function UsbAmdRemoteWakeupQuirk: Boolean;
begin
  FindUsbAmdChipset;
  Result := (Generation = AmdYangtze) or (Generation = AmdTaishan);
end;

{ usb_amd_quirk_pll: the A-link's power management off (Disable) while
  isochronous transfers run anywhere, on again when the last ends. }
procedure QuirkPll(Disable: Boolean);
var
  PreviousLevel: TPriorityLevel;
  Address: LongWord;
  Value: LongWord;
  Bit: LongWord;
  NotBit: LongWord;
begin
  if not Probed then
    Exit;
  PreviousLevel := AcquireSpinLock(AmdLock);
  if Disable then
  begin
    Inc(IsochronousRequests);
    if IsochronousRequests > 1 then
    begin
      ReleaseSpinLock(AmdLock, PreviousLevel);
      Exit;
    end;
  end
  else
  begin
    Dec(IsochronousRequests);
    if IsochronousRequests > 0 then
    begin
      ReleaseSpinLock(AmdLock, PreviousLevel);
      Exit;
    end;
  end;
  if Disable then
  begin
    Bit := 0;
    NotBit := 1;
  end
  else
  begin
    Bit := 1;
    NotBit := 0;
  end;
  if (Generation = AmdSb800) or (Generation = AmdHudson2) or (Generation = AmdBolton) then
  begin
    { outb_p and inb_p: each with the port delay. }
    WritePortByte(PmIndexPort, AbRegisterBarLow);
    WaitForPortIo;
    Address := ReadPortByte(PmDataPort);
    WaitForPortIo;
    WritePortByte(PmIndexPort, AbRegisterBarHigh);
    WaitForPortIo;
    Address := Address or (LongWord(ReadPortByte(PmDataPort)) shl 8);
    WaitForPortIo;
    WritePortLongWord(Word(Address), $30);
    WaitForPortIo;
    WritePortLongWord(Word(Address + 4), $40);
    WaitForPortIo;
    WritePortLongWord(Word(Address), $34);
    WaitForPortIo;
    Value := ReadPortLongWord(Word(Address + 4));
    WaitForPortIo;
  end
  else if (Generation = AmdSb700) and (Revision <= $3B) and (SmbusDevice <> nil) then
  begin
    Address := PciRead32(SmbusDevice, AbRegisterBarSb700);
    WritePortLongWord(Word(Address), AxIndexC);
    WritePortLongWord(Word(Address + 4), $40);
    WritePortLongWord(Word(Address), AxDataC);
    Value := ReadPortLongWord(Word(Address + 4));
  end
  else
  begin
    ReleaseSpinLock(AmdLock, PreviousLevel);
    Exit;
  end;
  if Disable then
  begin
    Value := Value and not LongWord($08);
    Value := Value or (LongWord(1) shl 4) or (LongWord(1) shl 9);
  end
  else
  begin
    Value := Value or $08;
    Value := Value and not ((LongWord(1) shl 4) or (LongWord(1) shl 9));
  end;
  WritePortLongWord(Word(Address + 4), Value);
  if NorthBridge = nil then
  begin
    ReleaseSpinLock(AmdLock, PreviousLevel);
    Exit;
  end;
  if (NorthBridgeType = 1) or (NorthBridgeType = 3) then
  begin
    PciWrite32(NorthBridge, NbPcieIndexAddress, PcieProcessorControl);
    Value := PciRead32(NorthBridge, NbPcieIndexData);
    Value := Value and not (LongWord(1) or (LongWord(1) shl 3) or (LongWord(1) shl 4) or (LongWord(1) shl 9) or
      (LongWord(1) shl 12));
    Value := Value or Bit or (Bit shl 3) or (Bit shl 12);
    Value := Value or (NotBit shl 4) or (NotBit shl 9);
    PciWrite32(NorthBridge, NbPcieIndexData, Value);
    PciWrite32(NorthBridge, NbPcieIndexAddress, BifNb);
    Value := PciRead32(NorthBridge, NbPcieIndexData);
    Value := Value and not (LongWord(1) shl 8);
    Value := Value or (Bit shl 8);
    PciWrite32(NorthBridge, NbPcieIndexData, Value);
  end
  else if NorthBridgeType = 2 then
  begin
    PciWrite32(NorthBridge, NbPcieIndexAddress, NbPif0PowerDown0);
    Value := PciRead32(NorthBridge, NbPcieIndexData);
    if Disable then
      Value := Value and not (LongWord($3F) shl 7)
    else
      Value := Value or (LongWord($3F) shl 7);
    PciWrite32(NorthBridge, NbPcieIndexData, Value);
    PciWrite32(NorthBridge, NbPcieIndexAddress, NbPif0PowerDown1);
    Value := PciRead32(NorthBridge, NbPcieIndexData);
    if Disable then
      Value := Value and not (LongWord($3F) shl 7)
    else
      Value := Value or (LongWord($3F) shl 7);
    PciWrite32(NorthBridge, NbPcieIndexData, Value);
  end;
  ReleaseSpinLock(AmdLock, PreviousLevel);
end;

procedure UsbAmdQuirkPllDisable;
begin
  QuirkPll(True);
end;

procedure UsbAmdQuirkPllEnable;
begin
  QuirkPll(False);
end;

function UsbAmdPllDisables: LongInt;
begin
  Result := IsochronousRequests;
end;

end.
