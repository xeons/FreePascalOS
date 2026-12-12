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

  The pop-up follows uBlock Origin's (https://github.com/gorhill/uBlock),
  Copyright (C) 2014-present Raymond Hill, GPLv3.
}

{
  The content blocker's pop-up under its toolbar button: the big power
  switch (off trusts the site: nothing on it is blocked) and, once the
  page's filtering changed, the reload button beside it (uBO's
  "needReload"), what was
  blocked on the page and since the browser has had the blocker, the
  domains the page connected to, the per-site switches (no pop-ups, no
  large media, no cosmetic filtering, no remote fonts, no JavaScript),
  the tools (element zapper, element picker, logger, dashboard), and
  More, which opens the dynamic filtering grid with the padlock (save
  this site's temporary rules) and the eraser (undo them).
}
unit Browser.BlockerPopup;

{$mode objfpc}
{$H+}

interface

uses
  Controls.Base,
  Controls.Window,
  WebView.Control;

type
  TBlockerTool = (ToolZapper, ToolPicker, ToolLogger, ToolDashboard);
  TBlockerToolEvent = procedure(Tool: TBlockerTool; View: TWebView) of object;

procedure ShowBlockerPopup(Owner: TControlWindow; Anchor: TControl; View: TWebView; OnTool: TBlockerToolEvent);

implementation

uses
  SysUtils,
  Classes,
  Math,
  Drawing.Canvas,
  Drawing.Rectangles,
  Windowing.Theme,
  Windowing.Connection,
  Controls.Labels,
  Controls.ScrollBox,
  Controls.Buttons,
  Controls.Popups,
  Controls.ToolBar,
  Controls.ImageList,
  Controls.Painting,
  Controls.IconTheme,
  Controls.Text,
  Controls.OutlinedParts,
  ContentBlocking.Hostnames,
  ContentBlocking.SiteSwitches,
  Browser.BlockerService,
  Browser.BlockerPages,
  Browser.BlockerGrid,
  Browser.Output;

const
  CompactWidth = 340;
  CompactHeight = 262;
  GridMaximumHeight = 340;

  ShownSwitches: array[0..4] of TSiteSwitch = (SwitchNoPopups, SwitchNoLargeMedia, SwitchNoCosmeticFiltering,
    SwitchNoRemoteFonts, SwitchNoScripting);
  SwitchIcons: array[0..4] of string = ('app-dialogs', 'file-video', 'action-view', 'file-font', 'file-executable');
  SwitchHints: array[0..4] of string = ('Block all pop-ups on this site', 'Block large media on this site',
    'Turn off cosmetic filtering on this site', 'Block remote fonts on this site',
    'Turn off JavaScript on this site');
  ToolIcons: array[TBlockerTool] of string = ('action-delete', 'action-filter', 'app-log-viewer', 'action-options');
  ToolHints: array[TBlockerTool] of string = ('Element zapper: remove an element from the page',
    'Element picker: make a filter that hides an element', 'Open the logger', 'Open the dashboard');

type
  { A button (it clicks with the pointer, Space and Enter), drawn as the
    round power switch. }
  TPowerButton = class(TButton)
  public
    Blocking: Boolean;
  protected
    procedure Paint(var Canvas: TCanvas); override;
  end;

  TBlockerPopup = class
  public
    Popup: TPopupWindow;
    View: TWebView;
    OnTool: TBlockerToolEvent;
    Hostname, Url: string;
    Face: TControl;
    Power: TPowerButton;
    ReloadButton: TButton;
    { How the page was filtered when the pop-up opened (the power switch
      and the site switches), to offer the reload once that changes. }
    OpenedState: string;
    SiteLabel, PageLabel, TotalLabel, DomainsLabel, GridHeading: TLabel;
    Images: TImageList;
    Switches: TToolBar;
    SwitchButtons: array[0..4] of TToolButton;
    Tools: TToolBar;
    MoreButton, CommitButton, RevertButton: TButton;
    { The grid scrolls in its box when the page used more domains than
      GridMaximumHeight shows. }
    GridBox: TScrollBox;
    Grid: TFirewallGrid;
    Expanded: Boolean;
    destructor Destroy; override;
    procedure Build(Owner: TControlWindow);
    procedure Refresh;
    procedure Arrange;
    function FilteringState: string;
    procedure PowerClicked(Sender: TControl);
    procedure ReloadClicked(Sender: TControl);
    procedure SwitchClicked(Sender: TControl);
    procedure ToolClicked(Sender: TControl);
    procedure MoreClicked(Sender: TControl);
    procedure CommitClicked(Sender: TControl);
    procedure RevertClicked(Sender: TControl);
    procedure GridChanged(Sender: TControl);
    procedure ServiceChanged(Change: TBlockerChange);
    procedure Dismissed(Sender: TControl);
  end;

  TPopupFace = class(TControl)
  protected
    procedure Paint(var Canvas: TCanvas); override;
  end;

