# Hardware reports

A hardware report writes down what a machine is made of and what
FreePascalOS's drivers made of it. It is written onto the USB stick the
machine started from, so you can boot the stick on several computers,
then copy the reports off and send them to whoever is writing the
drivers. Making one only reads from the hardware and changes nothing on
the machine.

## Making a report from the boot menu

1. Make the USB stick (`make usb-image`, then write
   `build/amd64/usb.img` to the stick: [Building.md](Building.md), "Real
   hardware").
2. Boot the computer from the stick. In the boot menu, choose **Write a
   hardware report onto this stick, then power off** (press its number).
   That choice boots with `mode=report gpu=safe`: the
   firmware's framebuffer only, and nothing starts but the report.
3. The screen shows each step as it runs. At the end it shows where the
   report went, how big it is and how much room is left on the stick for
   more. After 20 seconds the machine powers itself off.
4. Do the same on the next computer. Every report gets a folder of its
   own, so nothing is overwritten.

If a computer hangs while the report is running, it still powers off
after 5 minutes, and `report.txt` holds what was read up to then and the
step it stopped at. On the boot after that, the report also brings back
the hung boot's log (`boot-logs/`).

A running system can make one too: `su -c hwreport` writes the same
folder. With `-o DIRECTORY` it goes somewhere else.

## Where the reports go

On the stick's FAT partition (label `FPOSBOOT`, the one any computer can
read), in `FreePascalOS\reports\`, one folder for each report:

    FreePascalOS\reports\report-20261223-181500-Framework-Laptop-16\
    FreePascalOS\reports\report-20261223-183012-Micro-Star-Raider-GE76-12UE\

The name is the date and time from the machine's clock, then the maker
and model from the firmware (SMBIOS), as letters and digits joined by
`-`. When that is longer than 40 characters, only the first word of the
maker is kept, and a name never has more than 48. If a folder with the same name is
already there (for example because a clock is wrong), `-2`, `-3` and so
on are added to the name.

## How much fits

The FAT partition is 256 MiB and also holds the boot files, which leaves
about 245 MiB for reports. A report is about 0.5 MiB in QEMU and a few
MiB on a laptop. Most of a laptop report is its ACPI tables, its video
BIOS images and the earlier boots' logs. So one stick holds dozens of
reports. A single report never takes more than 48 MiB.

If the stick runs out of room, the report writes what fits. Its
`report.txt` then starts with a note that says so, and the index lists
the files that were not written. The screen says so too, and the
machine still powers off. Copy the reports off the stick to make room.

## What is in a report

`report.txt` starts with the **driver coverage** summary. It lists every
device the system found (PCI, USB devices and interfaces, ACPI, I2C and
HID, HD Audio codecs, and so on) with its ids, the driver that took it,
and its state. It lists the devices with no driver, and the ones whose
driver failed, first. Next comes the **index**: every file in the folder,
with its size and what it is. Then come the sections: the machine and
firmware, processor, memory map, displays and EDIDs, video BIOS, ACPI
tables, platform devices and their resources, USB, HD Audio codecs,
input devices, storage, firmware files, Wi-Fi and Bluetooth, Thunderbolt
and USB4, TPM, battery and embedded controller, SMBus, sensors, PCI
functions, hardware errors, and the kernel log.

The other files:

| Files | What they are |
| --- | --- |
| `devices.txt`, `devices.json` | the device tree, as the Device Manager shows it |
| `usb/usb-PLACE.txt`, `.bin` | each USB device's descriptors, as `lsusb -v` shows them, and as the device sent them |
| `hdaudio/codec-*.txt`, `.bin` | each HD Audio codec's dump, laid out as Linux's `/proc/asound/card*/codec#*` |
| `hid/*.bin`, `.txt` | HID report descriptors (keyboards, touchpads, touchscreens...), raw and decoded |
| `storage/*.bin` | NVMe identify data, SATA IDENTIFY, SD card registers |
| `acpi/*.dat` | the ACPI tables (`iasl -d` disassembles them) |
| `smbios*.bin` | the SMBIOS tables (`dmidecode --from-dump`) |
| `edid-*.bin`, `vbios-*.rom`, `vbt-*.bin`, `opregion-*.bin`, `amdgpu-*` | display and graphics card data |
| `kernel.log`, `boot-logs/` | this boot's kernel log and the earlier boots' |

Serial numbers are kept in these files, because a driver developer
needs the exact device. To share a report publicly, the Device Manager's
report (`devices report`) replaces them with placeholders.

Details for developers: docs/architecture/real-hardware.md, "Trying
drivers on a real PC".
