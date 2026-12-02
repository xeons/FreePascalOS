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
  RuntimeTextTest

  Three units of the user runtime library on the host, over the host's
  Free Pascal runtime with fpwidestring, as on FreePascalOS:

    * UnicodeCaseMapping (rtl/fpc/unicodecasemapping.pp): AnsiUpperCase
      and AnsiLowerCase give the mapped text and nothing after it
      (fpwidestring 3.2.2 added a #0), AnsiStrUpper and AnsiStrLower map
      in place, and malformed UTF-8 keeps its bytes;
    * ExactStringCompare (rtl/fpc/exactstringcompare.pp): every string
      comparison of SysUtils and Classes is exact. Punctuation and
      spaces count ('X-Foo' is not 'XFoo', '.' is not ' ', a string
      list does not find 'mydb' for 'my-db'); case-sensitive ones
      compare bytes (code point order), case-insensitive ones the bytes
      after Unicode upper-casing ('abc' is 'ABC', 'é' is 'É'; 'ß' has
      no one character upper case, so 'straße' is not 'STRASSE');
      UnicodeString comparisons go by code units; malformed UTF-8 is
      never folded into sameness.
    * Masks (rtl/fpc/masks.pp): '*', '?', sets, ranges and negated
      sets, case sensitivity, mask lists, the Windows variants, a set
      without its ']' raising EMaskError, and a mask that would make a
      backtracking matcher take exponential time.

  Prints every failed check and exits with 1 if there was one.
}
program RuntimeTextTest;

{$mode objfpc}{$H+}
{$codepage utf8}

uses
  UnicodeCaseMapping, ExactStringCompare, SysUtils, Classes, Masks;

var
  Failures: Integer = 0;

procedure Check(Condition: Boolean; const What: string);
begin
  if not Condition then
  begin
    WriteLn('FAIL: ', What);
    Inc(Failures);
  end;
end;

{ --- Case mapping ----------------------------------------------------------- }

procedure TestCaseMapping;
var
  Buffer: array[0..15] of Char;
  Long: string;