procedure TPopupFace.Paint(var Canvas: TCanvas);
var
  Box: TRectangle;
begin
  Box := MakeRectangle(0, 0, RectangleWidth(PixelBounds), RectangleHeight(PixelBounds));
  FillRectangle(Canvas, Box, Theme.Face);
  DrawRaisedBevel(Canvas, Box);
end;

procedure TPowerButton.Paint(var Canvas: TCanvas);
var
  Box: TRectangle;
  Size: LongInt;
begin
  Size := Min(RectangleWidth(PixelBounds), RectangleHeight(PixelBounds));
  Box := MakeRectangle((RectangleWidth(PixelBounds) - Size) div 2, 0, Size, Size);
  if Blocking then
    FillRoundedBox(Canvas, Box, Size div 2, Theme.Selection)
  else
    FillRoundedBox(Canvas, Box, Size div 2, Theme.Shadow);
  DrawRoundedOutline(Canvas, Box, Size div 2, 1, Theme.DarkShadow);
  DrawThemeIcon(Canvas, 'action-shut-down', InflateRectangle(Box, -Size div 5));
end;

function Percent(Part, Whole: Integer): string;
begin
  if Whole <= 0 then
    Exit('');
  Result := ' (' + IntToStr(Round(Part * 100 / Whole)) + '%)';
end;

destructor TBlockerPopup.Destroy;
begin
  BlockerService.RemoveListener(@ServiceChanged);
  Images.Free;
  inherited Destroy;
end;

function MakeLabel(Parent: TControl; Left, Top, Width: LongInt; Bold: Boolean = False): TLabel;
begin
  Result := TLabel.Create(Parent);
  Result.ShowsMnemonic := False;
  Result.SetBounds(Left, Top, Width, 18);
end;

procedure TBlockerPopup.Build(Owner: TControlWindow);
var
  Index: Integer;
  Tool: TBlockerTool;
  Button: TToolButton;
begin
  Face := TPopupFace.Create(Popup.Root);
  Face.Align := AlignClient;
  SiteLabel := MakeLabel(Face, 12, 10, CompactWidth - 24, True);
  SiteLabel.Alignment := AlignTextCenter;
  Power := TPowerButton.Create(Face);
  Power.SetBounds((CompactWidth - 72) div 2, 34, 72, 72);
  Power.Hint := 'Turn the content blocker off or on for this site';
  Power.OnClick := @PowerClicked;
  ReloadButton := TButton.Create(Face);
  ReloadButton.Flat := True;
  ReloadButton.SetBounds((CompactWidth + 72) div 2 + 12, 54, 32, 32);
  ReloadButton.Hint := 'Reload the page with the new filtering';
  ReloadButton.OnClick := @ReloadClicked;
  ReloadButton.Visible := False;
  PageLabel := MakeLabel(Face, 12, 116, CompactWidth - 24);
  TotalLabel := MakeLabel(Face, 12, 136, CompactWidth - 24);
  DomainsLabel := MakeLabel(Face, 12, 156, CompactWidth - 24);
  Images := TImageList.Create(24, 24);
  ReloadButton.Images := Images;
  ReloadButton.ImageIndex := AddThemeIcon(Images, 'action-refresh');
  ReloadButton.PictureSize := 24;
  Switches := TToolBar.Create(Face);
  Switches.Align := AlignNone;
  Switches.Images := Images;
  for Index := 0 to High(ShownSwitches) do
  begin
    SwitchButtons[Index] := Switches.AddImageButton(AddThemeIcon(Images, SwitchIcons[Index]), '', SwitchHints[Index],
      38, @SwitchClicked);
    SwitchButtons[Index].IconSize := 24;
    SwitchButtons[Index].IsToggle := True;
    SwitchButtons[Index].Tag := Index;
  end;
  Switches.SetBounds(12, 180, CompactWidth - 24, 38);
  Tools := TToolBar.Create(Face);
  Tools.Align := AlignNone;
  Tools.Images := Images;
  for Tool := Low(TBlockerTool) to High(TBlockerTool) do
  begin
    Button := Tools.AddImageButton(AddThemeIcon(Images, ToolIcons[Tool]), '', ToolHints[Tool], 38, @ToolClicked);
    Button.IconSize := 24;
    Button.Tag := Ord(Tool);
  end;
  Tools.SetBounds(12, 220, CompactWidth - 110, 38);
  MoreButton := TButton.Create(Face);
  MoreButton.Text := '&More >>';
  MoreButton.Hint := 'Show the dynamic filtering rules for this site';
  MoreButton.OnClick := @MoreClicked;
  CommitButton := TButton.Create(Face);
  CommitButton.Text := '&Save';
  CommitButton.Hint := 'Make this site''s temporary rules permanent';
  CommitButton.OnClick := @CommitClicked;
  RevertButton := TButton.Create(Face);
  RevertButton.Text := '&Undo';
  RevertButton.Hint := 'Undo this site''s temporary rules';
  RevertButton.OnClick := @RevertClicked;
  GridHeading := MakeLabel(Face, 12, CompactHeight, CompactWidth - 24);
  GridHeading.Text := 'Dynamic filtering: every site | this site';
  GridHeading.Alignment := AlignTextRight;
  GridBox := TScrollBox.Create(Face);
  Grid := TFirewallGrid.Create(GridBox);
  Grid.Anchors := [akLeft, akTop, akRight];
  Grid.OnChanged := @GridChanged;
  BlockerService.AddListener(@ServiceChanged);
