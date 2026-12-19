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
  The Checklist page: every control and common dialog of libcontrols,
  what it is and the page that shows it, in a list view sorted by a
  click on a header and narrowed by what is typed in the box above it.
  A double click (or Enter) on a row goes to its page.

  The parts the controls are made of (a combo box's dropped list, a
  date picker's calendar, a menu's pop-up, the list view's rename box)
  and the abstract classes the controls share are not listed: they show
  inside the controls that use them.

  It prints:

    checklist N           the rows shown after the box changed
}
unit Gallery.ChecklistPage;

{$mode objfpc}
{$H+}

interface

uses
  Controls.Base,
  Controls.EditBox,
  Controls.ListView,
  Gallery.PageBase;

type
  TChecklistPage = class(TGalleryPage)
  private
    FFilter: TEditBox;
    FList: TListView;
    procedure Fill;
    procedure FilterChanged(Sender: TControl);
    procedure RowActivated(Sender: TControl);
  protected
    procedure Build; override;
  end;

implementation

uses
  SysUtils,
  Controls.Icons,
  Gallery.Catalog;

type
  TChecklistEntry = record
    Name: string;
    Kind: string;
    PageId: string;
  end;

const
  Entries: array[0..87] of TChecklistEntry = (
    (Name: 'TButton'; Kind: 'Push, default, toggle, split, drop-down, flat, picture buttons'; PageId: 'buttons'),
    (Name: 'TDisclosureButton'; Kind: 'Shows and hides more'; PageId: 'buttons'),
    (Name: 'TSpinButtons'; Kind: 'Up and down arrows'; PageId: 'buttons'),
    (Name: 'TCheckBox'; Kind: 'Check box, three states'; PageId: 'toggles'),
    (Name: 'TRadioButton'; Kind: 'One of a group'; PageId: 'toggles'),
    (Name: 'TLabel'; Kind: 'Text, wrapped, aligned, mnemonics'; PageId: 'editboxes'),
    (Name: 'TEditBox'; Kind: 'One line of text in its kinds'; PageId: 'editboxes'),
    (Name: 'TPasswordBox'; Kind: 'A password kept out of strings'; PageId: 'editboxes'),
    (Name: 'TSuggestionDropDown'; Kind: 'Completions under a field'; PageId: 'editboxes'),
    (Name: 'TSuggestionPopup'; Kind: 'Rich suggestions under a field'; PageId: 'editboxes'),
    (Name: 'TTextEdit'; Kind: 'Multi-line edit box'; PageId: 'text'),
    (Name: 'TTextView'; Kind: 'Read-only text'; PageId: 'text'),
    (Name: 'TFindDialog'; Kind: 'Find and replace, modeless'; PageId: 'text'),
    (Name: 'TListBox'; Kind: 'List, several, columns, drawn items'; PageId: 'listboxes'),
    (Name: 'TCheckedListBox'; Kind: 'List of check boxes'; PageId: 'listboxes'),
    (Name: 'TComboBox'; Kind: 'Drop-down list, editable'; PageId: 'listboxes'),
    (Name: 'TTreeView'; Kind: 'Tree of nodes'; PageId: 'trees'),
    (Name: 'TBreadcrumbBar'; Kind: 'Path of buttons'; PageId: 'trees'),
    (Name: 'TListView'; Kind: 'Details, list, icons; virtual'; PageId: 'listviews'),
    (Name: 'TItemView'; Kind: 'The file manager''s eight views'; PageId: 'itemviews'),
    (Name: 'TPlacesBar'; Kind: 'The file dialogs'' shortcuts'; PageId: 'itemviews'),
    (Name: 'TPreviewHost'; Kind: 'Preview pane'; PageId: 'itemviews'),
    (Name: 'TPreviewSummary'; Kind: 'Preview of an item''s facts'; PageId: 'itemviews'),
    (Name: 'TSlider'; Kind: 'Ticks, a selection, vertical'; PageId: 'ranges'),
    (Name: 'TProgressBar'; Kind: 'Plain, percentage, vertical, marquee'; PageId: 'ranges'),
    (Name: 'TScrollBar'; Kind: 'Horizontal and vertical'; PageId: 'ranges'),
    (Name: 'TNumericUpDown'; Kind: 'Numbers: separators, hexadecimal, decimals'; PageId: 'ranges'),
    (Name: 'TThroughputGraph'; Kind: 'Speed over an operation'; PageId: 'ranges'),
    (Name: 'TDateTimePicker'; Kind: 'Date, time, long date, both'; PageId: 'dates'),
    (Name: 'TCalendar'; Kind: 'Month calendar'; PageId: 'dates'),
    (Name: 'TPanel'; Kind: 'Flat, raised, sunken'; PageId: 'panels'),
    (Name: 'TGroupBox'; Kind: 'Etched, band, section band'; PageId: 'panels'),
    (Name: 'THeaderBand'; Kind: 'Gold and navy headings'; PageId: 'panels'),
    (Name: 'TScrollBox'; Kind: 'Panel that scrolls'; PageId: 'panels'),
    (Name: 'TSplitter'; Kind: 'Bar beside a docked pane'; PageId: 'panels'),
    (Name: 'TSizeGrip'; Kind: 'Resizes the window'; PageId: 'panels'),
    (Name: 'TSplitContainer'; Kind: 'Two sides and a splitter'; PageId: 'layout'),
    (Name: 'TFlowLayoutPanel'; Kind: 'Row that wraps'; PageId: 'layout'),
    (Name: 'TTableLayoutPanel'; Kind: 'Rows and columns'; PageId: 'layout'),
    (Name: 'Anchors, docking, margins'; Kind: 'Layout rules of every control'; PageId: 'layout'),
    (Name: 'TTabControl'; Kind: 'Pages with tabs on any side'; PageId: 'tabs'),
    (Name: 'TTabStrip'; Kind: 'A browser''s tabs'; PageId: 'tabs'),
    (Name: 'TMdiArea'; Kind: 'Child windows inside a window'; PageId: 'childwindows'),
    (Name: 'TMdiChild'; Kind: 'A child window'; PageId: 'childwindows'),
    (Name: 'TMenuItem'; Kind: 'Pop-up and context menus'; PageId: 'menus'),
    (Name: 'TMenuBand'; Kind: 'A menu''s side band'; PageId: 'menus'),
    (Name: 'TMenuBar'; Kind: 'The window''s menu bar'; PageId: 'menus'),
    (Name: 'TToolBar'; Kind: 'Tool buttons and controls'; PageId: 'toolbars'),
    (Name: 'TToolButton'; Kind: 'Toggle, drop-downs, badge'; PageId: 'toolbars'),
    (Name: 'TCommandBar'; Kind: 'Commands with an overflow menu'; PageId: 'toolbars'),
    (Name: 'TCommandButton'; Kind: 'A command bar''s button'; PageId: 'toolbars'),
    (Name: 'TToolbox'; Kind: 'Toolbars the user arranges'; PageId: 'toolbars'),
    (Name: 'TCustomToolBar'; Kind: 'A toolbox''s toolbar'; PageId: 'toolbars'),
    (Name: 'TToolbarPalette'; Kind: 'Items to drag onto a toolbox'; PageId: 'toolbars'),
    (Name: 'TStatusBar'; Kind: 'Panels, one text, size grip'; PageId: 'toolbars'),
    (Name: 'TPictureBox'; Kind: 'Pictures and animations'; PageId: 'pictures'),
    (Name: 'TPaintBox'; Kind: 'Drawn by the program'; PageId: 'pictures'),
    (Name: 'TCanvasControl'; Kind: 'Drawn and scrolled by the program'; PageId: 'pictures'),
    (Name: 'TImageList'; Kind: 'Pictures for other controls'; PageId: 'pictures'),
    (Name: 'TTimer'; Kind: 'Ticks for the program'; PageId: 'pictures'),
    (Name: 'TChart'; Kind: 'Lines, areas, bars, pies'; PageId: 'charts'),
    (Name: 'TColorSpectrum'; Kind: 'Hue and saturation'; PageId: 'colors'),
    (Name: 'TLuminanceBar'; Kind: 'Luminance'; PageId: 'colors'),
    (Name: 'TColorSolidBox'; Kind: 'A colour'; PageId: 'colors'),
    (Name: 'TSwatchGrid'; Kind: 'Colours to choose'; PageId: 'colors'),
    (Name: 'TColorSwatch'; Kind: 'One colour to choose'; PageId: 'colors'),
    (Name: 'TFontFamilyList'; Kind: 'Font families'; PageId: 'colors'),
    (Name: 'TFontPreview'; Kind: 'A font''s sample'; PageId: 'colors'),
    (Name: 'TPagePreview'; Kind: 'A page and its margins'; PageId: 'colors'),
    (Name: 'TCollatePicture'; Kind: 'Copies collated or not'; PageId: 'colors'),
    (Name: 'TOpenFileDialog'; Kind: 'Open one or several files'; PageId: 'filedialogs'),
    (Name: 'TSaveFileDialog'; Kind: 'Save a file'; PageId: 'filedialogs'),
    (Name: 'TChooseFolderDialog'; Kind: 'Choose a folder (file dialog)'; PageId: 'filedialogs'),
    (Name: 'TFolderBrowserDialog'; Kind: 'Choose a folder (tree)'; PageId: 'filedialogs'),
    (Name: 'TColorDialog'; Kind: 'Choose a colour'; PageId: 'commondialogs'),
    (Name: 'TFontDialog'; Kind: 'Choose a font'; PageId: 'commondialogs'),
    (Name: 'TPageSetupDialog'; Kind: 'Paper, orientation, margins'; PageId: 'commondialogs'),
    (Name: 'TPrintDialog'; Kind: 'Printer, pages, copies'; PageId: 'commondialogs'),
    (Name: 'TPrinterDetails'; Kind: 'A printer''s status (print dialogs)'; PageId: 'commondialogs'),
    (Name: 'TPrinterChoiceDialog'; Kind: 'Choose a printer'; PageId: 'commondialogs'),
    (Name: 'TPrinterPreferencesDialog'; Kind: 'A printer''s preferences'; PageId: 'commondialogs'),
    (Name: 'TFindPrinterDialog'; Kind: 'Find a printer'; PageId: 'commondialogs'),
    (Name: 'ShowMessageBox'; Kind: 'Message boxes'; PageId: 'messages'),
    (Name: 'ShowChoiceBox'; Kind: 'Buttons of the program''s own'; PageId: 'messages'),
    (Name: 'ShowTooltip'; Kind: 'A tooltip (and every control''s hint)'; PageId: 'messages'),
    (Name: 'TProgressDialog'; Kind: 'A long operation''s progress'; PageId: 'messages'),
    (Name: 'TPreferencesWindow'; Kind: 'Panes of preferences'; PageId: 'messages'),
    (Name: 'TDialog'; Kind: 'A dialog of its parts, modal or not'; PageId: 'messages'));

