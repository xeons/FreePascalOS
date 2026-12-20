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
  A router's DROM (device ROM): who made the device and what it is.

  The layout (USB4 specification 9.2; Thunderbolt 3 DROMs are the same
  with a longer header):

    byte 0       CRC-8 of the UID (bytes 1-8)
    bytes 1-8    UID
    bytes 9-12   CRC-32C of the data: data length bytes from byte 13
    byte 13      revision: 1 Thunderbolt 3, 3 USB4
    bytes 14-15  data length (bits 11:0)
    bytes 16-21  Thunderbolt 3 only: vendor id, model id, model
                 revision, EEPROM revision
    entries      from byte 16 (USB4) or 22 (Thunderbolt 3) to the end:
                 byte 0 the entry's length (with its 2 header bytes),
                 byte 1 its index (bits 5:0), "adapter disabled" (6)
                 and type (7: 0 generic, 1 adapter)

  Generic entries: 1 the vendor's name, 2 the device's name (text), 9
  the USB4 product descriptor (bcdUSBSpec, idVendor, idProduct, ...).
  Adapter entries say which adapters are lanes of one port.

  The image is the device's: every length is checked against the
  buffer, a bad CRC is reported (as Linux does, the entries are still
  read when only the data CRC is wrong), names are cut at the capacity.

  Plain Pascal, host tested (make usb4-test).
}
unit Usb4.Drom;

{$mode objfpc}
{$pointermath on}

interface

const
  DromDataStart = 13;
  DromThunderboltHeaderSize = 22;
  DromUsb4HeaderSize = 16;
  DromRevisionThunderbolt = 1;
  DromRevisionUsb4 = 3;
  DromNameCapacity = 48;
  DromMaximumBytes = DromDataStart + $FFF;

  DromEntryVendorName = 1;
  DromEntryDeviceName = 2;
  DromEntryProductDescriptor = 9;

type
  TDromParseResult = (DromParsed, DromTooShort, DromSizeMismatch, DromEntryOverrun);

  TDromInformation = record
    Revision: Byte;
    Uid: QWord;
    UidChecksumGood: Boolean;
    DataChecksumGood: Boolean;
    VendorName: array[0..DromNameCapacity - 1] of Char;
    DeviceName: array[0..DromNameCapacity - 1] of Char;
    VendorId: Word;
    ProductId: Word;
    EntryCount: Integer;
  end;

{ The size of the whole DROM from its first 16 bytes (Header), so the
  caller knows how much to read. 0 if the header makes no sense. }
function DromSizeFromHeader(Header: PByte; HeaderBytes: Integer): Integer;
function ParseDrom(Image: PByte; ImageBytes: Integer; out Information: TDromInformation): TDromParseResult;
function DromParseResultName(Value: TDromParseResult): PChar;

implementation

uses
  Runtime.Memory,
  Usb4.Checksums;

function ReadWord(Data: PByte): Word;
begin
  Result := Word(Data[0]) or (Word(Data[1]) shl 8);
end;

function ReadLongWord(Data: PByte): LongWord;
begin
  Result := LongWord(Data[0]) or (LongWord(Data[1]) shl 8) or (LongWord(Data[2]) shl 16) or
    (LongWord(Data[3]) shl 24);
end;

function DromSizeFromHeader(Header: PByte; HeaderBytes: Integer): Integer;
begin
  Result := 0;
  if HeaderBytes < DromUsb4HeaderSize then
    Exit;
  Result := (ReadWord(Header + 14) and $FFF) + DromDataStart;
  if Result < DromUsb4HeaderSize then
    Result := 0;
end;

procedure CopyName(var Target: array of Char; Source: PByte; Length: Integer);
var
  Index: Integer;
  Count: Integer;
begin
  Count := 0;
  for Index := 0 to Length - 1 do
  begin
    if Source[Index] = 0 then
      Break;
    if Count >= High(Target) then
      Break;
    { Only printable text: a device's name goes to the log and the
      control panel. }
    if (Source[Index] >= $20) and (Source[Index] < $7F) then
      Target[Count] := Char(Source[Index])
    else
      Target[Count] := '?';
    Inc(Count);
  end;
  Target[Count] := #0;
end;

function ParseDrom(Image: PByte; ImageBytes: Integer; out Information: TDromInformation): TDromParseResult;
var
  DataLength: Integer;
  Size: Integer;
  Position: Integer;
  HeaderSize: Integer;
  EntryLength: Integer;
  EntryIndex: Integer;
  IsAdapterEntry: Boolean;
begin
  ZeroMemory(@Information, SizeOf(Information));
  if (Image = nil) or (ImageBytes < DromUsb4HeaderSize) then
    Exit(DromTooShort);
  DataLength := ReadWord(Image + 14) and $FFF;
  Size := DataLength + DromDataStart;
  if Size > ImageBytes then
    Exit(DromSizeMismatch);
  Information.Revision := Image[13];
  Information.Uid := QWord(ReadLongWord(Image + 1)) or (QWord(ReadLongWord(Image + 5)) shl 32);
  Information.UidChecksumGood := DromCrc8(Image + 1, 8) = Image[0];
  Information.DataChecksumGood := Crc32c(Image + DromDataStart, DataLength) = ReadLongWord(Image + 9);
  if Information.Revision = DromRevisionUsb4 then
    HeaderSize := DromUsb4HeaderSize
  else
  begin
    HeaderSize := DromThunderboltHeaderSize;
    if Size < HeaderSize then
      Exit(DromTooShort);
    Information.VendorId := ReadWord(Image + 16);
    Information.ProductId := ReadWord(Image + 18);
  end;
  Position := HeaderSize;
  while Position < Size do
  begin
    if Size - Position < 2 then
      Exit(DromEntryOverrun);
    EntryLength := Image[Position];
    if (EntryLength < 2) or (EntryLength > Size - Position) then
      Exit(DromEntryOverrun);
    EntryIndex := Image[Position + 1] and $3F;
    IsAdapterEntry := (Image[Position + 1] and $80) <> 0;
    if not IsAdapterEntry then
      case EntryIndex of
        DromEntryVendorName:
          CopyName(Information.VendorName, Image + Position + 2, EntryLength - 2);
        DromEntryDeviceName:
          CopyName(Information.DeviceName, Image + Position + 2, EntryLength - 2);
        DromEntryProductDescriptor:
          { bcdUSBSpec, idVendor, idProduct after the header. }
          if (EntryLength >= 8) and (Information.VendorId = 0) and (Information.ProductId = 0) then
          begin
            Information.VendorId := ReadWord(Image + Position + 4);
            Information.ProductId := ReadWord(Image + Position + 6);
          end;
      end;
    Inc(Information.EntryCount);
    Inc(Position, EntryLength);
  end;
  Result := DromParsed;
end;

function DromParseResultName(Value: TDromParseResult): PChar;
begin
  case Value of
    DromParsed: Result := 'parsed';
    DromTooShort: Result := 'too short';
    DromSizeMismatch: Result := 'shorter than its data length says';
  else
    Result := 'an entry runs past the end';
  end;
end;

end.
