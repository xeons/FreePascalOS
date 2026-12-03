{
    FreePascalOS
    Copyright (C) 2026 Brandon Scott

    The keyboard unit (rtl-console) for FreePascalOS: key events from the
    terminal (TerminalIO), in raw mode while the keyboard is initialized.
    A key comes as the PC's character and scan code pair (kbPhys), which
    TranslateKeyEvent turns into a character or a function key as on
    every system; a character beyond ASCII comes as Unicode. The terminal
    reports Shift, Ctrl and Alt only with the keys it sends them with.
    Part of the FreePascalOS patches to Free Pascal.

    See the file COPYING.FPC, included in the Free Pascal distribution,
    for details about the copyright.

    This program is distributed in the hope that it will be useful,
    but WITHOUT ANY WARRANTY; without even the implied warranty of
    MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.
 **********************************************************************}

unit Keyboard;

interface

{$i keybrdh.inc}

implementation

uses
  TerminalIO;

{$i keyboard.inc}

var
  LastShiftState: Byte = 0;

procedure SysInitKeyboard;
begin
  EnterRawMode;
end;

procedure SysDoneKeyboard;
begin
  LeaveRawMode;
end;

function SysGetKeyEvent: TKeyEvent;
var
  Key: TTerminalKey;
begin
  ReadTerminalKey(Key);
  LastShiftState := Key.ShiftState;
  if Key.Unicode <> 0 then
    SysGetKeyEvent := (kbUniCode shl 24) or (LongWord(Key.ShiftState) shl 16) or Key.Unicode
  else
    SysGetKeyEvent := (kbPhys shl 24) or (LongWord(Key.ShiftState) shl 16) or (LongWord(Key.ScanCode) shl 8) or
      Ord(Key.Character);
end;

function SysPollKeyEvent: TKeyEvent;
begin
  if (PendingKeyEvent = 0) and InputWaiting(0) then
    PendingKeyEvent := SysGetKeyEvent;
  SysPollKeyEvent := PendingKeyEvent;
end;

function SysGetShiftState: Byte;
begin
  SysGetShiftState := LastShiftState;
end;

const
  SysKeyboardDriver : TKeyboardDriver = (
    InitDriver : @SysInitKeyboard;
    DoneDriver : @SysDoneKeyboard;
    GetKeyEvent : @SysGetKeyEvent;
    PollKeyEvent : @SysPollKeyEvent;
    GetShiftState : @SysGetShiftState;
    TranslateKeyEvent : Nil;
    TranslateKeyEventUniCode : Nil;
  );

begin
  SetKeyboardDriver(SysKeyboardDriver);
end.
