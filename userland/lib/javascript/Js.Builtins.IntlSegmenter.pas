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
  Intl.Segmenter (ECMA-402 18): grapheme clusters (combining marks, ZWJ
  emoji sequences, regional indicator pairs, Hangul syllable sequences,
  CR LF), words and sentences; segment, the segments' containing and
  iterator, and resolvedOptions.
}
unit Js.Builtins.IntlSegmenter;

{$mode objfpc}{$H+}
{$R-}{$Q-}

interface

uses
  Js.Objects;

procedure InstallIntlSegmenter(R: TJsRealm; Intl: TJsObject);

implementation

uses
  SysUtils,
  Character,
  Js.Values,
  Js.Heap,
  Js.Strings,
  Js.Symbols,
  Js.Shapes,
  Js.Runtime,
  Js.Functions,
  Js.Conversions,
  Js.Operations,
  Js.Intl.Locales,
  Js.Intl.Options,
  Js.Intl.Objects;

type
  TIntlSegmenter = class(TIntlService)
  public
    Granularity: string;
  end;

  { A segmented string, and an iterator over its segments. }
  TSegments = class(TJsObject)
  public
    Input: TJsValue;
    Granularity: string;
    Starts: array of Integer;
    WordLike: array of Boolean;
    Position: Integer;
    procedure Trace(Tracer: TJsTracer); override;
  end;

procedure TSegments.Trace(Tracer: TJsTracer);
begin
  inherited Trace(Tracer);
  Tracer.MarkValue(Input);
end;

