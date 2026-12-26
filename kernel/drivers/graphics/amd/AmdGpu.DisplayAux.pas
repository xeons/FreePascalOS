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
  The display's AUX engines (docs/architecture/amd-laptop-graphics.md,
  "Phoenix (RDNA3 integrated)"): native AUX reads and writes of a DisplayPort or
  eDP sink's DPCD and EDID over I2C over AUX, one engine (DP_AUXn) a
  port. The engine is taken from the arbiter for software (not while
  DMCUB holds it: PSR and the panel's power sequencing are its), the
  request's bytes written into its buffer, the reply's read back;
  deferred replies are sent again, timeouts and bad replies a few
  times. Each DCN's engines are AmdGpu.DisplayIoRegisters' (DCN 3.0,
  3.1.4, 3.2 and 4.0.1); the pad is left in the AUX mode the firmware set (the GOP trained the
  panel's link through it). Passive level; a transaction takes at most
  a few milliseconds.

  Translated from Linux's drivers/gpu/drm/amd/display/dc/dce/dce_aux.c
  (acquire_engine, submit_channel_request, get_channel_status,
  read_channel_reply, release_engine, the retry counts), which carries
  this notice:

  Copyright 2012-15 Advanced Micro Devices, Inc.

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
unit AmdGpu.DisplayAux;

{$mode objfpc}
{$pointermath on}

interface

uses
  AmdGpu.Device;

{ How many AUX engines the GPU's DCN has that the driver knows (0: none). }
function AmdAuxEngineCount(Gpu: PAmdGpu): LongInt;

{ Native AUX: Count (1..16) bytes of the DPCD at Address. }
function ReadAmdDpcd(Gpu: PAmdGpu; Engine: LongInt; Address: LongWord; Data: PByte; Count: LongWord): Boolean;
function WriteAmdDpcd(Gpu: PAmdGpu; Engine: LongInt; Address: LongWord; Data: PByte; Count: LongWord): Boolean;
{ The 128-byte EDID block Block over I2C over AUX. }
function ReadAmdEdidOverAux(Gpu: PAmdGpu; Engine: LongInt; Block: LongWord; Data: PByte): Boolean;

implementation

uses
  Kernel.Clock,
  AmdGpu.Discovery,
  AmdGpu.RegisterTypes,
  AmdGpu.Registers,
  AmdGpu.DpMessages;

const
  { AUX_REG_RW_CNTL_STATUS: who has the engine's registers. }
  SoftwareCanAccess = 1;
  DmcuCanAccess = 2;
  { dce_aux.c's retry counts. }
  InvalidReplyRetries = 1;
  TimeoutRetries = 2;
  DeferRetries = 6;
  { A transaction's longest wait (the sink has 400 us to answer, then
    the engine's own timeout), and the reset's. }
  DoneTimeoutMicroseconds = 10 * 1000;
  ResetTimeoutMicroseconds = 1000;
  DeferWaitMicroseconds = 500;

type
  TTransferResult = (TransferDone, TransferTimeout, TransferInvalidReply, TransferHpdLow, TransferBusy);

function AmdAuxEngineCount(Gpu: PAmdGpu): LongInt;
begin
  if Gpu^.HasDcn and Gpu^.Dcn.HasIo then
    Result := Gpu^.Dcn.Io.AuxCount
  else
    Result := 0;
end;

function ReadAux(Gpu: PAmdGpu; const Register: TAmdRegister): LongWord;
begin
  Result := ReadIpRegister(Gpu, AmdIpDcn, Register);
end;

procedure WriteAux(Gpu: PAmdGpu; const Register: TAmdRegister; Value: LongWord);
begin
  WriteIpRegister(Gpu, AmdIpDcn, Register, Value);
end;

{ Polls until (Register and Mask) = Expected; False after Microseconds. }
function WaitAux(Gpu: PAmdGpu; const Register: TAmdRegister; Mask, Expected: LongWord;
  Microseconds: QWord): Boolean;
var
  Deadline: QWord;
begin
  Deadline := ClockNanoseconds + Microseconds * 1000;
  repeat
    if (ReadAux(Gpu, Register) and Mask) = Expected then
      Exit(True);
  until ClockNanoseconds > Deadline;
  Result := (ReadAux(Gpu, Register) and Mask) = Expected;
end;

procedure DelayMicroseconds(Microseconds: QWord);
var
  Deadline: QWord;
begin
  Deadline := ClockNanoseconds + Microseconds * 1000;
  while ClockNanoseconds < Deadline do
    ;
end;

{ acquire_engine: the AUX block on (reset once), then the arbiter asked
  for software's access. }
function AcquireEngine(Gpu: PAmdGpu; Engine: LongInt): Boolean;
var
  Value: LongWord;
begin
  Value := ReadAux(Gpu, Gpu^.Dcn.Io.Aux[Engine].ArbControl);
  if GetRegisterField(Value, Gpu^.Dcn.Io.ArbAccessStatus) = DmcuCanAccess then
    Exit(False);
  Value := ReadAux(Gpu, Gpu^.Dcn.Io.Aux[Engine].Control);
  if GetRegisterField(Value, Gpu^.Dcn.Io.AuxEnable) = 0 then
  begin
    Value := SetRegisterField(Value, Gpu^.Dcn.Io.AuxEnable, 1);
    Value := SetRegisterField(Value, Gpu^.Dcn.Io.AuxReset, 1);
    WriteAux(Gpu, Gpu^.Dcn.Io.Aux[Engine].Control, Value);
    WaitAux(Gpu, Gpu^.Dcn.Io.Aux[Engine].Control, Gpu^.Dcn.Io.AuxResetDone.Mask,
      Gpu^.Dcn.Io.AuxResetDone.Mask, ResetTimeoutMicroseconds);
    Value := SetRegisterField(Value, Gpu^.Dcn.Io.AuxReset, 0);
    WriteAux(Gpu, Gpu^.Dcn.Io.Aux[Engine].Control, Value);
    WaitAux(Gpu, Gpu^.Dcn.Io.Aux[Engine].Control, Gpu^.Dcn.Io.AuxResetDone.Mask, 0, ResetTimeoutMicroseconds);
  end;
  Value := ReadAux(Gpu, Gpu^.Dcn.Io.Aux[Engine].ArbControl);
  WriteAux(Gpu, Gpu^.Dcn.Io.Aux[Engine].ArbControl, SetRegisterField(Value, Gpu^.Dcn.Io.ArbSoftwareRequest, 1));
  Value := ReadAux(Gpu, Gpu^.Dcn.Io.Aux[Engine].ArbControl);
  Result := GetRegisterField(Value, Gpu^.Dcn.Io.ArbAccessStatus) = SoftwareCanAccess;
end;

procedure ReleaseEngine(Gpu: PAmdGpu; Engine: LongInt);
var
  Value: LongWord;
begin
  Value := ReadAux(Gpu, Gpu^.Dcn.Io.Aux[Engine].ArbControl);
  Value := SetRegisterField(Value, Gpu^.Dcn.Io.ArbSoftwareDone, 1);
  Value := SetRegisterField(Value, Gpu^.Dcn.Io.ArbSoftwareRequest, 0);
  WriteAux(Gpu, Gpu^.Dcn.Io.Aux[Engine].ArbControl, Value);
end;

{ submit_channel_request: the bytes into the engine's buffer, then go. }
procedure SubmitRequest(Gpu: PAmdGpu; Engine: LongInt; const Message: TDpMessage);
var
  Value: LongWord;
  Index: Integer;
begin
  Value := ReadAux(Gpu, Gpu^.Dcn.Io.Aux[Engine].InterruptControl);
  WriteAux(Gpu, Gpu^.Dcn.Io.Aux[Engine].InterruptControl,
    SetRegisterField(Value, Gpu^.Dcn.Io.InterruptDoneAck, 1));
  WaitAux(Gpu, Gpu^.Dcn.Io.Aux[Engine].SwStatus, Gpu^.Dcn.Io.StatusDone.Mask, 0, DoneTimeoutMicroseconds);
  Value := ReadAux(Gpu, Gpu^.Dcn.Io.Aux[Engine].SwControl);
  Value := SetRegisterField(Value, Gpu^.Dcn.Io.SwStartDelay, 0);
  Value := SetRegisterField(Value, Gpu^.Dcn.Io.SwWriteBytes, Message.Count);
  WriteAux(Gpu, Gpu^.Dcn.Io.Aux[Engine].SwControl, Value);
  { The first byte at index 0 (the index written, not incremented), the
    rest one after another. }
  Value := ReadAux(Gpu, Gpu^.Dcn.Io.Aux[Engine].SwData);
  Value := SetRegisterField(Value, Gpu^.Dcn.Io.SwDataIndex, 0);
  Value := SetRegisterField(Value, Gpu^.Dcn.Io.SwDataRead, 0);
  Value := SetRegisterField(Value, Gpu^.Dcn.Io.SwDataNoIncrement, 1);
  Value := SetRegisterField(Value, Gpu^.Dcn.Io.SwDataByte, Message.Bytes[0]);
  WriteAux(Gpu, Gpu^.Dcn.Io.Aux[Engine].SwData, Value);
  Value := SetRegisterField(Value, Gpu^.Dcn.Io.SwDataNoIncrement, 0);
  for Index := 1 to Message.Count - 1 do
  begin
    Value := SetRegisterField(Value, Gpu^.Dcn.Io.SwDataByte, Message.Bytes[Index]);
    WriteAux(Gpu, Gpu^.Dcn.Io.Aux[Engine].SwData, Value);
  end;
  Value := ReadAux(Gpu, Gpu^.Dcn.Io.Aux[Engine].SwControl);
  WriteAux(Gpu, Gpu^.Dcn.Io.Aux[Engine].SwControl, SetRegisterField(Value, Gpu^.Dcn.Io.SwGo, 1));
end;

{ get_channel_status and read_channel_reply: Reply gets the reply's
  bytes (its first the reply code's), Received how many. }
function ReadReply(Gpu: PAmdGpu; Engine: LongInt; Reply: PByte; Capacity: LongWord;
  out Received: LongWord): TTransferResult;
const
  InvalidMask = $00004000 or $00100000 or $00400000 or $00800000;
var
  Status: LongWord;
  Value: LongWord;
  Index: Integer;
begin
  Received := 0;
  if not WaitAux(Gpu, Gpu^.Dcn.Io.Aux[Engine].SwStatus, Gpu^.Dcn.Io.StatusDone.Mask,
     Gpu^.Dcn.Io.StatusDone.Mask, DoneTimeoutMicroseconds) then
    Exit(TransferTimeout);
  Status := ReadAux(Gpu, Gpu^.Dcn.Io.Aux[Engine].SwStatus);
  if (Status and Gpu^.Dcn.Io.StatusHotPlugGone.Mask) <> 0 then
    Exit(TransferHpdLow);
  if (Status and (Gpu^.Dcn.Io.StatusTimeoutState.Mask or Gpu^.Dcn.Io.StatusTimeout.Mask)) <> 0 then
    Exit(TransferTimeout);
  { AUX_SW_RX_INVALID_STOP, _RECV_NO_DET, _RECV_INVALID_H and _L. }
  if (Status and InvalidMask) <> 0 then
    Exit(TransferInvalidReply);
  Received := GetRegisterField(Status, Gpu^.Dcn.Io.StatusReplyBytes);
  if Received = 0 then
    Exit(TransferInvalidReply);
  if Received > Capacity then
    Received := Capacity;
  Value := ReadAux(Gpu, Gpu^.Dcn.Io.Aux[Engine].SwData);
  Value := SetRegisterField(Value, Gpu^.Dcn.Io.SwDataIndex, 0);
  Value := SetRegisterField(Value, Gpu^.Dcn.Io.SwDataNoIncrement, 1);
  Value := SetRegisterField(Value, Gpu^.Dcn.Io.SwDataRead, 1);
  WriteAux(Gpu, Gpu^.Dcn.Io.Aux[Engine].SwData, Value);
  for Index := 0 to Received - 1 do
    Reply[Index] := Byte(GetRegisterField(ReadAux(Gpu, Gpu^.Dcn.Io.Aux[Engine].SwData), Gpu^.Dcn.Io.SwDataByte));
  Result := TransferDone;
end;

{ One transaction with dce_aux_transfer_with_retries' retries; True on
  an ACK, with a read's data in Data. }
function Transact(Gpu: PAmdGpu; Engine: LongInt; const Message: TDpMessage; Data: PByte; Count: LongWord;
  IsRead: Boolean): Boolean;
var
  Reply: array[0..DpAuxMaximumMessage - 1] of Byte;
  Received: LongWord;
  Outcome: TTransferResult;
  Defers, Timeouts, Invalid: LongInt;
  Code: Byte;
  Index: Integer;
begin
  Result := False;
  if (Engine < 0) or (Engine >= AmdAuxEngineCount(Gpu)) then
    Exit;
  Defers := 0;
  Timeouts := 0;
  Invalid := 0;
  while True do
  begin
    if not AcquireEngine(Gpu, Engine) then
    begin
      ReleaseEngine(Gpu, Engine);
      Exit;
    end;
    SubmitRequest(Gpu, Engine, Message);
    Outcome := ReadReply(Gpu, Engine, @Reply[0], Length(Reply), Received);
    ReleaseEngine(Gpu, Engine);
    case Outcome of
      TransferHpdLow, TransferBusy:
        Exit;
      TransferTimeout:
        begin
          Inc(Timeouts);
          if Timeouts > TimeoutRetries then
            Exit;
          Continue;
        end;
      TransferInvalidReply:
        begin
          Inc(Invalid);
          if Invalid > InvalidReplyRetries then
            Exit;
          Continue;
        end;
    end;
    Code := DpReplyCode(Reply[0]);
    if DpReplyIsDefer(Code) then
    begin
      Inc(Defers);
      if Defers > DeferRetries then
        Exit;
      DelayMicroseconds(DeferWaitMicroseconds);
      Continue;
    end;
    if Code <> DpReplyAck then
      Exit;
    if IsRead and (Count > 0) then
    begin
      if Received - 1 < Count then
        Exit;
      for Index := 0 to Count - 1 do
        Data[Index] := Reply[1 + Index];
    end;
    Exit(True);
  end;
end;

function Request(Gpu: PAmdGpu; Engine: LongInt; Command: Byte; Address: LongWord; Data: PByte; Count: LongWord;
  IsRead: Boolean): Boolean;
var
  Message: TDpMessage;
begin
  Result := MakeDpRequest(Command, Address, Data, Count, IsRead, Message) and
    Transact(Gpu, Engine, Message, Data, Count, IsRead);
end;

function ReadAmdDpcd(Gpu: PAmdGpu; Engine: LongInt; Address: LongWord; Data: PByte; Count: LongWord): Boolean;
begin
  Result := (Count > 0) and Request(Gpu, Engine, DpAuxNativeRead, Address, Data, Count, True);
end;

function WriteAmdDpcd(Gpu: PAmdGpu; Engine: LongInt; Address: LongWord; Data: PByte; Count: LongWord): Boolean;
begin
  Result := (Count > 0) and Request(Gpu, Engine, DpAuxNativeWrite, Address, Data, Count, False);
end;

function ReadAmdEdidOverAux(Gpu: PAmdGpu; Engine: LongInt; Block: LongWord; Data: PByte): Boolean;
var
  Offset: Byte;
  Chunk: LongWord;
begin
  Result := False;
  { The offset written (middle of transaction), 16 bytes at a time, then
    the transaction ended with an address-only stop. }
  Offset := Byte((Block * 128) and $FF);
  if not Request(Gpu, Engine, DpAuxI2cWrite or DpAuxI2cMiddleOfTransaction, DpEdidAddress, @Offset, 1, False) then
    Exit;
  for Chunk := 0 to 7 do
    if not Request(Gpu, Engine, DpAuxI2cRead or DpAuxI2cMiddleOfTransaction, DpEdidAddress, Data + Chunk * 16, 16,
       True) then
      Exit;
  Request(Gpu, Engine, DpAuxI2cRead, DpEdidAddress, nil, 0, True);
  Result := True;
end;

end.
