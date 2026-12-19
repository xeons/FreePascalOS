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
  File names on NTFS: UTF-16, compared through the volume's own up-case
  table ($UpCase), as the file name collation of directory indexes says.

  The order is that of ntfs-3g's ntfs_names_full_collate (translated):
  names compared in upper case first, a shorter name first, and names
  that differ only in case by the first unit that differs. Windows'
  own names never differ only in case, so it agrees with Windows; names
  in the POSIX name space may.

  Names that Windows cannot open (the characters " * / : < > ? \ |
  and controls) are refused for new files, so a volume written here
  stays usable there.
}
unit FileSystem.Ntfs.Names;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Types,
  FileSystem.Ntfs.Volume;

const
  UpcaseTableUnits = 65536;

{ Reads $UpCase into Ntfs^.Upcase. }
function LoadUpcaseTable(Volume: PVolume): TFileSystemStatus;

function UpcaseUnit(Ntfs: PNtfsVolume; UnitValue: Word): Word; inline;

{ The collation order of two names: negative, zero or positive. With
  IgnoreCase, names that differ only in case are equal. }
function CompareNames(Ntfs: PNtfsVolume; First: PWord; FirstLength: LongWord; Second: PWord;
  SecondLength: LongWord; IgnoreCase: Boolean): Integer;

{ A UTF-8 name as UTF-16 (at most MaximumNameCharacters units);
  StatusNameTooLong or StatusInvalidName otherwise. }
function NameFromUtf8(Name: PChar; Units: PWord; out UnitCount: LongWord): TFileSystemStatus;
{ Whether Windows can use the name (for new names). }
function NameIsPortable(Units: PWord; UnitCount: LongWord): Boolean;

implementation

uses
  Runtime.Unicode,
  Memory.KernelHeap,
  FileSystem.Ntfs.Structures,
  FileSystem.Ntfs.Streams;

function LoadUpcaseTable(Volume: PVolume): TFileSystemStatus;
var
  Ntfs: PNtfsVolume;
  Buffer: PByte;
  Stream: TNtfsStream;
  Length: QWord;
  Index: LongWord;
begin
  Ntfs := NtfsDataOf(Volume);
  Ntfs^.Upcase := PWord(AllocateKernelMemory(UpcaseTableUnits * SizeOf(Word)));
  if Ntfs^.Upcase = nil then
    Exit(StatusOutOfMemory);
  for Index := 0 to UpcaseTableUnits - 1 do
    Ntfs^.Upcase[Index] := Word(Index);
  Ntfs^.UpcaseLength := UpcaseTableUnits;
  Buffer := AllocateRecordBuffer(Volume);
  if Buffer = nil then
    Exit(StatusOutOfMemory);
  Result := ReadMftRecord(Volume, RecordUpcase, Buffer);
  if Result = StatusSuccess then
    Result := LoadStream(Volume, RecordUpcase, Buffer, AttributeData, nil, 0, Stream);
  FreeKernelMemory(Buffer);
  if Result <> StatusSuccess then
    Exit;
  Length := Stream.DataSize;
  if (Length < 256) or (Length > UpcaseTableUnits * SizeOf(Word)) or ((Length and 1) <> 0) then
    Result := StatusCorrupted
  else
    Result := ReadStreamSimply(Volume, Stream, 0, Length, PByte(Ntfs^.Upcase));
  FreeStream(Stream);
end;

function UpcaseUnit(Ntfs: PNtfsVolume; UnitValue: Word): Word; inline;
begin
  Result := Ntfs^.Upcase[UnitValue];
end;

function CompareNames(Ntfs: PNtfsVolume; First: PWord; FirstLength: LongWord; Second: PWord;
  SecondLength: LongWord; IgnoreCase: Boolean): Integer;
var
  Count: LongWord;
  Index: LongWord;
  FirstUpper: Word;
  SecondUpper: Word;
  CaseDifference: Integer;
begin
  Count := FirstLength;
  if SecondLength < Count then
    Count := SecondLength;
  CaseDifference := 0;
  Index := 0;
  while Index < Count do
  begin
    FirstUpper := Ntfs^.Upcase[First[Index]];
    SecondUpper := Ntfs^.Upcase[Second[Index]];
    if FirstUpper < SecondUpper then
      Exit(-1);
    if FirstUpper > SecondUpper then
      Exit(1);
    if (CaseDifference = 0) and (First[Index] <> Second[Index]) then
    begin
      if First[Index] < Second[Index] then
        CaseDifference := -1
      else
        CaseDifference := 1;
    end;
    Inc(Index);
  end;
  if FirstLength < SecondLength then
    Exit(-1);
  if FirstLength > SecondLength then
    Exit(1);
  if IgnoreCase then
    Exit(0);
  Result := CaseDifference;
end;

function NameFromUtf8(Name: PChar; Units: PWord; out UnitCount: LongWord): TFileSystemStatus;
var
  Converted: PtrInt;
begin
  UnitCount := 0;
  if (Name = nil) or (Name^ = #0) then
    Exit(StatusInvalidName);
  Converted := Utf8ToUtf16(Name, Units, 255);
  if Converted < 0 then
    Exit(StatusNameTooLong);
  if Converted = 0 then
    Exit(StatusInvalidName);
  UnitCount := LongWord(Converted);
  Result := StatusSuccess;
end;

function NameIsPortable(Units: PWord; UnitCount: LongWord): Boolean;
var
  Index: LongWord;
begin
  Index := 0;
  while Index < UnitCount do
  begin
    case Units[Index] of
      0..31, Ord('"'), Ord('*'), Ord('/'), Ord(':'), Ord('<'), Ord('>'), Ord('?'), Ord('\'), Ord('|'):
        Exit(False);
    end;
    Inc(Index);
  end;
  Result := True;
end;

end.
