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
  The ME's registers (Linux 7.3.7's hw-me.c): the host and ME control
  and status registers, the two circular buffers (a slot is 4 bytes;
  depth and pointers are in the status registers), the link reset and
  start, the interrupt bits, D0i3 (left on exit, entered when the
  driver stops) and the firmware status registers in configuration
  space. Runtime power gating (mei_me_pg_enter_sync and the legacy
  isolation handshake) is not used: the device stays in D0 while
  driven, as Linux with runtime power management off.
}
unit Drivers.MeiHardware;

{$mode objfpc}

interface

uses
  Drivers.MeiTypes;

function MeiHostStatusRead(Device: PMeiDevice): LongWord;
procedure MeiHostStatusWrite(Device: PMeiDevice; Value: LongWord);
{ mei_hcsr_set: written with the status bits masked (writing them
  clears them). }
procedure MeiHostStatusSet(Device: PMeiDevice; Value: LongWord);
procedure MeiSetInterruptGenerate(Device: PMeiDevice);

function MeiReadFirmwareStatus(Device: PMeiDevice; out Values: array of LongWord; out Count: Integer): LongInt;
{ "XXXXXXXX XXXXXXXX ..." as mei_fw_status2str. }
procedure MeiFirmwareStatusText(Device: PMeiDevice; var Text: array of Char);
function MeiTraceStatus(Device: PMeiDevice; out Trace: LongWord): LongInt;
function MeiHardwareConfig(Device: PMeiDevice): LongInt;

function MeiInterruptSource(HostStatus: LongWord): LongWord;
procedure MeiClearInterrupts(Device: PMeiDevice);
procedure MeiEnableInterrupts(Device: PMeiDevice);
procedure MeiDisableInterrupts(Device: PMeiDevice);
{ me_intr_clear on a status already read. }
procedure MeiClearInterruptsWith(Device: PMeiDevice; HostStatus: LongWord);
{ The quick handler (mei_me_irq_quick_handler): True when the device
  interrupted, its interrupts then off until the thread handler ends.
  Registers only: safe in an interrupt handler. }
function MeiQuickInterrupt(Device: PMeiDevice): Boolean;

function MeiHostIsReady(Device: PMeiDevice): Boolean;
function MeiHardwareIsReady(Device: PMeiDevice): Boolean;
function MeiHardwareIsResetting(Device: PMeiDevice): Boolean;
procedure MeiHostSetReady(Device: PMeiDevice);
function MeiHardwareReset(Device: PMeiDevice; EnableInterrupts: Boolean): LongInt;
function MeiHardwareStart(Device: PMeiDevice): LongInt;
function MeiPowerGateBlocked(Device: PMeiDevice): Boolean;
function MeiPowerGateInTransition(Device: PMeiDevice): Boolean;
procedure MeiPowerGateInterrupt(Device: PMeiDevice; Source: LongWord);

function MeiHostBufferIsEmpty(Device: PMeiDevice): Boolean;
function MeiHostBufferEmptySlots(Device: PMeiDevice): LongInt;
{ mei_me_hbuf_write: the header words (HeaderLength a multiple of 4),
  then the data, then the interrupt to the ME. }
function MeiWriteMessage(Device: PMeiDevice; Header: PLongWord; HeaderLength: LongWord;
  Data: PByte; DataLength: LongWord): LongInt;
function MeiCountFullReadSlots(Device: PMeiDevice): LongInt;
function MeiReadHeaderWord(Device: PMeiDevice): LongWord;
{ Reads Length bytes (whole slots; the last one cut), then tells the
  ME the buffer moved. Buffer may be nil to discard. }
procedure MeiReadSlots(Device: PMeiDevice; Buffer: PByte; Length: LongWord);

implementation

uses
  Runtime.Memory;

function ReadRegister(Device: PMeiDevice; Offset: LongWord): LongWord; inline;
begin
  Result := Device^.ReadRegister(Device^.Context, Offset);
end;

procedure WriteRegister(Device: PMeiDevice; Offset, Value: LongWord); inline;
begin
  Device^.WriteRegister(Device^.Context, Offset, Value);
end;

function MeiHostStatusRead(Device: PMeiDevice): LongWord;
begin
  Result := ReadRegister(Device, MeiHostStatus);
end;

