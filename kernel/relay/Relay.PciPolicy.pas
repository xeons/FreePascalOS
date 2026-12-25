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
  What a PCI grant may write in its function's configuration space
  (docs/architecture/driver-framework-user-mode.md, "PCI configuration
  space"): reads reach the whole function; a write goes through this
  table, register by register.

    the command register      the kernel's: decoding through
                              ControlGrantEnableDevice, bus mastering
                              through ControlGrantEnableDma, interrupt
                              disable is the kernel's INTx protocol
    the status register, the identification, the header type, BARs,
    the expansion ROM, the capability pointer, the interrupt line and pin
                              read-only
    power management          the kernel's (the power calls)
    MSI and MSI-X             the kernel's
    PCI Express               device control (payload, read request,
                              function level reset) the kernel's; link
                              control's ASPM and clock request bits
                              (0, 1, 8) where the driver's policy has
                              DriverPciRightAspm, device control 2's
                              LTR enable (bit 10) with DriverPciRightLtr;
                              the rest read-only
    vendor-specific capabilities (09h, extended 000Bh) past their header
                              allowed
    ranges the policy lists   allowed where nothing above owns them
                              (a chip's own registers, 40h-FFh)
    everything else           refused

  Pure: the layout is read by Relay.PciDevices from the function, so
  this unit is tested on the build machine (make pci-driver-replay-test).
  Linux's VFIO keeps a similar table (drivers/vfio/pci/vfio_pci_config.c:
  the virtualized command, BARs and capability permissions).
}
unit Relay.PciPolicy;

{$mode objfpc}

interface

uses
  PendingDriversAbi;

const
  PciPolicyMaximumVendorCapabilities = 8;

type
  TPciCapabilityRange = record
    Offset: Word;
    Bytes: Word;
  end;

  { Where a function keeps what the kernel owns, found once at binding. }
  TPciConfigLayout = record
    ConfigurationBytes: LongWord;
    { 0: none. }
    PowerOffset: Word;
    MsiOffset: Word;
    MsiBytes: Word;
    MsixOffset: Word;
    ExpressOffset: Word;
    { The vendor-specific capabilities' bodies (after their id and next
      bytes, their length byte included), and the extended ones' (after
      their four bytes of header and four of vendor header). }
    VendorCount: LongWord;
    Vendor: array[0..PciPolicyMaximumVendorCapabilities - 1] of TPciCapabilityRange;
    ExtendedVendorCount: LongWord;
    ExtendedVendor: array[0..PciPolicyMaximumVendorCapabilities - 1] of TPciCapabilityRange;
    { Every capability's header bytes (id and next) and extended header
      (four bytes): never writable. }
    HeaderCount: LongWord;
    Headers: array[0..47] of TPciCapabilityRange;
  end;

  TPciWritePolicy = record
    { DriverPciRight*. }
    Rights: LongWord;
    RangeCount: LongWord;
    Ranges: array[0..DriverPciMaximumConfigRanges - 1] of TAbiDriverPciConfigRange;
  end;

  TPciConfigVerdict = (
    PciWriteAllowed,
    { Allowed for some bits only: the value written is Current with
      those bits replaced (Mask). }
    PciWriteMasked,
    PciWriteBadAccess,
    PciWriteCommand,
    PciWriteReadOnly,
    PciWritePower,
    PciWriteMessages,
    PciWriteExpress,
    PciWriteNotListed
  );

const
  PciExpressDeviceControl = $08;
  PciExpressLinkControl = $10;
  PciExpressDeviceControl2 = $28;
  { Link control: ASPM control (bits 0, 1) and clock request enable (8). }
  PciLinkControlAspmMask = $0103;
  { Device control 2: LTR mechanism enable. }
  PciDeviceControl2LtrEnable = $0400;

{ The verdict on writing Width bytes (1, 2, 4) of Value at Offset of a
  function laid out as Layout, under Policy. Current is what the
  register holds now (the same width at the same offset); for
  PciWriteMasked, Written is what goes to the register (else Value). }
