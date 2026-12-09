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
  AppsTest: the Media Player's plain logic: the key map (defaults, key
  names both ways, rebinding, what is kept in the settings), where the
  picture goes (frame modes, aspect ratios, zoomed sizes), the recent
  files and remembered positions, and what Properties says of a file's
  streams.
}
unit AppsTest.MediaPlayer;

{$mode objfpc}
{$H+}

interface

procedure TestMediaPlayer;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Controls.Keys,
  Media.Packets,
  Media.Demuxers,
  AppsTest.Checks,
  MediaPlayer.Commands,
  MediaPlayer.KeyMap,
  MediaPlayer.VideoGeometry,
  MediaPlayer.History,
  MediaPlayer.MediaInfo,
  MediaPlayer.Subtitles;

const
  KeyPeriod = $34;

procedure TestKeyMap;
var
  Keys: TKeyMap;
  Code, Modifiers: LongWord;
  Changes: TStringArray;
begin
  Keys := TKeyMap.Create;
  try
    Check('space plays and pauses', Keys.CommandFor(KeySpace, 0) = CommandPlayPause);
    Check('right jumps', Keys.CommandFor(KeyArrowRight, 0) = CommandSeekForward);
    Check('ctrl+left jumps far back', Keys.CommandFor(KeyArrowLeft, ModifierControl) = CommandSeekBackLarge);
    Check('alt+1 zooms to half', Keys.CommandFor($02, ModifierAlt) = CommandZoom50);
    Check('alt+3 zooms to double', Keys.CommandFor($04, ModifierAlt) = CommandZoom200);
    Check('ctrl+g goes to', Keys.CommandFor(KeyG, ModifierControl) = CommandGoTo);
    Check('enter is full screen', Keys.CommandFor(KeyEnter, 0) = CommandFullScreen);
    Check('the full stop steps a frame', Keys.CommandFor(KeyPeriod, 0) = CommandFrameStep);
    Check('up is louder', Keys.CommandFor(KeyArrowUp, 0) = CommandVolumeUp);
    Check('down is quieter', Keys.CommandFor(KeyArrowDown, 0) = CommandVolumeDown);
    Check('caps lock and such are no command', Keys.CommandFor($3A, 0) = CommandNone);
    Check('held keys beyond shift, ctrl, alt do not count', Keys.CommandFor(KeySpace, $80) = CommandPlayPause);
    CheckText('key text', Keys.KeyText(CommandSeekBackLarge), 'Ctrl+Left');
    CheckText('key text with alt', Keys.KeyText(CommandZoom100), 'Alt+2');
    CheckText('shift and ctrl in order', KeyName(KeyArrowRight, ModifierShift or ModifierControl), 'Ctrl+Shift+Right');
    Check('parse a key name', ParseKeyName('ctrl+shift+right', Code, Modifiers) and (Code = KeyArrowRight) and
      (Modifiers = ModifierControl or ModifierShift));
    Check('parse Num+', ParseKeyName('Ctrl+Num+', Code, Modifiers) and (Code = KeyNumpadPlus) and
      (Modifiers = ModifierControl));
    Check('refuse an unknown key', not ParseKeyName('Ctrl+Banana', Code, Modifiers));
    Check('no changes at first', Length(Keys.Changes) = 0);
    { A key taken by another command leaves it. }
    Keys.Bind(CommandStop, KeySpace, 0);
    Check('rebound key runs its new command', Keys.CommandFor(KeySpace, 0) = CommandStop);
    CheckText('the old command lost it', Keys.KeyText(CommandPlayPause), '');
    Changes := Keys.Changes;
    CheckNumber('two changes kept', Length(Changes), 2);
    Keys.ResetToDefaults;
    Check('defaults again', Keys.CommandFor(KeySpace, 0) = CommandPlayPause);
    Keys.ApplyChanges(Changes);
    Check('changes applied from the settings', (Keys.CommandFor(KeySpace, 0) = CommandStop) and
      (Keys.KeyText(CommandPlayPause) = ''));
    Keys.ApplyChanges(['Nonsense=Space', 'PlayPause=Ctrl+Banana', 'Mute=']);
    CheckText('bad lines passed over, an empty key clears', Keys.KeyText(CommandMute), '');
    Check('command names both ways', CommandOfName(CommandName(CommandGoTo)) = CommandGoTo);
  finally
    Keys.Free;
  end;
end;

procedure TestGeometry;
var
  Box: TPictureBox;
  Width, Height: LongInt;
