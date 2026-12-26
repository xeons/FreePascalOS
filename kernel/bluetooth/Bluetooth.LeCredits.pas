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
  LE credit based flow control (Core volume 3 part A, 10.1 and 3.4.3),
  as Linux's l2cap_core.c has it:

  - l2cap_le_flowctl_init: our MPS is the smaller of our MTU and the
    link's ACL MTU less the L2CAP header (no HCI fragmenting), and we
    give credits for one whole SDU, imtu / mps + 1
    (l2cap_le_rx_credits with rx_avail unknown);
  - l2cap_ecred_data_rcv: a K-frame with no credit left, longer than
    our MTU or MPS, an SDU length past our MTU or more data than the SDU
    said ends the channel (a disconnection request); the first K-frame
    carries the SDU's length (L2CAP_SDULEN_SIZE, 2 bytes); a first
    frame shorter than our MPS lowers the MPS to what the peer uses and
    credits are given again; when credits run out, and after each whole
    SDU, they are returned up to imtu / mps + 1
    (l2cap_chan_le_send_credits);
  - l2cap_segment_le_sdu: an SDU goes as K-frames of at most the peer's
    MPS, the first with the SDU length, one credit each;
  - l2cap_le_credits: credits the peer gives are added up to 65535
    (LE_FLOWCTL_MAX_CREDITS); more is an error (the channel ends).

  Pure: Bluetooth.L2cap keeps one of these per LE channel.
}
unit Bluetooth.LeCredits;

{$mode objfpc}
{$pointermath on}

interface

const
  LeSduLengthSize = 2;
  LeMaximumCredits = 65535;
  { L2CAP_LE_MIN_MTU. }
  LeMinimumMtu = 23;
  L2capFrameHeader = 4;

