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
  libwebmedia: media playback for libweb's audio and video elements over
  libmedia (the containers, the audio decoders, the pipeline), libvideo
  (VP8, VP9), libav1 (AV1) and libaudio (the sound device). A program
  plays media in its pages by using this unit (and, if it restricts
  itself, calling PrepareMediaAudio first).

  The decoders of a page's videos use at most three threads each: a
  page may play several at once beside its own work.
}
unit WebMedia.Contents;

{$mode objfpc}
{$H+}

interface

uses
  WebMedia.MimeTypes,
  WebMedia.Clock,
  WebMedia.AudioDevices,
  WebMedia.SystemAudio,
  WebMedia.AudioOutput,
  WebMedia.Presenter,
  WebMedia.PacketSources,
  WebMedia.PacketReader,
  WebMedia.Player,
  WebMedia.SegmentParsers,
  WebMedia.WebmSegments,
  WebMedia.Mp4Segments,
  WebMedia.TrackBuffers,
  WebMedia.SourceBuffers,
  WebMedia.MediaSources,
  WebMedia.SourceReader,
  WebMedia.Backend,
  Video.MediaDecoders,
  Av1.MediaDecoder;

implementation

const
  PageDecoderThreads = 3;

initialization
  if VideoThreadCount = 0 then
    VideoThreadCount := PageDecoderThreads;
  if Av1DecoderThreadCount = 0 then
    Av1DecoderThreadCount := PageDecoderThreads;
end.
