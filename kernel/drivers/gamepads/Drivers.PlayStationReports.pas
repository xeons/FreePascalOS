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
  PlayStation pads over USB: the DualShock 3 (054C:0268), the
  DualShock 4 (054C:05C4, its second version 09CC and the USB wireless
  adapter 0BA0), the DualSense (0CE6) and the DualSense Edge (0DF2).
  All are HID devices, but their report descriptors say little of what
  the reports hold, so each is read by its known layout. Offsets below
  count the report id as byte 0.

  DualShock 3, input report 01h: 2 Select, L3, R3, Start, D-pad up,
  right, down, left (bits 0-7); 3 L2, R2, L1, R1, Triangle, Circle,
  Cross, Square; 4 PS (bit 0); 6-9 left X, left Y, right X, right Y
  (0-255, down positive); 18 and 19 L2 and R2 pressed 0-255; 41, 43, 45
  the accelerometer's X, Y, Z (big-endian, 10 bits, 512 at rest, about
  113 a g). It reports nothing until it is asked for feature report F2h
  (and F5h) and sent feature report F4h 42h 0Ch 00h 00h. Output report
  01h: 2 the small motor on, 4 the big motor's strength, 9 the player
  lights (bits 1-4), then each light's blink timing.

  DualShock 4, input report 01h: 1-4 the sticks; 5 the D-pad as a hat
  (bits 0-3, 8 centred), Square, Cross, Circle, Triangle (4-7); 6 L1,
  R1, L2, R2, Share, Options, L3, R3; 7 PS, the touch pad's click;
  8 and 9 the triggers; 13-18 the gyroscope's and 19-24 the
  accelerometer's X, Y, Z (signed 16-bit, about 16 a degree a second
  and 8192 a g); 30 the battery (0-10 in bits 0-3, bit 4 the cable);
  35 and 39 the two touch points. Output report 05h: 1 what is set
  (07h: motors, light bar, flashing), 4 the small motor, 5 the big
  one, 6-8 the light bar's red, green, blue.

  DualSense, input report 01h: 1-4 the sticks, 5 and 6 the triggers;
  8 the D-pad hat and Square, Cross, Circle, Triangle as the DualShock
  4's byte 5; 9 L1, R1, L2, R2, Create, Options, L3, R3; 10 PS, the
  touch pad's click, Mute, and on the Edge the left and right function
  buttons and the left and right paddles (bits 4-7); 16-21 the
  gyroscope, 22-27 the accelerometer; 33 and 37 the touch points;
  53 the battery (0-10 in bits 0-3, bits 4-7: 0 discharging, 1
  charging, 2 full). Output report 02h (48 bytes): 1 and 2 what is set,
  3 the small motor, 4 the big one, 11 and 22 the right and left
  triggers' effects (11 bytes each), 39 more of what is set, 42 the
  light bar's setup, 44 the five player lights, 45-47 the light bar's
  colour.

  A touch point: byte 0 bit 7 set while nothing touches; X in the 12
  bits of bytes 1 and 2's low half, Y in byte 2's high half and byte 3.
  The DualShock 4's pad is 1920 by 942, the DualSense's 1920 by 1080.

  The layouts are those Sony's pads are documented to send by SDL's
  and the Linux community's descriptions; written for this system.

  Plain Pascal with no kernel dependencies (tools/GamepadReportTest).
}
unit Drivers.PlayStationReports;

{$mode objfpc}
{$pointermath on}

interface

uses
  Abi.SystemCalls,
  Drivers.GamepadMessages;

const
  VendorSony = $054C;
  ProductDualShock3 = $0268;
  ProductDualShock4 = $05C4;
  ProductDualShock4Second = $09CC;
  ProductDualShock4Adapter = $0BA0;
  ProductDualSense = $0CE6;
  ProductDualSenseEdge = $0DF2;

{ Which PlayStation protocol (GamepadProtocol*) a Sony device speaks, 0
  if it is none of these pads. }
function PlayStationProtocolOf(Vendor, Product: Word): Word;

procedure QueueDualShock3Start(var Queue: TGamepadMessageQueue);
function ReadDualShock3Report(Data: PByte; Length: LongWord; var State: TAbiGamepadState): Boolean;
procedure QueueDualShock3Output(var Queue: TGamepadMessageQueue; Purpose: TGamepadMessagePurpose;
  const Rumble: TAbiGamepadRumble; Player: LongInt);

