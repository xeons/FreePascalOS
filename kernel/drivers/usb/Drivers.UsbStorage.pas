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
  USB mass storage devices (class 08h, SCSI command set 06h, Bulk-Only
  Transport 50h): USB sticks and disks.

  The SCSI commands used: INQUIRY (the model), TEST UNIT READY (until
  the device is ready), START STOP UNIT (for a device that says it
  needs it), READ CAPACITY(10) and (16), MODE SENSE(6) (write
  protection), READ and WRITE (10, or 16 past 2^32 blocks) and
  SYNCHRONIZE CACHE(10). They travel by Bulk-Only Transport
  (Drivers.UsbStorageTransport), which also recovers from a device that
  stops answering (reset recovery, then a reset of the device on its
  port), sends a command again after such a recovery or a unit
  attention, reads the sense data of a failed command and writes every
  failure and every command slower than a second to the log.

  Each device becomes a disk of the driver "usb-storage" (logical unit 0
  only), marked removable. Its requests are carried out synchronously by
  the thread that sends them, one at a time, up to UsbMaximumTransfer
  bytes per command. Reads and writes must move all their data; INQUIRY,
  REQUEST SENSE, MODE SENSE and READ CAPACITY may answer short, as long
  as what is needed came.

  Getting ready follows Linux's sd: each refusal of TEST UNIT READY has
  its sense data looked at; a unit attention is asked again at once,
  "becoming ready" waited for (10 s at most, by the clock), "initializing
  command required" answered with START STOP UNIT, no medium taken as no
  disk; a device that does not answer at all even after resets is left
  alone. Each step of bringing a device up that takes longer than a
  second is written to the log with its time, and so is a failed step.

  The capacity the device reports must be usable: a block size that is
  a power of two from 512 to 4096 bytes (so 64 KiB pieces hold whole
  blocks). A device whose READ CAPACITY(10) says FFFFFFFFh is asked
  READ CAPACITY(16), and its blocks past 2^32 are read and written with
  the 16-byte commands. A write protect switch (MODE SENSE's header)
  makes the disk read-only.

  Not done (TODO.md): logical units past 0 (GET MAX LUN is not asked),
  the USB Attached SCSI protocol (UAS sticks are used through their
  Bulk-Only setting 0, as UAS ones all have), and subclasses other than
  SCSI (06h).

  A disk plugged in after startup is announced (Io.DiskArrival), which
  mounts its volumes. When it is unplugged, its requests fail from then
  on and its removal is announced, which takes its volumes away.

  The driver stops (docs/architecture/stop-and-start.md): the disk is
  parked by the block class (its requests wait), the record and device
  object go, and the next start on the same interface node (a rebind of
  the interface, or its controller's restart, which finds the device
  again in its place) takes the disk back by name, with its volumes and
  open files, if it is the same disk (vendor, product and capacity:
  its medium identity).
}
unit Drivers.UsbStorage;

{$mode objfpc}
{$pointermath on}

interface

{ Registers the class driver with the USB core (before the controllers
  start). }
procedure RegisterUsbStorageDriver;

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Abi.SystemCalls,
  Memory.KernelHeap,
  Kernel.LedgerOwners,
  Kernel.Mutex,
  Kernel.Scheduler,
  Kernel.Clock,
  Objects.Manager,
  Io.Manager,
  Io.BlockDevice,
  Io.DiskArrival,
  Drivers.Xhci,
  Drivers.UsbDescriptors,
  Drivers.UsbInterfaces,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.UsbMatching,
  Drivers.UsbStorageStatus,
  Drivers.UsbStorageTransport,
  Io.ScsiDevices,
  Debug.Output;

const
  SubclassScsi = $06;
  ProtocolBulkOnly = $50;

  ServiceActionReadCapacity16 = $10;
  ModePageAll = $3F;

  AscNotReady = $04;
  AscqInitializingCommandRequired = $02;
  AscMediumNotPresent = $3A;

  { How long a device that says it is becoming ready is waited for (it
    holds up the port watcher meanwhile), how often it is asked, and how
    many times in all. }
  ReadyMilliseconds = 10000;
  ReadyPollMilliseconds = 100;
  ReadyAttempts = 120;
  { A step of bringing a device up that takes longer is logged. }
  SlowStepMilliseconds = 1000;

var
  UsbStorageDriver: PDriverObject;

{ A power of two from 512 to 4096: whole blocks fit every piece. }
function UsbBlockSizeIsUsable(BlockSize: LongWord): Boolean;
begin
  Result := (BlockSize >= 512) and (BlockSize <= 4096) and ((BlockSize and (BlockSize - 1)) = 0);
