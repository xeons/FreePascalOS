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
  The ACPI Watchdog Action Table (WDAT), as Linux 7.3.7's
  drivers/acpi/acpi_watchdog.c checks it and drivers/watchdog/
  wdat_wdt.c runs its actions. Plain Pascal (tools/AcpiTableTest).

  The table: the 36-byte ACPI header, then header length, PCI segment,
  bus, device and function (segment 00FFh, the rest FFh: not a PCI device, the only kind
  Linux takes), the timer period in ms, the most and least counts, the
  flags (bit 0 enabled, bit 7 stopped in sleep), the entry count; then
  the entries of 28 bytes: action, instruction (bit 7: preserve the
  register's other bits), a generic address (space 0 memory, 1 I/O;
  access width 1 to 3 for 8, 16 and 32 bits), value and mask.

  An action runs every entry with its number in table order: READ_VALUE
  (the register shifted and masked compared with the value: the
  result), READ_COUNTDOWN (the shifted, masked register), WRITE_VALUE
  (the masked value shifted into place), WRITE_COUNTDOWN (the parameter
  likewise); preserving entries read the register and keep the bits
  outside the mask. Unknown actions (34 and up) are skipped as Linux
  skips them; entries in other address spaces too.
}
unit Firmware.WdatTable;

{$mode objfpc}
{$pointermath on}

interface

const
  WdatHeaderBytes = 68;
  WdatEntryBytes = 24;
  WdatFlagEnabled = $01;
  WdatFlagStopped = $80;
  WdatMaximumEntries = 64;

  WdatActionReset = 1;
  WdatActionGetCurrentCountdown = 4;
  WdatActionGetCountdown = 5;
  WdatActionSetCountdown = 6;
  WdatActionGetRunningState = 8;
  WdatActionSetRunningState = 9;
  WdatActionGetStoppedState = 10;
  WdatActionSetStoppedState = 11;
  WdatActionGetReboot = 16;
  WdatActionSetReboot = 17;
  WdatActionGetShutdown = 18;
  WdatActionSetShutdown = 19;
  WdatActionGetStatus = 32;
  WdatActionSetStatus = 33;
  WdatActionReserved = 34;

  WdatReadValue = 0;
  WdatReadCountdown = 1;
  WdatWriteValue = 2;
  WdatWriteCountdown = 3;
  WdatPreserveRegister = $80;

  WdatSpaceMemory = 0;
  WdatSpaceIo = 1;

type
  TWdatEntry = record
    Action: Byte;
    Instruction: Byte;
    SpaceId: Byte;
    BitWidth: Byte;
    BitOffset: Byte;
    AccessWidth: Byte;
    Address: QWord;
    Value: LongWord;
    Mask: LongWord;
  end;

  TWdatTable = record
    TimerPeriodMilliseconds: LongWord;
    MaximumCount: LongWord;
    MinimumCount: LongWord;
    Flags: Byte;
    Count: LongInt;
    Entries: array[0..WdatMaximumEntries - 1] of TWdatEntry;
  end;

  TWdatParse = (
    WdatParsed,
    WdatTooShort,
    WdatNotEnabled,
    { Linux takes only a table that names no PCI device. }
    WdatPciDevice,
    { acpi_watchdog_uses_rtc: an entry at ports 70h to 73h. }
    WdatRtcPorts,
    WdatBadPeriod,
    WdatBadCounts,
    WdatUnsupportedSpace);

  { Read: False for an access width other than 1 to 3. }
  TWdatRead = function(Context: Pointer; constref Entry: TWdatEntry; out Value: LongWord): Boolean;
  TWdatWrite = function(Context: Pointer; constref Entry: TWdatEntry; Value: LongWord): Boolean;

  TWdatAccess = record
    Context: Pointer;
    Read: TWdatRead;
    Write: TWdatWrite;
  end;

  TWdatRun = (WdatRunOk, WdatRunNotSupported, WdatRunFailed);

