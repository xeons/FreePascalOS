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
  The TPM host test: the TPM 2.0 commands byte for byte (Startup,
  SelfTest, GetCapability, PCR_Read, GetRandom, Shutdown) and the
  durations Linux gives them; answers parsed (a property, PCR banks with
  one unknown to the hash table sized by reading its PCR 0, command
  attributes with ContextSave given one handle, a PCR digest, random
  bytes, short answers refused); and the command response buffer
  driven against a played CRB device in its 5000h bytes at FED40000h
  (Intel PTT's layout): the setup (locality area, buffers, a buffer
  past its range cut, unequal overlapping sizes refused, no memory
  range), tpm2_auto_startup through TPM_RC_INITIALIZE and Startup,
  the PCR banks, GetRandom over short answers, TPM_RC_RETRY sent again
  after 20 and 40 ms, a command that never completes timed out and
  cancelled, the error bit, a locality that is never granted, the ACPI
  start method calling its _DSM, and Shutdown(STATE).

  No software TPM (swtpm) is used: the played device answers only
  what the driver asks.
}
program TpmTest;

{$mode objfpc}
{$pointermath on}

uses
  SysUtils,
  Firmware.TpmCommands,
  Drivers.TpmTransport,
  Drivers.TpmCrb;

const
  MemoryBase = $FED40000;
  MemoryBytes = $5000;
  ControlOffset = $40;
  BufferOffset = $80;
  BufferBytes = $F80;

var
  Failures: Integer = 0;
  Checks: Integer = 0;
  Memory: array[0..MemoryBytes - 1] of Byte;
  Now: QWord;
  Pauses: array[0..63] of LongWord;
  PauseCount: Integer;
  LastLog: string;
  { The played device. }
  NeedsStartup: Boolean;
  Started: Boolean;
  NeverComplete: Boolean;
  NeverGrant: Boolean;
  SetErrorBit: Boolean;
  RetriesLeft: Integer;
  RandomPerAnswer: Integer;
  AcpiStarts: Integer;
  LastShutdown: Integer;
  Commands: array[0..63] of LongWord;
  CommandCount: Integer;

procedure Check(Condition: Boolean; const What: string);
begin
  Inc(Checks);
  if not Condition then
  begin
    WriteLn('FAIL: ', What);
    Inc(Failures);
  end;
end;

procedure CheckNumber(Actual, Expected: Int64; const What: string);
begin
  Check(Actual = Expected, Format('%s: %d, expected %d', [What, Actual, Expected]));
end;

function HexOf(constref Buffer: TTpmBuffer): string;
var
  Index: LongWord;
begin
  Result := '';
  Index := 0;
  while Index < Buffer.Length do
  begin
    Result := Result + IntToHex(Buffer.Data[Index], 2);
    Inc(Index);
  end;
end;

function Clock: QWord;
begin
  Result := Now;
end;

procedure Pause(Milliseconds: LongWord);
begin
  if (Milliseconds > 1) and (PauseCount <= High(Pauses)) then
  begin
    Pauses[PauseCount] := Milliseconds;
    Inc(PauseCount);
  end;
  Inc(Now, Milliseconds);
end;

procedure Log(Context: Pointer; Text: PChar; HasNumber: Boolean; Number: Int64);
begin
  LastLog := StrPas(Text);
  if HasNumber then
    LastLog := LastLog + ' ' + IntToStr(Number);
end;

function At(Offset: LongWord): PByte;
begin
  Result := @Memory[Offset];
end;

function Little32(Offset: LongWord): LongWord;
begin
  Result := PLongWord(At(Offset))^;
end;

procedure SetLittle32(Offset, Value: LongWord);
begin
  PLongWord(At(Offset))^ := Value;
end;

{ --- The played TPM ------------------------------------------------- }

procedure Answer(Code: LongWord; Body: PByte; BodyBytes: LongWord);
var
  Response: PByte;
  Index: LongWord;
begin
  Response := At(BufferOffset);
  WriteBigEndian16(Response, TpmTagNoSessions);
  WriteBigEndian32(Response + 2, TpmHeaderSize + BodyBytes);
  WriteBigEndian32(Response + 6, Code);
  Index := 0;
  while Index < BodyBytes do
  begin
    Response[TpmHeaderSize + Index] := Body[Index];
    Inc(Index);
  end;
