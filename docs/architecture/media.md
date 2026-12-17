# Media and video decoders

<!-- summary: libmedia (containers, audio decoders, players), libvideo (VP8/VP9), libav1 -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

## Media (libmedia)

`libmedia.so` (`userland/lib/media`, units `Media.*`) reads media files
and decodes their audio: the containers, the audio codecs, the records
decoded frames come in, colour conversion for video frames, resampling
and channel mixing to an output's format. Video codecs are libraries of
their own (libvideo for VP8 and VP9, libav1) that produce libmedia's
frame records and register themselves with it. Everything is Free
Pascal, pure CPU, royalty-free formats only (no H.264, HEVC or AAC
decoding; those are recognised so a file can say what it holds).

### Frames, packets and the decoder contract

`Media.Frames` is the contract with the video decoders: `TVideoFrame`
(display size, bit depth 8/10/12, layout 4:2:0, 4:2:2, 4:4:4 or
monochrome, three `TVideoPlane`s of 1 or 2-byte little-endian samples
with their stride, the H.273 colour primaries, transfer and matrix codes,
full or limited range, the presentation time) and `TAudioBuffer`
(rate, channels, interleaved floats -1..1 in the WAVE / SMPTE order:
front left, front right, centre, LFE, back left, back right, side left,
side right). `ConvertFrameToBgra` (`Media.ColorConversion`) turns a
frame into BGRA pixels: BT.601, BT.709, BT.2020, SMPTE 240M, FCC or the
identity matrix (unspecified: BT.709 above 576 lines), limited or full
range, 10 and 12-bit samples brought to 8, as integer arithmetic with 16
fraction bits; chroma is upsampled by repetition.

`Media.Packets` has the tracks and packets. A `TMediaTrack` carries its
kind, `TCodecId`, the container's codec name, a time base, rate and
channels or picture size, and the codec's setup in a form that does not
depend on the container (`Headers`): Vorbis' three header packets, the
OpusHead packet (an MP4 dOps box is turned into it), FLAC's 34-byte
STREAMINFO, the vpcC / av1C box bodies. `CodecDelay` is what the decoder
drops at the start (Opus pre-skip, MP3 encoder delay); a packet's
`TrimStart` / `TrimEnd` are what it drops from that packet (Ogg granule
positions, Matroska DiscardPadding, the last FLAC or MP3 frame). Times
are in the track's time base (`ToMicroseconds`, `ScaleTime` without
overflow for nanosecond bases).

`TMediaDemuxer` (`Media.Demuxers`): `Recognizes` (by signature, never by
name), `Open`, `ReadPacket` (all tracks, in file order), `SeekTo`
(microseconds; the next packets start at or before the target, video at
a key frame) and `Duration`. `Media.Containers.OpenMediaFile` shows the
first 64 KiB to each demuxer in turn. `TAudioDecoder`
(`Media.AudioDecoders`): `Configure(Track)`, `Decode(Packet, Buffer)`
(applying the delay and trims), `Reset` after a seek;
`Media.AudioCodecs.CreateAudioDecoder` makes the one for a track.
`TVideoDecoder` (`Media.VideoDecoders`): `Configure`, `SendPacket`,
`ReceiveFrame` (frames in presentation order), `Flush` and `Reset`, found
through `RegisterVideoDecoder` / `CreateVideoDecoder` since the video
libraries are separate. Broken input raises `EMediaError`
(`EMediaUnsupported` for valid files using what is not decoded); a
decoder can take the next packet after one it refused.

### Containers

- **WAV** (`Media.Wav`): RIFF and RF64 WAVE, PCM 8 to 32 bits, floats
  32 and 64-bit (clipped to -1..1 and NaN made silence by their bits,
  before any floating point operation could trap), WAVE_FORMAT_EXTENSIBLE, MP3 data (tag 0x55); packets of
  4096 frames, seeking by arithmetic.
- **FLAC** (`Media.FlacFile`): "fLaC" and the metadata blocks (an ID3v2
  tag in front is skipped); frames have no length, so a frame ends where
  the next valid header starts and the CRC-16 of the bytes before it
  comes out zero. Seeking uses the seek table (points with a sample or
  offset past 63 bits are dropped as damage), or bisects the file by
  frame headers' sample numbers, then steps to the frame holding the
  target.
- **Ogg** (`Media.Ogg`, RFC 3533): pages with their CRC-32 checked,
  packets across pages, multiplexed and chained streams (a chained link's
  tracks appear when its first page is reached, so `TrackCount` can grow
  while reading), the Vorbis, Opus and FLAC mappings (Theora recognised).
  Packet lengths are worked out without decoding (`Media.Ogg.Codecs`:
  the Opus TOC byte, FLAC frame headers, Vorbis block sizes from the
  setup header's modes, scanned backwards from its end as ffmpeg does,
  `Media.Ogg.VorbisModes`), so timestamps come from granule positions
  exactly: a first page granule smaller than what its packets decode to
  becomes `TrimStart`, a last one `TrimEnd`. Opus times count from the
  end of the pre-skip (the first packet is at minus the pre-skip, the
  decoder drops it as `CodecDelay`); a Vorbis stream's first packet sits
  at minus its own length since it decodes to nothing. Seeking bisects
  over pages, less the Opus pre-roll of 80 ms.
