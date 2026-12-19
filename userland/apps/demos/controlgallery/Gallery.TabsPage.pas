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
  The Tabs page: a tab control with pictures on its tabs and a page
  that cannot be chosen (its tab disabled), its tabs on any side (the
  combo box), and a tab strip - a browser's row of tabs, each with a
  close button, a new-tab button after them, dragged to reorder. The
  options enable or disable them and show or hide the tab control's
  tabs.

  It prints, besides the watched controls' changes:

    tab N                 the tab control's page (from 0)
    strip N               the tab strip's active tab
    strip-new N           a tab was added (the new-tab button)
    strip-close N         a tab's close button
    strip-moved A B       a tab dragged from A to B
}
unit Gallery.TabsPage;

{$mode objfpc}
{$H+}

interface

uses
  Controls.Base,
  Controls.Panels,
  Controls.ComboBox,
  Controls.TabControl,
  Controls.TabStrip,
  Gallery.PageBase;

type
  TTabsPage = class(TGalleryPage)
  private
    FTabs: TTabControl;
    FStrip: TTabStrip;
    FSides: TComboBox;
    FAddedTabs: LongInt;
    procedure BuildTabControl;
    procedure BuildTabStrip;
    procedure BuildOptions;
    procedure TabsChanged(Sender: TControl);
    procedure SideChosen(Sender: TControl);
    procedure ShowTabsChanged(Sender: TControl);
    procedure StripChanged(Sender: TControl);
    procedure StripNewTab(Sender: TControl);
    procedure StripCloseTab(Sender: TControl; Index: LongInt);
    procedure StripTabMoved(Sender: TControl; FromIndex, ToIndex: LongInt);
  protected
    procedure Build; override;
  end;

implementation

uses
  SysUtils,
  Controls.Labels,
  Controls.Toggles,
  Gallery.Artwork;

const
  SideNames: array[TTabSide] of string = ('Top', 'Bottom', 'Left', 'Right');

procedure TTabsPage.Build;
begin
  BuildTabControl;
  BuildTabStrip;
  BuildOptions;
end;

procedure TTabsPage.BuildTabControl;
var
  Page: TControl;
begin
  FTabs := TTabControl.Create(Self);
  FTabs.SetBounds(PageMargin, PageMargin, 330, 160);
  FTabs.Images := Context.Images;
  Page := FTabs.AddPage('&General');
  FTabs.PageImageIndex[0] := PicturePicture;
  AddNote(Page, 'The first page. Ctrl+Tab and Ctrl+Page Down go to the next.', 10, 10, 290, 40);
  AddOption(Page, 'A check box on the page', 10, 56, False, nil);
  Page := FTabs.AddPage('&Advanced');
  FTabs.PageImageIndex[1] := ZoomPicture;
  AddNote(Page, 'The second page.', 10, 10, 290, 20);
  Page := FTabs.AddPage('Off');
  Page.Enabled := False;
  Page := FTabs.AddPage('&Last');
  AddNote(Page, 'The third tab is disabled: the keys skip it.', 10, 10, 290, 40);
  FTabs.OnChange := @TabsChanged;
  FTabs.Hint := 'A tab control: a page for each tab';
  AddToEnabled(FTabs);
end;

procedure TTabsPage.BuildTabStrip;
begin
  AddCaption(Self, 'A tab strip (close buttons, a new-tab button, drag to reorder):', PageMargin, 176, 524);
  FStrip := TTabStrip.Create(Self);
  { Placed on the page, not docked along its top as a browser's is. }
  FStrip.Align := AlignNone;
  FStrip.SetBounds(PageMargin, 194, 524, 32);
  FStrip.Images := Context.Images;
  FStrip.AddTab('Start page', PicturePicture);
  FStrip.AddTab('Notes');
  FStrip.AddTab('Pictures', ZoomPicture);
  FStrip.TabHint[1] := 'notes.txt'#10'In the home folder';
  FStrip.ActiveIndex := 0;
  FStrip.OnChange := @StripChanged;
  FStrip.OnNewTab := @StripNewTab;
  FStrip.OnCloseTab := @StripCloseTab;
  FStrip.OnTabMoved := @StripTabMoved;
  AddSubject(FStrip, 'tab strip');
end;

procedure TTabsPage.BuildOptions;
var
  Group: TGroupBox;
  Side: TTabSide;
begin
  Group := AddSection('Properties', 348, PageMargin, 184, 160);
  AddEnabledOption(Group, 10, 22);
  AddOption(Group, '&Tabs shown', 10, 46, True, @ShowTabsChanged);
  AddCaption(Group, 'Tabs &on the:', 10, 74, 160);
  FSides := TComboBox.Create(Group);
  FSides.SetBounds(10, 92, 120, 22);
  for Side := Low(TTabSide) to High(TTabSide) do
    FSides.Items.Add(SideNames[Side]);
  FSides.ItemIndex := 0;
  FSides.OnChange := @SideChosen;
end;

procedure TTabsPage.TabsChanged(Sender: TControl);
begin
  Log('tab ' + IntToStr(FTabs.PageIndex));
end;

procedure TTabsPage.SideChosen(Sender: TControl);
begin
  FTabs.TabSide := TTabSide(FSides.ItemIndex);
  Log('tab-side ' + SideNames[FTabs.TabSide]);
end;

procedure TTabsPage.ShowTabsChanged(Sender: TControl);
begin
  FTabs.ShowTabs := TCheckBox(Sender).Checked;
end;

procedure TTabsPage.StripChanged(Sender: TControl);
begin
  Log('strip ' + IntToStr(FStrip.ActiveIndex));
end;

procedure TTabsPage.StripNewTab(Sender: TControl);
begin
  Inc(FAddedTabs);
  FStrip.ActiveIndex := FStrip.AddTab('New tab ' + IntToStr(FAddedTabs));
  Log('strip-new ' + IntToStr(FStrip.TabCount - 1));
end;

procedure TTabsPage.StripCloseTab(Sender: TControl; Index: LongInt);
begin
  Log('strip-close ' + IntToStr(Index));
  if FStrip.TabCount > 1 then
    FStrip.DeleteTab(Index);
end;

procedure TTabsPage.StripTabMoved(Sender: TControl; FromIndex, ToIndex: LongInt);
begin
  Log(Format('strip-moved %d %d', [FromIndex, ToIndex]));
end;

end.
