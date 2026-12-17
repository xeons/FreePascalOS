# Desktop applications

<!-- summary: Paint, file manager, terminal, desktop shell, task manager, log viewer, small apps, media player, control panel -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

## Paint

`paint` (userland/apps/paint, `userland/apps/paint/paint.pas`, installed as `/app/paint`) draws and edits
pictures: a TImage (libimage) in a view that zooms from 12.5% to 800%
(one image pixel to one pixel of the display at 100%, whatever its
scale) and scrolls, transparency over a checkerboard and a grid between
pixels from 400% (`Paint.ZoomMapping`, `Paint.ViewRendering`,
`Paint.CanvasView`). The window is laid out with the layout features
alone: the menu bar and status bar docked, the colour box along the
bottom (a flow layout panel: the primary colour over the secondary,
a click swapping them; the palette in a table of swatches, left click
for the primary, right for the secondary, double click to change one
through the colour dialog; Edit colours), and a split container with
the tool box (the tools' buttons in a flow layout panel, their pictures
drawn with libdrawing at any scale, `Paint.ToolIcons`; the current
tool's options in a table: size, shape fill, tolerance, font) beside the
view. The dialogs (new picture and properties, resize and skew, JPEG
quality, text) are tables of captions and fields.

The tools (`Paint.Tools` and a unit for each kind, made by
`Paint.ToolFactory`) work in image coordinates, the left button with
the primary colour and the right with the secondary: select (a
rectangle, Shift square) and free-form select, eraser (the secondary
colour in squares), fill (`Image.FloodFill` within the tolerance),
colour picker (back to the previous tool), pencil (exact pixels), brush
(round, anti-aliased), airbrush, text (TrueType through libfont, the
font from the font dialog, floated as a selection to drag into place),
line (Shift at 45 degrees), curve (three drags: the line, then two
bends, quadratic then cubic), rectangle (crisp edges), polygon (a click
a corner; Enter, a click on the first corner or a double click closes
it), ellipse and rounded rectangle (outline, fill or both,
`Paint.ShapeDrawing`). An edit is made straight on the picture from a
copy of it taken first, a shape being dragged putting back what it
drew last each time; when it ends one undo step records the rectangle
the edit touched, before and after (`Paint.Document`,
`Paint.UndoHistory`: up to 1000 steps within 256 MiB, the oldest
forgotten; a step of another size keeps the whole picture). The
selection (`Paint.Selection`, `Paint.SelectionEditing`) lifts its pixels
to float when dragged (Ctrl copies, the arrow keys nudge), and putting
them down is one undo step; Cut, Copy and Paste go through the system
clipboard as PNG and raw BGRA pixels (`Controls.ImageClipboard`, in
libcontrols for any program), Paste floating the picture at the top
left of what is shown; Delete and Crop to Selection. The Image menu
(`Paint.ImageCommands`) turns, flips, inverts, resizes and skews the
picture, changes its canvas size (Properties) and clears it, each one
step. Files open in any format libimage reads (from the command line,
the file dialog, or dropped on the window from the file manager) and
save as their extension says (`Paint.FileFormats`,
`Paint.PictureFiles`: PNG, also for a name without one; BMP; JPEG with
a quality, put on white; GIF; TIFF; WebP); New, Open, a drop and closing
ask to save changes first, as Notepad does. File > Page Setup and
File > Print (Ctrl+P; `Paint.PrintCommands`, `Paint.Printing`) print
the picture as the classic Paint does: the system's page setup dialog
with Paint's Scaling (Adjust to a percentage of its size at 96 pixels
an inch, or Fit to one page) and Centering (across, down) under it,
kept in `Paint/PageSetup` and `Paint/Print/Scale`, `CenterAcross`,
`CenterDown`; a picture larger than the page at its scale goes over
as many pages as it needs, across then down, each the print dialog's
page; the PDF is saved where a save dialog says. The pixel grid, the status
bar, the JPEG quality, the last new size and the text's font are kept
in the user's settings (group `Paint`). It is in the Start menu (and on
the desktop, where a picture dropped on its icon opens in it).

`make paint-test` (part of `make test`) runs `tools/PaintTest` on the
host over Paint's plain units and libimage's and libdrawing's: the zoom
mapping, Shift's constraints and stroke extents, file formats by name,
the undo history (versions, saved or changed, the memory budget), flood
fill with tolerances, shapes and strokes pixel by pixel, the selection
(free-form masks, lifting, moving, copying, pasting, cropping, undo),
the transforms and the rendered view. The input test starts Paint,
picks the rectangle tool by its button, drags a rectangle, saves it as
a PNG through the save dialog and reads its pixels back with
`imageinfo -p X,Y`, then has `kill` end it.

## The file manager

`files [PLACE]` (`userland/apps/files/files.pas` with its `FileManager.*`
units, installed as `/app/files`) is a tabbed browser laid out like the
file managers people know from other systems, drawn with this system's
own controls, icons and themes (Sunrise and Classic). PLACE is a folder
(relative to the current one), a page ("Home", the default; "Gallery",
"Computer", "Network", "Recycle bin") or a folder inside an archive.

- **The window** (`FileManager.BrowserWindow`), from the top: the tabs
  (`Controls.TabStrip`: new, close, reorder by dragging, drag one out
  to open it in a window of its own, duplicate and the rest on its
  context menu; Ctrl+T, Ctrl+W, Ctrl+Tab, Ctrl+Shift+Tab); Back,
  Forward, Up and Refresh; the address bar (`Controls.BreadcrumbBar`:
  a segment's click goes there, its chevron lists the folders inside
  it, a click on the empty part, Ctrl+L, Alt+D or F4 edits the address
  as text with completion of folder names and page names); the search
  box (Ctrl+E, Ctrl+F); the command bar (`FileManager.MainWindow`); the
  navigation pane, the page, the details or preview pane, with
  splitters; the status bar (items; how many selected and their size).
  Every tab (`FileManager.Tabs`) has its own place and Back/Forward
  history; the controls show the active one. The title is the place's.
- **Places** (`FileManager.Locations`): a folder, Home, Gallery,
  Computer, Network, the recycle bin, a folder inside a ZIP or tar
  archive (`/home/a/src.zip/docs`), or search results. Each has an
  address, a title, an icon and its breadcrumb segments. The standard
  folders (Desktop, Documents, Downloads, Pictures, Music, Videos) are
  made in the home folder if missing; they, the volumes' captions and
  icons and the recent files are in libcontrols
  (`Controls.StandardPlaces`), shared with the file dialogs, as are the
  file times' texts (`Controls.FileTimes`).
- **Pages** (`FileManager.Sources`): Home shows the pinned folders
  (the standard folders until the user changes the list), the
  favourite files and the recent files (opened from the file manager)
  in sections; Gallery every picture under Pictures grouped by month,
  newest first, as thumbnails; Computer the standard folders and every
  volume (label, file system, a bar of the space used, "N free of M";
  a volume mounted on a folder opens there); Network is a placeholder;
  the recycle bin lists every trash folder's items with where they were
  and when they were deleted; an archive's folder its entries
  (libarchive, the archive kept open while shown).
- **The navigation pane** (`FileManager.NavigationPane`, a tree):
  Home, Gallery, the pinned folders, Computer (the standard folders and
  the volumes), Network, Recycle bin (its icon empty or full). Folders
  open with a box, their subfolders read when first opened (the tree's
  `MayHaveChildren`). Volumes are watched (`Sys.Volumes`): a disk
  plugged in appears at once, one unplugged goes and a tab on it moves
  to the nearest folder still there. Files dropped on a folder go into
  it; folders dropped on Home are pinned.
