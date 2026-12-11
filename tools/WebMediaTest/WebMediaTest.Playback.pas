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
  Media elements playing real files through libwebmedia: the events in
  order, metadata, playing to the end, seeking, resource selection,
  errors, byte ranges, every container and codec, and the pictures
  reaching the layout.
}
unit WebMediaTest.Playback;

{$mode objfpc}
{$H+}

interface

procedure RunPlaybackTests;

implementation

uses
  Classes,
  SysUtils,
  TestChecks,
  Drawing.Rectangles,
  Drawing.Surfaces,
  Web.Dom,
  Web.Layout.Document,
  Web.Paint.Painter,
  Web.Text.Fonts,
  WebLoadTest.Server,
  WebMediaTest.Pages;

const
  { Records every media event of #v into log, and finishes (done) on
    the event named by finish. }
  EventLogger =
    '<script>var log = [], v = document.getElementById("v");' +
    'function finish(text) { document.getElementById("out").textContent = text + " done"; }' +
    '["loadstart","progress","suspend","abort","error","emptied","stalled","loadedmetadata","loadeddata",' +
    '"canplay","canplaythrough","playing","waiting","seeking","seeked","ended","durationchange","play",' +
    '"pause","ratechange","resize","volumechange"].forEach(function (n) {' +
    '  v.addEventListener(n, function () { if (log[log.length - 1] !== n) log.push(n); }); });' +
    'function only(names) { return log.filter(function (n) { return names.indexOf(n) >= 0; }).join(","); }' +
    '</script>';

procedure CheckLoadSequence;
var
  Page: TMediaPage;
  Output: string;
begin
  Page := TMediaPage.Create;
  try
    Page.Serve('vp9-opus.webm', 'video/webm');
    Check(Page.Run('<video id=v src=vp9-opus.webm preload=auto></video>' + EventLogger +
      '<script>v.addEventListener("canplaythrough", function () {' +
      '  finish(only(["loadstart","durationchange","loadedmetadata","loadeddata","canplay","canplaythrough"]) +' +
      '    "|" + v.videoWidth + "x" + v.videoHeight + "|" + v.duration.toFixed(2) + "|" + v.readyState + "|" +' +
      '    v.networkState + "|" + v.paused + "|" + v.currentSrc.split("/").pop());' +
      '});</script>', Output), 'load: the video reached canplaythrough (' + Output + Trim(Page.Console) + ')');
    Check(Pos('loadstart,durationchange,loadedmetadata,loadeddata,canplay,canplaythrough|', Output) = 1,
      'load: the events come in order (' + Output + ')');
    Check(Pos('|160x120|2.0', Output) > 0, 'load: the size and duration are known (' + Output + ')');
    Check(Pos('|4|', Output) > 0, 'load: readyState is HAVE_ENOUGH_DATA (' + Output + ')');
    Check(Pos('|true|vp9-opus.webm', Output) > 0, 'load: paused, with currentSrc set (' + Output + ')');
    Check(Pos('Range: bytes=0-', Page.Environment.Site.LastHead('vp9-opus.webm')) > 0,
      'load: the media is fetched with a byte range');
  finally
    Page.Free;
  end;
end;

procedure CheckPlayToEnd;
var
  Page: TMediaPage;
  Output: string;
begin
  Page := TMediaPage.Create;
  try
    Page.Serve('vp9-opus.webm', 'video/webm');
    Check(Page.Run('<video id=v src=vp9-opus.webm muted></video>' + EventLogger +
      '<script>var times = 0, started = 0;' +
      'v.addEventListener("timeupdate", function () { times++; });' +
      'v.addEventListener("ended", function () {' +
      '  finish(only(["play","playing","pause","ended"]) + "|" + (v.currentTime === v.duration) + "|" + v.ended +' +
      '    "|" + v.paused + "|" + (times >= 4) + "|" + (Date.now() - started > 1500));' +
      '});' +
      'v.play().then(function () { started = Date.now(); log.push("resolved"); });</script>', Output),
      'play: the video played to its end (' + Output + Trim(Page.Console) + ')');
    Check(Pos('play,playing,pause,ended|true|true|true|true|true', Output) = 1,
      'play: play, playing, pause and ended, at the end, in real time (' + Output + ')');
    Check(Page.Evaluate('log.indexOf("resolved") >= 0') = 'true', 'play: the play() promise resolved');
    Check(Page.Evaluate('log.filter(function (n) { return n === "playing" || n === "canplay"; }).join()') =
      'canplay,playing', 'play: no second canplay/playing pair while the sound starts (' + Page.Evaluate('log.join()') + ')');
    { No layout here: the video is out of view, so only key frames are
      decoded (one a second). }
    Check(StrToIntDef(Page.Evaluate('v.getVideoPlaybackQuality().totalVideoFrames'), 0) >= 2,
      'play: the key frames of a video out of view were shown (' + Page.Evaluate('v.getVideoPlaybackQuality().totalVideoFrames') + ')');
  finally
    Page.Free;
  end;
