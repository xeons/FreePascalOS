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

  GMBUS follows Linux's drivers/gpu/drm/i915/display/intel_gmbus.c
  (gmbus_xfer_index_read's indexed read, gmbus_wait, the reset after a
  NAK) and intel_gmbus_regs.h:

  Copyright 2006 Dave Airlie <airlied@linux.ie>
  Copyright 2008,2010 Intel Corporation

  Permission is hereby granted, free of charge, to any person obtaining a
  copy of this software and associated documentation files (the "Software"),
  to deal in the Software without restriction, including without limitation
  the rights to use, copy, modify, merge, publish, distribute, sublicense,
  and/or sell copies of the Software, and to permit persons to whom the
  Software is furnished to do so, subject to the following conditions:

  The above copyright notice and this permission notice (including the next
  paragraph) shall be included in all copies or substantial portions of the
  Software.

  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL
  THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
  LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
  FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS
  IN THE SOFTWARE.
}

{
  GMBUS, the display's I2C controller (docs/architecture/intel-graphics.md, "Full
  modesetting"): an HDMI port's EDID read over its DDC pins (the VBT's
  DDC pin is the GMBUS pin on display 12 and 13: 1-3 the combo ports,
  9-14 the Type-C ports), as an indexed read of address 50h at 100 kHz,
  four bytes a data register; blocks from 2 on are in a later segment,
  whose number goes to the E-DDC segment pointer (address 30h) first, as
  drm_do_probe_ddc_edid does. Broxton and Gemini Lake turn GMBUS clock
  gating off around a transfer (Display WA #0868). A NAK resets the
  controller. Passive level.
}
unit Drivers.IntelGmbus;

{$mode objfpc}

interface

uses
  Drivers.IntelGpuState;

{ The 128-byte EDID block Block over GMBUS pin Pin; False on a NAK or a
  timeout (the controller left reset and idle). }
