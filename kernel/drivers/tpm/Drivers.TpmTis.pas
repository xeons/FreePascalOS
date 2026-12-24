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
  The TPM interface specification's FIFO (TIS) transport, as Linux
  7.3.7's tpm_tis_core.c drives it, polled (tpm_tis leaves interrupts
  off unless asked: its "interrupts" option is false, so irq is -1):

  - Localities (check_locality, __tpm_tis_request_locality): ACCESS's
    active, valid and request-use bits; requestUse written and polled
    every 5 ms (TPM_TIMEOUT) for timeout A; a count of users, the
    locality given up (activeLocality written) when it drops to 0, with
    5 ms to settle on Winbond's 00FEh.
  - STS (tpm_tis_status): a status with a must-be-zero bit (23h) reads
    as 0, logged once; commandReady written aborts (tpm_tis_ready); the
    burst count is STS bits 8-23, polled for timeout A (TPM 2.0) or D.
  - Sending (tpm_tis_send_data, tpm_tis_send_main): commandReady first
    if the chip is not ready (timeout B), all but the last byte in
    bursts with stsValid waited for (timeout C) and dataExpect wanted,
    the last byte, dataExpect wanted clear (not checked with the iTPM
    workaround); -EIO and -EAGAIN (Infineon's stsValid retry) send
    again, 50 times (TPM_RETRY); then tpmGo.
  - Receiving (recv_data, tpm_tis_try_recv, tpm_tis_recv): dataAvail
    and stsValid waited for (timeout C) per burst, the header then the
    rest, stsValid again and no data left; -EIO rereads the answer
    (responseRetry), 50 times; the chip is made ready after.
  - Cancelling: commandReady; a request counts as cancelled when STS is
    commandReady alone (Winbond: valid, or valid and ready; STM: valid
    and ready).
  - Setup (tpm_tis_core_init up to the bootstrap): DID_VID, the vendor
    quirks (Atmel's poll times, Infineon's retry, Winbond 00FEh's
    settle), access valid waited for (wait_startup), the interrupt
    enable register's sources from INTF_CAPABILITY with the global
    enable off, tpm2_probe, RID, the iTPM probe (Intel, 8086h: TPM 1.2's
    GetTicks sent without and then with the workaround, "Detected an
    iTPM.").
  - The timeouts start at TIS_TIMEOUT_*_MAX (750, 4000, 750, 750 ms)
    and become TPM 2.0's (750, 4000, 200, 30) at tpm2_get_timeouts.

  Register access and time are the caller's routines, so the TPM host
  test runs this over a played register file. Linux sleeps 100-500 us
  between status polls (usleep_range; Atmel 14.7-15 ms); here the
  caller's pause is 1 ms (Atmel 15 ms).
}
unit Drivers.TpmTis;

{$mode objfpc}
{$pointermath on}

interface

uses
  Drivers.TpmTransport;

const
  TisAccess = $0000;
  TisInterruptEnable = $0008;
  TisInterruptVector = $000C;
  TisInterruptStatus = $0010;
  TisInterfaceCapability = $0014;
  TisStatus = $0018;
  TisDataFifo = $0024;
  TisInterfaceId = $0030;
  TisDeviceVendor = $0F00;
  TisRevision = $0F04;
  TisLocalityShift = 12;
  TisMemoryBytes = $5000;

  TisAccessValid = $80;
  TisAccessActiveLocality = $20;
  TisAccessRequestPending = $04;
  TisAccessRequestUse = $02;

  TisStatusValid = $80;
  TisStatusCommandReady = $40;
  TisStatusGo = $20;
  TisStatusDataAvailable = $10;
  TisStatusDataExpect = $08;
  TisStatusResponseRetry = $02;
  TisStatusReadZero = $23;

  TisGlobalInterruptEnable = $80000000;
  TisCapabilityBurstCountStatic = $100;
  TisCapabilityCommandReadyInterrupt = $080;
  TisCapabilityLocalityChangeInterrupt = $004;
  TisCapabilityStatusValidInterrupt = $002;
  TisCapabilityDataAvailableInterrupt = $001;

  TisVendorIntel = $8086;
  TisVendorWinbond = $1050;
  TisVendorStm = $104A;
  TisVendorAtmel = $1114;
  TisVendorInfineon = $15D1;

  TisRetries = 50;
  { TIS_TIMEOUT_*_MAX: the longer of TPM 1.2's and TPM 2.0's. }
  TisTimeoutAMaximum = 750;
  TisTimeoutBMaximum = 4000;
  TisTimeoutCMaximum = 750;
  TisTimeoutDMaximum = 750;
  TisLocalityPoll = 5;

type
  TTisRead8 = function(Context: Pointer; Offset: LongWord): Byte;
  TTisRead16 = function(Context: Pointer; Offset: LongWord): Word;
  TTisRead32 = function(Context: Pointer; Offset: LongWord): LongWord;
  TTisWrite8 = procedure(Context: Pointer; Offset: LongWord; Value: Byte);
  TTisWrite32 = procedure(Context: Pointer; Offset: LongWord; Value: LongWord);

  PTpmTis = ^TTpmTis;
  TTpmTis = record
    Read8: TTisRead8;
    Read16: TTisRead16;
    Read32: TTisRead32;
    Write8: TTisWrite8;
    Write32: TTisWrite32;
    Clock: TTpmClockRoutine;
    Pause: TTpmPauseRoutine;
    Log: TTpmLogRoutine;
    { The registers' and the log's context. }
    Context: Pointer;
    DeviceVendor: LongWord;
    Revision: Byte;
    Locality: LongInt;
    LocalityCount: LongWord;
    InterruptMask: LongWord;
    IsTpm2: Boolean;
    ItpmWorkaround: Boolean;
    InvalidStatusSeen: Boolean;
    StatusValidRetry: Boolean;
    SettleAfterRelinquish: Boolean;
    TimeoutA, TimeoutB, TimeoutC, TimeoutD: LongWord;
    { Linux's usleep_range bounds between status polls and send retries
      (priv->timeout_min, timeout_max: Atmel's longer); the pause is the
      minimum rounded up to whole milliseconds (TisPollMilliseconds). }
    PollMinimumMicroseconds, PollMaximumMicroseconds: LongWord;
  end;

{ The transport's routines over a TTpmTis (the transport's context). }
procedure GetTisOperations(out Operations: TTpmTransportOperations);
{ tpm_tis_core_init up to tpm_chip_bootstrap: Tis's routines and
  ItpmWorkaround (the itpm option or an INTC0102 device) set; Scratch a
  transport over Tis for tpm2_probe. 0, or an error (the
  caller logs "init failed", then calls RemoveTpmTis, as out_err). }
function SetUpTpmTis(var Tis: TTpmTis; var Scratch: TTpmTransport): LongInt;
{ tpm_tis_remove: the global interrupt enable cleared. }
procedure RemoveTpmTis(var Tis: TTpmTis);
function TisRegister(Locality: LongInt; Offset: LongWord): LongWord;
{ The pause between status polls (wait_for_tpm_stat) and between send
  retries (tpm_tis_send_main): 1 ms, Atmel's 15 ms. }
function TisPollMilliseconds(constref Tis: TTpmTis): LongWord;

implementation

uses
  Firmware.TpmCommands;

function TisRegister(Locality: LongInt; Offset: LongWord): LongWord;
begin
  Result := Offset or (LongWord(Locality) shl TisLocalityShift);
end;

function TisPollMilliseconds(constref Tis: TTpmTis): LongWord;
begin
  Result := (Tis.PollMinimumMicroseconds + 999) div 1000;
  if Result = 0 then
    Result := 1;
end;

procedure Note(var Tis: TTpmTis; Text: PChar);
begin
  if Tis.Log <> nil then
    Tis.Log(Tis.Context, Text, False, 0);
end;

procedure NoteNumber(var Tis: TTpmTis; Text: PChar; Number: Int64);
begin
  if Tis.Log <> nil then
    Tis.Log(Tis.Context, Text, True, Number);
end;

{ --- Localities ----------------------------------------------------- }

function CheckLocality(var Tis: TTpmTis; Locality: LongInt): Boolean;
var
  Access: Byte;
begin
  Access := Tis.Read8(Tis.Context, TisRegister(Locality, TisAccess));
  Result := (Access and (TisAccessActiveLocality or TisAccessValid or TisAccessRequestUse)) =
    (TisAccessActiveLocality or TisAccessValid);
  if Result then
    Tis.Locality := Locality;
end;

function WaitStartup(var Tis: TTpmTis; Locality: LongInt): LongInt;
var
  Stop: QWord;
begin
  Stop := Tis.Clock() + Tis.TimeoutA;
  repeat
    if (Tis.Read8(Tis.Context, TisRegister(Locality, TisAccess)) and TisAccessValid) <> 0 then
      Exit(0);
    Tis.Pause(TisLocalityPoll);
  until Tis.Clock() >= Stop;
  Result := -1;
end;

function RequestLocalityNow(var Tis: TTpmTis; Locality: LongInt): LongInt;
var
  Stop: QWord;
begin
  if CheckLocality(Tis, Locality) then
    Exit(Locality);
  Tis.Write8(Tis.Context, TisRegister(Locality, TisAccess), TisAccessRequestUse);
  Stop := Tis.Clock() + Tis.TimeoutA;
  repeat
    if CheckLocality(Tis, Locality) then
      Exit(Locality);
    Tis.Pause(TisLocalityPoll);
  until Tis.Clock() >= Stop;
  Result := -1;
end;

{ tpm_tis_request_locality: 0 when had (as Linux, a locality other than
  0 given back is not counted). }
function RequestLocality(var Tis: TTpmTis; Locality: LongInt): LongInt;
begin
  Result := 0;
  if Tis.LocalityCount = 0 then
    Result := RequestLocalityNow(Tis, Locality);
  if Result = 0 then
    Inc(Tis.LocalityCount);
end;

procedure RelinquishLocality(var Tis: TTpmTis; Locality: LongInt);
begin
  if Tis.LocalityCount > 0 then
    Dec(Tis.LocalityCount);
  if Tis.LocalityCount = 0 then
  begin
    Tis.Write8(Tis.Context, TisRegister(Locality, TisAccess), TisAccessActiveLocality);
    if Tis.SettleAfterRelinquish then
      Tis.Pause(TisLocalityPoll);
  end;
end;

{ --- Status --------------------------------------------------------- }

function ReadStatus(var Tis: TTpmTis): Byte;
begin
  Result := Tis.Read8(Tis.Context, TisRegister(Tis.Locality, TisStatus));
  if (Result and TisStatusReadZero) <> 0 then
  begin
    if not Tis.InvalidStatusSeen then
    begin
      Tis.InvalidStatusSeen := True;
      NoteNumber(Tis, 'invalid TPM_STS.x', Result);
    end;
    Result := 0;
  end;
end;

procedure MakeReady(var Tis: TTpmTis);
begin
  Tis.Write8(Tis.Context, TisRegister(Tis.Locality, TisStatus), TisStatusCommandReady);
end;

{ wait_for_tpm_stat without interrupts: 0 or TpmErrorTimedOut. }
function WaitForStatus(var Tis: TTpmTis; Mask: Byte; Milliseconds: LongWord): LongInt;
var
  Stop: QWord;
begin
  if (ReadStatus(Tis) and Mask) = Mask then
    Exit(0);
  Stop := Tis.Clock() + Milliseconds;
  repeat
    Tis.Pause(TisPollMilliseconds(Tis));
    if (ReadStatus(Tis) and Mask) = Mask then
      Exit(0);
  until Tis.Clock() >= Stop;
  Result := TpmErrorTimedOut;
end;

function BurstCount(var Tis: TTpmTis): LongInt;
var
  Stop: QWord;
  Value: LongWord;
begin
  if Tis.IsTpm2 then
    Stop := Tis.Clock() + Tis.TimeoutA
  else
    Stop := Tis.Clock() + Tis.TimeoutD;
  repeat
    Value := Tis.Read32(Tis.Context, TisRegister(Tis.Locality, TisStatus));
    Result := LongInt((Value shr 8) and $FFFF);
    if Result <> 0 then
      Exit;
    Tis.Pause(1);
  until Tis.Clock() >= Stop;
  Result := TpmErrorBusy;
end;

{ --- Receiving ------------------------------------------------------ }

function ReceiveData(var Tis: TTpmTis; Data: PByte; Count: LongWord): LongInt;
var
  Size, Index: LongWord;
  Burst: LongInt;
begin
  Size := 0;
  while Size < Count do
  begin
    Result := WaitForStatus(Tis, TisStatusDataAvailable or TisStatusValid, Tis.TimeoutC);
    if Result < 0 then
      Exit;
    Burst := BurstCount(Tis);
    if Burst < 0 then
    begin
      Note(Tis, 'Unable to read burstcount');
      Exit(Burst);
    end;
    if LongWord(Burst) > Count - Size then
      Burst := LongInt(Count - Size);
    Index := 0;
    while Index < LongWord(Burst) do
    begin
      Data[Size + Index] := Tis.Read8(Tis.Context, TisRegister(Tis.Locality, TisDataFifo));
      Inc(Index);
    end;
    Inc(Size, LongWord(Burst));
  end;
  Result := LongInt(Size);
end;

function TryReceive(var Tis: TTpmTis; Data: PByte; Capacity: LongWord): LongInt;
var
  Expected: LongWord;
  Rest: LongInt;
begin
  Result := ReceiveData(Tis, Data, TpmHeaderSize);
  if Result < TpmHeaderSize then
  begin
    Note(Tis, 'Unable to read header');
    Exit;
  end;
  Expected := ReadBigEndian32(Data + 2);
  if (Expected > Capacity) or (Expected < TpmHeaderSize) then
    Exit(TpmErrorIo);
  Rest := ReceiveData(Tis, Data + TpmHeaderSize, Expected - TpmHeaderSize);
  if Rest < 0 then
    Exit(Rest);
  Inc(Result, Rest);
  if LongWord(Result) < Expected then
  begin
    Note(Tis, 'Unable to read remainder of result');
    Exit(TpmErrorTimedOut);
  end;
  if WaitForStatus(Tis, TisStatusValid, Tis.TimeoutC) < 0 then
    Exit(TpmErrorTimedOut);
  if (ReadStatus(Tis) and TisStatusDataAvailable) <> 0 then
  begin
    Note(Tis, 'Error left over data');
    Exit(TpmErrorIo);
  end;
end;

function OperationReceive(Context: Pointer; Data: PByte; Capacity: LongWord): LongInt;
var
  Tis: PTpmTis;
  Try_: Integer;
begin
  Tis := PTpmTis(Context);
  if Capacity < TpmHeaderSize then
    Exit(TpmErrorIo);
  Result := 0;
  for Try_ := 1 to TisRetries do
  begin
    Result := TryReceive(Tis^, Data, Capacity);
    if Result <> TpmErrorIo then
      Break;
    { A transfer error: the answer is read again. }
    Tis^.Write8(Tis^.Context, TisRegister(Tis^.Locality, TisStatus), TisStatusResponseRetry);
  end;
  MakeReady(Tis^);
end;

{ --- Sending -------------------------------------------------------- }

function StatusValidFailure(var Tis: TTpmTis): LongInt;
begin
  if Tis.StatusValidRetry then
    Result := TpmErrorTryAgain
  else
    Result := TpmErrorTimedOut;
end;

function SendData(var Tis: TTpmTis; Data: PByte; Length: LongWord): LongInt;
var
  Count, Index: LongWord;
  Burst: LongInt;
  Status: Byte;
begin
  Count := 0;
  Status := ReadStatus(Tis);
  if (Status and TisStatusCommandReady) = 0 then
  begin
    MakeReady(Tis);
    if WaitForStatus(Tis, TisStatusCommandReady, Tis.TimeoutB) < 0 then
    begin
      MakeReady(Tis);
      Exit(TpmErrorTimedOut);
    end;
  end;
  while Count < Length - 1 do
  begin
    Burst := BurstCount(Tis);
    if Burst < 0 then
    begin
      Note(Tis, 'Unable to read burstcount');
      MakeReady(Tis);
      Exit(Burst);
    end;
    if LongWord(Burst) > Length - Count - 1 then
      Burst := LongInt(Length - Count - 1);
    Index := 0;
    while Index < LongWord(Burst) do
    begin
      Tis.Write8(Tis.Context, TisRegister(Tis.Locality, TisDataFifo), Data[Count + Index]);
      Inc(Index);
    end;
    Inc(Count, LongWord(Burst));
    if WaitForStatus(Tis, TisStatusValid, Tis.TimeoutC) < 0 then
    begin
      MakeReady(Tis);
      Exit(StatusValidFailure(Tis));
    end;
    Status := ReadStatus(Tis);
    if not Tis.ItpmWorkaround and ((Status and TisStatusDataExpect) = 0) then
    begin
      NoteNumber(Tis, 'TPM_STS_DATA_EXPECT should be set. sts =', Status);
      MakeReady(Tis);
      Exit(TpmErrorIo);
    end;
  end;
  Tis.Write8(Tis.Context, TisRegister(Tis.Locality, TisDataFifo), Data[Count]);
  if WaitForStatus(Tis, TisStatusValid, Tis.TimeoutC) < 0 then
  begin
    MakeReady(Tis);
    Exit(StatusValidFailure(Tis));
  end;
  Status := ReadStatus(Tis);
  if not Tis.ItpmWorkaround and ((Status and TisStatusDataExpect) <> 0) then
  begin
    NoteNumber(Tis, 'TPM_STS_DATA_EXPECT should be unset. sts =', Status);
    MakeReady(Tis);
    Exit(TpmErrorIo);
  end;
  Result := 0;
end;

function OperationSend(Context: Pointer; Data: PByte; Length: LongWord): LongInt;
var
  Tis: PTpmTis;
  Try_: Integer;
begin
  Tis := PTpmTis(Context);
  Result := 0;
  for Try_ := 1 to TisRetries do
  begin
    Result := SendData(Tis^, Data, Length);
    if Result >= 0 then
      Break;
    if (Result <> TpmErrorTryAgain) and (Result <> TpmErrorIo) then
    begin
      MakeReady(Tis^);
      Exit;
    end;
    Tis^.Pause(TisPollMilliseconds(Tis^));
  end;
  if (Result = TpmErrorTryAgain) or (Result = TpmErrorIo) then
  begin
    Note(Tis^, 'Exhausted 50 tpm_tis_send_data retries');
    MakeReady(Tis^);
    Exit;
  end;
  Tis^.Write8(Tis^.Context, TisRegister(Tis^.Locality, TisStatus), TisStatusGo);
  Result := 0;
end;

{ --- The transport's routines ---------------------------------------- }

function OperationStatus(Context: Pointer): Byte;
begin
  Result := ReadStatus(PTpmTis(Context)^);
end;

procedure OperationCancel(Context: Pointer);
begin
  MakeReady(PTpmTis(Context)^);
end;

function OperationRequestCanceled(Context: Pointer; Status: Byte): Boolean;
var
  Tis: PTpmTis;
begin
  Tis := PTpmTis(Context);
  case Tis^.DeviceVendor and $FFFF of
    TisVendorWinbond:
      Exit((Status = TisStatusValid) or (Status = (TisStatusValid or TisStatusCommandReady)));
    TisVendorStm:
      Exit(Status = (TisStatusValid or TisStatusCommandReady));
  end;
  Result := Status = TisStatusCommandReady;
end;

function OperationRequestLocality(Context: Pointer; Locality: LongInt): LongInt;
begin
  Result := RequestLocality(PTpmTis(Context)^, Locality);
end;

function OperationRelinquishLocality(Context: Pointer; Locality: LongInt): LongInt;
begin
  RelinquishLocality(PTpmTis(Context)^, Locality);
  Result := 0;
end;

procedure OperationSetTpm2Timeouts(Context: Pointer);
var
  Tis: PTpmTis;
begin
  Tis := PTpmTis(Context);
  Tis^.TimeoutA := TpmTimeoutA;
  Tis^.TimeoutB := TpmTimeoutB;
  Tis^.TimeoutC := TpmTimeoutC;
  Tis^.TimeoutD := TpmTimeoutD;
end;

procedure GetTisOperations(out Operations: TTpmTransportOperations);
begin
  Operations.Status := @OperationStatus;
  Operations.Send := @OperationSend;
  Operations.Receive := @OperationReceive;
  Operations.Cancel := @OperationCancel;
  Operations.RequestCanceled := @OperationRequestCanceled;
  Operations.GoIdle := nil;
  Operations.CommandReady := nil;
  Operations.RequestLocality := @OperationRequestLocality;
  Operations.RelinquishLocality := @OperationRelinquishLocality;
  Operations.CompleteMask := TisStatusDataAvailable or TisStatusValid;
  Operations.CompleteValue := TisStatusDataAvailable or TisStatusValid;
  Operations.SetTpm2Timeouts := @OperationSetTpm2Timeouts;
end;

{ --- Setup ----------------------------------------------------------- }

{ probe_itpm. }
function ProbeItpm(var Tis: TTpmTis): LongInt;
const
  GetTicks: array[0..9] of Byte = ($00, $C1, $00, $00, $00, $0A, $00, $00, $00, $F1);
var
  Command: array[0..9] of Byte;
begin
  if Tis.ItpmWorkaround then
    Exit(0);
  if Tis.Read16(Tis.Context, TisRegister(0, TisDeviceVendor)) <> TisVendorIntel then
    Exit(0);
  if RequestLocality(Tis, 0) <> 0 then
    Exit(TpmErrorBusy);
  Command := GetTicks;
  Result := SendData(Tis, @Command[0], SizeOf(Command));
  if Result <> 0 then
  begin
    MakeReady(Tis);
    Tis.ItpmWorkaround := True;
    Result := SendData(Tis, @Command[0], SizeOf(Command));
    if Result = 0 then
      Note(Tis, 'Detected an iTPM.')
    else
    begin
      Tis.ItpmWorkaround := False;
      Result := TpmErrorFault;
    end;
  end;
  MakeReady(Tis);
  RelinquishLocality(Tis, Tis.Locality);
end;

procedure RemoveTpmTis(var Tis: TTpmTis);
var
  Register_, Enabled: LongWord;
begin
  Register_ := TisRegister(Tis.Locality, TisInterruptEnable);
  Enabled := Tis.Read32(Tis.Context, Register_);
  Tis.Write32(Tis.Context, Register_, Enabled and not TisGlobalInterruptEnable);
end;

{ The failures of tpm_tis_core_init's first part: tpm_tis_remove. }
{ tpm_tis_core_init's out_err: the caller logs "init failed" and then
  removes (RemoveTpmTis), as Linux does in that order. }
function Failed(var Tis: TTpmTis; Status: LongInt): LongInt;
begin
  Result := Status;
end;

function SetUpTpmTis(var Tis: TTpmTis; var Scratch: TTpmTransport): LongInt;
var
  Vendor, Device_: Word;
  Mask, Capabilities: LongWord;
begin
  Tis.TimeoutA := TisTimeoutAMaximum;
  Tis.TimeoutB := TisTimeoutBMaximum;
  Tis.TimeoutC := TisTimeoutCMaximum;
  Tis.TimeoutD := TisTimeoutDMaximum;
  Tis.PollMinimumMicroseconds := 100;
  Tis.PollMaximumMicroseconds := 500;
  Tis.Locality := 0;
  Tis.LocalityCount := 0;
  Tis.IsTpm2 := False;
  Tis.InterruptMask := 0;
  Tis.DeviceVendor := Tis.Read32(Tis.Context, TisRegister(0, TisDeviceVendor));
  Vendor := Word(Tis.DeviceVendor);
  Device_ := Word(Tis.DeviceVendor shr 16);
  { Atmel's TPM 1.2 poll times (the TPM 2.0 flag is not known yet). }
  if Vendor = TisVendorAtmel then
  begin
    Tis.PollMinimumMicroseconds := 14700;
    Tis.PollMaximumMicroseconds := 15000;
  end;
  Tis.StatusValidRetry := Vendor = TisVendorInfineon;
  Tis.SettleAfterRelinquish := (Vendor = TisVendorWinbond) and (Device_ = $00FE);
  if WaitStartup(Tis, 0) <> 0 then
    Exit(Failed(Tis, TpmErrorNoDevice));
  Mask := Tis.Read32(Tis.Context, TisRegister(Tis.Locality, TisInterruptEnable));
  Capabilities := Tis.Read32(Tis.Context, TisRegister(Tis.Locality, TisInterfaceCapability));
  Mask := Mask or (Capabilities and (TisCapabilityCommandReadyInterrupt or TisCapabilityLocalityChangeInterrupt or
    TisCapabilityStatusValidInterrupt or TisCapabilityDataAvailableInterrupt));
  Mask := Mask and not TisGlobalInterruptEnable;
  if RequestLocality(Tis, 0) < 0 then
    Exit(Failed(Tis, TpmErrorNoDevice));
  Tis.Write32(Tis.Context, TisRegister(Tis.Locality, TisInterruptEnable), Mask);
  RelinquishLocality(Tis, 0);
  Result := TpmStartChip(Scratch);
  if Result = 0 then
  begin
    Result := TpmProbeVersion2(Scratch, Tis.IsTpm2);
    TpmStopChip(Scratch);
  end;
  if Result <> 0 then
    Exit(Failed(Tis, Result));
  Tis.Revision := Tis.Read8(Tis.Context, TisRegister(0, TisRevision));
  if ProbeItpm(Tis) < 0 then
    Exit(Failed(Tis, TpmErrorNoDevice));
  Result := 0;
end;

end.
