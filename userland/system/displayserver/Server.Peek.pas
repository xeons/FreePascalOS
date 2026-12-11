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
  Peek: a look at one window, or at the bare desktop, through all the
  others. While the pointer rests on a window's thumbnail over the
  taskbar (or on the taskbar's show-desktop button) the shell asks for
  it (RequestPeek): that window is drawn as it is, even if it is
  minimized, and every other window of the programs only as an outline
  of its frame; the desktop and the shell's own windows (the taskbar,
  its pop-ups) are drawn as always. It ends when the shell says so, or
  goes.

  Composing asks DrawPeekedWindow for each window first
  (Server.Composer); nothing else of the server changes, so the windows
  keep their places, states and keyboard.
}
unit Server.Peek;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Canvas,
  Windowing.Protocol,
  Server.Clients,
  Server.Windows;

{ A peek goes on: composing asks DrawPeekedWindow. }
function PeekActive: Boolean;
{ Draws Window as a peek wants it and answers True, or answers False
  for a window drawn as always. }
function DrawPeekedWindow(const Canvas: TCanvas; Window: TServerWindow): Boolean;
{ Carries out RequestPeek (from the shell). }
procedure CarryOutPeekRequest(Client: TClient; const Message: TWindowMessage);
{ The shell went: so does its peek. }
procedure EndPeek;

implementation

uses
  Windowing.Theme,
  Drawing.Rectangles,
  Server.Theme,
  Server.Screen,
  Server.Composer,
  Server.Frames,
  Server.Shell,
  Server.ScreenLock;

var
  Peeking: Boolean;
  { The window shown (0: none, the bare desktop). }
  PeekedWindowId: LongWord;

function PeekActive: Boolean;
begin
  Result := Peeking and not ScreenLocked;
end;

procedure SetPeek(Active: Boolean; WindowId: LongWord);
begin
  if (Peeking = Active) and (PeekedWindowId = WindowId) then
    Exit;
  Peeking := Active;
  PeekedWindowId := WindowId;
  AddDamage(DesktopBounds);
end;

procedure EndPeek;
begin
  SetPeek(False, 0);
end;

procedure CarryOutPeekRequest(Client: TClient; const Message: TWindowMessage);
begin
  if IsShell(Client) then
    SetPeek(Message.Value <> 0, Message.Window);
end;

{ The window peeked at, or one it owns (its dialogs come with it). }
function IsPeekedAt(Window: TServerWindow): Boolean;
var
  Holder: TServerWindow;
begin
  Holder := Window;
  while Holder.OwnerWindow <> nil do
    Holder := Holder.OwnerWindow;
  Result := (PeekedWindowId <> 0) and (Holder.Id = PeekedWindowId);
end;

{ Drawn as always: the desktop windows and the shell's own. }
function IsBackdrop(Window: TServerWindow): Boolean;
begin
  Result := ((Window.Flags and WindowDesktop) <> 0) or IsShell(TClient(Window.Client));
end;

procedure DrawWhole(const Canvas: TCanvas; Window: TServerWindow);
begin
  if IsFramed(Window) then
    DrawFrame(Canvas, Window, Window = ActiveWindow);
  if Window.Surface.Pixels <> nil then
    DrawSurface(Canvas, Window.Surface, MakeRectangle(0, 0, Window.Surface.Width, Window.Surface.Height),
      Window.ClientLeft, Window.ClientTop, HasSurfaceAlpha(Window), 255);
end;

function DrawPeekedWindow(const Canvas: TCanvas; Window: TServerWindow): Boolean;
var
  Frame: TRectangle;
begin
  Result := False;
  if not PeekActive or IsBackdrop(Window) or not WindowUsable(Window) then
    Exit;
  Result := True;
  if IsPeekedAt(Window) then
  begin
    { A minimized window shows too (hidden ones it owns stay hidden). }
    if Window.Visible or Window.Minimized then
      DrawWhole(Canvas, Window);
    Exit;
  end;
  if not Window.Visible then
    Exit;
  Frame := FrameRectangle(Window);
  DrawRectangleOutline(Canvas, Frame, Theme.DragOutlineDark);
  DrawRectangleOutline(Canvas, InflateRectangle(Frame, -1), Theme.DragOutlineLight);
end;

end.
