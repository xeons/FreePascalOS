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
  The limits every parse runs under, so that a hostile document cannot
  make the parser use unbounded memory or time. They are always on;
  a caller may raise or lower them (TXmlParserOptions.Limits).

  Entity expansion is limited three ways, against "billion laughs" and
  quadratic blowup documents: how deeply entities may nest, how many
  bytes of replacement text all expansions may produce in total, and
  how many times bigger than the document read so far the expansions
  may grow (checked once they pass AmplificationThreshold, so small
  documents with ordinary entities are never refused).
}
unit Xml.Limits;

{$mode objfpc}
{$H+}

interface

type
  TXmlLimits = record
    { Elements open at once. }
    MaximumDepth: Integer;
    { Bytes in a name (element, attribute, entity, PI target). }
    MaximumNameLength: Integer;
    { Bytes in one text node, attribute value, comment, PI or CDATA
      section, and in an entity's replacement text. }
    MaximumTextLength: Integer;
    { Attributes on one element. }
    MaximumAttributeCount: Integer;
    { Entities expanding inside each other at once. }
    MaximumEntityDepth: Integer;
    { Bytes of replacement text all entity expansions produce. }
    MaximumEntityExpansion: Int64;
    { Expanded bytes per byte of document read. }
    MaximumAmplification: Integer;
    { Expansion below this many bytes is not checked for amplification. }
    AmplificationThreshold: Int64;
    { Bytes of a document type declaration (internal subset included). }
    MaximumDtdLength: Integer;
  end;

function DefaultXmlLimits: TXmlLimits;

implementation

function DefaultXmlLimits: TXmlLimits;
begin
  Result.MaximumDepth := 1024;
  Result.MaximumNameLength := 50000;
  Result.MaximumTextLength := 64 * 1024 * 1024;
  Result.MaximumAttributeCount := 10000;
  Result.MaximumEntityDepth := 20;
  Result.MaximumEntityExpansion := 16 * 1024 * 1024;
  Result.MaximumAmplification := 10;
  Result.AmplificationThreshold := 1024 * 1024;
  Result.MaximumDtdLength := 64 * 1024 * 1024;
end;

end.
