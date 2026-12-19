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
  Where a file system is made: a block target, anything that reads and
  writes bytes at an offset and knows its size and sector size. A disk
  or partition (opened by name through the disk interface) and an image
  file are targets; so is a buffer in a test.

  TBlockTarget's reads and writes are whole: they raise EFormatError
  when the target cannot do all of it. ReadsAsZero says that every byte
  not written yet reads as zero (a new image file), so the formatters
  need not write zeros there.

  TFileBlockTarget is a file opened by path: an image file, or a disk
  or partition device (/dev/disk1p2) where they are files.
}
unit Formatting.Targets;

{$mode objfpc}{$H+}

interface

uses
  SysUtils;

type
  EFormatError = class(Exception);

  TBlockTarget = class
  protected
    FSizeInBytes: QWord;
    FSectorSize: LongWord;
    FStartSector: QWord;
    FReadsAsZero: Boolean;
    FName: string;
  public
    procedure ReadAt(Offset: QWord; Buffer: Pointer; Count: SizeUInt); virtual; abstract;
    procedure WriteAt(Offset: QWord; Buffer: Pointer; Count: SizeUInt); virtual; abstract;
    procedure Flush; virtual;
    { Count zero bytes from Offset (nothing when ReadsAsZero). }
    procedure WriteZeros(Offset, Count: QWord);
    property SizeInBytes: QWord read FSizeInBytes;
    property SectorSize: LongWord read FSectorSize write FSectorSize;
    { The target's first sector on its disk (a partition's start; 0 for
      a whole disk or an image): FAT's hidden sectors, exFAT's
      PartitionOffset. }
    property StartSector: QWord read FStartSector write FStartSector;
    property ReadsAsZero: Boolean read FReadsAsZero write FReadsAsZero;
    property Name: string read FName;
  end;

  TFileBlockTarget = class(TBlockTarget)
  private
    FHandle: THandle;
  public
    { Opens Path for reading and writing. With NewSize > 0 a file that
      does not exist is made, NewSize bytes long and reading as zero. }
    constructor Create(const Path: string; NewSize: QWord = 0);
    destructor Destroy; override;
    procedure ReadAt(Offset: QWord; Buffer: Pointer; Count: SizeUInt); override;
    procedure WriteAt(Offset: QWord; Buffer: Pointer; Count: SizeUInt); override;
  end;

  { A target in memory, for tests. }
  TMemoryBlockTarget = class(TBlockTarget)
  private
    FBytes: array of Byte;
  public
    constructor Create(Size: QWord; SectorSizeInBytes: LongWord = 512);
    procedure ReadAt(Offset: QWord; Buffer: Pointer; Count: SizeUInt); override;
    procedure WriteAt(Offset: QWord; Buffer: Pointer; Count: SizeUInt); override;
  end;

procedure CheckRange(Target: TBlockTarget; Offset: QWord; Count: SizeUInt);

implementation

const
  ZeroChunk = 1024 * 1024;
  DefaultSectorSize = 512;

procedure CheckRange(Target: TBlockTarget; Offset: QWord; Count: SizeUInt);
begin
  if (Offset > Target.SizeInBytes) or (Count > Target.SizeInBytes - Offset) then
    raise EFormatError.CreateFmt('%s: %d bytes at %d are past its end (%d bytes)',
      [Target.Name, Count, Offset, Target.SizeInBytes]);
end;

procedure TBlockTarget.Flush;
begin
end;

procedure TBlockTarget.WriteZeros(Offset, Count: QWord);
var
  Zeros: array of Byte;
  Part: QWord;
begin
  if FReadsAsZero or (Count = 0) then
    Exit;
  Part := Count;
  if Part > ZeroChunk then
    Part := ZeroChunk;
  SetLength(Zeros, Part);
  FillChar(Zeros[0], Part, 0);
  while Count > 0 do
  begin
    Part := Count;
    if Part > ZeroChunk then
      Part := ZeroChunk;
    WriteAt(Offset, @Zeros[0], Part);
    Inc(Offset, Part);
    Dec(Count, Part);
  end;
