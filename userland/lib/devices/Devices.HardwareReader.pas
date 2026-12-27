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
  Where the hardware data back end reads from: the kernel
  (CallReadHardwareData: Devices.KernelReader), or a recording of
  it in a folder (one file an item, "<kind>-<index>.bin", the kernel log
  as kernel.log, "root" present if it was recorded as root), which is
  how the host tests feed recorded machines to the library and how a
  machine's data travels in a report.

  RecordHardwareData writes such a recording of what the device
  manager reads (the ACPI tables' headers only: the tables themselves
  are in the report's acpi/ folder).
}
unit Devices.HardwareReader;

{$mode objfpc}{$H+}

interface

uses
  Classes,
  SysUtils;

type
  THardwareReader = class
  public
    { Item Index of Kind, whole. ErrorNone or an error code
      (ErrorNotFound past the end of a list). }
    function ReadItem(Kind, Index: QWord; out Bytes: TBytes): LongInt; virtual; abstract;
    { Item Index of Kind into a record of Size bytes (the rest zero). }
    function ReadRecord(Kind, Index: QWord; out Destination; Size: QWord): LongInt;
    { The kernel log of this boot, a line each (the caller frees it). }
    function KernelLogLines: TStringList; virtual; abstract;
    function IsRoot: Boolean; virtual; abstract;
    function Name: string; virtual; abstract;
    { The class devices there are, a line each: "file<TAB>/dev/audio0" or
      "network<TAB>wifi0<TAB>description<TAB>hardware address" (the
      caller frees it). }
    function ClassDeviceLines: TStringList; virtual; abstract;
  end;

  TRecordedHardwareReader = class(THardwareReader)
  private
    FFolder: string;
  public
    constructor Create(const Folder: string);
    function ReadItem(Kind, Index: QWord; out Bytes: TBytes): LongInt; override;
    function KernelLogLines: TStringList; override;
    function IsRoot: Boolean; override;
    function Name: string; override;
    function ClassDeviceLines: TStringList; override;
  end;

const
  RecordedAcpiHeaderBytes = 36;

{ The file name of an item in a recording. }
function RecordedItemName(Kind, Index: QWord): string;
{ Writes what Reader gives of every kind the device manager reads into
  Folder (made if missing). The number of items written. }
function RecordHardwareData(Reader: THardwareReader; const Folder: string): Integer;

implementation

uses
  Abi.SystemCalls;

const
  RootMarker = 'root';
  KernelLogName = 'kernel.log';
  ClassDevicesName = 'class-devices.txt';
  { Lists longer than this are cut (a damaged recording). }
  MaximumItems = 4096;

function THardwareReader.ReadRecord(Kind, Index: QWord; out Destination; Size: QWord): LongInt;
var
  Bytes: TBytes;
  Count: QWord;
begin
  FillChar(Destination, Size, 0);
  Result := ReadItem(Kind, Index, Bytes);
  if Result <> ErrorNone then
    Exit;
  Count := Length(Bytes);
  if Count > Size then
    Count := Size;
  if Count > 0 then
    Move(Bytes[0], Destination, Count);
end;

{ TRecordedHardwareReader }

function RecordedItemName(Kind, Index: QWord): string;
begin
  Result := Format('%d-%d.bin', [Kind, Index]);
end;

constructor TRecordedHardwareReader.Create(const Folder: string);
begin
  inherited Create;
  FFolder := IncludeTrailingPathDelimiter(Folder);
end;

function TRecordedHardwareReader.ReadItem(Kind, Index: QWord; out Bytes: TBytes): LongInt;
var
  Stream: TFileStream;
  Path: string;
begin
  Bytes := nil;
  Path := FFolder + RecordedItemName(Kind, Index);
  if not FileExists(Path) then
    Exit(ErrorNotFound);
  try
    Stream := TFileStream.Create(Path, fmOpenRead or fmShareDenyNone);
    try
      SetLength(Bytes, Stream.Size);
      if Length(Bytes) > 0 then
        Stream.ReadBuffer(Bytes[0], Length(Bytes));
    finally
      Stream.Free;
    end;
    Result := ErrorNone;
  except
    on EStreamError do
      Result := ErrorIo;
  end;
end;

function TRecordedHardwareReader.KernelLogLines: TStringList;
begin
  Result := TStringList.Create;
  if FileExists(FFolder + KernelLogName) then
    Result.LoadFromFile(FFolder + KernelLogName);
end;

function TRecordedHardwareReader.ClassDeviceLines: TStringList;
begin
  Result := TStringList.Create;
  if FileExists(FFolder + ClassDevicesName) then
    Result.LoadFromFile(FFolder + ClassDevicesName);
end;

function TRecordedHardwareReader.IsRoot: Boolean;
begin
  Result := FileExists(FFolder + RootMarker);
end;

function TRecordedHardwareReader.Name: string;
begin
  Result := 'a recording in ' + ExcludeTrailingPathDelimiter(FFolder);
end;

{ Recording }

function SaveBytes(const Path: string; const Bytes: TBytes; Count: Integer): Boolean;
var
  Stream: TFileStream;
begin
  try
    Stream := TFileStream.Create(Path, fmCreate);
    try
      if Count > 0 then
        Stream.WriteBuffer(Bytes[0], Count);
    finally
      Stream.Free;
    end;
    Result := True;
  except
    on EStreamError do
      Result := False;
  end;
end;

function RecordList(Reader: THardwareReader; const Folder: string; Kind: QWord; First: QWord;
  Limit: Integer): Integer;
var
  Index: QWord;
  Bytes: TBytes;
  Count: Integer;
begin
  Result := 0;
  Index := First;
  while (Result < MaximumItems) and (Reader.ReadItem(Kind, Index, Bytes) = ErrorNone) do
  begin
    Count := Length(Bytes);
    if (Limit > 0) and (Count > Limit) then
      Count := Limit;
    if SaveBytes(Folder + RecordedItemName(Kind, Index), Bytes, Count) then
      Inc(Result);
    Inc(Index);
  end;
end;

function RecordHardwareData(Reader: THardwareReader; const Folder: string): Integer;
const
  ListedKinds: array[0..12] of QWord = (HardwareDataPciFunction, HardwareDataPciDevice, HardwareDataUsbDevice,
    HardwareDataUsbConfiguration, HardwareDataPlatformDevice, HardwareDataI2cDevice, HardwareDataInterruptSource,
    HardwareDataDisplay, HardwareDataSmbios, HardwareDataUsb4Domain, HardwareDataUsb4Router, HardwareDataUsb4Tunnel,
    HardwareDataMemoryRegion);
var
  Path: string;
  Kind: QWord;
  Lines: TStringList;
begin
  Path := IncludeTrailingPathDelimiter(Folder);
  ForceDirectories(Path);
  Result := 0;
  for Kind in ListedKinds do
    Inc(Result, RecordList(Reader, Path, Kind, 0, 0));
  Inc(Result, RecordList(Reader, Path, HardwareDataAcpiTable, 0, RecordedAcpiHeaderBytes));
  if Reader.IsRoot then
    SaveBytes(Path + RootMarker, nil, 0);
  Lines := Reader.KernelLogLines;
  try
    Lines.SaveToFile(Path + KernelLogName);
  finally
    Lines.Free;
  end;
  Lines := Reader.ClassDeviceLines;
  try
    Lines.SaveToFile(Path + ClassDevicesName);
  finally
    Lines.Free;
  end;
end;

end.
