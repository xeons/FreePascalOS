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

  The decoding of Gen12's context status buffer and the tracking of the
  two execlist ports follow Linux's
  drivers/gpu/drm/i915/gt/intel_execlists_submission.c (__gen12_csb_parse,
  gen12_csb_parse, process_csb's promote and complete branches):

  Copyright 2014 Intel Corporation

  Permission is hereby granted, free of charge, to any person obtaining a
  copy of this software and associated documentation files (the "Software"),
  to deal in the Software without restriction, including without limitation
  the rights to use, copy, modify, merge, publish, distribute, sublicense,
  and/or sell copies of the Software, and to permit persons to whom the
  Software is furnished to do so, subject to the following conditions:

  The above copyright notice and this permission notice (including the next
  paragraph) shall be included in all copies or substantial portions of the
  Software.

  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL
  THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
  LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
  FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS
  IN THE SOFTWARE.
}

{
  The execlist ports as the context status buffer reports them
  (docs/architecture/intel-graphics.md, "Submission"). A submission writes up to two context
  descriptors (ELSP[0], ELSP[1]); until the engine takes them they are
  pending. Each CSB event either promotes the pending pair (the engine
  switched to the new queue: whatever ran before was preempted, or it
  was a lite restore of the same context) or completes the active port
  (the engine finished ELSP[0] and went on to ELSP[1], or to idle).

  Gen12's entry: low dword bits 25:15 the software id switched to (7FFh:
  idle), bit 0 "switched to new queue"; high dword bits 25:15 the id
  switched away from, bits 3:0 the switch detail. Promotion is "away is
  idle, or new queue".

  Gen8's entry (Gen9 too): low dword the status (bit 0 idle to active,
  1 preempted, 2 element switch, 3 active to idle, 4 complete, 15 lite
  restore), high dword the context id (the descriptor's upper dword, the
  software id at bits 15:5). Promotion is "idle to active or preempted"
  (gen8_csb_parse). Pure: tested on the host.
}
unit Drivers.IntelContextStatus;

{$mode objfpc}

interface

