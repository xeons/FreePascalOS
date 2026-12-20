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
  HCI packets out of USB transfers. A Bluetooth USB device sends events
  on its interrupt IN endpoint and ACL data on its bulk IN endpoint, a
  packet split over as many transfers as its endpoint's packets need,
  and a transfer may also end in the next packet's start (a bulk packet
  whose length is a multiple of the endpoint's packet size is not
  followed by a short one). So each endpoint's bytes are a stream: the
  header gives each packet's length (an event's second byte, an ACL
  packet's third and fourth), and whole packets are handed on as they
  complete. A packet longer than the buffer is dropped, counted, and
  the stream starts again at the next transfer.
}
unit Drivers.BluetoothUsbFrames;

{$mode objfpc}
{$pointermath on}

interface

const
  HciStreamCapacity = 2048;

type
  THciStreamKind = (HciStreamEvents, HciStreamAcl);

  { Called for each whole packet (at dispatch level when the stream is
    fed from a transfer's completion). }
  THciPacketRoutine = procedure(Context: Pointer; Kind: THciStreamKind; Packet: PByte; Length: LongWord);

  THciStream = record
    Kind: THciStreamKind;
    Received: LongWord;
    Dropped: QWord;
    Buffer: array[0..HciStreamCapacity - 1] of Byte;
  end;

procedure StartHciStream(out Stream: THciStream; Kind: THciStreamKind);
{ The bytes of one transfer. }
procedure FeedHciStream(var Stream: THciStream; Data: PByte; Length: LongWord; Deliver: THciPacketRoutine;
  Context: Pointer);
{ Forgets a half received packet (the endpoint was reset). }
procedure ResetHciStream(var Stream: THciStream);

implementation

procedure StartHciStream(out Stream: THciStream; Kind: THciStreamKind);
begin
  Stream.Kind := Kind;
  Stream.Received := 0;
  Stream.Dropped := 0;
end;

procedure ResetHciStream(var Stream: THciStream);
begin
  Stream.Received := 0;
end;

function HeaderLength(Kind: THciStreamKind): LongWord;
begin
  if Kind = HciStreamEvents then
    Result := 2
  else
    Result := 4;
end;

{ The whole packet's length once the header is there, else 0. }
function PacketLength(var Stream: THciStream): LongWord;
begin
  Result := 0;
  if Stream.Received < HeaderLength(Stream.Kind) then
    Exit;
  if Stream.Kind = HciStreamEvents then
    Result := 2 + Stream.Buffer[1]
  else
    Result := 4 + (Stream.Buffer[2] or (LongWord(Stream.Buffer[3]) shl 8));
end;

procedure FeedHciStream(var Stream: THciStream; Data: PByte; Length: LongWord; Deliver: THciPacketRoutine;
  Context: Pointer);
var
  Position, Wanted, Take, Total: LongWord;
begin
  Position := 0;
  while Position < Length do
  begin
    { Up to the header first, then up to the packet's end. }
    Total := PacketLength(Stream);
    if Total = 0 then
      Wanted := HeaderLength(Stream.Kind) - Stream.Received
    else
      Wanted := Total - Stream.Received;
    Take := Length - Position;
    if Take > Wanted then
      Take := Wanted;
    if Stream.Received + Take > HciStreamCapacity then
    begin
      { Too long for the buffer: drop it and the rest of this transfer. }
      Inc(Stream.Dropped);
      Stream.Received := 0;
      Exit;
    end;
    Move(Data[Position], Stream.Buffer[Stream.Received], Take);
    Inc(Stream.Received, Take);
    Inc(Position, Take);
    Total := PacketLength(Stream);
    if Total > HciStreamCapacity then
    begin
      Inc(Stream.Dropped);
      Stream.Received := 0;
      Exit;
    end;
    if (Total <> 0) and (Stream.Received = Total) then
    begin
      Deliver(Context, Stream.Kind, @Stream.Buffer[0], Total);
      Stream.Received := 0;
    end;
  end;
end;

end.
