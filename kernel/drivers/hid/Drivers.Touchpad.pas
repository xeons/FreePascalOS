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
  Precision touchpads as input events: the frames the reports make
  (Drivers.TouchpadFrames) sent as InputEventTouchContact events and an
  InputEventTouchFrame (Abi.Touchpads.inc), whatever the transport (HID
  over I2C now; a USB one would hand its reports here the same way).
  What the fingers mean - pointer motion, clicks, scrolling, gestures -
  is the display server's to decide, by the user's settings.
}
unit Drivers.Touchpad;

{$mode objfpc}
{$pointermath on}

interface

uses
  Drivers.HidDigitizer,
  Drivers.TouchpadFrames;

type
  PTouchpad = ^TTouchpad;
  TTouchpad = record
    Assembler: TTouchpadAssembler;
    Source: Word;
    { Touchpad* flags for the frame events. }
    Kind: LongWord;
    FramesSent: QWord;
  end;

{ A touchpad with this layout and pad type (PadType*, PadTypeUnknown);
  Name says where it is, for the log. nil if out of memory. }
function CreateTouchpad(constref Layout: TTouchpadLayout; PadType: LongInt; ContactCountMaximum: LongInt;
  Name: PChar): PTouchpad;
{ One input report (its id byte first, if any). Thread or dispatch
  level. }
procedure HandleTouchpadReport(Touchpad: PTouchpad; Report: PByte; Length: LongWord);
{ Every finger counts as lifted (the device was reset or the system
  woke). }
procedure ReleaseTouchpadContacts(Touchpad: PTouchpad);

implementation

uses
  Runtime.Memory,
  Abi.SystemCalls,
  Memory.KernelHeap,
  Io.InputEvents,
  Debug.Output;

procedure SendFrame(Touchpad: PTouchpad; constref Frame: TTouchpadFrame);
var
  Event: TAbiInputEvent;
  Index: Integer;
  Contact: ^TFrameContact;
begin
  for Index := 0 to Frame.ContactCount - 1 do
  begin
    Contact := @Frame.Contacts[Index];
    FillMemory(@Event, SizeOf(Event), 0);
    Event.Kind := InputEventTouchContact;
    Event.Source := Touchpad^.Source;
    Event.Code := LongWord(Contact^.Slot);
    if Contact^.Touching then
      Event.Value := TouchContactTouching;
    if Contact^.Confident then
      Event.Value := Event.Value or TouchContactConfident;
    Event.X := Contact^.X;
    Event.Y := Contact^.Y;
    Event.Character := LongWord(Contact^.Width);
    Event.Modifiers := LongWord(Contact^.Height);
    Event.Reserved := LongWord(Contact^.Pressure);
    AddInputEvent(Event);
  end;
  FillMemory(@Event, SizeOf(Event), 0);
  Event.Kind := InputEventTouchFrame;
  Event.Source := Touchpad^.Source;
  Event.Code := Frame.Buttons;
  Event.Value := Frame.Touching;
  Event.X := LongInt(Touchpad^.Assembler.WidthHundredthsMm);
  Event.Y := LongInt(Touchpad^.Assembler.HeightHundredthsMm);
  Event.Character := Frame.ScanTime;
  Event.Modifiers := Touchpad^.Kind;
  AddInputEvent(Event);
  Inc(Touchpad^.FramesSent);
end;

procedure HandleTouchpadReport(Touchpad: PTouchpad; Report: PByte; Length: LongWord);
var
  Frame: TTouchpadFrame;
begin
  if AddTouchpadReport(Touchpad^.Assembler, Report, Length, Frame) then
    SendFrame(Touchpad, Frame);
end;

procedure ReleaseTouchpadContacts(Touchpad: PTouchpad);
var
  Frame: TTouchpadFrame;
begin
  if ReleaseAllContacts(Touchpad^.Assembler, Frame) then
    SendFrame(Touchpad, Frame);
end;

function KindOf(constref Layout: TTouchpadLayout; PadType: LongInt): LongWord;
begin
  Result := 0;
  { Without a pad type a touchpad with one button is a clickpad (the
    precision touchpad protocol's usual one). }
  if (PadType = PadTypeClickpad) or ((PadType = PadTypeUnknown) and not Layout.Input.Buttons[2].Present) then
    Result := TouchpadClickpad
  else if Layout.Input.Buttons[1].Present then
    Result := TouchpadSeparateButtons;
  if Layout.Input.Fingers[0].Confidence.Present then
    Result := Result or TouchpadReportsConfidence;
  if Layout.Input.Fingers[0].Width.Present then
    Result := Result or TouchpadReportsContactSize;
  if Layout.Input.Fingers[0].Pressure.Present then
    Result := Result or TouchpadReportsPressure;
end;

procedure ReportTouchpad(Touchpad: PTouchpad; constref Layout: TTouchpadLayout; ContactCountMaximum: LongInt;
  Name: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('touchpad');
  DebugWrite(Name);
  DebugWrite(': precision touchpad ');
  DebugWriteDecimal(Touchpad^.Assembler.WidthHundredthsMm div 100);
  DebugWrite(' x ');
  DebugWriteDecimal(Touchpad^.Assembler.HeightHundredthsMm div 100);
  DebugWrite(' mm');
  if Layout.WidthHundredthsMm = 0 then
    DebugWrite(' (size assumed: no physical range)');
  DebugWrite(', X ');
  DebugWriteSignedDecimal(Layout.LogicalMinimumX);
  DebugWrite('-');
  DebugWriteSignedDecimal(Layout.LogicalMaximumX);
  DebugWrite(', Y ');
  DebugWriteSignedDecimal(Layout.LogicalMinimumY);
  DebugWrite('-');
  DebugWriteSignedDecimal(Layout.LogicalMaximumY);
  DebugWrite(', report ');
  DebugWriteDecimal(Layout.Input.ReportId);
  DebugWrite(' with ');
  DebugWriteDecimal(Layout.Input.FingerCount);
  DebugWrite(' fingers');
  if ContactCountMaximum > 0 then
  begin
    DebugWrite(' (');
    DebugWriteDecimal(ContactCountMaximum);
    DebugWrite(' contacts at most');
    if ContactCountMaximum > Layout.Input.FingerCount then
      DebugWrite(', hybrid reports');
    DebugWrite(')');
  end;
  if (Touchpad^.Kind and TouchpadClickpad) <> 0 then
    DebugWrite(', clickpad')
  else if (Touchpad^.Kind and TouchpadSeparateButtons) <> 0 then
    DebugWrite(', buttons');
  if (Touchpad^.Kind and TouchpadReportsConfidence) <> 0 then
    DebugWrite(', confidence');
  if (Touchpad^.Kind and TouchpadReportsContactSize) <> 0 then
    DebugWrite(', contact size');
  if (Touchpad^.Kind and TouchpadReportsPressure) <> 0 then
    DebugWrite(', pressure');
  DebugWriteLine('');
  DebugEndMessage;
end;

function CreateTouchpad(constref Layout: TTouchpadLayout; PadType: LongInt; ContactCountMaximum: LongInt;
  Name: PChar): PTouchpad;
begin
  Result := PTouchpad(AllocateZeroedKernelMemory(SizeOf(TTouchpad)));
  if Result = nil then
    Exit;
  InitializeTouchpadAssembler(Result^.Assembler, Layout);
  Result^.Source := NewInputSource;
  Result^.Kind := KindOf(Layout, PadType);
  ReportTouchpad(Result, Layout, ContactCountMaximum, Name);
end;

end.
