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
  A driver module's file as an ELF relocatable object (ET_REL, like a
  Linux .ko): its header, sections, symbol and string tables, checked
  before anything of it is used (docs/architecture/module-loader.md,
  "The file").

  The checks are Linux's elf_validity_* (kernel/module/main.c): the
  header is a 64-bit little endian relocatable object for this
  machine; the section header table, every section's bytes and the
  section name table lie inside the file; there is exactly one symbol
  table, whose string table ends in a zero and holds every name; every
  symbol's section exists (or is absolute); every relocation section
  names the symbol table and a section that exists, with whole
  entries. Nothing here trusts a size or offset it has not checked, so
  a damaged file is refused with its reason instead of read out of
  bounds.

  Plain Pascal: make module-loader-host-test runs it on the build
  machine.
}
unit Modules.ElfImage;

{$mode objfpc}
{$pointermath on}

interface

uses
  Elf64;

const
  ElfTypeRelocatable = 1;

  ElfSectionNull = 0;
  ElfSectionProgramBits = 1;
  ElfSectionSymbolTable = 2;
  ElfSectionStringTable = 3;
  ElfSectionRelocationsWithAddends = 4;
  ElfSectionNoBits = 8;
  ElfSectionRelocations = 9;
  ElfSectionGroup = 17;
  ElfSectionExtendedIndexes = 18;

  ElfSectionFlagWrite = $1;
  ElfSectionFlagAllocate = $2;
  ElfSectionFlagExecute = $4;

  ElfSymbolSectionAbsolute = $FFF1;
  ElfSymbolSectionCommon = $FFF2;
  { Section indexes from here up are special (SHN_LORESERVE). }
  ElfSymbolSectionReserved = $FF00;

  ElfSymbolBindingLocal = 0;
  ElfSymbolBindingGlobal = 1;
  ElfSymbolBindingWeak = 2;

  ElfSymbolTypeNone = 0;
  ElfSymbolTypeObject = 1;
  ElfSymbolTypeFunction = 2;
  ElfSymbolTypeSection = 3;
  ElfSymbolTypeFile = 4;

  ElfRelocationEntrySize = 24;
  ElfSymbolEntrySize = 24;

type
  PElfSectionHeader = ^TElfSectionHeader;
  TElfSectionHeader = record
    NameOffset: LongWord;
    SectionType: LongWord;
    Flags: QWord;
    Address: QWord;
    FileOffset: QWord;
    Size: QWord;
    Link: LongWord;
    Info: LongWord;
    Alignment: QWord;
    EntrySize: QWord;
  end;

  TModuleImageStatus = (
    ModuleImageValid,
    ModuleImageTooSmall,
    ModuleImageNotElf,
    ModuleImageNot64BitLittleEndian,
    ModuleImageNotRelocatable,
    ModuleImageWrongMachine,
    ModuleImageBadSectionTable,
    ModuleImageBadSectionNames,
    ModuleImageSectionOutsideFile,
    ModuleImageNoSymbolTable,
    ModuleImageSeveralSymbolTables,
    ModuleImageBadSymbolTable,
    ModuleImageBadStringTable,
    ModuleImageBadSymbol,
    ModuleImageBadRelocationSection,
    ModuleImageExtendedIndexes);

  { What a checked file is made of; every pointer is into Contents. }
  TModuleImage = record
    Contents: PByte;
    Size: QWord;
    Header: PElf64FileHeader;
    Sections: PElfSectionHeader;
    SectionCount: LongWord;
    SectionNames: PChar;
    SectionNamesSize: QWord;
    SymbolSection: LongWord;
    Symbols: PElf64Symbol;
    SymbolCount: LongWord;
    Strings: PChar;
    StringsSize: QWord;
  end;

{ Checks Contents (Size bytes) as a relocatable object for Machine
  (ElfMachineAmd64, ElfMachineAarch64) and fills Image. }
function OpenModuleImage(Contents: PByte; Size: QWord; Machine: Word; out Image: TModuleImage): TModuleImageStatus;
function ModuleImageStatusText(Status: TModuleImageStatus): PChar;

