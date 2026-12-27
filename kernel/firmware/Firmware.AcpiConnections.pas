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
  The connection resources of an ACPI resource template (ACPI 6.5,
  6.4.3.8.2): a device's GPIO lines (GpioInt, GpioIo) and its place on a
  serial bus (I2cSerialBusV2), each naming the controller it goes
  through by its namespace path (the resource source: "\_SB.GPIO",
  "\_SB.I2CA").

  GPIO connection descriptor (large item 8Ch, ACPI 6.5 table 6.56),
  offsets from the descriptor's first byte (ACPICA's AML_RESOURCE_GPIO):

     3  revision            4  connection type (0 interrupt, 1 I/O)
     5-6  general flags     7-8  interrupt and I/O flags: bit 0 edge
                                 (else level), bits 1-2 polarity (0
                                 active high, 1 active low, 2 both),
                                 bit 3 shared, bit 4 wake capable
     9  pin configuration  10-11 output drive strength
    12-13 debounce timeout (hundredths of a millisecond)
    14-15 pin table offset 16 resource source index
    17-18 resource source name offset
    19-20 vendor data offset, 21-22 its length; 23 onwards the pin
          table (iasl puts it there), the name and the vendor data

  The pins are words from the pin table offset up to the resource
  source's name. (Until December 2026 the decoder read the connection
  type as a word, every later field one byte late: a real GpioInt, whose
  general flags say "consumer", was taken for an I/O line with its
  offsets out of range and dropped; the host test's tables had the same
  mistake. The Framework Laptop 16's touchpad was polled for it.)

  Serial bus connection descriptor (large item 8Eh):

     3  revision            4  resource source index
     5  bus type (1 I2C)    6  general flags (bit 0: the device is the
                               controller's target, not initiating)
     7-8 type specific flags (I2C: bit 0, ten-bit addressing)
     9  type specific revision
    10-11 type data length (I2C: 6 and any vendor data)
    12-15 connection speed (hertz), 16-17 the device's address
    then vendor data; the resource source's name at 12 + type data
    length, up to the descriptor's end.

  Plain Pascal (host tested by tools/AcpiDeviceTest).
}
unit Firmware.AcpiConnections;

{$mode objfpc}
{$pointermath on}

interface

const
  AcpiSourceLength = 64;
  MaximumGpioPins = 4;

  { TAcpiGpioConnection.Polarity }
  GpioActiveHigh = 0;
  GpioActiveLow = 1;
  GpioActiveBoth = 2;

  { TAcpiGpioConnection.PinConfiguration }
  GpioPullDefault = 0;
  GpioPullUp = 1;
  GpioPullDown = 2;
  GpioPullNone = 3;

  SerialBusI2c = 1;
  SerialBusSpi = 2;
  SerialBusUart = 3;

  { TAcpiGpioConnection.IoRestriction (ACPI 6.5, 6.4.3.8.1). }
  AcpiGpioIoNone = 0;
  AcpiGpioIoInputOnly = 1;
  AcpiGpioIoOutputOnly = 2;
  AcpiGpioIoNoneAndPreserve = 3;

