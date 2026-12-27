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
  The legacy Memory Stick's TPC sequences (Linux 7.3.7's ms_block.c:
  its state machines h_msb_read_page, h_msb_write_block,
  h_msb_send_command, h_msb_reset and h_msb_parallel_switch as straight
  code over Drivers.Memstick.Core), the register window it keeps
  (msb_read_regs, msb_write_regs: SET_RW_REG_ADRS only when the window
  changes; any failed request makes it invalid), the INT poll (GET_INT,
  or the host's INT after a command when it reads it itself, given up
  after 500 ms as CMDNAK), and the operations over them: reading a page
  (two tries with a reset between; a corrected error is a success, an
  uncorrectable one marks the page bad), the extra data alone, writing
  a block (verified when it was not erased), erasing one (two tries,
  else marked bad), the overwrite flag, the reset and the switch to
  the 4-bit interface.
}
unit Drivers.Memstick.LegacyCommands;

{$mode objfpc}
{$pointermath on}

interface

uses
  Drivers.Memstick.Host,
  Drivers.Memstick.Protocol,
  Drivers.Memstick.Core,
  Drivers.Memstick.LegacyFormat,
  Drivers.Memstick.LegacyState;

function MsbReset(Msb: PMsbCard; Full: Boolean): Integer;
function MsbSwitchToParallel(Msb: PMsbCard): Integer;
function MsbSetOverwriteFlag(Msb: PMsbCard; Pba: Word; Page, Flag: Byte): Integer;
function MsbMarkBad(Msb: PMsbCard; Pba: LongInt): Integer;
function MsbMarkPageBad(Msb: PMsbCard; Pba, Page: LongInt): Integer;
function MsbEraseBlock(Msb: PMsbCard; Pba: Word): Integer;
{ A page into Buffer (PageSize bytes); Extra may be nil. }
function MsbReadPage(Msb: PMsbCard; Pba: Word; Page: Byte; Extra: Pointer; Buffer: PByte): Integer;
function MsbReadExtra(Msb: PMsbCard; Pba: Word; Page: Byte; out Extra: TMsExtra): Integer;
{ A whole block from Data (BlockSize bytes) as logical block Lba. }
function MsbWriteBlock(Msb: PMsbCard; Pba: Word; Lba: LongWord; Data: PByte): Integer;

implementation

uses
  Runtime.Memory;

const
  ErrorIo = -5;
  ErrorNoDevice = -19;
  ErrorFault = -14;
  ErrorInvalid = -22;

procedure Say(Msb: PMsbCard; Text: PChar; Number, Other: LongInt);
begin
  MsbSay(Msb, Text, Number, Other);
end;

{ One request of the state machine: an error ends it, the window gone
  (msb_exit_state_machine). }
function Run(Msb: PMsbCard): Integer;
begin
  Result := MemstickRunRequest(@Msb^.Card);
  if Result <> MemstickErrorNone then
    MsbInvalidateWindow(Msb);
end;

function SetWindowIfNeeded(Msb: PMsbCard; Changed: Boolean): Integer;
begin
  Result := MemstickErrorNone;
  if not Changed and Msb^.WindowValid then
    Exit;
  Msb^.WindowValid := True;
  Result := MemstickSetRegisterWindow(@Msb^.Card);
  if Result <> MemstickErrorNone then
    MsbInvalidateWindow(Msb);
end;

{ msb_read_regs: the bytes are in Card.Request.Data after. }
function ReadRegisters(Msb: PMsbCard; Offset, Length: Byte): Integer;
var
  Changed: Boolean;
begin
  Changed := (Msb^.Card.ReadOffset <> Offset) or (Msb^.Card.ReadLength <> Length);
  Msb^.Card.ReadOffset := Offset;
  Msb^.Card.ReadLength := Length;
  Result := SetWindowIfNeeded(Msb, Changed);
  if Result <> MemstickErrorNone then
    Exit;
  MemstickInitializeRequest(Msb^.Card.Request, MsTpcReadRegister, nil, Length);
  Result := Run(Msb);
end;

function WriteRegisters(Msb: PMsbCard; Offset, Length: Byte; Data: PByte): Integer;
var
  Changed: Boolean;
begin
  Changed := (Msb^.Card.WriteOffset <> Offset) or (Msb^.Card.WriteLength <> Length);
  Msb^.Card.WriteOffset := Offset;
  Msb^.Card.WriteLength := Length;
  Result := SetWindowIfNeeded(Msb, Changed);
  if Result <> MemstickErrorNone then
    Exit;
  MemstickInitializeRequest(Msb^.Card.Request, MsTpcWriteRegister, Data, Length);
  Result := Run(Msb);