{ acpi_watchdog_get_wdat and acpi_watchdog_init's checks, then
  wdat_wdt_probe's: Table filled when WdatParsed. }
function ParseWdatTable(Bytes: PByte; Length: LongWord; out Table: TWdatTable): TWdatParse;
{ wdat_wdt_run_action. }
function RunWdatAction(constref Table: TWdatTable; constref Access: TWdatAccess; Action: LongWord;
  Parameter: LongWord; Result_: PLongWord): TWdatRun;
function WdatHasAction(constref Table: TWdatTable; Action: LongWord): Boolean;
{ ACPI_ACCESS_BYTE_WIDTH. }
function WdatAccessBytes(AccessWidth: Byte): LongWord;
function WdatParseText(Value: TWdatParse): PChar;
{ acpi_watchdog_uses_rtc. }
function WdatUsesRtc(Bytes: PByte; Length: LongWord): Boolean;

implementation

function Read32(P: PByte): LongWord;
begin
  Result := LongWord(P[0]) or (LongWord(P[1]) shl 8) or (LongWord(P[2]) shl 16) or (LongWord(P[3]) shl 24);
end;

function Read64(P: PByte): QWord;
begin
  Result := QWord(Read32(P)) or (QWord(Read32(P + 4)) shl 32);
end;

function WdatAccessBytes(AccessWidth: Byte): LongWord;
begin
  if (AccessWidth = 0) or (AccessWidth > 4) then
    Result := 1
  else
    Result := LongWord(1) shl (AccessWidth - 1);
end;

function WdatEntryCount(Bytes: PByte; Length: LongWord): LongWord;
begin
  Result := 0;
  if (Bytes = nil) or (Length < WdatHeaderBytes) then
    Exit;
  Result := Read32(Bytes + 64);
  if (Length - WdatHeaderBytes) div WdatEntryBytes < Result then
    Result := (Length - WdatHeaderBytes) div WdatEntryBytes;
end;

function WdatUsesRtc(Bytes: PByte; Length: LongWord): Boolean;
var
  Index, Count: LongWord;
  Entry: PByte;
  Address: QWord;
begin
  Result := False;
  Count := WdatEntryCount(Bytes, Length);
  Index := 0;
  while Index < Count do
  begin
    Entry := Bytes + WdatHeaderBytes + Index * WdatEntryBytes;
    Address := Read64(Entry + 8);
    if (Entry[4] = WdatSpaceIo) and (Address >= $70) and (Address <= $73) then
      Exit(True);
    Inc(Index);
  end;
end;

function ParseWdatTable(Bytes: PByte; Length: LongWord; out Table: TWdatTable): TWdatParse;
var
  Index, Count: LongWord;
  Entry: PByte;
begin
  Table.Count := 0;
  Table.Flags := 0;
  Table.TimerPeriodMilliseconds := 0;
  Table.MaximumCount := 0;
  Table.MinimumCount := 0;
  if (Bytes = nil) or (Length < WdatHeaderBytes) or
     ((Length - WdatHeaderBytes) div WdatEntryBytes < Read32(Bytes + 64)) then
    Exit(WdatTooShort);
  if WdatUsesRtc(Bytes, Length) then
    Exit(WdatRtcPorts);
  Table.Flags := Bytes[60];
  if (Table.Flags and WdatFlagEnabled) = 0 then
    Exit(WdatNotEnabled);
  { pci_segment is a u16 compared with 0xff: the segment is 00FFh (as
    the Acer's and Asus's Gemini Lake tables have it), not FFFFh. }
  if ((LongWord(Bytes[40]) or (LongWord(Bytes[41]) shl 8)) <> $FF) or (Bytes[42] <> $FF) or
     (Bytes[43] <> $FF) or (Bytes[44] <> $FF) then
    Exit(WdatPciDevice);
  Count := Read32(Bytes + 64);
  Index := 0;
  while Index < Count do
  begin
    Entry := Bytes + WdatHeaderBytes + Index * WdatEntryBytes;
    if (Entry[4] <> WdatSpaceMemory) and (Entry[4] <> WdatSpaceIo) then
      Exit(WdatUnsupportedSpace);
    Inc(Index);
  end;
  Table.TimerPeriodMilliseconds := Read32(Bytes + 48);
  Table.MaximumCount := Read32(Bytes + 52);
  Table.MinimumCount := Read32(Bytes + 56);
  if Table.TimerPeriodMilliseconds < 1 then
    Exit(WdatBadPeriod);
  if Table.MinimumCount > Table.MaximumCount then
    Exit(WdatBadCounts);
  Index := 0;
  while (Index < Count) and (Table.Count < WdatMaximumEntries) do
  begin
    Entry := Bytes + WdatHeaderBytes + Index * WdatEntryBytes;
    Inc(Index);
    { "Skipping unknown action". }
    if Entry[0] >= WdatActionReserved then
      Continue;
    with Table.Entries[Table.Count] do
    begin
      Action := Entry[0];
      Instruction := Entry[1];
      SpaceId := Entry[4];
      BitWidth := Entry[5];
      BitOffset := Entry[6];
      AccessWidth := Entry[7];
      Address := Read64(Entry + 8);
      Value := Read32(Entry + 16);
      Mask := Read32(Entry + 20);
    end;
    Inc(Table.Count);
  end;
  Result := WdatParsed;
end;

function WdatHasAction(constref Table: TWdatTable; Action: LongWord): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to Table.Count - 1 do
    if Table.Entries[Index].Action = Action then
      Exit(True);
  Result := False;
end;

function RunWdatAction(constref Table: TWdatTable; constref Access: TWdatAccess; Action: LongWord;
  Parameter: LongWord; Result_: PLongWord): TWdatRun;
var
  Index: LongInt;
  Entry: TWdatEntry;
  X, Y: LongWord;
  Kind: Byte;
begin
  if (Action >= WdatActionReserved) or not WdatHasAction(Table, Action) then
    Exit(WdatRunNotSupported);
  for Index := 0 to Table.Count - 1 do
  begin
    Entry := Table.Entries[Index];
    if Entry.Action <> Action then
      Continue;
    Kind := Entry.Instruction and not Byte(WdatPreserveRegister);
    case Kind of
      WdatReadValue, WdatReadCountdown:
        begin
          if not Access.Read(Access.Context, Entry, X) then
            Exit(WdatRunFailed);
          X := (X shr Entry.BitOffset) and Entry.Mask;
          if Result_ <> nil then
            if Kind = WdatReadValue then
              Result_^ := Ord(X = Entry.Value)
            else
              Result_^ := X;
        end;
      WdatWriteValue, WdatWriteCountdown:
        begin
          if Kind = WdatWriteValue then
            X := (Entry.Value and Entry.Mask) shl Entry.BitOffset
          else
            X := (Parameter and Entry.Mask) shl Entry.BitOffset;
          if (Entry.Instruction and WdatPreserveRegister) <> 0 then
          begin
            if not Access.Read(Access.Context, Entry, Y) then
              Exit(WdatRunFailed);
            X := X or (Y and not (Entry.Mask shl Entry.BitOffset));
          end;
          if not Access.Write(Access.Context, Entry, X) then
            Exit(WdatRunFailed);
        end;
    else
      { "Unknown instruction". }
      Exit(WdatRunFailed);
    end;
  end;
  Result := WdatRunOk;
end;

function WdatParseText(Value: TWdatParse): PChar;
begin
  case Value of
    WdatParsed: Result := 'parsed';
    WdatTooShort: Result := 'too short for its entries';
    WdatNotEnabled: Result := 'not enabled';
    WdatPciDevice: Result := 'names a PCI device';
    WdatRtcPorts: Result := 'Skipping WDAT on this system because it uses RTC SRAM';
    WdatBadPeriod: Result := 'a timer period below 1 ms';
    WdatBadCounts: Result := 'its least count above its most';
    WdatUnsupportedSpace: Result := 'an entry in an address space other than memory or I/O';
  else
    Result := '?';
  end;
end;

end.
