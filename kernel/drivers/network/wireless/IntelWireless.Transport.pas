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

  Translated in part from Linux's iwlwifi driver
  (drivers/net/wireless/intel/iwlwifi), dual licensed GPL-2.0 OR
  BSD-3-Clause, used here under its BSD licence:

  Copyright (C) 2005-2014, 2018-2025 Intel Corporation
  Copyright (C) 2013-2015 Intel Mobile Communications GmbH
  Copyright (C) 2016-2017 Intel Deutschland GmbH
  All rights reserved.

  Redistribution and use in source and binary forms, with or without
  modification, are permitted provided that the following conditions
  are met:

   * Redistributions of source code must retain the above copyright
     notice, this list of conditions and the following disclaimer.
   * Redistributions in binary form must reproduce the above copyright
     notice, this list of conditions and the following disclaimer in
     the documentation and/or other materials provided with the
     distribution.
   * Neither the name Intel Corporation nor the names of its
     contributors may be used to endorse or promote products derived
     from this software without specific prior written permission.

  THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
  "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
  LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
  A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
  OWNER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
  SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
  LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
  DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
  THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
  (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
  OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
}

{
  The PCIe transport of the AX210 family ("gen3": iwlwifi's
  pcie/gen1_2/trans-gen2.c, tx-gen2.c, rx.c and ctxt-info-v2.c):

    - register access: the CSR block, the peripheral (PRPH) window and
      the device's SRAM through the host bus (with "MAC access" held);
    - preparing the card (NIC ready), the software reset, APM init
      (iwl_pcie_gen2_apm_init: chicken bits, HPET, HAP wake, INIT_DONE
      and the MAC clock);
    - the receive queue: 512 free-buffer descriptors (iwl_rx_transfer_desc:
      an id and a 64-bit address) of 4 KiB buffers, 512 32-byte completion
      descriptors the device fills (iwl_rx_completion_desc), and the
      16-bit "closed" index it writes; packets in a buffer follow each
      other, each its length word then the command header, 64-byte
      aligned;
    - transmit queues of 256-byte TFH descriptors (up to 25 buffers each)
      with a byte-count table, each slot's bytes copied into a page of its
      own: the command queue (128 entries, the one the boot gives the
      firmware) and the data queues the firmware allocates
      (SCD_QUEUE_CONFIG);
    - the context-info boot (v2): the firmware's sections and the IML in
      DMA memory, the PRPH scratch and context info built by
      IntelWireless.ContextInfo; kicked through CSR_CTXT_INFO_ADDR,
      CSR_IML_* and AUTO_FUNC_BOOT_ENA, the boot LTR (discrete) or the
      IML spin (integrated), then UREG_CPU_INIT_RUN; at the ALIVE
      interrupt the free receive buffers are given to the RFH the
      firmware has just set up (the restock), so the ALIVE notification
      can arrive;
    - interrupts: MSI-X (every cause mapped to vector 0, auto-masked) or
      MSI (CSR_INT), and a 20 ms poll as well, so a mis-routed interrupt
      only slows things down;
    - host commands with the wide header, one at a time, waiting for the
      answer; waiting for a notification.

  Notifications and frames go to the operation layer's handler
  (IntelWireless.Operation) from the deferred routine.
}
unit IntelWireless.Transport;

{$mode objfpc}
{$pointermath on}

interface

uses
  IntelWireless.QueueSizes,
  IntelWireless.RingIndices,
  Kernel.SpinLock,
  Kernel.Mutex,
  Kernel.Events,
  Kernel.DeferredCalls,
  Kernel.Timers,
  Io.Pci,
  Io.Dma,
  Io.PciMessageInterrupts,
  IntelWireless.FirmwareFile,
  IntelWireless.ContextInfo;

const
  ReceiveBufferCount = 512;
  ReceiveBufferBytes = 4096;
  CommandQueueSize = 128;
  TfdBytes = 256;
  SlotBytes = 4096;
  ByteCountEntries = 1024;
  ResponseCapacity = 4096;
  CommandTimeoutMilliseconds = 2000;