- **Matroska and WebM** (`Media.Ebml`, `Media.Matroska.*`): the EBML
  header (DocType webm or matroska), segments and clusters of known or
  unknown size (live streams), SeekHead, Info, Tracks (Vorbis' Xiph-laced
  CodecPrivate split into its three headers, OpusHead with CodecDelay and
  SeekPreRoll, FLAC's metadata blocks to STREAMINFO, MP3, integer PCM
  little and big-endian, float PCM, VP8, VP9, AV1 with av1C; AAC, H.264,
  HEVC and Theora recognised), header stripping, SimpleBlock and
  BlockGroup (BlockDuration, ReferenceBlock for key frames,
  DiscardPadding as `TrimEnd`), Xiph, EBML and fixed lacing; Cues for
  seeking, walking the clusters when there are none. Block times are less
  the codec delay. Frames compressed with zlib, bzip2 or LZO, or
  encrypted, are refused (that track's packets skipped).
- **MP4** (`Media.Mp4.*`, ISO BMFF): moov and its sample tables (stts,
  ctts, stsc, stsz/stz2, stco/co64, stss), edit lists (the first media
  edit shifts times; audio before 0 beyond the codec's delay becomes
  `TrimStart`; the end of the edit, or a last sample shorter than its
  codec frame, `TrimEnd`), 64-bit and to-the-end box sizes, the sample
  entries av01 (av1C), vp09 (vpcC), vp08, Opus (dOps to OpusHead's
  little-endian layout), fLaC (dfLa to STREAMINFO), mp4a (esds: object
  types 0x6B/0x69 MP3, 0x40/0x67 AAC recognised), .mp3, ipcm, fpcm, sowt,
  twos and lpcm (PCM in packets of up to 1024 frames), avc1/hvc1/hev1
  recognised; samples of all tracks in file order. Fragmented files
  (mvex/trex, moof/traf with tfhd defaults, tfdt and every trun flag)
  are read as they arrive: a moof or sample not yet wholly in the stream
  makes `ReadPacket` return False without losing its place and a later
  call goes on once more is appended, so an init segment followed by
  media segments appended to one stream (Media Source Extensions, later)
  plays. Seeking uses stss, or reads the remaining moof boxes (only
  those) and searches their index; mfra is not used.
- **MP3** (`Media.Mp3File`): ID3v2 tags in front (footers, several in a
  row) and ID3v1 / APEv2 at the end skipped; a stream is taken only when
  three more frames agree with the first; the Xing/Info and LAME tags
  (frame count, seek table, encoder delay as `CodecDelay` = delay + 529,
  padding as `TrimEnd` = padding - 529 on the last packet; the tag frame
  itself is not given out) and VBRI; one packet per frame; seeking by the
  Xing or VBRI table or, for constant bit rates, by position.

### Audio decoders

- **PCM** (`Media.Pcm`): integers of 8 to 32 bits and floats of 32 and
  64, little or big-endian; integers are divided by 2^(bits - 1), which
  is exact.
- **FLAC** (`Media.Flac`, RFC 9639): constant, verbatim, fixed (orders
  0-4) and LPC (orders 1-32) subframes, Rice partitions with escapes,
  wasted bits, the stereo decorrelations, 4 to 32 bits per sample (64-bit
  arithmetic, so the 33-bit side channel of 32-bit audio needs nothing
  special), 1 to 8 channels, the frame's CRC-8 and CRC-16 checked.
- **Vorbis** (`Media.Vorbis.*`, the Vorbis I specification): the three
  headers (a single Xiph-laced block from Matroska is split too),
  codebooks (a 10-bit lookup table and a fallback for longer codes; VQ
  lookup types 1 and 2), floors 0 and 1, residues 0, 1 and 2, channel
  coupling, windows and overlap for mixed block sizes, and the inverse
  MDCT as a DCT-IV through an N/4-point FFT in double precision;
  channels reordered from the Vorbis order to the WAVE order. Its output
  is within 2e-7 of libvorbis' (about 137 dB).
- **MP3** (`Media.Mp3.*`, MPEG-1, 2 and 2.5 Layer III; the structure and
  tables follow minimp3, public domain): every bit rate including free
  format, mono, stereo, mid/side and intensity stereo (MPEG-2's too),
  the bit reservoir, CRC frames, mixed and short blocks, alias reduction,
  the IMDCT and a DCT-II based synthesis filter bank. Packets can be
  whole frames or any pieces of the stream (MP3 in WAV): the decoder
  finds and assembles frames itself and resynchronises after damage. A
  frame whose reservoir reaches back past what it has (just after a
  seek) comes out silent, so timing holds. Layers I and II are refused
  (EMediaUnsupported). Its output is within ISO 11172-4's full accuracy
  of ffmpeg's floating point decoder (RMS 1e-7 to 3.5e-7 against the
  limit of 8.8e-6).
- **Opus** (`Media.Opus.*`, RFC 6716 with the RFC 8251 updates; the
  tables were generated from libopus 1.5.2 and the units carry its BSD
  notice): the range decoder, SILK (narrow, medium and wide band, mono
  and stereo, 10 to 60 ms, LBRR frames skipped as in normal decoding,
  its resampler), CELT (every band layout and frame size from 2.5 to 20
  ms, transients, spreading, PVQ, anti-collapse, energy finalisation,
  the pitch post-filter, de-emphasis), hybrid mode, redundancy frames
  and mode transitions, TOC codes 0 to 3 with padding, the classic packet
  loss concealment (an empty packet), multistream with channel mapping
  families 0, 1 (reordered to the WAVE order) and 255, the OpusHead
  output gain and the reference's soft clipper; output at 48 kHz
  (`ConfigureRaw` takes 8, 12, 16, 24 or 48 kHz for the raw API the test
  vectors use, with `DecodeRaw`, `DecodeRawInt16` and `FinalRange`).
  The neural concealment of newer libopus (deep PLC, DRED) is left out.

### Resampling, mixing and output

`TResampler` (`Media.Resampler`) is a polyphase windowed-sinc filter
(Kaiser window, beta 8.6): the output rate over the input rate, reduced,
is Up/Down; output sample j lies at input time j * Down / Up, whose
fraction picks one of Up phases (rounded to 1024 phases when Up is
larger, as for 44100 to 47999). It has 32 taps upsampling and
proportionally more downsampling (the cut-off just under the lower
Nyquist frequency), streams (what is fed in pieces gives the same
output), and `Flush` makes the output exactly ceil(input * Up / Down)
frames. `TChannelMixer` (`Media.ChannelMixer`) maps channel counts in the
usual layouts: downmixing folds centre and surrounds into the fronts at
-3 dB (ITU-R BS.775) without the LFE, each output row scaled so
full-scale input cannot clip; upmixing puts mono in both fronts and
stereo in the front pair. `TAudioConverter` (`Media.AudioConversion`)
chains both and writes 16 or 32-bit integers (rounded and clipped) or
floats, the audio devices' sample kinds 2, 4 and 5.

### Players: the pipeline libmedia shares

What a player needs besides the codecs is in libmedia too, for the
Media Player and mediaplay (and later the browser's media elements):
- `Media.PacketQueues`: a bounded queue of packets between threads
  (bytes and a count), whose items can also be a flush (a seek
  happened) or the end; `Put` waits while full, `Take` up to a time,
  `Abort` wakes both sides for good.
- `Media.DemuxThread`: reads the file and puts the chosen audio and
  video tracks' packets in their queues, reading ahead while neither is
  full (a full one waits unless the other runs dry); `Seek` from any
  thread is done between packets (the demuxer moves, both queues are
  emptied and get a flush), the end gives end markers.
- `Media.AudioDecodeAhead`: a thread decoding a track's packets into
  float chunks about a second ahead of playback, each with its start in
  microseconds (the packet's time, or where the last chunk ended when
  within 50 ms, so times run on sample by sample); a flush resets the
  decoder and empties what was decoded; `DiscardDecoded` makes room at
  once when a seek is asked for. mediaplay plays through it (its main
  thread only writes to the device).
- `Media.VideoDecodeAhead`: a thread decoding into a small queue of
  frames (four), with flush and end items; given the playback clock, it
  skips packets more than half a second behind up to the next key frame
  no longer behind (not in the first dozen packets after a seek), so a
  decoder slower than the video jumps from key frame to key frame while
  the sound plays on.
- `Media.PlaybackClock`: the media time from an anchor (a media time
  and the system time it was true at) running at the playback speed;
  the audio output sets the anchor from what the device has played,
  pausing freezes it.
- `Media.FrameScheduling`: whether a decoded frame waits (more than 4 ms
  early: at most 20 ms at a time), is shown, or is dropped (late, and the
  next frame is due already), never more than seven drops in a row; it
  counts what it showed and dropped.
- `Media.VideoScaling`: YUV to BGRA and scaling in one pass. Per source
  size, layout, matrix, range and target size it makes lookup tables (a
  16.16 contribution of each 8-bit Y, Cb and Cr value to red, green and
  blue, a clamp table) and per target column and row the source columns
  and rows with their weights; each pixel is then a bilinear luma (four
  samples, or the nearest) and the nearest chroma with lookups and no
  division. Deeper samples are brought down a row at a time; the
  identity matrix goes through ConvertFrameToBgra. Only part of the
  target may be made (a zoomed picture larger than the window), and
  bands of rows can go to several threads.
- `Media.Playlists` (order, the current entry, shuffle drawn with a
  seeded xorshift, repeat of the list or of one entry, moves that keep
  the current entry) and `Media.M3u` (M3U and extended M3U both ways,
  relative names against the list's folder, URLs kept, a byte order
  mark passed over).
- `Media.TimeText` ("01:23", "1:02:03", "00:01:23.456", the time display
  "01:23 / 04:56", and typed times: seconds, m:ss, h:mm:ss, with a
  fraction) and `Media.SeekPositions` (the time under a point of a seek
  bar and back, jumps kept within the media, a frame's length, where a
  remembered position resumes).
`make media-test` checks the pure ones: time text, seek arithmetic, the
clock, frame scheduling against a simulated clock (a decoder keeping up
drops nothing; slow key frames and a slow converter drop some, decide
every frame and never leave a long gap), the playlist and M3U, and the
converter against ConvertFrameToBgra at the frame's size (every layout,
10-bit samples; within one step), known colours, uniform frames scaled
up and down, nearest doubling, and a visible part of a zoomed picture.

### mediaplay

`mediaplay FILE...` plays the first audio track of each file on the
audio device (libaudio's `Audio.Device`), read by a demuxing thread and
decoded a second ahead on another (above), as floats at the decoder's own
rate and channels when the device takes them (the kernel converts to
what the hardware plays), through `TAudioConverter` otherwise or when
`-r RATE` / `-c CHANNELS` ask; `-s SECONDS` seeks first, `-d PATH`
chooses the output. `-i` prints the container, length and tracks.
`-k` decodes every track and prints checksums instead of playing (in
the manner of ffmpeg's framemd5): `video TRACK FRAME PTS WxH MD5` per
decoded frame (the visible samples of its planes, row by row), `packet
TRACK N PTS SIZE MD5` per packet of a track without a decoder (video
until a video library registers its decoders), and `audio TRACK FRAMES
RATE CHANNELS MD5` per audio track (its samples as 16-bit
little-endian). A damaged packet is skipped; a hundred and the file is
given up.

### Tests

`make media-test` builds libmedia for the host (tools/MediaTest) and
checks it over fixtures the host's tools make at build time
(`tools/MediaTest/make-*-fixtures.py` into build/tools/media-fixtures;
each script skips, with a note in its manifest, what the host cannot
make; the synthetic signals are made by Python and are the same every
build):
- colour conversion (known colours in each matrix, range and depth),
  times, PCM decoding and trimming, WAV files of every sample kind
  against the floats they were made from, the resampler (length, a
  tone's accuracy, a tone above the new Nyquist frequency removed, an
  odd ratio, feeding in pieces), the mixer's matrices, the output
  encoding;
- FLAC: files the host's flac made in many settings (levels 0-8, 8 to
  32 bits, 1 to 8 channels, block sizes 192 to 65535, LPC order 32,
  odd rates, constant/verbatim subframes, wasted bits, an ID3v2 tag in
  front, with and without a seek table) decoded to exactly the WAV
  files they were made from, their integer samples' MD5 equal to
  STREAMINFO's, seeking landing on the frame holding the target with the
  WAV's samples there, and damaged frames refused (never a crash);
- Vorbis: Ogg Vorbis files libvorbis made through ffmpeg (qualities -1
  to 10, 8 to 96 kHz, 1, 2, 3 and 6 channels, one with digital silence)
  decoded through a test-only page splitter and through the Ogg
  demuxer, against libvorbis' own decoding: at least 100 dB, largest
  error at most 1e-4, the reference's length, no samples from the first
  packet; the inverse MDCT against its definition;
- MP3: files lame and ffmpeg made (MPEG-1 32 to 320 kbit/s, VBR, ABR,
  mono, joint, stereo, forced mid/side, CRC, no reservoir, transients
  for short blocks, MPEG-2 and 2.5 rates, ID3 tags, no LAME tag, MP3 in
  WAV, uneven pieces) against ffmpeg's mp3float (the same number of
  samples, so the gapless trims agree, and ISO 11172-4 full accuracy),
  free format against lame's own decoder, seeking, and damaged streams
  decoding without crashing;
- containers: 27 files ffmpeg muxed (Ogg Opus, Vorbis and FLAC, a
  chained Ogg, WebM with Opus, Vorbis, live, VP8 and VP9, Matroska with
  FLAC, MP3, PCM both ways, floats and AV1, MP4 with Opus, FLAC, MP3,
  PCM, AAC, VP9, AV1, fragmented, and H.264 with B-frames and an edit
  list) plus a Matroska file the script writes byte by byte (every
  lacing, header stripping, unknown sizes, a BlockGroup): every packet's
  size, MD5, time, duration and key flag against ffprobe's, the tracks'
  codecs, rates, sizes and setup data, seeking, a fragmented MP4 opened
  from its init segment and then appended to, and every file cut short
  and with bytes overwritten (only EMediaError may come out);
- end to end: the container fixtures decoded as a player would, the
  lossless ones exactly the source WAV, the lossy ones its length to
  the sample and without a shift;
- Opus: the RFC 8251 test vectors (01 to 12), decoded stereo and mono
  at 48 kHz: every packet's final range equal to the encoder's, and the
  output passing opus_compare's quality measure (ported; its band
  spectrum through an FFT) against `testvectorNN.dec` or `NNm.dec`, as
  the reference's run_vectors.sh allows; libopus fixtures (SILK at each
  band and frame size, with in-band FEC, hybrid, CELT low delay at 2.5
  to 10 ms, CBR, 40 and 60 ms, 5.1) against libopus' own decoding at
  over 60 dB; malformed packets, a lost packet, 16 kHz output. The
  vectors come from `OPUS_TEST_VECTORS` (default
  ~/Downloads/sources/opus_testvectors-rfc8251.tar.gz, checksum pinned)
  and are skipped without it; they add about 30 s.
