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

  Translated from Linux 7.3.7's drivers/net/wireless/ath/ath11k/hal.c,
  licensed BSD-3-Clause-Clear:

  Copyright (c) 2018-2019 The Linux Foundation. All rights reserved.
  Copyright (c) Qualcomm Technologies, Inc. and/or its subsidiaries.
}

{
  ath11k's HAL (hal.c): the SRNG rings the host shares with the chip.
  The ring configuration is QualcommWireless.HalDefinitions' table, which
  is what Linux's ath11k_hal_srng_create_config makes for the chip's
  register table; this unit sets rings up (the register writes of
  ath11k_hal_srng_src_hw_init and _dst_hw_init), keeps the producer and
  consumer pointers (access_begin and _end, get_next_entry, reap), the
  shadow registers of the chips with supports_shadow_regs, and the copy
  engine descriptors.

  Linux holds a spinlock per ring; here one thread owns every ring
  (the driver's), so there is none. Pure: the BAR and DMA memory come
  from the platform record.
}
unit QualcommWireless.Hal;

{$mode objfpc}
{$pointermath on}

interface

uses
  QualcommWireless.HalDefinitions;

const
  Ath11kHalErrorInvalid = -22;
  Ath11kHalErrorNoMemory = -12;

type
  TAth11kHalPlatform = record
    Context: Pointer;
    ReadRegister: function(Context: Pointer; Offset: LongWord): LongWord;
    WriteRegister: procedure(Context: Pointer; Offset, Value: LongWord);
    AllocateDma: function(Context: Pointer; Size: PtrUInt; out BusAddress: QWord): Pointer;
    FreeDma: procedure(Context: Pointer; Memory: Pointer; Size: PtrUInt; BusAddress: QWord);
  end;

  { struct hal_srng_params. }
  TAth11kSrngParameters = record
    RingBaseBus: QWord;
    RingBase: PLongWord;
    EntryCount: LongWord;
    InterruptBatchThreshold: LongWord;
    InterruptTimerThreshold: LongWord;
    LowThreshold: LongWord;
    MsiAddress: QWord;
    MsiData: LongWord;
    Flags: LongWord;
    MaximumBufferLength: LongWord;
  end;

  { struct hal_srng. Linux's u.src_ring and u.dst_ring as fields of
    their own. Where Linux keeps a pointer into the BAR (hp_addr of a
    source ring, tp_addr of a destination ring, a register or a shadow
    register), PointerRegister holds the BAR offset; where it points
    into rdp or wrp, the pointer is kept. }
  TAth11kSrng = record
    RingId: LongWord;
    RingDirection: LongWord;
    Initialized: Boolean;
    RingBaseBus: QWord;
    RingBase: PLongWord;
    EntrySize: LongWord;
    EntryCount: LongWord;
    RingSize: LongWord;
    InterruptBatchThreshold: LongWord;
    InterruptTimerThreshold: LongWord;
    Flags: LongWord;
    MsiAddress: QWord;
    MsiData: LongWord;
    RegisterBase: array[0..HalSrngNumRegGrp - 1] of LongWord;
    { The pointer the chip writes (tp of a source ring, hp of a
      destination ring): rdp. }
    SharedPointer: PLongWord;
    { The pointer the host writes, for LMAC rings (wrp). }
    HostPointer: PLongWord;
    { The pointer the host writes, for the rest: a BAR offset. }
    PointerRegister: LongWord;
    { Source ring. }
    HeadPointer: LongWord;
    CachedTail: LongWord;
    ReapHead: LongWord;
    LowThreshold: LongWord;
    LastTail: LongWord;
    { Destination ring. }
    TailPointer: LongWord;
    CachedHead: LongWord;
    LoopCount: LongWord;
    MaximumBufferLength: LongWord;
    LastHead: LongWord;
  end;
  PAth11kSrng = ^TAth11kSrng;

  { struct ath11k_hal. }
  TAth11kHal = record
    Platform: TAth11kHalPlatform;
    Configuration: array[0..HalMaxRingTypes - 1] of TAth11kSrngConfiguration;
    Registers: PAth11kHalRegisterMacros;
    SupportsShadowRegisters: Boolean;
    Srngs: array[0..HalSrngRingIdMax - 1] of TAth11kSrng;
    Rdp: PLongWord;
    RdpBus: QWord;
    Wrp: PLongWord;
    WrpBus: QWord;
    ShadowRegisterAddress: array[0..HalShadowNumRegs - 1] of LongWord;
    ShadowRegisterCount: Integer;
  end;
  PAth11kHal = ^TAth11kHal;

{ ath11k_hal_srng_init: the configuration of the register table, rdp and
  wrp. }
function Ath11kHalInitialize(var Hal: TAth11kHal; const Platform: TAth11kHalPlatform; RegisterTable: LongWord;
  SupportsShadowRegisters: Boolean): Integer;
{ ath11k_hal_srng_deinit. }
procedure Ath11kHalRelease(var Hal: TAth11kHal);
{ ath11k_hal_srng_clear: before the firmware is started again. }
procedure Ath11kHalClear(var Hal: TAth11kHal);
function Ath11kHalRingId(var Hal: TAth11kHal; RingType: LongWord; RingNumber, MacId: Integer): Integer;
function Ath11kHalEntrySize(var Hal: TAth11kHal; RingType: LongWord): Integer;
function Ath11kHalMaximumEntries(var Hal: TAth11kHal; RingType: LongWord): Integer;
{ ath11k_hal_srng_setup: the ring id, or a negative error. }
function Ath11kHalSrngSetup(var Hal: TAth11kHal; RingType: LongWord; RingNumber, MacId: Integer;
  const Parameters: TAth11kSrngParameters): Integer;
function Ath11kHalHeadPointerBus(var Hal: TAth11kHal; const Srng: TAth11kSrng): QWord;
function Ath11kHalTailPointerBus(var Hal: TAth11kHal; const Srng: TAth11kSrng): QWord;
procedure Ath11kHalSrngParameters(const Srng: TAth11kSrng; out Parameters: TAth11kSrngParameters);
{ The ring access of hal.c. }
procedure Ath11kHalAccessBegin(var Hal: TAth11kHal; var Srng: TAth11kSrng);
procedure Ath11kHalAccessEnd(var Hal: TAth11kHal; var Srng: TAth11kSrng);
function Ath11kHalDestinationPeek(const Srng: TAth11kSrng): PLongWord;
function Ath11kHalDestinationNextEntry(var Srng: TAth11kSrng): PLongWord;
function Ath11kHalDestinationFree(var Srng: TAth11kSrng; SyncHardware: Boolean): Integer;
function Ath11kHalSourceFree(var Srng: TAth11kSrng; SyncHardware: Boolean): Integer;
function Ath11kHalSourceNextEntry(var Srng: TAth11kSrng): PLongWord;
function Ath11kHalSourceReapNext(var Srng: TAth11kSrng): PLongWord;
function Ath11kHalSourceNextReaped(var Srng: TAth11kSrng): PLongWord;
function Ath11kHalSourceNextPeek(const Srng: TAth11kSrng): PLongWord;
function Ath11kHalSourcePeek(const Srng: TAth11kSrng): PLongWord;
{ Shadow registers: ath11k_hal_srng_update_shadow_config,
  ath11k_hal_srng_shadow_config, ath11k_hal_srng_shadow_update_hp_tp. }
function Ath11kHalUpdateShadowConfiguration(var Hal: TAth11kHal; RingType: LongWord; RingNumber: Integer): Integer;
procedure Ath11kHalShadowConfiguration(var Hal: TAth11kHal);
procedure Ath11kHalShadowUpdate(var Hal: TAth11kHal; var Srng: TAth11kSrng);
{ The copy engine descriptors. }
function Ath11kHalCopyEngineDescriptorSize(DescriptorType: LongWord): LongWord;
procedure Ath11kHalCopyEngineSourceSet(Descriptor: Pointer; BusAddress: QWord; Length, Id: LongWord;
  ByteSwap: Byte);
procedure Ath11kHalCopyEngineDestinationSet(Descriptor: Pointer; BusAddress: QWord);
function Ath11kHalCopyEngineStatusLength(Descriptor: Pointer): LongWord;
procedure Ath11kHalSetLinkDescriptorAddress(Descriptor: PHalWbmLinkDesc; Cookie: LongWord; BusAddress: QWord);

{ FIELD_PREP and FIELD_GET over a mask. }
function FieldPrepare(Mask: QWord; Value: QWord): LongWord;
function FieldGet(Mask: QWord; Value: LongWord): LongWord;

implementation

uses
  Runtime.Memory,
  Runtime.Atomic;

function MaskShift(Mask: QWord): Integer;
begin
  Result := 0;
  if Mask = 0 then
    Exit;
  while (Mask and 1) = 0 do
  begin
    Mask := Mask shr 1;
    Inc(Result);
  end;
end;

function FieldPrepare(Mask: QWord; Value: QWord): LongWord;
begin
  Result := LongWord((Value shl MaskShift(Mask)) and Mask);
end;

function FieldGet(Mask: QWord; Value: LongWord): LongWord;
begin
  Result := LongWord((QWord(Value) and Mask) shr MaskShift(Mask));
end;

procedure Write32(var Hal: TAth11kHal; Offset, Value: LongWord);
begin
  Hal.Platform.WriteRegister(Hal.Platform.Context, Offset, Value);
end;

function Read32(var Hal: TAth11kHal; Offset: LongWord): LongWord;
begin
  Result := Hal.Platform.ReadRegister(Hal.Platform.Context, Offset);
end;

function Ath11kHalInitialize(var Hal: TAth11kHal; const Platform: TAth11kHalPlatform; RegisterTable: LongWord;
  SupportsShadowRegisters: Boolean): Integer;
var
  RingType: Integer;
begin
  ZeroMemory(@Hal, SizeOf(Hal));
  if RegisterTable > High(Ath11kSrngConfigurations) then
    Exit(Ath11kHalErrorInvalid);
  Hal.Platform := Platform;
  for RingType := 0 to HalMaxRingTypes - 1 do
    Hal.Configuration[RingType] := Ath11kSrngConfigurations[RegisterTable, RingType];
  Hal.Registers := @Ath11kHalRegisterMacroTables[RegisterTable];
  Hal.SupportsShadowRegisters := SupportsShadowRegisters;
  { ath11k_hal_alloc_cont_rdp and _wrp. }
  Hal.Rdp := Platform.AllocateDma(Platform.Context, SizeOf(LongWord) * HalSrngRingIdMax, Hal.RdpBus);
  if Hal.Rdp = nil then
    Exit(Ath11kHalErrorNoMemory);
  ZeroMemory(Hal.Rdp, SizeOf(LongWord) * HalSrngRingIdMax);
  Hal.Wrp := Platform.AllocateDma(Platform.Context, SizeOf(LongWord) * HalSrngNumLmacRings, Hal.WrpBus);
  if Hal.Wrp = nil then
  begin
    Platform.FreeDma(Platform.Context, Hal.Rdp, SizeOf(LongWord) * HalSrngRingIdMax, Hal.RdpBus);
    Hal.Rdp := nil;
    Exit(Ath11kHalErrorNoMemory);
  end;
  ZeroMemory(Hal.Wrp, SizeOf(LongWord) * HalSrngNumLmacRings);
  Result := 0;
end;

procedure Ath11kHalRelease(var Hal: TAth11kHal);
var
  Index: Integer;
begin
  for Index := 0 to HalSrngRingIdMax - 1 do
    Hal.Srngs[Index].Initialized := False;
  if Hal.Rdp <> nil then
    Hal.Platform.FreeDma(Hal.Platform.Context, Hal.Rdp, SizeOf(LongWord) * HalSrngRingIdMax, Hal.RdpBus);
  Hal.Rdp := nil;
  if Hal.Wrp <> nil then
    Hal.Platform.FreeDma(Hal.Platform.Context, Hal.Wrp, SizeOf(LongWord) * HalSrngNumLmacRings, Hal.WrpBus);
  Hal.Wrp := nil;
end;

procedure Ath11kHalClear(var Hal: TAth11kHal);
begin
  ZeroMemory(@Hal.Srngs, SizeOf(Hal.Srngs));
  ZeroMemory(@Hal.ShadowRegisterAddress, SizeOf(Hal.ShadowRegisterAddress));
  if Hal.Rdp <> nil then
    ZeroMemory(Hal.Rdp, SizeOf(LongWord) * HalSrngRingIdMax);
  if Hal.Wrp <> nil then
    ZeroMemory(Hal.Wrp, SizeOf(LongWord) * HalSrngNumLmacRings);
  Hal.ShadowRegisterCount := 0;
end;

function Ath11kHalRingId(var Hal: TAth11kHal; RingType: LongWord; RingNumber, MacId: Integer): Integer;
var
  Configuration: ^TAth11kSrngConfiguration;
begin
  if RingType >= HalMaxRingTypes then
    Exit(Ath11kHalErrorInvalid);
  Configuration := @Hal.Configuration[RingType];
  if (RingNumber < 0) or (RingNumber >= Integer(Configuration^.MaximumRings)) then
    Exit(Ath11kHalErrorInvalid);
  Result := Configuration^.StartRingId + RingNumber;
  if Configuration^.LmacRing then
    Inc(Result, MacId * HalSrngRingsPerLmac);
  if Result >= HalSrngRingIdMax then
    Exit(Ath11kHalErrorInvalid);
end;

function Ath11kHalEntrySize(var Hal: TAth11kHal; RingType: LongWord): Integer;
begin
  if RingType >= HalMaxRingTypes then
    Exit(Ath11kHalErrorInvalid);
  Result := Hal.Configuration[RingType].EntrySize shl 2;
end;

function Ath11kHalMaximumEntries(var Hal: TAth11kHal; RingType: LongWord): Integer;
begin
  if RingType >= HalMaxRingTypes then
    Exit(Ath11kHalErrorInvalid);
  Result := Hal.Configuration[RingType].MaximumSize div Hal.Configuration[RingType].EntrySize;
end;

function RdpBus(var Hal: TAth11kHal; Pointer: PLongWord): QWord;
begin
  Result := Hal.RdpBus + QWord(PtrUInt(Pointer) - PtrUInt(Hal.Rdp));
end;

function WrpBus(var Hal: TAth11kHal; Pointer: PLongWord): QWord;
begin
  Result := Hal.WrpBus + QWord(PtrUInt(Pointer) - PtrUInt(Hal.Wrp));
end;

{ ath11k_hal_ce_dst_setup. }
procedure CopyEngineDestinationSetup(var Hal: TAth11kHal; const Srng: TAth11kSrng; RingNumber: Integer);
var
  Configuration: ^TAth11kSrngConfiguration;
  Address, Value: LongWord;
begin
  Configuration := @Hal.Configuration[HalCeDst];
  Address := HalCeDstRingCtrl + Configuration^.RegisterStart[HalSrngRegGrpR0] +
    LongWord(RingNumber) * Configuration^.RegisterSize[HalSrngRegGrpR0];
  Value := Read32(Hal, Address);
  Value := Value and not LongWord(HalCeDstR0DestCtrlMaxLen);
  Value := Value or FieldPrepare(HalCeDstR0DestCtrlMaxLen, Srng.MaximumBufferLength);
  Write32(Hal, Address, Value);
end;

procedure DestinationHardwareInit(var Hal: TAth11kHal; var Srng: TAth11kSrng);
var
  Registers: PAth11kHalRegisterMacros;
  Value, Base: LongWord;
  HeadBus: QWord;
begin
  Registers := Hal.Registers;
  Base := Srng.RegisterBase[HalSrngRegGrpR0];
  if (Srng.Flags and HalSrngFlagsMsiIntr) <> 0 then
  begin
    Write32(Hal, Base + Registers^.HalReo1RingMsi1BaseLsbOffset, LongWord(Srng.MsiAddress));
    Value := FieldPrepare(HalReo1RingMsi1BaseMsbAddr, Srng.MsiAddress shr HalAddrMsbRegShift) or
      HalReo1RingMsi1BaseMsbMsi1Enable;
    Write32(Hal, Base + Registers^.HalReo1RingMsi1BaseMsbOffset, Value);
    Write32(Hal, Base + Registers^.HalReo1RingMsi1DataOffset, Srng.MsiData);
  end;
  Write32(Hal, Base, LongWord(Srng.RingBaseBus));
  Value := FieldPrepare(HalReo1RingBaseMsbRingBaseAddrMsb, Srng.RingBaseBus shr HalAddrMsbRegShift) or
    FieldPrepare(HalReo1RingBaseMsbRingSize, Srng.EntrySize * Srng.EntryCount);
  Write32(Hal, Base + Registers^.HalReo1RingBaseMsbOffset, Value);
  Value := FieldPrepare(HalReo1RingIdRingId, Srng.RingId) or FieldPrepare(HalReo1RingIdEntrySize, Srng.EntrySize);
  Write32(Hal, Base + Registers^.HalReo1RingIdOffset, Value);
  { The interrupt setup. }
  Value := FieldPrepare(HalReo1RingPrdrIntSetupIntrTmrThold, Srng.InterruptTimerThreshold shr 3);
  Value := Value or FieldPrepare(HalReo1RingPrdrIntSetupBatchCounterThold,
    Srng.InterruptBatchThreshold * Srng.EntrySize);
  Write32(Hal, Base + Registers^.HalReo1RingProducerIntSetupOffset, Value);
  HeadBus := RdpBus(Hal, Srng.SharedPointer);
  Write32(Hal, Base + Registers^.HalReo1RingHpAddrLsbOffset, LongWord(HeadBus and HalAddrLsbRegMask));
  Write32(Hal, Base + Registers^.HalReo1RingHpAddrMsbOffset, LongWord(HeadBus shr HalAddrMsbRegShift));
  { Head and tail at zero: the ring is empty. }
  Base := Srng.RegisterBase[HalSrngRegGrpR2];
  Write32(Hal, Base, 0);
  Write32(Hal, Base + Registers^.HalReo1RingTpOffset, 0);
  Srng.SharedPointer^ := 0;
  Base := Srng.RegisterBase[HalSrngRegGrpR0];
  Value := 0;
  if (Srng.Flags and HalSrngFlagsDataTlvSwap) <> 0 then
    Value := Value or HalReo1RingMiscDataTlvSwap;
  if (Srng.Flags and HalSrngFlagsRingPtrSwap) <> 0 then
    Value := Value or HalReo1RingMiscHostFwSwap;
  if (Srng.Flags and HalSrngFlagsMsiSwap) <> 0 then
    Value := Value or HalReo1RingMiscMsiSwap;
  Value := Value or HalReo1RingMiscSrngEnable;
  Write32(Hal, Base + Registers^.HalReo1RingMiscOffset, Value);
end;

procedure SourceHardwareInit(var Hal: TAth11kHal; var Srng: TAth11kSrng);
var
  Registers: PAth11kHalRegisterMacros;
  Value, Base: LongWord;
  TailBus: QWord;
begin
  Registers := Hal.Registers;
  Base := Srng.RegisterBase[HalSrngRegGrpR0];
  if (Srng.Flags and HalSrngFlagsMsiIntr) <> 0 then
  begin
    Write32(Hal, Base + Registers^.HalTcl1RingMsi1BaseLsbOffset, LongWord(Srng.MsiAddress));
    Value := FieldPrepare(HalTcl1RingMsi1BaseMsbAddr, Srng.MsiAddress shr HalAddrMsbRegShift) or
      HalTcl1RingMsi1BaseMsbMsi1Enable;
    Write32(Hal, Base + Registers^.HalTcl1RingMsi1BaseMsbOffset, Value);
    Write32(Hal, Base + Registers^.HalTcl1RingMsi1DataOffset, Srng.MsiData);
  end;
  Write32(Hal, Base, LongWord(Srng.RingBaseBus));
  Value := FieldPrepare(HalTcl1RingBaseMsbRingBaseAddrMsb, Srng.RingBaseBus shr HalAddrMsbRegShift) or
    FieldPrepare(HalTcl1RingBaseMsbRingSize, Srng.EntrySize * Srng.EntryCount);
  Write32(Hal, Base + Registers^.HalTcl1RingBaseMsbOffset, Value);
  Value := FieldPrepare(HalReo1RingIdEntrySize, Srng.EntrySize);
  Write32(Hal, Base + Registers^.HalTcl1RingIdOffset, Value);
  if Srng.RingId = HalSrngRingIdWbmIdleLink then
  begin
    Write32(Hal, Base, LongWord(Srng.RingBaseBus));
    Value := FieldPrepare(HalTcl1RingBaseMsbRingBaseAddrMsb, Srng.RingBaseBus shr HalAddrMsbRegShift) or
      FieldPrepare(HalTcl1RingBaseMsbRingSize, Srng.EntrySize * Srng.EntryCount);
    Write32(Hal, Base + Registers^.HalTcl1RingBaseMsbOffset, Value);
  end;
  { The interrupt setup (in microseconds, not IPQ8074 v1's units of 8). }
  Value := FieldPrepare(HalTcl1RingConsrIntSetupIx0IntrTmrThold, Srng.InterruptTimerThreshold);
  Value := Value or FieldPrepare(HalTcl1RingConsrIntSetupIx0BatchCounterThold,
    Srng.InterruptBatchThreshold * Srng.EntrySize);
  Write32(Hal, Base + Registers^.HalTcl1RingConsrIntSetupIx0Offset, Value);
  Value := 0;
  if (Srng.Flags and HalSrngFlagsLowThreshIntrEn) <> 0 then
    Value := Value or FieldPrepare(HalTcl1RingConsrIntSetupIx1LowThold, Srng.LowThreshold);
  Write32(Hal, Base + Registers^.HalTcl1RingConsrIntSetupIx1Offset, Value);
  if Srng.RingId <> HalSrngRingIdWbmIdleLink then
  begin
    TailBus := RdpBus(Hal, Srng.SharedPointer);
    Write32(Hal, Base + Registers^.HalTcl1RingTpAddrLsbOffset, LongWord(TailBus and HalAddrLsbRegMask));
    Write32(Hal, Base + Registers^.HalTcl1RingTpAddrMsbOffset, LongWord(TailBus shr HalAddrMsbRegShift));
  end;
  Base := Srng.RegisterBase[HalSrngRegGrpR2];
  Write32(Hal, Base, 0);
  Write32(Hal, Base + HalTcl1RingTpOffset, 0);
  Srng.SharedPointer^ := 0;
  Base := Srng.RegisterBase[HalSrngRegGrpR0];
  Value := 0;
  if (Srng.Flags and HalSrngFlagsDataTlvSwap) <> 0 then
    Value := Value or HalTcl1RingMiscDataTlvSwap;
  if (Srng.Flags and HalSrngFlagsRingPtrSwap) <> 0 then
    Value := Value or HalTcl1RingMiscHostFwSwap;
  if (Srng.Flags and HalSrngFlagsMsiSwap) <> 0 then
    Value := Value or HalTcl1RingMiscMsiSwap;
  { The loop count is not used by source rings. }
  Value := Value or HalTcl1RingMiscMsiLoopcntDisable;
  Value := Value or HalTcl1RingMiscSrngEnable;
  Write32(Hal, Base + Registers^.HalTcl1RingMiscOffset, Value);
end;

function Ath11kHalSrngSetup(var Hal: TAth11kHal; RingType: LongWord; RingNumber, MacId: Integer;
  const Parameters: TAth11kSrngParameters): Integer;
var
  Configuration: ^TAth11kSrngConfiguration;
  Srng: PAth11kSrng;
  RingId, Index: Integer;
  LmacIndex, Base: LongWord;
begin
  RingId := Ath11kHalRingId(Hal, RingType, RingNumber, MacId);
  if RingId < 0 then
    Exit(RingId);
  Configuration := @Hal.Configuration[RingType];
  Srng := @Hal.Srngs[RingId];
  Srng^.RingId := RingId;
  Srng^.RingDirection := Configuration^.RingDirection;
  Srng^.RingBaseBus := Parameters.RingBaseBus;
  Srng^.RingBase := Parameters.RingBase;
  Srng^.EntrySize := Configuration^.EntrySize;
  Srng^.EntryCount := Parameters.EntryCount;
  Srng^.RingSize := Srng^.EntrySize * Srng^.EntryCount;
  Srng^.InterruptBatchThreshold := Parameters.InterruptBatchThreshold;
  Srng^.InterruptTimerThreshold := Parameters.InterruptTimerThreshold;
  Srng^.Flags := Parameters.Flags;
  Srng^.MsiAddress := Parameters.MsiAddress;
  Srng^.MsiData := Parameters.MsiData;
  Srng^.Initialized := True;
  for Index := 0 to HalSrngNumRegGrp - 1 do
    Srng^.RegisterBase[Index] := Configuration^.RegisterStart[Index] +
      LongWord(RingNumber) * Configuration^.RegisterSize[Index];
  ZeroMemory(Srng^.RingBase, (Srng^.EntrySize * Srng^.EntryCount) shl 2);
  Base := Srng^.RegisterBase[HalSrngRegGrpR2];
  Srng^.HostPointer := nil;
  if Srng^.RingDirection = HalSrngDirSrc then
  begin
    Srng^.HeadPointer := 0;
    Srng^.CachedTail := 0;
    Srng^.ReapHead := Srng^.RingSize - Srng^.EntrySize;
    Srng^.SharedPointer := Hal.Rdp + RingId;
    Srng^.LowThreshold := Parameters.LowThreshold * Srng^.EntrySize;
    if Configuration^.LmacRing then
    begin
      LmacIndex := LongWord(RingId) - HalSrngRingIdLmac1IdStart;
      Srng^.HostPointer := Hal.Wrp + LmacIndex;
      Srng^.Flags := Srng^.Flags or HalSrngFlagsLmacRing;
    end
    else if not Hal.SupportsShadowRegisters then
      Srng^.PointerRegister := Base;
  end
  else
  begin
    { The chip sets the loop count to 1 on its first pass. }
    Srng^.LoopCount := 1;
    Srng^.TailPointer := 0;
    Srng^.CachedHead := 0;
    Srng^.SharedPointer := Hal.Rdp + RingId;
    if Configuration^.LmacRing then
    begin
      LmacIndex := LongWord(RingId) - HalSrngRingIdLmac1IdStart;
      Srng^.HostPointer := Hal.Wrp + LmacIndex;
      Srng^.Flags := Srng^.Flags or HalSrngFlagsLmacRing;
    end
    else if not Hal.SupportsShadowRegisters then
      Srng^.PointerRegister := Base + (Hal.Registers^.HalReo1RingTp - Hal.Registers^.HalReo1RingHp);
  end;
  if Configuration^.LmacRing then
    Exit(RingId);
  if Srng^.RingDirection = HalSrngDirSrc then
    SourceHardwareInit(Hal, Srng^)
  else
    DestinationHardwareInit(Hal, Srng^);
  if RingType = HalCeDst then
  begin
    Srng^.MaximumBufferLength := Parameters.MaximumBufferLength;
    CopyEngineDestinationSetup(Hal, Srng^, RingNumber);
  end;
  Result := RingId;
end;

function Ath11kHalHeadPointerBus(var Hal: TAth11kHal; const Srng: TAth11kSrng): QWord;
begin
  if (Srng.Flags and HalSrngFlagsLmacRing) = 0 then
    Exit(0);
  if Srng.RingDirection = HalSrngDirSrc then
    Result := WrpBus(Hal, Srng.HostPointer)
  else
    Result := RdpBus(Hal, Srng.SharedPointer);
end;

function Ath11kHalTailPointerBus(var Hal: TAth11kHal; const Srng: TAth11kSrng): QWord;
begin
  if (Srng.Flags and HalSrngFlagsLmacRing) = 0 then
    Exit(0);
  if Srng.RingDirection = HalSrngDirSrc then
    Result := RdpBus(Hal, Srng.SharedPointer)
  else
    Result := WrpBus(Hal, Srng.HostPointer);
end;

procedure Ath11kHalSrngParameters(const Srng: TAth11kSrng; out Parameters: TAth11kSrngParameters);
begin
  ZeroMemory(@Parameters, SizeOf(Parameters));
  Parameters.RingBaseBus := Srng.RingBaseBus;
  Parameters.RingBase := Srng.RingBase;
  Parameters.EntryCount := Srng.EntryCount;
  Parameters.InterruptTimerThreshold := Srng.InterruptTimerThreshold;
  Parameters.InterruptBatchThreshold := Srng.InterruptBatchThreshold;
  Parameters.LowThreshold := Srng.LowThreshold;
  Parameters.MsiAddress := Srng.MsiAddress;
  Parameters.MsiData := Srng.MsiData;
  Parameters.Flags := Srng.Flags;
end;

procedure Ath11kHalAccessBegin(var Hal: TAth11kHal; var Srng: TAth11kSrng);
var
  Head: LongWord;
begin
  if Srng.RingDirection = HalSrngDirSrc then
    Srng.CachedTail := PLongWord(Srng.SharedPointer)^
  else
  begin
    Head := PLongWord(Srng.SharedPointer)^;
    if Head <> Srng.CachedHead then
    begin
      Srng.CachedHead := Head;
      { dma_rmb: the descriptors are read after the head. }
      FullMemoryBarrier;
    end;
  end;
end;

procedure Ath11kHalAccessEnd(var Hal: TAth11kHal; var Srng: TAth11kSrng);
begin
  if (Srng.Flags and HalSrngFlagsLmacRing) <> 0 then
  begin
    { The firmware moves LMAC rings' pointers: through shared memory. }
    if Srng.RingDirection = HalSrngDirSrc then
    begin
      Srng.LastTail := PLongWord(Srng.SharedPointer)^;
      FullMemoryBarrier;
      PLongWord(Srng.HostPointer)^ := Srng.HeadPointer;
    end
    else
    begin
      Srng.LastHead := PLongWord(Srng.SharedPointer)^;
      FullMemoryBarrier;
      PLongWord(Srng.HostPointer)^ := Srng.TailPointer;
    end;
  end
  else if Srng.RingDirection = HalSrngDirSrc then
  begin
    Srng.LastTail := PLongWord(Srng.SharedPointer)^;
    Write32(Hal, Srng.PointerRegister, Srng.HeadPointer);
  end
  else
  begin
    Srng.LastHead := PLongWord(Srng.SharedPointer)^;
    FullMemoryBarrier;
    Write32(Hal, Srng.PointerRegister, Srng.TailPointer);
  end;
end;

function Ath11kHalDestinationPeek(const Srng: TAth11kSrng): PLongWord;
begin
  if Srng.TailPointer <> Srng.CachedHead then
    Result := Srng.RingBase + Srng.TailPointer
  else
    Result := nil;
end;

function Ath11kHalDestinationNextEntry(var Srng: TAth11kSrng): PLongWord;
begin
  if Srng.TailPointer = Srng.CachedHead then
    Exit(nil);
  Result := Srng.RingBase + Srng.TailPointer;
  Inc(Srng.TailPointer, Srng.EntrySize);
  if Srng.TailPointer = Srng.RingSize then
    Srng.TailPointer := 0;
end;

function Ath11kHalDestinationFree(var Srng: TAth11kSrng; SyncHardware: Boolean): Integer;
var
  Tail, Head: LongWord;
begin
  Tail := Srng.TailPointer;
  if SyncHardware then
  begin
    Head := PLongWord(Srng.SharedPointer)^;
    Srng.CachedHead := Head;
  end
  else
    Head := Srng.CachedHead;
  if Head >= Tail then
    Result := (Head - Tail) div Srng.EntrySize
  else
    Result := (Srng.RingSize - Tail + Head) div Srng.EntrySize;
end;

function Ath11kHalSourceFree(var Srng: TAth11kSrng; SyncHardware: Boolean): Integer;
var
  Tail, Head: LongWord;
begin
  Head := Srng.HeadPointer;
  if SyncHardware then
  begin
    Tail := PLongWord(Srng.SharedPointer)^;
    Srng.CachedTail := Tail;
  end
  else
    Tail := Srng.CachedTail;
  if Tail > Head then
    Result := Integer((Tail - Head) div Srng.EntrySize) - 1
  else
    Result := Integer((Srng.RingSize - Head + Tail) div Srng.EntrySize) - 1;
end;

function Ath11kHalSourceNextEntry(var Srng: TAth11kSrng): PLongWord;
var
  NextHead: LongWord;
begin
  NextHead := (Srng.HeadPointer + Srng.EntrySize) mod Srng.RingSize;
  if NextHead = Srng.CachedTail then
    Exit(nil);
  Result := Srng.RingBase + Srng.HeadPointer;
  Srng.HeadPointer := NextHead;
  Srng.ReapHead := NextHead;
end;

function Ath11kHalSourceReapNext(var Srng: TAth11kSrng): PLongWord;
var
  NextReap: LongWord;
begin
  NextReap := (Srng.ReapHead + Srng.EntrySize) mod Srng.RingSize;
  if NextReap = Srng.CachedTail then
    Exit(nil);
  Result := Srng.RingBase + NextReap;
  Srng.ReapHead := NextReap;
end;

function Ath11kHalSourceNextReaped(var Srng: TAth11kSrng): PLongWord;
begin
  if Srng.HeadPointer = Srng.ReapHead then
    Exit(nil);
  Result := Srng.RingBase + Srng.HeadPointer;
  Srng.HeadPointer := (Srng.HeadPointer + Srng.EntrySize) mod Srng.RingSize;
end;

function Ath11kHalSourceNextPeek(const Srng: TAth11kSrng): PLongWord;
var
  NextHead: LongWord;
begin
  NextHead := (Srng.HeadPointer + Srng.EntrySize) mod Srng.RingSize;
  if NextHead <> Srng.CachedTail then
    Result := Srng.RingBase + NextHead
  else
    Result := nil;
end;

function Ath11kHalSourcePeek(const Srng: TAth11kSrng): PLongWord;
begin
  if (Srng.HeadPointer + Srng.EntrySize) mod Srng.RingSize = Srng.CachedTail then
    Result := nil
  else
    Result := Srng.RingBase + Srng.HeadPointer;
end;

function Ath11kHalUpdateShadowConfiguration(var Hal: TAth11kHal; RingType: LongWord; RingNumber: Integer): Integer;
var
  Configuration: ^TAth11kSrngConfiguration;
  ShadowIndex, RingId: Integer;
  TargetRegister: LongWord;
begin
  Configuration := @Hal.Configuration[RingType];
  ShadowIndex := Hal.ShadowRegisterCount;
  if ShadowIndex >= HalShadowNumRegs then
    Exit(Ath11kHalErrorInvalid);
  Inc(Hal.ShadowRegisterCount);
  TargetRegister := Configuration^.RegisterStart[HalHpOffsetInRegStart] +
    Configuration^.RegisterSize[HalHpOffsetInRegStart] * LongWord(RingNumber);
  { A destination ring's shadow is of its tail. }
  if Configuration^.RingDirection = HalSrngDirDst then
    Inc(TargetRegister, HalOffsetFromHpToTp);
  Hal.ShadowRegisterAddress[ShadowIndex] := TargetRegister;
  { ath11k_hal_srng_update_hp_tp_addr: HAL_SHADOW_REG(ab, index). }
  RingId := Ath11kHalRingId(Hal, RingType, RingNumber, 0);
  if RingId >= 0 then
    Hal.Srngs[RingId].PointerRegister := Hal.Registers^.HalShadowBaseAddr + 4 * LongWord(ShadowIndex);
  Result := 0;
end;

procedure Ath11kHalShadowConfiguration(var Hal: TAth11kHal);
var
  RingType, RingNumber: Integer;
begin
  { Every ring but the copy engines' and the LMAC rings. }
  for RingType := 0 to HalMaxRingTypes - 1 do
  begin
    if (RingType = HalCeSrc) or (RingType = HalCeDst) or (RingType = HalCeDstStatus) then
      Continue;
    if Hal.Configuration[RingType].LmacRing then
      Continue;
    for RingNumber := 0 to Integer(Hal.Configuration[RingType].MaximumRings) - 1 do
      Ath11kHalUpdateShadowConfiguration(Hal, RingType, RingNumber);
  end;
end;

procedure Ath11kHalShadowUpdate(var Hal: TAth11kHal; var Srng: TAth11kSrng);
begin
  { Only when the ring is not empty. }
  if (Srng.RingDirection = HalSrngDirSrc) and (PLongWord(Srng.SharedPointer)^ <> Srng.HeadPointer) then
    Ath11kHalAccessEnd(Hal, Srng);
end;

function Ath11kHalCopyEngineDescriptorSize(DescriptorType: LongWord): LongWord;
begin
  case DescriptorType of
    HalCeDescSrc: Result := SizeOf(THalCeSrngSrcDesc);
    HalCeDescDst: Result := SizeOf(THalCeSrngDestDesc);
    HalCeDescDstStatus: Result := SizeOf(THalCeSrngDstStatusDesc);
  else
    Result := 0;
  end;
end;

procedure Ath11kHalCopyEngineSourceSet(Descriptor: Pointer; BusAddress: QWord; Length, Id: LongWord;
  ByteSwap: Byte);
var
  Source: PHalCeSrngSrcDesc;
begin
  Source := Descriptor;
  Source^.BufferAddrLow := LongWord(BusAddress and HalAddrLsbRegMask);
  Source^.BufferAddrInfo := FieldPrepare(HalCeSrcDescAddrInfoAddrHi, BusAddress shr HalAddrMsbRegShift) or
    FieldPrepare(HalCeSrcDescAddrInfoByteSwap, ByteSwap) or FieldPrepare(HalCeSrcDescAddrInfoGather, 0) or
    FieldPrepare(HalCeSrcDescAddrInfoLen, Length);
  Source^.MetaInfo := FieldPrepare(HalCeSrcDescMetaInfoData, Id);
end;

procedure Ath11kHalCopyEngineDestinationSet(Descriptor: Pointer; BusAddress: QWord);
var
  Destination: PHalCeSrngDestDesc;
begin
  Destination := Descriptor;
  Destination^.BufferAddrLow := LongWord(BusAddress and HalAddrLsbRegMask);
  Destination^.BufferAddrInfo := FieldPrepare(HalCeDestDescAddrInfoAddrHi, BusAddress shr HalAddrMsbRegShift);
end;

function Ath11kHalCopyEngineStatusLength(Descriptor: Pointer): LongWord;
var
  Status: PHalCeSrngDstStatusDesc;
begin
  Status := Descriptor;
  Result := FieldGet(HalCeDstStatusDescFlagsLen, Status^.Flags);
  Status^.Flags := Status^.Flags and not LongWord(HalCeDstStatusDescFlagsLen);
end;

procedure Ath11kHalSetLinkDescriptorAddress(Descriptor: PHalWbmLinkDesc; Cookie: LongWord; BusAddress: QWord);
begin
  Descriptor^.BufAddrInfo.Info0 := FieldPrepare(BufferAddrInfo0Addr, BusAddress and HalAddrLsbRegMask);
  Descriptor^.BufAddrInfo.Info1 := FieldPrepare(BufferAddrInfo1Addr, BusAddress shr HalAddrMsbRegShift) or
    FieldPrepare(BufferAddrInfo1RetBufMgr, 1) or FieldPrepare(BufferAddrInfo1SwCookie, Cookie);
end;

end.
