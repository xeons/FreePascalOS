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
  The usb-video package (UsbVideo.Driver, the user-mode build of the
  UVC driver) against the modelled camera the QEMU tests stream from
  (Relay.VirtualCameraModel): the camera published with its modes,
  probe and commit, the streaming setting chosen and selected, frames
  assembled from isochronous packets into the frame pool and completed
  with their sizes, flags and statistics, controls read and set,
  640x480 refused for bandwidth (ErrorNoSpace), packets lost, no fill
  posted (frames dropped), stopped; then the same run replayed on its
  bus capture (tools/CameraTest/captures/virtual-camera.txt, written
  anew with --record): every transfer the driver submits, isochronous
  ones with their packets, checked against the recording.
}
unit UvcUserModeTests;

{$mode objfpc}
{$H+}

interface

procedure TestUvcUserMode;

implementation

uses
  SysUtils,
  Classes,
  Abi.SystemCalls,
  CameraTestChecks,
  Driver.Objects,
  Driver.UsbBus,
  Driver.UsbClass,
  Driver.UsbReplay,
  Relay.VirtualCameraModel,
  Drivers.UsbFunctionInterfaces,
  Drivers.UvcMetadata,
  UsbVideo.Driver;

const
  CaptureFile = 'tools/CameraTest/captures/virtual-camera.txt';
  BufferCount = 4;
  BufferBytes = 640 * 480 * 2;
  PoolSerial = 7;
  MicroframesEachFrame = 266;
  ModeSmall = 0;
  ModeMiddle = 1;
  ModeLarge = 2;
  ModeTotal = 3 + VirtualCameraMjpegFrames;

type
  TCameraBus = class(TModelUsbBus)
  protected
    function AnswerControl(Setup: QWord; const Data: TBytes; out Answer: TBytes): LongInt; override;
    function SelectSetting(InterfaceNumber, Setting: Byte): LongInt; override;
    function FillIsochronous(Endpoint: Byte; Data: PByte; Capacity: LongWord): LongWord; override;
    procedure MissMicroframe(Endpoint: Byte); override;
  public
    Model: TVirtualCameraModel;
    constructor Create;
  end;

  TCompleted = record
    RequestId: QWord;
    Status: LongInt;
    Value: Int64;
    ReportTime: QWord;
    Data: TBytes;
  end;

  TCompleter = class(TRequestCompleter)
  public
    Items: array of TCompleted;
    procedure Complete(const Request: TDriverRequest; Status: LongInt; Value: Int64); override;
    procedure CompleteWithTime(const Request: TDriverRequest; Status: LongInt; Value: Int64; ReportTime: QWord);
      override;
    function Take(Id: QWord; out Item: TCompleted): Boolean;
  end;

  { A request whose buffer lives as long as the run. }
  TAsked = class
  public
    Request: TDriverRequest;
    Buffer: TBytes;
    constructor Create(Id: QWord; Operation, Code: LongWord; Value: Int64; Length: LongWord);
  end;

  TRun = record
    Driver: TUsbVideoDriver;
    Bus: TUsbDeviceBus;
    Model: TCameraBus;
    Replay: TReplayUsbBus;
    Completer: TCompleter;
    Asked: TList;
    NextId: QWord;
    { Fills: the request ids posted, by buffer. }
    Fills: array[0..BufferCount - 1] of QWord;
    NextBuffer: LongWord;
    Frames: LongInt;
    FramesInOrder: Boolean;
    LastNumber: LongInt;
    BadFrames: LongInt;
    WrongSizes: LongInt;
    LastStatistics: TAbiCameraStatistics;
    LastReportTime: QWord;
  end;

var
  TestTime: QWord = 1000;

function TestClock: QWord;
begin
  Result := TestTime;
end;

constructor TCameraBus.Create;
var
  Description: TAbiGrantUsbDescription;
  Length: LongWord;
