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
  The control gallery's window: a menu bar (File, View, Help), a
  toolbar, the categories down the left and the chosen category's
  pages beside them (Gallery.Navigator), the event log under the pages
  (Gallery.EventLog) and a status bar.

  View > Theme preview paints the gallery's controls in another of the
  built-in themes (this program only: the frames stay the system's),
  View > Event log shows or hides the log, Ctrl+Page Down and Ctrl+Page
  Up go to the next and previous page. Ctrl+M asks a question in a
  message box; Help > About shows one. The status bar's context menu
  has 60 items, more than the screen holds: it scrolls. The toolbar's
  Bold button makes the log's text bold.

  Besides the pages' lines it prints:

    place NAME X Y        at start: help and menu-file (the headings),
                          bold, status and status-right (the status
                          bar), gallery-client (the client area's top
                          left), window-corner (its bottom right), the
                          tree's and tabs' places and the first page's
    scale P W H           the scale is now P percent, the client area
                          W x H pixels
    menu TEXT             a menu item was chosen
    toolbar TEXT 0|1      a tool button (and whether it is down)
    answer N              a message box's result
    hint TEXT             a tooltip was shown (its lines joined by " / ")
    long-menu TOP BOTTOM SCROLLS MIDDLE  the status bar's long menu
                          opened: its top and bottom on the screen, 1 if
                          it scrolls, the item in its middle
    place long-menu-middle X Y  the middle of that menu
    long TEXT             an item of that menu was chosen
    theme KEY             the theme previewed
}
unit Gallery.MainWindow;

{$mode objfpc}
{$H+}

interface

uses
  Controls.Base,
  Controls.Window,
  Controls.Menus,
  Controls.ToolBar,
  Controls.StatusBar,
  Controls.SplitContainer,
  Controls.ImageList,
  Gallery.EventLog,
  Gallery.PageBase,
  Gallery.Navigator;

type
  TGalleryWindow = class(TControlWindow)
  private
    FImages: TImageList;
    FMenuBar: TMenuBar;
    FToolBar: TToolBar;
    FBold: TToolButton;
    FStatus: TStatusBar;
    FSplit: TSplitContainer;
    FLogSplit: TSplitContainer;
    FLog: TEventLog;
    FContext: TGalleryContext;
    FNavigator: TGalleryNavigator;
    FLongMenu: TMenuItem;
    FLogItem: TMenuItem;
    FThemeMenu: TMenuItem;
    procedure BuildMenus;
    procedure BuildToolBar;
    procedure BuildStatusBar;
    procedure BuildThemeMenu(ViewMenu: TMenuItem);
    procedure MenuChosen(Item: TMenuItem);
    procedure ExitChosen(Item: TMenuItem);
    procedure AboutChosen(Item: TMenuItem);
    procedure OpenChosen(Item: TMenuItem);
    procedure SaveChosen(Item: TMenuItem);
    procedure LogChosen(Item: TMenuItem);
    procedure ThemeChosen(Item: TMenuItem);
    procedure NextPageChosen(Item: TMenuItem);
    procedure PreviousPageChosen(Item: TMenuItem);
    procedure ToolClicked(Sender: TControl);
    procedure OpenClicked(Sender: TControl);
    procedure SaveClicked(Sender: TControl);
    procedure BoldClicked(Sender: TControl);
    procedure NextClicked(Sender: TControl);
    procedure PreviousClicked(Sender: TControl);
    procedure AskQuestion(Sender: TControlWindow);
    procedure NextPage(Sender: TControlWindow);
    procedure PreviousPage(Sender: TControlWindow);
    procedure StepPage(Steps: LongInt);
    procedure HintShown(Sender: TControl; const Text: string);
    procedure StatusContextMenu(Sender: TControl; X, Y: LongInt; FromKeyboard: Boolean);
    procedure LongMenuOpened(List: TMenuList);
    procedure LongItemChosen(Item: TMenuItem);
    procedure PageChanged(Sender: TControl);
    procedure NavigateTo(const PageId: string);
    procedure LogAdded(Sender: TControl);
  protected
    procedure ScaleChanged; override;
  public
    constructor Create;
    destructor Destroy; override;
    procedure TellPlaces;
    property Navigator: TGalleryNavigator read FNavigator;
  end;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Drawing.Rectangles,
  Windowing.Connection,
  Windowing.Windows,
  Windowing.Theme,
  Windowing.ThemeSettings,
  Controls.Keys,
  Controls.SplitRules,
  Controls.ControlLooks,
  Controls.IconTheme,
  Controls.MessageBoxes,
  Controls.FileDialog,
  Gallery.Artwork,
  Gallery.Catalog,
  Gallery.Output;

