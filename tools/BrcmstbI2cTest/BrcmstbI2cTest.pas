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
  Drivers.BrcmstbI2c against Linux 7.3.7's i2c-brcmstb.c (polling),
  drm_do_probe_ddc_edid and the SCDC helpers compiled on the host with a
  model of the controller, an E-DDC EEPROM and an SCDC sink
  (make-brcmstb-i2c-values.py writes BrcmstbI2cTest.Linux.inc): each
  scenario's register reads are replayed from Linux's run, and every
  read's offset, every write and every clock reading must come in the
  same order with the same values; then the results and bytes read.
}
program BrcmstbI2cTest;

{$mode objfpc}{$H+}

uses
  SysUtils,
  Drivers.BrcmstbI2c;

type
  TBscStep = record
    Kind: LongWord;
    Offset: LongWord;
    Value: LongWord;
  end;

var
  Checks: LongInt = 0;
  Failures: LongInt = 0;
  ScenarioName: string;
  Steps: array of TBscStep;
  Position: LongInt;
  Bus: TBscBus;
  Messages: array[0..7] of TI2cMessage;
  MessageData: array[0..7, 0..255] of Byte;
  MessageCount: LongInt;
  ReadBuffer: array[0..1023] of Byte;

procedure Check(Condition: Boolean; const What: string);
begin
  Inc(Checks);
  if not Condition then
  begin
    Inc(Failures);
    if Failures <= 40 then
      WriteLn('FAIL ', ScenarioName, ': ', What);
  end;
end;

function NextStep(Kind: LongWord; const What: string): LongInt;
begin
  if Position > High(Steps) then
  begin
    Check(False, What + ' after Linux''s last step');
    Exit(-1);
  end;
  Result := Position;
  Inc(Position);
  Check(Steps[Result].Kind = Kind, Format('step %d is %s, Linux''s is kind %d offset $%x',
    [Result, What, Steps[Result].Kind, Steps[Result].Offset]));
end;

function TestRead(Context: Pointer; Offset: LongWord): LongWord;
var
  Index: LongInt;
begin
  Index := NextStep(0, Format('a read of $%x', [Offset]));
  if Index < 0 then
    Exit(0);
  Check(Steps[Index].Offset = Offset, Format('step %d reads $%x, Linux $%x', [Index, Offset, Steps[Index].Offset]));
  Result := Steps[Index].Value;
end;

procedure TestWrite(Context: Pointer; Offset, Value: LongWord);
var
  Index: LongInt;
begin
  Index := NextStep(1, Format('a write of $%x to $%x', [Int64(Value), Int64(Offset)]));
  if Index < 0 then
    Exit;
  Check((Steps[Index].Offset = Offset) and (Steps[Index].Value = Value),
    Format('step %d writes $%x to $%x, Linux $%x to $%x', [Index, Int64(Value), Int64(Offset),
    Int64(Steps[Index].Value), Int64(Steps[Index].Offset)]));
end;

function TestMilliseconds(Context: Pointer): QWord;
var
  Index: LongInt;
begin
  Index := NextStep(2, 'a clock reading');
  if Index < 0 then
    Exit(0);
  Result := Steps[Index].Value;
end;

procedure StartScenario(const Name: string; const Expected: array of TBscStep; Hertz: LongWord);
var
  Access: TBscAccess;
  Index: LongInt;
begin
  ScenarioName := Name;
  SetLength(Steps, Length(Expected));
  for Index := 0 to High(Expected) do
    Steps[Index] := Expected[Index];
  Position := 0;
  Access.Context := nil;
  Access.Read := @TestRead;
  Access.Write := @TestWrite;
  Access.Milliseconds := @TestMilliseconds;
  InitializeBscBus(Bus, Access, Hertz, 4);
end;

procedure EndScenario;
begin
  Check(Position = Length(Steps), Format('%d steps of Linux''s %d', [Position, Length(Steps)]));
end;

procedure CheckBytes(const Expected: array of Byte; const What: string);
var
  Index: LongInt;
begin
  for Index := 0 to High(Expected) do
    Check(ReadBuffer[Index] = Expected[Index], Format('%s byte %d: %d, Linux %d', [What, Index, ReadBuffer[Index],
      Expected[Index]]));
end;

procedure CheckEdid(Block, Length: LongWord; Expected: LongInt; const Bytes: array of Byte);
begin
  FillChar(ReadBuffer, SizeOf(ReadBuffer), $EE);
  Check(ReadDdcEdidBlock(Bus, Block, @ReadBuffer[0], Length) = Expected, Format('EDID block %d result', [Block]));
  CheckBytes(Bytes, 'EDID');
end;

procedure CheckScdcRead(Offset, Size: LongWord; Expected: LongInt; const Bytes: array of Byte);
begin
  FillChar(ReadBuffer, SizeOf(ReadBuffer), $EE);
  Check(ReadScdc(Bus, Offset, @ReadBuffer[0], Size) = Expected, Format('SCDC read of $%x result', [Offset]));
  CheckBytes(Bytes, 'SCDC');
end;

procedure CheckScdcWrite(Offset: LongWord; const Data: array of Byte; Expected: LongInt);
var
  Buffer: array[0..31] of Byte;
  Index: LongInt;
begin
  for Index := 0 to High(Data) do
    Buffer[Index] := Data[Index];
  Check(WriteScdc(Bus, Offset, @Buffer[0], Length(Data)) = Expected, Format('SCDC write of $%x result', [Offset]));
end;

procedure CheckScdcBit(Ratio, Enable: Boolean; Expected: LongInt);
var
  Done: Boolean;
begin
  if Ratio then
    Done := SetScdcHighClockRatio(Bus, Enable)
  else
    Done := SetScdcScrambling(Bus, Enable);
  Check(Ord(Done) = Expected, 'SCDC bit result');
end;

procedure CheckScdcStatus(Expected: LongInt);
begin
  Check(Ord(ScdcScramblingActive(Bus)) = Expected, 'SCDC status');
end;

procedure ClearMessages;
begin
  MessageCount := 0;
  FillChar(ReadBuffer, SizeOf(ReadBuffer), $EE);
end;

procedure AddMessage(Address, Flags, Length: LongWord; const Data: array of Byte);
var
  Index: LongInt;
  Offset: LongWord;
begin
  Messages[MessageCount].Address := Address;
  Messages[MessageCount].Flags := Flags;
  Messages[MessageCount].Length := Length;
  if (Flags and I2cMessageRead) <> 0 then
  begin
    { Reads land one after the other in the read buffer. }
    Offset := 0;
    for Index := 0 to MessageCount - 1 do
      if (Messages[Index].Flags and I2cMessageRead) <> 0 then
        Inc(Offset, Messages[Index].Length);
    Messages[MessageCount].Buffer := @ReadBuffer[Offset];
  end
  else
  begin
    for Index := 0 to High(Data) do
      MessageData[MessageCount, Index] := Data[Index];
    Messages[MessageCount].Buffer := @MessageData[MessageCount, 0];
  end;
  Inc(MessageCount);
end;

procedure CheckRaw(Expected: LongInt; const Bytes: array of Byte);
begin
  Check(TransferBsc(Bus, @Messages[0], MessageCount) = Expected, 'transfer result');
  CheckBytes(Bytes, 'transfer');
end;

{$i BrcmstbI2cTest.Linux.inc}

begin
  RunScenarios;
  if Failures > 0 then
  begin
    WriteLn('BRCMSTB I2C TEST: ', Failures, ' of ', Checks, ' checks failed');
    Halt(1);
  end;
  WriteLn('BRCMSTB I2C TEST: ', Checks, ' checks passed');
end.
