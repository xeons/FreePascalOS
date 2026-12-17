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
  The document model (building, editing, ownership, getters and paths,
  copies and equality), the streaming writer and its options, round
  trips, and numbers at their edges.
}
unit JsonTest.Values;

{$mode objfpc}
{$H+}

interface

procedure RunValueTests;

implementation

uses
  SysUtils,
  TestChecks,
  Json.Errors,
  Json.Options,
  Json.Numbers,
  Json.Values,
  Json.Writer,
  Json.Escaping,
  Json.Parsing;

function DoubleFromBits(Bits: QWord): Double;
begin
  Move(Bits, Result, SizeOf(Result));
end;

function NotANumber: Double;
begin
  Result := DoubleFromBits(QWord($7FF8000000000000));
end;

function PlusInfinity: Double;
begin
  Result := DoubleFromBits(QWord($7FF0000000000000));
end;

function MinusInfinity: Double;
begin
  Result := DoubleFromBits(QWord($FFF0000000000000));
end;

function RoundTrip(const Text: string): string;
var
  Value: TJsonValue;
begin
  Value := ParseJson(Text);
  try
    Result := Value.ToJson;
  finally
    Value.Free;
  end;
end;

procedure TestBuilding;
var
  Root, Copy: TJsonObject;
  List: TJsonArray;
  Taken: TJsonValue;
begin
  Root := TJsonObject.Create;
  try
    Root.PutString('name', 'disk');
    Root.PutInteger('size', 512);
    Root.PutFloat('ratio', 0.25);
    Root.PutBoolean('mounted', True);
    Root.PutNull('label');
    List := Root.PutArray('parts');
    List.AddInteger(1);
    List.AddString('two');
    List.AddObject.PutBoolean('three', False);
    Check(Root.ToJson = '{"name":"disk","size":512,"ratio":0.25,"mounted":true,"label":null,"parts":[1,"two",{"three":false}]}',
      'an object built member by member');
    Root.PutInteger('size', 1024);
    Check(Root.ToJson = '{"name":"disk","size":1024,"ratio":0.25,"mounted":true,"label":null,"parts":[1,"two",{"three":false}]}',
      'Put on a key that is there keeps its place');
    Root.Insert(0, 'first', JsonString('x'));
    Check(Root.Keys[0] = 'first', 'Insert at the front');
    Check(Root.Delete('label') and not Root.Delete('label'), 'Delete, then nothing to delete');
    Taken := Root.Extract('ratio');
    Check((Taken <> nil) and (Taken.Parent = nil) and (Taken.AsDouble = 0.25) and not Root.Contains('ratio'),
      'Extract hands the value over');
    Taken.Free;
    List.Insert(1, JsonInteger(15));
    List.Replace(0, JsonString('one'));
    List.Delete(2);
    Check(List.ToJson = '["one",15,{"three":false}]', 'array Insert, Replace and Delete');
    Taken := List.Extract(1);
    Check(Taken.AsInt64 = 15, 'array Extract');
    Taken.Free;
    Copy := TJsonObject(Root.Clone);
    try
      Check(Copy.SameValueAs(Root) and (Copy.ToJson = Root.ToJson), 'a clone equals its original');
      TJsonObject(Copy.GetObject('parts[1]')).PutInteger('three', 3);
      Check(not Copy.SameValueAs(Root), 'a clone changed differs, its original not touched');
    finally
      Copy.Free;
    end;
  finally
    Root.Free;
  end;
end;

procedure TestOwnership;
var
  Root: TJsonObject;
  Other: TJsonArray;
  Child, Spare: TJsonValue;
  Refused: Boolean;
begin
  Root := TJsonObject.Create;
  Other := TJsonArray.Create;
  try
    Child := JsonString('owned');
    Root.Put('a', Child);
    Refused := False;
    try
      Other.Add(Child);
    except
      on EJsonValueError do
        Refused := True;
    end;
    Check(Refused and (Other.Count = 0), 'a value in one container cannot be added to another');
    Refused := False;
    try
      Root.PutObject('inner').Put('loop', Root);
    except
      on EJsonValueError do
        Refused := True;
    end;
    Check(Refused, 'a container cannot hold itself');
    Refused := False;
    Spare := JsonNull;
    try
      Root.Add('a', Spare);
    except
      on EJsonValueError do
        Refused := True;
    end;
    Check(Refused and (Root.Count = 2) and (Spare.Parent = nil), 'Add refuses a key that is there, the value left to the caller');
    Spare.Free;
    Child.Free;
    Check(not Root.Contains('a') and (Root.Count = 1), 'freeing a value takes it out of its container');
    Other.Add(Root.Extract('inner'));
    Check((Other.Count = 1) and (Other[0].Parent = Other), 'an extracted value can go elsewhere');
    Other.Add(Other[0].Clone);
    Check(Other.Count = 2, 'a clone can go beside its original');
  finally
    Root.Free;
    Other.Free;
  end;
