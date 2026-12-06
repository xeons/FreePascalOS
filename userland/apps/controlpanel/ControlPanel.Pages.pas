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
  What every page of the Control Panel is: a panel on the right of the
  window, under a heading (a navy section band where the theme has
  bands), that shows the settings as they are now
  (Load) and makes the changes chosen on it (Apply).

  A page tells the window when something on it was changed (Modified),
  so Apply can be pressed; Apply and OK apply every page that was
  changed, Cancel forgets the changes. A page whose changes are made at
  once, in dialogs of their own (the users), never says it is modified.

  Sizes are logical units. A page is made for PageWidth x PageHeight
  (its design size, TControl.SetDesignSize; a page with more on it is
  made taller) and shown at least that large: a larger window gives it
  more room, where what is anchored to both sides (StretchAcross) or to
  the top and the bottom too (StretchBoth) grows, and what is anchored
  to the right or the bottom (KeepTopRight, KeepBottomLeft,
  KeepBottomRight, StretchAcrossBottom) moves with that edge; a smaller
  one scrolls it up and down.

  A page names the settings groups it shows (SettingsGroups); when one
  changes elsewhere - the settings tool, another program - the page
  shown is loaded again (Reload), unless the user changed something on
  it, which is left as they made it.
}
unit ControlPanel.Pages;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Controls.Base,
  Controls.Window,
  Controls.Panels;

const
  PageWidth = 456;
  PageHeight = 352;
  { Inside the page's frame. }
  PageMargin = 14;
  RowHeight = 22;
  LabelWidth = 130;

  { Anchors for a page's controls. }
  StretchAcross = [akLeft, akTop, akRight];
  StretchBoth = [akLeft, akTop, akRight, akBottom];
  StretchAcrossBottom = [akLeft, akRight, akBottom];
  KeepTopRight = [akTop, akRight];
  KeepBottomLeft = [akLeft, akBottom];
  KeepBottomRight = [akRight, akBottom];
  StretchDownRight = [akTop, akRight, akBottom];
  StretchDownLeft = [akLeft, akTop, akBottom];

type
  TSettingsPage = class(TGroupBox)
  private
    FWindow: TControlWindow;
    FModified: Boolean;
    FLoading: Boolean;
    FOnModified: TControlEvent;
  protected
    { Puts the settings as they are now into the page's controls (their
      changes meanwhile do not count as the user's). }
    procedure LoadSettings; virtual; abstract;
    { Group changed: puts the settings into the controls again; by
      default LoadSettings. }
    procedure ReloadSettings(const Group: string); virtual;
    { Something on the page was changed by the user. }
    procedure MarkModified;
    { A control's change marks the page modified (hook OnChange). }
    procedure ControlChanged(Sender: TControl);
  public
    constructor CreatePage(AParent: TControl; AWindow: TControlWindow; const ATitle: string); virtual;
    { The page's name on the command line and in the output ("display"). }
    function PageName: string; virtual; abstract;
    { Shows the settings as they are now; not modified any more. }
    procedure Load;
    { The same after Group changed elsewhere. }
    procedure Reload(const Group: string);
    { The settings groups the page shows (none by default). }
    function SettingsGroups: TStringArray; virtual;
    { Makes the changes; False (after saying why) if they could not be
      made, the page staying modified. }
    function Apply: Boolean; virtual;
    { Says where the page's controls are on the screen. }
    procedure TellPlaces; virtual;
    { The page became the one shown. }
    procedure Shown; virtual;
    { Every second while the page is shown (a clock, counters move on). }
    procedure Tick; virtual;
    property Window: TControlWindow read FWindow;
    property Modified: Boolean read FModified write FModified;
    property OnModified: TControlEvent read FOnModified write FOnModified;
  end;

implementation

constructor TSettingsPage.CreatePage(AParent: TControl; AWindow: TControlWindow; const ATitle: string);
begin
  inherited Create(AParent);
  FWindow := AWindow;
  Text := ATitle;
  SetDesignSize(PageWidth, PageHeight);
  { Values that wrap (hardware's own names, long states) push down what
    is below them. }
  ReflowsWrappedChildren := True;
  { Under a navy section band, in themes that show bands. }
  HeaderStyle := GroupHeaderSectionBand;
end;

procedure TSettingsPage.Load;
begin
  FLoading := True;
  try
    LoadSettings;
  finally
    FLoading := False;
  end;
  FModified := False;
end;

procedure TSettingsPage.Reload(const Group: string);
begin
  FLoading := True;
  try
    ReloadSettings(Group);
  finally
    FLoading := False;
  end;
  FModified := False;
end;

procedure TSettingsPage.ReloadSettings(const Group: string);
begin
  LoadSettings;
end;

function TSettingsPage.SettingsGroups: TStringArray;
begin
  Result := nil;
end;

procedure TSettingsPage.MarkModified;
begin
  if FLoading then
    Exit;
  FModified := True;
  if Assigned(FOnModified) then
    FOnModified(Self);
end;

procedure TSettingsPage.ControlChanged(Sender: TControl);
begin
  MarkModified;
end;

function TSettingsPage.Apply: Boolean;
begin
  FModified := False;
  Result := True;
end;

procedure TSettingsPage.TellPlaces;
begin
end;

procedure TSettingsPage.Shown;
begin
end;

procedure TSettingsPage.Tick;
begin
end;

end.