const
  WindowLeft = 60;
  WindowTop = 40;
  WindowWidth = 760;
  WindowHeight = 490;
  NavigationWidth = 162;
  LogHeight = 110;
  LongMenuItems = 60;

constructor TGalleryWindow.Create;
var
  Index: LongInt;
begin
  inherited Create('Control Gallery', WindowLeft, WindowTop, WindowWidth, WindowHeight);
  IconName := 'app-components';
  SetSizeLimits(480, 320, 0, 0);
  FImages := MakeGalleryImages;
  Hints.OnShown := @HintShown;
  BuildMenus;
  BuildToolBar;
  BuildStatusBar;
  FSplit := TSplitContainer.Create(Root);
  FSplit.Align := AlignClient;
  FSplit.FixedPanel := FixedPanel1;
  FSplit.Panel1MinSize := 100;
  FSplit.Panel2MinSize := 300;
  FSplit.SplitterDistance := NavigationWidth;
  FLogSplit := TSplitContainer.Create(FSplit.Panel2);
  FLogSplit.Align := AlignClient;
  FLogSplit.Orientation := SplitHorizontal;
  FLogSplit.FixedPanel := FixedPanel2;
  FLogSplit.Panel1MinSize := 120;
  FLogSplit.Panel2MinSize := 50;
  FLog := TEventLog.Create(FLogSplit.Panel2);
  FLog.OnAdded := @LogAdded;
  FContext := TGalleryContext.Create(Self, FLog, FImages);
  FLongMenu := TMenuItem.Create('');
  for Index := 1 to LongMenuItems do
    FLongMenu.Add('Item ' + IntToStr(Index), @LongItemChosen);
  FLongMenu.OnOpened := @LongMenuOpened;
  FNavigator := TGalleryNavigator.Create(FContext, FSplit.Panel1, FLogSplit.Panel1);
  FNavigator.OnPageChanged := @PageChanged;
  FContext.OnNavigate := @NavigateTo;
  { The log's height from the bottom (laid out now, for the split's
    whole height to be known). }
  FLogSplit.SplitterDistance := Unscaled(RectangleHeight(FLogSplit.PixelBounds)) - LogHeight;
  PageChanged(nil);
  AddAccelerator(KeyM, ModifierControl, @AskQuestion);
  AddAccelerator(KeyPageDown, ModifierControl, @NextPage);
  AddAccelerator(KeyPageUp, ModifierControl, @PreviousPage);
end;

destructor TGalleryWindow.Destroy;
begin
  inherited Destroy;
  FNavigator.Free;
  FContext.Free;
  FLog.Free;
  FLongMenu.Free;
  FImages.Free;
end;

procedure TGalleryWindow.BuildMenus;
var
  FileMenu: TMenuItem;
  ViewMenu: TMenuItem;
  HelpMenu: TMenuItem;
