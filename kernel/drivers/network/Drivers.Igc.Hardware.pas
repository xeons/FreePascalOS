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
  Intel I225 and I226 Ethernet (Linux 7.3.7's drivers/net/ethernet/
  intel/igc): struct igc_hw and its parts (igc_hw.h), the register
  access (igc_regs.h's rd32, wr32, wrfl and the array forms, igc_main.c's
  igc_rd32 with its "PCIe link lost" check), the hardware semaphore and
  the software/firmware sync (igc_i225.c), and the NVM: EERD reads
  (igc_nvm.c), the shadow RAM reads and writes, the checksum and the
  flash update of the parts with a flash (igc_i225.c).

  Pure: every register access and every wait goes through the
  TIgcAccess routines, so the code runs against the device in
  Drivers.Igc and against a replay of Linux's own accesses in make
  igc-replay-test. Each routine is the Linux function its comment
  names, with the same accesses and waits in the same order; errors are
  Linux's (0, or a negated IGC_ERR_* value).
}
unit Drivers.Igc.Hardware;

{$mode objfpc}
{$pointermath on}

interface

uses
  Drivers.Igc.Registers;

type
  { How Linux waits: udelay, mdelay (busy), usleep_range, msleep. }
  TIgcWaitKind = (IgcWaitMicroseconds, IgcWaitMilliseconds, IgcWaitSleepRange, IgcWaitSleepMilliseconds);

  TIgcAccess = record
    Context: Pointer;
    Read: function(Context: Pointer; Offset: LongWord): LongWord;
    Write: procedure(Context: Pointer; Offset: LongWord; Value: LongWord);
    { Minimum is the udelay, mdelay or msleep argument; usleep_range's
      two. }
    Wait: procedure(Context: Pointer; Kind: TIgcWaitKind; Minimum, Maximum: LongWord);
  end;

  { enum igc_fc_mode. }
  TIgcFlowControlMode = (IgcFcNone = 0, IgcFcRxPause = 1, IgcFcTxPause = 2, IgcFcFull = 3,
    IgcFcDefault = $FF);

  { enum igc_forced_speed_duplex. }
  TIgcForcedSpeedDuplex = (IgcForced10H, IgcForced10F, IgcForced100H, IgcForced100F);

  { Which NVM read routine nvm.ops.read is (igc_init_nvm_params_i225). }
  TIgcNvmRead = (IgcNvmReadEerd, IgcNvmReadShadowRam);

  { struct igc_mac_info. }
  TIgcMacInfo = record
    Address: array[0..5] of Byte;
    PermanentAddress: array[0..5] of Byte;
    IsI225: Boolean;
    McFilterType: LongWord;
    MtaRegisterCount: Word;
    UtaRegisterCount: Word;
    MtaShadow: array[0..MaxMtaReg - 1] of LongWord;
    RarEntryCount: Word;
    AsfFirmwarePresent: Boolean;
    ArcSubsystemValid: Boolean;
    GetLinkStatus: Boolean;
    AutonegEnabled: Boolean;
    ForcedSpeedDuplex: TIgcForcedSpeedDuplex;
  end;

  { struct igc_fc_info. }
  TIgcFlowControlInfo = record
    HighWater: LongWord;
    LowWater: LongWord;
    PauseTime: Word;
    SendXon: Boolean;
    StrictIeee: Boolean;
    CurrentMode: TIgcFlowControlMode;
    RequestedMode: TIgcFlowControlMode;
  end;

  { struct igc_nvm_info, with the choice of nvm.ops. }
  TIgcNvmInfo = record
    WordSize: Word;
    DelayMicroseconds: Word;
    AddressBits: Word;
    OpcodeBits: Word;
    PageSize: Word;
    HasFlash: Boolean;
    ReadRoutine: TIgcNvmRead;
  end;

  { struct igc_phy_info. }
  TIgcPhyInfo = record
    Address: LongWord;
    Id: LongWord;
    ResetDelayMicroseconds: LongWord;
    Revision: LongWord;
    AutonegAdvertised: Word;
    AutonegMask: Word;
    SpeedDowngraded: Boolean;
    AutonegWaitToComplete: Boolean;
  end;

  PIgcHardware = ^TIgcHardware;
  { struct igc_hw (dev_spec._base folded in). }
  TIgcHardware = record
    Access: TIgcAccess;
    { igc_rd32 found the device gone (hw->hw_addr set to NULL): no
      register is written any more and every read answers all ones. }
    Removed: Boolean;
    Mac: TIgcMacInfo;
    FlowControl: TIgcFlowControlInfo;
    Nvm: TIgcNvmInfo;
    Phy: TIgcPhyInfo;
    BusFunction: Word;
    PciCommandWord: Word;
    ClearSemaphoreOnce: Boolean;
    EeeEnable: Boolean;
    DeviceId: Word;
    SubsystemVendorId: Word;
    SubsystemDeviceId: Word;
    VendorId: Word;
    RevisionId: Byte;
  end;

