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
  Windows for programs, and the message loop.

  A TWindow is a window on the display server. A program makes its own
  kind by overriding the handlers: Paint draws (into the window's
  surface, clipped to what needs it), the others hear about keys, the
  pointer, the wheel, a new size, activation, closing and timers.
  Positions and sizes given to a window are in logical units; what it
  is told (pointer positions, its surface) is in pixels, as that is
  what is drawn. Scaled and Unscaled convert.

  Invalidate marks what needs painting; the message loop paints it
  before waiting again, then tells the server what changed. A window
  has a pair of surfaces (Windowing.SurfacePairs): it paints in the one
  the server does not show and then shows it whole, so nothing half
  drawn shows, however often it paints. A new size from the server gets
  a new pair: painted whole before the server sees it.

  A window may have an owner, another window of the program (a dialog's
  is the window it asks for): the server keeps it above its owner. The
  owner can be changed at any time (Owner). A disabled window (Enabled
  False) is never activated by the server and gets no input; a click on
  it brings forward the window it owns. Visible follows what the server
  says, so a window hidden along with its owner, or minimized, is not
  Visible (VisibilityChanged).

  A window's icon (at the left of its title bar, and on the taskbar) is
  a name of the icon theme (IconName: app-terminal) or pictures the
  program gives (SetIconPictures); a window without one shows its
  owner's (Windowing.WindowIcons).

  The pointer's shape over the client area is the window's to choose
  (SetPointerShape for all of it, SetPointerShapeInArea for rectangles
  of it).

  A program can change its window's size itself (SetClientSize), and
  minimize, maximize or restore it as its title buttons would. What the
  server tells the shell about other programs' windows goes to
  Windowing.Shell, not to a window.

  Each window is at the scale (and DPI) of the display it is on, which
  is selected for Scaled and Unscaled (Windowing.Connection) whenever
  the window is served: its handlers, its painting, messages queued for
  it or its controls. When that scale changes (the window moved to
  another display, or its display's scale or mode changed) the window
  gets a surface of the same logical size at the new scale
  (ScaleChanged, then Resized, then painted whole), so what is laid out
  in logical units looks the same.

  The theme is followed too: when the setting Appearance/Theme changes,
  Theme takes the new one and every window is told (ThemeChanged).

  What a window is like once made: its flags of ChangeableWindowFlags
  (above every other window, StayOnTop; on the taskbar or not,
  ShownOnTaskbar; its title buttons) change with SetFlags; the sizes
  its borders may be dragged to with SetSizeLimits. Its state -
  minimized, maximized or neither, and snapped - is what the server
  last said (WindowState, WindowSnapped, StateChanged). The frame round a framed
  window is FrameExtents (logical units, the theme's), so a toolkit
  that places windows by their outer edges can (OuterBounds).

  The wheel: WheelAt hears every step with where the pointer is and
  which way (WheelVertical, WheelHorizontal); by default it calls Wheel
  for the wheel itself and HorizontalWheel for a sideways one.

  ProcessPendingEvents serves whatever is there without waiting (a long
  operation keeping its windows alive), WaitForEvents serves the next
  thing that comes (waiting for it), and IdleHandler, when set, runs
  each time the loop has served everything and is about to wait: unless
  it says it is done, the loop does not wait but comes back to it (work
  done a piece at a time while nothing else happens).

  RunMessageLoop serves every window until QuitMessageLoop, or until the
  last window is gone (if QuitWhenLastWindowCloses), the program's
  own handles it watches (Windowing.HandleWatches), and requests to end
  the program (Windowing.EndRequests: by default its windows are asked
  to close, as AskWindowsToClose does). RunModal serves
  them until a flag is set, with one window modal: the program's other
  windows are disabled meanwhile, except for windows that take input
  anyway (pop-ups of the modal window). It also delivers messages posted
  to any receiver (Windowing.Messages): a window is one, and so is every
  control.
}
unit Windowing.Windows;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Rectangles,
  Drawing.Regions,
  Drawing.Surfaces,
  Drawing.Canvas,
  Windowing.Protocol,
  Windowing.Messages,
  Windowing.DragAndDrop,
  Windowing.WindowGeometry,
  Windowing.WindowIcons,
  Windowing.SurfacePairs;

type
  TWindow = class;
  { Done: set False to be called again at once rather than waited for. }
  TIdleEvent = procedure(var Done: Boolean) of object;
  { Number: the thumbnail button pressed (Windowing.TaskbarButtons). }
  TThumbnailButtonEvent = procedure(Sender: TWindow; Number: LongWord) of object;

  TWindow = class(TMessageReceiver)
  private
    FId: LongWord;
    FOnThumbnailButton: TThumbnailButtonEvent;
    FFlags: LongWord;
    FTitle: string;
    FIconName: string;
    { Its pair of surfaces (Windowing.SurfacePairs), and the one drawn
      in. }
    FSurfaces: TSurfacePair;
    FSurface: TSurface;
    FInvalid: TRegion;
    FVisible: Boolean;
    FActive: Boolean;
    FPointerLocked: Boolean;
    FLeft: LongInt;
    FTop: LongInt;
    FOwner: TWindow;
    FEnabled: Boolean;
    { The client area's size in logical units: what it keeps when the
      scale changes. }
    FLogicalWidth: LongInt;
    FLogicalHeight: LongInt;
    { The scale and DPI of the display it is on. }
    FScale: LongWord;
    FDpi: LongWord;
    { What the server last said of its state (WindowState*). }
    FState: LongWord;
    FSnapped: Boolean;
    FOpacity: Byte;
    procedure SetOpacity(Value: Byte);
    function GetStayOnTop: Boolean;
    procedure SetStayOnTop(Value: Boolean);
    function GetShownOnTaskbar: Boolean;
    procedure SetShownOnTaskbar(Value: Boolean);
    procedure ReleaseSurface;
    function GetSurface: TSurface;
    procedure TakeNewSize(Width, Height: LongInt; ScaleWasChanged: Boolean);
    procedure TakeNewScale(NewScale, NewDpi: LongWord);
    procedure SetTitle(const Value: string);
    procedure SetIconName(const Value: string);
    procedure SetEnabled(Value: Boolean);
    procedure SetOwner(Value: TWindow);
    function GetClientWidth: LongInt;
    function GetClientHeight: LongInt;
  protected
    { Draws Area (surface pixels; the canvas is clipped to what needs it).
      The default fills with the theme's face colour. }
    procedure Paint(var Canvas: TCanvas; const Area: TRectangle); virtual;
    { Just before the window paints what is invalid (at its scale): a
      last chance to change what is to be painted (the controls lay
      themselves out here). }
    procedure BeforePaint; virtual;
    procedure KeyDown(Code, Character, Modifiers: LongWord); virtual;
    procedure KeyUp(Code, Modifiers: LongWord); virtual;
    procedure PointerMove(X, Y: LongInt; Buttons: LongWord); virtual;
    { While the pointer is locked to the window (SetPointerLock): its
      motion in pixels. }
    procedure PointerMoveLocked(DeltaX, DeltaY: LongInt; Buttons: LongWord); virtual;
    { The pointer lock began (Locked) or ended, or was refused. }
    procedure PointerLockChanged(Locked: Boolean); virtual;
    procedure PointerDown(X, Y: LongInt; Button: LongWord); virtual;
    procedure PointerUp(X, Y: LongInt; Button: LongWord); virtual;
    procedure PointerLeave; virtual;
    procedure Wheel(Steps: LongInt); virtual;
    { A sideways step (a tilting wheel, a touchpad): positive to the
      right. }
    procedure HorizontalWheel(Steps: LongInt); virtual;
    { Every wheel event: the pointer at (X, Y) of the surface, Steps
      along Axis (WheelVertical, WheelHorizontal). The default calls
      Wheel or HorizontalWheel. }
    procedure WheelAt(X, Y, Steps: LongInt; Axis: LongWord); virtual;
    { The server minimized, maximized or restored it, or it was snapped
      (WindowState and WindowSnapped are the new ones). }
    procedure StateChanged; virtual;
    { The surface has a new size (Width x Height pixels): lay out again.
      Everything is invalid already. }
    procedure Resized; virtual;
    { The window's scale changed (DisplayScale and DisplayDpi are the new
      ones: it moved to another display, or its display changed) and it
      has a new surface for its logical size; Resized and painting
      follow. Anything kept in pixels is picked again here. }
    procedure ScaleChanged; virtual;
    { The theme changed (the setting Appearance/Theme,
      Windowing.ThemeSettings): Theme has the new one. The default
      paints the whole window again. }
    procedure ThemeChanged; virtual;
    procedure ActiveChanged; virtual;
    { The server showed or hid the window (Visible says which): asked
      for, or along with its owner, or minimized. }
    procedure VisibilityChanged; virtual;
    { The close button (or Alt+F4). The default frees the window. }
    procedure CloseRequested; virtual;
    procedure TimerFired(Id: LongWord); virtual;
    { The server moved the window, or told where it is after the displays
      changed (ScreenLeft and ScreenTop are the new place). }
    procedure Moved; virtual;
    { True if it takes input while another window is modal (pop-ups). }
    function AcceptsInputWhileModal: Boolean; virtual;
    { A drag (of any program's) is over the window, just come in if
      Drag.Entered: what a drop at Drag.X, Drag.Y would do (one
      DropEffect* of Drag.AllowedEffects; 0, the default: nothing). The
      data is there to read (ReadDragData). }
    function DragOver(const Drag: TDragEvent): LongWord; virtual;
    { The drag went out of the window, or was cancelled. }
    procedure DragLeave; virtual;
    { The drag was let go over the window, where DragOver said
      Drag.Effect; the server was told already, so this may take its
      time (ask in a dialog). }
    procedure Drop(const Drag: TDragEvent); virtual;
    { A drag this window started is over: Effect is what the drop did
      (0: nothing). }
    procedure DragFinished(Effect: LongWord); virtual;
  public
    { Left, Top: where the client area goes; Width, Height: its size; all
      in logical units. Flags: Window* (framed and resizable by default).
      AOwner: the window it belongs to and stays above (nil: none).
      Hidden until Show. }
    constructor Create(const ATitle: string; Left, Top, Width, Height: LongInt;
      AFlags: LongWord = WindowFramed or WindowResizable; AOwner: TWindow = nil);
    destructor Destroy; override;
    procedure Show;
    procedure Hide;
    procedure Activate;
    { Moves the client area to (Left, Top), logical units. }
    procedure MoveTo(Left, Top: LongInt);
    { Gives the client area a new size (logical units): a new surface,
      Resized, painted whole before the server shows it. }
    procedure SetClientSize(Width, Height: LongInt);
    { The same in pixels exactly (a toolkit that sizes its forms in
      pixels at the window's scale). }
    procedure SetClientPixelSize(Width, Height: LongInt);
    { As the title buttons do: hidden as minimized (the shell's taskbar
      brings it back), filling the display's work area, or back from
      either. }
    procedure Minimize;
    procedure Maximize;
    procedure Restore;
    { Covers the whole display, without the frame and above the
      taskbar (the server's full screen), or comes back from it. }
    procedure EnterFullScreen;
    procedure LeaveFullScreen;
    { Its flags from now on, of ChangeableWindowFlags (the rest stay as
      it was made). }
    procedure SetFlags(Value: LongWord);
    { The smallest and largest its client area may be dragged to
      (logical units; 0: the theme's minimum, no maximum). }
    procedure SetSizeLimits(MinimumWidth, MinimumHeight, MaximumWidth, MaximumHeight: LongInt);
    { The frame round the client area (logical units; none when not
      framed). }
    { Draws and takes the pointer only where Rectangles lie (surface
      pixels; at most MaximumShapeRectangles): a window of any outline.
      None takes the shape away. False if it could not be sent. }
    function SetShape(const Rectangles: array of TRectangle): Boolean;
    function FrameExtents: TFrameExtents;
    { The window's outer edges on the desktop, frame included (logical
      units). }
    function OuterBounds: TRectangle;
    { A point of the surface (pixels) on the desktop (logical units),
      and back. }
    function SurfaceToScreen(const Point: TPoint): TPoint;
    function ScreenToSurface(const Point: TPoint): TPoint;
    procedure Invalidate;
    procedure InvalidateRectangle(const Area: TRectangle);
    { Paints what is invalid now (the loop does this before waiting). }
    procedure PaintNow;
    procedure SetCapture(Capture: Boolean);
    { Asks for the pointer to be locked to the window, or lets it go
      (Windowing.Protocol: RequestSetPointerLock); PointerLockChanged
      says how it went. }
    procedure SetPointerLock(Lock: Boolean);
    { The pointer's shape (Pointer*) over the whole client area. }
    { Gives the window an icon of its own pictures (a few sizes, each
      at most MaximumIconSide across; the server draws the nearest);
      none takes it away. IconName becomes ''. False if refused. }
    function SetIconPictures(const Pictures: TIconPictures): Boolean;
    procedure SetPointerShape(Shape: LongWord);
    { The shape over Area (surface pixels) instead, where it lies; Number
      1 to MaximumPointerAreas picks which of the window's areas this is
      (a higher one wins where they overlap). An empty Area takes it
      away. }
    procedure SetPointerShapeInArea(Number: LongWord; const Area: TRectangle; Shape: LongWord);
    { Calls TimerFired(Id) every Milliseconds until StopTimer. }
    procedure StartTimer(Id: LongWord; Milliseconds: LongWord);
    procedure StopTimer(Id: LongWord);
    { Makes the window's scale the one Scaled and Unscaled use. }
    procedure PrepareToReceive; override;
    property Id: LongWord read FId;
    { The scale and DPI of the display it is on. }
    property Scale: LongWord read FScale;
    property Dpi: LongWord read FDpi;
    property Title: string read FTitle write SetTitle;
    { The icon theme's name for its icon (app-text-editor), '' for none
      (it shows its owner's); setting it replaces pictures given. }
    property IconName: string read FIconName write SetIconName;
    { The surface painted in: the newest picture of the client area.
      What is drawn in it outside painting shows with the next paint
      (Invalidate, PaintNow), never before. }
    property Surface: TSurface read GetSurface;
    { The client area in pixels, and in logical units. }
    property PixelWidth: LongInt read FSurface.Width;
    property PixelHeight: LongInt read FSurface.Height;
    property ClientWidth: LongInt read GetClientWidth;
    property ClientHeight: LongInt read GetClientHeight;
    property Visible: Boolean read FVisible;
    property Active: Boolean read FActive;
    { The pointer is locked to the window (SetPointerLock). }
    property PointerLocked: Boolean read FPointerLocked;
    { The window it belongs to and stays above (nil: none); never one it
      owns. }
    property Owner: TWindow read FOwner write SetOwner;
    { One of its buttons under its thumbnail on the taskbar was pressed
      (Windowing.TaskbarButtons). }
    property OnThumbnailButton: TThumbnailButtonEvent read FOnThumbnailButton write FOnThumbnailButton;
    { A disabled window is not activated and gets no input (the server
      sees to it). }
    property Enabled: Boolean read FEnabled write SetEnabled;
    { Where the client area is on the screen (logical units). }
    property ScreenLeft: LongInt read FLeft;
    property ScreenTop: LongInt read FTop;
    { Window* as made, with the changes SetFlags made since. }
    property WindowFlags: LongWord read FFlags;
    { Above every other window (WindowTopmost). }
    property StayOnTop: Boolean read GetStayOnTop write SetStayOnTop;
    { On the shell's taskbar (unless WindowNoTaskbar; only framed
      windows owned by none are). }
    property ShownOnTaskbar: Boolean read GetShownOnTaskbar write SetShownOnTaskbar;
    { WindowStateNormal, WindowStateMinimized or WindowStateMaximized. }
    property WindowState: LongWord read FState;
    { Filling half of its display, or the height of it. }
    property WindowSnapped: Boolean read FSnapped;
    { How opaque it is drawn, frame and all: 255 (the default) to 0. }
    property Opacity: Byte read FOpacity write SetOpacity;
  end;

var
  QuitWhenLastWindowCloses: Boolean = True;
  { Runs whenever the loop has served everything and would wait (nil:
    none). }
  IdleHandler: TIdleEvent;
  { The window whose modal loop runs (RunModal), or nil. }
  ModalWindow: TWindow;

{ Serves the windows; returns the code given to QuitMessageLoop (0 when
  the last window closed, 1 if the display server went away). }
function RunMessageLoop: LongInt;
procedure QuitMessageLoop(Code: LongInt);
{ Serves whatever has come (events, posted messages, timers and handles
  that are ready) and paints, without waiting; True if there was
  anything. }
function ProcessPendingEvents: Boolean;
{ Waits for the next thing to come and serves it (and what came with
  it). }
procedure WaitForEvents;
function WindowById(Id: LongWord): TWindow;
{ Serves the windows until Done is set (or the window or the server is
  gone), Window modal meanwhile: the program's other windows are disabled
  until it ends. }
procedure RunModal(Window: TWindow; var Done: Boolean);

type
  { What making a window modal changed, for undoing it. }
  TModalState = record
    Window: TWindow;
    PreviousWindow: TWindow;
    Disabled: array of TWindow;
  end;

{ RunModal in two halves, for a toolkit that runs its own loop while a
  window is modal (serving with ProcessPendingEvents or WaitForEvents
  until its form has a result): BeginModal makes Window the modal one,
  disabling the program's other windows (but those that take input
  anyway); EndModal enables again the ones it disabled. Modal windows
  nest: each EndModal undoes its own BeginModal. }
function BeginModal(Window: TWindow): TModalState;
procedure EndModal(const State: TModalState);
{ The modifiers (ModifierShift, ModifierControl, ...) held at the newest
  key or pointer event: what a click was made with (a Ctrl+click). }
function HeldModifiers: LongWord;
{ For a program that hears its input from elsewhere rather than from
  the display server (a browser's content process): the modifiers held
  with the input it is handling now. }
procedure SetHeldModifiers(Modifiers: LongWord);
{ The pointer's buttons held at the newest pointer event (bit N for
  button N, as EventPointerMove says): a toolkit asking whether a button
  is down. }
function HeldButtons: LongWord;
{ Asks every window that no other window owns to close, as its close
  button would (CloseRequested): what a request to end the program does
  by default. }
procedure AskWindowsToClose;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.Objects,
  Configuration.Changes,
  Windowing.Theme,
  Windowing.ThemeSettings,
  Windowing.SettingsChanges,
  Windowing.Connection,
  Windowing.HandleWatches,
  Windowing.EndRequests,
  Windowing.Shell,
  Windowing.Notifications,
  Windowing.SectionRequests,
  Windowing.Clipboard;

const
  { The message loop waits on every timer's handle at once, so their
    number stays within the kernel's MaximumWaitHandles. }
  MaximumTimers = 32;
  ReplyTimeout = 5000;

type
  TWindowArray = array of TWindow;

  TTimerEntry = record
    Window: TWindow;
    Id: LongWord;
    Handle: Int64;
  end;

var
  WindowList: TWindowArray;
  Timers: array[0..MaximumTimers - 1] of TTimerEntry;
  TimerCount: LongInt;
  QuitRequested: Boolean;
  QuitCode: LongInt;
  { The flag that ends the innermost modal loop (RunModal), or nil. }
  ModalDone: ^Boolean;
  NewestModifiers: LongWord;
  NewestButtons: LongWord;

function HeldButtons: LongWord;
begin
  Result := NewestButtons;
end;

function HeldModifiers: LongWord;
begin
  Result := NewestModifiers;
end;

procedure SetHeldModifiers(Modifiers: LongWord);
begin
  NewestModifiers := Modifiers;
end;

function WindowById(Id: LongWord): TWindow;
var
  Index: LongInt;
begin
  for Index := 0 to High(WindowList) do
    if WindowList[Index].FId = Id then
      Exit(WindowList[Index]);
  Result := nil;
end;

procedure AddToList(Window: TWindow);
begin
  Insert(Window, WindowList, Length(WindowList));
end;

procedure RemoveFromList(Window: TWindow);
var
  Index: LongInt;
begin
  for Index := 0 to High(WindowList) do
    if WindowList[Index] = Window then
    begin
      WindowList[Index] := WindowList[High(WindowList)];
      SetLength(WindowList, Length(WindowList) - 1);
      Exit;
    end;
end;

{ --- Following the theme ------------------------------------------------------- }

type
  TThemeFollower = class
  public
    procedure AppearanceChanged(const Group: string; const Changes: TSettingChanges);
  end;

var
  ThemeFollower: TThemeFollower;

procedure TThemeFollower.AppearanceChanged(const Group: string; const Changes: TSettingChanges);
var
  Index: LongInt;
begin
  if not ApplySystemTheme then
    Exit;
  for Index := 0 to High(WindowList) do
  begin
    WindowList[Index].PrepareToReceive;
    WindowList[Index].ThemeChanged;
  end;
end;

{ From the first window on, the theme setting is followed. }
procedure StartFollowingTheme;
begin
  if ThemeFollower <> nil then
    Exit;
  ThemeFollower := TThemeFollower.Create;
  SubscribeToSettings(AppearanceGroup, @ThemeFollower.AppearanceChanged);
end;

{ --- TWindow ------------------------------------------------------------------ }

constructor TWindow.Create(const ATitle: string; Left, Top, Width, Height: LongInt; AFlags: LongWord;
  AOwner: TWindow);
var
  Message: TWindowMessage;
begin
  inherited Create;
  FTitle := ATitle;
  FFlags := AFlags;
  FSurfaces.Section := -1;
  FLeft := Left;
  FTop := Top;
  FOwner := AOwner;
  FEnabled := True;
  FOpacity := 255;
  FLogicalWidth := Width;
  FLogicalHeight := Height;
  ClearRegion(FInvalid);
  if ConnectToDisplay <> ErrorNone then
    raise EInOutError.Create('no display server');
  StartFollowingTheme;
  { It starts at the first display's scale; the server says if it is on
    another display with another. }
  FScale := DefaultScale;
  FDpi := DefaultDpi;
  PrepareToReceive;
  if not CreateSurfacePair(Scaled(Width), Scaled(Height), FSurfaces) then
    raise EOutOfMemory.Create('no memory for a window surface');
  FSurface := DrawingSurface(FSurfaces);
  Invalidate;
  PaintNow;
  Message := NewMessage(RequestCreateWindow, 0);
  Message.Left := Left;
  Message.Top := Top;
  Message.SurfaceWidth := FSurface.Width;
  Message.SurfaceHeight := FSurface.Height;
  Message.Value := SurfaceBufferPair;
  Message.Flags := FFlags;
  if FOwner <> nil then
    Message.Code := FOwner.FId;
  SetMessageText(Message, FTitle);
  SendRequest(Message, FSurfaces.Section);
  SurfacePairGiven(FSurfaces);
  FSurface := DrawingSurface(FSurfaces);
  if not WaitForEvent(EventWindowCreated, ReplyTimeout, Message) then
    raise EInOutError.Create('the display server did not create the window');
  FId := Message.Window;
  AddToList(Self);
  { A name set before the window was made goes now. }
  if FIconName <> '' then
    SendWindowIconName(FId, FIconName);
end;

destructor TWindow.Destroy;
var
  Message: TWindowMessage;
  Index: LongInt;
begin
  for Index := TimerCount - 1 downto 0 do
    if Timers[Index].Window = Self then
      StopTimer(Timers[Index].Id);
  if FId <> 0 then
  begin
    Message := NewMessage(RequestDestroyWindow, FId);
    SendRequest(Message, -1);
  end;
  RemoveFromList(Self);
  { The server forgets the owner too; the windows it owned stay. }
  for Index := 0 to High(WindowList) do
    if WindowList[Index].FOwner = Self then
      WindowList[Index].FOwner := nil;
  ReleaseSurface;
  inherited Destroy;
end;

procedure TWindow.ReleaseSurface;
begin
  ReleaseSurfacePair(FSurfaces);
  FSurface.Pixels := nil;
end;

function TWindow.GetSurface: TSurface;
begin
  { Brought up to date first: it is the newest picture, and what is drawn
    in it shows with the next paint. }
  if FSurfaces.Mapping <> nil then
  begin
    PrepareForDrawing(FSurfaces);
    FSurface := DrawingSurface(FSurfaces);
  end;
  Result := FSurface;
end;

procedure TWindow.TakeNewSize(Width, Height: LongInt; ScaleWasChanged: Boolean);
var
  NewSurfaces: TSurfacePair;
  Message: TWindowMessage;
begin
  if not CreateSurfacePair(Width, Height, NewSurfaces) then
    Exit;
  ReleaseSurface;
  FSurfaces := NewSurfaces;
  FSurface := DrawingSurface(FSurfaces);
  { A size the server gave (the frame dragged) is the logical size from
    now on; a new scale keeps the one there was. }
  if not ScaleWasChanged then
  begin
    FLogicalWidth := Unscaled(Width);
    FLogicalHeight := Unscaled(Height);
  end;
  Invalidate;
  if ScaleWasChanged then
    ScaleChanged;
  Resized;
  { Painted whole before the server shows it; then no damage is due. }
  PaintNow;
  Message := NewMessage(RequestSetSurface, FId);
  Message.SurfaceWidth := FSurface.Width;
  Message.SurfaceHeight := FSurface.Height;
  Message.Value := SurfaceBufferPair;
  SendRequest(Message, FSurfaces.Section);
  SurfacePairGiven(FSurfaces);
  FSurface := DrawingSurface(FSurfaces);
end;

procedure TWindow.TakeNewScale(NewScale, NewDpi: LongWord);
begin
  if NewScale = 0 then
    Exit;
  FScale := NewScale;
  FDpi := NewDpi;
  PrepareToReceive;
  TakeNewSize(Scaled(FLogicalWidth), Scaled(FLogicalHeight), True);
end;

procedure TWindow.PrepareToReceive;
begin
  UseScale(FScale, FDpi);
end;

function TWindow.GetClientWidth: LongInt;
begin
  Result := Unscaled(FSurface.Width);
end;

function TWindow.GetClientHeight: LongInt;
begin
  Result := Unscaled(FSurface.Height);
end;

procedure TWindow.SetTitle(const Value: string);
var
  Message: TWindowMessage;
begin
  FTitle := Value;
  if FId = 0 then
    Exit;
  Message := NewMessage(RequestSetTitle, FId);
  SetMessageText(Message, FTitle);
  SendRequest(Message, -1);
end;

procedure TWindow.SetIconName(const Value: string);
begin
  FIconName := Value;
  if FId <> 0 then
    SendWindowIconName(FId, FIconName);
end;

function TWindow.SetIconPictures(const Pictures: TIconPictures): Boolean;
begin
  FIconName := '';
  Result := (FId <> 0) and SendWindowIconPictures(FId, Pictures);
end;

procedure TWindow.SetEnabled(Value: Boolean);
var
  Message: TWindowMessage;
begin
  if FEnabled = Value then
    Exit;
  FEnabled := Value;
  Message := NewMessage(RequestEnableWindow, FId);
  Message.Value := Ord(Value);
  SendRequest(Message, -1);
end;

procedure TWindow.SetOwner(Value: TWindow);
var
  Message: TWindowMessage;
  Above: TWindow;
begin
  if Value = FOwner then
    Exit;
  { An owner it owns would make a loop: the server refuses it too. }
  Above := Value;
  while Above <> nil do
  begin
    if Above = Self then
      Exit;
    Above := Above.FOwner;
  end;
  FOwner := Value;
  Message := NewMessage(RequestSetOwner, FId);
  if Value <> nil then
    Message.Code := Value.FId;
  SendRequest(Message, -1);
end;

procedure TWindow.SetPointerShape(Shape: LongWord);
begin
  SetPointerShapeInArea(0, MakeRectangle(0, 0, 0, 0), Shape);
end;

procedure TWindow.SetPointerShapeInArea(Number: LongWord; const Area: TRectangle; Shape: LongWord);
var
  Message: TWindowMessage;
begin
  Message := NewMessage(RequestSetPointerShape, FId);
  Message.Code := Shape;
  Message.Value := Number;
  Message.Left := Area.Left;
  Message.Top := Area.Top;
  Message.Width := RectangleWidth(Area);
  Message.Height := RectangleHeight(Area);
  SendRequest(Message, -1);
end;

procedure TWindow.Show;
var
  Message: TWindowMessage;
begin
  PaintNow;
  Message := NewMessage(RequestShowWindow, FId);
  Message.Value := 1;
  SendRequest(Message, -1);
  FVisible := True;
end;

procedure TWindow.Hide;
var
  Message: TWindowMessage;
begin
  Message := NewMessage(RequestShowWindow, FId);
  SendRequest(Message, -1);
  FVisible := False;
end;

procedure TWindow.Activate;
var
  Message: TWindowMessage;
begin
  Message := NewMessage(RequestActivate, FId);
  SendRequest(Message, -1);
end;

procedure TWindow.MoveTo(Left, Top: LongInt);
var
  Message: TWindowMessage;
begin
  FLeft := Left;
  FTop := Top;
  Message := NewMessage(RequestMoveWindow, FId);
  Message.Left := Left;
  Message.Top := Top;
  SendRequest(Message, -1);
end;

procedure TWindow.SetClientSize(Width, Height: LongInt);
begin
  PrepareToReceive;
  TakeNewSize(Scaled(Width), Scaled(Height), False);
end;

procedure TWindow.SetClientPixelSize(Width, Height: LongInt);
begin
  PrepareToReceive;
  TakeNewSize(Width, Height, False);
end;

procedure TWindow.Minimize;
begin
  ManageWindow(FId, ManageMinimize);
end;

procedure TWindow.Maximize;
begin
  ManageWindow(FId, ManageMaximize);
end;

procedure TWindow.Restore;
begin
  ManageWindow(FId, ManageRestore);
end;

procedure TWindow.EnterFullScreen;
begin
  ManageWindow(FId, ManageFullScreen);
end;

procedure TWindow.LeaveFullScreen;
begin
  ManageWindow(FId, ManageLeaveFullScreen);
end;

procedure TWindow.SetFlags(Value: LongWord);
var
  Message: TWindowMessage;
  NewFlags: LongWord;
begin
  NewFlags := (FFlags and not ChangeableWindowFlags) or (Value and ChangeableWindowFlags);
  if NewFlags = FFlags then
    Exit;
  FFlags := NewFlags;
  if FId = 0 then
    Exit;
  Message := NewMessage(RequestSetWindowFlags, FId);
  Message.Value := LongInt(FFlags and ChangeableWindowFlags);
  SendRequest(Message, -1);
end;

function TWindow.GetStayOnTop: Boolean;
begin
  Result := (FFlags and WindowTopmost) <> 0;
end;

procedure TWindow.SetStayOnTop(Value: Boolean);
begin
  if Value then
    SetFlags(FFlags or WindowTopmost)
  else
    SetFlags(FFlags and not WindowTopmost);
end;

function TWindow.GetShownOnTaskbar: Boolean;
begin
  Result := (FFlags and WindowNoTaskbar) = 0;
end;

procedure TWindow.SetShownOnTaskbar(Value: Boolean);
begin
  if Value then
    SetFlags(FFlags and not WindowNoTaskbar)
  else
    SetFlags(FFlags or WindowNoTaskbar);
end;

procedure TWindow.SetSizeLimits(MinimumWidth, MinimumHeight, MaximumWidth, MaximumHeight: LongInt);
var
  Message: TWindowMessage;
begin
  if FId = 0 then
    Exit;
  Message := NewMessage(RequestSetSizeLimits, FId);
  Message.Left := MinimumWidth;
  Message.Top := MinimumHeight;
  Message.Width := MaximumWidth;
  Message.Height := MaximumHeight;
  SendRequest(Message, -1);
end;

procedure TWindow.SetOpacity(Value: Byte);
var
  Message: TWindowMessage;
begin
  if FOpacity = Value then
    Exit;
  FOpacity := Value;
  if FId = 0 then
    Exit;
  Message := NewMessage(RequestSetWindowOpacity, FId);
  Message.Value := Value;
  SendRequest(Message, -1);
end;

function TWindow.SetShape(const Rectangles: array of TRectangle): Boolean;
var
  Message: TWindowMessage;
  Data: TBytes;
  Index: LongInt;

  procedure Put(Offset: LongInt; Value: LongInt);
  begin
    Data[Offset] := Byte(Value and $FF);
    Data[Offset + 1] := Byte((Value shr 8) and $FF);
    Data[Offset + 2] := Byte((Value shr 16) and $FF);
    Data[Offset + 3] := Byte((LongWord(Value) shr 24) and $FF);
  end;

begin
  Result := False;
  if (FId = 0) or (Length(Rectangles) > MaximumShapeRectangles) then
    Exit;
  Message := NewMessage(RequestSetWindowShape, FId);
  if Length(Rectangles) = 0 then
  begin
    SendRequest(Message, -1);
    Exit(True);
  end;
  Data := nil;
  SetLength(Data, Length(Rectangles) * 16);
  for Index := 0 to High(Rectangles) do
  begin
    Put(Index * 16, Rectangles[Index].Left);
    Put(Index * 16 + 4, Rectangles[Index].Top);
    Put(Index * 16 + 8, Rectangles[Index].Right);
    Put(Index * 16 + 12, Rectangles[Index].Bottom);
  end;
  Message.Code := Length(Rectangles);
  Result := SendRequestWithBytes(Message, Data);
end;

function TWindow.FrameExtents: TFrameExtents;
begin
  Result := FrameExtentsFor(FFlags, Theme.BorderWidth, Theme.TitleHeight);
end;

function TWindow.OuterBounds: TRectangle;
begin
  Result := OuterRectangle(MakeRectangle(FLeft, FTop, ClientWidth, ClientHeight), FrameExtents);
end;

function TWindow.SurfaceToScreen(const Point: TPoint): TPoint;
begin
  PrepareToReceive;
  Result := MakePoint(FLeft + Unscaled(Point.X), FTop + Unscaled(Point.Y));
end;

function TWindow.ScreenToSurface(const Point: TPoint): TPoint;
begin
  PrepareToReceive;
  Result := MakePoint(Scaled(Point.X - FLeft), Scaled(Point.Y - FTop));
end;

procedure TWindow.Invalidate;
begin
  InvalidateRectangle(SurfaceBounds(FSurface));
end;

procedure TWindow.InvalidateRectangle(const Area: TRectangle);
var
  OnSurface: TRectangle;
begin
  if IntersectRectangles(Area, SurfaceBounds(FSurface), OnSurface) then
    AddRectangleToRegion(FInvalid, OnSurface);
end;

procedure TWindow.PaintNow;
var
  Canvas: TCanvas;
  Bounds: TRectangle;
  Painting: TRegion;
begin
  if FSurface.Pixels = nil then
    Exit;
  PrepareToReceive;
  BeforePaint;
  if RegionIsEmpty(FInvalid) then
    Exit;
  { What is invalid is taken before painting: what the painting itself
    finds out of date and invalidates (a toolkit's editor learning its
    folds as it draws its lines) is kept for the next paint rather than
    forgotten. }
  CopyRegion(FInvalid, Painting);
  ClearRegion(FInvalid);
  Bounds := RegionBounds(Painting);
  { Drawn in the surface the server does not show, then shown whole
    (Windowing.SurfacePairs); before the server has the surface there is
    only the one it will show first. }
  PrepareForDrawing(FSurfaces);
  FSurface := DrawingSurface(FSurfaces);
  BeginCanvas(Canvas, FSurface);
  SetCanvasClip(Canvas, Painting);
  Paint(Canvas, Bounds);
  if (FId = 0) or not FSurfaces.Given then
    Exit;
  ShowDrawnSurface(FSurfaces, FId, Bounds);
  FSurface := DrawingSurface(FSurfaces);
end;

procedure TWindow.SetCapture(Capture: Boolean);
var
  Message: TWindowMessage;
begin
  Message := NewMessage(RequestSetCapture, FId);
  Message.Value := Ord(Capture);
  SendRequest(Message, -1);
end;

procedure TWindow.SetPointerLock(Lock: Boolean);
var
  Message: TWindowMessage;
begin
  Message := NewMessage(RequestSetPointerLock, FId);
  Message.Value := Ord(Lock);
  SendRequest(Message, -1);
end;

procedure TWindow.StartTimer(Id: LongWord; Milliseconds: LongWord);
var
  Handle: Int64;
begin
  StopTimer(Id);
  if TimerCount = MaximumTimers then
    Exit;
  Handle := CreateTimer(False);
  if Handle < 0 then
    Exit;
  SetTimer(Handle, Milliseconds, Milliseconds);
  Timers[TimerCount].Window := Self;
  Timers[TimerCount].Id := Id;
  Timers[TimerCount].Handle := Handle;
  Inc(TimerCount);
end;

procedure TWindow.StopTimer(Id: LongWord);
var
  Index: LongInt;
begin
  for Index := 0 to TimerCount - 1 do
    if (Timers[Index].Window = Self) and (Timers[Index].Id = Id) then
    begin
      CloseHandle(Timers[Index].Handle);
      Timers[Index] := Timers[TimerCount - 1];
      Dec(TimerCount);
      Exit;
    end;
end;

procedure TWindow.BeforePaint;
begin
end;

procedure TWindow.Paint(var Canvas: TCanvas; const Area: TRectangle);
begin
  FillRectangle(Canvas, Area, Theme.Face);
end;

procedure TWindow.KeyDown(Code, Character, Modifiers: LongWord);
begin
end;

procedure TWindow.KeyUp(Code, Modifiers: LongWord);
begin
end;

procedure TWindow.PointerMove(X, Y: LongInt; Buttons: LongWord);
begin
end;

procedure TWindow.PointerMoveLocked(DeltaX, DeltaY: LongInt; Buttons: LongWord);
begin
end;

procedure TWindow.PointerLockChanged(Locked: Boolean);
begin
end;

procedure TWindow.PointerDown(X, Y: LongInt; Button: LongWord);
begin
end;

procedure TWindow.PointerUp(X, Y: LongInt; Button: LongWord);
begin
end;

procedure TWindow.PointerLeave;
begin
end;

procedure TWindow.Wheel(Steps: LongInt);
begin
end;

procedure TWindow.HorizontalWheel(Steps: LongInt);
begin
end;

procedure TWindow.WheelAt(X, Y, Steps: LongInt; Axis: LongWord);
begin
  if Axis = WheelHorizontal then
    HorizontalWheel(Steps)
  else
    Wheel(Steps);
end;

procedure TWindow.StateChanged;
begin
end;

procedure TWindow.Resized;
begin
end;

procedure TWindow.ScaleChanged;
begin
end;

procedure TWindow.ThemeChanged;
begin
  Invalidate;
end;

procedure TWindow.ActiveChanged;
begin
end;

procedure TWindow.VisibilityChanged;
begin
end;

procedure TWindow.CloseRequested;
begin
  Free;
end;

procedure TWindow.TimerFired(Id: LongWord);
begin
end;

procedure TWindow.Moved;
begin
end;

function TWindow.AcceptsInputWhileModal: Boolean;
begin
  Result := Self = ModalWindow;
end;

function TWindow.DragOver(const Drag: TDragEvent): LongWord;
begin
  Result := 0;
end;

procedure TWindow.DragLeave;
begin
end;

procedure TWindow.Drop(const Drag: TDragEvent);
begin
end;

procedure TWindow.DragFinished(Effect: LongWord);
begin
end;

{ A drag event for Window: answered with what a drop would do; a drop
  is answered before the window acts on it. }
procedure DispatchDragEvent(Window: TWindow; const Message: TWindowMessage);
var
  Drag: TDragEvent;
  Effect: LongWord;
begin
  case Message.Kind of
    EventDragEnter, EventDragOver:
      begin
        Drag := DragEventFrom(Message);
        AnswerDrag(Window.Id, Drag.Number, AllowedEffect(Window.DragOver(Drag), Drag.AllowedEffects));
      end;
    EventDragLeave:
      Window.DragLeave;
    EventDrop:
      begin
        Drag := DragEventFrom(Message);
        Effect := AllowedEffect(Window.DragOver(Drag), Drag.AllowedEffects);
        FinishDrop(Window.Id, Drag.Number, Effect);
        if Effect = 0 then
          Window.DragLeave
        else
        begin
          Drag.Effect := Effect;
          Window.Drop(Drag);
        end;
      end;
    EventDragFinished:
      Window.DragFinished(Message.Code);
  end;
end;

function IsDragEvent(Kind: LongWord): Boolean;
begin
  Result := (Kind >= EventDragEnter) and (Kind <= EventDragFinished);
end;

{ --- The message loop ------------------------------------------------------------ }

procedure QuitMessageLoop(Code: LongInt);
begin
  QuitRequested := True;
  QuitCode := Code;
end;

{ The server asks whether the program still serves its windows: it
  does, since its message loop got this far. }
procedure AnswerPing(const Ping: TWindowMessage);
var
  Answer: TWindowMessage;
begin
  Answer := NewMessage(RequestAnswerPing, 0);
  Answer.Value := Ping.Value;
  SendRequest(Answer, -1);
end;

procedure Dispatch(const Message: TWindowMessage);
var
  Window: TWindow;
  Copied: TWindowMessage;
begin
  if Message.Kind = EventPing then
  begin
    AnswerPing(Message);
    Exit;
  end;
  { For window 0: the first display changed (new windows' scale); each
    window on it hears for itself. }
  if (Message.Kind = EventScaleChanged) and (Message.Window = 0) then
  begin
    TakeScaleChange(Message);
    Exit;
  end;
  { About other programs' windows, the displays, notification icons:
    for the shell. }
  if IsShellEvent(Message.Kind) then
  begin
    DeliverShellEvent(Message);
    Exit;
  end;
  { What became of this program's notifications, a click on its
    notification icon: no window's. }
  if IsNotificationEvent(Message.Kind) then
  begin
    DeliverNotificationEvent(Message);
    Exit;
  end;
  { The clipboard: no window's. }
  if IsClipboardEvent(Message.Kind) then
  begin
    Copied := Message;
    DeliverClipboardEvent(Copied);
    Exit;
  end;
  { This program's drag is over, whether or not its window still is. }
  if Message.Kind = EventDragFinished then
    ForgetOwnDrag;
  if (Message.Kind = EventKey) or (Message.Kind = EventPointerMove) or (Message.Kind = EventPointerButton) or
     (Message.Kind = EventWheel) then
    NewestModifiers := Message.Modifiers;
  if Message.Kind = EventPointerMove then
    NewestButtons := Message.Code
  else if Message.Kind = EventPointerButton then
  begin
    if (Message.Code >= 1) and (Message.Code <= 31) then
      if Message.Value <> 0 then
        NewestButtons := NewestButtons or (LongWord(1) shl Message.Code)
      else
        NewestButtons := NewestButtons and not (LongWord(1) shl Message.Code);
  end;
  Window := WindowById(Message.Window);
  if Window = nil then
    Exit;
  Window.PrepareToReceive;
  if IsDragEvent(Message.Kind) then
  begin
    if (Message.Kind = EventDragEnter) or (Message.Kind = EventDragOver) or (Message.Kind = EventDrop) then
      NewestModifiers := Message.Modifiers;
    DispatchDragEvent(Window, Message);
    Exit;
  end;
  { The server sends nothing to a disabled window; this drops what was
    already on its way when the modal window started. }
  if (ModalWindow <> nil) and not Window.AcceptsInputWhileModal and
     ((Message.Kind = EventKey) or (Message.Kind = EventPointerMove) or (Message.Kind = EventPointerButton) or
      (Message.Kind = EventWheel)) then
    Exit;
  case Message.Kind of
    EventKey:
      if Message.Value <> 0 then
        Window.KeyDown(Message.Code, Message.Character, Message.Modifiers)
      else
        Window.KeyUp(Message.Code, Message.Modifiers);
    EventPointerMove:
      if (Message.Flags and PointerMoveLocked) <> 0 then
        Window.PointerMoveLocked(Message.Width, Message.Height, Message.Code)
      else
        Window.PointerMove(Message.Left, Message.Top, Message.Code);
    EventPointerLock:
      begin
        Window.FPointerLocked := Message.Value <> 0;
        Window.PointerLockChanged(Message.Value <> 0);
      end;
    EventPointerButton:
      if Message.Value <> 0 then
        Window.PointerDown(Message.Left, Message.Top, Message.Code)
      else
        Window.PointerUp(Message.Left, Message.Top, Message.Code);
    EventPointerLeave:
      Window.PointerLeave;
    EventWheel:
      Window.WheelAt(Message.Left, Message.Top, Message.Value, Message.Code);
    EventWindowState:
      begin
        Window.FState := LongWord(Message.Value);
        Window.FSnapped := (Message.Flags and WindowStateSnapped) <> 0;
        Window.StateChanged;
      end;
    EventResized:
      Window.TakeNewSize(Message.SurfaceWidth, Message.SurfaceHeight, False);
    EventActivated:
      begin
        Window.FActive := Message.Value <> 0;
        Window.ActiveChanged;
      end;
    EventCloseRequested:
      Window.CloseRequested;
    EventVisibilityChanged:
      begin
        Window.FVisible := Message.Value <> 0;
        Window.VisibilityChanged;
      end;
    EventMoved:
      begin
        Window.FLeft := Message.Left;
        Window.FTop := Message.Top;
        Window.Moved;
      end;
    EventScaleChanged:
      Window.TakeNewScale(Message.Code, LongWord(Message.Value));
    EventThumbnailButtonPressed:
      if Assigned(Window.FOnThumbnailButton) then
        Window.FOnThumbnailButton(Window, LongWord(Message.Value));
  end;
end;

const
  { Paints in a row that may follow from what painting invalidated,
    before the loop waits again: a control that invalidates itself on
    every paint costs a few more, not a loop that never waits. }
  MaximumRepaintRounds = 3;

var
  RepaintRounds: LongInt;

{ Paints every window; True if painting left something invalid (to be
  painted again before waiting, up to MaximumRepaintRounds times in a
  row: then what is left waits, with everything else, for the next
  event; the count starts again once the loop has waited). }
function PaintInvalidWindows: Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to High(WindowList) do
    WindowList[Index].PaintNow;
  Result := False;
  for Index := 0 to High(WindowList) do
    if not RegionIsEmpty(WindowList[Index].FInvalid) then
      Result := True;
  if not Result then
    RepaintRounds := 0
  else
  begin
    Inc(RepaintRounds);
    if RepaintRounds > MaximumRepaintRounds then
      Result := False;
  end;
end;

{ True once what was just handled ended the loop being run: then it
  must not wait for more, as nothing more may ever come (OK clicked in a
  dialog is the last thing that happens to it). }
function LoopEnding: Boolean;
begin
  Result := QuitRequested or ((ModalDone <> nil) and ModalDone^) or
    (QuitWhenLastWindowCloses and (Length(WindowList) = 0));
end;

procedure AskWindowsToClose;
var
  Unowned: TWindowArray;
  Index: LongInt;
begin
  { A copy: each window may free itself, or others, as it closes. }
  Unowned := nil;
  for Index := 0 to High(WindowList) do
    if WindowList[Index].Owner = nil then
      Insert(WindowList[Index], Unowned, Length(Unowned));
  for Index := 0 to High(Unowned) do
    if WindowById(Unowned[Index].Id) = Unowned[Index] then
    begin
      Unowned[Index].PrepareToReceive;
      Unowned[Index].CloseRequested;
    end;
end;

{ Delivers what has come, paints, and waits for more (once), at most
  Timeout milliseconds; True if anything was served. The idle handler
  runs before an endless wait, which it may turn into none. }
function ServeOnce(Timeout: Int64): Boolean;
var
  IdleDone: Boolean;
  Handles: array[0..MaximumTimers + MaximumHandleWatches + 2] of Int64;
  Count: LongInt;
  Index: LongInt;
  Ready: Int64;
  FirstWatch: LongInt;
  NotificationsPlace: LongInt;
  Message: TWindowMessage;
  Window: TWindow;
  TimerId: LongWord;
begin
  Result := DeliverPostedMessages;
  while NextEvent(Message) do
  begin
    Dispatch(Message);
    Result := True;
  end;
  if DeliverPostedMessages then
    Result := True;
  if ConnectionBroken then
    Exit;
  if PaintInvalidWindows then
  begin
    { Painting invalidated more: painted again at once. }
    Timeout := 0;
    Result := True;
  end;
  if LoopEnding then
    Exit;
  if (Timeout = InfiniteWait) and Assigned(IdleHandler) then
  begin
    IdleDone := True;
    IdleHandler(IdleDone);
    { More work to do: whatever is ready is served, nothing waited for. }
    if not IdleDone then
      Timeout := 0;
    if LoopEnding then
      Exit;
  end;
  Handles[0] := DisplayChannel;
  Handles[1] := PostedMessageEvent;
  Count := 2;
  for Index := 0 to TimerCount - 1 do
  begin
    Handles[Count] := Timers[Index].Handle;
    Inc(Count);
  end;
  { The program's own handles (Windowing.HandleWatches) come last, after
  the notifications (Windowing.EndRequests). }
  NotificationsPlace := -1;
  if LoopWaitsForNotifications then
  begin
    NotificationsPlace := Count;
    Handles[Count] := NotificationsHandle;
    Inc(Count);
  end;
  FirstWatch := Count;
  for Index := 0 to WatchedHandleCount - 1 do
  begin
    Handles[Count] := WatchedHandle(Index);
    Inc(Count);
  end;
  Ready := WaitForHandles(Slice(Handles, Count), Timeout);
  if Timeout <> 0 then
    RepaintRounds := 0;
  if (Ready >= 0) and (Ready < Count) then
    Result := True;
  if (NotificationsPlace >= 0) and (Ready = NotificationsPlace) then
    ServeNotifications
  else if (Ready >= 2) and (Ready < 2 + TimerCount) then
  begin
    Window := Timers[Ready - 2].Window;
    TimerId := Timers[Ready - 2].Id;
    Window.PrepareToReceive;
    Window.TimerFired(TimerId);
  end
  else if (Ready >= FirstWatch) and (Ready < Count) then
    ReportHandleReady(Ready - FirstWatch);
end;

function RunMessageLoop: LongInt;
begin
  QuitRequested := False;
  QuitCode := 0;
  repeat
    if ConnectionBroken then
      QuitMessageLoop(1);
    if QuitWhenLastWindowCloses and (Length(WindowList) = 0) then
      QuitRequested := True;
    if QuitRequested then
      Break;
    ServeOnce(InfiniteWait);
  until False;
  Result := QuitCode;
end;

function ProcessPendingEvents: Boolean;
var
  Rounds: LongInt;
begin
  Result := False;
  { A bounded number of rounds: a timer due again at once must not keep
    the caller here. }
  Rounds := 0;
  while (Rounds < 64) and not ConnectionBroken and ServeOnce(0) do
  begin
    Result := True;
    Inc(Rounds);
  end;
end;

procedure WaitForEvents;
begin
  if not ConnectionBroken then
    ServeOnce(InfiniteWait);
end;

function IsListed(Window: TWindow): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to High(WindowList) do
    if WindowList[Index] = Window then
      Exit(True);
  Result := False;
end;

function BeginModal(Window: TWindow): TModalState;
var
  Index: LongInt;
begin
  Result.Window := Window;
  Result.PreviousWindow := ModalWindow;
  ModalWindow := Window;
  { The others are disabled for real: the server will not activate them
    or send them input, and a click on one brings this one forward. Only
    the ones disabled here are enabled again afterwards (an outer modal
    window's stay as they were). }
  Result.Disabled := nil;
  for Index := 0 to High(WindowList) do
    if WindowList[Index].Enabled and not WindowList[Index].AcceptsInputWhileModal then
      Insert(WindowList[Index], Result.Disabled, Length(Result.Disabled));
  for Index := 0 to High(Result.Disabled) do
    Result.Disabled[Index].Enabled := False;
end;

procedure EndModal(const State: TModalState);
var
  Index: LongInt;
begin
  for Index := 0 to High(State.Disabled) do
    if IsListed(State.Disabled[Index]) then
      State.Disabled[Index].Enabled := True;
  ModalWindow := State.PreviousWindow;
end;

procedure RunModal(Window: TWindow; var Done: Boolean);
var
  PreviousDone: ^Boolean;
  State: TModalState;
begin
  PreviousDone := ModalDone;
  ModalDone := @Done;
  State := BeginModal(Window);
  while not Done and not ConnectionBroken and not QuitRequested and (WindowById(Window.Id) = Window) do
    ServeOnce(InfiniteWait);
  EndModal(State);
  ModalDone := PreviousDone;
end;

end.
