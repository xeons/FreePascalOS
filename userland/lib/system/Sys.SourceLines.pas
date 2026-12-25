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
  The source line of an address in a module's file, from its DWARF line
  table (.debug_line, versions 2 to 5, with .debug_line_str for version
  5's names), for crash reports (Sys.CrashReports). Only what a lookup
  needs is read from the file: the ELF header, the section headers and
  their names, and the line sections. A file without them (the
  system's programs are built without line information, but for the
  checked build: make CHECKED=1) gives none.

  The address is an offset from the module's load base, as a crash
  record names it; the lowest PT_LOAD segment's address is added (0 for
  position independent code) to get the address the table speaks of.
}
unit Sys.SourceLines;

{$mode objfpc}
{$H+}

interface

{ The file and line of the code at Offset in the module file at Path;
  False if its debug information does not say. }
function FindSourceLine(const Path: string; Offset: QWord; out FileName: string; out Line: LongInt): Boolean;

implementation

uses
  Classes,
  SysUtils,
  Elf64;

type
  TSectionHeader = packed record
    Name: LongWord;
    SectionType: LongWord;
    Flags: QWord;
    Address: QWord;
    Offset: QWord;
    Size: QWord;
    Link: LongWord;
    Info: LongWord;
    AddressAlignment: QWord;
    EntrySize: QWord;
  end;

  TByteArray = array of Byte;

  { A reader over a section's bytes; reading past the end gives zeros
    and marks it Failed. }
  TCursor = record
    Data: TByteArray;
    Position: QWord;
    Limit: QWord;
    Failed: Boolean;
  end;

const
  { Larger line tables are not read. }
  LineSectionLimit = 64 * 1024 * 1024;

  FormString = $08;
  FormLineStrp = $1F;
  FormStrp = $0E;
  FormUdata = $0F;
  FormData1 = $0B;
  FormData2 = $05;
  FormData4 = $06;
  FormData8 = $07;
  FormData16 = $1E;
  FormBlock = $09;
  ContentPath = 1;
  ContentDirectoryIndex = 2;

function ReadByte(var Cursor: TCursor): Byte;
begin
  if Cursor.Position >= Cursor.Limit then
  begin
    Cursor.Failed := True;
    Exit(0);
  end;
  Result := Cursor.Data[Cursor.Position];
  Inc(Cursor.Position);
end;

function ReadFixed(var Cursor: TCursor; Size: LongInt): QWord;
var
  Index: LongInt;
begin
  Result := 0;
  for Index := 0 to Size - 1 do
    Result := Result or (QWord(ReadByte(Cursor)) shl (8 * Index));
end;

function ReadUnsigned(var Cursor: TCursor): QWord;
var
  Shift: LongInt;
  Value: Byte;
begin
  Result := 0;
  Shift := 0;
  repeat
    Value := ReadByte(Cursor);
    if Shift < 64 then
      Result := Result or (QWord(Value and $7F) shl Shift);
    Inc(Shift, 7);
  until ((Value and $80) = 0) or Cursor.Failed;
end;

function ReadSigned(var Cursor: TCursor): Int64;
var
  Shift: LongInt;
  Value: Byte;
  Bits: QWord;
begin
  Bits := 0;
  Shift := 0;
  repeat
    Value := ReadByte(Cursor);
    if Shift < 64 then
      Bits := Bits or (QWord(Value and $7F) shl Shift);
    Inc(Shift, 7);
  until ((Value and $80) = 0) or Cursor.Failed;
  if (Shift < 64) and ((Value and $40) <> 0) then
    Bits := Bits or (not QWord(0) shl Shift);
  Result := Int64(Bits);
end;

function ReadText(var Cursor: TCursor): string;
var
  Value: Byte;
begin
  Result := '';
  repeat
    Value := ReadByte(Cursor);
    if Value <> 0 then
      Result := Result + Chr(Value);
  until (Value = 0) or Cursor.Failed;
end;

function TextAt(const Data: TByteArray; Offset: QWord): string;
begin
  Result := '';
  while (Offset < QWord(Length(Data))) and (Data[Offset] <> 0) do
  begin
    Result := Result + Chr(Data[Offset]);
    Inc(Offset);
  end;
end;

{ --- The file ------------------------------------------------------------ }

function ReadBytes(Stream: TStream; Offset, Size: QWord; out Data: TByteArray): Boolean;
begin
  Data := nil;
  if (Size = 0) or (Size > LineSectionLimit) or (Offset + Size > QWord(Stream.Size)) then
    Exit(False);
  SetLength(Data, Size);
  Stream.Position := Offset;
  Result := Stream.Read(Data[0], Size) = LongInt(Size);
end;

type
  TLineSections = record
    Lines: TByteArray;
    LineStrings: TByteArray;
    Strings: TByteArray;
    LowestAddress: QWord;
  end;

