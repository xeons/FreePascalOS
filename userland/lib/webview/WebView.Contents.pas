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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{ Everything in libwebview.so (the build compiles this unit). }
unit WebView.Contents;

{$mode objfpc}
{$H+}

interface

uses
  WebView.Types,
  WebView.Network,
  WebView.Zoom,
  WebView.Sites,
  WebView.TextIndex,
  WebView.SelectionMapping,
  WebView.Elements,
  WebView.Forms,
  WebView.PickerValues,
  WebView.FormPickers,
  WebView.PickerWindows,
  WebView.PageInfo,
  WebView.PrintSettings,
  WebView.PageRules,
  WebView.PrintPagination,
  WebView.PrintPdf,
  WebView.PrintJob,
  WebView.PrintWire,
  WebView.DirtyAreas,
  WebView.ContentBlocking,
  WebView.ContentBlocking.Pages,
  WebView.BlockedElements,
  WebView.Engine,
  WebView.ContentProcess,
  WebView.NetworkService,
  WebView.NetworkSockets,
  WebView.ContentIo,
  WebView.ContentTeardown,
  WebView.ContentProcesses,
  WebView.PromptSheet,
  WebView.RecoveryPanels,
  WebView.RemoteFrames,
  WebView.Control;

implementation

end.
