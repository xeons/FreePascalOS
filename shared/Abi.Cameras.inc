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
  Cameras (/dev/camera0, /dev/camera1...; Io.Cameras). Included at the
  end of Abi.SystemCalls.inc. docs/architecture/cameras.md has the
  whole story.

  A camera offers modes: a format (CameraFormat*, a FourCC), a size and
  the frame intervals it can run at. Any number of programs may open a
  camera and ask about it; one at a time streams (the first to set a
  mode, until it closes; others get ErrorBusy).

  Requests (CallControlHandleWithData, the record named):
  - ControlCameraDescribe: TAbiCameraDescription.
  - ControlCameraGetMode: TAbiCameraMode, Index set by the caller
    (ErrorNotFound past the last).
  - ControlCameraSetMode: TAbiCameraStream, the mode and interval
    chosen going in, the stream coming out: the camera negotiates the mode
    (interval 0: the mode's default), and the kernel sets up
    BufferCount frame buffers of BufferBytes each. They map (CallMapHandle
    on the camera's handle) at offset 0, one after another, BufferBytes
    apart: MappingBytes in all. Not while streaming.
  - ControlCameraStart, ControlCameraStop (CallControlHandle): start and
    stop streaming (stopping also hands every buffer back).
  - ControlCameraWaitFrame: TAbiCameraFrame; TimeoutMilliseconds in
    (CameraWaitForever: no limit), the oldest filled frame out
    (ErrorTimedOut if none came by then). The
    buffer is the program's until it gives it back with
    ControlCameraReleaseFrame (CallControlHandle, the buffer's number);
    the camera fills the others meanwhile, and drops frames when the
    program holds them all.
  - ControlCameraGetControl, ControlCameraSetControl: TAbiCameraControl,
    Control set by the caller (CameraControl*): the value and, read,
    its range, step and default (ErrorUnsupported if the camera has no
    such control).
  - ControlCameraGetStatistics: TAbiCameraStatistics.
}

const
  CameraNameLength = 64;
  CameraMaximumIntervals = 16;
  CameraMaximumBuffers = 8;
  CameraWaitForever = $FFFFFFFF;

  ControlCameraDescribe = 700;
  ControlCameraGetMode = 701;
  ControlCameraSetMode = 702;
  ControlCameraStart = 703;
  ControlCameraStop = 704;
  ControlCameraWaitFrame = 705;
  ControlCameraReleaseFrame = 706;
  ControlCameraGetControl = 707;
  ControlCameraSetControl = 708;
  ControlCameraGetStatistics = 709;

  { Formats, by their FourCC. YUY2: 4:2:2, Y0 U Y1 V for each two
    pixels. NV12: 4:2:0, the Y plane then the interleaved U and V plane
    at half the height. MJPG: each frame a JPEG image (often without
    Huffman tables: the standard ones apply). }
  CameraFormatYuy2 = $32595559;
  CameraFormatNv12 = $3231564E;
  CameraFormatMjpeg = $47504A4D;
  CameraFormatH264 = $34363248;

  { TAbiCameraFrame.Flags. }
  { The frame is damaged: a packet of it was lost, the device said so,
    or an uncompressed frame did not come out at its size. }
  CameraFrameError = $01;
  { It did not fit in its buffer: the rest is missing. }
  CameraFrameTruncated = $02;
  { The device marked it a still image. }
  CameraFrameStillImage = $04;
  { PresentationTime is the device's time stamp. }
  CameraFrameHasTimeStamp = $08;

  { Controls (TAbiCameraControl.Control). }
  CameraControlBrightness = 1;
  CameraControlContrast = 2;
  CameraControlHue = 3;
  CameraControlSaturation = 4;
  CameraControlSharpness = 5;
  CameraControlGamma = 6;
  CameraControlGain = 7;
  { 0 off, 1 50 Hz, 2 60 Hz, 3 automatic. }
  CameraControlPowerLineFrequency = 8;
  CameraControlBacklightCompensation = 9;
  { 1: the camera sets the white balance; 0: the temperature below. }
  CameraControlWhiteBalanceAuto = 10;
  { Kelvin. }
  CameraControlWhiteBalanceTemperature = 11;
  { 1: the camera sets the exposure; 0: the time below. }
  CameraControlExposureAuto = 12;
  { In 100 us units. }
  CameraControlExposureTime = 13;
  CameraControlCount = 13;

  { TAbiCameraDescription.Kind. }
  CameraKindUsbVideo = 1;

type
  TAbiCameraDescription = record
    { CameraKind*. }
    Kind: LongWord;
    Vendor: Word;
    Product: Word;
    { The video class version (0100h, 0110h, 0150h). }
    Version: Word;
    Reserved: Word;
    ModeCount: LongWord;
    { Bit N set: control N (CameraControl*) is there. }
    Controls: LongWord;
    { 1 while some open streams it. }
    Streaming: LongWord;
    { Where it is ("Port 2-1"), ended by a zero. }
    Location: array[0..CameraNameLength - 1] of Char;
  end;

  TAbiCameraMode = record
    Index: LongWord;
    { CameraFormat*. }
    Format: LongWord;
    Width: LongWord;
    Height: LongWord;
    { The largest frame, in bytes (0: not known before negotiating). }
    MaximumFrameBytes: LongWord;
    { In 100 ns units (333333: 30 frames a second). }
    DefaultInterval: LongWord;
    { 1: Intervals holds the least, the most and the step; 0: a list
      of IntervalCount. }
    IntervalsAreRange: LongWord;
    IntervalCount: LongWord;
    Intervals: array[0..CameraMaximumIntervals - 1] of LongWord;
  end;

  { ControlCameraSetMode's record: the choice going in, the stream
    coming out. }
  TAbiCameraStream = record
    { In: the mode and the interval wanted (0: the default); out: as
      negotiated. }
    ModeIndex: LongWord;
    Interval: LongWord;
    { Out. }
    Format: LongWord;
    Width: LongWord;
    Height: LongWord;
    MaximumFrameBytes: LongWord;
    BufferCount: LongWord;
    BufferBytes: LongWord;
    MappingBytes: QWord;
  end;

  TAbiCameraFrame = record
    { In. }
    TimeoutMilliseconds: LongWord;
    { Out: which buffer, how much of it the frame takes, CameraFrame*
      flags. }
    Buffer: LongWord;
    BytesUsed: LongWord;
    Flags: LongWord;
    { Counts frames finished since streaming started (a gap: frames
      dropped). }
    Sequence: QWord;
    { When the kernel finished it, nanoseconds since boot (the monotonic
      clock). }
    Time: QWord;
    { The device's time stamp (in its clock's ticks). }
    PresentationTime: LongWord;
    Reserved: LongWord;
  end;

  TAbiCameraControl = record
    Control: LongWord;
    Reserved: LongWord;
    Value: LongInt;
    { Read back by ControlCameraGetControl. }
    Minimum: LongInt;
    Maximum: LongInt;
    Step: LongInt;
    DefaultValue: LongInt;
    Reserved2: LongInt;
  end;

  TAbiCameraStatistics = record
    Frames: QWord;
    BadFrames: QWord;
    DroppedFrames: QWord;
    InvalidPayloads: QWord;
    LostPackets: QWord;
    Packets: QWord;
    Bytes: QWord;
  end;
