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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  A queue of packets between threads: the demuxing thread puts each
  track's packets in its own queue, the decoding thread takes them.

  Besides packets an item can be a flush (a seek happened: the decoder
  forgets what it had, and what follows is from the new place) or the
  end of the stream. Put waits while the queue holds MaximumBytes or
  MaximumCount items, so the demuxer reads only so far ahead; Take
  waits (up to a time) for an item. Abort wakes both sides for good:
  they return False from then on (the threads are stopping).
}
unit Media.PacketQueues;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  SysUtils,
  Media.Packets;

type
  TQueuedItemKind = (QueuedPacket, QueuedFlush, QueuedEnd);

  TQueuedItem = record
    Kind: TQueuedItemKind;
    Packet: TMediaPacket;
  end;

  TMediaPacketQueue = class
  private
    FLock: TRTLCriticalSection;
    FItemAdded: PRTLEvent;
    FItemTaken: PRTLEvent;
    FItems: array of TQueuedItem;
    FFirst: LongInt;
    FCount: LongInt;
    FBytes: Int64;
    FMaximumBytes: Int64;
    FMaximumCount: LongInt;
    FAborted: Boolean;
    procedure Append(const Item: TQueuedItem);
  public
    constructor Create(MaximumBytes: Int64; MaximumCount: LongInt);
    destructor Destroy; override;
    { Adds Packet, waiting while the queue is full (unless not Wait);
      False once aborted. }
    function Put(const Packet: TMediaPacket; Wait: Boolean = True): Boolean;
    { Adds a flush or an end marker (never waits). }
    procedure PutMarker(Kind: TQueuedItemKind);
    { The oldest item, waiting up to Milliseconds; False if there was
      none in time or the queue was aborted. }
    function Take(out Item: TQueuedItem; Milliseconds: LongInt): Boolean;
    { Drops everything queued (a seek, before its flush marker). }
    procedure Clear;
    procedure Abort;
    function Count: LongInt;
    function Bytes: Int64;
    { Whether Put would wait. }
    function Full: Boolean;
    property Aborted: Boolean read FAborted;
  end;

implementation

constructor TMediaPacketQueue.Create(MaximumBytes: Int64; MaximumCount: LongInt);
begin
  inherited Create;
  InitCriticalSection(FLock);
  FItemAdded := RTLEventCreate;
  FItemTaken := RTLEventCreate;
  FMaximumBytes := MaximumBytes;
  FMaximumCount := MaximumCount;
  SetLength(FItems, 64);
end;

destructor TMediaPacketQueue.Destroy;
begin
  RTLEventDestroy(FItemAdded);
  RTLEventDestroy(FItemTaken);
  DoneCriticalSection(FLock);
  inherited Destroy;
end;

procedure TMediaPacketQueue.Append(const Item: TQueuedItem);
var
  Grown: array of TQueuedItem;
  Index: LongInt;
begin
  if FCount = Length(FItems) then
  begin
    Grown := nil;
    SetLength(Grown, Length(FItems) * 2);
    for Index := 0 to FCount - 1 do
      Grown[Index] := FItems[(FFirst + Index) mod Length(FItems)];
    FItems := Grown;
    FFirst := 0;
  end;
  FItems[(FFirst + FCount) mod Length(FItems)] := Item;
  Inc(FCount);
  if Item.Kind = QueuedPacket then
    Inc(FBytes, Length(Item.Packet.Data));
end;

function TMediaPacketQueue.Full: Boolean;
begin
  EnterCriticalSection(FLock);
  Result := (FCount >= FMaximumCount) or (FBytes >= FMaximumBytes);
  LeaveCriticalSection(FLock);
end;

function TMediaPacketQueue.Put(const Packet: TMediaPacket; Wait: Boolean): Boolean;
var
  Item: TQueuedItem;
begin
  Item.Kind := QueuedPacket;
  Item.Packet := Packet;
  EnterCriticalSection(FLock);
  while Wait and not FAborted and ((FCount >= FMaximumCount) or (FBytes >= FMaximumBytes)) do
  begin
    LeaveCriticalSection(FLock);
    RTLEventWaitFor(FItemTaken, 50);
    EnterCriticalSection(FLock);
  end;
  Result := not FAborted;
  if Result then
    Append(Item);
  LeaveCriticalSection(FLock);
  RTLEventSetEvent(FItemAdded);
end;

procedure TMediaPacketQueue.PutMarker(Kind: TQueuedItemKind);
var
  Item: TQueuedItem;
begin
  Item := Default(TQueuedItem);
  Item.Kind := Kind;
  EnterCriticalSection(FLock);
  if not FAborted then
    Append(Item);
  LeaveCriticalSection(FLock);
  RTLEventSetEvent(FItemAdded);
end;

function TMediaPacketQueue.Take(out Item: TQueuedItem; Milliseconds: LongInt): Boolean;
var
  Waited: LongInt;
begin
  Item := Default(TQueuedItem);
  Waited := 0;
  EnterCriticalSection(FLock);
  while not FAborted and (FCount = 0) and (Waited < Milliseconds) do
  begin
    LeaveCriticalSection(FLock);
    RTLEventWaitFor(FItemAdded, 10);
    Inc(Waited, 10);
    EnterCriticalSection(FLock);
  end;
  Result := not FAborted and (FCount > 0);
  if Result then
  begin
    Item := FItems[FFirst];
    FItems[FFirst] := Default(TQueuedItem);
    FFirst := (FFirst + 1) mod Length(FItems);
    Dec(FCount);
    if Item.Kind = QueuedPacket then
      Dec(FBytes, Length(Item.Packet.Data));
  end;
  LeaveCriticalSection(FLock);
  if Result then
    RTLEventSetEvent(FItemTaken);
end;

procedure TMediaPacketQueue.Clear;
var
  Index: LongInt;
begin
  EnterCriticalSection(FLock);
  for Index := 0 to High(FItems) do
    FItems[Index] := Default(TQueuedItem);
  FFirst := 0;
  FCount := 0;
  FBytes := 0;
  LeaveCriticalSection(FLock);
  RTLEventSetEvent(FItemTaken);
end;

procedure TMediaPacketQueue.Abort;
begin
  EnterCriticalSection(FLock);
  FAborted := True;
  LeaveCriticalSection(FLock);
  RTLEventSetEvent(FItemAdded);
  RTLEventSetEvent(FItemTaken);
end;

function TMediaPacketQueue.Count: LongInt;
begin
  EnterCriticalSection(FLock);
  Result := FCount;
  LeaveCriticalSection(FLock);
end;

function TMediaPacketQueue.Bytes: Int64;
begin
  EnterCriticalSection(FLock);
  Result := FBytes;
  LeaveCriticalSection(FLock);
end;

end.
