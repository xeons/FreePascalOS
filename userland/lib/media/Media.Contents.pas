{
  FreePascalOS
  Copyright (C) 2026 Brandon Scott

  This program is free software: you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation, either version 3 of the License, or
  (at your option) any later version.

  This program is distributed in the hope that it will be useful,
  but WITHOUT ANY WARRANTY; without even the implied warranty of
  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
  GNU General Public License for more details.

  You should have received a copy of the GNU General Public License
  along with this program.  If not, see <https://www.gnu.org/licenses/>.

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  The contents of libmedia.so: the frame and packet records, the
  containers (WAV, FLAC, Ogg, Matroska/WebM, MP4, MP3), the audio
  decoders (PCM, FLAC, Vorbis, Opus, MP3), the video decoder registry,
  colour conversion and scaling, resampling and channel mixing, and
  what players share: the demuxing and decode-ahead threads, the
  playback clock, frame scheduling, playlists and M3U, time text and
  seek arithmetic. Compiling this unit
  compiles all of them.
}
unit Media.Contents;

{$mode objfpc}

interface

uses
  Media.Errors,
  Media.Frames,
  Media.ColorConversion,
  Media.Packets,
  Media.ByteReaders,
  Media.Demuxers,
  Media.AudioDecoders,
  Media.VideoDecoders,
  Media.Wav,
  Media.FlacFile,
  Media.Ogg,
  Media.Matroska,
  Media.Mp4,
  Media.Ivf,
  Media.ObuStream,
  Media.Mp3File,
  Media.Containers,
  Media.Pcm,
  Media.Flac,
  Media.Vorbis,
  Media.Opus,
  Media.Mp3,
  Media.AudioCodecs,
  Media.Resampler,
  Media.ChannelMixer,
  Media.AudioConversion,
  Media.VideoScaling,
  Media.TimeText,
  Media.SeekPositions,
  Media.FrameScheduling,
  Media.PlaybackClock,
  Media.Playlists,
  Media.M3u,
  Media.PacketQueues,
  Media.DemuxThread,
  Media.AudioDecodeAhead,
  Media.VideoDecodeAhead;

implementation

end.
