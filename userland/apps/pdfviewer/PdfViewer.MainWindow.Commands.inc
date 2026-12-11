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
  TPdfViewerWindow's commands (included by PdfViewer.MainWindow): the
  menus, the toolbar, the page box and the zoom box, finding, the
  settings, dropped files and the window's own keys.
}

{ --- Panels and modes ----------------------------------------------------------------- }

procedure TPdfViewerWindow.SetSidebarShown(Shown: Boolean);
begin
  FSidebar.Visible := Shown;
  FSplitter.Visible := Shown;
  FSidebarItem.Checked := Shown;
  FSidebarButton.Down := Shown;
  UpdateWants;
end;

procedure TPdfViewerWindow.SetViewMode(Mode: TPageViewMode);
var
  Each: TPageViewMode;
begin
  FView.SetViewMode(Mode);
  for Each := Low(TPageViewMode) to High(TPageViewMode) do
  begin
    FViewModeItems[Each].Checked := Each = Mode;
    FViewModeItems[Each].CheckMark := MenuCheckDot;
  end;
end;

procedure TPdfViewerWindow.ApplySettings;
var
  Settings: TPdfViewerSettings;
begin
  Settings := RememberedSettings;
  if Settings.SidebarShown <> FSidebar.Visible then
    SetSidebarShown(Settings.SidebarShown);
  FToolBar.Visible := Settings.ToolBarShown;
  FToolBarItem.Checked := Settings.ToolBarShown;
  FStatusBar.Visible := Settings.StatusBarShown;
  FStatusBarItem.Checked := Settings.StatusBarShown;
end;

procedure TPdfViewerWindow.SettingsChanged(const Group: string; const Changes: TSettingChanges);
begin
  ApplySettings;
end;

{ --- Zoom box and page box ---------------------------------------------------------- }

procedure TPdfViewerWindow.ApplyZoomText(const Text: string);
var
  Digits: string;
  Percent: LongInt;
begin
  if SameText(Text, ZoomChoices[0]) then
    FView.FitWidth
  else if SameText(Text, ZoomChoices[1]) then
    FView.FitPage
  else
  begin
    Digits := Trim(StringReplace(Text, '%', '', [rfReplaceAll]));
    if TryStrToInt(Digits, Percent) and (Percent > 0) then
      FView.SetZoomFactor(Percent / 100)
    else
      ShowZoom;
  end;
  FocusControl(FView);
end;

{ An item chosen (or typed in full) applies at once; other typing waits
  for Enter. }
procedure TPdfViewerWindow.ZoomBoxChanged(Sender: TControl);
begin
  if FUpdatingZoomBox or (FZoomBox.ItemIndex < 0) then
    Exit;
  ApplyZoomText(FZoomBox.Items[FZoomBox.ItemIndex]);
end;

procedure TPdfViewerWindow.EnterPageNumber;
var
  Target: LongInt;
begin
  if not HasDocument then
    Exit;
  Target := FindPageByLabel(FDocument, Trim(FPageBox.Text));
  if Target < 0 then
  begin
    { Not a page: back to the current one. }
    ShowPageNumber;
    FPageBox.SelectAll;
    Exit;
  end;
  Say(Format('go page %d', [Target + 1]));
  FView.GoToPage(Target);
  FocusControl(FView);
end;

{ --- Finding ------------------------------------------------------------------------- }

procedure TPdfViewerWindow.ShowFindBar;
begin
  FFindBar.Visible := True;
  FFindBar.FocusQuery;
end;

procedure TPdfViewerWindow.HideFindBar;
begin
  FSearchTimer.Enabled := False;
  FFindBar.Visible := False;
  if FTexts <> nil then
  begin
    FTexts.Query := '';
    FView.FindHighlightsChanged;
  end;
  FocusControl(FView);
end;

procedure TPdfViewerWindow.ShowSearchOutcome(Outcome: TSearchOutcome);
var
  Count: LongInt;
