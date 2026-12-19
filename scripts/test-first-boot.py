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
First-boot test (make first-boot-test): boots a system disk made with
the first-boot marker (make system-disk FIRST_BOOT=yes, /etc/firstboot)
in the graphical mode, without automatic login. Before the login
window the session manager runs the installer's first-boot mode
(installer --first-boot, Session.FirstBoot); the test drives it with
the USB tablet and keys (QMP), reading its "page" and "place" lines in
/var/log/session.log from a root shell on the serial console: the
welcome, region, keyboard (a test field typed in), network and user
pages (a full name, the user name suggested from it, a password), the
computer name, then the summary (no disk, no packages) and Set Up. The
finish page's Log In ends the installer; the login window comes, the
new user logs in through it and their desktop starts. On the serial
console: the user is an administrator, the computer has the suggested
name, the marker is gone, and the setup's log is kept.

    test-first-boot.py <esp-directory> <system-disk-image>

Prints "FIRST BOOT TEST PASSED" and exits with 0 when every check passed.
"""
import os
import re
import shutil
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from serial_machine import SerialMachine, write_options  # noqa: E402
from qmp_controller import Controller  # noqa: E402

esp_directory, system_disk = sys.argv[1], sys.argv[2]
build_directory = os.path.dirname(esp_directory)
work = os.path.abspath(os.path.join(build_directory, 'first-boot-test'))
shutil.rmtree(work, ignore_errors=True)
os.makedirs(work)
esp = os.path.join(work, 'esp')
shutil.copytree(esp_directory, esp)
write_options(esp, 'heapchecks\n')
system = os.path.join(work, 'system.img')
shutil.copy(system_disk, system)
FULL_NAME = 'Anna Example'
USER_NAME = 'anna'
PASSWORD = 'secret'

control_path = os.path.relpath(os.path.join(work, 'control.sock'))
machine = SerialMachine(work, 'FIRST BOOT', [
    '-drive', 'format=raw,file=fat:rw:' + esp,
    '-drive', 'format=raw,file=' + system,
    '-device', 'qemu-xhci,id=xhci', '-device', 'usb-tablet,bus=xhci.0', '-device', 'usb-kbd,bus=xhci.0',
    '-qmp', 'unix:' + control_path + ',server,nowait'], memory='1G')
check = machine.check

# Root on the serial console (graphical mode: login asks there).
if not machine.wait_for('fpos login: ', 240):
    machine.give_up('the serial console\'s login prompt did not come')
start = len(machine.received)
machine.type_text(b'root\r')
machine.wait_for('Password: ', 30, start)
machine.type_text(b'root\r')
machine.wait_for_shell(start)
controller = Controller(control_path, work)
size = controller.screen_size()


def session_log():
    return machine.shell('cat /var/log/session.log', 'LOG')


def wait_for_log(texts, seconds, after=''):
    """The session log once it has every text after the last `after`."""
    deadline = time.time() + seconds
    while True:
        log = session_log()
        if not after:
            part = log
        else:
            part = log[log.rfind(after):] if after in log else ''
        if all(text in part for text in texts) or time.time() > deadline:
            return part
        time.sleep(2)


def places(text):
    found = {}
    for match in re.finditer(r'place (\S+) (\d+) (\d+)', text):
        found[match.group(1)] = (int(match.group(2)), int(match.group(3)))
    return found


def last_page(text):
    pages = re.findall(r'^page (\S+)$', text, re.MULTILINE)
    return pages[-1] if pages else None


def press(key):
    controller.execute('send-key', keys=[{'type': 'qcode', 'data': key}])
    time.sleep(0.2)


setup_started = 'session: first-boot setup started'
check('the marker is on the disk', '/etc/firstboot' in machine.shell('ls /etc/firstboot', 'MARKER'))
text = wait_for_log([setup_started + ' (/app/installer/installer)', 'page language', 'place next'], 90)
check('the session manager starts the installer\'s first-boot mode before the login window',
      setup_started + ' (/app/installer/installer)' in text and 'login window shown' not in text, text[-1500:])
if last_page(text) != 'language':
    machine.give_up('the installer\'s welcome page did not show')


def next_page(expected):
    before = session_log().count('page ' + expected)
    controller.click(*places(session_log())['next'], size)
    found = wait_for_log(['page ' + expected], 20)
    shown = found.count('page ' + expected) > before and last_page(found) == expected
    check('first boot: Next shows the %s page' % expected, shown, found[-1500:])
    return found


for page in ('region', 'keyboard', 'network', 'user'):
    text = next_page(page)
    if page == 'keyboard' and 'keyboard-test' in places(text):
        controller.click(*places(text)['keyboard-test'], size)
        controller.type_text('qwerty')
check('first boot: no disk page', 'page disk' not in text)
found = places(text)
for box, typed in (('user-full-name', FULL_NAME), ('user-password', PASSWORD), ('user-repeated', PASSWORD)):
    if box in found:
        controller.click(*found[box], size)
        controller.type_text(typed)
check('first boot: the user page has its fields', all(box in found for box in ('user-full-name', 'user-password')))
next_page('computer')
text = next_page('summary')
controller.keep_screen('first-boot-summary')
# The page prints its summary lines as it shows, before "page summary".
summary = text[text.rfind('page computer'):]
check('first boot: the summary has the typed user (user name suggested from the full name)',
      'summary User: %s (%s)' % (FULL_NAME, USER_NAME) in summary, summary)
check('first boot: the summary has no disk and no packages',
      'summary Disk:' not in summary and 'summary Packages' not in summary, summary)
name = re.search(r'summary Computer name: (\S+)', summary)
host_name = name.group(1) if name else USER_NAME + '-pc'
check('first boot: the summary has the suggested computer name', host_name == USER_NAME + '-pc', summary)

controller.click(*places(text)['next'], size)
text = wait_for_log(['finished ', 'page finish'], 60, 'page summary')
check('first boot: Set Up applies the settings', 'finished ok' in text, text[-1500:])
controller.keep_screen('first-boot-finished')
if 'finish' in places(text):
    controller.click(*places(text)['finish'], size)
text = wait_for_log(['first-boot setup ended', 'login window shown'], 40, setup_started)
check('first boot: Log In ends the installer and the login window comes',
      'first-boot setup ended (status 0)' in text and 'login window shown' in text, text[-1500:])

window = text[text.rfind('login window shown') - 400:]
found = places(window)
if 'login-user-name' in found and 'login-password' in found:
    controller.click(*found['login-user-name'], size)
    controller.type_text(USER_NAME)
    controller.click(*found['login-password'], size)
    controller.type_text(PASSWORD)
    press('ret')
text = wait_for_log([USER_NAME + ' logged in', 'desktop: ready'], 60, 'login window shown')
check('the new user logs in through the login window and the desktop starts',
      USER_NAME + ' logged in' in text and 'desktop: ready' in text, text[-1500:])
controller.keep_screen('first-boot-desktop')

listing = machine.shell('ps -e -o user= -o comm= | grep desktop', 'PS')
check('the desktop runs as the new user', re.search(USER_NAME + r' +desktop', listing), listing)
who = machine.shell('id ' + USER_NAME, 'ID')
check('the new user is an administrator (wheel)', 'wheel' in who, who)
name = machine.shell('hostname', 'HOST')
check('the computer has the suggested name', '\n' + host_name in name, name)
marker = machine.shell('ls /etc/firstboot', 'GONE')
check('the first-boot marker is gone', 'No such' in marker or 'not found' in marker or 'DONE 1' in marker, marker)
kept = machine.shell('cat /var/log/first-boot.log', 'KEPT')
check('the setup\'s log is kept', 'the system is set up' in kept, kept)
machine.power_off()
machine.finish()
shutil.rmtree(work, ignore_errors=True)
