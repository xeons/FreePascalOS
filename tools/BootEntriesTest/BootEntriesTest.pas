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
  Host test of Sys.LoadOptions (make boot-entries-test): a load option
  built for a file on a GPT partition must come out byte for byte as
  the UEFI specification lays it out (the expected bytes were put
  together by hand from the specification's tables), parse back to the
  same fields, print as the firmware prints it; malformed options are
  refused; BootOrder and Boot#### names round-trip.
}
program BootEntriesTest;

{$mode objfpc}{$H+}

uses
  SysUtils,
  Sys.FirmwareGuids,
  Sys.LoadOptions;

const
  { Active, "Test", HD(1,GPT,C12A7328-...,0x800,0x32000)/\EFI\BOOT\BOOTX64.EFI,
    optional data AB. }
  ExpectedOption =
    '010000005E005400650073007400000004012A00010000000008000000000000002003000000000028732AC11FF8D211BA4B00A0C93EC93B' +
    '0202040430005C004500460049005C0042004F004F0054005C0042004F004F0054005800360034002E0045004600490000007FFF0400AB';
  { PciRoot(0x0)/Pci(0x3,0x0)/an unknown messaging node 99h with byte 42h. }
  PciPath = '02010C00D041030A0000000001010600000303990500427FFF0400';
  EspGuid = 'C12A7328-F81F-11D2-BA4B-00A0C93EC93B';
  { MAC(525400123456,0x1)/IPv4(0.0.0.0) as OVMF writes its PXE entry;
    Fv(...)/FvFile(...) as for its shell. }
  NetworkPath = '030B2500525400123456000000000000000000000000000000000000000000000000000001' +
    '030C1B000000000000000000000000000000000000000000000000' + '7FFF0400';
  ShellPath = '04071400C9BDB87CEBF8344FAAEA3EE4AF6516A1040614008' +
    '3A5047C3E9E1C4FAD65E05268D0B4D17FFF0400';

var
  Failures: Integer = 0;

procedure Expect(Condition: Boolean; const What: string);
begin
  if Condition then
    WriteLn('ok   ', What)
  else
  begin
    WriteLn('FAIL ', What);
    Inc(Failures);
  end;
end;

function FromHex(const Text: string): TFirmwareData;
var
  Index: Integer;
begin
  Result := nil;
  SetLength(Result, Length(Text) div 2);
  for Index := 0 to High(Result) do
    Result[Index] := StrToInt('$' + Copy(Text, Index * 2 + 1, 2));
end;

function ToHex(const Data: TFirmwareData): string;
var
  Index: Integer;
begin
  Result := '';
  for Index := 0 to High(Data) do
    Result := Result + IntToHex(Data[Index], 2);
end;

function SampleDrive: THardDrivePath;
begin
  Result := Default(THardDrivePath);
  Result.PartitionNumber := 1;
  Result.PartitionStart := $800;
  Result.PartitionSize := $32000;
  if not ParseFirmwareGuid(EspGuid, Result.PartitionGuid) then
    Halt(2);
end;

procedure TestBuild;
var
  Option: TLoadOption;
  Bytes: TFirmwareData;
begin
  Option := Default(TLoadOption);
  Option.Attributes := LoadOptionActive;
  Option.Description := 'Test';
  Option.FilePath := BuildHardDriveFilePath(SampleDrive, '\EFI\BOOT\BOOTX64.EFI');
  SetLength(Option.OptionalData, 1);
  Option.OptionalData[0] := $AB;
  Bytes := BuildLoadOption(Option);
  Expect(ToHex(Bytes) = ExpectedOption, 'a built load option has the specification''s layout');
  if ToHex(Bytes) <> ExpectedOption then
    WriteLn('     got ', ToHex(Bytes));
end;

procedure TestParse;
var
  Option: TLoadOption;
  Drive: THardDrivePath;
  FilePath: UnicodeString;