coretest makes a WAV file with `tone` and checks `mediaplay -i` and that
`mediaplay -k`'s MD5 is the file's data chunk's (16-bit samples decode
to floats and back exactly), and that a file that is no media file is
refused.

## Web media (libwebmedia)

Playback for libweb's `<audio>` and `<video>` elements. libweb knows no
codec: it defines a backend interface (`Web.Media.Backend`: players,
their snapshots, input streams, and Media Source handles) and
libwebmedia registers one when a program uses `WebMedia.Contents`
(webcontent and the browser do). The element model itself (the load
algorithm, resource selection, events, the IDL) is in libweb; see
web-script-bindings.md (the 79-media-elements platform script).

**What plays.** `WebMedia.MimeTypes` answers canPlayType from what the
decoders read: WebM/Matroska, MP4, Ogg, MP3, FLAC and WAV containers;
VP8, VP9 (profiles 0-3), AV1 (profiles 0-2), Opus, Vorbis, FLAC, MP3
and PCM. H.264, HEVC, AAC and Theora get "" so pages offer another
source. A type with no codecs is "maybe", with known ones "probably".
isTypeSupported (MSE: WebM and MP4 only, no pictures past 2560 x 1440 or
60 fps, no HDR transfer) answers for those codecs; WebM needs a codecs
parameter, an empty one, video codecs in an audio type and VP8 in MP4
are refused. addSourceBuffer and changeType also take a WebM or MP4
type without codecs (the init segment then says which).

