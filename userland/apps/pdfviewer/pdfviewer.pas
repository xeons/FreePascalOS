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
  pdfviewer - read PDF documents

  pdfviewer [FILE [PAGE]]

  A window showing a PDF document's pages (rendered by libpdf on a
  thread of their own, kept in a cache): continuous, a page at a time
  or two side by side; fitted to the width or the page or zoomed (10 %
  to 400 %: Ctrl+plus, Ctrl+minus, Ctrl+wheel about the pointer, the
  zoom box); turned in quarter turns (Ctrl+L, Ctrl+R). A sidebar (F9)
  has the page thumbnails and the outline; links go to their place in
  the document or open in the browser; text is selected by dragging and
  copied (Ctrl+C, Ctrl+A for the page's text); Ctrl+F finds text, every
  match highlighted (F3 and Shift+F3, Enter and Shift+Enter go through
  them). The page box takes a number or a page label (Ctrl+G); Home,
  End, Page Up, Page Down, Space and the arrows move about. A protected
  document asks for its password. FILE is shown at start, at page PAGE
  (1-based); files dropped on the window are shown too, and Files
  opens .pdf files here.

  Prints what happens, a line each:

    settings sidebar on|off, toolbar on|off, status-bar on|off
    opened PATH pages N, version V, outline on|off
    error PATH: REASON      a file that could not be opened
    zoom PERCENT%, rotation DEGREES, go page N, link page N, link URI,
      outline TITLE page N, action NAME, found page N match M,
      not found QUERY, copied N bytes, password accepted|wrong|cancelled,
      properties N rows, dropped PATH, launched PROGRAM, open-url URL
    exit

  The units are in userland/apps/pdfviewer: PdfViewer.PageLayout (where
  pages go), PdfViewer.PageMapping (page, text and view places),
  PdfViewer.RenderQueue (the rendering thread), PdfViewer.PageCache,
  PdfViewer.TextSearch, PdfViewer.PageView, PdfViewer.Thumbnails,
  PdfViewer.OutlineTree, PdfViewer.FindBar, PdfViewer.PasswordDialog,
  PdfViewer.Properties, PdfViewer.Launching, PdfViewer.MainWindow,
  PdfViewer.Settings and PdfViewer.Output.
}
program PdfViewer;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Windowing.Windows,
  PdfViewer.MainWindow;

var
  Window: TPdfViewerWindow;
  FirstPage: LongInt;
begin
  Window := TPdfViewerWindow.Create;
  Window.Show;
  if ParamCount >= 1 then
  begin
    FirstPage := 1;
    if ParamCount >= 2 then
      FirstPage := StrToIntDef(ParamStr(2), 1);
    Window.OpenDocument(ParamStr(1), FirstPage);
  end;
  RunMessageLoop;
end.
