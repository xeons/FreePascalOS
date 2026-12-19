# Installer

<!-- summary: libinstallation (plan, answers files, disk preparation, system copy, boot files and entry, fstab, settings, user, first-boot setup), setup, the installer app, installing from the installer image, rootpartition=, make install-test, make first-boot-test -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

## Overview

The system installs itself: the running system (a live session, or any
installed system) is copied onto another disk, which is partitioned and
formatted first, and the copy is given its own boot files, firmware boot
entry, mount table, settings and user. One library does the work and two
front ends ask the questions:

- `libinstallation` (`userland/lib/installation`): the installation
  plan, answers files, the disk survey and preview, the installation
  itself (`Installation.Runner`);
- `setup` (`userland/commands/setup`): the text installer, interactive
  or fully scripted from an answers file;
- `installer` (`userland/apps/installer`): the graphical wizard.

Both front ends fill in an `Installation.Plan.TInstallationPlan` and call
`RunInstallation`; neither touches a disk itself. Everything needs root
(disks are opened raw, the target is mounted, the firmware's variables
are written).

The same plan without its disk sets a preinstalled system up at its
first boot (`Installation.FirstBootSetup`, `setup --first-boot`,
`installer --first-boot`; below). The installer image
([installer-image.md](installer-image.md)) starts `installer --live`, or
`setup --live` in text mode, through `liveinstaller`; what the
installation does differently from it is under "From the installer
image".

## The plan

`Installation.Plan` holds the whole installation as data:

- `TDiskPlan`: the disk (`disk2`), guided or manual partitioning, the
  guided sizes (`EspBytes`, 256 MiB by default; `SystemBytes`, 0 for the
  rest of the disk), and for manual partitioning a new table or not, the
  partition changes in order (`TPartitionChange`: create TYPE SIZE NAME,
  delete N, resize N SIZE), the formats (`TPartitionFormat`: N, ext4,
  FAT32 or exFAT, a label), the EFI system partition's and the system
  partition's numbers, and extra mount points (`TMountPointChoice`: N,
  folder, options);
- `TSettingsPlan`: language, region, time zone, keyboard layouts (one
  name or a list, `de,us`: the first typed with), host name, network
  (`dhcp`, or `none`: the first interface left down);
- `TUserPlan`: user name, full name, password, administrator, automatic
  login; and root's password ('' disables it);
