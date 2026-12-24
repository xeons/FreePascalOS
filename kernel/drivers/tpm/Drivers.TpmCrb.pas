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
  The TPM command response buffer interface (Linux 7.3.7's tpm_crb.c,
  the TCG PC Client Platform TPM Profile's CRB): a control area at the
  TPM2 table's control address, with a locality area 40h before it when
  the start method is 7 (command buffer) and the ACPI memory begins
  there; the command and response buffers where the control area says.

  - Localities (__crb_request_locality, __crb_relinquish_locality):
    loc_ctrl's request or relinquish bit, then loc_state's assigned and
    valid bits waited for (TPM2_TIMEOUT_C, 200 ms; "TPM_LOC_STATE_x.
    requestAccess timed out"); nothing without a locality area.
  - Command ready and go idle (ctrl_req bits 0 and 1, waited to clear;
    "cmdReady timed out", "goIdle timed out"), not for start methods 2
    and 8 (tpm_crb_has_idle).
  - Sending (crb_send): ctrl_cancel cleared, the command copied in,
    ctrl_start's bit for start method 7 or an MSFT0101 device, the ACPI
    start _DSM (6BBF6CAB-5463-4714-B7CD-F0203C0368D4, revision 1,
    function 1) for 2 and 8. Done when ctrl_start's bit clears
    (crb_status); the answer's header first, then the length it gives,
    refused on ctrl_sts's error bit (crb_recv). Cancel: ctrl_cancel and
    the ACPI start again ("ACPI Start failed").
  - Setup (crb_map_io): the control area must lie in one of the
    device's memory ranges; in locality 0 and command ready, the
    buffers' addresses and sizes are read, a size past its memory range
    cut to it ("ACPI region does not cover the entire command/response
    buffer"), one buffer for both only with equal sizes; then idle and
    the locality given up.

  Register access, the waits and the ACPI start are the caller's
  routines, so the TPM host test plays a CRB device under it.
}
unit Drivers.TpmCrb;

{$mode objfpc}
{$pointermath on}

interface

uses
  Drivers.TpmTransport;

const
  TpmStartMethodAcpi = 2;
  TpmStartMethodMemoryMapped = 6;
  TpmStartMethodCommandBuffer = 7;
  TpmStartMethodCommandBufferAcpi = 8;
  TpmStartMethodArmSmc = 11;
  TpmStartMethodPluton = 13;
  TpmStartMethodArmFfa = 15;

  { struct crb_regs_head. }
  CrbLocalityState = $00;
  CrbLocalityControl = $08;
  CrbLocalityStatus = $0C;
  CrbInterfaceId = $30;
  CrbHeadBytes = $40;
  { struct crb_regs_tail, from the control address. }
  CrbControlRequest = $00;
  CrbControlStatus = $04;
  CrbControlCancel = $08;
  CrbControlStart = $0C;
  CrbControlCommandSize = $18;
  CrbControlCommandLow = $1C;
  CrbControlCommandHigh = $20;
  CrbControlResponseSize = $24;
  CrbControlResponseAddress = $28;
  CrbTailBytes = $30;

  CrbLocalityRequestAccess = $01;
  CrbLocalityRelinquish = $02;
  CrbLocalityAssigned = $02;
  CrbLocalityRegistersValid = $80;
  CrbRequestCommandReady = $01;
  CrbRequestGoIdle = $02;
  CrbStatusError = $01;
  CrbStartInvoke = $01;
  CrbCancelInvoke = $01;
  CrbDriverComplete = $01;

  CrbMaximumRanges = 4;

type
  { Register access; Write orders all earlier stores (the buffers)
    before its own. }
  TCrbRead = function(Address: Pointer): LongWord;
  TCrbWrite = procedure(Address: Pointer; Value: LongWord);
  { Maps Length bytes at Physical; nil if it cannot. }
  TCrbMap = function(Context: Pointer; Physical: QWord; Length: LongWord): PByte;
  { The ACPI start _DSM: 0 when it answered 0. }
  TCrbAcpiStart = function(Context: Pointer): LongInt;

  TCrbRange = record
    Start: QWord;
    Length: QWord;
  end;
  PCrbRange = ^TCrbRange;

  PTpmCrb = ^TTpmCrb;
  TTpmCrb = record
    StartMethod: LongWord;
    IsMsft0101: Boolean;
    Head: PByte;
    Tail: PByte;
    Command: PByte;
    Response: PByte;
    CommandBytes: LongWord;
    CommandPhysical: QWord;
    ResponsePhysical: QWord;
    ResponseBytes: LongWord;
    Read: TCrbRead;
    Write: TCrbWrite;
    AcpiStart: TCrbAcpiStart;
    Clock: TTpmClockRoutine;
    Pause: TTpmPauseRoutine;
    Log: TTpmLogRoutine;
    Context: Pointer;
  end;

{ The transport's routines over a TTpmCrb (the transport's context). }
procedure GetCrbOperations(out Operations: TTpmTransportOperations);

{ crb_map_io: Crb's start method, routines and Context set; Ranges the
  device's memory (at most CrbMaximumRanges), Control the TPM2 table's
  control address. 0 or an error. }
function SetUpCrb(var Crb: TTpmCrb; Ranges: PCrbRange; RangeCount: Integer; Control: QWord;
  Map: TCrbMap): LongInt;

{ For the setup's checks and the tests. }
function CrbHasIdle(StartMethod: LongWord): Boolean;

implementation

uses
  Firmware.TpmCommands;

procedure Note(var Crb: TTpmCrb; Text: PChar);
begin
  if Crb.Log <> nil then
    Crb.Log(Crb.Context, Text, False, 0);
end;

function CrbHasIdle(StartMethod: LongWord): Boolean;
begin
  Result := not ((StartMethod = TpmStartMethodAcpi) or (StartMethod = TpmStartMethodCommandBufferAcpi) or
    (StartMethod = TpmStartMethodArmSmc));
end;

{ crb_wait_for_reg_32. }
function WaitForRegister(var Crb: TTpmCrb; Register: PByte; Mask, Value: LongWord; Milliseconds: LongWord): Boolean;
var
  Stop: QWord;
begin
  Stop := Crb.Clock() + Milliseconds;
  repeat
    if (Crb.Read(Register) and Mask) = Value then
      Exit(True);
    Crb.Pause(1);
  until Crb.Clock() >= Stop;
  Result := (Crb.Read(Register) and Mask) = Value;
end;

function GoIdle(var Crb: TTpmCrb): LongInt;
begin
  Result := 0;
  if not CrbHasIdle(Crb.StartMethod) then
    Exit;
  Crb.Write(Crb.Tail + CrbControlRequest, CrbRequestGoIdle);
  if not WaitForRegister(Crb, Crb.Tail + CrbControlRequest, CrbRequestGoIdle, 0, TpmTimeoutC) then
  begin
    Note(Crb, 'goIdle timed out');
    Result := TpmErrorTimedOut;
  end;
end;

function CommandReady(var Crb: TTpmCrb): LongInt;
begin
  Result := 0;
  if not CrbHasIdle(Crb.StartMethod) then
    Exit;
  Crb.Write(Crb.Tail + CrbControlRequest, CrbRequestCommandReady);
  if not WaitForRegister(Crb, Crb.Tail + CrbControlRequest, CrbRequestCommandReady, 0, TpmTimeoutC) then
  begin
    Note(Crb, 'cmdReady timed out');
    Result := TpmErrorTimedOut;
  end;
end;

function RequestLocality(var Crb: TTpmCrb): LongInt;
const
  Wanted = CrbLocalityAssigned or CrbLocalityRegistersValid;
begin
  Result := 0;
  if Crb.Head = nil then
    Exit;
  Crb.Write(Crb.Head + CrbLocalityControl, CrbLocalityRequestAccess);
  if not WaitForRegister(Crb, Crb.Head + CrbLocalityState, Wanted, Wanted, TpmTimeoutC) then
  begin
    Note(Crb, 'TPM_LOC_STATE_x.requestAccess timed out');
    Result := TpmErrorTimedOut;
  end;
end;

function RelinquishLocality(var Crb: TTpmCrb): LongInt;
begin
  Result := 0;
  if Crb.Head = nil then
    Exit;
  Crb.Write(Crb.Head + CrbLocalityControl, CrbLocalityRelinquish);
  if not WaitForRegister(Crb, Crb.Head + CrbLocalityState, CrbLocalityAssigned or CrbLocalityRegistersValid,
     CrbLocalityRegistersValid, TpmTimeoutC) then
  begin
    Note(Crb, 'TPM_LOC_STATE_x.Relinquish timed out');
    Result := TpmErrorTimedOut;
  end;
end;

function OperationGoIdle(Context: Pointer): LongInt;
begin
  Result := GoIdle(PTpmCrb(Context)^);
end;

function OperationCommandReady(Context: Pointer): LongInt;
begin
  Result := CommandReady(PTpmCrb(Context)^);
end;

function OperationRequestLocality(Context: Pointer; Locality: LongInt): LongInt;
begin
  Result := RequestLocality(PTpmCrb(Context)^);
end;

function OperationRelinquishLocality(Context: Pointer; Locality: LongInt): LongInt;
begin
  Result := RelinquishLocality(PTpmCrb(Context)^);
end;

function OperationStatus(Context: Pointer): Byte;
var
  Crb: PTpmCrb;
begin
  Crb := PTpmCrb(Context);
  Result := 0;
  if (Crb^.Read(Crb^.Tail + CrbControlStart) and CrbStartInvoke) <> CrbStartInvoke then
    Result := CrbDriverComplete;
end;

function OperationReceive(Context: Pointer; Data: PByte; Capacity: LongWord): LongInt;
var
  Crb: PTpmCrb;
  Expected, Index: LongWord;
begin
  Crb := PTpmCrb(Context);
  if Capacity < TpmHeaderSize then
    Exit(TpmErrorIo);
  if (Crb^.Read(Crb^.Tail + CrbControlStatus) and CrbStatusError) <> 0 then
    Exit(TpmErrorIo);
  for Index := 0 to 7 do
    Data[Index] := Crb^.Response[Index];
  Expected := ReadBigEndian32(Data + 2);
  if (Expected > Capacity) or (Expected < TpmHeaderSize) then
    Exit(TpmErrorIo);
  Index := 8;
  while Index < Expected do
  begin
    Data[Index] := Crb^.Response[Index];
    Inc(Index);
  end;
  Result := LongInt(Expected);
end;

function OperationSend(Context: Pointer; Data: PByte; Length: LongWord): LongInt;
var
  Crb: PTpmCrb;
  Index: LongWord;
begin
  Crb := PTpmCrb(Context);
  Result := 0;
  Crb^.Write(Crb^.Tail + CrbControlCancel, 0);
  if Length > Crb^.CommandBytes then
  begin
    if Crb^.Log <> nil then
      Crb^.Log(Crb^.Context, 'invalid command count value', True, Length);
    Exit(TpmErrorTooBig);
  end;
  Index := 0;
  while Index < Length do
  begin
    Crb^.Command[Index] := Data[Index];
    Inc(Index);
  end;
  { wmb: the caller's Write orders the buffer's stores before it. }
  if (Crb^.StartMethod = TpmStartMethodCommandBuffer) or (Crb^.StartMethod = TpmStartMethodMemoryMapped) or
     Crb^.IsMsft0101 then
    Crb^.Write(Crb^.Tail + CrbControlStart, CrbStartInvoke);
  if (Crb^.StartMethod = TpmStartMethodAcpi) or (Crb^.StartMethod = TpmStartMethodCommandBufferAcpi) then
    Result := Crb^.AcpiStart(Crb^.Context);
end;

procedure OperationCancel(Context: Pointer);
var
  Crb: PTpmCrb;
begin
  Crb := PTpmCrb(Context);
  Crb^.Write(Crb^.Tail + CrbControlCancel, CrbCancelInvoke);
  if ((Crb^.StartMethod = TpmStartMethodAcpi) or (Crb^.StartMethod = TpmStartMethodCommandBufferAcpi)) and
     (Crb^.AcpiStart(Crb^.Context) <> 0) then
    Note(Crb^, 'ACPI Start failed');
end;

function OperationRequestCanceled(Context: Pointer; Status: Byte): Boolean;
var
  Crb: PTpmCrb;
begin
  Crb := PTpmCrb(Context);
  Result := (Crb^.Read(Crb^.Tail + CrbControlCancel) and CrbCancelInvoke) = CrbCancelInvoke;
end;

procedure GetCrbOperations(out Operations: TTpmTransportOperations);
begin
  Operations.Status := @OperationStatus;
  Operations.Send := @OperationSend;
  Operations.Receive := @OperationReceive;
  Operations.Cancel := @OperationCancel;
  Operations.RequestCanceled := @OperationRequestCanceled;
  Operations.GoIdle := @OperationGoIdle;
  Operations.CommandReady := @OperationCommandReady;
  Operations.RequestLocality := @OperationRequestLocality;
  Operations.RelinquishLocality := @OperationRelinquishLocality;
  Operations.CompleteMask := CrbDriverComplete;
  Operations.CompleteValue := CrbDriverComplete;
  Operations.SetTpm2Timeouts := nil;
end;

{ The range holding Physical (-1 none). }
function RangeHolding(Ranges: PCrbRange; RangeCount: Integer; Physical: QWord): Integer;
var
  Index: Integer;
begin
  for Index := 0 to RangeCount - 1 do
    if (Physical >= Ranges[Index].Start) and (Physical <= Ranges[Index].Start + Ranges[Index].Length - 1) then
      Exit(Index);
  Result := -1;
end;

{ crb_fixup_cmd_size. }
function FixUpSize(var Crb: TTpmCrb; constref Range: TCrbRange; Start: QWord; Size: LongWord): LongWord;
begin
  Result := Size;
  if (Range.Start > Start) or (Range.Start + Range.Length - 1 < Start) then
    Exit;
  if Start + Size - 1 <= Range.Start + Range.Length - 1 then
    Exit;
  Note(Crb, '[Firmware Bug]: ACPI region does not cover the entire command/response buffer');
  Result := LongWord(Range.Start + Range.Length - Start);
end;

function SetUpCrb(var Crb: TTpmCrb; Ranges: PCrbRange; RangeCount: Integer; Control: QWord;
  Map: TCrbMap): LongInt;
var
  Index, ControlRange: Integer;
  CommandBytes, ResponseBytes: LongWord;
  CommandPhysical, ResponsePhysical: QWord;
begin
  Crb.Head := nil;
  if RangeCount < 1 then
  begin
    Note(Crb, '[Firmware Bug]: TPM2 ACPI table does not define a memory resource');
    Exit(TpmErrorInvalid);
  end;
  ControlRange := -1;
  for Index := 0 to RangeCount - 1 do
    if (Control >= Ranges[Index].Start) and
       (Control + CrbTailBytes - 1 <= Ranges[Index].Start + Ranges[Index].Length - 1) then
    begin
      ControlRange := Index;
      Break;
    end;
  Crb.Tail := Map(Crb.Context, Control, CrbTailBytes);
  if Crb.Tail = nil then
    Exit(TpmErrorInvalid);
  if (Crb.StartMethod = TpmStartMethodCommandBuffer) or (Crb.StartMethod = TpmStartMethodMemoryMapped) then
  begin
    if (ControlRange >= 0) and (Control = Ranges[ControlRange].Start + CrbHeadBytes) then
      Crb.Head := Map(Crb.Context, Ranges[ControlRange].Start, CrbHeadBytes)
    else
      Note(Crb, '[Firmware Bug]: Bad ACPI memory layout');
  end;
  Result := RequestLocality(Crb);
  if Result <> 0 then
    Exit;
  Result := CommandReady(Crb);
  if Result = 0 then
  begin
    CommandPhysical := (QWord(Crb.Read(Crb.Tail + CrbControlCommandHigh)) shl 32) or
      Crb.Read(Crb.Tail + CrbControlCommandLow);
    CommandBytes := Crb.Read(Crb.Tail + CrbControlCommandSize);
    Index := RangeHolding(Ranges, RangeCount, CommandPhysical);
    if Index >= 0 then
      CommandBytes := FixUpSize(Crb, Ranges[Index], CommandPhysical, CommandBytes);
    Crb.Command := Map(Crb.Context, CommandPhysical, CommandBytes);
    if Crb.Command = nil then
      Result := TpmErrorInvalid
    else
    begin
      { ctrl_rsp_pa is 64 bits, little endian. }
      ResponsePhysical := (QWord(Crb.Read(Crb.Tail + CrbControlResponseAddress + 4)) shl 32) or
        Crb.Read(Crb.Tail + CrbControlResponseAddress);
      ResponseBytes := Crb.Read(Crb.Tail + CrbControlResponseSize);
      Index := RangeHolding(Ranges, RangeCount, ResponsePhysical);
      if Index >= 0 then
        ResponseBytes := FixUpSize(Crb, Ranges[Index], ResponsePhysical, ResponseBytes);
      if CommandPhysical <> ResponsePhysical then
      begin
        Crb.Response := Map(Crb.Context, ResponsePhysical, ResponseBytes);
        if Crb.Response = nil then
          Result := TpmErrorInvalid;
      end
      else if CommandBytes <> ResponseBytes then
      begin
        Note(Crb, '[Firmware Bug]: overlapping command and response buffer sizes are not identical');
        Result := TpmErrorInvalid;
      end
      else
        Crb.Response := Crb.Command;
    end;
    if Result = 0 then
    begin
      Crb.CommandBytes := CommandBytes;
      Crb.CommandPhysical := CommandPhysical;
      Crb.ResponsePhysical := ResponsePhysical;
      Crb.ResponseBytes := ResponseBytes;
    end;
    GoIdle(Crb);
  end;
  RelinquishLocality(Crb);
end;

end.
