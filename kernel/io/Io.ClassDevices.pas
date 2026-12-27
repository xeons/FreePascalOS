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
  Class devices (migration phase 3b; docs/architecture/device-classes.md):
  what the newer class frameworks register for a node (power supplies,
  thermal zones, cooling devices, hardware monitors, lights, sensors,
  radio switches, Type-C connectors, SCSI devices, card hosts, entropy
  sources), with what every class gets from the node the same way:

  - ownership: the registration is a DeviceLedgerClass entry of the
    node's ledger, given back when the class device is taken away;
  - holds: a node whose driver stops for a restart or a rebind keeps its
    class devices (ClassDeviceHeld: their last state served, what clients
    set kept); the driver started again claims them back by class and
    name, and its class replays what was set (Replay). An unbind marks
    them failing; whatever is unclaimed when the node settles goes;
  - rundown: calls into a class device (describing it, setting one of
    its attributes) count as busy; a hold or a removal waits for them;
  - naming and events: each has a name in its class and an identifier
    never used again in the boot; arrival, removal and the changes its
    class posts are device events (DeviceEventClassDevice*);
  - the user-space interface: /dev/devices lists them, describes one's
    attributes in its class's (Linux's) names and units, and sets the
    writable ones (Io.DevicesDevice).

  Passive level only: registering, taking away, describing and setting
  take this unit's mutex; a class's routines run outside it with the
  device marked busy.
}
unit Io.ClassDevices;

{$mode objfpc}
{$pointermath on}

interface

uses
  Abi.SystemCalls,
  Io.ClassDeviceTable,
  Io.ClassAttributes,
  Io.DeviceNodes;