{ The caption of page Id in the catalog. }
function PageCaption(const Id: string): string;
var
  Categories: TCatalogCategories;
  Category: LongInt;
  Page: LongInt;
begin
  Result := Id;
  Categories := GalleryCatalog;
  for Category := 0 to High(Categories) do
    for Page := 0 to High(Categories[Category].Pages) do
      if Categories[Category].Pages[Page].Id = Id then
        Exit(Categories[Category].Caption + ' > ' + Categories[Category].Pages[Page].Caption);
end;

procedure TChecklistPage.Build;
begin
  AutoScroll := False;
  AddCaption(Self, '&Find:', PageMargin, PageMargin + 3, 40);
  FFilter := TEditBox.Create(Self);
  FFilter.SetBounds(52, PageMargin, 200, 22);
  FFilter.Placeholder := 'A control''s name or kind';
  FFilter.OnChange := @FilterChanged;
  AddNote(Self, 'Double-click a row to go to its page.', 262, PageMargin + 3, 270, 18);
  FList := TListView.Create(Self);
  FList.SetBounds(PageMargin, 38, 524, 240);
  FList.Anchors := [akLeft, akTop, akRight, akBottom];
  FList.AddColumn('Control', 160);
  FList.AddColumn('What it is', 220);
  FList.AddColumn('Page', 140);
  FList.SpringColumn := 1;
  FList.SortOnHeaderClick := True;
  FList.OnActivate := @RowActivated;
  FList.Hint := 'Every control and dialog of libcontrols';
  Fill;
end;

procedure TChecklistPage.Fill;
var
  Index: LongInt;
  Row: LongInt;
  Typed: string;
begin
  Typed := LowerCase(Trim(FFilter.Text));
  FList.Clear;
  for Index := Low(Entries) to High(Entries) do
  begin
    if (Typed <> '') and (Pos(Typed, LowerCase(Entries[Index].Name + ' ' + Entries[Index].Kind)) = 0) then
      Continue;
    Row := FList.AddRow([Entries[Index].Name, Entries[Index].Kind, PageCaption(Entries[Index].PageId)]);
    FList.Items[Row].Data := Pointer(PtrUInt(Index));
    if Pos('Dialog', Entries[Index].Name) > 0 then
      FList.Items[Row].IconKind := StockIconProgram
    else
      FList.Items[Row].IconKind := StockIconDocument;
  end;
end;

procedure TChecklistPage.FilterChanged(Sender: TControl);
begin
  Fill;
  Log('checklist ' + IntToStr(FList.RowCount));
end;

procedure TChecklistPage.RowActivated(Sender: TControl);
begin
  if FList.ItemIndex < 0 then
    Exit;
  Context.Navigate(Entries[PtrUInt(FList.Items[FList.ItemIndex].Data)].PageId);
end;

end.