function SegmenterConstructor(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Segmenter: TIntlSegmenter;
  Requested: TStringArray;
  Options: TJsObject;
  Wanted: TKeyValues;
  Resolved: TResolvedLocale;
  Mark: Integer;
begin
  if NewTarget = JsUndefined then
    Exit(R.ThrowTypeError('Constructor Intl.Segmenter requires ''new'''));
  Segmenter := TIntlSegmenter(NewService(R, NewTarget, inIntlSegmenterPrototype, TIntlSegmenter));
  if Segmenter = nil then
    Exit(JsException);
  Mark := R.Runtime.PushRoot(JsObjectValue(Segmenter));
  try
    if not CanonicalizeLocaleList(R, Arg(Args, ArgCount, 0), Requested) then
      Exit(JsException);
    if not GetOptionsObject(R, Arg(Args, ArgCount, 1), Options) then
      Exit(JsException);
    if not ReadLocaleMatcher(R, Options) then
      Exit(JsException);
    Wanted := Default(TKeyValues);
    Resolved := ResolveLocale(Requested, Wanted, []);
    Segmenter.Locale := Resolved.Locale;
    Segmenter.DataLocale := Resolved.DataLocale;
    if not GetStringOption(R, Options, 'granularity', ['grapheme', 'word', 'sentence'], 'grapheme',
      Segmenter.Granularity) then
      Exit(JsException);
    Result := JsObjectValue(Segmenter);
  finally
    R.Runtime.PopRoots(Mark);
  end;
end;

function CodePointAt(const Text: UnicodeString; Index: Integer; out Size: Integer): LongWord;
begin
  Result := Ord(Text[Index]);
  Size := 1;
  if (Result >= $D800) and (Result <= $DBFF) and (Index < Length(Text)) and (Ord(Text[Index + 1]) >= $DC00) and
    (Ord(Text[Index + 1]) <= $DFFF) then
  begin
    Result := $10000 + ((Result - $D800) shl 10) + (Ord(Text[Index + 1]) - $DC00);
    Size := 2;
  end;
end;

function IsExtend(CodePoint: LongWord): Boolean;
begin
  case CodePoint of
    $0300..$036F, $0483..$0489, $0591..$05BD, $0610..$061A, $064B..$065F, $0900..$0903, $093A..$094F,
    $1AB0..$1AFF, $1DC0..$1DFF, $200C, $200D, $20D0..$20FF, $FE00..$FE0F, $FE20..$FE2F, $1F3FB..$1F3FF,
    $E0020..$E007F, $E0100..$E01EF:
      Exit(True);
  end;
  if CodePoint > $FFFF then
    Exit(False);
  Result := TCharacter.GetUnicodeCategory(WideChar(CodePoint)) in [TUnicodeCategory.ucNonSpacingMark,
    TUnicodeCategory.ucEnclosingMark, TUnicodeCategory.ucCombiningMark];
end;

function IsPictographic(CodePoint: LongWord): Boolean;
begin
  case CodePoint of
    $00A9, $00AE, $203C, $2049, $2122, $2139, $2194..$21AA, $231A..$23FF, $24C2, $25AA..$27BF, $2934, $2935,
    $2B05..$2B55, $3030, $303D, $3297, $3299, $1F000..$1FAFF:
      Result := True;
  else
    Result := False;
  end;
end;

type
  THangulKind = (hkNone, hkLead, hkVowel, hkTrail, hkSyllableLV, hkSyllableLVT);

function HangulKindOf(CodePoint: LongWord): THangulKind;
begin
  case CodePoint of
    $1100..$115F, $A960..$A97C: Result := hkLead;
    $1160..$11A7, $D7B0..$D7C6: Result := hkVowel;
    $11A8..$11FF, $D7CB..$D7FB: Result := hkTrail;
    $AC00..$D7A3:
      if (CodePoint - $AC00) mod 28 = 0 then
        Result := hkSyllableLV
      else
        Result := hkSyllableLVT;
  else
    Result := hkNone;
  end;
end;

{ Whether a grapheme cluster continues between Before and After
  (Previous: the code point before Before; Regional: regional
  indicators in a row before After). }
function GraphemeContinues(Previous, Before, After: LongWord; Regional: Integer): Boolean;
var
  KindBefore, KindAfter: THangulKind;
begin
  if (Before = 13) and (After = 10) then
    Exit(True);
  if (Before = 10) or (Before = 13) or (After = 10) or (After = 13) then
    Exit(False);
  KindBefore := HangulKindOf(Before);
  KindAfter := HangulKindOf(After);
  if (KindBefore = hkLead) and (KindAfter in [hkLead, hkVowel, hkSyllableLV, hkSyllableLVT]) then
    Exit(True);
  if (KindBefore in [hkVowel, hkSyllableLV]) and (KindAfter in [hkVowel, hkTrail]) then
    Exit(True);
  if (KindBefore in [hkTrail, hkSyllableLVT]) and (KindAfter = hkTrail) then
    Exit(True);
  if IsExtend(After) then
    Exit(True);
  if (Before = $200D) and IsPictographic(After) then
    Exit(True);
  if (Before >= $1F1E6) and (Before <= $1F1FF) and (After >= $1F1E6) and (After <= $1F1FF) then
    Exit(Regional mod 2 = 1);
  Result := False;
end;

function IsWordCharacter(CodePoint: LongWord): Boolean;
begin
  if CodePoint < 128 then
    Exit(Char(CodePoint) in ['a'..'z', 'A'..'Z', '0'..'9', '_']);
  if CodePoint > $FFFF then
    Exit(not IsPictographic(CodePoint));
  Result := TCharacter.IsLetterOrDigit(WideChar(CodePoint)) or IsExtend(CodePoint) or (CodePoint = $2019);
end;

procedure SegmentText(Segments: TSegments; const Text: UnicodeString);
var
  Index, Size, Regional, Count: Integer;
  Previous, Before, After: LongWord;
  Starts: array of Integer;
  WordLike: array of Boolean;
  InWord, Continues: Boolean;

  procedure Start(Position: Integer; IsWord: Boolean);
  begin
    SetLength(Starts, Count + 1);
    SetLength(WordLike, Count + 1);
    Starts[Count] := Position;
    WordLike[Count] := IsWord;
    Inc(Count);
  end;

begin
  Starts := nil;
  WordLike := nil;
  Count := 0;
  Index := 1;
  Previous := 0;
  Before := 0;
  Regional := 0;
  InWord := False;
  while Index <= Length(Text) do
  begin
    After := CodePointAt(Text, Index, Size);
    if Index = 1 then
      Continues := False
    else if Segments.Granularity = 'grapheme' then
      Continues := GraphemeContinues(Previous, Before, After, Regional)
    else if Segments.Granularity = 'word' then
      Continues := GraphemeContinues(Previous, Before, After, Regional) or
        (InWord and IsWordCharacter(After)) or
        (not InWord and IsJsSpace(Before) and IsJsSpace(After)) or
        (InWord and ((After = Ord('''')) or (After = Ord('.'))) and (Index + Size <= Length(Text)) and
        IsWordCharacter(Ord(Text[Index + Size])) and (Before <> Ord('.')))
    else
      Continues := not ((Index > 2) and IsJsSpace(Before) and (Count > 0) and
        CharInSet(Char(Previous and $7F), ['.', '!', '?']) and not IsJsSpace(After)) and
        not ((Index > 1) and ((Before = 10) and not IsJsSpace(After)));
    if not Continues then
    begin
      InWord := IsWordCharacter(After);
      Start(Index - 1, (Segments.Granularity = 'word') and InWord);
    end
    else if (Segments.Granularity = 'word') and IsWordCharacter(After) then
      InWord := True;
    if (After >= $1F1E6) and (After <= $1F1FF) then
      Inc(Regional)
    else
      Regional := 0;
    if Segments.Granularity = 'sentence' then
    begin
      if not IsJsSpace(After) then
        Previous := After;
    end
    else
      Previous := Before;
    Before := After;
    Inc(Index, Size);
  end;
  Segments.Starts := Starts;
  Segments.WordLike := WordLike;
end;

function SegmentData(R: TJsRealm; Segments: TSegments; Index: Integer): TJsValue;
var
  Item: TJsObject;
  Input: TJsString;
  Finish: Integer;
begin
  Input := JsAsString(Segments.Input);
  if Index + 1 < Length(Segments.Starts) then
    Finish := Segments.Starts[Index + 1]
  else
    Finish := Input.Length;
  Item := R.NewPlainObject;
  Item.CreateDataProperty(R, R.Intern('segment'), JsStringValue(SubString(R.Heap, Input, Segments.Starts[Index],
    Finish - Segments.Starts[Index])));
  Item.CreateDataProperty(R, R.Intern('index'), JsInteger(Segments.Starts[Index]));
  Item.CreateDataProperty(R, R.Intern('input'), Segments.Input);
  if Segments.Granularity = 'word' then
    Item.CreateDataProperty(R, R.Intern('isWordLike'), JsBoolean(Segments.WordLike[Index]));
  Result := JsObjectValue(Item);
end;

function SegmenterSegment(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Service: TIntlService;
  Text: TJsString;
  Segments: TSegments;
begin
  if not ThisService(R, This, TIntlSegmenter, 'Intl.Segmenter.prototype.segment', Service) then
    Exit(JsException);
  Text := ToJsString(R, Arg(Args, ArgCount, 0));
  if Text = nil then
    Exit(JsException);
  Segments := TSegments(R.NewObjectOfClass(TSegments, R.Intrinsics[inIntlSegmentsPrototype], ocObject));
  Segments.Input := JsStringValue(Text);
  Segments.Granularity := TIntlSegmenter(Service).Granularity;
  SegmentText(Segments, StringToUnicode(R.Heap, Text));
  Result := JsObjectValue(Segments);
end;

function SegmentsContaining(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Segments: TSegments;
  Number: Double;
  Index: Integer;
begin
  if not JsIsObject(This) or not (JsAsObject(This) is TSegments) then
    Exit(R.ThrowTypeError('Method called on incompatible receiver'));
  Segments := TSegments(JsAsObject(This));
  if not ToIntegerOrInfinity(R, Arg(Args, ArgCount, 0), Number) then
    Exit(JsException);
  if (Number < 0) or (Number >= JsAsString(Segments.Input).Length) then
    Exit(JsUndefined);
  Index := High(Segments.Starts);
  while (Index > 0) and (Segments.Starts[Index] > Number) do
    Dec(Index);
  Result := SegmentData(R, Segments, Index);
end;

function SegmentsIterator(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Source, Iterator: TSegments;
begin
  if not JsIsObject(This) or not (JsAsObject(This) is TSegments) then
    Exit(R.ThrowTypeError('Method called on incompatible receiver'));
  Source := TSegments(JsAsObject(This));
  Iterator := TSegments(R.NewObjectOfClass(TSegments, R.Intrinsics[inIntlSegmentIteratorPrototype], ocIterator));
  Iterator.Input := Source.Input;
  Iterator.Granularity := Source.Granularity;
  Iterator.Starts := Source.Starts;
  Iterator.WordLike := Source.WordLike;
  Result := JsObjectValue(Iterator);
end;

function SegmentIteratorNext(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Iterator: TSegments;
begin
  if not JsIsObject(This) or not (JsAsObject(This) is TSegments) then
    Exit(R.ThrowTypeError('Method called on incompatible receiver'));
  Iterator := TSegments(JsAsObject(This));
  if Iterator.Position >= Length(Iterator.Starts) then
    Exit(CreateIterResult(R, JsUndefined, True));
  Result := CreateIterResult(R, SegmentData(R, Iterator, Iterator.Position), False);
  Inc(Iterator.Position);
end;

function SegmenterResolvedOptions(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Service: TIntlService;
  Options: TJsObject;
begin
  if not ThisService(R, This, TIntlSegmenter, 'Intl.Segmenter.prototype.resolvedOptions', Service) then
    Exit(JsException);
  Options := R.NewPlainObject;
  PutOption(R, Options, 'locale', Service.Locale);
  PutOption(R, Options, 'granularity', TIntlSegmenter(Service).Granularity);
  Result := JsObjectValue(Options);
end;

function SegmenterSupportedLocalesOf(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
begin
  Result := SupportedLocalesOf(R, Arg(Args, ArgCount, 0), Arg(Args, ArgCount, 1));
end;

procedure InstallIntlSegmenter(R: TJsRealm; Intl: TJsObject);
var
  Prototype, Segments, SegmentIterator: TJsObject;
  Constructor_: TJsNativeFunction;
begin
  Prototype := R.NewObject(R.Intrinsics[inObjectPrototype]);
  R.Intrinsics[inIntlSegmenterPrototype] := Prototype;
  Constructor_ := DefineConstructor(R, Intl, 'Segmenter', @SegmenterConstructor, 0, Prototype);
  DefineMethod(R, Constructor_, 'supportedLocalesOf', @SegmenterSupportedLocalesOf, 1);
  Prototype.DefineData(R, R.Runtime.SymbolValue(wsToStringTag), R.NewString('Intl.Segmenter'), PropertyConfigurable);
  DefineMethod(R, Prototype, 'segment', @SegmenterSegment, 1);
  DefineMethod(R, Prototype, 'resolvedOptions', @SegmenterResolvedOptions, 0);
  Segments := R.NewObject(R.Intrinsics[inObjectPrototype]);
  R.Intrinsics[inIntlSegmentsPrototype] := Segments;
  DefineMethod(R, Segments, 'containing', @SegmentsContaining, 1);
  DefineSymbolMethod(R, Segments, wsIterator, '[Symbol.iterator]', @SegmentsIterator, 0);
  SegmentIterator := R.NewObject(R.Intrinsics[inIteratorPrototype]);
  R.Intrinsics[inIntlSegmentIteratorPrototype] := SegmentIterator;
  DefineMethod(R, SegmentIterator, 'next', @SegmentIteratorNext, 0);
  SegmentIterator.DefineData(R, R.Runtime.SymbolValue(wsToStringTag), R.NewString('Segmenter String Iterator'),
    PropertyConfigurable);
end;

end.