type
  TLeReceiveOutcome = (
    { Part of an SDU taken; more to come. }
    LeReceivePart,
    { An SDU is whole (Sdu, SduLength). }
    LeReceiveSdu,
    { A first K-frame without its SDU length, or with more data than
      it names: dropped, the channel goes on (l2cap_ecred_data_rcv's
      -EINVAL without a disconnection). }
    LeReceiveDropped,
    { The peer broke the rules: disconnect. }
    LeReceiveFailed);

  PLeFlowControl = ^TLeFlowControl;
  TLeFlowControl = record
    { Ours (imtu, mps) and the peer's (omtu, remote_mps). }
    LocalMtu: Word;
    LocalMps: Word;
    RemoteMtu: Word;
    RemoteMps: Word;
    { Credits we may still send with, and those the peer still has. }
    TransmitCredits: LongWord;
    ReceiveCredits: LongWord;
    { The SDU being put together (Sdu holds LocalMtu bytes). }
    Sdu: PByte;
    SduLength: Word;
    SduReceived: Word;
    InSdu: Boolean;
  end;

{ l2cap_le_flowctl_init: LocalMtu and the link's ACL MTU; the SDU
  buffer (LocalMtu bytes). }
procedure StartLeFlowControl(var Flow: TLeFlowControl; LocalMtu, LinkMtu: Word; SduBuffer: PByte);
{ The peer's MTU, MPS and first credits (from its request or answer):
  False if they are not acceptable (MTU or MPS under 23). }
function TakeLeRemoteParameters(var Flow: TLeFlowControl; Mtu, Mps, Credits: Word): Boolean;
{ l2cap_le_rx_credits. }
function LeCreditsForSdu(const Flow: TLeFlowControl): LongWord;
{ l2cap_chan_le_send_credits: the credits to give back now (0: none),
  counted as given. }
function LeCreditsToReturn(var Flow: TLeFlowControl): Word;
{ A K-frame's payload came. ReturnCredits is set when credits must be
  given back (LeCreditsToReturn). }
function TakeLeFrame(var Flow: TLeFlowControl; Data: PByte; Length: LongWord; out ReturnCredits: Boolean):
  TLeReceiveOutcome;
{ Credits the peer gave (an LE Flow Control Credit). False: past the
  limit, the channel ends. }
function AddLeCredits(var Flow: TLeFlowControl; Credits: Word): Boolean;
{ How many K-frames an SDU of Length takes at the peer's MPS. }
function LeFramesForSdu(const Flow: TLeFlowControl; Length: LongWord): LongWord;
{ The K-frame number Index (from 0) of an SDU into Frame (at least the
  peer's MPS bytes); its length. }
function BuildLeFrame(const Flow: TLeFlowControl; Sdu: PByte; SduLength, Index: LongWord; Frame: PByte):
  LongWord;

implementation

function MinimumWord(A, B: LongWord): LongWord;
begin
  if A < B then
    Result := A
  else
    Result := B;
end;

function LeCreditsForSdu(const Flow: TLeFlowControl): LongWord;
begin
  if Flow.LocalMps = 0 then
    Exit(0);
  Result := Flow.LocalMtu div Flow.LocalMps + 1;
end;

procedure StartLeFlowControl(var Flow: TLeFlowControl; LocalMtu, LinkMtu: Word; SduBuffer: PByte);
begin
  Flow.LocalMtu := LocalMtu;
  if LinkMtu > L2capFrameHeader then
    Flow.LocalMps := MinimumWord(LocalMtu, LinkMtu - L2capFrameHeader)
  else
    Flow.LocalMps := LeMinimumMtu;
  Flow.RemoteMtu := LeMinimumMtu;
  Flow.RemoteMps := LeMinimumMtu;
  Flow.TransmitCredits := 0;
  Flow.ReceiveCredits := LeCreditsForSdu(Flow);
  Flow.Sdu := SduBuffer;
  Flow.SduLength := 0;
  Flow.SduReceived := 0;
  Flow.InSdu := False;
end;

function TakeLeRemoteParameters(var Flow: TLeFlowControl; Mtu, Mps, Credits: Word): Boolean;
begin
  Result := (Mtu >= LeMinimumMtu) and (Mps >= LeMinimumMtu);
  if not Result then
    Exit;
  Flow.RemoteMtu := Mtu;
  Flow.RemoteMps := Mps;
  Flow.TransmitCredits := Credits;
end;

function LeCreditsToReturn(var Flow: TLeFlowControl): Word;
var
  Wanted: LongWord;
begin
  Wanted := LeCreditsForSdu(Flow);
  if Flow.ReceiveCredits >= Wanted then
    Exit(0);
  Result := Word(Wanted - Flow.ReceiveCredits);
  Inc(Flow.ReceiveCredits, Result);
end;

function TakeLeFrame(var Flow: TLeFlowControl; Data: PByte; Length: LongWord; out ReturnCredits: Boolean):
  TLeReceiveOutcome;
var
  SduLength: LongWord;
begin
  ReturnCredits := False;
  if (Flow.ReceiveCredits = 0) or (Length > Flow.LocalMtu) or (Length > Flow.LocalMps) then
    Exit(LeReceiveFailed);
  Dec(Flow.ReceiveCredits);
  if Flow.ReceiveCredits = 0 then
    ReturnCredits := True;
  if not Flow.InSdu then
  begin
    if Length < LeSduLengthSize then
      Exit(LeReceiveDropped);
    SduLength := Data[0] or (LongWord(Data[1]) shl 8);
    Inc(Data, LeSduLengthSize);
    Dec(Length, LeSduLengthSize);
    if SduLength > Flow.LocalMtu then
      Exit(LeReceiveFailed);
    if Length > SduLength then
      Exit(LeReceiveDropped);
    if Length > 0 then
      Move(Data^, Flow.Sdu^, Length);
    Flow.SduLength := SduLength;
    Flow.SduReceived := Length;
    if Length = SduLength then
    begin
      ReturnCredits := True;
      Exit(LeReceiveSdu);
    end;
    Flow.InSdu := True;
    { The peer does not use all of our MPS: count on what it uses. }
    if Length + LeSduLengthSize < Flow.LocalMps then
    begin
      Flow.LocalMps := Length + LeSduLengthSize;
      ReturnCredits := True;
    end;
    Exit(LeReceivePart);
  end;
  if Flow.SduReceived + Length > Flow.SduLength then
  begin
    Flow.InSdu := False;
    Exit(LeReceiveFailed);
  end;
  if Length > 0 then
    Move(Data^, Flow.Sdu[Flow.SduReceived], Length);
  Inc(Flow.SduReceived, Length);
  if Flow.SduReceived < Flow.SduLength then
    Exit(LeReceivePart);
  Flow.InSdu := False;
  ReturnCredits := True;
  Result := LeReceiveSdu;
end;

function AddLeCredits(var Flow: TLeFlowControl; Credits: Word): Boolean;
begin
  Result := Credits <= LeMaximumCredits - Flow.TransmitCredits;
  if Result then
    Inc(Flow.TransmitCredits, Credits);
end;

function LeFramesForSdu(const Flow: TLeFlowControl; Length: LongWord): LongWord;
var
  Rest: LongWord;
begin
  if Flow.RemoteMps <= LeSduLengthSize then
    Exit(0);
  { The first frame takes the SDU length and RemoteMps - 2 bytes. }
  if Length <= LongWord(Flow.RemoteMps - LeSduLengthSize) then
    Exit(1);
  Rest := Length - (Flow.RemoteMps - LeSduLengthSize);
  Result := 1 + (Rest + Flow.RemoteMps - 1) div Flow.RemoteMps;
end;

function BuildLeFrame(const Flow: TLeFlowControl; Sdu: PByte; SduLength, Index: LongWord; Frame: PByte):
  LongWord;
var
  First, Offset: LongWord;
begin
  First := Flow.RemoteMps - LeSduLengthSize;
  if Index = 0 then
  begin
    Frame[0] := Byte(SduLength);
    Frame[1] := Byte(SduLength shr 8);
    Result := MinimumWord(SduLength, First);
    if Result > 0 then
      Move(Sdu^, Frame[LeSduLengthSize], Result);
    Inc(Result, LeSduLengthSize);
    Exit;
  end;
  Offset := First + (Index - 1) * Flow.RemoteMps;
  if Offset >= SduLength then
    Exit(0);
  Result := MinimumWord(SduLength - Offset, Flow.RemoteMps);
  Move(Sdu[Offset], Frame^, Result);
end;

end.
