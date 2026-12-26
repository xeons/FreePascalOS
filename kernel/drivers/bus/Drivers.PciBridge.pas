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
  PCI-to-PCI bridges and PCI Express ports (Linux's pcieport): their
  nodes are the parents, and so the suppliers, of what is below them,
  and this driver is what starts them. It does nothing to the bridge
  yet: the windows and bus numbers are Io.Pci's and Io.PciResources's,
  hot plug Io.PciHotplug's, error reporting and containment (AER, DPC)
  Io.PciErrorReporting's (started before the device manager binds, so
  boot errors are seen). PME and hot plug interrupts would share the
  port's interrupt with them when they come.

  ISA (LPC) bridges likewise ("isa-bridge"): the ACPI devices the
  namespace puts below one (the embedded controller, the keyboard
  controller, COM ports, the RTC) are nodes below its node
  (Io.AcpiBus), so it is started for them. Linux's lpc_ich binds
  Intel's LPC bridges for their cells (the TCO watchdog, GPIO, SPI);
  here the bridge stays this driver's and an Intel one gets the
  "isa-bridge.lpc-ich" sub-function, which Drivers.LpcIch drives.

  Stopping (docs/architecture/stop-and-start.md; Linux's
  pcie_portdrv_remove): what is below stops first (the plan's
  children), the bridge itself has nothing to let go; the stop's fence
  turns its bus mastering off, so its start after a stop turns it back
  on (the functions below cannot reach memory through it otherwise).

  Runtime power (migration phase 4a; pcie_portdrv_probe and
  pcie_portdrv_pm_ops): a PCI Express port that may go to D3
  (Io.PciPower's pci_bridge_d3_possible) suspends 100 ms after the last
  function below it did, allowed as Linux allows it; the PCI core does
  the rest (D3hot, or D3cold through the port's _PR3: a laptop's
  discrete GPU). Its idle and suspend routines refuse while what is
  below may not go to D3 (bridge_d3). Its removal needs nothing: the
  device manager puts the bus's settings back.
}
unit Drivers.PciBridge;

{$mode objfpc}

interface

procedure RegisterPciBridgeDriver;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Runtime.Text,
  Io.Pci,
  Io.PciBus,
  Io.SubFunctionMatching,
  Io.SubFunctions,
  Io.PciPower,
  Io.RuntimePowerEngine,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.DeviceManager;

const
  CommandBusMaster = $0004;

var
  Matches: array[0..1] of TDeviceMatch;
  Description: TDriverDescription;
  IsaMatches: array[0..1] of TDeviceMatch;
  IsaDescription: TDriverDescription;

function StartBridge(Node: PDeviceNode): TDeviceStartStatus;
var
  Pci: PPciDevice;
begin
  Pci := PciOfNode(Node);
  if (Node^.StopCount > 0) and (Pci <> nil) and not Pci^.Removed then
    PciWrite16(Pci, PciConfigurationCommand, PciRead16(Pci, PciConfigurationCommand) or CommandBusMaster);
  SetUpPciPortRuntimePower(Node);
  Result := DeviceStartOk;
end;

{ pcie_port_runtime_idle. }
function PortIdle(Node: PDeviceNode): Boolean;
begin
  Result := PciPortMaySuspend(Node);
end;

{ pcie_port_runtime_suspend: the port's services have nothing to save
  (hot plug ports never suspend here). }
function PortSuspend(Node: PDeviceNode): TRuntimePowerAnswer;
begin
  if not PciPortMaySuspend(Node) then
    Exit(RuntimePowerBusy);
  Result := RuntimePowerDone;
end;

function PortResume(Node: PDeviceNode): TRuntimePowerAnswer;
begin
  Result := RuntimePowerDone;
end;

function StopBridge(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
begin
  Result := True;
end;

procedure RemoveBridge(Node: PDeviceNode);
begin
end;

function StartIsaBridge(Node: PDeviceNode): TDeviceStartStatus;
var
  Pci: PPciDevice;
  Identity: TSubFunctionIdentity;
begin
  Result := StartBridge(Node);
  Pci := PciOfNode(Node);
  if (Pci = nil) or (Pci^.VendorId <> $8086) then
    Exit;
  ZeroMemory(@Identity, SizeOf(Identity));
  CopyText(@Identity.Name[0], 'isa-bridge.lpc-ich', SizeOf(Identity.Name));
  Identity.VendorId := Pci^.VendorId;
  Identity.DeviceId := Pci^.DeviceId;
  CreateSubFunctionNode(Node, 'lpc', Identity, 'Intel LPC functions', nil);
end;

procedure RegisterPciBridgeDriver;
begin
  Matches[0] := PciClassMatch(MatchAny, $060400, $FFFF00, nil);
  Matches[1] := EndOfMatches;
  RegisterPciDriver(Description, 'pci-bridge', @Matches[0], DeviceServiceBuses, @StartBridge);
  Description.StopDevice := @StopBridge;
  Description.RemoveDevice := @RemoveBridge;
  Description.RuntimeIdle := @PortIdle;
  Description.RuntimeSuspend := @PortSuspend;
  Description.RuntimeResume := @PortResume;
  IsaMatches[0] := PciClassMatch(MatchAny, $060100, $FFFF00, nil);
  IsaMatches[1] := EndOfMatches;
  RegisterPciDriver(IsaDescription, 'isa-bridge', @IsaMatches[0], DeviceServiceBuses, @StartIsaBridge);
  IsaDescription.StopDevice := @StopBridge;
  IsaDescription.RemoveDevice := @RemoveBridge;
end;

end.
