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
  A modelled UVC camera (docs/architecture/driver-framework-user-mode-u2.md):
  QEMU has no USB video device, so the tests stream from this one, in
  the kernel (Relay.VirtualCamera, driver.test=usb-virtual) and in the
  host tests (make camera-test, make usb-driver-replay-test).

  A high speed UVC 1.1 camera, 1209:0001 (pid.codes' test product):
  interface 0 video control (a camera terminal with automatic exposure
  and exposure time, a processing unit with brightness and contrast,
  two output terminals), interface 1 video streaming with a YUY2 format
  of three frames at 30 frames a second (160x120, 320x240, 640x480) and
  an MJPEG format of 44 frames (192x108 up to 1568x882, sixteen
  intervals each, as webcams with many modes have: the descriptors pass
  4 KiB), its isochronous IN endpoint 81h in settings 1 (512 bytes a
  microframe), 2 (1024) and 3 (3 x 1024); interface 2 a second video
  streaming interface with a stream-based format (metadata), its
  isochronous IN endpoint 82h in setting 1 (64 bytes a microframe). An
  interface association holds the three. The descriptor is made once
  (VirtualCameraConfiguration).

  Its MJPEG modes stream the same numbered pattern as the YUY2 ones (a
  quarter of the image's size a frame), not JPEG data: what is tested
  is the stream. The metadata stream sends a block a frame interval in
  the microframe the interval starts (a UVC payload header with FID
  toggled each block and EOF, then the block's number, the PTS, the
  exposure time and the brightness), nothing in the others.

  It answers the standard descriptor requests, probe and commit (the
  interval is always 30 frames a second; the payload size is what the
  frame needs a microframe), and the controls' GET_CUR, GET_MIN, GET_MAX,
  GET_RES, GET_DEF and SET_CUR (kept). Streaming, each microframe's
  payload (NextVirtualCameraPayload) has a 12-byte header (FID, EOF,
  PTS, SCR; a 48 MHz clock) and the next piece of the frame; a frame is
  spread over its interval's microframes, the rest header only. A
  frame's first four bytes are its number (from 0, since the commit),
  so a program can count frames lost end to end; the rest is a pattern
  of the number. A microframe with no packet queued for it
  (SkipVirtualCameraMicroframe) loses its piece, as a real bus would.

  Plain Pascal.
}
unit Relay.VirtualCameraModel;

{$mode objfpc}
{$pointermath on}

interface

const
  VirtualCameraVendor = $1209;
  VirtualCameraProduct = $0001;
  VirtualCameraEndpoint = $81;
  VirtualCameraMetadataEndpoint = $82;
  VirtualCameraControlInterface = 0;
  VirtualCameraStreamingInterface = 1;
  VirtualCameraMetadataInterface = 2;
  VirtualCameraMetadataBytes = 64;
  VirtualCameraMetadataBlockBytes = 16;
  VirtualCameraMjpegFrames = 44;
  { What the virtual bus fits a microframe, over every open endpoint:
    the video's setting 1 with the metadata beside it, setting 2 alone
    (the metadata then refused), never setting 3. }
  VirtualCameraBusBytes = 1050;
  VirtualCameraHeaderBytes = 12;
  VirtualCameraClock = 48000000;
  VirtualCameraInterval = 333333;
  VirtualCameraMaximumControls = 8;

type
  TVirtualCameraControl = record
    UnitId: Byte;
    Selector: Byte;
    Size: Byte;
    Current: LongInt;
    Minimum: LongInt;
    Maximum: LongInt;
    Resolution: LongInt;
    DefaultValue: LongInt;
  end;

  TVirtualCameraModel = record
    Setting: Byte;
    FormatIndex: Byte;
    FrameIndex: Byte;
    Controls: array[0..VirtualCameraMaximumControls - 1] of TVirtualCameraControl;
    ControlSets: LongWord;
    Commits: LongWord;
    { The stream since the commit. }
    FrameBytes: LongWord;
    DataPerPacket: LongWord;
    Microframe: QWord;
    FrameNumber: LongWord;
    FrameStart: QWord;
    NextFrameStart: QWord;
    FramePosition: LongWord;
    Fid: Byte;
    Skipped: QWord;
    Payloads: QWord;
    { The metadata stream (interface 2). }
    MetadataSetting: Byte;
    MetadataMicroframe: QWord;
    MetadataNumber: LongWord;
    MetadataNextBlock: QWord;
    MetadataFid: Byte;
    MetadataBlocks: QWord;
    MetadataSkipped: QWord;
  end;

procedure InitializeVirtualCamera(out Model: TVirtualCameraModel);
function VirtualCameraConfiguration(out Length: LongWord): PByte;
function VirtualCameraDeviceDescriptor: PByte;
{ A control transfer (Setup as the bus ring has it) with its data in
  Buffer; Moved: the bytes of an IN data stage. ErrorNone, or ErrorBusy
  (a stall). }
function AnswerVirtualCameraControl(var Model: TVirtualCameraModel; Setup: QWord; Buffer: PByte;
  out Moved: LongWord): LongInt;
{ SET_INTERFACE. ErrorNone, or ErrorInvalidArgument for no such setting. }
function SelectVirtualCameraSetting(var Model: TVirtualCameraModel; InterfaceNumber, Setting: Byte): LongInt;
{ The bytes a microframe of setting Setting moves (0: none). }
function VirtualCameraSettingBytes(Setting: Byte): LongWord;
{ The next microframe's payload, into Data (Capacity bytes: the
  packet's); its length. }
function NextVirtualCameraPayload(var Model: TVirtualCameraModel; Data: PByte; Capacity: LongWord): LongWord;
{ A microframe passed with no packet for it: its piece is lost. }
procedure SkipVirtualCameraMicroframe(var Model: TVirtualCameraModel);
{ The metadata endpoint's next microframe (0 bytes but in a frame
  interval's first); a microframe with no packet for it. }
function NextVirtualCameraMetadata(var Model: TVirtualCameraModel; Data: PByte; Capacity: LongWord): LongWord;
procedure SkipVirtualCameraMetadata(var Model: TVirtualCameraModel);
{ The bytes a microframe the endpoint of Interface's Setting moves. }
function VirtualCameraEndpointBytes(InterfaceNumber, Setting: Byte): LongWord;
{ Probe and commit of frame FrameIndex done at once (a host that drives
  the model directly); the payload's bytes a microframe. }
function CommitVirtualCamera(var Model: TVirtualCameraModel; FrameIndex: Byte): LongWord;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Drivers.UvcControls;

const
  DeviceDescriptor: array[0..17] of Byte = (
    18, 1, $00, $02, $EF, $02, $01, 64,
    ((VirtualCameraVendor) and $FF), ((VirtualCameraVendor) shr 8), ((VirtualCameraProduct) and $FF), ((VirtualCameraProduct) shr 8),
    $00, $01, 0, 0, 0, 1);

  FrameWidths: array[1..3] of Word = (160, 320, 640);
  FrameHeights: array[1..3] of Word = (120, 240, 480);
  { Microframes a frame interval (333333 x 100 ns / 125 us). }
  MicroframesEachFrame = 266;
  StreamingControlBytes = 34;

  RequestTypeStandardDevice = $80;
  RequestGetDescriptor = 6;
  RecipientMask = $1F;
  TypeMask = $60;
  TypeClass = $20;

const
  ConfigurationCapacity = 8192;
  MjpegIntervals = 16;

var
  Configuration: array[0..ConfigurationCapacity - 1] of Byte;
  ConfigurationLength: LongWord = 0;

procedure Put(var At: LongWord; Value: Byte);
begin
  Configuration[At] := Value;
  Inc(At);
end;

procedure PutWord(var At: LongWord; Value: Word);
begin
  Put(At, Byte(Value));
  Put(At, Byte(Value shr 8));
end;

procedure PutLong(var At: LongWord; Value: LongWord);
begin
  PutWord(At, Word(Value));
  PutWord(At, Word(Value shr 16));
end;

procedure PutBytes(var At: LongWord; const Bytes: array of Byte);
var
  Index: Integer;
begin
  for Index := 0 to High(Bytes) do
    Put(At, Bytes[Index]);
end;

procedure MjpegFrameSize(Frame: Integer; out Width, Height: Word);
begin
  Width := 192 + 32 * (Frame - 1);
  Height := ((Width * 9) div 16) and not 1;
end;

{ The descriptor, written once. }
procedure BuildConfiguration;
const
  YuyvGuid: array[0..15] of Byte = ($59, $55, $59, $32, $00, $00, $10, $00, $80, $00, $00, $AA, $00, $38, $9B, $71);
  { A stream-based format of this camera's own: "FPOS-META". }
  MetadataGuid: array[0..15] of Byte = ($46, $50, $4F, $53, $2D, $4D, $45, $54, $41, $00, $00, $10, $80, $00, $00, $01);
  VideoControlBytes = 14 + 18 + 12 + 9 + 9;
  MjpegFrameBytes = 26 + 4 * MjpegIntervals;
  StreamingHeaderBytes = 15 + 27 + 3 * 30 + 6 + 11 + VirtualCameraMjpegFrames * MjpegFrameBytes + 6;
  MetadataHeaderBytes = 14 + 24;
var
  At: LongWord;
  Frame: Integer;
  Interval: Integer;
  Width, Height: Word;
  Setting: Integer;
begin
  At := 0;
  { Configuration: three interfaces, bus powered, 500 mA (wTotalLength
    at the end). }
  PutBytes(At, [9, 2, 0, 0, 3, 1, 0, $80, 250]);
  { The interface association: video, interfaces 0 to 2. }
  PutBytes(At, [8, 11, 0, 3, $0E, $03, $00, 0]);
  { Interface 0: video control, no status endpoint. }
  PutBytes(At, [9, 4, 0, 0, 0, $0E, $01, $00, 0]);
  { Its header: UVC 1.1, 48 MHz, streaming interfaces 1 and 2. }
  PutBytes(At, [14, $24, $01, $10, $01]);
  PutWord(At, VideoControlBytes);
  PutBytes(At, [$00, $6C, $DC, $02, 2, 1, 2]);
  { Camera terminal 1: automatic exposure mode, exposure time. }
  PutBytes(At, [18, $24, $02, 1, $01, $02, 0, 0, 0, 0, 0, 0, 0, 0, 3, $0A, $00, $00]);
  { Processing unit 2 (from 1): brightness, contrast. }
  PutBytes(At, [12, $24, $05, 2, 1, 0, 0, 2, $03, $00, 0, 0]);
  { Output terminals 3 (the pictures) and 4 (the metadata), from 2. }
  PutBytes(At, [9, $24, $03, 3, $01, $01, 0, 2, 0]);
  PutBytes(At, [9, $24, $03, 4, $01, $01, 0, 2, 0]);
  { Interface 1, setting 0: video streaming, no endpoint. }
  PutBytes(At, [9, 4, 1, 0, 0, $0E, $02, $00, 0]);
  { Its input header: two formats, endpoint 81h, terminal 3. }
  PutBytes(At, [15, $24, $01, 2]);
  PutWord(At, StreamingHeaderBytes);
  PutBytes(At, [$81, 0, 3, 0, 0, 0, 1, 0, 0]);
  { YUY2, three frames, 16 bits a pixel. }
  PutBytes(At, [27, $24, $04, 1, 3]);
  PutBytes(At, YuyvGuid);
  PutBytes(At, [16, 1, 0, 0, 0, 0]);
  for Frame := 1 to 3 do
  begin
    PutBytes(At, [30, $24, $05, Byte(Frame), 0]);
    PutWord(At, FrameWidths[Frame]);
    PutWord(At, FrameHeights[Frame]);
    PutLong(At, LongWord(FrameWidths[Frame]) * FrameHeights[Frame] * 16 * 30);
    PutLong(At, LongWord(FrameWidths[Frame]) * FrameHeights[Frame] * 16 * 30);
    PutLong(At, LongWord(FrameWidths[Frame]) * FrameHeights[Frame] * 2);
    PutLong(At, VirtualCameraInterval);
    Put(At, 1);
    PutLong(At, VirtualCameraInterval);
  end;
  { Colour matching: BT.709, BT.709, SMPTE 170M. }
  PutBytes(At, [6, $24, $0D, 1, 1, 4]);
  { MJPEG, its frames with sixteen intervals each. }
  PutBytes(At, [11, $24, $06, 2, VirtualCameraMjpegFrames, 1, 1, 0, 0, 0, 0]);
  for Frame := 1 to VirtualCameraMjpegFrames do
  begin
    MjpegFrameSize(Frame, Width, Height);
    PutBytes(At, [MjpegFrameBytes, $24, $07, Byte(Frame), 0]);
    PutWord(At, Width);
    PutWord(At, Height);
    PutLong(At, LongWord(Width) * Height * 4 * 5);
    PutLong(At, LongWord(Width) * Height * 4 * 30);
    PutLong(At, LongWord(Width) * Height div 4);
    PutLong(At, VirtualCameraInterval);
    Put(At, MjpegIntervals);
    for Interval := 0 to MjpegIntervals - 1 do
      PutLong(At, VirtualCameraInterval + LongWord(Interval) * 111111);
  end;
  PutBytes(At, [6, $24, $0D, 1, 1, 4]);
  { Settings 1 to 3: 512, 1024 and 3 x 1024 bytes a microframe. }
  for Setting := 1 to 3 do
  begin
    PutBytes(At, [9, 4, 1, Byte(Setting), 1, $0E, $02, $00, 0]);
    PutBytes(At, [7, 5, $81, $05]);
    case Setting of
      1: PutWord(At, $0200);
      2: PutWord(At, $0400);
    else
      PutWord(At, $1400);
    end;
    Put(At, 1);
  end;
  { Interface 2, setting 0: the metadata, no endpoint; its input header
    (endpoint 82h, terminal 4) and stream-based format. }
  PutBytes(At, [9, 4, 2, 0, 0, $0E, $02, $00, 0]);
  PutBytes(At, [14, $24, $01, 1]);
  PutWord(At, MetadataHeaderBytes);
  PutBytes(At, [$82, 0, 4, 0, 0, 0, 1, 0]);
  PutBytes(At, [24, $24, $12, 1]);
  PutBytes(At, MetadataGuid);
  PutLong(At, 0);
  { Setting 1: 64 bytes a microframe. }
  PutBytes(At, [9, 4, 2, 1, 1, $0E, $02, $00, 0]);
  PutBytes(At, [7, 5, $82, $05]);
  PutWord(At, VirtualCameraMetadataBytes);
  Put(At, 1);
  Configuration[2] := Byte(At);
  Configuration[3] := Byte(At shr 8);
  ConfigurationLength := At;
end;

function VirtualCameraConfiguration(out Length: LongWord): PByte;
begin
  { Written the first time (the same bytes if two callers race). }
  if ConfigurationLength = 0 then
    BuildConfiguration;
  Length := ConfigurationLength;
  Result := @Configuration[0];
end;

function VirtualCameraDeviceDescriptor: PByte;
begin
  Result := @DeviceDescriptor[0];
end;

procedure AddControl(var Model: TVirtualCameraModel; Index: Integer; UnitId, Selector, Size: Byte;
  Minimum, Maximum, Resolution, DefaultValue: LongInt);
begin
  Model.Controls[Index].UnitId := UnitId;
  Model.Controls[Index].Selector := Selector;
  Model.Controls[Index].Size := Size;
  Model.Controls[Index].Minimum := Minimum;
  Model.Controls[Index].Maximum := Maximum;
  Model.Controls[Index].Resolution := Resolution;
  Model.Controls[Index].DefaultValue := DefaultValue;
  Model.Controls[Index].Current := DefaultValue;
end;

procedure InitializeVirtualCamera(out Model: TVirtualCameraModel);
begin
  FillMemory(@Model, SizeOf(Model), 0);
  Model.FormatIndex := 1;
  Model.FrameIndex := 1;
  { Brightness, contrast (the processing unit); exposure mode (manual or
    aperture priority) and time (the camera terminal). }
  AddControl(Model, 0, 2, $02, 2, -64, 64, 1, 0);
  AddControl(Model, 1, 2, $03, 2, 0, 100, 1, 50);
  AddControl(Model, 2, 1, $02, 1, 0, 255, $09, UvcExposureAperturePriority);
  AddControl(Model, 3, 1, $04, 4, 3, 2047, 1, 156);
end;

function VirtualCameraSettingBytes(Setting: Byte): LongWord;
begin
  case Setting of
    1: Result := 512;
    2: Result := 1024;
    3: Result := 3 * 1024;
  else
    Result := 0;
  end;
end;

function FrameIsListed(Format, Frame: Byte): Boolean;
begin
  if Format = 2 then
    Result := (Frame >= 1) and (Frame <= VirtualCameraMjpegFrames)
  else
    Result := (Format = 1) and (Frame >= 1) and (Frame <= 3);
end;

{ The frame bytes and the payload a microframe for frame Frame of
  Format (an MJPEG frame: a quarter of the image). }
procedure FrameShape(Format, Frame: Byte; out FrameBytes, DataPerPacket: LongWord);
var
  Width, Height: Word;
begin
  if not FrameIsListed(Format, Frame) then
  begin
    Format := 1;
    Frame := 1;
  end;
  if Format = 2 then
  begin
    MjpegFrameSize(Frame, Width, Height);
    FrameBytes := LongWord(Width) * Height div 4;
  end
  else
    FrameBytes := LongWord(FrameWidths[Frame]) * FrameHeights[Frame] * 2;
  { Spread over all but the last few microframes of the interval. }
  DataPerPacket := (FrameBytes + MicroframesEachFrame - 9) div (MicroframesEachFrame - 8);
end;

procedure AnswerProbe(const Model: TVirtualCameraModel; out Answer: TUvcStreamingControl);
var
  FrameBytes: LongWord;
  DataPerPacket: LongWord;
begin
  FillMemory(@Answer, SizeOf(Answer), 0);
  Answer.Hint := UvcHintFrameInterval;
  Answer.FormatIndex := Model.FormatIndex;
  Answer.FrameIndex := Model.FrameIndex;
  Answer.FrameInterval := VirtualCameraInterval;
  FrameShape(Model.FormatIndex, Model.FrameIndex, FrameBytes, DataPerPacket);
  Answer.MaximumFrameBytes := FrameBytes;
  Answer.MaximumPayloadBytes := VirtualCameraHeaderBytes + DataPerPacket;
  Answer.ClockFrequency := VirtualCameraClock;
  Answer.FramingInfo := 3;
  Answer.PreferredVersion := 1;
  Answer.MinimumVersion := 1;
  Answer.MaximumVersion := 1;
end;

procedure Commit(var Model: TVirtualCameraModel);
begin
  FrameShape(Model.FormatIndex, Model.FrameIndex, Model.FrameBytes, Model.DataPerPacket);
  Model.Microframe := 0;
  Model.FrameNumber := 0;
  Model.FrameStart := 0;
  Model.NextFrameStart := MicroframesEachFrame;
  Model.FramePosition := 0;
  Model.Fid := 0;
  Inc(Model.Commits);
end;

function FindControl(var Model: TVirtualCameraModel; UnitId, Selector: Byte): Integer;
var
  Index: Integer;
begin
  for Index := 0 to VirtualCameraMaximumControls - 1 do
    if (Model.Controls[Index].Size <> 0) and (Model.Controls[Index].UnitId = UnitId) and
       (Model.Controls[Index].Selector = Selector) then
      Exit(Index);
  Result := -1;
end;

function AnswerStreaming(var Model: TVirtualCameraModel; Request, Selector: Byte; Buffer: PByte; Length: Word;
  out Moved: LongWord): LongInt;
var
  Asked: TUvcStreamingControl;
  Answer: TUvcStreamingControl;
begin
  Moved := 0;
  if (Selector <> UvcStreamingProbe) and (Selector <> UvcStreamingCommit) then
    Exit(ErrorBusy);
  if Request = UvcRequestSetCurrent then
  begin
    DecodeUvcStreamingControl(Buffer, Length, Asked);
    if FrameIsListed(Asked.FormatIndex, Asked.FrameIndex) then
    begin
      Model.FormatIndex := Asked.FormatIndex;
      Model.FrameIndex := Asked.FrameIndex;
    end;
    if Selector = UvcStreamingCommit then
      Commit(Model);
    Exit(ErrorNone);
  end;
  if not (Request in [UvcRequestGetCurrent, UvcRequestGetMinimum, UvcRequestGetMaximum, UvcRequestGetDefault]) then
    Exit(ErrorBusy);
  AnswerProbe(Model, Answer);
  if Length > StreamingControlBytes then
    Length := StreamingControlBytes;
  EncodeUvcStreamingControl(Answer, Buffer, Length);
  Moved := Length;
  Result := ErrorNone;
end;

function AnswerUnit(var Model: TVirtualCameraModel; Request, Selector, UnitId: Byte; Buffer: PByte; Length: Word;
  out Moved: LongWord): LongInt;
var
  Index: Integer;
  Control: ^TVirtualCameraControl;
  Value: LongInt;
begin
  Moved := 0;
  Index := FindControl(Model, UnitId, Selector);
  if Index < 0 then
    Exit(ErrorBusy);
  Control := @Model.Controls[Index];
  if Length < Control^.Size then
    Exit(ErrorBusy);
  if Request = UvcRequestSetCurrent then
  begin
    Control^.Current := DecodeUvcControlValue(Buffer, Control^.Size, Control^.Minimum < 0);
    Inc(Model.ControlSets);
    Exit(ErrorNone);
  end;
  case Request of
    UvcRequestGetCurrent: Value := Control^.Current;
    UvcRequestGetMinimum: Value := Control^.Minimum;
    UvcRequestGetMaximum: Value := Control^.Maximum;
    UvcRequestGetResolution: Value := Control^.Resolution;
    UvcRequestGetDefault: Value := Control^.DefaultValue;
  else
    Exit(ErrorBusy);
  end;
  EncodeUvcControlValue(Value, Control^.Size, Buffer);
  Moved := Control^.Size;
  Result := ErrorNone;
end;

function AnswerVirtualCameraControl(var Model: TVirtualCameraModel; Setup: QWord; Buffer: PByte;
  out Moved: LongWord): LongInt;
var
  RequestType: Byte;
  Request: Byte;
  Value: Word;
  Index: Word;
  Length: Word;
  Source: PByte;
  Available: LongWord;
begin
  Moved := 0;
  RequestType := Byte(Setup);
  Request := Byte(Setup shr 8);
  Value := Word(Setup shr 16);
  Index := Word(Setup shr 32);
  Length := Word(Setup shr 48);
  if (RequestType = RequestTypeStandardDevice) and (Request = RequestGetDescriptor) then
  begin
    case Value shr 8 of
      1:
        begin
          Source := @DeviceDescriptor[0];
          Available := SizeOf(DeviceDescriptor);
        end;
      2:
          Source := VirtualCameraConfiguration(Available);
    else
      Exit(ErrorBusy);
    end;
    if Available > Length then
      Available := Length;
    CopyMemory(Buffer, Source, Available);
    Moved := Available;
    Exit(ErrorNone);
  end;
  if ((RequestType and TypeMask) <> TypeClass) or ((RequestType and RecipientMask) <> 1) then
    Exit(ErrorBusy);
  if (Index and $FF) = VirtualCameraStreamingInterface then
    Result := AnswerStreaming(Model, Request, Byte(Value shr 8), Buffer, Length, Moved)
  else if (Index and $FF) = VirtualCameraControlInterface then
    Result := AnswerUnit(Model, Request, Byte(Value shr 8), Byte(Index shr 8), Buffer, Length, Moved)
  else
    Result := ErrorBusy;
end;

function SelectVirtualCameraSetting(var Model: TVirtualCameraModel; InterfaceNumber, Setting: Byte): LongInt;
begin
  if (InterfaceNumber = VirtualCameraControlInterface) and (Setting = 0) then
    Exit(ErrorNone);
  if InterfaceNumber = VirtualCameraMetadataInterface then
  begin
    if Setting > 1 then
      Exit(ErrorInvalidArgument);
    if (Setting = 1) and (Model.MetadataSetting = 0) then
    begin
      Model.MetadataMicroframe := 0;
      Model.MetadataNumber := 0;
      Model.MetadataNextBlock := 0;
    end;
    Model.MetadataSetting := Setting;
    Exit(ErrorNone);
  end;
  if (InterfaceNumber <> VirtualCameraStreamingInterface) or (Setting > 3) then
    Exit(ErrorInvalidArgument);
  Model.Setting := Setting;
  Result := ErrorNone;
end;

procedure WriteLong(Data: PByte; Value: LongWord);
begin
  Data[0] := Byte(Value);
  Data[1] := Byte(Value shr 8);
  Data[2] := Byte(Value shr 16);
  Data[3] := Byte(Value shr 24);
end;

{ Frame bytes [Position, Position + Count). }
procedure WriteFrameBytes(const Model: TVirtualCameraModel; Data: PByte; Position, Count: LongWord);
var
  Index: LongWord;
  At: LongWord;
begin
  for Index := 1 to Count do
  begin
    At := Position + Index - 1;
    if At < 4 then
      Data[Index - 1] := Byte(Model.FrameNumber shr (8 * At))
    else if (At and 1) = 0 then
      Data[Index - 1] := Byte((At shr 9) + Model.FrameNumber)
    else
      Data[Index - 1] := $80;
  end;
end;

function NextVirtualCameraPayload(var Model: TVirtualCameraModel; Data: PByte; Capacity: LongWord): LongWord;
const
  HeaderFid = $01;
  HeaderEof = $02;
  HeaderPts = $04;
  HeaderScr = $08;
  HeaderEoh = $80;
var
  Chunk: LongWord;
  Flags: Byte;
  Ticks: QWord;
begin
  Result := 0;
  if (Capacity < VirtualCameraHeaderBytes) or (Model.FrameBytes = 0) then
  begin
    Inc(Model.Microframe);
    Exit;
  end;
  if Model.Microframe >= Model.NextFrameStart then
  begin
    Inc(Model.FrameNumber);
    Model.FramePosition := 0;
    Model.Fid := Model.Fid xor 1;
    Model.FrameStart := Model.NextFrameStart;
    Model.NextFrameStart := QWord(Model.FrameNumber + 1) * VirtualCameraInterval div 1250;
  end;
  Chunk := 0;
  if Model.FramePosition < Model.FrameBytes then
  begin
    Chunk := Model.DataPerPacket;
    if Chunk > Capacity - VirtualCameraHeaderBytes then
      Chunk := Capacity - VirtualCameraHeaderBytes;
    if Chunk > Model.FrameBytes - Model.FramePosition then
      Chunk := Model.FrameBytes - Model.FramePosition;
  end;
  Flags := HeaderEoh or HeaderPts or HeaderScr or Model.Fid;
  if (Chunk > 0) and (Model.FramePosition + Chunk = Model.FrameBytes) then
    Flags := Flags or HeaderEof;
  Data[0] := VirtualCameraHeaderBytes;
  Data[1] := Flags;
  { The 48 MHz clock: 6000 ticks a microframe. }
  {$push}{$Q-}{$R-} { the device's 32-bit clock wraps }
  Ticks := Model.FrameStart * 6000;
  WriteLong(Data + 2, LongWord(Ticks));
  Ticks := Model.Microframe * 6000;
  WriteLong(Data + 6, LongWord(Ticks));
  {$pop}
  Data[10] := Byte((Model.Microframe div 8) and $FF);
  Data[11] := Byte(((Model.Microframe div 8) shr 8) and $07);
  if Chunk > 0 then
    WriteFrameBytes(Model, Data + VirtualCameraHeaderBytes, Model.FramePosition, Chunk);
  Inc(Model.FramePosition, Chunk);
  Inc(Model.Microframe);
  Inc(Model.Payloads);
  Result := VirtualCameraHeaderBytes + Chunk;
end;

function CommitVirtualCamera(var Model: TVirtualCameraModel; FrameIndex: Byte): LongWord;
begin
  Model.FormatIndex := 1;
  if (FrameIndex >= 1) and (FrameIndex <= 3) then
    Model.FrameIndex := FrameIndex;
  Commit(Model);
  Result := VirtualCameraHeaderBytes + Model.DataPerPacket;
end;

function VirtualCameraEndpointBytes(InterfaceNumber, Setting: Byte): LongWord;
begin
  if InterfaceNumber = VirtualCameraMetadataInterface then
  begin
    if Setting = 1 then
      Result := VirtualCameraMetadataBytes
    else
      Result := 0;
  end
  else if InterfaceNumber = VirtualCameraStreamingInterface then
    Result := VirtualCameraSettingBytes(Setting)
  else
    Result := 0;
end;

function NextVirtualCameraMetadata(var Model: TVirtualCameraModel; Data: PByte; Capacity: LongWord): LongWord;
const
  HeaderEof = $02;
  HeaderPts = $04;
  HeaderEoh = $80;
var
  Ticks: QWord;
begin
  Result := 0;
  if Model.MetadataSetting = 0 then
    Exit;
  {$push}{$Q-}{$R-} { the device's 32-bit clock wraps }
  Ticks := Model.MetadataMicroframe * 6000;
  {$pop}
  if (Model.MetadataMicroframe >= Model.MetadataNextBlock) and
     (Capacity >= VirtualCameraHeaderBytes + VirtualCameraMetadataBlockBytes) then
  begin
    Data[0] := VirtualCameraHeaderBytes;
    Data[1] := HeaderEoh or HeaderPts or HeaderEof or Model.MetadataFid;
    WriteLong(Data + 2, LongWord(Ticks and $FFFFFFFF));
    WriteLong(Data + 6, LongWord(Ticks and $FFFFFFFF));
    Data[10] := Byte((Model.MetadataMicroframe div 8) and $FF);
    Data[11] := Byte(((Model.MetadataMicroframe div 8) shr 8) and $07);
    WriteLong(Data + 12, Model.MetadataNumber);
    WriteLong(Data + 16, LongWord(Ticks and $FFFFFFFF));
    WriteLong(Data + 20, LongWord(Model.Controls[3].Current));
    WriteLong(Data + 24, LongWord(Model.Controls[0].Current));
    Result := VirtualCameraHeaderBytes + VirtualCameraMetadataBlockBytes;
    Inc(Model.MetadataBlocks);
    Model.MetadataFid := Model.MetadataFid xor 1;
  end;
  if Model.MetadataMicroframe >= Model.MetadataNextBlock then
  begin
    Inc(Model.MetadataNumber);
    Model.MetadataNextBlock := QWord(Model.MetadataNumber) * VirtualCameraInterval div 1250;
  end;
  Inc(Model.MetadataMicroframe);
end;

procedure SkipVirtualCameraMetadata(var Model: TVirtualCameraModel);
var
  Lost: array[0..VirtualCameraMetadataBytes - 1] of Byte;
begin
  if NextVirtualCameraMetadata(Model, @Lost[0], SizeOf(Lost)) > 0 then
  begin
    Dec(Model.MetadataBlocks);
    Inc(Model.MetadataSkipped);
  end;
end;

procedure SkipVirtualCameraMicroframe(var Model: TVirtualCameraModel);
var
  Lost: array[0..3 * 1024 - 1] of Byte;
begin
  NextVirtualCameraPayload(Model, @Lost[0], VirtualCameraSettingBytes(Model.Setting));
  Dec(Model.Payloads);
  Inc(Model.Skipped);
end;

end.