begin
  CheckNear('aspect from the coded size', PictureAspect(640, 360, 0, 0, AspectDefault), 16 / 9, 1e-9);
  CheckNear('aspect from the display size', PictureAspect(720, 576, 1024, 576, AspectDefault), 16 / 9, 1e-9);
  CheckNear('aspect chosen', PictureAspect(640, 360, 0, 0, Aspect4By3), 4 / 3, 1e-9);
  Box := PlacePicture(800, 600, 640, 360, 16 / 9, FrameFit);
  Check('fit: full width, bars above and below', (Box.Left = 0) and (Box.Width = 800) and (Box.Height = 450) and
    (Box.Top = 75));
  Box := PlacePicture(800, 600, 640, 360, 16 / 9, FrameFill);
  Check('fill: full height, cropped at the sides', (Box.Height = 600) and (Box.Width = 1067) and (Box.Left = -133));
  Box := PlacePicture(800, 600, 640, 360, 16 / 9, FrameStretch);
  Check('stretch: the whole area', (Box.Left = 0) and (Box.Top = 0) and (Box.Width = 800) and (Box.Height = 600));
  Box := PlacePicture(800, 600, 640, 360, 16 / 9, FrameNormal);
  Check('normal size centred', (Box.Width = 640) and (Box.Height = 360) and (Box.Left = 80) and (Box.Top = 120));
  Box := PlacePicture(800, 600, 640, 360, 16 / 9, FrameDouble);
  Check('double size past the edges', (Box.Width = 1280) and (Box.Left = -240));
  Box := PlacePicture(801, 451, 640, 360, 16 / 9, FrameFit);
  Check('fit touches without a seam', (Box.Width = 801) and (Box.Height = 451));
  Box := PlacePicture(0, 600, 640, 360, 16 / 9, FrameFit);
  Check('no area, no picture', (Box.Width = 0) and (Box.Height = 0));
  ZoomedSize(720, 576, 16 / 9, 0.5, Width, Height);
  Check('half size keeps the aspect', (Width = 512) and (Height = 288));
end;

procedure TestHistory;
var
  Recent, Positions: TStringArray;
  Index: LongInt;
begin
  Recent := nil;
  AddRecentFile(Recent, '/a.webm', 3);
  AddRecentFile(Recent, '/b.webm', 3);
  AddRecentFile(Recent, '/a.webm', 3);
  Check('recent: newest first, no repeats', (Length(Recent) = 2) and (Recent[0] = '/a.webm') and
    (Recent[1] = '/b.webm'));
  for Index := 1 to 5 do
    AddRecentFile(Recent, '/' + IntToStr(Index), 3);
  Check('recent: at most the limit', (Length(Recent) = 3) and (Recent[0] = '/5'));
  RemoveRecentFile(Recent, '/4');
  Check('recent: removed', (Length(Recent) = 2) and (Recent[1] = '/3'));
  Positions := nil;
  RememberPosition(Positions, '/a.webm', 61000000, 50);
  RememberPosition(Positions, '/b|c.webm', 5000000, 50);
  CheckNumber('position remembered', RememberedPosition(Positions, '/a.webm'), 61000000);
  CheckNumber('a bar in the name', RememberedPosition(Positions, '/b|c.webm'), 5000000);
  CheckNumber('unknown file starts at 0', RememberedPosition(Positions, '/x.webm'), 0);
  RememberPosition(Positions, '/a.webm', 0, 50);
  CheckNumber('played to the end, forgotten', RememberedPosition(Positions, '/a.webm'), 0);
  CheckNumber('one left', Length(Positions), 1);
end;

type
  TFakeDemuxer = class(TMediaDemuxer)
  public
    procedure Open; override;
    function ReadPacket(out Packet: TMediaPacket): Boolean; override;
    function FormatName: string; override;
  end;

procedure TFakeDemuxer.Open;
var
  Track: TMediaTrack;
begin
  FDuration := 93500000;
  Track := AddTrack;
  Track.Kind := mkVideo;
  Track.Codec := codecVp9;
  Track.CodecName := 'V_VP9';
  Track.Width := 1280;
  Track.Height := 720;
  Track.FrameRateNumerator := 30000;
  Track.FrameRateDenominator := 1001;
  Track := AddTrack;
  Track.Kind := mkAudio;
  Track.Codec := codecOpus;
  Track.CodecName := 'A_OPUS';
  Track.SampleRate := 48000;
  Track.Channels := 6;
  Track.Language := 'eng';
  Track := AddTrack;
  Track.Kind := mkAudio;
  Track.Codec := codecAac;
  Track.CodecName := 'A_AAC';
  Track.SampleRate := 44100;
  Track.Channels := 2;
