# Lazarus: the FreePascalOS widget set

<!-- summary: The LCL widget set over libcontrols, the Lazarus IDE port and its debugger -->

The LCL's FreePascalOS widget set exists: "The widget set as built"
below says what it implements and what not, "LCL programs for the
system" how to build them, and "What the IDE stage needs" what comes
next. The rest of the document is the brief it was written from.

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
- what was added for the gaps the first round left, and the later work;
- the widget set as built, LCL programs for the system, and what the
  IDE stage needs;
- building the Lazarus port, and the tests.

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
| `EnumFontFamiliesEx`, `Screen.Fonts` | `Windowing.FontFamilies.InstalledFamilyNames`: every folder of `/lib/fonts` as a name to show ("Liberation Serif"). `TControlFont.Name` (and `ResolveFace`, `NamedFontFace`) picks any of them by name, or a generic name the font configuration knows ("monospace", "serif"). Each family's own italic and bold faces are used where its files have them; `TFontFace.Italic` says whether the italic is real, and `DrawStyledText` slants only a face that is not. |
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
| Blinking, focus | The window's `TWindowCaret` (`Controls.Caret`). It blinks at the setting `Keyboard/CaretBlinkTime` (530 ms by default, `Windowing.CaretSettings`), shows only while the control has the focus and the window is active (its timer stopped otherwise), starts shown again on every key and move, and draws by inverting the pixels under it. Hiding it and showing it again in the same place while painting (as a toolkit does around its drawing) does not start the blink over. The native edits and memos the widget set maps onto blink through the same caret (`PlaceOwnCaret`). `GetCaretRespondToFocus` is True. |

### Input: keys, pointer, wheel

