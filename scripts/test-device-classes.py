#!/usr/bin/env python3
# FreePascalOS
# Copyright (C) 2026 Brandon Scott
#
# This program is free software: you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with this program.  If not, see <https://www.gnu.org/licenses/>.

"""
The device classes in QEMU (docs/architecture/device-classes.md): a
machine with tools/AcpiPowerTest's batteries and thermal zones as an
SSDT, a USB stick on xHCI, a CD drive on the AHCI controller, an SD card
on sdhci-pci and a virtio-rng device, and checks that

  - the power supplies (the batteries, the AC adapter) and the thermal
    zones are class devices with Linux's attributes, and powerstat reads
    the supplies through the class;
  - the USB stick (usb-storage's Bulk-Only commands) and the CD drive
    (AHCI's ATAPI) are SCSI devices H:C:T:L with QEMU's INQUIRY, the
    CD's empty tray read through REQUEST SENSE (not ready, medium not
    present) and its commands counted;
  - the SD host is mmc0 (sdhci-pci) and its card mmc0:RRRR with the
    CID's fields;
  - an eMMC (QEMU's emmc) on a second sdhci-pci comes up as an MMC
    card (Drivers.Mmc.MmcCard: CMD1, the extended CSD, the bus width
    checked by reading it again), its class device of type MMC, and its
    disk reads;
  - virtio-rng is an entropy source whose bytes are credited, the
    processor's generator another, and the pool ready;
  - rfkill runs (no radios here).

    test-device-classes.py <esp-directory> <system-disk-image>

Prints "DEVICE CLASSES TEST PASSED" and exits with 0 when every check
passed. MEMORY sets the guest's memory (default 2G).
"""
import os
import re
import shutil
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from serial_machine import SerialMachine, write_options  # noqa: E402

esp_directory, system_disk = sys.argv[1], sys.argv[2]
scripts = os.path.dirname(os.path.abspath(__file__))
root = os.path.dirname(scripts)
build_directory = os.path.dirname(esp_directory)
work = os.path.abspath(os.path.join(build_directory, 'device-classes-test'))
shutil.rmtree(work, ignore_errors=True)
os.makedirs(work)
esp = os.path.join(work, 'esp')
shutil.copytree(esp_directory, esp)
write_options(esp, 'mode=text autologin=root\n')
esp_image = os.path.join(work, 'esp.img')
subprocess.run([os.path.join(scripts, 'make-disk-image.sh'), esp, esp_image], check=True,
               stdout=subprocess.DEVNULL)
shutil.copy(system_disk, os.path.join(work, 'system.img'))
EMMC_MARKER = b'EMMC-CARD-TEST\n'
for name, size in (('stick.img', 16 << 20), ('sd.img', 64 << 20), ('emmc.img', 64 << 20)):
    with open(os.path.join(work, name), 'wb') as image:
        image.truncate(size)
        if name == 'emmc.img':
            image.write(EMMC_MARKER)
subprocess.run(['python3', '-I', os.path.join(root, 'tools/AcpiPowerTest/make-table.py'),
                os.path.join(work, 'power.aml'), '--ssdt'], check=True, stdout=subprocess.DEVNULL)

machine = SerialMachine(work, 'DEVICE CLASSES', [
    '-drive', 'format=raw,file=' + esp_image,
    '-drive', 'format=raw,file=' + os.path.join(work, 'system.img'),
    '-acpitable', 'file=' + os.path.join(work, 'power.aml'),
    '-device', 'qemu-xhci,id=xhci',
    '-drive', 'if=none,id=stick,format=raw,file=' + os.path.join(work, 'stick.img'),
    '-device', 'usb-storage,bus=xhci.0,port=1,drive=stick',
    # An empty CD drive on the board's AHCI controller.
    '-drive', 'if=none,id=cd,media=cdrom',
    '-device', 'ide-cd,drive=cd,bus=ide.2',
    '-device', 'sdhci-pci', '-drive', 'if=none,id=sd,format=raw,file=' + os.path.join(work, 'sd.img'),
    '-device', 'sd-card,drive=sd',
    # QEMU gives each card the first host with a free bus, in order.
    '-device', 'sdhci-pci', '-drive', 'if=none,id=emmc,format=raw,file=' + os.path.join(work, 'emmc.img'),
    '-device', 'emmc,drive=emmc',
    '-device', 'virtio-rng-pci'], memory=os.environ.get('MEMORY', '2G'))
machine.wait_for_shell()
check = machine.check
shell = machine.shell
# The hwrng thread's first reads, the USB stick's enumeration.
machine.collect(8)


def class_ids(text, kind):
    """The class devices of kind ("Power supply") that devices find
    listed: their identifiers (class/N) and their lines."""
    return [(match.group(1), match.group(0)) for match in
            re.finditer(r'[^\n]*' + re.escape(kind) + r'[^\n]*\[(class/\d+)\]', text)]


def find(kind, marker):
    text = shell('devices find "%s"' % kind, marker)
    return class_ids(text, kind), text


def show(identifier, marker):
    return shell('devices show ' + identifier, marker)


