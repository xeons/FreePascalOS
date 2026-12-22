# Services, settings and executables

<!-- summary: Startup, services and sessions, time sync, time zones, settings, handles, paths, program folders, executables and shared libraries -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

## Startup, services and sessions

**Boot modes.** Without `init=`, the first program is the service
manager (`servicemanager`, units in `userland/system/servicemanager`). It
reads the boot mode from the kernel's command line (`CallGetKernelOptions`,
`Sys.KernelOptions`: anyone may read it): `mode=text`, `mode=graphical`
(the default) or `mode=report` (the hardware report, then power off: see
"Trying drivers on a real PC"). Each service lists the modes it belongs to:

| Service | Modes | What it is |
|---|---|---|
| `console` | text | `login -a` on the console (the screen and the serial port) |
| `serialconsole` | graphical | `login` on the console, which is only the serial port while the display server has the screen and the keyboards: a text console for debugging |
| `displayserver` | graphical | the display server; ready once its port takes clients |
| `session` | graphical | the session manager (needs `displayserver`) |
| `logservice` | text, graphical | the log service: the kernel's log, the services' output and what programs log, kept in channels (see "Logging") |
| `systemsettings` | text, graphical | the system settings service: the machine's remembered settings at start, root's changes for the users who may |
| `network` | text, graphical | the network service: the interfaces' addresses (static or DHCP), routes, DNS servers and host name, kept as Network.settings says (see "Networking") |
| `sshd` | text, graphical | the SSH server on port 22 (see "The SSH server") |
| `timesync` | text, graphical | the SNTP client, on by default (see "Time synchronization"; needs `network` and `systemsettings`) |
| `hwreport` | report | `hwreport --power-off` on the console: the hardware report onto the boot volume, then power off |

**Service definitions** are `/etc/services/NAME.service` (installed from
`userland/data/etc/services`), lines of `key = value` (`Services.Definitions`):
`description`, `program` (required), `arguments` (double quotes keep
spaces), `user` (root), `needs` (services that must be running and
ready first), `modes`, `restart` (`never`, `on-failure`, `always`),
`restart-limit` (restarts in a row before it is left failed; 0: none),
`restart-delay` and `ready-timeout` (seconds, fractions allowed),
`ready` (`started`, or `notify`: once it says so), `stop-timeout`
(seconds a stopped service has to end once asked; 5) and `console` (`yes`:
the console as its standard handles and its foreground; otherwise its
output goes into two pipes, whose text the manager adds to
`/var/log/NAME.log` and hands to the log service a line at a time, and
its input is `/dev/null`; see "Logging"). A wrong
line is reported with its number and the service never starts, nor does
one that needs a missing service, one that needs one that cannot start,
or one whose needs go round in a circle (`Services.Catalog`).
`servicemanager --check` prints the definitions read, their problems
and the start order of a mode.

**Starting.** The services of the boot mode are wanted, and with them
everything they need (in any mode). A wanted service starts as soon as
every service it needs is running and ready, so independent ones start
together (`Services.Supervisor`). Each runs as its user, in a session of
its own (below), in `/`, with PATH, HOME, USER, LOGNAME, SHELL, TERM and
`SERVICE_NAME`, `SERVICE_PORT` (`Services.Launch`). With `ready =
notify` it is "starting" until it tells the manager it is ready
(`NotifyServiceReady` in `Sys.ServiceControl`, or `service ready` from a
script): a request on the manager's port that is accepted only from a
process of the service's own session (the kernel says who connected).
The display server tells it once its port exists, so the session never
starts before it can connect. A service not ready within its
`ready-timeout` is ended, which counts as a failure.

**Restarts.** When a service's program ends, the rest of its session is
ended too, and its policy decides: started again after `restart-delay`
("restarting"), up to `restart-limit` times in a row (a run of half a
minute starts the count again), then "failed"; or "stopped". Every
start writes a line into the service's log, and the manager's own
lines (started, ready, ended, given up, stopped) go to the console,
`/var/log/servicemanager.log` and the log (source `servicemanager`).

**The `service` command** talks to the manager's port `servicemanager`
(`Sys.ServiceControl`: a `TServiceRequest`, answered with the status of
the services concerned): `service list`, `service status NAME`, and,
for root only (`CallGetChannelPeer`), `service start|stop|restart NAME`.
Starting wants the service and what it needs; stopping asks every
program of its session to end (reason "service stop"; a program that
does not take the request ends at once, one that does may tidy up) and
ends the session outright if the service's program still runs after
its `stop-timeout` ("did not stop in time"); when the service's program
ends, what is left of its session goes with it. Restarting stops it and
starts it again once it has ended. A manager asked to end itself stops
every service in order, as at a shutdown, and ends.

**Shutting down.** The manager, as the first program, takes the
kernel's shutdown event (`CallWatchShutdown`, root only, one process at a
time). Whatever starts a shutdown - the power button, `poweroff` and
`reboot`, the debug shell, the desktop's Shut down - the kernel signals
the event and waits up to 30 seconds for the manager to end. The
manager stops every service that no running service needs, waits for
them to end, and repeats (`Services.Shutdown`): the reverse of the
start order, services that do not depend on each other together (the
session and the serial console, then the display server), each asked
to end as `service stop` asks (reason "shutdown"). The session manager
takes the request and logs the user off first (below), so the user's
programs get to save; its `stop-timeout` (12 seconds) is longer than
the time it gives them. Then the manager ends, and the kernel asks
whatever is left to end, ends it, writes the disks out and powers off.

**Sessions.** Every process belongs to a session, inherited from its
parent; `ProcessNewSession` in `TAbiProcessCreation` makes the new
process lead a new one, whose id is its process id (`SessionId` in the
process list). `CallTerminateSession` asks every process of a session
(that the caller may end) to end at once; `CallRequestEnd` with
`EndTargetSession` asks them first. A service's session holds what it
started; a user's session on the screen holds the desktop and every
program started from it, the shells in its terminals included.

**Logging in.** `login` (root only) asks for a user name and a password
on its standard input (no echo on a terminal), up to three times, and
starts the user's shell (or `-e PROGRAM`) as the user (`Util.Logins`:
the ids, the supplementary groups from `/etc/group`, a fresh
environment, the home directory); on a terminal the shell is
interactive and has the foreground, and login waits for it while
ignoring Ctrl-C. `-f USER` logs a user in without a password; `-a`
logs in the user the kernel option `autologin=` names, which the text
mode's console service uses (every console login is then automatic).

