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
  The contents of libxml.so: a general XML library in the spirit of
  libxml2. XML 1.0 (Fifth Edition) and Namespaces in XML 1.0 parsed by
  a conforming parser (non-validating by default, validating against
  the DTD on request) through three interfaces over one core: a pull
  reader, SAX callbacks and a DOM; push parsing; UTF-8, UTF-16,
  ISO-8859-1, US-ASCII and windows-1252; DTDs with external parts read
  only through a resolver, and limits against hostile documents; a
  streaming writer, DOM serialization, Canonical XML 1.0 and Exclusive
  XML Canonicalization; XPath 1.0.

  Compiling this unit compiles every unit of the library; programs use
  the individual units. The units build on the host too (tools/XmlTest).
}
unit Xml.Contents;

{$mode objfpc}

interface

uses
  Xml.Errors,
  Xml.Characters,
  Xml.NameMaps,
  Xml.Limits,
  Xml.Encodings,
  Xml.Declarations,
  Xml.Input,
  Xml.Tokenizer,
  Xml.ContentModels,
  Xml.Dtd,
  Xml.Resolvers,
  Xml.Options,
  Xml.ParserContext,
  Xml.DtdParser,
  Xml.Events,
  Xml.Namespaces,
  Xml.Validation,
  Xml.Parser,
  Xml.Sax,
  Xml.Reader,
  Xml.Dom,
  Xml.DomBuilder,
  Xml.Escaping,
  Xml.Writer,
  Xml.Serializer,
  Xml.Canonical,
  Xml.XPath.Values,
  Xml.XPath.Context,
  Xml.XPath.Axes,
  Xml.XPath.Syntax,
  Xml.XPath.Functions,
  Xml.XPath.Lexer,
  Xml.XPath.Parser,
  Xml.XPath;

implementation

end.
