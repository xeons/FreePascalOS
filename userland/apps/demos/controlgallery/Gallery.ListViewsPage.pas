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
  The List views page: a list view of three files in its four views
  (the buttons choose one), its columns sorted by a click on their
  header (sizes as numbers), several rows chosen at once, a name
  renamed in place (F2), and a second list view whose ten thousand rows
  the program makes only as they are shown (a virtual list). The
  options show grid lines, check boxes, the header and icons in
  details, and enable or disable the first list.

  It prints, besides the watched lists' changes:

    row TEXT              the first list's focused row
    selected A,B          its chosen rows' names, in order
    column N              a header was clicked (N from 0)
    order A,B,C           the rows' names in order after it
    view N                the view chosen (0 details to 3 large icons)
    item-checked TEXT 0|1 a row's check box was toggled
    renamed OLD NEW       a name renamed in place
    place NAME X Y        details-row-1..3, details-header-1 and 2,
                          large-icons (the button), details-icon-1 (the
                          first item's icon, after a view is chosen)
}
unit Gallery.ListViewsPage;

{$mode objfpc}
{$H+}

interface

uses
  Controls.Base,
  Controls.Panels,
  Controls.Buttons,
  Controls.ListItems,
  Controls.ListViewBase,
  Controls.ListView,
  Gallery.PageBase;

type
  TListViewsPage = class(TGalleryPage)
  private
    FDetails: TListView;
    FVirtual: TListView;
    FLargeIconsButton: TButton;
    procedure BuildDetails;
    procedure BuildViewButtons;
    procedure BuildVirtual;
    procedure BuildOptions;
    function DetailsTexts(SelectedOnly: Boolean): string;
    procedure DetailsChanged(Sender: TControl);
    procedure ColumnClicked(Sender: TListView; Column: LongInt);
    procedure ViewClicked(Sender: TControl);
    procedure ItemChecked(Sender: TListViewBase; Index: LongInt);
    procedure ItemEdited(Sender: TListView; Index: LongInt; const NewCaption: string; var Accept: Boolean);
    procedure RenameClicked(Sender: TControl);
    procedure RequestItem(Sender: TListViewBase; Index: LongInt; Item: TListItem);
    procedure GridChanged(Sender: TControl);
    procedure CheckboxesChanged(Sender: TControl);
    procedure HeaderChanged(Sender: TControl);
    procedure IconsChanged(Sender: TControl);
  protected
    procedure Build; override;
  public
    procedure TellPlaces; override;
  end;

implementation

uses
  SysUtils,
  Drawing.Rectangles,
  Windowing.Connection,
  Controls.Text,
  Controls.Icons,
  Controls.Toggles;

const
  ViewCaptions: array[TListViewMode] of string = ('&Details', 'L&ist', 'S&mall', '&Large');
  ButtonLeft = 376;

procedure TListViewsPage.Build;
begin
  BuildDetails;
  BuildViewButtons;
  BuildVirtual;
  BuildOptions;
end;

procedure TListViewsPage.BuildDetails;
begin
  FDetails := TListView.Create(Self);
  FDetails.SetBounds(PageMargin, PageMargin, 360, 150);
  FDetails.AddColumn('Name', 120);
  FDetails.AddColumn('Size', 70);
  FDetails.AddColumn('Kind', 100);
  FDetails.AddRow(['notes.txt', '2 KiB', 'Text']);
  FDetails.AddRow(['picture.bmp', '300 KiB', 'Picture']);
  FDetails.AddRow(['gallery', '40 KiB', 'Program']);
  FDetails.Items[0].IconKind := StockIconDocument;
  FDetails.Items[1].IconKind := StockIconFile;
  FDetails.Items[1].Overlay := OverlayLink;
  FDetails.Items[2].IconKind := StockIconProgram;
  FDetails.MultiSelect := True;
  FDetails.SortOnHeaderClick := True;
  FDetails.ColumnNumeric[1] := True;
  FDetails.ColumnAlignment[1] := AlignTextRight;
  FDetails.OnColumnClick := @ColumnClicked;
  FDetails.OnChange := @DetailsChanged;
  FDetails.OnItemChecked := @ItemChecked;
  FDetails.OnEdited := @ItemEdited;
  FDetails.Hint := 'A list view: a click on a header sorts, F2 renames';
  WatchFocus(FDetails, 'details list');
  AddToEnabled(FDetails);
end;

procedure TListViewsPage.BuildViewButtons;
var
  Mode: TListViewMode;
  Button: TButton;
begin
  for Mode := Low(TListViewMode) to High(TListViewMode) do
  begin
    Button := AddCommand(Self, ViewCaptions[Mode], ButtonLeft, PageMargin + Ord(Mode) * 28, 74, @ViewClicked);
    Button.Tag := Ord(Mode);
    AddToEnabled(Button);
    if Mode = ViewLargeIcons then
      FLargeIconsButton := Button;
  end;
  AddToEnabled(AddCommand(Self, '&Rename', ButtonLeft, PageMargin + 4 * 28, 74, @RenameClicked));
end;

