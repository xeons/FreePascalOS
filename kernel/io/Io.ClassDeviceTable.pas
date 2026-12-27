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
  The class devices' table (Io.ClassDevices; docs/architecture/
  device-classes.md): which class devices exist, whose node each
  belongs to, and the hold rule they share across a driver's stop and
  start.

  A class device is found again by what it is: its class, its node and
  its name. A driver that registers one its node already has (it was
  held across a restart, or the driver never took it away) claims it
  back: the same slot, the same identifier, its class's kept data (what
  clients set, replayed to the new driver), the generation raised.

  Holding a node (its driver stops for a restart, a rebind, an unbind)
  marks its class devices; one taken away while marked is parked, not
  freed. When the node settles (a driver started again, or none will),
  whatever is still marked and was not claimed goes: parked slots are
  freed, and so are devices a stopped driver forgot to take away.

  Plain Pascal with no locks, so the host test (make device-classes-
  test) runs it; the kernel's unit calls it under its mutex.
}
unit Io.ClassDeviceTable;

{$mode objfpc}

interface

uses
  Abi.SystemCalls;

const
  MaximumClassDevices = 192;
  NoClassSlot = -1;

type
  TClassSlotState = (ClassSlotFree, ClassSlotActive, ClassSlotParked);

  TClassDeviceSlot = record
    State: TClassSlotState;
    Id: LongWord;
    ClassKind: LongWord;
    { The node's identifier (0: the system). }
    NodeId: LongWord;
    { ClassDeviceHeld, ClassDeviceFailing. }
    Flags: LongWord;
    Generation: LongWord;
    Changes: LongWord;
    { Calls of its class (and through it its driver) under way. }
    Busy: LongInt;
    Name: array[0..ClassDeviceNameLength - 1] of Char;
    KindText: array[0..ClassDeviceNameLength - 1] of Char;
    { Its class's routines and data, and the node record (the kernel's
      PDeviceNode; nil for the system). }
    Routines: Pointer;
    ClassData: Pointer;
    Node: Pointer;
  end;
  PClassDeviceSlot = ^TClassDeviceSlot;

  TClassDeviceTable = record
    Slots: array[0..MaximumClassDevices - 1] of TClassDeviceSlot;
    LastId: LongWord;
    { Up at every change of the table (added, removed, parked). }
    Generation: QWord;
  end;

  TClassSlotList = array[0..MaximumClassDevices - 1] of LongInt;

procedure InitializeClassTable(out Table: TClassDeviceTable);
{ The slot of a class device of ClassKind named Name on NodeId: one the
  node has (active or parked: Claimed, its generation raised and its
  marks cleared), else a new one (NoClassSlot when the table is full). }
function AddClassSlot(var Table: TClassDeviceTable; ClassKind, NodeId: LongWord; Name, KindText: PChar;
  out Claimed: Boolean): LongInt;
{ Takes slot Index away: parked when its node is held (True), freed
  otherwise. Its Busy must be 0. }
