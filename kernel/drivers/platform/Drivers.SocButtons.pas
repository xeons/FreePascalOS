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
  soc_button_array for INT33D3 and ID9001, as Linux 7.3.7's
  drivers/input/misc/soc_button_array.c (soc_button_INT33D3) with the
  gpio-keys button it makes: one switch, "tablet_mode", SW_TABLET_MODE
  from the device's ACPI GPIO 0 (the first GpioInt or GpioIo resource:
  gpiod_get_index counts both), active high on the raw level (the GPIO
  is taken by number, without the resource's polarity), not a wake
  source, 50 ms of debounce. Without any GPIO resource the device is
  not this driver's ("no GPIO attached"). The line's interrupt (both
  edges, as gpio-keys asks for a GPIO button) only queues a deferred
  call that wakes the device's thread; the thread waits out the
  debounce, reads the line and reports the switch when it changed, and
  reports it once at start (gpio_keys_open). On the models of
  dmi_use_low_level_irq (Acer SW5-012, SW5-017, One S1003, Lenovo
  60073 1051) the button becomes an interrupt-only one, which gpio-keys
  refuses for a switch ("Only EV_KEY allowed for IRQ buttons"): the
  device is not driven there, as on Linux. dmi_invalid_acpi_index only
  names a PNP0C40 button's index (1), not this switch's.
  The GPIO controller of the Apollo Lake (INT3452) and Gemini Lake
  (INT3453) pads is Drivers.IntelGpio's.
  Left out: PNP0C40, ACPI0011 and the Surface devices (none on these
  machines).
}
unit Drivers.SocButtons;

{$mode objfpc}

interface

procedure RegisterSocButtonsDriver;

implementation

uses
  Abi.SystemCalls,
  Memory.KernelHeap,
  Kernel.Events,
  Kernel.DeferredCalls,
  Kernel.Scheduler,
  Processes.Thread,
  Io.DeviceNodes,
  Io.PlatformDevices,
  Io.AcpiPlatformDrivers,
  Io.GpioControllers,
  Io.PlatformKeys,
  Firmware.SystemIdentity,
  Debug.Output;

const
  DebounceMilliseconds = 50;
  { The pin's debounce asked of the controller, in hundredths of a
    millisecond (gpiod_set_debounce of debounce_interval * 1000 us). }
  DebounceHundredths = DebounceMilliseconds * 100;
  TabletModeIndex = 0;
  LowLevelModelCount = 4;
  LowLevelVendors: array[0..LowLevelModelCount - 1] of PChar = ('Acer', 'Acer', 'Acer', 'LENOVO');
  LowLevelProducts: array[0..LowLevelModelCount - 1] of PChar = ('Aspire SW5-012', 'SW5-017', 'One S1003', '60073');
  LowLevelVersions: array[0..LowLevelModelCount - 1] of PChar = (nil, nil, nil, '1051');
  ThreadPriority = 18;
  ThreadStackSize = 64 * 1024;

type
  PSocButtons = ^TSocButtons;
  TSocButtons = record
    Device: PPlatformDevice;
    Line: TGpioLine;
    Changed: TDeferredCall;
    Woken: TEvent;
    Ended: TEvent;
    Stopping: Boolean;
    State: LongInt;
    Keys: TPlatformKeys;
  end;

procedure WakeSocButtons(Context: Pointer);
begin
  SignalEvent(PSocButtons(Context)^.Woken);
end;

{ At interrupt time: only the deferred call. }
procedure HandleTabletLine(Context: Pointer);
begin
  QueueDeferredCall(PSocButtons(Context)^.Changed);
end;

procedure ReportTabletState(Buttons: PSocButtons; Always: Boolean);
var
  State: LongInt;
begin
  { active_low false on the raw level: high is tablet mode. }
  State := Ord(GpioLineIsAsserted(Buttons^.Line));
  if not Always and (State = Buttons^.State) then
    Exit;
  Buttons^.State := State;
  ReportPlatformSwitch(Buttons^.Keys, InputSwitchTabletMode, State);
end;

procedure RunSocButtons(Context: Pointer);
var
  Buttons: PSocButtons;