begin
  Check(AnsiUpperCase('abc') = 'ABC', 'AnsiUpperCase(''abc'') = ''ABC'' (no #0 after it)');
  Check(AnsiUpperCase('grüße') = UTF8Encode('GRÜßE'), 'AnsiUpperCase(''grüße'') = ''GRÜßE''');
  Check(AnsiLowerCase('ÉTÉ') = UTF8Encode('été'), 'AnsiLowerCase(''ÉTÉ'') = ''été''');
  Check(AnsiUpperCase('') = '', 'AnsiUpperCase('''') is empty');
  Check(AnsiUpperCase('a'#$FF'b') = 'A'#$FF'B', 'AnsiUpperCase keeps malformed bytes');
  StrPCopy(Buffer, 'grüße');
  Check(StrPas(AnsiStrUpper(Buffer)) = UTF8Encode('GRÜßE'), 'AnsiStrUpper maps in place');
  StrPCopy(Buffer, 'ÉTÉ');
  Check(StrPas(AnsiStrLower(Buffer)) = UTF8Encode('été'), 'AnsiStrLower maps in place');
  Long := StringOfChar('a', 400) + UTF8Encode('é');
  UniqueString(Long);
  AnsiStrUpper(PChar(Long));
  Check(Long = StringOfChar('A', 400) + UTF8Encode('É'), 'AnsiStrUpper maps a C string longer than 255 bytes');
  Check(IsWellFormedUtf8('aé€😀'), 'IsWellFormedUtf8 takes one to four byte characters');
  Check(not IsWellFormedUtf8(#$C0#$80), 'IsWellFormedUtf8 refuses an overlong form');
  Check(not IsWellFormedUtf8(#$ED#$A0#$80), 'IsWellFormedUtf8 refuses a surrogate');
  Check(not IsWellFormedUtf8('a'#$E2#$82), 'IsWellFormedUtf8 refuses a sequence cut short');
end;

{ --- Comparisons ------------------------------------------------------------ }

procedure TestPunctuationCounts;
begin
  Check(AnsiCompareText('X-Foo', 'XFoo') <> 0, 'AnsiCompareText(''X-Foo'', ''XFoo'') <> 0');
  Check(AnsiCompareStr('a b', 'ab') <> 0, 'AnsiCompareStr(''a b'', ''ab'') <> 0');
  Check(not AnsiSameText('.', ' '), 'AnsiSameText(''.'', '' '') is false');
  Check(not AnsiSameStr('.', ' '), 'AnsiSameStr(''.'', '' '') is false');
  Check(not AnsiSameText('to-ken', 'token'), 'AnsiSameText(''to-ken'', ''token'') is false');
  Check(AnsiCompareText('HTTP/1.1', 'HTTP/11') <> 0, 'AnsiCompareText keeps the dot of HTTP/1.1');
  Check(AnsiCompareText('GET /x HTTP/1.1', 'GET /xHTTP/1.1') <> 0, 'AnsiCompareText keeps spaces');
  Check(AnsiStrComp('a-b', 'ab') <> 0, 'AnsiStrComp keeps punctuation');
  Check(AnsiStrIComp('a-b', 'AB') <> 0, 'AnsiStrIComp keeps punctuation');
  Check(UnicodeCompareStr('a b', 'ab') <> 0, 'UnicodeCompareStr keeps spaces');
  Check(UnicodeCompareText('X-Foo', 'xfoo') <> 0, 'UnicodeCompareText keeps punctuation');
  Check(WideCompareText('X-Foo', 'xfoo') <> 0, 'WideCompareText keeps punctuation');
end;

procedure TestCaseFolding;
begin
  Check(AnsiCompareText('abc', 'ABC') = 0, 'AnsiCompareText(''abc'', ''ABC'') = 0');
  Check(not AnsiSameText('Grüße', 'GRÜSSE'), 'AnsiSameText(''Grüße'', ''GRÜSSE'') is false (ß stays ß)');
  Check(AnsiCompareText('straße', 'STRASSE') > 0,
    'AnsiCompareText(''straße'', ''STRASSE'') > 0 (ß has no one character upper case and sorts after S)');
  Check(AnsiCompareText('straße', 'STRAßE') = 0, 'AnsiCompareText(''straße'', ''STRAßE'') = 0');
  Check(AnsiCompareText('été', 'ÉTÉ') = 0, 'AnsiCompareText folds é and É');
  Check(AnsiCompareText('ÉTÉ', 'étè') <> 0, 'AnsiCompareText tells é from è');
  Check(AnsiCompareText('Iı', 'II') = 0, 'AnsiCompareText upper-cases dotless i to I');
  Check(AnsiStrIComp('Hello', 'hELLO') = 0, 'AnsiStrIComp folds ASCII');
  Check(AnsiStrLIComp('ABCx', 'abcy', 3) = 0, 'AnsiStrLIComp compares MaxLen bytes');
  Check(AnsiStrLIComp('ABCx', 'abcy', 4) < 0, 'AnsiStrLIComp sees the fourth byte');
  Check(AnsiStrLComp('abcx', 'abcy', 3) = 0, 'AnsiStrLComp compares MaxLen bytes');
  Check(AnsiStrLComp('ab', 'abc', 10) < 0, 'AnsiStrLComp stops at the end of the shorter');
  Check(UnicodeCompareText('ÄB', 'äb') = 0, 'UnicodeCompareText folds Ä');
  Check(WideCompareText('ÄB', 'äb') = 0, 'WideCompareText folds Ä');
  Check(AnsiCompareText(#$FF'a', #$FE'a') <> 0, 'AnsiCompareText keeps malformed UTF-8 apart');
  Check(AnsiCompareText(#$FF'a', #$FF'A') = 0, 'AnsiCompareText folds ASCII after malformed UTF-8');
end;

procedure TestOrdering;
begin
  Check(AnsiCompareStr('B', 'a') < 0, 'AnsiCompareStr: ''B'' before ''a'' (bytes)');
  Check(AnsiCompareText('a', 'B') < 0, 'AnsiCompareText: ''a'' before ''B'' (A < B after folding)');
  Check(AnsiCompareText('B', 'a') > 0, 'AnsiCompareText: ''B'' after ''a''');
  Check(AnsiCompareText('_', 'a') > 0, 'AnsiCompareText: ''_'' after ''a'' (folding is to upper case)');
  Check(AnsiCompareStr('z', 'é') < 0, 'AnsiCompareStr: ''z'' before ''é'' (code points)');
  Check(AnsiCompareStr('é', 'ꙁ') < 0, 'AnsiCompareStr: two byte before three byte UTF-8');
  Check(AnsiCompareStr('ab', 'abc') < 0, 'AnsiCompareStr: a prefix first');
  Check(AnsiCompareStr('', 'a') < 0, 'AnsiCompareStr: the empty string first');
  Check(UnicodeCompareStr('B', 'a') < 0, 'UnicodeCompareStr: code units');
  Check(CompareBytesExact('a'#0'b', 'a'#0'c') < 0, 'CompareBytesExact looks past #0');
end;

procedure TestStringLists;
var
  List: TStringList;
begin
  List := TStringList.Create;
  try
    List.Add('mydb');
    List.Add('other');
    Check(List.IndexOf('my-db') = -1, 'unsorted TStringList.IndexOf(''my-db'') does not find ''mydb''');
    Check(List.IndexOf('MYDB') = 0, 'unsorted TStringList.IndexOf is case-insensitive');
    List.Sorted := True;
    Check(List.IndexOf('my-db') = -1, 'sorted TStringList.IndexOf(''my-db'') does not find ''mydb''');
    Check(List.IndexOf('MyDb') = 0, 'sorted TStringList.IndexOf is case-insensitive');
    List.Duplicates := dupError;
    List.Add('my-db');
    Check(List.Count = 3, 'a sorted list with dupError takes ''my-db'' beside ''mydb''');
    List.Clear;
    List.CaseSensitive := True;
    List.Add('b');
    List.Add('B');
    List.Add('a');
    Check(List.CommaText = 'B,a,b', 'a case-sensitive sorted list orders by bytes');
    List.CaseSensitive := False;
    List.Sorted := False;
    List.Clear;
    List.Add('b');
    List.Add('_');
    List.Add('A');
    List.Sort;
    Check(List.CommaText = 'A,b,_', 'a case-insensitive sort orders by the upper-cased bytes');
  finally
    List.Free;
  end;
end;

{ --- Masks -------------------------------------------------------------------- }

procedure TestWildcards;
begin
  Check(MatchesMask('readme.txt', '*.txt'), '*.txt matches readme.txt');
  Check(not MatchesMask('readme.txt', '*.pas'), '*.pas does not match readme.txt');
  Check(MatchesMask('README.TXT', '*.txt'), 'masks ignore case by default');
  Check(not MatchesMask('README.TXT', '*.txt', True), 'a case-sensitive mask does not');
  Check(MatchesMask('ÉTÉ.txt', 'été.*'), 'case-insensitive past ASCII');
  Check(MatchesMask('a.c', '?.c'), '? takes one character');
  Check(MatchesMask('é.c', '?.c'), '? takes one UTF-8 character');
  Check(not MatchesMask('ab.c', '?.c'), '? takes no more than one');
  Check(MatchesMask('', '*'), '* matches the empty name');
  Check(not MatchesMask('', '?'), '? needs a character');
  Check(MatchesMask('abc', 'a**c'), 'stars in a row');
  Check(MatchesMask('a.b.c', '*.c'), '* takes dots');
  Check(MatchesMask('mississippi', 'm*iss*ppi'), '* goes back and tries again');
  Check(not MatchesMask('mississippi', 'm*iss*ppx'), 'and gives up');
  Check(not MatchesMask(StringOfChar('a', 2000), '*a*a*a*a*a*a*a*a*b'), 'many stars against a long name');
end;

procedure TestSets;
var
  Raised: Boolean;
begin
  Check(MatchesMask('b.txt', '[abc].txt'), '[abc] takes b');
  Check(not MatchesMask('d.txt', '[abc].txt'), '[abc] does not take d');
  Check(MatchesMask('k1', '[a-z][0-9]'), 'ranges');
  Check(MatchesMask('K1', '[a-z][0-9]'), 'ranges ignore case by default');
  Check(not MatchesMask('K1', '[a-z][0-9]', True), 'case-sensitive ranges do not');
  Check(MatchesMask('d', '[!a-c]'), '[!a-c] takes d');
  Check(not MatchesMask('b', '[!a-c]'), '[!a-c] does not take b');
  Check(MatchesMask('d', '[^a-c]'), '[^a-c] takes d');
  Check(MatchesMask(']x', '[]]x'), 'a ] first is a member');
  Check(MatchesMask('-', '[a-]'), 'a - last is a member');
  Check(MatchesMask('é', '[à-ê]'), 'ranges of UTF-8 characters');
  Raised := False;
  try
    TMask.Create('[abc').Free;
  except
    on EMaskError do
      Raised := True;
  end;
  Check(Raised, 'a set without ] raises EMaskError');
end;

procedure TestListsAndWindows;
var
  List: TMaskList;
begin
  Check(MatchesMaskList('a.pas', '*.txt;*.pas'), 'MatchesMaskList: one of the masks');
  Check(not MatchesMaskList('a.inc', '*.txt;*.pas'), 'MatchesMaskList: none of the masks');
  Check(MatchesMaskList('a.pas', '*.txt,*.pas', ','), 'MatchesMaskList: another separator');
  Check(not MatchesMaskList('A.PAS', '*.txt;*.pas', ';', True), 'MatchesMaskList: case-sensitive');
  List := TMaskList.Create('*.txt;;*.pas;');
  try
    Check(List.Count = 2, 'TMaskList leaves out empty masks');
    Check(List.Items[1].Mask = '*.pas', 'TMaskList.Items');
  finally
    List.Free;
  end;
  Check(not MatchesMask('readme', '*.*'), 'MatchesMask: *.* needs a dot');
  Check(MatchesWindowsMask('readme', '*.*'), 'MatchesWindowsMask: *.* matches a name without a dot');
  Check(MatchesWindowsMask('readme', '*.'), 'MatchesWindowsMask: *. matches a name without an extension');
  Check(not MatchesWindowsMask('readme.txt', '*.'), 'MatchesWindowsMask: *. does not match one with an extension');
  Check(MatchesWindowsMask('readme', 'readme.'), 'MatchesWindowsMask: readme. matches readme');
  Check(MatchesWindowsMask('a.txt', '*.txt'), 'MatchesWindowsMask: an ordinary mask');
  Check(MatchesWindowsMaskList('readme', '*.pas;*.*'), 'MatchesWindowsMaskList');
end;

begin
  DefaultSystemCodePage := CP_UTF8;
  TestCaseMapping;
  TestPunctuationCounts;
  TestCaseFolding;
  TestOrdering;
  TestStringLists;
  TestWildcards;
  TestSets;
  TestListsAndWindows;
  if Failures > 0 then
  begin
    WriteLn('RuntimeTextTest: ', Failures, ' failed');
    Halt(1);
  end;
  WriteLn('RuntimeTextTest: all passed');
end.
