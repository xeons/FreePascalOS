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
  A USB video camera's stream: negotiating a mode (probe and commit),
  then streaming it over the isochronous IN endpoint.

  Negotiating (UVC 1.5, 4.3.1.1): the format, frame and interval go to
  the device in a probe (SET_CUR), which answers with what it will do
  (GET_CUR): the interval it agreed, the largest frame and the bytes it
  sends each service interval. Starting commits that answer (SET_CUR
  of the commit control), picks the alternate setting with the least
  bandwidth that still carries those bytes (as Linux's uvc_video does;
  the largest if none does, and the log says so), selects it
  (SET_INTERFACE) and opens its endpoint: UsbVideoPacketsInFlight
  packets queued, each one service interval's bytes in its own place in
  shared DMA pages.

  Each finished packet goes, at dispatch level under the controller's
  event lock, to the frame assembler (Drivers.UvcPayload), which writes
  the frames into the camera's buffers (Io.Cameras). A packet missed or
  failed marks its frame bad.

  Stopping closes the endpoint (what is in flight finishes as stopped)
  and selects setting 0, which gives the bandwidth back.
}
unit Drivers.UsbVideoStream;

{$mode objfpc}
{$pointermath on}

interface

uses
  Drivers.UsbVideoDevice;

{ Negotiates camera mode ModeIndex at Interval (0: its default; set to
  what the device agreed); FrameBytes: the buffer a frame needs.
  ErrorNone or an Abi error. }
