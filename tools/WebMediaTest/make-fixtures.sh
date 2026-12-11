#!/bin/sh
# FreePascalOS
# Copyright (C) 2026 Brandon Scott
# SPDX-License-Identifier: GPL-3.0-or-later
#
# The media WebMediaTest plays, made with the host's ffmpeg (test
# patterns and tones, nothing downloaded) into $1:
#   vp9-opus.webm   2 s, 160x120 at 24 fps, VP9 + Opus (key frame each second)
#   vp8-vorbis.webm 2 s, 128x96, VP8 + Vorbis
#   av1.mp4         1 s, 96x64, AV1 (libaom), no audio
#   vp9.mp4         1 s, 96x64, VP9 in MP4 + Opus
#   tone.ogg        1 s Opus in Ogg
#   tone.flac, tone.mp3, tone.wav  1 s each
#   broken.webm     the first 64 bytes of vp9-opus.webm, then junk
#   frag.mp4        vp9.mp4's streams as fragmented MP4 (a moof per key frame)
#   video-only.webm, audio-only.webm  vp9-opus.webm's streams apart
set -e
out="$1"
mkdir -p "$out"
ff="ffmpeg -hide_banner -loglevel error -y"
$ff -f lavfi -i testsrc=size=160x120:rate=24:duration=2 -f lavfi -i sine=frequency=440:duration=2 \
	-c:v libvpx-vp9 -g 24 -b:v 200k -deadline realtime -cpu-used 8 -c:a libopus -b:a 48k "$out/vp9-opus.webm"
$ff -f lavfi -i testsrc=size=128x96:rate=24:duration=2 -f lavfi -i sine=frequency=660:duration=2 \
	-c:v libvpx -g 24 -b:v 200k -deadline realtime -cpu-used 8 -c:a libvorbis "$out/vp8-vorbis.webm"
$ff -f lavfi -i testsrc=size=96x64:rate=24:duration=1 -c:v libaom-av1 -cpu-used 8 -g 24 -b:v 100k \
	-movflags +faststart "$out/av1.mp4"
$ff -f lavfi -i testsrc=size=96x64:rate=24:duration=1 -f lavfi -i sine=frequency=550:duration=1 \
	-c:v libvpx-vp9 -g 24 -b:v 100k -deadline realtime -cpu-used 8 -c:a libopus -b:a 48k \
	-movflags +faststart "$out/vp9.mp4"
$ff -f lavfi -i sine=frequency=440:duration=1 -c:a libopus "$out/tone.ogg"
$ff -f lavfi -i sine=frequency=440:duration=1 -c:a flac "$out/tone.flac"
$ff -f lavfi -i sine=frequency=440:duration=1 -c:a libmp3lame "$out/tone.mp3"
$ff -f lavfi -i sine=frequency=440:duration=1 -c:a pcm_s16le "$out/tone.wav"
head -c 64 "$out/vp9-opus.webm" > "$out/broken.webm"
head -c 4096 /dev/zero | tr '\0' 'x' >> "$out/broken.webm"
$ff -i "$out/vp9-opus.webm" -c copy -movflags +frag_keyframe+empty_moov+default_base_moof "$out/frag.mp4"
$ff -i "$out/vp9-opus.webm" -map 0:v -c copy "$out/video-only.webm"
$ff -i "$out/vp9-opus.webm" -map 0:a -c copy "$out/audio-only.webm"
touch "$out/.made"
