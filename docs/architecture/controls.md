# Windows and controls for programs

<!-- summary: libwindowing and libcontrols: windows, controls, themes, dialogs -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

## Windows and controls for programs

**libwindowing** is what a program uses to have windows. Its clipboard
and drags are strings and bytes: `Windowing.DataTransfer` (a
`TDataOffer` of formats, given when the server asks, `AskData`),
`Windowing.Clipboard` (`WriteClipboardText`, `WriteClipboard`,
`ReadClipboard`, `ReadClipboardText`, `ClipboardFormats`,
`WatchClipboard` with `OnClipboardChanged` from the message loop,
`FlushClipboard`), `Windowing.DragAndDrop` (`StartDrag`, `ReadDragData`;
a window's `DragOver`, `DragLeave`, `Drop` and `DragFinished`, which the
message loop calls and answers for). One connection
per program (`Windowing.Connection`: hello, the screen's size, DPI and
scale; `Scaled` and `Unscaled` between logical units and pixels;
replies waited for while other events are kept in order). A `TWindow`
(`Windowing.Windows`) is a class whose handlers a program overrides:
`Paint` (on its surface, clipped to what is invalid), keys, the pointer,
the wheel, `Resized`, `ScaleChanged`, `ActiveChanged`, `CloseRequested`,
`TimerFired`, `Moved` (the server moved it, or told its place after the
displays changed).
Positions given to it are logical units; what it is told is pixels.
`Invalidate` marks what needs painting; the message loop
(`RunMessageLoop`) paints before it waits and tells the server what
changed; a new size gets a new surface painted whole before the server
sees it. The loop waits on the server's channel, the posted message
event, the window timers (timer objects) and the program's own handles
(`Windowing.HandleWatches`: a pipe, a pseudo-terminal's master side, a
process; `WatchHandle` calls a handler whenever one is ready, after the
server's events are served) at once, and on the program's notifications:
once its loop runs, a program with windows takes requests to end
(asked, service stop, shutdown, log off) and handles one as if its user
had closed every window no other window owns (`Windowing.EndRequests`,
`AskWindowsToClose`: each gets `CloseRequested`, so Notepad asks to save
and the last window gone ends the loop). `OnEndRequested` replaces that
(the desktop simply ends; the session manager logs the user off first),
and `TakeEndRequests := False` leaves the requests to the system. A
request that comes while one is handled (a question on the screen) is
dropped.

A window can be given an owner when it is made, or later (`Owner`),
which it then stays above, and can be disabled (`Enabled`). A program
can change its window's size itself (`SetClientSize`: a new surface,
`Resized`, painted whole before the server shows it) and minimize,
maximize or restore it (`Minimize`, `Maximize`, `Restore`). `Visible`
follows what the server says (`VisibilityChanged`), so a window hidden
along with its owner, or minimized, is not `Visible`. `SetPointerShape`
and `SetPointerShapeInArea` choose the pointer's shape over the client
area (in its surface's pixels); a control has a `PointerShape` (the
edit boxes the text beam), which `TControlWindow` asks the server for
as the pointer moves over controls. Each window is at the scale and DPI
of the display it is on (`Scale`, `Dpi`); the scale used for converting
(`DisplayScale`, `DisplayDpi`, `Scaled`, `Unscaled`) is the one of the
window being served: libwindowing selects it before a window's handlers
run, before it paints, and before a queued message reaches it or one of
its controls (`TMessageReceiver.PrepareToReceive`, which a control
passes to its window). A new window starts at display 0's
(`DefaultScale`). When a window's scale changes (it moved to another
display, or its display's scale or mode changed) it gets a surface of
the logical size it had at the new scale: `ScaleChanged`, then
`Resized`, then painted whole before the server sees it. A control
window lays its controls out again
from their logical bounds in `Resized`, and fonts are picked by point
size at the DPI each time they are used, so nothing else needs doing;
a window that keeps something in pixels picks it again in
`ScaleChanged`.

`Windowing.Messages`: every window and control is a `TMessageReceiver`.
`DeliverMessage` calls its `ReceiveMessage` at once; `PostMessage`
queues the message for the loop from any thread (an event wakes it).
Codes below `MessageUser` are the libraries' (`MessageNotify`: a control
telling its parent something); programs number theirs from there. A
receiver that is freed takes its queued messages with it.

