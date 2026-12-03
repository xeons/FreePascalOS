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
  JSON Pointer with RFC 6901's examples, JSON Patch with RFC 6902's,
  JSON Merge Patch with RFC 7396's, and objects mapped through RTTI.
}
unit JsonTest.Extras;

{$mode objfpc}
{$H+}

interface

procedure RunExtraTests;

implementation

uses
  Classes,
  SysUtils,
  TestChecks,
  Json.Errors,
  Json.Values,
  Json.Parsing,
  Json.Pointer,
  Json.Patch,
  Json.MergePatch,
  Json.ObjectMapping;

procedure TestPointer;
const
  Document = '{"foo": ["bar", "baz"], "": 0, "a/b": 1, "c%d": 2, "e^f": 3, "g|h": 4, "i\\j": 5, "k\"l": 6, " ": 7, "m~n": 8}';
var
  Root: TJsonValue;
  Refused: Boolean;

  function At(const Pointer: string): string;
  var
    Found: TJsonValue;
  begin
    Found := ResolveJsonPointer(Root, Pointer);
    if Found = nil then
      Result := 'nil'
    else
      Result := Found.ToJson;
  end;

begin
  Root := ParseJson(Document);
  try
    Check(At('') = Root.ToJson, 'pointer "": the whole document');
    Check(At('/foo') = '["bar","baz"]', 'pointer /foo');
    Check(At('/foo/0') = '"bar"', 'pointer /foo/0');
    Check(At('/') = '0', 'pointer /');
    Check(At('/a~1b') = '1', 'pointer /a~1b');
    Check(At('/c%d') = '2', 'pointer /c%d');
    Check(At('/e^f') = '3', 'pointer /e^f');
    Check(At('/g|h') = '4', 'pointer /g|h');
    Check(At('/i\j') = '5', 'pointer /i\j');
    Check(At('/k"l') = '6', 'pointer /k"l');
    Check(At('/ ') = '7', 'pointer "/ "');
    Check(At('/m~0n') = '8', 'pointer /m~0n');
    Check(At('#') = Root.ToJson, 'fragment #');
    Check(At('#/foo/0') = '"bar"', 'fragment #/foo/0');
    Check(At('#/c%25d') = '2', 'fragment #/c%25d');
    Check(At('#/%20') = '7', 'fragment #/%20');
    Check(At('#/a~1b') = '1', 'fragment #/a~1b');
    Check(At('/foo/2') = 'nil', 'past the end of an array: nothing');
    Check(At('/foo/-') = 'nil', '"-" names nothing to read');
    Check(At('/foo/01') = 'nil', 'a leading zero is no index');
    Check(At('/nothing/deeper') = 'nil', 'under a missing member: nothing');
    Refused := False;
    try
      At('foo');
    except
      on EJsonPointerError do
        Refused := True;
    end;
    Check(Refused, 'a pointer without its first slash refused');
    Refused := False;
    try
      At('/~2');
    except
      on EJsonPointerError do
        Refused := True;
    end;
    Check(Refused, '~2 refused');
    Check(FormatJsonPointer(['a/b', 'm~n', '']) = '/a~1b/m~0n/', 'tokens escaped into a pointer');
    Check(Length(ParseJsonPointer('/a~01')) = 1, '~01 is ~ then 1');
    Check(ParseJsonPointer('/a~01')[0] = 'a~1', '~01 unescapes to ~1, not /');
  finally
    Root.Free;
  end;
end;

function Patched(const Document, Patch: string): string;
var
  Before, Operations, After: TJsonValue;
begin
  Before := ParseJson(Document);
  Operations := ParseJson(Patch);
  try
    try
      After := ApplyJsonPatch(Before, Operations);
      try
        Result := After.ToJson;
      finally
        After.Free;
      end;
    except
      on EJsonPatchError do
        Result := 'error';
    end;
  finally
    Before.Free;
    Operations.Free;
  end;
end;

procedure TestPatch;
var
  Document, Operations: TJsonValue;
  Refused: Boolean;
