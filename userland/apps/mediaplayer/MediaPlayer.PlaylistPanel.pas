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
  The playlist panel, docked beside the video: the files in order with
  their lengths (the one playing marked), and under them buttons to add
  files, remove the chosen one, move it up or down, shuffle, repeat
  (off, the list, one file) and save the list as M3U. A double click or
  Enter plays a file, Delete removes it. The list itself is a
  Media.Playlists playlist the window owns.
}
unit MediaPlayer.PlaylistPanel;

{$mode objfpc}
{$H+}

interface

uses
  Controls.Base,
  Controls.Panels,
  Controls.ListView,
  Controls.ToolBar,
  Controls.ImageList,
  Media.Playlists,
  MediaPlayer.Commands;

type
  TPlaylistAction = (PlaylistAdd, PlaylistSave, PlaylistChanged);
  TPlaylistActionEvent = procedure(Action: TPlaylistAction) of object;
  TPlaylistPlayEvent = procedure(Index: LongInt) of object;

  TPlaylistPanel = class(TPanel)
  private
    FPlaylist: TPlaylist;
    FList: TListView;
    FButtons: TToolBar;
    FImages: TImageList;
    FShuffleButton, FRepeatButton: TToolButton;
    FOnPlay: TPlaylistPlayEvent;
    FOnAction: TPlaylistActionEvent;
    procedure ListActivated(Sender: TControl);
    procedure ListKey(Sender: TControl; Code, Character, Modifiers: LongWord; var Handled: Boolean);
    procedure AddClicked(Sender: TControl);
    procedure RemoveClicked(Sender: TControl);
    procedure UpClicked(Sender: TControl);
    procedure DownClicked(Sender: TControl);
    procedure ShuffleClicked(Sender: TControl);
    procedure RepeatClicked(Sender: TControl);
    procedure SaveClicked(Sender: TControl);
    procedure MoveChosen(Step: LongInt);
    procedure PlaylistEdited;
  public
    constructor Create(AParent: TControl); override;
    destructor Destroy; override;
    { The rows again from the playlist. }
    procedure Refresh;
    procedure ShowModes;
    property Playlist: TPlaylist read FPlaylist write FPlaylist;
    property List: TListView read FList;
    property OnPlay: TPlaylistPlayEvent read FOnPlay write FOnPlay;
    property OnAction: TPlaylistActionEvent read FOnAction write FOnAction;
  end;

implementation

uses
  SysUtils,
  Controls.Keys,
  Controls.IconTheme,
  Controls.Text,
  Media.TimeText;

const
  ButtonWidth = 26;
  RepeatHints: array[TRepeatMode] of string = ('Repeat: off', 'Repeat: the whole list', 'Repeat: this file');

constructor TPlaylistPanel.Create(AParent: TControl);
begin
  inherited Create(AParent);
  Edge := PanelFlat;
  FImages := TImageList.Create(16, 16);
  FButtons := TToolBar.Create(Self);
  FButtons.Align := AlignBottom;
  FButtons.Images := FImages;
  FButtons.AddImageButton(AddThemeIcon(FImages, 'action-add'), '', 'Add files', ButtonWidth, @AddClicked).ShowHint :=
    True;
  FButtons.AddImageButton(AddThemeIcon(FImages, 'action-remove'), '', 'Remove (Delete)', ButtonWidth,
    @RemoveClicked).ShowHint := True;
  FButtons.AddImageButton(AddThemeIcon(FImages, 'action-up'), '', 'Move up', ButtonWidth, @UpClicked).ShowHint := True;
  FButtons.AddImageButton(AddThemeIcon(FImages, 'action-down'), '', 'Move down', ButtonWidth, @DownClicked).ShowHint :=
    True;
  FButtons.AddSeparator;
  FShuffleButton := FButtons.AddImageButton(AddThemeIcon(FImages, 'action-shuffle'), '', 'Shuffle', ButtonWidth,
    @ShuffleClicked);
  FShuffleButton.IsToggle := True;
  FShuffleButton.ShowHint := True;
  FRepeatButton := FButtons.AddImageButton(AddThemeIcon(FImages, 'action-repeat'), '', RepeatHints[RepeatOff],
    ButtonWidth, @RepeatClicked);
  FRepeatButton.ShowHint := True;
  FButtons.AddSeparator;
  FButtons.AddImageButton(AddThemeIcon(FImages, 'action-save'), '', 'Save the playlist (M3U)', ButtonWidth,
    @SaveClicked).ShowHint := True;
  FList := TListView.Create(Self);
  FList.Align := AlignClient;
  FList.AddColumn('Name', 150);
  FList.AddColumn('Length', 64);
  FList.SpringColumn := 0;
  FList.ColumnAlignment[1] := AlignTextRight;
  FList.OnActivate := @ListActivated;
  FList.OnKeyDown := @ListKey;