type
  TAcpiSourceText = array[0..AcpiSourceLength - 1] of Char;

  TAcpiGpioConnection = record
    { An interrupt (GpioInt) rather than an I/O line (GpioIo). }
    IsInterrupt: Boolean;
    LevelTriggered: Boolean;
    Polarity: Byte;
    Shared: Boolean;
    WakeCapable: Boolean;
    PinConfiguration: Byte;
    { GpioIo's IoRestriction (AcpiGpioIo*): what the line may be. }
    IoRestriction: Byte;
    { Hundredths of a millisecond. }
    DebounceTimeout: Word;
    PinCount: Integer;
    Pins: array[0..MaximumGpioPins - 1] of Word;
    { The GPIO controller's path, as written ("\_SB.GPIO"). }
    Source: TAcpiSourceText;
  end;
  PAcpiGpioConnection = ^TAcpiGpioConnection;

  TAcpiSerialBusConnection = record
    BusType: Byte;
    { The device is the controller's target (it does not start
      transfers itself). }
    ControllerInitiated: Boolean;
    TenBitAddressing: Boolean;
    { Hertz. }
    Speed: LongWord;
    Address: Word;
    Source: TAcpiSourceText;
  end;
  PAcpiSerialBusConnection = ^TAcpiSerialBusConnection;

{ Decode a GPIO connection descriptor (Descriptor: its first byte, the
  tag; Length: all of it). False if it is cut short. }
function DecodeGpioConnection(Descriptor: PByte; Length: LongWord; out Connection: TAcpiGpioConnection): Boolean;
{ Decode a serial bus connection descriptor; False if it is cut short. }
function DecodeSerialBusConnection(Descriptor: PByte; Length: LongWord;
  out Connection: TAcpiSerialBusConnection): Boolean;

implementation

uses
  Runtime.Memory;

const
  GpioMinimumLength = 23;
  SerialBusMinimumLength = 18;

function ReadWord(Data: PByte): Word;
begin
  Result := Data[0] or (Word(Data[1]) shl 8);
end;

{ The zero-terminated name from Offset to the descriptor's end. }
procedure ReadSource(Descriptor: PByte; Length, Offset: LongWord; var Source: TAcpiSourceText);
var
  Index: LongWord;
begin
  ZeroMemory(@Source, SizeOf(Source));
  Index := 0;
  while (Offset + Index < Length) and (Index < AcpiSourceLength - 1) and (Descriptor[Offset + Index] <> 0) do
  begin
    Source[Index] := Char(Descriptor[Offset + Index]);
    Inc(Index);
  end;
end;

function DecodeGpioConnection(Descriptor: PByte; Length: LongWord; out Connection: TAcpiGpioConnection): Boolean;
var
  Flags: Word;
  PinTable: LongWord;
  SourceName: LongWord;
  Pin: LongWord;
begin
  ZeroMemory(@Connection, SizeOf(Connection));
  if Length < GpioMinimumLength then
    Exit(False);
  Connection.IsInterrupt := Descriptor[4] = 0;
  Flags := ReadWord(Descriptor + 7);
  if Connection.IsInterrupt then
  begin
    Connection.LevelTriggered := (Flags and 1) = 0;
    Connection.Polarity := (Flags shr 1) and 3;
    Connection.WakeCapable := (Flags and $10) <> 0;
  end;
  if not Connection.IsInterrupt then
    Connection.IoRestriction := Flags and 3;
  Connection.Shared := (Flags and 8) <> 0;
  Connection.PinConfiguration := Descriptor[9];
  Connection.DebounceTimeout := ReadWord(Descriptor + 12);
  PinTable := ReadWord(Descriptor + 14);
  SourceName := ReadWord(Descriptor + 17);
  if (PinTable > Length) or (SourceName > Length) or (SourceName < PinTable) then
    Exit(False);
  Pin := PinTable;
  while (Pin + 2 <= SourceName) and (Connection.PinCount < MaximumGpioPins) do
  begin
    Connection.Pins[Connection.PinCount] := ReadWord(Descriptor + Pin);
    Inc(Connection.PinCount);
    Inc(Pin, 2);
  end;
  ReadSource(Descriptor, Length, SourceName, Connection.Source);
  Result := Connection.PinCount > 0;
end;

function DecodeSerialBusConnection(Descriptor: PByte; Length: LongWord;
  out Connection: TAcpiSerialBusConnection): Boolean;
var
  TypeDataLength: LongWord;
begin
  ZeroMemory(@Connection, SizeOf(Connection));
  if Length < SerialBusMinimumLength then
    Exit(False);
  Connection.BusType := Descriptor[5];
  Connection.ControllerInitiated := (Descriptor[6] and 1) = 0;
  Connection.TenBitAddressing := (ReadWord(Descriptor + 7) and 1) <> 0;
  TypeDataLength := ReadWord(Descriptor + 10);
  Connection.Speed := ReadWord(Descriptor + 12) or (LongWord(ReadWord(Descriptor + 14)) shl 16);
  Connection.Address := ReadWord(Descriptor + 16);
  if 12 + TypeDataLength > Length then
    Exit(False);
  ReadSource(Descriptor, Length, 12 + TypeDataLength, Connection.Source);
  Result := True;
end;

end.
