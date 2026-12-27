{ The encodings on canned bytes (ms_block.h's layouts). }
procedure TestFormat;
var
  Page: array[0..MsBootPageBytes - 1] of Byte;
  Boot: TMsBootPage;
  Parameter: TMsParameter;
  Extra: TMsExtra;
  Bytes: array[0..5] of Byte;
  Geometry: TMsGeometry;
  Status: TMsStatus;
const
  { A 64 MB stick's boot page fields: block id 1, disabled-block
    table at 0 of 6 bytes, CIS/IDI at 200h of 100h, class 1, 16 KB
    blocks, 4096 blocks, 3984 effective, 512-byte pages, 16 extra
    bytes, maker 00ECh device 0079h, capacity 64, controller 0102h
    function 1001h, 4-bit transfers, format 1, application 0, device
    type 0. }
  Canned: array[0..39] of record Offset: Word; Value: Byte; end = (
    (Offset: 0; Value: $00), (Offset: 1; Value: $01), (Offset: 2; Value: $12), (Offset: 3; Value: $34),
    (Offset: 188; Value: $02),
    (Offset: 368; Value: $00), (Offset: 369; Value: $00), (Offset: 370; Value: $00), (Offset: 371; Value: $00),
    (Offset: 372; Value: $00), (Offset: 373; Value: $00), (Offset: 374; Value: $00), (Offset: 375; Value: $06),
    (Offset: 376; Value: $01),
    (Offset: 382; Value: $02), (Offset: 383; Value: $00), (Offset: 386; Value: $01), (Offset: 387; Value: $00),
    (Offset: 416; Value: $01), (Offset: 418; Value: $00), (Offset: 419; Value: $10),
    (Offset: 420; Value: $10), (Offset: 421; Value: $00), (Offset: 422; Value: $0F), (Offset: 423; Value: $90),
    (Offset: 424; Value: $02), (Offset: 425; Value: $00), (Offset: 426; Value: $10),
    (Offset: 444; Value: $00), (Offset: 445; Value: $EC), (Offset: 446; Value: $00), (Offset: 447; Value: $79),
    (Offset: 449; Value: $40), (Offset: 454; Value: $01), (Offset: 455; Value: $02),
    (Offset: 456; Value: $10), (Offset: 457; Value: $01),
    (Offset: 467; Value: $01), (Offset: 470; Value: $01), (Offset: 472; Value: $00));
var
  Index: LongInt;
begin
  FillChar(Page, SizeOf(Page), 0);
  for Index := 0 to High(Canned) do
    Page[Canned[Index].Offset] := Canned[Index].Value;
  Boot := ParseMsBootPage(@Page[0]);
  Check(MsBootBlockId(@Page[0]) = MsBlockBootId, 'boot block id 0001h');
  Check(Boot.FormatReserved = $1234, 'format_reserved big endian');
  Check(Boot.DataEntry = 2, 'data_entry at 188');
  Check((Boot.DisabledBlockStart = 0) and (Boot.DisabledBlockSize = 6), 'disabled_block at 368, size 6');
  Check(Boot.DisabledBlockType = 1, 'disabled_block data_type_id');
  Check((Boot.CisIdiStart = $200) and (Boot.CisIdiSize = $100), 'cis_idi at 380');
  Check(Boot.MemorystickClass = 1, 'memorystick_class at 416');
  Check(Boot.BlockSizeKilobytes = 16, 'block_size in KB');
  Check(Boot.NumberOfBlocks = 4096, 'number_of_blocks');
  Check(Boot.NumberOfEffectiveBlocks = 3984, 'number_of_effective_blocks');
  Check(Boot.PageSize = 512, 'page_size');
  Check(Boot.ExtraDataSize = 16, 'extra_data_size');
  Check((Boot.MemoryManufacturer = $EC) and (Boot.MemoryDevice = $79), 'memory maker and device codes');
  Check(Boot.ImplementedCapacity = 64, 'implemented_capacity');
  Check((Boot.ControllerNumber = $0102) and (Boot.ControllerFunction = $1001), 'controller number and function');
  Check(Boot.TransferSupporting = 1, 'transfer_supporting at 467');
  Check((Boot.FormatType = 1) and (Boot.Application = 0) and (Boot.DeviceType = 0), 'format, application, device type');

  Parameter.System := MsSystemBlockAddressMode or MsSystemParallel;
  Parameter.BlockAddressHigh := 0;
  Parameter.BlockAddress := $1234;
  Parameter.Cp := MsCpPage;
  Parameter.PageAddress := 7;
  EncodeMsParameter(Parameter, @Bytes[0]);
  Check((Bytes[0] = $88) and (Bytes[1] = 0) and (Bytes[2] = $12) and (Bytes[3] = $34) and (Bytes[4] = $20) and
    (Bytes[5] = 7), 'param register bytes (system, msb, be16 block, cp, page)');
  Extra.OverwriteFlag := $F8;
  Extra.ManagementFlag := $FF;
  Extra.LogicalAddress := $01EE;
  EncodeMsExtra(Extra, @Bytes[0]);
  Check((Bytes[0] = $F8) and (Bytes[1] = $FF) and (Bytes[2] = $01) and (Bytes[3] = $EE), 'extra data bytes');
  Extra := DecodeMsExtra(@Bytes[0]);
  Check(Extra.LogicalAddress = $01EE, 'extra data logical address big endian');
  Bytes[0] := 0; Bytes[1] := $C0; Bytes[2] := 0; Bytes[3] := $15;
  Status := DecodeMsStatus(@Bytes[0]);
  Check((Status.Interrupt = $C0) and (Status.Status1 = $15), 'status register: INT at 1, status1 at 3');
  Check((Status.Status1 and MsStatus1Uncorrectable) = $15, 'UCFG|UCEX|UCDT uncorrectable');
  Check(MsStatus1Corrected = $2A, 'FGER|EXER|DTER corrected');

  Check(MsZoneOfLogical(0) = 0, 'lba 0 in zone 0');
  Check(MsZoneOfLogical(493) = 0, 'lba 493 in zone 0');
  Check(MsZoneOfLogical(494) = 1, 'lba 494 in zone 1');
  Check(MsZoneOfLogical(989) = 1, 'lba 989 in zone 1');
  Check(MsZoneOfLogical(990) = 2, 'lba 990 in zone 2');
  Check((MsZoneOfPhysical(511) = 0) and (MsZoneOfPhysical(512) = 1), 'pba zones of 512');
  Check(MsLogicalBlockCount(8) = 3966, '8 zones: 8 * 496 - 2 logical blocks');
  Check(MsGeometryFor(4, Geometry) and (Geometry.Cylinders = 247) and (Geometry.Heads = 2) and (Geometry.Sectors = 16),
    'chs 4 MB');
  Check(MsGeometryFor(64, Geometry) and (Geometry.Cylinders = 991) and (Geometry.Heads = 8), 'chs 64 MB');
  Check(MsGeometryFor(128, Geometry) and (Geometry.Heads = 16), 'chs 128 MB');
  Check(not MsGeometryFor(256, Geometry) and (Geometry.Cylinders = 0), 'no chs for 256 MB');
  Check((MsCommandBlockRead = $AA) and (MsCommandBlockWrite = $55) and (MsCommandBlockErase = $99) and
    (MsCommandReset = $3C), 'MS_CMD values');
  Check((MsCpOverwrite = $80) and (MsCpExtra = $40) and (MsCpPage = $20) and (MsCpBlock = 0), 'CP values');
  Check(MsManagementNormal = $34, 'MEMSTICK_MANAGEMENT_FLAG_NORMAL');
  Check(MsOverwritePagesNormal = $60, 'MEMSTICK_OV_PG_NORMAL');
  Bytes[0] := $FF; Bytes[1] := 0; Bytes[2] := $01; Bytes[3] := $FF;
  Check(MemstickCardKind(DecodeMemstickId(@Bytes[0])) = MemstickCardUnknown, 'legacy I/O category: no driver');
  Bytes[0] := $FF; Bytes[1] := 0; Bytes[2] := $FF; Bytes[3] := $03;
  Check(MemstickCardKind(DecodeMemstickId(@Bytes[0])) = MemstickCardLegacy, 'legacy write-protected class taken');
  Bytes[0] := 0; Bytes[2] := 0; Bytes[3] := 0;
  Check(MemstickCardKind(DecodeMemstickId(@Bytes[0])) = MemstickCardLegacy, 'Duo (00h, 00h, 00h) is ms_block''s');
  Bytes[0] := 1;
  Check(MemstickCardKind(DecodeMemstickId(@Bytes[0])) = MemstickCardPro, 'PRO stays mspro_block''s');
end;
