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

{ canPlayType and isTypeSupported answer what is decoded, nothing more. }
unit WebMediaTest.MimeTypes;

{$mode objfpc}
{$H+}

interface

procedure RunMimeTypeTests;

implementation

uses
  SysUtils,
  TestChecks,
  Web.Media.Backend,
  WebMedia.MimeTypes;

procedure Expect(const MimeType: string; Expected: TMediaSupport);
begin
  Check(MediaCanPlayType(MimeType) = Expected, 'canPlayType("' + MimeType + '") is ' +
    IntToStr(Ord(Expected)) + ' (got ' + IntToStr(Ord(MediaCanPlayType(MimeType))) + ')');
end;

procedure ExpectSource(const MimeType: string; Expected: Boolean);
begin
  Check(MediaSourceTypeSupported(MimeType) = Expected, 'isTypeSupported("' + MimeType + '") is ' +
    BoolToStr(Expected, True));
end;

procedure RunMimeTypeTests;
begin
  Expect('video/webm', MediaSupportMaybe);
  Expect('video/webm; codecs="vp9, opus"', MediaSupportProbably);
  Expect('video/webm; codecs="vp8, vorbis"', MediaSupportProbably);
  Expect('video/webm; codecs="vp09.00.10.08"', MediaSupportProbably);
  Expect('video/webm; codecs="av01.0.05M.08"', MediaSupportProbably);
  Expect('video/mp4; codecs="av01.0.05M.08, opus"', MediaSupportProbably);
  Expect('video/mp4; codecs="avc1.42E01E"', MediaSupportNone);
  Expect('video/mp4; codecs="avc1.42E01E, mp4a.40.2"', MediaSupportNone);
  Expect('video/mp4; codecs="hev1.1.6.L93.B0"', MediaSupportNone);
  Expect('audio/mp4; codecs="mp4a.40.2"', MediaSupportNone);
  Expect('video/mp4', MediaSupportMaybe);
  Expect('audio/mpeg', MediaSupportMaybe);
  Expect('audio/ogg; codecs=opus', MediaSupportProbably);
  Expect('audio/ogg; codecs=theora', MediaSupportNone);
  Expect('video/ogg', MediaSupportNone);
  Expect('audio/flac', MediaSupportMaybe);
  Expect('audio/wav; codecs=1', MediaSupportProbably);
  Expect('video/x-flv', MediaSupportNone);
  Expect('application/x-mpegURL', MediaSupportNone);
  Expect('', MediaSupportNone);
  ExpectSource('video/webm; codecs="vp9"', True);
  ExpectSource('audio/webm; codecs="opus"', True);
  ExpectSource('video/mp4; codecs="av01.0.08M.08"', True);
  ExpectSource('video/mp4; codecs="avc1.4d401f"', False);
  ExpectSource('audio/mp4; codecs="mp4a.40.2"', False);
  ExpectSource('video/webm; codecs="vp9"; width=3840; height=2160', False);
  ExpectSource('video/webm; codecs="vp9"; width=1920; height=1080; framerate=30', True);
  ExpectSource('video/webm; codecs="vp09.02.51.10.01.09.16.09.00"; eotf=smpte2084', False);
  ExpectSource('audio/mpeg', False);
  ExpectSource('video/webm; codecs="vp9, opus"', True);
  ExpectSource('video/webm', False);
  ExpectSource('video/webm; codecs=","', False);
  ExpectSource('audio/webm; codecs="vp8"', False);
  ExpectSource('video/mp4; codecs="vp8"', False);
  ExpectSource('audio/webm; codecs="opus"', True);
end;

end.
