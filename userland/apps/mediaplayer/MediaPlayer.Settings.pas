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
  What the Media Player keeps from one run to the next, in the user's
  settings (libconfiguration), group MediaPlayer:

    Left, Top, Width, Height          the window's place (logical units)
    Volume = 0..100, Muted
    FrameMode, Aspect                 the View menu's video frame and
                                      aspect ratio
    OnTop, Playlist, Information      the View menu's toggles
    PlaylistWidth, InformationHeight  the panels' sizes
    Repeat = 0..2, Shuffle
    RememberPlace, RememberPositions, AutoPlay, HideControlsAfter
                                      (Options: Player and Playback)
    SmallStep, Step, LargeStep        jump lengths, seconds
    AudioOutput, Downmix              (Options: Audio)
    Keys = ["NAME=KEY", ...]          keys that differ from the defaults
    RecentFiles, Positions, Favorites the history (MediaPlayer.History)

  Loaded once when the player starts; written when it closes, and when
  the options are saved.
}
unit MediaPlayer.Settings;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Media.Playlists,
  MediaPlayer.VideoGeometry;

type
  TPlayerSettings = record
    Left, Top, Width, Height: LongInt;
    Volume: LongInt;
    Muted: Boolean;
    FrameMode: TFrameMode;
    Aspect: TAspectOverride;
    OnTop: Boolean;
    PlaylistShown, InformationShown: Boolean;
    PlaylistWidth, InformationHeight: LongInt;
    RepeatMode: TRepeatMode;
    Shuffle: Boolean;
    RememberPlace, RememberPositions, AutoPlay: Boolean;
    { Milliseconds of stillness before full screen hides the controls. }
    HideControlsAfter: LongInt;
    SmallStep, Step, LargeStep: LongInt;
    AudioOutput: string;
    Downmix: Boolean;
    Keys: TStringArray;
    RecentFiles, Positions, Favorites: TStringArray;
  end;

const
  DefaultWindowWidth = 880;
  DefaultWindowHeight = 600;

function LoadPlayerSettings: TPlayerSettings;
procedure SavePlayerSettings(const Settings: TPlayerSettings);

implementation

uses
  Configuration.Settings,
  Configuration.Locations;

const
  Group = 'MediaPlayer/';

function LoadPlayerSettings: TPlayerSettings;
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    Result.Left := Store.ReadIntegerWithin(Group + 'Left', -1, -1, 16000);
    Result.Top := Store.ReadIntegerWithin(Group + 'Top', -1, -1, 16000);
    Result.Width := Store.ReadIntegerWithin(Group + 'Width', DefaultWindowWidth, 320, 16000);
    Result.Height := Store.ReadIntegerWithin(Group + 'Height', DefaultWindowHeight, 240, 16000);
    Result.Volume := Store.ReadIntegerWithin(Group + 'Volume', 100, 0, 100);
    Result.Muted := Store.ReadBoolean(Group + 'Muted', False);
    Result.FrameMode := TFrameMode(Store.ReadIntegerWithin(Group + 'FrameMode', Ord(FrameFit), Ord(Low(TFrameMode)),
      Ord(High(TFrameMode))));
    Result.Aspect := TAspectOverride(Store.ReadIntegerWithin(Group + 'Aspect', Ord(AspectDefault),
      Ord(Low(TAspectOverride)), Ord(High(TAspectOverride))));
    Result.OnTop := Store.ReadBoolean(Group + 'OnTop', False);
    Result.PlaylistShown := Store.ReadBoolean(Group + 'Playlist', False);
    Result.InformationShown := Store.ReadBoolean(Group + 'Information', False);
    Result.PlaylistWidth := Store.ReadIntegerWithin(Group + 'PlaylistWidth', 240, 120, 1000);
    Result.InformationHeight := Store.ReadIntegerWithin(Group + 'InformationHeight', 130, 60, 800);
    Result.RepeatMode := TRepeatMode(Store.ReadIntegerWithin(Group + 'Repeat', 0, 0, Ord(High(TRepeatMode))));
    Result.Shuffle := Store.ReadBoolean(Group + 'Shuffle', False);
    Result.RememberPlace := Store.ReadBoolean(Group + 'RememberPlace', True);
    Result.RememberPositions := Store.ReadBoolean(Group + 'RememberPositions', True);
    Result.AutoPlay := Store.ReadBoolean(Group + 'AutoPlay', True);
    Result.HideControlsAfter := Store.ReadIntegerWithin(Group + 'HideControlsAfter', 2000, 500, 30000);
    Result.SmallStep := Store.ReadIntegerWithin(Group + 'SmallStep', 1, 1, 600);
    Result.Step := Store.ReadIntegerWithin(Group + 'Step', 5, 1, 600);
    Result.LargeStep := Store.ReadIntegerWithin(Group + 'LargeStep', 20, 1, 3600);
    Result.AudioOutput := Store.ReadString(Group + 'AudioOutput', '');
    Result.Downmix := Store.ReadBoolean(Group + 'Downmix', False);
    Result.Keys := Store.ReadList(Group + 'Keys', nil);
    Result.RecentFiles := Store.ReadList(Group + 'RecentFiles', nil);
    Result.Positions := Store.ReadList(Group + 'Positions', nil);
    Result.Favorites := Store.ReadList(Group + 'Favorites', nil);
  finally
    Store.Free;
  end;
