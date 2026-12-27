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
  A TPM 2.0 chip's commands over its transport (Linux 7.3.7's
  tpm-interface.c, tpm-chip.c and tpm2-cmd.c), whatever the transport
  (Drivers.TpmCrb's command response buffer, Drivers.TpmTis's FIFO):

  - Sending (tpm_try_transmit): the command's length checked against
    the buffer, sent, its completion polled every millisecond for the
    command's duration (TpmCommandDuration), a cancelled request
    "Operation Canceled", a late one cancelled and "Operation Timed
    out"; the answer must be as long as its header says.
  - tpm_transmit: TPM_RC_RETRY and TPM_RC_TESTING (except for
    TPM2_SelfTest) send the command again after 20 ms, doubling, until
    more than 2 s ("in retry loop", "self test is still running").
  - tpm_transmit_cmd: an answer's response code (logged as "A TPM error
    (%d) occurred <what>" unless 0, disabled, deactivated or testing)
    and its body's least length.
  - Starting and stopping the chip around commands (tpm_chip_start:
    locality 0, then command ready; tpm_chip_stop: idle, then the
    locality given up).
  - tpm2_auto_startup: TPM2_SelfTest (quick, then full), with
    TPM_RC_INITIALIZE TPM2_Startup(CLEAR) ("starting up the TPM
    manually") and the self test again; the command attributes
    (TPM_PT_TOTAL_COMMANDS, then TPM2_CAP_COMMANDS); a failure there is
    the field failure mode, TPM_RC_UPGRADE or no data the field upgrade
    mode ("requires firmware upgrade"), where the driver goes on
    without the random number generator or PCR banks.
  - tpm2_get_pcr_allocation with tpm2_init_bank_info (an unknown bank's
    digest size from reading its PCR 0), tpm2_pcr_read, tpm2_get_random
    (up to 128 bytes, at most 6 tries), tpm2_get_tpm_pt and
    tpm2_shutdown.

  Linux's HMAC sessions (TCG_TPM2_HMAC) are not done: GetRandom goes
  without a session, as Linux does with that option off. The waits and
  the log are the caller's routines, so the TPM host test runs this
  over a played chip.
}
unit Drivers.TpmTransport;

{$mode objfpc}
{$pointermath on}

interface

uses
  Firmware.TpmCommands;

const
  { As many attributes as one 4096-byte answer holds. }
  TpmMaximumCommands = (TpmBufferSize - TpmHeaderSize - 9) div 4;

