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
  The target's memory through the diagnostic copy engine (CE7:
  ath10k_pci_diag_read_mem, diag_write_mem, with
  ath10k_pci_qca6174_targ_cpu_to_ce_addr) and BMI's request and answer
  over CE0 and CE1 (ath10k_pci_hif_exchange_bmi_msg, ath10k_pci_bmi_wait).
  Both poll: they run at passive level before interrupts are on.
}
unit AtherosWireless.TargetAccess;

{$mode objfpc}
{$pointermath on}

interface

uses
  AtherosWireless.Types;

{ The diagnostic window; 0 or a negated error number. Passive level. }
function DiagRead(Device: PAtherosDevice; Address: LongWord; Data: PByte; Length: LongWord): Integer;
function DiagWrite(Device: PAtherosDevice; Address: LongWord; Data: PByte; Length: LongWord): Integer;
function DiagRead32(Device: PAtherosDevice; Address: LongWord; out Value: LongWord): Integer;
function DiagWrite32(Device: PAtherosDevice; Address, Value: LongWord): Integer;

{ A BMI request and its answer (ResponseLength in: the room, out: what
  came; nil Response: none expected). 0 or a negated error number. }
function ExchangeBmi(Device: PAtherosDevice; Request: PByte; RequestLength: LongWord; Response: PByte;
  var ResponseLength: LongWord): Integer;

implementation

uses
  AtherosWireless.Bytes,
  Kernel.SpinLock,
  Kernel.Mutex,
  Kernel.PriorityLevel,
  Kernel.Clock,
  Kernel.Scheduler,
  AtherosWireless.Registers,
  AtherosWireless.CopyEngine,
  AtherosWireless.Device,
  AtherosWireless.Pipes,
  Debug.Output;

const
  ErrorIo = -5;
  ErrorBusy = -16;
  ErrorTimedOut = -110;
  ErrorInvalid = -22;

{ --- The diagnostic window ---------------------------------------------------------- }

{ ath10k_pci_qca6174_targ_cpu_to_ce_addr. }
function TargetToEngineAddress(Device: PAtherosDevice; Address: LongWord): LongWord;
begin
  Result := (ReadRegister(Device, SocCoreBase + CoreControlAddress) and $7FF) shl 21;
  if Address >= $100000 then
    Result := Result or $100000;
  Result := Result or (Address and $FFFFF);
end;

{ One CE7 transfer: Destination is posted, Source sent, both waited for
  (DIAG_ACCESS_CE_TIMEOUT_US in DIAG_ACCESS_CE_WAIT_US steps). }
function DiagTransfer(Device: PAtherosDevice; Source, Destination, Length: LongWord): Integer;
var
  Pipe: PAtherosPipe;
  Item: TPipeItem;
  Context: Pointer;
  Bytes: LongWord;
  Waited: LongWord;
  PreviousLevel: TPriorityLevel;
  Done: Boolean;
  Index: LongWord;
