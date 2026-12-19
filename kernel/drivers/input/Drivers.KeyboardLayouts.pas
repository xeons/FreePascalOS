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

(*
  Keyboard layouts: which character each key gives.

  Keys are numbered by their scan code in set 1 (0x01-0x39 for the main
  block, 0x56 for the extra key next to the left Shift on ISO keyboards,
  0x73, 0x7D and 0x7E for the Japanese and Brazilian ones). Each key has
  four levels: plain, with Shift, with AltGr (the right Alt key) and with
  both, as Unicode code points; 0 means the key gives nothing there. A
  dead key's code point (its spacing accent) has DeadKeyFlag added, and
  the table lists what each accent makes of the next character.

  The layouts are user mode's: text files on the system volume, which
  user mode reads, completes and loads into the slots here
  (CallLoadKeyboardLayout, TAbiKeyboardLayoutTable). The kernel keeps
  only the US layout of its own, which every keyboard types with until a
  layout is loaded (and which gives Ctrl its letters on a non-Latin
  layout). The slots are the layouts a user switches between: the
  active one is chosen by name (CallSetKeyboardSettings) or by the
  switching keys (SelectNextKeyboardLayout).

  A key being translated reads the active table without a lock. A
  table is filled while no slot names it and only then put in its slot,
  so a key sees one whole layout or the other; a table freed by a load
  is reused only by a later load.
*)
unit Drivers.KeyboardLayouts;

{$mode objfpc}

interface

uses
  Abi.SystemCalls;

const
  FirstLayoutKey = $00;
  LastLayoutKey = KeyboardLayoutKeyCount - 1;

  { Added to the code point of a dead key. }
  DeadKeyFlag = KeyDeadFlag;

type
  TKeyLevel = (LevelPlain, LevelShifted, LevelAltGr, LevelShiftedAltGr);

{ Makes the layout called Name (in one of the slots) the active one;
  False, keeping the current one, if no slot holds it. }
function SelectKeyboardLayout(Name: PChar): Boolean;
{ Makes the next loaded slot's layout active (after the last, the
  first); returns the slot now active. }
function SelectNextKeyboardLayout: LongWord;
function CurrentKeyboardLayoutName: PChar;
function CurrentKeyboardLayoutSlot: LongWord;

{ Puts Table (checked by the caller) into Slot; nil empties it. False
  for a slot out of range. }
