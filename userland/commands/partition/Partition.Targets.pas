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
  What the partition command works on: a whole disk of the system
  ("disk1", "/dev/disk1") or a disk image file (any other path), opened
  as a sector device; and the sizes and positions given on its command
  line.
}
unit Partition.Targets;

{$mode objfpc}{$H+}

interface

uses
  Sys.Disks,
  Partitions.Sectors;

type
  TPartitionTarget = class
  private
    FDevice: TSectorDevice;
    FDiskName: string;
    FPath: string;
    FIsDisk: Boolean;
    function GetDisk: TDisk;
  public
    destructor Destroy; override;
    { False and Message when it cannot be opened. ImageSectorSize: the
      sector size of an image file. }
    function Open(const Operand: string; Writable: Boolean; ImageSectorSize: LongWord;
      out Message: string): Boolean;
    { What to call it in messages: "disk1" or the image's path. }
    function Title: string;
    property Device: TSectorDevice read FDevice;
    property IsDisk: Boolean read FIsDisk;
    property DiskName: string read FDiskName;
    { The system's disk (IsDisk only). }
    property Disk: TDisk read GetDisk;
  end;

{ "diskN" or "/dev/diskN" (Partition: "diskNpM" or "/dev/diskNpM"). }
function NamesDisk(const Operand: string; out Name: string; out IsPartition: Boolean): Boolean;
{ A size: bytes with K, M, G, T (or KiB, MiB, GiB, TiB: the same powers
  of 1024; KB, MB, GB, TB: powers of 1000), or sectors with "s";
  rounded up to whole sectors. }
function ParseSectorCount(const Text: string; SectorSize: LongWord; out Sectors: QWord;
  out Message: string): Boolean;
{ Sectors as a size for people ("16.0M"). }
function SectorsText(Sectors: QWord; SectorSize: LongWord): string;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Errors,
  Util.Sizes,
  Partitions.DiskSectors;

function NamesDisk(const Operand: string; out Name: string; out IsPartition: Boolean): Boolean;
var
  Rest: string;
  Index: Integer;
  SawSeparator: Boolean;
begin
  Name := Operand;
  IsPartition := False;
  if Copy(Name, 1, 5) = '/dev/' then
    Delete(Name, 1, 5);
  Result := False;
  if (Copy(Name, 1, 4) <> 'disk') or (Length(Name) < 5) then
    Exit;
  Rest := Copy(Name, 5, MaxInt);
  SawSeparator := False;
  for Index := 1 to Length(Rest) do
    if Rest[Index] = 'p' then
    begin
      if SawSeparator or (Index = 1) or (Index = Length(Rest)) then
        Exit;
      SawSeparator := True;
    end
    else if not (Rest[Index] in ['0'..'9']) then
      Exit;
  IsPartition := SawSeparator;
  Result := True;
end;

function ParseSectorCount(const Text: string; SectorSize: LongWord; out Sectors: QWord;
  out Message: string): Boolean;
var
  Wanted: string;
  Bytes: QWord;
begin
  Sectors := 0;
  Message := '';
  Wanted := Trim(Text);
  if (Length(Wanted) > 1) and (Wanted[Length(Wanted)] = 's') and (Wanted[Length(Wanted) - 1] in ['0'..'9']) then
  begin
    Result := TryStrToQWord(Copy(Wanted, 1, Length(Wanted) - 1), Sectors);
    if not Result then
      Message := 'not a number of sectors: ' + Text;
    Exit;
  end;
  if (Length(Wanted) > 3) and (LowerCase(Copy(Wanted, Length(Wanted) - 1, 2)) = 'ib') then
    SetLength(Wanted, Length(Wanted) - 2);
  Result := ParseSize(Wanted, Bytes);
  if not Result then
  begin
    Message := 'not a size: ' + Text + ' (bytes with K, M, G or T, or sectors with s)';
    Exit;
  end;
  Sectors := (Bytes + SectorSize - 1) div SectorSize;
end;

function SectorsText(Sectors: QWord; SectorSize: LongWord): string;
begin
  Result := FormatHumanSize(Sectors * SectorSize);
end;

destructor TPartitionTarget.Destroy;
begin
  FDevice.Free;
  inherited Destroy;
end;

function TPartitionTarget.GetDisk: TDisk;
begin
  if FIsDisk then
    Result := TDiskSectorDevice(FDevice).Disk
  else
    Result := nil;
end;

function TPartitionTarget.Open(const Operand: string; Writable: Boolean; ImageSectorSize: LongWord;
  out Message: string): Boolean;
var
  IsPartition: Boolean;
  DiskDevice: TDiskSectorDevice;
  Error: LongInt;
begin
  Result := False;
  Message := '';
  FreeAndNil(FDevice);
  FPath := Operand;
  FIsDisk := NamesDisk(Operand, FDiskName, IsPartition);
  if FIsDisk then
  begin
    if IsPartition then
    begin
      Message := FDiskName + ' is a partition: give its disk';
      Exit;
    end;
    DiskDevice := TDiskSectorDevice.Create;
    Error := DiskDevice.Open(FDiskName, Writable);
    if Error <> ErrorNone then
    begin
      DiskDevice.Free;
      if Error = ErrorAccessDenied then
        Message := FDiskName + ': ' + StrPas(ErrorMessage(Error)) + ' (only root opens disks)'
      else
        Message := FDiskName + ': ' + StrPas(ErrorMessage(Error));
      Exit;
    end;
    FDevice := DiskDevice;
  end
  else
  begin
    FDiskName := '';
    try
      FDevice := TFileSectorDevice.Create(Operand, ImageSectorSize, Writable);
    except
      on Failure: Exception do
      begin
        Message := Failure.Message;
        Exit;
      end;
    end;
    if FDevice.SectorCount = 0 then
    begin
      Message := Operand + ': the image holds not one sector';
      Exit;
    end;
  end;
  Result := True;
end;

function TPartitionTarget.Title: string;
begin
  if FIsDisk then
    Result := FDiskName
  else
    Result := FPath;
end;

end.
