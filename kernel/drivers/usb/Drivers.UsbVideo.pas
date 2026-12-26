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
  The USB video class driver (UVC 1.0, 1.1 and 1.5): webcams, such as
  the Framework Laptop 16's (0BDA:5634). docs/architecture/cameras.md.

  It is offered a video control interface (class 0Eh, subclass 01h),
  reads the function's descriptors (Drivers.UvcDescriptors), claims its
  streaming interface and registers a camera (Io.Cameras) whose modes
  are the frames of its YUY2, NV12, other uncompressed and MJPEG
  formats. Negotiating and streaming are in Drivers.UsbVideoStream,
  the picture controls in Drivers.UsbVideoControls.

  The streaming interface stays in setting 0 (no bandwidth) until a
  program starts the stream. What was found goes to the log, and why a
  camera was not taken:

    [camera] Port 2-1: UVC 1.10 camera 0BDA:5634, 2 formats, 14 modes, 7 streaming settings (up to 3072 bytes)
    [camera] /dev/camera0: 14 modes, controls 0x3FFE (Port 2-1)

  Streaming over bulk endpoints, H.264 and other frame-based formats
  are not supported (the camera is still listed, without those modes).
}
unit Drivers.UsbVideo;

{$mode objfpc}

interface

procedure RegisterUsbVideoDriver;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Memory.KernelHeap,
  Kernel.LedgerOwners,
  Kernel.Mutex,
  Io.Cameras,
  Drivers.UsbDescriptors,
  Drivers.UsbInterfaces,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.UsbMatching,
  Drivers.UsbTopology,
  Drivers.UsbCore,
  Drivers.UvcDescriptors,
  Drivers.UvcControls,
  Drivers.UsbVideoDevice,
  Drivers.UsbVideoStream,
  Drivers.UsbVideoControls,
  Drivers.UvcModes,
  Io.EventLatency,
  Relay.Index,
  Relay.UsbDevices,
  Debug.Output;

const
  { Dual mode (docs/architecture/driver-framework-user-mode-u2.md): its
    user-mode build is the usb-video package, run by default. }
  UsbVideoDriverName: PChar = 'usb-video';

