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
  xmltool - check, print, canonicalize and query XML documents (libxml)
  xmltool [--noout] [--valid] [--format] [--c14n|--exc-c14n] [--xpath EXPR] [FILE...]

  Each FILE (standard input when there is none, or for "-") is parsed;
  one that is not well-formed (or not valid, with --valid) is reported
  with its line and column and the exit status is 1. A document is
  printed back as XML (indented with --format), in its canonical form
  (--c14n, --exc-c14n), or not at all (--noout); --xpath prints what an
  XPath expression evaluates to, a node-set one node per line.
}
program xmltool;

{$mode objfpc}{$H+}

uses
  Classes,
  SysUtils,
  Xml.Errors,
  Xml.Options,
  Xml.Dom,
  Xml.DomBuilder,
  Xml.Serializer,
  Xml.Canonical,
  Xml.XPath.Values,
  Xml.XPath,
  Util.CommandLine,
  Util.Messages;

const
  Usage = 'Usage: xmltool [OPTION]... [FILE]...'#10 +
    'Check XML documents and print them, canonicalized or queried.'#10 +
    #10 +
    '      --noout        print nothing but errors'#10 +
    '      --valid        validate against the document''s DTD'#10 +
    '      --format       print the document indented'#10 +
    '      --c14n         print the document as Canonical XML 1.0'#10 +
    '      --exc-c14n     print the document as Exclusive XML Canonicalization'#10 +
    '      --xpath EXPR   print what the XPath expression EXPR evaluates to'#10 +
    '      --help         display this help and exit'#10 +
    #10 +
    'With no FILE, or when FILE is -, read standard input.';

  OptionNoOutput = 100;
  OptionValid = 101;
  OptionFormat = 102;
  OptionCanonical = 103;
  OptionExclusive = 104;
  OptionXPath = 105;

var
  NoOutput: Boolean = False;
  Validate: Boolean = False;
  Indent: Boolean = False;
  Canonical: Boolean = False;
  Exclusive: Boolean = False;
  Expression: string = '';
  ExitStatus: Integer = 0;

procedure PrintValue(const Value: TXPathValue);
var
  Index: Integer;
  Node: TXmlNode;
begin
  if Value.Kind <> xvNodeSet then
  begin
    WriteLn(XPathToString(Value));
    Exit;
  end;
  for Index := 0 to High(Value.Nodes) do
  begin
    Node := Value.Nodes[Index];
    case Node.NodeType of
      xntElement, xntDocument: Write(SerializeXml(Node, DefaultXmlSerializeOptions));
      xntAttribute: Write(Node.NodeName, '="', Node.NodeValue, '"');
    else
      Write(NodeStringValue(Node));
    end;
    WriteLn;
  end;
end;

procedure Process(Document: TXmlDocument);
var
  Options: TXmlSerializeOptions;
  Evaluator: TXPathEvaluator;
begin
  if Expression <> '' then
  begin
    Evaluator := TXPathEvaluator.Create;
    try
      PrintValue(Evaluator.Evaluate(Expression, Document));
    finally
      Evaluator.Free;
    end;
  end
  else if NoOutput then
    Exit
  else if Canonical or Exclusive then
  begin
    if Exclusive then
      Write(CanonicalizeXml(Document, cmExclusive, True))
    else
      Write(CanonicalizeXml(Document, cmInclusive, True));
  end
  else
  begin
    Options := DefaultXmlSerializeOptions;
    Options.Indent := Indent;
    Write(SerializeXml(Document, Options));
    if not Indent then
      WriteLn;
  end;
end;

procedure ProcessFile(const Name: string);
var
  Source: TStream;
  Options: TXmlParserOptions;
  Document: TXmlDocument;
begin
  Options := DefaultXmlParserOptions;
  Options.Validate := Validate;
  if Name <> '-' then
    Options.BaseUri := Name;
  try
    if Name = '-' then
      Source := THandleStream.Create(StdInputHandle)
    else
      Source := TFileStream.Create(Name, fmOpenRead or fmShareDenyNone);
    try
      Document := ParseXmlStream(Source, Options);
    finally
      Source.Free;
    end;
    try
      Process(Document);
    finally
      Document.Free;
    end;
  except
    on Failure: Exception do
    begin
      Report(Name + ': ' + Failure.Message);
      ExitStatus := 1;
    end;
  end;
end;

var
  CommandLine: TCommandLine;
  Code, Index: Integer;
  Value: string;
begin
  CommandLine := TCommandLine.Create([
    CommandOption(#0, 'noout', False, OptionNoOutput),
    CommandOption(#0, 'valid', False, OptionValid),
    CommandOption(#0, 'format', False, OptionFormat),
    CommandOption(#0, 'c14n', False, OptionCanonical),
    CommandOption(#0, 'exc-c14n', False, OptionExclusive),
    CommandOption(#0, 'xpath', True, OptionXPath)], Usage);
  try
    while CommandLine.NextOption(Code, Value) do
      case Code of
        OptionNoOutput: NoOutput := True;
        OptionValid: Validate := True;
        OptionFormat: Indent := True;
        OptionCanonical: Canonical := True;
        OptionExclusive: Exclusive := True;
        OptionXPath: Expression := Value;
      end;
    if CommandLine.OperandCount = 0 then
      ProcessFile('-')
    else
      for Index := 0 to CommandLine.OperandCount - 1 do
        ProcessFile(CommandLine.Operands[Index]);
  finally
    CommandLine.Free;
  end;
  Halt(ExitStatus);
end.
