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
  The wireless adapters' radio switches (net/wireless/core.c's
  wiphy_rfkill, "phyN" of type wlan; Io.RadioSwitches): registered by the
  wireless thread the first time it serves an adapter, turned off at
  once if Wi-Fi is soft blocked; the soft block sets the radio through
  SetDeviceRadio (under the wireless lock), a radio turned on or off
  through the wireless calls is noted as the switch's soft block, and
  the adapter's hardware switch as its hard block (signal).
}
unit Wireless.RadioSwitch;

{$mode objfpc}

interface

uses
  Wireless.Devices;

{ The wireless thread, under the wireless lock. }
procedure ServeWirelessRadioSwitch(Device: PWirelessDevice);
procedure NoteWirelessRadio(Device: PWirelessDevice);

implementation

uses
  Abi.SystemCalls,
  Runtime.Text,
  Kernel.Mutex,
  Io.TextBuffers,
  Io.DeviceNodes,
  Io.NetworkAdapters,
  Io.RadioSwitches,
  Wireless.Connection;

function SetBlocked(Context: Pointer; Blocked: Boolean): LongInt;
var
  Device: PWirelessDevice;
begin
  Device := PWirelessDevice(Context);
  AcquireMutex(WirelessLock);
  if Device^.RadioEnabled = Blocked then
    Result := SetDeviceRadio(Device, not Blocked)
  else
    Result := ErrorNone;
  ReleaseMutex(WirelessLock);
end;

function IndexOf(Device: PWirelessDevice): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to WirelessDeviceCount - 1 do
    if WirelessDevices[Index] = Device then
      Exit(Index);
  Result := 0;
end;

procedure ServeWirelessRadioSwitch(Device: PWirelessDevice);
var
  Name: array[0..15] of Char;
  Blocked: Boolean;
  Node: PDeviceNode;
begin
  { A driver's stop takes the switch away; the next driver's start gets
    a new one (wiphy_register's rfkill). }
  if Device^.RadioSwitchTried or Device^.Detached then
    Exit;
  Device^.RadioSwitchTried := True;
  Name[0] := #0;
  AppendText(@Name[0], SizeOf(Name), 'phy');
  AppendDecimalText(@Name[0], SizeOf(Name), IndexOf(Device));
  Blocked := not Device^.RadioEnabled;
  { Under the adapter's node (its driver's PCI or USB device). }
  Node := nil;
  if (Device^.Adapter <> nil) and (Device^.Adapter^.OwnerNode <> 0) then
    Node := FindDeviceNode(Device^.Adapter^.OwnerNode);
  Device^.RadioSwitch := RegisterRadioSwitch(Node, @Name[0], RadioTypeWlan, False, @SetBlocked, Device, Blocked);
  if Device^.RadioSwitch = nil then
    Exit;
  if Device^.HardwareBlocked then
    SetRadioSwitchHardBlocked(PRadioSwitch(Device^.RadioSwitch), HardBlockSignal);
  if Blocked and Device^.RadioEnabled then
    SetDeviceRadio(Device, False);
end;

procedure NoteWirelessRadio(Device: PWirelessDevice);
begin
  if Device^.RadioSwitch = nil then
    Exit;
  NoteRadioSwitchSoft(PRadioSwitch(Device^.RadioSwitch), not Device^.RadioEnabled);
  if Device^.HardwareBlocked then
    SetRadioSwitchHardBlocked(PRadioSwitch(Device^.RadioSwitch), HardBlockSignal)
  else
    SetRadioSwitchHardBlocked(PRadioSwitch(Device^.RadioSwitch), 0);
end;

end.
