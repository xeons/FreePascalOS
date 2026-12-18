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
  gamepadtest - checks game controllers end to end in the kernel
  (Io.Gamepads, Drivers.GamepadHosts, the protocols), as root

  QEMU has no game controller, so each kind is made virtual through
  /dev/gamepadinjector and driven with reports as the real one sends
  them; /dev/gamepads is read as a game would:

  - a generic HID game pad: connected event, description (raw layout,
    counts), button, hat and axis events, the state;
  - an Xbox 360 pad: standard layout, its lights for its slot sent on
    connecting, buttons and sticks, rumble reaching it as the pad's
    message, the player's lights;
  - an Xbox 360 wireless receiver's pad link: no slot until a pad
    reports itself, then connected; gone again with its presence;
  - an Xbox One pad: the power-on handshake, input, the Guide button and
    its acknowledgement, trigger rumble;
  - a DualShock 3 (its enable requests), a DualShock 4 (light bar
    colour, touch and motion events) and a DualSense (the start report);
  - two readers see the same events; closing the injector disconnects
    what it made.

  Each check prints a line; the exit status is 1 if any failed.
}
program GamepadTest;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Streams,
  Sys.Time,
  Sys.Gamepads;

const
  GenericDescriptor: array[0..74] of Byte = (
    $05, $01, $09, $05, $A1, $01,
    $15, $00, $26, $FF, $00, $75, $08, $95, $04,
    $09, $32, $09, $35, $09, $30, $09, $31, $81, $02,
    $15, $00, $25, $07, $35, $00, $46, $3B, $01, $65, $14,
    $75, $04, $95, $01, $09, $39, $81, $42,
    $65, $00, $75, $04, $95, $01, $81, $01,
    $05, $09, $19, $01, $29, $0C, $15, $00, $25, $01,
    $75, $01, $95, $0C, $81, $02,
    $75, $04, $95, $01, $81, $01,
    $C0);
  OutputWait = 2000;

var
  Failures: Integer = 0;
  Checks: Integer = 0;
  Gamepads: TGamepads;
  Injector: TGamepadInjector;

