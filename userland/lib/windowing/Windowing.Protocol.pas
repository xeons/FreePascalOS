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
  The display server's protocol: what programs and the display server
  say to each other over a channel.

  A program connects to the port WindowingPortName and sends
  RequestHello; the server answers EventWelcome with the screen's size,
  DPI and scale. Every message, either way, is one TWindowMessage; the
  fields a kind uses are listed with it.

  A window's contents are the program's to draw: in a section (shared
  memory) of SurfaceWidth x SurfaceHeight pixels ($AARRGGBB, a line
  after another), whose handle goes with RequestCreateWindow or
  RequestSetSurface. After drawing, the program sends RequestDamage with
  the rectangle it changed; the server puts it on the screen. The frame
  around it (title bar, borders, buttons) is the server's.

  The server reads a surface whenever it composes, which may be while
  the program draws. So a section may hold two surfaces, one after the
  other (Value SurfaceBufferPair with the surface): the server shows the
  first, and the program draws in the other and names it in
  RequestDamage, which shows it whole from then on - nothing half drawn
  is ever shown. The server answers EventSurfaceReleased: from then on it
  no longer reads the buffer that was shown before, which the program
  may draw in again (bringing it up to date with what it drew since).

  Positions on the screen are in logical units (1/96 inch), turned into
  pixels with the scale (LogicalToPixels); sizes of surfaces and
  positions within a window are in pixels, which is what is drawn.

  There may be several displays, side by side in one desktop: display 0
  (the first, whose size, DPI and scale EventWelcome gives) at the left,
  then the others. Each has its own scale, and a place on the desktop
  in logical units is on the display it falls on, at that display's
  scale (RequestDescribeDisplay tells where each is). A window is at the
  scale of the display it is on: moved onto another it is told
  (EventScaleChanged for it) and gives itself a surface for that scale.

  A window can have an owner, another window of the same program: it
  stays above it. A disabled window (RequestEnableWindow) is never
  activated and gets no input; a click on it activates the window it
  owns instead (a modal dialog). The owner can be changed later
  (RequestSetOwner). When a display's scale or mode changes each window
  on it hears EventScaleChanged and gives itself a new surface; every
  program hears when display 0 changes. A program hears when its window
  is shown or hidden, whoever did it (EventVisibilityChanged: its owner
  was hidden, or it was minimized).

  Some of a window's flags may change once it is made
  (RequestSetWindowFlags, ChangeableWindowFlags: above the others, not
  activated, kept off the taskbar, which title buttons it has), and a
  program may limit the sizes its borders are dragged to
  (RequestSetSizeLimits). It hears whenever its window is minimized,
  maximized, restored or snapped (EventWindowState).

  The pointer's shape over a window's client area is the program's to
  choose (RequestSetPointerShape: for the whole client area, or for up to
  MaximumPointerAreas rectangles of it); over the frame the server picks
  it (resize arrows on the borders). The mouse's settings (speed,
  acceleration, left-handed buttons) are the server's, read and changed
  with RequestGetMouseSettings and RequestSetMouseSettings; the
  keyboards' layout and repeat with RequestGetKeyboardSettings and
  RequestSetKeyboardSettings (the server passes them to the kernel).

  One program may be the shell (RequestRegisterShell; a second is
  refused while the first lives): it hears about the top-level windows
  of every other program (EventShellWindowChanged, EventShellWindowGone)
  and may activate, minimize, restore, maximize or ask to close any of
  them (RequestManageWindow, which other programs may use on their own
  windows). It reserves strips of the displays for itself (a taskbar:
  RequestSetWorkArea); what is left is a display's work area, which
  maximized windows fill and new windows are placed in
  (RequestDescribeWorkArea). A window can be a desktop (WindowDesktop):
  it stays below every other window. Any program may put a small icon
  with a tooltip in the shell's notification area
  (RequestSetNotificationIcon); the shell hears of it
  (EventNotificationIconChanged) and draws it.

  The shell may also take keys for the whole desktop (RequestRegisterHotkey:
  Ctrl+Shift+Escape opens the task manager): pressed, whichever window
  is active, such a key goes to the shell (EventHotkey) and to no window.
  Any program may list the other programs' top-level windows with the
  process each belongs to (RequestListWindows: a task manager), and
  manage those of programs of the same user (root: all of them) as the
  shell does.

  The clipboard is the server's: a program offers data in one or more
  formats (RequestOfferData) and gives each when it is first asked for
  (EventDataRender, RequestProvideData), so nothing is made that nobody
  pastes; the server keeps what it was given, also after the program
  ends. Others ask which formats there are and for one of them
  (RequestDescribeClipboard, RequestAskData); programs may watch it
  change (RequestWatchClipboard). A drag between windows works the same
  way (DataSourceDrag): the program starting it gives its data at once
  and the server follows the pointer, telling the windows under it
  (EventDragEnter, EventDragOver, EventDragLeave, EventDrop), which
  answer what a drop would do.

  The session manager (running as root) may lock the screen
  (RequestLockScreen): then only its windows - the lock screen - are
  drawn and get input, whatever other programs do, until it unlocks it.
  Any program may ask how long nobody has touched the keyboard or the
  pointer (RequestDescribeIdle), which is what locks the screen after a
  while.

  A window may have an icon, drawn at the left of its title bar and on
  the shell's taskbar button: a name of the icon theme
  (RequestSetWindowIcon: the server reads /usr/share/icons/NAME.ico and
  draws the size nearest the frame's, shrunk or grown to it), or
  pictures the program gives (RequestSetWindowIconPictures: a few sizes
  in a section). A window with none shows its owner's (a dialog its
  main window's), else that of the program's first window owned by
  none that has one, else the theme's generic picture (or nothing). The
  shell and the window list hear a number that changes whenever a
  window's icon does (the icon's version), and ask for the icon itself
  (RequestDescribeWindowIcon).
}
unit Windowing.Protocol;

{$mode objfpc}
{$H+}

interface

