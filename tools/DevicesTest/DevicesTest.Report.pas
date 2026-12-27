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
  The hardware report's decoders on the host: a USB device's
  descriptors laid out as lsusb -v does (HardwareReport.UsbText), HID
  report descriptors summed up and decoded (a boot keyboard, a
  touchpad: HardwareReport.HidText), a made-up Realtek codec's dump laid
  out as the codec proc file (HardwareReport.CodecText), NVMe and ATA
  identify data and an I2C HID descriptor (HardwareReport.DriverRecords),
  the report folder's name (HardwareReport.Writer), the writer's budget,
  and the driver coverage summary of a tree (HardwareReport.Coverage).
}
unit DevicesTest.Report;

{$mode objfpc}
{$H+}

interface

uses
  Devices.Model;

procedure CheckReportDecoders;
procedure CheckReportWriter(const Scratch: string);
procedure CheckDriverCoverage(Tree: TDeviceTree);

implementation

uses
  Classes,
  SysUtils,
  TestChecks,
  Abi.SystemCalls,
  HardwareReport.Writer,
  HardwareReport.UsbText,
  HardwareReport.HidText,
  HardwareReport.CodecText,
  HardwareReport.DriverRecords,
  HardwareReport.Coverage;

function BytesFrom(const Values: array of Byte): TBytes;
var
  Index: Integer;
begin
  Result := nil;
  SetLength(Result, Length(Values));
  for Index := 0 to High(Values) do
    Result[Index] := Values[Index];
end;

function Has(Lines: TStrings; const Text: string): Boolean;
begin
  Result := Pos(Text, Lines.Text) > 0;
end;

procedure CheckUsbText;
const
  DeviceBytes: array[0..17] of Byte = ($12, $01, $00, $02, $00, $00, $00, $40, $27, $06, $01, $00, $00, $01,
    $01, $02, $03, $01);
  ConfigurationBytes: array[0..33] of Byte = ($09, $02, $22, $00, $01, $01, $00, $A0, $32,
    $09, $04, $00, $00, $01, $03, $01, $01, $00,
    $09, $21, $11, $01, $00, $01, $22, $3F, $00,
    $07, $05, $81, $03, $08, $00, $0A);
var
  Descriptors: TUsbDescriptorSet;
  Lines: TStringList;
  Interfaces: array[0..7] of Integer;
  Lengths: array[0..7] of Integer;
  Count: Integer;
begin
  Descriptors := Default(TUsbDescriptorSet);
  Descriptors.Device := BytesFrom(DeviceBytes);
  SetLength(Descriptors.Configurations, 1);
  Descriptors.Configurations[0] := BytesFrom(ConfigurationBytes);
  Descriptors.Strings[2] := 'QEMU USB Keyboard';
  Lines := TStringList.Create;
  try
    DescribeUsbDescriptors(Descriptors, Lines);
    Check(Has(Lines, 'Device Descriptor:') and Has(Lines, 'idVendor') and Has(Lines, '0x0627'),
      'usb text: the device descriptor and its vendor');
    Check(Has(Lines, 'bInterfaceClass') and Has(Lines, 'Human Interface Device'), 'usb text: the HID interface');
    Check(Has(Lines, 'HID Device Descriptor:'), 'usb text: the HID class descriptor');
    Check(Has(Lines, 'Endpoint Descriptor:') and Has(Lines, '0x81'), 'usb text: the interrupt endpoint');
    Check(Has(Lines, 'QEMU USB Keyboard'), 'usb text: the product string');
  finally
    Lines.Free;
  end;
  FindHidReportDescriptors(Descriptors.Configurations[0], Interfaces, Lengths, Count);
  Check((Count = 1) and (Interfaces[0] = 0) and (Lengths[0] = $3F), 'usb text: the report descriptor to ask for');
  Check(UsbStringText(BytesFrom([8, 3, Ord('a'), 0, Ord('b'), 0, Ord('c'), 0])) = 'abc', 'usb text: a string');
  Descriptors.Configurations[0] := Copy(Descriptors.Configurations[0], 0, 25);
  Lines := TStringList.Create;
  try
    DescribeUsbDescriptors(Descriptors, Lines);
    Check(Lines.Count > 0, 'usb text: a configuration cut short is laid out without failing');
  finally
    Lines.Free;
  end;
end;

procedure CheckHidText;
const
  Keyboard: array[0..44] of Byte = ($05, $01, $09, $06, $A1, $01, $05, $07, $19, $E0, $29, $E7, $15, $00, $25,
    $01, $75, $01, $95, $08, $81, $02, $95, $01, $75, $08, $81, $01, $95, $06, $75, $08, $15, $00, $25, $65, $05,
    $07, $19, $00, $29, $65, $81, $00, $C0);
  Touchpad: array[0..32] of Byte = ($05, $0D, $09, $05, $A1, $01, $85, $03, $09, $22, $A1, $02, $09, $42, $15,
    $00, $25, $01, $75, $01, $95, $01, $81, $02, $C0, $09, $55, $25, $05, $B1, $02, $C0, $00);
