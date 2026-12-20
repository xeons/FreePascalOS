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
  A USB video function's descriptors read (Drivers.UvcDescriptors), its
  probe and commit records and picture controls (Drivers.UvcControls),
  and the xHCI endpoint context its alternate settings get
  (Drivers.XhciContexts).

  The descriptors are a high speed webcam's, laid out as the UVC 1.1
  specification's example camera (its appendix: a camera terminal, a
  processing unit, an extension unit, a streaming output terminal; an
  input header, a YUY2 format with a discrete and a continuous frame,
  an MJPEG format, still image frames, colour matching) with the
  alternate settings webcams have: 128, 1024, 2 x 1024, 3 x 1024 and
  2 x 800 bytes a microframe. Then the same cut short at every length
  and randomly mutated, read from guarded buffers.
}
unit UvcDescriptorTests;

{$mode objfpc}
{$H+}

interface

procedure TestUvcDescriptors;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Drivers.UvcDescriptors,
  Drivers.UvcControls,
  Drivers.XhciContexts,
  Drivers.UsbTopology,
  CameraTestChecks;

const
  WebcamConfiguration =
    { Configuration, interface association. }
    '09 02 00 00 02 01 00 80 FA ' +
    '08 0B 00 02 0E 03 00 02 ' +
    { Video control interface and its header: UVC 1.10, 6 MHz clock,
      streaming interface 1. }
    '09 04 00 00 01 0E 01 00 02 ' +
    '0D 24 01 10 01 6A 00 80 8D 5B 00 01 01 ' +
    { Camera terminal 1: auto exposure mode and exposure time. }
    '12 24 02 01 01 02 00 00 00 00 00 00 00 00 03 0A 00 00 ' +
    { Processing unit 2 from 1: brightness to white balance temperature,
      backlight, gain, power line, white balance auto (177Fh). }
    '0C 24 05 02 01 00 40 02 7F 17 00 00 ' +
    { Extension unit 4 from 2: eight controls. }
    '1B 24 06 04 70 33 F0 28 11 63 2E 4A BA 2C 68 90 EB 33 40 16 08 01 02 02 FF 00 00 ' +
    { Output terminal 3 (streaming) from 4. }
    '09 24 03 03 01 01 00 04 00 ' +
    { The status interrupt endpoint and its class-specific part. }
    '07 05 83 03 20 00 06 ' +
    '05 25 03 20 00 ' +
    { Streaming interface 1, setting 0, and its input header: two
      formats, endpoint 81h, still method 2. }
    '09 04 01 00 00 0E 02 00 00 ' +
    '0F 24 01 02 00 01 81 00 03 02 01 00 01 00 00 ' +
    { YUY2, two frames. }
    '1B 24 04 01 02 59 55 59 32 00 00 10 00 80 00 00 AA 00 38 9B 71 10 01 00 00 00 00 ' +
    { 640 x 480: 30, 15 and 10 frames a second. }
    '26 24 05 01 00 80 02 E0 01 00 00 77 01 00 00 CA 08 00 60 09 00 15 16 05 00 03 15 16 05 00 2A 2C 0A 00 40 42 0F 00 ' +
    { 320 x 240: 30 down to 10, in steps. }
    '26 24 05 02 00 40 01 F0 00 00 00 77 01 00 00 CA 08 00 58 02 00 15 16 05 00 00 15 16 05 00 40 42 0F 00 15 16 05 00 ' +
    { MJPEG, one frame: 1280 x 720 at 30. }
    '0B 24 06 02 01 01 01 00 00 00 00 ' +
    '1E 24 07 01 00 00 05 D0 02 00 00 77 01 00 00 CA 08 00 20 1C 00 15 16 05 00 01 15 16 05 00 ' +
    { Still image frames: 640 x 480, 320 x 240. }
    '0E 24 03 00 02 80 02 E0 01 40 01 F0 00 00 ' +
    { Colour matching. }
    '06 24 0D 01 01 04 ' +
    { Settings 1-5: 128, 1024, 2 x 1024, 3 x 1024, 2 x 800 bytes. }
    '09 04 01 01 01 0E 02 00 00 07 05 81 05 80 00 01 ' +
    '09 04 01 02 01 0E 02 00 00 07 05 81 05 00 04 01 ' +
    '09 04 01 03 01 0E 02 00 00 07 05 81 05 00 0C 01 ' +
    '09 04 01 04 01 0E 02 00 00 07 05 81 05 00 14 01 ' +
    '09 04 01 05 01 0E 02 00 00 07 05 81 05 20 0B 01';

