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
  mediaplayer - the Media Player

  mediaplayer [FILE|PLAYLIST]...

  Plays video and sound files (WebM, Matroska, MP4, Ogg, FLAC, MP3, WAV,
  IVF, OBU) in a window laid out as the classic single-window players
  are; the files given (and the entries of M3U playlists) make up its
  playlist, the first playing at once.
}
program MediaPlayer;

{$mode objfpc}
{$H+}

uses
  Classes,
  Windowing.Windows,
  MediaPlayer.MainWindow,
  { The video decoders: registered when their units are used. }
  Video.MediaDecoders,
  Av1.MediaDecoder;

var
  Window: TMediaPlayerWindow;
  Paths: TStringList;
  Index: Integer;
begin
  Window := TMediaPlayerWindow.Create;
  Window.Show;
  Paths := TStringList.Create;
  try
    for Index := 1 to ParamCount do
      Paths.Add(ParamStr(Index));
    if Paths.Count > 0 then
      Window.OpenPaths(Paths);
  finally
    Paths.Free;
  end;
  RunMessageLoop;
  Window.Free;
end.