begin
  Description := Default(TAbiGrantUsbDescription);
  Description.Size := SizeOf(Description);
  Description.Speed := 3;
  Description.Vendor := VirtualCameraVendor;
  Description.Product := VirtualCameraProduct;
  Description.InterfaceNumber := VirtualCameraControlInterface;
  Description.InterfaceClass := $0E;
  Description.InterfaceSubclass := $01;
  Description.ClaimedCount := 2;
  Description.Claimed[0] := VirtualCameraStreamingInterface;
  Description.Claimed[1] := VirtualCameraMetadataInterface;
  VirtualCameraConfiguration(Length);
  Description.ConfigurationLength := Length;
  StrPLCopy(@Description.Location[0], 'v3', High(Description.Location));
  inherited Create(Description);
  InitializeVirtualCamera(Model);
end;

function TCameraBus.AnswerControl(Setup: QWord; const Data: TBytes; out Answer: TBytes): LongInt;
var
  Buffer: TBytes;
  Moved: LongWord;
begin
  SetLength(Buffer, 65536);
  FillChar(Buffer[0], Length(Buffer), 0);
  if Length(Data) > 0 then
    Move(Data[0], Buffer[0], Length(Data));
  Result := AnswerVirtualCameraControl(Model, Setup, @Buffer[0], Moved);
  Answer := nil;
  if (Result = ErrorNone) and ((Byte(Setup) and $80) <> 0) then
  begin
    SetLength(Answer, Moved);
    if Moved > 0 then
      Move(Buffer[0], Answer[0], Moved);
  end;
end;

function TCameraBus.SelectSetting(InterfaceNumber, Setting: Byte): LongInt;
var
  Bytes: LongWord;
begin
  { What the relay's virtual camera does: the bus fits
    VirtualCameraBusBytes a microframe over both streams. }
  if InterfaceNumber = VirtualCameraMetadataInterface then
    Bytes := VirtualCameraEndpointBytes(InterfaceNumber, Setting) +
      VirtualCameraEndpointBytes(VirtualCameraStreamingInterface, Model.Setting)
  else
    Bytes := VirtualCameraEndpointBytes(InterfaceNumber, Setting) +
      VirtualCameraEndpointBytes(VirtualCameraMetadataInterface, Model.MetadataSetting);
  if Bytes > VirtualCameraBusBytes then
    Exit(ErrorNoSpace);
  { The relay opens an isochronous setting's endpoints into the stream
    pool: none, no setting. }
  if (Setting <> 0) and (StreamPool = nil) then
    Exit(ErrorInvalidArgument);
  Result := SelectVirtualCameraSetting(Model, InterfaceNumber, Setting);
end;

function TCameraBus.FillIsochronous(Endpoint: Byte; Data: PByte; Capacity: LongWord): LongWord;
begin
  if Endpoint = VirtualCameraMetadataEndpoint then
    Exit(NextVirtualCameraMetadata(Model, Data, Capacity));
  if Model.Setting = 0 then
    Exit(0);
  Result := NextVirtualCameraPayload(Model, Data, Capacity);
end;

procedure TCameraBus.MissMicroframe(Endpoint: Byte);
begin
  if Endpoint = VirtualCameraMetadataEndpoint then
    SkipVirtualCameraMetadata(Model)
  else if Model.Setting <> 0 then
    SkipVirtualCameraMicroframe(Model);
end;

procedure TCompleter.Complete(const Request: TDriverRequest; Status: LongInt; Value: Int64);
begin
  CompleteWithTime(Request, Status, Value, 0);
end;

procedure TCompleter.CompleteWithTime(const Request: TDriverRequest; Status: LongInt; Value: Int64; ReportTime: QWord);
var
  Item: TCompleted;
begin
  Item := Default(TCompleted);
  Item.RequestId := Request.Entry.RequestId;
  Item.Status := Status;
  Item.Value := Value;
  Item.ReportTime := ReportTime;
  if (Request.Data <> nil) and (Request.Entry.BufferLength > 0) then
  begin
    SetLength(Item.Data, Request.Entry.BufferLength);
    Move(Request.Data^, Item.Data[0], Request.Entry.BufferLength);
  end;
  Insert(Item, Items, Length(Items));
end;

function TCompleter.Take(Id: QWord; out Item: TCompleted): Boolean;
var
  Index: LongInt;
begin
  Item := Default(TCompleted);
  for Index := 0 to High(Items) do
    if Items[Index].RequestId = Id then
    begin
      Item := Items[Index];
      Delete(Items, Index, 1);
      Exit(True);
    end;
  Result := False;
end;

