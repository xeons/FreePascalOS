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
  Memory Stick PRO and PRO Duo cards (Linux's drivers/memstick/core/
  mspro_block.c), their protocol on the Memory Stick core
  (Drivers.Memstick.Core); the disk is Drivers.Memstick.Disk's.

  Bringing up (mspro_block_init_card): the register window on the
  status register (read, 4 bytes) and the parameter register (write, 8
  bytes); 150 ms; GET_INT until the card's command end (CED; a NAK or
  error fails it); the interface switch (mspro_block_switch_interface:
  the parameter register's system byte 00h for 4-bit parallel, the host
  switched, GET_INT; if that fails: power off, 10 ms, on, serial, the
  window and system 80h again, 150 ms, CED); after a parallel switch the
  INT register comes with each command (MEMSTICK_CAP_AUTO_GET_INT); the
  status register's write protect; then the attributes
  (mspro_block_read_attributes, Drivers.Memstick.Protocol): the system
  and device information kept, and the model name.

  A transfer (h_mspro_block_setup_cmd, h_mspro_block_transfer_data):
  WRITE_REG with the system byte, the page count and the first page;
  SET_CMD with READ_DATA, WRITE_DATA or READ_ATRB; then for each page the
  card's buffer request (BREQ, from the command's INT or GET_INT) and
  READ_LONG_DATA or WRITE_LONG_DATA of one page; after the last, CED
  (GET_INT until it comes). A NAK or error from the card sends STOP.

  Differences: Linux waits for CED and BREQ without end; here 10 s
  after the last progress, then ETIMEDOUT. Linux reports a transfer the
  card refused (NAK or error, STOP sent) as done, its whole length
  (mspro_block_complete_req compares the TPC with MSPRO_CMD_STOP, which
  never matches); here it fails (EIO).
}
unit Drivers.Memstick.ProBlock;

{$mode objfpc}
{$pointermath on}

interface

uses
  Drivers.Memstick.Host,
  Drivers.Memstick.Protocol,
  Drivers.Memstick.Core;

const
  MsproModelNameLength = 48;

