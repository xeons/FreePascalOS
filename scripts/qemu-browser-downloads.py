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

"""Links that download, in the real browser (make browser-downloads-qemu-test):
a navigation whose response is a download leaves the tab on its page.

Boots the system under QEMU (KVM when ACCEL=kvm) with root's shell on
the serial port, serves pages from here (http://10.0.2.2:PORT, QEMU's
user network) and starts the browser on a local page (file:, its own
site: links from it to the served pages are cross-site, so the
navigation starts in another content process, as vimm.net's download
links go to a download site). Each link is a coloured band, found on the
screen and clicked:

  from the local page (cross-site): an attachment (a dl.php with
  Content-Disposition, as the real site), a redirect (302) to one, an
  application/zip without a disposition; then a link to the served page
  (a document: the tab moves to it, a second content process);
  on the served page (same site): an attachment, a redirect to one,
  application/octet-stream, a text file with the download attribute;
  then Alt+Left.

Checks: every download finishes under the right name (the browser says
so, and the file is in the Downloads folder with the bytes served); no page
"Cannot display the page" (title or location of a download); the page
stays on the screen, its title the last told; no content process is
started for the cross-site downloads (the provisional one is never
committed); the served page is a second process; Back goes from it to
the local page (no entry was added for a download). Exits with 1 when
a check failed.

    qemu-browser-downloads.py ESP-DIRECTORY SYSTEM-DISK
"""

import functools
import http.server
import importlib.util
import os
import re
import sys
import threading
import time

REPOSITORY = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
_smoke_spec = importlib.util.spec_from_file_location('qemu_browser_smoke',
                                                     os.path.join(REPOSITORY, 'scripts', 'qemu-browser-smoke.py'))
smoke = importlib.util.module_from_spec(_smoke_spec)
_smoke_spec.loader.exec_module(smoke)

# Each link: its band's colour (on the screen), what it points to.
LOCAL_LINKS = [
    ('ff0000', '/files/dl.php?n=1'),
    ('00c000', '/go?n=2'),
    ('0000ff', '/blob.zip'),
    ('ff00ff', '/served.html'),
]
SERVED_LINKS = [
    ('00ffff', '/attach'),
    ('ffff00', '/redirect'),
    ('804000', '/raw.bin'),
    ('008080', '/notes.txt', 'Named Copy.txt'),
]
# The downloads, in the order clicked: the name the browser gives, the bytes.
EXPECTED = [
    ('Cross Site Game.md.zip', b'PK cross'),
    ('Cross Redirect.zip', b'PK redirected'),
    ('blob.zip', b'PK blob'),
    ('Same Site.zip', b'PK same'),
    ('Same Redirect.zip', b'PK same redirected'),
    ('raw.bin', b'raw bytes'),
    ('Named Copy.txt', b'plain text'),
]
LOCAL_BACKGROUND = 'f0e0c0'
SERVED_BACKGROUND = 'c0e0f0'


def band(colour, href, download=None):
    attribute = ' download="%s"' % download if download else ''
    return ('<a href="%s"%s style="display:block;height:70px;margin:6px 0;background:#%s">%s</a>'
            % (href, attribute, colour, href))


def page(title, background, links, base):
    return ('<!DOCTYPE html><html><head><meta charset="utf-8"><title>%s</title></head>'
            '<body style="margin:0;background:#%s">%s</body></html>'
            % (title, background, ''.join(band(link[0], base + link[1], *link[2:]) for link in links))).encode()