end;

function WriteParameter(Msb: PMsbCard): Integer;
var
  Bytes: array[0..MsParameterBytes - 1] of Byte;
begin
  EncodeMsParameter(Msb^.Parameter, @Bytes[0]);
  Result := WriteRegisters(Msb, MsParameterOffset, MsParameterBytes, @Bytes[0]);
end;

function WriteExtra(Msb: PMsbCard): Integer;
var
  Bytes: array[0..MsExtraBytes - 1] of Byte;
begin
  EncodeMsExtra(Msb^.Extra, @Bytes[0]);
  Result := WriteRegisters(Msb, MsExtraOffset, MsExtraBytes, @Bytes[0]);
end;

function SendCommandByte(Msb: PMsbCard; Command: Byte; NeedsInterrupt: Boolean): Integer;
begin
  MemstickInitializeRequest(Msb^.Card.Request, MsTpcSetCommand, @Command, 1);
  Msb^.Card.Request.NeedCardInterrupt := NeedsInterrupt;
  Result := Run(Msb);
end;

{ msb_read_int_reg. }
function PollInterrupt(Msb: PMsbCard; out Value: Byte): Integer;
var
  Request: PMemstickRequest;
begin
  Result := MemstickErrorNone;
  Request := @Msb^.Card.Request;
  if not Msb^.InterruptPolling then
  begin
    Msb^.InterruptDeadline := Msb^.Clock() + MsInterruptTimeoutMilliseconds;
    Msb^.InterruptPolling := True;
  end
  else if Msb^.Clock() > Msb^.InterruptDeadline then
  begin
    Value := MsInterruptCommandNak;
    Exit;
  end;
  if ((Msb^.Capabilities and MemstickCapAutoGetInterrupt) <> 0) and Request^.NeedCardInterrupt and
    (Request^.Error = MemstickErrorNone) then
  begin
    Value := Request^.InterruptRegister;
    Request^.NeedCardInterrupt := False;
    Exit;
  end;
  MemstickInitializeRequest(Request^, MsTpcGetInterrupt, nil, 1);
  Result := Run(Msb);
  Value := Request^.Data[0];
end;

{ h_msb_read_page: Buffer gets the page unless CP is EXTRA. }
function ReadPageSequence(Msb: PMsbCard; Buffer: PByte): Integer;
var
  Value: Byte;
begin
  Msb^.InterruptPolling := False;
  Result := WriteParameter(Msb);
  if Result = MemstickErrorNone then
    Result := SendCommandByte(Msb, MsCommandBlockRead, True);
  if Result <> MemstickErrorNone then
    Exit;
  repeat
    Result := PollInterrupt(Msb, Value);
    if Result <> MemstickErrorNone then
      Exit;
    Msb^.Status.Interrupt := Value;
    if (Value and MsInterruptCommandNak) <> 0 then
    begin
      MsbInvalidateWindow(Msb);
      Exit(ErrorIo);
    end;
  until (Value and MsInterruptCommandEnd) <> 0;
  Msb^.InterruptPolling := False;
  if (Value and MsInterruptError) <> 0 then
  begin
    Result := ReadRegisters(Msb, MsStatusOffset, MsStatusBytes);
    if Result <> MemstickErrorNone then
      Exit;
    Msb^.Status := DecodeMsStatus(@Msb^.Card.Request.Data[0]);
  end;
  Result := ReadRegisters(Msb, MsExtraOffset, MsExtraBytes);
  if Result <> MemstickErrorNone then
    Exit;
  Msb^.Extra := DecodeMsExtra(@Msb^.Card.Request.Data[0]);
  if Msb^.Parameter.Cp <> MsCpExtra then
  begin
    MemstickInitializeLongRequest(Msb^.Card.Request, MsTpcReadLongData, Buffer, Msb^.PageSize);
    Result := Run(Msb);
    if Result <> MemstickErrorNone then
      Exit;
  end;
  if (Msb^.Status.Interrupt and MsInterruptError) = 0 then
    Exit(MemstickErrorNone);
  MsbInvalidateWindow(Msb);
  if (Msb^.Status.Status1 and MsStatus1Uncorrectable) <> 0 then
    Exit(MsbErrorBadMessage);
  if (Msb^.Status.Status1 and MsStatus1Corrected) <> 0 then
    Exit(MsbErrorCorrected);
  Result := ErrorIo;
end;

{ h_msb_send_command. }
function CommandSequence(Msb: PMsbCard): Integer;
var
  Value: Byte;
