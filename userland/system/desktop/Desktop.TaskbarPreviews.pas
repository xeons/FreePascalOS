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
  When the taskbar's thumbnails show (Desktop.ThumbnailPopup): after
  the pointer has rested on a button for a moment (at once when they
  show already and the pointer goes on to the next button), for all of
  a program's windows on its combined button or for the one window of a
  window's button; they go a moment after the pointer left both the
  button and them, at once when one is chosen. Super+T goes from button
  to button showing each one's (Cycle) and activates the last when
  Super is let go (FinishCycling).
}
unit Desktop.TaskbarPreviews;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Rectangles,
  Controls.Window,
  Controls.Timers,
  Desktop.WindowList,
  Desktop.TaskBand,
  Desktop.ThumbnailPopup;

type
  { Button Group's (Window: a window's own, -1: the group's) place on the
    screen, logical units. }
  TButtonPlaceFunction = function(Group, Window: LongInt): TRectangle of object;

  TTaskbarPreviews = class
  private
    FOwner: TControlWindow;
    FBand: TTaskBand;
    FWindowList: TWindowList;
    FButtonPlace: TButtonPlaceFunction;
    FThumbnails: TThumbnailPopup;
    FShowTimer: TTimer;
    FHideTimer: TTimer;
    FGroup: LongInt;
    FWindow: LongInt;
    FUsePeek: Boolean;
    procedure ShowTimerFired(Sender: TTimer);
    procedure HideTimerFired(Sender: TTimer);
    procedure ThumbnailsEntered(Sender: TObject);
    procedure ThumbnailsLeft(Sender: TObject);
    procedure ThumbnailsDone(Sender: TObject);
    procedure Open;
  public
    constructor Create(Owner: TControlWindow; Band: TTaskBand; WindowList: TWindowList;
      ButtonPlace: TButtonPlaceFunction);
    destructor Destroy; override;
    { The band's OnPreview: the pointer came to rest on a button or left. }
    procedure ButtonHovered(Group, Window: LongInt; Shown: Boolean);
    procedure Close;
    { The windows changed: the thumbnails shown follow their button. }
    procedure Refresh;
    procedure Cycle(Step: LongInt);
    procedure FinishCycling;
    function Showing: Boolean;
    property UsePeek: Boolean read FUsePeek write FUsePeek;
  end;

implementation

uses
  SysUtils,
  Desktop.Report;

const
  ShowMilliseconds = 400;
  HideMilliseconds = 400;

constructor TTaskbarPreviews.Create(Owner: TControlWindow; Band: TTaskBand; WindowList: TWindowList;
  ButtonPlace: TButtonPlaceFunction);
begin
  inherited Create;
  FOwner := Owner;
  FBand := Band;
  FWindowList := WindowList;
  FButtonPlace := ButtonPlace;
  FGroup := -1;
  FWindow := -1;
  FUsePeek := True;
  FShowTimer := TTimer.Create(Owner);
  FShowTimer.Interval := ShowMilliseconds;
  FShowTimer.OnTimer := @ShowTimerFired;
  FHideTimer := TTimer.Create(Owner);
  FHideTimer.Interval := HideMilliseconds;
  FHideTimer.OnTimer := @HideTimerFired;
end;

destructor TTaskbarPreviews.Destroy;
begin
  FShowTimer.Free;
  FHideTimer.Free;
  FThumbnails.Free;
  inherited Destroy;
end;

function TTaskbarPreviews.Showing: Boolean;
begin
  Result := FThumbnails <> nil;
end;

procedure TTaskbarPreviews.ButtonHovered(Group, Window: LongInt; Shown: Boolean);
begin
  if not Shown or (Group < 0) then
  begin
    FShowTimer.Enabled := False;
    if FThumbnails <> nil then
      FHideTimer.Enabled := True;
    Exit;
  end;
  FHideTimer.Enabled := False;
  FGroup := Group;
  FWindow := Window;
  { Moving from one button to the next while they show: at once. }
  if FThumbnails <> nil then
    Open
  else
    FShowTimer.Enabled := True;
end;

procedure TTaskbarPreviews.Open;
var
  Windows: TLongWordArray;
begin
  FShowTimer.Enabled := False;
  if (FGroup < 0) or (FGroup >= FBand.GroupCount) or (FOwner.Popup <> nil) then
    Exit;
  Windows := FBand.GroupWindowIds(FGroup);
  { A button of one window of the group: that window's alone. }
  if (FWindow >= 0) and (FWindow < Length(Windows)) then
    Windows := Copy(Windows, FWindow, 1);
  if Length(Windows) = 0 then
  begin
    Close;
    Exit;
  end;
  if (FThumbnails <> nil) and FThumbnails.ShowsWindows(Windows) then
    Exit;
  FreeAndNil(FThumbnails);
  FThumbnails := TThumbnailPopup.CreateThumbnails(FOwner, FWindowList, Windows, FButtonPlace(FGroup, FWindow),
    FUsePeek);
  FThumbnails.OnPointerInside := @ThumbnailsEntered;
  FThumbnails.OnPointerOutside := @ThumbnailsLeft;
  FThumbnails.OnDone := @ThumbnailsDone;
  FThumbnails.Open;
  { The thumbnails show the title: the button's tooltip goes. }
  if FOwner.Hints <> nil then
    FOwner.Hints.Dismiss;
end;

procedure TTaskbarPreviews.Close;
begin
  FShowTimer.Enabled := False;
  FHideTimer.Enabled := False;
  FHideTimer.Interval := HideMilliseconds;
  FreeAndNil(FThumbnails);
end;

procedure TTaskbarPreviews.Refresh;
begin
  if FThumbnails <> nil then
    Open;
end;

procedure TTaskbarPreviews.ShowTimerFired(Sender: TTimer);
begin
  Open;
end;

procedure TTaskbarPreviews.HideTimerFired(Sender: TTimer);
begin
  Close;
end;

procedure TTaskbarPreviews.ThumbnailsEntered(Sender: TObject);
begin
  FHideTimer.Enabled := False;
end;

procedure TTaskbarPreviews.ThumbnailsLeft(Sender: TObject);
begin
  FHideTimer.Enabled := True;
end;

{ A thumbnail was chosen: they close once its own event is over. }
procedure TTaskbarPreviews.ThumbnailsDone(Sender: TObject);
begin
  FHideTimer.Interval := 1;
  FHideTimer.Enabled := True;
end;

procedure TTaskbarPreviews.Cycle(Step: LongInt);
var
  Group: LongInt;
begin
  if FBand.GroupCount = 0 then
    Exit;
  if FGroup < 0 then
  begin
    if Step > 0 then
      Group := 0
    else
      Group := FBand.GroupCount - 1;
  end
  else
    Group := (FGroup + Step + FBand.GroupCount) mod FBand.GroupCount;
  Say('cycle ' + FBand.GroupProgram(Group));
  Close;
  FGroup := Group;
  FWindow := -1;
  Open;
end;

procedure TTaskbarPreviews.FinishCycling;
var
  Group: LongInt;
begin
  Group := FGroup;
  Close;
  FGroup := -1;
  if (Group >= 0) and (Group < FBand.GroupCount) then
    FBand.ActivateGroup(Group, False);
end;

end.
