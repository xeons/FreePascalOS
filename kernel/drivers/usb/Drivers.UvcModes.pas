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
  What both builds of the USB video driver decide the same way (the
  kernel's, Drivers.UsbVideo*, and the user-mode one, userland/lib/
  drivers/usb-video: docs/architecture/driver-framework-user-mode-u2.md):

    - ListUvcModes: the camera's modes (Io.Cameras' TAbiCameraMode),
      every frame of its uncompressed and MJPEG formats, and which UVC
      frame each is;
    - SettleUvcFrameBytes: the buffer a negotiated frame needs, as Linux
      takes it (the device's dwMaxVideoFrameSize, else the descriptor's;
      for an uncompressed frame never under the image's size);
    - ChooseUvcStreamingAlternate: the alternate setting to stream with
      (the least that carries the bytes asked for; else the largest, as
      some cameras ask for more than they use);
    - UvcCameraFrameFlags: a frame's flags for Io.Cameras.

  Plain Pascal (make camera-test).
}
unit Drivers.UvcModes;

{$mode objfpc}
{$pointermath on}

interface

uses
  Abi.SystemCalls,
  Drivers.UvcDescriptors,
  Drivers.UvcControls;

const
  UvcMaximumModes = 64;

type
  TUvcModeFrames = array[0..UvcMaximumModes - 1] of Integer;
  PUvcCameraMode = ^TAbiCameraMode;

{ Fills Modes (up to MaximumModes) and, for each, its frame's index in
  Video.Frames; the number of modes. }
function ListUvcModes(constref Video: TUvcFunction; Modes: PUvcCameraMode; MaximumModes: Integer;
  out ModeFrames: TUvcModeFrames): Integer;
{ The bytes an uncompressed frame of Video.Frames[FrameIndex] takes (0
  for MJPEG and the like). }
function UvcUncompressedFrameBytes(constref Video: TUvcFunction; FrameIndex: Integer): LongWord;
{ After a probe answered Answer for Video.Frames[FrameIndex] (asked as
  Asked): its MaximumFrameBytes and FrameInterval settled; the frame's
  buffer size, and ExpectedBytes, what an uncompressed frame must have
  (0: any). }