function ReadLineSections(const Path: string; out Sections: TLineSections): Boolean;
var
  Stream: TFileStream;
  Header: TElf64FileHeader;
  Program_: TElf64ProgramHeader;
  Section, NameSection: TSectionHeader;
  Names: TByteArray;
  Index: LongInt;
  Name: string;
begin
  Result := False;
  Sections := Default(TLineSections);
  try
    Stream := TFileStream.Create(Path, fmOpenRead or fmShareDenyNone);
  except
    Exit;
  end;
  try
    if (Stream.Read(Header, SizeOf(Header)) <> SizeOf(Header)) or (Header.Magic <> ElfMagic) or
       (Header.SectionHeaderEntrySize <> SizeOf(TSectionHeader)) or (Header.SectionHeaderCount = 0) or
       (Header.SectionNameTableIndex >= Header.SectionHeaderCount) then
      Exit;
    Sections.LowestAddress := High(QWord);
    for Index := 0 to Header.ProgramHeaderCount - 1 do
    begin
      Stream.Position := Header.ProgramHeaderOffset + QWord(Index) * Header.ProgramHeaderEntrySize;
      if Stream.Read(Program_, SizeOf(Program_)) <> SizeOf(Program_) then
        Exit;
      if (Program_.SegmentType = ProgramHeaderTypeLoad) and (Program_.VirtualAddress < Sections.LowestAddress) then
        Sections.LowestAddress := Program_.VirtualAddress;
    end;
    if Sections.LowestAddress = High(QWord) then
      Sections.LowestAddress := 0;
    Sections.LowestAddress := Sections.LowestAddress and not QWord(4095);
    Stream.Position := Header.SectionHeaderOffset + QWord(Header.SectionNameTableIndex) * SizeOf(TSectionHeader);
    if Stream.Read(NameSection, SizeOf(NameSection)) <> SizeOf(NameSection) then
      Exit;
    if not ReadBytes(Stream, NameSection.Offset, NameSection.Size, Names) then
      Exit;
    for Index := 0 to Header.SectionHeaderCount - 1 do
    begin
      Stream.Position := Header.SectionHeaderOffset + QWord(Index) * SizeOf(TSectionHeader);
      if Stream.Read(Section, SizeOf(Section)) <> SizeOf(Section) then
        Exit;
      Name := TextAt(Names, Section.Name);
      if Name = '.debug_line' then
        ReadBytes(Stream, Section.Offset, Section.Size, Sections.Lines)
      else if Name = '.debug_line_str' then
        ReadBytes(Stream, Section.Offset, Section.Size, Sections.LineStrings)
      else if Name = '.debug_str' then
        ReadBytes(Stream, Section.Offset, Section.Size, Sections.Strings);
    end;
    Result := Length(Sections.Lines) > 0;
  finally
    Stream.Free;
  end;
end;

{ --- The line program ----------------------------------------------------- }

type
  TLineUnit = record
    Version: Word;
    OffsetSize: LongInt;
    AddressSize: LongInt;
    MinimumInstructionLength: Byte;
    DefaultIsStatement: Boolean;
    LineBase: ShortInt;
    LineRange: Byte;
    OpcodeBase: Byte;
    OpcodeLengths: array[0..255] of Byte;
    Directories: TStringArray;
    Files: TStringArray;
    FileDirectories: array of QWord;
  end;

function FormValue(var Cursor: TCursor; const Sections: TLineSections; const LineUnit: TLineUnit;
  Form: QWord; out Text: string; out Number: QWord): Boolean;
var
  Offset: QWord;
begin
  Result := True;
  Text := '';
  Number := 0;
  case Form of
    FormString: Text := ReadText(Cursor);
    FormLineStrp:
      begin
        Offset := ReadFixed(Cursor, LineUnit.OffsetSize);
        Text := TextAt(Sections.LineStrings, Offset);
      end;
    FormStrp:
      begin
        Offset := ReadFixed(Cursor, LineUnit.OffsetSize);
        Text := TextAt(Sections.Strings, Offset);
      end;
    FormUdata: Number := ReadUnsigned(Cursor);
    FormData1: Number := ReadFixed(Cursor, 1);
    FormData2: Number := ReadFixed(Cursor, 2);
    FormData4: Number := ReadFixed(Cursor, 4);
    FormData8: Number := ReadFixed(Cursor, 8);
    FormData16: Cursor.Position := Cursor.Position + 16;
    FormBlock: Cursor.Position := Cursor.Position + ReadUnsigned(Cursor);
  else
    Result := False;
  end;
end;

