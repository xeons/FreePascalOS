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
  The Memory Stick host of Realtek's USB card readers (Linux's
  drivers/memstick/host/rtsx_usb_ms.c) as a Memory Stick host
  (Drivers.Memstick.Host):

  - SetParameter (rtsx_usb_ms_set_param): power on (card select, share
    mode, the MS clock, the package's pull controls, partial power,
    0.8-1 ms, full power, the output; then 10-12 ms) and off; the serial
    interface (19 MHz, SSC depth 512K, MS_CFG one bit) or 4-bit parallel
    (39 MHz, 1M, MS_CFG four bits, odd push time, no INT check), the
    clock switched with double_clk.
  - Request (rtsx_usb_ms_issue_cmd): refused while a card of another kind
    is in; a short TPC through the ping-pong buffer (ms_read_bytes,
    ms_write_bytes: 5 s), a long one by DMA on the bulk pipe
    (ms_transfer_data: 10 s for the data, 15 s for the end status;
    MS_TM_AUTO_READ/WRITE with the sector count for Memory Stick PRO,
    MS_TM_NORMAL_READ/WRITE otherwise); the card's INT register from
    MS_TRANS_CFG in parallel mode, by GET_INT in serial mode.
  - PollMsCardChange (rtsx_usb_ms_poll_card, while powered): CARD_INT_PEND
    read and cleared; its MS bit means the card changed.

  The Memory Stick core (Drivers.Memstick.Core) and Memory Stick PRO's
  disk (Drivers.Memstick.ProBlock) use it. Linux's rtsx_usb_ms ORs the
  INT bits into the request's int_reg, which the core never clears, and
  after a long transfer ORs in an uninitialised value: here each request
  starts with its INT register clear and a long transfer reports none
  (the card's INT is then read by GET_INT).
}
unit Drivers.RtsxUsb.MsHost;

{$mode objfpc}
{$pointermath on}

interface

uses
  Drivers.Memstick.Host,
  Drivers.RtsxUsb.Chip;

type
  PRtsxMsHost = ^TRtsxMsHost;
  TRtsxMsHost = record
    Chip: PRtsxUsbChip;
    Memstick: TMemstickHost;
    SscDepth: Byte;
    ClockHertz: LongWord;
    PowerMode: Integer;
    InterfaceMode: Integer;
    { The driver stops (eject): nothing more is started. }
    Eject: Boolean;
  end;

{ rtsx_usb_ms_drv_probe's part: the operations and capabilities. }
procedure SetUpRtsxMsHost(Host: PRtsxMsHost);
{ rtsx_usb_ms_poll_card's look (the chip's lock taken here): True if
  the Memory Stick slot changed. Only while the stick is powered. }
function PollMsCardChange(Host: PRtsxMsHost): Boolean;

implementation

uses
  Kernel.Mutex,
  Kernel.Scheduler,
  Drivers.Memstick.Protocol,
  Drivers.RtsxUsb.Registers,
  Drivers.RtsxUsb.Commands;

const
  SerialClockHertz = 19000000;
  ParallelClockHertz = 39000000;
  PowerOnDelayMilliseconds = 10;

{ ms_clear_error. }
procedure ClearMsError(Host: PRtsxMsHost);
begin
  Ep0WriteChipRegister(Host^.Chip, RegisterCardStop, MsStop or MsClearError, MsStop or MsClearError);
  ClearDmaError(Host^.Chip);
  ClearStateMachineError(Host^.Chip);
end;

procedure PullControl(Chip: PRtsxUsbChip; Enable: Boolean);
var
  Table: TPullControlTable;
  Index: Integer;
begin
  Table := MsPullControl(Chip^.Package, Enable);
  BeginCommands(Chip);
  for Index := 0 to High(Table) do
    AddChipCommand(Chip, CommandWrite, Word(RegisterCardPullControl1 + Index), $FF, Table[Index]);
end;

{ ms_power_on. }
function MsPowerOn(Host: PRtsxMsHost): Boolean;
var
  Chip: PRtsxUsbChip;
