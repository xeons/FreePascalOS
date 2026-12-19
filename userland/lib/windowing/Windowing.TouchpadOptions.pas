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
  The touchpad's settings: what each is called in the settings (group
  Touchpad), its range and its default, and how a set of them travels
  in a message (RequestSetTouchpadSettings, EventTouchpadSettings: in
  Text, two bytes a setting, least significant first, in the order of
  TTouchpadSetting).

  The defaults are those of a precision touchpad on Windows: on, tap to
  click, two-finger scrolling with content following the fingers,
  pinch to zoom, three-finger swipes switching apps (and showing the
  desktop or the task view), four-finger swipes switching desktops,
  palm rejection and a short pause after typing.

  No calls here: the display server, the control panel and the session
  manager share the table (Windowing.TouchpadSettings talks to the
  server).
}
unit Windowing.TouchpadOptions;

{$mode objfpc}
{$H+}

interface

type
  TTouchpadSetting = (
    { Off: the touchpad does nothing. }
    TouchpadOn,
    { Off while a mouse (or another external pointing device) is
      connected. }
    TouchpadOffWithMouse,
    { 1-20 (10: normal). }
    TouchpadSpeed,
    { 0-10: how much faster a fast movement goes. }
    TouchpadAcceleration,
    { One-finger tap: left button, two: right, three: middle. }
    TouchpadTapToClick,
    { Tap, then touch again and move: a drag. }
    TouchpadTapAndDrag,
    { A tap-and-drag survives lifting the finger for a moment. }
    TouchpadDragLock,
    { Pressing the pad with two fingers is a right click, three a
      middle one. }
    TouchpadFingerCountClick,
    { Pressing the bottom right corner is a right click. }
    TouchpadRightClickArea,
    TouchpadTwoFingerScroll,
    { One finger along the right edge scrolls, along the bottom edge
      sideways. }
    TouchpadEdgeScroll,
    { Content follows the fingers (moving them down scrolls up). }
    TouchpadNaturalScroll,
    TouchpadHorizontalScroll,
    { Scrolling goes on after a flick, slowing down. }
    TouchpadKineticScroll,
    { 1-20 (10: normal). }
    TouchpadScrollSpeed,
    { Pinching zooms (as Ctrl and the wheel do). }
    TouchpadPinchZoom,
    { TouchpadSwipe* }
    TouchpadThreeFingerSwipes,
    TouchpadFourFingerSwipes,
    { Large contacts, and those the pad says are not a finger, are
      ignored; so are touches starting at the pad's sides. }
    TouchpadPalmRejection,
    { Touches starting while typing are ignored. }
    TouchpadOffWhileTyping,
    { How long after a key typing still counts, in milliseconds. }
    TouchpadTypingDelay);

  TTouchpadSettings = array[TTouchpadSetting] of LongInt;

  TTouchpadSettingInfo = record
    Key: string;
    Minimum: LongInt;
    Maximum: LongInt;
    Default: LongInt;
  end;

const
  TouchpadSettingsGroup = 'Touchpad';

  { What three- and four-finger swipes do. }
  TouchpadSwipeNothing = 0;
  { Sideways: switch between windows (Alt+Tab); up: the task view;
    down: show the desktop. }
  TouchpadSwipeApps = 1;
  { Sideways: the virtual desktop before or after; up and down as
    above. }
  TouchpadSwipeDesktops = 2;

  NormalTouchpadSpeed = 10;

  TouchpadSettingInfos: array[TTouchpadSetting] of TTouchpadSettingInfo = (
    (Key: 'On'; Minimum: 0; Maximum: 1; Default: 1),
    (Key: 'OffWithMouse'; Minimum: 0; Maximum: 1; Default: 0),
    (Key: 'Speed'; Minimum: 1; Maximum: 20; Default: NormalTouchpadSpeed),
    (Key: 'Acceleration'; Minimum: 0; Maximum: 10; Default: 5),
    (Key: 'TapToClick'; Minimum: 0; Maximum: 1; Default: 1),
    (Key: 'TapAndDrag'; Minimum: 0; Maximum: 1; Default: 1),
    (Key: 'DragLock'; Minimum: 0; Maximum: 1; Default: 0),
    (Key: 'FingerCountClick'; Minimum: 0; Maximum: 1; Default: 1),
    (Key: 'RightClickArea'; Minimum: 0; Maximum: 1; Default: 0),
    (Key: 'TwoFingerScroll'; Minimum: 0; Maximum: 1; Default: 1),
    (Key: 'EdgeScroll'; Minimum: 0; Maximum: 1; Default: 0),
    (Key: 'NaturalScroll'; Minimum: 0; Maximum: 1; Default: 1),
    (Key: 'HorizontalScroll'; Minimum: 0; Maximum: 1; Default: 1),
    (Key: 'KineticScroll'; Minimum: 0; Maximum: 1; Default: 1),
    (Key: 'ScrollSpeed'; Minimum: 1; Maximum: 20; Default: NormalTouchpadSpeed),
    (Key: 'PinchZoom'; Minimum: 0; Maximum: 1; Default: 1),
    (Key: 'ThreeFingerSwipes'; Minimum: 0; Maximum: 2; Default: TouchpadSwipeApps),
    (Key: 'FourFingerSwipes'; Minimum: 0; Maximum: 2; Default: TouchpadSwipeDesktops),
    (Key: 'PalmRejection'; Minimum: 0; Maximum: 1; Default: 1),
    (Key: 'OffWhileTyping'; Minimum: 0; Maximum: 1; Default: 1),
    (Key: 'TypingDelay'; Minimum: 100; Maximum: 2000; Default: 500));

  { Bytes of a message's Text a set of settings takes. }
  PackedTouchpadSettingsBytes = 2 * (Ord(High(TTouchpadSetting)) + 1);

function DefaultTouchpadSettings: TTouchpadSettings;
{ Value kept within the setting's range. }
function ClampTouchpadSetting(Setting: TTouchpadSetting; Value: LongInt): LongInt;
{ The settings' path in the settings ('Touchpad/Speed'). }
function TouchpadSettingPath(Setting: TTouchpadSetting): string;
{ Settings to and from a message's Text (at least
  PackedTouchpadSettingsBytes long); unpacked ones are clamped. }
procedure PackTouchpadSettings(const Settings: TTouchpadSettings; Text: PChar);
function UnpackTouchpadSettings(Text: PChar): TTouchpadSettings;

implementation

function DefaultTouchpadSettings: TTouchpadSettings;
var
  Setting: TTouchpadSetting;
begin
  for Setting := Low(TTouchpadSetting) to High(TTouchpadSetting) do
    Result[Setting] := TouchpadSettingInfos[Setting].Default;
end;

function ClampTouchpadSetting(Setting: TTouchpadSetting; Value: LongInt): LongInt;
begin
  Result := Value;
  if Result < TouchpadSettingInfos[Setting].Minimum then
    Result := TouchpadSettingInfos[Setting].Minimum;
  if Result > TouchpadSettingInfos[Setting].Maximum then
    Result := TouchpadSettingInfos[Setting].Maximum;
end;

function TouchpadSettingPath(Setting: TTouchpadSetting): string;
begin
  Result := TouchpadSettingsGroup + '/' + TouchpadSettingInfos[Setting].Key;
end;

procedure PackTouchpadSettings(const Settings: TTouchpadSettings; Text: PChar);
var
  Setting: TTouchpadSetting;
  Value: Word;
begin
  for Setting := Low(TTouchpadSetting) to High(TTouchpadSetting) do
  begin
    Value := Word(ClampTouchpadSetting(Setting, Settings[Setting]));
    Text[2 * Ord(Setting)] := Chr(Value and $FF);
    Text[2 * Ord(Setting) + 1] := Chr(Value shr 8);
  end;
end;

function UnpackTouchpadSettings(Text: PChar): TTouchpadSettings;
var
  Setting: TTouchpadSetting;
  Value: LongInt;
begin
  for Setting := Low(TTouchpadSetting) to High(TTouchpadSetting) do
  begin
    Value := Ord(Text[2 * Ord(Setting)]) or (Ord(Text[2 * Ord(Setting) + 1]) shl 8);
    Result[Setting] := ClampTouchpadSetting(Setting, Value);
  end;
end;

end.