procedure MeiHostStatusWrite(Device: PMeiDevice; Value: LongWord);
begin
  WriteRegister(Device, MeiHostStatus, Value);
end;

procedure MeiHostStatusSet(Device: PMeiDevice; Value: LongWord);
begin
  MeiHostStatusWrite(Device, Value and not LongWord(MeiHostStatusMask));
end;

procedure MeiSetInterruptGenerate(Device: PMeiDevice);
begin
  MeiHostStatusSet(Device, MeiHostStatusRead(Device) or MeiHostInterruptGenerate);
end;

function MeStatusRead(Device: PMeiDevice): LongWord;
begin
  Result := ReadRegister(Device, MeiMeStatus);
end;

function ReadStatusRegister(Device: PMeiDevice; Offset: LongWord): LongWord;
begin
  Result := 0;
  if Device^.ReadConfig <> nil then
    Device^.ReadConfig(Device^.Context, Offset, Result);
end;

function MeiReadFirmwareStatus(Device: PMeiDevice; out Values: array of LongWord; out Count: Integer): LongInt;
var
  Index: Integer;
begin
  Count := 0;
  if Device^.ReadConfig = nil then
    Exit(MeiErrorInvalid);
  Count := Device^.StatusRegisterCount;
  for Index := 0 to Count - 1 do
  begin
    if Index > High(Values) then
      Break;
    Result := Device^.ReadConfig(Device^.Context, Device^.StatusRegisters[Index], Values[Index]);
    if Result <> 0 then
      Exit;
  end;
  Result := 0;
end;

procedure MeiFirmwareStatusText(Device: PMeiDevice; var Text: array of Char);
const
  Digits: array[0..15] of Char = '0123456789ABCDEF';
var
  Values: array[0..MeiFirmwareStatusMaximum - 1] of LongWord;
  Count, Index, Digit, Position: Integer;
begin
  Position := 0;
  if (MeiReadFirmwareStatus(Device, Values, Count) = 0) and (High(Text) >= MeiFirmwareStatusMaximum * 9) then
    for Index := 0 to Count - 1 do
    begin
      if Index > 0 then
      begin
        Text[Position] := ' ';
        Inc(Position);
      end;
      for Digit := 7 downto 0 do
      begin
        Text[Position] := Digits[(Values[Index] shr (Digit * 4)) and $F];
        Inc(Position);
      end;
    end;
  Text[Position] := #0;
end;

function MeiTraceStatus(Device: PMeiDevice; out Trace: LongWord): LongInt;
begin
  Trace := 0;
  if not Device^.TraceSupported then
    Exit(MeiErrorNotSupported);
  Trace := ReadRegister(Device, MeiTraceRegister);
  Result := 0;
end;

function MeiPowerGateBlocked(Device: PMeiDevice): Boolean;
begin
  { mei_csc_pg_blocked. }
  Result := (ReadStatusRegister(Device, MeiFirmwareStatus2) and MeiStatus2D3Block) = MeiStatus2D3Block;
end;

function MeiHardwareConfig(Device: PMeiDevice): LongInt;
var
  Status1: LongWord;
begin
  if Device^.ReadConfig = nil then
    Exit(MeiErrorInvalid);
  Device^.HostBufferDepth := Byte((MeiHostStatusRead(Device) and MeiHostDepthMask) shr 24);
  Status1 := ReadStatusRegister(Device, MeiFirmwareStatus1);
  Device^.D0i3Supported := (Status1 and MeiStatus1D0i3Supported) = MeiStatus1D0i3Supported;
  Device^.PowerGateState := MeiPowerGateOff;
  if Device^.D0i3Supported and ((ReadRegister(Device, MeiD0i3Control) and MeiD0i3Entered) <> 0) then
    Device^.PowerGateState := MeiPowerGateOn;
  Result := 0;
end;

function MeiInterruptSource(HostStatus: LongWord): LongWord;
begin
  Result := HostStatus and MeiHostStatusMask;
end;

procedure DisableInterruptsWith(Device: PMeiDevice; HostStatus: LongWord);
begin
  MeiHostStatusSet(Device, HostStatus and not LongWord(MeiHostEnableMask));
end;

procedure MeiClearInterruptsWith(Device: PMeiDevice; HostStatus: LongWord);
begin
  if MeiInterruptSource(HostStatus) <> 0 then
    MeiHostStatusWrite(Device, HostStatus);
end;