**A player.** `TNativeMediaPlayer` runs on threads of its own, none on
the page thread:

| thread | unit | does |
|---|---|---|
| control | `WebMedia.Player` | opens the source (the headers may wait on the network), picks the first decodable audio and video tracks, then every 20 ms applies what the element asked (play, pause, seek, volume, rate, visibility) and works out the snapshot |
| packet reader | `WebMedia.PacketReader` | packets from a `TMediaPacketSource` into bounded packet queues (1 MiB audio, 6 MiB video); seeks between packets; key frames only for a video nobody sees, then on to the next key frame |
| audio decoding | libmedia `TAudioDecodeAhead` | a second of sound ahead |
| video decoding | libmedia `TVideoDecodeAhead` | three frames ahead, skipping to key frames when half a second late |
| audio output | `WebMedia.AudioOutput` | chunks to a sound stream; the media clock follows what is heard (end written, less what the stream holds and its latency); without a stream the chunks go as the clock (then on the system clock) passes them |
| presenter | `WebMedia.Presenter` | frames to BGRA images on the clock with libmedia's frame scheduler; three images (being made, latest, the page's) so neither side waits; after a seek the last frame at or before the target is shown, also while paused |

The element's calls only record what is wanted and wake the control
thread. Readiness: metadata once open; current data when the picture and
the sound at the position are there; future data when more of both is
decoded; enough data when the decoders are full or everything has
arrived. A seek stalls the clock until both are there; a decoder running
dry while playing stalls it too (waiting). Seeks are numbered: the
snapshot says how many are done, so the element knows which one ended.
The player notifies (from its thread; libweb posts it to the page's
event loop, coalesced) on every change the element sees and every
250 ms while playing.

