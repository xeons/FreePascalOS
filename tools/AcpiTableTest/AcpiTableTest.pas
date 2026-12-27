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
  Host test of the ACPI table soundness checks (make acpi-table-test:
  Firmware.AcpiTableChecks): a table whose length does not cover its
  header (0, 35) or is absurd is refused even when its bytes add up,
  a good one passes, a bad checksum fails, and a root table's entry
  count never underflows (an RSDT of length 0 used to count about 2^30
  entries, cut to 128 garbage addresses).

  Prints every failed check and exits with 1 if there was one.
}
program AcpiTableTest;

{$mode objfpc}
{$pointermath on}

uses
  SysUtils,
  Firmware.AcpiTableChecks,
  Firmware.WdatTable;

var
  Failures: Integer = 0;

procedure Check(Condition: Boolean; const What: string);
begin
  if not Condition then
  begin
    WriteLn('ACPI TABLE TEST: failed: ', What);
    Inc(Failures);
  end;
end;

procedure CheckNumber(Actual, Expected: Int64; const What: string);
begin
  Check(Actual = Expected, What + ' is ' + IntToStr(Actual) + ', expected ' + IntToStr(Expected));
end;

{ A table of Length bytes whose checksum byte (9) makes it add up. }
procedure MakeTable(var Table: array of Byte; Length: LongWord);
var
  Index: Integer;
  Sum: Byte;
begin
  FillChar(Table[0], System.Length(Table), 0);
  Table[0] := Ord('T');
  Table[1] := Ord('E');
  Table[2] := Ord('S');
  Table[3] := Ord('T');
  PLongWord(@Table[4])^ := Length;
  Sum := 0;
  for Index := 0 to High(Table) do
    if Index <> 9 then
      Sum := Byte(Sum + Table[Index]);
  Table[9] := Byte(0 - Sum);
end;

procedure TestTables;
var
  Table: array[0..63] of Byte;
begin
  MakeTable(Table, 64);
  Check(AcpiTableIsSound(@Table[0], 64), 'a good table is sound');
  Table[40] := 1;
  Check(not AcpiTableIsSound(@Table[0], 64), 'a bad checksum is refused');
  FillChar(Table, SizeOf(Table), 0);
  Check(not AcpiTableIsSound(@Table[0], 0), 'a table of length 0 is refused (its zero bytes add up)');
  Check(not AcpiTableIsSound(@Table[0], 35), 'a table shorter than its header is refused');
  Check(AcpiTableIsSound(@Table[0], 36), 'a table of just its header (all zeros) adds up');
  Check(not AcpiTableIsSound(@Table[0], $FFFFFFFF), 'an absurd length is refused');
  Check(not AcpiTableIsSound(nil, 64), 'no table is refused');
end;

procedure TestRootEntries;
begin
  CheckNumber(AcpiRootEntryCount(0, 4, 128), 0, 'entries of an RSDT of length 0');
  CheckNumber(AcpiRootEntryCount(20, 8, 128), 0, 'entries of an XSDT shorter than its header');
  CheckNumber(AcpiRootEntryCount(36 + 5 * 8, 8, 128), 5, 'entries of an XSDT with five');
  CheckNumber(AcpiRootEntryCount(36 + 7, 8, 128), 0, 'a partial entry is not one');
  CheckNumber(AcpiRootEntryCount(36 + 1000 * 4, 4, 128), 128, 'entries past the most kept');
  CheckNumber(AcpiRootEntryCount($FFFFFFFF, 4, 128), 0, 'entries of a table of absurd length');
end;

{ WDAT (acpi_watchdog.c, wdat_wdt.c): a table of a QEMU-like TCO's
  actions over a simulated register file. }
var
  Registers: array[0..15] of LongWord;
  Writes: LongInt;

function ReadSimulated(Context: Pointer; constref Entry: TWdatEntry; out Value: LongWord): Boolean;
begin
  Value := Registers[(Entry.Address - $400) div 4];
  Result := Entry.AccessWidth in [1, 2, 3];
