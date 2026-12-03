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
  What a program may change about its window once it is made, and what
  it hears of the window's state.

  Flags (RequestSetWindowFlags): only those of ChangeableWindowFlags -
  above every other window or not, activated or not, on the taskbar or
  not, which title buttons - the frame's own kind staying as made. A
  window that goes above the others or comes back among them is raised
  in its new layer; its frame is drawn again for its buttons; the shell
  hears of it with the next round of its news (it lists the window or
  forgets it).

  Size limits (RequestSetSizeLimits): the smallest and largest its
  client area may be dragged to, in logical units, kept by
  Server.Input's border drags (ResizeLimits gives them in pixels at the
  window's scale, never below the theme's minimum).

  State (EventWindowState): each window's program hears whether it is
  minimized, maximized or neither, and whether it is snapped, whenever
  that changes - by its title buttons, the shell, a snap or the program
  - and once soon after the window is made; TellProgramsWindowStates
  runs with every round of the server's loop and sends only what
  changed.
}
unit Server.WindowSettings;

{$mode objfpc}
{$H+}

interface

uses
  Server.Windows;

procedure SetWindowFlags(Window: TServerWindow; Flags: LongWord);
procedure SetWindowSizeLimits(Window: TServerWindow; MinimumWidth, MinimumHeight, MaximumWidth, MaximumHeight: LongInt);
procedure SetWindowOpacity(Window: TServerWindow; Opacity: LongInt);
{ RequestSetWindowShape: Count rectangles in Section (closed here); 0
  takes the shape away. }
procedure SetWindowShape(Window: TServerWindow; Count: LongInt; Section: Int64; Length: LongInt);
{ The window's client area limits in pixels at its scale: the minimum
  at least the theme's, a maximum of 0 for none. }
procedure ResizeLimits(Window: TServerWindow; out MinimumWidth, MinimumHeight, MaximumWidth, MaximumHeight: LongInt);
{ Tells each window's program its state if it changed. }
procedure TellProgramsWindowStates;

implementation

uses
  SysUtils,
  Sys.Objects,
  Drawing.Rectangles,
  Drawing.Regions,
  Windowing.Protocol,
  Windowing.Theme,
  Server.Composer,
  Server.PictureSections,
  Server.Actions;

procedure SetWindowOpacity(Window: TServerWindow; Opacity: LongInt);
begin
  if Opacity < 0 then
    Opacity := 0;
  if Opacity > 255 then
    Opacity := 255;
  if Window.Opacity = Opacity then
    Exit;
  Window.Opacity := Opacity;
  if Window.Visible then
    DamageWindow(Window);
end;

function LongIntAt(const Data: TBytes; Offset: LongInt): LongInt;
begin
  Result := LongInt(LongWord(Data[Offset]) or (LongWord(Data[Offset + 1]) shl 8) or
    (LongWord(Data[Offset + 2]) shl 16) or (LongWord(Data[Offset + 3]) shl 24));
end;

procedure SetWindowShape(Window: TServerWindow; Count: LongInt; Section: Int64; Length: LongInt);
var
  Data: TBytes;
  Index: LongInt;
  Piece: TRectangle;
begin
  { Drawn again where it was, and where it is now. }
  if Window.Visible then
    DamageWindow(Window);
  Window.HasShape := False;
  ClearRegion(Window.Shape);
  if (Count <= 0) or (Count > MaximumShapeRectangles) then
  begin
    if Section >= 0 then
      CloseHandle(Section);
    Exit;
  end;
  if not ReadSectionBytes(Section, Length, MaximumShapeRectangles * 16, Data) or
     (System.Length(Data) < Count * 16) then
    Exit;
  for Index := 0 to Count - 1 do
  begin
    Piece.Left := LongIntAt(Data, Index * 16);
    Piece.Top := LongIntAt(Data, Index * 16 + 4);
    Piece.Right := LongIntAt(Data, Index * 16 + 8);
    Piece.Bottom := LongIntAt(Data, Index * 16 + 12);
    if not RectangleIsEmpty(Piece) then
      AddRectangleToRegion(Window.Shape, Piece);
  end;
  Window.HasShape := True;
end;

procedure SetWindowFlags(Window: TServerWindow; Flags: LongWord);
var
  Previous: LongWord;
begin
  Previous := Window.Flags;
  Window.Flags := (Window.Flags and not ChangeableWindowFlags) or (Flags and ChangeableWindowFlags);
  if Window.Flags = Previous then
    Exit;
  if ((Window.Flags xor Previous) and WindowTopmost) <> 0 then
    RaiseWindow(Window);
  if Window.Visible then
    DamageWindow(Window);
end;

{ A limit given is never negative. }
function NotNegative(Value: LongInt): LongInt;
begin
  if Value < 0 then
    Result := 0
  else
    Result := Value;
end;

procedure SetWindowSizeLimits(Window: TServerWindow; MinimumWidth, MinimumHeight, MaximumWidth, MaximumHeight: LongInt);
begin
  Window.MinimumClientWidth := NotNegative(MinimumWidth);
  Window.MinimumClientHeight := NotNegative(MinimumHeight);
  Window.MaximumClientWidth := NotNegative(MaximumWidth);
  Window.MaximumClientHeight := NotNegative(MaximumHeight);
end;

procedure ResizeLimits(Window: TServerWindow; out MinimumWidth, MinimumHeight, MaximumWidth, MaximumHeight: LongInt);
begin
  MinimumWidth := WindowMetric(Window, Theme.MinimumWidth);
  MinimumHeight := WindowMetric(Window, Theme.MinimumHeight);
  if WindowMetric(Window, Window.MinimumClientWidth) > MinimumWidth then
    MinimumWidth := WindowMetric(Window, Window.MinimumClientWidth);
  if WindowMetric(Window, Window.MinimumClientHeight) > MinimumHeight then
    MinimumHeight := WindowMetric(Window, Window.MinimumClientHeight);
  MaximumWidth := WindowMetric(Window, Window.MaximumClientWidth);
  MaximumHeight := WindowMetric(Window, Window.MaximumClientHeight);
end;

{ The state as EventWindowState says it, packed: the value in the low
  byte, the flags above. }
function PackedState(Window: TServerWindow): LongInt;
begin
  if Window.Minimized then
    Result := WindowStateMinimized
  else if Window.Maximized then
    Result := WindowStateMaximized
  else
    Result := WindowStateNormal;
  if Window.Snapped then
    Result := Result or (WindowStateSnapped shl 8);
end;

procedure TellProgramsWindowStates;
var
  Index: LongInt;
  Window: TServerWindow;
  State: LongInt;
  Message: TWindowMessage;
begin
  for Index := 0 to WindowCount - 1 do
  begin
    Window := Windows[Index];
    { (Its surface not taken yet: it is still being made.) }
    if Window.Section < 0 then
      Continue;
    State := PackedState(Window);
    if State = Window.ToldProgramState then
      Continue;
    Window.ToldProgramState := State;
    Message := NewMessage(EventWindowState, Window.Id);
    Message.Value := State and $FF;
    Message.Flags := LongWord(State) shr 8;
    SendToProgram(Window, Message);
  end;
end;

end.