type
  TPacketHandler = procedure(Context: Pointer; Group, Command: Byte; Sequence: Word; Payload: PByte;
    Length: Integer);
  THardwareEvent = procedure(Context: Pointer; Causes: LongWord);

  PTransmitQueue = ^TTransmitQueue;
  TTransmitQueue = record
    Active: Boolean;
    Id: Integer;
    { The entries the firmware is told of; the ring and the slots are
      allocated for Capacity (the most this queue was ever given). }
    Size: Integer;
    Capacity: Integer;
    Ring: TDmaBuffer;
    ByteCounts: TDmaBuffer;
    Slots: PDmaBuffer;
    WritePointer: Word;
    ReadPointer: Word;
    Lock: TSpinLock;
    { Statuses whose index was not in use (iwl_pcie_reclaim's "out of
      range"): nothing was reclaimed. }
    ReclaimOutOfRange: QWord;
  end;

  PIntelTransport = ^TIntelTransport;
  TIntelTransport = record
    Pci: PPciDevice;
    Registers: PByte;
    RegistersBytes: QWord;
    Dma: TDmaAttributes;
    HardwareRevision: LongWord;
    RadioId: LongWord;
    MacType: LongWord;
    RadioType: LongWord;
    { An AX211 (in the chipset): no LTR write at the boot, the IML spin
      instead (iwl_pcie_set_ltr). }
    Integrated: Boolean;
    InterruptKind: TPciInterruptKind;

    { Receive. }
    FreeRing: TDmaBuffer;
    UsedRing: TDmaBuffer;
    Status: TDmaBuffer;
    Buffers: array[0..ReceiveBufferCount - 1] of TDmaBuffer;
    ReadIndex: Integer;
    WriteIndex: Integer;
    ReceiveLock: TSpinLock;
    { rxq->next_rb_is_fragment: the buffers of a packet spread over
      several are passed over up to its last (IntelWireless.RingIndices). }
    NextBufferIsFragment: Boolean;
    { Buffers passed over so (iwlwifi discards them too). }
    FragmentedBuffers: QWord;

    { Transmit. }
    CommandQueue: TTransmitQueue;

    { The boot. }
    ContextInfo: TDmaBuffer;
    PrphScratch: TDmaBuffer;
    PrphInfo: TDmaBuffer;
    Iml: TDmaBuffer;
    Sections: array[0..MaximumSections - 1] of TDmaBuffer;
    SectionCount: Integer;
    PnvmBuffers: array[0..MaximumPnvmChunks - 1] of TDmaBuffer;
    PnvmDescriptors: TDmaBuffer;
    PnvmCount: Integer;
    { Between the kick and ALIVE: the ALIVE interrupt means the firmware
      has configured the receive frame handler (RFH), whose free-buffer
      write index is then given again (iwlwifi restocks there). }
    Booting: Boolean;
    AliveInterruptSeen: Boolean;
    ImlLoaded: Boolean;
    RestockCount: Integer;

    { Commands and waits. }
    CommandMutex: TMutex;
    CommandDone: TEvent;
    WaitingIndex: Integer;
    { The group and command (group shl 8 or command) sent in each command
      queue slot, by the sequence's index: what a REPLY_ERROR names. }
    CommandHistory: array[0..CommandQueueSize - 1] of Word;
    CommandFinished: Boolean;
    WaitGroup, WaitCommand: Integer;
    WaitFinished: Boolean;
    Response: array[0..ResponseCapacity - 1] of Byte;
    ResponseLength: Integer;
    ResponseGroup, ResponseCommand: Byte;

    { Interrupts and the deferred routine. }
    PendingCauses: PtrUInt;
    ServiceCall: TDeferredCall;
    PollTimer: TTimer;
    PollCall: TDeferredCall;
    Stopped: Boolean;
    { The firmware reported an error: commands fail at once instead of
      waiting out their time (cleared when the device starts again). }
    FirmwareError: Boolean;
    Handler: TPacketHandler;
    HardwareHandler: THardwareEvent;
    HandlerContext: Pointer;
  end;

function ReadRegister(Transport: PIntelTransport; Offset: LongWord): LongWord;
procedure WriteRegister(Transport: PIntelTransport; Offset: LongWord; Value: LongWord);
procedure SetRegisterBits(Transport: PIntelTransport; Offset, Bits: LongWord);
procedure ClearRegisterBits(Transport: PIntelTransport; Offset, Bits: LongWord);
function PollRegister(Transport: PIntelTransport; Offset, Mask, Value: LongWord; Microseconds: LongWord): Boolean;
function ReadPrph(Transport: PIntelTransport; Address: LongWord): LongWord;
procedure WritePrph(Transport: PIntelTransport; Address, Value: LongWord);
{ Count words of SRAM from Address into Words. }
function ReadDeviceMemory(Transport: PIntelTransport; Address: LongWord; Words: PLongWord; Count: Integer): Boolean;

{ Maps BAR 0 and reads the revision and radio; False if the BAR is
  missing. }
function OpenTransport(Transport: PIntelTransport; Pci: PPciDevice): Boolean;
{ Prepares the card, resets it, runs APM init; reads the MAC address. }
function StartHardware(Transport: PIntelTransport; out Address: array of Byte): Boolean;
{ Allocates rings and buffers (once). }
function AllocateTransport(Transport: PIntelTransport): Boolean;
procedure ConnectTransportInterrupt(Transport: PIntelTransport);
{ iwl_trans_pcie_free's free_irq (a driver's stop, the device stopped):
  the interrupt disconnected, the poll timer and deferred routines out
  of the way. Passive level. }
procedure DisconnectTransportInterrupt(Transport: PIntelTransport);
{ Copies the firmware into DMA memory, writes the context info and
  kicks the boot. }
function StartFirmware(Transport: PIntelTransport; const Image: TFirmwareImage): Boolean;
{ After alive: interrupts on, the poll timer running. }
procedure FirmwareAlive(Transport: PIntelTransport);
{ Copies the PNVM chunks into DMA memory and sets the scratch. }
function LoadPnvm(Transport: PIntelTransport; const Pnvm: TPnvmImage; Fragmented: Boolean): Boolean;
{ Stops the device (interrupts off, reset, rings emptied). }
procedure StopDevice(Transport: PIntelTransport);
{ D3 with the firmware kept running (Wake-on-WLAN; iwlwifi's
  iwl_trans_pcie_d3_suspend for the AX210 family): persistence on, the
  ISR6 doorbell's suspend, the firmware's sleep notification in the PRPH
  info (0xD3), interrupts off, MAC access and INIT_DONE released. False
  if the firmware did not confirm. }
function SuspendDeviceToD3(Transport: PIntelTransport): Boolean;
{ Back from D3 (iwl_trans_pcie_d3_resume): the NIC woken, interrupts on,
  the resume doorbell and its notification (0xD0). False if the device
  was reset meanwhile or the firmware did not answer. }
function ResumeDeviceFromD3(Transport: PIntelTransport): Boolean;

{ Sends a host command and waits for its answer (which is left in
  Transport^.Response). Passive level. }
function SendCommand(Transport: PIntelTransport; Group, Command: Byte; Data: PByte; Length: Integer): Boolean;
{ Waits for a notification (Group, Command), at most Milliseconds; its
  payload is left in Response. Call ArmWait first, before what causes
  it. }
procedure ArmWait(Transport: PIntelTransport; Group, Command: Integer);
{ The firmware stopped with an error: the command waiting is let go. Any
  level. }
procedure NoteFirmwareError(Transport: PIntelTransport);
function WaitArmed(Transport: PIntelTransport; Milliseconds: LongWord): Boolean;

{ A transmit queue of Size entries (its DMA memory), at most
  MaximumQueueSize; memory once allocated is kept for a smaller size. }
function AllocateTransmitQueue(Transport: PIntelTransport; Queue: PTransmitQueue; Size: Integer): Boolean;
{ A frame through a data queue: the TX command (Command, CommandLength
  bytes with the 802.11 header at its end, padded as told), then Payload.
  Dispatch level or below; False when the queue is full. }
function TransmitFrame(Transport: PIntelTransport; Queue: PTransmitQueue; Command: PByte; CommandLength: Integer;
  FrameLength: Integer; Payload: PByte; PayloadLength: Integer): Boolean;
{ iwl_pcie_reclaim: the firmware reports Ssn as the next entry to
  reclaim (modulo the queue's size); False, and counted, when the entry
  before it is not in use. }
function ReclaimQueue(Queue: PTransmitQueue; Ssn: Word): Boolean;
{ The group (high byte) and command (low byte) last sent with the command
  sequence Sequence; $FFFF if none was. }
function CommandOfSequence(Transport: PIntelTransport; Sequence: Word): Word;
{ Takes received packets now (also from the deferred routine). }
procedure ServiceReceive(Transport: PIntelTransport);

implementation

uses
  IntelWireless.Bytes,
  Runtime.Memory,
  Memory.KernelHeap,
  Runtime.Atomic,
  Memory.DeviceMapping,
  Io.PlatformDevices,
  Io.NodeDma,
  Io.PciLineInterrupts,
  Kernel.Arch.TrapFrame,
  Kernel.PriorityLevel,
  Kernel.Scheduler,
  Kernel.Threads,
  Kernel.Clock,
  IntelWireless.Registers,
  Debug.Output;

const
  PollMilliseconds = 20;

procedure Say(Transport: PIntelTransport; Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('iwlwifi');
  DebugWriteHex(Transport^.Pci^.Bus, 2);
  DebugWrite(':');
  DebugWriteHex(Transport^.Pci^.Device, 2);
  DebugWrite('.');
  DebugWriteDecimal(Transport^.Pci^.FunctionNumber);
  DebugWrite(': ');
  DebugWrite(Text);
end;

procedure SayEnd;
begin
  DebugWriteLine('');
  DebugEndMessage;
end;

function ReadRegister(Transport: PIntelTransport; Offset: LongWord): LongWord;
begin
  Result := PLongWord(Transport^.Registers + Offset)^;
  FullMemoryBarrier;
end;

procedure WriteRegister(Transport: PIntelTransport; Offset: LongWord; Value: LongWord);
begin
  FullMemoryBarrier;
  PLongWord(Transport^.Registers + Offset)^ := Value;
end;

procedure WriteRegister8(Transport: PIntelTransport; Offset: LongWord; Value: Byte);
begin
  FullMemoryBarrier;
  PByte(Transport^.Registers + Offset)^ := Value;
end;

procedure WriteRegister64(Transport: PIntelTransport; Offset: LongWord; Value: QWord);
begin
  WriteRegister(Transport, Offset, LongWord(Value));
  WriteRegister(Transport, Offset + 4, LongWord(Value shr 32));
end;

procedure SetRegisterBits(Transport: PIntelTransport; Offset, Bits: LongWord);
begin
  WriteRegister(Transport, Offset, ReadRegister(Transport, Offset) or Bits);
end;

procedure ClearRegisterBits(Transport: PIntelTransport; Offset, Bits: LongWord);
begin
  WriteRegister(Transport, Offset, ReadRegister(Transport, Offset) and not Bits);
end;

{ About a microsecond: a register read. }
procedure Stall(Transport: PIntelTransport; Microseconds: LongWord);
var
  Index: LongWord;
begin
  for Index := 1 to Microseconds do
    ReadRegister(Transport, CsrHardwareRevision);
end;

function PollRegister(Transport: PIntelTransport; Offset, Mask, Value: LongWord; Microseconds: LongWord): Boolean;
var
  Waited: LongWord;
begin
  Waited := 0;
  repeat
    if (ReadRegister(Transport, Offset) and Mask) = Value then
      Exit(True);
    Stall(Transport, 10);
    Inc(Waited, 10);
  until Waited >= Microseconds;
  Result := (ReadRegister(Transport, Offset) and Mask) = Value;
end;

function GrabNicAccess(Transport: PIntelTransport): Boolean;
begin
  SetRegisterBits(Transport, CsrGeneralControl, GeneralControlMacAccessRequest);
  { MAC clock ready and not going to sleep (bit 4). }
  Result := PollRegister(Transport, CsrGeneralControl, GeneralControlMacClockReady or $10,
    GeneralControlMacClockReady, 15000);
end;

procedure ReleaseNicAccess(Transport: PIntelTransport);
begin
  ClearRegisterBits(Transport, CsrGeneralControl, GeneralControlMacAccessRequest);
end;

function ReadPrph(Transport: PIntelTransport; Address: LongWord): LongWord;
begin
  Result := $A5A5A5A5;
  if not GrabNicAccess(Transport) then
    Exit;
  WriteRegister(Transport, HbusTargetPrphReadAddress, (Address and $00FFFFFF) or (3 shl 24));
  Result := ReadRegister(Transport, HbusTargetPrphReadData);
  ReleaseNicAccess(Transport);
end;

procedure WritePrph(Transport: PIntelTransport; Address, Value: LongWord);
begin
  if not GrabNicAccess(Transport) then
    Exit;
  WriteRegister(Transport, HbusTargetPrphWriteAddress, (Address and $00FFFFFF) or (3 shl 24));
  WriteRegister(Transport, HbusTargetPrphWriteData, Value);
  ReleaseNicAccess(Transport);
end;

function ReadDeviceMemory(Transport: PIntelTransport; Address: LongWord; Words: PLongWord; Count: Integer): Boolean;
var
  Index: Integer;
begin
  Result := GrabNicAccess(Transport);
  if not Result then
    Exit;
  WriteRegister(Transport, HbusTargetMemoryReadAddress, Address);
  for Index := 0 to Count - 1 do
    Words[Index] := ReadRegister(Transport, HbusTargetMemoryReadData);
  ReleaseNicAccess(Transport);
end;

function OpenTransport(Transport: PIntelTransport; Pci: PPciDevice): Boolean;
var
  Bar: TPciBar;
begin
  Result := False;
  Transport^.Pci := Pci;
  if not PciReadBar(Pci, 0, Bar) or Bar.IsIoPort then
    Exit;
  GetPciFunctionDmaAttributes(Pci, Transport^.Dma);
  PciEnableDevice(Pci, True);
  Transport^.Registers := PByte(MapDeviceMemory(Bar.PhysicalAddress, Bar.SizeInBytes));
  if Transport^.Registers = nil then
    Exit;
  Transport^.RegistersBytes := Bar.SizeInBytes;
  InitializeMutex(Transport^.CommandMutex);
  InitializeEvent(Transport^.CommandDone, EventKindSynchronization, False);
  Transport^.HardwareRevision := ReadRegister(Transport, CsrHardwareRevision);
  Transport^.RadioId := ReadRegister(Transport, CsrHardwareRfId);
  Transport^.MacType := MacTypeOf(Transport^.HardwareRevision);
  Transport^.RadioType := RadioTypeOf(Transport^.RadioId);
  Result := True;
end;

function PrepareCard(Transport: PIntelTransport): Boolean;
var
  Attempt: Integer;
begin
  for Attempt := 0 to 10 do
  begin
    SetRegisterBits(Transport, CsrHardwareInterfaceConfig, HardwareConfigNicReady);
    if PollRegister(Transport, CsrHardwareInterfaceConfig, HardwareConfigNicReady, HardwareConfigNicReady,
      50000) then
    begin
      { iwl_pcie_set_hw_ready: tell the management engine we own it. }
      SetRegisterBits(Transport, CsrMailboxSet, MailboxOsAlive);
      Exit(True);
    end;
    { iwl_pcie_prepare_card_hw: ask the ME to give the device up. }
    SetRegisterBits(Transport, CsrHardwareInterfaceConfig, HardwareConfigPrepare);
    SleepMilliseconds(10);
  end;
  Result := False;
end;

{ iwl_pcie_conf_msix_hw: the device signals by MSI-X only once UREG_CHICK
  says so (else by CSR_INT and MSI); written after each reset, with the
  MAC clock running. }
procedure ConfigureInterruptMode(Transport: PIntelTransport);
begin
  if Transport^.InterruptKind = PciInterruptExtendedMessage then
    WritePrph(Transport, PrphUmacChicken + UmacPrphOffset, ChickenMsixEnable)
  else
    WritePrph(Transport, PrphUmacChicken + UmacPrphOffset, ChickenMsiEnable);
end;

function StartHardware(Transport: PIntelTransport; out Address: array of Byte): Boolean;
var
  Low, High: LongWord;
  Index: Integer;
begin
  Result := False;
  if not PrepareCard(Transport) then
  begin
    Say(Transport, 'the card did not become ready (NIC_READY); another owner holds it?');
    SayEnd;
    Exit;
  end;
  { iwl_trans_pcie_sw_reset. }
  SetRegisterBits(Transport, CsrReset, ResetSoftware);
  SleepMilliseconds(6);
  { APM init (gen2). }
  SetRegisterBits(Transport, CsrGioChickenBits, ChickenL1aNoL0sRx);
  SetRegisterBits(Transport, CsrDebugHpetMemory, HpetMemoryValue);
  SetRegisterBits(Transport, CsrHardwareInterfaceConfig, HardwareConfigHapWake);
  { iwl_pcie_apm_config: L0s is never supported. }
  SetRegisterBits(Transport, CsrGio, GioL0sDisabled);
  SetRegisterBits(Transport, CsrGeneralControl, GeneralControlInitDone);
  if not PollRegister(Transport, CsrGeneralControl, GeneralControlMacClockReady, GeneralControlMacClockReady,
    25000) then
  begin
    Say(Transport, 'the MAC clock did not come up (APM init)');
    SayEnd;
    Exit;
  end;
  ConfigureInterruptMode(Transport);
  { The MAC address: the OEM's strap fuses, else the OTP's. }
  Low := ReadRegister(Transport, CsrMacAddressStrap0);
  High := ReadRegister(Transport, CsrMacAddressStrap1);
  if ((Low = 0) and ((High and $FFFF) = 0)) or (Low = $FFFFFFFF) or ((Low and $01000000) <> 0) then
  begin
    Low := ReadRegister(Transport, CsrMacAddressOtp0);
    High := ReadRegister(Transport, CsrMacAddressOtp1);
  end;
  Address[0] := (Low shr 24) and $FF;
  Address[1] := (Low shr 16) and $FF;
  Address[2] := (Low shr 8) and $FF;
  Address[3] := Low and $FF;
  Address[4] := (High shr 8) and $FF;
  Address[5] := High and $FF;
  for Index := 0 to 5 do
    if Address[Index] <> 0 then
      Exit(True);
  Say(Transport, 'no MAC address in the fuses');
  SayEnd;
end;

function AllocateTransmitQueue(Transport: PIntelTransport; Queue: PTransmitQueue; Size: Integer): Boolean;
var
  Index: Integer;
  Slots: PDmaBuffer;
begin
  Result := False;
  if (Size <= 0) or (Size > MaximumQueueSize) then
    Exit;
  if Size <= Queue^.Capacity then
  begin
    Queue^.Size := Size;
    Exit(True);
  end;
  Slots := PDmaBuffer(AllocateZeroedKernelMemory(QWord(Size) * SizeOf(TDmaBuffer)));
  if Slots = nil then
    Exit;
  if Queue^.Slots <> nil then
  begin
    Move(Queue^.Slots^, Slots^, Queue^.Capacity * SizeOf(TDmaBuffer));
    FreeKernelMemory(Queue^.Slots);
  end;
  Queue^.Slots := Slots;
  if Queue^.Ring.Address <> nil then
    FreeDmaBuffer(Queue^.Ring);
  if not AllocateAlignedDmaBuffer(Transport^.Dma, Size * TfdBytes, 256, DmaShared, Queue^.Ring) then
  begin
    Queue^.Size := 0;
    Exit;
  end;
  if Queue^.ByteCounts.Address = nil then
    if not AllocateDmaBuffer(Transport^.Dma, ByteCountEntries * 2, DmaShared, Queue^.ByteCounts) then
      Exit;
  for Index := Queue^.Capacity to Size - 1 do
  begin
    if not AllocateDmaBuffer(Transport^.Dma, SlotBytes, DmaShared, Queue^.Slots[Index]) then
      Exit;
    Queue^.Capacity := Index + 1;
  end;
  Queue^.Size := Size;
  Result := True;
end;

function AllocateTransport(Transport: PIntelTransport): Boolean;
var
  Index: Integer;
begin
  Result := False;
  if Transport^.FreeRing.Address = nil then
  begin
    if not AllocateDmaBuffer(Transport^.Dma, ReceiveBufferCount * 16, DmaShared, Transport^.FreeRing) or
      not AllocateDmaBuffer(Transport^.Dma, ReceiveBufferCount * 32, DmaShared, Transport^.UsedRing) or
      not AllocateDmaBuffer(Transport^.Dma, 4096, DmaShared, Transport^.Status) or
      not AllocateDmaBuffer(Transport^.Dma, ContextInfoBytes, DmaShared, Transport^.ContextInfo) or
      not AllocateDmaBuffer(Transport^.Dma, PrphScratchBytes, DmaShared, Transport^.PrphScratch) or
      not AllocateDmaBuffer(Transport^.Dma, 4096, DmaShared, Transport^.PrphInfo) then
      Exit;
    for Index := 0 to ReceiveBufferCount - 1 do
      if not AllocateDmaBuffer(Transport^.Dma, ReceiveBufferBytes, DmaShared, Transport^.Buffers[Index]) then
        Exit;
  end;
  if not AllocateTransmitQueue(Transport, @Transport^.CommandQueue, CommandQueueSize) then
    Exit;
  Result := True;
end;

{ The receive and command rings as at a fresh start. }
procedure ResetRings(Transport: PIntelTransport);
var
  Index: Integer;
  Descriptor: PByte;
begin
  FillMemory(Transport^.UsedRing.Address, ReceiveBufferCount * 32, 0);
  FillMemory(Transport^.Status.Address, 4096, 0);
  FillMemory(Transport^.FreeRing.Address, ReceiveBufferCount * 16, 0);
  { All buffers but one posted (iwlwifi posts queue size - 1). }
  for Index := 0 to ReceiveBufferCount - 2 do
  begin
    Descriptor := Transport^.FreeRing.Address + Index * 16;
    { rbid (the buffer's number plus one), reserved, the address. }
    PWord(Descriptor)^ := Index + 1;
    PWord(Descriptor + 2)^ := 0;
    PLongWord(Descriptor + 4)^ := 0;
    PQWord(Descriptor + 8)^ := Transport^.Buffers[Index].DeviceAddress;
  end;
  Transport^.ReadIndex := 0;
  Transport^.WriteIndex := ReceiveBufferCount - 1;
  FillMemory(Transport^.CommandQueue.Ring.Address, CommandQueueSize * TfdBytes, 0);
  Transport^.CommandQueue.WritePointer := 0;
  Transport^.CommandQueue.ReadPointer := 0;
  FillMemory(@Transport^.CommandHistory[0], SizeOf(Transport^.CommandHistory), $FF);
  Transport^.CommandQueue.Id := 0;
  Transport^.CommandQueue.Active := True;
end;

procedure EnableInterrupts(Transport: PIntelTransport);
var
  Index: Integer;
begin
  if Transport^.InterruptKind = PciInterruptExtendedMessage then
  begin
    { Every cause to vector 0 (non-auto-clear for the others). }
    for Index := 0 to 15 do
      WriteRegister8(Transport, MsixRxIvar + Index, 0);
    for Index := 0 to $3F do
      WriteRegister8(Transport, MsixIvar + Index, $80);
    WriteRegister(Transport, MsixFhCauses, $FFFFFFFF);
    WriteRegister(Transport, MsixHardwareCauses, $FFFFFFFF);
    WriteRegister(Transport, MsixFhMask, 0);
    WriteRegister(Transport, MsixHardwareMask, 0);
  end
  else
  begin
    WriteRegister(Transport, CsrInterrupt, $FFFFFFFF);
    WriteRegister(Transport, CsrFhInterruptStatus, $FFFFFFFF);
    WriteRegister(Transport, CsrInterruptMask, InterruptsUsed);
  end;
end;

procedure DisableInterrupts(Transport: PIntelTransport);
begin
  if Transport^.InterruptKind = PciInterruptExtendedMessage then
  begin
    WriteRegister(Transport, MsixFhMask, $FFFFFFFF);
    WriteRegister(Transport, MsixHardwareMask, $FFFFFFFF);
  end
  else
  begin
    WriteRegister(Transport, CsrInterruptMask, 0);
    WriteRegister(Transport, CsrInterrupt, $FFFFFFFF);
  end;
end;

{ --- Receive ------------------------------------------------------------- }

procedure DispatchPacket(Transport: PIntelTransport; Packet: PByte; Length: Integer);
var
  Command, Group: Byte;
  Sequence: Word;
  Payload: PByte;
  PayloadLength: Integer;
  Queue, Index: Integer;
begin
  Command := Packet[4];
  Group := Packet[5];
  Sequence := Packet[6] or (Word(Packet[7]) shl 8);
  Payload := Packet + 8;
  PayloadLength := Length - 4;
  if PayloadLength < 0 then
    Exit;
  Queue := (Sequence shr 8) and $1F;
  Index := Sequence and $FF;
  { An answer to the host command being waited for: on the command queue,
    not marked as an unsolicited frame (SEQ_RX_FRAME), its index. Some
    notifications come without that mark too (iwlwifi's "reclaim"
    check), so anything else goes on to the waits and the handler as
    every packet does in iwl_pcie_rx_handle_rb. }
  if ((Sequence and $8000) = 0) and (Queue = 0) and (Command <> $1C) and (Transport^.WaitingIndex >= 0) and
    (Index = (Transport^.WaitingIndex and $FF)) then
  begin
    Transport^.CommandQueue.ReadPointer := Transport^.CommandQueue.WritePointer;
    if PayloadLength > ResponseCapacity then
      PayloadLength := ResponseCapacity;
    Move(Payload^, Transport^.Response[0], PayloadLength);
    Transport^.ResponseLength := PayloadLength;
    Transport^.ResponseGroup := Group;
    Transport^.ResponseCommand := Command;
    Transport^.CommandFinished := True;
    SignalEvent(Transport^.CommandDone);
    Exit;
  end;
  if (Transport^.WaitGroup >= 0) and (Command = Transport^.WaitCommand) and
    ((Group = Transport^.WaitGroup) or ((Group <= 1) and (Transport^.WaitGroup <= 1))) then
  begin
    if PayloadLength > ResponseCapacity then
      PayloadLength := ResponseCapacity;
    Move(Payload^, Transport^.Response[0], PayloadLength);
    Transport^.ResponseLength := PayloadLength;
    Transport^.ResponseGroup := Group;
    Transport^.ResponseCommand := Command;
    Transport^.WaitGroup := -1;
    Transport^.WaitFinished := True;
    SignalEvent(Transport^.CommandDone);
  end;
  if Assigned(Transport^.Handler) then
    Transport^.Handler(Transport^.HandlerContext, Group, Command, Sequence, Payload, PayloadLength);
end;

{ iwl_pcie_rx_handle_rb: the AX210 family puts one packet in a buffer
  (the loop ends after the first, rx.c:1413); what follows it in the
  buffer is left over from an earlier packet. }
procedure HandleBuffer(Transport: PIntelTransport; Buffer: PByte);
var
  Length: Integer;
begin
  if ReceiveBufferPacket(Buffer, ReceiveBufferBytes, Length) then
    DispatchPacket(Transport, Buffer, Length);
end;

{ iwl_pcie_rx_handle: the buffers the firmware closed since the last
  time, each handled (or passed over as part of a packet spread over
  several) and given back to the free ring; the write index to the RFH
  in multiples of 8 (iwl_pcie_rxq_inc_wr_ptr). }
procedure ServiceReceive(Transport: PIntelTransport);
var
  PreviousLevel: TPriorityLevel;
  Closed: Integer;
  Rbid: Integer;
  Completion, Descriptor: PByte;
  Count: Integer;
begin
  if Transport^.FreeRing.Address = nil then
    Exit;
  PreviousLevel := AcquireSpinLock(Transport^.ReceiveLock);
  Closed := PWord(Transport^.Status.Address)^ and $FFF;
  Count := 0;
  while (Transport^.ReadIndex <> (Closed mod ReceiveBufferCount)) and (Count < ReceiveBufferCount) do
  begin
    Completion := Transport^.UsedRing.Address + Transport^.ReadIndex * CompletionDescriptorBytes;
    Rbid := PWord(Completion + CompletionBufferIdOffset)^;
    if (Rbid >= 1) and (Rbid <= ReceiveBufferCount) then
    begin
      if TakeCompletedBuffer(Completion, Transport^.NextBufferIsFragment) then
        HandleBuffer(Transport, Transport^.Buffers[Rbid - 1].Address)
      else
        Inc(Transport^.FragmentedBuffers);
      FillMemory(Transport^.Buffers[Rbid - 1].Address, 8, 0);
      Descriptor := Transport^.FreeRing.Address + Transport^.WriteIndex * 16;
      PWord(Descriptor)^ := Rbid;
      PQWord(Descriptor + 8)^ := Transport^.Buffers[Rbid - 1].DeviceAddress;
      Transport^.WriteIndex := (Transport^.WriteIndex + 1) mod ReceiveBufferCount;
    end;
    Transport^.ReadIndex := (Transport^.ReadIndex + 1) mod ReceiveBufferCount;
    Inc(Count);
  end;
  if Count > 0 then
    WriteRegister(Transport, RfhFreeWriteIndex, Transport^.WriteIndex and not 7);
  ReleaseSpinLock(Transport^.ReceiveLock, PreviousLevel);
end;

{ iwl_pcie_rxmq_restock after the ALIVE interrupt: the firmware set up the
  RFH from the context info, its free-buffer write index starting at
  zero, so the buffers posted before the boot are given again; until then
  the firmware has nowhere to put the ALIVE notification. }
procedure RestockReceive(Transport: PIntelTransport);
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(Transport^.ReceiveLock);
  WriteRegister(Transport, RfhFreeWriteIndex, Transport^.WriteIndex and not 7);
  Inc(Transport^.RestockCount);
  ReleaseSpinLock(Transport^.ReceiveLock, PreviousLevel);
end;

{ --- Interrupts ---------------------------------------------------------- }

procedure HandleInterrupt(Frame: PTrapFrame; Context: Pointer);
var
  Transport: PIntelTransport;
  Causes, Fh: LongWord;
begin
  Transport := PIntelTransport(Context);
  if Transport^.InterruptKind = PciInterruptExtendedMessage then
  begin
    Fh := ReadRegister(Transport, MsixFhCauses);
    Causes := ReadRegister(Transport, MsixHardwareCauses);
    WriteRegister(Transport, MsixFhCauses, Fh);
    WriteRegister(Transport, MsixHardwareCauses, Causes);
    { Hardware causes in the low bits as CSR_INT has them. }
    AtomicOr(Transport^.PendingCauses, Causes or $80000000);
  end
  else
  begin
    Causes := ReadRegister(Transport, CsrInterrupt);
    if (Causes = 0) or (Causes = $FFFFFFFF) then
      Exit;
    WriteRegister(Transport, CsrInterrupt, Causes);
    WriteRegister(Transport, CsrFhInterruptStatus, ReadRegister(Transport, CsrFhInterruptStatus));
    AtomicOr(Transport^.PendingCauses, Causes);
  end;
  QueueDeferredCall(Transport^.ServiceCall);
end;

procedure ServiceDevice(Context: Pointer);
var
  Transport: PIntelTransport;
  Causes: PtrUInt;
begin
  Transport := PIntelTransport(Context);
  if Transport^.Stopped then
    Exit;
  Causes := AtomicExchange(Transport^.PendingCauses, 0);
  { The ALIVE cause is bit 0 in CSR_INT and in the MSI-X hardware causes
    alike. }
  if (Causes and InterruptAlive) <> 0 then
  begin
    Transport^.AliveInterruptSeen := True;
    RestockReceive(Transport);
  end;
  ServiceReceive(Transport);
  if ((Causes and (InterruptSoftwareError or InterruptHardwareError or InterruptRfKill or InterruptCtKill)) <> 0) and
    Assigned(Transport^.HardwareHandler) then
    Transport^.HardwareHandler(Transport^.HandlerContext, Causes);
  if Transport^.InterruptKind = PciInterruptExtendedMessage then
    WriteRegister(Transport, MsixAutomaskStatus, 1);
end;

{ During the boot the ALIVE cause is also looked for by the poll, in both
  CSR_INT and the MSI-X causes, so a mis-routed interrupt cannot leave
  the receive ring without buffers. }
procedure PollBootCauses(Transport: PIntelTransport);
var
  Legacy, Extended: LongWord;
begin
  Legacy := ReadRegister(Transport, CsrInterrupt);
  Extended := ReadRegister(Transport, MsixHardwareCauses);
  if (Legacy <> $FFFFFFFF) and ((Legacy and InterruptAlive) <> 0) then
  begin
    WriteRegister(Transport, CsrInterrupt, InterruptAlive);
    AtomicOr(Transport^.PendingCauses, InterruptAlive);
  end;
  if (Extended <> $FFFFFFFF) and ((Extended and MsixHardwareAlive) <> 0) then
  begin
    WriteRegister(Transport, MsixHardwareCauses, MsixHardwareAlive);
    AtomicOr(Transport^.PendingCauses, InterruptAlive);
  end;
end;

procedure PollDevice(Context: Pointer);
var
  Transport: PIntelTransport;
begin
  Transport := PIntelTransport(Context);
  if Transport^.Stopped then
    Exit;
  if Transport^.Booting then
    PollBootCauses(Transport);
  ServiceDevice(Context);
  SetTimer(Transport^.PollTimer, PollMilliseconds, Transport^.PollCall);
end;

procedure ConnectTransportInterrupt(Transport: PIntelTransport);
begin
  InitializeDeferredCall(Transport^.ServiceCall, @ServiceDevice, Transport);
  InitializeDeferredCall(Transport^.PollCall, @PollDevice, Transport);
  InitializeTimer(Transport^.PollTimer);
  Transport^.InterruptKind := ConnectPciInterrupt(Transport^.Pci, @HandleInterrupt, Transport);
  ConfigureInterruptMode(Transport);
end;

procedure DisconnectTransportInterrupt(Transport: PIntelTransport);
begin
  Transport^.Stopped := True;
  if Transport^.Registers <> nil then
    DisableInterrupts(Transport);
  if Transport^.InterruptKind <> PciInterruptNone then
    DisconnectPciInterrupt(Transport^.Pci, @HandleInterrupt, Transport);
  Transport^.InterruptKind := PciInterruptNone;
  CancelTimer(Transport^.PollTimer);
  CancelDeferredCall(Transport^.PollCall);
  CancelDeferredCall(Transport^.ServiceCall);
end;

{ --- The boot -------------------------------------------------------------- }

function CopyToDma(Transport: PIntelTransport; Data: PByte; Length: LongWord; var Buffer: TDmaBuffer): Boolean;
begin
  if Buffer.Address <> nil then
    FreeDmaBuffer(Buffer);
  Result := AllocateDmaBuffer(Transport^.Dma, Length, DmaShared, Buffer);
  if Result then
    Move(Data^, Buffer.Address^, Length);
end;

{ iwl_pcie_spin_for_iml: an integrated AX211's ROM does not set the LTR
  and the host cannot, so the device is kept busy by reading it until the
  IML reports it is done (at most 100 ms; ALIVE is waited for anyway). }
procedure SpinForIml(Transport: PIntelTransport);
var
  Deadline: QWord;
begin
  Deadline := UptimeMilliseconds + 100;
  repeat
    if (ReadRegister(Transport, MsixHardwareCauses) and MsixHardwareIml) <> 0 then
    begin
      Transport^.ImlLoaded := True;
      Exit;
    end;
    ReadRegister(Transport, CsrLtrLastMessage);
  until UptimeMilliseconds >= Deadline;
end;

function StartFirmware(Transport: PIntelTransport; const Image: TFirmwareImage): Boolean;
var
  Index: Integer;
  SectionAddresses: array[0..MaximumSections - 1] of QWord;
  Addresses: TContextInfoAddresses;
begin
  Result := False;
  ResetRings(Transport);
  WriteRegister(Transport, CsrUcodeDriverGp1Clear, Gp1SoftwareRfKill);
  WriteRegister(Transport, CsrUcodeDriverGp1Clear, Gp1CommandBlocked);
  WriteRegister(Transport, CsrInterrupt, $FFFFFFFF);
  { Interrupt coalescing (2048 us), as iwl_pcie_gen2_rx_init. }
  WriteRegister8(Transport, CsrInterruptCoalescing, $40);
  { No RFH write index yet: the firmware configures the RFH and the ring
    is restocked at the ALIVE interrupt (iwl_pcie_gen2_rx_init). }
  SetRegisterBits(Transport, CsrMacShadowControl, $800FFFFF);
  { The firmware's sections in DMA memory. }
  Transport^.SectionCount := 0;
  for Index := 0 to Image.SectionCount - 1 do
  begin
    if not CopyToDma(Transport, Image.Sections[Index].Data, Image.Sections[Index].Length,
      Transport^.Sections[Index]) then
    begin
      Say(Transport, 'no DMA memory for the firmware sections');
      SayEnd;
      Exit;
    end;
    Transport^.SectionCount := Index + 1;
  end;
  if not CopyToDma(Transport, Image.Iml, Image.ImlLength, Transport^.Iml) then
    Exit;
  { The PRPH scratch and the context info (IntelWireless.ContextInfo). }
  for Index := 0 to Transport^.SectionCount - 1 do
    SectionAddresses[Index] := Transport^.Sections[Index].DeviceAddress;
  BuildPrphScratch(Transport^.PrphScratch.Address, Transport^.HardwareRevision, Transport^.FreeRing.DeviceAddress,
    Image, SectionAddresses[0..Transport^.SectionCount - 1]);
  FillMemory(Transport^.PrphInfo.Address, PrphInfoPageBytes, 0);
  Addresses.PrphInfo := Transport^.PrphInfo.DeviceAddress;
  Addresses.CompletionIndex := Transport^.Status.DeviceAddress;
  Addresses.CommandRing := Transport^.CommandQueue.Ring.DeviceAddress;
  Addresses.CompletionRing := Transport^.UsedRing.DeviceAddress;
  Addresses.FreeRing := Transport^.FreeRing.DeviceAddress;
  Addresses.PrphScratch := Transport^.PrphScratch.DeviceAddress;
  Addresses.CommandRingEntries := CommandQueueSize;
  Addresses.CompletionRingEntries := ReceiveBufferCount;
  BuildContextInfo(Transport^.ContextInfo.Address, Addresses);
  { Interrupts for the boot (alive, errors). }
  Transport^.Booting := True;
  Transport^.AliveInterruptSeen := False;
  Transport^.ImlLoaded := False;
  Transport^.RestockCount := 0;
  EnableInterrupts(Transport);
  Transport^.FirmwareError := False;
  Transport^.Stopped := False;
  SetTimer(Transport^.PollTimer, PollMilliseconds, Transport^.PollCall);
  { Kick it (iwl_pcie_ctxt_info_v2_kick), set the LTR, then run the CPU
    (iwl_trans_pcie_gen2_start_fw). }
  WriteRegister64(Transport, CsrContextInfoAddress, Transport^.ContextInfo.DeviceAddress);
  WriteRegister64(Transport, CsrImlDataAddress, Transport^.Iml.DeviceAddress);
  WriteRegister(Transport, CsrImlSize, Image.ImlLength);
  SetRegisterBits(Transport, CsrContextInfoBootControl, ContextAutoFunctionBootEnable);
  if not Transport^.Integrated then
    WriteRegister(Transport, CsrLtrLongValueAd, LtrBootValue)
  else
    WriteRegister(Transport, MsixHardwareCauses, MsixHardwareIml);
  WritePrph(Transport, PrphCpuInitRun + UmacPrphOffset, 1);
  if Transport^.Integrated then
    SpinForIml(Transport);
  Result := True;
end;

procedure FirmwareAlive(Transport: PIntelTransport);
begin
  Transport^.Booting := False;
  EnableInterrupts(Transport);
end;

function LoadPnvm(Transport: PIntelTransport; const Pnvm: TPnvmImage; Fragmented: Boolean): Boolean;
var
  Index: Integer;
  Total: LongWord;
  Base: QWord;
  Contiguous: PByte;
begin
  Result := False;
  Total := 0;
  for Index := 0 to Pnvm.ChunkCount - 1 do
    Inc(Total, Pnvm.Chunks[Index].Length);
  if Fragmented then
  begin
    if (Transport^.PnvmDescriptors.Address = nil) and
      not AllocateDmaBuffer(Transport^.Dma, 64 * 8, DmaShared, Transport^.PnvmDescriptors) then
      Exit;
    FillMemory(Transport^.PnvmDescriptors.Address, 64 * 8, 0);
    for Index := 0 to Pnvm.ChunkCount - 1 do
    begin
      if not CopyToDma(Transport, Pnvm.Chunks[Index].Data, Pnvm.Chunks[Index].Length, Transport^.PnvmBuffers[Index]) then
        Exit;
      PQWord(Transport^.PnvmDescriptors.Address + Index * 8)^ := Transport^.PnvmBuffers[Index].DeviceAddress;
    end;
    Transport^.PnvmCount := Pnvm.ChunkCount;
    Base := Transport^.PnvmDescriptors.DeviceAddress;
  end
  else
  begin
    if Pnvm.ChunkCount <> 2 then
      Exit;
    if Transport^.PnvmBuffers[0].Address <> nil then
      FreeDmaBuffer(Transport^.PnvmBuffers[0]);
    if not AllocateDmaBuffer(Transport^.Dma, Total, DmaShared, Transport^.PnvmBuffers[0]) then
      Exit;
    Contiguous := Transport^.PnvmBuffers[0].Address;
    Move(Pnvm.Chunks[0].Data^, Contiguous^, Pnvm.Chunks[0].Length);
    Move(Pnvm.Chunks[1].Data^, Contiguous[Pnvm.Chunks[0].Length], Pnvm.Chunks[1].Length);
    Transport^.PnvmCount := 1;
    Base := Transport^.PnvmBuffers[0].DeviceAddress;
  end;
  SetScratchPnvm(Transport^.PrphScratch.Address, Base, Total);
  Result := True;
end;

procedure StopDevice(Transport: PIntelTransport);
begin
  Transport^.Stopped := True;
  Transport^.Booting := False;
  CancelTimer(Transport^.PollTimer);
  CancelDeferredCall(Transport^.ServiceCall);
  CancelDeferredCall(Transport^.PollCall);
  if Transport^.Registers = nil then
    Exit;
  DisableInterrupts(Transport);
  { Stop the bus master, then reset (iwl_pcie_gen2_apm_stop). }
  SetRegisterBits(Transport, CsrReset, ResetStopMaster);
  PollRegister(Transport, CsrReset, ResetMasterDisabled, ResetMasterDisabled, 100);
  SetRegisterBits(Transport, CsrReset, ResetSoftware);
  Stall(Transport, 1000);
  ClearRegisterBits(Transport, CsrGeneralControl, GeneralControlInitDone);
end;

{ --- D3 (Wake-on-WLAN) ------------------------------------------------------- }

const
  HardwareConfigPersistence = $40000000;
  Isr6Suspend = $00040000;
  Isr6Resume = $00080000;
  SleepStatusSuspend = $D3;
  SleepStatusResume = $D0;
  PrphInfoSleepNotification = 8;
  SleepHandshakeMilliseconds = 2000;
  ResetNevoReset = $00000010;

function WaitForSleepNotification(Transport: PIntelTransport; Expected: LongWord): Boolean;
var
  Waited: LongWord;
begin
  Result := False;
  if Transport^.PrphInfo.Address = nil then
    Exit;
  Waited := 0;
  repeat
    FullMemoryBarrier;
    if PLongWord(Transport^.PrphInfo.Address + PrphInfoSleepNotification)^ = Expected then
      Exit(True);
    Stall(Transport, 1000);
    Inc(Waited);
  until Waited >= SleepHandshakeMilliseconds;
end;

function SuspendDeviceToD3(Transport: PIntelTransport): Boolean;
begin
  SetRegisterBits(Transport, CsrHardwareInterfaceConfig, HardwareConfigPersistence);
  PLongWord(Transport^.PrphInfo.Address + PrphInfoSleepNotification)^ := 0;
  WritePrph(Transport, PrphDoorbellToIsr6 + UmacPrphOffset, Isr6Suspend);
  Result := WaitForSleepNotification(Transport, SleepStatusSuspend);
  Transport^.Stopped := True;
  CancelTimer(Transport^.PollTimer);
  CancelDeferredCall(Transport^.ServiceCall);
  CancelDeferredCall(Transport^.PollCall);
  DisableInterrupts(Transport);
  ClearRegisterBits(Transport, CsrGeneralControl, GeneralControlMacAccessRequest);
  ClearRegisterBits(Transport, CsrGeneralControl, GeneralControlInitDone);
end;

function ResumeDeviceFromD3(Transport: PIntelTransport): Boolean;
begin
  Result := False;
  SetRegisterBits(Transport, CsrGeneralControl, GeneralControlMacAccessRequest);
  { iwl_trans_activate_nic: INIT_DONE, then the MAC clock. }
  SetRegisterBits(Transport, CsrGeneralControl, GeneralControlInitDone);
  if not PollRegister(Transport, CsrGeneralControl, GeneralControlMacClockReady, GeneralControlMacClockReady,
    25000) then
    Exit;
  Transport^.Stopped := False;
  EnableInterrupts(Transport);
  SetTimer(Transport^.PollTimer, PollMilliseconds, Transport^.PollCall);
  ClearRegisterBits(Transport, CsrGeneralControl, GeneralControlMacAccessRequest);
  if (ReadRegister(Transport, CsrReset) and ResetNevoReset) <> 0 then
  begin
    Say(Transport, 'the device was reset during the suspend');
    SayEnd;
    Exit;
  end;
  PLongWord(Transport^.PrphInfo.Address + PrphInfoSleepNotification)^ := 0;
  WritePrph(Transport, PrphDoorbellToIsr6 + UmacPrphOffset, Isr6Resume);
  Result := WaitForSleepNotification(Transport, SleepStatusResume);
end;

{ --- Commands ------------------------------------------------------------------ }

procedure SetBuffer(Tfd: PByte; Number: Integer; Address: QWord; Length: Word);
begin
  PWord(Tfd + 2 + Number * 10)^ := Length;
  PQWord(Tfd + 4 + Number * 10)^ := Address;
end;

{ iwl_txq_gen2_tx puts nothing on a ring with fewer than 3 entries free
  (tx-gen2.c:744). }
function QueueHasRoom(Queue: PTransmitQueue): Boolean;
begin
  Result := QueueSpace(Queue^.ReadPointer, Queue^.WritePointer, Queue^.Size) >= 3;
end;

function SendCommand(Transport: PIntelTransport; Group, Command: Byte; Data: PByte; Length: Integer): Boolean;
var
  Queue: PTransmitQueue;
  Index: Integer;
  Slot: PByte;
  Tfd: PByte;
  Total, First: Integer;
  Sequence: Word;
  Deadline: QWord;
  Waited: QWord;
begin
  Result := False;
  if (Length + 8 > SlotBytes) or Transport^.Stopped or Transport^.FirmwareError then
    Exit;
  AcquireMutex(Transport^.CommandMutex);
  Queue := @Transport^.CommandQueue;
  Index := Queue^.WritePointer mod Queue^.Size;
  Slot := Queue^.Slots[Index].Address;
  { QUEUE_TO_SEQ(cmd_queue) | INDEX_TO_SEQ(txq->write_ptr)
    (iwl_pcie_gen2_enqueue_hcmd, tx-gen2.c:1319): the write pointer's
    low 8 bits, queue 0; the answer's index is taken modulo the window
    again (iwl_pcie_hcmd_complete). }
  Sequence := Queue^.WritePointer and $FF;
  Transport^.CommandHistory[Index] := (Word(Group) shl 8) or Command;
  { The wide header: command, group, sequence, length, reserved, version. }
  Slot[0] := Command;
  Slot[1] := Group;
  PWord(Slot + 2)^ := Sequence;
  PWord(Slot + 4)^ := Length;
  Slot[6] := 0;
  Slot[7] := 0;
  if Length > 0 then
    Move(Data^, Slot[8], Length);
  Total := Length + 8;
  Tfd := Queue^.Ring.Address + Index * TfdBytes;
  FillMemory(Tfd, TfdBytes, 0);
  First := Total;
  if First > 20 then
    First := 20;
  SetBuffer(Tfd, 0, Queue^.Slots[Index].DeviceAddress, First);
  PWord(Tfd)^ := 1;
  if Total > First then
  begin
    SetBuffer(Tfd, 1, Queue^.Slots[Index].DeviceAddress + First, Total - First);
    PWord(Tfd)^ := 2;
  end;
  Transport^.CommandFinished := False;
  Transport^.WaitingIndex := Sequence;
  ResetEvent(Transport^.CommandDone);
  Queue^.WritePointer := Queue^.WritePointer + 1;
  WriteRegister(Transport, HbusTargetWritePointer, Queue^.WritePointer or (LongWord(Queue^.Id) shl 16));
  Deadline := CommandTimeoutMilliseconds;
  Waited := 0;
  while not Transport^.CommandFinished and (Waited < Deadline) and not Transport^.FirmwareError do
  begin
    ServiceReceive(Transport);
    if Transport^.CommandFinished then
      Break;
    WaitForEventWithOptions(Transport^.CommandDone, 5, False);
    Inc(Waited, 5);
  end;
  Transport^.WaitingIndex := -1;
  Result := Transport^.CommandFinished;
  ReleaseMutex(Transport^.CommandMutex);
  if not Result and Transport^.FirmwareError then
  begin
    Say(Transport, 'command ');
    DebugWriteHex(Group, 1);
    DebugWrite('.');
    DebugWriteHex(Command, 2);
    DebugWrite(' dropped: the firmware stopped with an error');
    SayEnd;
  end
  else if not Result then
  begin
    Say(Transport, 'no answer to command ');
    DebugWriteHex(Group, 1);
    DebugWrite('.');
    DebugWriteHex(Command, 2);
    SayEnd;
  end;
end;

procedure NoteFirmwareError(Transport: PIntelTransport);
begin
  Transport^.FirmwareError := True;
  SignalEvent(Transport^.CommandDone);
end;

procedure ArmWait(Transport: PIntelTransport; Group, Command: Integer);
begin
  Transport^.WaitFinished := False;
  Transport^.WaitCommand := Command;
  Transport^.WaitGroup := Group;
end;

function WaitArmed(Transport: PIntelTransport; Milliseconds: LongWord): Boolean;
var
  Waited: LongWord;
begin
  Waited := 0;
  while not Transport^.WaitFinished and (Waited < Milliseconds) and not Transport^.FirmwareError do
  begin
    ServiceReceive(Transport);
    if Transport^.WaitFinished then
      Break;
    WaitForEventWithOptions(Transport^.CommandDone, 10, False);
    Inc(Waited, 10);
  end;
  Result := Transport^.WaitFinished;
  Transport^.WaitGroup := -1;
end;

{ --- Data ----------------------------------------------------------------- }

function TransmitFrame(Transport: PIntelTransport; Queue: PTransmitQueue; Command: PByte; CommandLength: Integer;
  FrameLength: Integer; Payload: PByte; PayloadLength: Integer): Boolean;
var
  PreviousLevel: TPriorityLevel;
  Index: Integer;
  Slot, Tfd: PByte;
  Total, Chunks, Buffers: Integer;
begin
  Result := False;
  if not Queue^.Active or Transport^.Stopped or (CommandLength + PayloadLength + 4 > SlotBytes) then
    Exit;
  PreviousLevel := AcquireSpinLock(Queue^.Lock);
  if not QueueHasRoom(Queue) then
  begin
    ReleaseSpinLock(Queue^.Lock, PreviousLevel);
    Exit;
  end;
  Index := Queue^.WritePointer mod Queue^.Size;
  Slot := Queue^.Slots[Index].Address;
  { The short command header: TX_CMD, group 0, the sequence. }
  Slot[0] := $1C;
  Slot[1] := 0;
  PWord(Slot + 2)^ := ((Queue^.Id and $1F) shl 8) or (Index and $FF);
  Move(Command^, Slot[4], CommandLength);
  Total := 4 + CommandLength;
  if PayloadLength > 0 then
    Move(Payload^, Slot[Total], PayloadLength);
  Tfd := Queue^.Ring.Address + Index * TfdBytes;
  FillMemory(Tfd, TfdBytes, 0);
  SetBuffer(Tfd, 0, Queue^.Slots[Index].DeviceAddress, 20);
  SetBuffer(Tfd, 1, Queue^.Slots[Index].DeviceAddress + 20, Total - 20);
  Buffers := 2;
  if PayloadLength > 0 then
  begin
    SetBuffer(Tfd, 2, Queue^.Slots[Index].DeviceAddress + Total, PayloadLength);
    Buffers := 3;
  end;
  PWord(Tfd)^ := Buffers;
  { The byte count: the frame's length and the TFD's 64-byte chunks. }
  Chunks := ((2 + Buffers * 10 + 63) div 64) - 1;
  PWord(Queue^.ByteCounts.Address + Index * 2)^ := (FrameLength and $3FFF) or (Chunks shl 14);
  Queue^.WritePointer := Queue^.WritePointer + 1;
  WriteRegister(Transport, HbusTargetWritePointer, Queue^.WritePointer or (LongWord(Queue^.Id) shl 16));
  ReleaseSpinLock(Queue^.Lock, PreviousLevel);
  Result := True;
end;

function CommandOfSequence(Transport: PIntelTransport; Sequence: Word): Word;
begin
  { SEQ_TO_INDEX, then iwl_txq_get_cmd_index. }
  Result := Transport^.CommandHistory[(Sequence and $FF) and (CommandQueueSize - 1)];
end;

function ReclaimQueue(Queue: PTransmitQueue; Ssn: Word): Boolean;
var
  PreviousLevel: TPriorityLevel;
  Count: Integer;
begin
  PreviousLevel := AcquireSpinLock(Queue^.Lock);
  Count := ReclaimCount(Queue^.ReadPointer, Queue^.WritePointer, Ssn, Queue^.Size);
  if Count > 0 then
    Queue^.ReadPointer := Word((LongWord(Queue^.ReadPointer) + LongWord(Count)) and $FFFF)
  else if Count < 0 then
    Inc(Queue^.ReclaimOutOfRange);
  ReleaseSpinLock(Queue^.Lock, PreviousLevel);
  Result := Count >= 0;
end;

end.
