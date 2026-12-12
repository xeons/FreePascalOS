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
  Media Source Extensions in pages: WebM and fragmented MP4 appended
  whole and in pieces, one SourceBuffer per stream, buffered ranges,
  duration, endOfStream and playing to the end, seeking, remove(),
  timestampOffset, a parse error, a seek into a gap of an ended source;
  then a video drawn into a canvas and
  the native controls painted over a video.
}
unit WebMediaTest.MediaSource;

{$mode objfpc}
{$H+}

interface

procedure RunMediaSourceTests;

implementation

uses
  Classes,
  SysUtils,
  TestChecks,
  Drawing.Rectangles,
  Drawing.Surfaces,
  Web.Layout.Document,
  Web.Paint.Painter,
  WebMediaTest.Pages;

const
  Helpers =
    '<script>var log = [], v = document.getElementById("v");' +
    'function finish(text) { document.getElementById("out").textContent = text + " done"; }' +
    'function ranges(r) { var s = []; for (var i = 0; i < r.length; i++)' +
    '  s.push(r.start(i).toFixed(1) + "-" + r.end(i).toFixed(1)); return s.join(","); }' +
    'function split(buffer, count) { var out = [], size = Math.ceil(buffer.byteLength / count);' +
    '  for (var at = 0; at < buffer.byteLength; at += size) out.push(buffer.slice(at, at + size)); return out; }' +
    'function appendAll(sb, chunks, then) { var index = 0;' +
    '  function next() { if (index >= chunks.length) { sb.removeEventListener("updateend", next); then(); return; }' +
    '    sb.appendBuffer(chunks[index++]); }' +
    '  sb.addEventListener("updateend", next); next(); }' +
    'function bytes(name) { return fetch(name).then(function (r) { return r.arrayBuffer(); }); }' +
    'window.onerror = function (m) { finish("script error " + m); };' +
    '</script>';

function RunPage(const Html: string; out Output: string; const What: string): Boolean;
var
  Page: TMediaPage;
begin
  Page := TMediaPage.Create;
  try
    Page.Serve('vp9-opus.webm', 'video/webm');
    Page.Serve('frag.mp4', 'video/mp4');
    Page.Serve('video-only.webm', 'video/webm');
    Page.Serve('audio-only.webm', 'audio/webm');
    Result := Page.Run('<video id=v muted></video>' + Helpers + '<script>' + Html + '</script>', Output, 20000);
    Check(Result, What + ': the page finished (' + Output + Trim(Page.Console) + ')');
  finally
    Page.Free;
  end;
end;

procedure CheckTypes;
var
  Output: string;
begin
  RunPage('finish([MediaSource.isTypeSupported(''video/webm; codecs="vp9,opus"''),' +
    'MediaSource.isTypeSupported(''video/mp4; codecs="vp09.00.10.08"''),' +
    'MediaSource.isTypeSupported(''video/mp4; codecs="avc1.42E01E"''),' +
    'MediaSource.isTypeSupported(''audio/mp4; codecs="mp4a.40.2"''),' +
    'MediaSource.isTypeSupported(''video/webm; codecs="av01.0.05M.08"''),' +
    'MediaSource.isTypeSupported(''video/ogg''), MediaSource.isTypeSupported(""),' +
    'typeof ManagedMediaSource, typeof SourceBuffer].join());', Output, 'types');
  Check(Output = 'true,true,false,false,true,false,false,function,function done',
    'types: isTypeSupported answers what is decoded (' + Output + ')');
end;

{ The whole stream of Name appended in Pieces, endOfStream, played to
  the end. }
procedure CheckPlay(const Name, MimeType: string; Pieces: Integer);
var
  Output, What: string;