end;

procedure TestLargeObject;
var
  Root: TJsonObject;
  Index: Integer;
  AllFound: Boolean;
begin
  Root := TJsonObject.Create;
  try
    for Index := 0 to 9999 do
      Root.PutInteger('key' + IntToStr(Index), Index);
    AllFound := True;
    for Index := 0 to 9999 do
      AllFound := AllFound and (Root.IndexOfKey('key' + IntToStr(Index)) = Index);
    Check(AllFound and (Root.Count = 10000), 'ten thousand keys found through the index, in order');
    for Index := 0 to 9999 do
      if Index mod 2 = 0 then
        Root.Delete('key' + IntToStr(Index));
    AllFound := Root.Count = 5000;
    for Index := 0 to 9999 do
      AllFound := AllFound and (Root.Contains('key' + IntToStr(Index)) = (Index mod 2 = 1));
    Check(AllFound and (Root.Keys[0] = 'key1') and (Root.Keys[4999] = 'key9999'), 'half deleted, the rest found in order');
    Root.Insert(0, 'front', JsonNull);
    Check((Root.IndexOfKey('front') = 0) and (Root.IndexOfKey('key9999') = 5000), 'an insertion moves the others');
  finally
    Root.Free;
  end;
end;

procedure TestGetters;
var
  Root: TJsonValue;
  Refused: Boolean;
begin
  Root := ParseJson('{"servers":[{"name":"a","ports":[80,443],"tls":true,"load":0.5},{"name":"b"}],' +
    '"a.b":{"c":1},"n":2.0,"big":18446744073709551615,"frac":2.5}');
  try
    Check(Root.GetString('servers[0].name') = 'a', 'a dotted path');
    Check(Root.GetInteger('servers[0].ports[1]') = 443, 'a dotted path through two arrays');
    Check(Root.GetInteger('/servers/0/ports/0') = 80, 'a pointer path');
    Check(Root.GetBoolean('servers[0].tls'), 'GetBoolean');
    Check(Root.GetDouble('servers[0].load') = 0.5, 'GetDouble');
    Check(Root.GetString('servers[1].missing', 'none') = 'none', 'a default for a missing member');
    Check(Root.GetString('servers[5].name', 'none') = 'none', 'a default past the end of an array');
    Check(Root.GetInteger('servers[0].name', -1) = -1, 'a default for another kind');
    Check(Root.GetInteger('n') = 2, 'GetInteger takes 2.0');
    Check(Root.GetInteger('frac', -1) = -1, 'GetInteger refuses 2.5');
    Check(Root.GetInteger('big', -1) = -1, 'GetInteger refuses a UInt64 past Int64');
    Check(Root.FindPath('big').AsUInt64 = QWord(18446744073709551615), 'AsUInt64 is exact');
    Check(Root.GetInteger('/a.b/c') = 1, 'a pointer names a key with a dot');
    Check(Root.GetArray('servers').Count = 2, 'GetArray');
    Check(Root.GetObject('servers') = nil, 'GetObject of an array is nil');
    Check(Root.FindPath('') = Root, 'the empty path is the value itself');
    Check(Root.FindPath('servers[x]') = nil, 'a bad index finds nothing');
    Check(Root.FindPath('/servers/~2') = nil, 'a malformed pointer finds nothing');
    Check(TJsonArray(Root.FindPath('servers')).Items[0].FindPath('ports[0]').AsInt64 = 80, 'paths from inner values');
    Refused := False;
    try
      Root.FindPath('servers').AsString;
    except
      on EJsonValueError do
        Refused := True;
    end;
    Check(Refused, 'AsString of an array refused');
    Refused := False;
    try
      Root.FindPath('frac').AsInt64;
    except
      on EJsonValueError do
        Refused := True;
    end;
    Check(Refused, 'AsInt64 of 2.5 refused');
  finally
    Root.Free;
  end;
  Root := ParseJson('[[1,2],[3]]');
  try
    Check(Root.GetInteger('[0][1]') = 2, 'a path starting at an array');
    Check(Root.GetInteger('[1].[0]', -1) = -1, 'a dot before a bracket finds nothing');
  finally
    Root.Free;
  end;
