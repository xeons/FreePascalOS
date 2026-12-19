# Keyboard layouts

Keys become characters in the kernel, for the console and the display
server alike (`Drivers.KeyboardTranslation`, see
[Terminals](terminals.md)). The layouts themselves are data: text files
on the system disk, read and checked in userland, and loaded into the
kernel as finished tables. The kernel keeps only the US layout of its
own, for the time before anything is loaded and as the letters Ctrl
takes on a non-Latin layout.

## Layout files

`/lib/keyboard/layouts/NAME.layout` (from
`userland/data/keyboard/layouts`, put there by `make-system-disk.sh`).
A file is UTF-8 text, one statement a line, `#` to the end of a line a
comment:

```
layout      de                  # the name: 1-15 of a-z 0-9 - _, from a letter
description German              # what lists show (at most 47 bytes)
based-on    us                  # start from another layout's keys
key AE01    1  !  ¹  ¡          # a key and its levels
key TLDE    dead-circumflex  °  U+2032  U+2033
key AD01    q  Q  @  Ω
compose     dead-acute  c  ć    # what a dead key makes of a character
caps        AE11  off           # Caps Lock on a key: on, off or altgr
non-latin                       # Ctrl takes the US letters (or: latin)
```

**Keys** are named as xkeyboard-config names them, by their place on a
PC keyboard: `TLDE` (left of 1), `AE01`-`AE12` (the number row), `AE13`
(the Yen key of Japanese keyboards), `AD01`-`AD12` (the Q row), `AC01`-
`AC11` (the A row), `BKSL` (also `AC12`, the key by Enter), `LSGT` (the
ISO key by the left Shift), `AB01`-`AB10` (the Z row), `AB11` (the
Japanese and Brazilian key by the right Shift), `SPCE`, `KPDL` and
`KPPT` (the keypad's decimal key; the Brazilian keypad's extra key is
`KPPT` too). Each is a scan code (set 1) in the tables:
`Sys.KeyboardLayoutFormat.KeyCodeOfName`. Escape, Backspace, Tab, Enter
and the keypad's star are the same in every layout (the kernel keeps
its own for them).

**Levels**: up to four, plain, Shift, AltGr (the right Alt) and Shift
with AltGr. A level is one character (as UTF-8), `U+XXXX`, `space`, `-`
for nothing (the hyphen-minus itself is `U+002D`), or a dead key: `dead-grave`, `dead-acute`,
`dead-circumflex`, `dead-tilde`, `dead-macron`, `dead-breve`,
`dead-abovedot`, `dead-diaeresis`, `dead-abovering`,
`dead-doubleacute`, `dead-caron`, `dead-cedilla`, `dead-ogonek`. Levels
left out are nothing. Shift with AltGr falls back to AltGr when it has
nothing.