begin
  { RFC 6902, appendix A. }
  Check(Patched('{"foo":"bar"}', '[{"op":"add","path":"/baz","value":"qux"}]') = '{"foo":"bar","baz":"qux"}', 'A.1 adding an object member');
  Check(Patched('{"foo":["bar","baz"]}', '[{"op":"add","path":"/foo/1","value":"qux"}]') = '{"foo":["bar","qux","baz"]}', 'A.2 adding an array element');
  Check(Patched('{"baz":"qux","foo":"bar"}', '[{"op":"remove","path":"/baz"}]') = '{"foo":"bar"}', 'A.3 removing an object member');
  Check(Patched('{"foo":["bar","qux","baz"]}', '[{"op":"remove","path":"/foo/1"}]') = '{"foo":["bar","baz"]}', 'A.4 removing an array element');
  Check(Patched('{"baz":"qux","foo":"bar"}', '[{"op":"replace","path":"/baz","value":"boo"}]') = '{"baz":"boo","foo":"bar"}', 'A.5 replacing a value');
  Check(Patched('{"foo":{"bar":"baz","waldo":"fred"},"qux":{"corge":"grault"}}', '[{"op":"move","from":"/foo/waldo","path":"/qux/thud"}]') =
    '{"foo":{"bar":"baz"},"qux":{"corge":"grault","thud":"fred"}}', 'A.6 moving a value');
  Check(Patched('{"foo":["all","grass","cows","eat"]}', '[{"op":"move","from":"/foo/1","path":"/foo/3"}]') = '{"foo":["all","cows","eat","grass"]}', 'A.7 moving an array element');
  Check(Patched('{"baz":"qux","foo":["a",2,"c"]}', '[{"op":"test","path":"/baz","value":"qux"},{"op":"test","path":"/foo/1","value":2}]') =
    '{"baz":"qux","foo":["a",2,"c"]}', 'A.8 testing a value: success');
  Check(Patched('{"baz":"qux"}', '[{"op":"test","path":"/baz","value":"bar"}]') = 'error', 'A.9 testing a value: error');
  Check(Patched('{"foo":"bar"}', '[{"op":"add","path":"/child","value":{"grandchild":{}}}]') = '{"foo":"bar","child":{"grandchild":{}}}', 'A.10 adding a nested member object');
  Check(Patched('{"foo":"bar"}', '[{"op":"add","path":"/baz","value":"qux","xyz":123}]') = '{"foo":"bar","baz":"qux"}', 'A.11 ignoring unrecognized elements');
  Check(Patched('{"foo":"bar"}', '[{"op":"add","path":"/baz/bat","value":"qux"}]') = 'error', 'A.12 adding to a nonexistent target');
  Check(Patched('{"/":9,"~1":10}', '[{"op":"test","path":"/~01","value":10}]') = '{"/":9,"~1":10}', 'A.14 ~ escape ordering');
  Check(Patched('{"/":9,"~1":10}', '[{"op":"test","path":"/~01","value":"10"}]') = 'error', 'A.15 comparing strings and numbers');
  Check(Patched('{"foo":["bar"]}', '[{"op":"add","path":"/foo/-","value":["abc","def"]}]') = '{"foo":["bar",["abc","def"]]}', 'A.16 adding an array value');

  Check(Patched('{"a":1}', '[{"op":"copy","from":"/a","path":"/b"}]') = '{"a":1,"b":1}', 'copy');
  Check(Patched('{"a":{"b":1}}', '[{"op":"move","from":"/a","path":"/a/c"}]') = 'error', 'a move into its own child refused');
  Check(Patched('{"a":1}', '[{"op":"move","from":"/a","path":"/a"}]') = '{"a":1}', 'a move onto itself changes nothing');
  Check(Patched('[1,2]', '[{"op":"add","path":"/3","value":3}]') = 'error', 'adding past the end of an array refused');
  Check(Patched('[1,2]', '[{"op":"add","path":"/2","value":3}]') = '[1,2,3]', 'adding at the end by index');
  Check(Patched('[1,2]', '[{"op":"remove","path":"/-"}]') = 'error', 'removing "-" refused');
  Check(Patched('{"a":1}', '[{"op":"replace","path":"/b","value":2}]') = 'error', 'replacing a missing member refused');
  Check(Patched('{"a":1}', '[{"op":"replace","path":"","value":[5]}]') = '[5]', 'replacing the whole document');
  Check(Patched('{"a":1}', '[{"op":"add","path":"","value":2}]') = '2', 'adding at the root replaces it');
  Check(Patched('{"a":1}', '[{"op":"frob","path":"/a"}]') = 'error', 'an unknown operation refused');
  Check(Patched('{"a":1}', '[{"op":"add","path":"/b"}]') = 'error', 'add without a value refused');
  Check(Patched('{"a":1}', '[{"op":"add","path":"/b","value":null}]') = '{"a":1,"b":null}', 'a null value is a value');
  Check(Patched('{"a":1}', '[{"op":"add","value":1}]') = 'error', 'an operation without a path refused');
  Check(Patched('{"a":1}', '{"op":"add"}') = 'error', 'a patch that is not an array refused');
  Check(Patched('{"x":{"a":1,"b":2,"c":3}}', '[{"op":"replace","path":"/x/a","value":9}]') = '{"x":{"a":9,"b":2,"c":3}}',
    'replace keeps the member''s place');

  Document := ParseJson('{"a":[1,2,3]}');
  Operations := ParseJson('[{"op":"remove","path":"/a/0"},{"op":"test","path":"/a/0","value":99}]');
  try
    Refused := False;
    try
      ApplyJsonPatchInPlace(Document, Operations);
    except
      on EJsonPatchError do
        Refused := True;
    end;
    Check(Refused and (Document.ToJson = '{"a":[1,2,3]}'), 'a failed patch leaves the document as it was');
  finally
    Document.Free;
    Operations.Free;
  end;