begin
  What := 'play ' + Name + ' in ' + IntToStr(Pieces);
  RunPage('var ms = new MediaSource(); v.src = URL.createObjectURL(ms);' +
    'ms.addEventListener("sourceopen", function () { log.push("open");' +
    '  var sb = ms.addSourceBuffer(''' + MimeType + ''');' +
    '  bytes("' + Name + '").then(function (b) { appendAll(sb, split(b, ' + IntToStr(Pieces) + '), function () {' +
    '    log.push("buffered " + ranges(sb.buffered) + " " + ranges(v.buffered) + " " + ms.duration.toFixed(1));' +
    '    ms.endOfStream(); log.push(ms.readyState + " " + ms.duration.toFixed(1)); v.play(); }); }); });' +
    'v.addEventListener("loadedmetadata", function () { log.push("metadata " + v.videoWidth + "x" + v.videoHeight); });' +
    'v.addEventListener("ended", function () { finish(log.join(";") + "|" + v.currentTime.toFixed(1)); });' +
    'v.addEventListener("error", function () { finish("error " + v.error.message); });', Output, What);
  Check(Pos('open;', Output) = 1, What + ': sourceopen (' + Output + ')');
  Check(Pos('metadata 160x120', Output) > 0, What + ': the metadata (' + Output + ')');
  { Fragmented MP4 without a mehd: the duration is unknown (Infinity)
    until endOfStream sets it to what is buffered. }
  Check((Pos('buffered 0.0-2.0 0.0-2.0 2.0', Output) > 0) or (Pos('buffered 0.0-2.0 0.0-2.0 Infinity', Output) > 0),
    What + ': buffered and duration (' + Output + ')');
  Check(Pos(';ended 2.0', Output) > 0, What + ': endOfStream sets the duration (' + Output + ')');
  Check(Pos('|2.0 done', Output) > 0, What + ': played to the end (' + Output + ')');
end;

procedure CheckTwoBuffers;
var
  Output: string;
begin
  RunPage('var ms = new MediaSource(); v.srcObject = ms;' +
    'ms.addEventListener("sourceopen", function () {' +
    '  var video = ms.addSourceBuffer(''video/webm; codecs="vp9"''), audio = ms.addSourceBuffer(''audio/webm; codecs="opus"'');' +
    '  Promise.all([bytes("video-only.webm"), bytes("audio-only.webm")]).then(function (b) {' +
    '    appendAll(video, [b[0]], function () { appendAll(audio, [b[1]], function () {' +
    '      log.push(ms.sourceBuffers.length + " " + ms.activeSourceBuffers.length + " " + ranges(v.buffered));' +
    '      ms.endOfStream(); v.play(); }); }); }); });' +
    'v.addEventListener("ended", function () { finish(log.join(";") + "|" + v.currentTime.toFixed(1)); });' +
    'v.addEventListener("error", function () { finish("error " + v.error.message); });', Output, 'two buffers');
  Check(Output = '2 2 0.0-2.0|2.0 done', 'two buffers: audio and video apart play together (' + Output + ')');
end;

procedure CheckEditing;
var
  Output: string;
begin
  RunPage('var ms = new MediaSource(); v.src = URL.createObjectURL(ms);' +
    'ms.addEventListener("sourceopen", function () {' +
    '  var sb = ms.addSourceBuffer(''video/webm; codecs="vp9,opus"'');' +
    '  bytes("vp9-opus.webm").then(function (b) { appendAll(sb, [b], function () {' +
    '    sb.remove(1, 2); sb.addEventListener("updateend", function removed() {' +
    '      sb.removeEventListener("updateend", removed); log.push("removed " + ranges(sb.buffered));' +
    '      sb.timestampOffset = 10; appendAll(sb, [b], function () {' +
    '        log.push("offset " + ranges(sb.buffered) + " " + ms.duration.toFixed(1));' +
    '        sb.abort(); var events = [];' +
    '        ["error", "updateend"].forEach(function (n) { sb.addEventListener(n, function () { events.push(n); }); });' +
    '        ms.addEventListener("sourceended", function () {' +
    '          finish(log.join(";") + "|" + events.join(",") + "|" + ms.readyState + "|" + (v.error && v.error.code)); });' +
    '        sb.appendBuffer(new Uint8Array([1, 2, 3, 4, 5, 6, 7, 8, 9]));' +
    '      }); }); }); }); });', Output, 'editing');
  Check(Pos('removed 0.0-1.0;', Output) = 1, 'editing: remove() takes the end off (' + Output + ')');
  Check(Pos('offset 0.0-1.0,10.0-12.0 12.0', Output) > 0, 'editing: timestampOffset moves frames (' + Output + ')');
  Check(Pos('|error,updateend|ended|3 done', Output) > 0,
    'editing: a parse error ends the stream with a decode error (' + Output + ')');
end;

procedure CheckSeek;
var
  Output: string;
begin
  RunPage('var ms = new MediaSource(); v.src = URL.createObjectURL(ms);' +
    'ms.addEventListener("sourceopen", function () {' +
    '  var sb = ms.addSourceBuffer(''video/mp4; codecs="vp09.00.10.08,opus"'');' +
    '  bytes("frag.mp4").then(function (b) { appendAll(sb, [b], function () {' +
    '    if (v.readyState > 0) v.currentTime = 1.5;' +
    '    else v.addEventListener("loadedmetadata", function () { v.currentTime = 1.5; }); }); }); });' +
    'v.addEventListener("seeked", function () {' +
    '  finish(v.currentTime.toFixed(1) + "|" + v.readyState + "|" + ranges(v.seekable)); });' +
    'v.addEventListener("error", function () { finish("error " + v.error.message); });', Output, 'seek');
  { Out of view only key frames are decoded: the frame there is, with
    no next one until more is appended, is HAVE_CURRENT_DATA. }
  Check((Output = '1.5|2|0.0-2.0 done') or (Output = '1.5|4|0.0-2.0 done'),
    'seek: a seek in the buffered range lands, the stream still open (' + Output + ')');
end;

{ YouTube's player seeks back into a gap of a source it ended, then
  appends there: the seek waits for the append (reading must not have
  ended at the gap). }
procedure CheckSeekIntoGapAfterEnd;
var
  Output: string;
begin
  RunPage('var ms = new MediaSource(), sb, data, filled = false; v.src = URL.createObjectURL(ms);' +
    'ms.addEventListener("sourceopen", function () {' +
    '  if (sb) return;' +
    '  sb = ms.addSourceBuffer(''video/webm; codecs="vp9,opus"'');' +
    '  bytes("vp9-opus.webm").then(function (b) { data = b; appendAll(sb, [b], function () {' +
    '    sb.timestampOffset = 5; appendAll(sb, [b], function () {' +
    '      ms.endOfStream(); log.push(ranges(v.buffered) + " " + ms.readyState);' +
    '      if (v.readyState > 0) v.currentTime = 3;' +
    '      else v.addEventListener("loadedmetadata", function () { v.currentTime = 3; }); }); }); }); });' +
    'v.addEventListener("seeking", function () { if (filled) return; filled = true;' +
    '  setTimeout(function () { sb.timestampOffset = 2; appendAll(sb, [data], function () {}); }, 300); });' +
    'v.addEventListener("seeked", function () {' +
    '  finish(log.join(";") + "|" + ranges(v.buffered) + " " + ms.readyState + " " + v.currentTime.toFixed(1)); });' +
    'v.addEventListener("error", function () { finish("error " + v.error.message); });', Output, 'seek into a gap');
  Check(Output = '0.0-2.0,5.0-7.0 ended|0.0-4.0,5.0-7.0 open 3.0 done',
    'seek into a gap: an ended source''s seek waits for the append and lands (' + Output + ')');
end;

procedure CheckCanvas;
var
  Page: TMediaPage;
  Output: string;
begin
  Page := TMediaPage.Create;
  try
    Page.Serve('vp9-opus.webm', 'video/webm');
    Page.Run('<video id=v src=vp9-opus.webm preload=auto></video><canvas id=c width=160 height=120></canvas>' +
      '<script>var v = document.getElementById("v"), c = document.getElementById("c").getContext("2d");' +
      'c.drawImage(v, 0, 0); var before = c.getImageData(40, 30, 1, 1).data[3];' +
      'v.addEventListener("loadeddata", function () {' +
      '  c.drawImage(v, 0, 0); var p = c.getImageData(40, 30, 1, 1).data;' +
      '  createImageBitmap(v).then(function (bitmap) {' +
      '    document.getElementById("out").textContent = before + "|" + p[0] + "," + p[1] + "," + p[2] + "|" +' +
      '      bitmap.width + "x" + bitmap.height + " done"; });' +
      '});</script>', Output);
    { testsrc: magenta at (40, 30). }
    Check(Pos('0|', Output) = 1, 'canvas: a video without data draws nothing (' + Output + ')');
    Check(Pos('|160x120 done', Output) > 0, 'canvas: createImageBitmap(video) has its size (' + Output + ')');
    Check((Pos('|25', Output) > 0) and (Pos(',25', Output) > 0), 'canvas: drawImage(video) draws the frame (' + Output +
      Trim(Page.Console) + ')');
  finally
    Page.Free;
  end;
end;

procedure CheckControlsPainted;
var
  Page: TMediaPage;
  Output: string;
  Layout: TDocumentLayout;
  Painter: TDocumentPainter;
  Surface: TSurface;
  Bar, Picture: LongWord;
  Bright: Integer;
begin
  Page := TMediaPage.Create;
  Layout := nil;
  Painter := nil;
  try
    Page.Serve('vp9-opus.webm', 'video/webm');
    Page.Run('<video id=v src=vp9-opus.webm controls style="position:absolute;left:0;top:0;width:320px;' +
      'height:240px"></video><script>document.getElementById("v").addEventListener("loadeddata", function () {' +
      '  document.getElementById("out").textContent = document.getElementById("v").tabIndex + " done"; });' +
      '</script>', Output);
    Page.Environment.RunFor(200);
    Page.Sink.PrepareDocument(Page.Document);
    Layout := TDocumentLayout.Create(Page.Document);
    Layout.SetViewport(400, 300, 1);
    Layout.Update;
    Painter := TDocumentPainter.Create(Layout);
    CreateSurface(Surface, 400, 300, $FFFFFFFF);
    try
      Painter.Paint(Surface, MakeRectangle(0, 0, 400, 300));
      { The floating bar: 6 px in, 40 high, at the bottom; between the
        play button and the seek bar is the bar itself. }
      Bar := GetSurfacePixel(Surface, 160, 197) and $FFFFFF;
      Picture := GetSurfacePixel(Surface, 80, 60) and $FFFFFF;
      { The centre play button of a paused video: white glyph. }
      Bright := GetSurfacePixel(Surface, 160, 97) and $FF;
    finally
      FreeSurface(Surface);
    end;
    Check(((Bar shr 16) < $60) and (((Bar shr 8) and $FF) < $60) and ((Bar and $FF) < $60),
      'controls: the bar is drawn over the picture (' + IntToHex(Bar, 6) + ')');
    Check(Picture <> Bar, 'controls: the picture shows above the bar (' + IntToHex(Picture, 6) + ')');
    Check(Bright > $C0, 'controls: a paused video shows the play button (' + IntToHex(Bright, 2) + ')');
  finally
    Painter.Free;
    Layout.Free;
    Page.Free;
  end;
end;

procedure RunMediaSourceTests;
begin
  CheckTypes;
  CheckPlay('vp9-opus.webm', 'video/webm; codecs="vp9,opus"', 1);
  CheckPlay('vp9-opus.webm', 'video/webm; codecs="vp9,opus"', 7);
  CheckPlay('frag.mp4', 'video/mp4; codecs="vp09.00.10.08,opus"', 1);
  CheckPlay('frag.mp4', 'video/mp4; codecs="vp09.00.10.08,opus"', 5);
  CheckTwoBuffers;
  CheckEditing;
  CheckSeek;
  CheckSeekIntoGapAfterEnd;
  CheckCanvas;
  CheckControlsPainted;
end;

end.
