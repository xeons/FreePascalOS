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
  The Item views page: the file manager's parts. A places bar (the
  file dialogs' column of shortcuts), an item view of a few items in
  any of its eight views (chosen in the combo box), gathered in groups
  or not, with check boxes, compact or not, a disk's meter on one and
  a dimmed one; and a preview pane showing the chosen item: a text
  file's text, the gallery's picture, or a summary for the others.

  It prints, besides the watched views' changes:

    place-chosen NAME     a places bar button
    item TEXT             the item view's focused item
    item-view MODE        the view chosen (0 extra large icons to 7
                          content)
    opened TEXT           an item double-clicked
    preview PATH 0|1      the preview pane was given a file (1: shown)
}
unit Gallery.ItemViewsPage;

{$mode objfpc}
{$H+}

interface

uses
  Controls.Base,
  Controls.Panels,
  Controls.ComboBox,
  Controls.FileDialogPlaces,
  Controls.PlacesBar,
  Controls.ItemViewLayout,
  Controls.ItemViewItems,
  Controls.ItemView,
  Controls.PreviewHost,
  Gallery.PageBase;

type
  TItemViewsPage = class(TGalleryPage)
  private
    FPlaces: TPlacesBar;
    FItems: TItemView;
    FModes: TComboBox;
    FPreview: TPreviewHost;
    FSamplePath: string;
    procedure BuildItems;
    procedure BuildOptions;
    procedure ShowPreview;
    procedure PlaceChosen(Sender: TControl; const Place: TDialogPlace);
    procedure ItemsChanged(Sender: TControl);
    procedure ItemOpened(Sender: TControl);
    procedure ModeChosen(Sender: TControl);
    procedure GroupsChanged(Sender: TControl);
    procedure CheckBoxesChanged(Sender: TControl);
    procedure CompactChanged(Sender: TControl);
  protected
    procedure Build; override;
  end;

implementation

uses
  Classes,
  SysUtils,
  Controls.Icons,
  Controls.Toggles,
  Gallery.Artwork;

