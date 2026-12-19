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
  Touchpads in the input events (/dev/events): what the fingers on a
  precision touchpad do, frame by frame, for the display server to make
  pointer motion, clicks, scrolling and gestures of (the kernel does no
  gesture work: that is policy, the user's settings).

  A frame is the contacts the touchpad saw at one scan: one
  InputEventTouchContact per contact touching, and one more with
  TouchContactTouching clear for a contact that has just been lifted,
  then an InputEventTouchFrame that ends the frame. Positions and sizes
  are in hundredths of a millimetre from the touchpad's top left corner
  (the device's units, converted by its physical size), so motion
  thresholds and the pointer's speed mean the same on every touchpad.

    InputEventTouchContact  Code: the contact's slot (0 to
                            MaximumTouchContacts - 1, the same while the
                            finger stays down); Value: TouchContact*;
                            X, Y: where; Character: its width, Modifiers:
                            its height (0 if the touchpad does not say);
                            Reserved: its pressure (0 to 255, 0 unknown)
    InputEventTouchFrame    Code: TouchButton* held (a clickpad's whole
                            surface pressed is TouchButtonLeft); Value:
                            the contacts touching; X, Y: the touchpad's
                            width and height; Character: the scan time
                            (100 microsecond steps, wrapping at 65536);
                            Modifiers: Touchpad* (what kind of touchpad)

  InputEventPointerDevices says how many pointing devices other than
  touchpads are connected (Code), when that changes and when a program
  takes the input: for "turn the touchpad off while a mouse is
  connected".
}

const
  InputEventTouchContact = 16;
  InputEventTouchFrame = 17;
  InputEventPointerDevices = 18;

  MaximumTouchContacts = 10;

  { InputEventTouchContact's Value. }
  TouchContactTouching = $01;
  { The touchpad is confident this is a finger (not a palm). }
  TouchContactConfident = $02;

  { InputEventTouchFrame's Code. }
  TouchButtonLeft = $01;
  TouchButtonRight = $02;
  TouchButtonMiddle = $04;

  { InputEventTouchFrame's Modifiers. }
  { The whole surface is the button (it clicks down). }
  TouchpadClickpad = $01;
  { Buttons of its own beside the surface. }
  TouchpadSeparateButtons = $02;
  { Its contacts carry the confidence bit. }
  TouchpadReportsConfidence = $04;
  TouchpadReportsContactSize = $08;
  TouchpadReportsPressure = $10;
