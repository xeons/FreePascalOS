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
  The usb-video package's driver: a UVC camera (USB video class, the
  video control interface with its streaming interface, which the grant
  claims with it), the user-mode build of the dual-mode usb-video driver
  (the kernel's Drivers.UsbVideo*), its camera published through the
  relay's camera class (Relay.CameraClass) so programs see the same
  /dev/cameraN either way.

  What both builds decide alike is shared: the descriptors
  (Drivers.UvcDescriptors), probe and commit records and controls
  (Drivers.UvcControls), modes, frame sizes and the streaming setting
  (Drivers.UvcModes), frame assembly (Drivers.UvcPayload). The transport
  is this build's own: control transfers, SET_INTERFACE and the stream
  (UsbVideo.Stream) through the bus ring.

  - At the start it reads the configuration descriptor (GET_DESCRIPTOR,
    up to UsbMaximumTransfer bytes), finds the function and its modes
    and publishes the camera (camera events, DriverCameraEventModesEach
    modes an event).
  - Configure: the probe (SET_CUR, GET_CUR), the answer settled as
    Linux takes it; the completion carries the interval and the frame
    size.
  - Start: the commit, the alternate setting that carries the payload
    (SET_INTERFACE; ErrorNoSpace when the bus has not the bandwidth),
    then the stream into the frame pool the relay named. Stop: the
    stream stopped, setting 0.
  - Controls: GET_CUR and the range (GET_MIN, GET_MAX, GET_RES,
    GET_DEF), SET_CUR; the exposure mode as the kernel's build maps it.

  One relay call (configure, start, stop, a control) at a time, as the
  relay sends them; fill reads go to the stream.
}
unit UsbVideo.Driver;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls,
  Driver.Objects,
  Driver.UsbBus,
  Driver.UsbClass,
  Drivers.UvcDescriptors,
  Drivers.UvcControls,
  Drivers.UvcModes,
  Drivers.UvcMetadata,
  UsbVideo.Stream,
  UsbVideo.Metadata;