var
  Lines: TStringList;
  Summary: string;
begin
  Summary := HidSummary(BytesFrom(Keyboard));
  Check(Pos('keyboard', Summary) > 0, 'hid: a boot keyboard is a keyboard (' + Summary + ')');
  Summary := HidSummary(Copy(BytesFrom(Touchpad), 0, 32));
  Check(Pos('touchpad', Summary) > 0, 'hid: a touchpad (' + Summary + ')');
  Check(Pos('report 3', Summary) > 0, 'hid: the touchpad''s report id');
  Check(Pos('contact count maximum', Summary) > 0, 'hid: the touchpad''s contact count maximum');
  Lines := TStringList.Create;
  try
    DescribeHidReportDescriptor(BytesFrom(Keyboard), Lines);
    Check(Has(Lines, 'Usage Page') and Has(Lines, 'Collection') and Has(Lines, 'Input'),
      'hid: the items are decoded');
    Lines.Clear;
    DescribeHidReportDescriptor(BytesFrom([$05, $01, $09]), Lines);
    Check(Lines.Count > 0, 'hid: a descriptor cut short is decoded as far as it goes');
  finally
    Lines.Free;
  end;
end;

procedure AddAnswer(var Dump: TBytes; Node, Verb, Payload, Response: LongWord);
var
  Answer: TAbiHdAudioVerbAnswer;
  Offset: Integer;
begin
  if Verb < $10 then
    Answer.Command := (Node shl 20) or (Verb shl 16) or Payload
  else
    Answer.Command := (Node shl 20) or (Verb shl 8) or Payload;
  Answer.Response := Response;
  Answer.Answered := 1;
  Answer.Reserved := 0;
  Offset := Length(Dump);
  SetLength(Dump, Offset + SizeOf(Answer));
  Move(Answer, Dump[Offset], SizeOf(Answer));
end;

procedure CheckCodecText;
var
  Dump: TBytes;
  Header: TAbiHdAudioCodecDump;
  Lines: TStringList;
begin
  Header := Default(TAbiHdAudioCodecDump);
  Header.Device := $1F;
  Header.FunctionNumber := 3;
  SetLength(Dump, SizeOf(Header));
  AddAnswer(Dump, 0, $F00, $00, $10EC0295);
  AddAnswer(Dump, 0, $F00, $02, $100002);
  AddAnswer(Dump, 0, $F00, $04, $00010001);
  AddAnswer(Dump, 1, $F00, $05, 1);
  AddAnswer(Dump, 1, $F20, 0, $F1110001);
  AddAnswer(Dump, 1, $F00, $04, $00020002);
  AddAnswer(Dump, 1, $F00, $11, 0);
  AddAnswer(Dump, 2, $F00, $09, $0000001D);
  AddAnswer(Dump, 2, $F00, $12, $80027F3F);
  AddAnswer(Dump, 2, $B, $A000, $57);
  AddAnswer(Dump, 2, $B, $8000, $57);
  AddAnswer(Dump, 2, $F00, $0A, $000E0560);
  AddAnswer(Dump, 2, $F06, 0, $10);
  AddAnswer(Dump, 3, $F00, $09, $00400101);
  AddAnswer(Dump, 3, $F00, $0C, $00010014);
  AddAnswer(Dump, 3, $F1C, 0, $90170110);
  AddAnswer(Dump, 3, $F07, 0, $40);
  AddAnswer(Dump, 3, $F0C, 0, 2);
  AddAnswer(Dump, 3, $F00, $0E, 1);
  AddAnswer(Dump, 3, $F02, 0, 2);
  AddAnswer(Dump, $20, $C, $10, $1234);
  Header.EntryCount := (Length(Dump) - SizeOf(Header)) div SizeOf(TAbiHdAudioVerbAnswer);
  Move(Header, Dump[0], SizeOf(Header));
  Lines := TStringList.Create;
  try
    Check(DescribeCodecDump(Dump, Lines), 'codec: the dump is read');
    Check(Has(Lines, 'Codec: Realtek') and Has(Lines, 'Vendor Id: 0x10ec0295'), 'codec: the ids');
    Check(Has(Lines, 'Subsystem Id: 0xf1110001'), 'codec: the subsystem id');
    Check(Has(Lines, 'Node 0x02 [Audio Output]') and Has(Lines, 'Amp-Out vals: [0x57 0x57]'),
      'codec: the converter and its amplifier');
    Check(Has(Lines, 'Converter: stream=1, channel=0'), 'codec: the converter''s stream');
    Check(Has(Lines, 'Node 0x03 [Pin Complex]') and Has(Lines, 'Pin Default 0x90170110: [Fixed] Speaker at Int N/A'),
      'codec: the speaker pin''s default configuration');
    Check(Has(Lines, 'EAPD 0x2: EAPD'), 'codec: EAPD');
    Check(Has(Lines, 'Pin-ctls: 0x40: OUT'), 'codec: the pin control');
    Check(Has(Lines, 'Connection: 1') and Has(Lines, '    0x02'), 'codec: the connection list');
    Check(Has(Lines, '0x10: 0x1234'), 'codec: the Realtek coefficient');
    Check(Pos('Realtek', CodecDumpTitle(Dump)) > 0, 'codec: the title');
    Lines.Clear;
    Check(not DescribeCodecDump(Copy(Dump, 0, 8), Lines), 'codec: a short dump is refused');
  finally
    Lines.Free;
  end;