procedure MeiClearInterrupts(Device: PMeiDevice);
begin
  MeiClearInterruptsWith(Device, MeiHostStatusRead(Device));
end;

procedure MeiEnableInterrupts(Device: PMeiDevice);
begin
  if Device^.UsesPolling then
    Exit;
  MeiHostStatusSet(Device, MeiHostStatusRead(Device) or MeiHostEnableMask);
end;

procedure MeiDisableInterrupts(Device: PMeiDevice);
begin
  DisableInterruptsWith(Device, MeiHostStatusRead(Device));
end;

function MeiQuickInterrupt(Device: PMeiDevice): Boolean;
var
  HostStatus: LongWord;
begin
  HostStatus := MeiHostStatusRead(Device);
  if MeiInterruptSource(HostStatus) = 0 then
    Exit(False);
  DisableInterruptsWith(Device, HostStatus);
  Result := True;
end;

procedure ResetRelease(Device: PMeiDevice);
var
  HostStatus: LongWord;
begin
  HostStatus := MeiHostStatusRead(Device);
  HostStatus := (HostStatus or MeiHostInterruptGenerate) and not LongWord(MeiHostReset);
  MeiHostStatusSet(Device, HostStatus);
end;

procedure MeiHostSetReady(Device: PMeiDevice);
var
  HostStatus: LongWord;
begin
  HostStatus := MeiHostStatusRead(Device);
  if not Device^.UsesPolling then
    HostStatus := HostStatus or MeiHostEnableMask;
  MeiHostStatusSet(Device, HostStatus or MeiHostInterruptGenerate or MeiHostReady);
end;

function MeiHostIsReady(Device: PMeiDevice): Boolean;
begin
  Result := (MeiHostStatusRead(Device) and MeiHostReady) = MeiHostReady;
end;

function MeiHardwareIsReady(Device: PMeiDevice): Boolean;
begin
  Result := (MeStatusRead(Device) and MeiMeReady) = MeiMeReady;
end;

function MeiHardwareIsResetting(Device: PMeiDevice): Boolean;
begin
  Result := (MeStatusRead(Device) and MeiMeReset) = MeiMeReset;
end;

function HardwareReadyArrived(Device: PMeiDevice; Context: Pointer): Boolean;
begin
  Result := Device^.HardwareReadyReceived;
end;

function MeiHardwareStart(Device: PMeiDevice): LongInt;
begin
  { mei_me_hw_ready_wait (the PXP check is for graphics controllers). }
  MeiWaitUntil(Device, @HardwareReadyArrived, nil, MeiHardwareReadyMilliseconds);
  if not Device^.HardwareReadyReceived then
  begin
    MeiSay(Device, 'wait hw ready failed');
    Exit(MeiErrorTimerExpired);
  end;
  ResetRelease(Device);
  Device^.HardwareReadyReceived := False;
  MeiHostSetReady(Device);
  Result := 0;
end;

{ --- D0i3 -------------------------------------------------------------------- }

function D0i3Read(Device: PMeiDevice): LongWord;
begin
  Result := ReadRegister(Device, MeiD0i3Control);
end;

function D0i3Set(Device: PMeiDevice; WithInterrupt: Boolean): LongWord;
var
  Value: LongWord;
begin
  Value := D0i3Read(Device) or MeiD0i3Entered;
  if WithInterrupt then
    Value := Value or MeiD0i3InterruptRequest
  else
    Value := Value and not LongWord(MeiD0i3InterruptRequest);
  WriteRegister(Device, MeiD0i3Control, Value);
  Result := D0i3Read(Device);
end;

function D0i3Unset(Device: PMeiDevice): LongWord;
var
  Value: LongWord;
begin
  Value := (D0i3Read(Device) and not LongWord(MeiD0i3Entered)) or MeiD0i3InterruptRequest;
  WriteRegister(Device, MeiD0i3Control, Value);
  Result := D0i3Read(Device);
end;

{ mei_me_d0i3_enter: no interrupt asked for, nothing waited for. }
procedure D0i3Enter(Device: PMeiDevice);
begin
  if (D0i3Read(Device) and MeiD0i3Entered) = 0 then
    D0i3Set(Device, False);
  Device^.PowerGateState := MeiPowerGateOn;
  Device^.PowerGateEvent := MeiPgEventIdle;
end;

