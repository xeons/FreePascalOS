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
  exeinfo for FreePascalOS: what Free Pascal's lnfodwrf (the line
  information of -gl) needs of an executable or library. The module an
  address lies in, its file and where it was loaded come from the
  kernel's loader (CallGetModuleDetails, CallGetModulePath), so the
  program and every library are found wherever they were loaded; the
  file's ELF sections are read from the file. The interface is the
  generic exeinfo's (rtl/inc), which this unit replaces here.
}
unit exeinfo;

interface

{$S-}

type
  { FPC 3.2.4's lnfodwrf and exeinfo users name these (ptruint on every
    target here); 3.2.2's do not, and do not mind them. }
  TExeProcessAddress = ptruint;
  TExeOffset = ptruint;

  TExeFile = record
    f: file;
    { cached file size }
    size: int64;
    isopen: boolean;
    nsects: longint;
    sechdrofs,
    secstrofs: TExeOffset;
    { The lowest address the file's loadable segments are linked at;
      lnfodwrf turns it into the distance from link to load address. }
    processaddress: TExeProcessAddress;
    FunctionRelative: boolean;
    ImgOffset: TExeOffset;
    filename: string;
    buf: array[0..4095] of byte;
    bufsize,
    bufcnt: longint;
  end;

function OpenExeFile(var e: TExeFile; const fn: string): boolean;
function FindExeSection(var e: TExeFile; const secname: string; var secofs, seclen: longint): boolean;
function CloseExeFile(var e: TExeFile): boolean;
function ReadDebugLink(var e: TExeFile; var dbgfn: string): boolean;
{ The module Addr lies in: where its lowest segment was loaded and its
  file. baseaddr nil and filename '' when Addr is in none. }
procedure GetModuleByAddr(addr: pointer; var baseaddr: pointer; var filename: string);

implementation

uses
  strings;

{$i Abi.SystemCalls.inc}

const
  ElfMagic = $464C457F;
  ElfClass64 = 2;
  ProgramHeaderLoad = 1;
  PageMask = 4095;

type
  TElf64Header = packed record
    Magic: LongWord;
    FileClass, DataEncoding, FileVersion, OsAbi: Byte;
    Padding: array[0..7] of Byte;
    FileType, Machine: Word;
    Version: LongWord;
    Entry, ProgramHeaderOffset, SectionHeaderOffset: QWord;
    Flags: LongWord;
    HeaderSize, ProgramHeaderSize, ProgramHeaderCount: Word;
    SectionHeaderSize, SectionHeaderCount, SectionNameIndex: Word;
  end;

  TElf64ProgramHeader = packed record
    SegmentType, SegmentFlags: LongWord;
    FileOffset, VirtualAddress, PhysicalAddress, FileSize, MemorySize, Alignment: QWord;
  end;

  TElf64SectionHeader = packed record
    Name, SectionType: LongWord;
    Flags, Address, FileOffset, Size: QWord;
    Link, Info: LongWord;
    Alignment, EntrySize: QWord;
  end;

{ Reads Count bytes at Offset; False if the file has fewer. }
function ReadAt(var e: TExeFile; Offset: int64; var Buffer; Count: longint): boolean;
var
  Done: longint;
begin
  ReadAt := false;
  if (Offset < 0) or (Offset + Count > e.size) then
    exit;
  seek(e.f, Offset);
  if IOResult <> 0 then
    exit;
  Done := 0;
  blockread(e.f, Buffer, Count, Done);
  ReadAt := (IOResult = 0) and (Done = Count);
end;

function OpenExeFile(var e: TExeFile; const fn: string): boolean;
var
  OldFileMode: byte;
  Header: TElf64Header;
  Segment: TElf64ProgramHeader;
  Names: TElf64SectionHeader;
  Index: longint;