**The graphical session.** The session manager (`sessionmanager`,
units in `userland/system/sessionmanager`, root) connects to the display
server and shows the login window (`Session.LoginWindow`: a user name, a
password box that shows dots - `TEditBox.HidesText` in libcontrols - and
OK). Right ones start `/bin/desktop` as the user, in a new session
(`Session.UserSession`). Log off asks every program of the user's
session to end (reason "log off"): programs with windows close them as
if their user had (Notepad asks whether to save), the desktop ends;
whatever still runs after 8 seconds is ended outright. The session is
over once none of its programs runs (watched every 100 ms); then the
login window comes back. A desktop that ends by itself leads to the
same: the rest is asked, then ended. Asked to end itself (its service
stopped, the shutdown), the session manager ends the user's session the
same way (telling the programs "shutdown", or "log off") and then ends.
`autologin=USER` logs USER in
without the window for the first session of a boot. The session
manager serves the port `session` (`Windowing.Sessions`,
`Session.Requests`), listened to only from the session's user or root:
log off (it answers, then ends the session as above), lock (with a user
logged in), shut down and restart (it calls `CallShutdown`, which a user
may not) and suspend (`CallSuspend`, likewise; `Session.Suspend`).

**Locking.** The session manager locks the user's session
(`Session.ScreenLock`) when the desktop asks (the Start menu's Lock,
Super+L, Ctrl+Alt+L), after the minutes without input the user's
settings name (`ScreenLock/AfterMinutes`, 0 - never - by default; the
display server's idle time is asked every 5 seconds), and before
suspending when `ScreenLock/OnResume` (true by default) says so
(`Windowing.LockSettings`; the Control Panel's Screen Lock page). It
asks the display server for the lock first, then shows the lock screen
(`Session.LockWindow`): a window without a frame over the first
display, a night sky with the clock (looked at every second), the
date, the user's name and a password box with Unlock. The password is
typed into a `TPasswordBox` (libcontrols, `Controls.PasswordBox`: the
characters in one buffer of its own, overwritten as they leave it and
before it is freed, never a string; the login window uses it too) and
checked from that buffer against `/etc/shadow` as at login
(`PasswordIsRight`). A wrong one empties the box, which stays disabled
for 1.5 seconds before the refusal shows, so passwords cannot be tried
quickly. The right one hides the lock screen and unlocks the server,
which gives the keyboard back to the window that had it. When the
session ends while locked (the power button, a desktop that crashed)
the screen is unlocked for the login window. Suspending locks first
(when wanted) and asks the kernel half a second later, once the lock
screen shows; after waking it has the display server draw every display
again, and the desktop's clock catches up by itself. Its output, with the
desktop's (the desktop inherits it), is in `/var/log/session.log`:
`session: login window shown`, the places of the window's boxes, `login
refused for NAME`, `NAME logged in (session N)`, `logging off NAME`,
`asking session N to end (REASON)`, `C programs of session N did not
end in time: ending them`, `session of NAME ended (status S)`, `asked
to end (REASON)`, `screen locked (asked|idle|suspend)` with the places
of the lock screen's box and button (`lock-password`, `lock-unlock`),
`lock clock HH:MM`, `unlock refused for NAME`, `lock password refused`
(when the refusal shows), `screen unlocked by NAME`, `suspending`,
`resumed`.

**The system settings service.** `systemsettings` (units in
`userland/system/systemsettings`, root) makes the changes to the machine that
only root may make, for the users who may ask for them, and keeps what
is to last in the system's settings (`SystemSettings.Remembered`). At
start it gives the kernel the remembered time zone (`Time/Zone`), each
sound output's volume and mute and the default output (`Sound/...`);
then it serves the port `systemsettings` (`Sys.SystemSettings` has the
protocol: one `TSystemSettingsRequest` answered by one
`TSystemSettingsReply`): the time zone, the clock, a volume, the
default output, adding and removing a user, a password, a full name, a
user's groups, the network's settings, the theme and accent, the power
profile and the processors' speed range (kept as `Power/...` and given
to the kernel at start), a processor taken offline or back, scheduling
groups made, changed, removed and joined, a real-time policy for any
thread, a kernel option of the next boots in the boot volume's options
file (`isolcpus`, `realtimelimit`: `SystemSettings.Processors`), and
asking whether a password is an administrator's.
Who may (`SystemSettings.Authorization`) is decided by who connected
(the kernel says, `CallGetChannelPeer`) and the password the request
carries: root asks for anything without one; anyone may set the sound,
the theme, the power profile, the brightness, the battery's charge
limit and the lid's action (`SystemSettings.Platform`,
docs/architecture/laptop-platform.md);
a user may change their own password and full name with their own
password; everything else needs an administrator's password - root's,
or the caller's own when they are in `wheel`, as sudo asks. A wrong
password is answered (`ErrorAccessDenied`) after a pause of 1.5 seconds,
so passwords cannot be tried quickly. One program, small and checked,
holds every privileged change and checks every caller the same way,
rather than set-user-ID helpers each doing so; the Control Panel and the
tools (`timezone`, `date -s`, `mixer -r`, through `Util.SystemRequests`,
which asks for the password on the terminal) all ask it. It holds
nothing to tidy up (each change is written as it is made), so a stop
ends it at once. Its log, `/var/log/systemsettings.log`, has a line for
each change and each refusal, never a password.

**Tests.** coretest runs `servicetest`: `servicemanager --check` on good
and wrong definitions and on needs across modes (the order), then a
second manager (its own directory, logs and port; only the first
program watches for shutdowns) with services that become ready late,
need each other, fail every time (left failed after two restarts, three
starts in the log), log a line and end, are not ready in time, run as
the ordinary user, or wait to be started; then `service` list, status,
start, stop, restart, refusals for an ordinary user and for readiness
from outside a service, a stop ending a service's whole session, a
service that takes the stop request tidying up (it writes the reason
into a file) and ending by itself, one that ignores it ended after its
one-second `stop-timeout`, and the second manager asked to end stopping
its services and ending.
coretest also runs `login` with a right and a wrong password through a
pipe, `-f`, the user's environment and groups, and refuses it to a
user. The input test boots in text mode with `autologin=root`. The
session test (`scripts/test-session.py`, run by `make test`) boots the
default graphical mode with `autologin=user` and checks, without
typing, that the display server and the session start in order and
the desktop comes up as the user (the taskbar and wallpaper in a screen
dump, its lines in the log, read from a root shell on the serial
console after a wrong and a right password); then Log off brings the
login window back - Notepad, started from the Start menu with text
typed into it, asks whether to save, and the test answers No - which
refuses a wrong password and starts the desktop again with the right
one; and Shut down on the Start menu, with Notepad holding unsaved text
again and nobody answering, stops the services in order (the session
manager ends Notepad once its time is up, within the session's
stop-timeout) and powers off (QEMU exits). Before logging off it locks
the screen with Ctrl+Alt+L, Notepad active behind it: a screen dump
shows only the lock screen; keys typed, a click on the Start button
and Ctrl+Shift+Escape reach nothing (Notepad prints no caret move, the
Start menu does not open, the task manager's key is not heard); a
wrong password is refused after the pause and the right one unlocks
(the taskbar back); Super+L and the Start menu's Lock lock it again;
then Alt+F4 closes Notepad at once, having had the keyboard back and
none of the keys typed while locked. Then Sleep on the Start menu's power menu
locks the screen, the machine sleeps (QEMU says so) and wakes
(`system_wakeup`) with the lock screen showing; the password unlocks
it and the desktop and its clock are back. The input test checks that
`kill` makes Notepad close its window and end by itself (status 0).

## Time synchronization

`timesync` (units in `userland/system/timesync`, the `timesync` service, which
needs `network` and `systemsettings`, so the battery backed clock's
offset is known before it steps the clock) keeps the wall clock to
time servers over SNTP (RFC 4330). It is on by default, as on other
systems: a clock left to the battery backed clock drifts, or reads
hours wrong when that clock keeps local time, and TLS then takes
certificates and stapled OCSP answers for not yet valid or expired.
With `TimeSync/Enabled` false in `/etc/settings/TimeSync.settings` it
logs so and ends (it stays stopped); the Control Panel's Date and Time
page ("Set the time automatically") and `timezone --sync on|off` set
it through the system settings service, which starts or stops the
service at once (`SystemRequestSetTimeSync`). Otherwise it asks the servers of `TimeSync/Servers`
(`["pool.ntp.org"]`: names, addresses or `host:port`) in turn, four
requests each (`TimeSync.Exchange`: UDP to port 123, each timed with
the nanosecond wall clock), and believes the answer with the shortest
round trip (`TimeSync.Packets` checks that it is a server's answer to
that request, refuses a kiss of death and an unsynchronized server,
and works out offset and delay). The first correction steps the clock
(`CallAdjustWallClock`, which writes the battery backed clock too);
later ones slew it unless they are beyond
`StepThresholdMilliseconds` (128); under 1 ms nothing is done
(`TimeSync.Corrections`). It polls every `MinimumPollSeconds` (64) at
first, doubling up to `MaximumPollSeconds` (1024) while no step is
needed; until the first answer a failed poll is tried again after 2 s,
then twice as long each time up to `MinimumPollSeconds`, since the
network may still be getting its address. Nothing waits for it: the
service manager starts it once the network service is ready, and the
boot, the session and every other service go on without it; without
a network, DNS or an answering server it only keeps asking, quietly.
The settings are read again before every poll. Its log
is `/var/log/timesync.log`: the first answer (offset, delay, stratum),
each step with its size (seconds from a second on: `stepped the clock
by 21600.012 s`; the kernel's log has its own line) and each slew; a
server that cannot be asked is said once (`no answer from ...`, `...:
not found`), not again at every poll until it answers (`answering
again`) or fails another way. `timesync --once [SERVER] [--dry-run]` polls
once by hand. A step moves only the wall clock: sleeps, timeouts and
the uptime run on the uptime clock and do not jump; timers due at a
date (timer descriptors, POSIX timers on the real time clock) are
worked out again by the kernel's step routines; file times, log
records and TLS checks read the wall clock and simply see the right
time from then on. `make sntp-test` (`tools/SntpTest`) checks the packets and
corrections on the host and asks a small SNTP server
(`sntp-server.py` on 127.0.0.1, its clock 1234.5 s ahead, and a second
port that answers with a kiss of death) over UDP.

## Time zones

The kernel keeps UTC (the wall clock, file times); people read local
time. **The database** (`Sys.TimeZones` in libsystem) is the IANA tz
database (public domain) on the system disk in `/usr/share/zoneinfo`
(`$TZDIR` when set): `tzdata.zi` (every zone with its whole history,
every link, the old names of the "backward" file such as
`Asia/Calcutta` and `Africa/Asmera` included), `zone.tab` and
`zone1970.tab` (each country's zones), `iso3166.tab` and the licence.
The build takes them from the build machine's copy (`TIME_ZONE_SOURCE`,
by default `$TZDIR` or `/usr/share/zoneinfo`) into
`build/ARCH/user/zoneinfo`, which `scripts/make-system-disk.sh` copies
to the disk; a build machine without `tzdata.zi` gets a warning.

A process reads the database once, when first asked, and keeps it for
its life, shared by its threads (`Sys.ZoneRules`: zic's input, words
shortened as zic allows). A zone's moments of change are worked out
the first time it is used, the way zic does it (`Sys.ZoneTransitions`):
era by era and year by year the rules of the era's set take effect in
the order of their moments, each worked out with the offset and
daylight saving in force before it (wall clock, standard or universal
times), an era starting with the offset its rules last set, and
moments that change nothing dropped. The table runs to the year after
the last one the last era's rules name; later moments, up to the year
275760 and past, come from the rules that run on for ever, worked out
for the years around the moment asked about. A local time is turned
back into a moment by trying the offsets a day before and after: the
hour that comes twice is taken the first time, the hour skipped reads
as if the offset before it went on. `ZoneOffsetAt` gives the offset,
abbreviation and daylight flag at a moment, `NextZoneOffsetChange` and
`PreviousZoneOffsetChange` the changes around one;
`TimeZoneCount`/`TimeZoneAt` list the zones to choose from (zone.tab's
and UTC, west to east by today's standard time) and
`TimeZoneNameCount`/`TimeZoneNameAt` every name, links too, each
knowing its zone. Without the files a built-in table
(`Sys.ZoneFallback`, in tzdata.zi's own form) of 66 common zones with
today's European, North American, Australian and New Zealand rules for
every year since 1970 stands in. libjavascript's Temporal and Intl take
their zones from here on FreePascalOS (`Js.SystemClock`), so a process
parses the database once. `make time-zone-test` (`tools/TimeZoneTest`)
builds the units for the host and compares every zone and link with
what zic compiled on the build machine (its TZif files) from 1800 to
2037, then later moments, the changes found forwards and backwards,
local times and the built-in table.

**The system's zone** is a name the kernel keeps (`CallGetTimeZone`,
anyone; `CallSetTimeZone`, root; "UTC" at boot), as other systems keep
their zone with the clock: every program finds it with one call, and a
change reaches them all at once. The system settings service gives the
kernel the remembered one (`Time/Zone`) at start and changes it for
administrators (`timezone ZONE`, the Control Panel). **Local times**
(`Sys.LocalTime`): `DecodeLocalTime` gives a moment's wall clock
reading, offset and abbreviation in the zone the program shows times in
- the environment variable `TZ` if it names a zone (`TZ=Asia/Tokyo
date`; an unknown name is UTC), else the system's. `date` (local by
default, `-u` for UTC, `%Z` and `%z`), `ls -l`, `stat`, Notepad's
Time/Date, the taskbar clock and the file manager show local times;
`date -d`, `touch -d` and `-t` read them (`Util.Dates`: a date or clock
time is local unless it ends in UTC or Z).

**Setting the clock.** `CallSetWallClock` (root) sets the wall clock and
writes the battery backed clock (`WriteRealTimeClock`: the clock held
still with status register B's SET bit while its registers are
written, in its own BCD or binary, 12 or 24 hour format), which holds
UTC unless it keeps local time (below). `date -s DATE` and the Control Panel ask the system settings
service for it. `timezone` prints the system's zone, `-l` lists the
database with each zone's offset now. coretest checks offsets and
abbreviations on both sides of each rule's changes (Berlin, New York,
Sydney both ways, Auckland), half and quarter hour zones, a local time
read back, the system's zone used by `date`, `touch` and `ls -l`,
refusals for a wrong password, and the clock set by root.

**The hardware clock in local time.** Linux and macOS keep the battery
backed clock in UTC, as FreePascalOS does by default; Windows keeps it
in local time, so on a machine that starts Windows too the clock read
as UTC is off by the zone's offset (6 hours in Chicago's winter). The
system's setting `Time/HardwareClockLocalTime` (false by default) says
the clock keeps the system zone's local time: the Control Panel's
Date and Time page ("The hardware clock keeps local time (for dual
boot with Windows)") and `timezone --hardware-clock local|utc` set it
through the system settings service (`SystemRequestSetHardwareClockLocalTime`,
administrators); `timezone --clock` shows it and time synchronization.
The installer leaves it off and does not look for Windows on the disk:
a machine that starts Windows too gets it in the Control Panel.

The design: the kernel keeps only the clock's offset from UTC in
seconds (`CallHardwareClockOffset`, see the wall clock in
[clock-power-processors.md](clock-power-processors.md)) and adds it to
every write and every reading on resume; the zones' rules stay in
userland, where the database is. The kernel reads the clock at start as
UTC; when the setting is on, the first service manager, right after
the mounts and before it starts any service (`Services.Clock`), gives
it the offset the reading was in (`Sys.HardwareClock`,
`Sys.HardwareClockZone`): the reading turned from local time into the
moment it shows in the kept zone (in the hour that comes twice when
clocks go back, the first; a clock in local time cannot tell them
apart), and the kernel moves the wall clock by the difference, once,
before the log service, the network or the console read it. With the
setting off nothing is read, not even the zone database. The system
settings service does it again at its start in any case
(`SystemSettings.Clock`: it finds the offset given, or gives 0), before
timesync, which needs it. Changing the setting gives the offset the same way:
while the clock is still the reading it moves; once it was set (by
timesync or by hand) it is right, and the battery backed clock is
written in the new offset instead. The service then keeps the offset
current: it wakes at the zone's next change of offset (and at least
hourly, as its waits do not count time asleep) and when the zone
changes, and gives the new offset from then on (`HardwareClockSet`),
which the kernel writes into the battery backed clock, as Windows
rewrites it when daylight saving begins or ends. A step by timesync,
`date -s` and the Control Panel write local time too, never UTC. `make
time-zone-test` checks the offsets from readings and moments, a start's
reading corrected and every half hour of a year read back in Chicago,
Sydney and Tokyo; `make time-sync-test` (`scripts/test-time-sync.py`)
boots with QEMU's clock in UTC and in local time (`-rtc base=utc`,
`base=localtime`) and checks the clock with the setting off and on,
across restarts, a step by timesync (an SNTP server of the script's on
the build machine, 3000 s ahead) written in local time, a server that
never answers said once in timesync's log, and that the boot waits for
none of it.

## Settings

Programs keep what they want to remember from one run to the next in
**settings** (libconfiguration), in two scopes:

| Scope | Where | Who | Modes |
|---|---|---|---|
| system | `/etc/settings/GROUP.settings` | read by everyone, written by root | files 0644, folder 0755 |
| user | `$HOME/.settings/GROUP.settings` | the user alone (root's home is `/`: `/.settings`) | files 0600, folder 0700 |

**Names.** A setting is a path of names: `GROUP/KEY` or
`GROUP/SECTION.../KEY` (`Notepad/WordWrap`, `Display/0/Scale`). The
group is a file of its own in each scope, usually one per program; the
names between it and the key are a section (sections nest). A name is
letters, digits, `_`, `-` and `.` (64 at most, not starting with `.` or
`-`), case-sensitive like file names (`Configuration.Names`).

**Files** are text, to be read and changed by hand
(`Configuration.Documents`):

    # Notepad's settings
    WordWrap = true
    Font = "DejaVu Sans Mono"

    [Window]
    Width = 640
    fixed Height = 480

Keys before the first `[SECTION]` header are the group's own. A value
is a string in double quotes (escapes `\"`, `\\`, `\n`, `\r`, `\t` and
`\xHH`; UTF-8 kept as it is), an integer (decimal or `0x` hexadecimal),
a boolean (`true`/`false`; `yes`/`no` and `on`/`off` are read too), a
list of strings (`["a", "b c"]`), or anything else as a bare string
(`/home/user/sky.bmp`), so hand-written files need no quotes; the
library always writes strings quoted, so `"true"` stays a string
(`Configuration.Values`). Comments take whole lines (`#` or `;`).
Changing a file changes only the lines it must: comments, order, blank
lines and lines that cannot be read survive. A broken line is ignored
when reading (`settings check` lists them), and keys under a broken
section header are not taken for the previous section's; a key that
appears twice is read from its first line. A file larger than 1 MiB is
taken for damaged: not read, and never written over.

**Layering** (`Configuration.Settings`): a program reads through a
`TSettings`, which looks in the user's scope, then the system's, then
gives the caller's default (`ReadString`, `ReadInteger`,
`ReadIntegerWithin`, `ReadBoolean`, `ReadList`, `Lookup` for the value
and its scope). A value of another kind than the one asked for counts as
none, so a hand-edited `Speed = fast` is not taken for a speed. A value
marked `fixed` in the system's scope wins over the user's (an
administrator deciding for everyone; `fixed` means nothing in a user's
file). Writes go to one scope, the user's unless told
(`WriteString`, ..., `WriteValue` with `Fixed`, `Delete` for a key, a
section or a whole group); they are seen by the program at once and
written by `Flush` (freeing the object flushes). `ListKeys` and
`ListSections` list both scopes (`''` lists the groups). Opening:
`OpenSettings` (the current user, from `HOME`, over the system's; the
system's alone without a home), `OpenSystemSettings`, and
`OpenSettingsOfHome` for root acting for a user
(`Configuration.Locations`). A `TSettings` is not thread-safe.

**Reading what is current** (`Configuration.Scopes`): a group is read
when first wanted and kept; every later read looks at the file's
version (node number, size and time: each write makes a new file, so
the node number changes) and reads it again if it changed, so a program
sees what anyone wrote last without being told.

**Writing safely** (`Configuration.FileStorage`): the new text goes to
`GROUP.settings.new` (its mode set before the text is written), which
is then renamed over `GROUP.settings`. Other programs see the old file
or the new one: a rename holds the volume's lock throughout. After a
crash: on ext3/ext4 the removal of the old file and the new name are
one journal transaction, committed after the new file's data reached
the disk (the commit flushes the disk first), so there is the old file
or the new one. On FAT, exFAT and ext2 the removal and the rename are
two steps, and a crash between them can leave only
`GROUP.settings.new`; it is complete (it was written before the rename
began), so the library reads it in place of the missing file, and the
next write puts things right. The system disk is ext4.

**Several writers.** A flush takes the scope's writers' lock, reads
the group's latest text, makes this program's changes to it and writes
the result, then gives the lock up. Two programs changing the same
group at once thus keep both changes; a failed write is not retried
(the changes are dropped and the group read again). The lock is an
exclusive advisory lock on the scope's folder (`ControlLockFile`, see
"File systems"), which needs write permission on the folder - that is,
permission to change those settings at all - so readers cannot hold
writers up. It goes with its handle, so a writer that crashes leaves no
stale lock. Readers take no lock. A group whose last key goes is
removed.