end;

procedure PutBigEndian32(Destination: PByte; Value: LongWord);
begin
  Destination[0] := Byte(Value shr 24);
  Destination[1] := Byte(Value shr 16);
  Destination[2] := Byte(Value shr 8);
  Destination[3] := Byte(Value);
end;

function GetBigEndian32(Source: PByte): LongWord;
begin
  Result := (LongWord(Source[0]) shl 24) or (LongWord(Source[1]) shl 16) or
    (LongWord(Source[2]) shl 8) or Source[3];
end;

{ START STOP UNIT with Start: what a device saying "initializing command
  required" waits for. }
procedure StartUnit(Disk: PUsbDisk);
var
  Command: TScsiCommand;
begin
  ClearCommand(Command);
  Command[0] := ScsiStartStopUnit;
  Command[4] := $01;
  RunScsiCommand(Disk, Command, 6, nil, 0, False);
end;

{ Waits for the device to report itself ready, as Linux's sd does: each
  refusal's sense data (read by the transport) is looked at. A unit
  attention (a fresh or reset device says so once or twice) is asked
  again at once; "not ready, becoming ready" is waited for, up to
  ReadyMilliseconds by the clock; "initializing command required" gets
  START STOP UNIT; no medium (a card reader without a card) ends the
  wait, and so does a device that does not answer even after resets. }
function WaitUntilReady(Disk: PUsbDisk): Boolean;
var
  Command: TScsiCommand;
  Deadline: QWord;
  Attempts: Integer;
  Started: Boolean;
begin
  Deadline := UptimeMilliseconds + ReadyMilliseconds;
  Attempts := 0;
  Started := False;
  while (UptimeMilliseconds < Deadline) and (Attempts < ReadyAttempts) do
  begin
    if Disk^.Usb^.IsGone then
      Exit(False);
    Inc(Attempts);
    ClearCommand(Command);
    Command[0] := ScsiTestUnitReady;
    if RunScsiCommand(Disk, Command, 6, nil, 0, False) then
      Exit(True);
    if Disk^.TransportGaveUp then
      Exit(False);
    if Disk^.SenseKey = SenseKeyUnitAttention then
      Continue;
    if (Disk^.SenseKey = SenseKeyNotReady) and (Disk^.SenseCode = AscMediumNotPresent) then
      Exit(False);
    if (Disk^.SenseKey = SenseKeyNotReady) and (Disk^.SenseCode = AscNotReady) and
       (Disk^.SenseQualifier = AscqInitializingCommandRequired) and not Started then
    begin
      Started := True;
      StartUnit(Disk);
    end;
    SleepMilliseconds(ReadyPollMilliseconds);
  end;
  Result := False;
end;

{ READ CAPACITY(16): the last block in 64 bits, for a disk past 2 TiB
  of 512-byte blocks. }
function ReadCapacity16(Disk: PUsbDisk): Boolean;
var
  Command: TScsiCommand;
  Capacity: array[0..31] of Byte;
begin
  ClearCommand(Command);
  Command[0] := ScsiServiceActionIn16;
  Command[1] := ServiceActionReadCapacity16;
  Command[13] := SizeOf(Capacity);
  Result := RunScsiQuery(Disk, Command, 16, @Capacity[0], SizeOf(Capacity), 12);
  if not Result then
    Exit;
  Disk^.BlockCount := (QWord(GetBigEndian32(@Capacity[0])) shl 32) or GetBigEndian32(@Capacity[4]);
  Result := Disk^.BlockCount < High(QWord);
  if Result then
    Inc(Disk^.BlockCount);
  Disk^.BlockSize := GetBigEndian32(@Capacity[8]);
end;

function ReadCapacity(Disk: PUsbDisk): Boolean;
var
  Command: TScsiCommand;
  Capacity: array[0..7] of Byte;
begin
  ClearCommand(Command);
  Command[0] := ScsiReadCapacity10;
  Result := RunScsiQuery(Disk, Command, 10, @Capacity[0], SizeOf(Capacity), SizeOf(Capacity));
  if not Result then
    Exit;
  Disk^.BlockCount := GetBigEndian32(@Capacity[0]);
  Disk^.BlockSize := GetBigEndian32(@Capacity[4]);
  if Disk^.BlockCount = $FFFFFFFF then
  begin
    { More than READ CAPACITY(10) can say: READ CAPACITY(16) says it,
      and READ(16)/WRITE(16) reach it. A device that refuses it is used
      as far as 32 bits reach. }
    if not ReadCapacity16(Disk) then
    begin
      Disk^.BlockCount := $FFFFFFFF;
      Disk^.BlockSize := GetBigEndian32(@Capacity[4]);
    end;
  end
  else
    Inc(Disk^.BlockCount);
  Result := UsbBlockSizeIsUsable(Disk^.BlockSize) and (Disk^.BlockCount > 0);
end;

{ MODE SENSE(6) for every page (the header is all that is used): its
  write protect bit. A device that refuses it is taken as writable,
  as Linux does. 192 bytes asked, as Linux asks USB devices (some
  break on other lengths). }
function ReadWriteProtect(Disk: PUsbDisk): Boolean;
var
  Command: TScsiCommand;
  Header: array[0..191] of Byte;
begin
  ClearCommand(Command);
  Command[0] := ScsiModeSense6;
  Command[2] := ModePageAll;
  Command[4] := SizeOf(Header);
  Result := RunScsiQuery(Disk, Command, 6, @Header[0], SizeOf(Header), 4) and ((Header[2] and $80) <> 0);
end;

{ Appends the Count characters at Source, without trailing spaces, to
  Model (Length characters so far). }
procedure AppendTrimmed(Model: PChar; var Length: Integer; Capacity: Integer; Source: PByte; Count: Integer);
var
  Index: Integer;
begin
  while (Count > 0) and (Source[Count - 1] = Ord(' ')) do
    Dec(Count);
  for Index := 0 to Count - 1 do
    if Length < Capacity - 1 then
    begin
      Model[Length] := Char(Source[Index]);
      Inc(Length);
    end;
end;

{ The device node of Disk's interface (nil before the bus made it). }
function InterfaceNodeOf(Disk: PUsbDisk): PDeviceNode;
var
  Index: Integer;
begin
  Result := nil;
  for Index := 0 to Disk^.Usb^.Interfaces.InterfaceCount - 1 do
    if (Index < MaximumUsbInterfaces) and (Disk^.Usb^.Interfaces.Interfaces[Index].Number = Disk^.InterfaceNumber) then
      Exit(Disk^.Usb^.InterfaceNodes[Index]);
end;

procedure ReadModel(Disk: PUsbDisk; Model: PChar; Capacity: Integer);
var
  Command: TScsiCommand;
  Inquiry: array[0..35] of Byte;
  Length: Integer;
begin
  CopyText(Model, 'USB mass storage', Capacity);
  ClearCommand(Command);
  Command[0] := ScsiInquiry;
  Command[4] := SizeOf(Inquiry);
  if not RunScsiQuery(Disk, Command, 6, @Inquiry[0], SizeOf(Inquiry), SizeOf(Inquiry)) then
    Exit;
  { The SCSI class's logical unit: a host per device, as usb-storage
    makes one (target 0, lun 0), under the interface's node. }
  if Disk^.Scsi = nil then
    Disk^.Scsi := RegisterScsiDevice(InterfaceNodeOf(Disk),
      AllocateScsiHostFor(InterfaceNodeOf(Disk), Disk^.InterfaceNumber), 0, 0, 0, @Inquiry[0],
      SizeOf(Inquiry), 'usb-storage');
  { Vendor (8 bytes) and product (16 bytes), each padded with spaces. }
  Length := 0;
  AppendTrimmed(Model, Length, Capacity, @Inquiry[8], 8);
  if (Length > 0) and (Length < Capacity - 1) then
  begin
    Model[Length] := ' ';
    Inc(Length);
  end;
  AppendTrimmed(Model, Length, Capacity, @Inquiry[16], 16);
  Model[Length] := #0;
end;

{ --- Requests -------------------------------------------------------------------- }

function TransferPiece(Disk: PUsbDisk; IsWrite: Boolean; FirstBlock: QWord; Buffer: PByte;
  ByteCount: LongWord): Boolean;
var
  Command: TScsiCommand;
  Blocks: LongWord;
begin
  ClearCommand(Command);
  Blocks := ByteCount div Disk^.BlockSize;
  if FirstBlock + Blocks > $FFFFFFFF then
  begin
    { Past what READ(10) addresses: READ(16) and WRITE(16). }
    if IsWrite then
      Command[0] := ScsiWrite16
    else
      Command[0] := ScsiRead16;
    PutBigEndian32(@Command[2], LongWord(FirstBlock shr 32));
    PutBigEndian32(@Command[6], LongWord(FirstBlock));
    PutBigEndian32(@Command[10], Blocks);
    Exit(RunScsiCommand(Disk, Command, 16, Buffer, ByteCount, not IsWrite));
  end;
  if IsWrite then
    Command[0] := ScsiWrite10
  else
    Command[0] := ScsiRead10;
  PutBigEndian32(@Command[2], LongWord(FirstBlock));
  Command[7] := Byte(Blocks shr 8);
  Command[8] := Byte(Blocks);
  Result := RunScsiCommand(Disk, Command, 10, Buffer, ByteCount, not IsWrite);
end;

function TransferUsbStorage(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Disk: PUsbDisk;
  Done: QWord;
  Piece: QWord;
  Command: TScsiCommand;
begin
  Disk := PUsbDisk(Device^.Extension);
  { The driver stopped and let go of the device (the block class holds
    requests meanwhile). }
  if Disk = nil then
    Exit(ErrorNoDevice);
  AcquireMutex(Disk^.Lock);
  Result := ErrorNone;
  if Disk^.IsGone or Disk^.IsGivenUp then
    Result := ErrorIo
  else if Request.Operation = IoFunctionFlush then
  begin
    ClearCommand(Command);
    Command[0] := ScsiSynchronizeCache10;
    if not RunScsiCommand(Disk, Command, 10, nil, 0, False) then
      Result := ErrorIo;
  end
  else if (Request.Length = 0) or (Request.Length mod Disk^.BlockSize <> 0) or
          (Request.Offset mod Disk^.BlockSize <> 0) or
          ((Request.Offset + Request.Length) div Disk^.BlockSize > Disk^.BlockCount) then
    Result := ErrorInvalidArgument
  else
  begin
    Done := 0;
    while Done < Request.Length do
    begin
      Piece := Request.Length - Done;
      if Piece > UsbMaximumTransfer then
        Piece := UsbMaximumTransfer;
      if not TransferPiece(Disk, Request.Operation = IoFunctionWrite,
        (Request.Offset + Done) div Disk^.BlockSize, PByte(Request.Buffer) + Done, LongWord(Piece)) then
      begin
        Result := ErrorIo;
        Break;
      end;
      Done := Done + Piece;
    end;
    Request.Information := Int64(Done);
  end;
  ReleaseMutex(Disk^.Lock);
end;

procedure CreateUsbStorageDriver;
var
  Dispatch: TDispatchTable;
begin
  if UsbStorageDriver <> nil then
    Exit;
  FillMemory(@Dispatch, SizeOf(Dispatch), 0);
  Dispatch[IoFunctionRead] := @TransferUsbStorage;
  Dispatch[IoFunctionWrite] := @TransferUsbStorage;
  Dispatch[IoFunctionFlush] := @TransferUsbStorage;
  UsbStorageDriver := CreateDriver('usb-storage', Dispatch);
end;

{ --- Finding the interface --------------------------------------------------------- }

{ True if the interface is Bulk-Only SCSI with its two bulk endpoints. }
function FindStorageEndpoints(UsbInterface: PUsbInterfaceInfo; out BulkIn, BulkOut: TUsbEndpointInfo): Boolean;
begin
  Result := (UsbInterface^.InterfaceClass = UsbClassMassStorage) and (UsbInterface^.Subclass = SubclassScsi) and
    (UsbInterface^.Protocol = ProtocolBulkOnly) and
    FindUsbEndpoint(UsbInterface^, UsbTransferBulk, True, BulkIn) and
    FindUsbEndpoint(UsbInterface^, UsbTransferBulk, False, BulkOut);
end;

{ After waking from suspend to RAM: the disk was reset, and answers its
  first command with "unit attention"; it is asked until it is ready
  (the sense read clears that). }
procedure ResumeStorage(Usb: PUsbDevice; Context: Pointer);
begin
  WaitUntilReady(PUsbDisk(Context));
end;

{ The disk was unplugged. Taking its lock waits for the request running
  (which fails, its transfers do); every later one fails at once. }
procedure RemoveStorage(Usb: PUsbDevice; Context: Pointer);
var
  Disk: PUsbDisk;
  Scsi: Pointer;
begin
  Disk := PUsbDisk(Context);
  { Commands run under the lock: after it none uses the SCSI device,
    which goes with the hardware (as usb-storage's disconnect removes
    its SCSI host), not with the record a volume may still hold. }
  AcquireMutex(Disk^.Lock);
  Disk^.IsGone := True;
  Scsi := Disk^.Scsi;
  Disk^.Scsi := nil;
  ReleaseMutex(Disk^.Lock);
  UnregisterScsiDevice(PScsiDevice(Scsi));
  if Disk^.BlockDevice <> nil then
    AnnounceDiskRemoval(Disk^.BlockDevice);
  { The record stays with the disk's device object (its extension: a
    volume or cache may still send it a request, which fails), the
    kernel's from now on. }
  SetKernelMemoryOwner(Disk, LedgerOwnerKernel);
end;

{ A step of bringing a device up is about to begin: the clock now. }
function BeginStep: QWord;
begin
  Result := UptimeMilliseconds;
end;

{ A step ended (Succeeded or not): written to the log if it failed or
  took longer than SlowStepMilliseconds. }
procedure EndStep(Usb: PUsbDevice; Step: PChar; Started: QWord; Succeeded: Boolean);
var
  Elapsed: QWord;
begin
  Elapsed := UptimeMilliseconds - Started;
  if Succeeded and (Elapsed <= SlowStepMilliseconds) then
    Exit;
  DebugBeginMessage;
  DebugWriteTag('usb');
  WriteUsbDeviceLocation(Usb);
  DebugWrite(': mass storage: ');
  DebugWrite(Step);
  if Succeeded then
    DebugWrite(' took ')
  else
    DebugWrite(' failed after ');
  DebugWriteDecimal(Elapsed);
  DebugWriteLine(' ms');
  DebugEndMessage;
end;

{ Opens the bulk endpoints, waits until the device is ready and reads
  its capacity, each step logged if slow or failed. }
function BringUpDisk(Disk: PUsbDisk; const BulkIn, BulkOut: TUsbEndpointInfo): Boolean;
var
  Started: QWord;
begin
  Started := BeginStep;
  Result := UsbOpenBulkEndpoints(Disk^.Usb, Disk^.BulkIn, Disk^.BulkOut, BulkIn.MaximumPacket,
    BulkOut.MaximumPacket);
  EndStep(Disk^.Usb, 'opening its bulk endpoints', Started, Result);
  if not Result then
    Exit;
  Started := BeginStep;
  Result := WaitUntilReady(Disk);
  EndStep(Disk^.Usb, 'waiting until it is ready (TEST UNIT READY)', Started, Result);
  if not Result then
    Exit;
  Started := BeginStep;
  Result := ReadCapacity(Disk);
  EndStep(Disk^.Usb, 'reading its capacity', Started, Result);
end;

{ What tells this disk from another in its place: its vendor and
  product, and its capacity. }
function DiskIdentity(Disk: PUsbDisk): QWord;
var
  VendorId: Word;
  ProductId: Word;
begin
  VendorId := Disk^.Usb^.DeviceDescriptor[8] or (Word(Disk^.Usb^.DeviceDescriptor[9]) shl 8);
  ProductId := Disk^.Usb^.DeviceDescriptor[10] or (Word(Disk^.Usb^.DeviceDescriptor[11]) shl 8);
  Result := (QWord(VendorId) shl 48) or (QWord(ProductId) shl 32) or (Disk^.BlockCount and $FFFFFFFF);
  if Disk^.BlockSize > 512 then
    Result := Result xor (QWord(Disk^.BlockSize) shl 20);
end;

function ProbeUsbStorage(Usb: PUsbDevice; UsbInterface: PUsbInterfaceInfo): Boolean;
var
  Disk: PUsbDisk;
  BulkIn: TUsbEndpointInfo;
  BulkOut: TUsbEndpointInfo;
  BlockDevice: PBlockDevice;
  Name: array[0..BlockDeviceNameLength - 1] of Char;
  Started: QWord;
  ProbeStarted: QWord;
begin
  Result := False;
  if not FindStorageEndpoints(UsbInterface, BulkIn, BulkOut) then
    Exit;
  Disk := PUsbDisk(AllocateZeroedKernelMemory(SizeOf(TUsbDisk)));
  if Disk = nil then
    Exit;
  ProbeStarted := BeginStep;
  Disk^.Usb := Usb;
  Disk^.InterfaceNumber := UsbInterface^.Number;
  Disk^.BulkIn := BulkIn.Address;
  Disk^.BulkOut := BulkOut.Address;
  Result := True;
  InitializeMutex(Disk^.Lock);
  if not BringUpDisk(Disk, BulkIn, BulkOut) then
  begin
    DebugBeginMessage;
    DebugWriteTag('usb');
    WriteUsbDeviceLocation(Usb);
    DebugWriteLine(': mass storage device not ready, left alone');
    DebugEndMessage;
    { Nothing else knows the record (no device, no handlers yet). }
    FreeKernelMemory(Disk);
    Exit;
  end;
  CreateUsbStorageDriver;
  Disk^.Device := CreateDevice(UsbStorageDriver, nil, DeviceKindBlock, 0, 0);
  if Disk^.Device = nil then
    Exit;
  Disk^.Device^.Extension := Disk;
  Disk^.Device^.SizeInBytes := Disk^.BlockCount * Disk^.BlockSize;
  GenerateDiskNameForMedium(@Name[0], DiskIdentity(Disk));
  BlockDevice := CreateBlockDevice(@Name[0]);
  if BlockDevice = nil then
    Exit;
  Started := BeginStep;
  ReadModel(Disk, @BlockDevice^.Model[0], BlockDeviceModelLength);
  EndStep(Usb, 'reading its model (INQUIRY)', Started, True);
  BlockDevice^.BlockSize := Disk^.BlockSize;
  BlockDevice^.BlockCount := Disk^.BlockCount;
  BlockDevice^.StorageDevice := Disk^.Device;
  BlockDevice^.IsRemovable := True;
  BlockDevice^.MediumIdentity := DiskIdentity(Disk);
  Started := BeginStep;
  BlockDevice^.WriteProtected := ReadWriteProtect(Disk);
  EndStep(Usb, 'reading its write protection (MODE SENSE)', Started, True);
  Disk^.BlockDevice := BlockDevice;
  RegisterBlockDevice(BlockDevice);
  WriteBlockDeviceDescription(BlockDevice);
  UsbAddResumeHandler(Usb, @ResumeStorage, Disk);
  UsbAddRemovalHandler(Usb, @RemoveStorage, Disk);
  UsbSetInterfaceContext(Usb, Disk);
  EndStep(Usb, 'bringing it up', ProbeStarted, True);
  if DiskArrivalIsEnabled then
  begin
    Started := BeginStep;
    AnnounceDiskArrival(BlockDevice);
    EndStep(Usb, 'reading its partitions and mounting its volumes', Started, True);
  end;
end;

{ The driver stops: its requests ended (the block class waited for
  them, and holds new ones at the disk's gate); one that comes anyway
  fails. }
function StopStorage(Usb: PUsbDevice; UsbInterface: PUsbInterfaceInfo; Context: Pointer;
  Reason: TDeviceStopReason): Boolean;
var
  Disk: PUsbDisk;
begin
  Disk := PUsbDisk(Context);
  AcquireMutex(Disk^.Lock);
  Disk^.IsGone := True;
  ReleaseMutex(Disk^.Lock);
  Result := True;
end;

{ The device object and the record go; the disk (the block class's)
  stays parked for the next start. }
procedure FreeStorage(Usb: PUsbDevice; Context: Pointer);
var
  Disk: PUsbDisk;
begin
  Disk := PUsbDisk(Context);
  UnregisterScsiDevice(PScsiDevice(Disk^.Scsi));
  Disk^.Scsi := nil;
  if Disk^.Device <> nil then
  begin
    Disk^.Device^.Extension := nil;
    DereferenceObject(Disk^.Device);
  end;
  FreeKernelMemory(Disk);
end;

var
  StorageMatches: array[0..1] of TDeviceMatch;
  StorageDriver: TDriverDescription;

{ Linux's usb-storage entry for SCSI over bulk-only transport
  (USUAL_DEV(USB_SC_SCSI, USB_PR_BULK)); the other subclasses and
  transports, and unusual_devs.h, are not driven. }
procedure RegisterUsbStorageDriver;
begin
  InitializeUsbStorageTransport;
  StorageMatches[0] := UsbInterfaceClassMatch(UsbClassMassStorage, SubclassScsi, ProtocolBulkOnly, nil);
  StorageMatches[1] := EndOfMatches;
  RegisterUsbInterfaceDriver(StorageDriver, 'usb-storage', @StorageMatches[0], @ProbeUsbStorage);
  { usb_storage_driver's supports_autosuspend: its transfers hold the
    device (Drivers.Xhci), so it suspends between them once allowed. }
  StorageDriver.Flags := StorageDriver.Flags or DriverFlagUsbSupportsAutosuspend;
  SetUsbInterfaceDriverStop(StorageDriver, @StopStorage, @FreeStorage);
end;

end.