type
  TTpmStatusRoutine = function(Context: Pointer): Byte;
  { The bytes of the command sent; 0 or an error. }
  TTpmSendRoutine = function(Context: Pointer; Data: PByte; Length: LongWord): LongInt;
  { The answer into Data (Capacity bytes): its length or an error. }
  TTpmReceiveRoutine = function(Context: Pointer; Data: PByte; Capacity: LongWord): LongInt;
  TTpmCancelRoutine = procedure(Context: Pointer);
  TTpmCanceledRoutine = function(Context: Pointer; Status: Byte): Boolean;
  TTpmStateRoutine = function(Context: Pointer): LongInt;
  TTpmLocalityRoutine = function(Context: Pointer; Locality: LongInt): LongInt;
  TTpmClockRoutine = function: QWord;
  TTpmPauseRoutine = procedure(Milliseconds: LongWord);
  { A message of the chip's (Number appended when HasNumber). }
  TTpmLogRoutine = procedure(Context: Pointer; Text: PChar; HasNumber: Boolean; Number: Int64);

  TTpmTransportOperations = record
    Status: TTpmStatusRoutine;
    Send: TTpmSendRoutine;
    Receive: TTpmReceiveRoutine;
    Cancel: TTpmCancelRoutine;
    RequestCanceled: TTpmCanceledRoutine;
    { nil: nothing to do (tpm_go_idle, tpm_cmd_ready). }
    GoIdle: TTpmStateRoutine;
    CommandReady: TTpmStateRoutine;
    { The locality given (below 0 an error); nil: none. }
    RequestLocality: TTpmLocalityRoutine;
    RelinquishLocality: TTpmLocalityRoutine;
    CompleteMask: Byte;
    CompleteValue: Byte;
    { tpm2_get_timeouts: the TPM 2.0 timeouts take over from the
      transport's own (TIS); nil: nothing to do. }
    SetTpm2Timeouts: TTpmCancelRoutine;
  end;

  PTpmTransport = ^TTpmTransport;
  TTpmTransport = record
    Operations: TTpmTransportOperations;
    Context: Pointer;
    Clock: TTpmClockRoutine;
    Pause: TTpmPauseRoutine;
    Log: TTpmLogRoutine;
    Locality: LongInt;
    { The chip's state after tpm2_auto_startup. }
    FirmwareUpgrade: Boolean;
    CommandCount: LongWord;
    CommandAttributes: array[0..TpmMaximumCommands - 1] of LongWord;
    Banks: TTpmBanks;
    { One command and its answer at a time (the chip's mutex is the
      caller's). }
    Buffer: TTpmBuffer;
  end;

procedure InitializeTpmTransport(out Transport: TTpmTransport; constref Operations: TTpmTransportOperations;
  Context: Pointer; Clock: TTpmClockRoutine; Pause: TTpmPauseRoutine; Log: TTpmLogRoutine);

{ tpm_transmit: the answer's length, or an error. }
function TpmTransmit(var Transport: TTpmTransport; var Buffer: TTpmBuffer): LongInt;
{ tpm_transmit_cmd: 0, the TPM's response code, or an error.
  Description nil: no message for a response code. }
function TpmTransmitCommand(var Transport: TTpmTransport; var Buffer: TTpmBuffer; MinimumBody: LongWord;
  Description: PChar): LongInt;

function TpmStartChip(var Transport: TTpmTransport): LongInt;
procedure TpmStopChip(var Transport: TTpmTransport);

{ tpm2_probe (the chip started): 0 (IsTpm2 from the answer's tag,
  whatever its response code) or an error. }
function TpmProbeVersion2(var Transport: TTpmTransport; out IsTpm2: Boolean): LongInt;
{ tpm2_auto_startup (the chip started): 0 or an error. }
function TpmAutoStartup(var Transport: TTpmTransport): LongInt;
{ tpm_get_pcr_allocation (the chip started). }
function TpmReadPcrAllocation(var Transport: TTpmTransport): LongInt;
{ tpm_chip_bootstrap: start, auto startup, PCR banks, stop. }
function TpmBootstrap(var Transport: TTpmTransport): LongInt;

{ The chip started for these. }
function TpmReadProperty(var Transport: TTpmTransport; Property_: LongWord; out Value: LongWord;
  Description: PChar): LongInt;
{ PCR Pcr of the bank with Algorithm into Digest (up to 64 bytes). }
function TpmReadPcr(var Transport: TTpmTransport; Pcr: LongWord; Algorithm: Word; Digest: PByte;
  out DigestBytes: Word): LongInt;
{ Up to Wanted (1..128) random bytes: how many, or an error. }
function TpmGetRandom(var Transport: TTpmTransport; Destination: PByte; Wanted: LongWord): LongInt;
procedure TpmShutdown(var Transport: TTpmTransport; ShutdownType: Word);

implementation

procedure InitializeTpmTransport(out Transport: TTpmTransport; constref Operations: TTpmTransportOperations;
  Context: Pointer; Clock: TTpmClockRoutine; Pause: TTpmPauseRoutine; Log: TTpmLogRoutine);
begin
  Transport.Operations := Operations;
  Transport.Context := Context;
  Transport.Clock := Clock;
  Transport.Pause := Pause;
  Transport.Log := Log;
  Transport.Locality := -1;
  Transport.FirmwareUpgrade := False;
  Transport.CommandCount := 0;
  Transport.Banks.Count := 0;
  Transport.Buffer.Length := 0;
end;

procedure Note(var Transport: TTpmTransport; Text: PChar);
begin
  if Transport.Log <> nil then
    Transport.Log(Transport.Context, Text, False, 0);
end;

procedure NoteNumber(var Transport: TTpmTransport; Text: PChar; Number: Int64);
begin
  if Transport.Log <> nil then
    Transport.Log(Transport.Context, Text, True, Number);
end;

function Completed(var Transport: TTpmTransport; Status: Byte): Boolean;
begin
  Result := (Status and Transport.Operations.CompleteMask) = Transport.Operations.CompleteValue;
end;

function TryTransmit(var Transport: TTpmTransport; var Buffer: TTpmBuffer): LongInt;
var
  Count, Command: LongWord;
  Stop: QWord;
  Status: Byte;
  Length: LongInt;
begin
  Count := TpmBufferLength(Buffer);
  Command := TpmBufferCode(Buffer);
  if Count = 0 then
    Exit(TpmErrorNoData);
  if Count > TpmBufferSize then
  begin
    NoteNumber(Transport, 'invalid count value', Count);
    Exit(TpmErrorTooBig);
  end;
  Result := Transport.Operations.Send(Transport.Context, @Buffer.Data[0], Count);
  if Result < 0 then
  begin
    if Result <> TpmErrorBrokenPipe then
      NoteNumber(Transport, 'tpm_try_transmit: send(): error', Result);
    Exit;
  end;
  { No synchronous devices: send gives 0 or an error. }
  if Result > 0 then
  begin
    NoteNumber(Transport, 'tpm_try_transmit: send(): invalid value', Result);
    Result := 0;
  end;
  Stop := Transport.Clock() + TpmCommandDuration(Command);
  repeat
    Status := Transport.Operations.Status(Transport.Context);
    if Completed(Transport, Status) then
      Break;
    if Transport.Operations.RequestCanceled(Transport.Context, Status) then
    begin
      Note(Transport, 'Operation Canceled');
      Exit(TpmErrorCanceled);
    end;
    Transport.Pause(1);
    if Transport.Clock() >= Stop then
    begin
      if Completed(Transport, Transport.Operations.Status(Transport.Context)) then
        Break;
      Transport.Operations.Cancel(Transport.Context);
      Note(Transport, 'Operation Timed out');
      Exit(TpmErrorTimedOut);
    end;
  until False;
  Length := Transport.Operations.Receive(Transport.Context, @Buffer.Data[0], TpmBufferSize);
  if Length < 0 then
  begin
    NoteNumber(Transport, 'tpm_transmit: tpm_recv: error', Length);
    Exit(Length);
  end;
  Buffer.Length := LongWord(Length);
  if (Length < TpmHeaderSize) or (LongWord(Length) <> TpmBufferLength(Buffer)) then
    Exit(TpmErrorFault);
  Result := Length;
end;

function TpmTransmit(var Transport: TTpmTransport; var Buffer: TTpmBuffer): LongInt;
const
  SavedBytes = TpmHeaderSize + 3 * 4;
var
  Saved: array[0..SavedBytes - 1] of Byte;
  Delay, Code, Command: LongWord;
  Index: Integer;
begin
  for Index := 0 to SavedBytes - 1 do
    Saved[Index] := Buffer.Data[Index];
  Command := TpmBufferCode(Buffer);
  Delay := TpmDurationShort;
  repeat
    Result := TryTransmit(Transport, Buffer);
    if Result < 0 then
      Exit;
    Code := TpmBufferCode(Buffer);
    if (Code <> TpmResponseRetry) and (Code <> TpmResponseTesting) then
      Exit;
    if (Code = TpmResponseTesting) and (Command = TpmCommandSelfTest) then
      Exit;
    if Delay > TpmDurationLong then
    begin
      if Code = TpmResponseRetry then
        Note(Transport, 'in retry loop')
      else
        Note(Transport, 'self test is still running');
      Exit;
    end;
    Transport.Pause(Delay);
    Delay := Delay * 2;
    for Index := 0 to SavedBytes - 1 do
      Buffer.Data[Index] := Saved[Index];
  until False;
end;

function TpmTransmitCommand(var Transport: TTpmTransport; var Buffer: TTpmBuffer; MinimumBody: LongWord;
  Description: PChar): LongInt;
var
  Length: LongInt;
  Code: LongWord;
  Text: array[0..95] of Char;
  Index, Out_: Integer;
const
  Prefix: PChar = 'A TPM error occurred ';
begin
  Length := TpmTransmit(Transport, Buffer);
  if Length < 0 then
    Exit(Length);
  Code := TpmBufferCode(Buffer);
  if (Code <> 0) and (Code <> TpmResponseDisabled) and (Code <> TpmResponseDeactivated) and
     (Code <> TpmResponseTesting) and (Description <> nil) then
  begin
    { "A TPM error (%d) occurred %s": the code after the text here. }
    Out_ := 0;
    Index := 0;
    while (Prefix[Index] <> #0) and (Out_ < High(Text)) do
    begin
      Text[Out_] := Prefix[Index];
      Inc(Out_);
      Inc(Index);
    end;
    Index := 0;
    while (Description[Index] <> #0) and (Out_ < High(Text)) do
    begin
      Text[Out_] := Description[Index];
      Inc(Out_);
      Inc(Index);
    end;
    Text[Out_] := #0;
    NoteNumber(Transport, @Text[0], Code);
  end;
  if Code <> 0 then
    Exit(LongInt(Code));
  if LongWord(Length) < MinimumBody + TpmHeaderSize then
    Exit(TpmErrorFault);
  Result := 0;
end;

{ tpm_relinquish_locality. }
procedure RelinquishLocality(var Transport: TTpmTransport);
var
  Status: LongInt;
begin
  if Transport.Operations.RelinquishLocality <> nil then
  begin
    Status := Transport.Operations.RelinquishLocality(Transport.Context, Transport.Locality);
    if Status <> 0 then
      NoteNumber(Transport, 'tpm_relinquish_locality: : error', Status);
  end;
  Transport.Locality := -1;
end;

function TpmStartChip(var Transport: TTpmTransport): LongInt;
begin
  Result := 0;
  if (Transport.Locality = -1) and (Transport.Operations.RequestLocality <> nil) then
  begin
    Result := Transport.Operations.RequestLocality(Transport.Context, 0);
    if Result < 0 then
      Exit;
    Transport.Locality := Result;
    Result := 0;
  end;
  if Transport.Operations.CommandReady <> nil then
  begin
    Result := Transport.Operations.CommandReady(Transport.Context);
    if Result <> 0 then
      RelinquishLocality(Transport);
  end;
end;

procedure TpmStopChip(var Transport: TTpmTransport);
begin
  if Transport.Operations.GoIdle <> nil then
    Transport.Operations.GoIdle(Transport.Context);
  RelinquishLocality(Transport);
end;

function SelfTest(var Transport: TTpmTransport): LongInt;
var
  Full: Boolean;
begin
  Result := 0;
  for Full := False to True do
  begin
    TpmBuildSelfTest(Transport.Buffer, Full);
    Result := TpmTransmitCommand(Transport, Transport.Buffer, 0, 'attempting the self test');
    if Result = TpmResponseTesting then
      Result := TpmResponseSuccess;
    if (Result = TpmResponseInitialize) or (Result = TpmResponseSuccess) then
      Exit;
  end;
end;

function TpmReadProperty(var Transport: TTpmTransport; Property_: LongWord; out Value: LongWord;
  Description: PChar): LongInt;
begin
  Value := 0;
  TpmBuildGetProperty(Transport.Buffer, Property_);
  Result := TpmTransmitCommand(Transport, Transport.Buffer, 0, Description);
  if Result = 0 then
    Result := TpmParseProperty(Transport.Buffer, Value);
end;

{ tpm2_get_cc_attrs_tbl. }
function ReadCommandAttributes(var Transport: TTpmTransport): LongInt;
var
  Count: LongWord;
begin
  Result := TpmReadProperty(Transport, TpmPropertyTotalCommands, Count, nil);
  if Result = 0 then
  begin
    if Count > $FFFFF then
      Result := TpmErrorFault
    { More than one answer holds: Linux's answer would come back cut
      (more_data) and its count differ. }
    else if Count > TpmMaximumCommands then
      Result := TpmErrorFault
    else
    begin
      TpmBuildGetCommandAttributes(Transport.Buffer, Count);
      Result := TpmTransmitCommand(Transport, Transport.Buffer, 9 + 4 * Count, nil);
      if Result = 0 then
        Result := TpmParseCommandAttributes(Transport.Buffer, Count, @Transport.CommandAttributes[0]);
      if Result = 0 then
        Transport.CommandCount := Count;
    end;
  end;
  if Result > 0 then
    Result := TpmErrorNoDevice;
end;

function TpmProbeVersion2(var Transport: TTpmTransport; out IsTpm2: Boolean): LongInt;
begin
  IsTpm2 := False;
  TpmBuildGetProperty(Transport.Buffer, TpmPropertyTotalCommands);
  Result := TpmTransmitCommand(Transport, Transport.Buffer, 0, nil);
  { TPM return codes are ignored on purpose. }
  if Result >= 0 then
  begin
    IsTpm2 := TpmBufferTag(Transport.Buffer) = TpmTagNoSessions;
    Result := 0;
  end;
end;

function TpmAutoStartup(var Transport: TTpmTransport): LongInt;
begin
  if Assigned(Transport.Operations.SetTpm2Timeouts) then
    Transport.Operations.SetTpm2Timeouts(Transport.Context);
  Result := SelfTest(Transport);
  if (Result = 0) or (Result = TpmResponseInitialize) then
  begin
    if Result = TpmResponseInitialize then
    begin
      Note(Transport, 'starting up the TPM manually');
      TpmBuildStartup(Transport.Buffer, TpmStartupClear);
      Result := TpmTransmitCommand(Transport, Transport.Buffer, 0, 'attempting to start the TPM');
      if Result = 0 then
        Result := SelfTest(Transport);
    end;
    if Result = 0 then
    begin
      Result := ReadCommandAttributes(Transport);
      if (Result = TpmResponseFailure) or ((Result < 0) and (Result <> TpmErrorNoMemory)) then
      begin
        Note(Transport, 'TPM in field failure mode, requires firmware upgrade');
        Transport.FirmwareUpgrade := True;
        Result := 0;
      end;
    end;
  end;
  if (Result = TpmResponseUpgrade) or (Result = TpmErrorNoData) then
  begin
    Note(Transport, 'TPM in field upgrade mode, requires firmware upgrade');
    Transport.FirmwareUpgrade := True;
    Result := 0;
  end;
  if Result > 0 then
    Result := TpmErrorNoDevice;
end;

{ tpm2_pcr_read: ExpectedBytes 0 when sizing a bank (digest_size_ptr). }
function ReadPcrDigest(var Transport: TTpmTransport; Pcr: LongWord; Algorithm: Word; ExpectedBytes: Word;
  Digest: PByte; out DigestBytes: Word): LongInt;
begin
  DigestBytes := 0;
  if Pcr >= TpmPlatformPcrs then
    Exit(TpmErrorInvalid);
  TpmBuildPcrRead(Transport.Buffer, Pcr, Algorithm);
  Result := TpmTransmitCommand(Transport, Transport.Buffer, 0, 'attempting to read a pcr value');
  if Result = 0 then
    Result := TpmParsePcrRead(Transport.Buffer, ExpectedBytes, Digest, DigestBytes);
end;

function TpmReadPcr(var Transport: TTpmTransport; Pcr: LongWord; Algorithm: Word; Digest: PByte;
  out DigestBytes: Word): LongInt;
var
  Index: Integer;
begin
  DigestBytes := 0;
  if Pcr >= TpmPlatformPcrs then
    Exit(TpmErrorInvalid);
  Index := 0;
  while (Index < Transport.Banks.Count) and (Transport.Banks.Banks[Index].Algorithm <> Algorithm) do
    Inc(Index);
  if Index = Transport.Banks.Count then
    Exit(TpmErrorInvalid);
  Result := ReadPcrDigest(Transport, Pcr, Algorithm, Transport.Banks.Banks[Index].DigestBytes, Digest,
    DigestBytes);
end;

function TpmReadPcrAllocation(var Transport: TTpmTransport): LongInt;
var
  Banks: TTpmBanks;
  Index: Integer;
  Digest: array[0..TpmMaximumDigestBytes - 1] of Byte;
  Bytes: Word;
  ParseResult: LongInt;
begin
  Transport.Banks.Count := 0;
  if Transport.FirmwareUpgrade then
    Exit(0);
  TpmBuildGetPcrAllocation(Transport.Buffer);
  Result := TpmTransmitCommand(Transport, Transport.Buffer, 9, 'get tpm pcr allocation');
  if Result = 0 then
  begin
    ParseResult := TpmParsePcrAllocation(Transport.Buffer, Banks);
    if ParseResult = TpmErrorNoMemory then
    begin
      NoteNumber(Transport, 'tpm: out of bank capacity:', ReadBigEndian32(@Transport.Buffer.Data[TpmHeaderSize + 5]));
      Exit(TpmErrorNoMemory);
    end;
    { tpm2_get_pcr_allocation sizes each bank as it walks the
      selections (tpm2_init_bank_info): rc is the last bank's (0 for a
      known one, the PCR read's for another; a read that fails stops
      the walk, a TPM error does not), or -EFAULT where a selection ran
      past the answer. The banks before a stop stay. }
    for Index := 0 to Banks.Count - 1 do
    begin
      Transport.Banks.Banks[Index] := Banks.Banks[Index];
      Result := 0;
      if not Banks.Banks[Index].Known then
      begin
        Result := ReadPcrDigest(Transport, 0, Banks.Banks[Index].Algorithm, 0, @Digest[0], Bytes);
        if Result < 0 then
          Break;
        if Result = 0 then
          Transport.Banks.Banks[Index].DigestBytes := Bytes
        else
          Transport.Banks.Banks[Index].DigestBytes := 0;
      end;
      Transport.Banks.Count := Index + 1;
    end;
    if (Result >= 0) and (ParseResult <> 0) then
      Result := ParseResult;
  end;
  if Result > 0 then
    Result := TpmErrorNoDevice;
end;

function TpmBootstrap(var Transport: TTpmTransport): LongInt;
begin
  Result := TpmStartChip(Transport);
  if Result <> 0 then
    Exit;
  Result := TpmAutoStartup(Transport);
  if Result = 0 then
    Result := TpmReadPcrAllocation(Transport);
  TpmStopChip(Transport);
end;

function TpmGetRandom(var Transport: TTpmTransport; Destination: PByte; Wanted: LongWord): LongInt;
var
  Total, Left: LongWord;
  Retries: Integer;
  Received: LongInt;
begin
  if (Wanted = 0) or (Wanted > TpmMaximumRandomBytes) then
    Exit(TpmErrorInvalid);
  Total := 0;
  Left := Wanted;
  Retries := 5;
  repeat
    TpmBuildGetRandom(Transport.Buffer, Word(Left));
    Result := TpmTransmitCommand(Transport, Transport.Buffer, 2, 'attempting get random');
    if Result <> 0 then
    begin
      if Result > 0 then
        Result := TpmErrorIo;
      Exit;
    end;
    Received := TpmParseRandom(Transport.Buffer, Left, Destination + Total);
    if Received < 0 then
      Exit(Received);
    Inc(Total, LongWord(Received));
    Dec(Left, LongWord(Received));
    Dec(Retries);
  until (Retries < 0) or (Total >= Wanted);
  if Total = 0 then
    Result := TpmErrorIo
  else
    Result := LongInt(Total);
end;

procedure TpmShutdown(var Transport: TTpmTransport; ShutdownType: Word);
begin
  TpmBuildShutdown(Transport.Buffer, ShutdownType);
  TpmTransmitCommand(Transport, Transport.Buffer, 0, 'stopping the TPM');
end;

end.