**Change notification.** Programs hear when settings change and apply
them at once, without restarting. A snapshot of a group
(`Configuration.Changes`) holds every key as a program sees it: the
value that wins and whether it is fixed. A settings watcher
(`Configuration.Watcher`, `TSettingsWatcher`) has a `TSettings` of its
own (`OpenSettingsWatcher`, `OpenSystemSettingsWatcher`,
`OpenSettingsWatcherOfHome`) and watches each scope's folder with a
file watch (`Sys.FileWatches`): two handles at most; while a user's
`.settings` folder does not exist yet its parent (the home) is watched
until it appears, and a folder removed is watched again. What the
watches report goes to a change tracker
(`Configuration.ChangeTracker`, no kernel needed, tested on the host):
`GROUP.settings` and `GROUP.settings.new` are a group's, so the burst a
safe write makes (the `.new` file created, written and renamed over
the old) marks the group once; a burst is waited out (60 ms without a
change, at most 300 ms after its first), then each marked group is
read again and its snapshot compared with the one before. `OnChanged`
gets the group and the keys that changed (`TSettingChange`: added,
removed or modified, old and new value and fixedness;
`DescribeSettingChange` writes `PATH = 5 (was 3)`). A rewrite that
changes nothing a program sees - the same values, a comment, a user's
value equal to the system's, a user's value under a fixed one - is
silent; a value the system fixes, or a fixed value going, counts.
Overflowed watches make every watched group be read again; without
watches at all the folders are looked at every 5 seconds.

