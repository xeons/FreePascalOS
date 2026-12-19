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
  Keyboard layout tables as user mode gives them to the kernel
  (CallLoadKeyboardLayout). Included at the end of Abi.SystemCalls.inc.

  The layouts themselves are text files on the system volume
  (/lib/keyboard/layouts, docs/architecture/keyboard-layouts.md); user
  mode reads one (Sys.KeyboardLayoutFiles), resolves what it is based on,
  adds the dead keys' compositions and hands the kernel this table, one
  per slot. The kernel only looks characters up in it, for the console
  and the display server alike. The slots are the layouts a user
  switches between; the active one is named by CallSetKeyboardSettings,
  and the switching keys (TAbiKeyboardSettings.SwitchKeys) move to the
  next loaded slot, which an input event (InputEventKeyboardLayout)
  reports.
}

const
  { (Slot, TableAddress): puts a TAbiKeyboardLayoutTable into slot Slot
    (0 to MaximumKeyboardLayoutSlots - 1), replacing what it held;
    TableAddress 0 empties the slot. Root only. ErrorInvalidArgument for
    a slot out of range or a table whose counts are out of range or whose
    name is empty. Emptying the active slot makes slot 0's layout (or the
    kernel's own US layout) the active one. }
  CallLoadKeyboardLayout = 332;

  MaximumKeyboardLayoutSlots = 8;
  { Keys 0 to 127 of scan code set 1 (not after E0): the main block, the
    ISO key (56h), the Japanese and Brazilian keys (73h, 7Dh, 7Eh). }
  KeyboardLayoutKeyCount = 128;
  KeyboardLayoutLevelCount = 4;
  KeyboardLayoutCompositionCapacity = 640;

  { Shift and AltGr together (CallDescribeKeyCharacter's fourth level;
    KeyLevelPlain, KeyLevelShifted and KeyLevelAltGr are 0 to 2). }
  KeyLevelShiftedAltGr = 3;

  { TAbiKeyboardLayoutKey.Flags. }
  { Caps Lock works as Shift on the key (letters). }
  KeyFlagCapsLock = $01;
  { Caps Lock also turns the AltGr levels (a letter there). }
  KeyFlagCapsLockAltGr = $02;

  { TAbiKeyboardLayoutTable.Flags. }
  { The layout's letters are not Latin (Cyrillic, Greek): Ctrl with a key
    takes the US layout's letter for the control character, so Ctrl-C
    stays Ctrl-C. }
  KeyboardLayoutNonLatin = $01;

  { TAbiKeyboardSettings.SwitchKeys: what moves to the next loaded
    layout. }
  KeyboardSwitchNone = 0;
  { Left Alt and Shift pressed together. }
  KeyboardSwitchAltShift = 1;
  { Ctrl and Shift pressed together. }
  KeyboardSwitchControlShift = 2;
  { Super (the logo key) with Space. }
  KeyboardSwitchSuperSpace = 3;
  KeyboardSwitchLast = 3;

  { An input event (TAbiInputEvent.Kind): the keyboards' layout changed
    by the switching keys. Code: the slot now active. Not sent when a
    program sets the layout (it knows). }
  InputEventKeyboardLayout = 6;

type
  TAbiKeyboardLayoutKey = record
    { Plain, Shift, AltGr, Shift and AltGr: a Unicode code point, with
      KeyDeadFlag for a dead key (its spacing accent); 0 for nothing. }
    Levels: array[0..KeyboardLayoutLevelCount - 1] of LongWord;
    { KeyFlag*. }
    Flags: LongWord;
  end;

  { A dead key's accent on the next character. }
  TAbiKeyboardComposition = record
    { The dead key's code point (without KeyDeadFlag). }
    Accent: LongWord;
    Base: LongWord;
    Composed: LongWord;
  end;

  TAbiKeyboardLayoutTable = record
    { "de" }
    Name: array[0..KeyboardLayoutNameCapacity - 1] of Char;
    { "German", UTF-8. }
    Description: array[0..KeyboardLayoutDescriptionCapacity - 1] of Char;
    { KeyboardLayout*. }
    Flags: LongWord;
    CompositionCount: LongWord;
    Keys: array[0..KeyboardLayoutKeyCount - 1] of TAbiKeyboardLayoutKey;
    Compositions: array[0..KeyboardLayoutCompositionCapacity - 1] of TAbiKeyboardComposition;
  end;
  PAbiKeyboardLayoutTable = ^TAbiKeyboardLayoutTable;
