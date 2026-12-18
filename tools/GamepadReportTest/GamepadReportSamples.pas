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
  The report descriptors and reports of GamepadReportTest, written for
  it from the HID usage tables and the controllers' documented report
  layouts (see the units in kernel/drivers/gamepads), each with what it
  holds.
}
unit GamepadReportSamples;

{$mode objfpc}

interface

const
  { A generic USB game pad (the cheap DragonRise kind): Z, Rz, X and Y
    of 0-255 in that order, a hat of eight directions with a null
    state, four bits of padding, twelve buttons and four more. Reports
    of seven bytes, no ids. }
  GenericGamepadDescriptor: array[0..74] of Byte = (
    $05, $01, $09, $05, $A1, $01,                         { Generic Desktop, Game Pad, Application }
    $15, $00, $26, $FF, $00, $75, $08, $95, $04,          { 0-255, 8 bits, 4 }
    $09, $32, $09, $35, $09, $30, $09, $31, $81, $02,     { Z, Rz, X, Y }
    $15, $00, $25, $07, $35, $00, $46, $3B, $01, $65, $14,
    $75, $04, $95, $01, $09, $39, $81, $42,               { hat switch, null state }
    $65, $00, $75, $04, $95, $01, $81, $01,               { padding }
    $05, $09, $19, $01, $29, $0C, $15, $00, $25, $01,
    $75, $01, $95, $0C, $81, $02,                         { buttons 1-12 }
    $75, $04, $95, $01, $81, $01,                         { padding }
    $C0);

  { A keyboard (report 1) and a joystick (report 2): X and Y of ten
    bits in a pointer collection, a throttle (Simulation Controls),
    four buttons. }
  JoystickWithKeyboardDescriptor: array[0..102] of Byte = (
    $05, $01, $09, $06, $A1, $01, $85, $01,
    $05, $07, $19, $E0, $29, $E7, $15, $00, $25, $01, $75, $01, $95, $08, $81, $02,
    $95, $03, $75, $08, $81, $01,
    $C0,
    $05, $01, $09, $04, $A1, $01, $85, $02,
    $09, $01, $A1, $00,
    $09, $30, $09, $31, $15, $00, $26, $FF, $03, $75, $0A, $95, $02, $81, $02,
    $C0,
    $75, $04, $95, $01, $81, $01,
    $05, $02, $09, $BB, $15, $00, $26, $FF, $00, $75, $08, $95, $01, $81, $02,
    $05, $09, $19, $01, $29, $04, $15, $00, $25, $01, $75, $01, $95, $04, $81, $02,
    $75, $04, $95, $01, $81, $01,
    $C0);

  { The keyboard part alone. }
  KeyboardOnlyDescriptor: array[0..30] of Byte = (
    $05, $01, $09, $06, $A1, $01, $85, $01,
    $05, $07, $19, $E0, $29, $E7, $15, $00, $25, $01, $75, $01, $95, $08, $81, $02,
    $95, $03, $75, $08, $81, $01,
    $C0);

  { An Xbox Series pad's input (firmware 5.x, a 44-byte payload): Menu
    and A, D-pad left and LB, LT 1023, RT 512, left X 1000, left Y
    32767 (up), Share (payload byte 18). }
  SeriesInputReport: array[0..47] of Byte = (
    $20, $00, $05, $2C,
    $14, $14, $FF, $03, $00, $02, $E8, $03, $FF, $7F, $00, $00, $00, $00,
    $00, $00, $00, $00, $01, $00, $00, $00, $00, $00, $00, $00, $00, $00,
    $00, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00);

  { A DualShock 3's report 01h: Start and D-pad left, Cross, PS; left X
    0, right Y 255, R2 255; the accelerometer at rest but Z 625. }
  DualShock3Report: array[0..48] of Byte = (
    $01, $00, $88, $40, $01, $00, $00, $80, $80, $FF,
    $00, $00, $00, $00, $00, $00, $00, $00, $00, $FF,
    $00, $00, $00, $00, $00, $00, $00, $00, $00, $00,
    $00, $00, $00, $00, $00, $00, $00, $00, $00, $00,
    $00, $02, $00, $02, $00, $02, $71, $01, $F2);

  { A DualShock 4's report 01h: the hat down and right, Square and
    Triangle, Share, the touch pad's click, L2 128; gyroscope Y -160,
    accelerometer Y 8192; the battery at 6 on the cable; one finger at
    (960, 471). }
  DualShock4Report: array[0..63] of Byte = (
    $01, $80, $80, $80, $80, $93, $10, $02, $80, $00,
    $00, $00, $00, $00, $00, $60, $FF, $00, $00, $00,
    $00, $00, $20, $00, $00, $00, $00, $00, $00, $00,
    $16, $00, $00, $01, $00, $01, $C0, $73, $1D, $80,
    $00, $00, $00, $00, $00, $00, $00, $00, $00, $00,
    $00, $00, $00, $00, $00, $00, $00, $00, $00, $00,
    $00, $00, $00, $00);

  { A DualSense Edge's report 01h: right X 255, R2 255; the hat up and
    Circle, Options, Mute and the right paddle; the second finger at
    the top right corner; the battery full. }
  DualSenseReport: array[0..63] of Byte = (
    $01, $80, $80, $FF, $80, $00, $FF, $00, $40, $20,
    $84, $00, $00, $00, $00, $00, $00, $00, $00, $00,
    $00, $00, $00, $00, $00, $00, $00, $00, $00, $00,
    $00, $00, $00, $80, $00, $00, $00, $02, $7F, $07,
    $00, $00, $00, $00, $00, $00, $00, $00, $00, $00,
    $00, $00, $00, $2A, $00, $00, $00, $00, $00, $00,
    $00, $00, $00, $00);

implementation

end.
