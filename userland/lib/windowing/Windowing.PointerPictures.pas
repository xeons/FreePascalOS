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
  Pointer shapes of a program's own pictures: CreatePointerPicture gives
  the server a picture (up to MaximumPointerPictureSide across) and its
  hotspot, and gets back a shape number (PointerCustomFirst or more)
  the program's windows and controls use as any Pointer* (SetPointerShape,
  TControl.PointerShape). It is drawn as given at every scale, so a
  program gives the size it wants for its window's display. It lasts
  until DestroyPointerPicture or the program ends.
}
unit Windowing.PointerPictures;

{$mode objfpc}
{$H+}

interface

uses
  Windowing.WindowIcons;

{ The new shape; 0 if the server refused the picture (too large,
  empty, or too many shapes) or did not answer. }
function CreatePointerPicture(const Picture: TIconPicture; HotspotX, HotspotY: LongInt): LongWord;
procedure DestroyPointerPicture(Shape: LongWord);

implementation

uses
  SysUtils,
  Windowing.Protocol,
  Windowing.Connection,
  Windowing.SectionRequests;

const
  ReplyTimeout = 5000;

function CreatePointerPicture(const Picture: TIconPicture; HotspotX, HotspotY: LongInt): LongWord;
var
  Message: TWindowMessage;
begin
  Result := 0;
  if (Picture.Width > MaximumPointerPictureSide) or (Picture.Height > MaximumPointerPictureSide) then
    Exit;
  Message := NewMessage(RequestCreatePointerPicture, 0);
  Message.Left := HotspotX;
  Message.Top := HotspotY;
  if not SendRequestWithBytes(Message, EncodeBgraPicture(Picture)) then
    Exit;
  if WaitForEvent(EventPointerPictureCreated, ReplyTimeout, Message) then
    Result := Message.Code;
end;

procedure DestroyPointerPicture(Shape: LongWord);
var
  Message: TWindowMessage;
begin
  if not IsConnected or (Shape < PointerCustomFirst) then
    Exit;
  Message := NewMessage(RequestDestroyPointerPicture, 0);
  Message.Code := Shape;
  SendRequest(Message, -1);
end;

end.
