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
  The virtual UVC camera of the tests (driver.test=usb-virtual;
  docs/architecture/driver-framework-user-mode-u2.md): the camera of
  Relay.VirtualCameraModel streaming in real time from a kernel thread,
  a microframe every 125 us (the thread wakes every millisecond and
  catches up).

    - With usb-video in user mode (the default), it is a USB interface
      behind a TRelayUsbBackend, bound to a relay running the usb-video
      package exactly as Relay.UsbDevices binds a real camera: control
      transfers answered by the model, SET_INTERFACE, its isochronous IN
      stream fed from the stream pool's packets (NextPacket, PacketDone
      as the controller would; a microframe with no packet queued loses
      its piece). Its "bus" fits 1024 bytes a microframe: setting 3
      (3 x 1024) is refused (ErrorNoSpace), as a controller short of
      bandwidth refuses it.
    - With usb-video in kernel mode (driver.mode=usb-video:kernel), its
      payloads go straight into the kernel driver's frame assembler
      (Drivers.UvcPayload) and a camera of Io.Cameras, what
      Drivers.UsbVideoStream does with a real camera's packets, and the
      frames' latency is the kernel path's ("usb-video", kernel mode),
      measured the same way: from the packet that ended the frame to
      the frame being ready. So both modes can be measured on one
      stream.
}
unit Relay.VirtualCamera;

{$mode objfpc}
{$pointermath on}

interface

{ Makes the virtual camera (and, in user mode, its relay) when
  driver.test names usb-virtual. }
procedure StartVirtualCameraIfAsked;

implementation

uses
  Runtime.Memory,
  Abi.SystemCalls,
  Memory.KernelHeap,
  Kernel.Clock,
  Kernel.Events,
  Kernel.Mutex,
  Processes.Thread,
  Io.Cameras,
  Io.Dma,
  Io.EventLatency,
  Relay.Types,
  Relay.Devices,
  Relay.Index,
  Relay.UsbPolicy,
  Relay.VirtualCameraModel,
  Drivers.UvcDescriptors,
  Drivers.UvcPayload,
  Drivers.UvcModes,
  Debug.Output;

const
  DriverName: PChar = 'usb-video';
  ThreadPriority = 14;
  { The "bus": bytes it fits a microframe. }
  BusBytes = 1024;
  { Microframes caught up at most in one turn (a thread held up longer
    loses the rest). }
  MostEachTurn = 1600;

type
  TStream = record
    Open: Boolean;
    Started: Boolean;
    Routines: TRelayIsochronousRoutines;
    Context: Pointer;
    Capacity: LongWord;
    StartTime: QWord;
    Done: QWord;
  end;

  PKernelCamera = ^TKernelCamera;
  TKernelCamera = record
    Camera: TCamera;
    Video: TUvcFunction;
    ModeFrames: TUvcModeFrames;
    Assembler: TUvcFrameAssembler;
    FrameIndex: Byte;
    Expected: LongWord;
    Streaming: Boolean;
    PacketStamp: QWord;
    Packets: QWord;
    Bytes: QWord;
    Buffer: array[0..3 * 1024 - 1] of Byte;
  end;

var
  Model: TVirtualCameraModel;
  Lock: TMutex;
  Wake: TEvent;
  Stream: TStream;
  KernelCamera: PKernelCamera;
  LatencyPath: LongInt = -1;

function Now: QWord;
begin
  Result := ClockNanoseconds div 1000;
end;

procedure StartClock;
begin
  Stream.StartTime := Now;
  Stream.Done := 0;
end;

{ --- The thread -------------------------------------------------------------------- }

{ One microframe of the user-mode stream. }
procedure ServeRelayMicroframe;
var
  Packet: TRelayIsochronousPacket;
  Length: LongWord;
begin
  if not Stream.Routines.NextPacket(Stream.Context, Packet) then
  begin
    SkipVirtualCameraMicroframe(Model);
    Exit;
  end;
  if (Packet.PieceCount <> 1) or (Packet.Address = nil) then
  begin
    Stream.Routines.PacketDone(Stream.Context, Packet.Tag, RelayPacketFailed, 0);
    SkipVirtualCameraMicroframe(Model);
    Exit;
  end;
  Length := NextVirtualCameraPayload(Model, Packet.Address, Packet.Length[0]);
  Stream.Routines.PacketDone(Stream.Context, Packet.Tag, RelayPacketDone, Length);
end;

procedure ServeKernelMicroframe;
var
  Length: LongWord;
