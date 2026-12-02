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
  What a program's window shows on the shell's taskbar, besides its
  title and icon: a progress bar along its button (a copy, a
  download: normal, paused, stopped by an error, or of unknown length),
  a small overlay picture over the button's corner (a name of the icon
  theme: a status, an unread count), a request for the user's
  attention (the button flashes until the window is activated), and up
  to MaximumThumbnailButtons buttons under the window's thumbnail (a
  media player's previous, play and next), which the window hears as
  TWindow.OnThumbnailButton (Windowing.Windows) when pressed.

  The display server keeps all of it with the window and passes it to
  the shell; without a shell nothing shows, and nothing fails.
}
unit Windowing.TaskbarButtons;

{$mode objfpc}
{$H+}

interface

uses
  Windowing.Protocol;

{ State: TaskbarProgress* (None takes the bar away); Value: how far, 0
  to TaskbarProgressMaximum. }
procedure SetTaskbarProgress(WindowId: LongWord; State: LongWord; Value: LongInt);
{ The same, Done of Total (normal state; Total 0 takes it away). }
procedure SetTaskbarProgressOf(WindowId: LongWord; Done, Total: Int64);
{ IconName: a name of the icon theme ('' takes the overlay away). }
procedure SetTaskbarOverlay(WindowId: LongWord; const IconName: string);
{ Asks for the user's attention (Wanted), or stops asking. }
procedure FlashTaskbarButton(WindowId: LongWord; Wanted: Boolean);
{ The thumbnail button at Place (0 to MaximumThumbnailButtons - 1, from
  the left): Number (not 0) is what OnThumbnailButton gives back. }
procedure SetThumbnailButton(WindowId: LongWord; Place: LongInt; Number: LongWord; const IconName, Tooltip: string;
  Enabled: Boolean);
procedure RemoveThumbnailButton(WindowId: LongWord; Place: LongInt);

implementation

uses
  Windowing.Connection;

procedure SetTaskbarProgress(WindowId: LongWord; State: LongWord; Value: LongInt);
var
  Message: TWindowMessage;
begin
  if not IsConnected or (WindowId = 0) then
    Exit;
  Message := NewMessage(RequestSetTaskbarProgress, WindowId);
  Message.Code := State;
  Message.Value := Value;
  SendRequest(Message, -1);
end;

procedure SetTaskbarProgressOf(WindowId: LongWord; Done, Total: Int64);
begin
  if Total <= 0 then
    SetTaskbarProgress(WindowId, TaskbarProgressNone, 0)
  else
  begin
    if Done > Total then
      Done := Total;
    if Done < 0 then
      Done := 0;
    SetTaskbarProgress(WindowId, TaskbarProgressNormal, LongInt(Done * TaskbarProgressMaximum div Total));
  end;
end;

procedure SetTaskbarOverlay(WindowId: LongWord; const IconName: string);
var
  Message: TWindowMessage;
begin
  if not IsConnected or (WindowId = 0) then
    Exit;
  Message := NewMessage(RequestSetTaskbarOverlay, WindowId);
  if IsValidIconName(IconName) then
    SetMessageText(Message, IconName);
  SendRequest(Message, -1);
end;

procedure FlashTaskbarButton(WindowId: LongWord; Wanted: Boolean);
var
  Message: TWindowMessage;
begin
  if not IsConnected or (WindowId = 0) then
    Exit;
  Message := NewMessage(RequestFlashWindow, WindowId);
  Message.Value := Ord(Wanted);
  SendRequest(Message, -1);
end;

procedure SetThumbnailButton(WindowId: LongWord; Place: LongInt; Number: LongWord; const IconName, Tooltip: string;
  Enabled: Boolean);
var
  Message: TWindowMessage;
begin
  if not IsConnected or (WindowId = 0) or (Place < 0) or (Place >= MaximumThumbnailButtons) then
    Exit;
  Message := NewMessage(RequestSetThumbnailButton, WindowId);
  Message.Code := LongWord(Place);
  Message.Value := LongInt(Number);
  if not Enabled then
    Message.Flags := ThumbnailButtonDisabled;
  SetMessageText(Message, IconName + #9 + Tooltip);
  SendRequest(Message, -1);
end;

procedure RemoveThumbnailButton(WindowId: LongWord; Place: LongInt);
begin
  SetThumbnailButton(WindowId, Place, 0, '', '', True);
end;

end.
