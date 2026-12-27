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
  What a laptop's platform drivers give the platform thread
  (Power.Platform), the power calls (Processes.PowerCalls) and suspend
  to idle (Processes.SuspendToIdle): operations tables a driver
  registers, as Linux's drivers register an acpi_s2idle_dev_ops or a
  power supply, so the core calls none of them by name.

  - The embedded controller (the Framework laptops' ChromeOS EC,
    Drivers.FrameworkPlatform): started and polled by the platform
    thread, its lid switch, its part of the platform state and its
    battery, the charge limit and fan controls, its USB-C ports.
  - The low-power idle devices (AMD's PMC, Drivers.AmdPmc; Intel's PMC
    core, Drivers.IntelPmc): looked for by the platform thread, told on
    entering and leaving suspend to idle, asked whether the last one
    reached S0i3. Up to four are kept (the built-in table registers
    every vendor's; the one that finds its hardware does the work): the
    core calls them through one table (LowPowerIdleDevice) whose
    routines call each in turn, and whose report is the first known.
  - The USB4 controls (Usb4.Domains): the tunnel policy and approving a
    device.

  One controller and one USB4 table; a table registered again
  replaces the one before (an idle device's by its Start routine).
  Registered from the built-in table (Io.BuiltinDrivers) before the
  platform thread starts, or by a module loaded in the boot pass after
  it started: the thread is told (SetProviderAddedHook) and starts the
  new controller or idle device as it would have at its own start. A
  routine left nil is skipped (its control answers ErrorUnsupported).

  The controller's table is handed back when its module unloads
  (UnregisterPlatformController, from the module's finalization, as a
  Linux platform driver's module_exit undoes its registration): calls
  into it are counted (AcquirePlatformController and
  ReleasePlatformController, the table's rundown), the table is emptied
  and the unregistration waits for the calls in it to return, so
  nothing of the module is referenced or running when its memory goes.
  A new registration has a new generation (PlatformControllerGeneration),
  which the platform thread starts again.
}
unit Power.PlatformProviders;

{$mode objfpc}

interface

uses
  Abi.SystemCalls,
  Io.DeviceNodes;

type
  TPlatformControllerOperations = record
    { The platform thread's start; AcpiDeviceFound: ACPI describes the
      controller (cros-ec-lpc's node). }
    Start: procedure(AcpiDeviceFound: Boolean);
    { Every 5 seconds while the devices are not suspended. }
    Poll: procedure;
    { The controller's ACPI driver stops (nothing may touch it until it
      starts again), and starts (Node^.StopCount > 0 after a stop). }
    Stop: procedure;
    Started: procedure(Node: PDeviceNode);
    { For the boot log's summary. }
    IsPresent: function: Boolean;
    { Its lid switch, False when it does not know. }
    ReadLid: function(out Open: Boolean): Boolean;
    { Its part of CallGetPlatformState. }
    AddState: procedure(var State: TAbiPlatformState);
    { The USB-C ports and the charger's input. }
    GetUsbCPorts: function(out Count: LongWord; out Ports: array of TAbiUsbCPort;
      out InputMilliwatts: LongWord): Boolean;
    { 0 or an Error* code; Duty is a percent or PlatformFanAutomatic. }
    SetChargeLimit: function(Percent: LongWord): LongInt;
    SetFanDuty: function(Duty: LongWord): LongInt;
    { Its battery as the power calls' battery 0 (False without one), and
      its cycle count for an ACPI battery whose firmware has none. }
    DescribeBattery: function(out Battery: TAbiBattery): Boolean;
    ReadBatteryCycleCount: function(out Count: LongWord): Boolean;
  end;

  TLowPowerIdleReport = record
    { The last suspend to idle: whether it is known that it reached
      S0i3, and for how long. }
    Known: Boolean;
    ReachedS0i3: Boolean;
    S0i3Microseconds: QWord;
  end;

  TLowPowerIdleOperations = record
    { Looked for by the platform thread at start; its driver stopping
      and starting again (Node^.StopCount > 0 after a stop). }
    Start: procedure;
    Stop: procedure;
    Started: procedure(Node: PDeviceNode);
    { Suspend to idle: going in, coming out. }
    Enter: procedure;
    Leave: procedure(SleptMilliseconds: QWord);
    GetReport: procedure(out Report: TLowPowerIdleReport);
  end;

  TUsb4ControlOperations = record
    { 0 or an Error* code. }
    SetTunnelPolicy: function(Value: QWord): LongInt;
    ApproveDevice: function(Uid: QWord): LongInt;
  end;

  TProviderAddedHook = procedure;

procedure RegisterPlatformController(constref Operations: TPlatformControllerOperations);
{ The table whose Start is Operations.Start (the module's) is emptied
  and the calls in it waited for (at most WaitMilliseconds; False if
  one was still in it). Passive level. }
function UnregisterPlatformController(constref Operations: TPlatformControllerOperations;
  WaitMilliseconds: QWord = 5000): Boolean;
{ The table for a call: False (nothing to release) when none is
  registered or it is going; else the caller calls it, then
  ReleasePlatformController. }
function AcquirePlatformController(out Operations: TPlatformControllerOperations): Boolean;
{ Operations is cleared: a copy of the table left in a frame that stays
  live (the platform thread's, waiting) would hold the module's routines
  for the unload's stack scan. }
procedure ReleasePlatformController(var Operations: TPlatformControllerOperations);
{ Counts the controller's registrations. }
function PlatformControllerGeneration: QWord;
procedure RegisterLowPowerIdleDevice(constref Operations: TLowPowerIdleOperations);
procedure RegisterUsb4Controls(constref Operations: TUsb4ControlOperations);

{ The platform thread's: called after a table is registered. }
procedure SetProviderAddedHook(Hook: TProviderAddedHook);

{ The core's side: the tables as registered (all nil without a driver;
  the controller's through AcquirePlatformController). }
function LowPowerIdleDevice: TLowPowerIdleOperations;
{ An idle device registered whose Start has not run (the composite
  table's Start runs only those). }
function LowPowerIdleDevicesPending: Boolean;
function Usb4Controls: TUsb4ControlOperations;

implementation

uses
  Runtime.Memory,
  Runtime.Atomic,
  Kernel.Clock,
  Kernel.Scheduler;

const
  MaximumIdleDevices = 4;

var
  Controller: TPlatformControllerOperations;
  { Calls in the controller's routines now, and whether it is going (no
    new call). }
  ControllerCalls: Int64;
  ControllerGoing: PtrUInt;
  ControllerGenerationCount: QWord;
  IdleDevices: array[0..MaximumIdleDevices - 1] of TLowPowerIdleOperations;
  IdleDeviceStarted: array[0..MaximumIdleDevices - 1] of Boolean;
  IdleDeviceCount: LongInt;
  Usb4: TUsb4ControlOperations;
  ProviderAdded: TProviderAddedHook;

procedure SetProviderAddedHook(Hook: TProviderAddedHook);
begin
  ProviderAdded := Hook;
end;

procedure RegisterPlatformController(constref Operations: TPlatformControllerOperations);
begin
  Controller := Operations;
  Inc(ControllerGenerationCount);
  FullMemoryBarrier;
  AtomicExchange(ControllerGoing, 0);
  if Assigned(ProviderAdded) then
    ProviderAdded();
end;

function UnregisterPlatformController(constref Operations: TPlatformControllerOperations;
  WaitMilliseconds: QWord): Boolean;
var
  GiveUpAt: QWord;
begin
  Result := True;
  if not Assigned(Controller.Start) or (Pointer(Controller.Start) <> Pointer(Operations.Start)) then
    Exit;
  AtomicExchange(ControllerGoing, 1);
  FullMemoryBarrier;
  GiveUpAt := UptimeMilliseconds + WaitMilliseconds;
  while ControllerCalls <> 0 do
  begin
    if UptimeMilliseconds > GiveUpAt then
    begin
      Result := False;
      Break;
    end;
    SleepMilliseconds(1);
  end;
  ZeroMemory(@Controller, SizeOf(Controller));
end;

function AcquirePlatformController(out Operations: TPlatformControllerOperations): Boolean;
begin
  AtomicIncrement(ControllerCalls);
  FullMemoryBarrier;
  if (AtomicLoad(ControllerGoing) <> 0) or not Assigned(Controller.Start) then
  begin
    AtomicDecrement(ControllerCalls);
    ZeroMemory(@Operations, SizeOf(Operations));
    Exit(False);
  end;
  Operations := Controller;
  Result := True;
end;

procedure ReleasePlatformController(var Operations: TPlatformControllerOperations);
begin
  ZeroMemory(@Operations, SizeOf(Operations));
  AtomicDecrement(ControllerCalls);
end;

function PlatformControllerGeneration: QWord;
begin
  Result := ControllerGenerationCount;
end;

procedure RegisterLowPowerIdleDevice(constref Operations: TLowPowerIdleOperations);
var
  Index: LongInt;
  Slot: LongInt;
begin
  Slot := -1;
  for Index := 0 to IdleDeviceCount - 1 do
    if IdleDevices[Index].Start = Operations.Start then
      Slot := Index;
  if Slot < 0 then
  begin
    if IdleDeviceCount >= MaximumIdleDevices then
      Exit;
    Slot := IdleDeviceCount;
    Inc(IdleDeviceCount);
  end;
  IdleDeviceStarted[Slot] := False;
  IdleDevices[Slot] := Operations;
  if Assigned(ProviderAdded) then
    ProviderAdded();
end;

procedure StartIdleDevices;
var
  Index: LongInt;
begin
  for Index := 0 to IdleDeviceCount - 1 do
    if not IdleDeviceStarted[Index] then
    begin
      IdleDeviceStarted[Index] := True;
      if Assigned(IdleDevices[Index].Start) then
        IdleDevices[Index].Start();
    end;
end;

procedure StopIdleDevices;
var
  Index: LongInt;
begin
  for Index := 0 to IdleDeviceCount - 1 do
    if Assigned(IdleDevices[Index].Stop) then
      IdleDevices[Index].Stop();
end;

procedure IdleDevicesStarted(Node: PDeviceNode);
var
  Index: LongInt;
begin
  for Index := 0 to IdleDeviceCount - 1 do
    if Assigned(IdleDevices[Index].Started) then
      IdleDevices[Index].Started(Node);
end;

procedure EnterIdleDevices;
var
  Index: LongInt;
begin
  for Index := 0 to IdleDeviceCount - 1 do
    if Assigned(IdleDevices[Index].Enter) then
      IdleDevices[Index].Enter();
end;

procedure LeaveIdleDevices(SleptMilliseconds: QWord);
var
  Index: LongInt;
begin
  { The other way round. }
  for Index := IdleDeviceCount - 1 downto 0 do
    if Assigned(IdleDevices[Index].Leave) then
      IdleDevices[Index].Leave(SleptMilliseconds);
end;

procedure ReportIdleDevices(out Report: TLowPowerIdleReport);
var
  Index: LongInt;
begin
  Report.Known := False;
  Report.ReachedS0i3 := False;
  Report.S0i3Microseconds := 0;
  for Index := 0 to IdleDeviceCount - 1 do
    if Assigned(IdleDevices[Index].GetReport) then
    begin
      IdleDevices[Index].GetReport(Report);
      if Report.Known then
        Exit;
    end;
end;

function LowPowerIdleDevicesPending: Boolean;
var
  Index: LongInt;
begin
  Result := False;
  for Index := 0 to IdleDeviceCount - 1 do
    if not IdleDeviceStarted[Index] then
      Exit(True);
end;

procedure RegisterUsb4Controls(constref Operations: TUsb4ControlOperations);
begin
  Usb4 := Operations;
end;

function LowPowerIdleDevice: TLowPowerIdleOperations;
begin
  if IdleDeviceCount = 0 then
  begin
    FillMemory(@Result, SizeOf(Result), 0);
    Exit;
  end;
  Result.Start := @StartIdleDevices;
  Result.Stop := @StopIdleDevices;
  Result.Started := @IdleDevicesStarted;
  Result.Enter := @EnterIdleDevices;
  Result.Leave := @LeaveIdleDevices;
  Result.GetReport := @ReportIdleDevices;
end;

function Usb4Controls: TUsb4ControlOperations;
begin
  Result := Usb4;
end;

end.