**Dead keys** type nothing; their accent goes on the next character.
Every dead key composes the precomposed Unicode letters with its accent
by itself (`Sys.KeyboardCompositionData`, generated from Unicode's
decompositions by `scripts/keyboard-compositions.py`); `compose` lines
add others (a layout's own come first). Space, or the same dead key
again, gives the accent alone; any other key gives the accent and then
the key's character.

**Caps Lock**: a key whose plain and Shift levels are a lower and upper
case letter has it; `caps KEY on|off|altgr` says otherwise (`altgr`:
the AltGr levels follow Caps Lock too).

**Non-Latin layouts** (Russian, Ukrainian, Greek): Ctrl with a letter
key gives the US letter's control character, so Ctrl+C interrupts
whatever the layout. A layout whose letter keys type Cyrillic or Greek
is marked by itself; `non-latin` or `latin` says so outright.

**based-on** starts from another layout: its keys, compositions and
caps choices, then the file's own key lines replace whole keys. A chain
may be eight long; a loop is refused.

The parser (`Sys.KeyboardLayoutFormat`) and the table builder
(`Sys.KeyboardLayoutTables`) are pure Pascal over the ABI records, run
on the host too (`make keyboard-layout-test`), and say which line is
wrong: `de.layout line 3: there is no key named ZZ01`.

### The layouts there are, and where they come from

us, us-intl (US with dead keys), dvorak, colemak, uk, de, de-ch, fr-ch,
fr, be, fr-ca, es, latam, it, pt, br (ABNT2), nl, se, no, dk, fi, is,
pl, cz, sk, hu, si, hr, tr, ee, lv, lt, ru, ua, gr and jp (the 106-key
keyboard's Latin layout). `keyboard list` lists them.

They are translated from xkeyboard-config (`/usr/share/X11/xkb/symbols`,
with `keysymdef.h` for the names of characters) by
`scripts/xkb-layouts.py`, which follows each layout's `include`s,
leaves out group switches, level-3 choosers and keypad variants, and
writes each file with a notice of where it came from.
xkeyboard-config's permission notices (MIT-style) are copied beside the
files as `LICENSE.xkeyboard-config` and ship with them. Dead keys the
tables cannot hold (dead-belowdot, dead-hook, Greek's dead-iota and so
on) are left out, and the script says how many. To add a layout: add it
to the script's list (name, xkb symbols file and variant, description)
and run it again, or write a file by hand and check it with
`keyboard check FILE`.

## In the kernel

`Abi.KeyboardLayouts.inc` (in `Abi.SystemCalls`) has the table a layout
becomes: `TAbiKeyboardLayoutTable`, a name and description, 128 keys of
four levels (code points, `KeyDeadFlag` on a dead key's accent) with
Caps Lock flags (`KeyFlagCapsLock`, `KeyFlagCapsLockAltGr`), a flag for
non-Latin layouts and up to 640 compositions (accent, base, composed).

`Drivers.KeyboardLayouts` keeps eight slots
(`MaximumKeyboardLayoutSlots`) and the built-in US table:

* `CallLoadKeyboardLayout(Slot, Table)` (332, root only) puts a table
  into a slot (nil empties it). The kernel checks the table's counts and
  name, copies it into a spare table and only then points the slot at
  it, so a key typed meanwhile sees one whole layout or the other.
* `CallSetKeyboardSettings` makes the layout of that name active and
  sets the switching keys (`SwitchKeys`: `KeyboardSwitchNone`,
  `AltShift`, `ControlShift`, `SuperSpace`) with the key repeat.
  `CallGetKeyboardSettings` says what is active, in which slot, and the
  switching keys.
* `CallDescribeKeyboardLayout(Index)` describes slot Index;
  `CallDescribeKeyCharacter(Code, Level)` what a key types at a level in
  the active layout (levels 0-3).

With no slot loaded, slot 0 is the built-in US layout.

**Switching.** The switching keys go on to the next loaded slot, for
every keyboard. Super+Space switches as Space goes down (and the Space
types nothing). Alt+Shift and Ctrl+Shift switch when one of the two is
let go with no other key pressed meanwhile, so Alt+Shift+Tab and
Ctrl+Shift+a letter stay shortcuts. A switch drops a waiting dead key
and is an input event (`InputEventKeyboardLayout`, its Code the slot
now active), which the display server passes to the shell. The layout
lock is taken above every device level, as the switch happens in a
keyboard's interrupt.

USB keyboards' extra keys reach the tables under the PS/2 scan codes of
the same keys (the keypad comma 7Eh, International1 73h, International3
7Dh).

## In userland

* `Sys.KeyboardLayoutFiles` (libsystem): the files (list, read,
  description, `CheckKeyboardLayoutFile` for one elsewhere) and loading
  a slot.
* `Sys.Keyboard` (libsystem): `TKeyboardSettings` (Layout, Layouts,
  SwitchKeys, RepeatDelay, RepeatRate); `SetKeyboardSettings` reads the
  switch list's files, loads them into slots 0.., empties the rest and
  makes Layout active (root only); `GetKeyboardSettings` reads them back
  from the kernel.
* `Configuration.KeyboardSettings` (libconfiguration): the settings in
  the group `Keyboard`, a user's over the system's:

  | Setting | Meaning |
  |---------|---------|
  | `Keyboard/Layout` | the layout typed with first (`de`) |
  | `Keyboard/Layouts` | the layouts to switch between (`["de", "us"]`), Layout among them |
  | `Keyboard/SwitchKeys` | `alt-shift` (the default), `ctrl-shift`, `super-space` or `none` |
  | `Keyboard/RepeatDelay` | milliseconds before a held key repeats (250-1000) |
  | `Keyboard/RepeatRate` | repeats a second (2-30) |

  Missing ones are the machine's: the layout the kernel option
  `keymap=LAYOUT` names (if there is such a file), else US.

**Who applies them.** The system settings service gives the kernel the
system's at start (`SystemSettings.Remembered`; only when some are kept
or `keymap=` is given, otherwise the built-in US stays): that is what
the text console types with and what the login window has. The display
server starts with the system's too; the session manager gives it a
user's at login and the system's after the session
(`Windowing.KeyboardSettings`, the protocol's text being
`LAYOUT;LAYOUTS;SWITCH-KEYS`). A program at the screen changes them
through the display server (it is root); without one only root may.

**For the installer** (`Configuration.KeyboardSettings`):

* `WriteKeyboardSettingsToRoot(Root, Settings)` keeps them as the
  system's of the system being installed
  (`ROOT/etc/settings/Keyboard.settings`).
* `ApplyKeyboardSettingsNow(Settings, Problem)` gives the running
  system's kernel the layout chosen at once (root; the live installer
  runs as root), so what is typed next is typed with it.
* `ListKeyboardLayoutFiles` (Sys.KeyboardLayoutFiles) for the list to
  choose from, `IsKnownLayout` to check a scripted choice.

libinstallation uses them so ([Installer](installer.md)): the
keyboard page lists the layout files and applies the one chosen at
once for its test field; a plan's layouts are one name or a list (the
answer `keyboard = de,us`: the first typed with, the rest switched
to; checked with `IsKnownLayout`), kept as the new system's settings
by `Installation.SystemSettings` (`RememberKeyboardSettings` in the
same settings store as its other system settings), and given to the
running system at once by the first-boot setup. The installed system
needs no `keymap=` option: the system settings service applies the
kept layouts to the console at every start and the display server
takes them for the login window.