begin
  Pipe := @Device^.Pipes[DiagCopyEngine];
  PreviousLevel := AcquireSpinLock(Device^.PipeLock);
  Done := PostCopyEngineDestination(Pipe^.Destination, Pointer(PtrUInt(Destination) or 1), Destination);
  if Done then
    WriteEngine(Device, DiagCopyEngine, CopyEngineDestinationWriteIndex, Pipe^.Destination.WriteIndex);
  ReleaseSpinLock(Device^.PipeLock, PreviousLevel);
  if not Done then
    Exit(ErrorBusy);
  Item.Context := nil;
  Item.Address := Source;
  Item.Length := Length;
  Item.TransferId := 0;
  PreviousLevel := AcquireSpinLock(Device^.PipeLock);
  Done := SendItemLocked(Device, Pipe, Item, 0);
  ReleaseSpinLock(Device^.PipeLock, PreviousLevel);
  if not Done then
    Exit(ErrorBusy);
  Waited := 0;
  repeat
    PreviousLevel := AcquireSpinLock(Device^.PipeLock);
    if NeedHardwareIndex(Pipe^.Source) then
    begin
      Index := ReadEngine(Device, DiagCopyEngine, CopyEngineCurrentSourceReadIndex);
      if Index <> $FFFFFFFF then
        Pipe^.Source.HardwareIndex := Index and Pipe^.Source.Mask;
    end;
    Done := CompleteCopyEngineSource(Pipe^.Source, Context);
    ReleaseSpinLock(Device^.PipeLock, PreviousLevel);
    if Done then
      Break;
    StallMicroseconds(DiagAccessWaitMicroseconds);
    Inc(Waited, DiagAccessWaitMicroseconds);
    if Waited > DiagAccessTimeoutMicroseconds then
      Exit(ErrorBusy);
  until False;
  Waited := 0;
  repeat
    PreviousLevel := AcquireSpinLock(Device^.PipeLock);
    Done := CompleteCopyEngineDestination(Pipe^.Destination, Context, Bytes);
    ReleaseSpinLock(Device^.PipeLock, PreviousLevel);
    if Done then
      Break;
    StallMicroseconds(DiagAccessWaitMicroseconds);
    Inc(Waited, DiagAccessWaitMicroseconds);
    if Waited > DiagAccessTimeoutMicroseconds then
      Exit(ErrorBusy);
  until False;
  if (Bytes <> Length) or (PtrUInt(Context) <> (PtrUInt(Destination) or 1)) then
    Exit(ErrorIo);
  Result := 0;
end;

function DiagRead(Device: PAtherosDevice; Address: LongWord; Data: PByte; Length: LongWord): Integer;
var
  Chunk: LongWord;
begin
  Result := 0;
  AcquireMutex(Device^.DiagMutex);
  Address := TargetToEngineAddress(Device, Address);
  while Length > 0 do
  begin
    Chunk := Length;
    if Chunk > DiagTransferLimit then
      Chunk := DiagTransferLimit;
    Result := DiagTransfer(Device, Address, LongWord(Device^.DiagMemory.DeviceAddress), Chunk);
    if Result <> 0 then
      Break;
    Move(Device^.DiagMemory.Address^, Data^, Chunk);
    Inc(Address, Chunk);
    Inc(Data, Chunk);
    Dec(Length, Chunk);
  end;
  ReleaseMutex(Device^.DiagMutex);
end;

function DiagWrite(Device: PAtherosDevice; Address: LongWord; Data: PByte; Length: LongWord): Integer;
var
  Chunk: LongWord;
begin
  Result := 0;
  AcquireMutex(Device^.DiagMutex);
  Address := TargetToEngineAddress(Device, Address);
  while Length > 0 do
  begin
    Chunk := Length;
    if Chunk > DiagTransferLimit then
      Chunk := DiagTransferLimit;
    Move(Data^, Device^.DiagMemory.Address^, Chunk);
    Result := DiagTransfer(Device, LongWord(Device^.DiagMemory.DeviceAddress), Address, Chunk);
    if Result <> 0 then
      Break;
    Inc(Address, Chunk);
    Inc(Data, Chunk);
    Dec(Length, Chunk);
  end;
  ReleaseMutex(Device^.DiagMutex);
end;

function DiagRead32(Device: PAtherosDevice; Address: LongWord; out Value: LongWord): Integer;
var
  Bytes: array[0..3] of Byte;
begin
  Result := DiagRead(Device, Address, @Bytes[0], 4);
  Value := LongWord(Bytes[0]) or (LongWord(Bytes[1]) shl 8) or (LongWord(Bytes[2]) shl 16) or
    (LongWord(Bytes[3]) shl 24);
end;

function DiagWrite32(Device: PAtherosDevice; Address, Value: LongWord): Integer;
var
  Bytes: array[0..3] of Byte;
begin
  Bytes[0] := Value and $FF;
  Bytes[1] := (Value shr 8) and $FF;
  Bytes[2] := (Value shr 16) and $FF;
  Bytes[3] := Value shr 24;
  Result := DiagWrite(Device, Address, @Bytes[0], 4);
end;

{ --- BMI ------------------------------------------------------------------------- }

