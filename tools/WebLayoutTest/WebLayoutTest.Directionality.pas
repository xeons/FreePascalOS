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
  The dir attribute through the user agent sheet's :dir() rules: dir=auto
  takes the first strong character of the element's text (ltr with
  none, skipping descendants with a dir of their own), follows text
  added and changed below it, and a shadow tree's top elements take
  their host's directionality (:dir() inside the shadow tree).
}
unit WebLayoutTest.Directionality;

{$mode objfpc}
{$H+}

interface

procedure CheckDirectionality;

implementation

uses
  SysUtils, TestChecks, Web.Dom, Web.Layout.Document, Css.Selectors, Css.ComputedStyle, Css.PropertyIds,
  WebLayoutTest.Pages;

const
  Hebrew = #$D7#$90;
  DirectionPage =
    '<!doctype html><body><div dir=rtl>' +
    '<p dir=auto id=empty></p>' +
    '<p dir=auto id=latin>123 abc</p>' +
    '<p dir=auto id=skipped><span dir=ltr>abc</span>' + Hebrew + '</p>' +
    '<p dir=auto id=nested><span><b id=deep></b></span></p>' +
    '</div><div id=host dir=rtl></div></body>';

function ComputedValue(Layout: TDocumentLayout; Element: TElement; Id: TCssPropertyId): string;
var
  Style: TCssComputedStyle;
begin
  Layout.Update;
  Style := Layout.Styler.StyleForScript(Element, peNone);
  if Style = nil then
    Exit('');
  Result := Style.SerializeProperty(Id);
  Style.Release;
end;

procedure CheckDirectionality;
var
  Document: TDocument;
  Layout: TDocumentLayout;
  Shadow: TShadowRoot;
  Paragraph, StyleElement: TElement;

  function Direction(const Id: string): string;
  begin
    Result := ComputedValue(Layout, Document.GetElementById(Id), cpDirection);
  end;

begin
  Layout := LayoutText(DirectionPage, 600, Document);
  try
    Check(Direction('empty') = 'ltr', 'dir: auto without a strong character is ltr');
    Check(Direction('latin') = 'ltr', 'dir: auto from the first strong character');
    Check(Direction('skipped') = 'rtl', 'dir: auto skips descendants with a dir of their own');
    Document.GetElementById('empty').AppendChild(Document.CreateTextNode('. ' + Hebrew));
    Check(Direction('empty') = 'rtl', 'dir: auto follows added text');
    TText(Document.GetElementById('latin').FirstChild).Data := '123 ' + Hebrew;
    Check(Direction('latin') = 'rtl', 'dir: auto follows changed text');
    Document.GetElementById('deep').AppendChild(Document.CreateTextNode(Hebrew));
    Check(Direction('nested') = 'rtl', 'dir: auto follows text added deeper down');
    Document.GetElementById('skipped').FirstElementChild.RemoveAttribute('dir');
    Check(Direction('skipped') = 'ltr', 'dir: auto follows a descendant''s dir removed');
    Shadow := Document.GetElementById('host').AttachShadow(ShadowRootOpen, False, False, False,
      SlotAssignmentNamed);
    StyleElement := Document.CreateElement('style');
    StyleElement.AppendChild(Document.CreateTextNode('p:dir(rtl) { color: rgb(0, 0, 255) }'));
    Shadow.AppendChild(StyleElement);
    Paragraph := Document.CreateElement('p');
    Paragraph.AppendChild(Document.CreateTextNode('text'));
    Shadow.AppendChild(Paragraph);
    Check(ComputedValue(Layout, Paragraph, cpColor) = 'rgb(0, 0, 255)',
      'dir: a shadow tree''s top element takes the host''s directionality');
  finally
    FreeLayout(Layout, Document);
  end;
end;

end.
