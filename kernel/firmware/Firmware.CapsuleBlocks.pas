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
  The block descriptor list UpdateCapsule is given (Linux 7.3.7's
  efi_capsule_update in drivers/firmware/efi/capsule.c), pure so that
  make capsule-test runs it: a page of descriptors holds 255 (16 bytes
  each, a length and a physical address) and a continuation (length 0,
  the next page's address, or 0 after the last). Each descriptor covers
  the rest of one of the capsule's pages, at most what is left of the
  image.
}
unit Firmware.CapsuleBlocks;

{$mode objfpc}
{$pointermath on}

interface

const
  CapsuleBlockPageBytes = 4096;
  { SGLIST_PER_PAGE. }
  CapsuleBlocksPerPage = CapsuleBlockPageBytes div 16 - 1;

type
  { efi_capsule_block_desc_t. }
  TCapsuleBlockDescriptor = packed record
    Length: QWord;
    Data: QWord;
  end;
  PCapsuleBlockDescriptor = ^TCapsuleBlockDescriptor;

{ sg_pages_num(DIV_ROUND_UP(ImageSize, PAGE_SIZE)). }
function CapsuleBlockListCount(ImageSize: QWord): QWord;
{ Fills ListCount pages of descriptors: Lists their addresses here,
  ListAddresses their physical ones, Pages the capsule's pages'
  physical addresses. }
procedure FillCapsuleBlockLists(Pages: PQWord; ImageSize: QWord; Lists: PPointer; ListAddresses: PQWord;
  ListCount: QWord);

implementation

function CapsuleBlockListCount(ImageSize: QWord): QWord;
var
  Count: QWord;
begin
  Count := (ImageSize + CapsuleBlockPageBytes - 1) div CapsuleBlockPageBytes;
  Result := (Count + CapsuleBlocksPerPage - 1) div CapsuleBlocksPerPage;
end;

procedure FillCapsuleBlockLists(Pages: PQWord; ImageSize: QWord; Lists: PPointer; ListAddresses: PQWord;
  ListCount: QWord);
var
  Count, ListIndex, Slot, PageIndex, Piece: QWord;
  List: PCapsuleBlockDescriptor;
begin
  Count := (ImageSize + CapsuleBlockPageBytes - 1) div CapsuleBlockPageBytes;
  PageIndex := 0;
  ListIndex := 0;
  while ListIndex < ListCount do
  begin
    List := PCapsuleBlockDescriptor(Lists[ListIndex]);
    Slot := 0;
    while (Slot < CapsuleBlocksPerPage) and (Count > 0) do
    begin
      Piece := CapsuleBlockPageBytes - Pages[PageIndex] mod CapsuleBlockPageBytes;
      if ImageSize < Piece then
        Piece := ImageSize;
      List[Slot].Length := Piece;
      List[Slot].Data := Pages[PageIndex];
      Inc(PageIndex);
      ImageSize := ImageSize - Piece;
      Dec(Count);
      Inc(Slot);
    end;
    { The continuation. }
    List[Slot].Length := 0;
    if ListIndex + 1 = ListCount then
      List[Slot].Data := 0
    else
      List[Slot].Data := ListAddresses[ListIndex + 1];
    Inc(ListIndex);
  end;
end;

end.
