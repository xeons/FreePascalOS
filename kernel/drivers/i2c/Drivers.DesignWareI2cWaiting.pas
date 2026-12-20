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
  How long a DesignWare I2C transfer waits, and how (Drivers.Design-
  WareI2cTransfers does the waiting).

  A transfer's bus time is known before it starts: nine clocks a byte
  (eight bits and the acknowledge), the address byte of each part (the
  write, the read after a repeated start) counted too, plus about a
  byte's time for the starts and the stop. A touchpad's input (a 35 byte
  read at 400 kHz) is some 0.9 ms; its report descriptor (658 bytes)
  some 15 ms.

  Without the controller's interrupt the thread polls. A millisecond's
  sleep is no millisecond on every machine (a processor woken from a
  deep idle state by the broadcast timer, or a timer's slack, may make
  it ten): the Framework Laptop 16's touchpad read took 10-11 ms where
  the bus needed 0.9. So the thread spins (CpuRelax) through the
  expected time twice over plus half a millisecond, never longer than
  20 ms in all, and only then sleeps a millisecond at a time.

  With the interrupt, each wait is for the expected time plus 2 ms
  (at least 2 ms, at most 20). An interrupt only counts as missed if it
  was due (its raw status bit set) and its handler did not run during
  the wait: a handler that ran but whose wake-up of the thread came
  late is a slow wake-up, not a dead interrupt (the old check, raw
  status alone, could not tell them apart and gave up on interrupts
  that worked).

  Disabling the controller takes it up to ten bus clocks after the stop
  (the databook's figure): the status is polled with CpuRelax for up to
  a millisecond before the thread sleeps between looks.

  Plain Pascal (host tested by tools/TouchpadTest).
}
unit Drivers.DesignWareI2cWaiting;

{$mode objfpc}

interface

const
  BitsPerByteOnTheBus = 9;
  { Starts, repeated start and stop, about a byte's worth. }
  FramingBytes = 1;
  SpinMarginNanoseconds = 500 * 1000;
  MaximumSpinNanoseconds = 20 * 1000 * 1000;
  MinimumInterruptWaitMilliseconds = 2;
  InterruptWaitMarginMilliseconds = 2;
  MaximumInterruptWaitMilliseconds = 20;
  DisableSpinNanoseconds = 1000 * 1000;

{ The bus time of a write of WriteLength bytes then a read of ReadLength
  at BusHertz (0: 100 kHz). }
function ExpectedTransferNanoseconds(WriteLength, ReadLength, BusHertz: LongWord): QWord;
{ How long a polled transfer spins before it sleeps. }
function PolledSpinNanoseconds(Expected: QWord): QWord;
{ How long one wait for the controller's interrupt lasts. }
function InterruptWaitMilliseconds(Expected: QWord): QWord;
{ After a wait that timed out: the interrupt was due (RawWanted: a raw
  status bit it waited for is set) but its handler did not run
  (HandledBefore = HandledAfter). }
function InterruptWasMissed(HandledBefore, HandledAfter: QWord; RawWanted: Boolean): Boolean;

implementation

const
  NanosecondsPerSecond = 1000000000;
  NanosecondsPerMillisecond = 1000000;
  DefaultBusHertz = 100000;

function ExpectedTransferNanoseconds(WriteLength, ReadLength, BusHertz: LongWord): QWord;
var
  Bytes: QWord;
begin
  if BusHertz = 0 then
    BusHertz := DefaultBusHertz;
  Bytes := QWord(WriteLength) + ReadLength + FramingBytes;
  if WriteLength > 0 then
    Inc(Bytes);
  if ReadLength > 0 then
    Inc(Bytes);
  Result := (Bytes * BitsPerByteOnTheBus * NanosecondsPerSecond + BusHertz - 1) div BusHertz;
end;

function PolledSpinNanoseconds(Expected: QWord): QWord;
begin
  if Expected > MaximumSpinNanoseconds then
    Exit(MaximumSpinNanoseconds);
  Result := 2 * Expected + SpinMarginNanoseconds;
  if Result > MaximumSpinNanoseconds then
    Result := MaximumSpinNanoseconds;
end;

function InterruptWaitMilliseconds(Expected: QWord): QWord;
begin
  Result := (Expected + NanosecondsPerMillisecond - 1) div NanosecondsPerMillisecond + InterruptWaitMarginMilliseconds;
  if Result < MinimumInterruptWaitMilliseconds then
    Result := MinimumInterruptWaitMilliseconds;
  if Result > MaximumInterruptWaitMilliseconds then
    Result := MaximumInterruptWaitMilliseconds;
end;

function InterruptWasMissed(HandledBefore, HandledAfter: QWord; RawWanted: Boolean): Boolean;
begin
  Result := RawWanted and (HandledBefore = HandledAfter);
end;

end.
