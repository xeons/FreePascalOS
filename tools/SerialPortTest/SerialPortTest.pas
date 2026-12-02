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
  Host test of the serial ports' plain logic (make serial-port-test):

  - the byte ring (Drivers.SerialRing): counts, full and empty, bytes in
    the order they came, copies in two pieces across the end of the
    array, positions wrapping at 2^32, and a long run against a simple
    model with random amounts in and out;
  - the settings' QWord (SerialLineSettings): every field round trips,
    bits outside the layout and invalid combinations are refused;
  - the 16550's divisors against the PC table (1.8432 MHz: 115200 is 1,
    9600 is 12, 50 is 2304), the 3 % tolerance, and its line control
    bytes (8N1 is 03h, 7E1 1Ah, 5N1.5 04h, mark and space parity);
  - the PL011's integer and fractional divisors (24 MHz and 48 MHz
    clocks, as QEMU and the Raspberry Pi give) and its line control;
  - the settings as text (Sys.SerialSettingsText): parsing, refusals,
    and formatting back.

  Prints every failed check and exits with 1 if there was one.
}
program SerialPortTest;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Abi.SystemCalls,
  SerialLineSettings,
  Drivers.SerialRing,
  Drivers.UartFormats,
  Sys.SerialSettingsText;

var
  Failures: Integer = 0;

procedure Check(Condition: Boolean; const What: string);
begin
  if not Condition then
  begin
    WriteLn('SERIAL PORT TEST: failed: ', What);
    Inc(Failures);
  end;
end;

procedure CheckNumber(Actual, Expected: QWord; const What: string);
begin
  Check(Actual = Expected, What + ' is ' + IntToStr(Actual) + ', expected ' + IntToStr(Expected));
end;

procedure CheckText(const Actual, Expected, What: string);
begin
  Check(Actual = Expected, What + ' is "' + Actual + '", expected "' + Expected + '"');
end;

{ --- The ring ---------------------------------------------------------- }

procedure TestRingBasics;
var
  Ring: TSerialRing;
  Value: Byte;
  Index: Integer;
begin
  InitializeSerialRing(Ring, 16);
  CheckNumber(Ring.Capacity, 16, 'a ring of 16');
  Check(SerialRingIsEmpty(Ring), 'a new ring is empty');
  Check(not TakeSerialByte(Ring, Value), 'nothing to take from an empty ring');
  for Index := 1 to 16 do
    Check(PutSerialByte(Ring, Index), 'byte ' + IntToStr(Index) + ' goes in');
  Check(SerialRingIsFull(Ring), 'sixteen bytes fill it');
  CheckNumber(SerialRingFree(Ring), 0, 'no room in a full ring');
  Check(not PutSerialByte(Ring, 99), 'a full ring takes no more');
  for Index := 1 to 16 do
    Check(TakeSerialByte(Ring, Value) and (Value = Index), 'byte ' + IntToStr(Index) + ' comes out in order');
  Check(SerialRingIsEmpty(Ring), 'empty again');
  InitializeSerialRing(Ring, 12);
  CheckNumber(Ring.Capacity, MaximumSerialRingCapacity, 'a capacity not a power of two becomes the largest');
  InitializeSerialRing(Ring, SerialTransmitRingCapacity);
  CheckNumber(Ring.Capacity, SerialTransmitRingCapacity, 'the transmit ring''s capacity');
end;

procedure TestRingPieces;
var
  Ring: TSerialRing;
  Source, Destination: array[0..15] of Byte;
  Index: Integer;
