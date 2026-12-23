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
  The hardware monitors (docs/architecture/device-classes.md; Linux's
  hwmon class): a driver with sensors of the machine (the processor's
  temperature, the embedded controller's fans and temperatures, a
  disk's) registers a monitor on its node, named as Linux names the
  driver's ("k10temp", "coretemp", "cros_ec", "nvme"), adds its
  channels, and either keeps their readings up to date or gives a
  refresh routine the class calls before each describe (cheap reads
  only: a register, a model specific register, a memory map; never a
  command that waits long). A monitor of a stopped driver is held by the
  class with its last readings and not refreshed.

  Passive level.
}
unit Io.HardwareMonitors;

{$mode objfpc}

interface

uses
  Io.DeviceNodes,
  Io.ClassDevices,
  Io.HardwareMonitorChannels;

type
  PHardwareMonitor = ^THardwareMonitor;
  { Reads the channels again (SetHwmonReading). }
  THwmonRefresh = procedure(Monitor: PHardwareMonitor);

  THardwareMonitor = record
    Device: PClassDevice;
    Name: array[0..31] of Char;
    Channels: THwmonChannels;
    Refresh: THwmonRefresh;
    Context: Pointer;
  end;

{ A monitor named Name (Linux's driver name) on Node; channels added
  next, before the first describe. nil if the class is full. }
function RegisterHardwareMonitor(Node: PDeviceNode; Name: PChar; Refresh: THwmonRefresh;
  Context: Pointer): PHardwareMonitor;
procedure UnregisterHardwareMonitor(Monitor: PHardwareMonitor);
function AddHwmonSensor(Monitor: PHardwareMonitor; Kind: THwmonSensorKind; Label_: PChar): LongInt;
procedure SetHwmonReading(Monitor: PHardwareMonitor; Channel: LongInt; Value: Int64; Valid: Boolean);
procedure SetHwmonLimits(Monitor: PHardwareMonitor; Channel: LongInt; HasMaximum: Boolean; Maximum: Int64;
  HasCritical: Boolean; Critical: Int64);
{ The first temperature of a monitor named Name, in millidegrees; False
  if there is none (for the shell's and the panels' summaries). }
function FindHwmonTemperature(Name: PChar; out MilliCelsius: Int64): Boolean;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Runtime.Text,
  Kernel.Mutex,
  Kernel.LedgerOwners,
  Memory.KernelHeap,
  Io.TextBuffers,
  Io.ClassAttributes;

const
  MaximumMonitors = 16;

var
  Lock: TMutex;
  LockReady: Boolean = False;
  Monitors: array[0..MaximumMonitors - 1] of PHardwareMonitor;
  Routines: TClassDeviceRoutines;

procedure EnsureLock;
begin
  if not LockReady then
  begin
    InitializeMutex(Lock);
    LockReady := True;
  end;
end;

procedure Describe(Device: PClassDevice; var List: TClassAttributeList);
var
  Monitor: PHardwareMonitor;
  Copy: THwmonChannels;
begin
  Monitor := PHardwareMonitor(Device^.ClassData);
  if Assigned(Monitor^.Refresh) and not ClassDeviceIsHeld(Device) then
    Monitor^.Refresh(Monitor);
  AcquireMutex(Lock);
  Copy := Monitor^.Channels;
  ReleaseMutex(Lock);
  DescribeHwmonChannels(@Monitor^.Name[0], Copy, List);
end;

procedure Release(Device: PClassDevice);
var
  Index: LongInt;
begin
  AcquireMutex(Lock);
  for Index := 0 to MaximumMonitors - 1 do
    if Monitors[Index] = PHardwareMonitor(Device^.ClassData) then
      Monitors[Index] := nil;
  ReleaseMutex(Lock);
  FreeKernelMemory(Device^.ClassData);
end;

function RegisterHardwareMonitor(Node: PDeviceNode; Name: PChar; Refresh: THwmonRefresh;
  Context: Pointer): PHardwareMonitor;
var
  Fresh: PHardwareMonitor;
  Device: PClassDevice;
  Claimed: Boolean;
  DeviceName: array[0..ClassDeviceNameLength - 1] of Char;
  PreviousOwner: TLedgerOwner;
  Slot: LongInt;
  Index: LongInt;
begin
  EnsureLock;
  Routines.Describe := @Describe;
  Routines.Release := @Release;
  PreviousOwner := EnterLedgerOwner(LedgerOwnerKernel);
  Fresh := AllocateKernelMemory(SizeOf(THardwareMonitor));
  LeaveLedgerOwner(PreviousOwner);
  if Fresh = nil then
    Exit(nil);
  ZeroMemory(Fresh, SizeOf(THardwareMonitor));
  CopyText(@Fresh^.Name[0], Name, SizeOf(Fresh^.Name));
  DeviceName[0] := #0;
  AppendText(@DeviceName[0], SizeOf(DeviceName), 'hwmon');
  AppendDecimalText(@DeviceName[0], SizeOf(DeviceName),
    NextClassDeviceNumber(DeviceClassHardwareMonitor, 'hwmon'));
  { A held monitor of this node keeps its name: claim it by that. }
  AcquireMutex(Lock);
  Slot := -1;
  for Index := 0 to MaximumMonitors - 1 do
    if (Monitors[Index] <> nil) and (Monitors[Index]^.Device <> nil) and
       (Monitors[Index]^.Device^.Node = Pointer(Node)) and TextIsEqual(@Monitors[Index]^.Name[0], Name) then
      CopyText(@DeviceName[0], @Monitors[Index]^.Device^.Name[0], SizeOf(DeviceName))
    else if (Slot < 0) and (Monitors[Index] = nil) then
      Slot := Index;
  ReleaseMutex(Lock);
  Device := RegisterClassDevice(Node, DeviceClassHardwareMonitor, @DeviceName[0], Name, @Routines, Fresh, Claimed);
  if Device = nil then
  begin
    FreeKernelMemory(Fresh);
    Exit(nil);
  end;
  Result := PHardwareMonitor(Device^.ClassData);
  AcquireMutex(Lock);
  Result^.Device := Device;
  Result^.Refresh := Refresh;
  Result^.Context := Context;
  if Claimed then
    { Its channels are added again by the new driver. }
    Result^.Channels.Count := 0
  else if Slot >= 0 then
    Monitors[Slot] := Result;
  ReleaseMutex(Lock);
  if Claimed then
    FreeKernelMemory(Fresh);
end;

procedure UnregisterHardwareMonitor(Monitor: PHardwareMonitor);
var
  Index: LongInt;
  Device: PClassDevice;
begin
  if Monitor = nil then
    Exit;
  AcquireMutex(Lock);
  Monitor^.Refresh := nil;
  Device := Monitor^.Device;
  ReleaseMutex(Lock);
  { Held (its node stops for a restart): parked with its readings;
    otherwise gone, and its record with it. }
  if not ClassDeviceIsHeld(Device) then
  begin
    AcquireMutex(Lock);
    for Index := 0 to MaximumMonitors - 1 do
      if Monitors[Index] = Monitor then
        Monitors[Index] := nil;
    ReleaseMutex(Lock);
  end;
  UnregisterClassDevice(Device);
end;

function AddHwmonSensor(Monitor: PHardwareMonitor; Kind: THwmonSensorKind; Label_: PChar): LongInt;
begin
  if Monitor = nil then
    Exit(-1);
  AcquireMutex(Lock);
  Result := AddHwmonChannel(Monitor^.Channels, Kind, Label_);
  ReleaseMutex(Lock);
end;

procedure SetHwmonReading(Monitor: PHardwareMonitor; Channel: LongInt; Value: Int64; Valid: Boolean);
begin
  if (Monitor = nil) or (Channel < 0) or (Channel >= Monitor^.Channels.Count) then
    Exit;
  AcquireMutex(Lock);
  Monitor^.Channels.Channels[Channel].Input := Value;
  Monitor^.Channels.Channels[Channel].Valid := Valid;
  ReleaseMutex(Lock);
end;

procedure SetHwmonLimits(Monitor: PHardwareMonitor; Channel: LongInt; HasMaximum: Boolean; Maximum: Int64;
  HasCritical: Boolean; Critical: Int64);
begin
  if (Monitor = nil) or (Channel < 0) or (Channel >= Monitor^.Channels.Count) then
    Exit;
  AcquireMutex(Lock);
  Monitor^.Channels.Channels[Channel].HasMaximum := HasMaximum;
  Monitor^.Channels.Channels[Channel].Maximum := Maximum;
  Monitor^.Channels.Channels[Channel].HasCritical := HasCritical;
  Monitor^.Channels.Channels[Channel].Critical := Critical;
  ReleaseMutex(Lock);
end;

function FindHwmonTemperature(Name: PChar; out MilliCelsius: Int64): Boolean;
var
  Index: LongInt;
  Channel: LongInt;
  Monitor: PHardwareMonitor;
begin
  MilliCelsius := 0;
  Result := False;
  EnsureLock;
  for Index := 0 to MaximumMonitors - 1 do
  begin
    Monitor := Monitors[Index];
    if (Monitor = nil) or not TextIsEqual(@Monitor^.Name[0], Name) then
      Continue;
    if Assigned(Monitor^.Refresh) then
      Monitor^.Refresh(Monitor);
    AcquireMutex(Lock);
    for Channel := 0 to Monitor^.Channels.Count - 1 do
      if not Result and (Monitor^.Channels.Channels[Channel].Kind = HwmonTemperature) and
         Monitor^.Channels.Channels[Channel].Valid then
      begin
        MilliCelsius := Monitor^.Channels.Channels[Channel].Input;
        Result := True;
      end;
    ReleaseMutex(Lock);
    if Result then
      Exit;
  end;
end;

end.
