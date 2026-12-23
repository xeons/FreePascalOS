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
  The drivers of device tree nodes the kernel drives already, before
  the device manager runs, or through the devices that use them, so
  their nodes are started (and their consumers' links to them hold)
  instead of standing without a driver:

  - gic, gic-v3-its, gic-v2m: the interrupt controller the HAL runs
    (Hal.Gic, from Firmware.DeviceTreeMachine) - the node at its
    distributor's (ITS's, frame's) address; any other GIC is declined;
  - arch-timer, psci, rtc-pl031: the generic timer, PSCI, the PL031
    the HAL uses (the first such node, as the HAL takes it);
  - simple-pm-bus: "simple-bus", "simple-mfd", "simple-pm-bus", "isa",
    "arm,amba-bus" (Linux's simple-pm-bus driver binds simple-bus nodes
    too and only populates them: the tree's nodes below are ours
    already);
  - fixed-clock: a clock of a fixed rate (consumers read its
    "clock-frequency");
  - pci-host-generic: an ECAM host bridge (Io.Pci enumerated it from
    the tree, Firmware.DeviceTreePci);
  - brcmstb-reset, brcm-rescal-reset, bcm2712-mip: the Pi 5's reset
    controllers and MSI controllers, which Drivers.BrcmResets and
    Drivers.Bcm2712Mip operate for the PCIe host that names them;
  - raspberrypi-firmware (the firmware's mailbox interface: started
    when the mailbox answers; its "mboxes" link makes it wait for the
    mailbox) and raspberrypi-clk (the firmware's clocks, which
    Power.BoardClocks and the drivers ask it for).

  All need nothing beyond the device manager (DeviceServicePlatform).
}
unit Drivers.DeviceTreePlatform;

{$mode objfpc}

interface

procedure RegisterDeviceTreePlatformDrivers;

implementation

uses
  DeviceTree.Blob,
  Firmware.DeviceTree,
  Firmware.DeviceTreeMachine,
  Io.DeviceMatching,
  Io.DeviceTreeMatching,
  Io.DeviceNodes,
  Io.PlatformDevices,
  Io.DeviceTreeBus,
  Io.DeviceTreeDrivers,
  Drivers.VideoCoreMailbox;

type
  TPart = (PartGic, PartGicIts, PartGicFrame, PartTimer, PartPsci, PartRtc, PartBus, PartFixedClock, PartEcamHost,
    PartResets, PartRescal, PartMip, PartFirmware, PartFirmwareClocks);

const
  PartNames: array[TPart] of PChar = ('gic', 'gic-v3-its', 'gic-v2m', 'arch-timer', 'psci', 'rtc-pl031',
    'simple-pm-bus', 'fixed-clock', 'pci-host-generic', 'brcmstb-reset', 'brcm-rescal-reset', 'bcm2712-mip',
    'raspberrypi-firmware', 'raspberrypi-clk');
  GicIds: array[0..5] of PChar = ('arm,gic-400', 'arm,cortex-a15-gic', 'arm,gic-v2', 'arm,cortex-a9-gic',
    'arm,cortex-a7-gic', 'arm,gic-v3');
  GicItsIds: array[0..0] of PChar = ('arm,gic-v3-its');
  GicFrameIds: array[0..0] of PChar = ('arm,gic-v2m-frame');
  TimerIds: array[0..1] of PChar = ('arm,armv8-timer', 'arm,armv7-timer');
  PsciIds: array[0..2] of PChar = ('arm,psci-1.0', 'arm,psci-0.2', 'arm,psci');
  RtcIds: array[0..0] of PChar = ('arm,pl031');
  BusIds: array[0..4] of PChar = ('simple-bus', 'simple-mfd', 'simple-pm-bus', 'isa', 'arm,amba-bus');
  FixedClockIds: array[0..0] of PChar = ('fixed-clock');
  EcamHostIds: array[0..0] of PChar = ('pci-host-ecam-generic');
  ResetIds: array[0..0] of PChar = ('brcm,brcmstb-reset');
  RescalIds: array[0..0] of PChar = ('brcm,bcm7216-pcie-sata-rescal');
  MipIds: array[0..0] of PChar = ('brcm,bcm2712-mip');
  FirmwareIds: array[0..0] of PChar = ('raspberrypi,bcm2835-firmware');
  FirmwareClockIds: array[0..0] of PChar = ('raspberrypi,firmware-clocks');

var
  Matches: array[TPart] of array[0..6] of TDeviceMatch;
  Descriptions: array[TPart] of TDriverDescription;

