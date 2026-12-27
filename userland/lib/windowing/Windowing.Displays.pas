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
  The displays the display server has, as a program asks about them:
  where each is on the desktop, its size, scale and DPI, its modes; and
  changing a display's scale or mode (as a display's settings would).

  Each call sends a request and waits for its answer (other events that
  arrive meanwhile are kept, Windowing.Connection). The program must be
  connected (ConnectToDisplay).
}
unit Windowing.Displays;

{$mode objfpc}

interface

uses
  Drawing.Rectangles,
  Windowing.WindowGeometry;

type
  TDisplayInformation = record
    { Its size in pixels, its DPI and scale. }
    Width: LongInt;
    Height: LongInt;
    Dpi: LongWord;
    ScalePercent: LongWord;
    { Its place and size on the desktop, in logical units. }
    Left: LongInt;
    Top: LongInt;
    LogicalWidth: LongInt;
    LogicalHeight: LongInt;
    { It turns by itself in tablet mode (it has an accelerometer); its
      rotation is locked; how it is turned (DisplayRotation*). }
    CanRotate: Boolean;
    RotationLocked: Boolean;
    Rotation: LongWord;
  end;

{ What the display numbered Number (0, the first) is like; False if
  there is no such display (or no answer). }
function DescribeDisplay(Number: LongInt; out Information: TDisplayInformation): Boolean;
{ How many displays there are. }
function CountDisplays: LongInt;
{ Asks for a new scale (100 to 400 percent) for a display, and gives
  what it is like then. Remember: the server keeps it for the next time
  it starts (in the system's settings). }
function SetDisplayScale(Number: LongInt; Percent: LongWord; out Information: TDisplayInformation;
  Remember: Boolean = False): Boolean;
{ Asks for one of the display's modes, and gives what it is like then
  (the size it had if the mode was refused). Remember: as for the scale. }
function SetDisplayMode(Number: LongInt; Width, Height: LongInt; out Information: TDisplayInformation;
  Remember: Boolean = False): Boolean;
{ Locks the first display's rotation (it stays as it is turned) or lets
  it follow the device again, and gives what it is like then.
  Remember: as for the scale. }
function SetRotationLock(Locked: Boolean; out Information: TDisplayInformation; Remember: Boolean = False): Boolean;
{ The display's mode numbered Index (from 0, smallest first); False past
  the end. Current: the display has it now. }
function DescribeDisplayMode(Number, Index: LongInt; out Width, Height: LongInt; out Current: Boolean): Boolean;
{ The display's work area: what the shell's taskbar leaves of it (all
  of it without a shell), in logical units of the desktop; False if
  there is no such display. }
function DescribeWorkArea(Number: LongInt; out Left, Top, Width, Height: LongInt): Boolean;
{ Moves a box Width x Height whose top left is (Left, Top), logical
  units, onto the display that point is on (or the nearest): all of it
  if it fits, its top left first. For placing dialogs and pop-ups. }
procedure KeepOnDisplay(var Left, Top: LongInt; Width, Height: LongInt);
{ The work area (DescribeWorkArea) of the display holding the desktop
  point (X, Y), else of the nearest, as a rectangle of the desktop in
  logical units: where a menu opened there must stay. Without an answer,
  the display itself; without displays, everything. }
function WorkAreaAtPoint(X, Y: LongInt): TRectangle;
{ Every display's place on the desktop (logical units), in their
  order: what the monitors of a toolkit are. }
function DisplayRectangles: TDisplayRectangles;
{ The display (its number) holding the desktop point (X, Y), else the
  nearest; and the one a box overlaps most, else the one nearest its
  middle (logical units). 0 if nothing answers. }
function DisplayAtPoint(X, Y: LongInt): LongInt;
function DisplayForArea(Left, Top, Width, Height: LongInt): LongInt;
{ Where the pointer is on the desktop (logical units), whatever window
  it is over, with the buttons (bit N for button N) and modifiers held;
  False if the server did not answer. }
function DescribePointer(out X, Y: LongInt; out Buttons, Modifiers: LongWord): Boolean;
{ The window at (X, Y) of the desktop (logical units), whatever program
  it is: its number (0: none: the desktop's background) and whether it
  is this program's own (WindowById then finds it); False if the server
  did not answer. }
function DescribeWindowAt(X, Y: LongInt; out WindowId: LongWord; out Own: Boolean): Boolean;
{ Moves the pointer to (X, Y) of the desktop (logical units); the server
  refuses while the screen is locked or the pointer is locked. }
procedure SetPointerPosition(X, Y: LongInt);

implementation

uses
  Windowing.Protocol,
  Windowing.Connection;

const
  ReplyTimeout = 5000;

{ Sends Request and takes the EventDisplayDescribed that answers it. }
function AskForDescription(var Request: TWindowMessage; Number: LongInt; out Information: TDisplayInformation): Boolean;
var
  Reply: TWindowMessage;
begin
  FillChar(Information, SizeOf(Information), 0);
  SendRequest(Request, -1);
  if not WaitForEvent(EventDisplayDescribed, ReplyTimeout, Reply) or ((Reply.Flags and DisplayExists) = 0) then
    Exit(False);
  Information.Width := Reply.Width;
  Information.Height := Reply.Height;
  Information.Dpi := LongWord(Reply.Value);
  Information.ScalePercent := Reply.Code;
  Information.Left := Reply.Left;
  Information.Top := Reply.Top;
  Information.LogicalWidth := Reply.SurfaceWidth;
  Information.LogicalHeight := Reply.SurfaceHeight;
  Information.CanRotate := (Reply.Flags and DisplayCanRotate) <> 0;
  Information.RotationLocked := (Reply.Flags and DisplayRotationLocked) <> 0;
  Information.Rotation := Reply.Flags and DisplayRotationMask;
  { The first display's scale is what a new window starts at: taken at
    once, so a window made right after a change (a dialog asking to keep
    it) starts at the new scale, before the server's own word of the
    change (EventScaleChanged for window 0) is read from the queue. }
  if Number = 0 then
  begin
    ScreenWidth := Information.Width;
    ScreenHeight := Information.Height;
    DefaultDpi := Information.Dpi;
    DefaultScale := Information.ScalePercent;
  end;
  Result := True;
end;

function DescribeDisplay(Number: LongInt; out Information: TDisplayInformation): Boolean;
var
  Request: TWindowMessage;
begin
  Request := NewMessage(RequestDescribeDisplay, 0);
  Request.Code := LongWord(Number);
  Result := AskForDescription(Request, Number, Information);
end;

function SetRotationLock(Locked: Boolean; out Information: TDisplayInformation; Remember: Boolean): Boolean;
var
  Request: TWindowMessage;
begin
  Request := NewMessage(RequestSetRotationLock, 0);
  Request.Value := Ord(Locked);
  if Remember then
    Request.Flags := DisplayRemember;
  Result := AskForDescription(Request, 0, Information);
end;

function DescribeWorkArea(Number: LongInt; out Left, Top, Width, Height: LongInt): Boolean;
var
  Request: TWindowMessage;
  Reply: TWindowMessage;
begin
  Left := 0;
  Top := 0;
  Width := 0;
  Height := 0;
  Request := NewMessage(RequestDescribeWorkArea, 0);
  Request.Code := LongWord(Number);
  SendRequest(Request, -1);
  if not WaitForEvent(EventWorkArea, ReplyTimeout, Reply) or ((Reply.Flags and DisplayExists) = 0) then
    Exit(False);
  Left := Reply.Left;
  Top := Reply.Top;
  Width := Reply.Width;
  Height := Reply.Height;
  Result := True;
end;

function CountDisplays: LongInt;
var
  Information: TDisplayInformation;
begin
  Result := 0;
  while DescribeDisplay(Result, Information) do
    Inc(Result);
end;

function DisplayRectangles: TDisplayRectangles;
var
  Information: TDisplayInformation;
begin
  Result := nil;
  while DescribeDisplay(Length(Result), Information) do
    Insert(MakeRectangle(Information.Left, Information.Top, Information.LogicalWidth, Information.LogicalHeight),
      Result, Length(Result));
end;

function DisplayAtPoint(X, Y: LongInt): LongInt;
begin
  Result := DisplayIndexAtPoint(DisplayRectangles, X, Y);
  if Result < 0 then
    Result := 0;
end;

procedure SetPointerPosition(X, Y: LongInt);
var
  Message: TWindowMessage;
begin
  if not IsConnected then
    Exit;
  Message := NewMessage(RequestSetPointerPosition, 0);
  Message.Left := X;
  Message.Top := Y;
  SendRequest(Message, -1);
end;

function DescribePointer(out X, Y: LongInt; out Buttons, Modifiers: LongWord): Boolean;
var
  Message: TWindowMessage;
begin
  X := 0;
  Y := 0;
  Buttons := 0;
  Modifiers := 0;
  Result := False;
  if not IsConnected then
    Exit;
  Message := NewMessage(RequestDescribePointer, 0);
  SendRequest(Message, -1);
  if not WaitForEvent(EventPointerDescribed, ReplyTimeout, Message) then
    Exit;
  X := Message.Left;
  Y := Message.Top;
  Buttons := Message.Code;
  Modifiers := Message.Modifiers;
  Result := True;
end;

function DescribeWindowAt(X, Y: LongInt; out WindowId: LongWord; out Own: Boolean): Boolean;
var
  Message: TWindowMessage;
begin
  WindowId := 0;
  Own := False;
  Result := False;
  if not IsConnected then
    Exit;
  Message := NewMessage(RequestDescribeWindowAt, 0);
  Message.Left := X;
  Message.Top := Y;
  SendRequest(Message, -1);
  if not WaitForEvent(EventWindowAtDescribed, ReplyTimeout, Message) then
    Exit;
  WindowId := Message.Window;
  Own := Message.Value = 1;
  Result := True;
end;

function DisplayForArea(Left, Top, Width, Height: LongInt): LongInt;
begin
  Result := DisplayIndexForArea(DisplayRectangles, MakeRectangle(Left, Top, Width, Height));
  if Result < 0 then
    Result := 0;
end;

function SetDisplayScale(Number: LongInt; Percent: LongWord; out Information: TDisplayInformation;
  Remember: Boolean): Boolean;
var
  Request: TWindowMessage;
begin
  Request := NewMessage(RequestSetScale, 0);
  Request.Code := Percent;
  Request.Value := Number;
  if Remember then
    Request.Flags := DisplayRemember;
  Result := AskForDescription(Request, Number, Information);
end;

function SetDisplayMode(Number: LongInt; Width, Height: LongInt; out Information: TDisplayInformation;
  Remember: Boolean): Boolean;
var
  Request: TWindowMessage;
begin
  Request := NewMessage(RequestSetDisplayMode, 0);
  Request.Code := LongWord(Number);
  Request.Width := Width;
  Request.Height := Height;
  if Remember then
    Request.Flags := DisplayRemember;
  Result := AskForDescription(Request, Number, Information);
end;

function DescribeDisplayMode(Number, Index: LongInt; out Width, Height: LongInt; out Current: Boolean): Boolean;
var
  Request: TWindowMessage;
  Reply: TWindowMessage;
begin
  Width := 0;
  Height := 0;
  Current := False;
  Request := NewMessage(RequestDescribeDisplayMode, 0);
  Request.Code := LongWord(Number);
  Request.Value := Index;
  SendRequest(Request, -1);
  if not WaitForEvent(EventDisplayMode, ReplyTimeout, Reply) or (Reply.Width <= 0) then
    Exit(False);
  Width := Reply.Width;
  Height := Reply.Height;
  Current := (Reply.Flags and DisplayModeCurrent) <> 0;
  Result := True;
end;

{ How far (Left, Top) is from the display, squared (0 on it). }
function DistanceSquared(const Information: TDisplayInformation; Left, Top: LongInt): Int64;
var
  DeltaX: Int64;
  DeltaY: Int64;
begin
  DeltaX := 0;
  DeltaY := 0;
  if Left < Information.Left then
    DeltaX := Information.Left - Left
  else if Left >= Information.Left + Information.LogicalWidth then
    DeltaX := Left - (Information.Left + Information.LogicalWidth) + 1;
  if Top < Information.Top then
    DeltaY := Information.Top - Top
  else if Top >= Information.Top + Information.LogicalHeight then
    DeltaY := Top - (Information.Top + Information.LogicalHeight) + 1;
  Result := DeltaX * DeltaX + DeltaY * DeltaY;
end;

function WorkAreaAtPoint(X, Y: LongInt): TRectangle;
var
  Number: LongInt;
  Left: LongInt;
  Top: LongInt;
  Width: LongInt;
  Height: LongInt;
  Information: TDisplayInformation;
begin
  Number := DisplayAtPoint(X, Y);
  if DescribeWorkArea(Number, Left, Top, Width, Height) and (Width > 0) and (Height > 0) then
    Exit(MakeRectangle(Left, Top, Width, Height));
  if DescribeDisplay(Number, Information) then
    Exit(MakeRectangle(Information.Left, Information.Top, Information.LogicalWidth, Information.LogicalHeight));
  Result := MakeRectangle(-$1000000, -$1000000, $2000000, $2000000);
end;

procedure KeepOnDisplay(var Left, Top: LongInt; Width, Height: LongInt);
var
  Number: LongInt;
  Information: TDisplayInformation;
  Nearest: TDisplayInformation;
  Distance: Int64;
  Best: Int64;
begin
  Best := High(Int64);
  Number := 0;
  while DescribeDisplay(Number, Information) do
  begin
    Distance := DistanceSquared(Information, Left, Top);
    if Distance < Best then
    begin
      Best := Distance;
      Nearest := Information;
    end;
    Inc(Number);
  end;
  if Number = 0 then
    Exit;
  if Left + Width > Nearest.Left + Nearest.LogicalWidth then
    Left := Nearest.Left + Nearest.LogicalWidth - Width;
  if Top + Height > Nearest.Top + Nearest.LogicalHeight then
    Top := Nearest.Top + Nearest.LogicalHeight - Height;
  if Left < Nearest.Left then
    Left := Nearest.Left;
  if Top < Nearest.Top then
    Top := Nearest.Top;
end;

end.
