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
  A USB video function (USB Video Class 1.0, 1.1 and 1.5) as its
  descriptors describe it, read from the configuration descriptor.

  The video control interface (class 0Eh, subclass 01h) carries the
  class-specific descriptors of the function's topology (UVC 1.5
  section 3.7): the header (the class version, the clock, the streaming
  interfaces it owns), the input terminals (a camera: its controls in
  bmControls), output terminals, selector, processing (brightness,
  contrast, white balance...), extension and encoding units. The first
  streaming interface the header names (subclass 02h) carries the input
  header (its endpoint, still image method), then each format
  (uncompressed with a GUID: YUY2, NV12...; MJPEG; frame based: H.264)
  followed by its frames (a size, the largest frame, the default
  interval and the intervals offered, as a list or a range), still image
  frames and colour matching. Its alternate settings past 0 each have
  an isochronous IN endpoint whose size says the bandwidth it reserves.

  Everything comes from the device, which may be broken or hostile:
  every descriptor is checked against its own length and the
  configuration's, counts are bounded by the arrays here, and what does
  not fit is left out (and counted) rather than read past.

  Plain Pascal: the host test (tools/CameraTest) reads the UVC
  specification's example descriptors and the shapes of real cameras
  with it.
}
unit Drivers.UvcDescriptors;

{$mode objfpc}
{$pointermath on}

interface