Two ways to use a watcher: a service's own loop waits on its `Handles`
with its other handles for at most `WaitTime`, calls `HandleReady` with
one that was ready and `DeliverChanges` after every wait (the display
server and the network service); `WaitForChanges` blocks until a group
is reported or a time is up (`settings watch`). A window program calls
`SubscribeToSettings(GROUP, Handler)` (`Windowing.SettingsChanges`):
all of a program's subscriptions share one watcher of the user's
settings over the system's, which takes at most three of the message
loop's sixteen handle watches (the two folders and a timer of its own
that is due when a burst is over); `TLoopSettingsWatcher` puts any
other watcher into the loop (the session manager's). A program hears
its own writes too, so a handler applies what the settings say and
finds nothing to do. `TSettings.CheckForChanges` is still there for a
program that only wants to know which groups were rewritten.

Who follows what:

| Program | Settings followed | What happens |
|---|---|---|
| display server | system `Display/N/Mode`, `Display/N/Scale`, `Mouse/*`, `Keyboard/*` (`Server.LiveSettings`) | the display gets its mode and scale again (what it has already is left alone, so its own remembering changes nothing); each mouse and keyboard value it still has from the system's settings takes the new one, a value someone set since (a user's, from the session manager) stays |
| session manager | the logged-in user's `Mouse/*`, `Keyboard/*` over the system's; the system's after a session (`Session.UserSettings`) | gives them to the display server again (`user changed the mouse settings: speed 12, ...`) |
| desktop | `Desktop/ClockFormat`, `Desktop/Wallpaper`, the system's `Time` | the clock in its format at once (and its room on the taskbar), the wallpaper drawn again, the clock again for a new zone |
| terminal | `Terminal/FontFamily`, `Terminal/FontSize`, `Terminal/TextColor`, `Terminal/BackgroundColor` | new colours repaint; a new family or size keeps the rows and columns and the window follows (`terminal: settings: font 110, text #d0d0d0, background #203040`) |
| notepad | `Notepad/*` | word wrap, the status bar and the font as the settings say, if they differ from the window's |
| Control Panel | each page's group (`Display`, `Mouse`, `Keyboard`, `Sound`, `Time`, `Network`) | the page shown is loaded again unless the user changed something on it (`refreshed PAGE`); the Mouse and Keyboard pages show what the user's settings say (the session manager passes them on) |
| network service | system `Network` | read again and applied (`Network.settings changed`) |

