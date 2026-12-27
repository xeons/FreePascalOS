const
  NoBadBlocks: array[0..0] of Word = (100);

var
  Buffer: array[0..16383] of Byte;

procedure FreshStick;
begin
  InitializeStickHost(True);
  FormatStick(0, 1, NoBadBlocks);
  SetRandom([0]);
  ClockStep := 0;
  Now := 1000;
end;

function LbaOffset(Lba, Page: LongInt): QWord;
begin
  Result := (QWord(Lba) * 32 + QWord(Page)) * 512;
end;

procedure TestReads;
var
  Windows: LongInt;
begin
  FreshStick;
  PlaceBlock(10, 5, $A5, $F8, $FF);
  Stick.Flash[10][3].Data[0] := $3C;
  Stick.Flash[10][4].EccStatus := $02;
  Stick.Flash[10][6].EccStatus := $01;
  Check(NewCard = MemstickErrorNone, 'reads: init');
  Check(MsbTransfer(Msb, False, LbaOffset(5, 3), 512, @Buffer[0]) = MemstickErrorNone, 'read lba 5 page 3');
  Check((Buffer[0] = $3C) and BufferFilled(@Buffer[1], 511, $A5), 'page data from pba 10 page 3');
  Check(MsbTransfer(Msb, False, LbaOffset(5, 4), 512, @Buffer[0]) = MemstickErrorNone, 'corrected ECC reads');
  Check(BufferFilled(@Buffer[0], 512, $A5), 'corrected page data');
  Check(MsbTransfer(Msb, False, LbaOffset(5, 6), 512, @Buffer[0]) = MsbErrorBadMessage, 'uncorrectable: EBADMSG');
  Check((Stick.Flash[10][6].Extra[0] and MsOverwritePageStatus0) = 0, 'uncorrectable page marked bad (PGST0)');
  Check(MsbTransfer(Msb, False, LbaOffset(12, 0), 1024, @Buffer[0]) = MemstickErrorNone, 'read unmapped lba');
  Check(BufferFilled(@Buffer[0], 1024, $FF), 'unmapped reads FFh');
  Check(MsbTransfer(Msb, False, LbaOffset(5, 30), 4 * 512, @Buffer[0]) = MemstickErrorNone, 'read across blocks');
  Check(BufferFilled(@Buffer[0], 1024, $A5) and BufferFilled(@Buffer[1024], 1024, $FF), 'lba 5 end then lba 6');
  Check(MsbTransfer(Msb, False, LbaOffset(990, 0), 512, @Buffer[0]) <> MemstickErrorNone, 'past the last lba fails');
  { The window: set once for repeated reads of the same registers. }
  Windows := Stick.WindowSets;
  MsbTransfer(Msb, False, LbaOffset(5, 0), 512, @Buffer[0]);
  MsbTransfer(Msb, False, LbaOffset(5, 1), 512, @Buffer[0]);
  Check(Stick.WindowSets - Windows = 0, 'window kept: no SET_RW_REG_ADRS for repeated page reads');
  { The INT poll's 500 ms limit: CMDNAK, EIO. }
  Stick.Hang := True;
  ClockStep := 100;
  Check(MsbReadPage(Msb, 10, 0, nil, @Buffer[0]) = -5, 'no CED within 500 ms: EIO');
  Stick.Hang := False;
  ClockStep := 0;
end;

procedure TestWrites;
var
  NewPba: Word;
  Reads: LongInt;
begin
  FreshStick;
  PlaceBlock(10, 5, $A5, $F8, $FF);
  Check(NewCard = MemstickErrorNone, 'writes: init');
  FillChar(Buffer, SizeOf(Buffer), $5A);
  Reads := Stick.Reads;
  Check(MsbTransfer(Msb, True, LbaOffset(5, 0), 16384, @Buffer[0]) = MemstickErrorNone, 'whole block write');
  NewPba := Msb^.LogicalToPhysical[5];
  Check(NewPba = 2, 'random 0: the first free block of zone 0');
  Check(PageFilled(NewPba, 0, $5A) and PageFilled(NewPba, 31, $5A), 'new block programmed');
  Check((Stick.Flash[NewPba][0].Extra[0] = $F8) and (Stick.Flash[NewPba][0].Extra[1] = $FF) and
    (Stick.Flash[NewPba][0].Extra[2] = 0) and (Stick.Flash[NewPba][0].Extra[3] = 5),
    'extra data: overwrite F8h, management FFh, lba 5');
  Check(Stick.Reads - Reads = 32, 'block not known erased: verified (32 page reads)');
  Check(PageFilled(10, 0, $FF) and not MsbTestBit(Msb^.UsedBlocks, 10) and MsbTestBit(Msb^.ErasedBlocks, 10),
    'old block erased and free');
  Check(MsbTestBit(Msb^.UsedBlocks, NewPba), 'new block used');
  { Again into an erased block: random 7 is the 8th free block. }
  SetRandom([7]);
  FillChar(Buffer, SizeOf(Buffer), $C3);
  Reads := Stick.Reads;
  Check(MsbTransfer(Msb, True, LbaOffset(5, 0), 16384, @Buffer[0]) = MemstickErrorNone, 'second block write');
  Check(Msb^.LogicalToPhysical[5] = 10, 'the 8th free block is pba 10 (erased before)');
  Check(Stick.Reads - Reads = 0, 'erased block: no verify');
  Check(PageFilled(NewPba, 0, $FF), 'previous block erased');
  Msb^.VerifyWrites := True;
  SetRandom([0]);
  Reads := Stick.Reads;
  MsbTransfer(Msb, True, LbaOffset(5, 0), 16384, @Buffer[0]);
  Check((Msb^.LogicalToPhysical[5] = NewPba) and (Stick.Reads - Reads = 32), 'verify_writes: erased block verified too');
  Msb^.VerifyWrites := False;
  { Zone 1 lba to a zone 1 block. }
  SetRandom([0]);
  Check(MsbTransfer(Msb, True, LbaOffset(494, 0), 16384, @Buffer[0]) = MemstickErrorNone, 'write lba 494');
  Check(Msb^.LogicalToPhysical[494] = 512, 'lba 494 into zone 1''s first block');
  Check(MsbTransfer(Msb, False, LbaOffset(494, 9), 512, @Buffer[0]) = MemstickErrorNone, 'read back lba 494');
  Check(BufferFilled(@Buffer[0], 512, $C3), 'lba 494 data');
  Check(MsbWriteBlock(Msb, 0, 3, @Buffer[0]) = -22, 'write to a boot block refused');
  Check(MsbWriteBlock(Msb, 600, 3, @Buffer[0]) = -22, 'write across zones refused');
  Check(MsbWriteBlock(Msb, MsBlockInvalid, 3, @Buffer[0]) = -22, 'write to MS_BLOCK_INVALID refused');
end;

procedure TestCache;
var
  Pba: Word;
  Page: LongInt;
  AllWritten: Boolean;
begin
  FreshStick;
  PlaceBlock(10, 5, $A5, $F8, $FF);
  Stick.Flash[10][4].Extra[0] := $F8 and not MsOverwritePagesNormal;
  Check(NewCard = MemstickErrorNone, 'cache: init');
  FillChar(Buffer, 512, $11);
  Check(MsbTransfer(Msb, True, LbaOffset(5, 2), 512, @Buffer[0]) = MemstickErrorNone, 'one page write');
  Check((Msb^.CacheBlockLba = 5) and (Msb^.ValidCachePages = 4), 'page 2 of lba 5 cached');
  Check(PageFilled(10, 2, $A5), 'flash untouched');
  Check(Msb^.CacheFlushDue = 2000, 'flush due 1000 ms on');
  FillChar(Buffer, 512, 0);
  MsbTransfer(Msb, False, LbaOffset(5, 2), 512, @Buffer[0]);
  Check(BufferFilled(@Buffer[0], 512, $11), 'read from the cache');
  MsbTransfer(Msb, False, LbaOffset(5, 7), 512, @Buffer[0]);
  Check((Msb^.ValidCachePages and (1 shl 7)) <> 0, 'page read of the cached block added to it');
  MsbTransfer(Msb, False, LbaOffset(6, 7), 512, @Buffer[0]);
  Check(Msb^.CacheBlockLba = 5, 'read of another block does not move the cache');
  Now := 1999;
  Check((MsbFlushIfDue(Msb, False) = MemstickErrorNone) and (Msb^.CacheBlockLba = 5), 'not due at 999 ms');
  Now := 2000;
  Check(MsbFlushIfDue(Msb, False) = MemstickErrorNone, 'flush when due');
  Pba := Msb^.LogicalToPhysical[5];
  Check((Msb^.CacheBlockLba = MsBlockInvalid) and (Pba <> 10), 'flushed to a new block');
  Check(PageFilled(Pba, 2, $11) and PageFilled(Pba, 0, $A5) and PageFilled(Pba, 31, $A5), 'merged block');
  Check((Stick.Flash[Pba][4].Extra[0] and MsOverwritePagesNormal) = 0, 'page bad before: flagged on the new block');
  Check((Stick.Flash[Pba][3].Extra[0] and MsOverwritePagesNormal) = MsOverwritePagesNormal, 'other pages normal');
  { A write to another block flushes the cached one first. }
  FillChar(Buffer, 512, $22);
  MsbTransfer(Msb, True, LbaOffset(7, 0), 512, @Buffer[0]);
  FillChar(Buffer, 512, $33);
  MsbTransfer(Msb, True, LbaOffset(8, 1), 512, @Buffer[0]);
  Check((Msb^.CacheBlockLba = 8) and (Msb^.LogicalToPhysical[7] <> MsBlockInvalid), 'lba 7 flushed for lba 8');
  Pba := Msb^.LogicalToPhysical[7];
  Check(PageFilled(Pba, 0, $22) and PageFilled(Pba, 1, $FF), 'new lba: pages not written are FFh');
  { A whole-block write of the cached block drops the cache. }
  FillChar(Buffer, SizeOf(Buffer), $44);
  MsbTransfer(Msb, True, LbaOffset(8, 0), 16384, @Buffer[0]);
  Check(Msb^.CacheBlockLba = MsBlockInvalid, 'whole-block write discards the cache');
  Pba := Msb^.LogicalToPhysical[8];
  Check(PageFilled(Pba, 1, $44), 'whole-block data wins');
  { Pages 1 to 31 of lba 9 and page 0 of lba 10: all through the cache. }
  MsbTransfer(Msb, True, LbaOffset(9, 1), 32 * 512, @Buffer[0]);
  Check(Msb^.CacheBlockLba = 10, 'partial requests go through the cache');
  Check(MsbFlushIfDue(Msb, True) = MemstickErrorNone, 'forced flush');
  AllWritten := True;
  for Page := 1 to 31 do
    AllWritten := AllWritten and PageFilled(Msb^.LogicalToPhysical[9], Page, $44);
  Check(AllWritten, 'lba 9 pages 1-31 written');
  Check(PageFilled(Msb^.LogicalToPhysical[9], 0, $FF), 'lba 9 page 0 FFh');
  Check(PageFilled(Msb^.LogicalToPhysical[10], 0, $44) and PageFilled(Msb^.LogicalToPhysical[10], 1, $FF),
    'lba 10 page 0 written');
end;

procedure TestFailures;
var
  Pba: Word;
begin
  { A write error: the block marked bad, another taken. }
  FreshStick;
  Check(NewCard = MemstickErrorNone, 'failures: init');
  SetRandom([0, 1]);
  Stick.FailWrite := 2;
  FillChar(Buffer, SizeOf(Buffer), $77);
  Check(MsbTransfer(Msb, True, LbaOffset(3, 0), 16384, @Buffer[0]) = MemstickErrorNone, 'write after a bad block');
  Pba := Msb^.LogicalToPhysical[3];
  Check((Pba <> 2) and PageFilled(Pba, 5, $77), 'another block took the data');
  Check((Stick.Flash[2][0].Extra[0] and MsOverwriteBlockStatus) = 0, 'failed block BKST cleared');
  Check(not Msb^.ReadOnly, 'still writable');
  { A write that fails once: the block erased and written again, and
    still marked used. }
  FreshStick;
  NewCard;
  SetRandom([0]);
  Stick.FailWrite := 2;
  Stick.FailWriteOnce := True;
  FillChar(Buffer, SizeOf(Buffer), $78);
  Check(MsbTransfer(Msb, True, LbaOffset(3, 0), 16384, @Buffer[0]) = MemstickErrorNone, 'write that fails once');
  Check((Msb^.LogicalToPhysical[3] = 2) and PageFilled(2, 31, $78), 'second try into the same block');
  Check(MsbTestBit(Msb^.UsedBlocks, 2) and (Msb^.FreeBlockCount[0] = 512 - 4), 'retried block stays used');
  Check(MsbGetFreeBlock(Msb, 0) <> 2, 'the next free block is another');
  { Three blocks failing: read-only, the failed blocks kept used. }
  FreshStick;
  NewCard;
  SetRandom([0]);
  Stick.FailWrite := -2;
  Check(MsbTransfer(Msb, True, LbaOffset(3, 0), 16384, @Buffer[0]) = MsbErrorBadMessage, 'three failed blocks');
  Check(Msb^.ReadOnly, 'then read-only');
  Check(MsbTestBit(Msb^.UsedBlocks, 2) and MsbTestBit(Msb^.UsedBlocks, 3) and MsbTestBit(Msb^.UsedBlocks, 4),
    'blocks 2, 3, 4 tried, kept used');
  Check((Stick.Flash[4][0].Extra[0] and MsOverwriteBlockStatus) = 0, 'and marked bad');
  Check(MsbTransfer(Msb, True, LbaOffset(3, 0), 512, @Buffer[0]) = MsbErrorReadOnly, 'writes EROFS after');
  { An erase that fails: marked bad. }
  FreshStick;
  PlaceBlock(10, 5, $A5, $F8, $FF);
  NewCard;
  Stick.FailErase := 10;
  Check(MsbTransfer(Msb, True, LbaOffset(5, 0), 16384, @Buffer[0]) = MemstickErrorNone, 'update with a failing erase');
  Check((Stick.Flash[10][0].Extra[0] and MsOverwriteBlockStatus) = 0, 'unerasable block BKST cleared');
  Check((Stick.Flash[10][0].Extra[0] and MsOverwriteUpdateStatus) = 0, 'old block had UDST cleared first');
  { No free block left in the zone: read-only (worn out). }
  FreshStick;
  NewCard;
  Msb^.FreeBlockCount[0] := 0;
  Check(MsbGetFreeBlock(Msb, 0) = MsBlockInvalid, 'no free block');
  Check(Msb^.ReadOnly, 'worn out: read-only');
end;

procedure TestReadOnly;
begin
  FreshStick;
  Stick.Flash[0][0].Data[MsBootAttributesOffset + 56] := 1;
  Stick.Flash[1][0].Data[MsBootAttributesOffset + 56] := 1;
  Check(NewCard = MemstickErrorNone, 'device_type 1 stick: init');
  Check(Msb^.ReadOnly, 'device_type & 3: read-only');
  Check(MsbTransfer(Msb, True, LbaOffset(1, 0), 512, @Buffer[0]) = MsbErrorReadOnly, 'write: EROFS');
  Check(MsbTransfer(Msb, False, LbaOffset(1, 0), 512, @Buffer[0]) = MemstickErrorNone, 'read still works');
  FreshStick;
  Stick.Registers[7] := MemstickClassRom;
  Check((NewCard = MemstickErrorNone) and Msb^.ReadOnly, 'ROM class: read-only');
  FreshStick;
  Stick.Registers[7] := MemstickClassReadOnly;
  Check((NewCard = MemstickErrorNone) and not Msb^.ReadOnly, 'RO class: writable (Linux checks ROM only)');
end;

{ The second review's fixes: the flush timer fires once, msb_start
  writes the cache back, and a stick of under one zone is not taken. }
procedure TestTimerAndStart;
var
  Pba: Word;
begin
  FreshStick;
  PlaceBlock(10, 5, $A5, $F8, $FF);
  Check(NewCard = MemstickErrorNone, 'timer: init');
  FillChar(Buffer, 512, $5A);
  MsbTransfer(Msb, True, LbaOffset(5, 3), 512, @Buffer[0]);
  Check(Msb^.CacheFlushArmed and (Msb^.CacheFlushDue = 2000), 'timer armed with the cache');
  { The flush the timer runs fails (no CED): the cache stays, the timer
    does not run again. }
  Now := 2000;
  Stick.Hang := True;
  ClockStep := 100;
  Check(MsbFlushIfDue(Msb, False) <> MemstickErrorNone, 'a due flush that fails');
  Stick.Hang := False;
  ClockStep := 0;
  Check((Msb^.CacheBlockLba = 5) and not Msb^.CacheFlushArmed, 'cache kept, timer spent');
  Now := Now + 5000;
  Check((MsbFlushIfDue(Msb, False) = MemstickErrorNone) and (Msb^.CacheBlockLba = 5),
    'no second flush from the spent timer');
  Check(Msb^.LogicalToPhysical[5] = 10, 'flash untouched since');
  { memstick_check kept the stick: msb_start drops the window and
    writes the cache back. }
  MsbStart(Msb);
  Pba := Msb^.LogicalToPhysical[5];
  Check((Msb^.CacheBlockLba = MsBlockInvalid) and (Pba <> 10), 'start: cache written back');
  Check(PageFilled(Pba, 3, $5A) and PageFilled(Pba, 4, $A5), 'start: merged block');
  { A discarded cache disarms the timer. }
  MsbTransfer(Msb, True, LbaOffset(6, 0), 512, @Buffer[0]);
  MsbTransfer(Msb, True, LbaOffset(6, 0), 16384, @Buffer[0]);
  Check((Msb^.CacheBlockLba = MsBlockInvalid) and not Msb^.CacheFlushArmed, 'discard disarms the timer');
  { Fewer than 512 blocks: zone_count 0, logical_block_count -2. }
  FreshStick;
  Stick.Flash[0][0].Data[MsBootAttributesOffset + 4] := Byte(500 shr 8);
  Stick.Flash[0][0].Data[MsBootAttributesOffset + 5] := 500 and $FF;
  Stick.Flash[1][0].Data[MsBootAttributesOffset + 4] := Byte(500 shr 8);
  Stick.Flash[1][0].Data[MsBootAttributesOffset + 5] := 500 and $FF;
  Check(NewCard = MsbErrorNoMemory, 'under one zone: not taken (ENOMEM)');
  Check(Msb^.LogicalBlockCount = 0, 'no logical blocks');
end;
