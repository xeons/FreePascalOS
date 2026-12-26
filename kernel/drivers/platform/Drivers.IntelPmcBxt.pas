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
  The power management controller of Intel's Broxton, Apollo Lake and
  Gemini Lake SoCs (ACPI INT34D2), as Linux 7.3.7's drivers/mfd/
  intel_pmc_bxt.c makes its cells: only the TCO watchdog's here. Its
  first memory range is the IPC block, the GCR 1000h past it (4 KiB);
  its first I/O range is the ACPI I/O base, the TCO 60h past it (16
  ports) and SMI_EN 40h past it. The cell, "intel-pmc-bxt.itco-wdt"
  for Drivers.IntelTcoWatchdog: iTCO version 5, "Apollo Lake SoC",
  NO_REBOOT through the GCR's PMC_CFG (08h) bit 4 (no_reboot_use_pmc).
  Not made, as when the firmware has a WDAT table (acpi_has_watchdog).
  Not built: the SCU IPC (intel_scu_ipc), the P-unit's and telemetry's
  cells, the simplecmd and northpeak attributes.
}
unit Drivers.IntelPmcBxt;

{$mode objfpc}

interface

procedure RegisterIntelPmcBxtDriver;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Runtime.Text,
  Io.PlatformDevices,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.DeviceManager,
  Io.AcpiMatching,
  Io.AcpiPlatformDrivers,
  Io.SubFunctionMatching,
  Io.SubFunctions,
  Io.Watchdog,
  Debug.Output;

const
  GcrOffset = $1000;
  GcrPmcConfiguration = $08;
  TcoOffset = $60;

function StartPmc(Node: PDeviceNode): TDeviceStartStatus;
var
  Device: PPlatformDevice;
  Identity: TSubFunctionIdentity;
  Cell: PDeviceNode;
  IpcBase, IoBase: QWord;
begin
  Device := PlatformDeviceOfNode(Node);
  if Device = nil then
    Exit(DeviceStartDeclined);
  if Device^.Resources.MemoryCount < 1 then
  begin
    SetNodeReason(Node, 'Failed to get IPC resource');
    Exit(DeviceStartFailed);
  end;
  IpcBase := Device^.Resources.Memory[0].Start;
  Node^.DriverContext := Device;
  if AcpiHasWatchdog then
    Exit(DeviceStartOk);
  if Device^.Resources.IoCount < 1 then
  begin
    SetNodeReason(Node, 'Failed to get IO resource');
    Exit(DeviceStartFailed);
  end;
  IoBase := Device^.Resources.Io[0].Start;
  ZeroMemory(@Identity, SizeOf(Identity));
  CopyText(@Identity.Name[0], 'intel-pmc-bxt.itco-wdt', SizeOf(Identity.Name));
  Cell := CreateSubFunctionNode(Node, 'itco', Identity, 'Intel TCO watchdog', nil);
  if Cell <> nil then
  begin
    LockDeviceTree;
    SetNodeIntegerProperty(Cell, 'itco.version', 5);
    SetNodeIntegerProperty(Cell, 'itco.tco-base', IoBase + TcoOffset);
    SetNodeIntegerProperty(Cell, 'itco.gcs', IpcBase + GcrOffset + GcrPmcConfiguration);
    SetNodeIntegerProperty(Cell, 'itco.no-reboot-pmc', 1);
    SetNodeTextProperty(Cell, 'itco.name', 'Apollo Lake SoC');
    UnlockDeviceTree;
  end;
  DebugBeginMessage;
  DebugWriteTag('intel-pmc-bxt');
  DebugWrite('TCO watchdog at ports 0x');
  DebugWriteHex(IoBase + TcoOffset, 4);
  DebugWriteLine('');
  DebugEndMessage;
  Result := DeviceStartOk;
end;

function StopPmc(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
begin
  Result := True;
end;

var
  Matches: array[0..1] of TDeviceMatch;
  Description: TDriverDescription;

procedure RegisterIntelPmcBxtDriver;
begin
  Matches[0] := AcpiIdMatch(DeviceBusAcpi, 'INT34D2', nil);
  Matches[1] := EndOfMatches;
  RegisterBusDriver(Description, DeviceBusAcpi, 'intel-pmc-bxt', @Matches[0], DeviceServiceIoSystem, @StartPmc);
  Description.StopDevice := @StopPmc;
end;

end.
