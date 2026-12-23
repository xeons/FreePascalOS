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
  Which requester ids an IOMMU may see a PCI function's DMA come with,
  and whether the function is isolated from its neighbours (DMA
  remapping's groups, Io.DmaRemapping). Written from the PCI Express
  rules and the behaviour Linux implements (pci_for_each_dma_alias,
  pci_acs_enabled, pci_device_group and the DMA alias quirks), not
  from its code.

  The ids, in order: the function's own; the ones broken devices use
  for some of their DMA (functions 0 or 1 of the same slot, a fixed
  function, from Linux's quirk lists); then going up the buses: a
  PCIe-to-PCI bridge takes over its devices' transactions with its
  secondary bus number and function 0 (unless it is an ASPEED bridge
  that does not), a PCI-to-PCIe bridge and any conventional bridge
  with its own id (or, for the PCIe-to-PCI bridges that forget to say
  they are PCIe, with the secondary bus number as above). PCIe root,
  upstream and downstream ports pass ids through.

  Isolation (ACS): a downstream or root port keeps peer-to-peer
  traffic from its devices only with source validation, request and
  completion redirect and upstream forwarding on (SV, RR, CR, UF; a
  capability the port lacks counts as on, except egress control).
  Single-function endpoints are isolated; functions of a multifunction
  device are when their own ACS says so. Conventional PCI never is.
  Intel's root complex integrated endpoints are (VT-d 3.16). The
  vendor quirks Linux has for root ports that are isolated without
  saying so (older Intel PCHs, which need a chipset register set
  first, AMD's SB700-era south bridges and some server parts) are not
  taken: such ports are grouped as not isolated, which is safe and
  only makes groups larger.
}
unit Io.DmaAliases;

{$mode objfpc}

interface

uses
  Io.Pci;

const
  MaximumDmaAliases = 8;
  { Requester ids: bus shl 8, device shl 3, function. }

type
  TDmaAliasList = record
    Count: Integer;
    Ids: array[0..MaximumDmaAliases - 1] of Word;
  end;

{ The function's requester id. }
function PciRequesterId(Pci: PPciDevice): Word;
{ Every requester id Pci's DMA may arrive with, its own first. }
procedure CollectDmaAliases(Pci: PPciDevice; out Aliases: TDmaAliasList);
{ True if Pci's ACS (or its kind) keeps its DMA from reaching its
  neighbours directly. }
function PciFunctionIsIsolated(Pci: PPciDevice): Boolean;
{ The bridge whose secondary bus is Bus, or nil (a root bus). }
function PciBridgeAbove(Segment: Word; Bus: Byte): PPciDevice;
{ The function's header says it is part of a multifunction device. }
function PciFunctionIsMultifunction(Pci: PPciDevice): Boolean;
{ The PCI Express port type (PciExpressType*), or -1 for conventional
  PCI. }
function PciExpressType(Pci: PPciDevice): Integer;

const
  PciExpressTypeEndpoint = 0;
  PciExpressTypeLegacyEndpoint = 1;
  PciExpressTypeRootPort = 4;
  PciExpressTypeUpstream = 5;
  PciExpressTypeDownstream = 6;
  PciExpressTypeToPciBridge = 7;
  PciExpressTypeFromPciBridge = 8;
  PciExpressTypeIntegratedEndpoint = 9;
  PciExpressTypeEventCollector = 10;

implementation

const
  ConfigurationSecondaryBus = $19;
  HeaderTypeMask = $7F;
  HeaderTypeBridge = 1;
  HeaderMultifunction = $80;
  ExtendedCapabilityStart = $100;
  ExtendedCapabilityAcs = $000D;
  AcsSourceValidation = $0001;
  AcsRequestRedirect = $0004;
  AcsCompletionRedirect = $0008;
  AcsUpstreamForwarding = $0010;
  AcsEgressControl = $0020;
  RequiredAcs = AcsSourceValidation or AcsRequestRedirect or AcsCompletionRedirect or AcsUpstreamForwarding;

type
  TAliasQuirk = record
    VendorId: Word;
    DeviceId: Word;
  end;

const
  { Linux's quirk_dma_func0_alias: DMA also as function 0. }
  FunctionZeroAliases: array[0..3] of TAliasQuirk = (
    (VendorId: $1180; DeviceId: $E832), (VendorId: $1180; DeviceId: $E476),
    (VendorId: $6766; DeviceId: $3D40), (VendorId: $6766; DeviceId: $3D41));
  { quirk_dma_func1_alias: DMA also as function 1 (Marvell SATA, TTI,
    JMicron JMB388, Lite-On). }
  FunctionOneAliases: array[0..18] of TAliasQuirk = (
    (VendorId: $1B4B; DeviceId: $9120), (VendorId: $1B4B; DeviceId: $9123), (VendorId: $1B4B; DeviceId: $9125),
    (VendorId: $1B4B; DeviceId: $9128), (VendorId: $1B4B; DeviceId: $9130), (VendorId: $1B4B; DeviceId: $9170),
    (VendorId: $1B4B; DeviceId: $9172), (VendorId: $1B4B; DeviceId: $917A), (VendorId: $1B4B; DeviceId: $9182),
    (VendorId: $1B4B; DeviceId: $9183), (VendorId: $1B4B; DeviceId: $91A0), (VendorId: $1B4B; DeviceId: $9215),
    (VendorId: $1B4B; DeviceId: $9220), (VendorId: $1B4B; DeviceId: $9230), (VendorId: $1B4B; DeviceId: $9235),
    (VendorId: $1103; DeviceId: $0642), (VendorId: $1103; DeviceId: $0645), (VendorId: $197B; DeviceId: $2392),
    (VendorId: $1C28; DeviceId: $0122));
  { quirk_use_pcie_bridge_dma_alias: conventional-looking bridges that
    are PCIe-to-PCI bridges (ASMedia ASM1083/1085, Tundra, ITE, Intel
    82801). }
  BridgeAliasQuirks: array[0..4] of TAliasQuirk = (
    (VendorId: $1B21; DeviceId: $1080), (VendorId: $10E3; DeviceId: $8113),
    (VendorId: $1283; DeviceId: $8892), (VendorId: $1283; DeviceId: $8893),
    (VendorId: $8086; DeviceId: $244E));
  { quirk_aspeed_pci_bridge_no_alias. }
  NoAliasBridges: array[0..0] of TAliasQuirk = ((VendorId: $1A03; DeviceId: $1150));

function Matches(Pci: PPciDevice; const Quirks: array of TAliasQuirk): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(Quirks) do
    if (Quirks[Index].VendorId = Pci^.VendorId) and (Quirks[Index].DeviceId = Pci^.DeviceId) then
      Exit(True);
  Result := False;
end;

function PciFunctionIsMultifunction(Pci: PPciDevice): Boolean;
begin
  { Io.Pci keeps the header type without its multifunction bit. }
  Result := (PciRead8(Pci, PciConfigurationHeaderType) and HeaderMultifunction) <> 0;
end;

function PciRequesterId(Pci: PPciDevice): Word;
begin
  Result := (Word(Pci^.Bus) shl 8) or (Word(Pci^.Device) shl 3) or Pci^.FunctionNumber;
end;

function PciExpressType(Pci: PPciDevice): Integer;
var
  Offset: Word;
begin
  Offset := FindPciCapability(Pci, PciCapabilityExpress);
  if Offset = 0 then
    Exit(-1);
  Result := (PciRead16(Pci, Offset + 2) shr 4) and $F;
end;

function PciBridgeAbove(Segment: Word; Bus: Byte): PPciDevice;
var
  Index: Integer;
  Candidate: PPciDevice;
begin
  for Index := 0 to PciDeviceCount - 1 do
  begin
    Candidate := PciDeviceAt(Index);
    if (Candidate^.Segment = Segment) and not Candidate^.Removed and
       ((Candidate^.HeaderType and HeaderTypeMask) = HeaderTypeBridge) and
       (PciRead8(Candidate, ConfigurationSecondaryBus) = Bus) and (Bus <> 0) then
      Exit(Candidate);
  end;
  Result := nil;
end;

procedure Add(var Aliases: TDmaAliasList; Id: Word);
var
  Index: Integer;
begin
  for Index := 0 to Aliases.Count - 1 do
    if Aliases.Ids[Index] = Id then
      Exit;
  if Aliases.Count < MaximumDmaAliases then
  begin
    Aliases.Ids[Aliases.Count] := Id;
    Inc(Aliases.Count);
  end;
end;

procedure CollectDmaAliases(Pci: PPciDevice; out Aliases: TDmaAliasList);
var
  Own: Word;
  Bridge: PPciDevice;
  Bus: Byte;
  Hops: Integer;
  Secondary: Byte;
begin
  Aliases.Count := 0;
  Own := PciRequesterId(Pci);
  Add(Aliases, Own);
  if Matches(Pci, FunctionZeroAliases) then
    Add(Aliases, Own and not 7);
  if Matches(Pci, FunctionOneAliases) then
    Add(Aliases, (Own and not 7) or 1);
  { quirk_fixed_dma_alias: Adaptec 3405 (9005:0285 with subsystem
    9005:02bb or 9005:02bc) also uses 01.0 of its bus. }
  if (Pci^.VendorId = $9005) and (Pci^.DeviceId = $0285) and
     ((PciRead32(Pci, $2C) = $02BB9005) or (PciRead32(Pci, $2C) = $02BC9005)) then
    Add(Aliases, (Word(Pci^.Bus) shl 8) or (1 shl 3));
  Bus := Pci^.Bus;
  Hops := 0;
  while Hops < 32 do
  begin
    Bridge := PciBridgeAbove(Pci^.Segment, Bus);
    if Bridge = nil then
      Break;
    Secondary := PciRead8(Bridge, ConfigurationSecondaryBus);
    case PciExpressType(Bridge) of
      PciExpressTypeRootPort, PciExpressTypeUpstream, PciExpressTypeDownstream:
        ;
      PciExpressTypeToPciBridge:
        if not Matches(Bridge, NoAliasBridges) then
          Add(Aliases, Word(Secondary) shl 8);
      PciExpressTypeFromPciBridge:
        Add(Aliases, PciRequesterId(Bridge));
      -1:
        if Matches(Bridge, BridgeAliasQuirks) and (PciBridgeAbove(Bridge^.Segment, Bridge^.Bus) <> nil) and
           (PciExpressType(PciBridgeAbove(Bridge^.Segment, Bridge^.Bus)) >= 0) and
           (PciExpressType(PciBridgeAbove(Bridge^.Segment, Bridge^.Bus)) <> PciExpressTypeToPciBridge) then
          Add(Aliases, Word(Secondary) shl 8)
        else
          Add(Aliases, PciRequesterId(Bridge));
    end;
    Bus := Bridge^.Bus;
    Inc(Hops);
  end;
end;

function FindExtendedCapability(Pci: PPciDevice; Id: Word): Word;
var
  Offset: Word;
  Header: LongWord;
  Steps: Integer;
begin
  Result := 0;
  if (Pci^.Configuration = nil) or (FindPciCapability(Pci, PciCapabilityExpress) = 0) then
    Exit;
  Offset := ExtendedCapabilityStart;
  Steps := 0;
  while (Offset >= ExtendedCapabilityStart) and (Steps < 64) do
  begin
    Header := PciRead32(Pci, Offset);
    if (Header = 0) or (Header = $FFFFFFFF) then
      Exit;
    if (Header and $FFFF) = Id then
      Exit(Offset);
    Offset := (Header shr 20) and $FFC;
    Inc(Steps);
  end;
end;

{ pci_acs_flags_enabled: what the capability lacks is hard-wired on,
  egress control excepted. }
function AcsFlagsEnabled(Pci: PPciDevice): Boolean;
var
  Offset: Word;
  Capabilities: Word;
  Wanted: Word;
begin
  Offset := FindExtendedCapability(Pci, ExtendedCapabilityAcs);
  if Offset = 0 then
    Exit(False);
  Capabilities := PciRead16(Pci, Offset + 4);
  Wanted := RequiredAcs and (Capabilities or AcsEgressControl);
  Result := (PciRead16(Pci, Offset + 6) and Wanted) = Wanted;
end;

function PciFunctionIsIsolated(Pci: PPciDevice): Boolean;
var
  Kind: Integer;
  Multifunction: Boolean;
begin
  Kind := PciExpressType(Pci);
  { pci_quirk_rciep_acs. }
  if (Pci^.VendorId = $8086) and (Kind = PciExpressTypeIntegratedEndpoint) then
    Exit(True);
  Multifunction := PciFunctionIsMultifunction(Pci);
  case Kind of
    -1, PciExpressTypeToPciBridge, PciExpressTypeFromPciBridge, PciExpressTypeEventCollector:
      Result := False;
    PciExpressTypeDownstream, PciExpressTypeRootPort:
      Result := AcsFlagsEnabled(Pci);
    PciExpressTypeEndpoint, PciExpressTypeUpstream, PciExpressTypeLegacyEndpoint,
    PciExpressTypeIntegratedEndpoint:
      if Multifunction then
        Result := AcsFlagsEnabled(Pci)
      else
        Result := True;
  else
    Result := True;
  end;
end;

end.
