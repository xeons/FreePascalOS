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
  Hostile input: documents mutated at random (deterministically, from a
  fixed seed) from seeds that use every part of the syntax, each parsed
  into a DOM (validating or not, with or without namespaces), written,
  canonicalized and queried, and read with the pull reader; and random
  XPath expressions. Nothing may fail but with EXmlError (no range
  error, no access violation), and a document must give the same events
  pushed in random chunks as parsed at once.
}
unit XmlTest.Hostile;

{$mode objfpc}
{$H+}

interface

procedure RunHostileTests;

implementation

uses
  SysUtils,
  TestChecks,
  XmlTest.Parsing,
  Xml.Errors,
  Xml.Options,
  Xml.Dom,
  Xml.DomBuilder,
  Xml.Reader,
  Xml.Serializer,
  Xml.Canonical,
  Xml.XPath;

const
  Seeds: array[0..5] of string = (
    '<?xml version="1.0" encoding="UTF-8" standalone="no"?>' +
    '<!DOCTYPE r [<!ELEMENT r (a|b)*><!ELEMENT a (#PCDATA|b)*><!ELEMENT b EMPTY>' +
    '<!ATTLIST a id ID #IMPLIED t NMTOKENS "x y" k (p|q) "p"><!ENTITY e "<b/>&#38;#60;">' +
    '<!ENTITY % pe "<!ENTITY f ''f''>"> %pe; <!NOTATION n SYSTEM "n">]>' +
    '<r><a id="i1" t=" m  n ">x&e;&f;<b/></a><b/><!--c--><?p d?></r>',
    '<p:r xmlns:p="urn:p" xmlns="urn:d" xml:lang="en"><p:a p:x="1" y="&lt;&#x20AC;"><![CDATA[c]]></p:a>' +
    '<b xmlns=""/>text</p:r>',
    #$EF#$BB#$BF'<a b="'#$C3#$A9'">'#$E2#$82#$AC' '#$F0#$9F#$98#$80'</a>',
    '<!DOCTYPE d SYSTEM "d.dtd" [<!ATTLIST d v CDATA #FIXED "1"><!ENTITY x SYSTEM "x.xml">]><d>&x;</d>',
    '<a>'#13#10'  <b c=''d''>e</b>'#13'<?t?></a>',
    '<!DOCTYPE z [<!ENTITY a "&b;&b;"><!ENTITY b "&c;&c;"><!ENTITY c "cc">]><z k="&a;">&a;</z>');
  Snippets: array[0..21] of string = ('<', '>', '&', ';', '"', '''', '<!--', '-->', '<![CDATA[', ']]>', '<?', '?>',
    '<!DOCTYPE q [', ']>', '<!ENTITY e "x">', '&e;', '%pe;', 'xmlns:p="u"', '&#x10FFFF;', #$C3, #0, '</');
  Tokens: array[0..33] of string = ('/', '//', '*', '@', '.', '..', '(', ')', '[', ']', 'a', 'b', 'node()', 'text()',
    '|', '+', '-', ' div ', ' mod ', '=', '!=', '<', ' and ', ' or ', '1', '2.5', '"x"', 'count(', 'last()',
    'ancestor::', 'following::', 'namespace::', 'substring(', ',');

var
  Random_: LongWord = 20261202;

{$push}{$R-}{$Q-}
function NextRandom(Limit: Integer): Integer;
begin
  Random_ := Random_ * 1103515245 + 12345;
  Result := Integer((Random_ shr 8) mod LongWord(Limit));
end;
{$pop}

function Mutate(const Source: string): string;
var
  Count, Index, Position: Integer;
begin
  Result := Source;
  Count := 1 + NextRandom(4);
  for Index := 1 to Count do
  begin
    if Result = '' then
      Result := 'x';
    Position := 1 + NextRandom(Length(Result));
    case NextRandom(5) of
      0: Delete(Result, Position, 1 + NextRandom(8));
      1: Insert(Snippets[NextRandom(Length(Snippets))], Result, Position);
      2: Result[Position] := Chr(NextRandom(256));
      3: Insert(Copy(Result, 1 + NextRandom(Length(Result)), NextRandom(30)), Result, Position);
      4: Result := Copy(Result, 1, Position);
    end;
  end;
end;

{ '' when only EXmlError came, else what did. }
function Exercise(const Text: string): string;
var
  Options: TXmlParserOptions;
  Document: TXmlDocument;
  Evaluator: TXPathEvaluator;
  Reader: TXmlReader;
begin
  Result := '';
  Options := DefaultXmlParserOptions;
  Options.Validate := NextRandom(2) = 0;
  Options.CollectValidityErrors := NextRandom(2) = 0;
  Options.Namespaces := NextRandom(4) <> 0;
  try
    try
      Document := ParseXmlDocument(Text, Options);
      try
        ParseXmlDocument(SerializeXml(Document)).Free;
        CanonicalizeXml(Document, cmInclusive, True);
        CanonicalizeXml(Document, cmExclusive, False);
        Evaluator := TXPathEvaluator.Create;
        try
          Evaluator.Evaluate('count(//node() | //@* | //namespace::*)', Document);
        finally
          Evaluator.Free;
        end;
      finally
        Document.Free;
      end;
    except
      on EXmlError do ;
    end;
    Reader := TXmlReader.CreateFromString(Text, Options);
    try
      try
        while Reader.Read do
          while Reader.MoveToNextAttribute do ;
      except
        on EXmlError do ;
      end;
    finally
      Reader.Free;
    end;
  except
    on Error: Exception do
      Result := Error.ClassName + ': ' + Error.Message;
  end;
end;

procedure RunHostileTests;
var
  Round, Index, Failures, Differences, Count: Integer;
  Text, Outcome, Expression: string;
  Document: TXmlDocument;
  Evaluator: TXPathEvaluator;
begin
  Failures := 0;
  Differences := 0;
  for Round := 1 to 1500 do
    for Index := 0 to High(Seeds) do
    begin
      Text := Mutate(Seeds[Index]);
      Outcome := Exercise(Text);
      if Outcome <> '' then
      begin
        Inc(Failures);
        if Failures <= 5 then
          WriteLn('     ', Outcome, ' for ', StringReplace(Text, #10, ' ', [rfReplaceAll]));
      end;
      if (Round mod 10 = 0) and (DescribeEvents(Text, 0) <> DescribeEvents(Text, 1 + NextRandom(9))) then
      begin
        Inc(Differences);
        if Differences <= 3 then
          WriteLn('     chunks change the events of ', StringReplace(Text, #10, ' ', [rfReplaceAll]));
      end;
    end;
  Check(Failures = 0, 'hostile: 9000 mutated documents fail only with EXmlError (' + IntToStr(Failures) + ' did not)');
  Check(Differences = 0, 'hostile: mutated documents give the same events in random chunks');
  Failures := 0;
  Document := ParseXmlDocument(Seeds[1]);
  Evaluator := TXPathEvaluator.Create;
  try
    for Index := 1 to 20000 do
    begin
      Expression := '';
      for Count := 0 to NextRandom(12) do
        Expression := Expression + Tokens[NextRandom(Length(Tokens))];
      try
        try
          Evaluator.Evaluate(Expression, Document);
        except
          on EXmlError do ;
        end;
      except
        on Error: Exception do
        begin
          Inc(Failures);
          if Failures <= 5 then
            WriteLn('     ', Error.ClassName, ': ', Error.Message, ' for ', Expression);
        end;
      end;
    end;
  finally
    Evaluator.Free;
    Document.Free;
  end;
  Check(Failures = 0, 'hostile: 20000 random XPath expressions fail only with EXmlError');
end;

end.