procedure TestWebcam;
var
  Bytes: TBytes;
  Video: TUvcFunction;
  Index: Integer;
begin
  Bytes := HexBytes(WebcamConfiguration);
  Check(ParseUvcFunction(GuardedCopy(@Bytes[0], Length(Bytes)), Length(Bytes), 0, Video), 'the webcam is read');
  CheckNumber(Video.Version, $0110, 'bcdUVC');
  CheckNumber(Video.ClockFrequency, 6000000, 'the clock');
  CheckNumber(Video.StreamingInterface, 1, 'the streaming interface');
  CheckNumber(Video.CameraTerminalId, 1, 'the camera terminal');
  CheckNumber(Video.CameraControls, $0A, 'the camera''s controls');
  CheckNumber(Video.ProcessingUnitId, 2, 'the processing unit');
  CheckNumber(Video.ProcessingControls, $177F, 'the processing unit''s controls');
  CheckNumber(Video.OutputTerminalId, 3, 'the output terminal');
  CheckNumber(Video.ExtensionUnitCount, 1, 'extension units');
  CheckNumber(Video.ExtensionUnits[0].Id, 4, 'the extension unit');
  CheckNumber(Video.ExtensionUnits[0].ControlCount, 8, 'its controls');
  CheckNumber(Video.StatusEndpoint, $83, 'the status endpoint');
  CheckNumber(Video.StreamingEndpoint, $81, 'the streaming endpoint');
  CheckNumber(Video.StillCaptureMethod, 2, 'the still method');
  CheckNumber(Video.StillSizeCount, 2, 'still sizes');
  CheckNumber(Video.StillWidths[1], 320, 'the second still width');
  Check(not Video.StreamsByBulk, 'isochronous streaming');
  CheckNumber(Video.LeftOut, 0, 'descriptors left out');
  CheckNumber(Video.FormatCount, 2, 'formats');
  CheckNumber(Video.Formats[0].FourCc, UvcFourCcYuy2, 'the first format is YUY2');
  CheckNumber(Video.Formats[0].BitsPerPixel, 16, 'YUY2 bits per pixel');
  CheckNumber(Video.Formats[0].FrameCount, 2, 'YUY2 frames');
  Check(Video.Formats[1].Kind = UvcFormatMjpeg, 'the second format is MJPEG');
  CheckNumber(Video.Formats[1].FourCc, UvcFourCcMjpeg, 'MJPEG''s FourCC');
  CheckNumber(Video.Formats[1].FirstFrame, 2, 'MJPEG''s first frame');
  CheckNumber(Video.FrameCount, 3, 'frames');
  CheckNumber(Video.Frames[0].Width, 640, '640 wide');
  CheckNumber(Video.Frames[0].Height, 480, '480 high');
  CheckNumber(Video.Frames[0].MaximumFrameBytes, 614400, 'the largest YUY2 frame');
  CheckNumber(Video.Frames[0].DefaultInterval, 333333, 'the default interval');
  Check(not Video.Frames[0].IsContinuous, 'a list of intervals');
  CheckNumber(Video.Frames[0].IntervalCount, 3, 'three intervals');
  CheckNumber(Video.Frames[0].Intervals[2], 1000000, 'the slowest');
  Check(Video.Frames[1].IsContinuous, 'a range of intervals');
  CheckNumber(Video.Frames[1].Intervals[2], 333333, 'the step');
  CheckNumber(Video.Frames[2].FormatIndex, 2, 'the MJPEG frame''s format');
  CheckNumber(Video.Frames[2].Width, 1280, 'MJPEG 1280 wide');
  CheckNumber(Video.Frames[2].MaximumFrameBytes, 1843200, 'the largest MJPEG frame');
  CheckNumber(FindUvcFormat(Video, 2), 1, 'format 2 found');
  CheckNumber(FindUvcFormat(Video, 9), -1, 'no format 9');
  CheckNumber(FindUvcFrame(Video, 1, 2), 1, 'YUY2 frame 2 found');
  CheckNumber(FindUvcFrame(Video, 2, 2), -1, 'no MJPEG frame 2');
  CheckNumber(NearestUvcInterval(Video.Frames[0], 0), 333333, 'the default when none is asked');
  CheckNumber(NearestUvcInterval(Video.Frames[0], 700000), 666666, 'the nearest listed interval');
  CheckNumber(NearestUvcInterval(Video.Frames[1], 600000), 666666, 'the nearest step of the range');
  CheckNumber(NearestUvcInterval(Video.Frames[1], 5000000), 1000000, 'the range''s slowest');
  CheckNumber(NearestUvcInterval(Video.Frames[1], 1), 333333, 'the range''s fastest');

  CheckNumber(Video.AlternateCount, 5, 'alternate settings');
  CheckNumber(UvcAlternateBandwidth(Video.Alternates[0], False), 128, 'setting 1''s bandwidth');
  CheckNumber(UvcAlternateBandwidth(Video.Alternates[2], False), 2048, 'two transactions of 1024');
  CheckNumber(UvcAlternateBandwidth(Video.Alternates[3], False), 3072, 'three transactions of 1024');
  CheckNumber(UvcAlternateBandwidth(Video.Alternates[4], False), 1600, 'two transactions of 800');
  Check(ChooseUvcAlternate(Video, 1000, False, Index) and (Video.Alternates[Index].Setting = 2),
    '1000 bytes take setting 2');
  Check(ChooseUvcAlternate(Video, 1500, False, Index) and (Video.Alternates[Index].Setting = 5),
    '1500 bytes take setting 5 (1600), not 3 (2048)');
  Check(ChooseUvcAlternate(Video, 3072, False, Index) and (Video.Alternates[Index].Setting = 4),
    '3072 bytes take setting 4');
  Check(ChooseUvcAlternate(Video, 0, False, Index) and (Video.Alternates[Index].Setting = 1),
    'nothing at all takes the smallest');
  Check(not ChooseUvcAlternate(Video, 3073, False, Index), 'more than any setting carries is refused');

  { The controls it has. }
  CheckNumber(UvcControlMask(Video), (1 shl CameraControlBrightness) or (1 shl CameraControlContrast) or
    (1 shl CameraControlHue) or (1 shl CameraControlSaturation) or (1 shl CameraControlSharpness) or
    (1 shl CameraControlGamma) or (1 shl CameraControlGain) or (1 shl CameraControlPowerLineFrequency) or
    (1 shl CameraControlBacklightCompensation) or (1 shl CameraControlWhiteBalanceAuto) or
    (1 shl CameraControlWhiteBalanceTemperature) or (1 shl CameraControlExposureAuto) or
    (1 shl CameraControlExposureTime), 'the control mask');
