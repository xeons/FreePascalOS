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
  The Media Player's menu bar, laid out as the classic players lay
  theirs out:

    File       Open File, Open Folder, Save Playlist, Recent Files,
               Close, Properties, Exit
    View       Playlist, Information, Full Screen, Zoom 50/100/200%,
               Video Frame (half, normal, double, fit, fill, stretch),
               Aspect Ratio, On Top, Options
    Play       Play/Pause, Stop, Frame Step, Rate, Audio Track,
               Subtitle Track, Volume
    Navigate   Previous, Next, Go To, the jumps
    Favorites  Add to Favorites, the favourites, Clear
    Help       About

  Each item names its command (MediaPlayer.Commands) and shows the key
  the key map gives it; the window refreshes the checks and the lists
  (recent files, tracks, favourites) as a menu opens.
}
unit MediaPlayer.Menus;

{$mode objfpc}
{$H+}

interface

uses
  Controls.Base,
  Controls.Menus,
  MediaPlayer.Commands,
  MediaPlayer.KeyMap,
  MediaPlayer.VideoGeometry;

type
  TMenuCommandEvent = procedure(Command: TPlayerCommand) of object;

  TPlayerMenus = class
  private
    FBar: TMenuBar;
    FKeys: TKeyMap;
    FOnCommand: TMenuCommandEvent;
    FCommandItems: array of TMenuItem;
    procedure CommandChosen(Item: TMenuItem);
    function AddCommand(Menu: TMenuItem; const Text: string; Command: TPlayerCommand): TMenuItem;
  public
    File_, View, Play, Navigate, Favorites, Help: TMenuItem;
    RecentFiles, VideoFrame, AspectRatio, Rate, AudioTracks, SubtitleTracks, Volume: TMenuItem;
    PlaylistItem, InformationItem, FullScreenItem, OnTopItem, MuteItem, PlayItem: TMenuItem;
    FrameItems: array[TFrameMode] of TMenuItem;
    AspectItems: array[TAspectOverride] of TMenuItem;
    constructor Create(Parent: TControl; Keys: TKeyMap; OnCommand: TMenuCommandEvent);
    { The keys shown again (the key map changed). }
    procedure ShowKeys;
    property Bar: TMenuBar read FBar;
  end;

implementation

uses
  SysUtils;

constructor TPlayerMenus.Create(Parent: TControl; Keys: TKeyMap; OnCommand: TMenuCommandEvent);
var
  Mode: TFrameMode;
  Aspect: TAspectOverride;
const
  FrameCaptions: array[TFrameMode] of string = ('&Half Size', '&Normal Size', '&Double Size',
    '&Fit to Window', 'F&ill Window', '&Stretch to Window');
  AspectCaptions: array[TAspectOverride] of string = ('&Default', '&4:3', '&16:9', '&2.35:1', '&1:1');
begin
  inherited Create;
  FKeys := Keys;
  FOnCommand := OnCommand;
  FBar := TMenuBar.Create(Parent);

  File_ := FBar.Menu.Add('&File');
  AddCommand(File_, '&Open File...', CommandOpenFile);
  AddCommand(File_, 'Open &Folder...', CommandOpenFolder);
  AddCommand(File_, '&Save Playlist...', CommandSavePlaylist);
  RecentFiles := File_.Add('&Recent Files');
  File_.AddSeparator;
  AddCommand(File_, '&Close', CommandClose);
  AddCommand(File_, '&Properties', CommandProperties);
  File_.AddSeparator;
  AddCommand(File_, 'E&xit', CommandExit);

  View := FBar.Menu.Add('&View');
  PlaylistItem := AddCommand(View, '&Playlist', CommandPlaylist);
  InformationItem := AddCommand(View, '&Information', CommandInformation);
  View.AddSeparator;
  FullScreenItem := AddCommand(View, '&Full Screen', CommandFullScreen);
  AddCommand(View, 'Zoom &50%', CommandZoom50);
  AddCommand(View, 'Zoom &100%', CommandZoom100);
  AddCommand(View, 'Zoom &200%', CommandZoom200);
  VideoFrame := View.Add('&Video Frame');
  for Mode := Low(TFrameMode) to High(TFrameMode) do
  begin
    FrameItems[Mode] := VideoFrame.Add(FrameCaptions[Mode]);
    FrameItems[Mode].CheckMark := MenuCheckDot;
    FrameItems[Mode].Tag := Ord(Mode);
  end;
  AspectRatio := View.Add('&Aspect Ratio');
  for Aspect := Low(TAspectOverride) to High(TAspectOverride) do
  begin
    AspectItems[Aspect] := AspectRatio.Add(AspectCaptions[Aspect]);
    AspectItems[Aspect].CheckMark := MenuCheckDot;
    AspectItems[Aspect].Tag := Ord(Aspect);
  end;
  OnTopItem := AddCommand(View, 'On &Top', CommandAlwaysOnTop);
  View.AddSeparator;
  AddCommand(View, '&Options...', CommandOptions);

  Play := FBar.Menu.Add('&Play');
  PlayItem := AddCommand(Play, '&Play/Pause', CommandPlayPause);
  AddCommand(Play, '&Stop', CommandStop);
  AddCommand(Play, '&Frame Step', CommandFrameStep);
  Play.AddSeparator;
  Rate := Play.Add('&Rate');
  AddCommand(Rate, '&Faster', CommandRateFaster);
  AddCommand(Rate, '&Slower', CommandRateSlower);
  AddCommand(Rate, '&Normal', CommandRateNormal);
  AudioTracks := Play.Add('&Audio Track');
  SubtitleTracks := Play.Add('Su&btitle Track');
  Volume := Play.Add('&Volume');
  AddCommand(Volume, '&Up', CommandVolumeUp);
  AddCommand(Volume, '&Down', CommandVolumeDown);
  MuteItem := AddCommand(Volume, '&Mute', CommandMute);

  Navigate := FBar.Menu.Add('&Navigate');
  AddCommand(Navigate, '&Previous', CommandPrevious);
  AddCommand(Navigate, '&Next', CommandNext);
  Navigate.AddSeparator;
  AddCommand(Navigate, '&Go To...', CommandGoTo);
  Navigate.AddSeparator;
  AddCommand(Navigate, 'Jump &Back', CommandSeekBack);
  AddCommand(Navigate, 'Jump &Forward', CommandSeekForward);
  AddCommand(Navigate, 'Jump Back (&large)', CommandSeekBackLarge);
  AddCommand(Navigate, 'Jump Forward (l&arge)', CommandSeekForwardLarge);

  Favorites := FBar.Menu.Add('F&avorites');

  Help := FBar.Menu.Add('&Help');
  AddCommand(Help, '&About Media Player', CommandAbout);
end;

function TPlayerMenus.AddCommand(Menu: TMenuItem; const Text: string; Command: TPlayerCommand): TMenuItem;
begin
  Result := Menu.Add(Text, @CommandChosen, FKeys.KeyText(Command));
  Result.Tag := Ord(Command);
  SetLength(FCommandItems, Length(FCommandItems) + 1);
  FCommandItems[High(FCommandItems)] := Result;
end;

procedure TPlayerMenus.CommandChosen(Item: TMenuItem);
begin
  if Assigned(FOnCommand) then
    FOnCommand(TPlayerCommand(Item.Tag));
end;

procedure TPlayerMenus.ShowKeys;
var
  Item: TMenuItem;
begin
  for Item in FCommandItems do
    Item.ShortcutText := FKeys.KeyText(TPlayerCommand(Item.Tag));
end;

end.