**Who keeps what.**

| Program | Scope | Settings |
|---|---|---|
| display server | system | `Display/N/Mode`, `Display/N/Scale` when a change asks to be remembered (`displaymode -r`, `displayscale -r`); starts with the system's `Mouse/*` |
| mousesettings `-r`, session manager | user | `Mouse/Speed`, `Mouse/Acceleration`, `Mouse/LeftHanded`: the session manager gives the display server the user's at login and the system's after the session (`Session.UserSettings`) |
| notepad | user | `Notepad/WordWrap`, `Notepad/StatusBar`, `Notepad/Font/Family`, `Notepad/Font/Size`, `Notepad/Font/Bold`, `Notepad/PageSetup/*` (paper, source, orientation, margins, header, footer) |
| paint | user | `Paint/PageSetup/*`, `Paint/Print/Scale` (percent; 0: fit to one page), `Paint/Print/CenterAcross`, `Paint/Print/CenterDown`, besides its view and file settings |
| page setup and print dialogs (read) | user (system) | `Regional/Measurement` (`metric` or `us`: margins in millimetres or inches, A4 or Letter first), `Printing/DefaultPrinter` (the printer chosen first) |
| common dialogs | user | `FindDialog/PROGRAM/Find`, `FindDialog/PROGRAM/Replace` (what was searched for and put instead, 16 each), `ColorDialog/PROGRAM/CustomColors` (16 `rrggbb`) |
| terminal | user | `Terminal/Rows`, `Terminal/Columns` (its size when it closed), `Terminal/FontFamily` (a monospaced family by name; unset: the theme's), `Terminal/FontSize`, `Terminal/TextColor`, `Terminal/BackgroundColor` (`#RRGGBB`) |
| desktop | user | `Desktop/Wallpaper` (`-w`, kept for when images can be read), `Desktop/ClockFormat` (`24-hour` or `12-hour`) |
| Control Panel (writes), session manager (reads) | user | `ScreenLock/AfterMinutes` (0: never), `ScreenLock/OnResume` (`Windowing.LockSettings`) |
| files | user | `Files/View`, `Files/SortColumn`, `Files/SortAscending`, `Files/ShowHidden` (as chosen), `Files/Window/*` and `Files/PlacesWidth` (when it closes), `Files/ProgressDelay` |
| keyboardsettings `-r`, Control Panel, session manager, display server | user (system: what the login window has) | `Keyboard/Layout`, `Keyboard/RepeatDelay`, `Keyboard/RepeatRate` (`Windowing.KeyboardSettings`), given to the display server as the mouse's are |
| every window program (read once, when it first needs a caret) | user (system) | `Keyboard/CaretBlinkTime`: milliseconds the caret is shown, then hidden (100 to 5000; 0: no blinking; 530 when missing; `Windowing.CaretSettings`) |
| system settings service | system | `Time/Zone`; `Sound/N/Volume`, `Sound/N/Muted`, `Sound/DefaultOutput`, `Power/Profile`, `Power/MinimumLevel`, `Power/MaximumLevel`, `FileSystems/NAME/AllowWrite` (writing a format read-only by default, NTFS; see "Formats read-only by default" in file-systems.md), given to the kernel at start; `Network/Interfaces/NAME/*`, `Network/DnsServers`, `Network/SearchDomain` for an administrator (the network service applies them) |
| network service (reads; the Control Panel writes through the system settings service) | system | `Network/HostName`, `Network/DnsServers`, `Network/SearchDomain`, `Network/Interfaces/NAME/Method`, `.../Address`, `.../Gateway`, `.../Up`, applied as soon as the file changes |

A display's mode and scale are the machine's (the screen in front of
it, whoever logs in), so the display server, which runs as root, keeps
them in the system's settings itself. How the pointer moves is a matter
of taste, so the mouse's settings are the user's: written by the user's
own programs, applied by the session manager, which knows who sits at
the screen.

**The `settings` tool**: `settings get [-s|-u] PATH`, `settings set
[-s [-f]] [-t string|integer|boolean|list] PATH VALUE...`, `settings
delete [-s] PATH`, `settings list [-s|-u] [PATH]`, `settings check
[-s|-u] GROUP` and `settings watch [-s|-u] [-n COUNT] [-T SECONDS]
GROUP...`, which prints `watching GROUP...` and then a line for every
key that changes (`Test/A = fixed 5 (was 1)`), until COUNT keys
changed, SECONDS passed (status 1 if COUNT was not reached) or it is
killed. Without `-s` or `-u` it shows what programs see and
changes the user's; `-s` is the system's (only root may change them),
`-f` makes a system value fixed.

**Tests.** `make settings-test` checks names, values and escaping,
files (changes keeping comments and broken lines, damaged and binary
files), scopes over a storage in memory (changes seen before a flush,
two writers keeping both changes, others' changes noticed, an unreadable
group not written over), layering (user over system over default,
fixed values, values of the wrong kind), change notification
(`SettingsTest.Changes`: snapshots compared - keys added, removed and
changed, a value becoming fixed, comments and the other scope's equal
value not counting; the tracker told of file changes as the watches
tell them: a safe write's files heard as one change, bursts coalesced
but not waited out for ever, rewrites that change nothing silent,
other files and groups ignored, a group removed), and the network's settings
and state files (`SettingsTest.Network`: reading and writing
`Network.settings`, every check the system settings service makes, the
address and prefix boxes, a state file). coretest runs `settingstest`
(the locks: shared and exclusive, refused without waiting, a program
waiting until a lock is given up, a waiting program ended, a lock given
up by a program that ends; the files' and folder's modes, no file left
half-written, a crash's `.new` file read back, a damaged file, and three
programs writing 25 keys each into one group at once, every change
kept) and the `settings` tool: both scopes, a fixed value, an ordinary
user refused the system's settings but writing their own (0700 and
0600), unable to read root's, a damaged file; and `settings watch`
printing the changes another command makes (a comment and a system
value under the user's printing nothing, a value fixed and unfixed by
the system), for a user whose settings folder does not exist yet too.
The input test keeps a
mode and a scale with `-r` and checks the next display server gives
them back (and the displays' own once deleted), and checks Notepad's
word wrap and the terminal's size survive a restart, and that a
terminal's background colour set with `settings set` repaints the
running terminal (and deleting it brings its own back); the session
test sets the user's clock format to 12 hours and a mouse speed with
the settings tool and sees the running desktop's clock and the display
server follow; it also
keeps a user's mouse speed with `mousesettings -r` and checks the
session manager gives the system's back after Log off and the user's at
the next login.

## Handles

A process has a table of handles, each naming a referenced object and
its kind: file, console (the console or a pseudo-terminal), pipe read end, pipe write end, process, thread,
watch, socket, the null device, or an event descriptor (event counter, timer descriptor, signal
descriptor, event poll, watch group; see "Event descriptors (260-269)"). Handles 0-2 are standard input, output and error.
Every object counts the handles naming it, in every process and in
messages on their way (`HandleCount` in its header, kept by
`NoteHandleOpened`/`NoteHandleClosed`), so the event polls watching it
let go of it when the last one closes.
The table (`Processes.Handles`) has two levels: a fixed directory of
256 chunk pointers and chunks of 256 entries, allocated as handles
reach them and freed when the process ends; entries never move. A new
handle gets the lowest free number: a hint keeps the number below which
all are open and each chunk counts its open entries, so full chunks are
passed over whole. The process's handle limit (16384 by default, see
"Process limits") bounds the numbers; `CallWaitForHandles` still takes
at most 64. A program passes more than the standard handles to a
program it starts with `ProcessPassHandles` in `TAbiProcessCreation`'s
flags and the `PassedHandles`/`PassedHandleCount` fields that follow
(read only with the flag, so older programs' shorter record still
works): the new process gets them under the same numbers
(`Processes.HandlePassing`); thread handles are refused.
`DuplicateHandle` copies one onto another number, which is how the shell
redirects its own output for builtins. A pipe counts its open ends
separately from object references, so a reader sees end of file once the
last write end is closed, and a writer gets a broken pipe error once no
reader is left.

