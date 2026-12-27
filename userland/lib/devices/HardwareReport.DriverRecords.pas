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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  What drivers kept of their devices (HardwareDataDriverRecord): the
  storage section (an NVMe controller's and namespaces' identify data,
  a SATA disk's or ATAPI drive's IDENTIFY, an SD card's CID, CSD and
  SCR: decoded, and saved whole under storage/), the I2C HID devices'
  HID and report descriptors (for the input section: saved under hid/,
  decoded beside them), and the firmware files the drivers asked for,
  found or missing.
}
unit HardwareReport.DriverRecords;

{$mode objfpc}{$H+}

interface

uses
  Classes,
  SysUtils,
  HardwareReport.Writer;

type
  TDriverRecord = record
    Kind: LongWord;
    Owner: string;
    Name: string;
    Data: TBytes;
  end;
  TDriverRecords = array of TDriverRecord;

{ Every record the kernel has (empty when not root or none). }
function ReadDriverRecords: TDriverRecords;
{ The storage section. }
procedure DescribeStorageRecords(Writer: TReportWriter; const Records: TDriverRecords);
{ The I2C HID devices' lines for the input section (files saved). }
procedure DescribeI2cHidRecords(Writer: TReportWriter; const Records: TDriverRecords; InputLines: TStrings);
{ The firmware requests section. }
procedure DescribeFirmwareRecords(Writer: TReportWriter; const Records: TDriverRecords);

{ Decoders, for the host tests too. }
function NvmeControllerText(const Data: TBytes): string;
function NvmeNamespaceText(const Data: TBytes): string;
function AtaIdentifyText(const Data: TBytes): string;
function SdCidText(const Data: TBytes): string;
function I2cHidDescriptorText(const Data: TBytes): string;

implementation

uses
  Abi.SystemCalls,
  Sys.HardwareData,
  HardwareReport.HidText;

const
  MaximumRecords = 512;

function ByteAt(const Data: TBytes; Offset: Integer): Byte;
begin
  if (Offset >= 0) and (Offset < Length(Data)) then
    Result := Data[Offset]
  else
    Result := 0;
end;

function WordAt(const Data: TBytes; Offset: Integer): Word;
begin
  Result := ByteAt(Data, Offset) or (Word(ByteAt(Data, Offset + 1)) shl 8);
end;

function LongAt(const Data: TBytes; Offset: Integer): LongWord;
begin
  Result := WordAt(Data, Offset) or (LongWord(WordAt(Data, Offset + 2)) shl 16);
end;

function QuadAt(const Data: TBytes; Offset: Integer): QWord;
begin
  Result := LongAt(Data, Offset) or (QWord(LongAt(Data, Offset + 4)) shl 32);
end;

{ ASCII bytes [Start, Start + Count), trimmed. }
function AsciiField(const Data: TBytes; Start, Count: Integer): string;
var
  Index: Integer;
begin
  Result := '';
  for Index := Start to Start + Count - 1 do
    if (ByteAt(Data, Index) >= 32) and (ByteAt(Data, Index) < 127) then
      Result := Result + Chr(ByteAt(Data, Index));
  Result := Trim(Result);
end;

{ An ATA string: words with their two bytes swapped. }
function AtaString(const Data: TBytes; FirstWord, Words: Integer): string;
var
  Index: Integer;
  Value: Word;
begin
  Result := '';
  for Index := FirstWord to FirstWord + Words - 1 do
  begin
    Value := WordAt(Data, Index * 2);
    if ((Value shr 8) >= 32) and ((Value shr 8) < 127) then
      Result := Result + Chr(Value shr 8);
    if ((Value and $FF) >= 32) and ((Value and $FF) < 127) then
      Result := Result + Chr(Value and $FF);
  end;
  Result := Trim(Result);
end;

function SafeName(const Text: string): string;
var
  Character: Char;
begin
  Result := '';
  for Character in Text do
    if Character in ['A'..'Z', 'a'..'z', '0'..'9', '.'] then
      Result := Result + Character
    else if (Result <> '') and (Result[Length(Result)] <> '-') then
      Result := Result + '-';
  while (Result <> '') and (Result[Length(Result)] = '-') do
    SetLength(Result, Length(Result) - 1);
  if Result = '' then
    Result := 'device';
end;

function ReadDriverRecords: TDriverRecords;
var
  Index: Integer;
  Bytes: TBytes;
  Header: TAbiDriverRecord;
  Count: Integer;
begin
  Result := nil;
  Count := 0;
  for Index := 0 to MaximumRecords - 1 do
  begin
    if ReadHardwareBytes(HardwareDataDriverRecord, Index, Bytes) <> ErrorNone then
      Break;
    if Length(Bytes) < SizeOf(TAbiDriverRecord) then
      Continue;
    Move(Bytes[0], Header, SizeOf(Header));
    SetLength(Result, Count + 1);
    Result[Count].Kind := Header.Kind;
    Result[Count].Owner := StrPas(@Header.Owner[0]);
    Result[Count].Name := StrPas(@Header.Name[0]);
    Result[Count].Data := Copy(Bytes, SizeOf(TAbiDriverRecord), Length(Bytes) - SizeOf(TAbiDriverRecord));
    Inc(Count);
  end;
end;

function NvmeControllerText(const Data: TBytes): string;
begin
  Result := Format('model "%s", serial "%s", firmware "%s", PCI ids %.4x:%.4x, IEEE OUI %.2x%.2x%.2x, ' +
    'version %d.%d.%d, largest transfer 2^%d pages, %d namespaces, %d power states, controller id %d',
    [AsciiField(Data, 24, 40), AsciiField(Data, 4, 20), AsciiField(Data, 64, 8), WordAt(Data, 0), WordAt(Data, 2),
    ByteAt(Data, 75), ByteAt(Data, 74), ByteAt(Data, 73), WordAt(Data, 82), ByteAt(Data, 81), ByteAt(Data, 80),
    ByteAt(Data, 77), LongAt(Data, 516), ByteAt(Data, 263) + 1, WordAt(Data, 78)]);
end;

function NvmeNamespaceText(const Data: TBytes): string;
var
  Format_: Integer;
  Exponent: Integer;
begin
  Format_ := ByteAt(Data, 26) and $F;
  Exponent := ByteAt(Data, 128 + Format_ * 4 + 2);
  Result := Format('%d blocks of %d bytes (format %d of %d, metadata %d bytes), capacity %d, in use %d',
    [QuadAt(Data, 0), QWord(1) shl (Exponent and 31), Format_, ByteAt(Data, 25) + 1,
    WordAt(Data, 128 + Format_ * 4), QuadAt(Data, 8), QuadAt(Data, 16)]);
end;

function AtaIdentifyText(const Data: TBytes): string;
var
  Sectors: QWord;
  Rotation: Word;
  RotationText: string;
begin
  Sectors := WordAt(Data, 200) or (QWord(WordAt(Data, 202)) shl 16) or (QWord(WordAt(Data, 204)) shl 32) or
    (QWord(WordAt(Data, 206)) shl 48);
  Rotation := WordAt(Data, 217 * 2);
  if Rotation = 1 then
    RotationText := 'solid state'
  else if Rotation > $400 then
    RotationText := IntToStr(Rotation) + ' rpm'
  else
    RotationText := 'rotation not said';
  Result := Format('model "%s", serial "%s", firmware "%s", %d sectors (LBA48), major version bits %.4x, ' +
    'SATA capabilities %.4x, %s', [AtaString(Data, 27, 20), AtaString(Data, 10, 10), AtaString(Data, 23, 4), Sectors,
    WordAt(Data, 160), WordAt(Data, 152), RotationText]);
end;

function SdCidText(const Data: TBytes): string;
begin
  Result := Format('maker %.2xh, OEM "%s", product "%s", revision %d.%d, serial %.8x, made %d-%.2d', [ByteAt(Data, 0),
    AsciiField(Data, 1, 2), AsciiField(Data, 3, 5), ByteAt(Data, 8) shr 4, ByteAt(Data, 8) and $F,
    (LongWord(ByteAt(Data, 9)) shl 24) or (LongWord(ByteAt(Data, 10)) shl 16) or (LongWord(ByteAt(Data, 11)) shl 8) or
    ByteAt(Data, 12), 2000 + (((ByteAt(Data, 13) and $F) shl 4) or (ByteAt(Data, 14) shr 4)), ByteAt(Data, 14) and $F]);
end;

function I2cHidDescriptorText(const Data: TBytes): string;

  function H4(Offset: Integer): string;
  begin
    Result := LowerCase(IntToHex(WordAt(Data, Offset), 4));
  end;

begin
  Result := Format('HID over I2C %x.%.2x, device %s:%s version %s, report descriptor %d bytes at register %s, ' +
    'input register %s (%d bytes), output %s (%d bytes), command %s, data %s', [ByteAt(Data, 3), ByteAt(Data, 2),
    H4(20), H4(22), H4(24), WordAt(Data, 4), H4(6), H4(8), WordAt(Data, 10), H4(12), WordAt(Data, 14), H4(16),
    H4(18)]);
end;

function RecordFileName(constref Item: TDriverRecord; const Folder, What: string): string;
begin
  Result := Folder + '/' + SafeName(Item.Owner);
  if Item.Name <> '' then
    Result := Result + '-' + SafeName(Item.Name);
  Result := Result + '-' + What + '.bin';
end;

procedure DescribeStorageRecords(Writer: TReportWriter; const Records: TDriverRecords);
var
  Index: Integer;
  Item: TDriverRecord;
  Text: string;
  What: string;
  Count: Integer;
begin
  Writer.Section('Storage controllers and cards (identify data, card registers)');
  Count := 0;
  for Index := 0 to High(Records) do
  begin
    Item := Records[Index];
    case Item.Kind of
      DriverRecordNvmeController:
        begin
          What := 'nvme-identify-controller';
          Text := 'NVMe controller: ' + NvmeControllerText(Item.Data);
        end;
      DriverRecordNvmeNamespace:
        begin
          What := 'nvme-identify-namespace';
          Text := 'NVMe namespace: ' + NvmeNamespaceText(Item.Data);
        end;
      DriverRecordAtaIdentify:
        begin
          What := 'ata-identify';
          Text := 'ATA disk: ' + AtaIdentifyText(Item.Data);
        end;
      DriverRecordAtapiIdentify:
        begin
          What := 'atapi-identify';
          Text := 'ATAPI drive: model "' + AtaString(Item.Data, 27, 20) + '", firmware "' +
            AtaString(Item.Data, 23, 4) + '"';
        end;
      DriverRecordSdCid:
        begin
          What := 'sd-cid';
          Text := 'SD card CID: ' + SdCidText(Item.Data);
        end;
      DriverRecordSdCsd:
        begin
          What := 'sd-csd';
          Text := Format('SD card CSD: structure version %d', [(ByteAt(Item.Data, 0) shr 6) + 1]);
        end;
      DriverRecordSdScr:
        begin
          What := 'sd-scr';
          Text := Format('SD card SCR: specification %d, bus widths %x', [ByteAt(Item.Data, 0) and $F,
            ByteAt(Item.Data, 1) and $F]);
        end;
    else
      Continue;
    end;
    Inc(Count);
    if Item.Name <> '' then
      Writer.Line(Format('  %s %s: %s', [Item.Owner, Item.Name, Text]))
    else
      Writer.Line(Format('  %s: %s', [Item.Owner, Text]));
    Writer.Line('    -> ' + Writer.SaveBinary(RecordFileName(Item, 'storage', What), Item.Data));
  end;
  if Count = 0 then
    Writer.Line('  (none: no NVMe, SATA or SD driver kept identify data; USB and virtio disks have none)');
end;

procedure DescribeI2cHidRecords(Writer: TReportWriter; const Records: TDriverRecords; InputLines: TStrings);
var
  Index: Integer;
  Item: TDriverRecord;
  Name: string;
  Decoded: TStringList;
begin
  for Index := 0 to High(Records) do
  begin
    Item := Records[Index];
    case Item.Kind of
      DriverRecordI2cHidDescriptor:
        begin
          InputLines.Add(Format('  I2C %s: %s', [Item.Owner, I2cHidDescriptorText(Item.Data)]));
          Writer.SaveBinary(RecordFileName(Item, 'hid', 'i2c-hid-descriptor'), Item.Data);
        end;
      DriverRecordI2cHidReportDescriptor:
        begin
          Name := 'hid/i2c-' + SafeName(Item.Owner);
          Writer.SaveBinary(Name + '.bin', Item.Data);
          Decoded := TStringList.Create;
          try
            DescribeHidReportDescriptor(Item.Data, Decoded);
            Writer.SaveText(Name + '.txt', Decoded);
          finally
            Decoded.Free;
          end;
          InputLines.Add(Format('  I2C %s: %s (%d bytes) -> %s.bin', [Item.Owner, HidSummary(Item.Data),
            Length(Item.Data), Name]));
        end;
    end;
  end;
end;

procedure DescribeFirmwareRecords(Writer: TReportWriter; const Records: TDriverRecords);
var
  Index: Integer;
  Item: TDriverRecord;
  Lines: TStringList;
  Count: Integer;
  Outcome: string;
  Asked: string;
  LineIndex: Integer;
  Text: AnsiString;
begin
  Writer.Section('Firmware files the drivers asked for');
  Count := 0;
  Lines := TStringList.Create;
  try
    for Index := 0 to High(Records) do
    begin
      Item := Records[Index];
      if Item.Kind <> DriverRecordFirmwareRequest then
        Continue;
      Inc(Count);
      SetString(Text, PAnsiChar(Item.Data), Length(Item.Data));
      Lines.Text := Text;
      Asked := '';
      Outcome := '';
      for LineIndex := 0 to Lines.Count - 1 do
        if (Copy(Lines[LineIndex], 1, 6) = 'found:') or (Copy(Lines[LineIndex], 1, 7) = 'missing') then
          Outcome := Lines[LineIndex]
        else if Lines[LineIndex] <> '' then
        begin
          if Asked <> '' then
            Asked := Asked + ', ';
          Asked := Asked + Lines[LineIndex];
        end;
      Writer.Line(Format('  %s: %s', [Item.Owner, Outcome]));
      Writer.Line('    asked for: ' + Asked);
    end;
  finally
    Lines.Free;
  end;
  if Count = 0 then
    Writer.Line('  (none asked for)');
end;

end.
