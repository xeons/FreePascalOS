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
  @counter-style in list markers and counter() (CSS Counter Styles 3).
}
unit WebLayoutTest.CounterStyles;

{$mode objfpc}
{$H+}

interface

procedure CheckCounterStyles;

implementation

uses
  SysUtils, TestChecks, Web.Dom, Web.Layout.Document, Web.Layout.Boxes, WebLayoutTest.Pages;

{ The generated text under the first box with Flag in Box's subtree. }
function GeneratedTextOf(Box: TLayoutBox; Flag: TBoxFlag): string;
var
  Child: TLayoutBox;
begin
  Result := '';
  if Box = nil then
    Exit;
  if Flag in Box.Flags then
  begin
    Child := Box.FirstChild;
    while Child <> nil do
    begin
      if (Child is TTextBox) and TTextBox(Child).IsGenerated then
        Exit(TTextBox(Child).GeneratedText);
      Child := Child.NextSibling;
    end;
  end;
  Child := Box.FirstChild;
  while (Child <> nil) and (Result = '') do
  begin
    Result := GeneratedTextOf(Child, Flag);
    Child := Child.NextSibling;
  end;
end;

procedure CheckText(const Actual, Expected, Name: string);
begin
  Check(Actual = Expected, 'counter styles: ' + Name + ' ("' + Actual + '")');
end;

procedure CheckCounterStyles;
var
  Document: TDocument;
  Layout: TDocumentLayout;
begin
  Layout := LayoutText('<!doctype html><style>@counter-style paren { system: extends decimal; prefix: "(";' +
    ' suffix: ") " } @counter-style stars { system: symbolic; symbols: "*" }' +
    ' ol { list-style-type: paren } p::before { content: counter(x, stars) }' +
    ' p { counter-reset: x 3 }</style><ol start=7><li id=item>a</li></ol><p id=para>b</p>', 400, Document);
  try
    CheckText(GeneratedTextOf(Layout.BoxOf(Document.GetElementById('item')), bfMarker), '(7) ',
      'a list marker in an author style');
    CheckText(GeneratedTextOf(Layout.BoxOf(Document.GetElementById('para')), bfBefore), '***',
      'counter() in an author style');
  finally
    FreeLayout(Layout, Document);
  end;
end;

end.