## Paths

Programs see a Unix style tree: `/` is the root of the system volume (the
one labelled `FPOSROOT`, or named by `root=`), and `/volumes/<name>`
leads to every mounted volume, also those of disks plugged in later
(and they leave it when unplugged); `/volumes/system` is always the
system volume. Volumes mounted at folders (`/tmp`, see "Mount points")
appear there as well. `/dev` holds the devices (see "The
I/O manager").
`Processes.Paths` normalizes a path against the current directory and
translates it to the kernel's namespace.

## Program folders

Graphical programs are not in `/bin` with the command line tools: each
is installed in a folder of its own under `/app`, named after the
program in lower case, holding its executable, a description of it
(`program.info`) and, if it has them, its own icons:

    /app/notepad/notepad          the executable
    /app/notepad/program.info     what it is (below)
    /app/notepad/icons/NAME.ico   its own icons (optional)

Installed so: `notepad`, `calculator`, `paint`, `terminal`, `files`,
`taskmanager`, `imageviewer`, `volumecontrol`, `controlpanel` (its
pages are part of it) and `controlgallery`.
System programs with windows (`displayserver`, `desktop`,
`sessionmanager`), the tests' window programs (`wintest`, `ownertest`,
`drawtest`) and command line tools, graphical settings included
(`displayscale`, `displaymode`, `mousesettings`, `keyboardsettings`,
`sysinfo`), stay in `/bin`.