end;

{ The endpoint contexts the alternate settings get: the right setting's
  wMaxPacketSize though all share endpoint 81h with 1024 in the low
  bits. }
procedure TestEndpointContexts;
var
  Bytes: TBytes;
  Shape: TXhciEndpointShape;
  Settings: TXhciEndpointSettings;
begin
  Bytes := HexBytes(WebcamConfiguration);
  Check(FindXhciEndpointShape(@Bytes[0], Length(Bytes), $81, $1400, Shape), 'setting 4''s endpoint found');
  CheckNumber(Shape.RawMaximumPacket, $1400, 'its raw packet size');
  XhciEndpointSettings(UsbSpeedHigh, XhciEndpointIsochronousIn, Shape, 1, False, Settings);
  CheckNumber(Settings.MaximumPacket, 1024, 'its packet size');
  CheckNumber(Settings.MaximumBurst, 2, 'three transactions a microframe');
  CheckNumber(Settings.MaximumEsitPayload, 3072, 'its payload per interval');
  CheckNumber(Settings.IntervalExponent, 0, 'every microframe');
  CheckNumber(Settings.ErrorCount, 0, 'no retries');
  Check(FindXhciEndpointShape(@Bytes[0], Length(Bytes), $81, $0C00, Shape), 'setting 3''s endpoint found');
  CheckNumber(Shape.RawMaximumPacket, $0C00, 'two transactions');
  Check(FindXhciEndpointShape(@Bytes[0], Length(Bytes), $81, $0400, Shape), 'setting 2''s endpoint found');
  CheckNumber(Shape.RawMaximumPacket, $0400, 'one transaction (not the first with 1024 in its low bits)');