constructor TAsked.Create(Id: QWord; Operation, Code: LongWord; Value: Int64; Length: LongWord);
begin
  inherited Create;
  Request := Default(TDriverRequest);
  Request.Entry.RequestId := Id;
  Request.Entry.Operation := Operation;
  Request.Entry.Code := Code;
  Request.Entry.Value := Value;
  Request.Entry.BufferLength := Length;
  SetLength(Buffer, Length);
  if Length > 0 then
  begin
    FillChar(Buffer[0], Length, 0);
    Request.Data := @Buffer[0];
  end;
end;

procedure Settle(var Run: TRun);
var
  Round: LongInt;
begin
  for Round := 1 to 64 do
    Run.Driver.ServeBus;
end;

function Ask(var Run: TRun; Operation, Code: LongWord; Value: Int64; Length: LongWord): TAsked;
begin
  Inc(Run.NextId);
  Result := TAsked.Create(Run.NextId, Operation, Code, Value, Length);
  Run.Asked.Add(Result);
  Run.Driver.StartRequest(Result.Request);
  Settle(Run);
end;

{ Asks and takes the completion (False: none came). }
function Call(var Run: TRun; Operation, Code: LongWord; Value: Int64; Length: LongWord; out Item: TCompleted): Boolean;
var
  Asked: TAsked;
begin
  Asked := Ask(Run, Operation, Code, Value, Length);
  Result := Run.Completer.Take(Asked.Request.Entry.RequestId, Item);
end;

procedure PostFill(var Run: TRun);
var
  Buffer: LongWord;
begin
  Buffer := Run.NextBuffer;
  Run.NextBuffer := (Run.NextBuffer + 1) mod BufferCount;
  Run.Fills[Buffer] := Ask(Run, DriverRequestRead, DriverControlCameraFill,
    Int64(QWord(Buffer) or (QWord(PoolSerial) shl 32)), SizeOf(TAbiDriverCameraFrame)).Request.Entry.RequestId;
end;

{ Fills completed: checked, posted again (Repost). }
procedure TakeFrames(var Run: TRun; Repost: Boolean);
var
  Buffer: LongInt;
  Item: TCompleted;
  Frame: TAbiDriverCameraFrame;
  Pool: TClassPool;
  Number: LongInt;
