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
  Xbox One and Xbox Series pads over USB: the Game Input Protocol
  (GIP), on a vendor-specific interface (class FFh, subclass 47h,
  protocol D0h) with an interrupt IN and an interrupt OUT endpoint.
  Third-party pads made for the consoles (PDP, PowerA, Hori, 8BitDo in
  its Xbox mode, ...) speak it too.

  Every message starts with a header: the command, its options (20h a
  system message, 10h the sender wants an acknowledgement), a sequence
  number (each side counts its own messages, skipping 0) and the
  payload's length (one byte, or two as a base-128 number when the
  first has bit 7 set). Commands:

    01h  acknowledgement       02h  announce (the pad is there)
    03h  status                05h  power (host: 00h on)
    07h  virtual key (the Xbox/Guide button: payload 0 bit 0)
    09h  rumble                0Ah  the Guide button's light
    20h  input

  A pad sends nothing until the host turns it on (05h 20h SEQ 01h 00h);
  then it reports its input every time something changes. The input
  payload: 0 Menu (Start), View (Back), A, B, X, Y in bits 2-7; 1 D-pad
  up, down, left, right, LB, RB, left and right stick clicks; 2 left
  trigger and 4 right trigger, 0-1023; 6 left X, 8 left Y, 10 right X,
  12 right Y, signed 16-bit, up positive. The Xbox Series pad's Share
  button is bit 0 of byte 14 of the payload (18 in payloads of 44 bytes
  or more). A message asking for an acknowledgement gets one:
  01h 20h SEQ 09h 00h COMMAND 20h LENGTH 00h 00h 00h 00h 00h.

  Rumble: 09h 00h SEQ 09h 00h 0Fh (all four motors) LT RT LEFT RIGHT,
  strengths 0-100, then FFh (on for), 00h (off for) and FFh (repeats).
  The trigger motors are what the Xbox One controller calls impulse
  triggers.

  The layout follows the protocol as Microsoft's GIP documentation and
  SDL describe it; written for this system.

  Plain Pascal with no kernel dependencies (tools/GamepadReportTest).
}
unit Drivers.XboxOneReports;

{$mode objfpc}
{$pointermath on}

interface

uses
  Abi.SystemCalls,
  Drivers.GamepadMessages;

const
  GipCommandAcknowledge = $01;
  GipCommandAnnounce = $02;
  GipCommandStatus = $03;
  GipCommandPower = $05;
  GipCommandAuthenticate = $06;
  GipCommandVirtualKey = $07;
  GipCommandRumble = $09;
  GipCommandLight = $0A;
  GipCommandInput = $20;

  GipOptionAcknowledge = $10;
  GipOptionSystem = $20;