- **The page** (`FileManager.FolderView` on `Controls.ItemView`): eight
  views (extra large, large, medium and small icons, list, details,
  tiles, content; Ctrl+Shift+1 to 8, Ctrl with the wheel), compact
  spacing, item check boxes, file name extensions and hidden items on
  or off. Details show name, date modified, type and size, and any of
  date created (the file's birth time), date accessed, owner, group,
  permissions, dimensions, length, folder, original location, date
  deleted, free space and file system, chosen on the header's context
  menu (`FileManager.ItemColumns`). Sorting by any column either way,
  folders first, names in natural order ("2" before "10",
  `Controls.NaturalOrder`). Group by name, date, type or size
  (`FileManager.Grouping`), groups collapsible. A filter by kind or date
  (the search syntax underneath). Pictures and SVG drawings get
  thumbnails (`Controls.ThumbnailLoader`, on a thread, kept on disk in
  `~/.cache/thumbnails/fpos`), which tell their dimensions too. The
  view, order, grouping and columns are remembered per folder
  (`Files/Views/KEY`). The folder (or the recycle bin) is watched
  (`Sys.FileWatches`): changes read it again after 300 ms, keeping the
  selection and the scrolling, never under a rename in place; a folder
  that goes away is left for the nearest one above.
- **The side pane** (`FileManager.SidePane` on `Controls.PreviewHost`),
  Alt+Shift+P for details, Alt+P for the preview: details show the
  thumbnail or icon and the properties (type, size, dimensions, a WAV
  file's format and length from `FileManager.AudioInfo`, the dates,
  location, owner, permissions); several items their count and size;
  nothing selected, the page. The preview shows web pages in a web view
  (libwebview, scripts off), pictures, text and code (read-only text
  view), sounds and folders as summaries.
- **Search** (`FileManager.SearchQuery`, `FileManager.Searcher`): the
  folder shown and everything below it, on a thread, results streaming
  in (Escape cancels); words in the name (wildcards), quoted phrases,
  `kind:image`, `ext:pas`, `size:>1MB`, `size:small`, `modified:today`
  (also yesterday, thisweek, lastweek, thismonth, lastmonth, thisyear,
  lastyear, dates and ranges), `content:word`. The search history is
  offered under the box. In a compressed folder the search goes through
  the archive's entries below the folder shown, at any depth, with the
  same syntax (`FileManager.ArchiveSearch` over `Archive.Folders`'
  `ListArchiveTree`, folders only deeper names make included; the
  thread opens its own reader, and content terms take members out into
  memory); the results are archive entries, opened as in the archive
  (taken out to the cache, or browsed for a folder). A cached archive
  is checked against its file (node, size, time) each time it is used,
  so one deleted or changed is not shown from memory.
- **Commands** (`FileManager.MenuWindow` carries out every command by
  its number, `FileManager.Commands`): the command bar has New (folder,
  text document, Markdown document, web page, empty ZIP folder, and the
  files in `~/Templates`: `FileManager.Templates`), Cut, Copy, Paste,
  Rename, Share (copies the path; Send to is the hook), Delete, Sort
  (and Group by), View, Filter, what the place calls for (Extract all;
  Restore, Restore all, Empty recycle bin) and "..." (undo and redo,
  select all, none, invert, compress, extract, pin, copy as path,
  options, properties), with the details and preview panes at the
  right. Buttons follow the selection and the place. The context menu
  of items has Cut, Copy, Rename, Share and Delete first, then Open,
  Open with, Open in new tab or window, Pin to Home, Add to favourites,
  Compress to ZIP or Extract all, Copy as path, Properties and "Show
  more options" (the classic menu: Send to, Delete permanently, Paste
  into a folder...; Shift with the right click opens it at once); the
  background's has View, Sort by, Group by, Refresh, Paste, Undo, New
  and Properties.
