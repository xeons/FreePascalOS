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
  What a game controller's protocol code shares: the messages it wants
  sent to the controller, and the small conversions every decoder makes
  into the standard layout (TAbiGamepadState).

  A protocol never sends anything itself (it runs where waiting is not
  allowed, and in the host test): it queues messages, each with how it
  goes out - on the interrupt OUT endpoint, or as a HID SET_REPORT or
  GET_REPORT on the control endpoint - and the transport (Drivers.
  UsbGamepads, or Drivers.VirtualGamepads for tests) takes them in
  order. A message with a purpose that replaces (rumble, lights) takes
  the place of one of the same purpose still waiting, so a program
  changing the rumble every frame never fills the queue.

  Plain Pascal with no kernel dependencies (tools/GamepadReportTest).
}
unit Drivers.GamepadMessages;

{$mode objfpc}
{$pointermath on}

interface

uses
  Abi.SystemCalls;

const
  MaximumGamepadMessageBytes = 64;
  GamepadMessageQueueCapacity = 8;

type
  TGamepadMessageTransport = (
    { Data on the interrupt OUT endpoint. }
    GamepadSendInterrupt,
    { SET_REPORT of an output report (ReportId) with Data (which starts
      with the id when the id is not 0). }
    GamepadSendOutputReport,
    { SET_REPORT of a feature report. }
    GamepadSendFeatureReport,
    { GET_REPORT of a feature report of Length bytes (the answer is not
      looked at: asking is what the controller waits for). }
    GamepadGetFeatureReport);

  TGamepadMessagePurpose = (
    GamepadPurposeSetup,
    GamepadPurposeAcknowledge,
    { These replace a waiting message of their purpose. }
    GamepadPurposeRumble,
    GamepadPurposeLights);

  TGamepadMessage = record
    Transport: TGamepadMessageTransport;
    Purpose: TGamepadMessagePurpose;
    ReportId: Byte;
    Length: Word;
    Data: array[0..MaximumGamepadMessageBytes - 1] of Byte;
  end;
  PGamepadMessage = ^TGamepadMessage;

  TGamepadMessageQueue = record
    Messages: array[0..GamepadMessageQueueCapacity - 1] of TGamepadMessage;
    Start: LongWord;
    Count: LongWord;
    { Messages that found the queue full. }
    Dropped: LongWord;
  end;

procedure ClearGamepadMessages(out Queue: TGamepadMessageQueue);
{ Queues Length bytes of Data (at most MaximumGamepadMessageBytes); a
  rumble or lights message replaces one of its purpose that waits. }
procedure QueueGamepadMessage(var Queue: TGamepadMessageQueue; Transport: TGamepadMessageTransport;
  Purpose: TGamepadMessagePurpose; ReportId: Byte; Data: PByte; Length: LongWord);
{ The oldest message, taken off the queue; False if there is none. }
function TakeGamepadMessage(var Queue: TGamepadMessageQueue; out Message: TGamepadMessage): Boolean;