begin
  FSearchTimer.Enabled := Outcome = SearchPending;
  case Outcome of
    SearchFound:
      begin
        FView.ShowCurrentMatch;
        Count := Length(FTexts.MatchesOf(FTexts.CurrentPage));
        FFindBar.ShowStatus(Format('Page %s: %d of %d', [PageLabel(FDocument, FTexts.CurrentPage),
          FTexts.CurrentIndex + 1, Count]));
        Say(Format('found page %d match %d', [FTexts.CurrentPage + 1, FTexts.CurrentIndex + 1]));
      end;
    SearchNotFound:
      begin
        FView.FindHighlightsChanged;
        if FTexts.Query = '' then
          FFindBar.ShowStatus('')
        else
        begin
          FFindBar.ShowStatus('Not found');
          Say('not found ' + FTexts.Query);
        end;
      end;
    SearchPending: FFindBar.ShowStatus('Searching...');
  end;
end;

procedure TPdfViewerWindow.FindQueryChanged(Sender: TControl);
begin
  if FTexts = nil then
    Exit;
  FTexts.Query := FFindBar.Query;
  FView.FindHighlightsChanged;
  ShowSearchOutcome(FTexts.StartSearch(True, FView.CurrentPage, SearchSlice));
end;

procedure TPdfViewerWindow.FindStep(Sender: TObject; Forward: Boolean);
begin
  if FTexts = nil then
    Exit;
  if not FFindBar.Visible then
  begin
    ShowFindBar;
    Exit;
  end;
  FTexts.Query := FFindBar.Query;
  ShowSearchOutcome(FTexts.StartSearch(Forward, FView.CurrentPage, SearchSlice));
end;

procedure TPdfViewerWindow.FindClosed(Sender: TControl);
begin
  HideFindBar;
end;

procedure TPdfViewerWindow.SearchTimerFired(Sender: TTimer);
begin
  if FTexts = nil then
  begin
    FSearchTimer.Enabled := False;
    Exit;
  end;
  ShowSearchOutcome(FTexts.Resume(SearchSlice));
end;

procedure TPdfViewerWindow.CopySelection;
var
  Text: string;
begin
  { The find bar's and the page box's own text first. }
  if FocusedControl is TEditBox then
  begin
    TEditBox(FocusedControl).CopyToClipboard;
    Exit;
  end;
  Text := FView.SelectedText;
  if Text = '' then
    Exit;
  SetClipboardText(Text);
  Say(Format('copied %d bytes', [Length(Text)]));
end;

{ --- Dropped files ------------------------------------------------------------------- }

procedure TPdfViewerWindow.RootDragOver(Sender: TControl; Data: TDragData; X, Y: LongInt; Modifiers: LongWord;
  var Effect: TDropEffect);
begin
  if Data.Format = DragFormatFileList then
    Effect := DropCopy;
end;

procedure TPdfViewerWindow.RootDragDrop(Sender: TControl; Data: TDragData; X, Y: LongInt; Effect: TDropEffect);
var
  Paths: TStringList;
  Action: TFileListAction;
begin
  Paths := TStringList.Create;
  try
    if DecodeFileList(Data.Text, Action, Paths) and (Paths.Count > 0) then
    begin
      Say('dropped ' + Paths[0]);
      OpenDocument(Paths[0]);
    end;
  finally
    Paths.Free;
  end;
end;

procedure TPdfViewerWindow.ThumbnailButtonPressed(Sender: TWindow; Number: LongWord);
begin
  if Number = PreviousButton then
    FView.GoToPage(FView.CurrentPage - 1)
  else if Number = NextButton then
    FView.GoToPage(FView.CurrentPage + 1);
end;

{ --- Menu commands ------------------------------------------------------------------- }

procedure TPdfViewerWindow.RecentOpening(Item: TMenuItem);
var
  Recent: TStringArray;
  Index: LongInt;
  Entry: TMenuItem;
begin
  FRecentMenu.Clear;
  Recent := RememberedSettings.RecentFiles;
  for Index := 0 to High(Recent) do
  begin
    Entry := FRecentMenu.Add(Format('&%d %s', [(Index + 1) mod 10, ExtractFileName(Recent[Index])]), @RecentChosen);
    Entry.Tag := Index;
  end;
  if Length(Recent) = 0 then
    FRecentMenu.Add('(none)').Enabled := False
  else
  begin
    FRecentMenu.AddSeparator;
    FRecentMenu.Add('&Clear Recent Files', @ClearRecentChosen);
  end;
end;

procedure TPdfViewerWindow.RecentChosen(Item: TMenuItem);
var
  Recent: TStringArray;
begin
  Recent := RememberedSettings.RecentFiles;
  if (Item.Tag >= 0) and (Item.Tag <= High(Recent)) then
    OpenDocument(Recent[Item.Tag]);