- packages, whether to make a boot entry and its description, extra
  kernel options for the new system, a log file, and `IsFirstBoot` (a
  first boot's plan: no disk).

`DefaultInstallationPlan` gives guided partitioning, `en`/`US`/`UTC`/`us`,
host name `fpos`, an administrator, a boot entry. `PlanProblems` lists
what keeps a plan from being installed (no disk - not asked of a first
boot -, a bad user name, no password without automatic login, a bad
host name, a network other than `dhcp` or `none`, a system partition
that is not formatted ext4, an EFI system partition formatted as
anything but FAT32, a mount folder that is not absolute or is a system
folder, the two partitions the same). The front ends show these words
as they are.

`Installation.GuidedLayout.ExpandGuidedPlan` turns a guided plan into the
manual one it means, the layout `scripts/make-usb-image.sh` gives the
shipped disks: a new GPT; partition 1, type `efi`, named "EFI System",
`EspBytes` at 1 MiB, FAT32 labelled `FPOSBOOT`; partition 2, type
`linux`, named `FPOSROOT`, the rest (1 MiB kept for the backup GPT),
ext4 labelled `FPOSROOT`. Everything after that is the same for both.

`Installation.Summary.PlanSummary` says the plan in lines (what is
erased first), for the summary page and setup's confirmation; passwords
are never shown.

## Answers files

`Installation.Answers` reads a plan from text, `KEY = VALUE` a line
(blank lines and `#` lines are skipped). The partition changes are done
in the order their lines come.

```
disk = disk2                   partitioning = guided | manual
esp-size = 256M                system-size = max
new-table = no
delete = 3                     create = efi, 256M, EFI System
resize = 2, 4G                 format = 2, ext4, FPOSROOT
esp = 1                        system = 2
mount = 3, /data, nosuid
language = en                  region = US
timezone = Europe/Berlin       keyboard = de,us
hostname = workstation         network = dhcp
user = ada                     user-full-name = Ada Lovelace
user-password = secret         user-administrator = yes
user-autologin = no            root-password =
packages = name, name          boot-entry = yes
boot-description = FreePascalOS
kernel-options = quiet         log = /tmp/setup.log
```

Sizes take K, M, G and T (binary) or `max`/`rest`; yes/no also reads
true/false, on/off and 1/0. `ApplyAnswers` returns the set of items the
file answered (`TAnsweredItems`), so setup asks only the rest, and a
problem per line it could not take ("line 4: not a size: 12Q").

## Disks

`Installation.LiveSystem.FindLiveSystem` finds the running system: the
system volume (the volume flagged as the system's), and the boot volume
(a mounted volume holding `FreePascalOS/kernel.elf` and
`EFI/BOOT/BOOTX64.EFI`, preferring one on the system volume's disk; on
the installer image `/var/cache/installer/esp`). The disks they are on,
and the live medium (`Sys.Disks` `IsLiveMedium`), are never offered
and `PrepareDisk` refuses them; the survey leaves the live medium out.

`Installation.DiskSurvey` describes every whole disk (`Sys.Disks`): size,
model, table kind, partitions (number, sectors, type's short name and
description, name, unique GUID, the file system libpartitions' probe
finds, whether a volume on it is mounted), free regions, and resize
bounds for a partition (`Formatting.Bounds`: ext4, FAT, exFAT).

`Installation.DiskPreview.PreviewDiskPlan` applies the plan's changes to
the disk's table in memory, exactly as the installation will
(`BuildPlannedTable`, the same refusals), and describes the result the
way the survey does, the file system column saying what will be made
("ext4 (new)"). The partition map and `setup`'s manual loop draw from
it after every change.

`Installation.DiskPreparation.PrepareDisk` then does it for real:

1. refuses the live system's disks, unmounts every volume on the disk
   (`ReleaseDisk`);
2. opens the table (a new GPT, or the GPT there: manual partitioning
   does not convert MBR disks) and applies the changes. A resize must
   stay within the file system's bounds: a partition whose file system
   is kept may grow up to `MaximumBytes` but never shrink (no file
   system can be shrunk yet); one being formatted may take any size;
3. checks the chosen partitions: the EFI system partition is FAT (or
   formatted FAT32), the system partition is at least the bytes the copy
   needs (its files plus an eighth, plus 256 MiB);
4. wipes the first MiB of every partition made or formatted (old
   signatures go), writes the table, and has the kernel read it again
   (`TDisk.RescanPartitions`) so `diskNpM` appear;
5. formats (`Formatting.CreateFileSystem` on a `TDiskBlockTarget`).

The result, `TPreparedDisk`, carries each partition's device name, GPT
entry (sectors, unique GUID) and the extra mounts.

## The installation

`Installation.Runner.RunInstallation` runs these steps, each reported to a
`TInstallationReporter` (`Installation.Progress`: the step, the overall
fraction by the steps' weights, log lines, optionally a log file; the
first `Fail` stops the installation):

| Step | Unit | What |
| --- | --- | --- |
| Disks | Runner, DiskPreparation | the plan checked, the copy measured, partitions changed |
| Formatting | DiskPreparation | file systems made |
| Copying | SystemCopy | the running system onto the new system volume |
| Boot files | BootFiles | the loader, kernel and options onto the new ESP |
| Mount table | MountTable | /etc/fstab lines for the extra partitions |
| Settings | SystemSettings | time zone, host name, keyboard, language, region, network |
| User | UserAccount | the user, their home, root's password |
| Packages | Packages | `pkg -r TARGET install` |
| Boot entry | BootEntry | Boot#### first in BootOrder |
| Finishing | Runner | the log kept, volumes synced and unmounted |

The target volumes are mounted under `/volumes` (`MountVolume` with no
folder, `Installation.TargetVolumes`) and always unmounted at the end,
also after a failure.

### The copy

`Installation.SystemCopy.TSystemCopier` walks the running system's root
and writes the same tree under the target's folder. It keeps file modes,
owners, times and attributes (`Sys.FileCopies.CopyFileData` with
`CopyKeepAttributes`; folders get theirs after their contents), symbolic
links as links, FIFOs, and hard links as hard links (a map of node
numbers). It does not cross into other volumes (`/volumes`, `/dev`) and
copies these folders empty: `/tmp`, `/home`, `/var/log`, `/var/cache/pkg`,
`/.settings`, `/volumes`, `/etc/installation`, plus every line of
`/etc/installation/exclude` on the running system (a live medium lists
what only the live session needs there). Progress is by bytes, counted
first (`CountBytes`, also what the system partition's size is checked
against). The installer image's `/etc/live-image` and
`/var/cache/installer` are left out altogether. After the copy,
`MakeSkeleton` makes the folders the system
needs whatever the running one had mounted on them (`/dev`, `/dev/shm`,
`/tmp` 1777, `/home`, `/var/log`, `/var/cache/pkg`, `/volumes`,
`/etc/settings`).

### Boot files and how the new system finds itself

`Installation.BootFiles.InstallBootFiles` writes the new ESP:

- the loader as `\EFI\BOOT\BOOTX64.EFI` (`BOOTAA64.EFI` on AArch64), the
  removable media path every UEFI firmware starts, and again as
  `\EFI\FreePascalOS\BOOTX64.EFI`, which the boot entry names;
- the `FreePascalOS` folder (kernel, RAM disk, drivers, fonts) without
  the running system's `options.txt`, `menu.txt` and reports;
- a new `FreePascalOS\options.txt`:
  `rootpartition=GUID [autologin=USER] EXTRA` (the live medium's
  `live autologin=live` are not the new system's; the keyboard is a
  setting).

The loader reads `options.txt` from its own boot volume (the device of
its loaded image), so each installation's ESP carries its own options.

`rootpartition=` names the new system partition by its GPT unique GUID,
which is unique to this installation (libpartitions makes a random
version 4 GUID for every partition). The kernel keeps each GPT entry's
unique GUID on its partition device (`TBlockDevice.PartitionGuid`, set by
`Io.Partitions.ScanGpt`); `Processes.Paths.LocateSystemVolume` tries, in
order:

1. `root=NAME` (a volume name, as before);
2. `rootpartition=GUID`: the volume whose device has that GUID
   (`Io.PartitionGuids.ParsePartitionGuidText` reads the text form, the
   first three fields little endian as GPT stores them); a GUID that is
   malformed or matches nothing is logged once (`paths`) and the next
   rule is used;
3. the label `FPOSROOT` (the RAM disk preferred), as before.

So a machine with the live medium, an older installation or a copy of
the shipped image attached - all with an `FPOSROOT` volume - starts the
system that belongs to the ESP it booted from. The GUID is also given to
userland: `TAbiDiskInformation.PartitionGuid` with `DiskFlagPartitionGuid`
(control request 600), `Sys.Disks.TDiskInformation.PartitionGuid` (text,
capitals) and `FindPartitionByGuid`.

### fstab

`Installation.MountTable` appends a line for every extra mount point to
the new `/etc/fstab`, by GUID, and makes the folder:

```
PARTUUID=5D1A...-...  /data  auto  defaults  0 2
```

`Sys.MountAll` reads `PARTUUID=GUID` sources (besides `/dev/X`,
`/volumes/NAME` and `LABEL=`) through `FindPartitionByGuid`. The system
and EFI system partitions need no lines: the kernel mounts the system
volume as `/`, and every volume is also mounted at `/volumes/NAME`.

### Settings

`Installation.SystemSettings` writes the new system's system-scope
settings (`/etc/settings/GROUP.settings` under the target,
`Configuration.Locations.OpenSystemSettingsOf`):

| Setting | From | Read by |
| --- | --- | --- |
| Time/Zone | time zone | systemsettings at boot, `timezone` |
| Network/HostName | host name | the network service |
| Keyboard/Layout, Layouts, ... | keyboard layouts | the system settings service at every start (the console), the display server (the login window) |
| Regional/Language, Region | language, region | nothing yet |
| Regional/Measurement | metric, or US for US, LR, MM | Configuration.PageSetup |
| Network/Interfaces/eth0/Method, Up | network `none` | the network service |

and `/etc/hosts` gets `127.0.1.1 HOSTNAME`. The keyboard settings are
`Configuration.KeyboardSettings.RememberKeyboardSettings`' (see
[keyboard-layouts.md](keyboard-layouts.md)), so no `keymap=` boot
option is needed. The language and region are recorded for the locale
work to come.

### The user

`Installation.UserAccount.CreateUserAccount` works on the target's
account files through the `...In(SystemRoot)` forms of
`Util.AccountChanges` (`AddUserIn`, `RemoveUserIn`, `ChangePasswordIn`,
`DisablePasswordIn`; the lock is `LockAccountFilesIn`), the same code
`useradd`, `userdel` and `passwd` use:

- the live session's people (uid 1000 up to below 65534) are removed
  from the copy, with their homes (not at a first boot: the accounts
  are the system's own);
- the user is added (uid from 1000, a group of their own, an empty
  `/home/NAME` of theirs, mode 755, `wheel` for an administrator) with
  their password hashed as `passwd` hashes it;
- root gets the plan's password, or none (`!` in `/etc/shadow`: no
  password logs in as root; administrators use `su` with root's
  password where one is set); at a first boot root's password changes
  only when the plan gives one.

Automatic login is the kernel option `autologin=USER` in the new
`options.txt` (`Util.Logins`: the session manager, and `login -a` in text
mode).

### Packages

`Installation.Packages` runs `pkg -r TARGET install` once. On the
installer image the packages come from its offline repository
(`/var/cache/installer/packages` with its `INDEX`): the new system's
`/etc/pkg/repositories` names it first for the installation
(`installer /var/cache/installer/packages signature=none`), `pkg -r
TARGET update` reads its index and `install NAME...` takes the names
with what they need (one installed already is said so and kept); then
the file is put back as it was and the index's cached copy removed.
Elsewhere each package is taken from the running system's cache
(`/var/cache/pkg`, `NAME-VERSION-ARCH.pkg.tar.zst`, the newest); a name
not in the cache goes to pkg as a name, for its repositories. What pkg
prints goes into the log (`Installation.Programs.RunLoggedProgram`).

### From the installer image

On the installer image (`/etc/live-image`, `TLiveSystem.IsInstallerImage`)
the copy is the live root, and after it `Installation.LiveLeftovers`
undoes the live session's changes on the new system: the files the
image replaced for its live session (`/etc/passwd`, `group`, `shadow`
with the live user, `/etc/services/console.service` running
`liveinstaller --console`) are put back from
`/var/cache/installer/system`, where `make-installer-image.sh` keeps
them as an installed system has them, and `Desktop/StartupPrograms`
(which starts the installer) is deleted from the new system's
settings. The boot files are `/var/cache/installer/esp`'s.

## First boot

A system written ready-made with the first-boot marker (`Sys.FirstBoot`,
[installer-image.md](installer-image.md)) is set up from a plan without
its disk (`DefaultFirstBootPlan`: the defaults, `IsFirstBoot`, no
automatic login). `Installation.FirstBootSetup.RunFirstBootSetup` checks
it (`PlanProblems`), writes the settings and the user with the same
steps as an installation on the root `''` (Settings, User), gives the
running system the time zone (a request to the system settings
service), the computer name (the kernel's node name) and the keyboard
layouts (`ApplyKeyboardSettingsNow`) at once, and removes the marker.
Its front ends are `setup --first-boot` (text) and `installer
--first-boot` (the wizard without the disk and packages pages, Set Up
on the summary, Log In on the last page).

### The boot entry

`Installation.BootEntry` makes `Boot####` (the first free number) for
`HD(N,GPT,GUID,START,SIZE)/\EFI\FreePascalOS\BOOTX64.EFI` on the new ESP,
active, and puts it first in `BootOrder` - `Sys.BootEntries.CreateBootEntry`,
which `bootentries create` uses too. Without firmware variables (a device
tree boot, firmware without runtime services) or when the firmware
refuses, the installation goes on: the firmware starts
`\EFI\BOOT\BOOTX64.EFI` from the disk when no entry names it.

### Finishing

The log is kept as `/var/log/installation.log` on the new system (mode
600), both volumes are synced and unmounted.

## setup

```
setup [-a FILE] [-y] [-n] [--live]
setup --first-boot [-a FILE] [-y] [--force]
setup -l
```

`setup` asks, in the installer's order: language (a list), region (a
country code or part of its name), time zone (the region's zones, the
first suggested), keyboard layouts (`de,us`, checked against the
layout files), disk (`setup -l`'s listing, the live system's disks
marked and not offered) and guided or manual, user (full name, user
name, administrator, automatic login, password twice without echo),
root's own password (optional), computer name, network (`dhcp` or
`none`), packages (those on the medium listed). Then it prints the
summary and asks to install. Ctrl+D at a question ends it without
changing anything (status 1). The questions but the disk's are
`Setup.PlanQuestions`, which `--first-boot` asks too (without the
disk, automatic login and packages; `Setup.FirstBootMode`). `--live`
is how `liveinstaller` starts it on the installer image.