end;

function Merged(const Target, Patch: string): string;
var
  Before, Changes, After: TJsonValue;
begin
  Before := ParseJson(Target);
  Changes := ParseJson(Patch);
  try
    After := ApplyJsonMergePatch(Before, Changes);
    try
      Result := After.ToJson;
    finally
      After.Free;
    end;
  finally
    Before.Free;
    Changes.Free;
  end;
end;

function MergePatchBetween(const Source, Destination: string): string;
var
  Before, After, Patch: TJsonValue;
begin
  Before := ParseJson(Source);
  After := ParseJson(Destination);
  try
    Patch := CreateJsonMergePatch(Before, After);
    try
      Result := Patch.ToJson;
    finally
      Patch.Free;
    end;
  finally
    Before.Free;
    After.Free;
  end;
end;

procedure TestMergePatch;
const
  Cases: array[0..14, 0..2] of string = (
    ('{"a":"b"}', '{"a":"c"}', '{"a":"c"}'),
    ('{"a":"b"}', '{"b":"c"}', '{"a":"b","b":"c"}'),
    ('{"a":"b"}', '{"a":null}', '{}'),
    ('{"a":"b","b":"c"}', '{"a":null}', '{"b":"c"}'),
    ('{"a":["b"]}', '{"a":"c"}', '{"a":"c"}'),
    ('{"a":"c"}', '{"a":["b"]}', '{"a":["b"]}'),
    ('{"a":{"b":"c"}}', '{"a":{"b":"d","c":null}}', '{"a":{"b":"d"}}'),
    ('{"a":[{"b":"c"}]}', '{"a":[1]}', '{"a":[1]}'),
    ('["a","b"]', '["c","d"]', '["c","d"]'),
    ('{"a":"b"}', '["c"]', '["c"]'),
    ('{"a":"foo"}', 'null', 'null'),
    ('{"a":"foo"}', '"bar"', '"bar"'),
    ('{"e":null}', '{"a":1}', '{"e":null,"a":1}'),
    ('[1,2]', '{"a":"b","c":null}', '{"a":"b"}'),
    ('{}', '{"a":{"bb":{"ccc":null}}}', '{"a":{"bb":{}}}'));
