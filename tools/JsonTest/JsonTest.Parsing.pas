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
  The parser: what strict RFC 8259 takes and refuses, where errors are
  reported, the options (comments, trailing commas, non-finite numbers,
  lone surrogates, duplicate keys, line-delimited text) and the limits,
  nesting a million deep among them.
}
unit JsonTest.Parsing;

{$mode objfpc}
{$H+}

interface

procedure RunParsingTests;

implementation

uses
  SysUtils,
  TestChecks,
  Json.Errors,
  Json.Options,
  Json.Numbers,
  Json.Values,
  Json.Parsing;

function Accepts(const Text: string; const Options: TJsonReaderOptions): Boolean;
begin
  Result := IsValidJson(Text, Options);
end;

procedure CheckAccepted(const Text, Name: string);
begin
  Check(Accepts(Text, DefaultJsonReaderOptions), 'accepted: ' + Name);
end;

procedure CheckRefused(const Text, Name: string);
begin
  Check(not Accepts(Text, DefaultJsonReaderOptions), 'refused: ' + Name);
end;

{ Text refused at Line, Column and Offset. }
procedure CheckErrorAt(const Text: string; const Options: TJsonReaderOptions; Line, Column: Integer;
  Offset: Int64; const Name: string);
var
  Value: TJsonValue;
  Failure: TJsonParseFailure;
begin
  if TryParseJson(Text, Options, Value, Failure) then
  begin
    Value.Free;
    Check(False, 'error position: ' + Name + ' (accepted)');
    Exit;
  end;
  Check((Failure.Position.Line = Line) and (Failure.Position.Column = Column) and (Failure.Position.Offset = Offset),
    Format('error position: %s (line %d, column %d, byte %d: %s)', [Name, Failure.Position.Line,
    Failure.Position.Column, Failure.Position.Offset, Failure.Reason]));
end;

function Parsed(const Text: string; const Options: TJsonReaderOptions): string;
var
  Value: TJsonValue;
begin
  try
    Value := ParseJson(Text, Options);
    try
      Result := Value.ToJson;
    finally
      Value.Free;
    end;
  except
    on Error: EJsonParseError do
      Result := 'error: ' + Error.Reason;
  end;
end;

