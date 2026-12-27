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
  Broadcom's BSC I2C controller (brcm,brcmstb-i2c: the Raspberry Pi 5's
  HDMI DDC buses ddc0 and ddc1) in polling mode, as Linux 7.3.7's
  i2c-brcmstb.c drives it with no interrupt: each command is enabled and
  the controller's IIC_EN interrupt bit polled for 100 ms. Messages as
  struct i2c_msg: a start and address for each (unless NOSTART), data
  moved 32 bytes (eight 4-byte data registers) at a time, restart
  between messages, stop after the last.

  The registers are reached through a TBscAccess (the driver's maps the
  node's reg, the host test's is a model of the bus with an EDID EEPROM
  and an SCDC sink: tools/Vc4Test compares every write with Linux's own
  functions). No heap, no locks: the caller holds the bus.
}
unit Drivers.BrcmstbI2c;

{$mode objfpc}

interface

const
  { struct i2c_msg's flags. }
  I2cMessageRead = $0001;
  I2cMessageTenBit = $0010;
  I2cMessageIgnoreNak = $1000;
  I2cMessageNoStart = $4000;
  { -EREMOTEIO, -ETIMEDOUT, -EINVAL. }
  BscErrorNoAcknowledge = -121;
  BscErrorTimedOut = -110;
  BscErrorInvalid = -22;
  BscErrorProtocol = -71;
  { DDC_SEGMENT_ADDR, DDC_ADDR, SCDC_I2C_SLAVE_ADDRESS. }
  DdcSegmentAddress = $30;
  DdcAddress = $50;
  ScdcAddress = $54;
  { SCDC_TMDS_CONFIG, SCDC_SCRAMBLER_STATUS and their bits. }
  ScdcTmdsConfig = $20;
  ScdcScramblerStatus = $21;
  ScdcScramblingEnable = $01;
  ScdcTmdsBitClockRatioBy40 = $02;
  ScdcScramblingStatus = $01;
  { The DT's clock-frequency when it gives none (bsc_clk[0]). }
  BscDefaultHertz = 375000;

type
  TBscRead = function(Context: Pointer; Offset: LongWord): LongWord;
  TBscWrite = procedure(Context: Pointer; Offset, Value: LongWord);
  { Milliseconds from any start (jiffies). }
  TBscClock = function(Context: Pointer): QWord;
  TBscAccess = record
    Context: Pointer;
    Read: TBscRead;
    Write: TBscWrite;
    Milliseconds: TBscClock;
  end;

  TI2cMessage = record
    Address: Word;
    Flags: Word;
    Length: LongWord;
    Buffer: PByte;
  end;
  PI2cMessage = ^TI2cMessage;

  TBscBus = record
    Access: TBscAccess;
    { struct bsc_regs as Linux keeps it (bsc_regmap): the values last
      meant for CTL, IIC_EN and CTLHI. }
    Control: LongWord;
    Enable: LongWord;
    ControlHigh: LongWord;
    { The data registers' width (4; 1 on brcm,brcmper-i2c) and the bus
      speed asked for. }
    DataRegisterBytes: LongWord;
    Hertz: LongWord;
    { False: the speed is not one of the controller's: the one the
      controller was left at is LeftHertz (Linux warns with it). }
    SpeedSet: Boolean;
    LeftHertz: LongWord;
  end;

{ brcmstb_i2c_probe's register part: the interrupt off, the data
  register size and the bus speed. }
procedure InitializeBscBus(out Bus: TBscBus; const Access: TBscAccess; Hertz, DataRegisterBytes: LongWord);
{ brcmstb_i2c_xfer: Count, or a negative error. }
function TransferBsc(var Bus: TBscBus; Messages: PI2cMessage; Count: LongInt): LongInt;

{ --- DDC and SCDC over the bus (drm_edid.c, drm_scdc_helper.c) ---------- }

{ drm_do_probe_ddc_edid: EDID block Block (the segment pointer at 0x30
  only from block 2), five tries. 0, or -1. }
function ReadDdcEdidBlock(var Bus: TBscBus; Block: LongWord; Buffer: PByte; Length: LongWord): LongInt;
{ drm_scdc_read and drm_scdc_write (Size at most 31 bytes): 0, a
  negative error, or -EPROTO (-71). }
function ReadScdc(var Bus: TBscBus; Offset: Byte; Buffer: PByte; Size: LongWord): LongInt;
function WriteScdc(var Bus: TBscBus; Offset: Byte; Buffer: PByte; Size: LongWord): LongInt;
{ drm_scdc_set_scrambling and drm_scdc_set_high_tmds_clock_ratio (the
  1 ms the sink is given after the ratio is the caller's). }
function SetScdcScrambling(var Bus: TBscBus; Enable: Boolean): Boolean;
function SetScdcHighClockRatio(var Bus: TBscBus; Enable: Boolean): Boolean;
{ drm_scdc_get_scrambling_status. }
function ScdcScramblingActive(var Bus: TBscBus): Boolean;

implementation

uses
  Runtime.Memory;

const
  { offsetof(struct bsc_regs, ...). }
  BscChipAddress = $00;
  BscDataIn = $04;
  BscCount = $24;
  BscControl = $28;
  BscEnable = $2C;
  BscDataOut = $30;
  BscControlHigh = $50;
  DataRegisters = 8;
  ControlTransferMask = $00000003;
  ControlSclSelectMask = $00000030;
  ControlSclSelectShift = 4;
  ControlInterruptEnable = $00000040;
  ControlDivideClock = $00000080;
  EnableRestart = $00000040;
  EnableNoStart = $00000020;
  EnableNoStop = $00000010;
  EnableNoAcknowledge = $00000004;
  EnableInterrupt = $00000002;
  EnableEnable = $00000001;
  ControlHighDataRegisterSize = $00000040;
  ControlHighIgnoreAcknowledge = $00000002;
  TimeoutMilliseconds = 100;
  ConditionStartStop = EnableRestart or EnableNoStart or EnableNoStop;
  TransferWrite = 0;
  TransferRead = 1;

type
  TBscCommand = (BscWrite, BscRead, BscWriteNoAcknowledge, BscReadNoAcknowledge);
  TBscSpeed = record
    Hertz: LongWord;
    SclMask: LongWord;
    DivideMask: LongWord;
  end;

const
  { bsc_clk. }
  BscSpeeds: array[0..7] of TBscSpeed = (
    (Hertz: 375000; SclMask: 0 shl ControlSclSelectShift; DivideMask: 0),
    (Hertz: 390000; SclMask: 1 shl ControlSclSelectShift; DivideMask: 0),
    (Hertz: 187500; SclMask: 2 shl ControlSclSelectShift; DivideMask: 0),
    (Hertz: 200000; SclMask: 3 shl ControlSclSelectShift; DivideMask: 0),
    (Hertz: 93750; SclMask: 0 shl ControlSclSelectShift; DivideMask: ControlDivideClock),
    (Hertz: 97500; SclMask: 1 shl ControlSclSelectShift; DivideMask: ControlDivideClock),
    (Hertz: 46875; SclMask: 2 shl ControlSclSelectShift; DivideMask: ControlDivideClock),
    (Hertz: 50000; SclMask: 3 shl ControlSclSelectShift; DivideMask: ControlDivideClock));

function ReadBsc(const Bus: TBscBus; Offset: LongWord): LongWord; inline;
begin
  Result := Bus.Access.Read(Bus.Access.Context, Offset);
end;

procedure WriteBsc(const Bus: TBscBus; Offset, Value: LongWord); inline;
begin
  Bus.Access.Write(Bus.Access.Context, Offset, Value);
end;

procedure SetInterrupt(var Bus: TBscBus; Enabled: Boolean);
begin
  if Enabled then
    Bus.Control := Bus.Control or ControlInterruptEnable
  else
    Bus.Control := Bus.Control and not ControlInterruptEnable;
  WriteBsc(Bus, BscControl, Bus.Control);
end;

function WaitIfBusy(var Bus: TBscBus): LongInt;
var
  Deadline: QWord;
begin
  Deadline := Bus.Access.Milliseconds(Bus.Access.Context) + TimeoutMilliseconds;
  while (ReadBsc(Bus, BscEnable) and EnableInterrupt) <> 0 do
    if Bus.Access.Milliseconds(Bus.Access.Context) > Deadline then
      Exit(BscErrorTimedOut);
  Result := 0;
end;

{ brcmstb_i2c_wait_for_completion with no interrupt: polled. }
function WaitForCompletion(var Bus: TBscBus): LongInt;
var
  Deadline: QWord;
  Done: LongWord;
begin
  Result := 0;
  Deadline := Bus.Access.Milliseconds(Bus.Access.Context) + TimeoutMilliseconds;
  repeat
    Done := ReadBsc(Bus, BscEnable) and EnableInterrupt;
    if Bus.Access.Milliseconds(Bus.Access.Context) > Deadline then
    begin
      Result := BscErrorTimedOut;
      Break;
    end;
  until Done <> 0;
  SetInterrupt(Bus, False);
end;

procedure SetStartStop(var Bus: TBscBus; Condition: LongWord);
begin
  Bus.Enable := (Bus.Enable and not ConditionStartStop) or Condition;
end;

function SendCommand(var Bus: TBscBus; Command: TBscCommand): LongInt;
begin
  Result := WaitIfBusy(Bus);
  if Result < 0 then
    Exit;
  SetInterrupt(Bus, True);
  Bus.Enable := Bus.Enable or EnableEnable;
  WriteBsc(Bus, BscEnable, Bus.Enable);
  Result := WaitForCompletion(Bus);
  if (Result = 0) and (Command in [BscRead, BscWrite]) and
    ((ReadBsc(Bus, BscEnable) and EnableNoAcknowledge) <> 0) then
    Result := BscErrorNoAcknowledge;
  WriteBsc(Bus, BscCount, 0);
  WriteBsc(Bus, BscEnable, 0);
end;

function TransferData(var Bus: TBscBus; Buffer: PByte; Length: LongWord; const Message: TI2cMessage): LongInt;
var
  Command: TBscCommand;
  Done: LongWord;
  Index: LongWord;
  Byte_: LongWord;
  Lane: LongInt;
  Word_: LongWord;
  CountMask: LongWord;
begin
  if (Message.Flags and I2cMessageIgnoreNak) <> 0 then
  begin
    if (Message.Flags and I2cMessageRead) <> 0 then
      Command := BscReadNoAcknowledge
    else
      Command := BscWriteNoAcknowledge;
    Bus.ControlHigh := Bus.ControlHigh or ControlHighIgnoreAcknowledge;
  end
  else
  begin
    if (Message.Flags and I2cMessageRead) <> 0 then
      Command := BscRead
    else
      Command := BscWrite;
    Bus.ControlHigh := Bus.ControlHigh and not ControlHighIgnoreAcknowledge;
  end;
  WriteBsc(Bus, BscControlHigh, Bus.ControlHigh);
  if Command in [BscWrite, BscWriteNoAcknowledge] then
    Bus.Control := (Bus.Control and not ControlTransferMask) or TransferWrite
  else
    Bus.Control := (Bus.Control and not ControlTransferMask) or TransferRead;
  { BSC_CNT_REG1_MASK. }
  if Bus.DataRegisterBytes = 1 then
    CountMask := $0F
  else
    CountMask := $3F;
  WriteBsc(Bus, BscCount, CountMask and Length);
  if Command in [BscWrite, BscWriteNoAcknowledge] then
  begin
    Done := 0;
    Index := 0;
    while Done < Length do
    begin
      Word_ := 0;
      for Lane := 0 to LongInt(Bus.DataRegisterBytes) - 1 do
      begin
        Word_ := Word_ shr 8;
        if Done + LongWord(Lane) < Length then
          Word_ := Word_ or (LongWord(Buffer[Done + LongWord(Lane)]) shl (8 * (Bus.DataRegisterBytes - 1)));
      end;
      WriteBsc(Bus, BscDataIn + Index * 4, Word_);
      Inc(Done, Bus.DataRegisterBytes);
      Inc(Index);
    end;
  end;
  Result := SendCommand(Bus, Command);
  if Result <> 0 then
    Exit;
  if Command in [BscRead, BscReadNoAcknowledge] then
  begin
    Done := 0;
    Index := 0;
    while Done < Length do
    begin
      Word_ := ReadBsc(Bus, BscDataOut + Index * 4);
      Byte_ := 0;
      while (Byte_ < Bus.DataRegisterBytes) and (Byte_ + Done < Length) do
      begin
        Buffer[Done + Byte_] := Word_ and $FF;
        Word_ := Word_ shr 8;
        Inc(Byte_);
      end;
      Inc(Done, Bus.DataRegisterBytes);
      Inc(Index);
    end;
  end;
end;

function WriteDataByte(var Bus: TBscBus; Value: Byte; NakExpected: Boolean): LongInt;
begin
  WriteBsc(Bus, BscCount, 1);
  WriteBsc(Bus, BscDataIn, Value);
  if NakExpected then
    Result := SendCommand(Bus, BscWrite)
  else
    Result := SendCommand(Bus, BscWriteNoAcknowledge);
end;

function SendAddress(var Bus: TBscBus; const Message: TI2cMessage): LongInt;
var
  Address: Byte;
begin
  Result := 0;
  if (Message.Flags and I2cMessageTenBit) <> 0 then
  begin
    { i2c_10bit_addr_hi_from_msg without the read bit, then the low byte. }
    Address := ($F0 or ((Message.Address shr 7) and $06)) and not I2cMessageRead;
    WriteBsc(Bus, BscChipAddress, Address);
    if WriteDataByte(Bus, Message.Address and $FF, False) < 0 then
      Exit(BscErrorNoAcknowledge);
    if (Message.Flags and I2cMessageRead) <> 0 then
    begin
      SetStartStop(Bus, EnableRestart or EnableNoStop);
      Address := $F0 or ((Message.Address shr 7) and $06) or (Message.Flags and I2cMessageRead);
      if WriteDataByte(Bus, Address, False) < 0 then
        Exit(BscErrorNoAcknowledge);
    end;
  end
  else
  begin
    Address := ((Message.Address and $7F) shl 1) or (Message.Flags and I2cMessageRead);
    WriteBsc(Bus, BscChipAddress, Address);
  end;
end;

procedure InitializeBscBus(out Bus: TBscBus; const Access: TBscAccess; Hertz, DataRegisterBytes: LongWord);
var
  Index: LongInt;
begin
  ZeroMemory(@Bus, SizeOf(Bus));
  Bus.Access := Access;
  Bus.Hertz := Hertz;
  Bus.DataRegisterBytes := DataRegisterBytes;
  SetInterrupt(Bus, False);
  { brcmstb_i2c_set_bsc_reg_defaults. }
  if DataRegisterBytes = 4 then
    Bus.ControlHigh := ControlHighDataRegisterSize
  else
    Bus.ControlHigh := Bus.ControlHigh and not ControlHighDataRegisterSize;
  WriteBsc(Bus, BscControlHigh, Bus.ControlHigh);
  for Index := 0 to High(BscSpeeds) do
    if BscSpeeds[Index].Hertz = Hertz then
    begin
      Bus.Control := Bus.Control and not (ControlSclSelectMask or ControlDivideClock);
      Bus.Control := Bus.Control or BscSpeeds[Index].SclMask or BscSpeeds[Index].DivideMask;
      WriteBsc(Bus, BscControl, Bus.Control);
      Bus.SpeedSet := True;
      Break;
    end;
  if not Bus.SpeedSet then
    Bus.LeftHertz := BscSpeeds[(ReadBsc(Bus, BscControl) and ControlSclSelectMask) shr ControlSclSelectShift].Hertz;
end;

function TransferBsc(var Bus: TBscBus; Messages: PI2cMessage; Count: LongInt): LongInt;
var
  Index: LongInt;
  Message: PI2cMessage;
  Remaining: LongWord;
  Buffer: PByte;
  Chunk: LongWord;
  Largest: LongWord;
  Condition: LongWord;
  MessageCondition: LongWord;
begin
  Result := 0;
  Largest := DataRegisters * Bus.DataRegisterBytes;
  for Index := 0 to Count - 1 do
  begin
    Message := @Messages[Index];
    Remaining := Message^.Length;
    Buffer := Message^.Buffer;
    if (Index < Count - 1) and ((Messages[Index + 1].Flags and I2cMessageNoStart) <> 0) then
      Condition := LongWord($FFFFFFFF) xor ConditionStartStop
    else
      Condition := EnableRestart or EnableNoStop;
    SetStartStop(Bus, Condition);
    if (Message^.Flags and I2cMessageNoStart) = 0 then
    begin
      Result := SendAddress(Bus, Message^);
      if Result < 0 then
        Exit;
    end;
    MessageCondition := Condition;
    while Remaining > 0 do
    begin
      Chunk := Remaining;
      if Chunk > Largest then
        Chunk := Largest;
      if Remaining <= Largest then
      begin
        if Index = Count - 1 then
          MessageCondition := MessageCondition and not (EnableRestart or EnableNoStop)
        else
          MessageCondition := Condition;
      end
      else
        MessageCondition := (MessageCondition and not EnableRestart) or EnableNoStop;
      SetStartStop(Bus, MessageCondition);
      Result := TransferData(Bus, Buffer, Chunk, Message^);
      if Result < 0 then
        Exit;
      Dec(Remaining, Chunk);
      Inc(Buffer, Chunk);
      MessageCondition := EnableNoStart or EnableNoStop;
    end;
  end;
  Result := Count;
end;

{ --- DDC and SCDC ------------------------------------------------------------ }

function ReadDdcEdidBlock(var Bus: TBscBus; Block: LongWord; Buffer: PByte; Length: LongWord): LongInt;
var
  Start: Byte;
  Segment: Byte;
  Transfers: LongInt;
  Retries: LongInt;
  Messages: array[0..2] of TI2cMessage;
  Status: LongInt;
begin
  Start := Byte(Block * 128);
  Segment := Byte(Block shr 1);
  if Segment <> 0 then
    Transfers := 3
  else
    Transfers := 2;
  Retries := 5;
  repeat
    Messages[0].Address := DdcSegmentAddress;
    Messages[0].Flags := 0;
    Messages[0].Length := 1;
    Messages[0].Buffer := @Segment;
    Messages[1].Address := DdcAddress;
    Messages[1].Flags := 0;
    Messages[1].Length := 1;
    Messages[1].Buffer := @Start;
    Messages[2].Address := DdcAddress;
    Messages[2].Flags := I2cMessageRead;
    Messages[2].Length := Length;
    Messages[2].Buffer := Buffer;
    Status := TransferBsc(Bus, @Messages[3 - Transfers], Transfers);
    Dec(Retries);
  until (Status = Transfers) or (Retries = 0);
  if Status = Transfers then
    Result := 0
  else
    Result := -1;
end;

function ReadScdc(var Bus: TBscBus; Offset: Byte; Buffer: PByte; Size: LongWord): LongInt;
var
  Messages: array[0..1] of TI2cMessage;
begin
  Messages[0].Address := ScdcAddress;
  Messages[0].Flags := 0;
  Messages[0].Length := 1;
  Messages[0].Buffer := @Offset;
  Messages[1].Address := ScdcAddress;
  Messages[1].Flags := I2cMessageRead;
  Messages[1].Length := Size;
  Messages[1].Buffer := Buffer;
  Result := TransferBsc(Bus, @Messages[0], 2);
  if Result < 0 then
    Exit;
  if Result <> 2 then
    Exit(BscErrorProtocol);
  Result := 0;
end;

function WriteScdc(var Bus: TBscBus; Offset: Byte; Buffer: PByte; Size: LongWord): LongInt;
var
  Message: TI2cMessage;
  Data: array[0..31] of Byte;
begin
  if Size > High(Data) then
    Exit(BscErrorInvalid);
  Data[0] := Offset;
  if Size > 0 then
    CopyMemory(@Data[1], Buffer, Size);
  Message.Address := ScdcAddress;
  Message.Flags := 0;
  Message.Length := 1 + Size;
  Message.Buffer := @Data[0];
  Result := TransferBsc(Bus, @Message, 1);
  if Result < 0 then
    Exit;
  if Result <> 1 then
    Exit(BscErrorProtocol);
  Result := 0;
end;

function UpdateScdcConfig(var Bus: TBscBus; Bit: Byte; Enable: Boolean): Boolean;
var
  Config: Byte;
begin
  Config := 0;
  if ReadScdc(Bus, ScdcTmdsConfig, @Config, 1) < 0 then
    Exit(False);
  if Enable then
    Config := Config or Bit
  else
    Config := Config and not Bit;
  Result := WriteScdc(Bus, ScdcTmdsConfig, @Config, 1) >= 0;
end;

function SetScdcScrambling(var Bus: TBscBus; Enable: Boolean): Boolean;
begin
  Result := UpdateScdcConfig(Bus, ScdcScramblingEnable, Enable);
end;

function SetScdcHighClockRatio(var Bus: TBscBus; Enable: Boolean): Boolean;
begin
  Result := UpdateScdcConfig(Bus, ScdcTmdsBitClockRatioBy40, Enable);
end;

function ScdcScramblingActive(var Bus: TBscBus): Boolean;
var
  Status: Byte;
begin
  Status := 0;
  if ReadScdc(Bus, ScdcScramblerStatus, @Status, 1) < 0 then
    Exit(False);
  Result := (Status and ScdcScramblingStatus) <> 0;
end;

end.
