# Lazarus: the brief for the FreePascalOS widgetset

This is the brief for the stage that writes the LCL widgetset,
`lcl/interfaces/freepascalos` (`LCLPlatform` `lpFreePascalOS`). The
widgetset maps LCL controls onto the **native** controls of libcontrols
and the windows of libwindowing. It works the way the win32, gtk2 and
qt widgetsets map onto theirs. The interface classes in
`lcl/widgetset/ws*.pp` are the authoritative list of what a widgetset
must implement. `TWidgetSet` (`lcl/interfacebase.pp`) and the LCLIntf
calls (`lcl/include/winapih.inc`, `lclintfh.inc`) are the rest.

The document has these parts:

- the principles of the mapping;
- the tables from each LCL class and `TWS*` method to the native control
  and member that implements it;
- what this stage added to the native libraries;
- what the widgetset is left to emulate, and why;
- what is still missing natively, which the widgetset should not fake.

Lazarus 4.8's sources are the reference. They are read, never copied.

## Principles

**One native object per handle.** Every `TWinControl` handle is one
native `TControl` (libcontrols, `Controls.Base`). A form's handle is
one `TControlWindow` (`Controls.Window`). The widgetset keeps a
`TControl` to `TWinControl` link (the control's `Tag`, or a map), so a
native event finds its LCL control. `TGraphicControl`s have no handle.
The LCL paints them on their parent's canvas, so the parent's native
control must hand the LCL a canvas for its whole area, children
excepted.

**The LCL lays out; the native library places.** The LCL computes every
bound itself (anchors, `Align`, `AutoSize`, constraints, `ChildSizing`)
in pixels. Each native control is placed with
`TControl.PlaceAtPixels(Left, Top, Width, Height)`, which is exact
pixels within the parent's client area. Native docking, anchors and
`AutoSize` then leave the control alone. A form's client size is set
with `TWindow.SetClientPixelSize` and its place with `MoveTo`. `MoveTo`
takes logical units, because the desktop is in logical units across
displays of different scales. The LCL's "preferred size" calls
(`TWSWinControl.GetPreferredSize`) are answered from the native
`PreferredSize` (logical units, scaled to pixels).

**Units.** Inside a window everything is surface pixels. The desktop,
displays, work areas and window positions are logical units (1/96 inch).
Each window has its display's scale and DPI (`TWindow.Scale`, `Dpi`).
`Scaled` and `Unscaled` convert at the scale of the window being served.
`Screen.PixelsPerInch` should be the main display's DPI. A form's
`PixelsPerInch` should be its window's `Dpi`, and `ScaleChanged` should
tell the LCL of a new DPI (`TCustomForm.AutoAdjustLayout`).

**Messages.** Native handlers become LCL messages. The widgetset
overrides nothing in the controls. It hooks the `On...` events every
`TControl` has (see "TControl and TWinControl") and turns each into the
`LM_*` message the LCL expects (`DeliverMessage` in `LCLMessageGlue`).
Asynchronous work (`PostMessage`, `QueueAsyncCall`, `TThread.Synchronize`)
goes through `Windowing.Messages.PostMessage`, which wakes the loop from
any thread.

**Looks.** A control that has no colour or font of its own draws in the
theme, which is Contour by default, with Contour Dark, Sunrise and
Classic selectable. `clDefault` and the `clBtnFace` family map to
`ThemeColor`, so the theme decides. An explicit colour or font maps to
`OwnColor`, `OwnTextColor` and `OwnFont`.

## The application: `TWidgetSet` and the message loop

| LCL | Native |
|---|---|
| `AppInit` | `Windowing.Connection.ConnectToDisplay`. Screen size, DPI and scale from `DescribeDisplay(0)`. |
| `AppRun(ALoop)` | Call `ALoop`. The LCL's loop calls `AppProcessMessages` and `AppWaitMessage`. |
| `AppProcessMessages` | `Windowing.Windows.ProcessPendingEvents`: serves the events, posted messages, timers and watched handles that are ready, and paints, all without waiting. |
| `AppWaitMessage` | `WaitForEvents`: waits for the next thing and serves it. |
| `Application.OnIdle` / `Idle(Wait)` | The LCL calls it between the two above. A loop that is run natively (`RunMessageLoop`, `RunModal`) calls `IdleHandler` before it waits. Setting `Done := False` there polls instead of waiting. |
| `AppTerminate` | `QuitMessageLoop(0)`. `QuitWhenLastWindowCloses := False`, because the LCL decides when to end. |
| `AppMinimize`, `AppRestore`, `AppBringToFront` | `Minimize`, `Restore` or `Activate` on each form's `TControlWindow`, in the LCL's z-order. |
| `AppSetTitle` | Nothing: taskbar buttons show each window's title. |
| `AppSetIcon` | The main form's `TControlWindow.SetIcon`. Windows without an icon show their owner's. |
| `AppSetMainFormOnTaskBar` | `ShownOnTaskbar` on the forms. |
| `AppRemoveStayOnTopFlags`, `AppRestoreStayOnTopFlags` | `StayOnTop := False` and back on each stay-on-top form, around modal dialogs. |
| `Application.HandleException`, `ExceptionHandler` | Nothing native. |
| Requests to end (log off, shutdown) | `Windowing.EndRequests`: set `OnEndRequested` and route it to `Application.MainForm.Close` with `CloseQuery`. |
| `TApplication.ProcessMessages` from a thread | Not allowed, as on every widgetset. Threads post messages. |

### Timers

`SetTimer`, `KillTimer` and `TCustomTimer` (there is no `TWSCustomTimer`:
the LCL calls `WidgetSet.CreateTimer` and `DestroyTimer`) map to
`Controls.Timers.TTimer`. Any number of these share one kernel timer, so
there is no limit like the 32 window timers of `TWindow.StartTimer`.
Make the timer with the form's window as `Owner`, so its ticks arrive at
the window's scale.

### Handles to watch

`AddEventHandler`, `AddPipeEventHandler` and `AddProcessEventHandler`
map to `Windowing.HandleWatches.WatchHandle` (pipes, pseudo-terminal
masters, processes). The handler runs from the loop. `TProcess` with
`poUsePipes` gives pipe handles that work there.

## LCLIntf and the WinAPI-style calls

### Device contexts, canvases and painting

A DC is a record the widgetset keeps. It holds a `Drawing.Canvas.TCanvas`
(a surface, an origin and a clip region) with the selected pen, brush,
font, bitmap and region, the text colour, the background mode, the
window origin and the saved states of `SaveDC`.

| Call | Native |
|---|---|
| `BeginPaint`, `EndPaint`, `LM_PAINT` | The DC for the canvas the native control paints with. On a `TCanvasControl` it is the `PaintContent` / `OnPaintContent` canvas, whose origin is the client area's top left, clipped to it and to what is invalid. On any other control it is the `OnPaint` canvas, whose origin is the control's top left. `GetClipBox` is `RegionBounds(Canvas.Clip)` less the origin. |
| `GetDC(Handle)` outside painting | A DC on the window's `Surface`, its origin at the control (`ControlToWindow`), clipped to the control's `PixelBounds`. What is drawn shows after `InvalidateRect`, or after `Repaint` / `PaintNow`. The LCL draws this way only for transient feedback, and the next paint overwrites it. |
| `GetDC(0)` (the screen) | A DC on a memory bitmap. The screen's pixels are the server's and are not readable. |
| `InvalidateRect`, `InvalidateRgn`, `RedrawWindow` | `TControl.Invalidate`, or `Host.InvalidatePixels(rectangle)` for a part. |
| `UpdateWindow`, `TWinControl.Repaint` | `TControl.Repaint`, which paints the window now. |
| `PaintTo` | `PaintAll` on a canvas over the target bitmap's surface, its origin set so the control lands at (X, Y). |
| `FillRect`, `FrameRect`, `Rectangle`, `RoundRect`, `Ellipse`, `Polygon`, `Polyline`, `PolyBezier`, `Arc`, `Pie`, `Chord`, `LineTo`, `MoveToEx` | libdrawing: `FillRectangle`, `DrawRectangleOutline`, `Drawing.Paths` (paths with lines, Béziers and arcs) filled by `Drawing.PaintFilling` and stroked by `Drawing.Stroking` (widths, joins, caps) and `Drawing.Dashing` (pen styles). Smooth versions are in `Drawing.Smooth*`. |
| `GradientFill`, radial gradient brushes | `FillVerticalGradient`, `FillHorizontalGradient`, and `Drawing.Paints` for gradients in a path. |
| `BitBlt`, `StretchBlt`, `StretchDIBits`, `MaskBlt` | `DrawSurface` (copy or blend, with opacity) and `DrawSurfaceStretched` (`Drawing.Scaling`). A mask becomes the source's alpha before it is drawn. |
| `SetROP2` (`pmXor`, `pmNot`), `R2_NOTXORPEN` | Emulated: see "Left for the widgetset". |
| `CreateRectRgn`, `CreateRoundRectRgn`, `CreateEllipticRgn`, `CreatePolygonRgn`, `CombineRgn`, `OffsetRgn`, `PtInRegion`, `RectInRegion`, `EqualRgn`, `GetRgnBox` | `Drawing.Regions` (`TRegion`: union, subtraction, intersection and offset of rectangle lists). A non-rectangular region becomes rectangles, a span list from `Drawing.Rasterizer`. |
| `SelectClipRgn`, `ExtSelectClipRgn`, `IntersectClipRect`, `ExcludeClipRect` | `SetCanvasClip`, `NarrowCanvasClip`, `SubtractRectangleFromRegion` on the DC's canvas. |
| `SetWindowOrgEx`, `SetViewportOrgEx`, `MoveWindowOrgEx`, `GetDCOriginRelativeToWindow` | `SetCanvasOrigin`. |
| `SetMapMode`, world transforms | Only `MM_TEXT`. `Drawing.Transforms` can do the rest if a component needs it. |
| `CreateBitmap`, `CreateCompatibleBitmap`, `CreateDIBSection`, `RawImage_*` | `Drawing.Surfaces.TSurface`: 32-bit `$AARRGGBB`, straight alpha in images and premultiplied where `Drawing.Compositing` says. `RawImage_DescriptionFromDevice` describes BGRA, 32 bits per pixel, top-down. |
| `CreateCompatibleDC`, `SelectObject(bitmap)` | A DC whose canvas is over the bitmap's surface. |
| `GetDeviceCaps` | `LOGPIXELSX/Y`: the window's or screen's DPI. `BITSPIXEL`: 32. `HORZRES/VERTRES`: the display's pixels. |
| `GetPixel`, `SetPixel` | `Surface.Pixels` directly, or `DrawPixel`. |

### Text and fonts

| Call | Native |
|---|---|
| `CreateFontIndirect(Ex)` | A `TControlFont` (`Controls.ControlLooks`): a family (`TFontFamily`: the theme's text family, its monospaced family, or DejaVu Sans Mono), a size in tenths of a point, bold, and the styles italic, underline and strike-out. `ResolveFace` gives the `PFontFace` at the DPI being served. `lfHeight` in pixels converts to points at the DC's DPI. `fpFixed` and monospace family names map to `FontFamilyFixed`. |
| `TextOut`, `ExtTextOut`, `ExtUTF8Out`, `DrawText` | `Controls.ControlLooks.DrawStyledText` and `DrawStyledTextInBox` (italic is a synthetic oblique, `Font.Text.DrawSlantedText`; underline and strike-out are lines at the face's metrics). Plain text goes through `Font.Text.DrawText` and `DrawTextPrecisely` (subpixel positions). Wrapping uses `Controls.TextWrap`, "..." uses `DrawTextInBox`, and a mnemonic underline uses `DrawMnemonicTextInBox`. |
| `GetTextExtentPoint`, `GetTextExtentExPoint`, `GetCharABCWidths` | `Font.Text.MeasureText` and `CharacterAdvance`, `Controls.Text.TextWidth`, and `CharacterOffsets` for per-character positions. |
| `GetTextMetrics` | `TFontFace`'s `Height`, `Ascent` (descent is `Height - Ascent`), `Width` (the widest advance, every advance for a monospaced face), `UnderlineTop` and `UnderlineThickness`. |
| `EnumFontFamiliesEx`, `Screen.Fonts` | `Windowing.Fonts.FamilyName` of the three families. Other installed families cannot be chosen yet (see "Still missing"). |
| `FontIsMonoSpace` | `FontFamilyFixed` and `FontFamilyMono` faces. |

### Windows, positions and states

| Call | Native |
|---|---|
| `SetWindowPos`, `MoveWindow` | Child controls: `PlaceAtPixels` and z-order. Forms: `MoveTo` (logical units), `SetClientPixelSize`, and `Activate` for `HWND_TOP`. `HWND_TOPMOST` / `HWND_NOTOPMOST` set `StayOnTop`. |
| `GetWindowRect`, `GetWindowSize`, `GetClientRect`, `GetClientBounds` | Children: `PixelBounds` (relative to the parent's `PixelBounds`) and `ClientArea`. Forms: `OuterBounds` (frame included, logical units; scale it to pixels at the window's scale), `ClientWidth` and `ClientHeight`, `PixelWidth` and `PixelHeight`. The frame round the client area is `FrameExtents`. |
| `ClientToScreen`, `ScreenToClient` | `ControlToWindow` and `WindowToControl` inside the window, then `TWindow.SurfaceToScreen` and `ScreenToSurface`. |
| `ShowWindow(SW_SHOW / HIDE / MINIMIZE / MAXIMIZE / RESTORE)`, `IsIconic`, `IsZoomed` | `Show`, `Hide`, `Minimize`, `Maximize`, `Restore`, and `WindowState` (`WindowStateNormal`, `WindowStateMinimized`, `WindowStateMaximized`), which the server reports however the state changed (`StateChanged`, `EventWindowState`). |
| `IsWindowVisible`, `IsWindowEnabled`, `EnableWindow` | Controls: `Visible`, `Enabled`. Forms: `TWindow.Visible`, which follows the server (hidden with its owner, minimized), and `Enabled`, which the server enforces. |
| `SetParent`, `GetParent` | `TControl.Parent` (writable: a control and its children move to another parent, even in another window). |
| `SetFocus`, `GetFocus`, `GetActiveWindow`, `SetActiveWindow`, `SetForegroundWindow` | `TControl.SetFocus`, the window's `FocusedControl`, `TWindow.Active`, `Activate`. |
| `SetCapture`, `ReleaseCapture`, `GetCapture`, `LM_CAPTURECHANGED` | `TControl.SetCapture(True/False)`, `HasCapture`, `Host.CapturedControl`, and `PointerCaptureLost` (the control that held the capture hears when it loses it). |
| `WindowFromPoint` | The window under a desktop point is the server's to know. Within a window it is `Root.ControlAt(X, Y)`. |
| `SetProp`, `GetProp`, `RemoveProp` | The widgetset's own map. |
| `GetWindowLong(GWL_STYLE)` etc. | The widgetset's own record per handle. |

### Scrolling

| Call | Native |
|---|---|
| `SetScrollInfo`, `GetScrollInfo`, `SetScrollPos`, `SetScrollRange`, `GetScrollPos`, `GetScrollRange` | `TControl.SetScrollInfo(Axis, Info)` and `GetScrollInfo` (`Controls.ScrollInfo.TScrollInfo`). The LCL's `nMax` is inclusive, so use `ScrollInfoFromInclusive` and `InclusiveMaximum`. `TCanvasControl` takes the whole range from the program. List boxes, tree views, list views, text views and scrolling panels give their own range and take a new position. A `TScrollBar` takes everything. |
| `ShowScrollBar`, `EnableScrollBar`, `GetScrollbarVisible` | `TCanvasControl.ScrollBarShown[Axis]` (`ScrollBarWhenNeeded`, `ScrollBarAlways`, `ScrollBarNever`). |
| `LM_VSCROLL`, `LM_HSCROLL` | `OnScroll(Sender, Axis, Action, Position)`: `ScrollLineBack` and `ScrollLineForward` to `SB_LINEUP` and `SB_LINEDOWN`, `ScrollPageBack` and `ScrollPageForward` to `SB_PAGEUP` and `SB_PAGEDOWN`, `ScrollThumbTrack` to `SB_THUMBTRACK`, `ScrollThumbPosition` to `SB_THUMBPOSITION`, `ScrollToStart` and `ScrollToEnd` to `SB_TOP` and `SB_BOTTOM`, `ScrollEnded` to `SB_ENDSCROLL`. A list's own bar reports on the list's `OnScroll` (`TScrollBar.ReportsToParent`). |
| `ScrollWindowEx`, `ScrollWindow`, `TWSWinControl.ScrollBy` | Invalidate the scrolled area. `TCanvasControl.ScrollContent(DeltaX, DeltaY)` moves the children in pixels. There is no blit: the content is painted again. |
| `GetScrollBarSize`, `SM_CXVSCROLL` | `Scaled(Theme.ScrollBarWidth)`. |

### The caret

| Call | Native |
|---|---|
| `CreateCaret(Handle, Bitmap, Width, Height)` | `TControl.CreateCaret(Width, Height)`. |
| `SetCaretPos`, `SetCaretPosEx`, `GetCaretPos` | `SetCaretPosition(X, Y)` and `CaretPosition`, in the control's own pixels. For a `TCanvasControl`, add its client area's offset (`ClientArea.Left/Top`). |
| `ShowCaret`, `HideCaret`, `DestroyCaret` | `ShowCaret`, `HideCaret`, `DestroyCaret`. |
| Blinking, focus | The window's `TWindowCaret` (`Controls.Caret`). It blinks every `CaretBlinkTime`, shows only while the control has the focus and the window is active, and draws by inverting the pixels under it. `GetCaretRespondToFocus` is True. |

### Input: keys, pointer, wheel

| LCL | Native |
|---|---|
| `LM_KEYDOWN`, `LM_KEYUP`, `LM_CHAR`, `LM_UTF8CHAR`, `LM_SYSKEYDOWN` | `OnKeyDown(Sender, Code, Character, Modifiers, Handled)` and `OnKeyUp`. `Code` is the scan code with `KeyCodeExtended` (`Controls.Keys` names them). The widgetset maps codes to `VK_*` with its own table. `Character` is the typed code point, so send `LM_KEYDOWN`, then `LM_CHAR` or `LM_UTF8CHAR` if it is not 0, and set `Handled` from the LCL's answer. Alt held means `LM_SYS*`. |
| `TCustomForm.KeyPreview` | `TControlWindow.OnKeyPreview`, which sees every key before accelerators and the focused control. |
| `GetKeyState`, `GetAsyncKeyState` | `HeldModifiers` (Shift, Ctrl, Alt, AltGr, Super, the locks) and `HeldButtons` (bit N for button N) from the newest event. |
| `LM_LBUTTONDOWN` .. `LM_XBUTTONUP`, `LM_MOUSEMOVE` | `OnPointerDown`, `OnPointerUp`, `OnPointerMove` (own pixels, button: `ButtonLeft`, `ButtonRight`, `ButtonMiddle`, `ButtonFourth`, `ButtonFifth`). The shift state comes from `HeldModifiers`. |
| `LM_LBUTTONDBLCLK`, `ssDouble`, `ssTriple`, `ssQuad` | `ClickCount` during the press (2, 3 or 4) and `OnDoubleClick`. The window counts clicks with `Windowing.InputMetrics.CountClick` (`DoubleClickTime`, `DoubleClickDistance`, the server's for title bars too). `GetDoubleClickTime` is `DoubleClickTime`. |
| `CM_MOUSEENTER`, `CM_MOUSELEAVE` | `OnPointerEnter`, `OnPointerLeave`. |
| `LM_MOUSEWHEEL`, `LM_MOUSEHWHEEL` | `OnWheel(Sender, X, Y, Steps, Horizontal, Modifiers, Handled)`. One step is `WHEEL_DELTA` (120). The server sends the wheel's axis (`WheelVertical`, `WheelHorizontal`), the pointer's place and the modifiers. `SPI_GETWHEELSCROLLLINES` is `WheelScrollLines`. |
| `LM_CONTEXTMENU` | `OnContextMenu(Sender, X, Y, FromKeyboard)`: a right click let go, Shift+F10 or the menu key. |
| `GetCursorPos` | `Windowing.Displays.DescribePointer` (desktop, logical units, from the server, whatever window the pointer is over). |
| `SetCursor`, `Screen.Cursor`, `TWSWinControl.SetCursor` | `TControl.PointerShape` per control, or `TControlWindow.PointerShapeOverride` for the whole window (`Screen.Cursor` on every form). Cursor mapping: `crDefault`/`crArrow` to `PointerArrow`, `crIBeam` to `PointerTextBeam`, `crHourGlass`/`crSQLWait`/`crAppStart` to `PointerBusy`, `crHandPoint` to `PointerHand`, `crSizeAll`/`crDrag` to `PointerMove`, `crNo`/`crNoDrop` to `PointerNotAllowed`, `crCross` to `PointerCrosshair`, `crSizeWE`/`crHSplit` to `PointerResizeHorizontal`, `crSizeNS`/`crVSplit` to `PointerResizeVertical`, `crSizeNWSE` to `PointerResizeDiagonalDown`, `crSizeNESW` to `PointerResizeDiagonalUp`, `crNone` to `PointerHidden`. |
| Drag threshold (`Mouse.DragThreshold`) | `Windowing.InputMetrics.DragThreshold`. |
| Hover time (`Application.HintPause`) | `HoverTime`. |

### Messages, clipboard, monitors, system metrics

| Call | Native |
|---|---|
| `PostMessage`, `SendMessage` to a handle | `Windowing.Messages.PostMessage` / `DeliverMessage` to the handle's `TControl` (a `TMessageReceiver`). Codes from `MessageUser` up are the program's. |
| `ClipboardRegisterFormat(MimeType)` | `Windowing.DataTransfer.RegisterDataFormat(Name)`. The server numbers the name the same for every program. `text/plain`, `image/png` and `text/uri-list` give the built-in formats. |
| `ClipboardFormatToMimeType` | `DataFormatName` / `RegisteredFormatName`. |
| `ClipboardGetOwnerShip(Type, FormatCount, Formats, OnRequest)` | A `TDataOffer` subclass with `AddLater` for each format, rendered by asking the LCL's `OnRequest` in `Render`. Then `Windowing.Clipboard.WriteClipboard(Offer)`. The primary selection has no native counterpart (see "Still missing"). |
| `ClipboardGetData`, `ClipboardGetFormats` | `ReadClipboard(Format, Data)`, `ClipboardFormats` (a set of `DataFormatBit`s), `ClipboardHasFormat`. |
| `EnumDisplayMonitors`, `GetMonitorInfo`, `MonitorFromPoint`, `MonitorFromRect`, `MonitorFromWindow`, `Screen.Monitors` | `Windowing.Displays`: `CountDisplays`, `DescribeDisplay` (pixels, DPI, scale, place on the desktop), `DescribeWorkArea`, `DisplayRectangles`, `DisplayAtPoint`, `DisplayForArea` (for `MonitorFromWindow` pass the window's `OuterBounds`). `GetDpiForMonitor` is `DescribeDisplay`'s `Dpi`. |
| `GetSystemMetrics` | `SM_CXSCREEN`/`CY`: display 0. `SM_CXVSCROLL`: `Theme.ScrollBarWidth`. `SM_CYCAPTION`: `Theme.TitleHeight`. `SM_CXFRAME`/`SM_CXBORDER`: `Theme.BorderWidth`. `SM_CXDOUBLECLK`: `DoubleClickDistance`. `SM_CXDRAG`: `DragThreshold`. `SM_CXICON`: 32. `SM_CXSMICON`: 16. `SM_CXCURSOR`: 32. Logical units are scaled at the display's scale. |
| `GetSysColor` | `Windowing.Theme.Theme`'s colours: `Face`, `FaceText`, `Field`, `FieldText`, `Selection`, `SelectionText`, `DisabledText`, `Highlight`, `Shadow`, `DarkShadow`, the title colours, `TooltipBack`/`TooltipText`, `Accent`. Keep the widgetset's table in step with `ThemeChanged`. |
| `SystemParametersInfo(SPI_GETWORKAREA)` | `DescribeWorkArea(0)`. |
| `MessageBox`, `PromptUser`, `NotifyUser` | `Controls.MessageBoxes.ShowMessageBox` / `ShowChoiceBox` (signs, buttons, a default and a cancel button). |

## The control classes

### TControl and TWinControl (`wscontrols.pp`)

| LCL / `TWS*` | Native (`TControl`, `Controls.Base`) |
|---|---|
| `TWSWinControl.CreateHandle` | The native class (tables below) made with the parent's native control as `AParent` (`TControl.Create`). A control without a parent yet is made under the form's root and moved when it gets one. |
| `DestroyHandle` | `Free`. The window lets go of focus, hover, capture, drag and caret (`ControlRemoved`). |
| `SetBounds`, `SetPos`, `SetSize`, `AdaptBounds` | `PlaceAtPixels`. |
| `GetPreferredSize` | `PreferredSize` (logical units) scaled. |
| `GetClientBounds`, `GetClientRect`, `GetDefaultClientRect` | `ClientArea` (less border, padding and a scrolling control's bars). |
| `ShowHide` | `Visible` (`OnVisibleChanged` follows). |
| `SetText`, `GetText`, `GetTextLen` | `Text`, plus the class's own (an edit box's text, a memo's `AllText`). |
| `SetColor` | `OwnColor` (`ThemeColor` for `clDefault`). |
| `SetFont` | `OwnFont` and `OwnTextColor` (`TFont.Color`). |
| `SetCursor` | `PointerShape`. |
| `SetBorderStyle` | `TCanvasControl.Border` (`CanvasBorderField` for `bsSingle`). Native fields always have their frame. |
| `SetChildZPosition`, `SetZPosition` | `ChildIndex`, `BringToFront`, `SendToBack`. |
| `Invalidate`, `Repaint` | `Invalidate`, `Repaint`. |
| `PaintTo` | `PaintAll` on a canvas over the DC's bitmap. |
| `ScrollBy` | `TCanvasControl.ScrollContent`. |
| `CanFocus`, `SetFocus` (LCLIntf) | `CanFocus`, `Enabled`, `Visible`; `SetFocus`. |
| `TabStop`, `TabOrder` | `StopsAtTab`, `TabOrder` (`Controls.TabOrdering`: each parent's children in their numbers' order, ties by creation). The LCL also does its own `SelectNext`, so `StopsAtTab` only matters when the window moves the focus natively. |
| `Enabled` | `Enabled` (`OnEnabledChanged`). |
| `ConstraintsChange` | Nothing: the LCL applies constraints itself. A form's constraints go to `SetSizeLimits`. |
| `SetBiDiMode` | Not supported (see "Still missing"). |
| `SetShape` | Not supported for children. Forms: see "Still missing". |
| `DefaultWndHandler` | Nothing: native default behaviour already ran. |
| `GetDoubleBuffered` | True. Every window paints into its own surface and shows it whole. |
| `TWSControl.GetCanvasScaleFactor` | 1.0, because canvases are in pixels. |
| `CM_ENTER`, `CM_EXIT`, `LM_SETFOCUS`, `LM_KILLFOCUS` | `OnEnter(Sender, Previous)` and `OnExit(Sender, Next)`. |
| `CM_PARENTCHANGED` | `OnParentChanged`. |
| `LM_SIZE`, `LM_MOVE` | `OnResize` (after every layout of the control). |
| `LM_DROPFILES`, `TCustomForm.AllowDropFiles` | The root control's `OnDragOver` / `OnDragDrop` for `DragFormatFileList` (system drags, `Controls.SystemDrag`). |

**`TCustomControl`** (and every LCL class that draws itself) maps to
**`TCanvasControl`** (`Controls.CanvasControl`). It has:

- a frame or none (`Border`);
- erasing with `OwnColor` or the face, or none (`ErasesBackground` False for `csOpaque`);
- `OnPaintContent` for `LM_PAINT` on a canvas over the client area;
- scroll bars the program describes (`SetScrollInfo`) with `OnScroll` for `LM_*SCROLL`;
- the wheel as line actions unless `OnWheel` takes it;
- the focus on a click;
- the caret.

**`TGraphicControl`s** are painted by the LCL from their parent's
paint. The parent is a `TCanvasControl`, so the LCL's canvas reaches the
whole client area.

### Forms (`wsforms.pp`)

| LCL / `TWSCustomForm` | Native (`TControlWindow` / `TWindow`) |
|---|---|
| `CreateHandle` | `TControlWindow.Create(Caption, Left, Top, Width, Height, Flags, Owner)`. `Flags` come from `Windowing.WindowGeometry.WindowFlagsForBorder` (see below). `Owner` is the popup parent or the owner form (see `SetRealPopupParent`). The window starts hidden. |
| `SetFormBorderStyle` | `bsNone` to `BorderNone`, `bsSingle` to `BorderFixed`, `bsSizeable` to `BorderSizable`, `bsDialog` to `BorderDialog`, `bsToolWindow` to `BorderTool`, `bsSizeToolWin` to `BorderSizableTool`. Framed and resizable are given once, so a change between framed and frameless, or fixed and sizable, recreates the handle (`RecreateWnd`, as the qt widgetset does for some). |
| `SetBorderIcons` | `biMinimize`, `biMaximize` and `biSystemMenu` (the close button) go into `WindowFlagsForBorder`'s wishes and change at run time with `SetFlags` (`WindowNoMinimizeButton`, `WindowNoMaximizeButton`, `WindowNoCloseButton`, `WindowMinimizable`). `biHelp` is not shown. |
| `SetFormStyle(fsStayOnTop, fsSystemStayOnTop)` | `StayOnTop := True` (`WindowTopmost`, changed at run time). `fsNormal` is False. `fsMDIForm` and `fsMDIChild` act as `fsNormal` (see "Still missing"). |
| `SetShowInTaskbar` | `ShownOnTaskbar` (`WindowNoTaskbar`). Only framed windows that no other window owns are listed. |
| `SetIcon` | `TControlWindow.SetIcon(images)`, a few sizes of the `TIcon`. |
| `ShowModal` | `Windowing.Windows.BeginModal(Window)` (keep the `TModalState`), then `Show` and `Activate`. The LCL runs its own loop (`AppProcessMessages` / `AppWaitMessage`) until `ModalResult` is set, then `CloseModal`. |
| `CloseModal` | `EndModal(State)`: the windows it disabled are enabled again. |
| `SetModalResult` | Nothing native. |
| `SetRealPopupParent` | `TWindow.Owner`: the window stays above its owner, goes with it when hidden or minimized, and shows its icon. |
| `SetAlphaBlend` | Not supported (see "Still missing"). |
| `SetZPosition` | `Activate` for the top. The server owns the stacking order. |
| `SetAllowDropFiles` | See `LM_DROPFILES` above. |
| `GetDefaultDoubleBuffered` | True. |
| `Constraints` (`MinWidth` ... `MaxHeight`) | `SetSizeLimits` (logical units): the server keeps them while borders are dragged. |
| `WindowState` | `Minimize`, `Maximize`, `Restore`. Read back as `WindowState`, reported as `StateChanged`. A snapped window (`WindowSnapped`) is `wsNormal`. |
| `Position` (`poScreenCenter` etc.) | The LCL computes it from `Screen.WorkAreaRect` and the monitors (above). |
| Close button, Alt+F4 | `CloseRequested` becomes `LM_CLOSEQUERY`. Do not call the inherited handler, which frees the window. |
| Activation | `ActiveChanged` (`Active`) becomes `LM_ACTIVATE`. |
| `LM_SIZE` with `SIZE_MINIMIZED` / `SIZE_MAXIMIZED` | `StateChanged`. |
| Moved by the user | `Moved` (`ScreenLeft`, `ScreenTop`, the client area's place) becomes `LM_MOVE`. |
| DPI change | `ScaleChanged` (`Scale`, `Dpi`) becomes `LM_DPICHANGED`. |
| MDI: `ActiveMDIChild`, `Cascade`, `Tile`, `ArrangeIcons`, `Next`, `Previous`, `MDIChildCount`, `GetMDIChildren`, `GetClientHandle` | Not supported (see "Still missing"). |
| `THintWindow` (`TWSHintWindow`) | A frameless `TControlWindow` with `WindowNoActivate or WindowTopmost or WindowPopupShape`, owned by the form. The LCL paints it. |
| `TWSScrollingWinControl`, `TScrollBox`, `TFrame` | `TCanvasControl` with `ScrollBarShown` and `SetScrollInfo` from the LCL's `HorzScrollBar` / `VertScrollBar`, and `ScrollContent` for the children. |

### Standard controls (`wsstdctrls.pp`)

| LCL | Native class | `TWS*` methods |
|---|---|---|
| `TButton` | `TButton` (`Controls.Buttons`) | `SetDefault`: `IsDefault` and the window's `DefaultControl` (`Cancel` to `CancelControl`). `SetShortCut`: a mnemonic in the caption, or `AddAccelerator` on the window. `OnClick` from `OnClick`. |
| `TCheckBox` | `TCheckBox` (`Controls.Toggles`) | `RetrieveState` / `SetState`: `State` (`CheckUnchecked`, `CheckChecked`, `CheckMixed`), with `AllowMixed` for `AllowGrayed`. `SetAlignment`: `MarkOnRight` for `taLeftJustify`. Click and state change from `OnClick` and `OnChange`. |
| `TRadioButton` | `TRadioButton` | As the check box. One checked among the siblings that are radio buttons (the LCL groups by parent too). |
| `TToggleBox` | `TButton` with `StaysDown` | State: `Down`. A toggle is a change (`OnChange`) and a click. |
| `TLabel` | (LCL-drawn `TGraphicControl`) | None: the LCL paints it. |
| `TStaticText` | `TLabel` (`Controls.Labels`) | `SetAlignment`: `Alignment`. `SetStaticBorderStyle`: not native, so put it in a `TPanel` with `Edge` (`PanelSunken` for `sbsSunken`, `PanelRaised`, `PanelFlat` with an outline). `ShowAccelChar`: `ShowsMnemonic`. |
| `TEdit` | `TEditBox` (`Controls.EditBox`) | `SetMaxLength`: `MaximumLength`. `SetPasswordChar` / `SetEchoMode`: `HidesText` and `MaskCharacter` (`emNone` shows no characters: mask with a space). `SetReadOnly`: `ReadOnly`. `SetCharCase`: `CharacterCase`. `SetNumbersOnly`: `NumbersOnly`. `SetAlignment`: `Alignment`. `SetTextHint`: `Placeholder`. `SetHideSelection`: `HideSelection`. `GetSelStart`, `GetSelLength`, `SetSelStart`, `SetSelLength`: `SelectionStart`, `SelectionLength`, `SelectRange`. `SetSelText`: `ReplaceSelectedText`. `GetCaretPos` / `SetCaretPos`: `CaretPosition` (X; Y is 0). `GetCanUndo`, `Undo`: `CanUndo`, `Undo`. `Cut`, `Copy`, `Paste`: `CutToClipboard`, `CopyToClipboard`, `PasteFromClipboard`. Changes from `OnChange`. |
| `TMemo` | `TTextEdit` (`Controls.TextEdit`) | `GetStrings`: `Lines`, or `AllText` / `SetAllText`. `AppendText`: `AppendText`. `SetWordWrap`: `WordWrap`. `SetWantTabs`: `AcceptTabs`. `SetWantReturns`: `AcceptReturns`. `SetReadOnly`, `SetMaxLength`: `ReadOnly`, `MaximumLength`. `SetScrollbars`: the vertical bar is native and shows when needed; without word wrap a long line scrolls sideways with the caret. Selection: `OffsetOf` and `PositionOfOffset` between the LCL's offsets and `SelectionStart` / `SelectRange`. `GetCaretPos` / `SetCaretPos`: `CaretLine`, `CaretColumn`, `SelectRange`. Undo: `CanUndo`, `Undo`. Changes from `OnChange`; the caret from `OnCaretMoved`. |
| `TListBox` | `TListBox` (`Controls.ListBox`) | `GetStrings`: `Items`. `SetItemIndex` / `GetItemIndex`: `ItemIndex`. `SetSelectionMode(ExtendedSelect, MultiSelect)`: `ExtendedSelect`, `MultiSelect`. `SelectItem`, `GetSelected`, `GetSelCount`, `SelectRange`: `Selected[]`, `SelectedCount`, `SelectRange`. `SetTopIndex` / `GetTopIndex`: `TopIndex`. `GetItemRect`: `ItemRectangle`. `GetIndexAtXY`: `ItemAt(Y)`. `SetStyle(lbOwnerDrawFixed)`: `OnDrawItem` and `FixedItemHeight`. `SetSorted`: `Items.Sorted`. Double click from `OnActivate` and `OnDoubleClick`. `lbOwnerDrawVariable`, `SetColumnCount`, `SetScrollWidth`: see "Left for the widgetset". |
| `TCheckListBox` (`wschecklst.pp`) | `TCheckedListBox` (`Controls.CheckedListBox`) | `GetState` / `SetState`: `State[]`, with `AllowMixed`. Changes from `OnItemCheck`. `SetItemEnabled`, `SetHeader`: see "Left for the widgetset". |
| `TComboBox` | `TComboBox` (`Controls.ComboBox`) | `SetStyle`: `csDropDown` and `csSimple` set `Editable` True, `csDropDownList` sets it False, `csOwnerDrawFixed` and `csOwnerDrawVariable` add `OnDrawItem`. `GetItems`: `Items`. `GetItemIndex` / `SetItemIndex`: `ItemIndex`. `GetDroppedDown` / `SetDroppedDown`: `DroppedDown`, `DropDown`, `CloseUp`. `SetDropDownCount`: `DropDownCount`. `GetMaxLength` / `SetMaxLength`, `GetSelStart`, `GetSelLength`, `SetSelStart`, `SetSelLength`, `SetReadOnly`, `SetTextHint`: on `EditBox` (editable only). `Sort`: `Items.Sorted`. `SetItemHeight`: the list's height follows the font. Events: `OnChange`, `OnDropDown`, `OnCloseUp`. |
| `TGroupBox` | `TGroupBox` (`Controls.Panels`) | Caption: `Text`. Children go inside its frame (`ContentPadding` and `HeaderHeight`). Colours: `OwnColor`, `OwnTextColor`. |
| `TScrollBar` | `TScrollBar` (`Controls.ScrollBar`) | `SetParams`: `SetScrollInfo` (min, max, page, position) and `Step` for `SmallChange`. `SetKind`: `Kind`. Messages from `OnScroll`. `LargeChange` is the page. |

### Common controls (`wscomctrls.pp`)

| LCL | Native class | `TWS*` methods |
|---|---|---|
| `TPageControl`, `TTabControl` (`TWSCustomTabControl`) | `TTabControl` (`Controls.TabControl`) | `AddPage(Child, Index)`: `AdoptPage(child's native control, Index)`, so the `TTabSheet`'s own handle becomes the page. `MovePage`: `MovePage`. `RemovePage`: `RemovePage`. `SetPageIndex`: `PageIndex`. `SetTabCaption`: `PageCaption[]`. `SetImageList`: `Images` and `PageImageIndex[]`. `GetTabIndexAtPos`: `TabIndexAt`. `GetTabRect`: `TabBounds`. `ShowTabs`: `ShowTabs`. `GetCapabilities`: none of the extras. `SetTabPosition`: top only (see "Still missing"). A tab chosen fires `OnChange`. |
| `TStatusBar` | `TStatusBar` (`Controls.StatusBar`) | `Update` / `PanelUpdate`: `SetPanels(widths)`, `PanelText[]`, `PanelAlignment[]`. `SimplePanel` / `SimpleText`: `ShowsSimpleText`, `SimpleText`. `psOwnerDraw` panels: `OnDrawPanel`. `SetSizeGrip`: `ShowsSizeGrip`. Panel bevels follow the theme. |
| `TListView` | `TListView` (`Controls.ListView`) | `ColumnInsert`, `ColumnDelete`, `ColumnSetCaption`, `ColumnSetWidth`, `ColumnGetWidth`: `AddColumn`, `ColumnWidth`. Columns can only be added at the end, so the widgetset rebuilds the columns when one is inserted or deleted. `ColumnSetAlignment`: `ColumnAlignment[]`. `ColumnSetSortIndicator`: `SortByColumn`'s arrow. `ItemInsert`, `ItemDelete`, `ItemSetText`: `AddRow`, `DeleteRow`, `Cells[]`. `ItemSetImage`: `Items[].ImageIndex`. `ItemSetStateImage`: `StateIndex`. `ItemSetChecked` / `ItemGetChecked`: `Items[].Checked`. `ItemSetState` / `ItemGetState` (`lisSelected`, `lisFocused`): `Selected[]`, `ItemIndex`. `ItemDisplayRect`: `ItemBounds`, `IconBounds`, `CaptionBounds`. `ItemShow`: `ItemIndex` (scrolls to it). `GetItemAt`: `ItemAt`. `GetSelCount`: `SelectedCount`. `GetFocused` / `GetSelection`: `ItemIndex`. `GetTopItem`: `TopIndex`. `GetVisibleRowCount`: `VisibleRowCount`. `SelectAll`: `SelectAll` / `ClearSelection`. `SetViewStyle`: `ViewMode` (`vsReport` to `ViewDetails`, `vsList` to `ViewList`, `vsSmallIcon` to `ViewSmallIcons`, `vsIcon` to `ViewLargeIcons`). `SetImageList`: `Images`. `SetOwnerData`, `SetItemsCount`: `OwnerData`, `VirtualCount`, `OnRequestItem` (the LCL's `OnData`), `RefreshItems`. `SetProperty`: `lvpCheckboxes` to `Checkboxes`, `lvpGridLines` to `GridLines`, `lvpShowColumnHeaders` to `ShowColumnHeaders`, `lvpMultiSelect` to `MultiSelect`, `lvpReadOnly` (no `EditItem`). `SetSort`: `SortByColumn` / `SortWith`, and the LCL's own sort for `stData`. Custom drawing (`OnCustomDrawItem` / `OnDrawItem`, `OwnerDraw`): `OnDrawItem`. Events: `OnChange` (selection), `OnColumnClick`, `OnActivate` (double click), `OnEdited`, `OnItemChecked`, `OnStartDrag`. |
| `TProgressBar` | `TProgressBar` (`Controls.ProgressBar`) | `ApplyChanges`, `SetPosition`: `Minimum`, `Maximum`, `Position`. `SetStyle(pbstMarquee)`: `Marquee`. `Orientation` other than horizontal and `BarShowText`: see "Still missing". |
| `TTrackBar` | `TSlider` (`Controls.Slider`) | `ApplyChanges`: `SetRange`, `PageStep` (`PageSize`), `TickStep` (`Frequency`). `SetPosition` / `GetPosition`: `Position`. `SetTickStyle`: `TickStep` 0 for none. Changes from `OnChange`; the drag's end from `OnRelease`. Vertical orientation, selection range and `Reversed`: see "Still missing". |
| `TUpDown` | (LCL-drawn `TCustomControl`) | `TCanvasControl`. The LCL implements it with its own buttons. |
| `TToolBar`, `TToolButton` | (LCL-drawn) | `TCanvasControl` for the bar. Buttons are LCL graphic controls, as on gtk2 and qt. |
| `TTreeView` | (LCL-drawn `TCustomControl`) | `TCanvasControl` with `Border`, scroll bars, `OnScroll`, the caret off, the wheel. The LCL paints, hit-tests and edits it on every widgetset, so the native `TTreeView` is not used. |
| `THeaderControl` | (LCL-drawn) | `TCanvasControl`. |
| `TCalendar` (`wscalendar.pp`) | `TCalendar` (`Controls.Calendar`) | `GetDateTime` / `SetDateTime`: its date. `SetMinMaxDate`: `MinDate`, `MaxDate`. `SetDisplaySettings`: `ShowWeekNumbers`, `ShowToday`, `FirstDayOfWeek`. `HitTest`, `GetCurrentView`: not native; answer `cpDate`, `cvMonth`. |
| `TDateTimePicker` | (LCL-drawn in `DateTimePicker` package) | Could use `TDateTimePicker` (`Controls.DateTimePicker`) natively later. |

### Extra controls (`wsextctrls.pp`)

| LCL | Native |
|---|---|
| `TPanel` (`TWSCustomPanel`) | `TCanvasControl` (the LCL paints bevels and caption). It could later map onto `TPanel` with `Edge` for `BevelOuter`. |
| `TSplitter`, `TShape`, `TPaintBox`, `TImage`, `TBevel`, `TLabeledEdit`'s label | LCL-drawn on the parent's canvas. |
| `TNotebook`, `TPage` | `TCanvasControl` pages, shown one at a time by the LCL (or `TTabControl` with `ShowTabs := False`). |
| `TRadioGroup`, `TCheckGroup` | Native `TGroupBox` holding native radio buttons and check boxes, which the LCL makes. |
| `TCustomTrayIcon` | `Windowing.Notifications`: `ShowNotification` for `ShowBalloonHint`, and a notification icon. Its picture is one of the server's `NotificationPicture*` (see "Still missing"). Clicks come from `OnNotificationIconClicked`. |
| `TTimer` | `Controls.Timers.TTimer` (see "Timers"). |

### Menus (`wsmenus.pp`)

| LCL / `TWS*` | Native (`Controls.Menus`) |
|---|---|
| `TWSMenu.CreateHandle` (main menu) | A `TMenuBar` on the form's root, docked to the top. Its `Menu` holds the headings. |
| `TWSPopupMenu.Popup(X, Y)` | `ShowPopupMenu(Window, Menu, X, Y, OnChoose)` (desktop, logical units). |
| `TWSMenuItem.CreateHandle`, `AttachMenu` | A `TMenuItem` added to its parent (`Add`, or `AddSeparator` for `-`). Reorder by rebuilding the parent's items: `Clear` / `DeleteFrom` and add again. |
| `SetCaption` | `Text` (with `&` for the mnemonic). |
| `SetShortCut` | `ShortcutText`, and `AddItemAccelerator(Window, Item, Code, Modifiers)` for the key. |
| `SetVisible` | `Visible` (`Count` and `Items` give only the visible items; `AllCount` and `AllItems` give all). |
| `SetCheck` | `Checked`, with `CheckMark := MenuCheckTick`. |
| `SetRadioItem` | `CheckMark := MenuCheckDot`. The LCL unchecks the others of the `GroupIndex`. |
| `SetEnable` | `Enabled`. |
| `SetRightJustify` | `RightJustified`, for headings of the bar. |
| `UpdateMenuIcon` | `Images` / `ImageIndex`: an image list the widgetset keeps per menu, holding the items' bitmaps. |
| `OnClick` | `OnClick` (`TMenuItemEvent`). The LCL's `OnPopup` runs from `OnOpening`. |
| Bidi | Not supported. |

### Dialogs (`wsdialogs.pp`)

| LCL | Native |
|---|---|
| `TOpenDialog`, `TSaveDialog` (`TWSFileDialog.ShowModal`) | `Controls.FileDialog`: `TOpenFileDialog` / `TSaveFileDialog` with a title, a start folder and one filter (the LCL's chosen filter entry). The result is `Path`. `ofOverwritePrompt` is always on for saving, and `ofFileMustExist` always on for opening. `ofAllowMultiSelect` and several filter entries: see "Still missing". |
| `TSelectDirectoryDialog` | `TChooseFolderDialog` / `ChooseFolder`. |
| `TColorDialog` | `TColorDialog` / `ChooseColor` (`Color`, alpha `$FF`). |
| `TFontDialog` | `TFontDialog` / `ChooseFontOfFamily` (family, size, bold). Italic, underline and strike-out are not offered (see "Still missing"). |
| `TFindDialog`, `TReplaceDialog` | `TFindDialog` (`Controls.FindDialog`): find next, replace, replace all, match case, direction. |
| `MessageDlg`, `QuestionDlg`, `TTaskDialog` | `ShowMessageBox` / `ShowChoiceBox`. The LCL's own dialogs can be used where they need more. |

### Spin edits and buttons (`wsspin.pp`, `wsbuttons.pp`)

| LCL | Native |
|---|---|
| `TSpinEdit`, `TFloatSpinEdit` | `TNumericUpDown` (`Controls.NumericUpDown`): `Minimum`, `Maximum`, `Increment`, `DecimalPlaces`, value, `OnValueChanged`. `GetValue`, `SetIncrement`, `SetMinValue`, `SetMaxValue`, `UpdateControl` map one to one. `SetEditorEnabled`: the edit's `ReadOnly`. `SetValueEmpty`: see "Left for the widgetset". |
| `TBitBtn` | `TButton` with `Images` / `ImageIndex` (the glyph in an image list), `PictureLayout` (`blGlyphLeft` to `PictureBeforeText`, `blGlyphRight` to `PictureAfterText`, `blGlyphTop` to `PictureAboveText`, `blGlyphBottom` to `PictureBelowText`), `PictureSpacing` (`Spacing`), `PictureSize`. `Margin` is ignored, because the content is centred. |
| `TSpeedButton` | LCL-drawn. |

### The clipboard, drag and drop, hints, the screen

- **Clipboard:** see the "Messages, clipboard" table.
- **Drag and drop inside the program:** `DragManager` is the LCL's own.
  It needs pointer capture (`SetCapture`), cursors
  (`PointerShapeOverride`) and the pointer's position, all of which are
  above. A drag image is a frameless, no-activate, topmost window the
  LCL paints.
- **Drag and drop between programs:** `TControl.BeginDrag(TDragData)` on
  the native side. Text and file lists go through the server
  (`Controls.SystemDrag`). Drops arrive at the native `OnDragOver` /
  `OnDragDrop`, which the widgetset turns into `LM_DROPFILES` or
  OLE-like calls.
- **Hints:** the LCL shows its own `THintWindow`s (see Forms). The
  native `Hint` / `ShowHint` stay off (`ShowHint := False` on every
  native control), so two tooltips never show.
- **The screen:** `Screen.Width/Height` are display 0's. `Screen.Monitors`,
  `WorkAreaRect` and `DesktopRect` come from `Windowing.Displays`.

## What this stage added

**libwindowing** (`userland/lib/windowing`):

- `Windowing.WindowGeometry` (new, pure, host-tested):
  - frame extents (`FrameExtentsFor`, `OuterRectangle`, `InnerRectangle`);
  - which title buttons a window has and their places (`TitleButtonShown`, `TitleButtonSlot`, `TitleButtonCount`);
  - border styles as flags (`TWindowBorderStyle`, `WindowFlagsForBorder`);
  - size limits for dragged borders (`ConstrainSpan`);
  - the display at a point or holding an area (`DisplayIndexAtPoint`, `DisplayIndexForArea`).
- `Windowing.InputMetrics` (new, pure, host-tested): `DoubleClickTime`,
  `DoubleClickDistance`, `DragThreshold`, `CaretBlinkTime`, `HoverTime`,
  `WheelScrollLines`, click counting (`CountClick`, up to quadruple
  clicks) and the caret's blink (`CaretShownAt`).
- `Windowing.Protocol`:
  - `RequestSetWindowFlags` with `ChangeableWindowFlags`;
  - the flags `WindowNoTaskbar`, `WindowNoMinimizeButton`, `WindowNoMaximizeButton`, `WindowNoCloseButton` and `WindowMinimizable`;
  - `RequestSetSizeLimits`;
  - `EventWindowState` with `WindowState*`;
  - `EventWheel` carrying its axis (`WheelVertical`, `WheelHorizontal`), the place and the modifiers;
  - `RequestRegisterDataFormat` / `EventDataFormatRegistered` with `DataFormatFirstRegistered` .. `DataFormatLast`;
  - `RequestDescribePointer` / `EventPointerDescribed`;
  - `PointerHidden`.
- `Windowing.Windows`:
  - `SetFlags`, `WindowFlags`, `StayOnTop`, `ShownOnTaskbar`;
  - `SetSizeLimits`, `SetClientPixelSize`;
  - `FrameExtents`, `OuterBounds`, `SurfaceToScreen`, `ScreenToSurface`;
  - `WindowState`, `WindowSnapped`, `StateChanged`;
  - `WheelAt` and `HorizontalWheel`;
  - `ProcessPendingEvents`, `WaitForEvents`, `IdleHandler`;
  - `BeginModal` and `EndModal`, the two halves of `RunModal`;
  - `HeldButtons`;
  - the modifiers of wheel events in `HeldModifiers`.
- `Windowing.Displays`: `DisplayRectangles`, `DisplayAtPoint`,
  `DisplayForArea`, `DescribePointer`.
- `Windowing.DataTransfer`: `RegisterDataFormat`, `RegisteredFormatName`,
  and registered names in `DataFormatName` / `DataFormatFromName`.
- `Windowing.Messages`: `DeliverPostedMessages` says whether it delivered
  anything.

**The display server** (`userland/system/displayserver`):

- `Server.WindowSettings` (new): run-time flags with re-layering and the frame drawn again, size limits applied to border drags, and each window's state told to its program whenever it changes.
- `Server.DataFormats` (new): the registry of named formats.
- `Server.Frames`: lays out the title buttons from the shared geometry. Resize borders follow `WindowResizable` alone.
- `Server.Shell`: `WindowNoTaskbar` windows are not listed.
- `Server.Input`: passes the wheel's axis, answers pointer queries, and applies size limits.
- `Server.PointerShapes`, `Server.PointerFiles`, `userland/data/pointers/hidden.pointer` and the icon kit's `hidden` cursor: the hidden pointer.

**libfont**: `Font.Text.DrawSlantedText` and `ObliqueSlant` (a synthetic
oblique). `Font.GlyphDrawing` already had the slant.

**libcontrols** (`userland/lib/controls`):

- `Controls.Base`, for every control:
  - looks: `OwnColor`, `OwnTextColor`, `OwnFont`, `ControlFace`, `ControlBoldFace`, `FaceColor`, `FieldColor`, `FaceTextColor`, `FieldTextColor`, `LooksChanged`;
  - pointer events: `OnPointerUp`, `OnPointerMove`, `OnPointerEnter`, `OnPointerLeave`, `ClickCount`, `DoubleClick`, `OnDoubleClick`;
  - wheel and keys: `OnWheel`, `HorizontalWheel`, `HandleWheelAt`, `OnKeyUp`;
  - focus: `OnEnter`, `OnExit`, `HandleFocusEntered`, `HandleFocusLeft`;
  - capture: `SetCapture`, `HasCapture`, `PointerCaptureLost`;
  - state notifications: `OnEnabledChanged`, `OnVisibleChanged`, `VisibleChanged`, a writable `Parent` with `OnParentChanged` and `ParentChanged`;
  - siblings: `BringToFront`, `SendToBack`, `ChildIndex`;
  - Tab order: `StopsAtTab`, `TabOrder`;
  - geometry: `ClientArea`, `ControlToWindow`, `WindowToControl`, `PlaceAtPixels`, `PixelPlaced`, `PlacedPixels`;
  - painting: `Repaint`;
  - scrolling: `GetScrollInfo`, `SetScrollInfo`, `OnScroll`, `UserScrolled`, `HandleUserScrolled`;
  - the caret: `CreateCaret`, `SetCaretPosition`, `CaretPosition`, `ShowCaret`, `HideCaret`, `DestroyCaret`;
  - on the host: `CapturedControl`, `PaintNow`, `SetCaret`, `ClickCount`.
- `Controls.Window`: `OnKeyPreview`, click counting, focus moves with the previous and next control, Tab order with `StopsAtTab` / `TabOrder`, capture loss, the caret (`Caret`), the wheel's place and axis, `PointerShapeOverride`.
- New units:
  - `Controls.ControlLooks`: control fonts, `ThemeColor`, styled text;
  - `Controls.CanvasControl`;
  - `Controls.Caret`;
  - `Controls.ScrollInfo`, `Controls.TabOrdering` and `Controls.TextFilters`: pure and host-tested.
- `Controls.ScrollBar`: actions on `OnScroll`, `ReportsToParent`, `GetScrollInfo` / `SetScrollInfo`.
- `Controls.EditBox`: `Alignment`, `CharacterCase`, `NumbersOnly`, `MaskCharacter`, `HideSelection`, public `SelectionStart` / `SelectionEnd` / `SelectionLength` / `HasSelection`, `ReplaceSelectedText`, a writable `CaretPosition`, `CanUndo` / `Undo`.
- `Controls.TextView` and `Controls.TextEdit`: `OffsetOf`, `PositionOfOffset`, `AcceptReturns`, `MaximumLength`, `AppendText`, scroll info.
- `Controls.ListBox`: `MultiSelect`, `ExtendedSelect`, `Selected`, `SelectedCount`, `SelectRange`, `SelectAll`, `ClearSelection`, `FixedItemHeight`, `OnDrawItem`, `ItemRectangle`, scroll info.
- `Controls.ComboBox`: `Editable`, `EditBox`, `OnDrawItem` (list and field), `DropDownCount`, `OnDropDown`, `OnCloseUp`.
- `Controls.Toggles`: `MarkOnRight`; on the check box, `AllowMixed` and `State`.
- `Controls.Buttons`: `StaysDown`, `Down`, `Images`, `ImageIndex`, `PictureSize`, `PictureLayout`, `PictureSpacing`.
- `Controls.ListItems`: `Checked`, `StateIndex`.
- `Controls.ListViewBase` / `Controls.ListView`: `OwnerData`, `VirtualCount`, `OnRequestItem`, `RefreshItems`, `Checkboxes`, `CheckBoxBounds`, `OnItemChecked`, `ShowColumnHeaders`, `GridLines`, `ColumnAlignment`, `TopIndex`, `VisibleRowCount`, `OnDrawItem`, scroll info.
- `Controls.ListViewPainting`: `PaintAlignedDetailsRow`.
- `Controls.Menus`: `Visible` (with `AllCount` / `AllItems`), `CheckMark`, `RightJustified`.
- `Controls.CheckMarks`: `DrawSmoothTick` exported.
- `Controls.TabControl`: `InsertPage`, `AdoptPage`, `RemovePage`, `DeletePage`, `MovePage`, `TabIndexAt`, `PageCaption`, `ShowTabs`.
- `Controls.StatusBar`: `PanelCount`, `PanelAlignment`, `PanelAt`, `ShowsSimpleText`, `SimpleText`, `ShowsSizeGrip`, `OnDrawPanel`.
- `Controls.Panels`: scroll info on `AutoScroll` panels.
- Colours and styles: labels, check boxes, radio buttons, buttons, list boxes, checked list boxes, combo boxes, panels, group boxes, text views, trees, list views, tab controls and status bars draw with the control's own colours, and text with its font styles.

Nothing changes for a program that does not use these. Every new
property defaults to today's behaviour, the theme's colours and fonts
are what `ThemeColor` and the default font resolve to, and Contour stays
the default look.

## Left for the widgetset to emulate, and why

- **XOR and other raster operations** (`SetROP2`, `pmXor`, `pmNot`, the
  LCL's rubber bands and splitter feedback). libdrawing blends; it has
  no raster ops. The widgetset inverts the pixels of the DC's surface
  directly, as `Controls.Caret` does for the caret. These operations
  only paint transient feedback, so this costs nothing elsewhere.
- **Device contexts as handles** (`HDC`, `HGDIOBJ`, `SaveDC` stacks,
  stock objects). They are the LCL's model, not a native one. A DC
  record over `Drawing.Canvas.TCanvas` is the faithful mapping, and the
  libraries already have every drawing primitive it needs.
- **Virtual-key codes.** Native keys are scan codes with
  `KeyCodeExtended` (`Controls.Keys`) plus the typed character. `VK_*`
  is an LCL name, so the table belongs in the widgetset.
- **`LM_*` messages and `WndProc`.** The native side calls handlers and
  events. The widgetset turns them into LCL messages (`LCLMessageGlue`).
- **Owner-drawn list boxes with variable heights**
  (`lbOwnerDrawVariable`, `csOwnerDrawVariable`). Native lists have one
  line height (`FixedItemHeight`). This is rare and LCL-specific.
  Emulate it with a `TCanvasControl` drawing the list when the style is
  set.
- **List box columns and horizontal scroll width** (`Columns`,
  `ScrollWidth`). These are rare. Map such a list box to a
  `TCanvasControl` drawn by the widgetset.
- **Check list box headers and disabled items** (`Header[]`,
  `ItemEnabled[]`). These are LCL extras. Draw them through
  `OnDrawItem` and ignore the toggle on those rows.
- **List view columns inserted or deleted in the middle.** The native
  list view appends columns. The widgetset rebuilds the columns, which
  is cheap.
- **Calendar hit testing and views.** These are LCL concepts the native
  calendar does not split out.
- **`TSpinEdit.ValueEmpty`.** An empty numeric box is an LCL notion.
  The widgetset shows an empty `EditBox` text and reports the
  `ValueEmpty` itself.
- **Static text borders** (`sbsSingle`, `sbsSunken`). The widgetset
  wraps the label in a `TPanel` with `Edge`.
- **Tooltip timing and drawing.** The LCL has its own `THintWindow` and
  timing, so the native hints are switched off.
- **Accelerators beyond mnemonics and menus** (`TAction` shortcuts). The
  LCL dispatches them itself (`IsShortcut`) from `LM_KEYDOWN`.
- **The LCL-drawn classes** (`TTreeView`, `TToolBar`, `THeaderControl`,
  `TUpDown`, `TCustomGrid`, `TSpeedButton`, `TLabel`, `TShape`,
  `TBevel`, `TSplitter`). The LCL draws them on every widgetset, so
  they map onto `TCanvasControl` and the parent's canvas. Mapping them
  onto native controls would make them behave differently from every
  other platform's LCL.

## Still missing natively

These are not to be faked in the widgetset. Each one belongs in a
library or the server and is the next work there.

- **Window opacity** (`AlphaBlend`, `AlphaBlendValue`). The server
  composes windows opaquely, apart from pop-up shadows. It needs a
  per-window opacity in `Server.Composer` and a request for it.
- **Window shapes** (`SetShape`, `SetWindowRgn`). Only the rounded
  pop-up shape exists. The server needs a region per window for
  composition and hit testing.
- **Moving the pointer** (`SetCursorPos`). The server has no request
  for it.
- **Custom pointer pictures** (`TCursorImage`, `Screen.Cursors[]` with
  images, `CreateIconIndirect` for cursors). The server has a fixed set
  of shapes (`Pointer*`). It needs pointer pictures given in a section,
  as window icons are.
- **Tray icons with the program's own picture.** Notification icons
  show one of `NotificationPicture*`. The server needs pictures for
  them, as window icons have.
- **Font families by name.** `Windowing.Fonts` lists the theme's three
  families. `Screen.Fonts` and `TFont.Name` need every installed family
  listed (libfont's `Font.Configuration`) and chosen by name, with real
  italic faces where a family has them.
- **The font dialog's styles** (italic, underline, strike-out) and
  **file dialogs with several filters and several files chosen**
  (`ofAllowMultiSelect`, a filter list). Both are extensions of
  `Controls.FontDialog` and `Controls.FileDialog`.
- **Vertical and reversed sliders and progress bars, a slider's
  selection range, progress text.** `TSlider` and `TProgressBar` are
  horizontal only.
- **Tabs at the bottom, left or right** (`TabPosition`). `TTabControl`
  draws them on top.
- **MDI** (`fsMDIForm`, `fsMDIChild`). There are no child windows
  inside a window. The gtk2 widgetset does without it too.
- **Right-to-left layouts** (`BiDiMode`). No control mirrors.
- **Accessibility** (`TLazAccessibleObject`). There is no accessibility
  service yet.
- **The primary selection.** The server has the clipboard and drags, but
  no X11-style selection. `PrimarySelection` acts as a private
  clipboard.
- **A horizontal wheel from the drivers.** The protocol and libraries
  take one (`WheelHorizontal`), but the PS/2 and USB pointer drivers
  report only the vertical wheel, so far with input `Code` 0. A tilting
  wheel needs the drivers to send `InputEventWheel` with `Code` 1.

## Tests

`make controls-test` checks the pure units on the host:

- the Tab order (`Controls.TabOrdering`);
- scroll ranges, pages, positions and every scroll action, inclusive
  maxima (`Controls.ScrollInfo`);
- character case in ASCII, Latin-1, Latin Extended-A, Greek and
  Cyrillic, digits, limits and masks (`Controls.TextFilters`);
- frame extents, title buttons for every combination of flags, border
  styles, size limits and displays (`Windowing.WindowGeometry`);
- click runs and the caret's blink (`Windowing.InputMetrics`).

The rest is the native libraries' run-time behaviour. It needs the
display server and the guest: windows, painting, focus, the caret and
the controls' events. Check it in the guest with the controls tour, and
later with the widgetset's own tests.
