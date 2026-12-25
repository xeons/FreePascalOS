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

  Translated in part from Linux's mt76 driver
  (drivers/net/wireless/mediatek/mt76), licensed BSD-3-Clause-Clear:

  The Clear BSD License

  Copyright (c) 2020-2025 MediaTek Inc.
  All rights reserved.

  Redistribution and use in source and binary forms, with or without
  modification, are permitted (subject to the limitations in the
  disclaimer below) provided that the following conditions are met:

   * Redistributions of source code must retain the above copyright
     notice, this list of conditions and the following disclaimer.

   * Redistributions in binary form must reproduce the above copyright
     notice, this list of conditions and the following disclaimer in the
     documentation and/or other materials provided with the distribution.

   * Neither the name of MediaTek Inc. nor the names of its contributors
     may be used to endorse or promote products derived from this
     software without specific prior written permission.

  NO EXPRESS OR IMPLIED LICENSES TO ANY PARTY'S PATENT RIGHTS ARE GRANTED
  BY THIS LICENSE. THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND
  CONTRIBUTORS "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING,
  BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND
  FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE
  COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT,
  INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT
  NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF
  USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON
  ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
  (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF
  THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
}

{
  The receive reorder buffer of a block-ack session as mt76 keeps it in
  software (mt76's agg-rx.c: mt76_rx_aggr_reorder, _release_frames,
  _release_head, _check_release, _check_ctl; Copyright (C) 2018 Felix
  Fietkau, BSD-3-Clause-Clear like the rest of mt76): the frames of a
  TID that arrive ahead of a hole are held in a window of the session's
  size and handed on in order once the hole is filled, a block-ack
  request moves the window, or a held frame has waited too long (100 ms,
  40 ms for TIDs 4-7: mt76_aggr_tid_to_timeo).

  Pure: frames are copied into a pool the caller provides and handed on
  through a callback; the caller serializes the calls. The host test
  drives it.
}
unit MediatekWireless.Reorder;

{$mode objfpc}

interface

uses
  Wireless.Definitions,
  Wireless.Adapters;

const
  MaximumMediatekReorderWindow = 64;
  MediatekReorderPoolFrames = 96;
  NoReorderSlot = -1;

type
  TMediatekReorderFrame = record
    InUse: Boolean;
    Sn: Word;
    Length: Integer;
    Time: QWord;
    Info: TWirelessReceiveInfo;
    Bytes: array[0..MaximumWirelessFrameBytes - 1] of Byte;
  end;
  TMediatekReorderPool = array[0..MediatekReorderPoolFrames - 1] of TMediatekReorderFrame;
  PMediatekReorderPool = ^TMediatekReorderPool;

  TMediatekReorderDeliver = procedure(Context: Pointer; Frame: PByte; Length: Integer;
    const Info: TWirelessReceiveInfo);

  TMediatekReorderTid = record
    Active: Boolean;
    Started: Boolean;
    Number: Byte;
    Head: Word;
    Size: Word;
    FrameCount: Integer;
    Slots: array[0..MaximumMediatekReorderWindow - 1] of SmallInt;
    Dropped: LongWord;
  end;

  TMediatekReorderVerdict = (MediatekReorderPassed, MediatekReorderHeld, MediatekReorderDropped);

function SequenceNumberLess(First, Second: Word): Boolean;

{ mt76_rx_aggr_start (Size at most MaximumMediatekReorderWindow). }
procedure StartMediatekReorder(var Tid: TMediatekReorderTid; Number: Byte; Ssn, Size: Word);
{ mt76_rx_aggr_shutdown: the held frames are dropped. }
procedure StopMediatekReorder(var Tid: TMediatekReorderTid; var Pool: TMediatekReorderPool);
{ mt76_rx_aggr_reorder for a frame of the session's TID with sequence
  number Sn (not a no-ack frame): handed on (with the frames it frees
  after it), held, or dropped (old, a duplicate slot, no room). }