var
  Index: Integer;
  Source, Destination, Patch, Again: TJsonValue;
begin
  { RFC 7396, appendix A. }
  for Index := 0 to High(Cases) do
    Check(Merged(Cases[Index, 0], Cases[Index, 1]) = Cases[Index, 2], 'merge patch, RFC 7396 example ' + IntToStr(Index + 1));
  { RFC 7396, section 3. }
  Check(Merged('{"title":"Goodbye!","author":{"givenName":"John","familyName":"Doe"},"tags":["example","sample"],"content":"This will be unchanged"}',
    '{"title":"Hello!","phoneNumber":"+01-123-456-7890","author":{"familyName":null},"tags":["example"]}') =
    '{"title":"Hello!","author":{"givenName":"John"},"tags":["example"],"content":"This will be unchanged","phoneNumber":"+01-123-456-7890"}',
    'merge patch, RFC 7396 section 3');
  Check(MergePatchBetween('{"a":1,"b":{"c":2,"d":3},"e":[1]}', '{"a":1,"b":{"c":5},"e":[2],"f":true}') = '{"b":{"d":null,"c":5},"e":[2],"f":true}',
    'a merge patch made between two documents');
  Source := ParseJson('{"x":{"y":{"z":[1,{"w":0}]}},"keep":"k","drop":1}');
  Destination := ParseJson('{"x":{"y":{"z":[2],"v":"new"}},"keep":"k"}');
  try
    Patch := CreateJsonMergePatch(Source, Destination);
    try
      Again := ApplyJsonMergePatch(Source, Patch);
      try
        Check(Again.SameValueAs(Destination), 'a made merge patch turns the source into the destination');
      finally
        Again.Free;
      end;
    finally
      Patch.Free;
    end;
  finally
    Source.Free;
    Destination.Free;
  end;
end;

type
  TShade = (shRed, shGreen, shBlue);
  TShades = set of TShade;
  TIntegerList = array of Integer;
  TTextList = array of string;
  TIntegerTable = array of TIntegerList;

  TPart = class(TJsonSerializable)
  private
    FName: string;
    FWeight: Double;
  published
    property Name: string read FName write FName;
    property Weight: Double read FWeight write FWeight;
  end;

  TPartList = array of TPart;

  TEntry = class(TCollectionItem)
  private
    FCaption: string;
    FAmount: Integer;
  published
    property Caption: string read FCaption write FCaption;
    property Amount: Integer read FAmount write FAmount;
  end;

  TSample = class(TPersistent)
  private
    FCount: Integer;
    FSmall: Byte;
    FBig: Int64;
    FHuge: QWord;
    FRatio: Double;
    FFlag: Boolean;
    FLetter: Char;
    FText: string;
    FWide: UnicodeString;
    FShade: TShade;
    FShades: TShades;
    FWhen: TDateTime;
    FNumbers: TIntegerList;
    FWords: TTextList;
    FTable: TIntegerTable;
    FPart: TPart;
    FOptional: TPart;
    FLines: TStrings;
    FEntries: TCollection;
    FParts: TPartList;
    FHidden: Integer;
  public
    constructor Create;
    destructor Destroy; override;
    property Hidden: Integer read FHidden write FHidden;
  published
    property Count: Integer read FCount write FCount;
    property Small: Byte read FSmall write FSmall;
    property Big: Int64 read FBig write FBig;
    property Huge: QWord read FHuge write FHuge;
    property Ratio: Double read FRatio write FRatio;
    property Flag: Boolean read FFlag write FFlag;
    property Letter: Char read FLetter write FLetter;
    property Text: string read FText write FText;
    property Wide: UnicodeString read FWide write FWide;
    property Shade: TShade read FShade write FShade;
    property Shades: TShades read FShades write FShades;
    property When: TDateTime read FWhen write FWhen;
    property Numbers: TIntegerList read FNumbers write FNumbers;
    property Words: TTextList read FWords write FWords;
    property Table: TIntegerTable read FTable write FTable;
    property Part: TPart read FPart;
    property Optional: TPart read FOptional write FOptional;
    property Lines: TStrings read FLines;
    property Entries: TCollection read FEntries;
    property Parts: TPartList read FParts write FParts;
  end;

