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
Makes the short clips the Media Player's test and screenshots play,
with the host's ffmpeg (libvpx, libopus, libvorbis, libaom), as the
media tests make their fixtures:

    make-media-clips.py DIRECTORY [--performance]

    clip.webm      VP9 640x360, 25 frames a second, 60 s, a key frame a
                   second; Opus stereo (a tone that rises)
    second.mkv     VP8 320x240, 4 s; Vorbis; a SubRip subtitle track
                   (two cues)
    scene.webm     VP9 1280x720, 8 s, a colourful drawn scene; Opus
                   (for the screenshots)

With --performance also 10 s of a moving test picture at several sizes
for measuring what the player keeps up with: vp9-360p, vp9-480p,
vp9-720p, vp9-1080p, vp8-720p and av1-720p (.webm, Opus sound).

A clip already there is not made again. Exits with 0, or 1 when ffmpeg
is missing.
"""

import os
import shutil
import subprocess
import sys


def make(path, arguments):
    if os.path.exists(path):
        return
    command = ['ffmpeg', '-hide_banner', '-loglevel', 'error', '-y'] + arguments + [path + '.part.' +
                                                                                   path.rsplit('.', 1)[1]]
    subprocess.run(command, check=True)
    os.rename(path + '.part.' + path.rsplit('.', 1)[1], path)


def tone(seconds, codec, extra=()):
    return ['-f', 'lavfi', '-i', 'aevalsrc=0.3*sin(2*PI*(330+40*t)*t)|0.3*sin(2*PI*(440+40*t)*t):s=48000:d=%d'
            % seconds, '-c:a', codec] + list(extra)


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return 2
    directory = sys.argv[1]
    if shutil.which('ffmpeg') is None:
        print('make-media-clips: ffmpeg is needed')
        return 1
    os.makedirs(directory, exist_ok=True)
    make(os.path.join(directory, 'clip.webm'),
         ['-f', 'lavfi', '-i', 'testsrc2=size=640x360:rate=25:duration=60'] + tone(60, 'libopus', ['-b:a', '96k']) +
         ['-c:v', 'libvpx-vp9', '-b:v', '300k', '-g', '25', '-deadline', 'realtime', '-cpu-used', '8',
          '-pix_fmt', 'yuv420p', '-shortest'])
    subtitles = os.path.join(directory, 'second.srt')
    with open(subtitles, 'w') as srt:
        srt.write('1\n00:00:00,500 --> 00:00:02,000\nHello from the <i>first</i> cue\n\n'
                  '2\n00:00:02,500 --> 00:00:03,800\nThe second cue\non two lines\n\n')
    make(os.path.join(directory, 'second.mkv'),
         ['-f', 'lavfi', '-i', 'testsrc=size=320x240:rate=25:duration=4'] + tone(4, 'libvorbis') +
         ['-i', subtitles, '-map', '0:v', '-map', '1:a', '-map', '2:s', '-c:s', 'srt',
          '-c:v', 'libvpx', '-b:v', '300k', '-g', '25', '-deadline', 'realtime', '-cpu-used', '8', '-shortest'])
    make(os.path.join(directory, 'scene.webm'),
         ['-f', 'lavfi', '-i', 'mandelbrot=size=1280x720:rate=25:end_pts=200:start_scale=3:end_scale=0.3'] +
         tone(8, 'libopus', ['-b:a', '96k']) +
         ['-t', '8', '-c:v', 'libvpx-vp9', '-b:v', '2M', '-g', '50', '-deadline', 'realtime', '-cpu-used', '8',
          '-pix_fmt', 'yuv420p', '-shortest'])
    if '--performance' in sys.argv:
        sizes = [('vp9-360p', '640x360', 'libvpx-vp9', '800k'), ('vp9-480p', '854x480', 'libvpx-vp9', '1200k'),
                 ('vp9-720p', '1280x720', 'libvpx-vp9', '2500k'), ('vp9-1080p', '1920x1080', 'libvpx-vp9', '4500k'),
                 ('vp8-720p', '1280x720', 'libvpx', '2500k'), ('av1-720p', '1280x720', 'libaom-av1', '2000k')]
        for name, size, codec, rate in sizes:
            speed = ['-cpu-used', '8', '-row-mt', '1'] if codec == 'libaom-av1' else \
                ['-deadline', 'realtime', '-cpu-used', '8']
            make(os.path.join(directory, name + '.webm'),
                 ['-f', 'lavfi', '-i', 'testsrc2=size=%s:rate=30:duration=10' % size] +
                 tone(10, 'libopus', ['-b:a', '96k']) +
                 ['-c:v', codec, '-b:v', rate, '-g', '60'] + speed + ['-pix_fmt', 'yuv420p', '-shortest'])
    return 0


if __name__ == '__main__':
    sys.exit(main())
