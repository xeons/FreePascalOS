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
  Host side test of libxml (make xml-test): the pull reader, SAX, the
  DOM and its editing, the writer and serialization round trips,
  encodings, DTD defaults and validation, entity limits, Canonical XML,
  XPath and hostile input; then the W3C conformance suite when it is
  downloaded.

    XmlTest [SUITE [EXPECTATIONS]]
    XmlTest --write-expectations SUITE FILE
}
program XmlTest;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  TestChecks,
  XmlTest.Parsing,
  XmlTest.Documents,
  XmlTest.Trees,
  XmlTest.XPath,
  XmlTest.Hostile,
  XmlTest.Conformance;

var
  SuiteFolder, ExpectationsFile: string;

begin
  SuiteFolder := GetEnvironmentVariable('HOME') + '/Downloads/sources/xmlconf/xmlconf';
  ExpectationsFile := 'tools/XmlTest/xmlconf-expectations.txt';
  if (ParamCount >= 3) and (ParamStr(1) = '--write-expectations') then
  begin
    RunConformanceSuite(ParamStr(2), '', ParamStr(3));
    Exit;
  end;
  RunParsingTests;
  RunDocumentTests;
  RunTreeTests;
  RunXPathTests;
  RunHostileTests;
  if ParamCount >= 1 then
    SuiteFolder := ParamStr(1);
  if ParamCount >= 2 then
    ExpectationsFile := ParamStr(2);
  RunConformanceSuite(SuiteFolder, ExpectationsFile, '');
  FinishChecks('XML TEST');
end.
