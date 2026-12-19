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
  Which platform device a connection resource goes through: a GpioInt
  or I2cSerialBus names its controller by a namespace path ("\_SB.I2CA",
  or relative to the device), looked up from the device's own node and
  matched against the platform devices' nodes, so any spelling of the
  path ("\_SB_.I2CA", "^I2CA") finds the same controller.

  Also the device's power: _PS0 (and its power resources' _ON, the
  namespace's business) before a driver talks to it, as firmware may
  leave a device it does not use itself in D3.
}
unit Io.PlatformConnections;

{$mode objfpc}

interface

uses
  Io.PlatformDevices;

{ The platform device Source names, seen from Device; nil if there is
  none (or the namespace is not loaded). }
function FindConnectedPlatformDevice(Device: PPlatformDevice; Source: PChar): PPlatformDevice;
{ Runs the device's _PS0 if it has one; True if it has none or it ran.
  Needs a thread with a large stack (the interpreter recurses). }
function PowerUpPlatformDevice(Device: PPlatformDevice): Boolean;

implementation

uses
  Firmware.AmlValues,
  Firmware.AmlNamespace,
  Firmware.AmlInterpreter,
  Io.AcpiNamespace;

function FindConnectedPlatformDevice(Device: PPlatformDevice; Source: PChar): PPlatformDevice;
var
  Node: PAmlNode;
  Index: Integer;
  Candidate: PPlatformDevice;
begin
  Result := nil;
  if (Device = nil) or (Device^.Node = nil) or (Source = nil) or (Source[0] = #0) or
     not AcpiNamespaceIsLoaded then
    Exit;
  LockAmlInterpreter;
  Node := LookupText(PAmlNode(Device^.Node), Source);
  UnlockAmlInterpreter;
  if Node = nil then
    Exit;
  for Index := 0 to PlatformDeviceCount - 1 do
  begin
    Candidate := PlatformDeviceAt(Index);
    if Candidate^.Node = Pointer(Node) then
      Exit(Candidate);
  end;
end;

function PowerUpPlatformDevice(Device: PPlatformDevice): Boolean;
var
  Method: PAmlNode;
  Value: TAmlValue;
begin
  Result := True;
  if (Device = nil) or (Device^.Node = nil) or not AcpiNamespaceIsLoaded then
    Exit;
  LockAmlInterpreter;
  Method := FindChild(PAmlNode(Device^.Node), SegmentOf('_PS0'));
  if Method <> nil then
  begin
    Result := EvaluateNode(Method, nil, 0, Value);
    if Result then
      ReleaseValue(Value);
  end;
  UnlockAmlInterpreter;
end;

end.
