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
  Which isochronous packets an xHCI transfer event finishes, and how
  (xHCI 1.2 sections 4.10.3.2, 4.11.2.5 and 6.4.5; the behaviour of
  Linux's xhci-ring.c handle_tx_event and its "skip" of missed TDs).

  Every packet is one transfer descriptor whose last TRB interrupts on
  completion, so each normally ends with an event of its own naming
  that TRB, oldest first. What the event says:
  - success or a short packet: the packet moved its length less the
    event's residue (an IN packet is short whenever the device had less
    to send: a camera's packets mostly are);
  - a missed service error naming the packet: the controller could not
    serve it in its interval; nothing moved;
  - a stop (Stop Endpoint while it was current): it ends there;
  - anything else (babble, a transaction error: an isochronous endpoint
    does not halt for them): it failed, with what moved.
  Packets older than the one an event names had no event of their own:
  the controller passed them by (a missed service error may name no
  TRB at all, xHCI 4.10.3.2), so they count as missed, as Linux
  completes skipped TDs. An event that names none of the packets in
  flight (a ring underrun or overrun when the ring ran dry, a missed
  service error without a TRB) finishes nothing.

  Plain Pascal: the host test (tools/CameraTest) runs it.
}
unit Drivers.XhciIsochronousTracking;

{$mode objfpc}

interface

const
  MaximumIsochronousPackets = 128;

  { Completion codes this unit tells apart (xHCI table 6-90). }
  IsochronousCodeSuccess = 1;
  IsochronousCodeShortPacket = 13;
  IsochronousCodeRingUnderrun = 14;
  IsochronousCodeRingOverrun = 15;
  IsochronousCodeMissedService = 23;
  IsochronousCodeStopped = 26;
  IsochronousCodeStoppedLengthInvalid = 27;
  IsochronousCodeStoppedShortPacket = 28;

