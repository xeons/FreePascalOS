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
  A line's settings in the registers of the two UARTs driven: their baud
  rate divisors and line control values.

  - The 16550 divides its clock (1.8432 MHz on a PC) by 16 and by a
    16-bit divisor: 115200 baud is divisor 1 there.
  - The PL011 divides its clock by 16 and by a divisor with a 6-bit
    fraction (IBRD.FBRD, in 64ths).

  A speed is made only if the nearest divisor lands within 3 % of it
  (UARTs on either end tolerate about that much between them). Plain
  Pascal, checked on the host (make serial-port-test).
}
unit Drivers.UartFormats;

{$mode objfpc}

interface

uses
  SerialLineSettings;

const
  { The PC's UART clock. }
  StandardUartClock = 1843200;
  { What a speed may be off by, in thousandths. }
  BaudToleranceThousandths = 30;

  { 16550 line control register bits. }
  Uart16550WordLength5 = $00;
  Uart16550WordLength6 = $01;
  Uart16550WordLength7 = $02;
  Uart16550WordLength8 = $03;
  { 1.5 stop bits with 5 data bits, 2 otherwise. }
  Uart16550ExtraStopBit = $04;
  Uart16550ParityEnable = $08;
  Uart16550EvenParity = $10;
  Uart16550StickParity = $20;
  Uart16550Break = $40;
  Uart16550DivisorLatch = $80;

  { PL011 line control register (UARTLCR_H) bits. }
  Pl011Break = $01;
  Pl011ParityEnable = $02;
  Pl011EvenParity = $04;
  Pl011TwoStopBits = $08;
  Pl011FifoEnable = $10;
  Pl011WordLengthShift = 5;
  Pl011StickParity = $80;

type
  TPl011Divisor = record
    { UARTIBRD: 1 to 65535. }
    IntegerPart: LongWord;
    { UARTFBRD: 64ths, 0 to 63 (0 when IntegerPart is 65535). }
    FractionPart: LongWord;
  end;

{ True if Actual is within the tolerance of Wanted. }
function BaudRateIsClose(Wanted, Actual: QWord): Boolean;

{ The 16550 divisor for BaudRate from Clock (Hz); False if none lands
  close enough. ActualBaudRate is what the divisor gives. }
function Compute16550Divisor(Clock, BaudRate: LongWord; out Divisor: Word; out ActualBaudRate: LongWord): Boolean;
{ What a 16550 divisor gives (Divisor 0 counts as 65536). }
function BaudRateOf16550Divisor(Clock: LongWord; Divisor: Word): LongWord;
{ The line control register value for Settings (word length, stop bits,
  parity; break and divisor latch clear); False if the 16550 has no such
  format (2 stop bits with 5 data bits). }
function Encode16550LineControl(constref Settings: TSerialLineSettings; out Value: Byte): Boolean;
{ Data bits, parity and stop bits from a line control value. }
procedure Decode16550LineControl(Value: Byte; var Settings: TSerialLineSettings);

function ComputePl011Divisor(Clock, BaudRate: LongWord; out Divisor: TPl011Divisor;
  out ActualBaudRate: LongWord): Boolean;
function BaudRateOfPl011Divisor(Clock: LongWord; constref Divisor: TPl011Divisor): LongWord;
{ UARTLCR_H for Settings with the FIFOs on; False for 1.5 stop bits,
  which the PL011 does not have. }
function EncodePl011LineControl(constref Settings: TSerialLineSettings; out Value: LongWord): Boolean;
procedure DecodePl011LineControl(Value: LongWord; var Settings: TSerialLineSettings);

implementation

uses
  Abi.SystemCalls;

function BaudRateIsClose(Wanted, Actual: QWord): Boolean;
var
  Difference: QWord;
begin
  if Actual > Wanted then
    Difference := Actual - Wanted
  else
    Difference := Wanted - Actual;
  Result := Difference * 1000 <= Wanted * BaudToleranceThousandths;
end;

{ Numerator / Denominator, rounded to the nearest. }
function DivideRounded(Numerator, Denominator: QWord): QWord;
begin
  Result := (Numerator + Denominator div 2) div Denominator;
end;

function BaudRateOf16550Divisor(Clock: LongWord; Divisor: Word): LongWord;
var
  Steps: QWord;
begin
  Steps := Divisor;
  if Steps = 0 then
    Steps := 65536;
  Result := LongWord(DivideRounded(Clock, 16 * Steps));
end;

function Compute16550Divisor(Clock, BaudRate: LongWord; out Divisor: Word; out ActualBaudRate: LongWord): Boolean;
var
  Exact: QWord;
begin
  Divisor := 0;
  ActualBaudRate := 0;
  if (Clock = 0) or (BaudRate = 0) then
    Exit(False);
  Exact := DivideRounded(Clock, 16 * QWord(BaudRate));
  if Exact = 0 then
    Exact := 1;
  if Exact > $FFFF then
    Exit(False);
  Divisor := Word(Exact);
  ActualBaudRate := BaudRateOf16550Divisor(Clock, Divisor);
  Result := BaudRateIsClose(BaudRate, ActualBaudRate);
end;

function Encode16550LineControl(constref Settings: TSerialLineSettings; out Value: Byte): Boolean;
begin
  Value := 0;
  if not SerialSettingsAreValid(Settings) then
    Exit(False);
  if (Settings.StopBits = SerialStopBitsTwo) and (Settings.DataBits = 5) then
    Exit(False);
  Value := Settings.DataBits - 5;
  if Settings.StopBits <> SerialStopBitsOne then
    Value := Value or Uart16550ExtraStopBit;
  case Settings.Parity of
    SerialParityOdd:
      Value := Value or Uart16550ParityEnable;
    SerialParityEven:
      Value := Value or Uart16550ParityEnable or Uart16550EvenParity;
    SerialParityMark:
      Value := Value or Uart16550ParityEnable or Uart16550StickParity;
    SerialParitySpace:
      Value := Value or Uart16550ParityEnable or Uart16550StickParity or Uart16550EvenParity;
  end;
  Result := True;
end;

function ParityOfBits(Enabled, Even, Stick: Boolean): Byte;
begin
  if not Enabled then
    Result := SerialParityNone
  else if Stick and Even then
    Result := SerialParitySpace
  else if Stick then
    Result := SerialParityMark
  else if Even then
    Result := SerialParityEven
  else
    Result := SerialParityOdd;
end;

procedure Decode16550LineControl(Value: Byte; var Settings: TSerialLineSettings);
begin
  Settings.DataBits := (Value and $03) + 5;
  if (Value and Uart16550ExtraStopBit) = 0 then
    Settings.StopBits := SerialStopBitsOne
  else if Settings.DataBits = 5 then
    Settings.StopBits := SerialStopBitsOneAndHalf
  else
    Settings.StopBits := SerialStopBitsTwo;
  Settings.Parity := ParityOfBits((Value and Uart16550ParityEnable) <> 0, (Value and Uart16550EvenParity) <> 0,
    (Value and Uart16550StickParity) <> 0);
end;

function BaudRateOfPl011Divisor(Clock: LongWord; constref Divisor: TPl011Divisor): LongWord;
var
  Sixtyfourths: QWord;
begin
  { Clock / (16 * (IBRD + FBRD / 64)) = Clock * 4 / (IBRD * 64 + FBRD). }
  Sixtyfourths := QWord(Divisor.IntegerPart) * 64 + Divisor.FractionPart;
  if Sixtyfourths = 0 then
    Exit(0);
  Result := LongWord(DivideRounded(QWord(Clock) * 4, Sixtyfourths));
end;

function ComputePl011Divisor(Clock, BaudRate: LongWord; out Divisor: TPl011Divisor;
  out ActualBaudRate: LongWord): Boolean;
var
  Sixtyfourths: QWord;
begin
  Divisor.IntegerPart := 0;
  Divisor.FractionPart := 0;
  ActualBaudRate := 0;
  if (Clock = 0) or (BaudRate = 0) then
    Exit(False);
  Sixtyfourths := DivideRounded(QWord(Clock) * 4, BaudRate);
  { The divisor must be at least 1 and at most 65535 (with no fraction). }
  if (Sixtyfourths < 64) or (Sixtyfourths > QWord($FFFF) * 64) then
    Exit(False);
  Divisor.IntegerPart := LongWord(Sixtyfourths shr 6);
  Divisor.FractionPart := LongWord(Sixtyfourths and 63);
  ActualBaudRate := BaudRateOfPl011Divisor(Clock, Divisor);
  Result := BaudRateIsClose(BaudRate, ActualBaudRate);
end;

function EncodePl011LineControl(constref Settings: TSerialLineSettings; out Value: LongWord): Boolean;
begin
  Value := 0;
  if not SerialSettingsAreValid(Settings) or (Settings.StopBits = SerialStopBitsOneAndHalf) then
    Exit(False);
  Value := Pl011FifoEnable or (LongWord(Settings.DataBits - 5) shl Pl011WordLengthShift);
  if Settings.StopBits = SerialStopBitsTwo then
    Value := Value or Pl011TwoStopBits;
  case Settings.Parity of
    SerialParityOdd:
      Value := Value or Pl011ParityEnable;
    SerialParityEven:
      Value := Value or Pl011ParityEnable or Pl011EvenParity;
    SerialParityMark:
      Value := Value or Pl011ParityEnable or Pl011StickParity;
    SerialParitySpace:
      Value := Value or Pl011ParityEnable or Pl011StickParity or Pl011EvenParity;
  end;
  Result := True;
end;

procedure DecodePl011LineControl(Value: LongWord; var Settings: TSerialLineSettings);
begin
  Settings.DataBits := ((Value shr Pl011WordLengthShift) and $03) + 5;
  if (Value and Pl011TwoStopBits) <> 0 then
    Settings.StopBits := SerialStopBitsTwo
  else
    Settings.StopBits := SerialStopBitsOne;
  Settings.Parity := ParityOfBits((Value and Pl011ParityEnable) <> 0, (Value and Pl011EvenParity) <> 0,
    (Value and Pl011StickParity) <> 0);
end;

end.
