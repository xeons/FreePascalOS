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
  The row of controls under the seek bar: play, pause and stop, the
  previous and next file, a frame step, then (kept at the right edge)
  the mute button, the volume slider and the time display (elapsed /
  total). The buttons carry the icon theme's pictures; each says what
  it does in its tooltip.
}
unit MediaPlayer.ControlBar;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Rectangles,
  Controls.Base,
  Controls.ImageList,
  Controls.ToolBar,
  Controls.Slider,
  Controls.Labels,
  MediaPlayer.Commands;

type
  TCommandEvent = procedure(Command: TPlayerCommand) of object;

  TControlBar = class(TToolBar)
  private
    FImages: TImageList;
    FPlayButton, FPauseButton, FMuteButton: TToolButton;
    FVolume: TSlider;
    FTime: TLabel;
    FOnCommand: TCommandEvent;
    FOnVolumeChanged: TControlEvent;
    FMutedIcon, FSoundIcon: LongInt;
    FButtonCommands: array of TPlayerCommand;
    FButtons: array of TToolButton;
    function AddCommandButton(const Icon, Tip: string; Command: TPlayerCommand): TToolButton;
    procedure ButtonClicked(Sender: TControl);
    procedure VolumeMoved(Sender: TControl);
    function GetVolume: LongInt;
    procedure SetVolume(Value: LongInt);
  protected
    procedure PlaceChildren(const Area: TRectangle); override;
  public
    constructor Create(AParent: TControl); override;
    destructor Destroy; override;
    procedure ShowPlaying(Playing: Boolean);
    procedure ShowMuted(Muted: Boolean);
    procedure ShowTime(const TimeText: string);
    property Volume: LongInt read GetVolume write SetVolume;
    property VolumeSlider: TSlider read FVolume;
    property TimeLabel: TLabel read FTime;
    property OnCommand: TCommandEvent read FOnCommand write FOnCommand;
    property OnVolumeChanged: TControlEvent read FOnVolumeChanged write FOnVolumeChanged;
  end;

implementation

uses
  Windowing.Connection,
  Controls.IconTheme,
  Controls.Text;

const
  ButtonWidth = 28;
  VolumeWidth = 90;
  TimeWidth = 128;

constructor TControlBar.Create(AParent: TControl);
begin
  inherited Create(AParent);
  FImages := TImageList.Create(16, 16);
  Images := FImages;
  FPlayButton := AddCommandButton('action-play', 'Play (Space)', CommandPlayPause);
  FPauseButton := AddCommandButton('action-pause', 'Pause (Space)', CommandPlayPause);
  AddCommandButton('action-stop', 'Stop', CommandStop);
  AddSeparator;
  AddCommandButton('action-previous-file', 'Previous (Page Up)', CommandPrevious);
  AddCommandButton('action-next-file', 'Next (Page Down)', CommandNext);
  AddSeparator;
  AddCommandButton('action-frame-step', 'Frame step (.)', CommandFrameStep);
  FSoundIcon := AddThemeIcon(FImages, 'status-sound-on');
  FMutedIcon := AddThemeIcon(FImages, 'status-sound-muted');
  FMuteButton := AddImageButton(FSoundIcon, '', 'Mute (Ctrl+M)', ButtonWidth, @ButtonClicked);
  FMuteButton.ShowHint := True;
  FMuteButton.IsToggle := True;
  SetLength(FButtons, Length(FButtons) + 1);
  SetLength(FButtonCommands, Length(FButtonCommands) + 1);
  FButtons[High(FButtons)] := FMuteButton;
  FButtonCommands[High(FButtonCommands)] := CommandMute;
  FVolume := TSlider.Create(Self);
  FVolume.SetRange(0, 100);
  FVolume.PageStep := 10;
  FVolume.Position := 100;
  FVolume.Hint := 'Volume';
  FVolume.ShowHint := True;
  FVolume.OnChange := @VolumeMoved;
  FTime := TLabel.Create(Self);
  FTime.Text := '00:00 / 00:00';
  FTime.Alignment := AlignTextRight;
  ShowPlaying(False);
end;

destructor TControlBar.Destroy;
begin
  inherited Destroy;
  FImages.Free;
end;

function TControlBar.AddCommandButton(const Icon, Tip: string; Command: TPlayerCommand): TToolButton;
begin
  Result := AddImageButton(AddThemeIcon(FImages, Icon), '', Tip, ButtonWidth, @ButtonClicked);
  Result.ShowHint := True;
  SetLength(FButtons, Length(FButtons) + 1);
  SetLength(FButtonCommands, Length(FButtonCommands) + 1);
  FButtons[High(FButtons)] := Result;
  FButtonCommands[High(FButtonCommands)] := Command;
end;

procedure TControlBar.ButtonClicked(Sender: TControl);
var
  Index: LongInt;
begin
  for Index := 0 to High(FButtons) do
    if FButtons[Index] = Sender then
    begin
      if Assigned(FOnCommand) then
        FOnCommand(FButtonCommands[Index]);
      Exit;
    end;
end;

procedure TControlBar.VolumeMoved(Sender: TControl);
begin
  if Assigned(FOnVolumeChanged) then
    FOnVolumeChanged(Self);
end;

function TControlBar.GetVolume: LongInt;
begin
  Result := FVolume.Position;
end;

procedure TControlBar.SetVolume(Value: LongInt);
var
  Handler: TControlEvent;
begin
  Handler := FVolume.OnChange;
  FVolume.OnChange := nil;
  FVolume.Position := Value;
  FVolume.OnChange := Handler;
end;

procedure TControlBar.ShowPlaying(Playing: Boolean);
begin
  FPlayButton.Down := Playing;
  FPauseButton.Down := not Playing;
end;

procedure TControlBar.ShowMuted(Muted: Boolean);
begin
  FMuteButton.Down := Muted;
  if Muted then
    FMuteButton.ImageIndex := FMutedIcon
  else
    FMuteButton.ImageIndex := FSoundIcon;
end;

procedure TControlBar.ShowTime(const TimeText: string);
begin
  if FTime.Text <> TimeText then
    FTime.Text := TimeText;
end;

procedure TControlBar.PlaceChildren(const Area: TRectangle);
var
  Right, Top, Height: LongInt;
begin
  inherited PlaceChildren(Area);
  { The volume and the time stay at the right edge. }
  Height := RectangleHeight(Area);
  Right := Area.Right - Scaled(6);
  PlaceChild(FTime, MakeRectangle(Right - Scaled(TimeWidth), Area.Top + (Height - Scaled(20)) div 2,
    Scaled(TimeWidth), Scaled(20)));
  Right := Right - Scaled(TimeWidth) - Scaled(8);
  Top := Area.Top + (Height - Scaled(22)) div 2;
  PlaceChild(FVolume, MakeRectangle(Right - Scaled(VolumeWidth), Top, Scaled(VolumeWidth), Scaled(22)));
  Right := Right - Scaled(VolumeWidth) - Scaled(2);
  PlaceChild(FMuteButton, MakeRectangle(Right - Scaled(ButtonWidth), Area.Top + (Height - Scaled(22)) div 2,
    Scaled(ButtonWidth), Scaled(22)));
end;

end.
