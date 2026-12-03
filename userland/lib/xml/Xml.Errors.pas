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
  The errors of libxml: EXmlError with what kind of error it is, where
  it happened (the line and column, counted from 1 in characters, and
  the entity's system identifier when it was in an external one) and
  the reason without the position.

  A document that is not well-formed, a namespace error, an encoding
  the library cannot read, a limit reached and a resource the resolver
  refused are fatal: the parser stops. Validity errors are fatal too
  unless the caller asked to collect them (TXmlParserOptions).
}
unit Xml.Errors;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils;

type
  TXmlErrorKind = (
    { Not well-formed: the document breaks a rule of XML 1.0. }
    xeNotWellFormed,
    { Breaks Namespaces in XML 1.0 (an unbound prefix, a bad QName). }
    xeNamespace,
    { Breaks a validity constraint (only when validating). }
    xeInvalid,
    { An encoding that is unsupported, or bytes that are not in it. }
    xeEncoding,
    { A limit of TXmlLimits reached (entity expansion, depth, sizes). }
    xeLimit,
    { An external resource could not be had. }
    xeResource,
    { The library used wrongly (a writer or DOM call out of place). }
    xeUsage,
    { An XPath expression that does not parse or evaluate. }
    xeXPath);

  EXmlError = class(Exception)
  private
    FKind: TXmlErrorKind;
    FLine, FColumn: Integer;
    FReason, FSystemId: string;
  public
    { Line and Column 0 when there is no position. }
    constructor CreateAt(Kind: TXmlErrorKind; const Reason: string; Line, Column: Integer;
      const SystemId: string = '');
    constructor CreateKind(Kind: TXmlErrorKind; const Reason: string);
    property Kind: TXmlErrorKind read FKind;
    property Line: Integer read FLine;
    property Column: Integer read FColumn;
    { The message without the position. }
    property Reason: string read FReason;
    { The external entity it happened in, '' for the document. }
    property SystemId: string read FSystemId;
  end;

  { A diagnostic kept rather than raised: validity errors collected
    when the caller asked for them all. }
  TXmlDiagnostic = record
    Kind: TXmlErrorKind;
    Line, Column: Integer;
    Message: string;
  end;
  TXmlDiagnostics = array of TXmlDiagnostic;

function XmlErrorKindName(Kind: TXmlErrorKind): string;
{ "line L, column C: reason", the way EXmlError's message reads. }
function FormatXmlPosition(const Reason: string; Line, Column: Integer; const SystemId: string): string;

implementation

function XmlErrorKindName(Kind: TXmlErrorKind): string;
begin
  case Kind of
    xeNotWellFormed: Result := 'not well-formed';
    xeNamespace: Result := 'namespace error';
    xeInvalid: Result := 'invalid';
    xeEncoding: Result := 'encoding error';
    xeLimit: Result := 'limit reached';
    xeResource: Result := 'resource error';
    xeUsage: Result := 'usage error';
    xeXPath: Result := 'XPath error';
  else
    Result := 'error';
  end;
end;

function FormatXmlPosition(const Reason: string; Line, Column: Integer; const SystemId: string): string;
begin
  Result := Reason;
  if Line > 0 then
    Result := 'line ' + IntToStr(Line) + ', column ' + IntToStr(Column) + ': ' + Result;
  if SystemId <> '' then
    Result := SystemId + ', ' + Result;
end;

constructor EXmlError.CreateAt(Kind: TXmlErrorKind; const Reason: string; Line, Column: Integer;
  const SystemId: string);
begin
  inherited Create(FormatXmlPosition(Reason, Line, Column, SystemId));
  FKind := Kind;
  FLine := Line;
  FColumn := Column;
  FReason := Reason;
  FSystemId := SystemId;
end;

constructor EXmlError.CreateKind(Kind: TXmlErrorKind; const Reason: string);
begin
  CreateAt(Kind, Reason, 0, 0, '');
end;

end.
