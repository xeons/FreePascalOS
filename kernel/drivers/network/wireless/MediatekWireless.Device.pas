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

  Translated in part from Linux's mt76 driver
  (drivers/net/wireless/mediatek/mt76), licensed BSD-3-Clause-Clear:

  The Clear BSD License

  Copyright (c) 2020-2025 MediaTek Inc.
  All rights reserved.

  Redistribution and use in source and binary forms, with or without
  modification, are permitted (subject to the limitations in the
  disclaimer below) provided that the following conditions are met:

   * Redistributions of source code must retain the above copyright
     notice, this list of conditions and the following disclaimer.

   * Redistributions in binary form must reproduce the above copyright
     notice, this list of conditions and the following disclaimer in the
     documentation and/or other materials provided with the distribution.

   * Neither the name of MediaTek Inc. nor the names of its contributors
     may be used to endorse or promote products derived from this
     software without specific prior written permission.

  NO EXPRESS OR IMPLIED LICENSES TO ANY PARTY'S PATENT RIGHTS ARE GRANTED
  BY THIS LICENSE. THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND
  CONTRIBUTORS "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING,
  BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND
  FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE
  COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT,
  INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT
  NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF
  USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON
  ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
  (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF
  THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
}

{
  The MT7921 family's PCIe side (mt76's mt7921/pci.c, mt792x_dma.c,
  mt792x_core.c, mt7921/pci_mcu.c, mcu.c):

    - chip addresses through the BAR's fixed windows and the L1 remap
      window (__mt7921_reg_addr; the remap register is shared, so a
      spin lock covers it);
    - the ownership handshakes (mt792xe_mcu_fw_pmctrl,
      __mt792xe_mcu_drv_pmctrl, mt7921e_driver_own);
    - the WFSYS reset (mt792x_wfsys_reset_default);
    - the WFDMA (mt7921_dma_init, mt792x_dma_disable, mt792x_dma_enable,
      mt792x_wpdma_reset): transmit rings 0 (data), 16 (firmware
      download) and 17 (commands to the WM processor); receive rings 0
      (events before and during the download), 4 (events after it,
      the "WA" ring at 0x540) and 2 (data); their prefetch windows; the
      host interrupt mask;
    - interrupts (MSI-X or MSI, else polled) and a 20 ms poll as well:
      the handler masks the host interrupt, the deferred routine
      acknowledges the causes (mt792x_irq_tasklet), empties the receive
      rings, frees transmitted slots and unmasks;
    - the MCU channel (mt7921_mcu_send_message, mt76_mcu_skb_send_and_get_msg):
      one command at a time, its sequence number matched by the answer
      (mt7921_mcu_parse_response), 3 s each; unsolicited events and
      received frames go to the handlers the driver sets.

  The MT7925 has its own map (mt7925/pci.c) and is not driven here.
}
unit MediatekWireless.Device;

{$mode objfpc}
{$pointermath on}

interface

uses
  Kernel.SpinLock,
  Kernel.Mutex,
  Kernel.Events,
  Kernel.DeferredCalls,
  Kernel.Timers,
  Io.Pci,
  Io.Dma,
  Io.PciMessageInterrupts,
  MediatekWireless.FirmwareFile,
  MediatekWireless.Connac3Map,
  MediatekWireless.Messages,
  MediatekWireless.Rings;

