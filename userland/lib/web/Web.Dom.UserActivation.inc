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

{
  Web.Dom: user activation's part in the DOM (HTML "user activation").
  A trusted activation triggering input event (TEvent.
  TriggersUserActivation) about to be dispatched at a node tells the
  node document's observers (UserActivationTriggered); the script
  context, which is the window, keeps the activation and spreads it to
  the frames around it.
}

procedure TDocumentObserver.UserActivationTriggered(Document: TDocument);
begin
end;

procedure TNode.UserActivationTriggered;
begin
  if Self is TDocument then
    TDocument(Self).NotifyUserActivation
  else if FOwnerDocument <> nil then
    FOwnerDocument.NotifyUserActivation;
end;

procedure TDocument.NotifyUserActivation;
var
  Index: Integer;
begin
  for Index := 0 to High(FObservers) do
    if FObservers[Index] <> nil then
      FObservers[Index].UserActivationTriggered(Self);
end;