`program.info` is a settings file (the format of "Settings":
`Configuration.Documents`, `Configuration.Values`) with one section:

    [Program]
    Name = Notepad                          the name shown
    Description = Write and edit plain text files
    Category = Accessories
    Icon = app-text-editor                  an icon name
    Executable = notepad                    the file in the folder
    Keywords = ["text", "editor", "write"]  optional
    Version = 1.0                           optional
    Hidden = false                          optional

Name, Category and Executable are required; the Executable is a file
name in the folder (no path). Category is one of Accessories, Games,
Graphics, Internet, Multimedia, Development, System and Settings (the
order the Start menu's All Programs shows them in, or by name). Icon defaults to `app-generic`;
the folder's `icons/ICON.ico` (one ICO file with the theme's sizes, 16
to 96 pixels) is used before the theme's `/usr/share/icons/ICON.ico`.
Keywords are a list (or one string split at `;` and `,`). `Hidden =
true` (or `NoMenu = true`) keeps a program, a helper or an applet,
out of the menu and off the desktop while it can still be started by
name. Keys and category names are read in any case; an unknown key or a
line that cannot be read is reported but not fatal; a missing or wrong
required key makes the folder no program.

Ported software's graphical programs have folders of the same kind
under `/usr/local/app` (ports install only under `/usr/local`): the
doomgeneric port installs `/usr/local/app/doom/program.info` beside
`doom`, a link to `/usr/local/bin/doom`. The desktop and Files list
both roots; a port's folder named like one of `/app`'s is left out (the
system's program keeps its name).

Reading them is libconfiguration's: `Configuration.ProgramInfo`
(`ParseProgramInfo`: the record, whether it is valid, the problems)
and `Configuration.ProgramFolders` (`DiscoverPrograms`: every folder
of a root whose description is valid and whose executable is there,
sorted by category, then name, the folders left out with why;
`DiscoverProgramsIn` over several roots, `DiscoverInstalledPrograms`
over `/app` and `/usr/local/app`; `ShownPrograms`, `FindProgramByExecutable`, `FindProgramByFolder`,
`ProgramExecutablePath`, `ProgramIconName`: the folder's icon file as a
full path, else the theme's name, which `Controls.IconFiles` both
takes). Neither uses anything but the runtime library, so both are
checked on the host (`make settings-test`, `SettingsTest.Programs`,
which also checks every `program.info` of the source tree). The
desktop builds its icons and its Start menu from the list
(`Desktop.Programs`) and logs `programs N`, and `skipped program folder
PATH: WHY` for each folder left out. The Start menu keeps, in the
settings group `StartMenu`, its options, its pins, each program's
launch count (`ProgramUses`, decaying), the programs taken off its list
(`RemovedPrograms`) and those it has listed (`KnownPrograms`, so a newly
installed one is highlighted); `RecentDocuments/Items` is everything
opened lately, across programs, beside each program's own
`ProgramMenus` lists, and `StartMenu/StoreRecentItems` off stops both.

Programs are still started by name. `FindProgramPath`
(`Sys.Processes`) looks in `PATH` first, then in the program folders
(`Sys.ProgramFolders.FindInProgramFolders`: `/app/NAME/NAME`, else the
first `/app/*/NAME`), so typing `notepad` in the shell or a terminal,
`env`, the desktop, Files' file associations and the Volume Control's
Sound Settings all find them, and the shell completes their names.

In the source tree each such program is a folder `userland/apps/NAME/`
(the demos and tours in `userland/apps/demos/NAME/`) with `NAME.pas`
(the program), its units, its `program.info` and its optional `icons/`.
`userland/userland.mk` builds every folder that has a `program.info`
(`APP_NAMES`) into `build/ARCH/user/app/NAME/`, and
`scripts/make-system-disk.sh` copies that to `/app` on the system disk,
for both architectures.

## Executables and shared libraries

Programs and libraries are position independent ELF files (`ld -pie` and
`ld -shared`), linked with `--hash-style=sysv`. The kernel's loader
(`Processes.ImageLoader`) does the work of a dynamic linker: it maps each
segment, loads every `DT_NEEDED` library (once per process) - from the
folders of the needing module's run path (`DT_RUNPATH`, else `DT_RPATH`:
absolute folders, or `$ORIGIN` for its own), then from `/lib`,
`/usr/local/lib` where ported software's libraries go and `/usr/lib`
where the C runtime's are (`Processes.LibrarySearch`; a bare name given
to `LoadLibrary` is looked for in the same three) - and applies the
relocations (RELATIVE, 64, GLOB_DAT, JUMP_SLOT and COPY),
binding every symbol at load time by searching the modules in load order.
Libraries are linked with `-Bsymbolic`, so references to their own
symbols are bound when they are linked and need no lookup (libsystem has
only RELATIVE relocations). Relocations are applied page by page.

