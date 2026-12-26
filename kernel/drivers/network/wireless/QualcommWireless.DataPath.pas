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
  ath11k's data path set-up (Linux 7.3.7's dp.c, dp_rx.c, dp_tx.c,
  hal_tx.c, hal_rx.c and hw.c's reo_setup), pure: ath11k_dp_alloc (the
  WBM idle link ring and its link descriptor banks, the SW2WBM, TCL,
  REO and WBM rings, the TX completion rings, the DSCP-TID maps),
  ath11k_dp_pdev_reo_setup (the four REO destination rings),
  ath11k_dp_pdev_alloc (each pdev's RXDMA refill, MAC buffer, error
  destination and monitor rings, their buffers, the HTT SRNG set-up
  messages, the monitor descriptor banks) and the HTT RX ring
  selection message. Ring memory, buffers and HTT sends go through the
  platform, so the host test runs this against Linux's own functions
  compiled with the same allocator (qualcomm_dp_trace.py).
}
unit QualcommWireless.DataPath;

{$mode objfpc}
{$pointermath on}

interface

uses
  QualcommWireless.HardwareTables,
  QualcommWireless.HalDefinitions,
  QualcommWireless.Hal;

const
  Ath11kDpErrorInvalid = -22;
  Ath11kDpErrorNoMemory = -12;
  Ath11kDpErrorNoEntry = -2;
  { The pdevs a chip has (MAX_RADIOS). }
  Ath11kDpMaximumPdevs = MaxRadios;

type
  { struct dp_srng. }
  TAth11kDpRing = record
    Memory: PLongWord;
    Bus: QWord;
    Size: LongWord;
    RingId: LongWord;
    Cached: Boolean;
  end;
  PAth11kDpRing = ^TAth11kDpRing;

  { A buffer the chip owns, by its idr id. }
  TAth11kDpBuffer = record
    Data: PByte;
    Bus: QWord;
  end;
  PAth11kDpBuffer = ^TAth11kDpBuffer;

  { struct dp_rxdma_ring: the ring and its bufs_idr (ids 1 to
    bufs_max * 3). }
  TAth11kDpReceiveRing = record
    Ring: TAth11kDpRing;
    BufferMaximum: Integer;
    Buffers: PAth11kDpBuffer;
    BufferSlots: Integer;
  end;
  PAth11kDpReceiveRing = ^TAth11kDpReceiveRing;

  { struct dp_link_desc_bank. }
  TAth11kDpLinkBank = record
    Memory: PByte;
    Bus: QWord;
    Size: LongWord;
  end;
  PAth11kDpLinkBank = ^TAth11kDpLinkBank;

  { struct dp_tx_ring. }
  TAth11kDpTransmitRing = record
    DataRingId: Byte;
    DataRing: TAth11kDpRing;
    CompletionRing: TAth11kDpRing;
  end;

  { struct ath11k_pdev_dp with the monitor link banks of ath11k_mon_data. }
  TAth11kDpPdev = record
    MacId: LongWord;
    Refill: TAth11kDpReceiveRing;
    MacBuffer: array[0..MaxRxdmaPerPdev - 1] of TAth11kDpRing;
    ErrorDestination: array[0..MaxRxdmaPerPdev - 1] of TAth11kDpRing;
    MonitorDestination: TAth11kDpRing;
    MonitorDescriptor: TAth11kDpRing;
    MonitorBuffer: TAth11kDpReceiveRing;
    MonitorStatus: array[0..MaxRxdmaPerPdev - 1] of TAth11kDpReceiveRing;
    MonitorLinkBanks: array[0..DpLinkDescBanksMax - 1] of TAth11kDpLinkBank;
    MonitorLastBufferCookie: LongWord;
  end;
  PAth11kDpPdev = ^TAth11kDpPdev;

  TAth11kDpPlatform = record
    Context: Pointer;
    AllocateDma: function(Context: Pointer; Size: PtrUInt; out BusAddress: QWord): Pointer;
    FreeDma: procedure(Context: Pointer; Memory: Pointer; Size: PtrUInt; BusAddress: QWord);
    AllocateMemory: function(Context: Pointer; Size: PtrUInt): Pointer;
    FreeMemory: procedure(Context: Pointer; Memory: Pointer);
    { dev_alloc_skb(DP_RX_BUFFER_SIZE + DP_RX_BUFFER_ALIGN_SIZE) aligned
      and mapped: DP_RX_BUFFER_SIZE bytes at a 128-byte boundary. }
    AllocateReceiveBuffer: function(Context: Pointer; out BusAddress: QWord): PByte;
    FreeReceiveBuffer: procedure(Context: Pointer; Data: PByte; BusAddress: QWord);
    { ath11k_htc_send on the HTT endpoint. }
    HttSend: function(Context: Pointer; Data: PByte; Length: LongWord): Integer;
  end;

  { struct ath11k_dp, with what it reads of ath11k_hw_params. }
  TAth11kDataPath = record
    Platform: TAth11kDpPlatform;
    Hal: PAth11kHal;
    Parameters: PAth11kHardwareParameters;
    Operations: LongInt;
    RingMask: PAth11kHwRingMask;
    HalParameters: ^TAth11kHalParameters;
    TclToWbm: PAth11kTclToWbmMap;
    TransmitRingSize: LongWord;
    { ath11k_get_user_msi_vector(ab, "DP"): no MSI when VectorCount is 0. }
    MsiVectorCount: LongWord;
    MsiDataStart: LongWord;
    MsiAddress: QWord;
    RadioCount: Integer;
    LinkBanks: array[0..DpLinkDescBanksMax - 1] of TAth11kDpLinkBank;
    WbmIdleRing: TAth11kDpRing;
    WbmDescriptorRelease: TAth11kDpRing;
    TclCommand: TAth11kDpRing;
    TclStatus: TAth11kDpRing;
    ReoReinject: TAth11kDpRing;
    ReceiveRelease: TAth11kDpRing;
    ReoException: TAth11kDpRing;
    ReoCommand: TAth11kDpRing;
    ReoStatus: TAth11kDpRing;
    ReoDestination: array[0..DpReoDstRingMax - 1] of TAth11kDpRing;
    Transmit: array[0..DpTclNumRingMax - 1] of TAth11kDpTransmitRing;
    Allocated: Boolean;
    ReoReady: Boolean;
    Pdevs: array[0..Ath11kDpMaximumPdevs - 1] of TAth11kDpPdev;
    PdevsReady: Boolean;
  end;
  PAth11kDataPath = ^TAth11kDataPath;