| LCL | Native |
|---|---|
| `LM_KEYDOWN`, `LM_KEYUP`, `LM_CHAR`, `LM_UTF8CHAR`, `LM_SYSKEYDOWN` | `OnKeyDown(Sender, Code, Character, Modifiers, Handled)` and `OnKeyUp`. `Code` is the scan code with `KeyCodeExtended` (`Controls.Keys` names them). The widgetset maps codes to `VK_*` with its own table. `Character` is the typed code point, so send `LM_KEYDOWN`, then `LM_CHAR` or `LM_UTF8CHAR` if it is not 0, and set `Handled` from the LCL's answer. Alt held means `LM_SYS*`. |
| `TCustomForm.KeyPreview` | `TControlWindow.OnKeyPreview`, which sees every key before accelerators and the focused control. |
| `GetKeyState`, `GetAsyncKeyState` | `HeldModifiers` (Shift, Ctrl, Alt, AltGr, Super, the locks) and `HeldButtons` (bit N for button N) from the newest event. |
| `LM_LBUTTONDOWN` .. `LM_XBUTTONUP`, `LM_MOUSEMOVE` | `OnPointerDown`, `OnPointerUp`, `OnPointerMove` (own pixels, button: `ButtonLeft`, `ButtonRight`, `ButtonMiddle`, `ButtonFourth`, `ButtonFifth`). The shift state comes from `HeldModifiers`. |
| `LM_LBUTTONDBLCLK`, `ssDouble`, `ssTriple`, `ssQuad` | `ClickCount` during the press (2, 3 or 4) and `OnDoubleClick`. The window counts clicks with `Windowing.InputMetrics.CountClick` (`DoubleClickTime`, `DoubleClickDistance`, the server's for title bars too). `GetDoubleClickTime` is `DoubleClickTime`. |
| `CM_MOUSEENTER`, `CM_MOUSELEAVE` | `OnPointerEnter`, `OnPointerLeave`. |
| `LM_MOUSEWHEEL`, `LM_MOUSEHWHEEL` | `OnWheel(Sender, X, Y, Steps, Horizontal, Modifiers, Handled)`. One step is `WHEEL_DELTA` (120). The server sends the wheel's axis (`WheelVertical`, `WheelHorizontal`), the pointer's place and the modifiers. A tilting wheel comes from the PS/2 driver (IntelliMouse Explorer protocol) and the USB driver (the consumer page's AC Pan). `SPI_GETWHEELSCROLLLINES` is `WheelScrollLines`. |
| `LM_CONTEXTMENU` | `OnContextMenu(Sender, X, Y, FromKeyboard)`: a right click let go, Shift+F10 or the menu key. |
| `GetCursorPos` | `Windowing.Displays.DescribePointer` (desktop, logical units, from the server, whatever window the pointer is over). |
| Custom cursors (`Screen.Cursors[]` with images, `CreateIconIndirect` for a cursor) | `Windowing.PointerPictures.CreatePointerPicture(Picture, HotspotX, HotspotY)` gives a shape number from `PointerCustomFirst`, which is used as any `Pointer*` (`TControl.PointerShape`, `PointerShapeOverride`). It is drawn as given (up to `MaximumPointerPictureSide`), so give the size for the window's display. `DestroyPointerPicture` frees it. |
| `SetCursorPos` | `Windowing.Displays.SetPointerPosition(X, Y)` (desktop, logical units). The server refuses while the screen or the pointer is locked. |
| `SetCursor`, `Screen.Cursor`, `TWSWinControl.SetCursor` | `TControl.PointerShape` per control, or `TControlWindow.PointerShapeOverride` for the whole window (`Screen.Cursor` on every form). Cursor mapping: `crDefault`/`crArrow` to `PointerArrow`, `crIBeam` to `PointerTextBeam`, `crHourGlass`/`crSQLWait`/`crAppStart` to `PointerBusy`, `crHandPoint` to `PointerHand`, `crSizeAll`/`crDrag` to `PointerMove`, `crNo`/`crNoDrop` to `PointerNotAllowed`, `crCross` to `PointerCrosshair`, `crSizeWE`/`crHSplit` to `PointerResizeHorizontal`, `crSizeNS`/`crVSplit` to `PointerResizeVertical`, `crSizeNWSE` to `PointerResizeDiagonalDown`, `crSizeNESW` to `PointerResizeDiagonalUp`, `crNone` to `PointerHidden`. |
| Drag threshold (`Mouse.DragThreshold`) | `Windowing.InputMetrics.DragThreshold`. |
| Hover time (`Application.HintPause`) | `HoverTime`. |

### Messages, clipboard, monitors, system metrics

| Call | Native |
|---|---|
| `PostMessage`, `SendMessage` to a handle | `Windowing.Messages.PostMessage` / `DeliverMessage` to the handle's `TControl` (a `TMessageReceiver`). Codes from `MessageUser` up are the program's. |
| `ClipboardRegisterFormat(MimeType)` | `Windowing.DataTransfer.RegisterDataFormat(Name)`. The server numbers the name the same for every program. `text/plain`, `image/png` and `text/uri-list` give the built-in formats. |
| `ClipboardFormatToMimeType` | `DataFormatName` / `RegisteredFormatName`. |
| `ClipboardGetOwnerShip(Type, FormatCount, Formats, OnRequest)` | A `TDataOffer` subclass with `AddLater` for each format, rendered by asking the LCL's `OnRequest` in `Render`. Then `Windowing.Clipboard.WriteClipboard(Offer)`, or `Windowing.PrimarySelection.WritePrimarySelection(Offer)` for `ctPrimarySelection`. |
| `ClipboardGetData`, `ClipboardGetFormats` | `ReadClipboard(Format, Data)`, `ClipboardFormats` (a set of `DataFormatBit`s), `ClipboardHasFormat`. |
| `PrimarySelection` (`ctPrimarySelection`) | `Windowing.PrimarySelection`: `WritePrimarySelection` / `WritePrimarySelectionText` when something is selected, `ReadPrimarySelection` / `ReadPrimarySelectionText` for a middle-click paste, `OwnsPrimarySelection`, `ClearPrimarySelection` (`DataSourcePrimary`; the program that loses it is told by `EventClipboardLost` with that source). Native edit boxes and text edits already do both. `ctSecondarySelection` has no counterpart. |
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
| `SetBiDiMode(UseRightToLeftAlign, UseRightToLeftReading, UseRightToLeftScrollBar)` | `RightToLeft` (reading order: text in visual order by `Controls.BidiText`; alignments mirrored; native children and docks mirrored, pixel-placed children left to the LCL) and `ScrollBarOnLeft`. Labels, buttons, check boxes, radio buttons, list boxes, combo boxes and edit boxes follow it; menus follow `TMenuItem.RightToLeft`. |
| `SetShape` | Forms: `TWindow.SetShape(rectangles)` (the `TBitmap` mask turned into rectangles, a row's runs at a time). Child controls: not shaped; the LCL's `TCustomControl` with a shape is painted by the LCL anyway. |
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
| `SetFormStyle(fsStayOnTop, fsSystemStayOnTop)` | `StayOnTop := True` (`WindowTopmost`, changed at run time). `fsNormal` is False. |
| `fsMDIForm`, `fsMDIChild` | The MDI form's client area is a `TMdiArea` (`Controls.MdiArea`) filling it; each MDI child form's handle is a `TMdiChild` in it (not a window of the server): its caption is `Text`, its controls go inside its frame, and `Close`, `Minimize`, `Maximize` and `Restore` are its own. `OnCloseRequested` becomes the child form's `CloseQuery`; `OnActiveChildChanged` its activation. |
| `SetShowInTaskbar` | `ShownOnTaskbar` (`WindowNoTaskbar`). Only framed windows that no other window owns are listed. |
| `SetIcon` | `TControlWindow.SetIcon(images)`, a few sizes of the `TIcon`. |
| `ShowModal` | `Windowing.Windows.BeginModal(Window)` (keep the `TModalState`), then `Show` and `Activate`. The LCL runs its own loop (`AppProcessMessages` / `AppWaitMessage`) until `ModalResult` is set, then `CloseModal`. |
| `CloseModal` | `EndModal(State)`: the windows it disabled are enabled again. |
| `SetModalResult` | Nothing native. |
| `SetRealPopupParent` | `TWindow.Owner`: the window stays above its owner, goes with it when hidden or minimized, and shows its icon. |
| `SetAlphaBlend` | `TWindow.Opacity` (`AlphaBlendValue`; 255 when `AlphaBlend` is False). The server draws the window, frame and shadow apart and blends them. |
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
| MDI: `ActiveMDIChild`, `Cascade`, `Tile`, `ArrangeIcons`, `Next`, `Previous`, `MDIChildCount`, `GetMDIChildren`, `GetClientHandle` | `TMdiArea.ActiveChild`, `Cascade`, `Tile(Horizontal)` (`TileMode`), `ArrangeIcons`, `ActivateNext`, `ActivatePrevious`, `MdiChildCount`, `MdiChild(Index)`, and the area itself as the client handle. |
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
| `TPageControl`, `TTabControl` (`TWSCustomTabControl`) | `TTabControl` (`Controls.TabControl`) | `AddPage(Child, Index)`: `AdoptPage(child's native control, Index)`, so the `TTabSheet`'s own handle becomes the page. `MovePage`: `MovePage`. `RemovePage`: `RemovePage`. `SetPageIndex`: `PageIndex`. `SetTabCaption`: `PageCaption[]`. `SetImageList`: `Images` and `PageImageIndex[]`. `GetTabIndexAtPos`: `TabIndexAt`. `GetTabRect`: `TabBounds`. `ShowTabs`: `ShowTabs`. `GetCapabilities`: none of the extras. `SetTabPosition`: `TabSide` (`TabSideTop`, `TabSideBottom`, `TabSideLeft`, `TabSideRight`; side tabs one under another, the text upright). A tab chosen fires `OnChange`. |
| `TStatusBar` | `TStatusBar` (`Controls.StatusBar`) | `Update` / `PanelUpdate`: `SetPanels(widths)`, `PanelText[]`, `PanelAlignment[]`. `SimplePanel` / `SimpleText`: `ShowsSimpleText`, `SimpleText`. `psOwnerDraw` panels: `OnDrawPanel`. `SetSizeGrip`: `ShowsSizeGrip`. Panel bevels follow the theme. |
| `TListView` | `TListView` (`Controls.ListView`) | `ColumnInsert`, `ColumnDelete`, `ColumnSetCaption`, `ColumnSetWidth`, `ColumnGetWidth`: `AddColumn`, `ColumnWidth`. Columns can only be added at the end, so the widgetset rebuilds the columns when one is inserted or deleted. `ColumnSetAlignment`: `ColumnAlignment[]`. `ColumnSetSortIndicator`: `SortByColumn`'s arrow. `ItemInsert`, `ItemDelete`, `ItemSetText`: `AddRow`, `DeleteRow`, `Cells[]`. `ItemSetImage`: `Items[].ImageIndex`. `ItemSetStateImage`: `StateIndex`. `ItemSetChecked` / `ItemGetChecked`: `Items[].Checked`. `ItemSetState` / `ItemGetState` (`lisSelected`, `lisFocused`): `Selected[]`, `ItemIndex`. `ItemDisplayRect`: `ItemBounds`, `IconBounds`, `CaptionBounds`. `ItemShow`: `ItemIndex` (scrolls to it). `GetItemAt`: `ItemAt`. `GetSelCount`: `SelectedCount`. `GetFocused` / `GetSelection`: `ItemIndex`. `GetTopItem`: `TopIndex`. `GetVisibleRowCount`: `VisibleRowCount`. `SelectAll`: `SelectAll` / `ClearSelection`. `SetViewStyle`: `ViewMode` (`vsReport` to `ViewDetails`, `vsList` to `ViewList`, `vsSmallIcon` to `ViewSmallIcons`, `vsIcon` to `ViewLargeIcons`). `SetImageList`: `Images`. `SetOwnerData`, `SetItemsCount`: `OwnerData`, `VirtualCount`, `OnRequestItem` (the LCL's `OnData`), `RefreshItems`. `SetProperty`: `lvpCheckboxes` to `Checkboxes`, `lvpGridLines` to `GridLines`, `lvpShowColumnHeaders` to `ShowColumnHeaders`, `lvpMultiSelect` to `MultiSelect`, `lvpReadOnly` (no `EditItem`). `SetSort`: `SortByColumn` / `SortWith`, and the LCL's own sort for `stData`. Custom drawing (`OnCustomDrawItem` / `OnDrawItem`, `OwnerDraw`): `OnDrawItem`. Events: `OnChange` (selection), `OnColumnClick`, `OnActivate` (double click), `OnEdited`, `OnItemChecked`, `OnStartDrag`. |
| `TProgressBar` | `TProgressBar` (`Controls.ProgressBar`) | `ApplyChanges`, `SetPosition`: `Minimum`, `Maximum`, `Position`. `SetStyle(pbstMarquee)`: `Marquee`. `Orientation`: `pbHorizontal` plain, `pbVertical` to `Vertical` (filling bottom up), `pbRightToLeft` to `Reversed`, `pbTopDown` to `Vertical` and `Reversed`. `BarShowText`: `ShowsText`. |
| `TTrackBar` | `TSlider` (`Controls.Slider`) | `ApplyChanges`: `SetRange`, `PageStep` (`PageSize`), `TickStep` (`Frequency`), `Vertical` (`trVertical`, the minimum at the top), `Reversed`, `SelectionStart` / `SelectionEnd` (`SelStart`, `SelEnd`, shown with `ShowSelRange`). `SetPosition` / `GetPosition`: `Position`. `SetTickStyle`: `TickStep` 0 for none. Changes from `OnChange`; the drag's end from `OnRelease`. |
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
| `TCustomTrayIcon` | `Windowing.Notifications`: `ShowNotificationIconPicture(Number, Picture, Hint)` with the `TIcon`'s pixels (up to `MaximumNotificationPictureSide`; `NotificationPictureCustom`, drawn by the shell), `RemoveNotificationIcon` for `Hide`, `ShowNotification` for `ShowBalloonHint`. Clicks come from `OnNotificationIconClicked`. |
| `TTimer` | `Controls.Timers.TTimer` (see "Timers"). |

### Menus (`wsmenus.pp`)

| LCL / `TWS*` | Native (`Controls.Menus`) |
|---|---|
| `TWSMenu.CreateHandle` (main menu) | A `TMenuBar` on the form's root, docked to the top. Its `Menu` holds the headings. |
| `TWSPopupMenu.Popup(X, Y)` | `ShowPopupMenu(Window, Menu, X, Y, OnChoose)` (desktop, logical units). Like every native menu it stays inside the work area of its display, flipping above or left of the point, and a menu taller than the room scrolls (arrows, the wheel, the keys), so the IDE's long menus and their submenus fit. |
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
| `TOpenDialog`, `TSaveDialog` (`TWSFileDialog.ShowModal`) | `Controls.FileDialog`: `TOpenFileDialog` / `TSaveFileDialog` with a title and a start folder. `Filter` goes to `SetFilters` as it is ("Text|*.txt|All|*"), `FilterIndex` (1-based in the LCL) to `FilterIndex`, `DefaultExt` to `DefaultExtension`, `ofAllowMultiSelect` to `MultiSelect`. The results are `Path` (`FileName`) and `Paths` (`Files`). `ofOverwritePrompt` is always on for saving, and `ofFileMustExist` always on for opening. |
| `TSelectDirectoryDialog` | `TChooseFolderDialog` / `ChooseFolder`. |
| `TColorDialog` | `TColorDialog.CreateColorDialog` (`Color`, alpha `$FF`; `CustomColors` "ColorA=RRGGBB".."ColorP" both ways, the system's own custom colours left alone; `cdFullOpen`, `cdPreventFullOpen`, `cdShowHelp`, `cdSolidColor`). |
| `TFontDialog` | `TFontDialog.CreateFontDialogWith`: every installed family by name, the size, bold, italic, underline and strike-out, shown in the sample; with `fdEffects` `Font.Color` (`clDefault` as Automatic) and `Font.CharSet` as the script; `fdFixedPitchOnly`, `fdScalableOnly`, `fdNoFaceSel`, `fdNoStyleSel`, `fdNoSizeSel`, `fdLimitSize` (`MinFontSize`, `MaxFontSize`), `fdForceFontExist`, `fdNoSimulations`, `fdShowHelp`, and `fdApplyButton` (Apply gives `Font` the choice and calls `OnApplyClicked`). |
| `TFindDialog`, `TReplaceDialog` | `TFindDialog` (`Controls.FindDialog`): find next, replace, replace all, match case, whole word, direction, `frShowHelp` (Help calls `OnHelpClicked`); what was typed is in the boxes' history. |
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

## Added for the gaps of the first round

The first round left fourteen things missing natively. All of them are
in the libraries now:

- **Window opacity**: `RequestSetWindowOpacity`, `TWindow.Opacity`. The
  composer draws a translucent window apart and blends it.
- **Window shapes**: `RequestSetWindowShape`, `TWindow.SetShape`. A
  shaped window is drawn and takes the pointer only within its
  rectangles, has no shadow, and is never copied as it moves.
- **Moving the pointer**: `RequestSetPointerPosition`,
  `SetPointerPosition`.
- **Custom pointer pictures**: `RequestCreatePointerPicture`,
  `RequestDestroyPointerPicture` (`Server.CustomPointers`,
  `Windowing.PointerPictures`). Their shapes are numbered from
  `PointerCustomFirst`.
- **Tray icons with the program's own picture**:
  `NotificationPictureCustom` with the picture in a section,
  `RequestDescribeNotificationIcon` for the shell, and
  `ShowNotificationIconPicture`. The desktop's notification area draws
  it.
- **Font families by name**: `Windowing.FontFamilies`. Each family's
  real italic faces are used (`TFontFace.Italic`, `SelectStyledFace`),
  and `TControlFont.Name` picks the family.
- **The font dialog's styles**: `CreateControlFontDialog`,
  `ChooseControlFont`.
- **File dialogs**: several filters with descriptions (`SetFilters`,
  `FilterIndex`), several files (`MultiSelect`, `Paths`,
  `ChooseFilesToOpen`) and a default extension (`DefaultExtension`).
- **Vertical and reversed sliders and progress bars**: `Vertical` and
  `Reversed`, painted turned by `Controls.OrientedPainting`. Sliders
  also have a selection range, and progress bars `ShowsText`.
- **Tabs below, left or right**: `TTabControl.TabSide`.
- **MDI**: `Controls.MdiArea` (`TMdiArea`, `TMdiChild`, `Tile`,
  `Cascade`, `ArrangeIcons`, `ActivateNext`, `ActivatePrevious`).
- **Right to left**: `TControl.RightToLeft`, `ScrollBarOnLeft`,
  `ReadingText`, `MirroredAlignment` (`Controls.BidiText`), and
  `TMenuItem.RightToLeft`.
- **The primary selection**: `DataSourcePrimary`,
  `Windowing.PrimarySelection`. Native edit boxes and text edits make
  what the pointer selects the primary selection, and paste it with
  the middle button.
- **The horizontal wheel from the drivers**: the PS/2 driver knocks for
  the IntelliMouse Explorer protocol (id 4: buttons 4 and 5 and the
  tilt), and the USB driver reads the consumer page's AC Pan field.
  `InputEventWheel`'s `Code` is `InputWheelHorizontal` for both.

### Limits of these, for the widgetset to know

- A custom pointer picture is drawn at the size given, not scaled with
  the display. Give one per display scale if it matters.
- Right-to-left reading order is a simplified bidirectional algorithm
  for one line without explicit embeddings (no LRE, RLE or isolates).
  Native edit boxes align right in a right-to-left control but keep
  their characters in logical order while editing.
- Shapes clip a window's frame along with its client area. Shaped
  forms are expected to be frameless (`bsNone`), as they are elsewhere.
- MDI children are controls inside the parent window, not server
  windows. They do not appear on the taskbar, and they are clipped to
  the area.

## Later work

- **Accessibility** (`TLazAccessibleObject`). There is no accessibility
  service yet. The widgetset's `TWSLazAccessibleObject` methods should
  do nothing until one exists.

## Tests

`make controls-test` checks the pure units on the host. The first
round covers these:

- the Tab order (`Controls.TabOrdering`);
- scroll ranges, pages, positions and every scroll action, inclusive
  maxima (`Controls.ScrollInfo`);
- character case in ASCII, Latin-1, Latin Extended-A, Greek and
  Cyrillic, digits, limits and masks (`Controls.TextFilters`);
- frame extents, title buttons for every combination of flags, border
  styles, size limits and displays (`Windowing.WindowGeometry`);
- click runs and the caret's blink (`Windowing.InputMetrics`).

The second round adds these:

- turned, flipped and mirrored geometry and tab strips
  (`Controls.Orientation`);
- right-to-left reading order (`Controls.BidiText`);
- tiling, cascading and lining up MDI children
  (`Controls.MdiArrangement`);
- filter lists, quoted names and default extensions
  (`Controls.FileNames`).

`make usb-descriptor-test` parses a tilting wheel's report descriptor
and report. `scripts/test-input.py`, run once under KVM against this
build, checks the display server's pointer shapes, which are now 12
with 12 pictures (the hidden pointer).

The rest is the native libraries' run-time behaviour. It needs the
display server and the guest: windows, painting, focus, the caret and
the controls' events. Check it in the guest with the Control Gallery, and
later with the widgetset's own tests.

## The widget set as built

The widget set is in the Lazarus port's patches
(`ports/devel/lazarus/patches/patch-lcl_interfaces_freepascalos_*`):
about 15,000 lines in `lcl/interfaces/freepascalos`, laid out as the
other widget sets are.

| Unit | What |
|---|---|
| `interfaces.pp` | `CreateWidgetset(TFreePascalOSWidgetSet)`: the unit every LCL program names first. |
| `fposint.pp` with `fposobject.inc` | `TFreePascalOSWidgetSet`: the application, the loop, timers, handles to watch, posted messages, system colours, theme services. |
| `fposwinapi(h).inc` | The WinAPI calls on windows: places, states, focus, capture, properties, invalidation, scrolling, the caret, the cursor, keys, messages, monitors, metrics, message boxes. |
| `fposgdiapi(h).inc` | The WinAPI calls on device contexts and GDI objects, raw images, the clipboard, icons, fonts. |
| `fposlclintf(h).inc` | Handles to watch, `PromptUser`. |
| `fposobjects.pas` | Device contexts (`TFposDeviceContext`) and GDI objects (pens, brushes, fonts, bitmaps, regions) over libdrawing. |
| `fposwidgets.pas` | Handles (`TFposWidget`): the LCL control, its native control, the events turned into `LM_*` messages; forms' windows (`TFposFormWindow`), MDI children. |
| `fposproc.pp` | Virtual keys, shift states, cursors, colours. |
| `fposthemes.pas` | `TFposThemeServices`: the parts the LCL draws itself in the system's own painting. |
| `fposwsfactory.pas` | Which `TWS*` class serves each LCL class. |
| `fposwscontrols.pp`, `fposwsforms.pp`, `fposwsstdctrls.pp`, `fposwsbuttons.pp`, `fposwsspin.pp`, `fposwschecklst.pp`, `fposwscomctrls.pp`, `fposwsextctrls.pp`, `fposwscalendar.pp`, `fposwsmenus.pp`, `fposwsdialogs.pp` | The `TWS*` classes. |

`lclplatformdef.pas` has `lpFreePascalOS` ("freepascalos", shown as
"FreePascalOS"), the default widget set when the target is
FreePascalOS. CodeTools lists `x86_64-` and
`aarch64-freepascalos-freepascalos`, and `lcl/interfaces/lcl.lpk`
picks `freepascalos` for the target and offers it among the
`LCLWidgetType` values.

### Every LCL class needs a widget set class

The LCL gives a class with no `TWS*` registration its nearest
registered ancestor's class (wslclclasses.pp). That ancestor's VMT is
shorter than the class's own `TWS*` class, so a call such as
`TWSCustomEditClass(WidgetSetClass).SetMaxLength` runs past its end.
The factory therefore registers the LCL's own `TWS*` class
(`TWSCustomEdit` and the like) for every LCL class that has no class
of the widget set's. The LCL then copies that class's VMT and puts in
the widget set's overrides by name.

The one exception is `TCustomUpDown`. It asks whether any
`TWSCustomUpDown` is registered and, if one is, expects a native
up-down and makes no buttons of its own. It is left unregistered, and
the LCL draws its buttons through the theme services.

### The application and the loop

- `AppInit` connects to the display server. It takes the main
  display's DPI and scale (`Screen.PixelsPerInch`; `Application.Scaled`
  programs grow by it) and turns off `QuitWhenLastWindowCloses`, since
  the LCL decides when to end.
- `AppProcessMessages` serves what has come
  (`ProcessPendingEvents`, with `CheckSynchronize`).
- `AppWaitMessage` waits (`WaitForEvents`).
- A native modal loop (a native dialog's) calls the LCL's `Idle`, so
  timers and idle handlers keep running under native dialogs.
- `WakeMainThread` posts a message, so `TThread.Synchronize` and
  `QueueAsyncCall` wake the loop from any thread.
- `CreateTimer` makes a `Controls.Timers.TTimer`. All timers share one
  kernel timer.
- `AddEventHandler`, `AddPipeEventHandler` and `AddProcessEventHandler`
  map to `WatchHandle`. A process handle stops being watched when it
  ends.
- `PostMessage` to a handle goes through libwindowing's posted messages
  (any thread) and is delivered when its control still exists.
  `SendMessage` delivers at once.
- `AppMinimize`, `AppRestore` and `AppBringToFront` act on every form.
  `AppRemoveStayOnTopFlags` and `AppRestoreStayOnTopFlags` act on the
  stay-on-top forms.

### Handles and messages

A handle is a `TFposWidget`: the LCL control, the native control that
stands for it in its parent (its `Tag` points back), and the native
control children go into (`ClientControl`).

- The pointer: `OnPointerDown` gives `LM_*BUTTONDOWN`, or
  `LM_*DBLCLK` (`ClickCount` 2 to 4: `ssDouble`, `ssTriple`, `ssQuad`).
  The pointer's other events (up, move, enter, leave) give theirs.
- The wheel gives `LM_MOUSEWHEEL` and `LM_MOUSEHWHEEL` (120 per step,
  screen coordinates). The LCL's answer decides whether the native
  control scrolls too.
- Focus moves give `LM_SETFOCUS` and `LM_KILLFOCUS`; context menus give
  `LM_CONTEXTMENU`.
- Painting: on the controls the LCL draws and on containers,
  `LM_PAINT` comes with a device context over the native canvas, its
  origin at the LCL's client origin. Graphic controls are painted under
  the native children.
- Scroll bars of canvas controls give `LM_HSCROLL` and `LM_VSCROLL`.
- Keys go to the form's window first (`TFposFormWindow.KeyDown`),
  unless a pop-up or the menu bar's keyboard mode has them:
  1. `CN_KEYDOWN`: KeyPreview, shortcuts, actions, Tab and the dialog
     keys;
  2. `LM_KEYDOWN`;
  3. `IntfUTF8KeyPress`;
  4. `CN_CHAR` and `LM_CHAR`.

  Only what the LCL leaves reaches the native control. So the LCL's
  shortcuts, `TAction`s, `KeyPreview`, `OnKeyPress` filters and default
  and cancel buttons win, and native edits type what is left. Key-up
  gives `CN_KEYUP` and `LM_KEYUP`.
- Virtual keys come from scan codes (`fposproc.pp`). Letters and digits
  follow what the layout typed, and the number pad follows Num Lock.
- Forms: the close button gives `LM_CLOSEQUERY` (the default, freeing
  the window, never runs). Activation gives `LM_ACTIVATE`. A state
  change gives `LM_SIZE` with `SIZE_MINIMIZED`, `SIZE_MAXIMIZED` or
  `SIZE_RESTORED`. A move or resize by the user gives `LM_SIZE` and
  `LM_MOVE`, and a scale change gives `LM_DPICHANGED`.
- Coordinates: a control's client coordinates start at its native
  client area (inside a frame, a group box's caption, scroll bars). For
  a scrolling control (`TScrollingWinControl`) they are moved by the
  LCL's scroll position, and `ScrollBy` places its windowed children
  again. Screen coordinates are pixels at the main display's scale.

### LCLIntf and the WinAPI calls

| Area | What is there |
|---|---|
| Device contexts | `BeginPaint`, `EndPaint`, `GetDC` (a control: its window's surface clipped to it and its parents; 0: a memory context), `ReleaseDC` (invalidates what was drawn), `CreateCompatibleDC`, `DeleteDC`, `SaveDC`, `RestoreDC` (pens, brushes, fonts, bitmap, clip, colours, modes, origins), `GetDeviceCaps`, `GetDeviceSize`, `GetDCOriginRelativeToWindow`. |
| Objects | Pens (`CreatePenIndirect`, `ExtCreatePen` with caps, joins and user dashes), brushes (solid, null, hatched, pattern), fonts (`CreateFontIndirect(Ex)`: family by name, `monospace`/fixed pitch, size from `lfHeight` at the screen's DPI, bold, italic, underline, strike-out), bitmaps (`CreateBitmap` incl. 1-bit masks, `CreateCompatibleBitmap`), `SelectObject`, `DeleteObject` (deferred while selected), `GetStockObject`, `GetCurrentObject`, `GetObject` (`DIBSECTION` of a bitmap). |
| Regions and clipping | `CreateRectRgn`, `CreateEllipticRgn`, `CreatePolygonRgn` (both fill rules; round-rect regions through the LCL's default), `CombineRgn` (all modes), `OffsetRgn`, `GetRgnBox`, `PtInRegion`, `RectInRegion`, `EqualRgn`, `SetRectRgn`, `FillRgn`, `PaintRgn`, `SelectClipRgn`, `ExtSelectClipRgn`, `IntersectClipRect`, `ExcludeClipRect`, `GetClipBox`, `GetClipRgn`, `RectVisible`. |
| Origins and map modes | `SetWindowOrgEx`, `SetViewportOrgEx`, `MoveWindowOrgEx` and their getters; `SetMapMode` with every mode (`MM_TEXT`, `MM_LOMETRIC`, `MM_HIMETRIC`, `MM_LOENGLISH`, `MM_HIENGLISH`, `MM_TWIPS` at the context's DPI, y upwards; `MM_ISOTROPIC` and `MM_ANISOTROPIC` with `SetWindowExtEx` and `SetViewPortExtEx`), `LPtoDP`, `DPtoLP`. The mapping is applied where the calls come in (rectangles, points, text places, blits, clip rectangles, `GetClipBox`), so the context's own drawing never maps twice; a font's height follows the map mode's scale, as on Windows. LCL 4.8 offers no world-transform call, so none is mapped. |
| Drawing | `FillRect`, `FrameRect`, `Rectangle`, `RoundRect`, `Ellipse`, `Polygon`, `Polyline`, `PolyBezier`, `Arc`, `Pie`, `Chord` and the radial and angle forms, `LineTo`, `MoveToEx`, `DrawFocusRect`, `DrawEdge`, `Frame3d`, `DrawFrameControl`, `GradientFill` (the LCL's). Lines and outlines are libdrawing's strokes (widths, caps, joins, dashes), smoothed, through pixel centres so one-pixel lines along an axis stay sharp. Fills are coverage fills. `SetROP2` with `R2_NOT`, `R2_XORPEN` and `R2_NOTXORPEN` inverts pixels. |
| Text | `TextOut`, `ExtTextOut` (clipping, opaque box, per-character advances drawn as one run when they are the face's own, alignment incl. baseline, text turned by `lfEscapement` / `TFont.Orientation` round its reference point), `GetTextExtentPoint`, `GetTextExtentExPoint` (partial widths, fit count), `GetTextMetrics`, `SetTextColor`, `SetBkColor`, `SetBkMode`, `FontIsMonoSpace`, `EnumFontFamiliesEx` (every family installed, its four styles when one is named); `DrawText` is the LCL's over these. |
| Bitmaps | `CreateDIBSection` (32-bit top-down, as the LCL asks: the bitmap's own pixels), `BitBlt`, `StretchBlt`, `StretchMaskBlt` (a mask's set pixels transparent; a bitmap with alpha blended; `BLACKNESS`, `WHITENESS`, `DSTINVERT`, `PATINVERT`, `PATCOPY`), `RawImage_QueryDescription` / `DescriptionFromDevice` / `DescriptionFromBitmap` (32-bit BGRA top-down), `RawImage_CreateBitmaps` (copied as they are when they have that layout, converted through `TLazIntfImage` otherwise; masks kept as 1-bit bitmaps), `RawImage_FromBitmap`, `RawImage_FromDevice`, `DCGetPixel`, `DCSetPixel`. |
| Icons and cursors | `CreateIconIndirect` (an icon: a bitmap with the mask turned into alpha; a cursor: a pointer picture of the display server, `CreatePointerPicture`), `GetIconInfo`, `DestroyIcon`, `CreateStandardCursor` (the brief's table), `SetCursor` (`Screen.Cursor`: `PointerShapeOverride` on every form), `DestroyCursor`, `GetCursorPos`, `SetCursorPos`. |
| Windows | `GetClientRect`, `GetClientBounds`, `GetWindowRect`, `GetWindowSize`, `GetWindowRelativePosition`, `SetWindowPos` (z-order, topmost, show and hide), `ShowWindow` (all states), `IsWindow`, `IsWindowVisible`, `IsWindowEnabled`, `EnableWindow`, `IsIconic`, `IsZoomed`, `GetParent`, `SetParent`, `ClientToScreen`, `ScreenToClient`, `WindowFromPoint` (the program's own forms), `GetProp`, `SetProp`, `RemoveProp`, `GetWindowLong` / `SetWindowLong` (style, user data), `GetLCLOwnerObject`, `InvalidateRect`, `InvalidateRgn`, `RedrawWindow`, `UpdateWindow`. |
| Focus and capture | `GetFocus`, `SetFocus` (a control the LCL draws takes the focus when the LCL asks), `GetActiveWindow`, `SetActiveWindow`, `GetForegroundWindow`, `SetForegroundWindow`, `GetCapture`, `SetCapture`, `ReleaseCapture`. |
| Scrolling | `SetScrollInfo`, `GetScrollInfo` (inclusive maxima, `SB_CTL` for scroll bars), `ShowScrollBar`, `EnableScrollBar`, `GetScrollBarSize`, `GetScrollbarVisible`, `ScrollWindowEx` (no blit: painted again; `SW_SCROLLCHILDREN` moves the children). |
| The caret | `CreateCaret`, `DestroyCaret`, `SetCaretPos`, `SetCaretPosEx`, `GetCaretPos`, `ShowCaret`, `HideCaret`, `GetCaretRespondToFocus`; the window blinks it. |
| Keys | `GetKeyState` from `HeldModifiers` and `HeldButtons` (both sides of Shift and Control alike; AltGr as `VK_RMENU`), `GetDoubleClickTime`. |
| The clipboard | `ClipboardRegisterFormat` (built-in names, else registered with the server), `ClipboardFormatToMimeType`, `ClipboardGetData`, `ClipboardGetFormats`, `ClipboardGetOwnerShip` (rendered when asked), for `ctClipboard` and `ctPrimarySelection`. |
| Monitors and metrics | `EnumDisplayMonitors`, `GetMonitorInfo` (work areas), `MonitorFromPoint`, `MonitorFromRect`, `MonitorFromWindow`, `GetDpiForMonitor`, `GetSystemMetrics` (screen, work area, scroll bars, captions, frames, icons, drag and double-click distances, monitors, mouse), `SystemParametersInfo` (`SPI_GETWORKAREA`, `SPI_GETWHEELSCROLLLINES`), `GetSysColor` and `GetSysColorBrush` (the theme's colours). |
| Prompts | `MessageBox`, `PromptUser` (the LCL's `MessageDlg` and `QuestionDlg` when it uses the interface): `ShowChoiceBox`. |
| Speed | A font's face is resolved once per DPI and theme size (`TFposFont.Face`); a context's clip is worked out once until it changes (`ClipChanged`); one-pixel solid lines along the axes are runs of pixels with no stroke (`StrokeAlongAxes`). |
| Theme services | `TFposThemeServices` draws push buttons, tool buttons, check boxes, radio buttons, spin buttons, scroll arrows and header items with libcontrols' painting (`DrawButtonFaceLook`, `DrawFlatButtonFace`, `DrawCheckMarkHot`, `DrawArrowGlyph`), so `TSpeedButton`, `TToolButton`, `TUpDown`, grids' and trees' check boxes and `THeaderControl` look like the system's controls. |

### The control classes

| LCL | Widget set class | Native | Notes |
|---|---|---|---|
| `TWinControl`, `TCustomControl` | `TFposWSWinControl`, `TFposWSCustomControl` | `TCanvasControl` | Frame for `bsSingle`, erasing unless `csOpaque`, scroll bars the LCL drives, the focus when the LCL gives it; preferred sizes from native `PreferredSize`; `PaintTo` through `PaintAll`; bidi; z-order. |
| `TScrollingWinControl`, `TScrollBox`, `TCustomFrame` | `TFposWSScrollingWinControl`, `TFposWSScrollBox`, `TFposWSCustomFrame` | `TCanvasControl` | Scrolled children moved by the LCL's position. |
| `TCustomForm` | `TFposWSCustomForm` | `TFposFormWindow` with a client canvas control | Border styles and title buttons (`WindowFlagsForBorder`, changed at run time or the handle recreated), stay-on-top, taskbar, icon (`SetIconPictures`), popup parent (`Owner`), alpha blend (`Opacity`), shape (the mask's runs), constraints (`SetSizeLimits`), modal (`BeginModal`/`EndModal` around the LCL's loop); `Left`/`Top` are the frame's and `Width`/`Height` the client area's below the menu bar. |
| `TCustomForm` (`fsMDIForm`, `fsMDIChild`) | `TFposWSCustomForm` | `TMdiArea`, `TFposMdiChildWidget` on `TMdiChild` | The area fills the client less aligned controls; the native close button becomes `CloseQuery`; size changes from tiling, cascading or dragging reach the LCL as `LM_SIZE` and `LM_MOVE`; `Cascade`, `Tile` (side by side: LCL 4.8 has no `TileMode`), `ArrangeIcons`, `Next`, `Previous`, `ActiveMDIChild`, `MDIChildCount`, `GetMDIChildren`, `GetClientHandle` (the form's own handle). |
| `THintWindow` | `TFposWSHintWindow` | A frameless, never active, topmost window | The LCL paints it; it takes input while a form is modal. |
| `TCustomEdit` | `TFposWSCustomEdit` | `TEditBox` | Max length, read-only, hint, alignment, numbers only, case, echo mode and password character, hide selection, selection and caret, undo, the clipboard; typing gives `CM_TEXTCHANGED`. |
| `TCustomMemo` | `TFposWSCustomMemo` | `TTextEdit` | `Lines` is a `TStrings` over the native lines; selection through `OffsetOf`/`PositionOfOffset`; word wrap, tabs, returns, `AppendText`, undo, the clipboard. |
| `TCustomListBox` | `TFposWSCustomListBox` | `TListBox` | Variable-height owner draw (`OnMeasureItem`, answered by the LCL's `MeasureItem`), `Columns`, `ScrollWidth` (`HorizontalExtent`); the style applied when the handle is made. A `TStrings` keeping the LCL's objects and mirroring every change (sorting keeps each item's object); selection modes, top index, item rectangles, hit test, sorting, owner draw (`LM_DRAWLISTITEM` with a context over the native canvas); `LM_SELCHANGE`. |
| `TCustomComboBox` | `TFposWSCustomComboBox` | `TComboBox` | Styles to `Editable` and `OnDrawItem`; edit calls on editable ones; `LM_CHANGED`, `LM_SELCHANGE`, `CBN_DROPDOWN`/`CBN_CLOSEUP`. |
| `TCustomCheckBox`, `TToggleBox`, `TRadioButton` | `TFposWSCustomCheckBox`, `TFposWSToggleBox`, `TFposWSRadioButton` | `TCheckBox` (`AllowMixed`), `TButton` with `StaysDown`, `TRadioButton` | `LM_CHANGED`; alignment to `MarkOnRight`. |
| `TCustomButton` | `TFposWSButton` | `TButton` | `LM_CLICKED`; `Default` sets the look, Enter stays the LCL's. |
| `TCustomGroupBox` | `TFposWSCustomGroupBox` | `TGroupBox` | `ContentPadding` (frame and caption) makes the client area. |
| `TCustomStaticText` | `TFposWSCustomStaticText` | `TLabel` in a `TPanel` | Sunken and single borders, alignment, accelerator character. |
| `TCustomScrollBar` | `TFposWSScrollBar` | `TScrollBar` | Range, page, position, step; `LM_HSCROLL`/`LM_VSCROLL`. |
| `TCustomBitBtn` | `TFposWSBitBtn` | `TButton` with a picture | The glyph in the widget's image list; layout and spacing. |
| `TCustomFloatSpinEdit` (and `TSpinEdit`) | `TFposWSCustomFloatSpinEdit` | `TNumericUpDown` | Range, decimals, increment, value, empty value, editor enabled. |
| `TCustomCheckListBox` | `TFposWSCustomCheckListBox` | `TCheckedListBox` | Headers and disabled items (`Header`, `ItemEnabled`); states with grayed, kept through sorting; a toggle gives `LM_CHANGED` with the index. |
| `TPageControl`, `TTabControl` | `TFposWSCustomTabControl` | `TTabControl` | Tab images (by each page's `ImageIndex`); each `TTabSheet`'s handle adopted as a page; captions, index, tab side, `ShowTabs`, tab rectangles and hit test, hidden tabs; `TCN_SELCHANGING` (may refuse) then `TCN_SELCHANGE`. |
| `TStatusBar` | `TFposWSStatusBar` | `TStatusBar` | Panels, owner-drawn panels (`LM_DRAWITEM`), simple text, size grip. |
| `TListView` | `TFposWSCustomListView` | `TListView` | Small, large and state image lists (native image lists the widget owns), the sort arrow (`SetSortIndicator`), owner-drawn rows (`CN_DRAWITEM` with a context over the native canvas); columns inserted, deleted and moved; items, images, state images, checks, states; view styles, grid lines, headers, multi-select, owner data; `LVN_ITEMCHANGED`, `LVN_COLUMNCLICK`; rows follow the LCL's order after it sorts. |
| `TProgressBar` | `TFposWSProgressBar` | `TProgressBar` | Range, position, marquee, vertical, reversed, text. |
| `TTrackBar` | `TFposWSTrackBar` | `TSlider` | Range, page, ticks (steps, `SetTick` through `AddTick`, `tsManual`), orientation, reversed, selection; `LM_CHANGED`. |
| `TCalendar` | `TFposWSCustomCalendar` | `TCalendar` | Date, limits, week numbers, first day; `LM_CHANGED`. |
| `TCustomTrayIcon` | `TFposWSCustomTrayIcon` | `Windowing.Notifications` | The icon's picture (`ShowNotificationIconPicture`, drawn by the desktop), hint, hiding, balloon hints as notifications, clicks and the popup menu. |
| `TMainMenu`, `TPopupMenu`, `TMenuItem` | `TFposWSMainMenu`, `TFposWSPopupMenu`, `TFposWSMenuItem` | `TMenuBar`, `ShowPopupMenu`, `TMenuItem` | MDI menu merging (the bar built from the LCL's merged items, by `GroupIndex`, rebuilt before the form paints when the merge changes); items rebuilt where native menus only append; captions, shortcut text, visibility, checks and radio marks, enabled, right justified, icons; `LM_ACTIVATE` for a chosen item and for a submenu opening; the window grows by the menu bar. |
| `TOpenDialog`, `TSaveDialog`, `TSelectDirectoryDialog`, `TColorDialog`, `TFontDialog` | `TFposWSOpenDialog` etc. | `Controls.FileDialog`, `TChooseFolderDialog`, `TColorDialog`, `ChooseControlFont` | Owned by the active form, in the native modal loop; filters, filter index, default extension, multi-select. |
| `TFindDialog`, `TReplaceDialog` | (LCL hooks in `fposwsdialogs.pp`) | `Controls.FindDialog`, modeless | Find text, replace text, match case, whole word and direction in step with `Options` (`frHide*`, `frDisable*`); the buttons give `OnFind`/`OnReplace` with `frFindNext`, `frReplace` or `frReplaceAll`; Help (`frShowHelp`) gives `OnHelpClicked`; closing gives `OnClose`. |
| `TTreeView`, `TToolBar`, `TToolButton`, `THeaderControl`, `TCustomPanel`, `TNotebook`, `TUpDown`, `TCustomGrid`, `TSpeedButton`, `TSplitter`, `TShape`, `TImage`, `TBevel`, `TPaintBox`, `TLabel` | The LCL's own (on `TFposWSCustomControl` where windowed) | `TCanvasControl` or the parent's canvas | Drawn by the LCL, as on every widget set; buttons and arrows through the theme services. |

### Not done yet

- `TListBox.Columns` with variable heights lays the items out at
  `ItemHeight`; `ScrollWidth` (`HorizontalExtent`) applies to
  single-column lists only.
- Memo scroll-bar styles: the native vertical bar shows when needed.
- `TTaskDialog` is the LCL's own form.
- `TPrintDialog`, `TPrinterSetupDialog` and `TPageSetupDialog`
  (Printer4Lazarus, `components/printers`) have no FreePascalOS backend
  yet: the native `Controls.PrintDialog` and `Controls.PageSetupDialog`
  are there to map them onto, with a `TPrinter` whose canvas writes PDF
  (the system's one printer, Save as PDF).
- MDI children's icons and taskbar entries; the LCL has no window list
  menu to map.
- Radial gradient brushes, raster operations other than inverting,
  `GetDIBits`, bottom-up DIB sections (the answer is 0 and the LCL
  falls back), and per-character advances (`Dx`) under a map mode.
- Drag and drop between programs (`LM_DROPFILES`); the LCL's own drag
  and drop inside a program works.
- Accessibility (`TLazAccessibleObject`), and window shapes on child
  controls.
- A list view's state picture is drawn over the icon's lower left
  quarter, not beside it as on Windows.
- heaptrc reports 11 blocks of the form windows' native windows as
  still allocated at exit (`TFposFormWidget.CreateForm`): the LCL frees
  the forms after heaptrc's report runs.

### Native library changes made in this stage

- `Controls.ListViewBase`: `InsertColumn`, `DeleteColumn`,
  `SetColumnWidth`, a writable `ColumnCaption[]` and `InsertRow`. Without
  them a column could only be appended, so the brief's plan of
  rebuilding the columns was not workable. Existing programs see no
  change.
- `Controls.FontDialog`: in the full dialog, the sample moves down a
  row so the Italic box no longer covers its caption.
- `toolchain/fpc/fpc.mk`: on x86-64 the graphical libraries' units
  (drawing, font, compression, image, configuration, windowing,
  controls) are staged for the native compiler and the cross
  configuration, because the widget set is built on them.
- `toolchain/fpc/fpc.mk`: `fpcres`, Free Pascal's resource compiler,
  is built for the system and installed as `/bin/fpcres`. The compiler
  runs it for every program with resources, so a program with forms
  (`{$R *.lfm}`) could not be linked on the system without it.
- `ports/ports.mk`: `port-%` depends on the cross configuration
  (`build/<arch>/user/fpc-cross/fpc.cfg`), which a fresh tree did not
  have.

The second round added:

- `Controls.Base`: `ChildRemoved`, which a control hears when a child
  is destroyed or moves to another parent. `TTabControl` drops such a
  page. Before this, an adopted page that was destroyed stayed in the
  tab control's page list, and the next page destroyed made the tab
  control measure the freed page's caption (a use after free found
  under `HEAP_CHECKS`).
- `Controls.EditBox` and `Controls.TextEdit`: the edit menu opens from
  `ContextMenu`, so a program's `OnContextMenu` replaces it
  (`OpenEditMenu` falls back to it).
- `Controls.ListBox`: `OnMeasureItem` with `ItemHeightOf` and
  `ItemHeightsChanged` (variable heights everywhere: hit testing,
  rectangles, scrolling, painting), `Columns` (down then across, a
  horizontal bar, Left and Right by a column), `HorizontalExtent`,
  `ItemAtPoint`. `Controls.ComboBox`: `OnMeasureItem` for the dropped
  list.
- `Controls.CheckedListBox`: `Header[]` (bold, no box, never toggled)
  and `ItemEnabled[]` (greyed, never toggled), kept with each item's
  check state so they follow inserts, deletes and sorting.
- `Controls.ListViewBase`, `Controls.ListItems`,
  `Controls.ListViewPainting`: `SetSortIndicator`, `LargeImages`,
  `StateImages`. `Controls.StatusBar`: `PanelOwnerDrawn[]` (True by
  default). `Controls.Slider`: `AddTick`, `ClearTicks`.
- `Controls.Dialogs`: `ShowModeless`, `OnClosed`, `Modeless`.
  `Controls.FindDialog`: `CreateFindDialogWith(..., Parts)`, a whole
  words box, `WholeWord`, `EnablePart`, `ExecuteModeless`.
- `Controls.Caret` and `Controls.Window`: a caret that does not change
  does nothing, and changes made while the window paints (a toolkit
  hiding its caret while it draws) are compared at the end, so they no
  longer keep the loop painting.
- `Windowing.Windows`: invalidations made while painting are kept, and
  painted again before the loop waits (at most three rounds in a row).
- `Windowing.Connection`: `KeepsHandle` keeps the section of
  `EventNotificationIconDescribed`, so the desktop reads a tray icon's
  picture instead of drawing its default.
- `Windowing.Protocol`, `Windowing.Displays`, `Server.Input`,
  `Server.Clients`: `RequestDescribeWindowAt` (69) and
  `EventWindowAtDescribed` (160), the topmost window taking the pointer
  at a desktop point and whether it is the caller's
  (`DescribeWindowAt`).
- `rtl/fpc/heaptrc.pp`: FreePascalOS's own heaptrc (`-gh`). Free
  Pascal's must be the first memory manager, and libsystem's heap is in
  use before any program unit starts, so this one sits in front of the
  memory manager, keeps the blocks allocated after it started, and at
  exit prints heaptrc's summary with a call trace for each block not
  freed. It is staged as a unit programs link in (not part of
  libsystem.so).
- The LCL (port patches): `dialogs.pp` and `finddialog.inc` gain hooks
  (`WSFindDialogExecute`, `WSFindDialogClose`, `WSFindDialogChanged`,
  nil by default) since `TFindDialog.Execute` never asks a widget set;
  `menuitem.inc`'s `TMenuItem.Notification` forgets a freed merged menu
  (it was commented out, which left a dangling `FMerged` when an MDI
  form was freed with a merged child).

## LCL programs for the system

**On the build machine**, with the port built (`make port-lazarus`):

```
env PPC_CONFIG_PATH=build/amd64/user/fpc-cross \
    build/amd64/ports/lazarus/host-lazbuild \
    --lazarusdir=build/amd64/ports/lazarus/work/lazarus-lazarus_4_8 \
    --os=freepascalos --cpu=x86_64 --ws=freepascalos \
    --compiler=build/toolchain/ppcx64 myproject.lpi
```

lazbuild compiles LazUtils and the LCL with the widget set first, then
the project. The program links against the system's libraries (libcontrols,
libwindowing, libdrawing, libfont, libimage, libconfiguration,
libcompression, libsystem). A project of the IDE's (an `.lpi` with
`.lfm` forms) needs no change. Leave out `{$R *.res}`: lazbuild does
not write a project resource file for this target.

**On the system**, with the port installed (it is on the system disk):

```
cp -r /usr/local/share/lazarus/examples/lclpaint ~/lclpaint
cd ~/lclpaint
lazbuild lclpaint.lpi
./lclpaint
```

lazbuild compiles the LCL and the widget set with `/bin/fpc` into
`~/.lazarus/lib/...` the first time, then the project, whose forms
`/bin/fpcres` turns into resources. Under KVM the whole of `lclpaint`,
the LCL included, takes about 13 seconds. Lazarus is
installed with the widget set's sources, and `freepascalos` is the
default widget set, so nothing has to be chosen.

The samples, each in `/usr/local/share/lazarus/examples` built and as
sources (`ports/devel/lazarus/files`):

| Sample | What |
|---|---|
| `lclcontrols` | The standard controls: label, edit, button (default and cancel), check box, radio buttons in a group box, list box, combo box, memo, scroll bar, toggle box, static text, check list box, spin edits, bit button, a drawn paint box. |
| `lclpages` | A tool bar, a page control with a list view (images, sort arrow), a tree view, a page of track bar (ticks), progress bar, up-down and calendar, and an owner-drawn list view, a status bar with an owner-drawn panel, a tray icon with its picture. |
| `lclmenus` | A main menu with submenus, checks, radio items, shortcuts and a menu filled as it opens, a popup menu, each common dialog (results logged), find and replace, a message dialog. |
| `lclmdi` | An MDI parent making, cascading, tiling, cycling and closing children with memos and menus of their own merged into the parent's. |
| `lclpaint` | A `TPaintBox` of pens, brushes, shapes, text, bitmaps, turned text and an `MM_LOMETRIC` centimetre, and a `TCustomControl` drawn on with the pointer and the keys. |
| `lcllists` | Variable-height owner-drawn lists and combo boxes, a column list box, a wide list, a check list with a header and a disabled item, sorting, and memo lines added, inserted and deleted. |
| `lclsynedit` | SynEdit with Pascal highlighting, line numbers, the folding gutter, selection, typing, scrolling, the caret and the clipboard, and what `WindowFromPoint` answers. |

Each sample prints what it does on its standard output
(`NAME: shown WxH`, `NAME: place CONTROL LEFT TOP WIDTH HEIGHT` for
the controls a test points at, then one line per action). The tests
follow these lines.

Of Lazarus's own `examples/`, `listview/listviewtest`,
`notebook/notebooktest`, `treeview/TV_Add_Remove`, `trayicon/wndtray`
`NoteBk/notebk` and `listview_example` (with `-gh`, the system's own
heaptrc) cross-build and run. `NoteBk`'s one exit with an exception,
after it was killed, could not be made to happen again: killed while
starting, after using its tabs, idle, and closed with Alt+F4, it ends
with 0.

`lclcontrols`' memo once looked like a lost line break ("A second
line.More"); the test had clicked at the end of the second line and
typed "More" there, so it was right, and `lcllists` checks
`Lines.Add`, `Append`, `Insert` and `Delete` against the native
lines.

## The IDE on the system

`lazarus` (or `startlazarus`) starts the IDE in the graphical session
(screen dumps judged: `lazarus.ppm` and `lazarus-completion.ppm` in
`build/<arch>/lcl-test`). What works, checked by `test_ide` or by hand:

- the main bar with its menus, tool bar and component palette, the
  object inspector (properties, events, the component tree), the source
  editor (SynEdit: highlighting, folding, the gutter, dividers), the
  messages window, the form designer (a component dropped from the
  palette onto the form, the source and inspector following), the
  "New ..." and Options dialogs, the native open and save dialogs;
- a new project saved, built (Ctrl+F9: the LCL and the packages it
  needs compiled by `/bin/fpc` into the configuration folder, about a
  minute the first time), run (Shift+Ctrl+F9, Run without debugging)
  and its program's window shown;
- a project opened from the command line, a file opened (Ctrl+O),
  edited and saved (Ctrl+S);
- code completion and finding declarations, from the sources of the
  system's units in `/usr/share/fpcsrc/3.2.2` (the runtime library as
  `rtl/freepascalos`, Free Pascal's packages and the installed
  libraries' units: `toolchain/fpc/stage-sources.sh`, about 70 MB, on
  x86-64);
- ending when asked to (the windows' close request), under
  `HEAP_CHECKS=all` with no heap check report.

The widget set changes it took: the LCL's critical sections
(`InitializeCriticalSection` and the rest, on the runtime's), the
screen's mask layout in `RawImage_DescriptionFromDevice` (monochrome
images asked for with `riqfMono` had 0 bits a pixel), handles checked
against a registry of live device contexts and GDI objects
(`IsLiveHandle`: a grid freed its working canvas after releasing its
context, and the canvas then selected its objects out of the freed
context), spin edits limited only when Max is over Min (both 0 by
default: no limit; the native range had clamped every value to 0) and
given their value when the handle is made, and forms with a parent
(docked forms, forms put in a panel) made as child controls rather
than windows. The runtime library: `GetTempDir` gives `/tmp/` (the
IDE's single instance server stopped on an empty name),
`GetAppConfigDir`, `GetAppConfigFile` and `GetUserDir` are Unix's
(fppkg looked for `/fppkg.cfg`), and `ParamStr(0)` is the program's
file as the kernel names it (`CallGetModulePath`, as Linux's
`/proc/self/exe`) rather than what the caller typed: startlazarus looks
for the IDE beside itself.

Not there yet:

- **Debugging** is there (see "Debugging" below); what it lacks is
  listed there.
- **Docking**: AnchorDockingDsgn is installed and off by default
  (`anchordockingoptions.xml`). Turned on (Tools > Options >
  Environment > Docking, from the next start) the IDE is one window with
  the main bar, inspector, editor, messages and code explorer docked,
  but the dock headers of some sites are drawn empty and the window
  opens small. The docked form editor (DockedFormEditor) is not
  installed.
- **Build Lazarus** (rebuilding the IDE with other packages): it runs
  make, and the IDE's own sources are not installed.
- The first build of a project compiles the LCL into the configuration
  folder (`~/.lazarus/lib`): on the test machine's small system disk,
  `--pcp=/tmp/...` is needed for room.
- The IDE's own output is block-buffered (`--debug-log=FILE
  --debug-close-log` writes the log as it goes).
- The FPC sources check reports them incomplete (it looks for
  `rtl/linux/system.pp`); that is only a warning.

## Debugging

FpDebug, Lazarus's own debugger, has FreePascalOS classes
(`components/fpdebug/fpdbgfreepascalosclasses.pas`, in the port's
patches) over the system's process control calls (`Sys.Debugging`,
"Process control" in docs/Architecture.md), and LazDebuggerFp is the
IDE's debugger there: the port's `environmentoptions.xml` names
`TFpDebugDebugger`, so a new configuration has it and the IDE's start
asks for no debugger (the setup dialog's workaround in `ide/main.pp` is
gone; the one for make stays).

How it works: `StartInstance` makes a debug port
(`DebugPortEndOnClose`) and starts the program attached to it
(`StartProgramUnderDebugger`); the program's output goes to a pipe the
IDE's console window reads (`CheckForConsoleOutput`,
`GetConsoleOutput`, `SendConsoleInput`). `WaitForDebugEvent` takes the
port's events and `AnalyseDebugEvent` maps them as FpDbgWinClasses maps
Windows's, which the system's model follows (every thread held while an
event is pending, continued as handled or not handled):

| Event | FpDebug |
|---|---|
| process started | `deCreateProcess`; its load bias goes to the image loader (programs are position independent) |
| library loaded | `deLoadLibrary`, a `TDbgFreePascalOSLibrary` at its load bias (libsystem.so's symbol table gives `FPC_RAISEEXCEPTION` and the other breakpoints LazDebuggerFp sets for exceptions and run errors) |
| thread started, ended | `deInternalContinue` (the thread is added or removed) |
| breakpoint (INT3) | `deBreakpoint`, RIP moved back over the INT3 |
| single step, watchpoint, requested break | `deBreakpoint` (the controller tells them apart; DR6 says which watchpoint) |
| exception | first chance `deException` ("External: ACCESS VIOLATION" with the address and access, ...), continued as not handled so the program's own handler (the runtime's `EAccessViolation`) takes it unless the IDE cleared it |
| debug output | the IDE's event log (`OnDebugOutputEvent`) |
| process ended | `deExitProcess` with its status |

Registers are a thread's `TAbiDebugContext`, read when first needed and
written back before the process goes on if they changed; the registers
window shows the general registers, FS base, ST0-ST7, the x87 control
words, XMM0-XMM15 and MXCSR from the FXSAVE area. A breakpoint is
stepped over as on Windows: taken out, the trace flag set, the other
threads suspended for that one step. Watchpoints are DR0-DR3
(`TFpIntelWatchPointData`); Pause is `BreakProcess`; Stop ends the
program (`TerminateProgram`); Attach and Detach are offered
(`AttachDebugPort`, `DetachDebugPort`). `fpdbgcommon.pas` knows the
system as `osFreePascalOS`, which the ELF reader also takes for images
with no OS/ABI of their own (it guessed the host's), and
`TFpDebugDebugger.SupportedFeatures` counts it among the systems it
runs on.

What works in the IDE (checked by `test_debugger`, screen dumps
`debugger-*.ppm`): a breakpoint set with F5, Run (F9) building the
project and stopping on the line, the locals, a watch, Evaluate/Modify,
the call stack, Step over (F8), Continue, an exception raised and
caught (the IDE's notification with its class, message and line, then
Break and Continue), Pause (stopped in libsystem.so's system call, its
disassembly shown) and Stop. The program's
own DWARF (a project's default debug mode: DWARF 3 with line
information) gives lines, types, locals and parameters; the runtime in
libsystem.so has a symbol table and call frame information but no
DWARF, so its frames show as addresses and stepping into it steps over.

Three fixes in FpDebug itself (port patches) were needed:

- **Types of other units in a position independent program.** A
  project is DWARF 3 and the LCL and the other packages are DWARF 2
  (their default); a type of another unit (`TControl` of a parameter,
  `TPaintBox` of a form's field) is a `DW_FORM_ref_addr` into the LCL's
  compile unit. In DWARF 2 that form is address-sized, and
  `TDwarfInformationEntry.DoReadReference` read it as an address,
  adding the program's relocation offset (its load bias), which moved
  the reference out of `.debug_info`: every such type was lost and its
  values showed as "Error: Unknown data", while the program's own types
  (references within its compile unit) were fine. On Linux programs are
  not position independent (offset 0), so it went unseen; on
  FreePascalOS every program is. The reference is now read as the
  section offset it is (`fpdbgdwarfdataclasses.pas`), and
  `test_debugger` reads `Control.Parent.Name` ('PaintForm') through a
  watch.
- **The console thread at the program's end.** The pipe of a program
  that ended stays ready, so LazDebuggerFp's console thread kept
  queueing reads; one queued while the debugger was stopping was never
  answered and the IDE hung after Stop (now and then). The FreePascalOS
  classes read in `CheckForConsoleOutput` and tell the end once (-1,
  which ends the thread).
- **Memory caches in worker threads.** Locals, watches, Evaluate/Modify
  and the call stack are evaluated in FpDebug's worker threads, which
  add and remove the memory caches of `TFpDbgMemCacheManagerSimple`
  (`fpdmemorytools.pas`) in an `AVL_Tree.TAVLTree`. Every such tree
  takes its nodes from one shared pool (`NodeMemManager`), which is not
  thread safe, and the main thread's trees (codetools, the widget set's
  handles) use it at the same time: its count went wrong, and the IDE
  ended with "TAVLTreeNodeMemManager.DisposeNode: FCount (-1) is
  negative" (exit 217) as the widget set freed its stock objects. That
  tree has nodes of its own now (`SetNodeManager(nil)`, as LazUtils'
  maps do); the race is FpDebug's on every system, only more likely here.
  The widget set's tree of live handles, used from any thread under its
  lock, has its own nodes too.

Not there yet: AArch64 (FpDebug has no AArch64 classes, and the kernel
gives no single steps there), a console terminal of its own for console
programs (`ConsoleTty`), and redirecting the program's standard handles
to files (`DBG_PROCESS_HAS_REDIRECT` is off with Free Pascal 3.2.2).

## What the IDE needs from the widget set still

- **SynEdit** runs (`lclsynedit`, checked by `test_synedit`): exact
  monospaced metrics (17-pixel lines and 8-pixel characters in the
  monospace font), the caret, the gutter, folding, selection, the
  wheel, the bars and the clipboard. Still missing: input methods (no
  composition service exists), and `ScrollWindowEx` moving pixels: it
  paints the editor again on every scroll step, which is right but
  costs a full repaint.
- **Docking** (AnchorDocking): docked forms are child controls and the
  docked IDE comes up; its headers and first layout need work (above).
  `WindowFromPoint` asks the display server, so another program's
  window covering a form is seen.
- **`TOpenGLControl`**: a native control that can host Mesa's
  rendering (the GPU work: a surface the display server composes).
  There is no `LCLOpenGL` backend for `freepascalos` yet.
- **The form designer** works with the defaults (`GetDesignerDC` and
  the rest, the rubber band drawn): the grid, components dropped and
  selected. Its grab handles over native controls and moving controls
  with the pointer are lightly tried only.
- **`TApplicationProperties`** and `TWSApplicationProperties`: the
  LCL's defaults work. Taskbar progress and overlay icons would map to
  `Windowing.TaskbarButtons`.
- **Drag and drop between programs** (files dropped on the IDE).

## Building

Lazarus 4.8 is a port, `ports/devel/lazarus`: the GitLab release
archive, 48 patches teaching it the `freepascalos` target and its widget set (LazUtils,
CodeTools, the IDE's packages, the LCL; see "Towards Lazarus" in
docs/Architecture.md), and a few files of the port's own. Nothing is
built from a tree outside the ports framework, and neither Lazarus's
nor Free Pascal's sources are kept in the repository.

### What it needs

- Free Pascal's packages built for the system, which `make native-fpc`
  stages with the native compiler (`toolchain/fpc/packages/packages.mk`:
  fcl-base, fcl-xml, fcl-json, fcl-image, fcl-res, fcl-registry,
  fcl-db's base, fpmkunit, fppkg, ...); `make port-lazarus` and the
  system disk build it first;
- the cross compiler (`build/toolchain/ppcx64`, or `ppcrossa64` with
  GNU binutils for AArch64) and its configuration for FreePascalOS
  programs, `build/<arch>/user/fpc-cross/fpc.cfg` (`fpc.mk`): the
  staged units, linked shared against the build's libraries;
- the build machine's own Free Pascal 3.2.2 and make, for a lazbuild
  that runs on the build machine.

### How it is built

`make port-lazarus` (`scripts/ports.py package lazarus`) unpacks and
patches the sources in `build/<arch>/ports/lazarus/work`, then:

1. `make lazbuild` in the patched tree with the build machine's fpc:
   a lazbuild for the build machine (Lazarus's own Makefiles, which
   know Linux), kept as `build/<arch>/ports/lazarus/host-lazbuild`;
2. that lazbuild builds `ide/lazbuild.lpi` for FreePascalOS:

   ```
   env LC_ALL=C.UTF-8 PPC_CONFIG_PATH=build/amd64/user/fpc-cross \
       host-lazbuild --max-process-count=1 --pcp=WORK/lazarus-configuration \
       --lazarusdir=SOURCE --os=freepascalos --cpu=x86_64 --ws=nogui \
       --compiler=build/toolchain/ppcx64 --bm=Release SOURCE/ide/lazbuild.lpi
   ```

   which compiles LazUtils, FreeType, CodeTools, BuildIntf, LazEdit,
   the LCL (LCLBase and its `nogui` interface), IDEIntf, the debugger
   interfaces and the IDE's configuration, packager and project
   packages into their `lib/x86_64-freepascalos` (and
   `units/x86_64-freepascalos/nogui`) folders, and links lazbuild
   against libsystem.so with the compiler's internal linker (smart
   linked: `-XX` keeps `-XD` on this target, patch 0006);
3. the same lazbuild builds `lazhello`, a console project requiring
   LazUtils (`files/lazhello.lpi`), for FreePascalOS;
4. it builds the LCL package (`lcl/interfaces/lcl.lpk`) with
   `--ws=freepascalos`, into `lcl/units/x86_64-freepascalos/freepascalos`;
5. it builds the LCL samples (`files/lclcontrols`, `lclpaint`,
   `lclpages`, `lclmenus`, `lclmdi`) against it.

One compiler runs at a time, in a UTF-8 locale: the build machine's
lazbuild starts compilers from several threads, and in the C locale a
child could hang between fork and exec. The package installs:

| Path | What |
|---|---|
| `/usr/local/bin/lazbuild` | lazbuild (stripped, about 9 MB) |
| `/usr/local/share/lazarus` | the package links and registrations lazbuild loads at start, and the sources of the IDE's static base packages: LazUtils, FreeType, CodeTools, BuildIntf, LazEdit, the LCL with its `nogui` and `freepascalos` interfaces, IDEIntf, SynEdit, the debugger interfaces and FpDebug, LazControls, the virtual tree view, LCL extensions, the IDE's packages (about 60 MB) |
| `/usr/local/share/lazarus/examples/lazhello` | the sample, built and as sources |
| `/usr/local/share/lazarus/examples/lcl*` | the LCL samples, built and as sources |
| `/usr/local/etc/lazarus/environmentoptions.xml` | Lazarus's settings for every user (its secondary configuration): the Lazarus folder and `/bin/fpc`, copied into `~/.lazarus` on first use |
| `/usr/local/share/licenses/lazarus` | COPYING.txt, the GPL, the LGPL and the modified LGPL |

The port is in `ports/image.list`, so the system disk carries it.

### Building on the system

```
cp -r /usr/local/share/lazarus/examples/lazhello ~/lazhello
cd ~/lazhello
lazbuild lazhello.lpi
./lazhello Lazarus          # lazhello: LAZARUS on freepascalos
```

lazbuild runs `/bin/fpc -va` to learn the compiler's configuration
(`/etc/fpc.cfg`: the units in `/usr/lib/fpc/3.2.2`, linking against the
libraries in `/lib`), compiles the packages a project requires and the
project with the native compiler, and links with its internal linker on
x86-64 (GNU `as` and `ld` from the binutils port on AArch64). A user
cannot write into `/usr/local/share/lazarus`, so Lazarus puts the
packages' units under the configuration folder instead
(`~/.lazarus/lib/...`, or the folder `--pcp` names); root compiles them
into the packages' folders. Under KVM LazUtils and lazhello take about
two seconds, under QEMU's emulation about thirty.

A project's default build mode (debug information and `-gl`, as new
Lazarus projects have, and as lazhello is built) gives back traces with
source lines: `./lazhello --raise` ends with an exception whose trace
names `RAISEWITHBACKTRACE, line 38 of lazhello.lpr` ("Line information"
in docs/Architecture.md). The copy the package installs is stripped.

### Building the IDE

The IDE (`lazarus`) and `startlazarus` are built by the port like
lazbuild and the samples: by the build machine's lazbuild, made from
the patched sources, with the cross configuration
(`files/build-ide.sh`, the port's last build step):

```
sh files/build-ide.sh SOURCE LOG env LC_ALL=C.UTF-8 PPC_CONFIG_PATH=build/amd64/user/fpc-cross \
    host-lazbuild --max-process-count=1 --pcp=CONFIG --lazarusdir=SOURCE \
    --os=freepascalos --cpu=x86_64 --ws=freepascalos --compiler=build/toolchain/ppcx64
```

Lazarus builds its own IDE with make (`lazbuild --build-ide` runs the
Makefile, whose fpcmake rules know no `freepascalos`), and
`ide/lazarus.lpi` has its compile reasons switched off for that. The
script builds a copy instead, `ide/lazarus-freepascalos.lpi`, with:

- the compile reasons on;
- the unit folders of the two design time packages the IDE uses
  (LazControlDsgn and SynEditDsgn, built first: lazbuild compiles a
  design time package for a project only when it is installed in an
  IDE);
- AnchorDockingDsgn as a required package, linked in the way Lazarus's
  "Build IDE" links installed packages (`include/staticpackages.inc`
  and `-dAddStaticPkgs`);
- the `revision.inc` the Makefile would write (the release's version).

lazbuild writes a project's resources again from its .lpi; the
released `lazarus.res` and `startlazarus.res` are put back after, so
the tree still matches the patches. The build takes a few minutes and
about 2 GB; the IDE is 34 MB stripped. The port installs both in
`/usr/local/share/lazarus` (where the IDE looks for its Lazarus
folder) with links in `/usr/local/bin`, and in `/usr/local/etc/lazarus`
the settings every user starts from (`environmentoptions.xml`: the
Lazarus folder, `/bin/fpc`, the Free Pascal sources;
`anchordockingoptions.xml`). The Start menu (Development) and the
desktop show the IDE from `/usr/local/app/lazarus`: its `program.info`,
Lazarus's icon (`icons/lazarus.ico`) and a link to `startlazarus`.

What the build needed from Lazarus's sources (the port's patches):

- FpDebug (`fpdbgcommon.pas`, `fpdbgrsp.pas`) and the command line
  debugger base (`debugprocess.pas`): a branch for a system that is
  neither Unix nor Windows. FpDebug has no process control for the
  system (its target is `osNone`); the debugger base waits on its
  pipes with `Sys.Objects.WaitForHandle`;
- `ide/lazarus.pp`: FpDebug's LLDB backend is left out (no LLDB);
- lclextensions (`include/freepascalos`): the Windows calls the LCL has
  no counterpart for, over LCLIntf, and `SetTimer` on the widget set's
  timers (`CreateTimer`), for the virtual tree view;
- the virtual tree view (`units/freepascalos`,
  `include/intf/freepascalos`): its portable units, and alpha blending
  on the widget set's 32-bit bitmaps;
- `ide/main.pp`: a missing make (the system has none, and nothing the
  IDE builds there needs one) and no debugger (none for the system yet)
  are no reason for the setup dialog at the start;
- `lcl.lpk` lists the widget set's files, so a changed one makes lazbuild
  build the LCL again.

### Tests

- `make fpc-packages-test` (part of `make test`) compiles a program
  per group of Free Pascal's packages against the system's units;
- the port's `[test]` commands (`pkg test lazarus`): lazbuild's
  version, the sample built on the host running, and lazbuild building
  the sample again on the system and its running;
- a coretest line does the last on every test run;
- the port's `[test]` commands also build `lclpaint` on the system with
  lazbuild as a user (the LCL and the widget set compiled by `/bin/fpc`);
- a coretest line starts `lclcontrols` under a display server and
  checks that it showed its form;
- `make lcl-test` (`scripts/test-lcl.py`, part of `make test`) boots
  the graphical session under KVM and drives every sample with keys
  and the pointer: typing into an edit and Enter through the default
  button, check box, radio button, list box (click and Down), toggle
  box, paint box, check list box, spin edit, bit button and Close in
  `lclcontrols`; a stroke drawn, the focus taken and keys in
  `lclpaint`'s `TCustomControl`; a tool button, a list view row, the
  tabs, a tree view node and the up-down in `lclpages`; a shortcut, a
  message dialog, the popup menu and the native open dialog in
  `lclmenus`; children made, cascaded, tiled and closed in `lclmdi`.
  A screen dump of each is kept in `build/<arch>/lcl-test`. Every
  sample runs with `HEAP_CHECKS=all` and must end cleanly when asked
  to, with no heap check report and no exception in its output, so a
  use after free in the widget set fails the test (`LCL_TESTS` picks
  samples, `LCL_TEST_WORK` the work folder). `lcllists` and
  `lclsynedit` are driven too: measured and column lists, the check
  list's header and disabled item, sorting and memo lines; SynEdit's
  folds, caret, typing, selection, clipboard, wheel and
  `WindowFromPoint`'s answers. `test_ide` drives the IDE: it opens
  `lclpaint`'s project, builds it with `/bin/fpc` (Ctrl+F9), runs it
  (Shift+Ctrl+F9) and sees its window shown, opens a file (Ctrl+O),
  asks for completion, saves an edit (Ctrl+S) and ends cleanly, under
  `HEAP_CHECKS=all`.
