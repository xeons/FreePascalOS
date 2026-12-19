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
QEMU's QMP socket for the tests that drive the screen: the USB tablet
(clicks at screen pixels), keys (send-key) and screen dumps.
"""
import json
import os
import re
import socket
import time


class Controller:
    """QEMU's QMP socket: the USB tablet, keys and screen dumps."""

    def __init__(self, path, work):
        self.work = work
        self.socket = socket.socket(socket.AF_UNIX)
        deadline = time.time() + 30
        while True:
            try:
                self.socket.connect(path)
                break
            except OSError:
                if time.time() > deadline:
                    raise
                time.sleep(0.2)
        self.socket.settimeout(2)
        self.read()
        self.execute('qmp_capabilities')

    def read(self):
        try:
            return self.socket.recv(65536)
        except OSError:
            return b''

    def execute(self, command, **arguments):
        message = {'execute': command}
        if arguments:
            message['arguments'] = arguments
        self.socket.sendall(json.dumps(message).encode() + b'\n')
        time.sleep(0.1)
        return self.read()

    def keep_screen(self, name):
        """A screen dump kept in work (NAME.ppm), to look at after."""
        self.execute('screendump', filename=os.path.join(self.work, name + '.ppm'))
        time.sleep(1)

    def screen_size(self):
        path = os.path.join(self.work, 'screen.ppm')
        self.execute('screendump', filename=path)
        time.sleep(1)
        with open(path, 'rb') as dump:
            header = re.match(rb'P6\s+(\d+)\s+(\d+)\s', dump.read(64))
        os.remove(path)
        return int(header.group(1)), int(header.group(2))

    def click(self, x, y, size):
        width, height = size
        self.execute('input-send-event', events=[
            {'type': 'abs', 'data': {'axis': 'x', 'value': x * 32767 // (width - 1)}},
            {'type': 'abs', 'data': {'axis': 'y', 'value': y * 32767 // (height - 1)}}])
        time.sleep(0.3)
        for down in (True, False):
            self.execute('input-send-event', events=[{'type': 'btn', 'data': {'down': down, 'button': 'left'}}])
            time.sleep(0.2)
        time.sleep(0.5)

    def type_text(self, text):
        names = {' ': 'spc', '-': 'minus', '.': 'dot'}
        for character in text:
            keys = []
            if character.isupper():
                keys.append({'type': 'qcode', 'data': 'shift'})
            keys.append({'type': 'qcode', 'data': names.get(character, character.lower())})
            self.execute('send-key', keys=keys)
            time.sleep(0.05)