begin
  for Buffer := 0 to BufferCount - 1 do
    if (Run.Fills[Buffer] <> 0) and Run.Completer.Take(Run.Fills[Buffer], Item) then
    begin
      Run.Fills[Buffer] := 0;
      if (Item.Status = ErrorNone) and (Length(Item.Data) >= SizeOf(Frame)) then
      begin
        Move(Item.Data[0], Frame, SizeOf(Frame));
        Inc(Run.Frames);
        Run.LastStatistics := Frame.Statistics;
        Run.LastReportTime := Item.ReportTime;
        if (Frame.Flags and CameraFrameError) <> 0 then
          Inc(Run.BadFrames)
        else if Frame.BytesUsed <> 160 * 120 * 2 then
          Inc(Run.WrongSizes)
        else if (Run.Model <> nil) and (Run.Bus.MapClassPool(PoolSerial, Pool) = ErrorNone) then
        begin
          { The model's frames start with their number. }
          Number := PLongInt(@Pool.Base[QWord(Buffer) * Pool.BufferBytes])^;
          if (Run.LastNumber >= 0) and (Number <> Run.LastNumber + 1) then
            Run.FramesInOrder := False;
          Run.LastNumber := Number;
        end;
      end;
      if Repost then
        PostFill(Run);
    end;
end;

procedure Advance(var Run: TRun; Microframes: LongInt; Repost: Boolean);
var
  Done: LongInt;
  Step: LongInt;
begin
  Done := 0;
  while Done < Microframes do
  begin
    Step := 32;
    if Step > Microframes - Done then
      Step := Microframes - Done;
    if Run.Model <> nil then
      Run.Model.ServeMicroframes(Step);
    Inc(TestTime, Step * 125 div 1000);
    Settle(Run);
    TakeFrames(Run, Repost);
    Inc(Done, Step);
  end;
end;

procedure ProvidePool(var Run: TRun);
begin
  if Run.Model <> nil then
    Run.Model.ProvideClassPool(PoolSerial, BufferCount, BufferBytes)
  else
    Run.Replay.ProvideClassPool(PoolSerial, BufferCount, BufferBytes);
end;

function EventOf(const Item: TCompleted): TAbiDriverCameraEvent;
begin
  Result := Default(TAbiDriverCameraEvent);
  if Length(Item.Data) >= SizeOf(Result) then
    Move(Item.Data[0], Result, SizeOf(Result));
end;

{ The scenario, on a model (checked in full) or a replay (the transfers
  checked by the bus). }
procedure RunCamera(var Run: TRun);
var
  Classes: TClassDeviceList;
  Item: TCompleted;
  Event: TAbiDriverCameraEvent;
  Control: TAbiCameraControl;
  Asked: TAsked;
  Live: Boolean;
  ConfigurationLength: LongWord;
begin
  Live := Run.Model <> nil;
  Run.Completer := TCompleter.Create;
  Run.Asked := TList.Create;
  Run.LastNumber := -1;
  Run.FramesInOrder := True;
  Run.Driver := TUsbVideoDriver.Create;
  Run.Driver.Clock := @TestClock;
  Run.Driver.Completer := Run.Completer;
  Check((Run.Driver.AddDevice(Run.Bus, 'usb:virtual-uvc-camera', 1, nil) = ErrorNone) and
    (Run.Driver.StartDevice(Classes) = ErrorNone) and (Classes.Count = 1) and
    (Classes.Classes[0] = DriverClassCamera), 'user mode: usb-video starts, a camera class device');
  Settle(Run);
  ProvidePool(Run);
  { The published camera. }
  Check(Call(Run, DriverRequestRead, DriverControlCameraEvent, 0, SizeOf(TAbiDriverCameraEvent), Item) and
    (Item.Status = ErrorNone), 'user mode: the camera event read completes');
  Event := EventOf(Item);
  if Live then
  begin
    CheckNumber(Event.Kind, DriverCameraEventPublished, 'user mode: the camera published');
    VirtualCameraConfiguration(ConfigurationLength);
    Check(ConfigurationLength > 4096, Format('user mode: the camera''s descriptors pass 4 KiB (%d bytes)',
      [ConfigurationLength]));
    CheckNumber(Event.ModeTotal, ModeTotal, 'user mode: every mode, past the first 4 KiB of descriptors');
    CheckNumber(Event.ModeCount, DriverCameraEventModesEach, 'user mode: the first event full');
    Check(Run.Driver.HasMetadata, 'user mode: the metadata stream found (interface 2)');
    CheckNumber(Event.Description.Vendor, VirtualCameraVendor, 'user mode: the vendor');
    CheckNumber(Event.Description.Version, $0110, 'user mode: UVC 1.1');
    CheckNumber(Event.Modes[0].Width, 160, 'user mode: mode 0 is 160 wide');
    CheckNumber(Event.Modes[2].Height, 480, 'user mode: mode 2 is 480 high');
    Check((Event.Description.Controls and (1 shl CameraControlBrightness)) <> 0,
      'user mode: brightness among the controls');
    Check(StrPas(@Event.Description.Location[0]) = 'Port v3', 'user mode: the location');
  end;
  Check(Call(Run, DriverRequestRead, DriverControlCameraEvent, 0, SizeOf(TAbiDriverCameraEvent), Item) and
    (Item.Status = ErrorNone), 'user mode: the second event read completes');
  Event := EventOf(Item);
  if Live then
  begin
    CheckNumber(Event.Kind, DriverCameraEventModes, 'user mode: the rest of the modes');
    CheckNumber(Event.FirstMode, DriverCameraEventModesEach, 'user mode: from where the first ended');
    CheckNumber(Event.ModeCount, ModeTotal - DriverCameraEventModesEach, 'user mode: the MJPEG modes after');
  end;
  Asked := Ask(Run, DriverRequestRead, DriverControlCameraEvent, 0, SizeOf(TAbiDriverCameraEvent));
  Check(not Run.Completer.Take(Asked.Request.Entry.RequestId, Item), 'user mode: a third event read waits');
  { Configure the large mode, start: no bandwidth. }
  Check(Call(Run, DriverRequestControl, DriverControlCameraConfigure, ModeLarge, 0, Item) and
    (Item.Status = ErrorNone), 'user mode: 640x480 configures');
  if Live then
  begin
    CheckNumber(LongWord(QWord(Item.Value) and $FFFFFFFF), VirtualCameraInterval, 'user mode: the interval agreed');
    CheckNumber(LongWord(QWord(Item.Value) shr 32), 640 * 480 * 2, 'user mode: the frame size settled');
  end;
  Check(Call(Run, DriverRequestControl, DriverControlCameraStart, PoolSerial, 0, Item),
    'user mode: 640x480 start answers');
  CheckNumber(Item.Status, ErrorNoSpace, 'user mode: 640x480 needs more than the bus has (ErrorNoSpace)');
  Check(not Run.Driver.Streaming, 'user mode: and does not stream');
  { The small mode streams. }
  Check(Call(Run, DriverRequestControl, DriverControlCameraConfigure, ModeSmall, 0, Item) and
    (Item.Status = ErrorNone), 'user mode: 160x120 configures');
  Check(Call(Run, DriverRequestControl, DriverControlCameraStart, PoolSerial, 0, Item) and
    (Item.Status = ErrorNone), 'user mode: 160x120 starts');
  Check(Run.Driver.Streaming, 'user mode: streaming');
  if Live then
  begin
    CheckNumber(Run.Model.Model.Setting, 1, 'user mode: setting 1 selected (512 bytes a microframe)');
    CheckNumber(Run.Model.Model.MetadataSetting, 1, 'user mode: the metadata''s setting 1 beside it');
    Check(Run.Driver.Metadata.Streaming, 'user mode: the metadata streams');
    CheckNumber(Run.Model.QueuedStreamPackets, 6 * 32 + 4 * 32,
      'user mode: 6 transfers of 32 packets queued for the video, 4 for the metadata');
  end;
  PostFill(Run);
  PostFill(Run);
  Advance(Run, MicroframesEachFrame * 5, True);
  if Live then
  begin
    Check(Run.Frames >= 3, Format('user mode: frames came (%d in 5 frame times)', [Run.Frames]));
    CheckNumber(Run.BadFrames, 0, 'user mode: no bad frames');
    CheckNumber(Run.WrongSizes, 0, 'user mode: every frame 160x120x2 bytes');
    Check(Run.FramesInOrder, 'user mode: the frames in order, none lost');
    CheckNumber(Run.Model.Missed, 0, 'user mode: no microframe without a packet');
    CheckNumber(Run.LastStatistics.LostPackets, 0, 'user mode: no packet lost');
    Check(Run.LastStatistics.Packets >= QWord(MicroframesEachFrame * 3), 'user mode: the packets counted');
    Check(Run.LastReportTime <> 0, 'user mode: frames carry the bus completion''s time');
    Check(Run.Driver.Metadata.Counts.Blocks >= 4, Format('user mode: metadata blocks came beside the frames (%d)',
      [Run.Driver.Metadata.Counts.Blocks]));
    CheckNumber(Run.Driver.Metadata.Counts.OutOfStep, 0, 'user mode: no metadata block lost');
    CheckNumber(Run.Driver.Metadata.Counts.Bytes, Run.Driver.Metadata.Counts.Blocks * VirtualCameraMetadataBlockBytes,
      'user mode: every metadata block whole');
  end;
  { Controls while streaming. }
  Check(Call(Run, DriverRequestRead, DriverControlCameraGetControl, CameraControlBrightness,
    SizeOf(TAbiCameraControl), Item) and (Item.Status = ErrorNone) and (Item.Value = SizeOf(TAbiCameraControl)),
    'user mode: brightness reads');
  if Live then
  begin
    Move(Item.Data[0], Control, SizeOf(Control));
    Check((Control.Minimum < Control.Maximum) and (Control.Value >= Control.Minimum) and
      (Control.Value <= Control.Maximum) and (Control.Step >= 1), 'user mode: brightness with its range');
  end;
  Asked := TAsked.Create(Run.NextId + 1, DriverRequestWrite, DriverControlCameraSetControl, CameraControlBrightness,
    SizeOf(TAbiCameraControl));
  Inc(Run.NextId);
  Run.Asked.Add(Asked);
  Control := Default(TAbiCameraControl);
  Control.Control := CameraControlBrightness;
  Control.Value := 7;
  Move(Control, Asked.Buffer[0], SizeOf(Control));
  Run.Driver.StartRequest(Asked.Request);
  Settle(Run);
  Check(Run.Completer.Take(Asked.Request.Entry.RequestId, Item) and (Item.Status = ErrorNone),
    'user mode: brightness set');
  if Live then
    CheckNumber(Run.Model.Model.ControlSets, 1, 'user mode: SET_CUR reached the camera');
  Check(Call(Run, DriverRequestRead, DriverControlCameraGetControl, CameraControlHue, SizeOf(TAbiCameraControl),
    Item) and (Item.Status = ErrorUnsupported), 'user mode: a control the camera has not is unsupported');
  { Packets lost: a frame goes bad, the stream goes on. }
  if Live then
    Run.Model.FailEvery := 100;
  Advance(Run, MicroframesEachFrame * 2, True);
  if Live then
  begin
    Run.Model.FailEvery := 0;
    Check(Run.LastStatistics.LostPackets > 0, 'user mode: lost packets counted');
    Check(Run.BadFrames > 0, 'user mode: frames with a lost packet are bad');
  end;
  { No fill posted: frames dropped. }
  Advance(Run, MicroframesEachFrame * 4, False);
  PostFill(Run);
  Advance(Run, MicroframesEachFrame * 2, False);
  if Live then
    Check(Run.LastStatistics.DroppedFrames > 0, 'user mode: frames with no buffer dropped');
  { Stop. }
  PostFill(Run);
  Check(Call(Run, DriverRequestControl, DriverControlCameraStop, PoolSerial, 0, Item) and (Item.Status = ErrorNone),
    'user mode: stop');
  Check(not Run.Driver.Streaming, 'user mode: stopped');
  if Live then
  begin
    CheckNumber(Run.Model.Model.Setting, 0, 'user mode: setting 0 again');
    CheckNumber(Run.Model.Model.MetadataSetting, 0, 'user mode: the metadata''s setting 0 again');
    CheckNumber(Run.Model.QueuedStreamPackets, 0, 'user mode: no transfer left');
  end;
  TakeFrames(Run, False);
  { 320x240 takes setting 2: the metadata does not fit beside it (each
    endpoint's bandwidth counted), the pictures stream without it. }
  Check(Call(Run, DriverRequestControl, DriverControlCameraConfigure, ModeMiddle, 0, Item) and
    (Item.Status = ErrorNone), 'user mode: 320x240 configures');
  Check(Call(Run, DriverRequestControl, DriverControlCameraStart, PoolSerial, 0, Item) and
    (Item.Status = ErrorNone), 'user mode: 320x240 starts');
  Check(Run.Driver.Streaming and not Run.Driver.Metadata.Streaming,
    'user mode: the video streams, the metadata (no bandwidth beside setting 2) does not');
  if Live then
  begin
    CheckNumber(Run.Model.Model.Setting, 2, 'user mode: setting 2 selected');
    CheckNumber(Run.Model.Model.MetadataSetting, 0, 'user mode: the metadata stays at setting 0');
    CheckNumber(Run.Model.QueuedStreamPackets, 6 * 32, 'user mode: only the video''s transfers queued');
  end;
  Advance(Run, MicroframesEachFrame * 2, False);
  Check(Call(Run, DriverRequestControl, DriverControlCameraStop, PoolSerial, 0, Item) and (Item.Status = ErrorNone),
    'user mode: stop again');
  if Live then
    CheckNumber(Run.Model.QueuedStreamPackets, 0, 'user mode: nothing left queued');
  Check(Call(Run, DriverRequestRead, DriverControlCameraFill, Int64(QWord(0) or (QWord(PoolSerial) shl 32)),
    SizeOf(TAbiDriverCameraFrame), Item) and (Item.Status = ErrorInterrupted),
    'user mode: a fill while stopped completes ErrorInterrupted');
end;

procedure FreeRun(var Run: TRun);
var
  Index: LongInt;
begin
  Run.Driver.Free;
  for Index := 0 to Run.Asked.Count - 1 do
    TAsked(Run.Asked[Index]).Free;
  Run.Asked.Free;
  Run.Completer.Free;
end;

{ The metadata stream found in the descriptors; blocks counted. }
procedure TestMetadataUnits;
var
  Data: PByte;
  Length: LongWord;
  Interfaces: TUsbFunctionInterfaces;
  Stream: TUvcMetadataStream;
  Counts: TUvcMetadataCounts;
  Payload: array[0..27] of Byte;

  procedure Send(Flags: Byte; Bytes: LongWord);
  begin
    FillChar(Payload, SizeOf(Payload), 0);
    Payload[0] := 12;
    Payload[1] := $80 or Flags;
    UvcMetadataPayloadArrived(Counts, @Payload[0], 12 + Bytes);
  end;

begin
  Data := VirtualCameraConfiguration(Length);
  FindUsbFunctionInterfaces(Data, Length, VirtualCameraControlInterface, Interfaces);
  CheckNumber(Interfaces.Count, 3, 'metadata: the function has three interfaces');
  Check(FindUvcMetadataStream(Data, Length, VirtualCameraControlInterface, VirtualCameraStreamingInterface, Stream),
    'metadata: the second streaming interface found');
  CheckNumber(Stream.InterfaceNumber, VirtualCameraMetadataInterface, 'metadata: interface 2');
  CheckNumber(Stream.Setting, 1, 'metadata: its setting 1');
  CheckNumber(Stream.Endpoint, VirtualCameraMetadataEndpoint, 'metadata: endpoint 82h');
  CheckNumber(Stream.PacketBytes, VirtualCameraMetadataBytes, 'metadata: 64 bytes an interval');
  Check(not FindUvcMetadataStream(Data, 200, VirtualCameraControlInterface, VirtualCameraStreamingInterface, Stream),
    'metadata: none in a descriptor cut short');
  ResetUvcMetadataCounts(Counts);
  Send($02, 16);
  Send($00, 0);
  Send($01, 8);
  Send($03, 8);
  { FID not toggled: a block's end was lost. }
  Send($03, 16);
  Send($40, 0);
  UvcMetadataPayloadArrived(Counts, @Payload[0], 1);
  CheckNumber(Counts.Blocks, 3, 'metadata: blocks end at EOF');
  CheckNumber(Counts.Bytes, 48, 'metadata: their bytes');
  CheckNumber(Counts.OutOfStep, 1, 'metadata: a block with FID not toggled');
  CheckNumber(Counts.Errors, 1, 'metadata: a payload with ERR');
  CheckNumber(Counts.Invalid, 1, 'metadata: a payload shorter than its header');
end;

procedure TestUvcUserMode;
var
  Run: TRun;
  Recording: TRecordingUsbBus;
  Capture: TStringList;
  Description: TAbiGrantUsbDescription;
begin
  TestMetadataUnits;
  Run := Default(TRun);
  Run.Model := TCameraBus.Create;
  Recording := TRecordingUsbBus.Create(Run.Model);
  Run.Bus := Recording;
  RunCamera(Run);
  Run.Model.DescribeUsb(Description);
  if ParamStr(1) = '--record' then
  begin
    ForceDirectories(ExtractFileDir(CaptureFile));
    Recording.Capture.SaveToFile(CaptureFile);
  end;
  FreeRun(Run);
  Recording.Free;
  Run.Model.Free;
  { The replay. }
  if not FileExists(CaptureFile) then
  begin
    Check(False, 'replay: ' + CaptureFile + ' is there (make it with --record)');
    Exit;
  end;
  Capture := TStringList.Create;
  Capture.LoadFromFile(CaptureFile);
  Run := Default(TRun);
  Run.Replay := TReplayUsbBus.Create(Description, Capture);
  Run.Bus := Run.Replay;
  RunCamera(Run);
  if Run.Replay.Mismatches > 0 then
    WriteLn('  replay: ', Run.Replay.FirstMismatch);
  CheckNumber(Run.Replay.Mismatches, 0, 'replay: usb-video submits what was recorded');
  Check(Run.Replay.Finished, Format('replay: all %d events played (at %d)', [Run.Replay.EventCount,
    Run.Replay.Position]));
  Check(Run.Frames > 0, Format('replay: frames assembled from the recorded packets (%d)', [Run.Frames]));
  FreeRun(Run);
  Run.Replay.Free;
  Capture.Free;
end;

end.