class Handler(http.server.BaseHTTPRequestHandler):
    port = 0

    def log_message(self, *arguments):
        pass

    def reply(self, status, fields, body=b''):
        self.send_response(status)
        for name, value in fields:
            self.send_header(name, value)
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def attachment(self, name, body, kind='application/x-zip-compressed'):
        self.reply(200, [('Content-Type', kind), ('Content-Disposition', 'attachment; filename="%s"' % name)], body)

    def do_GET(self):
        base = 'http://10.0.2.2:%d' % self.port
        path = self.path
        if path == '/local.html':
            self.reply(200, [('Content-Type', 'text/html')], page('Local Downloads', LOCAL_BACKGROUND, LOCAL_LINKS, base))
        elif path == '/served.html':
            self.reply(200, [('Content-Type', 'text/html')], page('Served Downloads', SERVED_BACKGROUND, SERVED_LINKS, ''))
        elif path == '/files/dl.php?n=1':
            self.attachment('Cross Site Game.md.zip', b'PK cross')
        elif path == '/go?n=2':
            self.reply(302, [('Location', base + '/files/dl.php?n=2')])
        elif path == '/files/dl.php?n=2':
            self.attachment('Cross Redirect.zip', b'PK redirected')
        elif path == '/blob.zip':
            self.reply(200, [('Content-Type', 'application/zip')], b'PK blob')
        elif path == '/attach':
            self.attachment('Same Site.zip', b'PK same')
        elif path == '/redirect':
            self.reply(302, [('Location', '/same-target')])
        elif path == '/same-target':
            self.attachment('Same Redirect.zip', b'PK same redirected')
        elif path == '/raw.bin':
            self.reply(200, [('Content-Type', 'application/octet-stream')], b'raw bytes')
        elif path == '/notes.txt':
            self.reply(200, [('Content-Type', 'text/plain')], b'plain text')
        else:
            self.reply(404, [('Content-Type', 'text/plain')], b'not here')


def read_ppm(path):
    """Width, height and a pixel function (hex RRGGBB) of a screen dump."""
    for _ in range(20):
        if os.path.exists(path) and os.path.getsize(path) > 0:
            break
        time.sleep(0.3)
    with open(path, 'rb') as source:
        data = source.read()
    header = re.match(rb'P6\s+(\d+)\s+(\d+)\s+255\s', data)
    width, height = int(header.group(1)), int(header.group(2))
    pixels = data[header.end():]

    def pixel(x, y):
        offset = (y * width + x) * 3
        return pixels[offset:offset + 3].hex()
    return width, height, pixel


