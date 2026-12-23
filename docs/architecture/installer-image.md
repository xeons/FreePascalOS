# Installer image

The installer image is a disk image to write to a USB stick. It boots a
live system: the whole FreePascalOS desktop, run from the stick, with
the installer started by itself. Nothing the live system does is
written back to the stick, and the machine's own disks are left alone
until the installer is told to use one.

```
make installer-image          # build/amd64/installer.img
make installer-image-test     # boots it in QEMU from a USB disk (KVM: ACCEL=kvm)
```

The release workflow ships it beside the USB image, xz-compressed, as
`FreePascalOS-X.Y.Z-amd64-installer.img.xz`, with its checksum in
`SHA256SUMS` (`scripts/make-release.sh`).

## The image

`scripts/make-installer-image.sh` puts it together from the EFI files,
the userland build and the ports; it needs no root. The disk is a GPT
image made by `make-usb-image.sh`:

| Partition | File system | What |
|-----------|-------------|------|
| 1 `FPOSBOOT` | FAT32, 256 MiB | the loader, the kernel, `options.txt` (`live autologin=live`) and the boot menu |
| 2 `FPOSLIVE` | ext4, sized to its files | the live system |

The boot menu (5 seconds) offers:

- **Try or install FreePascalOS**: the graphical live session.
- **Safe graphics**: the same with `gpu=safe` (the firmware's frame
  buffer, no GPU driver).
- **Text mode**: `mode=text`, whose console offers the text installer.

The USB image's "hardware report" entry is not on it: the live system
writes nothing to the stick.

The live volume is the system disk's files (`make-system-disk.sh` with
`SYSTEM_VOLUME_LABEL=FPOSLIVE`, its own staging folder and an extra root
folder) and:

| Path | What |
|------|------|
| `/etc/passwd`, `/etc/group`, `/etc/shadow` | a user `live` (uid 1001), no password, in `wheel` |
| `/home/live/Desktop/Install FreePascalOS` | a shortcut to `/bin/liveinstaller` |
| `/etc/settings/Desktop.settings` | `StartupPrograms = ["/bin/liveinstaller"]` |
| `/etc/services/console.service` | the text console: `liveinstaller --console` (text mode only) |
| `/bin/liveinstaller` | set-user-ID root |
| `/var/cache/installer/packages` | the packages of `ports/image.list` the system disk carries, with a repository index (`scripts/ports.py repo --name installer`) |
| `/var/cache/installer/esp` | the EFI system partition's files for the installed system |
| `/etc/live-image` | the image's version |

`make-system-disk.sh` takes these knobs for it (and for other systems
built from the same files): `SYSTEM_VOLUME_LABEL`, `STAGING_NAME`,
`EXTRA_ROOT_DIRECTORY` (copied over the files last) and
`EXTRA_DEBUGFS_SCRIPT` (owners and modes of what it brought).
`make-usb-image.sh` takes `USB_SYSTEM_PARTITION_NAME`.

### Flavours

`IMAGE_FLAVOR=NAME` on make's command line (today `minecraft`) makes a
system disk and an installer image that carry `ports/image-NAME.list`'s
ports besides `ports/image.list`'s, without touching the default ones:

    make installer-image IMAGE_FLAVOR=minecraft    build/amd64/installer-minecraft.img
    make system-disk IMAGE_FLAVOR=minecraft        build/amd64/system-disk-minecraft.img

