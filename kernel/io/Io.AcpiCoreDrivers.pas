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
  The drivers of the ACPI devices the kernel's ACPI code drives itself
  (migration phase 1, the ACPI step): each a description with Linux's
  match table, binding the device's node as it is made (the buses'
  service), so the code that drives the device asks which devices its
  driver has (AcpiDriverDevice) instead of walking the namespace for an
  id, and a driver turned off (driver.disable=battery) has none.

    ec              PNP0C09 (ec.c's ec_device_ids, with the ECDT's
                    pseudo id LNXEC, which is no node here): the
                    boot controller only, which
                    Io.AcpiEmbeddedController connected while the
                    namespace loaded (as Linux's boot EC); another is
                    declined;
    battery         PNP0C0A, MSHW0146 (battery.c): Io.AcpiPower;
    ac              ACPI0003 (ac.c): Power.Platform;
    button          PNP0C0C, LNXPWRBN, PNP0C0E, LNXSLPBN, PNP0C0D
                    (button.c): the lid for Power.Platform, the control
                    method buttons' Notify and the fixed buttons' events
                    for Io.AcpiEvents;
    thermal         LNXTHERM (thermal.c): Io.AcpiPower;
    processor       ACPI0007, LNXCPU (processor_driver.c): Io.AcpiPower
                    tells them the capabilities;
    acpi-lps0       PNP0D80, the low power S0 device (x86/s2idle.c's
                    lps0_device_ids): Io.LowPowerStandby;
    amd-pmc         AMDI0005-AMDI000C, AMD0004, AMD0005 (amd/pmc):
                    Drivers.AmdPmc;
    cros-ec-lpc     GOOG0004, FRMWC004 (cros_ec_lpc.c): Power.Platform
                    starts the Framework EC when it has one, and its
                    functions become sub-nodes of the node
                    (Drivers.ChromeEcCellDrivers); stopping it stops
                    them, then releases the controller;
    i8042           the keyboard and auxiliary port ids
                    (i8042-acpipnpio.h): the controller was probed
                    before the namespace (Io.InputDevices); the driver
                    says the namespace has it;
    rtc-cmos        PNP0B00-PNP0B02;
    hpet            PNP0103 (the timer itself is the HPET table's,
                    Hal.Hpet);
  and what Linux's scan handlers and the PNP system driver take, so the
  devices below them (a parent is a supplier) start and an honoured
  _DEP on a PCI interrupt link is met:
    pci-link        PNP0C0F (the links are evaluated through _PRT by
                    Io.InterruptRouting);
    container       ACPI0004, PNP0A05, PNP0A06 (the Raspberry Pi 4's
                    peripherals are below an ACPI0004);
    processor-container  ACPI0010;
    system          PNP0C01, PNP0C02 (motherboard resources).

  The lists are written as the nodes bind (the startup thread, before
  the threads that use them start), and under the AML interpreter's
  lock when an administrator's action stops or starts a driver again
  (migration phase 3, docs/architecture/stop-and-start.md): its
  StopDevice takes the device off its driver's list (after the code
  that drives it let it go: TAcpiCoreHooks.Stop), and the code that
  reads the list hears of it (Changed: the battery and thermal driver's
  thread lists them again, the platform thread its lid and adapters,
  suspend to idle its LPS0 device). Those that cannot stop say why:
  the boot embedded controller (AML's own supplier), the ChromeOS EC
  (the platform thread's for the whole boot), the CMOS clock and the
  HPET (the kernel's clocks, not this driver's) and the PCI interrupt
  links (routed once for every PCI line).
}
unit Io.AcpiCoreDrivers;

{$mode objfpc}

interface

uses
  Io.PlatformDevices,
  Io.DeviceNodes;

type
  TAcpiCoreDriver = (
    AcpiDriverEc,
    AcpiDriverBattery,
    AcpiDriverAc,
    AcpiDriverButton,
    AcpiDriverThermal,
    AcpiDriverProcessor,
    AcpiDriverLps0,
    AcpiDriverAmdPmc,
    AcpiDriverChromeEcLpc,
    AcpiDriverI8042,
    AcpiDriverRtcCmos,
    AcpiDriverHpet,
    AcpiDriverPciLink,
    AcpiDriverContainer,
    AcpiDriverProcessorContainer,
    AcpiDriverSystemBoard);

const
  MaximumAcpiDriverDevices = 32;

type
  { What the code that drives a core driver's devices does around a
    stop (each optional). Stop: before the device leaves the list, it
    lets the device go (False: it could not, the node fails). Started:
    after a start, the first at boot too (Node^.StopCount > 0 after a
    stop); False fails the start. Changed: after the list changed by a stop or a start after
    one (not at boot), outside the interpreter's lock. }
  TAcpiCoreHooks = record
    Stop: function(Device: PPlatformDevice; Node: PDeviceNode): Boolean;
    Started: function(Device: PPlatformDevice; Node: PDeviceNode): Boolean;
    Changed: procedure;
  end;

{ Io.BuiltinDrivers. }
procedure RegisterAcpiCoreDrivers;
{ The code driving Driver's devices; at start, before any action. }
procedure SetAcpiCoreDriverHooks(Driver: TAcpiCoreDriver; constref Hooks: TAcpiCoreHooks);
function AcpiDriverDeviceCount(Driver: TAcpiCoreDriver): Integer;
function AcpiDriverDevice(Driver: TAcpiCoreDriver; Index: Integer): PPlatformDevice;
{ The first of Driver's devices with Id, nil if none. }
function AcpiDriverDeviceWithId(Driver: TAcpiCoreDriver; Id: PChar): PPlatformDevice;
{ Node (a PAmlNode) is a device the driver has. Safe from AML (a
  Notify): only reads the list. }
function AcpiDriverHasNode(Driver: TAcpiCoreDriver; Node: Pointer): Boolean;
{ The device node of the device in Driver's list whose namespace node
  is Node (nil if none): where its class devices go. }
function AcpiDriverDeviceNodeOf(Driver: TAcpiCoreDriver; Node: Pointer): PDeviceNode;
{ The button driver has the FADT's fixed power and sleep buttons
  (LNXPWRBN, LNXSLPBN). }
procedure FixedButtonsBound(out PowerButton, SleepButton: Boolean);

implementation

uses
  Abi.SystemCalls,
  Io.DeviceMatching,
  Io.DeviceManager,
  Io.AcpiNamespace,
  Io.AcpiMatching,
  Io.AcpiEmbeddedController,
  Io.AcpiPlatformDrivers;

const
  MaximumIds = 32;
  DriverNames: array[TAcpiCoreDriver] of PChar = (
    'ec', 'battery', 'ac', 'button', 'thermal', 'processor', 'acpi-lps0', 'amd-pmc', 'cros-ec-lpc', 'i8042',
    'rtc-cmos', 'hpet', 'pci-link', 'container', 'processor-container', 'system');

  EcIds: array[0..1] of PChar = ('PNP0C09', nil);
  BatteryIds: array[0..2] of PChar = ('PNP0C0A', 'MSHW0146', nil);
  AcIds: array[0..1] of PChar = ('ACPI0003', nil);
  ButtonIds: array[0..5] of PChar = ('PNP0C0C', 'LNXPWRBN', 'PNP0C0E', 'LNXSLPBN', 'PNP0C0D', nil);
  ThermalIds: array[0..1] of PChar = ('LNXTHERM', nil);
  ProcessorIds: array[0..2] of PChar = ('ACPI0007', 'LNXCPU', nil);
  Lps0Ids: array[0..1] of PChar = ('PNP0D80', nil);
  AmdPmcIds: array[0..10] of PChar = ('AMDI0005', 'AMDI0006', 'AMDI0007', 'AMDI0008', 'AMDI0009', 'AMDI000A',
    'AMDI000B', 'AMDI000C', 'AMD0004', 'AMD0005', nil);
  ChromeEcIds: array[0..2] of PChar = ('GOOG0004', 'FRMWC004', nil);
  I8042Ids: array[0..26] of PChar = ('PNP0300', 'PNP0301', 'PNP0302', 'PNP0303', 'PNP0304', 'PNP0305', 'PNP0306',
    'PNP0309', 'PNP030A', 'PNP030B', 'PNP0320', 'PNP0343', 'PNP0344', 'PNP0345', 'CPQA0D7',
    'AUI0200', 'FJC6000', 'FJC6001', 'PNP0F03', 'PNP0F0B', 'PNP0F0E', 'PNP0F12', 'PNP0F13', 'PNP0F19', 'PNP0F1C',
    'SYN0801', nil);
  RtcIds: array[0..3] of PChar = ('PNP0B00', 'PNP0B01', 'PNP0B02', nil);
  HpetIds: array[0..1] of PChar = ('PNP0103', nil);
  PciLinkIds: array[0..1] of PChar = ('PNP0C0F', nil);
  ContainerIds: array[0..3] of PChar = ('ACPI0004', 'PNP0A05', 'PNP0A06', nil);
  ProcessorContainerIds: array[0..1] of PChar = ('ACPI0010', nil);
  SystemBoardIds: array[0..2] of PChar = ('PNP0C01', 'PNP0C02', nil);

type
  TDriverSlot = record
    Description: TDriverDescription;
    Matches: array[0..MaximumIds - 1] of TDeviceMatch;
    Count: Integer;
    Devices: array[0..MaximumAcpiDriverDevices - 1] of PPlatformDevice;
  end;

const
  { Why the drivers that cannot stop cannot. }
  EcRefusal: PChar = 'the boot embedded controller is the namespace''s own supplier: AML reads and writes its region ' +
    '(batteries, thermal zones, the lid) and its queries come as GPE events; as Linux keeps its boot EC, it is ' +
    'never stopped';
  RtcRefusal: PChar = 'the kernel reads and sets the wall clock and its alarms in the CMOS clock itself (Hal); this ' +
    'node only names it';
  HpetRefusal: PChar = 'the HPET is the kernel''s clock source and event timer, set up from the HPET table before any ' +
    'driver (Hal.Hpet)';
  PciLinkRefusal: PChar = 'the PCI interrupt links are routed once for every PCI interrupt line (Io.InterruptRouting); ' +
    'the lines connected through them stay';

var
  Slots: array[TAcpiCoreDriver] of TDriverSlot;
  DriverHooks: array[TAcpiCoreDriver] of TAcpiCoreHooks;
  FixedPowerButtonBound: Boolean;
  FixedSleepButtonBound: Boolean;

procedure FixedButtonsBound(out PowerButton, SleepButton: Boolean);
begin
  PowerButton := FixedPowerButtonBound;
  SleepButton := FixedSleepButtonBound;
end;

function DriverOf(Node: PDeviceNode): TAcpiCoreDriver;
var
  Driver: TAcpiCoreDriver;
begin
  for Driver := Low(TAcpiCoreDriver) to High(TAcpiCoreDriver) do
    if Node^.Driver = @Slots[Driver].Description then
      Exit(Driver);
  Result := AcpiDriverSystemBoard;
end;

{ What a driver checks before it takes the device; '' if nothing stops it. }
function RefusalOf(Driver: TAcpiCoreDriver; Device: PPlatformDevice): PChar;
begin
  Result := nil;
  if (Driver = AcpiDriverEc) and ((Device^.Node = nil) or (Device^.Node <> EmbeddedControllerNode)) then
    Result := 'only the boot embedded controller (connected as the namespace loaded) is driven';
end;

{ Takes Device off Driver's list; the interpreter's lock held. }
procedure TakeOffList(Driver: TAcpiCoreDriver; Device: PPlatformDevice);
var
  Index: Integer;
  Found: Integer;
begin
  Found := -1;
  for Index := 0 to Slots[Driver].Count - 1 do
    if Slots[Driver].Devices[Index] = Device then
      Found := Index;
  if Found < 0 then
    Exit;
  for Index := Found to Slots[Driver].Count - 2 do
    Slots[Driver].Devices[Index] := Slots[Driver].Devices[Index + 1];
  Dec(Slots[Driver].Count);
  Slots[Driver].Devices[Slots[Driver].Count] := nil;
end;

function StartCoreDevice(Node: PDeviceNode): TDeviceStartStatus;
var
  Driver: TAcpiCoreDriver;
  Device: PPlatformDevice;
  Refusal: PChar;
begin
  Driver := DriverOf(Node);
  Device := PlatformDeviceOfNode(Node);
  if Device = nil then
  begin
    { The fixed buttons have no namespace device. }
    if Driver = AcpiDriverButton then
    begin
      if AcpiIdentityHasId(Node^.Acpi, 'LNXPWRBN') then
        FixedPowerButtonBound := True;
      if AcpiIdentityHasId(Node^.Acpi, 'LNXSLPBN') then
        FixedSleepButtonBound := True;
      Node^.DriverContext := nil;
      if (Node^.StopCount > 0) and Assigned(DriverHooks[Driver].Changed) then
        DriverHooks[Driver].Changed();
      Exit(DeviceStartOk);
    end;
    SetNodeReason(Node, 'not a device of the namespace');
    Exit(DeviceStartDeclined);
  end;
  Refusal := RefusalOf(Driver, Device);
  if Refusal <> nil then
  begin
    SetNodeReason(Node, Refusal);
    Exit(DeviceStartDeclined);
  end;
  if Slots[Driver].Count >= MaximumAcpiDriverDevices then
  begin
    SetNodeReason(Node, 'the driver has as many devices as it keeps');
    Exit(DeviceStartFailed);
  end;
  { A start after a stop changes a list others read. }
  if Node^.StopCount > 0 then
    LockAmlInterpreter;
  Slots[Driver].Devices[Slots[Driver].Count] := Device;
  Inc(Slots[Driver].Count);
  if Node^.StopCount > 0 then
    UnlockAmlInterpreter;
  Device^.DriverName := DriverNames[Driver];
  Node^.DriverContext := Device;
  if Assigned(DriverHooks[Driver].Started) and not DriverHooks[Driver].Started(Device, Node) then
  begin
    LockAmlInterpreter;
    TakeOffList(Driver, Device);
    UnlockAmlInterpreter;
    Device^.DriverName := nil;
    Node^.DriverContext := nil;
    SetNodeReason(Node, 'its device did not come up again (the log says why)');
    Exit(DeviceStartFailed);
  end;
  if (Node^.StopCount > 0) and Assigned(DriverHooks[Driver].Changed) then
    DriverHooks[Driver].Changed();
  Result := DeviceStartOk;
end;

{ --- Stop and removal (docs/architecture/stop-and-start.md) ------------- }

{ The driver's code lets the device go, then it leaves the list (the
  fixed buttons, which have no device, their flag). }
function StopCoreDevice(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
var
  Driver: TAcpiCoreDriver;
  Device: PPlatformDevice;
begin
  Driver := DriverOf(Node);
  Device := PPlatformDevice(Node^.DriverContext);
  if Assigned(DriverHooks[Driver].Stop) and not DriverHooks[Driver].Stop(Device, Node) then
    Exit(False);
  LockAmlInterpreter;
  if Device <> nil then
    TakeOffList(Driver, Device)
  else if Driver = AcpiDriverButton then
  begin
    if AcpiIdentityHasId(Node^.Acpi, 'LNXPWRBN') then
      FixedPowerButtonBound := False;
    if AcpiIdentityHasId(Node^.Acpi, 'LNXSLPBN') then
      FixedSleepButtonBound := False;
  end;
  UnlockAmlInterpreter;
  if Assigned(DriverHooks[Driver].Changed) then
    DriverHooks[Driver].Changed();
  Result := True;
end;

procedure RemoveCoreDevice(Node: PDeviceNode);
var
  Device: PPlatformDevice;
begin
  Device := PPlatformDevice(Node^.DriverContext);
  if Device <> nil then
    Device^.DriverName := nil;
  Node^.DriverContext := nil;
end;

procedure SetAcpiCoreDriverHooks(Driver: TAcpiCoreDriver; constref Hooks: TAcpiCoreHooks);
begin
  DriverHooks[Driver] := Hooks;
end;

procedure RegisterOne(Driver: TAcpiCoreDriver; Ids: PPChar);
var
  Description: PDriverDescription;
begin
  BuildAcpiMatches(DeviceBusAcpi, Ids, @Slots[Driver].Matches[0], MaximumIds);
  Description := @Slots[Driver].Description;
  RegisterBusDriver(Description^, DeviceBusAcpi, DriverNames[Driver], @Slots[Driver].Matches[0],
    DeviceServiceBuses, @StartCoreDevice);
  case Driver of
    AcpiDriverEc: Description^.StopRefusal := EcRefusal;
    AcpiDriverRtcCmos: Description^.StopRefusal := RtcRefusal;
    AcpiDriverHpet: Description^.StopRefusal := HpetRefusal;
    AcpiDriverPciLink: Description^.StopRefusal := PciLinkRefusal;
  else
    begin
      Description^.StopDevice := @StopCoreDevice;
      Description^.RemoveDevice := @RemoveCoreDevice;
    end;
  end;
end;

procedure RegisterAcpiCoreDrivers;
begin
  RegisterOne(AcpiDriverEc, @EcIds[0]);
  RegisterOne(AcpiDriverBattery, @BatteryIds[0]);
  RegisterOne(AcpiDriverAc, @AcIds[0]);
  RegisterOne(AcpiDriverButton, @ButtonIds[0]);
  RegisterOne(AcpiDriverThermal, @ThermalIds[0]);
  RegisterOne(AcpiDriverProcessor, @ProcessorIds[0]);
  RegisterOne(AcpiDriverLps0, @Lps0Ids[0]);
  RegisterOne(AcpiDriverAmdPmc, @AmdPmcIds[0]);
  RegisterOne(AcpiDriverChromeEcLpc, @ChromeEcIds[0]);
  RegisterOne(AcpiDriverI8042, @I8042Ids[0]);
  RegisterOne(AcpiDriverRtcCmos, @RtcIds[0]);
  RegisterOne(AcpiDriverHpet, @HpetIds[0]);
  RegisterOne(AcpiDriverPciLink, @PciLinkIds[0]);
  RegisterOne(AcpiDriverContainer, @ContainerIds[0]);
  RegisterOne(AcpiDriverProcessorContainer, @ProcessorContainerIds[0]);
  RegisterOne(AcpiDriverSystemBoard, @SystemBoardIds[0]);
end;

function AcpiDriverDeviceCount(Driver: TAcpiCoreDriver): Integer;
begin
  Result := Slots[Driver].Count;
end;

function AcpiDriverDevice(Driver: TAcpiCoreDriver; Index: Integer): PPlatformDevice;
begin
  Result := nil;
  if (Index >= 0) and (Index < Slots[Driver].Count) then
    Result := Slots[Driver].Devices[Index];
end;

function AcpiDriverDeviceWithId(Driver: TAcpiCoreDriver; Id: PChar): PPlatformDevice;
var
  Index: Integer;
begin
  for Index := 0 to Slots[Driver].Count - 1 do
    if PlatformDeviceHasId(Slots[Driver].Devices[Index], Id) then
      Exit(Slots[Driver].Devices[Index]);
  Result := nil;
end;

function AcpiDriverHasNode(Driver: TAcpiCoreDriver; Node: Pointer): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to Slots[Driver].Count - 1 do
    if Slots[Driver].Devices[Index]^.Node = Node then
      Exit(True);
  Result := False;
end;

function AcpiDriverDeviceNodeOf(Driver: TAcpiCoreDriver; Node: Pointer): PDeviceNode;
var
  Index: Integer;
begin
  for Index := 0 to Slots[Driver].Count - 1 do
    if Slots[Driver].Devices[Index]^.Node = Node then
      Exit(FindDeviceNodeOfBusDevice(DeviceBusAcpi, Slots[Driver].Devices[Index]));
  Result := nil;
end;

end.