**Sources and the network.** `TDemuxerPacketSource` reads a container
from libweb's `TMediaResourceStream`: the resource fetched with
`Range: bytes=0-` and read as a file by the demuxer, blocking on its
thread while the page thread fetches. A seek past what arrived starts a
new range request; a server without ranges still works (one whole body).
Blocks behind the reader and far ahead are evicted (48 MiB at most), and
the fetch pauses 24 MiB ahead of the reader. buffered is what arrived
contiguously (as a share of the duration) and what was read.

**Sound.** Each player takes a stream of the system's output
(`WebMedia.AudioDevices`; `WebMedia.SystemAudio` over libaudio). The
content process's sandbox opens no devices, so webcontent opens four
streams before entering it (`PrepareMediaAudio`); a fifth player plays
silently on the system clock. A muted player keeps its stream at volume
0 and its sync. The stream is taken when playing first starts.

**Pictures.** libweb's media session is the element's image provider:
the layout takes the presenter's latest image when its version changed,
copying into the image it gave before (the damage is the video's box).
The poster shows while the show-poster flag is set and the element has
one; without a poster the first frame shows. An off-screen or hidden
video (IntersectionObserver, visibilitychange) decodes key frames only
and converts no frames; drawing it into a canvas converts the latest.
canvas drawImage(video) and createImageBitmap(video) take the current
frame once the element has current data (nothing before), tainting the
canvas for a cross-origin video without CORS
(`Web.Canvas.ScriptObjects.VideoElementSource`).

**Native controls.** With `controls` a video gets a floating bar (6 px
in, rounded, dark and translucent: play/pause, the seek track with what
is buffered, the time, mute and volume, fullscreen; a centre play
button while paused) and an audio element a 300 x 40 bar; hovered
buttons take the accent gradient. The geometry is `Web.Media.Controls`,
the drawing `Web.Paint.MediaControls`, the behaviour
`platform/79-media-controls.js`; a controls change repaints only the
element's box.
Decoders of a page use at most three threads each (`VideoThreadCount`,
`Av1DecoderThreadCount`).

**Media Source Extensions.** A MediaSource attached to an element is a
media session whose player reads track buffers instead of a resource:

| unit | does |
|---|---|
| `WebMedia.SegmentParsers` | the segment parser loop's base: bytes appended, the init segment's tracks, coded frames (decode and presentation time, duration, key frame, trims; microseconds) |
| `WebMedia.WebmSegments` | WebM: the EBML header, Info and Tracks make the init segment (a `TMatroskaDemuxer` over them gives the tracks); Clusters of known or unknown size are gathered block by block, and each batch is read by a demuxer over the init segment plus that cluster, so lacing, timestamps and Opus trims are as in file playback |
| `WebMedia.Mp4Segments` | fragmented MP4: moov opens a `TMp4Demuxer` kept for the stream; each moof with its mdat goes through libmedia's movie fragment reader into the demuxer's track states (`TMp4Demuxer.TrackStates`) |
| `WebMedia.TrackBuffers` | a track's coded frames in decode order, buffered ranges, removal by presentation range with dependent frames up to the next key frame, eviction (played GOPs first, then far-future ones), the read position |
| `WebMedia.SourceBuffers` | a SourceBuffer: the init segment received algorithm, coded frame processing (timestampOffset, segments and sequence modes, discontinuities, the append window, frame durations from the next frame when missing, overlaps), remove, abort, the quota (150 MB video, 12 MB audio) |
| `WebMedia.MediaSources` | the MediaSource: its buffers, duration, endOfStream (the duration becomes the highest end), buffered as the intersection |
| `WebMedia.SourceReader` | the player's packet source: the first video and audio track buffers, packets by decode time, waiting (not ending) when the data runs out before endOfStream |

The page side is `platform/79-media-source.js` (MediaSource,
SourceBuffer, SourceBufferList, ManagedMediaSource, ManagedSourceBuffer,
BufferedChangeEvent) over `Web.Script.NativeMediaSource`; appends are
parsed when appendBuffer is called and the events follow in order. A
seek lands on the last frame there is when the reader waits for appends
(the presenter does not wait for a next frame that cannot come). A
seek into a gap before the end of what is buffered waits for appends
also after endOfStream() (`TTrackBuffer.SeekAwaitsData`): YouTube's
player seeks back into a gap of a source it ended and appends there
(appending reopens the source); ending the reading there instead had
the seek land at the end or stall until the player gave up. `make
web-media-test` (`WebMediaTest FIXTURES mse` alone) checks it. Not
yet: changeType switching parsers, audioTracks/videoTracks, MediaSource
in workers, a MediaSource attached again within the same task (media
element src changes are seen a task later).

**Memory.** `Web.MemoryPressure` runs `ReleaseMediaMemory` (players let
go of the pictures they can make again) at most once a second past
three eighths of the process's limit, and refuses new players past
seven eighths.

**Tests.** `make web-media-test` (tools/WebMediaTest, not part of make
test) makes fixtures with the host's ffmpeg (tools/WebMediaTest/make-
fixtures.sh: VP9+Opus and VP8+Vorbis WebM, AV1 and VP9 MP4, Opus Ogg,
FLAC, MP3, WAV, a broken file) and plays them in pages served by
WebLoadTest's server (which answers byte ranges): canPlayType and
isTypeSupported, the event order up to canplaythrough, resource
selection over `<source>` (H.264 skipped, a 404 fires error), decode
errors, every format's size and duration, seeking (twice, with and
without ranges), the first frame painted in the video's box, and
playing to the end in real time; Media Source Extensions (WebM and
fragmented MP4 appended whole and in pieces, two SourceBuffers, remove,
timestampOffset, a parse error, a seek while open), drawImage and
createImageBitmap of a video, and the native controls painted. It is
not part of make test: its fixtures come from the host's ffmpeg (VP9,
VP8, AV1 and Opus encoders the tree does not have). webbrowse and
wptrun link libwebmedia too (`WebBrowse.Media`), so WPT's media tests
run on the host: html/semantics/embedded-content/media-elements 465 of
916 subtests; media-source 428 of 702 subtests (H.264/AAC media,
workers and MSE-for-WebCodecs are most of the rest).