end;

procedure AnswerCode(Code: LongWord);
begin
  Answer(Code, nil, 0);
end;

procedure RunCommand;
var
  Command: PByte;
  Code, Capability, Property_, Count: LongWord;
  Body: array[0..255] of Byte;
  Bytes, Index: Integer;
  Algorithm: Word;
begin
  Command := At(BufferOffset);
  Code := ReadBigEndian32(Command + 6);
  if CommandCount <= High(Commands) then
  begin
    Commands[CommandCount] := Code;
    Inc(CommandCount);
  end;
  FillChar(Body, SizeOf(Body), 0);
  if RetriesLeft > 0 then
  begin
    Dec(RetriesLeft);
    AnswerCode(TpmResponseRetry);
    Exit;
  end;
  case Code of
    TpmCommandSelfTest:
      if NeedsStartup and not Started then
        AnswerCode(TpmResponseInitialize)
      else
        AnswerCode(0);
    TpmCommandStartup:
      begin
        Started := True;
        AnswerCode(0);
      end;
    TpmCommandShutdown:
      begin
        LastShutdown := ReadBigEndian16(Command + 10);
        AnswerCode(0);
      end;
    TpmCommandGetCapability:
      begin
        Capability := ReadBigEndian32(Command + 10);
        Property_ := ReadBigEndian32(Command + 14);
        Count := ReadBigEndian32(Command + 18);
        if Capability = TpmCapabilityProperties then
        begin
          WriteBigEndian32(@Body[1], Capability);
          WriteBigEndian32(@Body[5], 1);
          WriteBigEndian32(@Body[9], Property_);
          case Property_ of
            TpmPropertyTotalCommands: WriteBigEndian32(@Body[13], 3);
            TpmPropertyManufacturer: WriteBigEndian32(@Body[13], $494E5443);
          end;
          Answer(0, @Body[0], 17);
        end
        else if Capability = TpmCapabilityCommands then
        begin
          WriteBigEndian32(@Body[1], Capability);
          WriteBigEndian32(@Body[5], Count);
          WriteBigEndian32(@Body[9], $02000144);
          { ContextSave with cHandles 3, to be made 1. }
          WriteBigEndian32(@Body[13], $06000162);
          WriteBigEndian32(@Body[17], $0000017B);
          Answer(0, @Body[0], 9 + 4 * Count);
        end
        else if Capability = TpmCapabilityPcrs then
        begin
          WriteBigEndian32(@Body[1], Capability);
          WriteBigEndian32(@Body[5], 3);
          { SHA-1 none selected, SHA-256 all, 0099h (unknown) PCR 0. }
          WriteBigEndian16(@Body[9], TpmAlgorithmSha1);
          Body[11] := 3;
          WriteBigEndian16(@Body[15], TpmAlgorithmSha256);
          Body[17] := 3;
          Body[18] := $FF;
          Body[19] := $FF;
          Body[20] := $FF;
          WriteBigEndian16(@Body[21], $0099);
          Body[23] := 3;
          Body[24] := $01;
          Answer(0, @Body[0], 27);
        end;
      end;
    TpmCommandPcrRead:
      begin
        Algorithm := ReadBigEndian16(Command + 14);
        if Algorithm = TpmAlgorithmSha256 then
          Bytes := 32
        else
          Bytes := 24;
        WriteBigEndian32(@Body[0], 7);
        WriteBigEndian32(@Body[4], 1);
        WriteBigEndian16(@Body[8], Algorithm);
        Body[10] := 3;
        WriteBigEndian32(@Body[14], 1);
        WriteBigEndian16(@Body[18], Bytes);
        for Index := 0 to Bytes - 1 do
          Body[20 + Index] := Index;
        Answer(0, @Body[0], 20 + Bytes);
      end;
    TpmCommandGetRandom:
      begin
        Count := ReadBigEndian16(Command + 10);
        if Count > LongWord(RandomPerAnswer) then
          Count := RandomPerAnswer;
        WriteBigEndian16(@Body[0], Count);
        for Index := 0 to Integer(Count) - 1 do
          Body[2 + Index] := $A0 + Index;
        Answer(0, @Body[0], 2 + Count);
      end;
  else
    AnswerCode($143);
  end;
