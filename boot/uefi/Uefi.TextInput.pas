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
  EFI_SIMPLE_TEXT_INPUT_PROTOCOL (UEFI specification, section 12.3): the
  firmware console's keyboard.
}
unit Uefi.TextInput;

{$mode objfpc}

interface

uses
  Uefi.Base;

type
  TEfiInputKey = record
    { EFI scan code of a key without a character (ScanCode*), else 0. }
    ScanCode: Word;
    UnicodeChar: WideChar;
  end;

  PEfiSimpleTextInputProtocol = ^TEfiSimpleTextInputProtocol;

  TEfiInputReset = function(This: PEfiSimpleTextInputProtocol;
    ExtendedVerification: Boolean): TEfiStatus;
  { EfiNotReady when no key is waiting. }
  TEfiInputReadKey = function(This: PEfiSimpleTextInputProtocol;
    out Key: TEfiInputKey): TEfiStatus;

  TEfiSimpleTextInputProtocol = record
    Reset: TEfiInputReset;
    ReadKeyStroke: TEfiInputReadKey;
    WaitForKey: TEfiEvent;
  end;

const
  ScanCodeUp = $01;
  ScanCodeDown = $02;
  ScanCodeEscape = $17;

implementation

end.
