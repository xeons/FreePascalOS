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

  Translated in part from Linux's ath10k driver
  (drivers/net/wireless/ath/ath10k), licensed ISC:

  Copyright (c) 2005-2011 Atheros Communications Inc.
  Copyright (c) 2011-2017 Qualcomm Atheros, Inc.
  Copyright (c) 2018-2019, The Linux Foundation. All rights reserved.
  Copyright (c) Qualcomm Technologies, Inc. and/or its subsidiaries.

  Permission to use, copy, modify, and/or distribute this software for any
  purpose with or without fee is hereby granted, provided that the above
  copyright notice and this permission notice appear in all copies.

  THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES
  WITH REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF
  MERCHANTABILITY AND FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR
  ANY SPECIAL, DIRECT, INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES
  WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER IN AN
  ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT OF
  OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.
}

{
  The PCI function's registers as pci.c reaches them: BAR 0 directly
  (ath10k_pci_read32/write32), the SoC block (ath10k_pci_soc_*), the
  PCIe local block (ath10k_pci_reg_*); the wake handshake
  (ath10k_pci_force_wake, wake_wait), the interrupt masks
  (enable_intx_irq, disable_and_clear_intx_irq, irq_msi_fw_mask and
  unmask, irq_pending), the copy engine registers (ce.c's inline
  setters), the firmware indicator (wait_for_target_init,
  has_fw_crashed) and the cold reset and warm reset steps.
}
unit AtherosWireless.Device;

{$mode objfpc}

interface

uses
  AtherosWireless.Types;

function ReadRegister(Device: PAtherosDevice; Offset: LongWord): LongWord; inline;
procedure WriteRegister(Device: PAtherosDevice; Offset, Value: LongWord); inline;
function ReadSoc(Device: PAtherosDevice; Address: LongWord): LongWord;
procedure WriteSoc(Device: PAtherosDevice; Address, Value: LongWord);
function ReadLocal(Device: PAtherosDevice; Address: LongWord): LongWord;
procedure WriteLocal(Device: PAtherosDevice; Address, Value: LongWord);

procedure StallMicroseconds(Microseconds: QWord);

{ ath10k_pci_force_wake (ath10k keeps the chip awake: pci_ps off). }
function ForceWake(Device: PAtherosDevice): Boolean;

procedure EnableLineInterrupt(Device: PAtherosDevice);
procedure DisableAndClearLineInterrupt(Device: PAtherosDevice);
procedure MaskFirmwareMessageInterrupt(Device: PAtherosDevice);
procedure UnmaskFirmwareMessageInterrupt(Device: PAtherosDevice);
function InterruptPending(Device: PAtherosDevice): Boolean;
function FirmwareCrashed(Device: PAtherosDevice): Boolean;
procedure ClearFirmwareCrashed(Device: PAtherosDevice);