{ Version 5's directory or file table: entries described by formats. }
function ReadEntryTable(var Cursor: TCursor; const Sections: TLineSections; var LineUnit: TLineUnit;
  IsFiles: Boolean): Boolean;
var
  FormatCount, Index, Entry: LongInt;
  Kinds, Forms: array of QWord;
  Count: QWord;
  Text, Path: string;
  Number, Directory: QWord;
begin
  FormatCount := ReadByte(Cursor);
  SetLength(Kinds, FormatCount);
  SetLength(Forms, FormatCount);
  for Index := 0 to FormatCount - 1 do
  begin
    Kinds[Index] := ReadUnsigned(Cursor);
    Forms[Index] := ReadUnsigned(Cursor);
  end;
  Count := ReadUnsigned(Cursor);
  if Count > 100000 then
    Exit(False);
  for Entry := 0 to LongInt(Count) - 1 do
  begin
    Path := '';
    Directory := 0;
    for Index := 0 to FormatCount - 1 do
    begin
      if not FormValue(Cursor, Sections, LineUnit, Forms[Index], Text, Number) then
        Exit(False);
      if Kinds[Index] = ContentPath then
        Path := Text
      else if Kinds[Index] = ContentDirectoryIndex then
        Directory := Number;
    end;
    if IsFiles then
    begin
      Insert(Path, LineUnit.Files, Length(LineUnit.Files));
      Insert(Directory, LineUnit.FileDirectories, Length(LineUnit.FileDirectories));
    end
    else
      Insert(Path, LineUnit.Directories, Length(LineUnit.Directories));
  end;
  Result := not Cursor.Failed;
end;

function ReadUnitHeader(var Cursor: TCursor; const Sections: TLineSections; OffsetSize: LongInt;
  out LineUnit: TLineUnit; out ProgramStart: QWord): Boolean;
var
  HeaderLength: QWord;
  Index: LongInt;
  Name: string;
begin
  LineUnit := Default(TLineUnit);
  LineUnit.OffsetSize := OffsetSize;
  LineUnit.AddressSize := 8;
  LineUnit.Version := ReadFixed(Cursor, 2);
  if (LineUnit.Version < 2) or (LineUnit.Version > 5) then
    Exit(False);
  if LineUnit.Version >= 5 then
  begin
    LineUnit.AddressSize := ReadByte(Cursor);
    ReadByte(Cursor);
  end;
  HeaderLength := ReadFixed(Cursor, LineUnit.OffsetSize);
  ProgramStart := Cursor.Position + HeaderLength;
  LineUnit.MinimumInstructionLength := ReadByte(Cursor);
  if LineUnit.Version >= 4 then
    ReadByte(Cursor);
  LineUnit.DefaultIsStatement := ReadByte(Cursor) <> 0;
  LineUnit.LineBase := ShortInt(ReadByte(Cursor));
  LineUnit.LineRange := ReadByte(Cursor);
  LineUnit.OpcodeBase := ReadByte(Cursor);
  if LineUnit.LineRange = 0 then
    Exit(False);
  for Index := 1 to LongInt(LineUnit.OpcodeBase) - 1 do
    LineUnit.OpcodeLengths[Index] := ReadByte(Cursor);
  if LineUnit.Version >= 5 then
  begin
    if not ReadEntryTable(Cursor, Sections, LineUnit, False) or
       not ReadEntryTable(Cursor, Sections, LineUnit, True) then
      Exit(False);
  end
  else
  begin
    { Index 0 is the unit's own directory, then the listed ones; files
      count from 1. }
    Insert('', LineUnit.Directories, 0);
    repeat
      Name := ReadText(Cursor);
      if Name <> '' then
        Insert(Name, LineUnit.Directories, Length(LineUnit.Directories));
    until (Name = '') or Cursor.Failed;
    Insert('', LineUnit.Files, 0);
    Insert(QWord(0), LineUnit.FileDirectories, 0);
    repeat
      Name := ReadText(Cursor);
      if Name <> '' then
      begin
        Insert(Name, LineUnit.Files, Length(LineUnit.Files));
        Insert(ReadUnsigned(Cursor), LineUnit.FileDirectories, Length(LineUnit.FileDirectories));
        ReadUnsigned(Cursor);
        ReadUnsigned(Cursor);
      end;
    until (Name = '') or Cursor.Failed;
  end;
  Result := not Cursor.Failed;
end;

function UnitFileName(const LineUnit: TLineUnit; FileIndex: QWord): string;
var
  Directory: string;
begin
  if FileIndex >= QWord(Length(LineUnit.Files)) then
    Exit('');
  Result := LineUnit.Files[FileIndex];
  if (Result <> '') and (Result[1] <> '/') and (LineUnit.FileDirectories[FileIndex] < QWord(Length(LineUnit.Directories))) then
  begin
    Directory := LineUnit.Directories[LineUnit.FileDirectories[FileIndex]];
    if Directory <> '' then
      Result := IncludeTrailingPathDelimiter(Directory) + Result;
  end;
end;

{ Runs the unit's line program; True when a row covers Target. }
function SearchUnit(var Cursor: TCursor; const LineUnit: TLineUnit; Target: QWord; out FileName: string;
  out Line: LongInt): Boolean;
var
  Address, PreviousAddress: QWord;
  FileIndex, PreviousFile: QWord;
  CurrentLine, PreviousLine: Int64;
  HavePrevious: Boolean;
  Opcode, Extended: Byte;
  Length_, Next, Index: QWord;
  Adjusted: LongInt;

  procedure ResetRows;
  begin
    Address := 0;
    if LineUnit.Version >= 5 then
      FileIndex := 0
    else
      FileIndex := 1;
    CurrentLine := 1;
    HavePrevious := False;
  end;

  { A row: the one before it covers what lies between them. }
  function EmitRow: Boolean;
  begin
    Result := False;
    if HavePrevious and (Target >= PreviousAddress) and (Target < Address) then
    begin
      FileName := UnitFileName(LineUnit, PreviousFile);
      Line := LongInt(PreviousLine);
      Exit(True);
    end;
    PreviousAddress := Address;
    PreviousFile := FileIndex;
    PreviousLine := CurrentLine;
    HavePrevious := True;
  end;

begin
  Result := False;
  PreviousAddress := 0;
  PreviousFile := 0;
  PreviousLine := 0;
  ResetRows;
  while (Cursor.Position < Cursor.Limit) and not Cursor.Failed do
  begin
    Opcode := ReadByte(Cursor);
    if Opcode >= LineUnit.OpcodeBase then
    begin
      Adjusted := Opcode - LineUnit.OpcodeBase;
      Address := Address + QWord(Adjusted div LineUnit.LineRange) * LineUnit.MinimumInstructionLength;
      CurrentLine := CurrentLine + LineUnit.LineBase + (Adjusted mod LineUnit.LineRange);
      if EmitRow then
        Exit(True);
    end
    else
      case Opcode of
        0:
          begin
            Length_ := ReadUnsigned(Cursor);
            Next := Cursor.Position + Length_;
            Extended := ReadByte(Cursor);
            case Extended of
              1:
                begin
                  if EmitRow then
                    Exit(True);
                  ResetRows;
                end;
              2: Address := ReadFixed(Cursor, LineUnit.AddressSize);
            end;
            Cursor.Position := Next;
          end;
        1:
          if EmitRow then
            Exit(True);
        2: Address := Address + ReadUnsigned(Cursor) * LineUnit.MinimumInstructionLength;
        3: CurrentLine := CurrentLine + ReadSigned(Cursor);
        4: FileIndex := ReadUnsigned(Cursor);
        5: ReadUnsigned(Cursor);
        6, 7, 10, 11: ;
        8: Address := Address + QWord((255 - LineUnit.OpcodeBase) div LineUnit.LineRange) *
             LineUnit.MinimumInstructionLength;
        9: Address := Address + ReadFixed(Cursor, 2);
        12: ReadUnsigned(Cursor);
      else
        for Index := 1 to LineUnit.OpcodeLengths[Opcode] do
          ReadUnsigned(Cursor);
      end;
  end;
end;

function FindSourceLine(const Path: string; Offset: QWord; out FileName: string; out Line: LongInt): Boolean;
var
  Sections: TLineSections;
  Cursor, UnitCursor: TCursor;
  UnitLength, UnitEnd, ProgramStart: QWord;
  OffsetSize: LongInt;
  LineUnit: TLineUnit;
  Target: QWord;
begin
  Result := False;
  FileName := '';
  Line := 0;
  if not ReadLineSections(Path, Sections) then
    Exit;
  Target := Offset + Sections.LowestAddress;
  Cursor.Data := Sections.Lines;
  Cursor.Position := 0;
  Cursor.Limit := Length(Sections.Lines);
  Cursor.Failed := False;
  while (Cursor.Position + 4 <= Cursor.Limit) and not Cursor.Failed do
  begin
    UnitLength := ReadFixed(Cursor, 4);
    OffsetSize := 4;
    if UnitLength = $FFFFFFFF then
    begin
      UnitLength := ReadFixed(Cursor, 8);
      OffsetSize := 8;
    end;
    if (UnitLength = 0) or (UnitLength > Cursor.Limit - Cursor.Position) then
      Exit;
    UnitEnd := Cursor.Position + UnitLength;
    UnitCursor := Cursor;
    UnitCursor.Limit := UnitEnd;
    if ReadUnitHeader(UnitCursor, Sections, OffsetSize, LineUnit, ProgramStart) then
    begin
      UnitCursor.Position := ProgramStart;
      if SearchUnit(UnitCursor, LineUnit, Target, FileName, Line) then
        Exit(FileName <> '');
    end;
    Cursor.Position := UnitEnd;
  end;
end;

end.
