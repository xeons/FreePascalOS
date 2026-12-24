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
The boot menu's hardware report (mode=report) in QEMU, end to end
(docs/hardware-reports.md, docs/architecture/real-hardware.md). Makes a
USB stick image as make-usb-image.sh does (its options.txt: mode=report
gpu=safe), boots it on q35 from a USB stick on an xHCI controller, with
a USB keyboard and tablet, an HD Audio controller with an output codec,
an NVMe drive, a SATA disk and an e1000e adapter, waits for the machine
to power off by itself, then takes the stick's FAT partition apart
(mtools) and checks the report folder:

- one folder, reports/report-YYYYMMDD-HHNNSS-MACHINE (QEMU's SMBIOS
  maker and product, made safe for FAT);
- report.txt: the driver coverage summary first (with the devices
  without a driver), the index of the files with the total size, and
  the sections (USB tree and descriptors, HD Audio codecs, input
  devices, storage identify data, firmware requests, Wi-Fi and
  Bluetooth, TPM, SMBus);
- the files: usb/*.txt (lsusb -v style) and .bin, hdaudio/codec-*.txt
  and .bin, hid/usb-*.bin and .txt (the keyboard's report descriptor),
  storage/ (NVMe identify controller and namespace, ATA IDENTIFY),
  devices.txt, acpi/, kernel.log;
- the screen's last words: where the report went and the room left.

Prints the report's size and the room left on the stick's FAT
partition (256 MiB, shared with the boot files).

    test-hwreport.py <esp-directory> <system-disk-image>

Exits with 0 when every check passed.
"""
import glob
import os
import re
import shutil
import subprocess
import sys
import time

esp_directory, system_disk = sys.argv[1], sys.argv[2]
build_directory = os.path.dirname(os.path.abspath(esp_directory))
root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

firmware_code = '/usr/share/edk2/x64/OVMF_CODE.4m.fd'
firmware_variables = '/usr/share/edk2/x64/OVMF_VARS.4m.fd'
for candidate in ('/usr/share/OVMF/x64/OVMF_CODE.4m.fd', '/usr/share/OVMF/OVMF_CODE.fd'):
    if not os.path.exists(firmware_code):
        firmware_code = candidate
for candidate in ('/usr/share/OVMF/x64/OVMF_VARS.4m.fd', '/usr/share/OVMF/OVMF_VARS.fd'):
    if not os.path.exists(firmware_variables):
        firmware_variables = candidate

work = os.path.join(build_directory, 'hwreport-qemu-test')
shutil.rmtree(work, ignore_errors=True)
os.makedirs(work)
usb_files = os.path.join(work, 'usb-files')
os.makedirs(usb_files)
with open(os.path.join(usb_files, 'options.txt'), 'w') as options:
    options.write(('mode=report gpu=safe ' + os.environ.get('TEST_KERNEL_OPTIONS', '')).strip() + '\n')

stick = os.path.join(work, 'stick.img')
system_mib = os.path.getsize(system_disk) // (1024 * 1024)
environment = dict(os.environ, USB_IMAGE_MIB=str(system_mib + 256 + 64))
subprocess.run([os.path.join(root, 'scripts', 'make-usb-image.sh'), esp_directory, system_disk, usb_files, stick],
               check=True, env=environment)
for name, mib in (('nvme.img', 64), ('sata.img', 64)):
    with open(os.path.join(work, name), 'wb') as disk:
        disk.truncate(mib * 1024 * 1024)
shutil.copy(firmware_variables, os.path.join(work, 'vars.fd'))

accelerator = 'kvm:tcg' if os.access('/dev/kvm', os.R_OK | os.W_OK) else 'tcg'
serial_log = os.path.join(work, 'serial.log')


def boot(serial_path):
    """Boots the stick; True when the machine powered off by itself
    (not at once: QEMU failing to start is not a power off)."""
    started = time.time()
    qemu = subprocess.Popen([
        'qemu-system-x86_64', '-machine', 'q35,accel=' + accelerator, '-cpu', 'max', '-m', '2G', '-smp', '2',
        '-drive', 'if=pflash,format=raw,readonly=on,file=' + firmware_code,
        '-drive', 'if=pflash,format=raw,file=' + os.path.join(work, 'vars.fd'),
        '-device', 'qemu-xhci,id=xhci',
        '-drive', 'if=none,id=stick,format=raw,file=' + stick,
        '-device', 'usb-storage,bus=xhci.0,drive=stick,bootindex=0',
        '-device', 'usb-kbd,bus=xhci.0',
        '-device', 'usb-tablet,bus=xhci.0',
        '-audiodev', 'none,id=audio0', '-device', 'intel-hda', '-device', 'hda-output,audiodev=audio0',
        '-drive', 'if=none,id=nvme0,format=raw,file=' + os.path.join(work, 'nvme.img'),
        '-device', 'nvme,drive=nvme0,serial=HWREPORT01',
        '-drive', 'if=none,id=sata0,format=raw,file=' + os.path.join(work, 'sata.img'),
        '-device', 'ide-hd,drive=sata0,bus=ide.1',
        '-netdev', 'user,id=net0', '-device', 'e1000e,netdev=net0',
        '-serial', 'file:' + serial_path,
        '-display', 'none', '-no-reboot'],
        stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
        stderr=open(os.path.join(work, 'qemu-errors.log'), 'ab'))
    try:
        finished = qemu.wait(int(os.environ.get('HWREPORT_TEST_SECONDS', '900'))) == 0
    except subprocess.TimeoutExpired:
        finished = False
        qemu.kill()
        qemu.wait()
    seconds = time.time() - started
    return finished and seconds > 20, seconds


def plain_log(path):
    with open(path, 'rb') as saved:
        return re.sub(r'\x1b\[[0-9;]*m', '', saved.read().decode('utf-8', 'replace'))


# The stick's FAT partition: 1 MiB in, 256 MiB long.
esp = os.path.join(work, 'esp.fat')


def take_partition_out():
    subprocess.run(['dd', 'if=' + stick, 'of=' + esp, 'bs=1M', 'skip=1', 'count=256', 'status=none'], check=True)


def put_partition_back():
    subprocess.run(['dd', 'if=' + esp, 'of=' + stick, 'bs=1M', 'seek=1', 'conv=notrunc', 'status=none'], check=True)


def free_bytes():
    listing = subprocess.run(['mdir', '-i', esp, '::/'], capture_output=True, text=True).stdout
    found = re.search(r'([\d ]+) bytes free', listing)
    return int(found.group(1).replace(' ', '')) if found else 0


def copy_reports(target):
    os.makedirs(target)
    subprocess.run(['mcopy', '-s', '-n', '-i', esp, '::/FreePascalOS/reports/*', target],
                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    return sorted(os.listdir(target))


def folder_size(path):
    total = 0
    count = 0
    for directory, _, names in os.walk(path):
        for name in names:
            total += os.path.getsize(os.path.join(directory, name))
            count += 1
    return total, count


checks = []
powered_off, seconds = boot(serial_log)
checks.append((f'the machine powers off by itself ({seconds:.0f} seconds)', powered_off))
log = plain_log(serial_log)
take_partition_out()
reports = os.path.join(work, 'reports')
folders = copy_reports(reports)
checks.append(('one report folder on the stick (' + ', '.join(folders) + ')', len(folders) == 1))
folder = os.path.join(reports, folders[0]) if folders else reports
checks.append(('named report-DATE-TIME-MACHINE',
               bool(folders) and re.fullmatch(r'report-\d{8}-\d{6}-QEMU-[A-Za-z0-9-]+', folders[0]) is not None))


def read(name):
    try:
        with open(os.path.join(folder, name), 'r', encoding='utf-8', errors='replace') as source:
            return source.read()
    except OSError:
        return ''


def files(pattern):
    return glob.glob(os.path.join(folder, pattern))


report = read('report.txt')
checks.append(('report.txt is written', report != ''))
coverage = report.find('Driver coverage')
index = report.find('Files of this report')
checks.append(('the driver coverage summary comes first', 0 <= coverage < 400))
checks.append(('with the devices without a driver and the failed ones',
               'No driver:' in report and 'Driver failed, waiting or disabled:' in report))
checks.append(('the PCI functions are in it with their ids', re.search(r'pci:v8086d29C0', report) is not None))
checks.append(('the USB devices too (the QEMU keyboard 0627:0001)', 'usb:v0627p0001' in report))
checks.append(('then the index of the files with their total size', coverage < index and 'In all' in report))
for title in ('USB devices', 'HD Audio codecs', 'Input devices', 'Storage controllers and cards',
              'Firmware files the drivers asked for', 'Wi-Fi and Bluetooth', 'TPM', 'SMBus controllers'):
    checks.append(('the section ' + title, title in report))
checks.append(('the hub tree has the root ports and speeds',
               re.search(r'Port 1-\d+ +0627:0001 .*high speed \(480 Mb/s\)', report) is not None))

usb_texts = files('usb/*.txt')
checks.append((f'usb/: a text file a device ({len(usb_texts)})', len(usb_texts) >= 2))
checks.append(('in lsusb -v style', any('Device Descriptor:' in open(path).read() and
                                        'Endpoint Descriptor:' in open(path).read() for path in usb_texts)))
checks.append(('usb/: the raw descriptors', len(files('usb/*.bin')) >= 2))
codecs = files('hdaudio/codec-*.txt')
checks.append((f'hdaudio/: the codec dumped ({len(codecs)})', len(codecs) >= 1))
codec = open(codecs[0]).read() if codecs else ''
checks.append(('as the codec proc file: ids, nodes, pins',
               'Vendor Id:' in codec and 'Node 0x' in codec and 'Pin Default' in codec))
checks.append(('hdaudio/: the raw answers', len(files('hdaudio/codec-*.bin')) >= 1))
checks.append(('hid/: the keyboard''s and tablet''s report descriptors', len(files('hid/usb-*.bin')) >= 2))
checks.append(('decoded, and the keyboard named one', 'keyboard' in report and len(files('hid/usb-*.txt')) >= 2))
checks.append(('storage/: NVMe identify controller and namespace',
               len(files('storage/*nvme-identify-controller.bin')) == 1 and
               len(files('storage/*nvme-identify-namespace.bin')) >= 1))
checks.append(('with its serial in the report', 'HWREPORT01' in report))
checks.append(('storage/: the SATA disk''s IDENTIFY', len(files('storage/*ata-identify.bin')) >= 1))
checks.append(('devices.txt and devices.json', read('devices.txt') != '' and read('devices.json') != ''))
checks.append(('the ACPI tables', len(files('acpi/*.dat')) >= 3))
# The service's console is the screen; the kernel log (serial) has the
# service's start and the power off.
checks.append(('the screen says where the report went and the room left',
               'Report written: /volumes/' in log and 'Left on the volume for more reports' in log))
size, count = folder_size(folder)
free_after_first = free_bytes()
print(f'report: {folder} ({size / 1024:.0f} KiB in {count} files)')
print(f"stick FAT partition after it: {free_after_first} bytes free")

# A second boot with the stick nearly full (about 6 MiB left: 4 MiB the
# report leaves free, 2 MiB kept for report.txt): what fits is written,
# report.txt says what is missing, the screen too, and the machine still
# powers off. The first report stays as it was.
filler = os.path.join(work, 'filler.bin')
with open(filler, 'wb') as stuffing:
    stuffing.truncate(max(free_after_first - 6 * 1024 * 1024 - 64 * 1024, 0))
subprocess.run(['mcopy', '-i', esp, filler, '::/filler.bin'], check=True)
os.remove(filler)
put_partition_back()
second_log_path = os.path.join(work, 'serial-full.log')
powered_off, seconds = boot(second_log_path)
checks.append((f'nearly full: the machine still powers off ({seconds:.0f} seconds)', powered_off))
second_log = plain_log(second_log_path)
take_partition_out()
second_reports = os.path.join(work, 'reports-full')
second_folders = copy_reports(second_reports)
checks.append(('nearly full: a second folder beside the first, the first kept',
               len(second_folders) == 2 and bool(folders) and folders[0] in second_folders and
               folder_size(os.path.join(second_reports, folders[0]))[0] == size))
new_folders = [name for name in second_folders if name not in folders]
second_folder = os.path.join(second_reports, new_folders[0]) if new_folders else second_reports
try:
    with open(os.path.join(second_folder, 'report.txt'), encoding='utf-8', errors='replace') as source:
        second_report = source.read()
except OSError:
    second_report = ''
checks.append(('nearly full: report.txt is written and says first that room ran out',
               second_report.startswith('NOTE: the volume ran out of room')))
checks.append(('nearly full: it names what was not written', 'Not written:' in second_report and
               'no room left on the volume' in second_report))
second_size, second_count = folder_size(second_folder)
checks.append((f'nearly full: the report kept within the room ({second_size} bytes)',
               0 < second_size < 3 * 1024 * 1024))
checks.append(('nearly full: the screen says so', 'ran out of room' in second_log))
print(f'nearly full: {second_folder} ({second_size / 1024:.0f} KiB in {second_count} files), '
      f'{free_bytes()} bytes free after it')

failed = 0
for name, passed in checks:
    print(('ok    ' if passed else 'FAIL  ') + name)
    if not passed:
        failed += 1
print(f'{len(checks)} checks, {failed} failed (serial logs: {serial_log}, {second_log_path})')
sys.exit(1 if failed else 0)