`Windowing.Theme` holds the theme as data: every colour, metric
(logical units) and style flag the display server's frames, the desktop
shell and the controls use, documented field by field in the unit. Four
themes are built in, filling the same record: Contour
(`Windowing.ContourTheme`, the default: clean light surfaces, every
control with a crisp one-line outline and rounded corners - controls 5,
menus 6, windows 8 units - gentle vertical gradients on buttons, soft
shadows under windows and pop-ups, Noto Sans and DejaVu Sans Mono) and
Contour Dark (the same on dark surfaces), both following an accent
colour; Sunrise
(`Windowing.SunriseTheme`: golden title bars running down,
gold bevelled title buttons with heavy glyphs and a window icon, a
lavender-grey face, gold header bands and a navy section variant, a
navy selection, a blue-violet wallpaper) and Classic
(`Windowing.ClassicTheme`: the first look, pixel for pixel). Which one
is used is the system's setting `Appearance/Theme` (`contour`,
`contour-dark`, `sunrise`, `classic`; `Windowing.ThemeSettings`), the
same for every user. A theme with `AccentFollowsSetting` takes its
accent from `Appearance/Accent` (a preset's name - blue, the default,
indigo, violet, pink, red, orange, amber, green, teal, graphite - or
`#rrggbb`; `SystemRequestSetAccent` = 14, anyone may) and works out
every colour that shows a choice from it (`Windowing.Accents`,
`ApplyAccent`): the hot and pressed shades, a pale tint (rows under the
pointer, a checked tool button), the primary button's gradient, the
selection, the focus ring, links (darkened until they read on the field
at 4.5:1), progress, sliders, the calendar's bar, section bands, the
active title bar's tint and the window's outline, the Start button, the
wallpaper and the lock screen; text on the accent is white or near-black,
whichever has the higher contrast (WCAG's relative luminance). The
Control Panel's Appearance page picks it from ten swatches or the colour
dialog (`ControlPanel.AccentPicker`) and previews the theme with it;
`appearance` shows both settings, and `appearance -t THEME` and
`appearance -a ACCENT` change them through the same service.
Anyone
may change it: the Control Panel's Appearance page (a list and a
preview, `ControlPanel.AppearancePage`, `ControlPanel.ThemePreview`)
asks the system settings service (`SystemRequestSetTheme` = 13), and
root may also run `settings set -s Appearance/Theme classic`. It
changes live: the display server follows it (`Server.LiveSettings`:
every frame drawn again), every window program applies it when it
connects (`Windowing.Connection`) and follows it from its first window
on (`Windowing.Windows`: `TWindow.ThemeChanged`, which repaints; the
desktop draws its wallpaper again; an open pop-up menu measures itself
again, `TPopupWindow.OnThemeChanged`, its bottom kept in place when it
was opened above a point with `ShowPopupMenuAbove`, as the classic
Start menu is; `ShowPopupMenuBeside` opens one beside a row that is not
a menu's, as the Start menu's places cascade). Header bands are
`Controls.HeaderBands` (gold or navy; a plain label where the theme
does not band panels), the classic Start menu's side band `Controls.MenuBand`
(a menu's `SideBand` text). The theme also holds the font families:
the interface's text (`TextFamily`: Noto Sans in Contour, DejaVu Sans
in Sunrise and Classic; proportional, TrueType) and a monospaced one
(`FixedFamily`: DejaVu Sans Mono in Contour, TrueType; Terminus, bitmap,
in Sunrise and Classic). `Windowing.Fonts`
lists each family once and picks faces from them at the display's DPI:
the theme's text face (`TextFace`, `BoldTextFace`, `FontFace`) and the
monospaced one (`FixedTextFace`, `FixedFontFace`), or any family by name
(`TFontFamily`: `FontFamilyText`, `FontFamilyFixed` and `FontFamilyMono`,
DejaVu Sans Mono, TrueType; `FamilyFontFace`, `FamilyFaceSize`,
`FamilyName`, `FamilyIsScalable`; a system without a monospaced family
gets the text family's). A TrueType family gives every size exactly, so
text is the same size at any DPI and scale. The
display server picks its title face from the theme's text family too. Text is drawn anti-aliased;
the multi-line edit box uses the monospaced face unless told otherwise,
so columns of text line up, and the console stays Terminus. The controls use anti-aliased
shapes where curves and slants show (the radio button's circle, a
checked menu item's dot, the message box signs, the list view's stock
icons, whose straight edges still fall on whole pixels) and scale a
program's own icons smoothly.

How the controls are painted is part of the theme too: a block of
`Windowing.Theme` fields (style flags and the colours only some controls
use) set by `LoadModernControlLook` (Sunrise's) or
`LoadClassicControlLook` (exactly the earlier look, for the Classic
theme and the pixel tests written for it). With `OutlinedLook` (Contour)
the controls draw the pieces of `Controls.OutlinedParts` instead of
bevels: rounded buttons with a neutral gradient whose edge and foot take
the accent under the pointer, darker and shaded along the top when held,
flat and quiet when disabled, the default button in the accent's
gradient with its text colour; fields (edit boxes, memos, lists, trees,
grids, combo and date boxes) white with an outline that turns the accent
and doubles when focused; selections in lists, trees, list views and
the item view as rounded boxes of the accent's pale tint a little inside
the row, cell or caption, the text kept in the field's colour and the
focused item outlined in the accent (`DrawItemSelection`,
`DrawItemFocus`); a focus ring (`FocusRingWidth`, `FocusRingGap`
outside, the accent a little translucent) that the parent draws round a
focused button, check box, radio button, slider, tab or swatch
(`TControl.ShowsFocusRing`, `FocusRingBounds`, `FocusRingRadius`; the
ring's area is drawn again with the control); check boxes and radio
buttons filled with the accent when checked; slim scroll bars (a rounded
rail and outlined thumb, chevrons for arrows, nothing in their corners);
menus white with a rounded accent bar on the hot item; tabs as real tab
shapes (`Controls.TabPainting`, for tab controls and document tab
strips alike): rounded where they point away from the pages and
outlined in `TabOutline`, the chosen one in the pages' face
(`TabSelectedFace`) running over the pages' outline so it joins its page
with no line between them, in front of its neighbours, with the
accent's bar (`TabAccentBarHeight`) along its outer edge and, once the
keyboard is used on the tab control (focus by Tab, the arrow keys,
Ctrl+Tab; not a click on a tab, `TControl.FocusingByPointer`), the
focus ring inside it; the others a little lower on a recessed surface
(`TabFace`) that fades smoothly towards `TabHotFace` under the pointer
and back when it leaves; a disabled tab flat and quiet; tabs below or at
the sides drawn the same way turned;
rounded progress and slider fills in the accent; group boxes as rounded
separator-coloured frames with a bold caption; flat list headers with
separators; soft rounded faces on tool and part buttons; charts framed
by a rounded outline, the first series in the accent. Every other bevel,
edge and etched line is drawn as an outline or a separator, and disabled
text has no emboss (`DisabledTextEmboss` transparent). `Controls.Painting` holds the
pieces they are painted from: bevels and edges whose lines grow with the
scale when `ScaledBevelLines` is set (`BevelLine` pixels a line: one up
to 150%, two from 175%; `BevelWidth` is a whole two-line bevel, what a
sunken field keeps clear inside its edge), etched lines, header bands
(a vertical gradient drawn a pixel row at a time, `Drawing.Canvas`'s
`FillVerticalGradient`), arrows, a status bar's size grip and a
splitter's dots. In the modern look buttons light up under the pointer
(`HotButtonFace`) and darken when held, the default button's outline is
two lines; `TButton` can also be flat (an edge only when hot), a split
button (an arrow part behind an etched line opens `DropDownMenu`) or a
drop-down button. A `TGroupBox` has a `HeaderStyle`: etched (the text
in the frame), a golden header band or a navy section band over a
lighter body (the Control Panel's pages); a theme without bands
(`HeaderBandsShown` false) draws them all etched. Progress bars fill
with gradient blocks (green) or, with `Marquee`, moving diagonal
stripes on a timer of their own; pop-up menus have a shaded icon column
with an etched line beside it; the calendar's month bar is a filled
blue bar with button arrows (`CalendarHeaderFilled`); status bars are
one sunken strip with etched separators and a size grip
(`StatusBarEtched`); tooltips have a thin dark frame
(`TooltipBorder`). The Control Gallery's Panels and groups page shows
the bands, its Buttons page the buttons and its Sliders and progress
page a marquee.

**libcontrols** builds windows out of controls. `TControl`
(`Controls.Base`) has a parent, children, bounds in logical units within
the parent (or a side to dock to, in the order they were made; one
docked to the client area fills what the others leave, whenever it was
made; written `Parent` may move it into another window: the old
window forgets it - focus, capture, hover, caret, drag - and it and
each of its children hear `WindowChanged` to set up again what they
keep of their window), and virtual handlers (paint on a
canvas whose origin is its own top left, clipped to it; pointer, wheel,
keys, focus, size); the `On...` events let code hook any control without
making a new class, and a control tells its parent what happened through
a `MessageNotify` message (also `OnNotify`). New controls are made the
same way as the library's. `TControlWindow` (`Controls.Window`) hosts a
tree of them: it paints them, sends the pointer to the control under it
(and to the one pressed until the button is let go: the server captures
the pointer for the window meanwhile), keys to the focused one (and up
to its parents until one uses them), moves the focus with Tab and
Shift+Tab, and presses the default and cancel buttons on Enter and
Escape. The caret is the window's (`Controls.Caret`), one for its
focused control: a toolkit asks for one the window draws by inverting
the pixels under it (`CreateCaret`, `SetCaretPosition`, `ShowCaret`,
what the LCL uses), and the text boxes (edit, password, multi-line, and
so the combo box's and numeric up/down's edit and the LCL's edits and
memos) draw their own bar and tell the window where it is as they paint
(`PlaceOwnCaret`, drawing it when `OwnCaretShowsNow`). Either way the
window blinks it at the setting `Keyboard/CaretBlinkTime` (milliseconds
shown, then hidden; 530 when missing, 0: no blinking;
`Windowing.CaretSettings`, read when a program first needs it),
painting only the caret's rectangle each time; it is shown again at
once on every key and every move, a toolkit that hides it while it
paints and shows it where it was does not start its blink over, and it
is hidden with its timer stopped while the window is inactive or
nothing has a caret, so an idle window never wakes for it. Fades of a
control's parts (a tab under the pointer) are `Controls.Fades`: a level
from 0 to 255 per part eased towards a target (`Controls.FadeLevels`),
a timer ticking every 16 ms only while something fades and telling the
control which parts to paint again (`InvalidatePart`). So far: label,
panel, group box, button, check box, radio button (one checked among
its siblings), edit box (one line, UTF-8 by characters, caret,
selection, scrolling), progress bar, scroll bar,
slider (`Controls.Slider`: a value on a groove with tick marks, the
thumb put where the groove is pressed and dragged, the arrow keys,
Page Up and Down, Home and End; `OnRelease` once a drag ends, for what
is slow to apply) and status bar (`Controls.Text` draws text fitted
with "..."), list box,
multi-line edit box (`Controls.TextEdit`: positions are a line and a
character), combo box (its text always the chosen item's, also when the
items change under it), menu bar and pop-up menus (`Controls.Menus`;
a menu stays inside the work area of the display it opens on,
`Controls.MenuPlacement` and `Windowing.Displays`' `WorkAreaAtPoint`:
a context menu with no room below or to the right opens above or to the
left of its point, a drop-down with no room below its heading opens
above it, a submenu opens beside its item where it is seen, to the left
without room to the right, moved up to fit; a menu taller than its room
is cut to it and scrolls, under arrows at its top and bottom that scroll
it while the pointer rests on them, faster with a button held, and with
the wheel, and Up, Down, Home, End, Page Up, Page Down and an item's
letter bring the item they pick into view; the LCL's menus are these, so
its programs' long menus scroll too; a combo box's list is placed the
same way; an item marked `IsDefault`, what a double click would do, is bold),
toolbar, tab control, tree view (dotted lines joining nodes to their
parents and siblings, drawn a row at a time, as thick as the display's
scale makes a logical unit; a small stock icon before a node's text if
it has one; nodes taken away again with `DeleteNode`, the choice going
to the parent; `NodeAt` and `DropTarget` for context menus and drops),
splitter (`Controls.Splitter`: dragged to give the pane docked before
it another width or height; `KeyboardMovable` ones take the focus and
move with the arrow keys) and list view. Controls that own children
place them in their `Layout` with `AssignBounds` (which, unlike
`SetBounds`, does not ask the parent to lay out again) and keep their
own children's notifications (a scroll bar's) out of `OnNotify` by
overriding `ReceiveMessage`.

**Navigation controls** (a file manager's or a browser's window, in
either theme; their plain arithmetic in units of its own, checked on
the host by `make navigation-controls-test`, and their glyphs and flat
hot faces in `Controls.PartPainting`):

`Controls.TabStrip`: `TTabStrip`, a row of document tabs along the top
of a window, holding no pages (the program shows what the active tab
stands for). A tab has a caption, a picture of `Images`, a hint and
`Data`; `AddTab`, `InsertTab`, `DeleteTab`, `MoveTab`, `ActiveIndex`
(the user's choices give `OnChange`). The tabs share the width between
a minimum and 240 logical units (below the minimum only when they would
not fit; `Controls.TabStripLayout`), captions cut with "...". A "+"
button after the last tab (`OnNewTab`), a close button on the active
and the hovered tab and a middle click (`OnCloseTab`), a tab dragged
sideways moving among the others as it goes (`OnTabMoved`), dragged
out above or below the strip and let go there (`OnTabDraggedOut`, with
the screen point, logical units, for a new window), a right click
(`OnTabContextMenu`). In the outlined look its tabs are a tab control's
(standing on a line along the strip's foot, the active one joining what
is below with the accent along its top, the others fading lighter under
the pointer); with header bands the strip is recessed and the active
tab is the face running into the content below with a gold line on top;
the classic look has bevelled tabs. `TabBounds`,
`CloseButtonBounds`, `NewTabButtonBounds` (pixels) are for tests.

`Controls.BreadcrumbBar`: `TBreadcrumbBar`, an address bar that looks
like an edit field: `SetSegments` (captions and the paths they stand
for), an optional picture first (`RootImageIndex`). A segment is a flat
button (`OnNavigate`), its chevron a pop-up menu of the folders inside
(`OnListChildren`; the chevron points down while it is open, from the
menu list's new `OnClosed`), choosing one navigates into it
(`JoinChildPath` in `Controls.BreadcrumbLayout`). Segments that do not
fit collapse from the left into an overflow button listing the hidden
ancestors. A click on the empty part (or `BeginEditing`) swaps in an
edit box with `EditText` selected: Enter gives `OnPathEntered`, Escape
or losing the focus goes back. Every change asks `OnComplete` for
suggestions, shown under the bar by `Controls.SuggestionList` (a pop-up
list that leaves the typing to the field: Up and Down move, Enter or a
click takes one, Tab completes). `SegmentBounds`, `ChevronBounds`,
`OverflowBounds`, `EmptyAreaPoint`, `IsEditing`.

`Controls.CommandBar`: `TCommandBar`, a strip of flat command buttons
(`TCommandButton`: a 16-unit picture of `Images` and its caption, or
the picture alone; `Enabled`, `Visible`, `IsToggle`/`Down`, `Hint`,
`Tag`, `AlignRight` for the far end). `AddCommand`, `AddDropDown` (its
menu filled by the program each time, `OnOpening`, and popped up under
it), `AddSeparator`. An overflow button ("...") ends the commands: what
does not fit moves into its menu from the end (`Controls.CommandLayout`)
as items doing what the buttons do, then the program's own
(`OnOverflowOpening`). `ButtonBounds` in pixels.

`Controls.ProgressDialog`: `TProgressDialog`, a non-modal dialog for a
long operation: a heading (`SetHeading`), "34% complete", a bar, Pause
and Resume (`OnPauseChanged`) and Cancel (`OnCancel`, as is its close
button); "More details" (`Controls.DisclosureButton`) opens a graph of
the speed over the operation with the current speed as a line
(`Controls.ThroughputGraph`, drawn with libdrawing's anti-aliased
shapes) and the speed, the item, the time left and the items left. The
program calls `UpdateProgress` as it goes; `Controls.TransferRates`
turns its samples into a smoothed rate (the plain average for the first
seconds, then an exponential moving average; paused time skipped), a
time left ("About 2 minutes") and sizes ("34 MB"). Its owner's taskbar
button shows the progress too (paused in its own colour) until the
dialog goes.

The taskbar, for programs: `Windowing.TaskbarButtons` puts a progress
bar on a window's button (`SetTaskbarProgress`, `SetTaskbarProgressOf`:
normal, paused, error or of unknown length), an overlay on it
(`SetTaskbarOverlay`: a name of the icon theme), asks for attention
(`FlashTaskbarButton`) and gives its thumbnail up to seven buttons
(`SetThumbnailButton`; a press reaches `TWindow.OnThumbnailButton`: the
image viewer's Previous and Next); `Windowing.WindowThumbnails` gives a
window's thumbnail; `Windowing.Notifications`' `ShowNotification` shows
a message with a title and a text by the notification area, and
`OnNotificationAnswered` and `OnNotificationIconClicked` hear what came
of it and clicks on the program's icons. A program's menu on the
taskbar comes from `Configuration.ProgramMenus` (kept in the user's
settings, group ProgramMenus, a section per program named by its
executable; the store `Configuration.ProgramMenuStore`, the lists
`Configuration.ProgramMenuLists`): `NoteOpened` when a document or
place is opened (Notepad's files, the image viewer's pictures, the file
manager's folders, Tuxcat's pages: the recent and frequent items) and
`SetProgramTasks` for what the program offers (the file manager's Home,
Computer and Recycle bin; Tuxcat's New window, Downloads and History);
the shell pins, unpins and forgets items.

**Layout without positions.** A control's place comes from its parent's
`Layout`, which calls `PlaceChildren` with the parent's client area
(its pixels less its `ContentPadding`). Docked children (`Align`) take
strips along the sides in `DockOrder` (lower first, nearer the edge;
equal ones in the order they were made), each with its `Margins` kept
clear, then the client-docked ones what is left. The rest are where
their `Bounds` say, and their `Anchors` (default left and top) keep their
distances to those edges of the client area as it resizes: the client
area's size is captured the first time it has one after `SetBounds`,
unless the parent has a design size (`SetDesignSize`: the client area
its children's `Bounds` were chosen for), whose distances they keep
however large the parent is when first laid out (a page made for 456 x
352 shown in a maximized window); left and right together stretch,
neither keeps the middle at its share (as the LCL and WinForms do). A
tab control gives its pages the design size they have at its `Bounds`
(`DesignPagesForBounds`), for pages whose controls are anchored. `AutoSize` makes a control take
`PreferredSize` (logical units, virtual: labels, buttons, check and
radio boxes, edit boxes' and combo boxes' heights, group boxes and
panels from their children, toolbar, status bar, progress bar, slider,
tab control, calendar, checked list box, numeric up/down, date and time
picker, picture box, chart), again whenever its text, its children or the
scale change; `MinWidth`, `MinHeight`, `MaxWidth` and `MaxHeight` (0: no
maximum) are kept by docking, anchors, splitters and every container.
(`Margins` and `ContentPadding` rather than `Margin` and `Padding`: many
controls have constants of those names, which a property would hide.)
The arithmetic is apart from the controls, in units that build on the
host and are checked there (`make controls-test`, tools/ControlsTest):
`Controls.LayoutRules` (anchors, docking, constraints, a place in a
cell), `Controls.FlowArrangement`, `Controls.TableArrangement` and
`Controls.SplitRules`; so do where menus go and how far a long one
scrolls (`Controls.MenuPlacement`) and fades' levels
(`Controls.FadeLevels`). Changes do not lay out at once: `SetBounds`,
`Align`, `Visible`, anchors, margins, padding, constraints, `AutoSize`
and new or freed children call `RequestLayout`, which marks the control
(and the path to it) and the window's host; the host lays out the marked
parts once (`PerformPendingLayout`), before the window paints (the new
`TWindow.BeforePaint`), before it looks for the control under the
pointer, and whenever someone reads a control's `Bounds` or
`PixelBounds`, so places read are always current, many changes cost one
layout, and nothing is painted half laid out. A layout that asks for
more (a scroll bar appearing) runs again, up to four rounds. A control
being freed is never laid out: `BeforeDestruction` marks it before any
destructor runs (a subclass frees its own fields before `TControl.Destroy`
frees the children, and a child freed then may read its place), and
`ArrangePending` and `ArrangeContents` pass over a control with an
ancestor going away.

Containers that place their children themselves override
`PlaceChildren`: `TFlowLayoutPanel` (`Controls.FlowPanel`: children at
their sizes, with margins, left to right, top down, right to left or
bottom up, wrapping or not, `AutoSize` to its content);
`TTableLayoutPanel` (`Controls.TablePanel`: columns and rows Absolute,
AutoSize or Percent of what is left, children in cells given by
`SetCell` and `SetSpan` or the next free one, the table growing by rows,
columns or not at all (`GrowStyle`); a child's anchors place it within
its cell, docked to the client area it fills it); `TSplitContainer`
(`Controls.SplitContainer`: `Panel1`, a `TSplitter`, `Panel2`, side by
side or one above the other, `SplitterDistance`, `Panel1MinSize` and
`Panel2MinSize`, `FixedPanel` keeping its extent on resize, the share
kept if none; `Panel2Collapsed` hides the second panel and the splitter
until it comes back with the extents it had). A scrolling panel gives
both scroll bars their new place before either may scroll it, so one
bar's change cannot scroll back to where the other still was. A text
toolbar button added with width 0 is as wide as its caption; an image
button added with width 0 also makes room for its picture. Such a
button is measured again whenever the toolbar is laid out (another
scale or text face, a new caption or picture): when it needs another
width it grows or shrinks and the items after it move along, so its
caption is never cut short; buttons given a width keep it.
`TToolBar.AddControl` puts any other control (an edit box, a combo box,
a label) in line with the buttons. A `TPanel` with `AutoScroll` shows scroll bars when its
children need more room, scrolls with them, the wheel and the keys its
children leave alone, and brings a descendant focused from the
keyboard into view (the window calls `DescendantFocused` on each
ancestor; one clicked stays where it is under the pointer). Without
`HorizontalScrolling` it scrolls only up and down: its content is laid
out as wide as the panel less its vertical bar (what is anchored to
both sides stretches or reflows) and at least as tall as the panel
(what is anchored to the top and the bottom, or docked to the client
area, fills the height there is), the bar appearing once the content
needs more height than there is (`VerticalScrollLayout` in
`Controls.SplitRules`, checked by `make controls-test`). A
`TScrollBox` (`Controls.ScrollBox`) is such a panel: a page made for
one size goes in docked to the client area, with that design size, and
scrolls when the window is smaller. The Control Gallery's
Layout page shows them all; the Control Panel's password dialog is laid
out by a table (pixel for pixel where it was), and the common dialogs'
OK and Cancel are anchored to the bottom right.

**Picking values.** A checked list box (`Controls.CheckedListBox`) is a
list box with a check box before each item (`Controls.CheckMarks`
draws the box for check boxes too; the list box draws each item through
a virtual `PaintItem` after an `ItemIndent`): Space toggles the item
with the focus, a click on its box toggles it, `AllowMixed` adds a third
state; `OnItemCheck(Index, Checked)` and `NotifyItemChecked` tell of a
toggle, `Checked[Index]`, `State[Index]`, `CheckAll` and `UncheckAll`
are for programs; an item's state is kept in `Items.Objects`, so it
follows the item. A numeric up/down box (`Controls.NumericUpDown`) is
an edit box that takes only the characters of a number, with spin
buttons (`Controls.SpinButtons`) beside it: `Minimum`, `Maximum`,
`Increment`, `DecimalPlaces`, `ThousandsSeparator` and `Hexadecimal`
(`Controls.NumericValues` rounds, clamps, shows and reads); the arrows,
Page Up and Down, the wheel and the buttons step it, what was typed is
taken when the box loses the focus or Enter is pressed (put back if it
is no number), and `OnValueChanged` tells of a new value. A held spin
button repeats (`Controls.AutoRepeat`: a kernel timer the message loop
waits on through `Windowing.HandleWatches`, so a control needs no
window timer of its own). The month calendar (`Controls.Calendar`)
shows six weeks starting on `FirstDayOfWeek`, with ISO week numbers
(`ShowWeekNumbers`), today outlined (in the program's time zone) and a
line to go to it (`ShowToday`), bold dates, `MinDate` and `MaxDate`,
and a run of up to `MaxSelectionCount` dates picked with Shift or by
dragging; the header's buttons move a month, its title zooms out to the
months and then the years (a click or Enter zooms back in); the arrows,
Page Up and Down (a month; with Ctrl a year), Home and End move the
date with the focus frame. `OnDateChanged` tells of a new selection,
`OnDatePicked` of a date clicked or Enter. Its date arithmetic
(`Controls.CalendarDates`: day numbers, days of the week, the grid's
first cell, ISO weeks, months added with the day kept within the month)
and where its parts go (`Controls.CalendarLayout`) are plain units. The
date and time picker (`Controls.DateTimePicker`) shows a value as the
fields of a pattern (`Controls.DateFormats`: `yyyy-MM-dd`,
`dddd, d MMMM yyyy`, `HH:mm:ss`, `h:mm tt`, text in quotes; the short or
long pattern of `DateTimeKindDate`, `DateTimeKindTime` or
`DateTimeKindDateTime`, or the program's own), one picked at a time:
Left and Right (or a separator typed) move between them, Up and Down
(the wheel, the spin buttons beside a time) step one, wrapping within
its range and keeping the day within the month, digits type it and go
on when it is full, A and P choose the half of the day. A picker with a
date drops a calendar in a pop-up (the button, Alt+Down or F4); a day
clicked there is taken. `ShowCheckBox` adds a check box for "no value"
(`Checked`); `MinDate` and `MaxDate` hold the date; values are local
times of `TimeZone` (the program's zone unless set: `SetToNow`,
`UnixTime`, `SetUnixTime`). `tools/DateControlsTest` (make
date-controls-test, part of make test) checks the plain units on the
host.

**Charts** (`Controls.Charts`: `TChart`) draw lines, areas, bars and
pies from a model (`Controls.ChartModel`: series, two axes, a title,
the legend's place, `Horizontal` bars, `PieLabels`, `Framed`). A series
(`Controls.ChartSeries`) is a kind, a name, a colour (0: the palette's,
`Controls.ChartPalette`, eight hues lightened on a dark field) and its
points, (X, Y) or a category and a value (`AddCategoryValue`); lines
may have markers or go in steps, areas and bars may be stacked (bars
grouped otherwise), a pie may have an exploded slice and a hole (a
doughnut, `HoleRatio`). `MaxPoints` keeps the newest points only and an
axis with a `Window` shows the newest stretch, so a scrolling graph adds
a point at every look for the cost of a repaint of its own rectangle.
Axes (`Controls.ChartAxes`) are automatic (ticks of 1, 2 or 5 x 10^n;
steps nice in KiB/MiB for bytes, a clock's for durations:
`Controls.ChartScale`), fixed, or a window counted back from the newest
value (a time axis), with grid lines, a title and labels in a format
(number, percent, bytes, duration: `Controls.ChartFormat`) or by
`OnFormat`. The pointer shows a crosshair at the nearest X with a
tooltip of the values (over a bar or a slice, its value); a click on a
legend entry hides or shows its series or slice (`OnSeriesToggled`).
Laying out (`Controls.ChartLayout`), stacking and pie angles
(`Controls.ChartValues`), painting (`Controls.ChartPainting` and the
`Chart...Painting` units, anti-aliased through libdrawing, slices by
`Drawing.SmoothArcs`) and hit testing (`Controls.ChartHitTesting`)
need no window, only libdrawing and libfont (`Controls.ChartStyle`
carries the colours, faces and scale), so `tools/ChartTest` (make
chart-test, part of make test) checks the logic and draws charts on
surfaces on the host, looking at their pixels. The Control Gallery has a
Charts page with one of each kind; Task Manager's graphs are charts.

**Context menus and dragging** belong to every control
(`Controls.Base`, `Controls.Window`). A right click, when the button is
let go over the control it was pressed on, and Shift+F10 or the menu key
for the focused control, call `ContextMenu` (`OnContextMenu`, with the
point in the control's pixels: the pointer's, or `KeyboardContextPoint`,
which a list view puts on its focused item). A control starts a drag of
some data while a button is held (`BeginDrag` with a `TDragData`:
`Controls.DragData`, text with a format naming it, "text" or
"file-list", and the control it came from); the window then owns the
data, and as the pointer moves asks the control under it, then its
parents until one answers, what a drop there would do (`DragOver`,
`OnDragOver`: nothing, copy or move, given the modifiers; asked again
when Ctrl or Shift change), tells the one that answered when the pointer
leaves it (`DragLeave`), and on the button's release hands it the data
(`DragDrop`, `OnDragDrop`) once the drag is over (so a drop may ask in a
dialog). Escape, or the window losing the keyboard, ends a drag without
a drop.

The list view shows its items (`Controls.ListItems`: texts by column,
an icon with a mark over it for a symbolic link, selected or not, a
pointer for the program) in four views:
details (columns under a header that can be clicked and resized; a
`SpringColumn`, such as a name or a message, takes the width the
others leave over, so the columns fill the list as it grows and give
it back down to the column's own width as it shrinks:
`SpringColumnWidths`, checked by `make controls-test`; columns wider
together than the list scroll sideways, header and rows together, with
a scroll bar along the bottom and the sideways wheel: `ScrollLeft`), list
(names in columns flowing down, then across), small and large icons.
Every view is a grid of equal cells (`Controls.ListViewLayout`): one
per line in details; filled across, then down, for icons; down, then
across, in the list, which scrolls sideways. A "line" is a row of cells
or a column of them, so scrolling, the arrow keys and hit testing are
the same code in every view; `Controls.ListViewPainting` draws the
header and an item in each view (details rows with the small icons too
if `IconsInDetails`; under a large icon a name that does not fit takes
two lines, broken after a space, dot, dash or underscore where one is
in reach). Icons (`Controls.Icons`) are the program's own surface,
stretched to the size the view and the display scale need, or a stock
icon: the icon theme's picture of it (`StockIconNames`, below) at the
box's size in pixels; without the theme's file the older stock icons
are drawn as shapes at that size (a text document, a folder, and in
`Controls.FileIcons` a plain file, a program, a fixed and a removable
disk, the home folder, the computer, and the arrow over a link's icon,
on the design grid `Controls.PictureGrid`, which the desktop's
pictures use too) and the newer ones as the nearest older one. The
stock icons: documents of each kind (text, document, spreadsheet,
presentation, PDF, image, audio, video, archive, settings, font,
unknown), the folder, the open folder and the folders with an emblem
(documents, pictures, music, videos, downloads, projects, public,
templates, compressed), the drives (fixed, removable, optical, USB,
memory card, solid state), the network, the internet, the trash empty
and full, the favourites and the applications. Overlays
(`TIconOverlay`, `DrawIconOverlay`) are drawn over an icon: a link's
arrow, locked, synced, updating and attention.
`Controls.FileTypeIcons` picks the stock icon of a file from its
extension (`IconForFileName`: png a picture, wav a note, zip an
archive...) and of a folder from its name (`IconForFolderName`:
Documents, Pictures, Music, Videos, Downloads, Projects, Public,
Templates, Archives); Files uses both.

The icon theme: every icon is `/usr/share/icons/NAME.ico` (an index of
them in `index.txt`), holding the same picture at 16, 20, 24, 32, 40,
48, 64 and 96 pixels with alpha (32-bit DIB entries up to 48, PNG above).
The set is the project's own, drawn with vector shapes when the system
is built (`userland/data/icons/make-icons.py` with pycairo; the definitions
in `userland/data/icons/iconkit`, one module a group: places, folders, file
types, programs, actions, status, devices, overlays, and the pointers),
in one three-quarter view (fronts rising a little to the right, depth
going back up and right), lit from the top left, dark outlines and a
gloss; the 16, 20 and 24 pixel pictures are simplified (fewer lines,
thicker marks) so they stay crisp. `make-icons.py --sheet FILE.png`
draws a contact sheet of the set. Names: places (`computer`, `home`,
`network`, `internet`, `drive`, `drive-removable`, `drive-optical`,
`drive-usb`, `memory-card`, `drive-ssd`, `trash-empty`, `trash-full`,
`applications`, `favourites`, `library`), `folder-*`, `file-*`,
`overlay-*`, programs `app-*`, actions `action-*` (back, forward, up,
down, refresh, delete, add, remove, search, find, options, info,
warning, error, question, new, open, save, print, cut, copy, paste,
undo, redo, bold, play, stop, pause, zoom, lock, log-off, suspend,
shut-down), message boxes' `dialog-*`, `status-*` (network online,
connecting, limited, no-link, offline; sound on and muted; battery
levels and charging; mains power; security; notification) and
`device-*` (printer, scanner, camera, webcam, audio, keyboard, mouse,
display). `Controls.IconFiles` reads them (only libimage, so the host
checks it: `make icon-test`): an icon wanted at a logical size and
scale is `IconPixelSize` pixels (16 at 125 % is 20), drawn from the
file's entry of that size, else the nearest larger shrunk (Mitchell),
else the largest grown (`TIconDirectory.NearestEntry`); only the entry
asked for is decoded, each file read once and each size made once, and
a name without a file remembered as such (`LoadThemeIcon`,
`IconPicture`, `FindIconFile`, `ForgetIconFiles`; `SetIconDirectory`
for the test). `Controls.IconTheme` draws one into a box
(`DrawThemeIcon`, `DrawThemeIconAt`) or adds every size to an image
list (`AddThemeIcon`), each saying whether the icon was there so the
caller can draw its own picture instead. On a dark theme (the face's
relative luminance under 0.2: Contour Dark) an icon drawn in dark ink
alone is taken from its light variant, `NAME-on-dark`, when the theme
has one (`ThemedIconName`; `action-bold-on-dark`, `action-close-on-dark`),
so the bold glyph and the close crosses read on dark surfaces; an image
list keeps the pictures it was given. From the theme: the stock
icons, the desktop's icons and the Start menu's
(`Desktop.ProgramPictures.ProgramIconNames`; Lock, Log off, Suspend and
Shut down too), the notification area's pictures (the
`NotificationPicture*` numbers are unchanged: information, warning,
sound on and muted, network online, connecting, limited, no cable, no
adapter), the message boxes' signs, the Files and Control Gallery
toolbars and the Control Panel's page list (`ControlPanel.PageList`).
With `MultiSelect` several items are selected (Ctrl+click toggles one,
Shift+click and Shift with the moving keys select from the anchor,
Ctrl+A all; `Selected[Row]`, `SelectedCount`); `ItemIndex` is the item
with the focus. `SortByColumn` sorts by a column's texts, as numbers
(the number a text starts with) or by `OnCompare`, and puts an arrow on
that column's header; `SortWith` takes any comparison. The sort is a
stable merge sort (`Controls.ListSorting`), so ties keep their order.
A right click asks for a context menu (`OnContextMenu`, when the button
is let go, so the release does not choose from the menu at once): on
an item not selected it first selects that item alone, so the menu is
about what was clicked; Shift+F10 asks for one at the focused item.
With `SortOnHeaderClick` a header click sorts (again: the other way).
Typing a name's first letters goes to it (`Controls.TypeAhead`: letters
typed within a second make a prefix, the same letter again steps
through the names starting with it). `EditItem` renames an item in
place: an edit box over its name (`Controls.ListEditing`, the name
without its extension selected), Enter or a click elsewhere takes the
new name (`OnEdited` may refuse it), Escape keeps the old one. A right
press selects the item under the pointer unless it is selected already
(the context menu is then for the selection). With `DragEnabled`, moving
the pointer four units with the button held on an item starts a drag
(`OnStartDrag` gives the data); a press on one of several selected items
keeps them all selected until the button is let go without a drag, so
they can be dragged together; `DropTarget` shows the item a drop would
go to.

A click with Ctrl or Shift is told by the modifiers: the display server
puts the keyboard's modifiers (from the newest key event) in every
pointer event, and libwindowing keeps those of the newest event
(`HeldModifiers`).

The edit boxes share the edit commands (`Controls.EditCommands`): Ctrl+X
or Shift+Delete cuts, Ctrl+C or Ctrl+Insert copies, Ctrl+V or
Shift+Insert pastes, Ctrl+A selects all, and a right click shows the
same in a context menu (when the button is let go, so the release does
not choose an item), greyed when they cannot be done. They go through
`Controls.Clipboard`: text in a store behind `ClipboardText` and
`SetClipboardText`. Files cut or copied are a file list on it
(`Controls.FileLists`), a text any program can read:

    file-list copy
    file:///home/user/notes.txt
    file:///home/user/My%20Pictures

The first line says what pasting does ("copy", or "cut": move the
files); each line after it is a file URI (RFC 8089: "file://", the
absolute path with every byte but letters, digits, "-", ".", "_", "~"
and "/" written as "%" and two hexadecimal digits). Reading also takes
plain absolute paths and skips empty lines; text without the header is
not a file list. Dragged files carry the same text (format
"file-list"). The store is the display server's system clipboard
(`Windowing.Clipboard`): text as UTF-8, file lists in their own format
with the plain paths beside them as text (`SetClipboardFileListText`;
pasting files into an edit box gives their paths); within the program
while it has no display server. Every program's edit boxes, Notepad,
the terminal and Files share it, so text and files cut or copied in one
program are pasted in another, and stay after it ends.

Drags of text and file lists go through the display server
(`Controls.SystemDrag`, `Windowing.DragAndDrop`), so they reach other
windows and programs: `BeginDrag` hands the data to the server, and
each window a drag comes over asks its controls just as for a drag of
its own (`TControlWindow.DragOver`, `DragLeave`, `Drop`: a drag of this
program's own shows its `TDragData` with the source control, one from
another program is read when it first comes over and has no source).
The drag ends when the server says what the drop did, and the control
pressed then hears the button let go. A program's own formats stay
within the window, as before. Edit boxes, the multi-line edit box and
the terminal take dropped text (and files, as their paths: the terminal
quotes them for the shell); Files drops move or copy files between its
windows in different processes as within one; the desktop opens files
dropped on a program's icon with that program (`Desktop.FileDrops`).
A one line box pastes up to the first line break; the multi-line box
splits what it pastes into lines.

The multi-line edit box is three layers. `Controls.TextView` shows the
lines: in rows, one per line or, with `WordWrap`, as many as a line
breaks into at the box's width (soft breaks after the last space that
fits, a word wider than the box broken where it stops fitting:
`Controls.TextWrap`), scrolled by rows (the scroll bar, the wheel,
moving up and down keeping to one X; Home and End go to the ends of
the row), sideways without word wrap; in the face `SetFont` picks (a
family, a size in points, bold or not; the monospaced one at the
theme's size by default). `Controls.TextLayout` lays a line out as
libfont measures it, with tabs to stops every eight spaces' widths, and
draws a range of it; the view remembers how many rows each line takes
(laid out again only when the line, the width or the face changes) and
the line laid out last, and draws only what shows of a long line, so a
text of hundreds of kilobytes scrolls, finds and wraps at once.
`Controls.TextEdit` edits: every change goes through one place, which
records it (`Controls.TextUndo`: the text removed at a position and the
text put there) and sets `Modified`; `Undo` (Ctrl+Z) and `Redo`
(Ctrl+Y) go by groups: characters typed one after another (a word at a
time), Backspaces in a row, Deletes in a row, and anything else (a
paste, a line break, a replacement, every replacement of a "replace
all") alone; moving the caret starts a new group. `FindText` selects
the next match after the selection or the one before it, with or
without matching case (`Controls.TextSearch`; within a line, A to Z
matched to their small letters), `ReplaceNext` replaces the selected
match and finds the next, `ReplaceAll` replaces every one as one change
to undo, `GoToLine` moves there, `ReplaceSelection` inserts at the
caret, and `OnCaretMoved` tells where the caret went. Ctrl+Home and
Ctrl+End go to the ends, Ctrl with the arrows by words. Positions,
undo, wrapping and search are plain logic: `make text-test` (part of
`make test`) builds them on the host (`tools/TextTest`) and checks
UTF-8 positions, how changes group, where lines break and what is found.

Pop-ups (`Controls.Popups`: menus, a combo box's list) are windows
without a frame, topmost and never activated: the owner keeps the
keyboard and hands its keys to the open pop-up (`TControlWindow.Popup`);
the pop-up captures the pointer, so a press anywhere else dismisses it;
a pop-up is freed through a posted message, once its own events are
over. They are placed in screen units: the server tells a program where
its window is whenever it moves (`EventMoved`, `ScreenLeft` and
`ScreenTop`). In a chain of menus only the newest pop-up holds the
pointer and passes what happens over its parents and the menu bar to
them.

Pop-ups are owned by the window they open from. Opening one ends the
press that opened it in the owner (`TControlWindow.Popup`): the pop-up
holds the pointer, so that press never sees its release, and the
owner's moves after the pop-up closes go to the control under the
pointer again. `MeasurePopupMenu` and `PopupMenuItemTop` tell how big a
pop-up menu will be and where its items are, so it can be opened where
it fits (above a taskbar). Tooltips (`Controls.Tooltips`): a line of
text, or several (a line break starts one), in a small box
(`Theme.Tooltip`) without a frame, owned by the window it describes and
placed above the point it is about, kept on the display, or below the
pointer when there is no room above (`ShowTooltipNear`).

**Hints.** Every control has a `Hint` (several lines allowed) and
`ShowHint` (True unless set); a control with parts says which part's
hint is at a point and what area it is about (the virtual `HintAt`: the
taskbar's notification area gives each icon's tooltip). Each control
window has a hint manager (`TControlWindow.Hints`, `Controls.Hints`)
told of the pointer's moves (not while a button is held), presses, keys,
the pointer leaving and the window going inactive: the hint under the
pointer is the deepest control's that has one, else its parent's (a
control with `ShowHint` False shows none). The timing is a state
machine over a clock it is given (`Controls.HintTiming`, tried on the
host): shown after the pointer rests 500 ms (moving on the target starts
the wait again), gone on another target, on leaving, on a press or key
(then not again until another target) or after 10 s; from one shown
hint to the next target the next shows after 50 ms (also within 500 ms
of leaving one). `Hints.OnShown` tells the program (the taskbar and the
Control Gallery print it).

**Timers.** `TTimer` (`Controls.Timers`): `Interval` (ms), `Enabled`,
`OnTimer`, an optional `Owner` whose display scale is selected first.
Every timer of a program shares one kernel timer that the message loop
waits on through `Windowing.HandleWatches`, set for the earliest due
(`Controls.TimerQueue`), so timers take none of the loop's 32 window
timers and need no window; a timer keeps its rhythm and skips ticks
missed while the program was busy. The hint manager and picture boxes
run on them.

**Pictures.** libcontrols links libimage (and libcompression through
it); a program with controls links them too. A paint box
(`Controls.PaintBox`) is drawn by the program in `OnPaint`: no focus, no
background unless `Color` is set (the parent shows through), painted
whole when its size changes, `Repaint` paints at once. A picture box
(`Controls.PictureBox`) shows a `TImage` it takes (`TakeImage`) or reads
(`LoadFromFile`, with orientation and sRGB applied); an image's pixels
count as logical units, so it is scaled with the display. `SizeMode`
(`Controls.PictureGeometry`, tried on the host): normal (top left),
stretch, zoom (fit, proportions kept, centred), centre, auto-size (the
box takes the picture's size). A picture shown at another size is
resampled (`Image.Resampling`: Mitchell for stills, triangle for
animation frames) once per size and frame and kept. Transparent pixels
are blended over what the parent drew. Animations (GIF, APNG, WebP, JPEG
XL) play through `TFrameCompositor` on a `TTimer`, each frame for its
delay (under 20 ms: 100 ms), `LoopCount` times (0: for ever); `Play`,
`Stop`, `Playing`, `FrameIndex`; frames are only invalidated while the
box is on the screen. `Zoom` shows the picture at a multiple of its
size in the normal, centre and auto-size modes, its preferred size
following, so in a scrolling panel it scrolls; a picture shown larger
than 4 megapixels or enlarged three times or more is drawn as the clip
leaves it, pixel by pixel, rather than resampled whole, so 3200 % of a
photo costs no more than the window. `Orientation` turns what is shown
(EXIF's eight, every frame of an animation too), `CurrentPicture` is
the picture as shown, `ShowFrame` stops on one frame. A file that cannot
be read leaves a placeholder (an outline, a file icon) with
`ErrorText`. Images go on the system clipboard as PNG and raw pixels
through `Controls.ImageClipboard` (`CopyImageToClipboard`,
`ReadClipboardImage`). An image list
(`Controls.ImageList`) holds pictures of one logical size, each in any
number of pixel sizes: `Add`/`AddVariant` (copies), `AddIcon` (every
size of an ICO file, the deepest entry of each, through
`TIconDirectory`), `AddFromFile` (ICO or any image), `AddStrip` and
`AddStripVariants` (pictures side by side). Drawing picks the exact
pixel size, else the nearest larger, else the largest
(`Controls.ImageSizes`, tried on the host), resampled when not exact,
and greyed (disabled) or tinted with `Theme.Selection` (selected)
(`Controls.ImageEffects`); each size and look is kept. `Draw` draws at
the logical size scaled, `DrawInBox` fitted into a box. List views
(`TListItemOwner.Images`, `TListItem.ImageIndex`), tree views
(`TTreeView.Images`, `TTreeNode.ImageIndex`), toolbars (`TToolBar.Images`,
`TToolButton.ImageIndex`, `AddImageButton`), tab controls (`Images`,
`PageImageIndex`) and menus (`TMenuItem.Images` for the items below it,
`ImageIndex`; drawn in the check column, a checked item framed) draw
from them; without an image list or index the stock icons and surfaces
draw as before. The list does not belong to the controls showing it.

Dialogs (`Controls.Dialogs`): a dialog takes an owner, the window it asks
for: it is centred on it (on the screen without one) and stays above it.
`ShowModal` serves the program's windows in a nested loop (`RunModal` in
libwindowing) until the dialog ends, with it modal: the program's other
windows are disabled meanwhile (and enabled again after, before the
dialog is hidden, so the keyboard goes back to the owner), so the
server sends them nothing and a click on one brings the dialog forward,
while pop-ups (a combo box in the dialog) still work. Buttons made with `AddButton` end it with their
result; Enter and Escape press the default and cancel buttons.
Accelerators (`AddAccelerator`, Ctrl+M say) run before the focused
control sees the key. `ShowMessageBox` lays a message box out for its
text with a sign (information, warning, error, question: shapes drawn
at any size) and OK, OK/Cancel, Yes/No or Yes/No/Cancel, with an
optional owner. `ShowChoiceBox` is the same with buttons of the
caller's own (each as wide as its caption) and an optional check box
under the text ("do this for every file"), and tells the caller just
before it appears (`OnShowing`).

The common dialogs are built from the same controls, on a
`TCommonDialog` (`Controls.CommonDialogs`: OK and Cancel at the bottom
right, `Execute`, and `OnShowing` just before it appears; OK ends it only
if the dialog's `Accept` agrees; a dialog may add a Help button telling
`OnHelp` and an Apply button, which calls its `Apply` - by default
telling `OnApply` - without ending it).

The file dialogs (`ChooseFileToOpen`, `ChooseFileToSave`,
`ChooseFilesToOpen`, and `TOpenFileDialog`, `TSaveFileDialog` with
options) are built in layers, each its own unit: `Controls.FileDialogFrame`
(a resizable dialog, `TDialog.CreateResizableDialog`, with a size grip,
`Controls.SizeGrip`, laying out a "Look in" box, a toolbar with Back,
Up one level, New folder and a View drop-down: thumbnails, tiles, icons,
list, details; the places bar on the left, `Controls.PlacesBar`: Recent,
Desktop, Documents, Computer, Network; the item view of the files; the
name box, the type box, the optional "Open as read-only" box and Help
button, and OK as a split button with "Open as read-only" when asked),
`Controls.FileDialogNavigation` (places, `Controls.FileDialogPlaces`:
a folder, the recent files, Computer with its volumes, Network; the
"Look in" rows, Desktop, Home, Documents, Computer, each volume with the
folders down to the one shown; the history behind Back; reading a place
into items, `Controls.FileDialogItems`, sorted by a header click, folders
first; the filters; thumbnails; watching the folder shown so it is read
again when another program changes it, keeping the selection),
`Controls.FileDialogFiles` (what the file manager does to items, on a
smaller scale: a context menu on an item, Select, Open, Cut, Copy,
Delete, Rename, Properties, and on the empty space, View, Arrange icons
by, Refresh, Paste, New > Folder, Properties; Backspace up, F2 renames
in place, F5 reads again, Delete and Shift+Delete, Ctrl+X/C/V, Alt+Left
and Alt+Up; dragging items onto a folder in the list, or out to other
programs; deleting, pasting and dropping are done by the file manager,
`files --trash`, `--delete`, `--copy-to`, `--move-to`, through
`Controls.ShellCommands`, so they show its progress and conflict
dialogs) and `Controls.FileDialog` (the name box and OK). The name box
takes a name, several quoted names, a path relative to the folder or
absolute ("~" for home) or a pattern: a folder is opened, a pattern with
"*" or "?" (with a folder part too, "docs/*.md") becomes the filter, and
anything else is the file. While typing, the names in the folder that
start so drop under it (`Controls.NameCompletion` over
`TSuggestionDropDown`), and its own drop-down has the names this program
chose last. A name without an extension gets the chosen filter's
("*.txt") or `DefaultExtension`; open tries the name as typed first.
`Options` choose the checks: the file or its folder must exist, a
prompt before creating or replacing, a write-protected file refused,
the read-only box ticked, the Help button (`OnHelp`), hidden files shown
whatever the setting (they follow the file manager's
`Files/Options/ShowHidden` otherwise), and whether the file goes to the
recent files (`Files/Recent`, shared with the file manager,
`Controls.StandardPlaces`). `OnSelectionChange`, `OnTypeChange` and
`OnFolderShown` follow the user. Each program's dialog remembers its
size, view, the names chosen and the folder last chosen from, where it
starts when not told (`FileDialogs/PROGRAM/...`,
`Controls.FileDialogSettings`). `TChooseFolderDialog` is the same dialog
listing folders only.

`Controls.FolderBrowser` (`BrowseForFolder`, and `ChooseFolder` in
`Controls.FileDialog`) is the folder browser: a prompt, a status line
(the folder chosen, or the program's `StatusText`), a tree of Desktop,
Home, Documents, Computer with its volumes and Network whose folders
are read when opened, an optional edit box (a name relative to the
folder chosen, or a path; `AllowNewPath` makes one that is missing),
Make New Folder (named in place at once), `RootFolder` to show only one
folder's tree, F5 to read it again, resizable and its size remembered.
The LCL's `TOpenDialog`, `TSaveDialog` and `TSelectDirectoryDialog` map
onto these with their options and events (the lazarus port's
`fposwsdialogs.pp`). `Controls.FindDialog` has the find dialog (what
to find, Match whole word only, Match case, Up or Down) and the replace
dialog (what to put instead, Replace and Replace All; a direction only
when asked): it stays open while the user finds one match after
another, its buttons telling the program (`OnFindNext`, `OnReplace`,
`OnReplaceAll`), which searches its own text (`Options` as
`Controls.TextSearch` takes them: whole words - no letter, digit, `_`
or non-ASCII byte touching the match - and wrapping round from the
other end, checked by `make text-test`; `TTextEdit.ReplaceNext` and
`ReplaceAll` take them too) and can say it found nothing in a message
box owned by the dialog. Find Next, Replace and Replace All are greyed
while the find box is empty. `ExecuteModeless` is the usual way (the
window searched still takes input; closing hides it and tells
`OnClosed`, and the program shows it again), `Execute` the modal one.
The program picks the parts (`CreateFindDialogWith`: match case, whole
word, direction, Wrap around, a Help button telling `OnHelp`) and can
grey any (`EnablePart`). The find and replace boxes are editable combo
boxes holding what was used before, most recent first, 16 of each
(`Controls.SearchHistory`): the session's, and kept in the user's
settings for the next run (`FindDialog/PROGRAM/Find` and
`FindDialog/PROGRAM/Replace`, lists; PROGRAM is the program's file
name). `Controls.ColorDialog` (`ChooseColor`, `ChooseColorWith`
for options and an owner) has the classic dialog's 48 basic colours
and 16 custom colours (`Controls.ColorSwatches`: swatches that take
the focus, the arrow keys moving between them, a click or Space taking
one, a double click taking it and ending the dialog as OK does) and
Define Custom Colors >>, which widens the dialog with the mixing part
(`Controls.ColorSpectrum`): the spectrum of every hue across and
saturation up with a cross hair, the luminance bar with an arrow
beside it (clicks, drags and the arrow keys move both), the colour
(Color|Solid: the screen shows every colour solid), boxes for hue,
saturation and luminance (0 to 239, 240 and 240, `Controls.ColorModels`'
whole-number arithmetic, so a colour goes there and back unchanged; a
grey keeps the hue it had) and for red, green and blue, all kept in
step, and Add to Custom Colors, which fills the custom colour chosen
last and moves on to the next. Options (`TColorDialogOptions`):
`ColorFullOpen` (the mixing part from the start; Paint's Edit Colours
asks for it), `ColorPreventFullOpen`, `ColorShowHelp` (a Help button,
`OnHelp`) and `ColorSolidOnly`. The custom colours are the program's
(`Controls.CustomColors`): a dialog starts with them and keeps what the
user put there when it is freed, whichever button ended it, in the
user's settings (`ColorDialog/PROGRAM/CustomColors`, a list of
`rrggbb`), unless the program set `CustomColors` itself and
`KeepCustomColors` to False.
`Controls.FontDialog` is laid out as the classic font dialog:
the font, its style and its size, each a box to type in over a list
(typing picks the first name that starts so; a size may be any number,
halves too; Up, Down, Page Up and Page Down in a box move its list's
choice), Effects (strikeout, underline and a colour combo of the
sixteen basic colours by name, with Automatic or Custom first when the
colour is neither), a sample in a group drawn as chosen, the script the
sample is written in (Western, Central European, Cyrillic, Greek,
Turkish, Baltic, Vietnamese: those the family's face has the letters
of) and a line saying what kind of font it is; OK and Cancel at the
top right, Apply and Help under them when asked for
(`Controls.FontDialogParts` has the sample, `TFontFamilyList` with a
picture of each family's kind drawn in the theme's colours - an accent
tile for a scalable family, a blocky letter for a bitmap one -, the
colours, scripts and size text). A scalable family lists the usual
point sizes from 6 to 72 and the size it started with; a bitmap family
(Terminus) the sizes its faces come in at this display's DPI (each the
smallest whole, or else half, point size that picks it, so no two
entries look the same, found without reading any face). The styles are
those the family has: Regular, Bold where it has a bold face, Italic
and Bold Italic (slanted when it has no italic face of its own). Options
(`TFontDialogOptions`): `FontEffects`, `FontShowApply`, `FontShowHelp`
(`TCommonDialog`'s `OnApply`, `OnHelp`), `FontFixedPitchOnly`,
`FontScalableOnly`, `FontNoFace`, `FontNoStyle`, `FontNoSize` (nothing
chosen there at first), `FontLimitSize` (`MinimumSize`, `MaximumSize`
in points: OK says "Size must be between N and M points." in a message
box, as it says "Size must be a number." for anything else),
`FontForceExists` (a typed face or style must be listed),
`FontWeightOnly` (Regular and Bold only, for a program that cannot
slant its text), `FontNoScriptChoice`, `FontNoSimulations` (no slanted
italic). `ChooseFont` and `ChooseFontOfFamily` show the theme's three
families (the proportional text family, the bitmap Terminus, DejaVu Sans
Mono) with `FontWeightOnly`; `ChooseControlFont` every installed family
with the Effects, as a whole `TControlFont`; `ChooseFontWith` (and
`CreateFontDialogWith`) a font, a colour (`ThemeColor`: Automatic) and
any options, owned by a window. Notepad
remembers the family by name (`Notepad/Font/Family`: `text`, `fixed`
or `mono`).

**Page setup and printing** (the common dialogs for them, on a
printing model in libconfiguration). `Configuration.PaperSizes` has the
paper sizes (Letter, Legal, Tabloid, Executive, Statement, Folio, A3,
A4, A5, B4, B5, envelopes #10, DL, C5 and Monarch, in points, named in
the user's units) and paper sources; `Configuration.PageSetup` a page
setup (paper, source, orientation, margins in points, header and
footer), its geometry, the user's measurement units
(`Regional/Measurement`: `metric` or `us`, millimetres or inches),
margins as text in them and back, and `ReadPageSetup`/`WritePageSetup`
under a program's group (`PROGRAM/PageSetup/Paper`, `Source`,
`Landscape`, `Margins` - top, right, bottom, left in points -,
`Header`, `Footer`); `Configuration.PageHeaders` expands a header or
footer as the classic Notepad does (`&f` the file's name, `&p` the page,
`&P` the pages, `&d`/`&D` the date short and long, `&t`/`&T` the time,
`&w` the title, `&u` the address, `&l` `&c` `&r` or `&b` the part to
the left, centre or right, `&&` an ampersand); `Configuration.PageRanges`
reads page ranges ("1-3,5,8-": `ParsePageRanges`, `PagesInRanges`) and
orders the pages printed (`PrintedPageOrder`: copies, collated or each
page's copies together, front to back or back to front);
`Configuration.Printers` the printers (`SystemPrinters`: the system's
one printer, Save as PDF, which writes the pages as a PDF file the user
names; the default one in `Printing/DefaultPrinter`) and a print job
(printer, print to file, range, copies, collate, order, page setup;
`PagesToPrint`). `Controls.PageSetupDialog` (`EditPageSetup`) is the
page setup dialog: a picture of the page (`Controls.PagePreview`: the
sheet in its shape, the margins dotted, grey lines for the text and the
header and footer), Paper (size and source, as the printer has them),
Orientation, Margins in the user's units (OK refuses one that is no
number, under the minimum or leaves less than an inch), Header and
Footer boxes (with `PageSetupHeaderFooter`; or with
`PageSetupHeaderFooterPlaces` a choice for each side's left, centre and
right, the browser's), Printer... (`Controls.PrinterChoice`: the printer
with its status, type, where and comment, `Controls.PrinterDetails`,
and Properties), Help, and room for a program's own group (`ExtraBox`:
the browser's scale and backgrounds, Paint's scaling and centering);
options grey the paper, orientation, margins or printer, or hide the
picture. `Controls.PrintDialog` (`ChoosePrintJob`) is the print
dialog: Select Printer (a list view of the printers, the chosen one's
details, Print to file, Preferences - `Controls.PrinterPreferences`:
Layout with orientation and page order, Paper with size and source -
and Find Printer..., `Controls.FindPrinterDialog`: printers by name
and location), Page Range (All, Selection, Current Page, Pages with a
range typed, checked against the program's first and last page),
Copies (a number box and Collate with its picture,
`Controls.CollatePicture`), and Print, Cancel and Apply (which keeps
the choices without printing: `Applied`, `AppliedJob`); a program adds
pages of its own (`AddPage`: the browser's Options). Enter or a double
click on a printer prints. Notepad and Paint print with them (File >
Page Setup..., File > Print..., Ctrl+P), and the browser's page setup
and print dialogs are them.

Mnemonics: an ampersand in a caption marks the next character as the
control's mnemonic ("&File", "&OK"; "&&" is an ampersand itself).
`Controls.Text` draws such captions without the marks and the mnemonic
underlined (right under the letter's feet at every size: the bitmap
faces carry no baseline, so libfont's `FaceBaseline` finds it under the
face's own H), measures them without the marks, and gives the caption as
shown (`TextWithoutMnemonic`) and its mnemonic in lower case
(`MnemonicOf`); buttons, check boxes, radio buttons, labels, group
boxes, tabs, tool buttons, menu headings and menu items draw with it
(a label of plain text, such as a message box's, turns it off with
`ShowsMnemonic`; one with `WordWrap` breaks its text into rows at
spaces rather than being cut off, and `WrappedHeight` says how tall
that is at a width, for the layout that gives it the room). A container
with `ReflowsWrappedChildren` gives such children the height they need
(`HeightForWidth`) and makes room: what is below one that grows moves
down (stretched controls give up the height), one kept to the bottom
grows upwards, and the container counts as that much taller to its
parent (`ReflowExtra`), so a scroll box scrolls further
(`ReflowMoves` in `Controls.LayoutRules`, checked by `make
controls-test`). Alt and a character (not with Ctrl or AltGr, which
type characters on some layouts), after the accelerators have had their
chance, picks the first visible, enabled control in tree order whose
`MatchesMnemonic` says yes; its `ActivateMnemonic` acts: a button
clicks, a check box or radio button is focused and toggled or checked,
a label or group box focuses the next control after it that takes the
focus (`FocusControlAfter`: a label "&Name:" made just before its edit
box), a tab control shows the page, and the menu bar opens that
heading's menu with its first item highlighted. In an open menu an
item's letter, with or without Alt, chooses it (or opens its submenu),
and Alt with a heading's letter moves to that menu. A window's menu bar
registers itself (`TControlWindow.MenuBar`, through `TWindowMenuBar`, so
the window need not know menus); F10, or Alt pressed and let go with no
key or click between (Alt+F4 does not count: the display server keeps
the F4 press, but its release still reaches the window), puts the bar in keyboard mode: the first heading is picked
and the bar takes the window's keys: Left and Right pick another
heading, Down, Up and Enter open its menu, a heading's letter opens
that one, Escape, F10, Alt again, a click or the window going inactive
leave. Escape in a menu opened from the bar closes it back to its
heading; Left and Right in a menu open the next heading's menu with its
first item highlighted. A menu's `OnOpening` runs just before it opens,
for the program to enable and check its items as things are now;
`AddItemAccelerator` makes a window accelerator that chooses an item
(after its menu's `OnOpening`, and only if the item is enabled then).

The Control Gallery (`controlgallery`, its units in
`userland/apps/demos/controlgallery`) shows every control and common
dialog of libcontrols. Its window has a menu bar (File, View, Help), a
toolbar, the categories in a tree at the left (Overview, Buttons, Text,
Lists and trees, Ranges and dates, Containers, Menus and bars,
Pictures, Dialogs), each category's pages in a tab control beside it,
an event log under the pages (every event the page's controls raise,
newest last, also printed on the standard output) and a status bar
(the page's path, the number of events). Each page (a
`TGalleryPage`, `Gallery.PageBase`) shows its controls in their states
(normal, disabled, read-only, checked, mixed, with pictures) and an
Options group that changes their key properties (Enabled for all of
them, then the page's own: sorted, several selected, word wrap, tick
marks, orientation, tab side, right to left, and so on). The pages are
listed in one place (`Gallery.Catalog`); a page is built the first time
it shows. The Overview's Checklist page lists every control and dialog
class with what it is and its page, narrowed by a word typed, and goes
to the page on a double click. View > Theme preview paints the
gallery's controls in another built-in theme (Contour, Sunrise,
Classic) while the system keeps its own. `controlgallery PAGE` starts
on a page (its id: `form`, `checklist`, `buttons`, ..., `messages`).
The few classes not on a page are parts of other controls (a combo's
dropped list, a date picker's calendar, a menu's pop-up, a list view's
rename box, the file dialogs' panes) or the abstract classes the
controls share.

It prints where its controls are on the screen ("place NAME X Y": the
tree's categories as `nav-ID`, a category's tabs as `tab-ID`, and each
page's own controls when the page shows), and the input test clicks
them there. The Form page is a small form with one of each basic
control and a swatch made in the program (a `TControl` subclass that
posts a message of the program's own when clicked). The input test
types into it, tabs, clicks a radio button, the scroll bar and the
swatch with the USB tablet, toggles the check box with Alt+R and goes
back to the edit box with the label's Alt+N, presses Enter, and checks
what it printed and the swatch's colour; it changes the scale to 150%
and back with `displayscale` and checks that the window's client area
became 1.5 times as many pixels (the gallery prints its size in
`ScaleChanged`) and the swatch is where its logical place is at each
scale. On the other pages the test chooses Help > About with the
mouse and from the keyboard four ways (Alt+H and Enter, Alt+H and the
item's letter, F10 then Right twice and Down, Alt alone then Right
twice and Down), opens a split button's menu, copies text with Ctrl+C
and pastes it with Ctrl+V and from the context menu, picks a list box
item, a combo box item and a checked list box item (Space), moves in
the tree view, sorts the list view by a header click (as numbers),
selects with a Ctrl+click and a Shift+click (a Ctrl+click needs a key
held, so the test holds it through QMP) and shows large icons (the
stock document's lines on the screen), steps a numeric up/down box with
the wheel, picks a day in the date picker's calendar, checks a hint, a
timer, an animation read back from a file, the caret's blinking, a
60-item menu that scrolls, and a button anchored to the bottom right of
a bar that follows the window's corner when it is resized.
Started as `controlgallery filedialogs`, the test opens each common
dialog from its button on the Dialogs pages, which print the choice
and where the dialog's controls are when it appears (the file dialogs'
items, toolbar buttons, places and name box for each folder shown,
and the folder browser's nodes and buttons); it opens /etc and takes
passwd in the open dialog, types a name in the save dialog, refuses to
replace an existing file there, chooses a folder in the folder
browser, picks a basic colour (green, the 19th), a size and bold,
turns the page to landscape in the page setup (Letter's margins kept)
and prints pages 2-3 twice, collated (2,3,2,3).
Its message boxes are owned by its window: the test clicks the window's
title bar while one is open and checks that nothing in the window's
client area changed (the box is still above it), that its title bar
stayed inactive, and that Enter still went to the box.

`notepad` is the plain text editor (its units in `userland/apps/notepad`): a
`TTextEdit` filling the window, titled with the file's name
("Untitled" for a new one), a menu bar (File: New, Open, Save, Save As,
Page Setup, Print, Exit; Edit: Undo, Redo, Cut, Copy, Paste, Delete, Find, Find Next,
Replace, Go To, Select All, Time/Date; Format: Word Wrap, Font; View:
Status Bar; Help: About) with accelerators for the usual keys, and a
status bar with the caret's line and column. Find and Replace open
the find or replace dialog beside the text, modeless (one per window,
kept while it is open; Ctrl+F or Ctrl+H brings it forward, starting
with the selection when it is on one line), with whole words and match
case (and the find dialog's direction); F3 finds again with what the
open dialog says, or what was used last; "Cannot find" is said in a
message box owned by the dialog. Replace replaces the match selected
(if it is one) and selects the next. New, Open, Exit and the
close button ask first whether to save changes (Yes, No, Cancel). Files
are UTF-8 with lines ending in line feeds; a file whose first line ends
with a carriage return and a line feed is read with every such pair a
line feed and written back with them, so saving keeps its style (a byte
order mark is kept the same way); a file named on the command line that
does not exist yet is made when saved. It prints what happens (the
title, the file opened and its first line, saves, the caret's place,
undo and redo, matches, word wrap's rows, the answer to saving), and
the input test drives it from the keyboard: it opens /etc/passwd from
the command line, types at its end, undoes the last word and redoes it,
saves as /tmp/note.txt through the save dialog (reading the file back
over the serial shell), finds a word in the find dialog and, with the
dialog closed, finds it again with F3, prints it (Ctrl+P, Enter, and
Enter in the save dialog: /tmp/note.pdf, read back as a PDF), wraps
a long line of a new document into rows (Home going to the start of
the caret's row), and on Exit cancels the question to save, then
answers No. Word wrap, the status bar and the font are kept in the
user's settings (`Notepad.Settings`, group `Notepad`) as soon as they
are chosen, and Notepad starts with them (it prints `settings word-wrap
on|off, status-bar on|off, font ...`, and again when the settings
change while it runs and differ from the window's); the input test turns word wrap on,
ends Notepad and checks that the next one starts with it on.
Printing (`Notepad.PrintCommands`, `Notepad.Printing`) uses the page
setup kept in `Notepad/PageSetup` (header `&f`, footer `Page &p` until
changed): the text in the editor's family and size (a bitmap family
prints with DejaVu Sans Mono, the outlines it lacks), tabs every eight
columns, long lines wrapped at the printable width, as many lines a
page as the margins leave room for, the header and footer centred in
the margins unless placed; the print dialog knows the page count, and
Selection prints only what is selected. The PDF (libpdf's writer, the
font embedded) is saved where a save dialog says, beside the document
and named after it at first.
