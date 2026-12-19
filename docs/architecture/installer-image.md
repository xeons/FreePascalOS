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
| `liveinstaller --console` | on the text console: a banner, `setup --live` once a boot (`/tmp/.setup-offered`), then `login -a` (the live user's shell) |

It prints `liveinstaller: starting PROGRAM --live`; when the program is
not on the image it prints `liveinstaller: the installer program is not
on this image (/app/installer/installer)` (or the text installer's) and
ends with status 2.

`login` does not ask for the password of an account that has none, so
the live user logs in on the serial console with the name alone.

## For the installer

What the installer and `setup` find on the live system:

- **Their place**: `/app/installer/installer` (an app folder) and
  `/bin/setup`, both started as root with `--live`.
- **Targets**: `Sys.Disks` lists the disks; leave out those with
  `IsLiveMedium`, and those that are removable unless asked.
- **Files to copy**: the live root is the system to install. Copy it
  without `/etc/live-image`, `/etc/services/console.service`,
  `/var/cache/installer`, the live user (its lines in `passwd`, `group`
  and `shadow`, its home) and the `StartupPrograms` line, then write
  the choices.
- **Boot files**: `/var/cache/installer/esp` holds the EFI partition's
  files (`EFI/BOOT/BOOTX64.EFI`, `FreePascalOS/kernel.elf`, ...); write
  `options.txt` without `live` and `autologin=live`, and make the boot
  entry with `Sys.LoadOptions` (as `bootentries create` does).
- **Packages**: `/var/cache/installer/packages` is a package repository
  (`*.pkg.tar.zst` and its index) of what the image carries, for an
  offline install of the ports chosen.
- **Keyboard**: `Configuration.KeyboardSettings`:
  `ListKeyboardLayoutFiles`, `IsKnownLayout`, `ApplyKeyboardSettingsNow`
  (the live session's keyboard at once) and
  `WriteKeyboardSettingsToRoot(Root, Settings)` (the installed system's;
  see [Keyboard layouts](keyboard-layouts.md)).
- **The version**: `/etc/live-image`.

## First boot of a preinstalled system

A system written to a disk ready-made (an image for a machine, an SD
card) is set up at its first boot (`Sys.FirstBoot`). It is not set up
while the marker `/etc/firstboot` is there, or while the kernel option
`firstboot` is given (to try it, or to set a system up again).

- `make system-disk FIRST_BOOT=yes` puts the marker on the system disk
  (`make-system-disk.sh`; the disk is made again when the choice
  changes). The default images do not have it. An installer can put it
  on the system it wrote with `MarkFirstBoot(Root)`.
- `firstboot` (root) asks for the language (`Region/Language`, kept
  for when programs are translated), the time zone (through the system
  settings service), the keyboard layouts, the first user (name, full
  name, password; an administrator), the computer's name
  (`Network/HostName`) and the network (`dhcp`, or `none`: eth0 left
  down). `--answers FILE` reads them as `key = value` lines (`language`,
  `timezone`, `keyboard`, `user`, `fullname`, `password`, `hostname`,
  `network`) for scripted images. It applies them, removes the marker
  and prints `firstboot: done: the system is set up`. On a system set
  up already it does nothing (`--force` sets it up anyway).
- In text mode `login` runs `firstboot --text` before its prompt (or
  the automatic login).
- In graphical mode the session manager (`Session.FirstBoot`) runs
  `/app/installer/installer --first-boot` when there is one, else a
  terminal with `firstboot --text`, before the login window:
  `session: first-boot setup started (PROGRAM)`, then `session:
  first-boot setup ended (status S)`. The installer's first-boot mode
  is its steps without disk setup; it ends by calling
  `ClearFirstBootMarker`.

## The test

`make installer-image-test` (`scripts/test-installer-image.py`) copies
the image and boots it twice under OVMF, as a USB disk on QEMU's xHCI
controller beside a virtio disk with an ext4 volume labelled `INTERNAL`:

- **Graphical**: the live medium's overlay, the internal disk not
  mounted, the live user logged in by itself, the desktop starting
  `liveinstaller` and that starting the installer. Until the installer
  program is on the image the test accepts liveinstaller's "not on this
  image" line instead and says so (`note: ... placeholder check`).
  Over the serial console (the live user, no password): FPOSLIVE is the
  system volume, INTERNAL is not mounted, a file written reads back,
  the package cache, the ESP files and `/etc/live-image` are there.
- **Text**: a copy whose `options.txt` adds `mode=text firstboot` (and
  has no menu): the console's banner, setup offered, then the
  first-boot questions answered over the serial line (a user, a time
  zone, `de,us`, a computer name), and the result checked (`id`,
  `hostname`, `timezone`, `keyboard`) in the live user's shell.

Last, both stick images and the internal disk must be byte for byte
what they were. It prints `INSTALLER IMAGE TEST PASSED`; `make test`
runs it after the RetroArch test, and the release build runs it before
making the release files.