const
  ExeclistPortCount = 2;
  Gen12IdleContextId = $7FF;
  { A CSB entry the driver has consumed (written back so a stale entry is
    spotted: tgl:HSDES#22011248461). }
  ConsumedCsbEntry = QWord($FFFFFFFFFFFFFFFF);

type
  TCsbEvent = (CsbPromoted, CsbCompleted, CsbUnexpected);

  { Ports hold software context ids (the descriptor's, 1..2046). }
  TExeclistPorts = record
    Inflight: array[0..ExeclistPortCount - 1] of LongWord;
    InflightCount: LongInt;
    { The first inflight port the engine has not finished. }
    ActiveIndex: LongInt;
    Pending: array[0..ExeclistPortCount - 1] of LongWord;
    PendingCount: LongInt;
    PendingValid: Boolean;
    { The id the last promotion named as switched to (for the log). }
    LastPromotedId: LongWord;
    Promotions: QWord;
    Completions: QWord;
    Unexpected: QWord;
  end;

{ The context id switched to / away from in an entry (7FFh: idle). }
function CsbToContextId(Entry: QWord): LongWord;
function CsbAwayContextId(Entry: QWord): LongWord;
{ Whether an entry promotes the pending ports (gen12_csb_parse). }
function CsbIsPromotion(Entry: QWord): Boolean;
{ Gen8's: the context id and gen8_csb_parse. }
function Gen8CsbContextId(Entry: QWord): LongWord;
function Gen8CsbIsPromotion(Entry: QWord): Boolean;

procedure ResetExeclistPorts(out Ports: TExeclistPorts);
{ A submission of Count (1 or 2) contexts written to the ELSP. }
procedure NoteExeclistSubmission(var Ports: TExeclistPorts; const Ids: array of LongWord; Count: LongInt);
{ Applies one CSB entry; CsbUnexpected if it does not fit (a promotion
  with nothing pending, a completion with nothing active): the driver's
  view of the engine is lost then and the engine must be reset. }
function ApplyCsbEntry(var Ports: TExeclistPorts; Entry: QWord; Gen8Format: Boolean = False): TCsbEvent;
{ The context the engine runs (0: none, it is idle or between). }
function ActiveExeclistContext(const Ports: TExeclistPorts): LongWord;
{ Whether Id is in an inflight port the engine has not finished. }
function ExeclistContextInflight(const Ports: TExeclistPorts; Id: LongWord): Boolean;
{ Neither pending nor active: the engine is idle (as far as the CSB
  says). }
function ExeclistPortsIdle(const Ports: TExeclistPorts): Boolean;

implementation

const
  ContextIdShift = 15;
  ContextIdMask = $7FF;
  SwitchedToNewQueue = $1;
  { GEN8_CTX_STATUS_IDLE_ACTIVE, GEN8_CTX_STATUS_PREEMPTED; the software
    id's place in the upper dword (GEN11_SW_CTX_ID_SHIFT - 32). }
  Gen8StatusIdleToActive = $1;
  Gen8StatusPreempted = $2;
  Gen8ContextIdShift = 5;

function CsbToContextId(Entry: QWord): LongWord;
begin
  Result := (LongWord(Entry) shr ContextIdShift) and ContextIdMask;
end;

function CsbAwayContextId(Entry: QWord): LongWord;
begin
  Result := (LongWord(Entry shr 32) shr ContextIdShift) and ContextIdMask;
end;

function CsbIsPromotion(Entry: QWord): Boolean;
begin
  Result := (CsbAwayContextId(Entry) = Gen12IdleContextId) or ((LongWord(Entry) and SwitchedToNewQueue) <> 0);
end;

function Gen8CsbContextId(Entry: QWord): LongWord;
begin
  Result := (LongWord(Entry shr 32) shr Gen8ContextIdShift) and ContextIdMask;
end;

function Gen8CsbIsPromotion(Entry: QWord): Boolean;
begin
  Result := (LongWord(Entry) and (Gen8StatusIdleToActive or Gen8StatusPreempted)) <> 0;
end;

procedure ResetExeclistPorts(out Ports: TExeclistPorts);
var
  Index: LongInt;
begin
  for Index := 0 to ExeclistPortCount - 1 do
  begin
    Ports.Inflight[Index] := 0;
    Ports.Pending[Index] := 0;
  end;
  Ports.InflightCount := 0;
  Ports.ActiveIndex := 0;
  Ports.PendingCount := 0;
  Ports.PendingValid := False;
  Ports.LastPromotedId := 0;
  Ports.Promotions := 0;
  Ports.Completions := 0;
  Ports.Unexpected := 0;
end;

procedure NoteExeclistSubmission(var Ports: TExeclistPorts; const Ids: array of LongWord; Count: LongInt);
var
  Index: LongInt;
begin
  if Count > ExeclistPortCount then
    Count := ExeclistPortCount;
  for Index := 0 to ExeclistPortCount - 1 do
    if Index < Count then
      Ports.Pending[Index] := Ids[Index]
    else
      Ports.Pending[Index] := 0;
  Ports.PendingCount := Count;
  Ports.PendingValid := True;
end;

function ApplyCsbEntry(var Ports: TExeclistPorts; Entry: QWord; Gen8Format: Boolean = False): TCsbEvent;
var
  Index: LongInt;
  Promotion: Boolean;
begin
  if Gen8Format then
    Promotion := Gen8CsbIsPromotion(Entry)
  else
    Promotion := CsbIsPromotion(Entry);
  if Promotion then
  begin
    if not Ports.PendingValid then
    begin
      Inc(Ports.Unexpected);
      Exit(CsbUnexpected);
    end;
    for Index := 0 to ExeclistPortCount - 1 do
      Ports.Inflight[Index] := Ports.Pending[Index];
    Ports.InflightCount := Ports.PendingCount;
    Ports.ActiveIndex := 0;
    Ports.PendingValid := False;
    Ports.PendingCount := 0;
    if Gen8Format then
      Ports.LastPromotedId := Gen8CsbContextId(Entry)
    else
      Ports.LastPromotedId := CsbToContextId(Entry);
    Inc(Ports.Promotions);
    Exit(CsbPromoted);
  end;
  if Ports.ActiveIndex >= Ports.InflightCount then
  begin
    Inc(Ports.Unexpected);
    Exit(CsbUnexpected);
  end;
  Inc(Ports.ActiveIndex);
  Inc(Ports.Completions);
  Result := CsbCompleted;
end;

function ActiveExeclistContext(const Ports: TExeclistPorts): LongWord;
begin
  if Ports.ActiveIndex < Ports.InflightCount then
    Result := Ports.Inflight[Ports.ActiveIndex]
  else
    Result := 0;
end;

function ExeclistContextInflight(const Ports: TExeclistPorts; Id: LongWord): Boolean;
var
  Index: LongInt;
begin
  for Index := Ports.ActiveIndex to Ports.InflightCount - 1 do
    if Ports.Inflight[Index] = Id then
      Exit(True);
  Result := False;
end;

function ExeclistPortsIdle(const Ports: TExeclistPorts): Boolean;
begin
  Result := not Ports.PendingValid and (Ports.ActiveIndex >= Ports.InflightCount);
end;

end.
