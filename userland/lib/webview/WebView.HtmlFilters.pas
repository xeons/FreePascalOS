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

  Translated from uBlock Origin (https://github.com/gorhill/uBlock),
  Copyright (C) 2014-present Raymond Hill, under the GNU General Public
  License version 3 (traffic.js: htmlResponseFilterer).
}

{
  HTML filters ("example.com##^script:has-text(ads)"): a response
  document is parsed whole before the page gets it, the nodes the
  selectors (CSS or procedural) pick are removed, and the document goes
  on serialized: the doctype, then the root element, in UTF-8.
}
unit WebView.HtmlFilters;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Web.Dom,
  Web.Html.Parser,
  Web.Html.Serializer,
  WebView.ProceduralCompiler,
  WebView.ProceduralSelectors;

type
  { Told of each selector that removed something (for the logger). }
  THtmlFilterApplied = procedure(const Selector: string) of object;

{ The document Bytes with the nodes Selectors pick removed, in UTF-8;
  '' when nothing was removed, unless Always. }
function FilterHtmlDocument(const Bytes: string; const Selectors: array of string; const TransportCharset: string;
  Always: Boolean = False; OnApplied: THtmlFilterApplied = nil): string;

implementation

function FilterHtmlDocument(const Bytes: string; const Selectors: array of string; const TransportCharset: string;
  Always: Boolean; OnApplied: THtmlFilterApplied): string;
var
  Document: TDocument;
  Environment: TProceduralEnvironment;
  Selector: TProceduralSelector;
  Nodes: TNodeArray;
  Index, NodeIndex: Integer;
  Modified: Boolean;
begin
  Result := '';
  Modified := False;
  Document := ParseHtmlDocument(Bytes, TransportCharset);
  Environment := TProceduralEnvironment.Create;
  try
    for Index := 0 to High(Selectors) do
    begin
      Selector := CompileProceduralSelector(Selectors[Index]);
      if Selector = nil then
        Continue;
      try
        Nodes := ExecProceduralSelector(Selector, Document, Environment);
        if (Length(Nodes) > 0) and Assigned(OnApplied) then
          OnApplied(Selectors[Index]);
        for NodeIndex := 0 to High(Nodes) do
          if (Nodes[NodeIndex].ParentNode <> nil) and (Nodes[NodeIndex] <> Document.DocumentElement) then
          begin
            Nodes[NodeIndex].Remove;
            Modified := True;
          end;
      finally
        Selector.Free;
      end;
    end;
    if not Modified and not Always then
      Exit;
    if Document.Doctype <> nil then
      Result := '<!DOCTYPE ' + Document.Doctype.Name + '>'#10;
    if Document.DocumentElement <> nil then
      Result := Result + SerializeNode(Document.DocumentElement);
  finally
    Environment.Free;
    Document.Free;
  end;
end;

end.
