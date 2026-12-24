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
  The A2DP source's pacing decisions, as PipeWire's media sink makes
  them (spa/plugins/bluez5/media-sink.c, read for its behaviour):

  - What the ring holds is read only once the mixer has written it: the
    controller's thread, held up for longer than the mixer's lead, takes
    no period that is not mixed yet (it would send what the ring held a
    turn before, a garbled echo), and catches up when it is.
  - At most a few media packets wait to be sent (PipeWire gives the
    socket FILL_FRAMES, 4, packets of buffer). A packet that would wait
    behind more is not sent: the radio is not keeping up (interference,
    a busy headset), and queueing more only makes the sound late and
    then lose it in a burst.
  - The bitpool follows the link: when a packet is dropped the bitpool
    goes down by 2, at most every half second; once a second, if
    nothing was waiting when a packet was sent, it goes up by 1, never
    above the negotiated one nor below max(the sink's minimum, 12).
  - Each start of the stream begins a new sequence (the first packet's
    is 0) with the encoder started afresh, while the RTP timestamp goes
    on counting the samples sent.

  Plain Pascal: tools/BluetoothTest checks it.
}
unit Bluetooth.MediaPacing;

{$mode objfpc}

interface

const
  { Media packets that may wait in the send queue. }
  MaximumQueuedMediaPackets = 4;
  LowestUsefulBitpool = 12;
  BitpoolDecreaseMilliseconds = 500;
  BitpoolCheckMilliseconds = 1000;

type
  TMediaPacing = record
    MinimumBitpool: LongInt;
    MaximumBitpool: LongInt;
    Bitpool: LongInt;
    { When the bitpool was last looked at (lowered, or checked to raise). }
    LastCheck: QWord;
    Dropped: QWord;
    Lowered: LongWord;
    Raised: LongWord;
  end;

{ Pacing for a stream whose sink allows SinkMinimum..Negotiated, the
  bitpool starting at Negotiated. }
procedure StartMediaPacing(out Pacing: TMediaPacing; SinkMinimum, Negotiated: LongInt; Now: QWord);
{ Whether the next packet goes, with Queued packets waiting before it;
  the bitpool changes as said above (BitpoolChanged when it did). }
function MediaPacketGoes(var Pacing: TMediaPacing; Queued: LongWord; Now: QWord; out BitpoolChanged: Boolean): Boolean;
{ How many frames from Start (frames since the output started) may be
  read now: the clock says Due, the mixer has written Mixed frames.
  Returns how far reading may go (never past Mixed). }
function ReadableFrames(Start, Due, Mixed: QWord): QWord;

implementation

procedure StartMediaPacing(out Pacing: TMediaPacing; SinkMinimum, Negotiated: LongInt; Now: QWord);
begin
  Pacing.MaximumBitpool := Negotiated;
  Pacing.MinimumBitpool := SinkMinimum;
  if Pacing.MinimumBitpool < LowestUsefulBitpool then
    Pacing.MinimumBitpool := LowestUsefulBitpool;
  if Pacing.MinimumBitpool > Negotiated then
    Pacing.MinimumBitpool := Negotiated;
  Pacing.Bitpool := Negotiated;
  Pacing.LastCheck := Now;
  Pacing.Dropped := 0;
  Pacing.Lowered := 0;
  Pacing.Raised := 0;
end;

function MediaPacketGoes(var Pacing: TMediaPacing; Queued: LongWord; Now: QWord; out BitpoolChanged: Boolean): Boolean;
var
  Before: LongInt;
begin
  BitpoolChanged := False;
  Before := Pacing.Bitpool;
  Result := Queued < MaximumQueuedMediaPackets;
  if not Result then
  begin
    Inc(Pacing.Dropped);
    if Now - Pacing.LastCheck > BitpoolDecreaseMilliseconds then
    begin
      Pacing.Bitpool := Pacing.Bitpool - 2;
      if Pacing.Bitpool < Pacing.MinimumBitpool then
        Pacing.Bitpool := Pacing.MinimumBitpool;
      Pacing.LastCheck := Now;
      if Pacing.Bitpool <> Before then
        Inc(Pacing.Lowered);
    end;
  end
  else if Now - Pacing.LastCheck > BitpoolCheckMilliseconds then
  begin
    if (Queued = 0) and (Pacing.Bitpool < Pacing.MaximumBitpool) then
    begin
      Inc(Pacing.Bitpool);
      Inc(Pacing.Raised);
    end;
    Pacing.LastCheck := Now;
  end;
  BitpoolChanged := Pacing.Bitpool <> Before;
end;

function ReadableFrames(Start, Due, Mixed: QWord): QWord;
begin
  Result := Due;
  if Result > Mixed then
    Result := Mixed;
  if Result < Start then
    Result := Start;
end;

end.
