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
  The bootloader messages (bmi.c): reading and writing the target's
  memory and SoC registers, executing code, the LZ stream of a fast
  download and the host interest words; then the QCA6174 family's PLL
  set-up (ath10k_hw_qca6174_enable_pll_clock), all of it before BMI_DONE.
  Results are 0 or a negated Linux error number.
}
unit AtherosWireless.Bmi;

{$mode objfpc}
{$pointermath on}

interface

uses
  AtherosWireless.Types;

procedure StartBmi(Device: PAtherosDevice);
function BmiFinish(Device: PAtherosDevice): Integer;
function BmiGetTargetInformation(Device: PAtherosDevice; out Version, TargetType: LongWord): Integer;
function BmiReadMemory(Device: PAtherosDevice; Address: LongWord; Buffer: PByte; Length: LongWord): Integer;
function BmiWriteMemory(Device: PAtherosDevice; Address: LongWord; Buffer: PByte; Length: LongWord): Integer;
function BmiExecute(Device: PAtherosDevice; Address, Parameter: LongWord; out Outcome: LongWord): Integer;
function BmiReadSocRegister(Device: PAtherosDevice; Address: LongWord; out Value: LongWord): Integer;
function BmiWriteSocRegister(Device: PAtherosDevice; Address, Value: LongWord): Integer;
function BmiSetStart(Device: PAtherosDevice; Address: LongWord): Integer;
function BmiFastDownload(Device: PAtherosDevice; Address: LongWord; Buffer: PByte; Length: LongWord): Integer;
{ ath10k_bmi_read32 / write32 of a host interest item (its offset). }
function BmiReadHostInterest(Device: PAtherosDevice; Item: LongWord; out Value: LongWord): Integer;
function BmiWriteHostInterest(Device: PAtherosDevice; Item, Value: LongWord): Integer;
{ qca6174_ops.enable_pll_clk: for QCA6174 hw3.2 and QCA9377 hw1.1. }
function EnablePllClock(Device: PAtherosDevice): Integer;

implementation

uses
  AtherosWireless.Bytes,
  AtherosWireless.Registers,
  AtherosWireless.Device,
  AtherosWireless.TargetAccess;

const
  ErrorIo = -5;
  ErrorBusy = -16;
  ErrorInvalid = -22;
  CommandBufferBytes = BmiMaximumDataSize + 8 + 4;

type
  TCommand = array[0..CommandBufferBytes - 1] of Byte;

procedure PutLe32(Data: PByte; Value: LongWord); inline;
begin
  Data[0] := Value and $FF;
  Data[1] := (Value shr 8) and $FF;
  Data[2] := (Value shr 16) and $FF;
  Data[3] := Value shr 24;
end;

function GetLe32(Data: PByte): LongWord; inline;
begin
  Result := LongWord(Data[0]) or (LongWord(Data[1]) shl 8) or (LongWord(Data[2]) shl 16) or
    (LongWord(Data[3]) shl 24);
end;

function Exchange(Device: PAtherosDevice; var Command: TCommand; Length: LongWord): Integer;
var
  None: LongWord;
begin
  None := 0;
  Result := ExchangeBmi(Device, @Command[0], Length, nil, None);
end;

procedure StartBmi(Device: PAtherosDevice);
begin
  Device^.BmiDoneSent := False;
end;

function BmiFinish(Device: PAtherosDevice): Integer;
var
  Command: TCommand;
begin
  if Device^.BmiDoneSent then
    Exit(0);
  Device^.BmiDoneSent := True;
  PutLe32(@Command[0], BmiDone);
  Result := Exchange(Device, Command, 4);
end;

function BmiGetTargetInformation(Device: PAtherosDevice; out Version, TargetType: LongWord): Integer;
var
  Command: TCommand;
  Response: array[0..BmiTargetInfoResponseBytes - 1] of Byte;
  Length: LongWord;