function ModuleSection(constref Image: TModuleImage; Index: LongWord): PElfSectionHeader;
function ModuleSectionName(constref Image: TModuleImage; Index: LongWord): PChar;
{ The index of the section called Name, -1 if there is none. }
function FindModuleSection(constref Image: TModuleImage; Name: PChar): LongInt;
{ The bytes of a section in the file: nil for one without (SHT_NOBITS)
  and for a null one (SHT_NULL, whose offset and size are not checked
  against the file). }
function ModuleSectionContents(constref Image: TModuleImage; Index: LongWord): PByte;
function ModuleSymbol(constref Image: TModuleImage; Index: LongWord): PElf64Symbol;
function ModuleSymbolName(constref Image: TModuleImage; Index: LongWord): PChar;
function ModuleSymbolBinding(constref Symbol: TElf64Symbol): Byte;
function ModuleSymbolType(constref Symbol: TElf64Symbol): Byte;

implementation

uses
  Runtime.Memory;

function SectionAt(Sections: PElfSectionHeader; Index: LongWord): PElfSectionHeader; inline;
begin
  Result := @Sections[Index];
end;

{ True if [Offset, Offset + Length) lies inside Size bytes. }
function RangeInside(Offset, Length, Size: QWord): Boolean;
begin
  Result := (Offset <= Size) and (Length <= Size - Offset);
end;

{ True if Table (Size bytes) ends in a zero and Offset is inside it. }
function NameInside(Offset: QWord; Size: QWord): Boolean;
begin
  Result := Offset < Size;
end;

function CheckStringTable(constref Image: TModuleImage; Index: LongWord): Boolean;
var
  Section: PElfSectionHeader;
begin
  Result := False;
  { Section 0 is the null section, whose bytes are not checked against
    the file (Linux: sh_link 0 is no string table). }
  if (Index = 0) or (Index >= Image.SectionCount) then
    Exit;
  Section := SectionAt(Image.Sections, Index);
  if (Section^.SectionType <> ElfSectionStringTable) or (Section^.Size = 0) then
    Exit;
  Result := Image.Contents[Section^.FileOffset + Section^.Size - 1] = 0;
end;

function OpenModuleImage(Contents: PByte; Size: QWord; Machine: Word; out Image: TModuleImage): TModuleImageStatus;
var
  Header: PElf64FileHeader;
  Index: LongInt;
  Section: PElfSectionHeader;
  Symbol: PElf64Symbol;
  SymbolTables: LongWord;
