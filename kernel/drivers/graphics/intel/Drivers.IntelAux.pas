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

  The AUX channel follows Linux's drivers/gpu/drm/i915/display/
  intel_dp_aux.c (skl_get_aux_send_ctl, intel_dp_aux_xfer's packing,
  retries and reply decoding) and intel_dp_aux_regs.h:

  Copyright 2020-2021 Intel Corporation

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
  DisplayPort AUX channels (docs/architecture/intel-graphics.md, "Full modesetting"): a
  transaction is up to 20 bytes (a 4-byte header, then data) written
  big-endian into the channel's five data registers, sent with the
  control register (timeout 4 ms on these displays, the sync pulse
  lengths), and its reply read back the same way. Native AUX reads and
  writes of the DPCD, and I2C over AUX for EDID (address 50h). Deferred
  replies are retried, timeouts and receive errors a few times. The AUX
  channel of a port: A-C the combo ports, D-I the Type-C ports (USBC1 ..
  USBC6). The AUX power well must be on (the firmware leaves it on for
  a lit port). Passive level.
}
unit Drivers.IntelAux;

{$mode objfpc}

interface

uses
  Drivers.IntelGpuState;

{ Native AUX: Count (1..16) bytes of the DPCD at Address. }
function ReadIntelDpcd(Gpu: PIntelGpu; AuxChannel: LongInt; Address: LongWord; Data: PByte; Count: LongWord): Boolean;
function WriteIntelDpcd(Gpu: PIntelGpu; AuxChannel: LongInt; Address: LongWord; Data: PByte; Count: LongWord): Boolean;
{ The 128-byte EDID block Block over I2C over AUX. }
function ReadIntelEdidOverAux(Gpu: PIntelGpu; AuxChannel: LongInt; Block: LongWord; Data: PByte): Boolean;

implementation

uses
  Kernel.Mutex,
  Drivers.IntelMmio,
  Drivers.IntelGen9PowerMap,
  Drivers.IntelGen9Power;

const
  AuxControlBase = $64010;
  AuxChannelStride = $100;
  AuxSendBusy = LongWord(1) shl 31;
  AuxDone = 1 shl 30;
  AuxInterrupt = 1 shl 29;
  AuxTimeOutError = 1 shl 28;
  AuxTimeOutMaximum = 3 shl 26;
  AuxReceiveError = 1 shl 25;
  AuxMessageSizeShift = 20;
  AuxMessageSizeMask = $1F;
  FirmwareSyncPulse = 18;
  SyncPulse = 32;
  AuxWaitMicroseconds = 10000;
  AuxNativeWrite = $8;
  AuxNativeRead = $9;
  AuxI2cWrite = $0;
  AuxI2cRead = $1;
  AuxI2cMiddleOfTransaction = $4;
  ReplyNativeMask = $30;
  ReplyNativeAck = $00;
  ReplyNativeDefer = $20;
  ReplyI2cMask = $C0;
  ReplyI2cAck = $00;
  ReplyI2cDefer = $80;
  DeferRetries = 32;
  ErrorRetries = 5;
  EdidAddress = $50;
  SegmentAddress = $30;

function ControlRegister(AuxChannel: LongInt): LongWord;
begin
  Result := AuxControlBase + LongWord(AuxChannel) * AuxChannelStride;
end;