type
  TCallKind = (CallNone, CallConfigure, CallStart, CallStop, CallGetControl, CallSetControl);

  TUsbVideoDriver = class(TUsbClassDriver)
  private
    FVideo: TUvcFunction;
    FHaveVideo: Boolean;
    FModes: array[0..UvcMaximumModes - 1] of TAbiCameraMode;
    FModeCount: Integer;
    FModeFrames: TUvcModeFrames;
    FEventReads: array of TDriverRequest;
    FEvents: array of TAbiDriverCameraEvent;
    FStream: TUvcStream;
    { The function's second stream (Drivers.UvcMetadata), if the grant
      has its interface. }
    FMetadataStream: TUvcMetadataStream;
    FHaveMetadata: Boolean;
    FMetadata: TUvcMetadataReader;
    FStopsWaiting: Integer;
    { The relay's call being carried out. }
    FCall: TDriverRequest;
    FCallKind: TCallKind;
    FAsked: TUvcStreamingControl;
    FAnswer: TUvcStreamingControl;
    FCommitted: TUvcStreamingControl;
    FConfigured: Boolean;
    FFrameIndex: Integer;
    FExpectedBytes: LongWord;
    FFrameBytes: LongWord;
    FAlternate: Integer;
    FSerial: LongWord;
    FControlInfo: TUvcControlInfo;
    FControl: TAbiCameraControl;
    FControlWaiting: Integer;
    FControlFailed: Boolean;
    function IsSuperSpeed: Boolean;
    procedure PublishCamera;
    procedure SendEvents;
    procedure FinishCall(Status: LongInt; Information: Int64);
    procedure StreamingControl(Tag: QWord; Request, Selector: Byte; const Control: TUvcStreamingControl);
    procedure StartConfigure;
    procedure StartStream;
    procedure StopStream;
    procedure StartGetControl;
    procedure StartSetControl;
    procedure ControlRead(Tag: QWord; Request: Byte);
    procedure ConfigurationRead(const Completion: TUsbCompletion);
    procedure ConfigurationArrived(const Data: TBytes);
    procedure ProbeAnswered(const Completion: TUsbCompletion);
    procedure Committed(const Completion: TUsbCompletion);
    procedure SettingSelected(const Completion: TUsbCompletion);
    procedure MetadataSettingSelected(const Completion: TUsbCompletion);
    procedure StopDone;
    function GrantHasInterface(Number: Byte): Boolean;
    procedure ControlValueRead(const Completion: TUsbCompletion);
    procedure FrameDone(const Request: TDriverRequest; Status: LongInt; const Frame: TAbiDriverCameraFrame);
  protected
    function ClassKind: LongWord; override;
    function StartUsb: LongInt; override;
    procedure UsbCompleted(const Completion: TUsbCompletion); override;
    procedure ClassRequest(const Request: TDriverRequest); override;
    procedure CancelRequest(RequestId: QWord); override;
  public
    destructor Destroy; override;
    function Name: string; override;
    function Version: string; override;
    procedure SurpriseRemoved; override;
    { For tests. }
    function ModeCount: Integer;
    function Streaming: Boolean;
    function Statistics: TAbiCameraStatistics;
    function Metadata: TUvcMetadataReader;
    function HasMetadata: Boolean;
  end;

implementation

const
  TagConfiguration = 1;
  TagProbeSet = 2;
  TagProbeGet = 3;
  TagCommit = 4;
  TagSetInterface = 5;
  TagStopInterface = 6;
  TagControlSet = 7;
  TagExposureModes = 8;
  TagMetadataSetting = 9;
  TagMetadataStop = 10;
  TagMetadataUndo = 11;
  { GET_CUR, GET_MIN, GET_MAX, GET_RES, GET_DEF: TagControlRead + 0..4. }
  TagControlRead = 16;
  UsbDescriptorConfiguration = 2;
  UsbSpeedSuperSpeed = 4;

  ControlRequests: array[0..4] of Byte = (UvcRequestGetCurrent, UvcRequestGetMinimum, UvcRequestGetMaximum,
    UvcRequestGetResolution, UvcRequestGetDefault);

destructor TUsbVideoDriver.Destroy;
begin
  FMetadata.Free;
  FStream.Free;
  inherited Destroy;
end;

function TUsbVideoDriver.Name: string;
begin
  Result := 'usb-video';
end;

function TUsbVideoDriver.Version: string;
begin
  Result := '1.0.0';
end;

function TUsbVideoDriver.ClassKind: LongWord;
begin
  Result := DriverClassCamera;
end;

function TUsbVideoDriver.IsSuperSpeed: Boolean;
begin
  Result := FUsbDescription.Speed >= UsbSpeedSuperSpeed;
end;

function TUsbVideoDriver.ModeCount: Integer;
begin
  Result := FModeCount;
end;

function TUsbVideoDriver.Streaming: Boolean;
begin
  Result := (FStream <> nil) and FStream.Streaming;
end;

function TUsbVideoDriver.Statistics: TAbiCameraStatistics;
begin
  if FStream <> nil then
    Result := FStream.Statistics
  else
    Result := Default(TAbiCameraStatistics);
end;

function TUsbVideoDriver.Metadata: TUvcMetadataReader;
begin
  Result := FMetadata;
end;

function TUsbVideoDriver.HasMetadata: Boolean;
begin
  Result := FHaveMetadata;
end;

function TUsbVideoDriver.GrantHasInterface(Number: Byte): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to FUsbDescription.ClaimedCount - 1 do
    if (Index <= High(FUsbDescription.Claimed)) and (FUsbDescription.Claimed[Index] = Number) then
      Exit(True);
  Result := False;
end;

function TUsbVideoDriver.StartUsb: LongInt;
var
  Length: LongWord;
  Data: TBytes;
begin
  if FUsbDescription.ClaimedCount = 0 then
  begin
    Say('the grant has no streaming interface');
    Exit(ErrorNoDevice);
  end;
  FStream := TUvcStream.Create(FUsb, @FrameDone);
  FMetadata := TUvcMetadataReader.Create(FUsb);
  { The whole descriptor from the grant (a camera with many modes has
    more than a transfer moves). }
  Result := FUsb.ReadConfiguration(Data);
  if Result = ErrorNone then
  begin
    ConfigurationArrived(Data);
    Exit;
  end;
  Length := FUsbDescription.ConfigurationLength;
  if (Length = 0) or (Length > UsbMaximumTransfer) then
  begin
    if Length > UsbMaximumTransfer then
      Say(Format('the configuration descriptor has %d bytes: reading the first %d', [Length, UsbMaximumTransfer]));
    Length := UsbMaximumTransfer;
  end;
  Submit(UsbControlTransfer(TagConfiguration, UsbDirectionIn, UsbRequestGetDescriptor,
    UsbDescriptorConfiguration shl 8, 0, nil, Length));
  Result := ErrorNone;
end;

{ --- The camera and its modes ------------------------------------------------- }

procedure TUsbVideoDriver.ConfigurationRead(const Completion: TUsbCompletion);
begin
  if (Completion.Status <> ErrorNone) or (Length(Completion.Data) = 0) then
  begin
    Say(Format('the configuration descriptor could not be read (error %d)', [Completion.Status]));
    Exit;
  end;
  ConfigurationArrived(Completion.Data);
end;

procedure TUsbVideoDriver.ConfigurationArrived(const Data: TBytes);
begin
  if (Length(Data) = 0) or
     not ParseUvcFunction(@Data[0], Length(Data), FUsbDescription.InterfaceNumber, FVideo) then
  begin
    Say('no video function with a streaming format');
    Exit;
  end;
  FModeCount := ListUvcModes(FVideo, @FModes[0], UvcMaximumModes, FModeFrames);
  if FModeCount = 0 then
  begin
    Say('no mode a program can use');
    Exit;
  end;
  FHaveVideo := True;
  FHaveMetadata := FindUvcMetadataStream(@Data[0], Length(Data), FUsbDescription.InterfaceNumber,
    FVideo.StreamingInterface, FMetadataStream) and GrantHasInterface(FMetadataStream.InterfaceNumber);
  Say(Format('UVC %x.%.2x camera %.4x:%.4x, %d modes (%d bytes of descriptors), streaming interface %d by %s',
    [FVideo.Version shr 8, FVideo.Version and $FF, FUsbDescription.Vendor, FUsbDescription.Product, FModeCount,
    Length(Data), FVideo.StreamingInterface, BoolToStr(FVideo.StreamsByBulk, 'bulk', 'isochronous') + ' transfers']));
  if FHaveMetadata then
    Say(Format('metadata stream on interface %d, setting %d, endpoint %.2xh (%d bytes an interval)',
      [FMetadataStream.InterfaceNumber, FMetadataStream.Setting, FMetadataStream.Endpoint,
      FMetadataStream.PacketBytes]));
  PublishCamera;
end;

procedure TUsbVideoDriver.PublishCamera;
var
  Event: TAbiDriverCameraEvent;
  First: Integer;
  Index: Integer;
  Location: string;
begin
  First := 0;
  repeat
    Event := Default(TAbiDriverCameraEvent);
    Event.Size := SizeOf(Event);
    if First = 0 then
      Event.Kind := DriverCameraEventPublished
    else
      Event.Kind := DriverCameraEventModes;
    Event.ModeTotal := FModeCount;
    Event.FirstMode := First;
    Event.ModeCount := FModeCount - First;
    if Event.ModeCount > DriverCameraEventModesEach then
      Event.ModeCount := DriverCameraEventModesEach;
    for Index := 0 to Event.ModeCount - 1 do
      Event.Modes[Index] := FModes[First + Index];
    Event.Description.Kind := CameraKindUsbVideo;
    Event.Description.Vendor := FUsbDescription.Vendor;
    Event.Description.Product := FUsbDescription.Product;
    Event.Description.Version := FVideo.Version;
    Event.Description.ModeCount := FModeCount;
    Event.Description.Controls := UvcControlMask(FVideo);
    Location := 'Port ' + StrPas(@FUsbDescription.Location[0]);
    if Length(Location) >= CameraNameLength then
      SetLength(Location, CameraNameLength - 1);
    if Location <> '' then
      Move(Location[1], Event.Description.Location[0], Length(Location));
    SetLength(FEvents, Length(FEvents) + 1);
    FEvents[High(FEvents)] := Event;
    Inc(First, Event.ModeCount);
  until First >= FModeCount;
  SendEvents;
end;

procedure TUsbVideoDriver.SendEvents;
var
  Request: TDriverRequest;
begin
  while (Length(FEventReads) > 0) and (Length(FEvents) > 0) do
  begin
    Request := FEventReads[0];
    Delete(FEventReads, 0, 1);
    Move(FEvents[0], Request.Data^, SizeOf(TAbiDriverCameraEvent));
    Delete(FEvents, 0, 1);
    Complete(Request, ErrorNone, SizeOf(TAbiDriverCameraEvent));
  end;
end;

{ --- The relay's calls ----------------------------------------------------- }

procedure TUsbVideoDriver.FinishCall(Status: LongInt; Information: Int64);
var
  Request: TDriverRequest;
begin
  if FCallKind = CallNone then
    Exit;
  Request := FCall;
  FCallKind := CallNone;
  Complete(Request, Status, Information);
end;

procedure TUsbVideoDriver.StreamingControl(Tag: QWord; Request, Selector: Byte; const Control: TUvcStreamingControl);
var
  Data: TBytes;
  Size: Integer;
begin
  Size := UvcStreamingControlLength(FVideo.Version);
  if Request = UvcRequestSetCurrent then
  begin
    SetLength(Data, Size);
    FillChar(Data[0], Size, 0);
    EncodeUvcStreamingControl(Control, @Data[0], Size);
    if not Submit(UsbControlTransfer(Tag, UsbTypeClass or UsbRecipientInterface, Request, Word(Selector) shl 8,
      FVideo.StreamingInterface, Data, Size)) then
      FinishCall(ErrorNoDevice, 0);
  end
  else if not Submit(UsbControlTransfer(Tag, UsbDirectionIn or UsbTypeClass or UsbRecipientInterface, Request,
    Word(Selector) shl 8, FVideo.StreamingInterface, nil, Size)) then
    FinishCall(ErrorNoDevice, 0);
end;

procedure TUsbVideoDriver.StartConfigure;
var
  ModeIndex: LongWord;
  Interval: LongWord;
  Frame: ^TUvcFrame;
begin
  ModeIndex := LongWord(QWord(FCall.Entry.Value) and $FFFFFFFF);
  Interval := LongWord(QWord(FCall.Entry.Value) shr 32);
  if Streaming then
    begin
      FinishCall(ErrorBusy, 0);
      Exit;
    end;
  if ModeIndex >= LongWord(FModeCount) then
    begin
      FinishCall(ErrorInvalidArgument, 0);
      Exit;
    end;
  FFrameIndex := FModeFrames[ModeIndex];
  Frame := @FVideo.Frames[FFrameIndex];
  PrepareUvcProbe(Frame^.FormatIndex, Frame^.Index, NearestUvcInterval(Frame^, Interval), FAsked);
  StreamingControl(TagProbeSet, UvcRequestSetCurrent, UvcStreamingProbe, FAsked);
end;

procedure TUsbVideoDriver.ProbeAnswered(const Completion: TUsbCompletion);
begin
  if FCallKind <> CallConfigure then
    Exit;
  if Completion.Status <> ErrorNone then
  begin
    Say(Format('the probe request failed (error %d)', [Completion.Status]));
    begin
      FinishCall(ErrorIo, 0);
      Exit;
    end;
  end;
  if Completion.Tag = TagProbeSet then
  begin
    StreamingControl(TagProbeGet, UvcRequestGetCurrent, UvcStreamingProbe, FAsked);
    Exit;
  end;
  DecodeUvcStreamingControl(@Completion.Data[0], Length(Completion.Data), FAnswer);
  if not UvcProbeIsUsable(FAsked, FAnswer) then
  begin
    Say('the camera answered the probe with another format or no payload size');
    begin
      FinishCall(ErrorInvalidArgument, 0);
      Exit;
    end;
  end;
  FFrameBytes := SettleUvcFrameBytes(FVideo, FFrameIndex, FAsked, FAnswer, FExpectedBytes);
  FCommitted := FAnswer;
  FConfigured := True;
  FinishCall(ErrorNone, Int64(QWord(FAnswer.FrameInterval) or (QWord(FFrameBytes) shl 32)));
end;

procedure TUsbVideoDriver.StartStream;
begin
  if not FConfigured then
    begin
      FinishCall(ErrorInvalidArgument, 0);
      Exit;
    end;
  FSerial := LongWord(QWord(FCall.Entry.Value) and $FFFFFFFF);
  StreamingControl(TagCommit, UvcRequestSetCurrent, UvcStreamingCommit, FCommitted);
end;

procedure TUsbVideoDriver.Committed(const Completion: TUsbCompletion);
var
  Fallback: Boolean;
  Status: LongInt;
begin
  if FCallKind <> CallStart then
    Exit;
  if Completion.Status <> ErrorNone then
  begin
    Say(Format('the commit request failed (error %d)', [Completion.Status]));
    begin
      FinishCall(ErrorIo, 0);
      Exit;
    end;
  end;
  if FVideo.StreamsByBulk then
  begin
    Status := FStream.Start(FSerial, FVideo.StreamingEndpoint, True, FCommitted.MaximumPayloadBytes, FExpectedBytes);
    begin
      FinishCall(Status, 0);
      Exit;
    end;
  end;
  if not ChooseUvcStreamingAlternate(FVideo, FCommitted.MaximumPayloadBytes, IsSuperSpeed, FAlternate, Fallback) then
  begin
    Say('no isochronous streaming setting');
    begin
      FinishCall(ErrorUnsupported, 0);
      Exit;
    end;
  end;
  if Fallback then
    Say('no alternate setting carries the bytes the camera asked for: using the largest');
  Status := FStream.OpenPool;
  if Status <> ErrorNone then
  begin
    Say(Format('no stream pool (error %d)', [Status]));
    FinishCall(Status, 0);
    Exit;
  end;
  if not Submit(UsbSetInterfaceTransfer(TagSetInterface, FVideo.StreamingInterface,
    FVideo.Alternates[FAlternate].Setting)) then
    FinishCall(ErrorNoDevice, 0);
end;

procedure TUsbVideoDriver.SettingSelected(const Completion: TUsbCompletion);
var
  Alternate: TUvcAlternate;
  Bandwidth: LongWord;
  Status: LongInt;
begin
  if FCallKind <> CallStart then
    Exit;
  Alternate := FVideo.Alternates[FAlternate];
  if Completion.Status <> ErrorNone then
  begin
    if Completion.Status = ErrorNoSpace then
      Say(Format('setting %d: the bus has not the bandwidth', [Alternate.Setting]))
    else
      Say(Format('the camera refused setting %d (error %d)', [Alternate.Setting, Completion.Status]));
    begin
      FinishCall(Completion.Status, 0);
      Exit;
    end;
  end;
  Bandwidth := UvcAlternateBandwidth(Alternate, IsSuperSpeed);
  Status := FStream.Start(FSerial, Alternate.Endpoint, False, Bandwidth, FExpectedBytes);
  if Status <> ErrorNone then
  begin
    Say(Format('the stream could not start (error %d)', [Status]));
    Submit(UsbSetInterfaceTransfer(TagStopInterface, FVideo.StreamingInterface, 0));
    begin
      FinishCall(Status, 0);
      Exit;
    end;
  end;
  Say(Format('streaming %dx%d interval %d, setting %d (%d bytes an interval, %d asked), frames up to %d bytes',
    [FVideo.Frames[FFrameIndex].Width, FVideo.Frames[FFrameIndex].Height, FCommitted.FrameInterval, Alternate.Setting,
    Bandwidth, FCommitted.MaximumPayloadBytes, FCommitted.MaximumFrameBytes]));
  { The second stream beside it, on its own endpoint. }
  if FHaveMetadata and Submit(UsbSetInterfaceTransfer(TagMetadataSetting, FMetadataStream.InterfaceNumber,
    FMetadataStream.Setting)) then
    Exit;
  FinishCall(ErrorNone, 0);
end;

procedure TUsbVideoDriver.MetadataSettingSelected(const Completion: TUsbCompletion);
var
  Status: LongInt;
begin
  if FCallKind <> CallStart then
    Exit;
  { The pictures stream either way: the metadata is extra. }
  if Completion.Status = ErrorNoSpace then
    Say(Format('metadata setting %d: the bus has not the bandwidth beside the video', [FMetadataStream.Setting]))
  else if Completion.Status <> ErrorNone then
    Say(Format('the camera refused metadata setting %d (error %d)', [FMetadataStream.Setting, Completion.Status]))
  else
  begin
    Status := FMetadata.Start(FMetadataStream);
    if Status = ErrorNone then
      Say(Format('metadata streaming on endpoint %.2xh beside the video', [FMetadataStream.Endpoint]))
    else
    begin
      Say(Format('the metadata stream could not start (error %d)', [Status]));
      Submit(UsbSetInterfaceTransfer(TagMetadataUndo, FMetadataStream.InterfaceNumber, 0));
    end;
  end;
  FinishCall(ErrorNone, 0);
end;

procedure TUsbVideoDriver.StopDone;
begin
  if FCallKind <> CallStop then
    Exit;
  Dec(FStopsWaiting);
  if FStopsWaiting <= 0 then
    FinishCall(ErrorNone, 0);
end;

procedure TUsbVideoDriver.StopStream;
begin
  FStream.Stop;
  FStopsWaiting := 0;
  if FMetadata.Streaming then
  begin
    FMetadata.Stop;
    Say('metadata stream: ' + FMetadata.Summary);
    if not FGone and Submit(UsbSetInterfaceTransfer(TagMetadataStop, FMetadataStream.InterfaceNumber, 0)) then
      Inc(FStopsWaiting);
  end;
  if not FVideo.StreamsByBulk and not FGone and
     Submit(UsbSetInterfaceTransfer(TagStopInterface, FVideo.StreamingInterface, 0)) then
    Inc(FStopsWaiting);
  if FStopsWaiting = 0 then
    FinishCall(ErrorNone, 0);
end;

{ --- Controls ---------------------------------------------------------------- }

procedure TUsbVideoDriver.ControlRead(Tag: QWord; Request: Byte);
begin
  if Submit(UsbControlTransfer(Tag, UsbDirectionIn or UsbTypeClass or UsbRecipientInterface, Request,
    Word(FControlInfo.Selector) shl 8, UvcControlIndex(FVideo, FControlInfo), nil, FControlInfo.Size)) then
    Inc(FControlWaiting);
end;

procedure TUsbVideoDriver.StartGetControl;
var
  Index: Integer;
begin
  FControl := Default(TAbiCameraControl);
  FControl.Control := LongWord(FCall.Entry.Value);
  if (FCall.Data = nil) or (FCall.Entry.BufferLength < SizeOf(TAbiCameraControl)) then
    begin
      FinishCall(ErrorInvalidArgument, 0);
      Exit;
    end;
  if not FindUvcControl(FControl.Control, FControlInfo) or not UvcControlPresent(FVideo, FControlInfo) then
    begin
      FinishCall(ErrorUnsupported, 0);
      Exit;
    end;
  FControlWaiting := 0;
  FControlFailed := False;
  for Index := 0 to High(ControlRequests) do
    if (FControl.Control <> CameraControlExposureAuto) or (Index in [0, 4]) then
      ControlRead(TagControlRead + QWord(Index), ControlRequests[Index]);
  if FControlWaiting = 0 then
    FinishCall(ErrorNoDevice, 0);
end;

procedure TUsbVideoDriver.ControlValueRead(const Completion: TUsbCompletion);
var
  Value: LongInt;
  Which: Integer;
  Modes: Byte;
  Data: TBytes;
begin
  if Completion.Tag = TagExposureModes then
  begin
    if FCallKind <> CallSetControl then
      Exit;
    Modes := 0;
    if (Completion.Status = ErrorNone) and (Length(Completion.Data) > 0) then
      Modes := Completion.Data[0];
    FControl.Value := UvcExposureModeFor(FControl.Value <> 0, Modes);
    SetLength(Data, FControlInfo.Size);
    EncodeUvcControlValue(FControl.Value, FControlInfo.Size, @Data[0]);
    if not Submit(UsbControlTransfer(TagControlSet, UsbTypeClass or UsbRecipientInterface, UvcRequestSetCurrent,
      Word(FControlInfo.Selector) shl 8, UvcControlIndex(FVideo, FControlInfo), Data, FControlInfo.Size)) then
      FinishCall(ErrorNoDevice, 0);
    Exit;
  end;
  if FCallKind <> CallGetControl then
    Exit;
  Which := LongInt(Completion.Tag - TagControlRead);
  Dec(FControlWaiting);
  if (Completion.Status = ErrorNone) and (Length(Completion.Data) >= FControlInfo.Size) then
  begin
    Value := DecodeUvcControlValue(@Completion.Data[0], FControlInfo.Size, FControlInfo.IsSigned);
    if FControl.Control = CameraControlExposureAuto then
      Value := Ord(UvcExposureModeIsAuto(Byte(Value)));
    case Which of
      0: FControl.Value := Value;
      1: FControl.Minimum := Value;
      2: FControl.Maximum := Value;
      3: FControl.Step := Value;
      4: FControl.DefaultValue := Value;
    end;
  end
  else if Which = 0 then
    FControlFailed := True;
  if FControlWaiting > 0 then
    Exit;
  if FControlFailed then
    begin
      FinishCall(ErrorIo, 0);
      Exit;
    end;
  if FControl.Control = CameraControlExposureAuto then
  begin
    FControl.Minimum := 0;
    FControl.Maximum := 1;
    FControl.Step := 1;
  end;
  if FControl.Step = 0 then
    FControl.Step := 1;
  Move(FControl, FCall.Data^, SizeOf(TAbiCameraControl));
  FinishCall(ErrorNone, SizeOf(TAbiCameraControl));
end;

procedure TUsbVideoDriver.StartSetControl;
var
  Data: TBytes;
begin
  if (FCall.Data = nil) or (FCall.Entry.BufferLength < SizeOf(TAbiCameraControl)) then
    begin
      FinishCall(ErrorInvalidArgument, 0);
      Exit;
    end;
  Move(FCall.Data^, FControl, SizeOf(TAbiCameraControl));
  if not FindUvcControl(FControl.Control, FControlInfo) or not UvcControlPresent(FVideo, FControlInfo) then
    begin
      FinishCall(ErrorUnsupported, 0);
      Exit;
    end;
  if FControl.Control = CameraControlExposureAuto then
  begin
    { GET_RES of the mode control is the bitmap of modes it takes. }
    if not Submit(UsbControlTransfer(TagExposureModes, UsbDirectionIn or UsbTypeClass or UsbRecipientInterface,
      UvcRequestGetResolution, Word(FControlInfo.Selector) shl 8, UvcControlIndex(FVideo, FControlInfo), nil,
      FControlInfo.Size)) then
      FinishCall(ErrorNoDevice, 0);
    Exit;
  end;
  SetLength(Data, FControlInfo.Size);
  EncodeUvcControlValue(FControl.Value, FControlInfo.Size, @Data[0]);
  if not Submit(UsbControlTransfer(TagControlSet, UsbTypeClass or UsbRecipientInterface, UvcRequestSetCurrent,
    Word(FControlInfo.Selector) shl 8, UvcControlIndex(FVideo, FControlInfo), Data, FControlInfo.Size)) then
    FinishCall(ErrorNoDevice, 0);
end;

{ --- Requests and completions -------------------------------------------------- }

procedure TUsbVideoDriver.ClassRequest(const Request: TDriverRequest);
var
  Kind: TCallKind;
begin
  if (Request.Entry.Operation = DriverRequestRead) and (Request.Entry.Code = DriverControlCameraEvent) then
  begin
    if (Request.Data = nil) or (Request.Entry.BufferLength < SizeOf(TAbiDriverCameraEvent)) then
    begin
      Complete(Request, ErrorInvalidArgument, 0);
      Exit;
    end;
    SetLength(FEventReads, Length(FEventReads) + 1);
    FEventReads[High(FEventReads)] := Request;
    SendEvents;
    Exit;
  end;
  if (Request.Entry.Operation = DriverRequestRead) and (Request.Entry.Code = DriverControlCameraFill) then
  begin
    FStream.TakeFill(Request);
    Exit;
  end;
  case Request.Entry.Code of
    DriverControlCameraConfigure: Kind := CallConfigure;
    DriverControlCameraStart: Kind := CallStart;
    DriverControlCameraStop: Kind := CallStop;
    DriverControlCameraGetControl: Kind := CallGetControl;
    DriverControlCameraSetControl: Kind := CallSetControl;
  else
    Complete(Request, ErrorUnsupported, 0);
    Exit;
  end;
  if FGone then
  begin
    if Kind = CallStop then
      Complete(Request, ErrorNone, 0)
    else
      Complete(Request, ErrorNoDevice, 0);
    Exit;
  end;
  if not FHaveVideo or (FCallKind <> CallNone) then
  begin
    Complete(Request, ErrorBusy, 0);
    Exit;
  end;
  FCall := Request;
  FCallKind := Kind;
  case Kind of
    CallConfigure: StartConfigure;
    CallStart: StartStream;
    CallStop: StopStream;
    CallGetControl: StartGetControl;
    CallSetControl: StartSetControl;
  end;
end;

procedure TUsbVideoDriver.UsbCompleted(const Completion: TUsbCompletion);
begin
  if (FStream <> nil) and FStream.TakeCompletion(Completion) then
    Exit;
  if (FMetadata <> nil) and FMetadata.TakeCompletion(Completion) then
    Exit;
  case Completion.Tag of
    TagConfiguration: ConfigurationRead(Completion);
    TagProbeSet, TagProbeGet: ProbeAnswered(Completion);
    TagCommit: Committed(Completion);
    TagSetInterface: SettingSelected(Completion);
    TagStopInterface, TagMetadataStop: StopDone;
    TagMetadataSetting: MetadataSettingSelected(Completion);
    TagControlSet:
      if FCallKind = CallSetControl then
        if Completion.Status = ErrorNone then
          FinishCall(ErrorNone, 0)
        else
          FinishCall(ErrorIo, 0);
    TagExposureModes, TagControlRead..TagControlRead + 4: ControlValueRead(Completion);
  end;
end;

procedure TUsbVideoDriver.FrameDone(const Request: TDriverRequest; Status: LongInt;
  const Frame: TAbiDriverCameraFrame);
begin
  if Status <> ErrorNone then
  begin
    Complete(Request, Status, 0);
    Exit;
  end;
  Move(Frame, Request.Data^, SizeOf(TAbiDriverCameraFrame));
  if FCompleter <> nil then
    FCompleter.CompleteWithTime(Request, ErrorNone, SizeOf(TAbiDriverCameraFrame), Frame.ReportTime)
  else
    Complete(Request, ErrorNone, SizeOf(TAbiDriverCameraFrame));
end;

procedure TUsbVideoDriver.CancelRequest(RequestId: QWord);
var
  Index: LongInt;
  Request: TDriverRequest;
begin
  for Index := 0 to High(FEventReads) do
    if FEventReads[Index].Entry.RequestId = RequestId then
    begin
      Request := FEventReads[Index];
      Delete(FEventReads, Index, 1);
      Complete(Request, ErrorInterrupted, 0);
      Exit;
    end;
  if (FStream <> nil) and FStream.CancelFill(RequestId) then
    Exit;
  if (FCallKind <> CallNone) and (FCall.Entry.RequestId = RequestId) then
    FinishCall(ErrorInterrupted, 0);
end;

procedure TUsbVideoDriver.SurpriseRemoved;
begin
  inherited SurpriseRemoved;
  if FStream <> nil then
    FStream.Stop;
  if FMetadata <> nil then
    FMetadata.Stop;
  FinishCall(ErrorNoDevice, 0);
end;

end.
