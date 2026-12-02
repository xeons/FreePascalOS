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
  Window thumbnails: another window's client area as a small picture,
  for a taskbar's previews, a window switcher or an overview of the
  virtual desktops. The display server shrinks the window's surface as
  its program last drew it (whatever covers it, minimized or on another
  desktop), so asking again now and then keeps a preview live. A
  program may ask for the windows it may list (Windowing.WindowList),
  the shell for any.
}
unit Windowing.WindowThumbnails;

{$mode objfpc}
{$H+}

interface

uses
  Windowing.WindowIcons;

{ Asks for window WindowId's thumbnail, at most MaximumWidth x
  MaximumHeight pixels, its sides in proportion; False if the server
  did not answer, may not say, or the window has nothing drawn. The
  picture is as window icons' are (TIconPicture: $AARRGGBB, opaque). }
function DescribeWindowThumbnail(WindowId: LongWord; MaximumWidth, MaximumHeight: LongInt;
  out Picture: TIconPicture): Boolean;

implementation

uses
  Abi.SystemCalls,
  Sys.Objects,
  Sys.Time,
  Windowing.Protocol,
  Windowing.Connection;

const
  ReplyTimeout = 5000;
  LargestSide = 4096;

procedure ReadPicture(Section: Int64; Width, Height: LongInt; out Picture: TIconPicture);
var
  Bytes: Pointer;
begin
  Picture.Width := 0;
  Picture.Height := 0;
  Picture.Pixels := nil;
  if Section < 0 then
    Exit;
  if (Width >= 1) and (Height >= 1) and (Width <= LargestSide) and (Height <= LargestSide) then
  begin
    Bytes := MapSection(Section, 0, QWord(Width) * QWord(Height) * 4);
    if Bytes <> nil then
    begin
      Picture.Width := Width;
      Picture.Height := Height;
      SetLength(Picture.Pixels, Width * Height);
      Move(Bytes^, Picture.Pixels[0], Width * Height * 4);
      UnmapSection(Bytes);
    end;
  end;
  CloseHandle(Section);
end;

function DescribeWindowThumbnail(WindowId: LongWord; MaximumWidth, MaximumHeight: LongInt;
  out Picture: TIconPicture): Boolean;
var
  Message: TWindowMessage;
  Section: Int64;
  Deadline: QWord;
  Now: QWord;
begin
  Picture.Width := 0;
  Picture.Height := 0;
  Picture.Pixels := nil;
  Result := False;
  if not IsConnected or (WindowId = 0) then
    Exit;
  Message := NewMessage(RequestDescribeWindowThumbnail, WindowId);
  Message.Width := MaximumWidth;
  Message.Height := MaximumHeight;
  SendRequest(Message, -1);
  Deadline := UptimeMilliseconds + ReplyTimeout;
  repeat
    Now := UptimeMilliseconds;
    if Now >= Deadline then
      Exit;
    if not WaitForEvent(EventWindowThumbnail, Deadline - Now, Message) then
      Exit;
    Section := TakeMessageHandle(Message);
    { An answer about another window came too late for an earlier
      question. }
    if (Message.Window <> 0) and (Message.Window <> WindowId) then
    begin
      if Section >= 0 then
        CloseHandle(Section);
      Continue;
    end;
    ReadPicture(Section, Message.Width, Message.Height, Picture);
    Exit(Picture.Width > 0);
  until False;
end;

end.