begin
  OpenExeFile := false;
  fillchar(e, sizeof(e), 0);
  e.bufsize := sizeof(e.buf);
  e.filename := fn;
  if fn = '' then
    exit;
  assign(e.f, fn);
  OldFileMode := FileMode;
  FileMode := 0;
  {$I-}
  reset(e.f, 1);
  {$I+}
  FileMode := OldFileMode;
  if IOResult <> 0 then
    exit;
  e.isopen := true;
  e.size := filesize(e.f);
  if not ReadAt(e, 0, Header, sizeof(Header)) or (Header.Magic <> ElfMagic) or
     (Header.FileClass <> ElfClass64) or (Header.SectionHeaderSize <> sizeof(TElf64SectionHeader)) or
     (Header.ProgramHeaderSize <> sizeof(TElf64ProgramHeader)) or
     not ReadAt(e, Header.SectionHeaderOffset + QWord(Header.SectionNameIndex) * sizeof(TElf64SectionHeader),
       Names, sizeof(Names)) then
  begin
    CloseExeFile(e);
    exit;
  end;
  e.secstrofs := Names.FileOffset;
  e.sechdrofs := Header.SectionHeaderOffset;
  e.nsects := Header.SectionHeaderCount;
  { The lowest page the loadable segments are linked at, as the kernel
    places it (the module's ImageStart). }
  e.processaddress := High(ptruint);
  for Index := 0 to Header.ProgramHeaderCount - 1 do
    if ReadAt(e, Header.ProgramHeaderOffset + QWord(Index) * sizeof(Segment), Segment, sizeof(Segment)) and
       (Segment.SegmentType = ProgramHeaderLoad) and (Segment.VirtualAddress < e.processaddress) then
      e.processaddress := Segment.VirtualAddress;
  if e.processaddress = High(ptruint) then
    e.processaddress := 0;
  e.processaddress := e.processaddress and not ptruint(PageMask);
  OpenExeFile := true;
end;

function FindExeSection(var e: TExeFile; const secname: string; var secofs, seclen: longint): boolean;
var
  Section: TElf64SectionHeader;
  NameBuffer: array[0..255] of char;
  Index, Count: longint;
begin
  FindExeSection := false;
  if not e.isopen then
    exit;
  for Index := 0 to e.nsects - 1 do
  begin
    if not ReadAt(e, e.sechdrofs + QWord(Index) * sizeof(Section), Section, sizeof(Section)) then
      exit;
    fillchar(NameBuffer, sizeof(NameBuffer), 0);
    Count := sizeof(NameBuffer) - 1;
    if e.secstrofs + Section.Name + QWord(Count) > QWord(e.size) then
      Count := e.size - (e.secstrofs + Section.Name);
    if (Count <= 0) or not ReadAt(e, e.secstrofs + Section.Name, NameBuffer, Count) then
      continue;
    if strpas(PChar(@NameBuffer[0])) = secname then
    begin
      secofs := Section.FileOffset;
      seclen := Section.Size;
      FindExeSection := true;
      exit;
    end;
  end;
end;

function CloseExeFile(var e: TExeFile): boolean;
begin
  CloseExeFile := false;
  if not e.isopen then
    exit;
  e.isopen := false;
  {$I-}
  close(e.f);
  {$I+}
  CloseExeFile := IOResult = 0;
end;

{ The system's programs and libraries keep their debug information in
  themselves. }
function ReadDebugLink(var e: TExeFile; var dbgfn: string): boolean;
begin
  ReadDebugLink := false;
end;

procedure GetModuleByAddr(addr: pointer; var baseaddr: pointer; var filename: string);
var
  Details: TAbiModuleDetails;
  Handle: QWord;
  Path: array[0..255] of char;
begin
  baseaddr := nil;
  filename := '';
  Handle := 0;
  while SystemCall(CallGetModuleDetails, Handle, QWord(@Details), 0, 0, 0, 0) = 0 do
  begin
    if (QWord(addr) >= Details.ImageStart) and (QWord(addr) < Details.Limit) then
    begin
      if SystemCall(CallGetModulePath, Handle, QWord(@Path[0]), sizeof(Path), 0, 0, 0) < 0 then
        exit;
      baseaddr := pointer(Details.ImageStart);
      filename := strpas(PChar(@Path[0]));
      NoteModuleBackTrace;
      exit;
    end;
    Inc(Handle);
  end;
end;

end.
