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
  Intel's ICH9 LPC bridges (QEMU's q35 has one, 8086:2918), as Linux
  7.3.7's drivers/mfd/lpc_ich.c makes their cells, on the
  "isa-bridge.lpc-ich" sub-function the ISA bridge driver
  (Drivers.PciBridge) gives every Intel LPC bridge: only the TCO
  watchdog's here (lpc_ich_init_wdt). The ACPI I/O base from 40h (bits
  7 to 15; 0: "I/O space for ACPI uninitialized"), the ACPI space
  enabled in the ACPI control register at 44h (bit 7, the old value
  given back at the stop as lpc_ich_restore_config_space), the TCO
  ports at the base plus 60h, and the GCS register with NO_REBOOT at
  RCBA (F0h, bits 14 to 31, bit 0 its enable: "RCBA is disabled by
  hardware/BIOS") plus 3410h: the itco-wdt sub-function
  (Drivers.IntelTcoWatchdog) with iTCO version 2. Linux's table has
  every LPC bridge from the ICH0 on; only the ICH9 family's entries are
  here (the other chips' TCO versions and GPIO, SPI and pin control
  cells are not built). When the firmware has a WDAT table the TCO is
  left to it (acpi_has_watchdog, Drivers.WdatWatchdog).
}
unit Drivers.LpcIch;

{$mode objfpc}

interface

procedure RegisterLpcIchDriver;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Runtime.Text,
  Io.Pci,
  Io.PciBus,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.DeviceManager,
  Io.SubFunctionMatching,
  Io.SubFunctions,
  Io.Watchdog,
  Debug.Output;

const
  AcpiBase = $40;
  AcpiControl = $44;
  AcpiControlEnable = $80;
  AcpiBaseMask = $0000FF80;
  TcoOffset = $60;
  RcbaRegister = $F0;
  RcbaMask = $FFFFC000;
  GcsOffset = $3410;

type
  TLpcChip = record
    DeviceId: Word;
    Name: PChar;
    TcoVersion: LongWord;
  end;

const
  { lpc_ich_ids and lpc_chipset_info, the ICH9 family. }
  LpcChips: array[0..5] of TLpcChip = (
    (DeviceId: $2912; Name: 'ICH9DH'; TcoVersion: 2),
    (DeviceId: $2914; Name: 'ICH9DO'; TcoVersion: 2),
    (DeviceId: $2916; Name: 'ICH9R'; TcoVersion: 2),
    (DeviceId: $2917; Name: 'ICH9M-E'; TcoVersion: 2),
    (DeviceId: $2918; Name: 'ICH9'; TcoVersion: 2),
    (DeviceId: $2919; Name: 'ICH9M'; TcoVersion: 2));

type
  PLpcBridge = ^TLpcBridge;
  TLpcBridge = record
    Pci: PPciDevice;
    SavedAcpiControl: Byte;
  end;

var
  Bridge: TLpcBridge;

function ChipOf(DeviceId: Word): LongInt;
var
  Index: LongInt;
begin
  for Index := Low(LpcChips) to High(LpcChips) do
    if LpcChips[Index].DeviceId = DeviceId then
      Exit(Index);
  Result := -1;
end;

function StartLpcBridge(Node: PDeviceNode): TDeviceStartStatus;
var
  Pci: PPciDevice;
  Chip: LongInt;
  Base, Rcba: LongWord;
  Identity: TSubFunctionIdentity;
  Cell: PDeviceNode;
begin
  Pci := PciOfNode(SubFunctionParent(Node));
  Chip := -1;
  if Pci <> nil then
    Chip := ChipOf(Pci^.DeviceId);
  if Chip < 0 then
  begin
    SetNodeReason(Node, 'an LPC bridge whose cells this driver does not know (only the ICH9 family''s)');
    Exit(DeviceStartDeclined);
  end;
  if AcpiHasWatchdog then
  begin
    SetNodeReason(Node, 'the firmware''s WDAT watchdog is used instead of the TCO');
    Exit(DeviceStartDeclined);
  end;
  Base := PciRead32(Pci, AcpiBase) and AcpiBaseMask;
  if Base = 0 then
  begin
    SetNodeReason(Node, 'I/O space for ACPI uninitialized');
    Exit(DeviceStartDeclined);
  end;
  Rcba := PciRead32(Pci, RcbaRegister);
  if (Rcba and 1) = 0 then
  begin
    SetNodeReason(Node, 'RCBA is disabled by hardware/BIOS (no TCO watchdog)');
    Exit(DeviceStartDeclined);
  end;
  Bridge.Pci := Pci;
  { lpc_ich_enable_acpi_space. }
  Bridge.SavedAcpiControl := PciRead8(Pci, AcpiControl);
  PciWrite8(Pci, AcpiControl, Bridge.SavedAcpiControl or AcpiControlEnable);
  ZeroMemory(@Identity, SizeOf(Identity));
  CopyText(@Identity.Name[0], 'lpc-ich.itco-wdt', SizeOf(Identity.Name));
  Cell := CreateSubFunctionNode(Node, 'itco', Identity, 'Intel TCO watchdog', nil);
  if Cell <> nil then
  begin
    LockDeviceTree;
    SetNodeIntegerProperty(Cell, 'itco.version', LpcChips[Chip].TcoVersion);
    SetNodeIntegerProperty(Cell, 'itco.tco-base', Base + TcoOffset);
    SetNodeIntegerProperty(Cell, 'itco.gcs', (Rcba and RcbaMask) + GcsOffset);
    SetNodeTextProperty(Cell, 'itco.name', LpcChips[Chip].Name);
    UnlockDeviceTree;
  end;
  Node^.DriverContext := @Bridge;
  DebugBeginMessage;
  DebugWriteTag('lpc-ich');
  DebugWrite(LpcChips[Chip].Name);
  DebugWrite(' LPC bridge: TCO watchdog at ports 0x');
  DebugWriteHex(Base + TcoOffset, 4);
  DebugWriteLine('');
  DebugEndMessage;
  Result := DeviceStartOk;
end;

function StopLpcBridge(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
begin
  Result := True;
end;

procedure RemoveLpcBridge(Node: PDeviceNode);
begin
  { lpc_ich_restore_config_space. }
  if Bridge.Pci <> nil then
    PciWrite8(Bridge.Pci, AcpiControl, Bridge.SavedAcpiControl);
  Bridge.Pci := nil;
  Node^.DriverContext := nil;
end;

var
  LpcMatches: array[0..1] of TDeviceMatch;
  LpcDescription: TDriverDescription;

procedure RegisterLpcIchDriver;
begin
  LpcMatches[0] := SubFunctionNameMatch(DeviceBusSubFunction, 'isa-bridge.lpc-ich', 0, nil);
  LpcMatches[1] := EndOfMatches;
  RegisterBusDriver(LpcDescription, DeviceBusSubFunction, 'lpc-ich', @LpcMatches[0], DeviceServiceIoSystem,
    @StartLpcBridge);
  LpcDescription.StopDevice := @StopLpcBridge;
  LpcDescription.RemoveDevice := @RemoveLpcBridge;
end;

end.
