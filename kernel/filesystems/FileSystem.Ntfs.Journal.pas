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
  Whether an NTFS volume may be written, and keeping it safe while it is.

  This driver does not write NTFS's journal ($LogFile) and cannot replay
  it, so it writes only a volume Windows left clean, as ntfs-3g does
  (whose logfile.c and volume.c this follows):

    - the volume is not marked dirty ($VOLUME_INFORMATION),
    - $LogFile is empty, or its newer restart area has no client in use
      or says the volume is clean,
    - that restart area is not version 2.0, which Windows writes when it
      keeps metadata cached across a shut down (Fast Startup), and
    - Windows is not hibernated on it (hiberfil.sys starts "hibr").

  Otherwise the volume is mounted read-only, with the reason logged.

  Before the first change of a mount the volume is marked dirty and
  $LogFile is emptied (filled with $FF bytes): Windows then starts a new
  journal rather than replaying the old one over our changes, and runs
  chkdsk if the system goes down before the volume is marked clean
  again (Sync).
}
unit FileSystem.Ntfs.Journal;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Types,
  FileSystem.Ntfs.Volume;

const
  WriteAllowed = 0;
  WriteRefusedVersion = 1;
  WriteRefusedDirty = 2;
  WriteRefusedJournal = 3;
  WriteRefusedFastStartup = 4;
  WriteRefusedHibernated = 5;
  WriteRefusedDamaged = 6;

{ Looks at the volume and returns why it may not be written
  (WriteAllowed if it may). }
function FindWriteRefusal(Volume: PVolume): LongWord;
function WriteRefusalText(Refusal: LongWord): PChar;

{ Before the first change: marks the volume dirty and empties
  $LogFile, flushed to the disk. }
function BeginVolumeChange(Volume: PVolume): TFileSystemStatus;
{ Marks the volume clean again (Sync). }
function EndVolumeChanges(Volume: PVolume): TFileSystemStatus;

{ Writes the volume flags into $VOLUME_INFORMATION. }
function WriteVolumeFlags(Volume: PVolume; Flags: Word): TFileSystemStatus;

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  Io.BlockCache,
  FileSystem.Ntfs.Structures,
  FileSystem.Ntfs.RunLists,
  FileSystem.Ntfs.Streams,
  FileSystem.Ntfs.Indexes;

const
  HibernationHeaderSize = 4096;
  ProbeSize = 512;
  EmptyMagic = $FFFFFFFF;
  HibernationMagic = $72626968;      { 'hibr' }
  HibernationMagicUpper = $52424948; { 'HIBR' }

function WriteRefusalText(Refusal: LongWord): PChar;
begin
  case Refusal of
    WriteAllowed: Result := 'writable';
    WriteRefusedVersion: Result := 'an NTFS version before 3.0';
    WriteRefusedDirty: Result := 'marked dirty (run chkdsk on Windows)';
    WriteRefusedJournal: Result := 'not shut down cleanly: its journal needs replaying (start Windows and shut it down)';
    WriteRefusedFastStartup: Result := 'Windows keeps it cached (Fast Startup: shut Windows down fully)';
    WriteRefusedHibernated: Result := 'Windows is hibernated on it';
    WriteRefusedDamaged: Result := 'its journal or hibernation file cannot be read';
  else
    Result := 'unknown';
  end;
end;

{ --- $LogFile -------------------------------------------------------- }

type
  TRestartFinding = record
    Found: Boolean;
    CurrentLsn: QWord;
    ClientInUseList: Word;
    Flags: Word;
    MajorVersion: SmallInt;
    MinorVersion: SmallInt;
  end;

{ Reads the restart page at Offset (its first 512 bytes in Probe). }
function ReadRestartPage(Volume: PVolume; var Log: TNtfsStream; Offset: QWord; Probe: PByte;
  out Finding: TRestartFinding): Boolean;
var
  Header: PRestartPageHeader;
  Page: PByte;
  PageSize: LongWord;
  Area: PRestartArea;