function LoadKeyboardLayout(Slot: LongWord; Table: PAbiKeyboardLayoutTable): Boolean;
{ True if Table's counts and name are sound. }
function KeyboardLayoutTableIsValid(const Table: TAbiKeyboardLayoutTable): Boolean;

{ The layout in slot Index; nil for an empty slot or past the last.
  With no slot loaded, slot 0 is the built-in US layout. }
function KeyboardLayoutName(Index: Integer): PChar;
function KeyboardLayoutDescription(Index: Integer): PChar;

{ The code point of key Code at Level in the active layout; 0 if it
  gives nothing. }
function LayoutCharacter(Code: Byte; Level: TKeyLevel): LongWord;
{ What the key gives plain in the built-in US layout (Ctrl's letters on
  a non-Latin layout). }
function LatinCharacter(Code: Byte): LongWord;
{ True if the active layout is not Latin (KeyboardLayoutNonLatin). }
function ActiveLayoutIsNonLatin: Boolean;

{ True when Caps Lock affects the key at the plain and Shift levels, or
  at the AltGr levels (AltGrLevels). }
function KeyIsCapsLockable(Code: Byte; AltGrLevels: Boolean): Boolean;

{ Base with Accent (a dead key's code point, without the flag) on it, or
  0 if the active layout has no such character. }
function ComposeAccent(Accent, Base: LongWord): LongWord;

implementation

uses
  Runtime.Text,
  Runtime.Memory,
  Kernel.SpinLock,
  Kernel.PriorityLevel;

const
  { The US layout for scan codes 0x00-0x39. }
  UsPlain: array[$00..$39] of Char = (
    #0, #27, '1', '2', '3', '4', '5', '6', '7', '8', '9', '0', '-', '=', #8, #9,
    'q', 'w', 'e', 'r', 't', 'y', 'u', 'i', 'o', 'p', '[', ']', #13, #0, 'a', 's',
    'd', 'f', 'g', 'h', 'j', 'k', 'l', ';', '''', '`', #0, '\', 'z', 'x', 'c', 'v',
    'b', 'n', 'm', ',', '.', '/', #0, '*', #0, ' ');
  UsShifted: array[$00..$39] of Char = (
    #0, #27, '!', '@', '#', '$', '%', '^', '&', '*', '(', ')', '_', '+', #8, #9,
    'Q', 'W', 'E', 'R', 'T', 'Y', 'U', 'I', 'O', 'P', '{', '}', #13, #0, 'A', 'S',
    'D', 'F', 'G', 'H', 'J', 'K', 'L', ':', '"', '~', #0, '|', 'Z', 'X', 'C', 'V',
    'B', 'N', 'M', '<', '>', '?', #0, '*', #0, ' ');
  { The ISO key next to the left Shift. }
  ScanIsoExtraKey = $56;
  { The tables: one per slot, the built-in US one, and one to fill. }
  TableCount = MaximumKeyboardLayoutSlots + 2;
  BuiltInTable = MaximumKeyboardLayoutSlots;
  NoTable = -1;
  { The switching keys change the layout from a keyboard's interrupt
    (any device level), so the lock is taken above them all. }
  LayoutLockLevel = DeviceLevelHighest;
  { Keys no layout changes: Escape, Backspace, Tab, Enter and the
    keypad's star; a loaded table gets the built-in one's characters. }
  FixedKeys: array[0..4] of Byte = ($01, $0E, $0F, $1C, $37);

var
  Tables: array[0..TableCount - 1] of TAbiKeyboardLayoutTable;
  { Which table each slot holds, NoTable for an empty slot. }
  SlotTables: array[0..MaximumKeyboardLayoutSlots - 1] of LongInt;
  ActiveTable: PAbiKeyboardLayoutTable = nil;
  ActiveSlot: LongWord = 0;
  { Loads and selections take turns; translation reads ActiveTable. }
  LayoutLock: TSpinLock;
  Initialized: Boolean = False;

procedure BuildUsLayout(var Table: TAbiKeyboardLayoutTable);
var
  Code: Integer;
begin
  FillMemory(@Table, SizeOf(Table), 0);
  CopyText(@Table.Name[0], 'us', KeyboardLayoutNameCapacity);
  CopyText(@Table.Description[0], 'English (US)', KeyboardLayoutDescriptionCapacity);
  for Code := Low(UsPlain) to High(UsPlain) do
  begin
    Table.Keys[Code].Levels[0] := Ord(UsPlain[Code]);
    Table.Keys[Code].Levels[1] := Ord(UsShifted[Code]);
    if (UsPlain[Code] >= 'a') and (UsPlain[Code] <= 'z') then
      Table.Keys[Code].Flags := KeyFlagCapsLock;
  end;
  { On a US keyboard the ISO key repeats the backslash key. }
  Table.Keys[ScanIsoExtraKey].Levels[0] := Ord('\');
  Table.Keys[ScanIsoExtraKey].Levels[1] := Ord('|');
end;

procedure EnsureInitialized;
var
  Slot: Integer;
begin
  if Initialized then
    Exit;
  BuildUsLayout(Tables[BuiltInTable]);
  for Slot := 0 to MaximumKeyboardLayoutSlots - 1 do
    SlotTables[Slot] := NoTable;
  ActiveTable := @Tables[BuiltInTable];
  ActiveSlot := 0;
  Initialized := True;
end;

function LoadedSlotCount: Integer;
var
  Slot: Integer;
begin
  Result := 0;
  for Slot := 0 to MaximumKeyboardLayoutSlots - 1 do
    if SlotTables[Slot] <> NoTable then
      Inc(Result);
end;

{ A table no slot holds (there is always one: one more table than
  slots, the built-in one aside). }
function FreeTable: LongInt;
var
  Index: LongInt;
  Slot: Integer;
  Used: Boolean;
begin
  for Index := 0 to TableCount - 1 do
  begin
    if Index = BuiltInTable then
      Continue;
    Used := False;
    for Slot := 0 to MaximumKeyboardLayoutSlots - 1 do
      if SlotTables[Slot] = Index then
        Used := True;
    if not Used and (@Tables[Index] <> ActiveTable) then
      Exit(Index);
  end;
  Result := NoTable;
end;

function SlotTable(Slot: LongWord): PAbiKeyboardLayoutTable;
begin
  if (Slot >= MaximumKeyboardLayoutSlots) or (SlotTables[Slot] = NoTable) then
    Exit(nil);
  Result := @Tables[SlotTables[Slot]];
end;

{ After a slot changed: the active layout stays if its slot still holds
  it, else slot 0's (or the first loaded one's), else the built-in. }
procedure SettleActiveTable;
var
  Slot: LongWord;
begin
  if SlotTable(ActiveSlot) <> nil then
  begin
    ActiveTable := SlotTable(ActiveSlot);
    Exit;
  end;
  for Slot := 0 to MaximumKeyboardLayoutSlots - 1 do
    if SlotTable(Slot) <> nil then
    begin
      ActiveSlot := Slot;
      ActiveTable := SlotTable(Slot);
      Exit;
    end;
  ActiveSlot := 0;
  ActiveTable := @Tables[BuiltInTable];
end;

function KeyboardLayoutTableIsValid(const Table: TAbiKeyboardLayoutTable): Boolean;
begin
  Result := (Table.Name[0] <> #0) and (Table.CompositionCount <= KeyboardLayoutCompositionCapacity);
end;

{ A loaded table gets the built-in one's characters for FixedKeys. }
procedure KeepFixedKeys(var Table: TAbiKeyboardLayoutTable);
var
  Index: Integer;
begin
  for Index := Low(FixedKeys) to High(FixedKeys) do
    Table.Keys[FixedKeys[Index]] := Tables[BuiltInTable].Keys[FixedKeys[Index]];
end;

function LoadKeyboardLayout(Slot: LongWord; Table: PAbiKeyboardLayoutTable): Boolean;
var
  PreviousLevel: TPriorityLevel;
  Target: LongInt;
begin
  if Slot >= MaximumKeyboardLayoutSlots then
    Exit(False);
  PreviousLevel := AcquireSpinLockAtLevel(LayoutLock, LayoutLockLevel);
  EnsureInitialized;
  if Table = nil then
    SlotTables[Slot] := NoTable
  else
  begin
    Target := FreeTable;
    Tables[Target] := Table^;
    KeepFixedKeys(Tables[Target]);
    Tables[Target].Name[KeyboardLayoutNameCapacity - 1] := #0;
    Tables[Target].Description[KeyboardLayoutDescriptionCapacity - 1] := #0;
    { The active layout reloaded is the new one at once. }
    SlotTables[Slot] := Target;
  end;
  SettleActiveTable;
  ReleaseSpinLock(LayoutLock, PreviousLevel);
  Result := True;
end;

function SelectKeyboardLayout(Name: PChar): Boolean;
var
  PreviousLevel: TPriorityLevel;
  Slot: LongWord;
begin
  Result := False;
  PreviousLevel := AcquireSpinLockAtLevel(LayoutLock, LayoutLockLevel);
  EnsureInitialized;
  if LoadedSlotCount = 0 then
    Result := TextIsEqual(Name, @Tables[BuiltInTable].Name[0])
  else
    for Slot := 0 to MaximumKeyboardLayoutSlots - 1 do
      if (SlotTable(Slot) <> nil) and TextIsEqual(Name, @SlotTable(Slot)^.Name[0]) then
      begin
        ActiveSlot := Slot;
        ActiveTable := SlotTable(Slot);
        Result := True;
        Break;
      end;
  ReleaseSpinLock(LayoutLock, PreviousLevel);
end;

function SelectNextKeyboardLayout: LongWord;
var
  PreviousLevel: TPriorityLevel;
  Step: LongWord;
  Slot: LongWord;
begin
  PreviousLevel := AcquireSpinLockAtLevel(LayoutLock, LayoutLockLevel);
  EnsureInitialized;
  for Step := 1 to MaximumKeyboardLayoutSlots do
  begin
    Slot := (ActiveSlot + Step) mod MaximumKeyboardLayoutSlots;
    if SlotTable(Slot) <> nil then
    begin
      ActiveSlot := Slot;
      ActiveTable := SlotTable(Slot);
      Break;
    end;
  end;
  Result := ActiveSlot;
  ReleaseSpinLock(LayoutLock, PreviousLevel);
end;

function CurrentKeyboardLayoutName: PChar;
begin
  EnsureInitialized;
  Result := @ActiveTable^.Name[0];
end;

function CurrentKeyboardLayoutSlot: LongWord;
begin
  Result := ActiveSlot;
end;

function DescribedTable(Index: Integer): PAbiKeyboardLayoutTable;
begin
  EnsureInitialized;
  if (Index < 0) or (Index >= MaximumKeyboardLayoutSlots) then
    Exit(nil);
  if LoadedSlotCount = 0 then
  begin
    if Index = 0 then
      Exit(@Tables[BuiltInTable]);
    Exit(nil);
  end;
  Result := SlotTable(LongWord(Index));
end;

function KeyboardLayoutName(Index: Integer): PChar;
var
  Table: PAbiKeyboardLayoutTable;
begin
  Table := DescribedTable(Index);
  if Table = nil then
    Exit(nil);
  Result := @Table^.Name[0];
end;

function KeyboardLayoutDescription(Index: Integer): PChar;
var
  Table: PAbiKeyboardLayoutTable;
begin
  Table := DescribedTable(Index);
  if Table = nil then
    Exit(nil);
  Result := @Table^.Description[0];
end;

function LayoutCharacter(Code: Byte; Level: TKeyLevel): LongWord;
begin
  EnsureInitialized;
  if Code > LastLayoutKey then
    Exit(0);
  Result := ActiveTable^.Keys[Code].Levels[Ord(Level)];
end;

function LatinCharacter(Code: Byte): LongWord;
begin
  EnsureInitialized;
  if Code > LastLayoutKey then
    Exit(0);
  Result := Tables[BuiltInTable].Keys[Code].Levels[0];
end;

function ActiveLayoutIsNonLatin: Boolean;
begin
  EnsureInitialized;
  Result := (ActiveTable^.Flags and KeyboardLayoutNonLatin) <> 0;
end;

function KeyIsCapsLockable(Code: Byte; AltGrLevels: Boolean): Boolean;
begin
  EnsureInitialized;
  if Code > LastLayoutKey then
    Exit(False);
  if AltGrLevels then
    Result := (ActiveTable^.Keys[Code].Flags and KeyFlagCapsLockAltGr) <> 0
  else
    Result := (ActiveTable^.Keys[Code].Flags and KeyFlagCapsLock) <> 0;
end;

function ComposeAccent(Accent, Base: LongWord): LongWord;
var
  Table: PAbiKeyboardLayoutTable;
  Index: LongWord;
begin
  EnsureInitialized;
  Table := ActiveTable;
  if Table^.CompositionCount > 0 then
    for Index := 0 to Table^.CompositionCount - 1 do
      if (Table^.Compositions[Index].Accent = Accent) and (Table^.Compositions[Index].Base = Base) then
        Exit(Table^.Compositions[Index].Composed);
  Result := 0;
end;

end.
