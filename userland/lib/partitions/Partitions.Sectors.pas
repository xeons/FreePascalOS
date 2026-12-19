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
  What the partitioning code reads and writes: a device of fixed-size
  sectors. TSectorDevice is the interface; TMemorySectorDevice keeps the
  sectors in memory and TFileSectorDevice in a disk image file (host
  tests, images built on the system). Partitions.DiskSectors puts a disk
  of the system (Sys.Disks) behind it.
}
unit Partitions.Sectors;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils;

type
  TSectorDevice = class
  public
    function SectorSize: LongWord; virtual; abstract;
    function SectorCount: QWord; virtual; abstract;
    { Count sectors from First, into or out of Buffer; False on an error
      or a range past the end. }
    function ReadSectors(First: QWord; Count: LongWord; var Buffer): Boolean; virtual; abstract;
    function WriteSectors(First: QWord; Count: LongWord; const Buffer): Boolean; virtual; abstract;
    { Everything written is on the medium. }
    function Flush: Boolean; virtual;
    { Count sectors from First as bytes; nil on an error. }
    function ReadSectorBytes(First: QWord; Count: LongWord): TBytes;
    function WriteSectorBytes(First: QWord; const Data: TBytes): Boolean;
  end;

  TMemorySectorDevice = class(TSectorDevice)
  private
    FSectorSize: LongWord;
    FSectorCount: QWord;
    FData: TBytes;
  public
    constructor Create(ASectorSize: LongWord; ASectorCount: QWord);
    function SectorSize: LongWord; override;
    function SectorCount: QWord; override;
    function ReadSectors(First: QWord; Count: LongWord; var Buffer): Boolean; override;
    function WriteSectors(First: QWord; Count: LongWord; const Buffer): Boolean; override;
    { The device grows or shrinks at its end (a disk image enlarged). }
    procedure Resize(NewSectorCount: QWord);
    property Data: TBytes read FData;
  end;

  TFileSectorDevice = class(TSectorDevice)
  private
    FHandle: THandle;
    FSectorSize: LongWord;
    FSectorCount: QWord;
  public
    { Opens an existing image; its size is taken in whole sectors. }
    constructor Create(const Path: string; ASectorSize: LongWord; Writable: Boolean);
    destructor Destroy; override;
    function SectorSize: LongWord; override;
    function SectorCount: QWord; override;
    function ReadSectors(First: QWord; Count: LongWord; var Buffer): Boolean; override;
    function WriteSectors(First: QWord; Count: LongWord; const Buffer): Boolean; override;
    function Flush: Boolean; override;
  end;

  ESectorDevice = class(Exception);

implementation

function RangeFits(First: QWord; Count: LongWord; Total: QWord): Boolean;
begin
  Result := (Count > 0) and (First < Total) and (Count <= Total - First);
end;

function TSectorDevice.Flush: Boolean;
begin
  Result := True;
end;

function TSectorDevice.ReadSectorBytes(First: QWord; Count: LongWord): TBytes;
begin
  Result := nil;
  SetLength(Result, QWord(Count) * SectorSize);
  if (Count = 0) or not ReadSectors(First, Count, Result[0]) then
    Result := nil;
end;

function TSectorDevice.WriteSectorBytes(First: QWord; const Data: TBytes): Boolean;
begin
  Result := (Length(Data) > 0) and (Length(Data) mod SectorSize = 0) and
    WriteSectors(First, LongWord(QWord(Length(Data)) div SectorSize), Data[0]);
end;

constructor TMemorySectorDevice.Create(ASectorSize: LongWord; ASectorCount: QWord);
begin
  inherited Create;
  FSectorSize := ASectorSize;
  Resize(ASectorCount);
end;

function TMemorySectorDevice.SectorSize: LongWord;
begin
  Result := FSectorSize;
end;

function TMemorySectorDevice.SectorCount: QWord;
begin
  Result := FSectorCount;
end;

function TMemorySectorDevice.ReadSectors(First: QWord; Count: LongWord; var Buffer): Boolean;
begin
  Result := RangeFits(First, Count, FSectorCount);
  if Result then
    Move(FData[First * FSectorSize], Buffer, QWord(Count) * FSectorSize);
end;

function TMemorySectorDevice.WriteSectors(First: QWord; Count: LongWord; const Buffer): Boolean;
begin
  Result := RangeFits(First, Count, FSectorCount);
  if Result then
    Move(Buffer, FData[First * FSectorSize], QWord(Count) * FSectorSize);
end;

procedure TMemorySectorDevice.Resize(NewSectorCount: QWord);
var
  OldBytes: QWord;
begin
  OldBytes := Length(FData);
  SetLength(FData, NewSectorCount * FSectorSize);
  if QWord(Length(FData)) > OldBytes then
    FillChar(FData[OldBytes], QWord(Length(FData)) - OldBytes, 0);
  FSectorCount := NewSectorCount;
end;

constructor TFileSectorDevice.Create(const Path: string; ASectorSize: LongWord; Writable: Boolean);
var
  Size: Int64;
begin
  inherited Create;
  FSectorSize := ASectorSize;
  if Writable then
    FHandle := FileOpen(Path, fmOpenReadWrite)
  else
    FHandle := FileOpen(Path, fmOpenRead);
  if FHandle = THandle(-1) then
    raise ESectorDevice.Create('cannot open ' + Path);
  Size := FileSeek(FHandle, Int64(0), fsFromEnd);
  if Size < 0 then
    Size := 0;
  FSectorCount := QWord(Size) div FSectorSize;
end;

destructor TFileSectorDevice.Destroy;
begin
  if FHandle <> THandle(-1) then
    FileClose(FHandle);
  inherited Destroy;
end;

function TFileSectorDevice.SectorSize: LongWord;
begin
  Result := FSectorSize;
end;

function TFileSectorDevice.SectorCount: QWord;
begin
  Result := FSectorCount;
end;

function TFileSectorDevice.ReadSectors(First: QWord; Count: LongWord; var Buffer): Boolean;
var
  Bytes: Int64;
begin
  if not RangeFits(First, Count, FSectorCount) then
    Exit(False);
  Bytes := Int64(Count) * FSectorSize;
  Result := (FileSeek(FHandle, Int64(First * FSectorSize), fsFromBeginning) = Int64(First * FSectorSize)) and
    (FileRead(FHandle, Buffer, Bytes) = Bytes);
end;

function TFileSectorDevice.WriteSectors(First: QWord; Count: LongWord; const Buffer): Boolean;
var
  Bytes: Int64;
begin
  if not RangeFits(First, Count, FSectorCount) then
    Exit(False);
  Bytes := Int64(Count) * FSectorSize;
  Result := (FileSeek(FHandle, Int64(First * FSectorSize), fsFromBeginning) = Int64(First * FSectorSize)) and
    (FileWrite(FHandle, Buffer, Bytes) = Bytes);
end;

function TFileSectorDevice.Flush: Boolean;
begin
  Result := FileFlush(FHandle);
end;

end.
