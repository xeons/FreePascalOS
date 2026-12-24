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
  The MEI interrupt thread (Linux 7.3.7's mei_me_irq_thread_handler in
  hw-me.c and interrupt.c): the firmware's ready and reset, messages
  read from the ME's buffer (bus messages to Drivers.MeiHbm, client
  messages to their client), then what waits to be written, and the
  2 s stall timer (mei_timer). It runs on the driver's interrupt
  worker with the device lock held, after the quick handler turned the
  device's interrupts off; they go on again at its end. A reset the
  timer asks for runs on the driver's other worker (reset_work), as
  waiting for the firmware there needs this thread.
}
unit Drivers.MeiInterrupt;

{$mode objfpc}

interface

uses
  Drivers.MeiTypes;

procedure MeiThreadHandler(Device: PMeiDevice);
{ The stall timer: True if it should run again in 2 s. }
function MeiTimer(Device: PMeiDevice): Boolean;

implementation

uses
  Runtime.Memory,
  Drivers.MeiHardware,
  Drivers.MeiHbm,
  Drivers.MeiClients,
  Drivers.MeiTransfers;

function HeaderIsValid(Header: LongWord): LongInt;
var
  Expected: LongWord;
begin
  if (Header = 0) or ((Header and MeiHeaderReservedMask) <> 0) then
    Exit(MeiErrorBadMessage);
  Expected := 0;
  if (Header and MeiHeaderDmaRing) <> 0 then
    Inc(Expected, MeiSlotBytes);
  if (Header and MeiHeaderExtended) <> 0 then
    Inc(Expected, MeiSlotBytes);
  if MeiHeaderLength(Header) < Expected then
    Exit(MeiErrorBadMessage);
  Result := 0;
end;

