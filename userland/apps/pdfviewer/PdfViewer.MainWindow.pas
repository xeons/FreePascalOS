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
  The PDF viewer's window: menus, a toolbar (the sidebar, Open, the
  previous and next page, the page box "3 / 120", the zoom, the turns,
  Find), the sidebar (page thumbnails and the outline, on tabs) beside
  the pages (PdfViewer.PageView) with a splitter between them, the find
  bar and a status bar. Every part docks; nothing is placed by hand.

    File   Open... (Ctrl+O), Recent Files, Properties (Alt+Enter),
           Close (Ctrl+W), Exit
    Edit   Copy (Ctrl+C), Select All (Ctrl+A: the page's text), Find
           (Ctrl+F), Find Next (F3), Find Previous (Shift+F3)
    View   Zoom In (Ctrl++), Zoom Out (Ctrl+-), Actual Size (Ctrl+0),
           Fit Width (Ctrl+1), Fit Page (Ctrl+2), Continuous, Single
           Page, Two Pages, Rotate Left (Ctrl+L), Rotate Right (Ctrl+R),
           Sidebar (F9), Toolbar, Status Bar
    Go     Previous Page, Next Page, First Page, Last Page, Go to Page
           (Ctrl+G)
    Help   About PDF Viewer

  Pages are rendered on the render queue's thread (PdfViewer.RenderQueue)
  into the page cache (PdfViewer.PageCache), which the view and the
  thumbnails share: whenever either scrolls or zooms, the window asks
  the queue for what both want. Opening, closing and the password are
  in PdfViewer.MainWindow.Document.inc, the commands in
  PdfViewer.MainWindow.Commands.inc.
}
unit PdfViewer.MainWindow;

{$mode objfpc}
{$H+}

interface

uses
  Windowing.Windows,
  Classes,
  SysUtils,
  Configuration.Changes,
  Controls.Base,
  Controls.DragData,
  Controls.Window,
  Controls.Menus,
  Controls.ToolBar,
  Controls.StatusBar,
  Controls.EditBox,
  Controls.ComboBox,
  Controls.Labels,
  Controls.Panels,
  Controls.Splitter,
  Controls.TabControl,
  Controls.TreeView,
  Controls.ImageList,
  Controls.Timers,
  Pdf.Document,
  Pdf.Fonts,
  Pdf.Navigation,
  PdfViewer.PageLayout,
  PdfViewer.PageCache,
  PdfViewer.RenderQueue,
  PdfViewer.TextSearch,
  PdfViewer.PageView,
  PdfViewer.Thumbnails,
  PdfViewer.FindBar;