- **Opening** (`FileManager.ItemCommands`, `FileManager.Handlers`): a
  folder, page or volume is shown (in a new window if the options say
  so); an archive is browsed; a program runs; any other file opens with
  its type's default program: the one chosen for the extension
  (`Files/Defaults/EXTENSION`), else the best match among the program
  folders' `program.info` (`Extensions` and `MimeTypes` keys, read by
  `Configuration.ProgramInfo`; `FileManager.TypeAssociations` ranks
  them: the extension, then the media type, then its family); text
  without an extension opens in Notepad. Open with lists the programs
  for the type (`FileManager.OpenWithDialog`, "Always use this
  program" makes it the default; "Choose a default" from the menu). A
  file opened goes to the recent files; one inside an archive is
  extracted to `~/.cache/files-open` first.
- **For other programs** (`FileManager.ShellVerbs`): `files --open
  PATH` opens a path as a double click would, `--open-with PATH` asks
  which program, `--properties PATH` shows the properties dialog and
  `--compress PATH...` makes a ZIP file beside the first path with the
  progress dialog; `--trash PATH...` and `--delete PATH...` move to the
  recycle bin or delete for good, `--copy-to FOLDER PATH...` and
  `--move-to FOLDER PATH...` copy or move (with the conflict dialog),
  each without a window of its own and ending when done. The desktop
  opens files, shows their properties and sends them to a compressed
  folder this way; the file dialogs delete, paste and drop files this
  way (`Controls.ShellCommands`).
- **File operations** run one after another on a thread
  (`FileManager.OperationRunner`, `FileManager.OperationWorker`): copy,
  move (a rename within a volume), delete for good, move to the recycle
  bin, restore, compress to ZIP (`Archive.ZipWriter`), extract
  (`Archive.Extraction`, all of an archive or some entries). The
  progress dialog (`FileManager.ProgressWindow` on
  `Controls.ProgressDialog`) appears after `ProgressDelay` ms with the
  heading, percentage, bar, Pause (the worker waits at its next piece),
  Cancel and "More details" (speed, time left, the item, what is left,
  a graph of the speed). A name taken asks Replace, Skip, Keep both
  (numbered) or Stop, comparing the two (`FileManager.ConflictPolicy`),
  "for all current items"; errors ask Skip or Stop. Undo and redo
  (Ctrl+Z, Ctrl+Y, `Util.FileUndo` in libcoreutils, shared with the
  desktop) cover renames, new items,
  copies, moves, moves to the recycle bin, compressing and extracting.
  Drag and drop within a window, between tabs (onto the navigation
  pane) and between windows and programs (the toolkit's system drag)
  moves within a volume and copies onto another, Ctrl copying and Shift
  moving (`FileManager.DropRules`). Rename in place (F2); with several
  selected, all get the name typed, numbered ("Holiday (1).jpg",
  `FileManager.BatchNames`). New folder: Ctrl+Shift+N.
- **The recycle bin** (`Util.Trash`, `Util.TrashInfo` in libcoreutils):
  items go to `~/.local/share/Trash` (files/ and info/NAME.trashinfo
  with the original path and the deletion time, the layout other
  desktops use), or on another volume to `.Trash-UID` at the top of
  that volume, so it is always a rename. Delete asks, then moves to the
  recycle bin; Shift+Delete deletes for good after asking; in the
  recycle bin Delete is for good, Restore puts items back (numbered if
  the name was taken meanwhile).
- **Properties** (`FileManager.PropertiesDialog`): General (type,
  location, size and size on disk, what a folder contains, counted on
  a thread, the dates, read-only and hidden: hidden renames to a leading
  dot), Security (owner and group, changed with chown by root; the
  permission check boxes, chmod at once), Details (every property:
  dimensions, a sound's length, link target, node, links). A volume's
  properties are `FileManager.VolumeProperties`.
- **Options** (`FileManager.OptionsDialog`): open folders in the same
  or a new window, single or double click, show recent files and
  favourites on Home, clear the recent files, the search history and
  the thumbnails; hidden items, extensions, check boxes, compact view,
  the preview or details pane at start, reset every folder's view.
  Kept in `Files/Options` (`FileManager.Settings`); the lists (pinned,
  favourites, recent, search history) are `FileManager.UserLists`.
- **Keys**: Ctrl+C, X, V, A, Z, Y, Shift+Ctrl+C (copy as path), F2,
  Delete, Shift+Delete, Enter, Ctrl+Enter (a new window), Backspace (up)
  while the items have the focus; F5, Ctrl+R, Alt+Enter, Alt+Left,
  Right and Up, Ctrl+L, Alt+D, F4, Ctrl+E, Ctrl+F, Ctrl+T, Ctrl+W,
  Ctrl+Tab, Ctrl+N, Ctrl+Shift+N, Alt+P, Alt+Shift+P, Ctrl+H, Ctrl+Shift+1
  to 8 anywhere; typing a name's first letters goes to it; the arrows
  move by the layout in every view (`Controls.ItemViewLayout`).

The toolkit pieces it is built from are libcontrols' (item views,
thumbnails, the preview host, the tab strip, breadcrumb bar, command
bar and progress dialog, a folder chooser `ChooseFolder`, tree nodes
filled when opened and `InsertRoot`, a window's `LastAcceleratorCode`)
and libarchive (ZIP with ZIP64, tar, tar.gz). The kernel's image loader
takes as many directly needed libraries as a process may have modules:
the file manager links 20.

It prints what happens (`folder ADDRESS COUNT`, `view MODE`, `sort
COLUMN ascending|descending`, `group BY`, `tab new|switch|close N`,
`search SCOPE TEXT`, `search-result N`, `search-done N`, `preview
image|text|web|summary PATH`, `pane preview|details|none`, `new-folder
NAME`, `renamed OLD NEW`, `clipboard copy|cut N`, `operation VERB N`,
`progress-shown VERB`, `question conflict NAME`, `copied N`, `moved
N`, `trashed N`, `restored N`, `compressed N`, `extracted N`, `undo
WHAT`, `redo WHAT`, `properties ...`, `mode PATH OCTAL`,
`volume-added NAME`, `folder-gone PATH`, `error ...`; the full list is
in `files.pas`) and where the things to click are (`place NAME X Y`).
The input test prepares a folder over the serial shell and switches
views (Ctrl+Shift+5, 2, 6), sorts by a header, opens a subfolder with a
double click and goes Back, makes a new folder and renames it with F2,
copies a file with Ctrl+C and Ctrl+V, drags a file onto a folder,
deletes one to the recycle bin and undoes and redoes that, sees a file
the serial shell makes appear, changes a permission on the Security
page, copies a folder tree onto the virtio disk with the progress
dialog, answers Skip and then Replace to a name already there, opens a
text file in Notepad, opens and closes a tab, compresses the tree to ZIP
from its context menu, browses the ZIP, extracts it with Extract all
(the same files back), searches the folder, shows a picture in the
preview pane, drags a second window to the other display and drags a
file between the two; and in the USB hot-plug part sees the plugged
disk in the navigation pane, opens it and sees it go. `make files-test`
(part of `make test`) builds the plain logic on the host
(`tools/FilesTest`): paths, numbered names, the history, the order and
types of items, permission texts, drops, file lists, typing to find a
name, natural order, file kinds, calendar days, the search syntax,
batch names, undo and redo, conflicts, type associations over
program.info texts, the trash's info files, grouping and WAV headers;
`make archive-test` checks the ZIP and tar code against Python's
zipfile and tarfile.

## The terminal window

`terminal` (`userland/apps/terminal/terminal.pas` with its units, installed as `/app/terminal`)
is a window running the shell on a pseudo-terminal of its own;
`terminal` with no arguments opens one (`-x`, `-y` place it, `-e`
runs another program, with the operands after it as that program's
arguments: the desktop's Run as administrator is `terminal -e /bin/su
-- -c PROGRAM`). Its parts:

- `Terminal.Session`: creates the pseudo-terminal, starts `/bin/sh` on
  it (`StartOnTerminal`: the shell's own group, its controlling
  terminal) and closes its own terminal handle. The message loop
  watches the master's output handle and the shell's process handle;
  what is typed waits in a buffer and goes to the input handle whenever
  it is ready, so a busy shell never holds the window up. When the
  shell ends, the output left is read and the window closes; closing
  the window closes the master side, which hangs the terminal up and
  ends the shell (status 129).
- `Terminal.Emulator`: a VT100/ANSI parser over UTF-8
  (`Terminal.Utf8Stream`, one U+FFFD for a broken sequence, also one
  split between two reads): bell, backspace, tab, carriage return, line
  feed as a new line; ESC 7/8, D, E, M, c; CSI cursor movement and
  positioning (A-H, a, d, e, f, `), erase in line and screen (K, J,
  J 3 for the scrollback), insert and delete lines and characters (L, M,
  @, P, X), scrolling (S, T) and scrolling regions (r), save and restore
  (s, u), SGR (`Terminal.Rendition`: bold, underline, reverse, the 8 and
  16 colours, 256-colour and RGB ones taken to the nearest of the
  sixteen), cursor position and status reports and the device
  attributes (answered through the session), `?25` (cursor shown),
  `?7` (wrap), `?47`/`?1047`/`?1049` (the alternate screen), and OSC 0
  and 2 for the window's title. Unknown sequences are read and dropped.
- `Terminal.Screen`: the cells (`Terminal.Cells`: a code point, palette
  colours or the defaults, bold, underline, reverse), the cursor with
  the VT100's pending wrap at the right edge, the scrolling region, and
  a scrollback of 2000 lines; resizing keeps the cursor's line on the
  screen (lines above it go to the scrollback, and come back when it
  grows).
- `Terminal.View`: a control drawing the cells in the theme's
  monospaced family (`FixedFontFace`: Terminus in Sunrise and Classic,
  DejaVu Sans Mono in Contour) at 11 points at the window's DPI (10x18
  pixels at 100 DPI in Terminus), a block cursor (an outline without the focus), with a
  scroll bar; its size gives the rows and columns, which go to the
  pseudo-terminal (`ControlSetConsoleSize`). Keys become what a
  terminal sends (`Terminal.Keys`: characters as UTF-8, Ctrl+letters as
  control characters, Enter as CR, Backspace as DEL, the cursor and
  editing keys and F1-F12 as the console keyboard's escape sequences,
  Alt as an ESC first). The mouse selects (`Terminal.Selection`, kept on
  its text while output scrolls); Ctrl+Shift+C copies, Ctrl+Shift+V or
  Shift+Insert pastes (line ends sent as CR), and a right click offers
  Copy, Paste and Select All, Font... (the font dialog with only
  monospaced families, their sizes and the text colour) and Text Color...
  and Background Color... (the colour dialog) (`Terminal.ContextMenu`;
  the choices go to `Terminal/FontFamily`, `FontSize`, `TextColor`,
  `BackgroundColor`, which every open terminal takes at once); the
  wheel and Shift+Page Up/Down scroll back, and typing goes back to the
  bottom. A bell flashes the view.
- `Terminal.Window`: the window holding them, 80 by 25 cells to start
  with; it prints its terminal, size and place, each new size, and how
  the shell ended.

The input test starts it under the display server, types
`echo terminal-ok > /tmp/term.txt` and Enter on the PS/2 keyboard (keys
go to the active window) and reads the file from the serial shell,
checks the window shows text in the terminal's colours, selects a word
of output with the tablet and copies and pastes it into a command,
resizes the window by its corner and checks that `stty size` in it
gives the rows and columns that fit, types `exit` (the window closes),
and closes a second terminal with Alt+F4 (its shell hung up, status
129). The size a terminal window has when it closes is kept in the
user's settings (`Terminal.Settings`: `Terminal/Rows`,
`Terminal/Columns`), and the next one starts at it (the second terminal
of the input test starts at the size the first was dragged to); the
text's size is `Terminal/FontSize` (tenths of a point, 110 by default),
its colours `Terminal/TextColor` and `Terminal/BackgroundColor`
(`#RRGGBB`); those three are taken at once when they change while it
runs (see "Settings").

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
and Alt+Tab switches windows.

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

`desktop` prints what happens (`asking log off`, `logging off`, `menu Lock`, `menu Suspend`, `hotkey lock`, `hotkey start menu`, `hotkey run`, `recent items COMMAND`, `start pins LIST`, `run LINE`, `start-customize`,
`locking`, `suspending`, `task N STATE TITLE`, `task-overlay N NAME`,
`task-thumbnail-button N PLACE NUMBER TOOLTIP` and `task-gone N`
for the list, `started COMMAND`, `menu TEXT`, `context ITEM`, `clock
HH:MM`, `notification N TEXT`, `tooltip TEXT`, `hotkey task manager`,
`hotkey button N`, `context task manager`, `volume-popup`, `volume N`,
`mute on|off`, `volume-kept N`, `network-popup`, `network-popup-row NAME
SUMMARY`, `pinned PROGRAM`, `unpinned PROGRAM`, `pinned-start PROGRAM`,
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
double click on an icon starts controlstour, whose button's program menu
closes it; that the Start menu starts dialogtour (All Programs, Development) and that Shut down asks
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

## The task manager

`taskmanager` (units in `userland/apps/taskmanager`) shows the programs, the
processes and how busy the system is, from the kernel's accounting
(see "Processor time and memory"). Each look (`TaskManager.Sampler`)
takes a snapshot of the processes and the system's usage and keeps the
one before: a process's CPU is the processor time it added over the
time that passed, out of all the processors (one of four kept busy is
25%, as task managers show it), a processor's the busy time it added
over all it added. Each look also adds a sample to one-minute histories
(`TaskManager.History`): all the processors, each one, the memory in
use. It looks every second; View > Update Speed offers twice a second,
every four seconds and paused, and Refresh Now (F5) looks at once. The
status bar shows the number of processes, CPU usage and memory in use.

- **Programs** (`TaskManager.ProgramsPage`): the windows the display
  server lists for it (`ListOtherWindows`: this user's programs, all
  for root) by title, with their state and process. Switch To (or a
  double click) activates one (`ManageWindow`); End Program asks its
  process to end (`AskProcessToEnd`) - a program with unsaved work asks
  what to do with it. The status is Running, Minimized, Hidden or Not
  responding (the display server's `ShellWindowNotResponding`).
- **Processes** (`TaskManager.ProcessesPage`): a list view with name,
  id, user, CPU, memory (private), threads, state and session, sorted by
  any column (the header; CPU, busiest first, to begin with; equal rows
  stay in id order so nothing shuffles at every look), several selected
  at once, brought up to date in place (rows of ended processes go, new
  ones come, the selection and focus stay with their processes). Only
  this user's processes are listed unless "Show processes from all
  users" is ticked. View > Select Columns (`TaskManager.ColumnsDialog`,
  `TaskManager.ProcessColumns`, kept as `TaskManager/Columns` by name)
  adds how each process is scheduled: priority class, quality of
  service (its threads' level, "mixed" when they differ), policy (the
  first real-time one among its threads: "FIFO 24", "Deadline 2/10
  ms"), base and current priority (the highest of its threads'),
  affinity (`CallGetAffinitySet`: "all" or a list), scheduling group,
  the processor a thread of it runs on and that processor's kind of
  core, processor time in all, in the program and in the kernel, and
  context switches; each thread's details are read
  (`CallListThreadScheduling`) only while such a column is shown. "Show
  threads" (`TaskManager.ThreadsPane`) lists the chosen process's
  threads under the list - id, name, state, policy, QoS, base and
  current priority (a boost or an inherited priority marked), processor
  and kind, time, voluntary and involuntary switches - whose own menu
  sets one thread's QoS or real-time policy. A right click (the list
  view's `OnContextMenu`, which selects the row under the pointer first;
  Shift+F10 too) offers End (ask), End now (outright, `TerminateProcess`
  with status 137, after a confirmation), Stop and Continue (job
  control), Priority (High, Above normal, Normal, Below normal, Low:
  nice -10 to 10, the current one checked), Priority class (Idle to
  System, `CallSetPriorityClass`), Quality of service (every thread,
  `CallSetProcessThreadQos`), Set affinity (libsystempanels' affinity
  dialog: the layout with a check box per processor, performance or
  efficient cores only), Real-time policy (its real-time dialog),
  Move to group (a group chosen from the tree, through the system
  settings service) and Properties (`TaskManager.PropertiesDialog`:
  everything the kernel says about the process;
  `TaskManager.SchedulingActions`). What this user may not
  do to another user's processes is greyed out; what fails anyway (only
  root raises a priority) is told in one message box naming each process
  and why (`TaskManager.ProcessActions`). The End Process button and the
  Delete key ask the selection to end. The state is "not responding"
  for a process whose windows the display server marks so
  (`TaskManager.NotResponding`, noted from the Programs tab's list at
  each look).
- **Performance** (`TaskManager.PerformancePage`): the processor's model
  (its brand string, `Sys.Processor`) over the processors' graphs -
  one of them all, or (View > CPU History, kept as
  `TaskManager/EachProcessor`) one per processor grouped as they sit: a
  caption per package, a core's threads side by side and a wider gap
  between cores, each titled with its number, P or E on hybrid
  processors, how busy it is and its clock (megahertz where the top is
  known, else the level the scheduler asks for), "offline" or
  "isolated" (the sampler reads every processor's times,
  `CallListProcessorUsage`, so more than 32 have graphs, and the
  layout and clock requests at each look); beside them a summary: the
  rated clock, the clock driver (and a thermal ceiling), the power
  profile, packages, cores and threads, the kinds of core, the caches,
  the memory nodes, the load averages, the up time, processes and
  threads, context switches; below, a graph of the memory in use and
  what it is used for (`TaskManager.UsageGraph`: a chart,
  `Controls.Charts`, of one area series that scrolls - a sunken field
  with a light grid, the newest sample at the right, a percent scale
  on the large graphs, the value under the pointer in a tooltip; each
  look adds the samples the history has had since, by
  `TUsageHistory.Total`).
- **Groups** (`TaskManager.GroupsPage`): the scheduling groups as a
  tree, live (libsystempanels' `TSchedulingGroupList`: use, weight, cap,
  members, throttled now and how often), with New Group, Edit and
  Delete through the same dialog as the Control Panel's Processors page
  (an administrator's).

Ending never stops at asking (`TaskManager.ProcessActions`,
`TaskManager.EndWatch`), since a program that has stopped responding
takes the request and never acts on it. One that is not responding is
not asked at all: End (on either tab) offers to end it outright at
once. Any other is asked and watched; if it is still there (and not
already being ended) 10 seconds later, the task manager offers to end
it outright - once, in one question for all that are overdue, checked
every second whatever the update speed, and held back while another
question of the task manager's is on the screen. Such an offer
(`TaskManager.OfferBox`) is taken down as No (`offer withdrawn`) at the
first look after none of its processes runs any more - they finished
ending, or the user ended them another way (End now from a menu still
open) - so it never stays up, modal, with nothing left to answer; a Yes
ends only the ones still running. Ending outright is
`TerminateProcess`, which the kernel carries out whatever the program
is doing.

The window's size, the tab, the sort column and order, the columns,
whether threads are shown, the processors' graphs and the update speed
are kept in the user's settings (group `TaskManager`;
`TaskManager.Settings`). The desktop opens it with Ctrl+Shift+Escape,
from the Start menu and the taskbar's menu. It prints what happens
(`settings ...`, `tab NAME`, `process PID NAME CPU KB` for the first
rows after each look, `program WINDOW PID TITLE`, `cpu N% memory N%`,
`performance ...`, `graph NAME X Y W H`, `sort`, `asked PID`,
`ended-now PID`, `ended PID` once a process it ended is gone,
`not-responding PID` when it offers to end one outright, `end-now
cancelled`, `stopped`, `continued`, `priority`, `properties`, `error
TEXT`, `priority-class PID CLASS`, `qos PID TID LEVEL`, `affinity PID
LIST`, `realtime PID TID POLICY`, `moved PID GROUP`, `group NAME USED
WEIGHT QUOTA PERIOD MEMBERS THROTTLED` when the groups change, `columns
NAMES`, `cpu-history all|each`, `show-threads on|off`) and
where things are (`place NAME X Y`: the tabs, buttons, the first rows,
the context menu's items; told again if the server moved the window).
The input test opens it with Ctrl+Shift+Escape over two `burn` busy
loops (one ignoring requests to end) and a Notepad holding unsaved
text, and checks that both loops are at the top sorted by CPU, that
End asks the first and it ends, that the second stays when asked and
End now (confirmed) ends it, that the Performance tab's processor graph
moves on from one screen dump to the next, that the Programs tab lists
Notepad, Switch To brings it forward and End Program makes it ask
about saving (No) and end, and that the taskbar's menu brings the task
manager forward and, closed with Alt+F4, it has kept its tab and size.

## The Log Viewer

`logviewer` (`userland/apps/logviewer`, Start menu: System) shows the
system's log (see "Logging"). On the left a tree: All Channels and
each channel with how many records it holds ("(own records)" where the
user may read only their own, "(administrators)" where nothing), then
the user's Custom Views. On the right a filter - the levels as check
boxes, a source, a time range (any time, the last hour, 24 hours, 7
days, or a range of one's own, written as the log command takes it),
a process id or user name and a text - above the list of records:
Level (with its icon), Date and Time, Source, Event, User, Process and
the message's first line. A click on a header sorts by it (the service
sorts; again for the other way), the columns' edges drag to resize
them. The record chosen shows whole under the list (a splitter between;
View > Details Pane hides it): every part, the message and the fields,
as text that can be selected, and Copy (also Ctrl+Shift+C) puts it on
the clipboard. Live (the command bar's Pause and Go Live, View > Live
Updates) hears new records: twice a second at most the list asks again
and the tree's counts follow; in a newest-first list the rows in view
stay where they are unless the list is at its top. Export (Ctrl+S)
writes what the list shows into a file, text, JSON or CSV by its name's
end; Save View keeps the filter under a name (the user's settings,
group LogViewer, with the window's size and panes); Clear removes a
channel's records after asking, Properties shows its records and size
and sets its largest size and retention: both administrators'. The
records come a page of 200 at a time as rows are shown (16 pages kept),
in a list view of the program's rows: libcontrols' virtual list
(`OwnerData`) paints only the rows in view and lets go of the rows it
made once it holds more than 2048, but for those near the ones shown
and the selected ones, and choosing a row or clearing the selection
looks only at the rows made, so a list of a hundred thousand records
scrolls as one of a hundred. The keys: Tab between the parts, the
arrows, Page Up and Down, Home and End in the list and the tree, F5
asks again, Ctrl+F goes to the search box; the controls' hints name
them. It prints `records N`, `chose NAME`, `sort KEY ORDER`, `live
on|off`, `new records N` and the places of its parts (`place NAME X
Y`) for tests and screenshot plans (`docs/screenshots/plans/logviewer.json`).

## The image viewer, the calculator and the volume control

The three are laid out without a single position of their own: docking,
AutoSize, table and flow panels and split containers place everything,
in logical units, so they follow the display's scale. Each keeps its
choices in the user's settings (groups ImageViewer, Calculator,
VolumeControl) as soon as they are made, takes them again when they
change elsewhere, and prints what it does a line at a time for the
tests. Their plain logic builds on the host too (`make apps-test`,
tools/AppsTest, part of `make test`: "APPS TEST PASSED: N passed, 0
failed").

`imageviewer [FILE]` (`userland/apps/imageviewer`) shows any picture libimage
reads, from the command line, the open dialog or files dropped on the
window; Files opens pictures with it and its desktop icon takes dropped
files. The view (`ImageViewer.ImageView`) is a scrolling panel holding a
picture box that fills it and takes the zoomed size: centred while
smaller, scrolled with bars, wheel, keys and dragging when larger.
Fitting (the default) follows the window; +, -, Ctrl+wheel (about the
pointer), Ctrl+0 and Ctrl+F zoom in steps from 5 % to 3200 %
(`ImageViewer.ViewGeometry`: the steps, fitting, centring, keeping the
spot under the pointer, dragging). Turns and flips compose into one of
EXIF's orientations for the picture box (`ImageViewer.Orientations`);
animations play, pause (Space) and step (. and ,); Right and Left (while
the picture fits) and Page Down and Up go through the folder's images in
natural name order (`Image.FolderPictures`); F11 is full screen
(menus and bars hidden, maximized). Colour management (on unless turned
off) converts from the file's ICC profile or PNG gamma to sRGB
(`TImage.ConvertToSrgb`), and the properties panel (Alt+Enter, the
second panel of a split container) says what it did, beside the format,
size, depth, frames, time, loops, resolution, profile and every metadata
entry (`ImageViewer.Properties`). Ctrl+C copies the picture as shown;
Save As (`ImageViewer.Saving`) writes PNG, JPEG (a quality asked in a
dialog laid out by a table), BMP, WebP, TIFF or GIF by the name's
extension: the whole animation for PNG and WebP when it is not turned,
else the picture as shown.

`calculator [-k KEYS]` (`userland/apps/calculator`) has three modes: standard
(left to right, as a pocket calculator: 2 + 3 x 4 is 20), scientific
(precedence, parentheses, trigonometry in degrees, radians or gradians,
powers, roots, logarithms, factorials, pi and e) and programmer
(integers of 8 to 64 bits, two's complement, in base 2, 8, 10 or 16, bit
operators and shifts). `Calculator.Numbers` shows doubles to 15
significant digits (exponent from 1e15 and below 1e-9), and what is
shown is exactly what is calculated with next, so binary fractions never
show (0.1 + 0.2 is 0.3); sums far smaller than their terms are zero and
whole quarter turns have exact sines (`Calculator.MathFunctions`, which
reports division by zero, domain errors and overflow rather than NaN).
`Calculator.Expressions` evaluates text by precedence climbing (or left
to right), `Calculator.Engine` is the keys' logic (typing, operators
replacing one another, functions applied at once, implicit
multiplication before a parenthesis, percent of the number before + or
-, Equals repeating, memory, a history of 100), `Calculator.Actions`
maps buttons and characters to it. The window types from the keyboard
wherever the focus is (Enter is Equals, Escape clears, Delete clears the
entry, F9 negates); the keypad is a table of equal cells per mode
(`Calculator.Keypad`), the history the collapsible second panel of a
split container; Ctrl+C and Ctrl+V copy the number and paste a number
or an expression.

`volumecontrol [-c]` (`userland/apps/volumecontrol`) is a mixer: a table row
per sound output (`VolumeControl.OutputRow`: name, slider, percent,
Mute, a peak meter per side), the default output chosen in a list,
Sound Settings opening the Control Panel's page. Changes apply at once
(`Audio.Outputs`) and are kept for the next boot by the system settings
service a moment later and on closing; changes made elsewhere show
within a second, and at once when the system's Sound settings change.
The meters read the output's monitor input (`VolumeControl.PeakMonitor`:
only what is queued, so it never waits) and show peaks on a -60 to 0 dB
scale falling 24 dB a second (`VolumeControl.Levels`). The kernel has no
per-channel volumes, so there is no balance, and a stream's volume is
its own program's, so there are no per-stream sliders. `-c` is the
compact kind (the default output alone, a button to the mixer); the
desktop's volume pop-up opens the mixer.

Coretest starts each under a display server (the viewer opening a PNG
made through the clipboard, the calculator evaluating keys given with
`-k`, the volume control listing the outputs); the input test types
12*(3+4) and Enter into the calculator on the keyboard and copies the
84.

## The PDF Viewer

`pdfviewer [FILE [PAGE]]` (`userland/apps/pdfviewer`) shows the
documents libpdf reads ([pdf.md](pdf.md)). Its program.info claims the
`pdf` extension and `application/pdf`, so Files and the start menu find
it; no other program claims PDF. For the tests, it prints one line for
each thing it does, for example "opened PATH pages N, version V,
outline on", "found page P match M", "link page P", "open-url URL",
"zoom N%" and "rotation N".

The window is `PdfViewer.MainWindow`. Two include files hold parts of
it: `.Document.inc` opens and closes documents, and `.Commands.inc`
holds the menus and keys. The window docks these parts:

- a toolbar at the top;
- a left sidebar: a tab control holding the page thumbnails
  (`PdfViewer.Thumbnails`) and the outline tree
  (`PdfViewer.OutlineTree`), with a splitter beside it;
- the page view, filling the rest;
- a find bar above a status bar at the bottom.

The toolbar's page box and zoom combo box are ordinary controls, placed
in line with the buttons by `TToolBar.AddControl`.

Opening a document goes through these steps:

1. If libpdf says a password is needed, `PdfViewer.PasswordDialog` asks
   for one. It asks again while `Authenticate` refuses it, and wipes
   the text afterwards.
2. The viewer loads the outline and the page labels.
3. It goes to the page asked for. If the document has an outline, the
   Outline tab comes forward.

**The page view.** `PdfViewer.PageView` is one control with its own
scroll bars, scrolling in pixels. Its painting is in `.Painting.inc`,
and its pointer and key handling in `.Pointer.inc`.

- `PdfViewer.PageLayout` is plain arithmetic:
  - each page's displayed size in points, from libpdf's
    `PageDisplaySize` (rotation and UserUnit included);
  - where every page goes in each view mode: continuous, single page,
    or rows of two, each row centred;
  - the fit-width and fit-page scales. These leave one pixel spare per
    page, so rounding never brings up a scroll bar.
- The scroll bars are settled before anything scrolls. A fitted scale
  changes with the room a bar takes, so the pages are arranged again
  until the bars stop changing.
- Zooming, turning and changing the mode keep an anchor and restore it
  after the new layout. The anchor is a page, a spot on that page and
  where the spot was in the window, so Ctrl+wheel keeps the spot under
  the pointer.
- `PdfViewer.PageMapping` converts page space, and the text
  extractor's device space, to view pixels and back with libpdf's
  `PageMatrix`. Selection, links and find marks therefore follow any
  rotation.

**Rendering in the background.** `PdfViewer.RenderQueue`'s
`TPageRenderer` runs one worker thread.

- The window collects what the view and the thumbnail list want: the
  pages in view plus one on either side, and the thumbnails in view at
  their small scale.
- It hands the whole list over with `Want`. That replaces the queue,
  and stops a page being rendered that is no longer wanted, through
  libpdf's Cancel flag.
- A finished raster comes back as a posted message and goes into
  `PdfViewer.PageCache`. The cache is bounded at 192 MiB. It drops the
  rasters painted least recently, but never one the current paint uses.
- Until the raster at the current scale arrives, a page shows the
  nearest one scaled. If there is none, it shows a white placeholder
  with a light border.
- The worker and the UI thread share libpdf's font cache, which is
  thread-safe.
- Zoom is capped at 400 %, because libpdf renders whole pages.

**Text.** `PdfViewer.TextSearch` extracts a page's text on the UI
thread the first time it is needed (`ExtractPageText`) and keeps it.

- Find runs from a timer, one 60 ms slice at a time, so a long
  document never freezes the window. Case is ignored. Every match on
  every page is painted, and the current one is stronger and outlined.
  Next and previous go across pages and wrap around.
- Dragging selects from the character under the press to the character
  under the pointer, and the view scrolls when the pointer goes past
  its edges. Ctrl+A selects the whole page.
- Selection and find marks are drawn as runs per line from the
  characters' quads. Ctrl+C copies `TextBetween`.
- Links (`PageLinks`) are hit-tested in page space. An internal link
  goes to its destination with `GoToDestination`: the page, zoom and
  spot the link asks for. A URI goes to the program for `text/html`,
  found by `PdfViewer.Launching` with `FindProgramForType`.

**Properties and settings.** `PdfViewer.Properties` lists libpdf's
`DocumentProperties`, plus the file's name, folder and size and the
current page's size in points and millimetres. `PdfViewer.Settings`
keeps these in group PdfViewer: whether the sidebar, toolbar and status
bar are shown, the sidebar width, the view mode, and up to ten recent
files.

**The browser's hand-off.** `Browser.PdfHandoff` covers a download
that is `application/pdf` or has a name ending in `.pdf`:

1. The browser asks whether to open it in the viewer.
2. On Yes, it downloads the file to `/tmp` and sets the download's
   `OpenWith`.
3. When the download is complete, the browser starts the viewer on it.

The Downloads window also opens finished PDFs in the viewer.

## The Media Player

`mediaplayer [FILE|PLAYLIST]...` (`userland/apps/mediaplayer`, Start
menu: Multimedia) plays what libmedia reads (WebM, Matroska, MP4, Ogg,
FLAC, MP3, WAV, IVF, OBU; VP8, VP9 and AV1 video, Opus, Vorbis, FLAC,
MP3 and PCM sound) in a window laid out as the classic single-window
players are: the menu bar (File, View, Play, Navigate, Favorites,
Help); the video area, with the playlist docked beside it and the
information panel under it (split containers, each shown from the View
menu); the seek bar across the window; the row of controls (play,
pause, stop, previous, next, frame step, then at the right edge mute,
the volume slider and "elapsed / total"); the status bar (state,
streams, time). Its icons are the icon theme's (`action-play`,
`action-pause`, `action-stop`, `action-previous-file`,
`action-next-file`, `action-frame-step`, `action-shuffle`,
`action-repeat`, `status-sound-on`/`-muted`, `app-media-player`), the
look Contour's (the seek bar is drawn as its sliders are), everything
libcontrols.