type
  PMsproCard = ^TMsproCard;
  TMsproCard = record
    Card: TMemstickCard;
    { msb->caps, msb->system. }
    Capabilities: LongWord;
    System: Byte;
    ReadOnly: Boolean;
    { The page (logical block) size: 512 while bringing up, then the
      system information's unit size. }
    PageSize: LongWord;
    HasSystemInfo: Boolean;
    HasDeviceInfo: Boolean;
    SystemInfo: TMsproSystemInfo;
    DeviceInfo: TMsproDeviceInfo;
    { The system information's bytes, to know the card again after
      waking (CONFIG_MEMSTICK_UNSAFE_RESUME's comparison). }
    SystemInfoBytes: array[0..MsproSystemInfoBytes - 1] of Byte;
    ModelName: array[0..MsproModelNameLength] of Char;
    { Its 512-byte sectors. }
    CapacitySectors: QWord;
  end;

{ mspro_block_init_card and the attributes; Card^.Card identified
  (Drivers.Memstick.Core) on Host. Failure names the step. }
function MsproInitializeCard(Card: PMsproCard; out Failure: PChar): Integer;
{ mspro_block_init_disk's part: the page size and capacity from the
  attributes (ENODEV without both). }
function MsproPrepareDisk(Card: PMsproCard): Integer;
{ PageCount pages from PageAddress to or from Buffer. }
function MsproTransferPages(Card: PMsproCard; IsRead: Boolean; Command: Byte; PageAddress: LongWord;
  PageCount: Word; Buffer: PByte): Integer;

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  Kernel.Clock,
  Kernel.Scheduler;

const
  ActivationMilliseconds = 150;
  PowerCycleMilliseconds = 10;
  { How long the card may take to request a buffer or end a command. }
  ProgressTimeoutMilliseconds = 10000;

function RunShort(Card: PMsproCard; Tpc: Byte; Data: Pointer; Length: Integer): Integer;
begin
  MemstickInitializeRequest(Card^.Card.Request, Tpc, Data, Length);
  Result := MemstickRunRequest(@Card^.Card);
end;

{ GET_INT: the card's INT register. }
function GetInterrupt(Card: PMsproCard; out Value: Byte): Integer;
begin
  Value := 0;
  Result := RunShort(Card, MsTpcGetInterrupt, nil, 1);
  if Result = MemstickErrorNone then
    Value := Card^.Card.Request.Data[0];
end;

{ mspro_block_wait_for_ced. }
function WaitForCommandEnd(Card: PMsproCard): Integer;
var
  Value: Byte;
  Deadline: QWord;
begin
  Deadline := UptimeMilliseconds + ProgressTimeoutMilliseconds;
  repeat
    Result := GetInterrupt(Card, Value);
    if Result <> MemstickErrorNone then
      Exit;
    if (Value and (MemstickInterruptCommandNak or MemstickInterruptError)) <> 0 then
      Exit(MemstickErrorFault);
    if (Value and MemstickInterruptCommandEnd) <> 0 then
      Exit(MemstickErrorNone);
  until UptimeMilliseconds > Deadline;
  Result := MemstickErrorTimedOut;
end;

{ mspro_block_set_interface. }
function SetInterface(Card: PMsproCard; System: Byte): Integer;
var
  Parameter: array[0..MsproParameterBytes - 1] of Byte;
begin
  EncodeMsproParameter(System, 0, 0, @Parameter[0]);
  Result := RunShort(Card, MsTpcWriteRegister, @Parameter[0], SizeOf(Parameter));
end;

function SetHostParameter(Card: PMsproCard; Parameter, Value: Integer): Integer;
var
  Host: PMemstickHost;
begin
  Host := Card^.Card.Host;
  Result := Host^.Operations.SetParameter(Host^.Context, Parameter, Value);
end;

{ mspro_block_switch_interface. }
function SwitchInterface(Card: PMsproCard): Integer;
var
  Value: Byte;
begin
  repeat
    if (Card^.Capabilities and MemstickCapParallel4) = 0 then
      Exit(MemstickErrorNone);
    { A card that does not take 4 bits stays serial. }
    if SetInterface(Card, MemstickSystemParallel4) <> MemstickErrorNone then
      Exit(MemstickErrorNone);
    Card^.System := MemstickSystemParallel4;
    SetHostParameter(Card, MemstickParameterInterface, MemstickParallel4);
    if (Card^.Capabilities and MemstickCapParallel8) <> 0 then
      if SetInterface(Card, MemstickSystemParallel8) = MemstickErrorNone then
      begin
        Card^.System := MemstickSystemParallel8;
        SetHostParameter(Card, MemstickParameterInterface, MemstickParallel8);
      end;
    Result := GetInterrupt(Card, Value);
    if Result = MemstickErrorNone then
      Exit;
    { The interface failed: back to serial. }
    Card^.System := MemstickSystemSerial;
    SetHostParameter(Card, MemstickParameterPower, MemstickPowerOff);
    SleepMilliseconds(PowerCycleMilliseconds);
    SetHostParameter(Card, MemstickParameterPower, MemstickPowerOn);
    SetHostParameter(Card, MemstickParameterInterface, MemstickSerial);
    Result := MemstickSetRegisterWindow(@Card^.Card);
    if Result = MemstickErrorNone then
      Result := SetInterface(Card, Card^.System);
    if Result <> MemstickErrorNone then
      Exit;
    SleepMilliseconds(ActivationMilliseconds);
    Result := WaitForCommandEnd(Card);
    if Result <> MemstickErrorNone then
      Exit;
    if (Card^.Capabilities and MemstickCapParallel8) = 0 then
      Exit;
    Card^.Capabilities := Card^.Capabilities and not LongWord(MemstickCapParallel8);
  until False;
end;

{ A NAK or error from the card: the command stopped. }
function StopCommand(Card: PMsproCard): Integer;
var
  Command: Byte;
begin
  Command := MsproCommandStop;
  RunShort(Card, MsTpcSetCommand, @Command, 1);
  Result := MemstickErrorIo;
end;

function MsproTransferPages(Card: PMsproCard; IsRead: Boolean; Command: Byte; PageAddress: LongWord;
  PageCount: Word; Buffer: PByte): Integer;
var
  Parameter: array[0..MsproParameterBytes - 1] of Byte;
  Value: Byte;
  Page: LongWord;
  Tpc: Byte;
  AutoInterrupt: Boolean;
  Deadline: QWord;
begin
  if PageCount = 0 then
    Exit(MemstickErrorInvalid);
  AutoInterrupt := (Card^.Capabilities and MemstickCapAutoGetInterrupt) <> 0;
  EncodeMsproParameter(Card^.System, PageCount, PageAddress, @Parameter[0]);
  Result := RunShort(Card, MsTpcWriteRegister, @Parameter[0], SizeOf(Parameter));
  if Result <> MemstickErrorNone then
    Exit;
  Result := RunShort(Card, MsTpcSetCommand, @Command, 1);
  if Result <> MemstickErrorNone then
    Exit;
  if AutoInterrupt then
    Value := Card^.Card.Request.InterruptRegister
  else
  begin
    Result := GetInterrupt(Card, Value);
    if Result <> MemstickErrorNone then
      Exit;
  end;
  if IsRead then
    Tpc := MsTpcReadLongData
  else
    Tpc := MsTpcWriteLongData;
  Page := 0;
  Deadline := UptimeMilliseconds + ProgressTimeoutMilliseconds;
  repeat
    if (Value and (MemstickInterruptCommandNak or MemstickInterruptError)) <> 0 then
      Exit(StopCommand(Card));
    if Page = PageCount then
    begin
      if (Value and MemstickInterruptCommandEnd) <> 0 then
        Exit(MemstickErrorNone);
      Exit(WaitForCommandEnd(Card));
    end;
    if (Value and MemstickInterruptBufferRequest) = 0 then
    begin
      if UptimeMilliseconds > Deadline then
        Exit(MemstickErrorTimedOut);
      Result := GetInterrupt(Card, Value);
      if Result <> MemstickErrorNone then
        Exit;
      Continue;
    end;
    MemstickInitializeLongRequest(Card^.Card.Request, Tpc, Buffer + Page * Card^.PageSize, Card^.PageSize);
    Card^.Card.Request.NeedCardInterrupt := True;
    Result := MemstickRunRequest(@Card^.Card);
    if Result <> MemstickErrorNone then
      Exit;
    Inc(Page);
    Deadline := UptimeMilliseconds + ProgressTimeoutMilliseconds;
    if AutoInterrupt then
      Value := Card^.Card.Request.InterruptRegister
    else
    begin
      Result := GetInterrupt(Card, Value);
      if Result <> MemstickErrorNone then
        Exit;
    end;
  until False;
end;

{ Bytes from the attribute area (READ_ATRB) at Offset, a whole number
  of pages. }
function ReadAttributePages(Card: PMsproCard; Offset, Length: LongWord; Buffer: PByte): Integer;
begin
  Result := MsproTransferPages(Card, True, MsproCommandReadAttributes, Offset div Card^.PageSize,
    Word(Length div Card^.PageSize), Buffer);
end;

{ An attribute's data kept: the system and device information, the
  model name. }
procedure KeepAttribute(Card: PMsproCard; Id: Byte; Data: PByte; Size: LongWord);
var
  Index: LongWord;
begin
  case Id of
    MsproAttributeSystemInfo:
      if Size >= MsproSystemInfoBytes then
      begin
        CopyMemory(@Card^.SystemInfoBytes[0], Data, MsproSystemInfoBytes);
        Card^.SystemInfo := ParseSystemInfo(Data);
        Card^.HasSystemInfo := True;
      end;
    MsproAttributeDeviceInfo:
      if Size >= MsproDeviceInfoBytes then
      begin
        Card^.DeviceInfo := ParseDeviceInfo(Data);
        Card^.HasDeviceInfo := True;
      end;
    MsproAttributeModelName:
      begin
        Index := 0;
        while (Index < Size) and (Index < MsproModelNameLength) and (Data[Index] <> 0) do
        begin
          if (Data[Index] >= 32) and (Data[Index] < 127) then
            Card^.ModelName[Index] := Char(Data[Index])
          else
            Card^.ModelName[Index] := ' ';
          Inc(Index);
        end;
        { Without the padding's spaces. }
        while (Index > 0) and (Card^.ModelName[Index - 1] = ' ') do
          Dec(Index);
        Card^.ModelName[Index] := #0;
      end;
  end;
end;

{ mspro_block_read_attributes: the table in the first page (First),
  the attributes' data in Buffer (the first page again to begin with,
  then the pages read for an attribute outside it). }
function ReadAttributes(Card: PMsproCard): Integer;
var
  First: PByte;
  Buffer: PByte;
  Count, Index: Integer;
  Entry: TMsproAttributeEntry;
  Range: TMsproAttributeRange;
  LoadedOffset, LoadedLength: LongWord;
begin
  First := PByte(AllocateKernelMemory(Card^.PageSize));
  if First = nil then
    Exit(MemstickErrorIo);
  Result := ReadAttributePages(Card, 0, Card^.PageSize, First);
  if Result <> MemstickErrorNone then
  begin
    FreeKernelMemory(First);
    Exit;
  end;
  if not ParseAttributeHeader(First, Count) then
  begin
    FreeKernelMemory(First);
    Exit(MemstickErrorNotDevice);
  end;
  LoadedOffset := 0;
  LoadedLength := Card^.PageSize;
  Buffer := PByte(AllocateKernelMemory(LoadedLength));
  if Buffer = nil then
  begin
    FreeKernelMemory(First);
    Exit(MemstickErrorIo);
  end;
  CopyMemory(Buffer, First, LoadedLength);
  for Index := 0 to Count - 1 do
  begin
    Entry := ParseAttributeEntry(First, Index);
    if Entry.Size = 0 then
      Continue;
    if AttributeInPage(Entry, LoadedOffset, Card^.PageSize) then
    begin
      KeepAttribute(Card, Entry.Id, Buffer + Entry.Address mod Card^.PageSize, Entry.Size);
      Continue;
    end;
    Range := AttributeRange(Entry, Card^.PageSize);
    LoadedOffset := Range.Offset;
    { A larger buffer only when the pages do not fit (attr_len kept
      otherwise). }
    if LoadedOffset + LoadedLength < Entry.Address + Entry.Size then
    begin
      FreeKernelMemory(Buffer);
      LoadedLength := Range.Length;
      Buffer := PByte(AllocateKernelMemory(LoadedLength));
      if Buffer = nil then
      begin
        FreeKernelMemory(First);
        Exit(MemstickErrorIo);
      end;
    end;
    Result := ReadAttributePages(Card, LoadedOffset, LoadedLength, Buffer);
    if Result <> MemstickErrorNone then
      Break;
    KeepAttribute(Card, Entry.Id, Buffer + Entry.Address mod Card^.PageSize, Entry.Size);
  end;
  FreeKernelMemory(Buffer);
  FreeKernelMemory(First);
end;

function MsproInitializeCard(Card: PMsproCard; out Failure: PChar): Integer;
var
  Host: PMemstickHost;
  Value: Byte;
begin
  Host := Card^.Card.Host;
  Card^.System := MemstickSystemSerial;
  Card^.HasSystemInfo := False;
  Card^.HasDeviceInfo := False;
  Card^.ModelName[0] := #0;
  Card^.Card.ReadOffset := MemstickStatusOffset;
  Card^.Card.ReadLength := MemstickStatusBytes;
  Card^.Card.WriteOffset := MemstickParameterOffset;
  Card^.Card.WriteLength := MsproParameterBytes;
  Failure := 'register window (SET_RW_REG_ADRS)';
  if MemstickSetRegisterWindow(@Card^.Card) <> MemstickErrorNone then
    Exit(MemstickErrorIo);
  Card^.Capabilities := Host^.Capabilities;
  SleepMilliseconds(ActivationMilliseconds);
  Failure := 'activation (command end)';
  Result := WaitForCommandEnd(Card);
  if Result <> MemstickErrorNone then
    Exit;
  Failure := 'interface switch';
  Result := SwitchInterface(Card);
  if Result <> MemstickErrorNone then
    Exit;
  if Card^.System <> MemstickSystemSerial then
    Card^.Capabilities := Card^.Capabilities or MemstickCapAutoGetInterrupt;
  Failure := 'status register (READ_REG)';
  Result := RunShort(Card, MsTpcReadRegister, nil, MemstickStatusBytes);
  if Result <> MemstickErrorNone then
    Exit;
  Value := Card^.Card.Request.Data[MemstickStatus0Index];
  Card^.ReadOnly := (Value and MemstickStatus0WriteProtect) <> 0;
  Card^.PageSize := MsproPageBytes;
  Failure := 'attributes (READ_ATRB)';
  Result := ReadAttributes(Card);
  if Result = MemstickErrorNone then
    Failure := nil;
end;

function MsproPrepareDisk(Card: PMsproCard): Integer;
begin
  if not Card^.HasSystemInfo or not Card^.HasDeviceInfo then
    Exit(MemstickErrorNotDevice);
  { A unit size that is no whole number of sectors is not a disk here. }
  if (Card^.SystemInfo.UnitSize = 0) or ((Card^.SystemInfo.UnitSize mod 512) <> 0) then
    Exit(MemstickErrorNotDevice);
  Card^.PageSize := Card^.SystemInfo.UnitSize;
  Card^.CapacitySectors := MsproCapacitySectors(Card^.SystemInfo);
  if Card^.CapacitySectors = 0 then
    Exit(MemstickErrorNotDevice);
  Result := MemstickErrorNone;
end;

end.