end;

function TFakeDemuxer.ReadPacket(out Packet: TMediaPacket): Boolean;
begin
  Packet := NewPacket(0);
  Result := False;
end;

function TFakeDemuxer.FormatName: string;
begin
  Result := 'webm';
end;

function RowValue(const Rows: TInfoRows; const Name: string; Occurrence: LongInt = 1): string;
var
  Index: LongInt;
begin
  Result := '';
  for Index := 0 to High(Rows) do
    if Rows[Index].Name = Name then
    begin
      Dec(Occurrence);
      if Occurrence = 0 then
        Exit(Rows[Index].Value);
    end;
end;

procedure TestMediaInfo;
var
  Demuxer: TFakeDemuxer;
  Rows: TInfoRows;
begin
  Demuxer := TFakeDemuxer.Create(nil);
  try
    Demuxer.Open;
    Rows := DescribeMedia(Demuxer, '/videos/trip.webm', 3 * 1024 * 1024, [True, True, False]);
    CheckText('file', RowValue(Rows, 'File'), 'trip.webm');
    CheckText('container', RowValue(Rows, 'Container'), 'webm');
    CheckText('duration', RowValue(Rows, 'Duration'), '00:01:33.500');
    CheckText('size', RowValue(Rows, 'Size'), '3 MiB (3145728 bytes)');
    CheckText('bit rate', RowValue(Rows, 'Bit rate'), '269 kbit/s');
    CheckText('video codec', RowValue(Rows, 'Stream 0 (video)'), 'vp9 [V_VP9]');
    CheckText('resolution', RowValue(Rows, '  Resolution'), '1280 x 720');
    CheckText('frame rate', RowValue(Rows, '  Frame rate'), '29.97 frames a second');
    CheckText('sample rate', RowValue(Rows, '  Sample rate'), '48000 Hz');
    CheckText('channels', RowValue(Rows, '  Channels'), '6 (5.1)');
    CheckText('language', RowValue(Rows, '  Language'), 'eng');
    CheckText('a stream without decoder', RowValue(Rows, '  Decoded'), 'no (this system has no decoder for it)');
  finally
    Demuxer.Free;
  end;
end;

procedure TestSubtitles;
var
  Cues: TSubtitleCues;
begin
  CheckText('SubRip tags left out', SubtitleText('Hello from the <i>first</i> cue', 'S_TEXT/UTF8'),
    'Hello from the first cue');
  CheckText('lines joined', SubtitleText('The second cue'#13#10'on two lines', 'S_TEXT/UTF8'),
    'The second cue / on two lines');
  CheckText('ASS event text', SubtitleText('3,0,Default,,0,0,0,,{\i1}Hi,{\i0} there\Nfriend', 'S_TEXT/ASS'),
    'Hi, there / friend');
  CheckText('entities', SubtitleText('Tom &amp; Jerry', 'S_TEXT/WEBVTT'), 'Tom & Jerry');
  Check('text codecs', IsTextSubtitle('S_TEXT/UTF8') and IsTextSubtitle('S_TEXT/ASS') and
    not IsTextSubtitle('S_HDMV/PGS') and not IsTextSubtitle('S_VOBSUB'));
  Cues := TSubtitleCues.Create;
  try
    Cues.Add(2500000, 1300000, 'second');
    Cues.Add(500000, 1500000, 'first');
    CheckText('nothing before the first cue', Cues.TextAt(100000), '');
    CheckText('the first cue', Cues.TextAt(1000000), 'first');
    CheckText('between cues', Cues.TextAt(2200000), '');
    CheckText('the second cue', Cues.TextAt(3000000), 'second');
    Cues.Add(2500000, 1300000, 'second again');
    CheckNumber('a cue read twice is kept once', Cues.Count, 2);
    Cues.Add(3000000, 0, 'overlapping, no length');
    CheckText('overlapping cues together', Cues.TextAt(3500000), 'second again / overlapping, no length');
  finally
    Cues.Free;
  end;
end;

procedure TestMediaPlayer;
begin
  TestSubtitles;
  TestKeyMap;
  TestGeometry;
  TestHistory;
  TestMediaInfo;
end;

end.