procedure TestStrictGrammar;
begin
  CheckAccepted('1', 'a number alone');
  CheckAccepted('"x"', 'a string alone');
  CheckAccepted('null', 'null alone');
  CheckAccepted(' true ', 'true in white space');
  CheckAccepted(#9#10#13' [] ', 'an empty array in all four white spaces');
  CheckAccepted('{"a":{"b":[1,2,{"c":null}]}}', 'nested containers');
  CheckAccepted(#$EF#$BB#$BF'{"a":1}', 'a byte order mark skipped');
  CheckAccepted('-0', '-0');
  CheckAccepted('0.5e-3', 'a fraction and an exponent');
  CheckAccepted('1E+2', 'a capital exponent with a plus');
  CheckAccepted('"\u0000"', 'an escaped NUL');
  CheckAccepted('"\/\\\"\b\f\n\r\t"', 'every short escape');
  CheckAccepted('"'#$F0#$9F#$98#$80'"', 'a four-byte UTF-8 character');

  CheckRefused('', 'empty text');
  CheckRefused('   ', 'only white space');
  CheckRefused(#$EF#$BB#$BF, 'only a byte order mark');
  CheckRefused(' '#$EF#$BB#$BF'1', 'a byte order mark not at the start');
  CheckRefused('01', 'a leading zero');
  CheckRefused('-01', 'a leading zero after a minus');
  CheckRefused('00', 'two zeros');
  CheckRefused('1.', 'a point without digits');
  CheckRefused('.5', 'a fraction without its integer');
  CheckRefused('1e', 'an exponent without digits');
  CheckRefused('1e+', 'an exponent sign without digits');
  CheckRefused('+1', 'a plus sign');
  CheckRefused('-', 'a minus alone');
  CheckRefused('0x10', 'hexadecimal');
  CheckRefused('[1,]', 'a trailing comma in an array');
  CheckRefused('{"a":1,}', 'a trailing comma in an object');
  CheckRefused('[,1]', 'a leading comma');
  CheckRefused('[1,,2]', 'two commas');
  CheckRefused('[1 2]', 'no comma');
  CheckRefused('{"a" 1}', 'no colon');
  CheckRefused('{"a":}', 'no value after a colon');
  CheckRefused('{1:2}', 'a number as a key');
  CheckRefused('{a:2}', 'a bare key');
  CheckRefused('[1}', 'mismatched ends');
  CheckRefused('[', 'an open array');
  CheckRefused('{"a":1', 'an open object');
  CheckRefused(']', 'an end alone');
  CheckRefused('tru', 'a cut true');
  CheckRefused('nul', 'a cut null');
  CheckRefused('True', 'True');
  CheckRefused('''a''', 'single quotes');
  CheckRefused('[1]x', 'text after the value');
  CheckRefused('1 2', 'two values');
  CheckRefused('NaN', 'NaN without the option');
  CheckRefused('Infinity', 'Infinity without the option');
  CheckRefused('-Infinity', '-Infinity without the option');
  CheckRefused('// c'#10'1', 'a comment without the option');
  CheckRefused('"a'#1'b"', 'a raw control character in a string');
  CheckRefused('"a'#10'b"', 'a raw line break in a string');
  CheckRefused('"a'#9'b"', 'a raw tab in a string');
  CheckRefused('"\x41"', 'an unknown escape');
  CheckRefused('"\u00"', 'a short \u escape');
  CheckRefused('"\u00G0"', 'a \u escape with a bad digit');
  CheckRefused('"abc', 'an unclosed string');
  CheckRefused('"'#$C3#$28'"', 'a bad UTF-8 continuation byte');
  CheckRefused('"'#$C0#$AF'"', 'an overlong UTF-8 sequence');
  CheckRefused('"'#$E0#$80#$AF'"', 'an overlong three-byte sequence');
  CheckRefused('"'#$ED#$A0#$80'"', 'a surrogate encoded in UTF-8');
  CheckRefused('"'#$F4#$90#$80#$80'"', 'a code point past U+10FFFF');
  CheckRefused('"'#$FF'"', 'the byte 0xFF');
  CheckRefused('"'#$E2#$82'"', 'a cut UTF-8 sequence');
  CheckRefused('"\ud800"', 'a lone high surrogate');
  CheckRefused('"\udc00"', 'a lone low surrogate');
  CheckRefused('"\ud800\u0041"', 'a high surrogate followed by another escape');
  CheckRefused('"\ud800x"', 'a high surrogate followed by a character');
  CheckRefused(#0, 'a NUL byte');
  CheckRefused('[1]'#0, 'a NUL after the value');
  CheckRefused('é', 'a bare non-ASCII character');
end;

procedure TestStrings;
begin
  Check(Parsed('"\ud83d\ude00"', DefaultJsonReaderOptions) = '"'#$F0#$9F#$98#$80'"', 'a surrogate pair decoded');
  Check(Parsed('"\u00e9\u20AC"', DefaultJsonReaderOptions) = '"'#$C3#$A9#$E2#$82#$AC'"', '\u escapes decoded to UTF-8');
  Check(Parsed('"a\/b"', DefaultJsonReaderOptions) = '"a/b"', '\/ decoded');
  Check(Parsed('"\u0000x"', DefaultJsonReaderOptions) = '"\u0000x"', 'NUL kept and written escaped');
end;

procedure TestErrorPositions;
begin
  CheckErrorAt('{'#10'  "a": tru'#10'}', DefaultJsonReaderOptions, 2, 8, 9, 'a cut word on line 2');
  CheckErrorAt('["'#$C3#$A9'", x]', DefaultJsonReaderOptions, 1, 7, 7, 'columns count characters, offsets bytes');
  CheckErrorAt('['#13#10'1,'#13#10' x]', DefaultJsonReaderOptions, 3, 2, 8, 'CR LF is one line break');
  CheckErrorAt('['#13'1,'#13' x]', DefaultJsonReaderOptions, 3, 2, 6, 'a lone CR is a line break');
  CheckErrorAt('"ab'#1'"', DefaultJsonReaderOptions, 1, 4, 3, 'a control character in a string');
  CheckErrorAt('[1,2,]', DefaultJsonReaderOptions, 1, 6, 5, 'a trailing comma');
  CheckErrorAt('"\uD800"', DefaultJsonReaderOptions, 1, 2, 1, 'a lone surrogate');
  CheckErrorAt('', DefaultJsonReaderOptions, 1, 1, 0, 'empty text');
end;

procedure TestOptions;
var
  Options: TJsonReaderOptions;
  Value: TJsonValue;
  Failure: TJsonParseFailure;
begin
  Options := JsoncReaderOptions;
  Check(Parsed('{// line'#10' "a": 1, /* block'#10' */ "b": [1, 2,],}', Options) = '{"a":1,"b":[1,2]}',
    'JSONC: comments and trailing commas');
  Check(Parsed('/**/1/**///', Options) = '1', 'JSONC: comments around a value');
  Check(Pos('error', Parsed('/* open', Options)) = 1, 'JSONC: an unclosed comment refused');
  Check(Pos('error', Parsed('[1,,]', Options)) = 1, 'JSONC: two commas still refused');
  Check(Pos('error', Parsed('[,]', Options)) = 1, 'JSONC: a comma alone still refused');
  Check(Pos('error', Parsed('1 / 2', Options)) = 1, 'JSONC: a lone slash refused');
  Check(Pos('error', Parsed('{"a":1}', DefaultJsonReaderOptions)) = 0, 'strict reading still takes plain JSON');

  Options := DefaultJsonReaderOptions;
  Options.AllowNonFiniteNumbers := True;
  Value := ParseJson('[NaN, Infinity, -Infinity, 1]', Options);
  try
    Check(IsNaNDouble(TJsonArray(Value)[0].AsDouble), 'NaN read');
    Check(IsInfiniteDouble(TJsonArray(Value)[1].AsDouble) and (TJsonArray(Value)[1].AsDouble > 0), 'Infinity read');
    Check(IsInfiniteDouble(TJsonArray(Value)[2].AsDouble) and (TJsonArray(Value)[2].AsDouble < 0), '-Infinity read');
  finally
    Value.Free;
  end;
  Check(Pos('error', Parsed('-NaN', Options)) = 1, 'non-finite: -NaN refused');
  Check(Pos('error', Parsed('Infinit', Options)) = 1, 'non-finite: a cut Infinity refused');

  Options := DefaultJsonReaderOptions;
  Options.ReplaceLoneSurrogates := True;
  Check(Parsed('"a\ud800b"', Options) = '"a'#$EF#$BF#$BD'b"', 'a lone high surrogate replaced by U+FFFD');
  Check(Parsed('"\udc00\ud800"', Options) = '"'#$EF#$BF#$BD#$EF#$BF#$BD'"', 'two lone surrogates replaced');
  Check(Parsed('"\ud800\u0041"', Options) = '"'#$EF#$BF#$BD'A"', 'a lone surrogate before another escape');
  Check(Parsed('"\ud83d\ude00"', Options) = '"'#$F0#$9F#$98#$80'"', 'a pair still decoded with the option');

  Options := DefaultJsonReaderOptions;
  Check(Parsed('{"a":1,"b":2,"a":3}', Options) = '{"a":3,"b":2}', 'duplicate keys: the last kept, in the first place');
  Options.DuplicateKeys := dkpKeepFirst;
  Check(Parsed('{"a":1,"b":2,"a":3}', Options) = '{"a":1,"b":2}', 'duplicate keys: the first kept');
  Check(Parsed('{"a":1,"a":{"x":[1,{"a":2,"a":3}]},"c":[]}', Options) = '{"a":1,"c":[]}',
    'duplicate keys: a nested duplicate thrown away whole');
  Options.DuplicateKeys := dkpError;
  CheckErrorAt('{"a":1,"b":2,"a":3}', Options, 1, 14, 13, 'duplicate keys refused where the second is');
  Check(Parsed('{"a":{"a":1}}', Options) = '{"a":{"a":1}}', 'the same key in two objects is no duplicate');
  Check(not TryParseJson('[{"k":1,"k":2}]', Options, Value, Failure) and (Pos('twice', Failure.Reason) > 0),
    'duplicate keys: the reason says so');

  Options := DefaultJsonReaderOptions;
  Options.LineDelimited := True;
  Check(Parsed('1'#10'{"a":2}'#10#10'[3]'#10, Options) = '[1,{"a":2},[3]]', 'line-delimited: three lines');
  Check(Parsed('"x"'#13#10'null'#13#10, Options) = '["x",null]', 'line-delimited: CR LF');
  Check(Parsed('', Options) = '[]', 'line-delimited: no lines');
  Check(Parsed('1', Options) = '[1]', 'line-delimited: no last line break');
  Check(Pos('error', Parsed('1 2'#10, Options)) = 1, 'line-delimited: two values on a line refused');
  Check(Pos('error', Parsed('[1,'#10'2]'#10, Options)) = 1, 'line-delimited: a value over two lines refused');
  Check(Pos('error', Parsed('{"a":'#10'1}', Options)) = 1, 'line-delimited: a break after a colon refused');
  Value := ParseJsonLines('{"n":1}'#10'{"n":2}'#10);
  try
    Check((Value.Kind = jvkArray) and (Value.GetInteger('[1].n') = 2), 'ParseJsonLines');
  finally
    Value.Free;
  end;
end;

procedure TestLimits;
var
  Options: TJsonReaderOptions;
  Text: string;
  Value: TJsonValue;
  Failure: TJsonParseFailure;
  Depth: Integer;
  Inner: TJsonValue;
begin
  Text := StringOfChar('[', DefaultMaxDepth) + StringOfChar(']', DefaultMaxDepth);
  CheckAccepted(Text, Format('nesting %d deep (the default limit)', [DefaultMaxDepth]));
  Text := StringOfChar('[', DefaultMaxDepth + 1) + StringOfChar(']', DefaultMaxDepth + 1);
  Check(not TryParseJson(Text, DefaultJsonReaderOptions, Value, Failure) and (Pos('deeper', Failure.Reason) > 0) and
    (Failure.Position.Offset = DefaultMaxDepth), 'nesting one past the limit refused where it goes too deep');
  Text := StringOfChar('[', 1000000);
  CheckRefused(Text, 'a million open arrays refused without trouble');
  SetLength(Text, 5 * 100000);
  for Depth := 0 to 100000 - 1 do
    Move(PChar('{"a":')^, Text[Depth * 5 + 1], 5);
  CheckRefused(Text, 'a hundred thousand open objects refused without trouble');

  { The parser keeps its own stack: with the limit raised, a million
    levels are read and the tree is written, copied, compared and freed
    without recursion. }
  Options := DefaultJsonReaderOptions;
  Options.MaxDepth := 2000000;
  Text := StringOfChar('[', 1000000) + '7' + StringOfChar(']', 1000000);
  Value := ParseJson(Text, Options);
  try
    Inner := Value;
    Depth := 0;
    while Inner.IsArray do
    begin
      Inner := TJsonArray(Inner)[0];
      Inc(Depth);
    end;
    Check((Depth = 1000000) and (Inner.AsInt64 = 7), 'a million levels read with the limit raised');
    Check(Value.ToJson = Text, 'a million levels written back');
    Inner := Value.Clone;
    try
      Check(Inner.SameValueAs(Value), 'a million levels copied and compared');
    finally
      Inner.Free;
    end;
  finally
    Value.Free;
  end;
  Check(True, 'a million levels freed');

  Options := DefaultJsonReaderOptions;
  Options.MaxDepth := 3;
  Check(Accepts('[[[1]]]', Options), 'MaxDepth 3: three levels taken');
  Check(not Accepts('[[[[1]]]]', Options), 'MaxDepth 3: four refused');
  Check(not Accepts('[{"a":[{}]}]', Options), 'MaxDepth 3: objects count too');

  Options := DefaultJsonReaderOptions;
  Options.MaxStringLength := 5;
  Check(Accepts('"abcde"', Options), 'MaxStringLength 5: five bytes taken');
  Check(not Accepts('"abcdef"', Options), 'MaxStringLength 5: six refused');
  Check(not Accepts('{"abcdef":1}', Options), 'MaxStringLength 5: a long key refused');
  Check(Accepts('"\u00e9\u00e9"', Options), 'MaxStringLength counts decoded bytes (4)');
  Check(not Accepts('"\u20ac\u20ac"', Options), 'MaxStringLength: six decoded bytes refused');
  Check(not Accepts('123456', Options), 'MaxStringLength bounds a number''s text too');

  Options := DefaultJsonReaderOptions;
  Options.MaxDocumentSize := 10;
  Check(Accepts('[1,2,3,45]', Options), 'MaxDocumentSize 10: ten bytes taken');
  Check(not Accepts('[1,2,3,456]', Options), 'MaxDocumentSize 10: eleven refused');
end;

procedure RunParsingTests;
begin
  TestStrictGrammar;
  TestStrings;
  TestErrorPositions;
  TestOptions;
  TestLimits;
end;

end.
