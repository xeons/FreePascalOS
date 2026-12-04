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
  The journal's files: how a channel's records lie on the disk.

  A channel is a folder of segments, NNNNNNNN.journal (the number counts
  up from 1), each with an index beside it, NNNNNNNN.index. Records are
  only ever added at the end of the newest segment; when it reaches its
  size it is closed and the next one started, and whole segments go
  when the channel is over its size or its records are older than it
  keeps them (Logging.Journal).

  A segment starts with a TJournalSegmentHeader (64 bytes: the magic
  "FPOSJRNL", the format's version, the segment's number, the channel's
  name, when it was made), then frames, each 8-byte aligned:

    TJournalFrameHeader (16 bytes): the magic "LREC", the body's length,
      the CRC-32C of the body, the CRC-32C of the three before
    the body: the record's binary form (Sys.LogRecords)
    zeros to the next multiple of 8

  A frame is whole only when both checksums are right and its body
  lies inside the file. Reading stops at the first frame that is not:
  a write cut short by a crash or a power cut leaves at most a torn last
  frame, which is skipped (and cut off before the next record is added).
  A damaged frame in the middle is passed over by looking for the next
  whole one at the following 8-byte boundaries.

  The index has a TJournalIndexEntry (48 bytes) for each frame, in the
  same order: where the frame is, its sequence number, time, severity,
  process, user, event id and a hash of its source, so that a query
  picks the records it wants (and a time range finds its first record
  by a binary search) without reading the bodies. The index is only a
  help: whatever it lacks after a crash is made again from the segment
  when the segment is opened, and an entry that does not agree with its
  frame makes the index be made again from the start.
}
unit Logging.JournalFormat;

{$mode objfpc}
{$H+}

interface

uses
  Sys.LogRecords;

const
  JournalVersion = 1;
  JournalSegmentHeaderBytes = 64;
  JournalFrameHeaderBytes = 16;
  JournalIndexEntryBytes = 48;
  JournalFrameAlignment = 8;
  JournalChannelNameBytes = 32;
  { 'LREC' little endian. }
  JournalFrameMagic = $4345524C;
  JournalSegmentMagic: array[0..7] of Char = ('F', 'P', 'O', 'S', 'J', 'R', 'N', 'L');
  JournalSegmentExtension = '.journal';
  JournalIndexExtension = '.index';