end;

procedure PutAscii(var Data: TBytes; Offset: Integer; const Text: string);
var
  Index: Integer;
begin
  for Index := 1 to Length(Text) do
    Data[Offset + Index - 1] := Ord(Text[Index]);
end;

procedure PutAtaString(var Data: TBytes; FirstWord: Integer; const Text: string);
var
  Index: Integer;
begin
  for Index := 0 to Length(Text) - 1 do
    Data[FirstWord * 2 + (Index xor 1)] := Ord(Text[Index + 1]);
end;

procedure CheckDriverRecordDecoders;
var
  Data: TBytes;
  Text: string;
begin
  SetLength(Data, 4096);
  FillChar(Data[0], Length(Data), 0);
  Data[0] := $44;
  Data[1] := $14;
  PutAscii(Data, 4, 'SERIAL123           ');
  PutAscii(Data, 24, 'Test NVMe Disk                          ');
  PutAscii(Data, 64, '1.0     ');
  Data[82] := 2;
  Data[516] := 1;
  Text := NvmeControllerText(Data);
  Check(Pos('model "Test NVMe Disk"', Text) > 0, 'nvme: the model (' + Text + ')');
  Check((Pos('serial "SERIAL123"', Text) > 0) and (Pos('firmware "1.0"', Text) > 0), 'nvme: serial and firmware');
  Check((Pos('PCI ids 1444', Text) > 0) and (Pos('version 2.0.0', Text) > 0), 'nvme: ids and version');
  FillChar(Data[0], Length(Data), 0);
  Data[1] := $10;
  Data[128 + 2] := 9;
  Text := NvmeNamespaceText(Data);
  Check(Pos('4096 blocks of 512 bytes', Text) > 0, 'nvme: the namespace''s size (' + Text + ')');
  SetLength(Data, 512);
  FillChar(Data[0], Length(Data), 0);
  PutAtaString(Data, 27, 'QEMU HARDDISK');
  PutAtaString(Data, 10, 'QM00001');
  PutAtaString(Data, 23, '2.5+');
  Data[200] := $00;
  Data[201] := $10;
  Data[217 * 2] := 1;
  Text := AtaIdentifyText(Data);
  Check(Pos('model "QEMU HARDDISK"', Text) > 0, 'ata: the model (' + Text + ')');
  Check((Pos('serial "QM00001"', Text) > 0) and (Pos('firmware "2.5+"', Text) > 0), 'ata: serial and firmware');
  Check((Pos('4096 sectors', Text) > 0) and (Pos('solid state', Text) > 0), 'ata: the size and the rotation');
  Data := BytesFrom([30, 0, 0, 1, $5E, 1, 2, 0, 3, 0, 64, 0, 4, 0, 0, 0, 5, 0, 6, 0, $8F, $04, $00, $30, $01, $00,
    0, 0, 0, 0]);
  Text := I2cHidDescriptorText(Data);
  Check(Pos('device 048f:3000', Text) > 0, 'i2c hid: the vendor and product (' + Text + ')');
  Check(Pos('report descriptor 350 bytes', Text) > 0, 'i2c hid: the report descriptor''s length');
  Data := BytesFrom([$03, Ord('S'), Ord('D'), Ord('S'), Ord('L'), Ord('3'), Ord('2'), Ord('G'), $80, $12, $34,
    $56, $78, $01, $7C]);
  Text := SdCidText(Data);
  Check((Pos('product "SL32G"', Text) > 0) and (Pos('made 2023-12', Text) > 0), 'sd: the CID (' + Text + ')');
end;