end;

procedure TestStreamingControls;
var
  Control, Back, Asked: TUvcStreamingControl;
  Data: array[0..47] of Byte;
begin
  CheckNumber(UvcStreamingControlLength($0100), 26, 'UVC 1.0''s probe');
  CheckNumber(UvcStreamingControlLength($0110), 34, 'UVC 1.1''s probe');
  CheckNumber(UvcStreamingControlLength($0150), 48, 'UVC 1.5''s probe');
  PrepareUvcProbe(2, 1, 333333, Control);
  Control.MaximumFrameBytes := 1843200;
  Control.MaximumPayloadBytes := 3072;
  Control.ClockFrequency := 6000000;
  Control.MaximumVersion := 2;
  FillChar(Data, SizeOf(Data), $EE);
  EncodeUvcStreamingControl(Control, @Data[0], 34);
  CheckNumber(Data[0], 1, 'bmHint''s low byte');
  CheckNumber(Data[2], 2, 'bFormatIndex');
  CheckNumber(Data[3], 1, 'bFrameIndex');
  CheckNumber(Data[4] or (Data[5] shl 8) or (Data[6] shl 16), 333333, 'dwFrameInterval');
  CheckNumber(Data[22] or (Data[23] shl 8), 3072, 'dwMaxPayloadTransferSize');
  CheckNumber(Data[33], 2, 'bMaxVersion');
  CheckNumber(Data[34], $EE, 'nothing past 34 bytes');
  DecodeUvcStreamingControl(@Data[0], 34, Back);
  CheckNumber(Back.MaximumFrameBytes, 1843200, 'dwMaxVideoFrameSize back');
  CheckNumber(Back.ClockFrequency, 6000000, 'dwClockFrequency back');
  DecodeUvcStreamingControl(@Data[0], 26, Back);
  CheckNumber(Back.ClockFrequency, 0, 'UVC 1.0 has no clock field');
  PrepareUvcProbe(2, 1, 333333, Asked);
  Check(UvcProbeIsUsable(Asked, Control), 'the answer fits the question');
  Back := Control;
  Back.FrameIndex := 3;
  Check(not UvcProbeIsUsable(Asked, Back), 'another frame is not what was asked');
  Back := Control;
  Back.MaximumPayloadBytes := 0;
  Check(not UvcProbeIsUsable(Asked, Back), 'no payload size is unusable');
end;

procedure TestPictureControls;
var
  Bytes: TBytes;
  Video: TUvcFunction;
  Info: TUvcControlInfo;
  Data: array[0..3] of Byte;