end;

procedure TPdfViewerWindow.ClearRecentChosen(Item: TMenuItem);
begin
  ForgetRecentFiles;
end;

procedure TPdfViewerWindow.OpenChosen(Item: TMenuItem);
var
  Chosen: string;
begin
  if ChooseFileToOpen('Open', StartFolder, OpenFilter, Chosen) then
    OpenDocument(Chosen);
end;

procedure TPdfViewerWindow.PropertiesChosen(Item: TMenuItem);
begin
  if HasDocument then
    ShowDocumentProperties(Self, FDocument, FPath, FView.CurrentPage);
end;

procedure TPdfViewerWindow.CloseChosen(Item: TMenuItem);
begin
  CloseDocument;
  UpdateTitle;
  ShowPageNumber;
  ShowStatus;
end;

procedure TPdfViewerWindow.ExitChosen(Item: TMenuItem);
begin
  CloseRequested;
end;

procedure TPdfViewerWindow.CopyChosen(Item: TMenuItem);
begin
  CopySelection;
end;

procedure TPdfViewerWindow.SelectAllChosen(Item: TMenuItem);
begin
  if FocusedControl is TEditBox then
    TEditBox(FocusedControl).SelectAll
  else
  begin
    FView.SelectAllOfPage;
    ShowStatus;
  end;
end;

procedure TPdfViewerWindow.FindChosen(Item: TMenuItem);
begin
  ShowFindBar;
end;

procedure TPdfViewerWindow.FindNextChosen(Item: TMenuItem);
begin
  FindStep(nil, True);
end;

procedure TPdfViewerWindow.FindPreviousChosen(Item: TMenuItem);
begin
  FindStep(nil, False);
end;

procedure TPdfViewerWindow.ZoomInChosen(Item: TMenuItem);
begin
  FView.ZoomIn;
end;

procedure TPdfViewerWindow.ZoomOutChosen(Item: TMenuItem);
begin
  FView.ZoomOut;
end;

procedure TPdfViewerWindow.ActualSizeChosen(Item: TMenuItem);
begin
  FView.SetZoomFactor(1);
end;

procedure TPdfViewerWindow.FitWidthChosen(Item: TMenuItem);
begin
  FView.FitWidth;
end;

procedure TPdfViewerWindow.FitPageChosen(Item: TMenuItem);
begin
  FView.FitPage;
end;

procedure TPdfViewerWindow.ContinuousChosen(Item: TMenuItem);
begin
  SetViewMode(ViewContinuous);
  RememberViewMode(ViewContinuous);
end;

procedure TPdfViewerWindow.SinglePageChosen(Item: TMenuItem);
begin
  SetViewMode(ViewSinglePage);
  RememberViewMode(ViewSinglePage);
end;

procedure TPdfViewerWindow.TwoPagesChosen(Item: TMenuItem);
begin
  SetViewMode(ViewTwoUp);
  RememberViewMode(ViewTwoUp);
end;

procedure TPdfViewerWindow.RotateLeftChosen(Item: TMenuItem);
begin
  FView.Rotate(-90);
  FThumbnails.SetRotation(FView.Rotation);
  Say('rotation ' + IntToStr(FView.Rotation));
end;

procedure TPdfViewerWindow.RotateRightChosen(Item: TMenuItem);
begin
  FView.Rotate(90);
  FThumbnails.SetRotation(FView.Rotation);
  Say('rotation ' + IntToStr(FView.Rotation));
end;

procedure TPdfViewerWindow.SidebarChosen(Item: TMenuItem);
var
  Shown: Boolean;
begin
  Shown := not FSidebar.Visible;
  SetSidebarShown(Shown);
  RememberSidebarShown(Shown);
end;

procedure TPdfViewerWindow.ToolBarChosen(Item: TMenuItem);
begin
  FToolBar.Visible := not FToolBar.Visible;
  FToolBarItem.Checked := FToolBar.Visible;
  RememberToolBarShown(FToolBar.Visible);
end;

procedure TPdfViewerWindow.StatusBarChosen(Item: TMenuItem);
begin
  FStatusBar.Visible := not FStatusBar.Visible;
  FStatusBarItem.Checked := FStatusBar.Visible;
  RememberStatusBarShown(FStatusBar.Visible);
end;

procedure TPdfViewerWindow.PreviousPageChosen(Item: TMenuItem);
begin
  FView.GoToPage(FView.CurrentPage - 1);