end;

{ Freeing the settings writes them. }
procedure SavePlayerSettings(const Settings: TPlayerSettings);
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    Store.WriteInteger(Group + 'Left', Settings.Left);
    Store.WriteInteger(Group + 'Top', Settings.Top);
    Store.WriteInteger(Group + 'Width', Settings.Width);
    Store.WriteInteger(Group + 'Height', Settings.Height);
    Store.WriteInteger(Group + 'Volume', Settings.Volume);
    Store.WriteBoolean(Group + 'Muted', Settings.Muted);
    Store.WriteInteger(Group + 'FrameMode', Ord(Settings.FrameMode));
    Store.WriteInteger(Group + 'Aspect', Ord(Settings.Aspect));
    Store.WriteBoolean(Group + 'OnTop', Settings.OnTop);
    Store.WriteBoolean(Group + 'Playlist', Settings.PlaylistShown);
    Store.WriteBoolean(Group + 'Information', Settings.InformationShown);
    Store.WriteInteger(Group + 'PlaylistWidth', Settings.PlaylistWidth);
    Store.WriteInteger(Group + 'InformationHeight', Settings.InformationHeight);
    Store.WriteInteger(Group + 'Repeat', Ord(Settings.RepeatMode));
    Store.WriteBoolean(Group + 'Shuffle', Settings.Shuffle);
    Store.WriteBoolean(Group + 'RememberPlace', Settings.RememberPlace);
    Store.WriteBoolean(Group + 'RememberPositions', Settings.RememberPositions);
    Store.WriteBoolean(Group + 'AutoPlay', Settings.AutoPlay);
    Store.WriteInteger(Group + 'HideControlsAfter', Settings.HideControlsAfter);
    Store.WriteInteger(Group + 'SmallStep', Settings.SmallStep);
    Store.WriteInteger(Group + 'Step', Settings.Step);
    Store.WriteInteger(Group + 'LargeStep', Settings.LargeStep);
    Store.WriteString(Group + 'AudioOutput', Settings.AudioOutput);
    Store.WriteBoolean(Group + 'Downmix', Settings.Downmix);
    Store.WriteList(Group + 'Keys', Settings.Keys);
    Store.WriteList(Group + 'RecentFiles', Settings.RecentFiles);
    Store.WriteList(Group + 'Positions', Settings.Positions);
    Store.WriteList(Group + 'Favorites', Settings.Favorites);
  finally
    Store.Free;
  end;
end;

end.