begin
  FMenuBar := TMenuBar.Create(Root);
  FileMenu := FMenuBar.Menu.Add('&File');
  FileMenu.Images := FImages;
  FileMenu.Add('&Open...', @OpenChosen, 'Ctrl+O').ImageIndex := AddThemeIcon(FImages, 'action-open');
  FileMenu.Add('Save &As...', @SaveChosen).ImageIndex := AddThemeIcon(FImages, 'action-save');
  FileMenu.AddSeparator;
  FileMenu.Add('&Recent').Add('&notes.txt');
  FileMenu.AddSeparator;
  FileMenu.Add('E&xit', @ExitChosen);
  ViewMenu := FMenuBar.Menu.Add('&View');
  FLogItem := ViewMenu.Add('&Event log', @LogChosen);
  FLogItem.Checked := True;
  BuildThemeMenu(ViewMenu);
  ViewMenu.AddSeparator;
  ViewMenu.Add('&Next page', @NextPageChosen, 'Ctrl+Page Down');
  ViewMenu.Add('&Previous page', @PreviousPageChosen, 'Ctrl+Page Up');
  HelpMenu := FMenuBar.Menu.Add('&Help');
  HelpMenu.Images := FImages;
  HelpMenu.Add('&About', @AboutChosen).ImageIndex := PicturePicture;
  FMenuBar.OnChoose := @MenuChosen;
end;

{ The built-in themes, the system's ticked at first (a dot: one of
  them), and following the system's setting again. }
procedure TGalleryWindow.BuildThemeMenu(ViewMenu: TMenuItem);
var
  Index: LongInt;
  Item: TMenuItem;
  Current: string;
begin
  FThemeMenu := ViewMenu.Add('Theme &preview');
  Current := Theme.Key;
  for Index := 0 to BuiltInThemeCount - 1 do
  begin
    Item := FThemeMenu.Add(BuiltInTheme(Index).DisplayName, @ThemeChosen);
    Item.CheckMark := MenuCheckDot;
    Item.Tag := Index;
    Item.Checked := BuiltInTheme(Index).Key = Current;
  end;
  FThemeMenu.AddSeparator;
  Item := FThemeMenu.Add('&Follow the system', @ThemeChosen);
  Item.Tag := -1;
end;

procedure TGalleryWindow.BuildToolBar;
begin
  FToolBar := TToolBar.Create(Root);
  FToolBar.Images := FImages;
  FToolBar.AddImageButton(AddThemeIcon(FImages, 'action-open'), 'Open', 'Open a file (the open dialog)', 66,
    @OpenClicked);
  FToolBar.AddImageButton(AddThemeIcon(FImages, 'action-save'), 'Save', 'Save a file (the save dialog)', 62,
    @SaveClicked);
  FToolBar.AddSeparator;
  FBold := FToolBar.AddImageButton(AddThemeIcon(FImages, 'action-bold'), 'Bold', '', 62, @BoldClicked);
  FBold.IsToggle := True;
  FBold.Hint := 'Bold'#10'Makes the text bold (stays down)';
  FToolBar.AddSeparator;
  FToolBar.AddImageButton(AddThemeIcon(FImages, 'action-back'), 'Back', 'The previous page (Ctrl+Page Up)', 62,
    @PreviousClicked);
  FToolBar.AddImageButton(AddThemeIcon(FImages, 'action-forward'), 'Next', 'The next page (Ctrl+Page Down)', 62,
    @NextClicked);
end;

procedure TGalleryWindow.BuildStatusBar;
begin
  FStatus := TStatusBar.Create(Root);
  FStatus.SetPanels([260, 0]);
  FStatus.PanelText[0] := 'Ready';
  FStatus.OnContextMenu := @StatusContextMenu;
  FStatus.Hint := 'Right click: a menu of 60 items';
end;

procedure TGalleryWindow.TellPlaces;
begin
  { The headings, the Bold button, the status bar (its left, and a
    point near its right end where no text is) and the client area's
    corners. }
  TellPlace(Self, 'menu-file', FMenuBar, FMenuBar.HeadingLeft(0) + FMenuBar.HeadingWidth(0) div 2,
    RectangleHeight(FMenuBar.PixelBounds) div 2);
  TellPlace(Self, 'help', FMenuBar, FMenuBar.HeadingLeft(2) + FMenuBar.HeadingWidth(2) div 2,
    RectangleHeight(FMenuBar.PixelBounds) div 2);
  TellMiddle(Self, 'bold', FBold);
  TellPlace(Self, 'status', FStatus, Scaled(40), RectangleHeight(FStatus.PixelBounds) div 2);
  TellPlace(Self, 'status-right', FStatus, RectangleWidth(FStatus.PixelBounds) - Scaled(40),
    RectangleHeight(FStatus.PixelBounds) div 2);
  TellPlace(Self, 'gallery-client', Root, 0, 0);
  TellPlace(Self, 'window-corner', Root, PixelWidth, PixelHeight);
  FNavigator.TellPlaces;
