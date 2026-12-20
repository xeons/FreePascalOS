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
  What a USB video function is asked and told through its controls
  (UVC 1.5 sections 4.2 and 4.3).

  Streaming: the probe and commit controls (VS_PROBE_CONTROL,
  VS_COMMIT_CONTROL) carry the same record: the format and frame
  chosen, the frame interval, and what the device answers with (the
  largest frame, the largest payload: the bandwidth an alternate
  setting must carry). It is 26 bytes in UVC 1.0, 34 in 1.1 (the clock
  and framing information, the versions) and 48 in 1.5. The host sets
  the probe (SET_CUR), reads it back (GET_CUR) and commits what the
  device chose.

  Picture controls: each is a selector of the processing unit or the
  camera terminal, there if the unit's bmControls has its bit, read and
  written as a little-endian number of its size (GET_MIN, GET_MAX,
  GET_RES, GET_DEF give its range). The ABI's controls
  (CameraControl*) map onto them; automatic exposure is the camera
  terminal's mode (manual 1, auto 2, shutter priority 4, aperture
  priority 8: "auto" is 2 or 8, whichever the camera takes, and "off"
  is manual).

  Plain Pascal: the host test (tools/CameraTest) checks it.
}
unit Drivers.UvcControls;

{$mode objfpc}
{$pointermath on}

interface

uses
  Drivers.UvcDescriptors;

const
  UvcRequestSetCurrent = $01;
  UvcRequestGetCurrent = $81;
  UvcRequestGetMinimum = $82;
  UvcRequestGetMaximum = $83;
  UvcRequestGetResolution = $84;
  UvcRequestGetLength = $85;
  UvcRequestGetInfo = $86;
  UvcRequestGetDefault = $87;

  UvcStreamingProbe = $01;
  UvcStreamingCommit = $02;

  UvcStreamingControlMaximum = 48;
  { bmHint: keep dwFrameInterval as given. }
  UvcHintFrameInterval = $0001;

  { Automatic exposure modes (CT_AE_MODE_CONTROL). }
  UvcExposureManual = 1;
  UvcExposureAuto = 2;
  UvcExposureShutterPriority = 4;
  UvcExposureAperturePriority = 8;