begin
  Chip := Host^.Chip;
  BeginCommands(Chip);
  AddChipCommand(Chip, CommandWrite, RegisterCardSelect, $07, MsModuleSelect);
  AddChipCommand(Chip, CommandWrite, RegisterCardShareMode, CardShareMask, CardShareMs);
  AddChipCommand(Chip, CommandWrite, RegisterCardClockEnable, MsClockEnable, MsClockEnable);
  if not SendCommands(Chip, ModeCommands, 100) then
    Exit(False);
  PullControl(Chip, True);
  if not SendCommands(Chip, ModeCommands, 100) then
    Exit(False);
  if not WriteChipRegister(Chip, RegisterCardPowerControl, PowerMask, PartialPowerOn) then
    Exit(False);
  SleepMilliseconds(1);
  BeginCommands(Chip);
  AddChipCommand(Chip, CommandWrite, RegisterCardPowerControl, PowerMask, PowerOn);
  AddChipCommand(Chip, CommandWrite, RegisterCardOutputEnable, MsOutputEnable, MsOutputEnable);
  Result := SendCommands(Chip, ModeCommands, 100);
end;

{ ms_power_off. }
function MsPowerOff(Host: PRtsxMsHost): Boolean;
var
  Chip: PRtsxUsbChip;
begin
  Chip := Host^.Chip;
  BeginCommands(Chip);
  AddChipCommand(Chip, CommandWrite, RegisterCardClockEnable, MsClockEnable, 0);
  AddChipCommand(Chip, CommandWrite, RegisterCardOutputEnable, MsOutputEnable, 0);
  AddChipCommand(Chip, CommandWrite, RegisterCardPowerControl, PowerMask, PowerOff);
  AddChipCommand(Chip, CommandWrite, RegisterCardPowerControl, PowerMask or Ldo3318PowerMask, PowerOff or LdoSuspend);
  if not SendCommands(Chip, ModeCommands, 100) then
    Exit(False);
  PullControl(Chip, False);
  Result := SendCommands(Chip, ModeCommands, 100);
end;

{ ms_transfer_data: Length bytes (whole sectors) by DMA. }
function MsTransferData(Host: PRtsxMsHost; IsRead: Boolean; Tpc, Config: Byte; Buffer: PByte;
  Length: LongWord): Integer;
var
  Chip: PRtsxUsbChip;
  SectorCount: Word;
  TransferMode: Byte;
  DmaDirection: Byte;
  Flag: Byte;
  IsPro: Boolean;
begin
  Chip := Host^.Chip;
  SectorCount := Word(Length div 512);
  IsPro := Host^.Memstick.CardType = MemstickTypePro;
  if IsRead then
  begin
    Flag := ModeCommandsDataInResponse;
    DmaDirection := DmaDirectionFromCard;
    if IsPro then
      TransferMode := MsTmAutoRead
    else
      TransferMode := MsTmNormalRead;
  end
  else
  begin
    Flag := ModeCommandsDataOutResponse;
    DmaDirection := DmaDirectionToCard;
    if IsPro then
      TransferMode := MsTmAutoWrite
    else
      TransferMode := MsTmNormalWrite;
  end;
  BeginCommands(Chip);
  AddChipCommand(Chip, CommandWrite, RegisterMsTpc, $FF, Tpc);
  if IsPro then
  begin
    AddChipCommand(Chip, CommandWrite, RegisterMsSectorCountHigh, $FF, Byte(SectorCount shr 8));
    AddChipCommand(Chip, CommandWrite, RegisterMsSectorCountLow, $FF, Byte(SectorCount));
  end;
  AddChipCommand(Chip, CommandWrite, RegisterMsTransferConfig, $FF, Config);
  AddChipCommand(Chip, CommandWrite, RegisterMcDmaTc3, $FF, Byte(Length shr 24));
  AddChipCommand(Chip, CommandWrite, RegisterMcDmaTc2, $FF, Byte(Length shr 16));
  AddChipCommand(Chip, CommandWrite, RegisterMcDmaTc1, $FF, Byte(Length shr 8));
  AddChipCommand(Chip, CommandWrite, RegisterMcDmaTc0, $FF, Byte(Length));
  AddChipCommand(Chip, CommandWrite, RegisterMcDmaControl, $03 or DmaPackSizeMask, DmaDirection or DmaEnable or Dma512);
  AddChipCommand(Chip, CommandWrite, RegisterCardDataSource, $01, SourceRingBuffer);
  AddChipCommand(Chip, CommandWrite, RegisterMsTransfer, $FF, MsTransferStart or TransferMode);
  AddChipCommand(Chip, CommandCheck, RegisterMsTransfer, MsTransferEnd, MsTransferEnd);
  if not SendCommands(Chip, Flag or StageMsStatus, 100) then
    Exit(MemstickErrorIo);
  if TransferChipData(Chip, IsRead, Buffer, Length, 10000) and GetResponse(Chip, 3, 15000) then
  begin
    if ((Chip^.Response[0] and MsTransferError) = 0) and
       ((Chip^.Response[1] and (MsCrc16Error or MsReadyTimeout)) = 0) then
      Exit(MemstickErrorNone);
  end;
  ClearMsError(Host);
  Result := MemstickErrorIo;