begin
  ZeroMemory(@Image, SizeOf(Image));
  if (Contents = nil) or (Size < SizeOf(TElf64FileHeader)) then
    Exit(ModuleImageTooSmall);
  Header := PElf64FileHeader(Contents);
  if Header^.Magic <> ElfMagic then
    Exit(ModuleImageNotElf);
  if (Header^.FileClass <> ElfClass64) or (Header^.DataEncoding <> ElfDataLittleEndian) then
    Exit(ModuleImageNot64BitLittleEndian);
  if Header^.FileType <> ElfTypeRelocatable then
    Exit(ModuleImageNotRelocatable);
  if Header^.Machine <> Machine then
    Exit(ModuleImageWrongMachine);
  if (Header^.SectionHeaderEntrySize <> SizeOf(TElfSectionHeader)) or (Header^.SectionHeaderCount = 0) or
     not RangeInside(Header^.SectionHeaderOffset, QWord(Header^.SectionHeaderCount) * SizeOf(TElfSectionHeader),
       Size) or ((Header^.SectionHeaderOffset and 7) <> 0) then
    Exit(ModuleImageBadSectionTable);
  Image.Contents := Contents;
  Image.Size := Size;
  Image.Header := Header;
  Image.Sections := PElfSectionHeader(Contents + Header^.SectionHeaderOffset);
  Image.SectionCount := Header^.SectionHeaderCount;
  { Section 0 is the null section, with no size and no address (Linux's
    elf_validity_cache_sechdrs). }
  Section := SectionAt(Image.Sections, 0);
  if (Section^.SectionType <> ElfSectionNull) or (Section^.Size <> 0) or (Section^.Address <> 0) then
    Exit(ModuleImageBadSectionTable);

  { Every section's bytes inside the file (Linux's validate_section_offset). }
  for Index := 1 to LongInt(Image.SectionCount) - 1 do
  begin
    Section := SectionAt(Image.Sections, Index);
    if Section^.SectionType = ElfSectionExtendedIndexes then
      Exit(ModuleImageExtendedIndexes);
    if (Section^.SectionType <> ElfSectionNoBits) and (Section^.SectionType <> ElfSectionNull) and
       not RangeInside(Section^.FileOffset, Section^.Size, Size) then
      Exit(ModuleImageSectionOutsideFile);
    if (Section^.Alignment > 1) and ((Section^.Alignment and (Section^.Alignment - 1)) <> 0) then
      Exit(ModuleImageBadSectionTable);
  end;

  if (Header^.SectionNameTableIndex = 0) or not CheckStringTable(Image, Header^.SectionNameTableIndex) then
    Exit(ModuleImageBadSectionNames);
  Section := SectionAt(Image.Sections, Header^.SectionNameTableIndex);
  Image.SectionNames := PChar(Contents + Section^.FileOffset);
  Image.SectionNamesSize := Section^.Size;
  for Index := 0 to LongInt(Image.SectionCount) - 1 do
    if not NameInside(SectionAt(Image.Sections, Index)^.NameOffset, Image.SectionNamesSize) then
      Exit(ModuleImageBadSectionNames);

  SymbolTables := 0;
  for Index := 1 to LongInt(Image.SectionCount) - 1 do
    if SectionAt(Image.Sections, Index)^.SectionType = ElfSectionSymbolTable then
    begin
      Inc(SymbolTables);
      Image.SymbolSection := LongWord(Index);
    end;
  if SymbolTables = 0 then
    Exit(ModuleImageNoSymbolTable);
  if SymbolTables > 1 then
    Exit(ModuleImageSeveralSymbolTables);
  Section := SectionAt(Image.Sections, Image.SymbolSection);
  if (Section^.EntrySize <> ElfSymbolEntrySize) or (Section^.Size mod ElfSymbolEntrySize <> 0) or
     (Section^.Size = 0) or ((Section^.FileOffset and 7) <> 0) or
     (Section^.Size div ElfSymbolEntrySize > $7FFFFFFF) then
    Exit(ModuleImageBadSymbolTable);
  if not CheckStringTable(Image, Section^.Link) then
    Exit(ModuleImageBadStringTable);
  Image.Symbols := PElf64Symbol(Contents + Section^.FileOffset);
  Image.SymbolCount := LongWord(Section^.Size div ElfSymbolEntrySize);
  Image.Strings := PChar(Contents + SectionAt(Image.Sections, Section^.Link)^.FileOffset);
  Image.StringsSize := SectionAt(Image.Sections, Section^.Link)^.Size;

  { From the null symbol on: its name is read too (a relocation naming
    symbol 0 is reported by name). }
  for Index := 0 to LongInt(Image.SymbolCount) - 1 do
  begin
    Symbol := @Image.Symbols[Index];
    if not NameInside(Symbol^.NameOffset, Image.StringsSize) then
      Exit(ModuleImageBadSymbol);
    if (Symbol^.SectionIndex <> SymbolUndefinedSection) and (Symbol^.SectionIndex < ElfSymbolSectionReserved) and
       (Symbol^.SectionIndex >= Image.SectionCount) then
      Exit(ModuleImageBadSymbol);
    if (Symbol^.SectionIndex >= ElfSymbolSectionReserved) and (Symbol^.SectionIndex <> ElfSymbolSectionAbsolute) and
       (Symbol^.SectionIndex <> ElfSymbolSectionCommon) then
      Exit(ModuleImageBadSymbol);
  end;

  for Index := 1 to LongInt(Image.SectionCount) - 1 do
  begin
    Section := SectionAt(Image.Sections, Index);
    if Section^.SectionType = ElfSectionRelocations then
      { Only RELA objects are made for either architecture. }
      Exit(ModuleImageBadRelocationSection);
    if Section^.SectionType <> ElfSectionRelocationsWithAddends then
      Continue;
    if (Section^.Link <> Image.SymbolSection) or (Section^.Info = 0) or (Section^.Info >= Image.SectionCount) or
       (Section^.EntrySize <> ElfRelocationEntrySize) or (Section^.Size mod ElfRelocationEntrySize <> 0) or
       ((Section^.FileOffset and 7) <> 0) then
      Exit(ModuleImageBadRelocationSection);
  end;
  Result := ModuleImageValid;
