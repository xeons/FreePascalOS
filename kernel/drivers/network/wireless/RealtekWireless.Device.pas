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

  Translated in part from Linux's rtw89 driver
  (drivers/net/wireless/realtek/rtw89), dual licensed GPL-2.0 OR
  BSD-3-Clause, used here under its BSD licence:

  Copyright (c) 2019-2025 Realtek Corporation
  All rights reserved.

  Redistribution and use in source and binary forms, with or without
  modification, are permitted provided that the following conditions
  are met:

  1. Redistributions of source code must retain the above copyright
     notice, this list of conditions and the following disclaimer.
  2. Redistributions in binary form must reproduce the above copyright
     notice, this list of conditions and the following disclaimer in the
     documentation and/or other materials provided with the distribution.
  3. Neither the name of the copyright holder nor the names of its
     contributors may be used to endorse or promote products derived
     from this software without specific prior written permission.

  THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
  "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
  LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
  A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
  HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
  SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
  LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
  DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
  THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
  (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
  OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
}

{
  One Realtek 802.11ax adapter as the driver's units share it: the PCI
  function and its registers, what the efuse said, the DMA rings, the
  firmware's state; the register accessors (rtw89_read32,
  rtw89_write32_mask, read_poll_timeout, ...) and the log lines.
}
unit RealtekWireless.Device;

{$mode objfpc}
{$pointermath on}

interface

uses
  Kernel.SpinLock,
  Kernel.DeferredCalls,
  Kernel.Timers,
  Io.Pci,
  Io.Dma,
  Io.PciMessageInterrupts,
  RealtekWireless.Models,
  RealtekWireless.Quotas,
  RealtekWireless.ChannelPlan,
  RealtekWireless.EfuseData,
  RealtekWireless.PowerTables;

