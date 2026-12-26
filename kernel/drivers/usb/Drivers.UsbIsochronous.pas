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
  The host controller independent part of isochronous streams: the
  packets a class driver feeds a stream with and how each finished.
  Every host controller driver (xHCI: Drivers.XhciIsochronous; EHCI:
  Drivers.EhciIsochronous) queues TIsochronousPacket records it gets
  from TIsochronousRoutines.NextPacket and tells PacketDone how each
  ended, oldest first, as Linux's usb_submit_urb and the URB's
  completion with its iso_frame_desc statuses.

  Plain Pascal: the host tests use it.
}
unit Drivers.UsbIsochronous;

{$mode objfpc}

interface

const
  { An audio output's packets in flight (one a millisecond). }
  PacketsInFlight = 24;
  MaximumPacketPieces = 2;
  { The most packets a stream keeps queued (its Limit). }
  MaximumIsochronousPackets = 128;

type
  TIsochronousPacketStatus = (
    { Moved (IN: arrived, maybe short). }
    IsochronousPacketDone,
    { The controller could not serve it in its interval (nothing moved;
      xHCI's missed service, EHCI's split transaction that missed its
      microframe). }
    IsochronousPacketMissed,
    { An error (babble, a transaction error, a buffer error). }
    IsochronousPacketFailed,
    { Its stream was stopped while it was queued. }
    IsochronousPacketStopped);

  TIsochronousPacketFinished = procedure(Context: Pointer; Tag: QWord; Status: TIsochronousPacketStatus;
    Length: LongWord);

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

implementation

end.