end;

procedure TGalleryWindow.ScaleChanged;
begin
  inherited ScaleChanged;
  { (Places are not told again here: the controls are laid out for the
  new scale only after this.) }
  Say('scale ' + IntToStr(DisplayScale) + ' ' + IntToStr(PixelWidth) + ' ' + IntToStr(PixelHeight));
end;

procedure TGalleryWindow.PageChanged(Sender: TControl);
begin
  FStatus.PanelText[0] := FNavigator.CurrentTitle;
end;

procedure TGalleryWindow.NavigateTo(const PageId: string);
begin
  FNavigator.ShowPageById(PageId);
end;

procedure TGalleryWindow.LogAdded(Sender: TControl);
begin
  if FLog.Count = 1 then
    FStatus.PanelText[1] := '1 event'
  else
    FStatus.PanelText[1] := IntToStr(FLog.Count) + ' events';
end;

procedure TGalleryWindow.HintShown(Sender: TControl; const Text: string);
begin
  Say('hint ' + StringReplace(Text, #10, ' / ', [rfReplaceAll]));
end;

procedure TGalleryWindow.MenuChosen(Item: TMenuItem);
begin
  FContext.Say('menu ' + Item.Caption);
end;

procedure TGalleryWindow.ExitChosen(Item: TMenuItem);
begin
  QuitMessageLoop(0);
end;

procedure TGalleryWindow.AboutChosen(Item: TMenuItem);
begin
  FContext.Say('answer ' + IntToStr(ShowMessageBox('About', 'Control Gallery'#10 +
    'Every control and common dialog of libcontrols on FreePascalOS', MessageOk, SignInformation, Self)));
end;

procedure TGalleryWindow.AskQuestion(Sender: TControlWindow);
begin
  FContext.Say('answer ' + IntToStr(ShowMessageBox('Question', 'Save the changes?', MessageYesNoCancel,
    SignQuestion, Self)));
end;

procedure TGalleryWindow.OpenChosen(Item: TMenuItem);
begin
  OpenClicked(nil);
end;

procedure TGalleryWindow.SaveChosen(Item: TMenuItem);
begin
  SaveClicked(nil);
end;

procedure TGalleryWindow.OpenClicked(Sender: TControl);
var
  Path: string;
begin
  if Sender <> nil then
    ToolClicked(Sender);
  if ChooseFileToOpen('Open', '/', '', Path) then
    FContext.Say('opened ' + Path)
  else
    FContext.Say('cancelled open');
end;

procedure TGalleryWindow.SaveClicked(Sender: TControl);
var
  Path: string;
begin
  if Sender <> nil then
    ToolClicked(Sender);
  if ChooseFileToSave('Save As', '/tmp', '*.txt', Path, 'gallery.txt') then
    FContext.Say('saved ' + Path)
  else
    FContext.Say('cancelled save');
end;

procedure TGalleryWindow.ToolClicked(Sender: TControl);
begin
  FContext.Say('toolbar ' + Sender.Text + ' ' + IntToStr(Ord(TToolButton(Sender).Down)));
end;

procedure TGalleryWindow.BoldClicked(Sender: TControl);
var
  Font: TControlFont;
begin
  ToolClicked(Sender);
  Font := DefaultControlFont;
  Font.Bold := FBold.Down;
  FLog.List.OwnFont := Font;
end;

procedure TGalleryWindow.NextClicked(Sender: TControl);
begin
  ToolClicked(Sender);
  StepPage(1);
end;

procedure TGalleryWindow.PreviousClicked(Sender: TControl);
begin
  ToolClicked(Sender);
  StepPage(-1);
end;

procedure TGalleryWindow.NextPageChosen(Item: TMenuItem);
begin
  StepPage(1);
end;

procedure TGalleryWindow.PreviousPageChosen(Item: TMenuItem);
begin
  StepPage(-1);
end;

procedure TGalleryWindow.NextPage(Sender: TControlWindow);
begin
  StepPage(1);
end;

procedure TGalleryWindow.PreviousPage(Sender: TControlWindow);
begin
  StepPage(-1);
end;

{ The page Steps after (before) the shown one, through every category's
  pages in order, round from the last to the first. }
procedure TGalleryWindow.StepPage(Steps: LongInt);
var
  Catalog: TCatalogCategories;
  Ids: array of string;
  Category: LongInt;
  Page: LongInt;
  Index: LongInt;
  Current: LongInt;
begin
  Catalog := GalleryCatalog;
  Ids := nil;
  for Category := 0 to High(Catalog) do
    for Page := 0 to High(Catalog[Category].Pages) do
    begin
      SetLength(Ids, Length(Ids) + 1);
      Ids[High(Ids)] := Catalog[Category].Pages[Page].Id;
    end;
  Current := 0;
  for Index := 0 to High(Ids) do
    if Ids[Index] = FNavigator.CurrentPageId then
      Current := Index;
  Current := (Current + Steps + Length(Ids)) mod Length(Ids);
  FNavigator.ShowPageById(Ids[Current]);
end;

procedure TGalleryWindow.LogChosen(Item: TMenuItem);
begin
  FLogItem.Checked := not FLogItem.Checked;
  FLogSplit.Panel2Collapsed := not FLogItem.Checked;
end;

{ The theme's controls in this window and its pop-ups: Theme replaced,
  every control laid out and painted again. }
procedure TGalleryWindow.ThemeChosen(Item: TMenuItem);
var
  Index: LongInt;
begin
  if Item.Tag < 0 then
  begin
    ApplySystemTheme;
    FContext.Say('theme system ' + Theme.Key);
  end
  else
  begin
    LoadThemeByKey(BuiltInTheme(Item.Tag).Key);
    FContext.Say('theme ' + Theme.Key);
  end;
  for Index := 0 to FThemeMenu.Count - 1 do
    if not FThemeMenu[Index].IsSeparator and (FThemeMenu[Index].Tag >= 0) then
      FThemeMenu[Index].Checked := BuiltInTheme(FThemeMenu[Index].Tag).Key = Theme.Key;
  ThemeChanged;
  Root.RequestLayout;
end;

procedure TGalleryWindow.StatusContextMenu(Sender: TControl; X, Y: LongInt; FromKeyboard: Boolean);
begin
  ShowPopupMenu(Self, FLongMenu, ScreenLeft + Unscaled(Sender.PixelBounds.Left + X),
    ScreenTop + Unscaled(Sender.PixelBounds.Top + Y));
end;

procedure TGalleryWindow.LongMenuOpened(List: TMenuList);
var
  MenuWindow: TControlWindow;
  Middle: LongInt;
begin
  MenuWindow := TControlWindow(List.Host.OwnerWindow);
  Middle := MenuWindow.PixelHeight div 2;
  Say(Format('long-menu %d %d %d %d', [Scaled(MenuWindow.ScreenTop),
    Scaled(MenuWindow.ScreenTop) + MenuWindow.PixelHeight, Ord(List.Scrolls), List.ItemIndexAt(Middle) + 1]));
  Say(Format('place long-menu-middle %d %d', [Scaled(MenuWindow.ScreenLeft) + MenuWindow.PixelWidth div 2,
    Scaled(MenuWindow.ScreenTop) + Middle]));
end;

procedure TGalleryWindow.LongItemChosen(Item: TMenuItem);
begin
  FContext.Say('long ' + Item.Caption);
end;

end.
