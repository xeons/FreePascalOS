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

{ Browser.MainWindow: the pages' media sessions (navigator.mediaSession)
  on the window's taskbar button: previous, play or pause and next
  thumbnail buttons, as the Media Player has, for the active tab's
  session (or, without one, the first tab that plays). A press runs the
  page's action handler. }

const
  MediaButtonPrevious = 1;
  MediaButtonPlayPause = 2;
  MediaButtonNext = 3;
  { TWebView.MediaSession's lines. }
  MediaLinePlaybackState = 0;
  MediaLineTitle = 1;
  MediaLineArtist = 2;
  MediaLineActions = 4;

function MediaSessionLine(const State: string; Line: Integer): string;
var
  Lines: TStringArray;
begin
  Lines := State.Split([#10]);
  if Line < Length(Lines) then
    Result := Lines[Line]
  else
    Result := '';
end;

function MediaSessionHandles(const State, Action: string): Boolean;
var
  Item: string;
begin
  for Item in MediaSessionLine(State, MediaLineActions).Split([',']) do
    if Item = Action then
      Exit(True);
  Result := False;
end;

{ A session that shows: one with metadata, a playback state or a handler. }
function MediaSessionShown(const State: string): Boolean;
begin
  Result := (State <> '') and ((MediaSessionLine(State, MediaLinePlaybackState) <> 'none') or
    (MediaSessionLine(State, MediaLineTitle) <> '') or (MediaSessionLine(State, MediaLineActions) <> ''));
end;

function TBrowserWindow.MediaControlView: TWebView;
var
  Index: Integer;
  View: TWebView;
begin
  View := ActiveView;
  if (View <> nil) and MediaSessionShown(View.MediaSession) then
    Exit(View);
  for Index := 0 to FTabs.Count - 1 do
  begin
    View := TabAt(Index).View;
    if MediaSessionLine(View.MediaSession, MediaLinePlaybackState) = 'playing' then
      Exit(View);
  end;
  Result := nil;
end;

procedure TBrowserWindow.RefreshMediaControls;
var
  View: TWebView;
  State, Caption: string;
  Playing: Boolean;
  Place: Integer;
begin
  View := MediaControlView;
  if View = nil then
  begin
    if FMediaButtonsShown then
      for Place := 0 to 2 do
        RemoveThumbnailButton(Id, Place);
    FMediaButtonsShown := False;
    Exit;
  end;
  State := View.MediaSession;
  Playing := MediaSessionLine(State, MediaLinePlaybackState) = 'playing';
  Caption := MediaSessionLine(State, MediaLineTitle);
  if MediaSessionLine(State, MediaLineArtist) <> '' then
    Caption := Caption + ' - ' + MediaSessionLine(State, MediaLineArtist);
  if Caption <> '' then
    Caption := ': ' + Caption;
  SetThumbnailButton(Id, 0, MediaButtonPrevious, 'action-previous-file', 'Previous',
    MediaSessionHandles(State, 'previoustrack'));
  if Playing then
    SetThumbnailButton(Id, 1, MediaButtonPlayPause, 'action-pause', 'Pause' + Caption,
      MediaSessionHandles(State, 'pause'))
  else
    SetThumbnailButton(Id, 1, MediaButtonPlayPause, 'action-play', 'Play' + Caption,
      MediaSessionHandles(State, 'play'));
  SetThumbnailButton(Id, 2, MediaButtonNext, 'action-next-file', 'Next', MediaSessionHandles(State, 'nexttrack'));
  FMediaButtonsShown := True;
end;

procedure TBrowserWindow.ViewMediaSession(Sender: TWebView; const Text: string);
begin
  RefreshMediaControls;
end;

procedure TBrowserWindow.MediaButtonPressed(Sender: TWindow; Number: LongWord);
var
  View: TWebView;
begin
  View := MediaControlView;
  if View = nil then
    Exit;
  case Number of
    MediaButtonPrevious: View.MediaSessionAction('previoustrack');
    MediaButtonPlayPause:
      if MediaSessionLine(View.MediaSession, MediaLinePlaybackState) = 'playing' then
        View.MediaSessionAction('pause')
      else
        View.MediaSessionAction('play');
    MediaButtonNext: View.MediaSessionAction('nexttrack');
  end;
end;
