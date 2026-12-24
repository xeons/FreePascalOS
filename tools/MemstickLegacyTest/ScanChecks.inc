{ msb_init_card on the simulated stick: boot blocks, the disabled-block
  table, msb_ftl_scan's cases. }
procedure TestBootAndScan;
const
  Bad: array[0..2] of Word = (100, 2000, 100);
var
  Geometry: TMsGeometry;
begin
  { Serial host: no 4-bit switch, INT read by GET_INT. }
  InitializeStickHost(False);
  FormatStick(-1, 3, Bad);
  Check(NewCard = MemstickErrorNone, 'init with one boot block at 3');
  Check((Msb^.BootBlockCount = 1) and (Msb^.BootBlockLocations[0] = 3) and
    (Msb^.BootBlockLocations[1] = MsBlockInvalid), 'one boot block found');
  Check(not Stick.Parallel and ((Msb^.Capabilities and MemstickCapAutoGetInterrupt) = 0), 'serial host stays serial');
  Check(Stick.GetInterrupts > 0, 'serial: INT read with GET_INT');

  FormatStick(-1, -1, Bad);
  Check(NewCard = -5, 'no boot block: EIO');
  Check(String(LastNotice) = 'media doesn''t contain master page, aborting', 'no master page notice');

  { The 4-bit host, two boot blocks, the scan's cases. }
  InitializeStickHost(True);
  FormatStick(0, 1, Bad);
  Stick.Flash[2][0].Extra[1] := $FF and not MsManagementSystem;
  { Block 5: boot id without the system flag cleared: not a boot block. }
  Stick.Flash[5][0].Data[1] := 1;
  PlaceBlock(10, 5, $A5, $F8, $FF);
  PlaceBlock(600, 600, $66, $F8, $FF);
  PlaceBlock(20, 700, $20, $F8, $FF);
  PlaceBlock(30, 6, $30, $78, $FF);
  PlaceBlock(31, 6, $31, $F8, $DF);
  PlaceBlock(32, 6, $32, $F8, $F7);
  PlaceBlock(40, 7, $40, $F8, $FF);
  PlaceBlock(41, 7, $41, $E8, $FF);
  PlaceBlock(50, 8, $50, $E8, $FF);
  PlaceBlock(51, 8, $51, $F8, $FF);
  PlaceBlock(60, 9, $60, $F8, $FF);
  PlaceBlock(61, 9, $61, $F8, $FF);
  PlaceBlock(62, MsBlockInvalid, $62, $F8, $FF);
  Stick.Flash[70][0].EccStatus := $10;
  Check(NewCard = MemstickErrorNone, 'init on the 4-bit host');
  Check((Msb^.BootBlockCount = 2) and (Msb^.BootBlockLocations[0] = 0) and (Msb^.BootBlockLocations[1] = 1),
    'boot blocks 0 and 1');
  Check(Stick.Parallel and ((Msb^.Capabilities and MemstickCapAutoGetInterrupt) <> 0) and
    ((Msb^.Parameter.System and MsSystemParallel) <> 0), '4-bit: PAM set, host INT used');
  Check((Msb^.Capabilities and MemstickCapParallel4) <> 0, 'transfer_supporting 1: CAP_PAR4');
  Check((Msb^.BlockCount = 1024) and (Msb^.PageSize = 512) and (Msb^.PagesInBlock = 32) and
    (Msb^.BlockSize = 16384), 'geometry from the boot page');
  Check((Msb^.ZoneCount = 2) and (Msb^.LogicalBlockCount = 990), '2 zones, 990 logical blocks');
  Check(MsbCapacitySectors(Msb) = 31680, 'capacity 32 * 990 sectors');
  Geometry := Msb^.Geometry;
  Check((Geometry.Cylinders = 495) and (Geometry.Heads = 4) and (Geometry.Sectors = 16), 'chs of 16 MB');
  Check(MsbTestBit(Msb^.UsedBlocks, 0) and MsbTestBit(Msb^.UsedBlocks, 1), 'boot blocks used');
  Check(MsbTestBit(Msb^.UsedBlocks, 100), 'disabled block 100 used');
  Check(Msb^.LogicalToPhysical[5] = 10, 'lba 5 -> pba 10');
  Check(Msb^.LogicalToPhysical[600] = 600, 'lba 600 -> pba 600 (zone 1)');
  Check(not MsbTestBit(Msb^.UsedBlocks, 20) and PageFilled(20, 0, $FF) and (Msb^.LogicalToPhysical[700] = $FFFF),
    'lba of another zone: erased');
  Check(MsbTestBit(Msb^.UsedBlocks, 30) and (Msb^.LogicalToPhysical[6] = $FFFF), 'BKST clear: used, not mapped');
  Check(MsbTestBit(Msb^.UsedBlocks, 31) and PageFilled(31, 0, $31), 'management not normal: used, kept');
  Check(not MsbTestBit(Msb^.UsedBlocks, 32) and PageFilled(32, 0, $FF), 'ATFLG clear: erased');
  Check((Msb^.LogicalToPhysical[7] = 41) and PageFilled(40, 0, $FF), 'collision: the later block without UDST wins');
  Check((Msb^.LogicalToPhysical[8] = 50) and PageFilled(51, 0, $FF), 'collision: the earlier block without UDST wins');
  Check((Msb^.LogicalToPhysical[9] = 61) and PageFilled(60, 0, $FF), 'collision, both with UDST: the later wins');
  Check(not MsbTestBit(Msb^.UsedBlocks, 62) and PageFilled(62, 0, $62), 'no logical address: free, left');
  Check(not MsbTestBit(Msb^.UsedBlocks, 70) and (Stick.Flash[70][0].EccStatus = 0), 'damaged extra data: erased');
  Check(MsbTestBit(Msb^.ErasedBlocks, 20) and MsbTestBit(Msb^.ErasedBlocks, 70), 'erased blocks noted');
  { Zone 0 used: 0, 1, 100, 10, 30, 31, 41, 50, 61, and 2 (system flag
    clear, no boot id: management not normal). }
  Check(MsbTestBit(Msb^.UsedBlocks, 2), 'system block without the boot id: used');
  Check(Msb^.FreeBlockCount[0] = 512 - 10, 'zone 0 free count');
  Check(Msb^.FreeBlockCount[1] = 511, 'zone 1 free count');
  Check(not Msb^.ReadOnly and (BugNotices = 0), 'no BUG, writable');

  { The first boot block's table unreadable: the second one's used. }
  FormatStick(0, 1, Bad);
  Stick.Flash[0][1].EccStatus := $10;
  Check(NewCard = MemstickErrorNone, 'init with the first table unreadable');
  Check(MsbTestBit(Msb^.UsedBlocks, 100), 'table read from the second boot block');
  Check((Stick.Flash[0][1].Extra[0] and MsOverwritePageStatus0) = 0, 'the unreadable table page marked bad');

  { A 4-bit switch that fails: serial again, full reset. }
  FormatStick(0, 1, Bad);
  Stick.FailParallel := True;
  Check(NewCard = MemstickErrorNone, 'init when the 4-bit switch fails');
  Check(not Stick.Parallel and ((Msb^.Parameter.System and MsSystemParallel) = 0) and
    ((Msb^.Capabilities and MemstickCapAutoGetInterrupt) = 0), 'failed switch: PAM cleared, serial');
  Check(LastNotice <> nil, 'switch failure noticed');
end;