{ One transaction: Send (SendCount bytes) out, the reply in Receive; the
  reply's length, -1 on a timeout or error. }
function Transfer(Gpu: PIntelGpu; AuxChannel: LongInt; Send: PByte; SendCount: LongWord; Receive: PByte;
  ReceiveCapacity: LongWord): LongInt;
var
  Control: LongWord;
  Index: Integer;
  Word_: LongWord;
  Status: LongWord;
  Received: LongWord;
begin
  Control := ControlRegister(AuxChannel);
  if not IntelSpinFor(Gpu^.Mmio, Control, AuxSendBusy, 0, AuxWaitMicroseconds) then
    Exit(-1);
  for Index := 0 to 4 do
  begin
    Word_ := 0;
    if Index * 4 + 0 < SendCount then
      Word_ := Word_ or (LongWord(Send[Index * 4 + 0]) shl 24);
    if Index * 4 + 1 < SendCount then
      Word_ := Word_ or (LongWord(Send[Index * 4 + 1]) shl 16);
    if Index * 4 + 2 < SendCount then
      Word_ := Word_ or (LongWord(Send[Index * 4 + 2]) shl 8);
    if Index * 4 + 3 < SendCount then
      Word_ := Word_ or LongWord(Send[Index * 4 + 3]);
    IntelWrite32(Gpu^.Mmio, Control + 4 + Index * 4, Word_);
  end;
  IntelWrite32(Gpu^.Mmio, Control, AuxSendBusy or AuxDone or AuxInterrupt or AuxTimeOutError or AuxTimeOutMaximum or
    AuxReceiveError or (SendCount shl AuxMessageSizeShift) or ((FirmwareSyncPulse - 1) shl 5) or (SyncPulse - 1));
  if not IntelSpinFor(Gpu^.Mmio, Control, AuxSendBusy, 0, AuxWaitMicroseconds) then
    Exit(-1);
  Status := IntelRead32(Gpu^.Mmio, Control);
  { Clear the sticky bits. }
  IntelWrite32(Gpu^.Mmio, Control, Status or AuxDone or AuxTimeOutError or AuxReceiveError);
  if (Status and (AuxTimeOutError or AuxReceiveError)) <> 0 then
    Exit(-1);
  Received := (Status shr AuxMessageSizeShift) and AuxMessageSizeMask;
  if (Received = 0) or (Received > 20) then
    Exit(-1);
  if Received > ReceiveCapacity then
    Received := ReceiveCapacity;
  for Index := 0 to Received - 1 do
  begin
    Word_ := IntelRead32(Gpu^.Mmio, Control + 4 + (Index div 4) * 4);
    Receive[Index] := Byte(Word_ shr (24 - (Index mod 4) * 8));
  end;
  Result := Received;
end;

{ A request with retries: the reply's data (after the reply byte) in
  Data; True if acknowledged. }
function Request(Gpu: PIntelGpu; AuxChannel: LongInt; Command: Byte; Address: LongWord; Data: PByte;
  Count: LongWord; IsRead: Boolean; I2c: Boolean): Boolean;
var
  Message: array[0..19] of Byte;
  Reply: array[0..19] of Byte;
  MessageCount: LongWord;
  Received: LongInt;
  Defers: LongInt;
  Errors: LongInt;
  Index: Integer;
  ReplyKind: Byte;
begin
  Result := False;
  if Count > 16 then
    Exit;
  Message[0] := (Command shl 4) or ((Address shr 16) and $F);
  Message[1] := (Address shr 8) and $FF;
  Message[2] := Address and $FF;
  MessageCount := 3;
  if Count > 0 then
  begin
    Message[3] := Count - 1;
    MessageCount := 4;
    if not IsRead then
    begin
      for Index := 0 to Count - 1 do
        Message[4 + Index] := Data[Index];
      Inc(MessageCount, Count);
    end;
  end;
  Defers := 0;
  Errors := 0;
  while True do
  begin
    Received := Transfer(Gpu, AuxChannel, @Message[0], MessageCount, @Reply[0], Length(Reply));
    if Received < 1 then
    begin
      Inc(Errors);
      if Errors >= ErrorRetries then
        Exit;
      IntelDelayMicroseconds(400);
      Continue;
    end;
    if I2c then
      ReplyKind := Reply[0] and ReplyI2cMask
    else
      ReplyKind := Reply[0] and ReplyNativeMask;
    if ((not I2c) and (ReplyKind = ReplyNativeDefer)) or (I2c and (ReplyKind = ReplyI2cDefer)) then
    begin
      Inc(Defers);
      if Defers >= DeferRetries then
        Exit;
      IntelDelayMicroseconds(500);
      Continue;
    end;
    if ((not I2c) and (ReplyKind <> ReplyNativeAck)) or (I2c and (ReplyKind <> ReplyI2cAck)) then
      Exit;
    if IsRead and (Count > 0) then
    begin
      if LongWord(Received - 1) < Count then
        Exit;
      for Index := 0 to Count - 1 do
        Data[Index] := Reply[1 + Index];
    end;
    Exit(True);
  end;
end;

{ The AUX mutex with the channel's power domain (intel_dp_aux_xfer's
  get; its put_async, 100 ms later, keeps the wells up across a burst
  of transfers). }