begin
  Finding.Found := False;
  Result := False;
  Header := PRestartPageHeader(Probe);
  PageSize := Header^.SystemPageSize;
  if (PageSize < 512) or (PageSize > 65536) or ((PageSize and (PageSize - 1)) <> 0) or
     (Offset + PageSize > Log.DataSize) or (LongWord(Header^.RestartAreaOffset) + SizeOf(TRestartArea) > PageSize) then
    Exit;
  Page := PByte(AllocateKernelMemory(PageSize));
  if Page = nil then
    Exit;
  if (ReadStreamSimply(Volume, Log, Offset, PageSize, Page) = StatusSuccess) and RemoveFixups(Page, PageSize) then
  begin
    Header := PRestartPageHeader(Page);
    Area := PRestartArea(Page + Header^.RestartAreaOffset);
    Finding.Found := True;
    Finding.CurrentLsn := Area^.CurrentLogSequenceNumber;
    Finding.ClientInUseList := Area^.ClientInUseList;
    Finding.Flags := Area^.Flags;
    Finding.MajorVersion := Header^.MajorVersion;
    Finding.MinorVersion := Header^.MinorVersion;
    Result := True;
  end;
  FreeKernelMemory(Page);
end;

function CheckLogFile(Volume: PVolume): LongWord;
var
  Buffer: PByte;
  Log: TNtfsStream;
  Probe: array[0..ProbeSize - 1] of Byte;
  Offset: QWord;
  IsEmpty: Boolean;
  First: TRestartFinding;
  Second: TRestartFinding;
  Current: TRestartFinding;
  Magic: LongWord;
  Status: TFileSystemStatus;
begin
  Buffer := AllocateRecordBuffer(Volume);
  if Buffer = nil then
    Exit(WriteRefusedDamaged);
  Status := ReadMftRecord(Volume, RecordLogFile, Buffer);
  if Status = StatusSuccess then
    Status := LoadStream(Volume, RecordLogFile, Buffer, AttributeData, nil, 0, Log);
  FreeKernelMemory(Buffer);
  if Status <> StatusSuccess then
    Exit(WriteRefusedDamaged);
  Result := WriteRefusedJournal;
  First.Found := False;
  Second.Found := False;
  IsEmpty := True;
  if (Log.IsResident) or (Log.DataSize < 2 * 4096) then
  begin
    FreeStream(Log);
    Exit;
  end;
  { Restart pages start the file and follow at the system's page size:
    look at 0 and every power of two from 512 on. }
  Offset := 0;
  while Offset + ProbeSize <= Log.DataSize do
  begin
    if ReadStreamSimply(Volume, Log, Offset, ProbeSize, @Probe[0]) <> StatusSuccess then
    begin
      FreeStream(Log);
      Exit(WriteRefusedDamaged);
    end;
    Magic := PLongWord(@Probe[0])^;
    if Magic = EmptyMagic then
    begin
      if not IsEmpty then
        Break;
    end
    else
    begin
      IsEmpty := False;
      if Magic = RecordMagicLog then
        Break;
      if ((Magic = RecordMagicRestart) or (Magic = RecordMagicCheckDisk)) and
         ReadRestartPage(Volume, Log, Offset, @Probe[0], Current) then
      begin
        if not First.Found then
          First := Current
        else
        begin
          Second := Current;
          Break;
        end;
      end;
    end;
    if Offset = 0 then
      Offset := 512
    else
      Offset := Offset * 2;
  end;
  FreeStream(Log);
  if IsEmpty then
    Exit(WriteAllowed);
  if not First.Found then
    Exit(WriteRefusedJournal);
  if Second.Found and (Second.CurrentLsn > First.CurrentLsn) then
    First := Second;
  if (First.MajorVersion = 2) and (First.MinorVersion = 0) then
    Exit(WriteRefusedFastStartup);
  if (First.ClientInUseList <> LogFileNoClient) and ((First.Flags and RestartAreaFlagVolumeIsClean) = 0) then
    Exit(WriteRefusedJournal);
  Result := WriteAllowed;
