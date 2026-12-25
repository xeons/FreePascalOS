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
  Input: the keyboards and pointing devices (/dev/events).

  The pointer moves the arrow, and goes to the window under it (pointer
  events in its surface's pixels) or, while a window has captured it, to
  that window. Pressing a button on a window activates it; on its frame
  it starts dragging: the title bar moves the window as the pointer
  goes, a border or corner shows an outline of the new size and asks
  the program for it when the button is let go, and the title buttons
  act when let go over them (close asks the program, maximize toggles,
  minimize hides the window as minimized: Server.WindowStates). The title button under the pointer looks hot, and
  pressed while held (Server.TitleButtons); a double click on a title
  bar maximizes the window or restores it, one on its top or bottom
  border stretches it to the work area's height (Server.DoubleClicks). A
  window dropped on another screen takes its scale. Keys go to the
  active window, but for the shell's keys for the whole desktop
  (Server.Hotkeys); Alt+F4 asks it to close. Pointer events carry the
  modifiers held (as the last key event said), so a program can tell a
  Ctrl+click or a Shift+click.

  While a program's drag of data goes on (Server.DataDrag) the pointer,
  its button 1 and the keys are the drag's: no window hears them.

  A mouse's motion goes through its settings (speed, acceleration) and
  its buttons may be swapped (left-handed: Server.MouseSettings). The
  pointer's shape follows what it is over (RefreshPointerShape:
  Server.PointerAreas), and a resize arrow stays while a border is
  dragged.

  While the screen is locked (Server.ScreenLock) only the lock screen's
  windows are under the pointer, capture it or get keys; the shell's
  keys are swallowed and Alt+F4 does nothing.

  A disabled window (the owner of a modal dialog) gets nothing: the
  pointer over it is over no window, and pressing a button on it (its
  frame too) brings its dialog forward instead (ActivateWindow).
}
unit Server.Input;

{$mode objfpc}
{$H+}

interface

uses
  Windowing.TouchpadOptions,
  Server.Windows;

var
  InputHandle: Int64;

{ ErrorNone or an error code. }
function OpenInput: LongInt;
procedure CloseInput;
{ Reads what has arrived and acts on it (call when the handle is
  signaled). }
procedure ProcessInput;
procedure SetPointerCapture(Window: TServerWindow; Capture: Boolean);
{ RequestSetPointerLock: the pointer locked to Window (active, usable)
  or let go; the window hears EventPointerLock either way. }
procedure SetPointerLock(Window: TServerWindow; Lock: Boolean);
{ The window is going: no hover, capture or drag refers to it. }
procedure ForgetWindowInInput(Window: TServerWindow);
{ Ends a drag of a frame, if one goes on (the scale changed). }
procedure CancelDrag;
{ Ends any drag, capture and hover (the screen was locked or unlocked). }
procedure ReleasePointer;
{ Gives the pointer the shape for where it is now (call before
  composing: windows may have moved or changed their shapes). }
procedure RefreshPointerShape;
{ For a drag of data (Server.DataDrag): whether button 1 is held, the
  keyboard's modifiers, and the pointer let go by whatever window had
  captured it or was under it. }
function LeftButtonHeld: Boolean;
function CurrentKeyboardModifiers: LongWord;
procedure ReleasePointerForDrag;
{ RequestDescribePointer: where the pointer is, the buttons and keys
  held, told to Client (a TClient). }
