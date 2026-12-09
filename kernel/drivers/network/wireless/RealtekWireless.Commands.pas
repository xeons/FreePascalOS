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
  The command channel to a running Realtek 802.11ax firmware (rtw89's
  fw.c): H2C packets (rtw89_h2c_pkt_set_hdr: the sequence number, a
  receive acknowledgement asked for every fourth on the AX chips, a done
  acknowledgement when the caller waits) sent on DMA channel 12, and the
  C2H packets the firmware sends back on the RX queue: the
  acknowledgements (C2H class 0, rtw89_fw_c2h_cmd_handle's MAC info)
  counted so a caller can wait for one, everything else handed to the
  driver's handler and logged when unknown.
}
unit RealtekWireless.Commands;

{$mode objfpc}
{$pointermath on}

interface

uses
  RealtekWireless.Device;

const
  { C2H categories and the MAC info class. }
  C2hCategoryTest = 0;
  C2hCategoryMac = 1;
  C2hCategoryOutsource = 2;
  C2hClassInfo = 0;
  C2hClassFirmwareInfo = 1;
  C2hClassScanOffload = $1C;
  C2hFunctionReceiveAck = 1;
  C2hFunctionDoneAck = 2;
  C2hFunctionBcnCount = 3;

type
  { The four words of an H2CREG/C2HREG message (the first word's low
    16 bits are the header: function 6:0, length 11:8). }
  TRegisterMessage = array[0..3] of LongWord;

{ rtw89_fw_msg_reg: Request (ContentBytes after the 2-byte header) sent
  through the H2CREG registers, the firmware's C2HREG reply read into
  Reply. False on a timeout. Passive level. }
function ExchangeRegisterMessage(Device: PRealtekDevice; FunctionId: Byte; var Request: TRegisterMessage;
  ContentBytes: Integer; out Reply: TRegisterMessage): Boolean;

{ Sends Payload as an H2C of Category/ClassId/FunctionId; WaitDone
  waits up to a second for the firmware's done acknowledgement. Passive
  level. }
function SendH2c(Device: PRealtekDevice; Category, ClassId, FunctionId: Byte; Payload: PByte; Length: Integer;
  WaitDone: Boolean): Boolean;
{ The C2H dispatcher installed as Device^.C2hHandler: acknowledgements
  here, the rest to Forward (nil: logged). }
procedure HandleC2h(Device: PRealtekDevice; Category, ClassId, FunctionId: Byte; Payload: PByte; Length: Integer);
procedure SetC2hForward(Handler: TC2hHandler);

implementation

uses
  Memory.KernelHeap,
  Kernel.Scheduler,
  IntelWireless.Bytes,
  RealtekWireless.Descriptors,
  RealtekWireless.Pci,
  Debug.Output;

var
  Forward: TC2hHandler;
  { The last done acknowledgement: class, function, sequence, status. }
  LastDone: LongWord;
  DoneCount: LongWord;

procedure SetC2hForward(Handler: TC2hHandler);
begin
  Forward := Handler;
end;

function SendH2c(Device: PRealtekDevice; Category, ClassId, FunctionId: Byte; Payload: PByte; Length: Integer;
  WaitDone: Boolean): Boolean;
var
  Buffer: PByte;
  Sequence: Byte;
  Before: LongWord;
  Waited: Integer;
begin
  Result := False;
  if not Device^.FirmwareReady then
    Exit;
  Buffer := AllocateKernelMemory(Length + H2cHeaderBytes);
  if Buffer = nil then
    Exit;
  Sequence := Device^.H2cSequence;
  FillH2cHeader(Buffer, Category, ClassId, FunctionId, Sequence, Length, (Sequence mod 4) = 0, WaitDone, False);
  if Length > 0 then
    Move(Payload^, Buffer[H2cHeaderBytes], Length);
  Device^.H2cSequence := Sequence + 1;
  Before := DoneCount;
  Result := SendCommand(Device, Buffer, Length + H2cHeaderBytes, False, 50);
  FreeKernelMemory(Buffer);
  if not Result then
  begin
    Say(Device, 'H2C ');
    DebugWriteHex(ClassId, 2);
    DebugWrite('/');
    DebugWriteHex(FunctionId, 2);
    DebugWrite(' could not be sent (command ring full)');
    SayEnd;
    Exit;
  end;
  if not WaitDone then
    Exit;
  Waited := 0;
  while (DoneCount = Before) and (Waited < 1000) do
  begin
    SleepMilliseconds(1);
    Inc(Waited);
  end;
  if DoneCount = Before then
  begin
    Say(Device, 'H2C ');
    DebugWriteHex(ClassId, 2);
    DebugWrite('/');
    DebugWriteHex(FunctionId, 2);
    DebugWrite(': no done acknowledgement in a second');
    SayEnd;
    Result := False;
  end
  else if (LastDone shr 24) <> 0 then
  begin
    Say(Device, 'H2C ');
    DebugWriteHex(ClassId, 2);
    DebugWrite('/');
    DebugWriteHex(FunctionId, 2);
    DebugWrite(' refused by the firmware, status ');
    DebugWriteDecimal(LastDone shr 24);
    SayEnd;
    Result := False;
  end;
