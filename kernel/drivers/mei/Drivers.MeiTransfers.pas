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
  MEI reads and writes (Linux 7.3.7's client.c, interrupt.c and bus.c):
  flow control credits, starting a read (a flow control message; fixed
  address clients need none), a write's first fragment as the host
  buffer allows (mei_cl_write), what the interrupt thread writes once
  the buffer is free (mei_irq_write_handler: the writes the firmware
  took complete, the control messages in their order, then the queued
  writes) and the completions it runs at its end (mei_cl_complete).
  The in-kernel send and receive (__mei_cl_send_timeout,
  __mei_cl_recv) are here too. Device lock held throughout.
}
unit Drivers.MeiTransfers;

{$mode objfpc}

interface

uses
  Drivers.MeiTypes;

{ mei_cl_vt_support_check: 0 or -EOPNOTSUPP. }
function MeiVtagSupported(Client: PMeiHostClient): LongInt;
{ mei_cl_read_start: Length at least the mtu; Owner is the open file. }
function MeiStartRead(Client: PMeiHostClient; Length: LongWord; Owner: Pointer): LongInt;
{ mei_cl_write: Request (a write, on no list) is sent or queued; the
  list owns it then. Request^.Blocking waits for the firmware to take
  it. Its length, or an error. }
function MeiWriteRequest(Client: PMeiHostClient; Request: PMeiRequest; TimeoutMilliseconds: LongWord): LongInt;
{ __mei_cl_send_timeout: Data is copied. Blocking waits until the
  firmware took it. }
function MeiSend(Client: PMeiHostClient; Data: PByte; Length: LongWord; Vtag: Byte; Internal, Blocking: Boolean;
  TimeoutMilliseconds: LongWord): LongInt;
{ __mei_cl_recv: at most Length bytes of the next message, waiting at
  most TimeoutMilliseconds (0: forever). }
function MeiReceive(Client: PMeiHostClient; Buffer: PByte; Length: LongWord; TimeoutMilliseconds: LongWord): LongInt;

{ mei_cl_complete and mei_irq_compl_handler. }
procedure MeiCompleteRequest(Request: PMeiRequest);
procedure MeiCompleteList(var Completed: TMeiRequestList);
{ mei_irq_write_handler: finished requests go to Completed. }
function MeiWriteControls(Device: PMeiDevice; var Completed: TMeiRequestList): LongInt;

implementation

uses
  Runtime.Memory,
  Drivers.MeiHardware,
  Drivers.MeiClients,
  Drivers.MeiHbm,
  Drivers.MeiRequests;

const
  FlowControlBytes = 8;
  { struct mei_ext_meta_hdr and struct mei_ext_hdr_vtag. }
  VtagHeaderBytes = 8;

{ --- Credits ------------------------------------------------------------------ }

function TransmitCreditsAvailable(Client: PMeiHostClient): LongInt;
begin
  if Client^.MeClient = nil then
    Exit(MeiErrorInvalid);
  if (Client^.TransmitCredits > 0) or MeiClientIsFixed(Client) then
    Exit(1);
  if MeiClientIsSingleReceiveBuffer(Client) and (Client^.MeClient^.TransmitCredits > 0) then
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
  if MeiClientIsSingleReceiveBuffer(Client) then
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

function MeiVtagSupported(Client: PMeiHostClient): LongInt;
begin
  if not Client^.Device^.FeatureVtag then
    Exit(MeiErrorNotSupported);
  if Client^.MeClient = nil then
    Exit(0);
  if (Client^.MeClient^.Properties.Flags and 2) = 0 then
    Exit(MeiErrorNotSupported);
  Result := 0;
end;

