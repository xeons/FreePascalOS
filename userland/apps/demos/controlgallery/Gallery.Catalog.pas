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
  The gallery's pages, by category: each with an id (what the command
  line, the checklist and the place lines name it by), a caption and
  its class.
}
unit Gallery.Catalog;

{$mode objfpc}
{$H+}

interface

uses
  Gallery.PageBase;

type
  TCatalogPage = record
    Id: string;
    Caption: string;
    PageClass: TGalleryPageClass;
  end;

  TCatalogCategory = record
    Id: string;
    Caption: string;
    { The icon theme's name for its picture in the tree. }
    Icon: string;
    Pages: array of TCatalogPage;
  end;

  TCatalogCategories = array of TCatalogCategory;

function GalleryCatalog: TCatalogCategories;

implementation

uses
  Gallery.FormPage,
  Gallery.ChecklistPage,
  Gallery.ButtonsPage,
  Gallery.TogglesPage,
  Gallery.EditBoxesPage,
  Gallery.TextPage,
  Gallery.ListBoxesPage,
  Gallery.TreesPage,
  Gallery.ListViewsPage,
  Gallery.ItemViewsPage,
  Gallery.RangesPage,
  Gallery.DatesPage,
  Gallery.PanelsPage,
  Gallery.LayoutPage,
  Gallery.TabsPage,
  Gallery.ChildWindowsPage,
  Gallery.MenusPage,
  Gallery.ToolbarsPage,
  Gallery.PicturesPage,
  Gallery.ChartsPage,
  Gallery.ColorsPage,
  Gallery.FileDialogsPage,
  Gallery.CommonDialogsPage,
  Gallery.MessagesPage;

function Entry(const Id, Caption: string; PageClass: TGalleryPageClass): TCatalogPage;
begin
  Result.Id := Id;
  Result.Caption := Caption;
  Result.PageClass := PageClass;
end;

procedure AddCategory(var Categories: TCatalogCategories; const Id, Caption, Icon: string;
  const Pages: array of TCatalogPage);
var
  Index: LongInt;
  Last: LongInt;
begin
  Last := Length(Categories);
  SetLength(Categories, Last + 1);
  Categories[Last].Id := Id;
  Categories[Last].Caption := Caption;
  Categories[Last].Icon := Icon;
  SetLength(Categories[Last].Pages, Length(Pages));
  for Index := 0 to High(Pages) do
    Categories[Last].Pages[Index] := Pages[Index];
end;

function GalleryCatalog: TCatalogCategories;
begin
  Result := nil;
  AddCategory(Result, 'overview', 'Overview', 'app-components',
    [Entry('form', 'Form', TFormPage), Entry('checklist', 'Checklist', TChecklistPage)]);
  AddCategory(Result, 'buttons', 'Buttons', 'action-options',
    [Entry('buttons', 'Buttons', TButtonsPage), Entry('toggles', 'Check boxes and radio buttons', TTogglesPage)]);
  AddCategory(Result, 'text', 'Text', 'file-text',
    [Entry('editboxes', 'Edit boxes', TEditBoxesPage), Entry('text', 'Multi-line text', TTextPage)]);
  AddCategory(Result, 'lists', 'Lists and trees', 'action-view',
    [Entry('listboxes', 'List boxes', TListBoxesPage), Entry('trees', 'Trees and paths', TTreesPage),
     Entry('listviews', 'List views', TListViewsPage), Entry('itemviews', 'Item views', TItemViewsPage)]);
  AddCategory(Result, 'ranges', 'Ranges and dates', 'action-sort',
    [Entry('ranges', 'Sliders and progress', TRangesPage), Entry('dates', 'Dates and times', TDatesPage)]);
  AddCategory(Result, 'containers', 'Containers', 'folder',
    [Entry('panels', 'Panels and groups', TPanelsPage), Entry('layout', 'Layout', TLayoutPage),
     Entry('tabs', 'Tabs', TTabsPage), Entry('childwindows', 'Child windows', TChildWindowsPage)]);
  AddCategory(Result, 'bars', 'Menus and bars', 'action-more',
    [Entry('menus', 'Menus', TMenusPage), Entry('toolbars', 'Toolbars and status bars', TToolbarsPage)]);
  AddCategory(Result, 'pictures', 'Pictures', 'file-image',
    [Entry('pictures', 'Pictures', TPicturesPage), Entry('charts', 'Charts', TChartsPage),
     Entry('colors', 'Colours and fonts', TColorsPage)]);
  AddCategory(Result, 'dialogs', 'Dialogs', 'app-dialogs',
    [Entry('filedialogs', 'File dialogs', TFileDialogsPage), Entry('commondialogs', 'Common dialogs',
     TCommonDialogsPage), Entry('messages', 'Messages and progress', TMessagesPage)]);
end;

end.