Images are **mapped from their files**, not copied. Each segment page
comes from the file's mapped file (`Processes.MappedFiles`, see "Virtual
memory: reserving, committing, protecting, mapping files"): a region of
the image is backed by the file at the right offset, and a page is read
from the file - through the file system and its block cache - only when
some process first touches it. Every process running the program or
library maps the same physical pages: read-only ones shared outright,
writable ones copy on write. The loader classifies each page of the
memory image (`ClassifyPage`): the file's page when exactly one segment
covers it and the file holds what it must; zero filled on demand for bss
alone; and *built* where two segments share a page or a segment's file
data ends inside a page whose rest must be zero (bss). Built pages - a
few per image - are made once and kept in the image's section with the
ELF header and program headers. Physical pages carry reference counts
(`ReferencePhysicalPage`; freeing drops one); a copy on write page is
mapped read-only with a software bit in its page table entry, and the
first write - by the program, or by the kernel writing into the process
(relocations, system call results) - gives the process its own copy (a
page of a file or a section is always copied, so a process's own pages
are always `PageUsageUserMemory`). Symbol, string, hash and relocation
tables and the dynamic section are read through the file's pages too.

**Image sections** (`Processes.ImageSections`, up to 32, least recently
used dropped first) keep, per path, what the loader needs again: the
headers, the span of the memory image, the built pages and a private
reference to the file's mapped file (so its pages stay cached while the
section does, and a write to the file never changes a running program -
see below). A section enters the cache only once its built pages are
made. The file system reports every write to or resize of a file
(`AddFileChangedHook`), which drops that file's sections (one still in
use by a load is marked stale and goes when the load is done); the
volume, node number, size and modification time are also compared on
every use.

A section keeps its file open (through the mapped file's own open
file), so it must never outlive the file's last name: the file system
reports a file that loses a name - `RemovePath`, or a rename onto an
existing file (`AddFileRemovedHook`, called after the volume's lock is
let go) - and that drops the file's sections the same way, and a
section whose file was removed while it was being built
(`FileWasRemoved` at publication) is never cached. What still keeps the
file then is what really uses it: the regions of processes mapping it
(a running program whose file was replaced, a loaded library, a
`CallMapHandle` mapping), each holding a reference to the mapped file.
When the last one goes the mapped file closes its open file, the node's
last reference goes and the driver frees the inode and its blocks
(`FinishRemoval`; ext takes it off the orphan list), as on Unix. Before
this, a removed library stayed open in the cache for as long as its
section was (until 32 newer sections pushed it out), and the system
disk was left with an orphan e2fsck reported at the next check. A
coretest line checks the used space of the system disk around a library
loaded and removed, a running program replaced by `mv`, and a file
removed while mapped shared and private (`maptest --map-removed`).

Measured on a desktop session (autologin, QEMU/KVM, 1 GiB, `free` and
`ps -eo pid,rss,vsz,comm` from a serial root shell after the desktop
settled), copying images in versus mapping them: memory in use 78.6 MiB
-> 66.3 MiB; kernel heap 28.5 -> 18.5 MiB (the sections no longer hold a
copy of each file); program and library pages ("mapped files") 7.5 -> 5.3
MiB (pages nobody touched are never read); resident sets e.g.
servicemanager 4088 -> 1344 KiB, displayserver 16868 -> 11920, desktop
19252 -> 14468, sh 3816 -> 960 (a process maps only the library pages it
touched).
`LoadLibrary` uses the same machinery for libraries opened at run time,
and `FindSymbol` looks a name up in a library and the libraries it needs.
Each library goes to a random place of the library window (see "Address
space layout randomization"); libraries loaded at run time may have
thread-local storage and initializers (see "Thread-local storage and
initialization").

The initial stack holds the argument count, the arguments, the
environment and an auxiliary vector (program headers, page size, entry
point, and the initializer and finalizer lists), as on Linux.