end;

{ --- hiberfil.sys ---------------------------------------------------- }

function CheckHibernation(Volume: PVolume): LongWord;
const
  HiberfilName: array[0..11] of Word = (Ord('h'), Ord('i'), Ord('b'), Ord('e'), Ord('r'), Ord('f'), Ord('i'),
    Ord('l'), Ord('.'), Ord('s'), Ord('y'), Ord('s'));
var
  Reader: TIndexReader;
  Match: TIndexMatch;
  Status: TFileSystemStatus;
  Buffer: PByte;
  Data: TNtfsStream;
  Magic: LongWord;
begin
  Status := OpenIndex(Volume, RecordRoot, Reader);
  if Status <> StatusSuccess then
    Exit(WriteRefusedDamaged);
  Status := FindName(Reader, @HiberfilName[0], Length(HiberfilName), False, Match);
  CloseIndex(Reader);
  if Status = StatusNotFound then
    Exit(WriteAllowed);
  if Status <> StatusSuccess then
    Exit(WriteRefusedDamaged);
  Buffer := AllocateRecordBuffer(Volume);
  if Buffer = nil then
    Exit(WriteRefusedDamaged);
  Status := ReadMftRecord(Volume, ReferenceRecord(Match.Reference), Buffer);
  if Status = StatusSuccess then
    Status := LoadStream(Volume, ReferenceRecord(Match.Reference), Buffer, AttributeData, nil, 0, Data);
  FreeKernelMemory(Buffer);
  if Status <> StatusSuccess then
    Exit(WriteRefusedDamaged);
  Result := WriteAllowed;
  { As ntfs-3g: a file too short for the header counts as hibernated. }
  if Data.DataSize < HibernationHeaderSize then
    Result := WriteRefusedHibernated
  else if ReadStreamSimply(Volume, Data, 0, 4, @Magic) <> StatusSuccess then
    Result := WriteRefusedDamaged
  else if (Magic = HibernationMagic) or (Magic = HibernationMagicUpper) then
    Result := WriteRefusedHibernated;
  FreeStream(Data);
end;

function FindWriteRefusal(Volume: PVolume): LongWord;
var
  Ntfs: PNtfsVolume;
begin
  Ntfs := NtfsDataOf(Volume);
  if Ntfs^.MajorVersion < 3 then
    Exit(WriteRefusedVersion);
  if (Ntfs^.VolumeFlags and VolumeFlagDirty) <> 0 then
    Exit(WriteRefusedDirty);
  Result := CheckLogFile(Volume);
  if Result = WriteAllowed then
    Result := CheckHibernation(Volume);
end;

{ --- While writing --------------------------------------------------- }

function WriteVolumeFlags(Volume: PVolume; Flags: Word): TFileSystemStatus;
var
  Buffer: PByte;
  Attribute: PAttributeHeader;
  Value: PByte;
  ValueLength: LongWord;
begin
  Buffer := AllocateRecordBuffer(Volume);
  if Buffer = nil then
    Exit(StatusOutOfMemory);
  Result := ReadMftRecord(Volume, RecordVolume, Buffer);
  if Result = StatusSuccess then
  begin
    Attribute := FindRecordAttribute(Buffer, AttributeVolumeInformation, nil, 0);
    Value := nil;
    if Attribute <> nil then
      Value := ResidentValue(Attribute, ValueLength);
    if (Value = nil) or (ValueLength < SizeOf(TVolumeInformation)) then
      Result := StatusCorrupted
    else
    begin
      PVolumeInformation(Value)^.Flags := Flags;
      Result := WriteMftRecord(Volume, RecordVolume, Buffer);
      if Result = StatusSuccess then
        NtfsDataOf(Volume)^.VolumeFlags := Flags;
    end;
  end;
  FreeKernelMemory(Buffer);
end;

