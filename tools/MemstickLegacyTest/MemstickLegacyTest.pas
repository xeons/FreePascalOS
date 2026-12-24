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
  Host test of the legacy Memory Stick driver (ms_block): the boot page
  and register encodings on canned bytes, and the whole driver over a
  simulated stick: the boot block search, the disabled-block table and
  the logical-to-physical map with every case msb_ftl_scan settles,
  reads with ECC states, block writes, the write cache and its flush
  time, erase and write failures, read-only sticks, the INT poll's
  timeout, and power cuts at every flash operation of an update with
  the stick consistent afterwards.
}
program MemstickLegacyTest;

{$mode objfpc}
{$pointermath on}

uses
  Drivers.Memstick.Host,
  Drivers.Memstick.Protocol,
  Drivers.Memstick.Core,
  Drivers.Memstick.LegacyFormat,
  Drivers.Memstick.LegacyState,
  Drivers.Memstick.LegacyCommands,
  Drivers.Memstick.LegacyBlock;

var
  Checks: LongInt = 0;
  Failures: LongInt = 0;
  Now: QWord = 0;
  ClockStep: QWord = 0;
  RandomValues: array[0..15] of Word;
  RandomCount: LongInt = 0;
  RandomNext: LongInt = 0;
  Notices: LongInt = 0;
  BugNotices: LongInt = 0;
  LastNotice: PChar = nil;

procedure Check(Condition: Boolean; Name: String);
begin
  Inc(Checks);
  if not Condition then
  begin
    Inc(Failures);
    WriteLn('FAILED: ', Name);
  end;
end;

function TestClock: QWord;
begin
  Now := Now + ClockStep;
  Result := Now;
end;

function TestRandom: Word;
begin
  if RandomCount = 0 then
    Exit(0);
  Result := RandomValues[RandomNext mod RandomCount];
  Inc(RandomNext);
end;

procedure TestNotice(Context: Pointer; Text: PChar; Number, Other: LongInt);
begin
  Inc(Notices);
  LastNotice := Text;
  if (Text[0] = 'B') and (Text[1] = 'U') and (Text[2] = 'G') then
    Inc(BugNotices);
end;

{$include SimulatedStick.inc}

var
  Msb: PMsbCard;

procedure SetRandom(constref Values: array of Word);
var
  Index: LongInt;
begin
  RandomCount := Length(Values);
  RandomNext := 0;
  for Index := 0 to High(Values) do
    RandomValues[Index] := Values[Index];
end;

{ A new driver state over the stick as memstick_check leaves it. }
function NewCard: Integer;
begin
  if Msb = nil then
    New(Msb);
  FillChar(Msb^, SizeOf(Msb^), 0);
  Msb^.Card.Host := @StickHost;
  Msb^.Card.Id := DecodeMemstickId(@Stick.Registers[4]);
  Msb^.Clock := @TestClock;
  Msb^.Random := @TestRandom;
  Msb^.Notice := @TestNotice;
  MsbInvalidateWindow(Msb);
  BugNotices := 0;
  Result := MsbInitializeCard(Msb);
end;

function PageFilled(Block, Page: LongInt; Value: Byte): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to StickPageBytes - 1 do
    if Stick.Flash[Block][Page].Data[Index] <> Value then
      Exit(False);
  Result := True;
end;

function BufferFilled(Buffer: PByte; Count: LongInt; Value: Byte): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to Count - 1 do
    if Buffer[Index] <> Value then
      Exit(False);
  Result := True;
end;

{$include FormatChecks.inc}
{$include ScanChecks.inc}
{$include TransferChecks.inc}
{$include PowerCutChecks.inc}

begin
  Msb := nil;
  TestFormat;
  TestBootAndScan;
  TestReads;
  TestWrites;
  TestCache;
  TestFailures;
  TestReadOnly;
  TestTimerAndStart;
  TestPowerCuts;
  if Failures = 0 then
    WriteLn('MEMSTICK LEGACY TEST PASSED (', Checks, ' checks)')
  else
  begin
    WriteLn('MEMSTICK LEGACY TEST FAILED (', Failures, ' of ', Checks, ' checks)');
    Halt(1);
  end;
end.
