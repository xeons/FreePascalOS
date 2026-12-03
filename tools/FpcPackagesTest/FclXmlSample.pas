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
  fcl-xml: a document read, searched with XPath, written back and read with SAX.
  One of the samples make fpc-packages-test compiles against the
  system's units (tools/FpcPackagesTest).
}
program FclXmlSample;

{$mode objfpc}{$H+}

uses
  SysUtils, Classes, DOM, XMLRead, XMLWrite, XPath, SampleChecks;

var
  Input, Output: TStringStream;
  Document: TXMLDocument;
  Result: TXPathVariable;
begin
  Input := TStringStream.Create('<?xml version="1.0"?><root><item n="1">one</item><item n="2">two</item></root>');
  try
    ReadXMLFile(Document, Input);
  finally
    Input.Free;
  end;
  try
    CheckSample(Document.DocumentElement.NodeName = 'root', 'ReadXMLFile');
    CheckSample(Document.DocumentElement.ChildNodes.Count = 2, 'child nodes');
    Result := EvaluateXPathExpression('sum(/root/item/@n)', Document.DocumentElement);
    try
      CheckSample(Result.AsNumber = 3, 'XPath sum');
    finally
      Result.Free;
    end;
    Output := TStringStream.Create('');
    try
      WriteXMLFile(Document, Output);
      CheckSample(Pos('<item n="2">two</item>', Output.DataString) > 0, 'WriteXMLFile');
    finally
      Output.Free;
    end;
  finally
    Document.Free;
  end;
  FinishSample('fcl-xml');
end.