Behaviour follows the classic players: a double click on the video, or
Enter, is full screen (the display server's: frameless over the whole
display, above the taskbar; Escape leaves), where the seek bar and the
controls hide once the pointer has been still for two seconds (moving
it brings them back, with the pointer); the wheel over the video sets
the volume; clicking the seek bar seeks there and dragging follows the
pointer (seeking at most every 150 ms), with the time under the pointer
in a tooltip. Keys (MediaPlayer.KeyMap, changeable on the options' Keys
page and kept as NAME=KEY lines): Space play/pause, Left/Right jump 5 s
(Shift 1 s, Ctrl 20 s; Options > Playback sets them), Up/Down volume,
Ctrl+M mute, Alt+1/2/3 size the window so the video shows at 50, 100 or
200%, Ctrl+G go to a time (or a frame number), Enter full screen, the
full stop a frame step, Page Up/Down the previous and next file,
Ctrl+Up/Down/R the rate, Ctrl+T on top, Ctrl+7 the playlist, Ctrl+6
the information, O the options, Shift+F10 the properties. View > Video
Frame chooses half, normal or double size, fit (the default), fill
(cropping) or stretch; View > Aspect Ratio overrides the video's
(4:3, 16:9, 2.35:1, 1:1). File opens a file or a folder (its media files
in natural order become the playlist), saves the playlist as M3U, lists
the recent files; files dropped on the window replace the playlist.
The playlist panel adds, removes (Delete), moves up and down, shuffles,
repeats (off, the list, one file) and saves; a double click or Enter
plays an entry, and playback goes on to the next when one ends.
File > Properties lists the container, size, length and bit rate and
each stream: codec, resolution, display size and frame rate, or sample
rate, channels and sample size, language and name, and whether this
system decodes it. Play > Audio Track switches to another audio track
where playback is; Play > Subtitle Track chooses a text subtitle track
(SubRip/UTF-8, ASS/SSA, WebVTT; the first one flagged default, else the
first one, shows by itself) or none: the demuxing thread hands its packets to a queue of
their own, the window collects them as cues (`MediaPlayer.Subtitles`:
tags and ASS overrides left out, lines joined) and the view draws the
cue showing over the bottom of the picture. Play > Rate plays faster or slower (the device's rate
follows, the pitch with it). The Options dialog (a preferences window)
has the pages Player (remember the window's place, on top, how long full
screen waits), Playback (start playing on open, go on from where a file
was left, the jump lengths, repeat), Keys and Audio (the output, mixing
down to stereo). The settings (group MediaPlayer: the window's place and
size, volume, mute, frame mode, aspect, panels, repeat and shuffle, the
options, the keys, the recent files, the favourites, and where each of
the last fifty files was left, as MICROSECONDS|PATH lines) are read at
start and written on closing and when the options are saved. The
taskbar thumbnail has Previous, Play and Next buttons.