end;

const
  RegH2cregCtrl = $8160;
  RegC2hregCtrl = $8164;
  RegH2cregData0 = $8140;
  RegC2hregData0 = $8150;
  RegUdm1 = $1F4;
  BitH2cregTrigger = $1;

function ExchangeRegisterMessage(Device: PRealtekDevice; FunctionId: Byte; var Request: TRegisterMessage;
  ContentBytes: Integer; out Reply: TRegisterMessage): Boolean;
var
  Index, Waited: Integer;
begin
  Result := False;
  FillChar(Reply, SizeOf(Reply), 0);
  Waited := 0;
  while Read8(Device, RegH2cregCtrl) <> 0 do
  begin
    if Waited >= 5 then
    begin
      SayLine(Device, 'the firmware does not take register messages');
      Exit;
    end;
    SleepMilliseconds(1);
    Inc(Waited);
  end;
  Request[0] := (Request[0] and $FFFFF080) or (FunctionId and $7F) or
    ((LongWord((ContentBytes + 2 + 3) div 4) and $F) shl 8);
  for Index := 0 to 3 do
    Write32(Device, RegH2cregData0 + LongWord(Index) * 4, Request[Index]);
  Inc(Device^.RegisterMessagesSent);
  WriteMask8(Device, RegUdm1 + 1, $F, Device^.RegisterMessagesSent);
  Write8(Device, RegH2cregCtrl, BitH2cregTrigger);
  Waited := 0;
  while Read8(Device, RegC2hregCtrl) = 0 do
  begin
    if Waited >= 1000 then
    begin
      SayLine(Device, 'no reply to a register message in a second');
      Exit;
    end;
    SleepMilliseconds(1);
    Inc(Waited);
  end;
  for Index := 0 to 3 do
    Reply[Index] := Read32(Device, RegC2hregData0 + LongWord(Index) * 4);
  Write8(Device, RegC2hregCtrl, 0);
  Inc(Device^.RegisterMessagesReceived);
  WriteMask8(Device, RegUdm1 + 1, $F0, Device^.RegisterMessagesReceived);
  Result := True;
end;

procedure HandleC2h(Device: PRealtekDevice; Category, ClassId, FunctionId: Byte; Payload: PByte; Length: Integer);
begin
  if (Category = C2hCategoryMac) and (ClassId = C2hClassInfo) then
    case FunctionId of
      C2hFunctionReceiveAck:
        Exit;
      C2hFunctionDoneAck:
        begin
          { rtw89_c2h_done_ack: w2 class, function, status, sequence. }
          if Length >= 4 then
          begin
            LastDone := GetLong(Payload, 0) and $FFFFFF or (LongWord(Payload[2]) shl 24);
            { H2C_FUNC_ADD_SCANOFLD_CH: only the return's low 6 bits are
              a status (RTW89_C2H_SCAN_DONE_ACK_RETURN). }
            if (((Payload[0] shr 2) and $3F) = $9) and (Payload[1] = $16) then
              LastDone := LastDone and $3FFFFFFF;
          end;
          Inc(DoneCount);
          Exit;
        end;
    end;
  if Assigned(Forward) then
  begin
    Forward(Device, Category, ClassId, FunctionId, Payload, Length);
    Exit;
  end;
  Say(Device, 'C2H category ');
  DebugWriteDecimal(Category);
  DebugWrite(' class 0x');
  DebugWriteHex(ClassId, 2);
  DebugWrite(' function 0x');
  DebugWriteHex(FunctionId, 2);
  DebugWrite(', ');
  DebugWriteDecimal(Length);
  DebugWrite(' bytes');
  SayEnd;
end;

end.
