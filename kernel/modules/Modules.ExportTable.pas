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
  The kernel's export table (docs/architecture/module-loader.md, "The
  export table"): every symbol of the kernel programming interface a
  module may link against, as kpi-check allows them (whole KPI units,
  the routines and variables a partial one lists, their types'
  information, the library units, the runtime), written by
  scripts/build-modules.py and linked into the kernel:

    "KEXP", version 1, the interface version (64 bits), the count,
    the build's public signing key (32 bytes) and its id (8 bytes),
    then the entries by rising hash: FNV-1a 64 of the symbol's name,
    the symbol's address.

  Names are not kept: Free Pascal's are long (unit, routine and every
  parameter's type), 960 KB for the KPI's 29000, against 460 KB of
  hashes. The build checks no two names have one hash, and that every
  symbol a module leaves undefined is here; the loader checks the same
  at load (a module built against another kernel has another interface
  version first).

  The interface version is Linux's vermagic: a hash of the interface
  checksums of the KPI and library units' compiled interfaces, so a
  module built against other units is refused before its symbols are
  looked at.
}
unit Modules.ExportTable;

{$mode objfpc}
{$pointermath on}

interface

const
  ModulePublicKeySize = 32;
  ModuleKeyIdSize = 8;

type
  TModuleKeyId = array[0..ModuleKeyIdSize - 1] of Byte;

{ Checks the table the build linked in; False if it is missing or
  damaged (no module can be loaded then). }
function KernelExportTableIsValid: Boolean;
function KernelInterfaceVersion: QWord;
function KernelExportCount: QWord;
{ The address of the export at Index (0 to KernelExportCount - 1, in
  the table's order). }
function KernelExportAddressAt(Index: QWord): QWord;
{ The address of an exported symbol; False if the kernel exports none
  of that name. }
function FindKernelExport(Name: PChar; out Address: QWord): Boolean;
function KernelSigningKey: PByte;
procedure GetKernelSigningKeyId(out KeyId: TModuleKeyId);
{ FNV-1a, 64 bits (scripts/build-modules.py, name_hash). }
function HashSymbolName(Name: PChar): QWord;

implementation

type
  TKernelExportEntry = record
    Hash: QWord;
    Address: QWord;
  end;
  PKernelExportEntry = ^TKernelExportEntry;

  TKernelExportHeader = packed record
    Magic: array[0..3] of Char;
    Version: LongWord;
    InterfaceVersion: QWord;
    Count: QWord;
    PublicKey: array[0..ModulePublicKeySize - 1] of Byte;
    KeyId: TModuleKeyId;
  end;

var
  KernelExportTable: TKernelExportHeader; external name 'KERNEL_EXPORT_TABLE';

function KernelExportTableIsValid: Boolean;
begin
  Result := (KernelExportTable.Magic[0] = 'K') and (KernelExportTable.Magic[1] = 'E') and
    (KernelExportTable.Magic[2] = 'X') and (KernelExportTable.Magic[3] = 'P') and (KernelExportTable.Version = 1);
end;

function KernelInterfaceVersion: QWord;
begin
  Result := KernelExportTable.InterfaceVersion;
end;

function KernelExportCount: QWord;
begin
  Result := KernelExportTable.Count;
end;

function Entries: PKernelExportEntry;
begin
  { The entries start at the next 8-byte boundary after the header. }
  Result := PKernelExportEntry((PtrUInt(@KernelExportTable) + SizeOf(TKernelExportHeader) + 7) and not PtrUInt(7));
end;

function KernelExportAddressAt(Index: QWord): QWord;
begin
  if not KernelExportTableIsValid or (Index >= KernelExportTable.Count) then
    Exit(0);
  Result := Entries[Index].Address;
end;

{$push}{$Q-}{$R-}
function HashSymbolName(Name: PChar): QWord;
begin
  Result := QWord($CBF29CE484222325);
  while Name^ <> #0 do
  begin
    Result := (Result xor Byte(Name^)) * QWord($100000001B3);
    Inc(Name);
  end;
end;
{$pop}

function FindKernelExport(Name: PChar; out Address: QWord): Boolean;
var
  Hash: QWord;
  Low: QWord;
  High: QWord;
  Middle: QWord;
  Table: PKernelExportEntry;
begin
  Address := 0;
  Result := False;
  if not KernelExportTableIsValid then
    Exit;
  Hash := HashSymbolName(Name);
  Table := Entries;
  Low := 0;
  High := KernelExportTable.Count;
  while Low < High do
  begin
    Middle := Low + (High - Low) div 2;
    if Table[Middle].Hash = Hash then
    begin
      Address := Table[Middle].Address;
      Exit(True);
    end;
    if Table[Middle].Hash < Hash then
      Low := Middle + 1
    else
      High := Middle;
  end;
end;

function KernelSigningKey: PByte;
begin
  Result := @KernelExportTable.PublicKey[0];
end;

procedure GetKernelSigningKeyId(out KeyId: TModuleKeyId);
begin
  KeyId := KernelExportTable.KeyId;
end;

end.
