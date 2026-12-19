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
  What the configuration space of a GPU and the bridges above it says
  about whether the GPU can be reached at all (docs/architecture/amd-graphics.md, "A
  discrete GPU on a laptop"): a bridge forwards a memory range only
  inside its windows and with its memory decoding on, a PCI Express
  port's link must be up (Data Link Layer Link Active, where the port
  reports it), and the function must be in D0 for its registers to
  answer. A laptop's firmware may leave the discrete GPU in D3, its
  root port's link down (D3cold: the platform cut its power), or never
  give it the windows; touching the registers then reads all ones at
  best and, on some machines, makes the platform stop or power off.
  Pure: AmdGpu.PciPath reads the registers, the host tests check the
  decoding.

  The layouts are those of the PCI-to-PCI Bridge Architecture and PCI
  Express Base specifications (the type 1 header's windows, the power
  management capability's PMCSR, the PCI Express capability's link
  registers), as Linux's include/uapi/linux/pci_regs.h names them.
}
unit AmdGpu.BusPath;

{$mode objfpc}

interface

const
  { The type 1 header (a bridge). }
  BridgePrimaryBus = $18;
  BridgeSecondaryBus = $19;
  BridgeSubordinateBus = $1A;
  BridgeMemoryWindow = $20;
  BridgePrefetchableWindow = $24;
  BridgePrefetchableBaseUpper = $28;
  BridgePrefetchableLimitUpper = $2C;

  { The power management capability: control and status. }
  PowerManagementControlStatus = 4;
  PowerStateMask = 3;
  { Set: going from D3hot to D0 keeps the function's state. }
  PowerNoSoftReset = $0008;

  { The PCI Express capability. }
  ExpressCapabilities = $02;
  ExpressLinkCapabilities = $0C;
  ExpressLinkStatus = $12;
  ExpressSlotCapabilities = $14;
  { Bits 7:4 of the capabilities register: what the port is. }
  ExpressTypeShift = 4;
  ExpressTypeMask = $F;
  ExpressTypeEndpoint = 0;
  ExpressTypeLegacyEndpoint = 1;
  ExpressTypeRootPort = 4;
  ExpressTypeUpstreamPort = 5;
  ExpressTypeDownstreamPort = 6;
  LinkActiveReportingCapable = LongWord(1) shl 20;
  LinkStatusDataLinkActive = Word(1) shl 13;
  LinkStatusTraining = Word(1) shl 11;
  LinkStatusSpeedMask = $000F;
  LinkStatusWidthShift = 4;
  LinkStatusWidthMask = $003F;

type
  { A bridge's two memory windows (bus addresses, limits inclusive). }
  TAmdBridgeWindows = record
    MemoryOpen: Boolean;
    MemoryBase: QWord;
    MemoryLimit: QWord;
    PrefetchableOpen: Boolean;
    PrefetchableBase: QWord;
    PrefetchableLimit: QWord;
  end;

  TAmdLinkState = (
    { The port does not report its data link layer's state. }
    AmdLinkUnknown,
    AmdLinkActive,
    { The link is down: nothing behind the port answers. }
    AmdLinkDown);

{ The windows from the dwords at BridgeMemoryWindow,
  BridgePrefetchableWindow, BridgePrefetchableBaseUpper and
  BridgePrefetchableLimitUpper. }
procedure DecodeBridgeWindows(MemoryWindow, PrefetchableWindow, PrefetchableBaseUpper, PrefetchableLimitUpper: LongWord;
  out Windows: TAmdBridgeWindows);

{ Whether [Start, Start + Bytes) lies wholly in one of the windows. }
function BridgeForwards(constref Windows: TAmdBridgeWindows; Start, Bytes: QWord): Boolean;

{ D0 to D3 from the power management control and status register. }
function PciPowerStateOf(ControlStatus: Word): LongInt;

{ What the port's link registers say (LinkCapabilities is the 32-bit
  link capabilities register, LinkStatus the 16-bit link status). }
function PciLinkStateOf(LinkCapabilities: LongWord; LinkStatus: Word): TAmdLinkState;

{ The port type from the PCI Express capabilities register. }
function PciExpressTypeOf(Capabilities: Word): LongWord;

{ Whether a function reading Value as its vendor and device ids
  answers: all ones is what a missing or powered-off function reads. }
function PciFunctionAnswers(IdDword: LongWord): Boolean;

implementation

const
  WindowAddressMask = $FFF0;
  WindowGranuleLast = $FFFFF;
  PrefetchableIs64Bit = $1;
  PrefetchableTypeMask = $F;

procedure DecodeBridgeWindows(MemoryWindow, PrefetchableWindow, PrefetchableBaseUpper, PrefetchableLimitUpper: LongWord;
  out Windows: TAmdBridgeWindows);
var
  Is64Bit: Boolean;
begin
  { Bits 15:4 of each 16-bit half are address bits 31:20; the limit's
    low 20 bits are all ones. }
  Windows.MemoryBase := QWord(MemoryWindow and WindowAddressMask) shl 16;
  Windows.MemoryLimit := (QWord((MemoryWindow shr 16) and WindowAddressMask) shl 16) or WindowGranuleLast;
  Windows.MemoryOpen := Windows.MemoryBase <= Windows.MemoryLimit;
  Is64Bit := (PrefetchableWindow and PrefetchableTypeMask) = PrefetchableIs64Bit;
  Windows.PrefetchableBase := QWord(PrefetchableWindow and WindowAddressMask) shl 16;
  Windows.PrefetchableLimit := (QWord((PrefetchableWindow shr 16) and WindowAddressMask) shl 16) or
    WindowGranuleLast;
  if Is64Bit then
  begin
    Windows.PrefetchableBase := Windows.PrefetchableBase or (QWord(PrefetchableBaseUpper) shl 32);
    Windows.PrefetchableLimit := Windows.PrefetchableLimit or (QWord(PrefetchableLimitUpper) shl 32);
  end;
  Windows.PrefetchableOpen := Windows.PrefetchableBase <= Windows.PrefetchableLimit;
end;

function RangeInside(Start, Bytes, Base, Limit: QWord): Boolean;
begin
  Result := (Bytes > 0) and (Start >= Base) and (Start <= Limit) and (Bytes - 1 <= Limit - Start);
end;

function BridgeForwards(constref Windows: TAmdBridgeWindows; Start, Bytes: QWord): Boolean;
begin
  Result := (Windows.MemoryOpen and RangeInside(Start, Bytes, Windows.MemoryBase, Windows.MemoryLimit)) or
    (Windows.PrefetchableOpen and RangeInside(Start, Bytes, Windows.PrefetchableBase, Windows.PrefetchableLimit));
end;

function PciPowerStateOf(ControlStatus: Word): LongInt;
begin
  Result := ControlStatus and PowerStateMask;
end;

function PciLinkStateOf(LinkCapabilities: LongWord; LinkStatus: Word): TAmdLinkState;
begin
  if LinkStatus = $FFFF then
    Exit(AmdLinkDown);
  if (LinkCapabilities and LinkActiveReportingCapable) = 0 then
    Exit(AmdLinkUnknown);
  if (LinkStatus and LinkStatusDataLinkActive) <> 0 then
    Result := AmdLinkActive
  else
    Result := AmdLinkDown;
end;

function PciExpressTypeOf(Capabilities: Word): LongWord;
begin
  Result := (Capabilities shr ExpressTypeShift) and ExpressTypeMask;
end;

function PciFunctionAnswers(IdDword: LongWord): Boolean;
begin
  Result := (IdDword <> $FFFFFFFF) and ((IdDword and $FFFF) <> $FFFF) and ((IdDword and $FFFF) <> 0);
end;

end.