end;

constructor TFileBlockTarget.Create(const Path: string; NewSize: QWord);
var
  EndOffset: Int64;
begin
  inherited Create;
  FName := Path;
  FSectorSize := DefaultSectorSize;
  if (NewSize > 0) and not FileExists(Path) then
  begin
    FHandle := FileCreate(Path);
    if FHandle = THandle(-1) then
      raise EFormatError.CreateFmt('%s: cannot create the file', [Path]);
    if not FileTruncate(FHandle, Int64(NewSize)) then
    begin
      FileClose(FHandle);
      raise EFormatError.CreateFmt('%s: cannot make the file %d bytes long', [Path, NewSize]);
    end;
    FReadsAsZero := True;
  end
  else
  begin
    FHandle := FileOpen(Path, fmOpenReadWrite);
    if FHandle = THandle(-1) then
      raise EFormatError.CreateFmt('%s: cannot open it for writing', [Path]);
  end;
  EndOffset := FileSeek(FHandle, Int64(0), fsFromEnd);
  if EndOffset < 0 then
  begin
    FileClose(FHandle);
    raise EFormatError.CreateFmt('%s: its size is unknown', [Path]);
  end;
  FSizeInBytes := QWord(EndOffset);
end;

destructor TFileBlockTarget.Destroy;
begin
  if FHandle <> THandle(-1) then
    FileClose(FHandle);
  inherited Destroy;
end;

procedure TFileBlockTarget.ReadAt(Offset: QWord; Buffer: Pointer; Count: SizeUInt);
var
  Done: LongInt;
begin
  CheckRange(Self, Offset, Count);
  while Count > 0 do
  begin
    if FileSeek(FHandle, Int64(Offset), fsFromBeginning) <> Int64(Offset) then
      raise EFormatError.CreateFmt('%s: cannot seek to %d', [FName, Offset]);
    Done := FileRead(FHandle, Buffer^, Count);
    if Done <= 0 then
      raise EFormatError.CreateFmt('%s: cannot read %d bytes at %d (%s)', [FName, Count, Offset,
        SysErrorMessage(GetLastOSError)]);
    Inc(Offset, Done);
    Inc(PByte(Buffer), Done);
    Dec(Count, Done);
  end;
end;

procedure TFileBlockTarget.WriteAt(Offset: QWord; Buffer: Pointer; Count: SizeUInt);
var
  Done: LongInt;
begin
  CheckRange(Self, Offset, Count);
  while Count > 0 do
  begin
    if FileSeek(FHandle, Int64(Offset), fsFromBeginning) <> Int64(Offset) then
      raise EFormatError.CreateFmt('%s: cannot seek to %d', [FName, Offset]);
    Done := FileWrite(FHandle, Buffer^, Count);
    if Done <= 0 then
      raise EFormatError.CreateFmt('%s: cannot write %d bytes at %d (%s)', [FName, Count, Offset,
        SysErrorMessage(GetLastOSError)]);
    Inc(Offset, Done);
    Inc(PByte(Buffer), Done);
    Dec(Count, Done);
  end;
end;

constructor TMemoryBlockTarget.Create(Size: QWord; SectorSizeInBytes: LongWord);
begin
  inherited Create;
  FName := 'memory';
  FSectorSize := SectorSizeInBytes;
  FSizeInBytes := Size;
  SetLength(FBytes, Size);
  FReadsAsZero := True;
end;

procedure TMemoryBlockTarget.ReadAt(Offset: QWord; Buffer: Pointer; Count: SizeUInt);
begin
  CheckRange(Self, Offset, Count);
  if Count > 0 then
    Move(FBytes[Offset], Buffer^, Count);
end;

procedure TMemoryBlockTarget.WriteAt(Offset: QWord; Buffer: Pointer; Count: SizeUInt);
begin
  CheckRange(Self, Offset, Count);
  if Count > 0 then
    Move(Buffer^, FBytes[Offset], Count);
end;

end.