end;

function WriteSimulated(Context: Pointer; constref Entry: TWdatEntry; Value: LongWord): Boolean;
begin
  Registers[(Entry.Address - $400) div 4] := Value;
  Inc(Writes);
  Result := Entry.AccessWidth in [1, 2, 3];
end;

procedure PutEntry(var Bytes: array of Byte; Index: Integer; Action, Instruction, Space, Offset: Byte;
  Address: QWord; Value, Mask: LongWord);
var
  Base, Shift: Integer;
begin
  Base := 68 + Index * 24;
  Bytes[Base] := Action;
  Bytes[Base + 1] := Instruction;
  Bytes[Base + 4] := Space;
  Bytes[Base + 5] := 32;
  Bytes[Base + 6] := Offset;
  Bytes[Base + 7] := 3;
  for Shift := 0 to 7 do
    Bytes[Base + 8 + Shift] := Byte(Address shr (Shift * 8));
  for Shift := 0 to 3 do
  begin
    Bytes[Base + 16 + Shift] := Byte(Value shr (Shift * 8));
    Bytes[Base + 20 + Shift] := Byte(Mask shr (Shift * 8));
  end;
end;

procedure TestWdat;
var
  Bytes: array[0..68 + 8 * 24 - 1] of Byte;
  Table: TWdatTable;
  Access: TWdatAccess;
  Value: LongWord;
  Index: Integer;