Manual partitioning is a command loop that prints the disk as it will be
after each command (`Setup.DiskQuestions`):

```
delete N                 create TYPE SIZE|max [NAME]
resize N SIZE|max        format N ext4|fat32|exfat [LABEL]
esp N    system N        mount N FOLDER
new-table   undo   show   done
```

`-a FILE` takes answers from a file; only what it does not answer is
asked. `-y` asks nothing (unanswered items keep their defaults) and does
not ask for confirmation: `setup -y -a FILE` is a whole unattended
installation. `-n` prints the summary and stops. The progress goes to
the console a line per step and log line; at the end setup prints the
new kernel options and the boot entry's number.

## The installer app

`userland/apps/installer` is a wizard window (`Installer.MainWindow`):
the steps listed at the left (the current one selected), the page's title
over it, Back, Next (Install on the summary) and Cancel. Each page
(`Installer.Pages.TInstallerPage`) fills itself from the plan when shown
(`Enter`) and writes it back on Next (`Leave`, which may refuse with a
message box).

| Page | Unit | |
| --- | --- | --- |
| Welcome | LanguagePage | the language; it suggests region, zone and keyboard |
| Region and time zone | RegionPage | country, its zones (or every zone) |
| Keyboard | KeyboardPage | the layout files, the chosen one applied at once (root), a test field |
| Network | NetworkPage | interfaces and addresses, refreshed; opens `controlpanel network` |
| Disk | DiskPage | disk, guided or manual, the partition map, problems |
| User | UserPage | full name, user name (suggested), password twice, administrator, automatic login |
| Computer name | ComputerPage | the host name (suggested from the user name) |
| Packages | PackagesPage | the cache's packages ticked, more names typed |
| Summary | SummaryPage | `PlanSummary`, `PlanProblems` |
| Installing | ProgressPage | step, overall progress bar, the log |
| Finished | FinishPage | how the computer starts it; Restart Now (Log In after a first boot) |