type
  PClassDevice = PClassDeviceSlot;

  TClassDeviceRoutines = record
    { Adds Device's attributes (its class's data; may call its driver
      unless ClassDeviceIsHeld). }
    Describe: procedure(Device: PClassDevice; var List: TClassAttributeList);
    { Sets one writable attribute: 0 or an Error* code (nil: none is
      writable). }
    Store: function(Device: PClassDevice; constref Attribute: TAbiClassAttribute): LongInt;
    { A restarted driver claimed Device back: what clients set goes to
      it again (may be nil). }
    Replay: procedure(Device: PClassDevice);
    { Device's slot is freed: the class lets go of its data (may be nil). }
    Release: procedure(Device: PClassDevice);
  end;
  PClassDeviceRoutines = ^TClassDeviceRoutines;

{ Io.Startup, before drivers start. }
procedure InitializeClassDevices;
{ Registers (or claims back: Claimed) a class device of Node (nil: the
  system's, no node). ClassData is the class's; on a claim the slot's
  own is kept and ClassData is not used (the class frees it). nil when
  the table is full. }
function RegisterClassDevice(Node: PDeviceNode; ClassKind: LongWord; Name, KindText: PChar;
  Routines: PClassDeviceRoutines; ClassData: Pointer; out Claimed: Boolean): PClassDevice;
{ Takes it away (parked if its node is held). Waits for calls in it. }
procedure UnregisterClassDevice(Device: PClassDevice);
{ Its class posts a change (Text: "name=value", may be nil). }
procedure NoteClassDeviceChanged(Device: PClassDevice; Text: PChar);
{ Its driver is stopped for a restart, rebind or unbind. }
function ClassDeviceIsHeld(Device: PClassDevice): Boolean;
{ Linux's lowest free number for Prefix in ClassKind (thermal_zoneN). }
function NextClassDeviceNumber(ClassKind: LongWord; Prefix: PChar): LongWord;
function ClassDeviceNodeId(Device: PClassDevice): QWord;

{ /dev/devices' requests (Io.DevicesDevice): 0 or an Error* code. }
procedure ListClassDevices(var List: TAbiClassDeviceList);
function DescribeClassDevice(var Page: TAbiClassDeviceAttributes): LongInt;
function SetClassDeviceAttribute(var Write: TAbiClassAttributeWrite; Administrator: Boolean): LongInt;

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Kernel.Mutex,
  Kernel.Clock,
  Kernel.Scheduler,
  Io.ResourceLedger,
  Io.DeviceEvents,
  Io.DeviceClassHolds,
  Kernel.RecoveryPoints;

const
  BusyPollMilliseconds = 5;
  RemovalWaitMilliseconds = 5000;

var
  Lock: TMutex;
  Table: TClassDeviceTable;
  Ready: Boolean = False;
  HoldRoutines: TClassHoldRoutines;

function NodeIdOf(Node: PDeviceNode): LongWord;
begin
  if Node = nil then
    Result := 0
  else
    Result := LongWord(Node^.Id);
end;

function ClassDeviceNodeId(Device: PClassDevice): QWord;
begin
  Result := Device^.NodeId;
end;

procedure PostClassEvent(Device: PClassDevice; Kind: LongWord; Text: PChar);
var
  Words: array[0..DeviceEventTextLength - 1] of Char;
begin
  if Text = nil then
  begin
    CopyText(@Words[0], @Device^.Name[0], SizeOf(Words));
    Text := @Words[0];
  end;
  PostClassDeviceEvent(Device^.Node, Kind, Device^.Id, Text);
end;

function RegisterClassDevice(Node: PDeviceNode; ClassKind: LongWord; Name, KindText: PChar;
  Routines: PClassDeviceRoutines; ClassData: Pointer; out Claimed: Boolean): PClassDevice;
var
  Index: LongInt;
begin
  Claimed := False;
  if not Ready then
    Exit(nil);
  AcquireMutex(Lock);
  Index := AddClassSlot(Table, ClassKind, NodeIdOf(Node), Name, KindText, Claimed);
  if Index = NoClassSlot then
  begin
    ReleaseMutex(Lock);
    Exit(nil);
  end;
  Result := @Table.Slots[Index];
  Result^.Routines := Routines;
  Result^.Node := Node;
  if not Claimed then
    Result^.ClassData := ClassData;
  ReleaseMutex(Lock);
  if Node <> nil then
    LedgerTakeFor(NodeIdOf(Node), DeviceLedgerClass, QWord(PtrUInt(Result)), 0, Name)
  else
    LedgerTakeFor(0, DeviceLedgerClass, QWord(PtrUInt(Result)), 0, Name);
  if Claimed then
  begin
    if Assigned(Routines^.Replay) then
      Routines^.Replay(Result);
    PostClassEvent(Result, DeviceEventClassDeviceChanged, 'claimed back');
  end
  else
    PostClassEvent(Result, DeviceEventClassDeviceAdded, nil);
end;

procedure WaitUntilIdle(Device: PClassDevice; Milliseconds: QWord);
var
  Deadline: QWord;
begin
  Deadline := UptimeMilliseconds + Milliseconds;
  while (Device^.Busy > 0) and (UptimeMilliseconds < Deadline) do
    SleepMilliseconds(BusyPollMilliseconds);
end;

procedure ReleaseSlotData(Device: PClassDevice);
begin
  if (Device^.Routines <> nil) and Assigned(PClassDeviceRoutines(Device^.Routines)^.Release) then
    PClassDeviceRoutines(Device^.Routines)^.Release(Device);
end;

procedure UnregisterClassDevice(Device: PClassDevice);
var
  Parked: Boolean;
  Index: LongInt;
begin
  if (Device = nil) or not Ready then
    Exit;
  WaitUntilIdle(Device, RemovalWaitMilliseconds);
  LedgerGive(DeviceLedgerClass, QWord(PtrUInt(Device)));
  AcquireMutex(Lock);
  Index := (PtrUInt(Device) - PtrUInt(@Table.Slots[0])) div SizeOf(TClassDeviceSlot);
  if Device^.State <> ClassSlotActive then
  begin
    ReleaseMutex(Lock);
    Exit;
  end;
  Parked := Device^.Flags and (ClassDeviceHeld or ClassDeviceFailing) <> 0;
  if Parked then
  begin
    RemoveClassSlot(Table, Index);
    ReleaseMutex(Lock);
    Exit;
  end;
  { Its class lets go of the data before the slot is free for another. }
  Inc(Device^.Busy);
  ReleaseMutex(Lock);
  PostClassEvent(Device, DeviceEventClassDeviceRemoved, nil);
  ReleaseSlotData(Device);
  AcquireMutex(Lock);
  Dec(Device^.Busy);
  RemoveClassSlot(Table, Index);
  ReleaseMutex(Lock);
end;

procedure NoteClassDeviceChanged(Device: PClassDevice; Text: PChar);
begin
  if Device = nil then
    Exit;
  AcquireMutex(Lock);
  Inc(Device^.Changes);
  ReleaseMutex(Lock);
  PostClassEvent(Device, DeviceEventClassDeviceChanged, Text);
end;

function ClassDeviceIsHeld(Device: PClassDevice): Boolean;
begin
  Result := (Device <> nil) and ((Device^.State <> ClassSlotActive) or
    (Device^.Flags and (ClassDeviceHeld or ClassDeviceFailing) <> 0));
end;

function NextClassDeviceNumber(ClassKind: LongWord; Prefix: PChar): LongWord;
begin
  AcquireMutex(Lock);
  Result := LowestFreeClassNumber(Table, ClassKind, Prefix);
  ReleaseMutex(Lock);
end;

{ --- Holds --------------------------------------------------------------------- }

function Hold(Node: LongWord; Mode: TClassHoldMode; Milliseconds: QWord): Boolean;
var
  Index: LongInt;
  Deadline: QWord;
  Busy: Boolean;
begin
  AcquireMutex(Lock);
  HoldClassSlotsOfNode(Table, Node, Mode = ClassHoldFail);
  ReleaseMutex(Lock);
  Deadline := UptimeMilliseconds + Milliseconds;
  repeat
    Busy := False;
    for Index := 0 to MaximumClassDevices - 1 do
      if (Table.Slots[Index].State = ClassSlotActive) and (Table.Slots[Index].NodeId = Node) and
         (Table.Slots[Index].Busy > 0) then
        Busy := True;
    if Busy then
      SleepMilliseconds(BusyPollMilliseconds);
  until not Busy or (UptimeMilliseconds >= Deadline);
  Result := not Busy;
end;

procedure Settle(Node: LongWord);
var
  Gone: TClassSlotList;
  Count: LongInt;
  Index: LongInt;
  Device: PClassDevice;
begin
  AcquireMutex(Lock);
  Count := SettleClassSlotsOfNode(Table, Node, Gone);
  for Index := 0 to Count - 1 do
    Inc(Table.Slots[Gone[Index]].Busy);
  ReleaseMutex(Lock);
  for Index := 0 to Count - 1 do
  begin
    Device := @Table.Slots[Gone[Index]];
    { A stopped driver that did not take it away: its ledger entry too. }
    if Device^.State = ClassSlotActive then
      LedgerGive(DeviceLedgerClass, QWord(PtrUInt(Device)));
    PostClassEvent(Device, DeviceEventClassDeviceRemoved, nil);
    ReleaseSlotData(Device);
  end;
  AcquireMutex(Lock);
  for Index := 0 to Count - 1 do
  begin
    Dec(Table.Slots[Gone[Index]].Busy);
    FreeClassSlot(Table, Gone[Index]);
  end;
  ReleaseMutex(Lock);
end;

function DescribeUsers(Node: LongWord; Users: PAbiDeviceUser; Capacity: LongInt): LongInt;
var
  Index: LongInt;
begin
  Result := 0;
  AcquireMutex(Lock);
  for Index := 0 to MaximumClassDevices - 1 do
    if (Result < Capacity) and (Table.Slots[Index].State = ClassSlotActive) and
       (Table.Slots[Index].NodeId = Node) and (Node <> 0) then
    begin
      ZeroMemory(@Users[Result], SizeOf(TAbiDeviceUser));
      Users[Result].Kind := DeviceUserClassDevice;
      Users[Result].Effect := DeviceUserHeld;
      Users[Result].NodeId := Node;
      Users[Result].Count := 1;
      CopyText(@Users[Result].Name[0], @Table.Slots[Index].Name[0], SizeOf(Users[Result].Name));
      CopyText(@Users[Result].Text[0], 'class device, kept across a restart', SizeOf(Users[Result].Text));
      Inc(Result);
    end;
  ReleaseMutex(Lock);
end;

{ --- Requests ------------------------------------------------------------------ }

function SlotIsListed(constref Slot: TClassDeviceSlot; constref List: TAbiClassDeviceList; After: LongWord): Boolean;
begin
  Result := (Slot.State <> ClassSlotFree) and (Slot.Id > After) and
    ((List.ClassKind = 0) or (Slot.ClassKind = List.ClassKind)) and
    ((List.NodeId = 0) or (QWord(Slot.NodeId) = List.NodeId));
end;

procedure ListClassDevices(var List: TAbiClassDeviceList);
var
  Index: LongInt;
  Best: LongInt;
  Lowest: LongWord;
  After: LongWord;
begin
  List.Count := 0;
  List.More := 0;
  if not Ready then
    Exit;
  After := List.AfterId;
  AcquireMutex(Lock);
  List.Generation := Table.Generation;
  { In identifier order. }
  repeat
    Best := NoClassSlot;
    Lowest := High(LongWord);
    for Index := 0 to MaximumClassDevices - 1 do
      if SlotIsListed(Table.Slots[Index], List, After) and (Table.Slots[Index].Id < Lowest) then
      begin
        Best := Index;
        Lowest := Table.Slots[Index].Id;
      end;
    if Best = NoClassSlot then
      Break;
    if List.Count = ClassDevicePageSize then
    begin
      List.More := 1;
      Break;
    end;
    SummarizeClassSlot(Table.Slots[Best], Table.Slots[Best].NodeId, List.Devices[List.Count]);
    Inc(List.Count);
    After := Lowest;
  until False;
  ReleaseMutex(Lock);
end;

function TakeBusy(Id: LongWord): PClassDevice;
var
  Index: LongInt;
begin
  Result := nil;
  if not Ready then
    Exit;
  AcquireMutex(Lock);
  Index := FindClassSlot(Table, Id);
  if Index <> NoClassSlot then
  begin
    Result := @Table.Slots[Index];
    Inc(Result^.Busy);
  end;
  ReleaseMutex(Lock);
end;

procedure DropBusy(Device: PClassDevice);
begin
  AcquireMutex(Lock);
  Dec(Device^.Busy);
  ReleaseMutex(Lock);
end;

type
  TClassCall = record
    Device: PClassDevice;
    List: ^TClassAttributeList;
    Attribute: ^TAbiClassAttribute;
    Status: LongInt;
  end;
  PClassCall = ^TClassCall;

procedure CallDescribe(Argument: Pointer);
begin
  PClassDeviceRoutines(PClassCall(Argument)^.Device^.Routines)^.Describe(PClassCall(Argument)^.Device,
    PClassCall(Argument)^.List^);
end;

procedure CallStore(Argument: Pointer);
begin
  PClassCall(Argument)^.Status := PClassDeviceRoutines(PClassCall(Argument)^.Device^.Routines)^.Store(
    PClassCall(Argument)^.Device, PClassCall(Argument)^.Attribute^);
end;

{ The class's routines may call the device's driver: a fault there is
  unwound here (Kernel.RecoveryPoints) and reported for its node. }
function DescribeRecoverably(Device: PClassDevice; var List: TClassAttributeList): Boolean;
var
  Call: TClassCall;
begin
  Call.Device := Device;
  Call.List := @List;
  Result := CallRecoverable(@CallDescribe, @Call, Device^.NodeId, 'class device''s describe');
end;

function DescribeClassDevice(var Page: TAbiClassDeviceAttributes): LongInt;
var
  Device: PClassDevice;
  List: TClassAttributeList;
begin
  Device := TakeBusy(Page.Id);
  if Device = nil then
    Exit(ErrorNotFound);
  SummarizeClassSlot(Device^, Device^.NodeId, Page.Device);
  StartAttributeList(List, @Page.Attributes[0], ClassAttributePageSize, LongInt(Page.Skip));
  if (Device^.Routines <> nil) and Assigned(PClassDeviceRoutines(Device^.Routines)^.Describe) and
     not DescribeRecoverably(Device, List) then
  begin
    DropBusy(Device);
    Exit(ErrorIo);
  end;
  DropBusy(Device);
  Page.Count := LongWord(List.Count);
  if AttributeListHasMore(List) then
    Page.More := 1
  else
    Page.More := 0;
  Result := ErrorNone;
end;

{ Whether the attribute is writable, and by whom, as its class says. }
function FindAttributeFlags(Device: PClassDevice; constref Attribute: TAbiClassAttribute; out Flags: LongWord): Boolean;
var
  Items: array[0..ClassAttributePageSize - 1] of TAbiClassAttribute;
  List: TClassAttributeList;
  Skip: LongInt;
  Index: LongInt;
begin
  Flags := 0;
  Result := False;
  Skip := 0;
  repeat
    StartAttributeList(List, @Items[0], ClassAttributePageSize, Skip);
    if not DescribeRecoverably(Device, List) then
      Exit;
    for Index := 0 to List.Count - 1 do
      if AttributeIs(Items[Index], @Attribute.Name[0]) then
      begin
        Flags := Items[Index].Flags;
        Exit(True);
      end;
    Inc(Skip, List.Count);
  until not AttributeListHasMore(List) or (List.Count = 0);
end;

function SetClassDeviceAttribute(var Write: TAbiClassAttributeWrite; Administrator: Boolean): LongInt;
var
  Device: PClassDevice;
  Routines: PClassDeviceRoutines;
  Flags: LongWord;
  Call: TClassCall;
begin
  Write.Attribute.Name[ClassAttributeNameLength - 1] := #0;
  Write.Attribute.Text[ClassAttributeTextLength - 1] := #0;
  Device := TakeBusy(Write.Id);
  if Device = nil then
    Exit(ErrorNotFound);
  Routines := PClassDeviceRoutines(Device^.Routines);
  if (Routines = nil) or not Assigned(Routines^.Store) or not Assigned(Routines^.Describe) or
     not FindAttributeFlags(Device, Write.Attribute, Flags) then
    Result := ErrorNotFound
  else if Flags and ClassAttributeWritable = 0 then
    Result := ErrorNotPermitted
  else if not Administrator and (Flags and ClassAttributeAnyoneWrites = 0) then
    Result := ErrorNotPermitted
  else
  begin
    Call.Device := Device;
    Call.Attribute := @Write.Attribute;
    Call.Status := ErrorIo;
    if CallRecoverable(@CallStore, @Call, Device^.NodeId, 'class device''s store') then
      Result := Call.Status
    else
      Result := ErrorIo;
  end;
  DropBusy(Device);
end;

procedure InitializeClassDevices;
begin
  InitializeMutex(Lock);
  InitializeClassTable(Table);
  HoldRoutines.Name := 'class devices';
  HoldRoutines.Hold := @Hold;
  HoldRoutines.Settle := @Settle;
  HoldRoutines.DescribeUsers := @DescribeUsers;
  RegisterClassHolds(@HoldRoutines);
  Ready := True;
end;

end.