end;

destructor TPlaylistPanel.Destroy;
begin
  inherited Destroy;
  FImages.Free;
end;

procedure TPlaylistPanel.Refresh;
var
  Index, Chosen: LongInt;
  Name, Length: string;
begin
  if FPlaylist = nil then
    Exit;
  Chosen := FList.ItemIndex;
  FList.Clear;
  for Index := 0 to FPlaylist.Count - 1 do
  begin
    Name := FPlaylist.DisplayName(Index);
    if Index = FPlaylist.Current then
      Name := #$C2#$BB' ' + Name
    else
      Name := '   ' + Name;
    Length := '';
    if FPlaylist[Index].Duration >= 0 then
      Length := FormatPlaybackTime(FPlaylist[Index].Duration, TimesNeedHours(FPlaylist[Index].Duration));
    FList.AddRow([Name, Length]);
  end;
  if Chosen >= FPlaylist.Count then
    Chosen := FPlaylist.Count - 1;
  if Chosen < 0 then
    Chosen := FPlaylist.Current;
  if Chosen >= 0 then
    FList.ItemIndex := Chosen;
  ShowModes;
end;

procedure TPlaylistPanel.ShowModes;
begin
  if FPlaylist = nil then
    Exit;
  FShuffleButton.Down := FPlaylist.Shuffle;
  FRepeatButton.Down := FPlaylist.RepeatMode <> RepeatOff;
  FRepeatButton.Hint := RepeatHints[FPlaylist.RepeatMode];
end;

procedure TPlaylistPanel.PlaylistEdited;
begin
  Refresh;
  if Assigned(FOnAction) then
    FOnAction(PlaylistChanged);
end;

procedure TPlaylistPanel.ListActivated(Sender: TControl);
begin
  if (FList.ItemIndex >= 0) and Assigned(FOnPlay) then
    FOnPlay(FList.ItemIndex);
end;

procedure TPlaylistPanel.ListKey(Sender: TControl; Code, Character, Modifiers: LongWord; var Handled: Boolean);
begin
  if (Code = KeyDelete) and (Modifiers = 0) then
  begin
    RemoveClicked(nil);
    Handled := True;
  end;
end;

procedure TPlaylistPanel.AddClicked(Sender: TControl);
begin
  if Assigned(FOnAction) then
    FOnAction(PlaylistAdd);
end;

procedure TPlaylistPanel.RemoveClicked(Sender: TControl);
var
  Index: LongInt;
begin
  Index := FList.ItemIndex;
  if (FPlaylist = nil) or (Index < 0) or (Index >= FPlaylist.Count) then
    Exit;
  FPlaylist.Delete(Index);
  PlaylistEdited;
end;

procedure TPlaylistPanel.MoveChosen(Step: LongInt);
var
  Index: LongInt;
begin
  Index := FList.ItemIndex;
  if (FPlaylist = nil) or (Index < 0) or (Index + Step < 0) or (Index + Step >= FPlaylist.Count) then
    Exit;
  FPlaylist.Move(Index, Index + Step);
  FList.ItemIndex := Index + Step;
  PlaylistEdited;
end;

procedure TPlaylistPanel.UpClicked(Sender: TControl);
begin
  MoveChosen(-1);
end;

procedure TPlaylistPanel.DownClicked(Sender: TControl);
begin
  MoveChosen(1);
end;

procedure TPlaylistPanel.ShuffleClicked(Sender: TControl);
begin
  if FPlaylist = nil then
    Exit;
  FPlaylist.Shuffle := not FPlaylist.Shuffle;
  PlaylistEdited;
end;

procedure TPlaylistPanel.RepeatClicked(Sender: TControl);
begin
  if FPlaylist = nil then
    Exit;
  if FPlaylist.RepeatMode = High(TRepeatMode) then
    FPlaylist.RepeatMode := Low(TRepeatMode)
  else
    FPlaylist.RepeatMode := Succ(FPlaylist.RepeatMode);
  PlaylistEdited;
end;

procedure TPlaylistPanel.SaveClicked(Sender: TControl);
begin
  if Assigned(FOnAction) then
    FOnAction(PlaylistSave);
end;

end.
