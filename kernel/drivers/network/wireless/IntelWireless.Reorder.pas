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

  Translated in part from Linux's iwlwifi driver
  (drivers/net/wireless/intel/iwlwifi), dual licensed GPL-2.0 OR
  BSD-3-Clause, used here under its BSD licence:

  Copyright (C) 2005-2014, 2018-2025 Intel Corporation
  Copyright (C) 2013-2015 Intel Mobile Communications GmbH
  Copyright (C) 2016-2017 Intel Deutschland GmbH
  All rights reserved.

  Redistribution and use in source and binary forms, with or without
  modification, are permitted provided that the following conditions
  are met:

   * Redistributions of source code must retain the above copyright
     notice, this list of conditions and the following disclaimer.
   * Redistributions in binary form must reproduce the above copyright
     notice, this list of conditions and the following disclaimer in
     the documentation and/or other materials provided with the
     distribution.
   * Neither the name Intel Corporation nor the names of its
     contributors may be used to endorse or promote products derived
     from this software without specific prior written permission.

  THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
  "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
  LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
  A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
  OWNER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
  SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
  LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
  DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
  THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
  (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
  OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
}

{
  The receive reorder buffer of a block-ack session (iwlwifi's
  mvm/rxmq.c: iwl_mvm_reorder, iwl_mvm_release_frames,
  iwl_mvm_init_reorder_buffer). With a BA session the access point sends
  aggregates whose MPDUs may arrive out of order or be retried later;
  the firmware tags each received MPDU with the session (BAID), its
  sequence number (SN) and the next sequence number the firmware
  expects the window to start at (NSSN), and sends FRAME_RELEASE when
  its own reorder timer gives up on a hole. The host keeps the frames
  that arrive ahead of a hole and hands them on, in order, once the
  window moves past them.

  Pure: frames are copied into the session's pool (the caller's memory),
  and handed on through a callback; the host test drives it.
}
unit IntelWireless.Reorder;

{$mode objfpc}

interface

uses
  Wireless.Definitions,
  Wireless.Adapters;

const
  MaximumReorderWindow = 64;
  ReorderPoolFrames = 96;
  NoReorderFrame = $FFFF;

type
  TReorderFrame = record
    Length: Integer;
    Info: TWirelessReceiveInfo;
    Next: Word;
    Bytes: array[0..MaximumWirelessFrameBytes - 1] of Byte;
  end;
  PReorderFrame = ^TReorderFrame;
  TReorderPool = array[0..ReorderPoolFrames - 1] of TReorderFrame;
  PReorderPool = ^TReorderPool;

  { Called for each frame handed on (in order). }
  TReorderDeliver = procedure(Context: Pointer; Frame: PByte; Length: Integer; const Info: TWirelessReceiveInfo);

  TReorderSession = record
    Active: Boolean;
    { The first frame decided the window's start (until then frames the
      firmware calls old are passed on, as iwlwifi does). }
    Valid: Boolean;
    Tid: Byte;
    WindowSize: Word;
    HeadSn: Word;
    StoredCount: Integer;
    { Per slot (SN modulo the window) the first and last pooled frame. }
    First: array[0..MaximumReorderWindow - 1] of Word;
    Last: array[0..MaximumReorderWindow - 1] of Word;
    FreeFrame: Word;
    Pool: PReorderPool;
    Dropped: LongWord;
  end;
  PReorderSession = ^TReorderSession;

  { ReorderOverflowed: the pool was full; what it held was handed on
    and the caller hands this one on after it (as ReorderPassOn). }
  TReorderVerdict = (ReorderPassOn, ReorderStored, ReorderDropped, ReorderOverflowed);

{ 12-bit sequence number arithmetic (IEEE 802.11 SN space). }
function SequenceLess(First, Second: Word): Boolean;
function SequenceAdd(Value, Count: Word): Word;

procedure StartReorderSession(var Session: TReorderSession; Pool: PReorderPool; Tid: Byte; WindowSize: Word;
  Ssn: Word);
{ One MPDU of the session: Sn and Nssn from the firmware's reorder data,
  OldSn its "BA old SN" bit, Duplicate the firmware's duplicate status,
  Amsdu and LastSubframe from the descriptor. ReorderPassOn: the caller
  hands it on itself (now, in order); ReorderStored: kept (and maybe
  frames before it handed on through Deliver); ReorderDropped;
  ReorderOverflowed. }
function ReorderFrame(var Session: TReorderSession; Sn, Nssn: Word; OldSn, Duplicate, Amsdu, LastSubframe: Boolean;
  Frame: PByte; Length: Integer; const Info: TWirelessReceiveInfo; Deliver: TReorderDeliver;
  Context: Pointer): TReorderVerdict;
{ Hands on everything before Nssn (FRAME_RELEASE, BAR_FRAME_RELEASE). }
procedure ReleaseReorderFrames(var Session: TReorderSession; Nssn: Word; Deliver: TReorderDeliver;
  Context: Pointer);
{ Hands on everything held (the session ends). }
procedure FlushReorderSession(var Session: TReorderSession; Deliver: TReorderDeliver; Context: Pointer);

implementation

uses
  IntelWireless.Bytes;

const
  SequenceModulo = 4096;

function SequenceLess(First, Second: Word): Boolean;
begin
  { ieee80211_sn_less: (sn1 - sn2) & mask > half the space. }
  Result := ((First - Second) and (SequenceModulo - 1)) > (SequenceModulo shr 1);
end;

function SequenceAdd(Value, Count: Word): Word;
begin
  Result := (Value + Count) and (SequenceModulo - 1);
end;

procedure StartReorderSession(var Session: TReorderSession; Pool: PReorderPool; Tid: Byte; WindowSize: Word;
  Ssn: Word);
