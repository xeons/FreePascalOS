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
  USB Attached SCSI and xHCI bulk streams against Linux 7.3.7's
  definitions: xhci_alloc_streams' arithmetic (stream 0 added, each
  endpoint's companion cutting it, the context array a power of two
  capped at MaxPSASize, can_do_streams and the XHCI_BROKEN_STREAMS
  controllers), the endpoint context's MaxPStreams and LSA, a stream
  context entry, DB_VALUE, Set TR Dequeue's stream fields; and uas.c's
  and uas-detect.h's: the UAS setting and its pipes found by Pipe Usage
  descriptors (a Bulk-Only setting 0 with a UAS setting 1, as real
  bridges have them), uas_use_uas_driver's ASMedia, Seagate and HIKSEMI
  rules, unusual_uas.h's entries with their release ranges,
  usb-storage.quirks= (usb_stor_adjust_quirks), the COMMAND IU's layout,
  uas_sense's length rules, uas_evaluate_response_iu's host bytes,
  uas_sdev_configure's settings and the invalid-CDB sense.
}
unit UasTests;

{$mode objfpc}

interface

procedure TestUas;

implementation

uses
  Drivers.XhciStreams,
  Drivers.UasProtocol,
  UsbTestChecks;

{ HCCPARAMS1 with MaxPSASize Field. }
function Parameters(Field: LongWord): LongWord;
begin
  Result := Field shl 12;
end;

procedure TestStreamArithmetic;
var
  Allocation: TStreamAllocation;
  Usable: LongWord;