Playback runs on threads (`MediaPlayer.Engine`), from libmedia's
pipeline: the demuxing thread fills a packet queue per track; audio is
decoded a second ahead; `MediaPlayer.AudioOutput` writes it to the
device as floats at the track's rate (the kernel resamples), mixing down
more than eight channels (or more than two with Downmix), and after
each write sets the shared clock (`MediaPlayer.SharedClock`, the
monotonic clock between) to what is heard: the end of what was written
less what the device holds and its mixing latency (the audio streams'
ControlAudioGetQueued and ControlAudioGetLatency). Pausing pauses the
device's stream (ControlAudioSetPaused: what it holds is kept), a seek
empties it (ControlAudioDiscard) and drops chunks up to the flush, the
clock held until the first write after it says where the seek landed
(the key frame before the target). Video is decoded four frames ahead;
`MediaPlayer.Presenter` takes each frame, asks the frame scheduler
whether to wait, show or drop it against the clock, and converts the
ones shown with `TVideoScaler` (bilinear, only the part inside the
video area, in bands of rows on one thread per processor up to eight
for pictures over 640x360) into the back of two pictures; they change
places under a lock and the view is told by a posted message (one at a
time), and paints the front one with the bars around it. The first
frame after a seek is shown at once (also while paused, and it sets the
clock when there is no audio); a frame step shows the next one; a new
window size or zoom converts the last frame again. Late frames are
counted (dropped) in the information panel with what was decoded, shown
and skipped (the decoder behind: key frame skipping), the decoder's and
the converter's speed, what waits decoded and what the device plays.

