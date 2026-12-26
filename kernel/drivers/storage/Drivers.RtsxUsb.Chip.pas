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
  Realtek's USB card reader chip (Linux's drivers/misc/cardreader/
  rtsx_usb.c, the rtsx_ucr): the transport its SD and Memory Stick hosts
  share, and the chip's start.

  A batch of register commands goes on bulk OUT (endpoint 01) as the
  command buffer (Drivers.RtsxUsb.Commands); a response (each read or
  check command's byte, in order), and data of the MODE_CDIR stage, come
  on bulk IN (82). Single registers also go by vendor request on
  endpoint 0 (the error clearing, the LED). The interrupt endpoint (83)
  is not used: Linux polls the card status (CARD_EXIST and OCPSTAT, a
  batch on the bulk pipe: polling_pipe=1; with the kernel option
  "rtsx_usb.polling_pipe=0" the vendor request RTSX_USB_REQ_POLL on
  endpoint 0, 2 bytes, 100 ms).

  A transfer is given at least 600 ms (rtsx_usb_transfer_data); a batch
  that fails has the chip's state machine errors cleared (SFSM_ED).

  The start (rtsx_usb_init_chip): the state machine errors cleared, the
  SSC powered (FPDCTL), CLK_DIV's change bit cleared, the IC version
  (HW_VERSION), the package (CARD_SHARE_MODE's LQFP select: LQFP48,
  else QFN24), an RTS5179 (CFG_MODE_1), then rtsx_usb_reset_chip: for
  LQFP48 the 3.3 V LDO suspended and forced, pulls on CARD_PULL_CTL1/5/
  6; NYET, the card detect deglitch (8, xD's off), the SD 3.0 drive
  type D, SD 2.0 drive 0, LDO_POWER_CFG's top bits clear, CARD_PULL_CTL5
  for an RTS5179, DMA1's async signal, the pending card interrupts
  cleared; the over-current protection (OCPCTL detect, OCPPARA1 50h,
  OCPPARA2 3); a crystal-free chip has PHY register C2h set to 7Ch.

  Callers hold Lock (ucr->dev_mutex) around everything here but the
  start. Passive level.
}
unit Drivers.RtsxUsb.Chip;

{$mode objfpc}
{$pointermath on}

interface

uses
  Kernel.Mutex,
  Drivers.UsbCore,
  Drivers.RtsxUsb.Registers,
  Drivers.RtsxUsb.Commands;

const
  { rtsx_usb_card_exclusive_check's cards (RTSX_USB_SD_CARD, _MS_CARD). }
  RtsxSdCard = 0;
  RtsxMsCard = 1;

type
  PRtsxUsbChip = ^TRtsxUsbChip;
  TRtsxUsbChip = record
    Usb: PUsbDevice;
    VendorId: Word;
    ProductId: Word;
    BulkIn: Byte;
    BulkOut: Byte;
    { PackageQfn24 or PackageLqfp48. }
    Package: Integer;
    IcVersion: Byte;
    IsRts5179: Boolean;
    { The SSC clock set, in MHz (cur_clk). }
    CurrentClock: LongWord;
    Commands: TRtsxCommandBuffer;
    Response: array[0..IoBufferSize - 1] of Byte;
    { The last card status read (card_status_cache). }
    CardStatus: Word;
    CardStatusValid: Boolean;
    { The device was unplugged or the driver stopped: nothing is sent. }
    IsGone: Boolean;
    { The last bulk transfer timed out (usb_bulk_msg's -ETIMEDOUT). }
    LastTimedOut: Boolean;
    { polling_pipe=0: the card status by endpoint 0. }
    PollByControl: Boolean;
    Lock: TMutex;
  end;

{ The command buffer begins afresh (rtsx_usb_init_cmd). }
procedure BeginCommands(Chip: PRtsxUsbChip);
procedure AddChipCommand(Chip: PRtsxUsbChip; Kind: Byte; Address: Word; Mask, Value: Byte);
{ rtsx_usb_send_cmd. }
function SendCommands(Chip: PRtsxUsbChip; StageFlag: Byte; TimeoutMilliseconds: LongWord): Boolean;
{ rtsx_usb_get_rsp: Length bytes (read as a multiple of four) into
  Chip^.Response. }
function GetResponse(Chip: PRtsxUsbChip; Length: LongWord; TimeoutMilliseconds: LongWord): Boolean;
{ rtsx_usb_transfer_data without a scatter list: Length bytes on the bulk
  endpoint (IN for a read), in pieces the controller takes. }
function TransferChipData(Chip: PRtsxUsbChip; IsRead: Boolean; Buffer: PByte; Length: LongWord;
  TimeoutMilliseconds: LongWord): Boolean;

function WriteChipRegister(Chip: PRtsxUsbChip; Address: Word; Mask, Value: Byte): Boolean;
function ReadChipRegister(Chip: PRtsxUsbChip; Address: Word; out Value: Byte): Boolean;
function Ep0WriteChipRegister(Chip: PRtsxUsbChip; Address: Word; Mask, Value: Byte): Boolean;
function Ep0ReadChipRegister(Chip: PRtsxUsbChip; Address: Word; out Value: Byte): Boolean;
{ rtsx_usb_read_ppbuf, rtsx_usb_write_ppbuf. }
function ReadPingPongBuffer(Chip: PRtsxUsbChip; Buffer: PByte; Length: Word): Boolean;
function WritePingPongBuffer(Chip: PRtsxUsbChip; Buffer: PByte; Length: Word): Boolean;

{ rtsx_usb_get_card_status: StatusSdCard..., OCP in bits 4-5. }
function GetCardStatus(Chip: PRtsxUsbChip; out Status: Word): Boolean;
{ rtsx_usb_switch_clock (CardHertz 0: nothing set, the clock forgotten). }
function SwitchChipClock(Chip: PRtsxUsbChip; CardHertz: LongWord; SscDepth: Byte;
  InitialMode, DoubleClock, VpClock: Boolean): Boolean;
{ rtsx_usb_card_exclusive_check: False if a card of another kind is in. }
function CardIsExclusive(Chip: PRtsxUsbChip; Card: Integer): Boolean;

{ rtsx_usb_clear_fsm_err, rtsx_usb_clear_dma_err. }
procedure ClearStateMachineError(Chip: PRtsxUsbChip);
procedure ClearDmaError(Chip: PRtsxUsbChip);
{ rtsx_usb_turn_on_led, rtsx_usb_turn_off_led. }
function TurnOnChipLed(Chip: PRtsxUsbChip): Boolean;
function TurnOffChipLed(Chip: PRtsxUsbChip): Boolean;

{ rtsx_usb_init_chip (at probe), rtsx_usb_reset_chip (after a reset
  resume). }
function InitializeChip(Chip: PRtsxUsbChip): Boolean;
function ResetChip(Chip: PRtsxUsbChip): Boolean;

implementation

uses
  Runtime.Memory,
  Kernel.Options,
  Kernel.Scheduler;

const
  { rtsx_usb_transfer_data's least timeout. }
  MinimumTransferMilliseconds = 600;
  VendorDeviceOut = $40;
  VendorDeviceIn = $C0;

procedure BeginCommands(Chip: PRtsxUsbChip);
begin
  InitializeCommands(Chip^.Commands);
end;

procedure AddChipCommand(Chip: PRtsxUsbChip; Kind: Byte; Address: Word; Mask, Value: Byte);
begin
  AddCommand(Chip^.Commands, Kind, Address, Mask, Value);
end;

function BulkTransfer(Chip: PRtsxUsbChip; IsRead: Boolean; Buffer: PByte; Length: LongWord;
  TimeoutMilliseconds: LongWord; out Transferred: LongWord): Boolean;
var
  Endpoint: Byte;
  Status: TUsbTransferStatus;
begin
  Transferred := 0;
  Chip^.LastTimedOut := False;
  if Chip^.IsGone or Chip^.Usb^.IsGone then
    Exit(False);
  if TimeoutMilliseconds < MinimumTransferMilliseconds then
    TimeoutMilliseconds := MinimumTransferMilliseconds;
  if IsRead then
    Endpoint := Chip^.BulkIn
  else
    Endpoint := Chip^.BulkOut;
  Status := UsbBulkTransfer(Chip^.Usb, Endpoint, Buffer, Length, Transferred, TimeoutMilliseconds);
  Chip^.LastTimedOut := Status = UsbTransferTimedOut;
  Result := Status = UsbTransferDone;
end;

function TransferChipData(Chip: PRtsxUsbChip; IsRead: Boolean; Buffer: PByte; Length: LongWord;
  TimeoutMilliseconds: LongWord): Boolean;
var
  Done: LongWord;
  Piece: LongWord;
  Moved: LongWord;
begin
  Done := 0;
  while Done < Length do
  begin
    Piece := Length - Done;
    if Piece > UsbMaximumTransfer then
      Piece := UsbMaximumTransfer;
    if not BulkTransfer(Chip, IsRead, Buffer + Done, Piece, TimeoutMilliseconds, Moved) or (Moved <> Piece) then
      Exit(False);
    Inc(Done, Piece);
  end;
  Result := True;
end;

function SendCommands(Chip: PRtsxUsbChip; StageFlag: Byte; TimeoutMilliseconds: LongWord): Boolean;
var
  Length: LongWord;
  Moved: LongWord;
begin
  Length := FinishCommands(Chip^.Commands, StageFlag);
  Result := BulkTransfer(Chip, False, @Chip^.Commands.Bytes[0], Length, TimeoutMilliseconds, Moved);
  if not Result then
    ClearStateMachineError(Chip);
end;

function GetResponse(Chip: PRtsxUsbChip; Length: LongWord; TimeoutMilliseconds: LongWord): Boolean;
var
  Moved: LongWord;
begin
  if Length = 0 then
    Exit(False);
  Result := BulkTransfer(Chip, True, @Chip^.Response[0], ResponseBytes(Length), TimeoutMilliseconds, Moved);
end;

function WriteChipRegister(Chip: PRtsxUsbChip; Address: Word; Mask, Value: Byte): Boolean;
begin
  BeginCommands(Chip);
  AddChipCommand(Chip, CommandWrite, Address, Mask, Value);
  Result := SendCommands(Chip, ModeCommands, 100);
end;

function ReadChipRegister(Chip: PRtsxUsbChip; Address: Word; out Value: Byte): Boolean;
begin
  Value := 0;
  BeginCommands(Chip);
  AddChipCommand(Chip, CommandRead, Address, 0, 0);
  Result := SendCommands(Chip, ModeCommandsResponse, 100) and GetResponse(Chip, 1, 100);
  if Result then
    Value := Chip^.Response[0];
end;

function Ep0WriteChipRegister(Chip: PRtsxUsbChip; Address: Word; Mask, Value: Byte): Boolean;
begin
  if Chip^.IsGone or Chip^.Usb^.IsGone then
    Exit(False);
  Result := UsbControlTransfer(Chip^.Usb, VendorDeviceOut, RequestRegisterOperation,
    Ep0RegisterValue(Address, Ep0WriteRegister), Ep0WriteIndex(Mask, Value), nil, 0);
end;

function Ep0ReadChipRegister(Chip: PRtsxUsbChip; Address: Word; out Value: Byte): Boolean;
var
  Data: Byte;
begin
  Value := 0;
  Data := 0;
  if Chip^.IsGone or Chip^.Usb^.IsGone then
    Exit(False);
  Result := UsbControlTransfer(Chip^.Usb, VendorDeviceIn, RequestRegisterOperation,
    Ep0RegisterValue(Address, Ep0ReadRegister), 0, @Data, 1);
  Value := Data;
end;

function WritePingPongBuffer(Chip: PRtsxUsbChip; Buffer: PByte; Length: Word): Boolean;
var
  Bytes: LongWord;
  Moved: LongWord;
begin
  Bytes := SequenceWriteBytes(Length);
  if (Buffer = nil) or (Bytes > IoBufferSize) then
    Exit(False);
  SetSequenceHeader(Chip^.Commands, PingPongBuffer2, Length, PacketSequenceWrite);
  CopyMemory(@Chip^.Commands.Bytes[OffsetSequenceData], Buffer, Length);
  Result := BulkTransfer(Chip, False, @Chip^.Commands.Bytes[0], Bytes, 100, Moved);
end;

function ReadPingPongBuffer(Chip: PRtsxUsbChip; Buffer: PByte; Length: Word): Boolean;
var
  Aligned: Word;
  Rest: Word;
  Index: Integer;
  Moved: LongWord;
begin
  if Buffer = nil then
    Exit(False);
  Aligned := Length and not Word(3);
  Rest := Length - Aligned;
  if Aligned <> 0 then
  begin
    { The header names the whole length, as rtsx_usb_seq_read_register's. }
    SetSequenceHeader(Chip^.Commands, PingPongBuffer2, Length, PacketSequenceRead);
    if not BulkTransfer(Chip, False, @Chip^.Commands.Bytes[0], 12, 100, Moved) or
       not BulkTransfer(Chip, True, Buffer, Aligned, 100, Moved) then
      Exit(False);
  end;
  for Index := 0 to Integer(Rest) - 1 do
    if not ReadChipRegister(Chip, Word(PingPongBuffer2 + Aligned + Index), Buffer[Aligned + Index]) then
      Exit(False);
  Result := True;
end;

function GetCardStatus(Chip: PRtsxUsbChip; out Status: Word): Boolean;
var
  Raw: array[0..1] of Byte;
begin
  Status := 0;
  if Chip^.PollByControl then
  begin
    Raw[0] := 0;
    Raw[1] := 0;
    if Chip^.IsGone or Chip^.Usb^.IsGone then
      Exit(False);
    Result := UsbControlTransfer(Chip^.Usb, VendorDeviceIn, RequestPoll, 0, 0, @Raw[0], 2);
    if not Result then
      Exit;
    Status := Word(Raw[0]) or (Word(Raw[1]) shl 8);
    Chip^.CardStatus := Status;
    Chip^.CardStatusValid := True;
    Exit;
  end;
  BeginCommands(Chip);
  AddChipCommand(Chip, CommandRead, RegisterCardExist, 0, 0);
  AddChipCommand(Chip, CommandRead, RegisterOcpStatus, 0, 0);
  Result := SendCommands(Chip, ModeCommandsResponse, 100) and GetResponse(Chip, 2, 100);
  if not Result then
    Exit;
  Status := DecodeCardStatus(Chip^.Response[0], Chip^.Response[1]);
  Chip^.CardStatus := Status;
  Chip^.CardStatusValid := True;
end;

{ rtsx_usb_write_phy_register. }
function WritePhyRegister(Chip: PRtsxUsbChip; Address, Value: Byte): Boolean;
begin
  BeginCommands(Chip);
  AddChipCommand(Chip, CommandWrite, RegisterHsVStatusIn, $FF, Value);
  AddChipCommand(Chip, CommandWrite, RegisterHsVControl, $FF, Address and $0F);
  AddChipCommand(Chip, CommandWrite, RegisterHsVLoadM, $FF, $00);
  AddChipCommand(Chip, CommandWrite, RegisterHsVLoadM, $FF, $00);
  AddChipCommand(Chip, CommandWrite, RegisterHsVLoadM, $FF, $01);
  AddChipCommand(Chip, CommandWrite, RegisterHsVControl, $FF, (Address shr 4) and $0F);
  AddChipCommand(Chip, CommandWrite, RegisterHsVLoadM, $FF, $00);
  AddChipCommand(Chip, CommandWrite, RegisterHsVLoadM, $FF, $00);
  AddChipCommand(Chip, CommandWrite, RegisterHsVLoadM, $FF, $01);
  Result := SendCommands(Chip, ModeCommands, 100);
end;

function SwitchChipClock(Chip: PRtsxUsbChip; CardHertz: LongWord; SscDepth: Byte;
  InitialMode, DoubleClock, VpClock: Boolean): Boolean;
var
  Settings: TSscClockSettings;
  Valid: Boolean;
begin
  if CardHertz = 0 then
  begin
    Chip^.CurrentClock := 0;
    Exit(True);
  end;
  Valid := ComputeSscClock(CardHertz, SscDepth, InitialMode, DoubleClock, Settings);
  if not WriteChipRegister(Chip, RegisterSdCfg1, SdClockDivideMask, Settings.SdClockDivider) then
    Exit(False);
  if Settings.InternalMegahertz = Chip^.CurrentClock then
    Exit(True);
  if not Valid then
    Exit(False);
  BeginCommands(Chip);
  AddChipCommand(Chip, CommandWrite, RegisterClockDivider, ClockChange, ClockChange);
  AddChipCommand(Chip, CommandWrite, RegisterClockDivider, $3F, (Settings.Divider shl 4) or Settings.McuCount);
  AddChipCommand(Chip, CommandWrite, RegisterSscControl1, SscResetB, 0);
  AddChipCommand(Chip, CommandWrite, RegisterSscControl2, SscDepthMask, Settings.SscDepth);
  AddChipCommand(Chip, CommandWrite, RegisterSscDivN0, $FF, Settings.DivN);
  AddChipCommand(Chip, CommandWrite, RegisterSscControl1, SscResetB, SscResetB);
  if VpClock then
  begin
    AddChipCommand(Chip, CommandWrite, RegisterSdVpClock0Control, PhaseNotReset, 0);
    AddChipCommand(Chip, CommandWrite, RegisterSdVpClock0Control, PhaseNotReset, PhaseNotReset);
  end;
  if not SendCommands(Chip, ModeCommands, 2000) then
    Exit(False);
  if not WriteChipRegister(Chip, RegisterSscControl1, $FF, SscResetB or Ssc8xEnable or SscSelect4M) then
    Exit(False);
  { The SSC clock settles (usleep_range(100, 1000)). }
  SleepMilliseconds(1);
  if not WriteChipRegister(Chip, RegisterClockDivider, ClockChange, 0) then
    Exit(False);
  Chip^.CurrentClock := Settings.InternalMegahertz;
  Result := True;
end;

function CardIsExclusive(Chip: PRtsxUsbChip; Card: Integer): Boolean;
var
  Status: Word;
  OthersMask: Word;
begin
  { A status that cannot be read lets the flow fail elsewhere. }
  if not GetCardStatus(Chip, Status) then
    Exit(True);
  if Card = RtsxSdCard then
    OthersMask := StatusCardMask and not StatusSdCard
  else
    OthersMask := StatusCardMask and not StatusMsCard;
  Result := (Status and OthersMask) = 0;
end;

procedure ClearStateMachineError(Chip: PRtsxUsbChip);
begin
  Ep0WriteChipRegister(Chip, RegisterStateMachineErrors, $F8, $F8);
end;

procedure ClearDmaError(Chip: PRtsxUsbChip);
begin
  Ep0WriteChipRegister(Chip, RegisterMcFifoControl, FifoFlush, FifoFlush);
  Ep0WriteChipRegister(Chip, RegisterMcDmaReset, DmaReset, DmaReset);
end;

function TurnOnChipLed(Chip: PRtsxUsbChip): Boolean;
begin
  Result := Ep0WriteChipRegister(Chip, RegisterCardGpio, $03, $02);
end;

function TurnOffChipLed(Chip: PRtsxUsbChip): Boolean;
begin
  Result := Ep0WriteChipRegister(Chip, RegisterCardGpio, $03, $03);
end;

function ResetChip(Chip: PRtsxUsbChip): Boolean;
var
  Value: Byte;
begin
  BeginCommands(Chip);
  if Chip^.Package = PackageLqfp48 then
  begin
    AddChipCommand(Chip, CommandWrite, RegisterCardPowerControl, Ldo3318PowerMask, LdoSuspend);
    AddChipCommand(Chip, CommandWrite, RegisterCardPowerControl, ForceLdoPowerB, ForceLdoPowerB);
    AddChipCommand(Chip, CommandWrite, RegisterCardPullControl1, $30, $10);
    AddChipCommand(Chip, CommandWrite, RegisterCardPullControl5, $03, $01);
    AddChipCommand(Chip, CommandWrite, RegisterCardPullControl6, $0C, $04);
  end;
  AddChipCommand(Chip, CommandWrite, RegisterSystemDummy0, NyetMask, NyetEnable);
  AddChipCommand(Chip, CommandWrite, RegisterCdDeglitchWidth, $FF, $08);
  AddChipCommand(Chip, CommandWrite, RegisterCdDeglitchEnable, XdCdDeglitchEnable, $00);
  AddChipCommand(Chip, CommandWrite, RegisterSd30DriveSelect, Sd30DriveMask, DriverTypeD);
  AddChipCommand(Chip, CommandWrite, RegisterCardDriveSelect, Sd20DriveMask, $00);
  AddChipCommand(Chip, CommandWrite, RegisterLdoPowerConfig, $E0, $00);
  if Chip^.IsRts5179 then
    AddChipCommand(Chip, CommandWrite, RegisterCardPullControl5, $03, $01);
  AddChipCommand(Chip, CommandWrite, RegisterCardDma1Control, ExtendDma1AsyncSignal, ExtendDma1AsyncSignal);
  AddChipCommand(Chip, CommandWrite, RegisterCardInterruptPending, XdInterrupt or MsInterrupt or SdInterrupt,
    XdInterrupt or MsInterrupt or SdInterrupt);
  if not SendCommands(Chip, ModeCommands, 100) then
    Exit(False);
  { The over-current protection (failures not checked, as in Linux). }
  WriteChipRegister(Chip, RegisterOcpControl, MsOcpDetectEnable, MsOcpDetectEnable);
  WriteChipRegister(Chip, RegisterOcpParameter1, $F0, $50);
  WriteChipRegister(Chip, RegisterOcpParameter2, $07, $03);
  { A chip without a crystal. }
  ReadChipRegister(Chip, RegisterConfigMode, Value);
  if ((Value and CrystalFree) <> 0) or ((Value and ClockModeMask) = ClockModeNonCrystal) then
    if not WritePhyRegister(Chip, $C2, $7C) then
      Exit(False);
  Result := True;
end;

function InitializeChip(Chip: PRtsxUsbChip): Boolean;
var
  Value: Byte;
  Pipe: QWord;
begin
  { The module parameter polling_pipe (1, the bulk pipe, by default). }
  Chip^.PollByControl := GetKernelOptionNumber('rtsx_usb.polling_pipe', Pipe) and (Pipe = 0);
  ClearStateMachineError(Chip);
  if not WriteChipRegister(Chip, RegisterFpdControl, SscPowerMask, SscPowerOn) then
    Exit(False);
  SleepMilliseconds(1);
  if not WriteChipRegister(Chip, RegisterClockDivider, ClockChange, $00) then
    Exit(False);
  if not ReadChipRegister(Chip, RegisterHardwareVersion, Value) then
    Exit(False);
  Chip^.IcVersion := Value and HardwareVersionMask;
  if not ReadChipRegister(Chip, RegisterCardShareMode, Value) then
    Exit(False);
  if (Value and CardShareLqfpSelect) <> 0 then
    Chip^.Package := PackageLqfp48
  else
    Chip^.Package := PackageQfn24;
  ReadChipRegister(Chip, RegisterConfigMode1, Value);
  Chip^.IsRts5179 := (Value and ConfigModeRts5179) <> 0;
  Result := ResetChip(Chip);
end;

end.
