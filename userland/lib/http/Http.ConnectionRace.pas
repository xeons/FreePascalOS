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
  Connecting to a host's addresses the way RFC 8305 (Happy Eyeballs
  version 2) describes, without the sockets: a connector supplies them
  through TConnectionRaceDriver and this decides when each attempt
  starts and which one wins.

  The addresses are tried in an order that alternates the families
  (InterleaveAddressFamilies; the first family first, as the lookup
  sorted it). The first attempt starts at once; while it is pending the
  next starts after AttemptDelay (250 ms), and so on, earlier attempts
  staying open; an attempt that fails starts the next at once. The
  first to connect wins and every other is abandoned. The timeout
  bounds the whole race, however many addresses there are: a host
  whose addresses all drop the SYN costs the timeout once, not once per
  address. A driver whose Canceled turns true (the fetch was canceled)
  ends the race within a poll slice.
}
unit Http.ConnectionRace;

{$mode objfpc}
{$H+}

interface

const
  { RFC 8305 section 5's recommended Connection Attempt Delay. }
  DefaultAttemptDelayMilliseconds = 250;
  { How long one of several pending attempts is waited on before the
    next is looked at. }
  RacePollSliceMilliseconds = 10;
  { The longest single wait, so that a cancel is seen soon. }
  RaceCancelSliceMilliseconds = 50;

type
  TConnectAttemptState = (AttemptPending, AttemptConnected, AttemptFailed);
  TConnectionRaceOutcome = (RaceConnected, RaceFailed, RaceTimedOut, RaceCanceled);

  TConnectionRaceDriver = class
  public
    { Begins a non-blocking connect to address Index (in the order the
      driver was given); False when it failed at once. }
    function StartAttempt(Index: Integer): Boolean; virtual; abstract;
    { Waits at most WaitMilliseconds (0: only looks) for the attempt to
      finish. }
    function PollAttempt(Index: Integer; WaitMilliseconds: Int64): TConnectAttemptState; virtual; abstract;
    { Closes a pending attempt that lost or ran out of time. }
    procedure AbandonAttempt(Index: Integer); virtual; abstract;
    function NowMilliseconds: Int64; virtual; abstract;
    { The race should stop now (by default never). }
    function Canceled: Boolean; virtual;
  end;

  TAddressFamilyList = array of Integer;
  TAddressOrder = array of Integer;

{ The indices of Families (one family code per address) in the order to
  try them: the first address's family first, then alternating with the
  other family while both have addresses left, each family keeping its
  own order. }
function InterleaveAddressFamilies(constref Families: TAddressFamilyList): TAddressOrder;

{ Races Count addresses (the driver's indices 0..Count-1, in that
  order). TimeoutMilliseconds <= 0: no limit. Winner is the connected
  attempt's index (-1 otherwise). }
function RaceConnections(Driver: TConnectionRaceDriver; Count: Integer; TimeoutMilliseconds,
  AttemptDelayMilliseconds: Int64; out Winner: Integer): TConnectionRaceOutcome;

implementation

function TConnectionRaceDriver.Canceled: Boolean;
begin
  Result := False;
end;

function InterleaveAddressFamilies(constref Families: TAddressFamilyList): TAddressOrder;
var
  First, Second: array of Integer;
  Index, FirstAt, SecondAt, Filled: Integer;
  TakeFirst: Boolean;
begin
  Result := nil;
  SetLength(Result, Length(Families));
  if Length(Families) = 0 then
    Exit;
  First := nil;
  Second := nil;
  for Index := 0 to High(Families) do
    if Families[Index] = Families[0] then
    begin
      SetLength(First, Length(First) + 1);
      First[High(First)] := Index;
    end
    else
    begin
      SetLength(Second, Length(Second) + 1);
      Second[High(Second)] := Index;
    end;
  FirstAt := 0;
  SecondAt := 0;
  Filled := 0;
  TakeFirst := True;
  while Filled < Length(Families) do
  begin
    if (TakeFirst and (FirstAt < Length(First))) or (SecondAt >= Length(Second)) then
    begin
      Result[Filled] := First[FirstAt];
      Inc(FirstAt);
    end
    else
    begin
      Result[Filled] := Second[SecondAt];
      Inc(SecondAt);
    end;
    Inc(Filled);
    TakeFirst := not TakeFirst;
  end;
end;

function RaceConnections(Driver: TConnectionRaceDriver; Count: Integer; TimeoutMilliseconds,
  AttemptDelayMilliseconds: Int64; out Winner: Integer): TConnectionRaceOutcome;
var
  Pending: array of Integer;
  PendingCount, Next, Index, Other: Integer;
  Now, Deadline, NextStart, Wait, Slice: Int64;
  State: TConnectAttemptState;
  HasDeadline: Boolean;

  procedure RemovePending(At: Integer);
  begin
    Pending[At] := Pending[PendingCount - 1];
    Dec(PendingCount);
  end;

begin
  Winner := -1;
  Pending := nil;
  SetLength(Pending, Count);
  PendingCount := 0;
  Next := 0;
  Now := Driver.NowMilliseconds;
  HasDeadline := TimeoutMilliseconds > 0;
  Deadline := Now + TimeoutMilliseconds;
  NextStart := Now;
  while True do
  begin
    Now := Driver.NowMilliseconds;
    if HasDeadline and (Now >= Deadline) then
      Break;
    if Driver.Canceled then
    begin
      for Index := 0 to PendingCount - 1 do
        Driver.AbandonAttempt(Pending[Index]);
      Exit(RaceCanceled);
    end;
    if (Next < Count) and ((PendingCount = 0) or (Now >= NextStart)) then
    begin
      if Driver.StartAttempt(Next) then
      begin
        Pending[PendingCount] := Next;
        Inc(PendingCount);
        NextStart := Now + AttemptDelayMilliseconds;
      end;
      Inc(Next);
      Continue;
    end;
    if PendingCount = 0 then
      Exit(RaceFailed);
    { How long until something else is due: the next start or the end. }
    Wait := High(Int64);
    if Next < Count then
      Wait := NextStart - Now;
    if HasDeadline and (Deadline - Now < Wait) then
      Wait := Deadline - Now;
    if Wait < 0 then
      Wait := 0;
    if Wait > RaceCancelSliceMilliseconds then
      Wait := RaceCancelSliceMilliseconds;
    Index := 0;
    while Index < PendingCount do
    begin
      if PendingCount = 1 then
        Slice := Wait
      else if Index = 0 then
      begin
        Slice := RacePollSliceMilliseconds;
        if Slice > Wait then
          Slice := Wait;
      end
      else
        Slice := 0;
      State := Driver.PollAttempt(Pending[Index], Slice);
      if State = AttemptConnected then
      begin
        Winner := Pending[Index];
        for Other := 0 to PendingCount - 1 do
          if Other <> Index then
            Driver.AbandonAttempt(Pending[Other]);
        Exit(RaceConnected);
      end;
      if State = AttemptFailed then
      begin
        RemovePending(Index);
        { A failure hands its turn to the next address now. }
        NextStart := Driver.NowMilliseconds;
        Continue;
      end;
      Inc(Index);
    end;
  end;
  for Index := 0 to PendingCount - 1 do
    Driver.AbandonAttempt(Pending[Index]);
  Result := RaceTimedOut;
end;

end.