{ The node's first memory range starts at Address. }
function NodeIsAt(Node: PDeviceNode; Address: QWord): Boolean;
var
  Device: PPlatformDevice;
begin
  Device := PlatformDeviceOfNode(Node);
  Result := (Address <> 0) and (Device <> nil) and (Device^.Resources.MemoryCount > 0) and
    (Device^.Resources.Memory[0].Start = Address);
end;

{ The node is the first enabled one with a compatible string of Ids (the
  one the HAL takes). }
function NodeIsFirstOf(Node: PDeviceNode; const Ids: array of PChar): Boolean;
var
  Index: Integer;
  Found: LongInt;
begin
  for Index := 0 to High(Ids) do
  begin
    Found := FindCompatibleNode(SystemDeviceTree^, NoNode, Ids[Index]);
    if Found <> NoNode then
      Exit(Found = Node^.BusIndex);
  end;
  Result := False;
end;

function Kept(Node: PDeviceNode; Taken: Boolean; Declined: PChar): TDeviceStartStatus;
begin
  if Taken then
  begin
    NoteDeviceTaken(Node);
    Exit(DeviceStartOk);
  end;
  SetNodeReason(Node, Declined);
  Result := DeviceStartDeclined;
end;

function StartGic(Node: PDeviceNode): TDeviceStartStatus;
var
  Gic: TDeviceTreeGic;
begin
  Result := Kept(Node, DescribeDeviceTreeGic(Gic) and NodeIsAt(Node, Gic.DistributorAddress),
    'not the interrupt controller the kernel runs');
end;

function StartGicIts(Node: PDeviceNode): TDeviceStartStatus;
var
  Gic: TDeviceTreeGic;
begin
  Result := Kept(Node, DescribeDeviceTreeGic(Gic) and NodeIsAt(Node, Gic.ItsAddress),
    'not the ITS the kernel uses');
end;

function StartGicFrame(Node: PDeviceNode): TDeviceStartStatus;
var
  Gic: TDeviceTreeGic;
begin
  Result := Kept(Node, DescribeDeviceTreeGic(Gic) and NodeIsAt(Node, Gic.MessageFrameAddress),
    'not the message frame the kernel uses');
end;

function StartTimer(Node: PDeviceNode): TDeviceStartStatus;
begin
  Result := Kept(Node, NodeIsFirstOf(Node, TimerIds), 'not the timer the kernel uses');
end;

function StartPsci(Node: PDeviceNode): TDeviceStartStatus;
begin
  Result := Kept(Node, NodeIsFirstOf(Node, PsciIds), 'not the PSCI node the kernel uses');
end;

function StartRtc(Node: PDeviceNode): TDeviceStartStatus;
begin
  Result := Kept(Node, NodeIsFirstOf(Node, RtcIds), 'not the clock the kernel uses');
end;

function StartAlways(Node: PDeviceNode): TDeviceStartStatus;
begin
  Result := Kept(Node, True, nil);
end;

function StartFirmware(Node: PDeviceNode): TDeviceStartStatus;
begin
  if VideoCoreMailboxIsAvailable then
    Exit(Kept(Node, True, nil));
  SetNodeReason(Node, 'the VideoCore mailbox does not answer');
  Result := DeviceStartFailed;
end;

procedure RegisterPart(Part: TPart; const Ids: array of PChar; Start: TStartDeviceRoutine);
begin
  FillCompatibleMatches(Matches[Part], Ids);
  RegisterDeviceTreeDriver(Descriptions[Part], PartNames[Part], @Matches[Part][0], DeviceServicePlatform, Start);
end;

procedure RegisterDeviceTreePlatformDrivers;
begin
  RegisterPart(PartGic, GicIds, @StartGic);
  RegisterPart(PartGicIts, GicItsIds, @StartGicIts);
  RegisterPart(PartGicFrame, GicFrameIds, @StartGicFrame);
  RegisterPart(PartTimer, TimerIds, @StartTimer);
  RegisterPart(PartPsci, PsciIds, @StartPsci);
  RegisterPart(PartRtc, RtcIds, @StartRtc);
  RegisterPart(PartBus, BusIds, @StartAlways);
  RegisterPart(PartFixedClock, FixedClockIds, @StartAlways);
  RegisterPart(PartEcamHost, EcamHostIds, @StartAlways);
  RegisterPart(PartResets, ResetIds, @StartAlways);
  RegisterPart(PartRescal, RescalIds, @StartAlways);
  RegisterPart(PartMip, MipIds, @StartAlways);
  RegisterPart(PartFirmware, FirmwareIds, @StartFirmware);
  RegisterPart(PartFirmwareClocks, FirmwareClockIds, @StartAlways);
end;

end.
