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
  What a parse is asked to do. The defaults (DefaultXmlParserOptions)
  make a conforming non-validating parser with namespaces that reads
  nothing outside the document: no external DTD subset and no external
  entities, which a resolver allows; and always the limits of
  Xml.Limits.
}
unit Xml.Options;

{$mode objfpc}
{$H+}

interface

uses
  Xml.Limits,
  Xml.Resolvers;

type
  TXmlParserOptions = record
    { Namespaces in XML 1.0 (prefixes resolved, QNames checked). }
    Namespaces: Boolean;
    { Validity constraints checked against the DTD. }
    Validate: Boolean;
    { Validity errors collected (TXmlParser.Diagnostics) rather than
      ending the parse at the first. }
    CollectValidityErrors: Boolean;
    { External resources: nil reads none. }
    Resolver: TXmlEntityResolver;
    { With a resolver: whether the external subset is read (True) and
      whether external parsed entities are (True). }
    LoadExternalSubset: Boolean;
    LoadExternalEntities: Boolean;
    Limits: TXmlLimits;
    { An encoding known from outside the document, '' to detect it. }
    ForcedEncoding: string;
    { Where the document came from: relative system identifiers are
      resolved against it. }
    BaseUri: string;
  end;

function DefaultXmlParserOptions: TXmlParserOptions;

implementation

function DefaultXmlParserOptions: TXmlParserOptions;
begin
  Result.Namespaces := True;
  Result.Validate := False;
  Result.CollectValidityErrors := False;
  Result.Resolver := nil;
  Result.LoadExternalSubset := True;
  Result.LoadExternalEntities := True;
  Result.Limits := DefaultXmlLimits;
  Result.ForcedEncoding := '';
  Result.BaseUri := '';
end;

end.
