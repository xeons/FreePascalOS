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
  TPdfViewerWindow's document (included by PdfViewer.MainWindow):
  opening one (asking for its password when it has one), what goes
  with it (the font cache, the render queue, the text, the outline,
  the page labels) and closing it again. The render queue's thread is
  stopped before anything it uses goes.
}

procedure TPdfViewerWindow.CloseDocument;
begin
  FSearchTimer.Enabled := False;
  { The thread first: it uses the document and the fonts. }
  FreeAndNil(FRenderer);
  FView.ShowDocument(nil, nil, nil);
  FThumbnails.ShowDocument(nil, nil, []);
  FUpdatingOutline := True;
  try
    FillOutline(FOutlineTree, nil);
  finally
    FUpdatingOutline := False;
  end;
  FreeAndNil(FTexts);
  FreeAndNil(FOutline);
  FCache.Clear;
  FreeAndNil(FFonts);
  FreeAndNil(FDocument);
  FPath := '';
  if FFindBar <> nil then
    FFindBar.ShowStatus('');
end;

function OpenProblemText(Outcome: TPdfOpenResult): string;
begin
  case Outcome of
    OpenUnsupportedEncryption: Result := 'it is encrypted in a way the system cannot read';
  else
    Result := 'it is not a PDF document, or it is damaged beyond repair';
  end;
end;

function TPdfViewerWindow.OpenDocument(const Path: string; FirstPage: LongInt): Boolean;
var
  FullPath: string;
  Opened: TPdfDocument;
  Outcome: TPdfOpenResult;
  Labels: array of string;
  Index: LongInt;
begin
  Result := False;
  FullPath := CombinePath(StartFolder, Path);
  Opened := TPdfDocument.Create;
  try
    Outcome := Opened.OpenFile(FullPath);
  except
    on Exception do
      Outcome := OpenFailed;
  end;
  if Outcome = OpenNeedsPassword then
  begin
    if not AskForPassword(Self, Opened, ExtractFileName(FullPath)) then
    begin
      Opened.Free;
      Exit;
    end;
    Outcome := OpenSucceeded;
  end;
  if (Outcome <> OpenSucceeded) or (Opened.PageCount = 0) then
  begin
    Opened.Free;
    Say('error ' + FullPath + ': ' + OpenProblemText(Outcome));
    ShowMessageBox(ProgramName, 'Cannot open ' + FullPath + ':'#10 + OpenProblemText(Outcome), MessageOk,
      SignError, Self);
    Exit;
  end;
  CloseDocument;
  FDocument := Opened;
  FPath := FullPath;
  FFonts := TPdfFontCache.Create(FDocument);
  FTexts := TDocumentTexts.Create(FDocument, FFonts);
  FTexts.Query := FFindBar.Query;
  FRenderer := TPageRenderer.Create(FDocument, FFonts);
  FRenderer.OnRendered := @PageRendered;
  try
    FOutline := LoadOutline(FDocument);
  except
    on Exception do
      FOutline := nil;
  end;
  FUpdatingOutline := True;
  try
    FillOutline(FOutlineTree, FOutline);
  finally
    FUpdatingOutline := False;
  end;
  Labels := nil;
  SetLength(Labels, FDocument.PageCount);
  for Index := 0 to High(Labels) do
    Labels[Index] := PageLabel(FDocument, Index);
  FThumbnails.ShowDocument(FDocument, FCache, Labels);
  FView.ShowDocument(FDocument, FCache, FTexts);
  { The outline first when the document has one. }
  if FOutline <> nil then
    FSidebarTabs.PageIndex := 1
  else
    FSidebarTabs.PageIndex := 0;
  FView.GoToPage(FirstPage - 1);
  RememberRecentFile(FullPath);
  { Among the recent documents of the viewer's menu on the taskbar. }
  NoteOpenedHere(FullPath, '');
  UpdateTitle;
  ShowPageNumber;
  ShowZoom;
  ShowStatus;
  FocusControl(FView);
  UpdateWants;
  Say(Format('opened %s pages %d, version %s, outline %s', [FullPath, FDocument.PageCount, FDocument.Version,
    OnOff[FOutline <> nil]]));
  Result := True;
end;