{ igc_rd32, wr32, wrfl, array_rd32 and array_wr32. }
function IgcRead(var Hardware: TIgcHardware; Offset: LongWord): LongWord;
procedure IgcWrite(var Hardware: TIgcHardware; Offset: LongWord; Value: LongWord);
procedure IgcFlush(var Hardware: TIgcHardware);
function IgcReadArray(var Hardware: TIgcHardware; Offset, Index: LongWord): LongWord;
procedure IgcWriteArray(var Hardware: TIgcHardware; Offset, Index: LongWord; Value: LongWord);
procedure IgcWait(var Hardware: TIgcHardware; Kind: TIgcWaitKind; Minimum: LongWord; Maximum: LongWord = 0);

{ igc_put_hw_semaphore (igc_mac.c). }
procedure IgcPutHardwareSemaphore(var Hardware: TIgcHardware);
{ igc_acquire_swfw_sync_i225, igc_release_swfw_sync_i225. }
function IgcAcquireSwFwSync(var Hardware: TIgcHardware; Mask: Word): LongInt;
procedure IgcReleaseSwFwSync(var Hardware: TIgcHardware; Mask: Word);

{ igc_read_nvm_eerd. }
function IgcReadNvmEerd(var Hardware: TIgcHardware; Offset, Words: Word; Data: PWord): LongInt;
{ nvm.ops.read: igc_read_nvm_srrd_i225 with a flash, else
  igc_read_nvm_eerd. }
function IgcReadNvm(var Hardware: TIgcHardware; Offset, Words: Word; Data: PWord): LongInt;
{ nvm.ops.write (igc_write_nvm_srwr_i225; parts with a flash only). }
function IgcWriteNvm(var Hardware: TIgcHardware; Offset, Words: Word; Data: PWord): LongInt;
{ nvm.ops.validate (igc_validate_nvm_checksum_i225), nvm.ops.update
  (igc_update_nvm_checksum_i225): parts with a flash only. }
