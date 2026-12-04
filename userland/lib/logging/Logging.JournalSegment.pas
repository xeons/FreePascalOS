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
  One segment of a channel's journal: its file of frames and its index
  (the layout is in Logging.JournalFormat).

  Opening a segment reads its index into memory and checks it against
  the frames: every entry must lie within the file, its last one must
  start a whole frame, and the frames after it (written before a crash
  could write their entries) are read and indexed. An index that does
  not agree is made again from the frames. Opened for writing (the
  newest segment), whatever follows the last whole frame - a frame torn
  by a crash - is cut off, and so is any index entry past the frames.

  Appending writes a frame with one write and its index entry with
  another; Sync makes both reach the disk.
}
unit Logging.JournalSegment;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Sys.LogRecords,
  Logging.JournalFormat;

type
  TJournalSegment = class
  private
    FDirectory: string;
    FNumber: LongWord;
    FChannelName: string;
    FHandle: THandle;
    FIndexHandle: THandle;
    FWritable: Boolean;
    FEntries: TJournalIndexEntries;
    FCount: LongInt;
    { Where the next frame goes: the end of the last whole one. }
    FEnd: Int64;
    FCreatedNanoseconds: Int64;
    FRepaired: Boolean;
    FSkippedFrames: LongInt;
    procedure AddEntry(const Entry: TJournalIndexEntry);
    function ReadExactly(Handle: THandle; Offset: Int64; var Buffer; Count: LongInt): Boolean;
    function FrameAt(Offset, FileSize: Int64; out Header: TJournalFrameHeader; out Body: TBytes): Boolean;
    function NextWholeFrame(From, FileSize: Int64): Int64;
    procedure ScanFrames(From, FileSize: Int64);
    function LoadIndex(FileSize: Int64): Boolean;
    procedure RewriteIndex;
    function GetEntry(Index: LongInt): TJournalIndexEntry;
    function GetByteSize: Int64;
  public
    { Opens segment Number of the channel folder Directory: nil if its
      file is missing or not a segment. }
    class function OpenExisting(const Directory: string; Number: LongWord; Writable: Boolean): TJournalSegment;
    { Makes a new, empty segment (writable); nil if it cannot. }
    class function CreateNew(const Directory: string; Number: LongWord; const ChannelName: string;
      NowNanoseconds: Int64): TJournalSegment;
    destructor Destroy; override;
    { Adds LogRecord as a frame; False if it could not be written. }
    function Append(const LogRecord: TLogRecord): Boolean;
    { Reads record Index (0 first); False if its frame is not whole. }
    function ReadRecord(Index: LongInt; out LogRecord: TLogRecord): Boolean;
    procedure Sync;
    { Closes the files and removes them. }
    procedure DeleteFiles;
    { The index of the first record at or after Nanoseconds (Count if
      none): records are kept in the order they came, which is the
      order of their times but for a clock set back. }
    function FirstAtOrAfter(Nanoseconds: Int64): LongInt;
    property Number: LongWord read FNumber;
    property Count: LongInt read FCount;
    property Entries[Index: LongInt]: TJournalIndexEntry read GetEntry;
    property ByteSize: Int64 read GetByteSize;
    property Writable: Boolean read FWritable;
    property CreatedNanoseconds: Int64 read FCreatedNanoseconds;
    { The index had to be made again, or a torn frame was cut off. }
    property Repaired: Boolean read FRepaired;
    { Damaged frames passed over while reading the segment. }
    property SkippedFrames: LongInt read FSkippedFrames;
  end;

implementation

uses
  Logging.FileSync;

