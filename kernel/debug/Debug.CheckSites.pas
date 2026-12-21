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
  The source lines of the kernel's runtime checks: in the checked build
  (make CHECKED=1, -Cr -Co) the build writes, next to the symbol table,
  the file and line of every call to the runtime's check failures
  (scripts/make-kernel-symbols.py --check-sites, which has the layout),
  keyed by the address the call returns to. The table is empty in the
  normal build. A lookup is a binary search; nothing here allocates or
  takes a lock, so it works in a panic.
}
unit Debug.CheckSites;

{$mode objfpc}
{$pointermath on}

interface

{ The source file and line of the check whose failure routine would
  return to ReturnAddress. False when the table does not have it. }
function FindCheckSite(ReturnAddress: QWord; out FileName: PChar; out Line: LongWord): Boolean;

implementation

const
  TableMagic = $4B48434B; { 'KCHK' }
  TableVersion = 1;

type
  TCheckSiteTableHeader = packed record
    Magic: LongWord;
    Version: LongWord;
    Count: LongWord;
    EntriesOffset: LongWord;
    NamesOffset: LongWord;
    NamesSize: LongWord;
    Reserved: array[0..1] of LongWord;
    TextBase: QWord;
  end;
  PCheckSiteTableHeader = ^TCheckSiteTableHeader;

  TCheckSiteEntry = packed record
    ReturnOffset: LongWord;
    FileNameOffset: LongWord;
    Line: LongWord;
  end;
  PCheckSiteEntry = ^TCheckSiteEntry;

var
  KernelCheckSiteTable: TCheckSiteTableHeader; external name 'KernelCheckSiteTable';

function Table: PCheckSiteTableHeader;
begin
  Result := @KernelCheckSiteTable;
end;

function EntryAt(Index: LongWord): PCheckSiteEntry;
begin
  Result := PCheckSiteEntry(PByte(Table) + Table^.EntriesOffset) + Index;
end;

function FindCheckSite(ReturnAddress: QWord; out FileName: PChar; out Line: LongWord): Boolean;
var
  Relative: QWord;
  Low, High, Middle: LongWord;
  Entry: PCheckSiteEntry;
begin
  FileName := nil;
  Line := 0;
  Result := False;
  if (Table^.Magic <> TableMagic) or (Table^.Version <> TableVersion) or (Table^.Count = 0) or
     (ReturnAddress < Table^.TextBase) then
    Exit;
  Relative := ReturnAddress - Table^.TextBase;
  Low := 0;
  High := Table^.Count;
  while Low < High do
  begin
    Middle := Low + (High - Low) div 2;
    if EntryAt(Middle)^.ReturnOffset < Relative then
      Low := Middle + 1
    else
      High := Middle;
  end;
  if Low >= Table^.Count then
    Exit;
  Entry := EntryAt(Low);
  if (Entry^.ReturnOffset <> Relative) or (Entry^.FileNameOffset >= Table^.NamesSize) then
    Exit;
  FileName := PChar(PByte(Table) + Table^.NamesOffset + Entry^.FileNameOffset);
  Line := Entry^.Line;
  Result := True;
end;

end.