function IgcValidateNvmChecksum(var Hardware: TIgcHardware): LongInt;
function IgcUpdateNvmChecksum(var Hardware: TIgcHardware): LongInt;
{ igc_get_flash_presence_i225. }
function IgcFlashIsPresent(var Hardware: TIgcHardware): Boolean;
{ igc_init_nvm_params_i225 (nvm.ops chosen by the flash's presence). }
procedure IgcInitializeNvmParametersI225(var Hardware: TIgcHardware);
{ igc_read_mac_addr (igc_nvm.c). }
function IgcReadMacAddress(var Hardware: TIgcHardware): LongInt;

implementation

{ --- Register access -------------------------------------------------------- }

function IgcRead(var Hardware: TIgcHardware; Offset: LongWord): LongWord;
begin
  if Hardware.Removed then
    Exit($FFFFFFFF);
  Result := Hardware.Access.Read(Hardware.Access.Context, Offset);
  { igc_rd32: all ones from the register and from CTRL (offset 0) is a
    link that is gone. }
  if (Result = $FFFFFFFF) and ((Offset = 0) or (Hardware.Access.Read(Hardware.Access.Context, 0) = $FFFFFFFF)) then
    Hardware.Removed := True;
end;

procedure IgcWrite(var Hardware: TIgcHardware; Offset: LongWord; Value: LongWord);
begin
  if not Hardware.Removed then
    Hardware.Access.Write(Hardware.Access.Context, Offset, Value);
end;

procedure IgcFlush(var Hardware: TIgcHardware);
begin
  IgcRead(Hardware, IgcStatus);
end;

function IgcReadArray(var Hardware: TIgcHardware; Offset, Index: LongWord): LongWord;
begin
  Result := IgcRead(Hardware, Offset + (Index shl 2));
end;

procedure IgcWriteArray(var Hardware: TIgcHardware; Offset, Index: LongWord; Value: LongWord);
begin
  IgcWrite(Hardware, Offset + (Index shl 2), Value);
end;

procedure IgcWait(var Hardware: TIgcHardware; Kind: TIgcWaitKind; Minimum: LongWord; Maximum: LongWord);
begin
  Hardware.Access.Wait(Hardware.Access.Context, Kind, Minimum, Maximum);
end;

{ --- The semaphores (igc_i225.c) -------------------------------------------- }

procedure IgcPutHardwareSemaphore(var Hardware: TIgcHardware);
var
  Swsm: LongWord;
begin
  Swsm := IgcRead(Hardware, IgcSwsm);
  Swsm := Swsm and not (IgcSwsmSmbi or IgcSwsmSwesmbi);
  IgcWrite(Hardware, IgcSwsm, Swsm);
end;

{ igc_get_hw_semaphore_i225. }
function GetHardwareSemaphore(var Hardware: TIgcHardware): LongInt;
var
  Timeout: LongInt;
  Index: LongInt;
  Swsm: LongWord;
begin
  Timeout := Hardware.Nvm.WordSize + 1;
  Index := 0;
  { Get the SW semaphore. }
  while Index < Timeout do
  begin
    Swsm := IgcRead(Hardware, IgcSwsm);
    if (Swsm and IgcSwsmSmbi) = 0 then
      Break;
    IgcWait(Hardware, IgcWaitSleepRange, 500, 600);
    Inc(Index);
  end;
  if Index = Timeout then
  begin
    { In rare circumstances, the SW semaphore may already be held
      unintentionally. Clear the semaphore once before giving up. }
    if Hardware.ClearSemaphoreOnce then
    begin
      Hardware.ClearSemaphoreOnce := False;
      IgcPutHardwareSemaphore(Hardware);
      Index := 0;
      while Index < Timeout do
      begin
        Swsm := IgcRead(Hardware, IgcSwsm);
        if (Swsm and IgcSwsmSmbi) = 0 then
          Break;
        IgcWait(Hardware, IgcWaitSleepRange, 500, 600);
        Inc(Index);
      end;
    end;
    { If we do not have the semaphore here, we have to give up. }
    if Index = Timeout then
      Exit(-IgcErrNvm);
  end;
  { Get the FW semaphore. }
  Index := 0;
  while Index < Timeout do
  begin
    Swsm := IgcRead(Hardware, IgcSwsm);
    IgcWrite(Hardware, IgcSwsm, Swsm or IgcSwsmSwesmbi);
    { Semaphore acquired if bit latched. }
    if (IgcRead(Hardware, IgcSwsm) and IgcSwsmSwesmbi) <> 0 then
      Break;
    IgcWait(Hardware, IgcWaitSleepRange, 500, 600);
    Inc(Index);
  end;
  if Index = Timeout then
  begin
    { Release semaphores. }
    IgcPutHardwareSemaphore(Hardware);
    Exit(-IgcErrNvm);
  end;
  Result := 0;
end;

function IgcAcquireSwFwSync(var Hardware: TIgcHardware; Mask: Word): LongInt;
const
  Timeout = 200;
var
  Index: LongInt;
  FirmwareMask: LongWord;
  SoftwareMask: LongWord;
  SwFwSync: LongWord;
begin
  Index := 0;
  FirmwareMask := LongWord(Mask) shl 16;
  SoftwareMask := Mask;
  SwFwSync := 0;
  while Index < Timeout do
  begin
    if GetHardwareSemaphore(Hardware) <> 0 then
      Exit(-IgcErrSwfwSync);
    SwFwSync := IgcRead(Hardware, IgcSwFwSync);
    if (SwFwSync and (FirmwareMask or SoftwareMask)) = 0 then
      Break;
    { Firmware currently using resource (fwmask). }
    IgcPutHardwareSemaphore(Hardware);
    IgcWait(Hardware, IgcWaitMilliseconds, 5);
    Inc(Index);
  end;
  if Index = Timeout then
    Exit(-IgcErrSwfwSync);
  SwFwSync := SwFwSync or SoftwareMask;
  IgcWrite(Hardware, IgcSwFwSync, SwFwSync);
  IgcPutHardwareSemaphore(Hardware);
  Result := 0;
end;

procedure IgcReleaseSwFwSync(var Hardware: TIgcHardware; Mask: Word);
var
  SwFwSync: LongWord;
begin
  if GetHardwareSemaphore(Hardware) <> 0 then
    Exit;
  SwFwSync := IgcRead(Hardware, IgcSwFwSync);
  SwFwSync := SwFwSync and not LongWord(Mask);
  IgcWrite(Hardware, IgcSwFwSync, SwFwSync);
  IgcPutHardwareSemaphore(Hardware);
end;

{ igc_acquire_nvm_i225, igc_release_nvm_i225. }
function AcquireNvm(var Hardware: TIgcHardware): LongInt;
begin
  Result := IgcAcquireSwFwSync(Hardware, IgcSwfwEepSm);
end;

procedure ReleaseNvm(var Hardware: TIgcHardware);
begin
  IgcReleaseSwFwSync(Hardware, IgcSwfwEepSm);
end;

{ --- The NVM (igc_nvm.c, igc_i225.c) ----------------------------------------- }

{ igc_poll_eerd_eewr_done. }
function PollEerdEewrDone(var Hardware: TIgcHardware; Register: LongWord): LongInt;
const
  Attempts = 100000;
var
  Index: Integer;
  Value: LongWord;
begin
  Result := -IgcErrNvm;
  for Index := 0 to Attempts - 1 do
  begin
    if Register = IgcNvmPollRead then
      Value := IgcRead(Hardware, IgcEerd)
    else
      Value := IgcRead(Hardware, IgcEewr);
    if (Value and IgcNvmRwRegDone) <> 0 then
      Exit(0);
    IgcWait(Hardware, IgcWaitMicroseconds, 5);
  end;
end;

function IgcReadNvmEerd(var Hardware: TIgcHardware; Offset, Words: Word; Data: PWord): LongInt;
var
  Index: Integer;
  Eerd: LongWord;
begin
  Result := 0;
  { A check for invalid values: offset too large, too many words, and
    not enough words. }
  if (Offset >= Hardware.Nvm.WordSize) or (Words > (Hardware.Nvm.WordSize - Offset)) or (Words = 0) then
    Exit(-IgcErrNvm);
  for Index := 0 to Integer(Words) - 1 do
  begin
    Eerd := ((Offset + Index) shl IgcNvmRwAddrShift) + IgcNvmRwRegStart;
    IgcWrite(Hardware, IgcEerd, Eerd);
    Result := PollEerdEewrDone(Hardware, IgcNvmPollRead);
    if Result <> 0 then
      Break;
    Data[Index] := Word(IgcRead(Hardware, IgcEerd) shr IgcNvmRwRegData);
  end;
end;

{ igc_read_nvm_srrd_i225: EERD reads of at most IGC_EERD_EEWR_MAX_COUNT
  words, each under the NVM's sync. }
function ReadNvmShadowRam(var Hardware: TIgcHardware; Offset, Words: Word; Data: PWord): LongInt;
var
  Index: LongWord;
  Count: Word;
begin
  Result := 0;
  Index := 0;
  while Index < Words do
  begin
    if (Words - Index) div IgcEerdEewrMaxCount > 0 then
      Count := IgcEerdEewrMaxCount
    else
      Count := Words - Index;
    Result := AcquireNvm(Hardware);
    if Result <> 0 then
      Break;
    Result := IgcReadNvmEerd(Hardware, Offset, Count, Data + Index);
    ReleaseNvm(Hardware);
    if Result <> 0 then
      Break;
    Inc(Index, IgcEerdEewrMaxCount);
  end;
end;

function IgcReadNvm(var Hardware: TIgcHardware; Offset, Words: Word; Data: PWord): LongInt;
begin
  if Hardware.Nvm.ReadRoutine = IgcNvmReadShadowRam then
    Result := ReadNvmShadowRam(Hardware, Offset, Words, Data)
  else
    Result := IgcReadNvmEerd(Hardware, Offset, Words, Data);
end;

{ igc_write_nvm_srwr. }
function WriteNvmSrwr(var Hardware: TIgcHardware; Offset, Words: Word; Data: PWord): LongInt;
const
  Attempts = 100000;
var
  Index: Integer;
  Attempt: Integer;
  Eewr: LongWord;
begin
  Result := -IgcErrNvm;
  if (Offset >= Hardware.Nvm.WordSize) or (Words > (Hardware.Nvm.WordSize - Offset)) or (Words = 0) then
    Exit;
  for Index := 0 to Integer(Words) - 1 do
  begin
    Result := -IgcErrNvm;
    Eewr := ((Offset + Index) shl IgcNvmRwAddrShift) or (LongWord(Data[Index]) shl IgcNvmRwRegData) or
      IgcNvmRwRegStart;
    IgcWrite(Hardware, IgcSrwr, Eewr);
    for Attempt := 0 to Attempts - 1 do
    begin
      if (IgcNvmRwRegDone and IgcRead(Hardware, IgcSrwr)) <> 0 then
      begin
        Result := 0;
        Break;
      end;
      IgcWait(Hardware, IgcWaitMicroseconds, 5);
    end;
    if Result <> 0 then
      Break;
  end;
end;

function IgcWriteNvm(var Hardware: TIgcHardware; Offset, Words: Word; Data: PWord): LongInt;
var
  Index: LongWord;
  Count: Word;
begin
  if not Hardware.Nvm.HasFlash then
    Exit(-IgcErrNvm);
  Result := 0;
  Index := 0;
  while Index < Words do
  begin
    if (Words - Index) div IgcEerdEewrMaxCount > 0 then
      Count := IgcEerdEewrMaxCount
    else
      Count := Words - Index;
    Result := AcquireNvm(Hardware);
    if Result <> 0 then
      Break;
    Result := WriteNvmSrwr(Hardware, Offset, Count, Data + Index);
    ReleaseNvm(Hardware);
    if Result <> 0 then
      Break;
    Inc(Index, IgcEerdEewrMaxCount);
  end;
end;

{ igc_validate_nvm_checksum (igc_nvm.c), through nvm.ops.read. }
function ValidateNvmChecksum(var Hardware: TIgcHardware): LongInt;
var
  Checksum: Word;
  Index: Word;
  NvmData: Word;
begin
  Checksum := 0;
  for Index := 0 to NvmChecksumReg do
  begin
    Result := IgcReadNvm(Hardware, Index, 1, @NvmData);
    if Result <> 0 then
      Exit;
    Checksum := Word(Checksum + NvmData);
  end;
  if Checksum <> NvmSum then
    Exit(-IgcErrNvm);
  Result := 0;
end;

function IgcValidateNvmChecksum(var Hardware: TIgcHardware): LongInt;
var
  Previous: TIgcNvmRead;
begin
  if not Hardware.Nvm.HasFlash then
    Exit(0);
  Result := AcquireNvm(Hardware);
  if Result <> 0 then
    Exit;
  { Replace the read function with semaphore grabbing with the one
    that skips this for a while: the semaphore is held here already. }
  Previous := Hardware.Nvm.ReadRoutine;
  Hardware.Nvm.ReadRoutine := IgcNvmReadEerd;
  Result := ValidateNvmChecksum(Hardware);
  Hardware.Nvm.ReadRoutine := Previous;
  ReleaseNvm(Hardware);
end;

{ igc_pool_flash_update_done_i225. }
function PollFlashUpdateDone(var Hardware: TIgcHardware): LongInt;
var
  Index: Integer;
begin
  Result := -IgcErrNvm;
  for Index := 0 to IgcFludoneAttempts - 1 do
  begin
    if (IgcRead(Hardware, IgcEecd) and IgcEecdFludoneI225) <> 0 then
      Exit(0);
    IgcWait(Hardware, IgcWaitMicroseconds, 5);
  end;
end;

{ igc_update_flash_i225. }
function UpdateFlash(var Hardware: TIgcHardware): LongInt;
var
  Flup: LongWord;
begin
  Result := PollFlashUpdateDone(Hardware);
  if Result = -IgcErrNvm then
    Exit;
  Flup := IgcRead(Hardware, IgcEecd) or IgcEecdFlupdI225;
  IgcWrite(Hardware, IgcEecd, Flup);
  Result := PollFlashUpdateDone(Hardware);
end;

function IgcUpdateNvmChecksum(var Hardware: TIgcHardware): LongInt;
var
  Checksum: Word;
  Index: Word;
  NvmData: Word;
begin
  if not Hardware.Nvm.HasFlash then
    Exit(-IgcErrNvm);
  { Read the first word from the EEPROM. If this times out or fails, do
    not continue or we could be in for a very long wait while every
    EEPROM read fails. }
  Result := IgcReadNvmEerd(Hardware, 0, 1, @NvmData);
  if Result <> 0 then
    Exit;
  Result := AcquireNvm(Hardware);
  if Result <> 0 then
    Exit;
  { Do not use hw->nvm.ops.write, hw->nvm.ops.read because they do
    their own acquire/release. }
  Checksum := 0;
  for Index := 0 to NvmChecksumReg - 1 do
  begin
    Result := IgcReadNvmEerd(Hardware, Index, 1, @NvmData);
    if Result <> 0 then
    begin
      ReleaseNvm(Hardware);
      Exit;
    end;
    Checksum := Word(Checksum + NvmData);
  end;
  Checksum := Word(NvmSum - Checksum);
  Result := WriteNvmSrwr(Hardware, NvmChecksumReg, 1, @Checksum);
  if Result <> 0 then
  begin
    ReleaseNvm(Hardware);
    Exit;
  end;
  ReleaseNvm(Hardware);
  Result := UpdateFlash(Hardware);
end;

function IgcFlashIsPresent(var Hardware: TIgcHardware): Boolean;
begin
  Result := (IgcRead(Hardware, IgcEecd) and IgcEecdFlashDetectedI225) <> 0;
end;

procedure IgcInitializeNvmParametersI225(var Hardware: TIgcHardware);
begin
  { NVM Function Pointers. }
  Hardware.Nvm.HasFlash := IgcFlashIsPresent(Hardware);
  if Hardware.Nvm.HasFlash then
    Hardware.Nvm.ReadRoutine := IgcNvmReadShadowRam
  else
    Hardware.Nvm.ReadRoutine := IgcNvmReadEerd;
end;

function IgcReadMacAddress(var Hardware: TIgcHardware): LongInt;
var
  RarHigh: LongWord;
  RarLow: LongWord;
  Index: Integer;
begin
  RarHigh := IgcRead(Hardware, IgcRah(0));
  RarLow := IgcRead(Hardware, IgcRal(0));
  for Index := 0 to IgcRalMacAddrLen - 1 do
    Hardware.Mac.PermanentAddress[Index] := Byte(RarLow shr (Index * 8));
  for Index := 0 to IgcRahMacAddrLen - 1 do
    Hardware.Mac.PermanentAddress[Index + 4] := Byte(RarHigh shr (Index * 8));
  for Index := 0 to 5 do
    Hardware.Mac.Address[Index] := Hardware.Mac.PermanentAddress[Index];
  Result := 0;
end;

end.