const
  UvcClassVideo = $0E;
  UvcSubclassControl = $01;
  UvcSubclassStreaming = $02;

  UvcMaximumFormats = 8;
  UvcMaximumFrames = 64;
  UvcMaximumIntervals = 16;
  UvcMaximumAlternates = 16;
  UvcMaximumExtensionUnits = 4;
  UvcMaximumStillSizes = 16;

  { Formats by the first four bytes of their GUID (or the MJPEG
    descriptor's own kind), as FourCC codes. }
  UvcFourCcYuy2 = $32595559;
  UvcFourCcNv12 = $3231564E;
  UvcFourCcMjpeg = $47504A4D;
  UvcFourCcH264 = $34363248;

  { Terminal types. }
  UvcTerminalCamera = $0201;
  UvcTerminalStreaming = $0101;

  { Processing unit bmControls bits (UVC 1.5 table 3-8). }
  UvcProcessingBrightness = 0;
  UvcProcessingContrast = 1;
  UvcProcessingHue = 2;
  UvcProcessingSaturation = 3;
  UvcProcessingSharpness = 4;
  UvcProcessingGamma = 5;
  UvcProcessingWhiteBalanceTemperature = 6;
  UvcProcessingBacklightCompensation = 8;
  UvcProcessingGain = 9;
  UvcProcessingPowerLineFrequency = 10;
  UvcProcessingWhiteBalanceTemperatureAuto = 12;

  { Camera terminal bmControls bits (UVC 1.5 table 3-6). }
  UvcCameraAutoExposureMode = 1;
  UvcCameraAutoExposurePriority = 2;
  UvcCameraExposureTimeAbsolute = 3;

type
  TUvcFormatKind = (UvcFormatUncompressed, UvcFormatMjpeg, UvcFormatFrameBased);

  TUvcFormat = record
    { bFormatIndex, as the probe and commit controls name it. }
    Index: Byte;
    Kind: TUvcFormatKind;
    FourCc: LongWord;
    Guid: array[0..15] of Byte;
    BitsPerPixel: Byte;
    DefaultFrameIndex: Byte;
    { Its frames: Frames[FirstFrame .. FirstFrame + FrameCount - 1]. }
    FirstFrame: Integer;
    FrameCount: Integer;
  end;

  TUvcFrame = record
    { The format's bFormatIndex and the frame's bFrameIndex. }
    FormatIndex: Byte;
    Index: Byte;
    Width: Word;
    Height: Word;
    { dwMaxVideoFrameBufferSize (0 for frame-based formats: the probe
      says). }
    MaximumFrameBytes: LongWord;
    { In 100 ns units. }
    DefaultInterval: LongWord;
    { Intervals: a list (IsContinuous False), or the least, the most and
      the step (True). }
    IsContinuous: Boolean;
    IntervalCount: Integer;
    Intervals: array[0..UvcMaximumIntervals - 1] of LongWord;
  end;

  TUvcAlternate = record
    Setting: Byte;
    Endpoint: Byte;
    { wMaxPacketSize as it is (bits 11-12: high speed transactions). }
    RawMaximumPacket: Word;
    Interval: Byte;
    { A SuperSpeed endpoint companion's wBytesPerInterval (0: none). }
    CompanionBytes: Word;
  end;

  TUvcExtensionUnit = record
    Id: Byte;
    Guid: array[0..15] of Byte;
    ControlCount: Byte;
  end;

  TUvcFunction = record
    { bcdUVC: 0100h, 0110h, 0150h. }
    Version: Word;
    ClockFrequency: LongWord;
    ControlInterface: Byte;
    { The streaming interfaces the header names (only the first is
      read further). }
    StreamingInterfaceCount: Integer;
    StreamingInterface: Byte;
    { The video control interface's interrupt endpoint (0: none). }
    StatusEndpoint: Byte;
    { The camera terminal (0: none) and its controls. }
    CameraTerminalId: Byte;
    CameraControls: LongWord;
    { The processing unit (0: none) and its controls. }
    ProcessingUnitId: Byte;
    ProcessingControls: LongWord;
    OutputTerminalId: Byte;
    SelectorUnitId: Byte;
    EncodingUnitId: Byte;
    ExtensionUnitCount: Integer;
    ExtensionUnits: array[0..UvcMaximumExtensionUnits - 1] of TUvcExtensionUnit;
    { The streaming interface's input header. }
    HasInputHeader: Boolean;
    StreamingEndpoint: Byte;
    StillCaptureMethod: Byte;
    StillSizeCount: Integer;
    StillWidths: array[0..UvcMaximumStillSizes - 1] of Word;
    StillHeights: array[0..UvcMaximumStillSizes - 1] of Word;
    FormatCount: Integer;
    Formats: array[0..UvcMaximumFormats - 1] of TUvcFormat;
    FrameCount: Integer;
    Frames: array[0..UvcMaximumFrames - 1] of TUvcFrame;
    AlternateCount: Integer;
    Alternates: array[0..UvcMaximumAlternates - 1] of TUvcAlternate;
    { Setting 0 has a bulk endpoint: the function streams by bulk
      transfers, not isochronous ones. }
    StreamsByBulk: Boolean;
    { Descriptors left out: formats, frames, intervals, alternates past
      the arrays; descriptors too short for their kind. }
    LeftOut: Integer;
  end;

{ Reads the video function whose control interface is ControlInterface
  from the configuration descriptor (Length bytes). False if there is
  no video control header or no streaming interface with a format. }
function ParseUvcFunction(Configuration: PByte; Length: LongWord; ControlInterface: Byte;
  out Video: TUvcFunction): Boolean;
{ The bytes an alternate setting's endpoint moves per service interval:
  wBytesPerInterval on SuperSpeed, the packet size times the
  transactions (wMaxPacketSize bits 11-12) on high speed, the packet
  size below. }
function UvcAlternateBandwidth(constref Alternate: TUvcAlternate; IsSuperSpeed: Boolean): LongWord;
{ The alternate setting to stream with: the one with the least
  bandwidth that still carries Bandwidth bytes an interval (the probe's
  dwMaxPayloadTransferSize), as Linux's uvc_video_init does. False if
  none does. }
function ChooseUvcAlternate(constref Video: TUvcFunction; Bandwidth: LongWord; IsSuperSpeed: Boolean;
  out AlternateIndex: Integer): Boolean;
{ The format with bFormatIndex Index, or -1. }
function FindUvcFormat(constref Video: TUvcFunction; Index: Byte): Integer;
{ The frame of format FormatIndex with bFrameIndex FrameIndex, or -1. }
function FindUvcFrame(constref Video: TUvcFunction; FormatIndex, FrameIndex: Byte): Integer;
{ The interval the frame offers nearest Wanted (100 ns units; 0: the
  default). }
function NearestUvcInterval(constref Frame: TUvcFrame; Wanted: LongWord): LongWord;

implementation

uses
  Runtime.Memory;

const
  DescriptorInterface = 4;
  DescriptorEndpoint = 5;
  DescriptorInterfaceAssociation = 11;
  DescriptorSuperSpeedCompanion = $30;
  DescriptorClassInterface = $24;

  ControlHeader = 1;
  ControlInputTerminal = 2;
  ControlOutputTerminal = 3;
  ControlSelectorUnit = 4;
  ControlProcessingUnit = 5;
  ControlExtensionUnit = 6;
  ControlEncodingUnit = 7;

  StreamingInputHeader = $01;
  StreamingStillImageFrame = $03;
  StreamingFormatUncompressed = $04;
  StreamingFrameUncompressed = $05;
  StreamingFormatMjpeg = $06;
  StreamingFrameMjpeg = $07;
  StreamingFormatFrameBased = $10;
  StreamingFrameFrameBased = $11;

  TransferTypeMask = 3;
  TransferIsochronous = 1;
  TransferBulk = 2;

function ReadWord(Data: PByte): Word;
begin
  Result := Data[0] or (Word(Data[1]) shl 8);
end;

function ReadLong(Data: PByte): LongWord;
begin
  Result := Data[0] or (LongWord(Data[1]) shl 8) or (LongWord(Data[2]) shl 16) or (LongWord(Data[3]) shl 24);
end;

{ Up to four bytes of a bitmap, little endian. }
function ReadBitmap(Data: PByte; Size: Integer): LongWord;
var
  Index: Integer;
begin
  Result := 0;
  if Size > 4 then
    Size := 4;
  for Index := 0 to Size - 1 do
    Result := Result or (LongWord(Data[Index]) shl (8 * Index));
end;

type
  { Where the walk is. }
  TWalk = record
    InterfaceNumber: Byte;
    Alternate: Byte;
    IsControl: Boolean;
    IsStreaming: Boolean;
    { The format the next frames belong to (-1: none, or left out). }
    CurrentFormat: Integer;
    { The alternate setting whose endpoint came last (its companion
      follows it). }
    LastAlternate: Integer;
  end;

procedure ReadControlHeader(Data: PByte; Length: Byte; var Video: TUvcFunction);
var
  Count: Integer;
begin
  if Length < 12 then
  begin
    Inc(Video.LeftOut);
    Exit;
  end;
  Video.Version := ReadWord(Data + 3);
  Video.ClockFrequency := ReadLong(Data + 7);
  Count := Data[11];
  if 12 + Count > Length then
    Count := Length - 12;
  Video.StreamingInterfaceCount := Count;
  if Count > 0 then
    Video.StreamingInterface := Data[12];
end;

procedure ReadInputTerminal(Data: PByte; Length: Byte; var Video: TUvcFunction);
var
  ControlSize: Integer;
begin
  if Length < 8 then
  begin
    Inc(Video.LeftOut);
    Exit;
  end;
  if (ReadWord(Data + 4) <> UvcTerminalCamera) or (Video.CameraTerminalId <> 0) then
    Exit;
  Video.CameraTerminalId := Data[3];
  if Length < 15 then
    Exit;
  ControlSize := Data[14];
  if 15 + ControlSize > Length then
    ControlSize := Length - 15;
  Video.CameraControls := ReadBitmap(Data + 15, ControlSize);
end;

procedure ReadProcessingUnit(Data: PByte; Length: Byte; var Video: TUvcFunction);
var
  ControlSize: Integer;
begin
  if Length < 8 then
  begin
    Inc(Video.LeftOut);
    Exit;
  end;
  if Video.ProcessingUnitId <> 0 then
    Exit;
  Video.ProcessingUnitId := Data[3];
  ControlSize := Data[7];
  if 8 + ControlSize > Length then
    ControlSize := Length - 8;
  Video.ProcessingControls := ReadBitmap(Data + 8, ControlSize);
end;

procedure ReadExtensionUnit(Data: PByte; Length: Byte; var Video: TUvcFunction);
var
  Unit_: ^TUvcExtensionUnit;
begin
  if Length < 21 then
  begin
    Inc(Video.LeftOut);
    Exit;
  end;
  if Video.ExtensionUnitCount = UvcMaximumExtensionUnits then
  begin
    Inc(Video.LeftOut);
    Exit;
  end;
  Unit_ := @Video.ExtensionUnits[Video.ExtensionUnitCount];
  Unit_^.Id := Data[3];
  CopyMemory(@Unit_^.Guid[0], @Data[4], 16);
  Unit_^.ControlCount := Data[20];
  Inc(Video.ExtensionUnitCount);
end;

procedure ReadControlDescriptor(Data: PByte; Length: Byte; var Video: TUvcFunction);
begin
  if Length < 3 then
    Exit;
  case Data[2] of
    ControlHeader:
      ReadControlHeader(Data, Length, Video);
    ControlInputTerminal:
      ReadInputTerminal(Data, Length, Video);
    ControlOutputTerminal:
      if (Length >= 9) and (Video.OutputTerminalId = 0) then
        Video.OutputTerminalId := Data[3];
    ControlSelectorUnit:
      if (Length >= 5) and (Video.SelectorUnitId = 0) then
        Video.SelectorUnitId := Data[3];
    ControlProcessingUnit:
      ReadProcessingUnit(Data, Length, Video);
    ControlExtensionUnit:
      ReadExtensionUnit(Data, Length, Video);
    ControlEncodingUnit:
      if (Length >= 6) and (Video.EncodingUnitId = 0) then
        Video.EncodingUnitId := Data[3];
  end;
end;

procedure ReadInputHeader(Data: PByte; Length: Byte; var Video: TUvcFunction);
begin
  if Length < 13 then
  begin
    Inc(Video.LeftOut);
    Exit;
  end;
  Video.HasInputHeader := True;
  Video.StreamingEndpoint := Data[6];
  Video.StillCaptureMethod := Data[9];
end;

procedure ReadFormat(Data: PByte; Length: Byte; var Video: TUvcFunction; var Walk: TWalk);
var
  Format: ^TUvcFormat;
  Kind: TUvcFormatKind;
begin
  Walk.CurrentFormat := -1;
  case Data[2] of
    StreamingFormatUncompressed:
      begin
        Kind := UvcFormatUncompressed;
        if Length < 27 then
        begin
          Inc(Video.LeftOut);
          Exit;
        end;
      end;
    StreamingFormatFrameBased:
      begin
        Kind := UvcFormatFrameBased;
        if Length < 28 then
        begin
          Inc(Video.LeftOut);
          Exit;
        end;
      end;
  else
    begin
      Kind := UvcFormatMjpeg;
      if Length < 11 then
      begin
        Inc(Video.LeftOut);
        Exit;
      end;
    end;
  end;
  if Video.FormatCount = UvcMaximumFormats then
  begin
    Inc(Video.LeftOut);
    Exit;
  end;
  Format := @Video.Formats[Video.FormatCount];
  ZeroMemory(@Format^, SizeOf(Format^));
  Format^.Kind := Kind;
  Format^.Index := Data[3];
  Format^.FirstFrame := Video.FrameCount;
  if Kind = UvcFormatMjpeg then
  begin
    Format^.FourCc := UvcFourCcMjpeg;
    Format^.DefaultFrameIndex := Data[6];
  end
  else
  begin
    CopyMemory(@Format^.Guid[0], @Data[5], 16);
    Format^.FourCc := ReadLong(Data + 5);
    Format^.BitsPerPixel := Data[21];
    Format^.DefaultFrameIndex := Data[22];
  end;
  Walk.CurrentFormat := Video.FormatCount;
  Inc(Video.FormatCount);
end;

procedure ReadFrame(Data: PByte; Length: Byte; var Video: TUvcFunction; var Walk: TWalk);
var
  Frame: ^TUvcFrame;
  Format: ^TUvcFormat;
  IntervalType: Integer;
  IntervalsAt: Integer;
  Count: Integer;
  Index: Integer;
  IsFrameBased: Boolean;
begin
  if Walk.CurrentFormat < 0 then
    Exit;
  Format := @Video.Formats[Walk.CurrentFormat];
  IsFrameBased := Data[2] = StreamingFrameFrameBased;
  { The kinds must agree: an MJPEG frame after an uncompressed format is
    a broken description. }
  if (IsFrameBased <> (Format^.Kind = UvcFormatFrameBased)) or
     ((Data[2] = StreamingFrameMjpeg) <> (Format^.Kind = UvcFormatMjpeg)) then
  begin
    Inc(Video.LeftOut);
    Exit;
  end;
  if Length < 26 then
  begin
    Inc(Video.LeftOut);
    Exit;
  end;
  if Video.FrameCount = UvcMaximumFrames then
  begin
    Inc(Video.LeftOut);
    Exit;
  end;
  Frame := @Video.Frames[Video.FrameCount];
  ZeroMemory(@Frame^, SizeOf(Frame^));
  Frame^.FormatIndex := Format^.Index;
  Frame^.Index := Data[3];
  Frame^.Width := ReadWord(Data + 5);
  Frame^.Height := ReadWord(Data + 7);
  if IsFrameBased then
  begin
    Frame^.DefaultInterval := ReadLong(Data + 17);
    IntervalType := Data[21];
  end
  else
  begin
    Frame^.MaximumFrameBytes := ReadLong(Data + 17);
    Frame^.DefaultInterval := ReadLong(Data + 21);
    IntervalType := Data[25];
  end;
  IntervalsAt := 26;
  if IntervalType = 0 then
  begin
    Frame^.IsContinuous := True;
    Count := 3;
  end
  else
    Count := IntervalType;
  if IntervalsAt + Count * 4 > Length then
  begin
    { Cut short: what is there is kept. }
    Inc(Video.LeftOut);
    Count := (Length - IntervalsAt) div 4;
    if Frame^.IsContinuous and (Count < 3) then
    begin
      Frame^.IsContinuous := False;
      Count := 0;
    end;
  end;
  if Count > UvcMaximumIntervals then
  begin
    Inc(Video.LeftOut);
    Count := UvcMaximumIntervals;
  end;
  for Index := 0 to Count - 1 do
    Frame^.Intervals[Index] := ReadLong(Data + IntervalsAt + Index * 4);
  Frame^.IntervalCount := Count;
  Inc(Video.FrameCount);
  Inc(Format^.FrameCount);
end;

procedure ReadStillFrame(Data: PByte; Length: Byte; var Video: TUvcFunction);
var
  Count: Integer;
  Index: Integer;
begin
  if Length < 5 then
    Exit;
  Count := Data[4];
  if 5 + Count * 4 > Length then
    Count := (Length - 5) div 4;
  for Index := 0 to Count - 1 do
  begin
    if Video.StillSizeCount = UvcMaximumStillSizes then
    begin
      Inc(Video.LeftOut);
      Exit;
    end;
    Video.StillWidths[Video.StillSizeCount] := ReadWord(Data + 5 + Index * 4);
    Video.StillHeights[Video.StillSizeCount] := ReadWord(Data + 7 + Index * 4);
    Inc(Video.StillSizeCount);
  end;
end;

procedure ReadStreamingDescriptor(Data: PByte; Length: Byte; var Video: TUvcFunction; var Walk: TWalk);
begin
  if Length < 3 then
    Exit;
  case Data[2] of
    StreamingInputHeader:
      if not Video.HasInputHeader then
        ReadInputHeader(Data, Length, Video);
    StreamingFormatUncompressed, StreamingFormatMjpeg, StreamingFormatFrameBased:
      ReadFormat(Data, Length, Video, Walk);
    StreamingFrameUncompressed, StreamingFrameMjpeg, StreamingFrameFrameBased:
      ReadFrame(Data, Length, Video, Walk);
    StreamingStillImageFrame:
      ReadStillFrame(Data, Length, Video);
  end;
end;

procedure ReadEndpoint(Data: PByte; Length: Byte; var Video: TUvcFunction; var Walk: TWalk);
var
  Alternate: ^TUvcAlternate;
begin
  Walk.LastAlternate := -1;
  if Length < 7 then
    Exit;
  if Walk.IsControl and ((Data[3] and TransferTypeMask) = 3) and ((Data[2] and $80) <> 0) then
  begin
    if Video.StatusEndpoint = 0 then
      Video.StatusEndpoint := Data[2];
    Exit;
  end;
  if not Walk.IsStreaming then
    Exit;
  if (Walk.Alternate = 0) and ((Data[3] and TransferTypeMask) = TransferBulk) and ((Data[2] and $80) <> 0) then
  begin
    Video.StreamsByBulk := True;
    Exit;
  end;
  if (Walk.Alternate = 0) or ((Data[3] and TransferTypeMask) <> TransferIsochronous) or
     ((Data[2] and $80) = 0) or ((Data[2] and $0F) = 0) or ((ReadWord(Data + 4) and $7FF) = 0) then
    Exit;
  if Video.AlternateCount = UvcMaximumAlternates then
  begin
    Inc(Video.LeftOut);
    Exit;
  end;
  Alternate := @Video.Alternates[Video.AlternateCount];
  Alternate^.Setting := Walk.Alternate;
  Alternate^.Endpoint := Data[2];
  Alternate^.RawMaximumPacket := ReadWord(Data + 4) and $1FFF;
  Alternate^.Interval := Data[6];
  Alternate^.CompanionBytes := 0;
  Walk.LastAlternate := Video.AlternateCount;
  Inc(Video.AlternateCount);
end;

function ParseUvcFunction(Configuration: PByte; Length: LongWord; ControlInterface: Byte;
  out Video: TUvcFunction): Boolean;
var
  Walk: TWalk;
  Offset: LongWord;
  DescriptorLength: Byte;
  Kind: Byte;
  Data: PByte;
  HaveHeader: Boolean;
begin
  ZeroMemory(@Video, SizeOf(Video));
  Video.ControlInterface := ControlInterface;
  ZeroMemory(@Walk, SizeOf(Walk));
  Walk.CurrentFormat := -1;
  Walk.LastAlternate := -1;
  Result := False;
  if Configuration = nil then
    Exit;
  { The control interface first: it names the streaming interface. }
  HaveHeader := False;
  Offset := 0;
  while Offset + 2 <= Length do
  begin
    Data := Configuration + Offset;
    DescriptorLength := Data[0];
    if (DescriptorLength < 2) or (Offset + DescriptorLength > Length) then
      Break;
    Kind := Data[1];
    if (Kind = DescriptorInterface) and (DescriptorLength >= 9) then
    begin
      Walk.InterfaceNumber := Data[2];
      Walk.Alternate := Data[3];
      Walk.IsControl := (Data[2] = ControlInterface) and (Data[5] = UvcClassVideo) and
        (Data[6] = UvcSubclassControl) and (Data[3] = 0);
      Walk.IsStreaming := False;
    end
    else if Kind = DescriptorInterfaceAssociation then
      Walk.IsControl := False
    else if (Kind = DescriptorClassInterface) and Walk.IsControl then
    begin
      if (DescriptorLength >= 3) and (Data[2] = ControlHeader) then
        HaveHeader := True;
      ReadControlDescriptor(Data, DescriptorLength, Video);
    end
    else if (Kind = DescriptorEndpoint) and Walk.IsControl then
      ReadEndpoint(Data, DescriptorLength, Video, Walk);
    Offset := Offset + DescriptorLength;
  end;
  if not HaveHeader or (Video.StreamingInterfaceCount = 0) then
    Exit;
  { Then the streaming interface, every setting of it. }
  ZeroMemory(@Walk, SizeOf(Walk));
  Walk.CurrentFormat := -1;
  Walk.LastAlternate := -1;
  Offset := 0;
  while Offset + 2 <= Length do
  begin
    Data := Configuration + Offset;
    DescriptorLength := Data[0];
    if (DescriptorLength < 2) or (Offset + DescriptorLength > Length) then
      Break;
    Kind := Data[1];
    if (Kind = DescriptorInterface) and (DescriptorLength >= 9) then
    begin
      Walk.InterfaceNumber := Data[2];
      Walk.Alternate := Data[3];
      Walk.IsControl := False;
      Walk.IsStreaming := (Data[2] = Video.StreamingInterface) and (Data[5] = UvcClassVideo) and
        (Data[6] = UvcSubclassStreaming);
      Walk.LastAlternate := -1;
    end
    else if Kind = DescriptorInterfaceAssociation then
      Walk.IsStreaming := False
    else if (Kind = DescriptorClassInterface) and Walk.IsStreaming and (Walk.Alternate = 0) then
      ReadStreamingDescriptor(Data, DescriptorLength, Video, Walk)
    else if (Kind = DescriptorEndpoint) and Walk.IsStreaming then
      ReadEndpoint(Data, DescriptorLength, Video, Walk)
    else if (Kind = DescriptorSuperSpeedCompanion) and Walk.IsStreaming and (Walk.LastAlternate >= 0) and
            (DescriptorLength >= 6) then
      Video.Alternates[Walk.LastAlternate].CompanionBytes := ReadWord(Data + 4);
    Offset := Offset + DescriptorLength;
  end;
  Result := Video.HasInputHeader and (Video.FormatCount > 0);
end;

function UvcAlternateBandwidth(constref Alternate: TUvcAlternate; IsSuperSpeed: Boolean): LongWord;
begin
  if IsSuperSpeed and (Alternate.CompanionBytes <> 0) then
    Exit(Alternate.CompanionBytes);
  Result := (Alternate.RawMaximumPacket and $7FF) * (1 + ((Alternate.RawMaximumPacket shr 11) and 3));
end;

function ChooseUvcAlternate(constref Video: TUvcFunction; Bandwidth: LongWord; IsSuperSpeed: Boolean;
  out AlternateIndex: Integer): Boolean;
var
  Index: Integer;
  Size: LongWord;
  Best: LongWord;
begin
  AlternateIndex := -1;
  Best := High(LongWord);
  for Index := 0 to Video.AlternateCount - 1 do
  begin
    Size := UvcAlternateBandwidth(Video.Alternates[Index], IsSuperSpeed);
    if (Size >= Bandwidth) and (Size < Best) then
    begin
      Best := Size;
      AlternateIndex := Index;
    end;
  end;
  Result := AlternateIndex >= 0;
end;

function FindUvcFormat(constref Video: TUvcFunction; Index: Byte): Integer;
var
  Position: Integer;
begin
  for Position := 0 to Video.FormatCount - 1 do
    if Video.Formats[Position].Index = Index then
      Exit(Position);
  Result := -1;
end;

function FindUvcFrame(constref Video: TUvcFunction; FormatIndex, FrameIndex: Byte): Integer;
var
  Position: Integer;
begin
  for Position := 0 to Video.FrameCount - 1 do
    if (Video.Frames[Position].FormatIndex = FormatIndex) and (Video.Frames[Position].Index = FrameIndex) then
      Exit(Position);
  Result := -1;
end;

function Distance(A, B: LongWord): LongWord;
begin
  if A > B then
    Result := A - B
  else
    Result := B - A;
end;

function NearestUvcInterval(constref Frame: TUvcFrame; Wanted: LongWord): LongWord;
var
  Index: Integer;
  Least, Most, Step: LongWord;
begin
  if Wanted = 0 then
    Wanted := Frame.DefaultInterval;
  if Frame.IntervalCount = 0 then
    Exit(Wanted);
  if Frame.IsContinuous then
  begin
    Least := Frame.Intervals[0];
    Most := Frame.Intervals[1];
    Step := Frame.Intervals[2];
    if Wanted <= Least then
      Exit(Least);
    if Wanted >= Most then
      Exit(Most);
    if Step = 0 then
      Exit(Wanted);
    Result := Least + (Wanted - Least + Step div 2) div Step * Step;
    if Result > Most then
      Result := Most;
    Exit;
  end;
  Result := Frame.Intervals[0];
  for Index := 1 to Frame.IntervalCount - 1 do
    if Distance(Frame.Intervals[Index], Wanted) < Distance(Result, Wanted) then
      Result := Frame.Intervals[Index];
end;

end.
