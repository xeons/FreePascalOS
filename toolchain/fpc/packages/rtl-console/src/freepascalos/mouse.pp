{
    FreePascalOS
    Copyright (C) 2026 Brandon Scott

    The mouse unit (rtl-console) for FreePascalOS. The system's terminals
    do not report the mouse to the programs running in them (no xterm
    mouse tracking yet), so DetectMouse says there are no buttons and
    the generic queue stays empty; programs written for the unit (Free
    Vision) work with the keyboard alone. Part of the FreePascalOS
    patches to Free Pascal.

    See the file COPYING.FPC, included in the Free Pascal distribution,
    for details about the copyright.

    This program is distributed in the hope that it will be useful,
    but WITHOUT ANY WARRANTY; without even the implied warranty of
    MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.
 **********************************************************************}

unit Mouse;

interface

{$i mouseh.inc}

implementation

{$i mouse.inc}

function SysDetectMouse: Byte;
begin
  SysDetectMouse := 0;
end;

const
  SysMouseDriver : TMouseDriver = (
    UseDefaultQueue : True;
    InitDriver : Nil;
    DoneDriver : Nil;
    DetectMouse : @SysDetectMouse;
    ShowMouse : Nil;
    HideMouse : Nil;
    GetMouseX : Nil;
    GetMouseY : Nil;
    GetMouseButtons : Nil;
    SetMouseXY : Nil;
    GetMouseEvent : Nil;
    PollMouseEvent : Nil;
    PutMouseEvent : Nil;
  );

begin
  SetMouseDriver(SysMouseDriver);
end.