type
  TUvcStreamingControl = record
    Hint: Word;
    FormatIndex: Byte;
    FrameIndex: Byte;
    FrameInterval: LongWord;
    KeyFrameRate: Word;
    PFrameRate: Word;
    CompressionQuality: Word;
    CompressionWindow: Word;
    Delay: Word;
    MaximumFrameBytes: LongWord;
    MaximumPayloadBytes: LongWord;
    ClockFrequency: LongWord;
    FramingInfo: Byte;
    PreferredVersion: Byte;
    MinimumVersion: Byte;
    MaximumVersion: Byte;
  end;

  TUvcEntity = (UvcEntityProcessingUnit, UvcEntityCameraTerminal);

  TUvcControlInfo = record
    { CameraControl*. }
    Control: LongWord;
    Entity: TUvcEntity;
    Selector: Byte;
    Size: Byte;
    IsSigned: Boolean;
    { Its bit in the entity's bmControls. }
    Bit: Byte;
  end;

{ The probe and commit record's length for class version Version. }
function UvcStreamingControlLength(Version: Word): Integer;
procedure EncodeUvcStreamingControl(constref Control: TUvcStreamingControl; Data: PByte; Length: Integer);
{ Fields past Length read as 0. }
procedure DecodeUvcStreamingControl(Data: PByte; Length: Integer; out Control: TUvcStreamingControl);
{ The probe for format FormatIndex, frame FrameIndex at Interval
  (100 ns units). }
procedure PrepareUvcProbe(FormatIndex, FrameIndex: Byte; Interval: LongWord; out Control: TUvcStreamingControl);
{ What the device answered is something the host can stream: the format
  and frame it asked for (the device may only change the interval), a
  payload size above 0. }
function UvcProbeIsUsable(constref Asked, Answer: TUvcStreamingControl): Boolean;

{ The control CameraControl* Control, if it maps onto one. }
function FindUvcControl(Control: LongWord; out Info: TUvcControlInfo): Boolean;
{ True if the function has Info's control (its entity, and the bit in
  that entity's bmControls). }
function UvcControlPresent(constref Video: TUvcFunction; constref Info: TUvcControlInfo): Boolean;
{ CameraControl* bits of every control present. }
function UvcControlMask(constref Video: TUvcFunction): LongWord;
{ The request's wIndex (the entity and the control interface). }
function UvcControlIndex(constref Video: TUvcFunction; constref Info: TUvcControlInfo): Word;
function DecodeUvcControlValue(Data: PByte; Size: Byte; IsSigned: Boolean): LongInt;
procedure EncodeUvcControlValue(Value: LongInt; Size: Byte; Data: PByte);
{ The exposure mode to set for "auto" (On) or "manual", from the modes
  the camera says it takes (GET_RES of the mode control: a bitmap; 0:
  not known). }
function UvcExposureModeFor(On: Boolean; SupportedModes: Byte): Byte;
{ "Auto" for a mode the camera reports. }
function UvcExposureModeIsAuto(Mode: Byte): Boolean;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory;

const
  ProcessingBacklight = $01;
  ProcessingBrightness = $02;
  ProcessingContrast = $03;
  ProcessingGain = $04;
  ProcessingPowerLine = $05;
  ProcessingHue = $06;
  ProcessingSaturation = $07;
  ProcessingSharpness = $08;
  ProcessingGamma = $09;
  ProcessingWhiteBalanceTemperature = $0A;
  ProcessingWhiteBalanceTemperatureAuto = $0B;
  CameraAutoExposureMode = $02;
  CameraExposureTimeAbsolute = $04;

  ControlTable: array[0..12] of TUvcControlInfo = (
    (Control: CameraControlBrightness; Entity: UvcEntityProcessingUnit; Selector: ProcessingBrightness;
     Size: 2; IsSigned: True; Bit: UvcProcessingBrightness),
    (Control: CameraControlContrast; Entity: UvcEntityProcessingUnit; Selector: ProcessingContrast;
     Size: 2; IsSigned: False; Bit: UvcProcessingContrast),
    (Control: CameraControlHue; Entity: UvcEntityProcessingUnit; Selector: ProcessingHue;
     Size: 2; IsSigned: True; Bit: UvcProcessingHue),
    (Control: CameraControlSaturation; Entity: UvcEntityProcessingUnit; Selector: ProcessingSaturation;
     Size: 2; IsSigned: False; Bit: UvcProcessingSaturation),
    (Control: CameraControlSharpness; Entity: UvcEntityProcessingUnit; Selector: ProcessingSharpness;
     Size: 2; IsSigned: False; Bit: UvcProcessingSharpness),
    (Control: CameraControlGamma; Entity: UvcEntityProcessingUnit; Selector: ProcessingGamma;
     Size: 2; IsSigned: False; Bit: UvcProcessingGamma),
    (Control: CameraControlGain; Entity: UvcEntityProcessingUnit; Selector: ProcessingGain;
     Size: 2; IsSigned: False; Bit: UvcProcessingGain),
    (Control: CameraControlPowerLineFrequency; Entity: UvcEntityProcessingUnit; Selector: ProcessingPowerLine;
     Size: 1; IsSigned: False; Bit: UvcProcessingPowerLineFrequency),
    (Control: CameraControlBacklightCompensation; Entity: UvcEntityProcessingUnit; Selector: ProcessingBacklight;
     Size: 2; IsSigned: False; Bit: UvcProcessingBacklightCompensation),
    (Control: CameraControlWhiteBalanceAuto; Entity: UvcEntityProcessingUnit;
     Selector: ProcessingWhiteBalanceTemperatureAuto; Size: 1; IsSigned: False;
     Bit: UvcProcessingWhiteBalanceTemperatureAuto),
    (Control: CameraControlWhiteBalanceTemperature; Entity: UvcEntityProcessingUnit;
     Selector: ProcessingWhiteBalanceTemperature; Size: 2; IsSigned: False;
     Bit: UvcProcessingWhiteBalanceTemperature),
    (Control: CameraControlExposureAuto; Entity: UvcEntityCameraTerminal; Selector: CameraAutoExposureMode;
     Size: 1; IsSigned: False; Bit: UvcCameraAutoExposureMode),
    (Control: CameraControlExposureTime; Entity: UvcEntityCameraTerminal; Selector: CameraExposureTimeAbsolute;
     Size: 4; IsSigned: False; Bit: UvcCameraExposureTimeAbsolute));

function UvcStreamingControlLength(Version: Word): Integer;
begin
  if Version < $0110 then
    Result := 26
  else if Version < $0150 then
    Result := 34
  else
    Result := 48;
end;

procedure PutWord(Data: PByte; Value: Word);
begin
  Data[0] := Byte(Value);
  Data[1] := Byte(Value shr 8);
end;

procedure PutLong(Data: PByte; Value: LongWord);
begin
  Data[0] := Byte(Value);
  Data[1] := Byte(Value shr 8);
  Data[2] := Byte(Value shr 16);
  Data[3] := Byte(Value shr 24);
end;

function GetWord(Data: PByte): Word;
begin
  Result := Data[0] or (Word(Data[1]) shl 8);
end;

function GetLong(Data: PByte): LongWord;
begin
  Result := Data[0] or (LongWord(Data[1]) shl 8) or (LongWord(Data[2]) shl 16) or (LongWord(Data[3]) shl 24);
end;

procedure EncodeUvcStreamingControl(constref Control: TUvcStreamingControl; Data: PByte; Length: Integer);
var
  Full: array[0..UvcStreamingControlMaximum - 1] of Byte;
begin
  ZeroMemory(@Full[0], SizeOf(Full));
  PutWord(@Full[0], Control.Hint);
  Full[2] := Control.FormatIndex;
  Full[3] := Control.FrameIndex;
  PutLong(@Full[4], Control.FrameInterval);
  PutWord(@Full[8], Control.KeyFrameRate);
  PutWord(@Full[10], Control.PFrameRate);
  PutWord(@Full[12], Control.CompressionQuality);
  PutWord(@Full[14], Control.CompressionWindow);
  PutWord(@Full[16], Control.Delay);
  PutLong(@Full[18], Control.MaximumFrameBytes);
  PutLong(@Full[22], Control.MaximumPayloadBytes);
  PutLong(@Full[26], Control.ClockFrequency);
  Full[30] := Control.FramingInfo;
  Full[31] := Control.PreferredVersion;
  Full[32] := Control.MinimumVersion;
  Full[33] := Control.MaximumVersion;
  if Length > UvcStreamingControlMaximum then
    Length := UvcStreamingControlMaximum;
  if Length > 0 then
    CopyMemory(Data, @Full[0], Length);
end;

procedure DecodeUvcStreamingControl(Data: PByte; Length: Integer; out Control: TUvcStreamingControl);
var
  Full: array[0..UvcStreamingControlMaximum - 1] of Byte;
begin
  ZeroMemory(@Full[0], SizeOf(Full));
  if Length > UvcStreamingControlMaximum then
    Length := UvcStreamingControlMaximum;
  if Length > 0 then
    CopyMemory(@Full[0], Data, Length);
  ZeroMemory(@Control, SizeOf(Control));
  Control.Hint := GetWord(@Full[0]);
  Control.FormatIndex := Full[2];
  Control.FrameIndex := Full[3];
  Control.FrameInterval := GetLong(@Full[4]);
  Control.KeyFrameRate := GetWord(@Full[8]);
  Control.PFrameRate := GetWord(@Full[10]);
  Control.CompressionQuality := GetWord(@Full[12]);
  Control.CompressionWindow := GetWord(@Full[14]);
  Control.Delay := GetWord(@Full[16]);
  Control.MaximumFrameBytes := GetLong(@Full[18]);
  Control.MaximumPayloadBytes := GetLong(@Full[22]);
  Control.ClockFrequency := GetLong(@Full[26]);
  Control.FramingInfo := Full[30];
  Control.PreferredVersion := Full[31];
  Control.MinimumVersion := Full[32];
  Control.MaximumVersion := Full[33];
end;

procedure PrepareUvcProbe(FormatIndex, FrameIndex: Byte; Interval: LongWord; out Control: TUvcStreamingControl);
begin
  ZeroMemory(@Control, SizeOf(Control));
  Control.Hint := UvcHintFrameInterval;
  Control.FormatIndex := FormatIndex;
  Control.FrameIndex := FrameIndex;
  Control.FrameInterval := Interval;
end;

function UvcProbeIsUsable(constref Asked, Answer: TUvcStreamingControl): Boolean;
begin
  Result := (Answer.FormatIndex = Asked.FormatIndex) and (Answer.FrameIndex = Asked.FrameIndex) and
    (Answer.MaximumPayloadBytes > 0);
end;

function FindUvcControl(Control: LongWord; out Info: TUvcControlInfo): Boolean;
var
  Index: Integer;
begin
  for Index := Low(ControlTable) to High(ControlTable) do
    if ControlTable[Index].Control = Control then
    begin
      Info := ControlTable[Index];
      Exit(True);
    end;
  ZeroMemory(@Info, SizeOf(Info));
  Result := False;
end;

function UvcControlPresent(constref Video: TUvcFunction; constref Info: TUvcControlInfo): Boolean;
begin
  if Info.Entity = UvcEntityProcessingUnit then
    Result := (Video.ProcessingUnitId <> 0) and (((Video.ProcessingControls shr Info.Bit) and 1) <> 0)
  else
    Result := (Video.CameraTerminalId <> 0) and (((Video.CameraControls shr Info.Bit) and 1) <> 0);
end;

function UvcControlMask(constref Video: TUvcFunction): LongWord;
var
  Index: Integer;
begin
  Result := 0;
  for Index := Low(ControlTable) to High(ControlTable) do
    if UvcControlPresent(Video, ControlTable[Index]) then
      Result := Result or (LongWord(1) shl ControlTable[Index].Control);
end;

function UvcControlIndex(constref Video: TUvcFunction; constref Info: TUvcControlInfo): Word;
var
  Entity: Byte;
begin
  if Info.Entity = UvcEntityProcessingUnit then
    Entity := Video.ProcessingUnitId
  else
    Entity := Video.CameraTerminalId;
  Result := (Word(Entity) shl 8) or Video.ControlInterface;
end;

function DecodeUvcControlValue(Data: PByte; Size: Byte; IsSigned: Boolean): LongInt;
var
  Raw: LongWord;
  Index: Integer;
begin
  Raw := 0;
  if Size > 4 then
    Size := 4;
  for Index := 0 to Integer(Size) - 1 do
    Raw := Raw or (LongWord(Data[Index]) shl (8 * Index));
  if IsSigned and (Size < 4) and (Size > 0) and ((Raw shr (8 * Size - 1)) and 1 <> 0) then
    Raw := Raw or (High(LongWord) shl (8 * Size));
  Result := LongInt(Raw);
end;

procedure EncodeUvcControlValue(Value: LongInt; Size: Byte; Data: PByte);
var
  Index: Integer;
begin
  if Size > 4 then
    Size := 4;
  for Index := 0 to Integer(Size) - 1 do
    Data[Index] := Byte(LongWord(Value) shr (8 * Index));
end;

function UvcExposureModeFor(On: Boolean; SupportedModes: Byte): Byte;
begin
  if not On then
    Exit(UvcExposureManual);
  { Aperture priority is what most webcams call auto; plain auto where
    it is the one offered. }
  if (SupportedModes = 0) or ((SupportedModes and UvcExposureAperturePriority) <> 0) then
    Result := UvcExposureAperturePriority
  else
    Result := UvcExposureAuto;
end;

function UvcExposureModeIsAuto(Mode: Byte): Boolean;
begin
  Result := (Mode and (UvcExposureAuto or UvcExposureAperturePriority)) <> 0;
end;

end.