## Video decoders (libvideo: VP8 and VP9)

libvideo.so (`userland/lib/video`, over libmedia) decodes VP8 (RFC 6386)
and VP9 (profiles 0 to 3: 4:2:0, 4:2:2, 4:4:0 and 4:4:4 at 8, 10 and 12
bits) natively, bit exact with the reference decoder, libvpx: every
picture's MD5 equals vpxdec's. The arithmetic is libvpx's where it
matters (the 16-bit intermediate values of VP8's transforms, VP9's
transforms rounded after every multiplication, the way motion vectors
are clamped and predicted, which pixels intra prediction makes up at the
frame's edges, the loop filters' order), including its quirks (a VP9
error-resilient frame drops the sign biases it just read; VP8 clamps
near vectors whatever the header's clamping type says; a VP9 packet
shows at most its last frame).

`Video.MediaDecoders` registers `TVp8MediaDecoder` and `TVp9MediaDecoder`
with libmedia's video decoder registry (using the unit is enough), so a
program that opens a WebM or MP4 file with libmedia and calls
`CreateVideoDecoder(codecVp8 / codecVp9)` decodes it; mediaplay does,
and `mediaplay -k` prints an MD5 per picture. Neither codec reorders, so
a packet's picture comes out at once with the packet's presentation
time; decoding errors raise `EMediaError`. `Video.Ivf` reads IVF files
(what vpxenc writes; libmedia does not demux them).

The frame contract is libmedia's `Media.Frames`: 8-bit samples as bytes,
10 and 12-bit as 2 bytes little-endian, planes cropped to the visible
size. VP8 frames say BT.601 limited range; VP9's colour space code maps
to the H.273 codes (BT.601, 709, SMPTE 170/240, BT.2020, sRGB as
identity). 4:4:0 has no layout of its own in the contract: such frames
say `pl420` and their chroma planes are full width and half height (the
plane sizes are right; a converter that trusts the layout gets the
colours of the wrong columns, but stays inside the planes).

### VP8

`Vp8.FrameHeader` reads the tag and the first partition's header,
keeping what lasts in `TVp8StreamState` (probabilities and the copy to
go back to when a frame does not keep its updates, segmentation, loop
filter deltas, sign biases). `Vp8.Modes` reads every macroblock's modes
and vectors first (near vectors from above, left and above-left; split
macroblocks), into a grid with a border row and column. Reconstruction
(`Vp8.Reconstruction`) goes row by row, each row's tokens from its
partition (`Vp8.Residuals`): intra prediction (`Vp8.IntraPrediction`,
the picture's border holding 127 above and 129 left, the above-right
pixels of the 4x4 blocks copied down as libvpx does), six tap or
bilinear motion compensation (`Vp8.InterPrediction`; version 3's whole
pixel chroma), the inverse DCT and Walsh-Hadamard transforms. Then the
loop filter (`Vp8.LoopFilter`, normal or simple, levels by segment,
reference and mode), the borders extended (32 luma pixels, so vectors
may point outside), and the last, golden and alternate references
replaced or copied. With several token partitions, rows of different
partitions are reconstructed on worker threads, each a macroblock and
one behind the row above (`TVideoProgress`).

### VP9

A packet's superframe index (if any) splits it into frames.
`Vp9.FrameHeader` reads the uncompressed header (profile, colour format,
size or a reference's size, the 8 reference slots it refreshes, loop
filter, quantizers, segmentation, tiles) and the compressed one
(transform mode, differential probability updates, compound reference
setup). `Vp9.Decoder` keeps the four frame contexts, resets them for key,
intra-only and error-resilient frames as libvpx does, and after the
frame adapts the probabilities from the counts (`Vp9.Probabilities`)
unless the frame is frame-parallel or error resilient.

Pictures (`Vp9.Pictures`) hold 16-bit samples for every bit depth, so
one code path serves 8, 10 and 12 bits; they are a whole number of 64x64
superblocks in size, and keep their motion vectors for the next frame's
prediction. A tile (`Vp9.TileDecoder`) walks its superblocks, splitting
partitions down to blocks; each block's modes (`Vp9.Modes`: segment ids
with temporal prediction, skip, transform size, references with their
contexts, inter modes, switchable filters, motion vectors from up to 8
neighbours and the previous frame, sub-8x8 blocks) are read, then the
block is reconstructed (`Vp9.BlockReconstruction`): intra blocks
transform block by transform block (`Vp9.IntraPrediction`, 10 modes, the
4x4 directional modes their own), inter blocks predicted whole
(`Vp9.InterPrediction`: 8-tap regular, smooth and sharp kernels and
bilinear, compound averaging, references of another size through fixed
point scale steps, edges repeated into a scratch block exactly where
libvpx does) and their residual added. Tokens (`Vp9.Residuals`) use the
scan orders of the transform type and the Pareto table; the transforms
(`Vp9.Transforms`: DCT 4 to 32, ADST 4 to 16, Walsh-Hadamard for
lossless frames) are libvpx's high bit depth ones, converted from its C
by a script. The loop filter (`Vp9.LoopFilter`) runs after all tiles:
superblock by superblock, each plane's vertical then horizontal edges,
4, 8 or 16 wide by transform size, levels by segment, reference and
mode, with libvpx's general (non-4:2:0) edge rules, which give the same
result as its bit mask paths.

