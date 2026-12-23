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
  What device tree drivers share: registering a description whose
  rules are compatible strings (Linux's of_match_table), and starting a
  node with a platform probe written for the platform device list
  (Io.PlatformDevices), which the same driver may still use for the
  ACPI namespace's devices.
}
unit Io.DeviceTreeDrivers;

{$mode objfpc}

interface

uses
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.PlatformDevices;

{ RegisterBusDriver for a device tree driver. }
procedure RegisterDeviceTreeDriver(var Driver: TDriverDescription; Name: PChar; Matches: PDeviceMatch;
  Service: TDeviceService; Start: TStartDeviceRoutine);
{ Node's platform device given to Probe: started if it took it (the
  device then names the driver), else failed with FailReason (when the
  probe gave none with SetNodeReason). }
function StartWithPlatformProbe(Node: PDeviceNode; Probe: TPlatformProbe; FailReason: PChar): TDeviceStartStatus;
{ The device then names Node's driver (a start routine of its own that
  took the device). }
procedure NoteDeviceTaken(Node: PDeviceNode);
{ The device names no driver again (a removal: its node's next start
  binds it anew). }
procedure NoteDeviceLetGo(Node: PDeviceNode);

implementation

uses
  Abi.SystemCalls,
  Io.DeviceManager,
  Io.DeviceTreeBus;

procedure RegisterDeviceTreeDriver(var Driver: TDriverDescription; Name: PChar; Matches: PDeviceMatch;
  Service: TDeviceService; Start: TStartDeviceRoutine);
begin
  RegisterBusDriver(Driver, DeviceBusDeviceTree, Name, Matches, Service, Start);
end;

procedure NoteDeviceTaken(Node: PDeviceNode);
var
  Device: PPlatformDevice;
begin
  Device := PlatformDeviceOfNode(Node);
  if (Device <> nil) and (Node^.Driver <> nil) then
    Device^.DriverName := Node^.Driver^.Name;
end;

procedure NoteDeviceLetGo(Node: PDeviceNode);
var
  Device: PPlatformDevice;
begin
  Device := PlatformDeviceOfNode(Node);
  if Device <> nil then
    Device^.DriverName := nil;
end;

function StartWithPlatformProbe(Node: PDeviceNode; Probe: TPlatformProbe; FailReason: PChar): TDeviceStartStatus;
var
  Device: PPlatformDevice;
begin
  Device := PlatformDeviceOfNode(Node);
  if (Device <> nil) and Probe(Device) then
  begin
    NoteDeviceTaken(Node);
    Exit(DeviceStartOk);
  end;
  if Node^.PendingReason[0] = #0 then
    SetNodeReason(Node, FailReason);
  Result := DeviceStartFailed;
end;

end.
