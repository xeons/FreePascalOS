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
  The AMD fusion controller hub's GPIO pin registers (ACPI AMDI0030):
  one 32-bit register per pin, pin N at 4N, laid out as AMD's register
  reference and Linux's pinctrl-amd describe them:

     0-3   debounce timer count      4   debounce timer unit
     5-6   debounce control (0 none, 3 remove glitches)
     7     debounce timer large
     8     level triggered (else edge)
     9-10  active level: 0 high (rising), 1 low (falling), 2 both edges
    11     interrupt enabled (the pin's status is recorded)
    12     interrupt delivered (unmasked: the controller's interrupt fires)
    13-15  wake in S0i3, S3, S4
    16     the pin's level
    22     output value              23  output enabled
    28     interrupt status (write 1 to clear)
    29     wake status (write 1 to clear)

  The debounce time is a count (1-15) of a unit: 61 microseconds (two
  ticks of the 32.768 kHz clock), 244 microseconds, 15.6 milliseconds or
  62.5 milliseconds, the two unit bits choosing.

  Besides the pins: the wake and interrupt master register at FCh (bit
  29 written: end of interrupt, the controller may interrupt again) and
  the interrupt status at 2F8h and 2FCh, bit N saying one of pins 4N to
  4N + 3 has its status set (46 bits).

  Plain Pascal: the bits worked out here are host tested
  (tools/TouchpadTest).
}
unit Drivers.AmdGpioPins;

{$mode objfpc}

interface

const
  AmdGpioWakeInterruptMaster = $FC;
  AmdGpioEndOfInterrupt = LongWord(1) shl 29;
  AmdGpioInterruptStatus0 = $2F8;
  AmdGpioInterruptStatus1 = $2FC;
  AmdGpioStatusGroups = 46;
  AmdGpioPinsPerStatusBit = 4;

  AmdPinDebounceCountMask = $F;
  AmdPinDebounceUnit = LongWord(1) shl 4;
  AmdPinDebounceControlShift = 5;
  AmdPinDebounceControlMask = LongWord(3) shl 5;
  AmdPinDebounceRemoveGlitch = LongWord(3) shl 5;
  AmdPinDebounceLarge = LongWord(1) shl 7;
  AmdPinLevelTriggered = LongWord(1) shl 8;
  AmdPinActiveLevelShift = 9;
  AmdPinActiveLevelMask = LongWord(3) shl 9;
  AmdPinInterruptEnable = LongWord(1) shl 11;
  AmdPinInterruptUnmasked = LongWord(1) shl 12;
  AmdPinWakeMask = LongWord(7) shl 13;
  AmdPinLevel = LongWord(1) shl 16;
  { Linux's OUTPUT_VALUE_OFF and OUTPUT_ENABLE_OFF. }
  AmdPinOutputValue = LongWord(1) shl 22;
  AmdPinOutputEnable = LongWord(1) shl 23;
  AmdPinInterruptStatus = LongWord(1) shl 28;
  AmdPinWakeStatus = LongWord(1) shl 29;
  AmdPinPending = AmdPinInterruptStatus or AmdPinWakeStatus;

  AmdActiveHigh = 0;
  AmdActiveLow = 1;
  AmdActiveBoth = 2;

{ Register with the trigger and polarity set (the interrupt bits
  untouched). Polarity: AmdActive*. }
function WithTrigger(Register: LongWord; LevelTriggered: Boolean; Polarity: LongWord): LongWord;
{ Register with a debounce of about Microseconds (0: none). Times past
  what the timer holds (a second) are cut to the longest it does. }
function WithDebounce(Register: LongWord; Microseconds: LongWord): LongWord;
{ The debounce Register holds, in microseconds (0: none). }
function DebounceMicroseconds(Register: LongWord): LongWord;
{ A pin's register (as it read: Before) connected as an interrupt:
  trigger, polarity and debounce set, its status bits written back as
  1 (cleared), the interrupt enabled, and delivered (unmasked) if
  Unmasked. The output and wake bits are kept. }
function ConnectedPinValue(Before: LongWord; LevelTriggered: Boolean; Polarity, Microseconds: LongWord;
  Unmasked: Boolean): LongWord;
{ A connected pin's register (as it read) given back: its interrupt
  disabled and masked (Linux's amd_gpio_irq_disable), its status bits
  written back as 1 (cleared); trigger, debounce, output and wake kept. }
function DisconnectedPinValue(Register: LongWord): LongWord;

implementation

function WithTrigger(Register: LongWord; LevelTriggered: Boolean; Polarity: LongWord): LongWord;
begin
  Result := Register and not (AmdPinLevelTriggered or AmdPinActiveLevelMask);
  if LevelTriggered then
    Result := Result or AmdPinLevelTriggered;
  if LevelTriggered and (Polarity = AmdActiveBoth) then
    Polarity := AmdActiveLow;
  Result := Result or ((Polarity and 3) shl AmdPinActiveLevelShift);
end;

function WithDebounce(Register: LongWord; Microseconds: LongWord): LongWord;
var
  Count: LongWord;
  UnitBits: LongWord;
begin
  Result := Register and not (AmdPinDebounceCountMask or AmdPinDebounceUnit or AmdPinDebounceLarge or
    AmdPinDebounceControlMask);
  if Microseconds = 0 then
    Exit;
  if Microseconds < 976 then
  begin
    Count := Microseconds div 61;
    UnitBits := 0;
  end
  else if Microseconds < 3900 then
  begin
    Count := Microseconds div 244;
    UnitBits := AmdPinDebounceUnit;
  end
  else if Microseconds < 250000 then
  begin
    Count := Microseconds div 15625;
    UnitBits := AmdPinDebounceLarge;
  end
  else
  begin
    Count := Microseconds div 62500;
    UnitBits := AmdPinDebounceUnit or AmdPinDebounceLarge;
  end;
  if Count = 0 then
    Count := 1;
  if Count > AmdPinDebounceCountMask then
    Count := AmdPinDebounceCountMask;
  Result := Result or Count or UnitBits or AmdPinDebounceRemoveGlitch;
end;

function DebounceMicroseconds(Register: LongWord): LongWord;
var
  Count: LongWord;
begin
  if (Register and AmdPinDebounceControlMask) = 0 then
    Exit(0);
  Count := Register and AmdPinDebounceCountMask;
  case Register and (AmdPinDebounceUnit or AmdPinDebounceLarge) of
    0: Result := Count * 61;
    AmdPinDebounceUnit: Result := Count * 244;
    AmdPinDebounceLarge: Result := Count * 15625;
  else
    Result := Count * 62500;
  end;
end;

function ConnectedPinValue(Before: LongWord; LevelTriggered: Boolean; Polarity, Microseconds: LongWord;
  Unmasked: Boolean): LongWord;
begin
  Result := WithTrigger(Before, LevelTriggered, Polarity);
  Result := WithDebounce(Result, Microseconds);
  Result := Result or AmdPinPending or AmdPinInterruptEnable;
  if Unmasked then
    Result := Result or AmdPinInterruptUnmasked
  else
    Result := Result and not AmdPinInterruptUnmasked;
end;

function DisconnectedPinValue(Register: LongWord): LongWord;
begin
  Result := (Register and not (AmdPinInterruptEnable or AmdPinInterruptUnmasked)) or AmdPinPending;
end;

end.