procedure DescribePointerTo(Client: TObject);
{ RequestDescribeWindowAt: the window at (Left, Top), logical units of
  the desktop, and whether it is Client's (a TClient), told to Client. }
procedure DescribeWindowAtTo(Client: TObject; Left, Top: LongInt);
{ RequestSetPointerPosition from Client (a TClient): the pointer to
  (Left, Top), logical units of the desktop. }
procedure SetPointerPositionFor(Client: TObject; Left, Top: LongInt);
{ The touchpad's timers (taps waiting, kinetic scrolling): call every
  turn of the loop; Server.Touchpad's TouchpadWaitTime says when. }
procedure StepTouchpadTimers;
{ The touchpad's settings changed (RequestSetTouchpadSettings, the
  settings followed). }
procedure ApplyTouchpadSettings(const Settings: TTouchpadSettings);

implementation

uses
  Server.FrameStatistics,
  Windowing.Theme,
  Abi.SystemCalls,
  Sys.Kernel,
  Sys.Errors,
  Drawing.Rectangles,
  Windowing.Protocol,
  Server.Theme,
  Server.Screen,
  Server.Cursor,
  Server.Frames,
  Server.Composer,
  Server.Actions,
  Server.Scale,
  Server.MouseSettings,
  Server.TitleButtons,
  Server.DoubleClicks,
  Server.PointerAreas,
  Server.WindowStates,
  Server.WindowMoves,
  Server.Hotkeys,
  Server.DataDrag,
  Server.Snapping,
  Server.SnapGeometry,
  Server.Shaking,
  Server.Shell,
  Server.WindowSettings,
  Windowing.WindowGeometry,
  Server.Desktop,
  Server.Clients,
  Server.ScreenLock,
  Server.KeyboardSettings,
  Server.TouchpadTypes,
  Server.TouchpadShortcuts,
  Server.Touchpad,
  Sys.Time,
  Server.AutoRotation,
  Server.RememberedSettings;

const
  EventsPath: PChar = '/dev/events';
  ScanF4 = $3E;
  ScanSpace = $39;
  { Logical units the pointer goes before a maximized or snapped window
    dragged by its title bar takes back its size. }
  UnsnapDistance = 6;

type
  TDrag = (DragNone, DragMove, DragResize, DragButton);

var
  Captured: TServerWindow;
  Hovered: TServerWindow;
  ButtonsHeld: LongWord;
  { Shift, Ctrl, Alt and the locks, from the newest key event. }
  KeyboardModifiers: LongWord;
  Drag: TDrag;
  DragWindow: TServerWindow;
  DragArea: THitArea;
  { Where the pointer was against the window when the drag started. }
  DragStartX: LongInt;
  DragStartY: LongInt;
  DragStartBounds: TRectangle;
  { A maximized or snapped window's title bar is dragged: it takes back
    its size once the pointer has gone far enough. }
  DragUnsnaps: Boolean;
  { The window the pointer is locked to (nil: none), and where the
    pointer stays meanwhile. }
  Locked: TServerWindow;
  LockedX: LongInt;
  LockedY: LongInt;

function OpenInput: LongInt;
begin
  InputHandle := KernelOpen(EventsPath, OpenRead);
  if InputHandle < 0 then
    Exit(ErrorCodeOf(InputHandle));
  Result := ErrorNone;
end;

procedure CloseInput;
begin
  if InputHandle >= 0 then
    KernelClose(InputHandle);
  InputHandle := -1;
end;

procedure SetPointerCapture(Window: TServerWindow; Capture: Boolean);
begin
  if Capture then
  begin
    if WindowUsable(Window) then
      Captured := Window;
  end
  else if Captured = Window then
    Captured := nil;
end;

procedure TellPointerLock(Window: TServerWindow; IsLocked: Boolean);
var
  Message: TWindowMessage;
begin
  Message := NewMessage(EventPointerLock, Window.Id);
  Message.Value := Ord(IsLocked);
  SendToProgram(Window, Message);
end;

{ Ends the lock; Tell: the window hears it (not when it is going). }
procedure EndPointerLock(Tell: Boolean);
var
  Window: TServerWindow;
begin
  Window := Locked;
  if Window = nil then
    Exit;
  Locked := nil;
  PointerHidden := False;
  if Captured = Window then
    Captured := nil;
  if Tell then
    TellPointerLock(Window, False);
end;

procedure SetPointerLock(Window: TServerWindow; Lock: Boolean);
begin
  if not Lock then
  begin
    if Locked = Window then
      EndPointerLock(True);
    Exit;
  end;
  if (Window <> ActiveWindow) or not Window.Visible or not WindowUsable(Window) or ScreenLocked or
    (Drag <> DragNone) or DataDragActive then
  begin
    TellPointerLock(Window, False);
    Exit;
  end;
  if (Locked <> nil) and (Locked <> Window) then
    EndPointerLock(True);
  Locked := Window;
  LockedX := PointerX;
  LockedY := PointerY;
  Captured := Window;
  PointerHidden := True;
  TellPointerLock(Window, True);
end;

{ The lock ends when its window is no longer the active, shown one. }
function PointerLockHolds: Boolean;
begin
  if Locked = nil then
    Exit(False);
  if (Locked <> ActiveWindow) or not Locked.Visible or not WindowUsable(Locked) or ScreenLocked then
  begin
    EndPointerLock(True);
    Exit(False);
  end;
  Result := True;
end;

{ The motion of a locked pointer: the pointer stays, the window hears it. }
procedure SendLockedMotion(DeltaX, DeltaY: LongInt);
var
  Message: TWindowMessage;
begin
  PointerX := LockedX;
  PointerY := LockedY;
  if (DeltaX = 0) and (DeltaY = 0) then
    Exit;
  Message := NewMessage(EventPointerMove, Locked.Id);
  Message.Left := PointerX - Locked.ClientLeft;
  Message.Top := PointerY - Locked.ClientTop;
  Message.Width := DeltaX;
  Message.Height := DeltaY;
  Message.Code := ButtonsHeld;
  Message.Flags := PointerMoveLocked;
  Message.Modifiers := KeyboardModifiers;
  SendToProgram(Locked, Message);
end;

function LeftButtonHeld: Boolean;
begin
  Result := (ButtonsHeld and (LongWord(1) shl ButtonLeft)) <> 0;
end;

procedure DescribePointerTo(Client: TObject);
var
  Message: TWindowMessage;
  Left: LongInt;
  Top: LongInt;
begin
  Message := NewMessage(EventPointerDescribed, 0);
  DesktopToLogical(PointerX, PointerY, Left, Top);
  Message.Left := Left;
  Message.Top := Top;
  Message.Code := ButtonsHeld;
  Message.Modifiers := KeyboardModifiers;
  SendToClient(TClient(Client), Message);
end;

procedure DescribeWindowAtTo(Client: TObject; Left, Top: LongInt);
var
  Message: TWindowMessage;
  X, Y: LongInt;
  Found: TServerWindow;
begin
  LogicalToDesktop(Left, Top, X, Y);
  Found := WindowAt(X, Y);
  if Found <> nil then
  begin
    Message := NewMessage(EventWindowAtDescribed, Found.Id);
    Message.Value := Ord(Found.Client = Client);
  end
  else
  begin
    Message := NewMessage(EventWindowAtDescribed, 0);
    Message.Value := 0;
  end;
  SendToClient(TClient(Client), Message);
end;

function CurrentKeyboardModifiers: LongWord;
begin
  Result := KeyboardModifiers;
end;

procedure CancelDrag;
begin
  DragWindow := nil;
  Drag := DragNone;
  TrackTitleButton(nil, HitNothing, False);
  if OutlineVisible then
  begin
    AddDamage(Outline);
    OutlineVisible := False;
  end;
end;

procedure SendPointerEvent(Window: TServerWindow; Kind: LongWord; Code: LongWord; Value: LongInt); forward;

procedure ReleasePointer;
begin
  EndPointerLock(True);
  CancelDrag;
  CancelDataDrag;
  Captured := nil;
  if Hovered <> nil then
    SendPointerEvent(Hovered, EventPointerLeave, 0, 0);
  Hovered := nil;
end;

procedure ForgetWindowInInput(Window: TServerWindow);
begin
  if Locked = Window then
    EndPointerLock(False);
  if Captured = Window then
    Captured := nil;
  if Hovered = Window then
    Hovered := nil;
  if DragWindow = Window then
    CancelDrag;
  ForgetWindowInTitleButtons(Window);
  ForgetWindowInDoubleClicks(Window);
  ForgetWindowInDataDrag(Window);
end;

procedure SendPointerEvent(Window: TServerWindow; Kind: LongWord; Code: LongWord; Value: LongInt);
var
  Message: TWindowMessage;
begin
  Message := NewMessage(Kind, Window.Id);
  Message.Left := PointerX - Window.ClientLeft;
  Message.Top := PointerY - Window.ClientTop;
  Message.Code := Code;
  Message.Value := Value;
  Message.Modifiers := KeyboardModifiers;
  SendToProgram(Window, Message);
end;

procedure ReleasePointerForDrag;
begin
  Captured := nil;
  if Hovered <> nil then
    SendPointerEvent(Hovered, EventPointerLeave, 0, 0);
  Hovered := nil;
end;

{ The window whose client area the pointer is over (or the captor). }
function PointerTarget: TServerWindow;
begin
  if Captured <> nil then
    Result := Captured
  else
  begin
    Result := WindowAt(PointerX, PointerY);
    if (Result <> nil) and (HitTest(Result, PointerX, PointerY) <> HitClient) then
      Result := nil;
  end;
  if (Result <> nil) and Result.Disabled then
    Result := nil;
end;

{ --- Dragging frames ------------------------------------------------------------ }

{ The client area a resize drag would give, kept to the minimum size. }
function ResizedBounds: TRectangle;
var
  DeltaX: LongInt;
  DeltaY: LongInt;
  MinimumWidth: LongInt;
  MinimumHeight: LongInt;
  MaximumWidth: LongInt;
  MaximumHeight: LongInt;
begin
  Result := DragStartBounds;
  DeltaX := PointerX - DragStartX;
  DeltaY := PointerY - DragStartY;
  if DragArea in [HitLeft, HitTopLeft, HitBottomLeft] then
    Result.Left := Result.Left + DeltaX;
  if DragArea in [HitRight, HitTopRight, HitBottomRight] then
    Result.Right := Result.Right + DeltaX;
  if DragArea in [HitTop, HitTopLeft, HitTopRight] then
    Result.Top := Result.Top + DeltaY;
  if DragArea in [HitBottom, HitBottomLeft, HitBottomRight] then
    Result.Bottom := Result.Bottom + DeltaY;
  ResizeLimits(DragWindow, MinimumWidth, MinimumHeight, MaximumWidth, MaximumHeight);
  ConstrainSpan(Result.Left, Result.Right, DragArea in [HitLeft, HitTopLeft, HitBottomLeft], MinimumWidth,
    MaximumWidth);
  ConstrainSpan(Result.Top, Result.Bottom, DragArea in [HitTop, HitTopLeft, HitTopRight], MinimumHeight,
    MaximumHeight);
end;

{ The outline: the frame around the client area Bounds. }
procedure ShowOutline(const Bounds: TRectangle);
var
  Border: LongInt;
begin
  if OutlineVisible then
    AddDamage(Outline);
  Border := WindowMetric(DragWindow, Theme.BorderWidth);
  Outline := Bounds;
  Outline.Left := Outline.Left - Border;
  Outline.Right := Outline.Right + Border;
  Outline.Bottom := Outline.Bottom + Border;
  Outline.Top := Outline.Top - Border - WindowMetric(DragWindow, Theme.TitleHeight);
  OutlineVisible := True;
  AddDamage(Outline);
end;

procedure StartDrag(Window: TServerWindow; Area: THitArea);
begin
  DragWindow := Window;
  DragArea := Area;
  DragStartX := PointerX;
  DragStartY := PointerY;
  DragStartBounds := ClientRectangle(Window);
  DragUnsnaps := False;
  case Area of
    HitTitle:
      begin
        Drag := DragMove;
        DragUnsnaps := (Window.Maximized or Window.Snapped) and ((Window.Flags and WindowResizable) <> 0);
        if Window.Maximized and not DragUnsnaps then
          Drag := DragNone;
        StartShakeWatch(Window, PointerX);
      end;
    HitClose, HitMaximize, HitMinimize:
      begin
        Drag := DragButton;
        TrackTitleButton(Window, Area, True);
      end;
    HitLeft, HitRight, HitTop, HitBottom, HitTopLeft, HitTopRight, HitBottomLeft, HitBottomRight:
      begin
        Drag := DragResize;
        ShowOutline(DragStartBounds);
      end;
  else
    Drag := DragNone;
  end;
end;

procedure FinishDrag;
var
  Window: TServerWindow;
  Message: TWindowMessage;
begin
  Window := DragWindow;
  TrackTitleButton(nil, HitNothing, False);
  case Drag of
    DragMove:
      { A maximized or snapped window that never moved is left as it
        is. }
      if not DragUnsnaps then
      begin
        ReportMoveChecks;
        { Let go at an edge of the desktop: it snaps. }
        FinishSnapDrag(Window, PointerX, PointerY);
        { Dropped on another screen: it takes that screen's scale. }
        SettleWindowOnScreen(Window);
      end;
    DragResize:
      begin
        AddDamage(Outline);
        OutlineVisible := False;
        { The top border let go at the top of the display: the whole
          height of the work area. }
        if not ((DragArea = HitTop) and FinishBorderSnap(Window, PointerY)) then
          RequestResize(Window, ResizedBounds);
        SettleWindowOnScreen(Window);
      end;
    DragButton:
      if HitTest(Window, PointerX, PointerY) = DragArea then
        case DragArea of
          HitClose:
            AskToClose(Window);
          HitMaximize:
            ToggleMaximized(Window);
          HitMinimize:
            MinimizeWindow(Window);
        end;
  end;
  Drag := DragNone;
  DragWindow := nil;
end;

{ --- Looks and shapes under the pointer --------------------------------------------- }

{ The title button under the pointer is hot (none while the pointer is
  captured or a frame is dragged); the one held is pressed while the
  pointer is over it. }
procedure TrackButtonUnderPointer;
var
  Window: TServerWindow;
begin
  if Drag = DragButton then
  begin
    if HitTest(DragWindow, PointerX, PointerY) = DragArea then
      TrackTitleButton(DragWindow, DragArea, True)
    else
      TrackTitleButton(nil, HitNothing, False);
    Exit;
  end;
  Window := nil;
  if (Drag = DragNone) and (Captured = nil) then
    Window := WindowAt(PointerX, PointerY);
  if (Window = nil) or Window.Disabled then
    TrackTitleButton(nil, HitNothing, False)
  else
    TrackTitleButton(Window, HitTest(Window, PointerX, PointerY), False);
end;

function PointerShapeHere: LongWord;
var
  Window: TServerWindow;
  Area: THitArea;
begin
  if DataDragActive then
    Exit(PointerArrow);
  case Drag of
    DragResize:
      Exit(FramePointerShape(DragArea));
    DragMove, DragButton:
      Exit(PointerArrow);
  end;
  Result := PointerArrow;
  Window := Captured;
  if Window = nil then
    Window := WindowAt(PointerX, PointerY);
  if (Window = nil) or Window.Disabled then
    Exit;
  Area := HitTest(Window, PointerX, PointerY);
  if Area = HitClient then
    Result := ClientPointerShape(Window, PointerX - Window.ClientLeft, PointerY - Window.ClientTop)
  else if Window <> Captured then
    Result := FramePointerShape(Area);
end;

procedure RefreshPointerShape;
var
  Shape: LongWord;
begin
  Shape := PointerShapeHere;
  if Shape = CursorShape then
    Exit;
  { Shown by Server.PointerPresenting: nothing to compose. }
  SetCursorShape(Shape);
end;

{ --- Events ---------------------------------------------------------------------- }

{ The pointer itself is shown after the events (Server.PointerPresenting). }
procedure PointerMoved;
var
  Target: TServerWindow;
begin
  if DataDragActive then
  begin
    DataDragPointerMoved(KeyboardModifiers);
    Exit;
  end;
  TrackButtonUnderPointer;
  case Drag of
    DragMove:
      begin
        if DragUnsnaps then
        begin
          if (Abs(PointerX - DragStartX) < WindowMetric(DragWindow, UnsnapDistance)) and
             (Abs(PointerY - DragStartY) < WindowMetric(DragWindow, UnsnapDistance)) then
            Exit;
          DragUnsnaps := False;
          DragStartBounds := UnsnapForDrag(DragWindow, PointerX);
          DragStartX := PointerX;
          DragStartY := PointerY;
        end;
        MoveWindowTo(DragWindow, DragStartBounds.Left + PointerX - DragStartX,
          DragStartBounds.Top + PointerY - DragStartY);
        ShowSnapPreview(DragWindow, PointerX, PointerY);
        NoteDragForShake(DragWindow, PointerX);
        Exit;
      end;
    DragResize:
      begin
        ShowOutline(ResizedBounds);
        Exit;
      end;
    DragButton:
      Exit;
  end;
  Target := PointerTarget;
  if (Hovered <> nil) and (Hovered <> Target) then
    SendPointerEvent(Hovered, EventPointerLeave, 0, 0);
  Hovered := Target;
  if Target <> nil then
    SendPointerEvent(Target, EventPointerMove, ButtonsHeld, 0);
end;

procedure ButtonChanged(Button: LongWord; Pressed: Boolean; Time: QWord);
var
  Window: TServerWindow;
  Area: THitArea;
begin
  Button := ButtonActingAs(Button);
  if Pressed then
    ButtonsHeld := ButtonsHeld or (LongWord(1) shl Button)
  else
    ButtonsHeld := ButtonsHeld and not (LongWord(1) shl Button);
  if DataDragActive then
  begin
    if not Pressed and (Button = ButtonLeft) then
      FinishDataDrag(KeyboardModifiers);
    Exit;
  end;
  if Drag <> DragNone then
  begin
    if not Pressed and (Button = ButtonLeft) then
    begin
      FinishDrag;
      TrackButtonUnderPointer;
    end;
    Exit;
  end;
  if Captured <> nil then
  begin
    if not Captured.Disabled then
      SendPointerEvent(Captured, EventPointerButton, Button, Ord(Pressed));
    Exit;
  end;
  Window := WindowAt(PointerX, PointerY);
  if Window = nil then
    Exit;
  if Window.Disabled then
  begin
    { Its dialog comes forward instead; it is not moved or resized. }
    if Pressed then
      ActivateWindow(Window);
    Exit;
  end;
  Area := HitTest(Window, PointerX, PointerY);
  if Pressed then
    ActivateWindow(Window);
  if Area = HitClient then
  begin
    if Pressed then
      TitlePressIsDoubleClick(nil, PointerX, PointerY, Time);
    SendPointerEvent(Window, EventPointerButton, Button, Ord(Pressed));
    Exit;
  end;
  { A right click on the title bar: the shell shows the window's menu. }
  if Pressed and (Button = ButtonRight) and (Area = HitTitle) then
  begin
    TellShellWindowMenu(Window, PointerX, PointerY);
    Exit;
  end;
  if not Pressed or (Button <> ButtonLeft) then
    Exit;
  if Area in [HitTop, HitBottom] then
  begin
    { A double click on the top or bottom border stretches the window to
      the work area's height. }
    if FramePressIsDoubleClick(Window, Ord(Area), PointerX, PointerY, Time) and
       ((Window.Flags and WindowResizable) <> 0) and not Window.Maximized then
      SnapWindow(Window, SnapVertical)
    else
      StartDrag(Window, Area);
  end
  else if Area <> HitTitle then
  begin
    TitlePressIsDoubleClick(nil, PointerX, PointerY, Time);
    StartDrag(Window, Area);
  end
  else if TitlePressIsDoubleClick(Window, PointerX, PointerY, Time) and
     ((Window.Flags and WindowResizable) <> 0) then
    ToggleMaximized(Window)
  else
    StartDrag(Window, Area);
end;

{ The window a key goes to: the active one, unless a pop-up holds the
  pointer for a window that is never active (the taskbar's Start menu
  and other menus): then that window, which gives the key to its
  pop-up, so the menu can be used from the keyboard (Escape closes it). }
function KeyboardTarget: TServerWindow;
var
  Owner: TServerWindow;
begin
  Result := ActiveWindow;
  if Captured = nil then
    Exit;
  Owner := Captured.OwnerWindow;
  if (Owner <> nil) and Owner.Visible and not Owner.Disabled and ((Owner.Flags and WindowNoActivate) <> 0) then
    Result := Owner;
end;

{ Keys that only change the modifiers (Shift, Ctrl, Alt, Super): not
  typing, for the touchpad (Ctrl and a click is no typing). }
function IsModifierKey(Code: LongWord): Boolean;
begin
  case Code and not KeyCodeExtended of
    $1D, $2A, $36, $38, $5B, $5C, $3A, $45, $46: Result := True;
  else
    Result := False;
  end;
end;

procedure KeyChanged(const Event: TAbiInputEvent);
var
  Message: TWindowMessage;
  Target: TServerWindow;
begin
  if (Event.Value <> 0) and not IsModifierKey(Event.Code) then
    NoteKeyTyped(Event.Time);
  { Kept whichever window has the keyboard, for the pointer's events. }
  KeyboardModifiers := Event.Modifiers;
  if DataDragActive then
  begin
    DataDragKey(Event.Code, Event.Value <> 0, KeyboardModifiers);
    Exit;
  end;
  { The rotate-lock key (a convertible's: intel-vbtn's) locks or frees
    the screen's rotation, kept for the next start. }
  if Event.Code = KeyCodeRotateLock then
  begin
    if Event.Value <> 0 then
    begin
      ToggleRotationLock;
      RememberRotationLock;
    end;
    Exit;
  end;
  { The shell's keys for the whole desktop come first, whatever window
    is active (Server.Hotkeys). }
  if TakeHotkeyEvent(Event) then
    Exit;
  Target := KeyboardTarget;
  if (Target = nil) or Target.Disabled or not WindowUsable(Target) then
    Exit;
  { Alt+F4 closes the active window (not the taskbar under its menu). }
  if (Target = ActiveWindow) and (Event.Code = ScanF4) and (Event.Value <> 0) and
     ((Event.Modifiers and ModifierAlt) <> 0) then
  begin
    { The lock screen is not closed. }
    if ScreenLocked then
      Exit;
    AskToClose(ActiveWindow);
    Exit;
  end;
  { Alt+Space: the active window's menu, from the shell, below the left
    of its title bar. }
  if (Target = ActiveWindow) and (Event.Code = ScanSpace) and (Event.Value <> 0) and
     ((Event.Modifiers and ModifierAlt) <> 0) and IsTopLevelWindow(ActiveWindow) and ShellRuns then
  begin
    if not ScreenLocked then
      TellShellWindowMenu(ActiveWindow, FrameRectangle(ActiveWindow).Left, ActiveWindow.ClientTop);
    Exit;
  end;
  Message := NewMessage(EventKey, Target.Id);
  Message.Code := Event.Code;
  Message.Value := Event.Value;
  Message.Character := Event.Character;
  Message.Modifiers := Event.Modifiers;
  SendToProgram(Target, Message);
end;

{ Axis: the input event's code, 0 the wheel itself, 1 a tilt or a
  sideways scroll (WheelVertical, WheelHorizontal). }
procedure WheelTurned(Steps: LongInt; Axis: LongWord);
var
  Target: TServerWindow;
begin
  Target := PointerTarget;
  if Target = nil then
    Exit;
  if Axis <> WheelHorizontal then
    Axis := WheelVertical;
  SendPointerEvent(Target, EventWheel, Axis, Steps);
end;

{ --- The touchpad's actions ----------------------------------------------------------- }

var
  { What is left below a pixel, and below a wheel step, for the next
    action (1/256 pixel, 1/WheelUnit step). }
  TouchpadRemainderX: LongInt;
  TouchpadRemainderY: LongInt;
  TouchpadWheelVertical: LongInt;
  TouchpadWheelHorizontal: LongInt;
  SwipeKeys: TSwipeKeysState;

{ Amount (in 1/Whole) plus what was left: the whole units, the rest
  kept. }
function TakeWhole(var Remainder: LongInt; Amount, Whole: LongInt): LongInt;
begin
  Remainder := Remainder + Amount;
  Result := Remainder div Whole;
  Remainder := Remainder - Result * Whole;
end;

procedure TouchpadMove(DeltaX, DeltaY: LongInt);
var
  PixelsX: LongInt;
  PixelsY: LongInt;
begin
  { The engine's movement is in pixels at 100%: a finger crosses as
    much of a scaled screen as of an unscaled one (5 pixels a millimetre
    at 100% are 10 at 200%). }
  DeltaX := LongInt((Int64(DeltaX) * PointerScreenScalePercent) div 100);
  DeltaY := LongInt((Int64(DeltaY) * PointerScreenScalePercent) div 100);
  PixelsX := TakeWhole(TouchpadRemainderX, DeltaX, 256);
  PixelsY := TakeWhole(TouchpadRemainderY, DeltaY, 256);
  if (PixelsX = 0) and (PixelsY = 0) then
    Exit;
  if PointerLockHolds then
  begin
    SendLockedMotion(PixelsX, PixelsY);
    Exit;
  end;
  MovePointerBy(PixelsX, PixelsY);
  PointerMoved;
end;

procedure TouchpadScroll(Vertical: Boolean; Amount: LongInt);
var
  Steps: LongInt;
begin
  if Vertical then
  begin
    Steps := TakeWhole(TouchpadWheelVertical, Amount, WheelUnit);
    if Steps <> 0 then
      WheelTurned(Steps, WheelVertical);
  end
  else
  begin
    Steps := TakeWhole(TouchpadWheelHorizontal, Amount, WheelUnit);
    if Steps <> 0 then
      WheelTurned(Steps, WheelHorizontal);
  end;
end;

{ A pinch: Ctrl and the wheel, as programs zoom with. }
procedure TouchpadZoom(Steps: LongInt);
var
  Held: LongWord;
begin
  Held := KeyboardModifiers;
  KeyboardModifiers := KeyboardModifiers or ModifierControl;
  WheelTurned(Steps, WheelVertical);
  KeyboardModifiers := Held;
end;

procedure TouchpadSwipe(constref Action: TTouchpadAction);
var
  Keys: TSyntheticKeys;
  Index: Integer;
  Event: TAbiInputEvent;
  Held: LongWord;
begin
  KeysForSwipe(Action, SwipeSettingFor(Action.Fingers), SwipeKeys, Keys);
  Held := KeyboardModifiers;
  for Index := 0 to Keys.Count - 1 do
  begin
    FillChar(Event, SizeOf(Event), 0);
    Event.Kind := InputEventKey;
    Event.Code := Keys.Items[Index].Code;
    Event.Value := Ord(Keys.Items[Index].Pressed);
    Event.Modifiers := Keys.Items[Index].Modifiers;
    KeyChanged(Event);
  end;
  KeyboardModifiers := Held;
end;

{ Time: the input's (milliseconds since start), for double clicks. }
procedure ApplyTouchpadActions(const Actions: TTouchpadActions; Time: QWord);
var
  Index: Integer;
  Action: ^TTouchpadAction;
begin
  for Index := 0 to Actions.Count - 1 do
  begin
    Action := @Actions.Items[Index];
    case Action^.Kind of
      ActionMove: TouchpadMove(Action^.DeltaX, Action^.DeltaY);
      ActionButton: ButtonChanged(Action^.Button, Action^.Pressed, Time);
      ActionScroll: TouchpadScroll(Action^.Vertical, Action^.Amount);
      ActionZoom: TouchpadZoom(Action^.Amount);
      ActionSwipeBegin, ActionSwipeStep, ActionSwipeEnd: TouchpadSwipe(Action^);
    end;
  end;
end;

procedure StepTouchpadTimers;
var
  Actions: TTouchpadActions;
begin
  ClearActions(Actions);
  StepTouchpad(Actions);
  ApplyTouchpadActions(Actions, UptimeMilliseconds);
end;

procedure ApplyTouchpadSettings(const Settings: TTouchpadSettings);
var
  Actions: TTouchpadActions;
begin
  ClearActions(Actions);
  ChangeTouchpadSettings(Settings, Actions);
  ApplyTouchpadActions(Actions, UptimeMilliseconds);
end;

procedure ProcessInput;
var
  Events: array[0..31] of TAbiInputEvent;
  Got: Int64;
  Index: LongInt;
  DeltaX: LongInt;
  DeltaY: LongInt;
  Actions: TTouchpadActions;
  MovedFromX: LongInt;
  MovedFromY: LongInt;
begin
  Got := KernelRead(InputHandle, @Events[0], SizeOf(Events));
  if Got <= 0 then
    Exit;
  NoteInput;
  for Index := 0 to Got div SizeOf(TAbiInputEvent) - 1 do
  begin
    case Events[Index].Kind of
      InputEventMotion:
        begin
          DeltaX := Events[Index].X;
          DeltaY := Events[Index].Y;
          if PointerLockHolds then
          begin
            SendLockedMotion(DeltaX, DeltaY);
            Continue;
          end;
          NoteMouseMotion;
          AdjustMotion(DeltaX, DeltaY);
          MovedFromX := PointerX;
          MovedFromY := PointerY;
          MovePointerBy(DeltaX, DeltaY);
          PointerMoved;
          if (PointerX <> MovedFromX) or (PointerY <> MovedFromY) then
            NotePointerMoved(Events[Index].Time);
        end;
      InputEventPosition:
        begin
          NoteMouseMotion;
          MovedFromX := PointerX;
          MovedFromY := PointerY;
          MovePointerToPosition(Events[Index].X, Events[Index].Y);
          if (PointerX <> MovedFromX) or (PointerY <> MovedFromY) then
            NotePointerMoved(Events[Index].Time);
          if PointerLockHolds then
          begin
            { An absolute device (a tablet) moves on: its motion is told
              from where it was. }
            DeltaX := PointerX - LockedX;
            DeltaY := PointerY - LockedY;
            LockedX := PointerX;
            LockedY := PointerY;
            SendLockedMotion(DeltaX, DeltaY);
            Continue;
          end;
          PointerMoved;
        end;
      InputEventButton:
        ButtonChanged(Events[Index].Code, Events[Index].Value <> 0, Events[Index].Time);
      InputEventWheel:
        WheelTurned(Events[Index].Value, Events[Index].Code);
      InputEventKey:
        KeyChanged(Events[Index]);
      InputEventKeyboardLayout:
        KeyboardLayoutSwitched;
      InputEventTouchContact:
        TakeTouchContact(Events[Index]);
      InputEventTouchFrame:
        begin
          NoteTouchFrame;
          MovedFromX := PointerX;
          MovedFromY := PointerY;
          ClearActions(Actions);
          TakeTouchFrame(Events[Index], Actions);
          ApplyTouchpadActions(Actions, Events[Index].Time);
          if (PointerX <> MovedFromX) or (PointerY <> MovedFromY) then
            NotePointerMoved(Events[Index].Time);
        end;
      InputEventPointerDevices:
        begin
          ClearActions(Actions);
          TakePointerDevices(LongInt(Events[Index].Code), Actions);
          ApplyTouchpadActions(Actions, Events[Index].Time);
        end;
      InputEventSwitch:
        if Events[Index].Code = InputSwitchTabletMode then
          TabletModeSwitched(Events[Index].Value <> 0);
    end;
  end;
end;

procedure SetPointerPositionFor(Client: TObject; Left, Top: LongInt);
var
  X: LongInt;
  Y: LongInt;
begin
  { Never out of a lock, nor under another program's lock screen. }
  if PointerLockHolds or ScreenLocked then
    Exit;
  LogicalToDesktop(Left, Top, X, Y);
  PointerX := X;
  PointerY := Y;
  FollowPointerScreen;
  PointerMoved;
end;

end.
