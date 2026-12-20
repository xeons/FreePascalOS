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
  The AMD power management controller's mailbox (the "PMC", the SMU
  firmware's door for the operating system on Ryzen mobile processors:
  Renoir, Cezanne, Rembrandt, Phoenix), as Linux's
  drivers/platform/x86/amd/pmc drives it (read for behaviour only).

  Where it is: the PMC's registers are 4 KiB at the base the SMN
  registers 13B102E8h (low: bits 31-20 kept) and 13B102ECh (high: bits
  15-0) give, plus 10000h. The SMN (the processor's internal register
  network) is reached through the root complex's (00:00.0) PCI
  configuration: the address written at 60h, the value read at 64h.
  The root complex's device id says which processor it is.

  A message (SendPmcMessage):
  1. wait until the response register (980h) is not 0 (the previous
     message answered);
  2. write 0 to it, the argument to 9BCh, the message to 538h;
  3. wait until the response register is not 0 again: 1 the message
     was done (an answer is then read back from the argument register a
     moment later), FCh busy, FDh a prerequisite missing, FEh unknown,
     FFh failed. Every wait gives up after a second.

  Messages: 02h the firmware's version (program, major, minor,
  revision bytes); 03h the OS hint (argument 1 going into suspend to
  idle: the SMU then takes the package to S0i3 once every core and
  device is idle; 0 coming out); 04h/05h the high and low halves of the
  DRAM address of its statistics table; 06h start and 07h reset its
  logging; 08h write the statistics out to that table; 09h which IP
  blocks it waits for (a mask).

  The statistics table (struct smu_metrics) starts with: table version,
  hint count, whether the last suspend reached S0i3, the time in S0i2,
  and pairs of (last, total) 64-bit microsecond counters: entering S0i3,
  resuming to the OS, in S0i3, in software DRIPS.

  The idle mask (a scratch register, D14h on Rembrandt and later, 94h
  on Cezanne) says which blocks were still busy when the last attempt
  was made.

  Plain Pascal over routines given in TPmcMailbox (host tested by
  tools/LaptopPlatformTest with a played mailbox).
}
unit Drivers.AmdPmcMailbox;

{$mode objfpc}
{$pointermath on}

interface