end;

function ReadRegister(Address: Pointer): LongWord;
begin
  Result := PLongWord(Address)^;
end;

procedure WriteRegister(Address: Pointer; Value: LongWord);
var
  Offset: LongWord;
begin
  Offset := LongWord(PByte(Address) - PByte(@Memory[0]));
  SetLittle32(Offset, Value);
  if Offset = CrbLocalityControl then
  begin
    if (Value and CrbLocalityRequestAccess) <> 0 then
    begin
      if not NeverGrant then
        SetLittle32(CrbLocalityState, CrbLocalityAssigned or CrbLocalityRegistersValid);
    end
    else if (Value and CrbLocalityRelinquish) <> 0 then
      SetLittle32(CrbLocalityState, CrbLocalityRegistersValid);
  end
  else if Offset = ControlOffset + CrbControlRequest then
    SetLittle32(Offset, 0)
  else if (Offset = ControlOffset + CrbControlStart) and ((Value and CrbStartInvoke) <> 0) then
  begin
    RunCommand;
    if SetErrorBit then
      SetLittle32(ControlOffset + CrbControlStatus, CrbStatusError);
    if not NeverComplete then
      SetLittle32(Offset, 0);
  end;
end;

function MapRange(Context: Pointer; Physical: QWord; Length: LongWord): PByte;
begin
  if (Physical < MemoryBase) or (Physical + Length > MemoryBase + MemoryBytes) then
    Exit(nil);
  Result := At(LongWord(Physical - MemoryBase));
end;

function AcpiStart(Context: Pointer): LongInt;
begin
  Inc(AcpiStarts);
  { The firmware runs the command (start method 2). }
  RunCommand;
  SetLittle32(ControlOffset + CrbControlStart, 0);
  Result := 0;
end;

procedure ResetDevice;
begin
  FillChar(Memory, SizeOf(Memory), 0);
  SetLittle32(ControlOffset + CrbControlCommandSize, BufferBytes);
  SetLittle32(ControlOffset + CrbControlCommandLow, MemoryBase + BufferOffset);
  SetLittle32(ControlOffset + CrbControlCommandHigh, 0);
  SetLittle32(ControlOffset + CrbControlResponseSize, BufferBytes);
  SetLittle32(ControlOffset + CrbControlResponseAddress, MemoryBase + BufferOffset);
  SetLittle32(CrbLocalityState, CrbLocalityRegistersValid);
  NeedsStartup := True;
  Started := False;
  NeverComplete := False;
  NeverGrant := False;
  SetErrorBit := False;
  RetriesLeft := 0;
  RandomPerAnswer := 128;
  AcpiStarts := 0;
  LastShutdown := -1;
  CommandCount := 0;
  PauseCount := 0;
  LastLog := '';
  Now := 1000;
end;

procedure PrepareCrb(out Crb: TTpmCrb; StartMethod: LongWord);
begin
  FillChar(Crb, SizeOf(Crb), 0);
  Crb.StartMethod := StartMethod;
  Crb.IsMsft0101 := StartMethod = TpmStartMethodCommandBuffer;
  Crb.Read := @ReadRegister;
  Crb.Write := @WriteRegister;
  Crb.AcpiStart := @AcpiStart;
  Crb.Clock := @Clock;
  Crb.Pause := @Pause;
  Crb.Log := @Log;
end;

{ --- Commands ------------------------------------------------------- }

procedure CheckCommands;
var
  Buffer: TTpmBuffer;
  Answer_: TTpmBuffer;
  Value: LongWord;
  Banks: TTpmBanks;
  Attributes: array[0..3] of LongWord;
  Digest: array[0..63] of Byte;
  DigestBytes: Word;
  Random: array[0..15] of Byte;