type
  TJournalSegmentHeader = packed record
    Magic: array[0..7] of Char;
    Version: LongWord;
    HeaderBytes: LongWord;
    SegmentNumber: LongWord;
    Reserved1: LongWord;
    CreatedNanoseconds: Int64;
    ChannelName: array[0..JournalChannelNameBytes - 1] of Char;
  end;

  TJournalFrameHeader = packed record
    Magic: LongWord;
    BodyLength: LongWord;
    BodyChecksum: LongWord;
    HeaderChecksum: LongWord;
  end;

  TJournalIndexEntry = packed record
    Offset: LongWord;
    { The frame's whole length (header, body and padding). }
    FrameLength: LongWord;
    Sequence: QWord;
    WallClockNanoseconds: Int64;
    ProcessId: LongWord;
    UserId: LongWord;
    EventId: LongWord;
    SourceHash: LongWord;
    Severity: Byte;
    Flags: Byte;
    Reserved: Word;
    BootNumber: LongWord;
  end;
  PJournalIndexEntry = ^TJournalIndexEntry;
  TJournalIndexEntries = array of TJournalIndexEntry;

{ The frame's length for a body of BodyLength bytes. }
function FrameLengthFor(BodyLength: LongWord): LongWord;
{ The header for Body (Count bytes). }
function MakeFrameHeader(Body: PByte; Count: LongWord): TJournalFrameHeader;
{ Whether Header is a frame header (its own checksum right). }
function FrameHeaderIsWhole(const Header: TJournalFrameHeader): Boolean;
function BodyChecksum(Body: PByte; Count: LongWord): LongWord;
function MakeSegmentHeader(SegmentNumber: LongWord; const ChannelName: string;
  CreatedNanoseconds: Int64): TJournalSegmentHeader;
function SegmentHeaderIsValid(const Header: TJournalSegmentHeader): Boolean;
{ The index entry of LogRecord kept at Offset in a frame of FrameLength. }
function MakeIndexEntry(const LogRecord: TLogRecord; Offset, FrameLength: LongWord): TJournalIndexEntry;
{ FNV-1a of the source's name, lower case: what the index keeps. }
function SourceHash(const Source: string): LongWord;
{ The file names of segment Number. }
function SegmentFileName(Number: LongWord): string;
function IndexFileName(Number: LongWord): string;
{ The number in a segment's file name; False if Name is not one. }
function ParseSegmentFileName(const Name: string; out Number: LongWord): Boolean;

implementation

uses
  SysUtils,
  Crypto.Checksums;

function FrameLengthFor(BodyLength: LongWord): LongWord;
begin
  Result := JournalFrameHeaderBytes + BodyLength;
  Result := (Result + JournalFrameAlignment - 1) and not LongWord(JournalFrameAlignment - 1);
end;

function BodyChecksum(Body: PByte; Count: LongWord): LongWord;
begin
  Result := Crc32cFinish(Crc32cUpdate(Crc32cInitial, Body, Count));
end;

function HeaderChecksumOf(const Header: TJournalFrameHeader): LongWord;
begin
  Result := Crc32cFinish(Crc32cUpdate(Crc32cInitial, @Header, 12));
end;

function MakeFrameHeader(Body: PByte; Count: LongWord): TJournalFrameHeader;
begin
  Result.Magic := JournalFrameMagic;
  Result.BodyLength := Count;
  Result.BodyChecksum := BodyChecksum(Body, Count);
  Result.HeaderChecksum := HeaderChecksumOf(Result);
end;

function FrameHeaderIsWhole(const Header: TJournalFrameHeader): Boolean;
begin
  Result := (Header.Magic = JournalFrameMagic) and (Header.HeaderChecksum = HeaderChecksumOf(Header));
end;

function MakeSegmentHeader(SegmentNumber: LongWord; const ChannelName: string;
  CreatedNanoseconds: Int64): TJournalSegmentHeader;
var
  Count: LongInt;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result.Magic := JournalSegmentMagic;
  Result.Version := JournalVersion;
  Result.HeaderBytes := JournalSegmentHeaderBytes;
  Result.SegmentNumber := SegmentNumber;
  Result.CreatedNanoseconds := CreatedNanoseconds;
  Count := Length(ChannelName);
  if Count > JournalChannelNameBytes - 1 then
    Count := JournalChannelNameBytes - 1;
  if Count > 0 then
    Move(ChannelName[1], Result.ChannelName[0], Count);
end;

function SegmentHeaderIsValid(const Header: TJournalSegmentHeader): Boolean;
begin
  Result := CompareByte(Header.Magic, JournalSegmentMagic, 8) = 0;
  Result := Result and (Header.Version = JournalVersion) and (Header.HeaderBytes = JournalSegmentHeaderBytes);
end;

function SourceHash(const Source: string): LongWord;
var
  Index: LongInt;
  Lower: string;
begin
  Lower := LowerCase(Source);
  Result := 2166136261;
  for Index := 1 to Length(Lower) do
  begin
    Result := Result xor Ord(Lower[Index]);
    Result := LongWord(QWord(Result) * 16777619);
  end;
end;

function MakeIndexEntry(const LogRecord: TLogRecord; Offset, FrameLength: LongWord): TJournalIndexEntry;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result.Offset := Offset;
  Result.FrameLength := FrameLength;
  Result.Sequence := LogRecord.Sequence;
  Result.WallClockNanoseconds := LogRecord.WallClockNanoseconds;
  Result.ProcessId := LongWord(LogRecord.ProcessId);
  Result.UserId := LogRecord.UserId;
  Result.EventId := LogRecord.EventId;
  Result.SourceHash := SourceHash(LogRecord.Source);
  Result.Severity := Ord(LogRecord.Severity);
  Result.Flags := LogRecord.Flags;
  Result.BootNumber := LogRecord.BootNumber;
end;

function SegmentFileName(Number: LongWord): string;
begin
  Result := Format('%.8d', [Number]) + JournalSegmentExtension;
end;

function IndexFileName(Number: LongWord): string;
begin
  Result := Format('%.8d', [Number]) + JournalIndexExtension;
end;

function ParseSegmentFileName(const Name: string; out Number: LongWord): Boolean;
var
  Digits: string;
  Value: LongInt;
begin
  Number := 0;
  Result := False;
  if (Length(Name) <> 8 + Length(JournalSegmentExtension)) or
     (Copy(Name, 9, Length(JournalSegmentExtension)) <> JournalSegmentExtension) then
    Exit;
  Digits := Copy(Name, 1, 8);
  if not TryStrToInt(Digits, Value) or (Value <= 0) then
    Exit;
  Number := LongWord(Value);
  Result := True;
end;

end.