begin
  Version := 0;
  TargetType := 0;
  if Device^.BmiDoneSent then
    Exit(ErrorBusy);
  PutLe32(@Command[0], BmiGetTargetInfo);
  { The answer is bmi_resp.get_target_info: its length word (12), then
    the version and the type. }
  Length := SizeOf(Response);
  Result := ExchangeBmi(Device, @Command[0], 4, @Response[0], Length);
  if Result <> 0 then
    Exit;
  if not DecodeBmiTargetInformation(@Response[0], Length, Version, TargetType) then
  begin
    ReportNumber(Device, 'invalid get_target_info response length ', Length);
    Exit(ErrorIo);
  end;
end;

function BmiReadMemory(Device: PAtherosDevice; Address: LongWord; Buffer: PByte; Length: LongWord): Integer;
var
  Command: TCommand;
  Response: array[0..BmiMaximumDataSize - 1] of Byte;
  Chunk: LongWord;
begin
  if Device^.BmiDoneSent then
    Exit(ErrorBusy);
  Result := 0;
  while Length > 0 do
  begin
    Chunk := Length;
    if Chunk > BmiMaximumDataSize then
      Chunk := BmiMaximumDataSize;
    PutLe32(@Command[0], BmiReadMemory);
    PutLe32(@Command[4], Address);
    PutLe32(@Command[8], Chunk);
    Result := ExchangeBmi(Device, @Command[0], 12, @Response[0], Chunk);
    if Result <> 0 then
      Exit;
    if Chunk = 0 then
      Exit(ErrorIo);
    Move(Response[0], Buffer^, Chunk);
    Inc(Address, Chunk);
    Inc(Buffer, Chunk);
    Dec(Length, Chunk);
  end;
end;

function BmiWriteMemory(Device: PAtherosDevice; Address: LongWord; Buffer: PByte; Length: LongWord): Integer;
const
  HeaderBytes = 12;
var
  Command: TCommand;
  Chunk: LongWord;
begin
  if Device^.BmiDoneSent then
    Exit(ErrorBusy);
  Result := 0;
  while Length > 0 do
  begin
    Chunk := Length;
    if Chunk > BmiMaximumDataSize - HeaderBytes then
      Chunk := BmiMaximumDataSize - HeaderBytes;
    FillChar(Command[HeaderBytes], BmiMaximumDataSize - HeaderBytes, 0);
    Move(Buffer^, Command[HeaderBytes], Chunk);
    { roundup(txlen, 4), as the target reads whole words. }
    Chunk := (Chunk + 3) and not LongWord(3);
    PutLe32(@Command[0], BmiWriteMemory);
    PutLe32(@Command[4], Address);
    PutLe32(@Command[8], Chunk);
    Result := Exchange(Device, Command, HeaderBytes + Chunk);
    if Result <> 0 then
      Exit;
    if Chunk > Length then
      Chunk := Length;
    Inc(Address, Chunk);
    Inc(Buffer, Chunk);
    Dec(Length, Chunk);
  end;
end;

function BmiExecute(Device: PAtherosDevice; Address, Parameter: LongWord; out Outcome: LongWord): Integer;
var
  Command: TCommand;
  Response: array[0..3] of Byte;
  Length: LongWord;
begin
  Outcome := 0;
  if Device^.BmiDoneSent then
    Exit(ErrorBusy);
  PutLe32(@Command[0], BmiExecute);
  PutLe32(@Command[4], Address);
  PutLe32(@Command[8], Parameter);
  Length := SizeOf(Response);
  Result := ExchangeBmi(Device, @Command[0], 12, @Response[0], Length);
  if Result <> 0 then
    Exit;
  if Length < SizeOf(Response) then
    Exit(ErrorIo);
  Outcome := GetLe32(@Response[0]);
end;

function BmiReadSocRegister(Device: PAtherosDevice; Address: LongWord; out Value: LongWord): Integer;
var
  Command: TCommand;
  Response: array[0..3] of Byte;
  Length: LongWord;