begin
  TpmBuildStartup(Buffer, TpmStartupClear);
  Check(HexOf(Buffer) = '80010000000C000001440000', 'TPM2_Startup(CLEAR): ' + HexOf(Buffer));
  TpmBuildSelfTest(Buffer, True);
  Check(HexOf(Buffer) = '80010000000B0000014301', 'TPM2_SelfTest(full): ' + HexOf(Buffer));
  TpmBuildShutdown(Buffer, TpmStartupState);
  Check(HexOf(Buffer) = '80010000000C000001450001', 'TPM2_Shutdown(STATE): ' + HexOf(Buffer));
  TpmBuildGetProperty(Buffer, TpmPropertyTotalCommands);
  Check(HexOf(Buffer) = '8001000000160000017A000000060000012900000001',
    'GetCapability(TPM_PT_TOTAL_COMMANDS): ' + HexOf(Buffer));
  TpmBuildGetPcrAllocation(Buffer);
  Check(HexOf(Buffer) = '8001000000160000017A000000050000000000000001', 'GetCapability(PCRS): ' + HexOf(Buffer));
  TpmBuildGetCommandAttributes(Buffer, 3);
  Check(HexOf(Buffer) = '8001000000160000017A000000020000011F00000003',
    'GetCapability(COMMANDS, 3): ' + HexOf(Buffer));
  TpmBuildPcrRead(Buffer, 10, TpmAlgorithmSha256);
  Check(HexOf(Buffer) = '8001000000140000017E00000001000B03000400', 'PCR_Read(10, SHA-256): ' + HexOf(Buffer));
  TpmBuildGetRandom(Buffer, 32);
  Check(HexOf(Buffer) = '80010000000C0000017B0020', 'GetRandom(32): ' + HexOf(Buffer));
  CheckNumber(TpmCommandDuration(TpmCommandSelfTest), 3000, 'SelfTest duration');
  CheckNumber(TpmCommandDuration(TpmCommandGetRandom), 2000, 'GetRandom duration');
  CheckNumber(TpmCommandDuration(TpmCommandCreatePrimary), 300000, 'CreatePrimary duration');
  CheckNumber(TpmCommandDuration(TpmCommandPcrRead), TpmDurationDefault, 'PCR_Read takes the default');

  { A property answer. }
  TpmResetBuffer(Answer_, TpmTagNoSessions, 0);
  TpmAppendByte(Answer_, 0);
  TpmAppendLongWord(Answer_, 6);
  TpmAppendLongWord(Answer_, 1);
  TpmAppendLongWord(Answer_, TpmPropertyManufacturer);
  TpmAppendLongWord(Answer_, $494E5443);
  CheckNumber(TpmParseProperty(Answer_, Value), 0, 'a property parses');
  CheckNumber(Value, $494E5443, 'its value (INTC)');
  WriteBigEndian32(@Answer_.Data[TpmHeaderSize + 5], 0);
  CheckNumber(TpmParseProperty(Answer_, Value), TpmErrorNoData, 'no property: ENODATA');
  Answer_.Length := TpmHeaderSize + 4;
  CheckNumber(TpmParseProperty(Answer_, Value), TpmErrorNoData, 'a short answer: ENODATA');

  { PCR banks: one more than the table holds. }
  TpmResetBuffer(Answer_, TpmTagNoSessions, 0);
  TpmAppendByte(Answer_, 0);
  TpmAppendLongWord(Answer_, 5);
  TpmAppendLongWord(Answer_, 9);
  CheckNumber(TpmParsePcrAllocation(Answer_, Banks), TpmErrorNoMemory, 'nine banks: out of bank capacity');

  { Command attributes. }
  TpmResetBuffer(Answer_, TpmTagNoSessions, 0);
  TpmAppendByte(Answer_, 0);
  TpmAppendLongWord(Answer_, 2);
  TpmAppendLongWord(Answer_, 2);
  TpmAppendLongWord(Answer_, $0E000165);
  TpmAppendLongWord(Answer_, $0000017B);
  CheckNumber(TpmParseCommandAttributes(Answer_, 2, @Attributes[0]), 0, 'two command attributes');
  CheckNumber(Attributes[0], $02000165, 'FlushContext given one handle');
  CheckNumber(TpmParseCommandAttributes(Answer_, 3, @Attributes[0]), TpmErrorFault, 'a count that differs');

  { A PCR digest of the wrong size. }
  TpmResetBuffer(Answer_, TpmTagNoSessions, 0);
  TpmAppendLongWord(Answer_, 1);
  TpmAppendLongWord(Answer_, 1);
  TpmAppendWord(Answer_, TpmAlgorithmSha1);
  TpmAppendByte(Answer_, 3);
  TpmAppendByte(Answer_, 0);
  TpmAppendByte(Answer_, 0);
  TpmAppendByte(Answer_, 1);
  TpmAppendLongWord(Answer_, 1);
  TpmAppendWord(Answer_, 20);
  FillChar(Digest, SizeOf(Digest), $5A);
  TpmAppendBytes(Answer_, @Digest[0], 20);
  CheckNumber(TpmParsePcrRead(Answer_, 20, @Digest[0], DigestBytes), 0, 'a SHA-1 digest');
  CheckNumber(TpmParsePcrRead(Answer_, 32, @Digest[0], DigestBytes), TpmErrorInvalid, 'expected 32 bytes');
  Answer_.Length := Answer_.Length - 1;
  CheckNumber(TpmParsePcrRead(Answer_, 20, @Digest[0], DigestBytes), TpmErrorInvalid, 'a digest cut short');

  { Random bytes: more than asked is cut, fewer than said refused. }
  TpmResetBuffer(Answer_, TpmTagNoSessions, 0);
  TpmAppendWord(Answer_, 8);
  TpmAppendBytes(Answer_, @Digest[0], 8);
  CheckNumber(TpmParseRandom(Answer_, 4, @Random[0]), 4, 'eight bytes when four were asked');
  CheckNumber(TpmParseRandom(Answer_, 16, @Random[0]), 8, 'eight bytes');
  WriteBigEndian16(@Answer_.Data[TpmHeaderSize], 12);
  CheckNumber(TpmParseRandom(Answer_, 16, @Random[0]), TpmErrorFault, 'twelve said, eight there');