## The keyboard command, the Control Panel and the taskbar

```
keyboard                                show what there is now
keyboard list                           every layout file: "de German"
keyboard set de,us [--switch alt-shift] [--delay MS] [--rate N] [--remember | --system]
keyboard key CODE                       what scan code CODE types at the four levels
keyboard test                           shows each character of the lines typed
keyboard check FILE...                  reads layout files and says what is wrong
```

`keyboard` prints `layout de, layouts de,us, switch alt-shift, repeat
delay 500, rate 11`. `--remember` keeps the settings in the user's
settings, `--system` in the system's. The older `keyboardsettings`
(layout and repeat, `-l`, `-k`) stays.

The Control Panel's Keyboard page lists every layout with a box to find
them by name or description; the chosen row is the layout typed with,
the checked ones are switched to, and a choice of switching keys sits
below with the repeat and a box to try them in.

The desktop shell's notification area shows the active layout's short
name on a badge ("DE"; "CH" for de-ch) while there is more than one to
switch between, its description in the tooltip; a click goes on to the
next (`Desktop.KeyboardIndicator`). It looks at the kernel every second
and when the server says the switching keys moved.

## Tests

* `make keyboard-layout-test` (host, in `make test`): every layout file
  parses, names itself, carries its licence notice, resolves with every
  composition kept and has its letters under Caps Lock; chosen keys of
  US, German, French, UK, US-international, Spanish, Italian,
  Portuguese, Brazilian, the Nordic, Swiss, Dvorak, Colemak, Russian,
  Greek, Japanese, Polish and Turkish layouts type what they should
  through a model of the kernel's translation (levels, Caps Lock, dead
  keys); the parser's refusals; based-on.
* The kernel's self-test (`[selftest] keyboard layouts`): a loaded
  table's dead keys, AltGr levels, Ctrl-C, Alt+Shift switching and
  Alt+Shift+Tab not switching, then the built-in US again.
* `make keyboard-layout-qemu-test` (scripts/test-keyboard-layouts.py,
  in `make test`): boots with `keymap=de` in text mode, types German
  through QEMU's PS/2 keyboard (yzäöüß, AltGr+Q's @, dead acute and
  Space), `keyboard set de,ru` and Alt+Shift to Russian (Cyrillic,
  Ctrl+C still interrupts) and back, `keyboard list/key/check`.
* The session test (scripts/test-session.py) chooses German on the Control Panel's page (found
  with its find box) and types with it there and in a terminal.