function ReadDualShock4Report(Data: PByte; Length: LongWord; var State: TAbiGamepadState): Boolean;
procedure QueueDualShock4Output(var Queue: TGamepadMessageQueue; Purpose: TGamepadMessagePurpose;
  const Rumble: TAbiGamepadRumble; Red, Green, Blue: Byte);

function ReadDualSenseReport(Data: PByte; Length: LongWord; IsEdge: Boolean; var State: TAbiGamepadState): Boolean;
{ The first output report: the light bar taken over from its start-up
  fade, the triggers without effects. }
procedure QueueDualSenseStart(var Queue: TGamepadMessageQueue);
procedure QueueDualSenseOutput(var Queue: TGamepadMessageQueue; Purpose: TGamepadMessagePurpose;
  const Rumble: TAbiGamepadRumble; Red, Green, Blue: Byte; Player: LongInt);

{ The light bar's colour for a player (as SDL picks them). }
procedure PlayerColor(Player: LongInt; out Red, Green, Blue: Byte);

implementation

uses
  Runtime.Memory;

const
  DualShock4TouchWidth = 1920;
  DualShock4TouchHeight = 942;
  DualSenseTouchWidth = 1920;
  DualSenseTouchHeight = 1080;
  { Raw motion units: about 16 a degree a second, 8192 a g. }
  GyroscopeUnitsPerDegree = 16;
  AccelerometerUnitsPerG = 8192;
  StandardGravityMilli = 9807;
  DualShock3RestValue = 512;
  DualShock3UnitsPerG = 113;

function PlayStationProtocolOf(Vendor, Product: Word): Word;
begin
  Result := 0;
  if Vendor <> VendorSony then
    Exit;
  case Product of
    ProductDualShock3: Result := GamepadProtocolDualShock3;
    ProductDualShock4, ProductDualShock4Second, ProductDualShock4Adapter: Result := GamepadProtocolDualShock4;
    ProductDualSense, ProductDualSenseEdge: Result := GamepadProtocolDualSense;
  end;
end;

procedure SetBit(var State: TAbiGamepadState; Value: Byte; Bit: Byte; Button: LongWord);
begin
  SetGamepadButton(State, Button, (Value and (1 shl Bit)) <> 0);
end;

{ --- DualShock 3 ---------------------------------------------------------------- }

procedure QueueDualShock3Start(var Queue: TGamepadMessageQueue);
const
  Enable: array[0..4] of Byte = ($F4, $42, $0C, $00, $00);
var
  Request: array[0..0] of Byte;
begin
  Request[0] := $F2;
  QueueGamepadMessage(Queue, GamepadGetFeatureReport, GamepadPurposeSetup, $F2, @Request[0], 17);
  Request[0] := $F5;
  QueueGamepadMessage(Queue, GamepadGetFeatureReport, GamepadPurposeSetup, $F5, @Request[0], 8);
  QueueGamepadMessage(Queue, GamepadSendFeatureReport, GamepadPurposeSetup, $F4, @Enable[0], SizeOf(Enable));
end;

function DualShock3Acceleration(Data: PByte): LongInt;
var
  Raw: LongInt;
begin
  Raw := (LongInt(Data[0]) shl 8) or Data[1];
  Result := (Raw - DualShock3RestValue) * StandardGravityMilli div DualShock3UnitsPerG;
end;

function ReadDualShock3Report(Data: PByte; Length: LongWord; var State: TAbiGamepadState): Boolean;
begin
  Result := (Length >= 49) and (Data[0] = $01);
  if not Result then
    Exit;
  SetBit(State, Data[2], 0, GamepadButtonBack);
  SetBit(State, Data[2], 1, GamepadButtonLeftStick);
  SetBit(State, Data[2], 2, GamepadButtonRightStick);
  SetBit(State, Data[2], 3, GamepadButtonStart);
  SetBit(State, Data[2], 4, GamepadButtonDpadUp);
  SetBit(State, Data[2], 5, GamepadButtonDpadRight);
  SetBit(State, Data[2], 6, GamepadButtonDpadDown);
  SetBit(State, Data[2], 7, GamepadButtonDpadLeft);
  SetBit(State, Data[3], 2, GamepadButtonLeftShoulder);
  SetBit(State, Data[3], 3, GamepadButtonRightShoulder);
  SetBit(State, Data[3], 4, GamepadButtonNorth);
  SetBit(State, Data[3], 5, GamepadButtonEast);
  SetBit(State, Data[3], 6, GamepadButtonSouth);
  SetBit(State, Data[3], 7, GamepadButtonWest);
  SetBit(State, Data[4], 0, GamepadButtonGuide);
  State.Axes[GamepadAxisLeftX] := StickFromUnsigned8(Data[6]);
  State.Axes[GamepadAxisLeftY] := StickFromUnsigned8(Data[7]);
  State.Axes[GamepadAxisRightX] := StickFromUnsigned8(Data[8]);
  State.Axes[GamepadAxisRightY] := StickFromUnsigned8(Data[9]);
  State.Axes[GamepadAxisLeftTrigger] := TriggerFromRange(Data[18], 255);
  State.Axes[GamepadAxisRightTrigger] := TriggerFromRange(Data[19], 255);
  State.Accelerometer[0] := DualShock3Acceleration(@Data[41]);
  State.Accelerometer[1] := DualShock3Acceleration(@Data[43]);
  State.Accelerometer[2] := DualShock3Acceleration(@Data[45]);
  State.BatteryState := GamepadBatteryWired;
end;

procedure QueueDualShock3Output(var Queue: TGamepadMessageQueue; Purpose: TGamepadMessagePurpose;
  const Rumble: TAbiGamepadRumble; Player: LongInt);
const
  LightTiming: array[0..4] of Byte = ($FF, $27, $10, $00, $32);
var
  Report: array[0..34] of Byte;
  Light: LongWord;
  Index: LongWord;
begin
  ZeroMemory(@Report[0], SizeOf(Report));
  Report[0] := $01;
  Report[1] := $FF;
  if Rumble.HighFrequency <> 0 then
    Report[2] := 1;
  Report[3] := $FF;
  Report[4] := Byte(Rumble.LowFrequency shr 8);
  if Player >= 0 then
    Report[9] := Byte(1 shl ((Player mod 4) + 1));
  for Light := 0 to 3 do
    for Index := 0 to 4 do
      Report[10 + Light * 5 + Index] := LightTiming[Index];
  QueueGamepadMessage(Queue, GamepadSendOutputReport, Purpose, $01, @Report[0], SizeOf(Report));
end;

{ --- DualShock 4 and DualSense ------------------------------------------------------ }

procedure ReadFaceButtonsAndHat(var State: TAbiGamepadState; Value: Byte);
begin
  SetDpadFromDirection(State, Value and $0F);
  SetBit(State, Value, 4, GamepadButtonWest);
  SetBit(State, Value, 5, GamepadButtonSouth);
  SetBit(State, Value, 6, GamepadButtonEast);
  SetBit(State, Value, 7, GamepadButtonNorth);
end;

procedure ReadShoulderButtons(var State: TAbiGamepadState; Value: Byte);
begin
  SetBit(State, Value, 0, GamepadButtonLeftShoulder);
  SetBit(State, Value, 1, GamepadButtonRightShoulder);
  SetBit(State, Value, 4, GamepadButtonBack);
  SetBit(State, Value, 5, GamepadButtonStart);
  SetBit(State, Value, 6, GamepadButtonLeftStick);
  SetBit(State, Value, 7, GamepadButtonRightStick);
end;

procedure ReadTouchPoint(Data: PByte; Width, Height: LongWord; out Touch: TAbiGamepadTouch);
var
  X: LongWord;
  Y: LongWord;
begin
  Touch.Down := Ord((Data[0] and $80) = 0);
  X := LongWord(Data[1]) or (LongWord(Data[2] and $0F) shl 8);
  Y := (LongWord(Data[2]) shr 4) or (LongWord(Data[3]) shl 4);
  if X >= Width then
    X := Width - 1;
  if Y >= Height then
    Y := Height - 1;
  Touch.X := LongInt(X * GamepadTouchMaximum div (Width - 1));
  Touch.Y := LongInt(Y * GamepadTouchMaximum div (Height - 1));
end;

procedure ReadMotion(Data: PByte; var State: TAbiGamepadState);
var
  Axis: LongWord;
begin
  for Axis := 0 to 2 do
  begin
    State.Gyroscope[Axis] := LongInt(ReadSmallInt(@Data[Axis * 2])) * 1000 div GyroscopeUnitsPerDegree;
    State.Accelerometer[Axis] := LongInt(Int64(ReadSmallInt(@Data[6 + Axis * 2])) * StandardGravityMilli div
      AccelerometerUnitsPerG);
  end;
end;

function ReadDualShock4Report(Data: PByte; Length: LongWord; var State: TAbiGamepadState): Boolean;
var
  Level: LongInt;
begin
  Result := (Length >= 43) and (Data[0] = $01);
  if not Result then
    Exit;
  State.Axes[GamepadAxisLeftX] := StickFromUnsigned8(Data[1]);
  State.Axes[GamepadAxisLeftY] := StickFromUnsigned8(Data[2]);
  State.Axes[GamepadAxisRightX] := StickFromUnsigned8(Data[3]);
  State.Axes[GamepadAxisRightY] := StickFromUnsigned8(Data[4]);
  ReadFaceButtonsAndHat(State, Data[5]);
  ReadShoulderButtons(State, Data[6]);
  SetBit(State, Data[7], 0, GamepadButtonGuide);
  SetBit(State, Data[7], 1, GamepadButtonTouchpad);
  State.Axes[GamepadAxisLeftTrigger] := TriggerFromRange(Data[8], 255);
  State.Axes[GamepadAxisRightTrigger] := TriggerFromRange(Data[9], 255);
  ReadMotion(@Data[13], State);
  Level := Data[30] and $0F;
  if (Data[30] and $10) <> 0 then
  begin
    { On the cable the level goes to 11 once charged. }
    if Level >= 11 then
    begin
      State.BatteryState := GamepadBatteryFull;
      Level := 10;
    end
    else
      State.BatteryState := GamepadBatteryCharging;
  end
  else
    State.BatteryState := GamepadBatteryDischarging;
  if Level > 10 then
    Level := 10;
  State.BatteryLevel := Level * 10;
  ReadTouchPoint(@Data[35], DualShock4TouchWidth, DualShock4TouchHeight, State.Touches[0]);
  ReadTouchPoint(@Data[39], DualShock4TouchWidth, DualShock4TouchHeight, State.Touches[1]);
end;

procedure QueueDualShock4Output(var Queue: TGamepadMessageQueue; Purpose: TGamepadMessagePurpose;
  const Rumble: TAbiGamepadRumble; Red, Green, Blue: Byte);
var
  Report: array[0..31] of Byte;
begin
  ZeroMemory(@Report[0], SizeOf(Report));
  Report[0] := $05;
  Report[1] := $07;
  Report[2] := $04;
  Report[4] := Byte(Rumble.HighFrequency shr 8);
  Report[5] := Byte(Rumble.LowFrequency shr 8);
  Report[6] := Red;
  Report[7] := Green;
  Report[8] := Blue;
  QueueGamepadMessage(Queue, GamepadSendOutputReport, Purpose, $05, @Report[0], SizeOf(Report));
end;

function ReadDualSenseReport(Data: PByte; Length: LongWord; IsEdge: Boolean; var State: TAbiGamepadState): Boolean;
var
  Level: LongInt;
begin
  Result := (Length >= 54) and (Data[0] = $01);
  if not Result then
    Exit;
  State.Axes[GamepadAxisLeftX] := StickFromUnsigned8(Data[1]);
  State.Axes[GamepadAxisLeftY] := StickFromUnsigned8(Data[2]);
  State.Axes[GamepadAxisRightX] := StickFromUnsigned8(Data[3]);
  State.Axes[GamepadAxisRightY] := StickFromUnsigned8(Data[4]);
  State.Axes[GamepadAxisLeftTrigger] := TriggerFromRange(Data[5], 255);
  State.Axes[GamepadAxisRightTrigger] := TriggerFromRange(Data[6], 255);
  ReadFaceButtonsAndHat(State, Data[8]);
  ReadShoulderButtons(State, Data[9]);
  SetBit(State, Data[10], 0, GamepadButtonGuide);
  SetBit(State, Data[10], 1, GamepadButtonTouchpad);
  SetBit(State, Data[10], 2, GamepadButtonMisc);
  if IsEdge then
  begin
    SetBit(State, Data[10], 4, GamepadButtonLeftPaddle2);
    SetBit(State, Data[10], 5, GamepadButtonRightPaddle2);
    SetBit(State, Data[10], 6, GamepadButtonLeftPaddle1);
    SetBit(State, Data[10], 7, GamepadButtonRightPaddle1);
  end;
  ReadMotion(@Data[16], State);
  ReadTouchPoint(@Data[33], DualSenseTouchWidth, DualSenseTouchHeight, State.Touches[0]);
  ReadTouchPoint(@Data[37], DualSenseTouchWidth, DualSenseTouchHeight, State.Touches[1]);
  Level := Data[53] and $0F;
  if Level > 10 then
    Level := 10;
  State.BatteryLevel := Level * 10;
  case Data[53] shr 4 of
    0: State.BatteryState := GamepadBatteryDischarging;
    1: State.BatteryState := GamepadBatteryCharging;
    2: State.BatteryState := GamepadBatteryFull;
  else
    State.BatteryState := GamepadBatteryUnknown;
  end;
end;

const
  DualSenseOutputLength = 48;
  { Byte 1. }
  DualSenseCompatibleVibration = $01;
  DualSenseHapticsSelect = $02;
  DualSenseRightTriggerEffect = $04;
  DualSenseLeftTriggerEffect = $08;
  { Byte 2. }
  DualSenseLightBarControl = $04;
  DualSensePlayerLightsControl = $10;
  { Byte 39. }
  DualSenseLightBarSetupControl = $02;
  DualSenseCompatibleVibration2 = $04;
  { Byte 42: the start-up fade let go. }
  DualSenseLightBarFadeOut = $02;
  { A trigger effect that does nothing. }
  DualSenseTriggerOff = $05;

procedure QueueDualSenseStart(var Queue: TGamepadMessageQueue);
var
  Report: array[0..DualSenseOutputLength - 1] of Byte;
begin
  ZeroMemory(@Report[0], SizeOf(Report));
  Report[0] := $02;
  Report[1] := DualSenseRightTriggerEffect or DualSenseLeftTriggerEffect;
  Report[11] := DualSenseTriggerOff;
  Report[22] := DualSenseTriggerOff;
  Report[39] := DualSenseLightBarSetupControl;
  Report[42] := DualSenseLightBarFadeOut;
  QueueGamepadMessage(Queue, GamepadSendOutputReport, GamepadPurposeSetup, $02, @Report[0], SizeOf(Report));
end;

function DualSensePlayerPattern(Player: LongInt): Byte;
const
  Patterns: array[0..4] of Byte = ($04, $0A, $15, $1B, $1F);
begin
  if Player < 0 then
    Exit(0);
  Result := Patterns[Player mod 5];
end;

procedure QueueDualSenseOutput(var Queue: TGamepadMessageQueue; Purpose: TGamepadMessagePurpose;
  const Rumble: TAbiGamepadRumble; Red, Green, Blue: Byte; Player: LongInt);
var
  Report: array[0..DualSenseOutputLength - 1] of Byte;
begin
  ZeroMemory(@Report[0], SizeOf(Report));
  Report[0] := $02;
  Report[1] := DualSenseCompatibleVibration or DualSenseHapticsSelect;
  Report[2] := DualSenseLightBarControl or DualSensePlayerLightsControl;
  Report[3] := Byte(Rumble.HighFrequency shr 8);
  Report[4] := Byte(Rumble.LowFrequency shr 8);
  Report[39] := DualSenseCompatibleVibration2;
  Report[44] := DualSensePlayerPattern(Player);
  Report[45] := Red;
  Report[46] := Green;
  Report[47] := Blue;
  QueueGamepadMessage(Queue, GamepadSendOutputReport, Purpose, $02, @Report[0], SizeOf(Report));
end;

procedure PlayerColor(Player: LongInt; out Red, Green, Blue: Byte);
const
  Colors: array[0..7, 0..2] of Byte = (
    ($00, $00, $40),   { blue }
    ($40, $00, $00),   { red }
    ($00, $40, $00),   { green }
    ($20, $00, $20),   { pink }
    ($20, $10, $00),   { orange }
    ($00, $10, $10),   { teal }
    ($10, $10, $10),   { white }
    ($10, $00, $20));  { purple }
begin
  if Player < 0 then
    Player := 0;
  Red := Colors[Player mod 8, 0];
  Green := Colors[Player mod 8, 1];
  Blue := Colors[Player mod 8, 2];
end;

end.
