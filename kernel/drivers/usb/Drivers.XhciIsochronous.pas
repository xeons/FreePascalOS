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
  Isochronous streams over xHCI: a steady flow of packets, one per
  service interval, out (audio) or in (a camera).

  The class driver supplies the packets (NextPacket: where the bytes
  are, in one or two pieces of physical memory, and a tag of its own)
  and hears when each has finished (PacketDone: its tag, how it went
  and, for an IN packet, how many bytes came). The stream keeps up to
  its limit of packets on the endpoint's transfer ring, each a transfer
  descriptor of an isochronous TRB (and, out, a chained normal TRB for
  a second piece), started as soon as possible: the controller puts
  each in the service interval after the one before (xHCI 4.11.2.5,
  SIA). Each interrupts on completion, so each has an event that says
  how it went (Drivers.XhciIsochronousTracking decides what an event
  finishes, missed packets included); as packets finish more are
  queued. An IN packet is one piece, so its event's residue is exact,
  and is also marked to interrupt on a short packet, as Linux does.

  A camera's packets come every 125 us: so that is not an interrupt
  each, all but every InterruptEvery'th packet block their event's
  interrupt (BEI): the events still come, the interrupt with the next
  unblocked one, as Linux's xhci-ring.c does. Each TRB carries its
  burst fields (TBC, TLBPC: a high speed endpoint moving several
  packets a microframe needs the last burst's count).

  Stopping only stops queueing: what is in flight still completes (or
  is finished as stopped when the endpoint is closed). The packets'
  memory is the class driver's: OUT packets are cleaned out of the
  caches before they are queued; IN packets must be in shared DMA
  memory (Io.Dma: uncached for a controller that does not snoop), so
  what the controller wrote is read as it is. Every piece is given to
  the controller at its bus address.

  Everything here runs under the controller's event lock (the caller
  takes it), at dispatch level.
}
unit Drivers.XhciIsochronous;

{$mode objfpc}
{$pointermath on}

interface

uses
  Io.Dma,
  Drivers.XhciTrbs,
  Drivers.XhciIsochronousTracking;

