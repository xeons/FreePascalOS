# Using FreePascalOS

How the running system starts, logs in, is configured and reached from
another machine. [Building.md](Building.md) covers building and booting
it; the architecture notes ([Architecture.md](Architecture.md)) cover how
it works.

## Accounts

A fresh system volume has two accounts: `root` (password `root`) and
`user` (uid 1000, home `/home/user`, password `user`). `su user` becomes
the ordinary user, `passwd` changes a password, `useradd NAME` adds a
user (`userdel`, `usermod` too). The Control Panel's Users page does the
same; as `user` it asks for root's password where it must.

## Boot modes and services

After startup the kernel runs the service manager (`/bin/servicemanager`)
from the system volume (the volume labelled `FPOSROOT`, or the one named
by the `root=` option). It starts the services of the boot mode, defined
in `/etc/services` (`service list` shows them, `service
status|start|stop|restart NAME` manages one; their output is in
`/var/log/NAME.log`):

- **Graphical** (the default): the display server, then the login
  window; logging in starts the desktop as that user. The Start menu
  (the Start button, the Super key or Ctrl+Esc) has the pinned and most
  used programs, All Programs, a search box (type to find programs,
  Control Panel pages and files), the user's folders and places, and
  the power button (Shut down; its arrow for Lock, Log off, Sleep and
  Restart). Right-click the taskbar, Properties, Start Menu to change
  its style, the power button and what it shows. Super+R opens Run;
  Ctrl+Shift+Escape opens the Task Manager. The serial port (the terminal `make run` starts in) keeps a
  text login for debugging.
- **Text** (`mode=text`): a login on the console, the screen and the
  serial port.
- **Report** (`mode=report`): writes the hardware report (`hwreport`)
  onto the boot volume (`FreePascalOS/reports/report-DATE-TIME-MACHINE`)
  and powers off; [docs/hardware-reports.md](hardware-reports.md) says
  how to make one from the USB stick's boot menu and what is in it.

`autologin=USER` logs USER in without asking: the first session on the
screen in graphical mode, every console login in text mode. So
`autologin=user` boots straight to the desktop, and `mode=text
autologin=root` to a root shell. `init=/bin/program` runs another first
program instead of the service manager (the tests use
`init=/bin/coretest`); `init=/bin/sh` gives a root shell on the console
with no services.

Programs see the system volume as `/`; every mounted volume is also
reachable as `/volumes/disk1p1`, `/volumes/disk1p2`, ... (a USB disk
plugged in later appears there too; `volumes -w` shows them come and go).

## Kernel options

Kernel options go in `\FreePascalOS\options.txt` on the boot volume (one
line, words separated by spaces, e.g. `mode=text autologin=root`); a
USB stick's boot menu adds more per choice. The full list is in
`kernel/core/Kernel.Options.pas`; the common ones:

| Option | Effect |
|--------|--------|
| `mode=text`, `mode=report` | the boot mode (above) |
| `autologin=USER` | log USER in without asking |
| `init=/bin/program` | another first program |
| `root=VOLUME` | the system volume |
| `rootwait=SECONDS` | how long to wait for the system volume (a USB stick that comes late) before writing what storage was seen; 30 by default; the wait then goes on with no end, as Linux's does; 0 gives up at once |
| `processors=N` | use at most N processors |
| `keymap=LAYOUT` | the keyboard layout when none is kept (`keyboard list` names them) |
| `live` | a live system (the installer image's): writes to its medium go to memory, the machine's disks are not mounted by themselves |
| `firstboot` | ask the first-boot questions (language, time zone, keyboard, user, computer name, network) as if the system were new |
| `gpu=safe`, `gpu.only=amdgpu\|intel`, `gpu.disable=amdgpu,intel` | which graphics drivers start |
| `heapchecks`, `heapchecks=fill` | heap checking (below) |
| `netlog=ADDRESS` | send the kernel log to `scripts/netlog.py` on that machine |
| `netshell=PORT` | the kernel debug shell over TCP |
| `kshell` | the kernel debug shell on the console |
| `bootlog=off` | do not write `/var/log/boot-N.log` |

The Control Panel's kernel options page edits options.txt in place.

## Settings

The Control Panel (Start menu, or `controlpanel [display|mouse|touchpad|
keyboard|sound|datetime|network|users|power|laptop|...]`) changes the machine's
settings.

A laptop's touchpad (one on I2C, as most are) works as on Windows: tap
with one, two or three fingers for the left, right or middle button, tap
and then touch again and move to drag, press the pad with two fingers
to right-click, scroll with two fingers (the content follows them; a
flick keeps it going), pinch to zoom, swipe three fingers sideways to
switch windows, up for the overview and down to show the desktop, and
four fingers sideways to change virtual desktops. Its page in the
Control Panel changes all of that: speed and acceleration, tapping,
tap-and-drag and drag lock, right-clicking by finger count or in the
bottom right corner, two-finger and edge scrolling, natural and
sideways scrolling, the flick, pinching, what three- and four-finger
swipes do, ignoring palms and touches while typing (and for how long
after a key), and turning the touchpad off - always, or while a mouse is
connected. Settings group `Touchpad`.

Underneath, settings live in `/etc/settings` (the system's) and in
`.settings` in each user's home (`/home/user/.settings`; root's home is
`/`, so `/.settings`), one text file per group (`Notepad.settings`,
`Display.settings`, ...), which may be edited by hand. A user's value
wins over the system's, which wins over the program's default. `settings
list` shows the groups, `settings list Notepad` a group's keys,
`settings get -s Display/0/Scale` one value of the system's, `settings
set Terminal/FontSize 140` changes one; `settings delete -s Display`
forgets the remembered display modes and scales.

## Laptops

A laptop keyboard's volume, mute, brightness, airplane mode, sleep and
calculator keys work anywhere on the desktop (on the Framework Laptop
16, the Fn row); volume and brightness show their level for a moment
and are kept for the next start. The media keys (play/pause, stop,
previous, next) work in the Media Player while it is the active window.
The airplane mode key turns Wi-Fi off, or back on.

The Display page's Brightness slider sets the panel's brightness (off
where the system cannot set it). The Laptop page (`controlpanel
laptop`) shows the battery's health (its full charge against its design
capacity) and charge cycles, the fans and the temperatures, and sets:

- **Stop charging at** (50-100%): the battery stops charging there, which
  makes it last longer; 100% charges fully. On the Framework laptops it
  is set in the embedded controller, again at every start.
- **When the lid is closed**: Sleep (or the display off where the
  machine cannot sleep), Turn off the display, or Do nothing.
- **Set the fans by hand** (an administrator's): every fan at a fixed
  speed until the next start; unchecked, the embedded controller runs
  them again.

They are kept as `Display/Brightness` (0-1000), `Power/ChargeLimit` and
`Power/LidAction` (`nothing`, `blank`, `suspend`) in the system's
settings. `sysinfo` shows the battery health, charge limit, brightness
and the embedded controller's firmware.

## Forms in web pages

Date, month, week and time fields in a page drop a calendar or a time
picker when pressed (F4 or Alt+Down from the keyboard; Escape closes it)
and still take typing. A colour field opens the colour dialog. A file
field opens a dialog to choose the files to upload (only the kinds the
page accepts, or All files); files can also be dragged from Files onto
it. Pressing in a text field places the caret, dragging selects, a double
press selects a word and a triple press all of it. The thin scroll bars
of boxes that scroll inside a page can be dragged.
Choosing files in the picker and submitting sends them with the form
(multipart/form-data), in the form's encoding.

## Printing, feeds and tabs in the browser

The system has no printers, so the browser prints to PDF files. File >
Print... (Ctrl+P, or a page's own print button) opens the print dialog:
the pages to print, paper (A4, Letter, and others), orientation, scale,
margins, whether to use the page's own @page size and margins, the
header and footer fields (title, address, date, page number, "page n of
m") and whether to print backgrounds (off by default). Print asks where
to save the PDF (Downloads by default). File > Page Setup... sets the
same things without printing, and File > Print Preview shows the pages
as they will be saved: the toolbar moves between pages (or Page Up,
Page Down, Home and End), changes the scale and the orientation, and
Escape closes it.

An RSS or Atom feed opens as a readable page with the feed's title and
its items (title, date, author and summary); bookmark it (Ctrl+D) to
come back to it.

Dragging a tab out of the tab strip moves the page, as it is, into a
new window; dropping it on another window's tab strip moves it there.
The page is not loaded again, so what you scrolled to or typed stays.
Links, pictures and selected text can be dragged out of a page (onto the
address bar, the bookmarks toolbar, the tab strip or another program),
and text and links can be dropped into a page's text fields. Animated
pictures play while they are on screen.

## Content blocking

The browser blocks ads, trackers and malware with uBlock Origin's
filters and its default lists (uBlock filters, EasyList, EasyPrivacy, the
Online Malicious URL Blocklist), compiled into
`/lib/contentblocking/default-filters.image` when the system is built
(`make filter-lists` downloads the lists first; without them the browser
blocks nothing). The browser setting `BlockContent` (on) turns it off:
`settings set Browser/BlockContent false` (or Options > Content).

The shield on the toolbar shows how many requests the blocker stopped on
the page. Pressing it opens its pop-up: the big power button turns the
blocker off for the site (trusts it); the row of icons blocks pop-ups,
large media (images and video over the size set in the dashboard wait
behind a placeholder: press it to load them) or remote fonts, or turns
off cosmetic filtering or JavaScript on the site; the next row has the
element zapper (press elements to remove them until the page is loaded
again; Undo brings back the last one), the element
picker (press an element, choose or edit a filter, Preview, Create: it
goes to My filters), the logger and the dashboard. More opens the
dynamic filtering grid: for every type and every domain the page used, a
cell for all sites and one for this site; press a cell's left third to
allow, middle for noop, right third to block, the same again to remove
the rule (the grid scrolls when the page used many domains). Rules made
there are temporary until Save (Undo drops them). Blocked images and
frames leave no empty box behind. A pop-up the page opens is watched
with the page that opened it for ten seconds after each move, and the
one that turns into an ad (a popunder) is closed.
Tools > Content Blocker Dashboard chooses the filter lists (the browser
keeps them up to date; Update now fetches every list in use, and a list
can be added by its address), edits My filters, My rules and the trusted
sites, sets the per-site defaults and backs everything up to a file or
restores it. On the host, `webbrowse -b
build/amd64/user/filters/default-filters.image URL` loads a page with
blocking, and `make content-blocking-test` checks the engine against
uBlock Origin's own cases.

## The system's log

The log service keeps the System, Security, Application and Setup
channels in `/var/log/journal`. `log` shows, follows, filters and
exports them (JSON, CSV); the Log Viewer shows them in a window.
Programs write with `LogInfo('source', 'message')` (libsystem). See
[architecture/diagnostics.md](architecture/diagnostics.md#logging).

## The PDF Viewer

`pdfviewer [FILE [PAGE]]` (PDF Viewer in the start menu, under
Accessories) opens PDF documents. You can open one from the command
line, with File > Open (Ctrl+O), from File > Recent Files, by dropping
a file on the window, or from Files: the viewer is the program for
`.pdf` and `application/pdf`. When the browser is asked to download a
PDF, it offers to open it in the viewer. Yes fetches the document into
`/tmp` and opens it there; No saves it like any other download.

- Moving about:
  - the arrow keys, Page Up and Down, Space, Home and End;
  - the page box in the toolbar ("3 / 120") takes a page number or the
    document's own page label (Ctrl+G goes there);
  - the sidebar (F9) holds page thumbnails and the document's outline,
    and clicking either goes to that place.
- Links: links inside the document go to their page, and web links
  open in the program for web pages (the browser). The pointer turns
  into a hand over a link.
- Views:
  - continuous (the default), single page or two pages (View menu);
  - zoom with Ctrl+plus and Ctrl+minus, Ctrl+wheel (about the pointer)
    or the zoom box; Ctrl+0 is 100 %, Ctrl+1 fits the width and Ctrl+2
    fits the page;
  - Ctrl+L and Ctrl+R turn the pages a quarter turn.
- Finding: Ctrl+F opens the find bar, and case is ignored. Every match
  is marked, and the current one stands out more. Enter, F3 and
  Shift+F3 go to the next and previous match across the whole
  document.
- Copying: drag across the text to select it, or press Ctrl+A to
  select the page's text; Ctrl+C copies.
- Properties: File > Properties (Alt+Enter) shows the document's title,
  author, dates, version, page size and more.
- Passwords: a document with a password asks for it, and asks again
  when it is wrong; Cancel gives up.

The viewer keeps the sidebar, toolbar and status bar, the view mode and
the recent files in the user's settings (group PdfViewer). How it works:
[architecture/applications.md](architecture/applications.md#the-pdf-viewer).

## Remote access

The SSH server (`sshd`, on by default) listens on port 22, so another
machine logs in with OpenSSH's own tools:

```
ssh user@fpos-machine                 # a shell in a pseudo-terminal
ssh user@fpos-machine 'ls -l /bin'    # one command
scp notes.txt user@fpos-machine:      # copy files (SFTP underneath)
sftp user@fpos-machine
ssh -L 8080:localhost:80 -A user@fpos-machine   # forward a port and your agent
```

The key exchange is post-quantum (mlkem768x25519-sha256, OpenSSH 9.9's
default). Passwords work (`user`/`user`, `root`/`root` on a fresh
system); for key logins put your public key in `~/.ssh/authorized_keys`
on the system (`/home/user/.ssh`; root's is `/.ssh`). The server makes
its host keys in `/etc/ssh` on its first start; `/etc/ssh/sshd_config`
sets the port, whether passwords and root logins are allowed, and takes
OpenSSH's authorized_keys options, user and host certificates, `Match`
blocks, forwarding and keep-alive settings (`service restart sshd`
applies a change). Under QEMU, `make run` does not forward a port; add
`hostfwd=tcp::2222-:22` to QEMU's network options to reach it.

The system has a client too: `ssh` (an interactive shell with `~.` to
disconnect, `-L`, `-R`, `-A`, keys from the agent or `~/.ssh/id_ed25519`,
`~/.ssh/known_hosts`), `ssh-keygen` (ed25519 and ecdsa keys) and `ssh-add
-l` for a forwarded agent.

## Heap checking

Heap checking catches use after free, writes after free, writes past the
end of a block, double frees and reads of memory that was never set, in
the kernel heap and in every program. The kernel option `heapchecks`
turns it on for both (`make test` always does), `heapchecks=fill`
without the quarantine. For one program, an environment variable
overrides the option: `HEAP_CHECKS=all program`, `HEAP_CHECKS=fill
program` or `HEAP_CHECKS=off program`. A failed check ends the program
with a report on standard error and the console (exit status 204); in
the kernel it is a panic. See
[architecture/diagnostics.md](architecture/diagnostics.md#heap-checking).
