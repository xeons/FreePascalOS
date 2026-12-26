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
  The display's DDC lines through DC's hardware I2C engine (the EDID of
  an HDMI or DVI monitor; docs/architecture/sound.md, "AMD"): the line's
  pad opened for hardware with its GPIO state kept (dal_ddc_open's
  dal_hw_gpio_open and hw_ddc's I2C configuration: the internal
  pull-downs, the pad out of AUX mode, DC_GPIO_AUX_CTRL_5's I2C mode and
  PHY_AUX_CNTL's receiver select), the engine set up and taken from the
  arbiter (setup_engine, acquire_engine), each payload a transaction in
  the engine's 144-byte buffer (process_transaction), the transactions
  started when the last is queued (execute_transaction), the status
  polled for the I2C clocks they take (get_transaction_timeout_hw), the
  read bytes taken from the buffer (process_channel_reply), then the
  engine handed back (release_engine with cntl_stuck_hw_workaround) and
  the pad's GPIO state put back (dal_ddc_close). As DCN 2 and later make
  it (dcn2_i2c_hw_construct: a time limit of 3, reset length 9, the
  100 kHz default) with DCN 3.1.4's memory light sleep and DCN 4.1's
  clock enable. The EDID read is drm_do_probe_ddc_edid's: the segment
  pointer at 30h when the block is past the first two, the offset and
  the 128 bytes at 50h, five tries.

  Pure over register routines (AmdGpu.DisplayIoRegisters gives the
  registers); the field values are those every DCN the driver knows
  shares (make amdgpu-logic-test compares them with each chip's).
  Passive level; a block takes about 15 ms at 100 kHz.

  Translated from Linux's drivers/gpu/drm/amd/display/dc/dce/dce_i2c_hw.c
  and dc/gpio (hw_ddc.c, hw_gpio.c, gpio_service.c), which carry this
  notice:

  Copyright 2012-16 Advanced Micro Devices, Inc.

  Permission is hereby granted, free of charge, to any person obtaining a
  copy of this software and associated documentation files (the "Software"),
  to deal in the Software without restriction, including without limitation
  the rights to use, copy, modify, merge, publish, distribute, sublicense,
  and/or sell copies of the Software, and to permit persons to whom the
  Software is furnished to do so, subject to the following conditions:

  The above copyright notice and this permission notice shall be included in
  all copies or substantial portions of the Software.

  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL
  THE COPYRIGHT HOLDER(S) OR AUTHOR(S) BE LIABLE FOR ANY CLAIM, DAMAGES OR
  OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE,
  ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR
  OTHER DEALINGS IN THE SOFTWARE.
}
unit AmdGpu.DdcEngine;

{$mode objfpc}
{$pointermath on}

interface

uses
  AmdGpu.RegisterTypes,
  AmdGpu.DisplayIoRegisters;

const
  { dce_i2c_hw.h's values. }
  AmdI2cBufferBytes = 144;
  AmdI2cSetupTimeLimitDcn = 3;
  AmdI2cSendResetLength = 9;
  AmdI2cTimeoutClocks = 32;
  AmdEdidBlockBytes = 128;
  AmdEdidTries = 5;

  { The fields (DDC1's for every line), as dcn_3_0_0 to dcn_4_1_0 give them. }
  AmdI2cControlGo = $00000001;
  AmdI2cControlSoftReset = $00000002;
  AmdI2cControlSendReset = $00000004;
  AmdI2cControlSwStatusReset = $00000008;
  AmdI2cControlDdcSelectMask = $00000700;
  AmdI2cControlDdcSelectShift = 8;
  AmdI2cControlTransactionCountMask = $00300000;
  AmdI2cControlTransactionCountShift = 20;
  AmdI2cArbitrationAccessMask = $0000000C;
  AmdI2cArbitrationAccessShift = 2;
  AmdI2cArbitrationNoQueuedGo = $00000010;
  AmdI2cArbitrationSwRequest = $00100000;
  AmdI2cArbitrationSwDone = $00200000;
  AmdI2cSwStatusMask = $00000003;
  AmdI2cSwDone = $00000004;
  AmdI2cSwAborted = $00000010;
  AmdI2cSwTimeout = $00000020;
  AmdI2cSwStoppedOnNack = $00000100;
  AmdI2cTransactionRead = $00000001;
  AmdI2cTransactionStopOnNack = $00000100;
  AmdI2cTransactionStart = $00001000;
  AmdI2cTransactionStop = $00002000;
  AmdI2cTransactionCountMask = $03FF0000;
  AmdI2cTransactionCountShift = 16;
  AmdI2cDataRead = $00000001;
  AmdI2cDataByteMask = $0000FF00;
  AmdI2cDataByteShift = 8;
  AmdI2cDataIndexMask = $03FF0000;
  AmdI2cDataIndexShift = 16;
  AmdI2cDataIndexWrite = $80000000;
  AmdTimeBaseDividerMask = $0000007F;
  AmdCrystalDividerMask = $00007F00;
  AmdCrystalDividerShift = 8;
  AmdDdcSetupDataDriveEnable = $00000001;
  AmdDdcSetupDataDriveSelect = $00000002;
  AmdDdcSetupSendResetLength = $00000004;
  AmdDdcSetupClockEnable = $00000008;
  AmdDdcSetupEnable = $00000040;
  AmdDdcSetupClockDriveEnable = $00000080;
  AmdDdcSetupIntraByteDelayMask = $0000FF00;
  AmdDdcSetupIntraTransactionDelayMask = $00FF0000;
  AmdDdcSetupTimeLimitMask = $FF000000;
  AmdDdcSetupTimeLimitShift = 24;
  AmdDdcSpeedThresholdMask = $00000003;
  AmdDdcSpeedStartStopMask = $00000300;
  AmdDdcSpeedStartStopShift = 8;
  AmdDdcSpeedPrescaleMask = $FFFF0000;
  AmdDdcSpeedPrescaleShift = 16;
  AmdDdcHwStatusMask = $00000003;
  AmdPadClockMask = $00000001;
  AmdPadClockPullDown = $00000010;
  AmdPadDataMask = $00000100;
  AmdPadDataPullDown = $00001000;
  AmdPadAuxMode = $00010000;
  AmdPadClockA = $00000001;
  AmdPadDataA = $00000100;
  AmdPadClockEnable = $00000001;
  AmdPadDataEnable = $00000100;
  AmdI2cLightSleepForce = $00000001;
  AmdI2cMemoryPowerState = $00000001;

type
  TAmdDdcRead = function(Context: Pointer; const Register: TAmdRegister): LongWord;
  TAmdDdcWrite = procedure(Context: Pointer; const Register: TAmdRegister; Value: LongWord);
  TAmdDdcDelay = procedure(Context: Pointer; Microseconds: LongWord);

  TAmdDdcAccess = record
    Context: Pointer;
    Read: TAmdDdcRead;
    Write: TAmdDdcWrite;
    Delay: TAmdDdcDelay;
  end;

  { One message: Length bytes to or from the 7-bit Address. }
  TAmdI2cPayload = record
    Address: Byte;
    IsWrite: Boolean;
    Length: LongWord;
    Data: PByte;
  end;

{ dc_submit_i2c on the hardware engine of DDC line Line (0 for DDC1):
  the engine acquired (False when it is the hardware's or DMCU's), the
  payloads in order at Speed kHz, released. ReferenceKhz is the
  crystal's half (fw_info.pll_info.crystal_frequency >> 1), used when
  MICROSECOND_TIME_BASE_DIV is not set. }
function AmdDdcSubmit(constref Access: TAmdDdcAccess; constref Io: TAmdDisplayIoRegisters; Line: LongInt;
  ReferenceKhz: LongWord; const Payloads: array of TAmdI2cPayload; Speed: LongWord): Boolean;
{ EDID block Block (128 bytes) at 50h, with the segment at 30h past
  block 1 (drm_do_probe_ddc_edid, at amdgpu_dm_i2c_xfer's 100 kHz). }
function AmdDdcReadEdidBlock(constref Access: TAmdDdcAccess; constref Io: TAmdDisplayIoRegisters; Line: LongInt;
  ReferenceKhz: LongWord; Block: LongWord; Data: PByte): Boolean;

implementation

uses
  Runtime.Memory;

const
  StatusIdle = 0;
  StatusUsedBySoftware = 1;
  StatusUsedByHardware = 2;
  StatusDmcuOnly = 2;
  ActionWrite = $00;
  ActionRead = $10;
  ActionWriteMiddle = $40;
  ActionReadMiddle = $50;
  EdidAddress = $50;
  SegmentAddress = $30;
  AmdDmI2cSpeedKhz = 100;

type
  TChannelResult = (ChannelSucceeded, ChannelFailed, ChannelEngineBusy, ChannelTimeout, ChannelNoResponse);

  TEngine = record
    Access: TAmdDdcAccess;
    Io: ^TAmdDisplayIoRegisters;
    Line: LongInt;
    ReferenceKhz: LongWord;
    TransactionCount: LongWord;
    BufferUsedBytes: LongWord;
    BufferUsedWrite: LongWord;
    { dal_hw_gpio_open's store: the data and clock pins' MASK, A, EN. }
    DataMask, DataA, DataEnable: LongWord;
    ClockMask, ClockA, ClockEnable: LongWord;
  end;

function Read(var Engine: TEngine; const Register: TAmdRegister): LongWord;
begin
  Result := Engine.Access.Read(Engine.Access.Context, Register);
end;

procedure Write(var Engine: TEngine; const Register: TAmdRegister; Value: LongWord);
begin
  Engine.Access.Write(Engine.Access.Context, Register, Value);
end;

{ REG_UPDATE: read, the bits under Mask replaced, written. }
procedure Update(var Engine: TEngine; const Register: TAmdRegister; Mask, Bits: LongWord);
begin
  Write(Engine, Register, (Read(Engine, Register) and not Mask) or (Bits and Mask));
end;

procedure Delay(var Engine: TEngine; Microseconds: LongWord);
begin
  Engine.Access.Delay(Engine.Access.Context, Microseconds);
end;

function FieldOf(Value, Mask, Shift: LongWord): LongWord;
begin
  Result := (Value and Mask) shr Shift;
end;

function Lines(var Engine: TEngine): TAmdDdcLineRegisters;
begin
  Result := Engine.Io^.DdcLines[Engine.Line];
end;

{ --- The pad (dal_ddc_open, dal_ddc_close) ----------------------------------- }

{ hw_ddc's per-line fields: PHY_AUX_CNTL's AUXn_PAD_RXSEL (two bits from
  bit 10) and DC_GPIO_AUX_CTRL_5's DDC_PADn_I2CMODE (from bit 12). }
function ReceiverSelectMask(Line: LongInt): LongWord;
begin
  Result := LongWord(3) shl (10 + 2 * Line);
end;

function ReceiverSelectOne(Line: LongInt): LongWord;
begin
  Result := LongWord(1) shl (10 + 2 * Line);
end;

function I2cModeBit(Line: LongInt): LongWord;
begin
  Result := LongWord(1) shl (12 + Line);
end;

procedure OpenPad(var Engine: TEngine);
var
  Value: LongWord;
begin
  { dal_gpio_open_ex for the data pin, then the clock pin: the state kept,
    the pin given to the hardware (its MASK bit 0). }
  Engine.DataMask := FieldOf(Read(Engine, Lines(Engine).PadMask), AmdPadDataMask, 8);
  Engine.DataA := FieldOf(Read(Engine, Lines(Engine).PadA), AmdPadDataA, 8);
  Engine.DataEnable := FieldOf(Read(Engine, Lines(Engine).PadEnable), AmdPadDataEnable, 8);
  Update(Engine, Lines(Engine).PadMask, AmdPadDataMask, 0);
  Engine.ClockMask := FieldOf(Read(Engine, Lines(Engine).PadMask), AmdPadClockMask, 0);
  Engine.ClockA := FieldOf(Read(Engine, Lines(Engine).PadA), AmdPadClockA, 0);
  Engine.ClockEnable := FieldOf(Read(Engine, Lines(Engine).PadEnable), AmdPadClockEnable, 0);
  Update(Engine, Lines(Engine).PadMask, AmdPadClockMask, 0);
  { hw_ddc's set_config for GPIO_DDC_CONFIG_TYPE_MODE_I2C. }
  Value := Read(Engine, Lines(Engine).PadMask);
  if ((Value and AmdPadDataPullDown) = 0) or ((Value and AmdPadClockPullDown) = 0) then
    Write(Engine, Lines(Engine).PadMask, Value or AmdPadDataPullDown or AmdPadClockPullDown);
  if (Value and AmdPadAuxMode) <> 0 then
  begin
    if (Engine.DataEnable <> 0) or (Engine.ClockEnable <> 0) then
      Delay(Engine, 2000);
    Update(Engine, Lines(Engine).PadMask, AmdPadAuxMode, 0);
  end;
  Update(Engine, Engine.Io^.AuxControl5, I2cModeBit(Engine.Line), I2cModeBit(Engine.Line));
  Update(Engine, Engine.Io^.PhyAuxControl, ReceiverSelectMask(Engine.Line), ReceiverSelectOne(Engine.Line));
end;

procedure ClosePad(var Engine: TEngine);
begin
  { The clock pin, then the data pin: MASK, A, EN put back. }
  Update(Engine, Lines(Engine).PadMask, AmdPadClockMask, Engine.ClockMask);
  Update(Engine, Lines(Engine).PadA, AmdPadClockA, Engine.ClockA);
  Update(Engine, Lines(Engine).PadEnable, AmdPadClockEnable, Engine.ClockEnable);
  Update(Engine, Lines(Engine).PadMask, AmdPadDataMask, Engine.DataMask shl 8);
  Update(Engine, Lines(Engine).PadA, AmdPadDataA, Engine.DataA shl 8);
  Update(Engine, Lines(Engine).PadEnable, AmdPadDataEnable, Engine.DataEnable shl 8);
end;

{ --- The engine (dce_i2c_hw.c) --------------------------------------------------- }

function EngineAvailable(var Engine: TEngine): Boolean;
begin
  if (Read(Engine, Lines(Engine).HwStatus) and AmdDdcHwStatusMask) = StatusUsedByHardware then
    Exit(False);
  Result := FieldOf(Read(Engine, Engine.Io^.I2cArbitration), AmdI2cArbitrationAccessMask,
    AmdI2cArbitrationAccessShift) <> StatusDmcuOnly;
end;

function HardwareBusy(var Engine: TEngine): Boolean;
begin
  if (Read(Engine, Engine.Io^.I2cSwStatus) and AmdI2cSwStatusMask) = StatusIdle then
    Exit(False);
  Result := not EngineAvailable(Engine);
end;

procedure SetSpeed(var Engine: TEngine; Speed: LongWord);
var
  Value: LongWord;
  TimeBase: LongWord;
  CrystalDivider: LongWord;
  Reference: LongWord;
  Prescale: LongWord;
  StartStop: LongWord;
begin
  if Speed = 0 then
    Exit;
  Value := Read(Engine, Engine.Io^.TimeBaseDivider);
  TimeBase := Value and AmdTimeBaseDividerMask;
  CrystalDivider := FieldOf(Value, AmdCrystalDividerMask, AmdCrystalDividerShift);
  if CrystalDivider = 0 then
    CrystalDivider := 2;
  if TimeBase = 0 then
    Reference := Engine.ReferenceKhz * 2
  else
    Reference := TimeBase * 1000;
  Prescale := (Reference div CrystalDivider) div Speed;
  if Speed > 50 then
    StartStop := 2
  else
    StartStop := 1;
  Update(Engine, Lines(Engine).Speed, AmdDdcSpeedPrescaleMask or AmdDdcSpeedThresholdMask or AmdDdcSpeedStartStopMask,
    (Prescale shl AmdDdcSpeedPrescaleShift) or 2 or (StartStop shl AmdDdcSpeedStartStopShift));
end;

function AcquireEngine(var Engine: TEngine): Boolean;
var
  Status: LongWord;
begin
  Status := FieldOf(Read(Engine, Engine.Io^.I2cArbitration), AmdI2cArbitrationAccessMask, AmdI2cArbitrationAccessShift);
  if Status = StatusUsedBySoftware then
    Exit(True);
  if Status = StatusUsedByHardware then
    Exit(False);
  Update(Engine, Engine.Io^.I2cArbitration, AmdI2cArbitrationSwRequest, AmdI2cArbitrationSwRequest);
  Status := FieldOf(Read(Engine, Engine.Io^.I2cArbitration), AmdI2cArbitrationAccessMask, AmdI2cArbitrationAccessShift);
  Result := Status = StatusUsedBySoftware;
end;

function SetUpEngine(var Engine: TEngine): Boolean;
var
  Tries: LongInt;
begin
  Update(Engine, Engine.Io^.I2cControl, AmdI2cControlSoftReset, 0);
  if Engine.Io^.I2cMemoryLowPower then
  begin
    Update(Engine, Engine.Io^.I2cMemoryPowerControl, AmdI2cLightSleepForce, 0);
    { REG_WAIT(DIO_MEM_PWR_STATUS, I2C_MEM_PWR_STATE, 0, 0, 5). }
    for Tries := 1 to 5 do
      if (Read(Engine, Engine.Io^.I2cMemoryPowerStatus) and AmdI2cMemoryPowerState) = 0 then
        Break;
  end;
  if Engine.Io^.I2cClockEnable then
    Update(Engine, Lines(Engine).Setup, AmdDdcSetupClockEnable, AmdDdcSetupClockEnable);
  if not AcquireEngine(Engine) then
    Exit(False);
  SetSpeed(Engine, Engine.Io^.I2cSpeedKhz);
  Update(Engine, Engine.Io^.I2cControl, AmdI2cControlGo or AmdI2cControlSendReset or AmdI2cControlSwStatusReset or
    AmdI2cControlTransactionCountMask or AmdI2cControlDdcSelectMask,
    AmdI2cControlSwStatusReset or (LongWord(Engine.Line) shl AmdI2cControlDdcSelectShift));
  Update(Engine, Lines(Engine).Setup, AmdDdcSetupTimeLimitMask or AmdDdcSetupSendResetLength or AmdDdcSetupEnable,
    (LongWord(AmdI2cSetupTimeLimitDcn) shl AmdDdcSetupTimeLimitShift) or
    ((AmdI2cSendResetLength shl 2) and AmdDdcSetupSendResetLength) or AmdDdcSetupEnable);
  Update(Engine, Engine.Io^.I2cArbitration, AmdI2cArbitrationNoQueuedGo, 0);
  Result := True;
end;

procedure ReleaseEngine(var Engine: TEngine);
var
  Status: LongWord;
begin
  if (Read(Engine, Engine.Io^.I2cSwStatus) and AmdI2cSwStatusMask) = StatusUsedBySoftware then
    Update(Engine, Engine.Io^.I2cControl, AmdI2cControlSoftReset or AmdI2cControlSwStatusReset,
      AmdI2cControlSoftReset or AmdI2cControlSwStatusReset)
  else
    Update(Engine, Engine.Io^.I2cControl, AmdI2cControlSwStatusReset, AmdI2cControlSwStatusReset);
  { engine_keep_power_up_count is 1: DC_I2C_DDC1_ENABLE stays on. }
  SetSpeed(Engine, Engine.Io^.I2cHdcpSpeedKhz);
  Update(Engine, Engine.Io^.I2cArbitration, AmdI2cArbitrationSwDone, AmdI2cArbitrationSwDone);
  { cntl_stuck_hw_workaround. }
  Status := FieldOf(Read(Engine, Engine.Io^.I2cArbitration), AmdI2cArbitrationAccessMask, AmdI2cArbitrationAccessShift);
  if Status = StatusUsedBySoftware then
  begin
    Update(Engine, Engine.Io^.I2cArbitration, AmdI2cArbitrationSwDone, AmdI2cArbitrationSwDone);
    Read(Engine, Engine.Io^.I2cArbitration);
  end;
  if Engine.Io^.I2cMemoryLowPower then
    Update(Engine, Engine.Io^.I2cMemoryPowerControl, AmdI2cLightSleepForce, AmdI2cLightSleepForce);
end;

function ChannelStatus(var Engine: TEngine): TChannelResult;
var
  Value: LongWord;
begin
  Value := Read(Engine, Engine.Io^.I2cSwStatus);
  if (Value and AmdI2cSwStatusMask) = StatusUsedBySoftware then
    Result := ChannelEngineBusy
  else if (Value and AmdI2cSwStoppedOnNack) <> 0 then
    Result := ChannelNoResponse
  else if (Value and AmdI2cSwTimeout) <> 0 then
    Result := ChannelTimeout
  else if (Value and AmdI2cSwAborted) <> 0 then
    Result := ChannelFailed
  else
    Result := ChannelSucceeded;
end;

procedure ExecuteTransaction(var Engine: TEngine);
begin
  Update(Engine, Lines(Engine).Setup, AmdDdcSetupDataDriveEnable or AmdDdcSetupClockDriveEnable or
    AmdDdcSetupDataDriveSelect or AmdDdcSetupIntraTransactionDelayMask or AmdDdcSetupIntraByteDelayMask, 0);
  Update(Engine, Engine.Io^.I2cControl, AmdI2cControlSoftReset or AmdI2cControlSwStatusReset or
    AmdI2cControlSendReset or AmdI2cControlGo or AmdI2cControlTransactionCountMask,
    (Engine.TransactionCount - 1) shl AmdI2cControlTransactionCountShift);
  Update(Engine, Engine.Io^.I2cControl, AmdI2cControlGo, AmdI2cControlGo);
  Engine.TransactionCount := 0;
  Engine.BufferUsedBytes := 0;
end;

{ process_transaction: False when the engine is busy (Busy) or the
  transaction waits for the next one (it is not the last). }
function ProcessTransaction(var Engine: TEngine; Action: LongWord; Address: Byte; Data: PByte; Length: LongWord;
  out Busy: Boolean): Boolean;
var
  Last: Boolean;
  Bits: LongWord;
  Value: LongWord;
  Index: LongInt;
begin
  Busy := HardwareBusy(Engine);
  if Busy then
    Exit(False);
  Last := (Engine.TransactionCount = 3) or (Action = ActionWrite) or ((Action and ActionRead) <> 0);
  if Engine.TransactionCount <= 3 then
  begin
    Bits := AmdI2cTransactionStopOnNack or AmdI2cTransactionStart or
      ((Length shl AmdI2cTransactionCountShift) and AmdI2cTransactionCountMask);
    if (Action and ActionRead) <> 0 then
      Bits := Bits or AmdI2cTransactionRead;
    if Last then
      Bits := Bits or AmdI2cTransactionStop;
    Update(Engine, Engine.Io^.I2cTransactions[Engine.TransactionCount], AmdI2cTransactionStopOnNack or
      AmdI2cTransactionStart or AmdI2cTransactionRead or AmdI2cTransactionCountMask or AmdI2cTransactionStop, Bits);
  end;
  { The address, then a write's bytes, into the circular buffer. }
  if Engine.TransactionCount = 0 then
  begin
    Value := (LongWord(Address) shl AmdI2cDataByteShift) or AmdI2cDataIndexWrite;
    Engine.BufferUsedWrite := 0;
  end
  else
    Value := LongWord(Address) shl AmdI2cDataByteShift;
  Write(Engine, Engine.Io^.I2cData, Value);
  Inc(Engine.BufferUsedWrite);
  if (Action and ActionRead) = 0 then
    for Index := 0 to LongInt(Length) - 1 do
    begin
      Write(Engine, Engine.Io^.I2cData, (Value and not (AmdI2cDataIndexWrite or AmdI2cDataByteMask)) or
        (LongWord(Data[Index]) shl AmdI2cDataByteShift));
      Inc(Engine.BufferUsedWrite);
    end;
  Inc(Engine.TransactionCount);
  { As Linux: a write's length is counted down to 0 in its loop first. }
  if (Action and ActionRead) = 0 then
    Inc(Engine.BufferUsedBytes)
  else
    Inc(Engine.BufferUsedBytes, Length + 1);
  Result := Last;
end;

function TransactionTimeout(var Engine: TEngine; Length, Speed: LongWord): LongWord;
var
  Stretches: LongWord;
begin
  if Speed = 0 then
    Exit(0);
  Stretches := 1 + (Length shl 3) + 1 + (Engine.BufferUsedBytes shl 3) + (Engine.TransactionCount shl 1);
  Result := ((1000 * AmdI2cTimeoutClocks) div Speed) * Stretches;
end;

function WaitForResult(var Engine: TEngine; Timeout: LongWord): TChannelResult;
var
  Polls: LongWord;
begin
  if Timeout = 0 then
    Exit(ChannelSucceeded);
  Polls := 0;
  repeat
    Result := ChannelStatus(Engine);
    if Result <> ChannelEngineBusy then
      Break;
    Delay(Engine, 1);
    Inc(Polls);
  until Polls >= Timeout;
end;

function SubmitPayload(var Engine: TEngine; constref Payload: TAmdI2cPayload; Middle: Boolean; Speed: LongWord): Boolean;
var
  Action: LongWord;
  Address: Byte;
  Timeout: LongWord;
  Busy: Boolean;
  Index: LongInt;
begin
  if Payload.Length >= AmdI2cBufferBytes - Engine.BufferUsedBytes then
    Exit(False);
  if not Payload.IsWrite then
  begin
    if Middle then
      Action := ActionReadMiddle
    else
      Action := ActionRead;
  end
  else if Middle then
    Action := ActionWriteMiddle
  else
    Action := ActionWrite;
  if Payload.IsWrite then
    Address := Byte(Payload.Address shl 1)
  else
    Address := Byte((Payload.Address shl 1) or 1);
  Timeout := TransactionTimeout(Engine, Payload.Length + 1, Speed);
  { submit_channel_request_hw. }
  if ProcessTransaction(Engine, Action, Address, Payload.Data, Payload.Length, Busy) then
  begin
    if HardwareBusy(Engine) then
      Exit(False);
    Update(Engine, Engine.Io^.I2cControl, AmdI2cControlSwStatusReset, AmdI2cControlSwStatusReset);
    ExecuteTransaction(Engine);
  end
  else if Busy then
    Exit(False);
  if WaitForResult(Engine, Timeout) <> ChannelSucceeded then
    Exit(False);
  if not Payload.IsWrite then
  begin
    { process_channel_reply. }
    Write(Engine, Engine.Io^.I2cData, ((Engine.BufferUsedWrite shl AmdI2cDataIndexShift) and AmdI2cDataIndexMask) or
      AmdI2cDataRead or AmdI2cDataIndexWrite);
    for Index := 0 to LongInt(Payload.Length) - 1 do
      Payload.Data[Index] := Byte(FieldOf(Read(Engine, Engine.Io^.I2cData), AmdI2cDataByteMask, AmdI2cDataByteShift));
  end;
  Result := True;
end;

function AmdDdcSubmit(constref Access: TAmdDdcAccess; constref Io: TAmdDisplayIoRegisters; Line: LongInt;
  ReferenceKhz: LongWord; const Payloads: array of TAmdI2cPayload; Speed: LongWord): Boolean;
var
  Engine: TEngine;
  Index: LongInt;
begin
  if (Line < 0) or (Line >= Io.DdcCount) then
    Exit(False);
  ZeroMemory(@Engine, SizeOf(Engine));
  Engine.Access := Access;
  Engine.Io := @Io;
  Engine.Line := Line;
  Engine.ReferenceKhz := ReferenceKhz;
  { acquire_i2c_hw_engine. }
  if not EngineAvailable(Engine) then
    Exit(False);
  OpenPad(Engine);
  if not SetUpEngine(Engine) then
  begin
    { Released as Linux does; the pad's GPIO state is put back too
      (Linux leaves the DDC open there). }
    ReleaseEngine(Engine);
    ClosePad(Engine);
    Exit(False);
  end;
  { dce_i2c_submit_command_hw. }
  SetSpeed(Engine, Speed);
  Result := True;
  for Index := 0 to High(Payloads) do
    if not SubmitPayload(Engine, Payloads[Index], Index <> High(Payloads), Speed) then
    begin
      Result := False;
      Break;
    end;
  ReleaseEngine(Engine);
  ClosePad(Engine);
end;

function AmdDdcReadEdidBlock(constref Access: TAmdDdcAccess; constref Io: TAmdDisplayIoRegisters; Line: LongInt;
  ReferenceKhz: LongWord; Block: LongWord; Data: PByte): Boolean;
var
  Payloads: array[0..2] of TAmdI2cPayload;
  Segment: Byte;
  Start: Byte;
  Count: LongInt;
  Tries: LongInt;
begin
  Segment := Byte((Block * AmdEdidBlockBytes) shr 8);
  Start := Byte(Block * AmdEdidBlockBytes);
  Count := 0;
  if Segment <> 0 then
  begin
    Payloads[Count].Address := SegmentAddress;
    Payloads[Count].IsWrite := True;
    Payloads[Count].Length := 1;
    Payloads[Count].Data := @Segment;
    Inc(Count);
  end;
  Payloads[Count].Address := EdidAddress;
  Payloads[Count].IsWrite := True;
  Payloads[Count].Length := 1;
  Payloads[Count].Data := @Start;
  Inc(Count);
  Payloads[Count].Address := EdidAddress;
  Payloads[Count].IsWrite := False;
  Payloads[Count].Length := AmdEdidBlockBytes;
  Payloads[Count].Data := Data;
  Inc(Count);
  for Tries := 1 to AmdEdidTries do
    if AmdDdcSubmit(Access, Io, Line, ReferenceKhz, Payloads[0..Count - 1], AmdDmI2cSpeedKhz) then
      Exit(True);
  Result := False;
end;

end.