function SettleUvcFrameBytes(constref Video: TUvcFunction; FrameIndex: Integer; constref Asked: TUvcStreamingControl;
  var Answer: TUvcStreamingControl; out ExpectedBytes: LongWord): LongWord;
{ The alternate setting (Video.Alternates' index) for a stream of
  PayloadBytes an interval; Fallback: none carries it, the largest was
  chosen. False if there is no alternate setting. }
function ChooseUvcStreamingAlternate(constref Video: TUvcFunction; PayloadBytes: LongWord; IsSuperSpeed: Boolean;
  out AlternateIndex: Integer; out Fallback: Boolean): Boolean;
{ Drivers.UvcPayload's frame flags as CameraFrame* flags. }
function UvcCameraFrameFlags(Flags: LongWord): LongWord;

implementation

uses
  Runtime.Memory,
  Drivers.UvcPayload;

function ListUvcModes(constref Video: TUvcFunction; Modes: PUvcCameraMode; MaximumModes: Integer;
  out ModeFrames: TUvcModeFrames): Integer;
var
  FormatIndex: Integer;
  FrameIndex: Integer;
  Format: ^TUvcFormat;
  Frame: ^TUvcFrame;
  Mode: PUvcCameraMode;
  Count: Integer;
  Index: Integer;
begin
  Result := 0;
  FillMemory(@ModeFrames[0], SizeOf(ModeFrames), 0);
  if MaximumModes > UvcMaximumModes then
    MaximumModes := UvcMaximumModes;
  for FormatIndex := 0 to Video.FormatCount - 1 do
  begin
    Format := @Video.Formats[FormatIndex];
    if (Format^.Kind = UvcFormatFrameBased) or (Format^.FourCc = 0) then
      Continue;
    for FrameIndex := Format^.FirstFrame to Format^.FirstFrame + Format^.FrameCount - 1 do
    begin
      if Result = MaximumModes then
        Exit;
      Frame := @Video.Frames[FrameIndex];
      Mode := Modes + Result;
      FillMemory(Mode, SizeOf(Mode^), 0);
      Mode^.Index := LongWord(Result);
      Mode^.Format := Format^.FourCc;
      Mode^.Width := Frame^.Width;
      Mode^.Height := Frame^.Height;
      Mode^.MaximumFrameBytes := Frame^.MaximumFrameBytes;
      Mode^.DefaultInterval := Frame^.DefaultInterval;
      Mode^.IntervalsAreRange := Ord(Frame^.IsContinuous);
      Count := Frame^.IntervalCount;
      if Count > CameraMaximumIntervals then
        Count := CameraMaximumIntervals;
      Mode^.IntervalCount := LongWord(Count);
      for Index := 0 to Count - 1 do
        Mode^.Intervals[Index] := Frame^.Intervals[Index];
      ModeFrames[Result] := FrameIndex;
      Inc(Result);
    end;
  end;
end;

function UvcUncompressedFrameBytes(constref Video: TUvcFunction; FrameIndex: Integer): LongWord;
var
  Format: Integer;
begin
  Result := 0;
  if (FrameIndex < 0) or (FrameIndex >= Video.FrameCount) then
    Exit;
  Format := FindUvcFormat(Video, Video.Frames[FrameIndex].FormatIndex);
  if (Format < 0) or (Video.Formats[Format].Kind <> UvcFormatUncompressed) then
    Exit;
  Result := LongWord(Video.Frames[FrameIndex].Width) * Video.Frames[FrameIndex].Height *
    Video.Formats[Format].BitsPerPixel div 8;
end;

function SettleUvcFrameBytes(constref Video: TUvcFunction; FrameIndex: Integer; constref Asked: TUvcStreamingControl;
  var Answer: TUvcStreamingControl; out ExpectedBytes: LongWord): LongWord;
begin
  Result := Answer.MaximumFrameBytes;
  if Result = 0 then
    Result := Video.Frames[FrameIndex].MaximumFrameBytes;
  ExpectedBytes := UvcUncompressedFrameBytes(Video, FrameIndex);
  if Result < ExpectedBytes then
    Result := ExpectedBytes;
  if Result = 0 then
    Result := LongWord(Video.Frames[FrameIndex].Width) * Video.Frames[FrameIndex].Height * 2;
  Answer.MaximumFrameBytes := Result;
  if Answer.FrameInterval = 0 then
    Answer.FrameInterval := Asked.FrameInterval;
end;

function ChooseUvcStreamingAlternate(constref Video: TUvcFunction; PayloadBytes: LongWord; IsSuperSpeed: Boolean;
  out AlternateIndex: Integer; out Fallback: Boolean): Boolean;
var
  Index: Integer;
begin
  Fallback := False;
  AlternateIndex := -1;
  if ChooseUvcAlternate(Video, PayloadBytes, IsSuperSpeed, AlternateIndex) then
    Exit(True);
  if Video.AlternateCount = 0 then
    Exit(False);
  AlternateIndex := 0;
  for Index := 1 to Video.AlternateCount - 1 do
    if UvcAlternateBandwidth(Video.Alternates[Index], IsSuperSpeed) >
       UvcAlternateBandwidth(Video.Alternates[AlternateIndex], IsSuperSpeed) then
      AlternateIndex := Index;
  Fallback := True;
  Result := True;
end;

function UvcCameraFrameFlags(Flags: LongWord): LongWord;
begin
  Result := 0;
  if (Flags and UvcFrameError) <> 0 then
    Result := Result or CameraFrameError;
  if (Flags and UvcFrameTruncated) <> 0 then
    Result := Result or CameraFrameTruncated;
  if (Flags and UvcFrameStillImage) <> 0 then
    Result := Result or CameraFrameStillImage;
  if (Flags and UvcFrameHasTimeStamp) <> 0 then
    Result := Result or CameraFrameHasTimeStamp;
end;

end.
