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
  Where the common dialogs' controls are, as "place NAME X Y" lines
  (screen pixels) for the tests to click: each method is a dialog's
  OnShowing (or the file dialogs' OnFolderShown) handler.

    file dialogs          file-NAME (each item whose name shows whole
                          and has no space), dialog-back, dialog-up,
                          dialog-new-folder, dialog-view, dialog-name,
                          place-NAME (the places bar), file-ok,
                          dialog-client (the client area's top left),
                          and "look-in TEXT"; when another program
                          changes the folder, "folder changed" and a
                          "row NAME" line for each item
    colour dialog         color-N (the basic colours), color-define,
                          color-custom-0, color-ok
    font dialog           size-N and style-NAME (the rows that show),
                          font-ok
    page setup            page-landscape, page-top-margin, page-ok
    print                 print-pages, print-pages-edit, print-copies,
                          print-ok
    folder browser        node-NAME (the nodes that show), browse-ok,
                          browse-new-folder
}
unit Gallery.DialogPlaces;

{$mode objfpc}
{$H+}

interface

uses
  Controls.CommonDialogs;

type
  TDialogPlaces = class
  public
    procedure FileFolderShown(Dialog: TCommonDialog);
    procedure FileFolderChanged(Dialog: TCommonDialog);
    procedure ColorDialogShowing(Dialog: TCommonDialog);
    procedure FontDialogShowing(Dialog: TCommonDialog);
    procedure PageSetupShowing(Dialog: TCommonDialog);
    procedure PrintShowing(Dialog: TCommonDialog);
    procedure FolderBrowserShowing(Dialog: TCommonDialog);
  end;

implementation

uses
  SysUtils,
  Drawing.Rectangles,
  Windowing.Connection,
  Controls.Base,
  Controls.ListBox,
  Controls.ItemView,
  Controls.ItemViewItems,
  Controls.TreeView,
  Controls.FileDialogFrame,
  Controls.FileDialog,
  Controls.FolderBrowser,
  Controls.ColorDialog,
  Controls.FontDialog,
  Configuration.PageSetup,
  Controls.PageSetupDialog,
  Controls.PrintDialog,
  Gallery.Output;

procedure TDialogPlaces.FileFolderShown(Dialog: TCommonDialog);
var
  FileDialog: TFileDialog;
  List: TItemView;
  Index: LongInt;
  Name: string;
  Box: TRectangle;
begin
  { Every item whose name shows whole in the list (names with spaces
    cannot be told apart in a place line, so they are left out), the
    toolbar, the places bar, the name box and OK. }
  FileDialog := TFileDialog(Dialog);
  List := FileDialog.FileList;
  for Index := 0 to List.Count - 1 do
  begin
    Name := List[Index].Caption;
    Box := List.NameBounds(Index);
    if (Box.Left < 0) or (Box.Top < 0) or (Box.Right > RectangleWidth(List.PixelBounds)) or
       (Box.Bottom > RectangleHeight(List.PixelBounds)) then
      Continue;
    if Pos(' ', Name) = 0 then
      TellPlace(Dialog, 'file-' + Name, List, Box.Left + Scaled(12), (Box.Top + Box.Bottom) div 2);
  end;
  TellMiddle(Dialog, 'dialog-back', FileDialog.BackButton);
  TellMiddle(Dialog, 'dialog-up', FileDialog.UpButton);
  TellMiddle(Dialog, 'dialog-new-folder', FileDialog.NewFolderButton);
  TellMiddle(Dialog, 'dialog-view', FileDialog.ViewButton);
  TellMiddle(Dialog, 'dialog-name', FileDialog.NameBox);
  for Index := 0 to FileDialog.PlacesBar.ButtonCount - 1 do
    TellMiddle(Dialog, 'place-' + FileDialog.PlacesBar.Button(Index).Text, FileDialog.PlacesBar.Button(Index));
  Say('look-in ' + FileDialog.LookInBox.Text);
  TellMiddle(Dialog, 'file-ok', Dialog.OkButton);
  TellPlace(Dialog, 'dialog-client', Dialog.Root, 0, 0);
end;

{ The list was read again (another program changed the folder): every
  item it has now. }
procedure TDialogPlaces.FileFolderChanged(Dialog: TCommonDialog);
var
  List: TItemView;
  Index: LongInt;
begin
  List := TFileDialog(Dialog).FileList;
  Say('folder changed');
  for Index := 0 to List.Count - 1 do
    Say('row ' + List[Index].Caption);
end;

procedure TDialogPlaces.ColorDialogShowing(Dialog: TCommonDialog);
var
  Index: LongInt;
begin
  for Index := 0 to BasicColorCount - 1 do
    TellMiddle(Dialog, 'color-' + IntToStr(Index), TColorDialog(Dialog).BasicSwatches[Index]);
  TellMiddle(Dialog, 'color-define', TColorDialog(Dialog).DefineButton);
  TellMiddle(Dialog, 'color-custom-0', TColorDialog(Dialog).CustomSwatches[0]);
  TellMiddle(Dialog, 'color-ok', Dialog.OkButton);
end;

procedure TDialogPlaces.FontDialogShowing(Dialog: TCommonDialog);

  { The rows of List that show (from its top row; one whose middle is
    past the bottom cannot be clicked), as PREFIX-ITEM (spaces made
    dashes: style-Bold-Italic). }
  procedure TellRows(const Prefix: string; List: TListBox);
  var
    Index: LongInt;
    ItemHeight: LongInt;
    Middle: LongInt;
  begin
    ItemHeight := List.ItemHeight;
    for Index := List.TopIndex to List.Items.Count - 1 do
    begin
      Middle := 2 + (Index - List.TopIndex) * ItemHeight + ItemHeight div 2;
      if Middle >= RectangleHeight(List.PixelBounds) - 2 then
        Break;
      TellPlace(Dialog, Prefix + PlaceName(List.Items[Index]), List, Scaled(30), Middle);
    end;
  end;

begin
  TellRows('size-', TFontDialog(Dialog).SizeList);
  TellRows('style-', TFontDialog(Dialog).StyleList);
  TellMiddle(Dialog, 'font-ok', Dialog.OkButton);
end;

procedure TDialogPlaces.PageSetupShowing(Dialog: TCommonDialog);
begin
  TellMiddle(Dialog, 'page-landscape', TPageSetupDialog(Dialog).LandscapeButton);
  TellMiddle(Dialog, 'page-top-margin', TPageSetupDialog(Dialog).MarginEdit[MarginTop]);
  TellMiddle(Dialog, 'page-ok', Dialog.OkButton);
end;

procedure TDialogPlaces.PrintShowing(Dialog: TCommonDialog);
begin
  TellMiddle(Dialog, 'print-pages', TPrintDialog(Dialog).PagesButton);
  TellMiddle(Dialog, 'print-pages-edit', TPrintDialog(Dialog).PagesEdit);
  TellMiddle(Dialog, 'print-copies', TPrintDialog(Dialog).CopiesBox);
  TellMiddle(Dialog, 'print-ok', Dialog.OkButton);
end;

{ The folder browser's visible nodes and buttons. }
procedure TDialogPlaces.FolderBrowserShowing(Dialog: TCommonDialog);
var
  Browser: TFolderBrowserDialog;
  Index: LongInt;
  Node: TTreeNode;
begin
  Browser := TFolderBrowserDialog(Dialog);
  for Index := 0 to Browser.Tree.VisibleCount - 1 do
  begin
    Node := Browser.Tree.VisibleNode(Index);
    if (Pos(' ', Node.Text) = 0) and (Browser.Tree.RowMiddle(Index) > 0) and
       (Browser.Tree.RowMiddle(Index) < RectangleHeight(Browser.Tree.PixelBounds)) then
      TellPlace(Dialog, 'node-' + Node.Text, Browser.Tree, Browser.Tree.NodeTextLeft(Node) + Scaled(8),
        Browser.Tree.RowMiddle(Index));
  end;
  TellMiddle(Dialog, 'browse-ok', Dialog.OkButton);
  TellMiddle(Dialog, 'browse-new-folder', Browser.NewFolderButton);
end;

end.
