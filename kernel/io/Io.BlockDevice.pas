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
  Block devices.

  A block device is anything that stores fixed-size blocks addressed by
  number: a whole disk exposed by a storage driver, or a partition of one.
  Block devices are objects named "disk0", "disk0p1" and so on, and are
  also kept in a list so they can be enumerated.

  A storage driver creates a device object (Io.Manager) for each disk -
  one without a name, since programs reach disks through the disk
  devices (Drivers.DiskDevices) - then a block device with
  CreateBlockDevice, fills in its geometry and that device object, and
  calls RegisterBlockDevice. Reading and writing blocks sends read and
  write requests to the device object, with Offset and Length in bytes
  (always whole blocks), and waits for them to complete. A partition
  device has no device object of its own: its requests are shifted by
  the partition start and passed to the parent device.

  ReadBlocks and WriteBlocks wait, so they must be called at
  PassiveLevel. The waits are bounded (Io.BoundedRequests): a thread
  that must end gives a request its driver never completes up after
  RequestGraceMilliseconds, and the transfer fails as on a disk
  error.

  Every request passes a gate counting those in flight: suspending to
  RAM closes it (new requests wait for resume) once the last one is
  done, so the storage drivers are idle when they are suspended.

  A disk that can be unplugged (a USB disk) is marked removable by its
  driver. When it goes, MarkDiskRemoved makes every later read, write
  and flush of it and its partitions fail at once, and
  UnlistBlockDevices takes them off the list. The objects themselves
  stay: the block cache and file systems may still hold their
  addresses. A partition dropped when its disk's table is read again
  (Io.PartitionRescan) goes the same way on its own: marked removed,
  then UnlistBlockDevice.

  A device may get a memory overlay (AttachMemoryOverlay, the live
  system's volume): from then on its writes go to memory
  (Io.BlockOverlay) and its reads take what was written from there and
  the rest from the device, which is never written again (and may be
  write-protected: a CD-ROM). Flushes have nothing to do, discards are
  not offered. One partition of such a disk may be let past the overlay
  (LetPartitionBypassOverlay, before its volume is mounted): its reads
  and writes go to the disk itself. The live system keeps its boot logs
  so on the medium's EFI system partition (Io.LiveMedium).
}
unit Io.BlockDevice;

{$mode objfpc}

interface

uses
  Kernel.Events,
  Io.Manager,
  Io.DeviceQueues;

const
  BlockDeviceNameLength = 32;
  BlockDeviceModelLength = 41;
  MaximumBlockDevices = 64;

type
  PBlockDevice = ^TBlockDevice;

  TBlockDevice = record
    Name: array[0..BlockDeviceNameLength - 1] of Char;
    Model: array[0..BlockDeviceModelLength - 1] of Char;
    BlockSize: LongWord;
    BlockCount: QWord;

    { Supplied by the driver for whole devices; nil for partitions. }
    StorageDevice: PDeviceObject;
    WriteProtected: Boolean;
    { Whole disks: can be unplugged. Disks: has been unplugged;
      partitions: also when dropped by a rescan of the table. }
    IsRemovable: Boolean;
    IsRemoved: Boolean;
    { Whole disks: the driver takes discard requests (TRIM, deallocate,
      unmap); at most MaximumDiscardBlocks blocks a request (0: no
      limit of its own). }
    SupportsDiscard: Boolean;
    MaximumDiscardBlocks: QWord;

    { Partitions only. }
    Parent: PBlockDevice;
    FirstBlockOnParent: QWord;
    PartitionNumber: LongWord;
    { GPT partitions: the entry's unique partition GUID, as the table
      stores it (mixed endian); what the kernel option rootpartition=
      and /etc/fstab's PARTUUID= name a partition by. }
    HasPartitionGuid: Boolean;
    PartitionGuid: array[0..15] of Byte;

    { Where its writes go instead of the device (a PBlockOverlay), nil
      for none. }
    Overlay: Pointer;
    { Partitions only: reads and writes go to the disk, past an overlay
      on the way. }
    BypassesOverlay: Boolean;

    { Whole disks: the device node its driver registered it for (the
      resource ledger's owner), and the gate its transfers pass
      (Io.DeviceQueues): held while the driver stops for a restart or
      a rebind, failing after an unbind
      (docs/architecture/stop-and-start.md). }
    OwnerNode: LongWord;
    Gate: TDeviceQueue;
    GateReady: Boolean;
    { Its driver stopped: the disk waits for a driver on its node to
      claim it back (CreateBlockDevice with its name). Claimed: taken
      back by the driver starting now, not yet registered again. }
    Parked: Boolean;
    Claimed: Boolean;
    { Registered again by a driver after a stop: its partitions, /dev
      devices and volumes are still there (AnnounceDiskArrival says it
      is back and does nothing more). }
    CameBack: Boolean;
    { A removable medium's identity (an SD card's CID), 0 if not known:
      a disk parked across its driver's stop is given back only to the
      same medium (GenerateDiskNameForMedium). }
    MediumIdentity: QWord;
  end;

  { One run of blocks for WriteBlocksTogether; Request and Completed
    belong to it while it runs. }
  TBlockWrite = record
    FirstBlock: QWord;
    BlockCount: LongWord;
    Buffer: Pointer;
    Request: TIoRequest;
    Completed: TEvent;
    { Its bounded request while in flight (Io.BoundedRequests). }
    Bounded: Pointer;
  end;
  PBlockWrite = ^TBlockWrite;

procedure InitializeBlockDevices;

{ Creates an unregistered block device object; nil if out of memory or
  the name is taken. }
function CreateBlockDevice(Name: PChar): PBlockDevice;

procedure RegisterBlockDevice(Device: PBlockDevice);

type
  { A whole disk registered again by a driver after a stop, its new
    storage device in place, before what waited at its gate goes on. }
  TBlockDeviceReturnRoutine = procedure(Device: PBlockDevice);

{ For what is attached to a disk's storage device (the disk statistics
  filter): told when the disk comes back with a new one. At start; a
  few at most. }
