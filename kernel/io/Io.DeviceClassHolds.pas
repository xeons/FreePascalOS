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
  The class frameworks' part in a driver's stop (Io.DeviceStopping;
  docs/architecture/stop-and-start.md): a node's class devices (its
  disks, network adapters, sound outputs) belong to the node, not to
  the driver instance, so they outlive a stop.

  Before the device manager stops a driver, each class holds the node's
  class devices: nothing of theirs reaches the driver any more, and the
  calls already inside it are waited for (with a deadline). For a
  restart or a rebind they are held (requests wait, frames stay queued,
  a sound stream pauses); for an unbind they fail (ErrorNoDevice, the
  link down). The driver's remove gives back their ledger entries; the
  class keeps them, as the kernel's, parked for the node.

  A driver started on the node again claims them back as it registers
  its class devices in the usual way (RegisterBlockDevice,
  RegisterNetworkAdapter, RegisterAudioOutput find the node's parked
  ones): same names (disk1, eth0, audio0), same users. What it does not
  claim fails from then on (SettleClassDevicesOfNode).

  A removal (the hardware gone) is not a hold: the classes take the
  device away as on unplug.
}
unit Io.DeviceClassHolds;

{$mode objfpc}
{$pointermath on}

interface

uses
  Abi.SystemCalls;

type
  TClassHoldMode = (ClassHoldWait, ClassHoldFail);

  TClassHoldRoutines = record
    Name: PChar;
    { Holds or fails Node's class devices; False if calls were still in
      its driver after Milliseconds. Passive level. }
    Hold: function(Node: LongWord; Mode: TClassHoldMode; Milliseconds: QWord): Boolean;
    { A driver was started on Node (or none will be): what it did not
      claim back fails from now. }
    Settle: procedure(Node: LongWord);
    { Who uses Node's class devices, for an action's impact; at most
      Capacity records, the count written. }
    DescribeUsers: function(Node: LongWord; Users: PAbiDeviceUser; Capacity: LongInt): LongInt;
    { Writes out what Node's class devices hold in caches (a disk's
      write cache), before a safe removal; False if one could not. May
      be nil. Passive level. }
    Flush: function(Node: LongWord): Boolean;
  end;
  PClassHoldRoutines = ^TClassHoldRoutines;

{ At start, by each class framework; Routines stays where it is. }
procedure RegisterClassHolds(Routines: PClassHoldRoutines);
function HoldClassDevicesOfNode(Node: LongWord; Mode: TClassHoldMode; Milliseconds: QWord): Boolean;
procedure SettleClassDevicesOfNode(Node: LongWord);
function DescribeClassUsersOfNode(Node: LongWord; Users: PAbiDeviceUser; Capacity: LongInt): LongInt;
{ Every class's Flush for Node (eject); False if one failed. }
function FlushClassDevicesOfNode(Node: LongWord): Boolean;

implementation

const
  MaximumClasses = 12;

var
  Classes: array[0..MaximumClasses - 1] of PClassHoldRoutines;
  ClassCount: LongInt;

procedure RegisterClassHolds(Routines: PClassHoldRoutines);
begin
  if (Routines = nil) or (ClassCount >= MaximumClasses) then
    Exit;
  Classes[ClassCount] := Routines;
  Inc(ClassCount);
end;

function HoldClassDevicesOfNode(Node: LongWord; Mode: TClassHoldMode; Milliseconds: QWord): Boolean;
var
  Index: LongInt;
begin
  Result := True;
  for Index := 0 to ClassCount - 1 do
    if Assigned(Classes[Index]^.Hold) then
      Result := Classes[Index]^.Hold(Node, Mode, Milliseconds) and Result;
end;

procedure SettleClassDevicesOfNode(Node: LongWord);
var
  Index: LongInt;
begin
  for Index := 0 to ClassCount - 1 do
    if Assigned(Classes[Index]^.Settle) then
      Classes[Index]^.Settle(Node);
end;

function DescribeClassUsersOfNode(Node: LongWord; Users: PAbiDeviceUser; Capacity: LongInt): LongInt;
var
  Index: LongInt;
begin
  Result := 0;
  for Index := 0 to ClassCount - 1 do
    if Assigned(Classes[Index]^.DescribeUsers) and (Result < Capacity) then
      Inc(Result, Classes[Index]^.DescribeUsers(Node, Users + Result, Capacity - Result));
end;

function FlushClassDevicesOfNode(Node: LongWord): Boolean;
var
  Index: LongInt;
begin
  Result := True;
  for Index := 0 to ClassCount - 1 do
    if Assigned(Classes[Index]^.Flush) and not Classes[Index]^.Flush(Node) then
      Result := False;
end;

end.
