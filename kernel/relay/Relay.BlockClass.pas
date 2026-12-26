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
  The block device class through the relay (DriverClassBlock,
  docs/architecture/driver-framework-user-mode-u5.md): a user-mode
  driver of a disk (an SD card behind a PCI card reader) becomes a
  whole disk of the block layer (Io.BlockDevice: diskN, its partitions
  and volumes as any disk's).

  The relay keeps BlockEventReads reads of DriverControlBlockEvent
  posted: DriverBlockPublished makes the disk (its block size and count,
  read-only, removable, its model, the medium's identity: a parked disk
  of the same card comes back under its name); DriverBlockMediumGone
  marks it removed (the card taken out) and takes it off the list; a
  new medium is published again.

  The disk's storage device turns the block layer's requests into the
  driver's: reads and writes of whole blocks at byte offsets, cut into
  pieces of at most a pool slot (RelayPoolSlotBytes), up to
  PiecesInFlight at a time, and flushes (DriverControlBlockFlush). The
  caller waits; a piece outstanding when the driver fails is sent again
  to the next instance (Relay.Requests' replay), so a restart only
  delays it. After a removal the pieces fail with ErrorNoDevice and the
  disk is marked removed.

  Once the system runs (DiskArrivalIsEnabled), a disk published goes
  through the steps of any disk found late (Io.DiskArrival): its
  partitions read, it and they in /dev, their volumes mounted; one gone
  has its volumes taken away and leaves /dev. Those steps read and
  write the disk, so they wait for the driver's completions, which the
  relay's worker drains: they run on a thread of the class's own
  (RelayBlock), in the order the disks came and went, never on the
  worker. Before then Io.Startup's batches take the disk.
}
unit Relay.BlockClass;

{$mode objfpc}

interface

uses
  Relay.Types;

function InitializeBlockClass(Relay: PRelay): Boolean;
procedure BlockInstanceRunning(Relay: PRelay);
procedure ServeBlockClass(Relay: PRelay);
procedure WithdrawBlockClass(Relay: PRelay);

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Abi.SystemCalls,
  Memory.KernelHeap,
  Kernel.Events,
  Kernel.Mutex,
  Kernel.LedgerOwners,
  Objects.Manager,
  Io.Manager,
  Io.BlockDevice,
  Io.DiskArrival,
  Processes.Thread,
  Relay.Requests,
  Debug.Output;

const
  BlockEventReads = 2;
  PiecesInFlight = 8;

type
  PBlockRelay = ^TBlockRelay;

  TBlockEventRead = record
    Request: TIoRequest;
    Event: TAbiDriverBlockEvent;
    Owner: PBlockRelay;
    Posted: Boolean;
  end;
  PBlockEventRead = ^TBlockEventRead;

  TBlockPiece = record
    Request: TIoRequest;
    Done: TEvent;
  end;
  PBlockPiece = ^TBlockPiece;

  TBlockRelay = record
    Relay: PRelay;
    Reads: array[0..BlockEventReads - 1] of TBlockEventRead;
    { One transfer at a time through the pieces. }
    TransferLock: TMutex;
    Pieces: array[0..PiecesInFlight - 1] of TBlockPiece;
    Storage: PDeviceObject;
    Disk: PBlockDevice;
    BlockBytes: LongWord;
    BlockCount: QWord;
    Running: Boolean;
    Withdrawn: Boolean;
  end;

var
  StorageDriver: PDriverObject = nil;

{ --- Arrival and removal on the class's thread ------------------------------------ }

const
  AnnouncementSlots = 64;
  AnnouncerPriority = 18;
  AnnouncerStackSize = 256 * 1024;

type
  TAnnouncement = record
    Disk: PBlockDevice;
    Arrival: Boolean;
  end;

var
  Announcements: array[0..AnnouncementSlots - 1] of TAnnouncement;
  AnnouncementFirst: LongInt = 0;
  AnnouncementCount: LongInt = 0;
  AnnouncementLock: TMutex;
  AnnouncementWork: TEvent;
  AnnouncerStarted: Boolean = False;
  AnnouncementsLost: Boolean = False;

procedure RunAnnouncer(Context: Pointer);
var
  Next: TAnnouncement;
  Have: Boolean;
begin
  repeat
    WaitForEvent(AnnouncementWork);
    repeat
      AcquireMutex(AnnouncementLock);
      Have := AnnouncementCount > 0;
      if Have then
      begin
        Next := Announcements[AnnouncementFirst];
        AnnouncementFirst := (AnnouncementFirst + 1) mod AnnouncementSlots;
        Dec(AnnouncementCount);
      end;
      ReleaseMutex(AnnouncementLock);
      if Have then
      begin
        if Next.Arrival then
        begin
          { Gone before its turn: its removal follows. }
          if not Next.Disk^.IsRemoved then
            AnnounceDiskArrival(Next.Disk);
        end
        else
          AnnounceDiskRemoval(Next.Disk);
      end;
    until not Have;
  until False;
end;

procedure StartAnnouncer;
var
  Previous: TLedgerOwner;
begin
  if AnnouncerStarted then
    Exit;
  InitializeMutex(AnnouncementLock);
  InitializeEvent(AnnouncementWork, EventKindSynchronization, False);
  Previous := EnterLedgerOwner(LedgerOwnerKernel);
  AnnouncerStarted := CreateSystemThread(@RunAnnouncer, nil, AnnouncerPriority, 'RelayBlock', False,
    AnnouncerStackSize) <> nil;
  LeaveLedgerOwner(Previous);
end;

{ Queues Disk's arrival or removal; False when it cannot be (the thread
  did not start, or the queue is full), the caller then doing without. }
function Announce(Disk: PBlockDevice; Arrival: Boolean): Boolean;
var
  Lost: Boolean;
begin
  Result := False;
  if not DiskArrivalIsEnabled then
    Exit;
  StartAnnouncer;
  if not AnnouncerStarted then
    Exit;
  Lost := False;
  AcquireMutex(AnnouncementLock);
  if AnnouncementCount < AnnouncementSlots then
  begin
    Announcements[(AnnouncementFirst + AnnouncementCount) mod AnnouncementSlots].Disk := Disk;
    Announcements[(AnnouncementFirst + AnnouncementCount) mod AnnouncementSlots].Arrival := Arrival;
    Inc(AnnouncementCount);
    Result := True;
  end
  else if not AnnouncementsLost then
  begin
    AnnouncementsLost := True;
    Lost := True;
  end;
  ReleaseMutex(AnnouncementLock);
  if Result then
    SignalEvent(AnnouncementWork);
  if Lost then
  begin
    DebugBeginMessage;
    DebugWriteTag('relay');
    DebugWriteLine('block class: too many disks coming and going at once; one left out of /dev');
    DebugEndMessage;
  end;
end;

function PartOf(Relay: PRelay): PBlockRelay;
begin
  Result := PBlockRelay(Relay^.ClassPart);
end;

{ --- Transfers -------------------------------------------------------------------------- }

procedure PieceDone(Request: PIoRequest);
begin
  SignalEvent(PBlockPiece(Request^.CompletionContext)^.Done);
end;

{ Sends Count pieces and waits for them; the first error. }
function RunPieces(Part: PBlockRelay; Count: LongInt): LongInt;
var
  Index: LongInt;
  Status: LongInt;
begin
  Result := ErrorNone;
  for Index := 0 to Count - 1 do
  begin
    Status := SendRelayRequest(Part^.Relay, Part^.Pieces[Index].Request);
    if Status <> StatusPending then
    begin
      Part^.Pieces[Index].Request.Status := Status;
      SignalEvent(Part^.Pieces[Index].Done);
    end;
  end;
  for Index := 0 to Count - 1 do
  begin
    WaitForEvent(Part^.Pieces[Index].Done);
    if (Result = ErrorNone) and (Part^.Pieces[Index].Request.Status <> ErrorNone) then
      Result := Part^.Pieces[Index].Request.Status;
  end;
end;

procedure PreparePiece(Part: PBlockRelay; Index: LongInt; Operation: TIoFunction; Code: QWord; Offset: QWord;
  Buffer: Pointer; Length: LongWord);
var
  Piece: PBlockPiece;
begin
  Piece := @Part^.Pieces[Index];
  FillMemory(@Piece^.Request, SizeOf(TIoRequest), 0);
  InitializeEvent(Piece^.Done, EventKindNotification, False);
  Piece^.Request.Operation := Operation;
  Piece^.Request.Device := Part^.Relay^.ClassDevice;
  Piece^.Request.Offset := Offset;
  Piece^.Request.Buffer := Buffer;
  Piece^.Request.Length := Length;
  Piece^.Request.ControlCode := Code;
  Piece^.Request.Status := StatusPending;
  Piece^.Request.CompletionRoutine := @PieceDone;
  Piece^.Request.CompletionContext := Piece;
end;

function TransferBlocks(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Part: PBlockRelay;
  Done: QWord;
  Piece: LongWord;
  Count: LongInt;
  Slot: QWord;
begin
  Part := PBlockRelay(Device^.Extension);
  if (Part = nil) or Part^.Withdrawn or (Part^.Disk = nil) or Part^.Disk^.IsRemoved then
    Exit(ErrorNoDevice);
  AcquireMutex(Part^.TransferLock);
  if Request.Operation = IoFunctionFlush then
  begin
    PreparePiece(Part, 0, IoFunctionControl, DriverControlBlockFlush, 0, nil, 0);
    Result := RunPieces(Part, 1);
    ReleaseMutex(Part^.TransferLock);
    Exit;
  end;
  if (Request.Length = 0) or (Request.Length mod Part^.BlockBytes <> 0) or
     (Request.Offset mod Part^.BlockBytes <> 0) or
     ((Request.Offset + Request.Length) div Part^.BlockBytes > Part^.BlockCount) then
  begin
    ReleaseMutex(Part^.TransferLock);
    Exit(ErrorInvalidArgument);
  end;
  { Pieces of whole blocks within a pool slot. }
  Slot := (RelayPoolSlotBytes div Part^.BlockBytes) * Part^.BlockBytes;
  Done := 0;
  Result := ErrorNone;
  while (Done < Request.Length) and (Result = ErrorNone) do
  begin
    Count := 0;
    while (Done < Request.Length) and (Count < PiecesInFlight) do
    begin
      Piece := LongWord(Request.Length - Done);
      if Piece > Slot then
        Piece := LongWord(Slot);
      PreparePiece(Part, Count, Request.Operation, 0, Request.Offset + Done, PByte(Request.Buffer) + Done, Piece);
      Inc(Count);
      Inc(Done, Piece);
    end;
    Result := RunPieces(Part, Count);
  end;
  ReleaseMutex(Part^.TransferLock);
  if Result = ErrorNone then
    Request.Information := Int64(Request.Length)
  else if Result <> ErrorNoDevice then
    Result := ErrorIo;
end;

{ --- The disk ------------------------------------------------------------------------- }

procedure DropDisk(Part: PBlockRelay);
begin
  if Part^.Disk = nil then
    Exit;
  MarkDiskRemoved(Part^.Disk);
  if not Announce(Part^.Disk, False) then
    UnlistBlockDevices(Part^.Disk);
  Part^.Disk := nil;
  if Part^.Storage <> nil then
  begin
    Part^.Storage^.Extension := nil;
    DereferenceObject(Part^.Storage);
    Part^.Storage := nil;
  end;
end;

procedure PublishDisk(Part: PBlockRelay; constref Event: TAbiDriverBlockEvent);
var
  Dispatch: TDispatchTable;
  Name: array[0..BlockDeviceNameLength - 1] of Char;
  PreviousOwner: TLedgerOwner;
begin
  if (Event.BlockBytes = 0) or (Event.BlockBytes > RelayPoolSlotBytes) or
     ((RelayPoolSlotBytes mod Event.BlockBytes) <> 0) or (Event.BlockCount = 0) then
    Exit;
  DropDisk(Part);
  PreviousOwner := EnterLedgerOwner(LedgerOwnerKernel);
  if StorageDriver = nil then
  begin
    FillMemory(@Dispatch, SizeOf(Dispatch), 0);
    Dispatch[IoFunctionRead] := @TransferBlocks;
    Dispatch[IoFunctionWrite] := @TransferBlocks;
    Dispatch[IoFunctionFlush] := @TransferBlocks;
    StorageDriver := CreateDriver('relayblock', Dispatch);
  end;
  if StorageDriver <> nil then
    Part^.Storage := CreateDevice(StorageDriver, nil, DeviceKindBlock, 0, 0);
  LeaveLedgerOwner(PreviousOwner);
  if Part^.Storage = nil then
    Exit;
  Part^.BlockBytes := Event.BlockBytes;
  Part^.BlockCount := Event.BlockCount;
  Part^.Storage^.Extension := Part;
  Part^.Storage^.SizeInBytes := Event.BlockCount * Event.BlockBytes;
  if (Event.Flags and DriverBlockRemovable) <> 0 then
    GenerateDiskNameForMedium(@Name[0], Event.MediumIdentity)
  else
    GenerateDiskName(@Name[0]);
  Part^.Disk := CreateBlockDevice(@Name[0]);
  if Part^.Disk = nil then
  begin
    Part^.Storage^.Extension := nil;
    DereferenceObject(Part^.Storage);
    Part^.Storage := nil;
    Exit;
  end;
  Part^.Disk^.MediumIdentity := Event.MediumIdentity;
  CopyText(@Part^.Disk^.Model[0], @Event.Model[0], BlockDeviceModelLength);
  Part^.Disk^.Model[BlockDeviceModelLength - 1] := #0;
  Part^.Disk^.BlockSize := Event.BlockBytes;
  Part^.Disk^.BlockCount := Event.BlockCount;
  Part^.Disk^.WriteProtected := (Event.Flags and DriverBlockReadOnly) <> 0;
  Part^.Disk^.IsRemovable := (Event.Flags and DriverBlockRemovable) <> 0;
  Part^.Disk^.StorageDevice := Part^.Storage;
  RegisterBlockDevice(Part^.Disk);
  WriteBlockDeviceDescription(Part^.Disk);
  Announce(Part^.Disk, True);
end;

{ --- Events ------------------------------------------------------------------------- }

procedure PostRead(Read: PBlockEventRead); forward;

procedure TakeBlockEvent(Request: PIoRequest);
var
  Read: PBlockEventRead;
  Part: PBlockRelay;
begin
  Read := PBlockEventRead(Request^.CompletionContext);
  Part := Read^.Owner;
  Read^.Posted := False;
  if Part^.Withdrawn then
    Exit;
  if (Request^.Status = ErrorNone) and (Read^.Event.Size >= SizeOf(TAbiDriverBlockEvent)) then
  begin
    Read^.Event.Model[DriverBlockModelLength - 1] := #0;
    case Read^.Event.Kind of
      DriverBlockPublished: PublishDisk(Part, Read^.Event);
      DriverBlockMediumGone: DropDisk(Part);
    end;
  end;
  if Request^.Status <> ErrorNoDevice then
    PostRead(Read);
end;

procedure PostRead(Read: PBlockEventRead);
var
  Part: PBlockRelay;
begin
  Part := Read^.Owner;
  if Read^.Posted or Part^.Withdrawn then
    Exit;
  FillMemory(@Read^.Request, SizeOf(TIoRequest), 0);
  FillMemory(@Read^.Event, SizeOf(TAbiDriverBlockEvent), 0);
  Read^.Request.Operation := IoFunctionRead;
  Read^.Request.Device := Part^.Relay^.ClassDevice;
  Read^.Request.Buffer := @Read^.Event;
  Read^.Request.Length := SizeOf(TAbiDriverBlockEvent);
  Read^.Request.ControlCode := DriverControlBlockEvent;
  Read^.Request.Status := StatusPending;
  Read^.Request.CompletionRoutine := @TakeBlockEvent;
  Read^.Request.CompletionContext := Read;
  Read^.Posted := True;
  if SendRelayRequest(Part^.Relay, Read^.Request) <> StatusPending then
    Read^.Posted := False;
end;

function InitializeBlockClass(Relay: PRelay): Boolean;
var
  Part: PBlockRelay;
  Index: LongInt;
begin
  if Relay^.ClassPart = nil then
    Relay^.ClassPart := AllocateZeroedKernelMemory(SizeOf(TBlockRelay))
  else
    FillMemory(Relay^.ClassPart, SizeOf(TBlockRelay), 0);
  Part := PartOf(Relay);
  if Part = nil then
    Exit(False);
  Part^.Relay := Relay;
  InitializeMutex(Part^.TransferLock);
  for Index := 0 to BlockEventReads - 1 do
    Part^.Reads[Index].Owner := Part;
  Result := True;
end;

procedure BlockInstanceRunning(Relay: PRelay);
var
  Part: PBlockRelay;
  Index: LongInt;
begin
  Part := PartOf(Relay);
  if (Part = nil) or Part^.Withdrawn then
    Exit;
  Part^.Running := True;
  for Index := 0 to BlockEventReads - 1 do
    PostRead(@Part^.Reads[Index]);
end;

procedure ServeBlockClass(Relay: PRelay);
begin
end;

procedure WithdrawBlockClass(Relay: PRelay);
var
  Part: PBlockRelay;
begin
  Part := PartOf(Relay);
  if (Part = nil) or Part^.Withdrawn then
    Exit;
  Part^.Withdrawn := True;
  if Part^.Disk <> nil then
  begin
    MarkDiskRemoved(Part^.Disk);
    Announce(Part^.Disk, False);
  end;
  Part^.Disk := nil;
  if Part^.Storage <> nil then
    Part^.Storage^.Extension := nil;
end;

end.