Threads: the tile columns of a tile row are decoded at the same time
(they share nothing but disjoint parts of the above contexts and the
mode info), and superblock rows of the loop filter, each two superblocks
behind the row above. Frame-parallel decoding (the next frame starting
while this one finishes) is not done; libvpx dropped it too.

### Threads (Video.WorkerPool)

`TVideoWorkerPool` runs jobs on worker threads (TThread, RTL events) and
reports the first exception of a job from `WaitAll`; `TVideoProgress`
counters let a job wait for another's row (spinning, then yielding),
and are aborted when a job fails so that none waits forever. Decoders use
`DefaultVideoThreadCount` threads (one per processor, at most 8) unless
told otherwise (`Video.MediaDecoders.VideoThreadCount`).

### Tests

`make video-test` builds libvideo and libmedia for the host
(tools/VideoTest, with range checks) and decodes:
- 28 streams `tools/VideoTest/make-vectors.py` makes at build time with
  the host's ffmpeg (test patterns) and vpxenc: VP8 versions 0 to 3, 8
  token partitions, alternate references, error resilience, near
  lossless, real-time with segmentation, odd sizes; VP9 superframes,
  2x2 tiles, lossless, segmentation (variance and cyclic refresh), frame
  parallel, error resilient, no loop filter, profiles 1 (4:4:4, 4:2:2,
  4:4:0), 2 (10 and 12 bits) and 3 (10-bit 4:4:4, 12-bit 4:2:2), and
  scaled references (`scaling-encoder.c`, the host's libvpx asked to
  scale its input internally; left out without a C compiler or libvpx's
  headers), each on one thread and on three, every picture against
  vpxdec's MD5;
- the same streams put in WebM and MP4 files by ffmpeg, through
  libmedia's demuxers and decoder registry as mediaplay -k does;
- every stream damaged 8 ways (bytes changed, packets cut or dropped):
  refusals are fine, range or access errors fail;
- the interface: registration, frame records, timestamps, the IVF
  reader, the boolean decoder against an encoder written in the test;
- the libvpx test vectors when they are in `VIDEO_CONFORMANCE_VECTORS`
  (default ~/Downloads/sources/libvpx-test-vectors: the 61 vp80-0x
  vectors and 48 VP9 ones, quantizers, sizes, tiles, resizing, intra-only,
  show-existing frames, 4:2:2/4:4:0/4:4:4, 10 and 12 bits;
  `prepare-conformance.py` turns their WebM files into IVF); skipped
  without them.

coretest decodes a small VP9 WebM file with `mediaplay -k` and checks
the pictures' MD5s.

## Video: the AV1 decoder (libav1)