end;

procedure TPdfViewerWindow.NextPageChosen(Item: TMenuItem);
begin
  FView.GoToPage(FView.CurrentPage + 1);
end;

procedure TPdfViewerWindow.FirstPageChosen(Item: TMenuItem);
begin
  FView.GoToPage(0);
end;

procedure TPdfViewerWindow.LastPageChosen(Item: TMenuItem);
begin
  FView.GoToPage(FView.PageCount - 1);
end;

procedure TPdfViewerWindow.GoToPageChosen(Item: TMenuItem);
begin
  FToolBar.Visible := True;
  FocusControl(FPageBox);
  FPageBox.SelectAll;
end;

procedure TPdfViewerWindow.AboutChosen(Item: TMenuItem);
begin
  ShowMessageBox('About PDF Viewer', 'PDF Viewer'#10'Reads PDF documents on FreePascalOS with libpdf.', MessageOk,
    SignInformation, Self);
end;

procedure TPdfViewerWindow.ToolSidebar(Sender: TControl);
begin
  SidebarChosen(nil);
end;

procedure TPdfViewerWindow.ToolOpen(Sender: TControl);
begin
  OpenChosen(nil);
end;

procedure TPdfViewerWindow.ToolPrevious(Sender: TControl);
begin
  PreviousPageChosen(nil);
end;

procedure TPdfViewerWindow.ToolNext(Sender: TControl);
begin
  NextPageChosen(nil);
end;

procedure TPdfViewerWindow.ToolZoomIn(Sender: TControl);
begin
  FView.ZoomIn;
end;

procedure TPdfViewerWindow.ToolZoomOut(Sender: TControl);
begin
  FView.ZoomOut;
end;

procedure TPdfViewerWindow.ToolRotateLeft(Sender: TControl);
begin
  RotateLeftChosen(nil);
end;

procedure TPdfViewerWindow.ToolRotateRight(Sender: TControl);
begin
  RotateRightChosen(nil);
end;

procedure TPdfViewerWindow.ToolFind(Sender: TControl);
begin
  ShowFindBar;
end;

{ --- Keys --------------------------------------------------------------------------- }

{ What the menus' accelerators leave: Ctrl with plus and minus (either
  row), F3 and Shift+F3, F9, Enter in the page and zoom boxes, Escape
  closing the find bar. }
procedure TPdfViewerWindow.KeyDown(Code, Character, Modifiers: LongWord);
var
  Handled: Boolean;
  Control: Boolean;
begin
  Handled := False;
  Control := (Modifiers and ModifierControl) <> 0;
  if (Popup = nil) and not ((MenuBar <> nil) and MenuBar.InMenuMode) then
  begin
    Handled := True;
    if Control and ((Code = KeyEquals) or (Code = KeyNumpadPlus) or (Character = Ord('+'))) then
      FView.ZoomIn
    else if Control and ((Code = KeyMinus) or (Code = KeyNumpadMinus)) then
      FView.ZoomOut
    else if Code = KeyF3 then
      FindStep(nil, (Modifiers and ModifierShift) = 0)
    else if (Code = KeyF9) and not Control then
      SidebarChosen(nil)
    else if IsEnterKey(Code) and (FocusedControl = FPageBox) then
      EnterPageNumber
    else if IsEnterKey(Code) and (FZoomBox.EditBox <> nil) and (FocusedControl = FZoomBox.EditBox) then
      ApplyZoomText(FZoomBox.EditBox.Text)
    else if (Code = KeyEscape) and FFindBar.Visible then
      HideFindBar
    else if (Code = KeyEscape) and ((FocusedControl = FPageBox) or (FocusedControl = FZoomBox.EditBox)) then
    begin
      ShowPageNumber;
      ShowZoom;
      FocusControl(FView);
    end
    else if (Code = KeyEscape) and FView.HasSelection then
    begin
      FView.ClearSelection;
      ShowStatus;
    end
    else
      Handled := False;
  end;
  if not Handled then
    inherited KeyDown(Code, Character, Modifiers);
end;

procedure TPdfViewerWindow.CloseRequested;
begin
  if FSidebar.Visible then
    RememberSidebarWidth(Unscaled(RectangleWidth(FSidebar.PixelBounds)));
  CloseDocument;
  FlushClipboard;
  Say('exit');
  QuitMessageLoop(0);
end;
