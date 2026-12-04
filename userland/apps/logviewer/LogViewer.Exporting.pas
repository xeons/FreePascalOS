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
  Exporting what the list shows - every record of the view, in its order
  - into a file: text lines, JSON (one object a line) or CSV with a
  header, as the file's name ends (.json, .csv, anything else text),
  through Logging.Export, a page of records at a time.
}
unit LogViewer.Exporting;

{$mode objfpc}
{$H+}

interface

uses
  LogViewer.RecordSource;

{ Writes the source's records to Path; the number written, or -1 when
  the file cannot be written. }
function ExportView(Source: TRecordSource; const Path: string): LongInt;

implementation

uses
  SysUtils,
  Classes,
  Sys.LogRecords,
  Logging.Export,
  Logging.TimeRanges;

function FormatOfPath(const Path: string): TLogExportFormat;
var
  Extension: string;
begin
  Extension := LowerCase(ExtractFileExt(Path));
  if Extension = '.json' then
    Result := ExportJson
  else if Extension = '.csv' then
    Result := ExportCsv
  else
    Result := ExportText;
end;

function ExportView(Source: TRecordSource; const Path: string): LongInt;
var
  Stream: TFileStream;
  Format: TLogExportFormat;
  Index: LongInt;
  LogRecord: TLogRecord;
  Text: string;
begin
  Format := FormatOfPath(Path);
  try
    Stream := TFileStream.Create(Path, fmCreate);
  except
    Exit(-1);
  end;
  Result := 0;
  try
    if Format = ExportCsv then
    begin
      Text := CsvHeaderLine + #10;
      Stream.WriteBuffer(Text[1], Length(Text));
    end;
    for Index := 0 to LongInt(Source.Count) - 1 do
    begin
      if not Source.RecordAt(Index, LogRecord) then
        Continue;
      Text := FormatRecord(LogRecord, Format, LocalOffsetAt(LogRecord.WallClockNanoseconds));
      Stream.WriteBuffer(Text[1], Length(Text));
      Inc(Result);
    end;
  finally
    Stream.Free;
  end;
end;

end.