begin
  Length := NextVirtualCameraPayload(Model, @KernelCamera^.Buffer[0], Stream.Capacity);
  KernelCamera^.PacketStamp := Now;
  Inc(KernelCamera^.Packets);
  Inc(KernelCamera^.Bytes, Length);
  UvcPayloadArrived(KernelCamera^.Assembler, @KernelCamera^.Buffer[0], Length);
end;

procedure CameraThread(Context: Pointer);
var
  Due: QWord;
  Turn: LongWord;
begin
  repeat
    WaitForEventWithOptions(Wake, 1, False);
    AcquireMutex(Lock);
    if Stream.Open and Stream.Started then
    begin
      Due := (Now - Stream.StartTime) div 125;
      Turn := 0;
      while (Stream.Done < Due) and (Turn < MostEachTurn) do
      begin
        if KernelCamera <> nil then
          ServeKernelMicroframe
        else
          ServeRelayMicroframe;
        Inc(Stream.Done);
        Inc(Turn);
      end;
      { Held up too long: what it could not serve is lost. }
      while Stream.Done < Due do
      begin
        SkipVirtualCameraMicroframe(Model);
        Inc(Stream.Done);
      end;
    end;
    ReleaseMutex(Lock);
  until False;
end;

{ --- The user-mode backend -------------------------------------------------------- }

procedure Describe(Context: Pointer; var Description: TAbiGrantUsbDescription);
var
  Length: LongWord;
begin
  FillMemory(@Description, SizeOf(Description), 0);
  Description.Size := SizeOf(Description);
  Description.Speed := 3;
  Description.Vendor := VirtualCameraVendor;
  Description.Product := VirtualCameraProduct;
  Description.Release := $0100;
  Description.DeviceClass := $EF;
  Description.DeviceSubclass := $02;
  Description.DeviceProtocol := $01;
  Description.InterfaceNumber := VirtualCameraControlInterface;
  Description.InterfaceClass := $0E;
  Description.InterfaceSubclass := $01;
  Description.ClaimedCount := 1;
  Description.Claimed[0] := VirtualCameraStreamingInterface;
  VirtualCameraConfiguration(Length);
  Description.ConfigurationLength := Length;
  Description.Location[0] := 'v';
  Description.Location[1] := '3';
end;

function Control(Context: Pointer; Setup: QWord; Buffer: Pointer; out Moved: LongWord): LongInt;
begin
  AcquireMutex(Lock);
  Result := AnswerVirtualCameraControl(Model, Setup, Buffer, Moved);
  ReleaseMutex(Lock);
end;

function InterruptOut(Context: Pointer; Endpoint: Byte; Buffer: Pointer; Length: LongWord): LongInt;
begin
  Result := ErrorInvalidArgument;
end;

function Bulk(Context: Pointer; Endpoint: Byte; Buffer: Pointer; Length: LongWord; out Moved: LongWord): LongInt;
begin
  Moved := 0;
  Result := ErrorInvalidArgument;
end;

function ClearHalt(Context: Pointer; Endpoint: Byte): LongInt;
begin
  Result := ErrorNone;
end;

function StartReports(Context: Pointer; Endpoint: Byte; Handler: TRelayReportHandler; HandlerContext: Pointer): LongInt;
begin
  Result := ErrorInvalidArgument;
end;

function IsGone(Context: Pointer): Boolean;
begin
  Result := False;
end;

function ConfigurationOf(Context: Pointer; out Data: PByte; out Length: LongWord): Boolean;
begin
  Data := VirtualCameraConfiguration(Length);
  Result := True;
end;

function SetInterfaceOf(Context: Pointer; InterfaceNumber, Setting: Byte): LongInt;
begin
  AcquireMutex(Lock);
  Result := SelectVirtualCameraSetting(Model, InterfaceNumber, Setting);
  ReleaseMutex(Lock);
end;

function OpenIsochronousOf(Context: Pointer; Endpoint: Byte; RawMaximumPacket: Word; Interval: Byte;
  Limit: Integer; const Routines: TRelayIsochronousRoutines; RoutinesContext: Pointer): LongInt;
begin
  if Endpoint <> VirtualCameraEndpoint then
    Exit(ErrorInvalidArgument);
  if UsbIntervalBytes(RawMaximumPacket) > BusBytes then
    Exit(ErrorNoSpace);
  AcquireMutex(Lock);
  if Stream.Open then
    Result := ErrorBusy
  else
  begin
    Stream.Routines := Routines;
    Stream.Context := RoutinesContext;
    Stream.Capacity := UsbIntervalBytes(RawMaximumPacket);
    Stream.Started := False;
    Stream.Open := True;
    Result := ErrorNone;
  end;
  ReleaseMutex(Lock);
