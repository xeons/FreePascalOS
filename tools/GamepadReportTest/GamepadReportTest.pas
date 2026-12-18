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
  Host test of the game controller protocols (make gamepad-report-test:
  kernel/drivers/gamepads): report descriptors and report sequences of
  each kind of controller fed through Drivers.GamepadProtocols as a
  transport would, the state checked against what the controller was
  doing, and the messages the protocol queued checked byte for byte.

  The descriptors and reports are written for the test from the
  protocols' documented layouts (GamepadReportSamples): a generic USB
  game pad and a joystick with a throttle (HID usage tables), an Xbox
  360 pad and a wireless receiver's pad link, an Xbox One and an Xbox
  Series pad (the Game Input Protocol), a DualShock 3, a DualShock 4
  and a DualSense. Reports are read from guarded buffers, so a read
  past a report's end crashes the test.

  Prints every failed check and exits with 1 if there was one.
}
program GamepadReportTest;

{$mode objfpc}

uses
  SysUtils,
  Abi.SystemCalls,
  Drivers.GamepadMessages,
  Drivers.HidGamepadReports,
  Drivers.GamepadProtocols,
  UsbTestChecks,
  GamepadReportSamples;

procedure Expect(Condition: Boolean; const What: string);
begin
  Check(Condition, 'gamepads: ' + What);
end;

procedure ExpectNumber(Actual, Expected: Int64; const What: string);
begin
  CheckNumber(Actual, Expected, 'gamepads: ' + What);
end;

function Feed(var Device: TGamepadDevice; const Report: array of Byte): TGamepadReportOutcomes;
begin
  Result := TakeGamepadReport(Device, GuardedCopy(@Report[0], Length(Report)), Length(Report));
end;

function Held(const Device: TGamepadDevice; Button: LongWord): Boolean;
begin
  Result := GamepadButtonHeld(Device.State, Button);
end;

{ The next queued message must be Expected, sent by Transport. }
procedure ExpectMessageStart(var Device: TGamepadDevice; Transport: TGamepadMessageTransport;
  const Expected: array of Byte; WholeLength: Integer; const What: string);
var
  Message: TGamepadMessage;
  Index: Integer;
begin
  if not TakeGamepadMessage(Device.Queue, Message) then
  begin
    Expect(False, What + ': no message queued');
    Exit;
  end;
  Expect(Message.Transport = Transport, What + ': its transport');
  ExpectNumber(Message.Length, WholeLength, What + ': its length');
  for Index := 0 to High(Expected) do
    if (Index < Message.Length) and (Message.Data[Index] <> Expected[Index]) then
    begin
      ExpectNumber(Message.Data[Index], Expected[Index], What + ': byte ' + IntToStr(Index));
      Exit;
    end;
end;

procedure ExpectMessage(var Device: TGamepadDevice; Transport: TGamepadMessageTransport;
  const Expected: array of Byte; const What: string);
begin
  ExpectMessageStart(Device, Transport, Expected, Length(Expected), What);
end;

procedure ExpectNoMessage(var Device: TGamepadDevice; const What: string);
begin
  ExpectNumber(Device.Queue.Count, 0, What + ': messages left');
end;

procedure TestGenericGamepad;
var
  Device: TGamepadDevice;
  Description: TAbiGamepadDescription;