function NegotiateUsbVideoMode(Camera: PUsbVideo; ModeIndex: LongWord; var Interval: LongWord;
  out FrameBytes: LongWord): LongInt;
{ Commits what was negotiated and streams it. ErrorNone or an Abi
  error. Caller holds the camera's lock. }
function StartUsbVideoStream(Camera: PUsbVideo): LongInt;
{ Stops streaming (nothing more reaches the camera's buffers once it
  returns). Caller holds the lock. }
procedure StopUsbVideoStream(Camera: PUsbVideo);
{ After waking from suspend to RAM: the device lost its setting and the
  controller its queued packets; streaming again if it was. }
procedure RestartUsbVideoStream(Camera: PUsbVideo);

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Io.Dma,
  Io.Cameras,
  Drivers.Xhci,
  Drivers.XhciIsochronous,
  Drivers.XhciIsochronousTracking,
  Drivers.UsbTopology,
  Drivers.UvcDescriptors,
  Drivers.UvcControls,
  Drivers.UvcPayload,
  Debug.Output;

procedure ReportStream(Camera: PUsbVideo; What: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('camera');
  WriteUsbDeviceLocation(Camera^.Device);
  DebugWrite(': ');
  DebugWriteLine(What);
  DebugEndMessage;
end;

{ --- Probe and commit ------------------------------------------------------------ }

function StreamingControl(Camera: PUsbVideo; Request: Byte; Selector: Byte;
  var Control: TUvcStreamingControl): Boolean;
var
  Data: array[0..UvcStreamingControlMaximum - 1] of Byte;
  Length: Integer;
begin
  Length := UvcStreamingControlLength(Camera^.Video.Version);
  ZeroMemory(@Data[0], SizeOf(Data));
  if Request = UvcRequestSetCurrent then
  begin
    EncodeUvcStreamingControl(Control, @Data[0], Length);
    Result := UsbControlTransfer(Camera^.Device, UsbVideoClassToInterface, Request, Word(Selector) shl 8,
      Camera^.Video.StreamingInterface, @Data[0], Length);
  end
  else
  begin
    Result := UsbControlTransfer(Camera^.Device, UsbVideoClassFromInterface, Request, Word(Selector) shl 8,
      Camera^.Video.StreamingInterface, @Data[0], Length);
    if Result then
      DecodeUvcStreamingControl(@Data[0], Length, Control);
  end;
end;

{ The bytes an uncompressed frame of the mode takes (0 for MJPEG). }
function UncompressedFrameBytes(Camera: PUsbVideo; FrameIndex: Integer): LongWord;
var
  Format: Integer;
begin
  Result := 0;
  Format := FindUvcFormat(Camera^.Video, Camera^.Video.Frames[FrameIndex].FormatIndex);
  if (Format < 0) or (Camera^.Video.Formats[Format].Kind <> UvcFormatUncompressed) then
    Exit;
  Result := LongWord(Camera^.Video.Frames[FrameIndex].Width) * Camera^.Video.Frames[FrameIndex].Height *
    Camera^.Video.Formats[Format].BitsPerPixel div 8;
end;

function NegotiateUsbVideoMode(Camera: PUsbVideo; ModeIndex: LongWord; var Interval: LongWord;
  out FrameBytes: LongWord): LongInt;
var
  FrameIndex: Integer;
  Frame: ^TUvcFrame;
  Asked, Answer: TUvcStreamingControl;
begin
  FrameBytes := 0;
  if Camera^.Gone then
    Exit(ErrorNoDevice);
  if ModeIndex >= LongWord(Camera^.Camera.ModeCount) then
    Exit(ErrorInvalidArgument);
  FrameIndex := Camera^.ModeFrames[ModeIndex];
  Frame := @Camera^.Video.Frames[FrameIndex];
  PrepareUvcProbe(Frame^.FormatIndex, Frame^.Index, NearestUvcInterval(Frame^, Interval), Asked);
  Answer := Asked;
  if not StreamingControl(Camera, UvcRequestSetCurrent, UvcStreamingProbe, Answer) or
     not StreamingControl(Camera, UvcRequestGetCurrent, UvcStreamingProbe, Answer) then
  begin
    ReportStream(Camera, 'the probe request failed');
    Exit(ErrorIo);
  end;
  if not UvcProbeIsUsable(Asked, Answer) then
  begin
    ReportStream(Camera, 'the camera answered the probe with another format or no payload size');
    Exit(ErrorInvalidArgument);
  end;
  { Frame sizes as Linux takes them: the descriptor's if the device says
    nothing; for uncompressed frames, never under the image's size. }
  FrameBytes := Answer.MaximumFrameBytes;
  if FrameBytes = 0 then
    FrameBytes := Frame^.MaximumFrameBytes;
  Camera^.ExpectedBytes := UncompressedFrameBytes(Camera, FrameIndex);
  if FrameBytes < Camera^.ExpectedBytes then
    FrameBytes := Camera^.ExpectedBytes;
  if FrameBytes = 0 then
    FrameBytes := LongWord(Frame^.Width) * Frame^.Height * 2;
  Answer.MaximumFrameBytes := FrameBytes;
  if Answer.FrameInterval = 0 then
    Answer.FrameInterval := Asked.FrameInterval;
  Interval := Answer.FrameInterval;
  Camera^.Committed := Answer;
  Camera^.ModeIndex := Integer(ModeIndex);
  Camera^.Configured := True;
  Result := ErrorNone;
end;

{ --- Packets ------------------------------------------------------------------- }

function SlotAddress(Camera: PUsbVideo; Slot: LongWord; out DeviceAddress: QWord): PByte;
var
  Page: LongWord;
  Within: LongWord;
begin
  Page := Slot div Camera^.SlotsPerPage;
  Within := (Slot mod Camera^.SlotsPerPage) * Camera^.SlotBytes;
  DeviceAddress := Camera^.Pages[Page].DeviceAddress + Within;
  Result := Camera^.Pages[Page].Address + Within;
end;

function NextPacket(Context: Pointer; out Packet: TIsochronousPacket): Boolean;
var
  Camera: PUsbVideo;
begin
  Camera := PUsbVideo(Context);
  Packet.PieceCount := 1;
  SlotAddress(Camera, Camera^.NextSlot, Packet.DeviceAddress[0]);
  { An IN piece: no cache maintenance, no physical address needed. }
  Packet.Physical[0] := 0;
  Packet.Length[0] := Camera^.PacketBytes;
  Packet.Tag := Camera^.NextSlot;
  Camera^.NextSlot := (Camera^.NextSlot + 1) mod UsbVideoPacketsInFlight;
  Result := True;
end;

procedure PacketDone(Context: Pointer; Tag: QWord; Status: TIsochronousPacketStatus; Length: LongWord);
var
  Camera: PUsbVideo;
  Ignored: QWord;
begin
  Camera := PUsbVideo(Context);
  case Status of
    IsochronousPacketDone:
      begin
        Inc(Camera^.Packets);
        Inc(Camera^.Bytes, Length);
        if (Tag < UsbVideoPacketsInFlight) and (Length <= Camera^.PacketBytes) then
          UvcPayloadArrived(Camera^.Assembler, SlotAddress(Camera, LongWord(Tag), Ignored), Length);
      end;
    IsochronousPacketMissed, IsochronousPacketFailed:
      begin
        Inc(Camera^.Packets);
        UvcPacketLost(Camera^.Assembler);
      end;
  end;
end;

{ --- The frame sink ------------------------------------------------------------ }

function SinkBeginFrame(Context: Pointer; out Capacity: LongWord): Boolean;
begin
  Result := CameraBeginFrame(@PUsbVideo(Context)^.Camera, Capacity);
end;

procedure SinkAppendData(Context: Pointer; Offset: LongWord; Data: PByte; Length: LongWord);
begin
  CameraAppendFrame(@PUsbVideo(Context)^.Camera, Offset, Data, Length);
end;

procedure SinkEndFrame(Context: Pointer; BytesUsed, Flags, PresentationTime: LongWord);
var
  CameraFlags: LongWord;
begin
  CameraFlags := 0;
  if (Flags and UvcFrameError) <> 0 then
    CameraFlags := CameraFlags or CameraFrameError;
  if (Flags and UvcFrameTruncated) <> 0 then
    CameraFlags := CameraFlags or CameraFrameTruncated;
  if (Flags and UvcFrameStillImage) <> 0 then
    CameraFlags := CameraFlags or CameraFrameStillImage;
  if (Flags and UvcFrameHasTimeStamp) <> 0 then
    CameraFlags := CameraFlags or CameraFrameHasTimeStamp;
  CameraEndFrame(@PUsbVideo(Context)^.Camera, BytesUsed, CameraFlags, PresentationTime);
end;

procedure PrepareAssembler(Camera: PUsbVideo);
var
  Sink: TUvcFrameSink;
begin
  Sink.BeginFrame := @SinkBeginFrame;
  Sink.AppendData := @SinkAppendData;
  Sink.EndFrame := @SinkEndFrame;
  InitializeUvcFrameAssembler(Camera^.Assembler, Sink, Camera, Camera^.ExpectedBytes);
end;

{ --- Packet memory ------------------------------------------------------------- }

procedure FreePacketPages(Camera: PUsbVideo);
var
  Index: Integer;
begin
  for Index := 0 to Camera^.PageCount - 1 do
    FreeDmaBuffer(Camera^.Pages[Index]);
  Camera^.PageCount := 0;
end;

function AllocatePacketPages(Camera: PUsbVideo; PacketBytes: LongWord): Boolean;
var
  Needed: LongWord;
  Index: LongWord;
begin
  Result := False;
  FreePacketPages(Camera);
  if (PacketBytes = 0) or (PacketBytes > UsbVideoPageBytes) then
    Exit;
  { Each packet starts on a 64-byte boundary. }
  Camera^.PacketBytes := PacketBytes;
  Camera^.SlotBytes := (PacketBytes + 63) and not LongWord(63);
  Camera^.SlotsPerPage := UsbVideoPageBytes div Camera^.SlotBytes;
  Needed := (UsbVideoPacketsInFlight + Camera^.SlotsPerPage - 1) div Camera^.SlotsPerPage;
  for Index := 1 to Needed do
  begin
    if not AllocateDmaBuffer(UsbDeviceDma(Camera^.Device)^, UsbVideoPageBytes, DmaShared,
      Camera^.Pages[Index - 1]) then
    begin
      FreePacketPages(Camera);
      Exit;
    end;
    Camera^.PageCount := Integer(Index);
  end;
  Result := True;
end;

{ --- Starting and stopping ----------------------------------------------------- }

function SelectSetting(Camera: PUsbVideo; Setting: Byte): Boolean;
begin
  Result := UsbControlTransfer(Camera^.Device, UsbVideoStandardToInterface, UsbVideoRequestSetInterface, Setting,
    Camera^.Video.StreamingInterface, nil, 0);
end;

function ChooseSetting(Camera: PUsbVideo): Boolean;
var
  IsSuperSpeed: Boolean;
  Index: Integer;
  Best: Integer;
begin
  IsSuperSpeed := UsbSpeedIsSuper(Camera^.Device^.Speed);
  Result := ChooseUvcAlternate(Camera^.Video, Camera^.Committed.MaximumPayloadBytes, IsSuperSpeed,
    Camera^.AlternateIndex);
  if Result or (Camera^.Video.AlternateCount = 0) then
    Exit;
  { None carries what the camera says it sends: the largest, as some
    cameras ask for more than they use. }
  Best := 0;
  for Index := 1 to Camera^.Video.AlternateCount - 1 do
    if UvcAlternateBandwidth(Camera^.Video.Alternates[Index], IsSuperSpeed) >
       UvcAlternateBandwidth(Camera^.Video.Alternates[Best], IsSuperSpeed) then
      Best := Index;
  Camera^.AlternateIndex := Best;
  ReportStream(Camera, 'no alternate setting carries the bytes the camera asked for: using the largest');
  Result := True;
end;

procedure ReportStarted(Camera: PUsbVideo; Bandwidth: LongWord);
var
  Mode: ^TAbiCameraMode;
begin
  Mode := @Camera^.Camera.Modes[Camera^.ModeIndex];
  DebugBeginMessage;
  DebugWriteTag('camera');
  WriteUsbDeviceLocation(Camera^.Device);
  DebugWrite(': streaming ');
  DebugWriteDecimal(Mode^.Width);
  DebugWrite('x');
  DebugWriteDecimal(Mode^.Height);
  DebugWrite(' interval ');
  DebugWriteDecimal(Camera^.Committed.FrameInterval);
  DebugWrite(', setting ');
  DebugWriteDecimal(Camera^.Video.Alternates[Camera^.AlternateIndex].Setting);
  DebugWrite(' (');
  DebugWriteDecimal(Bandwidth);
  DebugWrite(' bytes an interval, ');
  DebugWriteDecimal(Camera^.Committed.MaximumPayloadBytes);
  DebugWrite(' asked), frames up to ');
  DebugWriteDecimal(Camera^.Committed.MaximumFrameBytes);
  DebugWriteLine(' bytes');
  DebugEndMessage;
end;

{ Commit, the setting, the endpoint, the packets queued. }
function BeginStreaming(Camera: PUsbVideo; OpenEndpoint: Boolean): LongInt;
var
  Alternate: ^TUvcAlternate;
  Routines: TIsochronousRoutines;
  Bandwidth: LongWord;
begin
  if not StreamingControl(Camera, UvcRequestSetCurrent, UvcStreamingCommit, Camera^.Committed) then
  begin
    ReportStream(Camera, 'the commit request failed');
    Exit(ErrorIo);
  end;
  Alternate := @Camera^.Video.Alternates[Camera^.AlternateIndex];
  if not SelectSetting(Camera, Alternate^.Setting) then
  begin
    ReportStream(Camera, 'the camera refused its streaming setting');
    Exit(ErrorIo);
  end;
  Camera^.NextSlot := 0;
  PrepareAssembler(Camera);
  if OpenEndpoint then
  begin
    Routines.NextPacket := @NextPacket;
    Routines.PacketDone := @PacketDone;
    if not UsbOpenIsochronousIn(Camera^.Device, Alternate^.Endpoint, Alternate^.RawMaximumPacket,
      Alternate^.Interval, UsbVideoPacketsInFlight, UsbVideoInterruptEvery, Routines, Camera) then
    begin
      ReportStream(Camera, 'the controller would not open the streaming endpoint (bandwidth?)');
      SelectSetting(Camera, 0);
      Exit(ErrorIo);
    end;
  end;
  Bandwidth := UvcAlternateBandwidth(Alternate^, UsbSpeedIsSuper(Camera^.Device^.Speed));
  Camera^.Streaming := True;
  UsbStartIsochronous(Camera^.Device);
  ReportStarted(Camera, Bandwidth);
  Result := ErrorNone;
end;

function StartUsbVideoStream(Camera: PUsbVideo): LongInt;
var
  Bandwidth: LongWord;
begin
  if Camera^.Gone then
    Exit(ErrorNoDevice);
  if not Camera^.Configured then
    Exit(ErrorInvalidArgument);
  if Camera^.Streaming then
    Exit(ErrorNone);
  if Camera^.Video.StreamsByBulk then
  begin
    ReportStream(Camera, 'streams over a bulk endpoint, which is not supported');
    Exit(ErrorUnsupported);
  end;
  if not ChooseSetting(Camera) then
  begin
    ReportStream(Camera, 'has no isochronous streaming setting');
    Exit(ErrorUnsupported);
  end;
  Bandwidth := UvcAlternateBandwidth(Camera^.Video.Alternates[Camera^.AlternateIndex],
    UsbSpeedIsSuper(Camera^.Device^.Speed));
  if not AllocatePacketPages(Camera, Bandwidth) then
  begin
    ReportStream(Camera, 'no memory for packets, or packets larger than a page');
    Exit(ErrorOutOfMemory);
  end;
  Result := BeginStreaming(Camera, True);
  if Result <> ErrorNone then
    FreePacketPages(Camera);
end;

procedure StopUsbVideoStream(Camera: PUsbVideo);
begin
  if not Camera^.Streaming then
    Exit;
  Camera^.Streaming := False;
  UsbStopIsochronous(Camera^.Device);
  UsbCloseIsochronous(Camera^.Device);
  if not Camera^.Gone then
    SelectSetting(Camera, 0);
  StopUvcFrameAssembler(Camera^.Assembler);
  FreePacketPages(Camera);
end;

procedure RestartUsbVideoStream(Camera: PUsbVideo);
begin
  if not Camera^.Streaming or Camera^.Gone then
    Exit;
  { The endpoint is set up again by the controller driver; the stream
    was forgotten. }
  StopUvcFrameAssembler(Camera^.Assembler);
  Camera^.Streaming := False;
  if BeginStreaming(Camera, False) <> ErrorNone then
  begin
    ReportStream(Camera, 'could not stream again after waking');
    { Leave it so that stopping still closes the endpoint. }
    Camera^.Streaming := True;
  end;
end;

end.
