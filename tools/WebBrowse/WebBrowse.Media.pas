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
}

{
  Media playback in webbrowse and wptrun sessions: libwebmedia as the
  media backend with libvideo's and libav1's decoders (silent: no sound
  device on the host), so media elements and Media Source Extensions
  behave as in the browser.
}
unit WebBrowse.Media;

{$mode objfpc}
{$H+}

interface

implementation

uses
  WebMedia.Backend,
  Video.MediaDecoders,
  Av1.MediaDecoder;

initialization
  VideoThreadCount := 2;
  Av1DecoderThreadCount := 2;
end.
