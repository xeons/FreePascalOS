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
  The SMBus host of Intel's I/O controller hubs and PCHs (82801 and on:
  Linux's i2c-i801, whose behaviour this follows): one transaction at a
  time through the host registers, polled.

  Before a transaction the host must not be busy and its old status
  flags are cleared (i801_check_pre). The address register takes the
  7-bit address and the read bit, the command register the command
  byte, the data registers a byte or word; starting is the protocol
  in the control register with START. The host then sets INTR, or an
  error: FAILED (killed: EIO), DEV_ERR (no answer: ENXIO), BUS_ERR
  (arbitration lost: EAGAIN, retried up to three times as the core
  does for the adapter's retries). Waiting polls every 250 us or so for
  up to 200 ms (the adapter's timeout); one that runs out kills the
  transaction (i801_check_post). After each one INUSE_STS and the
  status flags are written back.

  Blocks: with the 32-byte block buffer (ICH4 and later, AUXCTL's E32B)
  an SMBus block read or write moves at once; otherwise, and for I2C
  block reads and writes always, byte by byte, each byte acknowledged
  by writing BYTE_DONE, LAST_BYTE set before the last of a read, the
  block read's count taken from DAT0 after the first byte. An I2C block
  read puts its command in DAT1 (ICH5 datasheet) and sets the read bit
  only when SPD write disable is on; an I2C block write sets I2C_EN in
  the host configuration for its duration.

  No interrupt (Linux uses the PCI interrupt where it can: the
  completion here is polled, which Linux also does without one), no
  PEC, no Host Notify, and no arbitration with AML that uses the
  registers through an operation region (Linux's acpi_reserved).

  Register access goes through TI801Access so tools/I2cDriverReplayTest
  runs this against a modelled host.
}
unit Drivers.I801SmbusTransactions;

{$mode objfpc}
{$pointermath on}

interface

uses
  Abi.SystemCalls;

const
  { Host registers (offsets in the SMBus I/O or memory range). }
  I801HostStatus = 0;
  I801HostControl = 2;
  I801HostCommand = 3;
  I801HostAddress = 4;
  I801HostData0 = 5;
  I801HostData1 = 6;
  I801BlockData = 7;
  I801AuxiliaryStatus = 12;
  I801AuxiliaryControl = 13;
  { PCI configuration: the host configuration register. }
  I801HostConfiguration = $40;
  I801HostConfigurationEnable = $01;
  I801HostConfigurationSmi = $02;
  I801HostConfigurationI2c = $04;
  I801HostConfigurationSpdWriteDisable = $10;

  I801AuxiliaryCrc = $01;
  I801AuxiliaryBlockBuffer = $02;

  I801CommandQuick = $00;
  I801CommandByte = $04;
  I801CommandByteData = $08;
  I801CommandWordData = $0C;
  I801CommandProcessCall = $10;
  I801CommandBlockData = $14;
  I801CommandI2cBlockData = $18;
  I801CommandBlockProcessCall = $1C;

  I801ControlKill = $02;
  I801ControlLastByte = $20;
  I801ControlStart = $40;

  I801StatusByteDone = $80;
  I801StatusInUse = $40;
  I801StatusAlert = $20;
  I801StatusFailed = $10;
  I801StatusBusError = $08;
  I801StatusDeviceError = $04;
  I801StatusInterrupt = $02;
  I801StatusBusy = $01;
  I801StatusErrors = I801StatusFailed or I801StatusBusError or I801StatusDeviceError;
  I801StatusFlags = I801StatusByteDone or I801StatusInterrupt or I801StatusErrors;

  { Linux's driver data feature bits. }
  I801FeatureBlockBuffer = $0002;
  I801FeatureBlockProcessCall = $0004;
  I801FeatureI2cBlockRead = $0008;
  I801FeaturesIch4 = I801FeatureBlockBuffer;
  I801FeaturesIch5 = I801FeaturesIch4 or I801FeatureBlockProcessCall or I801FeatureI2cBlockRead;

  I801TimeoutMilliseconds = 200;
  I801Retries = 3;

type
  TI801Access = record
    Context: Pointer;
    Read: function(Context: Pointer; Offset: LongWord): Byte;
    Write: procedure(Context: Pointer; Offset: LongWord; Value: Byte);
    ReadConfiguration: function(Context: Pointer; Offset: LongWord): Byte;
    WriteConfiguration: procedure(Context: Pointer; Offset: LongWord; Value: Byte);
    { Lets about 250 us pass. }
    Pause: procedure(Context: Pointer);
    { Milliseconds since some start. }
    Now: function(Context: Pointer): QWord;
  end;

  TI801Host = record
    Access: TI801Access;
    Features: LongWord;
    OriginalConfiguration: Byte;
    OriginalControl: Byte;
    { Counted for the drivers listing. }
    Transactions: QWord;
    Killed: QWord;
  end;

{ Takes the host over (i801_probe's register part): the host enabled,
  SMBus timing, special modes off. }
procedure SetUpI801Host(var Host: TI801Host);
{ Gives it back as it was (i801_restore_regs). }
procedure RestoreI801Host(var Host: TI801Host);
{ What the host can carry out (DriverI2cFunction*), Linux's i801_func. }
function I801Functionality(constref Host: TI801Host): LongWord;
{ One SMBus transaction (Abi.Drivers.inc's protocols and data layout:
  Io.I2cSmbus), retried on arbitration lost; an Abi error. Waits. }
function I801Transaction(var Host: TI801Host; Address: Byte; Protocol: LongWord; IsRead: Boolean; Command: Byte;
  Data: PByte; var DataLength: LongWord): LongInt;

implementation

procedure WriteRegister(var Host: TI801Host; Offset: LongWord; Value: Byte);
begin
  Host.Access.Write(Host.Access.Context, Offset, Value);
end;

function ReadRegister(var Host: TI801Host; Offset: LongWord): Byte;
begin
  Result := Host.Access.Read(Host.Access.Context, Offset);
end;

procedure SetUpI801Host(var Host: TI801Host);
var
  Configuration: Byte;
begin
  Host.OriginalConfiguration := Host.Access.ReadConfiguration(Host.Access.Context, I801HostConfiguration);
  Configuration := (Host.OriginalConfiguration and not I801HostConfigurationI2c) or I801HostConfigurationEnable;
  Host.Access.WriteConfiguration(Host.Access.Context, I801HostConfiguration, Configuration);
  if (Host.Features and I801FeatureBlockBuffer) <> 0 then
    WriteRegister(Host, I801AuxiliaryControl, ReadRegister(Host, I801AuxiliaryControl) and
      not (I801AuxiliaryCrc or I801AuxiliaryBlockBuffer));
  Host.OriginalControl := ReadRegister(Host, I801HostControl) and not I801ControlKill;
end;

procedure RestoreI801Host(var Host: TI801Host);
begin
  WriteRegister(Host, I801HostControl, Host.OriginalControl);
  Host.Access.WriteConfiguration(Host.Access.Context, I801HostConfiguration, Host.OriginalConfiguration);
end;

function I801Functionality(constref Host: TI801Host): LongWord;
begin
  Result := DriverI2cFunctionSmbusQuick or DriverI2cFunctionSmbusByte or DriverI2cFunctionSmbusByteData or
    DriverI2cFunctionSmbusWordData or DriverI2cFunctionSmbusProcessCall or DriverI2cFunctionSmbusBlockData or
    DriverI2cFunctionSmbusWriteI2cBlock;
  if (Host.Features and I801FeatureBlockProcessCall) <> 0 then
    Result := Result or DriverI2cFunctionSmbusBlockProcessCall;
  if (Host.Features and I801FeatureI2cBlockRead) <> 0 then
    Result := Result or DriverI2cFunctionSmbusReadI2cBlock;
end;

{ --- Waiting ---------------------------------------------------------------- }

{ BUSY clear and INTR or an error set: the error flags (0: done); -1 on
  the timeout (i801_wait_intr). }
function WaitForInterrupt(var Host: TI801Host): LongInt;
var
  Deadline: QWord;
  Status: Byte;
begin
  Deadline := Host.Access.Now(Host.Access.Context) + I801TimeoutMilliseconds;
  repeat
    Status := ReadRegister(Host, I801HostStatus);
    if ((Status and I801StatusBusy) = 0) and ((Status and (I801StatusErrors or I801StatusInterrupt)) <> 0) then
      Exit(Status and I801StatusErrors);
    Host.Access.Pause(Host.Access.Context);
  until Host.Access.Now(Host.Access.Context) > Deadline;
  Result := -1;
end;

{ BYTE_DONE or an error (i801_wait_byte_done). I801StatusInterrupt: the
  host finished instead, not busy, its last byte in BLKDAT (QEMU's ICH9
  ends an I2C block read at the BYTE_DONE written once LAST_BYTE is set,
  a byte before the hardware; the caller takes that only for the last
  byte). }
function WaitForByte(var Host: TI801Host): LongInt;
var
  Deadline: QWord;
  Status: Byte;
begin
  Deadline := Host.Access.Now(Host.Access.Context) + I801TimeoutMilliseconds;
  repeat
    Status := ReadRegister(Host, I801HostStatus);
    if (Status and (I801StatusErrors or I801StatusByteDone)) <> 0 then
      Exit(Status and I801StatusErrors);
    if (Status and (I801StatusInterrupt or I801StatusBusy)) = I801StatusInterrupt then
      Exit(I801StatusInterrupt);
    Host.Access.Pause(Host.Access.Context);
  until Host.Access.Now(Host.Access.Context) > Deadline;
  Result := -1;
end;

{ i801_check_pre. }
function CheckBefore(var Host: TI801Host): LongInt;
var
  Status: Byte;
begin
  Status := ReadRegister(Host, I801HostStatus);
  if (Status and I801StatusBusy) <> 0 then
    Exit(ErrorBusy);
  Status := Status and I801StatusFlags;
  if Status <> 0 then
    WriteRegister(Host, I801HostStatus, Status);
  Result := ErrorNone;
end;

{ i801_check_post: Status the error flags, -1 for a timeout, or an Abi
  error already (a negative of one). }
function CheckAfter(var Host: TI801Host; Status: LongInt): LongInt;
begin
  if Status = -1 then
  begin
    { Try to stop it. }
    WriteRegister(Host, I801HostControl, I801ControlKill);
    WaitForInterrupt(Host);
    WriteRegister(Host, I801HostControl, 0);
    Inc(Host.Killed);
    Exit(ErrorTimedOut);
  end;
  if Status < -1 then
    Exit(-Status);
  Result := ErrorNone;
  if (Status and I801StatusFailed) <> 0 then
    Result := ErrorIo;
  if (Status and I801StatusDeviceError) <> 0 then
    Result := ErrorNoSuchAddress;
  if (Status and I801StatusBusError) <> 0 then
    Result := ErrorWouldBlock;
end;

function Start(var Host: TI801Host; Command: Byte): LongInt;
begin
  WriteRegister(Host, I801HostControl, Command or I801ControlStart);
  Result := WaitForInterrupt(Host);
end;

procedure SetAddress(var Host: TI801Host; Address: Byte; IsRead: Boolean);
begin
  if IsRead then
    WriteRegister(Host, I801HostAddress, Byte(Address shl 1) or 1)
  else
    WriteRegister(Host, I801HostAddress, Byte(Address shl 1));
end;

{ --- Transactions ------------------------------------------------------------ }

{ i801_simple_transaction. }
function SimpleTransaction(var Host: TI801Host; Address: Byte; Protocol: LongWord; IsRead: Boolean; Command: Byte;
  Data: PByte; var DataLength: LongWord): LongInt;
var
  Code: Byte;
  Status: LongInt;
begin
  case Protocol of
    DriverSmbusQuick:
      begin
        SetAddress(Host, Address, IsRead);
        Code := I801CommandQuick;
      end;
    DriverSmbusByte:
      begin
        SetAddress(Host, Address, IsRead);
        if not IsRead then
          WriteRegister(Host, I801HostCommand, Data[0]);
        Code := I801CommandByte;
      end;
    DriverSmbusByteData:
      begin
        SetAddress(Host, Address, IsRead);
        if not IsRead then
          WriteRegister(Host, I801HostData0, Data[0]);
        WriteRegister(Host, I801HostCommand, Command);
        Code := I801CommandByteData;
      end;
    DriverSmbusWordData:
      begin
        SetAddress(Host, Address, IsRead);
        if not IsRead then
        begin
          WriteRegister(Host, I801HostData0, Data[0]);
          WriteRegister(Host, I801HostData1, Data[1]);
        end;
        WriteRegister(Host, I801HostCommand, Command);
        Code := I801CommandWordData;
      end;
    DriverSmbusProcessCall:
      begin
        SetAddress(Host, Address, False);
        WriteRegister(Host, I801HostData0, Data[0]);
        WriteRegister(Host, I801HostData1, Data[1]);
        WriteRegister(Host, I801HostCommand, Command);
        IsRead := True;
        Code := I801CommandProcessCall;
      end;
  else
    Exit(-ErrorUnsupported);
  end;
  Status := Start(Host, Code);
  DataLength := 0;
  if (Status <> 0) or not IsRead then
    Exit(Status);
  case Protocol of
    DriverSmbusByte, DriverSmbusByteData:
      begin
        Data[0] := ReadRegister(Host, I801HostData0);
        DataLength := 1;
      end;
    DriverSmbusWordData, DriverSmbusProcessCall:
      begin
        Data[0] := ReadRegister(Host, I801HostData0);
        Data[1] := ReadRegister(Host, I801HostData1);
        DataLength := 2;
      end;
  end;
  Result := 0;
end;

{ The block buffer's count register, checked; -ErrorProtocol outside 1
  to 32. }
function BlockLength(var Host: TI801Host): LongInt;
begin
  Result := ReadRegister(Host, I801HostData0);
  if (Result < 1) or (Result > DriverSmbusBlockMaximum) then
    Result := -ErrorProtocol;
end;

{ i801_block_transaction_by_block: through the 32-byte buffer. }
function BlockByBlock(var Host: TI801Host; Protocol: LongWord; IsRead: Boolean; Data: PByte;
  var DataLength: LongWord): LongInt;
var
  Code: Byte;
  Count: LongInt;
  Index: LongInt;
begin
  if Protocol = DriverSmbusBlockProcessCall then
    Code := I801CommandBlockProcessCall
  else
    Code := I801CommandBlockData;
  WriteRegister(Host, I801AuxiliaryControl, ReadRegister(Host, I801AuxiliaryControl) or I801AuxiliaryBlockBuffer);
  if not IsRead or (Protocol = DriverSmbusBlockProcessCall) then
  begin
    Count := Data[0];
    WriteRegister(Host, I801HostData0, Byte(Count));
    { Reading the control register resets the buffer's index. }
    ReadRegister(Host, I801HostControl);
    for Index := 1 to Count do
      WriteRegister(Host, I801BlockData, Data[Index]);
  end;
  Result := Start(Host, Code);
  DataLength := 0;
  if (Result = 0) and (IsRead or (Protocol = DriverSmbusBlockProcessCall)) then
  begin
    Count := BlockLength(Host);
    if Count < 0 then
      Result := Count
    else
    begin
      Data[0] := Byte(Count);
      ReadRegister(Host, I801HostControl);
      for Index := 1 to Count do
        Data[Index] := ReadRegister(Host, I801BlockData);
      DataLength := LongWord(Count) + 1;
    end;
  end;
  WriteRegister(Host, I801AuxiliaryControl, ReadRegister(Host, I801AuxiliaryControl) and not I801AuxiliaryBlockBuffer);
end;

{ i801_block_transaction_byte_by_byte, polled. Count: the bytes wanted
  or written; 0 for an SMBus block read (taken from DAT0 after the first
  byte). }
function BlockByteByByte(var Host: TI801Host; Protocol: LongWord; IsRead: Boolean; Data: PByte;
  var DataLength: LongWord): LongInt;
var
  Code: Byte;
  Count: LongInt;
  Index: LongInt;
  CountFromDevice: Boolean;
begin
  if Protocol = DriverSmbusBlockProcessCall then
    Exit(-ErrorUnsupported);
  CountFromDevice := IsRead and (Protocol = DriverSmbusBlockData);
  if CountFromDevice then
    Count := DriverSmbusBlockMaximum + 1
  else
    Count := Data[0];
  if not IsRead then
  begin
    WriteRegister(Host, I801HostData0, Byte(Count));
    WriteRegister(Host, I801BlockData, Data[1]);
  end;
  if (Protocol = DriverSmbusI2cBlockData) and IsRead then
    Code := I801CommandI2cBlockData
  else
    Code := I801CommandBlockData;
  if (Count = 1) and IsRead then
    Code := Code or I801ControlLastByte;
  WriteRegister(Host, I801HostControl, Code or I801ControlStart);
  Index := 1;
  while Index <= Count do
  begin
    Result := WaitForByte(Host);
    if (Result = I801StatusInterrupt) and IsRead and (Index = Count) and not CountFromDevice then
    begin
      { Finished early (QEMU): the last byte is waiting. }
      Data[Index] := ReadRegister(Host, I801BlockData);
      DataLength := LongWord(Count) + 1;
      Exit(0);
    end;
    if Result = I801StatusInterrupt then
      Exit(-ErrorProtocol);
    if Result <> 0 then
      Exit;
    if CountFromDevice and (Index = 1) then
    begin
      Count := BlockLength(Host);
      if Count < 0 then
      begin
        { Recover: let the host finish. }
        while (ReadRegister(Host, I801HostStatus) and I801StatusBusy) <> 0 do
          WriteRegister(Host, I801HostStatus, I801StatusByteDone);
        WriteRegister(Host, I801HostStatus, I801StatusInterrupt);
        Exit(Count);
      end;
      Data[0] := Byte(Count);
    end;
    if IsRead then
    begin
      Data[Index] := ReadRegister(Host, I801BlockData);
      if Index = Count - 1 then
        WriteRegister(Host, I801HostControl, Code or I801ControlLastByte);
    end
    else if Index + 1 <= Count then
      WriteRegister(Host, I801BlockData, Data[Index + 1]);
    { BLOCK_DATA ready for the next byte. }
    WriteRegister(Host, I801HostStatus, I801StatusByteDone);
    Inc(Index);
  end;
  Result := WaitForInterrupt(Host);
  if (Result = 0) and IsRead then
    DataLength := LongWord(Count) + 1;
end;

{ i801_smbus_block_transaction. }
function SmbusBlock(var Host: TI801Host; Address: Byte; Protocol: LongWord; IsRead: Boolean; Command: Byte;
  Data: PByte; var DataLength: LongWord): LongInt;
begin
  if Protocol = DriverSmbusBlockProcessCall then
    SetAddress(Host, Address, False)
  else
    SetAddress(Host, Address, IsRead);
  WriteRegister(Host, I801HostCommand, Command);
  if (Host.Features and I801FeatureBlockBuffer) <> 0 then
    Result := BlockByBlock(Host, Protocol, IsRead, Data, DataLength)
  else
    Result := BlockByteByByte(Host, Protocol, IsRead, Data, DataLength);
end;

{ i801_i2c_block_transaction. }
function I2cBlock(var Host: TI801Host; Address: Byte; IsRead: Boolean; Command: Byte; Data: PByte;
  var DataLength: LongWord): LongInt;
var
  Configuration: Byte;
begin
  SetAddress(Host, Address, IsRead and ((Host.OriginalConfiguration and I801HostConfigurationSpdWriteDisable) <> 0));
  { The ICH5 datasheet: DAT1 is the command of a read. }
  if IsRead then
    WriteRegister(Host, I801HostData1, Command)
  else
    WriteRegister(Host, I801HostCommand, Command);
  Configuration := 0;
  if not IsRead then
  begin
    Configuration := Host.Access.ReadConfiguration(Host.Access.Context, I801HostConfiguration);
    Host.Access.WriteConfiguration(Host.Access.Context, I801HostConfiguration,
      Configuration or I801HostConfigurationI2c);
  end
  else if (Host.Features and I801FeatureI2cBlockRead) = 0 then
    Exit(-ErrorUnsupported);
  Result := BlockByteByByte(Host, DriverSmbusI2cBlockData, IsRead, Data, DataLength);
  if not IsRead then
    Host.Access.WriteConfiguration(Host.Access.Context, I801HostConfiguration, Configuration);
end;

function OneTransaction(var Host: TI801Host; Address: Byte; Protocol: LongWord; IsRead: Boolean; Command: Byte;
  Data: PByte; var DataLength: LongWord): LongInt;
var
  Status: LongInt;
begin
  Result := CheckBefore(Host);
  if Result <> ErrorNone then
    Exit;
  { No PEC: CRC off. }
  if (Host.Features and I801FeatureBlockBuffer) <> 0 then
    WriteRegister(Host, I801AuxiliaryControl, ReadRegister(Host, I801AuxiliaryControl) and not I801AuxiliaryCrc);
  case Protocol of
    DriverSmbusBlockData, DriverSmbusBlockProcessCall:
      Status := SmbusBlock(Host, Address, Protocol, IsRead, Command, Data, DataLength);
    DriverSmbusI2cBlockData:
      Status := I2cBlock(Host, Address, IsRead, Command, Data, DataLength);
  else
    Status := SimpleTransaction(Host, Address, Protocol, IsRead, Command, Data, DataLength);
  end;
  Result := CheckAfter(Host, Status);
  { Unlocked for the firmware, flags cleared. }
  WriteRegister(Host, I801HostStatus, I801StatusInUse or I801StatusFlags);
  Inc(Host.Transactions);
end;

function I801Transaction(var Host: TI801Host; Address: Byte; Protocol: LongWord; IsRead: Boolean; Command: Byte;
  Data: PByte; var DataLength: LongWord): LongInt;
var
  Attempt: LongInt;
  Given: LongWord;
begin
  Given := DataLength;
  Attempt := 0;
  repeat
    DataLength := Given;
    Result := OneTransaction(Host, Address, Protocol, IsRead, Command, Data, DataLength);
    Inc(Attempt);
  until (Result <> ErrorWouldBlock) or (Attempt > I801Retries);
  if Result <> ErrorNone then
    DataLength := 0;
end;

end.
