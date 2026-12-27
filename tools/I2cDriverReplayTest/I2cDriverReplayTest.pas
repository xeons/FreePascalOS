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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  The U4 user-mode drivers' pure parts on the host
  (docs/architecture/driver-framework-user-mode-u4.md): SMBus emulation
  over plain I2C transfers (Io.I2cSmbus), the i801 SMBus host's
  transactions on a modelled ICH9 (Drivers.I801SmbusTransactions), the
  PIIX4 and SB800 hosts' on a modelled host and FCH (semaphore, port
  selection, IMC; Drivers.Piix4SmbusHost), the
  I2C grant policy (Relay.I2cPolicy), at24 on modelled EEPROMs through
  each access ladder with retries (Linux's at24 and regmap-i2c), the
  manifests' I2C keys, and hid-sensor-hub on the Framework 16's sensor
  hub descriptor over a modelled HID collection.
}
program I2cDriverReplayTest;

{$mode objfpc}{$H+}

uses
  SysUtils,
  Classes,
  Abi.SystemCalls,
  TestChecks,
  Driver.Objects,
  Driver.Bus,
  Driver.I2cBus,
  Driver.I2cReplay,
  Driver.HidBus,
  Driver.Manifest,
  Io.I2cSmbus,
  Drivers.I801SmbusTransactions,
  Drivers.Piix4SmbusHost,
  Relay.I2cPolicy,
  At24.Chips,
  At24.Driver,
  HidSensorHub.Driver,
  UsbDriverHarness;

const
  FrameworkSensorHubDescriptor: array[0..295] of Byte = (
    $05, $20, $09, $41, $A1, $00, $85, $03, $05, $20, $0A, $09, $03, $15, $00, $25,
    $02, $75, $08, $95, $01, $A1, $02, $0A, $30, $08, $0A, $31, $08, $0A, $32, $08,
    $B1, $00, $C0, $0A, $16, $03, $15, $00, $25, $05, $75, $08, $95, $01, $A1, $02,
    $0A, $40, $08, $0A, $41, $08, $0A, $42, $08, $0A, $43, $08, $0A, $44, $08, $0A,
    $45, $08, $B1, $00, $C0, $0A, $19, $03, $15, $00, $25, $05, $75, $08, $95, $01,
    $A1, $02, $0A, $50, $08, $0A, $51, $08, $0A, $52, $08, $0A, $53, $08, $0A, $54,
    $08, $0A, $55, $08, $B1, $00, $C0, $0A, $01, $02, $15, $00, $25, $06, $75, $08,
    $95, $01, $A1, $02, $0A, $00, $08, $0A, $01, $08, $0A, $02, $08, $0A, $03, $08,
    $0A, $04, $08, $0A, $05, $08, $0A, $06, $08, $B1, $00, $C0, $0A, $0E, $03, $15,
    $00, $27, $FF, $FF, $FF, $FF, $75, $20, $95, $01, $55, $00, $B1, $02, $0A, $D1,
    $E4, $15, $00, $26, $10, $27, $75, $10, $95, $01, $55, $0E, $B1, $02, $0A, $D1,
    $24, $15, $00, $26, $FF, $FF, $75, $10, $95, $01, $55, $00, $B1, $02, $0A, $D1,
    $34, $15, $00, $26, $FF, $FF, $75, $10, $95, $01, $55, $00, $B1, $02, $05, $20,
    $0A, $01, $02, $15, $00, $25, $06, $75, $08, $95, $01, $A1, $02, $0A, $00, $08,
    $0A, $01, $08, $0A, $02, $08, $0A, $03, $08, $0A, $04, $08, $0A, $05, $08, $0A,
    $06, $08, $81, $00, $C0, $0A, $02, $02, $15, $00, $25, $05, $75, $08, $95, $01,
    $A1, $02, $0A, $10, $08, $0A, $11, $08, $0A, $12, $08, $0A, $13, $08, $0A, $14,
    $08, $0A, $15, $08, $81, $00, $C0, $0A, $D1, $04, $15, $00, $26, $FF, $FF, $55,
    $00, $75, $10, $95, $01, $81, $02, $C0);

{ --- SMBus emulation ---------------------------------------------------------- }

procedure TestSmbusEmulation;
var
  Plan: TSmbusEmulation;
  Data: array[0..SmbusDataCapacity] of Byte;
  Read: array[0..SmbusDataCapacity] of Byte;
  Length: LongWord;
begin
  Check((EmulatedSmbusFunctionality and DriverI2cFunctionI2c) <> 0, 'emulation: plain transfers');
  Check((EmulatedSmbusFunctionality and DriverI2cFunctionSmbusReadI2cBlock) <> 0, 'emulation: I2C block reads');
  FillChar(Data, SizeOf(Data), 0);
  Check(PlanEmulatedSmbus(DriverSmbusByteData, True, $10, @Data[0], 0, Plan) = ErrorNone, 'byte data read planned');
  Check((Plan.WriteLength = 1) and (Plan.Write[0] = $10) and (Plan.ReadLength = 1),
    'byte data read: the command written, one byte read');
  Data[0] := $5A;
  Check(PlanEmulatedSmbus(DriverSmbusByteData, False, $10, @Data[0], 1, Plan) = ErrorNone, 'byte data write planned');
  Check((Plan.WriteLength = 2) and (Plan.Write[1] = $5A) and (Plan.ReadLength = 0), 'byte data write: command, value');
  Data[0] := 8;
  Check(PlanEmulatedSmbus(DriverSmbusI2cBlockData, True, $20, @Data[0], 1, Plan) = ErrorNone, 'I2C block read planned');
  Check((Plan.WriteLength = 1) and (Plan.ReadLength = 8), 'I2C block read: eight bytes after the command');
  FillChar(Read, SizeOf(Read), $33);
  FinishEmulatedSmbus(DriverSmbusI2cBlockData, True, Plan, @Read[0], @Data[0], Length);
  Check((Length = 9) and (Data[0] = 8) and (Data[8] = $33), 'I2C block read: the count first, then the bytes');
  FinishEmulatedSmbus(DriverSmbusWordData, True, Plan, @Read[0], @Data[0], Length);
  Check(Length = 2, 'word data: two bytes');
  Data[0] := 0;
  Check(PlanEmulatedSmbus(DriverSmbusBlockData, False, 0, @Data[0], 1, Plan) <> ErrorNone, 'an empty block is refused');
  Data[0] := DriverSmbusBlockMaximum + 1;
  Check(SmbusInputLength(DriverSmbusBlockData, False, @Data[0], 40) = -1, 'a block past 32 bytes is refused');
  Check(SmbusFunctionOf(DriverSmbusI2cBlockData, True) = DriverI2cFunctionSmbusReadI2cBlock,
    'the function bit of an I2C block read');
end;

{ --- A modelled ICH9 SMBus host ------------------------------------------------ }

type
  TModelIch9 = record
    Registers: array[0..15] of Byte;
    Configuration: Byte;
    Eeprom: array[0..255] of Byte;
    Present: Byte;
    Pointer: Byte;
    LastSeen: Boolean;
    Stuck: Boolean;
    { As QEMU's ICH9: an I2C block read ends at the BYTE_DONE written
      once LAST_BYTE is set, the last byte left in BLKDAT. }
    EndsEarly: Boolean;
    Clock: QWord;
  end;
  PModelIch9 = ^TModelIch9;

procedure FinishCommand(Model: PModelIch9; Ok: Boolean);
begin
  if Ok then
    Model^.Registers[I801HostStatus] := Model^.Registers[I801HostStatus] or I801StatusInterrupt
  else
    Model^.Registers[I801HostStatus] := Model^.Registers[I801HostStatus] or I801StatusDeviceError;
end;

procedure StartCommand(Model: PModelIch9; Control: Byte);
var
  Address: Byte;
  IsRead: Boolean;
  Command: Byte;
