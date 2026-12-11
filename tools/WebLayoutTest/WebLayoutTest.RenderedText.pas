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
  innerText from the layout (Web.Layout.RenderedText): what author CSS
  hides is left out, white space is collapsed as rendered, blocks,
  paragraphs, table cells and rows give their separators.
}
unit WebLayoutTest.RenderedText;

{$mode objfpc}
{$H+}

interface

procedure CheckRenderedText;

implementation

uses
  SysUtils, TestChecks, Web.Dom, Web.Layout.Document, Web.Script.Layout, WebLayoutTest.Pages;

const
  RenderedTextPage =
    '<!doctype html><style>.gone{display:none}.ghost{visibility:hidden}.up{text-transform:uppercase}</style>' +
    '<body>' +
    '<div id=hiddenbyclass>a<span class=gone>secret</span>b<script>var x;</script>c</div>' +
    '<div id=invisible>one <span class=ghost>two <b style="visibility:visible">three</b></span> four</div>' +
    '<div id=spaces>  x   <i> y </i>  z  </div>' +
    '<div id=blocks>top<div>middle</div><p>para</p>bottom</div>' +
    '<table id=grid><tr><td>a</td><td>b</td></tr><tr><td>c</td><td>d</td></tr></table>' +
    '<div id=pre>keep<pre>  two\n  lines</pre></div>' +
    '<div id=breaks>line<br>next <span class=up>loud</span></div>' +
    '<details id=closed><summary>shown</summary>folded</details>' +
    '<div class=gone id=unrendered>raw <span>text</span></div>' +
    '</body>';

function Escaped(const Text: string): string;
begin
  Result := StringReplace(StringReplace(Text, #10, '\n', [rfReplaceAll]), #9, '\t', [rfReplaceAll]);
end;

procedure CheckRenderedText;
var
  Document: TDocument;
  Layout: TDocumentLayout;
  ScriptLayout: TDocumentScriptLayout;

  procedure Expect(const Id, Expected, What: string);
  var
    Text: string;
    Found: Boolean;
  begin
    Found := ScriptLayout.InnerText(Document.GetElementById(Id), Text);
    Check(Found and (Text = Expected), 'innerText: ' + What + ' ("' + Escaped(Text) + '")');
  end;

begin
  Layout := LayoutText(StringReplace(RenderedTextPage, '\n', #10, [rfReplaceAll]), 800, Document);
  ScriptLayout := TDocumentScriptLayout.Create;
  try
    ScriptLayout.Layout := Layout;
    Expect('hiddenbyclass', 'abc', 'display: none from an author sheet is left out');
    Expect('invisible', 'one three four', 'hidden text is left out, its visible descendants are not');
    Expect('spaces', 'x y z', 'white space collapses as rendered');
    Expect('blocks', 'top'#10'middle'#10#10'para'#10#10'bottom', 'blocks and paragraphs break lines');
    Expect('grid', 'a'#9'b'#10'c'#9'd', 'cells are tab separated, rows line separated');
    Expect('pre', 'keep'#10'  two'#10'  lines', 'preformatted text keeps its white space');
    Expect('breaks', 'line'#10'next LOUD', 'br breaks the line, text-transform applies');
    Expect('closed', 'shown', 'a closed details shows only its summary');
    Expect('unrendered', 'raw text', 'an element that is not rendered gives its text content');
  finally
    ScriptLayout.Free;
    FreeLayout(Layout, Document);
  end;
end;

end.