type
  TPdfViewerWindow = class(TControlWindow)
  private
    FMenuBar: TMenuBar;
    FToolBar: TToolBar;
    FImages: TImageList;
    FStatusBar: TStatusBar;
    FSidebar: TPanel;
    FSplitter: TSplitter;
    FSidebarTabs: TTabControl;
    FThumbnails: TPdfThumbnailList;
    FOutlineTree: TTreeView;
    FView: TPdfPageView;
    FFindBar: TPdfFindBar;
    FPageBox: TEditBox;
    FPageCountLabel: TLabel;
    FZoomBox: TComboBox;
    FSearchTimer: TTimer;
    FSidebarButton: TToolButton;
    FRecentMenu: TMenuItem;
    FSidebarItem: TMenuItem;
    FToolBarItem: TMenuItem;
    FStatusBarItem: TMenuItem;
    FViewModeItems: array[TPageViewMode] of TMenuItem;
    FDocument: TPdfDocument;
    FFonts: TPdfFontCache;
    FRenderer: TPageRenderer;
    FCache: TPageCache;
    FTexts: TDocumentTexts;
    FOutline: TPdfOutlineItem;
    FPath: string;
    FUpdatingZoomBox: Boolean;
    FUpdatingOutline: Boolean;
    procedure BuildMenus;
    procedure BuildFileAndEditMenus;
    procedure BuildViewMenu;
    procedure BuildGoAndHelpMenus;
    procedure BuildToolBar;
    procedure BuildPanels;
    function AddItem(Menu: TMenuItem; const Text: string; Handler: TMenuItemEvent; const Shortcut: string;
      Code, Modifiers: LongWord): TMenuItem;
    function AddToolIcon(const Icon, Caption, Hint: string; Handler: TControlEvent): TToolButton;
    function HasDocument: Boolean;
    function StartFolder: string;
    procedure UpdateTitle;
    procedure ShowStatus;
    procedure PlaceStatusPanels;
    procedure ShowPageNumber;
    procedure ShowZoom;
    procedure ApplySettings;
    procedure SetSidebarShown(Shown: Boolean);
    procedure SetViewMode(Mode: TPageViewMode);
    procedure CloseDocument;
    procedure UpdateWants;
    procedure PageRendered(Job: TRenderJob);
    procedure ViewWantsChanged(Sender: TControl);
    procedure ViewPageChanged(Sender: TControl);
    procedure ViewZoomChanged(Sender: TControl);
    procedure ViewSelectionChanged(Sender: TControl);
    procedure ViewLink(Sender: TObject; const Link: TPdfLink);
    procedure ThumbnailChosen(Sender: TObject; PageIndex: LongInt);
    procedure OutlineChanged(Sender: TControl);
    procedure ZoomBoxChanged(Sender: TControl);
    procedure ApplyZoomText(const Text: string);
    procedure EnterPageNumber;
    procedure RunNamedAction(const Name: string);
    procedure ShowFindBar;
    procedure HideFindBar;
    procedure FindQueryChanged(Sender: TControl);
    procedure FindStep(Sender: TObject; Forward: Boolean);
    procedure FindClosed(Sender: TControl);
    procedure SearchTimerFired(Sender: TTimer);
    procedure ShowSearchOutcome(Outcome: TSearchOutcome);
    procedure CopySelection;
    procedure SettingsChanged(const Group: string; const Changes: TSettingChanges);
    procedure RootDragOver(Sender: TControl; Data: TDragData; X, Y: LongInt; Modifiers: LongWord;
      var Effect: TDropEffect);
    procedure RootDragDrop(Sender: TControl; Data: TDragData; X, Y: LongInt; Effect: TDropEffect);
    procedure ThumbnailButtonPressed(Sender: TWindow; Number: LongWord);
    procedure RecentOpening(Item: TMenuItem);
    procedure RecentChosen(Item: TMenuItem);
    procedure ClearRecentChosen(Item: TMenuItem);
    procedure OpenChosen(Item: TMenuItem);
    procedure PropertiesChosen(Item: TMenuItem);
    procedure CloseChosen(Item: TMenuItem);
    procedure ExitChosen(Item: TMenuItem);
    procedure CopyChosen(Item: TMenuItem);
    procedure SelectAllChosen(Item: TMenuItem);
    procedure FindChosen(Item: TMenuItem);
    procedure FindNextChosen(Item: TMenuItem);
    procedure FindPreviousChosen(Item: TMenuItem);
    procedure ZoomInChosen(Item: TMenuItem);
    procedure ZoomOutChosen(Item: TMenuItem);
    procedure ActualSizeChosen(Item: TMenuItem);
    procedure FitWidthChosen(Item: TMenuItem);
    procedure FitPageChosen(Item: TMenuItem);
    procedure ContinuousChosen(Item: TMenuItem);
    procedure SinglePageChosen(Item: TMenuItem);
    procedure TwoPagesChosen(Item: TMenuItem);
    procedure RotateLeftChosen(Item: TMenuItem);
    procedure RotateRightChosen(Item: TMenuItem);
    procedure SidebarChosen(Item: TMenuItem);
    procedure ToolBarChosen(Item: TMenuItem);
    procedure StatusBarChosen(Item: TMenuItem);
    procedure PreviousPageChosen(Item: TMenuItem);
    procedure NextPageChosen(Item: TMenuItem);
    procedure FirstPageChosen(Item: TMenuItem);
    procedure LastPageChosen(Item: TMenuItem);
    procedure GoToPageChosen(Item: TMenuItem);
    procedure AboutChosen(Item: TMenuItem);
    procedure ToolSidebar(Sender: TControl);
    procedure ToolOpen(Sender: TControl);
    procedure ToolPrevious(Sender: TControl);
    procedure ToolNext(Sender: TControl);
    procedure ToolZoomIn(Sender: TControl);
    procedure ToolZoomOut(Sender: TControl);
    procedure ToolRotateLeft(Sender: TControl);
    procedure ToolRotateRight(Sender: TControl);
    procedure ToolFind(Sender: TControl);
  protected
    procedure Resized; override;
    procedure KeyDown(Code, Character, Modifiers: LongWord); override;
    procedure CloseRequested; override;
  public
    constructor Create;
    destructor Destroy; override;
    { Shows the document at Path from page FirstPage (1-based); False (and
      a message box) if it cannot be opened. }
    function OpenDocument(const Path: string; FirstPage: LongInt = 1): Boolean;
    property Path: string read FPath;
    property View: TPdfPageView read FView;
  end;