What it keeps up with, measured in QEMU (KVM, four processors of the
host, the window at 880x600; 30 frames a second test pictures of 10 s
with Opus sound, `scripts/make-media-clips.py --performance`): the
decoder's own rate is about 280 frames a second for VP9 at 640x360, 220
at 854x480, 125 at 1280x720 and 66 at 1920x1080, 175 for VP8 at 720p and
37 for AV1 at 720p, and none of them dropped a frame; converting and
scaling a picture to the window takes 2.5 to 6 ms. 1080p VP9 and 720p AV1
are the edge: on a slower machine the frame scheduler drops late frames
and the decoder skips to key frames while the sound plays on.

The plain logic builds for the host (`make apps-test`): the key map
(defaults, names both ways, rebinding, what is kept), the picture's
place for each frame mode and aspect, the recent files and remembered
positions, the Properties rows of a demuxer's tracks, and subtitle text
and cues.
`scripts/test-media-player.py` (part of `make test`) plays clips made by
`scripts/make-media-clips.py` with the host's ffmpeg (VP9 and Opus in
WebM, then VP8 and Vorbis with a SubRip track in Matroska from the
playlist) in the
graphical session with an HD Audio output recorded to a WAV file, and
checks from the player's lines: pictures presented and sound written,
pausing, the arrow and Ctrl+arrow jumps, a click on the seek bar,
resuming, frame steps, full screen by double click with the controls
hiding and coming back and Escape leaving it, the wheel and the arrows
on the volume, Alt+2, the next file with its two subtitle cues playing
to its end, a clean end with
the heap checks on, and sound in the recording.