`installer --live` is how `liveinstaller` starts it on the installer
image; `installer --first-boot` (the session manager, before the login
window) leaves out the Disk and Packages pages, applies the plan with
`RunFirstBootSetup` and ends on Log In.

The partition map (`Installer.PartitionMap`) draws the previewed disk as
rounded blocks sized by their share (a minimum width so small ones show),
coloured by role (EFI system, system, mounted, kept), free space
outlined, the selected partition in the accent's outline.
`Installer.ManualPartitioning` acts on the selected partition (delete,
EFI system, system, format, mount at, resize) or makes a new one (type,
size). The network page reuses the system panels: it shows the state and
opens the Control Panel's Network page for changes.

The installation runs on a thread (`Installer.Worker`, a `TThread` with
its own reporter); the progress page takes its state four times a second.
Cancel and closing are refused while it runs.

Like the control gallery, the installer prints what happens on standard
output for tests (`Installer.Output`): `page NAME`, `place NAME X Y`
(screen pixels of the controls a test clicks), `summary LINE`,
`refused PROBLEM`, `step TITLE`, `finished ok|failed`, `exit`. Started
by the session manager or the desktop, these lines go to
`/var/log/session.log`.

## Tests

`make install-test` (`scripts/test-install.py`, KVM by default; also in
`make test` after the other QEMU tests) boots OVMF with a writable copy
of its variable store (`serial_machine.SerialMachine`, which can now keep
the store across machines and wait for another prompt):