begin
  for Index := 0 to High(Bytes) do
    Bytes[Index] := 0;
  for Index := 40 to 44 do
    Bytes[Index] := $FF;
  { pci_segment, a u16: 00FFh when no PCI device. }
  Bytes[41] := 0;
  Bytes[48] := 100;                  { 100 ms a count }
  Bytes[52] := $FF; Bytes[53] := 3;  { most 1023 }
  Bytes[56] := 4;                    { least 4 }
  Bytes[60] := WdatFlagEnabled;
  Bytes[64] := 7;
  PutEntry(Bytes, 0, WdatActionReset, WdatWriteValue or WdatPreserveRegister, 1, 0, $400, 1, 1);
  PutEntry(Bytes, 1, WdatActionSetCountdown, WdatWriteCountdown or WdatPreserveRegister, 1, 0, $404, 0, $3FF);
  PutEntry(Bytes, 2, WdatActionGetRunningState, WdatReadValue, 1, 11, $408, 0, 1);
  PutEntry(Bytes, 3, WdatActionSetRunningState, WdatWriteValue or WdatPreserveRegister, 1, 11, $408, 0, 1);
  PutEntry(Bytes, 4, WdatActionSetStoppedState, WdatWriteValue or WdatPreserveRegister, 1, 11, $408, 1, 1);
  PutEntry(Bytes, 5, WdatActionGetStatus, WdatReadValue, 1, 3, $40C, 1, 1);
  PutEntry(Bytes, 6, 40, WdatWriteValue, 1, 0, $40C, 1, 1);
  CheckNumber(Ord(ParseWdatTable(@Bytes[0], 68 + 7 * 24, Table)), Ord(WdatParsed), 'wdat: parsed');
  CheckNumber(Table.Count, 6, 'wdat: the unknown action (40) skipped');
  CheckNumber(Table.TimerPeriodMilliseconds, 100, 'wdat: period');
  CheckNumber(Table.MaximumCount, 1023, 'wdat: most count');
  Access.Context := nil;
  Access.Read := @ReadSimulated;
  Access.Write := @WriteSimulated;
  for Index := 0 to High(Registers) do
    Registers[Index] := 0;
  Registers[1] := $FC00 or 5;
  Check(RunWdatAction(Table, Access, WdatActionSetCountdown, 300, nil) = WdatRunOk, 'wdat: set countdown runs');
  CheckNumber(Registers[1], $FC00 or 300, 'wdat: the countdown written with the other bits kept');
  Registers[2] := $0800;
  Value := 7;
  RunWdatAction(Table, Access, WdatActionGetRunningState, 0, @Value);
  CheckNumber(Value, 0, 'wdat: halted (bit 11 set) is not running');
  RunWdatAction(Table, Access, WdatActionSetRunningState, 0, nil);
  CheckNumber(Registers[2], 0, 'wdat: running clears bit 11');
  RunWdatAction(Table, Access, WdatActionGetRunningState, 0, @Value);
  CheckNumber(Value, 1, 'wdat: now running');
  RunWdatAction(Table, Access, WdatActionSetStoppedState, 0, nil);
  CheckNumber(Registers[2], $0800, 'wdat: stopped sets bit 11');
  Registers[3] := 8;
  RunWdatAction(Table, Access, WdatActionGetStatus, 0, @Value);
  CheckNumber(Value, 1, 'wdat: the boot status read');
  Check(RunWdatAction(Table, Access, WdatActionSetReboot, 0, nil) = WdatRunNotSupported,
    'wdat: an action the table lacks is not supported');
  Check(RunWdatAction(Table, Access, 40, 0, nil) = WdatRunNotSupported, 'wdat: a reserved action');
  { acpi_watchdog_init's and _uses_rtc's refusals. }
  PutEntry(Bytes, 6, WdatActionReset, WdatWriteValue, 1, 0, $71, 1, 1);
  Check(WdatUsesRtc(@Bytes[0], 68 + 7 * 24), 'wdat: an entry at port 71h uses the RTC');
  CheckNumber(Ord(ParseWdatTable(@Bytes[0], 68 + 7 * 24, Table)), Ord(WdatRtcPorts), 'wdat: RTC refused');
  Check(not WdatUsesRtc(@Bytes[0], 68 + 6 * 24), 'wdat: the RTC entry past the length is not read');
  Bytes[64] := 6;
  Bytes[42] := 0;
  CheckNumber(Ord(ParseWdatTable(@Bytes[0], 68 + 6 * 24, Table)), Ord(WdatPciDevice), 'wdat: a PCI device refused');
  Bytes[42] := $FF;
  Bytes[41] := $FF;
  CheckNumber(Ord(ParseWdatTable(@Bytes[0], 68 + 6 * 24, Table)), Ord(WdatPciDevice),
    'wdat: segment FFFFh is not 0xff (a u16)');
  Bytes[41] := 0;
  Bytes[60] := 0;
  CheckNumber(Ord(ParseWdatTable(@Bytes[0], 68 + 6 * 24, Table)), Ord(WdatNotEnabled), 'wdat: not enabled');
  Bytes[60] := 1;
  Bytes[56] := $FF; Bytes[57] := $FF;
  CheckNumber(Ord(ParseWdatTable(@Bytes[0], 68 + 6 * 24, Table)), Ord(WdatBadCounts), 'wdat: least above most');
  Bytes[56] := 4; Bytes[57] := 0;
  Bytes[48] := 0;
  CheckNumber(Ord(ParseWdatTable(@Bytes[0], 68 + 6 * 24, Table)), Ord(WdatBadPeriod), 'wdat: period 0');
  Bytes[48] := 100;
  Bytes[68 + 24 + 4] := 2;
  CheckNumber(Ord(ParseWdatTable(@Bytes[0], 68 + 6 * 24, Table)), Ord(WdatUnsupportedSpace),
    'wdat: an entry in PCI configuration space refused');
  CheckNumber(Ord(ParseWdatTable(@Bytes[0], 68 + 5 * 24, Table)), Ord(WdatTooShort), 'wdat: entries past the length');
end;

begin
  TestTables;
  TestRootEntries;
  TestWdat;
  if Failures > 0 then
  begin
    WriteLn('ACPI TABLE TEST FAILED: ', Failures, ' checks');
    Halt(1);
  end;
  WriteLn('ACPI TABLE TEST PASSED');
end.