begin
  Expect(ParseLoadOption(FromHex(ExpectedOption), Option), 'the load option parses');
  Expect(Option.Attributes = LoadOptionActive, 'attributes');
  Expect(Option.Description = 'Test', 'description');
  Expect((Length(Option.OptionalData) = 1) and (Option.OptionalData[0] = $AB), 'optional data');
  Expect(FindHardDriveFile(Option.FilePath, Drive, FilePath), 'its hard drive and file nodes are found');
  Expect((Drive.PartitionNumber = 1) and (Drive.PartitionStart = $800) and (Drive.PartitionSize = $32000) and
    FirmwareGuidsEqual(Drive.PartitionGuid, SampleDrive.PartitionGuid), 'the partition');
  Expect(FilePath = '\EFI\BOOT\BOOTX64.EFI', 'the file path');
  Expect(DevicePathToText(Option.FilePath) = 'HD(1,GPT,' + EspGuid + ',0x800,0x32000)/\EFI\BOOT\BOOTX64.EFI',
    'the device path as text: ' + DevicePathToText(Option.FilePath));
  Expect(DevicePathToText(FromHex(PciPath)) = 'PciRoot(0x0)/Pci(0x3,0x0)/Path(3,153,42)',
    'other nodes as text: ' + DevicePathToText(FromHex(PciPath)));
  Expect(DevicePathToText(FromHex(NetworkPath)) = 'MAC(525400123456,0x1)/IPv4(0.0.0.0)',
    'network nodes: ' + DevicePathToText(FromHex(NetworkPath)));
  Expect(DevicePathToText(FromHex(ShellPath)) =
    'Fv(7CB8BDC9-F8EB-4F34-AAEA-3EE4AF6516A1)/FvFile(7C04A583-9E3E-4F1C-AD65-E05268D0B4D1)',
    'firmware volume nodes: ' + DevicePathToText(FromHex(ShellPath)));
end;

procedure TestMalformed;
var
  Option: TLoadOption;
  Bytes: TFirmwareData;
begin
  Bytes := FromHex(ExpectedOption);
  Expect(not ParseLoadOption(Copy(Bytes, 0, 5), Option), 'a truncated header is refused');
  Expect(not ParseLoadOption(Copy(Bytes, 0, 12), Option), 'an unterminated description is refused');
  Expect(not ParseLoadOption(Copy(Bytes, 0, 40), Option), 'a device path list past the end is refused');
  Bytes[4] := $5F;
  Expect(not ParseLoadOption(Bytes, Option), 'a device path list not ending in an end node is refused');
  Bytes := FromHex(ExpectedOption);
  { The hard drive node claims 2 bytes. }
  Bytes[18] := 2;
  Bytes[19] := 0;
  Expect(not ParseLoadOption(Bytes, Option), 'a node shorter than its header is refused');
end;

procedure TestBootOrder;
var
  Order: TBootOrder;
  Number: Word;
begin
  Expect(ParseBootOrder(FromHex('03000100A0FF'), Order) and (Length(Order) = 3) and (Order[0] = 3) and
    (Order[1] = 1) and (Order[2] = $FFA0), 'BootOrder parses');
  Expect(ToHex(BuildBootOrder(Order)) = '03000100A0FF', 'BootOrder builds');
  Expect(not ParseBootOrder(FromHex('030001'), Order), 'an odd BootOrder is refused');
  Expect(BootOptionName($1A) = 'Boot001A', 'Boot#### names');
  Expect(ParseBootOptionName('Boot00af', Number) and (Number = $AF), 'Boot#### names parse');
  Expect(not ParseBootOptionName('BootOrder', Number), 'BootOrder is no entry');
  Expect(not ParseBootOptionName('Boot12345', Number), 'five digits are no entry');
end;

begin
  TestBuild;
  TestParse;
  TestMalformed;
  TestBootOrder;
  if Failures > 0 then
  begin
    WriteLn(Failures, ' failed');
    Halt(1);
  end;
  WriteLn('boot entries test: all passed');
end.
