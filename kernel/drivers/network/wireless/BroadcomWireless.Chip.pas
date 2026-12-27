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
  The Broadcom FullMAC chip's backplane (Linux 7.3.7's
  drivers/net/wireless/broadcom/brcm80211/brcmfmac/chip.c): the chip
  identity from chipcommon's chipid, the cores from the AI backplane's
  enumeration ROM (the PL-368 DMP descriptors: a component's part
  number and revision, its first 4K or 8K slave and wrapper regions),
  the cores check, core disable and reset through the wrapper's IOCTL
  and RESET_CTL, the ARM's passive and active states (CR4, CA7 and
  CM3) and the RAM base and size (the CR4's TCM banks, or the socram or
  sysmem core: not ported, see below). The bus gives 32-bit backplane reads and writes and its
  prepare and activate steps, as brcmf_buscore_ops.

  The SB backplane (only the BCM4329) and the socram and sysmem sizing
  of the CM3 and CA7 chips (the Pi 3's and Zero 2 W's BCM43430) are not
  done: such a chip is refused with a message. The Pi 4's and Pi 5's
  BCM4345 is a CR4 chip.
}
unit BroadcomWireless.Chip;

{$mode objfpc}

interface

const
  SiEnumBaseDefault = $18000000;

  { include/linux/bcma/bcma.h core ids. }
  CoreChipCommon = $800;
  CoreInternalMemory = $80E;
  Core80211 = $812;
  CorePmu = $827;
  CoreSdioDevice = $829;
  CoreArmCm3 = $82A;
  CoreArmCr4 = $83E;
  CoreGci = $840;
  CoreArmCa7 = $847;
  CoreSystemMemory = $849;

  { bcma_regs.h, in a core's wrapper. }
  BcmaIoctl = $0408;
  BcmaIoctlClock = $0001;
  BcmaIoctlForceGatedClock = $0002;
  BcmaResetControl = $0800;
  BcmaResetControlReset = $0001;

  ArmCr4IoctlCpuHalt = $0020;
  D11IoctlPhyClockEnable = $0004;
  D11IoctlPhyReset = $0008;

  { chipcommon.h's struct chipcregs. }
  ChipCommonChipId = $00;
  ChipCommonCapabilities = $04;
  ChipCommonGpioControl = $6C;
  ChipCommonCapabilitiesExtended = $AC;
  ChipCommonEromPointer = $FC;
  ChipCommonSrControl0 = $504;
  ChipCommonSrControl1 = $508;
  ChipCommonPmuControl = $600;
  ChipCommonPmuCapabilities = $604;
  ChipCommonPmuCapabilitiesExtended = $64C;
  ChipCommonChipControlAddress = $650;
  ChipCommonChipControlData = $654;
  ChipCommonRetentionControl = $670;

  ChipIdMask = $0000FFFF;
  ChipRevisionMask = $000F0000;
  ChipRevisionShift = 16;
  ChipTypeMask = $F0000000;
  ChipTypeShift = 28;
  SociSb = 0;
  SociAi = 1;

  CcCapabilityPmu = $10000000;
  PmuCapabilityRevisionMask = $000000FF;
  CcCapabilityExtendedAobPresent = $00000040;
  PmuControlResourceShift = 13;
  PmuControlResourceReload = $2;
  CcSrControl0EnableMask = $1;
  PcapExtendedSrSupportedMask = 1 shl 1;
  PmuRetentionMacPhyDisableMask = 1 shl 26;
  PmuRetentionLogicDisableMask = 1 shl 27;

  { chip.c: the DMP descriptors. }
  DmpDescriptorTypeMask = $0000000F;
  DmpDescriptorEmpty = $00000000;
  DmpDescriptorValid = $00000001;
  DmpDescriptorComponent = $00000001;
  DmpDescriptorMasterPort = $00000003;
  DmpDescriptorAddress = $00000005;
  DmpDescriptorAddressSizeOver32 = $00000008;
  DmpDescriptorEndOfTable = $0000000F;
  DmpComponentPartNumber = $000FFF00;
  DmpComponentPartNumberShift = 8;
  DmpComponentRevision = $FF000000;
  DmpComponentRevisionShift = 24;
  DmpComponentSlaveWrappers = $00F80000;
  DmpComponentSlaveWrappersShift = 19;
  DmpComponentMasterWrappers = $0007C000;
  DmpComponentMasterWrappersShift = 14;
  DmpSlaveAddressBase = $FFFFF000;
  DmpSlaveType = $000000C0;
  DmpSlaveTypeShift = 6;
  DmpSlaveTypeSlave = 0;
  DmpSlaveTypeSlaveWrapper = 2;
  DmpSlaveTypeMasterWrapper = 3;
  DmpSlaveSizeType = $00000030;
  DmpSlaveSizeTypeShift = 4;
  DmpSlaveSize4K = 0;
  DmpSlaveSize8K = 1;
  DmpSlaveSizeDescriptor = 3;

  ArmCr4Capabilities = $04;
  ArmCr4BankIndex = $40;
  ArmCr4BankInformation = $44;
  ArmCr4TcmBankBMask = $F0;
  ArmCr4TcmBankBShift = 4;
  ArmCr4TcmBankAMask = $F;
  ArmCr4BankSizeMask = $7F;
  ArmCr4BankSizeMultiplier = 8192;
  ArmCr4Block1KMask = $200;

  { sbsocramregs. }
  SocramCoreInformation = $00;
  SocramBankIndex = $10;
  SocramBankInformation = $40;
  SocramBankPda = $44;

  InvalidRamBase = $FFFFFFFF;
  MaximumChipMemory = 4 * 1024 * 1024;
  MaximumChipCores = 24;

  { brcm_hw_ids.h, the chips chip.c names. }
  ChipBcm4329 = $4329;
  ChipBcm43241 = $4324;
  ChipBcm4335 = $4335;
  ChipBcm4339 = $4339;
  ChipBcm4345 = $4345;
  ChipBcm43454 = $A9BE;
  ChipBcm43430 = $A9A6;
  ChipBcm4350 = $4350;
  ChipBcm4354 = $4354;
  ChipBcm4355 = $4355;
  ChipBcm4356 = $4356;
  ChipBcm43567 = $AA2F;
  ChipBcm43569 = $AA31;
  ChipBcm43570 = $AA32;
  ChipBcm4358 = $4358;
  ChipBcm4359 = $4359;
  ChipBcm43602 = $AA52;
  ChipBcm4364 = $4364;
  ChipBcm4365 = $4365;
  ChipBcm4366 = $4366;
  ChipBcm43664 = $AA90;
  ChipBcm43666 = $AA92;
  ChipBcm4371 = $4371;
  ChipBcm4377 = $4377;
  ChipBcm4378 = $4378;
  ChipBcm4387 = $4387;
  ChipBcm43751 = $AAE7;
  ChipBcm43752 = $AAE8;
  ChipCypress4373 = $4373;
  ChipCypress43012 = $A804;
  ChipCypress43439 = $A9AF;

type
  { brcmf_buscore_ops. }
  TChipBusOperations = record
    Context: Pointer;
    Read32: function(Context: Pointer; Address: LongWord): LongWord;
    Write32: procedure(Context: Pointer; Address, Value: LongWord);
    { 0, or a negative errno. }
    Prepare: function(Context: Pointer): LongInt;
    Activate: procedure(Context: Pointer; ResetVector: LongWord);
  end;

  TChipCore = record
    Id: Word;
    Revision: Byte;
    Base: LongWord;
    WrapperBase: LongWord;
  end;
  PChipCore = ^TChipCore;

  TBroadcomChip = record
    Bus: TChipBusOperations;
    EnumerationBase: LongWord;
    Chip: LongWord;
    ChipRevision: LongWord;
    SocType: LongWord;
    Name: array[0..15] of Char;
    ChipCommonCapabilities: LongWord;
    ChipCommonCapabilitiesExtended: LongWord;
    PmuRevision: LongWord;
    PmuCapabilities: LongWord;
    RamBase: LongWord;
    RamSize: LongWord;
    SrSize: LongWord;
    CoreCount: Integer;
    Cores: array[0..MaximumChipCores - 1] of TChipCore;
    { Why the attach failed. }
    Failure: PChar;
  end;
  PBroadcomChip = ^TBroadcomChip;

{ brcmf_chip_attach: prepare, recognition (cores, passive, RAM) and
  setup (chipcommon and PMU capabilities); 0 or a negative errno with
  Chip.Failure set. }
function AttachChip(var Chip: TBroadcomChip; const Bus: TChipBusOperations; DeviceId: Word): LongInt;
function FindChipCore(var Chip: TBroadcomChip; Id: Word): PChipCore;
{ brcmf_chip_get_d11core: the Unit'th 802.11 core. }
function FindD11Core(var Chip: TBroadcomChip; UnitNumber: Integer): PChipCore;
function ChipCommonCore(var Chip: TBroadcomChip): PChipCore;
function ChipPmuCore(var Chip: TBroadcomChip): PChipCore;
function ChipCoreIsUp(var Chip: TBroadcomChip; Core: PChipCore): Boolean;
procedure DisableChipCore(var Chip: TBroadcomChip; Core: PChipCore; PreReset, Reset: LongWord);
procedure ResetChipCore(var Chip: TBroadcomChip; Core: PChipCore; PreReset, Reset, PostReset: LongWord);
procedure SetChipPassive(var Chip: TBroadcomChip);
function SetChipActive(var Chip: TBroadcomChip; ResetVector: LongWord): Boolean;
function ChipSaveRestoreCapable(var Chip: TBroadcomChip): Boolean;
{ brcmf_chip_name: "BCM4345/6" (decimal ids above 0xa000 or below
  0x4000). }
procedure FormatChipName(Id, Revision: LongWord; Buffer: PChar; Capacity: Integer);

implementation

uses
  Runtime.Memory,
  BroadcomWireless.Platform;

function Read32(var Chip: TBroadcomChip; Address: LongWord): LongWord; inline;
begin
  Result := Chip.Bus.Read32(Chip.Bus.Context, Address);
end;

procedure Write32(var Chip: TBroadcomChip; Address, Value: LongWord); inline;
begin
  Chip.Bus.Write32(Chip.Bus.Context, Address, Value);
end;

procedure PutText(var Buffer: PChar; var Left: Integer; Text: PChar);
begin
  while (Text^ <> #0) and (Left > 1) do
  begin
    Buffer^ := Text^;
    Inc(Buffer);
    Inc(Text);
    Dec(Left);
  end;
  Buffer^ := #0;
end;

procedure PutNumber(var Buffer: PChar; var Left: Integer; Value: LongWord; Radix: LongWord);
const
  Digits: PChar = '0123456789abcdef';
var
  Text: array[0..11] of Char;
  Index: Integer;
begin
  Index := 11;
  Text[Index] := #0;
  repeat
    Dec(Index);
    Text[Index] := Digits[Value mod Radix];
    Value := Value div Radix;
  until Value = 0;
  PutText(Buffer, Left, @Text[Index]);
end;

procedure FormatChipName(Id, Revision: LongWord; Buffer: PChar; Capacity: Integer);
var
  Left: Integer;
begin
  Left := Capacity;
  PutText(Buffer, Left, 'BCM');
  if (Id > $A000) or (Id < $4000) then
    PutNumber(Buffer, Left, Id, 10)
  else
    PutNumber(Buffer, Left, Id, 16);
  PutText(Buffer, Left, '/');
  PutNumber(Buffer, Left, Revision, 10);
end;

function FindChipCore(var Chip: TBroadcomChip; Id: Word): PChipCore;
var
  Index: Integer;
begin
  for Index := 0 to Chip.CoreCount - 1 do
    if Chip.Cores[Index].Id = Id then
      Exit(@Chip.Cores[Index]);
  Result := nil;
end;

function FindD11Core(var Chip: TBroadcomChip; UnitNumber: Integer): PChipCore;
var
  Index: Integer;
begin
  for Index := 0 to Chip.CoreCount - 1 do
    if Chip.Cores[Index].Id = Core80211 then
    begin
      if UnitNumber = 0 then
        Exit(@Chip.Cores[Index]);
      Dec(UnitNumber);
    end;
  Result := nil;
end;

function ChipCommonCore(var Chip: TBroadcomChip): PChipCore;
begin
  if (Chip.CoreCount > 0) and (Chip.Cores[0].Id = CoreChipCommon) then
    Result := @Chip.Cores[0]
  else
    Result := FindChipCore(Chip, CoreChipCommon);
end;

function ChipPmuCore(var Chip: TBroadcomChip): PChipCore;
var
  Common: PChipCore;
begin
  Common := ChipCommonCore(Chip);
  if (Common^.Revision >= 35) and ((Chip.ChipCommonCapabilitiesExtended and CcCapabilityExtendedAobPresent) <> 0) then
  begin
    Result := FindChipCore(Chip, CorePmu);
    if Result <> nil then
      Exit;
  end;
  Result := Common;
end;

function ChipCoreIsUp(var Chip: TBroadcomChip; Core: PChipCore): Boolean;
var
  Value: LongWord;
begin
  Value := Read32(Chip, Core^.WrapperBase + BcmaIoctl);
  Result := (Value and (BcmaIoctlForceGatedClock or BcmaIoctlClock)) = BcmaIoctlClock;
  Value := Read32(Chip, Core^.WrapperBase + BcmaResetControl);
  Result := Result and ((Value and BcmaResetControlReset) = 0);
end;

{ brcmf_chip_ai_coredisable. SPINWAIT polls without a pause, up to 300
  microseconds. }
procedure DisableChipCore(var Chip: TBroadcomChip; Core: PChipCore; PreReset, Reset: LongWord);
var
  Waited: Integer;
begin
  if (Read32(Chip, Core^.WrapperBase + BcmaResetControl) and BcmaResetControlReset) = 0 then
  begin
    Write32(Chip, Core^.WrapperBase + BcmaIoctl, PreReset or BcmaIoctlForceGatedClock or BcmaIoctlClock);
    Read32(Chip, Core^.WrapperBase + BcmaIoctl);
    Write32(Chip, Core^.WrapperBase + BcmaResetControl, BcmaResetControlReset);
    MicrosecondDelay(10);
    Waited := 0;
    while (Read32(Chip, Core^.WrapperBase + BcmaResetControl) <> BcmaResetControlReset) and (Waited < 300) do
    begin
      MicrosecondDelay(1);
      Inc(Waited);
    end;
  end;
  Write32(Chip, Core^.WrapperBase + BcmaIoctl, Reset or BcmaIoctlForceGatedClock or BcmaIoctlClock);
  Read32(Chip, Core^.WrapperBase + BcmaIoctl);
end;

procedure TakeOutOfReset(var Chip: TBroadcomChip; Core: PChipCore);
var
  Count: Integer;
begin
  Count := 0;
  while (Read32(Chip, Core^.WrapperBase + BcmaResetControl) and BcmaResetControlReset) <> 0 do
  begin
    Write32(Chip, Core^.WrapperBase + BcmaResetControl, 0);
    Inc(Count);
    if Count > 50 then
      Break;
    MicrosecondDelay(40);
  end;
end;

{ brcmf_chip_ai_resetcore: both 802.11 cores together on chips with
  two. }
procedure ResetChipCore(var Chip: TBroadcomChip; Core: PChipCore; PreReset, Reset, PostReset: LongWord);
var
  Second: PChipCore;
begin
  Second := nil;
  if Core^.Id = Core80211 then
    Second := FindD11Core(Chip, 1);
  DisableChipCore(Chip, Core, PreReset, Reset);
  if Second <> nil then
    DisableChipCore(Chip, Second, PreReset, Reset);
  TakeOutOfReset(Chip, Core);
  if Second <> nil then
    TakeOutOfReset(Chip, Second);
  Write32(Chip, Core^.WrapperBase + BcmaIoctl, PostReset or BcmaIoctlClock);
  Read32(Chip, Core^.WrapperBase + BcmaIoctl);
  if Second <> nil then
  begin
    Write32(Chip, Second^.WrapperBase + BcmaIoctl, PostReset or BcmaIoctlClock);
    Read32(Chip, Second^.WrapperBase + BcmaIoctl);
  end;
end;

{ brcmf_chip_disable_arm. }
procedure DisableArm(var Chip: TBroadcomChip; Id: Word);
var
  Core: PChipCore;
  Value: LongWord;
begin
  Core := FindChipCore(Chip, Id);
  if Core = nil then
    Exit;
  case Id of
    CoreArmCm3:
      DisableChipCore(Chip, Core, 0, 0);
    CoreArmCr4, CoreArmCa7:
      begin
        Value := Read32(Chip, Core^.WrapperBase + BcmaIoctl) and ArmCr4IoctlCpuHalt;
        ResetChipCore(Chip, Core, Value, ArmCr4IoctlCpuHalt, ArmCr4IoctlCpuHalt);
      end;
  end;
end;

procedure SetChipPassive(var Chip: TBroadcomChip);
var
  Core: PChipCore;
  UnitNumber: Integer;
begin
  if FindChipCore(Chip, CoreArmCr4) <> nil then
  begin
    DisableArm(Chip, CoreArmCr4);
    UnitNumber := 0;
    Core := FindD11Core(Chip, UnitNumber);
    while Core <> nil do
    begin
      DisableChipCore(Chip, Core, D11IoctlPhyReset or D11IoctlPhyClockEnable, D11IoctlPhyClockEnable);
      Inc(UnitNumber);
      Core := FindD11Core(Chip, UnitNumber);
    end;
  end
  else if FindChipCore(Chip, CoreArmCa7) <> nil then
  begin
    DisableArm(Chip, CoreArmCa7);
    Core := FindChipCore(Chip, Core80211);
    if Core <> nil then
      ResetChipCore(Chip, Core, D11IoctlPhyReset or D11IoctlPhyClockEnable, D11IoctlPhyClockEnable,
        D11IoctlPhyClockEnable);
  end
  else if FindChipCore(Chip, CoreArmCm3) <> nil then
  begin
    DisableArm(Chip, CoreArmCm3);
    Core := FindChipCore(Chip, Core80211);
    if Core <> nil then
      ResetChipCore(Chip, Core, D11IoctlPhyReset or D11IoctlPhyClockEnable, D11IoctlPhyClockEnable,
        D11IoctlPhyClockEnable);
    Core := FindChipCore(Chip, CoreInternalMemory);
    if Core <> nil then
    begin
      ResetChipCore(Chip, Core, 0, 0, 0);
      if (Chip.Chip = ChipBcm43430) or (Chip.Chip = ChipCypress43439) then
      begin
        Write32(Chip, Core^.Base + SocramBankIndex, 3);
        Write32(Chip, Core^.Base + SocramBankPda, 0);
      end;
    end;
  end;
end;

function SetChipActive(var Chip: TBroadcomChip; ResetVector: LongWord): Boolean;
var
  Core: PChipCore;
begin
  Result := False;
  Core := FindChipCore(Chip, CoreArmCr4);
  if Core = nil then
    Core := FindChipCore(Chip, CoreArmCa7);
  if Core <> nil then
  begin
    Chip.Bus.Activate(Chip.Bus.Context, ResetVector);
    ResetChipCore(Chip, Core, ArmCr4IoctlCpuHalt, 0, 0);
    Exit(True);
  end;
  Core := FindChipCore(Chip, CoreArmCm3);
  if Core = nil then
    Exit;
  if not ChipCoreIsUp(Chip, FindChipCore(Chip, CoreInternalMemory)) then
    Exit;
  Chip.Bus.Activate(Chip.Bus.Context, 0);
  ResetChipCore(Chip, Core, 0, 0, 0);
  Result := True;
end;

function NextDescriptor(var Chip: TBroadcomChip; var Address: LongWord; out Kind: Byte): LongWord;
begin
  Result := Read32(Chip, Address);
  Inc(Address, 4);
  Kind := Result and DmpDescriptorTypeMask;
  if (Kind and not DmpDescriptorAddressSizeOver32) = DmpDescriptorAddress then
    Kind := DmpDescriptorAddress;
end;

{ brcmf_chip_dmp_get_regaddr: 0, or below 0 when the component has no
  wrapper this way. }
function ReadRegionAddresses(var Chip: TBroadcomChip; var Address: LongWord; out RegisterBase,
  WrapperBase: LongWord): LongInt;
var
  Value: LongWord;
  Kind, WrapperType, SizeType, SlaveType: Byte;
begin
  RegisterBase := 0;
  WrapperBase := 0;
  NextDescriptor(Chip, Address, Kind);
  if Kind = DmpDescriptorMasterPort then
    WrapperType := DmpSlaveTypeMasterWrapper
  else if Kind = DmpDescriptorAddress then
  begin
    Dec(Address, 4);
    WrapperType := DmpSlaveTypeSlaveWrapper;
  end
  else
  begin
    Dec(Address, 4);
    Exit(-84);
  end;
  repeat
    repeat
      Value := NextDescriptor(Chip, Address, Kind);
      if Kind = DmpDescriptorEndOfTable then
      begin
        Dec(Address, 4);
        Exit(-14);
      end;
    until (Kind = DmpDescriptorAddress) or (Kind = DmpDescriptorComponent);
    if Kind = DmpDescriptorComponent then
    begin
      Dec(Address, 4);
      Exit(0);
    end;
    { The upper 32 bits of the address skipped. }
    if (Value and DmpDescriptorAddressSizeOver32) <> 0 then
      NextDescriptor(Chip, Address, Kind);
    SizeType := (Value and DmpSlaveSizeType) shr DmpSlaveSizeTypeShift;
    if SizeType = DmpSlaveSizeDescriptor then
    begin
      { The size descriptor, and its upper half if present. }
      if (NextDescriptor(Chip, Address, Kind) and DmpDescriptorAddressSizeOver32) <> 0 then
        NextDescriptor(Chip, Address, Kind);
    end;
    if (SizeType <> DmpSlaveSize4K) and (SizeType <> DmpSlaveSize8K) then
      Continue;
    SlaveType := (Value and DmpSlaveType) shr DmpSlaveTypeShift;
    if (RegisterBase = 0) and (SlaveType = DmpSlaveTypeSlave) then
      RegisterBase := Value and DmpSlaveAddressBase;
    if (WrapperBase = 0) and (SlaveType = WrapperType) then
      WrapperBase := Value and DmpSlaveAddressBase;
  until (RegisterBase <> 0) and (WrapperBase <> 0);
  Result := 0;
end;

function AddCore(var Chip: TBroadcomChip; Id: Word; Base, Wrapper: LongWord; Revision: Byte): Boolean;
begin
  if Chip.CoreCount >= MaximumChipCores then
    Exit(False);
  Chip.Cores[Chip.CoreCount].Id := Id;
  Chip.Cores[Chip.CoreCount].Base := Base;
  Chip.Cores[Chip.CoreCount].WrapperBase := Wrapper;
  Chip.Cores[Chip.CoreCount].Revision := Revision;
  Inc(Chip.CoreCount);
  Result := True;
end;

{ brcmf_chip_dmp_erom_scan. }
function ScanEnumerationRom(var Chip: TBroadcomChip): LongInt;
var
  Address, Value, Base, Wrapper: LongWord;
  Kind: Byte;
  Id: Word;
  MasterWrappers, SlaveWrappers, Revision: Byte;
begin
  Address := Read32(Chip, Chip.EnumerationBase + ChipCommonEromPointer);
  Kind := 0;
  while Kind <> DmpDescriptorEndOfTable do
  begin
    Value := NextDescriptor(Chip, Address, Kind);
    if (Value and DmpDescriptorValid) = 0 then
      Continue;
    if Kind = DmpDescriptorEmpty then
      Continue;
    if Kind <> DmpDescriptorComponent then
      Continue;
    Id := (Value and DmpComponentPartNumber) shr DmpComponentPartNumberShift;
    Value := NextDescriptor(Chip, Address, Kind);
    if (Value and DmpDescriptorTypeMask) <> DmpDescriptorComponent then
      Exit(-14);
    MasterWrappers := (Value and DmpComponentMasterWrappers) shr DmpComponentMasterWrappersShift;
    SlaveWrappers := (Value and DmpComponentSlaveWrappers) shr DmpComponentSlaveWrappersShift;
    Revision := (Value and DmpComponentRevision) shr DmpComponentRevisionShift;
    if (MasterWrappers + SlaveWrappers = 0) and (Id <> CorePmu) and (Id <> CoreGci) then
      Continue;
    if ReadRegionAddresses(Chip, Address, Base, Wrapper) <> 0 then
      Continue;
    if not AddCore(Chip, Id, Base, Wrapper, Revision) then
      Exit(-12);
  end;
  Result := 0;
end;

function CoresCheck(var Chip: TBroadcomChip): LongInt;
var
  Index: Integer;
  NeedSocram, HasSocram, CpuFound: Boolean;
begin
  NeedSocram := False;
  HasSocram := False;
  CpuFound := False;
  for Index := 0 to Chip.CoreCount - 1 do
    case Chip.Cores[Index].Id of
      CoreArmCm3:
        begin
          CpuFound := True;
          NeedSocram := True;
        end;
      CoreInternalMemory:
        HasSocram := True;
      CoreArmCr4, CoreArmCa7:
        CpuFound := True;
    end;
  if not CpuFound then
  begin
    Chip.Failure := 'CPU core not detected';
    Exit(-6);
  end;
  if NeedSocram and not HasSocram then
  begin
    Chip.Failure := 'RAM core not provided with ARM CM3 core';
    Exit(-19);
  end;
  Result := 0;
end;

function TcmRamSize(var Chip: TBroadcomChip; Core: PChipCore): LongWord;
var
  Capabilities, Banks, Index, Information, BlockSize: LongWord;
begin
  Result := 0;
  Capabilities := Read32(Chip, Core^.Base + ArmCr4Capabilities);
  Banks := ((Capabilities and ArmCr4TcmBankAMask)) + ((Capabilities and ArmCr4TcmBankBMask) shr ArmCr4TcmBankBShift);
  Index := 0;
  while Index < Banks do
  begin
    Write32(Chip, Core^.Base + ArmCr4BankIndex, Index);
    Information := Read32(Chip, Core^.Base + ArmCr4BankInformation);
    BlockSize := ArmCr4BankSizeMultiplier;
    if (Information and ArmCr4Block1KMask) <> 0 then
      BlockSize := BlockSize shr 3;
    Inc(Result, ((Information and ArmCr4BankSizeMask) + 1) * BlockSize);
    Inc(Index);
  end;
end;

{ brcmf_chip_tcm_rambase. }
function TcmRamBase(var Chip: TBroadcomChip): LongWord;
begin
  case Chip.Chip of
    ChipBcm4345, ChipBcm43454:
      Result := $198000;
    ChipBcm4335, ChipBcm4339, ChipBcm4350, ChipBcm4354, ChipBcm4356, ChipBcm43567, ChipBcm43569, ChipBcm43570,
    ChipBcm4358, ChipBcm43602, ChipBcm4371:
      Result := $180000;
    ChipBcm43751, ChipBcm43752, ChipBcm4377, ChipBcm4378, ChipBcm4387:
      Result := $170000;
    ChipBcm4359, ChipBcm4365, ChipBcm4366, ChipBcm43664, ChipBcm43666:
      Result := $200000;
    ChipBcm4355:
      if Chip.ChipRevision < 9 then
        Result := $180000
      else
        Result := $160000;
    ChipBcm4364, ChipCypress4373:
      Result := $160000;
    ChipCypress43012:
      Result := $352000;
  else
    Result := InvalidRamBase;
  end;
end;

function ReadRamInformation(var Chip: TBroadcomChip): LongInt;
var
  Core: PChipCore;
begin
  Core := FindChipCore(Chip, CoreArmCr4);
  if Core <> nil then
  begin
    Chip.RamSize := TcmRamSize(Chip, Core);
    Chip.RamBase := TcmRamBase(Chip);
    if Chip.RamBase = InvalidRamBase then
    begin
      Chip.Failure := 'RAM base not provided with ARM CR4 core';
      Exit(-22);
    end;
  end
  else
  begin
    Core := FindChipCore(Chip, CoreSystemMemory);
    if Core <> nil then
    begin
      { brcmf_chip_sysmem_ramsize is not ported (no SDIO chip of the
        Raspberry Pis has a CA7). }
      Chip.Failure := 'the CA7 chips'' sysmem is not supported';
      Exit(-19);
    end
    else
    begin
      Core := FindChipCore(Chip, CoreInternalMemory);
      if Core = nil then
      begin
        Chip.Failure := 'No memory cores found';
        Exit(-12);
      end;
      { brcmf_chip_socram_ramsize is not ported (the CM3 chips: the
        BCM43430 of the Pi 3 and Zero 2 W). }
      Chip.Failure := 'the CM3 chips'' socram is not supported';
      Exit(-19);
    end;
  end;
  if Chip.RamSize = 0 then
  begin
    Chip.Failure := 'RAM size is undetermined';
    Exit(-12);
  end;
  if Chip.RamSize > MaximumChipMemory then
  begin
    Chip.Failure := 'RAM size is incorrect';
    Exit(-12);
  end;
  Result := 0;
end;

function Recognize(var Chip: TBroadcomChip): LongInt;
var
  Value: LongWord;
begin
  Value := Read32(Chip, Chip.EnumerationBase + ChipCommonChipId);
  if Value = $FFFFFFFF then
  begin
    Chip.Failure := 'MMIO read failed';
    Exit(-19);
  end;
  Chip.Chip := Value and ChipIdMask;
  Chip.ChipRevision := (Value and ChipRevisionMask) shr ChipRevisionShift;
  Chip.SocType := (Value and ChipTypeMask) shr ChipTypeShift;
  FormatChipName(Chip.Chip, Chip.ChipRevision, @Chip.Name[0], SizeOf(Chip.Name));
  if Chip.SocType = SociSb then
  begin
    Chip.Failure := 'SB chip is not supported';
    Exit(-19);
  end;
  if Chip.SocType <> SociAi then
  begin
    Chip.Failure := 'chip backplane type is not supported';
    Exit(-19);
  end;
  ScanEnumerationRom(Chip);
  Result := CoresCheck(Chip);
  if Result <> 0 then
    Exit;
  SetChipPassive(Chip);
  Result := ReadRamInformation(Chip);
end;

function AttachChip(var Chip: TBroadcomChip; const Bus: TChipBusOperations; DeviceId: Word): LongInt;
var
  Common, Pmu: PChipCore;
  Value: LongWord;
begin
  ZeroMemory(@Chip, SizeOf(Chip));
  Chip.Bus := Bus;
  Chip.EnumerationBase := SiEnumBaseDefault;
  Result := Bus.Prepare(Bus.Context);
  if Result < 0 then
  begin
    Chip.Failure := 'the bus could not reach the backplane (no ALP clock)';
    Exit;
  end;
  Result := Recognize(Chip);
  if Result < 0 then
    Exit;
  Common := ChipCommonCore(Chip);
  Chip.ChipCommonCapabilities := Read32(Chip, Common^.Base + ChipCommonCapabilities);
  Chip.ChipCommonCapabilitiesExtended := Read32(Chip, Common^.Base + ChipCommonCapabilitiesExtended);
  Pmu := ChipPmuCore(Chip);
  if (Chip.ChipCommonCapabilities and CcCapabilityPmu) <> 0 then
  begin
    Value := Read32(Chip, Pmu^.Base + ChipCommonPmuCapabilities);
    Chip.PmuRevision := Value and PmuCapabilityRevisionMask;
    Chip.PmuCapabilities := Value;
  end;
  Result := 0;
end;

{ brcmf_chip_sr_capable. }
function ChipSaveRestoreCapable(var Chip: TBroadcomChip): Boolean;
var
  Pmu: PChipCore;
  Base, Mask, Value: LongWord;
begin
  Result := False;
  if Chip.PmuRevision < 17 then
    Exit;
  Pmu := ChipPmuCore(Chip);
  Base := ChipCommonCore(Chip)^.Base;
  Mask := $FFFFFFFF;
  case Chip.Chip of
    ChipBcm4354, ChipBcm4356, ChipBcm4345, ChipBcm43454, ChipBcm43241, ChipBcm4335, ChipBcm4339:
      begin
        if (Chip.Chip = ChipBcm4354) or (Chip.Chip = ChipBcm4356) or (Chip.Chip = ChipBcm4345) or
          (Chip.Chip = ChipBcm43454) then
          Mask := 1 shl 2;
        Write32(Chip, Pmu^.Base + ChipCommonChipControlAddress, 3);
        Value := Read32(Chip, Pmu^.Base + ChipCommonChipControlData);
        Result := (Value and Mask) <> 0;
      end;
    ChipBcm43430, ChipCypress43439:
      Result := Read32(Chip, Base + ChipCommonSrControl1) <> 0;
    ChipBcm4355, ChipCypress4373:
      Result := (Read32(Chip, Base + ChipCommonSrControl0) and CcSrControl0EnableMask) <> 0;
    ChipBcm4359, ChipBcm43751, ChipBcm43752, ChipCypress43012:
      begin
        Value := Read32(Chip, Pmu^.Base + ChipCommonRetentionControl);
        Result := (Value and (PmuRetentionMacPhyDisableMask or PmuRetentionLogicDisableMask)) = 0;
      end;
  else
    begin
      Value := Read32(Chip, Pmu^.Base + ChipCommonPmuCapabilitiesExtended);
      if (Value and PcapExtendedSrSupportedMask) = 0 then
        Exit;
      Value := Read32(Chip, Pmu^.Base + ChipCommonRetentionControl);
      Result := (Value and (PmuRetentionMacPhyDisableMask or PmuRetentionLogicDisableMask)) = 0;
    end;
  end;
end;

end.
