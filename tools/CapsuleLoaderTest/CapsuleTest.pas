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
  Firmware updates' pure parts on the host: the block descriptor lists
  UpdateCapsule is given (Firmware.CapsuleBlocks, Linux's
  efi_capsule_update) and the ESRT's checks (Boot.FirmwareResources,
  efi_esrt_init).
}
program CapsuleTest;

{$mode objfpc}{$H+}
{$pointermath on}

uses
  SysUtils,
  TestChecks,
  Boot.FirmwareResources,
  Firmware.CapsuleBlocks;

procedure TestBlockLists;
var
  Pages: array[0..299] of QWord;
  ListPages: array[0..1, 0..255] of TCapsuleBlockDescriptor;
  Lists: array[0..1] of Pointer;
  Addresses: array[0..1] of QWord;
  Index: Integer;
  Total: QWord;
begin
  Check(CapsuleBlockListCount(28) = 1, 'a capsule of one page needs one list');
  Check(CapsuleBlockListCount(255 * 4096) = 1, '255 pages fit one list');
  Check(CapsuleBlockListCount(255 * 4096 + 1) = 2, 'the 256th page starts a second');
  for Index := 0 to 299 do
    Pages[Index] := QWord($100000) + QWord(Index) * 2 * 4096;
  FillChar(ListPages, SizeOf(ListPages), $EE);
  Lists[0] := @ListPages[0];
  Lists[1] := @ListPages[1];
  Addresses[0] := $7000;
  Addresses[1] := $9000;
  { 299 full pages and 100 bytes. }
  FillCapsuleBlockLists(@Pages[0], 299 * 4096 + 100, @Lists[0], @Addresses[0], 2);
  Check((ListPages[0][0].Length = 4096) and (ListPages[0][0].Data = $100000), 'the first descriptor: page 0, whole');
  Check((ListPages[0][254].Data = Pages[254]) and (ListPages[0][254].Length = 4096), 'the 255th: page 254');
  Check((ListPages[0][255].Length = 0) and (ListPages[0][255].Data = $9000),
    'the first list ends in a continuation to the second');
  Check(ListPages[1][0].Data = Pages[255], 'the second list goes on with page 255');
  Check((ListPages[1][44].Data = Pages[299]) and (ListPages[1][44].Length = 100), 'the last page: 100 bytes');
  Check((ListPages[1][45].Length = 0) and (ListPages[1][45].Data = 0), 'and a zero continuation after it');
  Total := 0;
  for Index := 0 to 254 do
    Total := Total + ListPages[0][Index].Length;
  for Index := 0 to 44 do
    Total := Total + ListPages[1][Index].Length;
  Check(Total = 299 * 4096 + 100, 'the descriptors cover the image');
  Check(ListPages[1][46].Length = QWord($EEEEEEEEEEEEEEEE), 'nothing written past the continuation');
  FillChar(ListPages, SizeOf(ListPages), 0);
  FillCapsuleBlockLists(@Pages[0], 28, @Lists[0], @Addresses[0], 1);
  Check((ListPages[0][0].Length = 28) and (ListPages[0][1].Length = 0) and (ListPages[0][1].Data = 0),
    'a header-only capsule: one descriptor of 28 bytes');
end;

procedure TestEsrtChecks;
var
  Header: TEsrtHeader;
  Size, Detail: QWord;
begin
  Check(SizeOf(TEsrtHeader) = 16, 'the ESRT header is 16 bytes');
  Check(SizeOf(TEsrtEntry) = 40, 'an ESRT entry (version 1) is 40');
  Header.ResourceCount := 2;
  Header.ResourceCountMaximum := 2;
  Header.ResourceVersion := 1;
  Check((CheckEsrtHeader(Header, 4096, Size, Detail) = EsrtStateCopied) and (Size = 16 + 80),
    'two entries in a page: copied, 96 bytes');
  Check(CheckEsrtHeader(Header, 0, Size, Detail) = EsrtStateNotInMemoryMap, 'outside the kept kinds: refused');
  Check((CheckEsrtHeader(Header, 8, Size, Detail) = EsrtStateHeaderDoesNotFit) and (Detail = 8),
    'eight bytes left: the header does not fit');
  Check((CheckEsrtHeader(Header, 30, Size, Detail) = EsrtStateOnlyHeader) and (Detail = 14),
    'room for the header only');
  Check((CheckEsrtHeader(Header, 60, Size, Detail) = EsrtStateEntriesDoNotFit) and (Detail = 60),
    'room for one entry of two: does not fit');
  Header.ResourceVersion := 2;
  Check((CheckEsrtHeader(Header, 4096, Size, Detail) = EsrtStateUnsupportedVersion) and (Detail = 2),
    'version 2 is not supported');
  Header.ResourceVersion := 1;
  Header.ResourceCount := 129;
  Check((CheckEsrtHeader(Header, 1 shl 20, Size, Detail) = EsrtStateTooManyEntries) and (Detail = 129),
    'more than 128 entries refused');
  Header.ResourceCount := 128;
  Check(CheckEsrtHeader(Header, 1 shl 20, Size, Detail) = EsrtStateCopied, '128 taken');
  Header.ResourceCount := 0;
  Check((CheckEsrtHeader(Header, 16, Size, Detail) = EsrtStateCopied) and (Size = 16),
    'no entries: the header alone');
end;

begin
  TestBlockLists;
  TestEsrtChecks;
  FinishChecks('Capsule test');
end.
