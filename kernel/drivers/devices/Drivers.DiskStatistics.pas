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
  Disk statistics: a filter driver on every disk.

  For each whole disk a filter device of the driver "diskstats" is
  attached on top of the disk's storage device (Io.Manager device
  stacks). It passes every request down unchanged, with a completion
  routine that counts the reads and writes that worked, their bytes,
  and the ones that failed. The counts of every disk are written to the
  kernel log at the end (WriteDiskStatistics).

  It is the first filter driver, and shows the pattern: a dispatch
  routine that forwards with a completion routine, which also runs for
  requests the disk driver completes later from its interrupt.

  A disk whose driver restarted comes back with a new storage device
  (docs/architecture/stop-and-start.md): its filter is moved onto it
  (Io.BlockDevice's return routine), so its counts go on.
}
unit Drivers.DiskStatistics;

{$mode objfpc}

interface

{ Attaches a filter to every whole disk; call after the storage drivers
  started and before the disks are used. }
procedure AttachDiskStatistics;
procedure WriteDiskStatistics;

implementation

uses
  Runtime.Atomic,
  Runtime.Memory,
  Abi.SystemCalls,
  Io.Manager,
  Io.BlockDevice,
  Debug.Output;

type
  PDiskStatistics = ^TDiskStatistics;
  TDiskStatistics = record
    Disk: PBlockDevice;
    Filter: PDeviceObject;
    Lower: PDeviceObject;
    Reads: Int64;
    Writes: Int64;
    BytesRead: Int64;
    BytesWritten: Int64;
    Flushes: Int64;
    Discards: Int64;
    BytesDiscarded: Int64;
    Failures: Int64;
    { Requests sent down and not completed yet, and the most at once. }
    InFlight: Int64;
    MostInFlight: PtrUInt;
  end;

const
  MaximumFilteredDisks = 16;

var
  Filters: array[0..MaximumFilteredDisks - 1] of PDiskStatistics;
  FilterCount: Integer = 0;

procedure CountCompletedRequest(Request: PIoRequest; Context: Pointer);
var
  Statistics: PDiskStatistics;
begin
  Statistics := PDiskStatistics(Context);
  AtomicDecrement(Statistics^.InFlight);
  if Request^.Status <> ErrorNone then
    AtomicIncrement(Statistics^.Failures)
  else if Request^.Operation = IoFunctionRead then
  begin
    AtomicIncrement(Statistics^.Reads);
    AtomicFetchAndAdd(Statistics^.BytesRead, Request^.Information);
  end
  else if Request^.Operation = IoFunctionFlush then
    AtomicIncrement(Statistics^.Flushes)
  else if Request^.Operation = IoFunctionDiscard then
  begin
    AtomicIncrement(Statistics^.Discards);
    AtomicFetchAndAdd(Statistics^.BytesDiscarded, Request^.Information);
  end
  else
  begin
    AtomicIncrement(Statistics^.Writes);
    AtomicFetchAndAdd(Statistics^.BytesWritten, Request^.Information);
  end;
end;

procedure NoteInFlight(Statistics: PDiskStatistics; Count: Int64);
var
  Most: PtrUInt;
begin
  repeat
    Most := AtomicLoad(Statistics^.MostInFlight);
    if PtrUInt(Count) <= Most then
      Exit;
  until AtomicCompareExchange(Statistics^.MostInFlight, PtrUInt(Count), Most) = Most;
end;

function TransferThroughFilter(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Statistics: PDiskStatistics;
begin
  Statistics := PDiskStatistics(Device^.Extension);
  NoteInFlight(Statistics, AtomicIncrement(Statistics^.InFlight));
  Result := ForwardRequest(Statistics^.Lower, Request, @CountCompletedRequest, Statistics);
end;

{ Io.BlockDevice: Disk came back with a new storage device (its gate
  still held, so no request is between the two). The new device may
  have been made where the old one was freed: the filter is still
  attached only if it sits above it, not if the address is the same. }
procedure MoveFilterToNewDevice(Disk: PBlockDevice);
var
  Index: Integer;
  Statistics: PDiskStatistics;
begin
  for Index := 0 to FilterCount - 1 do
  begin
    Statistics := Filters[Index];
    if (Statistics^.Disk <> Disk) or (Disk^.StorageDevice = nil) then
      Continue;
    if (Statistics^.Lower = Disk^.StorageDevice) and (Disk^.StorageDevice^.AttachedAbove = Statistics^.Filter) then
      Continue;
    DetachDevice(Statistics^.Filter);
    Statistics^.Lower := AttachDevice(Statistics^.Filter, Disk^.StorageDevice);
    DebugBeginMessage;
    DebugWriteTag('diskstats');
    DebugWrite(@Disk^.Name[0]);
    DebugWriteLine(': its filter moved to the new driver''s device');
    DebugEndMessage;
  end;
end;

procedure AttachDiskStatistics;
var
  Dispatch: TDispatchTable;
  Driver: PDriverObject;
  Index: Integer;
  Disk: PBlockDevice;
  Filter: PDeviceObject;
  Statistics: PDiskStatistics;
begin
  FillMemory(@Dispatch, SizeOf(Dispatch), 0);
  Dispatch[IoFunctionRead] := @TransferThroughFilter;
  Dispatch[IoFunctionWrite] := @TransferThroughFilter;
  Dispatch[IoFunctionFlush] := @TransferThroughFilter;
  Dispatch[IoFunctionDiscard] := @TransferThroughFilter;
  Driver := CreateDriver('diskstats', Dispatch);
  RegisterBlockDeviceReturnRoutine(@MoveFilterToNewDevice);
  for Index := 0 to BlockDeviceCount - 1 do
  begin
    Disk := BlockDeviceAt(Index);
    if (Disk^.StorageDevice = nil) or (FilterCount = MaximumFilteredDisks) then
      Continue;
    Filter := CreateDevice(Driver, nil, DeviceKindBlock, 0, SizeOf(TDiskStatistics));
    if Filter = nil then
      Continue;
    Statistics := PDiskStatistics(Filter^.Extension);
    Statistics^.Disk := Disk;
    Statistics^.Filter := Filter;
    Statistics^.Lower := AttachDevice(Filter, Disk^.StorageDevice);
    Filters[FilterCount] := Statistics;
    Inc(FilterCount);
  end;
end;

procedure WriteDiskStatistics;
var
  Index: Integer;
  Statistics: PDiskStatistics;
begin
  for Index := 0 to FilterCount - 1 do
  begin
    Statistics := Filters[Index];
    DebugBeginMessage;
    DebugWriteTag('diskstats');
    DebugWrite(@Statistics^.Disk^.Name[0]);
    DebugWrite(': ');
    DebugWriteDecimal(Statistics^.Reads);
    DebugWrite(' reads (');
    DebugWriteSize(Statistics^.BytesRead);
    DebugWrite('), ');
    DebugWriteDecimal(Statistics^.Writes);
    DebugWrite(' writes (');
    DebugWriteSize(Statistics^.BytesWritten);
    DebugWrite('), ');
    DebugWriteDecimal(Statistics^.Flushes);
    DebugWrite(' flushes, ');
    if Statistics^.Discards > 0 then
    begin
      DebugWriteDecimal(Statistics^.Discards);
      DebugWrite(' discards (');
      DebugWriteSize(Statistics^.BytesDiscarded);
      DebugWrite('), ');
    end;
    DebugWriteDecimal(Statistics^.Failures);
    DebugWrite(' failed, at most ');
    DebugWriteDecimal(Statistics^.MostInFlight);
    DebugWriteLine(' at once');
    DebugEndMessage;
  end;
end;

end.
