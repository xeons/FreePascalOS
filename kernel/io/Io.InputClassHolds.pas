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
  The input class's part in a driver's stop (Io.DeviceClassHolds;
  docs/architecture/stop-and-start.md): keyboards, mice, touchpads and
  the other input devices of a node.

  An input device is the kernel's, not its driver's: its /dev entry
  (/dev/keyboard), the readers waiting on it (the console), its input
  source number in the event stream and its keyboard state outlive a
  stop. A driver names each of its node's input devices once
  (RegisterInputClassDevice, as the kernel), with what to do when its
  driver stops: Release, which lets go of every key and button held
  (a release event each, so no program sees a key stuck down while the
  driver is away) and drops what is half received.

  Held (a restart, a rebind) or failed (an unbind), an input device
  delivers nothing until a driver of its node starts again: its readers
  wait, as they wait for a key. Unlike a disk, its readers are not
  failed on an unbind: the console keeps /dev/keyboard open for the
  whole boot and would lose its keyboard for good (Linux's console
  reopens its input as devices come and go; this one does not), and an
  input device that is not sending is what an unplugged one looks like
  to a program reading events. The impact lists them as users.
}
unit Io.InputClassHolds;

{$mode objfpc}

interface

uses
  Io.Manager;

type
  TInputReleaseRoutine = procedure(Context: Pointer);

{ Records an input device of Node (a node's identifier): Name its /dev
  name or what it is ("PS/2 mouse"), Device its /dev device (nil if it
  has none: its users are the event stream's), Release run when its
  driver stops. Again for the same Node and Name: the record is
  updated. False if the table is full. Passive level. }
function RegisterInputClassDevice(Node: LongWord; Name: PChar; Device: PDeviceObject;
  Release: TInputReleaseRoutine; Context: Pointer): Boolean;
{ Node's driver was removed, or its hardware went (a USB keyboard
  unplugged), and its records go with it (an I2C device whose node its
  bus takes away: the next node registers again). The device itself
  stays the kernel's. Passive level. }
procedure UnregisterInputClassDevices(Node: LongWord);
{ Io.DeviceStopping, at start. }
procedure RegisterInputClassHolds;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Runtime.Text,
  Kernel.Mutex,
  Io.TextBuffers,
  Io.RuntimePower,
  Io.DeviceClassHolds;

const
  MaximumInputDevices = 32;

type
  TInputClassDevice = record
    Node: LongWord;
    Name: array[0..DeviceDriverNameLength - 1] of Char;
    Device: PDeviceObject;
    Release: TInputReleaseRoutine;
    Context: Pointer;
  end;

var
  Table: array[0..MaximumInputDevices - 1] of TInputClassDevice;
  TableCount: Integer;
  TableLock: TMutex;
  Routines: TClassHoldRoutines;

function RegisterInputClassDevice(Node: LongWord; Name: PChar; Device: PDeviceObject;
  Release: TInputReleaseRoutine; Context: Pointer): Boolean;
var
  Index: Integer;
  Found: Integer;
begin
  AcquireMutex(TableLock);
  Found := -1;
  for Index := 0 to TableCount - 1 do
    if (Table[Index].Node = Node) and TextIsEqual(@Table[Index].Name[0], Name) then
      Found := Index;
  if (Found < 0) and (TableCount < MaximumInputDevices) then
  begin
    Found := TableCount;
    Inc(TableCount);
  end;
  Result := Found >= 0;
  if Result then
  begin
    Table[Found].Node := Node;
    CopyText(@Table[Found].Name[0], Name, SizeOf(Table[Found].Name));
    Table[Found].Device := Device;
    { Open, it holds its node up (runtime power). The devices without
      one reach their readers through the event stream, always read:
      not held, as Linux's usbhid_open does not hold its interface (it
      asks for remote wakeup instead). }
    if (Device <> nil) and (Device^.PowerOwnerNode <> Node) then
    begin
      if Device^.OpenCount > 0 then
      begin
        ReleaseDeviceForClass(Device^.PowerOwnerNode);
        HoldDeviceForClass(Node);
      end;
      Device^.PowerOwnerNode := Node;
    end;
    Table[Found].Release := Release;
    Table[Found].Context := Context;
  end;
  ReleaseMutex(TableLock);
end;

procedure UnregisterInputClassDevices(Node: LongWord);
var
  Index: Integer;
  Kept: Integer;
begin
  AcquireMutex(TableLock);
  Kept := 0;
  for Index := 0 to TableCount - 1 do
    if Table[Index].Node <> Node then
    begin
      if Kept <> Index then
        Table[Kept] := Table[Index];
      Inc(Kept);
    end;
  TableCount := Kept;
  ReleaseMutex(TableLock);
end;

{ Keys and buttons let go of; nothing waits inside a driver (an input
  device has no requests in its driver: its readers wait on the device). }
function HoldInputs(Node: LongWord; Mode: TClassHoldMode; Milliseconds: QWord): Boolean;
var
  Index: Integer;
begin
  AcquireMutex(TableLock);
  for Index := 0 to TableCount - 1 do
    if (Table[Index].Node = Node) and Assigned(Table[Index].Release) then
      Table[Index].Release(Table[Index].Context);
  ReleaseMutex(TableLock);
  Result := True;
end;

procedure SettleInputs(Node: LongWord);
begin
  { An input device no driver took back stays, silent (see above). }
end;

function DescribeInputUsers(Node: LongWord; Users: PAbiDeviceUser; Capacity: LongInt): LongInt;
var
  Index: Integer;
  User: PAbiDeviceUser;
begin
  Result := 0;
  AcquireMutex(TableLock);
  for Index := 0 to TableCount - 1 do
  begin
    if (Table[Index].Node <> Node) or (Result >= Capacity) then
      Continue;
    User := Users + Result;
    ZeroMemory(User, SizeOf(TAbiDeviceUser));
    User^.Kind := DeviceUserInputDevice;
    User^.NodeId := Node;
    CopyText(@User^.Name[0], @Table[Index].Name[0], SizeOf(User^.Name));
    if Table[Index].Device <> nil then
    begin
      User^.Count := Table[Index].Device^.OpenCount;
      CopyText(@User^.Text[0], '/dev/', SizeOf(User^.Text));
      AppendText(@User^.Text[0], SizeOf(User^.Text), @Table[Index].Name[0]);
      if User^.Count > 0 then
        AppendText(@User^.Text[0], SizeOf(User^.Text), ' open (the console reads it)')
      else
        AppendText(@User^.Text[0], SizeOf(User^.Text), ' (nobody reads it)');
    end
    else
    begin
      User^.Count := 1;
      CopyText(@User^.Text[0], @Table[Index].Name[0], SizeOf(User^.Text));
      AppendText(@User^.Text[0], SizeOf(User^.Text), ': its events stop, keys and buttons let go');
    end;
    Inc(Result);
  end;
  ReleaseMutex(TableLock);
end;

procedure RegisterInputClassHolds;
begin
  InitializeMutex(TableLock);
  Routines.Name := 'input';
  Routines.Hold := @HoldInputs;
  Routines.Settle := @SettleInputs;
  Routines.DescribeUsers := @DescribeInputUsers;
  RegisterClassHolds(@Routines);
end;

end.