end;

procedure TestEquality;
var
  A, B: TJsonValue;
begin
  A := ParseJson('{"x":1,"y":[1,2,{"z":null}],"w":"s"}');
  B := ParseJson('{"w":"s","y":[1.0,2e0,{"z":null}],"x":1}');
  try
    Check(A.SameValueAs(B) and A.Equals(B), 'equal with members in another order and numbers written otherwise');
  finally
    B.Free;
  end;
  B := ParseJson('{"x":1,"y":[2,1,{"z":null}],"w":"s"}');
  try
    Check(not A.SameValueAs(B), 'arrays in another order differ');
  finally
    B.Free;
  end;
  B := ParseJson('{"x":1,"y":[1,2,{"z":null}],"w":"s","v":0}');
  try
    Check(not A.SameValueAs(B) and not B.SameValueAs(A), 'an extra member differs both ways');
  finally
    B.Free;
    A.Free;
  end;
  A := ParseJson('[9007199254740993, 1, "1", true, null]');
  B := ParseJson('[9007199254740992, 1, 1, 1, false]');
  try
    Check(not TJsonArray(A)[0].SameValueAs(TJsonArray(B)[0]), '2^53+1 and 2^53 differ');
    Check(not TJsonArray(A)[2].SameValueAs(TJsonArray(B)[2]), '"1" and 1 differ');
    Check(not TJsonArray(A)[3].SameValueAs(TJsonArray(B)[3]), 'true and 1 differ');
    Check(not TJsonArray(A)[4].SameValueAs(TJsonArray(B)[4]), 'null and false differ');
  finally
    B.Free;
    A.Free;
  end;
end;

function WriterRaises(Step: Integer): Boolean;
var
  Writer: TJsonWriter;