{ The standard layout's helpers. }
procedure ClearGamepadState(out State: TAbiGamepadState);
procedure SetGamepadButton(var State: TAbiGamepadState; Button: LongWord; Held: Boolean);
function GamepadButtonHeld(const State: TAbiGamepadState; Button: LongWord): Boolean;
{ A stick axis of 0-255 (128 the middle) as -32768 to 32767. }
function StickFromUnsigned8(Value: Byte): LongInt;
{ A trigger of 0 to Maximum as 0 to 32767. }
function TriggerFromRange(Value, Maximum: LongInt): LongInt;
{ A signed 16-bit stick value turned upside down (up positive to down
  positive), kept in range. }
function InvertedStick(Value: SmallInt): LongInt;
{ A hat switch of eight directions (0 up, then clockwise; anything
  else: centred) as the D-pad's four buttons. }
procedure SetDpadFromDirection(var State: TAbiGamepadState; Direction: LongWord);
{ The same as GamepadHat* bits. }
function HatBitsFromDirection(Direction: LongWord): LongWord;
{ Little-endian reads. }
function ReadWord(Data: PByte): Word;
function ReadSmallInt(Data: PByte): SmallInt;

implementation

uses
  Runtime.Memory;

procedure ClearGamepadMessages(out Queue: TGamepadMessageQueue);
begin
  ZeroMemory(@Queue, SizeOf(Queue));
end;

procedure FillMessage(var Message: TGamepadMessage; Transport: TGamepadMessageTransport;
  Purpose: TGamepadMessagePurpose; ReportId: Byte; Data: PByte; Length: LongWord);
var
  Index: LongWord;
begin
  ZeroMemory(@Message, SizeOf(Message));
  if Length > MaximumGamepadMessageBytes then
    Length := MaximumGamepadMessageBytes;
  Message.Transport := Transport;
  Message.Purpose := Purpose;
  Message.ReportId := ReportId;
  Message.Length := Length;
  Index := 0;
  while Index < Length do
  begin
    Message.Data[Index] := Data[Index];
    Inc(Index);
  end;
end;

procedure QueueGamepadMessage(var Queue: TGamepadMessageQueue; Transport: TGamepadMessageTransport;
  Purpose: TGamepadMessagePurpose; ReportId: Byte; Data: PByte; Length: LongWord);
var
  Index: LongWord;
  Position: LongWord;
begin
  if Purpose in [GamepadPurposeRumble, GamepadPurposeLights] then
  begin
    Index := 0;
    while Index < Queue.Count do
    begin
      Position := (Queue.Start + Index) mod GamepadMessageQueueCapacity;
      if Queue.Messages[Position].Purpose = Purpose then
      begin
        FillMessage(Queue.Messages[Position], Transport, Purpose, ReportId, Data, Length);
        Exit;
      end;
      Inc(Index);
    end;
  end;
  if Queue.Count = GamepadMessageQueueCapacity then
  begin
    Inc(Queue.Dropped);
    Exit;
  end;
  Position := (Queue.Start + Queue.Count) mod GamepadMessageQueueCapacity;
  FillMessage(Queue.Messages[Position], Transport, Purpose, ReportId, Data, Length);
  Inc(Queue.Count);
end;

function TakeGamepadMessage(var Queue: TGamepadMessageQueue; out Message: TGamepadMessage): Boolean;
begin
  Result := Queue.Count > 0;
  if not Result then
  begin
    ZeroMemory(@Message, SizeOf(Message));
    Exit;
  end;
  Message := Queue.Messages[Queue.Start];
  Queue.Start := (Queue.Start + 1) mod GamepadMessageQueueCapacity;
  Dec(Queue.Count);
end;

procedure ClearGamepadState(out State: TAbiGamepadState);
begin
  ZeroMemory(@State, SizeOf(State));
  State.BatteryLevel := -1;
end;

procedure SetGamepadButton(var State: TAbiGamepadState; Button: LongWord; Held: Boolean);
begin
  if Button >= GamepadMaximumButtons then
    Exit;
  if Held then
    State.Buttons := State.Buttons or (QWord(1) shl Button)
  else
    State.Buttons := State.Buttons and not (QWord(1) shl Button);
end;

function GamepadButtonHeld(const State: TAbiGamepadState; Button: LongWord): Boolean;
begin
  Result := (Button < GamepadMaximumButtons) and ((State.Buttons and (QWord(1) shl Button)) <> 0);
end;

function StickFromUnsigned8(Value: Byte): LongInt;
begin
  { 0 -> -32768, 128 -> 0, 255 -> 32512 (+ the low byte: 32767). }
  Result := (LongInt(Value) - 128) * 256;
  if Value = 255 then
    Result := GamepadAxisMaximum;
end;

function TriggerFromRange(Value, Maximum: LongInt): LongInt;
begin
  if (Maximum <= 0) or (Value <= 0) then
    Exit(0);
  if Value >= Maximum then
    Exit(GamepadAxisMaximum);
  Result := LongInt(Int64(Value) * GamepadAxisMaximum div Maximum);
end;

function InvertedStick(Value: SmallInt): LongInt;
begin
  Result := -LongInt(Value);
  if Result > GamepadAxisMaximum then
    Result := GamepadAxisMaximum;
end;

function HatBitsFromDirection(Direction: LongWord): LongWord;
const
  Bits: array[0..7] of LongWord = (
    GamepadHatUp,
    GamepadHatUp or GamepadHatRight,
    GamepadHatRight,
    GamepadHatRight or GamepadHatDown,
    GamepadHatDown,
    GamepadHatDown or GamepadHatLeft,
    GamepadHatLeft,
    GamepadHatLeft or GamepadHatUp);
begin
  if Direction > 7 then
    Exit(0);
  Result := Bits[Direction];
end;

procedure SetDpadFromDirection(var State: TAbiGamepadState; Direction: LongWord);
var
  Bits: LongWord;
begin
  Bits := HatBitsFromDirection(Direction);
  SetGamepadButton(State, GamepadButtonDpadUp, (Bits and GamepadHatUp) <> 0);
  SetGamepadButton(State, GamepadButtonDpadRight, (Bits and GamepadHatRight) <> 0);
  SetGamepadButton(State, GamepadButtonDpadDown, (Bits and GamepadHatDown) <> 0);
  SetGamepadButton(State, GamepadButtonDpadLeft, (Bits and GamepadHatLeft) <> 0);
end;

function ReadWord(Data: PByte): Word;
begin
  Result := Word(Data[0]) or (Word(Data[1]) shl 8);
end;

function ReadSmallInt(Data: PByte): SmallInt;
begin
  Result := SmallInt(ReadWord(Data));
end;

end.
