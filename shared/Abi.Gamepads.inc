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
  Game controllers (/dev/gamepads; Io.Gamepads). Included at the end of
  Abi.SystemCalls.inc.

  Every game controller the system drives - USB HID joysticks and
  gamepads, Xbox 360, Xbox One and Xbox Series pads, DualShock 3,
  DualShock 4 and DualSense pads - takes a slot, 0 to GamepadSlots - 1,
  for as long as it is connected. Any program may open /dev/gamepads,
  as often as it likes; each open has events of its own:

  - reads return whole TAbiGamepadEvent records and never wait: with
    none ready they fail with ErrorWouldBlock. The handle is ready
    (CallWaitForHandles, poll) while events wait. An open first reads a
    GamepadEventConnected for every controller already there.
  - buttons, hats, connections and battery changes are queued in the
    order they happened (the oldest are dropped when a reader falls far
    behind). Axes, touch points and motion are not queued: a reader is
    given the latest value of each that changed since it last read, so
    a slow reader never falls behind on them.

  Requests (CallControlHandleWithData, the record named, Slot set by
  the caller):

  - ControlGamepadDescribe: TAbiGamepadDescription, what the controller
    in the slot is (Connected 0 if none).
  - ControlGamepadGetState: TAbiGamepadState, everything it reports now.
  - ControlGamepadSetRumble: TAbiGamepadRumble, its motors (until set
    again, or until the open that set them is closed; the controller
    may stop by itself after a few seconds).
  - ControlGamepadSetLights: TAbiGamepadLights, its light bar colour and
    player number.
  - ControlGamepadListConnected (CallControlHandle): the connected
    slots as a bit mask.

  The standard layout. Controllers the system knows (every Xbox and
  PlayStation pad, GamepadLayoutStandard) report the buttons
  GamepadButton* and the axes GamepadAxis*: sticks -32768 to 32767,
  right and down positive, triggers 0 (released) to 32767. Other HID
  joysticks and gamepads (GamepadLayoutRaw) report their buttons in the
  order of their HID usages, their axes in the order Linux's event
  devices give them (X, Y, Z, Rx, Ry, Rz, throttle, rudder, wheel,
  accelerator, brake, then anything else), scaled to -32768 to 32767,
  and their hat switches as GamepadHat* bits, so that SDL's mapping
  database, written for Linux, applies to them by vendor, product and
  version.

  /dev/gamepadinjector (the owner, root, only) makes virtual controllers
  that go through the same drivers as real ones, for tests: see
  TAbiGamepadInjection.
}