implementation

uses
  Math,
  Abi.SystemCalls,
  Windowing.Clipboard,
  Windowing.SettingsChanges,
  Windowing.Connection,
  Windowing.TaskbarButtons,
  Drawing.Rectangles,
  Controls.Keys,
  Controls.Text,
  Controls.Clipboard,
  Controls.IconTheme,
  Controls.FileLists,
  Controls.FileDialog,
  Controls.FileNames,
  Controls.MessageBoxes,
  Configuration.ProgramMenus,
  PdfViewer.OutlineTree,
  PdfViewer.Properties,
  PdfViewer.PasswordDialog,
  PdfViewer.Launching,
  PdfViewer.Settings,
  PdfViewer.Output;

const
  ProgramName = 'PDF Viewer';
  OpenFilter = '*.pdf';
  NoKey = 0;
  { The thumbnail buttons' numbers. }
  PreviousButton = 1;
  NextButton = 2;
  { Logical units. }
  WindowWidth = 900;
  WindowHeight = 640;
  PagePanelWidth = 130;
  ZoomPanelWidth = 70;
  PageBoxWidth = 48;
  ZoomBoxWidth = 96;
  { The page cache's budget. }
  CacheBytes = 192 * 1024 * 1024;
  { How long a search works between the window's events, milliseconds. }
  SearchSlice = 60;
  KeyF9 = $43;
  OnOff: array[Boolean] of string = ('off', 'on');
  ZoomChoices: array[0..10] of string = ('Fit Width', 'Fit Page', '25%', '50%', '75%', '100%', '125%', '150%',
    '200%', '300%', '400%');

constructor TPdfViewerWindow.Create;
var
  Settings: TPdfViewerSettings;
begin
  inherited Create(ProgramName, 80, 50, WindowWidth, WindowHeight);
  IconName := 'app-pdf-viewer';
  FCache := TPageCache.Create(CacheBytes);
  Settings := RememberedSettings;
  BuildMenus;
  BuildToolBar;
  FStatusBar := TStatusBar.Create(Root);
  FFindBar := TPdfFindBar.Create(Root);
  FFindBar.Visible := False;
  FFindBar.OnQueryChanged := @FindQueryChanged;
  FFindBar.OnStep := @FindStep;
  FFindBar.OnClosed := @FindClosed;
  BuildPanels;
  FSidebar.SetBounds(0, 0, Settings.SidebarWidth, 100);
  SetSidebarShown(Settings.SidebarShown);
  FToolBar.Visible := Settings.ToolBarShown;
  FToolBarItem.Checked := Settings.ToolBarShown;
  FStatusBar.Visible := Settings.StatusBarShown;
  FStatusBarItem.Checked := Settings.StatusBarShown;
  SetViewMode(Settings.ViewMode);
  FSearchTimer := TTimer.Create(Self);
  FSearchTimer.Interval := 1;
  FSearchTimer.Enabled := False;
  FSearchTimer.OnTimer := @SearchTimerFired;
  Root.OnDragOver := @RootDragOver;
  Root.OnDragDrop := @RootDragDrop;
  SetThumbnailButton(Id, 0, PreviousButton, 'action-up', 'Previous page', True);
  SetThumbnailButton(Id, 1, NextButton, 'action-down', 'Next page', True);
  OnThumbnailButton := @ThumbnailButtonPressed;
  PlaceStatusPanels;
  UpdateTitle;
  ShowStatus;
  ShowZoom;
  FocusControl(FView);
  SubscribeToSettings(PdfViewerSettingsGroup, @SettingsChanged);
  Say(Format('settings sidebar %s, toolbar %s, status-bar %s', [OnOff[Settings.SidebarShown],
    OnOff[Settings.ToolBarShown], OnOff[Settings.StatusBarShown]]));
end;

destructor TPdfViewerWindow.Destroy;
begin
  UnsubscribeFromSettings(@SettingsChanged);
  CloseDocument;
  FSearchTimer.Free;
  FCache.Free;
  FImages.Free;
  inherited Destroy;
end;

{ --- Building ------------------------------------------------------------------------- }

function TPdfViewerWindow.AddItem(Menu: TMenuItem; const Text: string; Handler: TMenuItemEvent;
  const Shortcut: string; Code, Modifiers: LongWord): TMenuItem;
begin
  Result := Menu.Add(Text, Handler, Shortcut);
  if Code <> NoKey then
    AddItemAccelerator(Self, Result, Code, Modifiers);
end;

procedure TPdfViewerWindow.BuildMenus;
begin
  FMenuBar := TMenuBar.Create(Root);
  BuildFileAndEditMenus;
  BuildViewMenu;
  BuildGoAndHelpMenus;
end;

procedure TPdfViewerWindow.BuildFileAndEditMenus;
var
  Menu: TMenuItem;
begin
  Menu := FMenuBar.Menu.Add('&File');
  AddItem(Menu, '&Open...', @OpenChosen, 'Ctrl+O', KeyO, ModifierControl);
  FRecentMenu := Menu.Add('&Recent Files');
  FRecentMenu.OnOpening := @RecentOpening;
  RecentOpening(FRecentMenu);
  Menu.AddSeparator;
  AddItem(Menu, 'P&roperties', @PropertiesChosen, 'Alt+Enter', KeyEnter, ModifierAlt);
  Menu.AddSeparator;
  AddItem(Menu, '&Close', @CloseChosen, 'Ctrl+W', KeyW, ModifierControl);
  AddItem(Menu, 'E&xit', @ExitChosen, '', NoKey, 0);
  Menu := FMenuBar.Menu.Add('&Edit');
  AddItem(Menu, '&Copy', @CopyChosen, 'Ctrl+C', KeyC, ModifierControl);
  AddItem(Menu, 'Select &All', @SelectAllChosen, 'Ctrl+A', KeyA, ModifierControl);
  Menu.AddSeparator;
  AddItem(Menu, '&Find...', @FindChosen, 'Ctrl+F', KeyF, ModifierControl);
  AddItem(Menu, 'Find &Next', @FindNextChosen, 'F3', NoKey, 0);
  AddItem(Menu, 'Find &Previous', @FindPreviousChosen, 'Shift+F3', NoKey, 0);
end;

procedure TPdfViewerWindow.BuildViewMenu;
var
  Menu: TMenuItem;
begin
  Menu := FMenuBar.Menu.Add('&View');
  AddItem(Menu, 'Zoom &In', @ZoomInChosen, 'Ctrl++', NoKey, 0);
  AddItem(Menu, 'Zoom &Out', @ZoomOutChosen, 'Ctrl+-', NoKey, 0);
  AddItem(Menu, '&Actual Size', @ActualSizeChosen, 'Ctrl+0', Key0, ModifierControl);
  AddItem(Menu, 'Fit &Width', @FitWidthChosen, 'Ctrl+1', Key1, ModifierControl);
  AddItem(Menu, 'Fit &Page', @FitPageChosen, 'Ctrl+2', Key1 + 1, ModifierControl);
  Menu.AddSeparator;
  FViewModeItems[ViewContinuous] := AddItem(Menu, '&Continuous', @ContinuousChosen, '', NoKey, 0);
  FViewModeItems[ViewSinglePage] := AddItem(Menu, '&Single Page', @SinglePageChosen, '', NoKey, 0);
  FViewModeItems[ViewTwoUp] := AddItem(Menu, 'T&wo Pages', @TwoPagesChosen, '', NoKey, 0);
  Menu.AddSeparator;
  AddItem(Menu, 'Rotate &Left', @RotateLeftChosen, 'Ctrl+L', KeyL, ModifierControl);
  AddItem(Menu, 'Rotate &Right', @RotateRightChosen, 'Ctrl+R', KeyR, ModifierControl);
  Menu.AddSeparator;
  FSidebarItem := AddItem(Menu, 'Si&debar', @SidebarChosen, 'F9', NoKey, 0);
  FToolBarItem := AddItem(Menu, '&Toolbar', @ToolBarChosen, '', NoKey, 0);
  FStatusBarItem := AddItem(Menu, 'Status &Bar', @StatusBarChosen, '', NoKey, 0);
end;

procedure TPdfViewerWindow.BuildGoAndHelpMenus;
var
  Menu: TMenuItem;
begin
  Menu := FMenuBar.Menu.Add('&Go');
  AddItem(Menu, '&Previous Page', @PreviousPageChosen, 'Page Up', NoKey, 0);
  AddItem(Menu, '&Next Page', @NextPageChosen, 'Page Down', NoKey, 0);
  AddItem(Menu, '&First Page', @FirstPageChosen, 'Home', NoKey, 0);
  AddItem(Menu, '&Last Page', @LastPageChosen, 'End', NoKey, 0);
  Menu.AddSeparator;
  AddItem(Menu, '&Go to Page...', @GoToPageChosen, 'Ctrl+G', KeyG, ModifierControl);
  Menu := FMenuBar.Menu.Add('&Help');
  AddItem(Menu, '&About PDF Viewer', @AboutChosen, '', NoKey, 0);
end;

function TPdfViewerWindow.AddToolIcon(const Icon, Caption, Hint: string; Handler: TControlEvent): TToolButton;
var
  Picture: LongInt;
begin
  Picture := AddThemeIcon(FImages, Icon);
  if Picture >= 0 then
    Result := FToolBar.AddImageButton(Picture, Caption, Hint, 0, Handler)
  else
  begin
    Result := FToolBar.AddButton(Caption, 0, Handler);
    Result.Hint := Hint;
  end;
  Result.ShowHint := True;
end;

procedure TPdfViewerWindow.BuildToolBar;
var
  Index: LongInt;
begin
  FImages := TImageList.Create(16, 16);
  FToolBar := TToolBar.Create(Root);
  FToolBar.Images := FImages;
  FSidebarButton := FToolBar.AddButton('Sidebar', 0, @ToolSidebar);
  FSidebarButton.IsToggle := True;
  FSidebarButton.Hint := 'Thumbnails and outline (F9)';
  FSidebarButton.ShowHint := True;
  FToolBar.AddSeparator;
  AddToolIcon('action-open', 'Open', 'Open a document (Ctrl+O)', @ToolOpen);
  FToolBar.AddSeparator;
  AddToolIcon('action-up', '', 'Previous page (Page Up)', @ToolPrevious);
  AddToolIcon('action-down', '', 'Next page (Page Down)', @ToolNext);
  FPageBox := TEditBox.Create(FToolBar);
  FPageBox.Alignment := AlignTextRight;
  FPageBox.Hint := 'Page number or label; Enter goes there (Ctrl+G)';
  FPageBox.ShowHint := True;
  FToolBar.AddControl(FPageBox, PageBoxWidth);
  FPageCountLabel := TLabel.Create(FToolBar);
  FPageCountLabel.Text := '/ 0';
  FToolBar.AddControl(FPageCountLabel, 56);
  FToolBar.AddSeparator;
  FToolBar.AddButton('-', 26, @ToolZoomOut).Hint := 'Zoom out (Ctrl+-)';
  FZoomBox := TComboBox.Create(FToolBar);
  FZoomBox.Editable := True;
  for Index := 0 to High(ZoomChoices) do
    FZoomBox.Items.Add(ZoomChoices[Index]);
  FZoomBox.OnChange := @ZoomBoxChanged;
  FZoomBox.DropDownCount := Length(ZoomChoices);
  FToolBar.AddControl(FZoomBox, ZoomBoxWidth);
  FToolBar.AddButton('+', 26, @ToolZoomIn).Hint := 'Zoom in (Ctrl++)';
  FToolBar.AddSeparator;
  FToolBar.AddButton('Rotate left', 0, @ToolRotateLeft).Hint := 'Turn the pages left (Ctrl+L)';
  FToolBar.AddButton('Rotate right', 0, @ToolRotateRight).Hint := 'Turn the pages right (Ctrl+R)';
  FToolBar.AddSeparator;
  AddToolIcon('action-find', 'Find', 'Find text (Ctrl+F)', @ToolFind);
end;

procedure TPdfViewerWindow.BuildPanels;
var
  Page: TControl;
begin
  FSidebar := TPanel.Create(Root);
  FSidebar.Align := AlignLeft;
  FSidebar.MinWidth := 120;
  FSidebarTabs := TTabControl.Create(FSidebar);
  FSidebarTabs.Align := AlignClient;
  FSidebarTabs.OnChange := @ViewWantsChanged;
  Page := FSidebarTabs.AddPage('Pages');
  FThumbnails := TPdfThumbnailList.Create(Page);
  FThumbnails.Align := AlignClient;
  FThumbnails.OnPageChosen := @ThumbnailChosen;
  FThumbnails.OnWantsChanged := @ViewWantsChanged;
  Page := FSidebarTabs.AddPage('Outline');
  FOutlineTree := TTreeView.Create(Page);
  FOutlineTree.Align := AlignClient;
  FOutlineTree.ShowLines := True;
  FOutlineTree.OnChange := @OutlineChanged;
  FSplitter := TSplitter.Create(Root);
  FSplitter.Align := AlignLeft;
  FSplitter.Pane := FSidebar;
  FSplitter.MinimumWidth := 120;
  FSplitter.MinimumRest := 240;
  FView := TPdfPageView.Create(Root);
  FView.Align := AlignClient;
  FView.OnWantsChanged := @ViewWantsChanged;
  FView.OnPageChanged := @ViewPageChanged;
  FView.OnZoomChanged := @ViewZoomChanged;
  FView.OnLink := @ViewLink;
  FView.OnSelectionChanged := @ViewSelectionChanged;
end;

{ --- State ---------------------------------------------------------------------------- }

function TPdfViewerWindow.HasDocument: Boolean;
begin
  Result := FDocument <> nil;
end;

function TPdfViewerWindow.StartFolder: string;
begin
  if FPath <> '' then
    Exit(ExtractFileDir(FPath));
  Result := GetCurrentDir;
  if Result = '' then
    Result := '/';
end;

procedure TPdfViewerWindow.UpdateTitle;
begin
  if FPath = '' then
    Title := ProgramName
  else
    Title := ExtractFileName(FPath) + ' - ' + ProgramName;
end;

procedure TPdfViewerWindow.PlaceStatusPanels;
var
  Rest: LongInt;
begin
  Rest := ClientWidth - PagePanelWidth - ZoomPanelWidth;
  if Rest < 40 then
    Rest := 40;
  FStatusBar.SetPanels([Rest, PagePanelWidth, ZoomPanelWidth]);
end;

procedure TPdfViewerWindow.Resized;
begin
  inherited Resized;
  if FStatusBar <> nil then
    PlaceStatusPanels;
end;

procedure TPdfViewerWindow.ShowStatus;
begin
  if not HasDocument then
  begin
    FStatusBar.PanelText[0] := ' Open a PDF document (Ctrl+O), or drop one here';
    FStatusBar.PanelText[1] := '';
    FStatusBar.PanelText[2] := '';
    Exit;
  end;
  if FView.HasSelection then
    FStatusBar.PanelText[0] := ' ' + IntToStr(Length(FView.SelectedText)) + ' bytes selected (Ctrl+C copies)'
  else
    FStatusBar.PanelText[0] := ' ' + FPath;
  FStatusBar.PanelText[1] := Format(' Page %d of %d', [FView.CurrentPage + 1, FView.PageCount]);
  FStatusBar.PanelText[2] := Format(' %d%%', [Round(FView.Zoom * 100)]);
end;

procedure TPdfViewerWindow.ShowPageNumber;
begin
  if not HasDocument then
  begin
    FPageBox.Text := '';
    FPageCountLabel.Text := '/ 0';
    Exit;
  end;
  FPageBox.Text := PageLabel(FDocument, FView.CurrentPage);
  FPageCountLabel.Text := '/ ' + IntToStr(FView.PageCount);
end;

procedure TPdfViewerWindow.ShowZoom;
var
  Text: string;
begin
  case FView.ZoomMode of
    ZoomFitWidth: Text := ZoomChoices[0];
    ZoomFitPage: Text := ZoomChoices[1];
  else
    Text := IntToStr(Round(FView.Zoom * 100)) + '%';
  end;
  FUpdatingZoomBox := True;
  try
    FZoomBox.Text := Text;
    if FZoomBox.EditBox <> nil then
      FZoomBox.EditBox.Text := Text;
  finally
    FUpdatingZoomBox := False;
  end;
end;

{ --- Rendering ------------------------------------------------------------------------ }

procedure TPdfViewerWindow.UpdateWants;
var
  Requests: TRenderRequests;
begin
  if FRenderer = nil then
    Exit;
  Requests := nil;
  FView.CollectWants(Requests);
  if FSidebar.Visible and (FSidebarTabs.PageIndex = 0) then
    FThumbnails.CollectWants(Requests);
  FRenderer.Want(Requests);
end;

procedure TPdfViewerWindow.ViewWantsChanged(Sender: TControl);
begin
  UpdateWants;
end;

procedure TPdfViewerWindow.PageRendered(Job: TRenderJob);
var
  PageIndex: LongInt;
  Thumbnail: Boolean;
begin
  PageIndex := Job.Request.PageIndex;
  Thumbnail := Job.Request.Thumbnail;
  FCache.Store(Job);
  if Thumbnail then
    FThumbnails.PageRendered(PageIndex)
  else
    FView.PageRendered(PageIndex);
end;

{ --- The view's news ----------------------------------------------------------------- }

procedure TPdfViewerWindow.ViewPageChanged(Sender: TControl);
begin
  ShowPageNumber;
  ShowStatus;
  FThumbnails.SetCurrent(FView.CurrentPage);
end;

procedure TPdfViewerWindow.ViewZoomChanged(Sender: TControl);
begin
  ShowZoom;
  ShowStatus;
  Say(Format('zoom %d%%', [Round(FView.Zoom * 100)]));
end;

procedure TPdfViewerWindow.ViewSelectionChanged(Sender: TControl);
begin
  ShowStatus;
end;

procedure TPdfViewerWindow.ViewLink(Sender: TObject; const Link: TPdfLink);
begin
  case Link.Kind of
    LinkDestination:
      begin
        Say(Format('link page %d', [Link.Destination.PageIndex + 1]));
        FView.GoToDestination(Link.Destination);
      end;
    LinkUri:
      if Link.Uri <> '' then
      begin
        Say('link ' + Link.Uri);
        if not OpenUrl(Link.Uri) then
          ShowMessageBox(ProgramName, 'Cannot open ' + Link.Uri, MessageOk, SignError, Self);
      end;
    LinkNamedAction: RunNamedAction(Link.ActionName);
  end;
end;

procedure TPdfViewerWindow.RunNamedAction(const Name: string);
begin
  Say('action ' + Name);
  if Name = 'NextPage' then
    FView.GoToPage(FView.CurrentPage + 1)
  else if Name = 'PrevPage' then
    FView.GoToPage(FView.CurrentPage - 1)
  else if Name = 'FirstPage' then
    FView.GoToPage(0)
  else if Name = 'LastPage' then
    FView.GoToPage(FView.PageCount - 1);
end;

procedure TPdfViewerWindow.ThumbnailChosen(Sender: TObject; PageIndex: LongInt);
begin
  FView.GoToPage(PageIndex);
end;

procedure TPdfViewerWindow.OutlineChanged(Sender: TControl);
var
  Item: TPdfOutlineItem;
begin
  if FUpdatingOutline then
    Exit;
  Item := OutlineItemOf(FOutlineTree.Selected);
  if Item = nil then
    Exit;
  if Item.Destination.PageIndex >= 0 then
  begin
    Say(Format('outline %s page %d', [Item.Title, Item.Destination.PageIndex + 1]));
    FView.GoToDestination(Item.Destination);
  end
  else if Item.Uri <> '' then
    OpenUrl(Item.Uri);
end;

{$include PdfViewer.MainWindow.Document.inc}
{$include PdfViewer.MainWindow.Commands.inc}

end.