end;

procedure CheckSeeking;
var
  Page: TMediaPage;
  Output: string;
begin
  Page := TMediaPage.Create;
  try
    Page.Serve('vp9-opus.webm', 'video/webm');
    Check(Page.Run('<video id=v src=vp9-opus.webm></video>' + EventLogger +
      '<script>var stage = 0;' +
      'v.addEventListener("loadedmetadata", function () { v.currentTime = 1.5;' +
      '  log.push("set:" + v.seeking + ":" + v.currentTime); });' +
      'v.addEventListener("seeked", function () {' +
      '  if (stage++ === 0) { log.push("at:" + v.currentTime.toFixed(2)); v.currentTime = 0.25; return; }' +
      '  finish(log.filter(function (n) { return /^(seek|set:|at:)/.test(n); }).join(",") + "|" +' +
      '    v.currentTime.toFixed(2) + "|" + v.readyState); });</script>', Output),
      'seek: both seeks finished (' + Output + Trim(Page.Console) + ')');
    Check(Pos('set:true:1.5,seeking,seeked,at:1.50,seeking,seeked|0.25|', Output) = 1,
      'seek: seeking and seeked, the position at the target (' + Output + ')');
    Check((Pos('|0.25|3', Output) > 0) or (Pos('|0.25|4', Output) > 0),
      'seek: data at the new position (' + Output + ')');
  finally
    Page.Free;
  end;
end;

procedure CheckSourceSelection;
var
  Page: TMediaPage;
  Output: string;
begin
  Page := TMediaPage.Create;
  try
    Page.Serve('vp8-vorbis.webm', 'video/webm');
    Check(Page.Run('<video id=v>' +
      '<source src=h264.mp4 type=''video/mp4; codecs="avc1.42E01E, mp4a.40.2"''>' +
      '<source src=missing.webm type=video/webm>' +
      '<source src=vp8-vorbis.webm type=''video/webm; codecs="vp8, vorbis"''></video>' + EventLogger +
      '<script>var errors = 0;' +
      'document.querySelectorAll("source")[1].addEventListener("error", function () { errors++; });' +
      'v.addEventListener("loadeddata", function () {' +
      '  finish(v.currentSrc.split("/").pop() + "|" + errors + "|" + v.videoWidth + "|" + (v.error === null)); });' +
      '</script>', Output), 'sources: a source was picked (' + Output + Trim(Page.Console) + ')');
    Check(Output = 'vp8-vorbis.webm|1|128|true done',
      'sources: H.264 skipped, the missing one fires error, VP8 plays (' + Output + ')');
  finally
    Page.Free;
  end;
end;

procedure CheckErrors;
var
  Page: TMediaPage;
  Output: string;
begin
  Page := TMediaPage.Create;
  try
    Page.Serve('broken.webm', 'video/webm');
    Check(Page.Run('<video id=v src=broken.webm></video>' + EventLogger +
      '<script>v.addEventListener("error", function () {' +
      '  finish(v.error.code + "|" + v.networkState + "|" + v.readyState + "|" + only(["loadstart","error"])); });' +
      'v.play().catch(function (e) { log.push("rejected:" + e.name); });</script>', Output),
      'errors: a broken file fires error (' + Output + Trim(Page.Console) + ')');
    Check(Output = '4|3|0|loadstart,error done', 'errors: MEDIA_ERR_SRC_NOT_SUPPORTED, NETWORK_NO_SOURCE (' +
      Output + ')');
    Page.Environment.RunFor(100);
    Check(Page.Evaluate('log.indexOf("rejected:NotSupportedError") >= 0') = 'true',
      'errors: the pending play() is rejected with NotSupportedError (' + Page.Evaluate('log.join()') + ')');
  finally
    Page.Free;
  end;
end;

