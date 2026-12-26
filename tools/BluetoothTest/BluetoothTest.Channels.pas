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
  The channel devices' pure parts: LE credit based flow control
  (Bluetooth.LeCredits, against l2cap_core.c's rules: the MPS from the
  link, imtu / mps + 1 credits, the SDU length in the first K-frame,
  segmenting at the peer's MPS, credits returned when they run out and
  after an SDU, the errors that end a channel) and the readers' frame
  queue (Bluetooth.FrameQueue).
}
unit BluetoothTest.Channels;

{$mode objfpc}
{$H+}

interface

procedure TestLeCredits;
procedure TestFrameQueue;

implementation

uses
  SysUtils,
  TestChecks,
  Bluetooth.LeCredits,
  Bluetooth.FrameQueue;

procedure TestLeCredits;
var
  Flow, Peer: TLeFlowControl;
  Buffer, PeerBuffer: array[0..1023] of Byte;
  Sdu: array[0..299] of Byte;
  Frame: array[0..1023] of Byte;
  Length, Index, Frames: LongWord;
  Outcome: TLeReceiveOutcome;
  ReturnCredits: Boolean;
  Credits: Word;
begin
  { Our MTU 1024 on an LE link with 251-byte ACL packets. }
  StartLeFlowControl(Flow, 1024, 251, @Buffer[0]);
  Check(Flow.LocalMps = 247, 'MPS: the link''s ACL MTU less the 4-byte L2CAP header (l2cap_le_flowctl_init)');
  Check(Flow.ReceiveCredits = 1024 div 247 + 1, 'credits for one whole SDU: imtu / mps + 1 (l2cap_le_rx_credits)');
  StartLeFlowControl(Flow, 100, 251, @Buffer[0]);
  Check(Flow.LocalMps = 100, 'MPS no larger than our MTU');
  Check(not TakeLeRemoteParameters(Flow, 22, 100, 5), 'a peer MTU under 23 is refused');
  Check(not TakeLeRemoteParameters(Flow, 100, 22, 5), 'a peer MPS under 23 is refused');
  Check(TakeLeRemoteParameters(Flow, 300, 50, 10) and (Flow.TransmitCredits = 10) and (Flow.RemoteMps = 50),
    'the peer''s MTU, MPS and credits taken');

  { Segmenting a 300-byte SDU at the peer's MPS of 50: 48 + 50 * 5 + 2. }
  for Index := 0 to High(Sdu) do
    Sdu[Index] := Byte(Index * 7);
  Frames := LeFramesForSdu(Flow, 300);
  Check(Frames = 7, 'a 300-byte SDU at MPS 50 is 7 K-frames (the first carries the length)');
  Check(LeFramesForSdu(Flow, 48) = 1, '48 bytes fit the first K-frame');
  Check(LeFramesForSdu(Flow, 49) = 2, '49 bytes need a second');
  Length := BuildLeFrame(Flow, @Sdu[0], 300, 0, @Frame[0]);
  Check((Length = 50) and (Frame[0] = 300 and $FF) and (Frame[1] = 300 shr 8) and (Frame[2] = Sdu[0]),
    'the first K-frame: the SDU length, then MPS - 2 bytes');
  Length := BuildLeFrame(Flow, @Sdu[0], 300, 6, @Frame[0]);
  Check((Length = 2) and (Frame[0] = Sdu[298]) and (Frame[1] = Sdu[299]), 'the last K-frame carries the rest');
  Check(BuildLeFrame(Flow, @Sdu[0], 300, 7, @Frame[0]) = 0, 'nothing past the end');

  { The receiving side: put the frames through a peer with MTU 300 and
    MPS 50 (the receiver's MPS is what K-frames may be). }
  StartLeFlowControl(Peer, 300, 54, @PeerBuffer[0]);
  Check(Peer.LocalMps = 50, 'the peer''s MPS from a 54-byte link');
  Check(Peer.ReceiveCredits = 300 div 50 + 1, 'the peer gives 7 credits');
  Outcome := LeReceivePart;
  if Frames > 0 then
  for Index := 0 to Frames - 1 do
  begin
    Length := BuildLeFrame(Flow, @Sdu[0], 300, Index, @Frame[0]);
    Outcome := TakeLeFrame(Peer, @Frame[0], Length, ReturnCredits);
    if (Index < Frames - 1) and (Outcome <> LeReceivePart) then
      Break;
  end;
  Check(Outcome = LeReceiveSdu, 'seven K-frames make the SDU whole');
  Check((Peer.SduLength = 300) and CompareMem(@PeerBuffer[0], @Sdu[0], 300), 'the SDU as it was sent');
  Check(ReturnCredits and (Peer.ReceiveCredits = 0), 'every credit used; credits are to go back');
  Credits := LeCreditsToReturn(Peer);
  Check((Credits = 7) and (Peer.ReceiveCredits = 7), 'l2cap_chan_le_send_credits gives the 7 back');
  Check(LeCreditsToReturn(Peer) = 0, 'and none more while the peer has them');

  { A first K-frame shorter than our MPS lowers it (the peer uses less). }
  StartLeFlowControl(Peer, 300, 54, @PeerBuffer[0]);
  Frame[0] := 100;
  Frame[1] := 0;
  Outcome := TakeLeFrame(Peer, @Frame[0], 22, ReturnCredits);
  Check((Outcome = LeReceivePart) and (Peer.LocalMps = 22) and ReturnCredits,
    'a 22-byte first K-frame: the MPS lowered to 22 and credits recounted');
  Check(LeCreditsForSdu(Peer) = 300 div 22 + 1, 'credits now count at the lower MPS');

  { The errors that end a channel (l2cap_ecred_data_rcv). }
  StartLeFlowControl(Peer, 100, 54, @PeerBuffer[0]);
  Frame[0] := 101;
  Frame[1] := 0;
  Check(TakeLeFrame(Peer, @Frame[0], 10, ReturnCredits) = LeReceiveFailed, 'an SDU length past our MTU ends it');
  StartLeFlowControl(Peer, 100, 54, @PeerBuffer[0]);
  Frame[0] := 4;
  Frame[1] := 0;
  Check(TakeLeFrame(Peer, @Frame[0], 10, ReturnCredits) = LeReceiveDropped,
    'more data than the SDU length: dropped, the channel goes on (no disconnection in Linux)');
  StartLeFlowControl(Peer, 100, 54, @PeerBuffer[0]);
  Check(TakeLeFrame(Peer, @Frame[0], 1, ReturnCredits) = LeReceiveDropped, 'a first K-frame of 1 byte: dropped');
  StartLeFlowControl(Peer, 100, 54, @PeerBuffer[0]);
  Check(TakeLeFrame(Peer, @Frame[0], 51, ReturnCredits) = LeReceiveFailed, 'a K-frame past our MPS ends it');
  StartLeFlowControl(Peer, 100, 54, @PeerBuffer[0]);
  Peer.ReceiveCredits := 0;
  Frame[0] := 2;
  Frame[1] := 0;
  Check(TakeLeFrame(Peer, @Frame[0], 4, ReturnCredits) = LeReceiveFailed, 'a K-frame with no credit left ends it');
  StartLeFlowControl(Peer, 100, 54, @PeerBuffer[0]);
  Frame[0] := 0;
  Frame[1] := 0;
  Check(TakeLeFrame(Peer, @Frame[0], 2, ReturnCredits) = LeReceiveSdu, 'an empty SDU is whole at once');

  { Credits the peer gives, up to 65535 (LE_FLOWCTL_MAX_CREDITS). }
  Flow.TransmitCredits := 65530;
  Check(AddLeCredits(Flow, 5) and (Flow.TransmitCredits = 65535), 'credits add up to 65535');
  Check(not AddLeCredits(Flow, 1), 'one past 65535 is an error');
end;

procedure TestFrameQueue;
var
  Queue: TFrameQueue;
  Storage: array of Byte;
  Data, Out_: array[0..63] of Byte;
  Index: Integer;
begin
  SetLength(Storage, FrameQueueBytes(4, 32));
  Check(FrameQueueBytes(4, 32) = 4 * 34, 'four slots of 32 bytes take 136 bytes');
  StartFrameQueue(Queue, @Storage[0], 4, 32);
  for Index := 0 to High(Data) do
    Data[Index] := Index;
  Check(PeekFrameLength(Queue) = -1, 'an empty queue has no frame');
  for Index := 1 to 4 do
    Check(PutFrame(Queue, @Data[Index], Index * 3), Format('frame %d of %d bytes queued', [Index, Index * 3]));
  Check(not PutFrame(Queue, @Data[0], 1) and (Queue.Dropped = 1), 'a fifth is dropped and counted');
  Check(not PutFrame(Queue, @Data[0], 33) and (Queue.Dropped = 2), 'one past the slot size is dropped');
  Check(TakeFrame(Queue, @Out_[0], 2) = -1, 'a buffer too small takes nothing');
  Check((TakeFrame(Queue, @Out_[0], 64) = 3) and (Out_[0] = 1) and (Out_[2] = 3), 'the oldest frame first');
  Check(PutFrame(Queue, @Data[10], 32), 'its slot is free again (the ring wraps)');
  Check((TakeFrame(Queue, @Out_[0], 64) = 6) and (Out_[0] = 2), 'then the second');
  Check(TakeFrame(Queue, @Out_[0], 64) = 9, 'the third');
  Check(TakeFrame(Queue, @Out_[0], 64) = 12, 'the fourth');
  Check((TakeFrame(Queue, @Out_[0], 64) = 32) and (Out_[0] = 10) and (Out_[31] = 41), 'and the wrapped one, whole');
  Check(Queue.Count = 0, 'the queue is empty');
  Check(PutFrame(Queue, @Data[0], 0) and (TakeFrame(Queue, @Out_[0], 64) = 0), 'an empty frame is a frame');
end;

end.
