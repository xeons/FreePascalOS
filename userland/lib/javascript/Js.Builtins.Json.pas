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
  JSON: parse (with a reviver) and stringify (with a replacer function
  or property list, indentation, toJSON, cycle detection).
}
unit Js.Builtins.Json;

{$mode objfpc}{$H+}
{$R-}{$Q-}

interface

uses
  SysUtils,
  Math,
  Js.Values,
  Js.Heap,
  Js.Strings,
  Js.Symbols,
  Js.Atoms,
  Js.Shapes,
  Js.Runtime,
  Js.Objects,
  Js.Functions,
  Js.BigIntegers,
  Js.Conversions,
  Js.Operations,
  Js.Interpreter;

procedure InstallJson(R: TJsInterpreterRealm);
{ JSON.parse of a string value (a SyntaxError thrown when it is not
  JSON). }
function ParseJsonText(R: TJsRealm; Text: TJsValue): TJsValue;

implementation

uses
  Js.Builtins.Arrays,
  Js.Builtins.Objects;

const
  { How deep JSON.parse and JSON.stringify nest arrays and objects
    (both recurse): deeper raises a RangeError, not a stack overflow. }
  JsonNestingLimit = 5000;


type
  { What JSON.rawJSON makes ([[IsRawJSON]]): a frozen null-prototype
    object whose rawJSON text stringify writes as it is. }
  TJsRawJson = class(TJsObject);

type
  TUnits = record
    Data: array of Word;
    Count: Integer;
  end;

procedure Put(var Units: TUnits; Value: Word); inline;
begin
  if Units.Count >= Length(Units.Data) then
    SetLength(Units.Data, Length(Units.Data) * 2 + 64);
  Units.Data[Units.Count] := Value;
  Inc(Units.Count);
end;

procedure PutAscii(var Units: TUnits; const Text: string);
var
  Index: Integer;
begin
  for Index := 1 to Length(Text) do
    Put(Units, Byte(Text[Index]));
end;

procedure PutString(var Units: TUnits; Text: TJsString);
var
  Index: Integer;
begin
  for Index := 0 to Text.Length - 1 do
    Put(Units, Text.CharAt(Index));
end;

{ Parsing }