{ What the data path reads of the chip's tables; before anything else. }
procedure Ath11kDpInitialize(var Dp: TAth11kDataPath; const Platform: TAth11kDpPlatform; Hal: PAth11kHal;
  Parameters: PAth11kHardwareParameters; const Tables: TAth11kParameterTables; MsiVectorCount, MsiDataStart: LongWord;
  MsiAddress: QWord);
{ ath11k_dp_srng_setup. }
function Ath11kDpRingSetup(var Dp: TAth11kDataPath; var Ring: TAth11kDpRing; RingType: LongWord;
  RingNumber, MacId, EntryCount: Integer): Integer;
procedure Ath11kDpRingCleanup(var Dp: TAth11kDataPath; var Ring: TAth11kDpRing);
{ ath11k_dp_alloc. }
function Ath11kDpAllocate(var Dp: TAth11kDataPath): Integer;
{ ath11k_dp_free. }
procedure Ath11kDpFree(var Dp: TAth11kDataPath);
{ ath11k_dp_pdev_reo_setup and _cleanup. }
function Ath11kDpPdevReoSetup(var Dp: TAth11kDataPath): Integer;
procedure Ath11kDpPdevReoCleanup(var Dp: TAth11kDataPath);
{ ath11k_dp_pdev_pre_alloc and ath11k_dp_pdev_alloc for RadioCount pdevs. }
function Ath11kDpPdevAllocate(var Dp: TAth11kDataPath; RadioCount: Integer): Integer;
{ ath11k_dp_pdev_free. }
procedure Ath11kDpPdevFree(var Dp: TAth11kDataPath);
{ ath11k_dp_rxbufs_replenish: the buffers posted. }
function Ath11kDpReplenish(var Dp: TAth11kDataPath; MacId: LongWord; var Ring: TAth11kDpReceiveRing;
  Requested: Integer; Manager: LongWord): Integer;
{ ath11k_dp_tx_htt_srng_setup. }
function Ath11kDpHttSrngSetup(var Dp: TAth11kDataPath; RingId: LongWord; MacId: Integer; RingType: LongWord): Integer;
{ ath11k_dp_tx_htt_rx_filter_setup. }
function Ath11kDpHttRxFilterSetup(var Dp: TAth11kDataPath; RingId: LongWord; MacId: Integer; RingType: LongWord;
  BufferSize: Integer; const Filter: THttRxRingTlvFilter): Integer;
{ ath11k_dp_tx_get_ring_id_type. }
function Ath11kDpHttRingIdType(var Dp: TAth11kDataPath; MacId: Integer; RingId, RingType: LongWord;
  out HttRingType, HttRingId: LongWord): Integer;
{ ath11k_hal_rx_buf_addr_info_set. }
procedure Ath11kHalReceiveBufferAddressSet(Descriptor: PLongWord; BusAddress: QWord; Cookie, Manager: LongWord);
{ ath11k_hal_tx_set_dscp_tid_map. }
procedure Ath11kHalTransmitDscpTidMap(var Hal: TAth11kHal; Id: Integer);
{ hw_ops->reo_setup by the chip's operations (Ath11kOperations*). }
procedure Ath11kHardwareReoSetup(var Hal: TAth11kHal; Operations: LongInt);
{ The pdev of MAC id MacId, nil if none. }
function Ath11kDpPdevOfMac(var Dp: TAth11kDataPath; MacId: LongWord): PAth11kDpPdev;

implementation

uses
  Runtime.Memory;

const
  { dp.h's DP_SW2HW_MACID. }
  DpSoftwareToHardwareMacOffset = 1;
  { hal_tx.c's DSCP_TID_MAP_TBL_ENTRY_SIZE and dscp_tid_map. }
  DscpTidMapEntries = 64;

function DscpTid(Index: Integer): LongWord; inline;
begin
  Result := LongWord(Index) shr 3;
end;

{ fls: the highest bit set, counted from 1; 0 for 0. }
function HighestBit(Value: LongWord): Integer;
begin
  Result := 0;
  while Value <> 0 do
  begin
    Inc(Result);
    Value := Value shr 1;
  end;
end;

procedure Ath11kDpInitialize(var Dp: TAth11kDataPath; const Platform: TAth11kDpPlatform; Hal: PAth11kHal;
  Parameters: PAth11kHardwareParameters; const Tables: TAth11kParameterTables; MsiVectorCount, MsiDataStart: LongWord;
  MsiAddress: QWord);
begin
  ZeroMemory(@Dp, SizeOf(Dp));
  Dp.Platform := Platform;
  Dp.Hal := Hal;
  Dp.Parameters := Parameters;
  Dp.Operations := Tables.Operations;
  Dp.RingMask := PAth11kHwRingMask(Ath11kRingMaskTables[Tables.RingMaskTable]);
  Dp.HalParameters := @Ath11kHalParameterTables[Tables.HalParametersTable];
  Dp.TclToWbm := Ath11kTclToWbmMapTables[Dp.HalParameters^.MapTable];
  Dp.TransmitRingSize := Tables.TransmitRingSize;
  Dp.MsiVectorCount := MsiVectorCount;
  Dp.MsiDataStart := MsiDataStart;
  Dp.MsiAddress := MsiAddress;
end;

function Ath11kDpPdevOfMac(var Dp: TAth11kDataPath; MacId: LongWord): PAth11kDpPdev;
begin
  if MacId >= LongWord(Dp.RadioCount) then
    Exit(nil);
  Result := @Dp.Pdevs[MacId];
end;

{ --- Rings --------------------------------------------------------------------- }

{ ath11k_dp_srng_find_ring_in_mask. }
function FindRingInMask(RingNumber: Integer; GroupMask: PByte): Integer;
var
  Group: Integer;
  Mask: Byte;
begin
  Mask := Byte(1 shl RingNumber);
  for Group := 0 to Ath11kExtIrqGrpNumMax - 1 do
    if (Mask and GroupMask[Group]) <> 0 then
      Exit(Group);
  Result := Ath11kDpErrorNoEntry;
end;

{ ath11k_dp_srng_calculate_msi_group. }
function CalculateMsiGroup(var Dp: TAth11kDataPath; RingType: LongWord; RingNumber: Integer): Integer;
var
  GroupMask: PByte;
begin
  case RingType of
    HalWbm2swRelease:
      if RingNumber = DpRxReleaseRingNum then
      begin
        GroupMask := @Dp.RingMask^.RxWbmRel[0];
        RingNumber := 0;
      end
      else
        GroupMask := @Dp.RingMask^.Tx[0];
    HalReoException:
      GroupMask := @Dp.RingMask^.RxErr[0];
    HalReoDst:
      GroupMask := @Dp.RingMask^.Rx[0];
    HalReoStatus:
      GroupMask := @Dp.RingMask^.ReoStatus[0];
    HalRxdmaMonitorStatus, HalRxdmaMonitorDst:
      GroupMask := @Dp.RingMask^.RxMonStatus[0];
    HalRxdmaDst:
      GroupMask := @Dp.RingMask^.Rxdma2host[0];
    HalRxdmaBuf:
      GroupMask := @Dp.RingMask^.Host2rxdma[0];
  else
    Exit(Ath11kDpErrorNoEntry);
  end;
  Result := FindRingInMask(RingNumber, GroupMask);
end;

{ ath11k_dp_srng_msi_setup. }
procedure MsiSetup(var Dp: TAth11kDataPath; var Parameters: TAth11kSrngParameters; RingType: LongWord;
  RingNumber: Integer);
var
  Group: Integer;
begin
  if Dp.MsiVectorCount = 0 then
    Exit;
  Group := CalculateMsiGroup(Dp, RingType, RingNumber);
  if Group < 0 then
  begin
    Parameters.MsiAddress := 0;
    Parameters.MsiData := 0;
    Exit;
  end;
  Parameters.MsiAddress := Dp.MsiAddress;
  Parameters.MsiData := LongWord(Group) mod Dp.MsiVectorCount + Dp.MsiDataStart;
  Parameters.Flags := Parameters.Flags or HalSrngFlagsMsiIntr;
end;

function Ath11kDpRingSetup(var Dp: TAth11kDataPath; var Ring: TAth11kDpRing; RingType: LongWord;
  RingNumber, MacId, EntryCount: Integer): Integer;
var
  Parameters: TAth11kSrngParameters;
  EntrySize, MaximumEntries: Integer;
  Cached: Boolean;
begin
  ZeroMemory(@Parameters, SizeOf(Parameters));
  EntrySize := Ath11kHalEntrySize(Dp.Hal^, RingType);
  MaximumEntries := Ath11kHalMaximumEntries(Dp.Hal^, RingType);
  if (MaximumEntries < 0) or (EntrySize < 0) then
    Exit(Ath11kDpErrorInvalid);
  if EntryCount > MaximumEntries then
    EntryCount := MaximumEntries;
  Ring.Size := LongWord(EntryCount * EntrySize + HalRingBaseAlign - 1);
  Cached := Dp.Parameters^.AllocateCacheableMemory and ((RingType = HalReoDst) or (RingType = HalWbm2swRelease));
  { dma_alloc_noncoherent or dma_alloc_coherent: both coherent here. }
  Ring.Memory := Dp.Platform.AllocateDma(Dp.Platform.Context, Ring.Size, Ring.Bus);
  if Ring.Memory = nil then
    Exit(Ath11kDpErrorNoMemory);
  { PTR_ALIGN to HAL_RING_BASE_ALIGN: the platform's memory is aligned
    already. }
  Parameters.RingBase := Ring.Memory;
  Parameters.RingBaseBus := Ring.Bus;
  Parameters.EntryCount := LongWord(EntryCount);
  MsiSetup(Dp, Parameters, RingType, RingNumber + MacId);
  case RingType of
    HalReoDst:
      begin
        Parameters.InterruptBatchThreshold := HalSrngIntBatchThresholdRx;
        Parameters.InterruptTimerThreshold := HalSrngIntTimerThresholdRx;
      end;
    HalRxdmaBuf, HalRxdmaMonitorBuf, HalRxdmaMonitorStatus:
      begin
        Parameters.LowThreshold := LongWord(EntryCount) shr 3;
        Parameters.Flags := Parameters.Flags or HalSrngFlagsLowThreshIntrEn;
        Parameters.InterruptBatchThreshold := 0;
        Parameters.InterruptTimerThreshold := HalSrngIntTimerThresholdRx;
      end;
    HalWbm2swRelease, HalReoException, HalReoReinject, HalReoCmd, HalReoStatus, HalTclData, HalTclCmd,
    HalTclStatus, HalWbmIdleLink, HalSw2wbmRelease, HalRxdmaDst, HalRxdmaMonitorDst, HalRxdmaMonitorDesc:
      if (RingType = HalWbm2swRelease) and (RingNumber < 3) then
      begin
        Parameters.InterruptBatchThreshold := HalSrngIntBatchThresholdTx;
        Parameters.InterruptTimerThreshold := HalSrngIntTimerThresholdTx;
      end
      else
      begin
        Parameters.InterruptBatchThreshold := HalSrngIntBatchThresholdOther;
        Parameters.InterruptTimerThreshold := HalSrngIntTimerThresholdOther;
      end;
    HalRxdmaDirBuf:
      ;
  else
    begin
      Ath11kDpRingCleanup(Dp, Ring);
      Exit(Ath11kDpErrorInvalid);
    end;
  end;
  if Cached then
  begin
    Parameters.Flags := Parameters.Flags or HalSrngFlagsCached;
    Ring.Cached := True;
  end;
  Result := Ath11kHalSrngSetup(Dp.Hal^, RingType, RingNumber, MacId, Parameters);
  if Result < 0 then
  begin
    Ath11kDpRingCleanup(Dp, Ring);
    Exit;
  end;
  Ring.RingId := LongWord(Result);
  Result := 0;
end;

procedure Ath11kDpRingCleanup(var Dp: TAth11kDataPath; var Ring: TAth11kDpRing);
begin
  if Ring.Memory = nil then
    Exit;
  Dp.Platform.FreeDma(Dp.Platform.Context, Ring.Memory, Ring.Size, Ring.Bus);
  Ring.Memory := nil;
end;

{ --- HAL helpers --------------------------------------------------------------- }

procedure Ath11kHalReceiveBufferAddressSet(Descriptor: PLongWord; BusAddress: QWord; Cookie, Manager: LongWord);
begin
  { struct ath11k_buffer_addr. }
  Descriptor[0] := FieldPrepare(BufferAddrInfo0Addr, BusAddress and HalAddrLsbRegMask);
  Descriptor[1] := FieldPrepare(BufferAddrInfo1Addr, BusAddress shr HalAddrMsbRegShift) or
    FieldPrepare(BufferAddrInfo1RetBufMgr, Manager) or FieldPrepare(BufferAddrInfo1SwCookie, Cookie);
end;

procedure Ath11kHalTransmitDscpTidMap(var Hal: TAth11kHal; Id: Integer);
var
  Control, Address, Value: LongWord;
  Map: array[0..HalDscpTidTblSize - 1] of Byte;
  Index, Count, Field: Integer;
  Platform: ^TAth11kHalPlatform;
begin
  Platform := @Hal.Platform;
  Control := Platform^.ReadRegister(Platform^.Context, HalSeqWcssUmacTclReg + HalTcl1RingCmnCtrlReg);
  Control := Control or HalTcl1RingCmnCtrlDscpTidMapProgEn;
  Platform^.WriteRegister(Platform^.Context, HalSeqWcssUmacTclReg + HalTcl1RingCmnCtrlReg, Control);
  Address := HalSeqWcssUmacTclReg + HalTcl1RingDscpTidMap + LongWord(4 * Id * (HalDscpTidTblSize div 4));
  Count := 0;
  Index := 0;
  while Index < DscpTidMapEntries do
  begin
    { HAL_TCL1_RING_FIELD_DSCP_TID_MAP0 to MAP7: three bits each. }
    Value := 0;
    for Field := 0 to 7 do
      Value := Value or (DscpTid(Index + Field) shl (Field * 3));
    Map[Count] := Byte(Value);
    Map[Count + 1] := Byte(Value shr 8);
    Map[Count + 2] := Byte(Value shr 16);
    Inc(Count, 3);
    Inc(Index, 8);
  end;
  Index := 0;
  while Index < HalDscpTidTblSize do
  begin
    Platform^.WriteRegister(Platform^.Context, Address, PLongWord(@Map[Index])^);
    Inc(Address, 4);
    Inc(Index, 4);
  end;
  Control := Platform^.ReadRegister(Platform^.Context, HalSeqWcssUmacTclReg + HalTcl1RingCmnCtrlReg);
  Control := Control and not LongWord(HalTcl1RingCmnCtrlDscpTidMapProgEn);
  Platform^.WriteRegister(Platform^.Context, HalSeqWcssUmacTclReg + HalTcl1RingCmnCtrlReg, Control);
end;

{ ath11k_hal_tx_init_data_ring. }
procedure TransmitInitializeDataRing(var Hal: TAth11kHal; const Srng: TAth11kSrng);
var
  Parameters: TAth11kSrngParameters;
  EntrySize: Integer;
  Entry: PByte;
  Index: LongWord;
begin
  EntrySize := Ath11kHalEntrySize(Hal, HalTclData);
  Ath11kHalSrngParameters(Srng, Parameters);
  Entry := PByte(Parameters.RingBase);
  if Parameters.EntryCount > 0 then
    for Index := 0 to Parameters.EntryCount - 1 do
    begin
      PLongWord(Entry)^ := FieldPrepare(HalTlvHdrTag, HalTclDataCmd) or
        FieldPrepare(HalTlvHdrLen, SizeOf(THalTclDataCmd));
      Inc(Entry, EntrySize);
    end;
end;

{ ath11k_hal_reo_init_cmd_ring: each entry's command number, from 1. }
procedure ReoInitializeCommandRing(var Hal: TAth11kHal; const Srng: TAth11kSrng);
var
  Parameters: TAth11kSrngParameters;
  EntrySize: Integer;
  Entry: PByte;
  Index: LongWord;
begin
  EntrySize := Ath11kHalEntrySize(Hal, HalReoCmd);
  Ath11kHalSrngParameters(Srng, Parameters);
  Entry := PByte(Parameters.RingBase);
  if Parameters.EntryCount > 0 then
    for Index := 0 to Parameters.EntryCount - 1 do
    begin
      { The TLV header, then struct hal_reo_cmd_hdr's info0. }
      PLongWord(Entry + SizeOf(THalTlvHdr))^ := FieldPrepare(HalReoCmdHdrInfo0CmdNumber, Index + 1);
      Inc(Entry, EntrySize);
    end;
end;

procedure Ath11kHardwareReoSetup(var Hal: TAth11kHal; Operations: LongInt);
var
  Platform: ^TAth11kHalPlatform;
  Base, Value, HashMap: LongWord;
  FourBits: Boolean;

  procedure Write(Offset, Data: LongWord);
  begin
    Platform^.WriteRegister(Platform^.Context, Base + Offset, Data);
  end;

  function Read(Offset: LongWord): LongWord;
  begin
    Result := Platform^.ReadRegister(Platform^.Context, Base + Offset);
  end;

begin
  Platform := @Hal.Platform;
  Base := HalSeqWcssUmacReoReg;
  FourBits := Operations in [Ath11kOperationsWcn6855, Ath11kOperationsWcn6750, Ath11kOperationsIpq5018];
  if FourBits then
    HashMap := HalHashRoutingRingSw1 or (HalHashRoutingRingSw2 shl 4) or (HalHashRoutingRingSw3 shl 8) or
      (HalHashRoutingRingSw4 shl 12) or (HalHashRoutingRingSw1 shl 16) or (HalHashRoutingRingSw2 shl 20) or
      (HalHashRoutingRingSw3 shl 24) or (HalHashRoutingRingSw4 shl 28)
  else
    HashMap := HalHashRoutingRingSw1 or (HalHashRoutingRingSw2 shl 3) or (HalHashRoutingRingSw3 shl 6) or
      (HalHashRoutingRingSw4 shl 9) or (HalHashRoutingRingSw1 shl 12) or (HalHashRoutingRingSw2 shl 15) or
      (HalHashRoutingRingSw3 shl 18) or (HalHashRoutingRingSw4 shl 21);
  Value := Read(HalReo1GenEnable);
  if Operations in [Ath11kOperationsWcn6855, Ath11kOperationsWcn6750] then
  begin
    { ath11k_hw_wcn6855_reo_setup. }
    Value := Value or FieldPrepare(HalReo1GenEnableAgingListEnable, 1) or
      FieldPrepare(HalReo1GenEnableAgingFlushEnable, 1);
    Write(HalReo1GenEnable, Value);
    Value := Read(Hal.Registers^.HalReo1MiscCtl);
    Value := Value and not LongWord(HalReo1MiscCtlFragmentDstRing);
    Value := Value or FieldPrepare(HalReo1MiscCtlFragmentDstRing, HalSrngRingIdReo2sw1);
    Write(Hal.Registers^.HalReo1MiscCtl, Value);
  end
  else
  begin
    { ath11k_hw_ipq8074_reo_setup and ath11k_hw_ipq5018_reo_setup. }
    Value := Value and not LongWord(HalReo1GenEnableFragDstRing);
    Value := Value or FieldPrepare(HalReo1GenEnableFragDstRing, HalSrngRingIdReo2sw1) or
      FieldPrepare(HalReo1GenEnableAgingListEnable, 1) or FieldPrepare(HalReo1GenEnableAgingFlushEnable, 1);
    Write(HalReo1GenEnable, Value);
  end;
  Write(Hal.Registers^.HalReo1AgingThreshIx0, HalDefaultReoTimeoutUsec);
  Write(Hal.Registers^.HalReo1AgingThreshIx1, HalDefaultReoTimeoutUsec);
  Write(Hal.Registers^.HalReo1AgingThreshIx2, HalDefaultReoTimeoutUsec);
  Write(Hal.Registers^.HalReo1AgingThreshIx3, HalDefaultReoTimeoutUsec);
  if Operations in [Ath11kOperationsWcn6855, Ath11kOperationsWcn6750] then
  begin
    Write(HalReo1DestRingCtrlIx2, HashMap);
    Write(HalReo1DestRingCtrlIx3, HashMap);
  end
  else if Operations = Ath11kOperationsIpq5018 then
  begin
    Write(HalReo1DestRingCtrlIx0, HashMap);
    Write(HalReo1DestRingCtrlIx1, HashMap);
    Write(HalReo1DestRingCtrlIx2, HashMap);
    Write(HalReo1DestRingCtrlIx3, HashMap);
  end
  else
  begin
    Write(HalReo1DestRingCtrlIx0, FieldPrepare(HalReoDestRingCtrlHashRingMap, HashMap));
    Write(HalReo1DestRingCtrlIx1, FieldPrepare(HalReoDestRingCtrlHashRingMap, HashMap));
    Write(HalReo1DestRingCtrlIx2, FieldPrepare(HalReoDestRingCtrlHashRingMap, HashMap));
    Write(HalReo1DestRingCtrlIx3, FieldPrepare(HalReoDestRingCtrlHashRingMap, HashMap));
  end;
end;

{ --- Link descriptors ---------------------------------------------------------- }

procedure LinkBanksFree(var Dp: TAth11kDataPath; Banks: PAth11kDpLinkBank);
var
  Index: Integer;
begin
  for Index := 0 to DpLinkDescBanksMax - 1 do
    if Banks[Index].Memory <> nil then
    begin
      Dp.Platform.FreeDma(Dp.Platform.Context, Banks[Index].Memory, Banks[Index].Size, Banks[Index].Bus);
      Banks[Index].Memory := nil;
    end;
end;

{ ath11k_dp_link_desc_bank_alloc. }
function LinkBanksAllocate(var Dp: TAth11kDataPath; Banks: PAth11kDpLinkBank; BankCount: LongWord;
  LastBankSize: LongWord): Integer;
var
  Index: LongWord;
  Size: LongWord;
begin
  Size := DpLinkDescAllocSizeThresh;
  if BankCount > 0 then
    for Index := 0 to BankCount - 1 do
    begin
      if (Index = BankCount - 1) and (LastBankSize <> 0) then
        Size := LastBankSize;
      Banks[Index].Memory := Dp.Platform.AllocateDma(Dp.Platform.Context, Size, Banks[Index].Bus);
      if Banks[Index].Memory = nil then
      begin
        LinkBanksFree(Dp, Banks);
        Exit(Ath11kDpErrorNoMemory);
      end;
      { PTR_ALIGN to HAL_LINK_DESC_ALIGN: page-aligned already. }
      Banks[Index].Size := Size;
    end;
  Result := 0;
end;

{ ath11k_dp_link_desc_setup. }
function LinkDescriptorSetup(var Dp: TAth11kDataPath; Banks: PAth11kDpLinkBank; RingType: LongWord;
  Srng: PAth11kSrng; LinkCount: LongWord): Integer;
var
  Total, BankCount, LastBankSize, EntrySize, Entries, Bus: LongWord;
  Index: LongWord;
  Descriptor: PLongWord;
begin
  Total := LinkCount * HalLinkDescSize + HalLinkDescAlign;
  if Total <= DpLinkDescAllocSizeThresh then
  begin
    BankCount := 1;
    LastBankSize := Total;
  end
  else
  begin
    BankCount := Total div (DpLinkDescAllocSizeThresh - HalLinkDescAlign);
    LastBankSize := Total mod (DpLinkDescAllocSizeThresh - HalLinkDescAlign);
    if LastBankSize <> 0 then
      Inc(BankCount);
  end;
  if BankCount > DpLinkDescBanksMax then
    Exit(Ath11kDpErrorInvalid);
  Result := LinkBanksAllocate(Dp, Banks, BankCount, LastBankSize);
  if Result <> 0 then
    Exit;
  EntrySize := LongWord(Ath11kHalEntrySize(Dp.Hal^, RingType));
  Total := EntrySize * LinkCount;
  { The scatter idle list (ath11k_dp_scatter_idle_link_desc_setup) is
    for more than DP_LINK_DESC_ALLOC_SIZE_THRESH of idle ring entries:
    no PCI chip's WBM idle ring is that large (32768 entries of 8
    bytes). }
  if (Total > DpLinkDescAllocSizeThresh) and (RingType <> HalRxdmaMonitorDesc) then
  begin
    LinkBanksFree(Dp, Banks);
    Exit(Ath11kDpErrorInvalid);
  end;
  Ath11kHalAccessBegin(Dp.Hal^, Srng^);
  for Index := 0 to BankCount - 1 do { unsigned-loop: BankCount is at least 1 here (1 or Total div the threshold, Total above it) }
  begin
    Entries := Banks[Index].Size div HalLinkDescSize;
    { Linux keeps the address in a u32: the coherent memory is below
      4 GiB. }
    Bus := LongWord(Banks[Index].Bus);
    while Entries > 0 do
    begin
      Descriptor := Ath11kHalSourceNextEntry(Srng^);
      if Descriptor = nil then
        Break;
      Ath11kHalSetLinkDescriptorAddress(PHalWbmLinkDesc(Descriptor), Index, Bus);
      Dec(Entries);
      Inc(Bus, HalLinkDescSize);
    end;
  end;
  Ath11kHalAccessEnd(Dp.Hal^, Srng^);
end;

{ ath11k_wbm_idle_ring_setup. }
function WbmIdleRingSetup(var Dp: TAth11kDataPath; out LinkCount: LongWord): Integer;
var
  MpduLinks, MpduQueues, TransmitMsduLinks, ReceiveMsduLinks: LongWord;
begin
  MpduLinks := (DpNumTidsMax * DpAvgMpdusPerTidMax) div HalNumMpdusPerLinkDesc;
  MpduQueues := MpduLinks div HalNumMpduLinksPerQueueDesc;
  TransmitMsduLinks := (DpNumTidsMax * DpAvgFlowsPerTid * DpAvgMsdusPerFlow) div HalNumTxMsdusPerLinkDesc;
  ReceiveMsduLinks := (DpNumTidsMax * DpAvgMpdusPerTidMax * DpAvgMsdusPerMpdu) div HalNumRxMsdusPerLinkDesc;
  LinkCount := MpduLinks + MpduQueues + TransmitMsduLinks + ReceiveMsduLinks;
  if (LinkCount and (LinkCount - 1)) <> 0 then
    LinkCount := LongWord(1) shl HighestBit(LinkCount);
  Result := Ath11kDpRingSetup(Dp, Dp.WbmIdleRing, HalWbmIdleLink, 0, 0, LinkCount);
end;

{ --- ath11k_dp_alloc ----------------------------------------------------------- }

procedure CommonCleanup(var Dp: TAth11kDataPath);
var
  Index: Integer;
begin
  Ath11kDpRingCleanup(Dp, Dp.WbmDescriptorRelease);
  Ath11kDpRingCleanup(Dp, Dp.TclCommand);
  Ath11kDpRingCleanup(Dp, Dp.TclStatus);
  for Index := 0 to Integer(Dp.HalParameters^.TransmitRingCount) - 1 do
  begin
    Ath11kDpRingCleanup(Dp, Dp.Transmit[Index].DataRing);
    Ath11kDpRingCleanup(Dp, Dp.Transmit[Index].CompletionRing);
  end;
  Ath11kDpRingCleanup(Dp, Dp.ReoReinject);
  Ath11kDpRingCleanup(Dp, Dp.ReceiveRelease);
  Ath11kDpRingCleanup(Dp, Dp.ReoException);
  Ath11kDpRingCleanup(Dp, Dp.ReoCommand);
  Ath11kDpRingCleanup(Dp, Dp.ReoStatus);
end;

{ ath11k_dp_srng_common_setup. The shadow timers of chips with shadow
  registers (ath11k_dp_shadow_init_timer) are the thread's: it writes
  the head pointers when it services the rings. }
function CommonSetup(var Dp: TAth11kDataPath): Integer;
var
  Index: Integer;
  Map: PAth11kTclToWbmMap;
begin
  Result := Ath11kDpRingSetup(Dp, Dp.WbmDescriptorRelease, HalSw2wbmRelease, 0, 0, DpWbmReleaseRingSize);
  if Result = 0 then
    Result := Ath11kDpRingSetup(Dp, Dp.TclCommand, HalTclCmd, 0, 0, DpTclCmdRingSize);
  if Result = 0 then
    Result := Ath11kDpRingSetup(Dp, Dp.TclStatus, HalTclStatus, 0, 0, DpTclStatusRingSize);
  Index := 0;
  while (Result = 0) and (Index < Integer(Dp.HalParameters^.TransmitRingCount)) do
  begin
    Map := @Dp.TclToWbm[Index];
    Result := Ath11kDpRingSetup(Dp, Dp.Transmit[Index].DataRing, HalTclData, Map^.TclRing, 0,
      Dp.TransmitRingSize);
    if Result = 0 then
      Result := Ath11kDpRingSetup(Dp, Dp.Transmit[Index].CompletionRing, HalWbm2swRelease, Map^.WbmRing, 0,
        DpTxCompRingSize);
    if Result = 0 then
      TransmitInitializeDataRing(Dp.Hal^, Dp.Hal^.Srngs[Dp.Transmit[Index].DataRing.RingId]);
    Inc(Index);
  end;
  if Result = 0 then
    Result := Ath11kDpRingSetup(Dp, Dp.ReoReinject, HalReoReinject, 0, 0, DpReoReinjectRingSize);
  if Result = 0 then
    Result := Ath11kDpRingSetup(Dp, Dp.ReceiveRelease, HalWbm2swRelease, DpRxReleaseRingNum, 0,
      DpRxReleaseRingSize);
  if Result = 0 then
    Result := Ath11kDpRingSetup(Dp, Dp.ReoException, HalReoException, 0, 0, DpReoExceptionRingSize);
  if Result = 0 then
    Result := Ath11kDpRingSetup(Dp, Dp.ReoCommand, HalReoCmd, 0, 0, DpReoCmdRingSize);
  if Result = 0 then
    ReoInitializeCommandRing(Dp.Hal^, Dp.Hal^.Srngs[Dp.ReoCommand.RingId]);
  if Result = 0 then
    Result := Ath11kDpRingSetup(Dp, Dp.ReoStatus, HalReoStatus, 0, 0, DpReoStatusRingSize);
  if Result <> 0 then
  begin
    CommonCleanup(Dp);
    Exit;
  end;
  Ath11kHardwareReoSetup(Dp.Hal^, Dp.Operations);
end;

function Ath11kDpAllocate(var Dp: TAth11kDataPath): Integer;
var
  LinkCount: LongWord;
  Index: Integer;
begin
  Result := WbmIdleRingSetup(Dp, LinkCount);
  if Result <> 0 then
    Exit;
  Result := LinkDescriptorSetup(Dp, @Dp.LinkBanks[0], HalWbmIdleLink, @Dp.Hal^.Srngs[Dp.WbmIdleRing.RingId],
    LinkCount);
  if Result <> 0 then
  begin
    Ath11kDpRingCleanup(Dp, Dp.WbmIdleRing);
    Exit;
  end;
  Result := CommonSetup(Dp);
  if Result <> 0 then
  begin
    LinkBanksFree(Dp, @Dp.LinkBanks[0]);
    Ath11kDpRingCleanup(Dp, Dp.WbmIdleRing);
    Exit;
  end;
  for Index := 0 to Integer(Dp.HalParameters^.TransmitRingCount) - 1 do
    Dp.Transmit[Index].DataRingId := Byte(Index);
  for Index := 0 to HalDscpTidMapTblNumEntriesMax - 1 do
    Ath11kHalTransmitDscpTidMap(Dp.Hal^, Index);
  Dp.Allocated := True;
end;

procedure Ath11kDpFree(var Dp: TAth11kDataPath);
begin
  if not Dp.Allocated then
    Exit;
  Dp.Allocated := False;
  LinkBanksFree(Dp, @Dp.LinkBanks[0]);
  Ath11kDpRingCleanup(Dp, Dp.WbmIdleRing);
  CommonCleanup(Dp);
end;

function Ath11kDpPdevReoSetup(var Dp: TAth11kDataPath): Integer;
var
  Index: Integer;
begin
  for Index := 0 to DpReoDstRingMax - 1 do
  begin
    Result := Ath11kDpRingSetup(Dp, Dp.ReoDestination[Index], HalReoDst, Index, 0, DpReoDstRingSize);
    if Result <> 0 then
    begin
      Ath11kDpPdevReoCleanup(Dp);
      Exit;
    end;
  end;
  Dp.ReoReady := True;
  Result := 0;
end;

procedure Ath11kDpPdevReoCleanup(var Dp: TAth11kDataPath);
var
  Index: Integer;
begin
  for Index := 0 to DpReoDstRingMax - 1 do
    Ath11kDpRingCleanup(Dp, Dp.ReoDestination[Index]);
  Dp.ReoReady := False;
end;

{ --- RX buffers ---------------------------------------------------------------- }

{ idr_alloc(&bufs_idr, skb, 1, bufs_max * 3 + 1): the lowest free id. }
function BufferIdAllocate(var Ring: TAth11kDpReceiveRing; Data: PByte; Bus: QWord): Integer;
var
  Index: Integer;
begin
  for Index := 1 to Ring.BufferSlots - 1 do
    if Ring.Buffers[Index].Data = nil then
    begin
      Ring.Buffers[Index].Data := Data;
      Ring.Buffers[Index].Bus := Bus;
      Exit(Index);
    end;
  Result := Ath11kDpErrorNoEntry;
end;

function Ath11kDpReplenish(var Dp: TAth11kDataPath; MacId: LongWord; var Ring: TAth11kDpReceiveRing;
  Requested: Integer; Manager: LongWord): Integer;
var
  Srng: PAth11kSrng;
  FreeCount, Remaining, BufferId: Integer;
  Data: PByte;
  Bus: QWord;
  Descriptor: PLongWord;
  Cookie: LongWord;
begin
  if Requested > Ring.BufferMaximum then
    Requested := Ring.BufferMaximum;
  Srng := @Dp.Hal^.Srngs[Ring.Ring.RingId];
  Ath11kHalAccessBegin(Dp.Hal^, Srng^);
  FreeCount := Ath11kHalSourceFree(Srng^, True);
  if (Requested = 0) and (FreeCount > (Ring.BufferMaximum * 3) div 4) then
    Requested := FreeCount;
  if FreeCount < Requested then
    Requested := FreeCount;
  Remaining := Requested;
  while Remaining > 0 do
  begin
    Data := Dp.Platform.AllocateReceiveBuffer(Dp.Platform.Context, Bus);
    if Data = nil then
      Break;
    BufferId := BufferIdAllocate(Ring, Data, Bus);
    if BufferId <= 0 then
    begin
      Dp.Platform.FreeReceiveBuffer(Dp.Platform.Context, Data, Bus);
      Break;
    end;
    Descriptor := Ath11kHalSourceNextEntry(Srng^);
    if Descriptor = nil then
    begin
      Ring.Buffers[BufferId].Data := nil;
      Dp.Platform.FreeReceiveBuffer(Dp.Platform.Context, Data, Bus);
      Break;
    end;
    Cookie := FieldPrepare(DpRxdmaBufCookiePdevId, MacId) or FieldPrepare(DpRxdmaBufCookieBufId, LongWord(BufferId));
    Dec(Remaining);
    Ath11kHalReceiveBufferAddressSet(Descriptor, Bus, Cookie, Manager);
  end;
  Ath11kHalAccessEnd(Dp.Hal^, Srng^);
  Result := Requested - Remaining;
end;

procedure ReceiveRingBuffersFree(var Dp: TAth11kDataPath; var Ring: TAth11kDpReceiveRing);
var
  Index: Integer;
begin
  if Ring.Buffers = nil then
    Exit;
  for Index := 1 to Ring.BufferSlots - 1 do
    if Ring.Buffers[Index].Data <> nil then
    begin
      Dp.Platform.FreeReceiveBuffer(Dp.Platform.Context, Ring.Buffers[Index].Data, Ring.Buffers[Index].Bus);
      Ring.Buffers[Index].Data := nil;
    end;
  Dp.Platform.FreeMemory(Dp.Platform.Context, Ring.Buffers);
  Ring.Buffers := nil;
  Ring.BufferSlots := 0;
end;

{ ath11k_dp_rxdma_ring_buf_setup. }
function ReceiveRingBufferSetup(var Dp: TAth11kDataPath; MacId: LongWord; var Ring: TAth11kDpReceiveRing;
  RingType: LongWord): Integer;
var
  Entries: Integer;
begin
  Entries := Integer(Ring.Ring.Size) div Ath11kHalEntrySize(Dp.Hal^, RingType);
  Ring.BufferMaximum := Entries;
  Ring.BufferSlots := Entries * 3 + 1;
  Ring.Buffers := Dp.Platform.AllocateMemory(Dp.Platform.Context, SizeOf(TAth11kDpBuffer) * Ring.BufferSlots);
  if Ring.Buffers = nil then
  begin
    Ring.BufferSlots := 0;
    Exit(Ath11kDpErrorNoMemory);
  end;
  ZeroMemory(Ring.Buffers, SizeOf(TAth11kDpBuffer) * Ring.BufferSlots);
  Ath11kDpReplenish(Dp, MacId, Ring, Entries, Dp.HalParameters^.ReceiveBufferManager);
  Result := 0;
end;

{ --- HTT ----------------------------------------------------------------------- }

function Ath11kDpHttRingIdType(var Dp: TAth11kDataPath; MacId: Integer; RingId, RingType: LongWord;
  out HttRingType, HttRingId: LongWord): Integer;
var
  Offset: LongWord;
begin
  Result := 0;
  HttRingType := 0;
  HttRingId := 0;
  case RingType of
    HalRxdmaBuf:
      begin
        Offset := LongWord(MacId) * HalSrngRingsPerLmac;
        if not Dp.Parameters^.RxMacBufferRing then
        begin
          if not ((RingId = HalSrngRingIdWmac1Sw2rxdma0Buf + Offset) or
            (RingId = HalSrngRingIdWmac1Sw2rxdma1Buf + Offset)) then
            Result := Ath11kDpErrorInvalid;
          HttRingId := HttRxdmaHostBufRing;
          HttRingType := HttSwToHwRing;
        end
        else if RingId = HalSrngRingIdWmac1Sw2rxdma0Buf then
        begin
          HttRingId := HttHost1ToFwRxbufRing;
          HttRingType := HttSwToSwRing;
        end
        else
        begin
          HttRingId := HttRxdmaHostBufRing;
          HttRingType := HttSwToHwRing;
        end;
      end;
    HalRxdmaDst:
      begin
        HttRingId := HttRxdmaNonMonitorDestRing;
        HttRingType := HttHwToSwRing;
      end;
    HalRxdmaMonitorBuf:
      begin
        HttRingId := HttRxdmaMonitorBufRing;
        HttRingType := HttSwToHwRing;
      end;
    HalRxdmaMonitorStatus:
      begin
        HttRingId := HttRxdmaMonitorStatusRing;
        HttRingType := HttSwToHwRing;
      end;
    HalRxdmaMonitorDst:
      begin
        HttRingId := HttRxdmaMonitorDestRing;
        HttRingType := HttHwToSwRing;
      end;
    HalRxdmaMonitorDesc:
      begin
        HttRingId := HttRxdmaMonitorDescRing;
        HttRingType := HttSwToHwRing;
      end;
  else
    Result := Ath11kDpErrorInvalid;
  end;
end;

function Ath11kDpHttSrngSetup(var Dp: TAth11kDataPath; RingId: LongWord; MacId: Integer; RingType: LongWord): Integer;
var
  Command: THttSrngSetupCmd;
  Srng: PAth11kSrng;
  Parameters: TAth11kSrngParameters;
  HeadBus, TailBus: QWord;
  HttRingType, HttRingId, EntrySize: LongWord;
begin
  Srng := @Dp.Hal^.Srngs[RingId];
  Ath11kHalSrngParameters(Srng^, Parameters);
  HeadBus := Ath11kHalHeadPointerBus(Dp.Hal^, Srng^);
  TailBus := Ath11kHalTailPointerBus(Dp.Hal^, Srng^);
  Result := Ath11kDpHttRingIdType(Dp, MacId, RingId, RingType, HttRingType, HttRingId);
  if Result <> 0 then
    Exit;
  ZeroMemory(@Command, SizeOf(Command));
  Command.Info0 := FieldPrepare(HttSrngSetupCmdInfo0MsgType, HttH2tMsgTypeSringSetup);
  if (HttRingType = HttSwToHwRing) or (HttRingType = HttHwToSwRing) then
    Command.Info0 := Command.Info0 or FieldPrepare(HttSrngSetupCmdInfo0PdevId,
      LongWord(MacId) + DpSoftwareToHardwareMacOffset)
  else
    Command.Info0 := Command.Info0 or FieldPrepare(HttSrngSetupCmdInfo0PdevId, LongWord(MacId));
  Command.Info0 := Command.Info0 or FieldPrepare(HttSrngSetupCmdInfo0RingType, HttRingType);
  Command.Info0 := Command.Info0 or FieldPrepare(HttSrngSetupCmdInfo0RingId, HttRingId);
  Command.RingBaseAddrLo := LongWord(Parameters.RingBaseBus and HalAddrLsbRegMask);
  Command.RingBaseAddrHi := LongWord(Parameters.RingBaseBus shr HalAddrMsbRegShift);
  if Ath11kHalEntrySize(Dp.Hal^, RingType) < 0 then
    Exit(Ath11kDpErrorInvalid);
  EntrySize := LongWord(Ath11kHalEntrySize(Dp.Hal^, RingType)) shr 2;
  Command.Info1 := FieldPrepare(HttSrngSetupCmdInfo1RingEntrySize, EntrySize);
  Command.Info1 := Command.Info1 or FieldPrepare(HttSrngSetupCmdInfo1RingSize, Parameters.EntryCount * EntrySize);
  Command.Info1 := Command.Info1 or FieldPrepare(HttSrngSetupCmdInfo1RingFlagsMsiSwap,
    Ord((Parameters.Flags and HalSrngFlagsMsiSwap) <> 0));
  Command.Info1 := Command.Info1 or FieldPrepare(HttSrngSetupCmdInfo1RingFlagsTlvSwap,
    Ord((Parameters.Flags and HalSrngFlagsDataTlvSwap) <> 0));
  Command.Info1 := Command.Info1 or FieldPrepare(HttSrngSetupCmdInfo1RingFlagsHostFwSwap,
    Ord((Parameters.Flags and HalSrngFlagsRingPtrSwap) <> 0));
  if HttRingType = HttSwToHwRing then
    Command.Info1 := Command.Info1 or HttSrngSetupCmdInfo1RingLoopCntDis;
  Command.RingHeadOff32RemoteAddrLo := LongWord(HeadBus and HalAddrLsbRegMask);
  Command.RingHeadOff32RemoteAddrHi := LongWord(HeadBus shr HalAddrMsbRegShift);
  Command.RingTailOff32RemoteAddrLo := LongWord(TailBus and HalAddrLsbRegMask);
  Command.RingTailOff32RemoteAddrHi := LongWord(TailBus shr HalAddrMsbRegShift);
  Command.RingMsiAddrLo := LongWord(Parameters.MsiAddress);
  Command.RingMsiAddrHi := LongWord(Parameters.MsiAddress shr 32);
  Command.MsiData := Parameters.MsiData;
  Command.IntrInfo := FieldPrepare(HttSrngSetupCmdIntrInfoBatchCounterThresh,
    Parameters.InterruptBatchThreshold * EntrySize);
  Command.IntrInfo := Command.IntrInfo or FieldPrepare(HttSrngSetupCmdIntrInfoIntrTimerThresh,
    Parameters.InterruptTimerThreshold shr 3);
  Command.Info2 := 0;
  if (Parameters.Flags and HalSrngFlagsLowThreshIntrEn) <> 0 then
    Command.Info2 := FieldPrepare(HttSrngSetupCmdInfo2IntrLowThresh, Parameters.LowThreshold);
  Result := Dp.Platform.HttSend(Dp.Platform.Context, @Command, SizeOf(Command));
end;

function Ath11kDpHttRxFilterSetup(var Dp: TAth11kDataPath; RingId: LongWord; MacId: Integer; RingType: LongWord;
  BufferSize: Integer; const Filter: THttRxRingTlvFilter): Integer;
var
  Command: THttRxRingSelectionCfgCmd;
  Parameters: TAth11kSrngParameters;
  HttRingType, HttRingId: LongWord;
begin
  Ath11kHalSrngParameters(Dp.Hal^.Srngs[RingId], Parameters);
  Result := Ath11kDpHttRingIdType(Dp, MacId, RingId, RingType, HttRingType, HttRingId);
  if Result <> 0 then
    Exit;
  ZeroMemory(@Command, SizeOf(Command));
  Command.Info0 := FieldPrepare(HttRxRingSelectionCfgCmdInfo0MsgType, HttH2tMsgTypeRxRingSelectionCfg);
  if (HttRingType = HttSwToHwRing) or (HttRingType = HttHwToSwRing) then
    Command.Info0 := Command.Info0 or FieldPrepare(HttRxRingSelectionCfgCmdInfo0PdevId,
      LongWord(MacId) + DpSoftwareToHardwareMacOffset)
  else
    Command.Info0 := Command.Info0 or FieldPrepare(HttRxRingSelectionCfgCmdInfo0PdevId, LongWord(MacId));
  Command.Info0 := Command.Info0 or FieldPrepare(HttRxRingSelectionCfgCmdInfo0RingId, HttRingId);
  Command.Info0 := Command.Info0 or FieldPrepare(HttRxRingSelectionCfgCmdInfo0Ss,
    Ord((Parameters.Flags and HalSrngFlagsMsiSwap) <> 0));
  Command.Info0 := Command.Info0 or FieldPrepare(HttRxRingSelectionCfgCmdInfo0Ps,
    Ord((Parameters.Flags and HalSrngFlagsDataTlvSwap) <> 0));
  Command.Info1 := FieldPrepare(HttRxRingSelectionCfgCmdInfo1BufSize, LongWord(BufferSize));
  Command.PktTypeEnFlags0 := Filter.PktFilterFlags0;
  Command.PktTypeEnFlags1 := Filter.PktFilterFlags1;
  Command.PktTypeEnFlags2 := Filter.PktFilterFlags2;
  Command.PktTypeEnFlags3 := Filter.PktFilterFlags3;
  Command.RxFilterTlv := Filter.RxFilter;
  Result := Dp.Platform.HttSend(Dp.Platform.Context, @Command, SizeOf(Command));
end;

{ --- ath11k_dp_pdev_alloc ------------------------------------------------------ }

procedure PdevRingsFree(var Dp: TAth11kDataPath; var Pdev: TAth11kDpPdev);
var
  Index: Integer;
begin
  ReceiveRingBuffersFree(Dp, Pdev.Refill);
  Ath11kDpRingCleanup(Dp, Pdev.Refill.Ring);
  for Index := 0 to MaxRxdmaPerPdev - 1 do
  begin
    Ath11kDpRingCleanup(Dp, Pdev.MacBuffer[Index]);
    Ath11kDpRingCleanup(Dp, Pdev.ErrorDestination[Index]);
    ReceiveRingBuffersFree(Dp, Pdev.MonitorStatus[Index]);
    Ath11kDpRingCleanup(Dp, Pdev.MonitorStatus[Index].Ring);
  end;
  ReceiveRingBuffersFree(Dp, Pdev.MonitorBuffer);
  Ath11kDpRingCleanup(Dp, Pdev.MonitorBuffer.Ring);
  Ath11kDpRingCleanup(Dp, Pdev.MonitorDestination);
  Ath11kDpRingCleanup(Dp, Pdev.MonitorDescriptor);
  LinkBanksFree(Dp, @Pdev.MonitorLinkBanks[0]);
end;

{ ath11k_dp_rx_pdev_srng_alloc. }
function PdevSrngAllocate(var Dp: TAth11kDataPath; var Pdev: TAth11kDpPdev): Integer;
var
  Index: Integer;
  Parameters: PAth11kHardwareParameters;
  MacId: Integer;
begin
  Parameters := Dp.Parameters;
  MacId := Integer(Pdev.MacId);
  Result := Ath11kDpRingSetup(Dp, Pdev.Refill.Ring, HalRxdmaBuf, 0, MacId, DpRxdmaBufRingSize);
  if Result <> 0 then
    Exit;
  if Parameters^.RxMacBufferRing then
    for Index := 0 to Integer(Parameters^.RxdmaPerPdev) - 1 do
    begin
      Result := Ath11kDpRingSetup(Dp, Pdev.MacBuffer[Index], HalRxdmaBuf, 1, MacId + Index, 1024);
      if Result <> 0 then
        Exit;
    end;
  for Index := 0 to Integer(Parameters^.RxdmaPerPdev) - 1 do
  begin
    Result := Ath11kDpRingSetup(Dp, Pdev.ErrorDestination[Index], HalRxdmaDst, 0, MacId + Index,
      DpRxdmaErrDstRingSize);
    if Result <> 0 then
      Exit;
  end;
  for Index := 0 to Integer(Parameters^.RxdmaPerPdev) - 1 do
  begin
    Result := Ath11kDpRingSetup(Dp, Pdev.MonitorStatus[Index].Ring, HalRxdmaMonitorStatus, 0, MacId + Index,
      DpRxdmaMonStatusRingSize);
    if Result <> 0 then
      Exit;
  end;
  { Without rxdma1 (QCA6390, WCN6855) the monitor status ring is reaped
    on a timer (mon_reap_timer): the thread's service does it. }
  if not Parameters^.Rxdma1Enable then
    Exit(0);
  Result := Ath11kDpRingSetup(Dp, Pdev.MonitorBuffer.Ring, HalRxdmaMonitorBuf, 0, MacId,
    DpRxdmaMonitorBufRingSize);
  if Result = 0 then
    Result := Ath11kDpRingSetup(Dp, Pdev.MonitorDestination, HalRxdmaMonitorDst, 0, MacId,
      DpRxdmaMonitorDstRingSize);
  if Result = 0 then
    Result := Ath11kDpRingSetup(Dp, Pdev.MonitorDescriptor, HalRxdmaMonitorDesc, 0, MacId,
      DpRxdmaMonitorDescRingSize);
end;

{ ath11k_dp_rxdma_pdev_buf_setup. }
function PdevBufferSetup(var Dp: TAth11kDataPath; var Pdev: TAth11kDpPdev): Integer;
var
  Index: Integer;
begin
  Result := ReceiveRingBufferSetup(Dp, Pdev.MacId, Pdev.Refill, HalRxdmaBuf);
  if (Result = 0) and Dp.Parameters^.Rxdma1Enable then
    Result := ReceiveRingBufferSetup(Dp, Pdev.MacId, Pdev.MonitorBuffer, HalRxdmaMonitorBuf);
  Index := 0;
  while (Result = 0) and (Index < Integer(Dp.Parameters^.RxdmaPerPdev)) do
  begin
    Result := ReceiveRingBufferSetup(Dp, Pdev.MacId, Pdev.MonitorStatus[Index], HalRxdmaMonitorStatus);
    Inc(Index);
  end;
end;

{ ath11k_dp_rx_pdev_alloc. }
function ReceivePdevAllocate(var Dp: TAth11kDataPath; MacId: Integer): Integer;
var
  Pdev: PAth11kDpPdev;
  Index: Integer;
  Parameters: PAth11kHardwareParameters;
begin
  Pdev := @Dp.Pdevs[MacId];
  Parameters := Dp.Parameters;
  Result := PdevSrngAllocate(Dp, Pdev^);
  if Result <> 0 then
    Exit;
  Result := PdevBufferSetup(Dp, Pdev^);
  if Result <> 0 then
    Exit;
  Result := Ath11kDpHttSrngSetup(Dp, Pdev^.Refill.Ring.RingId, MacId, HalRxdmaBuf);
  if Result <> 0 then
    Exit;
  if Parameters^.RxMacBufferRing then
    for Index := 0 to Integer(Parameters^.RxdmaPerPdev) - 1 do
    begin
      Result := Ath11kDpHttSrngSetup(Dp, Pdev^.MacBuffer[Index].RingId, MacId + Index, HalRxdmaBuf);
      if Result <> 0 then
        Exit;
    end;
  for Index := 0 to Integer(Parameters^.RxdmaPerPdev) - 1 do
  begin
    Result := Ath11kDpHttSrngSetup(Dp, Pdev^.ErrorDestination[Index].RingId, MacId + Index, HalRxdmaDst);
    if Result <> 0 then
      Exit;
  end;
  if Parameters^.Rxdma1Enable then
  begin
    Result := Ath11kDpHttSrngSetup(Dp, Pdev^.MonitorBuffer.Ring.RingId, MacId, HalRxdmaMonitorBuf);
    if Result = 0 then
      Result := Ath11kDpHttSrngSetup(Dp, Pdev^.MonitorDestination.RingId, MacId, HalRxdmaMonitorDst);
    if Result = 0 then
      Result := Ath11kDpHttSrngSetup(Dp, Pdev^.MonitorDescriptor.RingId, MacId, HalRxdmaMonitorDesc);
    if Result <> 0 then
      Exit;
  end;
  for Index := 0 to Integer(Parameters^.RxdmaPerPdev) - 1 do
  begin
    Result := Ath11kDpHttSrngSetup(Dp, Pdev^.MonitorStatus[Index].Ring.RingId, MacId + Index,
      HalRxdmaMonitorStatus);
    if Result <> 0 then
      Exit;
  end;
end;

{ ath11k_dp_rx_pdev_mon_attach (ath11k_dp_rx_pdev_mon_status_attach
  only resets the PPDU state). }
function MonitorAttach(var Dp: TAth11kDataPath; var Pdev: TAth11kDpPdev): Integer;
var
  LinkCount: LongWord;
begin
  if not Dp.Parameters^.Rxdma1Enable then
    Exit(0);
  LinkCount := Pdev.MonitorDescriptor.Size div LongWord(Ath11kHalEntrySize(Dp.Hal^, HalRxdmaMonitorDesc));
  Result := LinkDescriptorSetup(Dp, @Pdev.MonitorLinkBanks[0], HalRxdmaMonitorDesc,
    @Dp.Hal^.Srngs[Pdev.MonitorDescriptor.RingId], LinkCount);
  if Result <> 0 then
    Exit;
  Pdev.MonitorLastBufferCookie := DpRxDescCookieMax + 1;
end;

function Ath11kDpPdevAllocate(var Dp: TAth11kDataPath; RadioCount: Integer): Integer;
var
  Index: Integer;
begin
  if (RadioCount < 0) or (RadioCount > Ath11kDpMaximumPdevs) then
    Exit(Ath11kDpErrorInvalid);
  Dp.RadioCount := RadioCount;
  for Index := 0 to RadioCount - 1 do
    Dp.Pdevs[Index].MacId := LongWord(Index);
  Result := 0;
  for Index := 0 to RadioCount - 1 do
  begin
    Result := ReceivePdevAllocate(Dp, Index);
    if Result = 0 then
      Result := MonitorAttach(Dp, Dp.Pdevs[Index]);
    if Result <> 0 then
      Break;
  end;
  if Result <> 0 then
  begin
    for Index := 0 to RadioCount - 1 do
      PdevRingsFree(Dp, Dp.Pdevs[Index]);
    Exit;
  end;
  Dp.PdevsReady := True;
end;

procedure Ath11kDpPdevFree(var Dp: TAth11kDataPath);
var
  Index: Integer;
begin
  for Index := 0 to Dp.RadioCount - 1 do
    PdevRingsFree(Dp, Dp.Pdevs[Index]);
  Dp.PdevsReady := False;
end;

end.