begin
  if Model^.Stuck then
  begin
    Model^.Registers[I801HostStatus] := I801StatusBusy;
    Exit;
  end;
  Address := Model^.Registers[I801HostAddress] shr 1;
  IsRead := (Model^.Registers[I801HostAddress] and 1) <> 0;
  Command := Model^.Registers[I801HostCommand];
  if Address <> Model^.Present then
  begin
    FinishCommand(Model, False);
    Exit;
  end;
  case Control and $1C of
    I801CommandQuick:
      FinishCommand(Model, True);
    I801CommandByteData:
      begin
        if IsRead then
          Model^.Registers[I801HostData0] := Model^.Eeprom[Command]
        else
          Model^.Eeprom[Command] := Model^.Registers[I801HostData0];
        FinishCommand(Model, True);
      end;
    I801CommandWordData:
      begin
        Model^.Registers[I801HostData0] := Model^.Eeprom[Command];
        Model^.Registers[I801HostData1] := Model^.Eeprom[Byte(Command + 1)];
        FinishCommand(Model, True);
      end;
    I801CommandI2cBlockData:
      begin
        { A read's command is in DAT1 (the ICH5 datasheet). }
        Model^.Pointer := Model^.Registers[I801HostData1];
        Model^.LastSeen := (Control and I801ControlLastByte) <> 0;
        Model^.Registers[I801HostStatus] := Model^.Registers[I801HostStatus] or I801StatusByteDone;
      end;
  else
    FinishCommand(Model, False);
  end;
end;

function ModelRead(Context: Pointer; Offset: LongWord): Byte;
var
  Model: PModelIch9 absolute Context;
begin
  if Offset = I801BlockData then
    Exit(Model^.Eeprom[Model^.Pointer]);
  Result := Model^.Registers[Offset and 15];
end;

procedure ModelWrite(Context: Pointer; Offset: LongWord; Value: Byte);
var
  Model: PModelIch9 absolute Context;
begin
  case Offset of
    I801HostStatus:
      begin
        if ((Value and I801StatusByteDone) <> 0) and
           ((Model^.Registers[I801HostStatus] and I801StatusByteDone) <> 0) then
        begin
          Model^.Registers[I801HostStatus] := Model^.Registers[I801HostStatus] and not I801StatusByteDone;
          { The byte taken: the next, or the end after the last. }
          if Model^.EndsEarly and ((Model^.Registers[I801HostControl] and I801ControlLastByte) <> 0) and
             not Model^.LastSeen then
          begin
            Model^.Pointer := Byte(Model^.Pointer + 1);
            Model^.LastSeen := True;
            Model^.Registers[I801HostStatus] := Model^.Registers[I801HostStatus] or I801StatusInterrupt;
          end
          else if Model^.LastSeen then
            Model^.Registers[I801HostStatus] := Model^.Registers[I801HostStatus] or I801StatusInterrupt
          else
          begin
            Model^.Pointer := Byte(Model^.Pointer + 1);
            Model^.Registers[I801HostStatus] := Model^.Registers[I801HostStatus] or I801StatusByteDone;
            if (Model^.Registers[I801HostControl] and I801ControlLastByte) <> 0 then
              Model^.LastSeen := True;
          end;
          Value := Value and not I801StatusByteDone;
        end;
        { Write one to clear. }
        Model^.Registers[I801HostStatus] := Model^.Registers[I801HostStatus] and not (Value and I801StatusFlags);
      end;
    I801HostControl:
      begin
        Model^.Registers[I801HostControl] := Value and not I801ControlStart;
        if (Value and I801ControlKill) <> 0 then
        begin
          Model^.Stuck := False;
          Model^.Registers[I801HostStatus] := I801StatusFailed;
        end
        else if (Value and I801ControlStart) <> 0 then
          StartCommand(Model, Value);
      end;
  else
    Model^.Registers[Offset and 15] := Value;
  end;
end;

function ModelReadConfiguration(Context: Pointer; Offset: LongWord): Byte;
begin
  Result := PModelIch9(Context)^.Configuration;
end;

procedure ModelWriteConfiguration(Context: Pointer; Offset: LongWord; Value: Byte);
begin
  PModelIch9(Context)^.Configuration := Value;
end;

procedure ModelPause(Context: Pointer);
begin
  Inc(PModelIch9(Context)^.Clock);
end;

function ModelNow(Context: Pointer): QWord;
begin
  Result := PModelIch9(Context)^.Clock;
end;

procedure TestI801Host;
var
  Model: TModelIch9;
  Host: TI801Host;
  Data: array[0..SmbusDataCapacity] of Byte;
  Length: LongWord;
  Index: LongInt;
  Alike: Boolean;
begin
  Model := Default(TModelIch9);
  for Index := 0 to 255 do
    Model.Eeprom[Index] := Byte(Index xor $A5);
  Model.Present := $50;
  Model.Configuration := I801HostConfigurationEnable;
  Host := Default(TI801Host);
  Host.Access.Context := @Model;
  Host.Access.Read := @ModelRead;
  Host.Access.Write := @ModelWrite;
  Host.Access.ReadConfiguration := @ModelReadConfiguration;
  Host.Access.WriteConfiguration := @ModelWriteConfiguration;
  Host.Access.Pause := @ModelPause;
  Host.Access.Now := @ModelNow;
  Host.Features := I801FeaturesIch5;
  SetUpI801Host(Host);
  Check((I801Functionality(Host) and DriverI2cFunctionSmbusReadI2cBlock) <> 0, 'i801: ICH5 and later read I2C blocks');
  Check((I801Functionality(Host) and DriverI2cFunctionI2c) = 0, 'i801: no plain I2C transfers');

  Length := 0;
  Check(I801Transaction(Host, $50, DriverSmbusByteData, True, $10, @Data[0], Length) = ErrorNone,
    'i801: byte data read');
  Check((Length = 1) and (Data[0] = ($10 xor $A5)), 'i801: the byte at command 10');
  Data[0] := $5A;
  Length := 1;
  Check(I801Transaction(Host, $50, DriverSmbusByteData, False, $10, @Data[0], Length) = ErrorNone,
    'i801: byte data write');
  Check(Model.Eeprom[$10] = $5A, 'i801: the byte written');
  Length := 0;
  Check(I801Transaction(Host, $50, DriverSmbusWordData, True, $20, @Data[0], Length) = ErrorNone,
    'i801: word data read');
  Check((Length = 2) and (Data[0] = ($20 xor $A5)) and (Data[1] = ($21 xor $A5)), 'i801: the word, low byte first');

  Data[0] := 32;
  Length := 1;
  Check(I801Transaction(Host, $50, DriverSmbusI2cBlockData, True, $40, @Data[0], Length) = ErrorNone,
    'i801: I2C block read of 32 bytes');
  Alike := Length = 33;
  for Index := 1 to 32 do
    if Data[Index] <> Byte(($40 + Index - 1) xor $A5) then
      Alike := False;
  Check(Alike and (Data[0] = 32), 'i801: the 32 bytes byte by byte, the count first');
  Data[0] := 1;
  Length := 1;
  Check((I801Transaction(Host, $50, DriverSmbusI2cBlockData, True, $80, @Data[0], Length) = ErrorNone) and
    (Length = 2) and (Data[1] = ($80 xor $A5)), 'i801: a one-byte I2C block read (LAST_BYTE at the start)');

  Model.EndsEarly := True;
  Data[0] := 16;
  Length := 1;
  Check(I801Transaction(Host, $50, DriverSmbusI2cBlockData, True, $10, @Data[0], Length) = ErrorNone,
    'i801: an I2C block read on a host ending a byte early (QEMU)');
  Alike := Length = 17;
  for Index := 2 to 16 do
    if Data[Index] <> Byte(($10 + Index - 1) xor $A5) then
      Alike := False;
  Check(Alike and (Data[16] = ($1F xor $A5)), 'i801: all 16 bytes, the last from BLKDAT');
  Model.EndsEarly := False;

  Length := 0;
  Check(I801Transaction(Host, $51, DriverSmbusByteData, True, 0, @Data[0], Length) = ErrorNoSuchAddress,
    'i801: no device at the address: ErrorNoSuchAddress (Linux -ENXIO)');
  Model.Stuck := True;
  Length := 0;
  Check(I801Transaction(Host, $50, DriverSmbusByteData, True, 0, @Data[0], Length) = ErrorTimedOut,
    'i801: a host that never finishes times out');
  Check(Host.Killed >= 1, 'i801: and the transaction was killed');
  Length := 0;
  Check(I801Transaction(Host, $50, DriverSmbusByteData, True, $10, @Data[0], Length) = ErrorNone,
    'i801: the host works again after the kill');
  Check(I801Transaction(Host, $50, DriverSmbusQuick, False, 0, @Data[0], Length) = ErrorNone,
    'i801: a quick command');
  RestoreI801Host(Host);
end;

{ --- A modelled PIIX4 and SB800 SMBus host -------------------------------------- }

type
  TModelPiix4 = record
    Registers: array[0..15] of Byte;
    Eeprom: array[0..255] of Byte;
    Block: array[0..32] of Byte;
    BlockCount: Byte;
    BlockPointer: Integer;
    Present: Byte;
    BlockDevice: Byte;
    { The status a transaction leaves: 0 done (interrupt bit), else the
      error bits; BusyForever: the busy bit never clears; Stuck: the
      status cannot be cleared. }
    Error: Byte;
    BusyForever: Boolean;
    Stuck: Boolean;
    BusyPolls: Integer;
    Pauses: Integer;
    PausedMicroseconds: QWord;
    { The FCH: its PM registers, the semaphore, the IMC's mailbox. }
    Pm: array[0..255] of Byte;
    PortSeen: Byte;
    SemaphoreRefusals: Integer;
    SemaphoreTakenWrites: Integer;
    SemaphoreGivenWrites: Integer;
    Imc: array[0..255] of Byte;
    ImcAlive: Boolean;
    ImcCommands: string;
    Said: string;
  end;
  PModelPiix4 = ^TModelPiix4;

procedure RunPiix4Command(Model: PModelPiix4);
var
  Address: Byte;
  IsRead: Boolean;
  Command, Protocol: Byte;
  Index: Integer;
begin
  Model^.PortSeen := Model^.Pm[Piix4PortIndexKernCz];
  Address := Model^.Registers[Piix4HostAddress] shr 1;
  IsRead := (Model^.Registers[Piix4HostAddress] and 1) <> 0;
  Command := Model^.Registers[Piix4HostCommand];
  Protocol := Model^.Registers[Piix4HostControl] and $1C;
  if Model^.Error <> 0 then
  begin
    Model^.Registers[Piix4HostStatus] := Model^.Error;
    Exit;
  end;
  if (Address <> Model^.Present) and (Address <> Model^.BlockDevice) then
  begin
    { No answer: DEV_ERR. }
    Model^.Registers[Piix4HostStatus] := $04;
    Exit;
  end;
  case Protocol of
    Piix4ProtocolByteData:
      if IsRead then
        Model^.Registers[Piix4HostData0] := Model^.Eeprom[Command]
      else
        Model^.Eeprom[Command] := Model^.Registers[Piix4HostData0];
    Piix4ProtocolWordData:
      if IsRead then
      begin
        Model^.Registers[Piix4HostData0] := Model^.Eeprom[Command];
        Model^.Registers[Piix4HostData1] := Model^.Eeprom[Byte(Command + 1)];
      end;
    Piix4ProtocolByte:
      if IsRead then
        Model^.Registers[Piix4HostData0] := Model^.Eeprom[0];
    Piix4ProtocolBlockData:
      if IsRead then
      begin
        Model^.Registers[Piix4HostData0] := Model^.BlockCount;
        Model^.BlockPointer := 0;
      end
      else
      begin
        Model^.BlockCount := Model^.Registers[Piix4HostData0];
        for Index := 0 to Model^.BlockCount - 1 do
          Model^.Eeprom[Byte(Command + Index)] := Model^.Block[Index];
      end;
  end;
  Model^.BusyPolls := 3;
  Model^.Registers[Piix4HostStatus] := $01;
end;

function ModelPiix4Read(Context: Pointer; Offset: Word): Byte;
var
  Model: PModelPiix4;
begin
  Model := PModelPiix4(Context);
  case Offset of
    Piix4HostStatus:
      begin
        if ((Model^.Registers[Piix4HostStatus] and $01) <> 0) and not Model^.BusyForever then
        begin
          Dec(Model^.BusyPolls);
          if Model^.BusyPolls <= 0 then
            Model^.Registers[Piix4HostStatus] := $02;
        end;
        Result := Model^.Registers[Piix4HostStatus];
      end;
    Piix4HostControl:
      begin
        { Reading the control resets the block pointer. }
        Model^.BlockPointer := 0;
        Result := Model^.Registers[Piix4HostControl];
      end;
    Piix4BlockData:
      begin
        Result := Model^.Block[Model^.BlockPointer];
        Inc(Model^.BlockPointer);
      end;
  else
    Result := Model^.Registers[Offset and 15];
  end;
end;

procedure ModelPiix4Write(Context: Pointer; Offset: Word; Value: Byte);
var
  Model: PModelPiix4;
begin
  Model := PModelPiix4(Context);
  case Offset of
    Piix4HostStatus:
      if not Model^.Stuck then
        Model^.Registers[Piix4HostStatus] := Model^.Registers[Piix4HostStatus] and not Value;
    Piix4HostControl:
      begin
        Model^.Registers[Piix4HostControl] := Value and not Piix4Start;
        if (Value and Piix4Start) <> 0 then
          RunPiix4Command(Model);
      end;
    Piix4BlockData:
      begin
        Model^.Block[Model^.BlockPointer] := Value;
        Inc(Model^.BlockPointer);
      end;
    Piix4SlaveControl:
      begin
        { The give-back writes the taken bit too (smbslvcnt | 20h). }
        if ((Value and Piix4SemaphoreTaken) <> 0) and ((Value and Piix4SemaphoreGiven) = 0) then
        begin
          Inc(Model^.SemaphoreTakenWrites);
          if Model^.SemaphoreRefusals > 0 then
            Dec(Model^.SemaphoreRefusals)
          else
            Model^.Registers[Piix4SlaveControl] := Model^.Registers[Piix4SlaveControl] or Piix4SemaphoreTaken;
        end;
        if (Value and Piix4SemaphoreGiven) <> 0 then
        begin
          Inc(Model^.SemaphoreGivenWrites);
          Model^.Registers[Piix4SlaveControl] := Model^.Registers[Piix4SlaveControl] and not Piix4SemaphoreTaken;
        end;
      end;
  else
    Model^.Registers[Offset and 15] := Value;
  end;
end;

function ModelPmRead(Context: Pointer; Index: Byte): Byte;
begin
  Result := PModelPiix4(Context)^.Pm[Index];
end;

procedure ModelPmWrite(Context: Pointer; Index, Value: Byte);
begin
  PModelPiix4(Context)^.Pm[Index] := Value;
end;

function ModelImcRead(Context: Pointer; Index: Byte): Byte;
begin
  Result := PModelPiix4(Context)^.Imc[Index];
end;

procedure ModelImcWrite(Context: Pointer; Index, Value: Byte);
var
  Model: PModelPiix4;
begin
  Model := PModelPiix4(Context);
  Model^.Imc[Index] := Value;
  if (Index = Piix4ImcCommand) and (Value = Piix4ImcMailboxCommand) then
  begin
    Model^.ImcCommands := Model^.ImcCommands + IntToHex(Model^.Imc[Piix4ImcOwnership], 2) + ' ';
    if Model^.ImcAlive then
      Model^.Imc[Piix4ImcResponse] := Piix4ImcDone;
  end;
end;

procedure ModelPause(Context: Pointer; Microseconds: LongWord);
begin
  Inc(PModelPiix4(Context)^.Pauses);
  Inc(PModelPiix4(Context)^.PausedMicroseconds, Microseconds);
end;

procedure ModelSay(Context: Pointer; Text: PChar; Value: LongWord; HasValue: Boolean);
begin
  PModelPiix4(Context)^.Said := PModelPiix4(Context)^.Said + StrPas(Text) + '; ';
end;

procedure NewPiix4Model(var Model: TModelPiix4; var Host: TPiix4Host);
var
  Index: Integer;
begin
  Model := Default(TModelPiix4);
  for Index := 0 to 255 do
    Model.Eeprom[Index] := Byte(Index xor $3C);
  Model.Present := $50;
  Model.BlockDevice := $51;
  Host := Default(TPiix4Host);
  Host.Access.Context := @Model;
  Host.Access.ReadHost := @ModelPiix4Read;
  Host.Access.WriteHost := @ModelPiix4Write;
  Host.Access.ReadPm := @ModelPmRead;
  Host.Access.WritePm := @ModelPmWrite;
  Host.Access.ReadImc := @ModelImcRead;
  Host.Access.WriteImc := @ModelImcWrite;
  Host.Access.Pause := @ModelPause;
  Host.Access.Say := @ModelSay;
end;

procedure TestPiix4Host;
var
  Model: TModelPiix4;
  Host: TPiix4Host;
  Data: array[0..33] of Byte;
  Length: LongWord;
  Status: LongInt;
  Base: Word;
  Select, Mask, Shift: Byte;
  Index: Integer;
begin
  NewPiix4Model(Model, Host);
  Data[0] := $5A;
  Status := Piix4Access(Host, $50, DriverSmbusByteData, False, $10, @Data[0], Length);
  Check((Status = 0) and (Model.Eeprom[$10] = $5A), 'piix4: byte data written');
  Check(Model.Registers[Piix4HostControl] = Piix4ProtocolByteData, 'piix4: the byte data protocol (08h), polled');
  Check(Model.Registers[Piix4HostStatus] = 0, 'piix4: the status cleared after');
  Check(Model.PausedMicroseconds >= 250, 'piix4: 250 us after the start');
  Data[0] := 0;
  Status := Piix4Access(Host, $50, DriverSmbusByteData, True, $10, @Data[0], Length);
  Check((Status = 0) and (Length = 1) and (Data[0] = $5A), 'piix4: byte data read back');
  Status := Piix4Access(Host, $50, DriverSmbusWordData, True, $20, @Data[0], Length);
  Check((Status = 0) and (Length = 2) and (Data[0] = ($20 xor $3C)) and (Data[1] = ($21 xor $3C)),
    'piix4: word data, low byte first');
  Status := Piix4Access(Host, $30, DriverSmbusQuick, False, 0, @Data[0], Length);
  Check(Status = -ErrorNoSuchAddress, 'piix4: no answer is -ENXIO (status 04h)');
  Check(Model.Registers[Piix4HostAddress] = $60, 'piix4: the address shifted, write bit 0');
  Data[0] := 3;
  Data[1] := $11;
  Data[2] := $22;
  Data[3] := $33;
  Status := Piix4Access(Host, $51, DriverSmbusBlockData, False, $40, @Data[0], Length);
  Check((Status = 0) and (Model.Eeprom[$40] = $11) and (Model.Eeprom[$42] = $33), 'piix4: block write, count first');
  Model.BlockCount := 4;
  for Index := 0 to 3 do
    Model.Block[Index] := Byte($A0 + Index);
  Status := Piix4Access(Host, $51, DriverSmbusBlockData, True, $40, @Data[0], Length);
  Check((Status = 0) and (Length = 5) and (Data[0] = 4) and (Data[1] = $A0) and (Data[4] = $A3),
    'piix4: block read, count then bytes');
  Model.BlockCount := 0;
  Status := Piix4Access(Host, $51, DriverSmbusBlockData, True, $40, @Data[0], Length);
  Check(Status = -ErrorProtocol, 'piix4: a block read of 0 bytes is -EPROTO');
  Data[0] := 33;
  Check(Piix4Access(Host, $51, DriverSmbusBlockData, False, 0, @Data[0], Length) = -ErrorInvalidArgument,
    'piix4: a block write past 32 bytes is -EINVAL');
  Check(Piix4Access(Host, $50, DriverSmbusProcessCall, False, 0, @Data[0], Length) = -ErrorUnsupported,
    'piix4: process call is not supported');
  Model.Error := $10;
  Check(Piix4Access(Host, $50, DriverSmbusByteData, True, 0, @Data[0], Length) = -ErrorIo,
    'piix4: a failed transaction (10h) is -EIO');
  Model.Error := $08;
  Check(Piix4Access(Host, $50, DriverSmbusByteData, True, 0, @Data[0], Length) = -ErrorIo,
    'piix4: a collision (08h) is -EIO');
  Model.Error := 0;
  Model.BusyForever := True;
  Model.Pauses := 0;
  Model.Said := '';
  Check(Piix4Access(Host, $50, DriverSmbusByteData, True, 0, @Data[0], Length) = -ErrorTimedOut,
    'piix4: busy for good is -ETIMEDOUT');
  Check(Model.Pauses = 1 + 499, 'piix4: 500 waits (250 us after the start, then 499 polls)');
  Check(Pos('SMBus Timeout!', Model.Said) > 0, 'piix4: "SMBus Timeout!" said');
  Model.BusyForever := False;
  Model.Registers[Piix4HostStatus] := $02;
  Model.Stuck := True;
  Check(Piix4Access(Host, $50, DriverSmbusByteData, True, 0, @Data[0], Length) = -ErrorBusy,
    'piix4: a status that does not clear first is -EBUSY');
  Model.Stuck := False;
  Model.Registers[Piix4HostStatus] := 0;

  { The SB800: port 2 (index 1, shifted by 3) on Kern's DECODEEN + 2. }
  NewPiix4Model(Model, Host);
  Host.PortSelect := Piix4PortIndexKernCz;
  Host.PortMask := Piix4PortIndexMaskKernCz;
  Host.Port := 1 shl Piix4PortIndexShiftKernCz;
  Model.Pm[Piix4PortIndexKernCz] := $81;
  Status := Piix4AccessSb800(Host, $50, DriverSmbusByteData, True, $10, @Data[0], Length);
  Check(Status = 0, 'sb800: a transaction on port 2');
  Check(Model.PortSeen = $89, 'sb800: the port selected during it (bits 4:3), other bits kept');
  Check(Model.Pm[Piix4PortIndexKernCz] = $81, 'sb800: the previous port put back');
  Check((Model.SemaphoreTakenWrites = 1) and (Model.SemaphoreGivenWrites = 1),
    'sb800: the host semaphore taken (10h) and given back (20h)');
  Model.SemaphoreRefusals := 1000;
  Model.SemaphoreTakenWrites := 0;
  Check(Piix4AccessSb800(Host, $50, DriverSmbusByteData, True, $10, @Data[0], Length) = -ErrorBusy,
    'sb800: the IMC keeping the semaphore is -EBUSY');
  Check(Model.SemaphoreTakenWrites = 500, 'sb800: after 500 tries');
  Model.SemaphoreRefusals := 0;
  Model.Registers[Piix4SlaveControl] := 0;
  { The IMC told around block transactions only. }
  Host.NotifyImc := True;
  Model.ImcAlive := True;
  Model.BlockCount := 2;
  Status := Piix4AccessSb800(Host, $51, DriverSmbusBlockData, True, 0, @Data[0], Length);
  Check((Status = 0) and (Model.ImcCommands = 'B4 B5 '), 'sb800: the IMC asked to sleep (B4h) and woken (B5h)');
  Model.ImcCommands := '';
  Piix4AccessSb800(Host, $50, DriverSmbusByteData, True, 0, @Data[0], Length);
  Check(Model.ImcCommands = '', 'sb800: not for a byte transaction');
  Model.ImcAlive := False;
  Model.Imc[Piix4ImcResponse] := 0;
  Model.Said := '';
  Status := Piix4AccessSb800(Host, $51, DriverSmbusBlockData, True, 0, @Data[0], Length);
  Check((Status = 0) and not Host.NotifyImc and (Pos('Continuing without IMC notification.', Model.Said) > 0),
    'sb800: an IMC that does not answer is not told again, the transaction goes on');

  { The probe's choices. }
  Check(Piix4Sb800EnableRegister(Piix4VendorAmd, Piix4DeviceAmdKernCz, $61, False) = 0,
    'sb800: Kern 61h: SMB_EN in DECODEEN');
  Check(Piix4Sb800EnableRegister(Piix4VendorAmd, Piix4DeviceAmdKernCz, $42, True) = $28,
    'sb800: Kern 42h: the auxiliary at 28h');
  Check(Piix4Sb800EnableRegister(Piix4VendorAti, Piix4DeviceAtiSbx00, $42, False) = $2C, 'sb800: SBx00: 2Ch');
  Check(Piix4Sb800EnableRegister(Piix4VendorAmd, Piix4DeviceAmdHudson2, $41, False) = 0,
    'sb800: Hudson-2 41h: DECODEEN');
  Check(Piix4Sb800EnableRegister(Piix4VendorHygon, Piix4DeviceAmdKernCz, $00, False) = 0, 'sb800: Hygon: DECODEEN');
  Check(Piix4DecodeSb800Base(0, $10, $0B, False, Base) and (Base = $0B00), 'sb800: DECODEEN bit 4, base B00h');
  Check(Piix4DecodeSb800Base(0, $10, $0B, True, Base) and (Base = $0B20), 'sb800: the auxiliary at B20h');
  Check(not Piix4DecodeSb800Base(0, $00, $0B, False, Base), 'sb800: DECODEEN bit 4 clear: not enabled');
  Check(Piix4DecodeSb800Base($2C, $21, $0B, False, Base) and (Base = $0B20), 'sb800: SMB_EN bit 0, base & FFE0h');
  Check(not Piix4DecodeSb800Base($2C, $20, $0B, False, Base), 'sb800: SMB_EN bit 0 clear: not enabled');
  Piix4ChoosePortSelection(Piix4VendorAmd, Piix4DeviceAmdKernCz, $61, 0, Select, Mask, Shift);
  Check((Select = $02) and (Mask = $18) and (Shift = 3), 'sb800: Kern selects by DECODEEN + 2, bits 4:3');
  Piix4ChoosePortSelection(Piix4VendorAmd, Piix4DeviceAmdHudson2, $14, 0, Select, Mask, Shift);
  Check((Select = $2E) and (Mask = $06) and (Shift = 1), 'sb800: early Hudson-2 by 2Eh, bits 2:1');
  Piix4ChoosePortSelection(Piix4VendorAti, Piix4DeviceAtiSbx00, $42, $01, Select, Mask, Shift);
  Check(Select = $2E, 'sb800: ATI with 2Fh bit 0: 2Eh');
  Piix4ChoosePortSelection(Piix4VendorAti, Piix4DeviceAtiSbx00, $42, $00, Select, Mask, Shift);
  Check(Select = $2C, 'sb800: ATI without: 2Ch');
  Check((Piix4MainPortCount(Piix4DeviceAmdKernCz, $61) = 2) and (Piix4MainPortCount(Piix4DeviceAtiSbx00, $42) = 4) and
    (Piix4MainPortCount(Piix4DeviceAmdHudson2, $1F) = 2) and (Piix4MainPortCount(Piix4DeviceAmdHudson2, $14) = 4),
    'sb800: two main ports on Kern and late Hudson-2, four on the rest');
  Check((Piix4HardwarePort(0) = 0) and (Piix4HardwarePort(1) = 2) and (Piix4HardwarePort(3) = 4),
    'sb800: the companions by hardware port (0, 2, 3, 4; 1 the auxiliary)');
  Check(Piix4UsesMmio(Piix4VendorAmd, Piix4DeviceAmdKernCz, $51) and
    not Piix4UsesMmio(Piix4VendorAmd, Piix4DeviceAmdKernCz, $49), 'sb800: MMIO from Kern revision 51h');
  Check(not Piix4IsSb800(Piix4VendorIntel, $7113, 2) and not Piix4IsSb800(Piix4VendorAti, Piix4DeviceAtiSbx00, $3C) and
    Piix4IsSb800(Piix4VendorAti, Piix4DeviceAtiSbx00, $40) and Piix4IsSb800(Piix4VendorHygon, Piix4DeviceAmdKernCz, 0),
    'piix4: which hosts are SB800s');
  Check(Piix4HasSp5100Tco(Piix4VendorAmd, Piix4DeviceAmdKernCz) and not Piix4HasSp5100Tco(Piix4VendorIntel, $7113),
    'piix4: the SP5100 watchdog on the FCHs only');
end;

{ --- The I2C grant policy ------------------------------------------------------ }

procedure TestPolicy;
var
  Policy: TI2cGrantPolicy;
  Methods: array[0..DriverIndexMaximumAcpiMethods * 4 - 1] of Char;
  Functions: array[0..DriverIndexMaximumAcpiFunctions - 1] of TAbiDriverAcpiFunctions;
  Uuid: TAcpiUuid;
  Name: TAcpiMethodName;
  Smbus: QWord;
begin
  Policy := Default(TI2cGrantPolicy);
  Policy.Functionality := DriverI2cFunctionSmbusByteData or DriverI2cFunctionSmbusReadI2cBlock;
  Policy.MaximumTransfer := 64;
  Smbus := DriverSmbusByteData or DriverSmbusRead or (QWord($10) shl 16);
  Check(CheckI2cEntry(Policy, DriverI2cSmbus, Smbus, 0, 2) = ErrorNone, 'policy: a byte data read the host can');
  Check((SmbusProtocolOf(Smbus) = DriverSmbusByteData) and SmbusIsRead(Smbus) and (SmbusCommandOf(Smbus) = $10),
    'policy: the fields of an SMBus code');
  Check(CheckI2cEntry(Policy, DriverI2cSmbus, DriverSmbusWordData or DriverSmbusRead, 0, 2) = ErrorUnsupported,
    'policy: what the host cannot is ErrorUnsupported');
  Check(CheckI2cEntry(Policy, DriverI2cSmbus, Smbus or (QWord(1) shl 40), 0, 2) = ErrorAccessDenied,
    'policy: other bits (an address, PEC) are refused');
  Check(CheckI2cEntry(Policy, DriverI2cTransfer, 0, 1, 2) = ErrorUnsupported,
    'policy: plain transfers on an SMBus host are ErrorUnsupported');
  Policy.Functionality := Policy.Functionality or DriverI2cFunctionI2c;
  Check(CheckI2cEntry(Policy, DriverI2cTransfer, 0, 1, 2) = ErrorNone, 'policy: write then read, own address');
  Check(CheckI2cEntry(Policy, DriverI2cTransfer, $51, 1, 2) = ErrorAccessDenied,
    'policy: a transfer naming an address or flags is refused');
  Check(CheckI2cEntry(Policy, DriverI2cTransfer, 0, 3, 2) = ErrorInvalidArgument,
    'policy: a write longer than the buffer is malformed');
  Check(CheckI2cEntry(Policy, DriverI2cTransfer, 0, 1, 65) = ErrorInvalidArgument,
    'policy: past the size limit is refused');
  Check(CheckI2cEntry(Policy, 99, 0, 0, 2) = ErrorInvalidArgument, 'policy: no bus-wide operations');
  { The chip's other addresses by index (protocol 1.7). }
  Policy.AddressCount := 1;
  Check(CheckI2cEntry(Policy, DriverI2cTransfer, QWord(1) shl DriverI2cAddressIndexShift, 1, 2) = ErrorAccessDenied,
    'policy: an address the grant has not claimed is refused');
  Policy.AddressCount := 2;
  Check(CheckI2cEntry(Policy, DriverI2cTransfer, QWord(1) shl DriverI2cAddressIndexShift, 1, 2) = ErrorNone,
    'policy: a transfer to the chip''s second address once claimed');
  Check(CheckI2cEntry(Policy, DriverI2cSmbus, Smbus or (QWord(1) shl DriverI2cAddressIndexShift), 0, 2) = ErrorNone,
    'policy: an SMBus transaction to it');
  Check(CheckI2cEntry(Policy, DriverI2cSmbus, Smbus or (QWord(2) shl DriverI2cAddressIndexShift), 0, 2) =
    ErrorAccessDenied, 'policy: one past the claimed is refused');
  Check(I2cAddressIndexOf(Smbus or (QWord(5) shl DriverI2cAddressIndexShift)) = 5, 'policy: the index of a code');

  FillChar(Methods, SizeOf(Methods), 0);
  Move(PChar('TSTMNTFY')^, Methods[0], 8);
  FillChar(Functions, SizeOf(Functions), 0);
  Check(ParseAcpiUuid('6E3A2C91-5B1D-4F7A-9C2E-0F4B8D7A1C35', Uuid), 'policy: a UUID parses');
  Move(Uuid, Functions[0].Uuid, 16);
  Functions[0].Functions := 1 shl 1;
  LoadAcpiPolicy(Policy, Methods, Functions);
  Check((Policy.MethodCount = 2) and (Policy.FunctionCount = 1), 'policy: the manifest''s methods and _DSM');
  Name := 'TSTM';
  Check(CheckAcpiMethod(Policy, Name) = ErrorNone, 'policy: a granted method');
  Name := 'SECR';
  Check(CheckAcpiMethod(Policy, Name) = ErrorAccessDenied, 'policy: a method not granted');
  Name := '_STA';
  Check(CheckAcpiMethod(Policy, Name) = ErrorAccessDenied, 'policy: the kernel''s methods never');
  Name := '_PS3';
  Check(CheckAcpiMethod(Policy, Name) = ErrorAccessDenied, 'policy: power methods only through the power call');
  Check(CheckDeviceFunction(Policy, Uuid, 1) = ErrorNone, 'policy: a granted _DSM function');
  Check(CheckDeviceFunction(Policy, Uuid, 2) = ErrorAccessDenied, 'policy: a _DSM function not granted');
  Uuid[0] := Uuid[0] xor 1;
  Check(CheckDeviceFunction(Policy, Uuid, 1) = ErrorAccessDenied, 'policy: another UUID');
  Check(GpioDirectionAllowed(0, True) and GpioDirectionAllowed(0, False), 'policy: an unrestricted line either way');
end;

{ --- at24 ---------------------------------------------------------------------- }

{ A millisecond passes at each look (the retry loop's time). }
function PassingClock: QWord;
begin
  Inc(TestNow);
  Result := TestNow;
end;

function StartAt24(Bus: TModelI2cBus; out Driver: TAt24Driver): LongInt;
var
  Classes: TClassDeviceList;
begin
  Driver := TAt24Driver.Create;
  Driver.Quiet := True;
  Driver.Clock := @PassingClock;
  Result := Driver.AddDevice(Bus, 'i2c-test', 1, nil);
  if Result = ErrorNone then
    Result := Driver.StartDevice(Classes);
end;

procedure TestAt24Access(Functionality: LongWord; Expected: TAt24Access; const Title: string);
var
  Bus: TModelI2cBus;
  Driver: TAt24Driver;
  Buffer: array[0..255] of Byte;
  Alike: Boolean;
  Index: LongInt;
begin
  Bus := TModelI2cBus.Create(Functionality, '24c02', 256);
  try
    Check(StartAt24(Bus, Driver) = ErrorNone, 'at24 (' + Title + '): starts');
    Check(Driver.Access = Expected, 'at24 (' + Title + '): ' + At24AccessName(Expected));
    Check(Driver.ReadRange(0, 256, @Buffer[0]) = ErrorNone, 'at24 (' + Title + '): reads all 256 bytes');
    Alike := True;
    for Index := 0 to 255 do
      if Buffer[Index] <> Bus.Memory[Index] then
        Alike := False;
    Check(Alike, 'at24 (' + Title + '): as the chip holds them');
    Driver.Free;
  finally
    Bus.Free;
  end;
end;

function SameAsMemory(Bus: TModelI2cBus; const Buffer: array of Byte; Offset, Count: LongWord): Boolean;
var
  Index: LongWord;
begin
  Result := True;
  for Index := 1 to Count do
    if Buffer[Index - 1] <> Bus.Memory[Offset + Index - 1] then
      Result := False;
end;

function LogHas(Bus: TModelI2cBus; const Text: string): Boolean;
var
  Index: LongInt;
begin
  Result := False;
  for Index := 0 to Bus.Log.Count - 1 do
    if Pos(Text, Bus.Log[Index]) > 0 then
      Exit(True);
end;

{ Chips of several addresses: at24_probe's dummy clients and
  at24_translate_offset. }
procedure TestAt24Addresses;
var
  Bus: TModelI2cBus;
  Driver: TAt24Driver;
  Buffer: array of Byte;
begin
  SetLength(Buffer, 512);
  Bus := TModelI2cBus.Create(DriverI2cFunctionSmbusByteData or DriverI2cFunctionSmbusReadI2cBlock or
    DriverI2cFunctionSmbusWriteI2cBlock, '24c04', 512);
  Check(StartAt24(Bus, Driver) = ErrorNone, 'at24: a 24c04 (two addresses) starts in user mode');
  Check(LogHas(Bus, 'claim 2 addresses shift 0') and (Bus.AddressCount = 2), 'at24: it claims its two addresses');
  Check((Driver.ReadRange(0, 512, @Buffer[0]) = ErrorNone) and SameAsMemory(Bus, Buffer, 0, 512),
    'at24: all 512 bytes read, the second 256 at the second address');
  Check(LogHas(Bus, 'command 0 at 1') and not LogHas(Bus, ' at 2'), 'at24: the second bank read at address 1');
  Driver.Free;
  Bus.Free;
  { Plain I2C: the chip's address counter rolls over into the next bank,
    as Linux reads it (no at24_adjust_read_count without NO_RDROL). }
  Bus := TModelI2cBus.Create(DriverI2cFunctionI2c or EmulatedSmbusFunctionality, '24c04', 512);
  Check((StartAt24(Bus, Driver) = ErrorNone) and (Driver.ReadRange(250, 12, @Buffer[0]) = ErrorNone) and
    SameAsMemory(Bus, Buffer, 250, 12), 'at24: a plain I2C read across the banks');
  Driver.Free;
  Bus.Free;

  Bus := TModelI2cBus.Create(DriverI2cFunctionSmbusByteData, '24c04', 512);
  SetLength(Bus.BusyAddresses, 1);
  Bus.BusyAddresses[0] := $51;
  Check(StartAt24(Bus, Driver) = ErrorBusy, 'at24: a 24c04 whose second address another device has fails (EBUSY)');
  Driver.Free;
  Bus.Free;

  Bus := TModelI2cBus.Create(DriverI2cFunctionI2c or EmulatedSmbusFunctionality, '24c1025', 131072);
  Bus.SixteenBitAddress := True;
  Bus.BankSize := 65536;
  Check(StartAt24(Bus, Driver) = ErrorNone, 'at24: a 24c1025 starts');
  Check(LogHas(Bus, 'claim 2 addresses shift 2'), 'at24: its second address is four up (bank_addr_shift 2)');
  Check((Driver.ReadRange(65536 + 10, 100, @Buffer[0]) = ErrorNone) and SameAsMemory(Bus, Buffer, 65536 + 10, 100),
    'at24: an offset past 64 KiB read at the second address');
  Check(LogHas(Bus, 'i2c write 2 read 100 at 1'), 'at24: with a two-byte offset in its bank');
  Driver.Free;
  Bus.Free;

  Bus := TModelI2cBus.Create(DriverI2cFunctionSmbusByteData, '24c00', 16);
  Check((StartAt24(Bus, Driver) = ErrorNone) and LogHas(Bus, 'claim 8 addresses shift 0') and (Bus.AddressCount = 8),
    'at24: a 24c00 takes eight addresses (AT24_FLAG_TAKE8ADDR)');
  Driver.Free;
  Bus.Free;

  Bus := TModelI2cBus.Create(DriverI2cFunctionSmbusByteData, '24c08', 1024);
  Bus.I2c.Address := $7E;
  Check(StartAt24(Bus, Driver) = ErrorInvalidArgument, 'at24: addresses past 7Fh are refused');
  Driver.Free;
  Bus.Free;
end;

procedure TestAt24;
var
  Bus: TModelI2cBus;
  Driver: TAt24Driver;
  Completer: TListCompleter;
  Read, Write, Size: TTestRequest;
  Completion: TCompletion;
  Buffer: array[0..15] of Byte;
begin
  TestAt24Access(DriverI2cFunctionI2c or EmulatedSmbusFunctionality, At24AccessI2c, 'plain I2C');
  TestAt24Access(DriverI2cFunctionSmbusReadI2cBlock or DriverI2cFunctionSmbusWriteI2cBlock or
    DriverI2cFunctionSmbusByteData, At24AccessI2cBlock, 'SMBus I2C block');
  TestAt24Access(DriverI2cFunctionSmbusByteData, At24AccessByte, 'SMBus byte data');

  Bus := TModelI2cBus.Create(DriverI2cFunctionSmbusQuick, '24c02', 256);
  Check(StartAt24(Bus, Driver) = ErrorUnsupported, 'at24: a host that can read none of it is refused');
  Driver.Free;
  Bus.Free;
  TestAt24Addresses;
  Bus := TModelI2cBus.Create(DriverI2cFunctionSmbusByteData, 'no-such-chip', 256);
  Check(StartAt24(Bus, Driver) = ErrorNoDevice, 'at24: an unknown chip');
  Driver.Free;
  Bus.Free;

  Bus := TModelI2cBus.Create(DriverI2cFunctionSmbusReadI2cBlock or DriverI2cFunctionSmbusWriteI2cBlock or
    DriverI2cFunctionSmbusByteData, '24c02', 256);
  Check(StartAt24(Bus, Driver) = ErrorNone, 'at24: starts for the requests');
  Completer := TListCompleter.Create;
  Driver.Completer := Completer;
  Bus.FailNext := 3;
  Check(Driver.ReadRange(16, 16, @Buffer[0]) = ErrorNone, 'at24: a chip busy for three tries is read');
  Check(Driver.Retries = 3, 'at24: three retries counted');
  Read := TTestRequest.Create(1, DriverRequestRead, 0, 0, 16);
  Read.Request.Entry.Offset := 250;
  Driver.StartRequest(Read.Request);
  Check(Completer.Find(1, Completion) and (Completion.Status = ErrorNone) and (Completion.Value = 6),
    'at24: a read across the end stops at it');
  Check(Read.Buffer[5] = Bus.Memory[255], 'at24: with the last byte');
  Read.Request.Entry.RequestId := 2;
  Read.Request.Entry.Offset := 256;
  Driver.StartRequest(Read.Request);
  Check(Completer.Find(2, Completion) and (Completion.Value = 0), 'at24: a read at the end reads nothing');
  Write := TTestRequest.Create(3, DriverRequestWrite, 0, 0, 4);
  Driver.StartRequest(Write.Request);
  Check(Completer.Find(3, Completion) and (Completion.Status = ErrorReadOnly), 'at24: writes are refused');
  Size := TTestRequest.Create(4, DriverRequestControl, DriverControlNvmemSize, 0, 0);
  Driver.StartRequest(Size.Request);
  Check(Completer.Find(4, Completion) and (Completion.Value = 256), 'at24: its size');
  Bus.FailNext := 1000000;
  Check(Driver.ReadRange(0, 1, @Buffer[0]) <> ErrorNone, 'at24: a chip that never answers gives up');
  Read.Free;
  Write.Free;
  Size.Free;
  Driver.Free;
  Completer.Free;
  Bus.Free;
end;

{ --- Manifests ----------------------------------------------------------------- }

procedure TestManifests;
var
  Manifest: TDriverManifest;
  Entry: TAbiDriverServiceDriver;
begin
  Manifest := LoadDriverManifest('userland/lib/drivers/at24/driver.toml');
  Check((Length(Manifest.Matches) >= 10) and (Manifest.Matches[0].Bus = DeviceBusI2c), 'manifest: at24''s I2C matches');
  Entry := ManifestToServiceEntry(Manifest);
  Check(Entry.MatchCount = LongWord(Length(Manifest.Matches)), 'manifest: at24 fits the index');
  Manifest := LoadDriverManifest('userland/lib/drivers/i2ctest/driver.toml');
  Check(Manifest.IsTest and (Length(Manifest.AcpiMethods) = 2), 'manifest: i2ctest is a test with two methods');
  Check((Length(Manifest.AcpiFunctions) = 1) and (Manifest.AcpiFunctions[0].Functions = 2),
    'manifest: and _DSM function 1 of its UUID');
  Entry := ManifestToServiceEntry(Manifest);
  Check((Entry.Flags and DriverIndexTest) <> 0, 'manifest: the index entry is a test');
  Manifest := LoadDriverManifest('userland/lib/drivers/hid-sensor-hub/driver.toml');
  Check((Length(Manifest.Modes) = 2) and (Manifest.Modes[0] = 'user'), 'manifest: hid-sensor-hub is dual mode');
  Check((Length(Manifest.Publishes) = 1) and (Manifest.Publishes[0] = DriverClassSensor),
    'manifest: and publishes a sensor');
  try
    ParseDriverManifest('name = "x"' + LineEnding + 'version = "1"' + LineEnding + 'mode = ["user"]' + LineEnding +
      '[grant]' + LineEnding + 'dsm = ["not-a-uuid/1"]' + LineEnding);
    Check(False, 'manifest: a malformed _DSM grant is refused');
  except
    on EManifest do
      Check(True, 'manifest: a malformed _DSM grant is refused');
  end;
end;

{ --- hid-sensor-hub ------------------------------------------------------------ }

function SensorEventOf(const Completion: TCompletion): TAbiDriverSensorEvent;
begin
  Result := Default(TAbiDriverSensorEvent);
  if Length(Completion.Data) >= SizeOf(Result) then
    Move(Completion.Data[0], Result, SizeOf(Result));
end;

procedure TestSensorHub;
var
  Bus: TModelHidBus;
  Driver: THidSensorHubDriver;
  Completer: TListCompleter;
  Classes: TClassDeviceList;
  Reads: array[0..2] of TTestRequest;
  Event: TAbiDriverSensorEvent;
  Completion: TCompletion;
  Feature: TBytes;
  Index: LongInt;
begin
  Bus := TModelHidBus.Create(FrameworkSensorHubDescriptor, True);
  SetLength(Feature, 15);
  FillChar(Feature[0], 15, 0);
  { As the hub answers it: report 3, power off (D4), ready. }
  Feature[0] := 3;
  Feature[3] := 5;
  Feature[4] := 1;
  Bus.Features[3] := Feature;
  Driver := THidSensorHubDriver.Create;
  Driver.Quiet := True;
  Completer := TListCompleter.Create;
  Driver.Completer := Completer;
  Check(Driver.AddDevice(Bus, 'hid-test', 1, nil) = ErrorNone, 'sensor hub: takes the HID collection');
  Check(Driver.StartDevice(Classes) = ErrorNone, 'sensor hub: starts');
  Check((Classes.Count = 1) and (Classes.Classes[0] = DriverClassSensor), 'sensor hub: a sensor class device');
  Check(Driver.Sensor.Found and (Driver.Sensor.ReportId = 3), 'sensor hub: the light sensor at report 3');
  Feature := Bus.Features[3];
  Check((Length(Feature) = 15) and (Feature[0] = 3) and (Feature[2] = 2) and (Feature[3] = 2) and
    (Feature[5] or (Feature[6] shl 8) = 250), 'sensor hub: turned on (all events 2, full power 2, as Linux; 250 ms)');
  Check(Feature[4] = 1, 'sensor hub: the sensor state byte left as the hub had it');
  Check(Bus.Posted >= 1, 'sensor hub: input reads posted');
  for Index := 0 to 2 do
  begin
    Reads[Index] := TTestRequest.Create(10 + Index, DriverRequestRead, DriverControlSensorEvent, 0,
      SizeOf(TAbiDriverSensorEvent));
    Driver.StartRequest(Reads[Index].Request);
  end;
  Check(Completer.Find(10, Completion), 'sensor hub: the first event read answered');
  Move(Reads[0].Buffer[0], Event, SizeOf(Event));
  Check((Event.Kind = DriverSensorEventPublished) and (StrPas(@Event.Name[0]) = 'als') and
    (StrPas(@Event.Channels[0].Name[0]) = 'illuminance') and (Event.AmbientLight = 1),
    'sensor hub: the sensor published first, "als" with its illuminance');
  Bus.QueueInput([3, 1, 3, $59, $01]);
  Bus.QueueInput([3, 6, 3, $00, $01]);
  Bus.QueueInput([3, 1, 3, $2C, $01]);
  Driver.ServeBus;
  Check(Completer.Find(11, Completion), 'sensor hub: a reading answers the next read');
  Move(Reads[1].Buffer[0], Event, SizeOf(Event));
  Check((Event.Kind = DriverSensorEventReading) and (Event.Mask = 1) and (Event.Values[0] = 345000),
    'sensor hub: 345 lux in thousandths');
  Check(Completer.Find(12, Completion), 'sensor hub: the third read');
  Move(Reads[2].Buffer[0], Event, SizeOf(Event));
  Check(Event.Values[0] = 300000, 'sensor hub: a reading in the error state is left out (300 lux next)');
  Check(Driver.Readings = 2, 'sensor hub: two readings');
  Driver.StopDevice(0);
  Feature := Bus.Features[3];
  Check((Length(Feature) = 15) and (Feature[2] = 1) and (Feature[3] = 6),
    'sensor hub: its stop turns it off (no events 1, power off 6)');
  for Index := 0 to 2 do
    Reads[Index].Free;
  Driver.Free;
  Completer.Free;
  Bus.Free;

  Bus := TModelHidBus.Create([$05, $01, $09, $02, $A1, $01, $C0], False);
  Driver := THidSensorHubDriver.Create;
  Driver.Quiet := True;
  Driver.AddDevice(Bus, 'hid-test', 1, nil);
  Check(Driver.StartDevice(Classes) = ErrorNoDevice, 'sensor hub: a collection without a sensor is refused');
  Driver.Free;
  Bus.Free;
end;

const
  { A synthetic 3D accelerometer, report 4: reporting and power state
    (named arrays counted from 1, as Linux and Windows write them), a
    32-bit interval; input: the sensor state and three 16-bit axes in
    thousandths of g. }
  AccelerometerDescriptor: array[0..182] of Byte = (
    $05, $20, $09, $73, $A1, $01, $85, $04,
    $0A, $16, $03, $15, $01, $25, $06, $75, $08, $95, $01, $A1, $02, $0A, $40, $08, $0A, $41, $08, $0A, $42,
    $08, $0A, $43, $08, $0A, $44, $08, $0A, $45, $08, $B1, $00, $C0,
    $0A, $19, $03, $15, $01, $25, $06, $75, $08, $95, $01, $A1, $02, $0A, $50, $08, $0A, $51, $08, $0A, $52,
    $08, $0A, $53, $08, $0A, $54, $08, $0A, $55, $08, $B1, $00, $C0,
    $0A, $0E, $03, $15, $00, $27, $FF, $FF, $FF, $FF, $75, $20, $95, $01, $55, $00, $B1, $02,
    $0A, $01, $02, $15, $00, $25, $06, $75, $08, $95, $01, $A1, $02, $0A, $00, $08, $0A, $01, $08, $0A, $02,
    $08, $0A, $03, $08, $0A, $04, $08, $0A, $05, $08, $0A, $06, $08, $81, $00, $C0,
    $0A, $53, $04, $16, $01, $80, $26, $FF, $7F, $75, $10, $95, $01, $55, $0D, $81, $02,
    $0A, $54, $04, $16, $01, $80, $26, $FF, $7F, $75, $10, $95, $01, $55, $0D, $81, $02,
    $0A, $55, $04, $16, $01, $80, $26, $FF, $7F, $75, $10, $95, $01, $55, $0D, $81, $02,
    $C0);

procedure TestSensorHubAccelerometer;
var
  Bus: TModelHidBus;
  Driver: THidSensorHubDriver;
  Completer: TListCompleter;
  Classes: TClassDeviceList;
  Reads: array[0..3] of TTestRequest;
  Event: TAbiDriverSensorEvent;
  Completion: TCompletion;
  Feature: TBytes;
  Combined: array of Byte;
  Index: LongInt;
begin
  { The light sensor's hub with the accelerometer after it. }
  SetLength(Combined, Length(FrameworkSensorHubDescriptor) + Length(AccelerometerDescriptor));
  Move(FrameworkSensorHubDescriptor[0], Combined[0], Length(FrameworkSensorHubDescriptor));
  Move(AccelerometerDescriptor[0], Combined[Length(FrameworkSensorHubDescriptor)], Length(AccelerometerDescriptor));
  Bus := TModelHidBus.Create(Combined, True);
  { As the hub answers: no events (1), D4 (6), every 16 ms. }
  SetLength(Feature, 7);
  FillChar(Feature[0], 7, 0);
  Feature[0] := 4;
  Feature[1] := 1;
  Feature[2] := 6;
  Feature[3] := 16;
  Bus.Features[4] := Feature;
  Driver := THidSensorHubDriver.Create;
  Driver.Quiet := True;
  Completer := TListCompleter.Create;
  Driver.Completer := Completer;
  Driver.AddDevice(Bus, 'hid-test', 1, nil);
  Check(Driver.StartDevice(Classes) = ErrorNone, 'accelerometer: the hub starts');
  Check(Driver.SensorCount = 2, 'accelerometer: two sensors (als, accel_3d)');
  Check((Driver.Sensors[1].Name = 'accel_3d') and (Driver.Sensors[1].Accelerometer.Common.ReportId = 4),
    'accelerometer: accel_3d at report 4');
  Feature := Bus.Features[4];
  Check((Length(Feature) = 7) and (Feature[1] = 2) and (Feature[2] = 2) and (Feature[3] = 16),
    'accelerometer: turned on (all events 2, D0 2: index plus 1, as Linux), the hub''s 16 ms kept');
  for Index := 0 to 3 do
  begin
    Reads[Index] := TTestRequest.Create(20 + Index, DriverRequestRead, DriverControlSensorEvent, 0,
      SizeOf(TAbiDriverSensorEvent));
    Driver.StartRequest(Reads[Index].Request);
  end;
  Check(Completer.Find(21, Completion), 'accelerometer: two published events');
  Move(Reads[1].Buffer[0], Event, SizeOf(Event));
  Check((Event.Kind = DriverSensorEventPublished) and (StrPas(@Event.Name[0]) = 'accel_3d') and
    (Event.ChannelCount = 3) and (StrPas(@Event.Channels[2].Name[0]) = 'accel_z') and
    (StrPas(@Event.Channels[0].Scale[0]) = '0.009806650') and (Event.SamplingMilliHertz = 62500),
    'accelerometer: accel_3d published, axes, scale 0.009806650, 62.5 Hz');
  { Ready, x 10, y -1000, z 20. }
  Bus.QueueInput([4, 1, 10, 0, $18, $FC, 20, 0]);
  Bus.QueueInput([3, 1, 3, $59, $01]);
  Driver.ServeBus;
  Check(Completer.Find(22, Completion), 'accelerometer: a reading');
  Move(Reads[2].Buffer[0], Event, SizeOf(Event));
  Check((Event.Kind = DriverSensorEventReading) and (StrPas(@Event.Name[0]) = 'accel_3d') and (Event.Mask = 7) and
    (Event.Values[0] = 10) and (Event.Values[1] = -1000) and (Event.Values[2] = 20),
    'accelerometer: named accel_3d, raw axes sign extended');
  Check(Completer.Find(23, Completion), 'accelerometer: the light''s reading after it');
  Move(Reads[3].Buffer[0], Event, SizeOf(Event));
  Check((StrPas(@Event.Name[0]) = 'als') and (Event.Values[0] = 345000), 'accelerometer: and it is named als');
  Driver.StopDevice(0);
  Feature := Bus.Features[4];
  Check((Feature[1] = 1) and (Feature[2] = 6), 'accelerometer: its stop turns it off (no events 1, D4 6)');
  for Index := 0 to 3 do
    Reads[Index].Free;
  Driver.Free;
  Completer.Free;
  Bus.Free;
end;

begin
  TestSmbusEmulation;
  TestI801Host;
  TestPiix4Host;
  TestPolicy;
  TestAt24;
  TestManifests;
  TestSensorHub;
  TestSensorHubAccelerometer;
  FinishChecks('I2C driver replay test');
end.