type
  { A JSON Parse Record (JSON.parse source text access): what a value
    parsed as, for a reviver's context while the value is still there. }
  TJsonParseRecord = class
  public
    Value: TJsValue;
    { A primitive value's source text. }
    SourceStart: Integer;
    SourceFinish: Integer;
    Elements: array of TJsonParseRecord;
    EntryKeys: array of TJsValue;
    Entries: array of TJsonParseRecord;
    procedure AddEntry(const Key: TJsValue; Entry: TJsonParseRecord);
    function EntryFor(R: TJsRealm; const Key: TJsValue): TJsonParseRecord;
  end;

  { The records of one parse: they are freed together, and their values
    are kept alive (Kept, a rooted array) so that a value the reviver
    took out cannot be collected and another made at its address. }
  TJsonParseRecords = class
  private
    FItems: array of TJsonParseRecord;
    FCount: Integer;
  public
    Kept: TJsArray;
    destructor Destroy; override;
    function NewRecord: TJsonParseRecord;
  end;

  TJsonParser = record
    Realm: TJsRealm;
    Text: TJsString;
    Position: Integer;
    Depth: Integer;
    { With a reviver: the records made, and the record of the value
      parsed last (nil otherwise). }
    Records: TJsonParseRecords;
    LastRecord: TJsonParseRecord;
  end;

procedure TJsonParseRecord.AddEntry(const Key: TJsValue; Entry: TJsonParseRecord);
begin
  SetLength(EntryKeys, Length(EntryKeys) + 1);
  EntryKeys[High(EntryKeys)] := Key;
  SetLength(Entries, Length(Entries) + 1);
  Entries[High(Entries)] := Entry;
end;

{ The record of the entry with this key (the last of duplicates). }
function TJsonParseRecord.EntryFor(R: TJsRealm; const Key: TJsValue): TJsonParseRecord;
var
  Index: Integer;
begin
  for Index := High(Entries) downto 0 do
    if SameValue(EntryKeys[Index], Key, R.Heap) then
      Exit(Entries[Index]);
  Result := nil;
end;

destructor TJsonParseRecords.Destroy;
var
  Index: Integer;
begin
  for Index := 0 to FCount - 1 do
    FItems[Index].Free;
  inherited Destroy;
end;

function TJsonParseRecords.NewRecord: TJsonParseRecord;
begin
  if FCount >= Length(FItems) then
    SetLength(FItems, FCount * 2 + 16);
  Result := TJsonParseRecord.Create;
  FItems[FCount] := Result;
  Inc(FCount);
end;

{ Notes a value parsed with the parse's records: kept alive, and the
  last record made. }
procedure NoteRecord(var Parser: TJsonParser; Recorded: TJsonParseRecord; const Value: TJsValue);
begin
  Recorded.Value := Value;
  AppendElement(Parser.Realm, Parser.Records.Kept, Value);
  Parser.LastRecord := Recorded;
end;

function Fail(var Parser: TJsonParser; const Message: string): TJsValue;
var
  Shown: string;
begin
  if Parser.Position >= Parser.Text.Length then
    Shown := 'Unexpected end of JSON input'
  else
    Shown := 'Unexpected token ' + StringToUtf8(Parser.Realm.Heap, SubString(Parser.Realm.Heap, Parser.Text,
      Parser.Position, 1)) + ' in JSON at position ' + IntToStr(Parser.Position);
  if Message <> '' then
    Shown := Message + ' at position ' + IntToStr(Parser.Position);
  Result := Parser.Realm.ThrowError(ekSyntax, Shown);
end;

procedure SkipSpace(var Parser: TJsonParser);
var
  Code: Word;
begin
  while Parser.Position < Parser.Text.Length do
  begin
    Code := Parser.Text.CharAt(Parser.Position);
    if (Code = 32) or (Code = 9) or (Code = 10) or (Code = 13) then
      Inc(Parser.Position)
    else
      Break;
  end;
end;

function Current(var Parser: TJsonParser): Integer; inline;
begin
  if Parser.Position < Parser.Text.Length then
    Result := Parser.Text.CharAt(Parser.Position)
  else
    Result := -1;
end;

{ A string with escapes, from its first character at Start to past its
  closing quote. }
function ParseEscapedString(var Parser: TJsonParser; Start: Integer): TJsValue;
var
  Units: TUnits;
  Code: Integer;
  Value, Index, Digit: Integer;
begin
  Units.Data := nil;
  Units.Count := 0;
  for Index := Start to Parser.Position - 1 do
    Put(Units, Parser.Text.CharAt(Index));
  while True do
  begin
    Code := Current(Parser);
    if Code < 0 then
      Exit(Fail(Parser, 'Unterminated string in JSON'));
    if Code = Ord('"') then
      Break;
    if Code < 32 then
      Exit(Fail(Parser, 'Bad control character in string literal in JSON'));
    if Code = Ord('\') then
    begin
      Inc(Parser.Position);
      Code := Current(Parser);
      case Code of
        Ord('"'): Put(Units, Ord('"'));
        Ord('\'): Put(Units, Ord('\'));
        Ord('/'): Put(Units, Ord('/'));
        Ord('b'): Put(Units, 8);
        Ord('f'): Put(Units, 12);
        Ord('n'): Put(Units, 10);
        Ord('r'): Put(Units, 13);
        Ord('t'): Put(Units, 9);
        Ord('u'):
          begin
            Value := 0;
            for Index := 1 to 4 do
            begin
              Inc(Parser.Position);
              Code := Current(Parser);
              case Code of
                Ord('0')..Ord('9'): Digit := Code - Ord('0');
                Ord('a')..Ord('f'): Digit := Code - Ord('a') + 10;
                Ord('A')..Ord('F'): Digit := Code - Ord('A') + 10;
              else
                Exit(Fail(Parser, 'Bad Unicode escape in JSON'));
              end;
              Value := Value * 16 + Digit;
            end;
            Put(Units, Value);
          end;
      else
        Exit(Fail(Parser, 'Bad escaped character in JSON'));
      end;
      Inc(Parser.Position);
      Continue;
    end;
    Put(Units, Code);
    Inc(Parser.Position);
  end;
  if Units.Count = 0 then
    Result := Parser.Realm.Atom(anEmpty)
  else
    Result := JsStringValue(NewUtf16String(Parser.Realm.Heap, @Units.Data[0], Units.Count));
  Inc(Parser.Position);
end;

{ The property key of a string without escapes: interned straight from
  a Latin-1 text (no string made when the name is known). }
function PlainKey(var Parser: TJsonParser; Start, Count: Integer): TJsValue;
var
  Atom: TJsString;
  Index: LongWord;
begin
  if Parser.Text.IsWide then
    Exit(ToPropertyKey(Parser.Realm, JsStringValue(SubString(Parser.Realm.Heap, Parser.Text, Start, Count))));
  Atom := Parser.Realm.Runtime.Atoms.InternLatin1(Parser.Text.Chars8 + Start, Count);
  if Atom.ArrayIndex(Index) and (Index <= 2147483647) then
    Result := JsInteger(LongInt(Index))
  else
    Result := JsStringValue(Atom);
end;

{ A string at the opening quote: its value, or as a property key. }
function ParseString(var Parser: TJsonParser; AsKey: Boolean): TJsValue;
var
  Code: Word;
  Start: Integer;
begin
  Inc(Parser.Position);
  Start := Parser.Position;
  while Parser.Position < Parser.Text.Length do
  begin
    Code := Parser.Text.CharAt(Parser.Position);
    if Code = Ord('"') then
    begin
      if AsKey then
        Result := PlainKey(Parser, Start, Parser.Position - Start)
      else
        Result := JsStringValue(SubString(Parser.Realm.Heap, Parser.Text, Start, Parser.Position - Start));
      Inc(Parser.Position);
      Exit;
    end;
    if (Code = Ord('\')) or (Code < 32) then
      Break;
    Inc(Parser.Position);
  end;
  Result := ParseEscapedString(Parser, Start);
  if AsKey and (Result <> JsException) then
    Result := ToPropertyKey(Parser.Realm, Result);
end;

function NumberFromText(var Parser: TJsonParser; Start: Integer): TJsValue;
var
  Text: string;
  Index: Integer;
begin
  Text := '';
  SetLength(Text, Parser.Position - Start);
  for Index := Start to Parser.Position - 1 do
    Text[Index - Start + 1] := Char(Parser.Text.CharAt(Index));
  Result := JsNumber(TextToNumber(Text));
end;

function ParseNumber(var Parser: TJsonParser): TJsValue;
const
  { Integers of up to 15 digits are exact in a double. }
  LongestExactInteger = 15;
var
  Start: Integer;
  Negative, IsInteger: Boolean;
  Magnitude: Int64;

  procedure Digits;
  begin
    while (Current(Parser) >= Ord('0')) and (Current(Parser) <= Ord('9')) do
    begin
      Magnitude := Magnitude * 10 + (Current(Parser) - Ord('0'));
      Inc(Parser.Position);
      if Parser.Position - Start > LongestExactInteger + 1 then
        Magnitude := 0;
    end;
  end;

begin
  Start := Parser.Position;
  Magnitude := 0;
  IsInteger := True;
  Negative := Current(Parser) = Ord('-');
  if Negative then
    Inc(Parser.Position);
  if Current(Parser) = Ord('0') then
    Inc(Parser.Position)
  else if (Current(Parser) >= Ord('1')) and (Current(Parser) <= Ord('9')) then
    Digits
  else
    Exit(Fail(Parser, ''));
  if Current(Parser) = Ord('.') then
  begin
    IsInteger := False;
    Inc(Parser.Position);
    if not ((Current(Parser) >= Ord('0')) and (Current(Parser) <= Ord('9'))) then
      Exit(Fail(Parser, ''));
    Digits;
  end;
  if (Current(Parser) = Ord('e')) or (Current(Parser) = Ord('E')) then
  begin
    IsInteger := False;
    Inc(Parser.Position);
    if (Current(Parser) = Ord('+')) or (Current(Parser) = Ord('-')) then
      Inc(Parser.Position);
    if not ((Current(Parser) >= Ord('0')) and (Current(Parser) <= Ord('9'))) then
      Exit(Fail(Parser, ''));
    Digits;
  end;
  { An exact integer (but -0, a double) without the text conversion. }
  if IsInteger and (Parser.Position - Start - Ord(Negative) <= LongestExactInteger) and
    not (Negative and (Magnitude = 0)) then
  begin
    if Negative then
      Magnitude := -Magnitude;
    Exit(JsNumber(Double(Magnitude)));
  end;
  Result := NumberFromText(Parser, Start);
end;

function MatchWord(var Parser: TJsonParser; const Word: string): Boolean;
var
  Index: Integer;
begin
  for Index := 1 to Length(Word) do
    if (Parser.Position + Index - 1 >= Parser.Text.Length) or
      (Parser.Text.CharAt(Parser.Position + Index - 1) <> Ord(Word[Index])) then
      Exit(False);
  Inc(Parser.Position, Length(Word));
  Result := True;
end;

function ParseValue(var Parser: TJsonParser): TJsValue; forward;

{ An object at its opening brace. }
function ParseObject(var Parser: TJsonParser): TJsValue;
var
  Target: TJsObject;
  Key, Value: TJsValue;
  Mark: Integer;
  Recorded: TJsonParseRecord;
begin
  Inc(Parser.Position);
  Recorded := nil;
  if Parser.Records <> nil then
    Recorded := Parser.Records.NewRecord;
  Target := Parser.Realm.NewPlainObject;
  Mark := Parser.Realm.Runtime.PushRoot(JsObjectValue(Target));
  try
    SkipSpace(Parser);
    if Current(Parser) = Ord('}') then
    begin
      Inc(Parser.Position);
      if Recorded <> nil then
        NoteRecord(Parser, Recorded, JsObjectValue(Target));
      Exit(JsObjectValue(Target));
    end;
    while True do
    begin
      SkipSpace(Parser);
      if Current(Parser) <> Ord('"') then
        Exit(Fail(Parser, ''));
      Key := ParseString(Parser, True);
      if Key = JsException then
        Exit(JsException);
      SkipSpace(Parser);
      if Current(Parser) <> Ord(':') then
        Exit(Fail(Parser, ''));
      Inc(Parser.Position);
      Value := ParseValue(Parser);
      if Value = JsException then
        Exit(JsException);
      Target.CreateDataProperty(Parser.Realm, Key, Value);
      if Recorded <> nil then
      begin
        AppendElement(Parser.Realm, Parser.Records.Kept, Key);
        Recorded.AddEntry(Key, Parser.LastRecord);
      end;
      SkipSpace(Parser);
      if Current(Parser) = Ord(',') then
      begin
        Inc(Parser.Position);
        Continue;
      end;
      if Current(Parser) = Ord('}') then
      begin
        Inc(Parser.Position);
        Break;
      end;
      Exit(Fail(Parser, ''));
    end;
    Result := JsObjectValue(Target);
    if Recorded <> nil then
      NoteRecord(Parser, Recorded, Result);
  finally
    Parser.Realm.Runtime.PopRoots(Mark);
  end;
end;

{ An array at its opening bracket. }
function ParseArray(var Parser: TJsonParser): TJsValue;
var
  Created: TJsArray;
  Value: TJsValue;
  Mark: Integer;
  Recorded: TJsonParseRecord;
begin
  Inc(Parser.Position);
  Recorded := nil;
  if Parser.Records <> nil then
    Recorded := Parser.Records.NewRecord;
  Created := Parser.Realm.NewArray(0);
  Mark := Parser.Realm.Runtime.PushRoot(JsObjectValue(Created));
  try
    SkipSpace(Parser);
    if Current(Parser) = Ord(']') then
    begin
      Inc(Parser.Position);
      if Recorded <> nil then
        NoteRecord(Parser, Recorded, JsObjectValue(Created));
      Exit(JsObjectValue(Created));
    end;
    while True do
    begin
      Value := ParseValue(Parser);
      if Value = JsException then
        Exit(JsException);
      AppendElement(Parser.Realm, Created, Value);
      if Recorded <> nil then
      begin
        SetLength(Recorded.Elements, Length(Recorded.Elements) + 1);
        Recorded.Elements[High(Recorded.Elements)] := Parser.LastRecord;
      end;
      SkipSpace(Parser);
      if Current(Parser) = Ord(',') then
      begin
        Inc(Parser.Position);
        Continue;
      end;
      if Current(Parser) = Ord(']') then
      begin
        Inc(Parser.Position);
        Break;
      end;
      Exit(Fail(Parser, ''));
    end;
    Result := JsObjectValue(Created);
    if Recorded <> nil then
      NoteRecord(Parser, Recorded, Result);
  finally
    Parser.Realm.Runtime.PopRoots(Mark);
  end;
end;

function ParseValue(var Parser: TJsonParser): TJsValue;
var
  Start: Integer;
  Recorded: TJsonParseRecord;
begin
  SkipSpace(Parser);
  Start := Parser.Position;
  if Parser.Depth >= JsonNestingLimit then
    Exit(Parser.Realm.ThrowRangeError('JSON nesting too deep'));
  Inc(Parser.Depth);
  case Current(Parser) of
    Ord('{'):
      Result := ParseObject(Parser);
    Ord('['):
      Result := ParseArray(Parser);
    Ord('"'):
      Result := ParseString(Parser, False);
    Ord('-'), Ord('0')..Ord('9'):
      Result := ParseNumber(Parser);
    Ord('t'):
      if MatchWord(Parser, 'true') then
        Result := JsTrue
      else
        Result := Fail(Parser, '');
    Ord('f'):
      if MatchWord(Parser, 'false') then
        Result := JsFalse
      else
        Result := Fail(Parser, '');
    Ord('n'):
      if MatchWord(Parser, 'null') then
        Result := JsNull
      else
        Result := Fail(Parser, '');
  else
    Result := Fail(Parser, '');
  end;
  Dec(Parser.Depth);
  if (Parser.Records <> nil) and (Result <> JsException) and not JsIsObject(Result) then
  begin
    Recorded := Parser.Records.NewRecord;
    Recorded.SourceStart := Start;
    Recorded.SourceFinish := Parser.Position;
    NoteRecord(Parser, Recorded, Result);
  end;
end;

{ InternalizeJSONProperty: the reviver is called for every value
  from the leaves up, with a context whose source is the value's text
  while the value is still the one parsed (Parsed). }
function Internalize(R: TJsRealm; Holder: TJsObject; Key: TJsValue; Reviver: TJsValue; Text: TJsString;
  Parsed: TJsonParseRecord): TJsValue;
var
  Value, Element: TJsValue;
  Target, Context: TJsObject;
  ValueIsArray: Boolean;
  Length_, Index: Int64;
  Keys, EnumerableKeys: TJsValueList;
  KeyIndex, Count, Mark: Integer;
  Arguments: array[0..2] of TJsValue;
  Desc: TJsPropertyDescriptor;
  Child: TJsonParseRecord;
begin
  Value := Holder.GetValue(R, Key);
  if Value = JsException then
    Exit(JsException);
  Context := R.NewPlainObject;
  Mark := R.Runtime.PushRoot(JsObjectValue(Context));
  try
    R.Runtime.PushRoot(Value);
    if (Parsed <> nil) and not SameValue(Parsed.Value, Value, R.Heap) then
      Parsed := nil;
    if (Parsed <> nil) and not JsIsObject(Value) then
      Context.CreateDataProperty(R, R.Intern('source'), JsStringValue(SubString(R.Heap, Text, Parsed.SourceStart,
        Parsed.SourceFinish - Parsed.SourceStart)));
    if JsIsObject(Value) then
    begin
      Target := JsAsObject(Value);
      if not IsArray(R, Value, ValueIsArray) then
        Exit(JsException);
      if ValueIsArray then
      begin
        if not LengthOfArrayLike(R, Target, Length_) then
          Exit(JsException);
        for Index := 0 to Length_ - 1 do
        begin
          Child := nil;
          if (Parsed <> nil) and (Index <= High(Parsed.Elements)) then
            Child := Parsed.Elements[Index];
          Element := Internalize(R, Target, IndexKey(R, Index), Reviver, Text, Child);
          if Element = JsException then
            Exit(JsException);
          if Element = JsUndefined then
          begin
            if Target.DeleteProperty(R, IndexKey(R, Index)) < 0 then
              Exit(JsException);
          end
          else if Target.DefineOwnProperty(R, IndexKey(R, Index), DataDescriptor(Element, PropertyDefault),
            False) < 0 then
            Exit(JsException);
        end;
      end
      else
      begin
        { EnumerableOwnProperties: the keys as they are before the
          reviver runs. }
        if not Target.OwnPropertyKeys(R, KeysStrings, Keys) then
          Exit(JsException);
        EnumerableKeys := nil;
        SetLength(EnumerableKeys, System.Length(Keys));
        Count := 0;
        for KeyIndex := 0 to High(Keys) do
        begin
          case Target.GetOwnProperty(R, Keys[KeyIndex], Desc) of
            -1: Exit(JsException);
            0: Continue;
          end;
          if (Desc.Flags and PropertyEnumerable) = 0 then
            Continue;
          EnumerableKeys[Count] := Keys[KeyIndex];
          Inc(Count);
        end;
        for KeyIndex := 0 to Count - 1 do
        begin
          Child := nil;
          if Parsed <> nil then
            Child := Parsed.EntryFor(R, EnumerableKeys[KeyIndex]);
          Element := Internalize(R, Target, EnumerableKeys[KeyIndex], Reviver, Text, Child);
          if Element = JsException then
            Exit(JsException);
          if Element = JsUndefined then
          begin
            if Target.DeleteProperty(R, EnumerableKeys[KeyIndex]) < 0 then
              Exit(JsException);
          end
          else if Target.DefineOwnProperty(R, EnumerableKeys[KeyIndex], DataDescriptor(Element, PropertyDefault),
            False) < 0 then
            Exit(JsException);
        end;
      end;
    end;
    Arguments[0] := KeyToStringValue(R, Key);
    Arguments[1] := Value;
    Arguments[2] := JsObjectValue(Context);
    Result := R.Call(Reviver, JsObjectValue(Holder), @Arguments[0], 3);
  finally
    R.Runtime.PopRoots(Mark);
  end;
end;

function JsonParse(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Parser: TJsonParser;
  Text: TJsString;
  Root: TJsObject;
  Mark: Integer;
  Reviving: Boolean;
begin
  Text := ToJsString(R, Arg(Args, ArgCount, 0));
  if Text = nil then
    Exit(JsException);
  Text.Flatten(R.Heap);
  Reviving := JsIsCallable(Arg(Args, ArgCount, 1));
  Parser := Default(TJsonParser);
  Parser.Realm := R;
  Parser.Text := Text;
  Mark := R.Runtime.PushRoot(JsStringValue(Text));
  try
    if Reviving then
    begin
      Parser.Records := TJsonParseRecords.Create;
      Parser.Records.Kept := R.NewArray(0);
      R.Runtime.PushRoot(JsObjectValue(Parser.Records.Kept));
    end;
    Result := ParseValue(Parser);
    if Result = JsException then
      Exit;
    SkipSpace(Parser);
    if Parser.Position < Text.Length then
      Exit(Fail(Parser, ''));
    if Reviving then
    begin
      Root := R.NewPlainObject;
      Root.CreateDataProperty(R, R.Atom(anEmpty), Result);
      R.Runtime.PushRoot(JsObjectValue(Root));
      Result := Internalize(R, Root, R.Atom(anEmpty), Args^[1], Text, Parser.LastRecord);
    end;
  finally
    R.Runtime.PopRoots(Mark);
    Parser.Records.Free;
  end;
end;

function ParseJsonText(R: TJsRealm; Text: TJsValue): TJsValue;
begin
  Result := JsonParse(R, JsUndefined, PJsValueArray(@Text), 1, nil, JsUndefined);
end;

{ Stringifying }

type
  TJsonWriter = record
    Realm: TJsRealm;
    Output: TUnits;
    Replacer: TJsValue;
    PropertyList: TJsValueList;
    HasPropertyList: Boolean;
    Gap: string;
    Indent: string;
    Stack: array of TJsObject;
  end;

const
  HexDigits = '0123456789abcdef';

{ A quote, a backslash or a control character, escaped. }
procedure PutEscaped(var Units: TUnits; Code: Word);
begin
  case Code of
    Ord('"'): PutAscii(Units, '\"');
    Ord('\'): PutAscii(Units, '\\');
    8: PutAscii(Units, '\b');
    12: PutAscii(Units, '\f');
    10: PutAscii(Units, '\n');
    13: PutAscii(Units, '\r');
    9: PutAscii(Units, '\t');
  else
    PutAscii(Units, '\u00' + HexDigits[(Code shr 4) + 1] + HexDigits[(Code and 15) + 1]);
  end;
end;

function NeedsEscape(Code: Word): Boolean; inline;
begin
  Result := (Code < 32) or (Code = Ord('"')) or (Code = Ord('\'));
end;

procedure QuoteLatin1(var Units: TUnits; Characters: PByte; Count: Integer);
var
  Index: Integer;
begin
  for Index := 0 to Count - 1 do
    if NeedsEscape(Characters[Index]) then
      PutEscaped(Units, Characters[Index])
    else
      Put(Units, Characters[Index]);
end;

{ \uXXXX for a lone surrogate. }
procedure PutUnicodeEscape(var Units: TUnits; Code: Word);
begin
  PutAscii(Units, '\u' + HexDigits[(Code shr 12) + 1] + HexDigits[((Code shr 8) and 15) + 1] +
    HexDigits[((Code shr 4) and 15) + 1] + HexDigits[(Code and 15) + 1]);
end;

procedure QuoteJson(var Writer: TJsonWriter; Text: TJsString);
var
  Index: Integer;
  Code, Next: Word;
begin
  Text.Flatten(Writer.Realm.Heap);
  Put(Writer.Output, Ord('"'));
  if not Text.IsWide then
  begin
    QuoteLatin1(Writer.Output, Text.Chars8, Text.Length);
    Put(Writer.Output, Ord('"'));
    Exit;
  end;
  Index := 0;
  while Index < Text.Length do
  begin
    Code := Text.CharAt(Index);
    if NeedsEscape(Code) then
      PutEscaped(Writer.Output, Code)
    else
    begin
      if (Code >= $D800) and (Code <= $DFFF) then
      begin
        Next := 0;
        if Index + 1 < Text.Length then
          Next := Text.CharAt(Index + 1);
        if (Code <= $DBFF) and (Next >= $DC00) and (Next <= $DFFF) then
        begin
          Put(Writer.Output, Code);
          Put(Writer.Output, Next);
          Inc(Index);
        end
        else
          PutUnicodeEscape(Writer.Output, Code);
      end
      else
        Put(Writer.Output, Code);
    end;
    Inc(Index);
  end;
  Put(Writer.Output, Ord('"'));
end;

procedure PutInteger(var Units: TUnits; Value: LongInt);
var
  Digits: array[0..11] of Byte;
  Count: Integer;
  Magnitude: LongWord;
begin
  if Value < 0 then
  begin
    Put(Units, Ord('-'));
    Magnitude := LongWord(-Int64(Value));
  end
  else
    Magnitude := LongWord(Value);
  Count := 0;
  repeat
    Digits[Count] := Ord('0') + Magnitude mod 10;
    Magnitude := Magnitude div 10;
    Inc(Count);
  until Magnitude = 0;
  while Count > 0 do
  begin
    Dec(Count);
    Put(Units, Digits[Count]);
  end;
end;

{ Writes the value of Holder[Key]; Wrote False when nothing is written
  (undefined, functions, symbols). False when it threw. }
function SerializeProperty(var Writer: TJsonWriter; Holder: TJsObject; Key: TJsValue; Value: TJsValue;
  out Wrote: Boolean): Boolean; forward;

procedure NewLine(var Writer: TJsonWriter);
begin
  Put(Writer.Output, 10);
  PutAscii(Writer.Output, Writer.Indent);
end;

function SerializeObject(var Writer: TJsonWriter; Target: TJsObject): Boolean;
var
  Keys: TJsValueList;
  Index, Position, Mark: Integer;
  Stepback: string;
  Desc: TJsPropertyDescriptor;
  First, Wrote: Boolean;
  Value: TJsValue;
  KeyText: TJsValue;
  SavedCount: Integer;
begin
  if System.Length(Writer.Stack) >= JsonNestingLimit then
  begin
    Writer.Realm.ThrowRangeError('JSON nesting too deep');
    Exit(False);
  end;
  for Index := 0 to High(Writer.Stack) do
    if Writer.Stack[Index] = Target then
    begin
      Writer.Realm.ThrowTypeError('Converting circular structure to JSON');
      Exit(False);
    end;
  SetLength(Writer.Stack, Length(Writer.Stack) + 1);
  Writer.Stack[High(Writer.Stack)] := Target;
  Stepback := Writer.Indent;
  Writer.Indent := Writer.Indent + Writer.Gap;
  Mark := Writer.Realm.Runtime.PushRoot(JsObjectValue(Target));
  try
    if Writer.HasPropertyList then
      Keys := Copy(Writer.PropertyList)
    else
    begin
      if not Target.OwnPropertyKeys(Writer.Realm, KeysStrings, Keys) then
        Exit(False);
      Position := 0;
      for Index := 0 to High(Keys) do
      begin
        if Target.GetOwnProperty(Writer.Realm, Keys[Index], Desc) <= 0 then
          Continue;
        if (Desc.Flags and PropertyEnumerable) = 0 then
          Continue;
        Keys[Position] := Keys[Index];
        Inc(Position);
      end;
      SetLength(Keys, Position);
    end;
    Put(Writer.Output, Ord('{'));
    First := True;
    for Index := 0 to High(Keys) do
    begin
      Value := Target.GetValue(Writer.Realm, Keys[Index]);
      if Value = JsException then
        Exit(False);
      SavedCount := Writer.Output.Count;
      if not First then
        Put(Writer.Output, Ord(','));
      if Writer.Gap <> '' then
        NewLine(Writer);
      KeyText := KeyToStringValue(Writer.Realm, Keys[Index]);
      QuoteJson(Writer, JsAsString(KeyText));
      Put(Writer.Output, Ord(':'));
      if Writer.Gap <> '' then
        Put(Writer.Output, Ord(' '));
      if not SerializeProperty(Writer, Target, Keys[Index], Value, Wrote) then
        Exit(False);
      if not Wrote then
        Writer.Output.Count := SavedCount
      else
        First := False;
    end;
    if (not First) and (Writer.Gap <> '') then
    begin
      Writer.Indent := Stepback;
      NewLine(Writer);
    end;
    Put(Writer.Output, Ord('}'));
    Result := True;
  finally
    Writer.Realm.Runtime.PopRoots(Mark);
    Writer.Indent := Stepback;
    SetLength(Writer.Stack, Length(Writer.Stack) - 1);
  end;
end;

function SerializeArray(var Writer: TJsonWriter; Target: TJsObject): Boolean;
var
  Index: Integer;
  Length: Int64;
  Stepback: string;
  Value: TJsValue;
  Wrote: Boolean;
  Position, Mark: Integer;
begin
  if System.Length(Writer.Stack) >= JsonNestingLimit then
  begin
    Writer.Realm.ThrowRangeError('JSON nesting too deep');
    Exit(False);
  end;
  for Index := 0 to High(Writer.Stack) do
    if Writer.Stack[Index] = Target then
    begin
      Writer.Realm.ThrowTypeError('Converting circular structure to JSON');
      Exit(False);
    end;
  SetLength(Writer.Stack, System.Length(Writer.Stack) + 1);
  Writer.Stack[High(Writer.Stack)] := Target;
  Stepback := Writer.Indent;
  Writer.Indent := Writer.Indent + Writer.Gap;
  Mark := Writer.Realm.Runtime.PushRoot(JsObjectValue(Target));
  try
    if not LengthOfArrayLike(Writer.Realm, Target, Length) then
      Exit(False);
    Put(Writer.Output, Ord('['));
    for Position := 0 to Length - 1 do
    begin
      if Position > 0 then
        Put(Writer.Output, Ord(','));
      if Writer.Gap <> '' then
        NewLine(Writer);
      Value := Target.GetValue(Writer.Realm, IndexKey(Writer.Realm, Position));
      if Value = JsException then
        Exit(False);
      if not SerializeProperty(Writer, Target, IndexKey(Writer.Realm, Position), Value, Wrote) then
        Exit(False);
      if not Wrote then
        PutAscii(Writer.Output, 'null');
    end;
    if (Length > 0) and (Writer.Gap <> '') then
    begin
      Writer.Indent := Stepback;
      NewLine(Writer);
    end;
    Put(Writer.Output, Ord(']'));
    Result := True;
  finally
    Writer.Realm.Runtime.PopRoots(Mark);
    Writer.Indent := Stepback;
    SetLength(Writer.Stack, System.Length(Writer.Stack) - 1);
  end;
end;

function SerializeProperty(var Writer: TJsonWriter; Holder: TJsObject; Key: TJsValue; Value: TJsValue;
  out Wrote: Boolean): Boolean;
var
  R: TJsRealm;
  ToJson: TJsValue;
  Pair: array[0..1] of TJsValue;
  Target: TJsObject;
  ValueIsArray: Boolean;
  Text: TJsString;
  Number: Double;
  Mark: Integer;
begin
  R := Writer.Realm;
  Wrote := False;
  Result := False;
  Mark := R.Runtime.PushRoot(Value);
  try
    if JsIsObject(Value) or JsIsBigInt(Value) then
    begin
      ToJson := GetPropertyByKey(R, Value, R.Atom(anToJSON));
      if ToJson = JsException then
        Exit;
      if JsIsCallable(ToJson) then
      begin
        Pair[0] := KeyToStringValue(R, Key);
        Value := R.Call(ToJson, Value, @Pair[0], 1);
        if Value = JsException then
          Exit;
        R.Runtime.SetRoot(Mark, Value);
      end;
    end;
    if Writer.Replacer <> JsUndefined then
    begin
      Pair[0] := KeyToStringValue(R, Key);
      Pair[1] := Value;
      Value := R.Call(Writer.Replacer, JsObjectValue(Holder), @Pair[0], 2);
      if Value = JsException then
        Exit;
      R.Runtime.SetRoot(Mark, Value);
    end;
    if JsIsObject(Value) and (JsAsObject(Value) is TJsRawJson) then
    begin
      Value := JsAsObject(Value).GetValue(R, R.Intern('rawJSON'));
      if Value = JsException then
        Exit;
      Text := ToJsString(R, Value);
      if Text = nil then
        Exit;
      PutString(Writer.Output, Text);
      Wrote := True;
      Exit(True);
    end;
    if JsIsObject(Value) then
    begin
      Target := JsAsObject(Value);
      case Target.ObjectClass of
        ocNumber:
          begin
            if not ToDouble(R, Value, Number) then
              Exit;
            Value := JsNumber(Number);
          end;
        ocString:
          begin
            Text := ToJsString(R, Value);
            if Text = nil then
              Exit;
            Value := JsStringValue(Text);
          end;
        ocBoolean, ocBigInt:
          Value := TJsPrimitiveObject(Target).PrimitiveValue;
      end;
    end;
    case Value of
      JsNull:
        begin
          PutAscii(Writer.Output, 'null');
          Wrote := True;
          Exit(True);
        end;
      JsTrue:
        begin
          PutAscii(Writer.Output, 'true');
          Wrote := True;
          Exit(True);
        end;
      JsFalse:
        begin
          PutAscii(Writer.Output, 'false');
          Wrote := True;
          Exit(True);
        end;
    end;
    if JsIsString(Value) then
    begin
      QuoteJson(Writer, JsAsString(Value));
      Wrote := True;
      Exit(True);
    end;
    if JsIsNumber(Value) then
    begin
      Number := JsNumberValue(Value);
      if JsIsInteger(Value) then
        PutInteger(Writer.Output, JsAsInteger(Value))
      else if IsFiniteDouble(Number) and not IsNaNDouble(Number) then
        PutAscii(Writer.Output, NumberToString(Number))
      else
        PutAscii(Writer.Output, 'null');
      Wrote := True;
      Exit(True);
    end;
    if JsIsBigInt(Value) then
    begin
      R.ThrowTypeError('Do not know how to serialize a BigInt');
      Exit;
    end;
    if JsIsObject(Value) and not JsIsCallable(Value) then
    begin
      Target := JsAsObject(Value);
      if not IsArray(Writer.Realm, Value, ValueIsArray) then
        Exit(False);
      if ValueIsArray then
        Result := SerializeArray(Writer, Target)
      else
        Result := SerializeObject(Writer, Target);
      Wrote := Result;
      Exit;
    end;
    Result := True;
  finally
    R.Runtime.PopRoots(Mark);
  end;
end;

function JsonStringify(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Writer: TJsonWriter;
  Replacer, Space, Item: TJsValue;
  Length, Index: Int64;
  Number: Double;
  Text: TJsString;
  Wrapper: TJsObject;
  Wrote, Duplicate, ReplacerIsArray: Boolean;
  Position, Mark: Integer;
begin
  Writer.Realm := R;
  Writer.Output.Data := nil;
  Writer.Output.Count := 0;
  Writer.Replacer := JsUndefined;
  Writer.PropertyList := nil;
  Writer.HasPropertyList := False;
  Writer.Gap := '';
  Writer.Indent := '';
  Writer.Stack := nil;
  Replacer := Arg(Args, ArgCount, 1);
  if JsIsCallable(Replacer) then
    Writer.Replacer := Replacer
  else if JsIsObject(Replacer) and not IsArray(R, Replacer, ReplacerIsArray) then
    Exit(JsException)
  else if JsIsObject(Replacer) and ReplacerIsArray then
  begin
    Writer.HasPropertyList := True;
    if not LengthOfArrayLike(R, JsAsObject(Replacer), Length) then
      Exit(JsException);
    for Index := 0 to Length - 1 do
    begin
      Item := JsAsObject(Replacer).GetValue(R, IndexKey(R, Index));
      if Item = JsException then
        Exit(JsException);
      if JsIsString(Item) or JsIsNumber(Item) or (JsIsObject(Item) and
        (JsAsObject(Item).ObjectClass in [ocString, ocNumber])) then
      begin
        Item := ToPropertyKey(R, Item);
        if Item = JsException then
          Exit(JsException);
        Duplicate := False;
        for Position := 0 to High(Writer.PropertyList) do
          if Writer.PropertyList[Position] = Item then
            Duplicate := True;
        if not Duplicate then
        begin
          SetLength(Writer.PropertyList, System.Length(Writer.PropertyList) + 1);
          Writer.PropertyList[High(Writer.PropertyList)] := Item;
        end;
      end;
    end;
  end;
  Space := Arg(Args, ArgCount, 2);
  if JsIsObject(Space) then
  begin
    if JsAsObject(Space).ObjectClass = ocNumber then
    begin
      if not ToDouble(R, Space, Number) then
        Exit(JsException);
      Space := JsNumber(Number);
    end
    else if JsAsObject(Space).ObjectClass = ocString then
    begin
      Text := ToJsString(R, Space);
      if Text = nil then
        Exit(JsException);
      Space := JsStringValue(Text);
    end;
  end;
  if JsIsNumber(Space) then
  begin
    Number := Min(10, JsNumberValue(Space));
    if Number >= 1 then
      Writer.Gap := StringOfChar(' ', Trunc(Number));
  end
  else if JsIsString(Space) then
    Writer.Gap := Copy(StringToUtf8(R.Heap, JsAsString(Space)), 1, 10);
  Wrapper := R.NewPlainObject;
  Wrapper.CreateDataProperty(R, R.Atom(anEmpty), Arg(Args, ArgCount, 0));
  Mark := R.Runtime.PushRoot(JsObjectValue(Wrapper));
  try
    if not SerializeProperty(Writer, Wrapper, R.Atom(anEmpty), Arg(Args, ArgCount, 0), Wrote) then
      Exit(JsException);
  finally
    R.Runtime.PopRoots(Mark);
  end;
  if not Wrote then
    Exit(JsUndefined);
  if Writer.Output.Count = 0 then
    Exit(R.Atom(anEmpty));
  Result := JsStringValue(NewUtf16String(R.Heap, @Writer.Output.Data[0], Writer.Output.Count));
end;

{ JSON.rawJSON(text): text that parses as a JSON primitive, with no
  white space around it. }
function JsonRawJson(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Text: TJsString;
  First, Final: Word;
  Made: TJsObject;
  Mark: Integer;
begin
  Text := ToJsString(R, Arg(Args, ArgCount, 0));
  if Text = nil then
    Exit(JsException);
  Text.Flatten(R.Heap);
  if Text.Length = 0 then
    Exit(R.ThrowError(ekSyntax, 'JSON.rawJSON needs text'));
  First := Text.CharAt(0);
  Final := Text.CharAt(Text.Length - 1);
  if (First in [9, 10, 13, 32]) or (Final in [9, 10, 13, 32]) then
    Exit(R.ThrowError(ekSyntax, 'JSON.rawJSON text has white space around it'));
  if (First = Ord('{')) or (First = Ord('[')) then
    Exit(R.ThrowError(ekSyntax, 'JSON.rawJSON text must be a primitive'));
  Mark := R.Runtime.PushRoot(JsStringValue(Text));
  try
    if ParseJsonText(R, JsStringValue(Text)) = JsException then
      Exit(JsException);
    Made := R.NewObjectOfClass(TJsRawJson, nil, ocObject);
    R.Runtime.PushRoot(JsObjectValue(Made));
    Made.CreateDataProperty(R, R.Intern('rawJSON'), JsStringValue(Text));
    if not SetIntegrityLevel(R, Made, True) then
      Exit(JsException);
    Result := JsObjectValue(Made);
  finally
    R.Runtime.PopRoots(Mark);
  end;
end;

function JsonIsRawJson(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
begin
  Result := JsBoolean(JsIsObject(Arg(Args, ArgCount, 0)) and (JsAsObject(Args^[0]) is TJsRawJson));
end;

procedure InstallJson(R: TJsInterpreterRealm);
var
  Json: TJsObject;
begin
  Json := R.NewPlainObject;
  DefineValue(R, R.GlobalObject, 'JSON', JsObjectValue(Json));
  DefineMethod(R, Json, 'parse', @JsonParse, 2);
  DefineMethod(R, Json, 'stringify', @JsonStringify, 3);
  DefineMethod(R, Json, 'rawJSON', @JsonRawJson, 1);
  DefineMethod(R, Json, 'isRawJSON', @JsonIsRawJson, 1);
  Json.DefineData(R, R.Runtime.SymbolValue(wsToStringTag), R.NewString('JSON'), PropertyConfigurable);
end;

end.
