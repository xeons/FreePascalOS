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
  Moving a card's blocks (Linux's drivers/mmc/core/block.c,
  mmc_blk_rw_rq_prep): reads and writes are CMD17/CMD18 and CMD24/CMD25
  (several blocks end with an automatic CMD12), at most the host's
  largest request at a time, by block address on a high capacity card
  and by byte address on a standard one; a failed piece is tried once
  more. Shared by the kernel's disk (Drivers.Mmc.Block) and libdriver's
  user-mode hosts (Driver.MmcCard). The host is claimed by the caller.
}
unit Drivers.Mmc.Transfer;

{$mode objfpc}
{$pointermath on}

interface

uses
  Drivers.Mmc.Host,
  Drivers.Mmc.SdCard;

{ BlockCount blocks of 512 bytes from FirstBlock to or from Buffer. }
function MmcMoveBlocks(Host: PMmcHost; constref Card: TMmcCard; IsWrite: Boolean; FirstBlock: QWord;
  BlockCount: LongWord; Buffer: PByte): Boolean;
{ The card's identity for its parked disk: its CID folded (manufacturer,
  product, serial number, date), never 0. }
function MmcCardIdentity(constref Card: TMmcCard): QWord;

implementation

uses
  Drivers.Mmc.Commands;

function MmcMoveBlocks(Host: PMmcHost; constref Card: TMmcCard; IsWrite: Boolean; FirstBlock: QWord;
  BlockCount: LongWord; Buffer: PByte): Boolean;
var
  Done: LongWord;
  Piece: LongWord;
  MostBlocks: LongWord;
  Address: QWord;
  Opcode: Byte;
  Attempt: Integer;
  Moved: Boolean;
begin
  Result := False;
  MostBlocks := Host^.MaximumRequestBytes div SdBlockSize;
  if MostBlocks = 0 then
    Exit;
  Done := 0;
  while Done < BlockCount do
  begin
    Piece := BlockCount - Done;
    if Piece > MostBlocks then
      Piece := MostBlocks;
    Address := FirstBlock + Done;
    if not Card.HighCapacity then
      Address := Address * SdBlockSize;
    if Address > High(LongWord) then
      Exit;
    if IsWrite then
    begin
      Opcode := MmcWriteBlock;
      if Piece > 1 then
        Opcode := MmcWriteMultipleBlocks;
    end
    else
    begin
      Opcode := MmcReadSingleBlock;
      if Piece > 1 then
        Opcode := MmcReadMultipleBlocks;
    end;
    Moved := False;
    for Attempt := 1 to 2 do
      if not Moved then
        Moved := MmcWaitForData(Host, Opcode, LongWord(Address), not IsWrite, Piece, SdBlockSize,
          Buffer + QWord(Done) * SdBlockSize);
    if not Moved then
      Exit;
    Done := Done + Piece;
  end;
  Result := True;
end;

function MmcCardIdentity(constref Card: TMmcCard): QWord;
begin
  Result := (QWord(Card.Cid[0] xor Card.Cid[2]) shl 32) or (Card.Cid[1] xor Card.Cid[3]);
  if Result = 0 then
    Result := 1;
end;

end.