procedure Say(const Text: string);
begin
  WriteString(StandardOutput, 'gamepadtest: ' + Text + #10);
  FlushStream(StandardOutput);
end;

procedure Check(const Name: string; Passed: Boolean);
begin
  Inc(Checks);
  if Passed then
    Say('pass: ' + Name)
  else
  begin
    Say('FAIL: ' + Name);
    Inc(Failures);
  end;
end;

function HexText(const Data: RawByteString): string;
var
  Index: Integer;
begin
  Result := '';
  for Index := 1 to Length(Data) do
    Result := Result + IntToHex(Ord(Data[Index]), 2);
end;

{ The next event of Reader, waiting up to a second for one. }
function NextEvent(Reader: TGamepads; out Event: TAbiGamepadEvent): Boolean;
var
  Deadline: QWord;
begin
  Deadline := UptimeMilliseconds + 1000;
  repeat
    if Reader.ReadEvent(Event) then
      Exit(True);
    Sleep(5);
  until UptimeMilliseconds > Deadline;
  Result := False;
end;

{ Reads events until one of Kind and Code for Slot (other events are
  passed over); its value, or Low(LongInt) if none came. }
function AwaitEvent(Reader: TGamepads; Slot: LongInt; Kind, Code: Word): LongInt;
var
  Event: TAbiGamepadEvent;
begin
  while NextEvent(Reader, Event) do
    if (Event.Slot = Slot) and (Event.Kind = Kind) and (Event.Code = Code) then
      Exit(Event.Value);
  Result := Low(LongInt);
end;

procedure DrainEvents(Reader: TGamepads);
var
  Event: TAbiGamepadEvent;
begin
  Sleep(20);
  while Reader.ReadEvent(Event) do
    ;
end;

{ The next message the driver sent virtual pad Handle, waiting for the
  sending thread; '' if none came. }
function AwaitOutput(Handle: LongInt; out Transport, ReportId: Word): RawByteString;
var
  Deadline: QWord;
begin
  Deadline := UptimeMilliseconds + OutputWait;
  repeat
    Result := Injector.ReadOutput(Handle, Transport, ReportId);
    if Result <> '' then
      Exit;
    Sleep(5);
  until UptimeMilliseconds > Deadline;
end;

function AwaitOutputHex(Handle: LongInt): string;
var
  Transport: Word;
  ReportId: Word;
begin
  Result := HexText(AwaitOutput(Handle, Transport, ReportId));
end;

function Connect(Protocol, Vendor, Product: Word; const Descriptor: array of Byte; out Handle: LongInt): LongInt;
begin
  if Injector.Connect(Protocol, Vendor, Product, $0100, '', Descriptor, Handle, Result) <> ErrorNone then
    Result := -2;
end;

procedure TestGeneric;
var
  Handle: LongInt;
  Slot: LongInt;
  Description: TAbiGamepadDescription;
  State: TAbiGamepadState;
begin
  Slot := Connect(GamepadProtocolHid, $0079, $0011, GenericDescriptor, Handle);
  Check('a generic pad takes a slot', Slot >= 0);
  if Slot < 0 then
    Exit;
  Check('its connection is an event', AwaitEvent(Gamepads, Slot, GamepadEventConnected, 0) = 0);
  Gamepads.Describe(Slot, Description);
  Check('described as raw, 12 buttons, 4 axes, a hat', (Description.Layout = GamepadLayoutRaw) and
    (Description.ButtonCount = 12) and (Description.AxisCount = 4) and (Description.HatCount = 1) and
    (Description.Vendor = $0079) and (Description.Bus = GamepadBusUsb));
  Injector.Report(Handle, [$80, $80, $FF, $80, $02, $04, $00]);
  Check('button 3 pressed', AwaitEvent(Gamepads, Slot, GamepadEventButton, 2) = 1);
  Gamepads.GetState(Slot, State);
  Check('the state: X right, hat right, button 3', (State.Axes[0] = 32767) and (State.Hats[0] = GamepadHatRight)
    and (State.Buttons = 4));
  Injector.Report(Handle, [$80, $80, $80, $80, $08, $00, $00]);
  Check('button 3 released', AwaitEvent(Gamepads, Slot, GamepadEventButton, 2) = 0);
  Injector.Disconnect(Handle);
  Check('its disconnection is an event', AwaitEvent(Gamepads, Slot, GamepadEventDisconnected, 0) = 0);
end;

procedure TestXbox360;
var
  Handle: LongInt;
  Slot: LongInt;
  Second: TGamepads;
  Description: TAbiGamepadDescription;
begin
  Second := TGamepads.Create;
  Second.Open;
  Slot := Connect(GamepadProtocolXbox360, $1BAD, $F016, [], Handle);
  Check('an Xbox 360 pad (any vendor) takes a slot', Slot >= 0);
  if Slot < 0 then
    Exit;
  Check('its player lights are sent', AwaitOutputHex(Handle) = Format('0103%.2x', [6 + Slot]));
  Gamepads.Describe(Slot, Description);
  Check('standard layout with rumble and player lights', (Description.Layout = GamepadLayoutStandard) and
    ((Description.Features and GamepadFeatureRumble) <> 0) and (Description.Player = Slot) and
    (StrPas(@Description.Name[0]) = 'Xbox 360 Controller'));
  DrainEvents(Gamepads);
  DrainEvents(Second);
  Injector.Report(Handle, [$00, $14, $10, $10, $00, $FF, $00, $80, $00, $00, $00, $00, $00, $00,
    0, 0, 0, 0, 0, 0]);
  Check('A pressed', AwaitEvent(Gamepads, Slot, GamepadEventButton, GamepadButtonSouth) = 1);
  Check('a second reader sees it too', AwaitEvent(Second, Slot, GamepadEventButton, GamepadButtonSouth) = 1);
  Check('the right trigger''s latest value', AwaitEvent(Gamepads, Slot, GamepadEventAxis,
    GamepadAxisRightTrigger) = 32767);
  Gamepads.SetRumble(Slot, $FFFF, $4000);
  Check('rumble reaches the pad', AwaitOutputHex(Handle) = '000800FF40000000');
  Gamepads.SetPlayer(Slot, 3);
  Check('player 4''s lights', AwaitOutputHex(Handle) = '010309');
  { Motors left running stop when the open that started them closes }
  Second.SetRumble(Slot, $8000, 0);
  Check('a second reader''s rumble', AwaitOutputHex(Handle) = '0008008000000000');
  Second.Free;
  Second := nil;
  Check('closing it stops the motors', AwaitOutputHex(Handle) = '0008000000000000');
  Injector.Disconnect(Handle);
  Second.Free;
end;

procedure TestXbox360Wireless;
var
  Handle: LongInt;
  Slot: LongInt;
  Event: TAbiGamepadEvent;
begin
  Slot := Connect(GamepadProtocolXbox360Wireless, $045E, $0719, [], Handle);
  Check('a receiver link has no slot without a pad', Slot = -1);
  Check('the receiver is asked which pads are there', AwaitOutputHex(Handle) = '08000FC00000000000000000');
  DrainEvents(Gamepads);
  Injector.Report(Handle, [$08, $80]);
  Check('a pad arriving connects', NextEvent(Gamepads, Event) and (Event.Kind = GamepadEventConnected));
  Slot := Event.Slot;
  Check('its lights are sent', Copy(AwaitOutputHex(Handle), 1, 8) = Format('000008%.2x', [$46 + Slot]));
  Injector.Report(Handle, [$00, $01, $00, $F0, $00, $13, $00, $80, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]);
  Check('its Y button', AwaitEvent(Gamepads, Slot, GamepadEventButton, GamepadButtonNorth) = 1);
  Injector.Report(Handle, [$08, $00]);
  Check('the pad leaving disconnects', AwaitEvent(Gamepads, Slot, GamepadEventDisconnected, 0) = 0);
  Injector.Disconnect(Handle);
end;

procedure TestXboxOne;
var
  Handle: LongInt;
  Slot: LongInt;
  Report: array[0..17] of Byte;
begin
  Slot := Connect(GamepadProtocolXboxOne, $0E6F, $02A4, [], Handle);
  Check('an Xbox One pad takes a slot', Slot >= 0);
  if Slot < 0 then
    Exit;
  Check('it is powered on', AwaitOutputHex(Handle) = '0520010100');
  Check('PDP''s pads are told authentication is done', AwaitOutputHex(Handle) = '062002020100');
  Check('its Guide button is lit', AwaitOutputHex(Handle) = '0A200303000114');
  DrainEvents(Gamepads);
  FillChar(Report, SizeOf(Report), 0);
  Report[0] := $20;
  Report[2] := $01;
  Report[3] := $0E;
  Report[4] := $20;     { B }
  Report[5] := $80;     { right stick click }
  Injector.Report(Handle, Report);
  Check('B pressed', AwaitEvent(Gamepads, Slot, GamepadEventButton, GamepadButtonEast) = 1);
  Injector.Report(Handle, [$07, $30, $02, $02, $01, $5B]);
  Check('the Guide button', AwaitEvent(Gamepads, Slot, GamepadEventButton, GamepadButtonGuide) = 1);
  Check('acknowledged', AwaitOutputHex(Handle) = '01200209000720020000000000');
  Gamepads.SetRumble(Slot, 0, 0, $FFFF, 0);
  Check('trigger rumble', AwaitOutputHex(Handle) = '09000409000F64000000FF00FF');
  Injector.Disconnect(Handle);
end;

procedure TestPlayStation;
var
  Handle: LongInt;
  Slot: LongInt;
  Transport: Word;
  ReportId: Word;
  Data: RawByteString;
  Report: array[0..63] of Byte;
  State: TAbiGamepadState;
begin
  Slot := Connect(GamepadProtocolDualShock3, $054C, $0268, [], Handle);
  Check('a DualShock 3 takes a slot', Slot >= 0);
  Data := AwaitOutput(Handle, Transport, ReportId);
  Check('it is asked for feature report F2h', (Transport = GamepadOutputGetFeature) and (ReportId = $F2));
  Data := AwaitOutput(Handle, Transport, ReportId);
  Data := AwaitOutput(Handle, Transport, ReportId);
  Check('and sent F4h 42h 0Ch', (Transport = GamepadOutputSetFeature) and (HexText(Data) = 'F4420C0000'));
  Injector.Disconnect(Handle);

  Slot := Connect(GamepadProtocolDualShock4, $054C, $05C4, [], Handle);
  Check('a DualShock 4 takes a slot', Slot >= 0);
  Data := AwaitOutput(Handle, Transport, ReportId);
  Check('its light bar shows its player', (Transport = GamepadOutputReport) and (ReportId = 5) and
    (Length(Data) = 32));
  Gamepads.SetColor(Slot, 1, 2, 3);
  Data := AwaitOutput(Handle, Transport, ReportId);
  Check('a colour of its own', Copy(HexText(Data), 13, 6) = '010203');
  DrainEvents(Gamepads);
  FillChar(Report, SizeOf(Report), 0);
  Report[0] := $01;
  Report[1] := $80; Report[2] := $80; Report[3] := $80; Report[4] := $80;
  Report[5] := $08;
  Report[15] := $10;     { gyroscope Y 16: one degree a second }
  Report[35] := $00; Report[36] := $00; Report[37] := $00; Report[38] := $00;   { a finger at 0,0 }
  Report[39] := $80;
  Injector.Report(Handle, Report);
  Check('a touch event', AwaitEvent(Gamepads, Slot, GamepadEventTouch, 0) = 1);
  Gamepads.GetState(Slot, State);
  Check('the gyroscope in the state', State.Gyroscope[1] = 1000);
  Injector.Disconnect(Handle);

  Slot := Connect(GamepadProtocolDualSense, $054C, $0CE6, [], Handle);
  Check('a DualSense takes a slot', Slot >= 0);
  Data := AwaitOutput(Handle, Transport, ReportId);
  Check('its start report', (ReportId = 2) and (Length(Data) = 48) and (Ord(Data[43]) = 2));
  Injector.Disconnect(Handle);
end;

procedure TestInjectorClose;
var
  Handle: LongInt;
  Slot: LongInt;
begin
  Slot := Connect(GamepadProtocolXbox360, $045E, $028E, [], Handle);
  DrainEvents(Gamepads);
  Injector.Free;
  Injector := nil;
  Check('closing the injector disconnects its pads', AwaitEvent(Gamepads, Slot, GamepadEventDisconnected, 0) = 0);
end;

begin
  Gamepads := TGamepads.Create;
  Injector := TGamepadInjector.Create;
  if (Gamepads.Open <> ErrorNone) or (Injector.Open <> ErrorNone) then
  begin
    Say('FAIL: /dev/gamepads or /dev/gamepadinjector could not be opened');
    Halt(1);
  end;
  TestGeneric;
  TestXbox360;
  TestXbox360Wireless;
  TestXboxOne;
  TestPlayStation;
  TestInjectorClose;
  Gamepads.Free;
  if Failures > 0 then
  begin
    Say(Format('%d of %d checks failed', [Failures, Checks]));
    Halt(1);
  end;
  Say(Format('%d checks passed', [Checks]));
end.