procedure WriteYesNo(Value: Boolean);
begin
  if Value then
    DebugWrite('yes')
  else
    DebugWrite('no');
end;

{ A timed-out exchange (ath10k_pci_bmi_wait's -ETIMEDOUT; Linux says
  nothing more): which half did not finish, the two engines' indices as
  the hardware and the host have them, the length the answer's
  descriptor holds, the firmware indicator and the wake state. The
  registers are read first, the line written after. }
procedure ReportBmiTimeout(Device: PAtherosDevice; Transmit, Receive: PAtherosPipe; Command: LongWord;
  SendDone, ReceiveDone, WantResponse: Boolean);
var
  SourceRead, SourceWrite, DestinationRead, DestinationWrite, Indicator, RtcState: LongWord;
  AnswerBytes: Word;
  Descriptor: PByte;
begin
  SourceRead := ReadEngine(Device, BmiCopyEngineToTarget, CopyEngineCurrentSourceReadIndex);
  SourceWrite := ReadEngine(Device, BmiCopyEngineToTarget, CopyEngineSourceWriteIndex);
  DestinationRead := ReadEngine(Device, BmiCopyEngineToHost, CopyEngineCurrentDestinationReadIndex);
  DestinationWrite := ReadEngine(Device, BmiCopyEngineToHost, CopyEngineDestinationWriteIndex);
  Indicator := ReadRegister(Device, FirmwareIndicatorAddress);
  RtcState := ReadLocal(Device, RtcStateAddress) and RtcStateMask;
  Descriptor := Receive^.Destination.Descriptors + Receive^.Destination.SoftwareIndex * CopyEngineDescriptorBytes;
  AnswerBytes := Word(Descriptor[4]) or (Word(Descriptor[5]) shl 8);
  SayDevice(Device, 'bmi command ');
  DebugWriteDecimal(Command);
  DebugWrite(' timed out: sent ');
  WriteYesNo(SendDone);
  DebugWrite(', answer ');
  if WantResponse then
    WriteYesNo(ReceiveDone)
  else
    DebugWrite('none wanted');
  DebugWrite('; ce0 read ');
  DebugWriteDecimal(SourceRead);
  DebugWrite(' write ');
  DebugWriteDecimal(SourceWrite);
  DebugWrite(' (host ');
  DebugWriteDecimal(Transmit^.Source.SoftwareIndex);
  DebugWrite('/');
  DebugWriteDecimal(Transmit^.Source.WriteIndex);
  DebugWrite('), ce1 read ');
  DebugWriteDecimal(DestinationRead);
  DebugWrite(' write ');
  DebugWriteDecimal(DestinationWrite);
  DebugWrite(' (host ');
  DebugWriteDecimal(Receive^.Destination.SoftwareIndex);
  DebugWrite('/');
  DebugWriteDecimal(Receive^.Destination.WriteIndex);
  DebugWrite(', ');
  DebugWriteDecimal(AnswerBytes);
  DebugWrite(' bytes), firmware indicator 0x');
  DebugWriteHex(Indicator, 8);
  DebugWrite(', rtc state ');
  DebugWriteDecimal(RtcState);
  SayEnd;
end;

function ExchangeBmi(Device: PAtherosDevice; Request: PByte; RequestLength: LongWord; Response: PByte;
  var ResponseLength: LongWord): Integer;
var
  Transmit, Receive: PAtherosPipe;
  Item: TPipeItem;
  Context: Pointer;
  Bytes: LongWord;
  Deadline: QWord;
  SendDone, ReceiveDone, WantResponse, Posted: Boolean;
  PreviousLevel: TPriorityLevel;
  Index: LongWord;
