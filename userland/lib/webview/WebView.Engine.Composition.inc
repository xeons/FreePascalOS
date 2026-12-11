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

{ WebView.Engine: text an input method composes in the focused field
  (WebView.Composition); the caret painter underlines it. }

procedure TWebEngineView.SetCompositionText(const Composed: string);
begin
  if (FFocusedElement = nil) or not FFocusedElement.IsConnected then
    Exit;
  FComposition.Update(FFocusedElement, Composed);
  InvalidateViewport;
  RequestFrame;
  PostWake;
end;

procedure TWebEngineView.CommitCompositionText(const Composed: string);
begin
  { A commit with nothing composed puts the text in all at once. }
  if not FComposition.Active and (Composed <> '') and (FFocusedElement <> nil) then
    FComposition.Update(FFocusedElement, Composed);
  FComposition.Commit(Composed);
  InvalidateViewport;
  RequestFrame;
  PostWake;
end;

procedure TWebEngineView.CancelCompositionText;
begin
  FComposition.Cancel;
  InvalidateViewport;
  RequestFrame;
  PostWake;
end;

function TWebEngineView.IsComposing: Boolean;
begin
  Result := FComposition.Active;
end;
