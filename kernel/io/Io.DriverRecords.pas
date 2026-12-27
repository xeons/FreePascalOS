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
  What drivers keep of what their devices said when they were set up,
  for the hardware report (HardwareDataDriverRecord): an NVMe
  controller's and its namespaces' identify data, a SATA disk's
  IDENTIFY, an SD card's CID, CSD and SCR, an I2C HID device's HID and
  report descriptors, the firmware files a driver asked for and what
  came of it. A driver adds a copy (AddDriverRecord) where it has the
  bytes anyway; nothing is asked of a device for the report.

  Records are only ever added (a device that goes keeps its records,
  as a log keeps its lines), each at most MaximumRecordBytes, at most
  MaximumRecords of them and MaximumTotalBytes in all: past that they
  are dropped. A record is never changed or freed once it is in the
  list, so a reader copies it without holding the list's lock.
}
unit Io.DriverRecords;

{$mode objfpc}
{$pointermath on}

interface

uses
  Abi.SystemCalls;

const
  MaximumRecords = 256;
  MaximumRecordBytes = 16384;
  MaximumTotalBytes = 1024 * 1024;

{ Keeps a copy of Data (Length bytes) as a record of Kind (DriverRecord*)
  for the device at Owner (its location, "PCI 0000:01:00.0"), Name
  saying which part of it ('' or nil for the device itself). Passive
  level. Nothing if the list is full. }
procedure AddDriverRecord(Kind: LongWord; Owner, Name: PChar; Data: Pointer; Length: LongWord);

{ The same for the device of Node (a PDeviceNode: its location is the
  owner), the part named Part followed by PartNumber when that is not
  negative ("namespace 1"). }
procedure AddNodeRecord(Kind: LongWord; Node: Pointer; Part: PChar; PartNumber: Int64; Data: Pointer; Length: LongWord);

{ Record Index (from 0): its header and its bytes (Length of them after
  the header in memory); nil past the last. }
function DriverRecordAt(Index: LongInt): PAbiDriverRecord;

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Kernel.PriorityLevel,
  Kernel.SpinLock,
  Memory.KernelHeap,
  Kernel.LedgerOwners,
  Io.TextBuffers,
  Io.DeviceNodes;

var
  { Zero is a free spin lock, so records may come before any
    initialization runs. }
  ListLock: TSpinLock;
  Records: array[0..MaximumRecords - 1] of PAbiDriverRecord;
  RecordCount: LongInt;
  TotalBytes: QWord;

procedure AddDriverRecord(Kind: LongWord; Owner, Name: PChar; Data: Pointer; Length: LongWord);
var
  Item: PAbiDriverRecord;
  PreviousLevel: TPriorityLevel;
  Added: Boolean;
  PreviousOwner: TLedgerOwner;
begin
  if (Data = nil) or (Length = 0) or (Length > MaximumRecordBytes) then
    Exit;
  if (RecordCount >= MaximumRecords) or (TotalBytes + Length > MaximumTotalBytes) then
    Exit;
  { The list's, never freed: the kernel's, not the driver's that added
    it (whose removal would find it left). }
  PreviousOwner := EnterLedgerOwner(LedgerOwnerKernel);
  Item := PAbiDriverRecord(AllocateKernelMemory(SizeOf(TAbiDriverRecord) + Length));
  LeaveLedgerOwner(PreviousOwner);
  if Item = nil then
    Exit;
  ZeroMemory(Item, SizeOf(TAbiDriverRecord));
  Item^.Kind := Kind;
  Item^.Length := Length;
  if Owner <> nil then
    CopyText(@Item^.Owner[0], Owner, DriverRecordOwnerCapacity);
  if Name <> nil then
    CopyText(@Item^.Name[0], Name, DriverRecordNameCapacity);
  CopyMemory(PByte(Item) + SizeOf(TAbiDriverRecord), Data, Length);
  PreviousLevel := AcquireSpinLock(ListLock);
  Added := (RecordCount < MaximumRecords) and (TotalBytes + Length <= MaximumTotalBytes);
  if Added then
  begin
    Records[RecordCount] := Item;
    Inc(TotalBytes, Length);
    Inc(RecordCount);
  end;
  ReleaseSpinLock(ListLock, PreviousLevel);
  if not Added then
    FreeKernelMemory(Item);
end;

procedure AddNodeRecord(Kind: LongWord; Node: Pointer; Part: PChar; PartNumber: Int64; Data: Pointer; Length: LongWord);
var
  Name: array[0..DriverRecordNameCapacity - 1] of Char;
  Owner: PChar;
begin
  Name[0] := #0;
  if Part <> nil then
    AppendText(@Name[0], SizeOf(Name), Part);
  if PartNumber >= 0 then
  begin
    if Part <> nil then
      AppendText(@Name[0], SizeOf(Name), ' ');
    AppendDecimalText(@Name[0], SizeOf(Name), QWord(PartNumber));
  end;
  Owner := nil;
  if Node <> nil then
    Owner := @PDeviceNode(Node)^.Location[0];
  AddDriverRecord(Kind, Owner, @Name[0], Data, Length);
end;

function DriverRecordAt(Index: LongInt): PAbiDriverRecord;
var
  PreviousLevel: TPriorityLevel;
begin
  Result := nil;
  if Index < 0 then
    Exit;
  PreviousLevel := AcquireSpinLock(ListLock);
  if Index < RecordCount then
    Result := Records[Index];
  ReleaseSpinLock(ListLock, PreviousLevel);
end;

end.
