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
  Finding one's way round the gallery: the categories in a tree down
  the left (Gallery.Catalog), each category a tab control of its pages
  in the area beside it. Only the chosen category's tab control shows;
  a page is built the first time it is shown.

  Showing a page logs "page ID", tells where its controls are (and the
  categories' and its tabs' places: nav-CATEGORY, tab-PAGE) and tells
  the window (OnPageChanged).
}
unit Gallery.Navigator;

{$mode objfpc}
{$H+}

interface

uses
  Controls.Base,
  Controls.TreeView,
  Controls.TabControl,
  Controls.ImageList,
  Gallery.PageBase,
  Gallery.Catalog;

type
  TGalleryNavigator = class
  private
    FContext: TGalleryContext;
    FTree: TTreeView;
    FCatalog: TCatalogCategories;
    FTabs: array of TTabControl;
    FPages: array of array of TGalleryPage;
    FCategoryIndex: LongInt;
    FPageIndex: LongInt;
    FShown: TGalleryPage;
    FChanging: Boolean;
    FOnPageChanged: TControlEvent;
    procedure TreeChanged(Sender: TControl);
    procedure TabsChanged(Sender: TControl);
    procedure BuildTree(Area: TControl; Images: TImageList);
    procedure BuildTabs(PageArea: TControl);
    function PageOf(CategoryIndex, PageIndex: LongInt): TGalleryPage;
    procedure TellCategoryPlaces;
  public
    { The tree in NavigationArea, the categories' tab controls in
      PageArea; the first page shown. }
    constructor Create(AContext: TGalleryContext; NavigationArea, PageArea: TControl);
    procedure ShowPage(CategoryIndex, PageIndex: LongInt);
    { False if no page has that id. }
    function ShowPageById(const Id: string): Boolean;
    { The tree's rows, the shown category's tabs and the shown page's
      controls; from now on each page shown tells its own. }
    procedure TellPlaces;
    function CurrentPage: TGalleryPage;
    { "Category > Page". }
    function CurrentTitle: string;
    function CurrentPageId: string;
    property Tree: TTreeView read FTree;
    property OnPageChanged: TControlEvent read FOnPageChanged write FOnPageChanged;
  end;

implementation

uses
  SysUtils,
  Drawing.Rectangles,
  Controls.IconTheme,
  Windowing.Connection;

constructor TGalleryNavigator.Create(AContext: TGalleryContext; NavigationArea, PageArea: TControl);
begin
  inherited Create;
  FContext := AContext;
  FCatalog := GalleryCatalog;
  FCategoryIndex := -1;
  FPageIndex := -1;
  BuildTree(NavigationArea, AContext.Images);
  BuildTabs(PageArea);
  ShowPage(0, 0);
end;

procedure TGalleryNavigator.BuildTree(Area: TControl; Images: TImageList);
var
  Index: LongInt;
  Node: TTreeNode;
begin
  FTree := TTreeView.Create(Area);
  FTree.Align := AlignClient;
  FTree.ShowLines := False;
  FTree.Images := Images;
  FTree.Hint := 'The kinds of controls: pick one to see its pages';
  for Index := 0 to High(FCatalog) do
  begin
    Node := FTree.AddRoot(FCatalog[Index].Caption);
    Node.ImageIndex := AddThemeIcon(Images, FCatalog[Index].Icon);
    Node.Data := Pointer(PtrUInt(Index));
  end;
  FTree.OnChange := @TreeChanged;
end;

procedure TGalleryNavigator.BuildTabs(PageArea: TControl);
var
  Category: LongInt;
  Page: LongInt;
  Tabs: TTabControl;
begin
  SetLength(FTabs, Length(FCatalog));
  SetLength(FPages, Length(FCatalog));
  for Category := 0 to High(FCatalog) do
  begin
    Tabs := TTabControl.Create(PageArea);
    Tabs.Align := AlignClient;
    Tabs.Visible := False;
    for Page := 0 to High(FCatalog[Category].Pages) do
      Tabs.AddPage(FCatalog[Category].Pages[Page].Caption);
    Tabs.OnChange := @TabsChanged;
    FTabs[Category] := Tabs;
    SetLength(FPages[Category], Length(FCatalog[Category].Pages));
  end;
end;

