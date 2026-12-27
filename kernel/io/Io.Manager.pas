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
  The I/O manager: drivers, devices and requests.

  A driver is an object with a name and a dispatch table: one routine per
  kind of request (open, close, read, write, control). A driver creates
  device objects, each with a name, an owner and permission bits like a
  file, a kind (character or block) and an extension: memory the driver
  uses for that device's own state. Programs see every named device
  under /dev (Processes.FileCalls); a device created without a name is
  only reachable from inside the kernel, like the disk controller ports
  below the disk devices.

  Every operation is described by a request (TIoRequest) handed to the
  device's driver through CallDriver. Buffers in requests are always
  kernel memory. A dispatch routine either

    * finishes the request and returns its status (ErrorNone or an Abi
      error code), having filled in Information (bytes moved, or the
      result of a control request), or
    * returns StatusPending, keeps the request, and finishes it later -
      usually from a deferred call after its device interrupted - by
      calling CompleteRequest.

  Either way the request completes exactly once: CallDriver completes a
  request whose dispatch routine returned anything but StatusPending.
  Completing runs the request's completion routine, if it has one, or
  signals its completion event. CallDriverAndWait does the usual thing:
  it sends a request and waits until it completes.

  Devices can be layered: a filter device attached on top of another
  (AttachDevice) sees every request sent to that device first. Requests
  sent to any device of such a stack start at its top. The filter
  handles a request itself or passes it on to the device below with
  ForwardRequest, optionally with a completion routine of its own; a
  filter without a routine for some kind of request passes it on
  unchanged. When the request completes, the routines of the layers run
  innermost first, then the sender's completion. Devices are attached
  while drivers start, before requests flow, and never detached.

  A driver that holds requests until something happens (input arriving)
  keeps them in a request queue (TRequestQueue). Requests waiting there
  can be cancelled: CancelRequest takes a queued request out of its queue
  and completes it with ErrorInterrupted. That is how a program blocked
  reading a device is ended or stopped.

  Dispatch routines are called at PassiveLevel, except that read
  routines of input devices (Io.InputDevice) may also be called at
  DispatchLevel, from completion routines. Completion routines run at
  whatever level the request completed at, up to DispatchLevel, so they
  may only take spin locks and queue deferred calls.

  Every named device is also \Device\<name> in the object namespace
  (Objects.Namespace), with the owner and mode it was created with.

  A device whose hardware went away (an unplugged disk) leaves /dev
  (and \Device) with UnlistDevice; the object stays, since open handles and device
  stacks may still name it, and its driver fails requests from then on.
}
unit Io.Manager;

{$mode objfpc}
{$pointermath on}

interface

uses
  Runtime.LinkedList,
  Objects.Manager,
  Kernel.Events;

const
  DeviceNameLength = 32;
  MaximumDevices = 128;
  { Filters a request may pass through with completion routines. }
  MaximumRequestLayers = 4;

  { Returned by a dispatch routine that will complete the request later.
    Never seen outside the kernel; Abi error codes are all positive. }
  StatusPending = -1;