var
  Index: Integer;
begin
  FillChar(Session, SizeOf(Session), 0);
  if (WindowSize = 0) or (WindowSize > MaximumReorderWindow) then
    WindowSize := MaximumReorderWindow;
  Session.Active := True;
  Session.Tid := Tid;
  Session.WindowSize := WindowSize;
  Session.HeadSn := Ssn and (SequenceModulo - 1);
  Session.Pool := Pool;
  for Index := 0 to MaximumReorderWindow - 1 do
  begin
    Session.First[Index] := NoReorderFrame;
    Session.Last[Index] := NoReorderFrame;
  end;
  for Index := 0 to ReorderPoolFrames - 1 do
    if Index < ReorderPoolFrames - 1 then
      Pool^[Index].Next := Index + 1
    else
      Pool^[Index].Next := NoReorderFrame;
  Session.FreeFrame := 0;
end;

procedure ReleaseSlot(var Session: TReorderSession; Slot: Integer; Deliver: TReorderDeliver; Context: Pointer);
var
  Frame, Next: Word;
begin
  Frame := Session.First[Slot];
  while Frame <> NoReorderFrame do
  begin
    Next := Session.Pool^[Frame].Next;
    if Assigned(Deliver) then
      Deliver(Context, @Session.Pool^[Frame].Bytes[0], Session.Pool^[Frame].Length, Session.Pool^[Frame].Info);
    Session.Pool^[Frame].Next := Session.FreeFrame;
    Session.FreeFrame := Frame;
    Dec(Session.StoredCount);
    Frame := Next;
  end;
  Session.First[Slot] := NoReorderFrame;
  Session.Last[Slot] := NoReorderFrame;
end;

procedure ReleaseReorderFrames(var Session: TReorderSession; Nssn: Word; Deliver: TReorderDeliver;
  Context: Pointer);
var
  Sn: Word;
begin
  if not Session.Active then
    Exit;
  Nssn := Nssn and (SequenceModulo - 1);
  Sn := Session.HeadSn;
  while SequenceLess(Sn, Nssn) do
  begin
    ReleaseSlot(Session, Sn mod Session.WindowSize, Deliver, Context);
    Sn := SequenceAdd(Sn, 1);
  end;
  { iwl_mvm_release_frames sets the head to the NSSN even when it is
    behind (the frame release of a timer). }
  Session.HeadSn := Nssn;
end;

procedure FlushReorderSession(var Session: TReorderSession; Deliver: TReorderDeliver; Context: Pointer);
begin
  if not Session.Active then
    Exit;
  ReleaseReorderFrames(Session, SequenceAdd(Session.HeadSn, Session.WindowSize), Deliver, Context);
  Session.Active := False;
end;

function Store(var Session: TReorderSession; Sn: Word; Frame: PByte; Length: Integer;
  const Info: TWirelessReceiveInfo): Boolean;
var
  Slot: Integer;
  Taken: Word;
begin
  Result := False;
  if (Session.FreeFrame = NoReorderFrame) or (Length <= 0) or (Length > MaximumWirelessFrameBytes) then
    Exit;
  Taken := Session.FreeFrame;
  Session.FreeFrame := Session.Pool^[Taken].Next;
  Session.Pool^[Taken].Next := NoReorderFrame;
  Session.Pool^[Taken].Length := Length;
  Session.Pool^[Taken].Info := Info;
  Move(Frame^, Session.Pool^[Taken].Bytes[0], Length);
  Slot := Sn mod Session.WindowSize;
  if Session.Last[Slot] = NoReorderFrame then
    Session.First[Slot] := Taken
  else
    Session.Pool^[Session.Last[Slot]].Next := Taken;
  Session.Last[Slot] := Taken;
  Inc(Session.StoredCount);
  Result := True;
end;

function ReorderFrame(var Session: TReorderSession; Sn, Nssn: Word; OldSn, Duplicate, Amsdu, LastSubframe: Boolean;
  Frame: PByte; Length: Integer; const Info: TWirelessReceiveInfo; Deliver: TReorderDeliver;
  Context: Pointer): TReorderVerdict;
var
  EndsMpdu: Boolean;
begin
  Result := ReorderPassOn;
  if not Session.Active then
    Exit;
  Sn := Sn and (SequenceModulo - 1);
  Nssn := Nssn and (SequenceModulo - 1);
  if not Session.Valid then
  begin
    if OldSn then
      Exit;
    Session.Valid := True;
  end;
  if Duplicate or OldSn then
  begin
    Inc(Session.Dropped);
    Exit(ReorderDropped);
  end;
  EndsMpdu := not Amsdu or LastSubframe;
  { Nothing held and the frame is before the firmware's NSSN: on at
    once. }
  if (Session.StoredCount = 0) and SequenceLess(Sn, Nssn) then
  begin
    if EndsMpdu then
      Session.HeadSn := Nssn;
    Exit;
  end;
  { Nothing held and exactly the head (the NSSN may lag after a timer
    release). }
  if (Session.StoredCount = 0) and (Sn = Session.HeadSn) then
  begin
    if EndsMpdu then
      Session.HeadSn := SequenceAdd(Session.HeadSn, 1);
    Exit;
  end;
  if not Store(Session, Sn, Frame, Length, Info) then
  begin
    { The pool is full: hand on what is held, then this one. }
    FlushReorderSession(Session, Deliver, Context);
    Session.Active := True;
    Session.HeadSn := SequenceAdd(Sn, 1);
    Exit(ReorderOverflowed);
  end;
  Result := ReorderStored;
  if EndsMpdu then
    ReleaseReorderFrames(Session, Nssn, Deliver, Context)
  else if Session.StoredCount = 1 then
    Session.HeadSn := Nssn;
end;

end.
