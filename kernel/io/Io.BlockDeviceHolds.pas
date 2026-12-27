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
  The block class's holds across a driver's stop (Io.DeviceClassHolds;
  docs/architecture/stop-and-start.md): a node's disks are held or
  failed by Io.BlockDevice's gates; this unit adds what an action's
  impact says about their users: the volumes mounted from them (the
  system volume above all: its disk's driver is not stopped without
  --force) and the programs that have their /dev entries open.
}
unit Io.BlockDeviceHolds;

{$mode objfpc}
{$pointermath on}

interface

procedure RegisterBlockDeviceHolds;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Runtime.Text,
  Io.TextBuffers,
  Io.Manager,
  Io.BlockDevice,
  Io.DeviceClassHolds,
  FileSystem.Types,
  FileSystem.Volumes,
  Debug.Output;

function Hold(Node: LongWord; Mode: TClassHoldMode; Milliseconds: QWord): Boolean;
begin
  Result := HoldBlockDevicesOfNode(Node, Mode = ClassHoldWait, Milliseconds);
end;

procedure Settle(Node: LongWord);
begin
  SettleBlockDevicesOfNode(Node);
end;

{ The whole disk Device is on. }
function DiskOf(Device: PBlockDevice): PBlockDevice;
begin
  Result := Device;
  while (Result <> nil) and (Result^.Parent <> nil) do
    Result := Result^.Parent;
end;

function AddUser(Users: PAbiDeviceUser; var Count: LongInt; Capacity: LongInt; Kind: LongWord; Node: LongWord;
  Name, Text: PChar; Number: LongWord): Boolean;
begin
  Result := Count < Capacity;
  if not Result then
    Exit;
  ZeroMemory(@Users[Count], SizeOf(TAbiDeviceUser));
  Users[Count].Kind := Kind;
  Users[Count].NodeId := Node;
  Users[Count].Count := Number;
  CopyText(@Users[Count].Name[0], Name, SizeOf(Users[Count].Name));
  CopyText(@Users[Count].Text[0], Text, SizeOf(Users[Count].Text));
  Inc(Count);
end;

function DescribeUsers(Node: LongWord; Users: PAbiDeviceUser; Capacity: LongInt): LongInt;
var
  Index: Integer;
  Disk: PBlockDevice;
  Volume: PVolume;
  RootVolume: PVolume;
  Device: PDeviceObject;
  Text: array[0..DeviceEventTextLength - 1] of Char;
begin
  Result := 0;
  RootVolume := SystemVolume;
  for Index := 0 to VolumeCount - 1 do
  begin
    Volume := VolumeAt(Index);
    if (Volume = nil) or (Volume^.Device = nil) then
      Continue;
    Disk := DiskOf(Volume^.Device);
    if (Disk = nil) or (Disk^.OwnerNode <> Node) or not Disk^.GateReady then
      Continue;
    Text[0] := #0;
    AppendText(@Text[0], SizeOf(Text), '/volumes/');
    AppendText(@Text[0], SizeOf(Text), @Volume^.Name[0]);
    AppendText(@Text[0], SizeOf(Text), ' on ');
    AppendText(@Text[0], SizeOf(Text), @Volume^.Device^.Name[0]);
    if Volume = RootVolume then
      AddUser(Users, Result, Capacity, DeviceUserSystemVolume, Node, @Disk^.Name[0], @Text[0], 1)
    else
      AddUser(Users, Result, Capacity, DeviceUserMountedVolume, Node, @Disk^.Name[0], @Text[0], 1);
  end;
  { The /dev entries of its disks a program holds open. }
  for Index := 0 to BlockDeviceCount - 1 do
  begin
    Disk := BlockDeviceAt(Index);
    if (Disk = nil) or (DiskOf(Disk)^.OwnerNode <> Node) or not DiskOf(Disk)^.GateReady then
      Continue;
    Device := FindDevice(@Disk^.Name[0]);
    if (Device = nil) or (Device^.OpenCount = 0) then
      Continue;
    Text[0] := #0;
    AppendText(@Text[0], SizeOf(Text), '/dev/');
    AppendText(@Text[0], SizeOf(Text), @Disk^.Name[0]);
    AppendText(@Text[0], SizeOf(Text), ' open');
    AddUser(Users, Result, Capacity, DeviceUserOpenFiles, Node, @Disk^.Name[0], @Text[0], Device^.OpenCount);
  end;
end;

{ Each disk of Node's write cache flushed (Linux's sd_sync_cache before
  a removal; NVMe's Flush). }
function Flush(Node: LongWord): Boolean;
var
  Index: Integer;
  Disk: PBlockDevice;
begin
  Result := True;
  for Index := 0 to BlockDeviceCount - 1 do
  begin
    Disk := BlockDeviceAt(Index);
    if (Disk = nil) or (Disk^.Parent <> nil) or (Disk^.OwnerNode <> Node) or not Disk^.GateReady then
      Continue;
    if not FlushBlockDevice(Disk) then
    begin
      DebugBeginMessage;
      DebugWriteTag('block');
      DebugWrite(@Disk^.Name[0]);
      DebugWriteLine(': its write cache could not be flushed before the removal');
      DebugEndMessage;
      Result := False;
    end;
  end;
end;

var
  Routines: TClassHoldRoutines;

procedure RegisterBlockDeviceHolds;
begin
  Routines.Name := 'block';
  Routines.Hold := @Hold;
  Routines.Settle := @Settle;
  Routines.DescribeUsers := @DescribeUsers;
  Routines.Flush := @Flush;
  RegisterClassHolds(@Routines);
end;

end.