procedure CheckFormats;
const
  Names: array[0..6] of string = ('vp8-vorbis.webm', 'av1.mp4', 'vp9.mp4', 'tone.ogg', 'tone.flac', 'tone.mp3',
    'tone.wav');
  Types: array[0..6] of string = ('video/webm', 'video/mp4', 'video/mp4', 'audio/ogg', 'audio/flac', 'audio/mpeg',
    'audio/wav');
  Expected: array[0..6] of string = ('128x96', '96x64', '96x64', '0x0', '0x0', '0x0', '0x0');
var
  Page: TMediaPage;
  Output: string;
  Index: Integer;
begin
  for Index := 0 to High(Names) do
  begin
    Page := TMediaPage.Create;
    try
      Page.Serve(Names[Index], Types[Index]);
      Check(Page.Run('<video id=v src=' + Names[Index] + ' preload=auto></video>' + EventLogger +
        '<script>v.addEventListener("canplay", function () {' +
        '  finish(v.videoWidth + "x" + v.videoHeight + "|" + Math.round(v.duration)); });' +
        'v.addEventListener("error", function () { finish("error " + v.error.code + " " + v.error.message); });' +
        '</script>', Output), 'formats: ' + Names[Index] + ' loads (' + Output + Trim(Page.Console) + ')');
      Check(Output = Expected[Index] + '|' + IntToStr(1 + Ord(Index = 0)) + ' done',
        'formats: ' + Names[Index] + ' has its size and duration (' + Output + ')');
    finally
      Page.Free;
    end;
  end;
end;

procedure CheckWholeBody;
var
  Page: TMediaPage;
  Output: string;
begin
  Page := TMediaPage.Create;
  try
    Page.Serve('vp9-opus.webm', 'video/webm', False);
    Check(Page.Run('<video id=v src=vp9-opus.webm></video>' + EventLogger +
      '<script>v.addEventListener("loadedmetadata", function () { v.currentTime = 1.9; });' +
      'v.addEventListener("seeked", function () { finish(v.currentTime.toFixed(1) + "|" + v.seekable.end(0)); });' +
      '</script>', Output), 'no ranges: a server without ranges still seeks (' + Output + Trim(Page.Console) + ')');
    Check(Pos('1.9|2', Output) = 1, 'no ranges: the seek lands (' + Output + ')');
  finally
    Page.Free;
  end;
end;

procedure CheckPicture;
var
  Page: TMediaPage;
  Output: string;
  Layout: TDocumentLayout;
  Painter: TDocumentPainter;
  Surface: TSurface;
  Pixel: LongWord;
begin
  Page := TMediaPage.Create;
  Layout := nil;
  Painter := nil;
  try
    Page.Serve('vp9-opus.webm', 'video/webm');
    Check(Page.Run('<video id=v src=vp9-opus.webm style="position:absolute;left:0;top:0;width:160px;height:120px">' +
      '</video>' + EventLogger + '<script>v.addEventListener("loadeddata", function () { finish("ok"); });</script>',
      Output), 'picture: the first frame is there (' + Output + ')');
    Page.Environment.RunFor(200);
    Page.Sink.PrepareDocument(Page.Document);
    Layout := TDocumentLayout.Create(Page.Document);
    Layout.SetViewport(400, 300, 1);
    Layout.Update;
    Painter := TDocumentPainter.Create(Layout);
    CreateSurface(Surface, 400, 300, $FFFFFFFF);
    try
      Painter.Paint(Surface, MakeRectangle(0, 0, 400, 300));
      { testsrc: magenta at (40, 30) in the first frame. }
      Pixel := GetSurfacePixel(Surface, 40, 30) and $FFFFFF;
    finally
      FreeSurface(Surface);
    end;
    Check((Pixel shr 16 > $E0) and (Pixel and $FF > $E0) and ((Pixel shr 8) and $FF < $30), 'picture: the frame is painted in the box (' + IntToHex(Pixel, 6) + ')');
  finally
    Painter.Free;
    Layout.Free;
    Page.Free;
  end;
end;

procedure RunPlaybackTests;
begin
  WebFontDirectory := TestFontDirectory;
  ResetWebFontLibrary;
  CheckLoadSequence;
  CheckSourceSelection;
  CheckErrors;
  CheckFormats;
  CheckSeeking;
  CheckWholeBody;
  CheckPicture;
  CheckPlayToEnd;
end;

end.