function D0i3InterruptArrived(Device: PMeiDevice; Context: Pointer): Boolean;
begin
  Result := Device^.PowerGateEvent = MeiPgEventInterruptReceived;
end;

function D0i3ExitSync(Device: PMeiDevice): LongInt;
begin
  Device^.PowerGateEvent := MeiPgEventInterruptWait;
  Result := 0;
  if ((D0i3Read(Device) and MeiD0i3Entered) <> 0) and
    ((D0i3Unset(Device) and MeiD0i3InProgress) <> 0) then
  begin
    MeiWaitUntil(Device, @D0i3InterruptArrived, nil, MeiD0i3Milliseconds);
    if (Device^.PowerGateEvent <> MeiPgEventInterruptReceived) and
      ((D0i3Read(Device) and MeiD0i3Entered) <> 0) then
    begin
      Device^.PowerGateEvent := MeiPgEventIdle;
      Exit(MeiErrorTimerExpired);
    end;
  end;
  Device^.PowerGateState := MeiPowerGateOff;
  Device^.PowerGateEvent := MeiPgEventIdle;
end;

function MeiPowerGateInTransition(Device: PMeiDevice): Boolean;
begin
  Result := (Device^.PowerGateEvent >= MeiPgEventWait) and (Device^.PowerGateEvent <= MeiPgEventInterruptWait);
end;

procedure MeiPowerGateInterrupt(Device: PMeiDevice; Source: LongWord);
begin
  if not Device^.D0i3Supported then
  begin
    { mei_me_pg_legacy_intr. }
    if Device^.PowerGateEvent <> MeiPgEventInterruptWait then
      Exit;
    Device^.PowerGateEvent := MeiPgEventInterruptReceived;
    Device^.PowerGateState := MeiPowerGateOff;
    Device^.Wake(Device);
    Exit;
  end;
  { mei_me_d0i3_intr. }
  if (Device^.PowerGateEvent = MeiPgEventInterruptWait) and ((Source and MeiD0i3InterruptStatus) <> 0) then
  begin
    Device^.PowerGateEvent := MeiPgEventInterruptReceived;
    if Device^.PowerGateState = MeiPowerGateOn then
    begin
      Device^.PowerGateState := MeiPowerGateOff;
      { H_RDY may be wiped during power gating. }
      if Device^.HbmState <> HbmIdle then
        MeiHostSetReady(Device);
    end
    else
      Device^.PowerGateState := MeiPowerGateOn;
    Device^.Wake(Device);
  end;
  { A firmware-initiated exit from D0i3 asks for a runtime resume; the
    device is never left in D0i3 while driven. }
end;

function MeiHardwareReset(Device: PMeiDevice; EnableInterrupts: Boolean): LongInt;
var
  HostStatus: LongWord;
begin
  if EnableInterrupts then
  begin
    MeiEnableInterrupts(Device);
    if Device^.D0i3Supported then
    begin
      Result := D0i3ExitSync(Device);
      if Result <> 0 then
        Exit;
    end
    else
    begin
      Device^.PowerGateState := MeiPowerGateOff;
      Device^.PowerGateBlocked := MeiPowerGateBlocked(Device);
    end;
  end;
  HostStatus := MeiHostStatusRead(Device);
  { H_RST lit from an earlier reset that did not finish: asserting it
    again would be ignored. }
  if (HostStatus and MeiHostReset) = MeiHostReset then
  begin
    MeiSayHex(Device, 'H_RST is set = 0x', HostStatus);
    MeiHostStatusSet(Device, HostStatus and not LongWord(MeiHostReset));
    HostStatus := MeiHostStatusRead(Device);
  end;
  HostStatus := HostStatus or MeiHostReset or MeiHostInterruptGenerate or MeiHostStatusMask;
  if not EnableInterrupts or Device^.UsesPolling then
    HostStatus := HostStatus and not LongWord(MeiHostEnableMask);
  Device^.HardwareReadyReceived := False;
  MeiHostStatusWrite(Device, HostStatus);
  { The read makes sure the posted write arrived. }
  HostStatus := MeiHostStatusRead(Device);
  if (HostStatus and MeiHostReset) = 0 then
    MeiSayHex(Device, 'H_RST is not set = 0x', HostStatus);
  if (HostStatus and MeiHostReady) = MeiHostReady then
    MeiSayHex(Device, 'H_RDY is not cleared 0x', HostStatus);
  if not EnableInterrupts then
  begin
    ResetRelease(Device);
    if Device^.D0i3Supported then
      D0i3Enter(Device);
  end;
  Result := 0;
