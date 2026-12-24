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
  The Bluetooth stack's profile drivers: HID (the classic HID host and
  HID over GATT on LE links, kernel/drivers/bluetooth's Bluetooth.HidHost
  and Bluetooth.Gatt, on the HID and game controller libraries) is a
  driver that registers its operations here, as Linux's hidp registers
  with L2CAP, so the stack (Bluetooth.Thread, Bluetooth.Profiles,
  Bluetooth.L2cap, Bluetooth.Connections) names no HID code.

  Registered from the built-in table (Io.BuiltinDrivers) before the
  Bluetooth thread starts. Without a profile, HID devices stay
  unconnected and attribute frames are dropped.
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
    { A paired HID device on a classic link (the HID host), a secured LE
      link (HID over GATT discovery). }
    ConnectClassic: procedure(Connection: PConnection);
    ConnectLowEnergy: procedure(Connection: PConnection);
    { An attribute protocol frame (the LE attribute channel). }
    HandleAttributeFrame: procedure(Connection: PConnection; Data: PByte; Length: LongWord);
    { The link goes: the HID host's side, then the GATT side. }
    StopClassic: procedure(Connection: PConnection);
    StopLowEnergy: procedure(Connection: PConnection);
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
