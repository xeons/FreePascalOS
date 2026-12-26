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
  A USB video camera as the driver keeps it (Drivers.UsbVideo takes the
  device, Drivers.UsbVideoStream streams, Drivers.UsbVideoControls sets
  its picture), and the class requests they all make.
}
unit Drivers.UsbVideoDevice;

{$mode objfpc}

interface

uses
  Io.Dma,
  Io.Cameras,
  Kernel.Mutex,
  Drivers.UsbCore,
  Drivers.UvcDescriptors,
  Drivers.UvcControls,
  Drivers.UvcPayload,
  Drivers.UvcModes;

const
  { Packets kept queued (12 ms at high speed, as Linux's five URBs of
    32 packets keep about 20) and how often one interrupts (every
    millisecond). }
  UsbVideoPacketsInFlight = 96;
  UsbVideoInterruptEvery = 8;
  { The packet buffers come in pages; a packet larger than a page (a
    SuperSpeed camera bursting) is not supported. }
  UsbVideoPageBytes = 4096;
  UsbVideoMaximumPages = UsbVideoPacketsInFlight;

type
  PUsbVideo = ^TUsbVideo;
  TUsbVideo = record
    Device: PUsbDevice;
    Video: TUvcFunction;
    Camera: TCamera;
    { The frame (Video.Frames) of each camera mode. }
    ModeFrames: TUvcModeFrames;
    { Held while starting, stopping, negotiating and setting controls
      (the camera framework already serialises its own requests; this
      also keeps out the removal and resume handlers). }
    Lock: TMutex;
    Gone: Boolean;

    { What was negotiated (Configure) and is streamed. }
    Configured: Boolean;
    ModeIndex: Integer;
    Committed: TUvcStreamingControl;
    AlternateIndex: Integer;
    Streaming: Boolean;
    ExpectedBytes: LongWord;

    { The packet buffers: UsbVideoPacketsInFlight slots of SlotBytes
      (PacketBytes, a service interval's, rounded up), SlotsPerPage to a
      page. NextSlot: the next to queue. }
    Pages: array[0..UsbVideoMaximumPages - 1] of TDmaBuffer;
    PageCount: Integer;
    PacketBytes: LongWord;
    SlotBytes: LongWord;
    SlotsPerPage: LongWord;
    NextSlot: LongWord;
    Assembler: TUvcFrameAssembler;
    Packets: QWord;
    Bytes: QWord;
    { When the packet being taken finished (microseconds): a frame it
      ends is measured from it (the "usb-video" kernel-mode latency
      path, as the user-mode build's). }
    PacketStamp: QWord;
  end;

var
  UsbVideoLatencyPath: LongInt = -1;

const
  { bmRequestType of class requests to the control and streaming
    interfaces. }
  UsbVideoClassToInterface = $21;
  UsbVideoClassFromInterface = $A1;
  UsbVideoStandardToInterface = $01;
  UsbVideoRequestSetInterface = 11;

implementation

end.