## The Control Panel

`controlpanel [PAGE]` (units in `userland/apps/controlpanel`) is the
system's settings in one window: a list of pages on the left, the page
chosen on the right (`ControlPanel.Pages`: a group box that shows the
settings as they are, `Load`, and makes the changes chosen on it,
`Apply`; the page shown hears `Tick` every second), and OK, Cancel and
Apply along the bottom right. The window can be resized and maximized,
down to the size every page was made for (456 x 352 logical units, the
Network page taller, with room for a scroll bar beside it): the list
of pages keeps its width (a splitter widens it) and grows down, the
page takes the rest, where its lists, list views, the processors'
diagram and the theme's preview stretch (anchored, against the page's
design size: `SetDesignSize`) and its buttons stay at their edges, and
a page taller than the room there is scrolls up and down in a
`TScrollBox` (the wheel, the bar, the keys, and a control reached by
Tab brought into view; never sideways). Its place, size, whether it was
maximized and the list's width are kept in the user's settings
(`ControlPanel/Window/Left`, `Top`, `Width`, `Height`, `Maximized`,
`ListWidth`: `ControlPanel.WindowPlacement`; the size is the one it has
neither maximized nor snapped), and it opens centred at 760 x 560 the
first time. Apply can be
pressed once a page was changed, and applies every page that was; OK
does the same and closes the window unless a change failed; Cancel and
the close button forget what was not applied. PAGE (`display`, `mouse`,
`keyboard`, `sound`, `datetime`, `network`, `users`, `lock`, `appearance`,
`background`, `power`, `processors`) opens that page
first; the Start menu and a desktop icon open it, the volume control
its Sound page, the network icon's pop-up its Network page. Everything is in logical units and points, so it looks the same
at every scale.