end;

procedure TBlockerPopup.Arrange;
var
  Height, GridHeight: LongInt;
begin
  Height := CompactHeight;
  MoreButton.SetBounds(CompactWidth - 92, 224, 80, 26);
  GridBox.Visible := Expanded;
  GridHeading.Visible := Expanded;
  CommitButton.Visible := Expanded;
  RevertButton.Visible := Expanded;
  if Expanded then
  begin
    { The grid opens below, as long as its rows (up to a limit). }
    MoreButton.Text := '<< &Less';
    GridHeight := Grid.NeededHeight;
    if GridHeight > GridMaximumHeight then
      GridHeight := GridMaximumHeight;
    GridBox.SetBounds(8, CompactHeight + 20, CompactWidth - 16, GridHeight);
    Grid.SetBounds(0, 0, CompactWidth - 16, Grid.NeededHeight);
    CommitButton.SetBounds(CompactWidth - 176, CompactHeight + 26 + GridHeight, 80, 26);
    RevertButton.SetBounds(CompactWidth - 88, CompactHeight + 26 + GridHeight, 80, 26);
    Height := CompactHeight + 62 + GridHeight;
  end
  else
    MoreButton.Text := '&More >>';
  Popup.SetClientSize(CompactWidth, Height);
end;

procedure TBlockerPopup.Refresh;
var
  Stats: TBlockerPageStats;
  Index, Connected: Integer;
  Blocking, Temporary: Boolean;
  Destinations: TStringArray;
begin
  Url := View.Url;
  Hostname := HostnameFromUrl(Url);
  Stats := BlockerService.PageStats(View);
  if Hostname = '' then
    SiteLabel.Text := 'No web site'
  else
    SiteLabel.Text := Hostname;
  Blocking := BlockerService.Enabled and (Hostname <> '') and not BlockerService.SiteTrusted(Url);
  Power.Blocking := Blocking;
  Power.Enabled := BlockerService.Enabled and (Hostname <> '');
  Power.Invalidate;
  PageLabel.Text := 'Blocked on this page: ' + IntToStr(Stats.Blocked) +
    Percent(Stats.Blocked, Stats.Blocked + Stats.Allowed);
  TotalLabel.Text := 'Blocked since install: ' + IntToStr(BlockerService.TotalBlocked);
  Connected := 0;
  for Index := 0 to Stats.DomainCount - 1 do
    if Stats.Domain(Index).Allowed > 0 then
      Inc(Connected);
  DomainsLabel.Text := 'Domains connected: ' + IntToStr(Connected) + ' out of ' + IntToStr(Stats.DomainCount);
  for Index := 0 to High(ShownSwitches) do
  begin
    SwitchButtons[Index].Down := (Hostname <> '') and BlockerService.IsSwitchOn(ShownSwitches[Index], Hostname);
    SwitchButtons[Index].Enabled := Hostname <> '';
  end;
  Grid.Fill(Hostname, Stats);
  Destinations := Grid.Destinations;
  Temporary := (Hostname <> '') and BlockerService.SiteHasTemporaryRules(Hostname, Destinations);
  CommitButton.Enabled := Temporary;
  RevertButton.Enabled := Temporary;
  if OpenedState = '' then
    OpenedState := FilteringState;
  ReloadButton.Visible := FilteringState <> OpenedState;
  Arrange;