procedure DiscardMessage(Device: PMeiDevice; Header: LongWord; Length: LongWord);
begin
  { A DMA ring message's data is in the ring, never set up here. }
  if (Header and MeiHeaderDmaRing) <> 0 then
    Length := 0;
  MeiReadSlots(Device, nil, Length);
end;

{ mei_cl_irq_read_msg. }
procedure ReadClientMessage(Client: PMeiHostClient; Header: LongWord);
var
  Device: PMeiDevice;
  Length, ExtendedLength, Capacity, Offset, Limit: LongWord;
  Meta: PByte;
  HasVtag, HasGsc, HasBuffer: Boolean;
  Status: LongInt;
begin
  Device := Client^.Device;
  Length := MeiHeaderLength(Header);
  ExtendedLength := 0;
  Meta := nil;
  if (Header and MeiHeaderExtended) <> 0 then
  begin
    Meta := PByte(@Device^.ReadHeader[1]);
    ExtendedLength := 4 + LongWord(Meta[1]) * 4;
    Dec(Length, ExtendedLength);
  end;
  Status := 0;
  HasBuffer := Client^.ReadPending;
  if not HasBuffer then
  begin
    if not MeiClientIsFixed(Client) then
    begin
      MeiSay(Device, 'pending read cb not found');
      DiscardMessage(Device, Header, Length);
      Exit;
    end;
    { A fixed address client's message needs no read asked for; one
      message is kept until taken. }
    if Client^.ReadCompleted then
    begin
      DiscardMessage(Device, Header, Length);
      Exit;
    end;
    Client^.ReadPending := True;
    Client^.ReadLength := 0;
    Client^.ReadStatus := 0;
    HasBuffer := True;
  end;
  if Meta <> nil then
  begin
    HasVtag := False;
    HasGsc := False;
    Offset := 4;
    Limit := 4 + LongWord(Meta[1]) * 4;
    while Offset < Limit do
    begin
      case Meta[Offset] of
        MeiExtendedVtag: HasVtag := True;
        MeiExtendedGsc: HasGsc := True;
      else
        MeiSay(Device, 'unknown extended header');
        Status := MeiErrorProtocol;
      end;
      if Meta[Offset + 1] = 0 then
        Break;
      Inc(Offset, LongWord(Meta[Offset + 1]) * 4);
    end;
    if not HasVtag and not HasGsc then
      Status := MeiErrorProtocol;
    { No GSC header is asked for by a host interface. }
    if HasGsc then
    begin
      MeiSay(Device, 'gsc extended header is not supported');
      Status := MeiErrorProtocol;
    end;
  end;
  if (Status = 0) and not MeiClientIsConnected(Client) then
    Status := MeiErrorNoDevice;
  if (Status = 0) and ((Header and MeiHeaderDmaRing) <> 0) then
    Status := MeiErrorProtocol;
  Capacity := MeiClientMtu(Client);
  if Capacity > MeiClientBufferBytes then
    Capacity := MeiClientBufferBytes;
  if (Status = 0) and (Client^.ReadLength + Length > Capacity) then
    Status := MeiErrorMessageSize;
  if Status <> 0 then
  begin
    if HasBuffer then
    begin
      Client^.ReadStatus := Status;
      MeiCompleteRead(Client);
    end;
    DiscardMessage(Device, Header, Length);
    Exit;
  end;
  MeiReadSlots(Device, @Client^.ReadBuffer[Client^.ReadLength], Length);
  Inc(Client^.ReadLength, Length);
  if (Header and MeiHeaderComplete) <> 0 then
    MeiCompleteRead(Client);
end;

procedure ClearReadHeader(Device: PMeiDevice);
begin
  ZeroMemory(@Device^.ReadHeader, SizeOf(Device^.ReadHeader));
  Device^.ReadHeaderCount := 0;
end;

{ mei_irq_read_handler. }
function ReadMessage(Device: PMeiDevice; var Slots: LongInt): LongInt;
var
  Header, Left, ExtendedSize: LongWord;
  HeaderEnd, Index: Integer;
  Client: PMeiHostClient;
begin
  if Device^.ReadHeader[0] = 0 then
  begin
    Device^.ReadHeader[0] := MeiReadHeaderWord(Device);
    Device^.ReadHeaderCount := 1;
    Dec(Slots);
    Result := HeaderIsValid(Device^.ReadHeader[0]);
    if Result <> 0 then
    begin
      MeiSayHex(Device, 'corrupted message header 0x', Device^.ReadHeader[0]);
      Exit;
    end;
  end;
  Header := Device^.ReadHeader[0];
  if LongWord(Slots) * MeiSlotBytes < MeiHeaderLength(Header) then
  begin
    MeiSayHex(Device, 'less data available than length=', Slots);
    Exit(MeiErrorNoData);
  end;
  HeaderEnd := 1;
  Left := MeiHeaderLength(Header);
  if (Header and MeiHeaderExtended) <> 0 then
  begin
    if Device^.ReadHeader[1] = 0 then
    begin
      Device^.ReadHeader[1] := MeiReadHeaderWord(Device);
      Inc(Device^.ReadHeaderCount);
      Dec(Slots);
    end;
    ExtendedSize := 4 + ((Device^.ReadHeader[1] shr 8) and $FF) * 4;
    if Left < ExtendedSize then
    begin
      MeiSayNumber(Device, 'corrupted message header len ', MeiHeaderLength(Header));
      Exit(MeiErrorBadMessage);
    end;
    Dec(Left, ExtendedSize);
    HeaderEnd := ((Device^.ReadHeader[1] shr 8) and $FF) + 2;
    if HeaderEnd > High(Device^.ReadHeader) then
    begin
      MeiSayNumber(Device, 'extended message size too big ', HeaderEnd - 2);
      Exit(MeiErrorBadMessage);
    end;
    for Index := Device^.ReadHeaderCount to HeaderEnd - 1 do
    begin
      Device^.ReadHeader[Index] := MeiReadHeaderWord(Device);
      Inc(Device^.ReadHeaderCount);
      Dec(Slots);
    end;
  end;
  if (Header and MeiHeaderDmaRing) <> 0 then
  begin
    if Left <> MeiSlotBytes then
    begin
      MeiSayNumber(Device, 'corrupted message header len ', MeiHeaderLength(Header));
      Exit(MeiErrorBadMessage);
    end;
    Device^.ReadHeader[HeaderEnd] := MeiReadHeaderWord(Device);
    Inc(Device^.ReadHeaderCount);
    Dec(Slots);
    { The length word is read: the message's length loses it. }
    Header := (Header and not LongWord($1FF shl 16)) or (((MeiHeaderLength(Header) - MeiSlotBytes) and $1FF) shl 16);
    Device^.ReadHeader[0] := Header;
  end;
  if (MeiHeaderHost(Header) = 0) and (MeiHeaderMe(Header) = 0) then
  begin
    Result := MeiHbmDispatch(Device, Header);
    if Result <> 0 then
      Exit;
  end
  else
  begin
    Client := MeiFindClientByAddress(Device, MeiHeaderMe(Header), MeiHeaderHost(Header));
    if Client <> nil then
      ReadClientMessage(Client, Header)
    else if (MeiHeaderHost(Header) = 0) or (Device^.State = MeiStatePowerDown) then
      { A fixed address client nobody connected, or a client cleaned
        away while powering down: dropped quietly. }
      DiscardMessage(Device, Header, MeiHeaderLength(Header))
    else
    begin
      MeiSayHex(Device, 'no destination client found 0x', Device^.ReadHeader[0]);
      Exit(MeiErrorBadMessage);
    end;
  end;
  ClearReadHeader(Device);
  Slots := MeiCountFullReadSlots(Device);
  if Slots = MeiErrorOverflow then
  begin
    MeiSay(Device, 'resetting due to slots overflow.');
    Exit(MeiErrorRange);
  end;
  Result := 0;
end;

procedure ScheduleReset(Device: PMeiDevice);
begin
  Device^.ScheduleWork(Device, MeiWorkReset);
end;

procedure MeiThreadHandler(Device: PMeiDevice);
var
  HostStatus: LongWord;
  Slots, Status: LongInt;
begin
  HostStatus := MeiHostStatusRead(Device);
  MeiClearInterruptsWith(Device, HostStatus);
  { The firmware wants a reset. }
  if not MeiHardwareIsReady(Device) and (Device^.State <> MeiStateResetting) then
  begin
    MeiSayNumber(Device, 'FW not ready: resetting: dev_state = ', Ord(Device^.State));
    if Device^.State in [MeiStatePoweringDown, MeiStatePowerDown] then
      MeiDisconnectAllClients(Device)
    else if Device^.State <> MeiStateDisabled then
      ScheduleReset(Device);
    MeiEnableInterrupts(Device);
    Exit;
  end;
  if MeiHardwareIsResetting(Device) then
    MeiSetInterruptGenerate(Device);
  MeiPowerGateInterrupt(Device, MeiInterruptSource(HostStatus));
  if not MeiHostIsReady(Device) then
  begin
    if MeiHardwareIsReady(Device) then
    begin
      if Device^.State = MeiStateEnabled then
        ScheduleReset(Device)
      else
      begin
        { The device can be started. }
        Device^.HardwareReadyReceived := True;
        Device^.Wake(Device);
      end;
    end;
    MeiEnableInterrupts(Device);
    Exit;
  end;
  Device^.PowerGateBlocked := MeiPowerGateBlocked(Device);
  Slots := MeiCountFullReadSlots(Device);
  while Slots > 0 do
  begin
    Status := ReadMessage(Device, Slots);
    { The firmware's write may not all be there yet: the next interrupt
      reads the rest. }
    if Status = MeiErrorNoData then
      Break;
    if Status <> 0 then
    begin
      MeiSayNumber(Device, 'mei_irq_read_handler ret = ', Status);
      if not (Device^.State in [MeiStateResetting, MeiStateDisabled, MeiStatePoweringDown, MeiStatePowerDown]) then
        ScheduleReset(Device);
      MeiEnableInterrupts(Device);
      Exit;
    end;
  end;
  Device^.HostBufferReady := MeiHostBufferIsEmpty(Device);
  { During the power gating handshake only its own answer is written. }
  if not (Device^.PowerGateEvent in [MeiPgEventWait, MeiPgEventReceived]) then
  begin
    MeiWriteControls(Device);
    Device^.HostBufferReady := MeiHostBufferIsEmpty(Device);
  end;
  MeiEnableInterrupts(Device);
end;

function MeiTimer(Device: PMeiDevice): Boolean;
var
  Client: PMeiHostClient;
begin
  Result := False;
  { Interrupts stalled during the handshake. }
  if (Device^.State = MeiStateInitClients) and (Device^.HbmState <> HbmIdle) and (Device^.InitClientsTimer <> 0) then
  begin
    Dec(Device^.InitClientsTimer);
    if Device^.InitClientsTimer = 0 then
    begin
      MeiSayNumber(Device, 'timer: init clients timeout hbm_state = ', Ord(Device^.HbmState));
      ScheduleReset(Device);
      Exit(False);
    end;
    Result := True;
  end;
  if Device^.State <> MeiStateEnabled then
    Exit(Result and (Device^.State <> MeiStateDisabled));
  Client := Device^.HostClients;
  while Client <> nil do
  begin
    if Client^.TimerCount <> 0 then
    begin
      Dec(Client^.TimerCount);
      if Client^.TimerCount = 0 then
      begin
        MeiSay(Device, 'timer: connect/disconnect timeout.');
        MeiConnectTimedOut(Client);
        Exit(False);
      end;
      Result := True;
    end;
    Client := Client^.Next;
  end;
end;

end.
