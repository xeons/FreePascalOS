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
  The host's side of a class device's request stream (SetupStream): the
  ring section mapped, the submission ring consumed, the completion
  ring produced, the transfer pool. The relay is trusted to lay the
  header out right, but it is checked anyway (a wrong one is a version
  mismatch, the host answers SetupStream with ErrorInvalidArgument).

  Each entry is copied out before it is looked at; a buffer outside the
  pool is answered ErrorInvalidArgument without touching it. When the
  completion ring is full, completions wait here, in order, and go as
  the relay makes room. The relay's completion event is signaled only
  when the relay said it sleeps; the host sleeps on the submission
  event the same way (PrepareToSleep).
}
unit Driver.Stream;

{$mode objfpc}{$H+}

interface

uses
  Abi.SystemCalls,
  DriverRings,
  Driver.Objects;

type
  TRequestStream = class(TRequestCompleter)
  private
    FSection: Int64;
    FSubmitEvent: Int64;
    FCompleteEvent: Int64;
    FBase: PByte;
    FSubmission: TDriverRingView;
    FCompletion: TDriverRingView;
    FWaiting: array of TAbiDriverRingEntry;
    FWaitingCount: LongInt;
    FCompleted: QWord;
    FViolation: Boolean;
    procedure PutOrKeep(const Entry: TAbiDriverRingEntry);
  public
    { Takes the three handles; False if the section is not as expected
      (the handles are closed then). }
    function Open(Section, SubmitEvent, CompleteEvent: Int64; SectionBytes, EntryCount: LongWord): Boolean;
    destructor Destroy; override;
    { The next request, with Data pointing into the pool. RingViolation
      when the relay's index is impossible (never expected). }
    function Take(out Request: TDriverRequest; out BadBuffer: Boolean): TRingTake;
    procedure Complete(const Request: TDriverRequest; Status: LongInt; Value: Int64); override;
    procedure CompleteWithTime(const Request: TDriverRequest; Status: LongInt; Value: Int64; ReportTime: QWord);
      override;
    { Completions that waited for room, as far as room allows. }
    procedure Flush;
    { Before waiting: True if the submission ring is still empty. }
    function PrepareToSleep: Boolean;
    procedure Woken;
    property SubmitEvent: Int64 read FSubmitEvent;
    property Completed: QWord read FCompleted;
    property Violation: Boolean read FViolation;
    property WaitingCount: LongInt read FWaitingCount;
  end;

{ The host woke (its wait returned): the time completions carrying a
  report's time measure the host's wake against (the relay's latency
  stages, TAbiDriverRingEntry.Code). }
procedure NoteHostWake;

implementation

uses
  Sys.Objects,
  Sys.Time;

var
  HostWokenAt: QWord;

function MicrosecondsNow: QWord;
begin
  Result := MonotonicNanoseconds div 1000;
end;

procedure NoteHostWake;
begin
  HostWokenAt := MicrosecondsNow;
end;

{ Code's stamps for a completion carrying ReportTime: the host's wake
  and now, after the report (at least 1 for now: 0 is "none"). }
function StageStamps(ReportTime: QWord): QWord;
var
  Woke: QWord;
  Done: QWord;
  Now: QWord;
begin
  Now := MicrosecondsNow;
  if (ReportTime = 0) or (Now < ReportTime) then
    Exit(0);
  Done := Now - ReportTime;
  { Woken before the report came: the host was awake already. }
  Woke := 0;
  if HostWokenAt > ReportTime then
    Woke := HostWokenAt - ReportTime;
  if Done > High(LongWord) then
    Done := High(LongWord);
  if Woke > Done then
    Woke := Done;
  if Done = 0 then
    Done := 1;
  Result := Woke or (Done shl 32);
end;

function TRequestStream.Open(Section, SubmitEvent, CompleteEvent: Int64; SectionBytes, EntryCount: LongWord): Boolean;
begin
  FSection := Section;
  FSubmitEvent := SubmitEvent;
  FCompleteEvent := CompleteEvent;
  Result := False;
  if (SectionBytes <> DriverRingSectionBytes) or (EntryCount <> DriverRingEntries) then
    Exit;
  FBase := MapSection(Section, 0, SectionBytes);
  if FBase = nil then
    Exit;
  if not RingHeaderIsValid(FBase, SectionBytes) then
    Exit;
  ViewSubmissionRing(FBase, FSubmission);
  ViewCompletionRing(FBase, FCompletion);
  Result := True;
end;

destructor TRequestStream.Destroy;
begin
  if FBase <> nil then
    UnmapSection(FBase);
  if FSection > 0 then
    CloseHandle(FSection);
  if FSubmitEvent > 0 then
    CloseHandle(FSubmitEvent);
  if FCompleteEvent > 0 then
    CloseHandle(FCompleteEvent);
  inherited Destroy;
end;

function TRequestStream.Take(out Request: TDriverRequest; out BadBuffer: Boolean): TRingTake;
begin
  Request := Default(TDriverRequest);
  BadBuffer := False;
  Result := TakeEntry(FSubmission, Request.Entry);
  if Result = RingViolation then
    FViolation := True;
  if Result <> RingTaken then
    Exit;
  if Request.Entry.BufferLength > 0 then
  begin
    if not PoolRangeIsValid(Request.Entry.BufferOffset, Request.Entry.BufferLength, DriverRingPoolBytes) then
      BadBuffer := True
    else
      Request.Data := FBase + DriverRingPoolOffset + Request.Entry.BufferOffset;
  end;
end;

procedure TRequestStream.PutOrKeep(const Entry: TAbiDriverRingEntry);
begin
  if (FWaitingCount = 0) and (PutEntry(FCompletion, Entry) = RingPut) then
  begin
    Inc(FCompleted);
    if ConsumerWantsSignal(FCompletion) then
      SetEvent(FCompleteEvent);
    Exit;
  end;
  if FWaitingCount = Length(FWaiting) then
    SetLength(FWaiting, 16 + 2 * FWaitingCount);
  FWaiting[FWaitingCount] := Entry;
  Inc(FWaitingCount);
end;

procedure TRequestStream.Complete(const Request: TDriverRequest; Status: LongInt; Value: Int64);
var
  Entry: TAbiDriverRingEntry;
begin
  Entry := Default(TAbiDriverRingEntry);
  Entry.RequestId := Request.Entry.RequestId;
  Entry.Operation := Request.Entry.Operation;
  Entry.Context := Request.Entry.Context;
  Entry.Status := Status;
  Entry.Value := Value;
  Entry.BufferOffset := Request.Entry.BufferOffset;
  Entry.BufferLength := Request.Entry.BufferLength;
  PutOrKeep(Entry);
end;

procedure TRequestStream.CompleteWithTime(const Request: TDriverRequest; Status: LongInt; Value: Int64;
  ReportTime: QWord);
var
  Entry: TAbiDriverRingEntry;
begin
  Entry := Default(TAbiDriverRingEntry);
  Entry.RequestId := Request.Entry.RequestId;
  Entry.Operation := Request.Entry.Operation;
  Entry.Context := Request.Entry.Context;
  Entry.Status := Status;
  Entry.Value := Value;
  Entry.Offset := ReportTime;
  Entry.Code := StageStamps(ReportTime);
  Entry.BufferOffset := Request.Entry.BufferOffset;
  Entry.BufferLength := Request.Entry.BufferLength;
  PutOrKeep(Entry);
end;

procedure TRequestStream.Flush;
var
  Sent: LongInt;
begin
  Sent := 0;
  while (Sent < FWaitingCount) and (PutEntry(FCompletion, FWaiting[Sent]) = RingPut) do
  begin
    Inc(Sent);
    Inc(FCompleted);
  end;
  if Sent = 0 then
    Exit;
  if Sent < FWaitingCount then
    Move(FWaiting[Sent], FWaiting[0], (FWaitingCount - Sent) * SizeOf(TAbiDriverRingEntry));
  Dec(FWaitingCount, Sent);
  if ConsumerWantsSignal(FCompletion) then
    SetEvent(FCompleteEvent);
end;

function TRequestStream.PrepareToSleep: Boolean;
begin
  Result := DriverRings.PrepareToSleep(FSubmission);
end;

procedure TRequestStream.Woken;
begin
  CancelSleep(FSubmission);
end;

end.
