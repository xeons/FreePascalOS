{ Power cuts at every flash operation of a block update and of a cache
  flush: after the power returns, msb_init_card's scan must give each
  logical block its old contents or its new ones, whole, with the
  block counts consistent (no BUG notice) and the stick writable. }

function BlockReads(Lba: LongInt; out Value: Byte): Boolean;
var
  Index: LongInt;
begin
  Result := MsbTransfer(Msb, False, LbaOffset(Lba, 0), 16384, @Buffer[0]) = MemstickErrorNone;
  Value := Buffer[0];
  if not Result then
    Exit;
  for Index := 1 to 16383 do
    if Buffer[Index] <> Value then
      Exit(False);
end;

function CountUsed(Zone: LongInt): LongInt;
var
  Pba: LongInt;
begin
  Result := 0;
  for Pba := Zone * 512 to Zone * 512 + 511 do
    if MsbTestBit(Msb^.UsedBlocks, Pba) then
      Inc(Result);
end;

procedure TestPowerCuts;
var
  Cut, Operations, Base: LongInt;
  Value, Other: Byte;
  Consistent, Counted, Finished, Mapped: Boolean;
  CutRuns: LongInt;
begin
  { How many flash operations one update takes. }
  FreshStick;
  PlaceBlock(200, 3, $11, $F8, $FF);
  PlaceBlock(201, 4, $22, $F8, $FF);
  NewCard;
  Base := Stick.FlashOperations;
  FillChar(Buffer, SizeOf(Buffer), $33);
  MsbTransfer(Msb, True, LbaOffset(3, 0), 16384, @Buffer[0]);
  Operations := Stick.FlashOperations - Base;
  Check(Operations = 1 + 32 + 1, 'an update: flag, 32 pages, erase');

  Consistent := True;
  Counted := True;
  Finished := True;
  Mapped := True;
  CutRuns := 0;
  for Cut := 0 to Operations do
  begin
    FreshStick;
    SetRandom([Cut * 3]);
    PlaceBlock(200, 3, $11, $F8, $FF);
    PlaceBlock(201, 4, $22, $F8, $FF);
    NewCard;
    Stick.CutAfter := Stick.FlashOperations + Cut;
    FillChar(Buffer, SizeOf(Buffer), $33);
    MsbTransfer(Msb, True, LbaOffset(3, 0), 16384, @Buffer[0]);
    if Stick.Cut then
      Inc(CutRuns);
    PowerStick;
    if NewCard <> MemstickErrorNone then
    begin
      Finished := False;
      Continue;
    end;
    if not BlockReads(3, Value) or ((Value <> $11) and (Value <> $33)) then
      Consistent := False;
    if Cut = Operations then
      Mapped := Mapped and (Value = $33);
    if not BlockReads(4, Other) or (Other <> $22) then
      Consistent := False;
    if (BugNotices <> 0) or Msb^.ReadOnly or (Msb^.FreeBlockCount[0] <> 512 - CountUsed(0)) then
      Counted := False;
  end;
  Check(CutRuns = Operations, 'every cut point reached');
  Check(Finished, 'the stick comes up after every cut');
  Check(Consistent, 'after every cut: old or new block, whole; others untouched');
  Check(Counted, 'after every cut: free counts match the bitmap, no BUG, writable');
  Check(Mapped, 'no cut: the new data');

  { The same through the cache: page 5 of lba 4 written, flushed. }
  Consistent := True;
  Counted := True;
  for Cut := 0 to Operations + 1 do
  begin
    FreshStick;
    PlaceBlock(201, 4, $22, $F8, $FF);
    NewCard;
    FillChar(Buffer, 512, $44);
    MsbTransfer(Msb, True, LbaOffset(4, 5), 512, @Buffer[0]);
    Stick.CutAfter := Stick.FlashOperations + Cut;
    MsbFlushIfDue(Msb, True);
    PowerStick;
    if NewCard <> MemstickErrorNone then
    begin
      Consistent := False;
      Continue;
    end;
    MsbTransfer(Msb, False, LbaOffset(4, 5), 512, @Buffer[0]);
    Value := Buffer[0];
    if not BufferFilled(@Buffer[0], 512, Value) or ((Value <> $22) and (Value <> $44)) then
      Consistent := False;
    MsbTransfer(Msb, False, LbaOffset(4, 0), 512, @Buffer[0]);
    if not BufferFilled(@Buffer[0], 512, $22) then
      Consistent := False;
    if (BugNotices <> 0) or Msb^.ReadOnly then
      Counted := False;
  end;
  Check(Consistent, 'cache flush cut anywhere: page old or new, the rest kept');
  Check(Counted, 'cache flush cuts: no BUG, writable');
end;
