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
  The W3C XML conformance test suite (xmlconf) run against libxml, when
  it is there (~/Downloads/sources/xmlconf/xmlconf, or the folder given):
  xmlconf.xml is read with libxml itself (its test lists are external
  entities, read through a file resolver kept inside the suite's
  folder), and every XML 1.0 (Fifth Edition) and Namespaces 1.0 test
  is run twice:

    non-validating  valid and invalid documents must parse, not-wf ones
                    must be refused;
    validating      valid ones must have no validity error, invalid
                    ones must have one, not-wf ones must be refused.

  External entities and subsets are read in both (a file resolver), so
  the not-wf tests of external entities count. Tests for XML 1.1, for
  earlier editions only, and of the "error" kind (which processors may
  or may not report) are left out.

  The pass rate of each category is printed. Tests known to fail are
  listed in tools/XmlTest/xmlconf-expectations.txt: a failure not listed
  there fails the run (a regression), a listed test that passes is
  reported so the list can be brought up to date (XmlTest --write-
  expectations writes it).
}
unit XmlTest.Conformance;

{$mode objfpc}
{$H+}

interface

{ Runs the suite in SuiteFolder (the folder with xmlconf.xml); skips
  cleanly when it is not there. Expectations: the expected failures
  file; WriteTo: when not '', the failures are written there instead
  of compared. }
procedure RunConformanceSuite(const SuiteFolder, Expectations, WriteTo: string);

implementation

uses
  Classes,
  SysUtils,
  TestChecks,
  Xml.Errors,
  Xml.Characters,
  Xml.Options,
  Xml.Resolvers,
  Xml.Dom,
  Xml.DomBuilder;

type
  TTestKind = (tkValid, tkInvalid, tkNotWellFormed);
  TModeTally = record
    Passed, Total: array[TTestKind] of Integer;
  end;

const
  KindNames: array[TTestKind] of string = ('valid', 'invalid', 'not-wf');

var
  Failures: TStringList;
  Expected: TStringList;

function ResolveBase(Element: TXmlElement; const SuiteFolder: string): string;
var
  Bases: TStringList;
  Node: TXmlNode;
  Index: Integer;
begin
  Bases := TStringList.Create;
  try
    Node := Element;
    while (Node <> nil) and (Node is TXmlElement) do
    begin
      if TXmlElement(Node).HasAttributeNS(XmlNamespaceUri, 'base') then
        Bases.Insert(0, TXmlElement(Node).GetAttributeNS(XmlNamespaceUri, 'base'));
      Node := Node.ParentNode;
    end;
    Result := IncludeTrailingPathDelimiter(SuiteFolder);
    for Index := 0 to Bases.Count - 1 do
      Result := ResolveXmlUri(Result, Bases[Index]);
  finally
    Bases.Free;
  end;
end;

{ '' when the document behaved as Kind asks in this mode, else why not. }
function RunOne(const Path: string; Kind: TTestKind; Validating, Namespaces: Boolean;
  Resolver: TXmlFileResolver): string;
var
  Options: TXmlParserOptions;
  Builder: TXmlDomBuilder;
  Content: TStringStream;
  Document: TXmlDocument;
  ErrorKind: TXmlErrorKind;
  Message: string;
  Raised: Boolean;
