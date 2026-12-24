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
  MEI reads and writes (Linux 7.3.7's client.c and interrupt.c): flow
  control credits, starting a read (a flow control message; fixed
  address clients need none), writing a message in fragments as the
  host buffer allows, and what the interrupt thread writes once the
  buffer is free (mei_irq_write_handler): completing the writes the
  firmware took, the control messages, then the queued writes. A
  client has one write in flight (Linux queues up to tx_queue_limit).
}
unit Drivers.MeiTransfers;

{$mode objfpc}

interface

uses
  Drivers.MeiTypes;

function MeiStartRead(Client: PMeiHostClient): LongInt;
procedure MeiCompleteRead(Client: PMeiHostClient);
{ mei_cl_write with a blocking request (MEI_CL_IO_TX_BLOCKING):
  Length, or an error. Data stays the caller's until it returns. }
function MeiWriteClient(Client: PMeiHostClient; Data: PByte; Length: LongWord; Internal: Boolean;
  TimeoutMilliseconds: LongWord): LongInt;
{ From the interrupt thread. }
function MeiWriteControls(Device: PMeiDevice): LongInt;

implementation

uses
  Drivers.MeiHardware,
  Drivers.MeiClients,
  Drivers.MeiHbm;

function SingleReceiveBuffer(Client: PMeiHostClient): Boolean;
begin
  Result := (Client^.MeClient^.Properties.Flags and 1) <> 0;
end;

{ --- Credits, reads and writes ----------------------------------------------- }

function TransmitCreditsAvailable(Client: PMeiHostClient): LongInt;
begin
  if Client^.MeClient = nil then
    Exit(MeiErrorInvalid);
  if (Client^.TransmitCredits > 0) or MeiClientIsFixed(Client) then
    Exit(1);
  if SingleReceiveBuffer(Client) and (Client^.MeClient^.TransmitCredits > 0) then
    Exit(1);
  Result := 0;
end;

function ReduceTransmitCredits(Client: PMeiHostClient): LongInt;
begin
  if Client^.MeClient = nil then
    Exit(MeiErrorInvalid);
  Result := 0;
  if MeiClientIsFixed(Client) then
    Exit;
  if SingleReceiveBuffer(Client) then
  begin
    if Client^.MeClient^.TransmitCredits <= 0 then
      Exit(MeiErrorInvalid);
    Dec(Client^.MeClient^.TransmitCredits);
  end
  else
  begin
    if Client^.TransmitCredits <= 0 then
      Exit(MeiErrorInvalid);
    Dec(Client^.TransmitCredits);
  end;
end;

function MeiStartRead(Client: PMeiHostClient): LongInt;
var
  Device: PMeiDevice;
begin
  Device := Client^.Device;
  if not MeiClientIsConnected(Client) then
    Exit(MeiErrorNoDevice);
  if not Client^.MeClient^.Active then
  begin
    MeiSay(Device, 'no such me client');
    Exit(MeiErrorNotTty);
  end;
  if MeiClientIsFixed(Client) then
    Exit(0);
  { One read pending at a time. }
  if Client^.ReceiveCredits <> 0 then
    Exit(MeiErrorBusy);
  Include(Client^.ControlWaiting, MeiControlRead);
  if MeiAcquireHostBuffer(Device) then
  begin
    Result := MeiHbmFlowControlRequest(Device, Client);
    if Result < 0 then
    begin
      Exclude(Client^.ControlWaiting, MeiControlRead);
      Exit;
    end;
    Exclude(Client^.ControlWaiting, MeiControlRead);
    Client^.ReadPending := True;
    Client^.ReadLength := 0;
  end;
  Inc(Client^.ReceiveCredits);
  Result := 0;
end;

procedure MeiCompleteRead(Client: PMeiHostClient);
begin
  Client^.ReadPending := False;
  Client^.ReadCompleted := True;
  if not MeiClientIsFixed(Client) and (Client^.ReceiveCredits > 0) then
    Dec(Client^.ReceiveCredits);
  Client^.Device^.Wake(Client^.Device);
end;

procedure CompleteWrite(Client: PMeiHostClient);
begin
  Client^.WriteQueued := False;
  Client^.WriteWaiting := False;
  Client^.WritingState := MeiWriteComplete;
  Client^.Device^.Wake(Client^.Device);
end;

{ One fragment of the write (1: nothing written now); the header has no
  extension (no vtag, no GSC header). The first fragment mei_cl_write
  sends is cut to what the host buffer holds (AnySplit); later ones,
  from the interrupt thread, only when the whole buffer is free. }
function WriteFragment(Client: PMeiHostClient; First, AnySplit: Boolean): LongInt;
var
  Device: PMeiDevice;
  Header: LongWord;
  Slots: LongInt;
  BufferBytes, HostBytes, DataBytes: LongWord;
  Complete: Boolean;
begin
  Device := Client^.Device;
  BufferBytes := Client^.WriteLength - Client^.WriteOffset;
  Slots := MeiHostBufferEmptySlots(Device);
  if Slots < 0 then
    Exit(MeiErrorOverflow);
  HostBytes := (LongWord(Slots) * MeiSlotBytes) and MeiMessageMaximumLengthMask;
  if 4 + BufferBytes <= HostBytes then
  begin
    DataBytes := BufferBytes;
    Complete := True;
  end
  else if (AnySplit or (LongWord(Slots) = Device^.HostBufferDepth)) and (HostBytes >= 4) then
  begin
    DataBytes := HostBytes - 4;
    Complete := False;
  end
  else
    Exit(1);
  Header := MeiHeader(MeiClientMeId(Client), MeiClientHostAddress(Client), DataBytes, Complete);
  if Client^.WriteInternal then
    Header := Header or MeiHeaderInternal;
  Result := MeiWriteMessage(Device, @Header, 4, Client^.WriteData + Client^.WriteOffset, DataBytes);
  if Result <> 0 then
    Exit;
  Client^.Status := 0;
  Client^.WritingState := MeiWriting;
  Inc(Client^.WriteOffset, DataBytes);
  if First and (ReduceTransmitCredits(Client) <> 0) then
    Exit(MeiErrorIo);
  if Complete then
  begin
    Client^.WriteQueued := False;
    Client^.WriteWaiting := True;
  end;
  Result := 0;
end;

function WriteDone(Device: PMeiDevice; Context: Pointer): Boolean;
begin
  Result := (PMeiHostClient(Context)^.WritingState = MeiWriteComplete) or
    not MeiClientIsConnected(PMeiHostClient(Context));
end;

function MeiWriteClient(Client: PMeiHostClient; Data: PByte; Length: LongWord; Internal: Boolean;
  TimeoutMilliseconds: LongWord): LongInt;
var
  Device: PMeiDevice;
  Credits: LongInt;
begin
  Device := Client^.Device;
  { __mei_cl_send_timeout's checks. }
  if not (Device^.State in [MeiStateEnabled, MeiStatePoweringDown]) or not MeiClientIsConnected(Client) then
    Exit(MeiErrorNoDevice);
  if not Client^.MeClient^.Active then
    Exit(MeiErrorNotTty);
  if Length > MeiClientMtu(Client) then
    Exit(MeiErrorFileTooBig);
  if Client^.WriteQueued or Client^.WriteWaiting then
    Exit(MeiErrorBusy);
  Client^.WriteData := Data;
  Client^.WriteLength := Length;
  Client^.WriteOffset := 0;
  Client^.WriteInternal := Internal;
  Client^.WritingState := MeiWriteIdle;
  Credits := TransmitCreditsAvailable(Client);
  if Credits < 0 then
    Exit(Credits);
  Client^.WriteQueued := True;
  if (Credits > 0) and MeiAcquireHostBuffer(Device) then
  begin
    Result := WriteFragment(Client, True, True);
    if Result < 0 then
    begin
      Client^.WriteQueued := False;
      Client^.Status := Result;
      Exit;
    end;
  end;
  if Client^.WritingState <> MeiWriteComplete then
  begin
    if not MeiWaitUntil(Device, @WriteDone, Client, TimeoutMilliseconds) then
    begin
      { Something fatal: the queues go. }
      Client^.WriteQueued := False;
      Client^.WriteWaiting := False;
      Exit(MeiErrorTimerExpired);
    end;
    if Client^.WritingState <> MeiWriteComplete then
      Exit(MeiErrorFault);
  end;
  Result := Length;
end;

{ --- The interrupt thread's writes (mei_irq_write_handler) ----------------------- }

function WriteClientControls(Client: PMeiHostClient): LongInt;
var
  Device: PMeiDevice;
begin
  Device := Client^.Device;
  Result := 0;
  if MeiControlDisconnect in Client^.ControlWaiting then
  begin
    Result := MeiHostSlotsFor(Device, 4);
    if Result = 0 then
      Result := MeiSendDisconnect(Client);
    if Result <> 0 then
      Exit;
  end;
  if (MeiControlRead in Client^.ControlWaiting) and not Client^.ReadPending then
  begin
    Result := MeiHostSlotsFor(Device, 8);
    if Result <> 0 then
      Exit;
    Result := MeiHbmFlowControlRequest(Device, Client);
    Exclude(Client^.ControlWaiting, MeiControlRead);
    if Result <> 0 then
    begin
      Client^.Status := Result;
      Client^.ReadStatus := Result;
      Client^.ReadLength := 0;
      MeiCompleteRead(Client);
      Exit;
    end;
    Client^.ReadPending := True;
    Client^.ReadLength := 0;
  end;
  if (MeiControlConnect in Client^.ControlWaiting) and not MeiOtherIsConnecting(Client) then
  begin
    Result := MeiHostSlotsFor(Device, 4);
    if Result = 0 then
      Result := MeiSendConnect(Client);
    if Result <> 0 then
      Exit;
  end;
  if MeiControlDisconnectAnswer in Client^.ControlWaiting then
  begin
    Result := MeiHostSlotsFor(Device, 4);
    if Result <> 0 then
      Exit;
    Result := MeiHbmDisconnectAnswer(Device, Client);
    Exclude(Client^.ControlWaiting, MeiControlDisconnectAnswer);
    MeiSetClientDisconnected(Client);
  end;
end;

function MeiWriteControls(Device: PMeiDevice): LongInt;
var
  Client, Next: PMeiHostClient;
  Slots: LongInt;
begin
  if not MeiAcquireHostBuffer(Device) then
    Exit(0);
  Slots := MeiHostBufferEmptySlots(Device);
  if Slots < 0 then
    Exit(MeiErrorOverflow);
  if Slots = 0 then
    Exit(MeiErrorMessageSize);
  { Every write the firmware took is complete. }
  Client := Device^.HostClients;
  while Client <> nil do
  begin
    if Client^.WriteWaiting then
    begin
      Client^.Status := 0;
      CompleteWrite(Client);
    end;
    Client := Client^.Next;
  end;
  Client := Device^.HostClients;
  while Client <> nil do
  begin
    Next := Client^.Next;
    Result := WriteClientControls(Client);
    if Result <> 0 then
      Exit;
    Client := Next;
  end;
  Client := Device^.HostClients;
  while Client <> nil do
  begin
    if Client^.WriteQueued then
    begin
      Result := TransmitCreditsAvailable(Client);
      if (Client^.WriteOffset <> 0) or (Result > 0) then
      begin
        Result := WriteFragment(Client, Client^.WriteOffset = 0, False);
        if Result < 0 then
        begin
          Client^.Status := Result;
          CompleteWrite(Client);
          Exit;
        end;
      end
      else if Result < 0 then
      begin
        Client^.Status := Result;
        CompleteWrite(Client);
        Exit;
      end;
    end;
    Client := Client^.Next;
  end;
  Result := 0;
end;

end.