**libav1** (`userland/lib/av1`, units `Av1.*`) decodes AV1 (the AOMedia
Video 1 bitstream, royalty free): all of the Main profile in 8 and
10 bits, and the High (4:4:4) and Professional (4:2:2, 12-bit)
profiles' formats too, with every coding tool, film grain synthesis,
and tiles decoded on several threads. It needs only libmedia and the
runtime library, so it builds and is tested on the host as well.
Programs give `TAv1Decoder` the OBUs of a stream a temporal unit at a
time (an IVF frame, a Matroska block, an MP4 sample) and take the
frames it shows as libmedia's `Media.Frames` `TVideoFrame` records: one
plane each for Y, U and V, bytes for 8-bit streams and little-endian
words otherwise, cropped to the coded size (UpscaledWidth by
FrameHeight; the render size is only a hint), with the stream's colour
description. Or they go through libmedia: `Av1.MediaDecoder` registers
`TAv1VideoDecoder` (a `TVideoDecoder`: Configure with the track's av1C
configuration OBUs, SendPacket, ReceiveFrame, Reset) for codecAv1 when a
program uses it, as mediaplay does, so `mediaplay -k` checksums the AV1
frames of WebM, Matroska, MP4, IVF and OBU files (the last two read by
libmedia's `Media.Ivf` and `Media.ObuStream`).

```
  Av1.Decoder         TAv1Decoder: Decode (OBUs, a presentation time),
                      TakeFrame, Reset; operating point 0
  Av1.FrameDecoding   after a frame header: CDFs, previous segment ids,
                      motion field estimation; tile groups (tiles on the
                      worker pool); the wrapup: post filters, motion field
                      storage, the reference update; show_existing_frame
  Av1.Output          the output process: crop, film grain, TVideoFrame
  Av1.MediaDecoder    TAv1VideoDecoder, libmedia's decoder for codecAv1
  Av1.WorkerPool      workers that share a job's indices (tiles, rows)
=========== headers ========================================================
  Av1.SequenceHeader  Av1.FrameHeader (TFrameHeader)  Av1.FrameHeaderParsing
  Av1.BitReader (f(n), uvlc, le, leb128, su, ns)  Av1.References (the slots)
=========== tiles and blocks: syntax ========================================
  Av1.TileDecoding    init_symbol, decode_tile, read_lr, exit_symbol
  Av1.BlockDecoding   decode_partition, decode_block, compute_prediction
  Av1.BlockFlagsSyntax (segment ids, skip, CDEF, delta q/lf, is_inter)
  Av1.IntraModeSyntax Av1.PaletteSyntax Av1.InterModeSyntax
  Av1.ReferenceFrameSyntax Av1.MotionVectorSyntax Av1.TransformSyntax
  Av1.CoefficientSyntax  Av1.ResidualDecoding (transform blocks and trees)
  Av1.SymbolDecoder   the arithmetic decoder (64-bit window)  Av1.CdfContext
=========== prediction and reconstruction ===================================
  Av1.MvPrediction Av1.MvCandidates Av1.WarpSamples   find_mv_stack ...
  Av1.MotionField     motion field estimation (projection) and storage
  Av1.IntraPrediction Av1.IntraEdges Av1.PalettePrediction Av1.ChromaFromLuma
  Av1.InterPrediction Av1.BlockInterPrediction Av1.MotionVectorScaling
  Av1.Warp (local and global warp, shear, warp estimation)  Av1.Obmc
  Av1.CompoundMasks (wedge, difference, inter-intra, distance weights)
  Av1.Reconstruction  Av1.InverseTransform (DCT/ADST/flip/identity 4-64, WHT)
=========== post filters ====================================================
  Av1.PostFilters  Av1.LoopFilter Av1.LoopFilterSamples  Av1.Cdef
  Av1.SuperRes  Av1.LoopRestoration Av1.Wiener Av1.SelfGuided
  Av1.RestorationWindow  Av1.FilmGrain Av1.FilmGrainNoise Av1.FilmGrainScaling
=========== state and tables ================================================
  Av1.FrameContext (frame-wide arrays)  Av1.TileContext (a tile's block)
  Av1.Picture (planes of 16-bit samples)  Av1.Common  Av1.ToolStatistics
  Av1.Constants Av1.Tables Av1.DefaultCdfs Av1.QuantizerMatrices (generated)
```

**Following the specification.** The decoder is the decoding process of
the AV1 Bitstream and Decoding Process Specification written out in
Pascal: the routines carry the specification's names
(`DecodePartition` is decode_partition, `ReadCoefficients` is coeffs( )),
the state keeps its variable names (MiRow, YMode, RefFrame, Mv,
`TBlockInfo` for the per 4x4 arrays YModes, RefFrames, Mvs, MiSizes,
...), and every constant table (scan orders, default CDFs, filter
kernels, quantizer lookups and matrices, Gaussian sequence) is generated
from the specification's own Markdown sources by
`userland/lib/av1/make-tables.py` into checked in include files
(`Av1.Constants.inc`, `Av1.Tables.inc`, `Av1.DefaultCdfs.inc`,
`Av1.QuantizerMatrices.inc`, and the record of adaptive CDFs
`Av1.CdfFields.inc` with its initialization). Where the specification
writes a slow but simple formulation the code takes a faster one with
the same results: the symbol decoder keeps a 64-bit window of inverted
bits instead of reading bit by bit (running out of data shifts in ones,
the specification's zero padding), the coefficient contexts work out
the transform class once per block, CDEF filters a padded copy of each
8x8 block with an "unavailable" value no strength lets through,
unscaled inter prediction inside the reference skips clamping and does
zero fractions as plain scaling.

**State.** A `TFrameContext` holds the frame being decoded: its headers,
CurrFrame, the CDFs it started with and those saved from the tile
context_update_tile_id, and the frame-wide arrays indexed by mode info
position (with room to the next 128 samples and a superblock more,
since blocks reach past the frame's edges and the specification stores
them whole). Each tile is decoded with a `TTileContext` (its symbol
decoder and CDFs, the above and left contexts, the block's variables,
scratch for prediction and reconstruction); tiles write disjoint parts
of the frame's arrays, so several decode at once on the worker pool,
one context per worker. Samples are 16-bit everywhere (8, 10 and
12-bit streams take the same code), in `TPicture` planes with padding
past the right and bottom. A decoded frame becomes one
`TReferenceFrame` (the picture after loop restoration, its sizes and
order hints, the motion field and segmentation map stored compactly,
its CDFs, global motion, loop filter deltas, segmentation features and
film grain parameters) that every slot refresh_frame_flags names shares,
counting references.

**Post filters.** After the last tile group the frame wrapup runs the
deblocking filter (in place: all vertical edges of a plane, then all
horizontal ones), CDEF (into a copy), superres upscaling and loop
restoration (into another copy), each on the worker pool by superblock
rows or restoration stripes: within one pass of the deblocking filter
no two edges touch the same samples (filter lengths follow the
transform sizes on both sides), so rows can go in any order. Film grain
is added to the output frame only, as the specification's output
process does, never to the reference.

**Threads.** `TAv1Decoder.Create(ThreadCount)` makes a pool of
ThreadCount workers (the calling thread and ThreadCount - 1 threads,
`Av1.WorkerPool`); the tiles of a tile group and the rows of each post
filter are shared between them. A stream of one tile still gets its
post filters spread over the workers.

**Tests.** `make av1-test` builds libav1 on the host with range checks
(`tools/Av1Test`) and decodes the streams `tools/Av1Test/make-fixtures.py`
makes at build time with the host's encoders: aomenc with each tool and
format switched on (intra only, inter at several speeds, global and
local warp, OBMC, compound modes, 10 and 12 bits, 4:4:4 and 4:2:2,
monochrome, palettes and intra block copy, film grain, superres,
uniform and non-uniform tiles, 128x128 superblocks, lossless, quantizer
matrices, delta q and loop filter, segmentation, error resilience with
switch frames, reference scaling from resize mode, forward key frames),
SvtAv1EncApp and rav1e through ffmpeg; some of them also in WebM, MP4
and Matroska files (ffmpeg, without re-encoding) and as OBU files, read
through libmedia's demuxers and decoder registry. Every frame must equal what
aomdec, libaom's reference decoder, gives, sample for sample, on one
thread and with four, and damaged copies of the streams (bytes changed,
temporal units cut short or dropped) must be decoded or refused with
EAv1Error, never anything worse; the test lists how often each coding tool came up
(`Av1.ToolStatistics`, compiled in only for the test). On the system,
coretest runs `av1check`, which decodes four small streams built into it
(`userland/tests/av1check/Av1Check.Streams.inc`, written by
`tools/Av1Test/make-system-check.py`) on one thread and four and
compares each frame's hash with aomdec's, then decodes the first again
from a WebM file through libmedia; a second coretest line has av1check
write that WebM file and checks mediaplay -k's MD5 of each frame.

**Not done.** Large scale tile decoding (Annex D: tile list OBUs, for
light fields) is not supported, and the scalability metadata's
operating point choice is fixed at 0. Speed comes from tables, integer
arithmetic and threads; there are no SIMD paths yet, and frames are not
decoded in parallel with each other.
