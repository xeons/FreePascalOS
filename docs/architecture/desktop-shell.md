# The desktop shell

<!-- summary: the desktop, taskbar, Start menu, desktop switcher, notification area and window management of the shell -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

## The desktop shell

`desktop` (units in `userland/system/desktop`) is the display server's shell:
it registers for the role through `Windowing.Shell` (`RegisterAsShell`;
the server's events about other programs' windows, the displays and the
notification icons reach `OnShellEvent` from the message loop, since
they are about no window of its own) and refuses to start while another
shell runs.

The desktop (`Desktop.DesktopWindow`): a desktop window (`WindowDesktop`)
covers each display, so it stays below everything else and is never
raised over a window, though clicking it gives it the keyboard. Its
wallpaper (`Desktop.Wallpaper`) is what the user chose
(`Configuration.DesktopBackground`, keys of the group Desktop:
`WallpaperStyle`, `Wallpaper`, `WallpaperPosition`, `WallpaperColor`,
`SlideshowFolder`, `SlideshowInterval`, `SlideshowShuffle`,
`SlideshowPicture`), drawn once per size into a surface of its own and
copied from when the window paints, and drawn again at once when the
settings change. The styles: the theme's drawn design
(`Desktop.WallpaperDesign`: a sky lightening downwards, a pale moon
with a halo and three translucent bands of rolling water or hills, all
anti-aliased); a picture (any format libimage reads, turned as its
EXIF orientation says, kept once read: `Desktop.WallpaperPictures`)
placed to fill the screen (cut to it), fit it (bands of the colour
beside), stretched, tiled or centred (`Desktop.WallpaperPlacement`),
scaled with the Mitchell filter over the solid colour; the solid colour
alone; or a slideshow of a folder's pictures (`Image.FolderPictures`)
changing every interval, in natural name order or shuffled, never the
same twice running (`Desktop.Slideshow`), the one shown kept so the
next session goes on from it. A picture that cannot be read leaves the
drawn design. `-w IMAGE` makes IMAGE the wallpaper (style picture). The
Control Panel's Desktop background page sets them all.
On the first display stand the desktop's icons (`Desktop.IconView`, a
control over the wallpaper; `Desktop.DesktopItems`,
`Desktop.DesktopFolder`): the system's icons the user chose in Desktop
icon settings (`Desktop.IconSettingsDialog`: Computer, Home, Network,
Recycle bin - its picture full or empty - and Control Panel), the files
and folders of the user's Desktop folder (`~/Desktop`, made if missing,
names starting with a dot left out; a symbolic link is a shortcut, drawn
as what it points to with the shortcut arrow over it), and the installed
programs (`Desktop.Programs`: every program in a folder under `/app` and
not hidden, see "Program folders"; their pictures are the shell's own
designs, `Desktop.ProgramPictures`, on `Controls.PictureGrid`'s 32-step
grid, unless the program or the theme has an icon). The Desktop folder
and the recycle bin are watched (`Sys.FileWatches`): a change anywhere
reads the icons again 300 ms later. How they show is the user's
(`Desktop.IconSettings`, group Desktop: `IconSize`, `AutoArrange`,
`AlignToGrid`, `ShowIcons`, `SortBy`, `SystemIcons`, `IconPlaces`),
taken at once when it changes. Where they stand is
`Desktop.IconArrangement`'s, in logical units of what the taskbar leaves
of the display: cells in columns from the top left, as large as the
icon size needs (a picture over two caption lines, 76 units wide at
least); with Auto arrange the icons fill the cells in their order,
otherwise each keeps the place it was given (kept under its key, so it
is there in the next session): on the nearest free cell with Align to
grid, exactly where it was let go without; new ones take the first free
cells, files dropped or pasted where it happened. The order
(`SortDesktopItems`): the system's icons first, then folders, then the
rest by name (natural order), size, type or date (the newest first);
Sort by places every icon in that order. An icon (`Desktop.IconPainting`)
is its picture at exactly the icon size (the icon theme's file of that
size, `Controls.IconFiles`; View's sizes are 16, 32 and 48 units, Ctrl
with the wheel steps through the files' own 16, 20, 24, 32, 40, 48, 64
and 96, the icons keeping their columns and rows) over its caption,
wrapped to two lines and cut short with "...", shown whole while
selected; in the outlined look a selected icon sits on a rounded,
translucent box of the accent with a light edge, the one under the
pointer on a fainter one, the focused one has the edge alone; the
bevelled looks tint the picture and put the caption on the selection
colour; a file cut to the clipboard is faded. A click selects (Ctrl adds
or takes away, Shift selects from the anchor), a double click or Enter
opens, a drag on the wallpaper draws a rubber band selecting what it
touches, the arrows go to the nearest icon that way (Shift adds it),
typing goes to the name that starts so (`Controls.TypeAhead`), Ctrl+A
selects everything. The pointer resting on an icon shows its tooltip:
the name, type, a shortcut's target, a file's size and when it was
changed. F2 puts the caption in an edit box (`Controls.ListEditing`'s
`TCaptionEditor`: Enter or a click elsewhere keeps the new name, Escape
the old). Dragging icons carries their files (a file list) to any
program; let go on the desktop they move there; onto a folder's icon
they go into it, onto the recycle bin into it, onto a program's icon
the program opens them. Files dropped from elsewhere (Files, say) come
into the Desktop folder where they are let go: what a drop does is
`Desktop.DropRules`': with no key held they move within a volume and are
copied onto another, Ctrl copies, Shift moves, Ctrl+Shift or Alt makes
shortcuts. The menus (`Desktop.DesktopMenus`; `Desktop.DesktopCommands`
carries them out; letters choose as everywhere): a right click on the
wallpaper offers View (Large, Medium and Small icons, Auto arrange
icons, Align icons to grid, Show desktop icons), Sort by (Name, Size,
Item type, Date modified), Refresh (F5), Paste and Paste shortcut, Undo
and Redo (saying what), New (Folder - Ctrl+Shift+N -, Shortcut, Text
document, Markdown document, Web page and each file in `~/Templates`; a
new item is put up for renaming), Desktop icon settings, Screen
resolution (the Control Panel's Display page) and Personalize (its
Appearance page, with Desktop background beside it); a right click on
an icon offers Open (the default, in bold: `Controls.Menus`'
`IsDefault`), Open with..., Run as administrator for a program (in a
terminal through `su`, which asks for root's password: `terminal -e
/bin/su -- -c PROGRAM`), Open file location for a shortcut, Send to
(Compressed (zipped) folder, Desktop (create shortcut), Documents and
each removable drive), Cut, Copy (Ctrl+X, Ctrl+C), Create shortcut,
Delete (to the recycle bin; Shift+Delete deletes for good after asking),
Rename and Properties (Alt+Enter); the recycle bin's Empty recycle bin,
the computer's Manage (the task manager) and Properties (system
information). Folders, Home, Computer, Network and the recycle bin open
in Files; a file opens with its type's program, which Files decides,
and Files shows Open with, a file's properties (with a shortcut's
target on the General page) and makes the compressed folder: `files
--open`, `--open-with`, `--properties` and `--compress`
(`FileManager.ShellVerbs`), so the types and dialogs are one program's.
What the desktop does to files (`Desktop.FileActions`: new folders and
files, renames, moves, copies, shortcuts - symbolic links -, the recycle
bin, `Util.Trash`) is undone with Ctrl+Z and done again with Ctrl+Y
through the history the file manager uses too (`Util.FileUndo` in
libcoreutils). Gadgets are left out.

The taskbar (`Desktop.Taskbar`): a topmost window that never takes the
keyboard, along an edge of the first display (the bottom unless the user
moved it), which the shell keeps out of that display's work area
(`SetWorkArea`; `Desktop.TaskbarGeometry`), so maximized windows stop
beside it and the desktop's icons stand in what it leaves. It is placed
again (and the desktops too) when the server says the displays changed.
What it is like follows the user's options (`Desktop.TaskbarOptions`,
kept in the group Taskbar by `Desktop.TaskbarSettings`, taken at once
when they change anywhere): locked or not (unlocked, its inner edge is
dragged to give it up to four rows, or columns along a side, and the
taskbar itself dragged to another edge), hiding itself (it slides off
but for a sliver and comes back when the pointer reaches the edge),
small taskbar buttons, how buttons combine, peek, the windows of every desktop or
of the one shown, the desktops' switcher, how many desktops and their
names, the pinned programs and more clocks. Its dimensions are those of
the classic large-icon taskbar and its "Use small taskbar buttons"
setting (`Desktop.TaskbarMetrics`, logical units, multiplied by the
display scale like everything else): 40 high with buttons 60 wide every
62 units, 38 high in the row, with 32-unit icons; small, 30 high,
buttons 44 wide every 46, 28 high, 16-unit icons; a vertical taskbar's
column is 62 or 46 wide; a captioned button is 72 to 160 wide; the Start
button has 54 units; the notification icons are 16 in 24 units each; the
clock shows the date under the time with large buttons, the time alone
with small ones; the show-desktop strip is 15 wide. Icons are drawn at
exactly those sizes from an icon file's entry of that size
(`Controls.IconFiles`), and a window's own pictures are asked for at
both (`Desktop.TaskIcons`), so none is a smaller picture grown. Its
parts, along it: the Start button (`Desktop.StartButton`: in the
outlined look a rounded square in the accent with the sunrise mark,
in the middle of its room; in the bevelled looks the mark and a bold
caption; pressed in while its menu is open) opens the Start menu,
described below, as do the Super key pressed alone and Ctrl+Esc.

**The Start menu** (`Desktop.StartMenu`, opened next to the taskbar
wherever it is, `Desktop.TaskbarPlace`) comes in two styles, chosen on
the Start Menu page of the taskbar's properties: the two-column menu
(`Desktop.StartMenuWindow`) and the classic cascading one
(`Desktop.ClassicStartMenu`: a submenu for each category, then Lock,
Log off, Sleep and Shut down). The two-column menu is a window of its
own, topmost and taking the keyboard (it closes when another window
takes it); its frame is translucent glass under the modern theme (the
window's pixels carry alpha, `WindowSurfaceAlpha`, blended by the
server) and the theme's band or face under Sunrise and Classic
(`Desktop.StartMenuLook`).

- *The left column* (`Desktop.StartProgramPane`, rows from
  `Desktop.StartRowBuilder`): the programs pinned to the menu, a line,
  then the most used, ranked by launch counts that decay
  (`Desktop.ProgramUsage`: each start adds 1000 and every count loses a
  tenth, so a program used often lately outranks one used much long
  ago; counted in `Desktop.Programs` when a program starts). Until a
  few have been started, the usual programs fill the list. A program
  with recent or pinned items has an arrow that opens its recent item
  list in the right column (on pointing at the arrow, or resting on the
  row); an item there is opened, or pinned to the list with its pin.
  The lists are `Configuration.ProgramMenus`' (any program that calls
  `NoteOpenedHere` has one: Notepad, the image viewer, Files, the PDF
  viewer, the Media Player), which also keeps one list of everything
  opened lately for Recent Items and the search. All Programs swaps the
  column for the programs' tree (`Desktop.ProgramTree`: a folder per
  category expanding inline, Back at the bottom); programs installed
  since the menu last listed them are highlighted, and so is All
  Programs while it holds one. Pinned programs are reordered by
  dragging, and a program dragged among them is pinned there
  (`Desktop.StartPins`). A right click offers Open, pinning to the menu
  and to the taskbar, Remove from this list and Properties
  (`Desktop.StartMenuContext`).
- *The search box* under it has the keyboard while the menu is open:
  typing searches the programs (names, descriptions, keywords,
  weighted by use), the Control Panel's pages (`Desktop.SettingPages`),
  the recent documents and the user's files (`Desktop.StartFileIndex`:
  the home folder walked when first needed, at most four folders deep
  and 4000 names, hidden ones left out, kept for 30 seconds). Results
  are grouped (`Desktop.StartSearchModel`: Programs, Control Panel,
  Documents, Pictures, Music, Videos, Files), the top hit highlighted
  for Enter; See more results opens Files' search (`files --search`).
- *The right column* (`Desktop.StartPlacesPane`, `Desktop.StartPlaces`):
  the account picture (`~/.face.ico` or the theme's person, the hovered
  place's icon meanwhile), then the user's folder, Documents, Pictures,
  Music, Videos, Downloads, Games (with a game installed), Recent Items,
  Computer, Network, Connect To (the taskbar's network flyout), Control
  Panel and Run... (`Desktop.RunDialog`, also Super+R). Each is shown as
  a link, as a menu (a cascade of its contents, `ShowPopupMenuBeside`)
  or not at all, as the Customize dialog says; a right click offers
  Open and, for Computer, the home folder, Network and Control Panel,
  Show on desktop. The system has no Devices and Printers, Default
  Programs or Help and Support, so those are left out.
- *The power button* (`Desktop.StartPowerButton`) carries out the
  action the options name (Shut down by default) and its arrow opens
  the others: Lock, Log off, Sleep, Restart and Shut down
  (`Desktop.PowerActions`). The system has no switching users nor
  hibernation, so those are left out. Log off, Restart and Shut down
  ask in a message box, then ask the session manager
  (`Windowing.Sessions`, see "Startup, services and sessions"); Lock
  and Sleep act at once (`Desktop.Locking`): the session manager shows
  the lock screen, or suspends the computer (locking it first when the
  user wants it locked on resume). Super+L and Ctrl+Alt+L lock it too.
  A desktop started by hand, with no session manager, ends itself to
  log off, calls the system's shutdown and suspend itself (root only)
  and cannot lock.
- *The keys*: the arrows move through the column the keys are in, Tab
  and Left/Right move between the programs, the places and the power
  button, Right opens a program's recent item list or a place's menu,
  Enter acts, Escape steps back (out of a list, the search, All
  Programs) and then closes the menu.
- *The options* (`Desktop.StartMenuOptions`, kept in the settings group
  `StartMenu` by `Desktop.StartMenuOptionStore`): style, power button
  action, storing recent programs and recent items (off clears them),
  each place's link/menu/hidden, context menus and dragging,
  highlighting new programs, opening lists by resting the pointer,
  sorting All Programs by name, searching files, searching programs and
  the Control Panel, large icons, and how many recent programs and
  items show. The Start Menu page (`Desktop.StartMenuPage`) and its
  Customize dialog (`Desktop.StartMenuCustomize`, with Use Default
  Settings) edit them.

The Super key alone is a hotkey of its own kind (`HotkeyAlone`): the
display server tells the shell when it is let go with no key pressed
since it went down, and lets the press and release through, so Super
with another key stays that key's.

The band of buttons (`Desktop.TaskBand`) follows the window list
(`Desktop.WindowList`: the server's events, each window's program - the
name its process runs as, `Desktop.ProgramIdentity` - its desktop,
progress, overlay and thumbnail buttons, and the order windows were
active in). Windows are grouped by program with the pinned programs
(`Desktop.TaskGroups`: pinned ones first, in their order, then programs
as their windows came; buttons dragged along the band change the order,
a pinned program's place is kept), and laid out by the combining mode
(`Desktop.TaskLayout`): always combined (one square button per program,
no captions), combined when full (a captioned button per window while
they fit at their least width, else the programs with the most windows
combined first), or never; captioned buttons share the room up to 160
units each, flow over the rows, and stack along a vertical taskbar
(captions only when it is wide enough). A button (`Desktop.TaskButtons`,
`Desktop.TaskButtonPainting`) shows the window's icon (`Desktop.TaskIcons`)
or the program's picture, its title or the program's name, pressed in on
a lighter face for the active window, the title greyed when minimized,
edges of further buttons for several windows, the progress tinting it
from the left (the selection colour, the disabled text's when paused,
the error colour when stopped, a moving band when of unknown length), an
overlay on the icon's corner and, for a window asking for attention, a
flash in the selection colour. A click activates the window, or
minimizes it when active; on a program's button with several windows it
activates the one used last (or the next when one is active); on a
pinned program's, Shift+click or a middle click it starts the program
anew. A right click (or a drag up) opens the program's menu
(`Desktop.ProgramMenu`, the rows `Desktop.ProgramMenuRows`): the items
pinned there, the ones opened most often and lately
(`Configuration.ProgramMenus`, which programs fill), each with a pin
that pins it to the top or unpins it, the program's tasks, then the
program itself, Pin or Unpin this program, and Close window or Close all
windows. A Shift+right click opens the window's menu
(`Desktop.WindowMenu`, also from a title bar's right click and
Alt+Space): Restore, Minimize, Maximize, Snap left and right, Move to
desktop (or a new one), Show on all desktops, Close; for a program's
several windows Restore all, Minimize all and Close all. The pointer
resting on a button shows its thumbnails (`Desktop.TaskbarPreviews`,
`Desktop.ThumbnailPopup`: one per window, from the server, asked again
every second; its title, icon and close button, its program's thumbnail
buttons; a list of titles when too many to show; a click activates the
window, a middle click closes it; resting on one peeks at it with the
others as outlines when Peek is on).

After the band come the virtual desktops' switcher
(`Desktop.DesktopSwitcher`: a small screen per desktop, numbered, the one
shown in the selection colour, a dot per window, and a plus that adds
one; a click shows it, the wheel the next, a right click its menu,
`Desktop.SwitcherMenu`: switch to it, rename it, `Desktop.RenameDialog`,
remove it, a new desktop, the overview), the notification area and the
show-desktop button at the very end (`Desktop.ShowDesktopButton`: a click
minimizes the windows of the desktop shown or brings them back,
`Desktop.ShowDesktop`; resting on it peeks at the desktop). A right
click where no button is opens the taskbar's own menu
(`Desktop.TaskbarMenu`): Toolbars (the switcher shown or not), Cascade
windows, Show windows stacked, Show windows side by side
(`Desktop.WindowArrangement`, the server's `ManagePlace`), Show the
desktop, Task Manager, Lock the taskbar and Properties
(`Desktop.TaskbarProperties`: every option, two more clocks, the
notification icons' choices). The virtual desktops as the shell sees
them are `Desktop.VirtualDesktops` (asking the server, following its
events, keeping the number and names); the overview
(`Desktop.TaskView`, Super+Tab or the switcher's menu) shows the windows
of the desktop shown as thumbnails over the work area and a tile per
desktop along the bottom: a click on a thumbnail activates it, its close
button closes it, a thumbnail dragged onto a tile moves the window
there, a click on a tile shows that desktop, its close button removes
it, the last tile adds one. Alt+Tab shows the window switcher
(`Desktop.WindowSwitcher`): the windows of the desktop shown as
thumbnails, the one used last first, starting on the one before the
active; Tab (Shift+Tab, the arrows) chooses while Alt is held, letting
go activates it, Escape leaves everything as it was.

In the outlined look (Contour) the shell draws as the controls do. The
taskbar is filled with `TaskbarFace` and set off by a separator along
its inner edge, whichever edge it is on. Its buttons are rounded and
flat: a pinned program's shows only under the pointer (the button
family's hot face), a running window's is an outline on the taskbar's
face, the active window's is checked (`DrawOutlinedFlatPart`: the
accent's pale tint) with a short accent bar under its icon, a window
asking for attention glows amber, further windows of a button are
rounded cards behind its right side, the progress is a rounded tint in
the accent (amber when paused, the error colour when stopped) and an
overlay sits on a small badge of the taskbar's face. The Start button
is a rounded square in the accent's gradient (`DrawOutlinedButton`,
`EmphasisPrimary`; `StartMenuBand` is off) with the sunrise mark drawn
in one colour, the text colour on the accent
(`Desktop.SmallPictures.DrawStartGlyph`). The switcher's screens are
rounded tiles with an outline, the shown one filled with the accent; the
notification area is flat, the chevron, icon or clock under the pointer
on a soft face; the show-desktop strip is set off by a separator. The
pop-ups - a program's menu, the thumbnails, the window switcher, the
hidden icons and the notifications - are windows made with
`WindowPopupShape` (rounded and shadowed by the display server) painted
from `Desktop.FlyoutPainting`: a flat face in the menu colour with a
rounded outline, rounded rows and cells in the accent, headings in the
link colour, separator lines, rounded close and thumbnail buttons. The
overview centres the windows as rounded cards over a darkened gradient
of the wallpaper and shows the desktops as rounded tiles, the shown one
outlined in the accent with the focus ring round it; a chosen desktop
icon sits on a rounded, translucent box of the accent. Everything is
drawn again when the theme or the accent changes. Sunrise and Classic
keep their bevels.

The keys the shell takes for the whole desktop are `Desktop.ShellKeys`':
Ctrl+Shift+Escape opens the task manager (or brings the one the shell
started forward if it still has a window, found by its process in the
window list, as the taskbar's menu does), Super+L and Ctrl+Alt+L lock,
Super+1 to Super+9 activate or start the Nth button's program (Shift:
start it anew), Super+T goes from button to button showing each one's
thumbnails while Super is held and activates the last, Super+B opens the
hidden notification icons, Super+D shows the desktop, Super+Home
minimizes all but the active window, Super+Left and Super+Right snap
the active window, Super+Up maximizes it, Super+Down restores or
minimizes it, Shift+Super+Up stretches it to the work area's height,
Super+Tab opens the overview, Ctrl+Super+Left and Right show the desktop
before or after, Ctrl+Super+D adds a desktop, Ctrl+Super+F4 removes the
one shown, Shift+Ctrl+Super+Left and Right take the active window along,
and Alt+Tab switches windows. A keyboard's system keys (volume, mute,
brightness, airplane mode, sleep, power, calculator, browser, files) are
`Desktop.SystemKeyActions`', with their level shown a moment by
`Desktop.LevelIndicator` (docs/architecture/laptop-platform.md, "System
keys").

The notification area (`Desktop.TaskbarTray`, `Desktop.NotificationArea`)
is a sunken panel (flat in the outlined look) with the icons, in the
order they came, and the clock
(`Desktop.Clock`: HH:MM in the local time of the system's time zone,
`Sys.LocalTime`), checked every second; a tooltip shows when the pointer
has rested on an icon for half a second. The icons the user chose to
hide (Taskbar/Icons: hide, or show only its notifications) are behind a
chevron (`Desktop.NotificationOverflow`, also Super+B) with Customize...
(`Desktop.NotificationIconsDialog`: a choice per icon). A click on a
program's icon is passed to the program. Programs' notifications show
one at a time in a pop-up by the notification area (`Desktop.Balloons`:
the program's picture, a bold title, the text wrapped, a close button;
they go after eight seconds, held while the pointer is on them; a click
is told to the program; none from a program whose icon the user hid
entirely). A click on the clock opens a calendar (`Desktop.CalendarFlyout`:
the time with seconds and the date, a month calendar, the extra clocks
of Taskbar/ExtraClocks, each a zone of the system's time zones with a
label, and the Control Panel's date and time page). The shell shows two
icons of its own through the same interface as any program. The first
is the volume (`Desktop.VolumeIndicator`), the default output's, looked
at every second with the clock, a loudspeaker crossed out when muted,
its tooltip "Volume: 80%". A click on a volume icon opens the volume
control (`Desktop.VolumePopup`): a pop-up next to it, like a menu, with
the volume on a slider and Mute, which act on the output at once, and
Mixer..., which opens the volume control's window (`volumecontrol`);
when it closes, a change is kept by the system settings service. The
second is the wired network (`Desktop.NetworkIndicator`): how the most
connected wired interface is doing (`Configuration.NetworkStatus`) - an
Ethernet socket, blue when connected, its tooltip "eth0: 10.0.2.15 —
connected"; with dots of waiting while connecting; with a warning sign
when linked without an address; grey with a red cross without a cable
(or when nothing is configured); grey without any network adapter
(`NotificationPictureNetwork*`, the icon theme's `status-network-*`).
Wi-Fi adapters' interfaces are left to the Wi-Fi icon (its fan's bars
are the signal), and a machine with only Wi-Fi shows no wired icon. The
network service's state folder is watched, and the kernel's link looked
at every second with the clock. A click on it opens the list of
interfaces (`Desktop.NetworkPopup`): each with its picture (the socket,
or the Wi-Fi fan with its signal for a Wi-Fi adapter's), name and state, address and adapter, a third line
with its global IPv6 addresses when it has any (the row grows by a line,
in logical units like the rest), and Network settings..., which opens
the Control Panel's Network page.

The Wi-Fi and Bluetooth icons are docs/architecture/wireless.md's and
docs/architecture/bluetooth.md's. The battery icon
(`Desktop.BatteryIndicator`) shows while the computer has a battery in
its slot (none without one): the batteries taken together
(`Sys.BatteryFigures`: added up when they give their figures in one
unit, else their levels averaged; charging if any charges) as a case
filled to the tenth (`NotificationPictureBattery0..10`), with a bolt
across it while plugged in (`NotificationPictureBatteryCharging0..10`),
red with a warning mark when low on battery (10 % or less, or the
battery says critical: `NotificationPictureBatteryLow`), grey when its
level is not known; always drawn by `Desktop.SmallPictures` (the icon
theme's battery icons have five steps). Its tooltip is the level and
state, "Battery: 72%, charging, 1 h 05 min until full", "Battery: 45%,
2 h 30 min left" (the time from the rate and the capacities, to the
charge limit when one is set; none when the rate is not known or zero,
or longer than 99 hours), "plugged in, not charging", "fully charged".
The kernel reads the batteries every 10 seconds and sends no
notification: the icon looks every second with the clock. A click opens
its pop-up (`Desktop.BatteryPopup`): the level in large type beside the
picture and the state; the power mode (`Desktop.SegmentedChoice`:
Performance, Balanced, Power saver side by side, the one in use in the
accent - pressed in and bold where the theme bevels -, a click changing
it at once through the system settings service as the Control Panel's
Power page does, anyone may); each battery in its slot
(`Desktop.BatteryDetails`: its model and chemistry, the charge, the
design capacity in Wh or mAh, health - full charge of design, Good from
80 %, Fair from 60 %, else Poor -, charge cycles, voltage and rate,
"not known" for what it does not tell); the charge limit on a slider
where the platform has one (anyone's, as on the Laptop page: set and
kept by the service when the pop-up closes); and Power settings...,
which opens the Control Panel's Power page. Its figures move every two
seconds while it is open. `make battery-tray-test`
(`scripts/test-battery-tray.py`, KVM) boots with tools/AcpiPowerTest's
batteries as an SSDT and checks the icon, the pop-up's figures, the
power mode it sets (with `powerstat --profile`), Power settings..., and
takes screen dumps of it in each theme; `make system-panels-test`
checks `Sys.BatteryFigures`' arithmetic and words on the host.

`desktop` prints what happens (`asking log off`, `logging off`, `menu Lock`, `menu Suspend`, `hotkey lock`, `hotkey start menu`, `hotkey run`, `recent items COMMAND`, `start pins LIST`, `run LINE`, `start-customize`,
`locking`, `suspending`, `task N STATE TITLE`, `task-overlay N NAME`,
`task-thumbnail-button N PLACE NUMBER TOOLTIP` and `task-gone N`
for the list, `started COMMAND`, `menu TEXT`, `context ITEM`, `clock
HH:MM`, `notification N TEXT`, `tooltip TEXT`, `hotkey task manager`,
`hotkey button N`, `context task manager`, `volume-popup`, `volume N`,
`mute on|off`, `volume-kept N`, `network-popup`, `network-popup-row NAME
SUMMARY`, `battery-icon PICTURE TOOLTIP`, `battery-popup`,
`battery-popup-state TEXT`, `battery-popup-battery N FIGURES`,
`battery-power-mode NAME`, `battery-charge-limit N`, `pinned PROGRAM`, `unpinned PROGRAM`, `pinned-start PROGRAM`,
`task-new PROGRAM`, `task-order PROGRAMS`, `program-menu PROGRAM`,
`program-menu-chose TEXT`, `window-menu N`, `thumbnails N`, `peek N`,
`peek-end`, `thumbnail-chose TITLE`, `show-desktop`, `desktops CURRENT
COUNT`, `desktop-add`, `desktop-remove N`, `switcher N`,
`switcher-chose TITLE`, `task-view N`, `task-view-closed`, `view-moved
TITLE N`, `balloon TITLE`, `balloon-clicked TITLE`, `balloon-gone
TITLE`, `notification-overflow N`, `calendar-flyout`, `taskbar EDGE
ROWS`, `taskbar-hidden`, `taskbar-shown`, `work-area X Y WIDTH HEIGHT`;
for the desktop's icons `desktop-menu desktop|item`, `context ITEM`,
`icon-size N`, `selected N`, `sorted KEY`, `moved-icons N`,
`drag-start N`, `rename-start NAME`, `rename-cancelled`, `renamed OLD
NEW`, `new-folder NAME`, `new-file NAME`, `new-shortcut NAME TARGET`,
`moved N`, `copied N`, `linked N`, `trashed N`, `deleted N`,
`emptied-trash N`, `clipboard copy|cut N`, `undo WHAT`, `redo WHAT`,
`wallpaper DESCRIPTION`) and where things are (`place NAME X Y`: the
Start button and menu items, the icons - `icon-COMMAND` for a program,
`icon-file:NAME` and `icon-system:NAME`, spaces as underscores -, the
desktop's menus' items - `desktop-menu-ITEM` -, the task buttons
- `task-TITLE`, `group-PROGRAM`, `pinned-PROGRAM` - and their menus'
items - `menu-TEXT`, `menu-pin-TEXT`, `context-ITEM` - thumbnails, the
desktops' switcher and overview, the clock, the notification icons, the
chevron and the show-desktop button). Its plain logic builds on the
host too (`make shell-test`, tools/ShellTest: grouping and laying out
buttons, the taskbar's place and options and what the settings keep,
arranging windows, programs' menus, the dimensions with large and small
buttons, the wallpaper's placement and slideshow, the desktop's icons'
order, grid, places and sizes and what a drop does, and the display
server's desktop rules, snapping and shaking). The
input test starts the server and the shell and checks the wallpaper on
both displays, the taskbar, the Start button, the clock and the volume
icon in screen dumps, that a second shell is refused; that a `wintest`
window gets a button (and its `-n` icon), that a click on the wallpaper
takes the keyboard from it and its button gives it back, that its
button then minimizes it (hidden, the program told) and restores it;
that maximized it is 1280x738 (the work area less its title bar) with
the taskbar still showing, and that its button's window menu (a
Shift+right click) restores it; that
a new window low on the screen is moved up into the work area; that a
double click on an icon starts controlgallery, whose button's program menu
closes it; that the Start menu starts it again (All Programs, Development) and that Shut down asks
first (Escape says no); that wintest's icon (the third, after the
shell's volume and network icons) shows its tooltip and goes when
wintest ends; that a wintest window's overlay and thumbnail buttons
reach the desktop, its thumbnail shows when the pointer rests on its
button and its program hears a thumbnail button; that the calculator
pinned from its program menu keeps a button that starts it again and is
unpinned; that Taskbar/Combine "always" puts both wintest windows on one
button; that the show-desktop button minimizes the windows and brings
them back; that Super+Left snaps a window and Super+Down restores it;
that Ctrl+Super+Right and Left switch virtual desktops (the window not
drawn on the other) and Shift+Ctrl+Super+Right takes it along; and that
Alt+Tab switches and Super+Tab opens the overview; that the desktop's
menu (a right click on the wallpaper, then its letters) makes the icons
small with View > Small icons, kept in the settings, and makes a folder
in `~/Desktop` with New > Folder; that F2 renames it in place, Delete
moves it to the recycle bin and Ctrl+Z brings it back; and that small
taskbar buttons make the work area 770 high, large ones 760.

## The crash dialog

When a program on the desktop stops working, the desktop says so
(`Desktop.CrashDialogs`): "Notepad has stopped working", with the
program's icon (its entry among the installed programs, else the
generic one) and the reason in one plain sentence. The buttons: Close;
Restart (the program again with the arguments and working folder it
had, in a new process group); Copy details (the whole report as text
on the clipboard); Save report... (a save dialog in Documents, or the
home folder, offering `NAME-DATE-TIME.txt`). Details opens a part
under them with tabs: Exception (the reason and the record's values),
Back trace (frames with module and offset, routine, and the source
file and line where the module has DWARF line information), Registers,
Modules and Log (the program's last 20 records from the log service,
asked for by process id when the part opens).

The desktop reads `/dev/crashes` itself (watched in its message loop,
`Windowing.HandleWatches`; the records are described in
diagnostics.md, "Crash records") and decides who hears of each:

| The process | What the user sees |
| --- | --- |
| had a window (`TWindowList.ProcessHadWindow`: open now or closed in the last two minutes, since the window may go before the record comes), or the desktop started it | the dialog |
| a child of the service manager (a system service) | a notification, "A system service stopped", with the service's name and the reason |
| a driver host (`driverhost`, or a child of `driverservice`) | nothing: the log and `/var/crash` keep it |
| another user's, a command line program, the desktop itself | nothing |
| ended by the user from the not-responding question | nothing (the user chose it; the record is still kept) |

It never takes the screen from a game: while a full-screen window has
the keyboard (`ShellWindowFullScreen`, a new flag of
`EventShellWindowChanged`), a crash is a notification instead, and
clicking it opens the dialog. The dialog itself is modeless and
shown without being given the keyboard when it is already open.

Crashes in a row go into the one dialog, a list at the top choosing
which is shown (the latest first). A program that stopped three times
in five minutes, or again within a minute of the dialog restarting it,
"keeps stopping": the heading says so with how many times, and
Close becomes the default button with "Restart anyway" beside it.

Settings: the Control Panel's Problem Reports page turns the dialogs
off (`Desktop/CrashDialogs`, on at first): crashes are then only
recorded. The same page lists the reports kept in `/var/crash`.

For the tests the desktop says what it shows: `crash-dialog NAME pid
PID: HEADING`, `crash-reason TEXT`, `crash-backtrace N frames: ROUTINES`,
`crash-saved PATH`, `crash-restart NAME pid PID: COMMAND LINE`,
`crash-notification ...`, and the places of its buttons
(`place crash-close X Y`...), in the session log.