end;

procedure StartIsochronousOf(Context: Pointer);
begin
  { The device's time runs from the first packets queued. }
  if Stream.Open and not Stream.Started then
  begin
    StartClock;
    Stream.Started := True;
    SignalEvent(Wake);
  end;
end;

procedure CloseIsochronousOf(Context: Pointer; Endpoint: Byte);
begin
  { The thread finishes each packet as it takes it: none is in flight
    once it lets go of the lock. }
  AcquireMutex(Lock);
  Stream.Open := False;
  Stream.Started := False;
  ReleaseMutex(Lock);
end;

function CurrentFrameOf(Context: Pointer): LongWord;
begin
  Result := LongWord((Model.Microframe div 8) and $7FF);
end;

function DmaOf(Context: Pointer): PDmaAttributes;
begin
  Result := nil;
end;

procedure BindRelay;
var
  Setup: TRelaySetup;
begin
  BlankRelaySetup(Setup);
  Setup.DriverName := DriverName;
  Setup.LibraryName := DriverName;
  Setup.Identifier := 'usb:virtual-uvc-camera';
  Setup.BusKind := DriverBusUsbInterface;
  Setup.ClassKind := DriverClassCamera;
  Setup.DualMode := True;
  Setup.WaitForDriver := not DriverIsInstalled(DriverName);
  Setup.Usb.Context := @Model;
  Setup.Usb.Describe := @Describe;
  Setup.Usb.Control := @Control;
  Setup.Usb.InterruptOut := @InterruptOut;
  Setup.Usb.Bulk := @Bulk;
  Setup.Usb.ClearHalt := @ClearHalt;
  Setup.Usb.StartReports := @StartReports;
  Setup.Usb.IsGone := @IsGone;
  Setup.Usb.Configuration := @ConfigurationOf;
  Setup.Usb.SetInterface := @SetInterfaceOf;
  Setup.Usb.OpenIsochronous := @OpenIsochronousOf;
  Setup.Usb.StartIsochronous := @StartIsochronousOf;
  Setup.Usb.CloseIsochronous := @CloseIsochronousOf;
  Setup.Usb.CurrentFrame := @CurrentFrameOf;
  Setup.Usb.Dma := @DmaOf;
  if CreateRelayFromSetup(Setup) = nil then
    DebugWriteLine('[relay] the virtual camera''s relay could not be made');
end;

{ --- The kernel-mode camera ---------------------------------------------------------- }

function SinkBeginFrame(Context: Pointer; out Capacity: LongWord): Boolean;
begin
  Result := CameraBeginFrame(@KernelCamera^.Camera, Capacity);
end;

procedure SinkAppendData(Context: Pointer; Offset: LongWord; Data: PByte; Length: LongWord);
begin
  CameraAppendFrame(@KernelCamera^.Camera, Offset, Data, Length);
end;

procedure SinkEndFrame(Context: Pointer; BytesUsed, Flags, PresentationTime: LongWord);
begin
  CameraEndFrame(@KernelCamera^.Camera, BytesUsed, UvcCameraFrameFlags(Flags), PresentationTime);
  RecordLatency(LatencyPath, MicrosecondsSince(KernelCamera^.PacketStamp));
end;

function KernelConfigure(Context: Pointer; ModeIndex: LongWord; var Interval: LongWord;
  out MaximumFrameBytes: LongWord): LongInt;
var
  Frame: Integer;
begin
  MaximumFrameBytes := 0;
  if ModeIndex >= LongWord(KernelCamera^.Camera.ModeCount) then
    Exit(ErrorInvalidArgument);
  Frame := KernelCamera^.ModeFrames[ModeIndex];
  KernelCamera^.FrameIndex := KernelCamera^.Video.Frames[Frame].Index;
  KernelCamera^.Expected := UvcUncompressedFrameBytes(KernelCamera^.Video, Frame);
  MaximumFrameBytes := KernelCamera^.Expected;
  Interval := VirtualCameraInterval;
  Result := ErrorNone;
end;

function KernelStart(Context: Pointer): LongInt;
var
  Sink: TUvcFrameSink;
begin
  AcquireMutex(Lock);
  { Probe and commit as the driver would (the model's stream starts at
    the commit), in setting 2: what the bus fits. }
  if CommitVirtualCamera(Model, KernelCamera^.FrameIndex) > BusBytes then
  begin
    ReleaseMutex(Lock);
    Exit(ErrorNoSpace);
  end;
  Model.Setting := 2;
  Stream.Capacity := BusBytes;
  Sink.BeginFrame := @SinkBeginFrame;
  Sink.AppendData := @SinkAppendData;
  Sink.EndFrame := @SinkEndFrame;
  InitializeUvcFrameAssembler(KernelCamera^.Assembler, Sink, KernelCamera, KernelCamera^.Expected);
  KernelCamera^.Streaming := True;
  Stream.Open := True;
  StartClock;
  Stream.Started := True;
  ReleaseMutex(Lock);
  Result := ErrorNone;
end;

procedure KernelStop(Context: Pointer);
begin
  AcquireMutex(Lock);
  Stream.Open := False;
  Stream.Started := False;
  if KernelCamera^.Streaming then
    StopUvcFrameAssembler(KernelCamera^.Assembler);
  KernelCamera^.Streaming := False;
  ReleaseMutex(Lock);
end;

function KernelGetControl(Context: Pointer; var Control: TAbiCameraControl): LongInt;
begin
  Result := ErrorUnsupported;
end;

function KernelSetControl(Context: Pointer; var Control: TAbiCameraControl): LongInt;
begin
  Result := ErrorUnsupported;
end;

procedure KernelGetStatistics(Context: Pointer; out Statistics: TAbiCameraStatistics);
begin
  FillMemory(@Statistics, SizeOf(Statistics), 0);
  Statistics.Frames := KernelCamera^.Assembler.Statistics.Frames;
  Statistics.BadFrames := KernelCamera^.Assembler.Statistics.BadFrames;
  Statistics.DroppedFrames := KernelCamera^.Assembler.Statistics.DroppedFrames;
  Statistics.InvalidPayloads := KernelCamera^.Assembler.Statistics.InvalidPayloads;
  Statistics.LostPackets := Model.Skipped;
  Statistics.Packets := KernelCamera^.Packets;
  Statistics.Bytes := KernelCamera^.Bytes;
end;

procedure MakeKernelCamera;
var
  Data: PByte;
  Length: LongWord;
begin
  KernelCamera := PKernelCamera(AllocateZeroedKernelMemory(SizeOf(TKernelCamera)));
  if KernelCamera = nil then
    Exit;
  Data := VirtualCameraConfiguration(Length);
  if not ParseUvcFunction(Data, Length, VirtualCameraControlInterface, KernelCamera^.Video) then
  begin
    DebugWriteLine('[camera] the virtual camera''s descriptors do not parse');
    FreeKernelMemory(KernelCamera);
    KernelCamera := nil;
    Exit;
  end;
  KernelCamera^.Camera.ModeCount := ListUvcModes(KernelCamera^.Video, @KernelCamera^.Camera.Modes[0],
    MaximumCameraModes, KernelCamera^.ModeFrames);
  KernelCamera^.Camera.Description.Kind := CameraKindUsbVideo;
  KernelCamera^.Camera.Description.Vendor := VirtualCameraVendor;
  KernelCamera^.Camera.Description.Product := VirtualCameraProduct;
  KernelCamera^.Camera.Description.Version := KernelCamera^.Video.Version;
  KernelCamera^.Camera.Description.Location[0] := 'v';
  KernelCamera^.Camera.Description.Location[1] := '3';
  KernelCamera^.Camera.Routines.Configure := @KernelConfigure;
  KernelCamera^.Camera.Routines.Start := @KernelStart;
  KernelCamera^.Camera.Routines.Stop := @KernelStop;
  KernelCamera^.Camera.Routines.GetControl := @KernelGetControl;
  KernelCamera^.Camera.Routines.SetControl := @KernelSetControl;
  KernelCamera^.Camera.Routines.GetStatistics := @KernelGetStatistics;
  KernelCamera^.Camera.Context := KernelCamera;
  LatencyPath := FindLatencyPath(DriverName, EventLatencyKernelMode);
  if not RegisterCamera(@KernelCamera^.Camera) then
    DebugWriteLine('[camera] the virtual camera''s device file could not be made');
end;

procedure StartVirtualCameraIfAsked;
begin
  if not DriverTestOptionHas('usb-virtual') then
    Exit;
  InitializeVirtualCamera(Model);
  InitializeMutex(Lock);
  InitializeEvent(Wake, EventKindSynchronization, False);
  FillMemory(@Stream, SizeOf(Stream), 0);
  if DualModeDriverRunsInUserMode(DriverName) then
    BindRelay
  else
    MakeKernelCamera;
  CreateSystemThread(@CameraThread, nil, ThreadPriority, 'VirtualCamera', False);
end;

end.