end;

{ The error of a short TPC that failed (ms_write_bytes, ms_read_bytes):
  MS_TRANS_CFG read by endpoint 0. }
function ShortTpcError(Host: PRtsxMsHost; Tpc: Byte; out Value: Byte): Integer;
begin
  Ep0ReadChipRegister(Host^.Chip, RegisterMsTransferConfig, Value);
  ClearMsError(Host);
  if (Tpc and $08) = 0 then
  begin
    if (Value and MsCrc16Error) <> 0 then
      Exit(MemstickErrorIo);
  end
  else if (Value and $80) = 0 then
    if (Value and (MsInterruptError or MsInterruptCommandNak)) <> 0 then
      Exit(MemstickErrorIo);
  Result := MemstickErrorTimedOut;
end;

{ ms_write_bytes. }
function MsWriteBytes(Host: PRtsxMsHost; Tpc, Config, Count: Byte; Data: PByte; InterruptRegister: PByte): Integer;
var
  Chip: PRtsxUsbChip;
  Index: Integer;
  Value: Byte;
begin
  Chip := Host^.Chip;
  BeginCommands(Chip);
  for Index := 0 to Integer(Count) - 1 do
    AddChipCommand(Chip, CommandWrite, Word(PingPongBuffer2 + Index), $FF, Data[Index]);
  if (Count mod 2) <> 0 then
    AddChipCommand(Chip, CommandWrite, Word(PingPongBuffer2 + Count), $FF, $FF);
  AddChipCommand(Chip, CommandWrite, RegisterMsTpc, $FF, Tpc);
  AddChipCommand(Chip, CommandWrite, RegisterMsByteCount, $FF, Count);
  AddChipCommand(Chip, CommandWrite, RegisterMsTransferConfig, $FF, Config);
  AddChipCommand(Chip, CommandWrite, RegisterCardDataSource, $01, SourcePingPongBuffer);
  AddChipCommand(Chip, CommandWrite, RegisterMsTransfer, $FF, MsTransferStart or MsTmWriteBytes);
  AddChipCommand(Chip, CommandCheck, RegisterMsTransfer, MsTransferEnd, MsTransferEnd);
  AddChipCommand(Chip, CommandRead, RegisterMsTransferConfig, 0, 0);
  if not SendCommands(Chip, ModeCommandsResponse, 100) then
    Exit(MemstickErrorIo);
  if not GetResponse(Chip, 2, 5000) or ((Chip^.Response[0] and MsTransferError) <> 0) then
  begin
    Result := ShortTpcError(Host, Tpc, Value);
    if InterruptRegister <> nil then
      InterruptRegister^ := Value and $0F;
    Exit;
  end;
  if InterruptRegister <> nil then
    InterruptRegister^ := Chip^.Response[1] and $0F;
  Result := MemstickErrorNone;
end;

{ ms_read_bytes. }
function MsReadBytes(Host: PRtsxMsHost; Tpc, Config, Count: Byte; Data: PByte; InterruptRegister: PByte): Integer;
var
  Chip: PRtsxUsbChip;
  Index: Integer;
  Value: Byte;
