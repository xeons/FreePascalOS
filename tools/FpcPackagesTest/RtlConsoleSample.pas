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
  rtl-console: the keyboard unit decoding what a terminal sends for
  keys, given on standard input (printf 'a\033[A\033OP\033[24~' |
  RtlConsoleSample), the mouse unit finding no mouse, and the video
  unit's modes. One of the samples make fpc-packages-test compiles
  against the system's units (tools/FpcPackagesTest).
}
program RtlConsoleSample;

{$mode objfpc}{$H+}

uses
  SysUtils, Keyboard, Mouse, Video, SampleChecks;

function NextKey: TKeyEvent;
begin
  Result := TranslateKeyEvent(GetKeyEvent);
end;

var
  Key: TKeyEvent;
begin
  InitKeyboard;
  Key := NextKey;
  CheckSample(GetKeyEventChar(Key) = 'a', 'a letter');
  Key := NextKey;
  CheckSample(IsFunctionKey(Key) and (GetKeyEventCode(Key) = kbdUp), 'the up arrow');
  Key := NextKey;
  CheckSample(IsFunctionKey(Key) and (GetKeyEventCode(Key) = kbdF1), 'F1');
  Key := NextKey;
  CheckSample(IsFunctionKey(Key) and (GetKeyEventCode(Key) = kbdF12), 'F12');
  DoneKeyboard;
  InitMouse;
  CheckSample(DetectMouse = 0, 'no mouse in a terminal');
  DoneMouse;
  CheckSample(GetVideoModeCount >= 1, 'a video mode');
  FinishSample('rtl-console');
end.