{ mei_cl_set_read_by_fp: the vtag map's one entry. }
procedure SetReadByOwner(Client: PMeiHostClient; Owner: Pointer);
begin
  if Client^.HasVtag and (Client^.VtagOwner = Owner) then
    Client^.VtagPendingRead := True;
end;

{ --- Reads -------------------------------------------------------------------- }

function MeiStartRead(Client: PMeiHostClient; Length: LongWord; Owner: Pointer): LongInt;
var
  Device: PMeiDevice;
  Request: PMeiRequest;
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
  { The hardware has one read pending at a time. }
  if Client^.ReceiveCredits <> 0 then
  begin
    SetReadByOwner(Client, Owner);
    Exit(MeiErrorBusy);
  end;
  Request := MeiEnqueueControl(Client, Length, MeiOperationRead, Owner);
  if Request = nil then
    Exit(MeiErrorNoMemory);
  SetReadByOwner(Client, Owner);
  if MeiAcquireHostBuffer(Device) then
  begin
    Result := MeiHbmFlowControlRequest(Device, Client);
    if Result < 0 then
    begin
      MeiFreeRequest(Request);
      Exit;
    end;
    MeiMoveToList(Request, Client^.ReadPending);
  end;
  Inc(Client^.ReceiveCredits);
  Result := 0;
end;

{ mei_cl_add_rd_completed, with the vtag map of one open file. }
procedure AddCompletedRead(Client: PMeiHostClient; Request: PMeiRequest);
begin
  if MeiVtagSupported(Client) = 0 then
  begin
    { mei_cl_fp_by_vtag: no such vtag, the client went away. }
    if not Client^.HasVtag or (Client^.Vtag <> Request^.Vtag) then
    begin
      MeiFreeRequest(Request);
      Exit;
    end;
    Request^.Owner := Client^.VtagOwner;
    { mei_cl_reset_read_by_vtag; mei_cl_read_vtag_add_fc finds no other
      entry waiting. }
    Client^.VtagPendingRead := False;
  end;
  MeiMoveToList(Request, Client^.ReadCompleted);
end;

{ --- Writes ------------------------------------------------------------------- }

{ mei_msg_hdr_init: the header and, on the first fragment of a write
  with a vtag, the vtag extension. Its length in bytes. }
function BuildHeader(Request: PMeiRequest; out Header: array of LongWord): LongWord;
var
  Client: PMeiHostClient;
  Extension: LongWord;
begin
  Client := Request^.Client;
  Header[0] := MeiHeader(MeiClientMeId(Client), MeiClientHostAddress(Client), 0, False);
  if Request^.Internal then
    Header[0] := Header[0] or MeiHeaderInternal;
  Result := 4;
  if (Request^.Vtag <> 0) and (Request^.Index = 0) then
  begin
    Header[0] := Header[0] or MeiHeaderExtended;
    { meta: count 1, size 1 slot; the vtag header: type, 1 slot, vtag. }
    Header[1] := 1 or (MeiVtagHeaderSlots shl 8);
    Header[2] := MeiExtendedVtag or (MeiVtagHeaderSlots shl 8) or (LongWord(Request^.Vtag) shl 16);
    Result := 4 + VtagHeaderBytes;
  end;
  Extension := Result - 4;
  Header[0] := Header[0] or ((Extension and $1FF) shl 16);
end;

procedure AddHeaderLength(var Header: LongWord; DataBytes: LongWord; Complete: Boolean);
var
  Length: LongWord;
begin
  Length := MeiHeaderLength(Header) + DataBytes;
  Header := (Header and not LongWord($1FF shl 16)) or ((Length and $1FF) shl 16);
  if Complete then
    Header := Header or MeiHeaderComplete;
end;

{ mei_cl_irq_write. There is no DMA ring here (it is never set up). }
function IrqWrite(Client: PMeiHostClient; Request: PMeiRequest; var Completed: TMeiRequestList): LongInt;
var
  Device: PMeiDevice;
  Header: array[0..2] of LongWord;
  HeaderBytes, BufferBytes, HostBytes, DataBytes: LongWord;
  Slots: LongInt;
  First, Complete: Boolean;
  Data: PByte;
begin
  Device := Client^.Device;
  First := Request^.Index = 0;
  if First then
    Result := TransmitCreditsAvailable(Client)
  else
    Result := 1;
  if Result = 0 then
    Exit;
  if Result > 0 then
  begin
    BufferBytes := 0;
    Data := nil;
    if Request^.Data <> nil then
    begin
      BufferBytes := Request^.Size - Request^.Index;
      Data := Request^.Data + Request^.Index;
    end;
    Slots := MeiHostBufferEmptySlots(Device);
    if Slots < 0 then
      Result := MeiErrorOverflow
    else
    begin
      HostBytes := (LongWord(Slots) * MeiSlotBytes) and MeiMessageMaximumLengthMask;
      HeaderBytes := BuildHeader(Request, Header);
      { Split only when the whole host buffer is free; else wait for it. }
      if HeaderBytes + BufferBytes <= HostBytes then
      begin
        DataBytes := BufferBytes;
        Complete := True;
      end
      else if LongWord(Slots) = Device^.HostBufferDepth then
      begin
        BufferBytes := HostBytes - HeaderBytes;
        DataBytes := BufferBytes;
        Complete := False;
      end
      else
        Exit(0);
      AddHeaderLength(Header[0], DataBytes, Complete);
      Result := MeiWriteMessage(Device, @Header[0], HeaderBytes, Data, DataBytes);
      if Result = 0 then
      begin
        Client^.Status := 0;
        Client^.WritingState := MeiWriting;
        Inc(Request^.Index, BufferBytes);
        if First and (ReduceTransmitCredits(Client) <> 0) then
          Result := MeiErrorIo
        else
        begin
          if Complete then
            MeiMoveToList(Request, Device^.WriteWaitingList);
          Exit(0);
        end;
      end;
    end;
  end;
  Client^.Status := Result;
  MeiMoveToList(Request, Completed);
end;

function WriteDone(Device: PMeiDevice; Context: Pointer): Boolean;
begin
  Result := (PMeiHostClient(Context)^.WritingState = MeiWriteComplete) or
    not MeiClientIsConnected(PMeiHostClient(Context));
end;

function MeiWriteRequest(Client: PMeiHostClient; Request: PMeiRequest; TimeoutMilliseconds: LongWord): LongInt;
var
  Device: PMeiDevice;
  Header: array[0..2] of LongWord;
  HeaderBytes, BufferBytes, HostBytes: LongWord;
  Slots: LongInt;
  Complete: Boolean;
begin
  Device := Client^.Device;
  BufferBytes := Request^.Size;
  Request^.Index := 0;
  Client^.WritingState := MeiWriteIdle;
  Result := TransmitCreditsAvailable(Client);
  if Result < 0 then
  begin
    MeiFreeRequest(Request);
    Exit;
  end;
  HeaderBytes := BuildHeader(Request, Header);
  Complete := False;
  if (Result = 0) or not MeiAcquireHostBuffer(Device) then
    Result := BufferBytes
  else
  begin
    Slots := MeiHostBufferEmptySlots(Device);
    if Slots < 0 then
      { As Linux: queued all the same, and the error returned. }
      Result := MeiErrorOverflow
    else
    begin
      HostBytes := (LongWord(Slots) * MeiSlotBytes) and MeiMessageMaximumLengthMask;
      if HeaderBytes + BufferBytes <= HostBytes then
        Complete := True
      else
        BufferBytes := HostBytes - HeaderBytes;
      AddHeaderLength(Header[0], BufferBytes, Complete);
      Result := MeiWriteMessage(Device, @Header[0], HeaderBytes, Request^.Data, BufferBytes);
      if Result = 0 then
        Result := ReduceTransmitCredits(Client);
      if Result <> 0 then
      begin
        MeiFreeRequest(Request);
        Exit;
      end;
      Client^.WritingState := MeiWriting;
      Request^.Index := BufferBytes;
      Result := Request^.Size;
    end;
  end;
  if Complete then
    MeiQueueTransmit(Request, Device^.WriteWaitingList)
  else
    MeiQueueTransmit(Request, Device^.WriteList);
  if Request^.Blocking and (Client^.WritingState <> MeiWriteComplete) then
  begin
    if not MeiWaitUntil(Device, @WriteDone, Client, TimeoutMilliseconds) then
    begin
      { Something fatal: the client's queues go. }
      MeiFreeClientTransmits(Device^.WriteList, Client, nil);
      MeiFreeClientTransmits(Device^.WriteWaitingList, Client, nil);
      Exit(MeiErrorTimerExpired);
    end;
    if Client^.WritingState <> MeiWriteComplete then
      Exit(MeiErrorFault);
  end;
end;

function QueueHasRoom(Device: PMeiDevice; Context: Pointer): Boolean;
var
  Client: PMeiHostClient;
begin
  Client := PMeiHostClient(Context);
  Result := (Client^.WritingState = MeiWriteComplete) or not MeiClientIsConnected(Client);
end;

function MeiSend(Client: PMeiHostClient; Data: PByte; Length: LongWord; Vtag: Byte; Internal, Blocking: Boolean;
  TimeoutMilliseconds: LongWord): LongInt;
var
  Device: PMeiDevice;
  Request: PMeiRequest;
begin
  Device := Client^.Device;
  if not (Device^.State in [MeiStateEnabled, MeiStatePoweringDown]) or not MeiClientIsConnected(Client) then
    Exit(MeiErrorNoDevice);
  if not Client^.MeClient^.Active then
    Exit(MeiErrorNotTty);
  if Vtag <> 0 then
  begin
    Result := MeiVtagSupported(Client);
    if Result <> 0 then
      Exit;
  end;
  if Length > MeiClientMtu(Client) then
    Exit(MeiErrorFileTooBig);
  while Client^.TransmitQueued >= Device^.TransmitQueueLimit do
  begin
    if not MeiWaitUntil(Device, @QueueHasRoom, Client, TimeoutMilliseconds) then
      Exit(MeiErrorTimerExpired);
    if not MeiClientIsConnected(Client) then
      Exit(MeiErrorNoDevice);
  end;
  Request := MeiAllocateRequest(Client, Length, MeiOperationWrite, nil);
  if Request = nil then
    Exit(MeiErrorNoMemory);
  Request^.Vtag := Vtag;
  Request^.Internal := Internal;
  Request^.Blocking := Blocking;
  if Length <> 0 then
    CopyMemory(Request^.Data, Data, Length);
  Result := MeiWriteRequest(Client, Request, TimeoutMilliseconds);
end;

function ReadArrived(Device: PMeiDevice; Context: Pointer): Boolean;
begin
  Result := (MeiCompletedRead(PMeiHostClient(Context), nil) <> nil) or
    not MeiClientIsConnected(PMeiHostClient(Context));
end;

function MeiReceive(Client: PMeiHostClient; Buffer: PByte; Length: LongWord; TimeoutMilliseconds: LongWord): LongInt;
var
  Device: PMeiDevice;
  Request: PMeiRequest;
begin
  Device := Client^.Device;
  if not (Device^.State in [MeiStateEnabled, MeiStatePoweringDown]) then
    Exit(MeiErrorNoDevice);
  Request := MeiCompletedRead(Client, nil);
  if Request = nil then
  begin
    Result := MeiStartRead(Client, Length, nil);
    if (Result <> 0) and (Result <> MeiErrorBusy) then
      Exit;
    if TimeoutMilliseconds = 0 then
      TimeoutMilliseconds := High(LongWord);
    if not MeiWaitUntil(Device, @ReadArrived, Client, TimeoutMilliseconds) then
      Exit(MeiErrorTimerExpired);
    if not MeiClientIsConnected(Client) then
      Exit(MeiErrorNoDevice);
    Request := MeiCompletedRead(Client, nil);
    if Request = nil then
      Exit(0);
  end;
  Result := Request^.Status;
  if Result = 0 then
  begin
    if Length > Request^.Index then
      Length := Request^.Index;
    CopyMemory(Buffer, Request^.Data, Length);
    Result := Length;
  end;
  MeiDeleteCompletedRead(Request);
end;

{ --- Completions -------------------------------------------------------------- }

procedure MeiCompleteRequest(Request: PMeiRequest);
var
  Client: PMeiHostClient;
begin
  Client := Request^.Client;
  MeiTakeOffList(Request);
  case Request^.Operation of
    MeiOperationWrite:
      begin
        MeiDequeueTransmit(Request);
        Client^.WritingState := MeiWriteComplete;
        MeiWakeClient(Client);
      end;
    MeiOperationRead:
      begin
        AddCompletedRead(Client, Request);
        if not MeiClientIsFixed(Client) and (Client^.ReceiveCredits > 0) then
          Dec(Client^.ReceiveCredits);
        MeiWakeClient(Client);
      end;
    MeiOperationConnect, MeiOperationDisconnect:
      MeiWakeClient(Client);
    MeiOperationDisconnectAnswer:
      begin
        MeiFreeRequest(Request);
        MeiSetClientDisconnected(Client);
      end;
  end;
end;

procedure MeiCompleteList(var Completed: TMeiRequestList);
var
  Request, Next: PMeiRequest;
begin
  Request := Completed.First;
  while Request <> nil do
  begin
    Next := Request^.Next;
    MeiCompleteRequest(Request);
    Request := Next;
  end;
end;

{ --- The interrupt thread's writes ------------------------------------------- }

{ mei_cl_irq_read: the flow control message of a read that waited. }
function IrqRead(Client: PMeiHostClient; Request: PMeiRequest; var Completed: TMeiRequestList): LongInt;
begin
  if not MeiListIsEmpty(Client^.ReadPending) then
    Exit(0);
  Result := MeiHostSlotsFor(Client^.Device, FlowControlBytes);
  if Result <> 0 then
    Exit;
  Result := MeiHbmFlowControlRequest(Client^.Device, Client);
  if Result <> 0 then
  begin
    Client^.Status := Result;
    Request^.Index := 0;
    MeiMoveToList(Request, Completed);
    Exit;
  end;
  MeiMoveToList(Request, Client^.ReadPending);
end;

function MeiWriteControls(Device: PMeiDevice; var Completed: TMeiRequestList): LongInt;
var
  Request, Next: PMeiRequest;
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
  Request := Device^.WriteWaitingList.First;
  while Request <> nil do
  begin
    Next := Request^.Next;
    Request^.Client^.Status := 0;
    Request^.Client^.WritingState := MeiWriteComplete;
    MeiMoveToList(Request, Completed);
    Request := Next;
  end;
  { The control messages, in the order they were asked for. }
  Request := Device^.ControlWriteList.First;
  while Request <> nil do
  begin
    Next := Request^.Next;
    case Request^.Operation of
      MeiOperationDisconnect: Result := MeiIrqDisconnect(Request^.Client, Request, Completed);
      MeiOperationRead: Result := IrqRead(Request^.Client, Request, Completed);
      MeiOperationConnect: Result := MeiIrqConnect(Request^.Client, Request, Completed);
      MeiOperationDisconnectAnswer: Result := MeiIrqDisconnectAnswer(Request^.Client, Request, Completed);
    else
      Result := 0;
    end;
    if Result <> 0 then
      Exit;
    Request := Next;
  end;
  Request := Device^.WriteList.First;
  while Request <> nil do
  begin
    Next := Request^.Next;
    Result := IrqWrite(Request^.Client, Request, Completed);
    if Result <> 0 then
      Exit;
    Request := Next;
  end;
  Result := 0;
end;

end.
