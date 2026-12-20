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
  Cameras (/dev/camera0, /dev/camera1...; Abi.Cameras.inc,
  docs/architecture/cameras.md).

    Camera := TCameraDevice.Create;
    if Camera.Open('/dev/camera0') <> ErrorNone then ...
    Camera.Describe(Description);
    for Index := 0 to Description.ModeCount - 1 do Camera.GetMode(Index, Mode);
    Camera.SetMode(ModeIndex, 0, Stream);       (maps the frame buffers)
    Camera.Start;
    Camera.WaitFrame(1000, Frame);              (Camera.FrameData(Frame): its bytes)
    Camera.ReleaseFrame(Frame);
    Camera.Free;                                (stops, unmaps, closes)
}
unit Sys.Cameras;

{$mode objfpc}
{$H+}

interface

uses
  Abi.SystemCalls;

const
  MaximumCameraDevices = 10;

type
  TCameraPaths = array of string;

  TCameraDevice = class
  private
    FHandle: Int64;
    FPath: string;
    FMapping: PByte;
    FStream: TAbiCameraStream;
    procedure Unmap;
  public
    constructor Create;
    destructor Destroy; override;
    function Open(const Path: string): LongInt;
    procedure Close;
    function Describe(out Description: TAbiCameraDescription): LongInt;
    function GetMode(Index: LongWord; out Mode: TAbiCameraMode): LongInt;
    { Negotiates mode ModeIndex at Interval (100 ns units, 0: the
      default) and maps the frame buffers. }
    function SetMode(ModeIndex, Interval: LongWord; out Stream: TAbiCameraStream): LongInt;
    function Start: LongInt;
    function Stop: LongInt;
    { The next frame (TimeoutMilliseconds: CameraWaitForever for no
      limit). }
    function WaitFrame(TimeoutMilliseconds: LongWord; out Frame: TAbiCameraFrame): LongInt;
    function ReleaseFrame(const Frame: TAbiCameraFrame): LongInt;
    { The frame's bytes in the mapped buffers (nil if not mapped). }
    function FrameData(const Frame: TAbiCameraFrame): PByte;
    function GetControl(Control: LongWord; out Value: TAbiCameraControl): LongInt;
    function SetControl(Control: LongWord; Value: LongInt): LongInt;
    function GetStatistics(out Statistics: TAbiCameraStatistics): LongInt;
    property Handle: Int64 read FHandle;
    property Path: string read FPath;
  end;

{ /dev/camera0 ... /dev/camera9 that exist. }
function ListCameraPaths: TCameraPaths;

{ "YUY2", "NV12", "MJPG", or the FourCC's characters. }
function CameraFormatName(Format: LongWord): string;
{ "brightness", "exposure-auto", ... ('' past them), and back (0 if
  none). }
function CameraControlName(Control: LongWord): string;
function CameraControlOfName(const Name: string): LongWord;

implementation

uses
  SysUtils,
  Sys.Kernel,
  Sys.Errors;

const
  ControlNames: array[1..CameraControlCount] of string = (
    'brightness', 'contrast', 'hue', 'saturation', 'sharpness', 'gamma', 'gain', 'power-line-frequency',
    'backlight-compensation', 'white-balance-auto', 'white-balance-temperature', 'exposure-auto', 'exposure-time');

function ResultOf(Value: Int64): LongInt;
begin
  if Value < 0 then
    Result := ErrorCodeOf(Value)
  else
    Result := ErrorNone;
end;

constructor TCameraDevice.Create;
begin
  inherited Create;
  FHandle := -1;
end;

destructor TCameraDevice.Destroy;
begin
  Close;
  inherited Destroy;
end;

procedure TCameraDevice.Unmap;
begin
  if FMapping <> nil then
    KernelFreeMemory(FMapping);
  FMapping := nil;
  FStream := Default(TAbiCameraStream);
end;

function TCameraDevice.Open(const Path: string): LongInt;
var
  NewHandle: Int64;
begin
  Close;
  NewHandle := KernelOpen(PChar(Path), OpenRead or OpenWrite);
  if NewHandle < 0 then
    Exit(ErrorCodeOf(NewHandle));
  FHandle := NewHandle;
  FPath := Path;
  Result := ErrorNone;
end;

procedure TCameraDevice.Close;
begin
  if FHandle >= 0 then
  begin
    KernelControlHandle(FHandle, ControlCameraStop, 0);
    Unmap;
    KernelClose(FHandle);
  end;
  FHandle := -1;
end;

function TCameraDevice.Describe(out Description: TAbiCameraDescription): LongInt;
begin
  Description := Default(TAbiCameraDescription);
  Result := ResultOf(KernelControlHandleWithData(FHandle, ControlCameraDescribe, @Description, SizeOf(Description),
    ControlDataIn or ControlDataOut));
end;

function TCameraDevice.GetMode(Index: LongWord; out Mode: TAbiCameraMode): LongInt;
begin
  Mode := Default(TAbiCameraMode);
  Mode.Index := Index;
  Result := ResultOf(KernelControlHandleWithData(FHandle, ControlCameraGetMode, @Mode, SizeOf(Mode),
    ControlDataIn or ControlDataOut));
end;

function TCameraDevice.SetMode(ModeIndex, Interval: LongWord; out Stream: TAbiCameraStream): LongInt;
var
  Address: Int64;
begin
  Unmap;
  Stream := Default(TAbiCameraStream);
  Stream.ModeIndex := ModeIndex;
  Stream.Interval := Interval;
  Result := ResultOf(KernelControlHandleWithData(FHandle, ControlCameraSetMode, @Stream, SizeOf(Stream),
    ControlDataIn or ControlDataOut));
  if Result <> ErrorNone then
    Exit;
  Address := KernelMapHandle(FHandle, 0, Stream.MappingBytes);
  if Address < 0 then
    Exit(ErrorCodeOf(Address));
  FMapping := PByte(PtrUInt(Address));
  FStream := Stream;
end;

function TCameraDevice.Start: LongInt;
begin
  Result := ResultOf(KernelControlHandle(FHandle, ControlCameraStart, 0));
end;

function TCameraDevice.Stop: LongInt;
begin
  Result := ResultOf(KernelControlHandle(FHandle, ControlCameraStop, 0));
end;

function TCameraDevice.WaitFrame(TimeoutMilliseconds: LongWord; out Frame: TAbiCameraFrame): LongInt;
begin
  Frame := Default(TAbiCameraFrame);
  Frame.TimeoutMilliseconds := TimeoutMilliseconds;
  Result := ResultOf(KernelControlHandleWithData(FHandle, ControlCameraWaitFrame, @Frame, SizeOf(Frame),
    ControlDataIn or ControlDataOut));
end;

function TCameraDevice.ReleaseFrame(const Frame: TAbiCameraFrame): LongInt;
begin
  Result := ResultOf(KernelControlHandle(FHandle, ControlCameraReleaseFrame, Frame.Buffer));
end;

function TCameraDevice.FrameData(const Frame: TAbiCameraFrame): PByte;
begin
  if (FMapping = nil) or (Frame.Buffer >= FStream.BufferCount) or (Frame.BytesUsed > FStream.BufferBytes) then
    Exit(nil);
  Result := FMapping + QWord(Frame.Buffer) * FStream.BufferBytes;
end;

function TCameraDevice.GetControl(Control: LongWord; out Value: TAbiCameraControl): LongInt;
begin
  Value := Default(TAbiCameraControl);
  Value.Control := Control;
  Result := ResultOf(KernelControlHandleWithData(FHandle, ControlCameraGetControl, @Value, SizeOf(Value),
    ControlDataIn or ControlDataOut));
end;

function TCameraDevice.SetControl(Control: LongWord; Value: LongInt): LongInt;
var
  Request: TAbiCameraControl;
begin
  Request := Default(TAbiCameraControl);
  Request.Control := Control;
  Request.Value := Value;
  Result := ResultOf(KernelControlHandleWithData(FHandle, ControlCameraSetControl, @Request, SizeOf(Request),
    ControlDataIn or ControlDataOut));
end;

function TCameraDevice.GetStatistics(out Statistics: TAbiCameraStatistics): LongInt;
begin
  Statistics := Default(TAbiCameraStatistics);
  Result := ResultOf(KernelControlHandleWithData(FHandle, ControlCameraGetStatistics, @Statistics,
    SizeOf(Statistics), ControlDataIn or ControlDataOut));
end;

function ListCameraPaths: TCameraPaths;
var
  Index: Integer;
  Path: string;
  Handle: Int64;
begin
  Result := nil;
  for Index := 0 to MaximumCameraDevices - 1 do
  begin
    Path := '/dev/camera' + IntToStr(Index);
    Handle := KernelOpen(PChar(Path), OpenRead);
    if Handle < 0 then
      Continue;
    KernelClose(Handle);
    SetLength(Result, Length(Result) + 1);
    Result[High(Result)] := Path;
  end;
end;

function CameraFormatName(Format: LongWord): string;
var
  Index: Integer;
  Character: Char;
begin
  Result := '';
  for Index := 0 to 3 do
  begin
    Character := Char((Format shr (Index * 8)) and $FF);
    if (Character < ' ') or (Character > '~') then
      Character := '?';
    Result := Result + Character;
  end;
end;

function CameraControlName(Control: LongWord): string;
begin
  if (Control >= 1) and (Control <= CameraControlCount) then
    Result := ControlNames[Control]
  else
    Result := '';
end;

function CameraControlOfName(const Name: string): LongWord;
var
  Index: LongWord;
begin
  for Index := 1 to CameraControlCount do
    if ControlNames[Index] = Name then
      Exit(Index);
  Result := 0;
end;

end.