procedure RegisterBlockDeviceReturnRoutine(Routine: TBlockDeviceReturnRoutine);

{ Creates and registers a partition of Disk. }
function CreatePartitionDevice(Disk: PBlockDevice; PartitionNumber: LongWord;
  FirstBlock, BlockCount: QWord; PartitionGuid: PByte = nil): PBlockDevice;

{ Builds the next free whole-disk name, for example "disk2"; for a
  driver starting on a node whose disks are parked (a restart, a
  rebind), the next parked disk's name, which CreateBlockDevice then
  gives back. }
procedure GenerateDiskName(Name: PChar);
{ The same for a removable medium: a parked disk is given back only if
  its medium was this one (another card in the slot is a new disk; the
  parked one fails when the driver's start settles). }
procedure GenerateDiskNameForMedium(Name: PChar; Identity: QWord);

function ReadBlocks(Device: PBlockDevice; FirstBlock: QWord; BlockCount: LongWord;
  Buffer: Pointer): Boolean;
function WriteBlocks(Device: PBlockDevice; FirstBlock: QWord; BlockCount: LongWord;
  Buffer: Pointer): Boolean;

{ Writes Count runs of blocks of Device at once: all requests are sent
  before any is waited for, so a disk that queues commands works on them
  together. True if every one of them worked. }
function WriteBlocksTogether(Device: PBlockDevice; Writes: PBlockWrite; Count: Integer): Boolean;

{ Makes everything written so far durable: the disk writes its volatile
  cache to the medium. True also for disks that have no such cache. }
function FlushBlockDevice(Device: PBlockDevice): Boolean;

{ Tells the disk that BlockCount blocks from FirstBlock hold nothing
  worth keeping (they may read back as anything later). True if the
  disk took it; False for a disk that cannot discard, a bad range or an
  error. Callers go through Io.BlockCache.DiscardDeviceRange, which
  also forgets what the cache holds of the range. }
function DiscardBlocks(Device: PBlockDevice; FirstBlock, BlockCount: QWord): Boolean;
{ True if Device (or the disk of a partition) takes discards. }
function BlockDeviceSupportsDiscard(Device: PBlockDevice): Boolean;

function BlockDeviceIsPartition(Device: PBlockDevice): Boolean;
{ True if the device cannot be written: write-protected and without an
  overlay. }
function BlockDeviceIsReadOnly(Device: PBlockDevice): Boolean;
{ From now on Device's writes go to memory; False without memory or for
  a block size an overlay cannot take (not a divisor of 4096). }
function AttachMemoryOverlay(Device: PBlockDevice): Boolean;
function BlockDeviceHasOverlay(Device: PBlockDevice): Boolean;
{ From now on Partition's reads and writes go to its disk, past the
  disk's overlay; False for a write-protected disk or not a partition.
  Before its volume is mounted, so nothing of it is in the overlay. }
function LetPartitionBypassOverlay(Partition: PBlockDevice): Boolean;
{ The memory the device's overlay holds, 0 without one. }
function BlockDeviceOverlayBytes(Device: PBlockDevice): QWord;
{ These look at the disk for a partition. }
function BlockDeviceIsRemovable(Device: PBlockDevice): Boolean;
function BlockDeviceIsRemoved(Device: PBlockDevice): Boolean;

{ The disk was unplugged: its I/O (and its partitions') fails from now. }
procedure MarkDiskRemoved(Disk: PBlockDevice);
{ Takes Disk and its partitions off the list of block devices. }
procedure UnlistBlockDevices(Disk: PBlockDevice);
{ Takes only Device off the list (a partition a rescan dropped). }
procedure UnlistBlockDevice(Device: PBlockDevice);
function BlockDeviceSizeInBytes(Device: PBlockDevice): QWord;

function BlockDeviceCount: Integer;
function BlockDeviceAt(Index: Integer): PBlockDevice;

procedure WriteBlockDeviceDescription(Device: PBlockDevice);
{ Registers the block I/O gate with power management: while the system
  suspends, new requests wait and the gate closes once none is in
  flight. }
procedure RegisterBlockIoPowerHandler;

{ The block class's part in a driver's stop (Io.DeviceClassHolds,
  docs/architecture/stop-and-start.md). Node's disks: held (Wait) or
  failing, drained within Milliseconds, and parked as the kernel's. }
function HoldBlockDevicesOfNode(Node: LongWord; Wait: Boolean; Milliseconds: QWord): Boolean;
{ What a driver started on Node did not claim back fails from now. }
procedure SettleBlockDevicesOfNode(Node: LongWord);
{ Takes Disk's next transfer through its gate (False: it fails); for
  callers outside this unit that send requests themselves. }
function EnterDiskGate(Disk: PBlockDevice): Boolean;
procedure LeaveDiskGate(Disk: PBlockDevice);

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Abi.SystemCalls,
  Io.DeviceQueueRules,
  Io.Lights,
  Kernel.Mutex,
  Kernel.Clock,
  Io.PowerManagement,
  Io.BoundedRequests,
  Kernel.Panic,
  Kernel.LedgerOwners,
  Io.ResourceLedger,
  Objects.Manager,
  Io.BlockOverlay,
  Io.DeviceNodes,
  Io.DeviceCounters,
  Io.RequestWatchdog,
  Debug.Output;

var
  BlockDeviceObjectType: TObjectType;
  DeviceListLock: TMutex;
  Devices: array[0..MaximumBlockDevices - 1] of PBlockDevice;
  DeviceCount: Integer;
  NextDiskNumber: LongWord;

procedure InitializeGate; forward;

{ The request watchdog's check (Io.RequestWatchdog): a whole disk whose
  driver has had requests for the limit without completing one. }
procedure CheckDiskRequests;
var
  Index: Integer;
  Disk: PBlockDevice;
  Node: PDeviceNode;
  Limit: QWord;
begin
  AcquireMutex(DeviceListLock);
  for Index := 0 to DeviceCount - 1 do
  begin
    Disk := Devices[Index];
    if (Disk^.Parent <> nil) or not Disk^.GateReady or Disk^.Parked or Disk^.IsRemoved or
       (Disk^.OwnerNode = LedgerOwnerKernel) then
      Continue;
    Node := FindDeviceNode(Disk^.OwnerNode);
    if (Node = nil) or (Node^.State <> DeviceStateStarted) then
      Continue;
    Limit := RequestLimitFor(Node, DiskRequestLimitMilliseconds);
    if DeviceQueueStalled(Disk^.Gate, Limit) then
      ReportRequestHang(Node, @Disk^.Name[0], OldestInDriverMilliseconds(Disk^.Gate));
  end;
  ReleaseMutex(DeviceListLock);
end;

procedure InitializeBlockDevices;
begin
  InitializeGate;
  RegisterRequestWatch(@CheckDiskRequests);
  RegisterObjectType(BlockDeviceObjectType, 'BlockDevice', SizeOf(TBlockDevice), nil);
  InitializeMutex(DeviceListLock);
  DeviceCount := 0;
  NextDiskNumber := 0;
end;

{ The parked disk of the current owner's named Name (any, for nil)
  that no driver claimed yet; nil if none. }
const
  AnyMedium = High(QWord);

function ParkedDiskOfCurrentOwner(Name: PChar; Identity: QWord = AnyMedium): PBlockDevice;
var
  Index: Integer;
  Owner: TLedgerOwner;
begin
  Result := nil;
  Owner := CurrentLedgerOwner;
  if Owner = LedgerOwnerKernel then
    Exit;
  AcquireMutex(DeviceListLock);
  for Index := 0 to DeviceCount - 1 do
    if Devices[Index]^.Parked and not Devices[Index]^.Claimed and (Devices[Index]^.OwnerNode = Owner) and
       ((Name = nil) or TextIsEqual(@Devices[Index]^.Name[0], Name)) and
       ((Identity = AnyMedium) or (Devices[Index]^.MediumIdentity = Identity)) then
    begin
      Result := Devices[Index];
      Break;
    end;
  ReleaseMutex(DeviceListLock);
end;

function CreateBlockDevice(Name: PChar): PBlockDevice;
var
  Path: array[0..BlockDeviceNameLength + 15] of Char;
  PreviousOwner: TLedgerOwner;
begin
  { A driver starting again on its node gets its disk back. }
  Result := ParkedDiskOfCurrentOwner(Name);
  if Result <> nil then
  begin
    Result^.Claimed := True;
    Exit;
  end;
  { Named \Storage\<name> in the object namespace. The object is the
    object manager's (volumes and caches may hold it past its driver's
    node); the node holds its place in the list (RegisterBlockDevice). }
  CopyText(@Path[0], '\Storage\', SizeOf(Path));
  CopyText(@Path[9], Name, SizeOf(Path) - 9);
  PreviousOwner := EnterLedgerOwner(LedgerOwnerKernel);
  Result := PBlockDevice(CreateObject(BlockDeviceObjectType, @Path[0]));
  LeaveLedgerOwner(PreviousOwner);
  if Result <> nil then
    CopyText(@Result^.Name[0], Name, BlockDeviceNameLength);
end;

var
  ReturnRoutines: array[0..3] of TBlockDeviceReturnRoutine;
  ReturnRoutineCount: Integer;

procedure RegisterBlockDeviceReturnRoutine(Routine: TBlockDeviceReturnRoutine);
begin
  if ReturnRoutineCount > High(ReturnRoutines) then
    Exit;
  ReturnRoutines[ReturnRoutineCount] := Routine;
  Inc(ReturnRoutineCount);
end;

procedure RegisterBlockDevice(Device: PBlockDevice);
var
  Listed: Boolean;
  Index: Integer;
begin
  if Device^.Parked then
  begin
    { Back with a driver: what is attached to the disk moves to its new
      storage device, then what waited at its gate goes on. }
    Device^.OwnerNode := CurrentLedgerOwner;
    Device^.Parked := False;
    Device^.Claimed := False;
    Device^.CameBack := True;
    LedgerHandOver(DeviceLedgerBlockDevice, PtrUInt(Device), Device^.OwnerNode);
    for Index := 0 to ReturnRoutineCount - 1 do
      ReturnRoutines[Index](Device);
    ReleaseDeviceQueue(Device^.Gate);
    DebugBeginMessage;
    DebugWriteTag('block');
    DebugWrite(@Device^.Name[0]);
    DebugWriteLine(': back with its driver');
    DebugEndMessage;
    Exit;
  end;
  if (Device^.Parent = nil) and not Device^.GateReady then
  begin
    Device^.OwnerNode := CurrentLedgerOwner;
    InitializeDeviceQueue(Device^.Gate, @Device^.Name[0], DeviceQueueParallel, High(LongInt), nil, nil);
    Device^.GateReady := True;
  end;
  AcquireMutex(DeviceListLock);
  Listed := DeviceCount < MaximumBlockDevices;
  if Listed then
  begin
    Devices[DeviceCount] := Device;
    Inc(DeviceCount);
  end;
  ReleaseMutex(DeviceListLock);
  if Listed then
    LedgerTake(DeviceLedgerBlockDevice, PtrUInt(Device), 0, @Device^.Name[0]);
end;

procedure AppendText(Destination: PChar; Capacity: PtrUInt; Text: PChar);
var
  Length: PtrUInt;
begin
  Length := TextLength(Destination);
  CopyText(Destination + Length, Text, Capacity - Length);
end;

procedure GenerateDiskName(Name: PChar);
begin
  GenerateDiskNameForMedium(Name, AnyMedium);
end;

procedure GenerateDiskNameForMedium(Name: PChar; Identity: QWord);
var
  NumberText: TNumberText;
  Parked: PBlockDevice;
begin
  { A driver starting again on its node: its parked disk's name. }
  Parked := ParkedDiskOfCurrentOwner(nil, Identity);
  if Parked <> nil then
  begin
    CopyText(Name, @Parked^.Name[0], BlockDeviceNameLength);
    Exit;
  end;
  AcquireMutex(DeviceListLock);
  CopyText(Name, 'disk', BlockDeviceNameLength);
  AppendText(Name, BlockDeviceNameLength, FormatDecimal(NextDiskNumber, NumberText));
  Inc(NextDiskNumber);
  ReleaseMutex(DeviceListLock);
end;

function CreatePartitionDevice(Disk: PBlockDevice; PartitionNumber: LongWord;
  FirstBlock, BlockCount: QWord; PartitionGuid: PByte): PBlockDevice;
var
  Name: array[0..BlockDeviceNameLength - 1] of Char;
  NumberText: TNumberText;
begin
  CopyText(@Name[0], @Disk^.Name[0], BlockDeviceNameLength);
  AppendText(@Name[0], BlockDeviceNameLength, 'p');
  AppendText(@Name[0], BlockDeviceNameLength, FormatDecimal(PartitionNumber, NumberText));

  Result := CreateBlockDevice(@Name[0]);
  if Result = nil then
    Exit;

  ReferenceObject(Disk);
  Result^.Parent := Disk;
  Result^.FirstBlockOnParent := FirstBlock;
  Result^.BlockCount := BlockCount;
  Result^.BlockSize := Disk^.BlockSize;
  Result^.PartitionNumber := PartitionNumber;
  if PartitionGuid <> nil then
  begin
    Result^.HasPartitionGuid := True;
    CopyMemory(@Result^.PartitionGuid[0], PartitionGuid, SizeOf(Result^.PartitionGuid));
  end;
  CopyText(@Result^.Model[0], @Disk^.Model[0], BlockDeviceModelLength);
  RegisterBlockDevice(Result);
end;

{ --- The gate ------------------------------------------------------------ }

var
  GateLock: TMutex;
  GateOpen: TEvent;
  GateIdle: TEvent;
  InFlight: Integer;
  GateClosed: Boolean;
  GateReady: Boolean;

procedure InitializeGate;
begin
  InitializeMutex(GateLock);
  InitializeEvent(GateOpen, EventKindNotification, True);
  InitializeEvent(GateIdle, EventKindNotification, True);
  GateReady := True;
end;

{ Waits while the gate is closed, then counts one request in flight. }
procedure EnterGate;
begin
  if not GateReady then
    Exit;
  repeat
    WaitForEvent(GateOpen);
    AcquireMutex(GateLock);
    if not GateClosed then
    begin
      Inc(InFlight);
      ResetEvent(GateIdle);
      ReleaseMutex(GateLock);
      Exit;
    end;
    ReleaseMutex(GateLock);
  until False;
end;

procedure LeaveGate;
begin
  if not GateReady then
    Exit;
  AcquireMutex(GateLock);
  Dec(InFlight);
  if InFlight = 0 then
    SignalEvent(GateIdle);
  ReleaseMutex(GateLock);
end;

procedure CloseGate(Context: Pointer);
begin
  AcquireMutex(GateLock);
  GateClosed := True;
  ResetEvent(GateOpen);
  ReleaseMutex(GateLock);
  WaitForEvent(GateIdle);
end;

procedure OpenGate(Context: Pointer);
begin
  AcquireMutex(GateLock);
  GateClosed := False;
  SignalEvent(GateOpen);
  ReleaseMutex(GateLock);
end;

procedure RegisterBlockIoPowerHandler;
begin
  RegisterPowerHandler('block I/O', PowerStageServices, @CloseGate, @OpenGate, nil);
end;

{ --- Each disk's gate (a driver's stop) --------------------------------- }

function EnterDiskGate(Disk: PBlockDevice): Boolean;
begin
  if (Disk = nil) or not Disk^.GateReady then
    Exit(True);
  Result := EnterDeviceQueue(Disk^.Gate) = ErrorNone;
end;

procedure LeaveDiskGate(Disk: PBlockDevice);
begin
  if (Disk <> nil) and Disk^.GateReady then
    LeaveDeviceQueue(Disk^.Gate);
end;

{ Both gates: the disk's (a stop), then the system's (suspend). }
function EnterGates(Disk: PBlockDevice): Boolean;
begin
  Result := EnterDiskGate(Disk);
  if Result then
    EnterGate;
end;

procedure LeaveGates(Disk: PBlockDevice);
begin
  LeaveGate;
  LeaveDiskGate(Disk);
end;

function HoldBlockDevicesOfNode(Node: LongWord; Wait: Boolean; Milliseconds: QWord): Boolean;
var
  Index: Integer;
  Disk: PBlockDevice;
  Found: array[0..MaximumBlockDevices - 1] of PBlockDevice;
  Count: Integer;
begin
  Result := True;
  Count := 0;
  AcquireMutex(DeviceListLock);
  for Index := 0 to DeviceCount - 1 do
    if (Devices[Index]^.Parent = nil) and Devices[Index]^.GateReady and not Devices[Index]^.Parked and
       (Devices[Index]^.OwnerNode = Node) then
    begin
      Found[Count] := Devices[Index];
      Inc(Count);
    end;
  ReleaseMutex(DeviceListLock);
  for Index := 0 to Count - 1 do
  begin
    Disk := Found[Index];
    if Wait then
      HoldDeviceQueue(Disk^.Gate)
    else
      FailDeviceQueue(Disk^.Gate);
    if not DrainDeviceQueue(Disk^.Gate, Milliseconds) then
      Result := False;
    Disk^.Claimed := False;
    Disk^.Parked := True;
    { The disk is the kernel's while no driver has it. }
    LedgerHandOver(DeviceLedgerBlockDevice, PtrUInt(Disk), LedgerOwnerKernel);
    DebugBeginMessage;
    DebugWriteTag('block');
    DebugWrite(@Disk^.Name[0]);
    if Wait then
      DebugWriteLine(': held while its driver stops')
    else
      DebugWriteLine(': its driver is gone; transfers fail until one is bound');
    DebugEndMessage;
  end;
end;

procedure SettleBlockDevicesOfNode(Node: LongWord);
var
  Index: Integer;
begin
  AcquireMutex(DeviceListLock);
  for Index := 0 to DeviceCount - 1 do
    if Devices[Index]^.Parked and (Devices[Index]^.OwnerNode = Node) and
       (DeviceQueueState(Devices[Index]^.Gate) <> DeviceQueueFailing) then
      FailDeviceQueue(Devices[Index]^.Gate);
  ReleaseMutex(DeviceListLock);
end;

function RangeIsValid(Device: PBlockDevice; FirstBlock: QWord; BlockCount: LongWord): Boolean;
begin
  Result := (BlockCount > 0) and (FirstBlock < Device^.BlockCount) and
    (BlockCount <= Device^.BlockCount - FirstBlock);
end;

{ Sends one read or write request for whole blocks to the storage
  device and waits for it. }
const
  { Linux's nvme_max_retries (drivers/nvme/host/core.c). }
  TransferRetriesAfterHold = 5;

{ The disk's holds so far (0 without a gate). }
function GateHolds(Device: PBlockDevice): QWord;
begin
  Result := 0;
  if Device^.GateReady then
    Result := DeviceQueueHoldCount(Device^.Gate);
end;

{ The disk's node stops to start again (a restart, a recovery, a
  module's reload) or did while the request was in its driver: the
  request was cut short by the stop, not refused by the disk. }
function HeldDuring(Device: PBlockDevice; HoldsBefore: QWord): Boolean;
begin
  Result := Device^.GateReady and ((GateHolds(Device) <> HoldsBefore) or
    (DeviceQueueState(Device^.Gate) = DeviceQueueHolding));
end;

function TransferBlocks(Device: PBlockDevice; Operation: TIoFunction; FirstBlock: QWord;
  BlockCount: LongWord; Buffer: Pointer): Boolean;
var
  Request: TIoRequest;
  HoldsBefore: QWord;
  Retries: LongInt;
  Counted: PDeviceNode;
  StartedAt: QWord;
  Status: LongInt;
begin
  Retries := 0;
  repeat
    FillMemory(@Request, SizeOf(Request), 0);
    Request.Operation := Operation;
    Request.Buffer := Buffer;
    Request.Length := QWord(BlockCount) * Device^.BlockSize;
    Request.Offset := FirstBlock * Device^.BlockSize;
    HoldsBefore := GateHolds(Device);
    if not EnterGates(Device) then
      Exit(False);
    { ledtrig-disk's disk-activity, disk-read and disk-write. }
    NoteDiskActivity(Operation = IoFunctionWrite);
    { The node's counts (Io.DeviceCounters), here when its driver has no
      request queue that counts them. }
    Counted := nil;
    if Device^.GateReady and (Device^.Gate.Node <> nil) and
       not PDeviceNode(Device^.Gate.Node)^.Counters.CountsRequests then
      Counted := PDeviceNode(Device^.Gate.Node);
    StartedAt := 0;
    if Counted <> nil then
    begin
      StartedAt := ClockNanoseconds;
      CountGateEntered(Counted);
    end;
    Status := CallDriverAndWaitBounded(Device^.StorageDevice, Request, False);
    Result := (Status = ErrorNone) and (QWord(Request.Information) = Request.Length);
    if (Status = ErrorNone) and not Result then
      Status := ErrorIo;
    if Counted <> nil then
      CountGateLeft(Counted, Status, Operation = IoFunctionWrite, QWord(Request.Information), StartedAt);
    LeaveGates(Device);
    { A request its driver's stop cut short is sent again once the node
      runs again (the gate holds it until then), as blk-mq requeues the
      requests a controller reset ended and libata's error handler
      retries the commands it aborted, at most nvme_max_retries (5)
      times. A hold that ends in failing (an unbind) fails the gate. }
    if Result or not HeldDuring(Device, HoldsBefore) or (Retries >= TransferRetriesAfterHold) then
      Break;
    Inc(Retries);
  until False;
end;

{ The device's own blocks, below any overlay. }
{ The disk under Device and where Device starts on it. }
function DiskUnder(Device: PBlockDevice; out Shift: QWord): PBlockDevice;
begin
  Shift := 0;
  Result := Device;
  while Result^.Parent <> nil do
  begin
    Shift := Shift + Result^.FirstBlockOnParent;
    Result := Result^.Parent;
  end;
end;

{ A partition let past the overlay: straight to the disk. }
function TransferPastOverlay(Device: PBlockDevice; Operation: TIoFunction; FirstBlock: QWord;
  BlockCount: LongWord; Buffer: Pointer): Boolean;
var
  Disk: PBlockDevice;
  Shift: QWord;
begin
  Disk := DiskUnder(Device, Shift);
  Result := TransferBlocks(Disk, Operation, Shift + FirstBlock, BlockCount, Buffer);
end;

function ReadBlocksBelow(Device: PBlockDevice; FirstBlock: QWord; BlockCount: LongWord;
  Buffer: Pointer): Boolean;
begin
  if Device^.Parent <> nil then
    Result := ReadBlocks(Device^.Parent, Device^.FirstBlockOnParent + FirstBlock, BlockCount, Buffer)
  else
    Result := TransferBlocks(Device, IoFunctionRead, FirstBlock, BlockCount, Buffer);
end;

{ --- The memory overlay ------------------------------------------------------- }

function BlocksPerChunk(Device: PBlockDevice): LongWord;
begin
  Result := OverlayChunkBytes div Device^.BlockSize;
end;

{ Reads through the overlay: each chunk written comes from memory, each
  run of blocks of chunks never written from the device in one read. }
function ReadThroughOverlay(Device: PBlockDevice; FirstBlock: QWord; BlockCount: LongWord;
  Buffer: PByte): Boolean;
var
  Overlay: PBlockOverlay;
  PerChunk: LongWord;
  Block: QWord;
  LastBlock: QWord;
  RunEnd: QWord;
  Chunk: Pointer;
begin
  Overlay := PBlockOverlay(Device^.Overlay);
  PerChunk := BlocksPerChunk(Device);
  Block := FirstBlock;
  LastBlock := FirstBlock + BlockCount;
  while Block < LastBlock do
  begin
    Chunk := FindOverlayChunk(Overlay, Block div PerChunk);
    if Chunk <> nil then
    begin
      CopyMemory(Buffer + (Block - FirstBlock) * Device^.BlockSize,
        PByte(Chunk) + (Block mod PerChunk) * Device^.BlockSize, Device^.BlockSize);
      Inc(Block);
      Continue;
    end;
    { To the end of this chunk, and on through chunks never written. }
    RunEnd := (Block div PerChunk + 1) * PerChunk;
    while (RunEnd < LastBlock) and (FindOverlayChunk(Overlay, RunEnd div PerChunk) = nil) do
      RunEnd := RunEnd + PerChunk;
    if RunEnd > LastBlock then
      RunEnd := LastBlock;
    if not ReadBlocksBelow(Device, Block, LongWord(RunEnd - Block),
       Buffer + (Block - FirstBlock) * Device^.BlockSize) then
      Exit(False);
    Block := RunEnd;
  end;
  Result := True;
end;

{ The chunk for a write, copied up from the device when the write does
  not cover all of it. The caller holds the overlay's lock. }
function ChunkForWrite(Device: PBlockDevice; Index: QWord; Covered: Boolean): Pointer;
var
  Overlay: PBlockOverlay;
  PerChunk: LongWord;
  First: QWord;
  Count: QWord;
begin
  Overlay := PBlockOverlay(Device^.Overlay);
  Result := FindOverlayChunk(Overlay, Index);
  if Result <> nil then
    Exit;
  Result := AddOverlayChunk(Overlay, Index);
  if Result = nil then
  begin
    if not Overlay^.RanOut then
    begin
      Overlay^.RanOut := True;
      DebugBeginMessage;
      DebugWriteTag('block');
      DebugWrite(@Device^.Name[0]);
      DebugWriteLine(': the memory overlay is full, writes fail');
      DebugEndMessage;
    end;
    Exit;
  end;
  if Covered then
    Exit;
  PerChunk := BlocksPerChunk(Device);
  First := Index * PerChunk;
  Count := PerChunk;
  if First + Count > Device^.BlockCount then
    Count := Device^.BlockCount - First;
  if not ReadBlocksBelow(Device, First, LongWord(Count), Result) then
    Result := nil;
end;

function WriteThroughOverlay(Device: PBlockDevice; FirstBlock: QWord; BlockCount: LongWord;
  Buffer: PByte): Boolean;
var
  Overlay: PBlockOverlay;
  PerChunk: LongWord;
  Block: QWord;
  LastBlock: QWord;
  ChunkIndex: QWord;
  ChunkFirst: QWord;
  ChunkEnd: QWord;
  Covered: Boolean;
  Chunk: PByte;
  Piece: QWord;
begin
  Overlay := PBlockOverlay(Device^.Overlay);
  PerChunk := BlocksPerChunk(Device);
  Result := True;
  LockOverlay(Overlay);
  Block := FirstBlock;
  LastBlock := FirstBlock + BlockCount;
  while Block < LastBlock do
  begin
    ChunkIndex := Block div PerChunk;
    ChunkFirst := ChunkIndex * PerChunk;
    ChunkEnd := ChunkFirst + PerChunk;
    if ChunkEnd > LastBlock then
      Piece := LastBlock - Block
    else
      Piece := ChunkEnd - Block;
    Covered := (Block = ChunkFirst) and (Piece = PerChunk);
    Chunk := ChunkForWrite(Device, ChunkIndex, Covered);
    if Chunk = nil then
    begin
      Result := False;
      Break;
    end;
    CopyMemory(Chunk + (Block - ChunkFirst) * Device^.BlockSize, Buffer + (Block - FirstBlock) * Device^.BlockSize,
      Piece * Device^.BlockSize);
    Block := Block + Piece;
  end;
  UnlockOverlay(Overlay);
end;

function AttachMemoryOverlay(Device: PBlockDevice): Boolean;
var
  Overlay: PBlockOverlay;
begin
  if Device^.Overlay <> nil then
    Exit(True);
  if (Device^.BlockSize = 0) or (Device^.BlockSize > OverlayChunkBytes) or
     (OverlayChunkBytes mod Device^.BlockSize <> 0) then
    Exit(False);
  Overlay := CreateBlockOverlay;
  if Overlay = nil then
    Exit(False);
  Device^.Overlay := Overlay;
  Result := True;
end;

function LetPartitionBypassOverlay(Partition: PBlockDevice): Boolean;
var
  Shift: QWord;
begin
  Result := (Partition^.Parent <> nil) and not DiskUnder(Partition, Shift)^.WriteProtected;
  if Result then
    Partition^.BypassesOverlay := True;
end;

function BlockDeviceHasOverlay(Device: PBlockDevice): Boolean;
begin
  Result := Device^.Overlay <> nil;
end;

function BlockDeviceOverlayBytes(Device: PBlockDevice): QWord;
begin
  if Device^.Overlay = nil then
    Result := 0
  else
    Result := OverlayBytesUsed(PBlockOverlay(Device^.Overlay));
end;

{ --- Reading and writing ------------------------------------------------------- }

function ReadBlocks(Device: PBlockDevice; FirstBlock: QWord; BlockCount: LongWord;
  Buffer: Pointer): Boolean;
begin
  if not RangeIsValid(Device, FirstBlock, BlockCount) or BlockDeviceIsRemoved(Device) then
    Exit(False);

  if Device^.BypassesOverlay then
    Result := TransferPastOverlay(Device, IoFunctionRead, FirstBlock, BlockCount, Buffer)
  else if Device^.Overlay <> nil then
    Result := ReadThroughOverlay(Device, FirstBlock, BlockCount, Buffer)
  else
    Result := ReadBlocksBelow(Device, FirstBlock, BlockCount, Buffer);
end;

function WriteBlocks(Device: PBlockDevice; FirstBlock: QWord; BlockCount: LongWord;
  Buffer: Pointer): Boolean;
begin
  if (not RangeIsValid(Device, FirstBlock, BlockCount)) or BlockDeviceIsReadOnly(Device) or
     BlockDeviceIsRemoved(Device) then
    Exit(False);

  if Device^.BypassesOverlay then
    Result := TransferPastOverlay(Device, IoFunctionWrite, FirstBlock, BlockCount, Buffer)
  else if Device^.Overlay <> nil then
    Result := WriteThroughOverlay(Device, FirstBlock, BlockCount, Buffer)
  else if Device^.Parent <> nil then
    Result := WriteBlocks(Device^.Parent, Device^.FirstBlockOnParent + FirstBlock, BlockCount, Buffer)
  else
    Result := TransferBlocks(Device, IoFunctionWrite, FirstBlock, BlockCount, Buffer);
end;

function WriteBlocksTogether(Device: PBlockDevice; Writes: PBlockWrite; Count: Integer): Boolean;
var
  GiveUpAt: QWord;
  Disk: PBlockDevice;
  Shift: QWord;
  Index: Integer;
  Write: PBlockWrite;
  HoldsBefore: QWord;
begin
  for Index := 0 to Count - 1 do
    if not RangeIsValid(Device, Writes[Index].FirstBlock, Writes[Index].BlockCount) then
      Exit(False);
  if BlockDeviceIsReadOnly(Device) or BlockDeviceIsRemoved(Device) then
    Exit(False);
  { Partitions forward to their disk, shifted; an overlay on the way
    takes the writes one by one. }
  Disk := Device;
  if Device^.BypassesOverlay then
    Disk := nil;
  while Disk <> nil do
  begin
    if Disk^.Overlay <> nil then
    begin
      Result := True;
      for Index := 0 to Count - 1 do
        if not WriteBlocks(Device, Writes[Index].FirstBlock, Writes[Index].BlockCount, Writes[Index].Buffer) then
          Result := False;
      Exit;
    end;
    Disk := Disk^.Parent;
  end;
  Disk := Device;
  Shift := 0;
  while Disk^.Parent <> nil do
  begin
    Shift := Shift + Disk^.FirstBlockOnParent;
    Disk := Disk^.Parent;
  end;
  HoldsBefore := GateHolds(Disk);
  if not EnterGates(Disk) then
    Exit(False);
  { All in flight at once, each a bounded request (or, without memory
    for one, sent and waited for on its own as before). }
  for Index := 0 to Count - 1 do
  begin
    Write := @Writes[Index];
    FillMemory(@Write^.Request, SizeOf(Write^.Request), 0);
    InitializeEvent(Write^.Completed, EventKindNotification, False);
    Write^.Request.Operation := IoFunctionWrite;
    Write^.Request.Buffer := Write^.Buffer;
    Write^.Request.Length := QWord(Write^.BlockCount) * Disk^.BlockSize;
    Write^.Request.Offset := (Shift + Write^.FirstBlock) * Disk^.BlockSize;
    Write^.Bounded := StartBoundedRequest(Disk^.StorageDevice, Write^.Request);
  end;
  Result := True;
  GiveUpAt := NeverDue;
  for Index := 0 to Count - 1 do
  begin
    Write := @Writes[Index];
    if Write^.Bounded <> nil then
      FinishBoundedRequest(Write^.Bounded, Write^.Request, False, GiveUpAt)
    else
      CallDriverAndWait(Disk^.StorageDevice, Write^.Request, False);
    if (Write^.Request.Status <> ErrorNone) or (QWord(Write^.Request.Information) <> Write^.Request.Length) then
      Result := False;
  end;
  LeaveGates(Disk);
  { Writes its driver's stop cut short: again, one by one (each retried
    as TransferBlocks retries). }
  if Result or not HeldDuring(Disk, HoldsBefore) then
    Exit;
  Result := True;
  for Index := 0 to Count - 1 do
  begin
    Write := @Writes[Index];
    if ((Write^.Request.Status <> ErrorNone) or (QWord(Write^.Request.Information) <> Write^.Request.Length)) and
       not TransferBlocks(Disk, IoFunctionWrite, Shift + Write^.FirstBlock, Write^.BlockCount, Write^.Buffer) then
      Result := False;
  end;
end;

function FlushBlockDevice(Device: PBlockDevice): Boolean;
var
  Request: TIoRequest;
  Status: LongInt;
  Shift: QWord;
  HoldsBefore: QWord;
  Retries: LongInt;
begin
  if Device^.BypassesOverlay then
    Device := DiskUnder(Device, Shift)
  else if Device^.Overlay <> nil then
    Exit(not BlockDeviceIsRemoved(Device));
  if Device^.Parent <> nil then
    Exit(FlushBlockDevice(Device^.Parent));
  if Device^.StorageDevice = nil then
    Exit(True);
  if Device^.IsRemoved then
    Exit(False);
  Retries := 0;
  repeat
    FillMemory(@Request, SizeOf(Request), 0);
    Request.Operation := IoFunctionFlush;
    HoldsBefore := GateHolds(Device);
    if not EnterGates(Device) then
      Exit(False);
    Status := CallDriverAndWaitBounded(Device^.StorageDevice, Request, False);
    LeaveGates(Device);
    Result := (Status = ErrorNone) or (Status = ErrorUnsupported);
    if Result or not HeldDuring(Device, HoldsBefore) or (Retries >= TransferRetriesAfterHold) then
      Break;
    Inc(Retries);
  until False;
end;

{ The largest discard request: what the disk takes, and never more than
  1 GiB of bytes, so that no request runs for long. }
function DiscardPieceBlocks(Disk: PBlockDevice): QWord;
const
  LargestDiscardBytes = QWord(1) shl 30;
begin
  Result := LargestDiscardBytes div Disk^.BlockSize;
  if (Disk^.MaximumDiscardBlocks > 0) and (Disk^.MaximumDiscardBlocks < Result) then
    Result := Disk^.MaximumDiscardBlocks;
end;

function DiscardBlocks(Device: PBlockDevice; FirstBlock, BlockCount: QWord): Boolean;
var
  Request: TIoRequest;
  Piece: QWord;
begin
  if (BlockCount = 0) or (FirstBlock >= Device^.BlockCount) or (BlockCount > Device^.BlockCount - FirstBlock) or
     BlockDeviceIsReadOnly(Device) or BlockDeviceIsRemoved(Device) or not BlockDeviceSupportsDiscard(Device) then
    Exit(False);
  if Device^.Parent <> nil then
    Exit(DiscardBlocks(Device^.Parent, Device^.FirstBlockOnParent + FirstBlock, BlockCount));
  Result := True;
  while BlockCount > 0 do
  begin
    Piece := DiscardPieceBlocks(Device);
    if Piece > BlockCount then
      Piece := BlockCount;
    FillMemory(@Request, SizeOf(Request), 0);
    Request.Operation := IoFunctionDiscard;
    Request.Offset := FirstBlock * Device^.BlockSize;
    Request.Length := Piece * Device^.BlockSize;
    if not EnterGates(Device) then
      Exit(False);
    if CallDriverAndWaitBounded(Device^.StorageDevice, Request, False) <> ErrorNone then
      Result := False;
    LeaveGates(Device);
    if not Result then
      Exit;
    FirstBlock := FirstBlock + Piece;
    BlockCount := BlockCount - Piece;
  end;
end;

function BlockDeviceSupportsDiscard(Device: PBlockDevice): Boolean;
begin
  if Device^.Overlay <> nil then
    Result := False
  else if Device^.Parent <> nil then
    Result := BlockDeviceSupportsDiscard(Device^.Parent)
  else
    Result := Device^.SupportsDiscard and (Device^.StorageDevice <> nil);
end;

function BlockDeviceIsPartition(Device: PBlockDevice): Boolean;
begin
  Result := Device^.Parent <> nil;
end;

function BlockDeviceIsReadOnly(Device: PBlockDevice): Boolean;
var
  Shift: QWord;
begin
  if Device^.BypassesOverlay then
    Result := DiskUnder(Device, Shift)^.WriteProtected
  else if Device^.Overlay <> nil then
    Result := False
  else if Device^.Parent <> nil then
    Result := BlockDeviceIsReadOnly(Device^.Parent)
  else
    Result := Device^.WriteProtected;
end;

function BlockDeviceIsRemovable(Device: PBlockDevice): Boolean;
begin
  if Device^.Parent <> nil then
    Result := BlockDeviceIsRemovable(Device^.Parent)
  else
    Result := Device^.IsRemovable;
end;

function BlockDeviceIsRemoved(Device: PBlockDevice): Boolean;
begin
  if Device^.IsRemoved then
    Exit(True);
  if Device^.Parent <> nil then
    Result := BlockDeviceIsRemoved(Device^.Parent)
  else
    Result := False;
end;

procedure MarkDiskRemoved(Disk: PBlockDevice);
begin
  Disk^.IsRemoved := True;
end;

procedure UnlistBlockDevices(Disk: PBlockDevice);
var
  Index: Integer;
  Kept: Integer;
begin
  AcquireMutex(DeviceListLock);
  Kept := 0;
  for Index := 0 to DeviceCount - 1 do
    if (Devices[Index] <> Disk) and (Devices[Index]^.Parent <> Disk) then
    begin
      Devices[Kept] := Devices[Index];
      Inc(Kept);
    end
    else
      LedgerGive(DeviceLedgerBlockDevice, PtrUInt(Devices[Index]));
  for Index := Kept to DeviceCount - 1 do
    Devices[Index] := nil;
  DeviceCount := Kept;
  ReleaseMutex(DeviceListLock);
end;

procedure UnlistBlockDevice(Device: PBlockDevice);
var
  Index: Integer;
  Kept: Integer;
begin
  AcquireMutex(DeviceListLock);
  Kept := 0;
  for Index := 0 to DeviceCount - 1 do
    if Devices[Index] <> Device then
    begin
      Devices[Kept] := Devices[Index];
      Inc(Kept);
    end
    else
      LedgerGive(DeviceLedgerBlockDevice, PtrUInt(Device));
  for Index := Kept to DeviceCount - 1 do
    Devices[Index] := nil;
  DeviceCount := Kept;
  ReleaseMutex(DeviceListLock);
end;

function BlockDeviceSizeInBytes(Device: PBlockDevice): QWord;
begin
  Result := Device^.BlockCount * Device^.BlockSize;
end;

function BlockDeviceCount: Integer;
begin
  Result := DeviceCount;
end;

function BlockDeviceAt(Index: Integer): PBlockDevice;
begin
  if (Index < 0) or (Index >= DeviceCount) then
    Exit(nil);
  Result := Devices[Index];
end;

procedure WriteBlockDeviceDescription(Device: PBlockDevice);
begin
  DebugBeginMessage;
  DebugWriteTag('block');
  DebugWrite(@Device^.Name[0]);
  DebugWrite(': ');
  DebugWriteSize(BlockDeviceSizeInBytes(Device));
  DebugWrite(' (');
  DebugWriteDecimal(Device^.BlockCount);
  DebugWrite(' blocks of ');
  DebugWriteDecimal(Device^.BlockSize);
  DebugWrite(' bytes)');
  if Device^.Parent = nil then
  begin
    DebugWrite(' ');
    DebugWrite(@Device^.Model[0]);
  end
  else
  begin
    DebugWrite(' at block ');
    DebugWriteDecimal(Device^.FirstBlockOnParent);
  end;
  DebugWriteLine('');
  DebugEndMessage;
end;

end.