const
  GamepadSlots = 16;
  GamepadMaximumButtons = 64;
  GamepadMaximumAxes = 16;
  GamepadMaximumHats = 4;
  GamepadMaximumTouches = 2;
  GamepadNameLength = 64;
  GamepadInjectionDataLength = 1024;

  { Requests with records (CallControlHandleWithData). }
  ControlGamepadDescribe = 500;
  ControlGamepadGetState = 501;
  ControlGamepadSetRumble = 502;
  ControlGamepadSetLights = 503;
  { Without a record (CallControlHandle): the connected slots, bit N for
    slot N. }
  ControlGamepadListConnected = 504;
  { /dev/gamepadinjector's request (TAbiGamepadInjection). }
  ControlGamepadInject = 505;

  { TAbiGamepadEvent.Kind. }
  { A controller took the slot (describe it for what it is). }
  GamepadEventConnected = 1;
  { It went away; its slot may be taken again by another. }
  GamepadEventDisconnected = 2;
  { Code: the button; Value 1 pressed, 0 released. }
  GamepadEventButton = 3;
  { Code: the axis; Value: where it is now. }
  GamepadEventAxis = 4;
  { Code: the hat; Value: GamepadHat* bits. }
  GamepadEventHat = 5;
  { Code: the finger (0 or 1); Value 1 touching, 0 lifted; X and Y
    where, 0 to GamepadTouchMaximum across the touch pad. }
  GamepadEventTouch = 6;
  { X, Y and Z: the turn rate in thousandths of a degree a second
    (pitch, yaw, roll). }
  GamepadEventGyroscope = 7;
  { X, Y and Z: the acceleration in thousandths of a metre a second
    squared, gravity included. }
  GamepadEventAccelerometer = 8;
  { Value: the charge in percent (-1 unknown), Code: GamepadBattery*. }
  GamepadEventBattery = 9;

  { The standard layout's buttons (SDL's gamepad buttons, in SDL's
    order). }
  GamepadButtonSouth = 0;
  GamepadButtonEast = 1;
  GamepadButtonWest = 2;
  GamepadButtonNorth = 3;
  GamepadButtonBack = 4;
  GamepadButtonGuide = 5;
  GamepadButtonStart = 6;
  GamepadButtonLeftStick = 7;
  GamepadButtonRightStick = 8;
  GamepadButtonLeftShoulder = 9;
  GamepadButtonRightShoulder = 10;
  GamepadButtonDpadUp = 11;
  GamepadButtonDpadDown = 12;
  GamepadButtonDpadLeft = 13;
  GamepadButtonDpadRight = 14;
  { Share (Xbox Series), the microphone button (DualSense). }
  GamepadButtonMisc = 15;
  GamepadButtonRightPaddle1 = 16;
  GamepadButtonLeftPaddle1 = 17;
  GamepadButtonRightPaddle2 = 18;
  GamepadButtonLeftPaddle2 = 19;
  GamepadButtonTouchpad = 20;
  GamepadStandardButtons = 21;

  GamepadAxisLeftX = 0;
  GamepadAxisLeftY = 1;
  GamepadAxisRightX = 2;
  GamepadAxisRightY = 3;
  GamepadAxisLeftTrigger = 4;
  GamepadAxisRightTrigger = 5;
  GamepadStandardAxes = 6;

  GamepadAxisMinimum = -32768;
  GamepadAxisMaximum = 32767;
  GamepadTouchMaximum = 65535;

  { Hat positions (SDL's bits): none held is 0. }
  GamepadHatUp = 1;
  GamepadHatRight = 2;
  GamepadHatDown = 4;
  GamepadHatLeft = 8;

  { TAbiGamepadDescription.Layout. }
  GamepadLayoutRaw = 0;
  GamepadLayoutStandard = 1;

  { TAbiGamepadDescription.Protocol: what the driver speaks to it. }
  GamepadProtocolHid = 1;
  GamepadProtocolXbox360 = 2;
  GamepadProtocolXbox360Wireless = 3;
  { Xbox One and Xbox Series pads (the Game Input Protocol). }
  GamepadProtocolXboxOne = 4;
  GamepadProtocolDualShock3 = 5;
  GamepadProtocolDualShock4 = 6;
  GamepadProtocolDualSense = 7;

  { TAbiGamepadDescription.Bus (the numbers SDL and Linux use). }
  GamepadBusVirtual = 0;
  GamepadBusUsb = 3;
  GamepadBusBluetooth = 5;

  { TAbiGamepadDescription.Features. }
  GamepadFeatureRumble = $01;
  GamepadFeatureTriggerRumble = $02;
  GamepadFeatureLightColor = $04;
  GamepadFeaturePlayerLights = $08;
  GamepadFeatureTouchpad = $10;
  GamepadFeatureMotion = $20;
  GamepadFeatureBattery = $40;

  { Battery states. }
  GamepadBatteryUnknown = 0;
  GamepadBatteryDischarging = 1;
  GamepadBatteryCharging = 2;
  GamepadBatteryFull = 3;
  { Powered by its cable, without a battery. }
  GamepadBatteryWired = 4;

  { TAbiGamepadLights.Flags: what is set. }
  GamepadLightsColor = 1;
  GamepadLightsPlayer = 2;

  { TAbiGamepadInjection.Operation. }
  { A new virtual controller speaking Protocol, with Vendor, Product,
    Version and Name (a USB device, Bus GamepadBusUsb, as the one it
    imitates); for GamepadProtocolHid, Data holds its report
    descriptor (DataLength bytes). Handle and Slot come back - Slot -1
    for an Xbox 360 wireless receiver, whose pads connect by reports. }
  GamepadInjectConnect = 1;
  { One report from the virtual controller Handle (DataLength bytes of
    Data), as its interrupt IN endpoint would give it. }
  GamepadInjectReport = 2;
  GamepadInjectDisconnect = 3;
  { The oldest message the driver sent the controller that has not been
    read yet (DataLength 0: none): rumble, lights, handshakes. Protocol
    says how it went (GamepadOutput*), Version the report id of a HID
    report. }
  GamepadInjectReadOutput = 4;

  { How a message read with GamepadInjectReadOutput went. }
  GamepadOutputInterrupt = 0;
  GamepadOutputReport = 1;
  GamepadOutputSetFeature = 2;
  GamepadOutputGetFeature = 3;

type
  TAbiGamepadEvent = record
    { Milliseconds since the system started. }
    Time: QWord;
    Slot: Word;
    { GamepadEvent*. }
    Kind: Word;
    Code: Word;
    Reserved: Word;
    Value: LongInt;
    X: LongInt;
    Y: LongInt;
    Z: LongInt;
  end;
  PAbiGamepadEvent = ^TAbiGamepadEvent;

  TAbiGamepadDescription = record
    Slot: LongWord;
    { 1 if a controller has the slot. }
    Connected: LongWord;
    { Counts up every time a controller takes a slot (in any slot): a
      different number is a different controller. }
    Generation: LongWord;
    { GamepadBus*. }
    Bus: LongWord;
    Vendor: Word;
    Product: Word;
    { The device's release number (USB bcdDevice). }
    Version: Word;
    { GamepadProtocol*. }
    Protocol: Word;
    { GamepadLayout*. }
    Layout: LongWord;
    ButtonCount: LongWord;
    AxisCount: LongWord;
    HatCount: LongWord;
    TouchCount: LongWord;
    { GamepadFeature* bits. }
    Features: LongWord;
    { The player number its lights show (0 first), -1 if none. }
    Player: LongInt;
    { Its name, ended by a zero. }
    Name: array[0..GamepadNameLength - 1] of Char;
  end;
  PAbiGamepadDescription = ^TAbiGamepadDescription;

  TAbiGamepadTouch = record
    { 1 while touching. }
    Down: LongWord;
    X: LongInt;
    Y: LongInt;
  end;

  TAbiGamepadState = record
    Slot: LongWord;
    { Reports taken from the controller so far. }
    ReportCount: LongWord;
    { Bit N: button N held. }
    Buttons: QWord;
    Axes: array[0..GamepadMaximumAxes - 1] of LongInt;
    Hats: array[0..GamepadMaximumHats - 1] of LongWord;
    Touches: array[0..GamepadMaximumTouches - 1] of TAbiGamepadTouch;
    { As in GamepadEventGyroscope and GamepadEventAccelerometer. }
    Gyroscope: array[0..2] of LongInt;
    Accelerometer: array[0..2] of LongInt;
    { Percent, -1 unknown. }
    BatteryLevel: LongInt;
    { GamepadBattery*. }
    BatteryState: LongWord;
  end;
  PAbiGamepadState = ^TAbiGamepadState;

  TAbiGamepadRumble = record
    Slot: LongWord;
    { The strengths, 0 to 65535: the big (left, low frequency) motor,
      the small (right, high frequency) one, and the motors in the
      triggers (GamepadFeatureTriggerRumble). }
    LowFrequency: Word;
    HighFrequency: Word;
    LeftTrigger: Word;
    RightTrigger: Word;
  end;
  PAbiGamepadRumble = ^TAbiGamepadRumble;

  TAbiGamepadLights = record
    Slot: LongWord;
    { GamepadLights*: which of the following to set. }
    Flags: LongWord;
    Red: Byte;
    Green: Byte;
    Blue: Byte;
    Reserved: Byte;
    { 0 first; -1 none. }
    Player: LongInt;
  end;
  PAbiGamepadLights = ^TAbiGamepadLights;

  TAbiGamepadInjection = record
    { GamepadInject*. }
    Operation: LongWord;
    { Connect: the virtual controller's number for the other operations
      (out). The others: that number (in). }
    Handle: LongInt;
    { Connect: the slot it took, -1 none yet (out). }
    Slot: LongInt;
    Protocol: Word;
    Vendor: Word;
    Product: Word;
    Version: Word;
    DataLength: LongWord;
    Name: array[0..GamepadNameLength - 1] of Char;
    Data: array[0..GamepadInjectionDataLength - 1] of Byte;
  end;
  PAbiGamepadInjection = ^TAbiGamepadInjection;
