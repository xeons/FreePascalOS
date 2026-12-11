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

{ Printing (WebView.PrintJob): the page's own layout printed for print
  media between beforeprint and afterprint, then laid out for the screen
  again where it was. window.print() comes to OnPrintRequested. }

procedure TWebEngineView.ScriptPrint;
begin
  if Assigned(FOnPrintRequested) then
    FOnPrintRequested(Self);
end;

procedure TWebEngineView.FirePrintEvent(const EventType: string);
begin
  if (FExecutor is TPageScriptExecutor) and FScriptingEnabled and (FDocument <> nil) then
    TPageScriptExecutor(FExecutor).FireWindowEvent(FDocument, EventType);
end;

function TWebEngineView.PrintToPdf(constref Settings: TPrintSettings; out PageCount: Integer): TBytes;
var
  Output: TPrintOutput;
  ScrollX, ScrollY: Single;
begin
  Result := nil;
  PageCount := 0;
  if (FLayout = nil) or (FDocument = nil) then
    Exit;
  FirePrintEvent('beforeprint');
  { A listener may have changed the page (or left it). }
  if (FLayout = nil) or (FDocument = nil) then
    Exit;
  FLayout.GetScrollOffset(nil, ScrollX, ScrollY);
  if FLayout.NeedsUpdate then
    FLayout.Update;
  Output := PrintLayoutToPdf(FLayout, Settings, FTitle, FUrl);
  Result := Output.Pdf;
  PageCount := Output.PageCount;
  UpdateLayout(True);
  ScrollViewportTo(ScrollX, ScrollY);
  InvalidateViewport;
  FirePrintEvent('afterprint');
end;
