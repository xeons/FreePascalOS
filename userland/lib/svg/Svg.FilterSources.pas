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
  An SVG element's filter property (Filter Effects 1): the filter
  element its single url() names, read by Svg.FilterBuilder through
  libsvg's nodes. Lists of several filters and filter functions on SVG
  elements are not drawn (the element is drawn unfiltered).
}
unit Svg.FilterSources;

{$mode objfpc}
{$H+}

interface

uses
  Css.ComputedStyle, Svg.Nodes, Svg.FilterBuilder;

type
  TSvgFilterSource = class(TFilterElementSource)
  public
    function IsSvg(Element: TObject): Boolean; override;
    function LocalName(Element: TObject): string; override;
    function HasAttribute(Element: TObject; const Name: string): Boolean; override;
    function Attribute(Element: TObject; const Name: string): string; override;
    function Parent(Element: TObject): TObject; override;
    function FirstChild(Element: TObject): TObject; override;
    function NextSibling(Element: TObject): TObject; override;
    function Style(Element: TObject): TCssComputedStyle; override;
  end;

{ The reference of a filter that is one url(), else ''. }
function FilterReferenceOf(Style: TCssComputedStyle): string;

implementation

uses
  Css.ComputedValues, Css.PropertyIds, Css.Values;

function TSvgFilterSource.IsSvg(Element: TObject): Boolean;
begin
  Result := TSvgNode(Element).IsElement and (TSvgNode(Element).NamespaceUri = SvgNamespace);
end;

function TSvgFilterSource.LocalName(Element: TObject): string;
begin
  Result := TSvgNode(Element).LocalName;
end;

function TSvgFilterSource.HasAttribute(Element: TObject; const Name: string): Boolean;
begin
  Result := TSvgNode(Element).HasAttribute(Name);
end;

function TSvgFilterSource.Attribute(Element: TObject; const Name: string): string;
begin
  Result := TSvgNode(Element).Attribute(Name);
end;

function TSvgFilterSource.Parent(Element: TObject): TObject;
begin
  Result := TSvgNode(Element).Parent;
end;

function TSvgFilterSource.FirstChild(Element: TObject): TObject;
begin
  Result := TSvgNode(Element).FirstElementChild;
end;

function TSvgFilterSource.NextSibling(Element: TObject): TObject;
begin
  Result := TSvgNode(Element).NextElementSibling;
end;

function TSvgFilterSource.Style(Element: TObject): TCssComputedStyle;
begin
  Result := TSvgNode(Element).Style;
end;

function FilterReferenceOf(Style: TCssComputedStyle): string;
var
  Value: PCssComputedValue;
  Data: TCssValue;
begin
  Result := '';
  Value := Style.Value(cpFilter);
  if (Value^.Kind <> cvValue) or (Value^.Data = nil) then
    Exit;
  Data := Value^.Data;
  if (Data.Kind = vkList) and (Data.Count = 1) then
    Data := Data.Items[0];
  if Data.Kind = vkUrl then
    Result := Data.Text;
end;

end.