const
  { The DMA channels (rtw89_tx_channel): ACH0-7, B0MG 8, B0HI 9,
    B1MG 10, B1HI 11, the firmware's commands 12. }
  TransmitChannelCount = 13;
  ChannelBestEffort = 0;
  ChannelManagement = 8;
  ChannelCommand = 12;
  ReceiveQueue = 0;
  ReleaseQueue = 1;

  CommandRingEntries = 64;
  CommandSlotBytes = 2176;
  DataRingEntries = 64;
  DataSlotBytes = 2560;
  { Where the frame starts in a data slot (the WD page comes first). }
  DataFrameOffset = 128;
  IdleRingEntries = 8;
  ReceiveRingEntries = 128;
  ReleaseRingEntries = 64;
  { RTW89_PCI_RX_BUF_SIZE. }
  ReceiveBufferBytes = 11454 + 40 + 4;

  { How far StartAdapter goes (rtw89.stage=N). }
  StagePowerOn = 1;
  StageDleHfc = 2;
  StagePcie = 3;
  StageFirmware = 4;
  StageMac = 5;
  StagePhy = 6;
  StageCalibration = 7;
  StageRegistered = 8;

type
  PRealtekDevice = ^TRealtekDevice;

  TTransmitRing = record
    Present: Boolean;
    Channel: Integer;
    Entries: Word;
    Descriptors: TDmaBuffer;
    { One buffer per entry (SlotBytes each), or none (idle rings). }
    Slots: TDmaBuffer;
    SlotBytes: LongWord;
    WritePointer: Word;
    ReadPointer: Word;
    { Data rings: entries whose release report has not come. }
    Busy: array[0..DataRingEntries - 1] of Boolean;
    BusyCount: Integer;
    NumberRegister, IndexRegister, BdRamRegister, AddressRegister: LongWord;
  end;
  PTransmitRing = ^TTransmitRing;

  TReceiveRing = record
    Entries: Word;
    Descriptors: TDmaBuffer;
    Buffers: array[0..ReceiveRingEntries - 1] of TDmaBuffer;
    WritePointer: Word;
    NumberRegister, IndexRegister, AddressRegister: LongWord;
  end;

  { Called for each C2H packet (class, function, payload after the
    8-byte C2H header). }
  TC2hHandler = procedure(Device: PRealtekDevice; Category, ClassId, FunctionId: Byte; Payload: PByte;
    Length: Integer);
  { Called for each received WLAN frame. }
  TFrameHandler = procedure(Device: PRealtekDevice; Descriptor: Pointer; Frame: PByte; Length: Integer);
  { Called when release reports free data ring slots after a refused
    transmission. }
  TTransmitReadyHandler = procedure(Device: PRealtekDevice);

  TRealtekDevice = record
    Pci: PPciDevice;
    Model: PRealtekModel;
    Quotas: PChipQuotas;
    Registers: PByte;
    Cv: Byte;
    Stage: Integer;
    PoweredOn: Boolean;
    EfuseValid: Boolean;
    SecureBoot: Boolean;
    RfeType: Byte;
    Address: array[0..5] of Byte;
    Format: Integer;
    FirmwareName: array[0..63] of Char;

    { DMA. }
    Dma: TDmaAttributes;
    Rings: array[0..TransmitChannelCount - 1] of TTransmitRing;
    ReceiveRings: array[ReceiveQueue..ReleaseQueue] of TReceiveRing;
    RingLock: TSpinLock;
    RingsAllocated: Boolean;

    { Interrupts. }
    InterruptKind: TPciInterruptKind;
    InterruptMask0, InterruptMask00, InterruptMask10: LongWord;
    Running: Boolean;
    ServiceCall: TDeferredCall;
    PollCall: TDeferredCall;
    PollTimer: TTimer;
    InterruptCount: LongWord;
    ReceivedPackets: LongWord;
    ReleaseReports: LongWord;
    C2hPackets: LongWord;

    { The firmware. }
    FirmwareReady: Boolean;
    H2cSequence: Byte;
    FirmwareMajor, FirmwareMinor, FirmwareSubVersion, FirmwareSubIndex: Byte;
    C2hHandler: TC2hHandler;
    FrameHandler: TFrameHandler;
    TransmitReadyHandler: TTransmitReadyHandler;
    TransmitBlocked: Boolean;
    { The firmware's register messages (H2CREG/C2HREG counters). }
    RegisterMessagesSent, RegisterMessagesReceived: Byte;

    { The PHY: what the efuse and the BB gain table said, the transmit
      power tables, the channel tuned to, the regulatory domain
      (RTW89_WW = 0). }
    Efuse: TRealtekEfuseData;
    Gain: TBbGainInfo;
    PowerTables: TRealtekPowerTables;
    Channel: TRealtekChannel;
    { By band (2.4, 5, 6 GHz). }
    Regulatory: array[0..2] of Byte;

    { The station role (RealtekWireless.Station): MAC ID, port, the
      network type, the access point, the security CAM entries the
      address CAM points at; a scan running (RealtekWireless.Scan). }
    RoleCreated: Boolean;
    MacId: Byte;
    Port: Byte;
    NetType: Byte;
    Trigger: Boolean;
    AssociationId: Word;
    BeaconInterval: Word;
    DtimPeriod: Byte;
    BssColor: Byte;
    Bssid: array[0..5] of Byte;
    SecurityCamValid: Byte;
    SecurityKeyIds: array[0..6] of Byte;
    SecurityEntries: array[0..6] of Byte;
    Scanning: Boolean;
    ScanState: Pointer;
    { The calibrations' state (RealtekWireless.Calibration). }
    CalibrationState: Pointer;

    { The driver's state above the hardware (Drivers.RealtekWireless). }
    Owner: Pointer;
  end;

procedure Say(Device: PRealtekDevice; Text: PChar);
procedure SayEnd;
procedure SayLine(Device: PRealtekDevice; Text: PChar);
procedure SayValue(Device: PRealtekDevice; Text: PChar; Value: LongWord);

function Read32(Device: PRealtekDevice; Offset: LongWord): LongWord;
function Read16(Device: PRealtekDevice; Offset: LongWord): Word;
function Read8(Device: PRealtekDevice; Offset: LongWord): Byte;
procedure Write32(Device: PRealtekDevice; Offset, Value: LongWord);
procedure Write16(Device: PRealtekDevice; Offset: LongWord; Value: Word);
procedure Write8(Device: PRealtekDevice; Offset: LongWord; Value: Byte);
procedure Set32(Device: PRealtekDevice; Offset, Bits: LongWord);
procedure Clear32(Device: PRealtekDevice; Offset, Bits: LongWord);
procedure Set16(Device: PRealtekDevice; Offset: LongWord; Bits: Word);
procedure Clear16(Device: PRealtekDevice; Offset: LongWord; Bits: Word);
procedure Set8(Device: PRealtekDevice; Offset: LongWord; Bits: Byte);
procedure Clear8(Device: PRealtekDevice; Offset: LongWord; Bits: Byte);
function LowestBit(Mask: LongWord): Integer;
{ rtw89_write32_mask: the field under Mask set to Value. }
procedure WriteMask32(Device: PRealtekDevice; Offset, Mask, Value: LongWord);
procedure WriteMask16(Device: PRealtekDevice; Offset: LongWord; Mask, Value: Word);
procedure WriteMask8(Device: PRealtekDevice; Offset: LongWord; Mask, Value: Byte);
function ReadMask32(Device: PRealtekDevice; Offset, Mask: LongWord): LongWord;
{ Waits (sleeping a millisecond at a time) for all of Bits set or clear. }
function PollSet32(Device: PRealtekDevice; Offset, Bits: LongWord; Milliseconds: Integer): Boolean;
function PollClear32(Device: PRealtekDevice; Offset, Bits: LongWord; Milliseconds: Integer): Boolean;
{ The same spinning, for short waits (microseconds). }
function SpinSet32(Device: PRealtekDevice; Offset, Bits: LongWord; Microseconds: LongWord): Boolean;
function SpinClear32(Device: PRealtekDevice; Offset, Bits: LongWord; Microseconds: LongWord): Boolean;
procedure WaitMicroseconds(Microseconds: LongWord);

implementation

uses
  Runtime.Atomic,
  Kernel.Arch.Cpu,
  Kernel.Clock,
  Kernel.Scheduler,
  Debug.Output;

procedure Say(Device: PRealtekDevice; Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('rtw89');
  DebugWriteHex(Device^.Pci^.Bus, 2);
  DebugWrite(':');
  DebugWriteHex(Device^.Pci^.Device, 2);
  DebugWrite('.');
  DebugWriteDecimal(Device^.Pci^.FunctionNumber);
  DebugWrite(' 10ec:');
  DebugWriteHex(Device^.Pci^.DeviceId, 4);
  DebugWrite(': ');
  DebugWrite(Text);
end;

procedure SayEnd;
begin
  DebugWriteLine('');
  DebugEndMessage;
end;

procedure SayLine(Device: PRealtekDevice; Text: PChar);
begin
  Say(Device, Text);
  SayEnd;
end;

procedure SayValue(Device: PRealtekDevice; Text: PChar; Value: LongWord);
begin
  Say(Device, Text);
  DebugWrite(' 0x');
  DebugWriteHex(Value, 8);
  SayEnd;
end;

function Read32(Device: PRealtekDevice; Offset: LongWord): LongWord;
begin
  Result := PLongWord(Device^.Registers + Offset)^;
  FullMemoryBarrier;
end;

function Read16(Device: PRealtekDevice; Offset: LongWord): Word;
begin
  Result := PWord(Device^.Registers + Offset)^;
  FullMemoryBarrier;
end;

function Read8(Device: PRealtekDevice; Offset: LongWord): Byte;
begin
  Result := PByte(Device^.Registers + Offset)^;
  FullMemoryBarrier;
end;

procedure Write32(Device: PRealtekDevice; Offset, Value: LongWord);
begin
  FullMemoryBarrier;
  PLongWord(Device^.Registers + Offset)^ := Value;
end;

procedure Write16(Device: PRealtekDevice; Offset: LongWord; Value: Word);
begin
  FullMemoryBarrier;
  PWord(Device^.Registers + Offset)^ := Value;
end;

procedure Write8(Device: PRealtekDevice; Offset: LongWord; Value: Byte);
begin
  FullMemoryBarrier;
  PByte(Device^.Registers + Offset)^ := Value;
end;

procedure Set32(Device: PRealtekDevice; Offset, Bits: LongWord);
begin
  Write32(Device, Offset, Read32(Device, Offset) or Bits);
end;

procedure Clear32(Device: PRealtekDevice; Offset, Bits: LongWord);
begin
  Write32(Device, Offset, Read32(Device, Offset) and not Bits);
end;

procedure Set16(Device: PRealtekDevice; Offset: LongWord; Bits: Word);
begin
  Write16(Device, Offset, Read16(Device, Offset) or Bits);
end;

procedure Clear16(Device: PRealtekDevice; Offset: LongWord; Bits: Word);
begin
  Write16(Device, Offset, Read16(Device, Offset) and not Bits);
end;

procedure Set8(Device: PRealtekDevice; Offset: LongWord; Bits: Byte);
begin
  Write8(Device, Offset, Read8(Device, Offset) or Bits);
end;

procedure Clear8(Device: PRealtekDevice; Offset: LongWord; Bits: Byte);
begin
  Write8(Device, Offset, Read8(Device, Offset) and not Bits);
end;

function LowestBit(Mask: LongWord): Integer;
begin
  Result := 0;
  while (Mask <> 0) and ((Mask and 1) = 0) do
  begin
    Mask := Mask shr 1;
    Inc(Result);
  end;
end;

procedure WriteMask32(Device: PRealtekDevice; Offset, Mask, Value: LongWord);
begin
  Write32(Device, Offset, (Read32(Device, Offset) and not Mask) or ((Value shl LowestBit(Mask)) and Mask));
end;

procedure WriteMask16(Device: PRealtekDevice; Offset: LongWord; Mask, Value: Word);
begin
  Write16(Device, Offset, (Read16(Device, Offset) and not Mask) or ((Value shl LowestBit(Mask)) and Mask));
end;

procedure WriteMask8(Device: PRealtekDevice; Offset: LongWord; Mask, Value: Byte);
begin
  Write8(Device, Offset, (Read8(Device, Offset) and not Mask) or ((Value shl LowestBit(Mask)) and Mask));
end;

function ReadMask32(Device: PRealtekDevice; Offset, Mask: LongWord): LongWord;
begin
  Result := (Read32(Device, Offset) and Mask) shr LowestBit(Mask);
end;

function PollSet32(Device: PRealtekDevice; Offset, Bits: LongWord; Milliseconds: Integer): Boolean;
var
  Waited: Integer;
begin
  Waited := 0;
  repeat
    if (Read32(Device, Offset) and Bits) = Bits then
      Exit(True);
    SleepMilliseconds(1);
    Inc(Waited);
  until Waited >= Milliseconds;
  Result := (Read32(Device, Offset) and Bits) = Bits;
end;

function PollClear32(Device: PRealtekDevice; Offset, Bits: LongWord; Milliseconds: Integer): Boolean;
var
  Waited: Integer;
begin
  Waited := 0;
  repeat
    if (Read32(Device, Offset) and Bits) = 0 then
      Exit(True);
    SleepMilliseconds(1);
    Inc(Waited);
  until Waited >= Milliseconds;
  Result := (Read32(Device, Offset) and Bits) = 0;
end;

procedure WaitMicroseconds(Microseconds: LongWord);
var
  Deadline: QWord;
begin
  Deadline := ClockNanoseconds + QWord(Microseconds) * 1000;
  while ClockNanoseconds < Deadline do
    CpuRelax;
end;

function SpinSet32(Device: PRealtekDevice; Offset, Bits: LongWord; Microseconds: LongWord): Boolean;
var
  Deadline: QWord;
begin
  Deadline := ClockNanoseconds + QWord(Microseconds) * 1000;
  repeat
    if (Read32(Device, Offset) and Bits) = Bits then
      Exit(True);
    CpuRelax;
  until ClockNanoseconds >= Deadline;
  Result := (Read32(Device, Offset) and Bits) = Bits;
end;

function SpinClear32(Device: PRealtekDevice; Offset, Bits: LongWord; Microseconds: LongWord): Boolean;
var
  Deadline: QWord;
begin
  Deadline := ClockNanoseconds + QWord(Microseconds) * 1000;
  repeat
    if (Read32(Device, Offset) and Bits) = 0 then
      Exit(True);
    CpuRelax;
  until ClockNanoseconds >= Deadline;
  Result := (Read32(Device, Offset) and Bits) = 0;
end;

end.