constructor TSample.Create;
begin
  inherited Create;
  FPart := TPart.Create;
  FLines := TStringList.Create;
  FEntries := TCollection.Create(TEntry);
end;

destructor TSample.Destroy;
var
  Index: Integer;
begin
  for Index := 0 to High(FParts) do
    FParts[Index].Free;
  FOptional.Free;
  FPart.Free;
  FLines.Free;
  FEntries.Free;
  inherited Destroy;
end;

const
  OneTenth: Double = 0.1;

procedure TestObjectMapping;
var
  Sample, Copy: TSample;
  Text: string;
  Value: TJsonValue;
  Entry: TEntry;
  Refused: Boolean;
  Message: string;
begin
  Sample := TSample.Create;
  Copy := TSample.Create;
  try
    Sample.Count := -42;
    Sample.Small := 200;
    Sample.Big := -9007199254740993;
    Sample.Huge := QWord(18446744073709551615);
    Sample.Ratio := 0.1;
    Sample.Flag := True;
    Sample.Letter := 'Z';
    Sample.Text := 'na'#$C3#$AF've';
    Sample.Wide := UTF8Decode(#$E2#$82#$AC'1');
    Sample.Shade := shGreen;
    Sample.Shades := [shRed, shBlue];
    Sample.When := EncodeDate(2026, 12, 2) + EncodeTime(10, 20, 30, 500);
    Sample.Numbers := TIntegerList.Create(1, 2, 3);
    Sample.Words := TTextList.Create('a', 'b c');
    Sample.Table := TIntegerTable.Create(TIntegerList.Create(1), TIntegerList.Create(2, 3));
    Sample.Part.Name := 'wheel';
    Sample.Part.Weight := 1.5;
    Sample.Lines.Add('first');
    Sample.Lines.Add('second');
    Entry := TEntry(Sample.Entries.Add);
    Entry.Caption := 'one';
    Entry.Amount := 1;
    Sample.Parts := TPartList.Create(TPart.Create);
    Sample.Parts[0].Name := 'bolt';
    Sample.Hidden := 7;
    Text := ObjectToJsonText(Sample);
    Value := ParseJson(Text);
    try
      Check(Value.GetInteger('Count') = -42, 'mapped: an Integer');
      Check(Value.GetInteger('Big') = -9007199254740993, 'mapped: an Int64');
      Check(Value.FindPath('Huge').AsUInt64 = QWord(18446744073709551615), 'mapped: a QWord');
      Check(Value.GetDouble('Ratio') = OneTenth, 'mapped: a Double');
      Check(Value.GetBoolean('Flag'), 'mapped: a Boolean');
      Check(Value.GetString('Letter') = 'Z', 'mapped: a Char');
      Check(Value.GetString('Text') = 'na'#$C3#$AF've', 'mapped: a string');
      Check(Value.GetString('Wide') = #$E2#$82#$AC'1', 'mapped: a UnicodeString as UTF-8');
      Check(Value.GetString('Shade') = 'shGreen', 'mapped: an enumeration by name');
      Check(Value.FindPath('Shades').ToJson = '["shRed","shBlue"]', 'mapped: a set as names');
      Check(Value.GetString('When') = '2026-12-02T10:20:30.500', 'mapped: a TDateTime as ISO 8601');
      Check(Value.FindPath('Numbers').ToJson = '[1,2,3]', 'mapped: a dynamic array of integers');
      Check(Value.FindPath('Words').ToJson = '["a","b c"]', 'mapped: a dynamic array of strings');
      Check(Value.FindPath('Table').ToJson = '[[1],[2,3]]', 'mapped: an array of arrays');
      Check(Value.FindPath('Part').ToJson = '{"Name":"wheel","Weight":1.5}', 'mapped: an object inside');
      Check(Value.FindPath('Optional').IsNull, 'mapped: nil as null');
      Check(Value.FindPath('Lines').ToJson = '["first","second"]', 'mapped: TStrings as an array');
      Check(Value.FindPath('Entries').ToJson = '[{"Caption":"one","Amount":1}]', 'mapped: a TCollection');
      Check(Value.FindPath('Parts').ToJson = '[{"Name":"bolt","Weight":0}]', 'mapped: an array of objects');
      Check(Value.FindPath('Hidden') = nil, 'public properties are not mapped');
    finally
      Value.Free;
    end;

    JsonTextToObject(StringReplace(Text, '"Optional":null', '"Optional":{"Name":"spare","Weight":2}', []), Copy);
    Check((Copy.Count = -42) and (Copy.Small = 200) and (Copy.Big = -9007199254740993) and
      (Copy.Huge = QWord(18446744073709551615)) and (Copy.Ratio = OneTenth) and Copy.Flag and (Copy.Letter = 'Z') and
      (Copy.Text = Sample.Text) and (Copy.Wide = Sample.Wide), 'read back: the plain properties');
    Check((Copy.Shade = shGreen) and (Copy.Shades = [shRed, shBlue]) and (Abs(Copy.When - Sample.When) < 1 / 86400000),
      'read back: enumeration, set and date');
    Check((Length(Copy.Numbers) = 3) and (Copy.Numbers[2] = 3) and (Length(Copy.Words) = 2) and (Copy.Words[1] = 'b c') and
      (Length(Copy.Table) = 2) and (Copy.Table[1][1] = 3), 'read back: dynamic arrays');
    Check((Copy.Part.Name = 'wheel') and (Copy.Part.Weight = 1.5), 'read back: the object inside, filled');
    Check((Copy.Optional <> nil) and (Copy.Optional.Name = 'spare'), 'read back: a nil TJsonSerializable made');
    Check(Copy.Lines.CommaText = 'first,second', 'read back: TStrings');
    Check((Copy.Entries.Count = 1) and (TEntry(Copy.Entries.Items[0]).Caption = 'one'), 'read back: a TCollection');
    Check((Length(Copy.Parts) = 1) and (Copy.Parts[0].Name = 'bolt'), 'read back: an array of objects, made');
    Check(ObjectToJsonText(Copy) = StringReplace(Text, '"Optional":null', '"Optional":{"Name":"spare","Weight":2}', []),
      'written again the same');

    JsonTextToObject('{"count":5,"unknown":[1,2],"Text":"t"}', Copy);
    Check((Copy.Count = 5) and (Copy.Text = 't') and (Copy.Small = 200), 'unknown members passed over, names in any case, the rest kept');

    Refused := False;
    try
      JsonTextToObject('{"Count":"x"}', Copy);
    except
      on Error: EJsonMappingError do
      begin
        Refused := True;
        Message := Error.Message;
      end;
    end;
    Check(Refused and (Pos('TSample.Count', Message) = 1), 'a string for an Integer refused, the property named');
    Refused := False;
    try
      JsonTextToObject('{"Small":300}', Copy);
    except
      on EJsonMappingError do
        Refused := True;
    end;
    Check(Refused, '300 for a Byte refused');
    Refused := False;
    try
      JsonTextToObject('{"Shade":"shPurple"}', Copy);
    except
      on EJsonMappingError do
        Refused := True;
    end;
    Check(Refused, 'an unknown enumeration name refused');
    Refused := False;
    try
      JsonTextToObject('{"Count":1.5}', Copy);
    except
      on EJsonMappingError do
        Refused := True;
    end;
    Check(Refused, '1.5 for an Integer refused');
  finally
    Sample.Free;
    Copy.Free;
  end;
end;

procedure RunExtraTests;
begin
  TestPointer;
  TestPatch;
  TestMergePatch;
  TestObjectMapping;
end;

end.