def attribute(text, name):
    match = re.search(r'^\s*' + re.escape(name) + r':[ \t]*([^\n]*)$', text, re.M)
    return match.group(1).strip() if match else None


supplies, text = find('Power supply', 'SUPPLIES')
check('the batteries and the AC adapter are power supplies',
      any('Battery' in line for _, line in supplies) and any('Mains' in line for _, line in supplies), text)
battery = next((identifier for identifier, line in supplies if 'Battery' in line), None)
if battery:
    text = show(battery, 'BATTERY')
    check('a battery has Linux\'s status, capacity and technology',
          attribute(text, 'status') in ('Charging', 'Discharging', 'Full', 'Not charging', 'Unknown') and
          attribute(text, 'capacity') is not None and attribute(text, 'technology') is not None, text)
text = shell('powerstat', 'POWERSTAT')
check('powerstat reads the supplies through the class', 'DONE 0' in text and re.search(r'BAT\w*', text), text)

zones, text = find('Thermal zone', 'ZONES')
check('the thermal zones are class devices', any('thermal_zone' in line for _, line in zones), text)
if zones:
    text = show(zones[0][0], 'ZONE')
    temperature = attribute(text, 'temp')
    check('a thermal zone has its temperature in millidegrees',
          temperature is not None and re.match(r'-?\d+$', temperature), text)

scsi, text = find('SCSI device', 'SCSI')
check('the stick and the CD drive are SCSI devices', len(scsi) >= 2, text)
check('each under the device that published it', 'Device files and interfaces' not in
      ''.join(show(identifier, 'PLACE' + identifier.split('/')[1]) for identifier, _ in scsi), text)
transports = {}
for identifier, _ in scsi:
    detail = show(identifier, 'SCSI' + identifier.split('/')[1])
    transports[attribute(detail, 'transport')] = detail
check('usb-storage\'s stick has QEMU\'s INQUIRY', 'usb-storage' in transports and
      attribute(transports['usb-storage'], 'vendor') == 'QEMU', str(list(transports)))
cd = transports.get('ahci', '')
check('AHCI\'s CD drive is a CD-ROM with QEMU\'s INQUIRY',
      attribute(cd, 'type') in ('5', 'CD-ROM') and attribute(cd, 'vendor') == 'QEMU', cd)
check('its empty tray read through REQUEST SENSE (not ready)',
      'Not Ready' in cd or 'Medium not present' in cd, cd)
requests = attribute(cd, 'iorequest_cnt')
check('its commands are counted', requests is not None and requests.isdigit() and int(requests) > 0, cd)

hosts, text = find('Card host', 'HOSTS')
check('the SD host is mmc0 (sdhci-pci)', any('mmc0' in line for _, line in hosts) and
      (not hosts or attribute(show(hosts[0][0], 'HOST'), 'driver') == 'sdhci-pci'), text)
cards, text = find('Memory card', 'CARDS')
check('the card is mmc0:RRRR', any(re.search(r'mmc0:[0-9a-f]{4}', line) for _, line in cards), text)
if cards:
    detail = show(cards[0][0], 'CARD')
    check('the card has the CID\'s fields', attribute(detail, 'manfid') is not None and
          attribute(detail, 'oemid') is not None and attribute(detail, 'cid') is not None, detail)

log = machine.received.decode('utf-8', 'replace')
emmc = re.search(r'\[sdhci\] (disk\d+): MMC card "[^"]*", 64 MiB, on [^\n]*', log)
check('the eMMC came up as an MMC card of 64 MiB', emmc is not None,
      '\n'.join(line for line in log.splitlines() if '[sdhci]' in line))
mmc_cards = [identifier for identifier, _ in cards if attribute(show(identifier, 'KIND' + identifier.split('/')[1]),
                                                                 'type') == 'MMC']
check('its memory card is of type MMC', len(mmc_cards) == 1, text)
if mmc_cards:
    detail = show(mmc_cards[0], 'MMCCARD')
    check('it has the MMC CID\'s fields and no SCR', attribute(detail, 'prv') is not None and
          attribute(detail, 'name') is not None and attribute(detail, 'scr') is None, detail)
if emmc:
    text = shell('head -c 15 /dev/' + emmc.group(1), 'EMMCREAD', 30)
    check('its disk reads', 'EMMC-CARD-TEST' in text, text)

sources, text = find('Entropy source', 'SOURCES')
rng = next((identifier for identifier, line in sources if 'virtio_rng' in line), None)
check('virtio-rng is an entropy source', rng is not None, text)
check('so is the processor\'s generator', any(re.search(r'rdseed|rdrand', line) for _, line in sources), text)
if rng:
    detail = show(rng, 'RNG')
    credited = attribute(detail, 'bits_credited')
    check('its bytes are read and credited', credited is not None and credited.isdigit() and int(credited) > 0,
          detail)
text = shell('rfkill list', 'RFKILL')
check('rfkill runs', 'DONE 0' in text, text)

machine.power_off()
machine.finish()
for name in ('system.img', 'esp.img', 'stick.img', 'sd.img', 'emmc.img'):
    os.remove(os.path.join(work, name))
