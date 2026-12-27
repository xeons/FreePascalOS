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
  A USB video camera's picture controls: brightness, contrast, white
  balance, exposure and the rest (CameraControl*), each a control of the
  processing unit or the camera terminal (Drivers.UvcControls maps
  them). Reading one asks the device for its value, range, step and
  default (GET_CUR, GET_MIN, GET_MAX, GET_RES, GET_DEF); a range the
  device will not give reads as 0. Setting one sends SET_CUR.

  Automatic exposure is a mode, not a switch: on, the camera takes the
  aperture priority mode if it offers it (what webcams call automatic),
  else plain automatic; off, manual (Linux's uvc_ctrl maps it to V4L2
  the same way). The exposure time then follows.
}
unit Drivers.UsbVideoControls;

{$mode objfpc}

interface

uses
  Abi.SystemCalls,
  Drivers.UsbVideoDevice;

function GetUsbVideoControl(Camera: PUsbVideo; var Control: TAbiCameraControl): LongInt;
function SetUsbVideoControl(Camera: PUsbVideo; var Control: TAbiCameraControl): LongInt;

implementation

uses
  Runtime.Memory,
  Drivers.UsbCore,
  Drivers.UvcControls;

function ReadValue(Camera: PUsbVideo; constref Info: TUvcControlInfo; Request: Byte; out Value: LongInt): Boolean;
var
  Data: array[0..3] of Byte;
begin
  ZeroMemory(@Data[0], SizeOf(Data));
  Result := UsbControlTransfer(Camera^.Device, UsbVideoClassFromInterface, Request, Word(Info.Selector) shl 8,
    UvcControlIndex(Camera^.Video, Info), @Data[0], Info.Size);
  if Result then
    Value := DecodeUvcControlValue(@Data[0], Info.Size, Info.IsSigned)
  else
    Value := 0;
end;

function WriteValue(Camera: PUsbVideo; constref Info: TUvcControlInfo; Value: LongInt): Boolean;
var
  Data: array[0..3] of Byte;
begin
  EncodeUvcControlValue(Value, Info.Size, @Data[0]);
  Result := UsbControlTransfer(Camera^.Device, UsbVideoClassToInterface, UvcRequestSetCurrent,
    Word(Info.Selector) shl 8, UvcControlIndex(Camera^.Video, Info), @Data[0], Info.Size);
end;

function LookUp(Camera: PUsbVideo; Control: LongWord; out Info: TUvcControlInfo): LongInt;
begin
  if Camera^.Gone then
    Exit(ErrorNoDevice);
  if not FindUvcControl(Control, Info) or not UvcControlPresent(Camera^.Video, Info) then
    Exit(ErrorUnsupported);
  Result := ErrorNone;
end;

function GetUsbVideoControl(Camera: PUsbVideo; var Control: TAbiCameraControl): LongInt;
var
  Info: TUvcControlInfo;
  Value: LongInt;
begin
  Result := LookUp(Camera, Control.Control, Info);
  if Result <> ErrorNone then
    Exit;
  if not ReadValue(Camera, Info, UvcRequestGetCurrent, Value) then
    Exit(ErrorIo);
  if Control.Control = CameraControlExposureAuto then
  begin
    Control.Value := Ord(UvcExposureModeIsAuto(Byte(Value)));
    Control.Minimum := 0;
    Control.Maximum := 1;
    Control.Step := 1;
    ReadValue(Camera, Info, UvcRequestGetDefault, Value);
    Control.DefaultValue := Ord(UvcExposureModeIsAuto(Byte(Value)));
    Exit;
  end;
  Control.Value := Value;
  ReadValue(Camera, Info, UvcRequestGetMinimum, Control.Minimum);
  ReadValue(Camera, Info, UvcRequestGetMaximum, Control.Maximum);
  ReadValue(Camera, Info, UvcRequestGetResolution, Control.Step);
  ReadValue(Camera, Info, UvcRequestGetDefault, Control.DefaultValue);
  if Control.Step = 0 then
    Control.Step := 1;
end;

function SetUsbVideoControl(Camera: PUsbVideo; var Control: TAbiCameraControl): LongInt;
var
  Info: TUvcControlInfo;
  Modes: LongInt;
  Value: LongInt;
begin
  Result := LookUp(Camera, Control.Control, Info);
  if Result <> ErrorNone then
    Exit;
  Value := Control.Value;
  if Control.Control = CameraControlExposureAuto then
  begin
    { GET_RES of the mode control is the bitmap of modes it takes. }
    if not ReadValue(Camera, Info, UvcRequestGetResolution, Modes) then
      Modes := 0;
    Value := UvcExposureModeFor(Control.Value <> 0, Byte(Modes));
  end;
  if not WriteValue(Camera, Info, Value) then
    Exit(ErrorIo);
end;

end.