const
  { mt792x_regs.h / mt7921/regs.h. }
  Wfdma0 = $D4000;
  WfdmaReset = Wfdma0 + $100;
  WfdmaResetLogic = $10;
  WfdmaResetDmaScheduler = $20;
  McuCommandRegister = Wfdma0 + $1F0;
  McuCommandWakeRxPcie = $01;
  McuToHostSoftwareInterruptEnable = Wfdma0 + $1F4;
  HostInterruptStatus = Wfdma0 + $200;
  HostInterruptEnable = Wfdma0 + $204;
  WfdmaGlobalConfig = Wfdma0 + $208;
  WfdmaResetTransmitPointers = Wfdma0 + $20C;
  WfdmaGlobalConfigExt0 = Wfdma0 + $2B0;
  WfdmaPriorityDelayInterrupt = Wfdma0 + $2F0;
  TransmitRingBase = Wfdma0 + $300;
  ReceiveEventRingBase = Wfdma0 + $500;
  ReceiveDataRingBase = Wfdma0 + $520;
  ReceiveWaRingBase = Wfdma0 + $540;
  TransmitRingPrefetch = Wfdma0 + $600;
  ReceiveRingPrefetch = Wfdma0 + $680;

  GlobalTransmitDmaEnable = $01;
  GlobalTransmitDmaBusy = $02;
  GlobalReceiveDmaEnable = $04;
  GlobalReceiveDmaBusy = $08;
  GlobalDmaSizeShift = 4;
  GlobalTransmitWriteBackDone = $40;
  GlobalFifoNoCheck = $800;
  GlobalFifoLittleEndian = $1000;
  GlobalReceiveWriteBackDone = $2000;
  GlobalBasePointerChain = $8000;
  GlobalOmitReceiveInfoPrefetch2 = $200000;
  GlobalOmitReceiveInfo = $8000000;
  GlobalOmitTransmitInfo = $10000000;
  GlobalClockGateDisable = $40000000;
  Ext0TransmitDmaSchedulerEnable = $40;

  DmaSchedulerSoftwareControl = $7C026004;
  DmaSchedulerBypass = $10000000;
  WfdmaDummyRegister = $54000120;
  WfdmaNeedReinit = $02;
  PcieMacInterruptEnable = $10188;
  PcieMacPowerManagement = $10194;
  PcieMacL0sDisable = $100;
  ConnOnMisc = $7C0600F0;
  FirmwareStateMask = $07;
  FirmwarePoweredOn = $01;
  FirmwareN9Ready = $03;
  WfsysSoftwareReset = $18000140;
  WfsysResetReleased = $01;
  WfsysInitDone = $10;
  TopLpcrHostBand0 = $18060010;
  TopLpcrFirmwareOwn = $01;
  TopLpcrDriverOwn = $02;
  SoftwareDefinedMode = $41F23C;
  ConnOnLpctl = $7C060010;
  LpcrHostSetOwn = $01;
  LpcrHostClearOwn = $02;
  LpcrHostOwnSync = $04;
  HardwareChipId = $70010200;
  HardwareRevision = $70010204;
  HardwareBound = $70010020;

  { The host interrupt bits of the MT7921 family. }
  InterruptReceiveEvents = $00000001;
  InterruptReceiveData = $00000004;
  InterruptReceiveEventsWa = $00400000;
  InterruptTransmitData = $00000010;
  InterruptTransmitFirmware = $04000000;
  InterruptTransmitMcu = $08000000;
  InterruptTransmitAll = $08000000 or $0007FFF0;
  InterruptMcuCommand = $20000000;

  { The rings' indexes in the WFDMA. }
  TransmitRingData = 0;
  TransmitRingFirmware = 16;
  TransmitRingMcu = 17;
  ReceiveRingEvents = 0;
  ReceiveRingData = 0;

  { Our ring sizes (mt76 uses more; the rings' size registers take any
    number). }
  DataRingEntries = 256;
  McuRingEntries = 32;
  FirmwareRingEntries = 16;
  EventRingEntries = 32;
  WaRingEntries = 64;
  ReceiveDataRingEntries = 256;
  ReceiveBufferBytes = 2048;
  McuSlotBytes = 8192;
  FirmwareSlotBytes = FirmwareChunkBytes;
  ReassemblyBytes = 16384;
  AnswerCapacity = 4096;
  McuTimeoutMilliseconds = 3000;
  PollMilliseconds = 20;

  { Data transmit tokens: a page each, the TXD and TXP first, the frame
    after them. }
  TokenCount = 128;
  TokenHeaderBytes = 64;

type
  { An unsolicited MCU event (scan done, beacon loss, ...). Dispatch
    level. }
  TMediatekEventHandler = procedure(Context: Pointer; const Event: TMcuEvent);
  { A packet from a receive ring that is not an MCU event: a received
    frame, a transmit-free report, a transmit status (PacketType). }
  TMediatekPacketHandler = procedure(Context: Pointer; PacketType: Byte; Data: PByte; Length: Integer);
  { The chip is the firmware's (runtime power management) and something
    needs it: the driver wakes it at passive level (WakeDevice). Any
    level. }
  TMediatekWakeRequest = procedure(Context: Pointer);
  { mt792x_reset: the chip needs its reset (Text: why). Any level up to
    dispatch, the command mutex possibly held. }
  TMediatekResetRequest = procedure(Context: Pointer; Text: PChar);

  PMediatekDevice = ^TMediatekDevice;
  TMediatekDevice = record
    Pci: PPciDevice;
    Model: PMediatekModel;
    Registers: PByte;
    RegistersBytes: QWord;
    Dma: TDmaAttributes;
    RemapLock: TSpinLock;
    ChipId: LongWord;
    Revision: LongWord;

    TransmitData: TMediatekRing;
    TransmitMcu: TMediatekRing;
    TransmitFirmware: TMediatekRing;
    ReceiveEvents: TMediatekRing;
    ReceiveEventsWa: TMediatekRing;
    ReceiveData: TMediatekRing;
    RingsAllocated: Boolean;
    Tokens: array[0..TokenCount - 1] of TDmaBuffer;
    TokenBusy: array[0..TokenCount - 1] of Boolean;
    TokensFree: Integer;
    TokenLock: TSpinLock;

    InterruptKind: TPciInterruptKind;
    InterruptMask: LongWord;
    ServiceLock: TSpinLock;
    ServiceCall: TDeferredCall;
    PollTimer: TTimer;
    PollCall: TDeferredCall;
    Started: Boolean;
    Stopped: Boolean;
    Reassembly: PByte;
    ReassemblyLength: Integer;
    ReassemblyOverflow: Boolean;

    McuMutex: TMutex;
    Sequence: Byte;
    WaitSequence: Integer;
    AnswerDone: TEvent;
    AnswerReady: Boolean;
    AnswerLength: Integer;
    Answer: array[0..AnswerCapacity - 1] of Byte;
    McuTimeouts: Integer;
    { MCU commands not answered with none answered between (the
      recovery's count). }
    McuTimeoutsInRow: Integer;

    EventHandler: TMediatekEventHandler;
    PacketHandler: TMediatekPacketHandler;
    WakeRequest: TMediatekWakeRequest;
    ResetRequest: TMediatekResetRequest;
    { MT76_MCU_RESET: the chip is being reset; commands fail at once and
      the one waiting for its answer stops waiting. }
    McuResetting: Boolean;
    HandlerContext: Pointer;

    { Runtime power management (mt792x's pm): the chip handed to the
      firmware while idle; rings and registers are not touched then. }
    Asleep: Boolean;
    LastActivity: QWord;
    Sleeps: LongWord;
    Wakes: LongWord;
  end;

procedure SayDevice(Device: PMediatekDevice; Text: PChar);
procedure SayEnd;

function ReadChip(Device: PMediatekDevice; Address: LongWord): LongWord;
procedure WriteChip(Device: PMediatekDevice; Address, Value: LongWord);
procedure SetChipBits(Device: PMediatekDevice; Address, Bits: LongWord);
procedure ClearChipBits(Device: PMediatekDevice; Address, Bits: LongWord);
{ mt76_poll_msec: the bits under Mask equal to Value within Milliseconds. }
function PollChip(Device: PMediatekDevice; Address, Mask, Value: LongWord; Milliseconds: LongWord): Boolean;

{ Maps BAR 0; False if it cannot. }
function OpenDevice(Device: PMediatekDevice; Pci: PPciDevice; Model: PMediatekModel): Boolean;
{ The firmware's power control and back (the probe's handshake). }
function TakeOwnership(Device: PMediatekDevice): Boolean;
{ mt7921e_driver_own (the MCU's power control, before the download). }
function DriverOwn(Device: PMediatekDevice): Boolean;
{ The chip id and revision (mdev->rev). }
procedure ReadChipRevision(Device: PMediatekDevice);
{ mt792x_wfsys_reset_default (the register by the chip's generation). }
function ResetWfsys(Device: PMediatekDevice): Boolean;
{ mt7921_dma_init: the rings allocated (once), the WFDMA disabled,
  reset and enabled, interrupts connected. }
function StartDma(Device: PMediatekDevice): Boolean;
{ mt792x_wpdma_reset(force): the WFSYS reset, the rings reset, the
  WFDMA enabled again (before retrying the firmware). }
function ResetDma(Device: PMediatekDevice): Boolean;
{ Masks the interrupts and stops the WFDMA (shutdown, suspend). }
procedure StopDma(Device: PMediatekDevice);
{ A driver's stop (devm_free_irq, the WFDMA stopped): the interrupt
  disconnected, the poll timer and deferred routines out of the way.
  Passive level. }
procedure DisconnectDeviceInterrupt(Device: PMediatekDevice);

{ Sends an MCU command (Payload, Length bytes; nil/0 for none). With
  Wait, waits for the answer: Status is its status (0: success) and
  Answer/AnswerLength (if Answer is not nil) the payload after the RXD,
  up to AnswerCapacity bytes. False: not sent, or no answer in time. }
function SendMcuCommand(Device: PMediatekDevice; Command: LongWord; Payload: Pointer; Length: Integer;
  Wait: Boolean; out Status: LongInt; Answer: PByte; AnswerCapacity: Integer; out AnswerLength: Integer): Boolean;
{ The same without the answer's bytes. }
function SendMcu(Device: PMediatekDevice; Command: LongWord; Payload: Pointer; Length: Integer;
  Wait: Boolean; out Status: LongInt): Boolean;
{ FW_SCATTER: the bytes in 4 KiB chunks on the download ring. }
function SendFirmwareData(Device: PMediatekDevice; Data: PByte; Length: LongWord): Boolean;

{ A free data token's buffer (TokenHeaderBytes for the TXD and TXP,
  the frame after); -1 if none. Dispatch level or below. }
function AllocateToken(Device: PMediatekDevice): Integer;
procedure FreeToken(Device: PMediatekDevice; Token: Integer);
{ Queues token Token's TXD and TXP (the frame's address is in the TXP)
  on the data ring. False if the ring is full. }
function QueueDataToken(Device: PMediatekDevice; Token: Integer): Boolean;

{ Runs the deferred routine now (a caller waiting without interrupts). }
procedure ServiceDeviceNow(Device: PMediatekDevice);
{ Logs how many packets each receive ring has brought (Text first): the
  event rings before (0) and after (WA, 0x540) the download, data. }
procedure ReportEventRings(Device: PMediatekDevice; Text: PChar);

{ mt792x_pm_power_save_work: hands the chip to the firmware (LPCR set
  own) when nothing happened for IdleMilliseconds, no frame is in
  flight and no command runs. True when it is asleep now. Passive level. }
function SleepDevice(Device: PMediatekDevice; IdleMilliseconds: LongWord): Boolean;
{ mt792x_pm_wake_work: takes the chip back (LPCR clear own, the WFDMA
  set up again if the firmware asks), unmasks and services it. Passive
  level. }
function WakeDevice(Device: PMediatekDevice): Boolean;
{ The LPCR handshakes alone, for suspend and resume (set own, clear
  own; up to 10 tries of 50 ms). }
function ReleaseToFirmware(Device: PMediatekDevice): Boolean;
function TakeBackFromFirmware(Device: PMediatekDevice): Boolean;

implementation

uses
  Runtime.Memory,
  Runtime.Atomic,
  Memory.KernelHeap,
  Memory.DeviceMapping,
  Kernel.Interrupts,
  Kernel.Arch.TrapFrame,
  Kernel.PriorityLevel,
  Kernel.Threads,
  Io.PlatformDevices,
  Io.NodeDma,
  Io.PciLineInterrupts,
  Kernel.Scheduler,
  Kernel.Clock,
  Abi.SystemCalls,
  Io.DeviceNodes,
  Io.RecoveryPolicy,
  Io.DeviceRecovery,
  Debug.Output;

procedure SayDevice(Device: PMediatekDevice; Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('mt76');
  DebugWriteHex(Device^.Pci^.Bus, 2);
  DebugWrite(':');
  DebugWriteHex(Device^.Pci^.Device, 2);
  DebugWrite('.');
  DebugWriteDecimal(Device^.Pci^.FunctionNumber);
  DebugWrite(' 14c3:');
  DebugWriteHex(Device^.Pci^.DeviceId, 4);
  DebugWrite(': ');
  DebugWrite(Text);
end;

procedure SayEnd;
begin
  DebugWriteLine('');
  DebugEndMessage;
end;

{ --- Registers -------------------------------------------------------------- }

function ReadBar(Device: PMediatekDevice; Offset: LongWord): LongWord; inline;
begin
  Result := PLongWord(Device^.Registers + Offset)^;
  FullMemoryBarrier;
end;

procedure WriteBar(Device: PMediatekDevice; Offset, Value: LongWord); inline;
begin
  FullMemoryBarrier;
  PLongWord(Device^.Registers + Offset)^ := Value;
end;

{ A chip register of the MT7925 (MediatekWireless.Connac3Map): the
  remap window set, the access, the window put back as it was
  (mt7925_reg_remap_restore). }
function AccessConnac3(Device: PMediatekDevice; Address: LongWord; Write: Boolean; Value: LongWord): LongWord;
var
  Offset, L1Value, Saved: LongWord;
  Access: TConnac3Access;
  PreviousLevel: TPriorityLevel;
  SavedL2: LongWord;
begin
  Result := 0;
  Access := Mt7925BarOffset(Address, Offset, L1Value);
  if Access = Connac3Direct then
  begin
    if Write then
      WriteBar(Device, Offset, Value)
    else
      Result := ReadBar(Device, Offset);
    Exit;
  end;
  PreviousLevel := AcquireSpinLock(Device^.RemapLock);
  Saved := ReadBar(Device, Mt7925RemapL1);
  SavedL2 := 0;
  WriteBar(Device, Mt7925RemapL1, (Saved and $0000FFFF) or L1Value);
  if Access = Connac3RemapL2 then
  begin
    SavedL2 := ReadBar(Device, Mt7925RemapL2);
    WriteBar(Device, Mt7925RemapL2, Address);
  end;
  ReadBar(Device, Mt7925RemapL1);
  if Write then
    WriteBar(Device, Offset, Value)
  else
    Result := ReadBar(Device, Offset);
  if Access = Connac3RemapL2 then
    WriteBar(Device, Mt7925RemapL2, SavedL2);
  WriteBar(Device, Mt7925RemapL1, Saved);
  ReleaseSpinLock(Device^.RemapLock, PreviousLevel);
end;

function ReadChip(Device: PMediatekDevice; Address: LongWord): LongWord;
var
  Offset: LongWord;
  UsesRemap: Boolean;
  Remap: Word;
  PreviousLevel: TPriorityLevel;
begin
  Result := $FFFFFFFF;
  if not Device^.Model^.Mt7921Map then
    Exit(AccessConnac3(Device, Address, False, 0));
  if not Mt7921BarOffset(Address, Offset, UsesRemap, Remap) then
    Exit;
  if not UsesRemap then
    Exit(ReadBar(Device, Offset));
  PreviousLevel := AcquireSpinLock(Device^.RemapLock);
  WriteBar(Device, Mt7921RemapL1, (ReadBar(Device, Mt7921RemapL1) and $FFFF0000) or Remap);
  ReadBar(Device, Mt7921RemapL1);
  Result := ReadBar(Device, Offset);
  ReleaseSpinLock(Device^.RemapLock, PreviousLevel);
end;

procedure WriteChip(Device: PMediatekDevice; Address, Value: LongWord);
var
  Offset: LongWord;
  UsesRemap: Boolean;
  Remap: Word;
  PreviousLevel: TPriorityLevel;
begin
  if not Device^.Model^.Mt7921Map then
  begin
    AccessConnac3(Device, Address, True, Value);
    Exit;
  end;
  if not Mt7921BarOffset(Address, Offset, UsesRemap, Remap) then
    Exit;
  if not UsesRemap then
  begin
    WriteBar(Device, Offset, Value);
    Exit;
  end;
  PreviousLevel := AcquireSpinLock(Device^.RemapLock);
  WriteBar(Device, Mt7921RemapL1, (ReadBar(Device, Mt7921RemapL1) and $FFFF0000) or Remap);
  ReadBar(Device, Mt7921RemapL1);
  WriteBar(Device, Offset, Value);
  ReleaseSpinLock(Device^.RemapLock, PreviousLevel);
end;

procedure SetChipBits(Device: PMediatekDevice; Address, Bits: LongWord);
begin
  WriteChip(Device, Address, ReadChip(Device, Address) or Bits);
end;

procedure ClearChipBits(Device: PMediatekDevice; Address, Bits: LongWord);
begin
  WriteChip(Device, Address, ReadChip(Device, Address) and not Bits);
end;

function PollChip(Device: PMediatekDevice; Address, Mask, Value: LongWord; Milliseconds: LongWord): Boolean;
var
  Deadline: QWord;
begin
  Deadline := UptimeMilliseconds + Milliseconds;
  repeat
    if (ReadChip(Device, Address) and Mask) = Value then
      Exit(True);
    SleepMilliseconds(1);
  until UptimeMilliseconds > Deadline;
  Result := (ReadChip(Device, Address) and Mask) = Value;
end;

{ --- Probe ------------------------------------------------------------------ }

function OpenDevice(Device: PMediatekDevice; Pci: PPciDevice; Model: PMediatekModel): Boolean;
var
  Bar: TPciBar;
begin
  Result := False;
  Device^.Pci := Pci;
  Device^.Model := Model;
  InitializeSpinLock(Device^.RemapLock);
  InitializeSpinLock(Device^.ServiceLock);
  InitializeSpinLock(Device^.TokenLock);
  InitializeMutex(Device^.McuMutex);
  InitializeEvent(Device^.AnswerDone, EventKindSynchronization, False);
  Device^.WaitSequence := -1;
  if not PciReadBar(Pci, 0, Bar) or Bar.IsIoPort then
    Exit;
  GetPciFunctionDmaAttributes(Pci, Device^.Dma);
  { dma_set_mask(32): the descriptors take 36 bits, mt76 asks for 32. }
  LimitDmaBusAddresses(Device^.Dma, QWord($100000000));
  PciEnableDevice(Pci, True);
  Device^.Registers := MapDeviceMemory(Bar.PhysicalAddress, Bar.SizeInBytes);
  Device^.RegistersBytes := Bar.SizeInBytes;
  Result := Device^.Registers <> nil;
end;

function TakeOwnership(Device: PMediatekDevice): Boolean;
var
  Attempt: Integer;
begin
  Result := False;
  for Attempt := 1 to 10 do
  begin
    WriteChip(Device, ConnOnLpctl, LpcrHostSetOwn);
    if PollChip(Device, ConnOnLpctl, LpcrHostOwnSync, LpcrHostOwnSync, 50) then
      Break;
  end;
  for Attempt := 1 to 10 do
  begin
    WriteChip(Device, ConnOnLpctl, LpcrHostClearOwn);
    if PollChip(Device, ConnOnLpctl, LpcrHostOwnSync, 0, 50) then
      Exit(True);
  end;
end;

function DriverOwn(Device: PMediatekDevice): Boolean;
begin
  WriteChip(Device, TopLpcrHostBand0, TopLpcrDriverOwn);
  Result := PollChip(Device, TopLpcrHostBand0, TopLpcrFirmwareOwn, 0, 500);
end;

procedure ReadChipRevision(Device: PMediatekDevice);
begin
  Device^.ChipId := ReadChip(Device, HardwareChipId) and $FFFF;
  if (Device^.ChipId = $7961) and ((ReadChip(Device, HardwareBound) and $80) <> 0) then
    Device^.ChipId := $7920;
  Device^.Revision := (Device^.ChipId shl 16) or (ReadChip(Device, HardwareRevision) and $FF);
end;

function ResetWfsys(Device: PMediatekDevice): Boolean;
var
  Register: LongWord;
begin
  if Device^.Model^.Mt7921Map then
    Register := WfsysSoftwareReset
  else
    Register := Mt7925WfsysSoftwareReset;
  ClearChipBits(Device, Register, WfsysResetReleased);
  SleepMilliseconds(50);
  SetChipBits(Device, Register, WfsysResetReleased);
  Result := PollChip(Device, Register, WfsysInitDone, WfsysInitDone, 500);
end;

{ --- WFDMA -------------------------------------------------------------------- }

function DisableDma(Device: PMediatekDevice; Force: Boolean): Boolean;
begin
  ClearChipBits(Device, WfdmaGlobalConfig, GlobalTransmitDmaEnable or GlobalReceiveDmaEnable or
    GlobalBasePointerChain or GlobalOmitTransmitInfo or GlobalOmitReceiveInfo or GlobalOmitReceiveInfoPrefetch2);
  Result := PollChip(Device, WfdmaGlobalConfig, GlobalTransmitDmaBusy or GlobalReceiveDmaBusy, 0, 100);
  if not Result then
    Exit;
  ClearChipBits(Device, WfdmaGlobalConfigExt0, Ext0TransmitDmaSchedulerEnable);
  SetChipBits(Device, DmaSchedulerSoftwareControl, DmaSchedulerBypass);
  if Force then
  begin
    ClearChipBits(Device, WfdmaReset, WfdmaResetDmaScheduler or WfdmaResetLogic);
    SetChipBits(Device, WfdmaReset, WfdmaResetDmaScheduler or WfdmaResetLogic);
  end;
end;

function Prefetch(Base, Depth: LongWord): LongWord;
begin
  Result := (Base shl 16) or Depth;
end;

procedure EnableDma(Device: PMediatekDevice);
begin
  { mt792x_dma_prefetch (the MT7921/MT7922 case). }
  WriteChip(Device, ReceiveRingPrefetch + 0 * 4, Prefetch($000, 4));
  WriteChip(Device, ReceiveRingPrefetch + 2 * 4, Prefetch($040, 4));
  WriteChip(Device, ReceiveRingPrefetch + 3 * 4, Prefetch($080, 4));
  WriteChip(Device, ReceiveRingPrefetch + 4 * 4, Prefetch($0C0, 4));
  WriteChip(Device, ReceiveRingPrefetch + 5 * 4, Prefetch($100, 4));
  WriteChip(Device, TransmitRingPrefetch + 0 * 4, Prefetch($140, 4));
  WriteChip(Device, TransmitRingPrefetch + 1 * 4, Prefetch($180, 4));
  WriteChip(Device, TransmitRingPrefetch + 2 * 4, Prefetch($1C0, 4));
  WriteChip(Device, TransmitRingPrefetch + 3 * 4, Prefetch($200, 4));
  WriteChip(Device, TransmitRingPrefetch + 4 * 4, Prefetch($240, 4));
  WriteChip(Device, TransmitRingPrefetch + 5 * 4, Prefetch($280, 4));
  WriteChip(Device, TransmitRingPrefetch + 6 * 4, Prefetch($2C0, 4));
  WriteChip(Device, TransmitRingPrefetch + 16 * 4, Prefetch($340, 4));
  WriteChip(Device, TransmitRingPrefetch + 17 * 4, Prefetch($380, 4));
  WriteChip(Device, WfdmaResetTransmitPointers, $FFFFFFFF);
  WriteChip(Device, WfdmaPriorityDelayInterrupt, 0);
  SetChipBits(Device, WfdmaGlobalConfig, GlobalTransmitWriteBackDone or GlobalFifoLittleEndian or
    GlobalClockGateDisable or GlobalOmitTransmitInfo or (LongWord(3) shl GlobalDmaSizeShift) or
    GlobalFifoNoCheck or GlobalReceiveWriteBackDone or GlobalBasePointerChain or GlobalOmitReceiveInfoPrefetch2);
  SetChipBits(Device, WfdmaGlobalConfig, GlobalTransmitDmaEnable or GlobalReceiveDmaEnable);
  SetChipBits(Device, WfdmaDummyRegister, WfdmaNeedReinit);
  Device^.InterruptMask := InterruptTransmitAll or InterruptReceiveEvents or InterruptReceiveData or
    InterruptReceiveEventsWa or InterruptMcuCommand;
  SetChipBits(Device, McuToHostSoftwareInterruptEnable, McuCommandWakeRxPcie);
  WriteChip(Device, HostInterruptEnable, Device^.InterruptMask);
end;

function RingRegisters(Device: PMediatekDevice; Base: LongWord; Index: Integer): PByte;
begin
  Result := Device^.Registers + Base + LongWord(Index) * RingRegisterBytes;
end;

function AllocateRings(Device: PMediatekDevice): Boolean;
var
  Index: Integer;
begin
  Result := AllocateRing(Device^.TransmitData, Device^.Dma, RingRegisters(Device, TransmitRingBase, TransmitRingData),
    DataRingEntries, 0, False) and
    AllocateRing(Device^.TransmitMcu, Device^.Dma, RingRegisters(Device, TransmitRingBase, TransmitRingMcu),
    McuRingEntries, McuSlotBytes, False) and
    AllocateRing(Device^.TransmitFirmware, Device^.Dma, RingRegisters(Device, TransmitRingBase,
    TransmitRingFirmware), FirmwareRingEntries, FirmwareSlotBytes, False) and
    AllocateRing(Device^.ReceiveEvents, Device^.Dma, RingRegisters(Device, ReceiveEventRingBase, ReceiveRingEvents),
    EventRingEntries, ReceiveBufferBytes, True) and
    AllocateRing(Device^.ReceiveEventsWa, Device^.Dma, RingRegisters(Device, ReceiveWaRingBase, 0),
    WaRingEntries, ReceiveBufferBytes, True) and
    AllocateRing(Device^.ReceiveData, Device^.Dma, RingRegisters(Device, ReceiveDataRingBase, ReceiveRingData),
    ReceiveDataRingEntries, ReceiveBufferBytes, True);
  if not Result then
    Exit;
  for Index := 0 to TokenCount - 1 do
    if not AllocateDmaBuffer(Device^.Dma, 4096, DmaShared, Device^.Tokens[Index]) then
      Exit(False);
  Device^.TokensFree := TokenCount;
  Device^.Reassembly := AllocateKernelMemory(ReassemblyBytes);
  Result := Device^.Reassembly <> nil;
end;

procedure ResetRings(Device: PMediatekDevice);
var
  Index: Integer;
  PreviousLevel: TPriorityLevel;
begin
  ResetRing(Device^.TransmitData);
  ResetRing(Device^.TransmitMcu);
  ResetRing(Device^.TransmitFirmware);
  ResetRing(Device^.ReceiveEvents);
  ResetRing(Device^.ReceiveEventsWa);
  ResetRing(Device^.ReceiveData);
  PreviousLevel := AcquireSpinLock(Device^.TokenLock);
  for Index := 0 to TokenCount - 1 do
    Device^.TokenBusy[Index] := False;
  Device^.TokensFree := TokenCount;
  ReleaseSpinLock(Device^.TokenLock, PreviousLevel);
  Device^.ReassemblyLength := 0;
end;

{ --- Interrupts and the deferred routine ------------------------------------- }

procedure DispatchPacket(Device: PMediatekDevice; Data: PByte; Length: Integer);
var
  Event: TMcuEvent;
  PacketType, Flag: Byte;
begin
  if Length < 4 then
    Exit;
  PacketType := GetLong(Data, 0) shr 27;
  Flag := (GetLong(Data, 0) shr 16) and $0F;
  if (PacketType = PacketTypeEvent) and (Flag <> 1) then
  begin
    if not ReadMcuEvent(Data, Length, Event) then
      Exit;
    if IsMcuAnswer(Event) then
    begin
      if (Device^.WaitSequence >= 0) and (Event.Sequence = Device^.WaitSequence) and not Device^.AnswerReady then
      begin
        if Length > AnswerCapacity then
          Length := AnswerCapacity;
        MoveMemory(@Device^.Answer[0], Data, Length);
        Device^.AnswerLength := Length;
        Device^.AnswerReady := True;
        SignalEvent(Device^.AnswerDone);
      end;
    end
    else if Assigned(Device^.EventHandler) then
      Device^.EventHandler(Device^.HandlerContext, Event);
    Exit;
  end;
  if PacketType = PacketTypeEvent then
    PacketType := PacketTypeNormalMcu;
  if Assigned(Device^.PacketHandler) then
    Device^.PacketHandler(Device^.HandlerContext, PacketType, Data, Length);
end;

procedure ServiceReceiveRing(Device: PMediatekDevice; var Ring: TMediatekRing);
var
  Data: PByte;
  Length, Budget: Integer;
  More: Boolean;
begin
  Budget := Ring.Count;
  while (Budget > 0) and TakeReceived(Ring, Data, Length, More) do
  begin
    Dec(Budget);
    Inc(Ring.Packets);
    if More or (Device^.ReassemblyLength > 0) then
    begin
      { mt76_add_fragment: a packet spread over several buffers. }
      if Device^.ReassemblyLength + Length <= ReassemblyBytes then
      begin
        MoveMemory(Device^.Reassembly + Device^.ReassemblyLength, Data, Length);
        Inc(Device^.ReassemblyLength, Length);
      end
      else
        Device^.ReassemblyOverflow := True;
      ReturnReceived(Ring);
      if not More then
      begin
        if not Device^.ReassemblyOverflow then
          DispatchPacket(Device, Device^.Reassembly, Device^.ReassemblyLength);
        Device^.ReassemblyLength := 0;
        Device^.ReassemblyOverflow := False;
      end;
      Continue;
    end;
    DispatchPacket(Device, Data, Length);
    ReturnReceived(Ring);
  end;
end;

procedure ServiceDevice(Context: Pointer);
var
  Device: PMediatekDevice;
  Status, Software: LongWord;
  PreviousLevel, RingLevel: TPriorityLevel;
begin
  Device := PMediatekDevice(Context);
  if Device^.Stopped or not Device^.Started then
    Exit;
  if Device^.Asleep then
  begin
    { An interrupt while the firmware owns the chip: leave it masked,
      wake the chip at passive level (mt792x_poll_rx's pm_ref). }
    if Assigned(Device^.WakeRequest) then
      Device^.WakeRequest(Device^.HandlerContext);
    Exit;
  end;
  PreviousLevel := AcquireSpinLock(Device^.ServiceLock);
  if Device^.Asleep then
  begin
    { Put to sleep between the check above and the lock. }
    ReleaseSpinLock(Device^.ServiceLock, PreviousLevel);
    Exit;
  end;
  Status := ReadBar(Device, HostInterruptStatus) and Device^.InterruptMask;
  if Status <> 0 then
    Device^.LastActivity := UptimeMilliseconds;
  if Status <> 0 then
    WriteBar(Device, HostInterruptStatus, Status);
  if (Status and InterruptMcuCommand) <> 0 then
  begin
    Software := ReadBar(Device, McuCommandRegister);
    WriteBar(Device, McuCommandRegister, Software);
  end;
  ServiceReceiveRing(Device, Device^.ReceiveEvents);
  ServiceReceiveRing(Device, Device^.ReceiveEventsWa);
  ServiceReceiveRing(Device, Device^.ReceiveData);
  { The service lock stays held to the end so the chip is not handed to
    the firmware (SleepDevice) while its rings are looked at. }
  RingLevel := AcquireSpinLock(Device^.TransmitMcu.Lock);
  CleanTransmitRing(Device^.TransmitMcu);
  ReleaseSpinLock(Device^.TransmitMcu.Lock, RingLevel);
  RingLevel := AcquireSpinLock(Device^.TransmitData.Lock);
  CleanTransmitRing(Device^.TransmitData);
  ReleaseSpinLock(Device^.TransmitData.Lock, RingLevel);
  if not Device^.Stopped then
    WriteBar(Device, HostInterruptEnable, Device^.InterruptMask);
  ReleaseSpinLock(Device^.ServiceLock, PreviousLevel);
end;

procedure ReportEventRings(Device: PMediatekDevice; Text: PChar);
begin
  SayDevice(Device, Text);
  DebugWrite(': packets on event ring 0 ');
  DebugWriteDecimal(Device^.ReceiveEvents.Packets);
  DebugWrite(', event ring WA ');
  DebugWriteDecimal(Device^.ReceiveEventsWa.Packets);
  DebugWrite(', data ring ');
  DebugWriteDecimal(Device^.ReceiveData.Packets);
  DebugWrite('; interrupt status 0x');
  DebugWriteHex(ReadBar(Device, HostInterruptStatus), 8);
  SayEnd;
end;

procedure ServiceDeviceNow(Device: PMediatekDevice);
begin
  ServiceDevice(Device);
end;

procedure HandleInterrupt(Frame: PTrapFrame; Context: Pointer);
var
  Device: PMediatekDevice;
begin
  Device := PMediatekDevice(Context);
  WriteBar(Device, HostInterruptEnable, 0);
  QueueDeferredCall(Device^.ServiceCall);
end;

procedure PollDevice(Context: Pointer);
var
  Device: PMediatekDevice;
begin
  Device := PMediatekDevice(Context);
  if Device^.Stopped then
    Exit;
  if not Device^.Asleep then
    ServiceDevice(Context);
  SetTimer(Device^.PollTimer, PollMilliseconds, Device^.PollCall);
end;

function StartDma(Device: PMediatekDevice): Boolean;
begin
  Result := False;
  WriteChip(Device, HostInterruptEnable, 0);
  WriteChip(Device, PcieMacInterruptEnable, $FF);
  if not Device^.RingsAllocated then
  begin
    if not AllocateRings(Device) then
    begin
      SayDevice(Device, 'no memory for the DMA rings');
      SayEnd;
      Exit;
    end;
    Device^.RingsAllocated := True;
    InitializeDeferredCall(Device^.ServiceCall, @ServiceDevice, Device);
    InitializeDeferredCall(Device^.PollCall, @PollDevice, Device);
    InitializeTimer(Device^.PollTimer);
    Device^.InterruptKind := ConnectPciInterrupt(Device^.Pci, @HandleInterrupt, Device);
  end;
  if not DisableDma(Device, True) then
  begin
    SayDevice(Device, 'the WFDMA stayed busy (GLO_CFG 0x');
    DebugWriteHex(ReadChip(Device, WfdmaGlobalConfig), 8);
    DebugWrite(')');
    SayEnd;
    Exit;
  end;
  ResetRings(Device);
  EnableDma(Device);
  Device^.Stopped := False;
  Device^.Started := True;
  CancelTimer(Device^.PollTimer);
  SetTimer(Device^.PollTimer, PollMilliseconds, Device^.PollCall);
  Result := True;
end;

function ResetDma(Device: PMediatekDevice): Boolean;
begin
  WriteChip(Device, HostInterruptEnable, 0);
  Device^.Started := False;
  Result := ResetWfsys(Device);
  if not Result then
  begin
    SayDevice(Device, 'the WFSYS reset did not complete');
    SayEnd;
  end;
  Result := StartDma(Device) and Result;
end;

procedure StopDma(Device: PMediatekDevice);
begin
  Device^.Stopped := True;
  CancelTimer(Device^.PollTimer);
  WriteChip(Device, HostInterruptEnable, 0);
  WriteChip(Device, PcieMacInterruptEnable, 0);
  ClearChipBits(Device, WfdmaGlobalConfig, GlobalTransmitDmaEnable or GlobalReceiveDmaEnable or
    GlobalBasePointerChain or GlobalOmitTransmitInfo or GlobalOmitReceiveInfo or GlobalOmitReceiveInfoPrefetch2);
  PollChip(Device, WfdmaGlobalConfig, GlobalTransmitDmaBusy or GlobalReceiveDmaBusy, 0, 100);
  ClearChipBits(Device, WfdmaReset, WfdmaResetDmaScheduler or WfdmaResetLogic);
  SetChipBits(Device, WfdmaReset, WfdmaResetDmaScheduler or WfdmaResetLogic);
  Device^.Started := False;
end;

procedure DisconnectDeviceInterrupt(Device: PMediatekDevice);
begin
  if not Device^.RingsAllocated then
    Exit;
  Device^.Stopped := True;
  if Device^.InterruptKind <> PciInterruptNone then
    DisconnectPciInterrupt(Device^.Pci, @HandleInterrupt, Device);
  Device^.InterruptKind := PciInterruptNone;
  CancelTimer(Device^.PollTimer);
  CancelDeferredCall(Device^.PollCall);
  CancelDeferredCall(Device^.ServiceCall);
end;

{ --- The MCU channel ----------------------------------------------------------- }

function QueueMcuMessage(Device: PMediatekDevice; var Ring: TMediatekRing; Command: LongWord; Payload: Pointer;
  Length: Integer; Sequence: Byte): Boolean;
var
  Slot: PByte;
  HeaderBytes, Attempt: Integer;
  PreviousLevel: TPriorityLevel;
begin
  Result := False;
  HeaderBytes := McuHeaderBytes(Command);
  if HeaderBytes + Length > Ring.BufferBytes then
    Exit;
  for Attempt := 0 to 1000 do
  begin
    PreviousLevel := AcquireSpinLock(Ring.Lock);
    CleanTransmitRing(Ring);
    Slot := NextTransmitBuffer(Ring);
    if Slot <> nil then
    begin
      FillMemory(Slot, HeaderBytes, 0);
      if Length > 0 then
        MoveMemory(Slot + HeaderBytes, Payload, Length);
      WriteMcuHeader(Command, Slot, Length, Sequence);
      CommitTransmit(Ring, HeaderBytes + Length);
      ReleaseSpinLock(Ring.Lock, PreviousLevel);
      Exit(True);
    end;
    ReleaseSpinLock(Ring.Lock, PreviousLevel);
    SleepMilliseconds(1);
  end;
end;

const
  OwnRetries = 10;

procedure RequestChipReset(Device: PMediatekDevice; Text: PChar);
begin
  if Assigned(Device^.ResetRequest) and not Device^.McuResetting then
    Device^.ResetRequest(Device^.HandlerContext, Text);
end;

{ __mt792xe_mcu_drv_pmctrl and mt792x_wpdma_reinit_cond, the command
  mutex held. }
function WakeLocked(Device: PMediatekDevice): Boolean;
var
  Attempt: Integer;
begin
  Result := not Device^.Asleep;
  if Result then
    Exit;
  for Attempt := 1 to OwnRetries do
  begin
    WriteChip(Device, ConnOnLpctl, LpcrHostClearOwn);
    if PollChip(Device, ConnOnLpctl, LpcrHostOwnSync, 0, 50) then
    begin
      Result := True;
      Break;
    end;
  end;
  if not Result then
  begin
    SayDevice(Device, 'driver own failed after runtime power save (LPCR); the chip stays the firmware''s');
    SayEnd;
    { mt792x_mcu_drv_pmctrl: a failed driver own resets the chip. }
    RequestChipReset(Device, 'driver own failed');
    Exit;
  end;
  if (ReadChip(Device, WfdmaDummyRegister) and WfdmaNeedReinit) <> 0 then
  begin
    { The firmware lost the WFDMA's state while it owned the chip. }
    WriteChip(Device, HostInterruptEnable, 0);
    Device^.Asleep := False;
    Result := StartDma(Device);
    if not Result then
      Exit;
  end;
  Device^.Asleep := False;
  Device^.LastActivity := UptimeMilliseconds;
  Inc(Device^.Wakes);
  WriteBar(Device, HostInterruptEnable, Device^.InterruptMask);
  QueueDeferredCall(Device^.ServiceCall);
end;

function ReleaseToFirmware(Device: PMediatekDevice): Boolean;
var
  Attempt: Integer;
begin
  for Attempt := 1 to OwnRetries do
  begin
    WriteChip(Device, ConnOnLpctl, LpcrHostSetOwn);
    if PollChip(Device, ConnOnLpctl, LpcrHostOwnSync, LpcrHostOwnSync, 50) then
      Exit(True);
  end;
  Result := False;
end;

function TakeBackFromFirmware(Device: PMediatekDevice): Boolean;
var
  Attempt: Integer;
begin
  Device^.Asleep := False;
  for Attempt := 1 to OwnRetries do
  begin
    WriteChip(Device, ConnOnLpctl, LpcrHostClearOwn);
    if PollChip(Device, ConnOnLpctl, LpcrHostOwnSync, 0, 50) then
      Exit(True);
  end;
  Result := False;
end;

function WakeDevice(Device: PMediatekDevice): Boolean;
begin
  if not Device^.Asleep then
    Exit(True);
  AcquireMutex(Device^.McuMutex);
  Result := WakeLocked(Device);
  ReleaseMutex(Device^.McuMutex);
end;

function SleepDevice(Device: PMediatekDevice; IdleMilliseconds: LongWord): Boolean;
var
  PreviousLevel, ServiceLevel: TPriorityLevel;
  Attempt: Integer;
  Owned: Boolean;
begin
  Result := Device^.Asleep;
  if Result or not Device^.Started or Device^.Stopped then
    Exit;
  if UptimeMilliseconds < Device^.LastActivity + IdleMilliseconds then
    Exit;
  AcquireMutex(Device^.McuMutex);
  { mt76_connac_skip_fw_pmctrl: no frame in flight; then nothing is
    serviced or queued once Asleep is set. }
  ServiceLevel := AcquireSpinLock(Device^.ServiceLock);
  PreviousLevel := AcquireSpinLock(Device^.TokenLock);
  if (Device^.TokensFree = TokenCount) and (UptimeMilliseconds >= Device^.LastActivity + IdleMilliseconds) then
    Device^.Asleep := True;
  ReleaseSpinLock(Device^.TokenLock, PreviousLevel);
  ReleaseSpinLock(Device^.ServiceLock, ServiceLevel);
  if Device^.Asleep then
  begin
    { mt792xe_mcu_fw_pmctrl. }
    Owned := False;
    for Attempt := 1 to OwnRetries do
    begin
      WriteChip(Device, ConnOnLpctl, LpcrHostSetOwn);
      if PollChip(Device, ConnOnLpctl, LpcrHostOwnSync, LpcrHostOwnSync, 50) then
      begin
        Owned := True;
        Break;
      end;
    end;
    if Owned then
      Inc(Device^.Sleeps)
    else
    begin
      Device^.Asleep := False;
      SayDevice(Device, 'firmware own failed (runtime power save); staying awake');
      SayEnd;
      { mt792x_mcu_fw_pmctrl: so does a failed firmware own. }
      RequestChipReset(Device, 'firmware own failed');
    end;
  end;
  Result := Device^.Asleep;
  ReleaseMutex(Device^.McuMutex);
end;

const
  McuTimeoutsBeforeRecovery = 3;

function SendMcuCommand(Device: PMediatekDevice; Command: LongWord; Payload: Pointer; Length: Integer;
  Wait: Boolean; out Status: LongInt; Answer: PByte; AnswerCapacity: Integer; out AnswerLength: Integer): Boolean;
var
  Sequence: Byte;
  Deadline, Now: QWord;
  Event: TMcuEvent;
  Copy: Integer;
begin
  Status := -1;
  AnswerLength := 0;
  Result := False;
  { mt76_mcu_skb_send_and_get_msg: nothing is sent during a reset. }
  if not Device^.Started or Device^.McuResetting then
    Exit;
  AcquireMutex(Device^.McuMutex);
  { mt76_connac_pm_wake before every command. }
  if Device^.Asleep and not WakeLocked(Device) then
  begin
    ReleaseMutex(Device^.McuMutex);
    Exit;
  end;
  Device^.LastActivity := UptimeMilliseconds;
  Sequence := NextMcuSequence(Device^.Sequence);
  if Wait then
  begin
    Device^.AnswerReady := False;
    ResetEvent(Device^.AnswerDone);
    Device^.WaitSequence := Sequence;
  end;
  if not QueueMcuMessage(Device, Device^.TransmitMcu, Command, Payload, Length, Sequence) then
  begin
    Device^.WaitSequence := -1;
    ReleaseMutex(Device^.McuMutex);
    SayDevice(Device, 'the command ring stayed full');
    SayEnd;
    Exit;
  end;
  if not Wait then
  begin
    Status := 0;
    ReleaseMutex(Device^.McuMutex);
    Exit(True);
  end;
  Deadline := UptimeMilliseconds + McuTimeoutMilliseconds;
  repeat
    Now := UptimeMilliseconds;
    if Now >= Deadline then
      Break;
    if not Device^.AnswerReady then
      WaitForEventWithOptions(Device^.AnswerDone, Deadline - Now, False);
    { mt76_mcu_get_response: a reset ends the wait. }
    if Device^.McuResetting then
      Break;
    if Device^.AnswerReady then
    begin
      ReadMcuEvent(@Device^.Answer[0], Device^.AnswerLength, Event);
      if McuAnswerStatus(Command, Event, Status) then
      begin
        if Answer <> nil then
        begin
          Copy := Event.PayloadLength;
          if Copy > AnswerCapacity then
            Copy := AnswerCapacity;
          if Copy > 0 then
            MoveMemory(Answer, Event.Payload, Copy);
          AnswerLength := Copy;
        end;
        Result := True;
        Break;
      end;
      { An answer for another unified command: keep waiting. }
      Device^.AnswerReady := False;
    end;
  until False;
  Device^.WaitSequence := -1;
  ReleaseMutex(Device^.McuMutex);
  if Result then
    Device^.McuTimeoutsInRow := 0;
  if not Result then
  begin
    if Device^.McuResetting then
      Exit;
    Inc(Device^.McuTimeouts);
    Inc(Device^.McuTimeoutsInRow);
    { mt7921_mcu_parse_response: a command not answered resets the chip
      (mt792x_reset, whose work is mt7921_mac_reset_work:
      MediatekWireless.Reset). Without a reset handler (the chip not yet
      up), McuTimeoutsBeforeRecovery in a row go to the device's
      recovery, which restarts the driver around a reset of the
      function. }
    if Assigned(Device^.ResetRequest) then
      Device^.ResetRequest(Device^.HandlerContext, 'MCU command not answered')
    else if Device^.McuTimeoutsInRow = McuTimeoutsBeforeRecovery then
      ReportDeviceFailure(FindDeviceNodeOfBusDevice(DeviceBusPci, Device^.Pci), DeviceFailureDeviceError,
        'MCU commands not answered');
    SayDevice(Device, 'no answer to MCU command 0x');
    DebugWriteHex(Command, 8);
    DebugWrite(' (sequence ');
    DebugWriteDecimal(Sequence);
    DebugWrite(')');
    SayEnd;
    { Where answers have been arriving (the event ring routing). }
    if Device^.McuTimeouts <= 3 then
      ReportEventRings(Device, 'after the timeout');
  end;
end;

function SendMcu(Device: PMediatekDevice; Command: LongWord; Payload: Pointer; Length: Integer;
  Wait: Boolean; out Status: LongInt): Boolean;
var
  Ignored: Integer;
begin
  Result := SendMcuCommand(Device, Command, Payload, Length, Wait, Status, nil, 0, Ignored);
end;

function SendFirmwareData(Device: PMediatekDevice; Data: PByte; Length: LongWord): Boolean;
var
  Chunk: LongWord;
  Sequence: Byte;
begin
  Result := False;
  AcquireMutex(Device^.McuMutex);
  while Length > 0 do
  begin
    Chunk := Length;
    if Chunk > FirmwareChunkBytes then
      Chunk := FirmwareChunkBytes;
    Sequence := NextMcuSequence(Device^.Sequence);
    if not QueueMcuMessage(Device, Device^.TransmitFirmware, McuFirmwareScatter, Data, Chunk, Sequence) then
    begin
      ReleaseMutex(Device^.McuMutex);
      SayDevice(Device, 'the firmware download ring stayed full');
      SayEnd;
      Exit;
    end;
    Inc(Data, Chunk);
    Dec(Length, Chunk);
  end;
  ReleaseMutex(Device^.McuMutex);
  Result := True;
end;

{ --- Data tokens ---------------------------------------------------------------- }

function AllocateToken(Device: PMediatekDevice): Integer;
var
  Index: Integer;
  PreviousLevel: TPriorityLevel;
begin
  Result := -1;
  PreviousLevel := AcquireSpinLock(Device^.TokenLock);
  if Device^.Asleep then
  begin
    ReleaseSpinLock(Device^.TokenLock, PreviousLevel);
    if Assigned(Device^.WakeRequest) then
      Device^.WakeRequest(Device^.HandlerContext);
    Exit;
  end;
  Device^.LastActivity := UptimeMilliseconds;
  for Index := 0 to TokenCount - 1 do
    if not Device^.TokenBusy[Index] then
    begin
      Device^.TokenBusy[Index] := True;
      Dec(Device^.TokensFree);
      Result := Index;
      Break;
    end;
  ReleaseSpinLock(Device^.TokenLock, PreviousLevel);
end;

procedure FreeToken(Device: PMediatekDevice; Token: Integer);
var
  PreviousLevel: TPriorityLevel;
begin
  if (Token < 0) or (Token >= TokenCount) then
    Exit;
  PreviousLevel := AcquireSpinLock(Device^.TokenLock);
  if Device^.TokenBusy[Token] then
  begin
    Device^.TokenBusy[Token] := False;
    Inc(Device^.TokensFree);
  end;
  ReleaseSpinLock(Device^.TokenLock, PreviousLevel);
end;

function QueueDataToken(Device: PMediatekDevice; Token: Integer): Boolean;
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(Device^.TransmitData.Lock);
  CleanTransmitRing(Device^.TransmitData);
  Result := QueueTransmitAddress(Device^.TransmitData, Device^.Tokens[Token].DeviceAddress, TokenHeaderBytes);
  ReleaseSpinLock(Device^.TransmitData.Lock, PreviousLevel);
end;

end.