def find_colour(machine, work, colour):
    """The middle of the band of Colour on the screen (None if not shown)."""
    path = os.path.join(work, 'screen.ppm')
    machine.screendump(path)
    width, height, pixel = read_ppm(path)
    hits = [(x, y) for y in range(0, height, 4) for x in range(0, width, 16) if pixel(x, y) == colour]
    if not hits:
        return None
    xs = sorted(x for x, _ in hits)
    ys = sorted(y for _, y in hits)
    return xs[len(xs) // 2], ys[len(ys) // 2]


def shows_colour(machine, work, colour):
    return find_colour(machine, work, colour) is not None


class Guest:
    def __init__(self, machine):
        self.machine = machine
        self.serial = 0

    def run(self, command, seconds=30):
        """Runs Command in root's shell; its output."""
        self.serial += 1
        marker = 'DONE%d' % self.serial
        start = len(self.machine.received)
        self.machine.type(command + '; m=%s; echo END-$m\r' % marker)
        self.machine.wait_for('END-' + marker, seconds, start)
        text = bytes(self.machine.received[start:]).decode('utf-8', 'replace').replace('\r', '')
        end = text.rfind('END-' + marker)
        # Past the echoed command line.
        first = text.find('\n')
        return text[first + 1:end] if end >= 0 else text[first + 1:]

    def log(self):
        return self.run('cat /tmp/b.log')

    def wait_in_log(self, text, seconds):
        deadline = time.time() + seconds
        while time.time() < deadline:
            if text in self.log():
                return True
            time.sleep(2)
        return False


def main():
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    esp, disk = sys.argv[1], sys.argv[2]
    work = os.path.join(os.path.dirname(os.path.abspath(esp)), 'browser-downloads-test')
    server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Handler)
    Handler.port = server.server_address[1]
    threading.Thread(target=server.serve_forever, daemon=True).start()
    base = 'http://10.0.2.2:%d' % Handler.port
    machine = smoke.Machine(esp, disk, os.path.join(work, 'machine'))
    guest = Guest(machine)
    checks = []
    log = ''
    try:
        if not machine.wait_for('fpos:/$ ', 180):
            sys.exit('qemu-browser-downloads: the shell did not start')
        machine.connect()
        if not machine.wait_for('eth0: configured', 90):
            print('qemu-browser-downloads: the network was not configured; going on')
        time.sleep(2)
        guest.run('wget -q -O /tmp/dl.html %s/local.html; settings set Browser/ShowDownloads false; '
                  'rm -rf "$HOME/Downloads"' % base, 60)
        machine.type('displayserver & m=READY; echo SERVER-$m\r')
        machine.wait_for('displayserver: ready', 30)
        machine.type('/app/browser/browser file:///tmp/dl.html > /tmp/b.log 2>&1 &\r')
        loaded = guest.wait_in_log('loaded file:///tmp/dl.html', 90)
        # The page's platform scripts and first paint.
        time.sleep(4)
        checks.append(('the local page loads', loaded and shows_colour(machine, work, LOCAL_BACKGROUND)))
        clicked = 0
        for colour, _ in LOCAL_LINKS[:3]:
            where = find_colour(machine, work, colour)
            if where is None:
                print('qemu-browser-downloads: no band %s on the screen' % colour)
                continue
            machine.click(*where)
            guest.wait_in_log('download %s done' % EXPECTED[clicked][0], 40)
            clicked += 1
            time.sleep(2)
        log = guest.log()
        checks.append(('cross-site: the three downloads finish under their names',
                       all('download %s done' % name in log for name, _ in EXPECTED[:3])))
        checks.append(('cross-site: the tab stays on the local page (title, no location of a download, on the screen)',
                       re.findall(r'^title (.*)$', log, re.M)[-1:] == ['Local Downloads'] and
                       '/files/dl.php' not in ''.join(re.findall(r'^location .*$', log, re.M)) and
                       shows_colour(machine, work, LOCAL_BACKGROUND)))
        checks.append(('cross-site: no content process is taken on for a download',
                       len(re.findall(r'^process started ', log, re.M)) == 1))
        where = find_colour(machine, work, LOCAL_LINKS[3][0])
        if where is not None:
            machine.click(*where)
        served = guest.wait_in_log('loaded %s/served.html' % base, 40)
        time.sleep(3)
        log = guest.log()
        checks.append(('a link to the served page moves the tab to it, in a second content process',
                       served and len(re.findall(r'^process started ', log, re.M)) == 2 and
                       shows_colour(machine, work, SERVED_BACKGROUND)))
        for index, link in enumerate(SERVED_LINKS):
            where = find_colour(machine, work, link[0])
            if where is None:
                print('qemu-browser-downloads: no band %s on the screen' % link[0])
                continue
            machine.click(*where)
            guest.wait_in_log('download %s done' % EXPECTED[3 + index][0], 40)
            time.sleep(2)
        log = guest.log()
        checks.append(('same site: attachment, redirect, octet-stream and the download attribute finish',
                       all('download %s done' % name in log for name, _ in EXPECTED[3:])))
        checks.append(('same site: the tab stays on the served page',
                       re.findall(r'^title (.*)$', log, re.M)[-1:] == ['Served Downloads'] and
                       re.findall(r'^location (.*)$', log, re.M)[-1:] == [base + '/served.html'] and
                       shows_colour(machine, work, SERVED_BACKGROUND)))
        machine.key('alt-left')
        time.sleep(10)
        log = guest.log()
        checks.append(('Back goes from the served page to the local page (no entry for a download)',
                       re.findall(r'^location (.*)$', log, re.M)[-1:] == ['file:///tmp/dl.html'] and
                       shows_colour(machine, work, LOCAL_BACKGROUND)))
        checks.append(('never "Cannot display the page"', 'Cannot display' not in log))
        listing = guest.run('cd "$HOME/Downloads" && for f in *; do echo "FILE $f $(cat "$f")"; done; cd /')
        checks.append(('the files are in the Downloads folder with the bytes served',
                       all(('FILE %s %s' % (name, body.decode())) in listing for name, body in EXPECTED)))
        status = guest.run('if kill -0 %2 2>/dev/null; then m=ALIVE; else m=GONE; fi; echo BROWSER-$m')
        checks.append(('the browser lives on, no content process crashed',
                       'BROWSER-ALIVE' in status and 'process crashed' not in log and 'KERNEL PANIC' not in log))
        guest.run('kill %2; wait %2; kill %1; settings delete Browser; rm -r /.settings/browser "$HOME/Downloads"')
    finally:
        with open(os.path.join(work, 'browser.log'), 'w') as saved:
            saved.write(log)
        with open(os.path.join(work, 'serial.log'), 'wb') as saved:
            saved.write(machine.received)
        machine.stop()
        server.shutdown()
    failed = 0
    for name, ok in checks:
        print('%-4s %s' % ('ok' if ok else 'FAIL', name))
        failed += not ok
    if failed or not checks:
        print('qemu-browser-downloads: %d failed (see %s)' % (failed, work))
        return 1
    print('qemu-browser-downloads: %d passed' % len(checks))
    return 0


if __name__ == '__main__':
    sys.exit(main())