begin
  Msb^.InterruptPolling := False;
  Result := WriteParameter(Msb);
  if (Result = MemstickErrorNone) and Msb^.CommandNeedsExtra then
    Result := WriteExtra(Msb);
  if Result = MemstickErrorNone then
    Result := SendCommandByte(Msb, Msb^.CommandValue, True);
  if Result <> MemstickErrorNone then
    Exit;
  repeat
    Result := PollInterrupt(Msb, Value);
    if Result <> MemstickErrorNone then
      Exit;
    if (Value and MsInterruptCommandNak) <> 0 then
      Result := ErrorIo
    else if (Value and MsInterruptError) <> 0 then
      Result := MsbErrorBadMessage;
    if Result <> MemstickErrorNone then
    begin
      MsbInvalidateWindow(Msb);
      Exit;
    end;
  until (Value and MsInterruptCommandEnd) <> 0;
end;

function MsbReset(Msb: PMsbCard; Full: Boolean): Integer;
var
  WasParallel: Boolean;
  Host: PMemstickHost;
begin
  WasParallel := (Msb^.Parameter.System and MsSystemParallel) <> 0;
  Host := Msb^.Card.Host;
  Msb^.Parameter.System := MsSystemBlockAddressMode;
  if Full then
  begin
    Result := Host^.Operations.SetParameter(Host^.Context, MemstickParameterPower, MemstickPowerOff);
    if Result = MemstickErrorNone then
    begin
      MsbInvalidateWindow(Msb);
      Result := Host^.Operations.SetParameter(Host^.Context, MemstickParameterPower, MemstickPowerOn);
    end;
    if Result = MemstickErrorNone then
      Result := Host^.Operations.SetParameter(Host^.Context, MemstickParameterInterface, MemstickSerial);
    if Result <> MemstickErrorNone then
    begin
      Msb^.ReadOnly := True;
      Exit(ErrorFault);
    end;
  end;
  { h_msb_reset: RESET, no INT asked for. }
  Msb^.InterruptPolling := False;
  if SendCommandByte(Msb, MsCommandReset, False) <> MemstickErrorNone then
  begin
    Msb^.ReadOnly := True;
    Exit(ErrorNoDevice);
  end;
  if WasParallel then
    MsbSwitchToParallel(Msb);
  Result := MemstickErrorNone;
end;

function MsbSwitchToParallel(Msb: PMsbCard): Integer;
var
  Host: PMemstickHost;
  System: Byte;
begin
  { h_msb_parallel_switch: PAM in the system byte, the host to 4 bits,
    an INT read. }
  Host := Msb^.Card.Host;
  Msb^.InterruptPolling := False;
  Msb^.Parameter.System := Msb^.Parameter.System or MsSystemParallel;
  System := Msb^.Parameter.System;
  Result := WriteRegisters(Msb, MsParameterOffset, 1, @System);
  if Result = MemstickErrorNone then
  begin
    Host^.Operations.SetParameter(Host^.Context, MemstickParameterInterface, MemstickParallel4);
    MemstickInitializeRequest(Msb^.Card.Request, MsTpcGetInterrupt, nil, 1);
    Result := Run(Msb);
  end;
  if Result <> MemstickErrorNone then
  begin
    Say(Msb, 'Switch to parallel failed', 0, 0);
    Msb^.Parameter.System := Msb^.Parameter.System and not MsSystemParallel;
    MsbReset(Msb, True);
    Exit(ErrorFault);
  end;
  Msb^.Capabilities := Msb^.Capabilities or MemstickCapAutoGetInterrupt;
end;

function MsbSetOverwriteFlag(Msb: PMsbCard; Pba: Word; Page, Flag: Byte): Integer;
begin
  if Msb^.ReadOnly then
    Exit(MsbErrorReadOnly);
  Msb^.Parameter.BlockAddress := Pba;
  Msb^.Parameter.PageAddress := Page;
  Msb^.Parameter.Cp := MsCpOverwrite;
  Msb^.Extra.OverwriteFlag := Flag;
  Msb^.CommandValue := MsCommandBlockWrite;
  Msb^.CommandNeedsExtra := True;
  Result := CommandSequence(Msb);
end;

function MsbMarkBad(Msb: PMsbCard; Pba: LongInt): Integer;
begin
  Say(Msb, 'marking pba as bad', Pba, 0);
  MsbReset(Msb, True);
  Result := MsbSetOverwriteFlag(Msb, Pba, 0, $FF and not MsOverwriteBlockStatus);
end;