{ Copy engine Engine's registers. }
function ReadEngine(Device: PAtherosDevice; Engine: Integer; Offset: LongWord): LongWord;
procedure WriteEngine(Device: PAtherosDevice; Engine: Integer; Offset, Value: LongWord);
{ ath10k_ce_interrupt_summary. }
function EngineInterruptSummary(Device: PAtherosDevice): LongWord;
procedure ClearEngineInterrupt(Device: PAtherosDevice; Engine: Integer);
{ ath10k_ce_per_engine_handler_adjust: copy complete on or off, the
  watermarks off. }
procedure AdjustEngineInterrupt(Device: PAtherosDevice; Engine: Integer; CopyComplete: Boolean);
{ ath10k_ce_disable_interrupt. }
procedure DisableEngineInterrupt(Device: PAtherosDevice; Engine: Integer);

{ ath10k_pci_wait_for_target_init: 0, or -EIO (gone), -ECOMM (crashed),
  -ETIMEDOUT. }
function WaitForTargetInitialized(Device: PAtherosDevice): Integer;
procedure ColdReset(Device: PAtherosDevice);
procedure WarmResetSi0(Device: PAtherosDevice);
procedure WarmResetCpu(Device: PAtherosDevice);
procedure WarmResetCopyEngines(Device: PAtherosDevice);
procedure WarmResetClearLowFrequencyTimer(Device: PAtherosDevice);
{ ath10k_pci_wake_target_cpu. }
procedure WakeTargetCpu(Device: PAtherosDevice);
{ ath10k_hw_map_target_mem. }
procedure MapTargetMemory(Device: PAtherosDevice; HighBits: LongWord);

implementation

uses
  Runtime.Atomic,
  Kernel.Arch.Cpu,
  Kernel.Clock,
  Kernel.Scheduler,
  AtherosWireless.Registers;

const
  DeviceGone = $FFFFFFFF;
  ErrorIo = -5;
  ErrorCommunication = -70;
  ErrorTimedOut = -110;

function ReadRegister(Device: PAtherosDevice; Offset: LongWord): LongWord; inline;
begin
  Result := PLongWord(Device^.Registers + Offset)^;
  FullMemoryBarrier;
end;

procedure WriteRegister(Device: PAtherosDevice; Offset, Value: LongWord); inline;
begin
  FullMemoryBarrier;
  PLongWord(Device^.Registers + Offset)^ := Value;
end;

function ReadSoc(Device: PAtherosDevice; Address: LongWord): LongWord;
begin
  Result := ReadRegister(Device, RtcSocBase + Address);
end;

procedure WriteSoc(Device: PAtherosDevice; Address, Value: LongWord);
begin
  WriteRegister(Device, RtcSocBase + Address, Value);
end;

function ReadLocal(Device: PAtherosDevice; Address: LongWord): LongWord;
begin
  Result := ReadRegister(Device, PcieLocalBase + Address);
end;

procedure WriteLocal(Device: PAtherosDevice; Address, Value: LongWord);
begin
  WriteRegister(Device, PcieLocalBase + Address, Value);
end;

procedure StallMicroseconds(Microseconds: QWord);
var
  Deadline: QWord;
begin
  Deadline := ClockNanoseconds + Microseconds * 1000;
  while ClockNanoseconds < Deadline do
    CpuRelax;
end;

function IsAwake(Device: PAtherosDevice): Boolean;
begin
  Result := (ReadLocal(Device, RtcStateAddress) and RtcStateMask) = RtcStateOn;
end;

function ForceWake(Device: PAtherosDevice): Boolean;
var
  Total, Step: LongWord;
begin
  WriteLocal(Device, PcieSocWakeAddress, PcieSocWakeOn);
  { ath10k_pci_wake_wait: 5 us steps growing to 50 us, 30 ms in all. }
  Total := 0;
  Step := 5;
  while Total < PcieWakeTimeoutMicroseconds do
  begin
    if IsAwake(Device) then
      Exit(True);
    StallMicroseconds(Step);
    Inc(Total, Step);
    if Step < 50 then
      Inc(Step, 5);
  end;
  Result := False;
end;

procedure EnableLineInterrupt(Device: PAtherosDevice);
begin
  WriteRegister(Device, SocCoreBase + PcieInterruptEnableAddress, PcieInterruptFirmwareMask or
    PcieInterruptCopyEngineMaskAll);
  ReadRegister(Device, SocCoreBase + PcieInterruptEnableAddress);
end;

procedure DisableAndClearLineInterrupt(Device: PAtherosDevice);
begin
  WriteRegister(Device, SocCoreBase + PcieInterruptEnableAddress, 0);
  WriteRegister(Device, SocCoreBase + PcieInterruptClearAddress, PcieInterruptFirmwareMask or
    PcieInterruptCopyEngineMaskAll);
  ReadRegister(Device, SocCoreBase + PcieInterruptEnableAddress);
end;

procedure MaskFirmwareMessageInterrupt(Device: PAtherosDevice);
var
  Value: LongWord;
begin
  Value := ReadRegister(Device, SocCoreBase + CoreControlAddress);
  WriteRegister(Device, SocCoreBase + CoreControlAddress, Value and not CoreControlPcieRegister31);
end;

procedure UnmaskFirmwareMessageInterrupt(Device: PAtherosDevice);
var
  Value: LongWord;
begin
  Value := ReadRegister(Device, SocCoreBase + CoreControlAddress);
  WriteRegister(Device, SocCoreBase + CoreControlAddress, Value or CoreControlPcieRegister31);
end;

function InterruptPending(Device: PAtherosDevice): Boolean;
begin
  Result := (ReadRegister(Device, SocCoreBase + PcieInterruptCauseAddress) and
    (PcieInterruptFirmwareMask or PcieInterruptCopyEngineMaskAll)) <> 0;
end;

function FirmwareCrashed(Device: PAtherosDevice): Boolean;
begin
  Result := (ReadRegister(Device, FirmwareIndicatorAddress) and FirmwareIndicatorEventPending) <> 0;
end;

procedure ClearFirmwareCrashed(Device: PAtherosDevice);
var
  Value: LongWord;
begin
  Value := ReadRegister(Device, FirmwareIndicatorAddress);
  WriteRegister(Device, FirmwareIndicatorAddress, Value and not LongWord(FirmwareIndicatorEventPending));
end;

function ReadEngine(Device: PAtherosDevice; Engine: Integer; Offset: LongWord): LongWord;
begin
  Result := ReadRegister(Device, CopyEngineBase(Engine) + Offset);
end;

procedure WriteEngine(Device: PAtherosDevice; Engine: Integer; Offset, Value: LongWord);
begin
  WriteRegister(Device, CopyEngineBase(Engine) + Offset, Value);
end;

function EngineInterruptSummary(Device: PAtherosDevice): LongWord;
begin
  { ath10k_ce_interrupt_summary: the wrapper's index register, bits
    8 to 15 (CE_WRAPPER_INTERRUPT_SUMMARY_HOST_MSI_GET). }
  Result := (ReadRegister(Device, CopyEngineWrapperBase) and CopyEngineSummaryMessageMask) shr
    CopyEngineSummaryMessageShift;
end;

procedure ClearEngineInterrupt(Device: PAtherosDevice; Engine: Integer);
begin
  { ath10k_ce_engine_int_status_clear with cc_mask | wm_mask. }
  WriteEngine(Device, Engine, CopyEngineWatermarkStatus, CopyEngineCopyComplete or CopyEngineWatermarkMask);
end;

procedure AdjustEngineInterrupt(Device: PAtherosDevice; Engine: Integer; CopyComplete: Boolean);
var
  Value: LongWord;
begin
  Value := ReadEngine(Device, Engine, CopyEngineHostInterruptEnable);
  if CopyComplete then
    Value := Value or CopyEngineCopyComplete
  else
    Value := Value and not LongWord(CopyEngineCopyComplete);
  WriteEngine(Device, Engine, CopyEngineHostInterruptEnable, Value);
  Value := ReadEngine(Device, Engine, CopyEngineHostInterruptEnable);
  WriteEngine(Device, Engine, CopyEngineHostInterruptEnable, Value and not LongWord(CopyEngineWatermarkMask));
end;

procedure DisableEngineInterrupt(Device: PAtherosDevice; Engine: Integer);
var
  Value: LongWord;
begin
  Value := ReadEngine(Device, Engine, CopyEngineHostInterruptEnable);
  WriteEngine(Device, Engine, CopyEngineHostInterruptEnable, Value and not LongWord(CopyEngineCopyComplete));
  Value := ReadEngine(Device, Engine, CopyEngineMiscInterruptEnable);
  WriteEngine(Device, Engine, CopyEngineMiscInterruptEnable, Value and not LongWord(CopyEngineMiscErrorMask));
  Value := ReadEngine(Device, Engine, CopyEngineHostInterruptEnable);
  WriteEngine(Device, Engine, CopyEngineHostInterruptEnable, Value and not LongWord(CopyEngineWatermarkMask));
end;

function WaitForTargetInitialized(Device: PAtherosDevice): Integer;
var
  Deadline: QWord;
  Value: LongWord;
begin
  Deadline := UptimeMilliseconds + TargetWaitMilliseconds;
  repeat
    Value := ReadRegister(Device, FirmwareIndicatorAddress);
    if Value <> DeviceGone then
    begin
      if (Value and (FirmwareIndicatorEventPending or FirmwareIndicatorInitialized)) <> 0 then
        Break;
      if Device^.LineInterrupt then
        EnableLineInterrupt(Device);
      { mdelay(10). }
      StallMicroseconds(10000);
    end;
  until UptimeMilliseconds > Deadline;
  DisableAndClearLineInterrupt(Device);
  MaskFirmwareMessageInterrupt(Device);
  if Value = DeviceGone then
    Exit(ErrorIo);
  if (Value and FirmwareIndicatorEventPending) <> 0 then
    Exit(ErrorCommunication);
  if (Value and FirmwareIndicatorInitialized) = 0 then
    Exit(ErrorTimedOut);
  Result := 0;
end;

procedure ColdReset(Device: PAtherosDevice);
var
  Value: LongWord;
begin
  Value := ReadLocal(Device, SocGlobalResetAddress);
  Value := Value or 1;
  WriteLocal(Device, SocGlobalResetAddress, Value);
  SleepMilliseconds(20);
  Value := Value and not LongWord(1);
  WriteLocal(Device, SocGlobalResetAddress, Value);
  SleepMilliseconds(20);
end;

{ qca6174_regs' soc_reset_control_si0_rst_mask is 0: the steps write the
  register back as it is, with the waits. }
procedure WarmResetSi0(Device: PAtherosDevice);
var
  Value: LongWord;
begin
  Value := ReadSoc(Device, SocResetControlAddress);
  WriteSoc(Device, SocResetControlAddress, Value or SocResetControlSi0Reset);
  ReadSoc(Device, SocResetControlAddress);
  SleepMilliseconds(10);
  Value := ReadSoc(Device, SocResetControlAddress);
  WriteSoc(Device, SocResetControlAddress, Value and not LongWord(SocResetControlSi0Reset));
  ReadSoc(Device, SocResetControlAddress);
  SleepMilliseconds(10);
end;

procedure WarmResetCpu(Device: PAtherosDevice);
var
  Value: LongWord;
begin
  WriteRegister(Device, FirmwareIndicatorAddress, 0);
  Value := ReadSoc(Device, SocResetControlAddress);
  WriteSoc(Device, SocResetControlAddress, Value or SocResetControlCpuWarmReset);
end;

procedure WarmResetCopyEngines(Device: PAtherosDevice);
var
  Value: LongWord;
begin
  Value := ReadSoc(Device, SocResetControlAddress);
  WriteSoc(Device, SocResetControlAddress, Value or SocResetControlCopyEngineReset);
  SleepMilliseconds(10);
  WriteSoc(Device, SocResetControlAddress, Value and not LongWord(SocResetControlCopyEngineReset));
end;

procedure WarmResetClearLowFrequencyTimer(Device: PAtherosDevice);
var
  Value: LongWord;
begin
  Value := ReadSoc(Device, SocLowFrequencyTimerControl0);
  WriteSoc(Device, SocLowFrequencyTimerControl0, Value and not LongWord(SocLowFrequencyTimerEnable));
end;

procedure WakeTargetCpu(Device: PAtherosDevice);
var
  Value: LongWord;
begin
  Value := ReadRegister(Device, SocCoreBase + CoreControlAddress);
  WriteRegister(Device, SocCoreBase + CoreControlAddress, Value or CoreControlCpuInterrupt);
end;

procedure MapTargetMemory(Device: PAtherosDevice; HighBits: LongWord);
begin
  WriteRegister(Device, SocCoreBase + FirmwareRamConfigAddress, HighBits);
end;

end.