begin
  Value := 0;
  if Device^.BmiDoneSent then
    Exit(ErrorBusy);
  PutLe32(@Command[0], BmiReadSocRegister);
  PutLe32(@Command[4], Address);
  Length := SizeOf(Response);
  Result := ExchangeBmi(Device, @Command[0], 8, @Response[0], Length);
  if Result = 0 then
    Value := GetLe32(@Response[0]);
end;

function BmiWriteSocRegister(Device: PAtherosDevice; Address, Value: LongWord): Integer;
var
  Command: TCommand;
begin
  if Device^.BmiDoneSent then
    Exit(ErrorBusy);
  PutLe32(@Command[0], BmiWriteSocRegister);
  PutLe32(@Command[4], Address);
  PutLe32(@Command[8], Value);
  Result := Exchange(Device, Command, 12);
end;

function BmiSetStart(Device: PAtherosDevice; Address: LongWord): Integer;
var
  Command: TCommand;
begin
  if Device^.BmiDoneSent then
    Exit(ErrorBusy);
  PutLe32(@Command[0], BmiSetAppStart);
  PutLe32(@Command[4], Address);
  Result := Exchange(Device, Command, 8);
end;

function LzStreamStart(Device: PAtherosDevice; Address: LongWord): Integer;
var
  Command: TCommand;
begin
  if Device^.BmiDoneSent then
    Exit(ErrorBusy);
  PutLe32(@Command[0], BmiLzStreamStart);
  PutLe32(@Command[4], Address);
  Result := Exchange(Device, Command, 8);
end;

function LzData(Device: PAtherosDevice; Buffer: PByte; Length: LongWord): Integer;
const
  HeaderBytes = 8;
var
  Command: TCommand;
  Chunk: LongWord;
begin
  if Device^.BmiDoneSent then
    Exit(ErrorBusy);
  Result := 0;
  while Length > 0 do
  begin
    Chunk := Length;
    if Chunk > BmiMaximumDataSize - HeaderBytes then
      Chunk := BmiMaximumDataSize - HeaderBytes;
    PutLe32(@Command[0], BmiLzData);
    PutLe32(@Command[4], Chunk);
    Move(Buffer^, Command[HeaderBytes], Chunk);
    Result := Exchange(Device, Command, HeaderBytes + Chunk);
    if Result <> 0 then
      Exit;
    Inc(Buffer, Chunk);
    Dec(Length, Chunk);
  end;
end;

function BmiFastDownload(Device: PAtherosDevice; Address: LongWord; Buffer: PByte; Length: LongWord): Integer;
var
  Trailer: array[0..3] of Byte;
  HeadLength, TrailerLength: LongWord;
begin
  HeadLength := Length and not LongWord(3);
  TrailerLength := Length - HeadLength;
  Result := LzStreamStart(Device, Address);
  if Result <> 0 then
    Exit;
  FillChar(Trailer, SizeOf(Trailer), 0);
  if TrailerLength > 0 then
    Move(Buffer[HeadLength], Trailer[0], TrailerLength);
  Result := LzData(Device, Buffer, HeadLength);
  if Result <> 0 then
    Exit;
  if TrailerLength > 0 then
  begin
    Result := LzData(Device, @Trailer[0], 4);
    if Result <> 0 then
      Exit;
  end;
  { Close the stream and open a (fake) new one: flushes the caches. }
  Result := LzStreamStart(Device, 0);
end;

function BmiReadHostInterest(Device: PAtherosDevice; Item: LongWord; out Value: LongWord): Integer;
var
  Bytes: array[0..3] of Byte;
begin
  Result := BmiReadMemory(Device, HostInterestAddress + Item, @Bytes[0], 4);
  if Result = 0 then
    Value := GetLe32(@Bytes[0])
  else
    Value := 0;
end;

function BmiWriteHostInterest(Device: PAtherosDevice; Item, Value: LongWord): Integer;
var
  Bytes: array[0..3] of Byte;
begin
  PutLe32(@Bytes[0], Value);
  Result := BmiWriteMemory(Device, HostInterestAddress + Item, @Bytes[0], 4);