type
  TIsochronousPacketStatus = (
    { It moved its bytes (Length of them). }
    IsochronousPacketDone,
    { Not served in its interval: nothing moved. }
    IsochronousPacketMissed,
    { An error (babble, transaction error...): Length what moved. }
    IsochronousPacketFailed,
    { The endpoint was stopped while it was queued. }
    IsochronousPacketStopped);

  { Told of each packet finished, oldest first. }
  TIsochronousPacketFinished = procedure(Context: Pointer; Tag: QWord; Status: TIsochronousPacketStatus;
    Length: LongWord);

  TIsochronousTracking = record
    { How many may be in flight (at most MaximumIsochronousPackets). }
    Limit: Integer;
    { Oldest first from Oldest, round the arrays: the TRB that ends
      each packet, the class driver's tag and the bytes asked for. }
    LastTrbs: array[0..MaximumIsochronousPackets - 1] of QWord;
    Tags: array[0..MaximumIsochronousPackets - 1] of QWord;
    Requested: array[0..MaximumIsochronousPackets - 1] of LongWord;
    Oldest: Integer;
    InFlight: Integer;
  end;

{ Empties Tracking; Limit is clamped to 1..MaximumIsochronousPackets. }
procedure ResetIsochronousTracking(out Tracking: TIsochronousTracking; Limit: Integer);
{ Forgets the packets in flight (the controller dropped them: a reset,
  waking from suspend) without telling anyone. }
procedure ForgetIsochronousPackets(var Tracking: TIsochronousTracking);
function IsochronousTrackingHasRoom(constref Tracking: TIsochronousTracking): Boolean;
{ Notes a packet just queued: LastTrb the bus address of its last TRB. }
procedure TrackIsochronousPacket(var Tracking: TIsochronousTracking; LastTrb, Tag: QWord; Requested: LongWord);
{ True if Trb ends one of the packets in flight. }
function IsochronousPacketInFlight(constref Tracking: TIsochronousTracking; Trb: QWord): Boolean;
{ The status a packet's own event gives it. }
function IsochronousStatusOf(Code: LongWord): TIsochronousPacketStatus;
{ The bytes a packet of Requested bytes moved, from its event's residue
  (never more than asked for). }
function IsochronousBytesMoved(Code, Requested, Residue: LongWord): LongWord;
{ An isochronous TRB's Transfer Burst Count and Transfer Last Burst
  Packet Count (xHCI 4.11.2.3, 6.4.1.3) for a transfer descriptor of
  Length bytes on an endpoint of MaximumPacket bytes (wMaxPacketSize's
  low 11 bits) and MaximumBurst (the endpoint context's: a SuperSpeed
  burst less one; a high speed endpoint's extra transactions). Before
  xHCI 1.0 both are 0; below SuperSpeed the burst count is 0 and the
  last burst holds every packet. }
procedure IsochronousBurstFields(IsSuperSpeed, IsVersionOneOrLater: Boolean; MaximumPacket, MaximumBurst,
  Length: LongWord; out BurstCount, LastBurstPacketCount: LongWord);

{ A transfer event for the endpoint: its TRB pointer, completion code
  and residue. Finishes the packets it accounts for (Finished told of
  each, oldest first); returns how many. }
function RetireIsochronousPackets(var Tracking: TIsochronousTracking; Trb: QWord; Code, Residue: LongWord;
  Finished: TIsochronousPacketFinished; Context: Pointer): Integer;
{ Finishes every packet in flight as stopped (after Stop Endpoint, once
  the controller is done with them); returns how many. }
function StopIsochronousPackets(var Tracking: TIsochronousTracking; Finished: TIsochronousPacketFinished;
  Context: Pointer): Integer;

implementation

uses
  Runtime.Memory;

procedure ResetIsochronousTracking(out Tracking: TIsochronousTracking; Limit: Integer);
begin
  ZeroMemory(@Tracking, SizeOf(Tracking));
  if Limit < 1 then
    Limit := 1;
  if Limit > MaximumIsochronousPackets then
    Limit := MaximumIsochronousPackets;
  Tracking.Limit := Limit;
end;

procedure ForgetIsochronousPackets(var Tracking: TIsochronousTracking);
begin
  Tracking.Oldest := 0;
  Tracking.InFlight := 0;
end;

function IsochronousTrackingHasRoom(constref Tracking: TIsochronousTracking): Boolean;
begin
  Result := Tracking.InFlight < Tracking.Limit;
end;

procedure TrackIsochronousPacket(var Tracking: TIsochronousTracking; LastTrb, Tag: QWord; Requested: LongWord);
var
  Slot: Integer;
begin
  if Tracking.InFlight >= Tracking.Limit then
    Exit;
  Slot := (Tracking.Oldest + Tracking.InFlight) mod MaximumIsochronousPackets;
  Tracking.LastTrbs[Slot] := LastTrb;
  Tracking.Tags[Slot] := Tag;
  Tracking.Requested[Slot] := Requested;
  Inc(Tracking.InFlight);
end;

function PositionOf(constref Tracking: TIsochronousTracking; Trb: QWord): Integer;
var
  Index: Integer;
begin
  for Index := 0 to Tracking.InFlight - 1 do
    if Tracking.LastTrbs[(Tracking.Oldest + Index) mod MaximumIsochronousPackets] = Trb then
      Exit(Index);
  Result := -1;
end;

function IsochronousPacketInFlight(constref Tracking: TIsochronousTracking; Trb: QWord): Boolean;
begin
  Result := (Trb <> 0) and (PositionOf(Tracking, Trb) >= 0);
end;

function IsochronousStatusOf(Code: LongWord): TIsochronousPacketStatus;
begin
  case Code of
    IsochronousCodeSuccess, IsochronousCodeShortPacket:
      Result := IsochronousPacketDone;
    IsochronousCodeMissedService:
      Result := IsochronousPacketMissed;
    IsochronousCodeStopped, IsochronousCodeStoppedLengthInvalid, IsochronousCodeStoppedShortPacket:
      Result := IsochronousPacketStopped;
  else
    Result := IsochronousPacketFailed;
  end;
end;

function IsochronousBytesMoved(Code, Requested, Residue: LongWord): LongWord;
begin
  { A missed packet moved nothing; a stop whose length the controller
    could not keep says nothing of it. }
  if (Code = IsochronousCodeMissedService) or (Code = IsochronousCodeStoppedLengthInvalid) or
     (Residue > Requested) then
    Exit(0);
  Result := Requested - Residue;
end;

procedure IsochronousBurstFields(IsSuperSpeed, IsVersionOneOrLater: Boolean; MaximumPacket, MaximumBurst,
  Length: LongWord; out BurstCount, LastBurstPacketCount: LongWord);
var
  PacketCount: LongWord;
  Residue: LongWord;
begin
  BurstCount := 0;
  LastBurstPacketCount := 0;
  if not IsVersionOneOrLater or (MaximumPacket = 0) then
    Exit;
  { A zero-length packet is still a packet. }
  PacketCount := (Length + MaximumPacket - 1) div MaximumPacket;
  if PacketCount = 0 then
    PacketCount := 1;
  if IsSuperSpeed then
  begin
    BurstCount := (PacketCount + MaximumBurst) div (MaximumBurst + 1) - 1;
    Residue := PacketCount mod (MaximumBurst + 1);
    if Residue = 0 then
      LastBurstPacketCount := MaximumBurst
    else
      LastBurstPacketCount := Residue - 1;
  end
  else
    LastBurstPacketCount := PacketCount - 1;
end;

{ Takes the oldest packet off. }
procedure TakeOldest(var Tracking: TIsochronousTracking; out Tag: QWord; out Requested: LongWord);
begin
  Tag := Tracking.Tags[Tracking.Oldest];
  Requested := Tracking.Requested[Tracking.Oldest];
  Tracking.Oldest := (Tracking.Oldest + 1) mod MaximumIsochronousPackets;
  Dec(Tracking.InFlight);
end;

function RetireIsochronousPackets(var Tracking: TIsochronousTracking; Trb: QWord; Code, Residue: LongWord;
  Finished: TIsochronousPacketFinished; Context: Pointer): Integer;
var
  Position: Integer;
  Index: Integer;
  Tag: QWord;
  Requested: LongWord;
begin
  Result := 0;
  if Trb = 0 then
    Exit;
  Position := PositionOf(Tracking, Trb);
  if Position < 0 then
    Exit;
  { The ones before it were passed by. }
  for Index := 0 to Position - 1 do
  begin
    TakeOldest(Tracking, Tag, Requested);
    Finished(Context, Tag, IsochronousPacketMissed, 0);
    Inc(Result);
  end;
  TakeOldest(Tracking, Tag, Requested);
  Finished(Context, Tag, IsochronousStatusOf(Code), IsochronousBytesMoved(Code, Requested, Residue));
  Inc(Result);
end;

function StopIsochronousPackets(var Tracking: TIsochronousTracking; Finished: TIsochronousPacketFinished;
  Context: Pointer): Integer;
var
  Tag: QWord;
  Requested: LongWord;
begin
  Result := 0;
  while Tracking.InFlight > 0 do
  begin
    TakeOldest(Tracking, Tag, Requested);
    Finished(Context, Tag, IsochronousPacketStopped, 0);
    Inc(Result);
  end;
end;

end.
