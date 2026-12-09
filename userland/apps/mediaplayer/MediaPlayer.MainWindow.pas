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
  The Media Player's window, laid out as the classic single-window
  players are: the menu bar; the video area (the playlist docked beside
  it, the information panel under it, each shown from the View menu);
  the seek bar across the window; the row of controls (play, pause,
  stop, previous, next, frame step, mute, volume, time); the status
  bar.

  The window owns the playlist and the playback engine
  (MediaPlayer.Engine). A timer, ten times a second, moves the seek bar,
  shows the time, goes on to the next file when one ends, and in full
  screen hides the controls once the pointer has been still for a while
  (moving it brings them back). Commands come from the menus, the
  control row and the keys (MediaPlayer.KeyMap) and are carried out in
  MediaPlayer.MainWindow.Commands.inc.
}
unit MediaPlayer.MainWindow;

{$mode objfpc}
{$H+}

interface

uses
  Classes,
  SysUtils,
  Windowing.Windows,
  Controls.Base,
  Controls.DragData,
  Controls.Window,
  Controls.Menus,
  Controls.Panels,
  Controls.StatusBar,
  Controls.SplitContainer,
  Controls.Timers,
  Media.Playlists,
  MediaPlayer.Commands,
  MediaPlayer.KeyMap,
  MediaPlayer.Settings,
  MediaPlayer.VideoGeometry,
  MediaPlayer.Engine,
  MediaPlayer.Menus,
  MediaPlayer.VideoView,
  MediaPlayer.SeekBar,
  MediaPlayer.ControlBar,
  MediaPlayer.PlaylistPanel,
  MediaPlayer.InfoPanel;

type
  TMediaPlayerWindow = class(TControlWindow)
  private
    FSettings: TPlayerSettings;
    FKeys: TKeyMap;
    FMenus: TPlayerMenus;
    FStatusBar: TStatusBar;
    FBottom: TPanel;
    FSeekBar: TSeekBar;
    FControls: TControlBar;
    FInfoSplit, FPlaylistSplit: TSplitContainer;
    FView: TVideoView;
    FPlaylistPanel: TPlaylistPanel;
    FInfoPanel: TInfoPanel;
    FPlaylist: TPlaylist;
    FEngine: TPlaybackEngine;
    FTimer: TTimer;
    FTicks: LongInt;
    FFullScreen: Boolean;
    FStillSince: QWord;
    FControlsHidden: Boolean;
    FLastSeek: QWord;
    FPendingSeek: Int64;
    FReportedState: TPlayState;
    FLastReport: QWord;
    procedure BuildLayout;
    procedure ApplySettings;
    procedure PlaceStatusPanels;
    procedure UpdateTitle;
    procedure UpdateStatus;
    procedure UpdateMenuChecks(Item: TMenuItem);
    procedure FillRecentFiles(Item: TMenuItem);
    procedure FillTracks(Item: TMenuItem);
    procedure FillFavorites(Item: TMenuItem);
    procedure RecentChosen(Item: TMenuItem);
    procedure AudioTrackChosen(Item: TMenuItem);
    procedure SubtitleTrackChosen(Item: TMenuItem);
    procedure FavoriteChosen(Item: TMenuItem);
    procedure ClearFavoritesChosen(Item: TMenuItem);
    procedure FrameModeChosen(Item: TMenuItem);
    procedure AspectChosen(Item: TMenuItem);
    procedure TimerTicked(Sender: TTimer);
    procedure SeekBarMoved(Sender: TControl; Time: Int64; Final: Boolean);
    procedure VolumeMoved(Sender: TControl);
    procedure ViewDoubleClicked(Sender: TControl);
    procedure ViewWheel(Sender: TControl; Steps: LongInt);
    procedure ViewPointerMoved(Sender: TControl);
    procedure PlaylistPlay(Index: LongInt);
    procedure PlaylistAction(Action: TPlaylistAction);
    procedure SplitMoved(Sender: TControl);
    procedure RootDragOver(Sender: TControl; Data: TDragData; X, Y: LongInt; Modifiers: LongWord;
      var Effect: TDropEffect);
    procedure RootDragDrop(Sender: TControl; Data: TDragData; X, Y: LongInt; Effect: TDropEffect);
    procedure ThumbnailButtonPressed(Sender: TWindow; Number: LongWord);
    procedure RememberCurrentPosition;
    procedure CloseMedia;
    function PlayEntry(Index: LongInt): Boolean;
    procedure PlayNext(Step: LongInt; Automatic: Boolean);
    procedure ReplacePlaylist(Paths: TStrings);
    procedure AddFilesToPlaylist(Paths: TStrings);
    procedure SeekTo(Time: Int64);
    procedure SeekBy(Step: Int64);
    procedure ChangeVolume(Step: LongInt);
    procedure SetMuted(Value: Boolean);
    procedure SetFullScreen(Value: Boolean);
    procedure ShowControls(Shown: Boolean);
    procedure SetPlaylistShown(Shown: Boolean);
    procedure SetInformationShown(Shown: Boolean);
    procedure ZoomWindow(Zoom: Double);
    procedure ChangeRate(Factor: Double);
    procedure SayPlaces;
    procedure SayProgress;
    procedure ShowSubtitle;
    function StartFolder: string;
  protected
    procedure Resized; override;
    procedure KeyDown(Code, Character, Modifiers: LongWord); override;
    procedure CloseRequested; override;
  public
    constructor Create;
    destructor Destroy; override;
    procedure RunCommand(Command: TPlayerCommand);
    { Opens what the command line names: media files and playlists. }
    procedure OpenPaths(Paths: TStrings);
    property Engine: TPlaybackEngine read FEngine;
  end;