begin
  Buttons := PSocButtons(Context);
  ReportTabletState(Buttons, True);
  while True do
  begin
    WaitForEvent(Buttons^.Woken);
    if Buttons^.Stopping then
      Break;
    SleepMilliseconds(DebounceMilliseconds);
    if Buttons^.Stopping then
      Break;
    ReportTabletState(Buttons, False);
  end;
  SignalEvent(Buttons^.Ended);
end;

{ dmi_use_low_level_irq. }
function UsesLowLevelInterrupt: Boolean;
var
  Identity: TSystemIdentity;
  Index: Integer;
begin
  Result := False;
  if not ReadSystemIdentity(Identity) then
    Exit;
  for Index := 0 to LowLevelModelCount - 1 do
    if SystemMatches(Identity, LowLevelVendors[Index], LowLevelProducts[Index], LowLevelVersions[Index], False) then
      Exit(True);
end;

function ProbeSocButtons(Device: PPlatformDevice): Boolean;
var
  Buttons: PSocButtons;
begin
  Result := False;
  { gpiod_count. }
  if Device^.Resources.GpioCount = 0 then
  begin
    DebugWriteLine('[soc-button-array] no GPIO attached, ignoring...');
    Exit;
  end;
  if TabletModeIndex >= Device^.Resources.GpioCount then
    Exit;
  if UsesLowLevelInterrupt then
  begin
    DebugWriteLine('[gpio-keys] Only EV_KEY allowed for IRQ buttons.');
    Exit;
  end;
  Buttons := AllocateZeroedKernelMemory(SizeOf(TSocButtons));
  if Buttons = nil then
    Exit;
  Buttons^.Device := Device;
  Buttons^.State := -1;
  InitializeEvent(Buttons^.Woken, EventKindSynchronization, False);
  InitializeEvent(Buttons^.Ended, EventKindNotification, False);
  InitializeDeferredCall(Buttons^.Changed, @WakeSocButtons, Buttons);
  InitializePlatformKeys(Buttons^.Keys, 'gpio-keys tablet_mode');
  if not ConnectGpioResourceEdges(Device, TabletModeIndex, DebounceHundredths, @HandleTabletLine, Buttons,
    Buttons^.Line) then
  begin
    DebugWriteLine('[soc-button-array] the tablet_mode GPIO could not be connected');
    FreeKernelMemory(Buttons);
    Exit;
  end;
  if CreateSystemThread(@RunSocButtons, Buttons, ThreadPriority, 'soc-buttons', False, ThreadStackSize) = nil then
  begin
    DisconnectGpioInterrupt(Buttons^.Line);
    CancelDeferredCall(Buttons^.Changed);
    FreeKernelMemory(Buttons);
    Exit;
  end;
  if Device^.DeviceNode <> nil then
    PDeviceNode(Device^.DeviceNode)^.DriverContext := Buttons;
  DebugWriteLine('[soc-button-array] tablet_mode switch (SW_TABLET_MODE) on GPIO 0');
  Result := True;
end;

function StopSocButtons(Device: PPlatformDevice; Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
var
  Buttons: PSocButtons;
begin
  Result := True;
  if (Node = nil) or (Node^.DriverContext = nil) then
    Exit;
  Buttons := PSocButtons(Node^.DriverContext);
  DisconnectGpioInterrupt(Buttons^.Line);
  CancelDeferredCall(Buttons^.Changed);
  Buttons^.Stopping := True;
  SignalEvent(Buttons^.Woken);
  WaitForEvent(Buttons^.Ended);
  ForgetPlatformKeys(Buttons^.Keys);
end;

procedure RemoveSocButtons(Device: PPlatformDevice; Node: PDeviceNode);
begin
  if (Node <> nil) and (Node^.DriverContext <> nil) then
  begin
    FreeKernelMemory(Node^.DriverContext);
    Node^.DriverContext := nil;
  end;
end;

const
  SocButtonIds: array[0..2] of PChar = ('INT33D3', 'ID9001', nil);
  SocButtonsDriver: TPlatformDriver = (Name: 'soc-button-array'; Ids: @SocButtonIds[0]; Probe: @ProbeSocButtons);

procedure RegisterSocButtonsDriver;
begin
  RegisterAcpiPlatformDriver(SocButtonsDriver, nil, DeviceBusAcpi, DeviceServiceIoSystem);
  SetAcpiPlatformDriverStop(SocButtonsDriver, @StopSocButtons, @RemoveSocButtons, nil, nil);
end;

end.
