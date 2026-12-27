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
  The kernel option virtio_mmio.device=<size>@<baseaddr>:<irq>[:<id>]
  (Linux's drivers/virtio/virtio_mmio.c, vm_cmdline_set), read as Linux
  reads it:

  - <size> by memparse (lib/cmdline.c): a number in C's notation (0x
    hexadecimal, a leading 0 octal, else decimal) and an optional
    suffix K, M, G, T, P or E (either case), each a further shift by
    10 (an overflow saturates);
  - then sscanf's "@%lli:%u%n:%d%n": '@', the base in C's notation (a
    sign allowed), ':', the interrupt in decimal, and optionally ':'
    and the id (decimal, a sign allowed);
  - at least the base and the interrupt, nothing after the last part
    taken, and an interrupt other than 0; else the option is refused
    (-EINVAL).

  A device without an id gets the running id (vm_cmdline_id: from 0,
  one more after each device; an id given sets it).

  Plain Pascal: make virtio-mmio-test runs it on the build machine.
}
unit Drivers.VirtioMmioCommandLine;

{$mode objfpc}
{$pointermath on}

interface

type
  TVirtioMmioCommandLineDevice = record
    Size: QWord;
    Base: QWord;
    Interrupt: LongWord;
    HasId: Boolean;
    Id: LongInt;
  end;

{ Text is one option's value. False if Linux would refuse it. }
function ParseVirtioMmioDevice(Text: PChar; out Device: TVirtioMmioCommandLineDevice): Boolean;
{ memparse: the number at Text with its suffix; Consumed is how many
  characters it took. }
function ParseMemorySize(Text: PChar; out Consumed: LongWord): QWord;

implementation

function DigitValue(Character: Char): LongInt;
begin
  case Character of
    '0'..'9': Result := Ord(Character) - Ord('0');
    'a'..'f': Result := Ord(Character) - Ord('a') + 10;
    'A'..'F': Result := Ord(Character) - Ord('A') + 10;
  else
    Result := 99;
  end;
end;

{ simple_strtoull / strtoull with base 0: Consumed 0 when no digits. }
function ParseUnsignedNumber(Text: PChar; out Consumed: LongWord): QWord;
var
  Radix: LongWord;
  Position: LongWord;
  Digit: LongInt;
  Start: LongWord;
begin
  Result := 0;
  Consumed := 0;
  Position := 0;
  Radix := 10;
  if Text[0] = '0' then
  begin
    if ((Text[1] = 'x') or (Text[1] = 'X')) and (DigitValue(Text[2]) < 16) then
    begin
      Radix := 16;
      Position := 2;
    end
    else
      Radix := 8;
  end;
  Start := Position;
  while True do
  begin
    Digit := DigitValue(Text[Position]);
    if Digit >= LongInt(Radix) then
      Break;
    Result := Result * Radix + QWord(Digit);
    Inc(Position);
  end;
  if Position > Start then
    Consumed := Position
  else if Radix = 8 then
    { "0" alone: one digit. }
    Consumed := 1;
end;

function ParseMemorySize(Text: PChar; out Consumed: LongWord): QWord;
var
  Shift: LongWord;
begin
  Result := ParseUnsignedNumber(Text, Consumed);
  Shift := 0;
  case Text[Consumed] of
    'E', 'e': Shift := 60;
    'P', 'p': Shift := 50;
    'T', 't': Shift := 40;
    'G', 'g': Shift := 30;
    'M', 'm': Shift := 20;
    'K', 'k': Shift := 10;
  end;
  if (Shift <> 0) and (Consumed > 0) then
  begin
    { check_shl_overflow: saturated. }
    if (Result shl Shift) shr Shift <> Result then
      Result := High(QWord)
    else
      Result := Result shl Shift;
    Inc(Consumed);
  end;
end;

{ sscanf's %lli (and %d with Radix10Only): an optional sign, then the
  digits; False when there are none. }
function ScanSignedNumber(Text: PChar; Radix10Only: Boolean; out Value: Int64; out Consumed: LongWord): Boolean;
var
  Negative: Boolean;
  Position: LongWord;
  Digits: LongWord;
  Magnitude: QWord;
  Digit: LongInt;
begin
  Value := 0;
  Consumed := 0;
  Position := 0;
  Negative := False;
  if (Text[0] = '-') or (Text[0] = '+') then
  begin
    Negative := Text[0] = '-';
    Position := 1;
  end;
  if Radix10Only then
  begin
    Magnitude := 0;
    Digits := 0;
    while True do
    begin
      Digit := DigitValue(Text[Position + Digits]);
      if Digit >= 10 then
        Break;
      Magnitude := Magnitude * 10 + QWord(Digit);
      Inc(Digits);
    end;
  end
  else
    Magnitude := ParseUnsignedNumber(Text + Position, Digits);
  if Digits = 0 then
    Exit(False);
  if Negative then
    Value := -Int64(Magnitude)
  else
    Value := Int64(Magnitude);
  Consumed := Position + Digits;
  Result := True;
end;

function ParseVirtioMmioDevice(Text: PChar; out Device: TVirtioMmioCommandLineDevice): Boolean;
var
  Position: LongWord;
  Taken: LongWord;
  Value: Int64;
  Ending: LongWord;
begin
  Device.Size := 0;
  Device.Base := 0;
  Device.Interrupt := 0;
  Device.HasId := False;
  Device.Id := 0;
  Result := False;
  if Text = nil then
    Exit;
  Device.Size := ParseMemorySize(Text, Taken);
  Position := Taken;
  { "@%lli" }
  if Text[Position] <> '@' then
    Exit;
  Inc(Position);
  if not ScanSignedNumber(Text + Position, False, Value, Taken) then
    Exit;
  Device.Base := QWord(Value);
  Inc(Position, Taken);
  { ":%u%n" }
  if Text[Position] <> ':' then
    Exit;
  Inc(Position);
  if not ScanSignedNumber(Text + Position, True, Value, Taken) then
    Exit;
  Device.Interrupt := LongWord(Value);
  Inc(Position, Taken);
  Ending := Position;
  { ":%d%n" }
  if (Text[Position] = ':') and ScanSignedNumber(Text + Position + 1, True, Value, Taken) then
  begin
    Device.HasId := True;
    Device.Id := LongInt(Value);
    Ending := Position + 1 + Taken;
  end;
  Result := (Text[Ending] = #0) and (Device.Interrupt <> 0);
end;

end.
