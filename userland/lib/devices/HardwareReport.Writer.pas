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
  The report being written: report.txt, gathered in memory and written
  at the end, and the binary files saved beside it (the ACPI tables,
  video BIOS images, EDIDs, the OpRegion), each named in the report.

  Text helpers keep the layout the same everywhere: sections with a
  rule under the title, "name: value" fields lined up, and hex dumps
  sixteen bytes a line with the offset, leaving out runs of zero lines.
}
unit HardwareReport.Writer;

{$mode objfpc}{$H+}

interface

uses
  Classes,
  SysUtils;

type
  TReportWriter = class
  private
    FLines: TStringList;
    FFolder: string;
    FSavedFiles: TStringList;
    FProblems: TStringList;
  public
    constructor Create(const Folder: string);
    destructor Destroy; override;
    procedure Section(const Title: string);
    procedure Line(const Text: string = '');
    { "  Name: value" with the names of one block lined up at Width. }
    procedure Field(const Name, Value: string; Width: Integer = 22);
    procedure HexDump(const Bytes: TBytes; Count: Integer = -1; Indent: string = '    ');
    { Saves Bytes as Name in the report's folder; the name it got, or ''
      (with a problem noted) if it could not be written. }
    function SaveBinary(const Name: string; const Bytes: TBytes): string;
    { Something the report could not find out, listed at its end. }
    procedure NoteProblem(const Text: string);
    { Writes report.txt; False if it could not. }
    function Finish(out ReportPath: string): Boolean;
    property Folder: string read FFolder;
    property SavedFiles: TStringList read FSavedFiles;
    { report.txt so far (a writer used for a part only, as the Device
      Manager's Details tab does, never Finishes). }
    property Lines: TStringList read FLines;
  end;

function Hex(Value: QWord; Digits: Integer): string;
function SizeText(Bytes: QWord): string;
{ Printable ASCII of Bytes[Start, Start + Count), others as '.'. }
function AsciiText(const Bytes: TBytes; Start, Count: Integer): string;
{ Little endian reads that give 0 past the end. }
function ReadByte(const Bytes: TBytes; Offset: Integer): Byte;
function ReadWord(const Bytes: TBytes; Offset: Integer): Word;
function ReadLong(const Bytes: TBytes; Offset: Integer): LongWord;
function ReadQuad(const Bytes: TBytes; Offset: Integer): QWord;
function BytesOf(Source: Pointer; Count: Integer): TBytes;

implementation

constructor TReportWriter.Create(const Folder: string);
begin
  inherited Create;
  FFolder := Folder;
  FLines := TStringList.Create;
  FSavedFiles := TStringList.Create;
  FProblems := TStringList.Create;
end;

destructor TReportWriter.Destroy;
begin
  FProblems.Free;
  FSavedFiles.Free;
  FLines.Free;
  inherited Destroy;
end;

procedure TReportWriter.Section(const Title: string);
begin
  if FLines.Count > 0 then
    FLines.Add('');
  FLines.Add(Title);
  FLines.Add(StringOfChar('=', Length(Title)));
end;

procedure TReportWriter.Line(const Text: string);
begin
  FLines.Add(Text);
end;

procedure TReportWriter.Field(const Name, Value: string; Width: Integer);
var
  Lead: string;
begin
  Lead := '  ' + Name + ':';
  if Length(Lead) < Width then
    Lead := Lead + StringOfChar(' ', Width - Length(Lead));
  FLines.Add(Lead + ' ' + Value);
end;

function LineIsZero(const Bytes: TBytes; Start, Finish: Integer): Boolean;
var
  Index: Integer;
begin
  for Index := Start to Finish - 1 do
    if Bytes[Index] <> 0 then
      Exit(False);
  Result := True;
end;

procedure TReportWriter.HexDump(const Bytes: TBytes; Count: Integer; Indent: string);
var
  Offset: Integer;
  LineEnd: Integer;
  Index: Integer;
  Text: string;
  Skipped: Boolean;
begin
  if (Count < 0) or (Count > Length(Bytes)) then
    Count := Length(Bytes);
  Offset := 0;
  Skipped := False;
  while Offset < Count do
  begin
    LineEnd := Offset + 16;
    if LineEnd > Count then
      LineEnd := Count;
    { A zero line is kept when it is the first or the last. }
    if (Offset > 0) and (LineEnd < Count) and LineIsZero(Bytes, Offset, LineEnd) then
    begin
      if not Skipped then
        FLines.Add(Indent + '*');
      Skipped := True;
      Inc(Offset, 16);
      Continue;
    end;
    Skipped := False;
    Text := Indent + Hex(Offset, 4) + ':';
    for Index := Offset to LineEnd - 1 do
      Text := Text + ' ' + Hex(Bytes[Index], 2);
    Text := Text + StringOfChar(' ', (16 - (LineEnd - Offset)) * 3) + '  ' + AsciiText(Bytes, Offset, LineEnd - Offset);
    FLines.Add(Text);
    Inc(Offset, 16);
  end;
end;

function TReportWriter.SaveBinary(const Name: string; const Bytes: TBytes): string;
var
  Stream: TFileStream;
begin
  Result := '';
  try
    Stream := TFileStream.Create(IncludeTrailingPathDelimiter(FFolder) + Name, fmCreate);
    try
      if Length(Bytes) > 0 then
        Stream.WriteBuffer(Bytes[0], Length(Bytes));
    finally
      Stream.Free;
    end;
    FSavedFiles.Add(Name);
    Result := Name;
  except
    on Error: Exception do
      NoteProblem('could not save ' + Name + ': ' + Error.Message);
  end;
end;

procedure TReportWriter.NoteProblem(const Text: string);
begin
  FProblems.Add(Text);
end;

function TReportWriter.Finish(out ReportPath: string): Boolean;
var
  Index: Integer;
begin
  Section('Files saved with this report');
  if FSavedFiles.Count = 0 then
    Line('  (none)');
  for Index := 0 to FSavedFiles.Count - 1 do
    Line('  ' + FSavedFiles[Index]);
  Section('What could not be found out');
  if FProblems.Count = 0 then
    Line('  (nothing)');
  for Index := 0 to FProblems.Count - 1 do
    Line('  ' + FProblems[Index]);
  ReportPath := IncludeTrailingPathDelimiter(FFolder) + 'report.txt';
  try
    FLines.SaveToFile(ReportPath);
    Result := True;
  except
    Result := False;
  end;
end;

function Hex(Value: QWord; Digits: Integer): string;
begin
  Result := IntToHex(Value, Digits);
end;

{ Whole units where the size is a whole number of them (BARs and ROMs
  are powers of two), else a tenth of the largest unit it reaches. }
function SizeText(Bytes: QWord): string;
const
  Gibibyte = QWord(1) shl 30;
  Mebibyte = QWord(1) shl 20;
begin
  if Bytes = 0 then
    Result := '0'
  else if (Bytes mod Gibibyte) = 0 then
    Result := IntToStr(Bytes div Gibibyte) + ' GiB'
  else if (Bytes mod Mebibyte) = 0 then
    Result := IntToStr(Bytes div Mebibyte) + ' MiB'
  else if Bytes >= Gibibyte then
    Result := Format('%.1f GiB', [Bytes / Gibibyte])
  else if Bytes >= Mebibyte then
    Result := Format('%.1f MiB', [Bytes / Mebibyte])
  else if (Bytes mod 1024) = 0 then
    Result := IntToStr(Bytes shr 10) + ' KiB'
  else
    Result := IntToStr(Bytes) + ' bytes';
end;

function AsciiText(const Bytes: TBytes; Start, Count: Integer): string;
var
  Index: Integer;
begin
  Result := '';
  for Index := Start to Start + Count - 1 do
    if (Index < Length(Bytes)) and (Bytes[Index] >= 32) and (Bytes[Index] < 127) then
      Result := Result + Chr(Bytes[Index])
    else
      Result := Result + '.';
end;

function ReadByte(const Bytes: TBytes; Offset: Integer): Byte;
begin
  if (Offset >= 0) and (Offset < Length(Bytes)) then
    Result := Bytes[Offset]
  else
    Result := 0;
end;

function ReadWord(const Bytes: TBytes; Offset: Integer): Word;
begin
  Result := ReadByte(Bytes, Offset) or (Word(ReadByte(Bytes, Offset + 1)) shl 8);
end;

function ReadLong(const Bytes: TBytes; Offset: Integer): LongWord;
begin
  Result := ReadWord(Bytes, Offset) or (LongWord(ReadWord(Bytes, Offset + 2)) shl 16);
end;

function ReadQuad(const Bytes: TBytes; Offset: Integer): QWord;
begin
  Result := ReadLong(Bytes, Offset) or (QWord(ReadLong(Bytes, Offset + 4)) shl 32);
end;

function BytesOf(Source: Pointer; Count: Integer): TBytes;
begin
  Result := nil;
  SetLength(Result, Count);
  if Count > 0 then
    Move(Source^, Result[0], Count);
end;

end.