begin
  Options := DefaultXmlParserOptions;
  Options.Namespaces := Namespaces;
  Options.Validate := Validating;
  { Validity errors are collected, so that a document that is not
    well-formed is refused as such even after one. }
  Options.CollectValidityErrors := True;
  Options.Resolver := @Resolver.Resolve;
  Options.BaseUri := Path;
  Raised := False;
  ErrorKind := xeNotWellFormed;
  Message := '';
  if not FileExists(Path) then
    Exit('the test document is missing');
  try
    Content := TStringStream.Create('');
    try
      Content.LoadFromFile(Path);
      Builder := TXmlDomBuilder.Create(Options);
      try
        Builder.FeedBytes(Content.DataString);
        Document := Builder.Finish;
        Document.Free;
        if Length(Builder.Diagnostics) > 0 then
        begin
          Raised := True;
          ErrorKind := xeInvalid;
          Message := Builder.Diagnostics[0].Message;
        end;
      finally
        Builder.Free;
      end;
    finally
      Content.Free;
    end;
  except
    on Error: EXmlError do
    begin
      Raised := True;
      ErrorKind := Error.Kind;
      Message := Error.Message;
    end;
    on Error: Exception do
      Exit('crashed: ' + Error.ClassName + ': ' + Error.Message);
  end;
  Message := StringReplace(Message, #10, ' ', [rfReplaceAll]);
  Result := '';
  case Kind of
    tkValid:
      if Raised then
        Result := 'refused: ' + Message;
    tkInvalid:
      if Validating then
      begin
        if not Raised then
          Result := 'accepted as valid'
        else if ErrorKind <> xeInvalid then
          Result := 'refused as not well-formed: ' + Message;
      end
      else if Raised then
        Result := 'refused: ' + Message;
    tkNotWellFormed:
      if not Raised then
        Result := 'accepted'
      else if ErrorKind = xeInvalid then
        Result := 'reported only a validity error: ' + Message;
  end;
end;

function AppliesToFifthEdition(Test: TXmlElement): Boolean;
var
  Recommendation, Edition: string;
begin
  Recommendation := Test.GetAttribute('RECOMMENDATION');
  if (Recommendation = 'XML1.1') or (Recommendation = 'NS1.1') then
    Exit(False);
  if Test.GetAttribute('VERSION') = '1.1' then
    Exit(False);
  Edition := Test.GetAttribute('EDITION');
  if (Edition <> '') and (Pos('5', Edition) = 0) then
    Exit(False);
  Result := True;
end;

procedure RunConformanceSuite(const SuiteFolder, Expectations, WriteTo: string);
var
  Options: TXmlParserOptions;
  Resolver: TXmlFileResolver;
  Suite: TXmlDocument;
  Tests: TXmlNodeArray;
  Index, ModeIndex: Integer;
  Test: TXmlElement;
  TypeName, Path, Outcome, Key, ModeName: string;
  Kind: TTestKind;
  Validating: Boolean;
  Tally: array[Boolean] of TModeTally;
  KindIndex: TTestKind;
  Regressions, Fixed: Integer;
  Output: TStringList;
  StartTime: TDateTime;
begin
  if not FileExists(IncludeTrailingPathDelimiter(SuiteFolder) + 'xmlconf.xml') then
  begin
    WriteLn('skip xmlconf: the W3C XML conformance suite is not in ', SuiteFolder);
    Exit;
  end;
  StartTime := Now;
  FillChar(Tally, SizeOf(Tally), 0);
  Failures := TStringList.Create;
  Expected := TStringList.Create;
  Resolver := TXmlFileResolver.Create(SuiteFolder);
  try
    Options := DefaultXmlParserOptions;
    Options.Resolver := @Resolver.Resolve;
    Suite := ParseXmlFile(IncludeTrailingPathDelimiter(SuiteFolder) + 'xmlconf.xml', Options);
    try
      Tests := Suite.DocumentElement.GetElementsByTagName('TEST');
      Check(Length(Tests) > 2000, 'xmlconf: the suite lists its tests (' + IntToStr(Length(Tests)) + ')');
      for Index := 0 to High(Tests) do
      begin
        Test := TXmlElement(Tests[Index]);
        if not AppliesToFifthEdition(Test) then
          Continue;
        TypeName := Test.GetAttribute('TYPE');
        if TypeName = 'valid' then Kind := tkValid
        else if TypeName = 'invalid' then Kind := tkInvalid
        else if TypeName = 'not-wf' then Kind := tkNotWellFormed
        else Continue;
        Path := XmlUriToPath(ResolveXmlUri(ResolveBase(Test, SuiteFolder), Test.GetAttribute('URI')));
        { xmlconf.xml puts Bjoern Hoehrmann's tests under
          eduni/namespaces/misc/, but they are in eduni/misc/ (by XML
          Base their entity's own location would win; the DOM does not
          keep entity boundaries). }
        if not FileExists(Path) then
          Path := StringReplace(Path, '/eduni/namespaces/misc/', '/eduni/misc/', []);
        for ModeIndex := 0 to 1 do
        begin
          Validating := ModeIndex = 1;
          if Validating then ModeName := 'validating' else ModeName := 'non-validating';
          Outcome := RunOne(Path, Kind, Validating, Test.GetAttribute('NAMESPACE') <> 'no', Resolver);
          Inc(Tally[Validating].Total[Kind]);
          if Outcome = '' then
            Inc(Tally[Validating].Passed[Kind])
          else
          begin
            Key := ModeName + ' ' + Test.GetAttribute('ID');
            Failures.Add(Key + '  # ' + Copy(Outcome, 1, 160));
          end;
        end;
      end;
    finally
      Suite.Free;
    end;
    for Validating := False to True do
    begin
      if Validating then ModeName := 'validating' else ModeName := 'non-validating';
      for KindIndex := Low(TTestKind) to High(TTestKind) do
        WriteLn('xmlconf ', ModeName, ' ', KindNames[KindIndex], ': ', Tally[Validating].Passed[KindIndex], '/',
          Tally[Validating].Total[KindIndex], ' passed (',
          FormatFloat('0.0', 100 * Tally[Validating].Passed[KindIndex] / Tally[Validating].Total[KindIndex]), '%)');
    end;
    if WriteTo <> '' then
    begin
      Output := TStringList.Create;
      try
        Output.Add('# xmlconf tests libxml is known to fail (tools/XmlTest, docs/Architecture.md "XML (libxml)").');
        Output.Add('# Written by XmlTest --write-expectations; a mode and a test ID per line, why after "#".');
        Output.AddStrings(Failures);
        Output.SaveToFile(WriteTo);
      finally
        Output.Free;
      end;
      WriteLn('xmlconf: ', Failures.Count, ' expected failures written to ', WriteTo);
      Exit;
    end;
    if FileExists(Expectations) then
      Expected.LoadFromFile(Expectations);
    for Index := Expected.Count - 1 downto 0 do
    begin
      Key := Expected[Index];
      if Pos('#', Key) > 0 then
        Key := Copy(Key, 1, Pos('#', Key) - 1);
      Key := Trim(Key);
      if Key = '' then
        Expected.Delete(Index)
      else
        Expected[Index] := Key;
    end;
    Expected.Sorted := True;
    Regressions := 0;
    for Index := 0 to Failures.Count - 1 do
    begin
      Key := Trim(Copy(Failures[Index], 1, Pos('#', Failures[Index]) - 1));
      if Expected.IndexOf(Key) < 0 then
      begin
        Inc(Regressions);
        WriteLn('FAIL xmlconf ', Failures[Index]);
      end;
    end;
    Fixed := 0;
    for Index := 0 to Failures.Count - 1 do
      Failures[Index] := Trim(Copy(Failures[Index], 1, Pos('#', Failures[Index]) - 1));
    Failures.Sorted := True;
    for Index := 0 to Expected.Count - 1 do
      if Failures.IndexOf(Expected[Index]) < 0 then
      begin
        Inc(Fixed);
        WriteLn('note xmlconf: ', Expected[Index], ' passes now (remove it from the expectations)');
      end;
    Check(Regressions = 0, 'xmlconf: no failures beyond the expected ones (' + IntToStr(Regressions) +
      ' new, ' + IntToStr(Fixed) + ' fixed, ' + IntToStr(Expected.Count) + ' expected)');
    WriteLn('xmlconf took ', FormatFloat('0.0', (Now - StartTime) * 86400), ' s');
  finally
    Resolver.Free;
    Failures.Free;
    Expected.Free;
  end;
end;

end.