end;

{ --- The circular buffers ------------------------------------------------------ }

function HostBufferFilledSlots(Device: PMeiDevice): Byte;
var
  HostStatus: LongWord;
begin
  HostStatus := MeiHostStatusRead(Device);
  Result := Byte(((HostStatus and MeiHostWritePointerMask) shr 16) - ((HostStatus and MeiHostReadPointerMask) shr 8));
end;

function MeiHostBufferIsEmpty(Device: PMeiDevice): Boolean;
begin
  Result := HostBufferFilledSlots(Device) = 0;
end;

function MeiHostBufferEmptySlots(Device: PMeiDevice): LongInt;
var
  Filled: Byte;
begin
  Filled := HostBufferFilledSlots(Device);
  if Filled > Device^.HostBufferDepth then
    Exit(MeiErrorOverflow);
  Result := Byte(Device^.HostBufferDepth - Filled);
end;

function MeiWriteMessage(Device: PMeiDevice; Header: PLongWord; HeaderLength: LongWord;
  Data: PByte; DataLength: LongWord): LongInt;
var
  EmptySlots: LongInt;
  Index, Remainder: LongWord;
  Last: LongWord;
begin
  if (Header = nil) or ((HeaderLength and 3) <> 0) then
    Exit(MeiErrorInvalid);
  if (Data = nil) and (DataLength <> 0) then
  begin
    MeiSayNumber(Device, 'wrong parameters null data with data_len = ', DataLength);
    Exit(MeiErrorInvalid);
  end;
  EmptySlots := MeiHostBufferEmptySlots(Device);
  if EmptySlots < 0 then
    Exit(MeiErrorOverflow);
  if MeiDataToSlots(HeaderLength + DataLength) > LongWord(EmptySlots) then
    Exit(MeiErrorMessageSize);
  Index := 0;
  while Index < HeaderLength div MeiSlotBytes do
  begin
    WriteRegister(Device, MeiHostBufferWindow, Header[Index]);
    Inc(Index);
  end;
  Index := 0;
  while Index + MeiSlotBytes <= DataLength do
  begin
    WriteRegister(Device, MeiHostBufferWindow, PLongWord(Data + Index)^);
    Inc(Index, MeiSlotBytes);
  end;
  Remainder := DataLength and 3;
  if Remainder > 0 then
  begin
    Last := 0;
    CopyMemory(@Last, @Data[DataLength - Remainder], Remainder);
    WriteRegister(Device, MeiHostBufferWindow, Last);
  end;
  MeiSetInterruptGenerate(Device);
  if not MeiHardwareIsReady(Device) then
    Exit(MeiErrorIo);
  Result := 0;
end;

function MeiCountFullReadSlots(Device: PMeiDevice): LongInt;
var
  MeStatus: LongWord;
  Depth, Filled: Byte;
begin
  MeStatus := MeStatusRead(Device);
  Depth := Byte((MeStatus and MeiMeDepthMask) shr 24);
  Filled := Byte(((MeStatus and MeiMeWritePointerMask) shr 16) - ((MeStatus and MeiMeReadPointerMask) shr 8));
  if Filled > Depth then
    Exit(MeiErrorOverflow);
  Result := Filled;
end;

function MeiReadHeaderWord(Device: PMeiDevice): LongWord;
begin
  Result := ReadRegister(Device, MeiMeBufferWindow);
end;

procedure MeiReadSlots(Device: PMeiDevice; Buffer: PByte; Length: LongWord);
var
  Word: LongWord;
  Offset: LongWord;
begin
  Offset := 0;
  while Length >= MeiSlotBytes do
  begin
    Word := ReadRegister(Device, MeiMeBufferWindow);
    if Buffer <> nil then
      PLongWord(Buffer + Offset)^ := Word;
    Inc(Offset, MeiSlotBytes);
    Dec(Length, MeiSlotBytes);
  end;
  if Length > 0 then
  begin
    Word := ReadRegister(Device, MeiMeBufferWindow);
    if Buffer <> nil then
      CopyMemory(@Buffer[Offset], @Word, Length);
  end;
  MeiSetInterruptGenerate(Device);
end;

end.
