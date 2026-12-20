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
  user-N.log: the user log (Io.UserLog: what the log service kept, a
  line a record) written beside boot-N.log by the boot log's thread
  (Io.BootLogFile), which opens it with the same N and writes what is
  new every second, as it writes the kernel's log, from the first line
  kept. A file is not written past MaximumUserLogFileBytes; bytes the
  ring lost before they were written are said.
}
unit Io.UserLogFile;

{$mode objfpc}
{$pointermath on}

interface

const
  UserLogNamePrefix = 'user-';
  MaximumUserLogFileBytes = QWord(32) * 1024 * 1024;

{ Opens (made new, empty) Path for the user log; False if it could not. }
function OpenUserLogFile(Path: PChar): Boolean;
{ Writes what is new and puts it on the disk; False once the file can
  take no more (or there is none). }
function WriteNewUserLogLines: Boolean;

implementation

uses
  Runtime.Text,
  FileSystem.Types,
  FileSystem.Files,
  Memory.KernelHeap,
  Io.UserLog;

const
  ChunkBytes = 16 * 1024;
  FullNote: PChar = '[userlog] the file is full: the rest of this boot''s user log is not kept'#10;

var
  UserFile: POpenFile;
  Chunk: PChar;
  Position: QWord;
  BytesWritten: QWord;
  IsFull: Boolean;

function OpenUserLogFile(Path: PChar): Boolean;
begin
  Result := False;
  if Chunk = nil then
    Chunk := PChar(AllocateKernelMemory(ChunkBytes));
  if Chunk = nil then
    Exit;
  Result := OpenFile(Path, OpenForWriting or OpenCreate or OpenTruncate, UserFile) = StatusSuccess;
  if not Result then
    UserFile := nil;
end;

function WriteBytes(Bytes: PChar; Count: QWord): Boolean;
var
  Written: QWord;
begin
  Result := (WriteToFile(UserFile, Bytes, Count, Written) = StatusSuccess) and (Written = Count);
  Inc(BytesWritten, Count);
end;

function WriteNewUserLogLines: Boolean;
var
  Count: PtrUInt;
  Lost: QWord;
  Wrote: Boolean;
  Note: array[0..95] of Char;
  Digits: TNumberText;
begin
  Result := (UserFile <> nil) and not IsFull;
  if not Result then
    Exit;
  Wrote := False;
  repeat
    Count := ReadUserLog(Position, Chunk, ChunkBytes, Lost);
    if Lost > 0 then
    begin
      CopyText(@Note[0], '[userlog] bytes lost here: ', SizeOf(Note));
      CopyText(@Note[TextLength(@Note[0])], FormatDecimal(Lost, Digits), 24);
      CopyText(@Note[TextLength(@Note[0])], #10, 2);
      if not WriteBytes(@Note[0], TextLength(@Note[0])) then
        Exit(False);
    end;
    if Count = 0 then
      Break;
    if BytesWritten + Count >= MaximumUserLogFileBytes then
    begin
      WriteBytes(FullNote, TextLength(FullNote));
      IsFull := True;
      SyncFile(UserFile, True);
      Exit(False);
    end;
    if not WriteBytes(Chunk, Count) then
      Exit(False);
    Wrote := True;
  until False;
  if Wrote then
    SyncFile(UserFile, True);
end;

end.
