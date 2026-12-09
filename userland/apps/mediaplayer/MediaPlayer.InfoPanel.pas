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
  The information panel, docked under the video: what is playing and
  how the playback keeps up, refreshed twice a second while it is shown:
  the streams, the frames decoded, shown, dropped (late) and skipped
  (the decoder behind), how fast the decoder and the converter go, how
  much audio waits decoded and what the device plays.
}
unit MediaPlayer.InfoPanel;

{$mode objfpc}
{$H+}

interface

uses
  Controls.Base,
  Controls.ListView,
  MediaPlayer.Engine;

type
  TInfoPanel = class(TListView)
  public
    constructor Create(AParent: TControl); override;
    procedure ShowStatistics(Engine: TPlaybackEngine);
  end;

implementation

uses
  SysUtils,
  Media.Packets,
  Media.SeekPositions;

constructor TInfoPanel.Create(AParent: TControl);
begin
  inherited Create(AParent);
  AddColumn('Property', 140);
  AddColumn('Value', 360);
  SpringColumn := 1;
end;

function FrameRateText(Track: TMediaTrack): string;
begin
  Result := 'unknown';
  if (Track.FrameRateNumerator > 0) and (Track.FrameRateDenominator > 0) then
    Result := FormatFloat('0.###', Track.FrameRateNumerator / Track.FrameRateDenominator) + ' fps';
end;

procedure TInfoPanel.ShowStatistics(Engine: TPlaybackEngine);
var
  Rows: array of array[0..1] of string;
  Statistics: TPlaybackStatistics;
  Index: LongInt;

  procedure Add(const Name, Value: string);
  begin
    SetLength(Rows, Length(Rows) + 1);
    Rows[High(Rows)][0] := Name;
    Rows[High(Rows)][1] := Value;
  end;

begin
  Rows := nil;
  if (Engine = nil) or (Engine.State = StateClosed) then
    Add('File', 'nothing open')
  else
  begin
    Statistics := Engine.Statistics;
    Add('File', ExtractFileName(Engine.Path) + ' (' + Engine.Demuxer.FormatName + ')');
    if Engine.VideoTrack <> nil then
    begin
      Add('Video', Format('%s, %d x %d, %s', [CodecIdName(Engine.VideoTrack.Codec), Engine.VideoTrack.Width,
        Engine.VideoTrack.Height, FrameRateText(Engine.VideoTrack)]));
      Add('Frames', Format('%d decoded, %d shown, %d dropped, %d skipped', [Statistics.FramesDecoded,
        Statistics.FramesPresented, Statistics.FramesDropped, Statistics.FramesSkipped]));
      Add('Decoder', Format('%.1f frames a second; %d waiting; %d damaged', [Statistics.DecodeRate,
        Statistics.VideoQueued, Statistics.VideoErrors]));
      Add('Picture', Format('%.2f ms to convert and scale; last frame %.1f ms late',
        [Statistics.ConversionTime, Statistics.Lateness / 1000]));
    end;
    if Engine.AudioTrack <> nil then
    begin
      Add('Audio', Format('%s, %d Hz, %d channel(s)', [CodecIdName(Engine.AudioTrack.Codec),
        Engine.AudioTrack.SampleRate, Engine.AudioTrack.Channels]));
      Add('Output', Format('%d Hz, %d channel(s); %d ms decoded ahead; %d KiB written', [Statistics.DeviceRate,
        Statistics.DeviceChannels, Statistics.AudioAhead div 1000, Statistics.AudioBytesWritten div 1024]));
    end
    else if Engine.AudioProblem <> '' then
      Add('Audio', 'none: ' + Engine.AudioProblem);
    Add('Buffered', Format('%d KiB of packets', [Statistics.PacketBytes div 1024]));
    Add('Rate', FormatFloat('0.##', Engine.Speed) + 'x');
  end;
  { Rows are kept and their cells changed, so the list does not flicker. }
  while RowCount > Length(Rows) do
    DeleteRow(RowCount - 1);
  for Index := 0 to High(Rows) do
    if Index < RowCount then
    begin
      if Cells[Index, 0] <> Rows[Index][0] then
        Cells[Index, 0] := Rows[Index][0];
      if Cells[Index, 1] <> Rows[Index][1] then
        Cells[Index, 1] := Rows[Index][1];
    end
    else
      AddRow([Rows[Index][0], Rows[Index][1]]);
end;

end.