function MsbMarkPageBad(Msb: PMsbCard; Pba, Page: LongInt): Integer;
begin
  MsbReset(Msb, True);
  Result := MsbSetOverwriteFlag(Msb, Pba, Page, Byte(not MsOverwritePageStatus0));
end;

function MsbEraseBlock(Msb: PMsbCard; Pba: Word): Integer;
var
  Try_: Integer;
begin
  if Msb^.ReadOnly then
    Exit(MsbErrorReadOnly);
  Result := MemstickErrorNone;
  for Try_ := 1 to 2 do
  begin
    Msb^.Parameter.BlockAddress := Pba;
    Msb^.Parameter.PageAddress := 0;
    Msb^.Parameter.Cp := MsCpBlock;
    Msb^.CommandValue := MsCommandBlockErase;
    Msb^.CommandNeedsExtra := False;
    Result := CommandSequence(Msb);
    if (Result = MemstickErrorNone) or (MsbReset(Msb, True) <> MemstickErrorNone) then
      Break;
  end;
  if Result <> MemstickErrorNone then
  begin
    Say(Msb, 'erase failed, marking pba as bad', Pba, 0);
    MsbMarkBad(Msb, Pba);
  end;
  MsbMarkBlockUnused(Msb, Pba);
  MsbSetBit(Msb^.ErasedBlocks, Pba);
end;

function MsbReadPage(Msb: PMsbCard; Pba: Word; Page: Byte; Extra: Pointer; Buffer: PByte): Integer;
var
  Try_: Integer;
begin
  if Pba = MsBlockInvalid then
  begin
    FillMemory(Buffer, Msb^.PageSize, $FF);
    if Extra <> nil then
      FillMemory(Extra, SizeOf(TMsExtra), $FF);
    Exit(MemstickErrorNone);
  end;
  if Pba >= Msb^.BlockCount then
  begin
    Say(Msb, 'BUG: attempt to read beyond the end of the card at pba', Pba, 0);
    Exit(ErrorInvalid);
  end;
  Result := MemstickErrorNone;
  for Try_ := 1 to 2 do
  begin
    Msb^.Parameter.BlockAddress := Pba;
    Msb^.Parameter.PageAddress := Page;
    Msb^.Parameter.Cp := MsCpPage;
    Result := ReadPageSequence(Msb, Buffer);
    if Result = MsbErrorCorrected then
    begin
      Say(Msb, 'correctable error on pba, page', Pba, Page);
      Result := MemstickErrorNone;
    end;
    if (Result = MemstickErrorNone) and (Extra <> nil) then
      TMsExtra(Extra^) := Msb^.Extra;
    if (Result = MemstickErrorNone) or (MsbReset(Msb, True) <> MemstickErrorNone) then
      Break;
  end;
  if Result = MsbErrorBadMessage then
  begin
    Say(Msb, 'uncorrectable error on read of pba, page', Pba, Page);
    if (Msb^.Extra.OverwriteFlag and MsOverwritePageStatus0) <> 0 then
      MsbMarkPageBad(Msb, Pba, Page);
    Exit(MsbErrorBadMessage);
  end;
  if Result <> MemstickErrorNone then
    Say(Msb, 'read of pba, page failed', Pba, Page);
end;

function MsbReadExtra(Msb: PMsbCard; Pba: Word; Page: Byte; out Extra: TMsExtra): Integer;
begin
  Msb^.Parameter.BlockAddress := Pba;
  Msb^.Parameter.PageAddress := Page;
  Msb^.Parameter.Cp := MsCpExtra;
  FillMemory(@Extra, SizeOf(Extra), 0);
  if Pba > Msb^.BlockCount then
  begin
    Say(Msb, 'BUG: attempt to read beyond the end of card at pba', Pba, 0);
    Exit(ErrorInvalid);
  end;
  Result := ReadPageSequence(Msb, nil);
  if Result = MsbErrorCorrected then
  begin
    Say(Msb, 'correctable error on pba, page', Pba, Page);
    Result := MemstickErrorNone;
  end;
  { Linux copies the extra data on any outcome. }
  Extra := Msb^.Extra;
end;

{ h_msb_write_block. }
function WriteBlockSequence(Msb: PMsbCard; Data: PByte): Integer;
var
  Value: Byte;
  Page: LongInt;
