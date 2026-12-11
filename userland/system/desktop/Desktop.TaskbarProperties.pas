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
  The taskbar and Start menu's properties (the taskbar menu's
  Properties), on two pages. The Taskbar page: lock the taskbar,
  hide it by itself, small taskbar buttons, its place on the display, how buttons
  combine, peeking, the windows of every virtual desktop or of the one
  shown, the desktops' switcher and how many desktops, up to two more
  clocks (a time zone and a label each) and the notification area's
  icons (Customize...). The Start Menu page: Desktop.StartMenuPage. OK
  and Apply keep them in the user's settings (Desktop.TaskbarSettings,
  Desktop.StartMenuSettings), which the taskbar takes at once.

  It says "taskbar-properties" when it opens, "place properties-NAME X
  Y" for its controls (lock, autohide, small, edge, combine, peek,
  all-desktops, switcher, desktops, ok, apply, cancel, customize,
  start-page and the Start menu page's) and "properties-kept" when they
  are kept.
}
unit Desktop.TaskbarProperties;

{$mode objfpc}
{$H+}

interface

type
  TCustomizeIconsEvent = procedure of object;
  TPropertiesPage = (PropertiesTaskbarPage, PropertiesStartMenuPage);

{ Shows the properties at Page; OnCustomize opens the notification
  icons' choices. }
procedure ShowTaskbarProperties(OnCustomize: TCustomizeIconsEvent; Page: TPropertiesPage = PropertiesTaskbarPage);

implementation

uses
  SysUtils,
  Sys.TimeZones,
  Drawing.Rectangles,
  Windowing.Windows,
  Windowing.Connection,
  Controls.Base,
  Controls.Dialogs,
  Controls.Labels,
  Controls.Toggles,
  Controls.Buttons,
  Controls.ComboBox,
  Controls.EditBox,
  Controls.Panels,
  Controls.TabControl,
  Desktop.StartMenuPage,
  Desktop.TaskbarOptions,
  Desktop.TaskbarSettings,
  Desktop.Report;

const
  { Logical units. }
  DialogWidth = 530;
  DialogHeight = 590;
  Margin = 12;
  { The pages' room, inside the tabs. }
  PagesHeight = DialogHeight - 3 * Margin - 26;
  ContentWidth = DialogWidth - 4 * Margin;
  RowHeight = 26;
  ResultApply = 100;
  ClockCount = 2;

type
  TPropertiesDialog = class(TDialog)
  private
    FTabs: TTabControl;
    FPage: TControl;
    FStartMenu: TStartMenuPage;
    FLock: TCheckBox;
    FAutoHide: TCheckBox;
    FSmall: TCheckBox;
    FEdge: TComboBox;
    FCombine: TComboBox;
    FPeek: TCheckBox;
    FAllDesktops: TCheckBox;
    FSwitcher: TCheckBox;
    FDesktopCount: TComboBox;
    FClockOn: array[0..ClockCount - 1] of TCheckBox;
    FClockZone: array[0..ClockCount - 1] of TComboBox;
    FClockCaption: array[0..ClockCount - 1] of TEditBox;
    FCustomize: TButton;
    FApply: TButton;
    FOnCustomize: TCustomizeIconsEvent;
    function AddCheck(const Caption: string; Top: LongInt): TCheckBox;
    function AddChoice(const Caption: string; Top: LongInt; const Choices: array of string): TComboBox;
    procedure CustomizeClicked(Sender: TControl);
    procedure ApplyClicked(Sender: TControl);
  public
    constructor CreateProperties(OnCustomize: TCustomizeIconsEvent);
    procedure Load(const Options: TTaskbarOptions);
    procedure Keep;
    procedure TellPlaces;
    destructor Destroy; override;
  end;

destructor TPropertiesDialog.Destroy;
begin
  FStartMenu.Free;
  inherited Destroy;
end;

function TPropertiesDialog.AddCheck(const Caption: string; Top: LongInt): TCheckBox;
begin
  Result := TCheckBox.Create(FPage);
  Result.Text := Caption;
  Result.SetBounds(Margin, Top, ContentWidth, 22);
end;

function TPropertiesDialog.AddChoice(const Caption: string; Top: LongInt; const Choices: array of string): TComboBox;
var
  Text: TLabel;
  Index: LongInt;
begin
  Text := TLabel.Create(FPage);
  Text.Text := Caption;
  Text.SetBounds(Margin, Top + 3, 190, 20);
  Result := TComboBox.Create(FPage);
  for Index := 0 to High(Choices) do
    Result.Items.Add(Choices[Index]);
  Result.SetBounds(Margin + 196, Top, ContentWidth - 196, 24);
end;

constructor TPropertiesDialog.CreateProperties(OnCustomize: TCustomizeIconsEvent);
var
  Top: LongInt;
  Index: LongInt;
  Zone: LongInt;
  Counts: array of string;
  Heading: TLabel;
begin
  inherited CreateDialog('Taskbar and Start Menu Properties', DialogWidth, DialogHeight);
  FOnCustomize := OnCustomize;
  FTabs := TTabControl.Create(Root);
  FTabs.SetBounds(Margin, Margin, DialogWidth - 2 * Margin, PagesHeight);
  FPage := FTabs.AddPage('Taskbar');
  Top := Margin;
  FLock := AddCheck('&Lock the taskbar', Top);
  Inc(Top, RowHeight);
  FAutoHide := AddCheck('A&uto-hide the taskbar', Top);
  Inc(Top, RowHeight);
  FSmall := AddCheck('Use s&mall taskbar buttons', Top);
  Inc(Top, RowHeight + 4);
  FEdge := AddChoice('Taskbar &location on screen:', Top, ['Bottom', 'Top', 'Left', 'Right']);
  Inc(Top, RowHeight + 6);
  FCombine := AddChoice('Taskbar &buttons:', Top, ['Always combine, hide labels', 'Combine when taskbar is full',
    'Never combine']);
  Inc(Top, RowHeight + 6);
  FPeek := AddCheck('Use &peek to preview the desktop and windows', Top);
  Inc(Top, RowHeight + 4);
  FAllDesktops := AddCheck('Show windows of &all virtual desktops', Top);
  Inc(Top, RowHeight);
  FSwitcher := AddCheck('Show the virtual desktops'' s&witcher', Top);
  Inc(Top, RowHeight + 4);
  Counts := nil;
  for Index := 1 to MostDesktops do
    Insert(IntToStr(Index), Counts, Length(Counts));
  FDesktopCount := AddChoice('&Number of virtual desktops:', Top, Counts);
  Inc(Top, RowHeight + 10);
  Heading := TLabel.Create(FPage);
  Heading.Text := 'More clocks in the calendar:';
  Heading.SetBounds(Margin, Top, ContentWidth, 20);
  Inc(Top, 24);
  for Index := 0 to ClockCount - 1 do
  begin
    FClockOn[Index] := TCheckBox.Create(FPage);
    FClockOn[Index].Text := '';
    FClockOn[Index].SetBounds(Margin, Top + 2, 22, 22);
    FClockZone[Index] := TComboBox.Create(FPage);
    for Zone := 0 to TimeZoneCount - 1 do
      FClockZone[Index].Items.Add(string(TimeZoneAt(Zone)^.Name));
    FClockZone[Index].SetBounds(Margin + 28, Top, 200, 24);
    FClockCaption[Index] := TEditBox.Create(FPage);
    FClockCaption[Index].SetBounds(Margin + 236, Top, ContentWidth - 236, 24);
    Inc(Top, RowHeight + 4);
  end;
  Inc(Top, 6);
  Heading := TLabel.Create(FPage);
  Heading.Text := 'Notification area:';
  Heading.SetBounds(Margin, Top + 4, 200, 20);
  FCustomize := TButton.Create(FPage);
  FCustomize.Text := '&Customize...';
  FCustomize.SetBounds(Margin + ContentWidth - 110, Top, 110, 26);
  FCustomize.OnClick := @CustomizeClicked;
  AddButton('OK', ResultOk, DialogWidth - Margin - 3 * 84 + 8, DialogHeight - Margin - 26, 76, 26, True);
  AddButton('Cancel', ResultCancel, DialogWidth - Margin - 2 * 84 + 8, DialogHeight - Margin - 26, 76, 26, False, True);
  FApply := TButton.Create(Root);
  FApply.Text := '&Apply';
  FApply.SetBounds(DialogWidth - Margin - 76, DialogHeight - Margin - 26, 76, 26);
  FApply.OnClick := @ApplyClicked;
  FStartMenu := TStartMenuPage.Create(FTabs.AddPage('Start Menu'), DialogWidth - 2 * Margin, Self);
end;

procedure TPropertiesDialog.Load(const Options: TTaskbarOptions);
var
  Index: LongInt;
  Zone: string;
  Caption: string;
begin
  FLock.Checked := Options.Locked;
  FAutoHide.Checked := Options.AutoHide;
  FSmall.Checked := Options.SmallIcons;
  FEdge.ItemIndex := Ord(Options.Edge);
  FCombine.ItemIndex := Ord(Options.Combine);
  FPeek.Checked := Options.Peek;
  FAllDesktops.Checked := Options.AllDesktops;
  FSwitcher.Checked := Options.DesktopSwitcher;
  FDesktopCount.ItemIndex := Options.DesktopCount - 1;
  for Index := 0 to ClockCount - 1 do
  begin
    FClockOn[Index].Checked := Index < Length(Options.ExtraClocks);
    FClockZone[Index].ItemIndex := FClockZone[Index].Items.IndexOf('Europe/London');
    if Index < Length(Options.ExtraClocks) then
    begin
      SplitClockLine(Options.ExtraClocks[Index], Zone, Caption);
      FClockZone[Index].ItemIndex := FClockZone[Index].Items.IndexOf(Zone);
      FClockCaption[Index].Text := Caption;
    end;
  end;
end;

procedure TPropertiesDialog.Keep;
var
  Options: TTaskbarOptions;
  Index: LongInt;
  Zone: string;
  Caption: string;
begin
  { What the dialog does not show (pinned programs, names) stays. }
  Options := ReadTaskbarOptions;
  Options.Locked := FLock.Checked;
  Options.AutoHide := FAutoHide.Checked;
  Options.SmallIcons := FSmall.Checked;
  if FEdge.ItemIndex >= 0 then
    Options.Edge := TTaskbarEdge(FEdge.ItemIndex);
  if FCombine.ItemIndex >= 0 then
    Options.Combine := TCombineMode(FCombine.ItemIndex);
  Options.Peek := FPeek.Checked;
  Options.AllDesktops := FAllDesktops.Checked;
  Options.DesktopSwitcher := FSwitcher.Checked;
  if FDesktopCount.ItemIndex >= 0 then
    Options.DesktopCount := FDesktopCount.ItemIndex + 1;
  Options.ExtraClocks := nil;
  for Index := 0 to ClockCount - 1 do
    if FClockOn[Index].Checked and (FClockZone[Index].ItemIndex >= 0) then
    begin
      Zone := FClockZone[Index].Items[FClockZone[Index].ItemIndex];
      Caption := Trim(FClockCaption[Index].Text);
      if Caption = '' then
        Caption := Zone;
      Insert(ClockLine(Zone, Caption), Options.ExtraClocks, Length(Options.ExtraClocks));
    end;
  WriteTaskbarOptions(Options);
  FStartMenu.Keep;
  Say('properties-kept');
end;

procedure TPropertiesDialog.CustomizeClicked(Sender: TControl);
begin
  if Assigned(FOnCustomize) then
    FOnCustomize();
end;

procedure TPropertiesDialog.ApplyClicked(Sender: TControl);
begin
  Keep;
end;

procedure TPropertiesDialog.TellPlaces;

  procedure Tell(const Name: string; Control: TControl);
  begin
    SayPlace('properties-' + Name, Self, Control.PixelBounds.Left + Scaled(8),
      (Control.PixelBounds.Top + Control.PixelBounds.Bottom) div 2);
  end;

var
  Box: TRectangle;
begin
  PrepareToReceive;
  Tell('lock', FLock);
  Tell('autohide', FAutoHide);
  Tell('small', FSmall);
  Tell('edge', FEdge);
  Tell('combine', FCombine);
  Tell('peek', FPeek);
  Tell('all-desktops', FAllDesktops);
  Tell('switcher', FSwitcher);
  Tell('desktops', FDesktopCount);
  Tell('customize', FCustomize);
  Tell('apply', FApply);
  Box := FTabs.TabBounds(1);
  SayPlace('properties-start-page', Self, FTabs.PixelBounds.Left + (Box.Left + Box.Right) div 2,
    FTabs.PixelBounds.Top + (Box.Top + Box.Bottom) div 2);
  FStartMenu.TellPlaces;
end;

procedure ShowTaskbarProperties(OnCustomize: TCustomizeIconsEvent; Page: TPropertiesPage);
var
  Dialog: TPropertiesDialog;
begin
  Dialog := TPropertiesDialog.CreateProperties(OnCustomize);
  try
    Dialog.Load(ReadTaskbarOptions);
    Dialog.FStartMenu.Load;
    Dialog.FTabs.PageIndex := Ord(Page);
    Say('taskbar-properties');
    Dialog.TellPlaces;
    if Dialog.ShowModal = ResultOk then
      Dialog.Keep;
  finally
    Dialog.Free;
  end;
end;

end.
