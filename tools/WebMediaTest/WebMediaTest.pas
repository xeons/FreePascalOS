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
  Media playback in pages on the host: libweb's media elements over
  libwebmedia (libmedia, libvideo, libav1), silent (no sound device),
  with the media served by WebLoadTest's in-process HTTP server.
  "make web-media-test" makes the fixtures and runs it.
}
program WebMediaTest;

{$mode objfpc}
{$H+}

uses
  {$ifdef unix}cthreads,{$endif}
  SysUtils,
  TestChecks,
  WebMedia.Backend,
  Video.MediaDecoders,
  Av1.MediaDecoder,
  WebMediaTest.Pages,
  WebMediaTest.MimeTypes,
  WebMediaTest.Playback,
  WebMediaTest.MediaSource;

begin
  VideoThreadCount := 2;
  Av1DecoderThreadCount := 2;
  if ParamStr(1) <> '' then
    FixtureDirectory := ParamStr(1);
  { "mse" second: only the Media Source Extensions tests. }
  if ParamStr(2) = 'mse' then
  begin
    RunMediaSourceTests;
    FinishChecks('web media test (media source)');
    Exit;
  end;
  RunMimeTypeTests;
  RunPlaybackTests;
  RunMediaSourceTests;
  FinishChecks('web media test');
end.
