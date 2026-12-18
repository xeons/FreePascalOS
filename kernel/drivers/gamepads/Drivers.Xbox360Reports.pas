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
  Xbox 360 pads over USB: wired pads, and the pads of the Xbox 360
  Wireless Receiver for Windows. Neither is HID: their interfaces are
  vendor-specific (class FFh, subclass 5Dh; protocol 01h wired, 81h a
  receiver's pad link, of which a receiver has four).

  A wired pad's input report (interrupt IN, 20 bytes):

    0  message type 00h       1  length 14h
    2  D-pad up, down, left, right (bits 0-3), Start, Back, left and
       right stick clicks (bits 4-7)
    3  LB, RB, Guide (bits 0-2), A, B, X, Y (bits 4-7)
    4  left trigger 0-255     5  right trigger
    6  left X, 8 left Y, 10 right X, 12 right Y: signed 16-bit, up
       positive

  It is told (interrupt OUT) which player it is by the ring of lights
  round its Guide button, 01h 03h PATTERN (06h-09h: quarter 1-4 lit),
  and to rumble with 00h 08h 00h BIG SMALL 00h 00h 00h. Messages of
  other types (01h: the lights it shows, 03h: rumble status, 08h:
  attachments) carry nothing for the standard layout.

  A receiver's pad link sends 08h STATUS when a pad (bit 7 of STATUS)
  or a headset (bit 6) comes or goes, and pad reports as 00h 01h 00h
  F0h 00h 13h followed by the wired report's bytes 2-13 (so its buttons
  are at 6 and 7). 00h 00h 00h 13h LEVEL reports the battery (LEVEL
  0-255). The host asks which pads are there with 08h 00h 0Fh C0h and
  eight zeros, and sends a pad its lights (00h 00h 08h 40h+PATTERN)
  and rumble (00h 01h 0Fh C0h 00h BIG SMALL), each twelve bytes.

  The layout follows the pads' documented behaviour as Microsoft's
  XInput reports it, and the descriptions of the protocol published by
  the Free60 project and SDL; written for this system.

  Plain Pascal with no kernel dependencies (tools/GamepadReportTest).
}
unit Drivers.Xbox360Reports;

{$mode objfpc}
{$pointermath on}

interface

uses
  Abi.SystemCalls,
  Drivers.GamepadMessages;

const
  Xbox360ReportLength = 20;
  Xbox360WirelessMessageLength = 12;

type
  TXbox360WirelessReport = (
    Xbox360WirelessNothing,
    { Pad data (the state was read). }
    Xbox360WirelessPadData,
    { A presence message: see PadPresent. }
    Xbox360WirelessPresence,
    Xbox360WirelessBattery);

{ Reads a wired pad's report (or the same bytes from a receiver, from
  their offset): True if it was an input report. }
function ReadXbox360Report(Data: PByte; Length: LongWord; var State: TAbiGamepadState): Boolean;
{ Reads one message of a receiver's pad link: pad data into State, a
  presence message into PadPresent, the battery into State. }
function ReadXbox360WirelessReport(Data: PByte; Length: LongWord; var State: TAbiGamepadState;
  out PadPresent: Boolean): TXbox360WirelessReport;

{ The lights for player Player (0-3; anything else: all off). }
procedure QueueXbox360Lights(var Queue: TGamepadMessageQueue; Player: LongInt);
procedure QueueXbox360Rumble(var Queue: TGamepadMessageQueue; Big, Small: Word);
procedure QueueXbox360WirelessPresenceQuery(var Queue: TGamepadMessageQueue);
procedure QueueXbox360WirelessLights(var Queue: TGamepadMessageQueue; Player: LongInt);
procedure QueueXbox360WirelessRumble(var Queue: TGamepadMessageQueue; Big, Small: Word);

implementation