const
  NoHandle = THandle(-1);
  { The longest a body can be (Sys.LogRecords' limits, with room). }
  BodyLimit = 64 * 1024;

function HandleIsValid(Handle: THandle): Boolean;
begin
  Result := (Handle <> NoHandle) and (Int64(Handle) >= 0);
end;

{ --- Opening -------------------------------------------------------------------- }

class function TJournalSegment.OpenExisting(const Directory: string; Number: LongWord;
  Writable: Boolean): TJournalSegment;
var
  Path: string;
  Mode: LongInt;
  Header: TJournalSegmentHeader;
  FileSize: Int64;
begin
  Result := nil;
  Path := IncludeTrailingPathDelimiter(Directory) + SegmentFileName(Number);
  if Writable then
    Mode := fmOpenReadWrite or fmShareDenyNone
  else
    Mode := fmOpenRead or fmShareDenyNone;
  Result := TJournalSegment.Create;
  Result.FDirectory := Directory;
  Result.FNumber := Number;
  Result.FWritable := Writable;
  Result.FIndexHandle := NoHandle;
  Result.FHandle := FileOpen(Path, Mode);
  if not HandleIsValid(Result.FHandle) then
  begin
    Result.FHandle := NoHandle;
    FreeAndNil(Result);
    Exit;
  end;
  FileSize := FileSeek(Result.FHandle, Int64(0), fsFromEnd);
  if (FileSize < JournalSegmentHeaderBytes) or
     not Result.ReadExactly(Result.FHandle, 0, Header, SizeOf(Header)) or not SegmentHeaderIsValid(Header) or
     (Header.SegmentNumber <> Number) then
  begin
    FreeAndNil(Result);
    Exit;
  end;
  Result.FChannelName := StrPas(PChar(@Header.ChannelName[0]));
  Result.FCreatedNanoseconds := Header.CreatedNanoseconds;
  if not Result.LoadIndex(FileSize) then
  begin
    Result.FCount := 0;
    Result.FEnd := JournalSegmentHeaderBytes;
    Result.ScanFrames(JournalSegmentHeaderBytes, FileSize);
    Result.FRepaired := True;
  end;
  if Writable then
  begin
    if Result.FEnd < FileSize then
    begin
      FileTruncate(Result.FHandle, Result.FEnd);
      Result.FRepaired := True;
    end;
    Path := IncludeTrailingPathDelimiter(Directory) + IndexFileName(Number);
    if Result.FRepaired or not FileExists(Path) then
      Result.RewriteIndex
    else
    begin
      Result.FIndexHandle := FileOpen(Path, fmOpenReadWrite or fmShareDenyNone);
      if not HandleIsValid(Result.FIndexHandle) then
        Result.RewriteIndex
      else
      begin
        FileTruncate(Result.FIndexHandle, Int64(Result.FCount) * JournalIndexEntryBytes);
        FileSeek(Result.FIndexHandle, Int64(Result.FCount) * JournalIndexEntryBytes, fsFromBeginning);
      end;
    end;
  end;
end;

class function TJournalSegment.CreateNew(const Directory: string; Number: LongWord; const ChannelName: string;
  NowNanoseconds: Int64): TJournalSegment;
var
  Header: TJournalSegmentHeader;
begin
  Result := TJournalSegment.Create;
  Result.FDirectory := Directory;
  Result.FNumber := Number;
  Result.FChannelName := ChannelName;
  Result.FWritable := True;
  Result.FCreatedNanoseconds := NowNanoseconds;
  Result.FIndexHandle := NoHandle;
  Result.FHandle := FileCreate(IncludeTrailingPathDelimiter(Directory) + SegmentFileName(Number));
  if not HandleIsValid(Result.FHandle) then
  begin
    Result.FHandle := NoHandle;
    FreeAndNil(Result);
    Exit;
  end;
  Header := MakeSegmentHeader(Number, ChannelName, NowNanoseconds);
  if FileWrite(Result.FHandle, Header, SizeOf(Header)) <> SizeOf(Header) then
  begin
    Result.DeleteFiles;
    FreeAndNil(Result);
    Exit;
  end;
  Result.FEnd := JournalSegmentHeaderBytes;
  Result.FIndexHandle := FileCreate(IncludeTrailingPathDelimiter(Directory) + IndexFileName(Number));
  if not HandleIsValid(Result.FIndexHandle) then
    Result.FIndexHandle := NoHandle;
end;

destructor TJournalSegment.Destroy;
begin
  if HandleIsValid(FHandle) then
    FileClose(FHandle);
  if HandleIsValid(FIndexHandle) then
    FileClose(FIndexHandle);
  inherited Destroy;
end;

procedure TJournalSegment.DeleteFiles;
begin
  if HandleIsValid(FHandle) then
    FileClose(FHandle);
  if HandleIsValid(FIndexHandle) then
    FileClose(FIndexHandle);
  FHandle := NoHandle;
  FIndexHandle := NoHandle;
  DeleteFile(IncludeTrailingPathDelimiter(FDirectory) + SegmentFileName(FNumber));
  DeleteFile(IncludeTrailingPathDelimiter(FDirectory) + IndexFileName(FNumber));
  FCount := 0;
  FEntries := nil;
end;

{ --- Reading frames --------------------------------------------------------------- }

function TJournalSegment.ReadExactly(Handle: THandle; Offset: Int64; var Buffer; Count: LongInt): Boolean;
var
  Done: LongInt;
  Got: LongInt;
begin
  if FileSeek(Handle, Offset, fsFromBeginning) <> Offset then
    Exit(False);
  Done := 0;
  while Done < Count do
  begin
    Got := FileRead(Handle, PByte(@Buffer)[Done], Count - Done);
    if Got <= 0 then
      Exit(False);
    Inc(Done, Got);
  end;
  Result := True;
end;

function TJournalSegment.FrameAt(Offset, FileSize: Int64; out Header: TJournalFrameHeader; out Body: TBytes): Boolean;
begin
  Body := nil;
  Result := False;
  if Offset + JournalFrameHeaderBytes > FileSize then
    Exit;
  if not ReadExactly(FHandle, Offset, Header, SizeOf(Header)) or not FrameHeaderIsWhole(Header) then
    Exit;
  if (Header.BodyLength = 0) or (Header.BodyLength > BodyLimit) or
     (Offset + JournalFrameHeaderBytes + Header.BodyLength > FileSize) then
    Exit;
  SetLength(Body, Header.BodyLength);
  if not ReadExactly(FHandle, Offset + JournalFrameHeaderBytes, Body[0], Header.BodyLength) then
    Exit;
  Result := BodyChecksum(@Body[0], Header.BodyLength) = Header.BodyChecksum;
end;

{ The offset of the next whole frame after a damaged one at From, or -1. }
function TJournalSegment.NextWholeFrame(From, FileSize: Int64): Int64;
var
  Offset: Int64;
  Header: TJournalFrameHeader;
  Body: TBytes;
begin
  Offset := From + JournalFrameAlignment;
  while Offset + JournalFrameHeaderBytes <= FileSize do
  begin
    if FrameAt(Offset, FileSize, Header, Body) then
      Exit(Offset);
    Inc(Offset, JournalFrameAlignment);
  end;
  Result := -1;
end;

procedure TJournalSegment.ScanFrames(From, FileSize: Int64);
var
  Offset: Int64;
  Header: TJournalFrameHeader;
  Body: TBytes;
  LogRecord: TLogRecord;
  Next: Int64;
begin
  Offset := From;
  while Offset + JournalFrameHeaderBytes <= FileSize do
  begin
    if not FrameAt(Offset, FileSize, Header, Body) or not DecodeLogRecord(@Body[0], Length(Body), LogRecord) then
    begin
      Next := NextWholeFrame(Offset, FileSize);
      if Next < 0 then
        Break;
      Inc(FSkippedFrames);
      Offset := Next;
      Continue;
    end;
    AddEntry(MakeIndexEntry(LogRecord, LongWord(Offset), FrameLengthFor(Header.BodyLength)));
    Offset := Offset + FrameLengthFor(Header.BodyLength);
    FEnd := Offset;
  end;
  if FEnd > FileSize then
    FEnd := FileSize;
end;

{ --- The index -------------------------------------------------------------------- }

procedure TJournalSegment.AddEntry(const Entry: TJournalIndexEntry);
begin
  if FCount >= Length(FEntries) then
    SetLength(FEntries, FCount * 2 + 64);
  FEntries[FCount] := Entry;
  Inc(FCount);
end;

function TJournalSegment.LoadIndex(FileSize: Int64): Boolean;
var
  Handle: THandle;
  IndexSize: Int64;
  EntryCount: LongInt;
  Header: TJournalFrameHeader;
  Body: TBytes;
  Last: TJournalIndexEntry;
  Index: LongInt;
begin
  Result := False;
  FCount := 0;
  FEntries := nil;
  FEnd := JournalSegmentHeaderBytes;
  Handle := FileOpen(IncludeTrailingPathDelimiter(FDirectory) + IndexFileName(FNumber), fmOpenRead or fmShareDenyNone);
  if not HandleIsValid(Handle) then
    Exit;
  try
    IndexSize := FileSeek(Handle, Int64(0), fsFromEnd);
    EntryCount := IndexSize div JournalIndexEntryBytes;
    SetLength(FEntries, EntryCount);
    if (EntryCount > 0) and not ReadExactly(Handle, 0, FEntries[0], EntryCount * JournalIndexEntryBytes) then
      Exit;
  finally
    FileClose(Handle);
  end;
  { Every entry in order, inside the file, one after another. }
  for Index := 0 to EntryCount - 1 do
  begin
    if (FEntries[Index].Offset < JournalSegmentHeaderBytes) or
       (Int64(FEntries[Index].Offset) + FEntries[Index].FrameLength > FileSize) then
      Exit;
    if (Index > 0) and (FEntries[Index].Offset < FEntries[Index - 1].Offset + FEntries[Index - 1].FrameLength) then
      Exit;
  end;
  FCount := EntryCount;
  if EntryCount > 0 then
  begin
    Last := FEntries[EntryCount - 1];
    if not FrameAt(Last.Offset, FileSize, Header, Body) or (FrameLengthFor(Header.BodyLength) <> Last.FrameLength) then
    begin
      FCount := 0;
      Exit;
    end;
    FEnd := Int64(Last.Offset) + Last.FrameLength;
  end;
  { Frames written after the index's last entry (a crash between the
    two writes). }
  Index := FCount;
  ScanFrames(FEnd, FileSize);
  if FCount <> Index then
    FRepaired := True;
  Result := True;
end;

procedure TJournalSegment.RewriteIndex;
var
  Path: string;
begin
  if HandleIsValid(FIndexHandle) then
    FileClose(FIndexHandle);
  Path := IncludeTrailingPathDelimiter(FDirectory) + IndexFileName(FNumber);
  FIndexHandle := FileCreate(Path);
  if not HandleIsValid(FIndexHandle) then
  begin
    FIndexHandle := NoHandle;
    Exit;
  end;
  if FCount > 0 then
    FileWrite(FIndexHandle, FEntries[0], FCount * JournalIndexEntryBytes);
end;

function TJournalSegment.GetEntry(Index: LongInt): TJournalIndexEntry;
begin
  Result := FEntries[Index];
end;

function TJournalSegment.GetByteSize: Int64;
begin
  Result := FEnd + Int64(FCount) * JournalIndexEntryBytes;
end;

function TJournalSegment.FirstAtOrAfter(Nanoseconds: Int64): LongInt;
var
  Low: LongInt;
  High: LongInt;
  Middle: LongInt;
begin
  Low := 0;
  High := FCount;
  while Low < High do
  begin
    Middle := (Low + High) div 2;
    if FEntries[Middle].WallClockNanoseconds < Nanoseconds then
      Low := Middle + 1
    else
      High := Middle;
  end;
  Result := Low;
end;

{ --- Writing and reading records ------------------------------------------------- }

function TJournalSegment.Append(const LogRecord: TLogRecord): Boolean;
var
  Body: TBytes;
  Frame: TBytes;
  Header: TJournalFrameHeader;
  FrameLength: LongWord;
  Entry: TJournalIndexEntry;
begin
  Result := False;
  if not FWritable or not HandleIsValid(FHandle) then
    Exit;
  Body := EncodeLogRecord(LogRecord);
  FrameLength := FrameLengthFor(Length(Body));
  Frame := nil;
  SetLength(Frame, FrameLength);
  FillChar(Frame[0], FrameLength, 0);
  Header := MakeFrameHeader(@Body[0], Length(Body));
  Move(Header, Frame[0], SizeOf(Header));
  Move(Body[0], Frame[JournalFrameHeaderBytes], Length(Body));
  if FileSeek(FHandle, FEnd, fsFromBeginning) <> FEnd then
    Exit;
  if FileWrite(FHandle, Frame[0], FrameLength) <> LongInt(FrameLength) then
  begin
    { Whatever part went is cut off again. }
    FileTruncate(FHandle, FEnd);
    Exit;
  end;
  Entry := MakeIndexEntry(LogRecord, LongWord(FEnd), FrameLength);
  AddEntry(Entry);
  FEnd := FEnd + FrameLength;
  if HandleIsValid(FIndexHandle) then
    FileWrite(FIndexHandle, Entry, SizeOf(Entry));
  Result := True;
end;

function TJournalSegment.ReadRecord(Index: LongInt; out LogRecord: TLogRecord): Boolean;
var
  Header: TJournalFrameHeader;
  Body: TBytes;
begin
  LogRecord := Default(TLogRecord);
  if (Index < 0) or (Index >= FCount) or not HandleIsValid(FHandle) then
    Exit(False);
  Result := FrameAt(FEntries[Index].Offset, FEnd, Header, Body) and DecodeLogRecord(@Body[0], Length(Body), LogRecord);
end;

procedure TJournalSegment.Sync;
begin
  if HandleIsValid(FHandle) then
    SyncFileHandle(FHandle);
  if HandleIsValid(FIndexHandle) then
    SyncFileHandle(FIndexHandle);
end;

end.
