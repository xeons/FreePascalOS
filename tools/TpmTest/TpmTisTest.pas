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
  The TPM FIFO (TIS) host test, part of make tpm-test: Drivers.TpmTis
  over a played register file at FED40000h with the TIS state machine
  (localities with ACCESS's request and active bits; STS's commandReady,
  reception with dataExpect, tpmGo, execution, completion with
  dataAvail, responseRetry and the burst count; the data FIFO) and a
  small played TPM 2.0 behind it. Checked: the setup (DID_VID, startup
  wait, the interrupt sources without the global enable, tpm2_probe, the
  TIS timeouts then TPM 2.0's after the bootstrap), commands sent in
  bursts and answers read in bursts, data left over re-read through
  responseRetry, a command never done cancelled with commandReady, a
  locality never granted, a chip that never shows access valid, the
  iTPM probe (Intel's dataExpect flaw), the invalid status logged once,
  Infineon's stsValid retry exhausted, Winbond's and STM's cancel
  states, a TPM 1.2 answer, a zero burst count, and
  tpm2_get_pcr_allocation's -EFAULT after an unknown bank.
}
program TpmTisTest;

{$mode objfpc}
{$pointermath on}

uses
  SysUtils,
  Firmware.TpmCommands,
  Drivers.TpmTransport,
  Drivers.TpmTis;

type
  TFifoState = (FifoIdle, FifoReady, FifoReception, FifoExecution, FifoCompletion);

var
  Failures: Integer = 0;
  Checks: Integer = 0;
  Now: QWord;
  Logs: array[0..63] of string;
  LogCount: Integer;
  { The played chip. }
  VendorDevice: LongWord;
  Capabilities: LongWord;
  InterruptEnable: LongWord;
  ActiveLocality: Integer;
  NeverGrant, NeverValid, NeverDone, ItpmFlaw, ItpmFlawOld, DropValid, ZeroBurst, Tpm12, LeftOverOnce, BadPcrs: Boolean;
  Burst: Word;
  State: TFifoState;
  Incoming: array[0..4095] of Byte;
  IncomingCount: LongWord;
  Outgoing: array[0..4095] of Byte;
  OutgoingCount, OutgoingRead: LongWord;
  ExecutionReads: Integer;
  SentBytes: LongWord;
  ReadyWrites, RetryWrites, GoWrites, RelinquishWrites, RequestWrites: Integer;
  LastCommand: LongWord;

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

function Logged(const Text: string): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to LogCount - 1 do
    if Pos(Text, Logs[Index]) > 0 then
      Exit(True);
  Result := False;
end;

function CountLogged(const Text: string): Integer;
var
  Index: Integer;
begin
  Result := 0;
  for Index := 0 to LogCount - 1 do
    if Pos(Text, Logs[Index]) > 0 then
      Inc(Result);
end;

function Clock: QWord;
begin
  Result := Now;
end;

procedure Pause(Milliseconds: LongWord);
begin
  Inc(Now, Milliseconds);
end;

procedure Log(Context: Pointer; Text: PChar; HasNumber: Boolean; Number: Int64);
var
  Line: string;
begin
  Line := StrPas(Text);
  if HasNumber then
    Line := Line + ' ' + IntToStr(Number);
  if LogCount <= High(Logs) then
  begin
    Logs[LogCount] := Line;
    Inc(LogCount);
  end;
end;

{ --- The played TPM -------------------------------------------------- }

procedure Answer(Code: LongWord; Body: PByte; BodyBytes: LongWord);
var
  Index: LongWord;
begin
  if Tpm12 then
    WriteBigEndian16(@Outgoing[0], $00C4)
  else
    WriteBigEndian16(@Outgoing[0], TpmTagNoSessions);
  WriteBigEndian32(@Outgoing[2], TpmHeaderSize + BodyBytes);
  WriteBigEndian32(@Outgoing[6], Code);
  for Index := 1 to BodyBytes do
    Outgoing[TpmHeaderSize + Index - 1] := Body[Index - 1];
  OutgoingCount := TpmHeaderSize + BodyBytes;
  OutgoingRead := 0;
end;

procedure RunCommand;
var
  Body: array[0..63] of Byte;
  Capability, Property_: LongWord;
begin
  FillChar(Body, SizeOf(Body), 0);
  LastCommand := ReadBigEndian32(@Incoming[6]);
  case LastCommand of
    TpmCommandGetCapability:
      begin
        Capability := ReadBigEndian32(@Incoming[10]);
        Property_ := ReadBigEndian32(@Incoming[14]);
        WriteBigEndian32(@Body[1], Capability);
        if Capability = TpmCapabilityProperties then
        begin
          WriteBigEndian32(@Body[5], 1);
          WriteBigEndian32(@Body[9], Property_);
          WriteBigEndian32(@Body[13], 1);
          Answer(0, @Body[0], 17);
        end
        else if Capability = TpmCapabilityCommands then
        begin
          WriteBigEndian32(@Body[5], 1);
          WriteBigEndian32(@Body[9], $0000017B);
          Answer(0, @Body[0], 13);
        end
        else
        begin
          { Two banks: an unknown one (PCR 0 read to size it), then one
            whose selection runs past the answer when BadPcrs. }
          WriteBigEndian32(@Body[5], 2);
          WriteBigEndian16(@Body[9], $0099);
          Body[11] := 3;
          Body[12] := 1;
          WriteBigEndian16(@Body[15], TpmAlgorithmSha256);
          Body[17] := 3;
          Body[18] := $FF;
          if BadPcrs then
            Answer(0, @Body[0], 16)
          else
            Answer(0, @Body[0], 21);
        end;
      end;
    TpmCommandPcrRead:
      begin
        WriteBigEndian32(@Body[0], 1);
        WriteBigEndian32(@Body[4], 1);
        WriteBigEndian16(@Body[8], ReadBigEndian16(@Incoming[14]));
        Body[10] := 3;
        WriteBigEndian32(@Body[14], 1);
        WriteBigEndian16(@Body[18], 24);
        Answer(0, @Body[0], 44);
      end;
  else
    Answer(0, nil, 0);
  end;
end;

{ --- The register file ------------------------------------------------ }

function StatusByte: Byte;
begin
  case State of
    FifoReady: Result := TisStatusValid or TisStatusCommandReady;
    FifoReception:
      begin
        Result := TisStatusValid;
        if not ItpmFlaw and not (ItpmFlawOld and (IncomingCount >= 2) and (Incoming[1] = $C1)) and
           ((IncomingCount < 6) or (IncomingCount < ReadBigEndian32(@Incoming[2]))) then
          Result := Result or TisStatusDataExpect;
        if DropValid then
          Result := Result and not TisStatusValid;
      end;
    FifoExecution:
      begin
        Result := TisStatusValid;
        if not NeverDone then
        begin
          Dec(ExecutionReads);
          if ExecutionReads <= 0 then
          begin
            RunCommand;
            State := FifoCompletion;
          end;
        end;
      end;
    FifoCompletion:
      begin
        Result := TisStatusValid;
        if OutgoingRead < OutgoingCount then
          Result := Result or TisStatusDataAvailable;
      end;
  else
    Result := TisStatusValid;
  end;
end;

function Read8(Context: Pointer; Offset: LongWord): Byte;
var
  Locality: Integer;
begin
  Locality := Offset shr TisLocalityShift;
  Offset := Offset and $FFF;
  Result := 0;
  case Offset of
    TisAccess:
      begin
        if not NeverValid then
          Result := TisAccessValid;
        if ActiveLocality = Locality then
          Result := Result or TisAccessActiveLocality;
      end;
    TisStatus:
      if ActiveLocality <> Locality then
        Result := $FF
      else
        Result := StatusByte;
    TisDataFifo:
      if (State = FifoCompletion) and (OutgoingRead < OutgoingCount) then
      begin
        Result := Outgoing[OutgoingRead];
        Inc(OutgoingRead);
        if (OutgoingRead = OutgoingCount) and LeftOverOnce then
        begin
          { One byte too many the first time: data left over. }
          LeftOverOnce := False;
          Inc(OutgoingCount);
        end;
      end;
    TisRevision: Result := 1;
  end;
end;

function Read16(Context: Pointer; Offset: LongWord): Word;
begin
  if (Offset and $FFF) = TisDeviceVendor then
    Result := Word(VendorDevice)
  else
    Result := 0;
end;

function Read32(Context: Pointer; Offset: LongWord): LongWord;
begin
  case Offset and $FFF of
    TisDeviceVendor: Result := VendorDevice;
    TisInterruptEnable: Result := InterruptEnable;
    TisInterfaceCapability: Result := Capabilities;
    TisStatus:
      begin
        Result := Read8(Context, Offset);
        if not ZeroBurst and ((State = FifoReady) or (State = FifoReception) or (State = FifoCompletion)) then
          Result := Result or (LongWord(Burst) shl 8);
      end;
  else
    Result := 0;
  end;
end;

procedure Write8(Context: Pointer; Offset: LongWord; Value: Byte);
var
  Locality: Integer;
begin
  Locality := Offset shr TisLocalityShift;
  case Offset and $FFF of
    TisAccess:
      if Value = TisAccessRequestUse then
      begin
        Inc(RequestWrites);
        if not NeverGrant then
          ActiveLocality := Locality;
      end
      else if Value = TisAccessActiveLocality then
      begin
        Inc(RelinquishWrites);
        if ActiveLocality = Locality then
          ActiveLocality := -1;
      end;
    TisStatus:
      if Value = TisStatusCommandReady then
      begin
        Inc(ReadyWrites);
        State := FifoReady;
        IncomingCount := 0;
        OutgoingCount := 0;
      end
      else if Value = TisStatusGo then
      begin
        Inc(GoWrites);
        SentBytes := IncomingCount;
        State := FifoExecution;
        ExecutionReads := 3;
      end
      else if Value = TisStatusResponseRetry then
      begin
        Inc(RetryWrites);
        OutgoingRead := 0;
        Dec(OutgoingCount, OutgoingCount - ReadBigEndian32(@Outgoing[2]));
      end;
    TisDataFifo:
      if (State = FifoReady) or (State = FifoReception) then
      begin
        State := FifoReception;
        Incoming[IncomingCount] := Value;
        Inc(IncomingCount);
      end;
  end;
end;

procedure Write32(Context: Pointer; Offset: LongWord; Value: LongWord);
begin
  if (Offset and $FFF) = TisInterruptEnable then
    InterruptEnable := Value;
end;

procedure ResetChip(Vendor: LongWord);
begin
  VendorDevice := Vendor;
  Capabilities := TisCapabilityBurstCountStatic or TisCapabilityDataAvailableInterrupt or
    TisCapabilityStatusValidInterrupt or TisCapabilityLocalityChangeInterrupt or TisCapabilityCommandReadyInterrupt;
  InterruptEnable := TisGlobalInterruptEnable or $100;
  ActiveLocality := -1;
  NeverGrant := False;
  NeverValid := False;
  NeverDone := False;
  ItpmFlaw := False;
  ItpmFlawOld := False;
  DropValid := False;
  ZeroBurst := False;
  Tpm12 := False;
  LeftOverOnce := False;
  BadPcrs := False;
  Burst := 8;
  State := FifoIdle;
  IncomingCount := 0;
  OutgoingCount := 0;
  ReadyWrites := 0;
  RetryWrites := 0;
  GoWrites := 0;
  RelinquishWrites := 0;
  RequestWrites := 0;
  LogCount := 0;
end;

procedure PrepareTis(out Tis: TTpmTis; out Transport: TTpmTransport);
var
  Operations: TTpmTransportOperations;
begin
  FillChar(Tis, SizeOf(Tis), 0);
  Tis.Read8 := @Read8;
  Tis.Read16 := @Read16;
  Tis.Read32 := @Read32;
  Tis.Write8 := @Write8;
  Tis.Write32 := @Write32;
  Tis.Clock := @Clock;
  Tis.Pause := @Pause;
  Tis.Log := @Log;
  GetTisOperations(Operations);
  InitializeTpmTransport(Transport, Operations, @Tis, @Clock, @Pause, @Log);
end;

{$include TpmTisChecks.inc}

begin
  CheckSetup;
  CheckCommands;
  CheckFaults;
  CheckVendors;
  if Failures = 0 then
    WriteLn('TPM TIS TEST PASSED (', Checks, ' checks)')
  else
  begin
    WriteLn('TPM TIS TEST FAILED (', Failures, ' of ', Checks, ' checks)');
    Halt(1);
  end;
end.
