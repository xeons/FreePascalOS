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
  Device tree fixed regulators (Linux 7.3.7's
  drivers/regulator/fixed.c, "regulator-fixed"): the node bound, its
  enable line ("gpio" or "gpios"; active high only with
  enable-active-high) driven as reg_fixed_voltage_probe asks it,
  active with regulator-boot-on (GPIOD_OUT_HIGH), inactive otherwise
  (GPIOD_OUT_LOW), and left alone when its controller has no driver
  here. An always-on regulator, or one without a line, is only bound.

  Binding them orders their consumers after them (fw_devlink's
  *-supply links): the Pi 5's sdio2 (the Wi-Fi) waits for wl-on-reg,
  which waits for gio. Who switches a regulator afterwards is its
  consumer's (Drivers.Mmc.SlotPower for an SD or SDIO slot's vmmc).
}
unit Drivers.FixedRegulator;

{$mode objfpc}

interface

procedure RegisterFixedRegulatorDriver;

implementation

uses
  DeviceTree.Blob,
  Firmware.DeviceTree,
  Io.PlatformDevices,
  Io.DeviceMatching,
  Io.DeviceTreeMatching,
  Io.DeviceNodes,
  Io.DeviceTreeBus,
  Io.DeviceTreeDrivers,
  Io.GpioControllers;

const
  RegulatorIds: array[0..0] of PChar = ('regulator-fixed');

var
  RegulatorMatches: array[0..1] of TDeviceMatch;
  RegulatorDescription: TDriverDescription;

function StartRegulator(Node: PDeviceNode): TDeviceStartStatus;
var
  Device: PPlatformDevice;
  Tree: PDeviceTree;
  Line: TGpioLine;
  Found: Boolean;
begin
  Device := PlatformDeviceOfNode(Node);
  Tree := SystemDeviceTree;
  Found := FindDeviceTreeGpioLine(Device^.DeviceTreeNode, 'gpio', 0, Line) or
    FindDeviceTreeGpioLine(Device^.DeviceTreeNode, 'gpios', 0, Line);
  if Found and not NodeHasProperty(Tree^, Device^.DeviceTreeNode, 'regulator-always-on') then
  begin
    Line.ActiveLow := not NodeHasProperty(Tree^, Device^.DeviceTreeNode, 'enable-active-high');
    SetDeviceTreeGpioLine(Line, NodeHasProperty(Tree^, Device^.DeviceTreeNode, 'regulator-boot-on'));
  end
  else if not Found and (NodeHasProperty(Tree^, Device^.DeviceTreeNode, 'gpio') or
          NodeHasProperty(Tree^, Device^.DeviceTreeNode, 'gpios')) then
    SetNodeReason(Node, 'its enable line''s controller has no driver: left as the firmware set it');
  NoteDeviceTaken(Node);
  Result := DeviceStartOk;
end;

procedure RemoveRegulator(Node: PDeviceNode);
begin
  NoteDeviceLetGo(Node);
end;

function StopRegulator(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
begin
  Result := True;
end;

procedure RegisterFixedRegulatorDriver;
begin
  FillCompatibleMatches(RegulatorMatches, RegulatorIds);
  RegisterDeviceTreeDriver(RegulatorDescription, 'reg-fixed-voltage', @RegulatorMatches[0], DeviceServicePlatform,
    @StartRegulator);
  RegulatorDescription.StopDevice := @StopRegulator;
  RegulatorDescription.RemoveDevice := @RemoveRegulator;
end;

end.