procedure LockAux(Gpu: PIntelGpu; AuxChannel: LongInt);
begin
  AcquireMutex(Gpu^.AuxLock);
  if (AuxChannel >= 0) and (AuxChannel <= 2) then
    AcquireGen9Power(Gpu, Gen9AuxPowerDomain(AuxChannel));
end;

procedure UnlockAux(Gpu: PIntelGpu; AuxChannel: LongInt);
begin
  if (AuxChannel >= 0) and (AuxChannel <= 2) then
    ReleaseGen9PowerLater(Gpu, Gen9AuxPowerDomain(AuxChannel));
  ReleaseMutex(Gpu^.AuxLock);
end;

function ReadIntelDpcd(Gpu: PIntelGpu; AuxChannel: LongInt; Address: LongWord; Data: PByte; Count: LongWord): Boolean;
begin
  LockAux(Gpu, AuxChannel);
  Result := (Count > 0) and Request(Gpu, AuxChannel, AuxNativeRead, Address, Data, Count, True, False);
  UnlockAux(Gpu, AuxChannel);
end;

function WriteIntelDpcd(Gpu: PIntelGpu; AuxChannel: LongInt; Address: LongWord; Data: PByte; Count: LongWord): Boolean;
begin
  LockAux(Gpu, AuxChannel);
  Result := (Count > 0) and Request(Gpu, AuxChannel, AuxNativeWrite, Address, Data, Count, False, False);
  UnlockAux(Gpu, AuxChannel);
end;

function ReadEdidBlock(Gpu: PIntelGpu; AuxChannel: LongInt; Block: LongWord; Data: PByte): Boolean;
var
  Offset: Byte;
  Segment: Byte;
  Chunk: LongWord;
begin
  Result := False;
  { The offset written (middle of transaction), then 16 bytes at a time,
    then the transaction ended with an address-only stop. }
  Offset := Byte((Block * 128) and $FF);
  { Blocks from 2 on: the E-DDC segment pointer first (only then, not to
    upset monitors that do not have one). }
  Segment := Byte(Block shr 1);
  if (Segment <> 0) and
     not Request(Gpu, AuxChannel, AuxI2cWrite or AuxI2cMiddleOfTransaction, SegmentAddress, @Segment, 1, False,
       True) then
    Exit;
  if not Request(Gpu, AuxChannel, AuxI2cWrite or AuxI2cMiddleOfTransaction, EdidAddress, @Offset, 1, False, True) then
    Exit;
  for Chunk := 0 to 7 do
    if not Request(Gpu, AuxChannel, AuxI2cRead or AuxI2cMiddleOfTransaction, EdidAddress, Data + Chunk * 16, 16, True,
       True) then
      Exit;
  Request(Gpu, AuxChannel, AuxI2cRead, EdidAddress, nil, 0, True, True);
  Result := True;
end;

function ReadIntelEdidOverAux(Gpu: PIntelGpu; AuxChannel: LongInt; Block: LongWord; Data: PByte): Boolean;
begin
  LockAux(Gpu, AuxChannel);
  Result := ReadEdidBlock(Gpu, AuxChannel, Block, Data);
  UnlockAux(Gpu, AuxChannel);
end;

end.
