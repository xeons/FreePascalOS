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
  A disk or partition of the system (Sys.Disks) as a block target: its
  sector size, and for a partition its first sector on the disk (FAT's
  hidden sectors). Writes over a mounted volume fail with the kernel's
  "busy". Only in the system (the host tests use image files).
}
unit Formatting.DiskTargets;

{$mode objfpc}{$H+}

interface

uses
  Sys.Disks,
  Formatting.Targets;

type
  TDiskBlockTarget = class(TBlockTarget)
  private
    FDisk: TDisk;
  public
    { DeviceName: "disk1p2" or "/dev/disk1p2"; raises EFormatError when
      it cannot be opened. }
    constructor Create(const DeviceName: string; Writable: Boolean);
    destructor Destroy; override;
    procedure ReadAt(Offset: QWord; Buffer: Pointer; Count: SizeUInt); override;
    procedure WriteAt(Offset: QWord; Buffer: Pointer; Count: SizeUInt); override;
    procedure Flush; override;
    property Disk: TDisk read FDisk;
  end;

{ True when Name is a disk or partition of the system ("disk1p2",
  "/dev/disk1p2"). }
function IsDiskName(const Name: string): Boolean;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Errors;

function IsDiskName(const Name: string): Boolean;
var
  Information: TDiskInformation;
begin
  Result := ((Pos('/', Name) = 0) or (Copy(Name, 1, 9) = '/dev/disk')) and
    (GetDiskInformation(Name, Information) = ErrorNone);
end;

constructor TDiskBlockTarget.Create(const DeviceName: string; Writable: Boolean);
var
  Error: LongInt;
begin
  inherited Create;
  FDisk := TDisk.Create;
  Error := FDisk.Open(DeviceName, Writable);
  if Error <> ErrorNone then
    raise EFormatError.CreateFmt('%s: %s', [DeviceName, string(ErrorMessage(Error))]);
  FName := FDisk.Information.Path;
  FSizeInBytes := FDisk.SizeInBytes;
  FSectorSize := FDisk.SectorSize;
  if FDisk.Information.IsPartition then
    FStartSector := FDisk.Information.FirstSectorOnDisk;
  FReadsAsZero := False;
end;

destructor TDiskBlockTarget.Destroy;
begin
  FDisk.Free;
  inherited Destroy;
end;

procedure TDiskBlockTarget.ReadAt(Offset: QWord; Buffer: Pointer; Count: SizeUInt);
var
  Error: LongInt;
begin
  CheckRange(Self, Offset, Count);
  Error := FDisk.ReadAt(Offset, Buffer^, Count);
  if Error <> ErrorNone then
    raise EFormatError.CreateFmt('%s: cannot read %d bytes at %d (%s)', [FName, Count, Offset,
      string(ErrorMessage(Error))]);
end;

procedure TDiskBlockTarget.WriteAt(Offset: QWord; Buffer: Pointer; Count: SizeUInt);
var
  Error: LongInt;
begin
  CheckRange(Self, Offset, Count);
  Error := FDisk.WriteAt(Offset, Buffer^, Count);
  if Error = ErrorBusy then
    raise EFormatError.CreateFmt('%s holds a mounted volume (unmount it first)', [FName]);
  if Error <> ErrorNone then
    raise EFormatError.CreateFmt('%s: cannot write %d bytes at %d (%s)', [FName, Count, Offset,
      string(ErrorMessage(Error))]);
end;

procedure TDiskBlockTarget.Flush;
var
  Error: LongInt;
begin
  Error := FDisk.Flush;
  if Error <> ErrorNone then
    raise EFormatError.CreateFmt('%s: cannot flush (%s)', [FName, string(ErrorMessage(Error))]);
end;

end.
