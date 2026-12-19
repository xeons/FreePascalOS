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
  Reading and writing whichever partition table a device has.

  ReadPartitionTable takes sector 0 for an MBR when it has the 55h AAh
  mark, sensible entries and no protective (EEh) one, as the kernel does
  (Io.Partitions); otherwise it looks for GPT (both copies, so a disk
  whose primary header was lost is still found), and without either it
  gives an empty table of kind TableKindNone. NewPartitionTable makes an empty
  GPT or MBR table for a device; WritePartitionTable checks a table and
  writes it.
}
unit Partitions.TableIo;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Partitions.Sectors,
  Partitions.Tables;

type
  TTableReadResult = (
    TableReadNone,
    TableReadDone,
    { A table is there but damaged beyond use (both GPT copies). }
    TableReadDamaged,
    { The device cannot be read. }
    TableReadFailed);

{ Table is always made (TableKindNone when there is none). }
function ReadPartitionTable(Device: TSectorDevice; out Table: TPartitionTable; out Notes: TStringArray): TTableReadResult;
function NewPartitionTable(Device: TSectorDevice; Kind: TPartitionTableKind): TPartitionTable;
function WritePartitionTable(Device: TSectorDevice; Table: TPartitionTable; out Problem: string): Boolean;

implementation

uses
  Partitions.Gpt,
  Partitions.Mbr,
  Partitions.Types;

{ An MBR whose entries could be a table: types, bounds and the status
  byte as a table has them (a FAT boot sector has the mark too). }
function LooksLikeMbr(Device: TSectorDevice; const Sector: TBytes): Boolean;
var
  Slot: Integer;
  Offset: Integer;
  Status: Byte;
  First, Count: QWord;
  Used: Integer;
begin
  if not SectorHasMbrMark(Sector) then
    Exit(False);
  Used := 0;
  for Slot := 0 to MbrPrimarySlots - 1 do
  begin
    Offset := MbrEntriesOffset + Slot * MbrEntryBytes;
    Status := Sector[Offset];
    if (Status <> 0) and (Status <> $80) then
      Exit(False);
    if Sector[Offset + 4] = MbrTypeEmpty then
      Continue;
    First := LongWord(Sector[Offset + 8]) or (LongWord(Sector[Offset + 9]) shl 8) or
      (LongWord(Sector[Offset + 10]) shl 16) or (LongWord(Sector[Offset + 11]) shl 24);
    Count := LongWord(Sector[Offset + 12]) or (LongWord(Sector[Offset + 13]) shl 8) or
      (LongWord(Sector[Offset + 14]) shl 16) or (LongWord(Sector[Offset + 15]) shl 24);
    if (First = 0) or (Count = 0) or (First >= Device.SectorCount) then
      Exit(False);
    Inc(Used);
  end;
  Result := Used > 0;
end;

function ReadPartitionTable(Device: TSectorDevice; out Table: TPartitionTable; out Notes: TStringArray): TTableReadResult;
var
  Sector0: TBytes;
  HasProtectiveEntry: Boolean;
begin
  Notes := nil;
  Table := nil;
  Sector0 := Device.ReadSectorBytes(0, 1);
  if Sector0 = nil then
  begin
    Table := TPartitionTable.Create(TableKindNone, Device.SectorSize, Device.SectorCount);
    Exit(TableReadFailed);
  end;
  HasProtectiveEntry := SectorHasProtectiveEntry(Sector0);
  if LooksLikeMbr(Device, Sector0) and not HasProtectiveEntry then
  begin
    ReadMbr(Device, Sector0, Table, Notes);
    if DeviceHasGptSignature(Device) then
    begin
      SetLength(Notes, Length(Notes) + 1);
      Notes[High(Notes)] := 'sector 1 holds a GPT header, ignored without a protective MBR';
    end;
    Exit(TableReadDone);
  end;
  case ReadGpt(Device, Table, Notes) of
    GptRead: Exit(TableReadDone);
    GptDamaged:
      begin
        Table := TPartitionTable.Create(TableKindNone, Device.SectorSize, Device.SectorCount);
        Exit(TableReadDamaged);
      end;
  end;
  if HasProtectiveEntry then
  begin
    SetLength(Notes, 1);
    Notes[0] := 'sector 0 is a protective MBR, but there is no GPT header';
  end;
  Table := TPartitionTable.Create(TableKindNone, Device.SectorSize, Device.SectorCount);
  Result := TableReadNone;
end;

function NewPartitionTable(Device: TSectorDevice; Kind: TPartitionTableKind): TPartitionTable;
begin
  Result := TPartitionTable.Create(Kind, Device.SectorSize, Device.SectorCount);
end;

function WritePartitionTable(Device: TSectorDevice; Table: TPartitionTable; out Problem: string): Boolean;
var
  Problems: TStringArray;
begin
  Problem := '';
  case Table.Kind of
    TableKindGpt: Result := WriteGpt(Device, Table, Problem);
    TableKindMbr:
      begin
        Problems := Table.FindProblems;
        if Problems <> nil then
        begin
          Problem := Problems[0];
          Exit(False);
        end;
        Result := WriteMbr(Device, Table, Problem);
      end;
  else
    Problem := 'there is no table to write';
    Result := False;
  end;
end;

end.