begin
  Writer := TJsonWriter.Create;
  try
    try
      case Step of
        0: begin Writer.BeginObject; Writer.Value(1); end;
        1: begin Writer.BeginArray; Writer.Key('a'); end;
        2: begin Writer.BeginObject; Writer.EndArray; end;
        3: begin Writer.Value(1); Writer.Value(2); end;
        4: begin Writer.BeginObject; Writer.Key('a'); Writer.EndObject; end;
        5: begin Writer.BeginObject; Writer.Key('a'); Writer.Key('b'); end;
        6: Writer.EndContainer;
        7: Writer.Value(NotANumber);
        8: Writer.NumberTextValue('01');
        9: Writer.Value(#$C3#$28);
        10: Writer.Key('a');
      end;
      Result := False;
    except
      on EJsonWriteError do
        Result := True;
    end;
  finally
    Writer.Free;
  end;
end;

procedure TestWriter;
var
  Writer: TJsonWriter;
  Options: TJsonWriterOptions;
  Value: TJsonValue;
  Step: Integer;
  AllRefused: Boolean;
begin
  Writer := TJsonWriter.Create;
  try
    Writer.BeginObject;
    Writer.Key('a');
    Writer.Value(1);
    Writer.Key('b');
    Writer.BeginArray;
    Writer.Value('x');
    Writer.Value(True);
    Writer.NullValue;
    Writer.Value(1.5);
    Writer.UnsignedValue(QWord(18446744073709551615));
    Writer.NumberTextValue('1e400');
    Writer.EndArray;
    Writer.Key('c');
    Writer.BeginObject;
    Writer.EndContainer;
    Writer.EndObject;
    Check(Writer.Complete and (Writer.Text = '{"a":1,"b":["x",true,null,1.5,18446744073709551615,1e400],"c":{}}'),
      'the streaming writer, compact');
  finally
    Writer.Free;
  end;
  Options := PrettyJsonWriterOptions;
  Writer := TJsonWriter.Create(Options);
  try
    Writer.BeginObject;
    Writer.Key('a');
    Writer.BeginArray;
    Writer.Value(1);
    Writer.BeginArray;
    Writer.EndArray;
    Writer.EndArray;
    Writer.Key('b');
    Writer.BeginObject;
    Writer.Key('c');
    Writer.Value('d');
    Writer.EndObject;
    Writer.EndObject;
    Check(Writer.Text = '{'#10'  "a": ['#10'    1,'#10'    []'#10'  ],'#10'  "b": {'#10'    "c": "d"'#10'  }'#10'}',
      'the streaming writer, indented');
  finally
    Writer.Free;
  end;
  AllRefused := True;
  for Step := 0 to 10 do
    if not WriterRaises(Step) then
    begin
      AllRefused := False;
      WriteLn('     not refused: misuse ', Step);
    end;
  Check(AllRefused, 'the writer refuses misuse (value for key, key in array, wrong end, two values, ...)');

  Options := DefaultJsonWriterOptions;
  Options.LineDelimited := True;
  Writer := TJsonWriter.Create(Options);
  try
    Writer.Value(1);
    Writer.BeginObject;
    Writer.EndObject;
    Check(Writer.Text = '1'#10'{}'#10, 'line-delimited writing');
  finally
    Writer.Free;
  end;

  Value := ParseJson('{"b":1,"a":{"d":[1,{"z":0,"y":1}],"c":2},"é":3,"A":4}');
  try
    Options := DefaultJsonWriterOptions;
    Options.SortKeys := True;
    Check(Value.ToJson(Options) = '{"A":4,"a":{"c":2,"d":[1,{"y":1,"z":0}]},"b":1,"é":3}', 'sorted keys, at every level');
    Options := PrettyJsonWriterOptions;
    Options.Indent := #9;
    Check(Value.GetObject('a').ToJson(Options) = '{'#10#9'"d": ['#10#9#9'1,'#10#9#9'{'#10#9#9#9'"z": 0,'#10#9#9#9'"y": 1'#10#9#9'}'#10#9'],'#10#9'"c": 2'#10'}',
      'indented by tabs');
  finally
    Value.Free;
  end;

  Options := DefaultJsonWriterOptions;
  Check(QuoteJsonString('a"b\c'#1#8#9#10#12#13#31'/', Options) = '"a\"b\\c\u0001\b\t\n\f\r\u001f/"', 'escapes of control characters');
  Options.EscapeNonAscii := True;
  Check(QuoteJsonString(#$C3#$A9#$F0#$9F#$98#$80'x', Options) = '"\u00e9\ud83d\ude00x"', 'non-ASCII escaped, a pair past U+FFFF');
  Options := DefaultJsonWriterOptions;
  Options.EscapeForHtml := True;
  Check(QuoteJsonString('</script>&''a'#$E2#$80#$A8, Options) = '"\u003c\/script\u003e\u0026\u0027a\u2028"',
    'escapes for HTML');
  Check(QuoteJsonString(#$C3#$A9) = '"'#$C3#$A9'"', 'UTF-8 written as it is by default');

  Options := DefaultJsonWriterOptions;
  Options.AllowNonFiniteNumbers := True;
  Value := TJsonArray.Create;
  try
    TJsonArray(Value).AddFloat(NotANumber);
    TJsonArray(Value).AddFloat(PlusInfinity);
    TJsonArray(Value).AddFloat(MinusInfinity);
    Check(Value.ToJson(Options) = '[NaN,Infinity,-Infinity]', 'non-finite numbers written when allowed');
  finally
    Value.Free;
  end;
end;

procedure TestRoundTrips;
const
  Samples: array[0..5] of string = (
    '{"a":[1,2.5,-3e-7,"x\u0000y",true,false,null],"b":{},"c":[],"d":{"e":{"f":"\ud83d\ude00"}}}',
    '[1.0,1e400,-0,0.1,123456789012345678901234567890,1E+2]',
    '"\"\\\/\b\f\n\r\t"',
    '[18446744073709551615,-9223372036854775808,9007199254740993]',
    '{"":"","\u00e9":"\u00e9"}',
    '[[[[[[[[[[[]]]]]]]]]]]');
  Expected: array[0..5] of string = (
    '{"a":[1,2.5,-3e-7,"x\u0000y",true,false,null],"b":{},"c":[],"d":{"e":{"f":"'#$F0#$9F#$98#$80'"}}}',
    '[1.0,1e400,-0,0.1,123456789012345678901234567890,1E+2]',
    '"\"\\/\b\f\n\r\t"',
    '[18446744073709551615,-9223372036854775808,9007199254740993]',
    '{"":"","'#$C3#$A9'":"'#$C3#$A9'"}',
    '[[[[[[[[[[[]]]]]]]]]]]');
var
  Index: Integer;
  Value, Again: TJsonValue;
  Pretty: string;
begin
  for Index := 0 to High(Samples) do
  begin
    Check(RoundTrip(Samples[Index]) = Expected[Index], 'round trip ' + IntToStr(Index));
    Value := ParseJson(Samples[Index]);
    try
      Pretty := Value.ToPrettyJson;
      Again := ParseJson(Pretty);
      try
        Check(Again.SameValueAs(Value) and (Again.ToJson = Value.ToJson), 'round trip through indented text ' + IntToStr(Index));
      finally
        Again.Free;
      end;
    finally
      Value.Free;
    end;
  end;
end;

{ Doubles to compare with: a bare constant is Extended on x86-64, and a
  Double compared with it is widened first. }
const
  OneTenth: Double = 0.1;
  LargestDouble: Double = 1.7976931348623157e308;

function NumberOf(const Text: string): TJsonNumberData;
var
  Value: TJsonValue;
begin
  Value := ParseJson(Text);
  try
    Result := TJsonNumber(Value).Data;
  finally
    Value.Free;
  end;
end;

procedure TestNumbers;
var
  Number: TJsonNumberData;
  A, B, Sum: Double;
  Bits: QWord;
  Probe, Back: Double;
  Index, Failures: Integer;
  Text: string;
begin
  Number := NumberOf('1e400');
  Check((Number.Kind = jnkFloat) and IsInfiniteDouble(Number.Float) and (JsonNumberText(Number) = '1e400'),
    '1e400: +Infinity as a Double, its text kept');
  Number := NumberOf('-1e400');
  Check(IsInfiniteDouble(Number.Float) and (Number.Float < 0), '-1e400: -Infinity');
  Number := NumberOf('1e-400');
  Check((Number.Float = 0) and not IsNegativeDouble(Number.Float) and (JsonNumberText(Number) = '1e-400'), '1e-400: zero, its text kept');
  Number := NumberOf('-0');
  Check((Number.Kind = jnkFloat) and (Number.Float = 0) and IsNegativeDouble(Number.Float), '-0: a negative zero');
  Check(FormatJsonDouble(Number.Float) = '-0', '-0 written as -0');
  Number := NumberOf('9007199254740993');
  Check((Number.Kind = jnkSigned) and (Number.Signed = 9007199254740993), '2^53+1 exact as Int64');
  Number := NumberOf('-9223372036854775808');
  Check((Number.Kind = jnkSigned) and (Number.Signed = Low(Int64)), 'Low(Int64) exact');
  Number := NumberOf('9223372036854775807');
  Check((Number.Kind = jnkSigned) and (Number.Signed = High(Int64)), 'High(Int64) exact');
  Number := NumberOf('9223372036854775808');
  Check((Number.Kind = jnkUnsigned) and (Number.Unsigned = QWord(9223372036854775808)), '2^63 as UInt64');
  Number := NumberOf('18446744073709551615');
  Check((Number.Kind = jnkUnsigned) and (Number.Unsigned = QWord(18446744073709551615)), 'High(UInt64) exact');
  Number := NumberOf('18446744073709551616');
  Check((Number.Kind = jnkFloat) and (Number.Float = 18446744073709551616.0) and
    (JsonNumberText(Number) = '18446744073709551616'), '2^64: a Double, its text kept');
  Number := NumberOf('-9223372036854775809');
  Check((Number.Kind = jnkFloat) and (JsonNumberText(Number) = '-9223372036854775809'), 'past Low(Int64): a Double with its text');
  Number := NumberOf('0.1000000000000000000000000000001');
  Check((Number.Float = OneTenth) and (JsonNumberText(Number) = '0.1000000000000000000000000000001'), 'a long decimal kept');
  Number := NumberOf('1.7976931348623157e308');
  Check(Number.Float = LargestDouble, 'the largest Double');
  Number := NumberOf('1.7976931348623158e308');
  Check(Number.Float = LargestDouble, 'just past the largest Double rounds down to it');
  Number := NumberOf('1.7976931348623159e308');
  Check(IsInfiniteDouble(Number.Float), 'past half a step beyond: infinite');
  Number := NumberOf('4.9406564584124654e-324');
  Check(FormatJsonDouble(Number.Float) = '5e-324', 'the smallest subnormal, written shortest');
  Number := NumberOf('0.' + StringOfChar('0', 5000) + '1e5001');
  Check(Number.Float = 1, 'five thousand leading zeros and an exponent to match');
  Number := NumberOf('1' + StringOfChar('0', 400) + 'e-400');
  Check(Number.Float = 1, 'four hundred trailing zeros and an exponent to match');
  Number := NumberOf('1e999999999999999999999');
  Check(IsInfiniteDouble(Number.Float), 'an exponent past Int64');

  A := 0.1;
  B := 0.2;
  Sum := A + B;
  Check(FormatJsonDouble(Sum) = '0.30000000000000004', '0.1 + 0.2 written shortest');
  Check(FormatJsonDouble(1 / 3) = '0.3333333333333333', 'a third');
  Check(FormatJsonDouble(100) = '100', 'a whole Double without a point');
  Check(FormatJsonDouble(1e21) = '1e+21', '1e21 with an exponent');
  Check(FormatJsonDouble(123456789012345680000.0) = '123456789012345680000', 'up to 21 digits without one');
  Check(FormatJsonDouble(0.000001) = '0.000001', '1e-6 as a fraction');
  Check(FormatJsonDouble(1e-7) = '1e-7', '1e-7 with an exponent');
  Check(FormatJsonDouble(-1.5) = '-1.5', 'a negative Double');
  Check(FormatJsonDouble(9007199254740992.0) = '9007199254740992', '2^53 as a Double');
  Check(FormatJsonDouble(LargestDouble) = '1.7976931348623157e+308', 'the largest Double written');
  Check(JsonNumberAsDouble(NumberOf('13766396799864290000')) = JsonNumberAsDouble(NumberOf('1.376639679986429e19')),
    'a UInt64 past Int64 converted to the nearest Double');
  Check(JsonNumberText(JsonNumberFromDouble(2.5)) = '2.5', 'a Double made from a value');

  { Doubles from many bit patterns written and read back exactly. }
  RandSeed := 20261202;
  Failures := 0;
  for Index := 1 to 20000 do
  begin
    Bits := (QWord(Random($7FFFFFFF)) shl 33) xor (QWord(Random($7FFFFFFF)) shl 2) xor QWord(Random(4));
    Move(Bits, Probe, SizeOf(Probe));
    if IsNaNDouble(Probe) or IsInfiniteDouble(Probe) then
      Continue;
    Text := FormatJsonDouble(Probe);
    Back := JsonNumberAsDouble(NumberOf(Text));
    if (Back <> Probe) or not IsJsonNumberText(Text) then
    begin
      if Failures < 5 then
        WriteLn('     ', Text, ' read back differently');
      Inc(Failures);
    end;
  end;
  Check(Failures = 0, 'twenty thousand random Doubles written shortest and read back exactly');
end;

{ Numbers read as the nearest Double, ties to even: each of these came
  out one unit off when Val read them into an Extended first, and the
  rest test each way to a Double (an exact product, 128 bits, big
  integers) and the subnormal and overflow edges. }
procedure TestCorrectRounding;
type
  TCase = record
    Text: string;
    Bits: QWord;
  end;
const
  Cases: array[0..11] of TCase = (
    (Text: '83e25'; Bits: QWord($4585747ab143e353)),
    (Text: '9.01804528138e+37'; Bits: QWord($47d0f607e68f4b1f)),
    (Text: '-8676097e-28'; Bits: QWord($bb906380c93e0161)),
    (Text: '535784487150105066e-25'; Bits: QWord($3e6cc3c41356057b)),
    (Text: '9007199254740993.0'; Bits: QWord($4340000000000000)),
    (Text: '9007199254740995.0'; Bits: QWord($4340000000000002)),
    (Text: '4.9e-324'; Bits: QWord($0000000000000001)),
    (Text: '2.4703282292062328e-324'; Bits: QWord($0000000000000001)),
    (Text: '2.4703282292062327e-324'; Bits: QWord($0000000000000000)),
    (Text: '1.7976931348623158e308'; Bits: QWord($7fefffffffffffff)),
    (Text: '2.2250738585072011e-308'; Bits: QWord($000fffffffffffff)),
    (Text: '0.1'; Bits: QWord($3fb999999999999a)));
var
  Index: Integer;
  Number: TJsonNumberData;
  Value: Double;
  Wrong: string;
begin
  Wrong := '';
  for Index := 0 to High(Cases) do
  begin
    JsonNumberFromText(Cases[Index].Text, Number);
    Value := JsonNumberAsDouble(Number);
    if PQWord(@Value)^ <> Cases[Index].Bits then
      Wrong := Wrong + ' ' + Cases[Index].Text;
  end;
  Check(Wrong = '', 'numbers read as the nearest Double' + Wrong);
end;

procedure RunValueTests;
begin
  TestBuilding;
  TestOwnership;
  TestLargeObject;
  TestGetters;
  TestEquality;
  TestWriter;
  TestRoundTrips;
  TestNumbers;
  TestCorrectRounding;
end;

end.
