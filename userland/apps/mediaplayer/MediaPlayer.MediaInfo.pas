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
  What File > Properties shows of a media file: the container, size and
  length, then each stream (track) with its codec and, for video, the
  resolution, display size and frame rate, for audio the sample rate,
  channels and sample size, with language, name and length where the
  container names them, and whether this system decodes it.

  Plain logic over the demuxer's tracks (make apps-test).
}
unit MediaPlayer.MediaInfo;

{$mode objfpc}
{$H+}

interface

uses
  Media.Packets,
  Media.Demuxers;

type
  TInfoRow = record
    Name, Value: string;
  end;
  TInfoRows = array of TInfoRow;

function DescribeMedia(Demuxer: TMediaDemuxer; const Path: string; FileSize: Int64;
  Decodable: array of Boolean): TInfoRows;
function ChannelLayoutName(Channels: LongInt): string;
function FrameRateText(Track: TMediaTrack): string;
function SizeText(Bytes: Int64): string;

implementation

uses
  SysUtils,
  Media.TimeText;

function ChannelLayoutName(Channels: LongInt): string;
begin
  case Channels of
    1: Result := 'mono';
    2: Result := 'stereo';
    3: Result := '3 channels';
    6: Result := '5.1';
    8: Result := '7.1';
  else
    Result := IntToStr(Channels) + ' channels';
  end;
end;

function FrameRateText(Track: TMediaTrack): string;
begin
  Result := 'not given';
  if (Track.FrameRateNumerator > 0) and (Track.FrameRateDenominator > 0) then
    Result := FormatFloat('0.###', Track.FrameRateNumerator / Track.FrameRateDenominator) + ' frames a second';
end;

function SizeText(Bytes: Int64): string;
begin
  if Bytes < 0 then
    Exit('unknown');
  if Bytes < 1024 then
    Result := IntToStr(Bytes) + ' bytes'
  else if Bytes < 1024 * 1024 then
    Result := FormatFloat('0.#', Bytes / 1024) + ' KiB'
  else if Bytes < Int64(1024) * 1024 * 1024 then
    Result := FormatFloat('0.#', Bytes / (1024 * 1024)) + ' MiB'
  else
    Result := FormatFloat('0.##', Bytes / (1024.0 * 1024 * 1024)) + ' GiB';
  Result := Result + ' (' + IntToStr(Bytes) + ' bytes)';
end;

function DescribeMedia(Demuxer: TMediaDemuxer; const Path: string; FileSize: Int64;
  Decodable: array of Boolean): TInfoRows;
var
  Rows: TInfoRows;
  Index: LongInt;
  Track: TMediaTrack;
  Duration: Int64;
  Title: string;

  procedure Add(const Name, Value: string);
  begin
    SetLength(Rows, Length(Rows) + 1);
    Rows[High(Rows)].Name := Name;
    Rows[High(Rows)].Value := Value;
  end;

begin
  Rows := nil;
  Add('File', ExtractFileName(Path));
  Add('Folder', ExtractFileDir(Path));
  Add('Size', SizeText(FileSize));
  Add('Container', Demuxer.FormatName);
  if Demuxer.Duration >= 0 then
    Add('Duration', FormatPreciseTime(Demuxer.Duration))
  else
    Add('Duration', 'unknown');
  if (Demuxer.Duration > 0) and (FileSize > 0) then
    Add('Bit rate', IntToStr(FileSize * 8 * 1000 div Demuxer.Duration) + ' kbit/s');
  for Index := 0 to Demuxer.TrackCount - 1 do
  begin
    Track := Demuxer.Tracks[Index];
    Title := 'Stream ' + IntToStr(Index) + ' (' + MediaKindName(Track.Kind) + ')';
    Add(Title, CodecIdName(Track.Codec) + ' [' + Track.CodecName + ']');
    case Track.Kind of
      mkVideo:
        begin
          Add('  Resolution', IntToStr(Track.Width) + ' x ' + IntToStr(Track.Height));
          if (Track.DisplayWidth > 0) and (Track.DisplayHeight > 0) and
             ((Track.DisplayWidth <> Track.Width) or (Track.DisplayHeight <> Track.Height)) then
            Add('  Display size', IntToStr(Track.DisplayWidth) + ' x ' + IntToStr(Track.DisplayHeight));
          Add('  Frame rate', FrameRateText(Track));
        end;
      mkAudio:
        begin
          Add('  Sample rate', IntToStr(Track.SampleRate) + ' Hz');
          Add('  Channels', IntToStr(Track.Channels) + ' (' + ChannelLayoutName(Track.Channels) + ')');
          { Lossless streams keep a sample size; lossy ones decode to floats. }
          if (Track.BitsPerSample > 0) and (Track.Codec in [codecPcm, codecFlac]) then
            Add('  Sample size', IntToStr(Track.BitsPerSample) + ' bits');
        end;
    end;
    if Track.Duration >= 0 then
    begin
      Duration := Track.ToMicroseconds(Track.Duration);
      if Duration >= 0 then
        Add('  Duration', FormatPreciseTime(Duration));
    end;
    if (Track.Language <> '') and (Track.Language <> 'und') then
      Add('  Language', Track.Language);
    if Track.Name <> '' then
      Add('  Name', Track.Name);
    if (Index <= High(Decodable)) and not Decodable[Index] then
      Add('  Decoded', 'no (this system has no decoder for it)');
  end;
  Result := Rows;
end;

end.