begin
  Chip := Host^.Chip;
  BeginCommands(Chip);
  AddChipCommand(Chip, CommandWrite, RegisterMsTpc, $FF, Tpc);
  AddChipCommand(Chip, CommandWrite, RegisterMsByteCount, $FF, Count);
  AddChipCommand(Chip, CommandWrite, RegisterMsTransferConfig, $FF, Config);
  AddChipCommand(Chip, CommandWrite, RegisterCardDataSource, $01, SourcePingPongBuffer);
  AddChipCommand(Chip, CommandWrite, RegisterMsTransfer, $FF, MsTransferStart or MsTmReadBytes);
  AddChipCommand(Chip, CommandCheck, RegisterMsTransfer, MsTransferEnd, MsTransferEnd);
  for Index := 0 to Integer(Count) - 2 do
    AddChipCommand(Chip, CommandRead, Word(PingPongBuffer2 + Index), 0, 0);
  if (Count mod 2) <> 0 then
    AddChipCommand(Chip, CommandRead, Word(PingPongBuffer2 + Count), 0, 0)
  else
    AddChipCommand(Chip, CommandRead, Word(PingPongBuffer2 + Count - 1), 0, 0);
  AddChipCommand(Chip, CommandRead, RegisterMsTransferConfig, 0, 0);
  if not SendCommands(Chip, ModeCommandsResponse, 100) then
    Exit(MemstickErrorIo);
  if not GetResponse(Chip, LongWord(Count) + 2, 5000) or ((Chip^.Response[0] and MsTransferError) <> 0) then
  begin
    Result := ShortTpcError(Host, Tpc, Value);
    if (InterruptRegister <> nil) and (Host^.InterfaceMode <> MemstickSerial) then
      InterruptRegister^ := Value and $0F;
    Exit;
  end;
  for Index := 0 to Integer(Count) - 1 do
    Data[Index] := Chip^.Response[1 + Index];
  if (InterruptRegister <> nil) and (Host^.InterfaceMode <> MemstickSerial) then
    InterruptRegister^ := Chip^.Response[1 + Count] and $0F;
  Result := MemstickErrorNone;
end;

{ rtsx_usb_ms_issue_cmd. }
function IssueCommand(Host: PRtsxMsHost; var Request: TMemstickRequest): Integer;
var
  Config: Byte;
  InterruptRegister: Byte;
begin
  Config := 0;
  InterruptRegister := 0;
  if Request.NeedCardInterrupt and (Host^.InterfaceMode <> MemstickSerial) then
    Config := MsWaitInterrupt;
  if Request.LongData then
    Result := MsTransferData(Host, Request.IsRead, Request.Tpc, Config, Request.Buffer, Request.Length)
  else if Request.IsRead then
    Result := MsReadBytes(Host, Request.Tpc, Config, Request.DataLength, @Request.Data[0], @InterruptRegister)
  else
    Result := MsWriteBytes(Host, Request.Tpc, Config, Request.DataLength, @Request.Data[0], @InterruptRegister);
  if Result < 0 then
    Exit;
  if not Request.NeedCardInterrupt then
    Exit;
  if Host^.InterfaceMode = MemstickSerial then
    Result := MsReadBytes(Host, MsTpcGetInterrupt, MsNoWaitInterrupt, 1, @Request.InterruptRegister, nil)
  else
  begin
    if (InterruptRegister and MsInterruptCommandNak) <> 0 then
      Request.InterruptRegister := Request.InterruptRegister or MemstickInterruptCommandNak;
    if (InterruptRegister and MsInterruptBufferRequest) <> 0 then
      Request.InterruptRegister := Request.InterruptRegister or MemstickInterruptBufferRequest;
    if (InterruptRegister and MsInterruptError) <> 0 then
      Request.InterruptRegister := Request.InterruptRegister or MemstickInterruptError;
    if (InterruptRegister and MsInterruptCommandEnd) <> 0 then
      Request.InterruptRegister := Request.InterruptRegister or MemstickInterruptCommandEnd;
  end;
end;

