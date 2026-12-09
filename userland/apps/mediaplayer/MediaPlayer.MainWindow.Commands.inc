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
  The Media Player window's commands (MediaPlayer.MainWindow): opening
  and playing files and the playlist, seeking, the volume, full screen,
  the panels, the zoom and the dialogs.
}

{ --- Files and the playlist -------------------------------------------------------------- }

procedure TMediaPlayerWindow.RememberCurrentPosition;
var
  Position: Int64;
begin
  if (FEngine.State = StateClosed) or not FSettings.RememberPositions then
    Exit;
  Position := FEngine.Position;
  if FEngine.Ended or (ResumePosition(Position, FEngine.Duration, ResumeMargin) = 0) then
    Position := 0;
  RememberPosition(FSettings.Positions, FEngine.Path, Position, RememberedPositionLimit);
end;

procedure TMediaPlayerWindow.CloseMedia;
begin
  RememberCurrentPosition;
  FEngine.Close;
  FView.Subtitle := '';
  FView.Invalidate;
  UpdateTitle;
  UpdateStatus;
end;

function TMediaPlayerWindow.PlayEntry(Index: LongInt): Boolean;
var
  Path, Problem, Line: string;
  Start: Int64;
begin
  Result := False;
  if (Index < 0) or (Index >= FPlaylist.Count) then
    Exit;
  CloseMedia;
  Path := FPlaylist[Index].Path;
  FPlaylist.Current := Index;
  if not FEngine.Open(Path, 0, Problem) then
  begin
    Say('error ' + Path + ': ' + Problem);
    FPlaylistPanel.Refresh;
    ShowMessageBox(ProgramName, 'Cannot play ' + Path + ':'#10 + Problem, MessageOk, SignError, Self);
    Exit;
  end;
  FPlaylist.SetDuration(Index, FEngine.Duration);
  FPlaylistPanel.Refresh;
  AddRecentFile(FSettings.RecentFiles, Path, RecentFileLimit);
  NoteOpenedHere(Path, '');
  FView.UpdateGeometry;
  Line := 'opened ' + Path + ' duration ' + IntToStr(FEngine.Duration div 1000) + ' ms';
  if FEngine.VideoTrack <> nil then
    Line := Line + Format(' video %s %dx%d', [CodecIdName(FEngine.VideoTrack.Codec), FEngine.VideoTrack.Width,
      FEngine.VideoTrack.Height]);
  if FEngine.AudioTrack <> nil then
    Line := Line + Format(' audio %s %d Hz %d ch', [CodecIdName(FEngine.AudioTrack.Codec),
      FEngine.AudioTrack.SampleRate, FEngine.AudioTrack.Channels])
  else if FEngine.AudioProblem <> '' then
    Line := Line + ' no-audio (' + FEngine.AudioProblem + ')';
  Say(Line);
  if FSettings.RememberPositions then
  begin
    Start := ResumePosition(RememberedPosition(FSettings.Positions, Path), FEngine.Duration, ResumeMargin);
    if Start > 0 then
    begin
      FEngine.Seek(Start);
      Say('resumed at ' + IntToStr(Start div 1000) + ' ms');
    end;
  end;
  if FSettings.AutoPlay then
    FEngine.Play;
  UpdateTitle;
  UpdateStatus;
  SayPlaces;
  Result := True;
end;

procedure TMediaPlayerWindow.PlayNext(Step: LongInt; Automatic: Boolean);
var
  Index: LongInt;
begin
  if Step > 0 then
    Index := FPlaylist.NextIndex
  else
    Index := FPlaylist.PreviousIndex;
  if Index < 0 then
  begin
    if Automatic then
    begin
      { The end of the list: stopped at the end, as the classic players
        leave it. }
      FEngine.Pause;
      RememberCurrentPosition;
    end;
    Exit;
  end;
  PlayEntry(Index);
end;

procedure TMediaPlayerWindow.AddFilesToPlaylist(Paths: TStrings);
var
  Index: LongInt;
  Path: string;
begin
  for Index := 0 to Paths.Count - 1 do
  begin
    Path := Paths[Index];
    if IsPlaylistFile(Path) then
      try
        LoadM3uFile(Path, FPlaylist);
      except
        on Error: Exception do
          Say('error ' + Path + ': ' + Error.Message);
      end
    else
      FPlaylist.Add(Path);
  end;
  FPlaylistPanel.Refresh;
end;

procedure TMediaPlayerWindow.ReplacePlaylist(Paths: TStrings);
begin
  CloseMedia;
  FPlaylist.Clear;
  AddFilesToPlaylist(Paths);
  if FPlaylist.Count > 1 then
    SetPlaylistShown(True);
  if FPlaylist.Count > 0 then
    PlayEntry(FPlaylist.NextIndex);
end;

procedure TMediaPlayerWindow.OpenPaths(Paths: TStrings);
var
  Full: TStringList;
  Index: LongInt;
begin
  Full := TStringList.Create;
  try
    for Index := 0 to Paths.Count - 1 do
      Full.Add(ExpandFileName(Paths[Index]));
    if Full.Count > 0 then
      ReplacePlaylist(Full);
  finally
    Full.Free;
  end;
end;

{ The media files of Folder, in natural order. }
procedure ListMediaFiles(const Folder: string; Paths: TStringList);
var
  Search: TSearchRec;
  Names: TStringList;
  Index, Other: LongInt;
  Swap: string;
begin
  Names := TStringList.Create;
  try
    if FindFirst(IncludeTrailingPathDelimiter(Folder) + '*', faAnyFile, Search) = 0 then
    begin
      repeat
        if ((Search.Attr and faDirectory) = 0) and IsMediaFile(Search.Name) then
          Names.Add(Search.Name);
      until FindNext(Search) <> 0;
      FindClose(Search);
    end;
    for Index := 1 to Names.Count - 1 do
      for Other := Index downto 1 do
        if NaturalCompare(Names[Other - 1], Names[Other]) > 0 then
        begin
          Swap := Names[Other - 1];
          Names[Other - 1] := Names[Other];
          Names[Other] := Swap;
        end
        else
          Break;
    for Index := 0 to Names.Count - 1 do
      Paths.Add(IncludeTrailingPathDelimiter(Folder) + Names[Index]);
  finally
    Names.Free;
  end;
end;

procedure TMediaPlayerWindow.PlaylistPlay(Index: LongInt);
begin
  PlayEntry(Index);
end;

procedure TMediaPlayerWindow.PlaylistAction(Action: TPlaylistAction);
var
  Chosen: TNameList;
  Paths: TStringList;
  Index, FilterIndex: LongInt;
begin
  FilterIndex := 0;
  case Action of
    PlaylistAdd:
      if ChooseFilesToOpen('Add to Playlist', StartFolder, 'Media files|' + MediaFilter, Chosen, FilterIndex) then
      begin
        Paths := TStringList.Create;
        try
          for Index := 0 to High(Chosen) do
            Paths.Add(Chosen[Index]);
          AddFilesToPlaylist(Paths);
        finally
          Paths.Free;
        end;
      end;
    PlaylistSave:
      RunCommand(CommandSavePlaylist);
    PlaylistChanged:
      begin
        FSettings.Shuffle := FPlaylist.Shuffle;
        FSettings.RepeatMode := FPlaylist.RepeatMode;
        Say(Format('playlist %d entries, current %d, shuffle %s, repeat %d', [FPlaylist.Count, FPlaylist.Current,
          OnOff[FPlaylist.Shuffle], Ord(FPlaylist.RepeatMode)]));
      end;
  end;
end;

{ --- Playback ---------------------------------------------------------------------------- }

procedure TMediaPlayerWindow.SeekTo(Time: Int64);
begin
  if FEngine.State = StateClosed then
    Exit;
  FEngine.Seek(Time);
  FLastSeek := TimerClock;
  Say('seek ' + IntToStr(Time div 1000) + ' ms');
  UpdateStatus;
end;

procedure TMediaPlayerWindow.SeekBy(Step: Int64);
begin
  SeekTo(SteppedTime(FEngine.Position, Step, FEngine.Duration));
end;

procedure TMediaPlayerWindow.ChangeVolume(Step: LongInt);
begin
  FSettings.Volume := EnsureRange(FSettings.Volume + Step, 0, 100);
  FControls.Volume := FSettings.Volume;
  FEngine.SetVolume(FSettings.Volume, FSettings.Muted);
  FView.Subtitle := '';
  Say('volume ' + IntToStr(FSettings.Volume));
end;

procedure TMediaPlayerWindow.SetMuted(Value: Boolean);
begin
  FSettings.Muted := Value;
  FControls.ShowMuted(Value);
  FEngine.SetVolume(FSettings.Volume, Value);
  Say('mute ' + OnOff[Value]);
end;

procedure TMediaPlayerWindow.ChangeRate(Factor: Double);
var
  Rate: Double;
begin
  if Factor = 0 then
    Rate := 1
  else
    Rate := FEngine.Speed * Factor;
  FEngine.SetSpeed(Rate);
  Say('rate ' + FormatFloat('0.00', FEngine.Speed));
  UpdateStatus;
end;

{ --- The window ---------------------------------------------------------------------------- }

procedure TMediaPlayerWindow.ShowControls(Shown: Boolean);
begin
  FControlsHidden := not Shown;
  FBottom.Visible := Shown;
  if FFullScreen then
  begin
    if Shown then
      PointerShapeOverride := -1
    else
      PointerShapeOverride := PointerHidden;
  end;
  Say('controls ' + OnOff[Shown]);
end;

procedure TMediaPlayerWindow.SetFullScreen(Value: Boolean);
begin
  if FFullScreen = Value then
    Exit;
  FFullScreen := Value;
  FMenus.Bar.Visible := not Value;
  FStatusBar.Visible := not Value;
  FPlaylistSplit.Panel2Collapsed := Value or not FSettings.PlaylistShown;
  FInfoSplit.Panel2Collapsed := Value or not FSettings.InformationShown;
  FStillSince := TimerClock;
  if Value then
    EnterFullScreen
  else
  begin
    LeaveFullScreen;
    PointerShapeOverride := -1;
  end;
  FControlsHidden := False;
  FBottom.Visible := True;
  FocusControl(FView);
  Say('full-screen ' + OnOff[Value]);
end;

procedure TMediaPlayerWindow.SetPlaylistShown(Shown: Boolean);
begin
  FSettings.PlaylistShown := Shown;
  if not FFullScreen then
    FPlaylistSplit.Panel2Collapsed := not Shown;
end;

procedure TMediaPlayerWindow.SetInformationShown(Shown: Boolean);
begin
  FSettings.InformationShown := Shown;
  if not FFullScreen then
    FInfoSplit.Panel2Collapsed := not Shown;
  if Shown then
    FInfoPanel.ShowStatistics(FEngine);
end;

{ The window sized so the video shows at Zoom (in full screen, the
  picture alone is zoomed). }
procedure TMediaPlayerWindow.ZoomWindow(Zoom: Double);
var
  Track: TMediaTrack;
  Width, Height, ExtraWidth, ExtraHeight: LongInt;
  Aspect: Double;
begin
  Track := FEngine.VideoTrack;
  if Track = nil then
    Exit;
  if FFullScreen then
  begin
    if Zoom < 1 then
      FView.FrameMode := FrameHalf
    else if Zoom > 1 then
      FView.FrameMode := FrameDouble
    else
      FView.FrameMode := FrameNormal;
    Say('zoom ' + IntToStr(Round(Zoom * 100)) + '%');
    Exit;
  end;
  Aspect := PictureAspect(Track.Width, Track.Height, Track.DisplayWidth, Track.DisplayHeight, FView.Aspect);
  { Video pixels are screen pixels: the window's logical size is that
    over the scale. }
  ZoomedSize(Track.Width, Track.Height, Aspect, Zoom, Width, Height);
  ExtraWidth := ClientWidth - Unscaled(RectangleWidth(FView.PixelBounds));
  ExtraHeight := ClientHeight - Unscaled(RectangleHeight(FView.PixelBounds));
  if (WindowState = WindowStateMaximized) then
    Restore;
  SetClientSize(Unscaled(Width) + ExtraWidth, Unscaled(Height) + ExtraHeight);
  if FView.FrameMode <> FrameFit then
  begin
    FSettings.FrameMode := FrameFit;
    FView.FrameMode := FrameFit;
  end;
  Say('zoom ' + IntToStr(Round(Zoom * 100)) + '%');
end;

procedure TMediaPlayerWindow.RunCommand(Command: TPlayerCommand);
var
  Chosen, Folder: string;
  Paths: TStringList;
  Target: Int64;
  Settings: TPlayerSettings;
begin
  case Command of
    CommandOpenFile:
      if ChooseFileToOpen('Open', StartFolder, MediaFilter, Chosen) then
      begin
        Paths := TStringList.Create;
        try
          Paths.Add(Chosen);
          ReplacePlaylist(Paths);
        finally
          Paths.Free;
        end;
      end;
    CommandOpenFolder:
      if ChooseFolder('Open Folder', StartFolder, Folder) then
      begin
        Paths := TStringList.Create;
        try
          ListMediaFiles(Folder, Paths);
          Say('folder ' + Folder + ' ' + IntToStr(Paths.Count) + ' files');
          if Paths.Count > 0 then
            ReplacePlaylist(Paths);
        finally
          Paths.Free;
        end;
      end;
    CommandSavePlaylist:
      if (FPlaylist.Count > 0) and ChooseFileToSave('Save Playlist', StartFolder, '*.m3u', Chosen, 'playlist.m3u') then
      begin
        if ExtractFileExt(Chosen) = '' then
          Chosen := Chosen + '.m3u';
        if SaveM3uFile(Chosen, FPlaylist) then
          Say('saved playlist ' + Chosen)
        else
          ShowMessageBox(ProgramName, 'Cannot write ' + Chosen, MessageOk, SignError, Self);
      end;
    CommandClose:
      CloseMedia;
    CommandProperties:
      ShowMediaProperties(Self, FEngine);
    CommandExit:
      CloseRequested;
    CommandPlayPause:
      if FEngine.State = StatePlaying then
        FEngine.Pause
      else if FEngine.State <> StateClosed then
        FEngine.Play
      else if FPlaylist.Count > 0 then
        PlayEntry(Max(0, FPlaylist.Current))
      else
        RunCommand(CommandOpenFile);
    CommandStop:
      begin
        FEngine.Stop;
        Say('stop');
      end;
    CommandFrameStep:
      begin
        FEngine.StepFrame;
        Say('frame-step');
      end;
    CommandPrevious:
      PlayNext(-1, False);
    CommandNext:
      PlayNext(1, False);
    CommandSeekBackSmall:
      SeekBy(-Int64(FSettings.SmallStep) * 1000000);
    CommandSeekForwardSmall:
      SeekBy(Int64(FSettings.SmallStep) * 1000000);
    CommandSeekBack:
      SeekBy(-Int64(FSettings.Step) * 1000000);
    CommandSeekForward:
      SeekBy(Int64(FSettings.Step) * 1000000);
    CommandSeekBackLarge:
      SeekBy(-Int64(FSettings.LargeStep) * 1000000);
    CommandSeekForwardLarge:
      SeekBy(Int64(FSettings.LargeStep) * 1000000);
    CommandGoTo:
      if (FEngine.State <> StateClosed) and AskGoToTime(Self, FEngine.Position, FEngine.Duration,
        FrameDurationOf(FEngine.VideoTrack, 0), Target) then
        SeekTo(Target);
    CommandRateFaster:
      ChangeRate(1.25);
    CommandRateSlower:
      ChangeRate(0.8);
    CommandRateNormal:
      ChangeRate(0);
    CommandVolumeUp:
      ChangeVolume(5);
    CommandVolumeDown:
      ChangeVolume(-5);
    CommandMute:
      SetMuted(not FSettings.Muted);
    CommandFullScreen:
      SetFullScreen(not FFullScreen);
    CommandLeaveFullScreen:
      SetFullScreen(False);
    CommandZoom50:
      ZoomWindow(0.5);
    CommandZoom100:
      ZoomWindow(1);
    CommandZoom200:
      ZoomWindow(2);
    CommandAlwaysOnTop:
      begin
        FSettings.OnTop := not FSettings.OnTop;
        StayOnTop := FSettings.OnTop;
        Say('on-top ' + OnOff[FSettings.OnTop]);
      end;
    CommandPlaylist:
      begin
        SetPlaylistShown(FPlaylistSplit.Panel2Collapsed);
        Say('playlist ' + OnOff[FSettings.PlaylistShown]);
      end;
    CommandInformation:
      begin
        SetInformationShown(FInfoSplit.Panel2Collapsed);
        Say('information ' + OnOff[FSettings.InformationShown]);
      end;
    CommandOptions:
      begin
        Settings := FSettings;
        if ShowOptions(Self, Settings, FKeys) then
        begin
          FSettings := Settings;
          FEngine.AudioDevice := FSettings.AudioOutput;
          FEngine.Downmix := FSettings.Downmix;
          ApplySettings;
          SavePlayerSettings(FSettings);
        end;
      end;
    CommandAddFavorite:
      if FEngine.State <> StateClosed then
      begin
        AddRecentFile(FSettings.Favorites, FEngine.Path, 50);
        Say('favorite ' + FEngine.Path);
      end;
    CommandAbout:
      ShowMessageBox('About Media Player', 'Media Player'#10'Plays WebM, Matroska, MP4, Ogg, FLAC, MP3, WAV, IVF ' +
        'and OBU files: VP8, VP9 and AV1 video; Opus, Vorbis, FLAC, MP3 and PCM sound.', MessageOk, SignInformation,
        Self);
  end;
  UpdateStatus;
end;

procedure TMediaPlayerWindow.CloseRequested;
begin
  RememberCurrentPosition;
  if FSettings.RememberPlace and not FFullScreen and (WindowState = WindowStateNormal) then
  begin
    FSettings.Left := ScreenLeft;
    FSettings.Top := ScreenTop;
    FSettings.Width := ClientWidth;
    FSettings.Height := ClientHeight;
  end;
  FEngine.Close;
  SavePlayerSettings(FSettings);
  Say('exit');
  QuitMessageLoop(0);
end;