const
  ModeNames: array[TItemViewMode] of string = ('Extra large icons', 'Large icons', 'Medium icons', 'Small icons',
    'List', 'Details', 'Tiles', 'Content');
  SampleFileName = '/tmp/controlgallery-notes.txt';
  SampleText = 'Notes'#10'A text file the preview pane shows, read-only, without opening it in a program.'#10;

  { The items' paths ('' for a summary). }
  ItemPaths: array[0..4] of string = ('', '', SampleFileName, AnimationFileName, '');

procedure TItemViewsPage.Build;
var
  Notes: TStringList;
begin
  { A file to preview. }
  Notes := TStringList.Create;
  try
    Notes.Text := SampleText;
    try
      Notes.SaveToFile(SampleFileName);
      FSamplePath := SampleFileName;
    except
      on E: Exception do
        Log('no sample file: ' + E.Message);
    end;
  finally
    Notes.Free;
  end;
  if not FileExists(AnimationFileName) then
    WriteGalleryAnimation;
  FPlaces := TPlacesBar.Create(Self);
  FPlaces.SetBounds(PageMargin, PageMargin, PlacesBarWidth, 5 * PlacesButtonHeight + 4);
  FPlaces.OnPlaceChosen := @PlaceChosen;
  FPlaces.Hint := 'A places bar: the file dialogs'' shortcuts';
  AddToEnabled(FPlaces);
  BuildItems;
  BuildOptions;
  FPreview := TPreviewHost.Create(Self);
  FPreview.SetBounds(372, PageMargin, 160, 196);
  FPreview.Hint := 'A preview pane: what the chosen item holds';
  ShowPreview;
end;

procedure TItemViewsPage.BuildItems;
var
  Item: TItemViewItem;
begin
  FItems := TItemView.Create(Self);
  FItems.SetBounds(100, PageMargin, 264, 196);
  FItems.AddColumn('Name', 120);
  FItems.AddColumn('Kind', 90);
  FItems.SetGroups(['Places', 'Files']);
  Item := FItems.AddItem('System disk');
  Item.Cells[1] := 'Disk';
  Item.IconKind := StockIconFixedDisk;
  Item.Meter := 620;
  Item.Group := 0;
  Item := FItems.AddItem('Documents');
  Item.Cells[1] := 'Folder';
  Item.IconKind := StockIconFolder;
  Item.Group := 0;
  Item := FItems.AddItem('notes.txt');
  Item.Cells[1] := 'Text';
  Item.IconKind := StockIconDocument;
  Item.Group := 1;
  Item := FItems.AddItem('picture.png');
  Item.Cells[1] := 'Picture';
  Item.IconKind := StockIconFile;
  Item.Overlay := OverlaySynced;
  Item.Group := 1;
  Item := FItems.AddItem('hidden');
  Item.Cells[1] := 'Hidden folder';
  Item.IconKind := StockIconFolder;
  Item.Dimmed := True;
  Item.Group := 1;
  FItems.Mode := ItemViewTiles;
  FItems.MultiSelect := True;
  FItems.EmptyText := 'Nothing here';
  FItems.ItemIndex := 2;
  FItems.OnChange := @ItemsChanged;
  FItems.OnActivate := @ItemOpened;
  FItems.Hint := 'An item view: the file manager''s view of files';
  WatchFocus(FItems, 'item view');
  AddToEnabled(FItems);
end;

procedure TItemViewsPage.BuildOptions;
var
  Mode: TItemViewMode;
begin
  AddCaption(Self, '&View:', 100, 214, 40);
  FModes := TComboBox.Create(Self);
  FModes.SetBounds(144, 210, 140, 22);
  for Mode := Low(TItemViewMode) to High(TItemViewMode) do
    FModes.Items.Add(ModeNames[Mode]);
  FModes.ItemIndex := Ord(FItems.Mode);
  FModes.OnChange := @ModeChosen;
  AddToEnabled(FModes);
  AddEnabledOption(Self, 292, 212);
  AddOption(Self, '&Groups', 100, 238, True, @GroupsChanged);
  AddOption(Self, 'C&heck boxes', 180, 238, False, @CheckBoxesChanged);
  AddOption(Self, 'Co&mpact', 292, 238, False, @CompactChanged);
end;

procedure TItemViewsPage.ShowPreview;
var
  Index: LongInt;
  Summary: TPreviewSummary;
  Item: TItemViewItem;
  Shown: Boolean;
begin
  Index := FItems.ItemIndex;
  if Index < 0 then
  begin
    FPreview.ShowMessage('Select an item to preview.');
    Exit;
  end;
  Item := FItems[Index];
  if ItemPaths[Index] <> '' then
  begin
    Shown := FPreview.ShowFile(ItemPaths[Index]);
    Log(Format('preview %s %d', [ItemPaths[Index], Ord(Shown)]));
    Exit;
  end;
  Summary := TPreviewSummary.Create(nil);
  Summary.SetTitle(Item.Caption, '', Item.IconKind);
  Summary.AddLine('Kind', Item.Cells[1]);
  if Item.Meter >= 0 then
    Summary.AddLine('Used', IntToStr(Item.Meter div 10) + '%');
  FPreview.ShowControl(Summary);
end;

procedure TItemViewsPage.PlaceChosen(Sender: TControl; const Place: TDialogPlace);
begin
  FPlaces.ShowPlace(Place);
  Log('place-chosen ' + PlaceCaption(Place));
end;

procedure TItemViewsPage.ItemsChanged(Sender: TControl);
begin
  if FItems.ItemIndex >= 0 then
    Log('item ' + FItems[FItems.ItemIndex].Caption);
  ShowPreview;
end;

procedure TItemViewsPage.ItemOpened(Sender: TControl);
begin
  if FItems.ItemIndex >= 0 then
    Log('opened ' + FItems[FItems.ItemIndex].Caption);
end;

procedure TItemViewsPage.ModeChosen(Sender: TControl);
begin
  FItems.Mode := TItemViewMode(FModes.ItemIndex);
  Log('item-view ' + IntToStr(FModes.ItemIndex));
end;

procedure TItemViewsPage.GroupsChanged(Sender: TControl);
begin
  if TCheckBox(Sender).Checked then
    FItems.SetGroups(['Places', 'Files'])
  else
    FItems.ClearGroups;
end;

procedure TItemViewsPage.CheckBoxesChanged(Sender: TControl);
begin
  FItems.ShowCheckBoxes := TCheckBox(Sender).Checked;
end;

procedure TItemViewsPage.CompactChanged(Sender: TControl);
begin
  FItems.Compact := TCheckBox(Sender).Checked;
end;

end.