const
  { The lights' patterns: off, and one quarter lit for players 1-4. }
  LightsOff = $00;
  LightsFirstPlayer = $06;
  WirelessPadDataOffset = 4;

procedure SetBit(var State: TAbiGamepadState; Value: Byte; Bit: Byte; Button: LongWord);
begin
  SetGamepadButton(State, Button, (Value and (1 shl Bit)) <> 0);
end;

{ The twelve bytes from the buttons on (a wired report's byte 2). }
procedure ReadPadBytes(Data: PByte; var State: TAbiGamepadState);
begin
  SetBit(State, Data[0], 0, GamepadButtonDpadUp);
  SetBit(State, Data[0], 1, GamepadButtonDpadDown);
  SetBit(State, Data[0], 2, GamepadButtonDpadLeft);
  SetBit(State, Data[0], 3, GamepadButtonDpadRight);
  SetBit(State, Data[0], 4, GamepadButtonStart);
  SetBit(State, Data[0], 5, GamepadButtonBack);
  SetBit(State, Data[0], 6, GamepadButtonLeftStick);
  SetBit(State, Data[0], 7, GamepadButtonRightStick);
  SetBit(State, Data[1], 0, GamepadButtonLeftShoulder);
  SetBit(State, Data[1], 1, GamepadButtonRightShoulder);
  SetBit(State, Data[1], 2, GamepadButtonGuide);
  SetBit(State, Data[1], 4, GamepadButtonSouth);
  SetBit(State, Data[1], 5, GamepadButtonEast);
  SetBit(State, Data[1], 6, GamepadButtonWest);
  SetBit(State, Data[1], 7, GamepadButtonNorth);
  State.Axes[GamepadAxisLeftTrigger] := TriggerFromRange(Data[2], 255);
  State.Axes[GamepadAxisRightTrigger] := TriggerFromRange(Data[3], 255);
  State.Axes[GamepadAxisLeftX] := ReadSmallInt(@Data[4]);
  State.Axes[GamepadAxisLeftY] := InvertedStick(ReadSmallInt(@Data[6]));
  State.Axes[GamepadAxisRightX] := ReadSmallInt(@Data[8]);
  State.Axes[GamepadAxisRightY] := InvertedStick(ReadSmallInt(@Data[10]));
end;

function ReadXbox360Report(Data: PByte; Length: LongWord; var State: TAbiGamepadState): Boolean;
begin
  Result := (Length >= 14) and (Data[0] = $00) and (Data[1] >= $0E);
  if Result then
    ReadPadBytes(@Data[2], State);
end;

function ReadXbox360WirelessReport(Data: PByte; Length: LongWord; var State: TAbiGamepadState;
  out PadPresent: Boolean): TXbox360WirelessReport;
begin
  PadPresent := False;
  Result := Xbox360WirelessNothing;
  if Length < 2 then
    Exit;
  if Data[0] = $08 then
  begin
    PadPresent := (Data[1] and $80) <> 0;
    Exit(Xbox360WirelessPresence);
  end;
  if Length < 5 then
    Exit;
  if (Length >= WirelessPadDataOffset + 2 + 12) and (Data[0] = $00) and (Data[1] = $01) and (Data[5] = $13) then
  begin
    ReadPadBytes(@Data[WirelessPadDataOffset + 2], State);
    Exit(Xbox360WirelessPadData);
  end;
  if (Data[0] = $00) and (Data[1] = $00) and (Data[3] = $13) then
  begin
    State.BatteryLevel := LongInt(Data[4]) * 100 div 255;
    State.BatteryState := GamepadBatteryDischarging;
    Exit(Xbox360WirelessBattery);
  end;
end;

procedure QueueInterrupt(var Queue: TGamepadMessageQueue; Purpose: TGamepadMessagePurpose;
  const Bytes: array of Byte);
begin
  QueueGamepadMessage(Queue, GamepadSendInterrupt, Purpose, 0, @Bytes[0], Length(Bytes));
end;

function PatternFor(Player: LongInt): Byte;
begin
  if (Player < 0) or (Player > 3) then
    Exit(LightsOff);
  Result := Byte(LightsFirstPlayer + Player);
end;

procedure QueueXbox360Lights(var Queue: TGamepadMessageQueue; Player: LongInt);
begin
  QueueInterrupt(Queue, GamepadPurposeLights, [$01, $03, PatternFor(Player)]);
end;

procedure QueueXbox360Rumble(var Queue: TGamepadMessageQueue; Big, Small: Word);
begin
  QueueInterrupt(Queue, GamepadPurposeRumble, [$00, $08, $00, Byte(Big shr 8), Byte(Small shr 8), $00, $00, $00]);
end;

procedure QueueXbox360WirelessPresenceQuery(var Queue: TGamepadMessageQueue);
begin
  QueueInterrupt(Queue, GamepadPurposeSetup, [$08, $00, $0F, $C0, $00, $00, $00, $00, $00, $00, $00, $00]);
end;

procedure QueueXbox360WirelessLights(var Queue: TGamepadMessageQueue; Player: LongInt);
begin
  QueueInterrupt(Queue, GamepadPurposeLights,
    [$00, $00, $08, $40 or PatternFor(Player), $00, $00, $00, $00, $00, $00, $00, $00]);
end;

procedure QueueXbox360WirelessRumble(var Queue: TGamepadMessageQueue; Big, Small: Word);
begin
  QueueInterrupt(Queue, GamepadPurposeRumble,
    [$00, $01, $0F, $C0, $00, Byte(Big shr 8), Byte(Small shr 8), $00, $00, $00, $00, $00]);
end;

end.
