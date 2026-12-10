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
  Elements whose resource the content blocker refused: a blocked image or
  frame document collapses, as uBO's domCollapser does; an image held
  back by "no-large-media" shows a placeholder that loads it when
  clicked (uBO's load-large-media-interactive). Their loader hands them
  to BlockedElementHandler (WebView.BlockedElements, which hides or marks
  them with user sheet rules). nil: nothing happens to them.
}
unit Web.Loading.BlockedElements;

{$mode objfpc}
{$H+}

interface

uses
  Web.Dom;

type
  TBlockedElementHandler = class
  public
    procedure Collapse(Element: TElement); virtual; abstract;
    procedure HoldLargeMedia(Element: TElement); virtual; abstract;
  end;

var
  BlockedElementHandler: TBlockedElementHandler;

{ What the element's fetch failing with ErrorText (its network error)
  does to it, when the content blocker refused the resource. }
procedure HandleRefusedResource(Element: TElement; const ErrorText: string);

implementation

uses
  Web.Fetch.BlockingHook;

procedure HandleRefusedResource(Element: TElement; const ErrorText: string);
begin
  if (BlockedElementHandler = nil) or (Element = nil) then
    Exit;
  if IsContentBlockerError(ErrorText) then
    BlockedElementHandler.Collapse(Element)
  else if IsLargeMediaError(ErrorText) then
    BlockedElementHandler.HoldLargeMedia(Element);
end;

end.