procedure TListViewsPage.BuildVirtual;
begin
  AddCaption(Self, 'Ten thousand rows, made as they show:', PageMargin, 166, 360);
  FVirtual := TListView.Create(Self);
  FVirtual.SetBounds(PageMargin, 184, 360, 96);
  FVirtual.AddColumn('Row', 100);
  FVirtual.AddColumn('Square', 120);
  FVirtual.ColumnAlignment[1] := AlignTextRight;
  FVirtual.OnRequestItem := @RequestItem;
  FVirtual.OwnerData := True;
  FVirtual.VirtualCount := 10000;
  FVirtual.GridLines := True;
  FVirtual.Hint := 'A virtual list: the program fills each row when it is first shown';
  AddSubject(FVirtual, 'virtual list');
end;

procedure TListViewsPage.BuildOptions;
var
  Group: TGroupBox;
begin
  Group := AddSection('Properties', 456, PageMargin, 80, 272);
  AddEnabledOption(Group, 8, 22);
  AddOption(Group, '&Grid', 8, 46, False, @GridChanged).Hint := 'Lines between the rows and columns';
  AddOption(Group, 'C&hecks', 8, 70, False, @CheckboxesChanged).Hint := 'A check box before each item';
  AddOption(Group, 'H&eader', 8, 94, True, @HeaderChanged).Hint := 'The column headers show';
  AddOption(Group, 'Ic&ons', 8, 118, False, @IconsChanged).Hint := 'Icons in the details view';
end;

{ The first column, every item or the chosen ones, in order, with
  commas between. }
function TListViewsPage.DetailsTexts(SelectedOnly: Boolean): string;
var
  Row: LongInt;
begin
  Result := '';
  for Row := 0 to FDetails.RowCount - 1 do
    if not SelectedOnly or FDetails.Selected[Row] then
    begin
      if Result <> '' then
        Result := Result + ',';
      Result := Result + FDetails.Cells[Row, 0];
    end;
end;

procedure TListViewsPage.DetailsChanged(Sender: TControl);
begin
  if FDetails.ItemIndex >= 0 then
    Log('row ' + FDetails.Cells[FDetails.ItemIndex, 0]);
  Log('selected ' + DetailsTexts(True));
end;

procedure TListViewsPage.ColumnClicked(Sender: TListView; Column: LongInt);
begin
  Log('column ' + IntToStr(Column));
  Log('order ' + DetailsTexts(False));
end;

procedure TListViewsPage.ViewClicked(Sender: TControl);
var
  Icon: TRectangle;
begin
  FDetails.ViewMode := TListViewMode(Sender.Tag);
  Log('view ' + IntToStr(Sender.Tag));
  { Where the first item's icon is now, to look at. }
  Icon := FDetails.IconBounds(0);
  if not RectangleIsEmpty(Icon) then
    TellPlace('details-icon-1', FDetails, (Icon.Left + Icon.Right) div 2, (Icon.Top + Icon.Bottom) div 2);
end;

procedure TListViewsPage.ItemChecked(Sender: TListViewBase; Index: LongInt);
begin
  Log(Format('item-checked %s %d', [FDetails.Cells[Index, 0], Ord(FDetails.Items[Index].Checked)]));
end;

procedure TListViewsPage.ItemEdited(Sender: TListView; Index: LongInt; const NewCaption: string;
  var Accept: Boolean);
begin
  Accept := Trim(NewCaption) <> '';
  if Accept then
    Log('renamed ' + FDetails.Cells[Index, 0] + ' ' + NewCaption)
  else
    Log('rename refused');
end;

procedure TListViewsPage.RenameClicked(Sender: TControl);
begin
  if FDetails.ItemIndex < 0 then
    FDetails.ItemIndex := 0;
  FDetails.SetFocus;
  FDetails.EditItem(FDetails.ItemIndex);
end;

procedure TListViewsPage.RequestItem(Sender: TListViewBase; Index: LongInt; Item: TListItem);
begin
  Item.Cells[0] := 'Row ' + IntToStr(Index + 1);
  Item.Cells[1] := IntToStr(Int64(Index + 1) * (Index + 1));
end;

procedure TListViewsPage.GridChanged(Sender: TControl);
begin
  FDetails.GridLines := TCheckBox(Sender).Checked;
end;

procedure TListViewsPage.CheckboxesChanged(Sender: TControl);
begin
  FDetails.Checkboxes := TCheckBox(Sender).Checked;
end;

procedure TListViewsPage.HeaderChanged(Sender: TControl);
begin
  FDetails.ShowColumnHeaders := TCheckBox(Sender).Checked;
end;

procedure TListViewsPage.IconsChanged(Sender: TControl);
begin
  FDetails.IconsInDetails := TCheckBox(Sender).Checked;
end;

procedure TListViewsPage.TellPlaces;
begin
  TellPlace('details-row-1', FDetails, Scaled(40), FDetails.RowMiddle(0));
  TellPlace('details-row-2', FDetails, Scaled(40), FDetails.RowMiddle(1));
  TellPlace('details-row-3', FDetails, Scaled(40), FDetails.RowMiddle(2));
  TellPlace('details-header-1', FDetails, Scaled(20), FDetails.HeaderMiddle);
  TellPlace('details-header-2', FDetails, Scaled(140), FDetails.HeaderMiddle);
  TellMiddle('large-icons', FLargeIconsButton);
end;

end.