begin
  Bytes := HexBytes(WebcamConfiguration);
  ParseUvcFunction(@Bytes[0], Length(Bytes), 0, Video);
  Check(FindUvcControl(CameraControlBrightness, Info), 'brightness maps');
  Check(UvcControlPresent(Video, Info), 'brightness is there');
  CheckNumber(Info.Selector, 2, 'PU_BRIGHTNESS_CONTROL');
  CheckNumber(UvcControlIndex(Video, Info), $0200, 'wIndex: unit 2, interface 0');
  Check(FindUvcControl(CameraControlExposureTime, Info), 'exposure time maps');
  CheckNumber(Info.Selector, 4, 'CT_EXPOSURE_TIME_ABSOLUTE_CONTROL');
  CheckNumber(Info.Size, 4, 'four bytes');
  CheckNumber(UvcControlIndex(Video, Info), $0100, 'wIndex: terminal 1');
  Check(UvcControlPresent(Video, Info), 'exposure time is there');
  Check(not FindUvcControl(99, Info), 'no control 99');
  Data[0] := $C0;
  Data[1] := $FF;
  CheckNumber(DecodeUvcControlValue(@Data[0], 2, True), -64, 'a signed brightness');
  CheckNumber(DecodeUvcControlValue(@Data[0], 2, False), $FFC0, 'an unsigned one');
  EncodeUvcControlValue(-2, 2, @Data[0]);
  CheckNumber(Data[0], $FE, 'encoded low byte');
  CheckNumber(Data[1], $FF, 'encoded high byte');
  CheckNumber(UvcExposureModeFor(True, $09), UvcExposureAperturePriority, 'auto: aperture priority if offered');
  CheckNumber(UvcExposureModeFor(True, $03), UvcExposureAuto, 'auto: plain auto otherwise');
  CheckNumber(UvcExposureModeFor(False, $09), UvcExposureManual, 'manual');
  Check(UvcExposureModeIsAuto(8) and UvcExposureModeIsAuto(2) and not UvcExposureModeIsAuto(1) and
    not UvcExposureModeIsAuto(4), 'which modes are auto');
end;

{ Cut short at every length and mutated: nothing read past the end,
  nothing out of bounds. }
procedure TestHostileDescriptors;
var
  Bytes: TBytes;
  Mutated: TBytes;
  Video: TUvcFunction;
  Cut: Integer;
  Round: Integer;
  Changes: Integer;
  Index: Integer;
  Alternate: Integer;
begin
  Bytes := HexBytes(WebcamConfiguration);
  for Cut := 0 to Length(Bytes) do
  begin
    ParseUvcFunction(GuardedCopy(@Bytes[0], Cut), Cut, 0, Video);
    Check((Video.FormatCount <= UvcMaximumFormats) and (Video.FrameCount <= UvcMaximumFrames) and
      (Video.AlternateCount <= UvcMaximumAlternates), 'bounded at length ' + IntToStr(Cut));
  end;
  RandSeed := 20261219;
  for Round := 1 to 20000 do
  begin
    Mutated := Copy(Bytes);
    for Changes := 1 to 1 + Random(4) do
      Mutated[Random(Length(Mutated))] := Random(256);
    if ParseUvcFunction(GuardedCopy(@Mutated[0], Length(Mutated)), Length(Mutated), 0, Video) then
    begin
      for Index := 0 to Video.FrameCount - 1 do
        Check(Video.Frames[Index].IntervalCount <= UvcMaximumIntervals, 'intervals bounded');
      for Index := 0 to Video.FormatCount - 1 do
        Check(Video.Formats[Index].FirstFrame + Video.Formats[Index].FrameCount <= Video.FrameCount,
          'a format''s frames are in the list');
      ChooseUvcAlternate(Video, Random(4000), False, Alternate);
    end;
  end;
end;

procedure TestUvcDescriptors;
begin
  TestWebcam;
  TestEndpointContexts;
  TestStreamingControls;
  TestPictureControls;
  TestHostileDescriptors;
end;

end.
