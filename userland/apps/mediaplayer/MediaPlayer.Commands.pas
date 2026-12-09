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
  What the Media Player can be told to do: one list for the menus, the
  toolbar, the keys (MediaPlayer.KeyMap) and the Keys page of the
  options, with a name each is kept under in the settings and the words
  the Keys page shows.
}
unit MediaPlayer.Commands;

{$mode objfpc}
{$H+}

interface

type
  TPlayerCommand = (
    CommandNone,
    CommandOpenFile, CommandOpenFolder, CommandSavePlaylist, CommandClose, CommandProperties, CommandExit,
    CommandPlayPause, CommandStop, CommandFrameStep, CommandPrevious, CommandNext,
    CommandSeekBackSmall, CommandSeekForwardSmall, CommandSeekBack, CommandSeekForward,
    CommandSeekBackLarge, CommandSeekForwardLarge, CommandGoTo,
    CommandRateFaster, CommandRateSlower, CommandRateNormal,
    CommandVolumeUp, CommandVolumeDown, CommandMute,
    CommandFullScreen, CommandLeaveFullScreen, CommandZoom50, CommandZoom100, CommandZoom200,
    CommandAlwaysOnTop, CommandPlaylist, CommandInformation, CommandOptions,
    CommandAddFavorite, CommandAbout);

const
  FirstCommand = CommandOpenFile;
  LastCommand = CommandAbout;

{ The name in the settings ("PlayPause"). }
function CommandName(Command: TPlayerCommand): string;
{ What the Keys page shows ("Play/Pause"). }
function CommandCaption(Command: TPlayerCommand): string;
{ The command of a settings name; CommandNone if there is none. }
function CommandOfName(const Name: string): TPlayerCommand;

implementation

uses
  SysUtils;

const
  Names: array[TPlayerCommand] of string = ('None',
    'OpenFile', 'OpenFolder', 'SavePlaylist', 'Close', 'Properties', 'Exit',
    'PlayPause', 'Stop', 'FrameStep', 'Previous', 'Next',
    'SeekBackSmall', 'SeekForwardSmall', 'SeekBack', 'SeekForward',
    'SeekBackLarge', 'SeekForwardLarge', 'GoTo',
    'RateFaster', 'RateSlower', 'RateNormal',
    'VolumeUp', 'VolumeDown', 'Mute',
    'FullScreen', 'LeaveFullScreen', 'Zoom50', 'Zoom100', 'Zoom200',
    'AlwaysOnTop', 'Playlist', 'Information', 'Options',
    'AddFavorite', 'About');
  Captions: array[TPlayerCommand] of string = ('',
    'Open File', 'Open Folder', 'Save Playlist', 'Close', 'Properties', 'Exit',
    'Play/Pause', 'Stop', 'Frame Step', 'Previous', 'Next',
    'Jump Back (small)', 'Jump Forward (small)', 'Jump Back', 'Jump Forward',
    'Jump Back (large)', 'Jump Forward (large)', 'Go To',
    'Faster', 'Slower', 'Normal Rate',
    'Volume Up', 'Volume Down', 'Mute',
    'Full Screen', 'Leave Full Screen', 'Zoom 50%', 'Zoom 100%', 'Zoom 200%',
    'Always on Top', 'Playlist', 'Information', 'Options',
    'Add to Favorites', 'About');

function CommandName(Command: TPlayerCommand): string;
begin
  Result := Names[Command];
end;

function CommandCaption(Command: TPlayerCommand): string;
begin
  Result := Captions[Command];
end;

function CommandOfName(const Name: string): TPlayerCommand;
var
  Command: TPlayerCommand;
begin
  for Command := FirstCommand to LastCommand do
    if SameText(Names[Command], Name) then
      Exit(Command);
  Result := CommandNone;
end;

end.
