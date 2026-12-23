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
                    starts the Framework EC when it has one;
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
  the threads that use them start) and only grow.
}
unit Io.AcpiCoreDrivers;

{$mode objfpc}

interface

uses
  Io.PlatformDevices;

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

{ Io.BuiltinDrivers. }
procedure RegisterAcpiCoreDrivers;
function AcpiDriverDeviceCount(Driver: TAcpiCoreDriver): Integer;
function AcpiDriverDevice(Driver: TAcpiCoreDriver; Index: Integer): PPlatformDevice;
{ The first of Driver's devices with Id, nil if none. }
function AcpiDriverDeviceWithId(Driver: TAcpiCoreDriver; Id: PChar): PPlatformDevice;
{ Node (a PAmlNode) is a device the driver has. Safe from AML (a
  Notify): only reads the list. }
function AcpiDriverHasNode(Driver: TAcpiCoreDriver; Node: Pointer): Boolean;
{ The button driver has the FADT's fixed power and sleep buttons
  (LNXPWRBN, LNXSLPBN). }
procedure FixedButtonsBound(out PowerButton, SleepButton: Boolean);

implementation

uses
  Abi.SystemCalls,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.DeviceManager,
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

var
  Slots: array[TAcpiCoreDriver] of TDriverSlot;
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
  Slots[Driver].Devices[Slots[Driver].Count] := Device;
  Inc(Slots[Driver].Count);
  Device^.DriverName := DriverNames[Driver];
  Result := DeviceStartOk;
end;

procedure RegisterOne(Driver: TAcpiCoreDriver; Ids: PPChar);
begin
  BuildAcpiMatches(DeviceBusAcpi, Ids, @Slots[Driver].Matches[0], MaximumIds);
  RegisterBusDriver(Slots[Driver].Description, DeviceBusAcpi, DriverNames[Driver], @Slots[Driver].Matches[0],
    DeviceServiceBuses, @StartCoreDevice);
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

end.