end;

function TBlockerPopup.FilteringState: string;
var
  Index: Integer;
begin
  Result := BoolToStr(Power.Blocking, '1', '0');
  for Index := 0 to High(SwitchButtons) do
    Result := Result + BoolToStr(SwitchButtons[Index].Down, '1', '0');
end;

procedure TBlockerPopup.PowerClicked(Sender: TControl);
var
  Blocking: Boolean;
begin
  if Hostname = '' then
    Exit;
  Blocking := Power.Blocking;
  { Blocking now: trust the site (turn the blocker off for it). }
  BlockerService.SetSiteTrusted(Url, Blocking);
  Say('blocker-power ' + Hostname + ' ' + BoolToStr(not Blocking, 'on', 'off'));
  Refresh;
end;

procedure TBlockerPopup.ReloadClicked(Sender: TControl);
var
  Shown: TWebView;
begin
  Shown := View;
  Say('blocker-reload ' + Hostname);
  { Dismissing frees this object. }
  Popup.Dismiss;
  Shown.Reload;
end;

procedure TBlockerPopup.SwitchClicked(Sender: TControl);
var
  Index: Integer;
begin
  Index := Sender.Tag;
  if Hostname = '' then
    Exit;
  BlockerService.SetSwitch(ShownSwitches[Index], Hostname, TToolButton(Sender).Down);
  Say('blocker-switch ' + SiteSwitchNames[ShownSwitches[Index]] + ' ' + Hostname + ' ' +
    BoolToStr(TToolButton(Sender).Down, 'on', 'off'));
end;

procedure TBlockerPopup.ToolClicked(Sender: TControl);
var
  Tool: TBlockerTool;
  Shown: TWebView;
  Handler: TBlockerToolEvent;
begin
  Tool := TBlockerTool(Sender.Tag);
  Shown := View;
  Handler := OnTool;
  { Dismissing frees this object. }
  Popup.Dismiss;
  if Assigned(Handler) then
    Handler(Tool, Shown);
end;

procedure TBlockerPopup.MoreClicked(Sender: TControl);
begin
  Expanded := not Expanded;
  Arrange;
end;

procedure TBlockerPopup.CommitClicked(Sender: TControl);
begin
  BlockerService.CommitSite(Hostname, Grid.Destinations);
end;

procedure TBlockerPopup.RevertClicked(Sender: TControl);
begin
  BlockerService.RevertSite(Hostname, Grid.Destinations);
end;

procedure TBlockerPopup.GridChanged(Sender: TControl);
begin
  Refresh;
end;

procedure TBlockerPopup.ServiceChanged(Change: TBlockerChange);
begin
  if Change in [ChangeCounts, ChangeRules, ChangeSettings] then
    Refresh;
end;

procedure TBlockerPopup.Dismissed(Sender: TControl);
begin
  Free;
end;

procedure ShowBlockerPopup(Owner: TControlWindow; Anchor: TControl; View: TWebView; OnTool: TBlockerToolEvent);
var
  Info: TBlockerPopup;
  Left: LongInt;
begin
  Info := TBlockerPopup.Create;
  Info.View := View;
  Info.OnTool := OnTool;
  { Under the button, kept inside the window at its right. }
  Left := Unscaled(Anchor.PixelBounds.Right) - CompactWidth;
  if Left < 0 then
    Left := 0;
  Info.Popup := TPopupWindow.CreatePopup(Owner, Owner.ScreenLeft + Left,
    Owner.ScreenTop + Unscaled(Anchor.PixelBounds.Bottom), CompactWidth, CompactHeight);
  Info.Build(Owner);
  Info.Refresh;
  Info.Popup.OnDismiss := @Info.Dismissed;
  Info.Popup.Popup;
  Say('blocker-popup ' + Info.Hostname);
end;

end.