{ --- The camera framework's routines ----------------------------------------- }

function Configure(Context: Pointer; ModeIndex: LongWord; var Interval: LongWord;
  out MaximumFrameBytes: LongWord): LongInt;
var
  Camera: PUsbVideo;
begin
  Camera := PUsbVideo(Context);
  AcquireMutex(Camera^.Lock);
  Result := NegotiateUsbVideoMode(Camera, ModeIndex, Interval, MaximumFrameBytes);
  ReleaseMutex(Camera^.Lock);
end;

function Start(Context: Pointer): LongInt;
var
  Camera: PUsbVideo;
begin
  Camera := PUsbVideo(Context);
  AcquireMutex(Camera^.Lock);
  Result := StartUsbVideoStream(Camera);
  ReleaseMutex(Camera^.Lock);
end;

procedure Stop(Context: Pointer);
var
  Camera: PUsbVideo;
begin
  Camera := PUsbVideo(Context);
  AcquireMutex(Camera^.Lock);
  StopUsbVideoStream(Camera);
  ReleaseMutex(Camera^.Lock);
end;

function GetControl(Context: Pointer; var Control: TAbiCameraControl): LongInt;
var
  Camera: PUsbVideo;
begin
  Camera := PUsbVideo(Context);
  AcquireMutex(Camera^.Lock);
  Result := GetUsbVideoControl(Camera, Control);
  ReleaseMutex(Camera^.Lock);
end;

function SetControl(Context: Pointer; var Control: TAbiCameraControl): LongInt;
var
  Camera: PUsbVideo;
begin
  Camera := PUsbVideo(Context);
  AcquireMutex(Camera^.Lock);
  Result := SetUsbVideoControl(Camera, Control);
  ReleaseMutex(Camera^.Lock);
end;

procedure GetStatistics(Context: Pointer; out Statistics: TAbiCameraStatistics);
var
  Camera: PUsbVideo;
begin
  Camera := PUsbVideo(Context);
  ZeroMemory(@Statistics, SizeOf(Statistics));
  { Read without the event lock: counters, a little stale at worst. }
  Statistics.Frames := Camera^.Assembler.Statistics.Frames;
  Statistics.BadFrames := Camera^.Assembler.Statistics.BadFrames;
  Statistics.DroppedFrames := Camera^.Assembler.Statistics.DroppedFrames;
  Statistics.InvalidPayloads := Camera^.Assembler.Statistics.InvalidPayloads +
    Camera^.Assembler.Statistics.OutOfSyncPayloads;
  Statistics.LostPackets := Camera^.Assembler.Statistics.LostPackets;
  Statistics.Packets := Camera^.Packets;
  Statistics.Bytes := Camera^.Bytes;
end;

{ --- The device coming and going ------------------------------------------------ }

procedure CameraRemoved(Device: PUsbDevice; Context: Pointer);
var
  Camera: PUsbVideo;
begin
  Camera := PUsbVideo(Context);
  { The framework first, so that it asks nothing more of the driver. }
  Camera^.Gone := True;
  CameraWentAway(@Camera^.Camera);
  AcquireMutex(Camera^.Lock);
  StopUsbVideoStream(Camera);
  ReleaseMutex(Camera^.Lock);
  { The record stays (the camera's device file, which a program may
    still have open, points into it): the kernel's from now on. }
  SetKernelMemoryOwner(Camera, LedgerOwnerKernel);
end;

{ The driver stops (docs/architecture/stop-and-start.md): as an unplug
  (the camera leaves /dev, a program streaming from it gets its error;
  the next start makes the camera again). The streaming interface's
  endpoint was closed already (Drivers.UsbInterfaces). }
function StopCamera(Device: PUsbDevice; UsbInterface: PUsbInterfaceInfo; Context: Pointer;
  Reason: TDeviceStopReason): Boolean;
begin
  if IsUsbRelayBinding(Context) then
    Exit(UsbRelayStop(Device, UsbInterface, Context, Reason));
  CameraRemoved(Device, Context);
  Result := True;
end;

{ The record was handed to the kernel at the stop. }
procedure ForgetCamera(Device: PUsbDevice; Context: Pointer);
begin
end;

procedure CameraResumed(Device: PUsbDevice; Context: Pointer);
var
  Camera: PUsbVideo;
begin
  Camera := PUsbVideo(Context);
  AcquireMutex(Camera^.Lock);
  RestartUsbVideoStream(Camera);
  ReleaseMutex(Camera^.Lock);
end;

{ --- Taking a device ------------------------------------------------------------ }

{ The camera's modes: every frame of the formats it can be read in. }
procedure ListModes(Camera: PUsbVideo);
begin
  Camera^.Camera.ModeCount := ListUvcModes(Camera^.Video, @Camera^.Camera.Modes[0], MaximumCameraModes,
    Camera^.ModeFrames);
end;

procedure Describe(Camera: PUsbVideo);
var
  Description: ^TAbiCameraDescription;
  Device: PUsbDevice;
begin
  Device := Camera^.Device;
  Description := @Camera^.Camera.Description;
  Description^.Kind := CameraKindUsbVideo;
  Description^.Vendor := Device^.DeviceDescriptor[8] or (Word(Device^.DeviceDescriptor[9]) shl 8);
  Description^.Product := Device^.DeviceDescriptor[10] or (Word(Device^.DeviceDescriptor[11]) shl 8);
  Description^.Version := Camera^.Video.Version;
  Description^.Controls := UvcControlMask(Camera^.Video);
  FormatUsbDeviceLocation(Device, @Description^.Location[0], CameraNameLength);
end;

function LargestBandwidth(Camera: PUsbVideo): LongWord;
var
  Index: Integer;
  Bandwidth: LongWord;
begin
  Result := 0;
  for Index := 0 to Camera^.Video.AlternateCount - 1 do
  begin
    Bandwidth := UvcAlternateBandwidth(Camera^.Video.Alternates[Index], UsbSpeedIsSuper(Camera^.Device^.Speed));
    if Bandwidth > Result then
      Result := Bandwidth;
  end;
end;

procedure ReportFound(Camera: PUsbVideo);
begin
  DebugBeginMessage;
  DebugWriteTag('camera');
  WriteUsbDeviceLocation(Camera^.Device);
  DebugWrite(': UVC ');
  DebugWriteDecimal(Camera^.Video.Version shr 8);
  DebugWrite('.');
  DebugWriteHex(Camera^.Video.Version and $FF, 2);
  DebugWrite(' camera ');
  DebugWriteHex(Camera^.Camera.Description.Vendor, 4);
  DebugWrite(':');
  DebugWriteHex(Camera^.Camera.Description.Product, 4);
  DebugWrite(', ');
  DebugWriteDecimal(Camera^.Video.FormatCount);
  DebugWrite(' formats, ');
  DebugWriteDecimal(Camera^.Camera.ModeCount);
  DebugWrite(' modes, ');
  DebugWriteDecimal(Camera^.Video.AlternateCount);
  DebugWrite(' streaming settings (up to ');
  DebugWriteDecimal(LargestBandwidth(Camera));
  DebugWrite(' bytes)');
  if Camera^.Video.StreamsByBulk then
    DebugWrite(', bulk streaming (not supported)');
  if Camera^.Video.LeftOut > 0 then
  begin
    DebugWrite(', ');
    DebugWriteDecimal(Camera^.Video.LeftOut);
    DebugWrite(' descriptors left out');
  end;
  DebugWriteLine('');
  DebugEndMessage;
end;

procedure ReportNotTaken(Device: PUsbDevice; InterfaceNumber: Byte; Why: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('camera');
  WriteUsbDeviceLocation(Device);
  DebugWrite(': video interface ');
  DebugWriteDecimal(InterfaceNumber);
  DebugWrite(' not used: ');
  DebugWriteLine(Why);
  DebugEndMessage;
end;

function ProbeUsbVideo(Device: PUsbDevice; UsbInterface: PUsbInterfaceInfo): Boolean;
var
  Camera: PUsbVideo;
  Routines: TCameraRoutines;
begin
  Result := False;
  if (UsbInterface^.InterfaceClass <> UvcClassVideo) or (UsbInterface^.Subclass <> UvcSubclassControl) then
    Exit;
  Camera := PUsbVideo(AllocateZeroedKernelMemory(SizeOf(TUsbVideo)));
  if Camera = nil then
    Exit;
  Camera^.Device := Device;
  InitializeMutex(Camera^.Lock);
  if not ParseUvcFunction(Device^.Configuration, Device^.ConfigurationLength, UsbInterface^.Number,
    Camera^.Video) then
  begin
    ReportNotTaken(Device, UsbInterface^.Number, 'no video control header or no streaming format');
    FreeKernelMemory(Camera);
    Exit;
  end;
  ListModes(Camera);
  Describe(Camera);
  ReportFound(Camera);
  if Camera^.Camera.ModeCount = 0 then
  begin
    ReportNotTaken(Device, UsbInterface^.Number, 'no format it can be read in (YUY2, NV12, MJPEG)');
    FreeKernelMemory(Camera);
    Exit;
  end;
  if DualModeDriverRunsInUserMode(UsbVideoDriverName) then
  begin
    { The relay claims the streaming interface with the function. }
    FreeKernelMemory(Camera);
    Exit(BindUsbInterfaceToRelay(Device, UsbInterface, UsbVideoDriverName, DriverClassCamera, True));
  end;
  if not UsbClaimInterface(Device, Camera^.Video.StreamingInterface) then
  begin
    ReportNotTaken(Device, UsbInterface^.Number, 'its streaming interface is taken');
    FreeKernelMemory(Camera);
    Exit;
  end;
  { Setting 0 (no bandwidth) until a program streams; it should be
    already. }
  UsbControlTransfer(Device, UsbVideoStandardToInterface, UsbVideoRequestSetInterface, 0,
    Camera^.Video.StreamingInterface, nil, 0);
  Routines.Configure := @Configure;
  Routines.Start := @Start;
  Routines.Stop := @Stop;
  Routines.GetControl := @GetControl;
  Routines.SetControl := @SetControl;
  Routines.GetStatistics := @GetStatistics;
  Camera^.Camera.Routines := Routines;
  Camera^.Camera.Context := Camera;
  UsbAddRemovalHandler(Device, @CameraRemoved, Camera);
  UsbAddResumeHandler(Device, @CameraResumed, Camera);
  UsbSetInterfaceContext(Device, Camera);
  { Taken even if the device file could not be made: the interfaces
    are the driver's, and the log says why there is no camera. }
  if not RegisterCamera(@Camera^.Camera) then
    ReportNotTaken(Device, UsbInterface^.Number, 'no device file could be made');
  Result := True;
end;

var
  VideoMatches: array[0..1] of TDeviceMatch;
  VideoDriver: TDriverDescription;

{ uvcvideo's generic entries: a video control interface (Linux names
  protocols 0 and 1, UVC 1.0 to 1.5; any is taken here, the probe
  reads what the function says). Its streaming interface is claimed
  with it. }
procedure RegisterUsbVideoDriver;
begin
  VideoMatches[0] := UsbInterfaceClassMatch(UvcClassVideo, UvcSubclassControl, MatchAny, nil);
  VideoMatches[1] := EndOfMatches;
  RegisterUsbInterfaceDriver(VideoDriver, UsbVideoDriverName, @VideoMatches[0], @ProbeUsbVideo);
  SetUsbInterfaceDriverStop(VideoDriver, @StopCamera, @ForgetCamera);
  RegisterDualModeDriver(UsbVideoDriverName, DriverClassCamera, True);
  UsbVideoLatencyPath := FindLatencyPath(UsbVideoDriverName, EventLatencyKernelMode);
end;

end.
