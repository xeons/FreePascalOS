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
  Following a TCP connection that passes through the translator, from
  the flags of its segments in each direction - enough to know how long
  to keep its translation, not a second TCP:

    (none)      -SYN from inside->            SynSent
    SynSent     -SYN-ACK (or SYN) from outside-> SynReceived
    SynReceived -ACK from inside->            Established
    Established -FIN either way->             FinWait (that side closed)
    FinWait     -FIN the other way->          LastAck (both closed)
    LastAck     -ACK from the side that closed first-> TimeWait
    any         -RST->                        Closed
    TimeWait, Closed -SYN from inside->       SynSent (the ports used again)

  Each state keeps the translation for its time (RFC 5382 REQ-5: an
  established connection at least 2 hours 4 minutes idle, the
  transitory ones at least 4 minutes). A connection is only begun by a
  SYN without ACK from inside; a segment of no connection is refused,
  so nothing from outside opens a way in.
  Self-contained, so the host tests use it as it is.
}
unit Network.TcpTracking;

{$mode objfpc}

interface

const
  TcpFlagFin = $01;
  TcpFlagSyn = $02;
  TcpFlagReset = $04;
  TcpFlagAck = $10;

type
  TTcpTrackingState = (TcpTrackingNone, TcpTrackingSynSent, TcpTrackingSynReceived, TcpTrackingEstablished,
    TcpTrackingFinWait, TcpTrackingLastAck, TcpTrackingTimeWait, TcpTrackingClosed);

  TTcpTracking = record
    State: TTcpTrackingState;
    { Which sides sent a FIN. }
    InsideClosed: Boolean;
    OutsideClosed: Boolean;
    { The side whose FIN came first. }
    InsideClosedFirst: Boolean;
  end;

{ True for a segment that may begin a connection: SYN without ACK, RST
  or FIN. }
function TcpSegmentOpensConnection(Flags: Byte): Boolean;
{ Moves the connection on by a segment with Flags going one way
  (FromInside: from the translated side outwards). }
procedure TrackTcpSegment(var Tracking: TTcpTracking; Flags: Byte; FromInside: Boolean);
{ How long a connection in State keeps its translation, in seconds. }
function TcpTrackingSeconds(State: TTcpTrackingState): LongWord;

const
  TcpSynSeconds = 120;
  TcpEstablishedSeconds = 7440;
  TcpClosingSeconds = 240;
  TcpTimeWaitSeconds = 120;
  TcpClosedSeconds = 10;

implementation

function TcpSegmentOpensConnection(Flags: Byte): Boolean;
begin
  Result := (Flags and (TcpFlagSyn or TcpFlagAck or TcpFlagReset or TcpFlagFin)) = TcpFlagSyn;
end;

procedure NoteFin(var Tracking: TTcpTracking; FromInside: Boolean);
begin
  if not Tracking.InsideClosed and not Tracking.OutsideClosed then
    Tracking.InsideClosedFirst := FromInside;
  if FromInside then
    Tracking.InsideClosed := True
  else
    Tracking.OutsideClosed := True;
  if Tracking.InsideClosed and Tracking.OutsideClosed then
    Tracking.State := TcpTrackingLastAck
  else
    Tracking.State := TcpTrackingFinWait;
end;

procedure Restart(var Tracking: TTcpTracking);
begin
  Tracking.State := TcpTrackingSynSent;
  Tracking.InsideClosed := False;
  Tracking.OutsideClosed := False;
  Tracking.InsideClosedFirst := False;
end;

procedure TrackTcpSegment(var Tracking: TTcpTracking; Flags: Byte; FromInside: Boolean);
begin
  if (Flags and TcpFlagReset) <> 0 then
  begin
    if Tracking.State <> TcpTrackingNone then
      Tracking.State := TcpTrackingClosed;
    Exit;
  end;
  case Tracking.State of
    TcpTrackingNone:
      if FromInside and TcpSegmentOpensConnection(Flags) then
        Restart(Tracking);
    TcpTrackingSynSent:
      if not FromInside and ((Flags and TcpFlagSyn) <> 0) then
        Tracking.State := TcpTrackingSynReceived;
    TcpTrackingSynReceived:
      if FromInside and ((Flags and (TcpFlagSyn or TcpFlagAck)) = TcpFlagAck) then
      begin
        Tracking.State := TcpTrackingEstablished;
        if (Flags and TcpFlagFin) <> 0 then
          NoteFin(Tracking, FromInside);
      end;
    TcpTrackingEstablished, TcpTrackingFinWait:
      if (Flags and TcpFlagFin) <> 0 then
        NoteFin(Tracking, FromInside);
    TcpTrackingLastAck:
      { The ACK of the second FIN comes from the side that closed first. }
      if ((Flags and (TcpFlagAck or TcpFlagFin)) = TcpFlagAck) and (FromInside = Tracking.InsideClosedFirst) then
        Tracking.State := TcpTrackingTimeWait;
    TcpTrackingTimeWait, TcpTrackingClosed:
      if FromInside and TcpSegmentOpensConnection(Flags) then
        Restart(Tracking);
  end;
end;

function TcpTrackingSeconds(State: TTcpTrackingState): LongWord;
begin
  case State of
    TcpTrackingSynSent, TcpTrackingSynReceived: Result := TcpSynSeconds;
    TcpTrackingEstablished: Result := TcpEstablishedSeconds;
    TcpTrackingFinWait, TcpTrackingLastAck: Result := TcpClosingSeconds;
    TcpTrackingTimeWait: Result := TcpTimeWaitSeconds;
  else
    Result := TcpClosedSeconds;
  end;
end;

end.