function ReadIntelEdidOverGmbus(Gpu: PIntelGpu; Pin: LongWord; Block: LongWord; Data: PByte): Boolean;
{ An indexed read of Length bytes from Offset of device Address (the
  SCDC's, drm_scdc_read), and a write of at most four bytes
  (drm_scdc_write: the offset, then the data). }
function ReadIntelI2cOverGmbus(Gpu: PIntelGpu; Pin: LongWord; Address, Offset: Byte; Data: PByte;
  Length: LongWord): Boolean;
function WriteIntelI2cOverGmbus(Gpu: PIntelGpu; Pin: LongWord; Address: Byte; Data: PByte;
  Length: LongWord): Boolean;
{ intel_gmbus_reset (after a resume): no pin selected, no interrupts. }
procedure ResetIntelGmbus(Gpu: PIntelGpu);

implementation

uses
  Kernel.Mutex,
  Drivers.IntelMmio,
  Drivers.IntelGen9PowerMap,
  Drivers.IntelGen9Power;

const
  Gmbus0 = $C5100;
  Gmbus1 = $C5104;
  Gmbus2 = $C5108;
  Gmbus3 = $C510C;
  Gmbus4 = $C5110;
  Gmbus5 = $C5120;
  GmbusRate100Khz = 0 shl 8;
  GmbusSoftwareClearInterrupt = LongWord(1) shl 31;
  GmbusSoftwareReady = 1 shl 30;
  GmbusCycleWait = 1 shl 25;
  GmbusCycleIndex = 2 shl 25;
  GmbusCycleStop = 4 shl 25;
  GmbusByteCountShift = 16;
  GmbusSlaveIndexShift = 8;
  GmbusSlaveAddressShift = 1;
  GmbusSlaveRead = 1;
  GmbusSlaveWrite = 0;
  GmbusInUse = 1 shl 15;
  GmbusHardwareWaitPhase = 1 shl 14;
  GmbusHardwareReady = 1 shl 11;
  GmbusSaturated = 1 shl 10;
  GmbusActive = 1 shl 9;
  EdidAddress = $50;
  SegmentAddress = $30;
  WaitMilliseconds = 50;
  { GEN9_CLKGATE_DIS_4 and BXT_GMBUS_GATING_DIS. }
  Gen9ClockGateDisable4 = $4653C;
  BroxtonGmbusGatingDisable = 1 shl 14;

procedure ResetBus(Gpu: PIntelGpu);
begin
  IntelWrite32(Gpu^.Mmio, Gmbus1, GmbusSoftwareClearInterrupt);
  IntelWrite32(Gpu^.Mmio, Gmbus1, 0);
  IntelWrite32(Gpu^.Mmio, Gmbus0, 0);
end;

{ gmbus_wait: hardware ready (a byte group moved) or a NAK. }
function WaitReady(Gpu: PIntelGpu): Boolean;
var
  Status: LongWord;
  Waited: LongWord;
begin
  Waited := 0;
  repeat
    Status := IntelRead32(Gpu^.Mmio, Gmbus2);
    if (Status and GmbusSaturated) <> 0 then
      Exit(False);
    if (Status and GmbusHardwareReady) <> 0 then
      Exit(True);
    IntelDelayMicroseconds(100);
    Inc(Waited, 100);
  until Waited > WaitMilliseconds * 1000;
  Result := False;
end;

{ bxt_gmbus_clock_gating. }
procedure SetGmbusClockGating(Gpu: PIntelGpu; Enable: Boolean);
var
  Value: LongWord;
begin
  if not Gpu^.Facts.IsGen9LowPower then
    Exit;
  Value := IntelRead32(Gpu^.Mmio, Gen9ClockGateDisable4) and not LongWord(BroxtonGmbusGatingDisable);
  if not Enable then
    Value := Value or BroxtonGmbusGatingDisable;
  IntelWrite32(Gpu^.Mmio, Gen9ClockGateDisable4, Value);
end;

{ gmbus_xfer_write_chunk of one byte (the segment), then the wait
  phase. }
function WriteSegment(Gpu: PIntelGpu; Segment: Byte): Boolean;
begin
  IntelWrite32(Gpu^.Mmio, Gmbus3, Segment);
  IntelWrite32(Gpu^.Mmio, Gmbus1, GmbusCycleWait or (1 shl GmbusByteCountShift) or
    (SegmentAddress shl GmbusSlaveAddressShift) or GmbusSlaveWrite or GmbusSoftwareReady);
  Result := IntelSpinFor(Gpu^.Mmio, Gmbus2, GmbusHardwareWaitPhase or GmbusSaturated, GmbusHardwareWaitPhase,
    WaitMilliseconds * 1000);
end;

{ The stop cycle, then idle (gmbus_xfer's done path). }
procedure StopBus(Gpu: PIntelGpu);
begin
  IntelWrite32(Gpu^.Mmio, Gmbus1, GmbusSoftwareReady or GmbusCycleStop);
  IntelSpinFor(Gpu^.Mmio, Gmbus2, GmbusActive, 0, 10000);
  IntelWrite32(Gpu^.Mmio, Gmbus0, 0);
end;

{ gmbus_index_xfer with a one-byte index and gmbus_xfer_read: Length
  bytes from Address, four bytes a data register. }
function IndexedRead(Gpu: PIntelGpu; Address: Byte; Offset: Byte; Data: PByte; Length: LongWord): Boolean;
var
  Index: LongWord;
  Word_: LongWord;
  Shift: LongInt;
begin
  Result := False;
  IntelWrite32(Gpu^.Mmio, Gmbus1, GmbusSoftwareReady or GmbusCycleIndex or GmbusCycleWait or
    (Length shl GmbusByteCountShift) or (LongWord(Offset) shl GmbusSlaveIndexShift) or
    (LongWord(Address) shl GmbusSlaveAddressShift) or GmbusSlaveRead);
  Index := 0;
  while Index < Length do
  begin
    if not WaitReady(Gpu) then
    begin
      ResetBus(Gpu);
      Exit;
    end;
    { Four bytes a read, the first in the low byte. }
    Word_ := IntelRead32(Gpu^.Mmio, Gmbus3);
    for Shift := 0 to 3 do
      if Index < Length then
      begin
        Data[Index] := Byte(Word_ shr (Shift * 8));
        Inc(Index);
      end;
  end;
  StopBus(Gpu);
  Result := True;
end;

function ReadBlock(Gpu: PIntelGpu; Pin: LongWord; Block: LongWord; Data: PByte): Boolean;
begin
  Result := False;
  IntelWrite32(Gpu^.Mmio, Gmbus0, GmbusRate100Khz or Pin);
  IntelWrite32(Gpu^.Mmio, Gmbus5, 0);
  if (Block >= 2) and not WriteSegment(Gpu, Byte(Block shr 1)) then
  begin
    ResetBus(Gpu);
    Exit;
  end;
  Result := IndexedRead(Gpu, EdidAddress, Byte((Block * 128) and $FF), Data, 128);
end;

function ReadIntelEdidOverGmbus(Gpu: PIntelGpu; Pin: LongWord; Block: LongWord; Data: PByte): Boolean;
begin
  AcquireMutex(Gpu^.GmbusLock);
  AcquireGen9Power(Gpu, Gen9DomainGmbus);
  { Display WA #0868. }
  SetGmbusClockGating(Gpu, False);
  Result := ReadBlock(Gpu, Pin, Block, Data);
  SetGmbusClockGating(Gpu, True);
  ReleaseGen9Power(Gpu, Gen9DomainGmbus);
  ReleaseMutex(Gpu^.GmbusLock);
end;

function ReadIntelI2cOverGmbus(Gpu: PIntelGpu; Pin: LongWord; Address, Offset: Byte; Data: PByte;
  Length: LongWord): Boolean;
begin
  AcquireMutex(Gpu^.GmbusLock);
  AcquireGen9Power(Gpu, Gen9DomainGmbus);
  SetGmbusClockGating(Gpu, False);
  IntelWrite32(Gpu^.Mmio, Gmbus0, GmbusRate100Khz or Pin);
  IntelWrite32(Gpu^.Mmio, Gmbus5, 0);
  Result := IndexedRead(Gpu, Address, Offset, Data, Length);
  SetGmbusClockGating(Gpu, True);
  ReleaseGen9Power(Gpu, Gen9DomainGmbus);
  ReleaseMutex(Gpu^.GmbusLock);
end;

{ gmbus_xfer_write of at most four bytes: one chunk, then the wait
  phase and the stop. }
function WriteIntelI2cOverGmbus(Gpu: PIntelGpu; Pin: LongWord; Address: Byte; Data: PByte;
  Length: LongWord): Boolean;
var
  Value: LongWord;
  Index: LongWord;
begin
  Result := False;
  if (Length = 0) or (Length > 4) then
    Exit;
  AcquireMutex(Gpu^.GmbusLock);
  AcquireGen9Power(Gpu, Gen9DomainGmbus);
  SetGmbusClockGating(Gpu, False);
  IntelWrite32(Gpu^.Mmio, Gmbus0, GmbusRate100Khz or Pin);
  IntelWrite32(Gpu^.Mmio, Gmbus5, 0);
  Value := 0;
  for Index := 0 to Length - 1 do { unsigned-loop: Length is 1-4, checked above }
    Value := Value or (LongWord(Data[Index]) shl (Index * 8));
  IntelWrite32(Gpu^.Mmio, Gmbus3, Value);
  IntelWrite32(Gpu^.Mmio, Gmbus1, GmbusCycleWait or (Length shl GmbusByteCountShift) or
    (LongWord(Address) shl GmbusSlaveAddressShift) or GmbusSlaveWrite or GmbusSoftwareReady);
  if IntelSpinFor(Gpu^.Mmio, Gmbus2, GmbusHardwareWaitPhase or GmbusSaturated, GmbusHardwareWaitPhase,
    WaitMilliseconds * 1000) then
  begin
    StopBus(Gpu);
    Result := True;
  end
  else
    ResetBus(Gpu);
  SetGmbusClockGating(Gpu, True);
  ReleaseGen9Power(Gpu, Gen9DomainGmbus);
  ReleaseMutex(Gpu^.GmbusLock);
end;

procedure ResetIntelGmbus(Gpu: PIntelGpu);
begin
  IntelWrite32(Gpu^.Mmio, Gmbus0, 0);
  IntelWrite32(Gpu^.Mmio, Gmbus4, 0);
end;

end.
