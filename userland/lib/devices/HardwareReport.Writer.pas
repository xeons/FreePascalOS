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
  at the end, and the files saved beside it (the ACPI tables, video
  BIOS images, EDIDs, the OpRegion, USB descriptors, codec dumps...),
  each named in the report.

  report.txt starts with what a driver developer reads first (Head: the
  driver coverage summary), then the index of every file of the folder
  with what it is and its size, then the sections, then what could not
  be found out.

  The folder has a budget (SpaceLimit: the boot stick is small and holds
  the boot files and other machines' reports too): a file larger than
  MaximumFileBytes, or one the budget has no room left for, is not
  written, and the index says so; once something was left out for want
  of room, report.txt says it at its top (OutOfSpace).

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

const
  { A single file larger than this is left out (noted in the index). }
  MaximumFileBytes = 8 * 1024 * 1024;
  { What report.txt itself is allowed when the budget is counted. }
  ReportTextReserve = 2 * 1024 * 1024;

type
  TReportWriter = class
  private
    FLines: TStringList;
    FHead: TStringList;
    FFolder: string;
    FSavedFiles: TStringList;
    FFileSizes: array of QWord;
    FFileDescriptions: TStringList;
    FSkipped: TStringList;
    FProblems: TStringList;
    FSpaceLimit: QWord;
    FUsedBytes: QWord;
    FOutOfSpace: Boolean;
    FReportBytes: QWord;
    procedure Remember(const Name: string; Size: QWord; const Description: string);
  public
    constructor Create(const Folder: string);
    destructor Destroy; override;
    procedure Section(const Title: string);
    procedure Line(const Text: string = '');
    { A line for the top of report.txt, before the index. }
    procedure Head(const Text: string = '');
    { "  Name: value" with the names of one block lined up at Width. }
    procedure Field(const Name, Value: string; Width: Integer = 22);
    procedure HexDump(const Bytes: TBytes; Count: Integer = -1; Indent: string = '    ');
    { Saves Bytes as Name in the report's folder (its folders made); the
      name it got, or '' (noted) if it could not be written or did not
      fit. Description says what it is in the index ('' guesses it from
      the name). }
    function SaveBinary(const Name: string; const Bytes: TBytes; const Description: string = ''): string;
    function SaveText(const Name: string; Text: TStrings; const Description: string = ''): string;
    { Whether a file of Size bytes fits (noted as left out if not, with
      Name); for files written by other means, which then call NoteFile. }
    function MayWrite(const Name: string; Size: QWord): Boolean;
    procedure NoteFile(const Name: string; Size: QWord; const Description: string = '');
    { Something the report could not find out, listed at its end. }
    procedure NoteProblem(const Text: string);
    { Writes report.txt; False if it could not. }
    function Finish(out ReportPath: string): Boolean;
    { The lines report.txt has so far, in the order it will have them. }
    function WholeText: TStringList;
    { What the files written take (report.txt included once Finished). }
    function TotalBytes: QWord;
    property Folder: string read FFolder;
    property SavedFiles: TStringList read FSavedFiles;
    { Bytes the folder may take (0: no limit). }
    property SpaceLimit: QWord read FSpaceLimit write FSpaceLimit;
    { Something was left out for want of room. }
    property OutOfSpace: Boolean read FOutOfSpace;
    { report.txt so far (a writer used for a part only, as the Device
      Manager's Details tab does, never Finishes). }
    property Lines: TStringList read FLines;
  end;

{ What a report's file is, from its name ("acpi/DSDT.dat": an ACPI
  table). }
function DescribeReportFile(const Name: string): string;

const
  { Longer than this, only the maker's first word is kept; the name is
    never longer than MachineFolderNameLength. }
  MachineFolderShortLength = 40;
  MachineFolderNameLength = 48;

{ Text made safe for a FAT folder name: letters and digits kept, every
  run of anything else one '-', none at either end, at most
  MaximumLength characters. }
function SafeFolderName(const Text: string; MaximumLength: Integer): string;
{ A report's folder name: report-YYYYMMDD-HHNNSS-MACHINE (Machine made
  safe), with -Attempt after it from the second attempt on, when a
  folder of that name is there already. }
function ReportFolderName(When: TDateTime; const Machine: string; Attempt: Integer): string;
{ The machine's part of the folder name from SMBIOS's maker and product:
  "Framework" "Laptop 16" is Framework-Laptop-16; the maker left out
  when the product names it already, only its first word when the two
  are too long ("Micro-Star International Co., Ltd." "Raider GE76 12UE"
  is Micro-Star-Raider-GE76-12UE). }
function MachineFolderText(const Maker, Product: string): string;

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

function SafeFolderName(const Text: string; MaximumLength: Integer): string;
var
  Character: Char;
begin
  Result := '';
  for Character in Text do
    if Character in ['A'..'Z', 'a'..'z', '0'..'9'] then
      Result := Result + Character
    else if (Result <> '') and (Result[Length(Result)] <> '-') then
      Result := Result + '-';
  if Length(Result) > MaximumLength then
    SetLength(Result, MaximumLength);
  while (Result <> '') and (Result[Length(Result)] = '-') do
    SetLength(Result, Length(Result) - 1);
end;

function MachineFolderText(const Maker, Product: string): string;
var
  FirstWord: string;
  Cut: Integer;
begin
  if Maker = '' then
    Exit(SafeFolderName(Product, MachineFolderNameLength));
  if Pos(LowerCase(Maker), LowerCase(Product)) > 0 then
    Exit(SafeFolderName(Product, MachineFolderNameLength));
  Result := SafeFolderName(Maker + ' ' + Product, 255);
  if Length(Result) <= MachineFolderShortLength then
    Exit;
  FirstWord := Trim(Maker);
  Cut := Pos(' ', FirstWord);
  if Cut > 0 then
    SetLength(FirstWord, Cut - 1);
  Cut := Pos(',', FirstWord);
  if Cut > 0 then
    SetLength(FirstWord, Cut - 1);
  if Pos(LowerCase(FirstWord), LowerCase(Product)) > 0 then
    FirstWord := '';
  Result := SafeFolderName(FirstWord + ' ' + Product, 255);
  if Length(Result) > MachineFolderNameLength then
  begin
    { At a '-' where there is one. }
    SetLength(Result, MachineFolderNameLength);
    Cut := LastDelimiter('-', Result);
    if Cut > MachineFolderNameLength div 2 then
      SetLength(Result, Cut - 1);
  end;
end;

function ReportFolderName(When: TDateTime; const Machine: string; Attempt: Integer): string;
var
  Name: string;
begin
  Result := 'report-' + FormatDateTime('yyyymmdd-hhnnss', When);
  Name := SafeFolderName(Machine, MachineFolderNameLength);
  if Name <> '' then
    Result := Result + '-' + Name;
  if Attempt > 1 then
    Result := Result + '-' + IntToStr(Attempt);
end;


constructor TReportWriter.Create(const Folder: string);
begin
  inherited Create;
  FFolder := Folder;
  FLines := TStringList.Create;
  FHead := TStringList.Create;
  FSavedFiles := TStringList.Create;
  FFileDescriptions := TStringList.Create;
  FSkipped := TStringList.Create;
  FProblems := TStringList.Create;
end;

destructor TReportWriter.Destroy;
begin
  FProblems.Free;
  FSkipped.Free;
  FFileDescriptions.Free;
  FSavedFiles.Free;
  FHead.Free;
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

procedure TReportWriter.Head(const Text: string);
begin
  FHead.Add(Text);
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

procedure TReportWriter.Remember(const Name: string; Size: QWord; const Description: string);
begin
  FSavedFiles.Add(Name);
  SetLength(FFileSizes, FSavedFiles.Count);
  FFileSizes[FSavedFiles.Count - 1] := Size;
  if Description <> '' then
    FFileDescriptions.Add(Description)
  else
    FFileDescriptions.Add(DescribeReportFile(Name));
  Inc(FUsedBytes, Size);
end;

function TReportWriter.MayWrite(const Name: string; Size: QWord): Boolean;
begin
  if Size > MaximumFileBytes then
  begin
    FSkipped.Add(Format('%s (%s): larger than %s, not written', [Name, SizeText(Size), SizeText(MaximumFileBytes)]));
    Exit(False);
  end;
  if (FSpaceLimit <> 0) and (FUsedBytes + Size + ReportTextReserve > FSpaceLimit) then
  begin
    FSkipped.Add(Format('%s (%s): no room left on the volume, not written', [Name, SizeText(Size)]));
    FOutOfSpace := True;
    Exit(False);
  end;
  Result := True;
end;

procedure TReportWriter.NoteFile(const Name: string; Size: QWord; const Description: string);
begin
  Remember(Name, Size, Description);
end;

function TReportWriter.SaveBinary(const Name: string; const Bytes: TBytes; const Description: string): string;
var
  Stream: TFileStream;
  Path: string;
begin
  Result := '';
  if not MayWrite(Name, Length(Bytes)) then
    Exit;
  Path := IncludeTrailingPathDelimiter(FFolder) + Name;
  try
    ForceDirectories(ExtractFileDir(Path));
    Stream := TFileStream.Create(Path, fmCreate);
    try
      if Length(Bytes) > 0 then
        Stream.WriteBuffer(Bytes[0], Length(Bytes));
    finally
      Stream.Free;
    end;
    Remember(Name, Length(Bytes), Description);
    Result := Name;
  except
    on Error: Exception do
    begin
      NoteProblem('could not save ' + Name + ': ' + Error.Message);
      { A full volume shows as a failed write. }
      FSkipped.Add(Name + ': the write failed (' + Error.Message + ')');
      FOutOfSpace := True;
    end;
  end;
end;

function TReportWriter.SaveText(const Name: string; Text: TStrings; const Description: string): string;
var
  Whole: string;
begin
  Whole := Text.Text;
  Result := SaveBinary(Name, BytesOf(PChar(Whole), Length(Whole)), Description);
end;

procedure TReportWriter.NoteProblem(const Text: string);
begin
  FProblems.Add(Text);
end;

function TReportWriter.TotalBytes: QWord;
begin
  Result := FUsedBytes + FReportBytes;
end;

function TReportWriter.WholeText: TStringList;
var
  Index: Integer;
  Estimate: QWord;
  Width: Integer;
begin
  Result := TStringList.Create;
  if FOutOfSpace then
  begin
    Result.Add('NOTE: the volume ran out of room for this report: the files listed as not written at');
    Result.Add('the end of the index are missing. Make room on the stick (copy older reports off) and');
    Result.Add('write the report again for them.');
    Result.Add('');
  end;
  Result.AddStrings(FHead);
  Estimate := 0;
  for Index := 0 to FLines.Count - 1 do
    Inc(Estimate, Length(FLines[Index]) + 1);
  if Result.Count > 0 then
    Result.Add('');
  Result.Add('Files of this report');
  Result.Add('====================');
  Width := Length('report.txt');
  for Index := 0 to FSavedFiles.Count - 1 do
    if Length(FSavedFiles[Index]) > Width then
      Width := Length(FSavedFiles[Index]);
  Result.Add(Format('  %-*s %10s  %s', [Width, 'report.txt', SizeText(Estimate), 'this text (about)']));
  for Index := 0 to FSavedFiles.Count - 1 do
    Result.Add(Format('  %-*s %10s  %s', [Width, FSavedFiles[Index], SizeText(FFileSizes[Index]),
      FFileDescriptions[Index]]));
  Result.Add(Format('  In all: %d files, %s', [FSavedFiles.Count + 1, SizeText(FUsedBytes + Estimate)]));
  if FSkipped.Count > 0 then
  begin
    Result.Add('  Not written:');
    for Index := 0 to FSkipped.Count - 1 do
      Result.Add('    ' + FSkipped[Index]);
  end;
  Result.Add('');
  Result.AddStrings(FLines);
  Result.Add('');
  Result.Add('What could not be found out');
  Result.Add('===========================');
  if FProblems.Count = 0 then
    Result.Add('  (nothing)');
  for Index := 0 to FProblems.Count - 1 do
    Result.Add('  ' + FProblems[Index]);
end;

function TReportWriter.Finish(out ReportPath: string): Boolean;
var
  Whole: TStringList;
  Index: Integer;
begin
  ReportPath := IncludeTrailingPathDelimiter(FFolder) + 'report.txt';
  Whole := WholeText;
  try
    FReportBytes := 0;
    for Index := 0 to Whole.Count - 1 do
      Inc(FReportBytes, Length(Whole[Index]) + 1);
    try
      Whole.SaveToFile(ReportPath);
      Result := True;
    except
      Result := False;
    end;
    if not Result then
    begin
      { No room for all of it: what fits first (the summary, the index). }
      while Whole.Count > 200 do
        Whole.Delete(Whole.Count - 1);
      Whole.Add('');
      Whole.Add('(report.txt cut short: the volume is full)');
      try
        Whole.SaveToFile(ReportPath);
        FOutOfSpace := True;
        Result := True;
      except
        Result := False;
      end;
    end;
  finally
    Whole.Free;
  end;
end;

function DescribeReportFile(const Name: string): string;
var
  Lower: string;

  function Starts(const Prefix: string): Boolean;
  begin
    Result := Copy(Lower, 1, Length(Prefix)) = Prefix;
  end;

begin
  Lower := LowerCase(Name);
  if Starts('acpi/') then
    Result := 'ACPI table (iasl -d disassembles it)'
  else if Starts('edid') then
    Result := 'a display''s EDID'
  else if Starts('vbios-rom-') then
    Result := 'a graphics device''s expansion ROM (video BIOS)'
  else if Starts('vbios-vfct-') then
    Result := 'AMD video BIOS from the ACPI VFCT table'
  else if Starts('vbt-') then
    Result := 'Intel video BIOS tables (VBT)'
  else if Starts('opregion-') then
    Result := 'Intel graphics OpRegion'
  else if Starts('amdgpu-discovery-') then
    Result := 'AMD GPU IP discovery binary'
  else if Starts('amdgpu-registers-') then
    Result := 'AMD GPU registers the driver reads first'
  else if Starts('smbios-entry') then
    Result := 'SMBIOS entry point'
  else if Starts('smbios') then
    Result := 'SMBIOS structure table (dmidecode --from-dump reads entry and table)'
  else if Lower = 'kernel.log' then
    Result := 'this boot''s kernel log'
  else if Starts('boot-logs/') then
    Result := 'an earlier boot''s kernel log'
  else if Lower = 'devices.txt' then
    Result := 'the device tree as the Device Manager shows it'
  else if Lower = 'devices.json' then
    Result := 'the device tree, machine-readable'
  else if Starts('usb/') and (ExtractFileExt(Lower) = '.txt') then
    Result := 'a USB device''s descriptors decoded (as lsusb -v)'
  else if Starts('usb/') then
    Result := 'a USB device''s descriptors as the device sent them'
  else if Starts('hdaudio/') and (ExtractFileExt(Lower) = '.txt') then
    Result := 'an HD Audio codec dump (as /proc/asound/card*/codec#*)'
  else if Starts('hdaudio/') then
    Result := 'an HD Audio codec''s raw verb answers'
  else if Starts('hid/') and (ExtractFileExt(Lower) = '.txt') then
    Result := 'a HID report descriptor decoded'
  else if Starts('hid/') then
    Result := 'a HID report descriptor (hid-decode reads it)'
  else if Starts('storage/') then
    Result := 'identify data or card registers as the device gave them'
  else
    Result := '';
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