end;

{ --- The command response buffer ----------------------------------- }

procedure CheckSetup;
var
  Crb: TTpmCrb;
  Ranges: array[0..1] of TCrbRange;
begin
  ResetDevice;
  PrepareCrb(Crb, TpmStartMethodCommandBuffer);
  Ranges[0].Start := MemoryBase;
  Ranges[0].Length := MemoryBytes;
  CheckNumber(SetUpCrb(Crb, @Ranges[0], 1, MemoryBase + ControlOffset, @MapRange), 0, 'CRB set up');
  Check(Crb.Head = At(0), 'the locality area 40h before the control area');
  Check(Crb.Command = At(BufferOffset), 'the command buffer');
  Check(Crb.Response = Crb.Command, 'one buffer for both');
  CheckNumber(Crb.CommandBytes, BufferBytes, 'its size');
  CheckNumber(Little32(CrbLocalityState), CrbLocalityRegistersValid, 'the locality given up after');

  ResetDevice;
  PrepareCrb(Crb, TpmStartMethodCommandBuffer);
  Ranges[0].Length := $1000;
  SetLittle32(ControlOffset + CrbControlResponseAddress, MemoryBase + BufferOffset);
  CheckNumber(SetUpCrb(Crb, @Ranges[0], 1, MemoryBase + ControlOffset, @MapRange), 0, 'a short range set up');
  CheckNumber(Crb.CommandBytes, BufferBytes, 'F80h fits in 1000h');
  SetLittle32(ControlOffset + CrbControlCommandSize, $2000);
  SetLittle32(ControlOffset + CrbControlResponseSize, $2000);
  CheckNumber(SetUpCrb(Crb, @Ranges[0], 1, MemoryBase + ControlOffset, @MapRange), 0,
    'a buffer past its range set up');
  CheckNumber(Crb.CommandBytes, $1000 - BufferOffset, 'cut to the range');
  Check(Pos('does not cover', LastLog) > 0, 'with the firmware bug message: ' + LastLog);

  ResetDevice;
  PrepareCrb(Crb, TpmStartMethodCommandBuffer);
  Ranges[0].Length := MemoryBytes;
  SetLittle32(ControlOffset + CrbControlResponseSize, $800);
  CheckNumber(SetUpCrb(Crb, @Ranges[0], 1, MemoryBase + ControlOffset, @MapRange), TpmErrorInvalid,
    'overlapping buffers of two sizes');

  ResetDevice;
  PrepareCrb(Crb, TpmStartMethodCommandBuffer);
  CheckNumber(SetUpCrb(Crb, @Ranges[0], 0, MemoryBase + ControlOffset, @MapRange), TpmErrorInvalid,
    'no memory range');

  ResetDevice;
  PrepareCrb(Crb, TpmStartMethodCommandBuffer);
  NeverGrant := True;
  CheckNumber(SetUpCrb(Crb, @Ranges[0], 1, MemoryBase + ControlOffset, @MapRange), TpmErrorTimedOut,
    'a locality never granted');
  Check(LastLog = 'TPM_LOC_STATE_x.requestAccess timed out', 'its message: ' + LastLog);
  Check(Now >= 1000 + TpmTimeoutC, 'after TPM2_TIMEOUT_C');

  ResetDevice;
  PrepareCrb(Crb, TpmStartMethodAcpi);
  CheckNumber(SetUpCrb(Crb, @Ranges[0], 1, MemoryBase + ControlOffset, @MapRange), 0, 'ACPI start set up');
  Check(Crb.Head = nil, 'no locality area for start method 2');
  Check(not CrbHasIdle(TpmStartMethodAcpi) and not CrbHasIdle(TpmStartMethodCommandBufferAcpi) and
    CrbHasIdle(TpmStartMethodCommandBuffer), 'idle only without the ACPI start');