const
  { An audio output's packets in flight (one a millisecond). }
  PacketsInFlight = 24;
  MaximumPacketPieces = 2;

type
  TIsochronousPacket = record
    PieceCount: Integer;
    { Each piece's physical address (for the cache maintenance of OUT
      pieces) and the address the controller is given (from the
      buffer's DeviceAddress: a device address of its own where the
      IOMMU translates). }
    Physical: array[0..MaximumPacketPieces - 1] of QWord;
    DeviceAddress: array[0..MaximumPacketPieces - 1] of QWord;
    Length: array[0..MaximumPacketPieces - 1] of LongWord;
    Tag: QWord;
  end;

  TIsochronousRoutines = record
    { Fills Packet with the next one; False if there is none now. }
    NextPacket: function(Context: Pointer; out Packet: TIsochronousPacket): Boolean;
    { A packet finished: Length bytes moved (IN: arrived). }
    PacketDone: procedure(Context: Pointer; Tag: QWord; Status: TIsochronousPacketStatus; Length: LongWord);
  end;

  { What the stream needs of its endpoint. }
  TIsochronousShape = record
    IsInput: Boolean;
    { How many packets to keep queued (up to
      MaximumIsochronousPackets), and how often one interrupts (1:
      every packet). }
    Limit: Integer;
    InterruptEvery: Integer;
    { For the burst fields: wMaxPacketSize's low 11 bits, the endpoint
      context's Max Burst, SuperSpeed, and xHCI 1.0 or later. }
    MaximumPacket: LongWord;
    MaximumBurst: LongWord;
    IsSuperSpeed: Boolean;
    IsVersionOneOrLater: Boolean;
  end;

  TIsochronousStream = record
    Ring: ^TProducerRing;
    { The controller's DMA attributes. }
    Dma: PDmaAttributes;
    Routines: TIsochronousRoutines;
    Context: Pointer;
    Shape: TIsochronousShape;
    Streaming: Boolean;
    Tracking: TIsochronousTracking;
    { Packets queued since the stream was set up (for BEI). }
    Queued: QWord;
  end;

procedure InitializeIsochronousStream(out Stream: TIsochronousStream; var Ring: TProducerRing;
  Dma: PDmaAttributes; const Shape: TIsochronousShape; const Routines: TIsochronousRoutines; Context: Pointer);
{ Queues packets up to the limit (if streaming); True if it queued any
  (the caller rings the doorbell). }
function FillIsochronousStream(var Stream: TIsochronousStream): Boolean;
{ A transfer event for the stream's endpoint: the packets it accounts
  for are finished. Then the ring is filled again; True if the caller
  should ring the doorbell. }
function IsochronousEventArrived(var Stream: TIsochronousStream; const Event: TTrb): Boolean;
{ The endpoint was stopped (or its slot is gone): every packet in
  flight is finished as stopped. }
procedure FinishStoppedIsochronousStream(var Stream: TIsochronousStream);
{ The controller dropped what was queued (a reset, waking from suspend):
  forgotten, nobody told, and the stream stops. }
procedure ForgetIsochronousStream(var Stream: TIsochronousStream);
{ The stream is closed (after FinishStoppedIsochronousStream): its
  owner's routines and context are forgotten, so that nothing names a
  driver's module that may be unloaded. }
procedure ReleaseIsochronousStream(var Stream: TIsochronousStream);

implementation

uses
  Runtime.Memory,
  Memory.Layout;

const
  { Start the transfer descriptor as soon as possible. }
  TrbStartAsSoonAsPossible = LongWord(1) shl 31;
  { The event of this TRB raises no interrupt (isochronous and normal
    TRBs). }
  TrbBlockEventInterrupt = LongWord(1) shl 9;
  TrbBurstCountShift = 7;
  TrbLastBurstPacketCountShift = 16;

procedure InitializeIsochronousStream(out Stream: TIsochronousStream; var Ring: TProducerRing;
  Dma: PDmaAttributes; const Shape: TIsochronousShape; const Routines: TIsochronousRoutines; Context: Pointer);
begin
  ZeroMemory(@Stream, SizeOf(Stream));
  Stream.Ring := @Ring;
  Stream.Dma := Dma;
  Stream.Shape := Shape;
  if Stream.Shape.InterruptEvery < 1 then
    Stream.Shape.InterruptEvery := 1;
  Stream.Routines := Routines;
  Stream.Context := Context;
  ResetIsochronousTracking(Stream.Tracking, Shape.Limit);
end;

{ The bus address of a piece: an OUT piece's bytes written out of the
  caches first, an IN piece's (shared memory) left as they are. }
function PreparePiece(var Stream: TIsochronousStream; Physical, DeviceAddress: QWord; Length: LongWord): QWord;
begin
  if not Stream.Shape.IsInput and (Physical <> 0) then
    PrepareDmaToDevice(Stream.Dma^, PhysicalToVirtual(Physical), Length);
  Result := DeviceAddress;
end;

{ Puts Packet on the ring as one transfer descriptor; returns the TRB
  that ends it. }
function QueuePacket(var Stream: TIsochronousStream; const Packet: TIsochronousPacket): QWord;
var
  Piece: Integer;
  Control: LongWord;
  Total: LongWord;
  BurstCount: LongWord;
  LastBurstPacketCount: LongWord;
begin
  Result := 0;
  Total := 0;
  for Piece := 0 to Packet.PieceCount - 1 do
    Total := Total + Packet.Length[Piece];
  IsochronousBurstFields(Stream.Shape.IsSuperSpeed, Stream.Shape.IsVersionOneOrLater, Stream.Shape.MaximumPacket,
    Stream.Shape.MaximumBurst, Total, BurstCount, LastBurstPacketCount);
  for Piece := 0 to Packet.PieceCount - 1 do
  begin
    if Piece = 0 then
      Control := (TrbTypeIsochronous shl TrbTypeShift) or TrbStartAsSoonAsPossible or
        (BurstCount shl TrbBurstCountShift) or (LastBurstPacketCount shl TrbLastBurstPacketCountShift)
    else
      Control := TrbTypeNormal shl TrbTypeShift;
    if Stream.Shape.IsInput then
      Control := Control or TrbInterruptOnShortPacket;
    if Piece < Packet.PieceCount - 1 then
      Control := Control or TrbChain
    else
    begin
      Control := Control or TrbInterruptOnCompletion;
      if ((Stream.Queued + 1) mod QWord(Stream.Shape.InterruptEvery)) <> 0 then
        Control := Control or TrbBlockEventInterrupt;
    end;
    { TD Size 0: no packets follow this TRB's in the descriptor beyond
      what its own length says (the last TRB's is always 0). }
    Result := EnqueueTrb(Stream.Ring^, PreparePiece(Stream, Packet.Physical[Piece], Packet.DeviceAddress[Piece], Packet.Length[Piece]),
      Packet.Length[Piece], Control);
  end;
  Inc(Stream.Queued);
end;

function FillIsochronousStream(var Stream: TIsochronousStream): Boolean;
var
  Packet: TIsochronousPacket;
  Total: LongWord;
  Piece: Integer;
begin
  Result := False;
  while Stream.Streaming and IsochronousTrackingHasRoom(Stream.Tracking) do
  begin
    if not Stream.Routines.NextPacket(Stream.Context, Packet) or (Packet.PieceCount < 1) or
       (Packet.PieceCount > MaximumPacketPieces) or (Stream.Shape.IsInput and (Packet.PieceCount <> 1)) then
      Break;
    Total := 0;
    for Piece := 0 to Packet.PieceCount - 1 do
      Total := Total + Packet.Length[Piece];
    TrackIsochronousPacket(Stream.Tracking, QueuePacket(Stream, Packet), Packet.Tag, Total);
    Result := True;
  end;
end;

procedure PacketFinished(Context: Pointer; Tag: QWord; Status: TIsochronousPacketStatus; Length: LongWord);
var
  Stream: ^TIsochronousStream;
begin
  Stream := Context;
  Stream^.Routines.PacketDone(Stream^.Context, Tag, Status, Length);
end;

function IsochronousEventArrived(var Stream: TIsochronousStream; const Event: TTrb): Boolean;
begin
  RetireIsochronousPackets(Stream.Tracking, Event.Parameter, CompletionCode(Event), Event.Status and $FFFFFF,
    @PacketFinished, @Stream);
  Result := FillIsochronousStream(Stream);
end;

procedure FinishStoppedIsochronousStream(var Stream: TIsochronousStream);
begin
  Stream.Streaming := False;
  StopIsochronousPackets(Stream.Tracking, @PacketFinished, @Stream);
end;

procedure ReleaseIsochronousStream(var Stream: TIsochronousStream);
begin
  Stream.Streaming := False;
  ZeroMemory(@Stream.Routines, SizeOf(Stream.Routines));
  Stream.Context := nil;
end;

procedure ForgetIsochronousStream(var Stream: TIsochronousStream);
begin
  Stream.Streaming := False;
  ForgetIsochronousPackets(Stream.Tracking);
end;

end.
