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
  The device's locks and waits, its interrupt (MSI, else the line, as
  ath10k_pci_init_irq), the interrupt handler
  (ath10k_pci_interrupt_handler: the line interrupt off and cleared, the
  firmware's MSI masked, the deferred routine queued) and the deferred
  routine (ath10k_pci_napi_poll: the crash check, every copy engine
  serviced, the interrupts on again once none is pending). A 20 ms poll
  runs the same routine, in case an interrupt is lost.

  The chip is kept awake (PCIE_SOC_WAKE stays set from the probe on), so
  the handler's ath10k_pci_force_wake has nothing to do, as in Linux once
  ps_awake is set.
}
unit AtherosWireless.Service;

{$mode objfpc}
{$pointermath on}

interface

uses
  AtherosWireless.Types;

const
  { ath10k_pci_init_irq's choice, kept in the device. }
  InterruptNone = 0;
  InterruptMessage = 1;
  InterruptLine = 2;

{ Every lock, event, timer and deferred call of Device. }
procedure InitializeAtherosDevice(Device: PAtherosDevice);
{ ath10k_pci_init_irq and ath10k_pci_request_irq: one of Interrupt*. }
function ConnectAtherosInterrupt(Device: PAtherosDevice): Integer;
{ Stops the deferred routine and the poll (the firmware failed, or the
  driver gives up). }
procedure StopServicing(Device: PAtherosDevice);
{ ath10k_pci_free_irq, ath10k_pci_deinit_irq (a driver's stop): no
  interrupt, timer or deferred routine of the device runs after it.
  Passive level. }
procedure DisconnectAtherosInterrupt(Device: PAtherosDevice);
{ The firmware crashed: servicing stopped, what Linux's dump work logs
  (the register dump from hi_failure_state). Passive level. }
procedure ReportFirmwareCrash(Device: PAtherosDevice);

implementation

uses
  Kernel.Interrupts,
  Kernel.Arch.TrapFrame,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.Mutex,
  Kernel.Events,
  Kernel.Timers,
  Kernel.DeferredCalls,
  Io.Pci,
  Io.PciMessageInterrupts,
  Io.PciLineInterrupts,
  Debug.Output,
  AtherosWireless.Registers,
  AtherosWireless.Device,
  AtherosWireless.Pipes,
  AtherosWireless.TargetAccess,
  AtherosWireless.HttReceiveRing,
  AtherosWireless.StationEvents;

const
  { The rounds of the deferred routine before it queues itself again. }
  ServiceRounds = 4;
  { hi_failure_state; REG_DUMP_COUNT_QCA988X. }
  HostInterestFailureState = $04;
  RegisterDumpCount = 60;

{ ath10k_pci_napi_poll. }
procedure ServiceRoutine(Context: Pointer);
var
  Device: PAtherosDevice;
  PreviousLevel: TPriorityLevel;
  Round: Integer;
  Pending: Boolean;
begin
  Device := PAtherosDevice(Context);
  if Device^.Stopped or not Device^.Started then
    Exit;
  PreviousLevel := AcquireSpinLock(Device^.ServiceLock);
  if FirmwareCrashed(Device) then
  begin
    ClearFirmwareCrashed(Device);
    Device^.Crashed := True;
    Device^.Stopped := True;
    ReleaseSpinLock(Device^.ServiceLock, PreviousLevel);
    QueueAtherosWork(Device, WorkCrashed);
    Exit;
  end;
  Pending := True;
  for Round := 1 to ServiceRounds do
  begin
    Inc(Device^.Interrupts);
    ServiceAllEngines(Device);
    Pending := EngineInterruptSummary(Device) <> 0;
    if not Pending then
      Break;
  end;
  if not Pending then
  begin
    EnableLineInterrupt(Device);
    UnmaskFirmwareMessageInterrupt(Device);
  end;
  ReleaseSpinLock(Device^.ServiceLock, PreviousLevel);
  if Pending then
    QueueDeferredCall(Device^.ServiceCall);
end;

procedure PollRoutine(Context: Pointer);
var
  Device: PAtherosDevice;
begin
  Device := PAtherosDevice(Context);
  if Device^.Stopped then
    Exit;
  ServiceRoutine(Context);
  SetTimer(Device^.PollTimer, PollMilliseconds, Device^.PollCall);
end;

{ ath10k_pci_interrupt_handler. Interrupt level: registers and the
  deferred call only. }
procedure HandleInterrupt(Frame: PTrapFrame; Context: Pointer);
var
  Device: PAtherosDevice;
begin
  Device := PAtherosDevice(Context);
  if not Device^.Started or Device^.Stopped then
    Exit;
  if ReadRegister(Device, FirmwareIndicatorAddress) = $FFFFFFFF then
    Exit;
  if Device^.LineInterrupt and not InterruptPending(Device) then
    Exit;
  DisableAndClearLineInterrupt(Device);
  MaskFirmwareMessageInterrupt(Device);
  QueueDeferredCall(Device^.ServiceCall);
end;

procedure InitializeAtherosDevice(Device: PAtherosDevice);
begin
  InitializeSpinLock(Device^.PipeLock);
  InitializeSpinLock(Device^.ServiceLock);
  InitializeSpinLock(Device^.HtcLock);
  InitializeSpinLock(Device^.RxLock);
  InitializeSpinLock(Device^.TransmitLock);
  InitializeSpinLock(Device^.PeerLock);
  InitializeSpinLock(Device^.ScanLock);
  InitializeMutex(Device^.DiagMutex);
  InitializeMutex(Device^.WmiMutex);
  InitializeMutex(Device^.ConfigurationMutex);
  InitializeEvent(Device^.ControlResponseDone, EventKindSynchronization, False);
  InitializeEvent(Device^.CreditsReturned, EventKindSynchronization, False);
  InitializeEvent(Device^.ServiceReadyDone, EventKindSynchronization, False);
  InitializeEvent(Device^.UnifiedReadyDone, EventKindSynchronization, False);
  InitializeEvent(Device^.BarrierDone, EventKindSynchronization, False);
  InitializeEvent(Device^.HttVersionDone, EventKindSynchronization, False);
  InitializeEvent(Device^.VdevSetupDone, EventKindSynchronization, False);
  InitializeEvent(Device^.PeerMapped, EventKindSynchronization, False);
  InitializeEvent(Device^.PeerDeleteDone, EventKindSynchronization, False);
  InitializeEvent(Device^.VdevDeleteDone, EventKindSynchronization, False);
  InitializeEvent(Device^.InstallKeyDone, EventKindSynchronization, False);
  InitializeEvent(Device^.ScanStarted, EventKindSynchronization, False);
  InitializeEvent(Device^.ScanCompleted, EventKindSynchronization, False);
  InitializeEvent(Device^.WorkEvent, EventKindSynchronization, False);
  InitializeEvent(Device^.TargetSuspended, EventKindSynchronization, False);
  InitializeTimer(Device^.PollTimer);
  InitializeTimer(Device^.RefillTimer);
  InitializeTimer(Device^.ConnectionLossTimer);
  InitializeTimer(Device^.ScanTimer);
  InitializeDeferredCall(Device^.ServiceCall, @ServiceRoutine, Device);
  InitializeDeferredCall(Device^.PollCall, @PollRoutine, Device);
  InitializeDeferredCall(Device^.RefillCall, @HttRefillRoutine, Device);
  InitializeDeferredCall(Device^.ConnectionLossCall, @ConnectionLossRoutine, Device);
  InitializeDeferredCall(Device^.ScanTimeoutCall, @ScanTimeoutRoutine, Device);
  Device^.HardwareRadioOn := True;
  Device^.RadioEnabled := True;
  Device^.LastSignal := -90;
  { No band waiting and no endpoint connected: the record starts zeroed,
    and a ScanNextBand of 0 read as band 0 still to scan, so every scan
    was refused (the Acer's QCA9377 never scanned). }
  Device^.ScanNextBand := -1;
  Device^.WmiEndpoint := -1;
  Device^.HttEndpoint := -1;
end;

function ConnectAtherosInterrupt(Device: PAtherosDevice): Integer;
begin
  Device^.MessageInterrupt := False;
  Device^.LineInterrupt := False;
  if ConnectPciMessageInterrupt(Device^.Pci, @HandleInterrupt, Device) then
  begin
    Device^.MessageInterrupt := True;
    Exit(InterruptMessage);
  end;
  { The legacy interrupt: its enable register written first. }
  EnableLineInterrupt(Device);
  if ConnectPciLineInterrupt(Device^.Pci, @HandleInterrupt, Device) then
  begin
    Device^.LineInterrupt := True;
    Exit(InterruptLine);
  end;
  Result := InterruptNone;
end;

procedure StopServicing(Device: PAtherosDevice);
begin
  Device^.Stopped := True;
  CancelTimer(Device^.PollTimer);
  CancelTimer(Device^.RefillTimer);
  DisableInterrupts(Device);
end;

procedure DisconnectAtherosInterrupt(Device: PAtherosDevice);
begin
  StopServicing(Device);
  if Device^.MessageInterrupt then
    DisconnectPciMessageInterrupt(Device^.Pci, @HandleInterrupt, Device)
  else if Device^.LineInterrupt then
  begin
    DisableAndClearLineInterrupt(Device);
    DisconnectPciLineInterrupt(Device^.Pci, @HandleInterrupt, Device);
  end;
  Device^.MessageInterrupt := False;
  Device^.LineInterrupt := False;
  CancelTimer(Device^.PollTimer);
  CancelTimer(Device^.RefillTimer);
  CancelTimer(Device^.ConnectionLossTimer);
  CancelTimer(Device^.ScanTimer);
  CancelDeferredCall(Device^.ServiceCall);
  CancelDeferredCall(Device^.PollCall);
  CancelDeferredCall(Device^.RefillCall);
  CancelDeferredCall(Device^.ConnectionLossCall);
  CancelDeferredCall(Device^.ScanTimeoutCall);
end;

procedure ReportFirmwareCrash(Device: PAtherosDevice);
var
  Address: LongWord;
  Values: array[0..RegisterDumpCount - 1] of LongWord;
  Index, Column: Integer;
begin
  StopServicing(Device);
  Report(Device, 'firmware crashed!');
  SayDevice(Device, 'firmware ');
  DebugWrite(@Device^.Firmware.Version[0]);
  DebugWrite(', api 6, htt-ver ');
  DebugWriteDecimal(Device^.HttMajor);
  DebugWrite('.');
  DebugWriteDecimal(Device^.HttMinor);
  DebugWrite(', chip id 0x');
  DebugWriteHex(Device^.ChipId, 8);
  SayEnd;
  if (DiagRead32(Device, HostInterestAddress + HostInterestFailureState, Address) = 0) and (Address <> 0) and
    (DiagRead(Device, Address, @Values[0], SizeOf(Values)) = 0) then
  begin
    Report(Device, 'firmware register dump:');
    Index := 0;
    while Index < RegisterDumpCount do
    begin
      SayDevice(Device, '[');
      if Index < 10 then
        DebugWrite('0');
      DebugWriteDecimal(Index);
      DebugWrite(']:');
      for Column := 0 to 3 do
      begin
        DebugWrite(' 0x');
        DebugWriteHex(Values[Index + Column], 8);
      end;
      SayEnd;
      Inc(Index, 4);
    end;
  end
  else
    Report(Device, 'failed to read firmware dump area');
end;

end.