end;

function ModuleImageStatusText(Status: TModuleImageStatus): PChar;
begin
  case Status of
    ModuleImageValid: Result := 'valid';
    ModuleImageTooSmall: Result := 'too small for an ELF header';
    ModuleImageNotElf: Result := 'not an ELF file';
    ModuleImageNot64BitLittleEndian: Result := 'not a 64-bit little endian ELF file';
    ModuleImageNotRelocatable: Result := 'not a relocatable object (ET_REL)';
    ModuleImageWrongMachine: Result := 'built for another processor';
    ModuleImageBadSectionTable: Result := 'its section header table is damaged';
    ModuleImageBadSectionNames: Result := 'its section name table is damaged';
    ModuleImageSectionOutsideFile: Result := 'a section lies outside the file';
    ModuleImageNoSymbolTable: Result := 'it has no symbol table';
    ModuleImageSeveralSymbolTables: Result := 'it has more than one symbol table';
    ModuleImageBadSymbolTable: Result := 'its symbol table is damaged';
    ModuleImageBadStringTable: Result := 'its string table is damaged';
    ModuleImageBadSymbol: Result := 'a symbol names a section or string that does not exist';
    ModuleImageBadRelocationSection: Result := 'a relocation section is damaged';
    ModuleImageExtendedIndexes: Result := 'it uses extended section indexes';
  else
    Result := 'unknown';
  end;
end;

function ModuleSection(constref Image: TModuleImage; Index: LongWord): PElfSectionHeader;
begin
  if Index >= Image.SectionCount then
    Exit(nil);
  Result := SectionAt(Image.Sections, Index);
end;

function ModuleSectionName(constref Image: TModuleImage; Index: LongWord): PChar;
begin
  if Index >= Image.SectionCount then
    Exit('');
  Result := Image.SectionNames + SectionAt(Image.Sections, Index)^.NameOffset;
end;

function NamesAreEqual(First, Second: PChar): Boolean;
var
  Index: PtrUInt;
begin
  Index := 0;
  while (First[Index] <> #0) and (First[Index] = Second[Index]) do
    Inc(Index);
  Result := First[Index] = Second[Index];
end;

function FindModuleSection(constref Image: TModuleImage; Name: PChar): LongInt;
var
  Index: LongInt;
begin
  for Index := 1 to LongInt(Image.SectionCount) - 1 do
    if NamesAreEqual(ModuleSectionName(Image, Index), Name) then
      Exit(Index);
  Result := -1;
end;

function ModuleSectionContents(constref Image: TModuleImage; Index: LongWord): PByte;
var
  Section: PElfSectionHeader;
begin
  Section := ModuleSection(Image, Index);
  if (Section = nil) or (Section^.SectionType = ElfSectionNoBits) or (Section^.SectionType = ElfSectionNull) then
    Exit(nil);
  Result := Image.Contents + Section^.FileOffset;
end;

function ModuleSymbol(constref Image: TModuleImage; Index: LongWord): PElf64Symbol;
begin
  if Index >= Image.SymbolCount then
    Exit(nil);
  Result := @Image.Symbols[Index];
end;

function ModuleSymbolName(constref Image: TModuleImage; Index: LongWord): PChar;
begin
  if Index >= Image.SymbolCount then
    Exit('');
  Result := Image.Strings + Image.Symbols[Index].NameOffset;
end;

function ModuleSymbolBinding(constref Symbol: TElf64Symbol): Byte;
begin
  Result := Symbol.Information shr 4;
end;

function ModuleSymbolType(constref Symbol: TElf64Symbol): Byte;
begin
  Result := Symbol.Information and $F;
end;

end.