{ rtsx_usb_ms_handle_req's part for one request. }
procedure RtsxMsRequest(Context: Pointer; var Request: TMemstickRequest);
var
  Host: PRtsxMsHost;
begin
  Host := PRtsxMsHost(Context);
  if Host^.Eject then
  begin
    Request.Error := MemstickErrorNoMedium;
    Exit;
  end;
  AcquireMutex(Host^.Chip^.Lock);
  if not CardIsExclusive(Host^.Chip, RtsxMsCard) then
    Request.Error := MemstickErrorIo
  else
    Request.Error := IssueCommand(Host, Request);
  ReleaseMutex(Host^.Chip^.Lock);
end;

{ The interface: MS_CFG and the clock. }
function SetInterface(Host: PRtsxMsHost; Value: Integer): Integer;
var
  Chip: PRtsxUsbChip;
  ClockHertz: LongWord;
  SscDepth: Byte;
  Config: Byte;
begin
  Chip := Host^.Chip;
  if Value = MemstickSerial then
  begin
    ClockHertz := SerialClockHertz;
    SscDepth := SscDepth512K;
    Config := MsBusWidth1 or PushTimeDefault;
  end
  else if Value = MemstickParallel4 then
  begin
    ClockHertz := ParallelClockHertz;
    SscDepth := SscDepth1M;
    Config := MsBusWidth4 or PushTimeOdd or MsNoCheckInterrupt;
  end
  else
    Exit(MemstickErrorInvalid);
  if not WriteChipRegister(Chip, RegisterMsCfg, $5A, Config) then
    Exit(MemstickErrorIo);
  if not SwitchChipClock(Chip, ClockHertz, SscDepth, False, True, False) then
    Exit(MemstickErrorIo);
  Host^.SscDepth := SscDepth;
  Host^.ClockHertz := ClockHertz;
  Host^.InterfaceMode := Value;
  Result := MemstickErrorNone;
end;

function RtsxMsSetParameter(Context: Pointer; Parameter, Value: Integer): Integer;
var
  Host: PRtsxMsHost;
  Chip: PRtsxUsbChip;
begin
  Host := PRtsxMsHost(Context);
  Chip := Host^.Chip;
  AcquireMutex(Chip^.Lock);
  if not CardIsExclusive(Chip, RtsxMsCard) then
    Result := MemstickErrorIo
  else if Parameter = MemstickParameterPower then
  begin
    Result := MemstickErrorNone;
    if Value <> Host^.PowerMode then
    begin
      if Value = MemstickPowerOn then
      begin
        if not MsPowerOn(Host) then
          Result := MemstickErrorIo;
      end
      else if Value = MemstickPowerOff then
      begin
        if not MsPowerOff(Host) then
          Result := MemstickErrorIo;
      end
      else
        Result := MemstickErrorInvalid;
      if Result = MemstickErrorNone then
        Host^.PowerMode := Value;
    end;
  end
  else if Parameter = MemstickParameterInterface then
    Result := SetInterface(Host, Value)
  else
    Result := MemstickErrorInvalid;
  ReleaseMutex(Chip^.Lock);
  { The power-on delay (usleep_range(10000, 12000)). }
  if (Parameter = MemstickParameterPower) and (Value = MemstickPowerOn) then
    SleepMilliseconds(PowerOnDelayMilliseconds);
end;

function PollMsCardChange(Host: PRtsxMsHost): Boolean;
var
  Chip: PRtsxUsbChip;
  Value: Byte;
begin
  Result := False;
  if Host^.Eject or (Host^.PowerMode <> MemstickPowerOn) then
    Exit;
  Chip := Host^.Chip;
  AcquireMutex(Chip^.Lock);
  if ReadChipRegister(Chip, RegisterCardInterruptPending, Value) then
  begin
    WriteChipRegister(Chip, RegisterCardInterruptPending, XdInterrupt or MsInterrupt or SdInterrupt,
      XdInterrupt or MsInterrupt or SdInterrupt);
    Result := (Value and MsInterrupt) <> 0;
  end;
  ReleaseMutex(Chip^.Lock);
end;

procedure SetUpRtsxMsHost(Host: PRtsxMsHost);
begin
  InitializeMemstickHost(@Host^.Memstick);
  Host^.PowerMode := MemstickPowerOff;
  Host^.Memstick.Operations.Request := @RtsxMsRequest;
  Host^.Memstick.Operations.SetParameter := @RtsxMsSetParameter;
  Host^.Memstick.Context := Host;
  Host^.Memstick.Capabilities := MemstickCapParallel4;
end;

end.