- guided: the live ESP image and system disk, mode=text with root on the
  serial console, and an empty 2 GiB virtio disk (found by a marker);
  `setup -l`, `setup -y -n -a` and `setup -y -a` with user `tester`
  (password, administrator), host name, time zone Europe/Berlin,
  keyboard `de`, a root password. The host then checks the disk: sfdisk
  (GPT, the 256 MiB ESP at 1 MiB, the Linux partition to the end),
  fsck.fat, the ESP's loaders and `rootpartition=` with the system
  partition's GUID (mtools), e2fsck -fn, and with debugfs the new
  system's files, `/etc/passwd` (tester, not the live user) and tester's
  home. The machine then starts from the installed disk alone on the
  same variables: tester logs in at the console prompt, is in wheel and
  in their home; hostname, timezone and `settings get -s
  Keyboard/Layout` give the answers; the system volume is the installed
  ext4; `su -c bootentries` shows BootCurrent is the entry setup made.
- manual: the host makes a GPT disk with a 128 MiB ext4 data partition
  (mke2fs -d, with a file); setup creates an ESP and a system partition
  in the free space, formats them, mounts partition 1 at `/data`. The
  host checks the data partition is untouched (e2fsck, its file) and
  the fstab line by GUID; the installed system starts with the live
  system's disk also attached (a second `FPOSROOT`): it must be the
  installed one that runs (host name, system volume), and `/data` holds
  the kept file.

Each variant copies the whole system (about 500 MiB) to a target disk
with QEMU's default cache, so the guest's flushes reach the host's disk:
`setup` takes about 20 seconds (the test prints it), the three variants
together under four minutes. That rests on the ext4 driver's group
commit (file-systems.md, "The ext3/ext4 journal"); when every write call
committed on its own, the copy ran at 0.5 MB/s and needed `cache=unsafe`.

`make installer-image-test` installs from the installer image end to end
(liveinstaller `--text --answers`, then the installed disk booted alone;
[installer-image.md](installer-image.md), "The tests"), and `make
first-boot-test` (`scripts/test-first-boot.py`) drives `installer
--first-boot` on a `FIRST_BOOT=yes` disk to the new user's desktop. The
tests that click the screen share `scripts/qmp_controller.py` (QMP: the
USB tablet, keys, screen dumps).