procedure CheckReportDecoders;
begin
  CheckUsbText;
  CheckHidText;
  CheckCodecText;
  CheckDriverRecordDecoders;
  Check(SafeFolderName('Framework Laptop 16 (AMD Ryzen 7040 Series)', 40) = 'Framework-Laptop-16-AMD-Ryzen-7040-Serie',
    'folder name: made safe and cut (' + SafeFolderName('Framework Laptop 16 (AMD Ryzen 7040 Series)', 40) + ')');
  Check(MachineFolderText('Framework', 'Laptop 16 (AMD Ryzen 7040 Series)') =
    'Framework-Laptop-16-AMD-Ryzen-7040-Series', 'folder name: the Framework''s maker and product');
  Check(MachineFolderText('Micro-Star International Co., Ltd.', 'Raider GE76 12UE') = 'Micro-Star-Raider-GE76-12UE',
    'folder name: a long maker''s first word (' + MachineFolderText('Micro-Star International Co., Ltd.',
    'Raider GE76 12UE') + ')');
  Check(MachineFolderText('Raspberry Pi', 'Raspberry Pi 5 Model B Rev 1.0') = 'Raspberry-Pi-5-Model-B-Rev-1-0',
    'folder name: a product that names its maker');
  Check(MachineFolderText('QEMU', 'Standard PC (Q35 + ICH9, 2009)') = 'QEMU-Standard-PC-Q35-ICH9-2009',
    'folder name: QEMU''s');
  Check(SafeFolderName('  "Micro-Star"/GE76:*  ', 40) = 'Micro-Star-GE76', 'folder name: FAT''s forbidden characters');
  Check(ReportFolderName(EncodeDate(2026, 12, 23) + EncodeTime(18, 15, 0, 0), 'Framework Laptop 16', 1) =
    'report-20261223-181500-Framework-Laptop-16', 'folder name: the time and the machine');
  Check(ReportFolderName(EncodeDate(2026, 12, 23) + EncodeTime(18, 15, 0, 0), '', 3) = 'report-20261223-181500-3',
    'folder name: no machine, a third attempt');
end;

procedure CheckReportWriter(const Scratch: string);
var
  Folder: string;
  Writer: TReportWriter;
  Big: TBytes;
  Small: TBytes;
  ReportPath: string;
  Text: TStringList;
begin
  Folder := IncludeTrailingPathDelimiter(Scratch) + 'report-writer';
  ForceDirectories(Folder);
  DeleteFile(Folder + '/big.bin');
  DeleteFile(Folder + '/sub/small.bin');
  Writer := TReportWriter.Create(Folder);
  try
    Writer.SpaceLimit := ReportTextReserve + 1024 * 1024;
    Writer.Head('Head line');
    Writer.Section('A section');
    Writer.Line('  a line');
    SetLength(Small, 1000);
    FillChar(Small[0], Length(Small), 7);
    Check(Writer.SaveBinary('sub/small.bin', Small, 'a small file') = 'sub/small.bin', 'writer: a file that fits');
    SetLength(Big, 2 * 1024 * 1024);
    FillChar(Big[0], Length(Big), 1);
    Check(Writer.SaveBinary('big.bin', Big) = '', 'writer: a file over the budget is left out');
    Check(not FileExists(Folder + '/big.bin'), 'writer: and not written');
    Check(Writer.Finish(ReportPath), 'writer: report.txt written');
    Text := TStringList.Create;
    try
      Text.LoadFromFile(ReportPath);
      Check(Pos('Head line', Text.Text) < Pos('A section', Text.Text), 'writer: the head comes first');
      Check(Pos('sub/small.bin', Text.Text) > 0, 'writer: the index lists the file');
      Check(Pos('a small file', Text.Text) > 0, 'writer: with what it is');
      Check(Pos('big.bin', Text.Text) > 0, 'writer: the file left out is named');
      Check(Pos('In all', Text.Text) > 0, 'writer: the total size');
    finally
      Text.Free;
    end;
  finally
    Writer.Free;
  end;
end;

procedure CheckDriverCoverage(Tree: TDeviceTree);
var
  Lines: TStringList;
begin
  Lines := TStringList.Create;
  try
    ListDriverCoverage(Tree, Lines);
    Check(Has(Lines, 'Driver coverage'), 'coverage: the title');
    Check(Has(Lines, 'No driver:') and Has(Lines, 'Driver failed, waiting or disabled:'), 'coverage: the two lists');
    Check(Has(Lines, 'pci:v'), 'coverage: the PCI ids');
    Check(Has(Lines, 'usb:v'), 'coverage: the USB ids');
    Check(Has(Lines, '[ok]'), 'coverage: a device with a driver');
  finally
    Lines.Free;
  end;
end;

end.