function CheckPciConfigWrite(constref Layout: TPciConfigLayout; constref Policy: TPciWritePolicy;
  Offset, Width, Value, Current: LongWord; out Written: LongWord): TPciConfigVerdict;
{ A word for the verdict, for the logs ("read-only", "the kernel's power
  management"). }
function PciConfigVerdictText(Verdict: TPciConfigVerdict): PChar;
{ Policy from a driver's index entry (TAbiDriverServicePciPolicy):
  unknown rights and ranges outside 40h-FFFh dropped. }
procedure LoadPciWritePolicy(out Policy: TPciWritePolicy; constref Entry: TAbiDriverServicePciPolicy);

implementation

uses
  Runtime.Memory;

function Overlaps(First, Last, RangeOffset, RangeBytes: LongWord): Boolean;
begin
  Result := (RangeBytes > 0) and (First < RangeOffset + RangeBytes) and (RangeOffset <= Last);
end;

function Inside(First, Last, RangeOffset, RangeBytes: LongWord): Boolean;
begin
  Result := (RangeBytes > 0) and (First >= RangeOffset) and (Last < RangeOffset + RangeBytes);
end;

function InVendorCapability(constref Layout: TPciConfigLayout; First, Last: LongWord): Boolean;
var
  Index: LongWord;
begin
  Result := True;
  for Index := 1 to Layout.VendorCount do
    if Inside(First, Last, Layout.Vendor[Index - 1].Offset, Layout.Vendor[Index - 1].Bytes) then
      Exit;
  for Index := 1 to Layout.ExtendedVendorCount do
    if Inside(First, Last, Layout.ExtendedVendor[Index - 1].Offset, Layout.ExtendedVendor[Index - 1].Bytes) then
      Exit;
  Result := False;
end;

function InListedRange(constref Policy: TPciWritePolicy; First, Last: LongWord): Boolean;
var
  Index: LongWord;
begin
  Result := True;
  for Index := 1 to Policy.RangeCount do
    if (First >= Policy.Ranges[Index - 1].First) and (Last <= Policy.Ranges[Index - 1].Last) then
      Exit;
  Result := False;
end;

{ The bits of an Express register a policy right lets through, in the
  register's own position (0: none). }
function ExpressAllowedBits(constref Layout: TPciConfigLayout; constref Policy: TPciWritePolicy;
  First, Last: LongWord; out RegisterOffset: LongWord): LongWord;
begin
  Result := 0;
  RegisterOffset := 0;
  if Layout.ExpressOffset = 0 then
    Exit;
  if ((Policy.Rights and DriverPciRightAspm) <> 0) and
     Inside(First, Last, Layout.ExpressOffset + PciExpressLinkControl, 2) then
  begin
    RegisterOffset := Layout.ExpressOffset + PciExpressLinkControl;
    Result := PciLinkControlAspmMask;
  end
  else if ((Policy.Rights and DriverPciRightLtr) <> 0) and
     Inside(First, Last, Layout.ExpressOffset + PciExpressDeviceControl2, 2) then
  begin
    RegisterOffset := Layout.ExpressOffset + PciExpressDeviceControl2;
    Result := PciDeviceControl2LtrEnable;
  end;
end;

function CheckPciConfigWrite(constref Layout: TPciConfigLayout; constref Policy: TPciWritePolicy;
  Offset, Width, Value, Current: LongWord; out Written: LongWord): TPciConfigVerdict;
var
  Last: LongWord;
  Index: LongWord;
  Bits: LongWord;
  RegisterOffset: LongWord;
  Shift: LongWord;
  Mask: LongWord;
  WidthMask: LongWord;
begin
  Written := Value;
  if not (Width in [1, 2, 4]) or ((Offset mod Width) <> 0) or (Offset + Width > Layout.ConfigurationBytes) then
    Exit(PciWriteBadAccess);
  Last := Offset + Width - 1;
  if Overlaps(Offset, Last, $04, 2) then
    Exit(PciWriteCommand);
  { The standard header: everything but the command register is the
    kernel's or read-only (status, ids, BARs, ROM, the pointer, line
    and pin, the bridge registers of a type 1 header). }
  if Offset < $40 then
    Exit(PciWriteReadOnly);
  for Index := 1 to Layout.HeaderCount do
    if Overlaps(Offset, Last, Layout.Headers[Index - 1].Offset, Layout.Headers[Index - 1].Bytes) then
      Exit(PciWriteReadOnly);
  if (Layout.PowerOffset <> 0) and Overlaps(Offset, Last, Layout.PowerOffset, 8) then
    Exit(PciWritePower);
  if (Layout.MsiOffset <> 0) and Overlaps(Offset, Last, Layout.MsiOffset, Layout.MsiBytes) then
    Exit(PciWriteMessages);
  if (Layout.MsixOffset <> 0) and Overlaps(Offset, Last, Layout.MsixOffset, 12) then
    Exit(PciWriteMessages);
  { PCI Express's capability (v2: 3Ch bytes). }
  if (Layout.ExpressOffset <> 0) and Overlaps(Offset, Last, Layout.ExpressOffset, $3C) then
  begin
    Bits := ExpressAllowedBits(Layout, Policy, Offset, Last, RegisterOffset);
    if Bits = 0 then
      Exit(PciWriteExpress);
    { Within the 16-bit register: only Bits may change. }
    Shift := (Offset - RegisterOffset) * 8;
    if Width = 4 then
      WidthMask := $FFFFFFFF
    else
      WidthMask := (LongWord(1) shl (Width * 8)) - 1;
    Mask := (Bits shr Shift) and WidthMask;
    if Mask = 0 then
      Exit(PciWriteExpress);
    Written := (Current and not Mask) or (Value and Mask);
    if Written = Value then
      Exit(PciWriteAllowed);
    Exit(PciWriteMasked);
  end;
  if InVendorCapability(Layout, Offset, Last) then
    Exit(PciWriteAllowed);
  if InListedRange(Policy, Offset, Last) then
    Exit(PciWriteAllowed);
  Result := PciWriteNotListed;
end;

function PciConfigVerdictText(Verdict: TPciConfigVerdict): PChar;
begin
  case Verdict of
    PciWriteAllowed: Result := 'allowed';
    PciWriteMasked: Result := 'allowed in part';
    PciWriteBadAccess: Result := 'a bad width, offset or alignment';
    PciWriteCommand: Result := 'the command register (the kernel''s: enable calls)';
    PciWriteReadOnly: Result := 'read-only';
    PciWritePower: Result := 'the kernel''s power management';
    PciWriteMessages: Result := 'the kernel''s MSI and MSI-X';
    PciWriteExpress: Result := 'the kernel''s PCI Express control';
  else
    Result := 'not one the driver may write';
  end;
end;

procedure LoadPciWritePolicy(out Policy: TPciWritePolicy; constref Entry: TAbiDriverServicePciPolicy);
var
  Index: LongWord;
  Count: LongWord;
begin
  FillMemory(@Policy, SizeOf(Policy), 0);
  Policy.Rights := Entry.Rights and DriverPciRightsKnown;
  Count := Entry.RangeCount;
  if Count > DriverPciMaximumConfigRanges then
    Count := DriverPciMaximumConfigRanges;
  for Index := 1 to Count do
    if (Entry.Ranges[Index - 1].First >= $40) and (Entry.Ranges[Index - 1].Last <= $FFF) and
       (Entry.Ranges[Index - 1].First <= Entry.Ranges[Index - 1].Last) then
    begin
      Policy.Ranges[Policy.RangeCount] := Entry.Ranges[Index - 1];
      Inc(Policy.RangeCount);
    end;
end;

end.