begin
  if (Response <> nil) and (ResponseLength = 0) then
    Exit(ErrorInvalid);
  if (RequestLength > Device^.BmiRequest.SizeInBytes) or (ResponseLength > Device^.BmiResponse.SizeInBytes) then
    Exit(ErrorInvalid);
  Transmit := @Device^.Pipes[BmiCopyEngineToTarget];
  Receive := @Device^.Pipes[BmiCopyEngineToHost];
  Move(Request^, Device^.BmiRequest.Address^, RequestLength);
  WantResponse := Response <> nil;
  Bytes := 0;
  PreviousLevel := AcquireSpinLock(Device^.PipeLock);
  Posted := False;
  if WantResponse then
  begin
    FillChar(Device^.BmiResponse.Address^, ResponseLength, 0);
    Posted := PostCopyEngineDestination(Receive^.Destination, @Device^.BmiResponse,
      LongWord(Device^.BmiResponse.DeviceAddress));
    if Posted then
      WriteEngine(Device, BmiCopyEngineToHost, CopyEngineDestinationWriteIndex, Receive^.Destination.WriteIndex);
  end;
  Item.Context := @Device^.BmiRequest;
  Item.Address := LongWord(Device^.BmiRequest.DeviceAddress);
  Item.Length := RequestLength;
  { transfer id -1 }
  Item.TransferId := $FFFFFFFF;
  SendDone := SendItemLocked(Device, Transmit, Item, 0);
  ReleaseSpinLock(Device^.PipeLock, PreviousLevel);
  Result := ErrorIo;
  if SendDone then
  begin
    { ath10k_pci_bmi_wait: BMI_COMMUNICATION_TIMEOUT_HZ. }
    SendDone := False;
    ReceiveDone := False;
    Deadline := UptimeMilliseconds + BmiTimeoutMilliseconds;
    Result := ErrorTimedOut;
    while UptimeMilliseconds <= Deadline do
    begin
      PreviousLevel := AcquireSpinLock(Device^.PipeLock);
      if not SendDone then
      begin
        if NeedHardwareIndex(Transmit^.Source) then
        begin
          Index := ReadEngine(Device, BmiCopyEngineToTarget, CopyEngineCurrentSourceReadIndex);
          if Index <> $FFFFFFFF then
            Transmit^.Source.HardwareIndex := Index and Transmit^.Source.Mask;
        end;
        if CompleteCopyEngineSource(Transmit^.Source, Context) then
          SendDone := True;
      end;
      if WantResponse and not ReceiveDone and CompleteCopyEngineDestination(Receive^.Destination, Context, Bytes) then
        ReceiveDone := True;
      ReleaseSpinLock(Device^.PipeLock, PreviousLevel);
      if SendDone and (ReceiveDone = WantResponse) then
      begin
        Result := 0;
        Break;
      end;
      YieldExecution;
    end;
    if Result = ErrorTimedOut then
      ReportBmiTimeout(Device, Transmit, Receive, LongWord(Request[0]) or (LongWord(Request[1]) shl 8), SendDone,
        ReceiveDone, WantResponse);
  end;
  PreviousLevel := AcquireSpinLock(Device^.PipeLock);
  { ath10k_ce_cancel_send_next and ath10k_ce_revoke_recv_next. }
  if (Result <> 0) and (Transmit^.Source.WriteIndex <> Transmit^.Source.SoftwareIndex) then
  begin
    Transmit^.Source.Contexts[Transmit^.Source.SoftwareIndex] := nil;
    Transmit^.Source.SoftwareIndex := (Transmit^.Source.SoftwareIndex + 1) and Transmit^.Source.Mask;
  end;
  if Posted and (Receive^.Destination.WriteIndex <> Receive^.Destination.SoftwareIndex) then
  begin
    Receive^.Destination.Contexts[Receive^.Destination.SoftwareIndex] := nil;
    PByte(Receive^.Destination.Descriptors + Receive^.Destination.SoftwareIndex * CopyEngineDescriptorBytes + 4)^ := 0;
    Receive^.Destination.SoftwareIndex := (Receive^.Destination.SoftwareIndex + 1) and Receive^.Destination.Mask;
  end;
  ReleaseSpinLock(Device^.PipeLock, PreviousLevel);
  if (Result = 0) and WantResponse then
  begin
    if Bytes > ResponseLength then
      Bytes := ResponseLength;
    Move(Device^.BmiResponse.Address^, Response^, ResponseLength);
    ResponseLength := Bytes;
  end;
end;

end.