begin
  CheckNumber(XhciPrimaryStreamArraySize(Parameters(0)), 2, 'MaxPSASize 0 is two entries');
  CheckNumber(XhciPrimaryStreamArraySize(Parameters(7)), 256, 'MaxPSASize 7 is 256 entries');
  CheckNumber(XhciPrimaryStreamArraySize(Parameters(15)), 65536, 'MaxPSASize 15 is 65536 entries');
  Check(not XhciCanDoStreams(Parameters(0), False), 'MaxPSASize 0 (2 streams) means no streams');
  Check(XhciCanDoStreams(Parameters(1), False), 'MaxPSASize 1 (4 entries) can do streams');
  Check(not XhciCanDoStreams(Parameters(7), True), 'a broken-streams controller cannot');
  Check(XhciStreamsBroken($1B73, $1000) and XhciStreamsBroken($1B73, $1009), 'Fresco Logic PDK and FL1009');
  Check(XhciStreamsBroken($1B6F, $7023) and XhciStreamsBroken($1B6F, $7052), 'Etron EJ168 and EJ188');
  Check(XhciStreamsBroken($1106, $3432) and XhciStreamsBroken($1B21, $1042), 'VIA 3432 and ASMedia 1042');
  Check(not XhciStreamsBroken($1B21, $1142) and not XhciStreamsBroken($8086, $A36D),
    'ASMedia 1142 and an Intel controller have streams');
  CheckNumber(UsbSuperSpeedMaximumStreams(0), 0, 'a companion without streams');
  CheckNumber(UsbSuperSpeedMaximumStreams(4), 16, 'MaxStreams 4 is 16 streams');
  CheckNumber(UsbSuperSpeedMaximumStreams(16), 65536, 'MaxStreams 16 is 65536');
  CheckNumber(UsbSuperSpeedMaximumStreams(31), 65536, 'past 16 is cut to 16 (config.c)');

  { uas: 256 wanted; QEMU's usb-uas companions allow 16. }
  Check(XhciCalculateStreams(Parameters(7), False, 256, [16, 16, 16], 3, Allocation, Usable),
    'uas on 16-stream endpoints');
  CheckNumber(Allocation.Streams, 17, 'num_streams: 16 + stream 0');
  CheckNumber(Allocation.Contexts, 32, 'num_stream_ctxs: rounded up to 32');
  CheckNumber(Usable, 16, 'usb_alloc_streams returns 16');
  { The smallest endpoint wins. }
  Check(XhciCalculateStreams(Parameters(7), False, 256, [32, 4, 32], 3, Allocation, Usable),
    'endpoints of 32, 4 and 32 streams');
  CheckNumber(Usable, 4, 'the endpoint of 4 cuts it to 4');
  CheckNumber(Allocation.Contexts, 8, 'five streams take an eight-entry array');
  { MaxPSASize caps both. }
  Check(XhciCalculateStreams(Parameters(3), False, 256, [65536, 65536, 65536], 3, Allocation, Usable),
    'a controller of 16 entries');
  CheckNumber(Allocation.Contexts, 16, 'the array is capped at 16 entries');
  CheckNumber(Allocation.Streams, 16, 'num_streams is cut to 16 too');
  CheckNumber(Usable, 15, 'fifteen usable');
  Check(not XhciCalculateStreams(Parameters(7), False, 256, [16, 0, 16], 3, Allocation, Usable),
    'an endpoint without streams fails the allocation');
  Check(not XhciCalculateStreams(Parameters(7), True, 256, [16, 16, 16], 3, Allocation, Usable),
    'so does a broken-streams controller');
  Check(not XhciCalculateStreams(Parameters(7), False, 0, [16], 1, Allocation, Usable),
    'no more than one stream fails');

  { Endpoint context and stream context fields. }
  CheckNumber(XhciMaximumPrimaryStreamsField(32), 4, 'MaxPStreams for 32 entries is fls(32) - 2 = 4');
  CheckNumber(XhciMaximumPrimaryStreamsField(2), 0, 'and 0 for two');
  CheckNumber(XhciStreamEndpointInfo($00000003, 32), $00000003 or (4 shl 10) or (1 shl 15),
    'EP_MAXPSTREAMS(4) and EP_HAS_LSA, the rest kept');
  CheckNumber(XhciStreamEndpointInfo($FFFFFFFF, 0), $FFFFFFFF and not (($1F shl 10) or (1 shl 15)),
    'without streams both are cleared');
  CheckNumber(Int64(XhciStreamContextEntry($12345000, 1)), $12345000 or 2 or 1,
    'SCT_FOR_CTX(SCT_PRI_TR) and the cycle state');
  CheckNumber(XhciDoorbellValue(5, 7), 5 or (7 shl 16), 'DB_VALUE(ep_index 4, stream 7)');
  CheckNumber(Int64(XhciSetDequeueParameter($ABC001, 3)), $ABC001 or 2, 'SCT_FOR_TRB(SCT_PRI_TR) for a stream');
  CheckNumber(Int64(XhciSetDequeueParameter($ABC001, 0)), $ABC001, 'nothing for an endpoint without streams');
  CheckNumber(XhciSetDequeueStatus(3), 3 shl 16, 'STREAM_ID_FOR_TRB');
end;

const
  { A bridge as ASMedia and JMicron ones are: interface 0 setting 0
    Bulk-Only (two endpoints), setting 1 UAS with four, each with its
    SuperSpeed companion (MaxStreams 5: 32) and then its Pipe Usage
    descriptor; the status pipe's companion says 4 (16 streams). }
  BridgeConfiguration: array[0..120] of Byte = (
    9, 2, 121, 0, 1, 1, 0, $C0, 0,
    { Setting 0: Bulk-Only. }
    9, 4, 0, 0, 2, 8, 6, $50, 0,
    7, 5, $81, 2, 0, 4, 0,
    6, $30, 15, 0, 0, 0,
    7, 5, $02, 2, 0, 4, 0,
    6, $30, 15, 0, 0, 0,
    { Setting 1: UAS. }
    9, 4, 0, 1, 4, 8, 6, $62, 0,
    7, 5, $01, 2, 0, 4, 0,
    6, $30, 0, 0, 0, 0,
    4, $24, 1, 0,
    7, 5, $82, 2, 0, 4, 0,
    6, $30, 15, 4, 0, 0,
    4, $24, 2, 0,
    7, 5, $83, 2, 0, 4, 0,
    6, $30, 15, 5, 0, 0,
    4, $24, 3, 0,
    7, 5, $04, 2, 0, 4, 0,
    6, $30, 15, 5, 0, 0,
    4, $24, 4, 0);

  { The same setting without one pipe's Pipe Usage descriptor. }
  BrokenConfiguration: array[0..46] of Byte = (
    9, 2, 47, 0, 1, 1, 0, $80, 50,
    9, 4, 0, 0, 3, 8, 6, $62, 0,
    7, 5, $01, 2, 0, 2, 0,
    4, $24, 1, 0,
    7, 5, $82, 2, 0, 2, 0,
    4, $24, 2, 0,
    7, 5, $83, 2, 0, 2, 0);

procedure TestSetting;
var
  Setting: TUasSetting;
begin
  Check(FindUasSetting(@BridgeConfiguration[0], Length(BridgeConfiguration), 0, UasSpeedSuper, Setting),
    'the bridge''s UAS setting is found');
  CheckNumber(Setting.AlternateSetting, 1, 'it is setting 1');
  CheckNumber(Setting.Endpoints[0].Address, $01, 'pipe 1, command: endpoint 01');
  CheckNumber(Setting.Endpoints[1].Address, $82, 'pipe 2, status: endpoint 82');
  CheckNumber(Setting.Endpoints[2].Address, $83, 'pipe 3, data in: endpoint 83');
  CheckNumber(Setting.Endpoints[3].Address, $04, 'pipe 4, data out: endpoint 04');
  CheckNumber(Setting.Endpoints[0].MaximumPacket, 1024, 'SuperSpeed bulk packets');
  CheckNumber(Setting.Endpoints[0].Streams, 0, 'the command pipe has no streams');
  CheckNumber(Setting.Endpoints[1].Streams, 16, 'the status pipe''s companion says 16');
  CheckNumber(Setting.Endpoints[2].Streams, 32, 'the data pipes'' say 32');
  Check(FindUasSetting(@BridgeConfiguration[0], Length(BridgeConfiguration), 0, UasSpeedHigh, Setting),
    'at high speed too');
  CheckNumber(Setting.Endpoints[1].Streams, 0, 'without streams (no companions below SuperSpeed)');
  Check(not FindUasSetting(@BridgeConfiguration[0], Length(BridgeConfiguration), 1, UasSpeedSuper, Setting),
    'there is no interface 1');
  Check(not FindUasSetting(@BrokenConfiguration[0], Length(BrokenConfiguration), 0, UasSpeedSuper, Setting),
    'a setting missing a pipe is no UAS setting (uas_find_endpoints)');
end;

procedure Facts(out Result: TUasDeviceFacts; Vendor, Product: Word; Power: Byte; Speed: LongWord);
begin
  Result.Vendor := Vendor;
  Result.Product := Product;
  Result.Release := $0100;
  Result.MaximumPower := Power;
  Result.Speed := Speed;
  Result.Manufacturer := '';
  Result.ProductName := '';
  Result.ControllerCanDoStreams := True;
  Result.QuirksOption := '';
end;

procedure TestDecision;
var
  Setting: TUasSetting;
  Device: TUasDeviceFacts;
  Decision: TUasDecision;
begin
  FindUasSetting(@BridgeConfiguration[0], Length(BridgeConfiguration), 0, UasSpeedSuper, Setting);
  Facts(Device, $152D, $0562, 50, UasSpeedSuper);
  DecideUasUse(Device, Setting, 0, Decision);
  Check(Decision.Use and (Decision.Flags = 0), 'an ordinary bridge is driven by uas, no quirks');
  { ASMedia: ASM1153 (bMaxPower 0) used, ASMT135x not. }
  Facts(Device, $174C, $55AA, 0, UasSpeedSuper);
  DecideUasUse(Device, Setting, 0, Decision);
  Check(Decision.Use, 'an ASM1153 (bMaxPower 0) is driven');
  Device.ProductName := 'ASMT1351 bridge';
  DecideUasUse(Device, Setting, 0, Decision);
  Check(not Decision.Use and ((Decision.Flags and UsFlagIgnoreUas) <> 0), 'an ASMT135x is not');
  Facts(Device, $174C, $5106, 36, UasSpeedHigh);
  DecideUasUse(Device, Setting, 0, Decision);
  Check(not Decision.Use, 'an ASM105x over USB 2 is taken for an ASM1051');
  Facts(Device, $174C, $5106, 36, UasSpeedSuper);
  Setting.Endpoints[1].Streams := 32;
  DecideUasUse(Device, Setting, 0, Decision);
  Check(not Decision.Use, 'one with 32 streams on its status pipe may be an ASM1051');
  Setting.Endpoints[1].Streams := 16;
  DecideUasUse(Device, Setting, 0, Decision);
  Check(Decision.Use and (Decision.Flags = UsFlagMaxSectors240), 'an ASM1053 gets MAX_SECTORS_240');
  { Seagate: NO_ATA_1X. }
  Facts(Device, $0BC2, $2322, 50, UasSpeedSuper);
  DecideUasUse(Device, Setting, 0, Decision);
  Check(Decision.Use and ((Decision.Flags and UsFlagNoAta1x) <> 0), 'Seagate''s get NO_ATA_1X');
  { HIKSEMI MD202. }
  Facts(Device, $0BDA, $9210, 50, UasSpeedSuper);
  Device.Manufacturer := 'HIKSEMI';
  Device.ProductName := 'MD202';
  DecideUasUse(Device, Setting, 0, Decision);
  Check(not Decision.Use, 'the HIKSEMI MD202 is left to usb-storage');
  Device.ProductName := 'MD2020';
  DecideUasUse(Device, Setting, 0, Decision);
  Check(Decision.Use, 'another RTL9210 is not');
  { Streams. }
  Facts(Device, $152D, $0562, 50, UasSpeedSuper);
  Device.ControllerCanDoStreams := False;
  DecideUasUse(Device, Setting, 0, Decision);
  Check(not Decision.Use, 'SuperSpeed on a controller without streams is left to usb-storage');
  Device.Speed := UasSpeedHigh;
  DecideUasUse(Device, Setting, 0, Decision);
  Check(Decision.Use, 'high speed needs no streams');
  { The table's flags and the option. }
  Facts(Device, $0781, $55E8, 50, UasSpeedSuper);
  DecideUasUse(Device, Setting, UasUnusualDeviceFlags($0781, $55E8, $0100), Decision);
  Check(not Decision.Use, 'unusual_uas.h''s SanDisk 55e8 is IGNORE_UAS');
  Facts(Device, $152D, $0562, 50, UasSpeedSuper);
  Device.QuirksOption := '152d:0562:u';
  DecideUasUse(Device, Setting, 0, Decision);
  Check(not Decision.Use, 'usb-storage.quirks=152d:0562:u leaves it to usb-storage');
end;

procedure TestTable;
var
  Vendor, Product, FirstRelease, LastRelease: Word;
begin
  CheckNumber(UasUnusualDeviceCount, 24, 'unusual_uas.h has 24 entries');
  GetUasUnusualDevice(0, Vendor, Product, FirstRelease, LastRelease);
  Check((Vendor = $054C) and (Product = $087D) and (FirstRelease = 0) and (LastRelease = $9999),
    'the first is Sony''s PSZ-HA');
  CheckNumber(Int64(UasUnusualDeviceFlags($054C, $087D, $0100)), Int64(UsFlagNoReportOpcodes), 'Sony: NO_REPORT_OPCODES');
  CheckNumber(Int64(UasUnusualDeviceFlags($059F, $105F, $0100)), Int64(UsFlagNoReportOpcodes or UsFlagNoSame),
    'LaCie 2Big Quadra: NO_REPORT_OPCODES and NO_SAME');
  CheckNumber(Int64(UasUnusualDeviceFlags($0984, $0301, $0128)), Int64(UsFlagIgnoreUas), 'Apricorn 0128: IGNORE_UAS');
  CheckNumber(Int64(UasUnusualDeviceFlags($0984, $0301, $0129)), 0, 'another Apricorn release is not listed');
  CheckNumber(Int64(UasUnusualDeviceFlags($13FD, $3940, $0309)), Int64(UsFlagNoAta1x or UsFlagIgnoreResidue),
    'Initio INIC-3069 up to 0309');
  CheckNumber(Int64(UasUnusualDeviceFlags($13FD, $3940, $0310)), 0, 'and not past it');
  CheckNumber(Int64(UasUnusualDeviceFlags($152D, $0567, $0100)), Int64(UsFlagBrokenFua or UsFlagNoReportOpcodes),
    'JMicron JMS567: BROKEN_FUA and NO_REPORT_OPCODES');
  CheckNumber(Int64(UasUnusualDeviceFlags($4971, $8024, $0100)), Int64(UsFlagAlwaysSync), 'SimpleTech 8024: ALWAYS_SYNC');
  CheckNumber(Int64(UasUnusualDeviceFlags($357D, $7788, $0100)), Int64(UsFlagNoReportOpcodes or UsFlagIgnoreUas),
    'JMS566 357d:7788');
  { usb_usual.h's values. }
  CheckNumber(Int64(UsFlagIgnoreUas), $00800000, 'US_FL_IGNORE_UAS');
  CheckNumber(Int64(UsFlagNoAta1x), $02000000, 'US_FL_NO_ATA_1X');
  CheckNumber(Int64(UsFlagSenseAfterSync), $80000000, 'US_FL_SENSE_AFTER_SYNC');
  { usb_stor_adjust_quirks. }
  CheckNumber(Int64(AdjustUsbStorageQuirks('0bda:9210:u', $0BDA, $9210, 0)), Int64(UsFlagIgnoreUas), 'u is IGNORE_UAS');
  CheckNumber(Int64(AdjustUsbStorageQuirks('1234:5678:u,0bda:9210:tf', $0BDA, $9210, 0)),
    Int64(UsFlagNoAta1x or UsFlagNoReportOpcodes), 'the second entry, t and f');
  CheckNumber(Int64(AdjustUsbStorageQuirks('0BDA:9210:Y', $0BDA, $9210, UsFlagIgnoreUas or UsFlagBulk32)),
    Int64(UsFlagAlwaysSync or UsFlagBulk32), 'letters replace the masked flags, others stay; case is ignored');
  CheckNumber(Int64(AdjustUsbStorageQuirks('0bda:9211:u', $0BDA, $9210, UsFlagNoSame)), Int64(UsFlagNoSame),
    'another device''s entry changes nothing');
  CheckNumber(Int64(AdjustUsbStorageQuirks('0bda:9210:', $0BDA, $9210, UsFlagNoSame)), 0,
    'an entry without letters clears the masked flags');
end;

procedure TestInformationUnits;
var
  Iu: array[0..UasCommandIuSize + 255] of Byte;
  Cdb: array[0..31] of Byte;
  Length: LongWord;
  Index: Integer;
  Sense: TUasSense;
  HostByte: Byte;
begin
  for Index := 0 to 31 do
    Cdb[Index] := Index + $10;
  Length := BuildUasCommandIu(@Iu[0], $0102, 0, @Cdb[0], 10);
  CheckNumber(Length, 32, 'a 10-byte CDB''s COMMAND IU is 32 bytes');
  CheckNumber(Iu[0], UasIuCommand, 'IU_ID_COMMAND');
  Check((Iu[2] = 1) and (Iu[3] = 2), 'the tag, big-endian');
  CheckNumber(Iu[4], UasSimpleTag, 'UAS_SIMPLE_TAG');
  CheckNumber(Iu[6], 0, 'no additional CDB length');
  Check((Iu[16] = $10) and (Iu[25] = $19) and (Iu[26] = 0), 'the CDB at 16, the rest zero');
  Length := BuildUasCommandIu(@Iu[0], 1, 0, @Cdb[0], 18);
  CheckNumber(Iu[6], 4, 'an 18-byte CDB: two more bytes, rounded up to four');
  CheckNumber(Length, 36, 'and the IU grows by four');
  PutScsiLun($0001, @Iu[0]);
  Check((Iu[0] = 0) and (Iu[1] = 1) and (Iu[2] = 0), 'int_to_scsilun(1)');
  PutScsiLun($40000102, @Iu[0]);
  Check((Iu[0] = 1) and (Iu[1] = 2) and (Iu[2] = $40) and (Iu[3] = 0), 'int_to_scsilun: two levels');

  { SENSE IU: 16 bytes of header, then the sense data. }
  FillChar(Iu, SizeOf(Iu), 0);
  Iu[0] := UasIuStatus;
  Iu[3] := 1;
  Iu[6] := 2;
  Iu[15] := 18;
  CheckNumber(UasIuTag(@Iu[0], 34), 1, 'its tag');
  ReadUasSense(@Iu[0], 34, Sense);
  Check((Sense.Status = 2) and (Sense.Length = 18) and not Sense.LengthDisagreed, 'check condition with 18 bytes');
  ReadUasSense(@Iu[0], 30, Sense);
  Check((Sense.Length = 14) and Sense.LengthDisagreed, 'the transfer shorter than the IU says: what came');
  ReadUasSense(@Iu[0], 16, Sense);
  CheckNumber(Sense.Length, 0, 'sixteen bytes carry no sense data');
  Iu[15] := 200;
  ReadUasSense(@Iu[0], 112, Sense);
  CheckNumber(Sense.Length, 96, 'never more than the sense buffer');
  CheckNumber(UasSenseIuSize, 112, 'sizeof(struct sense_iu)');

  { RESPONSE IU. }
  FillChar(Iu, SizeOf(Iu), 0);
  Iu[0] := UasIuResponse;
  Iu[7] := UasResponseTmfSucceeded;
  Check(EvaluateUasResponse(@Iu[0], 8, HostByte) and (HostByte = HostByteOk), 'TMF succeeded: DID_OK');
  Iu[7] := UasResponseIncorrectLun;
  Check(not EvaluateUasResponse(@Iu[0], 8, HostByte) and (HostByte = HostByteBadTarget),
    'incorrect LUN: DID_BAD_TARGET');
  Iu[7] := UasResponseTmfNotSupported;
  Check(not EvaluateUasResponse(@Iu[0], 8, HostByte) and (HostByte = HostByteBadTarget),
    'TMF not supported: DID_BAD_TARGET');
  Iu[7] := UasResponseInvalidInfoUnit;
  Check(not EvaluateUasResponse(@Iu[0], 8, HostByte) and (HostByte = HostByteError), 'anything else: DID_ERROR');

  FillInvalidCdbSense(@Iu[0]);
  Check((Iu[0] = $70) and (Iu[2] = 5) and (Iu[7] = $0A) and (Iu[12] = $24) and (Iu[13] = 0),
    'usb_stor_sense_invalidCDB');
end;

procedure TestDiskSettings;
var
  Settings: TUasDiskSettings;
begin
  CheckNumber(UasQueueDepth(UasSpeedHigh, 0), 32, 'high speed: 32 tags');
  CheckNumber(UasQueueDepth(UasSpeedSuper, 16), 16, 'SuperSpeed: the streams');
  UasDiskSettingsOf(0, 32, Settings);
  Check(Settings.ReadBeforeModeSense and (Settings.MaximumSectors = 0) and not Settings.SkipModePage3F,
    'no flags: read_before_ms only');
  CheckNumber(Settings.QueueDepth, 30, 'the queue depth is qdepth - 2');
  UasDiskSettingsOf(UsFlagMaxSectors64 or UsFlagMaxSectors240, 16, Settings);
  CheckNumber(Settings.MaximumSectors, 64, 'MAX_SECTORS_64 wins over 240');
  UasDiskSettingsOf(UsFlagAlwaysSync, 16, Settings);
  Check(Settings.SkipModePage3F and Settings.SkipModePage8 and Settings.WriteCacheDefaultOn,
    'ALWAYS_SYNC skips both mode pages and says the cache is on');
  UasDiskSettingsOf(UsFlagFixCapacity or UsFlagCapacityHeuristics or UsFlagNoReadCapacity16 or UsFlagNoWpDetect or
    UsFlagNoReportLuns or UsFlagNoSame or UsFlagBrokenFua or UsFlagNoReportOpcodes, 16, Settings);
  Check(Settings.FixCapacity and Settings.GuessCapacity and Settings.NoReadCapacity16 and Settings.SkipModePage3F and
    Settings.NoReportLuns and Settings.NoWriteSame and Settings.BrokenFua and Settings.NoReportOpcodes,
    'each flag''s setting');
end;

procedure TestUas;
begin
  TestStreamArithmetic;
  TestSetting;
  TestDecision;
  TestTable;
  TestInformationUnits;
  TestDiskSettings;
end;

end.