const
  WindowingPortName: PChar = 'display';
  ProtocolVersion = 1;
  TitleCapacity = 96;

  { --- Requests: program to server ------------------------------------- }

  { Value: ProtocolVersion; Flags: HelloAnswersPings if the program
    answers EventPing from its message loop. Answered by EventWelcome. }
  RequestHello = 1;
  { Left, Top: where (logical units, the client area's top left);
    SurfaceWidth, SurfaceHeight: the client area's size in pixels; Flags:
    Window*; Text: the title; Code: the window that owns it (0: none),
    which it stays above. Handle: the surface's section; Value:
    SurfaceBufferPair if it holds two surfaces (the first is shown), else
    0. Answered by EventWindowCreated (Window: its number). It starts
    hidden. }
  RequestCreateWindow = 2;
  RequestDestroyWindow = 3;
  { Value: 1 to show (and activate, unless WindowNoActivate), 0 to hide. }
  RequestShowWindow = 4;
  { Left, Top: the client area's new place (logical units). }
  RequestMoveWindow = 5;
  { Text: the new title. }
  RequestSetTitle = 6;
  { SurfaceWidth, SurfaceHeight: a new surface for the window (after
    EventResized). Handle: its section; Value: SurfaceBufferPair if it
    holds two surfaces (the first is shown), else 0. }
  RequestSetSurface = 7;
  { Left, Top, Width, Height: what changed, in surface pixels. With a
    pair of surfaces: Value, the one to show from now on (0 or 1), whole;
    Code, a number the program counts up, answered by
    EventSurfaceReleased. }
  RequestDamage = 8;
  { Brings the window to the front and gives it the keyboard. }
  RequestActivate = 9;
  { Value 1: the window gets every pointer event until Value 0 (while a
    button is held on a control, say). }
  RequestSetCapture = 10;
  { Value 0: the window is disabled (not activated, no input: the owner
    of a modal dialog); 1: enabled again. }
  RequestEnableWindow = 11;
  { Window 0; Code: a new scale in percent (100 to 400) for the display
    numbered Value; Flags: DisplayRemember to keep it. Its windows are
    told (EventScaleChanged); answered by EventDisplayDescribed for that
    display. }
  RequestSetScale = 12;
  { Window 0; Code: a display's number. Answered by EventDisplayDescribed. }
  RequestDescribeDisplay = 13;
  { Window 0; Code: a display's number; Width, Height: a mode from its
    list, in pixels; Flags: DisplayRemember to keep it. Windows on it keep their places (moved onto it if it
    shrank) and hear if their scale changes; answered by
    EventDisplayDescribed (the size it has then). }
  RequestSetDisplayMode = 14;
  { Window 0; Code: a display's number; Value: the number of one of its
    modes (from 0, smallest first). Answered by EventDisplayMode. }
  RequestDescribeDisplayMode = 15;
  { Code: the window that owns it from now on (0: none), another window
    of the same program that is not owned by it. The server raises the
    window above its new owner if it was below. }
  RequestSetOwner = 16;
  { Code: Pointer*, the shape; Value: the area (0: the whole client
    area, 1 to MaximumPointerAreas: a rectangle of it, which wins over
    area 0 where it lies, a higher number over a lower); Left, Top,
    Width, Height: that rectangle in surface pixels (an empty one takes
    the area away). }
  RequestSetPointerShape = 17;
  { Window 0. Answered by EventMouseSettings. }
  RequestGetMouseSettings = 18;
  { Window 0; Code, Value, Flags as in EventMouseSettings: the new
    settings (any program may change them, as the display's settings
    would be; they last until the server ends: they are the user's, and
    the user's own settings keep them, Windowing.MouseSettings).
    Answered by EventMouseSettings with what they are now. }
  RequestSetMouseSettings = 19;
  { Window 0: this program asks to be the shell. Answered by
    EventShellRegistered; then the program hears about every other
    program's top-level windows (EventShellWindowChanged for each one
    there is, and as they change) and the notification icons. }
  RequestRegisterShell = 20;
  { Window 0, from the shell only; Code: a display's number; Left, Top,
    Width, Height: its work area from now on (logical units of the
    desktop): the rest is the shell's (a taskbar). Kept as the strips
    left at each edge, in logical units, so it follows a new scale or
    mode. Maximized windows on it are maximized again. Not answered. }
  RequestSetWorkArea = 21;
  { Window 0; Code: a display's number. Answered by EventWorkArea. }
  RequestDescribeWorkArea = 22;
  { Window: a window of this program, for the shell any top-level window
    of another, and for any program a top-level window of a program of
    the same user (root: any); Code: Manage*, what to do with it. }
  RequestManageWindow = 23;
  { Window 0; Code: a number this program picks for the icon; Value: 1
    shows it (or changes it), 0 takes it away; Flags: NotificationPicture*,
    what it shows; Text: its tooltip. A program's icons go when it ends. }
  RequestSetNotificationIcon = 24;
  { Window 0. Answered by EventWindowListed for each top-level window
    (framed, owned by no window, not a desktop) of the other programs of
    the same user (root: of every program), then one with Window 0 to
    end the list. }
  RequestListWindows = 25;
  { Window 0, from the shell only; Code: a key (as in EventKey);
    Modifiers: the ones that must be held with it (ModifierShift,
    ModifierControl, ModifierAlt, ModifierAltGr, ModifierSuper of
    Abi.SystemCalls; the locks are ignored); Value: 1 to
    take the key, 0 to give it back; Flags: HotkeyHoldsKeyboard. From
    then on the key pressed with exactly those modifiers goes to the
    shell (EventHotkey), not to the active window. Not answered; the
    keys go when the shell does. }
  RequestRegisterHotkey = 26;
  { Window 0. Answered by EventKeyboardSettings. }
  RequestGetKeyboardSettings = 27;
  { Window 0; Text, Code, Value as in EventKeyboardSettings: the
    keyboards' new layout and repeat (any program may change them, as
    the mouse's; the server asks the kernel, where keys become
    characters, so they last until changed again: the session manager
    gives the user's at login and the system's after,
    Windowing.KeyboardSettings). Answered by EventKeyboardSettings with
    what they are now (the old layout if the kernel has no such one). }
  RequestSetKeyboardSettings = 28;
  { The screen lock (Server.ScreenLock; numbered from 40, a range of its
    own). Window 0, from a program running as root only (the session
    manager); Value 1 locks the screen, 0 unlocks it. While it is
    locked only this program's windows are drawn and get input; every
    other window is hidden behind the lock, cannot be activated or take
    the pointer, and the shell's keys for the whole desktop are
    swallowed. Locking a screen another program has locked is refused,
    unless that program has ended (the screen stays locked until a
    program running as root takes the lock over or unlocks it).
    Answered by EventScreenLock. }
  RequestLockScreen = 40;
  { Window 0. Answered by EventIdleDescribed: how long since the last
    input (a key, the pointer, a button or the wheel). }
  RequestDescribeIdle = 41;
  { Window 0: draws every display again from the windows (after waking
    from suspend, when the display's memory may not have kept its
    picture). Not answered. }
  RequestRepaintDisplays = 42;
  { Window icons (Server.WindowIcons). Window: one of this program's;
    Text: the icon theme's name for its icon (app-terminal: the server
    reads /usr/share/icons/app-terminal.ico; letters, digits, '-', '_'
    and '.' only), '' for none. Replaces pictures given before. Not
    answered; a name with no file shows as no icon. }
  RequestSetWindowIcon = 43;
  { Window: one of this program's; Code: how many pictures (0: none, up
    to MaximumIconPictures); Width: their length in bytes (at most
    MaximumIconPictureBytes); Handle: a section holding them, one after
    another, each as DataFormatBgra (its width and height, each 1 to
    MaximumIconSide, then its pixels). The server copies them (the
    program may close its section) and draws the one nearest the size
    it wants, shrunk or grown to it. Replaces a name given before. Not
    answered. }
  RequestSetWindowIconPictures = 44;
  { Window: one of this program's, or a window it may list or manage
    (RequestListWindows; the shell: any); Code: the size wanted, in
    pixels (1 to MaximumIconSide). Answered by EventWindowIconDescribed. }
  RequestDescribeWindowIcon = 45;

  { The clipboard and drag and drop (Windowing.DataTransfer): data in
    formats (DataFormat*), offered by one program and asked for by
    others. Each offer is one of two sources (DataSource*): the
    clipboard, or the drag going on. Bytes travel in sections, of at
    most MaximumDataBytes. }

  { Window 0; Value: DataSource*; Flags: the formats offered
    (DataFormatBit of each; 0 empties the clipboard); Code: the
    program's own number for the offer (EventClipboardLost names it). For the clipboard
    this program owns it from now on, and the previous owner hears
    EventClipboardLost: a format is asked of it (EventDataRender) the
    first time someone wants it, unless it gave it already
    (RequestProvideData). For a drag: what the RequestStartDrag that
    follows carries. }
  RequestOfferData = 29;
  { Window 0; Value: DataSource*; Code: a DataFormat* of the program's
    offer; Width: its length in bytes (0 to MaximumDataBytes); Handle: a
    section holding them (none for 0 bytes). The server keeps a copy (the
    program may close its section), so the clipboard keeps what was given
    after the program ends. Not answered. }
  RequestProvideData = 30;
  { Window 0; Value: DataSource*; Code: a DataFormat*. Answered by
    EventDataDelivered, at once if the server has the data, or once the
    owner gave it. }
  RequestAskData = 31;
  { Window 0; Value: 1 to hear EventClipboardChanged from now on, 0 to
    stop. }
  RequestWatchClipboard = 32;
  { Window 0. Answered by EventClipboardFormats. }
  RequestDescribeClipboard = 33;
  { Window: the window the drag starts from (button 1 held on it, the
    window captured or not); Code: the effects allowed (DropEffect*);
    Text: what is dragged, shown beside the pointer. The formats are the
    drag offer's (RequestOfferData and RequestProvideData with
    DataSourceDrag, just before). From then on the server follows the
    pointer: windows under it hear EventDragEnter, EventDragOver and
    EventDragLeave (and no pointer events), the one it is let go over
    EventDrop, and this window EventDragFinished. Escape cancels. If
    button 1 is up already, the drop is where the pointer is. }
  RequestStartDrag = 34;
  { Window: the window under a drag; Value: the drag's number; Code: the
    effect a drop there would have (one DropEffect* of those allowed, 0:
    none), shown beside the pointer. }
  RequestAnswerDrag = 35;
  { Window: the window a drag was dropped on; Value: the drag's number;
    Code: what the drop does (a DropEffect*, 0: refused). The window the
    drag came from hears it (EventDragFinished). }
  RequestFinishDrop = 36;
  { Window 0; Value: the number of the EventPing answered. Sent by the
    message loop, so an answer means the program still serves its
    windows. }
  RequestAnswerPing = 46;
  { The pointer lock (Pointer Lock API, games): Value 1 asks for the
    pointer to be locked to the window, which must be active; 0 lets it
    go. While locked the pointer is hidden and stays where it was, and
    the window gets every motion as EventPointerMove with Flags
    PointerMoveLocked and Width, Height the motion in pixels (Left, Top
    staying put); its button and wheel events too. Answered by
    EventPointerLock; the lock ends when the window stops being active,
    is hidden or goes, or the screen locks (EventPointerLock Value 0). }
  RequestSetPointerLock = 47;

  { Virtual desktops (Server.VirtualDesktops). Window 0, from the shell
    only; Code: DesktopsSetCount (Value: how many, 1 to
    MaximumDesktops; new ones come at the end, and the windows of
    desktops that go move to the last one left), DesktopsRemove (Value:
    the desktop that goes: its windows move to the one before it, or to
    the next for the first, and the desktops after it are numbered one
    less) or DesktopsSwitch (Value: the desktop shown from now on).
    Every window is on one desktop (the one shown when it was made; a
    window owned by another is where its owner is) or on all of them;
    only those of the desktop shown are drawn, take input and can be
    active. The shell hears EventShellDesktops. }
  RequestDesktops = 48;
  { The taskbar button's progress bar for this window. Window: one of
    this program's; Code: TaskbarProgress*, the bar's state (None takes
    it away); Value: how far, 0 to TaskbarProgressMaximum. }
  RequestSetTaskbarProgress = 49;
  { A small picture over the corner of the window's taskbar button (a
    badge: a status, a count). Window: one of this program's; Text: a
    name of the icon theme, '' for none. }
  RequestSetTaskbarOverlay = 50;
  { Window: one of this program's; Value 1: it asks for the user's
    attention (its taskbar button flashes) until it is activated; 0 it
    no longer does. }
  RequestFlashWindow = 51;
  { A button under the window's thumbnail on the taskbar (up to
    MaximumThumbnailButtons: a media player's play and pause). Window:
    one of this program's; Code: its place, 0 to
    MaximumThumbnailButtons - 1, from the left; Value: the program's
    number for it (EventThumbnailButtonPressed gives it back), 0 takes
    the button away; Flags: ThumbnailButtonDisabled; Text: a name of the
    icon theme, a tab, then its tooltip. }
  RequestSetThumbnailButton = 52;
  { From the shell only. Window: a window with thumbnail buttons;
    Value: the number of the one the user pressed. Its program hears
    EventThumbnailButtonPressed. }
  RequestPressThumbnailButton = 53;
  { Window: one this program may list (the shell: any); Width, Height:
    the largest the picture may be, in pixels. Answered by
    EventWindowThumbnail: its client area shrunk to fit, its sides in
    proportion. }
  RequestDescribeWindowThumbnail = 54;
  { From the shell only. Value 1: only Window is shown as it is (also a
    minimized one; 0: no window, the bare desktop), every other window
    of the programs just as an outline, the shell's own windows (the
    taskbar) as they are, until Value 0 ends it. }
  RequestPeek = 55;
  { A message from this program in a pop-up by the notification area.
    Window 0; Code: the program's number for it (its answer comes with
    it); Value: the number of the program's notification icon it comes
    from (0: none); Flags: NotificationPicture*; Width: its length in
    bytes, at most MaximumNotificationBytes; Handle: a section holding
    its title, a line feed and its text (UTF-8). The shell hears
    EventNotificationShown; the program hears EventNotificationAnswered
    when the user clicks it or it goes. }
  RequestShowNotification = 56;
  { From the shell only. Value: the server's number of a notification
    (EventNotificationShown); Code: NotificationAnswer*, what became of
    it. Its program hears EventNotificationAnswered. }
  RequestAnswerNotification = 57;
  { From the shell only. Code: the server's number of a notification
    icon; Value: the button it was clicked with. Its program hears
    EventNotificationIconClicked. }
  RequestClickNotificationIcon = 58;
  { Window: one of this program's; Value: its flags from now on, of
    those that may change once it is made (ChangeableWindowFlags: above
    every other window, not activated, not on the taskbar, which title
    buttons it has); the others stay as they were made. Raised or
    lowered to its new layer, its frame drawn again, the shell told.
    Not answered. }
  RequestSetWindowFlags = 59;
  { Window: one of this program's; Left, Top: the smallest its client
    area may be made by dragging its borders (logical units; 0: the
    theme's minimum); Width, Height: the largest (0: no limit). A
    window bigger or smaller than that keeps its size until it is next
    resized. Not answered. }
  RequestSetSizeLimits = 60;
  { Window 0; Text: a name for a format of the clipboard and drags
    ("text/html", "application/x-..."; ASCII letters, digits and
    "/.+-_", at most MaximumDataFormatNameLength), registered unless it
    is already; or, with no text, Code: a format whose name is wanted.
    Answered by EventDataFormatRegistered. The same name has the same
    number for every program while the server runs; the built-in
    formats answer to text/plain, image/png, image/x-bgra and
    text/uri-list. }
  RequestRegisterDataFormat = 61;
  { Window 0. Answered by EventPointerDescribed: where the pointer is on
    the desktop, whatever window it is over. }
  RequestDescribePointer = 62;
  { Window: one of this program's; Value: its opacity from now on, 0
    (invisible) to 255 (opaque, as every window starts): the whole
    window, frame and shadow too, blended over what is behind. Not
    answered. }
  RequestSetWindowOpacity = 63;
  { Window: one of this program's; Code: how many rectangles (0: no
    shape, the window's own rectangle again; at most
    MaximumShapeRectangles); Width: their length in bytes; Handle: a
    section holding them, each Left, Top, Right, Bottom (32 bits each,
    little endian) in its surface's pixels. Only what they cover of the
    window is drawn and takes the pointer (its frame too, which lies
    outside its surface); no shadow. Not answered. }
  RequestSetWindowShape = 64;
  { Window 0; Left, Top: where the pointer goes on the desktop (logical
    units; kept on the displays). Refused while the screen is locked by
    another program, or the pointer is locked. Not answered. }
  RequestSetPointerPosition = 65;
  { Window 0; Left, Top: the hotspot; Width: the bytes of the picture
    (DataFormatBgra: its width and height, each 1 to
    MaximumPointerPictureSide, then its pixels); Handle: a section
    holding it. Answered by EventPointerPictureCreated with a shape
    number (PointerCustomFirst or more) this program's windows use as
    any Pointer* (RequestSetPointerShape), drawn as given at every
    scale. It lasts until RequestDestroyPointerPicture or the program
    ends. }
  RequestCreatePointerPicture = 66;
  { Window 0; Code: a shape RequestCreatePointerPicture gave. }
  RequestDestroyPointerPicture = 67;
  { Window 0, from the shell only; Code: the server's number of a
    notification icon showing NotificationPictureCustom. Answered by
    EventNotificationIconDescribed. }
  RequestDescribeNotificationIcon = 68;
  { Window 0; Left, Top: a point of the desktop (logical units).
    Answered by EventWindowAtDescribed: which window is there, any
    program's (a toolkit docking a window over another, or asking what
    is under the pointer). }
  RequestDescribeWindowAt = 69;
  { Window 0. Answered by EventTouchpadSettings. }
  RequestGetTouchpadSettings = 70;
  { Window 0; Text: the touchpad's settings (Windowing.TouchpadOptions
    packs them). Any program may change them, as the mouse's. Answered
    by EventTouchpadSettings with what they are now. }
  RequestSetTouchpadSettings = 71;
  { Window: one of this program's; SurfaceWidth, SurfaceHeight: the part
    of its surface, from the top left, that holds the picture (0: none,
    the surface shown as it is again, as at first); Left, Top, Width,
    Height: where in the client area (surface pixels) that picture is
    shown, stretched or shrunk to fill it; Code: SurfaceScalingNearest
    or SurfaceScalingSmooth; Value: the colour ($RRGGBB) of the rest of
    the client area. The picture's alpha is not used. It holds for the
    surfaces given later too (a part larger than the surface is cut to
    it). A program with a small picture (an emulator's frame, a game
    drawn at a low resolution) hands it over as it is and the server
    scales it once, as it composes, instead of the program filling a
    whole window with it first. Not answered. }
  RequestSetSurfaceScaling = 72;
  { Window 0; Value: 1 the first display's rotation is locked (it keeps
    the way it is turned, Server.AutoRotation), 0 it follows the device
    again in tablet mode; Flags: DisplayRemember to keep it
    (Display/RotationLock). Answered by EventDisplayDescribed for
    display 0. }
  RequestSetRotationLock = 73;

  { --- Events: server to program ---------------------------------------- }

  { Width, Height: the screen in pixels; Value: its DPI; Code: its scale
    in percent. }
  EventWelcome = 101;
  { Window: the new window's number. }
  EventWindowCreated = 102;
  { Code: the key (scan code set 1, plus KeyCodeExtended), Value: 1
    pressed, 0 released; Character, Modifiers as in input events. }
  EventKey = 103;
  { Left, Top: the pointer in the window's surface (pixels); Code: the
    buttons held (bit N for button N); Modifiers: the keyboard's (as in
    input events), for every pointer event. }
  EventPointerMove = 104;
  { Left, Top as above; Code: the button; Value: 1 pressed, 0 released. }
  EventPointerButton = 105;
  { Value: wheel steps, positive away from the user (or to the right);
    Code: WheelVertical or WheelHorizontal (a tilting wheel, a
    touchpad's sideways motion); Left, Top: the pointer in the window's
    surface; Modifiers: the keyboard's. }
  EventWheel = 106;
  { The pointer went out of the window. }
  EventPointerLeave = 107;
  { SurfaceWidth, SurfaceHeight: the size the client area has now (the
    frame was dragged, or the window maximized): a new surface is due. }
  EventResized = 108;
  { Value: 1 the window is active (has the keyboard), 0 not any more. }
  EventActivated = 109;
  { The close button was pressed: the program decides. }
  EventCloseRequested = 110;
  { Left, Top: where the client area is now (logical units): the window
    was moved (by the user, or maximized). }
  EventMoved = 111;
  { Width, Height: a display in pixels; Value: its DPI now; Code: its
    scale in percent. Window 0: display 0 changed (its scale or its mode;
    what new windows start at). Otherwise that window is at this scale
    and DPI now (it moved to another display, or its display's scale or
    mode changed): it wants a new surface of its logical size at the new
    scale (RequestSetSurface). }
  EventScaleChanged = 112;
  { The answer to RequestDescribeDisplay, RequestSetScale and
    RequestSetDisplayMode. Flags: DisplayExists, or 0 if there is no
    such display (nothing else is filled in). Width, Height: its size in
    pixels (turned with its picture); Value: its DPI; Code: its scale in
    percent; Left, Top, SurfaceWidth, SurfaceHeight: its place and size
    on the desktop in logical units; Flags also DisplayCanRotate (it
    turns by itself in tablet mode: it has an accelerometer),
    DisplayRotationLocked, and its rotation in DisplayRotationMask
    (DisplayRotation*). }
  EventDisplayDescribed = 113;
  { The answer to RequestDescribeDisplayMode. Width, Height: the mode in
    pixels, 0 if there is no such mode; Flags: DisplayModeCurrent if the
    display has it now. }
  EventDisplayMode = 114;
  { Value: 1 the window is shown now, 0 hidden: by the program, or by the
    server (hidden or shown with its owner, minimized). }
  EventVisibilityChanged = 115;
  { Window 0. Code: the speed, MinimumMouseSpeed to MaximumMouseSpeed
    (NormalMouseSpeed moves the pointer as far as the mouse says);
    Value: the acceleration, 0 (none) to MaximumMouseAcceleration;
    Flags: MouseLeftHanded if the left and right buttons are swapped. }
  EventMouseSettings = 116;
  { The answer to RequestRegisterShell. Value: 1 this program is the
    shell now, 0 another program is. }
  EventShellRegistered = 117;
  { To the shell. Window: a top-level window (framed, owned by no window)
    of another program, which is new or changed; Text: its title; Flags:
    ShellWindow*; Code: the display it is on; Value: the process of the
    program it belongs to; Width: its icon's version (a number that
    changes whenever its icon does, 0 if it never had one: ask for the
    icon with RequestDescribeWindowIcon); Height: the virtual desktop it
    is on (see ShellWindowAllDesktops); Left, Top: its taskbar
    progress's state and value (RequestSetTaskbarProgress). }
  EventShellWindowChanged = 118;
  { To the shell. Window: a window it was told about is gone (or is no
    longer a top-level window: it was given an owner). }
  EventShellWindowGone = 119;
  { The answer to RequestDescribeWorkArea. Flags: DisplayExists, or 0 if
    there is no such display; Code: the display's number; Left, Top,
    Width, Height: its work area (logical units of the desktop). }
  EventWorkArea = 120;
  { Window 0, to the shell: the displays were laid out again (a scale or
    a mode changed); their places, sizes and work areas may be new. }
  EventDisplaysChanged = 121;
  { Window 0, to the shell. Code: the icon's number (the server's, the
    same for as long as the icon lives); Value: 1 shown or changed, 0
    gone; Flags: NotificationPicture*; Text: its tooltip; Width: the
    process of its program; Height: the program's own number for it
    (together they tell one icon from another the next time, for the
    user's choices about it). }
  EventNotificationIconChanged = 122;
  { The answer to RequestListWindows, one per window. Window: the
    window (0: the list is over); Text: its title; Flags: ShellWindow*;
    Code: the display it is on; Value: the process its program runs as;
    Width: its icon's version, as in EventShellWindowChanged. }
  EventWindowListed = 123;
  { Window 0, to the shell: a key it took (RequestRegisterHotkey) was
    pressed. Code: the key; Modifiers: as in EventKey; Flags:
    HotkeyHeldKey or HotkeyReleased while a key that holds the keyboard
    is held (Value: 1 pressed, 0 let go), else 0. }
  EventHotkey = 124;
  { Window 0. Text: the keyboards' layout (us, uk, de, fr); Code: the
    delay before a held key repeats, in milliseconds; Value: the
    repeats a second. }
  EventKeyboardSettings = 125;
  { Window 0; Value: DataSource*; Code: a format this program offered,
    which someone asks for: it answers with RequestProvideData. }
  EventDataRender = 126;
  { The answer to RequestAskData. Value and Code as asked; Flags:
    DataAvailable if there is such data (else nothing more is filled
    in); Width: its length in bytes; Handle: a section holding them
    (none for 0 bytes), the program's to close. }
  EventDataDelivered = 127;
  { Window 0, to programs watching the clipboard: what it holds changed.
    Flags: the formats on it now (0: empty); Code: 1 if this program owns
    it; Value: the number of changes so far. }
  EventClipboardChanged = 128;
  { The answer to RequestDescribeClipboard, as EventClipboardChanged. }
  EventClipboardFormats = 129;
  { Window 0: another program owns the clipboard now (or it was
    emptied): what this program offered (Code: the offer's number, as
    the program gave it) will not be asked for again. Value: the source
    it was offered for (DataSourceClipboard, or DataSourcePrimary). }
  EventClipboardLost = 130;
  { Window: the window under the pointer, which a drag came into. Left,
    Top: the pointer (surface pixels); Flags: the formats; Code: the
    effects allowed; Modifiers: the keyboard's; Value: the drag's number;
    Text: what is dragged. Answered by RequestAnswerDrag. }
  EventDragEnter = 131;
  { As EventDragEnter: the pointer moved over the window, or the
    modifiers changed. Answered by RequestAnswerDrag. }
  EventDragOver = 132;
  { Window; Value: the drag's number: the pointer went out of the window
    (or the drag was cancelled). }
  EventDragLeave = 133;
  { As EventDragOver: the drag was let go over the window. It reads the
    data (RequestAskData with DataSourceDrag) and says what it did
    (RequestFinishDrop). }
  EventDrop = 134;
  { Window: the window a drag started from; Value: the drag's number;
    Code: what the drop did (a DropEffect*; 0: nothing - refused,
    cancelled with Escape, or let go over no window that takes it). }
  EventDragFinished = 135;
  { The answer to RequestLockScreen. Value: 1 the screen is locked now,
    0 not; Code: 1 if this program holds the lock. }
  EventScreenLock = 140;
  { The answer to RequestDescribeIdle. Value: the milliseconds since the
    last input (at most High(LongInt)). }
  EventIdleDescribed = 141;
  { The answer to RequestDescribeWindowIcon. Window: as asked (0 if the
    program may not see it); Flags: WindowIconNamed or
    WindowIconPictures, which the window's icon is (its own, or the
    owner's it shows), 0 if it has none; Text: the icon's name, if
    named; Value: the icon's version; Width, Height: its picture at the
    size asked (0 if none could be made: no icon, or a name with no
    file); Handle: a section of Width x Height pixels (blue, green, red,
    alpha), the program's to close. }
  EventWindowIconDescribed = 142;
  { Window 0; Value: a number for RequestAnswerPing to give back. Sent
    now and then to programs that said they answer (HelloAnswersPings):
    one that has not answered for a while is not responding (its
    windows' titles say so, ShellWindowNotResponding). }
  EventPing = 143;
  { Value: 1 the pointer is locked to the window now, 0 it is not (any
    more, or the request was refused). }
  EventPointerLock = 144;
  { To the shell: the user asked to close Window (its close button,
    Alt+F4, the taskbar), but its program does not respond (it would
    not hear the request): the shell offers to end it. Value: the
    program's process; Text: the window's title. }
  EventShellEndTaskOffered = 145;
  { To the shell: the virtual desktops (RequestDesktops), when they
    change and when it registers. Code: the desktop shown; Value: how
    many there are. }
  EventShellDesktops = 146;
  { Window: one of this program's; Value: the number of its thumbnail
    button the user pressed (RequestSetThumbnailButton). }
  EventThumbnailButtonPressed = 147;
  { The answer to RequestDescribeWindowThumbnail. Window: as asked (0 if
    the program may not see it); Width, Height: the picture's size (0
    if there is none: the window has no surface); Handle: a section of
    Width x Height pixels (blue, green, red, alpha), the program's to
    close. }
  EventWindowThumbnail = 148;
  { To the shell: a program's notification (RequestShowNotification).
    Value: the server's number for it (RequestAnswerNotification);
    Code: the server's number of the notification icon it comes from
    (0: none); Flags: NotificationPicture*; Width: its length in bytes;
    Height: the process of its program; Handle: a section holding its
    title, a line feed and its text, the shell's to close. }
  EventNotificationShown = 149;
  { To the program a notification came from. Code: NotificationAnswer*;
    Value: the program's number for it. }
  EventNotificationAnswered = 150;
  { To the program a notification icon belongs to: the user clicked it.
    Code: the program's number for the icon; Value: the button. }
  EventNotificationIconClicked = 151;
  { To the shell: the user asked for a window's menu (a right click on
    its title bar, Alt+Space). Window: the window; Left, Top: where to
    open it, logical units of the desktop. }
  EventShellWindowMenu = 152;
  { To the shell: a window's taskbar overlay changed
    (RequestSetTaskbarOverlay). Window: the window; Text: the icon
    theme's name, '' for none. }
  EventShellWindowOverlay = 153;
  { To the shell: a window's thumbnail button changed
    (RequestSetThumbnailButton). Window, Code, Value, Flags and Text as
    the program gave them. }
  EventShellThumbnailButton = 154;
  { Window: one of this program's, which was minimized, maximized or
    restored (by its title buttons, the shell, a snap or the program
    itself): Value: WindowState*, what it is now; Flags:
    WindowStateSnapped when it fills half of its display or the height
    of it. Sent whenever that changes, and once when it is first
    shown. }
  EventWindowState = 155;
  { The answer to RequestRegisterDataFormat. Code: the format's number
    (0: no such format, an invalid name, or no room for another); Text:
    its name. }
  EventDataFormatRegistered = 156;
  { The answer to RequestDescribePointer. Left, Top: the pointer on the
    desktop (logical units); Code: the buttons held (bit N for button
    N); Modifiers: the keyboard's. }
  EventPointerDescribed = 157;
  { The answer to RequestCreatePointerPicture. Code: the new shape (0:
    refused: a picture too large or malformed, or too many). }
  EventPointerPictureCreated = 158;
  { The answer to RequestDescribeNotificationIcon. Code: the icon's
    number (0: no such icon or no picture); Width, Height: its picture's
    size; Handle: a section of Width x Height pixels (blue, green, red,
    alpha), the shell's to close. }
  EventNotificationIconDescribed = 159;
  { The answer to RequestDescribeWindowAt. Window: the topmost window
    that takes the pointer there (0: none, the desktop's background, or
    the screen is locked and it is not the lock screen's); Value: 1 if
    it is one of the asking program's own windows, else 0. }
  EventWindowAtDescribed = 160;
  { Window 0. Text: the touchpad's settings (Windowing.TouchpadOptions
    packs them); Value: how many touchpads the server has heard from;
    Code: how many mice (and other external pointing devices) are
    connected. }
  EventTouchpadSettings = 161;
  { The answer to RequestDamage naming a surface of a pair. Code: the
    request's number: the server has shown the surface it named, and
    no longer reads the other one of any window of the program for
    requests up to that number. }
  EventSurfaceReleased = 162;

  { RequestCreateWindow's and RequestSetSurface's Value: the section
    holds two surfaces, one after the other. }
  SurfaceBufferPair = 2;

  { RequestSetSurfaceScaling's Code: each pixel the picture's pixel under
    its centre, or mixed from the four nearest (bilinear). }
  SurfaceScalingNearest = 0;
  SurfaceScalingSmooth = 1;

  { EventWheel's Code. }
  WheelVertical = 0;
  WheelHorizontal = 1;

  { EventWindowState's Value and Flags. }
  WindowStateNormal = 0;
  WindowStateMinimized = 1;
  WindowStateMaximized = 2;
  WindowStateSnapped = $01;

  { EventPointerMove's Flags: the motion of a locked pointer. }
  PointerMoveLocked = $01;

  { RequestRegisterHotkey's Flags: once the key is pressed every key
    goes to the shell (EventHotkey with HotkeyHeldKey) until the
    modifiers taken with it are all let go (an EventHotkey with
    HotkeyReleased ends it): a window switcher held open with Alt. }
  HotkeyHoldsKeyboard = $01;
  { RequestRegisterHotkey's Flags: the key counts when it is let go with
    no other key pressed since it went down (the Super key alone opens
    the Start menu; Super with L locks the screen). Its press and
    release still reach the active window; the modifiers it is
    registered with are not compared. }
  HotkeyAlone = $02;
  { EventHotkey's Flags: a key pressed (Value 1) or let go (Value 0)
    while a key that holds the keyboard is held; and the end of that. }
  HotkeyHeldKey = $01;
  HotkeyReleased = $02;

  { RequestDesktops' Code. }
  DesktopsSetCount = 1;
  DesktopsRemove = 2;
  DesktopsSwitch = 3;
  MaximumDesktops = 16;

  { RequestSetTaskbarProgress's Code: no bar, a bar going on, paused
    (yellow), stopped by an error (red), or going on for an unknown
    time (a moving band). }
  TaskbarProgressNone = 0;
  TaskbarProgressNormal = 1;
  TaskbarProgressPaused = 2;
  TaskbarProgressError = 3;
  TaskbarProgressIndeterminate = 4;
  TaskbarProgressMaximum = 1000;

  MaximumThumbnailButtons = 7;
  ThumbnailButtonDisabled = $01;

  { What became of a notification: the user clicked it, or it went
    (closed, or its time was up). }
  NotificationAnswerClicked = 1;
  NotificationAnswerDismissed = 2;
  MaximumNotificationBytes = 2048;

  { RequestHello's Flags. }
  HelloAnswersPings = $01;

  DisplayExists = $01;
  DisplayCanRotate = $02;
  DisplayRotationLocked = $04;
  { EventDisplayDescribed's Flags and DisplayRotationMask: how the
    picture is turned on the panel (the device's left side, right side
    or bottom up). }
  DisplayRotationMask = $30;
  DisplayRotationNormal = $00;
  DisplayRotationLeftUp = $10;
  DisplayRotationRightUp = $20;
  DisplayRotationBottomUp = $30;
  DisplayModeCurrent = $01;
  { Flags of RequestSetScale, RequestSetDisplayMode and
    RequestSetRotationLock: the server keeps the new scale, mode or lock
    in the system's settings (Display/N/Scale, Display/N/Mode,
    Display/RotationLock) and gives the display it the next time it starts.
    Without it the change lasts until the server ends. }
  DisplayRemember = $01;

  { --- Data: the clipboard, drag and drop -------------------------------- }

  DataSourceClipboard = 0;
  DataSourceDrag = 1;
  { The primary selection: what was last selected, in any program (it
    owns it from then on as for the clipboard), pasted with the middle
    button. Programs are not told when it changes. }
  DataSourcePrimary = 2;

  { Text, UTF-8. }
  DataFormatText = 1;
  { An image as a PNG file. }
  DataFormatPng = 2;
  { An image as raw pixels: its width and height (32 bits each, little
    endian), then each pixel as blue, green, red, alpha (straight alpha),
    a line after another from the top. }
  DataFormatBgra = 3;
  { Files: a file list (Controls.FileLists: "file-list copy" or
    "file-list cut", then a file URI a line). }
  DataFormatFileList = 4;
  DataFormatCount = 4;
  { Formats programs name (RequestRegisterDataFormat) are numbered from
    DataFormatFirstRegistered to DataFormatLast (a set of formats is 32
    bits). }
  DataFormatFirstRegistered = 9;
  DataFormatLast = 31;
  MaximumDataFormatNameLength = TitleCapacity - 1;

  DataAvailable = $01;
  { The most one format may hold: 64 MiB (a 4096 x 4096 image). }
  MaximumDataBytes = 64 * 1024 * 1024;

  { What a drop does: copies the data, moves it (the place it came from
    loses it), or links to it. }
  DropEffectCopy = $01;
  DropEffectMove = $02;
  DropEffectLink = $04;

  { --- Window icons ------------------------------------------------------ }

  WindowIconNamed = $01;
  WindowIconPictures = $02;
  MaximumIconPictures = 8;
  MaximumIconSide = 256;
  MaximumIconPictureBytes = 1024 * 1024;
  { The longest icon name (it travels in Text). }
  MaximumIconNameLength = TitleCapacity - 1;

  { --- Window flags ----------------------------------------------------- }

  { A title bar and borders. }
  WindowFramed = $01;
  { The borders can be dragged and the window maximized. }
  WindowResizable = $02;
  { Above every other window (a taskbar). }
  WindowTopmost = $04;
  { Showing it, or clicking it, does not take the keyboard. }
  WindowNoActivate = $08;
  { Below every other window, always (the shell's desktop). It can have
    the keyboard but is never raised over other windows. }
  WindowDesktop = $10;
  { A pop-up (menu, list, tooltip) with no frame: the server rounds its
    corners at the theme's menu radius and gives it a soft shadow, when
    the theme has them (the window draws its own outline along the
    same rounded edge). }
  WindowPopupShape = $20;
  { Not on the shell's taskbar nor in its window lists, though framed
    and owned by none (a tool palette, a splash screen). }
  WindowNoTaskbar = $40;
  { Title buttons left out: minimize, maximize (a resizable window has
    both unless told), close. }
  WindowNoMinimizeButton = $80;
  WindowNoMaximizeButton = $100;
  WindowNoCloseButton = $200;
  { A minimize button on a window whose borders do not drag (a fixed
    size dialog that may still go to the taskbar). }
  WindowMinimizable = $400;
  { The window's own pixels carry alpha (straight, as everything drawn
    here): what it leaves translucent shows the windows behind it, as
    a glass frame does (the Start menu's). Without it the pixels are
    copied as they are and their alpha is ignored. }
  WindowSurfaceAlpha = $800;
  { The flags RequestSetWindowFlags may change after the window is
    made; the frame's own (framed, resizable, pop-up shape, desktop)
    are given once. }
  ChangeableWindowFlags = WindowTopmost or WindowNoActivate or WindowNoTaskbar or WindowNoMinimizeButton or
    WindowNoMaximizeButton or WindowNoCloseButton or WindowMinimizable;

  { --- The shell ---------------------------------------------------------- }

  { What RequestManageWindow does. Activate brings the window forward
    and gives it the keyboard (restoring it if minimized); Minimize hides
    it, the shell keeping it in its list; Restore shows a minimized
    window again, or else gives a maximized one its size back; Maximize
    shows it if minimized and fills its display's work area; Close asks
    its program to close it (EventCloseRequested). A program may manage
    its own windows, the shell any, and any program the windows of the
    programs of its user (root: of all). }
  ManageActivate = 1;
  ManageMinimize = 2;
  ManageRestore = 3;
  ManageMaximize = 4;
  ManageClose = 5;
  { Value: the virtual desktop it goes to (RequestDesktops). }
  ManageMoveToDesktop = 6;
  { Value 1: on every virtual desktop; 0: only on the one shown. }
  ManageAllDesktops = 7;
  { Left, Top, Width, Height: its frame's new place and size (logical
    units of the desktop); no longer maximized or snapped. }
  ManagePlace = 8;
  { Snapped to fill the left or right half of its display's work area,
    or the work area's height at the width it has (the size it had
    comes back when it is restored or dragged away). }
  ManageSnapLeft = 9;
  ManageSnapRight = 10;
  ManageMaximizeVertically = 11;
  { Full screen: the client area covers its whole display, without the
    frame and above the shell's taskbar (a video player); Restore or
    LeaveFullScreen gives it its place back. }
  ManageFullScreen = 12;
  ManageLeaveFullScreen = 13;

  { EventShellWindowChanged's Flags. Visible: on the screen; Minimized:
    hidden by minimizing (it comes back from the taskbar); Active: it or
    a window it owns has the keyboard. }
  ShellWindowVisible = $01;
  ShellWindowMinimized = $02;
  ShellWindowActive = $04;
  ShellWindowMaximized = $08;
  ShellWindowResizable = $10;
  { Its program has not answered the server's EventPing for a while: it
    has stopped serving its windows (busy or stuck). }
  ShellWindowNotResponding = $20;
  { On every virtual desktop. }
  ShellWindowAllDesktops = $40;
  { It asks for the user's attention (RequestFlashWindow). }
  ShellWindowAttention = $80;
  { Snapped to a half or the height of its work area (ManageSnapLeft...). }
  ShellWindowSnapped = $100;
  { Full screen (ManageFullScreen): a game or a film covering its
    display, which the shell does not put anything in front of. }
  ShellWindowFullScreen = $200;

  { What a notification icon shows (drawn by the shell; a click on a
    volume picture opens the shell's volume control, on a network
    picture its list of the network's interfaces). }
  NotificationPictureInformation = 1;
  NotificationPictureWarning = 2;
  NotificationPictureVolume = 3;
  { The wired network, connected: an Ethernet socket. }
  NotificationPictureNetwork = 4;
  { The volume, muted: the loudspeaker crossed out. }
  NotificationPictureVolumeMuted = 5;
  { The wired network: obtaining an address (dots of waiting); the link
    up but no address (a warning sign over it); no link (no cable: a
    grey socket crossed out); no network adapter at all (a grey
    socket). }
  NotificationPictureNetworkConnecting = 6;
  NotificationPictureNetworkLimited = 7;
  NotificationPictureNetworkNoLink = 8;
  NotificationPictureNetworkNone = 9;
  { The program's own picture: RequestSetNotificationIcon carries it
    (Width: its bytes, as DataFormatBgra, at most
    MaximumNotificationPictureSide across; Handle: a section), and the
    shell asks for it (RequestDescribeNotificationIcon). }
  NotificationPictureCustom = 10;
  { Wi-Fi (drawn by the shell; a click opens its list of networks): the
    radio off (the fan crossed out), joining (a grey fan with dots of
    waiting), and connected with 0 to 4 bars of signal (Signal0 + bars). }
  NotificationPictureWirelessOff = 11;
  NotificationPictureWirelessConnecting = 12;
  NotificationPictureWirelessSignal0 = 13;
  NotificationPictureWirelessSignal4 = 17;
  { Bluetooth (drawn by the shell; a click opens its list of devices):
    off (the rune grey, crossed out), on, and with a device connected
    (the rune with a dot on each side). }
  NotificationPictureBluetoothOff = 18;
  NotificationPictureBluetoothOn = 19;
  NotificationPictureBluetoothConnected = 20;
  { The battery (drawn by the shell; a click opens its pop-up): on
    battery filled to 0 to 10 tenths (Battery0 + tenths), plugged in
    with the charging bolt (BatteryCharging0 + tenths), low on battery
    (red, with a warning mark), and its level not known. }
  NotificationPictureBattery0 = 21;
  NotificationPictureBattery10 = 31;
  NotificationPictureBatteryCharging0 = 32;
  NotificationPictureBatteryCharging10 = 42;
  NotificationPictureBatteryLow = 43;
  NotificationPictureBatteryUnknown = 44;
  MaximumNotificationPictureSide = 64;

  { --- Pointer shapes ---------------------------------------------------- }

  PointerArrow = 0;
  { Left and right (a vertical border). }
  PointerResizeHorizontal = 1;
  { Up and down (a horizontal border). }
  PointerResizeVertical = 2;
  { Top left and bottom right. }
  PointerResizeDiagonalDown = 3;
  { Top right and bottom left. }
  PointerResizeDiagonalUp = 4;
  { Where text is typed or selected. }
  PointerTextBeam = 5;
  { The program is busy. }
  PointerBusy = 6;
  { A link or something else to click. }
  PointerHand = 7;
  { Something being moved any way. }
  PointerMove = 8;
  { What is dragged cannot go here. }
  PointerNotAllowed = 9;
  { Picking a point precisely. }
  PointerCrosshair = 10;
  { No pointer shows over it (a video playing, a game drawing its own). }
  PointerHidden = 11;
  PointerShapeCount = 12;
  { Areas of a window with a shape of their own (RequestSetPointerShape). }
  MaximumPointerAreas = 15;
  { The shapes programs give pictures for (RequestCreatePointerPicture)
    are numbered from here; at most MaximumPointerPictures at once. }
  PointerCustomFirst = 64;
  MaximumPointerPictures = 64;
  MaximumPointerPictureSide = 128;
  { A window's shape (RequestSetWindowShape) is at most this many
    rectangles. }
  MaximumShapeRectangles = 4096;

  { --- Mouse settings ---------------------------------------------------- }

  MinimumMouseSpeed = 1;
  NormalMouseSpeed = 10;
  MaximumMouseSpeed = 20;
  MaximumMouseAcceleration = 10;
  MouseLeftHanded = $01;

type
  TWindowMessage = record
    Kind: LongWord;
    Window: LongWord;
    Left: LongInt;
    Top: LongInt;
    Width: LongInt;
    Height: LongInt;
    SurfaceWidth: LongInt;
    SurfaceHeight: LongInt;
    Code: LongWord;
    Value: LongInt;
    Character: LongWord;
    Modifiers: LongWord;
    Flags: LongWord;
    { Not sent: where a message received with a handle keeps it
      (Windowing.Connection, TakeMessageHandle). }
    Reserved: LongWord;
    Text: array[0..TitleCapacity - 1] of Char;
  end;
  PWindowMessage = ^TWindowMessage;

{ A length in logical units in pixels at ScalePercent, rounded. }
function LogicalToPixels(Value: LongInt; ScalePercent: LongWord): LongInt;
function PixelsToLogical(Value: LongInt; ScalePercent: LongWord): LongInt;
{ A format's bit in a set of formats (Flags of RequestOfferData). }
function DataFormatBit(Format: LongWord): LongWord;
{ A message of Kind for Window, every other field zero. }
function NewMessage(Kind, Window: LongWord): TWindowMessage;
{ Copies Text into the message (cut short if it does not fit). }
procedure SetMessageText(var Message: TWindowMessage; const Text: string);
{ The message's text, up to its terminating zero (at most
  TitleCapacity - 1 characters). }
function MessageText(const Message: TWindowMessage): string;
{ Whether Name may name a window's icon (RequestSetWindowIcon): not
  empty, at most MaximumIconNameLength characters, of letters, digits,
  '-', '_' and '.', and not starting with '.' (so never a path). }
function IsValidIconName(const Name: string): Boolean;

implementation

function LogicalToPixels(Value: LongInt; ScalePercent: LongWord): LongInt;
begin
  if Value >= 0 then
    Result := (Value * LongInt(ScalePercent) + 50) div 100
  else
    Result := -((-Value * LongInt(ScalePercent) + 50) div 100);
end;

function PixelsToLogical(Value: LongInt; ScalePercent: LongWord): LongInt;
begin
  if ScalePercent = 0 then
    Exit(Value);
  if Value >= 0 then
    Result := (Value * 100 + LongInt(ScalePercent) div 2) div LongInt(ScalePercent)
  else
    Result := -((-Value * 100 + LongInt(ScalePercent) div 2) div LongInt(ScalePercent));
end;

function DataFormatBit(Format: LongWord): LongWord;
begin
  if (Format = 0) or (Format > 31) then
    Exit(0);
  Result := LongWord(1) shl (Format - 1);
end;

function NewMessage(Kind, Window: LongWord): TWindowMessage;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result.Kind := Kind;
  Result.Window := Window;
end;

procedure SetMessageText(var Message: TWindowMessage; const Text: string);
var
  Count: Integer;
begin
  Count := Length(Text);
  if Count > TitleCapacity - 1 then
    Count := TitleCapacity - 1;
  if Count > 0 then
    Move(Text[1], Message.Text[0], Count);
  Message.Text[Count] := #0;
end;

function MessageText(const Message: TWindowMessage): string;
var
  Count: Integer;
begin
  Count := 0;
  while (Count < TitleCapacity - 1) and (Message.Text[Count] <> #0) do
    Inc(Count);
  SetString(Result, PChar(@Message.Text[0]), Count);
end;

function IsValidIconName(const Name: string): Boolean;
var
  Index: Integer;
begin
  Result := False;
  if (Name = '') or (Length(Name) > MaximumIconNameLength) or (Name[1] = '.') then
    Exit;
  for Index := 1 to Length(Name) do
    if not (Name[Index] in ['a'..'z', 'A'..'Z', '0'..'9', '-', '_', '.']) then
      Exit;
  Result := True;
end;

end.