begin
  Msb^.InterruptPolling := False;
  Result := WriteParameter(Msb);
  if Result = MemstickErrorNone then
    Result := WriteExtra(Msb);
  if Result = MemstickErrorNone then
    Result := SendCommandByte(Msb, MsCommandBlockWrite, True);
  if Result <> MemstickErrorNone then
    Exit;
  Page := 0;
  repeat
    Result := PollInterrupt(Msb, Value);
    if Result <> MemstickErrorNone then
      Exit;
    Msb^.Status.Interrupt := Value;
    if (Value and MsInterruptCommandNak) <> 0 then
      Result := ErrorIo
    else if (Value and MsInterruptError) <> 0 then
      Result := MsbErrorBadMessage;
    if Result <> MemstickErrorNone then
    begin
      MsbInvalidateWindow(Msb);
      Exit;
    end;
    if Page = Msb^.PagesInBlock then
    begin
      if (Value and MsInterruptCommandEnd) <> 0 then
        Exit(MemstickErrorNone);
      Continue;
    end;
    if (Value and MsInterruptBufferRequest) = 0 then
      Continue;
    Msb^.InterruptPolling := False;
    MemstickInitializeLongRequest(Msb^.Card.Request, MsTpcWriteLongData, Data + Page * Msb^.PageSize,
      Msb^.PageSize);
    Msb^.Card.Request.NeedCardInterrupt := True;
    Result := Run(Msb);
    if Result <> MemstickErrorNone then
      Exit;
    Inc(Page);
  until False;
end;

{ msb_verify_block. }
function VerifyBlock(Msb: PMsbCard; Pba: Word; Data: PByte): Integer;
var
  Page: LongInt;
begin
  for Page := 0 to Msb^.PagesInBlock - 1 do
  begin
    Result := MsbReadPage(Msb, Pba, Page, nil, @Msb^.BlockBuffer[Page * Msb^.PageSize]);
    if Result <> MemstickErrorNone then
      Exit;
  end;
  if not MemoryIsEqual(Data, @Msb^.BlockBuffer[0], Msb^.BlockSize) then
    Exit(ErrorIo);
  Result := MemstickErrorNone;
end;

function MsbWriteBlock(Msb: PMsbCard; Pba: Word; Lba: LongWord; Data: PByte): Integer;
var
  CurrentTry: Integer;
begin
  if Msb^.ReadOnly then
    Exit(MsbErrorReadOnly);
  if Pba = MsBlockInvalid then
  begin
    Say(Msb, 'BUG: write: attempt to write MS_BLOCK_INVALID block', 0, 0);
    Exit(ErrorInvalid);
  end;
  if (Pba >= Msb^.BlockCount) or (Lba >= LongWord(Msb^.LogicalBlockCount)) then
  begin
    Say(Msb, 'BUG: write: attempt to write beyond the end of device', Pba, Lba);
    Exit(ErrorInvalid);
  end;
  if MsZoneOfLogical(Lba) <> MsZoneOfPhysical(Pba) then
  begin
    Say(Msb, 'BUG: write: lba zone mismatch', Pba, Lba);
    Exit(ErrorInvalid);
  end;
  if (Pba = Msb^.BootBlockLocations[0]) or (Pba = Msb^.BootBlockLocations[1]) then
  begin
    Say(Msb, 'BUG: write: attempt to write to boot blocks!', Pba, 0);
    Exit(ErrorInvalid);
  end;
  CurrentTry := 1;
  repeat
    if Msb^.ReadOnly then
      Exit(MsbErrorReadOnly);
    Msb^.Parameter.Cp := MsCpBlock;
    Msb^.Parameter.PageAddress := 0;
    Msb^.Parameter.BlockAddress := Pba;
    Msb^.Extra.ManagementFlag := $FF;
    Msb^.Extra.OverwriteFlag := $F8;
    Msb^.Extra.LogicalAddress := Word(Lba);
    Result := WriteBlockSequence(Msb, Data);
    if (Result = MemstickErrorNone) and (Msb^.VerifyWrites or not MsbTestBit(Msb^.ErasedBlocks, Pba)) then
      Result := VerifyBlock(Msb, Pba, Data);
    if Result = MemstickErrorNone then
      Break;
    if (CurrentTry > 1) or (MsbReset(Msb, True) <> MemstickErrorNone) then
      Break;
    Say(Msb, 'write failed, trying to erase the pba', Pba, 0);
    Result := MsbEraseBlock(Msb, Pba);
    if Result <> MemstickErrorNone then
      Break;
    { msb_erase_block marked the block free; Linux leaves it so, and a
      retry that succeeds would leave a mapped block free for the next
      write to take. It is the write's block again. }
    MsbMarkBlockUsed(Msb, Pba);
    Inc(CurrentTry);
  until False;
end;

end.