type
  TXboxOneLink = record
    { The host's sequence number, of the last message sent. }
    Sequence: Byte;
    { Pads with a Share button (the Xbox Series pad). }
    HasShareButton: Boolean;
    { PDP's pads want to be told authentication is done. }
    NeedsAuthenticationDone: Boolean;
    { The power-on was sent again after an announce, once. }
    Started: Boolean;
    InputSeen: Boolean;
  end;

  TXboxOneMessage = (
    XboxOneNothing,
    XboxOneInput,
    XboxOneGuide,
    XboxOneAnnounce);

procedure InitializeXboxOneLink(out Link: TXboxOneLink; Vendor, Product: Word);
{ The messages that turn the pad on and light its Guide button. }
procedure QueueXboxOneStart(var Link: TXboxOneLink; var Queue: TGamepadMessageQueue);
{ Reads one message from the pad: its input into State; an
  acknowledgement it asks for, or a start after an announce, queued. }
function ReadXboxOneMessage(var Link: TXboxOneLink; Data: PByte; Length: LongWord; var State: TAbiGamepadState;
  var Queue: TGamepadMessageQueue): TXboxOneMessage;
procedure QueueXboxOneRumble(var Link: TXboxOneLink; var Queue: TGamepadMessageQueue;
  const Rumble: TAbiGamepadRumble);
{ The header's payload length and where the payload starts; False if
  the message is cut short. }
function ReadGipHeader(Data: PByte; Length: LongWord; out PayloadStart, PayloadLength: LongWord): Boolean;

implementation

const
  VendorMicrosoft = $045E;
  VendorPdp = $0E6F;
  ProductXboxSeries = $0B12;

procedure InitializeXboxOneLink(out Link: TXboxOneLink; Vendor, Product: Word);
begin
  Link.Sequence := 0;
  Link.HasShareButton := (Vendor = VendorMicrosoft) and (Product = ProductXboxSeries);
  Link.NeedsAuthenticationDone := Vendor = VendorPdp;
  Link.Started := False;
  Link.InputSeen := False;
end;

function NextSequence(var Link: TXboxOneLink): Byte;
begin
  Inc(Link.Sequence);
  if Link.Sequence = 0 then
    Link.Sequence := 1;
  Result := Link.Sequence;
end;

procedure QueueMessage(var Link: TXboxOneLink; var Queue: TGamepadMessageQueue; Purpose: TGamepadMessagePurpose;
  Command, Options: Byte; const Payload: array of Byte);
var
  Bytes: array[0..MaximumGamepadMessageBytes - 1] of Byte;
  Index: LongWord;
begin
  Bytes[0] := Command;
  Bytes[1] := Options;
  Bytes[2] := NextSequence(Link);
  Bytes[3] := Byte(Length(Payload));
  Index := 0;
  while (Index < LongWord(Length(Payload))) and (Index + 4 < MaximumGamepadMessageBytes) do
  begin
    Bytes[Index + 4] := Payload[Index];
    Inc(Index);
  end;
  QueueGamepadMessage(Queue, GamepadSendInterrupt, Purpose, 0, @Bytes[0], Index + 4);
end;

procedure QueueXboxOneStart(var Link: TXboxOneLink; var Queue: TGamepadMessageQueue);
begin
  QueueMessage(Link, Queue, GamepadPurposeSetup, GipCommandPower, GipOptionSystem, [$00]);
  if Link.NeedsAuthenticationDone then
    QueueMessage(Link, Queue, GamepadPurposeSetup, GipCommandAuthenticate, GipOptionSystem, [$01, $00]);
  QueueMessage(Link, Queue, GamepadPurposeSetup, GipCommandLight, GipOptionSystem, [$00, $01, $14]);
end;

function ReadGipHeader(Data: PByte; Length: LongWord; out PayloadStart, PayloadLength: LongWord): Boolean;
begin
  PayloadStart := 0;
  PayloadLength := 0;
  if Length < 4 then
    Exit(False);
  if (Data[3] and $80) = 0 then
  begin
    PayloadStart := 4;
    PayloadLength := Data[3];
  end
  else
  begin
    if Length < 5 then
      Exit(False);
    PayloadStart := 5;
    PayloadLength := LongWord(Data[3] and $7F) or (LongWord(Data[4]) shl 7);
  end;
  Result := PayloadStart + PayloadLength <= Length;
end;

procedure QueueAcknowledgement(var Queue: TGamepadMessageQueue; Data: PByte; PayloadLength: LongWord);
var
  Bytes: array[0..12] of Byte;
begin
  Bytes[0] := GipCommandAcknowledge;
  Bytes[1] := GipOptionSystem;
  { An acknowledgement carries the sequence number of what it answers. }
  Bytes[2] := Data[2];
  Bytes[3] := 9;
  Bytes[4] := $00;
  Bytes[5] := Data[0];
  Bytes[6] := Data[1] and GipOptionSystem;
  Bytes[7] := Byte(PayloadLength);
  Bytes[8] := Byte(PayloadLength shr 8);
  Bytes[9] := 0;
  Bytes[10] := 0;
  Bytes[11] := 0;
  Bytes[12] := 0;
  QueueGamepadMessage(Queue, GamepadSendInterrupt, GamepadPurposeAcknowledge, 0, @Bytes[0], SizeOf(Bytes));
end;

procedure SetBit(var State: TAbiGamepadState; Value: Byte; Bit: Byte; Button: LongWord);
begin
  SetGamepadButton(State, Button, (Value and (1 shl Bit)) <> 0);
end;

procedure ReadInput(const Link: TXboxOneLink; Payload: PByte; Length: LongWord; var State: TAbiGamepadState);
var
  ShareOffset: LongWord;
begin
  SetBit(State, Payload[0], 2, GamepadButtonStart);
  SetBit(State, Payload[0], 3, GamepadButtonBack);
  SetBit(State, Payload[0], 4, GamepadButtonSouth);
  SetBit(State, Payload[0], 5, GamepadButtonEast);
  SetBit(State, Payload[0], 6, GamepadButtonWest);
  SetBit(State, Payload[0], 7, GamepadButtonNorth);
  SetBit(State, Payload[1], 0, GamepadButtonDpadUp);
  SetBit(State, Payload[1], 1, GamepadButtonDpadDown);
  SetBit(State, Payload[1], 2, GamepadButtonDpadLeft);
  SetBit(State, Payload[1], 3, GamepadButtonDpadRight);
  SetBit(State, Payload[1], 4, GamepadButtonLeftShoulder);
  SetBit(State, Payload[1], 5, GamepadButtonRightShoulder);
  SetBit(State, Payload[1], 6, GamepadButtonLeftStick);
  SetBit(State, Payload[1], 7, GamepadButtonRightStick);
  State.Axes[GamepadAxisLeftTrigger] := TriggerFromRange(ReadWord(@Payload[2]) and $3FF, 1023);
  State.Axes[GamepadAxisRightTrigger] := TriggerFromRange(ReadWord(@Payload[4]) and $3FF, 1023);
  State.Axes[GamepadAxisLeftX] := ReadSmallInt(@Payload[6]);
  State.Axes[GamepadAxisLeftY] := InvertedStick(ReadSmallInt(@Payload[8]));
  State.Axes[GamepadAxisRightX] := ReadSmallInt(@Payload[10]);
  State.Axes[GamepadAxisRightY] := InvertedStick(ReadSmallInt(@Payload[12]));
  if Link.HasShareButton then
  begin
    ShareOffset := 14;
    if Length >= 44 then
      ShareOffset := 18;
    if Length > ShareOffset then
      SetBit(State, Payload[ShareOffset], 0, GamepadButtonMisc);
  end;
end;

function ReadXboxOneMessage(var Link: TXboxOneLink; Data: PByte; Length: LongWord; var State: TAbiGamepadState;
  var Queue: TGamepadMessageQueue): TXboxOneMessage;
var
  PayloadStart: LongWord;
  PayloadLength: LongWord;
begin
  Result := XboxOneNothing;
  if not ReadGipHeader(Data, Length, PayloadStart, PayloadLength) then
    Exit;
  if (Data[1] and GipOptionAcknowledge) <> 0 then
    QueueAcknowledgement(Queue, Data, PayloadLength);
  case Data[0] of
    GipCommandInput:
      if PayloadLength >= 14 then
      begin
        ReadInput(Link, @Data[PayloadStart], PayloadLength, State);
        Link.InputSeen := True;
        Result := XboxOneInput;
      end;
    GipCommandVirtualKey:
      if PayloadLength >= 1 then
      begin
        SetGamepadButton(State, GamepadButtonGuide, (Data[PayloadStart] and 1) <> 0);
        Result := XboxOneGuide;
      end;
    GipCommandAnnounce:
      begin
        { A pad that announces itself after the first start (it was
          reset, or late) is started again, once. }
        if not Link.InputSeen and not Link.Started then
        begin
          Link.Started := True;
          QueueXboxOneStart(Link, Queue);
        end;
        Result := XboxOneAnnounce;
      end;
  end;
end;

function Percent(Value: Word): Byte;
begin
  Result := Byte(LongWord(Value) * 100 div 65535);
end;

procedure QueueXboxOneRumble(var Link: TXboxOneLink; var Queue: TGamepadMessageQueue;
  const Rumble: TAbiGamepadRumble);
begin
  QueueMessage(Link, Queue, GamepadPurposeRumble, GipCommandRumble, $00,
    [$00, $0F, Percent(Rumble.LeftTrigger), Percent(Rumble.RightTrigger), Percent(Rumble.LowFrequency),
     Percent(Rumble.HighFrequency), $FF, $00, $FF]);
end;

end.
