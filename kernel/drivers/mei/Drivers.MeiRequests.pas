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
  MEI request blocks and their lists (Linux 7.3.7's client.c: struct
  mei_cl_cb, mei_cl_alloc_cb, mei_io_cb_free, the list flushes and the
  completed reads). A block is on at most one list; moving it to
  another takes it off the first (list_move_tail). Device lock held.
}
unit Drivers.MeiRequests;

{$mode objfpc}

interface

uses
  Drivers.MeiTypes;

procedure MeiInitializeList(out List: TMeiRequestList);
function MeiListIsEmpty(constref List: TMeiRequestList): Boolean;
{ list_move_tail (list_add_tail for a block on no list). }
procedure MeiMoveToList(Request: PMeiRequest; var List: TMeiRequestList);
{ list_del_init. }
procedure MeiTakeOffList(Request: PMeiRequest);

{ mei_cl_alloc_cb: Length bytes of data (none for 0); nil without
  memory. }
function MeiAllocateRequest(Client: PMeiHostClient; Length: LongWord; Operation: TMeiOperation;
  Owner: Pointer): PMeiRequest;
{ mei_io_cb_free: off its list, freed. nil is ignored. }
procedure MeiFreeRequest(Request: PMeiRequest);
{ mei_cl_enqueue_ctrl_wr_cb: a read gets at least the client's mtu. }
function MeiEnqueueControl(Client: PMeiHostClient; Length: LongWord; Operation: TMeiOperation;
  Owner: Pointer): PMeiRequest;
{ mei_tx_cb_enqueue and mei_tx_cb_dequeue (the latter frees it). }
procedure MeiQueueTransmit(Request: PMeiRequest; var List: TMeiRequestList);
procedure MeiDequeueTransmit(Request: PMeiRequest);

{ mei_io_list_flush_cl: Client's blocks off List; reads (and here the
  firmware's disconnect answers, which nobody else owns) are freed. }
procedure MeiFlushClientList(var List: TMeiRequestList; Client: PMeiHostClient);
{ mei_io_tx_list_free_cl: Client's writes (of Owner; nil any) freed. }
procedure MeiFreeClientTransmits(var List: TMeiRequestList; Client: PMeiHostClient; Owner: Pointer);
{ mei_cl_flush_queues: Owner nil is the final flush, which drops the
  control blocks and the pending read too. }
procedure MeiFlushQueues(Client: PMeiHostClient; Owner: Pointer);

{ mei_cl_read_cb: the first completed read of Owner (nil any). }
function MeiCompletedRead(Client: PMeiHostClient; Owner: Pointer): PMeiRequest;
{ mei_cl_del_rd_completed. }
procedure MeiDeleteCompletedRead(Request: PMeiRequest);
{ The number of blocks on List (for the tests and the properties). }
function MeiListCount(constref List: TMeiRequestList): Integer;

implementation

uses
  Runtime.Memory;

procedure MeiInitializeList(out List: TMeiRequestList);
begin
  List.First := nil;
  List.Last := nil;
end;

function MeiListIsEmpty(constref List: TMeiRequestList): Boolean;
begin
  Result := List.First = nil;
end;

procedure MeiTakeOffList(Request: PMeiRequest);
var
  List: PMeiRequestList;
begin
  List := Request^.List;
  if List = nil then
    Exit;
  if Request^.Previous <> nil then
    Request^.Previous^.Next := Request^.Next
  else
    List^.First := Request^.Next;
  if Request^.Next <> nil then
    Request^.Next^.Previous := Request^.Previous
  else
    List^.Last := Request^.Previous;
  Request^.Next := nil;
  Request^.Previous := nil;
  Request^.List := nil;
end;

procedure MeiMoveToList(Request: PMeiRequest; var List: TMeiRequestList);
begin
  MeiTakeOffList(Request);
  Request^.Previous := List.Last;
  Request^.Next := nil;
  if List.Last <> nil then
    List.Last^.Next := Request
  else
    List.First := Request;
  List.Last := Request;
  Request^.List := @List;
end;

function MeiListCount(constref List: TMeiRequestList): Integer;
var
  Request: PMeiRequest;
begin
  Result := 0;
  Request := List.First;
  while Request <> nil do
  begin
    Inc(Result);
    Request := Request^.Next;
  end;
end;

function MeiAllocateRequest(Client: PMeiHostClient; Length: LongWord; Operation: TMeiOperation;
  Owner: Pointer): PMeiRequest;
var
  Device: PMeiDevice;
  Bytes: LongWord;
begin
  Device := Client^.Device;
  { One block: the record, then the data rounded up to a slot (the
    hardware reads and writes whole slots). }
  Bytes := SizeOf(TMeiRequest);
  if Length <> 0 then
    Inc(Bytes, MeiDataToSlots(Length) * MeiSlotBytes);
  Result := PMeiRequest(Device^.Allocate(Device, Bytes));
  if Result = nil then
    Exit;
  ZeroMemory(Result, SizeOf(TMeiRequest));
  Result^.Client := Client;
  Result^.Operation := Operation;
  Result^.Owner := Owner;
  if Length <> 0 then
  begin
    Result^.Data := PByte(Result) + SizeOf(TMeiRequest);
    Result^.Size := Length;
  end;
end;

procedure MeiFreeRequest(Request: PMeiRequest);
var
  Device: PMeiDevice;
begin
  if Request = nil then
    Exit;
  MeiTakeOffList(Request);
  Device := Request^.Client^.Device;
  Device^.Release(Device, Request);
end;

function MeiEnqueueControl(Client: PMeiHostClient; Length: LongWord; Operation: TMeiOperation;
  Owner: Pointer): PMeiRequest;
var
  Mtu: LongWord;
begin
  if Length <> 0 then
  begin
    Mtu := 0;
    if Client^.MeClient <> nil then
      Mtu := Client^.MeClient^.Properties.MaximumMessageLength;
    if Mtu > Length then
      Length := Mtu;
  end;
  Result := MeiAllocateRequest(Client, Length, Operation, Owner);
  if Result <> nil then
    MeiMoveToList(Result, Client^.Device^.ControlWriteList);
end;

procedure MeiQueueTransmit(Request: PMeiRequest; var List: TMeiRequestList);
begin
  MeiMoveToList(Request, List);
  Inc(Request^.Client^.TransmitQueued);
end;

procedure MeiDequeueTransmit(Request: PMeiRequest);
begin
  if Request^.Client^.TransmitQueued > 0 then
    Dec(Request^.Client^.TransmitQueued);
  MeiFreeRequest(Request);
end;

procedure MeiFlushClientList(var List: TMeiRequestList; Client: PMeiHostClient);
var
  Request, Next: PMeiRequest;
begin
  Request := List.First;
  while Request <> nil do
  begin
    Next := Request^.Next;
    if Request^.Client = Client then
    begin
      MeiTakeOffList(Request);
      if Request^.Operation in [MeiOperationRead, MeiOperationDisconnectAnswer] then
        MeiFreeRequest(Request);
    end;
    Request := Next;
  end;
end;

procedure MeiFreeClientTransmits(var List: TMeiRequestList; Client: PMeiHostClient; Owner: Pointer);
var
  Request, Next: PMeiRequest;
begin
  Request := List.First;
  while Request <> nil do
  begin
    Next := Request^.Next;
    if (Request^.Client = Client) and ((Owner = nil) or (Owner = Request^.Owner)) then
      MeiDequeueTransmit(Request);
    Request := Next;
  end;
end;

procedure MeiFlushQueues(Client: PMeiHostClient; Owner: Pointer);
var
  Device: PMeiDevice;
  Request, Next: PMeiRequest;
begin
  Device := Client^.Device;
  MeiFreeClientTransmits(Device^.WriteList, Client, Owner);
  MeiFreeClientTransmits(Device^.WriteWaitingList, Client, Owner);
  if Owner = nil then
  begin
    MeiFlushClientList(Device^.ControlWriteList, Client);
    MeiFlushClientList(Device^.ControlReadList, Client);
    { mei_cl_free_pending: the first pending read. }
    MeiFreeRequest(Client^.ReadPending.First);
  end;
  { mei_io_rd_list_free_fp. }
  Request := Client^.ReadCompleted.First;
  while Request <> nil do
  begin
    Next := Request^.Next;
    if (Owner = nil) or (Owner = Request^.Owner) then
      MeiFreeRequest(Request);
    Request := Next;
  end;
end;

function MeiCompletedRead(Client: PMeiHostClient; Owner: Pointer): PMeiRequest;
begin
  Result := Client^.ReadCompleted.First;
  while Result <> nil do
  begin
    if (Owner = nil) or (Owner = Result^.Owner) then
      Exit;
    Result := Result^.Next;
  end;
end;

procedure MeiDeleteCompletedRead(Request: PMeiRequest);
begin
  MeiFreeRequest(Request);
end;

end.