end;

function WriteMemoryWord(Device: PAtherosDevice; Address, Value: LongWord): Integer;
var
  Bytes: array[0..3] of Byte;
begin
  PutLe32(@Bytes[0], Value);
  Result := BmiWriteMemory(Device, Address, @Bytes[0], 4);
end;

function WaitPllSettled(Device: PAtherosDevice): Integer;
var
  Limit: Integer;
  Value: LongWord;
begin
  { Busy wait (at most 1 s) for RTC_SYNC_STATUS to say ready. }
  Limit := 100000;
  repeat
    if BmiReadSocRegister(Device, RtcWmacBase or RtcSyncStatusOffset, Value) <> 0 then
      Exit(ErrorInvalid);
    if (Value and RtcSyncStatusPllChanging) = 0 then
      Break;
    Dec(Limit);
    StallMicroseconds(10);
  until Limit <= 0;
  if (Value and RtcSyncStatusPllChanging) <> 0 then
    Exit(ErrorInvalid);
  Result := 0;
end;

function EnablePllClock(Device: PAtherosDevice): Integer;
var
  Value, Select: LongWord;
  Clock: TAtherosClockParameters;

  function Update(Address, Clear, SetBits: LongWord): Boolean;
  var
    Current: LongWord;
  begin
    Result := (BmiReadSocRegister(Device, Address, Current) = 0) and
      (BmiWriteSocRegister(Device, Address, (Current and not Clear) or SetBits) = 0);
  end;

begin
  Result := ErrorInvalid;
  if BmiReadSocRegister(Device, RtcSocBase or EfuseOffset, Value) <> 0 then
    Exit;
  Select := (Value and EfuseCrystalSelectMask) shr EfuseCrystalSelectShift;
  { Linux allows an index equal to ATH10K_HW_REFCLK_COUNT, one past
    its table: refused here. }
  if Select >= AtherosClockCount then
    Exit;
  Clock := AtherosClocks[Select];
  if not Update(RtcSocBase or BasebandPllConfigOffset, BasebandPllFractionMask or BasebandPllOutputDivideMask,
    (Clock.Fraction and BasebandPllFractionMask) or
    ((Clock.OutputDivide shl BasebandPllOutputDivideShift) and BasebandPllOutputDivideMask)) then
    Exit;
  if not Update(RtcWmacBase or WlanPllSettleOffset, WlanPllSettleTimeMask,
    Clock.SettleTime and WlanPllSettleTimeMask) then
    Exit;
  if not Update(RtcSocBase or SocCoreClockControlOffset, SocCoreClockControlDivideMask, 1) then
    Exit;
  if WriteMemoryWord(Device, CoreClockDivideAddress, 1) <> 0 then
    Exit;
  if not Update(RtcWmacBase or WlanPllControlOffset, 0,
    ((Clock.ReferenceDivide shl WlanPllControlReferenceDivideShift) and WlanPllControlReferenceDivideMask) or
    (Clock.Divide and WlanPllControlDivideMask) or
    ((LongWord(1) shl WlanPllControlNoPowerDownShift) and WlanPllControlNoPowerDownMask)) then
    Exit;
  if WaitPllSettled(Device) <> 0 then
    Exit;
  if not Update(RtcWmacBase or WlanPllControlOffset, WlanPllControlBypassMask, 0) then
    Exit;
  if WaitPllSettled(Device) <> 0 then
    Exit;
  if not Update(RtcSocBase or SocCpuClockOffset, SocCpuClockStandardMask, 1) then
    Exit;
  if not Update(RtcWmacBase or WlanPllControlOffset, WlanPllControlNoPowerDownMask, 0) then
    Exit;
  if WriteMemoryWord(Device, CpuPllInitAddress, 1) <> 0 then
    Exit;
  if WriteMemoryWord(Device, CpuSpeedAddress, Device^.Chip^.TargetCpuFrequency) <> 0 then
    Exit;
  Result := 0;
end;

end.