end;

procedure StartTransport(out Crb: TTpmCrb; out Transport: TTpmTransport; StartMethod: LongWord);
var
  Ranges: array[0..0] of TCrbRange;
  Operations: TTpmTransportOperations;
begin
  ResetDevice;
  PrepareCrb(Crb, StartMethod);
  Ranges[0].Start := MemoryBase;
  Ranges[0].Length := MemoryBytes;
  SetUpCrb(Crb, @Ranges[0], 1, MemoryBase + ControlOffset, @MapRange);
  GetCrbOperations(Operations);
  InitializeTpmTransport(Transport, Operations, @Crb, @Clock, @Pause, @Log);
  CommandCount := 0;
end;

procedure CheckChip;
var
  Crb: TTpmCrb;
  Transport: TTpmTransport;
  Random: array[0..127] of Byte;
  Digest: array[0..63] of Byte;
  DigestBytes: Word;
  Buffer: TTpmBuffer;
begin
  StartTransport(Crb, Transport, TpmStartMethodCommandBuffer);
  CheckNumber(TpmBootstrap(Transport), 0, 'bootstrap');
  Check(Started, 'TPM2_Startup sent after TPM_RC_INITIALIZE');
  Check(LastLog = 'starting up the TPM manually', 'Linux''s message: ' + LastLog);
  CheckNumber(Commands[0], TpmCommandSelfTest, 'first the self test');
  CheckNumber(Commands[1], TpmCommandStartup, 'then the startup');
  CheckNumber(Commands[2], TpmCommandSelfTest, 'then the self test again');
  CheckNumber(Transport.CommandCount, 3, 'three command attributes');
  CheckNumber(Transport.CommandAttributes[1], $02000162, 'ContextSave given one handle');
  CheckNumber(Transport.Banks.Count, 2, 'two banks selected (SHA-1 none)');
  CheckNumber(Transport.Banks.Banks[0].Algorithm, TpmAlgorithmSha256, 'SHA-256 first');
  CheckNumber(Transport.Banks.Banks[0].DigestBytes, 32, 'its size from the table');
  CheckNumber(Transport.Banks.Banks[1].DigestBytes, 24, 'the unknown bank sized by PCR 0');
  CheckNumber(Commands[CommandCount - 1], TpmCommandPcrRead, 'which was read');
  CheckNumber(Little32(CrbLocalityState), CrbLocalityRegistersValid, 'the chip stopped after');

  CheckNumber(TpmStartChip(Transport), 0, 'chip started');
  RandomPerAnswer := 16;
  CommandCount := 0;
  CheckNumber(TpmGetRandom(Transport, @Random[0], 64), 64, 'sixty-four random bytes in 16-byte answers');
  CheckNumber(CommandCount, 4, 'four GetRandom commands');
  CheckNumber(Random[16], $A0, 'the second answer after the first');
  CommandCount := 0;
  CheckNumber(TpmGetRandom(Transport, @Random[0], 128), 96, 'six tries at most');
  CheckNumber(CommandCount, 6, 'six commands');
  CheckNumber(TpmGetRandom(Transport, @Random[0], 129), TpmErrorInvalid, 'more than 128 refused');
  CheckNumber(TpmReadPcr(Transport, 7, TpmAlgorithmSha256, @Digest[0], DigestBytes), 0, 'PCR 7 read');
  CheckNumber(DigestBytes, 32, 'a SHA-256 digest');
  CheckNumber(Digest[31], 31, 'its last byte');
  CheckNumber(TpmReadPcr(Transport, 7, TpmAlgorithmSha1, @Digest[0], DigestBytes), TpmErrorInvalid,
    'a bank not allocated');
  CheckNumber(TpmReadPcr(Transport, 24, TpmAlgorithmSha256, @Digest[0], DigestBytes), TpmErrorInvalid, 'PCR 24');

  RetriesLeft := 2;
  PauseCount := 0;
  TpmBuildGetProperty(Buffer, TpmPropertyManufacturer);
  CheckNumber(TpmTransmitCommand(Transport, Buffer, 0, nil), 0, 'TPM_RC_RETRY twice, then the answer');
  CheckNumber(PauseCount, 2, 'two waits');
  CheckNumber(Pauses[0], 20, 'first 20 ms');
  CheckNumber(Pauses[1], 40, 'then 40 ms');

  NeverComplete := True;
  Now := 0;
  TpmBuildGetProperty(Buffer, TpmPropertyManufacturer);
  CheckNumber(TpmTransmitCommand(Transport, Buffer, 0, nil), TpmErrorTimedOut, 'a command that never completes');
  Check(LastLog = 'Operation Timed out', 'Linux''s message: ' + LastLog);
  Check(Now >= 750, 'after GetCapability''s 750 ms');
  CheckNumber(Little32(ControlOffset + CrbControlCancel), CrbCancelInvoke, 'and cancelled');
  NeverComplete := False;
  SetLittle32(ControlOffset + CrbControlStart, 0);

  SetErrorBit := True;
  TpmBuildGetProperty(Buffer, TpmPropertyManufacturer);
  CheckNumber(TpmTransmitCommand(Transport, Buffer, 0, nil), TpmErrorIo, 'the error bit: EIO');
  SetErrorBit := False;
  SetLittle32(ControlOffset + CrbControlStatus, 0);

  TpmBuildGetProperty(Buffer, $999);
  WriteBigEndian32(@Buffer.Data[6], $199);
  CheckNumber(TpmTransmitCommand(Transport, Buffer, 0, 'reading nothing'), $143, 'an unknown command');
  Check(LastLog = 'A TPM error occurred reading nothing 323', 'its message: ' + LastLog);

  TpmShutdown(Transport, TpmStartupState);
  CheckNumber(LastShutdown, TpmStartupState, 'Shutdown(STATE)');
  TpmStopChip(Transport);

  StartTransport(Crb, Transport, TpmStartMethodAcpi);
  NeedsStartup := False;
  CheckNumber(TpmBootstrap(Transport), 0, 'start method 2 bootstrap');
  Check(AcpiStarts > 0, 'through the ACPI start _DSM');
  CheckNumber(CommandCount, 5, 'self test, three capabilities, PCR 0 of the unknown bank');
end;

begin
  CheckCommands;
  CheckSetup;
  CheckChip;
  if Failures > 0 then
  begin
    WriteLn('TPM TEST FAILED: ', Failures, ' of ', Checks, ' checks');
    Halt(1);
  end;
  WriteLn('TPM TEST PASSED (', Checks, ' checks)');
end.