| Page | What it changes | How |
|---|---|---|
| Display | each display's resolution (its modes) and scale (100% to 300%) | the display server (`Windowing.Displays`); then "Keep these display settings?" counts 15 seconds down (`ControlPanel.KeepSettingsDialog`): Keep asks again with `DisplayRemember` (the system's settings), anything else - Revert, Escape, the time running out - sets them back |
| Mouse | the pointer's speed and acceleration (a slider and a numeric up/down box each), left-handed buttons | the display server, kept in the user's settings (`Windowing.MouseSettings`) |
| Keyboard | the layout (US, UK, German, French: the kernel's tables), the repeat's delay and rate (a slider and a numeric up/down box each), and a box to try them | the display server, which asks the kernel; kept in the user's settings (`Windowing.KeyboardSettings`) |
| Sound | each output's volume and mute, the default output | the system settings service, which sets and keeps them (anyone may); without it the outputs directly, for this boot |
| Date and Time | the time zone (from the database, with each zone's offset now), the date (a date picker with a calendar that drops down) and the time (a time picker), a local time of the zone chosen | the system settings service, as an administrator |
| Network | per interface: on or off, an address from DHCP, a static one (address, prefix or netmask, gateway) or none; IPv6 from routers (and DHCPv6 when they say), always from DHCPv6, a fixed IPv6 address (and gateway) or off, with the IPv6 addresses (DHCPv6 ones marked), the router it has and what DHCPv6 is doing; the DNS servers (from DHCP or these) and the search domain; a Status tab with the state, address, gateway, DNS, the lease (obtained, expires, server), the adapter and the packets and bytes each way, kept up to date | the system settings service, as an administrator (`SystemRequestSetNetworkInterface`, `SystemRequestSetDnsServers`), which checks every value again and writes `Network.settings`; the network service applies it |
| Users | add a user (name, full name, password, administrator), remove one (with their home or not), a new password, the full name and groups | the system settings service (`Util.AccountChanges`), at once when each dialog is accepted (`ControlPanel.UserDialogs`) |
| Screen Lock | locking by itself after 1 to 60 minutes without input (off at first), locking before suspending (on at first) | kept in the user's settings (`Windowing.LockSettings`), which the session manager reads |
| Power | the power profile (Performance, Balanced, Power saver, each with a line saying what it does); the batteries (level, charging or on battery, the time left or to full; "none" on mains); how the processors' clocks are driven (the driver, the level asked for on average and the highest applied with its clock rate, the rated base and highest clock, whether a thermal ceiling holds them back); for an administrator, the range the speed is held within; what the power button and sleep do (`ControlPanel.PowerPage`) | the profile through the system settings service, anyone (`SystemRequestSetPowerProfile`, kept as `Power/Profile`); the range as an administrator (`SystemRequestSetPerformanceLimits`, kept as `Power/MinimumLevel` and `Power/MaximumLevel`) |
| Processors | four tabs (`ControlPanel.ProcessorsPage`): Layout - the packages, cores and hardware threads drawn as they sit, coloured by kind of core, each cell with how busy it is, and one chosen there taken offline or brought back; Details - a line per processor (package, core, thread, kind, capacity, node, level 2 and 3 caches, state) and the memory nodes with their distances; Groups - the scheduling groups as a tree with New, Edit and Delete; Startup - isolated processors and the real-time limit of the next boots, with what this boot has | offline and back, groups: at once, as an administrator (`SystemRequestSetProcessorOnline`, `SystemRequestCreateSchedulingGroup` .. `SystemRequestMoveToSchedulingGroup`); Startup on Apply, as an administrator (`SystemRequestSetBootOption`, into the boot volume's options file: "takes effect after a restart") |
| Desktop background | the drawn design, a picture (a Browse button, the file dialog) with its position - fill, fit, stretch, tile or centre - a solid colour (the colour dialog; also beside a fitted or centred picture) or a slideshow of a folder (chosen in the folder dialog) changing every 10 seconds to every day, shuffled or not (`ControlPanel.BackgroundPage`) | kept in the user's settings (`Configuration.DesktopBackground`), which the desktop follows at once |

**Root's changes from a user's Control Panel.** The Control Panel runs
as whoever started it. What only root may change goes to the system
settings service (see "Startup, services and sessions"), which runs as
root, asks the kernel who connected and decides
(`SystemPanels.Administrator`, in libsystempanels so the task manager
asks the same way): an ordinary user is asked once for an
administrator's password (root's, or their own if they are in `wheel`),
which goes with every request until the Control Panel ends and is never
written anywhere; their own password needs their present one instead.
No program is set-user-ID for this and no file is opened to others.

It prints what happens (`page NAME`, `applied ...` for each change,
`network-interface NAME METHOD up|down CONDITION ADDRESS` as the Network
page loads, `network-state ...` when one changes, `network-chosen
NAME`, `keep-asked SECONDS`, `keep-countdown N`, `kept`, `reverted`,
`password-asked TITLE`, `dialog TITLE`, `typed TEXT` for the keyboard's
try box, `user-added NAME`, `user-removed NAME`, `password-changed
NAME`, `user-changed NAME`, `refused CODE ERROR`, `scale P`, `closed`,
`cancelled`; and from the new pages `applied power-profile NAME`,
`applied performance-limits MIN MAX`, `processors N packages P cores C
online O isolated I`, `processor-chosen N`, `applied processor N
online|offline`, `group NAME WEIGHT QUOTA MEMBERS` when the groups
change, `applied isolcpus LIST`, `applied realtimelimit PERCENT`) and
where its controls are (`place NAME X Y`). The session
test opens it from the Start menu as the ordinary user and, on the
Display page, keeps 150% (remembered, the taskbar half as high again in
a screen dump) and 100% again, and leaves a smaller mode unanswered
until it goes back; sets the mouse's speed (the display server has it);
chooses the German layout and types z, y and the a-umlaut key into the
try box and, in a terminal it starts, a command whose output shows the
German characters, then US again; sets the volume (the output and the
system's settings have it, the volume icon shows it); chooses
Europe/Berlin, root's password asked (`date` and the taskbar clock
follow); adds a user and gives them a new password (not asked again),
then logs in as them through the login window, and later removes them
with their home; on the Network page checks that eth0 has 10.0.2.15
from DHCP, gives eth1 192.168.50.2/24 (the password given before goes
with it), finds it in `Network.settings` and in `ifconfig eth1`, and
sets eth1's method back to what it was; then that the taskbar's network
icon's tooltip names eth0's address and a click lists the interfaces.

**The Network page** (`ControlPanel.NetworkPage`,
`ControlPanel.NetworkDetails`): a list of the interfaces (the adapter's
description, the Ethernet address, the link, the state; the kernel does
not report a link speed yet) and four tabs for the one chosen:
Address (Enable this interface; Obtain an address automatically (DHCP),
Use this address with address, prefix or netmask and gateway boxes, or
Leave this interface unconfigured - the three methods of the settings),
IPv6 (`ControlPanel.Ipv6Tab`: Get IPv6 addresses automatically
(routers, DHCPv6), Always ask a DHCPv6 server for an address, Use a
fixed IPv6 address with an address box taking "fd00::10/64" and a
gateway box, or Turn IPv6 off - `Ipv6Method` auto, dhcpv6, static or
none - and below them the interface's global addresses (a DHCPv6
lease's marked "(DHCPv6)") and link-local IPv6 addresses and its IPv6
default router with the state file's `Dhcpv6` when DHCPv6 is on
("fe80::1 - DHCPv6 configured"), kept up to date), DNS (the same for every interface: obtained automatically, which writes
an empty `DnsServers`, or these servers, and the search domain), and
Status. What is chosen for each interface is kept while moving between
them until Apply. Apply checks the values with the same code the
service uses (`Configuration.NetworkSettings`), saying what is wrong
(a gateway outside the address's network, a netmask with holes...),
then sends each changed interface and the DNS settings as an
administrator. The status comes from `Configuration.NetworkStatus`:
the network service's state folder is watched (`WatchHandle`), and
every second the kernel's link and counters are read again.

**The Power and Processors pages.** The Power page reads everything
afresh every second (`CallListBatteries`, `CallGetPerformanceControl`,
`CallListProcessorPerformance`). What the system cannot change yet is
said rather than offered: the power button shuts down (the kernel's
policy in `Kernel.Startup`), sleep is the Start menu's Sleep, the lid
is not watched, and no display is turned off after a while (the display
server has no blanking and the drivers no DPMS). The Processors page's
diagram is libsystempanels' `TProcessorDiagram`, grown to fill the
room the tab has (`GrowToFit`, `GrownDiagramSizes`, checked by `make
system-panels-test`: cells, captions and their text up to twice as
large, then the cells up to four times as tall) and compact only when
full cells would not fit
(`CompactWhenCramped`; scrolled by the wheel when even those are taller
than the tab). Its lists fill their width (spring columns: the
interfaces' adapter, the Wi-Fi network's name, the users' full name,
the scheduling group's name), and text that comes from the hardware or
the system wraps rather than being cut off, moving what is below it
down (every page reflows: the Power page's values, the Display page's
details, the Network Status tab's values, the Wi-Fi connection's lines,
which grow upwards over a smaller list, the Processors summary and the
Startup tab's values), as do the Groups tab's note and the IPv6 tab's
addresses; its
groups list and dialogs are the task manager's too
(`SystemPanels.GroupList`, `SystemPanels.GroupDialog`). The Startup
tab writes kernel options with `Util.BootOptions` (libcoreutils): the
boot volume is the writable FAT volume with `FreePascalOS/kernel.elf`
(the system disk's first), and the words are edited in place
(`Util.KernelOptionText`: every word of that name goes, the new one
takes the first one's place or the end of the last line with words),
the new file written whole beside the old before it replaces it. There
is no setting for a default timer slack: each thread's comes from its
quality of service.

**libsystempanels.** What the Control Panel and the task manager share
(`userland/lib/systempanels`, on libcontrols and libcoreutils): the
processors' layout as a tree (`SystemPanels.ProcessorLayout`: packages,
cores, threads, kinds, caches, nodes, in words), where the diagram puts
each part (`SystemPanels.DiagramGeometry`) and the diagram itself
(`SystemPanels.ProcessorDiagram`: cells coloured by kind of core, the
accent for performance cores and green for efficient ones, offline
greyed, isolated with an amber edge, a bar of how busy; check boxes on
each cell, or one chosen), the affinity dialog
(`SystemPanels.AffinityDialog`: the diagram with check boxes, All,
Performance cores only, Efficient cores only), the real-time dialog
(`SystemPanels.RealTimeDialog`: Normal, first in first out or round
robin at 16-30, deadline runtime, deadline and period in microseconds;
the kernel first, then an administrator through the service; an
admission refusal said as such), the groups list and dialog, the words
for policies, levels, profiles, caps and use in tree order
(`SystemPanels.SchedulingText`), and the administrator's requests with
their password dialog (`SystemPanels.Administrator`,
`SystemPanels.PasswordDialog`, moved from the Control Panel). The pure
parts are checked on the host (`make system-panels-test`,
`tools/SystemPanelsTest`).

`scripts/test-processors.py` (`make processors-test`, not part of `make
test`: it needs KVM) boots the session on `-smp
8,sockets=2,cores=2,threads=2` in two nodes and checks that the Power
page's Performance is the kernel's profile (`powerstat --profile`) and
kept, that the Processors page reads 8 processors in 2 packages and 4
cores, that the task manager's affinity dialog keeps a busy program to
processors 2 and 3 (`taskset -p` says 2-3), and that a group made with
`cpulimit` shows on the Groups tab and its cap set there with the group
dialog (root's password given) is what `cpulimit list` shows.