function RemoveClassSlot(var Table: TClassDeviceTable; Index: LongInt): Boolean;
{ Marks NodeId's active devices held (Failing: for an unbind). }
procedure HoldClassSlotsOfNode(var Table: TClassDeviceTable; NodeId: LongWord; Failing: Boolean);
{ What of NodeId is still marked goes: the slots to free are listed (in
  Gone, their count returned) and left for the caller to free with
  FreeClassSlot once their class let go of them. }
function SettleClassSlotsOfNode(var Table: TClassDeviceTable; NodeId: LongWord; var Gone: TClassSlotList): LongInt;
procedure FreeClassSlot(var Table: TClassDeviceTable; Index: LongInt);
function FindClassSlot(constref Table: TClassDeviceTable; Id: LongWord): LongInt;
{ The lowest N for which Prefix followed by N names no device of
  ClassKind (Linux's ida numbering: thermal_zone0, cooling_device1). }
function LowestFreeClassNumber(constref Table: TClassDeviceTable; ClassKind: LongWord; Prefix: PChar): LongWord;
procedure SummarizeClassSlot(constref Slot: TClassDeviceSlot; NodeId: QWord; out Summary: TAbiClassDeviceSummary);

implementation

uses
  Runtime.Memory,
  Runtime.Text;

procedure InitializeClassTable(out Table: TClassDeviceTable);
begin
  ZeroMemory(@Table, SizeOf(Table));
end;

function SlotIs(constref Slot: TClassDeviceSlot; ClassKind, NodeId: LongWord; Name: PChar): Boolean;
begin
  Result := (Slot.State <> ClassSlotFree) and (Slot.ClassKind = ClassKind) and (Slot.NodeId = NodeId) and
    TextIsEqual(@Slot.Name[0], Name);
end;

function AddClassSlot(var Table: TClassDeviceTable; ClassKind, NodeId: LongWord; Name, KindText: PChar;
  out Claimed: Boolean): LongInt;
var
  Index: LongInt;
  Free: LongInt;
begin
  Claimed := False;
  Free := NoClassSlot;
  for Index := 0 to MaximumClassDevices - 1 do
    if SlotIs(Table.Slots[Index], ClassKind, NodeId, Name) then
    begin
      Claimed := True;
      Table.Slots[Index].State := ClassSlotActive;
      Table.Slots[Index].Flags := 0;
      Inc(Table.Slots[Index].Generation);
      CopyText(@Table.Slots[Index].KindText[0], KindText, ClassDeviceNameLength);
      Inc(Table.Generation);
      Exit(Index);
    end
    else if (Free = NoClassSlot) and (Table.Slots[Index].State = ClassSlotFree) and
            (Table.Slots[Index].Busy = 0) then
      Free := Index;
  if Free = NoClassSlot then
    Exit(NoClassSlot);
  ZeroMemory(@Table.Slots[Free], SizeOf(TClassDeviceSlot));
  Inc(Table.LastId);
  Table.Slots[Free].State := ClassSlotActive;
  Table.Slots[Free].Id := Table.LastId;
  Table.Slots[Free].ClassKind := ClassKind;
  Table.Slots[Free].NodeId := NodeId;
  CopyText(@Table.Slots[Free].Name[0], Name, ClassDeviceNameLength);
  CopyText(@Table.Slots[Free].KindText[0], KindText, ClassDeviceNameLength);
  Inc(Table.Generation);
  Result := Free;
end;

function RemoveClassSlot(var Table: TClassDeviceTable; Index: LongInt): Boolean;
begin
  Result := False;
  if (Index < 0) or (Index >= MaximumClassDevices) or (Table.Slots[Index].State = ClassSlotFree) then
    Exit;
  Inc(Table.Generation);
  if Table.Slots[Index].Flags and (ClassDeviceHeld or ClassDeviceFailing) <> 0 then
  begin
    Table.Slots[Index].State := ClassSlotParked;
    Exit(True);
  end;
  FreeClassSlot(Table, Index);
end;

procedure HoldClassSlotsOfNode(var Table: TClassDeviceTable; NodeId: LongWord; Failing: Boolean);
var
  Index: LongInt;
begin
  if NodeId = 0 then
    Exit;
  for Index := 0 to MaximumClassDevices - 1 do
    if (Table.Slots[Index].State = ClassSlotActive) and (Table.Slots[Index].NodeId = NodeId) then
      if Failing then
        Table.Slots[Index].Flags := Table.Slots[Index].Flags or ClassDeviceFailing
      else
        Table.Slots[Index].Flags := Table.Slots[Index].Flags or ClassDeviceHeld;
  Inc(Table.Generation);
end;

function ClassSlotGoesAtSettle(constref Slot: TClassDeviceSlot; NodeId: LongWord): Boolean;
begin
  Result := (Slot.State <> ClassSlotFree) and (Slot.NodeId = NodeId) and
    ((Slot.State = ClassSlotParked) or (Slot.Flags and (ClassDeviceHeld or ClassDeviceFailing) <> 0));
end;

function SettleClassSlotsOfNode(var Table: TClassDeviceTable; NodeId: LongWord; var Gone: TClassSlotList): LongInt;
var
  Index: LongInt;
begin
  Result := 0;
  if NodeId = 0 then
    Exit;
  for Index := 0 to MaximumClassDevices - 1 do
    if ClassSlotGoesAtSettle(Table.Slots[Index], NodeId) then
    begin
      Gone[Result] := Index;
      Inc(Result);
    end;
end;

procedure FreeClassSlot(var Table: TClassDeviceTable; Index: LongInt);
begin
  if (Index < 0) or (Index >= MaximumClassDevices) then
    Exit;
  Table.Slots[Index].State := ClassSlotFree;
  Table.Slots[Index].Routines := nil;
  Table.Slots[Index].ClassData := nil;
  Table.Slots[Index].Node := nil;
  Table.Slots[Index].Flags := 0;
  Inc(Table.Generation);
end;

function FindClassSlot(constref Table: TClassDeviceTable; Id: LongWord): LongInt;
var
  Index: LongInt;
begin
  if Id <> 0 then
    for Index := 0 to MaximumClassDevices - 1 do
      if (Table.Slots[Index].State <> ClassSlotFree) and (Table.Slots[Index].Id = Id) then
        Exit(Index);
  Result := NoClassSlot;
end;

function NameHasNumber(Name, Prefix: PChar; Number: LongWord): Boolean;
var
  Expected: array[0..ClassDeviceNameLength - 1] of Char;
  Digits: TNumberText;
  Length: PtrUInt;
begin
  CopyText(@Expected[0], Prefix, ClassDeviceNameLength);
  Length := TextLength(@Expected[0]);
  if Length + 11 >= ClassDeviceNameLength then
    Exit(False);
  CopyText(@Expected[Length], FormatDecimal(Number, Digits), ClassDeviceNameLength - Length);
  Result := TextIsEqual(Name, @Expected[0]);
end;

function LowestFreeClassNumber(constref Table: TClassDeviceTable; ClassKind: LongWord; Prefix: PChar): LongWord;
var
  Index: LongInt;
  Taken: Boolean;
begin
  Result := 0;
  repeat
    Taken := False;
    for Index := 0 to MaximumClassDevices - 1 do
      if (Table.Slots[Index].State <> ClassSlotFree) and (Table.Slots[Index].ClassKind = ClassKind) and
         NameHasNumber(@Table.Slots[Index].Name[0], Prefix, Result) then
      begin
        Taken := True;
        Break;
      end;
    if Taken then
      Inc(Result);
  until not Taken;
end;

procedure SummarizeClassSlot(constref Slot: TClassDeviceSlot; NodeId: QWord; out Summary: TAbiClassDeviceSummary);
begin
  ZeroMemory(@Summary, SizeOf(Summary));
  Summary.Id := Slot.Id;
  Summary.ClassKind := Slot.ClassKind;
  Summary.NodeId := NodeId;
  Summary.Flags := Slot.Flags;
  Summary.Generation := Slot.Generation;
  Summary.Changes := Slot.Changes;
  CopyText(@Summary.Name[0], @Slot.Name[0], ClassDeviceNameLength);
  CopyText(@Summary.KindText[0], @Slot.KindText[0], ClassDeviceNameLength);
end;

end.