function ReorderMediatekFrame(var Tid: TMediatekReorderTid; var Pool: TMediatekReorderPool; Sn: Word;
  Frame: PByte; Length: Integer; const Info: TWirelessReceiveInfo; Now: QWord;
  Deliver: TMediatekReorderDeliver; Context: Pointer): TMediatekReorderVerdict;
{ A block-ack request's starting sequence number (mt76_rx_aggr_check_ctl). }
procedure ReleaseMediatekReorderTo(var Tid: TMediatekReorderTid; var Pool: TMediatekReorderPool; Ssn: Word;
  Deliver: TMediatekReorderDeliver; Context: Pointer);
{ mt76_rx_aggr_check_release: frames held longer than the TID's
  timeout are handed on with what is before them. }
procedure CheckMediatekReorderTimeouts(var Tid: TMediatekReorderTid; var Pool: TMediatekReorderPool; Now: QWord;
  Deliver: TMediatekReorderDeliver; Context: Pointer);
{ The TID's timeout in milliseconds. }
function MediatekReorderTimeout(Number: Byte): QWord;

implementation

uses
  IntelWireless.Bytes;

{ ieee80211_sn_less: ((sn1 - sn2) & IEEE80211_SN_MASK) >
  (IEEE80211_SN_MODULO >> 1); two numbers 2048 apart are not less
  either way. }
function SequenceNumberLess(First, Second: Word): Boolean;
begin
  Result := ((First - Second) and $0FFF) > $0800;
end;

function SequenceNumberAdd(Value, Count: Word): Word;
begin
  Result := (Value + Count) and $0FFF;
end;

function MediatekReorderTimeout(Number: Byte): QWord;
begin
  if Number >= 4 then
    Result := 40
  else
    Result := 100;
end;

procedure StartMediatekReorder(var Tid: TMediatekReorderTid; Number: Byte; Ssn, Size: Word);
var
  Index: Integer;
begin
  if (Size = 0) or (Size > MaximumMediatekReorderWindow) then
    Size := MaximumMediatekReorderWindow;
  Tid.Active := True;
  Tid.Started := False;
  Tid.Number := Number;
  Tid.Head := Ssn and $0FFF;
  Tid.Size := Size;
  Tid.FrameCount := 0;
  Tid.Dropped := 0;
  for Index := 0 to MaximumMediatekReorderWindow - 1 do
    Tid.Slots[Index] := NoReorderSlot;
end;

procedure FreeSlot(var Tid: TMediatekReorderTid; var Pool: TMediatekReorderPool; Index: Integer);
begin
  if Tid.Slots[Index] = NoReorderSlot then
    Exit;
  Pool[Tid.Slots[Index]].InUse := False;
  Tid.Slots[Index] := NoReorderSlot;
  Dec(Tid.FrameCount);
end;

procedure StopMediatekReorder(var Tid: TMediatekReorderTid; var Pool: TMediatekReorderPool);
var
  Index: Integer;
begin
  for Index := 0 to MaximumMediatekReorderWindow - 1 do
    FreeSlot(Tid, Pool, Index);
  Tid.Active := False;
  Tid.FrameCount := 0;
end;

{ mt76_aggr_release: the head moves on; the frame in its slot, if any,
  is handed on. }
procedure ReleaseOne(var Tid: TMediatekReorderTid; var Pool: TMediatekReorderPool; Index: Integer;
  Deliver: TMediatekReorderDeliver; Context: Pointer);
var
  Slot: SmallInt;
begin
  Tid.Head := SequenceNumberAdd(Tid.Head, 1);
  Slot := Tid.Slots[Index];
  if Slot = NoReorderSlot then
    Exit;
  Tid.Slots[Index] := NoReorderSlot;
  Dec(Tid.FrameCount);
  Deliver(Context, @Pool[Slot].Bytes[0], Pool[Slot].Length, Pool[Slot].Info);
  Pool[Slot].InUse := False;
end;

procedure ReleaseFrames(var Tid: TMediatekReorderTid; var Pool: TMediatekReorderPool; Head: Word;
  Deliver: TMediatekReorderDeliver; Context: Pointer);
begin
  while SequenceNumberLess(Tid.Head, Head) do
    ReleaseOne(Tid, Pool, Tid.Head mod Tid.Size, Deliver, Context);
end;

procedure ReleaseHead(var Tid: TMediatekReorderTid; var Pool: TMediatekReorderPool;
  Deliver: TMediatekReorderDeliver; Context: Pointer);
var
  Index: Integer;
begin
  Index := Tid.Head mod Tid.Size;
  while Tid.Slots[Index] <> NoReorderSlot do
  begin
    ReleaseOne(Tid, Pool, Index, Deliver, Context);
    Index := Tid.Head mod Tid.Size;
  end;
end;

function TakePoolFrame(var Pool: TMediatekReorderPool): Integer;
var
  Index: Integer;
begin
  for Index := 0 to MediatekReorderPoolFrames - 1 do
    if not Pool[Index].InUse then
    begin
      Pool[Index].InUse := True;
      Exit(Index);
    end;
  Result := NoReorderSlot;
end;

function ReorderMediatekFrame(var Tid: TMediatekReorderTid; var Pool: TMediatekReorderPool; Sn: Word;
  Frame: PByte; Length: Integer; const Info: TWirelessReceiveInfo; Now: QWord;
  Deliver: TMediatekReorderDeliver; Context: Pointer): TMediatekReorderVerdict;
var
  Head: Word;
  Index, Slot: Integer;
  Less: Boolean;
begin
  Sn := Sn and $0FFF;
  if not Tid.Active then
  begin
    Deliver(Context, Frame, Length, Info);
    Exit(MediatekReorderPassed);
  end;
  Head := Tid.Head;
  Less := SequenceNumberLess(Sn, Head);
  if not Tid.Started then
  begin
    if Less then
    begin
      Deliver(Context, Frame, Length, Info);
      Exit(MediatekReorderPassed);
    end;
    Tid.Started := True;
  end;
  if Less then
  begin
    Inc(Tid.Dropped);
    Exit(MediatekReorderDropped);
  end;
  if Sn = Head then
  begin
    Tid.Head := SequenceNumberAdd(Head, 1);
    Deliver(Context, Frame, Length, Info);
    if Tid.FrameCount > 0 then
      ReleaseHead(Tid, Pool, Deliver, Context);
    Exit(MediatekReorderPassed);
  end;
  { Beyond the window: frames before it are handed on to make room. }
  if not SequenceNumberLess(Sn, SequenceNumberAdd(Head, Tid.Size)) then
  begin
    Head := SequenceNumberAdd(SequenceNumberAdd(Sn, $1000 - Tid.Size), 1);
    ReleaseFrames(Tid, Pool, Head, Deliver, Context);
  end;
  Index := Sn mod Tid.Size;
  if (Tid.Slots[Index] <> NoReorderSlot) or (Length > MaximumWirelessFrameBytes) or (Length <= 0) then
  begin
    Inc(Tid.Dropped);
    Exit(MediatekReorderDropped);
  end;
  Slot := TakePoolFrame(Pool);
  if Slot = NoReorderSlot then
  begin
    Inc(Tid.Dropped);
    Exit(MediatekReorderDropped);
  end;
  Pool[Slot].Sn := Sn;
  Pool[Slot].Length := Length;
  Pool[Slot].Time := Now;
  Pool[Slot].Info := Info;
  Move(Frame^, Pool[Slot].Bytes[0], Length);
  Tid.Slots[Index] := Slot;
  Inc(Tid.FrameCount);
  ReleaseHead(Tid, Pool, Deliver, Context);
  Result := MediatekReorderHeld;
end;

procedure ReleaseMediatekReorderTo(var Tid: TMediatekReorderTid; var Pool: TMediatekReorderPool; Ssn: Word;
  Deliver: TMediatekReorderDeliver; Context: Pointer);
begin
  if not Tid.Active then
    Exit;
  ReleaseFrames(Tid, Pool, Ssn and $0FFF, Deliver, Context);
  ReleaseHead(Tid, Pool, Deliver, Context);
end;

procedure CheckMediatekReorderTimeouts(var Tid: TMediatekReorderTid; var Pool: TMediatekReorderPool; Now: QWord;
  Deliver: TMediatekReorderDeliver; Context: Pointer);
var
  Start, Index, Remaining: Integer;
  Slot: SmallInt;
begin
  if not Tid.Active or (Tid.FrameCount = 0) then
    Exit;
  ReleaseHead(Tid, Pool, Deliver, Context);
  Start := Tid.Head mod Tid.Size;
  Remaining := Tid.FrameCount;
  Index := (Tid.Head + 1) mod Tid.Size;
  while (Index <> Start) and (Remaining > 0) do
  begin
    Slot := Tid.Slots[Index];
    if Slot <> NoReorderSlot then
    begin
      Dec(Remaining);
      { time_after32(jiffies, reorder_time + timeout): strictly after. }
      if Now > Pool[Slot].Time + MediatekReorderTimeout(Tid.Number) then
        ReleaseFrames(Tid, Pool, Pool[Slot].Sn, Deliver, Context);
    end;
    Index := (Index + 1) mod Tid.Size;
  end;
  ReleaseHead(Tid, Pool, Deliver, Context);
end;

end.