begin
  for Index := 0 to 15 do
    Source[Index] := 100 + Index;
  InitializeSerialRing(Ring, 16);
  { Move the positions near the end of the array, so a copy wraps. }
  CheckNumber(PutSerialBytes(Ring, @Source[0], 12), 12, 'twelve bytes in');
  CheckNumber(TakeSerialBytes(Ring, @Destination[0], 12), 12, 'twelve bytes out');
  CheckNumber(PutSerialBytes(Ring, @Source[0], 16), 16, 'sixteen bytes in across the end');
  CheckNumber(PutSerialBytes(Ring, @Source[0], 1), 0, 'none more into a full ring');
  FillChar(Destination, SizeOf(Destination), 0);
  CheckNumber(TakeSerialBytes(Ring, @Destination[0], 20), 16, 'at most what waits comes out');
  for Index := 0 to 15 do
    CheckNumber(Destination[Index], 100 + Index, 'byte ' + IntToStr(Index) + ' across the end');
  ClearSerialRing(Ring);
  CheckNumber(PutSerialBytes(Ring, @Source[0], 5), 5, 'five in');
  ClearSerialRing(Ring);
  Check(SerialRingIsEmpty(Ring), 'clearing empties it');
end;

procedure TestRingWrapAt32Bits;
var
  Ring: TSerialRing;
  Value: Byte;
  Index: Integer;
begin
  InitializeSerialRing(Ring, 16);
  Ring.ReadPosition := High(LongWord) - 4;
  Ring.WritePosition := High(LongWord) - 4;
  for Index := 1 to 10 do
    PutSerialByte(Ring, Index);
  CheckNumber(SerialRingCount(Ring), 10, 'the count across 2^32');
  CheckNumber(SerialRingFree(Ring), 6, 'the room across 2^32');
  for Index := 1 to 10 do
    Check(TakeSerialByte(Ring, Value) and (Value = Index), 'byte ' + IntToStr(Index) + ' across 2^32');
  Check(SerialRingIsEmpty(Ring), 'empty after 2^32');
end;

{ Random amounts in and out against a model: no byte lost, doubled or
  reordered, the counts always right. }
procedure TestRingAgainstModel;
var
  Ring: TSerialRing;
  NextIn, NextOut: LongWord;
  Buffer: array[0..299] of Byte;
  Step, Index: Integer;
  Wanted, Moved, Expected: LongWord;
  Good: Boolean;
begin
  RandSeed := 7;
  InitializeSerialRing(Ring, 256);
  NextIn := 0;
  NextOut := 0;
  Good := True;
  for Step := 1 to 20000 do
  begin
    Wanted := Random(300);
    for Index := 0 to Integer(Wanted) - 1 do
      Buffer[Index] := Byte(NextIn + LongWord(Index));
    Expected := Wanted;
    if Expected > 256 - (NextIn - NextOut) then
      Expected := 256 - (NextIn - NextOut);
    Moved := PutSerialBytes(Ring, @Buffer[0], Wanted);
    Good := Good and (Moved = Expected);
    Inc(NextIn, Moved);
    Wanted := Random(300);
    Moved := TakeSerialBytes(Ring, @Buffer[0], Wanted);
    Expected := Wanted;
    if Expected > NextIn - NextOut then
      Expected := NextIn - NextOut;
    Good := Good and (Moved = Expected);
    for Index := 0 to Integer(Moved) - 1 do
      Good := Good and (Buffer[Index] = Byte(NextOut + LongWord(Index)));
    Inc(NextOut, Moved);
    Good := Good and (SerialRingCount(Ring) = NextIn - NextOut);
  end;
  Check(Good, 'twenty thousand random steps agree with the model');
  Check(NextOut > 1000000, 'the run moved over a million bytes');
end;