implementation

uses
  Math,
  Drawing.Rectangles,
  Windowing.Connection,
  Windowing.Protocol,
  Windowing.TaskbarButtons,
  Configuration.ProgramMenus,
  Controls.Keys,
  Controls.LayoutRules,
  Controls.SplitRules,
  Controls.FileLists,
  Controls.FileDialog,
  Controls.FileNames,
  Controls.NaturalOrder,
  Controls.MessageBoxes,
  Media.Packets,
  Media.TimeText,
  Media.SeekPositions,
  Media.M3u,
  MediaPlayer.History,
  MediaPlayer.GoToDialog,
  MediaPlayer.PropertiesDialog,
  MediaPlayer.OptionsDialog,
  MediaPlayer.Output;

const
  ProgramName = 'Media Player';
  MediaFilter = '*.webm;*.mkv;*.mka;*.mp4;*.m4a;*.m4v;*.mov;*.ogg;*.oga;*.ogv;*.opus;*.flac;*.mp3;*.wav;*.ivf;' +
    '*.obu;*.m3u;*.m3u8';
  MediaExtensions: array[0..15] of string = ('.webm', '.mkv', '.mka', '.mp4', '.m4a', '.m4v', '.mov', '.ogg', '.oga',
    '.ogv', '.opus', '.flac', '.mp3', '.wav', '.ivf', '.obu');
  TimerInterval = 100;
  { Seeks while the seek bar is dragged, at most this often. }
  DragSeekInterval = 150;
  ResumeMargin = 5000000;
  StatusPanelWidth = 110;
  TimePanelWidth = 150;
  { The thumbnail buttons' numbers. }
  ThumbPrevious = 1;
  ThumbPlay = 2;
  ThumbNext = 3;
  OnOff: array[Boolean] of string = ('off', 'on');
  StateNames: array[TPlayState] of string = ('closed', 'stopped', 'playing', 'paused');
  StateCaptions: array[TPlayState] of string = ('', 'Stopped', 'Playing', 'Paused');

function IsMediaFile(const Path: string): Boolean;
var
  Extension: string;
  Index: LongInt;
begin
  Extension := LowerCase(ExtractFileExt(Path));
  for Index := Low(MediaExtensions) to High(MediaExtensions) do
    if MediaExtensions[Index] = Extension then
      Exit(True);
  Result := False;
end;

function IsPlaylistFile(const Path: string): Boolean;
var
  Extension: string;
begin
  Extension := LowerCase(ExtractFileExt(Path));
  Result := (Extension = '.m3u') or (Extension = '.m3u8');
end;

constructor TMediaPlayerWindow.Create;
begin
  FSettings := LoadPlayerSettings;
  if (FSettings.Left < 0) or (FSettings.Top < 0) or not FSettings.RememberPlace then
  begin
    FSettings.Left := 120;
    FSettings.Top := 70;
  end;
  inherited Create(ProgramName, FSettings.Left, FSettings.Top, FSettings.Width, FSettings.Height);
  IconName := 'app-media-player';
  FKeys := TKeyMap.Create;
  FKeys.ApplyChanges(FSettings.Keys);
  FPlaylist := TPlaylist.Create;
  FPlaylist.RepeatMode := FSettings.RepeatMode;
  FPlaylist.Shuffle := FSettings.Shuffle;
  BuildLayout;
  FEngine := TPlaybackEngine.Create(FView);
  FEngine.AudioDevice := FSettings.AudioOutput;
  FEngine.Downmix := FSettings.Downmix;
  FView.Engine := FEngine;
  FPlaylistPanel.Playlist := FPlaylist;
  ApplySettings;
  FTimer := TTimer.Create(Self);
  FTimer.Interval := TimerInterval;
  FTimer.OnTimer := @TimerTicked;
  FTimer.Enabled := True;
  Root.OnDragOver := @RootDragOver;
  Root.OnDragDrop := @RootDragDrop;
  SetThumbnailButton(Id, 0, ThumbPrevious, 'action-previous-file', 'Previous', True);
  SetThumbnailButton(Id, 1, ThumbPlay, 'action-play', 'Play', True);
  SetThumbnailButton(Id, 2, ThumbNext, 'action-next-file', 'Next', True);
  OnThumbnailButton := @ThumbnailButtonPressed;
  FReportedState := StateClosed;
  FPendingSeek := -1;
  PlaceStatusPanels;
  UpdateTitle;
  UpdateStatus;
  FocusControl(FView);
  Say('started');
end;

destructor TMediaPlayerWindow.Destroy;
begin
  FTimer.Free;
  FEngine.Free;
  FPlaylist.Free;
  FMenus.Free;
  FKeys.Free;
  inherited Destroy;
end;

procedure TMediaPlayerWindow.BuildLayout;
var
  Mode: TFrameMode;
  Aspect: TAspectOverride;
begin
  FMenus := TPlayerMenus.Create(Root, FKeys, @RunCommand);
  FMenus.File_.OnOpening := @UpdateMenuChecks;
  FMenus.View.OnOpening := @UpdateMenuChecks;
  FMenus.Play.OnOpening := @UpdateMenuChecks;
  FMenus.RecentFiles.OnOpening := @FillRecentFiles;
  FMenus.AudioTracks.OnOpening := @FillTracks;
  FMenus.SubtitleTracks.OnOpening := @FillTracks;
  FMenus.Favorites.OnOpening := @FillFavorites;
  for Mode := Low(TFrameMode) to High(TFrameMode) do
    FMenus.FrameItems[Mode].OnClick := @FrameModeChosen;
  for Aspect := Low(TAspectOverride) to High(TAspectOverride) do
    FMenus.AspectItems[Aspect].OnClick := @AspectChosen;
  { Placeholders, so the submenus open (filled as they do). }
  FMenus.RecentFiles.Add('(none)').Enabled := False;
  FMenus.AudioTracks.Add('(none)').Enabled := False;
  FMenus.SubtitleTracks.Add('(none)').Enabled := False;
  FMenus.Favorites.Add('(none)').Enabled := False;
  FStatusBar := TStatusBar.Create(Root);
  FBottom := TPanel.Create(Root);
  FBottom.Edge := PanelFlat;
  FBottom.Align := AlignBottom;
  FBottom.SetBounds(0, 0, 200, 46);
  FControls := TControlBar.Create(FBottom);
  FControls.Align := AlignBottom;
  FControls.OnCommand := @RunCommand;
  FControls.OnVolumeChanged := @VolumeMoved;
  FSeekBar := TSeekBar.Create(FBottom);
  FSeekBar.Align := AlignClient;
  FSeekBar.OnSeek := @SeekBarMoved;
  FInfoSplit := TSplitContainer.Create(Root);
  FInfoSplit.Align := AlignClient;
  FInfoSplit.Orientation := SplitHorizontal;
  FInfoSplit.FixedPanel := FixedPanel2;
  FInfoSplit.Panel1MinSize := 80;
  FInfoSplit.Panel2MinSize := 60;
  FInfoSplit.OnSplitterMoved := @SplitMoved;
  FPlaylistSplit := TSplitContainer.Create(FInfoSplit.Panel1);
  FPlaylistSplit.Align := AlignClient;
  FPlaylistSplit.FixedPanel := FixedPanel2;
  FPlaylistSplit.Panel1MinSize := 120;
  FPlaylistSplit.Panel2MinSize := 120;
  FPlaylistSplit.OnSplitterMoved := @SplitMoved;
  FView := TVideoView.Create(FPlaylistSplit.Panel1);
  FView.Align := AlignClient;
  FView.OnDoubleClicked := @ViewDoubleClicked;
  FView.OnWheelTurned := @ViewWheel;
  FView.OnPointerMoved := @ViewPointerMoved;
  FPlaylistPanel := TPlaylistPanel.Create(FPlaylistSplit.Panel2);
  FPlaylistPanel.Align := AlignClient;
  FPlaylistPanel.OnPlay := @PlaylistPlay;
  FPlaylistPanel.OnAction := @PlaylistAction;
  FInfoPanel := TInfoPanel.Create(FInfoSplit.Panel2);
  FInfoPanel.Align := AlignClient;
end;

procedure TMediaPlayerWindow.ApplySettings;
begin
  FControls.Volume := FSettings.Volume;
  FControls.ShowMuted(FSettings.Muted);
  FEngine.SetVolume(FSettings.Volume, FSettings.Muted);
  FView.FrameMode := FSettings.FrameMode;
  FView.Aspect := FSettings.Aspect;
  StayOnTop := FSettings.OnTop;
  FPlaylistSplit.SplitterDistance := Max(200, FSettings.Width - FSettings.PlaylistWidth);
  FInfoSplit.SplitterDistance := Max(100, FSettings.Height - 120 - FSettings.InformationHeight);
  SetPlaylistShown(FSettings.PlaylistShown);
  SetInformationShown(FSettings.InformationShown);
  FPlaylist.RepeatMode := FSettings.RepeatMode;
  FPlaylistPanel.Refresh;
  FMenus.ShowKeys;
end;

function TMediaPlayerWindow.StartFolder: string;
begin
  if FEngine.Path <> '' then
    Exit(ExtractFileDir(FEngine.Path));
  Result := GetEnvironmentVariable('HOME');
  if Result = '' then
    Result := '/';
end;

{ --- Status ------------------------------------------------------------------------------- }

procedure TMediaPlayerWindow.PlaceStatusPanels;
var
  Rest: LongInt;
begin
  Rest := ClientWidth - StatusPanelWidth - TimePanelWidth;
  if Rest < 40 then
    Rest := 40;
  FStatusBar.SetPanels([StatusPanelWidth, Rest, TimePanelWidth]);
end;

procedure TMediaPlayerWindow.Resized;
begin
  inherited Resized;
  if FStatusBar <> nil then
    PlaceStatusPanels;
end;

procedure TMediaPlayerWindow.UpdateTitle;
begin
  if FEngine.State = StateClosed then
    Title := ProgramName
  else
    Title := ExtractFileName(FEngine.Path) + ' - ' + ProgramName;
end;

procedure TMediaPlayerWindow.UpdateStatus;
var
  Position, Duration: Int64;
  Track: TMediaTrack;
  Description: string;
begin
  Position := FEngine.Position;
  Duration := FEngine.Duration;
  if not FSeekBar.Dragging then
  begin
    FSeekBar.Duration := Duration;
    FSeekBar.Position := Position;
  end;
  if FEngine.State = StateClosed then
  begin
    FControls.ShowTime('');
    FStatusBar.PanelText[0] := ' Ready';
    FStatusBar.PanelText[1] := ' Open a file (Ctrl+O) or drop one here';
    FStatusBar.PanelText[2] := '';
  end
  else
  begin
    FControls.ShowTime(FormatTimeDisplay(Position, Duration));
    FStatusBar.PanelText[0] := ' ' + StateCaptions[FEngine.State];
    Description := '';
    Track := FEngine.VideoTrack;
    if Track <> nil then
      Description := CodecIdName(Track.Codec) + ' ' + IntToStr(Track.Width) + 'x' + IntToStr(Track.Height);
    Track := FEngine.AudioTrack;
    if Track <> nil then
    begin
      if Description <> '' then
        Description := Description + ', ';
      Description := Description + CodecIdName(Track.Codec) + ' ' + IntToStr(Track.SampleRate div 1000) + ' kHz';
    end;
    if FEngine.Speed <> 1 then
      Description := Description + ' (' + FormatFloat('0.##', FEngine.Speed) + 'x)';
    FStatusBar.PanelText[1] := ' ' + Description;
    FStatusBar.PanelText[2] := ' ' + FormatTimeDisplay(Position, Duration);
  end;
  FControls.ShowPlaying(FEngine.State = StatePlaying);
end;

procedure TMediaPlayerWindow.SayPlaces;
var
  Box: TRectangle;
begin
  Box := FView.PixelBounds;
  Say(Format('place video %d %d %d %d', [ScreenLeft + Unscaled(Box.Left), ScreenTop + Unscaled(Box.Top),
    Unscaled(RectangleWidth(Box)), Unscaled(RectangleHeight(Box))]));
  Box := FSeekBar.PixelBounds;
  Say(Format('place seekbar %d %d %d %d', [ScreenLeft + Unscaled(Box.Left), ScreenTop + Unscaled(Box.Top),
    Unscaled(RectangleWidth(Box)), Unscaled(RectangleHeight(Box))]));
end;

procedure TMediaPlayerWindow.SayProgress;
var
  Statistics: TPlaybackStatistics;
begin
  Statistics := FEngine.Statistics;
  Say(Format('progress %s position %d ms pictures %d presented %d dropped %d skipped %d audio %d ahead %d ms ' +
    'queued %d decoder %.1f fps convert %.2f ms', [StateNames[FEngine.State], FEngine.Position div 1000,
    FView.Pictures, Statistics.FramesPresented, Statistics.FramesDropped, Statistics.FramesSkipped,
    Statistics.AudioBytesWritten, Statistics.AudioAhead div 1000, Statistics.DeviceQueued, Statistics.DecodeRate,
    Statistics.ConversionTime]));
end;

procedure TMediaPlayerWindow.ShowSubtitle;
var
  Text: string;
begin
  Text := FEngine.CurrentSubtitle;
  if Text <> FView.Subtitle then
  begin
    FView.Subtitle := Text;
    if Text <> '' then
      Say('subtitle "' + Text + '"');
  end;
end;

procedure TMediaPlayerWindow.TimerTicked(Sender: TTimer);
var
  Now: QWord;
begin
  Inc(FTicks);
  Now := TimerClock;
  if (FPendingSeek >= 0) and (Now - FLastSeek >= DragSeekInterval) then
  begin
    FEngine.Seek(FPendingSeek);
    FPendingSeek := -1;
    FLastSeek := Now;
  end;
  UpdateStatus;
  ShowSubtitle;
  if FEngine.State <> FReportedState then
  begin
    FReportedState := FEngine.State;
    Say('state ' + StateNames[FReportedState]);
  end;
  if (FEngine.State = StatePlaying) and FEngine.Ended then
  begin
    Say('ended ' + FEngine.Path);
    SayProgress;
    PlayNext(1, True);
  end;
  if (FEngine.State = StatePlaying) and (Now - FLastReport >= 1000) then
  begin
    FLastReport := Now;
    SayProgress;
  end;
  if FInfoPanel.Visible and not FInfoSplit.Panel2Collapsed and (FTicks mod 5 = 0) then
    FInfoPanel.ShowStatistics(FEngine);
  if FFullScreen and not FControlsHidden and (Now - FStillSince >= QWord(FSettings.HideControlsAfter)) and
     not FSeekBar.Dragging then
    ShowControls(False);
end;

{ --- Menus ---------------------------------------------------------------------------------- }

procedure TMediaPlayerWindow.UpdateMenuChecks(Item: TMenuItem);
var
  Mode: TFrameMode;
  Aspect: TAspectOverride;
begin
  FMenus.PlaylistItem.Checked := not FPlaylistSplit.Panel2Collapsed;
  FMenus.InformationItem.Checked := not FInfoSplit.Panel2Collapsed;
  FMenus.FullScreenItem.Checked := FFullScreen;
  FMenus.OnTopItem.Checked := FSettings.OnTop;
  FMenus.MuteItem.Checked := FSettings.Muted;
  for Mode := Low(TFrameMode) to High(TFrameMode) do
    FMenus.FrameItems[Mode].Checked := Mode = FView.FrameMode;
  for Aspect := Low(TAspectOverride) to High(TAspectOverride) do
    FMenus.AspectItems[Aspect].Checked := Aspect = FView.Aspect;
end;

procedure TMediaPlayerWindow.FillRecentFiles(Item: TMenuItem);
var
  Index: LongInt;
  Entry: TMenuItem;
begin
  Item.Clear;
  if Length(FSettings.RecentFiles) = 0 then
    Item.Add('(none)').Enabled := False;
  for Index := 0 to High(FSettings.RecentFiles) do
  begin
    Entry := Item.Add('&' + IntToStr((Index + 1) mod 10) + ' ' + ExtractFileName(FSettings.RecentFiles[Index]),
      @RecentChosen);
    Entry.Tag := Index;
  end;
end;

procedure TMediaPlayerWindow.FillTracks(Item: TMenuItem);
var
  Index: LongInt;
  Track: TMediaTrack;
  Entry: TMenuItem;
  Kind: TMediaKind;
  Caption: string;
begin
  Item.Clear;
  if Item = FMenus.AudioTracks then
    Kind := mkAudio
  else
  begin
    Kind := mkSubtitle;
    Entry := Item.Add('&None', @SubtitleTrackChosen);
    Entry.Tag := -1;
    Entry.CheckMark := MenuCheckDot;
    Entry.Checked := FEngine.SubtitleTrack < 0;
  end;
  if FEngine.Demuxer <> nil then
    for Index := 0 to FEngine.Demuxer.TrackCount - 1 do
    begin
      Track := FEngine.Demuxer.Tracks[Index];
      if Track.Kind <> Kind then
        Continue;
      Caption := IntToStr(Index) + ': ' + CodecIdName(Track.Codec);
      if Track.Language <> '' then
        Caption := Caption + ' [' + Track.Language + ']';
      if Track.Name <> '' then
        Caption := Caption + ' ' + Track.Name;
      if Kind = mkAudio then
      begin
        Caption := Caption + ', ' + IntToStr(Track.Channels) + ' ch, ' + IntToStr(Track.SampleRate) + ' Hz';
        Entry := Item.Add(Caption, @AudioTrackChosen);
        Entry.Checked := Track = FEngine.AudioTrack;
      end
      else
      begin
        Entry := Item.Add(Caption, @SubtitleTrackChosen);
        Entry.Checked := Index = FEngine.SubtitleTrack;
      end;
      Entry.CheckMark := MenuCheckDot;
      Entry.Tag := Index;
    end;
  if Item.Count = 0 then
    Item.Add('(none)').Enabled := False;
end;

procedure TMediaPlayerWindow.FillFavorites(Item: TMenuItem);
var
  Index: LongInt;
begin
  Item.Clear;
  Item.Add('&Add to Favorites', @FavoriteChosen, FKeys.KeyText(CommandAddFavorite)).Tag := -1;
  if Length(FSettings.Favorites) > 0 then
  begin
    Item.AddSeparator;
    for Index := 0 to High(FSettings.Favorites) do
      Item.Add(ExtractFileName(FSettings.Favorites[Index]), @FavoriteChosen).Tag := Index;
    Item.AddSeparator;
    Item.Add('&Clear Favorites', @ClearFavoritesChosen);
  end;
end;

procedure TMediaPlayerWindow.RecentChosen(Item: TMenuItem);
var
  Paths: TStringList;
begin
  if (Item.Tag < 0) or (Item.Tag > High(FSettings.RecentFiles)) then
    Exit;
  Paths := TStringList.Create;
  try
    Paths.Add(FSettings.RecentFiles[Item.Tag]);
    ReplacePlaylist(Paths);
  finally
    Paths.Free;
  end;
end;

procedure TMediaPlayerWindow.AudioTrackChosen(Item: TMenuItem);
begin
  FEngine.SelectAudioTrack(Item.Tag);
  Say('audio-track ' + IntToStr(Item.Tag));
end;

procedure TMediaPlayerWindow.SubtitleTrackChosen(Item: TMenuItem);
begin
  FEngine.SelectSubtitleTrack(Item.Tag);
  FView.Subtitle := '';
  Say('subtitle-track ' + IntToStr(Item.Tag));
end;

procedure TMediaPlayerWindow.FavoriteChosen(Item: TMenuItem);
var
  Paths: TStringList;
begin
  if Item.Tag < 0 then
  begin
    RunCommand(CommandAddFavorite);
    Exit;
  end;
  if Item.Tag > High(FSettings.Favorites) then
    Exit;
  Paths := TStringList.Create;
  try
    Paths.Add(FSettings.Favorites[Item.Tag]);
    ReplacePlaylist(Paths);
  finally
    Paths.Free;
  end;
end;

procedure TMediaPlayerWindow.ClearFavoritesChosen(Item: TMenuItem);
begin
  FSettings.Favorites := nil;
end;

procedure TMediaPlayerWindow.FrameModeChosen(Item: TMenuItem);
begin
  FSettings.FrameMode := TFrameMode(Item.Tag);
  FView.FrameMode := FSettings.FrameMode;
  Say('video-frame ' + FrameModeName(FSettings.FrameMode));
end;

procedure TMediaPlayerWindow.AspectChosen(Item: TMenuItem);
begin
  FSettings.Aspect := TAspectOverride(Item.Tag);
  FView.Aspect := FSettings.Aspect;
  Say('aspect ' + AspectName(FSettings.Aspect));
end;

{ --- What the controls say --------------------------------------------------------------- }

procedure TMediaPlayerWindow.SeekBarMoved(Sender: TControl; Time: Int64; Final: Boolean);
begin
  if Final then
  begin
    FPendingSeek := -1;
    SeekTo(Time);
    Exit;
  end;
  FPendingSeek := Time;
end;

procedure TMediaPlayerWindow.VolumeMoved(Sender: TControl);
begin
  FSettings.Volume := FControls.Volume;
  FEngine.SetVolume(FSettings.Volume, FSettings.Muted);
end;

procedure TMediaPlayerWindow.ViewDoubleClicked(Sender: TControl);
begin
  RunCommand(CommandFullScreen);
end;

procedure TMediaPlayerWindow.ViewWheel(Sender: TControl; Steps: LongInt);
begin
  { Up (negative steps) is louder. }
  ChangeVolume(-Steps * 5);
end;

procedure TMediaPlayerWindow.ViewPointerMoved(Sender: TControl);
begin
  FStillSince := TimerClock;
  if FFullScreen and FControlsHidden then
    ShowControls(True);
end;

procedure TMediaPlayerWindow.SplitMoved(Sender: TControl);
begin
  if not FPlaylistSplit.Panel2Collapsed then
    FSettings.PlaylistWidth := Unscaled(RectangleWidth(FPlaylistSplit.Panel2.PixelBounds));
  if not FInfoSplit.Panel2Collapsed then
    FSettings.InformationHeight := Unscaled(RectangleHeight(FInfoSplit.Panel2.PixelBounds));
end;

procedure TMediaPlayerWindow.RootDragOver(Sender: TControl; Data: TDragData; X, Y: LongInt; Modifiers: LongWord;
  var Effect: TDropEffect);
begin
  if Data.Format = DragFormatFileList then
    Effect := DropCopy;
end;

procedure TMediaPlayerWindow.RootDragDrop(Sender: TControl; Data: TDragData; X, Y: LongInt; Effect: TDropEffect);
var
  Paths: TStringList;
  Action: TFileListAction;
begin
  Paths := TStringList.Create;
  try
    if DecodeFileList(Data.Text, Action, Paths) and (Paths.Count > 0) then
    begin
      Say('dropped ' + IntToStr(Paths.Count));
      ReplacePlaylist(Paths);
    end;
  finally
    Paths.Free;
  end;
end;

procedure TMediaPlayerWindow.ThumbnailButtonPressed(Sender: TWindow; Number: LongWord);
begin
  case Number of
    ThumbPrevious: RunCommand(CommandPrevious);
    ThumbPlay: RunCommand(CommandPlayPause);
    ThumbNext: RunCommand(CommandNext);
  end;
end;

{ --- Keys ------------------------------------------------------------------------------------ }

procedure TMediaPlayerWindow.KeyDown(Code, Character, Modifiers: LongWord);
var
  Command: TPlayerCommand;
  InList: Boolean;
begin
  if (Popup = nil) and not ((MenuBar <> nil) and MenuBar.InMenuMode) then
  begin
    { The playlist keeps its own keys (moving through it, Enter, Delete). }
    InList := FocusedControl = FPlaylistPanel.List;
    if not (InList and (Modifiers = 0) and ((Code = KeyArrowUp) or (Code = KeyArrowDown) or (Code = KeyEnter) or
       (Code = KeyDelete) or (Code = KeyHome) or (Code = KeyEnd) or (Code = KeyPageUp) or (Code = KeyPageDown))) then
    begin
      Command := FKeys.CommandFor(Code, Modifiers);
      if (Command = CommandLeaveFullScreen) and not FFullScreen then
        Command := CommandNone;
      if Command <> CommandNone then
      begin
        RunCommand(Command);
        Exit;
      end;
    end;
  end;
  inherited KeyDown(Code, Character, Modifiers);
end;

{$I MediaPlayer.MainWindow.Commands.inc}

end.
