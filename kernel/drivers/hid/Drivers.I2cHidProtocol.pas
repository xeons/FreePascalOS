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
  The HID over I2C protocol (version 1.0), as bytes: what the host
  writes and what it reads back. Every multi-byte value is little
  endian; a "register" is a 16-bit address the host writes before
  reading or writing at it.

  The HID descriptor (30 bytes), read at the register the device's ACPI
  _DSM gives:

     0 its length (30)          2 version (0100h)
     4 report descriptor length 6 report descriptor register
     8 input register          10 longest input report
    12 output register         14 longest output report
    16 command register        18 data register
    20 vendor id               22 product id
    24 version                 26 reserved (4 bytes)

  Commands are written to the command register: a byte with the report
  type (1 input, 2 output, 3 feature) in bits 4-5 and the report id in
  bits 0-3 (0Fh and a third byte holding the id for ids 15 and up), then
  the opcode: 1 reset, 2 get report, 3 set report, 8 set power (the low
  bits its state: 0 on, 1 sleep). Get report goes on to name the data
  register and reads it back (repeated start): a 16-bit length counting
  itself, then the report (its id first). Set report names the data
  register and writes the length, the id (when there is one) and the
  report.

  Input reports come when the device asks (its interrupt line): a read
  without a register of the longest input length, which holds the
  report's length first (counting itself); a length of 0 says a reset
  finished (or nothing is there).

  Plain Pascal (host tested by tools/TouchpadTest), written from the
  specification.
}
unit Drivers.I2cHidProtocol;

{$mode objfpc}
{$pointermath on}

interface

const
  HidI2cDescriptorLength = 30;
  HidI2cVersion = $0100;

  HidI2cOpcodeReset = 1;
  HidI2cOpcodeGetReport = 2;
  HidI2cOpcodeSetReport = 3;
  HidI2cOpcodeSetPower = 8;

  HidI2cReportInput = 1;
  HidI2cReportOutput = 2;
  HidI2cReportFeature = 3;

  HidI2cPowerOn = 0;
  HidI2cPowerSleep = 1;

  { The longest command these build: register, three command bytes,
    data register, length, id, and a report of up to
    HidI2cMaximumSetReport bytes. }
  HidI2cMaximumSetReport = 64;
  HidI2cCommandCapacity = 2 + 3 + 2 + 2 + 1 + HidI2cMaximumSetReport;

type
  THidI2cDescriptor = record
    DescriptorLength: Word;
    Version: Word;
    ReportDescriptorLength: Word;
    ReportDescriptorRegister: Word;
    InputRegister: Word;
    MaximumInputLength: Word;
    OutputRegister: Word;
    MaximumOutputLength: Word;
    CommandRegister: Word;
    DataRegister: Word;
    VendorId: Word;
    ProductId: Word;
    VersionId: Word;
  end;

  THidI2cInput = (
    { A report (Payload, PayloadLength: its id first, if any). }
    HidI2cInputReport,
    { Length 0: a reset finished, or the device had nothing. }
    HidI2cInputReset,
    { All ones: the line fired with nothing to read. }
    HidI2cInputNothing,
    { A length the buffer cannot hold or shorter than itself. }
    HidI2cInputDamaged);

{ Decodes the descriptor; False if it is short, says another length or
  version, or has no report descriptor. }
function DecodeHidI2cDescriptor(Data: PByte; Length: LongWord; out Descriptor: THidI2cDescriptor): Boolean;
{ The two bytes of a register address. }
function EncodeRegister(Buffer: PByte; Register: Word): LongWord;
{ Command register, command bytes for Opcode on report ReportId of
  ReportType: their length. }
function EncodeCommand(Buffer: PByte; constref Descriptor: THidI2cDescriptor; Opcode, ReportType,
  ReportId: Byte): LongWord;