{ Fills $LogFile with $FF bytes. }
function EmptyLogFile(Volume: PVolume): TFileSystemStatus;
const
  FillSize = 4096;
var
  Ntfs: PNtfsVolume;
  Buffer: PByte;
  Log: TNtfsStream;
  Fill: PByte;
  Index: LongWord;
  Run: PNtfsRun;
  Offset: QWord;
  Length: QWord;
  Piece: QWord;
begin
  Ntfs := NtfsDataOf(Volume);
  Buffer := AllocateRecordBuffer(Volume);
  if Buffer = nil then
    Exit(StatusOutOfMemory);
  Result := ReadMftRecord(Volume, RecordLogFile, Buffer);
  if Result = StatusSuccess then
    Result := LoadStream(Volume, RecordLogFile, Buffer, AttributeData, nil, 0, Log);
  FreeKernelMemory(Buffer);
  if Result <> StatusSuccess then
    Exit;
  if Log.IsResident then
  begin
    FreeStream(Log);
    Exit(StatusCorrupted);
  end;
  Fill := PByte(AllocateKernelMemory(FillSize));
  if Fill = nil then
  begin
    FreeStream(Log);
    Exit(StatusOutOfMemory);
  end;
  FillMemory(Fill, FillSize, $FF);
  Index := 0;
  while (Result = StatusSuccess) and (Index < Log.Runs.Count) do
  begin
    Run := @Log.Runs.Runs[Index];
    Inc(Index);
    if Run^.Lcn = NoCluster then
      Continue;
    Offset := ClusterOffset(Ntfs, QWord(Run^.Lcn));
    Length := Run^.Length shl Ntfs^.ClusterShift;
    while Length > 0 do
    begin
      Piece := FillSize;
      if Piece > Length then
        Piece := Length;
      if not VolumeWrite(Volume, Offset, Piece, Fill) then
      begin
        Result := StatusIoError;
        Break;
      end;
      Offset := Offset + Piece;
      Length := Length - Piece;
    end;
  end;
  FreeKernelMemory(Fill);
  FreeStream(Log);
end;

function BeginVolumeChange(Volume: PVolume): TFileSystemStatus;
var
  Ntfs: PNtfsVolume;
begin
  Ntfs := NtfsDataOf(Volume);
  if Ntfs^.IsMarkedDirty then
    Exit(StatusSuccess);
  if Volume^.IsReadOnly or (Ntfs^.WriteRefusal <> WriteAllowed) then
    Exit(StatusReadOnly);
  { The dirty mark reaches the disk before the journal goes, and both
    before any change. }
  Result := WriteVolumeFlags(Volume, Ntfs^.VolumeFlags or VolumeFlagDirty);
  if (Result = StatusSuccess) and not FlushCachedDevice(Volume^.Device) then
    Result := StatusIoError;
  if (Result = StatusSuccess) and not Ntfs^.LogFileIsEmpty then
  begin
    Result := EmptyLogFile(Volume);
    if (Result = StatusSuccess) and not FlushCachedDevice(Volume^.Device) then
      Result := StatusIoError;
    if Result = StatusSuccess then
      Ntfs^.LogFileIsEmpty := True;
  end;
  if Result = StatusSuccess then
    Ntfs^.IsMarkedDirty := True;
end;

function EndVolumeChanges(Volume: PVolume): TFileSystemStatus;
var
  Ntfs: PNtfsVolume;
begin
  Ntfs := NtfsDataOf(Volume);
  if not Ntfs^.IsMarkedDirty then
    Exit(StatusSuccess);
  { Everything else reaches the disk before the clean mark. }
  if not FlushCachedDevice(Volume^.Device) then
    Exit(StatusIoError);
  Result := WriteVolumeFlags(Volume, Ntfs^.VolumeFlags and not VolumeFlagDirty);
  if (Result = StatusSuccess) and not FlushCachedDevice(Volume^.Device) then
    Result := StatusIoError;
  if Result = StatusSuccess then
    Ntfs^.IsMarkedDirty := False;
end;

end.