function TGalleryNavigator.PageOf(CategoryIndex, PageIndex: LongInt): TGalleryPage;
begin
  Result := FPages[CategoryIndex][PageIndex];
  if Result = nil then
  begin
    Result := FCatalog[CategoryIndex].Pages[PageIndex].PageClass.CreatePage(
      FTabs[CategoryIndex].Pages[PageIndex], FContext);
    FPages[CategoryIndex][PageIndex] := Result;
  end;
end;

procedure TGalleryNavigator.ShowPage(CategoryIndex, PageIndex: LongInt);
var
  Page: TGalleryPage;
begin
  if (CategoryIndex = FCategoryIndex) and (PageIndex = FPageIndex) then
    Exit;
  FChanging := True;
  try
    if FShown <> nil then
      FShown.PageHidden;
    if CategoryIndex <> FCategoryIndex then
    begin
      if FCategoryIndex >= 0 then
        FTabs[FCategoryIndex].Visible := False;
      FTabs[CategoryIndex].Visible := True;
      FTree.Selected := FTree.VisibleNode(CategoryIndex);
    end;
    FCategoryIndex := CategoryIndex;
    FPageIndex := PageIndex;
    Page := PageOf(CategoryIndex, PageIndex);
    FTabs[CategoryIndex].PageIndex := PageIndex;
    FShown := Page;
  finally
    FChanging := False;
  end;
  FContext.Say('page ' + CurrentPageId);
  if Assigned(FOnPageChanged) then
    FOnPageChanged(Page);
  if FContext.TellsPlaces then
    TellCategoryPlaces;
  Page.PageShown;
end;

function TGalleryNavigator.ShowPageById(const Id: string): Boolean;
var
  Category: LongInt;
  Page: LongInt;
begin
  for Category := 0 to High(FCatalog) do
    for Page := 0 to High(FCatalog[Category].Pages) do
      if FCatalog[Category].Pages[Page].Id = Id then
      begin
        ShowPage(Category, Page);
        Exit(True);
      end;
  Result := False;
end;

procedure TGalleryNavigator.TreeChanged(Sender: TControl);
var
  Category: LongInt;
begin
  if FChanging or (FTree.Selected = nil) then
    Exit;
  Category := LongInt(PtrUInt(FTree.Selected.Data));
  if Category <> FCategoryIndex then
    ShowPage(Category, FTabs[Category].PageIndex);
end;

procedure TGalleryNavigator.TabsChanged(Sender: TControl);
begin
  if FChanging or (FCategoryIndex < 0) or (Sender <> FTabs[FCategoryIndex]) then
    Exit;
  ShowPage(FCategoryIndex, FTabs[FCategoryIndex].PageIndex);
end;

procedure TGalleryNavigator.TellCategoryPlaces;
var
  Index: LongInt;
  Node: TTreeNode;
  Tabs: TTabControl;
  Tab: TRectangle;
begin
  for Index := 0 to FTree.VisibleCount - 1 do
  begin
    Node := FTree.VisibleNode(Index);
    FContext.TellPlace('nav-' + FCatalog[LongInt(PtrUInt(Node.Data))].Id, FTree,
      FTree.NodeTextLeft(Node) + Scaled(12), FTree.RowMiddle(Index));
  end;
  Tabs := FTabs[FCategoryIndex];
  for Index := 0 to Tabs.PageCount - 1 do
  begin
    Tab := Tabs.TabBounds(Index);
    FContext.TellPlace('tab-' + FCatalog[FCategoryIndex].Pages[Index].Id, Tabs, (Tab.Left + Tab.Right) div 2,
      (Tab.Top + Tab.Bottom) div 2);
  end;
end;

procedure TGalleryNavigator.TellPlaces;
begin
  FContext.TellsPlaces := True;
  TellCategoryPlaces;
  if FShown <> nil then
    FShown.TellPlaces;
end;

function TGalleryNavigator.CurrentPage: TGalleryPage;
begin
  Result := FShown;
end;

function TGalleryNavigator.CurrentTitle: string;
begin
  Result := FCatalog[FCategoryIndex].Caption + ' > ' + FCatalog[FCategoryIndex].Pages[FPageIndex].Caption;
end;

function TGalleryNavigator.CurrentPageId: string;
begin
  Result := FCatalog[FCategoryIndex].Pages[FPageIndex].Id;
end;

end.