const
  { Root complex device ids (00:00.0, vendor 1022h). }
  AmdRootRenoir = $1630;
  AmdRootRembrandt = $14B5;
  AmdRootMendocino = $14D8;
  AmdRootPhoenix = $14E8;

  { SMN registers and the root complex's window onto them. }
  SmnIndexRegister = $60;
  SmnDataRegister = $64;
  PmcBaseLowSmn = $13B102E8;
  PmcBaseHighSmn = $13B102EC;
  PmcBaseLowMask = $FFF00000;
  PmcBaseHighMask = $0000FFFF;
  PmcBaseOffset = $10000;
  PmcMappingSize = $1000;

  { Mailbox registers (offsets in the PMC's 4 KiB). }
  PmcMessageRegister = $538;
  PmcResponseRegister = $980;
  PmcArgumentRegister = $9BC;
  PmcIdleMaskRembrandt = $D14;
  PmcIdleMaskRenoir = $94;

  { Messages. }
  PmcGetVersion = $02;
  PmcOsHint = $03;
  PmcLogDramAddressHigh = $04;
  PmcLogDramAddressLow = $05;
  PmcLogStart = $06;
  PmcLogReset = $07;
  PmcLogDumpData = $08;
  PmcGetSupportedConstraints = $09;

  { Responses. }
  PmcResponseOk = $01;
  PmcResponseRejectBusy = $FC;
  PmcResponseRejectPrerequisite = $FD;
  PmcResponseUnknownCommand = $FE;
  PmcResponseFailed = $FF;
  { SendPmcMessage's own: the mailbox did not answer within a second. }
  PmcResponseTimedOut = -1;

  PmcWaitMicroseconds = 1000000;
  PmcPollMicroseconds = 50;
  { Before reading an answer back. }
  PmcAnswerDelayMicroseconds = 2000;

  { struct smu_metrics' first fields. }
  PmcMetricsHeaderLength = 80;

type
  TPmcRead32 = function(Context: Pointer; Offset: LongWord): LongWord;
  TPmcWrite32 = procedure(Context: Pointer; Offset, Value: LongWord);
  TPmcStall = procedure(Microseconds: LongWord);

  TPmcMailbox = record
    Read32: TPmcRead32;
    Write32: TPmcWrite32;
    Stall: TPmcStall;
    Context: Pointer;
  end;

  TPmcVersion = record
    Program_: Byte;
    Major: Byte;
    Minor: Byte;
    Revision: Byte;
  end;

  TPmcMetrics = record
    TableVersion: LongWord;
    HintCount: LongWord;
    LastReachedS0i3: Boolean;
    S0i2Microseconds: LongWord;
    EnteringS0i3Last: QWord;
    EnteringS0i3Total: QWord;
    ResumeToOsLast: QWord;
    ResumeToOsTotal: QWord;
    InS0i3Last: QWord;
    InS0i3Total: QWord;
    InSoftwareDripsLast: QWord;
    InSoftwareDripsTotal: QWord;
  end;

{ Whether the root complex Device id is one whose mailbox is known. }
function PmcKnowsProcessor(RootDeviceId: Word): Boolean;
function PmcProcessorName(RootDeviceId: Word): PChar;
function PmcIdleMaskRegister(RootDeviceId: Word): LongWord;
{ The PMC's register base from the two SMN words. }
function PmcRegisterBase(LowWord, HighWord: LongWord): QWord;
{ Whether a response register value is one the mailbox gives (0 while a
  message runs, or a result): an unmapped address reads FFFFFFFFh. }
function PmcResponseLooksAlive(Value: LongWord): Boolean;

{ Sends Message with Argument; PmcResponseOk, another response, or
  PmcResponseTimedOut. With WantAnswer the argument register is read
  back into Answer. }
function SendPmcMessage(constref Mailbox: TPmcMailbox; Message: Byte; Argument: LongWord; WantAnswer: Boolean;
  out Answer: LongWord): LongInt;
procedure DecodePmcVersion(Value: LongWord; out Version: TPmcVersion);
function DecodePmcMetrics(Data: PByte; Length: LongWord; out Metrics: TPmcMetrics): Boolean;
function PmcResponseName(Response: LongInt): PChar;

implementation

{ Plain units (host tests too): no runtime fill routine. }
procedure ClearBytes(Target: Pointer; Count: PtrUInt);
var
  Index: PtrUInt;
begin
  for Index := 1 to Count do
    PByte(Target)[Index - 1] := 0;
end;


function PmcKnowsProcessor(RootDeviceId: Word): Boolean;
begin
  Result := (RootDeviceId = AmdRootRenoir) or (RootDeviceId = AmdRootRembrandt) or
    (RootDeviceId = AmdRootMendocino) or (RootDeviceId = AmdRootPhoenix);
end;

function PmcProcessorName(RootDeviceId: Word): PChar;
begin
  case RootDeviceId of
    AmdRootRenoir: Result := 'Renoir/Cezanne';
    AmdRootRembrandt: Result := 'Rembrandt';
    AmdRootMendocino: Result := 'Mendocino';
    AmdRootPhoenix: Result := 'Phoenix';
  else
    Result := 'unknown';
  end;
end;

function PmcIdleMaskRegister(RootDeviceId: Word): LongWord;
begin
  if RootDeviceId = AmdRootRenoir then
    Result := PmcIdleMaskRenoir
  else
    Result := PmcIdleMaskRembrandt;
end;

function PmcRegisterBase(LowWord, HighWord: LongWord): QWord;
begin
  Result := (QWord(HighWord and PmcBaseHighMask) shl 32) or (LowWord and PmcBaseLowMask);
  if Result <> 0 then
    Result := Result + PmcBaseOffset;
end;

function PmcResponseLooksAlive(Value: LongWord): Boolean;
begin
  Result := (Value = 0) or (Value = PmcResponseOk) or ((Value >= PmcResponseRejectBusy) and (Value <= PmcResponseFailed));
end;

{ Waits until the response register is not 0; its value, or 0 if it
  stayed 0 for a second. }
function WaitForResponse(constref Mailbox: TPmcMailbox): LongWord;
var
  Waited: LongWord;
begin
  Waited := 0;
  repeat
    Result := Mailbox.Read32(Mailbox.Context, PmcResponseRegister);
    if Result <> 0 then
      Exit;
    Mailbox.Stall(PmcPollMicroseconds);
    Inc(Waited, PmcPollMicroseconds);
  until Waited >= PmcWaitMicroseconds;
  Result := 0;
end;

function SendPmcMessage(constref Mailbox: TPmcMailbox; Message: Byte; Argument: LongWord; WantAnswer: Boolean;
  out Answer: LongWord): LongInt;
var
  Response: LongWord;
begin
  Answer := 0;
  if WaitForResponse(Mailbox) = 0 then
    Exit(PmcResponseTimedOut);
  Mailbox.Write32(Mailbox.Context, PmcResponseRegister, 0);
  Mailbox.Write32(Mailbox.Context, PmcArgumentRegister, Argument);
  Mailbox.Write32(Mailbox.Context, PmcMessageRegister, Message);
  Response := WaitForResponse(Mailbox);
  if Response = 0 then
    Exit(PmcResponseTimedOut);
  Result := LongInt(Response and $FF);
  if (Result = PmcResponseOk) and WantAnswer then
  begin
    Mailbox.Stall(PmcAnswerDelayMicroseconds);
    Answer := Mailbox.Read32(Mailbox.Context, PmcArgumentRegister);
  end;
end;

procedure DecodePmcVersion(Value: LongWord; out Version: TPmcVersion);
begin
  Version.Program_ := Byte(Value shr 24);
  Version.Major := Byte(Value shr 16);
  Version.Minor := Byte(Value shr 8);
  Version.Revision := Byte(Value);
end;

function Read32(Data: PByte): LongWord;
begin
  Result := Data[0] or (LongWord(Data[1]) shl 8) or (LongWord(Data[2]) shl 16) or (LongWord(Data[3]) shl 24);
end;

function Read64(Data: PByte): QWord;
begin
  Result := Read32(Data) or (QWord(Read32(Data + 4)) shl 32);
end;

function DecodePmcMetrics(Data: PByte; Length: LongWord; out Metrics: TPmcMetrics): Boolean;
begin
  ClearBytes(@Metrics, SizeOf(Metrics));
  Result := Length >= PmcMetricsHeaderLength;
  if not Result then
    Exit;
  Metrics.TableVersion := Read32(Data);
  Metrics.HintCount := Read32(Data + 4);
  Metrics.LastReachedS0i3 := Read32(Data + 8) <> 0;
  Metrics.S0i2Microseconds := Read32(Data + 12);
  Metrics.EnteringS0i3Last := Read64(Data + 16);
  Metrics.EnteringS0i3Total := Read64(Data + 24);
  Metrics.ResumeToOsLast := Read64(Data + 32);
  Metrics.ResumeToOsTotal := Read64(Data + 40);
  Metrics.InS0i3Last := Read64(Data + 48);
  Metrics.InS0i3Total := Read64(Data + 56);
  Metrics.InSoftwareDripsLast := Read64(Data + 64);
  Metrics.InSoftwareDripsTotal := Read64(Data + 72);
end;

function PmcResponseName(Response: LongInt): PChar;
begin
  case Response of
    PmcResponseOk: Result := 'done';
    PmcResponseRejectBusy: Result := 'busy';
    PmcResponseRejectPrerequisite: Result := 'a prerequisite is missing';
    PmcResponseUnknownCommand: Result := 'unknown message';
    PmcResponseFailed: Result := 'failed';
    PmcResponseTimedOut: Result := 'no answer within a second';
  else
    Result := 'unexpected response';
  end;
end;

end.