function EncodeSetPower(Buffer: PByte; constref Descriptor: THidI2cDescriptor; State: Byte): LongWord;
function EncodeReset(Buffer: PByte; constref Descriptor: THidI2cDescriptor): LongWord;
{ Get report: the command, then the data register (read after it). }
function EncodeGetReport(Buffer: PByte; constref Descriptor: THidI2cDescriptor; ReportType,
  ReportId: Byte): LongWord;
{ Set report with Report (Length bytes, its id byte first when ReportId
  is not 0, as a report goes in the descriptor's layout); 0 if Length is
  above HidI2cMaximumSetReport. }
function EncodeSetReport(Buffer: PByte; constref Descriptor: THidI2cDescriptor; ReportType, ReportId: Byte;
  Report: PByte; Length: LongWord): LongWord;
{ What a read of the input register (Length bytes in Data) holds. }
function DecodeInput(Data: PByte; Length: LongWord; out Payload: PByte; out PayloadLength: LongWord): THidI2cInput;

const
  HidVendorElan = $04F3;

{ Whether the device is sent SET_POWER on again after its reset. Not an
  ELAN one (vendor 04F3, every product): Linux's i2c-hid has the quirk
  that power on after the reset breaks ELAN controllers (and that their
  line may fire with nothing to read, which an all-ones length already
  says here). }
function HidI2cPowerOnAfterReset(VendorId: Word): Boolean;

implementation

uses
  Runtime.Memory;

function ReadWord(Data: PByte): Word;
begin
  Result := Data[0] or (Word(Data[1]) shl 8);
end;

procedure PutWord(Buffer: PByte; Value: Word);
begin
  Buffer[0] := Byte(Value);
  Buffer[1] := Byte(Value shr 8);
end;

function DecodeHidI2cDescriptor(Data: PByte; Length: LongWord; out Descriptor: THidI2cDescriptor): Boolean;
begin
  ZeroMemory(@Descriptor, SizeOf(Descriptor));
  if Length < HidI2cDescriptorLength then
    Exit(False);
  Descriptor.DescriptorLength := ReadWord(Data);
  Descriptor.Version := ReadWord(Data + 2);
  Descriptor.ReportDescriptorLength := ReadWord(Data + 4);
  Descriptor.ReportDescriptorRegister := ReadWord(Data + 6);
  Descriptor.InputRegister := ReadWord(Data + 8);
  Descriptor.MaximumInputLength := ReadWord(Data + 10);
  Descriptor.OutputRegister := ReadWord(Data + 12);
  Descriptor.MaximumOutputLength := ReadWord(Data + 14);
  Descriptor.CommandRegister := ReadWord(Data + 16);
  Descriptor.DataRegister := ReadWord(Data + 18);
  Descriptor.VendorId := ReadWord(Data + 20);
  Descriptor.ProductId := ReadWord(Data + 22);
  Descriptor.VersionId := ReadWord(Data + 24);
  Result := (Descriptor.DescriptorLength = HidI2cDescriptorLength) and (Descriptor.Version = HidI2cVersion) and
    (Descriptor.ReportDescriptorLength > 0) and (Descriptor.MaximumInputLength >= 2);
end;

function EncodeRegister(Buffer: PByte; Register: Word): LongWord;
begin
  PutWord(Buffer, Register);
  Result := 2;
end;

function EncodeCommand(Buffer: PByte; constref Descriptor: THidI2cDescriptor; Opcode, ReportType,
  ReportId: Byte): LongWord;
begin
  PutWord(Buffer, Descriptor.CommandRegister);
  if ReportId < $0F then
  begin
    Buffer[2] := ((ReportType and 3) shl 4) or ReportId;
    Buffer[3] := Opcode;
    Result := 4;
  end
  else
  begin
    Buffer[2] := ((ReportType and 3) shl 4) or $0F;
    Buffer[3] := Opcode;
    Buffer[4] := ReportId;
    Result := 5;
  end;
end;

function EncodeSetPower(Buffer: PByte; constref Descriptor: THidI2cDescriptor; State: Byte): LongWord;
begin
  Result := EncodeCommand(Buffer, Descriptor, HidI2cOpcodeSetPower, 0, State and 3);
end;

function EncodeReset(Buffer: PByte; constref Descriptor: THidI2cDescriptor): LongWord;
begin
  Result := EncodeCommand(Buffer, Descriptor, HidI2cOpcodeReset, 0, 0);
end;

function EncodeGetReport(Buffer: PByte; constref Descriptor: THidI2cDescriptor; ReportType,
  ReportId: Byte): LongWord;
begin
  Result := EncodeCommand(Buffer, Descriptor, HidI2cOpcodeGetReport, ReportType, ReportId);
  PutWord(Buffer + Result, Descriptor.DataRegister);
  Inc(Result, 2);
end;

function EncodeSetReport(Buffer: PByte; constref Descriptor: THidI2cDescriptor; ReportType, ReportId: Byte;
  Report: PByte; Length: LongWord): LongWord;
var
  Index: LongWord;
begin
  Result := 0;
  if Length > HidI2cMaximumSetReport then
    Exit;
  Result := EncodeCommand(Buffer, Descriptor, HidI2cOpcodeSetReport, ReportType, ReportId);
  PutWord(Buffer + Result, Descriptor.DataRegister);
  Inc(Result, 2);
  { The length counts itself and the report (its id byte included). }
  PutWord(Buffer + Result, Word(2 + Length));
  Inc(Result, 2);
  Index := 0;
  while Index < Length do
  begin
    Buffer[Result + Index] := Report[Index];
    Inc(Index);
  end;
  Inc(Result, Length);
end;

function DecodeInput(Data: PByte; Length: LongWord; out Payload: PByte; out PayloadLength: LongWord): THidI2cInput;
var
  Size: Word;
begin
  Payload := nil;
  PayloadLength := 0;
  if Length < 2 then
    Exit(HidI2cInputDamaged);
  Size := ReadWord(Data);
  if Size = 0 then
    Exit(HidI2cInputReset);
  if Size = $FFFF then
    Exit(HidI2cInputNothing);
  if (Size < 2) or (Size > Length) then
    Exit(HidI2cInputDamaged);
  Payload := Data + 2;
  PayloadLength := Size - 2;
  if PayloadLength = 0 then
    Exit(HidI2cInputNothing);
  Result := HidI2cInputReport;
end;

function HidI2cPowerOnAfterReset(VendorId: Word): Boolean;
begin
  Result := VendorId <> HidVendorElan;
end;

end.
