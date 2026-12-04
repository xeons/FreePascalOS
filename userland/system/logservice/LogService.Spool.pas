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
  The spool folder (/var/log/spool, root's alone): records programs
  wrote while the service was not running and could not hand over
  before they ended (Sys.Logging's SpoolQueued). At start the service
  makes the folder, takes every file's records as their writer's (the
  file says who: only root can write there) and removes the file.
}
unit LogService.Spool;

{$mode objfpc}
{$H+}

interface

uses
  Sys.LogRecords,
  LogService.Callers;

type
  TSpooledRecordHandler = procedure(const Writer: TLogCaller; var LogRecord: TLogRecord) of object;

{ Takes the spooled records, oldest file first; how many there were. }
function TakeSpooledRecords(const Directory: string; Handler: TSpooledRecordHandler): LongInt;
{ Makes the folder, root's alone. }
procedure PrepareSpoolDirectory(const Directory: string);

implementation

uses
  SysUtils,
  Classes,
  Abi.SystemCalls,
  Sys.Files,
  Sys.Logging,
  Sys.LogEncoding;

const
  FileLimit = 4 * 1024 * 1024;

procedure PrepareSpoolDirectory(const Directory: string);
begin
  CreateDirectory(PChar(Directory));
  ChangeMode(PChar(Directory), &700);
end;

function ReadWholeFile(const Path: string; out Bytes: TBytes): Boolean;
var
  Stream: TFileStream;
begin
  Bytes := nil;
  Result := False;
  try
    Stream := TFileStream.Create(Path, fmOpenRead or fmShareDenyNone);
    try
      if (Stream.Size <= 0) or (Stream.Size > FileLimit) then
        Exit;
      SetLength(Bytes, Stream.Size);
      Stream.ReadBuffer(Bytes[0], Stream.Size);
      Result := True;
    finally
      Stream.Free;
    end;
  except
    Result := False;
  end;
end;

function TakeFile(const Path: string; Handler: TSpooledRecordHandler): LongInt;
var
  Bytes: TBytes;
  Reader: TLogByteReader;
  Writer: TLogCaller;
  RecordLength: LongWord;
  LogRecord: TLogRecord;
begin
  Result := 0;
  if not ReadWholeFile(Path, Bytes) then
    Exit;
  StartReader(Reader, @Bytes[0], Length(Bytes));
  if TakeLongWord(Reader) <> SpoolMagic then
    Exit;
  Writer := Default(TLogCaller);
  Writer.ProcessId := TakeQWord(Reader);
  Writer.UserId := TakeLongWord(Reader);
  Writer.Executable := TakeText(Reader, 32);
  Writer.UserName := UserNameOf(Writer.UserId);
  while not Reader.Failed and (RemainingBytes(Reader) >= 4) do
  begin
    RecordLength := TakeLongWord(Reader);
    if RecordLength > RemainingBytes(Reader) then
      Break;
    if DecodeLogRecord(@Bytes[Reader.Position], RecordLength, LogRecord) then
    begin
      Handler(Writer, LogRecord);
      Inc(Result);
    end;
    Inc(Reader.Position, RecordLength);
  end;
end;

function TakeSpooledRecords(const Directory: string; Handler: TSpooledRecordHandler): LongInt;
var
  Search: TSearchRec;
  Names: TStringList;
  Index: LongInt;
begin
  Result := 0;
  Names := TStringList.Create;
  try
    if FindFirst(IncludeTrailingPathDelimiter(Directory) + '*.records', faAnyFile, Search) = 0 then
    begin
      repeat
        Names.Add(Search.Name);
      until FindNext(Search) <> 0;
      FindClose(Search);
    end;
    Names.Sort;
    for Index := 0 to Names.Count - 1 do
    begin
      Inc(Result, TakeFile(IncludeTrailingPathDelimiter(Directory) + Names[Index], Handler));
      DeleteFile(IncludeTrailingPathDelimiter(Directory) + Names[Index]);
    end;
  finally
    Names.Free;
  end;
end;

end.