{ --- The settings' QWord ------------------------------------------------ }

procedure TestSettingsEncoding;
var
  Settings, Decoded: TSerialLineSettings;
  Value: QWord;
  DataBits, Parity, StopBits, Flow: Byte;
  AllRoundTrip: Boolean;
begin
  GetDefaultSerialSettings(Settings);
  CheckNumber(Settings.BaudRate, 115200, 'the default speed');
  CheckNumber(Settings.DataBits, 8, 'the default data bits');
  Value := EncodeSerialSettings(Settings);
  CheckNumber(Value, QWord(115200) or (QWord(8) shl 32), 'the default settings packed');
  Check(Value < QWord($8000000000000000), 'packed settings are never negative as an Int64');
  AllRoundTrip := True;
  for DataBits := 5 to 8 do
    for Parity := SerialParityNone to SerialParitySpace do
      for StopBits := SerialStopBitsOne to SerialStopBitsTwo do
        for Flow := SerialFlowNone to SerialFlowRtsCts do
        begin
          Settings.BaudRate := 1200 + DataBits * 1000 + Parity;
          Settings.DataBits := DataBits;
          Settings.Parity := Parity;
          Settings.StopBits := StopBits;
          Settings.FlowControl := Flow;
          if not SerialSettingsAreValid(Settings) then
          begin
            AllRoundTrip := AllRoundTrip and (StopBits = SerialStopBitsOneAndHalf) and (DataBits <> 5);
            Continue;
          end;
          AllRoundTrip := AllRoundTrip and DecodeSerialSettings(EncodeSerialSettings(Settings), Decoded) and
            SerialSettingsAreEqual(Settings, Decoded);
        end;
  Check(AllRoundTrip, 'every valid combination round trips (and only 1.5 stop bits without 5 data bits is invalid)');
  GetDefaultSerialSettings(Settings);
  Value := EncodeSerialSettings(Settings);
  Check(not DecodeSerialSettings(Value or (QWord(1) shl 50), Decoded), 'a bit outside the layout is refused');
  Check(not DecodeSerialSettings((Value and not QWord($FFFFFFFF)) or 10, Decoded), 'a speed of 10 is refused');
  Check(not DecodeSerialSettings(QWord(115200) or (QWord(9) shl 32), Decoded), '9 data bits are refused');
  Check(not DecodeSerialSettings(Value or (QWord(5) shl 36), Decoded), 'parity 5 is refused');
  Check(not DecodeSerialSettings(Value or (QWord(3) shl 39), Decoded), 'stop bits 3 are refused');
  Check(not DecodeSerialSettings(Value or (QWord(2) shl 41), Decoded), 'flow control 2 is refused');
  Check(not DecodeSerialSettings(Value or (QWord(SerialStopBitsOneAndHalf) shl 39), Decoded),
    '1.5 stop bits with 8 data bits are refused');
end;

{ --- The 16550 ----------------------------------------------------------- }

procedure CheckDivisor(Baud: LongWord; Expected: Word);
var
  Divisor: Word;
  Actual: LongWord;
begin
  Check(Compute16550Divisor(StandardUartClock, Baud, Divisor, Actual), IntToStr(Baud) + ' baud on a PC');
  CheckNumber(Divisor, Expected, 'the divisor for ' + IntToStr(Baud));
  CheckNumber(Actual, Baud, 'what divisor ' + IntToStr(Expected) + ' gives');
end;

procedure Test16550Divisors;
var
  Divisor: Word;
  Actual: LongWord;
begin
  CheckDivisor(115200, 1);
  CheckDivisor(57600, 2);
  CheckDivisor(38400, 3);
  CheckDivisor(19200, 6);
  CheckDivisor(9600, 12);
  CheckDivisor(2400, 48);
  CheckDivisor(300, 384);
  CheckDivisor(50, 2304);
  Check(not Compute16550Divisor(StandardUartClock, 230400, Divisor, Actual), '230400 is beyond a PC''s UART');
  { 56000 lands on divisor 2 (57600, 2.9 % off); 100000 on 1 (115200,
    15 % off). }
  Check(Compute16550Divisor(StandardUartClock, 56000, Divisor, Actual) and (Divisor = 2), '56000 is close enough to 57600');
  Check(not Compute16550Divisor(StandardUartClock, 100000, Divisor, Actual), '100000 is too far from any divisor');
  { 48 MHz (a DesignWare UART's clock): 115200 lands on 26, 0.16 % off. }
  Check(Compute16550Divisor(48000000, 115200, Divisor, Actual), '115200 from 48 MHz');
  CheckNumber(Divisor, 26, 'the divisor for 115200 from 48 MHz');
  CheckNumber(Actual, 115385, 'what it gives');
  Check(not Compute16550Divisor(0, 9600, Divisor, Actual), 'no divisor without a clock');
  Check(not Compute16550Divisor(StandardUartClock, 1, Divisor, Actual), 'one baud needs more than 16 bits');
  CheckNumber(BaudRateOf16550Divisor(StandardUartClock, 0), 2, 'divisor 0 counts as 65536');
  Check(BaudRateIsClose(100000, 103000), '3 % off is close enough');
  Check(not BaudRateIsClose(100000, 103001), 'more than 3 % is not');
end;

procedure CheckLineControl(const Text: string; Expected: Byte);
var
  Settings: TSerialLineSettings;
  ErrorText: string;
  Value: Byte;
  Decoded: TSerialLineSettings;
begin
  GetDefaultSerialSettings(Settings);
  Check(ParseSerialSettingsText(Text, Settings, ErrorText), Text + ' parses');
  Check(Encode16550LineControl(Settings, Value), Text + ' on a 16550');
  CheckNumber(Value, Expected, 'the 16550''s line control for ' + Text);
  Decoded := Settings;
  Decoded.DataBits := 0;
  Decoded.Parity := 99;
  Decoded.StopBits := 99;
  Decode16550LineControl(Value, Decoded);
  Check(SerialSettingsAreEqual(Settings, Decoded), Text + ' read back from the 16550''s line control');
end;

procedure Test16550LineControl;
var
  Settings: TSerialLineSettings;
  Value: Byte;
begin
  CheckLineControl('8N1', $03);
  CheckLineControl('7E1', $1A);
  CheckLineControl('7O1', $0A);
  CheckLineControl('8N2', $07);
  CheckLineControl('5N1.5', $04);
  CheckLineControl('6N1', $01);
  CheckLineControl('8M1', $2B);
  CheckLineControl('8S1', $3B);
  GetDefaultSerialSettings(Settings);
  Settings.DataBits := 5;
  Settings.StopBits := SerialStopBitsTwo;
  Check(not Encode16550LineControl(Settings, Value), 'a 16550 has no 2 stop bits with 5 data bits');
end;

{ --- The PL011 ------------------------------------------------------------ }

procedure TestPl011;
var
  Divisor: TPl011Divisor;
  Actual: LongWord;
  Settings: TSerialLineSettings;
  Value: LongWord;
  Decoded: TSerialLineSettings;
begin
  { 24 MHz / (16 * 115200) = 13.0208: IBRD 13, FBRD round(0.0208 * 64) = 1. }
  Check(ComputePl011Divisor(24000000, 115200, Divisor, Actual), '115200 from 24 MHz');
  CheckNumber(Divisor.IntegerPart, 13, 'IBRD for 115200 from 24 MHz');
  CheckNumber(Divisor.FractionPart, 1, 'FBRD for 115200 from 24 MHz');
  Check(BaudRateIsClose(115200, Actual), 'and it is close');
  { 48 MHz / (16 * 9600) = 312.5: IBRD 312, FBRD 32. }
  Check(ComputePl011Divisor(48000000, 9600, Divisor, Actual), '9600 from 48 MHz');
  CheckNumber(Divisor.IntegerPart, 312, 'IBRD for 9600 from 48 MHz');
  CheckNumber(Divisor.FractionPart, 32, 'FBRD for 9600 from 48 MHz');
  CheckNumber(Actual, 9600, 'exactly 9600');
  { 3 Mbaud from 48 MHz is divisor 1.0; 4 Mbaud would be below 1. }
  Check(ComputePl011Divisor(48000000, 3000000, Divisor, Actual), '3 Mbaud from 48 MHz');
  CheckNumber(Divisor.IntegerPart, 1, 'IBRD for 3 Mbaud');
  Check(not ComputePl011Divisor(48000000, 4000000, Divisor, Actual), '4 Mbaud is too fast for 48 MHz');
  Check(ComputePl011Divisor(48000000, 50, Divisor, Actual) and (Divisor.IntegerPart = 60000), '50 baud from 48 MHz');
  Check(not ComputePl011Divisor(96000000, 50, Divisor, Actual), '50 baud from 96 MHz needs too large a divisor');
  Check(not ComputePl011Divisor(0, 9600, Divisor, Actual), 'no divisor without a clock');

  GetDefaultSerialSettings(Settings);
  Check(EncodePl011LineControl(Settings, Value), '8N1 on a PL011');
  CheckNumber(Value, $70, 'the PL011''s line control for 8N1 (FIFOs on)');
  Settings.DataBits := 7;
  Settings.Parity := SerialParityEven;
  Settings.StopBits := SerialStopBitsTwo;
  Check(EncodePl011LineControl(Settings, Value), '7E2 on a PL011');
  CheckNumber(Value, $10 or $40 or $02 or $04 or $08, 'the PL011''s line control for 7E2');
  Decoded := Settings;
  Decoded.DataBits := 0;
  DecodePl011LineControl(Value, Decoded);
  Check(SerialSettingsAreEqual(Settings, Decoded), '7E2 read back from the PL011''s line control');
  Settings.Parity := SerialParitySpace;
  Check(EncodePl011LineControl(Settings, Value) and ((Value and $86) = $86), 'space parity: stick, even, enabled');
  Settings.DataBits := 5;
  Settings.StopBits := SerialStopBitsOneAndHalf;
  Check(not EncodePl011LineControl(Settings, Value), 'a PL011 has no 1.5 stop bits');
end;

{ --- Text ------------------------------------------------------------------ }

procedure TestText;
var
  Settings: TSerialLineSettings;
  ErrorText: string;
begin
  GetDefaultSerialSettings(Settings);
  CheckText(FormatSerialSettingsText(Settings), '115200 8N1', 'the default settings as text');
  Check(ParseSerialSettingsText('9600 7e2 rtscts', Settings, ErrorText), '"9600 7e2 rtscts" parses');
  CheckText(FormatSerialSettingsText(Settings), '9600 7E2 rtscts', 'and formats back');
  Check(ParseSerialSettingsText('noflow,  19200', Settings, ErrorText), 'commas and order do not matter');
  CheckText(FormatSerialSettingsText(Settings), '19200 7E2', 'only what was named changed');
  Check(ParseSerialSettingsText('5S1.5', Settings, ErrorText), '1.5 stop bits with 5 data bits');
  CheckText(FormatSerialFrameText(Settings), '5S1.5', 'the frame as text');
  Check(not ParseSerialSettingsText('8n1.5', Settings, ErrorText), '1.5 stop bits with 8 data bits are refused');
  CheckText(FormatSerialFrameText(Settings), '5S1.5', 'a refusal changes nothing');
  Check(not ParseSerialSettingsText('fast', Settings, ErrorText), 'an unknown word is refused');
  Check(Pos('fast', ErrorText) > 0, 'the refusal names the word');
  Check(not ParseSerialSettingsText('9X1', Settings, ErrorText), 'parity X is refused');
  Check(not ParseSerialSettingsText('10', Settings, ErrorText), 'a speed of 10 is refused');
  Check(ParseSerialSettingsText('', Settings, ErrorText), 'nothing changes nothing');
  CheckText(SerialModemStatusText(SerialModemDtr or SerialModemCts or SerialModemCarrier),
    'DTR -RTS CTS -DSR -RI DCD', 'the modem lines as text');
  CheckText(SerialErrorsText(0), 'none', 'no errors as text');
  CheckText(SerialErrorsText(SerialErrorOverrun or SerialErrorBufferFull), 'overrun buffer-full', 'errors as text');
  CheckText(SerialKindText(SerialKindPl011), 'PL011', 'a kind as text');
end;

begin
  TestRingBasics;
  TestRingPieces;
  TestRingWrapAt32Bits;
  TestRingAgainstModel;
  TestSettingsEncoding;
  Test16550Divisors;
  Test16550LineControl;
  TestPl011;
  TestText;
  if Failures > 0 then
  begin
    WriteLn('SERIAL PORT TEST FAILED: ', Failures, ' checks');
    Halt(1);
  end;
  WriteLn('SERIAL PORT TEST PASSED');
end.