The flavour's ports are packaged first (`ports.py package`: built when
there is no current package); then `build/ARCH/ports/image-root` is
copied to `image-root-NAME` and they are installed into it
(`install-to-image --packaged`: the package files there are, no
dependency rebuilt, since what they run on is the default image's), with
their stamp `image-root-NAME.done`. The default `image-root`, its stamp,
`system-disk.img` and `installer.img` are left as they are, and so are
`make system-disk`, `make installer-image` and the tests without the
variable; `make test` builds no flavour. The installer image's work
folder and live staging are named after the image (`installer-minecraft`,
`live-staging-minecraft`), and its package cache takes the flavour's
installed packages, so a system installed from it can put them back
with `pkg`; the installed system itself is a copy of the live one, the
flavour's ports included. The installer's space check counts the live
system's files (`Installation.Runner`), so the larger system needs no
other change; `scripts/test-installer-image.py` gives its empty target
disk twice the image's size when that is more than 3 GiB.

`minecraft` (`ports/image-minecraft.list`) adds Java 25 (openjdk) and
Java 8 (openjdk8), LWJGL 2 (lwjgl2) and LWJGL 3.2's natives (lwjgl322):
with the default image's launcher, GLFW, OpenAL Soft, Mesa and LWJGL
3.4's natives, all Minecraft needs (docs/architecture/java-games.md).
The installer image test checks, on such an image's live system, that
`java -version` is 25, `java8 -version` is 8, `mclauncher --runtimes`
finds both, and LWJGL 2's and 3.2's files are there.

### ISO

A hybrid ISO (one file that boots from a DVD and, written raw, from a
stick) needs xorriso, or mkisofs with isohybrid, on the build machine;
`make-installer-image.sh` says so when they are there, but makes only
the USB image for now. The live system already runs from a medium it
does not write, so an ISO needs only the image put into an El Torito
EFI boot entry and the live volume found on the optical drive (which
the kernel's AHCI ATAPI path would have to read as a block device).

### Raspberry Pi

The Pi 5 boots from an SD card that `make pi5-sd-image` writes: the
firmware's FAT boot partition with `config.txt`, `cmdline.txt` (the
kernel's options) and the system image as `system.img`. The same live
route fits there: the live volume built for AArch64 (ext4, labelled
FPOSLIVE) as the system image,
`live autologin=live` in `cmdline.txt`, and the installer writing to a
USB or NVMe disk. It is not built yet: the AArch64 live volume needs
the ports built for AArch64, and a run on the board to check it (a
TODO.md item).

## Live mode in the kernel

The kernel option `live` (`Io.LiveMedium`) makes three changes.

**Writes go to memory.** Before the volumes are mounted
(`Io.Startup`), `PrepareLiveMedium` looks for the partition whose ext4
superblock carries the label `FPOSLIVE`, and gives the whole disk that
holds it a memory overlay (`Io.BlockDevice.AttachMemoryOverlay`,
`Io.BlockOverlay`):

```
[live] disk2p2: the live volume
[live] disk2: the live medium; its writes go to memory
```

The overlay keeps 4 KiB chunks in physical pages, found through a
three-level table of 512-entry pages (512 GiB of disk). A read takes the
chunks that were written from memory and the rest from the device, in
runs; a write of part of a chunk copies the chunk up from the device
first. The disk's partitions go through their parent, so the live
volume, its journal and the FAT's bookkeeping on the EFI partition all
land in memory. Flushes succeed at once, discards are refused, and a
disk with an overlay is never read-only. When memory runs out the
writes fail with an I/O error ("memory overlay is full", logged once):
the live system's file systems then report it as any failing disk.

**The boot logs are the exception.** When the boot log is wanted
(`Io.BootLogOptions`: not `bootlog=off`), the medium's EFI system
partition (FAT, label `FPOSBOOT`) is let past the overlay
(`Io.BlockDevice.LetPartitionBypassOverlay`, before it is mounted):
its reads and writes go to the stick, and `Io.BootLogFile` keeps the
kernel's log there, `\FreePascalOS\logs\boot-N.log`, flushed every
second and before risky driver steps, and what the log service kept
(the services' and programs' lines) beside it in `user-N.log`, so a
machine that stops or powers off leaves its logs on the stick:

```
[live] disk2p1: the EFI system partition; written on the medium (it keeps the boot logs)
```

A live medium that arrives after the boot's first look (a USB stick
that came late) gets its overlay and this exception from
`Io.DiskArrival` before its volumes are mounted.

The disk gets `DiskFlagLiveMedium` (`Abi.Disks.inc`; `Sys.Disks`'
`IsLiveMedium`) on it and its partitions, so an installer leaves it off
its list of targets.

**The machine's disks are not mounted.** `FileSystem.Volumes` mounts by
itself only the live medium and removable disks (a USB stick with
files to copy):

```
[live] disk1: not mounted (a live system leaves the machine's disks alone)
```

`mount` still mounts one when asked: the installer and the user decide.

**The system volume is the live one.** `Processes.Paths` takes the
volume labelled `FPOSLIVE` first, so a machine with FreePascalOS
installed boots the stick's system, not the disk's.

## The live session

`autologin=live` logs the live user in on the desktop. The desktop
starts its startup programs once it is ready
(`Desktop.StartupPrograms`: `Desktop/StartupPrograms`, the user's list
over the system's, printing `startup PROGRAM`), so `liveinstaller` runs.

`liveinstaller` is set-user-ID root and refuses to run without the
kernel option `live`. It becomes root (real and effective) and runs:

| Call | Runs |
|------|------|
| `liveinstaller` | `/app/installer/installer --live` |
| `liveinstaller --text` | `/bin/setup --live` |
| `liveinstaller --text --answers FILE` | `/bin/setup --live -a FILE -y`: an unattended installation (the answers are [the installer's](installer.md)) |
| `liveinstaller --console` | on the text console: a banner, `setup --live` once a boot (`/tmp/.setup-offered`), then `login -a` (the live user's shell) |

Ending setup's questions with Ctrl+D changes nothing (setup says `the
input ended before the questions did; nothing was changed` and ends
with status 1), so the console goes on to the live user's shell.

It prints `liveinstaller: starting PROGRAM ARGUMENTS`; when the program is
not on the image it prints `liveinstaller: the installer program is not
on this image (/app/installer/installer)` (or the text installer's) and
ends with status 2.

`login` does not ask for the password of an account that has none, so
the live user logs in on the serial console with the name alone.

## What the installer does with it

The installer (`/app/installer/installer`) and `setup` are started as
root with `--live`; libinstallation ([Installer](installer.md)) finds
the image by `/etc/live-image` (`Installation.LiveSystem`
`IsInstallerImage`) and:

- **Targets**: leaves out the live medium (`Sys.Disks` `IsLiveMedium`,
  `DiskFlagLiveMedium`) in the disk survey and refuses it as a target.
- **Files**: copies the live root without `/etc/live-image`,
  `/var/cache/installer` and the homes (`Installation.SystemCopy`),
  then puts back the files the image replaced for its live session
  (`Installation.LiveLeftovers`): `/var/cache/installer/system` holds
  them as an installed system has them (`passwd`, `group`, `shadow`
  without the live user, the console's `console.service`), and the
  `Desktop/StartupPrograms` setting is taken out of the new system's
  settings. The live user goes with the other people of the copied
  system (`Installation.UserAccount`).
- **Boot files**: from `/var/cache/installer/esp` (the EFI partition's
  files, `EFI/BOOT/BOOTX64.EFI`, `FreePascalOS/kernel.elf`, ...); the
  new `options.txt` is the new system's own (`rootpartition=`, no
  `live`, no `autologin=live`).
- **Packages**: `/var/cache/installer/packages` is a package repository
  (`*.pkg.tar.zst` and its `INDEX`) of what the image carries; for the
  installation the new system's `/etc/pkg/repositories` names it first
  (`installer /var/cache/installer/packages signature=none`), `pkg -r
  TARGET update` and `install NAME...` take the chosen packages from it
  with what they need, and the file is put back as it was
  (`Installation.Packages`).
- **Keyboard**: the keyboard page lists the layout files
  (`ListKeyboardLayoutFiles`) and puts the chosen one in use at once
  (`ApplyKeyboardSettingsNow`) for its test field; the new system keeps
  the layouts as its settings (`RememberKeyboardSettings`, see
  [Keyboard layouts](keyboard-layouts.md)), which its console and its
  display server read: no `keymap=` boot option.

## First boot of a preinstalled system

A system written to a disk ready-made (an image for a machine, an SD
card) is set up at its first boot (`Sys.FirstBoot`). It is not set up
while the marker `/etc/firstboot` is there, or while the kernel option
`firstboot` is given (to try it, or to set a system up again).

- `make system-disk FIRST_BOOT=yes` puts the marker on the system disk
  (`make-system-disk.sh`; the disk is made again when the choice
  changes). The default images do not have it. An installer can put it
  on the system it wrote with `MarkFirstBoot(Root)`.
- The setup is the installer's without the disk, the packages, the
  copy and the boot files, applied to the running system
  (`Installation.FirstBootSetup`, the plan's `IsFirstBoot`): the
  language and region, the time zone, the keyboard layouts, the first
  user (an administrator by default; nobody else is removed, and root's
  password changes only when one is given), the computer's name and
  the network (`dhcp`, or `none`: eth0 left down) are written as an
  installation writes them (`Installation.SystemSettings`,
  `Installation.UserAccount`), then the running system takes the time
  zone (through the system settings service), the computer name and
  the keyboard at once, and the marker is removed
  (`ClearFirstBootMarker`).
- `setup --first-boot` (root) asks for them on the terminal, the same
  questions as an installation's (`Setup.PlanQuestions`), shows the
  summary and prints `setup: done: the system is set up`. `-a FILE`
  takes the installer's answers file (`language`, `region`,
  `timezone`, `keyboard`, `user`, `user-full-name`, `user-password`,
  `root-password`, `hostname`, `network`), `-y` asks nothing. On a
  system set up already it does nothing (`--force` sets it up anyway).
- `installer --first-boot` is the same in a window: welcome and
  language, region and time zone, keyboard, network, user, computer
  name, summary (Set Up), progress; the last page's Log In ends it.
  Its log is `/var/log/first-boot.log`.
- In text mode `login` runs `setup --first-boot` before its prompt (or
  the automatic login).
- In graphical mode the session manager (`Session.FirstBoot`) runs
  `/app/installer/installer --first-boot` when there is one, else a
  terminal with `setup --first-boot`, before the login window:
  `session: first-boot setup started (PROGRAM)`, then `session:
  first-boot setup ended (status S)`, then the login window.

## The tests

`make installer-image-test` (`scripts/test-installer-image.py`) copies
the image and boots it under OVMF, as a USB disk on QEMU's xHCI
controller, twice beside a virtio disk with an ext4 volume labelled
`INTERNAL`:

- **Graphical**: the live medium's overlay, the internal disk not
  mounted, the live user logged in by itself, the desktop starting
  `liveinstaller`, that starting `installer --live` as root, and the
  installer's welcome page (`page language` in the session log).
  Over the serial console (the live user, no password): FPOSLIVE is the
  system volume, INTERNAL is not mounted, a file written reads back,
  the package cache, the ESP files and `/etc/live-image` are there.
- **Text**: a copy whose `options.txt` adds `mode=text firstboot` (and
  has no menu): the console's banner, setup offered and ended with
  Ctrl+D (nothing changed), then the first-boot questions of `setup
  --first-boot` answered over the serial line (a region, `de,us`, a
  user, a computer name), and the result checked (`id`, `hostname`,
  `timezone`, `keyboard`) in the live user's shell.

Then both stick images (but for their EFI system partitions) and the
internal disk must be byte for byte what they were, and each stick's
EFI system partition must hold that boot's log (`boot-1.log`) and
pass `fsck.fat` (but for FAT32's free count hint). Last, the installation end to end: a text-mode copy
of the image boots with an empty 3 GiB virtio disk alone, the live
user runs `liveinstaller --text --answers FILE` (guided, a user and a
root password, `de,us`, the package `hello` from the offline
repository), and the installed disk then boots by itself: the user
logs in, the keyboard, host name, package and system volume are the
answers, and nothing of the live session is left (`/etc/live-image`,
`/var/cache/installer`, the live user, liveinstaller in the console's
service or the desktop's settings, `live` in `options.txt`).

`make first-boot-test` (`scripts/test-first-boot.py`) makes the system
disk with `FIRST_BOOT=yes` and boots it in the graphical mode: the
session manager runs `installer --first-boot` before the login window,
the test drives its pages with the USB tablet and keys (QMP) to Set Up
and Log In, the new user logs in through the login window and their
desktop starts; over the serial console (root) the user is an
administrator, the computer has the suggested name, the marker is gone
and `/var/log/first-boot.log` is kept. It prints `INSTALLER IMAGE TEST PASSED`; `make test`
runs it after the RetroArch test, and the release build runs it before
making the release files.