begin
  Expect(GamepadProtocolForInterface($03, $00, $00, $0079, $0011) = GamepadProtocolHid, 'a HID pad is generic');
  Expect(StartGamepadDevice(Device, GamepadProtocolHid, GamepadBusUsb, $0079, $0011, $0107, nil,
    @GenericGamepadDescriptor[0], Length(GenericGamepadDescriptor)), 'the generic pad is a controller');
  DescribeGamepadDevice(Device, Description);
  ExpectNumber(Description.Layout, GamepadLayoutRaw, 'generic layout');
  ExpectNumber(Description.ButtonCount, 12, 'generic buttons');
  ExpectNumber(Description.AxisCount, 4, 'generic axes');
  ExpectNumber(Description.HatCount, 1, 'generic hats');
  { The descriptor lists Z, Rz, X, Y: Linux's order is X, Y, Z, Rz. }
  Expect(Feed(Device, [$00, $FF, $FF, $80, $01, $00, $00]) = [GamepadStateChanged], 'generic report changes');
  ExpectNumber(Device.State.Axes[0], 32767, 'generic X (descriptor''s third)');
  ExpectNumber(Device.State.Axes[1], 128 * 65535 div 255 - 32768, 'generic Y');
  ExpectNumber(Device.State.Axes[2], -32768, 'generic Z');
  ExpectNumber(Device.State.Axes[3], 255 * 65535 div 255 - 32768, 'generic Rz');
  ExpectNumber(Device.State.Hats[0], GamepadHatUp or GamepadHatRight, 'generic hat 1 (up right)');
  Feed(Device, [$FF, $00, $00, $00, $08, $05, $08]);
  ExpectNumber(Device.State.Hats[0], 0, 'generic hat centred (null)');
  Expect(GamepadButtonHeld(Device.State, 0) and GamepadButtonHeld(Device.State, 2), 'generic buttons 1 and 3');
  Expect(not GamepadButtonHeld(Device.State, 1), 'generic button 2 up');
  Expect(GamepadButtonHeld(Device.State, 11), 'generic button 12');
  Expect(Feed(Device, [$FF, $00, $00, $00, $08, $05, $08]) = [], 'the same report changes nothing');
end;

procedure TestJoystickWithIds;
var
  Device: TGamepadDevice;
  Description: TAbiGamepadDescription;
begin
  Expect(StartGamepadDevice(Device, GamepadProtocolHid, GamepadBusUsb, $046D, $C215, $0204, nil,
    @JoystickWithKeyboardDescriptor[0], Length(JoystickWithKeyboardDescriptor)), 'the joystick is a controller');
  DescribeGamepadDevice(Device, Description);
  ExpectNumber(Description.AxisCount, 3, 'joystick axes');
  ExpectNumber(Description.ButtonCount, 4, 'joystick buttons');
  ExpectNumber(Device.HidLayout.ReportId, 2, 'the joystick''s report id');
  { Report 1 (the keyboard) is not the joystick's. }
  Expect(Feed(Device, [$01, $04, $00, $00, $00]) = [], 'the keyboard report is not taken');
  { X 0x3FF (10 bits, max), Y 0, throttle (place 6) 0x80 of 0-255, buttons 1 and 4. }
  Feed(Device, [$02, $FF, $03, $00, $80, $09]);
  ExpectNumber(Device.State.Axes[0], 32767, 'joystick X');
  ExpectNumber(Device.State.Axes[1], -32768, 'joystick Y');
  ExpectNumber(Device.State.Axes[2], 128 * 65535 div 255 - 32768, 'joystick throttle after X and Y');
  Expect(GamepadButtonHeld(Device.State, 0) and GamepadButtonHeld(Device.State, 3), 'joystick buttons 1 and 4');
  Expect(not StartGamepadDevice(Device, GamepadProtocolHid, GamepadBusUsb, 1, 2, 3, nil,
    @KeyboardOnlyDescriptor[0], Length(KeyboardOnlyDescriptor)), 'a keyboard is no controller');
end;

procedure TestXbox360;
var
  Device: TGamepadDevice;
  Rumble: TAbiGamepadRumble;
  Lights: TAbiGamepadLights;
begin
  ExpectNumber(GamepadProtocolForInterface($FF, $5D, $01, $1234, $5678), GamepadProtocolXbox360,
    '360 found by class, any vendor');
  Expect(StartGamepadDevice(Device, GamepadProtocolXbox360, GamepadBusUsb, $045E, $028E, $0114, nil, nil, 0),
    '360 starts');
  ExpectNoMessage(Device, '360 start');
  { A and D-pad up, LT full, left stick right and down. }
  Feed(Device, [$00, $14, $01, $10, $FF, $00, $FF, $7F, $00, $80, $00, $00, $00, $00, 0, 0, 0, 0, 0, 0]);
  Expect(Held(Device, GamepadButtonSouth) and Held(Device, GamepadButtonDpadUp), '360 A and up');
  Expect(not Held(Device, GamepadButtonGuide), '360 guide up');
  ExpectNumber(Device.State.Axes[GamepadAxisLeftTrigger], 32767, '360 left trigger');
  ExpectNumber(Device.State.Axes[GamepadAxisRightTrigger], 0, '360 right trigger');
  ExpectNumber(Device.State.Axes[GamepadAxisLeftX], 32767, '360 left X');
  ExpectNumber(Device.State.Axes[GamepadAxisLeftY], 32767, '360 left Y (down positive)');
  Feed(Device, [$00, $14, $00, $04, $00, $80, $00, $00, $FF, $7F, $00, $00, $00, $00, 0, 0, 0, 0, 0, 0]);
  Expect(Held(Device, GamepadButtonGuide) and not Held(Device, GamepadButtonSouth), '360 guide');
  ExpectNumber(Device.State.Axes[GamepadAxisLeftY], -32767, '360 left Y up');
  Expect(Feed(Device, [$01, $03, $06]) = [], '360 lights status ignored');
  FillChar(Rumble, SizeOf(Rumble), 0);
  Rumble.LowFrequency := $FFFF;
  Rumble.HighFrequency := $8000;
  SetGamepadRumble(Device, Rumble);
  ExpectMessage(Device, GamepadSendInterrupt, [$00, $08, $00, $FF, $80, $00, $00, $00], '360 rumble');
  FillChar(Lights, SizeOf(Lights), 0);
  Lights.Flags := GamepadLightsPlayer;
  Lights.Player := 1;
  SetGamepadLights(Device, Lights);
  ExpectMessage(Device, GamepadSendInterrupt, [$01, $03, $07], '360 player 2 lights');
end;

procedure TestXbox360Wireless;
var
  Device: TGamepadDevice;
  Lights: TAbiGamepadLights;
  Rumble: TAbiGamepadRumble;
begin
  ExpectNumber(GamepadProtocolForInterface($FF, $5D, $81, $045E, $0719), GamepadProtocolXbox360Wireless,
    'receiver link found by class');
  StartGamepadDevice(Device, GamepadProtocolXbox360Wireless, GamepadBusUsb, $045E, $0719, $0100, nil, nil, 0);
  Expect(not Device.PadPresent, 'no pad on a new link');
  ExpectMessage(Device, GamepadSendInterrupt, [$08, $00, $0F, $C0, 0, 0, 0, 0, 0, 0, 0, 0], 'presence query');
  FillChar(Rumble, SizeOf(Rumble), 0);
  Rumble.LowFrequency := $FFFF;
  SetGamepadRumble(Device, Rumble);
  ExpectNoMessage(Device, 'no rumble without a pad');
  Expect(Feed(Device, [$00, $01, $00, $F0, $00, $13, $00, $20, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]) = [],
    'pad data before the pad is ignored');
  FillChar(Lights, SizeOf(Lights), 0);
  Lights.Flags := GamepadLightsPlayer;
  Lights.Player := 2;
  Expect(Feed(Device, [$08, $80]) = [GamepadPadArrived], 'a pad arrives');
  ExpectNoMessage(Device, 'no lights before a slot');
  SetGamepadLights(Device, Lights);
  ExpectMessage(Device, GamepadSendInterrupt, [$00, $00, $08, $48, 0, 0, 0, 0, 0, 0, 0, 0], 'lights for its slot');
  Expect(Feed(Device, [$00, $01, $00, $F0, $00, $13, $00, $20, $00, $FF, $00, $80, 0, 0, 0, 0, 0, 0]) =
    [GamepadStateChanged], 'pad data');
  Expect(Held(Device, GamepadButtonEast), 'wireless B');
  ExpectNumber(Device.State.Axes[GamepadAxisRightTrigger], 32767, 'wireless right trigger');
  ExpectNumber(Device.State.Axes[GamepadAxisLeftX], -32768, 'wireless left X');
  Feed(Device, [$00, $00, $00, $13, $80]);
  ExpectNumber(Device.State.BatteryLevel, 128 * 100 div 255, 'wireless battery');
  SetGamepadRumble(Device, Rumble);
  ExpectMessage(Device, GamepadSendInterrupt, [$00, $01, $0F, $C0, $00, $FF, $00, 0, 0, 0, 0, 0], 'wireless rumble');
  Expect(Feed(Device, [$08, $00]) = [GamepadPadLeft], 'the pad leaves');
  Expect(not Held(Device, GamepadButtonEast), 'nothing held once gone');
end;

procedure TestXboxOne;
var
  Device: TGamepadDevice;
  Rumble: TAbiGamepadRumble;
begin
  ExpectNumber(GamepadProtocolForInterface($FF, $47, $D0, $24C6, $543A), GamepadProtocolXboxOne,
    'GIP found by class, any vendor');
  StartGamepadDevice(Device, GamepadProtocolXboxOne, GamepadBusUsb, $045E, $0B12, $0509, nil, nil, 0);
  ExpectMessage(Device, GamepadSendInterrupt, [$05, $20, $01, $01, $00], 'GIP power on');
  ExpectMessage(Device, GamepadSendInterrupt, [$0A, $20, $02, $03, $00, $01, $14], 'GIP guide light');
  ExpectNoMessage(Device, 'GIP start');
  { The pad announces itself (wanting an acknowledgement). }
  Feed(Device, [$02, $30, $07, $03, $00, $00, $00]);
  ExpectMessage(Device, GamepadSendInterrupt, [$01, $20, $07, $09, $00, $02, $20, $03, $00, 0, 0, 0, 0],
    'GIP announce acknowledged');
  ExpectMessage(Device, GamepadSendInterrupt, [$05, $20, $03, $01, $00], 'GIP power on again after announce');
  ExpectMessage(Device, GamepadSendInterrupt, [$0A, $20, $04, $03, $00, $01, $14], 'GIP light again');
  { Input (Series firmware, 44-byte payload): Menu and A, D-pad left,
    LB; LT 1023, RT 512; LX 1000, LY 32767 (up), share in byte 18. }
  Feed(Device, SeriesInputReport);
  Expect(Held(Device, GamepadButtonStart) and Held(Device, GamepadButtonSouth), 'GIP menu and A');
  Expect(Held(Device, GamepadButtonDpadLeft) and Held(Device, GamepadButtonLeftShoulder), 'GIP left, LB');
  Expect(Held(Device, GamepadButtonMisc), 'GIP share (Series)');
  ExpectNumber(Device.State.Axes[GamepadAxisLeftTrigger], 32767, 'GIP left trigger');
  ExpectNumber(Device.State.Axes[GamepadAxisRightTrigger], 512 * 32767 div 1023, 'GIP right trigger');
  ExpectNumber(Device.State.Axes[GamepadAxisLeftX], 1000, 'GIP left X');
  ExpectNumber(Device.State.Axes[GamepadAxisLeftY], -32767, 'GIP left Y up');
  ExpectNoMessage(Device, 'GIP input asks nothing');
  { The Guide button, in a message asking for an acknowledgement. }
  Feed(Device, [$07, $30, $11, $02, $01, $5B]);
  Expect(Held(Device, GamepadButtonGuide), 'GIP guide');
  ExpectMessage(Device, GamepadSendInterrupt, [$01, $20, $11, $09, $00, $07, $20, $02, $00, 0, 0, 0, 0],
    'GIP guide acknowledged');
  Feed(Device, [$07, $20, $12, $02, $00, $5B]);
  Expect(not Held(Device, GamepadButtonGuide), 'GIP guide released');
  ExpectNoMessage(Device, 'no acknowledgement unasked');
  FillChar(Rumble, SizeOf(Rumble), 0);
  Rumble.LowFrequency := $FFFF;
  Rumble.HighFrequency := $8000;
  Rumble.RightTrigger := $FFFF;
  SetGamepadRumble(Device, Rumble);
  ExpectMessage(Device, GamepadSendInterrupt, [$09, $00, $05, $09, $00, $0F, $00, 100, 100, 50, $FF, $00, $FF],
    'GIP rumble with a trigger motor');
  { A header that says more than came. }
  Expect(Feed(Device, [$20, $00, $13, $0E, $00, $00]) = [], 'a short GIP message is ignored');
end;

procedure TestDualShock3;
var
  Device: TGamepadDevice;
  Rumble: TAbiGamepadRumble;
  Lights: TAbiGamepadLights;
  Message: TGamepadMessage;
begin
  ExpectNumber(GamepadProtocolForInterface($03, $00, $00, $054C, $0268), GamepadProtocolDualShock3,
    'DualShock 3 by its ids');
  StartGamepadDevice(Device, GamepadProtocolDualShock3, GamepadBusUsb, $054C, $0268, $0100, nil, nil, 0);
  TakeGamepadMessage(Device.Queue, Message);
  Expect((Message.Transport = GamepadGetFeatureReport) and (Message.ReportId = $F2) and (Message.Length = 17),
    'DS3 asks for feature F2h');
  TakeGamepadMessage(Device.Queue, Message);
  Expect((Message.Transport = GamepadGetFeatureReport) and (Message.ReportId = $F5), 'DS3 asks for feature F5h');
  ExpectMessage(Device, GamepadSendFeatureReport, [$F4, $42, $0C, $00, $00], 'DS3 enable');
  Feed(Device, DualShock3Report);
  Expect(Held(Device, GamepadButtonSouth) and Held(Device, GamepadButtonStart), 'DS3 cross and start');
  Expect(Held(Device, GamepadButtonGuide) and Held(Device, GamepadButtonDpadLeft), 'DS3 PS and left');
  Expect(not Held(Device, GamepadButtonEast), 'DS3 circle up');
  ExpectNumber(Device.State.Axes[GamepadAxisLeftX], -32768, 'DS3 left X');
  ExpectNumber(Device.State.Axes[GamepadAxisRightY], 32767, 'DS3 right Y down');
  ExpectNumber(Device.State.Axes[GamepadAxisRightTrigger], 32767, 'DS3 R2');
  ExpectNumber(Device.State.Accelerometer[2], (625 - 512) * 9807 div 113, 'DS3 accelerometer Z');
  FillChar(Rumble, SizeOf(Rumble), 0);
  Rumble.LowFrequency := $C000;
  Rumble.HighFrequency := 1;
  SetGamepadRumble(Device, Rumble);
  TakeGamepadMessage(Device.Queue, Message);
  Expect((Message.Transport = GamepadSendOutputReport) and (Message.ReportId = $01), 'DS3 output report 1');
  Expect((Message.Data[2] = 1) and (Message.Data[4] = $C0), 'DS3 motors');
  FillChar(Lights, SizeOf(Lights), 0);
  Lights.Flags := GamepadLightsPlayer;
  Lights.Player := 0;
  SetGamepadLights(Device, Lights);
  TakeGamepadMessage(Device.Queue, Message);
  ExpectNumber(Message.Data[9], $02, 'DS3 player 1 light');
end;

procedure TestDualShock4;
var
  Device: TGamepadDevice;
  Rumble: TAbiGamepadRumble;
  Lights: TAbiGamepadLights;
  Description: TAbiGamepadDescription;
begin
  ExpectNumber(GamepadProtocolForInterface($03, $00, $00, $054C, $09CC), GamepadProtocolDualShock4,
    'DualShock 4 v2 by its ids');
  StartGamepadDevice(Device, GamepadProtocolDualShock4, GamepadBusUsb, $054C, $09CC, $0100, nil, nil, 0);
  ExpectNoMessage(Device, 'DS4 start');
  Feed(Device, DualShock4Report);
  Expect(Held(Device, GamepadButtonNorth) and Held(Device, GamepadButtonWest), 'DS4 triangle and square');
  Expect(Held(Device, GamepadButtonDpadDown) and Held(Device, GamepadButtonDpadRight), 'DS4 hat down right');
  Expect(Held(Device, GamepadButtonBack) and Held(Device, GamepadButtonTouchpad), 'DS4 share, touch pad click');
  ExpectNumber(Device.State.Axes[GamepadAxisLeftTrigger], 128 * 32767 div 255, 'DS4 L2');
  ExpectNumber(Device.State.Gyroscope[1], -160 * 1000 div 16, 'DS4 gyroscope Y');
  ExpectNumber(Device.State.Accelerometer[1], 8192 * 9807 div 8192, 'DS4 accelerometer Y (a g)');
  ExpectNumber(Device.State.BatteryLevel, 60, 'DS4 battery');
  ExpectNumber(Device.State.BatteryState, GamepadBatteryCharging, 'DS4 charging');
  ExpectNumber(Device.State.Touches[0].Down, 1, 'DS4 finger 1 down');
  ExpectNumber(Device.State.Touches[0].X, 960 * 65535 div 1919, 'DS4 finger 1 X');
  ExpectNumber(Device.State.Touches[0].Y, 471 * 65535 div 941, 'DS4 finger 1 Y');
  ExpectNumber(Device.State.Touches[1].Down, 0, 'DS4 finger 2 up');
  DescribeGamepadDevice(Device, Description);
  ExpectNumber(Description.TouchCount, 2, 'DS4 touch points');
  FillChar(Lights, SizeOf(Lights), 0);
  Lights.Flags := GamepadLightsColor;
  Lights.Red := $11;
  Lights.Green := $22;
  Lights.Blue := $33;
  SetGamepadLights(Device, Lights);
  FillChar(Rumble, SizeOf(Rumble), 0);
  Rumble.LowFrequency := $4000;
  Rumble.HighFrequency := $8000;
  SetGamepadRumble(Device, Rumble);
  ExpectMessageStart(Device, GamepadSendOutputReport, [$05, $07, $04, $00, $00, $00, $11, $22, $33], 32,
    'DS4 light bar (no rumble yet)');
  ExpectMessageStart(Device, GamepadSendOutputReport, [$05, $07, $04, $00, $80, $40, $11, $22, $33], 32,
    'DS4 rumble');
end;

procedure TestDualSense;
var
  Device: TGamepadDevice;
  Rumble: TAbiGamepadRumble;
  Lights: TAbiGamepadLights;
  Message: TGamepadMessage;
begin
  ExpectNumber(GamepadProtocolForInterface($03, $00, $00, $054C, $0DF2), GamepadProtocolDualSense,
    'DualSense Edge by its ids');
  StartGamepadDevice(Device, GamepadProtocolDualSense, GamepadBusUsb, $054C, $0DF2, $0100, nil, nil, 0);
  Expect(StrPas(@Device.Name[0]) = 'DualSense Edge Wireless Controller', 'the Edge''s name');
  TakeGamepadMessage(Device.Queue, Message);
  Expect((Message.ReportId = $02) and (Message.Length = 48), 'DualSense start report');
  Expect((Message.Data[1] = $0C) and (Message.Data[11] = $05) and (Message.Data[22] = $05),
    'DualSense triggers neutral');
  Expect((Message.Data[39] = $02) and (Message.Data[42] = $02), 'DualSense light bar let go');
  Feed(Device, DualSenseReport);
  Expect(Held(Device, GamepadButtonEast) and Held(Device, GamepadButtonDpadUp), 'DualSense circle and up');
  Expect(Held(Device, GamepadButtonStart) and Held(Device, GamepadButtonMisc), 'DualSense options and mute');
  Expect(Held(Device, GamepadButtonRightPaddle1) and not Held(Device, GamepadButtonLeftPaddle1),
    'Edge right paddle');
  ExpectNumber(Device.State.Axes[GamepadAxisRightTrigger], 32767, 'DualSense R2');
  ExpectNumber(Device.State.Axes[GamepadAxisRightX], 32767, 'DualSense right X');
  ExpectNumber(Device.State.BatteryState, GamepadBatteryFull, 'DualSense full');
  ExpectNumber(Device.State.BatteryLevel, 100, 'DualSense level');
  ExpectNumber(Device.State.Touches[1].Down, 1, 'DualSense finger 2 down');
  ExpectNumber(Device.State.Touches[1].X, 65535, 'DualSense finger 2 at the right edge');
  ExpectNumber(Device.State.Touches[1].Y, 0, 'DualSense finger 2 at the top');
  FillChar(Lights, SizeOf(Lights), 0);
  Lights.Flags := GamepadLightsPlayer;
  Lights.Player := 1;
  SetGamepadLights(Device, Lights);
  TakeGamepadMessage(Device.Queue, Message);
  Expect((Message.Data[44] = $0A) and (Message.Data[45] = $40) and (Message.Data[47] = 0),
    'DualSense player 2: lights and red');
  FillChar(Rumble, SizeOf(Rumble), 0);
  Rumble.LowFrequency := $FFFF;
  SetGamepadRumble(Device, Rumble);
  TakeGamepadMessage(Device.Queue, Message);
  Expect((Message.Data[1] = $03) and (Message.Data[3] = 0) and (Message.Data[4] = $FF) and (Message.Data[39] = $04),
    'DualSense rumble');
end;

procedure TestQueue;
var
  Queue: TGamepadMessageQueue;
  Bytes: array[0..1] of Byte;
  Index: Integer;
  Message: TGamepadMessage;
begin
  ClearGamepadMessages(Queue);
  Bytes[0] := 1;
  QueueGamepadMessage(Queue, GamepadSendInterrupt, GamepadPurposeRumble, 0, @Bytes[0], 1);
  Bytes[0] := 2;
  QueueGamepadMessage(Queue, GamepadSendInterrupt, GamepadPurposeRumble, 0, @Bytes[0], 1);
  ExpectNumber(Queue.Count, 1, 'a waiting rumble is replaced');
  TakeGamepadMessage(Queue, Message);
  ExpectNumber(Message.Data[0], 2, 'the newer rumble is sent');
  for Index := 1 to GamepadMessageQueueCapacity + 2 do
    QueueGamepadMessage(Queue, GamepadSendInterrupt, GamepadPurposeAcknowledge, 0, @Bytes[0], 1);
  ExpectNumber(Queue.Count, GamepadMessageQueueCapacity, 'the queue stays bounded');
  ExpectNumber(Queue.Dropped, 2, 'what found it full is counted');
end;

begin
  TestQueue;
  TestGenericGamepad;
  TestJoystickWithIds;
  TestXbox360;
  TestXbox360Wireless;
  TestXboxOne;
  TestDualShock3;
  TestDualShock4;
  TestDualSense;
  if Failures > 0 then
  begin
    WriteLn('gamepad-report-test: ', Failures, ' failed');
    Halt(1);
  end;
  WriteLn('gamepad-report-test: every controller read as expected');
end.