type
  { IoFunctionFlush: block devices write what their volatile cache holds
    to the medium (no buffer, Length 0); devices without such a cache
    need not handle it. }
  TIoFunction = (IoFunctionOpen, IoFunctionClose, IoFunctionRead, IoFunctionWrite,
    IoFunctionControl, IoFunctionFlush,
    { Which memory of the device a program may map: Offset and Length
      (page aligned) in, MapPhysical and MapWriteCombining out - or
      MapPages, for memory made of pages that are not contiguous. }
    IoFunctionMap,
    { Block devices: the Length bytes at Offset (whole blocks) hold
      nothing worth keeping (TRIM, deallocate, unmap); they may read
      back as anything afterwards. No buffer. Only sent to disks that
      said they take it (TBlockDevice.SupportsDiscard). }
    IoFunctionDiscard);

  TDeviceKind = (DeviceKindCharacter, DeviceKindBlock);

  PDriverObject = ^TDriverObject;
  PDeviceObject = ^TDeviceObject;
  PDeviceFile = ^TDeviceFile;
  PIoRequest = ^TIoRequest;

  { Runs once when Request completes; see the unit comment for where. }
  TCompletionRoutine = procedure(Request: PIoRequest);
  { A filter's routine for a request it passed down; it may look at and
    change the status, Information and the data. }
  TLayerCompletionRoutine = procedure(Request: PIoRequest; Context: Pointer);

  TRequestLayer = record
    Routine: TLayerCompletionRoutine;
    Context: Pointer;
  end;

  TIoRequest = record
    Operation: TIoFunction;
    Device: PDeviceObject;
    OpenFile: PDeviceFile;
    { Read and write: kernel memory, Length bytes, starting at Offset in
      the device (block devices). }
    Buffer: Pointer;
    Length: QWord;
    Offset: QWord;
    { Open: the Abi open flags. }
    OpenFlags: LongWord;
    ControlCode: QWord;
    ControlArgument: QWord;
    { Set by the driver: bytes moved, or the result of a control request. }
    Information: Int64;
    { Map: set by the driver: the physical memory, contiguous; or, for
      ordinary pages, MapPages: the addresses of the Length div page size
      pages (an array the driver keeps valid until the request is done),
      each of which the mapping references. Physical memory is mapped
      write-combined with MapWriteCombining, else uncached; pages
      write-back, or write-combined or uncached as these say. }
    MapPhysical: QWord;
    MapWriteCombining: Boolean;
    MapUncached: Boolean;
    MapPages: Pointer;

    { Set when the request completes: ErrorNone or an Abi error code. }
    Status: LongInt;
    { Whoever sends the request sets one of these (or neither). }
    CompletionRoutine: TCompletionRoutine;
    CompletionContext: Pointer;
    CompletionEvent: PEvent;

    { The completion routines of the filters it passed through. }
    Layers: array[0..MaximumRequestLayers - 1] of TRequestLayer;
    LayerCount: LongWord;

    { Owned by the request queue the request waits in. }
    QueueLink: TListEntry;
    IsQueued: Boolean;
    CancelRequested: Boolean;
    { Set by a driver that holds the request somewhere other than a
      request queue (the device relay: in a driver host's ring): run by
      CancelRequest for a request that is not queued, at the canceller's
      level (at most DispatchLevel). It must not complete the request
      itself unless it can be sure nobody else does. }
    CancelRoutine: TCompletionRoutine;
    { When a request queue gave it to the driver (ClockNanoseconds), for
      the node's latency counts (Io.DeviceCounters); 0 when not. }
    CountedSince: QWord;
  end;

  { Requests a driver holds until it can finish them. }
  TRequestQueue = record
    Requests: TListEntry;
  end;

  { Returns ErrorNone, an Abi error code or StatusPending. }
  TDispatchRoutine = function(Device: PDeviceObject; var Request: TIoRequest): LongInt;
  TDispatchTable = array[TIoFunction] of TDispatchRoutine;

  TDriverObject = record
    Name: array[0..DeviceNameLength - 1] of Char;
    { A missing open or close routine means "nothing to do"; any other
      missing routine makes that request unsupported. }
    Dispatch: TDispatchTable;
    { In the list of driver objects not yet deleted (DeleteDriver). }
    Link: TListEntry;
  end;

  { The module (its slot + 1) an address is in; 0 for the kernel's. }
  TRoutineModuleQuery = function(Address: QWord): LongInt;

  TDeviceObject = record
    { Empty for a device that is not listed under /dev. }
    Name: array[0..DeviceNameLength - 1] of Char;
    Driver: PDriverObject;
    Kind: TDeviceKind;
    { What a program is told a handle to this device is (Abi
      HandleKind*): the console and the null device keep their own kinds,
      everything else is HandleKindDevice. }
    ReportedHandleKind: LongInt;
    OwnerId: LongWord;
    GroupId: LongWord;
    { Permission bits, as for a file. }
    Mode: LongWord;
    { Block devices: their size. }
    SizeInBytes: QWord;
    { A character device read and written at an offset (pread, pwrite
      and seeking, as a block device; a read-only memory's contents,
      Linux's nvmem file): its requests carry the position. }
    Seekable: Boolean;
    { Only one open at a time (the input devices, which the console
      holds open). }
    IsExclusive: Boolean;
    OpenCount: LongWord;
    { A device node (ledger owner) the class holds up while this device
      is open (runtime power; 0: none): an input device's. }
    PowerOwnerNode: LongWord;
    { The device stack: the filter attached directly on top, and (for a
      filter) the device it was attached to. }
    AttachedAbove: PDeviceObject;
    LowerDevice: PDeviceObject;
    { The driver's state for this device. }
    Extension: Pointer;
    { A notification event the driver keeps signaled while a read would
      not wait, for programs waiting on several handles; nil if the
      device offers none. }
    ReadyEvent: Pointer;
    { The same for writing: waited on for a handle opened only for
      writing. }
    WritableEvent: Pointer;
    { For a terminal (the console, a pseudo-terminal's either side): its
      line discipline (a PLineDiscipline, Io.LineDiscipline); nil for
      other devices. }
    Terminal: Pointer;
    { A device that opens as another (/dev/ptmx: the master side of a
      new pseudo-terminal): when set, Io.DeviceFiles.OpenDevice gives
      what this returns (Device: this PDeviceObject; OpenFile: a
      PDeviceFile with one reference) instead of opening this device. }
    OpenInstead: function(Device: Pointer; Flags: LongWord; out OpenFile: Pointer): LongInt;
  end;

  TDeviceFile = record
    Device: PDeviceObject;
    { Where the next read or write of a block device starts. }
    Position: QWord;
    OpenFlags: LongWord;
    { The driver's state for this open. }
    Context: Pointer;
    { A notification event the driver keeps signaled while a read of
      this open would not wait, for a device whose opens each have
      their own input (a graphics node's events); nil: the device's
      ReadyEvent. }
    ReadyEvent: Pointer;
    { The same for writing (an open with a queue of its own, /dev/meiN);
      nil: the device's WritableEvent. }
    WritableEvent: Pointer;
    { The /dev directory itself: Device is nil and ReadDirectoryIndex is
      the next device to list. }
    IsDirectory: Boolean;
    ReadDirectoryIndex: LongWord;
  end;

procedure InitializeIoManager;

function CreateDriver(Name: PChar; const Dispatch: TDispatchTable): PDriverObject;
{ A driver object's unregistration, as a module's exit undoes what its
  init registered: its routines are cleared (a device that outlives it,
  held open by a handle, fails what it is sent as unsupported, and
  opens and closes do nothing, instead of calling into a module that is
  gone) and it leaves the list; it is freed once its last device goes
  (each device holds a reference on its driver). Passive level. }
procedure DeleteDriver(Driver: PDriverObject);
{ Deletes every driver object whose routines are all Module's (Query
  says where an address is): for the device manager when the last of a
  module's drivers is unregistered (its module goes), so that no driver
  object left in the kernel's heap still names its routines. The count
  deleted. }
function DeleteModuleDriverObjects(Module: LongInt; Query: TRoutineModuleQuery): LongInt;
{ Creates a device of Driver with ExtensionSize zeroed bytes of extension,
  owned by root. A nil Name makes a device that is not listed under /dev.
  Returns nil if the name is taken or memory is short. }
function CreateDevice(Driver: PDriverObject; Name: PChar; Kind: TDeviceKind; Mode: LongWord;
  ExtensionSize: QWord): PDeviceObject;

{ Takes a named device off the list (out of /dev). }
procedure UnlistDevice(Device: PDeviceObject);
{ A listed device takes the name NewName in /dev and \Device (its
  handles stay open). False if the name is taken. }
function RenameDevice(Device: PDeviceObject; NewName: PChar): Boolean;

{ Named devices only. }
function FindDevice(Name: PChar): PDeviceObject;
function DeviceCount: Integer;
{ nil past the end. }
function DeviceAt(Index: Integer): PDeviceObject;

{ Attaches Filter on top of Target's device stack and returns the device
  it now sits on, which it forwards requests to (also in its
  LowerDevice). }
function AttachDevice(Filter, Target: PDeviceObject): PDeviceObject;
{ Takes Filter out of the stack it is in (the devices above and below
  it joined): for a filter moved to a disk's new device after its
  driver restarted (docs/architecture/stop-and-start.md). }
procedure DetachDevice(Filter: PDeviceObject);
{ The device at the top of Device's stack. }
function TopOfStack(Device: PDeviceObject): PDeviceObject;

{ Sends Request to the top of Device's stack. Returns the request's
  status, or StatusPending if it completes later. The completion routine
  or event must be set beforehand. }
function CallDriver(Device: PDeviceObject; var Request: TIoRequest): LongInt;
{ For filters, from a dispatch routine: passes Request to Lower, with
  Routine (if not nil) to run when it completes, and returns what the
  lower driver returned - which the filter returns in turn. }
function ForwardRequest(Lower: PDeviceObject; var Request: TIoRequest;
  Routine: TLayerCompletionRoutine; Context: Pointer): LongInt;
{ Sends Request and waits until it completes; returns its status. An
  alertable wait that is alerted cancels the request (if it is still
  queued) and then waits for it to complete. }
function CallDriverAndWait(Device: PDeviceObject; var Request: TIoRequest;
  Alertable: Boolean): LongInt;
{ For drivers: finishes a request they returned StatusPending for. A
  thread waiting for it gets the BoostIoCompletion priority boost. }
procedure CompleteRequest(var Request: TIoRequest; Status: LongInt);
{ The same with another boost (Kernel.PriorityBoosts): input drivers
  give BoostInput. }
procedure CompleteRequestWithBoost(var Request: TIoRequest; Status: LongInt; Boost: LongWord);

procedure InitializeRequestQueue(out Queue: TRequestQueue);
{ Adds Request at the end of Queue. Returns False, and leaves it out, if
  the request was already cancelled; the driver then fails it with
  ErrorInterrupted. }
function QueueRequest(var Queue: TRequestQueue; var Request: TIoRequest): Boolean;
{ Takes the oldest request out of Queue; nil if it is empty. }
function TakeQueuedRequest(var Queue: TRequestQueue): PIoRequest;
{ Puts a request just taken back at the front of Queue (as for
  QueueRequest, False if it was cancelled meanwhile). }
function QueueRequestAtFront(var Queue: TRequestQueue; var Request: TIoRequest): Boolean;
function RequestQueueIsEmpty(var Queue: TRequestQueue): Boolean;
{ Completes Request with ErrorInterrupted if it is waiting in a queue;
  otherwise marks it, so that queueing it later fails, and runs its
  CancelRoutine if the driver set one. }
procedure CancelRequest(var Request: TIoRequest);

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Abi.SystemCalls,
  Objects.Namespace,
  Memory.KernelHeap,
  Kernel.Threads,
  Kernel.Scheduler,
  Kernel.PriorityBoosts,
  Kernel.PriorityLevel,
  Kernel.SpinLock,
  Kernel.LedgerOwners,
  Kernel.Panic,
  Io.ResourceLedger;

var
  DriverObjectType: TObjectType;
  DeviceObjectType: TObjectType;
  { The driver objects not deleted yet (under RegistryLock). }
  DriverObjects: TListEntry;
  RegistryLock: TSpinLock;
  Devices: array[0..MaximumDevices - 1] of PDeviceObject;
  DeviceTotal: Integer = 0;
  { Guards every request queue, so that cancelling needs no knowledge
    of which queue a request is in. }
  QueueLock: TSpinLock;

{ A device's last reference: the reference it held on its driver goes
  (the driver object of a module that went is freed with its last
  device). }
procedure DeleteDeviceObject(ObjectBody: Pointer);
var
  Driver: PDriverObject;
begin
  Driver := PDeviceObject(ObjectBody)^.Driver;
  PDeviceObject(ObjectBody)^.Driver := nil;
  if Driver <> nil then
    DereferenceObject(Driver);
end;

procedure InitializeIoManager;
begin
  InitializeSpinLock(RegistryLock);
  InitializeSpinLock(QueueLock);
  InitializeListHead(DriverObjects);
  RegisterObjectType(DriverObjectType, 'Driver', SizeOf(TDriverObject), nil);
  RegisterObjectType(DeviceObjectType, 'Device', SizeOf(TDeviceObject), @DeleteDeviceObject);
end;

{ --- Drivers and devices ------------------------------------------------ }

function CreateDriver(Name: PChar; const Dispatch: TDispatchTable): PDriverObject;
var
  PreviousOwner: TLedgerOwner;
  PreviousLevel: TPriorityLevel;
begin
  { A driver object is the kernel's, whichever node made it first; it
    goes with its module (DeleteModuleDriverObjects) or DeleteDriver. }
  PreviousOwner := EnterLedgerOwner(LedgerOwnerKernel);
  Result := PDriverObject(CreateObject(DriverObjectType, nil));
  LeaveLedgerOwner(PreviousOwner);
  if Result = nil then
    KernelPanic('could not create a driver object');
  CopyText(@Result^.Name[0], Name, DeviceNameLength);
  Result^.Dispatch := Dispatch;
  PreviousLevel := AcquireSpinLock(RegistryLock);
  InsertAtTail(DriverObjects, @Result^.Link);
  ReleaseSpinLock(RegistryLock, PreviousLevel);
end;

procedure DeleteDriver(Driver: PDriverObject);
var
  PreviousLevel: TPriorityLevel;
  Operation: TIoFunction;
begin
  if Driver = nil then
    Exit;
  PreviousLevel := AcquireSpinLock(RegistryLock);
  for Operation := Low(TIoFunction) to High(TIoFunction) do
    Driver^.Dispatch[Operation] := nil;
  RemoveListEntry(@Driver^.Link);
  InitializeListHead(Driver^.Link);
  ReleaseSpinLock(RegistryLock, PreviousLevel);
  DereferenceObject(Driver);
end;

{ Whether Driver's routines are all Module's (and it has one). }
function DriverIsModules(Driver: PDriverObject; Module: LongInt; Query: TRoutineModuleQuery): Boolean;
var
  Operation: TIoFunction;
  Routine: TDispatchRoutine;
begin
  Result := False;
  for Operation := Low(TIoFunction) to High(TIoFunction) do
  begin
    Routine := Driver^.Dispatch[Operation];
    if not Assigned(Routine) then
      Continue;
    if Query(QWord(Pointer(Routine))) <> Module then
      Exit(False);
    Result := True;
  end;
end;

function DeleteModuleDriverObjects(Module: LongInt; Query: TRoutineModuleQuery): LongInt;
var
  PreviousLevel: TPriorityLevel;
  Entry: PListEntry;
  Found: PDriverObject;
begin
  Result := 0;
  if (Module = 0) or not Assigned(Query) then
    Exit;
  repeat
    Found := nil;
    PreviousLevel := AcquireSpinLock(RegistryLock);
    Entry := DriverObjects.Next;
    while Entry <> @DriverObjects do
    begin
      if DriverIsModules(PDriverObject(ContainingRecord(Entry, FieldOffset(PDriverObject(nil)^.Link))),
         Module, Query) then
      begin
        Found := PDriverObject(ContainingRecord(Entry, FieldOffset(PDriverObject(nil)^.Link)));
        Break;
      end;
      Entry := Entry^.Next;
    end;
    ReleaseSpinLock(RegistryLock, PreviousLevel);
    if Found <> nil then
    begin
      DeleteDriver(Found);
      Inc(Result);
    end;
  until Found = nil;
end;

function FindDeviceLocked(Name: PChar): PDeviceObject;
var
  Index: Integer;
begin
  for Index := 0 to DeviceTotal - 1 do
    if TextIsEqual(@Devices[Index]^.Name[0], Name) then
      Exit(Devices[Index]);
  Result := nil;
end;

{ Adds a named device to the list. False if the name is taken or the
  list is full. }
function RegisterDevice(Device: PDeviceObject): Boolean;
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(RegistryLock);
  Result := (DeviceTotal < MaximumDevices) and (FindDeviceLocked(@Device^.Name[0]) = nil);
  if Result then
  begin
    Devices[DeviceTotal] := Device;
    Inc(DeviceTotal);
  end;
  ReleaseSpinLock(RegistryLock, PreviousLevel);
end;

{ Every device listed under /dev is \Device\<name> in the object
  namespace too, owned and guarded as its /dev entry. A name the
  namespace cannot take (one with a backslash) is only left out of it. }
procedure NameDeviceInNamespace(Device: PDeviceObject);
var
  Path: array[0..DeviceNameLength + 15] of Char;
begin
  CopyText(@Path[0], '\Device\', SizeOf(Path));
  CopyText(@Path[8], @Device^.Name[0], SizeOf(Path) - 8);
  InsertObjectName(Device, @Path[0], Device^.OwnerId, Device^.GroupId, Device^.Mode, KernelNamespaceCaller);
end;

{ The object and its extension: the object manager's (a device lives
  while it is referenced, past its driver's node). The node holds the
  /dev entry instead (a device-file ledger entry, until UnlistDevice). }
function CreateDeviceObject(Driver: PDriverObject; Name: PChar; Kind: TDeviceKind; Mode: LongWord;
  ExtensionSize: QWord): PDeviceObject;
begin
  Result := PDeviceObject(CreateObject(DeviceObjectType, nil));
  if Result = nil then
    Exit;
  if Name <> nil then
    CopyText(@Result^.Name[0], Name, DeviceNameLength);
  Result^.Driver := Driver;
  { Released by DeleteDeviceObject. }
  if Driver <> nil then
    ReferenceObject(Driver);
  Result^.Kind := Kind;
  Result^.ReportedHandleKind := HandleKindDevice;
  Result^.Mode := Mode;
  if ExtensionSize > 0 then
  begin
    Result^.Extension := AllocateZeroedKernelMemory(ExtensionSize);
    if Result^.Extension = nil then
    begin
      DereferenceObject(Result);
      Exit(nil);
    end;
  end;

  if (Name <> nil) and not RegisterDevice(Result) then
  begin
    FreeKernelMemory(Result^.Extension);
    DereferenceObject(Result);
    Exit(nil);
  end;
  if Name <> nil then
    NameDeviceInNamespace(Result);
end;

function CreateDevice(Driver: PDriverObject; Name: PChar; Kind: TDeviceKind; Mode: LongWord;
  ExtensionSize: QWord): PDeviceObject;
var
  PreviousOwner: TLedgerOwner;
begin
  PreviousOwner := EnterLedgerOwner(LedgerOwnerKernel);
  Result := CreateDeviceObject(Driver, Name, Kind, Mode, ExtensionSize);
  LeaveLedgerOwner(PreviousOwner);
  if (Result <> nil) and (Name <> nil) then
    LedgerTake(DeviceLedgerDeviceFile, PtrUInt(Result), 0, @Result^.Name[0]);
end;

procedure UnlistDevice(Device: PDeviceObject);
var
  PreviousLevel: TPriorityLevel;
  Index: Integer;
  Kept: Integer;
  Listed: Boolean;
begin
  PreviousLevel := AcquireSpinLock(RegistryLock);
  Kept := 0;
  for Index := 0 to DeviceTotal - 1 do
    if Devices[Index] <> Device then
    begin
      Devices[Kept] := Devices[Index];
      Inc(Kept);
    end;
  Listed := Kept < DeviceTotal;
  for Index := Kept to DeviceTotal - 1 do
    Devices[Index] := nil;
  DeviceTotal := Kept;
  ReleaseSpinLock(RegistryLock, PreviousLevel);
  { It leaves \Device with /dev. }
  DetachObjectName(Device);
  if Listed then
    LedgerGive(DeviceLedgerDeviceFile, PtrUInt(Device));
end;

function RenameDevice(Device: PDeviceObject; NewName: PChar): Boolean;
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(RegistryLock);
  Result := FindDeviceLocked(NewName) = nil;
  if Result then
    CopyText(@Device^.Name[0], NewName, DeviceNameLength);
  ReleaseSpinLock(RegistryLock, PreviousLevel);
  if not Result then
    Exit;
  DetachObjectName(Device);
  NameDeviceInNamespace(Device);
end;

function FindDevice(Name: PChar): PDeviceObject;
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(RegistryLock);
  Result := FindDeviceLocked(Name);
  ReleaseSpinLock(RegistryLock, PreviousLevel);
end;

function DeviceCount: Integer;
begin
  Result := DeviceTotal;
end;

function DeviceAt(Index: Integer): PDeviceObject;
begin
  if (Index < 0) or (Index >= DeviceTotal) then
    Exit(nil);
  Result := Devices[Index];
end;

{ --- Sending and completing requests ------------------------------------- }

procedure CompleteRequest(var Request: TIoRequest; Status: LongInt);
begin
  CompleteRequestWithBoost(Request, Status, BoostIoCompletion);
end;

procedure CompleteRequestWithBoost(var Request: TIoRequest; Status: LongInt; Boost: LongWord);
begin
  { Once per sending (CallDriver makes it pending): a second completion
    would run the sender's completion again, on memory the sender may
    have freed or sent again by then - a bounded request's record and
    buffer freed twice, found much later and far from here. }
  if Request.Status <> StatusPending then
    KernelPanicWithCode(PanicAssertionFailed, 'a request was completed twice',
      QWord(@Request), QWord(Int64(Request.Status)), Ord(Request.Operation), QWord(Int64(Status)));
  Request.Status := Status;
  while Request.LayerCount > 0 do
  begin
    Dec(Request.LayerCount);
    Request.Layers[Request.LayerCount].Routine(@Request, Request.Layers[Request.LayerCount].Context);
  end;
  { The sender may reuse or free the request as soon as it learns of the
    completion, so nothing touches it after that. }
  if Assigned(Request.CompletionRoutine) then
    Request.CompletionRoutine(@Request)
  else if Request.CompletionEvent <> nil then
    SignalEventWithBoost(Request.CompletionEvent^, Boost);
end;

function AttachDevice(Filter, Target: PDeviceObject): PDeviceObject;
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(RegistryLock);
  Result := Target;
  while Result^.AttachedAbove <> nil do
    Result := Result^.AttachedAbove;
  Result^.AttachedAbove := Filter;
  Filter^.LowerDevice := Result;
  ReleaseSpinLock(RegistryLock, PreviousLevel);
end;

procedure DetachDevice(Filter: PDeviceObject);
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(RegistryLock);
  if (Filter^.LowerDevice <> nil) and (Filter^.LowerDevice^.AttachedAbove = Filter) then
    Filter^.LowerDevice^.AttachedAbove := Filter^.AttachedAbove;
  if Filter^.AttachedAbove <> nil then
    Filter^.AttachedAbove^.LowerDevice := Filter^.LowerDevice;
  Filter^.LowerDevice := nil;
  Filter^.AttachedAbove := nil;
  ReleaseSpinLock(RegistryLock, PreviousLevel);
end;

function TopOfStack(Device: PDeviceObject): PDeviceObject;
begin
  Result := Device;
  while Result^.AttachedAbove <> nil do
    Result := Result^.AttachedAbove;
end;

{ Runs Device's routine for Request without completing it. }
function DispatchRequest(Device: PDeviceObject; var Request: TIoRequest): LongInt;
var
  Routine: TDispatchRoutine;
begin
  Request.Device := Device;
  Routine := Device^.Driver^.Dispatch[Request.Operation];
  if Assigned(Routine) then
    Result := Routine(Device, Request)
  else if Device^.LowerDevice <> nil then
    { A filter passes on what it does not handle. }
    Result := DispatchRequest(Device^.LowerDevice, Request)
  else if Request.Operation in [IoFunctionOpen, IoFunctionClose] then
    Result := ErrorNone
  else
    Result := ErrorUnsupported;
end;

function CallDriver(Device: PDeviceObject; var Request: TIoRequest): LongInt;
begin
  Request.Information := 0;
  Request.Status := StatusPending;
  Request.IsQueued := False;
  Request.CancelRequested := False;
  Request.CancelRoutine := nil;
  Request.LayerCount := 0;
  Result := DispatchRequest(TopOfStack(Device), Request);
  if Result <> StatusPending then
    CompleteRequest(Request, Result);
end;

function ForwardRequest(Lower: PDeviceObject; var Request: TIoRequest;
  Routine: TLayerCompletionRoutine; Context: Pointer): LongInt;
begin
  if Assigned(Routine) then
  begin
    if Request.LayerCount = MaximumRequestLayers then
      KernelPanic('a request passed through too many filters');
    Request.Layers[Request.LayerCount].Routine := Routine;
    Request.Layers[Request.LayerCount].Context := Context;
    Inc(Request.LayerCount);
  end;
  Result := DispatchRequest(Lower, Request);
end;

function CallDriverAndWait(Device: PDeviceObject; var Request: TIoRequest;
  Alertable: Boolean): LongInt;
var
  Completed: TEvent;
begin
  InitializeEvent(Completed, EventKindNotification, False);
  Request.CompletionRoutine := nil;
  Request.CompletionEvent := @Completed;
  if CallDriver(Device, Request) = StatusPending then
    if WaitForEventWithOptions(Completed, InfiniteTimeout, Alertable) = WaitAlerted then
    begin
      CancelRequest(Request);
      { Cancelled or not, the request completes; it lives on this stack. }
      WaitForEvent(Completed);
    end;
  Result := Request.Status;
end;

{ --- Request queues ------------------------------------------------------- }

function RequestOfQueueLink(Entry: PListEntry): PIoRequest;
begin
  Result := PIoRequest(ContainingRecord(Entry, FieldOffset(PIoRequest(nil)^.QueueLink)));
end;

procedure InitializeRequestQueue(out Queue: TRequestQueue);
begin
  InitializeListHead(Queue.Requests);
end;

function QueueRequest(var Queue: TRequestQueue; var Request: TIoRequest): Boolean;
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(QueueLock);
  Result := not Request.CancelRequested;
  if Result then
  begin
    InsertAtTail(Queue.Requests, @Request.QueueLink);
    Request.IsQueued := True;
  end;
  ReleaseSpinLock(QueueLock, PreviousLevel);
end;

function TakeQueuedRequest(var Queue: TRequestQueue): PIoRequest;
var
  PreviousLevel: TPriorityLevel;
  Entry: PListEntry;
begin
  PreviousLevel := AcquireSpinLock(QueueLock);
  Entry := RemoveHeadEntry(Queue.Requests);
  Result := nil;
  if Entry <> nil then
  begin
    Result := RequestOfQueueLink(Entry);
    Result^.IsQueued := False;
  end;
  ReleaseSpinLock(QueueLock, PreviousLevel);
end;

function QueueRequestAtFront(var Queue: TRequestQueue; var Request: TIoRequest): Boolean;
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(QueueLock);
  Result := not Request.CancelRequested;
  if Result then
  begin
    InsertAtHead(Queue.Requests, @Request.QueueLink);
    Request.IsQueued := True;
  end;
  ReleaseSpinLock(QueueLock, PreviousLevel);
end;

function RequestQueueIsEmpty(var Queue: TRequestQueue): Boolean;
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(QueueLock);
  Result := ListIsEmpty(Queue.Requests);
  ReleaseSpinLock(QueueLock, PreviousLevel);
end;

procedure CancelRequest(var Request: TIoRequest);
var
  PreviousLevel: TPriorityLevel;
  WasQueued: Boolean;
begin
  PreviousLevel := AcquireSpinLock(QueueLock);
  Request.CancelRequested := True;
  WasQueued := Request.IsQueued;
  if WasQueued then
  begin
    RemoveListEntry(@Request.QueueLink);
    Request.IsQueued := False;
  end;
  ReleaseSpinLock(QueueLock, PreviousLevel);
  { Out of the queue, so the driver can no longer complete it. }
  if WasQueued then
    CompleteRequest(Request, ErrorInterrupted)
  else if Assigned(Request.CancelRoutine) then
    Request.CancelRoutine(@Request);
end;

end.
