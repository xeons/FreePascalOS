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
  The Bluetooth stack's profile drivers: the classic HID host
  (kernel/drivers/bluetooth's Bluetooth.HidHost, on the HID and game
  controller libraries) is a driver that registers its operations here,
  as Linux's hidp registers with L2CAP, so the stack (Bluetooth.Thread,
  Bluetooth.Profiles, Bluetooth.Connections) names no HID code. HID
  over GATT is the Bluetooth service's (BlueZ's hog-lib.c), through
  /dev/l2cap's ATT channel and /dev/uhid.

  Registered from the built-in table (Io.BuiltinDrivers) before the
  Bluetooth thread starts. Without a profile, HID devices stay
  unconnected.
}
unit Bluetooth.ProfileDrivers;

{$mode objfpc}

interface

uses
  Bluetooth.Connections;

type
  THidProfileOperations = record
    { With the Bluetooth thread's start (the HID host's channels). }
    Start: procedure;
    { A paired HID device on a classic link. }
    ConnectClassic: procedure(Connection: PConnection);
    { The link goes. }
    StopClassic: procedure(Connection: PConnection);
    { The service gave the device's report descriptor. }
    DescriptorLoaded: procedure(Connection: PConnection);
  end;

procedure RegisterHidProfile(constref Operations: THidProfileOperations);
{ The stack's side (all nil without a driver). }
function HidProfile: THidProfileOperations;

implementation

var
  Profile: THidProfileOperations;

procedure RegisterHidProfile(constref Operations: THidProfileOperations);
begin
  Profile := Operations;
end;

function HidProfile: THidProfileOperations;
begin
  Result := Profile;
end;

end.
