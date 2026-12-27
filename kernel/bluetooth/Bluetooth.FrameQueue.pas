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
  A queue of whole frames (SDUs, RFCOMM frames, HID output reports) for
  a channel device's reader, as a socket's receive queue: a fixed
  number of slots of a fixed size in storage the owner gives (Slots *
  (2 + SlotBytes) bytes). A frame that does not fit a slot, or that
  comes while every slot is full, is dropped and counted, as
  sock_queue_rcv_skb drops past the receive buffer.

  Pure.
}
unit Bluetooth.FrameQueue;

{$mode objfpc}
{$pointermath on}

interface

type
  PFrameQueue = ^TFrameQueue;
  TFrameQueue = record
    Storage: PByte;
    Slots: LongWord;
    SlotBytes: LongWord;
    First: LongWord;
    Count: LongWord;
    Dropped: QWord;
  end;

{ The bytes Storage needs for Slots frames of SlotBytes. }
function FrameQueueBytes(Slots, SlotBytes: LongWord): LongWord;
procedure StartFrameQueue(var Queue: TFrameQueue; Storage: PByte; Slots, SlotBytes: LongWord);
function PutFrame(var Queue: TFrameQueue; Data: PByte; Length: LongWord): Boolean;
{ The oldest frame's length (-1: none). }
function PeekFrameLength(const Queue: TFrameQueue): LongInt;
{ Moves the oldest frame into Buffer (Capacity at least its length);
  its length, or -1 when there is none or it does not fit (it stays). }
function TakeFrame(var Queue: TFrameQueue; Buffer: PByte; Capacity: LongWord): LongInt;
procedure ClearFrames(var Queue: TFrameQueue);

implementation

function FrameQueueBytes(Slots, SlotBytes: LongWord): LongWord;
begin
  Result := Slots * (SlotBytes + 2);
end;

procedure StartFrameQueue(var Queue: TFrameQueue; Storage: PByte; Slots, SlotBytes: LongWord);
begin
  Queue.Storage := Storage;
  Queue.Slots := Slots;
  Queue.SlotBytes := SlotBytes;
  Queue.First := 0;
  Queue.Count := 0;
  Queue.Dropped := 0;
  if Storage = nil then
    Queue.Slots := 0;
end;

function SlotAt(const Queue: TFrameQueue; Index: LongWord): PByte;
begin
  Result := Queue.Storage + QWord(Index mod Queue.Slots) * (Queue.SlotBytes + 2);
end;

function PutFrame(var Queue: TFrameQueue; Data: PByte; Length: LongWord): Boolean;
var
  Slot: PByte;
begin
  Result := (Queue.Slots > 0) and (Queue.Count < Queue.Slots) and (Length <= Queue.SlotBytes);
  if not Result then
  begin
    Inc(Queue.Dropped);
    Exit;
  end;
  Slot := SlotAt(Queue, Queue.First + Queue.Count);
  Slot[0] := Byte(Length);
  Slot[1] := Byte(Length shr 8);
  if Length > 0 then
    Move(Data^, Slot[2], Length);
  Inc(Queue.Count);
end;

function PeekFrameLength(const Queue: TFrameQueue): LongInt;
var
  Slot: PByte;
begin
  if Queue.Count = 0 then
    Exit(-1);
  Slot := SlotAt(Queue, Queue.First);
  Result := Slot[0] or (LongInt(Slot[1]) shl 8);
end;

function TakeFrame(var Queue: TFrameQueue; Buffer: PByte; Capacity: LongWord): LongInt;
var
  Slot: PByte;
begin
  Result := PeekFrameLength(Queue);
  if (Result < 0) or (LongWord(Result) > Capacity) then
    Exit(-1);
  Slot := SlotAt(Queue, Queue.First);
  if Result > 0 then
    Move(Slot[2], Buffer^, Result);
  Queue.First := (Queue.First + 1) mod Queue.Slots;
  Dec(Queue.Count);
end;

procedure ClearFrames(var Queue: TFrameQueue);
begin
  Queue.First := 0;
  Queue.Count := 0;
end;

end.
